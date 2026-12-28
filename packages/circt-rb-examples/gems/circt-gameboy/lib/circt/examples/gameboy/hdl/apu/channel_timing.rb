# frozen_string_literal: true

module RHDL
  module Examples
    module GameBoy
      # Shared register logic for the four oscillators. All events here
      # are strobes. The frame step itself lasts 16,384 enabled clocks.
      module ChannelTiming
        module_function

        def remaining(c, capacity:, length_enable:)
          bits = capacity.bit_length
          count = c.length_counter
          full = c.lit(capacity, width: bits)
          zero = c.lit(0, width: bits)
          one = c.lit(1, width: bits)
          initial = full - c.cat(c.lit(0, width: 1), c.write_data[bits - 2..0])
          decrement = c.length_extra | (c.frame_tick & ~c.frame_seq[0] & length_enable)
          after_tick = c.mux(decrement & (count != zero), count - one, count)
          reload = c.mux(length_enable & c.frame_seq[0], full - one, full)
          result = c.mux(c.trigger & (after_tick == zero), reload, after_tick)
          c.mux(c.length_load, initial, result)
        end

        # A write to an active envelope changes the live level as well as
        # the value for the next trigger. Arithmetic wraps to four bits.
        def written_volume(c)
          # Register writes reach the envelope one CE after the CPU bus.
          old = c.previous_envelope
          data = c.envelope
          one = c.lit(1, width: 5)
          old_zero = old[2..0] == c.lit(0, width: 3)
          new_zero = data[2..0] == c.lit(0, width: 3)
          adjusted = c.cat(c.lit(0, width: 1), c.volume) + c.cat(c.lit(0, width: 4), data[3])
          flipped = c.mux(old[3] ^ data[3], c.lit(16, width: 5) - adjusted, adjusted)
          decrease = (~new_zero & old_zero & ~data[3] & (flipped != c.lit(0, width: 5))) |
                     (~old_zero & data[3])
          c.mux(decrease, flipped - one, flipped)[3..0]
        end

        def envelope(c)
          period = c.envelope[2..0]
          tick = c.frame_tick & (c.frame_seq == c.lit(7, width: 3)) & c.playing &
                 (period != c.lit(0, width: 3))
          expired = c.envelope_timer < c.lit(2, width: 3)
          next_timer = c.mux(expired, period, c.envelope_timer - c.lit(1, width: 3))
          timer = c.mux(c.trigger, period, c.mux(tick, next_timer, c.envelope_timer))

          volume = c.volume
          one = c.lit(1, width: 4)
          up = c.mux(volume == c.lit(15, width: 4), volume, volume + one)
          down = c.mux(volume == c.lit(0, width: 4), volume, volume - one)
          step = c.mux(tick & expired, c.mux(c.envelope[3], up, down), volume)
          value = c.mux(c.apply_envelope & c.playing, written_volume(c), step)
          [c.mux(c.trigger, c.envelope[7..4], value), timer]
        end
      end
    end
  end
end
