# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require 'rhdl/sim/native/ir/simulator'
require 'rhdl/sim/native/abi'

RSpec.describe RHDL::Sim::Native::ABI do
  [RHDL::Sim::Native::ABI::Simulator, RHDL::Sim::Native::IR::Simulator].each do |simulator_class|
    it "releases temporary buffers on success, early return and exceptions in #{simulator_class}" do
      simulator = simulator_class.allocate
      buffer = nil
      simulator.instance_variable_set(:@fn_runner_mem, lambda do |_ctx, _op, _space, _offset, ptr, len, _flags|
        buffer = ptr
        ptr[0, len] = 'ab'
        len
      end)
      expect(simulator.runner_read_memory(0, 2)).to eq([97, 98])
      expect(buffer).to be_freed

      simulator.instance_variable_set(:@fn_runner_run, lambda do |*args|
        buffer = args.last
        0
      end)
      expect(simulator.runner_run_cycles(1)).to be_nil
      expect(buffer).to be_freed

      simulator.instance_variable_set(:@fn_sim_blob, lambda do |_ctx, _op, ptr, _len|
        next 2 unless ptr

        buffer = ptr
        raise 'trace read failed'
      end)
      expect { simulator.trace_to_vcd }.to raise_error('trace read failed')
      expect(buffer).to be_freed

      scratch = simulator.send(:scratch_ulong_ptr)
      expect(simulator.send(:scratch_ulong_ptr)).to equal(scratch)
      expect(scratch.free.to_i).to eq(Fiddle::RUBY_FREE)
    end
  end

  it 'loads the simulation library without publishing its ABI symbols globally' do
    simulator = described_class::Simulator.allocate
    expect(Fiddle::Handle).to receive(:new).with('runner.so', Fiddle::RTLD_LAZY)
    simulator.send(:dlopen_library, 'runner.so')
  end

  it 'keeps the signal opcodes aligned with the IR native ABI' do
    expect(described_class::SIM_SIGNAL_HAS).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_HAS)
    expect(described_class::SIM_SIGNAL_GET_INDEX).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_GET_INDEX)
    expect(described_class::SIM_SIGNAL_PEEK).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_PEEK)
    expect(described_class::SIM_SIGNAL_POKE).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_POKE)
    expect(described_class::SIM_SIGNAL_PEEK_INDEX).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_PEEK_INDEX)
    expect(described_class::SIM_SIGNAL_POKE_INDEX).to eq(RHDL::Sim::Native::IR::Simulator::SIM_SIGNAL_POKE_INDEX)
  end

  it 'keeps the exec opcodes aligned with the IR native ABI' do
    expect(described_class::SIM_EXEC_EVALUATE).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_EVALUATE)
    expect(described_class::SIM_EXEC_TICK).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_TICK)
    expect(described_class::SIM_EXEC_TICK_FORCED).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_TICK_FORCED)
    expect(described_class::SIM_EXEC_SET_PREV_CLOCK).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_SET_PREV_CLOCK)
    expect(described_class::SIM_EXEC_GET_CLOCK_LIST_IDX).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_GET_CLOCK_LIST_IDX)
    expect(described_class::SIM_EXEC_RESET).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_RESET)
    expect(described_class::SIM_EXEC_RUN_TICKS).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_RUN_TICKS)
    expect(described_class::SIM_EXEC_SIGNAL_COUNT).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_SIGNAL_COUNT)
    expect(described_class::SIM_EXEC_REG_COUNT).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_REG_COUNT)
    expect(described_class::SIM_EXEC_COMPILE).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_COMPILE)
    expect(described_class::SIM_EXEC_IS_COMPILED).to eq(RHDL::Sim::Native::IR::Simulator::SIM_EXEC_IS_COMPILED)
  end

  it 'keeps the trace and blob opcodes aligned with the IR native ABI' do
    expect(described_class::SIM_TRACE_START).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_START)
    expect(described_class::SIM_TRACE_START_STREAMING).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_START_STREAMING)
    expect(described_class::SIM_TRACE_STOP).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_STOP)
    expect(described_class::SIM_TRACE_ENABLED).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_ENABLED)
    expect(described_class::SIM_TRACE_CAPTURE).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_CAPTURE)
    expect(described_class::SIM_TRACE_ADD_SIGNAL).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_ADD_SIGNAL)
    expect(described_class::SIM_TRACE_ADD_SIGNALS_MATCHING).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_ADD_SIGNALS_MATCHING)
    expect(described_class::SIM_TRACE_ALL_SIGNALS).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_ALL_SIGNALS)
    expect(described_class::SIM_TRACE_CLEAR_SIGNALS).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_CLEAR_SIGNALS)
    expect(described_class::SIM_TRACE_CLEAR).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_CLEAR)
    expect(described_class::SIM_TRACE_CHANGE_COUNT).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_CHANGE_COUNT)
    expect(described_class::SIM_TRACE_SIGNAL_COUNT).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_SIGNAL_COUNT)
    expect(described_class::SIM_TRACE_SET_TIMESCALE).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_SET_TIMESCALE)
    expect(described_class::SIM_TRACE_SET_MODULE_NAME).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_SET_MODULE_NAME)
    expect(described_class::SIM_TRACE_SAVE_VCD).to eq(RHDL::Sim::Native::IR::Simulator::SIM_TRACE_SAVE_VCD)
    expect(described_class::SIM_BLOB_INPUT_NAMES).to eq(RHDL::Sim::Native::IR::Simulator::SIM_BLOB_INPUT_NAMES)
    expect(described_class::SIM_BLOB_OUTPUT_NAMES).to eq(RHDL::Sim::Native::IR::Simulator::SIM_BLOB_OUTPUT_NAMES)
    expect(described_class::SIM_BLOB_TRACE_TO_VCD).to eq(RHDL::Sim::Native::IR::Simulator::SIM_BLOB_TRACE_TO_VCD)
    expect(described_class::SIM_BLOB_TRACE_TAKE_LIVE_VCD).to eq(RHDL::Sim::Native::IR::Simulator::SIM_BLOB_TRACE_TAKE_LIVE_VCD)
  end
end
