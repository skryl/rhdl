# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'rhdl'
require 'rhdl/codegen/source/component_tree'

require_relative '../import/system_importer'
require_relative 'import_patch_set'

module RHDL
  module Examples
    module SPARC64
      module Integration
        module ImportLoader
          DEFAULT_IMPORT_DIR = Import::SystemImporter::DEFAULT_OUTPUT_DIR
          DEFAULT_BUILD_CACHE_ROOT = File.expand_path('../tmp/sparc64_import_trees', RHDL::Examples.root).freeze
          DEFAULT_REFERENCE_ROOT = Import::SystemImporter::DEFAULT_REFERENCE_ROOT
          DEFAULT_IMPORT_TOP = 's1_top'
          DEFAULT_IMPORT_TOP_FILE = File.join(DEFAULT_REFERENCE_ROOT, 'os2wb', 's1_top.v').freeze

          class << self
            def resolve_import_dir(import_dir: nil)
              File.expand_path(import_dir || DEFAULT_IMPORT_DIR)
            end

            def loaded_from
              @loaded_tree&.first
            end

            def load_component_class(top: 'S1Top', import_dir: nil, fast_boot: false,
                                     build_cache_root: DEFAULT_BUILD_CACHE_ROOT,
                                     reference_root: DEFAULT_REFERENCE_ROOT,
                                     import_top: nil,
                                     import_top_file: nil,
                                     importer_class: Import::SystemImporter)
              resolved_import_dir =
                if import_dir
                  resolve_import_dir(import_dir: import_dir)
                elsif fast_boot
                  build_import_dir(
                    build_cache_root: build_cache_root,
                    reference_root: reference_root,
                    import_top: import_top || default_import_top(top),
                    import_top_file: import_top_file,
                    fast_boot: true,
                    importer_class: importer_class
                  )
                else
                  resolve_import_dir
                end

              namespace = load_tree!(import_dir: resolved_import_dir)
              component = namespace.const_get(top.to_s, false)
              yield resolved_import_dir if block_given?
              component
            end

            def build_import_dir(build_cache_root: DEFAULT_BUILD_CACHE_ROOT,
                                 reference_root: DEFAULT_REFERENCE_ROOT,
                                 import_top: DEFAULT_IMPORT_TOP,
                                 import_top_file: nil,
                                 fast_boot: false,
                                 patches_dir: nil,
                                 importer_class: Import::SystemImporter)
              resolved_reference_root = File.expand_path(reference_root)
              resolved_top_file = File.expand_path(import_top_file || default_import_top_file(reference_root: resolved_reference_root, import_top: import_top))
              resolved_patches_dir = ImportPatchSet.patches_dir(fast_boot: fast_boot, override: patches_dir)
              build_dir = File.join(File.expand_path(build_cache_root), build_digest(
                reference_root: resolved_reference_root,
                import_top: import_top,
                import_top_file: resolved_top_file,
                patches_dir: resolved_patches_dir,
                patch_files: ImportPatchSet.patch_files(fast_boot: fast_boot, override: patches_dir)
              ))
              return build_dir if import_tree_ready?(build_dir)

              FileUtils.mkdir_p(File.expand_path(build_cache_root))
              # The report uses absolute paths, so build in the final directory.
              # Other processes can reuse the tree only after a successful import.
              File.open("#{build_dir}.lock", 'a') do |lock|
                lock.flock(File::LOCK_EX)
                return build_dir if import_tree_ready?(build_dir)

                importer = importer_class.new(
                  reference_root: resolved_reference_root,
                  top: import_top,
                  top_file: resolved_top_file,
                  output_dir: build_dir,
                  keep_workspace: false,
                  clean_output: true,
                  strict: true,
                  patches_dir: resolved_patches_dir,
                  emit_runtime_json: false,
                  progress: ->(_message) {}
                )
                result = importer.run
                unless result.success?
                  raise RuntimeError, "Unable to build SPARC64 import tree at #{build_dir}: #{Array(result.diagnostics).join("\n")}"
                end
                File.write(File.join(build_dir, '.complete'), File.basename(build_dir))
              end
              build_dir
            end

            def load_tree!(import_dir: nil)
              resolved = resolve_import_dir(import_dir: import_dir)
              raise ArgumentError, "SPARC64 import directory not found: #{resolved}" unless Dir.exist?(resolved)
              # A successful import publishes a complete class table. Keep
              # just the last immutable, content-addressed build in memory.
              previous = @loaded_tree
              return previous.last if previous && previous.first == resolved && import_tree_ready?(resolved)

              namespace = RHDL::Codegen::Source::ComponentTree.load(resolved)
              @loaded_tree = [resolved, namespace].freeze
              namespace
            end

            private

            def build_digest(reference_root:, import_top:, import_top_file:, patches_dir:, patch_files:)
              shared_import_pipeline = $LOAD_PATH.flat_map do |lib|
                Dir.glob('rhdl/{cli/tasks/import_task,codegen/circt/**/*}.rb', base: lib).map do |path|
                  File.realpath(path, lib)
                end
              end.uniq.sort
              sources = Dir.glob(File.join(reference_root, '**/*')).select { |path| File.file?(path) }
              sources << import_top_file if File.file?(import_top_file)
              patch_digests = Array(patch_files).map do |path|
                [path, Digest::SHA256.file(path).hexdigest]
              end
              Digest::SHA256.hexdigest(
                JSON.generate(
                  reference_root: reference_root,
                  strict: true,
                  source_files: sources.uniq.sort.map { |path| [path, Digest::SHA256.file(path).hexdigest] },
                  import_top: import_top,
                  import_top_file: import_top_file,
                  patches_dir: patches_dir,
                  patch_files: patch_digests,
                  importer_sha: Digest::SHA256.file(File.expand_path('../import/system_importer.rb', __dir__)).hexdigest,
                  helper_sha: Digest::SHA256.file(__FILE__).hexdigest,
                  shared_import_pipeline: shared_import_pipeline.map do |path|
                    [path, Digest::SHA256.file(path).hexdigest]
                  end
                )
              )
            end

            def default_import_top(class_name)
              class_name.to_s.split('::').last
                        .gsub(/([a-z\d])([A-Z])/, '\1_\2')
                        .downcase
            end

            def default_import_top_file(reference_root:, import_top:)
              File.join(reference_root, 'os2wb', "#{import_top}.v")
            end

            def import_tree_ready?(root)
              marker = File.join(root, '.complete')
              File.file?(marker) && File.read(marker) == File.basename(root) && Dir.glob(File.join(root, '**', '*.rb')).any?
            end
          end
        end
      end
    end
  end
end
