# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

module RHDL
  module CLI
    module Tasks
      # The compiler crate shares Cargo's output directory across designs.
      # Serialize the final build and copy, keeping generated Rust private to
      # this invocation even if Cargo aborts.
      module WebCompilerBuild
        TARGET = 'wasm32-unknown-unknown'

        def self.build(compiler_dir:, ir_path:, destination:)
          target_dir = File.join(compiler_dir, 'target')
          FileUtils.mkdir_p(target_dir)
          FileUtils.mkdir_p(File.dirname(destination))
          Dir.mktmpdir('rhdl-aot-') do |dir|
            source = File.join(dir, 'aot_generated.rs')
            generated = system('cargo', 'run', '--locked', '--quiet', '--bin', 'aot_codegen', '--',
                               File.expand_path(ir_path), source, chdir: compiler_dir)
            raise "AOT code generation failed for #{destination}" unless generated

            File.open(File.join(target_dir, 'web-aot.lock'), 'w') do |lock|
              lock.flock(File::LOCK_EX)
              built = system({ 'RHDL_AOT_SOURCE' => source }, 'cargo', 'build', '--locked', '--release', '--lib',
                             '--target-dir', target_dir, '--target', TARGET, '--features', 'aot', chdir: compiler_dir)
              raise "Compiler WASM build failed for #{destination}" unless built

              FileUtils.cp(File.join(target_dir, TARGET, 'release', 'ir_compiler.wasm'), destination)
            end
          end
        end
      end
    end
  end
end
