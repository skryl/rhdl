# frozen_string_literal: true

module RHDL
  module Examples
    module GameBoy
      module Import
        # Register names from the GHDL-synthesized T80 used by both sides
        # of the imported CPU comparison. Flattening adds a register suffix
        # and replaces the hierarchical separators.
        module CpuProbes
          PATHS = {
            gb_core_cpu_pc: 'gb_core/cpu/u0/n1787',
            gb_core_cpu_ir: 'gb_core/cpu/u0/n1796',
            gb_core_cpu_tstate: 'gb_core/cpu/u0/n1799',
            gb_core_cpu_mcycle: 'gb_core/cpu/u0/n1800',
            gb_core_cpu_addr: 'gb_core/cpu/u0/n1836',
            gb_core_cpu_di: 'gb_core/cpu/n166',
            gb_core_cpu_do: 'gb_core/cpu/u0/n1837',
            gb_core_cpu_m1_n: 'gb_core/cpu/u0/n1834',
            gb_core_cpu_mreq_n: 'gb_core/cpu/n169',
            gb_core_cpu_iorq_n: 'gb_core/cpu/n170',
            gb_core_cpu_rd_n: 'gb_core/cpu/n171',
            gb_core_cpu_wr_n: 'gb_core/cpu/n172'
          }.freeze
          FLAT = PATHS.transform_values { |path| "#{path.gsub('/', '__')}_q" }.freeze
        end
      end
    end
  end
end
