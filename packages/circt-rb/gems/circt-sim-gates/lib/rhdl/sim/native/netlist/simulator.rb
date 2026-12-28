# frozen_string_literal: true

require 'json'
require 'fiddle'
require 'fiddle/import'
require 'rbconfig'
require 'timeout'
require 'rhdl/codegen/netlist/primitives'

module RHDL
  module Sim
    module Native
      module Netlist
        ABI_PROBE = <<~'RUBY'.freeze
          require 'fiddle'
          lib = Fiddle::Handle.new(ARGV.fetch(0), Fiddle::RTLD_LAZY)
          %w[
            sim_create sim_destroy sim_free_error sim_poke_bus sim_poke_scalar
            sim_peek_bus sim_exec sim_query sim_blob
          ].each { |symbol| lib[symbol] }
        RUBY
        private_constant :ABI_PROBE

        class << self
          def native_lib_candidates(base)
            case RbConfig::CONFIG['host_os']
            when /darwin/ then ["#{base}.dylib", "#{base}.bundle"]
            when /mswin|mingw/ then ["#{base}.dll"]
            else ["#{base}.so"]
            end
          end

          def native_lib_name(base)
            native_lib_candidates(base).first
          end

          def resolve_native_lib_path(ext_dir, base)
            candidates = native_lib_candidates(base)
            found = candidates
              .map { |name| [name, File.join(ext_dir, name)] }
              .find { |_name, path| File.exist?(path) }

            return found if found

            fallback_name = candidates.first
            [fallback_name, File.join(ext_dir, fallback_name)]
          end

          def sim_backend_available?(lib_path, timeout: 5)
            return false unless lib_path && File.file?(lib_path)

            # Isolate dlopen, including hangs, without re-running application
            # startup hooks or Bundler. Use the parent's resolved Fiddle paths.
            pid = Process.spawn(
              RbConfig.ruby, '--disable=gems,rubyopt', '-I', $LOAD_PATH.join(File::PATH_SEPARATOR),
              '-e', ABI_PROBE, '--', lib_path, out: File::NULL, err: File::NULL
            )
            _, status = Timeout.timeout(timeout) { Process.wait2(pid) }
            status.success?
          rescue Timeout::Error
            Process.kill('KILL', pid) rescue nil
            Process.wait(pid) rescue nil
            false
          rescue SystemCallError, ArgumentError
            false
          end
        end

      INTERPRETER_EXT_DIR = File.expand_path('netlist_interpreter/lib', __dir__)
      INTERPRETER_LIB_NAME, INTERPRETER_LIB_PATH = resolve_native_lib_path(INTERPRETER_EXT_DIR, 'netlist_interpreter')
      INTERPRETER_AVAILABLE = sim_backend_available?(INTERPRETER_LIB_PATH)

      JIT_EXT_DIR = File.expand_path('netlist_jit/lib', __dir__)
      JIT_LIB_NAME, JIT_LIB_PATH = resolve_native_lib_path(JIT_EXT_DIR, 'netlist_jit')
      JIT_AVAILABLE = sim_backend_available?(JIT_LIB_PATH)

      COMPILER_EXT_DIR = File.expand_path('netlist_compiler/lib', __dir__)
      COMPILER_LIB_NAME, COMPILER_LIB_PATH = resolve_native_lib_path(COMPILER_EXT_DIR, 'netlist_compiler')
      COMPILER_AVAILABLE = sim_backend_available?(COMPILER_LIB_PATH)

      # Common Fiddle wrapper shared by netlist native backends.
      class NativeBackend
        SIM_EXEC_EVALUATE = 0
        SIM_EXEC_TICK = 1
        SIM_EXEC_RUN_TICKS = 2
        SIM_EXEC_RESET = 3
        SIM_EXEC_COMPILE = 4
        SIM_EXEC_IS_COMPILED = 5

        SIM_QUERY_NET_COUNT = 0
        SIM_QUERY_GATE_COUNT = 1
        SIM_QUERY_DFF_COUNT = 2
        SIM_QUERY_LANES = 3

        SIM_BLOB_INPUT_NAMES = 0
        SIM_BLOB_OUTPUT_NAMES = 1
        SIM_BLOB_GENERATED_CODE = 2
        SIM_BLOB_SIMD_MODE = 3

        U64_PACK = 'Q'
        SIZE_T_PACK = Fiddle::SIZEOF_VOIDP == 8 ? 'Q' : 'L'

        def initialize(lib_path, json, config)
          @lib = Fiddle::Handle.new(lib_path, Fiddle::RTLD_LAZY)
          bind_functions

          error_ptr = alloc_error_ptr
          @ctx = @fn_create.call(json.to_s, config&.to_s, error_ptr)
          raise LoadError, error_from_ptr(error_ptr) if @ctx.to_i.zero?

          @ctx.free = @lib['sim_destroy']
          @words_per_bit = (lanes + 63) / 64
        end

        def close
          return if @ctx.nil? || @ctx.to_i.zero?

          @ctx.call_free
          @ctx = 0
        end

        def native?
          true
        end

        def poke(name, value)
          if value.is_a?(Array)
            values = value.map { |v| v.to_i & 0xFFFFFFFFFFFFFFFF }
            buf = Fiddle::Pointer[values.pack("#{U64_PACK}*")]
            exec_with_error do |error_ptr|
              @fn_poke_bus.call(@ctx, name.to_s, buf, values.length, error_ptr)
            end
          else
            raw = value.to_i & 0xFFFFFFFFFFFFFFFF
            signed = raw >= 0x8000000000000000 ? raw - 0x1_0000_0000_0000_0000 : raw
            exec_with_error do |error_ptr|
              @fn_poke_scalar.call(@ctx, name.to_s, signed, error_ptr)
            end
          end
          true
        end

        def peek(name)
          values = peek_bus(name)
          values.length <= 1 ? (values[0] || 0) : values
        end

        def evaluate
          exec_with_error do |error_ptr|
            @fn_exec.call(@ctx, SIM_EXEC_EVALUATE, 0, error_ptr)
          end
          true
        end

        def tick
          exec_with_error do |error_ptr|
            @fn_exec.call(@ctx, SIM_EXEC_TICK, 0, error_ptr)
          end
          true
        end

        def run_ticks(n)
          exec_with_error do |error_ptr|
            @fn_exec.call(@ctx, SIM_EXEC_RUN_TICKS, n.to_i, error_ptr)
          end
          true
        end

        def reset
          exec_with_error do |error_ptr|
            @fn_exec.call(@ctx, SIM_EXEC_RESET, 0, error_ptr)
          end
          true
        end

        def compile
          exec_with_error do |error_ptr|
            @fn_exec.call(@ctx, SIM_EXEC_COMPILE, 0, error_ptr)
          end
          true
        end

        def compiled?
          @fn_exec.call(@ctx, SIM_EXEC_IS_COMPILED, 0, 0).to_i != 0
        end

        def generated_code
          blob(SIM_BLOB_GENERATED_CODE)
        end

        def simd_mode
          blob(SIM_BLOB_SIMD_MODE)
        end

        def net_count
          @fn_query.call(@ctx, SIM_QUERY_NET_COUNT).to_i
        end

        def gate_count
          @fn_query.call(@ctx, SIM_QUERY_GATE_COUNT).to_i
        end

        def dff_count
          @fn_query.call(@ctx, SIM_QUERY_DFF_COUNT).to_i
        end

        def lanes
          @fn_query.call(@ctx, SIM_QUERY_LANES).to_i
        end

        def input_names
          csv = blob(SIM_BLOB_INPUT_NAMES)
          csv.empty? ? [] : csv.split(',')
        end

        def output_names
          csv = blob(SIM_BLOB_OUTPUT_NAMES)
          csv.empty? ? [] : csv.split(',')
        end

        def stats
          {
            net_count: net_count,
            gate_count: gate_count,
            dff_count: dff_count,
            lanes: lanes,
            input_count: input_names.length,
            output_count: output_names.length
          }
        end

        private

        def bind_functions
          @fn_create = Fiddle::Function.new(
            @lib['sim_create'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_VOIDP
          )
          @fn_free_error = Fiddle::Function.new(
            @lib['sim_free_error'],
            [Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_VOID
          )
          @fn_poke_bus = Fiddle::Function.new(
            @lib['sim_poke_bus'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT
          )
          @fn_poke_scalar = Fiddle::Function.new(
            @lib['sim_poke_scalar'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG_LONG, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT
          )
          @fn_peek_bus = Fiddle::Function.new(
            @lib['sim_peek_bus'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT
          )
          @fn_exec = Fiddle::Function.new(
            @lib['sim_exec'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT
          )
          @fn_query = Fiddle::Function.new(
            @lib['sim_query'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT],
            Fiddle::TYPE_SIZE_T
          )
          @fn_blob = Fiddle::Function.new(
            @lib['sim_blob'],
            [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T],
            Fiddle::TYPE_SIZE_T
          )
        end

        def peek_bus(name)
          out_len_ptr = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
          out_len_ptr[0, Fiddle::SIZEOF_VOIDP] = [0].pack(SIZE_T_PACK)

          exec_with_error do |error_ptr|
            @fn_peek_bus.call(@ctx, name.to_s, 0, 0, out_len_ptr, error_ptr)
          end

          len = out_len_ptr[0, Fiddle::SIZEOF_VOIDP].unpack1(SIZE_T_PACK)
          return [] if len.zero?

          out_buf = Fiddle::Pointer.malloc(len * 8, Fiddle::RUBY_FREE)
          out_len_ptr[0, Fiddle::SIZEOF_VOIDP] = [0].pack(SIZE_T_PACK)

          exec_with_error do |error_ptr|
            @fn_peek_bus.call(@ctx, name.to_s, out_buf, len, out_len_ptr, error_ptr)
          end

          values = out_buf[0, len * 8].unpack("#{U64_PACK}*")
          return values if @words_per_bit == 1

          values.each_slice(@words_per_bit).map do |words|
            words.each_with_index.sum { |word, i| word << (i * 64) }
          end
        end

        def blob(op)
          size = @fn_blob.call(@ctx, op, 0, 0).to_i
          return '' if size <= 0

          buf = Fiddle::Pointer.malloc(size, Fiddle::RUBY_FREE)
          written = @fn_blob.call(@ctx, op, buf, size).to_i
          return '' if written <= 0

          buf.to_s(written)
        end

        def exec_with_error
          error_ptr = alloc_error_ptr
          result = yield(error_ptr)
          return result if result.to_i != 0

          raise RuntimeError, error_from_ptr(error_ptr)
        end

        def alloc_error_ptr
          ptr = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
          ptr[0, Fiddle::SIZEOF_VOIDP] = [0].pack(SIZE_T_PACK)
          ptr
        end

        def error_from_ptr(error_ptr)
          error_str_ptr = error_ptr[0, Fiddle::SIZEOF_VOIDP].unpack1(SIZE_T_PACK)
          return 'native netlist backend operation failed' if error_str_ptr.zero?

          error_msg = Fiddle::Pointer.new(error_str_ptr).to_s
          @fn_free_error.call(error_str_ptr)
          error_msg
        rescue StandardError
          'native netlist backend operation failed'
        end
      end

      class Interpreter < NativeBackend
        def initialize(json, lanes = 64)
          super(INTERPRETER_LIB_PATH, json, lanes)
        end
      end

      class Jit < NativeBackend
        def initialize(json, lanes = 64)
          super(JIT_LIB_PATH, json, lanes)
        end
      end

      class Compiler < NativeBackend
        def initialize(json, simd_mode = 'auto', lanes: nil)
          mode = lanes && lanes <= 64 && simd_mode.to_s == 'auto' ? 'scalar' : simd_mode
          super(COMPILER_LIB_PATH, json, lanes ? "#{mode}:#{lanes}" : mode)
        end

        def simd_mode
          mode = super
          mode.empty? ? 'scalar' : mode
        end

        def stats
          super.merge(
            simd_mode: simd_mode,
            compiled: compiled?,
            backend: 'rustc_compiler_simd'
          )
        end
      end

      # Pure Ruby netlist simulator implementation.
      class RubySimulator
        attr_reader :ir, :lanes

        def initialize(ir, lanes: 64)
          @ir = ir.is_a?(String) ? JSON.parse(ir, symbolize_names: true) : ir
          @lanes = lanes
          @lane_mask = (1 << lanes) - 1
          @nets = Array.new(ir_get(:net_count), 0)
          parse_ir
          reset
        end

        def parse_ir
          @gates = ir_get(:gates)
          @dffs = ir_get(:dffs)
          @sr_latches = ir_get(:sr_latches) || []
          @inputs = ir_get(:inputs)
          @outputs = ir_get(:outputs)
          @schedule = ir_get(:schedule)
          @clock_inputs = ir_get(:clock_inputs) || []
          @clocks = @dffs.flat_map do |dff|
            [dff[:clock], *dff[:other_writes]&.map { |port| port[:clock] }]
          end.compact.uniq
          @async_resets = @dffs.select { |dff| dff[:rst] && dff[:async_reset] }
          @unclocked = @dffs.any? { |dff| dff[:clock].nil? }
        end

        private

        def ir_get(key)
          if @ir.respond_to?(key)
            @ir.send(key)
          elsif @ir.respond_to?(:[])
            @ir[key] || @ir[key.to_s]
          end
        end

        public

        def poke(name, value)
          nets = @inputs[name.to_s] || @inputs[name.to_sym]
          raise "Unknown input: #{name}" unless nets

          @explicit_clock ||= nets.intersect?(@clock_inputs)
          if value.is_a?(Array)
            lanes = value.first(@lanes)
            nets.each_with_index do |net, bit|
              @nets[net] = lanes.each_with_index.sum { |v, lane| ((v.to_i >> bit) & 1) << lane }
            end
          else
            nets.each { |net| @nets[net] = value.to_i & @lane_mask }
          end
        end

        def peek(name)
          nets = @outputs[name.to_s] || @outputs[name.to_sym]
          raise "Unknown output: #{name}" unless nets

          nets.length == 1 ? @nets[nets.first] : nets.map { |net| @nets[net] }
        end

        def evaluate
          settle
          capture_clocks
        end

        def tick
          pulse = !@explicit_clock && !@clock_inputs.empty?
          @clock_inputs.each { |clock| @nets[clock] = @lane_mask } if pulse
          step_edges(@unclocked)
          return unless pulse

          @clock_inputs.each { |clock| @nets[clock] = 0 }
          step_edges(false)
        end

        def reset
          @explicit_clock = false
          @previous = Hash.new(0)
          @nets.fill(0)
          @dffs.each do |dff|
            initial = dff[:initial_value] || dff[:reset_value] || 0
            @nets[dff[:q]] = initial.zero? ? 0 : @lane_mask
          end
          @sr_latches.each { |latch| @nets[latch[:qn]] = @lane_mask }
        end

        def run_ticks(n)
          n.times { tick }
        end

        def net_count
          @nets.length
        end

        def gate_count
          @gates.length
        end

        def dff_count
          @dffs.length
        end

        def input_names
          @inputs.keys
        end

        def output_names
          @outputs.keys
        end

        def stats
          {
            net_count: @nets.length,
            gate_count: @gates.length,
            dff_count: @dffs.length,
            lanes: @lanes,
            input_count: @inputs.length,
            output_count: @outputs.length,
            backend: 'ruby'
          }
        end

        def native?
          false
        end

        private

        def settle
          # A changed latch must propagate through its combinational fan-out.
          (@sr_latches.length + @async_resets.length + 1).times do
            @schedule.each { |gate_idx| eval_gate(@gates[gate_idx]) }
            changed = false
            @sr_latches.each do |latch|
              s = @nets[latch[:s]]
              r = @nets[latch[:r]]
              en = @nets[latch[:en]]
              q_old = @nets[latch[:q]]
              q_next = ((~en) & q_old) | (en & (~r) & (s | q_old)) & @lane_mask
              next if q_next == q_old

              @nets[latch[:q]] = q_next
              @nets[latch[:qn]] = (~q_next) & @lane_mask
              changed = true
            end
            @async_resets.each do |dff|
              reset = @nets[dff[:rst]]
              next if reset.zero?

              q = @nets[dff[:q]]
              updated = apply_reset(q, reset, dff)
              changed ||= updated != q
              @nets[dff[:q]] = updated
            end
            break unless changed
          end
        end

        def capture_clocks
          @clocks.each { |net| @previous[net] = @nets[net] }
        end

        def apply_reset(value, reset, dff)
          (value & ~reset) | (dff[:reset_value].to_i.zero? ? 0 : reset)
        end

        # Sample every active domain before committing any output. A
        # register transition may itself clock another domain after settle.
        def step_edges(unclocked)
          settle
          rising = {}
          (@clocks.size + 1).times do
            @clocks.each do |net|
              rising[net] = @nets[net] & ~@previous[net]
              @previous[net] |= @nets[net]
            end
            break unless unclocked || @clocks.any? { |net| rising[net] != 0 }

            rising[nil] = unclocked ? @lane_mask : 0
            unclocked = false
            sampled = @dffs.map do |dff|
              edge = rising.fetch(dff[:clock])
              enable = dff[:en] ? edge & @nets[dff[:en]] : edge
              value = (@nets[dff[:q]] & ~enable) | (@nets[dff[:d]] & enable)
              dff[:other_writes]&.each do |port|
                write = rising.fetch(port[:clock]) & @nets[port[:en]]
                value = (value & ~write) | (@nets[port[:d]] & write)
              end
              if dff[:rst]
                reset = @nets[dff[:rst]] & (dff[:async_reset] ? @lane_mask : edge)
                value = apply_reset(value, reset, dff)
              end
              value
            end
            @dffs.each_with_index { |dff, i| @nets[dff[:q]] = sampled[i] }
            settle
          end
          capture_clocks
        end

        def eval_gate(gate)
          type = gate[:type]&.to_sym || gate.type
          inputs = gate[:inputs] || gate.inputs
          output = gate[:output] || gate.output

          case type
          when :and then @nets[output] = @nets[inputs[0]] & @nets[inputs[1]]
          when :or then @nets[output] = @nets[inputs[0]] | @nets[inputs[1]]
          when :xor then @nets[output] = @nets[inputs[0]] ^ @nets[inputs[1]]
          when :not then @nets[output] = (~@nets[inputs[0]]) & @lane_mask
          when :mux
            sel = @nets[inputs[2]]
            @nets[output] = (@nets[inputs[0]] & ~sel) | (@nets[inputs[1]] & sel)
          when :buf then @nets[output] = @nets[inputs[0]]
          when :const
            val = gate[:value] || gate.value
            @nets[output] = val.to_i.zero? ? 0 : @lane_mask
          end
        end
      end

      # Unified wrapper for native netlist backends (interpreter, JIT, compiler).
      class Simulator
        attr_reader :ir, :lanes

        BACKEND_CONFIGS = {
          interpreter: {
            available: INTERPRETER_AVAILABLE,
            class_name: 'Interpreter',
            type: :interpret,
            lib_path: INTERPRETER_LIB_PATH
          },
          jit: {
            available: JIT_AVAILABLE,
            class_name: 'Jit',
            type: :jit,
            lib_path: JIT_LIB_PATH
          },
          compiler: {
            available: COMPILER_AVAILABLE,
            class_name: 'Compiler',
            type: :compile,
            lib_path: COMPILER_LIB_PATH
          }
        }.freeze

        def initialize(ir, backend: :interpreter, lanes: 64, simd: :auto)
          @ir = ir
          @lanes = lanes
          @simd = simd
          @requested_backend = normalize_backend(backend)

          available = backend_candidates(@requested_backend).select { |name| BACKEND_CONFIGS[name][:available] }
          raise LoadError, unavailable_backend_error_message(@requested_backend) if available.empty?

          available.each do |candidate|
            begin
              create_native_sim(candidate)
              break
            rescue Timeout::Error
              raise
            rescue StandardError
              # Only :auto can have another backend to try. Preserve the
              # underlying build error if all installed candidates failed.
              raise if candidate == available.last
            end
          end
        end

        def close
          @sim.close
        end

        def simulator_type
          :"netlist_#{@backend}"
        end

        def backend
          @backend
        end

        def native?
          @sim.respond_to?(:native?) && @sim.native?
        end

        def poke(name, value)
          @sim.poke(name.to_s, value)
        end

        def peek(name)
          @sim.peek(name.to_s)
        end

        def evaluate
          @sim.evaluate
        end

        def tick
          @sim.tick
        end

        def run_ticks(n)
          if @sim.respond_to?(:run_ticks)
            @sim.run_ticks(n)
          else
            n.times { @sim.tick }
          end
        end

        def reset
          @sim.reset
        end

        def compile
          return true unless @sim.respond_to?(:compile)

          @sim.compile
        end

        def compiled?
          return false unless @sim.respond_to?(:compiled?)

          @sim.compiled?
        end

        def generated_code
          return nil unless @sim.respond_to?(:generated_code)

          @sim.generated_code
        end

        def simd_mode
          return nil unless @sim.respond_to?(:simd_mode)

          @sim.simd_mode
        end

        def net_count
          return @sim.net_count if @sim.respond_to?(:net_count)

          @sim.stats[:net_count]
        end

        def gate_count
          return @sim.gate_count if @sim.respond_to?(:gate_count)

          @sim.stats[:gate_count]
        end

        def dff_count
          return @sim.dff_count if @sim.respond_to?(:dff_count)

          @sim.stats[:dff_count]
        end

        def input_names
          return @sim.input_names if @sim.respond_to?(:input_names)

          []
        end

        def output_names
          return @sim.output_names if @sim.respond_to?(:output_names)

          []
        end

        def stats
          @sim.stats
        end

        private

        def normalize_backend(backend)
          case backend.to_sym
          when :interpreter, :interpret then :interpreter
          when :jit then :jit
          when :compiler, :compile then :compiler
          when :auto then :auto
          else
            raise ArgumentError, "Unknown backend: #{backend}. Valid: :interpreter, :jit, :compiler, :auto"
          end
        end

        def backend_candidates(backend)
          case backend
          when :auto then [:compiler, :jit, :interpreter]
          when :compiler then [:compiler]
          when :jit then [:jit]
          when :interpreter then [:interpreter]
          else
            [backend]
          end
        end

        def create_native_sim(backend)
          config = BACKEND_CONFIGS.fetch(backend)
          json = @ir.is_a?(String) ? @ir : @ir.to_json
          klass = RHDL::Sim::Native::Netlist.const_get(config[:class_name])

          if backend == :compiler
            compiler = klass.new(json, @simd.to_s, lanes: @lanes)
            begin
              compiler.compile
              @sim = compiler
            ensure
              compiler.close unless @sim
            end
          else
            @sim = klass.new(json, @lanes)
          end

          @backend = config[:type]
        end

        def unavailable_backend_error_message(backend)
          candidates = backend_candidates(backend)
          missing = candidates.reject { |candidate| BACKEND_CONFIGS[candidate][:available] }
          hint_paths = missing.map { |candidate| BACKEND_CONFIGS[candidate][:lib_path] }

          message = +"Netlist #{backend} backend is not available."
          unless hint_paths.empty?
            message << "\nMissing native library: #{hint_paths.join(', ')}"
          end
          engine = backend == :auto ? :interpreter : backend
          message << "\nRun 'circt-native build gates #{engine}' or, in a checkout, 'rake native:build'."
          message
        end
      end
      end
    end
  end
end
