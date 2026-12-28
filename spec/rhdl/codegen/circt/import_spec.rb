# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RHDL::Codegen::CIRCT::Import do
  def with_import_expr_caches
    previous_signature_cache = Thread.current[:rhdl_circt_import_expr_signature_cache]
    previous_signature_active = Thread.current[:rhdl_circt_import_expr_signature_active]
    previous_simplify_cache = Thread.current[:rhdl_circt_import_simplify_expr_cache]
    previous_simplify_active = Thread.current[:rhdl_circt_import_simplify_expr_active]
    previous_equivalent_cache = Thread.current[:rhdl_circt_import_expr_equivalent_cache]

    Thread.current[:rhdl_circt_import_expr_signature_cache] = {}
    Thread.current[:rhdl_circt_import_expr_signature_active] = {}
    Thread.current[:rhdl_circt_import_simplify_expr_cache] = {}
    Thread.current[:rhdl_circt_import_simplify_expr_active] = {}
    Thread.current[:rhdl_circt_import_expr_equivalent_cache] = {}
    yield
  ensure
    Thread.current[:rhdl_circt_import_expr_signature_cache] = previous_signature_cache
    Thread.current[:rhdl_circt_import_expr_signature_active] = previous_signature_active
    Thread.current[:rhdl_circt_import_simplify_expr_cache] = previous_simplify_cache
    Thread.current[:rhdl_circt_import_simplify_expr_active] = previous_simplify_active
    Thread.current[:rhdl_circt_import_expr_equivalent_cache] = previous_equivalent_cache
  end

  describe '.from_mlir' do
    it 'compares shared LLHD loop arguments without expanding their expression trees', timeout: 5 do
      with_import_expr_caches do
        ir = RHDL::Codegen::CIRCT::IR
        state_key = lambda do |name|
          expr = ir::Signal.new(name: name, width: 8)
          32.times { expr = ir::BinaryOp.new(op: :+, left: expr, right: expr, width: 8) }
          expect(described_class.send(:llhd_state_key_expr?, expr)).to be(true)
          described_class.send(:llhd_block_state_key, current_label: 'loop',
                               block: { args: [{ name: '%arg' }], instructions: [] },
                               value_map: { '%arg' => expr })
        end
        visited = Set.new([state_key.call('x')])
        expect(visited.include?(state_key.call('x'))).to be(true)
        expect(visited.include?(state_key.call('y'))).to be(false)
      end
    end

    it 'imports combinational and sequential modules' do
      mlir = <<~MLIR
        hw.module @adder(%a: i8, %b: i8) -> (y: i8) {
          %eq = comb.icmp eq %a, %b : i8
          %sum = comb.add %a, %b : i8
          %out = comb.mux %eq, %sum, %b : i8
          hw.output %out : i8
        }

        hw.module @regwrap(%d: i8, %clk: i1) -> (q: i8) {
          %q = seq.compreg %d, %clk : i8
          hw.output %q : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.map(&:name)).to eq(%w[adder regwrap])

      adder = result.modules.find { |m| m.name == 'adder' }
      expect(adder.assigns.length).to eq(1)
      expect(adder.assigns.first.target).to eq('y')
      expect(adder.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
      expect(adder.assigns.first.expr.when_true.left.width).to eq(8)
      expect(adder.assigns.first.expr.when_true.right.width).to eq(8)

      regwrap = result.modules.find { |m| m.name == 'regwrap' }
      expect(regwrap.regs.map(&:name)).to include('q')
      process = regwrap.processes.first
      expect(process).to be_a(RHDL::Codegen::CIRCT::IR::Process)
      expect(process.clocked).to be(true)
      expect(process.clock).to eq('clk')
      expect(process.statements.first).to be_a(RHDL::Codegen::CIRCT::IR::SeqAssign)
      expect(process.statements.first.expr.width).to eq(8)
    end

    it 'does not intern same-named signals across different modules' do
      mlir = <<~MLIR
        hw.module @first(%a: i1) -> (y: i1) {
          hw.output %a : i1
        }

        hw.module @second(%a: i1) -> (y: i1) {
          hw.output %a : i1
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)

      first = result.modules.find { |mod| mod.name == 'first' }
      second = result.modules.find { |mod| mod.name == 'second' }
      first_signal = first.assigns.first.expr
      second_signal = second.assigns.first.expr

      aggregate_failures do
        expect(first_signal).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
        expect(second_signal).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
        expect(first_signal.name).to eq('a')
        expect(second_signal.name).to eq('a')
        expect(first_signal).not_to equal(second_signal)
      end
    end

    it 'imports comb.parity and ignores llhd.halt in strict mode' do
      mlir = <<~MLIR
        hw.module @parity_mod(%a: i2) -> (y: i1) {
          %p = comb.parity %a : i2
          llhd.halt
          hw.output %p : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      mod = result.modules.first
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(mod.assigns.first.expr.op).to eq(:^)
    end

    it 'builds balanced mux depth for dynamic array selects' do
      const_lines = (0...64).map { |idx| "  %c#{idx} = hw.constant #{idx} : i8" }.join("\n")
      elem_tokens = (0...64).map { |idx| "%c#{idx}" }.join(', ')

      mlir = <<~MLIR
        hw.module @array_sel(%idx: i6) -> (y: i8) {
      #{const_lines}
          %arr = hw.array_create #{elem_tokens} : i8
          %v = hw.array_get %arr[%idx] : !hw.array<64xi8>, i6
          hw.output %v : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      mod = result.modules.first
      expr = mod.assigns.first.expr

      mux_depth = lambda do |node|
        next 0 unless node.is_a?(RHDL::Codegen::CIRCT::IR::Mux)

        1 + [mux_depth.call(node.when_true), mux_depth.call(node.when_false)].max
      end
      expect(mux_depth.call(expr)).to be <= 20
    end

    it 'preserves arbitrary dynamic reads beyond 512 literal array elements' do
      mlir = <<~MLIR
        hw.module @large_table(%index: i10) -> (y: i10) {
          %table = hw.aggregate_constant [#{1023.downto(0).map { |n| "#{n} : i10" }.join(', ')}] : !hw.array<1024xi10>
          %entry = hw.array_get %table[%index] : !hw.array<1024xi10>, i10
          hw.output %entry : i10
        }
      MLIR
      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      node = result.modules.first.assigns.first.expr
      while node.is_a?(RHDL::Codegen::CIRCT::IR::Mux)
        condition = node.condition
        match = 900.public_send(condition.op, condition.right.value)
        node = match ? node.when_true : node.when_false
      end
      expect(node.value).to eq(900)
    end

    it 'holds each packed array element when a conditional indexed write is disabled' do
      ir = RHDL::Codegen::CIRCT::IR
      memory = described_class::ArrayForwardRef.new(token: '%mem', name: 'mem', length: 128, element_width: 2)
      enable = ir::Signal.new(name: 'wren', width: 1)
      write = described_class::ArrayWriteCandidate.new(
        base_value: memory, base_token: '%mem', base_name: 'mem', length: 128, element_width: 2,
        index_expr: ir::Signal.new(name: 'addr', width: 7),
        new_element: ir::Signal.new(name: 'data', width: 2), enable_expr: enable
      )

      elements = described_class.send(:array_elements_from_value, write, length: 128, element_width: 2)
      expect(elements[33].condition).to equal(enable)
      expect(elements[33].when_false).to have_attributes(base: have_attributes(name: 'mem'), range: 66..67)
      expect(elements[33].when_true.when_true.name).to eq('data')
    end

    let(:clearable_ram_mlir) do
      <<~MLIR
        hw.module @ram(%clk: i1, %clear: i1, %flush: i1, %en: i1, %wr: i10, %rd: i10, %data: i32) -> (q: i32) {
          %time = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %zero = hw.constant 0 : i32768
          %empty = hw.bitcast %zero : (i32768) -> !hw.array<1024xi32>
          %mem = llhd.sig %empty : !hw.array<1024xi32>
          %p:2 = llhd.process -> !hw.array<1024xi32>, i1 {
            cf.br ^bb1(%empty, %false : !hw.array<1024xi32>, i1)
          ^bb1(%next: !hw.array<1024xi32>, %valid: i1):
            llhd.wait yield (%next, %valid : !hw.array<1024xi32>, i1), (%clk : i1), ^bb2(%clk : i1)
          ^bb2(%prev: i1):
            %lo = comb.xor bin %prev, %true : i1
            %edge = comb.and bin %lo, %clk : i1
            cf.cond_br %edge, ^bb3, ^bb1(%probe, %false : !hw.array<1024xi32>, i1)
          ^bb3:
            cf.cond_br %clear, ^bb1(%empty, %true : !hw.array<1024xi32>, i1), ^bb4
          ^bb4:
            cf.cond_br %flush, ^bb1(%empty, %true : !hw.array<1024xi32>, i1), ^bb5
          ^bb5:
            %updated = hw.array_inject %probe[%wr], %data : !hw.array<1024xi32>, i10
            cf.br ^bb1(%updated, %en : !hw.array<1024xi32>, i1)
          }
          llhd.drv %mem, %p#0 after %time if %p#1 : !hw.array<1024xi32>
          %probe = llhd.prb %mem : !hw.array<1024xi32>
          %read = hw.array_get %probe[%rd] : !hw.array<1024xi32>, i10
          hw.output %read : i32
        }
      MLIR
    end

    it 'lowers a clearable LLHD RAM with a forward probe to one indexed memory port' do
      result = described_class.from_mlir(clearable_ram_mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      mod = result.modules.first
      expect(mod.memories).to contain_exactly(have_attributes(name: 'mem', depth: 1024, width: 32))
      expect(mod.write_ports).to contain_exactly(have_attributes(memory: 'mem', clock: 'clk'))
      read = mod.assigns.first.expr
      expect(read.when_true).to have_attributes(memory: 'mem', addr: have_attributes(name: 'rd'))
      expect(read.when_false.value).to eq(0)
      expect(mod.regs.map(&:width).max).to be <= 64

      emitted = RHDL::Codegen::CIRCT::MLIR.generate(result.modules)
      expect(emitted).to include('seq.firmem.read_port', 'seq.firmem.write_port')
      expect(emitted).not_to include('i32768')
    end

    it 'preserves both nested RAM clears and suppresses writes on either clear' do
      result = RHDL::Codegen::CIRCT::Raise.to_components(clearable_ram_mlir, namespace: Module.new, top: 'ram', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      ram = result.components.fetch('ram').new
      ram.set_input(:wr, 700)
      ram.set_input(:rd, 700)
      cycle = lambda do |clear: 0, flush: 0, en: 0, data: 0|
        ram.set_input(:clear, clear)
        ram.set_input(:flush, flush)
        ram.set_input(:en, en)
        ram.set_input(:data, data)
        [0, 1, 0].each do |clk|
          ram.set_input(:clk, clk)
          ram.propagate
        end
        ram.get_output(:q)
      end

      expect(cycle.call(en: 1, data: 45)).to eq(45)
      expect(cycle.call(data: 99)).to eq(45)
      expect(cycle.call(flush: 1, data: 89)).to eq(0)
      expect(cycle.call(en: 1, data: 67)).to eq(67)
      expect(cycle.call(clear: 1, en: 1, data: 52)).to eq(0)
    end

    it 'imports modules with multiline hw.module signatures' do
      mlir = <<~MLIR
        hw.module @wide_adder(
          %a: i8,
          %b: i8
        ) -> (
          y: i8
        ) {
          %sum = comb.add %a, %b : i8
          hw.output %sum : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)

      mod = result.modules.first
      expect(mod.name).to eq('wide_adder')
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(mod.assigns.first.expr.left.width).to eq(8)
      expect(mod.assigns.first.expr.right.width).to eq(8)
    end

    it 'imports hw.module headers with attributes blocks' do
      mlir = <<~MLIR
        hw.module @attr_mod(%a: i8) -> (y: i8) attributes {output_file = "attr_mod.sv"} {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('attr_mod')
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.name).to eq('a')
      expect(mod.assigns.first.expr.width).to eq(8)
    end

    it 'imports hw.module headers with multiline attributes blocks' do
      mlir = <<~MLIR
        hw.module @attr_multiline(
          %a: i8
        ) -> (
          y: i8
        )
        attributes {
          output_file = "attr_multiline.sv"
        } {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('attr_multiline')
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.name).to eq('a')
      expect(mod.assigns.first.expr.width).to eq(8)
    end

    it 'imports hw.module headers with nested attribute dictionaries' do
      mlir = <<~MLIR
        hw.module @attr_nested(%a: i8) -> (y: i8)
        attributes {
          output_file = "attr_nested.sv",
          sv.module.flags = { keep = true, note = "x,y" }
        } {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('attr_nested')
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.name).to eq('a')
      expect(mod.assigns.first.expr.width).to eq(8)
    end

    it 'imports parameterized hw.module headers' do
      mlir = <<~MLIR
        hw.module @param_mod<WIDTH: i32 = 8, ENABLE: i1 = 1>(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('param_mod')
      expect(mod.parameters).to eq({ 'WIDTH' => 8, 'ENABLE' => 1 })
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
    end

    it 'imports input/output ports with inline attributes' do
      mlir = <<~MLIR
        hw.module @port_attrs(%a: i8 {sv.namehint = "a"}) -> (y: i8 {sv.namehint = "y"}) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.ports.map(&:name)).to eq(%w[a y])
      expect(mod.ports.map(&:width)).to eq([8, 8])
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
    end

    it 'imports module ports with nested attribute dictionaries' do
      mlir = <<~MLIR
        hw.module @port_nested_attrs(
          %a: i8 {sv.meta = {keep = true, note = "a,b"}},
          %b: i8
        ) -> (
          y: i8 {sv.meta = {tag = "out"}}
        ) {
          %sum = comb.add %a, %b : i8
          hw.output %sum : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('port_nested_attrs')
      expect(mod.ports.map(&:name)).to eq(%w[a b y])
      expect(mod.ports.map(&:width)).to eq([8, 8, 8])
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
    end

    it 'imports ports when attribute strings include commas' do
      mlir = <<~MLIR
        hw.module @port_attr_commas(%a: i8 {sv.attributes = "keep,mark"}) -> (y: i8 {sv.attributes = "out,mark"}) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.name).to eq('port_attr_commas')
      expect(mod.ports.map(&:name)).to eq(%w[a y])
      expect(mod.ports.map(&:width)).to eq([8, 8])
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
    end

    it 'imports seq.compreg reset form into muxed sequential assignment' do
      mlir = <<~MLIR
        hw.module @reg_with_reset(%d: i8, %clk: i1, %rst: i1) -> (q: i8) {
          %c0 = hw.constant 0 : i8
          %q = seq.compreg %d, %clk reset %rst, %c0 : i8
          hw.output %q : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      mod = result.modules.first
      expect(mod.regs.length).to eq(1)
      expect(mod.regs.first.name).to eq('q')
      expect(mod.regs.first.reset_value).to eq(0)

      process = mod.processes.first
      expect(process.reset).to eq('rst')
      expect(process.reset_active_low).to be(false)
      expect(process.reset_values).to eq('q' => 0)
      stmt = process.statements.first
      expect(stmt).to be_a(RHDL::Codegen::CIRCT::IR::SeqAssign)
      expect(stmt.expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
      expect(stmt.expr.condition).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(stmt.expr.condition.name).to eq('rst')
      expect(stmt.expr.when_true).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(stmt.expr.when_true.value).to eq(0)
      expect(stmt.expr.when_false).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(stmt.expr.when_false.name).to eq('d')
    end

    it 'imports seq.compreg with trailing attributes' do
      mlir = <<~MLIR
        hw.module @reg_attr(%d: i8, %clk: i1, %rst: i1) -> (q: i8) {
          %c0 = hw.constant 0 : i8
          %q = seq.compreg %d, %clk reset %rst, %c0 {sv.namehint = "q"} : i8
          hw.output %q : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.first.regs.first.name).to eq('q')
      expect(result.modules.first.processes.first.statements.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
    end

    { 'negedge' => '!rst', 'posedge' => 'rst' }.each do |edge, condition|
      it "recovers nonzero LLHD #{edge} reset values only for registers assigned on reset" do
        Dir.mktmpdir do |dir|
          source = File.join(dir, 'bridge.v')
          path = File.join(dir, 'bridge.mlir')
          File.write(source, <<~VERILOG)
            module bridge(input clk, input rst, input [4:0] data,
                          output reg [4:0] state, output reg [4:0] held, output reg ready);
              always @(posedge clk or #{edge} rst)
                if (#{condition}) begin state <= 4; ready <= 1; end
                else begin state <= data; held <= state; ready <= 0; end
            endmodule
          VERILOG
          tool = RHDL::Codegen::CIRCT::Tooling.verilog_to_circt_mlir(verilog_path: source, out_path: path)
          expect(tool[:success]).to be(true), tool[:stderr]
          result = described_class.from_mlir(File.read(path), strict: true)
          expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
          process = result.modules.first.processes.first
          expect(process.reset).to eq('rst')
          expect(process.reset_active_low).to eq(edge == 'negedge')
          expect(process.reset_values).to eq('state' => 4, 'ready' => 1)

          raised = RHDL::Codegen::CIRCT::Raise.to_sources(result.modules.first, top: 'bridge', strict: true)
          scope = Module.new
          scope.module_eval(raised.sources.fetch('bridge'))
          # A seq.firreg carries reset per register. Reassemble the table
          # through the output operands and check that held has no reset.
          recompiled = scope.const_get(:Bridge).to_circt_nodes
          outputs = recompiled.assigns.filter_map do |a|
            [a.expr.name.to_s, a.target.to_s] if a.expr.is_a?(RHDL::Codegen::CIRCT::IR::Signal)
          end.to_h
          resets = recompiled.processes.select(&:reset)
          expect(resets).to all(have_attributes(reset_active_low: process.reset_active_low, reset: 'rst'))
          table = resets.flat_map { |entry| entry.reset_values.to_a }.to_h
          expect(table.transform_keys { |name| outputs.fetch(name.to_s, name.to_s) }).to eq(process.reset_values)
        end
      end
    end

    it 'samples the falling edge of a derived LLHD clock instead of the parent clock' do
      mlir = <<~MLIR
        hw.module @divider(in %clk : i1, in %d : i1, out y : i1) {
          %t = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %clock = seq.to_clock %clk
          %toggle = comb.xor %divided, %true : i1
          %divided = seq.firreg %toggle clock %clock : i1
          %q = llhd.sig %false : i1
          %p:2 = llhd.process -> i1, i1 {
            cf.br ^bb1(%false, %false : i1, i1)
          ^bb1(%v: i1, %e: i1):
            llhd.wait yield (%v, %e : i1, i1), (%divided : i1), ^bb2(%divided : i1)
          ^bb2(%prev: i1):
            %low = comb.xor bin %divided, %true : i1
            %fall = comb.and bin %prev, %low : i1
            cf.cond_br %fall, ^bb3, ^bb1(%false, %false : i1, i1)
          ^bb3:
            cf.br ^bb1(%d, %true : i1, i1)
          }
          llhd.drv %q, %p#0 after %t if %p#1 : i1
          %sample = llhd.prb %q : i1
          hw.output %sample : i1
        }
      MLIR
      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      mod = result.modules.first
      expect(mod.processes.first.clock).to eq('clk')
      clock = mod.processes.last.clock
      inversion = mod.assigns.find { |assign| assign.target.to_s == clock.to_s }
      expect(inversion&.expr).to be_a(RHDL::Codegen::CIRCT::IR::UnaryOp)
      expect(inversion.expr.op).to eq(:'~')
      expect(inversion.expr.operand.name).to eq('divided')
    end

    it 'captures active-low LLHD wait/reset metadata on imported clocked processes' do
      mlir = <<~MLIR
        hw.module @result_yield_bind(in %din : i1, in %clk : i1, in %rst_l : i1, in %se : i1, in %si : i1, out q : i1) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %q_sig = llhd.sig %false : i1
          %proc:2 = llhd.process -> i1, i1 {
            cf.br ^bb1(%clk, %rst_l, %false, %false : i1, i1, i1, i1)
          ^bb1(%prev_clk: i1, %prev_rst_l: i1, %value: i1, %enable: i1):
            llhd.wait yield (%value, %enable : i1, i1), (%clk, %rst_l : i1, i1), ^bb2(%prev_clk, %prev_rst_l : i1, i1)
          ^bb2(%seen_clk: i1, %seen_rst_l: i1):
            %edge_clk = comb.xor bin %seen_clk, %true : i1
            %posedge_clk = comb.and bin %edge_clk, %clk : i1
            %rst_low = comb.xor bin %rst_l, %true : i1
            %negedge_rst_l = comb.and bin %seen_rst_l, %rst_low : i1
            %trigger = comb.or bin %posedge_clk, %negedge_rst_l : i1
            cf.cond_br %trigger, ^bb3, ^bb1(%clk, %rst_l, %false, %false : i1, i1, i1, i1)
          ^bb3:
            %selected = comb.mux %se, %si, %din : i1
            %next_q = comb.and %rst_l, %selected : i1
            cf.br ^bb1(%clk, %rst_l, %next_q, %true : i1, i1, i1, i1)
          }
          llhd.drv %q_sig, %proc#0 after %t0 if %proc#1 : i1
          %q_value = llhd.prb %q_sig : i1
          hw.output %q_value : i1
        }
      MLIR

      # Edge recognition must not retain SSA names from a previous module.
      %w[rst_l reset_n].each do |name|
        source = mlir.gsub('rst_l', name)
        result = described_class.from_mlir(source, strict: true)
        expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

        process = result.modules.first.processes.first
        expect(process.clock).to eq('clk')
        expect(process.reset).to eq(name)
        expect(process.reset_active_low).to be(true)
        expect(process.reset_values.values).to eq([0])
      end
    end

    it 'seeds resultful LLHD entry block arguments from the process prologue branch' do
      mlir = <<~MLIR
        hw.module @entry_seeded(in %d : i1, in %clk : i1, out q : i1) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %q_sig = llhd.sig %false : i1
          %proc:2 = llhd.process -> i1, i1 {
            cf.br ^bb1(%clk, %false, %false : i1, i1, i1)
          ^bb1(%prev_clk: i1, %value: i1, %enable: i1):
            llhd.wait yield (%value, %enable : i1, i1), (%clk : i1), ^bb2(%prev_clk : i1)
          ^bb2(%seen_clk: i1):
            %edge = comb.xor bin %seen_clk, %true : i1
            %posedge = comb.and bin %edge, %clk : i1
            cf.cond_br %posedge, ^bb3, ^bb1(%clk, %false, %false : i1, i1, i1)
          ^bb3:
            cf.br ^bb1(%clk, %d, %true : i1, i1, i1)
          }
          llhd.drv %q_sig, %proc#0 after %t0 if %proc#1 : i1
          %q_value = llhd.prb %q_sig : i1
          hw.output %q_value : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      process = mod.processes.first
      expect(process.clock).to eq('clk')

      q_assign = nil
      collect_assign = lambda do |statements|
        Array(statements).each do |statement|
          case statement
          when RHDL::Codegen::CIRCT::IR::SeqAssign
            q_assign = statement if statement.target.to_s == 'q_sig'
          when RHDL::Codegen::CIRCT::IR::If
            collect_assign.call(statement.then_statements)
            collect_assign.call(statement.else_statements)
          end
        end
      end
      collect_assign.call(process.statements)

      expect(q_assign).not_to be_nil

      signal_names = lambda do |expr|
        case expr
        when RHDL::Codegen::CIRCT::IR::Signal
          [expr.name.to_s]
        when RHDL::Codegen::CIRCT::IR::Literal
          []
        when RHDL::Codegen::CIRCT::IR::UnaryOp
          signal_names.call(expr.operand)
        when RHDL::Codegen::CIRCT::IR::BinaryOp
          signal_names.call(expr.left) + signal_names.call(expr.right)
        when RHDL::Codegen::CIRCT::IR::Mux
          signal_names.call(expr.condition) + signal_names.call(expr.when_true) + signal_names.call(expr.when_false)
        when RHDL::Codegen::CIRCT::IR::Concat
          Array(expr.parts).flat_map { |part| signal_names.call(part) }
        when RHDL::Codegen::CIRCT::IR::Slice
          signal_names.call(expr.base)
        when RHDL::Codegen::CIRCT::IR::Resize
          signal_names.call(expr.expr)
        else
          []
        end
      end

      expect(signal_names.call(q_assign.expr)).to include('d')
    end

    it 'holds a clocked register when its LLHD drive enable is low' do
      mlir = <<~MLIR
        hw.module @conditional_write(in %we : i1, in %d : i1, in %clk : i1, out q : i1) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %q_sig = llhd.sig %false : i1
          %proc:2 = llhd.process -> i1, i1 {
            cf.br ^bb1(%clk, %false, %false : i1, i1, i1)
          ^bb1(%prev_clk: i1, %value: i1, %enable: i1):
            llhd.wait yield (%value, %enable : i1, i1), (%clk : i1), ^bb2(%prev_clk : i1)
          ^bb2(%seen_clk: i1):
            %edge = comb.xor bin %seen_clk, %true : i1
            %posedge = comb.and bin %edge, %clk : i1
            cf.cond_br %posedge, ^bb3, ^bb1(%clk, %false, %false : i1, i1, i1)
          ^bb3:
            cf.br ^bb1(%clk, %d, %we : i1, i1, i1)
          }
          llhd.drv %q_sig, %proc#0 after %t0 if %proc#1 : i1
          %q_value = llhd.prb %q_sig : i1
          hw.output %q_value : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      statement = result.modules.first.processes.first.statements.first
      expect(statement).to be_a(RHDL::Codegen::CIRCT::IR::If)
      expect(statement.condition.name).to eq('we')
      expect(statement.then_statements.first.expr.name).to eq('d')
      expect(statement.else_statements).to be_empty
    end

    it 'folds a one-shot LLHD register loop into a power-on value', timeout: 10 do
      mlir = <<~MLIR
        hw.module @init_bits(in %clk : i1, in %d : i8, out y : i8) {
          %time = llhd.constant_time <0ns, 1d, 0e>
          %zero = hw.constant 0 : i8
          %seed = hw.constant 128 : i8
          %one = hw.constant 1 : i8
          %limit = hw.constant 4 : i8
          %true = hw.constant true
          %q = llhd.sig %seed : i8
          %old = llhd.prb %q : i8
          %init:2 = llhd.process -> i8, i1 {
            cf.br ^bb1(%zero, %old : i8, i8)
          ^bb1(%i: i8, %bits: i8):
            %more = comb.icmp ult %i, %limit : i8
            cf.cond_br %more, ^bb2, ^bb3
          ^bb2:
            %mask = comb.shl %one, %i : i8
            %set = comb.or %bits, %mask : i8
            %next = comb.add %i, %one : i8
            cf.br ^bb1(%next, %set : i8, i8)
          ^bb3:
            llhd.halt %bits, %true : i8, i1
          }
          llhd.drv %q, %init#0 after %time if %init#1 : i8
          %clock = seq.to_clock %clk
          %reg = seq.firreg %d clock %clock {name = "q"} : i8
          llhd.drv %q, %reg after %time : i8
          hw.output %old : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      mod = result.modules.first
      expect(mod.regs.map(&:initial_value)).to eq([0x8f])
      expect(mod.processes.map(&:reset)).to eq([nil])
    end

    it 'retains one-shot array updates across intervening drives and a later seq.firreg' do
      mlir = <<~MLIR
        hw.module @resultful_array_init(in %clk : i1, in %rd : i1, out y : i8) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %c0_i32 = hw.constant 0 : i32
          %c1_i32 = hw.constant 1 : i32
          %c2_i32 = hw.constant 2 : i32
          %c0_i8 = hw.constant 0 : i8
          %c42_i8 = hw.constant 42 : i8
          %true = hw.constant true
          %false = hw.constant false
          %zero_arr = hw.aggregate_constant [0 : i8, 0 : i8] : !hw.array<2xi8>
          %q_sig = llhd.sig %c0_i8 : i8
          %mem = llhd.sig %zero_arr : !hw.array<2xi8>
          %proc:3 = llhd.process -> i32, !hw.array<2xi8>, i1 {
            cf.br ^bb1(%c0_i32, %zero_arr, %false : i32, !hw.array<2xi8>, i1)
          ^bb1(%i: i32, %acc: !hw.array<2xi8>, %done: i1):
            %lt = comb.icmp slt %i, %c2_i32 : i32
            cf.cond_br %lt, ^bb2, ^bb3
          ^bb2:
            %idx = comb.extract %i from 0 : (i32) -> i1
            %off = comb.extract %i from 0 : (i32) -> i8
            %data = comb.add %c42_i8, %off : i8
            %next = hw.array_inject %acc[%idx], %data : !hw.array<2xi8>, i1
            %i_next = comb.add %i, %c1_i32 : i32
            cf.br ^bb1(%i_next, %next, %true : i32, !hw.array<2xi8>, i1)
          ^bb3:
            llhd.halt %i, %acc, %done : i32, !hw.array<2xi8>, i1
          }
          llhd.drv %q_sig, %c0_i8 after %t0 : i8
          llhd.drv %mem, %proc#1 after %t0 if %proc#2 : !hw.array<2xi8>
          %read = hw.array_get %mem[%rd] : !hw.array<2xi8>, i1
          %next_arr = hw.array_inject %mem[%rd], %c0_i8 : !hw.array<2xi8>, i1
          %clock = seq.to_clock %clk
          %mem_next = seq.firreg %next_arr clock %clock : !hw.array<2xi8>
          llhd.drv %mem, %mem_next after %t0 : !hw.array<2xi8>
          hw.output %read : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.regs.find { |reg| reg.name == 'mem_next' }.initial_value).to eq(0x2b2a)
      expect(mod.assigns.map(&:target)).to include('q_sig', 'y')
      y_assign = mod.assigns.find { |assign| assign.target == 'y' }
      expect(y_assign).not_to be_nil
      expect(y_assign.expr.width).to eq(8)
    end

    it 'preserves resultful llhd array-copy loops through arg-less helper blocks' do
      mlir = <<~MLIR
        hw.module @shadow_loop(in %clk : i1, in %din : i8, out y : i8) {
          %t0 = llhd.constant_time <0ns, 0d, 1e>
          %c0_i32 = hw.constant 0 : i32
          %c1_i32 = hw.constant 1 : i32
          %c2_i32 = hw.constant 2 : i32
          %c0_i8 = hw.constant 0 : i8
          %true = hw.constant true
          %false = hw.constant false
          %zero_arr = hw.aggregate_constant [0 : i8, 0 : i8] : !hw.array<2xi8>
          %state = llhd.sig %c0_i8 : i8
          %arr = llhd.sig %zero_arr : !hw.array<2xi8>
          %probe_arr = llhd.prb %arr : !hw.array<2xi8>
          %proc:4 = llhd.process -> i8, i1, !hw.array<2xi8>, i1 {
            cf.br ^bb1(%clk, %c0_i8, %false, %zero_arr, %false : i1, i8, i1, !hw.array<2xi8>, i1)
          ^bb1(%prev_clk: i1, %data: i8, %en: i1, %acc: !hw.array<2xi8>, %done: i1):
            llhd.wait yield (%data, %en, %acc, %done : i8, i1, !hw.array<2xi8>, i1), (%clk : i1), ^bb2(%prev_clk : i1)
          ^bb2(%seen_clk: i1):
            %edge = comb.xor bin %seen_clk, %true : i1
            %posedge = comb.and bin %edge, %clk : i1
            cf.cond_br %posedge, ^bb3(%c0_i32, %probe_arr, %false : i32, !hw.array<2xi8>, i1), ^bb1(%clk, %c0_i8, %false, %probe_arr, %false : i1, i8, i1, !hw.array<2xi8>, i1)
          ^bb3(%i: i32, %loop_acc: !hw.array<2xi8>, %loop_done: i1):
            %lt = comb.icmp slt %i, %c2_i32 : i32
            cf.cond_br %lt, ^bb4, ^bb1(%clk, %din, %true, %loop_acc, %loop_done : i1, i8, i1, !hw.array<2xi8>, i1)
          ^bb4:
            %bit = comb.extract %i from 0 : (i32) -> i1
            %next_arr = hw.array_inject %loop_acc[%bit], %din : !hw.array<2xi8>, i1
            %next_idx = comb.add %i, %c1_i32 : i32
            cf.br ^bb3(%next_idx, %next_arr, %true : i32, !hw.array<2xi8>, i1)
          }
          llhd.drv %state, %proc#0 after %t0 if %proc#1 : i8
          llhd.drv %arr, %proc#2 after %t0 if %proc#3 : !hw.array<2xi8>
          %read = hw.array_get %arr[%false] : !hw.array<2xi8>, i1
          hw.output %read : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      process = mod.processes.first
      expect(process.clock).to eq('clk')

      seq_assigns = []
      collect_assigns = lambda do |statements|
        Array(statements).each do |statement|
          case statement
          when RHDL::Codegen::CIRCT::IR::SeqAssign
            seq_assigns << statement
          when RHDL::Codegen::CIRCT::IR::If
            collect_assigns.call(statement.then_statements)
            collect_assigns.call(statement.else_statements)
          end
        end
      end
      collect_assigns.call(process.statements)

      state_assign = seq_assigns.find { |statement| statement.target.to_s == 'state' }
      arr_assign = seq_assigns.find { |statement| statement.target.to_s == 'arr' }
      expect(state_assign).not_to be_nil
      expect(arr_assign).not_to be_nil

      signal_names = lambda do |expr|
        case expr
        when RHDL::Codegen::CIRCT::IR::Signal
          [expr.name.to_s]
        when RHDL::Codegen::CIRCT::IR::Literal
          []
        when RHDL::Codegen::CIRCT::IR::UnaryOp
          signal_names.call(expr.operand)
        when RHDL::Codegen::CIRCT::IR::BinaryOp
          signal_names.call(expr.left) + signal_names.call(expr.right)
        when RHDL::Codegen::CIRCT::IR::Mux
          signal_names.call(expr.condition) + signal_names.call(expr.when_true) + signal_names.call(expr.when_false)
        when RHDL::Codegen::CIRCT::IR::Concat
          Array(expr.parts).flat_map { |part| signal_names.call(part) }
        when RHDL::Codegen::CIRCT::IR::Slice
          signal_names.call(expr.base)
        when RHDL::Codegen::CIRCT::IR::Resize
          signal_names.call(expr.expr)
        else
          []
        end
      end

      expect(signal_names.call(state_assign.expr)).to include('din')
      expect(signal_names.call(arr_assign.expr)).to include('din')
    end

    it 'imports 1,024-iteration resultful LLHD clear loops without falling back to the generic process parser' do
      mlir = <<~MLIR
        hw.module @long_resultful_clear(in %clk : i1, in %aclr : i1, out y : i4) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %c0_i4 = hw.constant 0 : i4
          %c0_i10 = hw.constant 0 : i10
          %c-1_i10 = hw.constant -1 : i10
          %c0_i22 = hw.constant 0 : i22
          %c0_i32 = hw.constant 0 : i32
          %c1_i32 = hw.constant 1 : i32
          %c1023_i32 = hw.constant 1023 : i32
          %c1024_i32 = hw.constant 1024 : i32
          %c0_i4096 = hw.constant 0 : i4096
          %zero_arr = hw.bitcast %c0_i4096 : (i4096) -> !hw.array<1024xi4>
          %mem = llhd.sig %zero_arr : !hw.array<1024xi4>
          %proc:4 = llhd.process -> i32, i1, !hw.array<1024xi4>, i1 {
            cf.br ^bb1(%clk, %aclr, %c0_i32, %false, %zero_arr, %false : i1, i1, i32, i1, !hw.array<1024xi4>, i1)
          ^bb1(%prev_clk: i1, %prev_aclr: i1, %idx: i32, %en: i1, %acc: !hw.array<1024xi4>, %done: i1):
            llhd.wait yield (%idx, %en, %acc, %done : i32, i1, !hw.array<1024xi4>, i1), (%clk, %aclr : i1, i1), ^bb2(%prev_clk, %prev_aclr : i1, i1)
          ^bb2(%seen_clk: i1, %seen_aclr: i1):
            %clk_edge_n = comb.xor bin %seen_clk, %true : i1
            %posedge_clk = comb.and bin %clk_edge_n, %clk : i1
            %aclr_edge_n = comb.xor bin %seen_aclr, %true : i1
            %posedge_aclr = comb.and bin %aclr_edge_n, %aclr : i1
            %trigger = comb.or bin %posedge_clk, %posedge_aclr : i1
            cf.cond_br %trigger, ^bb3, ^bb1(%clk, %aclr, %c0_i32, %false, %zero_arr, %false : i1, i1, i32, i1, !hw.array<1024xi4>, i1)
          ^bb3:
            cf.cond_br %aclr, ^bb4(%c0_i32, %zero_arr, %false : i32, !hw.array<1024xi4>, i1), ^bb1(%clk, %aclr, %c0_i32, %false, %zero_arr, %false : i1, i1, i32, i1, !hw.array<1024xi4>, i1)
          ^bb4(%loop_i: i32, %loop_acc: !hw.array<1024xi4>, %loop_done: i1):
            %lt = comb.icmp slt %loop_i, %c1024_i32 : i32
            cf.cond_br %lt, ^bb5, ^bb1(%clk, %aclr, %loop_i, %true, %loop_acc, %loop_done : i1, i1, i32, i1, !hw.array<1024xi4>, i1)
          ^bb5:
            %mirror = comb.sub %c1023_i32, %loop_i : i32
            %high = comb.extract %mirror from 10 : (i32) -> i22
            %in_range = comb.icmp eq %high, %c0_i22 : i22
            %low = comb.extract %mirror from 0 : (i32) -> i10
            %slot = comb.mux %in_range, %low, %c-1_i10 : i10
            %next_acc = hw.array_inject %loop_acc[%slot], %c0_i4 : !hw.array<1024xi4>, i10
            %next_i = comb.add %loop_i, %c1_i32 : i32
            cf.br ^bb4(%next_i, %next_acc, %true : i32, !hw.array<1024xi4>, i1)
          }
          llhd.drv %mem, %proc#2 after %t0 if %proc#3 : !hw.array<1024xi4>
          %read = hw.array_get %mem[%false] : !hw.array<1024xi4>, i1
          hw.output %read : i4
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      process = mod.processes.first
      expect(process.clock).to eq('clk')

      seq_assigns = []
      collect_assigns = lambda do |statements|
        Array(statements).each do |statement|
          case statement
          when RHDL::Codegen::CIRCT::IR::SeqAssign
            seq_assigns << statement
          when RHDL::Codegen::CIRCT::IR::If
            collect_assigns.call(statement.then_statements)
            collect_assigns.call(statement.else_statements)
          end
        end
      end
      collect_assigns.call(process.statements)

      expect(seq_assigns.map { |statement| statement.target.to_s }).to include('mem')

      contains_array_forward_ref = lambda do |node|
        case node
        when RHDL::Codegen::CIRCT::Import::ArrayForwardRef
          true
        when Array
          node.any? { |item| contains_array_forward_ref.call(item) }
        when Hash
          node.any? { |key, value| contains_array_forward_ref.call(key) || contains_array_forward_ref.call(value) }
        else
          node.respond_to?(:instance_variables) &&
            node.instance_variables.any? { |ivar| contains_array_forward_ref.call(node.instance_variable_get(ivar)) }
        end
      end

      expect(contains_array_forward_ref.call(process)).to be(false)
    end

    it 'propagates an interrupted LLHD import without retrying the generic process parser' do
      allow(described_class).to receive(:resolve_llhd_stop_env).and_raise(Timeout::Error, 'cancelled')
      expect { described_class.from_mlir(last_match_loop, strict: true) }.to raise_error(Timeout::Error, 'cancelled')
    end

    let(:last_match_loop) do
      # Enumerating the paths through 14 independent updates used to exhaust
      # the block budget and silently discard the later control-flow arms.
      <<~MLIR
        hw.module @last_match(in %clk : i1, in %sel : i14, out y : i4) {
          %t = llhd.constant_time <0ns, 1d, 0e>
          %one = hw.constant 1 : i4
          %zero = hw.constant 0 : i4
          %end = hw.constant 14 : i4
          %true = hw.constant true
          %q = llhd.sig %zero : i4
          %proc:2 = llhd.process -> i4, i1 {
            cf.br ^bb1(%clk, %zero, %true : i1, i4, i1)
          ^bb1(%prev: i1, %out: i4, %en: i1):
            llhd.wait yield (%out, %en : i4, i1), (%clk : i1), ^bb2(%prev : i1)
          ^bb2(%last: i1):
            %inv = comb.xor bin %last, %true : i1
            %edge = comb.and bin %inv, %clk : i1
            cf.cond_br %edge, ^bb3(%zero, %zero : i4, i4), ^bb1(%clk, %zero, %true : i1, i4, i1)
          ^bb3(%i: i4, %acc: i4):
            %lt = comb.icmp ult %i, %end : i4
            cf.cond_br %lt, ^bb4, ^bb1(%clk, %acc, %true : i1, i4, i1)
          ^bb4:
            %wide = comb.concat %zero, %zero, %i : i4, i4, i4
            %pad = hw.constant 0 : i2
            %amount = comb.concat %pad, %wide : i2, i12
            %shifted = comb.shru %sel, %amount : i14
            %match = comb.extract %shifted from 0 : (i14) -> i1
            cf.cond_br %match, ^bb5, ^bb6(%acc : i4)
          ^bb5:
            cf.br ^bb6(%i : i4)
          ^bb6(%next: i4):
            %inc = comb.add %i, %one : i4
            cf.br ^bb3(%inc, %next : i4, i4)
          }
          llhd.drv %q, %proc#0 after %t if %proc#1 : i4
          hw.output %q : i4
        }
      MLIR
    end

    it 'merges conditional loop updates before following the shared continuation' do
      expect_last_match_priority(last_match_loop)
    end

    it 'joins both sides of a diamond before the next loop iteration' do
      mlir = last_match_loop.sub('^bb5, ^bb6(%acc : i4)', '^bb5, ^bb7')
                           .sub('^bb6(%next: i4):', "^bb7:\n      cf.br ^bb6(%acc : i4)\n    ^bb6(%next: i4):")
      expect_last_match_priority(mlir)
    end

    it 'joins nested arms at their common continuation' do
      mlir = last_match_loop.sub('^bb5, ^bb6(%acc : i4)', '^bb5, ^bb7')
                           .sub('^bb6(%next: i4):', <<~BRANCH)
                             ^bb7:
                               cf.cond_br %match, ^bb8, ^bb6(%acc : i4)
                             ^bb8:
                               cf.br ^bb6(%acc : i4)
                             ^bb6(%next: i4):
                           BRANCH
      expect_last_match_priority(mlir)
    end

    def expect_last_match_priority(mlir)
      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expr = result.modules.first.processes.first.statements.first.expr
      13.downto(1) do |index|
        expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
        expect(expr.when_true.value).to eq(index)
        expr = expr.when_false
      end
      expect(expr.value).to eq(0)
    end

    it 'prunes literal branches in short resultful LLHD concat-counted loops' do
      mlir = <<~MLIR
        hw.module @short_concat_loop(in %clk : i1, in %sel : i2, out y : i2) {
          %t0 = llhd.constant_time <0ns, 1d, 0e>
          %true = hw.constant true
          %false = hw.constant false
          %c0_i2 = hw.constant 0 : i2
          %c1_i2 = hw.constant 1 : i2
          %c0_i3 = hw.constant 0 : i3
          %c1_i3 = hw.constant 1 : i3
          %c3_i3 = hw.constant 3 : i3
          %c0_i29 = hw.constant 0 : i29
          %c4_i32 = hw.constant 4 : i32
          %c-1_i2 = hw.constant -1 : i2
          %zero_arr = hw.aggregate_constant [0 : i2, 0 : i2, 0 : i2, 0 : i2] : !hw.array<4xi2>
          %arr = llhd.sig %zero_arr : !hw.array<4xi2>
          %proc:3 = llhd.process -> i3, !hw.array<4xi2>, i1 {
            cf.br ^bb1(%clk, %c0_i3, %zero_arr, %false : i1, i3, !hw.array<4xi2>, i1)
          ^bb1(%prev_clk: i1, %idx: i3, %acc: !hw.array<4xi2>, %enable: i1):
            llhd.wait yield (%idx, %acc, %enable : i3, !hw.array<4xi2>, i1), (%clk : i1), ^bb2(%prev_clk : i1)
          ^bb2(%seen_clk: i1):
            %edge = comb.xor bin %seen_clk, %true : i1
            %posedge = comb.and bin %edge, %clk : i1
            cf.cond_br %posedge, ^bb3(%c0_i3, %zero_arr, %false : i3, !hw.array<4xi2>, i1), ^bb1(%clk, %c0_i3, %zero_arr, %false : i1, i3, !hw.array<4xi2>, i1)
          ^bb3(%loop_i: i3, %loop_acc: !hw.array<4xi2>, %loop_enable: i1):
            %wide_i = comb.concat %c0_i29, %loop_i : i29, i3
            %lt = comb.icmp ult %wide_i, %c4_i32 : i32
            cf.cond_br %lt, ^bb4, ^bb1(%clk, %loop_i, %loop_acc, %loop_enable : i1, i3, !hw.array<4xi2>, i1)
          ^bb4:
            %mirror = comb.sub %c3_i3, %loop_i : i3
            %high = comb.extract %mirror from 2 : (i3) -> i1
            %in_range = comb.xor %high, %true : i1
            %low = comb.extract %mirror from 0 : (i3) -> i2
            %slot = comb.mux %in_range, %low, %c-1_i2 : i2
            %next_acc = hw.array_inject %loop_acc[%slot], %slot : !hw.array<4xi2>, i2
            %next_i = comb.add %loop_i, %c1_i3 : i3
            cf.br ^bb3(%next_i, %next_acc, %true : i3, !hw.array<4xi2>, i1)
          }
          llhd.drv %arr, %proc#1 after %t0 if %proc#2 : !hw.array<4xi2>
          %read = hw.array_get %arr[%sel] : !hw.array<4xi2>, i2
          hw.output %read : i2
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      process = mod.processes.first
      expect(process.clock).to eq('clk')

      seq_assigns = []
      collect_assigns = lambda do |statements|
        Array(statements).each do |statement|
          case statement
          when RHDL::Codegen::CIRCT::IR::SeqAssign
            seq_assigns << statement
          when RHDL::Codegen::CIRCT::IR::If
            collect_assigns.call(statement.then_statements)
            collect_assigns.call(statement.else_statements)
          end
        end
      end
      collect_assigns.call(process.statements)

      expect(seq_assigns.map { |statement| statement.target.to_s }).to include('arr')
    end

    it 'captures implicit active-low reset wrappers around seq.compreg state' do
      mlir = <<~MLIR
        hw.module @dffrl_async(in %din : i1, in %clk : i1, in %rst_l : i1, in %se : i1, in %si : i1, out q : i1, out so : i1) {
          %clock = seq.to_clock %clk
          %c0 = hw.constant 0 : i1
          %c1 = hw.constant 1 : i1
          %clk_gate = comb.and %c1, %clk : i1
          %rst_not = comb.xor %rst_l, %c1 : i1
          %rst_gate = comb.and %c0, %rst_not : i1
          %trigger = comb.or %clk_gate, %rst_gate : i1
          %armed = comb.mux %trigger, %c1, %c0 : i1
          %next = comb.and %rst_l, %din : i1
          %selected = comb.mux %trigger, %next, %c0 : i1
          %q_next = comb.mux %armed, %selected, %q : i1
          %q = seq.compreg %q_next, %clock : i1
          hw.output %q, %c0 : i1, i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      process = result.modules.first.processes.first
      expect(process.clock).to eq('clk')
      expect(process.reset).to eq('rst_l')
      expect(process.reset_active_low).to be(true)
      expect(process.reset_values.values).to eq([0])
    end

    ['seq.compreg %d, %clock', 'seq.firreg %d clock %clock'].each do |op|
      it "recovers the active-low reset input behind an inverted #{op.split.first} reset" do
        mlir = <<~MLIR
          hw.module @inverted_reset(in %clk: i1, in %d: i8, in %rst_l: i1, out q: i8) {
            %clock = seq.to_clock %clk
            %one = hw.constant -1 : i1
            %rst = comb.xor %rst_l, %one : i1
            %initial = hw.constant 3 : i8
            %q = #{op} reset async %rst, %initial : i8
            hw.output %q : i8
          }
        MLIR

        result = described_class.from_mlir(mlir, strict: true)
        expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

        process = result.modules.first.processes.first
        expect(process.reset).to eq('rst_l')
        expect(process.reset_active_low).to be(true)
        expect(process.reset_values.values).to eq([3])
      end
    end

    it 'imports seq.to_clock plus seq.firreg as sequential state' do
      mlir = <<~MLIR
        hw.module @firreg_wrap(in %clk: i1, in %d: i8, out q: i8) {
          %clock = seq.to_clock %clk
          %q = seq.firreg %d clock %clock : i8
          hw.output %q : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.regs.map(&:name)).to include('q')
      process = mod.processes.first
      expect(process.clocked).to be(true)
      expect(process.clock).to eq('clk')
      expect(process.statements.first).to be_a(RHDL::Codegen::CIRCT::IR::SeqAssign)
      expect(process.statements.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(process.statements.first.expr.name).to eq('d')
    end

    it 'preserves expression-based seq.to_clock values as real clock nets' do
      mlir = <<~MLIR
        hw.module @inv_clock_wrap(in %clk: i1, in %d: i8, out q: i8) {
          %one = hw.constant 1 : i1
          %nclk = comb.xor %clk, %one : i1
          %clock = seq.to_clock %nclk
          %q = seq.firreg %d clock %clock : i8
          hw.output %q : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.nets.map(&:name)).to include('clock')
      clock_assign = mod.assigns.find { |assign| assign.target.to_s == 'clock' }
      expect(clock_assign).not_to be_nil
      expect(clock_assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(clock_assign.expr.op).to eq(:^)

      process = mod.processes.first
      expect(process.clocked).to be(true)
      expect(process.clock).to eq('clock')
    end

    it 'imports hw.instance lines and maps instance result values to outputs' do
      mlir = <<~MLIR
        hw.module @child(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }

        hw.module @top(%a: i8) -> (y: i8) {
          %u_y = hw.instance "u" sym @u @child<width: i8 = 8, enable: i1 = 1>(a: %a: i8) -> (y: i8)
          hw.output %u_y : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.map(&:name)).to include('child', 'top')

      top = result.modules.find { |m| m.name == 'top' }
      expect(top.instances.length).to eq(1)
      inst = top.instances.first
      expect(inst.name).to eq('u')
      expect(inst.module_name).to eq('child')
      expect(inst.parameters).to eq({ 'width' => 8, 'enable' => 1 })
      expect(inst.connections.map(&:direction)).to include(:in, :out)

      out_assign = top.assigns.find { |a| a.target == 'y' }
      expect(out_assign).not_to be_nil
      expect(out_assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(out_assign.expr.name).to eq('u_y')
      expect(out_assign.expr.width).to eq(8)
    end

    it 'imports multiline hw.instance operations' do
      mlir = <<~MLIR
        hw.module @child(%a: i8, %b: i8) -> (y: i8) {
          %sum = comb.add %a, %b : i8
          hw.output %sum : i8
        }

        hw.module @top(%a: i8, %b: i8) -> (y: i8) {
          %u_y = hw.instance "u" @child(
            a: %a: i8,
            b: %b: i8
          ) -> (
            y: i8
          )
          hw.output %u_y : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      top = result.modules.find { |m| m.name == 'top' }
      expect(top).not_to be_nil
      expect(top.instances.length).to eq(1)

      inst = top.instances.first
      expect(inst.name).to eq('u')
      expect(inst.module_name).to eq('child')
      expect(inst.connections.map(&:port_name)).to include('a', 'b', 'y')
      expect(top.assigns.find { |a| a.target == 'y' }).not_to be_nil
    end

    it 'imports hw.instance ports with inline attributes' do
      mlir = <<~MLIR
        hw.module @child(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }

        hw.module @top(%a: i8) -> (y: i8) {
          %u_y = hw.instance "u" @child(a: %a: i8 {sv.namehint = "ain"}) -> (y: i8 {sv.namehint = "yout"})
          hw.output %u_y : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      top = result.modules.find { |m| m.name == 'top' }
      expect(top).not_to be_nil
      expect(top.instances.length).to eq(1)
      inst = top.instances.first
      expect(inst.connections.map(&:port_name)).to include('a', 'y')

      assign = top.assigns.find { |a| a.target == 'y' }
      expect(assign).not_to be_nil
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(assign.expr.name).to eq('u_y')
      expect(assign.expr.width).to eq(8)
    end

    it 'imports hw.instance ports with nested attribute dictionaries' do
      mlir = <<~MLIR
        hw.module @child(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }

        hw.module @top(%a: i8) -> (y: i8) {
          %u_y = hw.instance "u" @child(
            a: %a: i8 {sv.meta = {keep = true, note = "in,a"}}
          ) -> (
            y: i8 {sv.meta = {tag = "out"}}
          )
          hw.output %u_y : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      top = result.modules.find { |m| m.name == 'top' }
      expect(top).not_to be_nil
      expect(top.instances.length).to eq(1)
      inst = top.instances.first
      expect(inst.connections.map(&:port_name)).to include('a', 'y')
      expect(top.assigns.find { |a| a.target == 'y' }).not_to be_nil
    end

    it 'imports comb.extract and comb.concat expressions' do
      mlir = <<~MLIR
        hw.module @slice_concat(%a: i8, %b: i8) -> (y: i12) {
          %a_low = comb.extract %a from 0 : (i8) -> i4
          %cat = comb.concat %a_low, %b : i4, i8
          hw.output %cat : i12
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      mod = result.modules.first
      expect(mod.assigns.length).to eq(1)
      expr = mod.assigns.first.expr
      expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::Concat)
      expect(expr.parts.first).to be_a(RHDL::Codegen::CIRCT::IR::Slice)
      expect(expr.width).to eq(12)
    end

    it 'imports additional arithmetic ops including div/mod/signed shift-right' do
      mlir = <<~MLIR
        hw.module @arith_ops(%a: i8, %b: i8) -> (q: i8, r: i8, s: i8) {
          %qv = comb.divu %a, %b : i8
          %rv = comb.modu %a, %b : i8
          %sv = comb.shr_s %a, %b : i8
          hw.output %qv, %rv, %sv : i8, i8, i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      mod = result.modules.first
      by_target = mod.assigns.each_with_object({}) { |a, h| h[a.target] = a.expr }
      expect(by_target['q'].op).to eq(:/)
      expect(by_target['r'].op).to eq(:%)
      expect(by_target['s'].op).to eq(:'>>>')
    end

    it 'imports lines with trailing loc annotations' do
      mlir = <<~MLIR
        hw.module @passthrough(%a: i8) -> (y: i8) {
          hw.output %a : i8 loc("rtl.sv":10:3)
        }

        hw.module @loc_annotated(%a: i8, %b: i8, %clk: i1) -> (y: i8, q: i8) {
          %sum = comb.add %a, %b : i8 loc("rtl.sv":20:5)
          %qv = seq.compreg %sum, %clk : i8 loc("rtl.sv":21:5)
          %iy = hw.instance "u" @passthrough(a: %a: i8) -> (y: i8) loc("rtl.sv":22:5)
          hw.output %iy, %qv : i8, i8 loc("rtl.sv":23:5)
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      mod = result.modules.find { |m| m.name == 'loc_annotated' }
      expect(mod).not_to be_nil
      expect(mod.instances.length).to eq(1)
      expect(mod.regs.map(&:name)).to include('qv')
      expect(mod.assigns.map(&:target)).to include('y', 'q')
    end

    it 'imports lines with trailing attribute dictionaries' do
      mlir = <<~MLIR
        hw.module @attr_line_ops(%a: i8, %b: i8) -> (y: i8) {
          %sum = comb.add %a, %b : i8 {sv.namehint = "sum"}
          hw.output %sum : i8 {sv.namehint = "y"}
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      mod = result.modules.first
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(mod.assigns.first.expr.op).to eq(:+)
      expect(mod.assigns.first.expr.width).to eq(8)
    end

    it 'preserves comb.icmp predicates as comparison operators' do
      mlir = <<~MLIR
        hw.module @cmp_ops(%a: i8, %b: i8) -> (lt: i1, gt: i1, ne: i1) {
          %ltv = comb.icmp ult %a, %b : i8
          %gtv = comb.icmp ugt %a, %b : i8
          %nev = comb.icmp ne %a, %b : i8
          hw.output %ltv, %gtv, %nev : i1, i1, i1
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      mod = result.modules.first
      expect(mod.assigns.length).to eq(3)

      by_target = mod.assigns.each_with_object({}) { |a, h| h[a.target] = a.expr }
      expect(by_target['lt'].op).to eq(:<)
      expect(by_target['gt'].op).to eq(:>)
      expect(by_target['ne'].op).to eq(:'!=')
    end

    it 'warns on unknown comb.icmp predicates and defaults to eq' do
      mlir = <<~MLIR
        hw.module @cmp_unknown(%a: i8, %b: i8) -> (y: i1) {
          %v = comb.icmp weird %a, %b : i8
          hw.output %v : i1
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.first.assigns.first.expr.op).to eq(:==)
      expect(result.diagnostics.any? { |d| d.op == 'comb.icmp' && d.message.include?("Unsupported comb.icmp predicate 'weird'") }).to be(true)
    end

    it 'records warnings for unsupported lines but still succeeds' do
      mlir = <<~MLIR
        hw.module @warn_mod(%a: i1) -> (y: i1) {
          comb.unknown %a : i1
          hw.output %a : i1
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.diagnostics.any? { |d| d.severity.to_s == 'warning' }).to be(true)
      expect(result.diagnostics.map(&:message).join("\n")).to include('Unsupported MLIR line, skipped')
    end

    it 'treats unsupported lines as errors in strict mode' do
      mlir = <<~MLIR
        hw.module @strict_mod(%a: i1) -> (y: i1) {
          comb.unknown %a : i1
          hw.output %a : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(false)
      expect(result.diagnostics.any? { |d| d.op == 'parser' && d.severity.to_s == 'error' }).to be(true)
      expect(result.diagnostics.map(&:message).join("\n")).to include('Unsupported MLIR line, skipped')
    end

    it 'builds an operation census from MLIR text' do
      mlir = <<~MLIR
        hw.module @census(%a: i8, %b: i8) -> (y: i8) {
          %sum = comb.add %a, %b : i8
          %clk_sig = llhd.sig name "clk_sig" %a : i8
          %sampled = llhd.prb %clk_sig : i8
          hw.output %sampled : i8
        }
      MLIR

      census = described_class.op_census(mlir)
      expect(census['hw.module']).to eq(1)
      expect(census['comb.add']).to eq(1)
      expect(census['llhd.sig']).to eq(1)
      expect(census['llhd.prb']).to eq(1)
      expect(census['hw.output']).to eq(1)
    end

    it 'reports errors for invalid ports and unterminated modules' do
      mlir = <<~MLIR
        hw.module @broken(%a i8) -> (y: i8) {
          hw.output %a : i8
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(false)

      messages = result.diagnostics.map(&:message).join("\n")
      expect(messages).to include('Invalid input port syntax')
      expect(messages).to include('Unterminated hw.module @broken')
    end

    it 'accepts hw.output with no values for modules without outputs' do
      mlir = <<~MLIR
        hw.module @no_outputs(%a: i1) {
          hw.output
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)
      expect(result.modules.first.assigns).to be_empty
    end

    it 'imports multiline hw.output where values are on following lines' do
      mlir = <<~MLIR
        hw.module @wrapped_output(%a: i8, %b: i8) -> (y: i8) {
          %sum = comb.add %a, %b : i8
          hw.output
            %sum
            : i8
        }
      MLIR

      result = described_class.from_mlir(mlir)
      expect(result.success?).to be(true)
      expect(result.modules.length).to eq(1)

      mod = result.modules.first
      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(mod.assigns.first.expr.op).to eq(:+)
      expect(mod.assigns.first.expr.width).to eq(8)
    end

    it 'preserves module body parsing across nested llhd.process regions' do
      mlir = <<~MLIR
        hw.module @proc_wrap(%a: i1) -> (y: i1) {
          %false = hw.constant false
          %sig = llhd.sig %false : i1
          llhd.process {
          ^bb0:
            %t0 = llhd.constant_time <0s, 1ns>
            llhd.drv %sig, %a after %t0 : i1
            llhd.wait %t0, ^bb0
          }
          %sample = llhd.prb %sig : i1
          hw.output %sample : i1
        }

        hw.module @after(%a: i1) -> (y: i1) {
          hw.output %a : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true)
      expect(result.modules.map(&:name)).to eq(%w[proc_wrap after])
      expect(result.module_spans['proc_wrap']).not_to be_nil
      expect(result.module_spans['after']).not_to be_nil

      first_mod = result.modules.find { |m| m.name == 'proc_wrap' }
      expect(first_mod.assigns.map(&:target)).to include('sig', 'y')
    end

    it 'imports variadic comb.or/comb.and operations' do
      mlir = <<~MLIR
        hw.module @variadic_logic(%a: i1, %b: i1, %c: i1) -> (yo: i1, ya: i1) {
          %orv = comb.or %a, %b, %c : i1
          %andv = comb.and %a, %b, %c : i1
          hw.output %orv, %andv : i1, i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true)
      mod = result.modules.first

      by_target = mod.assigns.each_with_object({}) { |assign, h| h[assign.target] = assign.expr }
      expect(by_target['yo']).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(by_target['yo'].op).to eq(:|)
      expect(by_target['ya']).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(by_target['ya'].op).to eq(:&)
    end

    it 'parses comb.icmp operands when rhs has an inline attribute dict' do
      mlir = <<~MLIR
        hw.module @icmp_rhs_attr(%a: i8) -> (y: i1) {
          %c-16_i8 = hw.constant -16 : i8
          %cmp = comb.icmp eq %a, %c-16_i8 {sv.namehint = "cmp_rhs"} : i8
          hw.output %cmp : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true)
      assign = result.modules.first.assigns.first
      expect(assign.target).to eq('y')
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(assign.expr.op).to eq(:==)
    end

    it 'accepts untyped boolean hw.constant forms' do
      mlir = <<~MLIR
        hw.module @bool_const_untyped() -> (y: i1) {
          %false = hw.constant false
          hw.output %false : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true)
      assign = result.modules.first.assigns.first
      expect(assign.target).to eq('y')
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(assign.expr.value).to eq(0)
      expect(assign.expr.width).to eq(1)
    end

    it 'fails strict closure checks for unresolved instance targets when importing a top' do
      mlir = <<~MLIR
        hw.module @top(%a: i1) -> (y: i1) {
          %child_y = hw.instance "u_child" @child(a: %a: i1) -> (y: i1)
          hw.output %child_y : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true, top: 'top')
      expect(result.success?).to be(false)
      expect(
        result.diagnostics.any? do |diag|
          diag.op == 'import.closure' && diag.message.include?('Unresolved instance target @child')
        end
      ).to be(true)
    end

    it 'allows unresolved instance targets declared as extern modules' do
      mlir = <<~MLIR
        hw.module @top(%a: i1) -> (y: i1) {
          %child_y = hw.instance "u_child" @child(a: %a: i1) -> (y: i1)
          hw.output %child_y : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true, top: 'top', extern_modules: ['child'])
      expect(result.success?).to be(true)
      expect(result.diagnostics.any? { |diag| diag.op == 'import.closure' }).to be(false)
    end

    it 'ignores dbg.variable lines as non-semantic metadata' do
      mlir = <<~MLIR
        hw.module @dbg_ignored(%a: i1) -> (y: i1) {
          dbg.variable "STATE_IDLE", %a : i1
          hw.output %a : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true)
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
    end

    it 'parses attr-bearing comb.mux and comb.extract operations' do
      mlir = <<~MLIR
        hw.module @attr_ops(%sel: i1, %a: i8, %b: i8) -> (y: i1) {
          %m = comb.mux %sel, %a, %b {sv.namehint = "mx"} : i8
          %bit = comb.extract %m from 3 {sv.namehint = "bit3"} : (i8) -> i1
          hw.output %bit : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
      assign = result.modules.first.assigns.first
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Slice)
    end

    it 'parses comb.mux bin syntax emitted by circt-verilog' do
      mlir = <<~MLIR
        hw.module @bin_mux(%sel: i1, %a: i8, %b: i8) -> (y: i8) {
          %m = comb.mux bin %sel, %a, %b : i8
          hw.output %m : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      assign = result.modules.first.assigns.first
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
      expect(assign.expr.condition).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(assign.expr.condition.name).to eq('sel')
    end

    it 'parses attr-bearing llhd.prb operations' do
      mlir = <<~MLIR
        hw.module @attr_prb(%a: i8) -> (y: i8) {
          %sig = llhd.sig %a : i8
          %sample = llhd.prb %sig {sv.namehint = "sample"} : i8
          hw.output %sample : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
      assign = result.modules.first.assigns.first
      expect(assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(assign.expr.name).to eq('sig')
    end

    it 'parses comb.replicate by lowering to concat expression' do
      mlir = <<~MLIR
        hw.module @replicate(%a: i1) -> (y: i4) {
          %rep = comb.replicate %a : (i1) -> i4
          hw.output %rep : i4
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
      expr = result.modules.first.assigns.first.expr
      expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::Concat)
      expect(expr.parts.length).to eq(4)
    end

    it 'parses variadic comb.add as folded binary additions' do
      mlir = <<~MLIR
        hw.module @variadic_add(%a: i8, %b: i8, %c: i8) -> (y: i8) {
          %sum = comb.add %a, %b, %c : i8
          hw.output %sum : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.none? { |diag| diag.message.include?('Unsupported variadic comb.add') }).to be(true)
      expr = result.modules.first.assigns.first.expr
      expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(expr.op).to eq(:+)
    end

    it 'supports ceq/cne comb.icmp predicates without fallback diagnostics' do
      mlir = <<~MLIR
        hw.module @ceq_ops(%a: i8, %b: i8) -> (yeq: i1, yne: i1) {
          %eqv = comb.icmp ceq %a, %b : i8
          %nev = comb.icmp cne %a, %b : i8
          hw.output %eqv, %nev : i1, i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.none? { |diag| diag.op == 'comb.icmp' && diag.message.include?('Unsupported') }).to be(true)
      by_target = result.modules.first.assigns.each_with_object({}) { |assign, h| h[assign.target] = assign.expr }
      expect(by_target['yeq'].op).to eq(:==)
      expect(by_target['yne'].op).to eq(:'!=')
    end

    it 'slices arrays in CIRCT index order with unsigned offsets' do
      mlir = <<~MLIR
        hw.module @array_slice(%a: i8, %b: i8, %c: i8, %d: i8) -> (y: i16) {
          %arr = hw.array_create %a, %b, %c, %d : i8
          %offset = hw.constant -2 : i2
          %slice = hw.array_slice %arr[%offset] : (!hw.array<4xi8>) -> !hw.array<2xi8>
          %packed = hw.bitcast %slice : (!hw.array<2xi8>) -> i16
          hw.output %packed : i16
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.modules.first.assigns.first.expr.parts.map(&:name)).to eq(%w[a b])
    end

    it 'parses hw.array_create and hw.array_get with dynamic index' do
      mlir = <<~MLIR
        hw.module @array_get(%a: i8, %b: i8, %idx: i1) -> (y: i8) {
          %arr = hw.array_create %a, %b : i8
          %sel = hw.array_get %arr[%idx] : !hw.array<2xi8>, i1
          hw.output %sel : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
      expr = result.modules.first.assigns.first.expr
      expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::Mux)

      select_terminal = lambda do |node, selector_value|
        while node.is_a?(RHDL::Codegen::CIRCT::IR::Mux)
          condition = node.condition
          expect(condition).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
          expect(condition.left).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
          expect(condition.left.name).to eq('idx')
          literal_value = condition.right.value
          take_true = case condition.op
                      when :==
                        selector_value == literal_value
                      when :<
                        selector_value < literal_value
                      else
                        raise "unexpected selector op #{condition.op.inspect}"
                      end
          node = take_true ? node.when_true : node.when_false
        end
        node
      end

      expect(select_terminal.call(expr, 0).name).to eq('b')
      expect(select_terminal.call(expr, 1).name).to eq('a')
    end

    it 'parses hw.aggregate_constant and hw.array_get using CIRCT index order' do
      mlir = <<~MLIR
        hw.module @aggregate_array_get(%idx: i2) -> (y: i8) {
          %arr = hw.aggregate_constant [1 : i8, 2 : i8, 3 : i8, 4 : i8] : !hw.array<4xi8>
          %sel = hw.array_get %arr[%idx] : !hw.array<4xi8>, i2
          hw.output %sel : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expr = result.modules.first.assigns.first.expr

      select_terminal = lambda do |node, selector_value|
        while node.is_a?(RHDL::Codegen::CIRCT::IR::Mux)
          condition = node.condition
          literal_value = condition.right.value
          take_true = condition.op == :< ? selector_value < literal_value : selector_value == literal_value
          node = take_true ? node.when_true : node.when_false
        end
        node
      end

      expect(select_terminal.call(expr, 0).value).to eq(4)
      expect(select_terminal.call(expr, 1).value).to eq(3)
      expect(select_terminal.call(expr, 2).value).to eq(2)
      expect(select_terminal.call(expr, 3).value).to eq(1)
    end

    it 'preserves seq.firreg array state as CIRCT memory IR' do
      mlir = <<~MLIR
        hw.module @array_mem(%clk: i1, %rd: i2, %wr: i2, %we: i1, %din: i8) -> (y: i8) {
          %read = hw.array_get %mem[%rd] : !hw.array<4xi8>, i2
          %next_arr = hw.array_inject %mem[%wr], %din : !hw.array<4xi8>, i2
          %next = comb.mux %we, %next_arr, %mem : !hw.array<4xi8>
          %clock = seq.to_clock %clk
          %mem = seq.firreg %next clock %clock : !hw.array<4xi8>
          hw.output %read : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['mem'])
      expect(mod.memories.first.depth).to eq(4)
      expect(mod.memories.first.width).to eq(8)
      expect(mod.regs.map(&:name)).not_to include('mem')

      expect(mod.write_ports.length).to eq(1)
      write_port = mod.write_ports.first
      expect(write_port.memory).to eq('mem')
      expect(write_port.clock).to eq('clk')
      expect(write_port.addr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(write_port.addr.name).to eq('wr')
      expect(write_port.data).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(write_port.data.name).to eq('din')
      expect(write_port.enable).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(write_port.enable.name).to eq('we')

      expect(mod.assigns.length).to eq(1)
      expect(mod.assigns.first.target).to eq('y')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(mod.assigns.first.expr.memory).to eq('mem')
      expect(mod.assigns.first.expr.addr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.addr.name).to eq('rd')
    end

    it 'preserves shared expressions when rewriting packed memory reads' do
      ir = RHDL::Codegen::CIRCT::IR
      memory = ir::Signal.new(name: 'mem', width: 32)
      slot = ir::Slice.new(base: memory, range: 8..15, width: 8)
      both = ir::Concat.new(parts: [slot, slot], width: 16)
      recovered = { 'mem' => { element_width: 8, depth: 4 } }

      rewritten = described_class.send(:rewrite_memory_like_register_reads, both, recovered)
      expect(rewritten.parts.first).to be_a(ir::MemoryRead)
      expect(rewritten.parts.first.addr.value).to eq(1)
      expect(rewritten.parts.last).to equal(rewritten.parts.first)
    end

    it 'recovers packed vector register files as CIRCT memory IR' do
      mlir = <<~MLIR
        hw.module @packed_mem(%clk: i1, %sel: i2, %wr: i2, %we: i1, %din: i8) -> (y: i8) {
          %clock = seq.to_clock %clk
          %c0 = hw.constant 0 : i2
          %c1 = hw.constant 1 : i2
          %c2 = hw.constant 2 : i2
          %c3 = hw.constant 3 : i2
          %slot3 = comb.extract %mem from 24 : (i32) -> i8
          %slot2 = comb.extract %mem from 16 : (i32) -> i8
          %slot1 = comb.extract %mem from 8 : (i32) -> i8
          %slot0 = comb.extract %mem from 0 : (i32) -> i8
          %w3 = comb.icmp eq %wr, %c3 : i2
          %w2 = comb.icmp eq %wr, %c2 : i2
          %w1 = comb.icmp eq %wr, %c1 : i2
          %w0 = comb.icmp eq %wr, %c0 : i2
          %p3 = comb.mux %w3, %din, %slot3 : i8
          %p2 = comb.mux %w2, %din, %slot2 : i8
          %p1 = comb.mux %w1, %din, %slot1 : i8
          %p0 = comb.mux %w0, %din, %slot0 : i8
          %packed = comb.concat %p3, %p2, %p1, %p0 : i8, i8, i8, i8
          %next = comb.mux %we, %packed, %mem : i32
          %mem = seq.compreg %next, %clock : i32
          %read3 = comb.extract %mem from 24 : (i32) -> i8
          hw.output %read3 : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['mem'])
      expect(mod.memories.first.depth).to eq(4)
      expect(mod.memories.first.width).to eq(8)
      expect(mod.regs.map(&:name)).not_to include('mem')

      expect(mod.write_ports.length).to eq(1)
      expect(mod.write_ports.first.memory).to eq('mem')
      expect(mod.write_ports.first.clock).to eq('clk')
      expect(mod.write_ports.first.enable).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.write_ports.first.enable.name).to eq('we')

      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(mod.assigns.first.expr.memory).to eq('mem')
      expect(mod.assigns.first.expr.addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(mod.assigns.first.expr.addr.value).to eq(3)
    end

    it 'rewrites dead packed shadow registers back into firmem reads' do
      mlir = <<~MLIR
        hw.module @shadow_mem(%clk: i1) -> (y0: i45, y1: i45) {
          %clock = seq.to_clock %clk
          %mem = seq.firmem 0, 1, undefined, port_order : <32 x 45>
          %c0_i1 = hw.constant 0 : i1
          %c0_i1439 = hw.constant 0 : i1439
          %c0_i1440 = hw.constant 0 : i1440
          %reset_vec = comb.concat %c0_i1439, %c0_i1 : i1439, i1
          %cleared = comb.mux %c0_i1, %reset_vec, %c0_i1440 : i1440
          %next = comb.mux %c0_i1, %cleared, %shadow : i1440
          %shadow = seq.compreg %next, %clock : i1440
          %slot0 = comb.extract %shadow from 0 : (i1440) -> i45
          %slot1 = comb.extract %shadow from 45 : (i1440) -> i45
          hw.output %slot0, %slot1 : i45, i45
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['mem'])
      expect(mod.regs.map(&:name)).not_to include('shadow')

      by_target = mod.assigns.each_with_object({}) { |assign, acc| acc[assign.target] = assign.expr }
      expect(by_target['y0']).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y0'].memory).to eq('mem')
      expect(by_target['y0'].addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y0'].addr.value).to eq(0)

      expect(by_target['y1']).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y1'].memory).to eq('mem')
      expect(by_target['y1'].addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y1'].addr.value).to eq(1)
    end

    it 'rewrites opposite-phase packed shadow snapshots back into firmem reads' do
      mlir = <<~MLIR
        hw.module @shadow_snapshot(%clk: i1, %wr_addr: i2, %din: i45, %we: i1) -> (y0: i45, y1: i45) {
          %clock = seq.to_clock %clk
          %c1_i1 = hw.constant 1 : i1
          %inv = comb.xor %clk, %c1_i1 : i1
          %mem_clock = seq.to_clock %inv
          %mem = seq.firmem 0, 1, undefined, port_order : <4 x 45>
          %c0_i2 = hw.constant 0 : i2
          %c1_i2 = hw.constant 1 : i2
          %c2_i2 = hw.constant 2 : i2
          %c3_i2 = hw.constant 3 : i2
          seq.firmem.write_port %mem[%wr_addr] = %din, clock %mem_clock enable %we : <4 x 45>
          %rd0 = seq.firmem.read_port %mem[%c0_i2], clock %mem_clock : <4 x 45>
          %rd1 = seq.firmem.read_port %mem[%c1_i2], clock %mem_clock : <4 x 45>
          %rd2 = seq.firmem.read_port %mem[%c2_i2], clock %mem_clock : <4 x 45>
          %rd3 = seq.firmem.read_port %mem[%c3_i2], clock %mem_clock : <4 x 45>
          %c0_i1 = hw.constant 0 : i1
          %c0_i45 = hw.constant 0 : i45
          %gate = comb.mux %clk, %c1_i1, %c0_i1 : i1
          %p3 = comb.mux %gate, %rd3, %c0_i45 : i45
          %p2 = comb.mux %gate, %rd2, %c0_i45 : i45
          %p1 = comb.mux %gate, %rd1, %c0_i45 : i45
          %p0 = comb.mux %gate, %rd0, %c0_i45 : i45
          %packed = comb.concat %p3, %p2, %p1, %p0 : i45, i45, i45, i45
          %next = comb.mux %gate, %packed, %shadow : i180
          %shadow = seq.compreg %next, %clock : i180
          %slot0 = comb.extract %shadow from 0 : (i180) -> i45
          %slot1 = comb.extract %shadow from 45 : (i180) -> i45
          hw.output %slot0, %slot1 : i45, i45
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['mem'])
      expect(mod.regs.map(&:name)).not_to include('shadow')

      by_target = mod.assigns.each_with_object({}) { |assign, acc| acc[assign.target] = assign.expr }
      expect(by_target['y0']).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y0'].memory).to eq('mem')
      expect(by_target['y0'].addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y0'].addr.value).to eq(0)

      expect(by_target['y1']).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y1'].memory).to eq('mem')
      expect(by_target['y1'].addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y1'].addr.value).to eq(1)
    end

    it 'rewrites partial packed shadow slices back into firmem reads plus local slices' do
      mlir = <<~MLIR
        hw.module @shadow_partial(%clk: i1, %wr_addr: i2, %din: i45, %we: i1) -> (y_hi: i36, y_flag: i1) {
          %clock = seq.to_clock %clk
          %c1_i1 = hw.constant 1 : i1
          %inv = comb.xor %clk, %c1_i1 : i1
          %mem_clock = seq.to_clock %inv
          %mem = seq.firmem 0, 1, undefined, port_order : <4 x 45>
          %c0_i2 = hw.constant 0 : i2
          %c1_i2 = hw.constant 1 : i2
          %c2_i2 = hw.constant 2 : i2
          %c3_i2 = hw.constant 3 : i2
          seq.firmem.write_port %mem[%wr_addr] = %din, clock %mem_clock enable %we : <4 x 45>
          %rd0 = seq.firmem.read_port %mem[%c0_i2], clock %mem_clock : <4 x 45>
          %rd1 = seq.firmem.read_port %mem[%c1_i2], clock %mem_clock : <4 x 45>
          %rd2 = seq.firmem.read_port %mem[%c2_i2], clock %mem_clock : <4 x 45>
          %rd3 = seq.firmem.read_port %mem[%c3_i2], clock %mem_clock : <4 x 45>
          %c0_i1 = hw.constant 0 : i1
          %c0_i45 = hw.constant 0 : i45
          %gate = comb.mux %clk, %c1_i1, %c0_i1 : i1
          %p3 = comb.mux %gate, %rd3, %c0_i45 : i45
          %p2 = comb.mux %gate, %rd2, %c0_i45 : i45
          %p1 = comb.mux %gate, %rd1, %c0_i45 : i45
          %p0 = comb.mux %gate, %rd0, %c0_i45 : i45
          %packed = comb.concat %p3, %p2, %p1, %p0 : i45, i45, i45, i45
          %next = comb.mux %gate, %packed, %shadow : i180
          %shadow = seq.compreg %next, %clock : i180
          %slot0_hi = comb.extract %shadow from 9 : (i180) -> i36
          %slot1_flag = comb.extract %shadow from 53 : (i180) -> i1
          hw.output %slot0_hi, %slot1_flag : i36, i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['mem'])
      expect(mod.regs.map(&:name)).not_to include('shadow')

      by_target = mod.assigns.each_with_object({}) { |assign, acc| acc[assign.target] = assign.expr }

      expect(by_target['y_hi']).to be_a(RHDL::Codegen::CIRCT::IR::Slice)
      expect(by_target['y_hi'].base).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y_hi'].base.memory).to eq('mem')
      expect(by_target['y_hi'].base.addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y_hi'].base.addr.value).to eq(0)
      expect(by_target['y_hi'].range).to eq(9..44)

      expect(by_target['y_flag']).to be_a(RHDL::Codegen::CIRCT::IR::Slice)
      expect(by_target['y_flag'].base).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(by_target['y_flag'].base.memory).to eq('mem')
      expect(by_target['y_flag'].base.addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(by_target['y_flag'].base.addr.value).to eq(1)
      expect(by_target['y_flag'].range).to eq(8..8)
    end

    it 'rewrites descending packed shadow slices back into firmem reads plus local slices' do
      signal = RHDL::Codegen::CIRCT::IR::Signal.new(name: 'shadow', width: 180)
      aliases = {
        'shadow' => {
          memory: 'mem',
          depth: 4,
          element_width: 45
        }
      }

      full_slot = RHDL::Codegen::CIRCT::IR::Slice.new(base: signal, range: (179..135), width: 45)
      rewritten_full = described_class.send(:rewrite_shadow_alias_reads, full_slot, aliases)
      expect(rewritten_full).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(rewritten_full.memory).to eq('mem')
      expect(rewritten_full.addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(rewritten_full.addr.value).to eq(3)

      partial_slot = RHDL::Codegen::CIRCT::IR::Slice.new(base: signal, range: (170..135), width: 36)
      rewritten_partial = described_class.send(:rewrite_shadow_alias_reads, partial_slot, aliases)
      expect(rewritten_partial).to be_a(RHDL::Codegen::CIRCT::IR::Slice)
      expect(rewritten_partial.base).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(rewritten_partial.base.memory).to eq('mem')
      expect(rewritten_partial.base.addr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(rewritten_partial.base.addr.value).to eq(3)
      expect(rewritten_partial.range).to eq(35..0)
    end

    it 'simplifies descending literal slices using normalized bounds' do
      expr = RHDL::Codegen::CIRCT::IR::Slice.new(
        base: RHDL::Codegen::CIRCT::IR::Literal.new(value: 0b1111_0000, width: 8),
        range: (7..4),
        width: 4
      )

      simplified = described_class.send(:simplify_expr, expr)
      expect(simplified).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(simplified.value).to eq(0b1111)
      expect(simplified.width).to eq(4)
    end

    it 'folds literal concats before simplifying comparisons' do
      expr = RHDL::Codegen::CIRCT::IR::BinaryOp.new(
        op: :<,
        left: RHDL::Codegen::CIRCT::IR::Concat.new(
          parts: [
            RHDL::Codegen::CIRCT::IR::Literal.new(value: 0, width: 29),
            RHDL::Codegen::CIRCT::IR::Literal.new(value: 3, width: 3)
          ],
          width: 32
        ),
        right: RHDL::Codegen::CIRCT::IR::Literal.new(value: 4, width: 32),
        width: 1
      )

      simplified = described_class.send(:simplify_expr, expr)
      expect(simplified).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
      expect(simplified.value).to eq(1)
      expect(simplified.width).to eq(1)
    end

    it 'parses seq.firmem read and write ports as CIRCT memory IR' do
      mlir = <<~MLIR
        hw.module @firmem_mod(%clk: i1, %addr: i2, %waddr: i2, %din: i8, %we: i1) -> (y: i8) {
          %clock = seq.to_clock %clk
          %ram = seq.firmem 0, 1, undefined, port_order : <4 x 8>
          %rd = seq.firmem.read_port %ram[%addr], clock %clock : <4 x 8>
          seq.firmem.write_port %ram[%waddr] = %din, clock %clock enable %we : <4 x 8>
          hw.output %rd : i8
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['ram'])
      expect(mod.memories.first.depth).to eq(4)
      expect(mod.memories.first.width).to eq(8)
      expect(mod.write_ports.length).to eq(1)
      expect(mod.write_ports.first.memory).to eq('ram')
      expect(mod.write_ports.first.clock).to eq('clk')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(mod.assigns.first.expr.memory).to eq('ram')
      expect(mod.assigns.first.expr.addr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.addr.name).to eq('addr')
    end

    it 'parses masked seq.firmem forms as CIRCT memory IR' do
      mlir = <<~MLIR
        hw.module @firmem_masked_mod(%clk: i1, %addr: i5, %waddr: i5, %din: i72, %we: i1) -> (y: i72) {
          %clock = seq.to_clock %clk
          %ram = seq.firmem 0, 1, undefined, undefined : <32 x 72, mask 1>
          %rd = seq.firmem.read_port %ram[%addr], clock %clock : <32 x 72, mask 1>
          seq.firmem.write_port %ram[%waddr] = %din, clock %clock enable %we : <32 x 72, mask 1>
          hw.output %rd : i72
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      mod = result.modules.first
      expect(mod.memories.map(&:name)).to eq(['ram'])
      expect(mod.memories.first.depth).to eq(32)
      expect(mod.memories.first.width).to eq(72)
      expect(mod.write_ports.length).to eq(1)
      expect(mod.write_ports.first.memory).to eq('ram')
      expect(mod.write_ports.first.clock).to eq('clk')
      expect(mod.assigns.first.expr).to be_a(RHDL::Codegen::CIRCT::IR::MemoryRead)
      expect(mod.assigns.first.expr.memory).to eq('ram')
      expect(mod.assigns.first.expr.addr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
      expect(mod.assigns.first.expr.addr.name).to eq('addr')
    end

    it 'parses hw.bitcast int<->array forms and llhd.sig.array_get' do
      mlir = <<~MLIR
        hw.module @array_llhd(%a: i16, %idx: i1) -> (y: i8, z: i16) {
          %arr = hw.bitcast %a : (i16) -> !hw.array<2xi8>
          %back = hw.bitcast %arr : (!hw.array<2xi8>) -> i16
          %sig = llhd.sig %arr : !hw.array<2xi8>
          %elem_sig = llhd.sig.array_get %sig[%idx] : <!hw.array<2xi8>>
          %elem = llhd.prb %elem_sig : i8
          hw.output %elem, %back : i8, i16
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |diag| diag.op == 'parser' }).to be(false)
      by_target = result.modules.first.assigns.each_with_object({}) { |assign, h| h[assign.target] = assign.expr }
      expect(by_target['y']).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
      expect(by_target['z']).to be_a(RHDL::Codegen::CIRCT::IR::Concat)
    end

    it 'resolves forward SSA references used before definition' do
      mlir = <<~MLIR
        hw.module @forward_ref(%a: i8, %b: i8) -> (y: i1) {
          %use = comb.and %cmp, %c1_i1 : i1
          %c1_i1 = hw.constant 1 : i1
          %cmp = comb.icmp eq %a, %b : i8
          hw.output %use : i1
        }
      MLIR

      result = described_class.from_mlir(mlir, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      expr = result.modules.first.assigns.first.expr
      expect(expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(expr.left).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(expr.left.op).to eq(:==)
    end

    it 'guards expr_signature and simplify_expr against cyclic expression graphs' do
      with_import_expr_caches do
        cond = RHDL::Codegen::CIRCT::IR::Signal.new(name: 'cond', width: 1)
        lit = RHDL::Codegen::CIRCT::IR::Literal.new(value: 1, width: 1)
        mux = RHDL::Codegen::CIRCT::IR::Mux.new(condition: cond, when_true: lit, when_false: lit, width: 1)
        mux.instance_variable_set(:@when_false, mux)

        signature = described_class.send(:expr_signature, mux)
        simplified = described_class.send(:simplify_expr, mux)

        expect(signature.inspect).to include('cycle')
        expect(simplified).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
      end
    end

    it 'memoizes repeated simplification of shared expression dags' do
      with_import_expr_caches do
        shared = RHDL::Codegen::CIRCT::IR::BinaryOp.new(
          op: :and,
          left: RHDL::Codegen::CIRCT::IR::Signal.new(name: 'a', width: 1),
          right: RHDL::Codegen::CIRCT::IR::Signal.new(name: 'b', width: 1),
          width: 1
        )
        expr = RHDL::Codegen::CIRCT::IR::Mux.new(
          condition: RHDL::Codegen::CIRCT::IR::Signal.new(name: 'sel', width: 1),
          when_true: shared,
          when_false: shared,
          width: 1
        )

        first = described_class.send(:simplify_expr, expr)
        second = described_class.send(:simplify_expr, expr)

        expect(first).to equal(second)
        expect(first).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
        expect(first.op).to eq(:and)

        # Loop-carried values come back as the next block's inputs.
        folded = described_class.send(:simplify_expr, expr, assume_mux_condition_truth: false)
        expect(described_class.send(:simplify_expr, folded, assume_mux_condition_truth: false)).to equal(folded)
      end
    end

    it 'collapses mutually exclusive inner equality guards under an outer true branch' do
      with_import_expr_caches do
        selector = RHDL::Codegen::CIRCT::IR::Signal.new(name: 'sel', width: 2)
        eq0 = RHDL::Codegen::CIRCT::IR::BinaryOp.new(
          op: :==,
          left: selector,
          right: RHDL::Codegen::CIRCT::IR::Literal.new(value: 0, width: 2),
          width: 1
        )
        eq1 = RHDL::Codegen::CIRCT::IR::BinaryOp.new(
          op: :==,
          left: selector,
          right: RHDL::Codegen::CIRCT::IR::Literal.new(value: 1, width: 2),
          width: 1
        )
        state_chain = RHDL::Codegen::CIRCT::IR::Signal.new(name: 'state_chain', width: 7)
        hold = RHDL::Codegen::CIRCT::IR::Signal.new(name: 'hold', width: 7)
        expr = RHDL::Codegen::CIRCT::IR::Mux.new(
          condition: eq0,
          when_true: RHDL::Codegen::CIRCT::IR::Mux.new(
            condition: eq1,
            when_true: hold,
            when_false: state_chain,
            width: 7
          ),
          when_false: hold,
          width: 7
        )

        simplified = described_class.send(:simplify_expr, expr)

        expect(simplified).to be_a(RHDL::Codegen::CIRCT::IR::Mux)
        expect(described_class.send(:expr_signature, simplified.when_true)).to eq(
          described_class.send(:expr_signature, state_chain)
        )
        expect(described_class.send(:expr_signature, simplified.when_false)).to eq(
          described_class.send(:expr_signature, hold)
        )
      end
    end
  end
end
