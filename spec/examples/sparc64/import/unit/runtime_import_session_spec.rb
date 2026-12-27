# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Sparc64UnitSupport::RuntimeImportSession do
  include Sparc64UnitSupport::RuntimeImportRequirements

  it 'isolates the generated classes of simultaneous imports' do
    Dir.mktmpdir do |root|
      first, second = %w[first second].map do |name|
        session = described_class.new(temp_root: File.join(root, name))
        FileUtils.mkdir_p(session.output_dir)
        File.write(File.join(session.output_dir, 'probe.rb'), <<~RUBY)
          class SessionProbe < RHDL::Sim::Component
            input :#{name}
          end
        RUBY
        session.send(:load_generated_tree!)
        session.component_namespace::SessionProbe
      end

      expect(first).not_to be(second)
      expect(first.new('one').inputs.keys).to eq([:first])
      expect(second.new('two').inputs.keys).to eq([:second])
      expect(Object.const_defined?(:SessionProbe, false)).to be(false)
    end
  end

  it 'retains a failed import diagnostic instead of exposing an empty inventory' do
    failure = double('result', success?: false, diagnostics: ['invalid SRAM'], raise_diagnostics: [])
    importer = double('importer')
    session = described_class.new(importer_class: double('importer class', new: importer))
    allow(session).to receive(:reference_module_files).and_return([])
    allow(importer).to receive_messages(resolve_sources: { module_files: [] }, module_reference_graph: {}, module_index: {})
    expect(importer).to receive(:run).once.and_return(failure)
    expect { session.prepare! }.to raise_error(RuntimeError, /invalid SRAM/)
    expect(session).not_to be_prepared
    expect { session.module_record('missing') }.to raise_error(RuntimeError, /invalid SRAM/)
  ensure
    session&.cleanup!
  end

  describe '.current' do
    it 'imports W1 once per process and reuses the prepared session', timeout: 480 do
      require_reference_tree!
      require_import_tool!

      first = described_class.current
      second = described_class.current

      aggregate_failures do
        expect(first).to equal(second)
        expect(first.import_run_count).to eq(1)
        expect(first).to be_prepared
        expect(File.directory?(first.output_dir)).to be(true)
        expect(File.directory?(first.workspace_dir)).to be(true)
        expect(File.file?(first.report_path)).to be(true)
      end
    end
  end

  describe '#cleanup!' do
    it 'removes the temp workspace and output tree for ad hoc sessions', timeout: 480 do
      require_reference_tree!
      require_import_tool!

      temp_root = Dir.mktmpdir('sparc64_unit_runtime_cleanup')
      session = described_class.new(temp_root: temp_root)
      session.prepare!
      temp_root = session.temp_root
      expect(Dir.exist?(temp_root)).to be(true)

      session.cleanup!

      aggregate_failures do
        expect(Dir.exist?(temp_root)).to be(false)
        expect(session.cleanup_complete?).to be(true)
      end
    end
  end
end
