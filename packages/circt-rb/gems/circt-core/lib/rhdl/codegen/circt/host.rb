# frozen_string_literal: true

require 'fileutils'
require 'shellwords'
require 'tmpdir'
require_relative 'verifier'

module RHDL
  module Codegen
    module CIRCT
      # Use a subprocess for the host API so a distinct LLVM used by a native
      # simulator can never resolve symbols from the compiler, or vice versa.
      module Host
        RUBY_DIR = __dir__.freeze
        SOURCE = File.expand_path('native/host.cpp', __dir__)
        SOURCES = [SOURCE, *%w[divider.h rewrite.h arc_probes.h arc_presets.h initializers.h lower_processes.h resolve_signals.h].map { |file| File.expand_path(file, File.join(__dir__, 'native')) }].freeze
        DIALECTS = %w[HW Comb Arc Seq SV LLHD Moore Synth Debug Verif].freeze
        MLIR_DIALECTS = %w[Arith ControlFlow Func SCF].freeze
        PASS_LIBRARIES = %w[CIRCTCAPIConversion MLIRCAPIConversion MLIRCAPITransforms].freeze
        LIBRARIES = (DIALECTS.map { |d| "CIRCTCAPI#{d}" } +
                     ['MLIRCAPIIR'] + PASS_LIBRARIES +
                     MLIR_DIALECTS.map { |d| "MLIRCAPI#{d}" }).freeze
        HEADERS = (DIALECTS.map { |d| "circt-c/Dialect/#{d}.h" } +
                   %w[mlir-c/IR.h mlir-c/Pass.h mlir-c/BuiltinAttributes.h mlir-c/BuiltinTypes.h mlir-c/Dialect/ControlFlow.h]).freeze

        module_function

        def missing_files(root)
          headers = HEADERS.reject { |h| File.file?(File.join(root, 'include', h)) }
          libs = LIBRARIES.reject { |l| Dir.glob(File.join(root, 'lib', "lib#{l}.{so,dylib}")).any? }
          headers + libs
        end

        def prefix
          File.expand_path('../..', File.realpath(Verifier.require_tool!('circt-opt')))
        end

        def executable(operation = nil)
          root = prefix
          missing = missing_files(root)
          unless missing.empty?
            raise "Incomplete #{Verifier::RELEASE} host at #{root} (#{missing.join(', ')}). Run rake deps:circt."
          end

          # Only these import stages run conversion passes. Keep their shared
          # libraries out of the process that inspects each verified design.
          passes = %w[materialize-initializers lower-scf].include?(operation)
          libraries = passes ? LIBRARIES : LIBRARIES - PASS_LIBRARIES
          compiler = Shellwords.split(ENV.fetch('CXX', 'c++'))
          compiler << '-DRHDL_IMPORT_PASSES' if passes
          key = Digest::SHA256.hexdigest([*SOURCES.map { |file| File.binread(file) }, Verifier::RELEASE,
                                          RUBY_PLATFORM, root, *compiler, *libraries].join("\0"))
          cache = File.join(ENV.fetch('XDG_CACHE_HOME') { File.expand_path('~/.cache') }, 'rhdl', 'circt')
          path = File.join(cache, key)
          return path if File.executable?(path)

          FileUtils.mkdir_p(cache, mode: 0o700)
          File.open("#{path}.lock", 'w', 0o600) do |lock|
            lock.flock(File::LOCK_EX)
            return path if File.executable?(path)

            Dir.mktmpdir('build-', cache) do |dir|
              output = File.join(dir, 'host')
              command = [*compiler, '-std=c++17', '-O2', "-I#{root}/include", SOURCE,
                         "-L#{root}/lib", "-Wl,-rpath,#{root}/lib", *libraries.map { |lib| "-l#{lib}" }, '-o', output]
              log, status = Open3.capture2e(*command)
              raise "Cannot build #{Verifier::RELEASE} host bridge\n#{log}" unless status.success?

              File.rename(output, path)
            end
          end
          path
        end

        def run(command, bytecode, *args)
          out, error, status = Open3.capture3(executable(command), command, *args, stdin_data: bytecode, binmode: true)
          raise ArgumentError, "CIRCT #{command} failed (#{status})\n#{error}" unless status.success?

          out
        end

        def materialize_initializers(moore)
          llhd = run('materialize-initializers', moore)
          llhd unless llhd.empty?
        end

        def lower_scf(llhd)
          run('lower-scf', llhd)
        end

        def attach_presets(llhd)
          run('attach-presets', llhd)
        end

        def lower_processes(text)
          run('lower-processes', Verifier.compile(text).bytecode).force_encoding(Encoding::UTF_8)
        end

        def normalize_signals(text, wired_or: [])
          input = Verifier.compile(text)
          run('resolve-signals', input.bytecode, *wired_or).force_encoding(Encoding::UTF_8).freeze
        end

        def link_wrapper(bytecode, wrapper)
          run('link-wrapper', bytecode + wrapper.b, bytecode.bytesize.to_s).force_encoding(Encoding::UTF_8).freeze
        end

        # Observe a port or its low bits on the copy used by Arcilator.
        def tap_ports(source, top:, ports:)
          paths = ports.flat_map { |path, width| [path.to_s, Integer(width).to_s] }
          run('tap-ports', source, top.to_s, *paths).force_encoding(Encoding::UTF_8).freeze
        end

        def export_modules(bytecode)
          run('export-modules', bytecode).force_encoding(Encoding::UTF_8).freeze
        end

        def project(bytecode, names = [])
          run('project', bytecode, *names).force_encoding(Encoding::UTF_8).freeze
        end

        def read(bytecode)
          Reader.new(run('inspect', bytecode)).read
        end

        Port = Struct.new(:name, :direction, :type, :width)
        Result = Struct.new(:id, :type, :width, :depth, :element_width, :mask_width)
        Span = Struct.new(:file, :name, :line, :column, :end_line, :end_column)
        Operation = Struct.new(:name, :location, :origins, :attributes, :operands, :results, :regions)
        Definition = Struct.new(:kind, :location, :attributes, :ports, :operations) do
          def name
            attributes.fetch('sym_name')
          end

          def external?
            kind != 'hw.module'
          end

          def instances
            operations.select { |op| op.name == 'hw.instance' }
          end

          def children
            instances.map { |op| op.attributes.fetch('moduleName') }
          end
        end

        class Reader
          def initialize(data)
            @data = data
            @offset = 0
          end

          def read
            raise ArgumentError, 'Incompatible CIRCT host' unless string == 'RHDL-CAPI-4'

            definitions = list { definition }
            raise ArgumentError, 'Trailing CIRCT data' unless @offset == @data.bytesize

            definitions.to_h { |d| [d.name, d] }.freeze
          end

          private

          def uint
            value = @data.unpack1('V', offset: @offset)
            raise ArgumentError, 'Truncated CIRCT record' unless value

            @offset += 4
            value
          end

          def string
            length = uint
            raise ArgumentError, 'Truncated CIRCT field' if length > @data.bytesize - @offset

            result = @data.byteslice(@offset, length)
            @offset += length
            -result.force_encoding(Encoding::UTF_8)
          end

          def list
            size = uint
            raise ArgumentError, 'Invalid CIRCT record count' if size > (@data.bytesize - @offset) / 4

            Array.new(size) { yield }.freeze
          end

          def parameter
            name, width, raw = string.to_sym, uint, string
            token = raw.split.first
            value = case token
                    when nil then nil
                    when 'true' then 1
                    when 'false' then 0
                    when /\A-?(?:0x[0-9a-fA-F]+|[0-9]+)\z/
                      n = Integer(token, 0)
                      width.positive? && n.negative? ? n & ((1 << width) - 1) : n
                    else raw
                    end
            [name, value]
          end

          def attributes
            list do
              key = string
              value = case uint
                      when 0 then string
                      when 1 then list { string }
                      when 2 then list { uint }
                      when 3 then list { parameter }.to_h.freeze
                      else raise ArgumentError, 'Unknown CIRCT attribute encoding'
                      end
              [key, value]
            end.to_h.freeze
          end

          def operation
            name, location = string, string
            origins = list { Span.new(string, string, uint, uint, uint, uint).freeze }
            Operation.new(name, location, origins, attributes, list { uint },
                          list { Result.new(uint, string, uint, uint, uint, uint).freeze }, uint).freeze
          end

          def definition
            kind, location, attrs = string, string, attributes
            ports = %i[in out].flat_map { |dir| list { Port.new(string, dir, string, uint).freeze } }.freeze
            Definition.new(kind, location, attrs, ports, list { operation }).freeze
          end
        end
        private_constant :Reader
      end
    end
  end
end
