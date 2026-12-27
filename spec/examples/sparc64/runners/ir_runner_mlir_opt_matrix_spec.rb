# frozen_string_literal: true

require 'spec_helper'

require_relative '../../../support/sparc64/mlir_opt_matrix_support'
require_relative '../../../../examples/sparc64/utilities/integration/import_loader'

RSpec.describe Sparc64MlirOptMatrixSupport do
  it 'regenerates the matrix and profile inputs from raised Ruby without cached imported operations' do
    source = <<~MLIR
      hw.module @s1_top(in %a: i8, out y: i8) {
        hw.output %a : i8
      }
    MLIR
    raised = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, top: 's1_top', strict: true)
    expect(raised.success?).to be(true)
    top = raised.components.fetch('s1_top')
    expect(top).not_to receive(:cached_imported_circt_module)
    expect(described_class.export_raised_mlir(top, top_name: 's1_top')).to include('hw.output %a : i8')
  end
end

RSpec.describe 'SPARC64 IR compiler MLIR optimization matrix', slow: true do
  let(:report_path) { File.expand_path('../../../../tmp/sparc64_ir_compiler_mlir_opt_matrix/report.json', __dir__) }

  # Each variant builds both Arcilator and an independent 9–13 MB Rust
  # translation unit. Allow a cold build for each on a shared runner.
  matrix_timeout = Sparc64MlirOptMatrixSupport::VARIANTS.size * 40 * 60
  it 'runs circt-opt variants before measuring downstream RHDL import and hierarchy export sizes', timeout: matrix_timeout do
    skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

    report = Sparc64MlirOptMatrixSupport.build_report!(report_path: report_path)
    variants = report.fetch('variants')
    expect(variants.map { |v| v.fetch('id') }).to eq(%w[
      hw_flatten_modules_canonicalize_cse canonicalize_cse circt_opt_passthrough hw_flatten_modules
    ])
    failed = variants.reject { |variant| variant['success'] }
    expect(failed.map { |v| [v['id'], v['stage'], v['error_message']] }).to be_empty
    expect(report.fetch('circt_verilog_command')).to include('--ir-hw')
    variants.each do |variant|
      expect(variant.fetch('import_circt_mlir_seconds')).to be >= 0.0
      expect(variant.fetch('raise_circt_components_seconds')).to be >= 0.0
      expect(variant.fetch('to_mlir_hierarchy_seconds')).to be >= 0.0
      expect(variant.fetch('exported_mlir_bytes')).to be > 0
      expect(File.file?(variant.fetch('exported_mlir_path'))).to be(true)
      expect(variant.fetch('post_export_circt_opt').fetch('command')).to include('--hw-flatten-modules')
      expect(variant.fetch('post_export_circt_opt').fetch('command')).to include('--canonicalize')
      expect(variant.fetch('post_export_circt_opt').fetch('command')).to include('--cse')
      expect(variant.fetch('post_export_circt_opt').fetch('success')).to be(true)
      %w[arcilator_compile_backend ir_compiler_compile_backend].each do |key|
        result = variant.fetch(key)
        expect(result.fetch('available')).to be(true),
          "#{variant.fetch('id')} #{key}: #{result['reason'] || 'backend unavailable'}"
        expect(result.fetch('success')).to be(true),
          "#{variant.fetch('id')} #{key} (#{result['stage']}): #{result['error_message'] || result['stderr']}"
        if key == 'ir_compiler_compile_backend'
          expect(result.fetch('stage')).to eq('simulator_compile')
          expect(result.fetch('effective_input_format')).to eq('mlir')
        else
          expect(result.fetch('stage')).to eq('arcilator')
          expect(File.size?(result.fetch('llvm_ir_path'))).to be_truthy
          expect(File.size?(result.fetch('state_file_path'))).to be_truthy
        end
      end
    end
    expect(report.dig('best_success_variant', 'id')).not_to be_nil
    expect(report.fetch('importer_run_seconds')).to be >= 0.0
    expect(report.fetch('input_mlir_bytes')).to be > 0
    expect(File.file?(report_path)).to be(true)
  end
end
