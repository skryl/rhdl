# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'timeout'

RSpec.describe RHDL::Codegen::CIRCT::Raise do
  let(:ir) { RHDL::Codegen::CIRCT::IR }
  let(:tmp_dir) { Dir.mktmpdir('rhdl_circt_raise_spec') }
  let(:simple_mlir) do
    <<~MLIR
      hw.module @simple(%a: i8, %b: i8) -> (y: i8) {
        %sum = comb.add %a, %b : i8
        hw.output %sum : i8
      }
    MLIR
  end

  after do
    FileUtils.rm_rf(tmp_dir)
  end

  it 'preserves explicit zero enables regardless of the vendor-like module name' do
    text = <<~MLIR
      hw.module @altsyncram(in %byteena_a: i2, out q: i2) {
        hw.output %byteena_a : i2
      }
      hw.module @mask_top(out q: i2) {
        %off = hw.constant 0 : i2
        %q = hw.instance "u" @altsyncram(byteena_a: %off : i2) -> (q: i2)
        hw.output %q : i2
      }
    MLIR
    result = RHDL::Codegen.raise_circt_components(text, namespace: Module.new, top: 'mask_top', strict: true)
    expect(result.success?).to be(true)
    top = result.components.fetch('mask_top')
    [RHDL::Codegen::CIRCT::Design.from_mlir(text), top.to_circt_design(fresh: true)].each do |design|
      sim = RHDL::Sim::Native::IR::Simulator.new(design.runtime_json)
      sim.evaluate
      expect(sim.peek('q')).to eq(0)
    ensure
      sim&.close
    end
  end

  describe '.dsl_features_for_module' do
    it 'classifies combinational behavior modules as Behavior-only' do
      mod = ir::ModuleOp.new(
        name: 'comb_behavior',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      features = described_class.dsl_features_for_module(mod)
      expect(features[:behavior]).to be(true)
      expect(features[:sequential]).to be(false)
      expect(features[:memory]).to be(false)
      expect(features[:behavior_plan][:emit]).to be(true)

      source = described_class.to_sources(mod, top: 'comb_behavior', strict: true).sources.fetch('comb_behavior')
      expect(source).to include('class CombBehavior < RHDL::Sim::Component')
      expect(source).to include('include RHDL::DSL::Behavior')
      expect(source).not_to include('include RHDL::DSL::Sequential')
      expect(source).not_to include('include RHDL::DSL::Memory')
    end

    it 'classifies structural-only modules without a behavior mixin' do
      child = ir::ModuleOp.new(
        name: 'child_passthrough',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      top = ir::ModuleOp.new(
        name: 'top_struct_only',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [],
        processes: [],
        instances: [
          ir::Instance.new(
            name: 'u',
            module_name: 'child_passthrough',
            connections: [
              ir::PortConnection.new(port_name: :a, signal: 'a', direction: :in),
              ir::PortConnection.new(port_name: :y, signal: 'y', direction: :out)
            ],
            parameters: {}
          )
        ],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      features = described_class.dsl_features_for_module(top)
      expect(features[:behavior]).to be(false)
      expect(features[:sequential]).to be(false)
      expect(features[:memory]).to be(false)
      expect(features[:behavior_plan][:emit]).to be(false)

      source = described_class.to_sources([child, top], top: 'top_struct_only', strict: true).sources.fetch('top_struct_only')
      expect(source).to include('class TopStructOnly < RHDL::Sim::Component')
      expect(source).not_to include('include RHDL::DSL::Behavior')
      expect(source).not_to include('include RHDL::DSL::Sequential')
      expect(source).not_to include('behavior do')
    end

    it 'classifies sequential modules as Sequential plus Behavior' do
      mod = ir::ModuleOp.new(
        name: 'seq_logic',
        ports: [
          ir::Port.new(name: :clk, direction: :in, width: 1),
          ir::Port.new(name: :d, direction: :in, width: 1),
          ir::Port.new(name: :q, direction: :out, width: 1)
        ],
        nets: [],
        regs: [ir::Reg.new(name: :q, width: 1)],
        assigns: [ir::Assign.new(target: :q, expr: ir::Signal.new(name: :q, width: 1))],
        processes: [
          ir::Process.new(
            name: :seq_logic,
            clocked: true,
            clock: :clk,
            statements: [
              ir::SeqAssign.new(target: :q, expr: ir::Signal.new(name: :d, width: 1))
            ]
          )
        ],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      features = described_class.dsl_features_for_module(mod)
      expect(features[:behavior]).to be(true)
      expect(features[:sequential]).to be(true)
      expect(features[:memory]).to be(false)

      source = described_class.to_sources(mod, top: 'seq_logic', strict: true).sources.fetch('seq_logic')
      expect(source).to include('class SeqLogic < RHDL::Sim::SequentialComponent')
      expect(source).to include('include RHDL::DSL::Behavior')
      expect(source).to include('include RHDL::DSL::Sequential')
    end

    it 'classifies explicit CIRCT memory modules with the Memory mixin' do
      mod = ir::ModuleOp.new(
        name: 'mem_component',
        ports: [],
        nets: [],
        regs: [],
        assigns: [],
        processes: [],
        instances: [],
        memories: [ir::Memory.new(name: :ram, depth: 16, width: 8)],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      features = described_class.dsl_features_for_module(mod)
      expect(features[:behavior]).to be(false)
      expect(features[:sequential]).to be(false)
      expect(features[:memory]).to be(true)

      source = described_class.to_sources(mod, top: 'mem_component', strict: true).sources.fetch('mem_component')
      expect(source).to include('include RHDL::DSL::Memory')
      expect(source).not_to include('include RHDL::DSL::Behavior')
      expect(source).not_to include('include RHDL::DSL::Sequential')
    end
  end

  describe '.to_sources' do
    it 'returns in-memory DSL source map for MLIR input' do
      result = described_class.to_sources(simple_mlir, top: 'simple')
      expect(result.success?).to be(true)
      expect(result.sources.keys).to eq(['simple'])
      expect(result.sources['simple']).to include('class Simple')
      expect(result.sources['simple']).to include('y <= (a + b)')
    end

    it 'emits structure + wire declarations for instance-based modules' do
      child = ir::ModuleOp.new(
        name: 'child',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )
      top = ir::ModuleOp.new(
        name: 'top',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [ir::Net.new(name: 'u__y', width: 8)],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: 'u__y', width: 8))],
        processes: [],
        instances: [
          ir::Instance.new(
            name: 'u',
            module_name: 'child',
            connections: [
              ir::PortConnection.new(port_name: :a, signal: 'a', direction: :in),
              ir::PortConnection.new(port_name: :y, signal: 'u__y', direction: :out)
            ],
            parameters: {}
          )
        ],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources([child, top], top: 'top')
      expect(result.success?).to be(true)
      source = result.sources['top']
      expect(source).to include('wire :u__y, width: 8')
      expect(source).to include('instance :u, Child')
      expect(source).to include('port :a => [:u, :a]')
      expect(source).to include('port [:u, :y] => :u__y')
      expect(source).to include('y <= u__y')
    end

    it 'sanitizes invalid ruby identifiers and class names from CIRCT symbols' do
      mlir = <<~MLIR
        hw.module @0.top$mod(%0a: i8, %class: i8) -> (%0y: i8) {
          %sum = comb.add %0a, %class : i8
          hw.output %sum : i8
        }
      MLIR

      result = described_class.to_sources(mlir, top: '0.top$mod')
      expect(result.success?).to be(true)
      source = result.sources['0.top$mod']
      expect(source).to include('class M0TopMod < RHDL::Sim::Component')
      expect(source).to include('input :_0a, width: 8')
      expect(source).to include('input :_class, width: 8')
      expect(source).to include('output :_0y, width: 8')
      expect(source).to include('_0y <= (_0a + _class)')
    end

    it 'emits resettable sequential blocks when imported process metadata carries reset info' do
      mod = ir::ModuleOp.new(
        name: 'seq_with_reset',
        ports: [
          ir::Port.new(name: :clk, direction: :in, width: 1),
          ir::Port.new(name: :rst_l, direction: :in, width: 1),
          ir::Port.new(name: :d, direction: :in, width: 1),
          ir::Port.new(name: :q, direction: :out, width: 1)
        ],
        nets: [],
        regs: [ir::Reg.new(name: :q, width: 1, reset_value: 0)],
        assigns: [ir::Assign.new(target: :q, expr: ir::Signal.new(name: :q, width: 1))],
        processes: [
          ir::Process.new(
            name: :seq_logic,
            clocked: true,
            clock: :clk,
            reset: :rst_l,
            reset_active_low: true,
            reset_values: { q: 0 },
            statements: [
              ir::SeqAssign.new(
                target: :q,
                expr: ir::BinaryOp.new(
                  op: :&,
                  left: ir::Signal.new(name: :rst_l, width: 1),
                  right: ir::Signal.new(name: :d, width: 1),
                  width: 1
                )
              )
            ]
          )
        ],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      source = described_class.to_sources(mod, top: 'seq_with_reset', strict: true).sources.fetch('seq_with_reset')
      expect(source).to include('sequential clock: :clk, reset: :rst_l, reset_values: { q: 0 } do')
      expect(source).to include('q <= d')
      expect(source).not_to include('q <= (rst_l & d)')
    end

    it 'renames numbered-parameter style identifiers so generated behavior stays valid Ruby' do
      mod = ir::ModuleOp.new(
        name: 'numbered_ident',
        ports: [
          ir::Port.new(name: :gclk, direction: :in, width: 1),
          ir::Port.new(name: :y, direction: :out, width: 1)
        ],
        nets: [ir::Net.new(name: '_1', width: 1)],
        regs: [],
        assigns: [
          ir::Assign.new(target: '_1', expr: ir::Signal.new(name: :gclk, width: 1)),
          ir::Assign.new(target: :y, expr: ir::Signal.new(name: '_1', width: 1))
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources(mod, top: 'numbered_ident')
      expect(result.success?).to be(true)
      source = result.sources['numbered_ident']
      expect(source).to include('wire :__1')
      expect(source).to include('__1 <= gclk')
      expect(source).to include('y <= __1')
      expect(source).not_to include('wire :_1')
      expect(source).not_to include('<= _1')
    end

    it 'keeps mixed-case imported module names readable in raised class names' do
      mlir = <<~MLIR
        hw.module @eReg_SavestateV__vhdl_0a463cf78de5(%clk: i1) -> (Dout: i8) {
          %zero = hw.constant 0 : i8
          hw.output %zero : i8
        }
      MLIR

      result = described_class.to_sources(mlir, top: 'eReg_SavestateV__vhdl_0a463cf78de5')
      expect(result.success?).to be(true)
      source = result.sources.fetch('eReg_SavestateV__vhdl_0a463cf78de5')
      expect(source).to include('class ERegSavestateVVhdl0a463cf78de5 < RHDL::Sim::Component')
      expect(source).to include('"eReg_SavestateV__vhdl_0a463cf78de5"')
    end

    it 'raises integer module parameters into DSL parameter declarations' do
      mlir = <<~MLIR
        hw.module @param_mod<WIDTH: i32 = 8>(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.to_sources(mlir, top: 'param_mod')
      expect(result.success?).to be(true)
      source = result.sources['param_mod']
      expect(source).to include('class ParamMod < RHDL::Sim::Component')
      expect(source).to include('parameter :WIDTH, default: 8')
      expect(result.diagnostics.any? { |d| d.op == 'raise.module_params' }).to be(false)
    end

    it 'lowers expression-valued instance inputs through generated bridge wires' do
      child = ir::ModuleOp.new(
        name: 'child',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      top = ir::ModuleOp.new(
        name: 'top_expr_input',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :b, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [ir::Net.new(name: 'u_y', width: 8)],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: 'u_y', width: 8))],
        processes: [],
        instances: [
          ir::Instance.new(
            name: 'u',
            module_name: 'child',
            connections: [
              ir::PortConnection.new(
                port_name: :a,
                signal: ir::BinaryOp.new(
                  op: :+,
                  left: ir::Signal.new(name: :a, width: 8),
                  right: ir::Signal.new(name: :b, width: 8),
                  width: 8
                ),
                direction: :in
              ),
              ir::PortConnection.new(port_name: :y, signal: 'u_y', direction: :out)
            ],
            parameters: {}
          )
        ],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources([child, top], top: 'top_expr_input', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |d| d.op == 'raise.structure' }).to be(false)

      source = result.sources.fetch('top_expr_input')
      expect(source).to include('wire :u__a__bridge, width: 8')
      expect(source).to include('u__a__bridge <= (a + b)')
      expect(source).to include('port :u__a__bridge => [:u, :a]')
    end

    it 'treats structurally-driven outputs as valid without placeholders' do
      child = ir::ModuleOp.new(
        name: 'child_passthrough',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      top = ir::ModuleOp.new(
        name: 'top_struct_only',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [],
        processes: [],
        instances: [
          ir::Instance.new(
            name: 'u',
            module_name: 'child_passthrough',
            connections: [
              ir::PortConnection.new(port_name: :a, signal: 'a', direction: :in),
              ir::PortConnection.new(port_name: :y, signal: 'y', direction: :out)
            ],
            parameters: {}
          )
        ],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources([child, top], top: 'top_struct_only', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.diagnostics.any? { |d| d.op == 'raise.behavior' }).to be(false)
      source = result.sources.fetch('top_struct_only')
      expect(source).to include('port [:u, :y] => :y')
      expect(source).not_to include('y <= 0')
    end

    it 'pretty-prints long logic assignments in behavior blocks' do
      input_names = (1..10).map { |idx| "input_signal_#{idx}" }
      ports = input_names.map { |name| ir::Port.new(name: name, direction: :in, width: 32) }
      ports << ir::Port.new(name: :y, direction: :out, width: 32)

      expr = input_names.drop(1).reduce(ir::Signal.new(name: input_names.first, width: 32)) do |lhs, name|
        ir::BinaryOp.new(
          op: :+,
          left: lhs,
          right: ir::Signal.new(name: name, width: 32),
          width: 32
        )
      end

      mod = ir::ModuleOp.new(
        name: 'long_logic',
        ports: ports,
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: expr)],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources(mod, top: 'long_logic')
      expect(result.success?).to be(true)
      source = result.sources.fetch('long_logic')
      expect(source).to match(/y <=\n\s+\(/)
      expect(source.scan('[31..0]').size).to eq(input_names.size - 1)
    end

    it 'raises deep mux chains without stack overflow' do
      chain = ir::Literal.new(value: 0, width: 1)
      sel = ir::Signal.new(name: :sel, width: 1)
      3000.times do |idx|
        chain = ir::Mux.new(
          condition: sel,
          when_true: ir::Literal.new(value: (idx & 1), width: 1),
          when_false: chain,
          width: 1
        )
      end

      mod = ir::ModuleOp.new(
        name: 'deep_mux',
        ports: [
          ir::Port.new(name: :sel, direction: :in, width: 1),
          ir::Port.new(name: :y, direction: :out, width: 1)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: chain)],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources(mod, top: 'deep_mux', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.sources.fetch('deep_mux')).to include('y <=')
    end

    it 'raises shared mux DAGs by hoisting repeated subexpressions into locals' do
      sel = ir::Signal.new(name: :sel, width: 1)
      shared = ir::Signal.new(name: :a, width: 1)
      120.times do |idx|
        shared = ir::Mux.new(
          condition: idx.even? ? sel : ir::UnaryOp.new(op: :'~', operand: sel, width: 1),
          when_true: shared,
          when_false: shared,
          width: 1
        )
      end

      mod = ir::ModuleOp.new(
        name: 'shared_mux_dag',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 1),
          ir::Port.new(name: :sel, direction: :in, width: 1),
          ir::Port.new(name: :y, direction: :out, width: 1)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: shared)],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = nil
      expect do
        Timeout.timeout(2) do
          result = described_class.to_sources(mod, top: 'shared_mux_dag', strict: true)
        end
      end.not_to raise_error

      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      source = result.sources.fetch('shared_mux_dag')
      expect(source).to include('local(:y_expr_0_local_0')
      expect(source).to include('y <=')
    end

    it 'raises shared sequential mux DAGs by hoisting repeated subexpressions into locals' do
      sel = ir::Signal.new(name: :sel, width: 1)
      shared = ir::Signal.new(name: :d, width: 8)
      80.times do |idx|
        shared = ir::Mux.new(
          condition: idx.even? ? sel : ir::UnaryOp.new(op: :'~', operand: sel, width: 1),
          when_true: shared,
          when_false: shared,
          width: 8
        )
      end

      mod = ir::ModuleOp.new(
        name: 'shared_seq_mux_dag',
        ports: [
          ir::Port.new(name: :clk, direction: :in, width: 1),
          ir::Port.new(name: :sel, direction: :in, width: 1),
          ir::Port.new(name: :d, direction: :in, width: 8),
          ir::Port.new(name: :q, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :q, expr: ir::Signal.new(name: :q_reg, width: 8))],
        processes: [
          ir::Process.new(
            name: 'p0',
            statements: [ir::SeqAssign.new(target: :q_reg, expr: shared)],
            clocked: true,
            clock: :clk
          )
        ],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = nil
      expect do
        Timeout.timeout(2) do
          result = described_class.to_sources(mod, top: 'shared_seq_mux_dag', strict: true)
        end
      end.not_to raise_error

      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      source = result.sources.fetch('shared_seq_mux_dag')
      expect(source).to include('local(:q_reg_seq_0_local_0')
      expect(source).to include('q_reg <=')
    end

    it 'raises IR case expressions into case_expr helpers instead of default-only fallbacks' do
      mod = ir::ModuleOp.new(
        name: 'raised_case_expr',
        ports: [
          ir::Port.new(name: :sel, direction: :in, width: 2),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: :y,
            expr: ir::Case.new(
              selector: ir::Signal.new(name: :sel, width: 2),
              cases: {
                [0] => ir::Literal.new(value: 1, width: 8),
                [2, 3] => ir::Literal.new(value: 5, width: 8)
              },
              default: ir::Literal.new(value: 9, width: 8),
              width: 8
            )
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_sources(mod, top: 'raised_case_expr', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      source = result.sources.fetch('raised_case_expr')
      expect(source).to include('case_expr(sel, { 0 => lit(1, width: 8), [2, 3] => lit(5, width: 8) }, default: lit(9, width: 8), width: 8)')
    end

    it 'round-trips raised IR case expressions back through to_circt_nodes' do
      mod = ir::ModuleOp.new(
        name: 'raised_case_roundtrip',
        ports: [
          ir::Port.new(name: :sel, direction: :in, width: 2),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: :y,
            expr: ir::Case.new(
              selector: ir::Signal.new(name: :sel, width: 2),
              cases: {
                [0] => ir::Literal.new(value: 1, width: 8),
                [2, 3] => ir::Literal.new(value: 5, width: 8)
              },
              default: ir::Literal.new(value: 9, width: 8),
              width: 8
            )
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_components(mod, top: 'raised_case_roundtrip', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      component = result.components.fetch('raised_case_roundtrip')
      rebuilt = component.to_circt_nodes(top_name: 'raised_case_roundtrip')
      expr = rebuilt.assigns.find { |assign| assign.target.to_s == 'y' }&.expr

      expect(expr).not_to be_nil

      evaluate_expr = lambda do |node, sel_value|
        case node
        when ir::Literal
          node.value
        when ir::Signal
          expect(node.name.to_s).to eq('sel')
          sel_value
        when ir::BinaryOp
          left = evaluate_expr.call(node.left, sel_value)
          right = evaluate_expr.call(node.right, sel_value)
          case node.op.to_sym
          when :==
            left == right ? 1 : 0
          else
            raise "unexpected op #{node.op.inspect}"
          end
        when ir::Mux
          cond = evaluate_expr.call(node.condition, sel_value)
          branch = cond.to_i.zero? ? node.when_false : node.when_true
          evaluate_expr.call(branch, sel_value)
        else
          raise "unexpected expr #{node.class}"
        end
      end

      expect(evaluate_expr.call(expr, 0)).to eq(1)
      expect(evaluate_expr.call(expr, 1)).to eq(9)
      expect(evaluate_expr.call(expr, 2)).to eq(5)
      expect(evaluate_expr.call(expr, 3)).to eq(5)
    end
  end

  describe '.format_output_dir' do
    it 'formats generated ruby files with SyntaxTree' do
      file = File.join(tmp_dir, 'format_me.rb')
      File.write(file, "class FormatMe\n  def call;1+2;end\nend\n")

      result = described_class.format_output_dir(tmp_dir)
      expect(result.success?).to be(true)
      expect(result.diagnostics).to be_empty

      formatted = File.read(file)
      expect(formatted).to include('def call')
      expect(formatted).to include('1 + 2')
      expect(formatted).not_to include('def call;1+2;end')
    end
  end

  describe '.to_components' do
    it 'reports colliding Ruby instance names before publishing any of the raised classes' do
      text = <<~MLIR
        hw.module @Bank(in %a: i8, out q: i8) {
          hw.output %a : i8
        }
        hw.module @Cache(in %a: i8, in %b: i8, out x: i8, out y: i8) {
          %x = hw.instance "way.0" @Bank(a: %a: i8) -> (q: i8)
          %y = hw.instance "way_0" @Bank(a: %b: i8) -> (q: i8)
          hw.output %x, %y : i8, i8
        }
      MLIR
      design = RHDL::Codegen::CIRCT::Design.from_mlir(text)
      namespace = Module.new
      result = described_class.to_components(design, namespace: namespace, strict: true)
      expect(result).not_to be_success
      expect(result.components).to be_empty
      expect(namespace.constants(false)).to be_empty
      expect(result.diagnostics.map(&:message).join).to match(/Cache.*way\.0.*way_0/)
    end

    it 'reports colliding Ruby port names on otherwise legal hardware' do
      text = <<~MLIR
        hw.module @Inputs(in %a.b: i8, in %a_b: i8, out y: i8) {
          hw.output %a.b : i8
        }
      MLIR
      design = RHDL::Codegen::CIRCT::Design.from_mlir(text)
      result = described_class.to_sources(design)
      expect(result.sources).to be_empty
      expect(result.diagnostics.map(&:message).join).to match(/Inputs.*a\.b.*a_b/)
    end

    it 'reports colliding Ruby constants before one raised module overwrites another' do
      text = <<~MLIR
        hw.module @a_b() { hw.output }
        hw.module @a__b() { hw.output }
      MLIR
      result = described_class.to_sources(text, strict: true)
      expect(result).not_to be_success
      expect(result.sources).to be_empty
      expect(result.diagnostics.map(&:message).join).to match(/a_b.*a__b.*AB/)
    end

    it 'raises text and bytecode from typed operations with the legacy assembly reader disabled' do
      text = <<~MLIR
        hw.module @increment(in %x: i8, out y: i8) {
          %one = hw.constant 1 : i8
          %sum = comb.add %x, %one : i8
          hw.output %sum : i8
        }
      MLIR
      bytecode = RHDL::Codegen::CIRCT::Design.from_mlir(text).bytecode
      expect(RHDL::Codegen::CIRCT::Import).not_to receive(:from_mlir)
      [text, bytecode].each do |input|
        result = RHDL::Codegen.raise_circt_components(input, top: 'increment', strict: true)
        expect(result).to be_success
        component = result.components.fetch('increment')
        expect(component.to_circt_design(fresh: true).operations.map(&:name)).to include('comb.add')
        dut = component.new('dut')
        dut.set_input(:x, 255)
        dut.propagate
        expect(dut.get_output(:y)).to eq(0)
      end
    end

    it 'does not silently reinterpret broken modern assembly as a legacy source' do
      expect(RHDL::Codegen::CIRCT::Import).not_to receive(:from_mlir)
      malformed = "hw.module @broken(out y: i8) { hw.output %undeclared : i8 }"
      result = described_class.to_components(malformed, strict: true)
      expect(result).not_to be_success
      expect(result.components).to be_empty
      expect(result.diagnostics.first.op).to eq('raise.verify')
    end

    it 'keeps pre-profile arrow signatures available to existing Ruby source generators' do
      result = described_class.to_sources(simple_mlir, strict: true)
      expect(result).to be_success
      expect(result.sources.keys).to eq(['simple'])
    end

    it 'raises a verified design or import result instead of returning an empty success' do
      text = <<~MLIR
        hw.module @increment(in %x: i8, out y: i8) {
          %one = hw.constant 1 : i8
          %sum = comb.add %x, %one : i8
          hw.output %sum : i8
        }
      MLIR
      imported, design = RHDL::Codegen::CIRCT::Design.import_mlir(text)
      [design, imported].each do |input|
        result = described_class.to_components(input, strict: true)
        expect(result).to be_success
        component = result.components.fetch('increment')
        expect(component.to_mlir_hierarchy(fresh: true)).to include('comb.add')
      end
    end

    %i[text import].each do |input|
      it "keeps a failed strict #{input} out of the caller's namespace" do
        text = <<~MLIR
          hw.module @partial(in %x: i8, out y: i8) {
            %mem = seq.firmem 2, 1, undefined, port_order : <4 x 8>
            hw.output %x : i8
          }
        MLIR
        source = input == :text ? text : RHDL::Codegen.import_circt_mlir(text, strict: true)
        namespace = Module.new
        result = described_class.to_components(source, namespace: namespace, strict: true)
        expect(result).not_to be_success
        expect(result.diagnostics.map(&:op)).to include('seq.firmem')
        expect(result.components).to be_empty
        expect(namespace.constants(false)).to be_empty
      end
    end

    it 'wraps intermediate arithmetic at the MLIR width before concatenations and comparisons' do
      mlir = <<~MLIR
        hw.module @wrap(%a: i4, %b: i4) -> (packed: i12, larger: i1, shifted: i1) {
          %sum = comb.add %a, %b : i4
          %product = comb.mul %a, %b : i4
          %packed = comb.concat %a, %sum, %product : i4, i4, i4
          %diff = comb.sub %a, %b : i4
          %larger = comb.icmp ugt %diff, %a : i4
          %nine = hw.constant 9 : i4
          %shift = comb.shl %nine, %b : i4
          %shifted = comb.icmp ult %shift, %nine : i4
          hw.output %packed, %larger, %shifted : i12, i1, i1
        }
      MLIR

      result = described_class.to_components(mlir, namespace: Module.new, top: 'wrap', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      component = result.components.fetch('wrap')
      dut = component.new
      dut.set_input(:a, 15)
      dut.set_input(:b, 2)
      dut.propagate
      expect(dut.get_output(:packed)).to eq(0xf1e)
      expect(dut.get_output(:shifted)).to eq(1)
      dut.set_input(:a, 1)
      dut.propagate
      expect(dut.get_output(:larger)).to eq(1)

      rebuilt = component.to_ir(top_name: 'wrap')
      expect(rebuilt).to include('comb.add %a, %b : i4', 'comb.mul %a, %b : i4')
      expect(rebuilt).not_to include('comb.extract')
    end

    it 'preserves explicit zero extension inside concatenations' do
      mlir = <<~MLIR
        hw.module @extended(%a: i4) -> (y: i12) {
          %ext = arith.extui %a : i4 to i8
          %packed = comb.concat %a, %ext : i4, i8
          hw.output %packed : i12
        }
      MLIR
      result = described_class.to_components(mlir, namespace: Module.new, top: 'extended', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      dut = result.components.fetch('extended').new
      dut.set_input(:a, 10)
      dut.propagate
      expect(dut.get_output(:y)).to eq(0xa0a)
    end

    it 'narrows a sum locally without discarding the carry used by another expression' do
      a = ir::Signal.new(name: :a, width: 4)
      b = ir::Signal.new(name: :b, width: 4)
      sum = ir::BinaryOp.new(op: :+, left: a, right: b, width: 5)
      low = ir::Resize.new(expr: sum, width: 4)
      carry = ir::Slice.new(base: sum, range: 4..4, width: 1)
      packed = ir::Concat.new(parts: [carry, a, low], width: 9)
      mod = ir::ModuleOp.new(
        name: 'carry_out',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 4),
          ir::Port.new(name: :b, direction: :in, width: 4),
          ir::Port.new(name: :y, direction: :out, width: 9)
        ],
        nets: [], regs: [], processes: [],
        assigns: [ir::Assign.new(target: :y, expr: packed)]
      )

      result = described_class.to_components(mod, namespace: Module.new, top: 'carry_out', strict: true)
      component = result.components.fetch('carry_out')
      dut = component.new
      dut.set_input(:a, 15)
      dut.set_input(:b, 1)
      dut.propagate
      expect(dut.get_output(:y)).to eq(0x1f0)
      expect(component.to_ir(top_name: 'carry_out')).to include('from 4 : (i5) -> i1')
    end

    it 'loads raised classes into provided namespace' do
      namespace = Module.new
      result = described_class.to_components(simple_mlir, namespace: namespace, top: 'simple')
      expect(result.success?).to be(true)
      expect(result.components.keys).to eq(['simple'])
      expect(result.components['simple']).to be < RHDL::Sim::Component
      expect(namespace.const_defined?(:Simple, false)).to be(true)
    end

    it 'replaces an existing class constant in namespace on reload' do
      namespace = Module.new
      namespace.const_set(:Simple, Class.new)

      result = described_class.to_components(simple_mlir, namespace: namespace, top: 'simple')
      expect(result.success?).to be(true)
      expect(result.components['simple']).to be < RHDL::Sim::Component
      expect(namespace.const_get(:Simple, false)).to eq(result.components['simple'])
    end

    it 'loads hierarchical components even when parent appears before child in source order' do
      hierarchy_mlir = <<~MLIR
        hw.module @top(%a: i8) -> (y: i8) {
          %u_y = hw.instance "u" @child(a: %a: i8) -> (y: i8)
          hw.output %u_y : i8
        }

        hw.module @child(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }
      MLIR

      namespace = Module.new
      result = described_class.to_components(hierarchy_mlir, namespace: namespace, top: 'top')
      expect(result.success?).to be(true)
      expect(result.components.keys).to include('top', 'child')
      expect(namespace.const_defined?(:Top, false)).to be(true)
      expect(namespace.const_defined?(:Child, false)).to be(true)
    end

    it 'preserves instance module refs when raising into an anonymous namespace' do
      hierarchy_mlir = <<~MLIR
        hw.module @top(%a: i8) -> (y: i8) {
          %u_y = hw.instance "u" @child(a: %a: i8) -> (y: i8)
          hw.output %u_y : i8
        }

        hw.module @child(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.to_components(hierarchy_mlir, namespace: Module.new, top: 'top')
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      expect(result.components.fetch('child').verilog_module_name).to eq('child')

      top = result.components.fetch('top')
      instance_def = top._instance_defs.find { |inst| inst[:name] == :u }
      expect(instance_def).not_to be_nil
      expect(instance_def[:module_name]).to eq('child')

      emitted_mlir = top.to_ir(top_name: 'top')
      expect(emitted_mlir).to include('hw.instance "u" @child(')
    end

    it 'supports uppercase signal names in raised behavior when re-emitting MLIR' do
      mod = ir::ModuleOp.new(
        name: 'caps',
        ports: [ir::Port.new(name: :DDRAM_CLK, direction: :out, width: 1)],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :DDRAM_CLK, expr: ir::Literal.new(value: 0, width: 1))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_components(mod, namespace: Module.new, top: 'caps')
      expect(result.success?).to be(true)
      expect(result.components).to include('caps')

      emitted_mlir = nil
      expect { emitted_mlir = result.components.fetch('caps').to_ir(top_name: 'caps') }.not_to raise_error
      expect(emitted_mlir).to include('hw.module @caps')
    end

    it 'keeps uppercase expression temporaries out of the Ruby constant table' do
      value = ir::Signal.new(name: :data, width: 2)
      shared = ir::Slice.new(base: value, range: 0..0, width: 1)
      concat = ir::Concat.new(parts: [shared, shared], width: 2)
      outputs = %i[Y BUS_Dout_with_a_long_hardware_signal_name]
      mod = ir::ModuleOp.new(
        name: 'upper_locals',
        ports: [ir::Port.new(name: :data, direction: :in, width: 2)] +
          outputs.map { |name| ir::Port.new(name: name, direction: :out, width: 2) },
        nets: [], regs: [], processes: [],
        assigns: outputs.map { |name| ir::Assign.new(target: name, expr: concat) }
      )
      result = described_class.to_components(mod, namespace: Module.new, strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
      top = result.components.fetch('upper_locals')
      first = top.to_mlir_hierarchy(fresh: true)
      expect(first).to include('comb.concat')
      expect(top.constants(false)).to be_empty
      expect(top.to_mlir_hierarchy(fresh: true)).to eq(first)
    end

    it 'rebuilds fresh CIRCT modules when re-emitting raised components' do
      mod = ir::ModuleOp.new(
        name: 'cached_roundtrip',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_components(mod, namespace: Module.new, top: 'cached_roundtrip')
      expect(result.success?).to be(true)
      component = result.components.fetch('cached_roundtrip')

      expect(component).to receive(:build_circt_module).and_call_original

      emitted_mlir = component.to_ir(top_name: 'cached_roundtrip')
      expect(emitted_mlir).to include('hw.module @cached_roundtrip')
      expect(emitted_mlir).to include('hw.output %a : i8')
    end

    it 'regenerates fresh MLIR when re-emitting raised components from MLIR input' do
      mlir = <<~MLIR
        hw.module @cached_text(%a: i8) -> (y: i8) {
          hw.output %a : i8
        }
      MLIR

      result = described_class.to_components(mlir, namespace: Module.new, top: 'cached_text')
      expect(result.success?).to be(true)
      component = result.components.fetch('cached_text')

      expect(component).to receive(:build_circt_module).and_call_original

      emitted_mlir = component.to_ir(top_name: 'cached_text')
      expect(emitted_mlir).to include('hw.module @cached_text')
      expect(emitted_mlir).to include('hw.output %a : i8')
    end

    it 'renames fresh CIRCT output without relying on cached imported modules' do
      mod = ir::ModuleOp.new(
        name: 'rename_me',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 1),
          ir::Port.new(name: :y, direction: :out, width: 1)
        ],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Signal.new(name: :a, width: 1))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_components(mod, namespace: Module.new, top: 'rename_me')
      expect(result.success?).to be(true)
      component = result.components.fetch('rename_me')

      expect(component).to receive(:build_circt_module).and_call_original
      emitted_mlir = component.to_ir(top_name: 'renamed_copy')
      expect(emitted_mlir).to include('hw.module @renamed_copy')
      expect(emitted_mlir).not_to include('hw.module @rename_me(')
    end

    it 'renames fresh MLIR output without relying on cached imported text' do
      mlir = <<~MLIR
        hw.module @rename_text(%a: i1) -> (y: i1) {
          hw.output %a : i1
        }
      MLIR

      result = described_class.to_components(mlir, namespace: Module.new, top: 'rename_text')
      expect(result.success?).to be(true)
      component = result.components.fetch('rename_text')

      expect(component).to receive(:build_circt_module).and_call_original
      emitted_mlir = component.to_ir(top_name: 'renamed_text_copy')
      expect(emitted_mlir).to include('hw.module @renamed_text_copy')
      expect(emitted_mlir).not_to include('hw.module @rename_text(')
    end

    it 'keeps the unsigned comparison when the left operand is an output proxy' do
      mod = ir::ModuleOp.new(
        name: 'cmp_internal',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :b, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 1)
        ],
        nets: [ir::Net.new(name: :w, width: 8)],
        regs: [],
        assigns: [
          ir::Assign.new(target: :w, expr: ir::Signal.new(name: :a, width: 8)),
          ir::Assign.new(
            target: :y,
            expr: ir::BinaryOp.new(
              op: :<=,
              left: ir::Signal.new(name: :w, width: 8),
              right: ir::Signal.new(name: :b, width: 8),
              width: 1
            )
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      source_result = described_class.to_sources(mod, top: 'cmp_internal', strict: true)
      expect(source_result.success?).to be(true), source_result.diagnostics.map(&:message).join("\n")
      expect(source_result.sources.fetch('cmp_internal')).to include('y <= (w).ule(b)')

      component_result = described_class.to_components(mod, namespace: Module.new, top: 'cmp_internal', strict: true)
      expect(component_result.success?).to be(true), component_result.diagnostics.map(&:message).join("\n")

      emitted_mlir = nil
      expect do
        emitted_mlir = component_result.components.fetch('cmp_internal').to_ir(top_name: 'cmp_internal')
      end.not_to raise_error
      expect(emitted_mlir).to include('comb.icmp ule')
      expect(emitted_mlir).not_to include('comb.or')
    end

    it 'preserves unsigned predicate identity and equality in raised Ruby and fresh CIRCT' do
      mlir = <<~MLIR
        hw.module @bounds(in %a : i8, in %b : i8, out le : i1, out ge : i1) {
          %x = comb.icmp ule %a, %b : i8
          %y = comb.icmp uge %a, %b : i8
          hw.output %x, %y : i1, i1
        }
      MLIR
      klass = described_class.to_components(mlir, namespace: Module.new, top: 'bounds', strict: true).components.fetch('bounds')
      expect(klass.to_ir).to include('comb.icmp ule', 'comb.icmp uge')
      dut = klass.new('bounds')
      [0, 127, 128, 255].product([0, 128, 255]).each do |a, b|
        dut.set_input(:a, a)
        dut.set_input(:b, b)
        dut.propagate
        expect(dut.get_output(:le)).to eq(a <= b ? 1 : 0)
        expect(dut.get_output(:ge)).to eq(a >= b ? 1 : 0)
      end
    end
  end

  describe '.to_dsl' do
    it 'raises CIRCT nodes into Ruby DSL files' do
      mod = ir::ModuleOp.new(
        name: 'simple',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :b, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: :y,
            expr: ir::BinaryOp.new(
              op: :+,
              left: ir::Signal.new(name: :a, width: 8),
              right: ir::Signal.new(name: :b, width: 8),
              width: 8
            )
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'simple')
      expect(result.success?).to be(true)
      expect(result.files_written).to eq([File.join(tmp_dir, 'simple.rb')])

      generated = File.read(result.files_written.first)
      expect(generated).to include('class Simple')
      expect(generated).to include('behavior do')
      expect(generated).to include('y <= (a + b)')
    end

    it 'writes readable snake-case file names for mixed-case imported module names' do
      mod = ir::ModuleOp.new(
        name: 'eReg_SavestateV__vhdl_0a463cf78de5',
        ports: [ir::Port.new(name: :Dout, direction: :out, width: 8)],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :Dout, expr: ir::Literal.new(value: 0, width: 8))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'eReg_SavestateV__vhdl_0a463cf78de5')
      expect(result.success?).to be(true)
      expect(result.files_written).to eq([File.join(tmp_dir, 'e_reg_savestate_v__vhdl_0a463cf78de5.rb')])

      generated = File.read(result.files_written.first)
      expect(generated).to include('class ERegSavestateVVhdl0a463cf78de5')
      expect(generated).not_to include('class M12egSavestat12Vhdl0a463cf78de5')
    end

    it 'preserves DSL <= assignment statements when format mode is enabled' do
      mod = ir::ModuleOp.new(
        name: 'formatted_assign',
        ports: [
          ir::Port.new(name: :a, direction: :in, width: 8),
          ir::Port.new(name: :b, direction: :in, width: 8),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        assigns: [
          ir::Assign.new(
            target: :y,
            expr: ir::BinaryOp.new(
              op: :+,
              left: ir::Signal.new(name: :a, width: 8),
              right: ir::Signal.new(name: :b, width: 8),
              width: 8
            )
          )
        ],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'formatted_assign', format: true)
      expect(result.success?).to be(true)

      generated = File.read(File.join(tmp_dir, 'formatted_assign.rb'))
      expect(generated).to include('y <= ')
      expect(generated).not_to match(/^\s*y\s*$/)
      expect { Module.new.module_eval(generated, 'formatted_assign.rb', 1) }.not_to raise_error
    end

    it 'fails output recovery when assignments are missing instead of emitting placeholders' do
      mod = ir::ModuleOp.new(
        name: 'placeholder',
        ports: [ir::Port.new(name: :y, direction: :out, width: 1)],
        nets: [],
        regs: [],
        assigns: [],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'placeholder', strict: true)
      expect(result.success?).to be(false)
      expect(
        result.diagnostics.any? do |d|
          d.op == 'raise.behavior' && d.severity.to_s == 'error'
        end
      ).to be(true)

      generated = File.read(File.join(tmp_dir, 'placeholder.rb'))
      expect(generated).not_to include('y <= 0')
    end

    it 'emits MemoryRead expressions and memory write ports in strict mode' do
      mod = ir::ModuleOp.new(
        name: 'unsupported_expr',
        ports: [
          ir::Port.new(name: :clk, direction: :in, width: 1),
          ir::Port.new(name: :addr, direction: :in, width: 8),
          ir::Port.new(name: :din, direction: :in, width: 8),
          ir::Port.new(name: :we, direction: :in, width: 1),
          ir::Port.new(name: :y, direction: :out, width: 8)
        ],
        nets: [],
        regs: [],
        memories: [ir::Memory.new(name: :ram, depth: 16, width: 8, initial_data: [])],
        assigns: [
          ir::Assign.new(
            target: :y,
            expr: ir::MemoryRead.new(
              memory: :ram,
              addr: ir::Signal.new(name: :addr, width: 8),
              width: 8
            )
          )
        ],
        processes: [],
        instances: [],
        write_ports: [
          ir::MemoryWritePort.new(
            memory: :ram,
            clock: :clk,
            addr: ir::Signal.new(name: :addr, width: 8),
            data: ir::Signal.new(name: :din, width: 8),
            enable: ir::Signal.new(name: :we, width: 1)
          )
        ],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'unsupported_expr', strict: true)
      expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")

      generated = File.read(File.join(tmp_dir, 'unsupported_expr.rb'))
      expect(generated).to include('memory :ram, depth: 16, width: 8')
      expect(generated).to include('sync_write :ram, clock: :clk')
      expect(generated).to include('mem_read_expr(:ram, addr, width: 8)')
    end

    it 'returns an error diagnostic when requested top module is missing' do
      mod = ir::ModuleOp.new(
        name: 'exists',
        ports: [ir::Port.new(name: :y, direction: :out, width: 1)],
        nets: [],
        regs: [],
        assigns: [ir::Assign.new(target: :y, expr: ir::Literal.new(value: 1, width: 1))],
        processes: [],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'missing')
      expect(result.success?).to be(false)
      expect(result.diagnostics.any? { |d| d.severity.to_s == 'error' && d.message.include?("Top module 'missing' not found") }).to be(true)
      expect(result.files_written).to include(File.join(tmp_dir, 'exists.rb'))
    end

    it 'lowers sequential if-chains into mux-based assignments' do
      mod = ir::ModuleOp.new(
        name: 'seq_if',
        ports: [
          ir::Port.new(name: :clk, direction: :in, width: 1),
          ir::Port.new(name: :d, direction: :in, width: 1),
          ir::Port.new(name: :q, direction: :out, width: 1)
        ],
        nets: [],
        regs: [ir::Reg.new(name: :q, width: 1)],
        assigns: [ir::Assign.new(target: :q, expr: ir::Signal.new(name: :q, width: 1))],
        processes: [
          ir::Process.new(
            name: :seq_logic,
            clocked: true,
            clock: :clk,
            statements: [
              ir::If.new(
                condition: ir::Signal.new(name: :d, width: 1),
                then_statements: [
                  ir::SeqAssign.new(target: :q, expr: ir::Literal.new(value: 1, width: 1))
                ],
                else_statements: []
              )
            ]
          )
        ],
        instances: [],
        memories: [],
        write_ports: [],
        sync_read_ports: [],
        parameters: {}
      )

      result = described_class.to_dsl(mod, out_dir: tmp_dir, top: 'seq_if')
      expect(result.success?).to be(true)
      expect(result.diagnostics.any? { |d| d.op == 'raise.sequential_if' }).to be(false)

      generated = File.read(File.join(tmp_dir, 'seq_if.rb'))
      expect(generated).to include('sequential clock: :clk do')
      expect(generated).to include('q <= mux(d, lit(1, width: 1), q)')
    end
  end
end
