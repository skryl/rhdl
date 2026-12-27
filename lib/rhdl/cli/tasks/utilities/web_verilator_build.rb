# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

module RHDL
  module CLI
    module Tasks
      # Shared build steps for the Verilator web models.
      module WebVerilatorBuild
        # Verilator can leave old translation units in --Mdir when a design
        # shrinks. Only compile sources generated for this build.
        def build_model
          Dir.mktmpdir('obj-', self::BUILD_DIR) do |dir|
            generate_verilator_cpp(dir)
            link_wasm(compile_objects(dir))
          end
        end

        def generate_verilator_cpp(obj_dir)
          puts '  Generating Verilator C++ model...'
          run_verilator(obj_dir, '--cc')
        end

        def run_verilator(obj_dir, *mode)
          run_tool!(
            'verilator',
            *mode, File.basename(self::VERILOG_FILE),
            '--top-module', self::TOP_MODULE,
            '--Mdir', obj_dir,
            '--prefix', self::VERILATOR_PREFIX,
            '--x-assign', '0',
            *self::MODEL_FLAGS,
            '--noassert',
            '-O3',
            '-Wno-fatal',
            chdir: self::VERILOG_DIR
          )
        end

        def compile_objects(obj_dir, optimization: '-O2')
          puts '  Compiling Verilator C++ to WASM objects...'
          generated_sources = Dir.glob(File.join(obj_dir, "#{self::VERILATOR_PREFIX}*.cpp")).sort
          raise "No generated Verilator C++ files found in #{obj_dir}" if generated_sources.empty?

          verilated_cpp, verilated_threads_cpp = verilated_runtime_sources
          sources = [self::WRAPPER_SOURCE, self::COMPAT_SOURCE, verilated_cpp, verilated_threads_cpp] + generated_sources
          sources.map do |source|
            object = File.join(obj_dir, "#{File.basename(source, '.cpp')}.o")
            compile_cpp_to_obj(source, object, optimization: optimization)
            object
          end
        end

        def compile_cpp_to_obj(source, object, optimization: '-O2')
          obj_dir = File.dirname(object)
          include_flags = [
            "-I#{obj_dir}",
            "-I#{File.join(resolved_verilator_root, 'include')}",
            "-I#{File.join(resolved_verilator_root, 'include', 'vltstd')}"
          ]
          run_tool!(
            'em++',
            *include_flags, *self::CXX_FLAGS,
            "-ffile-prefix-map=#{self::PROJECT_ROOT}=rhdl",
            "-ffile-prefix-map=#{obj_dir}=obj",
            "-ffile-prefix-map=#{resolved_verilator_root}=verilator",
            optimization,
            '-frtti',
            '-DVL_IGNORE_UNKNOWN_ARCH',
            '-fno-stack-protector',
            '-c', source,
            '-o', object
          )
        end

        def generate_compat_source
          source = <<~CPP
            #include <pthread.h>
            #include <sched.h>
            #include <stddef.h>

            extern "C" int pthread_getaffinity_np(pthread_t thread, size_t cpusetsize, cpu_set_t* cpuset) {
              (void)thread;
              (void)cpusetsize;
              (void)cpuset;
              return 0;
            }

            extern "C" int pthread_setaffinity_np(pthread_t thread, size_t cpusetsize, const cpu_set_t* cpuset) {
              (void)thread;
              (void)cpusetsize;
              (void)cpuset;
              return 0;
            }

            extern "C" int sched_getcpu(void) {
              return 0;
            }
          CPP
          File.write(self::COMPAT_SOURCE, source)
        end

        def link_wasm(objects, output: self::WASM_OUTPUT, optimization: '-O2')
          puts '  Linking WASM module...'
          export_flags = self::LINK_EXPORTS.flat_map { |name| ["-Wl,--export=#{name}"] }
          run_tool!(
            'em++',
            optimization,
            '-Wl,--no-entry',
            '-Wl,--export-memory',
            "-Wl,--initial-memory=#{self::INITIAL_MEMORY}",
            '-sALLOW_MEMORY_GROWTH=1',
            '-sASSERTIONS=0',
            *export_flags,
            '-o', output,
            *objects
          )
        end

        def install_wasm(dest_dir)
          FileUtils.mkdir_p(dest_dir)
          FileUtils.cp(self::WASM_OUTPUT, File.join(dest_dir, File.basename(self::WASM_OUTPUT)))
        end

        def run_tool!(*args)
          ok = system(*args)
          return if ok

          raise "Command failed: #{args.join(' ')}"
        end

        def resolved_verilator_root
          @resolved_verilator_root ||= begin
            env_root = ENV.fetch('VERILATOR_ROOT', '').strip
            if env_root.empty?
              output = `verilator -V 2>&1`
              line = output.lines.find { |entry| entry.include?('VERILATOR_ROOT') && entry.include?('=') }
              parsed = line&.split('=', 2)&.last&.strip
              parsed.nil? || parsed.empty? ? self::DEFAULT_VERILATOR_ROOT : parsed
            else
              env_root
            end
          end
        end

        def verilated_runtime_sources
          root = resolved_verilator_root
          [File.join(root, 'include', 'verilated.cpp'), File.join(root, 'include', 'verilated_threads.cpp')]
        end

        def tool_available?(tool)
          ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
            File.executable?(File.join(dir, tool))
          end
        end
      end
    end
  end
end
