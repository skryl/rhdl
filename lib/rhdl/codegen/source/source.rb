# frozen_string_literal: true

require 'pathname'
require 'time'

module RHDL
  module Codegen
    module Source
      module_function

      def collect_component_classes(top_class)
        classes = [top_class]
        if top_class.respond_to?(:collect_submodule_classes, true)
          classes.concat(Array(top_class.send(:collect_submodule_classes)))
        end
        classes.compact.uniq
      end

      def component_entry(component_class, relative_to: nil)
        module_name = component_class.verilog_module_name if component_class.respond_to?(:verilog_module_name)
        source_entry(component_class.name.to_s, module_name, relative_to)
      end

      def source_entry(class_name, module_name, relative_to)
        source_location = Object.const_source_location(class_name) unless class_name.to_s.empty?
        source_path = source_location&.first
        source_text = if source_path && File.file?(source_path)
                        File.read(source_path)
                      else
                        ''
                      end

        {
          component_class: class_name,
          module_name: module_name,
          source_path: relative_path(source_path, root: relative_to),
          rhdl_source: source_text
        }.compact
      end

      # A Ruby-only bundle is available without tools. Supplying a verified
      # design adds exactly the definitions and symbols used by the simulator.
      def bundle(top_class, runner: nil, relative_to: nil, design: nil)
        top_class_name = top_class.name.to_s
        if design
          verilog = Codegen.verilog_from_mlir(design.mlir, split: true)
          components = design.component_names.map do |name, class_name|
            source_entry(class_name, name, relative_to).merge(verilog_source: verilog.fetch(name))
          end
          top_entry = components.find { |entry| entry[:module_name] == design.top.name.to_s }
        else
          components = collect_component_classes(top_class).map do |component_class|
            component_entry(component_class, relative_to: relative_to)
          end
          top_entry = components.first
        end
        components.sort_by! { |entry| [entry[:component_class].to_s, entry[:module_name].to_s] }

        {
          format: 'rhdl.web.component_sources.v1',
          runner: runner,
          generated_at: Time.now.utc.iso8601,
          top_component_class: top_class_name,
          top: top_entry,
          components: components
        }.compact
      end

      def relative_path(path, root: nil)
        return nil unless path && !path.empty?
        return path unless root

        Pathname.new(path).relative_path_from(Pathname.new(root)).to_s
      rescue StandardError
        path
      end
    end
  end
end
