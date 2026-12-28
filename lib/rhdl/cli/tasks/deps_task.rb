# frozen_string_literal: true

require_relative '../task'
require_relative '../config'
require_relative '../../codegen/circt/host'
require 'digest/sha2'
require 'open3'
require 'timeout'
require 'tmpdir'

module RHDL
  module CLI
    module Tasks
      # Task for managing test dependencies
      class DepsTask < Task
        # LLHD syntax and Arcilator's runtime ABI vary across CIRCT releases.
        CIRCT_RELEASE = RHDL::Codegen::CIRCT::Verifier::RELEASE
        CIRCT_TOOLS = %w[circt-opt circt-verilog firtool arcilator].freeze
        CIRCT_SHA256 = {
          'circt-full-shared-linux-x64.tar.gz' => '09b4ad49823b8034c8d5906f7530d3c28b610933b7c213241437fa77422b7af6',
          'circt-full-shared-macos-x64.tar.gz' => '05c035e4738f838dcc8a12b2ee0b4deba403143610590888dc04786c410e1a72'
        }.freeze

        def run
          if options[:check]
            check_status
          elsif options[:check_gpu]
            check_gpu_status(strict: options[:strict_gpu] == true)
          else
            install
          end
        end

        # Install test dependencies
        def install
          puts_header("RHDL Test Dependencies Installer")

          platform = detect_platform
          puts "Platform: #{platform}"
          puts

          # Check for iverilog
          iverilog_available = command_available?('iverilog')

          if iverilog_available
            version = `iverilog -V 2>&1`.lines.first&.strip
            puts "[OK] iverilog is installed: #{version}"
          else
            puts "[MISSING] iverilog is not installed"
            puts

            install_iverilog(platform)

            puts
            if command_available?('iverilog')
              version = `iverilog -V 2>&1`.lines.first&.strip
              puts "[OK] iverilog installed successfully: #{version}"
            else
              puts "[WARN] iverilog installation may have failed. Check above for errors."
            end
          end

          # Check for verilator
          puts
          verilator_available = command_available?('verilator')

          if verilator_available
            version = `verilator --version 2>&1`.lines.first&.strip
            puts "[OK] verilator is installed: #{version}"
          else
            puts "[MISSING] verilator is not installed"
            puts

            install_verilator(platform)

            puts
            if command_available?('verilator')
              version = `verilator --version 2>&1`.lines.first&.strip
              puts "[OK] verilator installed successfully: #{version}"
            else
              puts "[WARN] verilator installation may have failed. Check above for errors."
            end
          end

          install_circt(platform)

          # Check ArcToGPU / Metal path prerequisites (optional)
          puts
          arcilator_gpu_health_checks = arcilator_gpu_tool_health_checks(platform: platform)
          missing_arcilator_gpu_tools = arcilator_gpu_health_checks.keys.reject do |tool|
            tool_healthy?(tool, arcilator_gpu_health_checks.fetch(tool))
          end

          if missing_arcilator_gpu_tools.empty?
            puts "[OK] ArcToGPU/Metal prerequisites are installed"
          else
            puts "[OPTIONAL] ArcToGPU/Metal prerequisites missing or broken: #{missing_arcilator_gpu_tools.join(', ')}"
            if platform == :macos
              puts "  Install/verify with:"
              puts "    xcode-select --install"
              puts "    brew install spirv-cross llvm"
            else
              puts "  Install LLVM tools (mlir-opt/llc) and spirv-cross for ArcToGPU pipelines."
            end
          end

          # Check for ghdl (mixed-language import path)
          puts
          ghdl_available = command_available?('ghdl')

          if ghdl_available
            version = `ghdl --version 2>&1`.lines.first&.strip
            puts "[OK] ghdl is installed: #{version}"

            synth_capable, synth_detail = ghdl_synth_probe
            if synth_capable
              puts "[OK] ghdl synth frontend is available (--synth)"
            else
              puts "[WARN] ghdl is installed but synth frontend probe failed (--synth)"
              puts "  #{synth_detail}" if synth_detail && !synth_detail.empty?
            end
          else
            puts "[OPTIONAL] ghdl is not installed (required for mixed Verilog+VHDL import mode)"
            puts "  Install GHDL from https://ghdl.github.io/ghdl/"
          end

          # Check for graphviz (dot)
          puts
          dot_available = command_available?('dot')

          if dot_available
            version = `dot -V 2>&1`.lines.first&.strip
            puts "[OK] graphviz is installed: #{version}"
          else
            puts "[MISSING] graphviz is not installed"
            puts

            install_graphviz(platform)

            puts
            if command_available?('dot')
              version = `dot -V 2>&1`.lines.first&.strip
              puts "[OK] graphviz installed successfully: #{version}"
            else
              puts "[WARN] graphviz installation may have failed. Check above for errors."
            end
          end

          # Check for bun (for web/desktop tooling)
          puts
          bun_available = command_available?('bun')

          if bun_available
            version = `bun --version 2>&1`.lines.first&.strip
            puts "[OK] bun is installed: #{version}"
          else
            puts "[MISSING] bun is not installed"
            puts

            install_bun(platform)

            puts
            if command_available?('bun')
              version = `bun --version 2>&1`.lines.first&.strip
              puts "[OK] bun installed successfully: #{version}"
            else
              bun_bin = File.join(Dir.home, '.bun', 'bin', 'bun')
              if File.exist?(bun_bin)
                version = run_command_with_timeout("#{bun_bin} --version").first.lines.first&.strip
                puts "[OK] bun installed successfully: #{version} (use #{bun_bin} on this machine)"
                ENV['PATH'] = "#{File.join(Dir.home, '.bun', 'bin')}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}"
              else
                puts "[WARN] bun installation may have failed. Check above for errors."
              end
            end
          end

          puts
          puts '=' * 50
          puts "Dependency check complete."
        end

        # Install just the verified CIRCT distribution for HDL and web builds.
        def install_circt(platform = detect_platform)
          checks = arcilator_tool_health_checks
          missing = checks.reject { |tool, cmd| command_healthy?(tool, cmd) }.keys
          missing.concat(circt_host_missing) if missing.empty?
          if missing.empty?
            puts "[OK] arcilator tools are installed (CIRCT #{CIRCT_RELEASE})"
          else
            puts "[MISSING] CIRCT #{CIRCT_RELEASE} tools missing or incompatible: #{missing.join(', ')}"
            install_arcilator(platform)
            remaining = checks.reject { |tool, cmd| command_healthy?(tool, cmd) }.keys
            remaining.concat(circt_host_missing) if remaining.empty?
            unless remaining.empty?
              raise "CIRCT #{CIRCT_RELEASE} installation failed for #{remaining.join(', ')}"
            end
            puts "[OK] arcilator tools installed successfully (CIRCT #{CIRCT_RELEASE})"
          end

          # Verify the compiler and linker once during setup, outside any
          # test's time budget. Subsequent calls reuse the content-addressed hosts.
          host = RHDL::Codegen::CIRCT::Host
          host.executable
          host.executable('materialize-initializers')
          puts '[OK] CIRCT inspection and conversion hosts are built'
        end

        # Check test dependencies status
        def check_status
          puts_header("RHDL Test Dependencies Status")

          deps = {
            'iverilog' => { cmd: 'iverilog -V', optional: true, desc: 'Icarus Verilog (for gate-level simulation tests)' },
            'verilator' => { cmd: 'verilator --version', optional: true, desc: 'Verilator (for high-performance Verilog simulation)' },
            'firtool' => { cmd: 'firtool --version', optional: false, desc: 'CIRCT firtool (Verilog export)' },
            'arcilator' => { cmd: 'arcilator --version', optional: true, desc: 'CIRCT Arcilator (cycle-based HDL simulator)' },
            'circt-verilog' => { cmd: 'circt-verilog --version', optional: false, desc: 'CIRCT Verilog frontend (core-dialect import)' },
            'circt-opt' => { cmd: 'circt-opt --version', optional: false, desc: 'CIRCT verifier (required for compilation)' },
            'llc' => { cmd: 'llc --version', optional: true, desc: 'LLVM static compiler (for Arcilator HDL simulation)' },
            'mlir-opt' => { cmd: 'mlir-opt --version', optional: true, desc: 'MLIR optimizer (GPU/SPIR-V lowering passes)' },
            'spirv-cross' => { cmd: 'spirv-cross --version', optional: true, desc: 'SPIR-V to Metal shader cross-compiler' },
            'circt-translate' => { cmd: 'circt-translate --version', optional: true, desc: 'CIRCT translation utility' },
            'ghdl' => { cmd: 'ghdl --version', optional: true, desc: 'GHDL (VHDL synth frontend for mixed-language import)' },
            'dot' => { cmd: 'dot -V', optional: true, desc: 'Graphviz (for diagram rendering)' },
            'bun' => { cmd: 'bun --version', optional: true, desc: 'Bun (for web and desktop tooling)' },
            'ruby' => { cmd: 'ruby --version', optional: false, desc: 'Ruby interpreter' },
            'bundler' => { cmd: 'bundle --version', optional: false, desc: 'Ruby Bundler' }
          }

          deps.each do |name, info|
            available = if CIRCT_TOOLS.include?(name)
                          command_healthy?(name, info[:cmd])
                        else
                          command_available?(name)
                        end
            status = available ? "[OK]" : (info[:optional] ? "[OPTIONAL]" : "[MISSING]")
            version = if CIRCT_TOOLS.include?(name)
                        "requires CIRCT #{CIRCT_RELEASE}"
                      elsif available
                        command_output_first_line(info[:cmd])
                      end

            puts "#{status.ljust(12)} #{name.ljust(12)} - #{info[:desc]}"
            puts "             #{version}" if version
          end

          ghdl_synth_capable, ghdl_synth_detail = ghdl_synth_probe
          synth_status = ghdl_synth_capable ? '[OK]' : '[OPTIONAL]'
          puts "#{synth_status.ljust(12)} #{'ghdl-synth'.ljust(12)} - GHDL synth frontend capability (--synth)"
          puts "             #{ghdl_synth_detail}" if ghdl_synth_detail && !ghdl_synth_detail.empty?

          if detect_platform == :macos
            metal_tools = {
              'metal' => 'xcrun -f metal',
              'metallib' => 'xcrun -f metallib'
            }

            metal_tools.each do |name, cmd|
              available = tool_healthy?(name, cmd)
              status = available ? "[OK]" : "[OPTIONAL]"
              puts "#{status.ljust(12)} #{name.ljust(12)} - Xcode Metal toolchain utility"
              puts "             #{command_output_first_line(cmd)}" if available
            end
          end

          puts
          puts "Run 'bundle exec rake deps' to install missing dependencies."
        end

        # Check ArcToGPU toolchain prerequisites and fail fast when strict.
        def check_gpu_status(strict: false)
          puts_header("RHDL ArcToGPU Toolchain Status")

          status = arcilator_gpu_runner_status
          if status[:ready]
            puts "[OK] ArcToGPU runner prerequisites are satisfied"
            if status[:gpu_option_tokens] && !status[:gpu_option_tokens].empty?
              puts "     ArcToGPU option: #{status[:gpu_option_tokens].join(' ')}"
            end
            return true
          end

          puts "[MISSING] ArcToGPU runner prerequisites are not satisfied"
          unless status[:missing_tools].nil? || status[:missing_tools].empty?
            puts "          missing tools: #{status[:missing_tools].join(', ')}"
          end
          unless status[:missing_capabilities].nil? || status[:missing_capabilities].empty?
            puts "          missing capabilities: #{status[:missing_capabilities].join(', ')}"
          end

          if strict
            details = []
            details << "missing tools: #{status[:missing_tools].join(', ')}" unless status[:missing_tools].nil? || status[:missing_tools].empty?
            details << "missing capabilities: #{status[:missing_capabilities].join(', ')}" unless status[:missing_capabilities].nil? || status[:missing_capabilities].empty?
            raise "ArcToGPU toolchain check failed (#{details.join('; ')})"
          end

          false
        end

        private

        def arcilator_gpu_runner_status
          require_relative '../../../../examples/8bit/utilities/runners/arcilator_gpu_runner'
          RHDL::Examples::CPU8Bit::ArcilatorGpuRunner.status
        rescue LoadError, StandardError => e
          {
            ready: false,
            missing_tools: [],
            missing_capabilities: ["status probe failed: #{e.message}"],
            gpu_option_tokens: []
          }
        end

        def arcilator_tool_health_checks
          {
            'firtool' => 'firtool --version',
            'arcilator' => 'arcilator --version',
            'circt-verilog' => 'circt-verilog --version',
            'circt-opt' => 'circt-opt --version',
            'llc' => 'llc --version'
          }
        end

        def arcilator_gpu_tool_health_checks(platform:)
          checks = {
            'mlir-opt' => 'mlir-opt --version',
            'spirv-cross' => 'spirv-cross --version',
            'llc' => 'llc --version'
          }

          if platform == :macos
            checks['xcrun'] = 'xcrun --version'
            checks['metal'] = 'xcrun -f metal'
            checks['metallib'] = 'xcrun -f metallib'
          end

          checks
        end

        def tool_healthy?(tool, check_command)
          if %w[metal metallib].include?(tool)
            _out, status = run_command_with_timeout(check_command)
            return status&.success? || false
          end

          command_healthy?(tool, check_command)
        end

        def command_healthy?(tool, version_cmd)
          return false unless command_available?(tool)

          output, status = run_command_with_timeout(version_cmd)
          return false unless status&.success?

          !CIRCT_TOOLS.include?(tool) || RHDL::Codegen::CIRCT::Verifier.compatible_version?(output)
        end

        def ghdl_synth_probe
          return [false, 'ghdl not installed'] unless command_available?('ghdl')

          output, status = run_command_with_timeout('ghdl --synth --help')
          return [true, output.lines.first&.strip] if status&.success?

          help_output, help_status = run_command_with_timeout('ghdl --help')
          if help_status&.success? && help_output.include?('--synth')
            synth_line = help_output.lines.find { |line| line.include?('--synth') }&.strip
            return [true, synth_line]
          end

          [false, output.lines.first&.strip]
        end

        def command_output_first_line(command)
          output, _status = run_command_with_timeout(command)
          output.lines.first&.strip
        end

        def run_command_with_timeout(command, timeout_seconds: 10)
          output = +""
          status = nil

          Open3.popen2e(command) do |_stdin, stdout_stderr, wait_thr|
            begin
              Timeout.timeout(timeout_seconds) do
                output = stdout_stderr.read
                status = wait_thr.value
              end
            rescue Timeout::Error
              begin
                Process.kill('TERM', wait_thr.pid)
              rescue Errno::ESRCH
                # already exited
              end

              sleep(0.05)

              begin
                Process.kill('KILL', wait_thr.pid)
              rescue Errno::ESRCH
                # already exited
              end

              output = "command timed out after #{timeout_seconds}s"
              status = nil
            end
          end

          [output, status]
        rescue StandardError => e
          ["command failed: #{e.message}", nil]
        end

        def detect_platform
          case RUBY_PLATFORM
          when /linux/i then :linux
          when /darwin/i then :macos
          when /mswin|mingw|cygwin/i then :windows
          else :unknown
          end
        end

        def install_iverilog(platform)
          case platform
          when :linux
            install_iverilog_linux
          when :macos
            install_iverilog_macos
          when :windows
            puts "On Windows, please install iverilog manually:"
            puts "  1. Download from: http://bleyer.org/icarus/"
            puts "  2. Or use WSL and install via apt-get"
          else
            puts "Unknown platform. Please install iverilog manually."
          end
        end

        def install_iverilog_linux
          if command_available?('apt-get')
            puts "Installing iverilog via apt-get..."
            if ENV['USER'] == 'root'
              system('apt-get update && apt-get install -y iverilog')
            else
              system('sudo apt-get update && sudo apt-get install -y iverilog')
            end
          else
            puts "apt-get not found. Please install iverilog manually:"
            puts "  sudo apt-get update && sudo apt-get install -y iverilog"
          end
        end

        def install_iverilog_macos
          if command_available?('brew')
            puts "Installing iverilog via Homebrew..."
            system('brew install icarus-verilog')
          else
            puts "Homebrew not found. Please install Homebrew first:"
            puts "  /bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""
            puts "Then run: brew install icarus-verilog"
          end
        end

        def install_verilator(platform)
          case platform
          when :linux
            install_verilator_linux
          when :macos
            install_verilator_macos
          when :windows
            puts "On Windows, please install verilator manually:"
            puts "  1. Use WSL and install via apt-get"
            puts "  2. Or build from source: https://verilator.org/guide/latest/install.html"
          else
            puts "Unknown platform. Please install verilator manually."
          end
        end

        def install_verilator_linux
          if command_available?('apt-get')
            puts "Installing verilator via apt-get..."
            if ENV['USER'] == 'root'
              system('apt-get update && apt-get install -y verilator')
            else
              system('sudo apt-get update && sudo apt-get install -y verilator')
            end
          else
            puts "apt-get not found. Please install verilator manually:"
            puts "  sudo apt-get update && sudo apt-get install -y verilator"
          end
        end

        def install_verilator_macos
          if command_available?('brew')
            puts "Installing verilator via Homebrew..."
            system('brew install verilator')
          else
            puts "Homebrew not found. Please install Homebrew first:"
            puts "  /bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""
            puts "Then run: brew install verilator"
          end
        end

        def install_graphviz(platform)
          case platform
          when :linux
            install_graphviz_linux
          when :macos
            install_graphviz_macos
          when :windows
            puts "On Windows, please install Graphviz manually:"
            puts "  https://graphviz.org/download/"
          else
            puts "Unknown platform. Please install graphviz manually."
          end
        end

        def install_graphviz_linux
          if command_available?('apt-get')
            puts "Installing graphviz via apt-get..."
            if ENV['USER'] == 'root'
              system('apt-get update && apt-get install -y graphviz')
            else
              system('sudo apt-get update && sudo apt-get install -y graphviz')
            end
          else
            puts "apt-get not found. Please install graphviz manually:"
            puts "  sudo apt-get update && sudo apt-get install -y graphviz"
          end
        end

        def install_graphviz_macos
          if command_available?('brew')
            puts "Installing graphviz via Homebrew..."
            system('brew install graphviz')
          else
            puts "Homebrew not found. Please install Homebrew first:"
            puts "  /bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""
            puts "Then run: brew install graphviz"
          end
        end

        def install_bun(platform)
          case platform
          when :linux
            install_bun_linux
          when :macos
            install_bun_macos
          when :windows
            puts "On Windows, please install Bun manually:"
            puts "  https://bun.sh/#installation"
          else
            puts "Unknown platform. Please install bun manually:"
            puts "  https://bun.sh/#installation"
          end
        end

        def install_bun_linux
          if command_available?('curl')
            puts "Installing bun via official install script..."
            system("curl -fsSL https://bun.sh/install | bash")
            export_bun_path
          else
            puts "curl not found. Please install bun manually:"
            puts "  https://bun.sh/#installation"
          end
        end

        def install_bun_macos
          if command_available?('brew')
            puts "Installing bun via Homebrew..."
            system('brew install oven-sh/bun/bun')
            return
          end

          if command_available?('curl')
            puts "Homebrew not found. Installing bun via official script..."
            system("curl -fsSL https://bun.sh/install | bash")
            export_bun_path
          else
            puts "curl not found. Please install bun manually:"
            puts "  https://bun.sh/#installation"
          end
        end

        def export_bun_path
          bun_bin = File.join(Dir.home, '.bun', 'bin', 'bun')
          return unless File.exist?(bun_bin)

          ENV['PATH'] = "#{File.join(Dir.home, '.bun', 'bin')}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH', '')}"
          puts "Added #{File.join(Dir.home, '.bun', 'bin')} to PATH for current process."
          puts "If bun is still not found, run:"
          puts "  source ~/.bashrc   # or your shell profile"
        end

        def circt_host_missing
          host = RHDL::Codegen::CIRCT::Host
          host.missing_files(host.prefix)
        end

        def install_arcilator(platform)
          asset_name, fallback_note = circt_release_asset_name_for(platform)
          unless asset_name
            puts "No supported CIRCT prebuilt asset for this platform. Install #{CIRCT_RELEASE} manually."
            return
          end

          # Always use the llc from this archive, even if a system LLVM is present.
          tools = arcilator_tool_health_checks.keys + %w[mlir-opt circt-translate llvm-link lli]
          install_dir = File.expand_path('~/.local/bin')
          lib_install_dir = File.expand_path('~/.local/lib')
          url = "https://github.com/llvm/circt/releases/download/#{CIRCT_RELEASE}/#{asset_name}"

          puts "Installing CIRCT #{CIRCT_RELEASE} from #{asset_name}..."
          puts "  Note: #{fallback_note}" if fallback_note

          Dir.mktmpdir('rhdl-circt-') do |tmp|
            archive_path = File.join(tmp, asset_name)
            unless system('curl', '-fsSL', '--retry', '3', url, '-o', archive_path)
              raise "Failed to download CIRCT archive from #{url}"
            end
            unless Digest::SHA256.file(archive_path).hexdigest == CIRCT_SHA256.fetch(asset_name)
              raise "CIRCT archive SHA256 mismatch for #{asset_name}"
            end

            raise 'Failed to extract CIRCT archive' unless system('tar', '-xzf', archive_path, '-C', tmp)

            source_bin = Dir.glob(File.join(tmp, '*', 'bin')).first
            raise 'Missing CIRCT binaries in archive' unless source_bin

            source_lib = File.join(File.dirname(source_bin), 'lib')
            raise 'Missing CIRCT libraries in archive' unless File.directory?(source_lib)

            source_root = File.dirname(source_bin)
            missing = RHDL::Codegen::CIRCT::Host.missing_files(source_root)
            raise "Incomplete CIRCT archive (#{missing.join(', ')})" unless missing.empty?

            ensure_dir(install_dir)
            ensure_dir(lib_install_dir)
            include_dir = File.expand_path('~/.local/include')
            ensure_dir(include_dir)
            %w[circt-c mlir-c].each do |name|
              FileUtils.cp_r(File.join(source_root, 'include', name), include_dir)
            end
            FileUtils.cp_r(File.join(source_lib, '.'), lib_install_dir)
            tools.each do |tool|
              source = File.join(source_bin, tool)
              FileUtils.chmod(0o755, source)
              FileUtils.mv(source, install_dir)
            end
          end

          puts "Installed CIRCT tools into #{install_dir}"
          %w[PATH LD_LIBRARY_PATH].zip([install_dir, lib_install_dir]).each do |key, dir|
            paths = ENV.fetch(key, '').split(File::PATH_SEPARATOR)
            ENV[key] = ([dir] + paths.reject { |path| path == dir }).join(File::PATH_SEPARATOR)
          end
          puts "For future shells, add #{install_dir} to the front of PATH."
        end

        def circt_release_asset_name_for(platform)
          arch = host_arch

          case platform
          when :linux
            return ['circt-full-shared-linux-x64.tar.gz', nil] if %i[x64 amd64].include?(arch)
            [nil, nil]
          when :macos
            if %i[x64 amd64].include?(arch)
              ['circt-full-shared-macos-x64.tar.gz', nil]
            elsif %i[arm64 aarch64].include?(arch)
              [
                'circt-full-shared-macos-x64.tar.gz',
                'No native arm64 CIRCT prebuilt found; using x64 build (requires Rosetta on Apple Silicon).'
              ]
            else
              [nil, nil]
            end
          else
            [nil, nil]
          end
        end

        def host_arch
          arch = `uname -m 2>/dev/null`.strip.downcase
          case arch
          when 'x86_64', 'amd64' then :x64
          when 'arm64', 'aarch64' then :arm64
          else
            arch.to_sym
          end
        end
      end
    end
  end
end
