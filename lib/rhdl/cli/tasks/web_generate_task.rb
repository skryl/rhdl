# frozen_string_literal: true

require 'json'
require 'digest/sha2'
require 'pathname'
require_relative '../../codegen/circt/tooling'
require_relative '../../codegen/circt/typed_view'
require 'time'
require 'base64'
require 'etc'
require_relative '../task'
require_relative '../config'
require_relative 'utilities/web_compiler_build'
require_relative '../../codegen/atomic_file'

module RHDL
  module CLI
    module Tasks
      # Task for generating web simulator artifacts (IR, sources, schematics)
      class WebGenerateTask < Task
        PROJECT_ROOT = Config.project_root
        SCRIPT_DIR = File.join(PROJECT_ROOT, 'web/assets/fixtures')
        WEB_ROOT = File.join(PROJECT_ROOT, 'web')
        PKG_DIR = File.join(WEB_ROOT, 'assets/pkg')
        SIM_DIR = File.join(PROJECT_ROOT, 'lib/rhdl/sim/native/ir')
        APPLE2_AOT_IR_PATH = File.join(SCRIPT_DIR, 'apple2', 'ir', 'apple2.rhdp')
        CPU8BIT_AOT_IR_PATH = File.join(SCRIPT_DIR, 'cpu', 'ir', 'cpu_lib_hdl.rhdp')
        MOS6502_AOT_IR_PATH = File.join(SCRIPT_DIR, 'mos6502', 'ir', 'mos6502.rhdp')
        GAMEBOY_AOT_IR_PATH = File.join(SCRIPT_DIR, 'gameboy', 'ir', 'gameboy.rhdp')
        RISCV_AOT_IR_PATH = File.join(SCRIPT_DIR, 'riscv', 'ir', 'riscv.rhdp')
        AOT_INPUTS = {
          'apple2' => [APPLE2_AOT_IR_PATH, 'ir_compiler.wasm'],
          'cpu' => [CPU8BIT_AOT_IR_PATH, 'ir_compiler_cpu.wasm'],
          'mos6502' => [MOS6502_AOT_IR_PATH, 'ir_compiler_mos6502.wasm'],
          'gameboy' => [GAMEBOY_AOT_IR_PATH, 'ir_compiler_gameboy.wasm'],
          'riscv' => [RISCV_AOT_IR_PATH, 'ir_compiler_riscv.wasm']
        }.freeze
        AUXILIARY_TOPS = { 'apple2' => 'apple2_apple2', 'gameboy' => 'game_boy_gameboy', 'riscv' => 'riscv_cpu' }.freeze
        AUXILIARY_WASM = AUXILIARY_TOPS.keys.product(%w[arcilator verilator]).map do |runner, backend|
          "#{runner}_#{backend}.wasm"
        end.freeze
        APPLE2_ROM_SOURCE = File.join(PROJECT_ROOT, 'examples/apple2/software/roms/appleiigo.rom')
        KARATEKA_MEM_SOURCE = File.join(PROJECT_ROOT, 'examples/apple2/software/disks/karateka_mem.bin')
        KARATEKA_META_SOURCE = File.join(PROJECT_ROOT, 'examples/apple2/software/disks/karateka_mem_meta.txt')
        CPU8BIT_DEFAULT_BIN_SOURCE = File.join(PROJECT_ROOT, 'examples/8bit/software/bin/conway_glider_80x24.bin')
        CPU8BIT_SOFTWARE_BIN_DIR = File.join(PROJECT_ROOT, 'examples/8bit/software/bin')
        MOS6502_DEFAULT_BIN_SOURCE = File.join(PROJECT_ROOT, 'examples/mos6502/software/disks/karateka_mem.bin')
        MOS6502_DEFAULT_SNAPSHOT_SOURCE = File.join(SCRIPT_DIR, 'apple2', 'memory', 'karateka_mem.rhdlsnap')
        GAMEBOY_ROM_DIR = File.join(PROJECT_ROOT, 'examples/gameboy/software/roms')
        SNAPSHOT_KIND = 'rhdl.apple2.ram_snapshot'
        SNAPSHOT_VERSION = 1
        RISCV_DEFAULT_BIN_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/xv6_kernel.bin')
        RISCV_DEFAULT_BIN_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'xv6_kernel.bin')
        RISCV_DEFAULT_SRCMAP_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/xv6_kernel_srcmap.json')
        RISCV_DEFAULT_SRCMAP_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'xv6_kernel_srcmap.json')
        RISCV_DEFAULT_DISK_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/xv6_fs.img')
        RISCV_DEFAULT_DISK_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'xv6_fs.img')
        RISCV_LINUX_SRCMAP_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/linux_kernel_srcmap.json')
        RISCV_LINUX_SRCMAP_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'linux_kernel_srcmap.json')
        RISCV_LINUX_KERNEL_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/linux_kernel.bin')
        RISCV_LINUX_KERNEL_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'linux_kernel.bin')
        RISCV_LINUX_INITRAMFS_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/linux_initramfs.cpio')
        RISCV_LINUX_INITRAMFS_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'linux_initramfs.cpio')
        RISCV_LINUX_DTB_SOURCE = File.join(PROJECT_ROOT, 'examples/riscv/software/bin/linux_virt.dtb')
        RISCV_LINUX_DTB_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'linux_virt.dtb')
        RISCV_LINUX_BOOTSTRAP_ASSET = File.join(SCRIPT_DIR, 'riscv', 'software', 'bin', 'linux_bootstrap.bin')
        DEFAULT_KARATEKA_PC = 0xB82A
        DEFAULT_BIN_ASSETS = [
          {
            src: CPU8BIT_DEFAULT_BIN_SOURCE,
            dst: File.join(SCRIPT_DIR, 'cpu', 'software', 'conway_glider_80x24.bin')
          },
          {
            src: MOS6502_DEFAULT_BIN_SOURCE,
            dst: File.join(SCRIPT_DIR, 'mos6502', 'memory', 'karateka_mem.bin')
          },
          {
            src: MOS6502_DEFAULT_SNAPSHOT_SOURCE,
            dst: File.join(SCRIPT_DIR, 'mos6502', 'memory', 'karateka_mem.rhdlsnap')
          },
          {
            src: File.join(GAMEBOY_ROM_DIR, 'dmg_boot.bin'),
            dst: File.join(SCRIPT_DIR, 'gameboy', 'roms', 'dmg_boot.bin')
          },
          {
            src: File.join(GAMEBOY_ROM_DIR, 'pop.gb'),
            dst: File.join(SCRIPT_DIR, 'gameboy', 'roms', 'pop.gb')
          }
        ].freeze

        $LOAD_PATH.unshift(File.join(PROJECT_ROOT, 'lib'))
        require 'rhdl'

        def run
          ensure_dir(SCRIPT_DIR)

          runner_exports.each do |runner|
            generate_runner_assets(runner)
          end

          ensure_wasm_backends_built
          write_runner_preset_module(runner_configs)
          generate_apple2_memory_assets
          generate_runner_default_bin_assets
          write_memory_dump_asset_module

          puts 'Web artifact generation complete.'
        end

        def run_mruby
          ensure_dir(PKG_DIR)
          build_mruby_wasm
          build_mirb_worker_asset
        end

        def run_verify
          ensure_aot_ir_inputs
          unless wasm_backends_built?
            raise 'Checked-in CIRCT WASM binaries are missing or stale. Run bundle exec rake web:build and commit the binaries and stamp.'
          end

          script = File.join(WEB_ROOT, 'tools', 'verify_simulators.ts')
          args = AOT_INPUTS.values.flat_map { |path, binary| [path, File.join(PKG_DIR, binary)] }
          raise 'CIRCT WASM verification failed' unless run_command('bun', script, *args)
        end

        # A benchmark can build a single backend without rebuilding the
        # other boards. It cannot certify the full distribution stamp.
        def build_runner_compiler(id)
          path, artifact = AOT_INPUTS.fetch(id)
          prepare_runner_plan(id, path)
          build_compiler_aot_wasm(ir_path: path, artifact: artifact)
        end

        def run_build(regenerate: true)
          ensure_aot_ir_inputs if regenerate
          inputs = wasm_inputs
          build_wasm_backends
          # A long build can span several edits. Never associate binaries
          # compiled from an older revision with the new source hashes.
          raise 'WASM inputs changed during compilation. Run web:build again.' unless inputs == wasm_inputs

          mark_wasm_build_complete!(inputs)
          puts 'Web WASM build complete.'
        end

        private

        def run_command(*args, chdir: nil)
          if chdir
            Dir.chdir(chdir) { system(*args) }
          else
            system(*args)
          end
        end

        def ensure_wasm_backends_built
          if wasm_backends_built?
            puts 'Web WASM build already completed; skipping build.'
          else
            puts 'Web WASM binaries are missing or out of date. Rebuilding...'
            run_build(regenerate: false)
          end
        end

        def wasm_backends_built?
          stamp = JSON.parse(File.read(WASM_BUILD_STAMP_PATH))
          stamp.is_a?(Hash) && stamp['inputs'] == wasm_inputs && stamp['outputs'] == wasm_outputs
        rescue Errno::ENOENT, JSON::ParserError
          false
        end

        # Use content, including shared Rust sources and regenerated payloads.
        # Checkout timestamps have no relationship to the binary's provenance.
        def wasm_inputs
          paths = Dir.glob(['common/**/*.rs', 'gameboy_wasm/*.{rs,cpp}', '{ir_interpreter,ir_compiler}/{src/**/*.rs,build.rs,Cargo.toml,Cargo.lock}'],
                           base: SIM_DIR).sort
          inputs = paths.to_h { |path| [path, Digest::SHA256.file(File.join(SIM_DIR, path)).hexdigest] }
          AOT_INPUTS.each { |id, (path, _)| inputs["design/#{id}"] = Digest::SHA256.file(path).hexdigest }
          # Auxiliary simulators consume the hierarchy and their own wrapper
          # sources. A change there need not change the Rust plan.
          runner_exports.each do |runner|
            id = runner[:id]
            next unless AUXILIARY_TOPS.key?(id)

            mlir = load_runner_top_class(runner).to_mlir_hierarchy(top_name: AUXILIARY_TOPS.fetch(id))
            inputs["hierarchy/#{id}"] = Digest::SHA256.hexdigest(mlir)
          end
          wrappers = ['lib/rhdl/cli/tasks/web_generate_task.rb',
                      'lib/rhdl/cli/tasks/utilities/web_*_build.rb',
                      'lib/rhdl/cli/tasks/utilities/gameboy_schedule/*.rb',
                      'examples/riscv/utilities/runners/hdl_*.h']
          # Arcilator also runs the native CIRCT host after the hierarchy
          # export. Keep its source list in sync with native build receipts.
          root = Pathname.new(PROJECT_ROOT)
          arc_sources = RHDL::Codegen::CIRCT::Tooling::ARC_SOURCES.map do |source|
            Pathname.new(source).relative_path_from(root).to_s
          end
          (Dir.glob(wrappers, base: PROJECT_ROOT) + arc_sources).sort.each do |path|
            inputs[path] = Digest::SHA256.file(File.join(PROJECT_ROOT, path)).hexdigest
          end
          inputs['circt'] = RHDL::Codegen::CIRCT::Verifier::RELEASE
          inputs
        end

        def wasm_outputs
          names = ['ir_interpreter.wasm', *AOT_INPUTS.values.map(&:last), *AUXILIARY_WASM]
          names.to_h { |name| [name, Digest::SHA256.file(File.join(PKG_DIR, name)).hexdigest] }
        end

        def mark_wasm_build_complete!(inputs)
          ensure_dir(PKG_DIR)
          stamp = { 'rustc' => IO.popen(%w[rustc --version], &:read).strip,
                    'inputs' => inputs, 'outputs' => wasm_outputs }
          RHDL::Codegen::AtomicFile.write(WASM_BUILD_STAMP_PATH) do |file|
            file.puts JSON.pretty_generate(stamp)
          end
        end

        def build_wasm_backends
          puts 'Building web WASM artifacts...'
          ensure_dir(PKG_DIR)
          copy_ghostty_web_assets
          copy_vim_wasm_assets
          raise 'Failed to install wasm32-unknown-unknown' unless run_rustup_target_add!

          # The browser supports the interpreter and design-specific AOT builds.
          # The native Cranelift JIT does not support wasm32-unknown-unknown.
          build_wasm_backend(crate_dir: File.join(SIM_DIR, 'ir_interpreter'), artifact: 'ir_interpreter.wasm')
          AOT_INPUTS.each_value do |path, artifact|
            build_compiler_aot_wasm(ir_path: path, artifact: artifact)
          end

          build_arcilator_wasm
          build_verilator_wasm
          raise 'Failed to build Game Boy WASM models' unless build_gameboy_wasm
        end

        def build_gameboy_wasm
          require_relative 'utilities/web_gameboy_build'
          WebGameBoyBuild.build(dest_dir: PKG_DIR)
        end

        def build_arcilator_wasm
          raise 'Failed to build apple2_arcilator.wasm' unless build_apple2_arcilator_wasm
          raise 'Failed to build riscv_arcilator.wasm' unless build_riscv_arcilator_wasm
        end

        def build_apple2_arcilator_wasm
          require_relative 'utilities/web_apple2_arcilator_build'
          WebApple2ArcilatorBuild.build(dest_dir: PKG_DIR)
        end

        def build_riscv_arcilator_wasm
          require_relative 'utilities/web_riscv_arcilator_build'
          WebRiscvArcilatorBuild.build(dest_dir: PKG_DIR)
        end

        def build_verilator_wasm
          raise 'Failed to build apple2_verilator.wasm' unless build_apple2_verilator_wasm
          raise 'Failed to build riscv_verilator.wasm' unless build_riscv_verilator_wasm
        end

        def build_apple2_verilator_wasm
          require_relative 'utilities/web_apple2_verilator_build'
          WebApple2VerilatorBuild.build(dest_dir: PKG_DIR)
        end

        def build_riscv_verilator_wasm
          require_relative 'utilities/web_riscv_verilator_build'
          WebRiscvVerilatorBuild.build(dest_dir: PKG_DIR)
        end

        def build_mruby_wasm
          raise 'emcc not found. Install Emscripten to build mruby.' unless command_available?('emcc')

          ensure_dir(File.join(PROJECT_ROOT, 'tmp'))
          source_dir = File.join(PROJECT_ROOT, 'tmp', "mruby-#{MRUBY_VERSION}")
          source_git_dir = File.join(source_dir, '.git')

          unless File.directory?(source_git_dir)
            FileUtils.rm_rf(source_dir)
            puts "Cloning mruby #{MRUBY_VERSION} into #{source_dir}"
            cloned = run_command(
              'git', 'clone', '--depth', '1', '--branch', MRUBY_VERSION, MRUBY_REPO, source_dir,
              chdir: PROJECT_ROOT
            )
            raise "Failed to clone mruby #{MRUBY_VERSION}" unless cloned
          end

          config_path = write_mruby_emscripten_config(source_dir)
          config_relative_path = config_path.sub(%r{\A#{Regexp.escape(source_dir)}/?}, '')

          # The mruby linker embeds Ruby source files, which are not listed
          # as build dependencies by its upstream Rake tasks. Always relink.
          bin_dir = File.join(source_dir, 'build', 'emscripten', 'bin')
          FileUtils.rm_f(%w[mirb mruby].map { |name| File.join(bin_dir, name) })
          puts 'Building mruby -> mruby.js/mruby.wasm + mirb.js/mirb.wasm'
          jobs = Etc.respond_to?(:nprocessors) ? Etc.nprocessors : 4
          ok = run_command(
            'rake', "MRUBY_CONFIG=#{config_relative_path}", "-j#{jobs}",
            chdir: source_dir
          )
          raise 'mruby WASM build failed' unless ok

          js_src = File.join(source_dir, 'build', 'emscripten', 'bin', 'mruby')
          wasm_src = File.join(source_dir, 'build', 'emscripten', 'bin', 'mruby.wasm')
          mirb_js_src = File.join(source_dir, 'build', 'emscripten', 'bin', 'mirb')
          mirb_wasm_src = File.join(source_dir, 'build', 'emscripten', 'bin', 'mirb.wasm')
          unless File.file?(js_src) && File.file?(wasm_src) && File.file?(mirb_js_src) && File.file?(mirb_wasm_src)
            raise "Expected mruby WASM outputs not found in #{bin_dir}"
          end

          js_out = File.join(PKG_DIR, 'mruby.js')
          wasm_out = File.join(PKG_DIR, 'mruby.wasm')
          mirb_js_out = File.join(PKG_DIR, 'mirb.js')
          mirb_wasm_out = File.join(PKG_DIR, 'mirb.wasm')
          version_out = File.join(PKG_DIR, 'mruby.version.json')

          FileUtils.cp(js_src, js_out)
          FileUtils.cp(wasm_src, wasm_out)
          FileUtils.cp(mirb_js_src, mirb_js_out)
          FileUtils.cp(mirb_wasm_src, mirb_wasm_out)
          File.chmod(0o644, js_out) if File.file?(js_out)
          File.chmod(0o644, wasm_out) if File.file?(wasm_out)
          File.chmod(0o644, mirb_js_out) if File.file?(mirb_js_out)
          File.chmod(0o644, mirb_wasm_out) if File.file?(mirb_wasm_out)

          metadata = {
            name: 'mruby',
            version: MRUBY_VERSION,
            source: MRUBY_REPO,
            builtAtUtc: Time.now.utc.iso8601,
            binaries: %w[mruby mirb],
            embedded: {
              rhdl: true,
              files: %w[/rhdl.rb /rhdl]
            }
          }
          File.write(version_out, JSON.pretty_generate(metadata) + "\n")

          puts "Wrote #{js_out}"
          puts "Wrote #{wasm_out}"
          puts "Wrote #{mirb_js_out}"
          puts "Wrote #{mirb_wasm_out}"
          puts "Wrote #{version_out}"
        end

        def build_mirb_worker_asset
          raise 'Bun is required to build the mirb worker' unless command_available?('bun')

          source = File.join(WEB_ROOT, 'app', 'components', 'terminal', 'workers', 'mirb_worker.ts')
          out = File.join(PKG_DIR, 'mirb_worker.js')

          ok = run_command(
            'bun', 'build', source, '--target=browser', '--format=esm', '--outfile', out,
            chdir: PROJECT_ROOT
          )
          raise 'mirb worker asset build failed' unless ok

          File.chmod(0o644, out) if File.file?(out)
          puts "Wrote #{out}"
        end

        def mruby_artifacts_embed_rhdl?
          metadata_path = File.join(PKG_DIR, 'mruby.version.json')
          return false unless File.file?(metadata_path)

          metadata = JSON.parse(File.read(metadata_path))
          embedded = metadata['embedded']
          embedded.is_a?(Hash) && embedded['rhdl'] == true
        rescue StandardError
          false
        end

        def write_mruby_emscripten_config(source_dir)
          config_path = File.join(source_dir, MRUBY_EMSCRIPTEN_CONFIG_RELATIVE_PATH)
          # mruby has no RubyGems or checkout loader. Mount each gem's Ruby
          # files at the same require paths used by installed gems. Exclude
          # native builds and the workspace-only lib/rhdl.rb entrypoint.
          gem_dirs = File.join(PROJECT_ROOT, 'packages', 'circt-rb', 'gems')
          sources = {}
          Dir.glob(File.join(gem_dirs, '*', 'lib')).sort.each do |lib_dir|
            Dir.glob('**/*.rb', base: lib_dir).each do |path|
              raise "Duplicate mruby load path: #{path}" if sources.key?(path)

              sources[path] = File.join(lib_dir, path)
            end
          end
          raise 'Missing circt-rb sources for the Ruby terminal' unless sources.key?('rhdl.rb')

          content_lines = [
            '# Auto-generated by RHDL web build. Do not edit manually.',
            "MRuby::CrossBuild.new('emscripten') do |conf|",
            '  conf.toolchain :emscripten',
            '',
            "  conf.gembox 'stdlib'",
            "  conf.gembox 'stdlib-ext'",
            "  conf.gembox 'stdlib-io'",
            "  conf.gembox 'math'",
            "  conf.gembox 'metaprog'",
            "  conf.gem :core => 'mruby-bin-mirb'",
            "  conf.gem :core => 'mruby-bin-mruby'",
            '',
            "  conf.linker.flags << '-sFORCE_FILESYSTEM=1'",
            "  conf.linker.flags << %q{-sEXPORTED_RUNTIME_METHODS=['callMain']}"
          ]

          if File.file?(File.join(MRUBY_REQUIRE_SHIM_GEM_PATH, 'mrbgem.rake'))
            content_lines << "  conf.gem #{MRUBY_REQUIRE_SHIM_GEM_PATH.inspect}"
          else
            warn "WARNING: missing mruby require shim gem at #{MRUBY_REQUIRE_SHIM_GEM_PATH}; require will be unavailable in mirb"
          end

          sources.sort.each do |path, source|
            spec = "#{source}@/#{path}"
            content_lines << "  conf.linker.flags << '--embed-file'"
            content_lines << "  conf.linker.flags << #{spec.inspect}"
          end

          content_lines << 'end'
          File.write(config_path, content_lines.join("\n") + "\n")
          config_path
        end

        def copy_vim_wasm_assets
          package_dir = File.join(WEB_ROOT, 'node_modules', 'vim-wasm')
          unless File.directory?(package_dir)
            warn "WARNING: vim-wasm npm package not found at #{package_dir}; run `cd web && npm install`"
            return
          end

          assets = {
            'vim.js' => 'vim.js',
            'vim.wasm' => 'vim.wasm',
            'vim.data' => 'vim.data',
            'vimwasm.js' => 'vimwasm.js',
            'vimwasm.js.map' => 'vimwasm.js.map'
          }

          missing = assets.keys.reject { |name| File.file?(File.join(package_dir, name)) }
          unless missing.empty?
            warn "WARNING: vim-wasm assets missing: #{missing.join(', ')}"
            return
          end

          assets.each do |src_name, dst_name|
            src = File.join(package_dir, src_name)
            dst = File.join(PKG_DIR, dst_name)
            FileUtils.cp(src, dst)
            File.chmod(0o644, dst) if File.file?(dst)
            puts "Wrote #{dst}"
          end
        end

        def copy_ghostty_web_assets
          package_dir = File.join(WEB_ROOT, 'node_modules', 'ghostty-web', 'dist')
          unless File.directory?(package_dir)
            warn "WARNING: ghostty-web npm package not found at #{package_dir}; run `cd web && npm install`"
            return
          end

          assets = {
            'ghostty-web.js' => 'ghostty-web.js',
            'ghostty-vt.wasm' => 'ghostty-vt.wasm'
          }
          vite_external_assets = Dir.glob(File.join(package_dir, '__vite-browser-external-*.js')).sort
          vite_external_assets.each do |path|
            name = File.basename(path)
            assets[name] = name
          end

          missing = assets.keys.reject { |name| File.file?(File.join(package_dir, name)) }
          unless missing.empty?
            warn "WARNING: ghostty-web assets missing: #{missing.join(', ')}"
            return
          end

          assets.each do |src_name, dst_name|
            src = File.join(package_dir, src_name)
            dst = File.join(PKG_DIR, dst_name)
            FileUtils.cp(src, dst)
            File.chmod(0o644, dst) if File.file?(dst)
            puts "Wrote #{dst}"
          end
        end

        def ensure_aot_ir_inputs
          AOT_INPUTS.each { |id, (path, _)| prepare_runner_plan(id, path) }
        end

        def prepare_runner_plan(id, path)
          runner = runner_exports.find { |item| item.fetch(:id) == id }
          raise ArgumentError, "No fixture for #{id}" unless runner

          metadata = runner.fetch(:sim_ir)
          raise "Inconsistent AOT fixture path for #{id}" unless path == plan_path(metadata)

          write_model(load_runner_top_class(runner).to_circt_design, metadata)
        end

        def command_available?(command)
          ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |path|
            candidate = File.join(path, command.to_s)
            File.file?(candidate) && File.executable?(candidate)
          end
        end

        def run_rustup_target_add!
          run_command('rustup', 'target', 'add', 'wasm32-unknown-unknown')
        end

        def build_wasm_backend(crate_dir:, artifact:)
          crate_name = File.basename(crate_dir)
          puts "Building #{crate_name} -> #{artifact}"
          built = run_command(WebCompilerBuild.wasm_environment, 'cargo', 'build', '--locked', '--release', '--lib',
                              '--target', WebCompilerBuild::TARGET,
                              '--target-dir', File.join(crate_dir, 'target'), chdir: crate_dir)
          raise "Failed to build #{crate_name} for #{artifact}" unless built

          src = File.join(crate_dir, 'target', 'wasm32-unknown-unknown', 'release', "#{crate_name}.wasm")
          FileUtils.cp(src, File.join(PKG_DIR, artifact))
        end

        def build_compiler_aot_wasm(ir_path:, artifact:)
          puts "Building ir_compiler -> #{artifact}"
          WebCompilerBuild.build(compiler_dir: File.join(SIM_DIR, 'ir_compiler'), ir_path: ir_path,
                                 destination: File.join(PKG_DIR, artifact))
        end

        def generate_apple2_memory_assets
          puts 'Generating web memory assets for apple2...'
          memory_dir = File.join(SCRIPT_DIR, 'apple2', 'memory')
          ensure_dir(memory_dir)

          copy_required_file(APPLE2_ROM_SOURCE, File.join(memory_dir, 'appleiigo.rom'))
          copy_required_file(KARATEKA_MEM_SOURCE, File.join(memory_dir, 'karateka_mem.bin'))
          copy_required_file(KARATEKA_META_SOURCE, File.join(memory_dir, 'karateka_mem_meta.txt'))
          write_karateka_snapshot(memory_dir)
        end

        def generate_runner_default_bin_assets
          puts 'Generating web default binary assets...'
          assets = (DEFAULT_BIN_ASSETS + cpu8bit_software_bin_assets)
            .uniq { |entry| entry[:dst] }
          assets.each do |asset|
            ensure_dir(File.dirname(asset[:dst]))
            copy_required_file(asset[:src], asset[:dst])
          end

          copy_optional_file(
            RISCV_DEFAULT_BIN_SOURCE,
            RISCV_DEFAULT_BIN_ASSET
          )
          copy_optional_file(
            RISCV_DEFAULT_SRCMAP_SOURCE,
            RISCV_DEFAULT_SRCMAP_ASSET
          )
          copy_optional_file(
            RISCV_DEFAULT_DISK_SOURCE,
            RISCV_DEFAULT_DISK_ASSET
          )
          copy_optional_file(
            RISCV_LINUX_SRCMAP_SOURCE,
            RISCV_LINUX_SRCMAP_ASSET
          )
          copy_optional_file(
            RISCV_LINUX_KERNEL_SOURCE,
            RISCV_LINUX_KERNEL_ASSET
          )
          copy_optional_file(
            RISCV_LINUX_INITRAMFS_SOURCE,
            RISCV_LINUX_INITRAMFS_ASSET
          )
          copy_optional_file(
            RISCV_LINUX_DTB_SOURCE,
            RISCV_LINUX_DTB_ASSET
          )
          generate_riscv_linux_bootstrap_asset
        end

        def generate_riscv_linux_bootstrap_asset
          require File.join(PROJECT_ROOT, 'examples/riscv/utilities/runners/headless_runner')

          runner_class = RHDL::Examples::RISCV::HeadlessRunner
          builder = runner_class.allocate
          kernel_addr = runner_class::LINUX_KERNEL_LOAD_ADDR
          dtb_addr = runner_class::LINUX_DTB_LOAD_ADDR
          bootstrap_addr = builder.send(:linux_bootstrap_addr, kernel_addr)
          payload = builder.send(
            :build_linux_bootstrap_program,
            hart_id: runner_class::LINUX_BOOT_HART_ID,
            dtb_pointer: dtb_addr,
            entry_pc: kernel_addr
          )

          ensure_dir(File.dirname(RISCV_LINUX_BOOTSTRAP_ASSET))
          File.binwrite(RISCV_LINUX_BOOTSTRAP_ASSET, payload)
          puts "Wrote #{RISCV_LINUX_BOOTSTRAP_ASSET} (entry=0x#{format('%08x', bootstrap_addr)})"
        rescue StandardError => e
          warn "WARNING: failed to generate optional Linux bootstrap asset: #{e.message}"
        end

        def cpu8bit_software_bin_assets
          Dir.glob(File.join(CPU8BIT_SOFTWARE_BIN_DIR, '*.bin')).sort.map do |src|
            {
              src: src,
              dst: File.join(SCRIPT_DIR, 'cpu', 'software', File.basename(src))
            }
          end
        end

        def copy_required_file(src, dst)
          raise "Missing source asset: #{src}" unless File.file?(src)

          FileUtils.cp(src, dst)
          puts "Wrote #{dst}"
        end

        def copy_optional_file(src, dst)
          return warn "WARNING: skipping optional asset (missing): #{src}" unless File.file?(src)

          ensure_dir(File.dirname(dst))
          FileUtils.cp(src, dst)
          puts "Wrote #{dst}"
        end

        def parse_pc_from_meta(text)
          match = text.to_s.match(/PC at dump:\s*\$([0-9A-Fa-f]{1,4})/)
          return nil unless match

          match[1].to_i(16) & 0xFFFF
        end

        def write_karateka_snapshot(memory_dir)
          bin_path = File.join(memory_dir, 'karateka_mem.bin')
          meta_path = File.join(memory_dir, 'karateka_mem_meta.txt')
          snapshot_path = File.join(memory_dir, 'karateka_mem.rhdlsnap')

          bytes = File.binread(bin_path)
          meta = File.file?(meta_path) ? File.read(meta_path) : ''
          start_pc = parse_pc_from_meta(meta) || DEFAULT_KARATEKA_PC
          now = Time.now.utc

          payload = {
            kind: SNAPSHOT_KIND,
            version: SNAPSHOT_VERSION,
            label: "Karateka dump (PC=$#{format('%04X', start_pc)})",
            offset: 0,
            length: bytes.bytesize,
            savedAtMs: (now.to_f * 1000).to_i,
            savedAtIso: now.iso8601,
            startPc: start_pc,
            dataB64: Base64.strict_encode64(bytes),
            sourceBin: './assets/fixtures/apple2/memory/karateka_mem.bin',
            sourceMeta: './assets/fixtures/apple2/memory/karateka_mem_meta.txt',
            notes: meta
          }

          File.write(snapshot_path, JSON.pretty_generate(payload))
          puts "Wrote #{snapshot_path}"
        end

        def generate_runner_assets(runner)
          puts "Generating web artifacts for #{runner[:id]}..."
          ensure_dir(File.dirname(runner[:sim_ir]))
          top_class = load_runner_top_class(runner)

          design = top_class.to_circt_design
          flat_ir = write_model(design, runner[:sim_ir])

          hier_ir_hash = RHDL::Codegen::Schematic.hierarchical_ir_hash(top_class: top_class, design: design)
          File.write(runner[:hier_ir], JSON.generate(hier_ir_hash, max_nesting: false))
          puts "Wrote #{runner[:hier_ir]}"

          source_bundle = build_source_bundle(top_class, runner[:id], design: design)
          File.write(runner[:source_output], JSON.pretty_generate(source_bundle, { max_nesting: false }))
          puts "Wrote #{runner[:source_output]} (#{Array(source_bundle[:components]).length} components)"
          write_component_source_files(runner: runner, bundle: source_bundle)

          schematic_bundle = RHDL::Codegen::Schematic.bundle(
            top_class: top_class, design: design, sim_ir: flat_ir, hierarchy: hier_ir_hash, runner: runner[:id]
          )
          File.write(runner[:schematic_output], JSON.pretty_generate(schematic_bundle, { max_nesting: false }))
          puts "Wrote #{runner[:schematic_output]} (#{Array(schematic_bundle[:components]).length} component scopes)"
          puts
        end

        def load_runner_top_class(runner)
          runner[:requires].each { |file_path| require file_path }
          constantize(runner[:top_class_name])
        end

        def build_source_bundle(top_class, runner_id, design: top_class.to_circt_design)
          RHDL::Codegen::Source.bundle(top_class, runner: runner_id, relative_to: PROJECT_ROOT, design: design)
        end

        def write_component_source_files(runner:, bundle:)
          runner_dir = File.join(SCRIPT_DIR, runner[:id])
          ruby_dir = File.join(runner_dir, 'ruby')
          verilog_dir = File.join(runner_dir, 'verilog')
          ensure_dir(runner_dir)
          FileUtils.rm_rf(ruby_dir)
          FileUtils.rm_rf(verilog_dir)
          ensure_dir(ruby_dir)
          ensure_dir(verilog_dir)

          components = Array(bundle[:components])
          counts = components.map { |entry| entry[:component_class].to_s }.tally
          components.each do |entry|
            class_name = entry[:component_class].to_s
            label = counts[class_name] > 1 ? "#{class_name}_#{entry[:module_name]}" : class_name
            slug = normalize_component_slug(label)

            rhdl_source = entry[:rhdl_source].to_s
            File.write(File.join(ruby_dir, "#{slug}.rb"), rhdl_source) unless rhdl_source.empty?

            verilog_source = entry[:verilog_source].to_s
            File.write(File.join(verilog_dir, "#{slug}.v"), verilog_source) unless verilog_source.empty?
          end

          puts "Wrote #{ruby_dir} and #{verilog_dir}"
        end

        def normalize_component_slug(value, fallback = 'component')
          token = value.to_s.strip
          token = fallback if token.empty?
          token = token.gsub(/[^a-zA-Z0-9]+/, '_')
          token = token.gsub(/\A_+|_+\z/, '')
          token = fallback if token.empty?
          token.downcase
        end

        def plan_path(metadata)
          raise ArgumentError, "Expected JSON metadata path #{metadata}" unless metadata.end_with?('.json')

          metadata.delete_suffix('.json') + '.rhdp'
        end

        # An AOT and the interpreter can consume the same host-built Rust
        # plan. The explorer needs only named signals and the clock list.
        def write_model(design, metadata)
          path = plan_path(metadata)
          ensure_dir(File.dirname(path))
          model = RHDL::Sim::Native::IR.compiled_model(design, backend: :compiler, target: WebCompilerBuild::TARGET)
          RHDL::Codegen::AtomicFile.write(path) do |io|
            io.binmode
            IO.copy_stream(model.path, io)
          end
          view = RHDL::Codegen::CIRCT::TypedView.lower(design)
          relative = Pathname.new(path).relative_path_from(Pathname.new(WEB_ROOT))
          descriptor = model.manifest.slice('model_id', 'abi', 'sha256', 'target', 'profile', 'mlir_sha256')
          descriptor['path'] = "./#{relative}"
          signal = ->(item) { { name: item.name.to_s, width: item.width } }
          info = {
            rhdl_model: descriptor, name: view.name,
            ports: view.ports.map { |port| signal.call(port).merge(direction: port.direction.to_s) },
            nets: view.nets.map(&signal), regs: view.regs.map(&signal),
            processes: view.processes.map(&:clock).compact.uniq.map { |clock| { clocked: true, clock: clock } }
          }
          RHDL::Codegen::AtomicFile.write(metadata) { |io| io.write(JSON.generate(info)) }
          puts "Wrote #{path} (#{model.model_id}) and #{metadata}"
          view
        end

        def simulator_manifest(config)
          id = config.fetch(:id)
          model_name = id == 'riscv_linux' ? 'riscv' : id
          preset = config.fetch(:preset)
          path = web_asset_path_to_disk(preset.fetch('simIrPath'), config.fetch(:config_path), 'simIrPath')
          plan = JSON.parse(File.read(path)).fetch('rhdl_model')
          stamp = JSON.parse(File.read(WASM_BUILD_STAMP_PATH))
          inputs = stamp.fetch('inputs')
          unless inputs.fetch("design/#{model_name}") == plan.fetch('sha256')
            raise "Stale Rust model for #{id}"
          end
          outputs = stamp.fetch('outputs')
          files = { 'interpreter' => 'ir_interpreter.wasm', 'compiler' => AOT_INPUTS.fetch(model_name).last }
          if AUXILIARY_TOPS.key?(model_name)
            %w[arcilator verilator].each { |name| files[name] = "#{model_name}_#{name}.wasm" }
          end
          files.transform_values do |file|
            { 'path' => "./assets/pkg/#{file}", 'sha256' => outputs.fetch(file), 'model_id' => plan.fetch('model_id') }
          end
        end

        def constantize(name)
          name.split('::').reject(&:empty?).inject(Object) { |scope, const_name| scope.const_get(const_name) }
        end

        def runner_configs
          @runner_configs ||= load_runner_configs
        end

        def runner_exports
          @runner_exports ||= runner_configs.filter_map do |config|
            preset = config[:preset]
            next if preset['usesManualIr']

            {
              id: config[:id],
              top_class_name: config[:top_class_name],
              requires: config[:requires],
              source_output: web_asset_path_to_disk(preset.fetch('sourceBundlePath'), config[:config_path], 'sourceBundlePath'),
              sim_ir: web_asset_path_to_disk(preset.fetch('simIrPath'), config[:config_path], 'simIrPath'),
              hier_ir: web_asset_path_to_disk(preset.fetch('explorerIrPath'), config[:config_path], 'explorerIrPath'),
              schematic_output: web_asset_path_to_disk(preset.fetch('schematicPath'), config[:config_path], 'schematicPath')
            }
          end
        end

        def load_runner_configs
          RUNNER_CONFIG_PATHS.map { |path| load_runner_config(path) }
        end

        def load_runner_config(config_path)
          raise "Missing runner config: #{config_path}" unless File.file?(config_path)

          raw = JSON.parse(File.read(config_path))
          runner = raw.fetch('runner') do
            raise "Runner config #{config_path} is missing top-level key: runner"
          end

          id = String(runner.fetch('id')).strip
          raise "Runner config #{config_path} has empty runner.id" if id.empty?

          label = String(runner.fetch('label')).strip
          raise "Runner config #{config_path} has empty runner.label" if label.empty?

          top_class_name = String(runner.fetch('topClassName')).strip
          raise "Runner config #{config_path} has empty runner.topClassName" if top_class_name.empty?

          requires = Array(runner.fetch('requires')).map do |raw_path|
            resolved = File.expand_path(raw_path.to_s, PROJECT_ROOT)
            raise "Runner config #{config_path} has missing require file: #{raw_path}" unless File.file?("#{resolved}.rb") || File.file?(resolved)

            resolved
          end

          if requires.empty?
            raise "Runner config #{config_path} must include at least one runner.requires path"
          end

          preset = runner.each_with_object({}) do |(key, value), acc|
            next if %w[order default topClassName requires].include?(key)

            acc[key] = value
          end
          preset['id'] = id
          preset['label'] = label
          preset['usesManualIr'] = !!preset['usesManualIr']
          preset['preferredTab'] = String(preset['preferredTab'] || 'vcdTab')
          preset['enableApple2Ui'] = !!preset['enableApple2Ui']

          unless preset['usesManualIr']
            %w[simIrPath explorerIrPath sourceBundlePath schematicPath].each do |required_key|
              value = String(preset[required_key] || '').strip
              raise "Runner config #{config_path} missing runner.#{required_key}" if value.empty?
            end
          end

          {
            id: id,
            order: normalize_runner_order(runner['order']),
            default: runner['default'] == true,
            top_class_name: top_class_name,
            requires: requires,
            preset: preset,
            config_path: config_path
          }
        end

        def normalize_runner_order(value)
          return 1000 if value.nil?

          Integer(value)
        rescue StandardError
          raise "Runner config has non-integer runner.order: #{value.inspect}"
        end

        def web_asset_path_to_disk(web_path, config_path, key_name)
          normalized = String(web_path || '').strip.sub(%r{\A\./}, '')
          unless normalized.start_with?('assets/fixtures/')
            raise "Runner config #{config_path} has invalid #{key_name}: #{web_path.inspect} (expected ./assets/fixtures/...)"
          end

          File.join(WEB_ROOT, normalized)
        end

        def write_runner_preset_module(configs)
          ordered = configs.sort_by { |config| [config[:order], config[:id]] }
          presets = {}
          ordered.each do |config|
            preset = config.fetch(:preset).dup
            preset['simulators'] = simulator_manifest(config) unless preset['usesManualIr']
            presets[config[:id]] = preset
          end

          runner_order = ordered.map { |config| config[:id] }
          default_runner_id = ordered.find { |config| config[:default] }&.dig(:id) || runner_order.first

          content = <<~MJS
            // Auto-generated by `rake web:generate`. Do not edit manually.
            export const GENERATED_RUNNER_PRESETS = Object.freeze(#{JSON.pretty_generate(presets)});
            export const GENERATED_RUNNER_ORDER = Object.freeze(#{JSON.generate(runner_order)});
            export const GENERATED_DEFAULT_RUNNER_ID = #{JSON.generate(default_runner_id)};
          MJS

          write_generated_module_pair(
            mjs_path: RUNNER_PRESET_MODULE_MJS_PATH,
            ts_path: RUNNER_PRESET_MODULE_TS_PATH,
            content: content
          )
        end

        def collect_memory_dump_asset_paths
          Dir.glob(File.join(ASSET_ROOT, '**', '*')).filter_map do |path|
            next unless File.file?(path)

            ext = File.extname(path).downcase
            next unless DUMP_ASSET_EXTENSIONS.include?(ext)

            relative = path.sub(%r{\A#{Regexp.escape(WEB_ROOT)}/}, '')
            "./#{relative}"
          end.sort
        end

        def write_memory_dump_asset_module
          asset_paths = collect_memory_dump_asset_paths
          content = <<~MJS
            // Auto-generated by `rake web:generate`. Do not edit manually.
            export const GENERATED_MEMORY_DUMP_ASSET_FILES = Object.freeze(#{JSON.pretty_generate(asset_paths)});
          MJS

          write_generated_module_pair(
            mjs_path: MEMORY_DUMP_ASSET_MODULE_MJS_PATH,
            ts_path: MEMORY_DUMP_ASSET_MODULE_TS_PATH,
            content: content
          )
        end

        def write_generated_module_pair(mjs_path:, ts_path:, content:)
          [
            mjs_path,
            ts_path
          ].each do |path|
            ensure_dir(File.dirname(path))
            File.write(path, content)
            puts "Wrote #{path}"
          end
        end

        RUNNER_CONFIG_PATHS = [
          File.join(PROJECT_ROOT, 'examples', '8bit', 'config.json'),
          File.join(PROJECT_ROOT, 'examples', 'mos6502', 'config.json'),
          File.join(PROJECT_ROOT, 'examples', 'apple2', 'config.json'),
          File.join(PROJECT_ROOT, 'examples', 'gameboy', 'config.json'),
          File.join(PROJECT_ROOT, 'examples', 'riscv', 'config.json'),
          File.join(PROJECT_ROOT, 'examples', 'riscv', 'config_linux.json')
        ].freeze
        MRUBY_VERSION = '3.4.0'
        MRUBY_REPO = 'https://github.com/mruby/mruby.git'
        MRUBY_REQUIRE_SHIM_GEM_PATH = File.join(PROJECT_ROOT, 'web', 'mruby', 'mruby-require-shim')
        MRUBY_EMSCRIPTEN_CONFIG_RELATIVE_PATH = File.join('build_config', 'emscripten_rhdl.rb')
        ASSET_ROOT = File.join(WEB_ROOT, 'assets')
        WASM_BUILD_STAMP_PATH = File.join(PKG_DIR, '.web_build_stamp')
        DUMP_ASSET_EXTENSIONS = %w[.bin .mem .dat .rhdlsnap .snapshot].freeze
        RUNNER_PRESET_MODULE_MJS_PATH = File.join(PROJECT_ROOT, 'web', 'app', 'components', 'runner', 'config', 'generated_presets.mjs')
        RUNNER_PRESET_MODULE_TS_PATH = File.join(PROJECT_ROOT, 'web', 'app', 'components', 'runner', 'config', 'generated_presets.ts')
        MEMORY_DUMP_ASSET_MODULE_MJS_PATH = File.join(PROJECT_ROOT, 'web', 'app', 'components', 'memory', 'config', 'generated_dump_assets.mjs')
        MEMORY_DUMP_ASSET_MODULE_TS_PATH = File.join(PROJECT_ROOT, 'web', 'app', 'components', 'memory', 'config', 'generated_dump_assets.ts')
      end
    end
  end
end
