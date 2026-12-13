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
        # firtool may hoist aliases out of their original instance or fold
        # a derived wire. Keep the debug names stable in either case.
        ALIASES = {
          'pipeline_inst__cr0_am' => 'ao486__DOT___pipeline_inst_cr0_am',
          'pipeline_inst__wr_int' => 'ao486__DOT___pipeline_inst_wr_int',
          'pipeline_inst__wr_int_soft_int' => 'ao486__DOT___pipeline_inst_wr_int_soft_int',
          'pipeline_inst__wr_int_vector' => 'ao486__DOT___pipeline_inst_wr_int_vector',
          'pipeline_inst__glob_param_1' => 'ao486__DOT___pipeline_inst_glob_param_1_value',
          'pipeline_inst__glob_param_2' => 'ao486__DOT___pipeline_inst_glob_param_2_value',
          'pipeline_inst__glob_param_3' => 'ao486__DOT___pipeline_inst_glob_param_3_value',
          'global_regs_inst__glob_param_1' => 'ao486__DOT___global_regs_inst_glob_param_1',
          'global_regs_inst__glob_param_2' => 'ao486__DOT___global_regs_inst_glob_param_2',
          'global_regs_inst__glob_param_3' => 'ao486__DOT___global_regs_inst_glob_param_3',
          'pipeline_inst__decode_inst__consume_count_local' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__consume_count_local',
          'pipeline_inst__decode_inst__consume_one' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__consume_one',
          'pipeline_inst__decode_inst__consume_one_one' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__consume_one_one',
          'pipeline_inst__decode_inst__consume_call_jmp_imm' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__consume_call_jmp_imm',
          'pipeline_inst__decode_inst__decoder_count' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_regs_inst__DOT__decoder_count',
          'pipeline_inst__decode_inst__dec_ready_one_one' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__dec_ready_one_one',
          'pipeline_inst__decode_inst__dec_ready_call_jmp_imm' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__dec_ready_call_jmp_imm',
          'pipeline_inst__decode_inst__dec_exception_ud' => 'ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_commands_inst__DOT__dec_exception_ud',
          'pipeline_inst__decode_inst__eip' => 'ao486__DOT___pipeline_inst_dec_eip',
          'pipeline_inst__read_inst__rd_eip' => 'ao486__DOT___pipeline_inst_rd_eip',
          'pipeline_inst__read_inst__rd_busy' => 'ao486__DOT__pipeline_inst__DOT___read_inst_rd_busy',
          'pipeline_inst__read_inst__rd_ready' => 'ao486__DOT__pipeline_inst__DOT___read_inst_rd_ready',
          'pipeline_inst__execute_inst__exe_eip' => 'ao486__DOT__pipeline_inst__DOT___execute_inst_exe_eip_final',
          'memory_inst__read_ac_fault' => 'ao486__DOT___memory_inst_read_ac_fault',
          'memory_inst__write_ac_fault' => 'ao486__DOT___memory_inst_write_ac_fault',
          'memory_inst__icache_inst__l1_icache_inst__state' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__state_q',
          'memory_inst__icache_inst__l1_icache_inst__fillcount' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__fillcount_q',
          'memory_inst__icache_inst__l1_icache_inst__cache_mux' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__cache_mux_q',
          'memory_inst__icache_inst__l1_icache_inst__memory_addr_a' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__memory_addr_a_q',
          'memory_inst__icache_inst__l1_icache_inst__read_addr' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__read_addr_q',
          'memory_inst__icache_inst__l1_icache_inst__tags_dirty_out' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___dirtyram_q',
          'memory_inst__icache_inst__l1_icache_inst__LRU_addr' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__LRU_addr_q',
          'memory_inst__icache_inst__l1_icache_inst__LRU_out_0' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_0_LRUram_q',
          'memory_inst__icache_inst__l1_icache_inst__LRU_out_1' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_1_LRUram_q',
          'memory_inst__icache_inst__l1_icache_inst__LRU_out_2' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_2_LRUram_q',
          'memory_inst__icache_inst__l1_icache_inst__LRU_out_3' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_3_LRUram_q',
          'memory_inst__icache_inst__l1_icache_inst__tags_read_0' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_0_tagram_q',
          'memory_inst__icache_inst__l1_icache_inst__tags_read_1' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_1_tagram_q',
          'memory_inst__icache_inst__l1_icache_inst__tags_read_2' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_2_tagram_q',
          'memory_inst__icache_inst__l1_icache_inst__tags_read_3' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_3_tagram_q',
          'memory_inst__icache_inst__l1_icache_inst__readdata_cache_0' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_0_ram_q_b',
          'memory_inst__icache_inst__l1_icache_inst__readdata_cache_1' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_1_ram_q_b',
          'memory_inst__icache_inst__l1_icache_inst__readdata_cache_2' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_2_ram_q_b',
          'memory_inst__icache_inst__l1_icache_inst__readdata_cache_3' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT___gcache_3_ram_q_b',
          'memory_inst__icache_inst__l1_icache_inst__ram0_q_b' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__gcache_0_ram__DOT__q_b',
          'memory_inst__icache_inst__l1_icache_inst__ram1_q_b' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__gcache_1_ram__DOT__q_b',
          'memory_inst__icache_inst__l1_icache_inst__ram2_q_b' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__gcache_2_ram__DOT__q_b',
          'memory_inst__icache_inst__l1_icache_inst__ram3_q_b' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__gcache_3_ram__DOT__q_b',
          'memory_inst__icache_inst__l1_icache_inst__ram0_address_b_reg_clock0' => 'ao486__DOT__memory_inst__DOT__icache_inst__DOT__l1_icache_inst__DOT__gcache_0_ram__DOT__address_b_reg_clock0_q',
          'exception_inst__exc_vector' => 'ao486__DOT___exception_inst_exc_vector',
          'exception_inst__exc_eip' => 'ao486__DOT___exception_inst_exc_eip',
          'pipeline_inst__write_inst__write_register_inst__es_cache' => 'ao486__DOT__pipeline_inst__DOT__write_inst__DOT___write_register_inst_es_cache'
        }.freeze
        COMPUTED = {
          'pipeline_inst__decode_inst__decode_ready_inst__call_jmp_imm_len' => '{ const auto decoder = root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__decoder[0]; const bool op32 = root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_ready_inst__DOT__dec_operand_32bit; if ((decoder & 3u) == 3u) return 2; if ((decoder & 2u) && op32) return 7; if (!(decoder & 2u) && !op32) return 3; return 5; }',
          'pipeline_inst__decode_inst__decode_regs_inst__after_consume_count' => 'return (root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_regs_inst__DOT__decoder_count - root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decode_regs_inst__DOT__consume_count) & 0xfu;',
          'pipeline_inst__decode_inst__decoder_w0' => 'return root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decoder[0];',
          'pipeline_inst__decode_inst__decoder_w1' => 'return root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decoder[1];',
          'pipeline_inst__decode_inst__decoder_w2' => 'return root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decoder[2];',
          'pipeline_inst__decode_inst__cs_cache' => 'return dut->trace_cs_cache;',
          'pipeline_inst__write_inst__write_commands_inst__exe_buffer_shifted_w0' => 'return root->ao486__DOT__pipeline_inst__DOT__write_inst__DOT__write_commands_inst__DOT__exe_buffer_shifted[0];',
          'pipeline_inst__write_inst__write_commands_inst__exe_buffer_shifted_w1' => 'return root->ao486__DOT__pipeline_inst__DOT__write_inst__DOT__write_commands_inst__DOT__exe_buffer_shifted[1];',
          'pipeline_inst__write_inst__write_commands_inst__exe_buffer_shifted_w2' => 'return root->ao486__DOT__pipeline_inst__DOT__write_inst__DOT__write_commands_inst__DOT__exe_buffer_shifted[2];',
          'pipeline_inst__write_inst__write_commands_inst__exe_buffer_shifted_w3' => 'return root->ao486__DOT__pipeline_inst__DOT__write_inst__DOT__write_commands_inst__DOT__exe_buffer_shifted[3];',
          'pipeline_inst__fetch_inst__prefetchfifo_accept_data' => '{ return static_cast<uint64_t>(root->ao486__DOT__pipeline_inst__DOT__fetch_inst__DOT__prefetchfifo_accept_data[0]) | (static_cast<uint64_t>(root->ao486__DOT__pipeline_inst__DOT__fetch_inst__DOT__prefetchfifo_accept_data[1]) << 32); }',
          'pipeline_inst__fetch_inst__prefetchfifo_accept_tag' => '{ return static_cast<uint64_t>(root->ao486__DOT__pipeline_inst__DOT__fetch_inst__DOT__prefetchfifo_accept_data[2]) & 0xF; }',
          'pipeline_inst__decode_inst__decoder_lo' => '{ return static_cast<uint64_t>(root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decoder[0]) | (static_cast<uint64_t>(root->ao486__DOT__pipeline_inst__DOT__decode_inst__DOT__decoder[1]) << 32); }'
        }.freeze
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

        def self.fields
          DIRECT.to_h { |name| [name, "ao486__DOT__#{name.gsub('__', '__DOT__')}"] }.merge(ALIASES)
        end
      end
    end
  end
end
