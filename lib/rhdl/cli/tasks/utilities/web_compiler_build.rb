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

        # Cargo embeds dependency paths in panic locations. Pass a per-build
        # environment so installed packages don't expose the builder's home.
        def self.wasm_environment(env = ENV)
          cargo_home = File.expand_path(env.fetch('CARGO_HOME', '~/.cargo'))
          flags = env['CARGO_ENCODED_RUSTFLAGS']&.split("\x1f") || env.fetch('RUSTFLAGS', '').split
          flags << "--remap-path-prefix=#{cargo_home}=cargo"
          flags << "--remap-path-prefix=#{File.expand_path('../../../../..', __dir__)}=rhdl"
          { 'CARGO_ENCODED_RUSTFLAGS' => flags.join("\x1f") }
        end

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
              env = wasm_environment.merge('RHDL_AOT_SOURCE' => source)
              built = system(env, 'cargo', 'build', '--locked', '--release', '--lib',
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
