# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'json'

require_relative '../../../../examples/ao486/utilities/import/cpu_importer'
require_relative '../../../../examples/ao486/utilities/runners/hdl_model'

RSpec.describe 'AO486 imported CPU Arcilator compile', slow: true do
  def require_tools!
    import_tool = RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_IMPORT_TOOL
    skip "#{import_tool} not available" unless HdlToolchain.which(import_tool)
    skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')
    skip 'arcilator not available' unless HdlToolchain.which('arcilator')
  end

  it 'builds Arcilator artifacts from the imported CPU top without staged AO486 patches', timeout: 600 do
    require_tools!

    Dir.mktmpdir('ao486_cpu_arcilator_out') do |out_dir|
      Dir.mktmpdir('ao486_cpu_arcilator_ws') do |workspace|
        import_result = RHDL::Examples::AO486::Import::CpuImporter.new(
          output_dir: out_dir,
          workspace_dir: workspace,
          keep_workspace: true,
          maintain_directory_structure: false
        ).run

        expect(import_result.success?).to be(true), Array(import_result.diagnostics).join("\n")

        tooling = RHDL::Codegen::CIRCT::Tooling
        prepared = tooling.prepare_arcilator_input_from_circt_mlir(
          mlir_path: import_result.normalized_core_mlir_path,
          work_dir: File.join(out_dir, 'arc'),
          base_name: 'ao486_cpu',
          top: 'ao486'
        )

        errors = %i[normalize flatten flatten_cleanup].filter_map { |stage| prepared.dig(stage, :stderr) }
        expect(prepared[:success]).to be(true), errors.join("\n")
        expect(prepared.dig(:flatten, :success)).to be(true), prepared.dig(:flatten, :stderr).to_s
        expect(prepared.dig(:flatten_cleanup, :success)).to be(true), prepared.dig(:flatten_cleanup, :stderr).to_s
        expect(File.exist?(prepared.fetch(:flattened_hwseq_mlir_path))).to be(true)
        expect(File.exist?(prepared.fetch(:flattened_cleaned_hwseq_mlir_path))).to be(true)

        # Keep the RAM's asynchronous clear through import. Arcilator samples
        # it on the clock edge while the host holds reset across both phases.
        mlir_path = tooling.arcilator_input_path!(prepared)
        async_clear = File.foreach(mlir_path).find { |line| line.match?(/seq\.firreg .* reset async .* : i512\b/) }
        expect(async_clear).not_to be_nil, 'missing asynchronous clear on the imported 512-bit RAM'

        ll_path = File.join(out_dir, 'arc', 'ao486_cpu.ll')
        state_path = File.join(out_dir, 'arc', 'ao486_cpu.state.json')
        model = RHDL::Examples::AO486::HdlModel
        model.run!(*tooling.arcilator_command!(
          mlir_path: mlir_path, state_file: state_path, out_path: ll_path, extra_args: model::ARC_FLAGS
        ))

        expect(File.size(ll_path)).to be_positive
        cpu = JSON.parse(File.read(state_path)).find { |entry| entry.fetch('name') == 'ao486' }
        expect(cpu).not_to be_nil
        %w[clk rst_n].each do |name|
          expect(cpu.fetch('states')).to include(a_hash_including('name' => name, 'type' => 'input', 'numBits' => 1))
        end
      end
    end
  end
end
