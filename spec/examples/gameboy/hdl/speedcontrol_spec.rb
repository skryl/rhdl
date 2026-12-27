# frozen_string_literal: true

require 'spec_helper'
require_relative 'component_clock'
require_relative '../../../../examples/gameboy/hdl/gameboy'
require_relative '../../../../examples/gameboy/utilities/clock_enable_waveform'

# Game Boy Speed Control Unit Tests
# Tests the SpeedControl component for clock enable generation
#
# The SpeedControl uses the SequentialComponent DSL for IR compilation.
# Tests verify the component structure via IR.
#
# The SpeedControl component generates clock enable signals from clk_sys:
# - ce:    4MHz clock enable
# - ce_n:  4MHz inverted clock enable (180 degrees out of phase)
# - ce_2x: 8MHz clock enable for GBC double speed mode

RSpec.describe 'GameBoy SpeedControl' do
  def clock_cycle(component)
    component.set_input(:clk_sys, 0)
    component.propagate
    component.set_input(:clk_sys, 1)
    component.propagate
  end

  describe 'Module Loading' do
    it 'defines the SpeedControl class' do
      expect(defined?(RHDL::Examples::GameBoy::SpeedControl)).to eq('constant')
    end

    it 'inherits from SequentialComponent' do
      expect(RHDL::Examples::GameBoy::SpeedControl.superclass).to eq(RHDL::HDL::SequentialComponent)
    end
  end

  describe 'SpeedControl Component Structure' do
    let(:speed_ctrl) { RHDL::Examples::GameBoy::SpeedControl.new('speedcontrol') }
    let(:ir) { speed_ctrl.class.to_flat_circt_nodes }
    let(:port_names) { ir.ports.map { |p| p.name.to_sym } }

    describe 'Input Ports (via IR)' do
      it 'has clk_sys input' do
        expect(port_names).to include(:clk_sys)
      end

      it 'has reset input' do
        expect(port_names).to include(:reset)
      end

      it 'has pause input' do
        expect(port_names).to include(:pause)
      end

      it 'has speedup input' do
        expect(port_names).to include(:speedup)
      end

      it 'has cart_act input (cartridge activity)' do
        expect(port_names).to include(:cart_act)
      end

      it 'has dma_on input' do
        expect(port_names).to include(:dma_on)
      end
    end

    describe 'Output Ports (via IR)' do
      it 'has ce output (4MHz clock enable)' do
        expect(port_names).to include(:ce)
      end

      it 'has ce_n output (inverted clock enable)' do
        expect(port_names).to include(:ce_n)
      end

      it 'has ce_2x output (8MHz for GBC double speed)' do
        expect(port_names).to include(:ce_2x)
      end
    end

    describe 'IR Generation' do
      it 'can generate IR representation' do
        expect(ir).not_to be_nil
        expect(ir.ports.length).to be > 0
      end

      it 'can generate flattened IR' do
        flat_ir = speed_ctrl.class.to_flat_circt_nodes
        expect(flat_ir).not_to be_nil
      end

      it 'has the correct number of ports' do
        # 6 inputs + 3 outputs = 9 ports
        expect(ir.ports.length).to be >= 9
      end
    end
  end

  describe 'SpeedControl Behavior' do
    let(:speed_ctrl) { RHDL::Examples::GameBoy::SpeedControl.new }

    before do
      speed_ctrl.set_input(:reset, 0)
      speed_ctrl.set_input(:clk_sys, 0)
      speed_ctrl.set_input(:pause, 0)
      speed_ctrl.set_input(:speedup, 0)
      speed_ctrl.set_input(:cart_act, 0)
      speed_ctrl.set_input(:dma_on, 0)
      speed_ctrl.propagate
    end

    describe 'Clock Enable Logic' do
      it 'starts on the reference phase-0 waveform after reset' do
        speed_ctrl.set_input(:reset, 1)
        clock_cycle(speed_ctrl)
        speed_ctrl.set_input(:reset, 0)
        speed_ctrl.propagate

        expect(speed_ctrl.get_output(:ce)).to eq(1)
        expect(speed_ctrl.get_output(:ce_n)).to eq(0)
        expect(speed_ctrl.get_output(:ce_2x)).to eq(1)
      end

      it 'matches the shared 8-phase clock-enable waveform' do
        speed_ctrl.set_input(:reset, 1)
        clock_cycle(speed_ctrl)
        speed_ctrl.set_input(:reset, 0)
        speed_ctrl.propagate

        sequence = []
        8.times do
          sequence << {
            ce: speed_ctrl.get_output(:ce),
            ce_n: speed_ctrl.get_output(:ce_n),
            ce_2x: speed_ctrl.get_output(:ce_2x)
          }
          clock_cycle(speed_ctrl)
        end

        expect(sequence).to eq(
          8.times.map { |phase| RHDL::Examples::GameBoy::ClockEnableWaveform.values_for_phase(phase) }
        )
      end

      it 'runs one DMG clock per step in speedup mode and still respects pause' do
        4.times { clock_cycle(speed_ctrl) }
        speed_ctrl.set_input(:speedup, 1)
        speed_ctrl.propagate
        enables = -> { %i[ce ce_n ce_2x].map { |pin| speed_ctrl.get_output(pin) } }

        9.times do
          expect(enables.call).to eq([1, 0, 1])
          clock_cycle(speed_ctrl)
        end

        speed_ctrl.set_input(:pause, 1)
        speed_ctrl.propagate
        expect(enables.call).to eq([0, 0, 0])
        speed_ctrl.set_input(:speedup, 0)
        speed_ctrl.set_input(:pause, 0)
        speed_ctrl.propagate
        expect(enables.call).to eq([1, 0, 1])
        clock_cycle(speed_ctrl)
        expect(enables.call).to eq([0, 0, 0])
      end

      it 'suppresses all clock enables while paused' do
        speed_ctrl.set_input(:pause, 1)
        speed_ctrl.propagate

        expect(speed_ctrl.get_output(:ce)).to eq(0)
        expect(speed_ctrl.get_output(:ce_n)).to eq(0)
        expect(speed_ctrl.get_output(:ce_2x)).to eq(0)
      end
    end
  end

  describe 'SpeedControl Integration' do
    # SpeedControl is instantiated inside the Gameboy component
    # and its outputs drive all other components' clock enables

    it 'is part of the full Gameboy system' do
      # The Gameboy component uses SpeedControl to generate clock enables
      expect(defined?(RHDL::Examples::GameBoy::Gameboy)).to eq('constant')
    end
  end

  # The handwritten board uses the host step signal. The six-state
  # SDRAM controller is tested in import/unit/speedcontrol_spec.rb.
  describe 'Host step and divider boundaries' do
    def with_controller(&block)
      GameboyComponentClock.run(RHDL::Examples::GameBoy::SpeedControl, &block)
    end

    def enables(driver)
      %i[ce ce_n ce_2x].map { |pin| driver[pin] }
    end

    def normal(phase)
      case phase % 8
      when 0 then [1, 0, 1]
      when 4 then [0, 1, 1]
      else [0, 0, 0]
      end
    end

    it 'wraps after eight clocks through cartridge and DMA activity' do
      with_controller do |driver|
        32.times do |phase|
          driver.drive(cart_act: phase[1], dma_on: phase[3])
          expect(enables(driver)).to eq(normal(phase))
          driver.tick
        end
      end
    end

    it 'freezes each of the eight phases during pause and resumes without losing a pulse' do
      with_controller do |driver|
        16.times do |phase|
          driver.drive(pause: 1)
          3.times do
            expect(enables(driver)).to eq([0, 0, 0])
            driver.tick
          end
          driver.drive(pause: 0)
          expect(enables(driver)).to eq(normal(phase))
          driver.tick
        end
      end
    end

    it 'starts and releases host stepping immediately from every phase' do
      with_controller do |driver|
        8.times do |phase|
          driver.tick(phase)
          expect(enables(driver)).to eq(normal(phase))
          driver.drive(speedup: 1)
          4.times do
            expect(enables(driver)).to eq([1, 0, 1])
            driver.tick
          end
          driver.drive(speedup: 0)
          expect(enables(driver)).to eq(normal(0))
        end
      end
    end

    it 'gives pause precedence over host stepping and resets the divider even when paused' do
      with_controller do |driver|
        driver.tick(4)
        driver.tick(6, pause: 1, speedup: 1)
        expect(enables(driver)).to eq([0, 0, 0])
        driver.drive(pause: 0, speedup: 0)
        expect(enables(driver)).to eq(normal(4))
        driver.tick(reset: 1, pause: 1)
        driver.drive(reset: 0, pause: 0)
        expect(enables(driver)).to eq(normal(0))
      end
    end
  end

  describe 'Clock Divider' do
    it 'generates ce at clkdiv=0' do
      speed_ctrl = RHDL::Examples::GameBoy::SpeedControl.new
      speed_ctrl.set_input(:reset, 1)
      clock_cycle(speed_ctrl)
      speed_ctrl.set_input(:reset, 0)
      speed_ctrl.set_input(:pause, 0)
      speed_ctrl.set_input(:speedup, 0)
      speed_ctrl.set_input(:cart_act, 0)
      speed_ctrl.set_input(:dma_on, 0)
      speed_ctrl.propagate

      expect(speed_ctrl.get_output(:ce)).to eq(1)
    end

    it 'generates ce_n at clkdiv=4 (180 degrees out of phase)' do
      speed_ctrl = RHDL::Examples::GameBoy::SpeedControl.new
      speed_ctrl.set_input(:reset, 1)
      clock_cycle(speed_ctrl)
      speed_ctrl.set_input(:reset, 0)
      speed_ctrl.set_input(:pause, 0)
      speed_ctrl.set_input(:speedup, 0)
      speed_ctrl.set_input(:cart_act, 0)
      speed_ctrl.set_input(:dma_on, 0)
      speed_ctrl.propagate

      4.times { clock_cycle(speed_ctrl) }

      expect(speed_ctrl.get_output(:ce)).to eq(0)
      expect(speed_ctrl.get_output(:ce_n)).to eq(1)
    end
  end

  describe 'ce_2x Behavior' do
    it 'generates ce_2x at specific clkdiv phases for double-speed' do
      speed_ctrl = RHDL::Examples::GameBoy::SpeedControl.new
      speed_ctrl.set_input(:reset, 1)
      clock_cycle(speed_ctrl)
      speed_ctrl.set_input(:reset, 0)
      speed_ctrl.set_input(:pause, 0)
      speed_ctrl.set_input(:speedup, 0)
      speed_ctrl.set_input(:cart_act, 0)
      speed_ctrl.set_input(:dma_on, 0)
      speed_ctrl.propagate

      phases = []
      8.times do
        phases << speed_ctrl.get_output(:ce_2x)
        clock_cycle(speed_ctrl)
      end

      expect(phases).to eq([1, 0, 0, 0, 1, 0, 0, 0])
    end

    it 'ce_2x has different timing than ce' do
      speed_ctrl = RHDL::Examples::GameBoy::SpeedControl.new
      speed_ctrl.set_input(:reset, 1)
      clock_cycle(speed_ctrl)
      speed_ctrl.set_input(:reset, 0)
      speed_ctrl.set_input(:pause, 0)
      speed_ctrl.set_input(:speedup, 0)
      speed_ctrl.set_input(:cart_act, 0)
      speed_ctrl.set_input(:dma_on, 0)
      speed_ctrl.propagate

      values = []
      8.times do
        values << [speed_ctrl.get_output(:ce), speed_ctrl.get_output(:ce_n), speed_ctrl.get_output(:ce_2x)]
        clock_cycle(speed_ctrl)
      end

      expect(values.uniq).to include([0, 1, 1])
    end
  end
end
