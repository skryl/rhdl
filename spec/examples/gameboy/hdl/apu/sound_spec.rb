# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/gameboy/hdl/apu/sound'

# Game Boy APU (Audio Processing Unit) Tests
# Tests the main Sound component that combines all 4 channels
#
# Features tested:
# - Component structure and ports
# - Register addressing
# - Audio output generation
# - CPU interface

RSpec.describe 'RHDL::Examples::GameBoy::Sound' do
  # Helper to create a clock cycle
  def clock_cycle(component, ce: 1)
    component.set_input(:ce, ce)
    component.set_input(:clk, 0)
    component.propagate
    component.set_input(:clk, 1)
    component.propagate
  end

  # Helper to run multiple clock cycles
  def run_cycles(component, n, ce: 1)
    n.times { clock_cycle(component, ce: ce) }
  end

  describe 'Sound (APU)' do
    let(:apu) { RHDL::Examples::GameBoy::Sound.new('apu') }

    before do
      # Initialize default inputs
      apu.set_input(:ce, 1)
      apu.set_input(:reset, 0)
      apu.set_input(:is_gbc, 0)
      apu.set_input(:remove_pops, 0)
      apu.set_input(:s1_read, 0)
      apu.set_input(:s1_write, 0)
      apu.set_input(:s1_addr, 0)
      apu.set_input(:s1_writedata, 0)
      apu.propagate
    end

    describe 'component structure' do
      it 'is a SequentialComponent' do
        expect(apu).to be_a(RHDL::HDL::SequentialComponent)
      end

      it 'has required input ports' do
        expect { apu.set_input(:clk, 0) }.not_to raise_error
        expect { apu.set_input(:ce, 0) }.not_to raise_error
        expect { apu.set_input(:reset, 0) }.not_to raise_error
        expect { apu.set_input(:is_gbc, 0) }.not_to raise_error
        expect { apu.set_input(:remove_pops, 0) }.not_to raise_error
        expect { apu.set_input(:s1_read, 0) }.not_to raise_error
        expect { apu.set_input(:s1_write, 0) }.not_to raise_error
        expect { apu.set_input(:s1_addr, 0) }.not_to raise_error
        expect { apu.set_input(:s1_writedata, 0) }.not_to raise_error
      end

      it 'has required output ports' do
        expect { apu.get_output(:s1_readdata) }.not_to raise_error
        expect { apu.get_output(:snd_left) }.not_to raise_error
        expect { apu.get_output(:snd_right) }.not_to raise_error
      end
    end

    describe 'initialization' do
      it 'has audio outputs after reset' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        # Audio outputs should exist and be integers
        expect(apu.get_output(:snd_left)).to be_a(Integer)
        expect(apu.get_output(:snd_right)).to be_a(Integer)
      end

      it 's1_readdata is an integer' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        expect(apu.get_output(:s1_readdata)).to be_a(Integer)
      end
    end

    describe 'CPU interface addressing' do
      # Audio registers map: address offset from FF10
      # 0x00: NR10 (Channel 1 Sweep)
      # 0x01: NR11 (Channel 1 Length/Duty)
      # 0x02: NR12 (Channel 1 Envelope)
      # 0x03: NR13 (Channel 1 Frequency Low) - Write only
      # 0x04: NR14 (Channel 1 Frequency High/Control)
      # 0x06: NR21 (Channel 2 Length/Duty)
      # 0x07: NR22 (Channel 2 Envelope)
      # 0x08: NR23 (Channel 2 Frequency Low) - Write only
      # 0x09: NR24 (Channel 2 Frequency High/Control)
      # 0x0A: NR30 (Channel 3 DAC Enable)
      # 0x0B: NR31 (Channel 3 Length) - Write only
      # 0x0C: NR32 (Channel 3 Volume)
      # 0x0D: NR33 (Channel 3 Frequency Low) - Write only
      # 0x0E: NR34 (Channel 3 Frequency High/Control)
      # 0x10: NR41 (Channel 4 Length) - Write only
      # 0x11: NR42 (Channel 4 Envelope)
      # 0x12: NR43 (Channel 4 Polynomial)
      # 0x13: NR44 (Channel 4 Control)
      # 0x14: NR50 (Master Volume)
      # 0x15: NR51 (Channel Panning)
      # 0x16: NR52 (Sound On/Off)

      it 'accepts address input for all register addresses' do
        # Test all valid register addresses (0x00-0x16)
        (0x00..0x16).each do |addr|
          expect { apu.set_input(:s1_addr, addr) }.not_to raise_error
          apu.propagate
        end
      end

      it 'accepts write data input' do
        (0..255).step(0x55) do |value|
          expect { apu.set_input(:s1_writedata, value) }.not_to raise_error
          apu.propagate
        end
      end

      it 'accepts read control input' do
        expect { apu.set_input(:s1_read, 0) }.not_to raise_error
        expect { apu.set_input(:s1_read, 1) }.not_to raise_error
        apu.propagate
      end

      it 'accepts write control input' do
        expect { apu.set_input(:s1_write, 0) }.not_to raise_error
        expect { apu.set_input(:s1_write, 1) }.not_to raise_error
        apu.propagate
      end
    end

    describe 'audio output' do
      it 'outputs 16-bit stereo audio' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        left = apu.get_output(:snd_left)
        right = apu.get_output(:snd_right)

        # Outputs should be 16-bit values
        expect(left).to be >= 0
        expect(left).to be < 65536

        expect(right).to be >= 0
        expect(right).to be < 65536
      end

      it 'audio outputs are integers' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        run_cycles(apu, 10)

        expect(apu.get_output(:snd_left)).to be_a(Integer)
        expect(apu.get_output(:snd_right)).to be_a(Integer)
      end
    end

    describe 'configuration inputs' do
      it 'accepts is_gbc input (Game Boy Color mode)' do
        expect { apu.set_input(:is_gbc, 0) }.not_to raise_error
        expect { apu.set_input(:is_gbc, 1) }.not_to raise_error
        apu.propagate
      end

      it 'accepts remove_pops input (anti-pop filter)' do
        expect { apu.set_input(:remove_pops, 0) }.not_to raise_error
        expect { apu.set_input(:remove_pops, 1) }.not_to raise_error
        apu.propagate
      end
    end

    describe 'clock and reset' do
      it 'accepts clock input' do
        expect { apu.set_input(:clk, 0) }.not_to raise_error
        expect { apu.set_input(:clk, 1) }.not_to raise_error
        apu.propagate
      end

      it 'accepts clock enable input' do
        expect { apu.set_input(:ce, 0) }.not_to raise_error
        expect { apu.set_input(:ce, 1) }.not_to raise_error
        apu.propagate
      end

      it 'accepts reset input' do
        expect { apu.set_input(:reset, 0) }.not_to raise_error
        expect { apu.set_input(:reset, 1) }.not_to raise_error
        apu.propagate
      end
    end

    describe 's1_readdata output' do
      it 'returns integer value' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        apu.set_input(:s1_addr, 0x16)  # NR52
        apu.set_input(:s1_read, 1)
        apu.propagate

        expect(apu.get_output(:s1_readdata)).to be_a(Integer)
      end

      it 'readdata is bounded to 8 bits (0-255)' do
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
        clock_cycle(apu)

        apu.set_input(:s1_read, 1)
        apu.propagate

        readdata = apu.get_output(:s1_readdata)
        expect(readdata).to be >= 0
        expect(readdata).to be <= 255
      end
    end

    # Clock counts and port values were checked against gbc_snd.vhd with
    # one idle CE between writes. Tests drive the exposed CPU bus, including
    # the real 16,384-enable frame divider, without forcing internal state.
    describe 'CPU-visible sound behavior', timeout: 90 do
      before(:context) do
        design = RHDL::Examples::GameBoy::Sound.to_circt_design(fresh: true)
        @sound = RHDL::Sim::Native::IR::Simulator.new(design.runtime_json, backend: :compile)
      end

      after(:context) { @sound&.close }

      def advance(count = 1)
        raise 'non-monotonic clock' if count.negative?

        count.times do
          @sound.poke('clk', 0)
          @sound.tick
          @sound.poke('clk', 1)
          @sound.tick
        end
        @clock += count
      end

      def write(offset, data)
        @sound.poke('s1_addr', offset)
        @sound.poke('s1_writedata', data)
        @sound.poke('s1_write', 1)
        advance
        @sound.poke('s1_write', 0)
        yield if block_given?
        advance
      end

      def read(offset = 0x16, at: @clock)
        advance(at - @clock)
        @sound.poke('s1_addr', offset)
        @sound.poke('s1_read', 1)
        @sound.evaluate
        @sound.peek('s1_readdata')
      end

      def stereo
        @sound.evaluate
        %w[snd_left snd_right].map { |port| (@sound.peek(port) ^ 0x8000) - 0x8000 }
      end

      def square(channel = 1, envelope: 0xf0, duty: 0xc0, frequency: 0x7ff, control: 0x80)
        offset = channel == 1 ? 1 : 6
        write(offset, duty)
        write(offset + 1, envelope)
        write(offset + 2, frequency & 0xff)
        write(offset + 3, control | (frequency >> 8))
      end

      def wave
        write(0x20, 0xab)
        write(0x21, 0xcd)
        [0x80, 0, 0x20, 0xff, 0x87].each_with_index { |value, i| write(10 + i, value) }
      end

      def noise
        [0, 0xb0, 8, 0x80].each_with_index { |value, i| write(0x10 + i, value) }
      end

      before do
        @clock = 0
        @sound.reset
        { ce: 1, reset: 1, is_gbc: 1, remove_pops: 0, s1_write: 0, s1_read: 0 }.each do |port, value|
          @sound.poke(port.to_s, value)
        end
        advance(4)
        @clock = 0
        @sound.poke('reset', 0)
        write(0x16, 0x80)
      end

      it 'clocks length at steps 0, 2, 4 and 6 of the 512 Hz sequencer' do
        # A length of four must last through steps 0, 2 and 4.
        square(duty: 0xfc, control: 0xc0)
        expect(read(at: 7 * 16_384 + 1)).to eq(0xf1)
        expect(read(at: 7 * 16_384 + 2)).to eq(0xf0)
      end

      it 'runs the 128 Hz channel 1 sweep and stops on the second overflow calculation' do
        write(0, 0x11)
        square(frequency: 1024)
        # 1024 + 512 fits. The next candidate, 1536 + 768, does not.
        expect(read(at: 49_154)).to eq(0xf1)
        expect(read(at: 49_155)).to eq(0xf0)
      end

      it 'clocks the envelope only at step 7 (64 Hz)' do
        square(envelope: 0x29)
        expect(read(0x66, at: 131_073)).to eq(2)
        expect(read(0x66, at: 131_074)).to eq(3)
      end

      it 'uses four 2 MHz delay ticks for a cold square trigger and two on retrigger' do
        square(envelope: 0x20)
        expect(read(at: 28)).to eq(0xf0)
        expect(read(at: 29)).to eq(0xf1)
        expect(read(0x66, at: 32)).to eq(2)
        write(2, 0x50)
        write(4, 0x87)
        expect(read(0x66, at: 44)).to eq(2)
        expect(read(0x66, at: 45)).to eq(5)
      end

      it 'delays the wave trigger by two ticks and advances through alternating nibbles' do
        wave
        expect(read(at: 24)).to eq(0xf0)
        expect(read(at: 25)).to eq(0xf4)
        expect([28, 32, 36].map { |tick| read(0x67, at: tick) }).to eq([0xb, 0xc, 0xd])
      end

      it 'delays a noise trigger by two ticks and a retrigger by four' do
        noise
        expect(read(at: 20)).to eq(0xf0)
        expect(read(at: 21)).to eq(0xf8)
        expect(read(0x67, at: 132)).to eq(0xb0)
        write(0x11, 0x90)
        write(0x13, 0x80)
        expect(read(0x67, at: 152)).to eq(0xb0)
        expect(read(0x67, at: 153)).to eq(0x90)
      end

      it 'updates live volume on zero-period writes and changes of envelope direction' do
        square(envelope: 0x28)
        expect(read(0x66, at: 32)).to eq(2)
        write(2, 0x28) { expect(read(0x66)).to eq(2) }
        expect(read(0x66)).to eq(3)
        write(2, 0x20) { expect(read(0x66)).to eq(3) }
        expect(read(0x66)).to eq(13)
      end

      it 'applies the extra length decrement only when enabling length in the non-length phase' do
        square(duty: 0xff)
        expect(read(at: 16_387)).to eq(0xf1)
        write(4, 0x47)
        expect(read).to eq(0xf0)
      end

      it 'suppresses the first square sample until the oscillator advances and honors CE stalls' do
        square
        expect(read(at: 31)).to eq(0xf1)
        expect(read(0x66)).to eq(0)
        @sound.poke('ce', 0)
        advance(10)
        expect(read(0x66)).to eq(0)
        @sound.poke('ce', 1)
        advance
        expect(read(0x66)).to eq(15)
      end

      it 'decays the disabled DAC by one signed step every 101 enabled clocks and stops at zero' do
        write(0x15, 0x10)
        write(0x14, 0)
        write(2, 0xf0)
        advance
        write(2, 0)
        expect(stereo).to eq([224, 0])
        advance(99)
        expect(stereo).to eq([224, 0])
        advance
        expect(stereo).to eq([223, 0])
        advance(101 * 224)
        expect(stereo).to eq([0, 0])
      end

      it 'removes the silent DC level with pop removal and scales each stereo output separately' do
        write(0x14, 0x21)
        write(0x15, 0x11)
        square
        expect(stereo).to eq([672, 448])
        @sound.poke('remove_pops', 1)
        advance
        expect(stereo).to eq([0, 0])
        advance(26)
        expect(stereo).to eq([1440, 960])
        @sound.poke('remove_pops', 0)
        advance
        expect(stereo).to eq([-768, -512])
        write(2, 0)
        advance(100)
        expect(stereo).to eq([-765, -510])
      end

      it 'reports NR52 playing bits and CGB PCM12 nibbles independently of panning' do
        square
        square(2, envelope: 0x90)
        expect(read(0x66, at: 40)).to eq(0x9f)
        expect(read).to eq(0xf3)
        write(2, 0)
        expect(read(0x66)).to eq(0x90)
        expect(read).to eq(0xf2)
        @sound.poke('is_gbc', 0)
        expect(read(0x66)).to eq(0xff)
      end

      it 'reports wave and noise in CGB PCM34 and disables both at power off' do
        16.times { |index| write(0x20 + index, 0xbb) }
        wave
        noise
        expect(read(0x67, at: 176)).to eq(0xbb)
        expect(read).to eq(0xfc)
        write(0x16, 0)
        expect(read).to eq(0x70)
        expect(read(0x67)).to eq(0)
        @sound.poke('is_gbc', 0)
        expect(read(0x67)).to eq(0xff)
      end
    end

    describe 'Ruby register interface' do
      before do
        apu.cache_combinational_behavior!(static_expressions: true)
        apu.set_input(:reset, 1)
        clock_cycle(apu)
        apu.set_input(:reset, 0)
      end

      def put_register(offset, data)
        apu.set_input(:s1_addr, offset)
        apu.set_input(:s1_write, 1)
        apu.set_input(:s1_writedata, data)
        clock_cycle(apu)
        apu.set_input(:s1_write, 0)
        clock_cycle(apu)
      end

      def read_register(offset)
        apu.set_input(:s1_read, 1)
        apu.set_input(:s1_addr, offset)
        apu.propagate
        apu.get_output(:s1_readdata)
      end

      it 'blocks NR10 when powered down but allows wave RAM reads and writes' do
        expect(read_register(0x16)).to eq(0x70)
        put_register(0, 0x77)
        expect(read_register(0)).to eq(0x80)
        expect(read_register(0x22)).to eq(0x43)
        put_register(0x22, 0x59)
        put_register(0x16, 0x80)
        expect(read_register(0x22)).to eq(0x59)
        put_register(0, 0x77)
        expect(read_register(0)).to eq(0xf7)
        put_register(0x16, 0)
        expect(read_register(0)).to eq(0x80)
      end

      it 'reports NR52 status and PCM at the same enabled clocks in the Ruby simulator', timeout: 60 do
        apu.set_input(:is_gbc, 1)
        put_register(0x16, 0x80)
        put_register(1, 0xc0)
        put_register(2, 0xf0)
        put_register(3, 0xff)
        put_register(4, 0x87)
        run_cycles(apu, 18)
        expect(read_register(0x16)).to eq(0xf0)
        clock_cycle(apu)
        expect(read_register(0x16)).to eq(0xf1)
        expect(read_register(0x66)).to eq(0)
        run_cycles(apu, 3)
        expect(read_register(0x66)).to eq(0xf)
      end
    end
  end
end
