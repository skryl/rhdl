# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../import/cpu_importer'

module RHDL
  module Examples
    module AO486
      # Import one complete CPU per process. Verilator consumes its firtool
      # output, and the native IR and Arcilator paths use the same core MLIR.
      module RuntimeDesign
        @lock = Mutex.new

        def self.import
          @lock.synchronize { @import ||= build }
        end

        def self.build
          root = Dir.mktmpdir('rhdl_ao486_cpu')
          owner = Process.pid
          at_exit { FileUtils.remove_entry(root) if Process.pid == owner && File.directory?(root) }
          result = Import::CpuImporter.new(
            output_dir: File.join(root, 'out'),
            workspace_dir: File.join(root, 'workspace'),
            keep_workspace: true,
            import_strategy: :tree,
            patches_dir: Import::CpuImporter::DEFAULT_PATCHES_ROOT,
            strict: false
          ).run
          unless result.success?
            raise (Array(result.diagnostics) + Array(result.raise_diagnostics)).join("\n")
          end

          result
        end
        private_class_method :build
      end
    end
  end
end
