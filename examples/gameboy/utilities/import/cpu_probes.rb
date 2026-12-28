# frozen_string_literal: true

module RHDL
  module Examples
    module GameBoy
      module Import
        # Use the T80 port contract shared with Verilator. The low 16 bits
        # of SS_1_BACK hold PC. DI is the live input, not the sampled byte.
        # The CPU address used by the system comes out of the bus swizzler.
        module CpuProbes
          SIGNALS = {
            gb_core_cpu_pc: ['gb_core/cpu/u0/ireg_savestate_t80_1/din', 16],
            gb_core_cpu_ir: ['gb_core/cpu/u0/mcode/ir', 8],
            gb_core_cpu_tstate: ['gb_core/cpu/u0/ts', 3],
            gb_core_cpu_mcycle: ['gb_core/cpu/u0/mc', 3],
            gb_core_cpu_addr: ['gb_core/md_swizz/a_out', 16],
            gb_core_cpu_di: ['gb_core/cpu/DI', 8],
            gb_core_cpu_do: ['gb_core/cpu/DO', 8],
            gb_core_cpu_m1_n: ['gb_core/cpu/M1_n', 1],
            gb_core_cpu_mreq_n: ['gb_core/cpu/MREQ_n', 1],
            gb_core_cpu_iorq_n: ['gb_core/cpu/IORQ_n', 1],
            gb_core_cpu_rd_n: ['gb_core/cpu/RD_n', 1],
            gb_core_cpu_wr_n: ['gb_core/cpu/WR_n', 1]
          }.each_value(&:freeze).freeze
          PORTS = SIGNALS.values.to_h.freeze
          FLAT = SIGNALS.transform_values { |path, _| path.gsub('/', '__') }.freeze
        end
      end
    end
  end
end
