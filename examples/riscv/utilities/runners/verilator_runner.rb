# frozen_string_literal: true

# RV32I Verilator Runner - Native RTL simulation via Verilator

require 'fileutils'
require 'fiddle'
require 'rhdl/codegen'
require 'rhdl/sim/native/verilog/verilator/runtime'
require_relative '../../hdl/constants'
require_relative '../../hdl/memory'
require_relative '../../hdl/cpu'

module RHDL
  module Examples
    module RISCV
      class VerilogRunner
        SIGNAL_WIDTHS = {
          'clk' => 1,
          'rst' => 1,
          'irq_software' => 1,
          'irq_timer' => 1,
          'irq_external' => 1,
          'inst_data' => 32,
          'data_rdata' => 32,
          'debug_reg_addr' => 5,
          'inst_ptw_pte0' => 32,
          'inst_ptw_pte1' => 32,
          'data_ptw_pte0' => 32,
          'data_ptw_pte1' => 32,
          'inst_addr' => 32,
          'inst_ptw_addr0' => 32,
          'inst_ptw_addr1' => 32,
          'data_addr' => 32,
          'data_wdata' => 32,
          'data_we' => 1,
          'data_re' => 1,
          'data_funct3' => 3,
          'data_ptw_addr0' => 32,
          'data_ptw_addr1' => 32,
          'debug_pc' => 32,
          'debug_inst' => 32,
          'debug_x1' => 32,
          'debug_x2' => 32,
          'debug_x10' => 32,
          'debug_x11' => 32,
          'debug_reg_data' => 32
        }.freeze

        attr_reader :clock_count

        def initialize(backend_sym:, simulator_type_sym:, mem_size:)
          @backend = backend_sym
          @simulator_type_sym = simulator_type_sym
          @mem_size = mem_size

          check_tools_available!

          puts "Initializing RISC-V #{@backend.to_s.capitalize} simulation..."
          start_time = Time.now

          # Lock the export and cache check as well as compilation so a
          # second worker cannot remove a library the first just built.
          FileUtils.mkdir_p(build_dir)
          File.open(File.join(build_dir, '.build.lock'), 'w') do |lock|
            lock.flock(File::LOCK_EX)
            build_simulation
          end
          load_shared_library

          elapsed = Time.now - start_time
          puts "  #{@backend.to_s.capitalize} simulation built in #{elapsed.round(2)}s"

          @clock_count = 0
          @debug_reg_addr = 0

          @inst_mem = Memory.new('imem', size: mem_size)
          @data_mem = Memory.new('dmem', size: mem_size)
          @virtio_disk = nil
          @synced = false

          reset!
        end

        def sim
          @sim
        end

        def native?
          true
        end

        def simulator_type
          @simulator_type_sym
        end

        def backend
          @backend
        end

        def reset!
          @clock_count = 0
          @debug_reg_addr = 0
          @synced = false
          @sim.reset
        end

        def run_cycles(n)
          ensure_synced!
          result = @sim.runner_run_cycles(n)
          @clock_count += (result && result[:cycles_run]) || n
        end

        def read_reg(index)
          idx = index & 0x1F
          return 0 if idx == 0

          old_addr = @debug_reg_addr
          @debug_reg_addr = idx
          poke_cpu(:debug_reg_addr, @debug_reg_addr)
          eval_cpu
          value = peek_cpu(:debug_reg_data) & 0xFFFF_FFFF
          @debug_reg_addr = old_addr
          poke_cpu(:debug_reg_addr, @debug_reg_addr)
          value
        end

        def write_reg(_index, _value)
          raise NotImplementedError, "#{self.class.name} does not support direct register writes"
        end

        def read_pc
          peek_cpu(:debug_pc) & 0xFFFF_FFFF
        end

        def write_pc(value)
          v = value.to_i & 0xFFFF_FFFF
          v -= 0x1_0000_0000 if v > 0x7FFF_FFFF
          if @sim_write_pc_fn
            @sim_write_pc_fn.call(@sim.raw_context, v)
            eval_cpu
          elsif @sim.runner_set_reset_vector(v)
            reset!
          else
            raise NotImplementedError, "#{self.class.name} cannot write the PC on this runtime"
          end
        end

        def load_program(program, start_addr = 0)
          @inst_mem.load_program(program, start_addr)
          # Keep instruction/data views coherent for unified-memory software
          # images (xv6 kernel, Linux), matching IR runner ROM load behavior.
          @data_mem.load_program(program, start_addr)
          @synced = false
        end

        def load_data(data, start_addr = 0)
          @data_mem.load_program(data, start_addr)
          @synced = false
        end

        def read_inst_word(addr)
          ensure_synced!
          a = addr.to_i & 0xFFFF_FFFF
          bytes = @sim.runner_read_rom(a, 4)
          return @inst_mem.read_word(addr) if bytes.empty?

          little_endian_word(bytes)
        end

        def read_data_word(addr)
          ensure_synced!
          a = addr.to_i & 0xFFFF_FFFF
          bytes = @sim.runner_read_memory(a, 4, mapped: false)
          return @data_mem.read_word(addr) if bytes.empty?

          little_endian_word(bytes)
        end

        def write_data_word(addr, value)
          @data_mem.write_word(addr, value)
          @synced = false
        end

        def set_interrupts(software: nil, timer: nil, external: nil)
          # Managed by C++ batched loop via CLINT
        end

        def set_plic_sources(source1: nil, source10: nil)
          # Managed by C++ batched loop
        end

        def uart_receive_byte(byte)
          uart_receive_bytes([byte & 0xFF])
        end

        def uart_receive_bytes(bytes)
          @sim.runner_riscv_uart_receive_bytes(bytes)
        end

        def uart_receive_text(text)
          uart_receive_bytes(text.to_s.b.bytes)
        end

        def uart_tx_bytes
          @sim.runner_riscv_uart_tx_bytes
        end

        def clear_uart_tx_bytes
          @sim.runner_riscv_clear_uart_tx_bytes
        end

        def load_virtio_disk(bytes, offset: 0)
          @sim.runner_load_disk(bytes.is_a?(String) ? bytes.b : Array(bytes).pack('C*'), offset.to_i)
        end

        def read_virtio_disk_byte(offset)
          @sim.runner_read_disk(offset.to_i, 1).first.to_i & 0xFF
        end

        def current_inst
          peek_cpu(:debug_inst) & 0xFFFF_FFFF
        end

        def state
          {
            pc: read_pc,
            x1: read_reg(1),
            x2: read_reg(2),
            x10: read_reg(10),
            x11: read_reg(11),
            inst: current_inst,
            cycles: @clock_count
          }
        end

        private

        # ---- Subclass hooks ----

        def check_tools_available!
          raise NotImplementedError
        end

        def build_simulation
          raise NotImplementedError
        end

        def build_dir
          raise NotImplementedError
        end

        # Path to the compiled shared library (.so)
        def lib_path
          @lib_path
        end

        # ---- FFI ----

        def load_shared_library
          @sim = RHDL::Sim::Native::Verilog::Verilator::Runtime.open(
            lib_path: @lib_path,
            config: runtime_config,
            signal_widths_by_name: SIGNAL_WIDTHS,
            signal_widths_by_idx: SIGNAL_WIDTHS.values,
            backend_label: 'RISC-V Verilator'
          )
          ensure_runner_abi!(@sim, expected_kind: :riscv, backend_label: 'RISC-V Verilator')
          @sim_write_pc_fn = @sim.bind_optional_function(
            'sim_write_pc',
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT],
            Fiddle::TYPE_VOID
          )
        end

        def poke_cpu(name, value)
          v = value.to_i & 0xFFFF_FFFF
          v -= 0x1_0000_0000 if v > 0x7FFF_FFFF
          @sim.poke(name.to_s, v)
        end

        def peek_cpu(name)
          @sim.peek(name.to_s) & 0xFFFF_FFFF
        end

        def eval_cpu
          @sim.evaluate
        end

        def ensure_runner_abi!(sim, expected_kind:, backend_label:)
          unless sim.runner_supported?
            sim.close
            raise RuntimeError, "#{backend_label} shared library does not expose runner ABI"
          end

          actual_kind = sim.runner_kind
          return if actual_kind == expected_kind

          sim.close
          raise RuntimeError, "#{backend_label} shared library exposes runner kind #{actual_kind.inspect}, expected #{expected_kind.inspect}"
        end

        # ---- Memory sync ----

        def ensure_synced!
          return if @synced

          sync_mem_to_native(@inst_mem, 0) # MEM_TYPE_INST
          sync_mem_to_native(@data_mem, 1) # MEM_TYPE_DATA
          @synced = true
        end

        def sync_mem_to_native(mem, mem_type)
          backing = mem.instance_variable_get(:@mem)
          if backing.is_a?(Hash)
            return if backing.empty?

            min_addr = backing.keys.min
            max_addr = backing.keys.max
            length = max_addr - min_addr + 1
            buf = "\0".b * length
            backing.each { |addr, byte| buf.setbyte(addr - min_addr, byte) }
            sync_runtime_memory(mem_type, buf, min_addr)
          else
            buf = backing.pack('C*')
            sync_runtime_memory(mem_type, buf, 0)
          end
        end

        def sync_runtime_memory(mem_type, payload, base_addr)
          if mem_type == 0
            @sim.runner_load_rom(payload, base_addr)
          else
            @sim.runner_load_memory(payload, base_addr, false)
          end
        end

        def little_endian_word(bytes)
          Array(bytes).first(4).each_with_index.reduce(0) do |acc, (byte, idx)|
            acc | ((byte.to_i & 0xFF) << (idx * 8))
          end
        end

        def runtime_config
          { 'mem_size' => @mem_size }
        end

        # ---- Utilities ----

        def command_available?(cmd)
          ENV['PATH'].split(File::PATH_SEPARATOR).any? do |path|
            File.executable?(File.join(path, cmd))
          end
        end

        def write_file_if_changed(path, content)
          return false if File.exist?(path) && File.read(path) == content

          File.write(path, content)
          true
        end

        # ---- C++ code generation helpers ----


        # C++ FFI function signatures for sim_poke / sim_peek (signal name dispatch).
        # Returns the poke and peek function bodies as a pair of strings.
        # Subclasses provide DUT macros that map signal names to DUT accesses.
        def sim_poke_peek_dispatch
          poke = <<~'CODE'
            void sim_poke(void* sim, const char* name, unsigned int value) {
                SimContext* ctx = CTX_CAST(sim);
                if      (!strcmp(name, "clk"))             DUT_CLK_POKE(ctx, value);
                else if (!strcmp(name, "rst"))             DUT_RST_POKE(ctx, value);
                else if (!strcmp(name, "irq_software"))    DUT_IRQ_SOFTWARE_POKE(ctx, value);
                else if (!strcmp(name, "irq_timer"))       DUT_IRQ_TIMER_POKE(ctx, value);
                else if (!strcmp(name, "irq_external"))    DUT_IRQ_EXTERNAL_POKE(ctx, value);
                else if (!strcmp(name, "inst_data"))       DUT_INST_DATA_POKE(ctx, value);
                else if (!strcmp(name, "data_rdata"))      DUT_DATA_RDATA_POKE(ctx, value);
                else if (!strcmp(name, "debug_reg_addr"))  DUT_DEBUG_REG_ADDR_POKE(ctx, value);
                else if (!strcmp(name, "inst_ptw_pte0"))   DUT_INST_PTW_PTE0_POKE(ctx, value);
                else if (!strcmp(name, "inst_ptw_pte1"))   DUT_INST_PTW_PTE1_POKE(ctx, value);
                else if (!strcmp(name, "data_ptw_pte0"))   DUT_DATA_PTW_PTE0_POKE(ctx, value);
                else if (!strcmp(name, "data_ptw_pte1"))   DUT_DATA_PTW_PTE1_POKE(ctx, value);
            }
          CODE

          peek = <<~'CODE'
            unsigned int sim_peek(void* sim, const char* name) {
                SimContext* ctx = CTX_CAST(sim);
                if      (!strcmp(name, "inst_addr"))       return DUT_INST_ADDR_PEEK(ctx);
                else if (!strcmp(name, "inst_ptw_addr0"))  return DUT_INST_PTW_ADDR0_PEEK(ctx);
                else if (!strcmp(name, "inst_ptw_addr1"))  return DUT_INST_PTW_ADDR1_PEEK(ctx);
                else if (!strcmp(name, "data_addr"))       return DUT_DATA_ADDR_PEEK(ctx);
                else if (!strcmp(name, "data_wdata"))      return DUT_DATA_WDATA_PEEK(ctx);
                else if (!strcmp(name, "data_we"))         return DUT_DATA_WE_PEEK(ctx);
                else if (!strcmp(name, "data_re"))         return DUT_DATA_RE_PEEK(ctx);
                else if (!strcmp(name, "data_funct3"))     return DUT_DATA_FUNCT3_PEEK(ctx);
                else if (!strcmp(name, "data_ptw_addr0"))  return DUT_DATA_PTW_ADDR0_PEEK(ctx);
                else if (!strcmp(name, "data_ptw_addr1"))  return DUT_DATA_PTW_ADDR1_PEEK(ctx);
                else if (!strcmp(name, "debug_pc"))        return DUT_DEBUG_PC_PEEK(ctx);
                else if (!strcmp(name, "debug_inst"))      return DUT_DEBUG_INST_PEEK(ctx);
                else if (!strcmp(name, "debug_x1"))        return DUT_DEBUG_X1_PEEK(ctx);
                else if (!strcmp(name, "debug_x2"))        return DUT_DEBUG_X2_PEEK(ctx);
                else if (!strcmp(name, "debug_x10"))       return DUT_DEBUG_X10_PEEK(ctx);
                else if (!strcmp(name, "debug_x11"))       return DUT_DEBUG_X11_PEEK(ctx);
                else if (!strcmp(name, "debug_reg_data"))  return DUT_DEBUG_REG_DATA_PEEK(ctx);
                return 0;
            }
          CODE
          [poke, peek]
        end
        BUILD_BASE = File.expand_path('../../.hdl_build', __dir__)
        alias_method :initialize_backend_runner, :initialize

        def initialize(mem_size: Memory::DEFAULT_SIZE, threads: 1)
          @threads = RHDL::Codegen::Verilog::VerilogSimulator.normalize_threads(threads)
          initialize_backend_runner(backend_sym: :verilator, simulator_type_sym: :hdl_verilator, mem_size: mem_size)
        end

        private :initialize_backend_runner

        private

        def check_tools_available!
          raise LoadError, 'verilator not found in PATH' unless command_available?('verilator')
        end

        def build_dir
          @build_dir ||= File.join(BUILD_BASE, 'verilator')
        end

        def build_simulation
          verilog_dir = File.join(build_dir, 'verilog')
          obj_dir = File.join(build_dir, 'obj_dir')
          FileUtils.mkdir_p(verilog_dir)
          FileUtils.mkdir_p(obj_dir)

          verilog_file = File.join(verilog_dir, 'riscv_cpu.v')
          wrapper_file = File.join(verilog_dir, 'sim_wrapper.cpp')
          header_file = File.join(verilog_dir, 'sim_wrapper.h')

          # Compare the complete hierarchy so child and exporter changes also rebuild.
          write_file_if_changed(verilog_file, CPU.to_verilog_hierarchy)
          write_verilator_wrapper(wrapper_file, header_file)

          @verilog_simulator = RHDL::Codegen::Verilog::VerilogSimulator.new(
            backend: :verilator,
            build_dir: build_dir,
            library_basename: 'riscv_sim',
            top_module: 'riscv_cpu',
            verilator_prefix: 'Vriscv',
            extra_verilator_flags: %w[--public-flat-rw],
            x_assign: '0',
            x_initial: '0',
            threads: @threads
          )

          lib_file = @verilog_simulator.shared_library_path
          needs_build = !File.exist?(lib_file) ||
                        File.mtime(verilog_file) > File.mtime(lib_file) ||
                        File.mtime(wrapper_file) > File.mtime(lib_file) ||
                        File.mtime(__FILE__) > File.mtime(lib_file)

          if needs_build
            puts '  Compiling with Verilator...'
            @verilog_simulator.compile_backend(
              verilog_file: verilog_file,
              wrapper_file: wrapper_file,
              log_file: verilator_build_log
            )
          end

          @lib_path = lib_file
        end

        def verilator_build_log
          return File.join(build_dir, 'build.log') if @threads == 1

          File.join(build_dir, "build_threads#{@threads}.log")
        end

        def write_verilator_wrapper(cpp_file, header_file)
          header = <<~H
            #ifndef SIM_WRAPPER_H
            #define SIM_WRAPPER_H
            #ifdef __cplusplus
            extern "C" {
            #endif
            void* sim_create(const char* json, size_t json_len, unsigned int sub_cycles, char** err_out);
            void sim_destroy(void* sim);
            void sim_free_error(char* error);
            void sim_reset(void* sim);
            void sim_eval(void* sim);
            void sim_poke(void* sim, const char* name, unsigned int value);
            unsigned int sim_peek(void* sim, const char* name);
            void sim_write_pc(void* sim, unsigned int value);
            void sim_load_mem(void* sim, int mem_type, const unsigned char* data, unsigned int size, unsigned int base_addr);
            unsigned int sim_read_mem_word(void* sim, int mem_type, unsigned int addr);
            void sim_run_cycles(void* sim, unsigned int n_cycles);
            void sim_uart_rx_push(void* sim, const unsigned char* data, unsigned int len);
            unsigned int sim_uart_tx_len(void* sim);
            unsigned int sim_uart_tx_copy(void* sim, unsigned char* out, unsigned int max_len);
            void sim_uart_tx_clear(void* sim);
            unsigned int sim_disk_load(void* sim, const unsigned char* data, unsigned int size, unsigned int base_addr);
            unsigned int sim_disk_read_byte(void* sim, unsigned int offset);
            #ifdef __cplusplus
            }
            #endif
            #endif
          H

          cpp = <<~CPP
            #include "Vriscv.h"
            #include "Vriscv___024root.h"
            #include "verilated.h"
            #include "sim_wrapper.h"
            #include <cstring>
            #include <cstdlib>
            #include <cstdio>
            #include <type_traits>

            double sc_time_stamp() { return 0; }

            #{File.read(File.join(__dir__, 'hdl_memory.h'))}

            struct SimContext {
                Vriscv* dut;
                MemState mem;
                uint32_t reset_vector = 0;
            };

            // Verilator DUT port access macros (lvalue-capable via struct members)
            #define CTX(c) (static_cast<SimContext*>(c))
            #define DUT_CLK(c)                (CTX(c)->dut->clk)
            #define DUT_RST(c)                (CTX(c)->dut->rst)
            #define DUT_IRQ_SOFTWARE(c)       (CTX(c)->dut->irq_software)
            #define DUT_IRQ_TIMER(c)          (CTX(c)->dut->irq_timer)
            #define DUT_IRQ_EXTERNAL(c)       (CTX(c)->dut->irq_external)
            #define DUT_INST_DATA(c)          (CTX(c)->dut->inst_data)
            #define DUT_DATA_RDATA(c)         (CTX(c)->dut->data_rdata)
            #define DUT_DEBUG_REG_ADDR(c)     (CTX(c)->dut->debug_reg_addr)
            #define DUT_INST_PTW_PTE0(c)      (CTX(c)->dut->inst_ptw_pte0)
            #define DUT_INST_PTW_PTE1(c)      (CTX(c)->dut->inst_ptw_pte1)
            #define DUT_DATA_PTW_PTE0(c)      (CTX(c)->dut->data_ptw_pte0)
            #define DUT_DATA_PTW_PTE1(c)      (CTX(c)->dut->data_ptw_pte1)
            #define DUT_INST_ADDR(c)          (CTX(c)->dut->inst_addr)
            #define DUT_INST_PTW_ADDR0(c)     (CTX(c)->dut->inst_ptw_addr0)
            #define DUT_INST_PTW_ADDR1(c)     (CTX(c)->dut->inst_ptw_addr1)
            #define DUT_DATA_ADDR(c)          (CTX(c)->dut->data_addr)
            #define DUT_DATA_WDATA(c)         (CTX(c)->dut->data_wdata)
            #define DUT_DATA_WE(c)            (CTX(c)->dut->data_we)
            #define DUT_DATA_RE(c)            (CTX(c)->dut->data_re)
            #define DUT_DATA_FUNCT3(c)        (CTX(c)->dut->data_funct3)
            #define DUT_DATA_PTW_ADDR0(c)     (CTX(c)->dut->data_ptw_addr0)
            #define DUT_DATA_PTW_ADDR1(c)     (CTX(c)->dut->data_ptw_addr1)
            #define DUT_DEBUG_PC(c)           (CTX(c)->dut->debug_pc)
            #define DUT_EVAL(c)               (CTX(c)->dut->eval())

            #{File.read(File.join(__dir__, 'hdl_cycles.h'))}

            static inline void set_pc_register(SimContext* ctx, unsigned int value) {
                ctx->dut->rootp->riscv_cpu__DOT__pc_reg__DOT__pc_q = value;
            }

            static unsigned int parse_mem_size_config(const char* json, size_t json_len, unsigned int default_mem_size) {
                if (!json || json_len == 0) return default_mem_size;
                const char* key = "\\\"mem_size\\\"";
                const char* match = std::strstr(json, key);
                if (!match) return default_mem_size;
                match += std::strlen(key);
                while (*match == ' ' || *match == '\\t' || *match == '\\n' || *match == '\\r' || *match == ':') match++;
                char* end_ptr = nullptr;
                unsigned long value = std::strtoul(match, &end_ptr, 10);
                if (end_ptr == match || value == 0ul) return default_mem_size;
                return static_cast<unsigned int>(value & 0xFFFF'FFFFu);
            }

            enum {
                SIM_CAP_SIGNAL_INDEX = 1u << 0,
                SIM_CAP_FORCED_CLOCK = 1u << 1,
                SIM_CAP_TRACE = 1u << 2,
                SIM_CAP_TRACE_STREAMING = 1u << 3,
                SIM_CAP_COMPILE = 1u << 4,
                SIM_CAP_GENERATED_CODE = 1u << 5,
                SIM_CAP_RUNNER = 1u << 6
            };

            enum {
                SIM_SIGNAL_HAS = 0u,
                SIM_SIGNAL_GET_INDEX = 1u,
                SIM_SIGNAL_PEEK = 2u,
                SIM_SIGNAL_POKE = 3u,
                SIM_SIGNAL_PEEK_INDEX = 4u,
                SIM_SIGNAL_POKE_INDEX = 5u
            };

            enum {
                SIM_EXEC_EVALUATE = 0u,
                SIM_EXEC_TICK = 1u,
                SIM_EXEC_TICK_FORCED = 2u,
                SIM_EXEC_SET_PREV_CLOCK = 3u,
                SIM_EXEC_GET_CLOCK_LIST_IDX = 4u,
                SIM_EXEC_RESET = 5u,
                SIM_EXEC_RUN_TICKS = 6u,
                SIM_EXEC_SIGNAL_COUNT = 7u,
                SIM_EXEC_REG_COUNT = 8u,
                SIM_EXEC_COMPILE = 9u,
                SIM_EXEC_IS_COMPILED = 10u
            };

            enum {
                SIM_TRACE_START = 0u,
                SIM_TRACE_START_STREAMING = 1u,
                SIM_TRACE_STOP = 2u,
                SIM_TRACE_ENABLED = 3u,
                SIM_TRACE_CAPTURE = 4u,
                SIM_TRACE_ADD_SIGNAL = 5u,
                SIM_TRACE_ADD_SIGNALS_MATCHING = 6u,
                SIM_TRACE_ALL_SIGNALS = 7u,
                SIM_TRACE_CLEAR_SIGNALS = 8u,
                SIM_TRACE_CLEAR = 9u,
                SIM_TRACE_CHANGE_COUNT = 10u,
                SIM_TRACE_SIGNAL_COUNT = 11u,
                SIM_TRACE_SET_TIMESCALE = 12u,
                SIM_TRACE_SET_MODULE_NAME = 13u,
                SIM_TRACE_SAVE_VCD = 14u
            };

            enum {
                SIM_BLOB_INPUT_NAMES = 0u,
                SIM_BLOB_OUTPUT_NAMES = 1u,
                SIM_BLOB_TRACE_TO_VCD = 2u,
                SIM_BLOB_TRACE_TAKE_LIVE_VCD = 3u,
                SIM_BLOB_GENERATED_CODE = 4u,
                SIM_BLOB_SPARC64_WISHBONE_TRACE = 5u,
                SIM_BLOB_SPARC64_UNMAPPED_ACCESSES = 6u
            };

            enum {
                RUNNER_KIND_NONE = 0,
                RUNNER_KIND_APPLE2 = 1,
                RUNNER_KIND_MOS6502 = 2,
                RUNNER_KIND_GAMEBOY = 3,
                RUNNER_KIND_CPU8BIT = 4,
                RUNNER_KIND_RISCV = 5
            };

            enum {
                RUNNER_MEM_OP_LOAD = 0u,
                RUNNER_MEM_OP_READ = 1u,
                RUNNER_MEM_OP_WRITE = 2u
            };

            enum {
                RUNNER_MEM_SPACE_MAIN = 0u,
                RUNNER_MEM_SPACE_ROM = 1u,
                RUNNER_MEM_SPACE_DISK = 7u,
                RUNNER_MEM_SPACE_UART_TX = 8u,
                RUNNER_MEM_SPACE_UART_RX = 9u
            };

            enum {
                RUNNER_MEM_FLAG_MAPPED = 1u
            };

            enum {
                RUNNER_RUN_MODE_BASIC = 0u
            };

            enum {
                RUNNER_CONTROL_SET_RESET_VECTOR = 0u,
                RUNNER_CONTROL_RESET_SPEAKER_TOGGLES = 1u,
                RUNNER_CONTROL_RESET_LCD = 2u,
                RUNNER_CONTROL_RISCV_SET_IRQS = 3u,
                RUNNER_CONTROL_RISCV_SET_PLIC_SOURCES = 4u,
                RUNNER_CONTROL_RISCV_UART_PUSH_RX = 5u,
                RUNNER_CONTROL_RISCV_CLEAR_UART_TX = 6u
            };

            enum {
                RUNNER_PROBE_KIND = 0u,
                RUNNER_PROBE_IS_MODE = 1u,
                RUNNER_PROBE_SIGNAL = 9u,
                RUNNER_PROBE_RISCV_UART_TX_LEN = 17u
            };

            struct RunnerCaps {
                int kind;
                unsigned int mem_spaces;
                unsigned int control_ops;
                unsigned int probe_ops;
            };

            struct RunnerRunResult {
                int text_dirty;
                int key_cleared;
                unsigned int cycles_run;
                unsigned int speaker_toggles;
                unsigned int frames_completed;
            };

            static const char* k_input_signal_names[] = {
                "clk", "rst", "irq_software", "irq_timer", "irq_external",
                "inst_data", "data_rdata", "debug_reg_addr",
                "inst_ptw_pte0", "inst_ptw_pte1", "data_ptw_pte0", "data_ptw_pte1"
            };

            static const char* k_output_signal_names[] = {
                "inst_addr", "inst_ptw_addr0", "inst_ptw_addr1",
                "data_addr", "data_wdata", "data_we", "data_re", "data_funct3",
                "data_ptw_addr0", "data_ptw_addr1",
                "debug_pc", "debug_inst", "debug_x1", "debug_x2", "debug_x10", "debug_x11", "debug_reg_data"
            };

            static const char k_input_names_csv[] =
                "clk,rst,irq_software,irq_timer,irq_external,inst_data,data_rdata,debug_reg_addr,"
                "inst_ptw_pte0,inst_ptw_pte1,data_ptw_pte0,data_ptw_pte1";

            static const char k_output_names_csv[] =
                "inst_addr,inst_ptw_addr0,inst_ptw_addr1,data_addr,data_wdata,data_we,data_re,data_funct3,"
                "data_ptw_addr0,data_ptw_addr1,debug_pc,debug_inst,debug_x1,debug_x2,debug_x10,debug_x11,debug_reg_data";

            static const unsigned int k_input_signal_count = static_cast<unsigned int>(sizeof(k_input_signal_names) / sizeof(k_input_signal_names[0]));
            static const unsigned int k_output_signal_count = static_cast<unsigned int>(sizeof(k_output_signal_names) / sizeof(k_output_signal_names[0]));

            static inline void write_out_u32(unsigned int* out, unsigned int value) {
                if (out) *out = value;
            }

            static inline void write_out_ulong(unsigned long* out, unsigned long value) {
                if (out) *out = value;
            }

            static inline size_t total_signal_count() {
                return static_cast<size_t>(k_input_signal_count + k_output_signal_count);
            }

            static inline const char* signal_name_from_index(unsigned int idx) {
                if (idx < k_input_signal_count) return k_input_signal_names[idx];
                idx -= k_input_signal_count;
                return idx < k_output_signal_count ? k_output_signal_names[idx] : nullptr;
            }

            static inline int signal_index_from_name(const char* name) {
                if (!name) return -1;
                for (unsigned int i = 0; i < k_input_signal_count; i++) {
                    if (!std::strcmp(name, k_input_signal_names[i])) return static_cast<int>(i);
                }
                for (unsigned int i = 0; i < k_output_signal_count; i++) {
                    if (!std::strcmp(name, k_output_signal_names[i])) {
                        return static_cast<int>(k_input_signal_count + i);
                    }
                }
                return -1;
            }

            static inline size_t copy_blob(unsigned char* out_ptr, size_t out_len, const char* text) {
                const size_t required = text ? std::strlen(text) : 0u;
                if (out_ptr && out_len && required) {
                    const size_t copy_len = required < out_len ? required : out_len;
                    std::memcpy(out_ptr, text, copy_len);
                }
                return required;
            }

            static inline unsigned int runner_main_resolve_offset(unsigned int offset, unsigned int flags) {
                if ((flags & RUNNER_MEM_FLAG_MAPPED) == 0u) {
                    return offset;
                }
                if (offset >= 0xC0000000u) {
                    return offset - 0x40000000u;
                }
                return offset;
            }

            static inline size_t read_mem_bytes(SimContext* ctx, int mem_type, unsigned int offset, unsigned char* out, size_t len) {
                const uint8_t* mem = mem_type == MEM_TYPE_INST ? ctx->mem.inst_mem : ctx->mem.data_mem;
                if (!mem || !out) return 0u;
                for (size_t i = 0; i < len; i++) {
                    out[i] = mem[(offset + static_cast<unsigned int>(i)) & ctx->mem.mem_mask];
                }
                return len;
            }

            static inline size_t read_uart_tx_bytes(SimContext* ctx, unsigned int offset, unsigned char* out, size_t len) {
                if (!out || offset >= ctx->mem.uart_tx_len) return 0u;
                const size_t available = ctx->mem.uart_tx_len - offset;
                const size_t copy_len = available < len ? available : len;
                std::memcpy(out, ctx->mem.uart_tx_bytes + offset, copy_len);
                return copy_len;
            }

            extern "C" {

            void* sim_create(const char* json, size_t json_len, unsigned int sub_cycles, char** err_out) {
                (void)sub_cycles;
                if (err_out) *err_out = nullptr;
                const char* empty_args[] = {""};
                Verilated::commandArgs(1, empty_args);
                SimContext* ctx = new SimContext();
                ctx->dut = new Vriscv();
                mem_init(&ctx->mem, parse_mem_size_config(json, json_len, #{Memory::DEFAULT_SIZE}));
                ctx->dut->clk = 0;
                ctx->dut->rst = 1;
                ctx->dut->irq_software = 0;
                ctx->dut->irq_timer = 0;
                ctx->dut->irq_external = 0;
                ctx->dut->inst_data = 0;
                ctx->dut->data_rdata = 0;
                ctx->dut->debug_reg_addr = 0;
                ctx->dut->inst_ptw_pte0 = 0;
                ctx->dut->inst_ptw_pte1 = 0;
                ctx->dut->data_ptw_pte0 = 0;
                ctx->dut->data_ptw_pte1 = 0;
                ctx->dut->eval();
                return ctx;
            }

            void sim_destroy(void* sim) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                mem_free(&ctx->mem);
                delete ctx->dut;
                delete ctx;
            }

            void sim_free_error(char* error) {
                if (error) {
                    std::free(error);
                }
            }

            void sim_reset(void* sim) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                ctx->dut->rst = 1;
                ctx->dut->clk = 0;
                ctx->dut->eval();
                ctx->dut->clk = 1;
                ctx->dut->eval();
                ctx->dut->clk = 0;
                ctx->dut->rst = 0;
                set_pc_register(ctx, ctx->reset_vector);
                ctx->dut->eval();
            }

            void sim_eval(void* sim) {
                static_cast<SimContext*>(sim)->dut->eval();
            }

            void sim_poke(void* sim, const char* name, unsigned int value) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                if      (!strcmp(name, "clk"))             ctx->dut->clk = value;
                else if (!strcmp(name, "rst"))             ctx->dut->rst = value;
                else if (!strcmp(name, "irq_software"))    ctx->dut->irq_software = value;
                else if (!strcmp(name, "irq_timer"))       ctx->dut->irq_timer = value;
                else if (!strcmp(name, "irq_external"))    ctx->dut->irq_external = value;
                else if (!strcmp(name, "inst_data"))       ctx->dut->inst_data = value;
                else if (!strcmp(name, "data_rdata"))      ctx->dut->data_rdata = value;
                else if (!strcmp(name, "debug_reg_addr"))  ctx->dut->debug_reg_addr = value;
                else if (!strcmp(name, "inst_ptw_pte0"))   ctx->dut->inst_ptw_pte0 = value;
                else if (!strcmp(name, "inst_ptw_pte1"))   ctx->dut->inst_ptw_pte1 = value;
                else if (!strcmp(name, "data_ptw_pte0"))   ctx->dut->data_ptw_pte0 = value;
                else if (!strcmp(name, "data_ptw_pte1"))   ctx->dut->data_ptw_pte1 = value;
            }

            unsigned int sim_peek(void* sim, const char* name) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                if      (!strcmp(name, "inst_addr"))       return ctx->dut->inst_addr;
                else if (!strcmp(name, "inst_ptw_addr0"))  return ctx->dut->inst_ptw_addr0;
                else if (!strcmp(name, "inst_ptw_addr1"))  return ctx->dut->inst_ptw_addr1;
                else if (!strcmp(name, "data_addr"))       return ctx->dut->data_addr;
                else if (!strcmp(name, "data_wdata"))      return ctx->dut->data_wdata;
                else if (!strcmp(name, "data_we"))         return ctx->dut->data_we;
                else if (!strcmp(name, "data_re"))         return ctx->dut->data_re;
                else if (!strcmp(name, "data_funct3"))     return ctx->dut->data_funct3;
                else if (!strcmp(name, "data_ptw_addr0"))  return ctx->dut->data_ptw_addr0;
                else if (!strcmp(name, "data_ptw_addr1"))  return ctx->dut->data_ptw_addr1;
                else if (!strcmp(name, "debug_pc"))        return ctx->dut->debug_pc;
                else if (!strcmp(name, "debug_inst"))      return ctx->dut->debug_inst;
                else if (!strcmp(name, "debug_x1"))        return ctx->dut->debug_x1;
                else if (!strcmp(name, "debug_x2"))        return ctx->dut->debug_x2;
                else if (!strcmp(name, "debug_x10"))       return ctx->dut->debug_x10;
                else if (!strcmp(name, "debug_x11"))       return ctx->dut->debug_x11;
                else if (!strcmp(name, "debug_reg_data"))  return ctx->dut->debug_reg_data;
                return 0;
            }

            void sim_write_pc(void* sim, unsigned int value) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                set_pc_register(ctx, value);
                ctx->dut->eval();
            }

            void sim_load_mem(void* sim, int mem_type, const unsigned char* data, unsigned int size, unsigned int base_addr) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                load_mem(&ctx->mem, mem_type, data, size, base_addr);
            }

            unsigned int sim_read_mem_word(void* sim, int mem_type, unsigned int addr) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                const uint8_t* mem = mem_type == MEM_TYPE_INST ? ctx->mem.inst_mem : ctx->mem.data_mem;
                return read_word_le(mem, ctx->mem.mem_mask, addr);
            }

            void sim_run_cycles(void* sim, unsigned int n_cycles) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                run_cycles_impl(ctx, &ctx->mem, n_cycles);
            }

            void sim_uart_rx_push(void* sim, const unsigned char* data, unsigned int len) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                uart_rx_queue_push_bytes(&ctx->mem, data, len);
            }

            unsigned int sim_uart_tx_len(void* sim) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                return uart_tx_len(&ctx->mem);
            }

            unsigned int sim_uart_tx_copy(void* sim, unsigned char* out, unsigned int max_len) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                return uart_tx_copy(&ctx->mem, out, max_len);
            }

            void sim_uart_tx_clear(void* sim) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                uart_tx_clear(&ctx->mem);
            }

            unsigned int sim_disk_load(void* sim, const unsigned char* data, unsigned int size, unsigned int base_addr) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                return (unsigned int)disk_load(&ctx->mem, data, size, base_addr);
            }

            unsigned int sim_disk_read_byte(void* sim, unsigned int offset) {
                SimContext* ctx = static_cast<SimContext*>(sim);
                return (unsigned int)disk_read_byte(&ctx->mem, offset);
            }

            int sim_get_caps(void* sim, unsigned int* caps_out) {
                (void)sim;
                write_out_u32(caps_out, SIM_CAP_SIGNAL_INDEX | SIM_CAP_RUNNER);
                return 1;
            }

            int sim_signal(void* sim, unsigned int op, const char* name, unsigned int idx, unsigned long value, unsigned long* out_value) {
                int resolved_idx = -1;
                const char* resolved_name = nullptr;
                if (name && name[0]) {
                    resolved_idx = signal_index_from_name(name);
                    resolved_name = name;
                } else {
                    resolved_name = signal_name_from_index(idx);
                    resolved_idx = resolved_name ? static_cast<int>(idx) : -1;
                }

                switch (op) {
                case SIM_SIGNAL_HAS:
                    write_out_ulong(out_value, resolved_idx >= 0 ? 1ul : 0ul);
                    return resolved_idx >= 0 ? 1 : 0;
                case SIM_SIGNAL_GET_INDEX:
                    if (resolved_idx < 0) {
                        write_out_ulong(out_value, 0ul);
                        return 0;
                    }
                    write_out_ulong(out_value, static_cast<unsigned long>(resolved_idx));
                    return 1;
                case SIM_SIGNAL_PEEK:
                case SIM_SIGNAL_PEEK_INDEX:
                    if (resolved_idx < 0 || !resolved_name) {
                        write_out_ulong(out_value, 0ul);
                        return 0;
                    }
                    write_out_ulong(out_value, static_cast<unsigned long>(sim_peek(sim, resolved_name)));
                    return 1;
                case SIM_SIGNAL_POKE:
                case SIM_SIGNAL_POKE_INDEX:
                    if (resolved_idx < 0 || !resolved_name) {
                        write_out_ulong(out_value, 0ul);
                        return 0;
                    }
                    sim_poke(sim, resolved_name, static_cast<unsigned int>(value));
                    write_out_ulong(out_value, 1ul);
                    return 1;
                default:
                    write_out_ulong(out_value, 0ul);
                    return 0;
                }
            }

            int sim_exec(void* sim, unsigned int op, unsigned long arg0, unsigned long arg1, unsigned long* out_value, char** err_out) {
                (void)arg1;
                if (err_out) *err_out = nullptr;
                switch (op) {
                case SIM_EXEC_EVALUATE:
                    sim_eval(sim);
                    write_out_ulong(out_value, 0ul);
                    return 1;
                case SIM_EXEC_TICK:
                    sim_run_cycles(sim, 1u);
                    write_out_ulong(out_value, 0ul);
                    return 1;
                case SIM_EXEC_RESET:
                    sim_reset(sim);
                    write_out_ulong(out_value, 0ul);
                    return 1;
                case SIM_EXEC_RUN_TICKS:
                    sim_run_cycles(sim, static_cast<unsigned int>(arg0));
                    write_out_ulong(out_value, 0ul);
                    return 1;
                case SIM_EXEC_SIGNAL_COUNT:
                    write_out_ulong(out_value, static_cast<unsigned long>(total_signal_count()));
                    return 1;
                case SIM_EXEC_REG_COUNT:
                    write_out_ulong(out_value, 0ul);
                    return 1;
                default:
                    write_out_ulong(out_value, 0ul);
                    return 0;
                }
            }

            int sim_trace(void* sim, unsigned int op, const char* str_arg, unsigned long* out_value) {
                (void)sim;
                (void)str_arg;
                if (op == SIM_TRACE_ENABLED) {
                    write_out_ulong(out_value, 0ul);
                    return 1;
                }
                write_out_ulong(out_value, 0ul);
                return 0;
            }

            size_t sim_blob(void* sim, unsigned int op, unsigned char* out_ptr, size_t out_len) {
                (void)sim;
                switch (op) {
                case SIM_BLOB_INPUT_NAMES:
                    return copy_blob(out_ptr, out_len, k_input_names_csv);
                case SIM_BLOB_OUTPUT_NAMES:
                    return copy_blob(out_ptr, out_len, k_output_names_csv);
                default:
                    return 0u;
                }
            }

            int runner_get_caps(void* sim, RunnerCaps* caps_out) {
                (void)sim;
                if (!caps_out) return 0;
                caps_out->kind = RUNNER_KIND_RISCV;
                caps_out->mem_spaces =
                    (1u << RUNNER_MEM_SPACE_MAIN) |
                    (1u << RUNNER_MEM_SPACE_ROM) |
                    (1u << RUNNER_MEM_SPACE_DISK) |
                    (1u << RUNNER_MEM_SPACE_UART_TX) |
                    (1u << RUNNER_MEM_SPACE_UART_RX);
                caps_out->control_ops =
                    (1u << RUNNER_CONTROL_SET_RESET_VECTOR) |
                    (1u << RUNNER_CONTROL_RISCV_CLEAR_UART_TX);
                caps_out->probe_ops =
                    (1u << RUNNER_PROBE_KIND) |
                    (1u << RUNNER_PROBE_IS_MODE) |
                    (1u << RUNNER_PROBE_SIGNAL) |
                    (1u << RUNNER_PROBE_RISCV_UART_TX_LEN);
                return 1;
            }

            size_t runner_mem(void* sim, unsigned int op, unsigned int space, size_t offset, unsigned char* ptr, size_t len, unsigned int flags) {
                if (!sim || !ptr || len == 0u) return 0u;
                if (op == RUNNER_MEM_OP_LOAD) {
                    if (space == RUNNER_MEM_SPACE_MAIN) {
                        sim_load_mem(sim, MEM_TYPE_DATA, ptr, static_cast<unsigned int>(len), static_cast<unsigned int>(offset));
                        return len;
                    }
                    if (space == RUNNER_MEM_SPACE_ROM) {
                        // Kernel images contain data as well as instructions.
                        sim_load_mem(sim, MEM_TYPE_INST, ptr, static_cast<unsigned int>(len), static_cast<unsigned int>(offset));
                        sim_load_mem(sim, MEM_TYPE_DATA, ptr, static_cast<unsigned int>(len), static_cast<unsigned int>(offset));
                        return len;
                    }
                    if (space == RUNNER_MEM_SPACE_DISK) {
                        return static_cast<size_t>(sim_disk_load(sim, ptr, static_cast<unsigned int>(len), static_cast<unsigned int>(offset)));
                    }
                    return 0u;
                }
                if (op == RUNNER_MEM_OP_READ) {
                    SimContext* ctx = static_cast<SimContext*>(sim);
                    if (space == RUNNER_MEM_SPACE_MAIN) {
                        return read_mem_bytes(ctx, MEM_TYPE_DATA, runner_main_resolve_offset(static_cast<unsigned int>(offset), flags), ptr, len);
                    }
                    if (space == RUNNER_MEM_SPACE_ROM) {
                        return read_mem_bytes(ctx, MEM_TYPE_INST, static_cast<unsigned int>(offset), ptr, len);
                    }
                    if (space == RUNNER_MEM_SPACE_UART_TX) {
                        return read_uart_tx_bytes(ctx, static_cast<unsigned int>(offset), ptr, len);
                    }
                    if (space == RUNNER_MEM_SPACE_DISK) {
                        size_t copied = 0u;
                        for (; copied < len; copied++) {
                            ptr[copied] = static_cast<unsigned char>(sim_disk_read_byte(sim, static_cast<unsigned int>(offset + copied)) & 0xFFu);
                        }
                        return copied;
                    }
                    return 0u;
                }
                if (op == RUNNER_MEM_OP_WRITE) {
                    if (space == RUNNER_MEM_SPACE_UART_RX) {
                        sim_uart_rx_push(sim, ptr, static_cast<unsigned int>(len));
                        return len;
                    }
                    if (space == RUNNER_MEM_SPACE_MAIN) {
                        sim_load_mem(sim, MEM_TYPE_DATA, ptr, static_cast<unsigned int>(len), runner_main_resolve_offset(static_cast<unsigned int>(offset), flags));
                        return len;
                    }
                    return 0u;
                }
                return 0u;
            }

            int runner_run(void* sim, unsigned int cycles, unsigned char key_data, int key_ready, unsigned int mode, RunnerRunResult* result_out) {
                (void)mode;
                if (!sim) return 0;
                if (key_ready) {
                    unsigned char key = static_cast<unsigned char>(key_data & 0xFFu);
                    sim_uart_rx_push(sim, &key, 1u);
                }
                sim_run_cycles(sim, cycles);
                if (result_out) {
                    result_out->text_dirty = 0;
                    result_out->key_cleared = key_ready ? 1 : 0;
                    result_out->cycles_run = cycles;
                    result_out->speaker_toggles = 0u;
                    result_out->frames_completed = 0u;
                }
                return 1;
            }

            int runner_control(void* sim, unsigned int op, unsigned int arg0, unsigned int arg1) {
                (void)arg1;
                if (!sim) return 0;
                if (op == RUNNER_CONTROL_SET_RESET_VECTOR) {
                    static_cast<SimContext*>(sim)->reset_vector = arg0;
                    sim_write_pc(sim, arg0);
                    return 1;
                }
                if (op == RUNNER_CONTROL_RISCV_CLEAR_UART_TX) {
                    sim_uart_tx_clear(sim);
                    return 1;
                }
                return 0;
            }

            unsigned long long runner_probe(void* sim, unsigned int op, unsigned int arg0) {
                if (!sim) return 0ull;
                if (op == RUNNER_PROBE_KIND) return static_cast<unsigned long long>(RUNNER_KIND_RISCV);
                if (op == RUNNER_PROBE_IS_MODE) return 1ull;
                if (op == RUNNER_PROBE_RISCV_UART_TX_LEN) return static_cast<unsigned long long>(sim_uart_tx_len(sim));
                if (op == RUNNER_PROBE_SIGNAL) {
                    const char* signal_name = signal_name_from_index(arg0);
                    return signal_name ? static_cast<unsigned long long>(sim_peek(sim, signal_name)) : 0ull;
                }
                return 0ull;
            }

            } // extern "C"
          CPP

          write_file_if_changed(header_file, header)
          write_file_if_changed(cpp_file, cpp)
        end
      end
    end
  end
end
