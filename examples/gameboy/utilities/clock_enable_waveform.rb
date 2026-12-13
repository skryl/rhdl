# frozen_string_literal: true

module RHDL
  module Examples
    module GameBoy
      module ClockEnableWaveform
        module_function

        def externally_driven?(inputs)
          inputs.any? { |name| %w[ce ce_n ce_2x].include?(name) }
        end

        # The import wrapper uses the board reset sequence. Its divider and
        # display start at phase zero again when the boot interval ends.
        def reset_native(sim, inputs)
          external = externally_driven?(inputs)
          reset = inputs.find { |name| name.casecmp?('reset') }
          sim.reset_lcd_state if external
          sim.poke(reset, 1) if reset
          sim.run_gb_cycles(external ? 10 : 1)
          sim.poke(reset, 0) if reset
          sim.run_gb_cycles(100) if external
          sim.reset_lcd_state
        end

        def values_for_phase(phase)
          normalized = phase.to_i & 0x7
          {
            # Mirror the MiSTer/reference speedcontrol.vhd behavior used by the
            # bare imported `gb` top: ce pulses on clkdiv 0, ce_n on clkdiv 4,
            # and ce_2x on both half-rate phases.
            ce: normalized.zero? ? 1 : 0,
            ce_n: normalized == 4 ? 1 : 0,
            ce_2x: (normalized & 0x3).zero? ? 1 : 0
          }
        end

        def advance_phase(phase)
          (phase.to_i + 1) & 0x7
        end
      end
    end
  end
end
