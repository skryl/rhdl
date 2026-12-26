# frozen_string_literal: true

require_relative '../../../../lib/rhdl'
require_relative 'channel_timing'

module RHDL
  module Examples
    module GameBoy
      # Noise channel 4, with the complemented shift register used by
      # gbc_snd. XNOR feedback permits the all-zero trigger value.
      class ChannelNoise < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Behavior
        include RHDL::DSL::Sequential

        input :clk
        input :ce
        input :reset
        input :length_reg, width: 8
        input :envelope, width: 8
        input :poly_reg, width: 8
        input :control, width: 8
        input :frame_seq, width: 3
        input :frame_tick
        input :timer_tick, default: 1
        input :trigger
        input :write_data, width: 8
        input :length_load
        input :length_extra
        input :envelope_write
        output :output, width: 4
        output :enabled

        wire :timer, width: 20
        wire :period, width: 20
        wire :lfsr, width: 15
        wire :noise_bit
        wire :volume, width: 4
        wire :length_counter, width: 7
        wire :envelope_timer, width: 3
        wire :previous_envelope, width: 4
        wire :apply_envelope
        wire :playing
        wire :dac_on

        behavior do
          # In 1 MHz ticks the base period is 2 for code 0 and 4*r
          # otherwise. The highest shift requires a 20-bit timer.
          code = poly_reg[2..0]
          base = mux(code == lit(0, width: 3), lit(2, width: 20),
                     cat(lit(0, width: 15), code, lit(0, width: 2)))
          period <= base << poly_reg[7..4]
          dac_on <= (envelope[7..3] != lit(0, width: 5))
          enabled <= playing & dac_on
          output <= mux(playing & dac_on & noise_bit, volume, lit(0, width: 4))
        end

        sequential clock: :clk, reset: :reset, reset_values: {
          timer: 0, lfsr: 0, noise_bit: 0, volume: 0,
          length_counter: 0, envelope_timer: 0, previous_envelope: 0, apply_envelope: 0, playing: 0
        } do
          length = ChannelTiming.remaining(self, capacity: 64, length_enable: control[6])
          previous_envelope <= mux(ce & envelope_write, envelope[3..0], previous_envelope)
          apply_envelope <= mux(ce, envelope_write, apply_envelope)
          level, countdown = ChannelTiming.envelope(self)
          length_counter <= mux(ce, length, length_counter)
          volume <= mux(ce, level, volume)
          envelope_timer <= mux(ce, countdown, envelope_timer)
          active = trigger | (playing & (length != lit(0, width: 7)))
          playing <= mux(ce, dac_on & active, playing)

          tick = playing & timer_tick
          advance = tick & (timer == lit(1, width: 20))
          counting = mux(tick, timer - lit(1, width: 20), timer)
          timer <= mux(ce, mux(trigger | advance, period, counting), timer)

          feedback = ~(lfsr[0] ^ lfsr[1])
          bit_six = mux(poly_reg[3], feedback, lfsr[7])
          shifted = cat(feedback, lfsr[14..8], bit_six, lfsr[6..1])
          lfsr <= mux(ce, mux(trigger, lit(0, width: 15), mux(advance, shifted, lfsr)), lfsr)
          noise_bit <= mux(ce & advance, lfsr[1], noise_bit)
        end
      end
    end
  end
end
