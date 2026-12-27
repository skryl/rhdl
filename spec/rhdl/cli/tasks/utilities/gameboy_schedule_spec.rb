# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli/tasks/utilities/gameboy_schedule/scheduler'

RSpec.describe RHDL::CLI::Tasks::GameBoySchedule do
  let(:logic) { described_class::Logic.new }

  describe 'specialization of Verilator expressions' do
    let(:opcode) { logic.signal('opcode', 8) }
    let(:value) { logic.signal('value', 8) }

    it 'preserves simultaneous reads, unsigned width and shared subexpressions' do
      step = logic.apply(:add, 8, value, logic.literal(8, 1))
      expect(logic.apply(:add, 8, value, logic.literal(8, 1))).to equal(step)
      result = logic.bind({ inc: step, old: value }, value => 255)
      expect(result.transform_values(&:constant)).to eq(inc: 0, old: 255)
      expect(logic.bind({ inc: step }, value => 1)[:inc].constant).to eq(2)
    end

    it 'specializes a hardware condition without replacing a data path that reads the same register' do
      equal = logic.apply(:eq, 1, opcode, logic.literal(8, 0x12))
      path = logic.apply(:cond, 8, equal, opcode, value)
      expect(logic.bind({ bus: path }, equal => 1).fetch(:bus)).to equal(opcode)
      expect(logic.bind({ bus: path }, equal => 0).fetch(:bus)).to equal(value)
    end

    it 'only uses bitwise logical AND when both operands are one bit' do
      expect(logic.apply(:logand, 1, logic.literal(1, 1), logic.literal(1, 0)).constant).to eq(0)
      expect { logic.apply(:logand, 1, opcode, value) }.to raise_error(/one-bit.*LOGAND/)
    end

    it 'folds selectors across concatenations and wraps shifts' do
      pair = logic.apply(:concat, 16, opcode, value)
      expect(logic.apply(:sel, 8, pair, logic.literal(32, 8), logic.literal(32, 8))).to equal(opcode)
      shifted = logic.apply(:shiftl, 8, logic.literal(8, 0xff), logic.literal(8, 40))
      expect(shifted.constant).to eq(0)
    end

    it 'uses the dynamic selector only to group equivalent control expressions' do
      match = logic.apply(:lt, 1, opcode, logic.literal(8, 0x80))
      bus = logic.apply(:cond, 8, match, opcode, value)
      groups = described_class::Dispatch.new(logic, opcode).groups('bus' => bus)
      expect(groups).to eq({ 'bus' => opcode } => (0...128).to_a, { 'bus' => value } => (128...256).to_a)
    end

    it 'rejects unrecognized operations even when their operands are constants' do
      expect { logic.apply(:unknown, 4, logic.literal(4, 1)) }.to raise_error(/unsupported.*unknown/i)
    end
  end

  describe 'Verilator JSON compatibility' do
    # This projection of --json-only --flatten needs no Verilator installation.
    let(:clock) { { 'type' => 'VARREF', 'name' => 'clk_sys', 'dtypep' => 'bit' } }
    let(:q) { clock.merge('name' => 'chip.q') }
    let(:edge) { { 'type' => 'SENITEM', 'sensp' => [clock], 'edgeType' => 'POS' } }
    let(:always) do
      {
        'type' => 'ALWAYS',
        'sensesp' => [{ 'type' => 'SENTREE', 'sensesp' => [edge] }],
        'stmtsp' => [{ 'type' => 'ASSIGNDLY', 'lhsp' => [q],
                       'rhsp' => [{ 'type' => 'NOT', 'lhsp' => [q], 'dtypep' => 'bit' }] }]
      }
    end
    let(:tree) do
      scope = { 'type' => 'SCOPE', 'name' => 'TOP', 'blocksp' => [always] }
      top = { 'type' => 'TOPSCOPE', 'scopep' => [scope] }
      variables = [clock, q].map { |ref| ref.merge('type' => 'VAR') }
      {
        'type' => 'NETLIST', 'modulesp' => [{ 'name' => '$root', 'type' => 'MODULE', 'stmtsp' => variables + [top] }],
        'miscsp' => [{ 'type' => 'TYPETABLE', 'typesp' => [{ 'type' => 'BASICDTYPE', 'addr' => 'bit' }] }]
      }
    end
    let(:design) { described_class::Design.new(tree, 'CData/*0:0*/ chip__DOT__q;') }

    it 'preserves a positive-edge register and its old value' do
      expression = design.updates.fetch('chip.q')
      expect(expression.op).to eq(:not)
      expect(expression.args).to eq([design.signal('chip.q')])
    end

    it 'captures old register values before issuing any clocked writes' do
      emitter = described_class::Emitter.new(design)
      source = design.signal('chip.q')
      stores = emitter.capture('chip.q' => source)
      expect(emitter.lines.join).to include('r.chip__DOT__q')
      expect(stores.join).to match(/r.chip__DOT__q = copy/)
    end

    it 'rejects an unsupported wide data path before invoking the C++ compiler' do
      emitter = described_class::Emitter.new(design)
      wide = design.logic.apply(:extend, 96, design.signal('chip.q'))
      expect { emitter.emit(wide) }.to raise_error(/wide.*96/i)
    end

    it 'rejects absent compiled state and unsupported operators' do
      expect { design.field('chip.not_a_register') }.to raise_error(/Missing compiled/)
      always['stmtsp'].first['rhsp'].first['type'] = 'DPI'
      expect { described_class::Design.new(tree, 'CData chip__DOT__q;') }.to raise_error(/operation dpi/)
    end

    it 'rejects a second clocked RAM writer rather than choosing an arbitrary port' do
      dest = { 'type' => 'ARRAYSEL', 'fromp' => [q], 'bitp' => [clock] }
      store = { 'type' => 'ASSIGNDLY', 'lhsp' => [dest], 'rhsp' => [clock] }
      always['stmtsp'] = [{ 'type' => 'IF', 'condp' => [clock], 'thensp' => [store], 'elsesp' => [] }]
      tree['modulesp'].first['stmtsp'].last['scopep'].first['blocksp'] << always.dup
      expect { design }.to raise_error(/Multiple.*writers.*chip.q/)
    end

    it 'checks a gated register read against its width and hold arm' do
      value = { 'type' => 'NOT', 'lhsp' => [q], 'dtypep' => 'bit' }
      mux = { 'type' => 'COND', 'condp' => [q], 'thenp' => [value], 'elsep' => [q], 'dtypep' => 'bit' }
      always['stmtsp'].first['rhsp'] = [mux]
      expect(design.enabled_source('chip.q', 1).op).to eq(:not)
      expect { design.enabled_source('chip.q', 8) }.to raise_error(/gated 8-bit.*chip.q/)
    end

    it 'rejects a gated read without a register hold' do
      expect { design.enabled_source('chip.q', 1) }.to raise_error(/gated 1-bit.*chip.q/)
    end

    it 'rejects changed or unsupported clocks before emitting an optimized path' do
      edge['edgeType'] = 'NEG'
      expect { design }.to raise_error(/positive edge/i)
    end

    it 'rejects a new behavioral block instead of omitting its state changes' do
      always['type'] = 'ALWAYSPOST'
      expect { design }.to raise_error(/ALWAYSPOST/)
    end

    it 'reports an incompatible Verilator schema in the build step' do
      tree.delete('modulesp')
      expect { design }.to raise_error(/Verilator.*modulesp/)
    end
  end
end
