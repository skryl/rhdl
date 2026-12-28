# frozen_string_literal: true

module RHDL
  module Examples
    module AO486
      # The public CPU pins have the same names on both HDL backends. These
      # additional probes reference nodes preserved by --public-flat-rw.
      module VerilatorProbes
        DIRECT = %w[
          pipeline_inst__acflag
          pipeline_inst__decode_inst__fetch_valid
          pipeline_inst__decode_inst__consume_count
          pipeline_inst__decode_inst__dec_cmd
          pipeline_inst__decode_inst__dec_cmdex
          pipeline_inst__decode_inst__decode_ready_inst__decoder_count
          pipeline_inst__decode_inst__decode_ready_inst__consume_count_local
          pipeline_inst__decode_inst__decode_ready_inst__consume_one
          pipeline_inst__decode_inst__decode_ready_inst__consume_one_one
          pipeline_inst__decode_inst__decode_ready_inst__consume_call_jmp_imm
          pipeline_inst__decode_inst__decode_ready_inst__dec_ready_one_one
          pipeline_inst__decode_inst__decode_ready_inst__dec_ready_call_jmp_imm
          pipeline_inst__decode_inst__decode_regs_inst__decoder_count
          pipeline_inst__decode_inst__micro_busy
          pipeline_inst__read_inst__rd_cmd
          pipeline_inst__read_inst__rd_cmdex
          pipeline_inst__read_inst__read_address
          pipeline_inst__read_inst__read_commands_inst__read_4
          pipeline_inst__read_inst__read_commands_inst__rd_glob_param_1_value
          pipeline_inst__read_inst__read_commands_inst__rd_glob_param_2_value
          pipeline_inst__read_inst__read_commands_inst__rd_glob_param_3_value
          pipeline_inst__read_inst__read_commands_inst__address_stack_save
          pipeline_inst__read_inst__read_commands_inst__address_stack_pop_next
          pipeline_inst__read_inst__read_commands_inst__address_stack_for_iret_to_v86
          pipeline_inst__write_inst__write_do
          pipeline_inst__write_inst__write_length
          pipeline_inst__write_inst__write_address
          pipeline_inst__write_inst__write_data
          pipeline_inst__write_inst__acflag
          pipeline_inst__write_inst__wr_string_es_fault
          pipeline_inst__write_inst__write_commands_inst__wr_cmd
          pipeline_inst__write_inst__write_commands_inst__wr_cmdex
          pipeline_inst__write_inst__write_commands_inst__acflag
          pipeline_inst__write_inst__write_commands_inst__acflag_to_reg
          pipeline_inst__write_inst__write_commands_inst__write_rmw_virtual
          pipeline_inst__write_inst__write_commands_inst__write_virtual
          pipeline_inst__write_inst__write_commands_inst__write_rmw_system_dword
          pipeline_inst__write_inst__write_commands_inst__write_system_word
          pipeline_inst__write_inst__write_commands_inst__write_system_dword
          pipeline_inst__write_inst__write_commands_inst__write_system_busy_tss
          pipeline_inst__write_inst__write_commands_inst__write_system_touch
          pipeline_inst__write_inst__write_commands_inst__write_string_es_virtual
          pipeline_inst__write_inst__write_commands_inst__write_seg_cache
          pipeline_inst__write_inst__write_commands_inst__write_seg_cache_valid
          pipeline_inst__write_inst__write_commands_inst__cs_cache_valid_to_reg
          pipeline_inst__write_inst__write_commands_inst__ss_cache_valid_to_reg
          pipeline_inst__write_inst__write_commands_inst__glob_param_1
          pipeline_inst__write_inst__write_commands_inst__glob_param_2
          pipeline_inst__write_inst__write_commands_inst__glob_param_3
          pipeline_inst__write_inst__write_commands_inst__wr_glob_param_1_value
          pipeline_inst__write_inst__write_commands_inst__wr_glob_param_3_value
          pipeline_inst__write_inst__write_register_inst__write_seg_cache
          pipeline_inst__write_inst__write_register_inst__write_seg_cache_valid
          pipeline_inst__write_inst__write_register_inst__cs_cache_valid_to_reg
          pipeline_inst__write_inst__write_register_inst__ss_cache_valid_to_reg
          pipeline_inst__write_inst__write_commands_inst__cs_to_reg
          pipeline_inst__write_inst__write_commands_inst__ss_to_reg
          pipeline_inst__write_inst__write_register_inst__cs_to_reg
          pipeline_inst__write_inst__write_register_inst__ss_to_reg
          pipeline_inst__write_inst__write_commands_inst__esp_to_reg
          pipeline_inst__write_inst__write_commands_inst__ebp_to_reg
          pipeline_inst__write_inst__write_commands_inst__eip
          pipeline_inst__write_inst__write_register_inst__esp_to_reg
          pipeline_inst__write_inst__write_register_inst__ebp_to_reg
          pipeline_inst__write_inst__write_commands_inst__write_stack_virtual
          pipeline_inst__write_inst__write_commands_inst__wr_stack_esp
          pipeline_inst__write_inst__write_string_inst__wr_string_es_linear
          pipeline_inst__write_inst__write_string_inst__es_cache_valid
          pipeline_inst__fetch_inst__fetch_limit
          pipeline_inst__fetch_inst__fetch_page_fault
          pipeline_inst__fetch_inst__prefetchfifo_accept_do
          memory_inst__prefetch_inst__prefetch_address
          memory_inst__prefetch_inst__prefetch_length
          memory_inst__prefetch_inst__delivered_eip
          memory_inst__prefetch_control_inst__prefetchfifo_used
          memory_inst__prefetch_control_inst__state
          memory_inst__avalon_mem_inst__state
          memory_inst__prefetch_control_inst__tlbcoderequest_do
          memory_inst__prefetch_control_inst__icacheread_do
          memory_inst__prefetch_control_inst__icacheread_address
          memory_inst__prefetch_control_inst__icacheread_length
          memory_inst__prefetch_fifo_inst__prefetchfifo_used
          memory_inst__memory_write_inst__write_do
          memory_inst__memory_write_inst__write_done
          memory_inst__memory_write_inst__write_length
          memory_inst__memory_write_inst__write_address
          memory_inst__memory_write_inst__write_data
          memory_inst__memory_write_inst__ac_fault
          memory_inst__memory_write_inst__tlbwrite_do
          memory_inst__memory_write_inst__tlbwrite_length
          memory_inst__memory_write_inst__tlbwrite_address
          memory_inst__memory_write_inst__tlbwrite_data
          memory_inst__memory_read_inst__read_ac_fault
          memory_inst__icache_inst__readcode_do
          memory_inst__icache_inst__readcode_address
          memory_inst__icache_inst__prefetched_do
          memory_inst__icache_inst__prefetched_length
          memory_inst__icache_inst__reset_prefetch
          memory_inst__icache_inst__prefetchfifo_write_do
          memory_inst__icache_inst__l1_icache_inst__CPU_VALID
          memory_inst__icache_inst__l1_icache_inst__CPU_DONE
          memory_inst__icache_inst__l1_icache_inst__MEM_REQ
          memory_inst__icache_inst__l1_icache_inst__MEM_ADDR
          memory_inst__icache_inst__l1_icache_inst__state
          memory_inst__icache_inst__l1_icache_inst__fillcount
          memory_inst__icache_inst__l1_icache_inst__cache_mux
          memory_inst__icache_inst__l1_icache_inst__memory_addr_a
          memory_inst__icache_inst__l1_icache_inst__read_addr
          memory_inst__icache_inst__l1_icache_inst__LRU_addr
          memory_inst__avalon_mem_inst__readcode_do
          memory_inst__avalon_mem_inst__readcode_address
          memory_inst__avalon_mem_inst__readcode_done
          memory_inst__prefetch_inst__prefetchfifo_signal_limit_do
          memory_inst__tlb_inst__prefetchfifo_signal_pf_do
          memory_inst__acflag
          memory_inst__tlb_inst__acflag
          memory_inst__tlb_inst__tlbread_ac_fault
          memory_inst__tlb_inst__tlbwrite_ac_fault
          pipeline_inst__decode_inst__fetch
          pipeline_inst__fetch_inst__fetch
          pipeline_inst__read_inst__ds_cache
          pipeline_inst__read_inst__ss_cache
          pipeline_inst__execute_inst__zflag
          pipeline_inst__write_inst__es_cache
          pipeline_inst__write_inst__ds_cache
          pipeline_inst__write_inst__zflag
          pipeline_inst__write_inst__write_commands_inst__cs_cache_to_reg
          pipeline_inst__write_inst__write_commands_inst__ds_cache_to_reg
          pipeline_inst__write_inst__write_commands_inst__ss_cache_to_reg
          pipeline_inst__write_inst__write_register_inst__cs_cache
          pipeline_inst__write_inst__write_register_inst__acflag
          pipeline_inst__write_inst__write_register_inst__eax
          pipeline_inst__write_inst__write_register_inst__ebx
          pipeline_inst__write_inst__write_register_inst__ecx
          pipeline_inst__write_inst__write_register_inst__edx
          pipeline_inst__write_inst__write_register_inst__ds_cache
          pipeline_inst__write_inst__write_register_inst__ss_cache
          pipeline_inst__write_inst__write_register_inst__zflag
          pipeline_inst__write_inst__write_register_inst__cs_cache_to_reg
          pipeline_inst__write_inst__write_register_inst__acflag_to_reg
          pipeline_inst__write_inst__write_register_inst__ds_cache_to_reg
          pipeline_inst__write_inst__write_register_inst__ss_cache_to_reg
          pipeline_inst__write_inst__write_register_inst__wr_seg_cache_mask
          pipeline_inst__write_inst__write_commands_inst__ebp
          pipeline_inst__write_inst__write_commands_inst__exe_buffer
          pipeline_inst__write_inst__write_register_inst__ebp
          pipeline_inst__write_inst__write_string_inst__es_cache
          memory_inst__icache_inst__prefetchfifo_write_data
        ].freeze

        WRITABLE = %w[
          pipeline_inst__acflag
          pipeline_inst__write_inst__acflag
          pipeline_inst__write_inst__write_commands_inst__acflag
          pipeline_inst__write_inst__write_commands_inst__acflag_to_reg
          pipeline_inst__write_inst__write_register_inst__acflag
          pipeline_inst__write_inst__write_register_inst__acflag_to_reg
          memory_inst__acflag
          memory_inst__tlb_inst__acflag
        ].freeze

        def self.cache_aliases
          cache = 'memory_inst__icache_inst__l1_icache_inst__'
          aliases = { cache + 'tags_dirty_out' => "#{cache}_dirtyram_q" }
          { LRU_out: 'LRUram_q', tags_read: 'tagram_q', readdata_cache: 'ram_q_b' }.each do |name, suffix|
            4.times { |i| aliases["#{cache}#{name}_#{i}"] = "#{cache}_gcache_#{i}_#{suffix}" }
          end
          4.times { |i| aliases["#{cache}ram#{i}_q_b"] = "#{cache}gcache_#{i}_ram__q_b" }
          aliases[cache + 'ram0_address_b_reg_clock0'] = "#{cache}gcache_0_ram__address_b_reg_clock0"
          aliases
        end

        # firtool may hoist aliases out of their original instance or fold
        # a derived wire. Keep the debug names stable in either case.
        ALIASES = {
          'pipeline_inst__cr0_am' => '_pipeline_inst_cr0_am',
          'pipeline_inst__wr_int' => '_pipeline_inst_wr_int',
          'pipeline_inst__wr_int_soft_int' => '_pipeline_inst_wr_int_soft_int',
          'pipeline_inst__wr_int_vector' => '_pipeline_inst_wr_int_vector',
          'pipeline_inst__glob_param_1' => '_pipeline_inst_glob_param_1_value',
          'pipeline_inst__glob_param_2' => '_pipeline_inst_glob_param_2_value',
          'pipeline_inst__glob_param_3' => '_pipeline_inst_glob_param_3_value',
          'global_regs_inst__glob_param_1' => '_global_regs_inst_glob_param_1',
          'global_regs_inst__glob_param_2' => '_global_regs_inst_glob_param_2',
          'global_regs_inst__glob_param_3' => '_global_regs_inst_glob_param_3',
          'pipeline_inst__decode_inst__consume_count_local' => 'pipeline_inst__decode_inst__decode_ready_inst__consume_count_local',
          'pipeline_inst__decode_inst__consume_one' => 'pipeline_inst__decode_inst__decode_ready_inst__consume_one',
          'pipeline_inst__decode_inst__consume_one_one' => 'pipeline_inst__decode_inst__decode_ready_inst__consume_one_one',
          'pipeline_inst__decode_inst__consume_call_jmp_imm' => 'pipeline_inst__decode_inst__decode_ready_inst__consume_call_jmp_imm',
          'pipeline_inst__decode_inst__decoder_count' => 'pipeline_inst__decode_inst__decode_regs_inst__decoder_count',
          'pipeline_inst__decode_inst__dec_ready_one_one' => 'pipeline_inst__decode_inst__decode_ready_inst__dec_ready_one_one',
          'pipeline_inst__decode_inst__dec_ready_call_jmp_imm' => 'pipeline_inst__decode_inst__decode_ready_inst__dec_ready_call_jmp_imm',
          'pipeline_inst__decode_inst__dec_exception_ud' => 'pipeline_inst__decode_inst__decode_commands_inst__dec_exception_ud',
          # trace_arch_eip exports decode.eip, the registered PC. dec_eip
          # is the next PC and can start the BIOS timer one edge early.
          'pipeline_inst__decode_inst__eip' => 'trace_arch_eip',
          'pipeline_inst__read_inst__rd_eip' => '_pipeline_inst_rd_eip',
          'pipeline_inst__read_inst__rd_busy' => 'pipeline_inst___read_inst_rd_busy',
          'pipeline_inst__read_inst__rd_ready' => 'pipeline_inst___read_inst_rd_ready',
          'pipeline_inst__execute_inst__exe_eip' => 'pipeline_inst___execute_inst_exe_eip_final',
          'memory_inst__read_ac_fault' => '_memory_inst_read_ac_fault',
          'memory_inst__write_ac_fault' => '_memory_inst_write_ac_fault',
          **cache_aliases,
          'exception_inst__exc_vector' => '_exception_inst_exc_vector',
          'exception_inst__exc_eip' => '_exception_inst_exc_eip',
          'pipeline_inst__write_inst__write_register_inst__es_cache' => 'pipeline_inst__write_inst___write_register_inst_es_cache'
        }.freeze

        def self.field(name)
          "ao486__DOT__#{name.gsub('__', '__DOT__')}"
        end

        def self.fields
          result = DIRECT.to_h { |name| [name, field(name)] }
          ALIASES.each { |name, source| result[name] = field(source) }
          result
        end

        # Verilator represents the wide buses as little-endian 32-bit words.
        def self.low_word_pair(bus)
          "{ return static_cast<uint64_t>(#{bus}[0]) | (static_cast<uint64_t>(#{bus}[1]) << 32); }"
        end

        def self.computed
          decode = 'pipeline_inst__decode_inst'
          ready = "root->#{field(decode)}__DOT__decode_ready_inst"
          regs = "root->#{field(decode)}__DOT__decode_regs_inst"
          decoder = "root->#{field(decode)}__DOT__decoder"
          write = 'pipeline_inst__write_inst__write_commands_inst__exe_buffer_shifted'
          fifo = 'pipeline_inst__fetch_inst__prefetchfifo_accept'
          data = "root->#{field(fifo)}_data"

          result = {}
          result["#{decode}__decode_ready_inst__call_jmp_imm_len"] = <<~CPP.gsub(/\s+/, ' ').strip
            {
              const auto decoder = #{ready}__DOT__decoder[0];
              const bool op32 = #{ready}__DOT__dec_operand_32bit;
              if ((decoder & 3u) == 3u) return 2;
              if ((decoder & 2u) && op32) return 7;
              if (!(decoder & 2u) && !op32) return 3;
              return 5;
            }
          CPP
          result["#{decode}__decode_regs_inst__after_consume_count"] =
            "return (#{regs}__DOT__decoder_count - #{regs}__DOT__consume_count) & 0xfu;"
          3.times { |i| result["#{decode}__decoder_w#{i}"] = "return #{decoder}[#{i}];" }
          result["#{decode}__cs_cache"] = 'return dut->trace_cs_cache;'
          4.times { |i| result["#{write}_w#{i}"] = "return root->#{field(write)}[#{i}];" }
          result["#{fifo}_data"] = low_word_pair(data)
          result["#{fifo}_tag"] = "{ return static_cast<uint64_t>(#{data}[2]) & 0xF; }"
          result["#{decode}__decoder_lo"] = low_word_pair(decoder)
          result
        end
      end
    end
  end
end
