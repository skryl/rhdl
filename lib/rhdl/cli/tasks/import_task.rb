# frozen_string_literal: true

require_relative '../task'
require_relative '../../codegen/circt/mixed_sources'
require_relative '../../codegen/atomic_file'
require 'digest'
require 'fileutils'
require 'json'
require 'yaml'
require 'pathname'
require 'open3'
require 'set'

module RHDL
  module CLI
    module Tasks
      # Import task for CIRCT-based ingestion flows.
      # Verilog parsing/emission is delegated to external LLVM/CIRCT tooling.
      class ImportTask < Task
        include RHDL::Codegen::CIRCT::MixedStaging

        FormatResult = Struct.new(:success, :diagnostics, keyword_init: true) do
          def success?
            !!success
          end
        end

        def run
          require 'rhdl'

          mode = options[:mode]&.to_sym
          case mode
          when :verilog
            import_verilog
          when :mixed
            import_mixed
          when :circt
            import_circt_mlir
          else
            raise ArgumentError, "Unknown import mode: #{mode.inspect}. Expected :verilog, :mixed, or :circt"
          end
        end

        private

        def import_verilog
          input = fetch_input_path
          out_dir = fetch_out_dir
          ensure_dir(out_dir)

          base = File.basename(input, File.extname(input))
          mlir_out = options[:mlir_out] || File.join(out_dir, "#{base}.core.mlir")
          tool = RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_IMPORT_TOOL
          tool_args = default_verilog_import_tool_args(top_name: options[:top], extra_args: options[:tool_args])
          ensure_verilog_import_top!(tool_args, mode: :verilog)

          result = with_timed_step("Verilog -> CIRCT MLIR (#{tool})") do
            RHDL::Codegen::CIRCT::Tooling.verilog_to_circt_mlir(
              verilog_path: input,
              out_path: mlir_out,
              tool: tool,
              extra_args: tool_args
            )
          end

          unless result[:success]
            raise RuntimeError,
                  "Verilog->CIRCT conversion failed with '#{tool}'.\nCommand: #{result[:command]}\n#{result[:stderr]}"
          end

          puts "Wrote CIRCT MLIR: #{mlir_out}"
          puts "Command: #{result[:command]}"

          cleanup_imported_core_mlir!(
            mlir_out: mlir_out,
            top_name: options[:top]
          )

          return unless raise_to_dsl?

          run_raise_flow(
            mlir_out: mlir_out,
            out_dir: out_dir,
            artifact_paths: { core_mlir_path: mlir_out }
          )
        end

        def import_mixed
          out_dir = fetch_out_dir
          ensure_dir(out_dir)

          staging = with_timed_step('Mixed source staging') do
            build_mixed_import_staging(out_dir: out_dir)
          end
          staged_verilog_path = staging.fetch(:pure_verilog_entry_path)
          resolved_top_name = staging[:top_name]

          base = resolved_top_name || File.basename(staged_verilog_path, File.extname(staged_verilog_path))
          mlir_out = options[:mlir_out] || File.join(out_dir, "#{base}.core.mlir")
          tool = RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_IMPORT_TOOL
          tool_args = default_verilog_import_tool_args(
            top_name: resolved_top_name,
            extra_args: Array(options[:tool_args]) + Array(staging[:tool_args])
          )
          ensure_verilog_import_top!(tool_args, mode: :mixed)

          result = with_timed_step("Verilog -> CIRCT MLIR (#{tool})") do
            RHDL::Codegen::CIRCT::Tooling.verilog_to_circt_mlir(
              verilog_path: staged_verilog_path,
              out_path: mlir_out,
              tool: tool,
              extra_args: tool_args
            )
          end

          unless result[:success]
            raise RuntimeError,
                  "Mixed Verilog/VHDL->CIRCT conversion failed with '#{tool}'.\nCommand: #{result[:command]}\n#{result[:stderr]}"
          end

          puts "Wrote CIRCT MLIR: #{mlir_out}"
          puts "Command: #{result[:command]}"

          cleanup_imported_core_mlir!(
            mlir_out: mlir_out,
            top_name: resolved_top_name
          )

          return unless raise_to_dsl?

          verilog_artifacts = emit_normalized_verilog_from_core_mlir!(
            mlir_out: mlir_out,
            out_dir: out_dir,
            base: base
          )
          normalized_verilog_path = verilog_artifacts.fetch(:normalized_verilog_path)
          staging[:provenance] = staging.fetch(:provenance).merge(
            pure_verilog_root: staging.fetch(:pure_verilog_root),
            pure_verilog_entry_path: staging.fetch(:pure_verilog_entry_path),
            core_mlir_path: mlir_out,
            normalized_verilog_path: normalized_verilog_path,
            firtool_verilog_path: verilog_artifacts[:firtool_verilog_path]
          )

          run_raise_flow(
            mlir_out: mlir_out,
            out_dir: out_dir,
            top_override: resolved_top_name,
            mixed_provenance: staging[:provenance],
            artifact_paths: {
              pure_verilog_root: staging.fetch(:pure_verilog_root),
              pure_verilog_entry_path: staging.fetch(:pure_verilog_entry_path),
              core_mlir_path: mlir_out,
              normalized_verilog_path: normalized_verilog_path,
              firtool_verilog_path: verilog_artifacts[:firtool_verilog_path]
            }
          )
        end

        def import_circt_mlir
          input = fetch_input_path
          out_dir = fetch_out_dir
          ensure_dir(out_dir)

          unless raise_to_dsl?
            RHDL::Codegen::CIRCT::Design.from_mlir(File.binread(input), top: options[:top])
            puts "CIRCT MLIR ready: #{input}"
            return
          end

          # Never rewrite a user's source in place. Normalization and
          # explicit stubs belong to this import's output directory.
          core = input
          if needs_imported_core_cleanup?(File.read(input), stub_modules: options[:stub_modules])
            base = File.basename(input, File.extname(input))
            core = File.join(out_dir, "#{base}.core.mlir")
            FileUtils.cp(input, core)
            cleanup_imported_core_mlir!(mlir_out: core, top_name: options[:top])
          end
          run_raise_flow(mlir_out: core, out_dir: out_dir, artifact_paths: { core_mlir_path: core })
        end

        def default_verilog_import_tool_args(top_name:, extra_args:)
          args = Array(extra_args).dup
          args.unshift('--mlir-print-debuginfo') unless args.any? { |arg| arg.to_s.start_with?('--mlir-print-debuginfo') }
          top = top_name.to_s.strip
          return args if top.empty?
          return args if args.any? { |arg| arg.to_s.start_with?('--top=') }

          args.unshift("--top=#{top}")
        end

        def ensure_verilog_import_top!(tool_args, mode:)
          return unless options[:require_verilog_import_top]
          return if Array(tool_args).any? { |arg| arg.to_s.start_with?('--top=') }

          raise ArgumentError,
                "System import requires --top to be passed to circt-verilog during #{mode} Verilog -> MLIR conversion"
        end

        def run_raise_flow(mlir_out:, out_dir:, top_override: nil, mixed_provenance: nil, artifact_paths: nil)
          strict = options.fetch(:strict, true)
          extern_modules = Array(options[:extern_modules]).map(&:to_s)
          stub_modules = requested_stub_module_names
          top_name = top_override || options[:top]
          artifact_paths = (artifact_paths || {}).dup
          mixed_provenance = mixed_provenance&.dup

          import_result, design = with_timed_step('Parse/import CIRCT MLIR') do
            RHDL::Codegen::CIRCT::Design.import_mlir(
              File.read(mlir_out), strict: strict, top: top_name, extern_modules: extern_modules
            )
          end
          emit_diagnostics(import_result.diagnostics)
          top_name ||= design&.top_name

          runtime_json_path = emit_runtime_json_artifact!(
            design: design,
            out_dir: out_dir,
            mixed_mode: !mixed_provenance.nil?
          )
          if runtime_json_path
            artifact_paths[:runtime_json_path] = runtime_json_path
            mixed_provenance[:runtime_json_path] = runtime_json_path if mixed_provenance
          end

          raise_result = with_timed_step('Raise CIRCT -> RHDL files') do
            RHDL::Codegen.raise_circt(
              import_result.modules,
              out_dir: out_dir,
              top: top_name,
              strict: strict,
              format: false
            )
          end
          emit_diagnostics(raise_result.diagnostics)

          puts "Raised #{raise_result.files_written.length} DSL file(s):"
          raise_result.files_written.each { |path| puts "  - #{path}" }

          format_result = if format_output?
                            result = with_timed_step('Format RHDL output directory') do
                              RHDL::Codegen.format_raised_dsl(out_dir)
                            end
                            emit_diagnostics(result.diagnostics)
                            result
                          else
                            puts 'Import step: Skip formatting RHDL output directory'
                            FormatResult.new(success: true, diagnostics: [])
                          end

          combined_raise_diagnostics = Array(raise_result.diagnostics) + Array(format_result.diagnostics)
          raise_success = raise_result.success? && format_result.success?
          report_path = with_timed_step('Write import report') do
            write_report(
              out_dir: out_dir,
              strict: strict,
              extern_modules: extern_modules,
              stub_modules: stub_modules,
              top_name: top_name,
              import_result: import_result,
              raise_result: raise_result,
              raise_diagnostics: combined_raise_diagnostics,
              raise_success: raise_success,
              mixed_provenance: mixed_provenance,
              artifact_paths: artifact_paths
            )
          end
          puts "Wrote import report: #{report_path}"

          unless import_result.success? && raise_success
            raise RuntimeError, 'CIRCT import/raise completed with errors (partial output written)'
          end
        end

        def emit_diagnostics(diags)
          Array(diags).each do |diag|
            level = diag.severity.to_s.upcase
            op = diag.respond_to?(:op) && diag.op ? " #{diag.op}:" : ''
            puts "[#{level}]#{op} #{diag.message}"
          end
        end

        def write_report(out_dir:, strict:, extern_modules:, stub_modules:, top_name:, import_result:, raise_result:, raise_diagnostics: nil,
                         raise_success: nil, mixed_provenance: nil, artifact_paths: nil)
          raise_diagnostics ||= Array(raise_result.diagnostics)
          raise_success = raise_result.success? if raise_success.nil?
          path = options[:report] || File.join(out_dir, 'import_report.json')
          mixed_module_provenance = build_mixed_module_provenance(
            mixed_provenance: mixed_provenance,
            files_written: Array(raise_result.files_written)
          )
          stub_set = stub_modules.to_set
          report = {
            success: import_result.success? && raise_success,
            strict: strict,
            top: top_name,
            extern_modules: extern_modules,
            stub_modules: stub_modules,
            module_count: import_result.modules.length,
            raised_files: Array(raise_result.files_written).sort,
            op_census: import_result.op_census,
            modules: import_result.modules.map do |mod|
              mod_name = mod.name.to_s
              module_diags = Array(import_result.module_diagnostics.fetch(mod_name, []))
              span = import_result.module_spans[mod_name] || {}
              dsl_features = RHDL::Codegen::CIRCT::Raise.dsl_features_for_module(mod)
              {
                name: mod_name,
                start_line: span[:start_line],
                end_line: span[:end_line],
                expected_dsl_features: {
                  behavior: !!dsl_features[:behavior],
                  sequential: !!dsl_features[:sequential],
                  memory: !!dsl_features[:memory]
                },
                stubbed: stub_set.include?(mod_name),
                import_errors: module_diags.count { |diag| diag.severity.to_s == 'error' },
                import_warnings: module_diags.count { |diag| diag.severity.to_s == 'warning' },
                import_diagnostics: module_diags.map { |diag| diagnostic_to_hash(diag) }
              }.merge(mixed_module_provenance.fetch(mod_name, {}))
            end,
            import_diagnostics: Array(import_result.diagnostics).map { |diag| diagnostic_to_hash(diag) },
            raise_diagnostics: Array(raise_diagnostics).map { |diag| diagnostic_to_hash(diag) }
          }
          report[:mixed_import] = mixed_provenance if mixed_provenance
          report[:artifacts] = artifact_paths if artifact_paths

          RHDL::Codegen::AtomicFile.write(path) { |io| io.write(JSON.pretty_generate(report)) }
          path
        end

        def diagnostic_to_hash(diag)
          {
            severity: diag.respond_to?(:severity) ? diag.severity.to_s : nil,
            op: diag.respond_to?(:op) ? diag.op : nil,
            message: diag.respond_to?(:message) ? diag.message : diag.to_s,
            line: diag.respond_to?(:line) ? diag.line : nil,
            column: diag.respond_to?(:column) ? diag.column : nil
          }
        end

        def build_mixed_module_provenance(mixed_provenance:, files_written:)
          return {} unless mixed_provenance

          staged_inventory = mixed_staged_module_inventory(
            Array(mixed_provenance[:pure_verilog_files] || mixed_provenance['pure_verilog_files'])
          )
          raised_inventory = mixed_raised_module_inventory(files_written)
          synth_inventory = mixed_vhdl_synth_inventory(
            Array(mixed_provenance[:vhdl_synth_outputs] || mixed_provenance['vhdl_synth_outputs'])
          )

          (staged_inventory.keys | raised_inventory.keys).each_with_object({}) do |module_name, acc|
            staged = staged_inventory[module_name]
            raised = raised_inventory[module_name]
            synth = staged && synth_inventory[File.expand_path(staged[:path])]

            entry = {
              verilog_module_name: module_name,
              ruby_class_name: raised && raised[:ruby_class_name],
              raised_rhdl_path: raised && raised[:raised_rhdl_path],
              staged_verilog_path: staged && staged[:path],
              staged_verilog_module_name: staged && staged[:module_name],
              origin_kind: staged && staged[:origin_kind],
              source_kind: staged && mixed_source_kind_for_origin(staged[:origin_kind]),
              original_source_path: staged && staged[:original_source_path],
              emitted_dsl_features: raised && raised[:dsl_features],
              emitted_base_class: raised && raised[:base_class],
              vhdl_synth: synth
            }.compact
            acc[module_name] = entry unless entry.empty?
          end
        end

        def mixed_staged_module_inventory(pure_verilog_files)
          Array(pure_verilog_files).each_with_object({}) do |entry, acc|
            path = File.expand_path(entry['path'] || entry[:path])
            next unless File.file?(path)

            primary_module_name = (entry['primary_module_name'] || entry[:primary_module_name]).to_s
            base_origin_kind = (entry['origin_kind'] || entry[:origin_kind]).to_s
            generated = entry.key?('generated') ? entry['generated'] : entry[:generated]
            base_origin_kind = 'source_verilog' if base_origin_kind.empty? && !generated
            base_origin_kind = 'source_vhdl_generated' if base_origin_kind.empty? && generated
            original_source_path = entry['original_source_path'] || entry[:original_source_path]

            module_names =
              Array(entry['declared_modules'] || entry[:declared_modules]).map(&:to_s).reject(&:empty?)
            module_names = parse_verilog_module_names_for_report(path) if module_names.empty?

            module_names.each do |module_name|
              origin_kind =
                if base_origin_kind == 'source_vhdl_generated' &&
                   !primary_module_name.empty? &&
                   module_name != primary_module_name
                  'generated_helper'
                else
                  base_origin_kind
                end

              acc[module_name] = {
                module_name: module_name,
                path: path,
                origin_kind: origin_kind,
                original_source_path: original_source_path
              }
            end
          end
        end

        def mixed_raised_module_inventory(files_written)
          Array(files_written).each_with_object({}) do |path, acc|
            next unless File.file?(path)

            text = File.read(path)
            module_name = text[/def\s+self\.verilog_module_name.*?\n\s*["']([^"']+)["']/m, 1]
            next if module_name.nil? || module_name.empty?

            ruby_class_name = text[/^class\s+([A-Za-z0-9_:]+)\s+</, 1]
            base_class = text[/^class\s+[A-Za-z0-9_:]+\s+<\s+([A-Za-z0-9_:]+)/, 1]
            dsl_features = []
            dsl_features << 'behavior' if text.include?('behavior do')
            dsl_features << 'sequential' if text.include?('include RHDL::DSL::Sequential')
            dsl_features << 'memory' if text.include?('include RHDL::DSL::Memory')

            acc[module_name] = {
              ruby_class_name: ruby_class_name,
              raised_rhdl_path: path,
              base_class: base_class,
              dsl_features: dsl_features
            }
          end
        end

        def mixed_vhdl_synth_inventory(outputs)
          Array(outputs).each_with_object({}) do |entry, acc|
            output_path = entry['output_path'] || entry[:output_path]
            next if output_path.nil? || output_path.to_s.empty?

            acc[File.expand_path(output_path)] = {
              entity: entry['entity'] || entry[:entity],
              module_name: entry['module_name'] || entry[:module_name],
              library: entry['library'] || entry[:library],
              standard: entry['standard'] || entry[:standard],
              workdir: entry['workdir'] || entry[:workdir],
              extra_args: entry['extra_args'] || entry[:extra_args],
              source_path: entry['source_path'] || entry[:source_path]
            }.compact
          end
        end

        def mixed_source_kind_for_origin(origin_kind)
          case origin_kind.to_s
          when 'source_verilog'
            'verilog'
          when 'source_vhdl_generated', 'generated_helper'
            'generated_vhdl'
          else
            origin_kind.to_s
          end
        end

        def fetch_input_path
          input = options[:input]
          raise ArgumentError, 'Input file is required (--input)' if input.nil? || input.strip.empty?
          raise ArgumentError, "Input file not found: #{input}" unless File.exist?(input)

          input
        end

        def fetch_out_dir
          out_dir = options[:out]
          raise ArgumentError, 'Output directory is required (--out)' if out_dir.nil? || out_dir.strip.empty?

          out_dir
        end

        def raise_to_dsl?
          options.fetch(:raise_to_dsl, true)
        end

        def format_output?
          options.fetch(:format_output, options.fetch(:format, false))
        end

        def emit_normalized_verilog_from_core_mlir!(mlir_out:, out_dir:, base:)
          normalized_verilog_path = File.join(out_dir, '.mixed_import', "#{base}.normalized.v")
          firtool_verilog_path = File.join(out_dir, '.mixed_import', "#{base}.firtool.v")
          result = with_timed_step(
            "Export normalized Verilog (#{RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL})"
          ) do
            RHDL::Codegen::CIRCT::Tooling.circt_mlir_to_verilog(
              mlir_path: mlir_out,
              out_path: firtool_verilog_path,
              tool: RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL
            )
          end
          unless result[:success]
            raise RuntimeError,
                  "CIRCT->Verilog export failed with '#{RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL}'.\nCommand: #{result[:command]}\n#{result[:stderr]}"
          end

          FileUtils.cp(firtool_verilog_path, normalized_verilog_path)
          puts "Wrote raw firtool Verilog: #{firtool_verilog_path}"
          puts "Wrote normalized Verilog: #{normalized_verilog_path}"
          {
            normalized_verilog_path: normalized_verilog_path,
            firtool_verilog_path: firtool_verilog_path
          }
        end

        def emit_runtime_json_artifact!(design:, out_dir:, mixed_mode:)
          return nil unless options[:emit_runtime_json]
          return nil unless design

          # Export the same verified artifact used by the raising report.
          resolved_top = design.top_name
          runtime_json_path =
            if mixed_mode
              File.join(out_dir, '.mixed_import', "#{resolved_top}.runtime.json")
            else
              File.join(out_dir, "#{resolved_top}.runtime.json")
            end

          with_timed_step('Emit imported runtime JSON artifact') do
            flat = design.flat
            FileUtils.mkdir_p(File.dirname(runtime_json_path))
            RHDL::Codegen::AtomicFile.write(runtime_json_path) do |io|
              RHDL::Codegen::CIRCT::RuntimeJSON.dump_to_io(flat, io, compact_exprs: true)
            end
          end
          puts "Wrote runtime JSON: #{runtime_json_path}"
          runtime_json_path
        end

        def cleanup_imported_core_mlir!(mlir_out:, top_name:)
          return nil unless File.file?(mlir_out)

          text = File.read(mlir_out)
          stub_modules = options[:stub_modules]
          unless needs_imported_core_cleanup?(text, stub_modules: stub_modules)
            RHDL::Codegen::CIRCT::Verifier.verify!(text)
            puts 'Import step: Skip imported CIRCT core cleanup (no cleanup markers or stub modules requested)'
            return nil
          end

          # Standalone fragments with missing definitions or explicit stubs
          # use the compatibility preprocessor before linkage and verification.
          if requested_stub_module_names(stub_modules).empty? && Array(options[:extern_modules]).empty?
            with_timed_step('Cleanup imported CIRCT core MLIR') do
              clean, = RHDL::Codegen::CIRCT::Compiler.normalize(mlir_out, wired_or: Array(options[:wired_or]))
              design = RHDL::Codegen::CIRCT::Design.from_mlir(clean, top: top_name)
              design.typed_modules if raise_to_dsl?
              File.write(mlir_out, clean)
            rescue ArgumentError => error
              raise RuntimeError, "Imported CIRCT core cleanup failed: #{error.message}"
            end
            puts "Wrote cleaned CIRCT MLIR: #{mlir_out}"
            return
          end

          cleanup = with_timed_step('Cleanup imported CIRCT core MLIR') do
            text = RHDL::Codegen::CIRCT::Tooling.lower_core_control_flow(mlir_out) if text.include?('llhd.')
            RHDL::Codegen::CIRCT::ImportCleanup.cleanup_imported_core_mlir(
              text,
              strict: options.fetch(:strict, true),
              top: top_name,
              extern_modules: Array(options[:extern_modules]).map(&:to_s),
              stub_modules: stub_modules
            )
          end
          emit_diagnostics(cleanup.import_result.diagnostics)
          unless cleanup.success?
            error = cleanup.import_result.diagnostics.find { |diag| diag.severity.to_s == 'error' }
            raise RuntimeError, ['Imported CIRCT core cleanup failed', error&.message].compact.join(': ')
          end

          RHDL::Codegen::CIRCT::Verifier.verify!(cleanup.cleaned_text)
          File.write(mlir_out, cleanup.cleaned_text)
          puts "Wrote cleaned CIRCT MLIR: #{mlir_out}"
          cleanup.import_result
        end

        def needs_imported_core_cleanup?(text, stub_modules: nil)
          text.include?('llhd.') || requested_stub_module_names(stub_modules).any?
        end

        def requested_stub_module_names(stub_modules = options[:stub_modules])
          Array(stub_modules).filter_map do |entry|
            case entry
            when String, Symbol
              name = entry.to_s.strip
              name unless name.empty?
            when Hash
              name = (entry[:name] || entry['name'] || entry[:module] || entry['module']).to_s.strip
              name unless name.empty?
            end
          end.uniq.sort
        end

        def with_timed_step(label)
          puts "Import step: #{label}"
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          result = yield
          puts "Import step complete: #{label} (#{format_step_duration(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at)})"
          result
        rescue StandardError
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
          puts "Import step failed: #{label} after #{format_step_duration(elapsed)}"
          raise
        end

        def format_step_duration(seconds)
          format('%.2fs', seconds)
        end
      end
    end
  end
end
