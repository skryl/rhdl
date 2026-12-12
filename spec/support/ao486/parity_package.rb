# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../examples/ao486/utilities/import/cpu_importer'

module AO486SpecSupport
  # Parity specs all use the same patched CPU design. Retain only its immutable
  # MLIR for this RSpec process, never simulator state or workspace paths.
  module ParityPackage
    def self.mlir
      @mlir ||= Dir.mktmpdir('ao486_cpu_parity_import') do |root|
        importer = RHDL::Examples::AO486::Import::CpuImporter
        result = importer.new(
          output_dir: File.join(root, 'out'),
          workspace_dir: File.join(root, 'workspace'),
          keep_workspace: true,
          maintain_directory_structure: false,
          patches_dir: importer::DEFAULT_PATCHES_ROOT
        ).run
        unless result.success?
          details = result.diagnostics + result.raise_diagnostics.map(&:message)
          raise "AO486 parity import failed: #{details.join("\n")}"
        end

        File.read(result.normalized_core_mlir_path).freeze
      end
    end
  end
end
