# Native IR simulation backends
require_relative "sim/native/ir/simulator"

# Verilog simulation backend utilities
require_relative "codegen/verilog/sim/verilog_simulator"
require_relative "codegen/source/source"
require_relative "codegen/schematic/schematic"

# CIRCT codegen (HW/Comb/Seq MLIR + compatibility aliases)
require_relative "codegen/circt/ir"
require_relative "codegen/circt/mlir"
require_relative "codegen/circt/import_result"
require_relative "codegen/circt/import_cleanup"
require_relative "codegen/circt/flatten"
require_relative "codegen/circt/raise"
require_relative "codegen/circt/runtime_json"
require_relative "codegen/circt/tooling"
require_relative "codegen/circt/firrtl"
require_relative "codegen/circt/design"
require_relative "codegen/circt/compiler"

# Netlist codegen (gate-level synthesis)
require_relative "codegen/netlist/ir"
require_relative "codegen/netlist/primitives"
require_relative "codegen/netlist/toposort"
require_relative "codegen/netlist/lower"
require_relative "sim/native/netlist/simulator"

require 'fileutils'
require 'tmpdir'

module RHDL
  module Codegen
    class << self
      # Behavior Verilog codegen
      def verilog(component, top_name: nil)
        verilog_via_circt(component, top_name: top_name)
      end
      alias_method :to_verilog, :verilog

      def write_verilog(component, path:, top_name: nil)
        File.write(path, verilog(component, top_name: top_name))
      end

      def write_verilog_via_circt(component, path:, top_name: nil,
                                  tool: CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL, extra_args: [])
        File.write(
          path,
          verilog_via_circt(component, top_name: top_name, tool: tool, extra_args: extra_args)
        )
      end

      # Compatibility aliases that now return CIRCT MLIR.
      def circt(component, top_name: nil)
        mlir(component, top_name: top_name)
      end
      alias_method :to_circt, :circt

      # IR alias retained alongside CIRCT naming.
      def ir(component, top_name: nil)
        circt(component, top_name: top_name)
      end
      alias_method :to_ir, :ir

      # FIRRTL text generated from CIRCT IR nodes.
      def firrtl(component, top_name: nil)
        firrtl_for_verilog(component, top_name: top_name)
      end
      alias_method :to_firrtl, :firrtl

      # CIRCT MLIR codegen (HW/Comb/Seq).
      def mlir(component, top_name: nil)
        unit = compiled_design(component, top_name)
        return unit.mlir if component.is_a?(CIRCT::Design)
        return unit.top_mlir if unit

        component.to_ir(top_name: top_name)
      end
      alias_method :to_mlir, :mlir

      # Export CIRCT text to Verilog using external tooling.
      # `input_format` is passed through to tool adapters that support explicit format selection.
      def verilog_from_mlir(mlir_text, tool: CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL, extra_args: [], input_format: nil, split: false)
        CIRCT::Verifier.verify!(mlir_text) unless input_format.to_s == 'fir'
        tmpdir = Dir.mktmpdir('rhdl_circt_verilog')
        mlir_path = File.join(tmpdir, 'input.mlir')
        out_path = File.join(tmpdir, split ? 'modules' : 'output.v')
        Dir.mkdir(out_path) if split
        File.write(mlir_path, mlir_text)

        result = CIRCT::Tooling.circt_mlir_to_verilog(
          mlir_path: mlir_path,
          out_path: out_path,
          tool: tool,
          extra_args: extra_args,
          input_format: input_format,
          split: split
        )

        unless result[:success]
          raise RuntimeError,
                "CIRCT MLIR->Verilog conversion failed with '#{tool}'.\nCommand: #{result[:command]}\n#{result[:stderr]}"
        end

        return normalize_verilog_text(File.read(out_path)) unless split

        Dir.glob('*.sv', base: out_path).to_h do |file|
          [File.basename(file, '.sv'), normalize_verilog_text(File.read(File.join(out_path, file)))]
        end
      ensure
        FileUtils.rm_rf(tmpdir) if tmpdir && Dir.exist?(tmpdir)
      end
      alias_method :to_verilog_from_mlir, :verilog_from_mlir

      # Export component via CIRCT path (RHDL DSL -> CIRCT MLIR -> external Verilog).
      def verilog_via_circt(component, top_name: nil, tool: CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL, extra_args: [])
        # Preserve the symbol table chosen by firtool. A name ending in
        # _fir can be a real port in this module or any of its children.
        verilog_from_mlir(
          mlir_for_verilog(component, top_name: top_name),
          tool: tool,
          extra_args: extra_args,
          input_format: 'mlir'
        )
      end
      alias_method :to_verilog_via_circt, :verilog_via_circt

      # A compiled translation unit already owns its top symbol and the
      # parameter bindings of every child. Export it without re-elaborating.
      def compiled_design(component, top_name)
        return CIRCT::Design.from_instance(component, top_name: top_name) if component.is_a?(RHDL::Sim::Component)
        return unless component.is_a?(CIRCT::Design)

        if top_name && top_name.to_s != component.top.name.to_s
          raise ArgumentError, "Cannot change the top name of a compiled design (#{component.top.name})"
        end

        component
      end
      private :compiled_design

      def mlir_for_verilog(component, top_name:)
        unit = compiled_design(component, top_name)
        return unit.mlir if unit

        if component.respond_to?(:to_mlir_hierarchy)
          component.to_mlir_hierarchy(top_name: top_name)
        elsif component.respond_to?(:to_ir)
          component.to_ir(top_name: top_name)
        elsif component.respond_to?(:to_circt_nodes)
          CIRCT::MLIR.generate(component.to_circt_nodes(top_name: top_name))
        else
          raise ArgumentError, "Component #{component.inspect} does not support CIRCT MLIR generation"
        end
      end

      def firrtl_for_verilog(component, top_name:)
        unit = compiled_design(component, top_name)
        return unit.firrtl if unit

        if component.respond_to?(:to_firrtl_hierarchy)
          component.to_firrtl_hierarchy(top_name: top_name)
        elsif component.respond_to?(:to_firrtl)
          component.to_firrtl(top_name: top_name)
        elsif component.respond_to?(:to_circt_nodes)
          CIRCT::FIRRTL.generate(component.to_circt_nodes(top_name: top_name))
        else
          raise ArgumentError, "Component #{component.inspect} does not support FIRRTL generation"
        end
      end

      def normalize_verilog_text(text)
        trailing_newline = text.end_with?("\n")
        normalized = text.lines.map do |line|
          line
            .tr("\t", ' ')
            .gsub(/ +/, ' ')
            .rstrip
        end.join("\n")
        trailing_newline ? "#{normalized}\n" : normalized
      end

      # Return a typed operation report from verified MLIR text or bytecode.
      def import_circt_mlir(text, strict: false, top: nil, extern_modules: [], resolve_forward_refs: true,
                            llhd_only: false)
        CIRCT::ImportResult.read(
          text,
          strict: strict,
          top: top,
          extern_modules: extern_modules,
          resolve_forward_refs: resolve_forward_refs,
          llhd_only: llhd_only
        )
      end

      # Raise CIRCT nodes/MLIR into in-memory Ruby DSL source strings.
      def raise_circt_sources(nodes_or_mlir, top: nil, strict: false)
        CIRCT::Raise.to_sources(nodes_or_mlir, top: top, strict: strict)
      end

      # Raise CIRCT nodes/MLIR into Ruby DSL source files.
      def raise_circt(nodes_or_mlir, out_dir:, top: nil, strict: false, format: false)
        CIRCT::Raise.to_dsl(nodes_or_mlir, out_dir: out_dir, top: top, strict: strict, format: format)
      end

      # Format a directory of raised RHDL DSL files.
      def format_raised_dsl(out_dir)
        CIRCT::Raise.format_output_dir(out_dir)
      end

      # Raise CIRCT nodes/MLIR into loaded Ruby DSL component classes.
      def raise_circt_components(nodes_or_mlir, namespace: Module.new, top: nil, strict: false)
        CIRCT::Raise.to_components(nodes_or_mlir, namespace: namespace, top: top, strict: strict)
      end

      def write_circt(component, path:, top_name: nil)
        File.write(path, circt(component, top_name: top_name))
      end

      def write_firrtl(component, path:, top_name: nil)
        File.write(path, firrtl(component, top_name: top_name))
      end

      # Component discovery and batch codegen

      # Find named DSL classes and HDL components with hardware declarations.
      def discover_components
        # A sequential block, memory or child hierarchy can define the
        # whole module. Such components need no combinational behavior block.
        definitions = %i[behavior_defined? sequential_defined? memory_dsl_defined? structure_defined?]
        ObjectSpace.each_object(Class).select do |klass|
          next false if klass == RHDL::Component || klass.name.nil?
          next true if klass.included_modules.include?(RHDL::DSL)

          klass < RHDL::Sim::Component &&
            definitions.any? { |method| klass.respond_to?(method) && klass.public_send(method) }
        end
      end

      # Export all discovered components to Verilog
      def all_to_verilog
        discover_components.map { |c| [c, c.to_verilog] }.to_h
      end

      # Export specific components to Verilog
      def export_verilog(component_classes)
        Array(component_classes).map { |c| [c, c.to_verilog] }.to_h
      end

      # Export all discovered components to files in a directory
      def export_all_to_files(output_dir)
        FileUtils.mkdir_p(output_dir)

        results = { verilog: {} }
        components = discover_components

        components.each do |component|
          component_name = component.name.split('::').last.underscore
          verilog_file = File.join(output_dir, "#{component_name}.v")
          File.write(verilog_file, component.to_verilog)
          results[:verilog][component] = verilog_file
        end

        results
      end

      # Export specific components to files in a directory
      def export_to_files(component_classes, output_dir)
        FileUtils.mkdir_p(output_dir)

        results = { verilog: {} }

        Array(component_classes).each do |component|
          component_name = component.name.split('::').last.underscore
          verilog_file = File.join(output_dir, "#{component_name}.v")
          File.write(verilog_file, component.to_verilog)
          results[:verilog][component] = verilog_file
        end

        results
      end

      # List all exportable components with their names
      def list_components
        discover_components.filter_map do |c|
          next if c.name.nil?

          {
            class: c,
            name: c.name.split('::').last.underscore,
            relative_path: component_relative_path(c),
            ports: c._ports.size,
            signals: c._signals.size,
            generics: c.respond_to?(:_generics) ? c._generics.size : 0
          }
        end
      end

      # Compute relative path from component class name
      def component_relative_path(component_class)
        parts = component_class.name.split('::')
        parts.shift if parts.first == 'RHDL'
        parts.shift if parts.first == 'HDL'
        parts.map(&:underscore).join('/')
      end
    end

  end

  CIRCT = Codegen::CIRCT unless const_defined?(:CIRCT)
end
