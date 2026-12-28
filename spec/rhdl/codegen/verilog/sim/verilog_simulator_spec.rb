# frozen_string_literal: true

require 'spec_helper'

require_relative '../../../../../lib/rhdl/codegen/verilog/sim/verilog_simulator'

RSpec.describe RHDL::Codegen::Verilog::VerilogSimulator do
  describe '#obj_dir' do
    it 'isolates obj_dir per library basename' do
      Dir.mktmpdir('rhdl_verilog_simulator') do |dir|
        sim_a = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_a',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy'
        )
        sim_b = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_b',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy'
        )

        expect(sim_a.obj_dir).not_to eq(sim_b.obj_dir)
        expect(sim_a.obj_dir).to end_with('/obj_dir/gameboy_sim_a')
        expect(sim_b.obj_dir).to end_with('/obj_dir/gameboy_sim_b')
      end
    end

    it 'isolates threaded Verilator builds under a thread-specific obj_dir' do
      Dir.mktmpdir('rhdl_verilog_simulator') do |dir|
        simulator = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_main',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy',
          threads: 4
        )

        expect(simulator.obj_dir).to end_with('/obj_dir/gameboy_sim_main_threads4')
        expect(File.basename(simulator.shared_library_path)).to match(/\Alibgameboy_sim_main_threads4\.(dylib|so|dll)\z/)
      end
    end
  end

  describe '#shared_library_path' do
    it 'keeps the library inside the isolated obj_dir' do
      Dir.mktmpdir('rhdl_verilog_simulator') do |dir|
        simulator = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_main',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy'
        )

        expect(File.dirname(simulator.shared_library_path)).to end_with('/obj_dir/gameboy_sim_main')
        expect(File.basename(simulator.shared_library_path)).to match(/\Alibgameboy_sim_main\.(dylib|so|dll)\z/)
      end
    end
  end

  describe '#compile_cached' do
    it 'shares self-contained RTL between import workers and recompiles a changed export' do
      Dir.mktmpdir do |dir|
        simulator = described_class.new(
          backend: :verilator, build_dir: dir, library_basename: 'test', top_module: 'cpu'
        )
        simulator.prepare_build_dirs!
        wrapper = File.join(dir, 'board.cpp')
        File.write(wrapper, 'wrapper')
        expect(simulator).to receive(:compile_backend).twice do |verilog_files:, **|
          File.write(simulator.shared_library_path, File.read(verilog_files.fetch(0)))
        end
        builds = %w[v1 v1 v2].map do |export|
          Dir.mktmpdir do |workspace|
            path = File.join(workspace, 'cpu.sv')
            File.write(path, export)
            simulator.compile_cached(verilog_files: [path], wrapper_file: wrapper, dependencies: [],
                                     input_names: { path => 'cpu.sv' })
          end
        end
        expect(builds).to eq([true, false, true])
        expect(File.read(simulator.shared_library_path)).to eq('v2')
      end
    end

    it 'invalidates the binary when the HDL, wrapper, header, lowering flags or output change' do
      Dir.mktmpdir do |dir|
        sources = %w[cpu.v board.cpp board.h].map { |file| File.join(dir, file) }
        sources.each { |path| File.write(path, 'v1') }
        compile = lambda do |flags|
          simulator = described_class.new(
            backend: :verilator, build_dir: dir, library_basename: 'test', top_module: 'cpu',
            extra_verilator_flags: flags
          )
          simulator.prepare_build_dirs!
          allow(simulator).to receive(:compile_backend) { File.write(simulator.shared_library_path, 'library') }
          simulator.compile_cached(verilog_files: [sources[0]], wrapper_file: sources[1], dependencies: [sources[2]])
        end

        expect(compile.call([])).to be(true)
        expect(compile.call([])).to be(false)
        sources.each do |path|
          old = File.mtime(path)
          File.write(path, 'v2')
          File.utime(old, old, path)
          expect(compile.call([])).to be(true)
          expect(compile.call([])).to be(false)
        end
        expect(compile.call(['--public-flat-rw'])).to be(true)
        File.write(Dir[File.join(dir, 'obj_dir/test/libtest.*')].fetch(0), 'foreign')
        expect(compile.call(['--public-flat-rw'])).to be(true)
      end
    end
  end

  describe '#compile_verilator' do
    it 'creates the per-library build directory on the first compilation' do
      Dir.mktmpdir('rhdl_cold_build') do |dir|
        builder = described_class.new(backend: :verilator, build_dir: dir, library_basename: 'riscv_sim',
                                      top_module: 'riscv_cpu', verilator_prefix: 'Vriscv')
        expect(Dir.exist?(builder.obj_dir)).to be(false)
        expect(builder).to receive(:system) do |*args, **options|
          expect(args.first).to eq('verilator')
          expect(Dir.exist?(options.fetch(:chdir))).to be(true)
          expect(Dir.exist?(builder.obj_dir)).to be(true)
          false
        end
        expect do
          builder.compile_backend(verilog_file: 'cpu.v', wrapper_file: 'wrapper.cpp')
        end.to raise_error(RuntimeError, /Verilator compilation failed/)
      end
    end

    it 'includes a bounded compiler diagnostic when make fails on a disposable worker' do
      Dir.mktmpdir('rhdl_failed_make') do |dir|
        builder = described_class.new(backend: :verilator, build_dir: dir, library_basename: 'cpu',
                                      top_module: 'cpu', verilator_prefix: 'Vcpu')
        allow(builder).to receive(:system) do |*args, **options|
          next true if args.first == 'verilator'

          expect(args).to include('make')
          options.fetch(:err).write("old output\n" * 1200 + "fatal error compiling Vcpu.cpp\n")
          false
        end
        expect do
          builder.compile_backend(verilog_file: 'cpu.v', wrapper_file: 'wrapper.cpp')
        end.to raise_error(RuntimeError, /Verilator make failed/) do |error|
          expect(error.message).to include('fatal error compiling Vcpu.cpp')
          expect(error.message.bytesize).to be < 1024
        end
      end
    end

    [true, false].each do |success|
      it "preserves the published library throughout a #{success ? 'successful' : 'failed'} rebuild" do
        Dir.mktmpdir('rhdl_publish') do |dir|
          builder = described_class.new(backend: :verilator, build_dir: dir, library_basename: 'cpu',
                                        top_module: 'cpu', verilator_prefix: 'Vcpu')
          builder.prepare_build_dirs!
          library = builder.shared_library_path
          File.write(library, 'previous')
          old_handle = File.open(library)
          allow(builder).to receive(:sign_darwin_shared_library)
          allow(builder).to receive(:ensure_darwin_hash_memory_shim).and_return('shim.o')
          allow(builder).to receive(:system) do |*args, **|
            if args.first == 'verilator'
              expect(File.binread(library)).to eq('previous')
            elsif args.include?('make')
              %w[libVcpu.a libverilated.a].each { |name| File.write(File.join(builder.obj_dir, name), 'archive') }
            else
              destination = args.fetch(args.index('-o') + 1)
              File.write(destination, success ? 'replacement' : 'partial')
              expect(File.binread(library)).to eq('previous')
              next success
            end
            true
          end
          build = -> { builder.compile_backend(verilog_file: 'cpu.v', wrapper_file: 'wrapper.cpp') }
          if success
            build.call
            expect(File.binread(library)).to eq('replacement')
          else
            expect(&build).to raise_error(/Failed to link/)
            expect(File.binread(library)).to eq('previous')
          end
          expect(old_handle.read).to eq('previous')
        ensure
          old_handle&.close
        end
      end
    end

    it 'adds the generated wrapper directory to the Verilator CFLAGS include path' do
      Dir.mktmpdir('rhdl_verilog_simulator') do |dir|
        simulator = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_main',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy'
        )
        simulator.prepare_build_dirs!

        wrapper_dir = File.join(dir, 'generated_wrapper')
        FileUtils.mkdir_p(wrapper_dir)
        wrapper_file = File.join(wrapper_dir, 'sim_wrapper.cpp')
        source_file = File.join(dir, 'gameboy.v')
        log_file = File.join(dir, 'build.log')
        File.write(wrapper_file, '// wrapper')
        File.write(source_file, 'module gameboy; endmodule')

        captured_verilate = nil
        make_cmd = nil
        allow(simulator).to receive(:system) do |*args, **kwargs|
          make_cmd = args if args.include?('make')
          if args.first == 'verilator'
            captured_verilate = args
            true
          else
            true
          end
        end
        allow(simulator).to receive(:ensure_verilator_library_fresh).and_return(true)

        simulator.send(
          :compile_verilator,
          verilog_file: source_file,
          wrapper_file: wrapper_file,
          log_file: log_file
        )

        cflags_index = captured_verilate.index('-CFLAGS')
        expect(cflags_index).not_to be_nil
        expect(captured_verilate[cflags_index + 1]).to include("-I#{wrapper_dir}")
        # Global optimization of Verilator's large __Syms.cpp can take
        # longer than compiling the entire model. Keep it on the hot code.
        expect(captured_verilate[cflags_index + 1]).not_to include('-O3')
        expect(make_cmd).to include('OPT_FAST=-O3', 'OPT_SLOW=-O0')
      end
    end

    it 'passes --threads when a threaded Verilator build is requested' do
      Dir.mktmpdir('rhdl_verilog_simulator') do |dir|
        simulator = described_class.new(
          backend: :verilator,
          build_dir: dir,
          library_basename: 'gameboy_sim_main',
          top_module: 'gameboy',
          verilator_prefix: 'Vgameboy',
          threads: 4
        )
        simulator.prepare_build_dirs!

        wrapper_dir = File.join(dir, 'generated_wrapper')
        FileUtils.mkdir_p(wrapper_dir)
        wrapper_file = File.join(wrapper_dir, 'sim_wrapper.cpp')
        source_file = File.join(dir, 'gameboy.v')
        log_file = File.join(dir, 'build.log')
        File.write(wrapper_file, '// wrapper')
        File.write(source_file, 'module gameboy; endmodule')

        captured_verilate = nil
        allow(simulator).to receive(:system) do |*args, **kwargs|
          if args.first == 'verilator'
            captured_verilate = args
            true
          else
            true
          end
        end
        allow(simulator).to receive(:ensure_verilator_library_fresh).and_return(true)

        simulator.send(
          :compile_verilator,
          verilog_file: source_file,
          wrapper_file: wrapper_file,
          log_file: log_file
        )

        expect(captured_verilate).to include('--threads', '4')
      end
    end
  end
end
