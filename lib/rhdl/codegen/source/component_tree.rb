# frozen_string_literal: true

require 'tsort'

module RHDL
  module Codegen
    module Source
      # The CIRCT raiser emits one class per file, with unqualified class
      # references in the instance declarations. Load dependencies before
      # their parents, so a declaration is never replayed after a NameError.
      # Each import gets its own constant table, even for identical tops.
      module ComponentTree
        module_function

        def load(directory, namespace: Module.new)
          root = File.expand_path(directory).freeze
          files = Dir.glob(File.join(root, '**', '*.rb')).sort
          raise ArgumentError, "No Ruby HDL files found in #{directory}" if files.empty?

          sources = {}
          dependencies = {}
          files.each do |path|
            source = File.read(path)
            name = source[/^[ \t]*class\s+([A-Z]\w*)\s*</, 1]
            raise ArgumentError, "Missing generated component class in #{path}" unless name
            raise ArgumentError, "Duplicate generated component #{name} in #{path}" if sources.key?(name)

            sources[name] = [source, path]
            dependencies[name] = source.scan(/^[ \t]*instance\s+:\w+,\s*([A-Z]\w*)\b(?!:)/).flatten.uniq
          end

          children = lambda do |name, &visit|
            dependencies.fetch(name).each do |child|
              # Never bind a missing generated child to an unrelated global.
              raise NameError, "Unknown component #{child} referenced by #{name} in #{directory}" unless sources.key?(child)

              visit.call(child)
            end
          end
          TSort.tsort(sources.method(:each_key), children).each do |name|
            source, path = sources.fetch(name)
            namespace.module_eval(source, path, 1)
            namespace.const_get(name, false).instance_variable_set(:@_rhdl_source_root, root)
          end
          namespace
        end
      end
    end
  end
end
