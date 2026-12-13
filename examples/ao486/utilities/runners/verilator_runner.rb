# frozen_string_literal: true

require 'open3'
require 'fileutils'
require 'rbconfig'

require 'rhdl/codegen'
require 'rhdl/codegen/verilog/sim/verilog_simulator'
require 'fiddle'

require_relative 'hdl_runner'
require_relative '../import/cpu_importer'

module RHDL
  module Examples
    module AO486
      class VerilatorRunner < HdlRunner
        DEFAULT_MAX_CYCLES = IrRunner::PARITY_DEFAULT_MAX_CYCLES
        BUILD_ROOT = File.expand_path('../../.verilator_build', __dir__)
        attr_reader :binary_path

        FetchWordEvent = Struct.new(:address, :word, keyword_init: true)
        FetchGroupEvent = Struct.new(:address, :bytes, keyword_init: true)
        FetchPcGroupEvent = Struct.new(:pc, :bytes, keyword_init: true)
        StepEvent = Struct.new(:eip, :consumed, :bytes, keyword_init: true)

        class << self
          def runtime_bundle(threads: 1)
            normalized_threads = RHDL::Codegen::Verilog::VerilogSimulator.normalize_threads(threads)
            mutex.synchronize do
              runtime_cache[normalized_threads] ||= build_runtime_bundle(threads: normalized_threads)
            end
          end

          private

          def mutex
            @mutex ||= Mutex.new
          end

          def runtime_cache
            @runtime_cache ||= {}
          end

          def build_runtime_bundle(threads:)
            import_result = RuntimeDesign.import
            build_dir = File.join(BUILD_ROOT, "ao486_runner_#{threads}")

            wrapper_path = File.join(build_dir, 'verilog', 'ao486_runner_wrapper.cpp')
            FileUtils.mkdir_p(File.dirname(wrapper_path))

            File.write(wrapper_path, wrapper_source)

            simulator = RHDL::Codegen::Verilog::VerilogSimulator.new(
              backend: :verilator,
              build_dir: build_dir,
              library_basename: 'ao486_runner',
              top_module: 'ao486',
              verilator_prefix: 'Vao486',
              x_assign: '0',
              x_initial: '0',
              extra_verilator_flags: [
                '--public-flat-rw',
                '-Wno-UNOPTFLAT',
                '-Wno-PINMISSING',
                '-Wno-WIDTHEXPAND',
                '-Wno-WIDTHTRUNC'
              ],
              threads: threads
            )
            simulator.prepare_build_dirs!
            simulator.compile_backend(
              verilog_file: import_result.normalized_verilog_path,
              wrapper_file: wrapper_path
            )

            {
              import_result: import_result,
              build_dir: build_dir,
              library_path: simulator.shared_library_path
            }
          end

          def wrapper_source
            HdlModel.verilator_source
          end
        end

        def self.build_from_cleaned_mlir(mlir_text, work_dir:, threads: 1)
          new(headless: true, threads: threads).tap do |runner|
            runner.send(:build_imported_parity!, mlir_text, work_dir: work_dir)
          end
        end

        def initialize(threads: 1, **kwargs)
          @threads = RHDL::Codegen::Verilog::VerilogSimulator.normalize_threads(threads)
          super(runner_backend: :verilator, **kwargs)
          @work_dir = nil
          @binary_path = nil
        end

        def run_fetch_words(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_fetch_words, cycles: max_cycles) do
            run_fetch_trace(max_cycles: max_cycles).map(&:word)
          end
        end

        def run_fetch_trace(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_fetch_trace, cycles: max_cycles) do
            stdout = run_harness(max_cycles: max_cycles)
            parse_fetch_trace(stdout)
          end
        end

        def run_fetch_groups(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_fetch_groups, cycles: max_cycles) do
            run_fetch_trace(max_cycles: max_cycles).map do |event|
              FetchGroupEvent.new(
                address: event.address,
                bytes: word_to_bytes(event.word)
              )
            end
          end
        end

        def run_fetch_pc_groups(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_fetch_pc_groups, cycles: max_cycles) do
            run_fetch_groups(max_cycles: max_cycles).map do |event|
              next if event.address < IrRunner::STARTUP_CS_BASE

              FetchPcGroupEvent.new(
                pc: event.address - IrRunner::STARTUP_CS_BASE,
                bytes: event.bytes
              )
            end.compact
          end
        end

        def run_step_trace(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_step_trace, cycles: max_cycles) do
            parse_step_trace(run_harness(max_cycles: max_cycles))
          end
        end

        def run_final_state(max_cycles: DEFAULT_MAX_CYCLES)
          capture_run_stats(operation: :run_final_state, cycles: max_cycles) do
            parse_final_state(run_harness(max_cycles: max_cycles))
          end
        end

        private

        def build_imported_parity!(mlir_text, work_dir:)
          @work_dir = File.expand_path(work_dir)
          FileUtils.mkdir_p(@work_dir)

          mlir_path = File.join(@work_dir, 'cpu_parity.mlir')
          verilog_path = File.join(@work_dir, 'cpu_parity.v')
          cpp_path = File.join(@work_dir, 'cpu_parity_tb.cpp')
          obj_dir = File.join(@work_dir, 'obj_dir')

          File.write(mlir_path, mlir_text)

          firtool_stdout, firtool_stderr, firtool_status = Open3.capture3(
            'firtool',
            mlir_path,
            '--verilog',
            '-o',
            verilog_path
          )
          unless firtool_status.success?
            raise "firtool export failed:\n#{firtool_stdout}\n#{firtool_stderr}"
          end

          File.write(cpp_path, verilator_harness_cpp)

          verilator_cmd = [
            'verilator',
            '--cc',
            '--top-module', 'ao486',
            '--x-assign', '0',
            '--x-initial', '0',
            '-Wno-fatal',
            '-Wno-UNOPTFLAT',
            '-Wno-PINMISSING',
            '-Wno-WIDTHEXPAND',
            '-Wno-WIDTHTRUNC',
            '--Mdir', obj_dir,
            verilog_path,
            '--exe', cpp_path
          ]
          stdout, stderr, status = Open3.capture3(*verilator_cmd)
          raise "Verilator compile failed:\n#{stdout}\n#{stderr}" unless status.success?

          make_stdout, make_stderr, make_status = Open3.capture3('make', '-C', obj_dir, '-f', 'Vao486.mk')
          raise "Verilator make failed:\n#{make_stdout}\n#{make_stderr}" unless make_status.success?

          @binary_path = File.join(obj_dir, 'Vao486')
        end

        def run_harness(max_cycles:)
          raise 'Verilator binary not built' unless @binary_path && File.exist?(@binary_path)

          memory_path = File.join(@work_dir, 'memory_init.txt')
          write_memory_file(memory_path)

          stdout, stderr, status = Open3.capture3(@binary_path, memory_path, max_cycles.to_i.to_s)
          raise "Verilator parity runner failed:\n#{stdout}\n#{stderr}" unless status.success?

          replace_memory!(read_memory_file(memory_path))
          stdout
        end

        def replace_memory!(new_memory)
          memory_store.clear
          new_memory.each do |addr, byte|
            memory_store[addr] = byte
          end
        end

        def write_memory_file(path)
          lines = memory_store.keys.sort.map do |addr|
            format('%08X %02X', addr, memory_store.fetch(addr))
          end
          File.write(path, lines.join("\n") + "\n")
        end

        def read_memory_file(path)
          mem = Hash.new(0)
          File.readlines(path, chomp: true).each do |line|
            next if line.empty?

            addr_hex, byte_hex = line.split(/\s+/, 2)
            next unless addr_hex && byte_hex

            mem[addr_hex.to_i(16)] = byte_hex.to_i(16) & 0xFF
          end
          mem
        end

        def parse_fetch_trace(stdout)
          stdout.lines.filter_map do |line|
            match = line.to_s.strip.match(/\Afetch_word 0x([0-9A-Fa-f]+) 0x([0-9A-Fa-f]+)\z/)
            next unless match

            FetchWordEvent.new(
              address: match[1].to_i(16),
              word: match[2].to_i(16)
            )
          end
        end

        def parse_step_trace(stdout)
          stdout.lines.filter_map do |line|
            match = line.to_s.strip.match(/\Astep_trace 0x([0-9A-Fa-f]+) 0x([0-9A-Fa-f]+)\z/)
            next unless match

            wr_eip = match[1].to_i(16)
            consumed = match[2].to_i(16)
            start_eip = wr_eip - consumed

            StepEvent.new(
              eip: start_eip,
              consumed: consumed,
              bytes: read_bytes(IrRunner::STARTUP_CS_BASE + start_eip, consumed)
            )
          end
        end

        def parse_final_state(stdout)
          stdout.lines.each_with_object({}) do |line, state|
            match = line.to_s.strip.match(/\Afinal_state ([A-Za-z0-9_]+) 0x([0-9A-Fa-f]+)\z/)
            next unless match

            state[match[1]] = match[2].to_i(16)
          end
        end

        def word_to_bytes(word)
          Array.new(4) { |idx| (word >> (idx * 8)) & 0xFF }
        end

        def verilator_harness_cpp
          <<~CPP
            #include "Vao486.h"
            #include "verilated.h"

            #include <cstdint>
            #include <cstdio>
            #include <cstdlib>
            #include <fstream>
            #include <iomanip>
            #include <string>
            #include <unordered_map>

            struct BurstState {
              bool active = false;
              int ready_cycle = 0;
              uint32_t base = 0;
              int beat_index = 0;
              int beats_total = 8;
            };

            static std::unordered_map<uint32_t, uint8_t> load_memory(const char* path) {
              std::unordered_map<uint32_t, uint8_t> mem;
              std::ifstream in(path);
              if (!in) {
                std::fprintf(stderr, "failed to open memory file: %s\\n", path);
                std::exit(2);
              }

              uint32_t addr = 0;
              unsigned value = 0;
              while (in >> std::hex >> addr >> value) {
                mem[addr] = static_cast<uint8_t>(value & 0xFFu);
              }
              return mem;
            }

            static uint32_t little_endian_word(const std::unordered_map<uint32_t, uint8_t>& mem, uint32_t addr) {
              uint32_t word = 0;
              for (int idx = 0; idx < 4; ++idx) {
                auto it = mem.find(addr + static_cast<uint32_t>(idx));
                uint32_t byte = (it == mem.end()) ? 0u : static_cast<uint32_t>(it->second);
                word |= (byte << (idx * 8));
              }
              return word;
            }

            static void write_word(std::unordered_map<uint32_t, uint8_t>& mem, uint32_t addr, uint32_t word, uint32_t byteenable) {
              for (int idx = 0; idx < 4; ++idx) {
                if (((byteenable >> idx) & 1u) == 0u) continue;
                mem[addr + static_cast<uint32_t>(idx)] = static_cast<uint8_t>((word >> (idx * 8)) & 0xFFu);
              }
            }

            static void save_memory(const char* path, const std::unordered_map<uint32_t, uint8_t>& mem) {
              std::ofstream out(path, std::ios::trunc);
              if (!out) {
                std::fprintf(stderr, "failed to write memory file: %s\\n", path);
                std::exit(3);
              }

              out << std::uppercase << std::hex << std::setfill('0');
              for (const auto& entry : mem) {
                out << std::setw(8) << static_cast<unsigned>(entry.first)
                    << ' '
                    << std::setw(2) << static_cast<unsigned>(entry.second)
                    << "\\n";
              }
            }

            static void apply_defaults(Vao486* dut) {
              dut->a20_enable = 1;
              dut->cache_disable = 1;
              dut->interrupt_do = 0;
              dut->interrupt_vector = 0;
              dut->avm_waitrequest = 0;
              dut->avm_readdatavalid = 0;
              dut->avm_readdata = 0;
              dut->dma_address = 0;
              dut->dma_16bit = 0;
              dut->dma_write = 0;
              dut->dma_writedata = 0;
              dut->dma_read = 0;
              dut->io_read_data = 0;
              dut->io_read_done = 0;
              dut->io_write_done = 0;
            }

            int main(int argc, char** argv) {
              if (argc < 3) {
                std::fprintf(stderr, "usage: %s <memory_init.txt> <max_cycles>\\n", argv[0]);
                return 2;
              }

              Verilated::commandArgs(argc, argv);
              auto mem = load_memory(argv[1]);
              int max_cycles = std::atoi(argv[2]);

              Vao486* dut = new Vao486();
              apply_defaults(dut);

              dut->clk = 0;
              dut->rst_n = 0;
              dut->eval();
              dut->clk = 1;
              dut->eval();

              BurstState burst;
              uint32_t prev_trace_wr_eip = 0;
              uint32_t prev_trace_wr_consumed = 0;

              auto emit_step_trace = [&]() {
                if (dut->trace_retired &&
                    !(dut->trace_wr_eip == 0 && dut->trace_wr_consumed == 0) &&
                    !(dut->trace_wr_eip == prev_trace_wr_eip &&
                      dut->trace_wr_consumed == prev_trace_wr_consumed)) {
                  std::printf("step_trace 0x%08X 0x%08X\\n",
                              static_cast<uint32_t>(dut->trace_wr_eip),
                              static_cast<uint32_t>(dut->trace_wr_consumed));
                  prev_trace_wr_eip = static_cast<uint32_t>(dut->trace_wr_eip);
                  prev_trace_wr_consumed = static_cast<uint32_t>(dut->trace_wr_consumed);
                }
              };

              for (int cycle = 0; cycle < max_cycles; ++cycle) {
                bool deliver_read_beat = burst.active && cycle >= burst.ready_cycle;
                if (deliver_read_beat) {
                  uint32_t addr = burst.base + static_cast<uint32_t>(burst.beat_index * 4);
                  dut->avm_readdatavalid = 1;
                  dut->avm_readdata = little_endian_word(mem, addr);
                } else {
                  dut->avm_readdatavalid = 0;
                  dut->avm_readdata = 0;
                }

                dut->clk = 0;
                dut->rst_n = 1;
                dut->eval();

                if (!burst.active && dut->avm_read) {
                  burst.active = true;
                  burst.base = static_cast<uint32_t>(dut->avm_address) << 2;
                  burst.beat_index = 0;
                  burst.beats_total = static_cast<int>(dut->avm_burstcount);
                  if (burst.beats_total <= 0) burst.beats_total = 1;
                  // L1 needs a cycle to select the replacement way before the first beat.
                  burst.ready_cycle = cycle + (burst.beats_total == 8 ? 2 : 1);
                }

                dut->clk = 1;
                dut->eval();

                if (dut->avm_write) {
                  write_word(
                    mem,
                    static_cast<uint32_t>(dut->avm_address) << 2,
                    static_cast<uint32_t>(dut->avm_writedata),
                    static_cast<uint32_t>(dut->avm_byteenable)
                  );
                }

                if (dut->avm_readdatavalid) {
                  std::printf("fetch_word 0x%08X 0x%08X\\n",
                              burst.base + static_cast<uint32_t>(burst.beat_index * 4),
                              static_cast<uint32_t>(dut->avm_readdata));
                }

                emit_step_trace();

                if (deliver_read_beat && ++burst.beat_index >= burst.beats_total) {
                  burst = BurstState{};
                }
              }

              const char* final_state_names[] = {
                "trace_arch_new_export",
                "trace_arch_eax",
                "trace_arch_ebx",
                "trace_arch_ecx",
                "trace_arch_edx",
                "trace_arch_esi",
                "trace_arch_edi",
                "trace_arch_esp",
                "trace_arch_ebp",
                "trace_arch_eip",
                "trace_wr_eip",
                "trace_wr_consumed",
                "trace_wr_hlt_in_progress",
                "trace_wr_finished",
                "trace_wr_ready",
                "trace_retired"
              };
              const uint32_t final_state_values[] = {
                static_cast<uint32_t>(dut->trace_arch_new_export),
                static_cast<uint32_t>(dut->trace_arch_eax),
                static_cast<uint32_t>(dut->trace_arch_ebx),
                static_cast<uint32_t>(dut->trace_arch_ecx),
                static_cast<uint32_t>(dut->trace_arch_edx),
                static_cast<uint32_t>(dut->trace_arch_esi),
                static_cast<uint32_t>(dut->trace_arch_edi),
                static_cast<uint32_t>(dut->trace_arch_esp),
                static_cast<uint32_t>(dut->trace_arch_ebp),
                static_cast<uint32_t>(dut->trace_arch_eip),
                static_cast<uint32_t>(dut->trace_wr_eip),
                static_cast<uint32_t>(dut->trace_wr_consumed),
                static_cast<uint32_t>(dut->trace_wr_hlt_in_progress),
                static_cast<uint32_t>(dut->trace_wr_finished),
                static_cast<uint32_t>(dut->trace_wr_ready),
                static_cast<uint32_t>(dut->trace_retired)
              };

              for (size_t idx = 0; idx < sizeof(final_state_values) / sizeof(final_state_values[0]); ++idx) {
                std::printf("final_state %s 0x%08X\\n", final_state_names[idx], final_state_values[idx]);
              }

              save_memory(argv[1], mem);

              delete dut;
              return 0;
            }
          CPP
        end
      end
    end
  end
end
