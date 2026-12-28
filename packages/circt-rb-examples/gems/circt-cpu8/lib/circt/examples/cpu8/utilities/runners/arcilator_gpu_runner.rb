# frozen_string_literal: true

require 'digest/sha2'
require 'fiddle'
require 'json'
require 'open3'
require 'rbconfig'
require 'shellwords'
require 'rhdl/examples'
require 'rhdl/codegen'
require 'rhdl/sim/model'
require 'rhdl/codegen/circt/tooling'
require_relative '../../hdl/cpu/cpu'

module RHDL
  module Examples
    module CPU8Bit
      # Native runner for 8-bit CPU using arcilator ArcToGPU lowering.
      #
      # Pipeline:
      #   RHDL CPU -> verified HW/Comb/Seq -> arcilator (ArcToGPU LLVM IR)
      #   -> clang/llc object -> C++ shim .so/.dylib -> Fiddle
      class ArcilatorGpuRunner
        BUILD_DIR = File.join(RHDL::Examples.root, '8bit', '.arcilator_gpu_build')

        REQUIRED_TOOLS = %w[circt-opt arcilator mlir-opt spirv-cross].freeze
        ARC_FLAGS = %w[--async-resets-as-sync --observe-registers].freeze
        GPU_OPTION_PATTERNS = [
          '--arc-to-gpu',
          '--lowering=arc-to-gpu',
          '--arc-lowering=to-gpu',
          '--lower-arc-to-gpu'
        ].freeze

        REQUIRED_SIGNAL_NAMES = %w[
          clk
          rst
          mem_addr
          mem_data_in
          mem_data_out
          mem_write_en
          halted
          pc_out
          acc_out
          sp_out
          state_out
          zero_flag_out
        ].freeze

        attr_reader :backend

        def self.status
          missing_tools = REQUIRED_TOOLS.reject { |tool| command_available?(tool) }
          missing_tools << 'llc/clang' unless command_available?('llc') || command_available?('clang')
          missing_tools << 'c++/clang++/g++' unless command_available?('c++') || command_available?('clang++') || command_available?('g++')

          arcilator_help = command_output(%w[arcilator --help])
          gpu_option_tokens = detect_gpu_option_tokens(arcilator_help)
          missing_capabilities = []
          if gpu_option_tokens.nil? || gpu_option_tokens.empty?
            missing_capabilities << 'ArcToGPU arcilator lowering flag'
          end

          if macos_host?
            missing_tools << 'xcrun' unless command_available?('xcrun')
            missing_tools << 'metal' unless command_success?(%w[xcrun -f metal])
            missing_tools << 'metallib' unless command_success?(%w[xcrun -f metallib])
          end

          {
            ready: missing_tools.empty? && missing_capabilities.empty?,
            missing_tools: missing_tools.uniq,
            missing_capabilities: missing_capabilities,
            gpu_option_tokens: gpu_option_tokens || []
          }
        end

        def self.ensure_available!
          info = status
          return info if info[:ready]

          details = []
          details << "missing tools: #{info[:missing_tools].join(', ')}" unless info[:missing_tools].empty?
          details << "missing capabilities: #{info[:missing_capabilities].join(', ')}" unless info[:missing_capabilities].empty?

          raise ArgumentError,
            "arcilator_gpu backend unavailable (#{details.join('; ')}). " \
            "Install an ArcToGPU-enabled arcilator build and required Metal/SPIR-V toolchain tools."
        end

        def self.detect_gpu_option_tokens(help_text)
          env_value = ENV['RHDL_ARCILATOR_GPU_OPTION'].to_s.strip
          return Shellwords.split(env_value) unless env_value.empty?

          text = help_text.to_s
          return nil if text.empty?

          GPU_OPTION_PATTERNS.each do |opt|
            return [opt] if text.include?(opt)
          end

          text.each_line do |line|
            next unless line.match?(/arc/i) && line.match?(/gpu/i)

            token = line[/--[A-Za-z0-9][A-Za-z0-9\-_=]*/]
            return [token] if token
          end

          nil
        end

        def initialize
          @backend = :arcilator_gpu
          options = self.class.ensure_available!.fetch(:gpu_option_tokens)
          model = build_model(cpu_design, backend: @backend, options: options, cache: BUILD_DIR)
          load_library(model)
          reset
        end

        def native?
          true
        end

        def runner_mode?
          true
        end

        def runner_kind
          :cpu8bit
        end

        def evaluate
          @fn_sim_eval.call(@ctx)
          nil
        end

        def reset
          @fn_sim_reset.call(@ctx)
          nil
        end

        def poke(name, value)
          @fn_sim_poke.call(@ctx, name.to_s, value.to_i & 0xFFFF_FFFF)
          true
        end

        def peek(name)
          @fn_sim_peek.call(@ctx, name.to_s) & 0xFFFF_FFFF
        end

        def runner_load_memory(data, offset = 0, _is_rom = false)
          payload = normalize_payload(data)
          return false if payload.empty?

          ptr = Fiddle::Pointer[payload]
          loaded = @fn_runner_load_memory.call(@ctx, ptr, payload.bytesize, offset.to_i & 0xFFFF)
          loaded.to_i.positive?
        end

        def runner_read_memory(offset, length, mapped: true)
          _ = mapped
          len = [length.to_i, 0].max
          return [] if len.zero?

          Fiddle::Pointer.malloc(len, Fiddle::RUBY_FREE) do |out|
            read_len = @fn_runner_read_memory.call(@ctx, offset.to_i & 0xFFFF, len, out).to_i
            return [] if read_len <= 0

            out[0, read_len].unpack('C*')
          end
        end

        def runner_write_memory(offset, data, mapped: true)
          _ = mapped
          payload = normalize_payload(data)
          return 0 if payload.empty?

          ptr = Fiddle::Pointer[payload]
          @fn_runner_write_memory.call(@ctx, offset.to_i & 0xFFFF, ptr, payload.bytesize).to_i
        end

        def runner_run_cycles(n, _key_data = 0, _key_ready = false)
          cycles = @fn_runner_run_cycles.call(@ctx, [n.to_i, 0].max).to_i
          {
            text_dirty: false,
            key_cleared: false,
            cycles_run: cycles,
            speaker_toggles: 0
          }
        end

        private

        def self.command_available?(tool)
          ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |path|
            File.executable?(File.join(path, tool))
          end
        end

        def self.command_output(cmd)
          out, _status = Open3.capture2e(*cmd)
          out
        rescue StandardError
          ''
        end

        def self.command_success?(cmd)
          _out, status = Open3.capture2e(*cmd)
          status.success?
        rescue StandardError
          false
        end

        def self.macos_host?
          RUBY_PLATFORM.include?('darwin')
        end

        def command_available?(tool)
          self.class.command_available?(tool)
        end

        def cpu_design
          RHDL::HDL::CPU::CPU.to_circt_design(top_name: 'cpu8bit').executable!
        end

        def cpu_mlir(design = cpu_design)
          # The control unit feeds the decoder through registered outputs.
          # Inline state on the ARC copy while retaining the original hierarchy.
          tool = RHDL::Codegen::CIRCT::Verifier.require_tool!('circt-opt')
          pipeline = RHDL::Codegen::CIRCT::Tooling::DEFAULT_ARC_FLATTEN_PIPELINE
          text, error, status = Open3.capture3(tool, "--pass-pipeline=#{pipeline}", stdin_data: design.runtime_mlir)
          raise LoadError, "CPU ARC flatten failed: #{error}" unless status.success?

          RHDL::Codegen::CIRCT::Design.from_mlir(text, top: design.top_name).runtime_mlir
        end

        def build_model(design, backend:, options:, cache:)
          arc = RHDL::Codegen::CIRCT::Verifier.require_tool!('arcilator')
          tools = {
            adapter: Digest::SHA256.file(__FILE__).hexdigest,
            lowering: RHDL::Codegen::CIRCT::Tooling::ARC_SOURCES.map { |path| Digest::SHA256.file(path).hexdigest },
            arcilator: self.class.command_output([arc, '--version']).strip,
            compiler: self.class.command_output([object_compiler, '--version']).lines.first.to_s.strip,
            linker: self.class.command_output([linker, '--version']).lines.first.to_s.strip
          }
          flags = ARC_FLAGS + options
          RHDL::Sim::Model.build(
            design, backend: backend, file: "libcpu8bit_arcgpu_sim.#{RbConfig::CONFIG.fetch('DLEXT')}",
            cache: cache, tools: tools, flags: flags, passes: RHDL::Codegen::CIRCT::Tooling::DEFAULT_ARC_FLATTEN_PIPELINE,
            split: RHDL::Codegen::CIRCT::Tooling::DEFAULT_ARCILATOR_SPLIT_FUNCS_THRESHOLD
          ) do |output, work|
            mlir_file = File.join(work, 'cpu8bit_hw.mlir')
            ll_file = File.join(work, 'cpu8bit_arcgpu.ll')
            state_file = File.join(work, 'cpu8bit_state.json')
            obj_file = File.join(work, 'cpu8bit_arcgpu.o')
            wrapper_file = File.join(work, 'cpu8bit_arcgpu_wrapper.cpp')
            File.write(mlir_file, cpu_mlir(design))
            packed = RHDL::Codegen::CIRCT::ArcilatorPresets.prepare(mlir_file, File.join(work, 'cpu8bit_packed.mlir'))
            compile_with_arcilator(packed, ll_file, state_file, obj_file, flags)
            write_wrapper(wrapper_file, state_file)
            link_shared_library(wrapper_file, obj_file, output)
          end
        end

        def object_compiler
          # The CIRCT release ships llc matching the LLVM IR emitted by
          # Arcilator. A system clang may predate its function attributes.
          command_available?('llc') ? 'llc' : 'clang'
        end

        def linker
          %w[clang++ g++ c++].find { |compiler| command_available?(compiler) } || 'c++'
        end

        def compile_with_arcilator(mlir_file, ll_file, state_file, obj_file, flags)
          log_file = File.join(File.dirname(mlir_file), 'cpu8bit_arcilator_gpu.log')
          File.delete(log_file) if File.exist?(log_file)

          arcilator_cmd = RHDL::Codegen::CIRCT::Tooling.arcilator_command!(
            mlir_path: mlir_file,
            state_file: state_file,
            out_path: ll_file,
            extra_args: flags
          )
          run_or_raise(arcilator_cmd, 'arcilator ArcToGPU lowering', log_file)

          if object_compiler == 'clang'
            compile_object_with_clang(ll_file: ll_file, obj_file: obj_file, log_file: log_file)
            return
          end

          compile_object_with_llc(ll_file: ll_file, obj_file: obj_file, log_file: log_file)
        end

        def run_or_raise(cmd, step_name, log_file)
          out, status = Open3.capture2e(*cmd)
          File.write(log_file, out, mode: 'a')
          return if status.success?

          raise LoadError, "#{step_name} failed: #{last_log_lines(log_file)}"
        end

        def compile_object_with_clang(ll_file:, obj_file:, log_file:)
          cmd = ['clang', '-c', '-O2', '-fPIC']
          if (target = llc_target_triple)
            cmd += ['-target', target]
          end
          cmd += [ll_file, '-o', obj_file]
          run_or_raise(cmd, 'clang compile', log_file)
        end

        def compile_object_with_llc(ll_file:, obj_file:, log_file:)
          cmd = ['llc', '-filetype=obj', '-O2', '-relocation-model=pic']
          if (triple = llc_target_triple)
            cmd << "-mtriple=#{triple}"
          end
          cmd += [ll_file, '-o', obj_file]
          run_or_raise(cmd, 'llc compile', log_file)
        end

        def llc_target_triple(host_os: RbConfig::CONFIG['host_os'], host_cpu: RbConfig::CONFIG['host_cpu'])
          return nil unless host_os.to_s.downcase.include?('darwin')

          cpu = host_cpu.to_s.downcase
          arch = if cpu.include?('arm64') || cpu.include?('aarch64')
            'arm64'
          elsif cpu.include?('x86_64') || cpu.include?('amd64')
            'x86_64'
          end
          return nil unless arch

          "#{arch}-apple-macosx"
        end

        def link_shared_library(wrapper_file, obj_file, output_file)
          cmd = [linker, '-shared', '-fPIC', '-O2', '-o', output_file, wrapper_file, obj_file]
          run_or_raise(cmd, 'C++ link', File.join(File.dirname(wrapper_file), 'cpu8bit_arcilator_gpu.log'))
        end

        def write_wrapper(path, state_path)
          state = JSON.parse(File.read(state_path))
          mod = state.find { |entry| entry['name'] == 'cpu8bit' }
          raise LoadError, 'Missing cpu8bit state in Arcilator output' unless mod
          states = mod.fetch('states', [])

          offsets = {}
          widths = {}
          states.each do |entry|
            name = entry.fetch('name')
            offsets[name] = entry.fetch('offset')
            widths[name] = entry.fetch('numBits', 32).to_i
          end

          # HW inlining keeps the instance path and the register SSA name.
          # Bind the harness's existing PC probe to the storage, not pc_out.
          pc = states.find { |entry| entry['type'] == 'register' && entry['name'] == 'pc_reg/q_q' }
          raise LoadError, 'Missing 16-bit program counter register' unless pc && pc['numBits'] == 16

          offsets['pc_reg__q'] = pc.fetch('offset')
          widths['pc_reg__q'] = 16
          missing = REQUIRED_SIGNAL_NAMES.reject { |name| offsets.key?(name) }
          raise LoadError, "Missing required CPU8bit signals in arcilator state: #{missing.join(', ')}" unless missing.empty?

          defines = []
          defines << "#define STATE_SIZE #{mod.fetch('numStateBytes')}"
          offsets.each do |name, offset|
            defines << "#define #{offset_define(name)} #{offset}"
          end

          poke_cases = []
          %w[clk rst mem_data_in pc_reg__q].each do |name|
            next unless offsets.key?(name)

            poke_cases << "if (!strcmp(name, \"#{name}\")) { #{setter_expr(offset_define(name), widths[name], 'value')}; return; }"
          end

          peek_cases = []
          %w[mem_addr mem_data_out mem_write_en halted pc_out acc_out sp_out state_out zero_flag_out].each do |name|
            peek_cases << "if (!strcmp(name, \"#{name}\")) return #{getter_expr(offset_define(name), widths[name])};"
          end

          wrapper = <<~CPP
            #include <cstdint>
            #include <cstring>
            #include <cstdlib>

            extern "C" void #{mod.fetch('name')}_eval(void* state);
            #{RHDL::Codegen::CIRCT::ArcilatorPresets.initializer(mod['initialFnSym'])}

            #{defines.join("\n")}

            struct SimContext {
              uint8_t state[STATE_SIZE];
              uint8_t memory[65536];
            };

            static inline void set_u8(uint8_t* s, int o, uint8_t v) { s[o] = v; }
            static inline uint8_t get_u8(uint8_t* s, int o) { return s[o]; }
            static inline void set_u16(uint8_t* s, int o, uint16_t v) { memcpy(&s[o], &v, 2); }
            static inline uint16_t get_u16(uint8_t* s, int o) { uint16_t v; memcpy(&v, &s[o], 2); return v; }
            static inline void set_u32(uint8_t* s, int o, uint32_t v) { memcpy(&s[o], &v, 4); }
            static inline uint32_t get_u32(uint8_t* s, int o) { uint32_t v; memcpy(&v, &s[o], 4); return v; }
            static inline void set_bit(uint8_t* s, int o, uint8_t v) { s[o] = v & 1; }
            static inline uint8_t get_bit(uint8_t* s, int o) { return s[o] & 1; }

            extern "C" {
            void* sim_create(void) {
              SimContext* ctx = new SimContext();
              memset(ctx->state, 0, sizeof(ctx->state));
              rhdl_arc_initialize(ctx->state);
              memset(ctx->memory, 0, sizeof(ctx->memory));
              set_bit(ctx->state, OFF_CLK, 0);
              set_bit(ctx->state, OFF_RST, 1);
              #{mod.fetch('name')}_eval(ctx->state);
              return ctx;
            }

            void sim_destroy(void* sim) {
              delete static_cast<SimContext*>(sim);
            }

            void sim_eval(void* sim) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              #{mod.fetch('name')}_eval(ctx->state);
            }

            static inline unsigned int run_cycles_internal(SimContext* ctx, unsigned int n) {
              for (unsigned int i = 0; i < n; ++i) {
                if (get_bit(ctx->state, OFF_HALTED) && !get_bit(ctx->state, OFF_RST)) {
                  return i;
                }

                set_bit(ctx->state, OFF_CLK, 0);
                #{mod.fetch('name')}_eval(ctx->state);

                uint16_t addr = get_u16(ctx->state, OFF_MEM_ADDR) & 0xFFFF;
                if (!get_bit(ctx->state, OFF_RST) && get_bit(ctx->state, OFF_MEM_WRITE_EN)) {
                  ctx->memory[addr] = get_u8(ctx->state, OFF_MEM_DATA_OUT);
                }
                set_u8(ctx->state, OFF_MEM_DATA_IN, ctx->memory[addr]);

                set_bit(ctx->state, OFF_CLK, 1);
                #{mod.fetch('name')}_eval(ctx->state);
                if (get_bit(ctx->state, OFF_HALTED)) {
                  return i + 1;
                }
              }
              return n;
            }

            void sim_reset(void* sim) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              set_bit(ctx->state, OFF_RST, 1);
              run_cycles_internal(ctx, 1);
              set_bit(ctx->state, OFF_RST, 0);
              #{mod.fetch('name')}_eval(ctx->state);
            }

            void sim_poke(void* sim, const char* name, unsigned int value) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              #{poke_cases.join("\n  else ")}
            }

            unsigned int sim_peek(void* sim, const char* name) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              #{peek_cases.join("\n  ")}
              return 0;
            }

            unsigned int sim_runner_load_memory(void* sim, const unsigned char* data, unsigned int len, unsigned int offset) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              unsigned int loaded = 0;
              for (unsigned int i = 0; i < len; ++i) {
                unsigned int addr = (offset + i) & 0xFFFF;
                ctx->memory[addr] = data[i];
                loaded++;
              }
              return loaded;
            }

            unsigned int sim_runner_read_memory(void* sim, unsigned int offset, unsigned int len, unsigned char* out) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              for (unsigned int i = 0; i < len; ++i) {
                unsigned int addr = (offset + i) & 0xFFFF;
                out[i] = ctx->memory[addr];
              }
              return len;
            }

            unsigned int sim_runner_write_memory(void* sim, unsigned int offset, const unsigned char* data, unsigned int len) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              for (unsigned int i = 0; i < len; ++i) {
                unsigned int addr = (offset + i) & 0xFFFF;
                ctx->memory[addr] = data[i];
              }
              return len;
            }

            unsigned int sim_runner_run_cycles(void* sim, unsigned int n) {
              SimContext* ctx = static_cast<SimContext*>(sim);
              return run_cycles_internal(ctx, n);
            }
            }
          CPP

          File.write(path, wrapper)
        end

        def offset_define(name)
          "OFF_#{name.to_s.upcase.gsub(/[^A-Z0-9]/, '_')}"
        end

        def setter_expr(offset_macro, width_bits, source_value)
          if width_bits <= 1
            "set_bit(ctx->state, #{offset_macro}, #{source_value})"
          elsif width_bits <= 8
            "set_u8(ctx->state, #{offset_macro}, static_cast<uint8_t>(#{source_value}))"
          elsif width_bits <= 16
            "set_u16(ctx->state, #{offset_macro}, static_cast<uint16_t>(#{source_value}))"
          else
            "set_u32(ctx->state, #{offset_macro}, static_cast<uint32_t>(#{source_value}))"
          end
        end

        def getter_expr(offset_macro, width_bits)
          if width_bits <= 1
            "get_bit(ctx->state, #{offset_macro})"
          elsif width_bits <= 8
            "get_u8(ctx->state, #{offset_macro})"
          elsif width_bits <= 16
            "get_u16(ctx->state, #{offset_macro})"
          else
            "get_u32(ctx->state, #{offset_macro})"
          end
        end

        def load_library(model)
          @lib = Fiddle::Handle.new(model.verify!.path, Fiddle::RTLD_LAZY)
          @fn_sim_create = Fiddle::Function.new(@lib['sim_create'], [], Fiddle::TYPE_VOIDP)
          @fn_sim_destroy = Fiddle::Function.new(@lib['sim_destroy'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID)
          @fn_sim_eval = Fiddle::Function.new(@lib['sim_eval'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID)
          @fn_sim_reset = Fiddle::Function.new(@lib['sim_reset'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOID)
          @fn_sim_poke = Fiddle::Function.new(@lib['sim_poke'], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT], Fiddle::TYPE_VOID)
          @fn_sim_peek = Fiddle::Function.new(@lib['sim_peek'], [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_UINT)
          @fn_runner_load_memory = Fiddle::Function.new(
            @lib['sim_runner_load_memory'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT, Fiddle::TYPE_UINT],
            Fiddle::TYPE_UINT
          )
          @fn_runner_read_memory = Fiddle::Function.new(
            @lib['sim_runner_read_memory'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT, Fiddle::TYPE_UINT, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_UINT
          )
          @fn_runner_write_memory = Fiddle::Function.new(
            @lib['sim_runner_write_memory'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT],
            Fiddle::TYPE_UINT
          )
          @fn_runner_run_cycles = Fiddle::Function.new(
            @lib['sim_runner_run_cycles'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT],
            Fiddle::TYPE_UINT
          )

          @ctx = @fn_sim_create.call
          ObjectSpace.define_finalizer(self, self.class.finalizer(@fn_sim_destroy, @ctx))
        end

        def self.finalizer(destroy_fn, ctx)
          proc { destroy_fn.call(ctx) if ctx && !ctx.to_i.zero? }
        end

        def normalize_payload(data)
          case data
          when String
            data.b
          when Array
            data.pack('C*')
          else
            Array(data).pack('C*')
          end
        end

        def last_log_lines(path, count: 8)
          return 'unknown error' unless File.exist?(path)

          File.read(path).lines.last(count).join.strip
        rescue StandardError
          'unknown error'
        end
      end
    end
  end
end
