# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'yaml'
require 'pathname'
require 'set'
require 'rhdl/codegen/circt/tooling'

module RHDL
  module Codegen
    module CIRCT
      # Shared by the command line and the programmatic frontend. Keep the
      # staging report independent of optional Ruby source generation.
      module MixedStaging
        SUPPORTED_MIXED_MANIFEST_EXTENSIONS = %w[.yml .yaml .json].freeze
        VERILOG_EXTENSIONS = %w[.v .sv .vh].freeze
        VHDL_EXTENSIONS = %w[.vhd .vhdl].freeze
        SOURCE_EXTENSIONS = (VERILOG_EXTENSIONS + VHDL_EXTENSIONS).freeze

        private

        def parse_verilog_module_names_for_report(path)
          parse_verilog_module_names_text_for_report(File.read(path))
        end

        def parse_verilog_module_names_text_for_report(text)
          strip_verilog_comments_for_report(text).scan(/\bmodule\s+([A-Za-z_][A-Za-z0-9_$]*)\b/).flatten.uniq
        end

        def strip_verilog_comments_for_report(text)
          text.gsub(%r{//.*$}, '').gsub(%r{/[*].*?[*]/}m, '')
        end

        def build_mixed_import_staging(out_dir:)
          config = resolve_mixed_import_config(out_dir: out_dir)
          staging_dir = File.join(out_dir, '.mixed_import')
          pure_verilog_root = File.join(staging_dir, 'pure_verilog')
          generated_dir = File.join(pure_verilog_root, 'generated_vhdl')
          pure_verilog_entry_path = File.join(staging_dir, 'pure_verilog_entry.v')
          FileUtils.rm_rf(pure_verilog_root)
          FileUtils.mkdir_p(generated_dir)

          analysis_commands = []
          synth_outputs = []
          generated_verilog_files = []
          generated_verilog_entries = []
          generated_entity_outputs = {}
          vhdl_standard = config.fetch(:vhdl_standard, '08')
          vhdl_workdir = config.fetch(:vhdl_workdir)
          vhdl_analyze_args = Array(config[:vhdl_analyze_args])
          vhdl_synth_args = Array(config[:vhdl_synth_args])
          FileUtils.mkdir_p(vhdl_workdir)

          unless config[:vhdl_files].empty?
            with_timed_step("Analyze VHDL sources (#{config[:vhdl_files].length} file(s))") do
              analyze_vhdl_files!(
                vhdl_files: config[:vhdl_files],
                workdir: vhdl_workdir,
                std: vhdl_standard,
                analyze_args: vhdl_analyze_args,
                analysis_commands: analysis_commands
              )
            end

            vhdl_inputs = config[:vhdl_files].map { |entry| entry.fetch(:path) }.to_set
            synth_targets = Array(config[:vhdl_synth_targets])
            synth_targets = mixed_vhdl_synth_targets(config) if synth_targets.empty?
            specialization = expand_vhdl_synth_targets_for_specializations(
              synth_targets: synth_targets,
              verilog_files: config[:verilog_files],
              vhdl_files: config[:vhdl_files]
            )
            synth_targets = specialization.fetch(:targets)
            unless synth_targets.empty?
              with_timed_step("Synthesize VHDL sources to Verilog (#{synth_targets.length} target(s))") do
                synth_targets.each do |target|
                  generated_module_name = target[:module_name].to_s.strip
                  generated_module_name = target.fetch(:entity).to_s if generated_module_name.empty?
                  out_path = File.join(generated_dir, "#{generated_module_name}.v")
                  synth = RHDL::Codegen::CIRCT::Tooling.ghdl_synth_to_verilog(
                    entity: target.fetch(:entity),
                    out_path: out_path,
                    workdir: vhdl_workdir,
                    std: vhdl_standard,
                    work: effective_work_library(target[:library]),
                    extra_args: Array(vhdl_synth_args) + Array(target[:extra_args])
                  )
                  unless synth[:success]
                    raise RuntimeError,
                          "VHDL synth->Verilog failed.\nCommand: #{synth[:command]}\n#{synth[:stderr]}"
                  end

                  postprocess_generated_vhdl_verilog!(
                    entity: target.fetch(:entity),
                    out_path: out_path,
                    module_name: target[:module_name]
                  )
                  restore_vhdl_locations!(out_path, vhdl_inputs)
                  generated_verilog_files << out_path
                  generated_verilog_entries << {
                    path: out_path,
                    language: 'verilog',
                    generated: true,
                    origin_kind: 'source_vhdl_generated',
                    original_source_path: target[:source_path],
                    primary_module_name: generated_module_name,
                    source_entity: target.fetch(:entity),
                    declared_modules: parse_verilog_module_names_for_report(out_path)
                  }
                  generated_entity_outputs[generated_module_name.downcase] = out_path
                  synth_outputs << {
                    entity: target.fetch(:entity),
                    module_name: generated_module_name,
                    library: effective_work_library(target[:library]),
                    standard: vhdl_standard,
                    workdir: vhdl_workdir,
                    extra_args: Array(vhdl_synth_args) + Array(target[:extra_args]),
                    source_path: target[:source_path],
                    output_path: out_path,
                    command: synth[:command]
                  }
                end
              end
            end
          end

          source_files = config[:verilog_files].map { |entry| entry.fetch(:path) } + generated_verilog_files
          if source_files.empty?
            raise ArgumentError, 'Mixed import found no Verilog sources to stage after VHDL conversion'
          end

          staged_source_entries = stage_mixed_verilog_files!(
            verilog_files: config[:verilog_files],
            pure_verilog_root: pure_verilog_root,
            source_root: config.fetch(:source_root),
            specialization_rewrites: specialization && specialization.fetch(:rewrite_plan),
            input_defaults: specialization ? specialization.fetch(:input_defaults) : {}
          )
          staged_source_files = staged_source_entries.map { |entry| entry.fetch(:path) } +
            generated_verilog_entries.map { |entry| entry.fetch(:path) }
          staged_verilog_sources = staged_source_entries + generated_verilog_entries

          write_staged_verilog_entry(staged_verilog_path: pure_verilog_entry_path, source_files: staged_verilog_sources)

          canonical_top_file =
            if config[:top][:language] == 'verilog'
              staged_source_files.find do |path|
                path.end_with?(staged_mixed_source_relative_path(
                  path: config[:top][:file],
                  source_root: config.fetch(:source_root)
                ))
              end || config[:top][:file]
            else
              generated_entity_outputs[config[:top][:name].to_s.downcase] || config[:top][:file]
            end

          {
            pure_verilog_root: pure_verilog_root,
            pure_verilog_entry_path: pure_verilog_entry_path,
            staged_verilog_path: pure_verilog_entry_path,
            top_name: config[:top][:name],
            tool_args: config[:tool_args],
            provenance: {
              manifest_path: config[:manifest_path],
              autoscan_root: config[:autoscan_root],
              top_name: config[:top][:name],
              top_language: config[:top][:language],
              top_file: canonical_top_file,
              source_files: config[:all_files].map do |entry|
                { path: entry[:path], language: entry[:language], library: entry[:library] }
              end,
              pure_verilog_root: pure_verilog_root,
              pure_verilog_entry_path: pure_verilog_entry_path,
              pure_verilog_files: (staged_source_entries + generated_verilog_entries).sort_by do |entry|
                entry.fetch(:path)
              end,
              specialization_rewrite_plan: specialization && specialization.fetch(:rewrite_plan),
              vhdl_analysis_commands: analysis_commands,
              vhdl_synth_outputs: synth_outputs,
              staging_entry_path: pure_verilog_entry_path
            }
          }
        end

        def resolve_mixed_import_config(out_dir:)
          manifest = options[:manifest]
          if manifest && !manifest.to_s.strip.empty?
            resolve_mixed_config_from_manifest(manifest_path: manifest, out_dir: out_dir)
          else
            resolve_mixed_config_from_autoscan(out_dir: out_dir)
          end
        end

        def resolve_mixed_config_from_manifest(manifest_path:, out_dir:)
          path = manifest_path.to_s
          raise ArgumentError, "Manifest file not found: #{path}" unless File.exist?(path)

          ext = File.extname(path).downcase
          unless SUPPORTED_MIXED_MANIFEST_EXTENSIONS.include?(ext)
            raise ArgumentError, "Unsupported manifest extension '#{ext}'. Expected one of: #{SUPPORTED_MIXED_MANIFEST_EXTENSIONS.join(', ')}"
          end

          raw = load_manifest(path: path, ext: ext)
          unless raw.is_a?(Hash)
            raise ArgumentError, "Mixed import manifest must decode to a mapping/hash: #{path}"
          end

          version = raw['version'] || raw[:version]
          unless version.to_i == 1
            raise ArgumentError, "Mixed import manifest version must be 1 (got #{version.inspect})"
          end

          root = File.dirname(File.expand_path(path))
          top_hash = symbolize_hash(raw.fetch('top') { raw.fetch(:top) })
          top_name = top_hash[:name].to_s.strip
          raise ArgumentError, 'Mixed import manifest top.name is required' if top_name.empty?

          top_file_raw = top_hash[:file].to_s.strip
          raise ArgumentError, 'Mixed import manifest top.file is required' if top_file_raw.empty?

          top_file = expand_relative_path(top_file_raw, root: root)
          raise ArgumentError, "Top source file not found: #{top_file}" unless File.file?(top_file)

          top_language = normalize_language(top_hash[:language], path: top_file)
          top_library = normalize_library(top_hash[:library])

          files = Array(raw['files'] || raw[:files]).map do |entry|
            parse_mixed_file_entry(entry, root: root)
          end
          if files.empty?
            raise ArgumentError, 'Mixed import manifest requires at least one file entry under files'
          end

          unless files.any? { |entry| File.expand_path(entry[:path]) == File.expand_path(top_file) }
            files << { path: top_file, language: top_language, library: top_library }
          end

          include_dirs = Array(raw['include_dirs'] || raw[:include_dirs]).map do |dir|
            expand_relative_path(dir.to_s, root: root)
          end
          defines = normalize_defines(raw['defines'] || raw[:defines])
          vhdl = symbolize_hash(raw['vhdl'] || raw[:vhdl] || {})
          vhdl_standard = (vhdl[:standard] || '08').to_s
          vhdl_workdir = vhdl[:workdir] ? expand_relative_path(vhdl[:workdir].to_s, root: root) : File.join(out_dir, '.mixed_import', 'ghdl_work')
          vhdl_synth_targets = normalize_vhdl_synth_targets(vhdl[:synth_targets])

          normalize_mixed_config(
            all_files: files,
            top: { name: top_name, language: top_language, file: top_file, library: top_library },
            include_dirs: include_dirs,
            defines: defines,
            vhdl_standard: vhdl_standard,
              vhdl_workdir: vhdl_workdir,
              vhdl_analyze_args: Array(vhdl[:analyze_args]),
              vhdl_synth_args: Array(vhdl[:synth_args]),
              vhdl_synth_targets: vhdl_synth_targets,
              source_root: mixed_source_root(files.map { |entry| entry[:path] }),
              manifest_path: File.expand_path(path),
              autoscan_root: nil
            )
        end

        def resolve_mixed_config_from_autoscan(out_dir:)
          input = options[:input].to_s.strip
          raise ArgumentError, 'Mixed mode requires --manifest or --input' if input.empty?
          raise ArgumentError, "Mixed mode input path not found: #{input}" unless File.exist?(input)
          raise ArgumentError, 'Mixed mode autoscan requires --input to be a file path' unless File.file?(input)

          top_file = File.expand_path(input)
          top_language = normalize_language(nil, path: top_file)
          root = File.dirname(top_file)
          top_name = options[:top].to_s.strip
          top_name = File.basename(top_file, File.extname(top_file)) if top_name.empty?

          files = Dir.glob(File.join(root, '**', '*')).sort.filter_map do |path|
            next unless File.file?(path)
            ext = File.extname(path).downcase
            next unless SOURCE_EXTENSIONS.include?(ext)

            { path: File.expand_path(path), language: normalize_language(nil, path: path), library: nil }
          end
          raise ArgumentError, "Mixed mode autoscan found no source files under: #{root}" if files.empty?

          normalize_mixed_config(
            all_files: files,
            top: { name: top_name, language: top_language, file: top_file, library: nil },
            include_dirs: [],
            defines: {},
            vhdl_standard: '08',
            vhdl_workdir: File.join(out_dir, '.mixed_import', 'ghdl_work'),
            vhdl_analyze_args: [],
            vhdl_synth_args: [],
            vhdl_synth_targets: nil,
            source_root: root,
            manifest_path: nil,
            autoscan_root: root
          )
        end

        def normalize_mixed_config(all_files:, top:, include_dirs:, defines:, vhdl_standard:, vhdl_workdir:,
                                   vhdl_analyze_args:, vhdl_synth_args:, vhdl_synth_targets:, source_root:, manifest_path:,
                                   autoscan_root:)
          verilog_files, vhdl_files = all_files.partition { |entry| entry[:language] == 'verilog' }

          {
            all_files: all_files,
            verilog_files: verilog_files,
            vhdl_files: vhdl_files,
            top: top,
            tool_args: mixed_tool_args(include_dirs: include_dirs, defines: defines),
            vhdl_standard: vhdl_standard,
            vhdl_workdir: vhdl_workdir,
            vhdl_analyze_args: Array(vhdl_analyze_args),
            vhdl_synth_args: Array(vhdl_synth_args),
            vhdl_synth_targets: Array(vhdl_synth_targets).map do |target|
              {
                entity: target.fetch(:entity).to_s,
                library: normalize_library(target[:library]),
                source_path: target[:source_path] && File.expand_path(target[:source_path].to_s)
              }
                .tap { |entry| entry.delete(:source_path) if entry[:source_path].nil? }
            end,
            source_root: source_root,
            manifest_path: manifest_path,
            autoscan_root: autoscan_root
          }
        end

        def mixed_tool_args(include_dirs:, defines:)
          args = include_dirs.map { |dir| "-I#{dir}" }
          defines.each do |key, value|
            args << if value.nil? || value.to_s.empty?
                      "-D#{key}"
                    else
                      "-D#{key}=#{value}"
                    end
          end
          args
        end

        def parse_mixed_file_entry(entry, root:)
          raw = symbolize_hash(entry)
          file = raw[:path].to_s.strip
          raise ArgumentError, 'Mixed import file entry requires path' if file.empty?

          full = expand_relative_path(file, root: root)
          raise ArgumentError, "Mixed import source file not found: #{full}" unless File.file?(full)

          {
            path: full,
            language: normalize_language(raw[:language], path: full),
            library: normalize_library(raw[:library])
          }
        end

        def load_manifest(path:, ext:)
          text = File.read(path)
          case ext
          when '.json'
            JSON.parse(text)
          when '.yaml', '.yml'
            YAML.safe_load(text, aliases: false)
          else
            raise ArgumentError, "Unsupported manifest extension '#{ext}'"
          end
        rescue JSON::ParserError, Psych::SyntaxError => e
          raise ArgumentError, "Failed to parse manifest #{path}: #{e.message}"
        end

        def symbolize_hash(value)
          case value
          when Hash
            value.each_with_object({}) do |(k, v), out|
              out[k.to_sym] = symbolize_hash(v)
            end
          when Array
            value.map { |v| symbolize_hash(v) }
          else
            value
          end
        end

        def normalize_language(raw, path:)
          value = raw&.to_s&.strip&.downcase
          return value if %w[verilog vhdl].include?(value)

          ext = File.extname(path.to_s).downcase
          return 'verilog' if VERILOG_EXTENSIONS.include?(ext)
          return 'vhdl' if VHDL_EXTENSIONS.include?(ext)

          raise ArgumentError, "Cannot infer source language for #{path}. Supported extensions: #{SOURCE_EXTENSIONS.join(', ')}"
        end

        def normalize_library(raw)
          lib = raw&.to_s&.strip
          lib.nil? || lib.empty? ? nil : lib
        end

        def normalize_defines(raw)
          return {} if raw.nil?
          raise ArgumentError, 'Mixed import defines must be a key/value map' unless raw.is_a?(Hash)

          raw.each_with_object({}) do |(k, v), out|
            out[k.to_s] = v.nil? ? nil : v.to_s
          end
        end

        def normalize_vhdl_synth_targets(raw)
          return [] if raw.nil?
          raise ArgumentError, 'Mixed import vhdl.synth_targets must be an array' unless raw.is_a?(Array)

          raw.map do |entry|
            case entry
            when String, Symbol
              name = entry.to_s.strip
              raise ArgumentError, 'Mixed import vhdl.synth_targets entries must not be empty' if name.empty?

              { entity: name, library: nil }
            when Hash
              target = symbolize_hash(entry)
              name = (target[:entity] || target[:name]).to_s.strip
              raise ArgumentError, 'Mixed import vhdl.synth_targets entry requires entity/name' if name.empty?

              entry_data = {
                entity: name,
                library: normalize_library(target[:library]),
                source_path: target[:source_path]
              }
              entry_data.delete(:source_path) if entry_data[:source_path].nil?
              entry_data
            else
              raise ArgumentError, "Mixed import vhdl.synth_targets entries must be string/symbol/hash (got #{entry.class})"
            end
          end
        end

        def mixed_vhdl_synth_targets(config)
          top = config.fetch(:top)
          if top[:language] == 'vhdl'
            return [
              {
                entity: top.fetch(:name),
                library: top[:library],
                source_path: top[:file]
              }
            ]
          end

          discover_vhdl_entities(config[:vhdl_files]).values
        end

        def discover_vhdl_entities(vhdl_files)
          entities = {}
          vhdl_files.each do |entry|
            next unless File.file?(entry.fetch(:path))

            text = File.read(entry.fetch(:path)).gsub(/--.*$/, '')
            text.scan(/\bentity\s+([A-Za-z_][A-Za-z0-9_]*)\s+is\b(.*?)\bend(?:\s+entity)?(?:\s+\1)?\s*;/im) do |name, body|
              key = name.downcase
              entities[key] ||= {
                entity: name,
                library: entry[:library],
                source_path: entry[:path],
                generic_names: extract_vhdl_generic_names(body.to_s),
                input_defaults: vhdl_input_defaults(body)
              }
            end
          end
          entities
        end

        # Slang honors line directives even for nested includes. Staging can
        # move between builds and generated Verilog may have no source span.
        def line_directive(path, number)
          raise ArgumentError, 'Invalid line break in HDL path' if path.match?(/[\r\n]/)

          escaped = path.gsub(/["\\]/) { |char| "\\#{char}" }
          %(`line #{number} "#{escaped}" 0\n)
        end

        # GHDL annotates the next generated statement with its input location.
        # Trust only files passed to analysis. Give unmarked lines a stable
        # generated identity so they cannot inherit a previous VHDL location.
        def restore_vhdl_locations!(path, inputs)
          generated = File.join('generated_vhdl', File.basename(path))
          output = line_directive(generated, 1)
          origin = nil
          File.foreach(path).with_index(1) do |line, number|
            if origin
              output << line_directive(origin[1], origin[2]) << line
              output << line_directive(generated, number + 1)
              origin = nil
            else
              output << line
              marker = line.match(%r{\A\s*/\*\s+(.+):([1-9]\d*):\d+\s*\*/\s*\z})
              origin = marker if marker && inputs.include?(marker[1])
            end
          end
          File.write(path, output)
        end

        def write_staged_verilog_entry(staged_verilog_path:, source_files:)
          ensure_dir(File.dirname(staged_verilog_path))
          lines = []
          lines << '// Auto-generated by rhdl import --mode mixed'
          source_files.each do |entry|
            path = if entry.is_a?(Hash)
                     entry[:path] || entry[:original_source_path]
                   else
                     entry
                   end
            escaped = path.to_s.gsub('\\', '/').gsub('"', '\"')
            lines << "`include \"#{escaped}\""
          end
          File.write(staged_verilog_path, "#{lines.join("\n")}\n")
        end

        def stage_mixed_verilog_files!(verilog_files:, pure_verilog_root:, source_root:, specialization_rewrites: {}, input_defaults: {})
          Array(verilog_files).map do |entry|
            source_path = File.expand_path(entry.fetch(:path))
            relative = staged_mixed_source_relative_path(path: source_path, source_root: source_root)
            staged_path = File.join(pure_verilog_root, relative)
            ensure_dir(File.dirname(staged_path))
            source = File.read(source_path)
            rewritten = rewrite_vhdl_specialized_instantiations(
              source,
              rewrite_plan: specialization_rewrites
            )
            rewritten = materialize_vhdl_input_defaults(rewritten, input_defaults)
            File.write(staged_path, line_directive(source_path, 1) + rewritten)
            {
              path: staged_path,
              language: 'verilog',
              generated: false,
              origin_kind: 'source_verilog',
              original_source_path: source_path,
              declared_modules: parse_verilog_module_names_text_for_report(rewritten)
            }
          end
        end

        # GHDL emits ports without VHDL defaults. Preserve literal defaults at
        # the mixed-language boundary for named connections. A vector fill is
        # sized by the specialized input type, including generic widths.
        def vhdl_input_defaults(entity_body)
          header = entity_body.match(/\bport\s*\(/i)
          return {} unless header

          ports, = extract_verilog_parenthesized(entity_body, header.end(0) - 1)
          ports.split(';').each_with_object({}) do |clause, defaults|
            match = clause.match(/\A\s*(?:signal\s+)?([\w,\s]+?)\s*:\s*(?:in\s+)?(?:std_u?logic|bit)(?:_vector\s*\(.*?\))?\s*:=\s*(.*?)\s*\z/im)
            next unless match

            value = case match[2]
                    when /\A'([01])'\z/ then "1'b#{$1}"
                    when /\A\(\s*others\s*=>\s*'([01])'\s*\)\z/i then "'#{$1}"
                    when /\A"([01_]+)"\z/ then "#{$1.delete('_').length}'b#{$1}"
                    end
            next unless value

            match[1].split(/\s*,\s*/).each { |port| defaults[port] = value }
          end
        end

        def materialize_vhdl_input_defaults(source, input_defaults)
          return source if input_defaults.empty?

          # Keep character offsets stable when skipping comments and strings.
          code = verilog_code_mask(source)
          pattern = /\b(#{Regexp.union(input_defaults.keys)})\s+[\w$]+\s*\(/
          result = +''
          cursor = 0
          while (found = pattern.match(code, cursor))
            args, end_index = extract_verilog_parenthesized(code, found.end(0) - 1)
            args = args.strip
            if (args.empty? || args.start_with?('.')) && !args.match?(/\.\s*\*/)
              connected = args.scan(/\.\s*([\w$]+)/).flatten
              missing = input_defaults.fetch(found[1]).except(*connected)
              unless missing.empty?
                result << source[cursor...(end_index - 1)]
                result << ', ' unless args.empty? || args.end_with?(',')
                result << missing.map { |port, value| ".#{port}(#{value})" }.join(', ') << ')'
              else
                result << source[cursor...end_index]
              end
            else
              result << source[cursor...end_index]
            end
            cursor = end_index
          end
          result << source[cursor..]
        end

        def verilog_code_mask(text)
          text.gsub(%r{//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"}m) { |token| ' ' * token.length }
        end

        def staged_mixed_source_relative_path(path:, source_root:)
          full_path = File.expand_path(path)
          root_path = File.expand_path(source_root)
          relative = Pathname.new(full_path).relative_path_from(Pathname.new(root_path)).to_s
          return relative unless relative.start_with?('../')

          full_path.delete_prefix('/').gsub(File::SEPARATOR, '/')
        rescue ArgumentError
          full_path.delete_prefix('/').gsub(File::SEPARATOR, '/')
        end

        def mixed_source_root(paths)
          expanded = Array(paths).map { |path| File.expand_path(path) }
          raise ArgumentError, 'Mixed import requires at least one source path' if expanded.empty?

          directories = expanded.map { |path| File.dirname(path).split(File::SEPARATOR) }
          common = directories.shift
          directories.each do |parts|
            common = common.zip(parts).take_while { |lhs, rhs| lhs == rhs }.map(&:first)
          end

          root = common.join(File::SEPARATOR)
          root = "#{File::SEPARATOR}#{root}" unless root.start_with?(File::SEPARATOR)
          root.empty? ? File::SEPARATOR : root
        end

        def postprocess_generated_vhdl_verilog!(entity:, out_path:, module_name: nil)
          name = entity.to_s.strip
          return if name.empty?
          return unless File.file?(out_path)
          resolved_module_name = module_name.to_s.strip.empty? ? name : module_name.to_s

          rename_generated_module!(out_path: out_path, from: name, to: module_name)
          namespace_generated_helper_modules!(
            out_path: out_path,
            primary_module_name: resolved_module_name
          )

          escape_generated_do_identifier!(out_path)
        end

        def rename_generated_module!(out_path:, from:, to:)
          replacement = to.to_s.strip
          return if replacement.empty? || replacement == from

          source = File.read(out_path)
          updated = source.sub(/\bmodule\s+#{Regexp.escape(from)}\b/im, "module #{replacement}")
          return if updated == source

          File.write(out_path, updated)
        end

        def namespace_generated_helper_modules!(out_path:, primary_module_name:)
          source = File.read(out_path)
          module_names = source.scan(/^\s*module\s+([A-Za-z_][A-Za-z0-9_$]*)\b/).flatten.uniq
          helper_names = module_names - [primary_module_name.to_s]
          return if helper_names.empty?

          suffix = "__#{Digest::SHA1.hexdigest(primary_module_name.to_s)[0, 8]}"
          updated = source.dup
          helper_names.each do |helper_name|
            updated.gsub!(/\b#{Regexp.escape(helper_name)}\b/, "#{helper_name}#{suffix}")
          end
          return if updated == source

          File.write(out_path, updated)
        end

        # GHDL can emit a Verilog identifier named "do". The SystemVerilog
        # frontend treats it as a keyword. Keep references and definitions in
        # sync without clobbering another signal, string or comment.
        def escape_generated_do_identifier!(path)
          source = File.read(path)
          return unless source.match?(/\bdo\b/)

          code = verilog_code_mask(source)
          return unless code.match?(/\bdo\b/)

          replacement = 'do_o'
          count = 0
          while code.match?(/\b#{replacement}\b/)
            count += 1
            replacement = "do_o_#{count}"
          end
          updated = source.gsub(/\bdo\b/) do |identifier|
            code[Regexp.last_match.begin(0), 2] == 'do' ? replacement : identifier
          end
          File.write(path, updated)
        end

        def expand_vhdl_synth_targets_for_specializations(synth_targets:, verilog_files:, vhdl_files:)
          entity_metadata = discover_vhdl_entities(vhdl_files)
          rewrite_plan = {}
          expanded_targets = Array(synth_targets).flat_map do |target|
            entity_name = target.fetch(:entity).to_s
            metadata = entity_metadata[entity_name.downcase]
            generic_names = Array(metadata && metadata[:generic_names])
            source_path = target[:source_path] || (metadata && metadata[:source_path])
            instances = discover_parameterized_verilog_instances(
              verilog_files: verilog_files,
              module_name: entity_name
            )
            specializations = instances.filter_map do |instance|
              parameter_overrides = verilog_parameter_overrides_for_instance(
                params: instance.fetch(:params),
                generic_names: generic_names
              )
              next if parameter_overrides.empty?

              module_name = specialized_vhdl_module_name(entity_name: entity_name, parameter_overrides: parameter_overrides)
              plan = rewrite_plan[entity_name.downcase] ||= {}
              plan[specialization_key_from_params(instance.fetch(:params))] = module_name
              {
                entity: entity_name,
                library: target[:library],
                source_path: source_path,
                module_name: module_name,
                extra_args: parameter_overrides.map { |name, value| "-g#{name}=#{value}" }
              }
            end

            if specializations.empty?
              [target.merge(source_path: source_path)]
            else
              specializations.uniq { |entry| [entry.fetch(:module_name), Array(entry[:extra_args])] }
            end
          end

          {
            targets: expanded_targets.uniq { |entry| [entry.fetch(:entity).to_s.downcase, entry[:module_name].to_s, Array(entry[:extra_args]), entry[:library].to_s] },
            rewrite_plan: rewrite_plan,
            input_defaults: expanded_targets.each_with_object({}) do |target, defaults|
              name = target.fetch(:entity)
              inputs = entity_metadata.dig(name.downcase, :input_defaults)
              defaults[target[:module_name] || name] = inputs if inputs && !inputs.empty?
            end
          }
        end

        def extract_vhdl_generic_names(entity_body)
          match = entity_body.match(/\bgeneric\s*\((.*?)\)\s*;/im)
          return [] unless match

          body = match[1].gsub(/--.*$/, '')
          body.split(';').flat_map do |clause|
            head = clause.to_s.split(':', 2).first.to_s.strip
            next [] if head.empty?

            head.split(/\s*,\s*/)
          end
        end

        def discover_parameterized_verilog_instances(verilog_files:, module_name:)
          Array(verilog_files).flat_map do |entry|
            next [] unless File.file?(entry.fetch(:path))

            source = File.read(entry.fetch(:path))
            find_parameterized_module_instantiations(source: source, module_name: module_name)
          end
        end

        def find_parameterized_module_instantiations(source:, module_name:)
          pattern = /\b#{Regexp.escape(module_name)}\b/i
          matches = []
          cursor = 0
          code = verilog_code_mask(source)
          while (found = pattern.match(code, cursor))
            start_index = found.begin(0)
            scan_index = skip_verilog_spacing(source, found.end(0))
            unless source[scan_index] == '#'
              cursor = found.end(0)
              next
            end

            scan_index = skip_verilog_spacing(source, scan_index + 1)
            unless source[scan_index] == '('
              cursor = found.end(0)
              next
            end

            params_text, params_end = extract_verilog_parenthesized(source, scan_index)
            cursor_after_params = skip_verilog_spacing(source, params_end)
            instance_match = /\A([A-Za-z_][A-Za-z0-9_$]*)/.match(source[cursor_after_params..])
            unless instance_match
              cursor = params_end
              next
            end

            instance_name = instance_match[1]
            cursor_after_instance = skip_verilog_spacing(source, cursor_after_params + instance_name.length)
            unless source[cursor_after_instance] == '('
              cursor = params_end
              next
            end

            matches << {
              start: start_index,
              replace_end: cursor_after_instance,
              instance_name: instance_name,
              params: split_verilog_argument_list(params_text)
            }
            cursor = cursor_after_instance
          end
          matches
        end

        def rewrite_vhdl_specialized_instantiations(source, rewrite_plan:)
          updated = source.dup
          Array(rewrite_plan).each do |entity_name, specializations|
            next if specializations.nil? || specializations.empty?

            replacements = find_parameterized_module_instantiations(source: updated, module_name: entity_name).reverse_each.map do |instance|
              key = specialization_key_from_params(instance.fetch(:params))
              specialized_module = specializations[key]
              next unless specialized_module

              [instance.fetch(:start), instance.fetch(:replace_end), "#{specialized_module} #{instance.fetch(:instance_name)}"]
            end.compact

            replacements.each do |start_index, end_index, replacement|
              # Retain the lines occupied by a multiline generic override.
              lines = updated[start_index...end_index].count("\n")
              updated[start_index...end_index] = replacement + ("\n" * lines)
            end
          end
          updated
        end

        def verilog_parameter_overrides_for_instance(params:, generic_names:)
          values = Array(params)
          return [] if values.empty?

          if values.any? { |value| value.start_with?('.') }
            named = values.each_with_object([]) do |value, acc|
              match = value.match(/\A\.\s*([A-Za-z_][A-Za-z0-9_]*)\s*\((.*)\)\z/m)
              next unless match

              acc << [match[1], normalize_vhdl_generic_override_value(match[2])]
            end
            return named
          end

          Array(generic_names).zip(values).filter_map do |generic_name, value|
            next if generic_name.nil?
            next if value.nil? || value.to_s.strip.empty?

            [generic_name, normalize_vhdl_generic_override_value(value)]
          end
        end

        def normalize_vhdl_generic_override_value(value)
          stripped = value.to_s.strip
          case stripped
          when /\A\d+'h([0-9a-fA-F_]+)\z/i
            return %(X"#{$1.delete('_')}")
          when /\A\d+'o([0-7_]+)\z/i
            return %(O"#{$1.delete('_')}")
          when /\A\d+'b([01xXzZ_]+)\z/i
            return %(B"#{$1.delete('_')}")
          when /\A\d+'d([0-9_]+)\z/i
            return $1.delete('_')
          end

          if stripped.start_with?('"') && stripped.end_with?('"') && stripped.length >= 2
            stripped[1..-2]
          else
            stripped
          end
        end

        def specialized_vhdl_module_name(entity_name:, parameter_overrides:)
          digest = Digest::SHA1.hexdigest(
            Array(parameter_overrides).map { |name, value| "#{name}=#{value}" }.join("\u001f")
          )[0, 12]
          "#{entity_name}__vhdl_#{digest}"
        end

        def specialization_key_from_params(params)
          Array(params).map { |value| normalize_vhdl_generic_override_value(value) }.join("\u001f")
        end

        def skip_verilog_spacing(source, index)
          cursor = index
          cursor += 1 while cursor < source.length && source[cursor].match?(/\s/)
          cursor
        end

        def extract_verilog_parenthesized(source, open_index)
          depth = 0
          cursor = open_index
          quote = nil
          while cursor < source.length
            char = source[cursor]
            if quote
              quote = nil if char == quote && source[cursor - 1] != '\\'
            elsif char == '"'
              quote = char
            elsif char == '('
              depth += 1
            elsif char == ')'
              depth -= 1
              return [source[(open_index + 1)...cursor], cursor + 1] if depth.zero?
            end
            cursor += 1
          end

          raise ArgumentError, 'Unbalanced Verilog parameter list while specializing mixed import'
        end

        def split_verilog_argument_list(text)
          args = []
          current = +''
          depth = 0
          quote = nil

          text.each_char do |char|
            if quote
              current << char
              quote = nil if char == quote && current[-2] != '\\'
              next
            end

            case char
            when '"'
              quote = char
              current << char
            when '(', '[', '{'
              depth += 1
              current << char
            when ')', ']', '}'
              depth -= 1 if depth.positive?
              current << char
            when ','
              if depth.zero?
                value = current.strip
                args << value unless value.empty?
                current = +''
              else
                current << char
              end
            else
              current << char
            end
          end

          value = current.strip
          args << value unless value.empty?
          args
        end

        # Analyze VHDL files with retry passes to tolerate dependency ordering
        # in source manifests/QIP lists (for example package declarations that
        # appear after units that depend on them).
        def analyze_vhdl_files!(vhdl_files:, workdir:, std:, analyze_args:, analysis_commands:)
          pending = Array(vhdl_files).dup
          loop do
            progressed = false
            failures = {}

            next_pending = pending.each_with_object([]) do |entry, retry_list|
              analysis = RHDL::Codegen::CIRCT::Tooling.ghdl_analyze(
                vhdl_path: entry.fetch(:path),
                workdir: workdir,
                std: std,
                work: effective_work_library(entry[:library]),
                extra_args: Array(analyze_args)
              )
              analysis_commands << analysis[:command]

              if analysis[:success]
                progressed = true
              else
                failures[entry.fetch(:path)] = analysis
                retry_list << entry
              end
            end

            return if next_pending.empty?

            unless progressed
              failed_entry = next_pending.first
              failed = failures.fetch(failed_entry.fetch(:path))
              raise RuntimeError,
                    "VHDL analysis failed.\nCommand: #{failed[:command]}\n#{failed[:stderr]}"
            end

            pending = next_pending
          end
        end

        def effective_work_library(value)
          lib = value.to_s.strip
          lib.empty? ? 'work' : lib
        end

        def expand_relative_path(path, root:)
          expanded = Pathname.new(path)
          expanded = Pathname.new(root).join(expanded) unless expanded.absolute?
          expanded.cleanpath.to_s
        end

      end

      class MixedSources
        include MixedStaging

        def initialize(**options)
          @options = options
        end

        def stage(out_dir:)
          build_mixed_import_staging(out_dir: out_dir)
        end

        private

        attr_reader :options

        def ensure_dir(path)
          FileUtils.mkdir_p(path)
        end

        def with_timed_step(_label)
          yield
        end
      end
    end
  end
end
