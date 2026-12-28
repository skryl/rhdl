# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'rhdl/cli'

RSpec.describe 'Rakefile interface' do
  # Load the Rakefile once for all tests
  before(:all) do
    @rake = Rake::Application.new
    Rake.application = @rake
    # Silence rake output during tests
    @rake.options.silent = true
    # Load the Rakefile
    load File.expand_path('../../../Rakefile', __dir__)
  end

  after(:all) do
    Rake.application.clear
  end

  # Reset task invocation state before each test
  before(:each) do
    Rake.application.tasks.each(&:reenable)
  end

  # Helper to capture task instantiation
  def expect_task_class(task_class, expected_options = {})
    task_instance = instance_double(task_class)
    allow(task_instance).to receive(:run)

    expect(task_class).to receive(:new) do |actual_options|
      expected_options.each do |key, value|
        expect(actual_options[key]).to eq(value),
          "Expected #{task_class}.new to receive #{key}: #{value.inspect}, got #{actual_options[key].inspect}"
      end
      task_instance
    end

    task_instance
  end

  describe 'deps tasks' do
    it 'deps:install invokes DepsTask with no options' do
      expect_task_class(RHDL::CLI::Tasks::DepsTask, {})
      Rake::Task['deps:install'].invoke
    end

    it 'deps:check invokes DepsTask with check: true' do
      expect_task_class(RHDL::CLI::Tasks::DepsTask, check: true)
      Rake::Task['deps:check'].invoke
    end

    it 'deps:check_gpu invokes DepsTask with strict gpu check options' do
      expect_task_class(RHDL::CLI::Tasks::DepsTask, check_gpu: true, strict_gpu: true)
      Rake::Task['deps:check_gpu'].invoke
    end
  end

  describe 'bench tasks' do
    it 'bench:native invokes BenchmarkTask with type: :gates' do
      expect_task_class(RHDL::CLI::Tasks::BenchmarkTask, type: :gates)
      Rake::Task['bench:native'].invoke
    end

    it 'bench:native :ir scope invokes BenchmarkTask with type: :ir and cycles' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:ir)
        expect(opts[:cycles]).to be_a(Integer)
        task_instance
      end

      Rake::Task['bench:native'].invoke('ir')
    end

    it 'bench:native :cpu8bit scope invokes BenchmarkTask with type: :cpu8bit and cycles' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:cpu8bit)
        expect(opts[:cycles]).to be_a(Integer)
        task_instance
      end

      Rake::Task['bench:native'].invoke('cpu8bit')
    end

    it 'bench:web scope riscv invokes BenchmarkTask with type: :web_riscv and cycles' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:web_riscv)
        expect(opts[:cycles]).to be_a(Integer)
        task_instance
      end

      Rake::Task['bench:web'].invoke('riscv')
    end
  end

  describe 'benchmark tasks' do
    it 'spec:bench:timing invokes BenchmarkTask with type: :timing' do
      expect_task_class(RHDL::CLI::Tasks::BenchmarkTask, type: :timing)
      Rake::Task['spec:bench:timing'].invoke
    end

    it 'spec:bench:quick invokes BenchmarkTask with type: :quick' do
      expect_task_class(RHDL::CLI::Tasks::BenchmarkTask, type: :quick)
      Rake::Task['spec:bench:quick'].invoke
    end
  end

  describe 'runtime levels' do
    it 'routes unscoped spec and pspec to short without suppressing explicit scopes' do
      previous = ENV['INCLUDE_SLOW_TESTS']
      # Guard against starting a nested suite if the routing regresses.
      expect_any_instance_of(Object).not_to receive(:run_wrapped_rspec)
      expect_any_instance_of(Object).not_to receive(:run_parallel_rspec)
      %w[spec pspec].each do |name|
        ENV['INCLUDE_SLOW_TESTS'] = name == 'spec' ? nil : '0'
        task = Rake::Task[name]
        expect(Rake::Task["#{name}:short"]).to receive(:invoke)
        task.execute
      end
    ensure
      ENV['INCLUDE_SLOW_TESTS'] = previous
    end

    it 'defaults to short and exposes each level for sequential and parallel scopes' do
      expect(Rake::Task['default'].prerequisites).to eq(['spec:short'])
      %w[spec pspec].product(%w[short med full]).each do |prefix, level|
        expect(Rake::Task["#{prefix}:#{level}"].arg_names).to eq([:scope])
      end
    end

    it 'keeps selections nested across all scopes and never discovers a loader twice' do
      SPEC_PATHS.each_value do |dir|
        files = spec_files_for_pattern(dir)
        short, med, full = %i[short med full].map { |level| SpecLevels.select(files, level) }
        expect(short).not_to be_empty, dir
        expect(short - med).to be_empty
        expect(med - full).to be_empty
        expect(full).to eq(files.uniq)
        expect(full & SuiteLoaders::PATHS).to be_empty
      end
    end

    it 'defers shared cold builds even if a warm example was cheap' do
      files = spec_files_for_pattern('spec/')
      fast = %w[
        spec/examples/gameboy/hdl/cpu/alu_spec.rb
        spec/examples/ao486/import/unit/module_signature_spec.rb
        spec/rhdl/codegen/circt/typed_array_spec.rb
        spec/rhdl/codegen/schematic_live_signals_spec.rb
        spec/rhdl/dsl_minimal_runtime_spec.rb
      ]
      regular = %w[spec/examples/gameboy/hdl/cpu/sm83_spec.rb spec/rhdl/sim/session_spec.rb]
      heavy = %w[
        spec/examples/gameboy/import/gameplay_spec.rb
        spec/examples/ao486/integration/runner_interface_spec.rb
        spec/examples/sparc64/runners/import_loader_spec.rb
        spec/examples/apple2/integration/apple2_deadtest_spec.rb
      ]
      short = SpecLevels.select(files, :short)
      expect(short).to include(*fast)
      expect(short & regular).to be_empty
      expect(SpecLevels.select(files, :med)).to include(*regular)
      expect(SpecLevels.select(files, :med)).to include('spec/examples/ao486/import/shared_memory_primitives_spec.rb')
      expect(SpecLevels.select(files, :med) & heavy).to be_empty
      mirrored = files.grep(%r{/import/unit/[^/]+/})
      expect(mirrored).not_to be_empty
      expect(SpecLevels.select(mirrored, :med)).to be_empty
      expect(SpecLevels.select(files, :full)).to include(*heavy)
    end

    it 'enables the four portable opt-ins only in full without changing the caller' do
      flags = %w[INCLUDE_SLOW_TESTS RUN_SLOW_TESTS RHDL_ENABLE_NON_VERILATOR_GAMEBOY_PARITY RHDL_LINUX_INCLUDE_COMPILER]
      before = ENV.slice(*flags)
      %i[short med full].each do |level|
        expect(SpecLevels.environment(level)).to eq(flags.to_h { |name| [name, level == :full ? '1' : nil] })
      end
      expect(ENV.slice(*flags)).to eq(before)
    end

    it 'replays the requested seed and rejects skipped examples in strict runs', timeout: 30 do
      require 'open3'
      require 'tmpdir'

      root = File.expand_path('../../..', __dir__)
      Dir.mktmpdir('rhdl-worker') do |dir|
        File.write(File.join(dir, 'probe_spec.rb'), <<~'RUBY')
          RSpec.describe 'isolated worker' do
            it('reports its seed') { expect(RSpec.configuration.seed).to eq(Integer(ENV.fetch('EXPECTED_SEED'))) }
            it('requires an optional tool') { skip 'missing tool' }
          end
        RUBY
        command = [RbConfig.ruby, "-I#{root}/lib", "-I#{root}/spec", Gem.bin_path('rspec-core', 'rspec'),
                   '--options', File.join(root, '.rspec'), 'probe_spec.rb']
        env = { 'SPEC_OPTS' => nil, 'RSPEC_SEED' => '101', 'EXPECTED_SEED' => '101', 'RHDL_FAIL_ON_PENDING' => nil }
        output, status = Open3.capture2e(env, *command, chdir: dir)
        expect(status).to be_success, output
        expect(output).to include('2 examples, 0 failures, 1 pending')

        env.merge!('RHDL_FAIL_ON_PENDING' => '1', 'EXPECTED_SEED' => '45412')
        output, status = Open3.capture2e(env, *command, '--seed', '45412', chdir: dir)
        expect(status).not_to be_success
        expect(output).to include('2 examples, 0 failures, 1 pending', 'Pending or skipped examples: 1')
      end
    end

    it 'rejects unknown scopes before starting a child process' do
      expect { Rake::Task['spec:short'].invoke('misspelled') }
        .to raise_error(SystemExit).and output(/Unknown scope misspelled/).to_stderr
    end
  end

  describe 'parallel spec tasks' do
    it 'records both workers and reuses their timings for a balanced run', timeout: 45 do
      require 'open3'
      require 'tmpdir'

      Dir.mktmpdir('rhdl-pspec') do |dir|
        FileUtils.mkdir_p(File.join(dir, 'spec'))
        %w[first second].each do |name|
          File.write(File.join(dir, 'spec', "#{name}_spec.rb"), <<~RUBY)
            RSpec.describe '#{name}' do
              it 'records the worker' do
                File.open('#{name}.txt', 'a') { |file| file.puts ENV.fetch('TEST_ENV_NUMBER') }
              end
            end
          RUBY
        end

        # Run the real parallel_tests executable in a disposable project. Do
        # not inherit the outer worker's options or its RSpec output files.
        env = { 'PARALLEL_TEST_PROCESSORS' => '2', 'SPEC_OPTS' => nil, 'TEST_ENV_NUMBER' => nil,
                'PARALLEL_PID_FILE' => nil, 'PARALLEL_TEST_GROUPS' => nil }
        script = <<~'RUBY'
          load 'Rakefile'
          Dir.chdir(ARGV.fetch(0)) do
            Rake::Task['pspec:prepare'].invoke
            FileUtils.cp('tmp/parallel_runtime_rspec.log', 'recorded.log')
            Rake::Task['pspec:balanced'].invoke
          end
        RUBY
        output, status = Open3.capture2e(env, RbConfig.ruby, '-rrake', '-e', script, dir,
                                         chdir: File.expand_path('../../..', __dir__))
        expect(status).to be_success, output

        recorded = File.read(File.join(dir, 'recorded.log'))
        expect(File.read(File.join(dir, 'tmp', 'parallel_runtime_rspec.log'))).to eq(recorded)
        timings = recorded.lines.map { |line| line.strip.split(':') }
        expect(timings.map(&:first)).to contain_exactly('spec/first_spec.rb', 'spec/second_spec.rb')
        expect(timings.map { |_, time| Float(time) }).to all(be_positive)
        workers = %w[first second].map { |name| File.readlines(File.join(dir, "#{name}.txt"), chomp: true) }
        expect(workers).to all(have_attributes(size: 2))
        workers.transpose.each { |ids| expect(ids.uniq.size).to eq(2) }
      end
    end
  end

  describe 'spec:bench tasks' do
    it 'spec:bench scope all invokes BenchmarkTask with type: :tests for all specs' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/')
        expect(opts[:count]).to eq(20)
        task_instance
      end

      Rake::Task['spec:bench'].invoke('all')
    end

    it 'spec:bench scope lib invokes BenchmarkTask with lib pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/rhdl/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('lib')
    end

    it 'spec:bench scope hdl invokes BenchmarkTask with hdl pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/rhdl/hdl/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('hdl')
    end

    it 'spec:bench scope ao486 invokes BenchmarkTask with ao486 pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/examples/ao486/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('ao486')
    end

    it 'spec:bench scope mos6502 invokes BenchmarkTask with mos6502 pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/examples/mos6502/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('mos6502')
    end

    it 'spec:bench scope apple2 invokes BenchmarkTask with apple2 pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/examples/apple2/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('apple2')
    end

    it 'spec:bench scope riscv invokes BenchmarkTask with riscv pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/examples/riscv/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('riscv')
    end

    it 'spec:bench scope sparc64 invokes BenchmarkTask with sparc64 pattern' do
      task_instance = instance_double(RHDL::CLI::Tasks::BenchmarkTask)
      allow(task_instance).to receive(:run)

      expect(RHDL::CLI::Tasks::BenchmarkTask).to receive(:new) do |opts|
        expect(opts[:type]).to eq(:tests)
        expect(opts[:pattern]).to eq('spec/examples/sparc64/')
        task_instance
      end

      Rake::Task['spec:bench'].invoke('sparc64')
    end
  end

  describe 'native tasks' do
    it 'native:build invokes NativeTask with build: true' do
      expect_task_class(RHDL::CLI::Tasks::NativeTask, build: true)
      Rake::Task['native:build'].invoke
    end

    it 'native:clean invokes NativeTask with clean: true' do
      expect_task_class(RHDL::CLI::Tasks::NativeTask, clean: true)
      Rake::Task['native:clean'].invoke
    end

    it 'native:check invokes NativeTask with check: true' do
      task = expect_task_class(RHDL::CLI::Tasks::NativeTask, check: true)
      allow(task).to receive(:run).and_return(true)
      Rake::Task['native:check'].invoke
    end

    it 'fails native:check when a requested backend is unavailable' do
      task = expect_task_class(RHDL::CLI::Tasks::NativeTask, check: true, target: 'ir_jit')
      allow(task).to receive(:run).and_return(false)
      expect { Rake::Task['native:check'].invoke('ir_jit') }.to raise_error(/native extension/i)
    end
  end

  describe 'web tasks' do
    it 'web:start serves live reload with isolation headers without modifying the static bundle' do
      require 'tmpdir'
      require 'webrick'
      Dir.mktmpdir do |dir|
        dist = File.join(dir, 'web/dist')
        FileUtils.mkdir_p(dist)
        index = File.join(dist, 'index.html')
        html = '<body>app</body>'
        File.write(index, html)
        allow(File).to receive(:expand_path).and_call_original
        allow(File).to receive(:expand_path).with('web/dist', anything).and_return(dist)
        allow(Rake::Task['web:start'].actions.first.binding.receiver).to receive(:sh)

        server = instance_double(WEBrick::HTTPServer)

        expect(WEBrick::HTTPServer).to receive(:new) do |opts|
          expect(opts[:BindAddress]).to eq('127.0.0.1')
          expect(opts[:Port]).to eq(8080)
          expect(opts[:DocumentRoot]).to end_with('/web/dist')
          expect(opts[:RequestCallback]).to be_a(Proc)

          response = {}
          callback = opts[:RequestCallback]
          callback.call(double(request_method: 'GET', path: '/assets/app.js'), response)
          expect(response['Cross-Origin-Opener-Policy']).to eq('same-origin')
          expect(response['Cross-Origin-Embedder-Policy']).to eq('require-corp')
          expect(response['Cross-Origin-Resource-Policy']).to eq('same-origin')
          %w[/ /index.html].each do |path|
            page = WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
            expect { callback.call(double(request_method: 'GET', path: path), page) }.to raise_error(WEBrick::HTTPStatus::OK)
            expect(page.body).to include('window.__RHDLLiveReloadPoll', '</body>')
            expect(page['Cache-Control']).to include('no-store')
          end
          server
        end
        expect(server).to receive(:mount).with(
          '/',
          WEBrick::HTTPServlet::FileHandler,
          a_string_ending_with('/web/dist')
        )
        expect(server).to receive(:mount_proc).with('/__rhdl_live_reload_version')
        expect(Kernel).to receive(:trap).with('INT')
        expect(Kernel).to receive(:trap).with('TERM')
        expect(server).to receive(:start)

        Rake::Task['web:start'].invoke
        expect(File.read(index)).to eq(html)
      end
    end

    it 'web:build invokes WebGenerateTask#run_build' do
      task_instance = instance_double(RHDL::CLI::Tasks::WebGenerateTask)
      allow(task_instance).to receive(:run_build)

      expect(RHDL::CLI::Tasks::WebGenerateTask).to receive(:new).and_return(task_instance)
      expect(task_instance).to receive(:run_build)

      Rake::Task['web:build'].invoke
    end

    it 'checks the published simulator files after verification, generation and production bundling' do
      check = Rake::Task['web:check']
      expect(check.prerequisites).to eq(%w[web:verify web:generate web:bundle:prod])

      web = File.expand_path('../../../web', __dir__)
      manifest = File.join(web, 'assets/pkg/.web_build_stamp')
      output = File.join(web, 'dist/assets/pkg/ir_compiler.wasm')
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with(manifest).and_return(
        JSON.generate('outputs' => { 'ir_compiler.wasm' => Digest::SHA256.hexdigest('checked in') })
      )
      expect(Digest::SHA256).to receive(:file).with(output).and_return(Digest::SHA256.new.update('stale'))
      expect { check.execute }.to raise_error(RuntimeError, /ir_compiler.wasm/)
    end

    it 'web:generate invokes WebGenerateTask with no options' do
      expect_task_class(RHDL::CLI::Tasks::WebGenerateTask, {})
      Rake::Task['web:generate'].invoke
    end
  end

  describe 'task class loading' do
    it 'loads all task classes via load_cli_tasks' do
      # Verify the CLI module and all task classes are loadable
      require 'rhdl/cli'

      expect(defined?(RHDL::CLI::Tasks::Apple2Task)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::BenchmarkTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::DepsTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::DiagramTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::DiskConvertTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::ExportTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::GatesTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::GenerateTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::MOS6502Task)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::NativeTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::TuiTask)).to eq('constant')
      expect(defined?(RHDL::CLI::Tasks::WebGenerateTask)).to eq('constant')
    end

    it 'all task classes inherit from Task base class' do
      require 'rhdl/cli'

      task_classes = [
        RHDL::CLI::Tasks::Apple2Task,
        RHDL::CLI::Tasks::BenchmarkTask,
        RHDL::CLI::Tasks::DepsTask,
        RHDL::CLI::Tasks::DiagramTask,
        RHDL::CLI::Tasks::DiskConvertTask,
        RHDL::CLI::Tasks::ExportTask,
        RHDL::CLI::Tasks::GatesTask,
        RHDL::CLI::Tasks::GenerateTask,
        RHDL::CLI::Tasks::MOS6502Task,
        RHDL::CLI::Tasks::NativeTask,
        RHDL::CLI::Tasks::TuiTask,
        RHDL::CLI::Tasks::WebGenerateTask
      ]

      task_classes.each do |klass|
        expect(klass.ancestors).to include(RHDL::CLI::Task),
          "Expected #{klass} to inherit from RHDL::CLI::Task"
      end
    end

    it 'all task classes implement run method' do
      require 'rhdl/cli'

      task_classes = [
        RHDL::CLI::Tasks::Apple2Task,
        RHDL::CLI::Tasks::BenchmarkTask,
        RHDL::CLI::Tasks::DepsTask,
        RHDL::CLI::Tasks::DiagramTask,
        RHDL::CLI::Tasks::DiskConvertTask,
        RHDL::CLI::Tasks::ExportTask,
        RHDL::CLI::Tasks::GatesTask,
        RHDL::CLI::Tasks::GenerateTask,
        RHDL::CLI::Tasks::MOS6502Task,
        RHDL::CLI::Tasks::NativeTask,
        RHDL::CLI::Tasks::TuiTask,
        RHDL::CLI::Tasks::WebGenerateTask
      ]

      task_classes.each do |klass|
        expect(klass.instance_methods(false)).to include(:run),
          "Expected #{klass} to define its own run method"
      end
    end

  end

  describe 'SPEC_PATHS constant' do
    it 'defines correct spec paths' do
      expect(SPEC_PATHS[:all]).to eq('spec/')
      expect(SPEC_PATHS[:lib]).to eq('spec/rhdl/')
      expect(SPEC_PATHS[:hdl]).to eq('spec/rhdl/hdl/')
      expect(SPEC_PATHS[:ao486]).to eq('spec/examples/ao486/')
      expect(SPEC_PATHS[:mos6502]).to eq('spec/examples/mos6502/')
      expect(SPEC_PATHS[:apple2]).to eq('spec/examples/apple2/')
      expect(SPEC_PATHS[:riscv]).to eq('spec/examples/riscv/')
      expect(SPEC_PATHS[:sparc64]).to eq('spec/examples/sparc64/')
    end
  end

  describe 'wrapped spec runner' do
    after do
      WRAPPED_SPEC_RESULTS.clear
    end

    it 'expands scope directories into spec files' do
      files = spec_files_for_pattern('spec/rhdl/cli/')

      expect(files).to include('spec/rhdl/cli/rakefile_interface_spec.rb')
      expect(files).to all(end_with('_spec.rb'))
    end

    it 'runs leaf specs once while keeping explicit suite entrypoints available' do
      entries = %w[cli hdl/arithmetic hdl/combinational hdl/debug hdl/gates hdl/memory hdl/sequential]
      files = spec_files_for_pattern('spec/rhdl/')
      entries.each do |entry|
        path = "spec/rhdl/#{entry}_spec.rb"
        expect(spec_files_for_pattern(path)).to eq([path])
        expect(files).not_to include(path)
        expect(files).to include(*Dir.glob("spec/rhdl/#{entry}/**/*_spec.rb"))
      end
    end

    it 'spec task uses wrapped rspec execution for the requested scope' do
      result = {
        scope: :lib,
        pattern: 'spec/rhdl/',
        files: ['spec/rhdl/cli/rakefile_interface_spec.rb'],
        failed_files: [],
        crashed_files: []
      }

      expect_any_instance_of(Object).to receive(:run_wrapped_rspec).with(:lib, 'spec/rhdl/').and_return(result)

      Rake::Task['spec'].invoke('lib')

      expect(WRAPPED_SPEC_RESULTS.last).to eq(result)
    end

    it 'renews the outer deadline on each example, including longer opt-in tests' do
      reader, writer = IO.pipe
      writer.write("10\n28800\n60\n")
      writer.close
      budgets = []
      allow(reader).to receive(:wait_readable).and_wrap_original do |wait, seconds|
        budgets << seconds
        wait.call(seconds)
      end
      pid = spawn(RbConfig.ruby, '--disable-gems', '-e', 'exit 1')
      status = wait_for_wrapped_rspec(pid, reader, 600)
      pid = nil

      expect(status.exitstatus).to eq(1)
      expect(budgets).to eq([600, 600, 28_860, 600])
    ensure
      reader&.close
      writer&.close
      Process.wait(pid) if pid
    end

    it 'reports the watchdog timeout even if the child exits on SIGTERM' do
      previous = ENV['RHDL_WRAPPED_SPEC_TIMEOUT_SECONDS']
      ENV['RHDL_WRAPPED_SPEC_TIMEOUT_SECONDS'] = '1'
      allow(self).to receive(:rspec_cmd).and_return([RbConfig.ruby, '--disable-gems', '-e', 'sleep 60'])
      result = nil
      expect { result = run_wrapped_rspec(:lib, __FILE__) }.to output(/CRASH .*timeout after 1s/).to_stdout
      expect(result[:crashed_files].first[:reason]).to eq('timeout after 1s')
    ensure
      ENV['RHDL_WRAPPED_SPEC_TIMEOUT_SECONDS'] = previous
    end
  end

  describe 'sequential import suites' do
    it 'shares each expensive import inventory while keeping unrelated specs isolated' do
      sparc = %w[WB/bus Top/core].map { |name| "spec/examples/sparc64/import/unit/#{name}_spec.rb" }
      ao = 'spec/examples/ao486/import/unit/pipeline_spec.rb'
      smoke = 'spec/examples/sparc64/integration/startup_smoke_spec.rb'
      other = 'spec/rhdl/codegen/circt/design_spec.rb'
      groups = wrapped_spec_groups([*sparc, ao, smoke, other])
      expect(groups.values).to eq([sparc, [ao], [smoke], [other]])
    end

    it 'allows the full import and opt-in runtime checks to finish within the outer timeout' do
      expect(wrapped_spec_timeout(1, env: {})).to eq(600)
      expect(wrapped_spec_timeout(202, env: {})).to be > 600
      expect(wrapped_spec_timeout(1, env: { 'INCLUDE_SLOW_TESTS' => '1' })).to be > 10_800
      expect(wrapped_spec_timeout(202, env: { 'RHDL_WRAPPED_SPEC_TIMEOUT_SECONDS' => '37' })).to eq(37)
    end
  end

  describe 'legacy ao486 rake tasks' do
    %w[ao486:import ao486:parity ao486:verify].each do |task_name|
      it "does not define #{task_name}" do
        expect(Rake::Task.task_defined?(task_name)).to be(false),
          "Expected ao486 rake task '#{task_name}' to be undefined"
      end
    end
  end

  describe 'legacy scoped task aliases' do
    %w[
      spec:lib spec:hdl spec:ao486 spec:gameboy spec:mos6502 spec:apple2 spec:riscv spec:sparc64
      pspec:lib pspec:hdl pspec:ao486 pspec:gameboy pspec:mos6502 pspec:apple2 pspec:riscv pspec:sparc64
    ].each do |task_name|
      it "does not define #{task_name}" do
        expect(Rake::Task.task_defined?(task_name)).to be(false),
          "Expected legacy rake task '#{task_name}' to be undefined"
      end
    end
  end

  describe 'workspace package safety' do
    it 'does not expose Bundler tasks that tag or publish this checkout' do
      expect(Rake::Task.tasks.map(&:name).grep(/\Arelease(?:\z|:)/)).to be_empty
      expect { Rake::Task['gem:release'].invoke }.to raise_error(RuntimeError, /circt-rb/)
    end
  end

  describe 'rake task existence' do
    # Verify all custom rake tasks exist
      %w[
        spec pspec
        spec:bench spec:bench:timing spec:bench:quick
        pspec:n pspec:prepare pspec:balanced
        deps deps:install deps:check deps:check_gpu
        bench:native bench:web
        gem:build gem:build:checksum gem:install gem:install:local gem:release
        packages:verify packages:check packages:native packages:contracts packages:matrix
        native:build native:clean native:check
        web:start web:build web:generate
        build:setup build:setup:binstubs
        build:clean build:clobber
      ].each do |task_name|
      it "defines #{task_name} task" do
        expect(Rake::Task.task_defined?(task_name)).to be(true),
          "Expected rake task '#{task_name}' to be defined"
      end
    end
  end
end
