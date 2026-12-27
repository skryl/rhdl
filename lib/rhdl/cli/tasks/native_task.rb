# frozen_string_literal: true

require_relative '../task'
require_relative '../config'
require 'rbconfig'
require 'open3'
require 'tmpdir'

module RHDL
  module CLI
    module Tasks
      # Task for building and managing native Rust extensions
      class NativeTask < Task
        # Native extension definitions
        EXTENSIONS = {
          # MOS 6502 ISA simulator (behavioral)
          isa_simulator: {
            name: 'ISA Simulator',
            ext_dir: File.expand_path('examples/mos6502/utilities/simulators/isa_simulator_native', Config.project_root),
            crate_name: 'isa_simulator_native',
            load_path: 'examples/mos6502/utilities/simulators',
            require_path: 'isa_simulator_native',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Examples::MOS6502::NATIVE_AVAILABLE'
          },

          # Gate-level netlist simulators (netlist backend)
          netlist_interpreter: {
            name: 'Netlist Interpreter (Gate-Level)',
            ext_dir: File.expand_path('lib/rhdl/sim/native/netlist/netlist_interpreter', Config.project_root),
            crate_name: 'netlist_interpreter',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/netlist/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::Netlist::INTERPRETER_AVAILABLE'
          },
          netlist_jit: {
            name: 'Netlist JIT (Gate-Level Cranelift)',
            ext_dir: File.expand_path('lib/rhdl/sim/native/netlist/netlist_jit', Config.project_root),
            crate_name: 'netlist_jit',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/netlist/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::Netlist::JIT_AVAILABLE'
          },
          netlist_compiler: {
            name: 'Netlist Compiler (Gate-Level SIMD)',
            ext_dir: File.expand_path('lib/rhdl/sim/native/netlist/netlist_compiler', Config.project_root),
            crate_name: 'netlist_compiler',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/netlist/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::Netlist::COMPILER_AVAILABLE'
          },

          # IR-level simulators (Behavior IR backend)
          ir_interpreter: {
            name: 'IR Interpreter',
            ext_dir: File.expand_path('lib/rhdl/sim/native/ir/ir_interpreter', Config.project_root),
            crate_name: 'ir_interpreter',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/ir/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::IR::INTERPRETER_AVAILABLE'
          },
          ir_jit: {
            name: 'IR JIT (Cranelift)',
            ext_dir: File.expand_path('lib/rhdl/sim/native/ir/ir_jit', Config.project_root),
            crate_name: 'ir_jit',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/ir/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::IR::JIT_AVAILABLE'
          },
          ir_compiler: {
            name: 'IR Compiler (AOT)',
            ext_dir: File.expand_path('lib/rhdl/sim/native/ir/ir_compiler', Config.project_root),
            crate_name: 'ir_compiler',
            load_path: 'lib',
            require_path: 'rhdl/sim/native/ir/simulator',
            artifact: :fiddle_lib,
            check_const: 'RHDL::Sim::Native::IR::COMPILER_AVAILABLE'
          }
        }.freeze

        def run
          if options[:build]
            build
          elsif options[:clean]
            clean
          elsif options[:check]
            check
          else
            build
          end
        end

        def build
          extensions = selected_extensions
          check_cargo_available!
          extensions.each { |key, ext| build_extension(key, ext) }

          puts
          puts '=' * 50
          puts "Native extensions built successfully!"
          puts '=' * 50
        end

        def clean
          selected_extensions.each { |key, ext| clean_extension(key, ext) }
          puts "Native extension build artifacts cleaned."
        end

        # Loading the CLI can cache availability before native:build runs.
        # Probe the installed ABI in a fresh Ruby process even when Rake
        # runs the build and check together.
        def check(verbose: true)
          names = selected_extensions.keys.map(&:to_s)
          output, status = Open3.capture2({ 'RHDL_NATIVE_EAGER_PROBE' => '1' }, RbConfig.ruby, __FILE__, *names)
          print output if verbose
          $stderr.puts "Native extension probe terminated by signal #{status.termsig}" if verbose && status.signaled?
          status.success? == true
        end

        def available?
          check(verbose: false)
        end

        # Check every requested backend so one failure does not hide another.
        def probe(names)
          names.map { |name| check_extension(name.to_sym, EXTENSIONS.fetch(name.to_sym)) }.all?
        end

        private

        def selected_extensions
          return EXTENSIONS unless options[:target]

          key = options[:target].to_sym
          raise ArgumentError, "Unknown native extension: #{key}" unless EXTENSIONS.key?(key)

          { key => EXTENSIONS.fetch(key) }
        end

        def check_cargo_available!
          unless command_available?('cargo')
            raise "Cargo (Rust) not found. Install Rust from https://rustup.rs/"
          end
        end

        def build_extension(key, ext)
          puts_header "Building #{ext[:name]}"

          lib_dir = File.join(ext[:ext_dir], 'lib')
          ensure_dir(lib_dir)

          Dir.chdir(ext[:ext_dir]) do
            unless system('cargo', 'build', '--locked', '--release')
              raise "Cargo build failed for #{ext[:name]}!"
            end
          end

          src_path = src_lib_path(ext)
          dst_path = dst_lib_path(ext)

          unless File.exist?(src_path)
            raise "Built library not found at #{src_path}"
          end

          # Replacing the file in place can crash a simulator that has it
          # mapped. Publish the new library with a same-filesystem rename.
          unless same_file_path?(src_path, dst_path)
            Dir.mktmpdir('.native-', lib_dir) do |dir|
              staged = File.join(dir, File.basename(dst_path))
              FileUtils.cp(src_path, staged)
              File.rename(staged, dst_path)
            end
          end

          puts "  Built: #{dst_path}"
        end

        def clean_extension(_key, ext)
          target_dir = File.join(ext[:ext_dir], 'target')
          lib_dir = File.join(ext[:ext_dir], 'lib')

          FileUtils.rm_rf(target_dir) if Dir.exist?(target_dir)
          FileUtils.rm_rf(lib_dir) if Dir.exist?(lib_dir)

          puts "  Cleaned: #{ext[:name]}"
        end

        def check_extension(key, ext)
          load_path = File.expand_path(ext[:load_path], Config.project_root)
          $LOAD_PATH.unshift(load_path) unless $LOAD_PATH.include?(load_path)

          begin
            require(ext[:require_path] || ext[:crate_name])
            const_parts = ext[:check_const].split('::')
            const_value = const_parts.reduce(Object) { |mod, name| mod.const_get(name) }

            if const_value
              puts "#{ext[:name]}: AVAILABLE"
              print_extension_info(key, ext) if key == :isa_simulator
              true
            else
              puts "#{ext[:name]}: NOT AVAILABLE"
              puts "  Run 'rake native:build' to build it."
              false
            end
          rescue LoadError, NameError => e
            puts "#{ext[:name]}: NOT AVAILABLE"
            puts "  Error: #{e.message}"
            puts "  Run 'rake native:build' to build it."
            false
          end
        end

        def same_file_path?(src_path, dst_path)
          return false unless File.exist?(src_path) && File.exist?(dst_path)

          File.identical?(src_path, dst_path)
        rescue Errno::ENOENT
          false
        end

        def print_extension_info(key, _ext)
          return unless key == :isa_simulator

          puts "  Creating test instance..."
          cpu = RHDL::Examples::MOS6502::ISASimulatorNative.new(nil)
          puts "    PC: 0x#{cpu.pc.to_s(16).upcase}"
          puts "    A:  0x#{cpu.a.to_s(16).upcase}"
          puts "    X:  0x#{cpu.x.to_s(16).upcase}"
          puts "    Y:  0x#{cpu.y.to_s(16).upcase}"
          puts "    SP: 0x#{cpu.sp.to_s(16).upcase}"
          puts "    P:  0x#{cpu.p.to_s(16).upcase}"
        end

        def host_os
          RbConfig::CONFIG['host_os']
        end

        def src_lib_name(ext)
          case host_os
          when /darwin/ then "lib#{ext[:crate_name]}.dylib"
          when /linux/ then "lib#{ext[:crate_name]}.so"
          when /mswin|mingw/ then "#{ext[:crate_name]}.dll"
          else "lib#{ext[:crate_name]}.so"
          end
        end

        def dst_lib_name(ext)
          case host_os
          when /darwin/
            if ext[:artifact] == :ruby_ext
              "#{ext[:crate_name]}.bundle"
            else
              "#{ext[:crate_name]}.dylib"
            end
          when /linux/ then "#{ext[:crate_name]}.so"
          when /mswin|mingw/ then "#{ext[:crate_name]}.dll"
          else "#{ext[:crate_name]}.so"
          end
        end

        def src_lib_path(ext)
          File.join(ext[:ext_dir], 'target', 'release', src_lib_name(ext))
        end

        def dst_lib_path(ext)
          File.join(ext[:ext_dir], 'lib', dst_lib_name(ext))
        end
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  exit RHDL::CLI::Tasks::NativeTask.new.probe(ARGV)
end
