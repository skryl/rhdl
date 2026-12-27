# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require 'open3'
require 'tmpdir'
require_relative '../../../support/netlist_helper'

module RHDL::SpecFixtures
  class DefaultEnable < RHDL::Sim::Component
    input :enable, default: 1
    output :y
    behavior { y <= enable }
  end

  class DefaultParent < RHDL::Sim::Component
    output :result
    instance :child, DefaultEnable
    port [:child, :y] => :result
  end

  class DistinctPorts < RHDL::Sim::Component
    input :sig
    input :sig_fir
    output :res
    behavior { res <= sig ^ sig_fir }
  end

  class WideMux < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk
    input :sel, width: 2
    input :data, width: 4
    output :pick, width: 4
    output :q, width: 4

    behavior { pick <= mux(sel, data, 0) }
    sequential(clock: :clk) { q <= mux(sel, data, q) }
  end
end

RSpec.describe 'CIRCT design parity', timeout: 90 do
  let(:signed) do
    <<~MLIR
      hw.module @signed_ops(in %a: i8, in %b: i8, out shift: i8, out lt: i1, out quot: i8, out rem: i8) {
        %s = comb.shrs %a, %b : i8
        %c = comb.icmp slt %a, %b : i8
        %q = comb.divs %a, %b : i8
        %r = comb.mods %a, %b : i8
        hw.output %s, %c, %q, %r : i8, i1, i8, i8
      }
    MLIR
  end

  def equality(predicate)
    <<~MLIR
      hw.module @cmp(in %a: i8, in %b: i8, out same: i1) {
        %e = comb.icmp #{predicate} %a, %b : i8
        hw.output %e : i1
      }
    MLIR
  end

  def strict_import(text)
    result = RHDL::Codegen.import_circt_mlir(text, strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    result.modules
  end

  def with_sim(backend, payload, **kwargs)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend, **kwargs)
    yield sim
  ensure
    sim&.close
  end

  describe 'multi-bit mux conditions' do
    let(:component) { RHDL::SpecFixtures::WideMux }
    let(:design) { component.to_circt_design(top_name: 'dut', fresh: true) }
    let(:vectors) { [{ sel: 1, data: 1 }, { sel: 0, data: 7 }, { sel: 2, data: 9 }, { sel: 3, data: 4 }] }
    let(:expected) { [[1, 1], [0, 1], [9, 9], [4, 4]] }

    def rising_edges
      vectors.map do |inputs|
        yield inputs, 0
        yield inputs, 1
      end
    end

    it 'uses every condition bit for combinational selection and register enables in Ruby and native IR' do
      dut = component.new('dut')
      ruby = rising_edges do |inputs, clk|
        inputs.each { |pin, value| dut.set_input(pin, value) }
        dut.set_input(:clk, clk)
        dut.propagate
        [dut.get_output(:pick), dut.get_output(:q)]
      end
      expect(ruby).to eq(expected)

      [design, design.runtime_json, design.mlir].each do |payload|
        with_sim(:interpreter, payload) do |sim|
          trace = rising_edges do |inputs, clk|
            inputs.each { |pin, value| sim.poke(pin.to_s, value) }
            sim.poke('clk', clk)
            clk == 1 ? sim.tick : sim.evaluate
            [sim.peek('pick'), sim.peek('q')]
          end
          expect(trace).to eq(ruby)
        end
      end
    end

    it 'selects the same combinational and registered values in the gate netlist' do
      gates = RHDL::Sim.gate_level(design, lanes: 1)
      trace = rising_edges do |inputs, clk|
        inputs.each { |pin, value| gates.poke("dut.#{pin}", [value]) }
        gates.poke('dut.clk', clk)
        clk == 1 ? gates.tick : gates.evaluate
        %w[pick q].map { |pin| gates.peek("dut.#{pin}").each_with_index.sum { |bit, i| bit << i } }
      end
      expect(trace).to eq(expected)
    ensure
      gates&.close
    end

    it 'executes the same truth table in firtool Verilog' do
      Dir.mktmpdir do |dir|
        run = NetlistHelper.run_behavior_simulation(
          RHDL::Codegen.verilog(design), module_name: 'dut', base_dir: dir, has_clock: true,
          inputs: { clk: 1, sel: 2, data: 4 }, outputs: { pick: 4, q: 4 },
          test_vectors: vectors.map { |inputs| { inputs: inputs } }
        )
        expect(run[:success]).to be(true), run[:error]
        expect(run[:results].map { |row| row.values_at(:pick, :q) }).to eq(expected)
      end
    end
  end

  describe 'using a compiled design directly' do
    let(:design) { RHDL::SpecFixtures::DefaultParent.to_circt_design(top_name: 'bound') }

    it 'exports the whole translation unit without elaborating the class again' do
      unit = design
      expect(RHDL::SpecFixtures::DefaultParent).not_to receive(:build_circt_module)
      expect(RHDL::Codegen.mlir(unit)).to eq(unit.mlir)
      expect(RHDL::Codegen.firrtl(unit)).to eq(unit.firrtl)
      expect(RHDL::Codegen.verilog(unit)).to match(/module bound\b/)
      expect { RHDL::Codegen.verilog(unit, top_name: 'different') }.to raise_error(ArgumentError, /top name/)
    end

    it 'renders schematic children from an imported hierarchy without a DSL class' do
      imported = RHDL::Codegen::CIRCT::Design.from_mlir(design.mlir)
      components = RHDL::Codegen::Schematic.bundle(design: imported).fetch(:components)
      expect(components.map { |component| component.fetch(:path) }).to contain_exactly('top', 'child')
    end

    it 'runs the verified hierarchy through the native and netlist entry points' do
      imported = RHDL::Codegen::CIRCT::Design.from_mlir(design.mlir)
      expect(RHDL::Codegen::CIRCT::Verifier).not_to receive(:verify!)
      [design, imported].each do |unit|
        %i[auto mlir].each do |format|
          with_sim(:interpreter, unit, input_format: format) do |sim|
            sim.evaluate
            expect(sim.peek('result')).to eq(1)
          end
        end

        gates = RHDL::Sim.gate_level(unit, lanes: 1)
        gates.evaluate
        expect(gates.peek('bound.result')).to eq(1)
      ensure
        gates&.close
      end
    end

    it 'lowers the input and output buses of an already specialized module' do
      unit = RHDL::HDL::BitwiseNot.to_circt_design(top_name: 'inverter', parameters: { width: 5 })
      gates = RHDL::Sim.gate_level(unit, lanes: 1)
      gates.poke('inverter.a', [2])
      gates.evaluate
      expect(gates.peek('inverter.y')).to eq([1, 0, 1, 1, 1])
    ensure
      gates&.close
    end

    it 'keeps the external-state guard when lowering a design without the original instance' do
      component = stub_const('ExternalState', Class.new(RHDL::Sim::Component))
      component.input :a
      component.output :y
      component.behavior(external_state: true) { y <= a }
      unit = component.to_circt_design
      expect { RHDL::Sim.gate_level(unit) }.to raise_error(ArgumentError, /state updated outside CIRCT/)
    end
  end

  it 'resolves disjoint slices of mutually referenced concatenations' do
    # Each extraction reads independent bits. Traversing the whole source
    # expression introduces a spurious combinational loop after hw-flatten.
    mlir = <<~MLIR
      hw.module @routed(in %a: i1, in %b: i1, in %c: i1, out y: i3) {
        %lo = comb.extract %right from 0 : (i3) -> i2
        %left = comb.concat %late, %lo : i1, i2
        %hi = comb.extract %left from 2 : (i3) -> i1
        %right = comb.concat %hi, %b, %c : i1, i1, i1
        %late = comb.xor %a, %b : i1
        hw.output %right : i3
      }
    MLIR
    raised = RHDL::Codegen.raise_circt_components(mlir, namespace: Module.new, top: 'routed', strict: true)
    expect(raised.success?).to be(true), raised.diagnostics.map(&:message).join("\n")
    component = raised.components.fetch('routed')
    [mlir, component.to_mlir_hierarchy, component.to_mlir_hierarchy(fresh: true)].each do |payload|
      with_sim(:interpreter, payload) do |sim|
        8.times do |n|
          %w[a b c].each_with_index { |name, i| sim.poke(name, n[2 - i]) }
          sim.evaluate
          expect(sim.peek('y')).to eq(((n[2] ^ n[1]) << 2) | (n & 3))
        end
      end
    end
  end

  it 'uses the full operand width for every DSL reduction in the Ruby evaluator' do
    stub_const('BitReductions', Class.new(RHDL::HDL::Component) do
      include RHDL::DSL::Behavior
      input :bits, width: 17
      output :odd
      output :any_set
      output :all_set
      behavior do
        odd <= reduce_xor(bits)
        any_set <= reduce_or(bits)
        all_set <= reduce_and(bits)
      end
    end)
    dut = BitReductions.new('dut')
    [0, 1, 3, 0x10000, 0x1ffff].each do |bits|
      dut.set_input(:bits, bits)
      dut.propagate
      expect(dut.get_output(:odd)).to eq(bits.to_s(2).count('1') & 1)
      expect(dut.get_output(:any_set)).to eq(bits.zero? ? 0 : 1)
      expect(dut.get_output(:all_set)).to eq(bits == 0x1ffff ? 1 : 0)
    end
  end

  it 'exports the DSL reduction as a single comb.parity' do
    stub_const('ParityReduction', Class.new(RHDL::Sim::Component) do
      input :bits, width: 17
      output :result
      behavior { result <= reduce_xor(bits) }
    end)
    expect(ParityReduction.to_mlir).to include('comb.parity %bits : i17')
    unit = ParityReduction.to_circt_design(top_name: 'parity')
    raised = RHDL::Codegen.raise_circt_components(unit, strict: true)
    expect(raised).to be_success
    [ParityReduction, raised.components.fetch('parity')].each do |klass|
      expect(klass.to_mlir_hierarchy(fresh: true)).to include('comb.parity')
      dut = klass.new('dut')
      [0, 1, 3, 0x10000, 0x1ffff].each do |value|
        dut.set_input(:bits, value)
        dut.propagate
        expect(dut.get_output(:result)).to eq(value.to_s(2).count('1') & 1)
      end
    end
  end

  it 'round-trips signed operators through strict import' do
    mlir = RHDL::Codegen::CIRCT::MLIR.generate(strict_import(signed))
    expect(mlir).to include('comb.shrs', 'comb.icmp slt', 'comb.divs', 'comb.mods')
  end

  it 'regenerates signed operations from the raised DSL and simulates them in Ruby' do
    result = RHDL::Codegen.raise_circt_components(signed, namespace: Module.new, top: 'signed_ops', strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    component = result.components.fetch('signed_ops')
    mlir = component.to_mlir_hierarchy(fresh: true)
    expect(mlir).to include('comb.shrs', 'comb.icmp slt', 'comb.divs', 'comb.mods')
    dut = component.new('dut')
    dut.set_input(:a, 129)
    dut.set_input(:b, 2)
    dut.propagate
    expect(%i[shift lt quot rem].map { |port| dut.get_output(port) }).to eq([224, 1, 193, 255])
  end

  it 'preserves unsigned comparisons against negative-looking signless constants' do
    text = <<~MLIR
      hw.module @threshold(in %n: i4, out small: i1) {
        %nine = hw.constant -7 : i4
        %smaller = comb.icmp ult %n, %nine : i4
        hw.output %smaller : i1
      }
    MLIR
    component = RHDL::Codegen.raise_circt_components(text, namespace: Module.new, top: 'threshold', strict: true)
                             .components.fetch('threshold')
    [component.to_mlir_hierarchy, component.to_mlir_hierarchy(fresh: true), component.to_circt_runtime_json].each do |payload|
      with_sim(:interpreter, payload) do |sim|
        [0, 7, 8, 9, 15].each do |value|
          sim.poke('n', value)
          sim.evaluate
          expect(sim.peek('small')).to eq(value < 9 ? 1 : 0)
        end
      end
    end
  end

  it 'keeps high bits on the right of mixed-width unsigned operations' do
    component = stub_const('MixedWidthOps', Class.new(RHDL::Sim::Component) do
      input :a, width: 4
      input :b, width: 8
      output :y, width: 9
      output :lt
      output :q, width: 4
      output :shifted, width: 4
      output :combined, width: 8
      output :sum_bits, width: 10
      behavior do
        y <= a + b
        lt <= (a < b)
        q <= a / b
        shifted <= a >> b
        combined <= a | b
        sum_bits <= (a + b).concat(lt)
      end
    end)
    ports = %w[y lt q shifted combined sum_bits]
    expected = [256, 1, 0, 0, 255, 513]
    dut = component.new('mixed')
    dut.set_input(:a, 15)
    dut.set_input(:b, 0xf1)
    dut.propagate
    expect(ports.map { |port| dut.get_output(port.to_sym) }).to eq(expected)
    design = component.to_circt_design
    [design, design.mlir].each do |payload|
      with_sim(:interpreter, payload) do |sim|
        sim.poke('a', 15)
        sim.poke('b', 0xf1)
        sim.evaluate
        expect(ports.map { |port| sim.peek(port) }).to eq(expected)
      end
    end
  end

  it 'preserves both operands of a two-state comparison' do
    mlir = RHDL::Codegen::CIRCT::MLIR.generate(strict_import(equality('bin eq')))
    expect(mlir).to include('eq %a, %b')
  end

  it 'fails strict import instead of substituting equality for an unknown predicate' do
    result = RHDL::Codegen.import_circt_mlir(equality('mystery'), strict: true)
    expect(result.success?).to be(false)
    expect(result.diagnostics.map(&:message).join).to include('mystery')
  end

  it 'keeps a real _fir port distinct from the unsuffixed port' do
    text = RHDL::SpecFixtures::DistinctPorts.to_verilog
    expect(text).to match(/sig\s*\^\s*sig_fir|sig_fir\s*\^\s*sig\b/)
  end

  it 'puts the first part in the high bits for both concat and cat' do
    component = stub_const('ByteOrder', Class.new(RHDL::Sim::Component))
    component.input :hi, width: 4
    component.input :lo, width: 4
    %i[direct chained stored].each { |name| component.output name, width: 8 }
    component.behavior do
      nibble = local(:nibble, hi, width: 4)
      direct <= hi.concat(lo)
      chained <= hi[3..2].concat(hi[1..0], lo)
      stored <= nibble.concat(lo)
    end
    ruby = component.new
    ruby.set_input(:hi, 0xA)
    ruby.set_input(:lo, 0x3)
    ruby.propagate
    expect(%i[direct chained stored].map { |name| ruby.get_output(name) }).to eq([0xA3] * 3)
    with_sim(:interpreter, component.to_mlir) do |sim|
      sim.poke('hi', 0xA)
      sim.poke('lo', 0x3)
      sim.evaluate
      expect(%w[direct chained stored].map { |name| sim.peek(name) }).to eq([0xA3] * 3)
    end
  end

  it 'connects sibling instances through an internal output with the parent width' do
    top = stub_const('SiblingTop', Class.new(RHDL::Sim::Component))
    top.parameter :width, default: 4
    top.input :a, width: :width
    top.output :y, width: :width
    top.instance :first, RHDL::HDL::BitwiseNot, width: :width
    top.instance :second, RHDL::HDL::BitwiseNot, width: :width
    top.port :a => [:first, :a]
    top.port [:first, :y] => [:second, :a]
    top.port [:second, :y] => :y
    design = top.to_circt_design(parameters: { width: 9 })
    [design.mlir, design.runtime_json].each do |payload|
      with_sim(:interpreter, payload) do |sim|
        sim.poke('a', 0x153)
        sim.evaluate
        expect(sim.peek('y')).to eq(0x153)
      end
    end
    ruby = top.new(width: 9)
    ruby.set_input(:a, 0x153)
    ruby.propagate
    expect(ruby.get_output(:y)).to eq(0x153)
  end

  it 'binds omitted inputs without an explicit default to zero in the hierarchy and flat design' do
    parent = stub_const('UnwiredInput', Class.new(RHDL::Sim::Component))
    parent.input :unrelated, width: 8
    parent.output :y, width: 8
    parent.instance :inv, RHDL::HDL::BitwiseNot, width: 8
    parent.port [:inv, :y] => :y

    design = parent.to_circt_design
    connection = design.top.instances.first.connections.find { |c| c.port_name.to_s == 'a' }
    expect(connection&.signal).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
    expect(connection.signal.value).to eq(0)
    binding = design.flat.assigns.find { |a| a.target.to_s == 'inv__a' }
    expect(binding.expr.value).to eq(0)
    expect(binding.expr.width).to eq(8)
  end

  [[4, 8], [8, 4]].each do |widths|
    it "specializes BitwiseNot for #{widths.inspect} in declaration order" do
      top = stub_const('ParityTop', Class.new(RHDL::Sim::Component))
      widths.each_with_index do |width, i|
        top.input :"a#{i}", width: width
        top.output :"y#{i}", width: width
        top.instance :"n#{i}", RHDL::HDL::BitwiseNot, width: width
        top.port :"a#{i}" => [:"n#{i}", :a]
        top.port [:"n#{i}", :y] => :"y#{i}"
      end
      expect(top.to_mlir_hierarchy.scan(/hw\.module @/).size).to eq(3)
      expect(top.to_verilog).to include('module parity_top')
      [top.to_mlir_hierarchy, top.to_circt_runtime_json].each do |text|
        with_sim(:interpreter, text) do |sim|
          sim.poke('a0', 1)
          sim.poke('a1', 2)
          sim.evaluate
          expect([sim.peek('y0'), sim.peek('y1')]).to eq([(1 << widths[0]) - 2, (1 << widths[1]) - 3])
        end
      end
    end
  end

  %i[interpreter jit compiler].each do |backend|
    it "reduces all input bits of comb.parity on #{backend}" do
      [2, 17, 129].each do |width|
        source = <<~MLIR
          hw.module @parity(in %bits: i#{width}, out result: i1) {
            %p = comb.parity %bits : i#{width}
            hw.output %p : i1
          }
        MLIR
        json = RHDL::Sim::Native::IR.sim_json(strict_import(source).first, backend: backend)
        [source, json].each do |payload|
          with_sim(backend, payload) do |sim|
            [0, 1, 2, 3, 1 << (width - 1), (1 << width) - 1].each do |bits|
              sim.poke('bits', bits)
              sim.evaluate
              expect(sim.peek('result')).to eq(bits.to_s(2).count('1') & 1)
            end
          end
        end
      end
    end

    it "honors default operands in both formats on #{backend}" do
      top = RHDL::SpecFixtures::DefaultParent
      [top.to_circt_runtime_json, top.to_mlir_hierarchy].each do |text|
        with_sim(backend, text) do |sim|
          sim.evaluate
          expect(sim.peek('result')).to eq(1)
        end
      end
    end

    it "agrees with signed arithmetic on #{backend}" do
      json = RHDL::Sim::Native::IR.sim_json(strict_import(signed).first, backend: backend)
      [signed, json].each do |text|
        with_sim(backend, text) do |sim|
          [[-127, 2], [-3, -2], [127, -2], [-128, -1], [42, 3], [-1, 8], [0, -128]].each do |a, b|
            sim.poke('a', a & 255)
            sim.poke('b', b & 255)
            sim.evaluate
            q = (a.abs / b.abs) * (a * b < 0 ? -1 : 1)
            expected = [(a >> (b & 255)) & 255, a < b ? 1 : 0, q & 255, (a - b * q) & 255]
            expect(%w[shift lt quot rem].map { |s| sim.peek(s) }).to eq(expected)
          end
        end
      end
    end

    [128, 145, 256].each do |width|
      it "honors the full i#{width} shift count on #{backend}" do
        text = <<~MLIR
          hw.module @shifts(in %a: i#{width}, in %n: i#{width}, out l: i#{width}, out u: i#{width}, out s: i#{width}) {
            %l = comb.shl %a, %n : i#{width}
            %u = comb.shru %a, %n : i#{width}
            %s = comb.shrs %a, %n : i#{width}
            hw.output %l, %u, %s : i#{width}, i#{width}, i#{width}
          }
        MLIR
        sign = 1 << (width - 1)
        mask = (sign << 1) - 1
        design = RHDL::Codegen::CIRCT::Design.from_mlir(text)
        [text, design.runtime_json].each do |payload|
          with_sim(backend, payload) do |sim|
            [0, width - 1, width, width + 1, 1 << 64, sign, sign + 1].each do |count|
              sim.poke('a', sign + 1)
              sim.poke('n', count)
              sim.evaluate
              k = [count, width].min
              expected = [((sign + 1) << k) & mask, (sign + 1) >> k, ((1 - sign) >> k) & mask]
              expect(%w[l u s].map { |name| sim.peek(name) }).to eq(expected), "i#{width} shift by #{count}"
            end
          end
        end
      end
    end

    [145, 271].each do |width|
      it "divides and reduces all #{width} bits on #{backend}" do
        text = <<~MLIR
          hw.module @division(in %a: i#{width}, in %b: i#{width}, out q: i#{width}, out r: i#{width}) {
            %q = comb.divu %a, %b : i#{width}
            %r = comb.modu %a, %b : i#{width}
            hw.output %q, %r : i#{width}, i#{width}
          }
        MLIR
        payload = RHDL::Sim::Native::IR.sim_json(strict_import(text).first, backend: backend)
        [text, payload].each do |source|
          with_sim(backend, source) do |sim|
            top = 1 << (width - 1)
            [[top + 41, 3], [top + 991, (1 << 130) + 1], [top, top + 1], [top * 2 - 1, top]].each do |a, b|
              sim.poke('a', a)
              sim.poke('b', b)
              sim.evaluate
              expect([sim.peek('q'), sim.peek('r')]).to eq(a.divmod(b))
            end
          end
        end
      end
    end

    it "inverts the full width of a wide bus on #{backend}" do
      top = RHDL::HDL::BitwiseNot.to_circt_design(parameters: { width: 145 })
      [top.mlir, top.runtime_json].each do |text|
        with_sim(backend, text) do |sim|
          sim.poke('a', 1)
          sim.evaluate
          expect(sim.peek('y')).to eq((1 << 145) - 2)
        end
      end
    end

    [64, 128, 145].each do |width|
      it "retains the high bits of an i#{width} constant on #{backend}" do
        value = (1 << (width - 1)) + 17
        mlir = <<~MLIR
          hw.module @constant(out result: i#{width}) {
            %word = hw.constant #{value} : i#{width}
            hw.output %word : i#{width}
          }
        MLIR
        json = RHDL::Sim::Native::IR.sim_json(strict_import(mlir).first, backend: backend)
        [mlir, json].each do |text|
          with_sim(backend, text) do |sim|
            sim.evaluate
            expect(sim.peek('result')).to eq(value)
          end
        end
      end
    end

    it "preserves wide named and indexed MLIR I/O on #{backend}" do
      top = stub_const('DesignWide', Class.new(RHDL::Sim::Component))
      widths = [64, 65, 80, 128, 145]
      widths.each do |w|
        top.input :"a#{w}", width: w
        top.output :"y#{w}", width: w
      end
      top.behavior do
        widths.each { |w| send(:"y#{w}") <= send(:"a#{w}") }
      end
      [top.to_mlir_hierarchy, top.to_circt_runtime_json].each do |text|
        with_sim(backend, text) do |sim|
          widths.each do |w|
            value = (1 << (w - 1)) + 17
            sim.poke("a#{w}", value)
            sim.evaluate
            expect(sim.peek_by_idx(sim.get_signal_idx("y#{w}"))).to eq(value)
            sim.poke_by_idx(sim.get_signal_idx("a#{w}"), value + 1)
            sim.evaluate
            expect(sim.peek("y#{w}")).to eq(value + 1)
          end
        end
      end
    end
  end
end
