# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # Only compatibility diagnostics and pre-HW arrow signatures load the
      # old assembly reader. Native compilation, ordinary import and raising
      # all walk the same verified operations.
      autoload :Import, File.expand_path('import', __dir__)

      Diagnostic = Struct.new(:severity, :message, :line, :column, :op, keyword_init: true)

      class ImportResult
        attr_reader :modules, :diagnostics, :module_spans, :op_census, :module_diagnostics

        def self.read(text, strict:, top:, extern_modules:, resolve_forward_refs:, llhd_only:)
          if llhd_only || !resolve_forward_refs
            return Import.from_mlir(text, strict: strict, top: top, extern_modules: extern_modules,
                                    resolve_forward_refs: resolve_forward_refs, llhd_only: llhd_only)
          end

          design = Design.from_mlir(text, top: top)
          from_design(design)
        rescue Design::TopSelectionError => library
          library.report
        rescue ArgumentError => error
          if error.is_a?(InvalidModule) && (historical?(text) || incomplete?(text, error))
            return Import.from_mlir(text, strict: strict, top: top, extern_modules: extern_modules)
          end

          diagnostic = Diagnostic.new(severity: :error, message: error.message, op: 'import.verify')
          new(modules: [], diagnostics: [diagnostic])
        end

        def self.historical?(text)
          !text.b.start_with?("ML\xefR".b) &&
            text.match?(/^\s*hw\.module\s+(?:private\s+)?@[^\n(]+\([^)]*\)\s*->\s*\(/)
        end

        # An extern allowlist does not excuse an unrelated verifier failure.
        # Match diagnostics, never module names or source lines in the dump.
        def self.incomplete?(text, error)
          return false if text.b.start_with?("ML\xefR".b)

          error.message.match?(/error: [^\n]*(?:Cannot find module definition|unknown module|does not reference a valid module|unknown symbol)/i)
        end

        # All executable data comes from the verified operation graph. The
        # human-readable report also records offsets in the original input.
        def self.from_design(design)
          from_library(design.mlir, design.definitions) { design.typed_modules }
        end

        def self.from_library(mlir, definitions)
          require_relative 'typed_view'
          counts = Hash.new(0)
          definitions.each_value do |definition|
            counts[definition.kind] += 1
            definition.operations.each { |op| counts[op.name] += 1 }
          end
          spans = report_spans(mlir)
          # A mixed HDL inventory can contain submodules that are not
          # reachable from the simulation top. Raise each definition once.
          selected = (block_given? ? yield : []).to_h { |mod| [mod.name.to_s, mod] }
          modules = definitions.values.reject(&:external?).map do |definition|
            selected.fetch(definition.name) do
              TypedView.new(definitions, definition.name, local: true).build
            end
          end
          # Import reports have always used string parameter keys. Keep the
          # immutable design's native symbol table separate from the report.
          modules = modules.map do |mod|
            mod.parameters.empty? ? mod : mod.with(parameters: mod.parameters.transform_keys(&:to_s))
          end
          new(modules: modules, module_spans: spans, op_census: counts)
        rescue TypedView::Unsupported => error
          diagnostic = Diagnostic.new(severity: :error, message: error.message, op: error.operation || 'raise.typed_view')
          new(modules: [], diagnostics: [diagnostic], module_spans: spans, op_census: counts)
        end

        # This optional decoration is used only by CLI reports. A different
        # assembly layout, or absent positions, cannot change a hardware view.
        def self.report_spans(source)
          result = {}
          active = nil
          source.each_line.with_index(1) do |line, index|
            if (match = line.match(/\A(\s*)hw\.module\s+(?:private\s+)?@([\w.$-]+)/))
              active = match
              result[match[2]] = { start_line: index, end_line: nil }
            end
            next unless active
            next unless line.start_with?(active[1] + '}') || (active == match && line.include?('hw.output') && line.include?('}'))

            result[active[2]][:end_line] = index
            active = nil
          end
          result
        end
        private_class_method :report_spans

        def initialize(modules:, diagnostics: [], module_spans: {}, op_census: {}, module_diagnostics: {})
          @modules = modules
          @diagnostics = diagnostics
          @module_spans = module_spans
          @op_census = op_census
          @module_diagnostics = module_diagnostics
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end
    end
  end
end
