# frozen_string_literal: true

require_relative '../../../../lib/rhdl'
require_relative 'channel_timing'

module RHDL
  module Examples
    module GameBoy
      # Square channels 1 and 2. Only channel 1 has a frequency sweep.
      class ChannelSquare < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Behavior
        include RHDL::DSL::Sequential

        parameter :has_sweep, default: false

        input :clk
        input :ce
        input :reset
        input :sweep_reg, width: 8
        input :length_duty, width: 8
        input :envelope, width: 8
        input :freq_lo, width: 8
        input :freq_hi, width: 8
        input :frame_seq, width: 3
        input :frame_tick
        input :timer_tick, default: 1
        input :trigger
        input :trigger_busy
        input :write_data, width: 8
        input :length_load
        input :length_extra
        input :envelope_write
        input :frequency_write

        output :output, width: 4
        output :enabled

        wire :playing
        wire :dac_on
        wire :frequency, width: 11
        wire :timer, width: 11
        wire :duty_pos, width: 3
        wire :duty_pattern, width: 8
        wire :suppressed
        wire :volume, width: 4
        wire :length_counter, width: 7
        wire :envelope_timer, width: 3
        wire :previous_envelope, width: 4
        wire :apply_envelope
        wire :sweep_timer, width: 3
        wire :sweep_enabled
        wire :sweep_overflow
        wire :sweep_freq, width: 11
        wire :sweep_applied

        behavior do
          dac_on <= (envelope[7..3] != lit(0, width: 5))
          frequency <= cat(freq_hi[2..0], freq_lo)
          sweep_enabled <= lit(param(:has_sweep) ? 1 : 0, width: 1) &
                           (sweep_reg[2..0] != lit(0, width: 3))
          # Phase 0 is the high bit of the reference duty pattern.
          duty_pattern <= case_select(length_duty[7..6], {
            0 => lit(0x01, width: 8), 1 => lit(0x81, width: 8),
            2 => lit(0x87, width: 8), 3 => lit(0x7e, width: 8)
          }, default: lit(0, width: 8))
          enabled <= playing & dac_on
          output <= mux(playing & dac_on & ~suppressed & duty_pattern[~duty_pos], volume, lit(0, width: 4))
        end

        sequential clock: :clk, reset: :reset, reset_values: {
          playing: 0, timer: 0, duty_pos: 0, suppressed: 1, volume: 0,
          length_counter: 0, envelope_timer: 0, previous_envelope: 0, apply_envelope: 0, sweep_timer: 0,
          sweep_freq: 0, sweep_applied: 0, sweep_overflow: 0
        } do
          length = ChannelTiming.remaining(self, capacity: 64, length_enable: freq_hi[6])
          previous_envelope <= mux(ce & envelope_write, envelope[3..0], previous_envelope)
          apply_envelope <= mux(ce, envelope_write, apply_envelope)
          level, countdown = ChannelTiming.envelope(self)
          length_counter <= mux(ce, length, length_counter)
          volume <= mux(ce, level, volume)
          envelope_timer <= mux(ce, countdown, envelope_timer)
          active = trigger | (playing & (length != lit(0, width: 7)) & ~sweep_overflow)
          playing <= mux(ce, dac_on & active, playing)

          # The 11-bit down counter holds period minus one. A restart
          # retains oscillator phase and only a cold start mutes a sample.
          running = timer_tick & playing & ~trigger_busy
          advance = running & (timer == lit(0, width: 11))
          pitch = mux(sweep_applied, sweep_freq, frequency)
          tick = mux(advance, ~pitch, timer - lit(1, width: 11))
          timer <= mux(ce, mux(trigger, ~frequency, mux(running, tick, timer)), timer)
          duty_pos <= mux(ce & advance & ~trigger, duty_pos + lit(1, width: 3), duty_pos)
          suppressed <= mux(ce, mux(trigger, ~playing, suppressed & ~advance), suppressed)

          # Sweep on frame steps 2 and 6. A successful update performs
          # the second overflow check against the newly calculated pitch.
          period = sweep_reg[6..4]
          shift = sweep_reg[2..0]
          sweep = playing & frame_tick & (frame_seq[1..0] == lit(2, width: 2)) &
                  sweep_enabled & (period != lit(0, width: 3))
          due = sweep_timer == lit(1, width: 3)
          counter = mux(due, period, sweep_timer - lit(1, width: 3))
          sweep_timer <= mux(ce, mux(trigger, period, mux(sweep, counter, sweep_timer)), sweep_timer)

          original = cat(lit(0, width: 1), mux(trigger, frequency, sweep_freq))
          delta = original >> shift
          candidate = mux(sweep_reg[3], original - delta, original + delta)
          following = candidate + (candidate >> shift)
          update = sweep & due
          overflow = ~sweep_reg[3] & ((trigger & sweep_enabled & candidate[11]) |
                                       (update & (candidate[11] | following[11])))
          sweep_overflow <= mux(ce, overflow, sweep_overflow)
          sweep_freq <= mux(ce, mux(trigger, frequency, mux(update, candidate[10..0], sweep_freq)), sweep_freq)
          sweep_applied <= mux(ce, ~trigger & ~frequency_write & (sweep_applied | update), sweep_applied)
        end
      end
    end
  end
end
