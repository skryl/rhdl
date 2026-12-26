# frozen_string_literal: true

require_relative '../../../../lib/rhdl'
require_relative 'channel_timing'

module RHDL
  module Examples
    module GameBoy
      # Wave channel 3. The timer is clocked at 2,097,152 Hz.
      class ChannelWave < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Behavior
        include RHDL::DSL::Sequential

        input :clk
        input :ce
        input :reset
        input :dac_enable, width: 8
        input :length_reg, width: 8
        input :volume_reg, width: 8
        input :freq_lo, width: 8
        input :freq_hi, width: 8
        input :frame_seq, width: 3
        input :frame_tick
        input :timer_tick, default: 1
        input :trigger
        input :write_data, width: 8
        input :length_load
        input :length_extra
        input :wave_ram_data, width: 4
        output :wave_ram_addr, width: 5
        output :output, width: 4
        output :enabled

        wire :frequency, width: 11
        wire :timer, width: 11
        wire :position, width: 5
        wire :length_counter, width: 9
        wire :playing
        wire :sample_valid

        behavior do
          frequency <= cat(freq_hi[2..0], freq_lo)
          wave_ram_addr <= position
          enabled <= dac_enable[7] & playing
          level = case_select(volume_reg[6..5], {
            1 => wave_ram_data,
            2 => wave_ram_data >> lit(1, width: 2),
            3 => wave_ram_data >> lit(2, width: 2)
          }, default: lit(0, width: 4))
          output <= mux(playing & dac_enable[7] & sample_valid, level, lit(0, width: 4))
        end

        sequential clock: :clk, reset: :reset, reset_values: {
          timer: 0, position: 0, length_counter: 0, playing: 0, sample_valid: 0
        } do
          length = ChannelTiming.remaining(self, capacity: 256, length_enable: freq_hi[6])
          length_counter <= mux(ce, length, length_counter)
          active = trigger | (playing & (length != lit(0, width: 9)))
          playing <= mux(ce, dac_enable[7] & active, playing)

          tick = playing & timer_tick
          advance = tick & (timer == lit(0, width: 11))
          counting = mux(tick, timer - lit(1, width: 11), timer)
          timer <= mux(ce, mux(trigger | advance, ~frequency, counting), timer)
          incremented = mux(advance, position + lit(1, width: 5), position)
          position <= mux(ce, mux(trigger, lit(0, width: 5), incremented), position)
          sample_valid <= mux(ce, ~trigger & (sample_valid | advance), sample_valid)
        end
      end
    end
  end
end
