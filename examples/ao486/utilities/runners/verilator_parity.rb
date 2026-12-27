# frozen_string_literal: true

require 'fileutils'
require 'open3'

module RHDL
  module Examples
    module AO486
      # Public VerilatorRunner factories for comparing the staged RTL with
      # regenerated logic. Only the regenerated leg goes through firtool.
      module VerilatorParity
        def build_from_cleaned_mlir(mlir_text, work_dir:, threads: 1)
          FileUtils.mkdir_p(work_dir)
          source = File.expand_path('cpu_parity.v', work_dir)
          File.write(source, RHDL::Codegen.verilog_from_mlir(mlir_text))
          build_cpu_runner(source, work_dir, threads)
        end

        def build_from_staged_verilog(work_dir:, patch_profile: :tooling, threads: 1)
          importer = Import::CpuImporter.new(output_dir: work_dir, patch_profile: patch_profile)
          staged = importer.stage_verilog(workspace: File.expand_path('staged', work_dir))
          build_cpu_runner(staged.fetch(:wrapper_path), work_dir, threads, staged.fetch(:staged_include_dirs))
        end

        # The system top exposes the management and DDR buses directly.
        # Sample once per vector on the same model, including both clock levels.
        def run_system_vectors(wrapper_path:, work_dir:, inputs:, outputs:, vectors:)
          [inputs, outputs].each do |ports|
            raise ArgumentError, 'Expected at least one port' if ports.empty?

            ports.each do |name, width|
              unless /\A[A-Za-z_]\w*\z/.match?(name.to_s) && width.is_a?(Integer) && (1..64).cover?(width)
                raise ArgumentError, "Invalid system port #{name.inspect} with width #{width.inspect}"
              end
            end
          end

          data = vectors.map do |vector|
            inputs.map { |name, width| Integer(vector.fetch(name)) & ((1 << width) - 1) }.join(' ')
          end
          binary = build_harness('system', wrapper_path, system_driver(inputs.keys, outputs.keys), work_dir)
          stdout = run_checked(binary, stdin_data: data.join("\n"))
          samples = stdout.lines.grep(/^sample /).map do |line|
            values = line.split.drop(1)
            raise 'Incomplete Verilator sample' unless values.size == outputs.size

            outputs.keys.zip(values).to_h.transform_values { |value| Integer(value, 10) }
          end
          raise "Expected #{data.size} Verilator samples, got #{samples.size}" unless samples.size == data.size

          samples
        end

        private

        def build_cpu_runner(source, work_dir, threads, include_dirs = [])
          threads = RHDL::Codegen::Verilog::VerilogSimulator.normalize_threads(threads)
          binary = build_harness('ao486', source, verilator_harness_cpp, work_dir, include_dirs, threads)
          new(headless: true, threads: threads, parity_binary: binary)
        end

        def build_harness(top, source, driver, work_dir, include_dirs = [], threads = 1)
          FileUtils.mkdir_p(work_dir)
          cpp = File.expand_path("#{top}_tb.cpp", work_dir)
          obj = File.expand_path("#{top}_obj", work_dir)
          File.write(cpp, driver)
          run_checked('verilator', '--cc', '--top-module', top, '--threads', threads.to_s,
                      '--x-assign', '0', '--x-initial', '0', '-Wno-fatal', '-Wno-UNOPTFLAT',
                      '-Wno-PINMISSING', '-Wno-WIDTHEXPAND', '-Wno-WIDTHTRUNC',
                      *include_dirs.map { |dir| "-I#{dir}" }, '--Mdir', obj,
                      File.expand_path(source), '--exe', cpp)
          run_checked('make', '-C', obj, '-f', "V#{top}.mk")
          File.join(obj, "V#{top}")
        end

        def run_checked(*command, **options)
          stdout, stderr, status = Open3.capture3(*command, **options)
          raise "#{command.first} failed:\n#{stdout}\n#{stderr}" unless status.success?

          stdout
        end

        def system_driver(inputs, outputs)
          reads = inputs.map { |name| "if (!(std::cin >> value)) break; dut.#{name} = value;" }.join("\n")
          values = outputs.map { |name| " << ' ' << static_cast<uint64_t>(dut.#{name})" }.join
          <<~CPP
            #include "Vsystem.h"
            #include <cstdint>
            #include <iostream>

            int main(int argc, char **argv) {
              Verilated::commandArgs(argc, argv);
              Vsystem dut;
              uint64_t value;
              while (true) {
                #{reads}
                dut.eval();
                std::cout << "sample"#{values} << '\\n';
              }
              dut.final();
              return 0;
            }
          CPP
        end
      end
    end
  end
end
