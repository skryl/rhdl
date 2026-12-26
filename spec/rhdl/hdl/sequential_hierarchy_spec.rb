# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/codegen'

module RHDL::SpecFixtures
  class HistoryRegister < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Sequential

    input :clk
    input :reset
    input :din, width: 8
    output :q, width: 8

    sequential clock: :clk, reset: :reset, reset_values: { q: 0 } do
      q <= din
    end
  end

  class HistoryRAM < RHDL::HDL::Component
    include RHDL::DSL::Memory

    input :wclk
    input :rclk
    input :we
    input :addr
    input :din, width: 8
    output :current, width: 8
    output :stored, width: 8

    memory :bank, depth: 2, width: 8 do |m|
      m.write_port clock: :wclk, enable: :we, addr: :addr, data: :din
      m.sync_read_port clock: :rclk, addr: :addr, output: :stored
      m.async_read_port addr: :addr, output: :current
    end
  end

  # The same RAM ports live beside an independent register in this module,
  # and in a memory-only child. Both must observe the previous source byte.
  class HistoryStage < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Sequential
    include RHDL::DSL::Memory

    input :clk
    input :reset
    input :wclk
    input :rclk
    input :we
    input :addr
    input :din, width: 8
    output :first, width: 8
    output :second, width: 8
    output :current, width: 8
    output :stored, width: 8
    output :local_copy, width: 8

    instance :history, HistoryRegister
    port :clk => [:history, :clk]
    port :reset => [:history, :reset]
    port :first => [:history, :din]
    port [:history, :q] => :second

    instance :ram, HistoryRAM
    %i[wclk rclk we addr din].each { |pin| port pin => [:ram, pin] }
    port [:ram, :current] => :current
    port [:ram, :stored] => :stored

    memory :bank, depth: 2, width: 8 do |m|
      m.write_port clock: :wclk, enable: :we, addr: :addr, data: :din
      m.sync_read_port clock: :rclk, addr: :addr, output: :local_copy
    end

    sequential clock: :clk, reset: :reset, reset_values: { first: 0 } do
      first <= din
    end
  end

  class HistoryTop < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Sequential

    input :clk
    input :reset
    input :wclk
    input :rclk
    input :we
    input :addr
    input :din, width: 8
    output :source, width: 8
    output :first, width: 8
    output :second, width: 8
    output :captured, width: 8
    output :current, width: 8
    output :stored, width: 8
    output :local_copy, width: 8
    output :prior, width: 8

    instance :stage, HistoryStage
    %i[clk reset wclk rclk we addr].each { |pin| port pin => [:stage, pin] }
    port :source => [:stage, :din]
    %i[first second current stored local_copy].each { |pin| port [:stage, pin] => pin }

    sequential clock: :clk, reset: :reset, reset_values: { source: 0, captured: 0, prior: 0 } do
      source <= din
      captured <= first
      prior <= stored
    end
  end
end

RSpec.describe RHDL::SpecFixtures::HistoryTop do
  def waveform(sim)
    # Clock bits 0, 1, 2 select the register, memory write and memory read.
    [ [1, 0, 0, 0], [1, 1, 0, 0], [3, 2, 0, 1], [5, 3, 0, 0],
      [1, 4, 0, 0], [2, 0, 1, 1], [4, 0, 1, 0], [7, 5, 0, 0],
      [7, 6, 0, 1] ].map do |clocks, din, addr, we|
      values = { din: din, addr: addr, we: we, clk: 0, wclk: 0, rclk: 0 }
      edges = { clk: clocks[0], wclk: clocks[1], rclk: clocks[2] }
      pins = %i[source first second captured current stored local_copy prior]
      if sim.respond_to?(:poke)
        values.each { |pin, value| sim.poke(pin.to_s, value) }
        sim.evaluate
        edges.each { |pin, value| sim.poke(pin.to_s, value) }
        sim.tick
        pins.map { |pin| sim.peek(pin.to_s) }
      else
        values.each { |pin, value| sim.set_input(pin, value) }
        sim.propagate
        edges.each { |pin, value| sim.set_input(pin, value) }
        sim.propagate
        pins.map { |pin| sim.get_output(pin) }
      end
    end
  end

  let(:expected) do
    # source, first, second, captured, current, stored, local_copy, prior
    [[0, 0, 0, 0, 0, 0, 0, 0],
     [1, 0, 0, 0, 0, 0, 0, 0],
     [2, 1, 0, 0, 1, 0, 0, 0],
     [3, 2, 1, 1, 1, 1, 1, 0],
     [4, 3, 2, 2, 1, 1, 1, 1],
     [4, 3, 2, 2, 4, 1, 1, 1],
     [4, 3, 2, 2, 4, 4, 4, 1],
     [5, 4, 3, 3, 1, 1, 1, 4],
     [6, 5, 4, 4, 5, 1, 1, 1]]
  end

  it 'samples nested registers, registered RAM and the parent from one edge in Ruby' do
    expect(waveform(described_class.new)).to eq(expected)
  end

  it 'settles cached expressions on all levels and propagates asynchronous reset with the clocks low' do
    sim = described_class.new.cache_combinational_behavior!(static_expressions: true)
    expect(waveform(sim)).to eq(expected)
    %i[clk wclk rclk].each { |pin| sim.set_input(pin, 0) }
    sim.set_input(:reset, 1)
    sim.propagate
    expect(%i[source first second captured prior].map { |pin| sim.get_output(pin) }).to eq([0] * 5)
    expect(sim.get_output(:stored)).to eq(1)
  end

  %i[interpreter compiler].each do |backend|
    it "reproduces the waveform from freshly generated MLIR with the #{backend}", timeout: 90 do
      sim = RHDL::Sim::Native::IR::Simulator.new(described_class.to_mlir_hierarchy(fresh: true), backend: backend)
      expect(waveform(sim)).to eq(expected)
    ensure
      sim&.close
    end
  end
end

RSpec.describe 'A standalone RAM with a decoded write enable' do
  [false, true].each do |registered|
    it "settles the enable before sampling the memory port (registered output: #{registered})" do
      ram = Class.new(RHDL::HDL::SequentialComponent) do
        include RHDL::DSL::Behavior
        include RHDL::DSL::Memory
        include RHDL::DSL::Sequential if registered

        input :clk
        input :write
        input :addr
        input :data, width: 8
        wire :we
        output :q, width: 8
        memory :bank, depth: 2, width: 8 do |m|
          m.write_port clock: :clk, enable: :we, addr: :addr, data: :data
          m.async_read_port addr: :addr, output: :q
        end
        behavior { we <= write & addr }

        if registered
          output :prior, width: 8
          sequential(clock: :clk, reset_values: { prior: 0 }) { prior <= q }
        end
      end

      model = ram.new('decoded')
      model.set_input(:addr, 1)
      model.propagate
      # Change enable and data together with the clock, then repeat with
      # writes disabled. Sampling last cycle's enable swaps the results.
      [[1, 42], [0, 99]].each_with_index do |(write, data), i|
        model.set_input(:write, write)
        model.set_input(:data, data)
        model.set_input(:clk, 1)
        model.propagate
        expect(model.get_output(:q)).to eq(42)
        expect(model.get_output(:prior)).to eq(i.zero? ? 0 : 42) if registered
        model.set_input(:clk, 0)
        model.propagate
      end
    end
  end
end
