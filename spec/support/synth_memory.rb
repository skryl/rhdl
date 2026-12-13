# frozen_string_literal: true

require 'rhdl'

module RHDL::SpecFixtures
  class SynthMemory < RHDL::Sim::Component
    include RHDL::DSL::Memory

    input :clk
    input :we
    input :addr, width: 2
    input :d, width: 8
    output :q, width: 8
    output :sample, width: 8
    memory :mem, depth: 4, width: 8
    sync_write :mem, clock: :clk, enable: :we, addr: :addr, data: :d
    async_read :q, from: :mem, addr: :addr
    sync_read :sample, from: :mem, addr: :addr, clock: :clk
  end

  class SynthRom < RHDL::Sim::Component
    include RHDL::DSL::Memory

    input :addr, width: 2
    output :q, width: 8
    memory :words, depth: 4, width: 8, initial: [1, 2, 0xfe, 4], readonly: true
    async_read :q, from: :words, addr: :addr
  end

  class EmptyRom < RHDL::Sim::Component
    include RHDL::DSL::Memory

    input :addr, width: 2
    output :q, width: 8
    memory :words, depth: 4, width: 8, readonly: true
    async_read :q, from: :words, addr: :addr
  end

  class InitializedRam < RHDL::Sim::Component
    include RHDL::DSL::Memory

    input :clk
    input :we
    input :addr, width: 4
    input :d, width: 11
    output :q, width: 11
    memory :mem, depth: 16, width: 11, initial: Array.new(16) { |i| 0x7ff - i }
    sync_write :mem, clock: :clk, enable: :we, addr: :addr, data: :d
    async_read :q, from: :mem, addr: :addr
  end

  class DerivedMemory < RHDL::Sim::Component
    include RHDL::DSL::Memory
    include RHDL::DSL::Sequential

    input :clk
    input :we
    input :addr, width: 2
    input :d, width: 8
    output :q, width: 8
    output :gate
    output :data_q, width: 8

    sequential clock: :clk do
      gate <= we
      data_q <= d
    end

    memory :mem, depth: 4, width: 8
    sync_write :mem, clock: :gate, enable: :we, addr: :addr, data: :data_q
    async_read :q, from: :mem, addr: :addr
  end
end
