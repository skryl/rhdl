# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RHDL::Codegen::CIRCT::Tooling do
  let(:simple_dff_llhd) do
    <<~MLIR
      module {
        hw.module @dff(in %clk : i1, in %d : i1, out q : i1) {
          %0 = llhd.constant_time <0ns, 1d, 0e>
          %1 = llhd.constant_time <0ns, 0d, 1e>
          %true = hw.constant true
          %false = hw.constant false
          %clk_0 = llhd.sig name "clk" %false : i1
          %2 = llhd.prb %clk_0 : i1
          %d_1 = llhd.sig name "d" %false : i1
          %q = llhd.sig %false : i1
          llhd.process {
            %4 = llhd.prb %clk_0 : i1
            cf.br ^bb1(%4, %false, %false : i1, i1, i1)
          ^bb1(%5: i1, %6: i1, %7: i1):
            llhd.drv %q, %6 after %0 if %7 : i1
            llhd.wait (%2 : i1), ^bb2(%5 : i1)
          ^bb2(%8: i1):
            %9 = llhd.prb %clk_0 : i1
            %10 = llhd.prb %d_1 : i1
            %11 = comb.xor bin %8, %true : i1
            %12 = comb.and bin %11, %2 : i1
            cf.cond_br %12, ^bb1(%9, %10, %true : i1, i1, i1), ^bb1(%9, %false, %false : i1, i1, i1)
          }
          llhd.drv %clk_0, %clk after %1 : i1
          llhd.drv %d_1, %d after %1 : i1
          %3 = llhd.prb %q : i1
          hw.output %3 : i1
        }
      }
    MLIR
  end

  describe '.circt_verilog_import_command' do
    it 'builds the canonical circt-verilog import command with memory detection by default' do
      expect(described_class.circt_verilog_import_command(verilog_path: 'in.v')).to eq(
        ['circt-verilog', '--detect-memories', '--ir-hw', 'in.v']
      )
      expect(described_class.circt_verilog_import_command_string(verilog_path: 'in.v')).to eq(
        'circt-verilog --detect-memories --ir-hw in.v'
      )
    end

    it 'rejects non-HW modes before invoking the frontend' do
      %w[--ir-moore --ir-llhd --ir-ast].each do |mode|
        expect {
          described_class.circt_verilog_import_command(verilog_path: 'in.v', extra_args: [mode])
        }.to raise_error(ArgumentError, /--ir-hw/)
      end
    end

    it 'does not duplicate detect-memories when explicitly requested' do
      expect(
        described_class.circt_verilog_import_command(
          verilog_path: 'in.v',
          extra_args: ['--detect-memories', '--ir-hw']
        )
      ).to eq(['circt-verilog', '--detect-memories', '--ir-hw', 'in.v'])
    end
  end

  describe '.arcilator_command' do
    it 'adds the shared split-functions threshold by default' do
      expect(
        described_class.arcilator_command(
          mlir_path: 'in.mlir',
          state_file: 'state.json',
          out_path: 'out.ll'
        )
      ).to eq(
        ['arcilator', 'in.mlir', '--split-funcs-threshold=100', '--state-file=state.json', '-o', 'out.ll']
      )
    end

    it 'preserves an explicit split-functions threshold override' do
      expect(
        described_class.arcilator_command(
          mlir_path: 'in.mlir',
          state_file: 'state.json',
          out_path: 'out.ll',
          extra_args: ['--observe-registers', '--split-funcs-threshold=250']
        )
      ).to eq(
        ['arcilator', 'in.mlir', '--observe-registers', '--split-funcs-threshold=250', '--state-file=state.json', '-o', 'out.ll']
      )
    end
  end

  describe '.verilog_to_circt_mlir' do
    it 'passes original sources through Moore and feeds typed bytecode to the HW lowering' do
      Dir.mktmpdir('tooling_spec_import') do |dir|
        status = instance_double(Process::Status, success?: true)
        out_path = File.join(dir, 'out.mlir')
        expect(Open3).to receive(:capture3).with('circt-verilog', '--detect-memories', '--ir-moore', 'in.v')
                                            .and_return(['moore input', 'frontend warning', status])
        allow(RHDL::Codegen::CIRCT::Host).to receive(:executable).and_return('/opt/rhdl/host')
        expect(RHDL::Codegen::CIRCT::Host).to receive(:materialize_initializers).with('moore input').and_return("llhd\0")
        expect(Open3).to receive(:capture3).with(
          'circt-opt', '--llhd-wrap-procedural-ops', '--emit-bytecode', stdin_data: "llhd\0"
        ).and_return(["wrapped\0", '', status])
        expect(RHDL::Codegen::CIRCT::Host).to receive(:lower_scf).with("wrapped\0").and_return("flow\0")
        expect(Open3).to receive(:capture3).with(
          'circt-opt', '--llhd-inline-calls', '--symbol-dce', '--llhd-mem2reg',
          '--llhd-hoist-signals', '--llhd-deseq', '--emit-bytecode', stdin_data: "flow\0"
        ).and_return(["inferred\0", '', status])
        expect(RHDL::Codegen::CIRCT::Host).to receive(:attach_presets).with("inferred\0").and_return("bc\0")
        expect(Open3).to receive(:capture3).with(
          'circt-verilog', '--format=mlir', '--ir-hw', '--detect-memories', '-', stdin_data: "bc\0"
        ).and_return(["hw.module @in() {\n  hw.output\n}\n", '', status])

        result = described_class.verilog_to_circt_mlir(verilog_path: 'in.v', out_path: out_path)
        expect(result[:success]).to be(true)
        expect(result[:command]).to include('--ir-moore', '/opt/rhdl/host materialize-initializers', '--llhd-deseq', 'attach-presets', '--ir-hw')
        expect(result[:stderr]).to eq('frontend warning')
        expect(result[:output_path]).to eq(out_path)
        expect(File.read(out_path)).to include('hw.module @in')
      end
    end

    it 'keeps the ordinary lowering for uninitialized hardware' do
      status = instance_double(Process::Status, success?: true)
      host = RHDL::Codegen::CIRCT::Host
      expect(Open3).to receive(:capture3).with('circt-verilog', '--detect-memories', '--ir-moore', 'in.v')
                                         .and_return(['original', '', status])
      expect(host).to receive(:materialize_initializers).with('original').and_return(nil)
      expect(host).not_to receive(:lower_scf)
      expect(host).not_to receive(:attach_presets)
      expect(Open3).to receive(:capture3).with(
        'circt-verilog', '--format=mlir', '--ir-hw', '--detect-memories', '-', stdin_data: 'original'
      ).and_return(["hw.module @in() { hw.output }\n", '', status])
      Dir.mktmpdir do |dir|
        result = described_class.verilog_to_circt_mlir(verilog_path: 'in.v', out_path: File.join(dir, 'out.mlir'))
        expect(result[:success]).to be(true)
        expect(result[:command]).not_to include('--llhd-deseq')
      end
    end

    it 'refuses an incompatible toolchain before writing an import or export' do
      expect(Open3).not_to receive(:capture3)
      Dir.mktmpdir('tooling_version') do |dir|
        tools = %w[circt-verilog firtool circt-opt].map do |name|
          path = File.join(dir, name)
          File.write(path, "#!/bin/sh\necho CIRCT firtool-1.4.0\n")
          File.chmod(0o755, path)
          path
        end
        results = [
          described_class.verilog_to_circt_mlir(verilog_path: 'in.v', out_path: 'out.mlir', tool: tools[0]),
          described_class.circt_mlir_to_verilog(mlir_path: 'in.mlir', out_path: 'out.v', tool: tools[1]),
          described_class.run_external_command(tool: tools[2], cmd: [tools[2], 'in.mlir'], out_path: 'out.mlir')
        ]
        results.each do |result|
          expect(result[:success]).to be(false)
          expect(result[:stderr]).to include(RHDL::Codegen::CIRCT::Verifier::RELEASE, 'firtool-1.4.0')
        end
      end
    end

    it 'selects the requested top before lowering and keeps the frontend diagnostic on failure' do
      Dir.mktmpdir('tooling_spec_import_top') do |dir|
        status = instance_double(Process::Status, success?: false)
        out_path = File.join(dir, 'out.mlir')
        expect(Open3).to receive(:capture3).with('circt-verilog', '--detect-memories', '--ir-moore', '--top=foo', 'in.v')
                                             .and_return(['', 'invalid foo', status])
        expect(RHDL::Codegen::CIRCT::Host).not_to receive(:materialize_initializers)
        result = described_class.verilog_to_circt_mlir(
          verilog_path: 'in.v', out_path: out_path, extra_args: ['--top=foo']
        )
        expect(result[:success]).to be(false)
        expect(result[:stderr]).to eq('invalid foo')
        expect(result[:command]).to include('--ir-moore', '--top')
        expect(File.exist?(out_path)).to be(false)
      end
    end

    it 'returns a descriptive failure for unsupported verilog import tools' do
      expect(Open3).not_to receive(:capture3)

      result = described_class.verilog_to_circt_mlir(
        verilog_path: 'in.v',
        out_path: 'out.mlir',
        tool: 'firtool'
      )
      expect(result[:success]).to be(false)
      expect(result[:stderr]).to include('requires circt-verilog')
      expect(result[:tool]).to eq('firtool')
    end
  end

  describe '.circt_mlir_to_verilog' do
    it 'invokes firtool export command with expected args by default' do
      status = instance_double(Process::Status, success?: true)
      expect(Open3).to receive(:capture3).with(
        'firtool',
        'in.mlir',
        '--verilog',
        '-o',
        'out.v',
        "--lowering-options=#{described_class::DEFAULT_FIRTOOL_LOWERING_OPTIONS}",
        '--format=mlir'
      ).and_return(['', '', status])

      result = described_class.circt_mlir_to_verilog(mlir_path: 'in.mlir', out_path: 'out.v')
      expect(result[:success]).to be(true)
      expect(result[:tool]).to eq('firtool')
      expect(result[:command]).to match(/--format\\?=mlir/)
      expect(result[:command]).to include('--verilog')
      expect(result[:command]).to match(/--lowering-options\\?=/)
      expect(result[:output_path]).to eq('out.v')
    end

    it 'invokes the canonical export tool when explicitly requested' do
      status = instance_double(Process::Status, success?: true)
      expect(Open3).to receive(:capture3).with(
        described_class::DEFAULT_VERILOG_EXPORT_TOOL,
        'in.mlir',
        '--verilog',
        '-o',
        'out.v',
        "--lowering-options=#{described_class::DEFAULT_FIRTOOL_LOWERING_OPTIONS}",
        '--format=mlir',
        '--split-verilog'
      ).and_return(['', '', status])

      result = described_class.circt_mlir_to_verilog(
        mlir_path: 'in.mlir',
        out_path: 'out.v',
        tool: described_class::DEFAULT_VERILOG_EXPORT_TOOL,
        extra_args: ['--split-verilog']
      )
      expect(result[:success]).to be(true)
      expect(result[:command]).to include('--verilog')
      expect(result[:command]).to include('--split-verilog')
    end

    it 'returns a failure result when tool is missing' do
      allow(Open3).to receive(:capture3).and_raise(Errno::ENOENT)

      result = described_class.circt_mlir_to_verilog(mlir_path: 'in.mlir', out_path: 'out.v')
      expect(result[:success]).to be(false)
      expect(result[:stderr]).to include('Tool not found')
    end
  end

  describe '.ghdl_analyze' do
    it 'invokes ghdl analyze command with expected args' do
      status = instance_double(Process::Status, success?: true)
      expect(Open3).to receive(:capture3).with(
        'ghdl', '-a', '--std=08', '--workdir=/tmp/ghdl_work', '--work=work', '-P/tmp/ghdl_work', 'leaf.vhd'
      ).and_return(['', '', status])

      result = described_class.ghdl_analyze(
        vhdl_path: 'leaf.vhd',
        workdir: '/tmp/ghdl_work'
      )
      expect(result[:success]).to be(true)
      expect(result[:command]).to include('ghdl')
      expect(result[:command]).to match(/--workdir\\?=\/tmp\/ghdl_work/)
    end
  end

  describe '.ghdl_synth_to_verilog' do
    it 'invokes ghdl synth command and writes stdout to output file' do
      status = instance_double(Process::Status, success?: true)
      expect(Open3).to receive(:capture3).with(
        'ghdl', '--synth', '--std=08', '--workdir=/tmp/ghdl_work', '--work=work', '-P/tmp/ghdl_work', '--out=verilog', 'leaf'
      ).and_return(["module leaf; endmodule\n", '', status])

      Dir.mktmpdir('tooling_spec_ghdl') do |dir|
        out = File.join(dir, 'leaf.v')
        result = described_class.ghdl_synth_to_verilog(
          entity: 'leaf',
          out_path: out,
          workdir: '/tmp/ghdl_work'
        )
        expect(result[:success]).to be(true)
        expect(File.exist?(out)).to be(true)
        expect(File.read(out)).to include('module leaf')
      end
    end
  end

  describe '.prepare_arc_mlir_from_verilog' do
    it 'builds arc-ready MLIR from a simple Verilog register without LLHD time ops' do
      skip 'circt-verilog or circt-opt not available' unless HdlToolchain.which('circt-verilog') && HdlToolchain.which('circt-opt')

      Dir.mktmpdir('tooling_prepare_arc') do |dir|
        verilog_path = File.join(dir, 'dff.v')
        File.write(verilog_path, <<~VERILOG)
          module dff(input clk, input d, output reg q);
            always @(posedge clk) q <= d;
          endmodule
        VERILOG

        result = described_class.prepare_arc_mlir_from_verilog(
          verilog_path: verilog_path,
          work_dir: File.join(dir, 'work')
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s
        expect(result).not_to have_key(:moore_mlir_path)
        expect(result.fetch(:core_mlir_path)).to eq(result.dig(:import, :output_path))
        expect(File.read(result.fetch(:core_mlir_path))).to eq(File.read(result.fetch(:source_mlir_path)))
        expect(result.fetch(:unsupported_modules)).to be_empty
        expect(result.fetch(:transformed_modules)).to include('dff')
        hwseq = File.read(result.fetch(:hwseq_mlir_path))
        expect(hwseq).not_to include('llhd.')
        expect(hwseq).to include('seq.firreg').or include('seq.compreg')
        expect(File.read(result.fetch(:arc_mlir_path))).to include('arc.')
      end
    end
  end

  describe '.prepare_arc_mlir_from_circt_mlir' do
    it 'builds shared hwseq and arc artifacts from canonical LLHD MLIR' do
      skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

      Dir.mktmpdir('tooling_prepare_arc_circt') do |dir|
        mlir_path = File.join(dir, 'dff.normalized.llhd.mlir')
        File.write(mlir_path, simple_dff_llhd)

        expect(RHDL::Codegen::CIRCT::Compiler).to receive(:normalize).and_call_original
        expect(RHDL::Codegen::CIRCT::ImportCleanup).not_to receive(:cleanup_imported_core_mlir)
        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'dff'
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s
        expect(result.fetch(:unsupported_modules)).to be_empty
        expect(result.fetch(:transformed_modules)).to eq(['dff'])
        expect(result.dig(:flatten, :success)).to be(true), result.dig(:flatten, :stderr).to_s
        expect(File.basename(result.fetch(:source_mlir_path))).to eq('01.dff.input.core.mlir')
        expect(File.basename(result.fetch(:dbg_stripped_mlir_path))).to eq('02.dff.dbg_stripped.core.mlir')
        expect(File.basename(result.fetch(:normalized_core_mlir_path))).to eq('03.dff.prepared.normalized.core.mlir')
        expect(File.basename(result.fetch(:hwseq_mlir_path))).to eq('04.dff.hwseq.mlir')
        expect(File.basename(result.fetch(:flattened_hwseq_mlir_path))).to eq('05.dff.flattened.hwseq.mlir')
        expect(File.basename(result.fetch(:flattened_cleaned_hwseq_mlir_path))).to eq('06.dff.flattened.cleaned.hwseq.mlir')
        expect(File.basename(result.fetch(:arc_mlir_path))).to eq('07.dff.arc.mlir')
        expect(File.read(result.fetch(:hwseq_mlir_path))).not_to include('llhd.')
        expect(File.read(result.fetch(:flattened_hwseq_mlir_path))).not_to include('llhd.')
        expect(File.read(result.fetch(:flattened_cleaned_hwseq_mlir_path))).not_to include('llhd.')
        expect(File.exist?(result.fetch(:arc_mlir_path))).to be(true)
        expect(File.read(result.fetch(:arc_mlir_path))).not_to include('llhd.')
      end
    end

    it 'supports syntax-only ARC cleanup without the importer cleanup round-trip' do
      skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

      Dir.mktmpdir('tooling_prepare_arc_circt_syntax_only') do |dir|
        mlir_path = File.join(dir, 'dff.normalized.llhd.mlir')
        File.write(mlir_path, simple_dff_llhd)

        allow(RHDL::Codegen::CIRCT::ImportCleanup).to receive(:cleanup_imported_core_mlir).and_call_original

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'dff',
          cleanup_mode: :syntax_only
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s
        expect(RHDL::Codegen::CIRCT::ImportCleanup).not_to have_received(:cleanup_imported_core_mlir)
        expect(File.read(result.fetch(:hwseq_mlir_path))).not_to include('llhd.')
      end
    end

    it 'supports llhd-only ARC cleanup through the shallow importer cleanup mode' do
      skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

      Dir.mktmpdir('tooling_prepare_arc_circt_llhd_only') do |dir|
        mlir_path = File.join(dir, 'dff.normalized.llhd.mlir')
        File.write(mlir_path, simple_dff_llhd)

        called_llhd_only = false
        allow(RHDL::Codegen::CIRCT::ImportCleanup).to receive(:cleanup_imported_core_mlir).and_wrap_original do |orig, text, **kwargs|
          called_llhd_only ||= kwargs[:llhd_only] == true
          orig.call(text, **kwargs)
        end

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'dff',
          cleanup_mode: :llhd_only
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s
        expect(called_llhd_only).to be(true)
        expect(File.read(result.fetch(:hwseq_mlir_path))).not_to include('llhd.')
      end
    end

    it 'applies requested module stubs before ARC preparation' do
      skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

      Dir.mktmpdir('tooling_prepare_arc_circt_stubbed') do |dir|
        mlir_path = File.join(dir, 'stubbed.mlir')
        File.write(mlir_path, <<~MLIR)
          hw.module @child(in %reset_in : i1, in %din : i8, out reset_out : i1, out dout : i8) {
            %false = hw.constant false
            %c1_i8 = hw.constant 1 : i8
            hw.output %false, %c1_i8 : i1, i8
          }

          hw.module @top(in %reset_in : i1, in %din : i8, out reset_out : i1, out dout : i8) {
            %child_reset, %child_dout = hw.instance "u_child" @child(reset_in: %reset_in : i1, din: %din : i8) -> (reset_out: i1, dout: i8)
            hw.output %child_reset, %child_dout : i1, i8
          }
        MLIR

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'stubbed',
          top: 'top',
          strict: true,
          stub_modules: [
            {
              name: 'child',
              outputs: {
                'reset_out' => { signal: 'reset_in' },
                'dout' => 9
              }
            }
          ]
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s
        hwseq_result = RHDL::Codegen.import_circt_mlir(
          File.read(result.fetch(:hwseq_mlir_path)),
          strict: true,
          top: 'top',
          resolve_forward_refs: true
        )
        expect(hwseq_result.success?).to be(true), hwseq_result.diagnostics.map(&:message).join("\n")
        child = hwseq_result.modules.find { |mod| mod.name.to_s == 'child' }
        expect(child).not_to be_nil
        expect(child.assigns.find { |assign| assign.target.to_s == 'reset_out' }&.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
        expect(child.assigns.find { |assign| assign.target.to_s == 'reset_out' }&.expr&.name).to eq('reset_in')
        expect(child.assigns.find { |assign| assign.target.to_s == 'dout' }&.expr).to be_a(RHDL::Codegen::CIRCT::IR::Literal)
        expect(child.assigns.find { |assign| assign.target.to_s == 'dout' }&.expr&.value).to eq(9)
      end
    end

    it 'runs a cleanup opt pass on flattened hwseq before ARC conversion' do
      status = instance_double(Process::Status, success?: true)

      Dir.mktmpdir('tooling_prepare_arc_circt_cleanup') do |dir|
        mlir_path = File.join(dir, 'top.mlir')
        work_dir = File.join(dir, 'work')
        File.write(mlir_path, <<~MLIR)
          hw.module @top(out out : i1) {
            %false = hw.constant false
            hw.output %false : i1
          }
        MLIR

        hwseq_path = File.join(work_dir, '04.top.hwseq.mlir')
        flattened_path = File.join(work_dir, '05.top.flattened.hwseq.mlir')
        cleaned_path = File.join(work_dir, '06.top.flattened.cleaned.hwseq.mlir')
        arc_path = File.join(work_dir, '07.top.arc.mlir')

        expect(Open3).to receive(:capture3).with(
          'circt-opt',
          hwseq_path,
          "--pass-pipeline=#{described_class::DEFAULT_ARC_FLATTEN_PIPELINE}",
          '-o',
          flattened_path
        ).ordered do
          FileUtils.mkdir_p(work_dir)
          File.write(flattened_path, "hw.module @top(out out : i1) {\n  %false = hw.constant false\n  hw.output %false : i1\n}\n")
          ['', '', status]
        end

        expect(Open3).to receive(:capture3).with(
          'circt-opt',
          flattened_path,
          '--canonicalize',
          '--cse',
          '-o',
          cleaned_path
        ).ordered do
          FileUtils.mkdir_p(work_dir)
          File.write(cleaned_path, "hw.module @top(out out : i1) {\n  %false = hw.constant false\n  hw.output %false : i1\n}\n")
          ['', '', status]
        end

        expect(Open3).to receive(:capture3).with(
          'circt-opt',
          cleaned_path,
          '--convert-to-arcs',
          '--arc-split-loops',
          '--arc-canonicalizer',
          '-o',
          arc_path
        ).ordered do
          FileUtils.mkdir_p(work_dir)
          File.write(arc_path, "arc.define @top() {\n}\n")
          ['', '', status]
        end

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: work_dir,
          base_name: 'top'
        )

        expect(result[:success]).to be(true)
        expect(result.dig(:flatten_cleanup, :success)).to be(true)
        expect(result.fetch(:flattened_cleaned_hwseq_mlir_path)).to eq(cleaned_path)
      end
    end

    it 'supports explicit include steps and can convert directly to ARC with loop splitting and ARC canonicalization' do
      status = instance_double(Process::Status, success?: true)

      Dir.mktmpdir('tooling_prepare_arc_circt_direct_arc') do |dir|
        mlir_path = File.join(dir, 'top.mlir')
        work_dir = File.join(dir, 'work')
        source_path = File.join(work_dir, '01.top.input.core.mlir')
        arc_path = File.join(work_dir, '07.top.arc.mlir')
        File.write(mlir_path, <<~MLIR)
          hw.module @top(out out : i1) {
            %false = hw.constant false
            hw.output %false : i1
          }
        MLIR

        expect(Open3).to receive(:capture3).with(
          'circt-opt',
          source_path,
          '--convert-to-arcs',
          '--arc-split-loops',
          '--arc-canonicalizer',
          '-o',
          arc_path
        ) do
          FileUtils.mkdir_p(work_dir)
          File.write(arc_path, "arc.define @top() {\n}\n")
          ['', '', status]
        end

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: work_dir,
          base_name: 'top',
          include: [:to_arc]
        )

        expect(result[:success]).to be(true)
        expect(result.fetch(:include_steps)).to eq([:to_arc])
        expect(result.fetch(:dbg_stripped_mlir_path)).to be_nil
        expect(result.fetch(:normalized_core_mlir_path)).to be_nil
        expect(result.fetch(:hwseq_mlir_path)).to be_nil
        expect(result.fetch(:flattened_hwseq_mlir_path)).to be_nil
        expect(result.fetch(:flattened_cleaned_hwseq_mlir_path)).to be_nil
        expect(result.fetch(:arc_mlir_path)).to eq(arc_path)
      end
    end

    it 'emits ARC MLIR that arcilator can lower on a simple design' do
      skip 'circt-opt or arcilator not available' unless HdlToolchain.which('circt-opt') && HdlToolchain.which('arcilator')

      Dir.mktmpdir('tooling_prepare_arc_circt_arcilator') do |dir|
        mlir_path = File.join(dir, 'dff.normalized.llhd.mlir')
        File.write(mlir_path, simple_dff_llhd)

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'dff'
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s

        ll_path = File.join(dir, 'work', 'dff.ll')
        state_path = File.join(dir, 'work', 'dff.state.json')
        command = ['arcilator', result.fetch(:arc_mlir_path), '--state-file=' + state_path, '-o', ll_path]
        expect(system(*command)).to be(true), "arcilator failed for #{result.fetch(:arc_mlir_path)}"
        expect(File.exist?(ll_path)).to be(true)
        expect(File.exist?(state_path)).to be(true)
      end
    end

    it 'emits hwseq MLIR that firtool accepts for Verilog export' do
      skip 'circt-opt or firtool not available' unless HdlToolchain.which('circt-opt') && HdlToolchain.which('firtool')

      Dir.mktmpdir('tooling_prepare_arc_circt_firtool') do |dir|
        mlir_path = File.join(dir, 'dff.normalized.llhd.mlir')
        File.write(mlir_path, simple_dff_llhd)

        result = described_class.prepare_arc_mlir_from_circt_mlir(
          mlir_path: mlir_path,
          work_dir: File.join(dir, 'work'),
          base_name: 'dff'
        )

        expect(result[:success]).to be(true), result.dig(:arc, :stderr).to_s

        verilog_path = File.join(dir, 'dff.v')
        export = described_class.circt_mlir_to_verilog(
          mlir_path: result.fetch(:hwseq_mlir_path),
          out_path: verilog_path
        )

        expect(export[:success]).to be(true), export[:stderr].to_s
        expect(File.read(verilog_path)).to include('module dff')
      end
    end
  end

  describe RHDL::Codegen::CIRCT::ArcilatorPresets do
    it 'uses only the optional initialization function reported by the layout' do
      expect(described_class.initializer('bank_initial')).to include('bank_initial(state);')
      expect(described_class.initializer(nil)).to include('(void)state;')
      expect { described_class.initializer('invalid symbol') }.to raise_error(ArgumentError, /initializer/)
    end
  end

  describe '.prepare_arcilator_input_from_circt_mlir' do
    it 'packs only Arcilator array presets and preserves registers, reset values and port names' do
      skip 'circt-opt or arcilator not available' unless HdlToolchain.which('circt-opt') && HdlToolchain.which('arcilator')

      Dir.mktmpdir('arcilator_array_preset') do |dir|
        path = File.join(dir, 'capture.mlir')
        File.write(path, <<~MLIR)
          hw.module @capture(in %clk : !seq.clock, in %rst : i1, in %rhdl_preset_0 : i16, out q : i16, out r : i16) {
            %input = hw.bitcast %rhdl_preset_0 : (i16) -> !hw.array<2xi8>
            %data = seq.firreg %input clock %clk preset 41986 : !hw.array<2xi8>
            %out = hw.bitcast %data : (!hw.array<2xi8>) -> i16
            %r = seq.firreg %data clock %clk sym @store reset sync %rst, %input preset 31685 {name = "s/backup"} : !hw.array<2xi8>
            %r_out = hw.bitcast %r : (!hw.array<2xi8>) -> i16
            hw.output %out, %r_out : i16, i16
          }
        MLIR
        prepared = described_class.prepare_arcilator_input_from_circt_mlir(mlir_path: path, work_dir: dir)
        input = described_class.arcilator_input_path!(prepared)
        cleaned = File.read(prepared.fetch(:flattened_cleaned_hwseq_mlir_path))
        expect(cleaned).to include('preset 41986 : !hw.array<2xi8>')
        packed = File.read(input)
        registers = lambda do |source|
          mod = RHDL::Codegen::CIRCT::Host.read(source).fetch('capture')
          mod.operations.select { |op| op.name == 'seq.firreg' }
        end
        before = registers.call(cleaned)
        after = registers.call(packed)
        expect(after.map { |op| op.attributes.fetch('name') }).to eq(%w[data s/backup])
        expect(after.map(&:attributes)).to eq(before.map(&:attributes))
        expect(after.map { |op| op.results.first.type }).to eq(%w[i16 i16])
        expect(after.map { |op| op.operands.length }).to eq([2, 4])
        state = File.join(dir, 'state.json')
        command = described_class.arcilator_command!(mlir_path: input, state_file: state,
                                                     out_path: File.join(dir, 'capture.ll'),
                                                     extra_args: ['--observe-registers'])
        expect(system(*command)).to be(true)
        states = JSON.parse(File.read(state)).first.fetch('states')
        widths = states.to_h { |signal| [signal.fetch('name'), signal.fetch('numBits')] }
        expect(widths).to include('rhdl_preset_0' => 16, 'q' => 16, 'r' => 16, 'data' => 16, 's/backup' => 16)
      end
    end

    it 'leaves feedback registers in HW/Seq for Arcilator to lower' do
      skip 'circt-opt or arcilator not available' unless HdlToolchain.which('circt-opt') && HdlToolchain.which('arcilator')

      Dir.mktmpdir('arcilator_feedback') do |dir|
        path = File.join(dir, 'capture.mlir')
        File.write(path, <<~MLIR)
          hw.module @capture(in %clk : !seq.clock, in %en : i1, in %d : i8, out q : i8) {
            %next = comb.mux %en, %d, %q : i8
            %q = seq.firreg %next clock %clk : i8
            hw.output %q : i8
          }
        MLIR
        prepared = described_class.prepare_arcilator_input_from_circt_mlir(mlir_path: path, work_dir: dir)
        expect(prepared[:success]).to be(true)
        expect(prepared.fetch(:include_steps)).not_to include(:to_arc)
        input = prepared.fetch(:arcilator_input_mlir_path)
        expect(input).to eq(prepared.fetch(:flattened_cleaned_hwseq_mlir_path))
        expect(File.read(input)).to include('seq.firreg')
        output = File.join(dir, 'capture.ll')
        expect(system('arcilator', input, '-o', output)).to be(true)
        expect(File.read(output)).to include('capture_eval')
      end
    end
  end

  describe '.preferred_arcilator_input_mlir_path' do
    it 'prefers cleaned flattened hwseq output when available' do
      Dir.mktmpdir('tooling_arcilator_input') do |dir|
        cleaned = File.join(dir, 'design.flattened.cleaned.hwseq.mlir')
        flattened = File.join(dir, 'design.flattened.hwseq.mlir')
        hwseq = File.join(dir, 'design.hwseq.mlir')
        arc = File.join(dir, 'design.arc.mlir')
        [cleaned, flattened, hwseq, arc].each { |path| File.write(path, "module {}\n") }

        expect(
          described_class.preferred_arcilator_input_mlir_path(
            flattened_cleaned_hwseq_mlir_path: cleaned,
            flattened_hwseq_mlir_path: flattened,
            hwseq_mlir_path: hwseq,
            arc_mlir_path: arc
          )
        ).to eq(cleaned)
      end
    end

    it 'falls back to the raw flattened artifact when the cleaned one is unavailable' do
      Dir.mktmpdir('tooling_arcilator_input_fallback') do |dir|
        flattened = File.join(dir, 'design.flattened.hwseq.mlir')
        hwseq = File.join(dir, 'design.hwseq.mlir')
        arc = File.join(dir, 'design.arc.mlir')
        [flattened, hwseq, arc].each { |path| File.write(path, "module {}\n") }

        expect(
          described_class.preferred_arcilator_input_mlir_path(
            flattened_cleaned_hwseq_mlir_path: File.join(dir, 'missing.flattened.cleaned.hwseq.mlir'),
            flattened_hwseq_mlir_path: flattened,
            hwseq_mlir_path: hwseq,
            arc_mlir_path: arc
          )
        ).to eq(flattened)
      end
    end

    it 'falls back to the first existing artifact when flattened artifacts are unavailable' do
      Dir.mktmpdir('tooling_arcilator_input_fallback_hwseq') do |dir|
        hwseq = File.join(dir, 'design.hwseq.mlir')
        arc = File.join(dir, 'design.arc.mlir')
        [hwseq, arc].each { |path| File.write(path, "module {}\n") }

        expect(
          described_class.preferred_arcilator_input_mlir_path(
            flattened_cleaned_hwseq_mlir_path: File.join(dir, 'missing.flattened.cleaned.hwseq.mlir'),
            flattened_hwseq_mlir_path: File.join(dir, 'missing.flattened.hwseq.mlir'),
            hwseq_mlir_path: hwseq,
            arc_mlir_path: arc
          )
        ).to eq(hwseq)
      end
    end
  end
end
