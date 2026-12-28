# frozen_string_literal: true

require 'json'
require 'rhdl/hdl'

module RHDL
  module Examples
    module GameBoy
      # Loader for selecting which Game Boy HDL source tree to use at runtime.
      module HdlLoader
        HDL_DIR_ENV = 'RHDL_GAMEBOY_HDL_DIR'
        DEFAULT_HDL_DIR = File.expand_path('../hdl', __dir__).freeze
        ORDERED_COMPONENT_FILES = %w[
          cpu/alu
          cpu/registers
          cpu/mcode
          cpu/sm83
          ppu/sprites
          ppu/lcd
          ppu/video
          apu/channel_square
          apu/channel_wave
          apu/channel_noise
          apu/sound
          memory/dpram
          memory/spram
          dma/hdma
          mappers/mappers
          timer
          link
          speedcontrol
          gb
        ].freeze

        class << self
          def resolve_hdl_dir(hdl_dir: nil)
            path = File.expand_path(hdl_dir || ENV[HDL_DIR_ENV] || DEFAULT_HDL_DIR)
            # A checkout also exposes the hand-written tree at examples/gameboy/hdl.
            File.identical?(path, DEFAULT_HDL_DIR) ? DEFAULT_HDL_DIR : path
          end

          def loaded_from
            @loaded_from
          end

          def configure!(hdl_dir: nil)
            resolved = resolve_hdl_dir(hdl_dir: hdl_dir)
            if loaded_from && loaded_from != resolved
              raise ArgumentError,
                    "Game Boy HDL is already loaded from #{loaded_from}; "\
                    "cannot switch to #{resolved} in the same process"
            end
            ENV[HDL_DIR_ENV] = resolved
            resolved
          end

          def load_component_tree!(hdl_dir: nil)
            resolved = configure!(hdl_dir: hdl_dir)
            raise ArgumentError, "Game Boy HDL directory not found: #{resolved}" unless Dir.exist?(resolved)
            return resolved if loaded_from == resolved

            if resolved == DEFAULT_HDL_DIR
              require_ordered_components(resolved)
            else
              require_component_files(resolved)
              install_import_compat_aliases
            end

            @loaded_from = resolved
            resolved
          end

          # Imported runners can coexist with the hand-written model and
          # each other. Only the hand-written entry point loads global files.
          def component_class(hdl_dir:, top: nil)
            root = resolve_hdl_dir(hdl_dir: hdl_dir)
            if root == DEFAULT_HDL_DIR
              configure!(hdl_dir: root)
              require_relative '../hdl/gameboy'
              return ::RHDL::Examples::GameBoy::Gameboy
            end

            top_name = top || default_import_top_name(resolved_hdl_dir: root)
            if top_name.to_s.empty?
              raise ArgumentError,
                    "Imported Game Boy HDL at #{root} does not define a wrapper top. "\
                    "Re-run the importer or pass --top explicitly."
            end

            require 'rhdl/codegen/source/component_tree'
            namespace = RHDL::Codegen::Source::ComponentTree.load(root)
            name = camelize_name(top_name.to_s)
            component = namespace.const_get(name, false) if namespace.const_defined?(name, false)
            return component if component.is_a?(Class) && component.respond_to?(:to_circt_design)

            raise NameError, "Unable to resolve imported Game Boy top component '#{top_name}' "\
                             "(expected class '#{name}') in #{root}"
          end

          def default_import_top_name(resolved_hdl_dir:)
            report_path = File.expand_path(File.join(resolved_hdl_dir, 'import_report.json'))
            if File.file?(report_path)
              begin
                report = JSON.parse(File.read(report_path))
                wrapper_name = report.dig('import_wrapper', 'class_name')
                return wrapper_name unless wrapper_name.to_s.empty?
              rescue JSON::ParserError
                # Fall through to static path probes.
              end
            end

            wrapper_path = File.join(resolved_hdl_dir, 'gameboy.rb')
            return 'Gameboy' if File.file?(wrapper_path)

            nil
          end

          private

          def camelize_name(value)
            tokens = value.to_s
                          .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
                          .gsub(/([a-z\d])([A-Z])/, '\1_\2')
                          .tr('-', '_')
                          .split('_')
                          .reject(&:empty?)
            tokens.map(&:capitalize).join
          end

          def require_ordered_components(root)
            ORDERED_COMPONENT_FILES.each do |relative|
              path = File.join(root, "#{relative}.rb")
              raise ArgumentError, "Expected Game Boy HDL file missing: #{path}" unless File.file?(path)

              require path
            end
          end

          def require_component_files(root)
            files = Dir.glob(File.join(root, '**', '*.rb')).sort
            raise ArgumentError, "No Ruby HDL files found in #{root}" if files.empty?

            # Each generated file declares a top-level class. Register the
            # names before loading bodies so Ruby can resolve dependencies
            # without replaying half-evaluated DSL declarations.
            registered = {}
            files.each do |path|
              name = File.foreach(path).filter_map { |line| line[/^class\s+([A-Z]\w*)\b(?!:)/, 1] }.first
              next unless name && !Object.const_defined?(name, false)

              Object.autoload(name, path)
              registered[name] = path
            end
            files.each { |path| require path }
          ensure
            registered&.each do |name, path|
              Object.send(:remove_const, name) if Object.autoload?(name, false) == path
            end
          end

          def install_import_compat_aliases
            if Object.const_defined?(:Gb, false) && !Object.const_defined?(:GB, false)
              Object.const_set(:GB, Object.const_get(:Gb, false))
            end
          end
        end
      end
    end
  end
end
