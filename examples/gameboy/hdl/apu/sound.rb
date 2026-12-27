# frozen_string_literal: true

require_relative '../../../../lib/rhdl'
require_relative '../../../../lib/rhdl/dsl/memory'
require_relative 'channel_square'
require_relative 'channel_wave'
require_relative 'channel_noise'
require_relative 'dac'

module RHDL
  module Examples
    module GameBoy
      # The CPU addresses bytes. Channel 3 reads the upper nibble first.
      class WaveRam < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Memory

        input :clk
        input :write
        input :address, width: 4
        input :data, width: 8
        input :playback_address, width: 4
        output :read_data, width: 8
        output :playback_data, width: 8

        # Boot contents as read through FF30..FF3F on the reference board.
        POWER_ON = [
          0x84, 0x40, 0x43, 0xaa, 0x2d, 0x78, 0x92, 0x3c,
          0x60, 0x59, 0x59, 0xb0, 0x34, 0xb8, 0x2e, 0xda
        ].freeze

        memory :samples, depth: 16, width: 8, initial: POWER_ON do |m|
          m.write_port clock: :clk, enable: :write, addr: :address, data: :data
          m.async_read_port addr: :address, output: :read_data
          m.async_read_port addr: :playback_address, output: :playback_data
        end
      end

      # Sound uses offsets from FF10. CE is 8,388,608 Hz in both CPU modes.
      class Sound < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Behavior
        include RHDL::DSL::Sequential

        input :clk
        input :ce
        input :reset
        input :is_gbc
        input :remove_pops
        input :s1_read
        input :s1_write
        input :s1_addr, width: 7
        input :s1_writedata, width: 8
        output :s1_readdata, width: 8
        output :snd_left, width: 16
        output :snd_right, width: 16

        # Register offset and bits that always read high.
        REGISTERS = {
          nr10: [0x00, 0x80], nr11: [0x01, 0x3f], nr12: [0x02, 0x00],
          nr13: [0x03, 0xff], nr14: [0x04, 0xbf],
          nr21: [0x06, 0x3f], nr22: [0x07, 0x00], nr23: [0x08, 0xff], nr24: [0x09, 0xbf],
          nr30: [0x0a, 0x7f], nr31: [0x0b, 0xff], nr32: [0x0c, 0x9f],
          nr33: [0x0d, 0xff], nr34: [0x0e, 0xbf],
          nr41: [0x10, 0xff], nr42: [0x11, 0x00], nr43: [0x12, 0x00], nr44: [0x13, 0xbf],
          nr50: [0x14, 0x00], nr51: [0x15, 0x00]
        }.freeze
        CHANNELS = { 1 => :channel1, 2 => :channel2, 3 => :channel3, 4 => :channel4 }.freeze

        REGISTERS.each_key { |name| wire name, width: 8 }
        wire :powered
        wire :write_held
        wire :write_pulse
        wire :channel_reset
        wire :phase
        wire :divider, width: 13
        wire :tick_2mhz
        wire :tick_1mhz
        wire :frame_pending
        wire :frame_tick
        wire :frame_seq, width: 3
        wire :wave_write
        wire :wave_address, width: 4
        wire :wave_position, width: 5
        wire :playback_address, width: 4
        wire :wave_byte, width: 8
        wire :wave_read, width: 8
        wire :wave_sample, width: 4
        wire :no_sweep, width: 8

        instance :channel1, ChannelSquare, has_sweep: true
        instance :channel2, ChannelSquare, has_sweep: false
        instance :channel3, ChannelWave
        instance :channel4, ChannelNoise
        instance :wave_ram, WaveRam

        CHANNELS.each do |i, unit|
          dac = :"dac#{i}"
          instance dac, AudioDac
          wire :"dac_on#{i}"
          wire :"analog#{i}", width: 9
          wire :"ch#{i}_out", width: 4
          wire :"ch#{i}_on"
          wire :"delay#{i}", width: 3
          wire :"start#{i}"
          wire :"length_load#{i}"
          wire :"extra#{i}"

          port :clk => [[unit, :clk], [dac, :clk]]
          port :ce => [[unit, :ce], [dac, :ce]]
          port :channel_reset => [unit, :reset]
          port :frame_seq => [unit, :frame_seq]
          port :frame_tick => [unit, :frame_tick]
          port :s1_writedata => [unit, :write_data]
          port :"start#{i}" => [unit, :trigger]
          port :"length_load#{i}" => [unit, :length_load]
          port :"extra#{i}" => [unit, :length_extra]
          port (i == 3 ? :tick_2mhz : :tick_1mhz) => [unit, :timer_tick]
          port [unit, :output] => :"ch#{i}_out"
          port [unit, :enabled] => :"ch#{i}_on"
          port :reset => [dac, :reset]
          port :remove_pops => [dac, :remove_pops]
          port :"dac_on#{i}" => [dac, :active]
          port :"ch#{i}_out" => [dac, :sample]
          port [dac, :level] => :"analog#{i}"

          unless i == 3
            wire :"envelope_write#{i}"
            port :"envelope_write#{i}" => [unit, :envelope_write]
            port :"nr#{i}2" => [unit, :envelope]
          end

          if i <= 2
            wire :"busy#{i}"
            wire :"pitch_write#{i}"
            port :"nr#{i}1" => [unit, :length_duty]
            port :"busy#{i}" => [unit, :trigger_busy]
            port :"pitch_write#{i}" => [unit, :frequency_write]
          else
            port :"nr#{i}1" => [unit, :length_reg]
          end
          if i <= 3
            port :"nr#{i}3" => [unit, :freq_lo]
            port :"nr#{i}4" => [unit, :freq_hi]
          end
        end

        port :nr10 => [:channel1, :sweep_reg]
        port :no_sweep => [:channel2, :sweep_reg]
        port :nr30 => [:channel3, :dac_enable]
        port :nr32 => [:channel3, :volume_reg]
        port :nr43 => [:channel4, :poly_reg]
        port :nr44 => [:channel4, :control]

        port :clk => [:wave_ram, :clk]
        port :wave_write => [:wave_ram, :write]
        port :wave_address => [:wave_ram, :address]
        port :s1_writedata => [:wave_ram, :data]
        port :playback_address => [:wave_ram, :playback_address]
        port [:wave_ram, :read_data] => :wave_read
        port [:wave_ram, :playback_data] => :wave_byte
        port [:channel3, :wave_ram_addr] => :wave_position
        port :wave_sample => [:channel3, :wave_ram_data]

        behavior do
          channel_reset <= reset | ~powered
          write_pulse <= ce & s1_write & ~write_held
          tick_2mhz <= phase & divider[0]
          tick_1mhz <= phase & (divider[1..0] == lit(3, width: 2))
          no_sweep <= lit(0, width: 8)
          CHANNELS.each_key do |i|
            length_offset = REGISTERS.fetch(:"nr#{i}1").first
            send(:"length_load#{i}") <= (write_pulse & (s1_addr == lit(length_offset, width: 7)))
            if i == 3
              dac_on3 <= powered & nr30[7]
            else
              env = send(:"nr#{i}2")
              send(:"dac_on#{i}") <= (powered & (env[7..3] != lit(0, width: 5)))
              send(:"envelope_write#{i}") <= (write_pulse & (s1_addr == lit(length_offset + 1, width: 7)))
            end
            next unless i <= 2

            send(:"busy#{i}") <= (send(:"delay#{i}") != lit(0, width: 3))
            frequency_address = (s1_addr == lit(length_offset + 2, width: 7)) |
                                (s1_addr == lit(length_offset + 3, width: 7))
            send(:"pitch_write#{i}") <= (write_pulse & frequency_address)
          end

          wave_region = s1_addr[6..4] == lit(2, width: 3)
          wave_write <= write_pulse & wave_region
          playback_address <= wave_position[4..1]
          wave_address <= mux(ch3_on, wave_position[4..1], s1_addr[3..0])
          wave_sample <= mux(wave_position[0], wave_byte[3..0], wave_byte[7..4])

          data = REGISTERS.to_h do |name, (offset, mask)|
            [offset, send(name) | lit(mask, width: 8)]
          end
          data[0x16] = cat(powered, lit(7, width: 3), ch4_on, ch3_on, ch2_on, ch1_on)
          data[0x66] = mux(is_gbc, cat(ch2_out, ch1_out), lit(0xff, width: 8))
          data[0x67] = mux(is_gbc, cat(ch4_out, ch3_out), lit(0xff, width: 8))
          s1_readdata <= mux(wave_region, wave_read, case_select(s1_addr, data, default: lit(0xff, width: 8)))

          # Extend the four signed nine-bit DAC values before adding them.
          levels = [analog1, analog2, analog3, analog4].map do |level|
            cat(mux(level[8], lit(0x7f, width: 7), lit(0, width: 7)), level)
          end
          { snd_right: 0, snd_left: 4 }.each do |output, offset|
            mixed = levels.each_with_index.map do |level, channel|
              mux(nr51[offset + channel], level, lit(0, width: 16))
            end.reduce(:+)
            gain = cat(lit(0, width: 1), nr50[offset + 2..offset]) + lit(1, width: 4)
            volume = mixed * gain
            send(output) <= mux(remove_pops, volume << lit(1, width: 1), volume)
          end
        end

        RESET = REGISTERS.transform_values { 0 }.merge(
          powered: 0, write_held: 0, phase: 0, divider: 0,
          frame_seq: 0, frame_tick: 0, frame_pending: 0
        ).merge(CHANNELS.keys.flat_map { |i| [:"delay#{i}", :"start#{i}", :"extra#{i}"] }.to_h { |name| [name, 0] }).freeze

        sequential clock: :clk, reset: :reset, reset_values: RESET do
          zero = lit(0, width: 1)
          off = write_pulse & (s1_addr == lit(0x16, width: 7)) & ~s1_writedata[7]
          write_held <= mux(ce, s1_write, write_held)
          powered <= mux(write_pulse & (s1_addr == lit(0x16, width: 7)), s1_writedata[7], powered)

          REGISTERS.each do |name, (offset, _)|
            register = send(name)
            update = write_pulse & powered & (s1_addr == lit(offset, width: 7))
            register <= mux(off, lit(0, width: 8), mux(update, s1_writedata, register))
          end

          # Divide the double-rate enable to 4 MHz. Carry from the 13-bit
          # counter is latched before dispatching the frame sequencer step.
          phase <= mux(ce, ~phase, phase)
          base = ce & phase
          overflow = phase & (divider == lit(0x1fff, width: 13))
          next_divider = mux(base, divider + lit(1, width: 13), divider)
          divider <= mux(powered, next_divider, lit(0, width: 13))
          frame_pending <= powered & mux(ce, overflow, frame_pending)
          frame_tick <= powered & mux(ce, frame_pending, frame_tick)
          step = mux(ce & frame_tick, frame_seq + lit(1, width: 3), frame_seq)
          frame_seq <= mux(powered, step, lit(0, width: 3))

          # A trigger stays asserted for its countdown, drops on the
          # following 2 MHz tick, then starts the channel on the next CE.
          CHANNELS.each_key do |i|
            control = :"nr#{i}4"
            command = write_pulse & (s1_addr == lit(REGISTERS.fetch(control).first, width: 7))
            delay = send(:"delay#{i}")
            active = send(:"ch#{i}_on")
            short = lit(3, width: 3)
            long = lit(5, width: 3)
            initial = case i
                      when 3 then short
                      when 4 then mux(active, long, short)
                      else mux(active, short, long)
                      end
            count = mux(tick_2mhz & (delay != lit(0, width: 3)), delay - lit(1, width: 3), delay)
            next_count = mux(command, mux(s1_writedata[7], initial, lit(0, width: 3)), count)
            delay <= mux(powered, mux(ce, next_count, delay), lit(0, width: 3))
            start = send(:"start#{i}")
            strobe = tick_2mhz & (delay == lit(1, width: 3)) & ~command
            start <= powered & mux(ce, strobe, start)
            extra = send(:"extra#{i}")
            edge = command & s1_writedata[6] & ~send(control)[6] & frame_seq[0]
            extra <= mux(powered, mux(ce, edge, extra), zero)
          end
        end
      end
    end
  end
end
