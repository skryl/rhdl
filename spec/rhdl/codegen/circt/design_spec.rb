# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'Verified CIRCT designs' do
  let(:circt) { RHDL::Codegen::CIRCT }
  let(:simulator) { RHDL::Sim::Native::IR::Simulator }
  let(:top) { RHDL::HDL::BitwiseNot }

  def with_path(path)
    original = ENV['PATH']
    ENV['PATH'] = path
    yield
  ensure
    ENV['PATH'] = original
  end

  it 'projects one verified hierarchy into MLIR, typed modules and runtime JSON' do
    design = top.to_circt_design(parameters: { width: 6 })
    expect(design).to be_frozen
    expect(design.top.ports.map(&:width)).to eq([6, 6])
    expect(design.modules).to eq([design.top])
    expect(design.mlir).to eq(top.to_mlir(parameters: { width: 6 }))
    expect(design.flat.ports.map(&:width)).to eq([6, 6])
    expect(JSON.parse(design.runtime_json).fetch('modules').first.fetch('ports').first.fetch('width')).to eq(6)
    expect(design.fingerprint).not_to eq(top.to_circt_design(parameters: { width: 7 }).fingerprint)
    expect { design.top.ports.clear }.to raise_error(FrozenError)
  end

  it 'preserves parameter bindings and fresh generation across the documented MLIR aliases' do
    options = { top_name: 'custom', parameters: { width: 5 } }
    unit = top.to_circt_design(**options)
    %i[to_circt to_ir to_mlir].each do |method|
      expect(top.public_send(method, **options)).to eq(unit.top_mlir)
    end
    %i[to_circt_hierarchy to_mlir_hierarchy to_ir_hierarchy].each do |method|
      expect(top.public_send(method, **options, fresh: true)).to eq(unit.mlir)
    end
  end

  it 'uses the instance parameter binding for all documented code generation APIs' do
    instance = top.new('dut', width: 5)
    codegen = RHDL::Codegen
    design = top.to_circt_design(top_name: 'custom', parameters: { width: 5 })
    expect(codegen.mlir(instance, top_name: 'custom')).to eq(design.top_mlir)
    expect(codegen.circt(instance, top_name: 'custom')).to eq(design.top_mlir)
    expect(codegen.firrtl(instance, top_name: 'custom')).to eq(design.firrtl)
    expect(codegen.verilog(instance, top_name: 'custom')).to match(/module custom\b.*?\[4:0\]/m)
  end

  it 'requires the pinned tool for every compilation path, even when previously verified' do
    mlir = top.to_mlir
    json = top.to_circt_runtime_json
    with_path('/nonexistent') do
      expect { top.to_mlir }.to raise_error(/circt-opt.*firtool-/)
      expect { top.to_flat_circt_nodes }.to raise_error(/circt-opt.*firtool-/)
      expect { top.to_circt_runtime_json }.to raise_error(/circt-opt.*firtool-/)
      expect { simulator.new(mlir) }.to raise_error(/circt-opt.*firtool-/)
      sim = simulator.new(json)
      sim.poke('a', 2)
      sim.evaluate
      expect(sim.peek('y')).to eq(253)
      sim.close
      expect { top.new('dut') }.not_to raise_error
    end
  end

  it 'preserves named register state in exports without colliding with input names' do
    component = stub_const('StableRegister', Class.new(RHDL::Sim::Component))
    component.include RHDL::DSL::Sequential
    component.input :clk
    component.input :q_q, width: 3
    component.output :q, width: 3
    component.sequential(clock: :clk) { q <= q_q }
    expect(component.to_mlir).to include('%q_q_2 = seq.firreg')
    expect(RHDL::HDL::Register.to_mlir).to include('%q_q = seq.firreg')
  end

  it 'requires verification of raw typed modules and direct MLIR exports' do
    text = top.to_mlir
    nodes = circt::Import.from_mlir(text, strict: true).modules.first
    with_path('/nonexistent') do
      expect { RHDL::Sim::Native::IR.sim_json(nodes) }.to raise_error(/circt-opt.*firtool-/)
      expect { RHDL::Codegen.verilog_from_mlir(text) }.to raise_error(/circt-opt.*firtool-/)
    end
  end

  it 'rejects a mismatched CIRCT installation' do
    Dir.mktmpdir do |dir|
      tool = File.join(dir, 'circt-opt')
      File.write(tool, "#!/bin/sh\necho 'CIRCT firtool-1.0.0'\n")
      File.chmod(0o755, tool)
      with_path(dir) { expect { top.to_ir }.to raise_error(/firtool-1\.143\.0.*1\.0\.0/) }
    end
  end

  it 'reports verifier errors before native execution' do
    invalid = "hw.module @invalid(out y: i1) {\n  hw.output %missing : i1\n}\n"
    expect { simulator.new(invalid) }.to raise_error(/CIRCT verification.*missing/m)
  end

  it 'specializes nested parameters and evaluates an omitted input in the child context' do
    leaf = stub_const('NestedLeaf', Class.new(RHDL::Sim::Component))
    leaf.parameter :bits, default: 3
    leaf.parameter :mask, default: -> { (1 << @bits) - 1 }
    leaf.input :d, width: :bits, default: ->(_width, params) { params.fetch(:mask) - 1 }
    leaf.output :y, width: :bits
    leaf.behavior { y <= d }
    parent = stub_const('NestedParent', Class.new(RHDL::Sim::Component))
    parent.parameter :width, default: 4
    parent.output :y, width: :width
    parent.instance :leaf, leaf, bits: :width
    parent.port [:leaf, :y] => :y
    design = parent.to_circt_design(parameters: { width: 6 })
    expect(design.modules.first.parameters).to include(bits: 6, mask: 63)
    expect(design.flat.assigns.find { |a| a.target.to_s == 'leaf__d' }.expr.value).to eq(62)
    expect(design.firrtl).to include('connect leaf.d, UInt<6>(62)')
    [design.mlir, design.runtime_json].each do |payload|
      sim = simulator.new(payload)
      sim.evaluate
      expect(sim.peek('y')).to eq(62)
      sim.close
    end
  end

  describe 'explicit MLIR simulation tops' do
    let(:hierarchy) do
      <<~MLIR
        #file = loc("other.sv":7:1)
        module attributes {test.source = "core"} {
          hw.module @Leaf(in %a : i8, out y : i8) {
            %mask = hw.constant 42 : i8
            %value = comb.xor %a, %mask : i8
            hw.output %value : i8
          }
          hw.module @Selected(in %a : i8, out y : i8) {
            %result = hw.instance "u" @Leaf(a: %a: i8) -> (y: i8)
            hw.output %result : i8
          }
          hw.module @Parent(in %a : i8, out y : i8) {
            %result = hw.instance "s" @Selected(a: %a: i8) -> (y: i8)
            %value = comb.xor %a, %result : i8
            hw.output %value : i8
          }
        }
      MLIR
    end

    def simulate(design, expected)
      %i[circt mlir].each do |format|
        sim = simulator.new(design, input_format: format)
        expect(sim.effective_input_format).to eq(format)
        sim.poke('a', 73)
        sim.evaluate
        expect(sim.peek('y')).to eq(expected)
        yield sim.ir_json if format == :mlir
      ensure
        sim&.close
      end
    end

    it 'keeps the selected root when an independent module follows it' do
      source = <<~MLIR
        module {
          hw.module @First(in %a : i8, out y : i8) {
            hw.output %a : i8
          }
          hw.module @Other(in %a : i8, out y : i8) {
            %v = hw.constant 0 : i8
            hw.output %v : i8
          }
        }
      MLIR
      design = circt::Design.from_mlir(source, top: 'First')
      simulate(design, 73) do |text|
        expect(text).to include('@First')
        expect(text).not_to include('@Other')
      end
      expect(design.mlir).to eq(source)
    end

    it 'keeps the exact child hierarchy when the selected module is itself instantiated' do
      expect(circt::Verifier).to receive(:compile).with(hierarchy).and_call_original
      design = circt::Design.from_mlir(hierarchy, top: 'Selected')
      simulate(design, 99) do |text|
        expect(text).to include('@Leaf', '@Selected', 'test.source')
        expect(text).not_to include('@Parent')
      end
      expect(design.mlir).to eq(hierarchy)
    end

    it 'preserves file aliases for verification and handles locations on selected operations' do
      source = %Q(#device = loc("core.sv":47:2)\n) + hierarchy.sub('42 : i8', '42 : i8 loc(#device)')
      design = circt::Design.from_mlir(source, top: 'Selected')
      simulate(design, 99) do |text|
        expect(text).to include('@Leaf', '@Selected')
        expect(text).not_to include('@Parent')
      end
      expect(design.mlir).to eq(source)
    end

    it 'can execute a single root with locations without changing its source or fingerprint' do
      source = <<~MLIR
        #device = loc("core.sv":47:2)
        module {
          hw.module @Leaf(in %a : i8, out y : i8) {
            %mask = hw.constant 42 : i8 loc(#device)
            %value = comb.xor %a, %mask : i8
            hw.output %value : i8
          }
        }
      MLIR
      fingerprint = circt::Verifier.verify!(source)
      design = circt::Design.from_mlir(source)
      simulate(design, 99) { |text| expect(text).to include('core.sv', 'loc(#device)') }
      expect(design.mlir).to eq(source)
      expect(design.fingerprint).to eq(fingerprint)
    end

    it 'keeps a generated wrapper and its descendants when a later root is present' do
      interface = stub_const('Selected', Class.new(RHDL::Sim::Component))
      interface.define_singleton_method(:verilog_module_name) { 'Selected' }
      interface.input :a, width: 8
      interface.output :y, width: 8
      wrapper = stub_const('SelectedWrapper', Class.new(RHDL::Sim::Component))
      wrapper.input :a, width: 8
      wrapper.output :y, width: 8
      wrapper.instance :selected, interface
      wrapper.port :a => [:selected, :a]
      wrapper.port [:selected, :y] => :y
      design = circt::Design.from_mlir(hierarchy, top: 'Selected') do |imported|
        wrapper.build_circt_module(children: { selected: imported.top })
      end
      simulate(design, 99) do |text|
        expect(text).to include('@Leaf', '@Selected', '@selected_wrapper')
        expect(text).not_to include('@Parent')
      end
      expect(design.mlir).to include('@Parent', '@selected_wrapper')
    end

    it 'reuses the verified assembly when the whole package is reachable' do
      design = circt::Design.from_mlir(hierarchy, top: 'Parent')
      simulate(design, 42) { |text| expect(text).to equal(design.mlir) }
    end
  end

  it 'binds a generated wrapper directly to the verified imported top' do
    source = <<~MLIR
      #device = loc("core.sv":47:2)
      module attributes {test.source = "core"} {
        hw.module @saved_core(in %d: i8, out y: i8) {
          %mask = hw.constant 42 : i8 loc(#device)
          %value = comb.xor %d, %mask : i8
          hw.output %value : i8
        }
      }
    MLIR
    # Only this interface is needed. The saved core supplies the logic.
    interface = stub_const('SavedCore', Class.new(RHDL::Sim::Component))
    interface.input :d, width: 8
    interface.output :y, width: 8
    wrapper = stub_const('WrappedCore', Class.new(RHDL::Sim::Component))
    wrapper.input :data, width: 8
    wrapper.output :result, width: 8
    wrapper.instance :u, interface
    wrapper.port :data => [:u, :d]
    wrapper.port [:u, :y] => :result

    expect(circt::Import).not_to receive(:from_mlir)
    design = circt::Design.from_mlir(source, top: 'saved_core') do |imported|
      expect(imported).to be_a(circt::Design).and be_frozen
      expect(imported.modules).to eq([imported.top])
      expect(imported.top).to be_frozen
      wrapper.build_circt_module(children: { u: imported.top })
    end
    expect(design.source_map).to eq('saved_core' => :source, 'wrapped_core' => :generated)
    # CIRCT can rename file aliases and SSA values when printing a linked
    # module. Verify the source range and the symbol table that survive.
    expect(design.mlir).to include('test.source = "core"', '"core.sv":47:2', '@wrapped_core')
    expect(design.hierarchy.keys).to eq(%w[saved_core wrapped_core])
    expect(design.top_mlir).to include('hw.instance "u" @saved_core')
    sim = simulator.new(design)
    sim.poke('data', 0x55)
    sim.evaluate
    expect(sim.peek('result')).to eq(0x55 ^ 42)
  ensure
    sim&.close
  end

  it 'rejects an unrelated wrapper that drops the imported hierarchy' do
    source = top.to_circt_design.mlir
    expect do
      circt::Design.from_mlir(source) { RHDL::HDL::AndGate.build_circt_module }
    end.to raise_error(ArgumentError, /must instantiate/)
  end

  it 'keeps user ports distinct from generated instance result names' do
    leaf = stub_const('EchoLeaf', Class.new(RHDL::Sim::Component))
    leaf.input :d, width: 8
    leaf.output :y, width: 8
    leaf.behavior { y <= d }

    parent = stub_const('EchoParent', Class.new(RHDL::Sim::Component))
    parent.input :u__y_8, width: 8
    parent.output :out, width: 8
    parent.instance :u, leaf
    parent.port :u__y_8 => [:u, :d]
    parent.port [:u, :y] => :out

    design = parent.to_circt_design
    [design.mlir, design.runtime_json].each do |payload|
      sim = simulator.new(payload)
      sim.poke('u__y_8', 0xf5)
      sim.evaluate
      expect(sim.peek('out')).to eq(0xf5)
      sim.close
    end
  end

  it 'applies width overrides to sequential proxies, registers and reset values' do
    top = RHDL::HDL::Register.to_circt_design(parameters: { width: 12 }).top
    # The HW output and its backing seq.firreg are distinct SSA values.
    driver = top.assigns.find { |a| a.target.to_s == 'q' }.expr
    state = top.regs.find { |reg| reg.name == driver.name }
    expect([driver.width, state.width]).to eq([12, 12])
    statement = top.processes.first.statements.first
    expect(statement.target).to eq(state.name)
    expect(statement.expr).to be_a(circt::IR::Mux)
    expect(statement.expr.when_true.width).to eq(12)
    expect(statement.expr.when_false.width).to eq(12)
  end

  it 'rejects unresolved SSA operands in strict import while allowing forward references' do
    mlir = <<~MLIR
      hw.module @resolve(in %a: i1, out y: i1) {
        %value = comb.and %a, %later : i1
        %later = hw.constant true
        hw.output %value : i1
      }
    MLIR
    expect(circt::Import.from_mlir(mlir, strict: true)).to be_success
    invalid = circt::Import.from_mlir(mlir.sub('%a, %later', '%a, %unknown'), strict: true)
    expect(invalid).not_to be_success
    expect(invalid.diagnostics.map(&:message).join).to include('unknown')
  end

  it 'invalidates a compiled design when a descendant changes' do
    child = stub_const('UpdatedChild', Class.new(RHDL::Sim::Component))
    child.output :y
    child.behavior { y <= lit(0, width: 1) }
    parent = stub_const('UpdateTop', Class.new(RHDL::Sim::Component))
    parent.output :y
    parent.instance :leaf, child
    parent.port [:leaf, :y] => :y
    old = parent.to_circt_design
    child.behavior { y <= lit(1, width: 1) }
    updated = parent.to_circt_design
    expect(old.fingerprint).not_to eq(updated.fingerprint)
    expect(updated.modules.first.assigns.first.expr.value).to eq(1)
  end

  it 'reuses a complete verified scope with locations from text and bytecode' do
    source = <<~MLIR
      #pin = loc("chip.sv":12:4)
      module attributes {test.part = "cell"} {
        hw.module @leaf(in %a: i8, out y: i8) {
          %one = hw.constant 1 : i8
          %next = comb.add %a, %one : i8 loc(#pin)
          hw.output %next : i8
        }
        hw.module @chip(in %a: i8, out y: i8) {
          %out = hw.instance "u" @leaf(a: %a: i8) -> (y: i8)
          hw.output %out : i8
        }
        hw.module @sibling() { hw.output }
      }
    MLIR
    bytecode = circt::Design.from_mlir(source, top: 'chip').bytecode
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'chip.mlir')
      [source, bytecode].each do |unit|
        File.binwrite(file, unit)
        result = RHDL::Codegen.raise_circt_components(unit, top: 'chip', strict: true)
        expect(result).to be_success
        component = result.components.fetch('chip')
        cached = component.to_circt_design(core_mlir_path: file)
        expect(cached.source_map).to eq('leaf' => :source, 'chip' => :source)
        expect(cached.definitions.keys).to contain_exactly('leaf', 'chip')
        expect(cached.mlir).to include('test.part = "cell"', '"chip.sv":12:4')
        expect(cached.debug_map.resolve(:y).map(&:file)).to include('chip.sv')
        expect(cached.component_names.keys).to contain_exactly('leaf', 'chip')

        # Even when the parent was untouched, the imported body must not
        # hide a change made to a child after raising.
        result.components.fetch('leaf').behavior { y <= a ^ 2 }
        changed = component.to_circt_design(core_mlir_path: file)
        expect(changed.source_map.fetch('leaf')).to eq(:generated)
        expect(changed.mlir).to include('comb.xor')
        expect(changed.mlir).not_to include('comb.add')

        other = RHDL::Codegen.raise_circt_components(unit, top: 'chip', strict: true).components.fetch('chip')
        other.input :extra
        changed_top = other.to_circt_design(core_mlir_path: file)
        expect(changed_top.interface.map(&:name)).to include('extra')
        expect(changed_top.source_map.fetch('chip')).to eq(:generated)
      end
    end
  end

  it 'keeps imported, source-backed and independently regenerated traces equivalent' do
    source = <<~MLIR
      hw.module @parity(in %a: i8, in %b: i8, out y: i1) {
        %result = comb.icmp bin sge %a, %b : i8
        hw.output %result : i1
      }
    MLIR
    raised = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, strict: true)
    component = raised.components.fetch('parity')
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'core.mlir')
      File.write(file, source)
      source_design = component.to_circt_design(core_mlir_path: file)
      expect(source_design.source_map).to eq('parity' => :source)
      expect(component).to receive(:build_circt_module).twice.and_call_original
      fresh = component.to_circt_design(core_mlir_path: file, fresh: true)
      expect(fresh.source_map).to eq('parity' => :generated)
      [fresh.mlir, fresh.runtime_json, source_design.mlir, source_design.runtime_json].each do |payload|
        sim = simulator.new(payload)
        [[0, 1, 0], [255, 0, 0], [1, 255, 1], [128, 128, 1]].each do |a, b, expected|
          sim.poke('a', a)
          sim.poke('b', b)
          sim.evaluate
          expect(sim.peek('y')).to eq(expected)
        end
        sim.close
      end
      File.write(file, source.sub('sge', 'slt'))
      expect(component.to_circt_design(core_mlir_path: file).mlir).not_to include('icmp bin slt')
      File.write(file, source)
      component.behavior { y <= (a != b) }
      expect(component.to_circt_design(core_mlir_path: file).mlir).to include('comb.icmp ne')
    end
  end

  it 'keeps caller-owned parameter values mutable and isolated across builds' do
    words = [1, 2, 3]
    design = RHDL::HDL::ROM.to_circt_design(parameters: { contents: words })
    words[1] = 4
    expect(design.top.memories.first.initial_data[1]).to eq(2)
    updated = RHDL::HDL::ROM.to_circt_design(parameters: { contents: words })
    expect(updated.top.memories.first.initial_data[1]).to eq(4)
    expect(updated.fingerprint).not_to eq(design.fingerprint)
  end

  it 'compiles a raised RAM instance with the loaded image instead of its original source' do
    source = RHDL::HDL::RAM.to_mlir
    raised = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, strict: true)
    ram = raised.components.fetch('ram').new
    ram.mem_write(:mem, 1, 39, 8)

    design = circt::Design.from_instance(ram)
    expect(design.top.memories.first.initial_data[1]).to eq(39)
    expect(RHDL::Codegen.mlir(ram)).to eq(design.mlir)
    [design.mlir, design.runtime_json].each do |payload|
      sim = simulator.new(payload, backend: :interpreter)
      sim.poke('addr', 1)
      sim.evaluate
      expect(sim.peek('dout')).to eq(39)
    ensure
      sim&.close
    end
  end

  it 'specializes nested instances by their memory images and shares identical bindings' do
    bank = stub_const('MemoryBank', Class.new(RHDL::Sim::Component))
    bank.input :en
    bank.output :data, width: 8
    bank.instance :rom, RHDL::HDL::ROM
    bank.port :en => [:rom, :en]
    bank.port [:rom, :dout] => :data
    bank.attr_reader :rom
    board = stub_const('MemoryBoard', Class.new(RHDL::Sim::Component))
    board.input :en
    %i[left right].each do |side|
      board.output side, width: 8
      board.instance :"#{side}_bank", bank
      board.port :en => [:"#{side}_bank", :en]
      board.port [:"#{side}_bank", :data] => side
      board.attr_reader :"#{side}_bank"
    end

    instance = board.new('board')
    instance.left_bank.rom.write_mem(0, 42)
    instance.right_bank.rom.write_mem(0, 99)
    design = circt::Design.from_instance(instance)
    expect(design.modules.size).to eq(5)

    gates = RHDL::Sim.gate_level([instance], lanes: 1)
    gates.poke('board.en', 1)
    gates.evaluate
    expect(gates.peek('board.left')).to eq(Array.new(8) { |i| 42[i] })
    expect(gates.peek('board.right')).to eq(Array.new(8) { |i| 99[i] })

    instance.right_bank.rom.write_mem(0, 42)
    updated = circt::Design.from_instance(instance)
    expect(updated.modules.size).to eq(3)
    expect(updated.fingerprint).not_to eq(design.fingerprint)

    [[design, 99], [updated, 42]].each do |unit, right|
      [unit.mlir, unit.runtime_json].each do |payload|
        sim = simulator.new(payload, backend: :interpreter)
        sim.poke('en', 1)
        sim.evaluate
        expect([sim.peek('left'), sim.peek('right')]).to eq([42, right])
      ensure
        sim&.close
      end
    end
  ensure
    gates&.close
  end

  it 'does not silently drive an undeclared operand with zero' do
    invalid = stub_const('InvalidReference', Class.new(RHDL::Sim::Component))
    invalid.output :y
    signal = circt::IR::Signal.new(name: 'missing', width: 1)
    allow(invalid).to receive(:behavior_to_circt_assigns).and_return(
      assigns: [circt::IR::Assign.new(target: :y, expr: signal)], wires: []
    )
    expect { invalid.to_circt_design }.to raise_error(ArgumentError, /missing/)
  end
end
