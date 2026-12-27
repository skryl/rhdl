# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'digest'

require_relative '../../../support/ao486/module_signature'
require_relative '../../../../examples/ao486/utilities/import/system_importer'

RSpec.describe 'AO486 import AST roundtrip (full tree baseline)', slow: true do
  def diagnostic_summary(result)
    lines = []
    diagnostics = result.respond_to?(:diagnostics) ? Array(result.diagnostics) : []
    lines.concat(diagnostics.map { |diag| diagnostic_line(diag) })
    extra_raise = result.respond_to?(:raise_diagnostics) ? Array(result.raise_diagnostics) : []
    lines.concat(extra_raise.map { |diag| diagnostic_line(diag) })
    lines.join("\n")
  end

  def diagnostic_line(diag)
    return diag.to_s unless diag.respond_to?(:severity) && diag.respond_to?(:message)

    "[#{diag.severity}]#{diag.respond_to?(:op) && diag.op ? " #{diag.op}:" : ''} #{diag.message}"
  end

  def run_importer(out_dir:, workspace:)
    RHDL::Examples::AO486::Import::SystemImporter.new(
      output_dir: out_dir,
      workspace_dir: workspace,
      keep_workspace: true,
      import_strategy: :tree,
      fallback_to_stubbed: false,
      maintain_directory_structure: true
    ).run
  end

  def normalized_module_signatures(modules)
    modules.each_with_object({}) do |mod, acc|
      acc[mod.name.to_s] = AO486UnitSupport::ModuleSignature.new.signature(mod)
    end
  end

  def module_preview(module_names, limit: 10)
    sorted = Array(module_names).map(&:to_s).sort
    return 'none' if sorted.empty?

    preview = sorted.first(limit)
    omitted = sorted.length - preview.length
    suffix = omitted.positive? ? ", ... (+#{omitted} more)" : ''
    "#{preview.join(', ')}#{suffix}"
  end

  def collection_count(value)
    return 0 if value.nil?
    return value.length if value.respond_to?(:length)

    1
  end

  def stable_fingerprint(value)
    Digest::SHA256.hexdigest(Marshal.dump(value))[0, 12]
  rescue TypeError
    Digest::SHA256.hexdigest(value.inspect)[0, 12]
  end

  def module_field_diffs(source_sig, roundtrip_sig)
    fields = (source_sig.keys | roundtrip_sig.keys).sort_by(&:to_s)
    fields.each_with_object({}) do |field, acc|
      source_value = source_sig[field]
      roundtrip_value = roundtrip_sig[field]
      next if source_value == roundtrip_value

      acc[field] = {
        source_count: collection_count(source_value),
        roundtrip_count: collection_count(roundtrip_value),
        source_fingerprint: stable_fingerprint(source_value),
        roundtrip_fingerprint: stable_fingerprint(roundtrip_value)
      }
    end
  end

  def format_field_mismatch_counts(field_counts)
    return 'none' if field_counts.empty?

    field_counts.sort_by { |field, count| [-count, field.to_s] }
      .map { |field, count| "#{field}:#{count}" }
      .join(', ')
  end

  def format_top_modules(module_diffs, limit: 10)
    top_modules = module_diffs.sort_by { |name, fields| [-fields.size, name] }.first(limit)
    return 'none' if top_modules.empty?

    top_modules
      .map { |name, fields| "#{name}(#{fields.size} fields)" }
      .join(', ')
  end

  def diff_excerpt_limit
    limit = ENV.fetch('AO486_ROUNDTRIP_DIFF_EXCERPT', '0').to_i
    limit.positive? ? limit : 0
  end

  def format_module_diff_excerpt(module_diffs)
    limit = diff_excerpt_limit
    return [] unless limit.positive?

    top_modules = module_diffs.sort_by { |name, fields| [-fields.size, name] }.first(limit)
    lines = ["module_diff_excerpt(limit=#{limit})"]
    top_modules.each do |module_name, field_diffs|
      changed_fields = field_diffs.keys.map(&:to_s).sort.join(', ')
      lines << "  #{module_name}: #{changed_fields}"
      field_diffs.sort_by { |field, _detail| field.to_s }.each do |field, detail|
        lines << "    #{field}: source_count=#{detail[:source_count]} roundtrip_count=#{detail[:roundtrip_count]} " \
                 "source_fp=#{detail[:source_fingerprint]} roundtrip_fp=#{detail[:roundtrip_fingerprint]}"
      end
    end
    lines
  end

  def build_mismatch_summary(source_sigs:, roundtrip_sigs:, missing_modules:, extra_modules:, mismatched_modules:)
    lines = []
    lines << "missing=#{missing_modules.size} (#{module_preview(missing_modules)})"
    lines << "extra=#{extra_modules.size} (#{module_preview(extra_modules)})"
    lines << "mismatched=#{mismatched_modules.size} (#{module_preview(mismatched_modules)})"

    return lines.join("\n") if mismatched_modules.empty?

    module_diffs = mismatched_modules.sort.each_with_object({}) do |module_name, acc|
      acc[module_name] = module_field_diffs(
        source_sigs.fetch(module_name),
        roundtrip_sigs.fetch(module_name)
      )
    end

    field_counts = Hash.new(0)
    module_diffs.each_value do |field_diffs|
      field_diffs.each_key { |field| field_counts[field] += 1 }
    end

    lines << "field_mismatch_counts=#{format_field_mismatch_counts(field_counts)}"
    lines << "top_mismatched_modules=#{format_top_modules(module_diffs)}"
    lines << "set AO486_ROUNDTRIP_DIFF_EXCERPT=<n> for per-module field excerpt" if diff_excerpt_limit.zero?
    lines.concat(format_module_diff_excerpt(module_diffs))
    lines.join("\n")
  end

  it 'preserves normalized per-module AST signatures across CIRCT -> RHDL -> CIRCT for full import', timeout: 1800 do
    skip 'circt-verilog not available' unless HdlToolchain.which('circt-verilog')
    skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')

    Dir.mktmpdir('ao486_roundtrip_out') do |out_dir|
      Dir.mktmpdir('ao486_roundtrip_ws') do |workspace|
        import_result = run_importer(out_dir: out_dir, workspace: workspace)
        expect(import_result.success?).to be(true), diagnostic_summary(import_result)
        expect(import_result.strategy_used).to eq(:tree)

        source_mlir = File.read(import_result.normalized_core_mlir_path)
        expect(source_mlir).not_to include('llhd.')
        source_import = RHDL::Codegen.import_circt_mlir(source_mlir)
        expect(source_import.success?).to be(true), diagnostic_summary(source_import)

        raised = RHDL::Codegen.raise_circt_components(source_import.modules, namespace: Module.new, top: 'system')
        expect(raised.success?).to be(true), diagnostic_summary(raised)

        # Compile every reachable definition once, without borrowing any
        # imported operations. Missing and extra modules remain failures.
        roundtrip_mlir = raised.components.fetch('system').to_mlir_hierarchy(top_name: 'system', fresh: true)
        roundtrip_import = RHDL::Codegen.import_circt_mlir(roundtrip_mlir)
        expect(roundtrip_import.success?).to be(true), diagnostic_summary(roundtrip_import)

        source_sigs = normalized_module_signatures(source_import.modules)
        roundtrip_sigs = normalized_module_signatures(roundtrip_import.modules)

        missing_modules = source_sigs.keys - roundtrip_sigs.keys
        extra_modules = roundtrip_sigs.keys - source_sigs.keys
        common = source_sigs.keys & roundtrip_sigs.keys
        mismatched = common.reject { |name| source_sigs[name] == roundtrip_sigs[name] }

        mismatch_summary = build_mismatch_summary(
          source_sigs: source_sigs,
          roundtrip_sigs: roundtrip_sigs,
          missing_modules: missing_modules,
          extra_modules: extra_modules,
          mismatched_modules: mismatched
        )

        expect(missing_modules).to be_empty, mismatch_summary
        expect(extra_modules).to be_empty, mismatch_summary
        expect(mismatched).to be_empty, mismatch_summary
      end
    end
  end
end
