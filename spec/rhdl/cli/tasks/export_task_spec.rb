# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli'
require 'tmpdir'

module RHDL
  module SpecFixtures
    class ExportTaskDummy < RHDL::Sim::Component
      input :a
      output :y

      behavior do
        y <= a
      end
    end
  end
end

RSpec.describe RHDL::CLI::Tasks::ExportTask do
  let(:temp_dir) { Dir.mktmpdir('rhdl_export_test') }
  let(:export_tool) { RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL }

  before do
    # Keep batch exports independent of the other DSL classes loaded by RSpec.
    allow(RHDL::Codegen).to receive(:discover_components).and_return([RHDL::HDL::NotGate, RHDL::HDL::AndGate])
  end

  after do
    FileUtils.rm_rf(temp_dir)
  end

  describe 'initialization' do
    it 'can be instantiated with no options' do
      expect { described_class.new }.not_to raise_error
    end

    it 'can be instantiated with clean option' do
      expect { described_class.new(clean: true) }.not_to raise_error
    end

    it 'can be instantiated with all option' do
      expect { described_class.new(all: true) }.not_to raise_error
    end

    it 'can be instantiated with scope option (lib)' do
      expect { described_class.new(all: true, scope: 'lib') }.not_to raise_error
    end

    it 'can be instantiated with scope option (examples)' do
      expect { described_class.new(all: true, scope: 'examples') }.not_to raise_error
    end

    it 'can be instantiated with scope option (all)' do
      expect { described_class.new(all: true, scope: 'all') }.not_to raise_error
    end

    it 'can be instantiated with component option' do
      expect { described_class.new(component: 'RHDL::HDL::NotGate') }.not_to raise_error
    end

    it 'can be instantiated with lang option' do
      expect { described_class.new(component: 'RHDL::HDL::NotGate', lang: 'verilog') }.not_to raise_error
    end

    it 'can be instantiated with out option' do
      expect { described_class.new(component: 'RHDL::HDL::NotGate', lang: 'verilog', out: '/tmp') }.not_to raise_error
    end

    it 'can be instantiated with top option' do
      expect { described_class.new(component: 'RHDL::HDL::NotGate', lang: 'verilog', out: '/tmp', top: 'my_module') }.not_to raise_error
    end

    it 'can be instantiated with tool options' do
      expect do
        described_class.new(
          component: 'RHDL::HDL::NotGate',
          lang: 'verilog',
          out: '/tmp',
          tool: export_tool,
          tool_args: ['--lowering-options=disallowPackedArrays']
        )
      end.not_to raise_error
    end
  end

  describe '#run' do
    context 'with clean option' do
      it 'cleans generated Verilog files' do
        test_subdir = File.join(temp_dir, 'gates')
        FileUtils.mkdir_p(test_subdir)
        File.write(File.join(test_subdir, 'test.v'), 'module test; endmodule')

        allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

        task = described_class.new(clean: true)
        expect { task.run }.to output(/Cleaned/).to_stdout

        expect(File.exist?(File.join(test_subdir, 'test.v'))).to be false
      end
    end

    context 'with all option and lib scope' do
      it 'starts export without error' do
        allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

        task = described_class.new(all: true, scope: 'lib')

        expect { task.run }.to output(/Exporting lib\/ components/).to_stdout
      end
    end
  end

  describe '#export_all' do
    it 'excludes loaded examples and imported classes from the library scope' do
      example_component = stub_const('RHDL::Examples::ExportFixture', Class.new(RHDL::Sim::Component))
      allow(RHDL::Codegen).to receive(:list_components).and_return([
        { class: RHDL::HDL::NotGate, relative_path: 'not_gate' },
        { class: example_component, relative_path: 'examples/export_fixture' },
        { class: RHDL::HDL::CPU::CPU, relative_path: 'cpu/cpu' },
        { class: RHDL::SpecFixtures::ExportTaskDummy, relative_path: 'export_task_dummy' }
      ])
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)
      allow(RHDL::Codegen).to receive(:verilog_via_circt).and_return("module not_gate; endmodule")

      described_class.new(all: true, scope: 'lib').run

      expect(Dir.glob('**/*.v', base: temp_dir)).to eq(['not_gate.v'])
    end

    it 'rejects the wrong language before generating any modules' do
      task = described_class.new(all: true, scope: 'lib', out: temp_dir, lang: 'vhdl')
      expect(RHDL::Codegen).not_to receive(:verilog_via_circt)
      expect { task.run }.to raise_error(ArgumentError, /Unknown language/)
    end

    it 'reports an unavailable firtool once before compiling the batch' do
      task = described_class.new(all: true, scope: 'lib', out: temp_dir, tool: File.join(temp_dir, 'firtool'))
      expect(RHDL::Codegen).not_to receive(:verilog_via_circt)
      expect { task.run }.to raise_error(RuntimeError, /Exported 0 components.*firtool/)
    end

    it 'writes a library batch under the explicit output directory' do
      fallback = File.join(temp_dir, 'default')
      requested = File.join(temp_dir, 'requested')
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(fallback)
      allow(RHDL::Codegen).to receive(:verilog_via_circt).and_return("module generated; endmodule")
      described_class.new(all: true, scope: 'lib', out: requested).run

      expect(Dir.glob('**/*.v', base: requested)).to contain_exactly('and_gate.v', 'not_gate.v')
      expect(Dir.exist?(fallback)).to be(false)
    end

    it 'exports the 8-bit CPU with the examples under the same paths used by a full batch' do
      fallback = File.join(temp_dir, 'default')
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(fallback)
      allow(RHDL::Codegen).to receive(:verilog_via_circt).and_return("module generated; endmodule")
      described_class.new(all: true, scope: 'examples', out: temp_dir).run
      expect(Dir.glob('cpu/*.v', base: temp_dir)).to contain_exactly(
        'cpu/cpu.v', 'cpu/control_unit.v', 'cpu/instruction_decoder.v'
      )
      expect(Dir.exist?(fallback)).to be(false)
    end

    it 'exports lib components when scope includes lib' do
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

      task = described_class.new(all: true, scope: 'lib')
      expect { task.export_all }.to output(/Exporting lib/).to_stdout
    end

    it 'reports exported component count' do
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

      task = described_class.new(all: true, scope: 'lib')
      expect { task.export_all }.to output(/Exported 2 components/).to_stdout
    end

    it 'exports via circt tooling for batch export' do
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)
      allow(RHDL::Codegen).to receive(:list_components).and_return(
        [{ class: RHDL::HDL::NotGate, relative_path: 'gates/not_gate' }]
      )
      allow(RHDL::Codegen).to receive(:verilog_via_circt).and_return("module not_gate;\nendmodule\n")

      task = described_class.new(all: true, scope: 'lib', tool: export_tool, tool_args: ['--foo'])
      expect { task.export_all }.to output(/Exported 1 components/).to_stdout

      expect(RHDL::Codegen).to have_received(:verilog_via_circt).with(
        RHDL::HDL::NotGate,
        top_name: nil,
        tool: export_tool,
        extra_args: ['--foo']
      )
      expect(File.exist?(File.join(temp_dir, 'gates/not_gate.v'))).to be(true)
    end
  end

  describe '#export_single' do
    it 'exports via circt tooling for single exports' do
      allow(RHDL::Codegen).to receive(:verilog_via_circt).and_return("module not_gate;\nendmodule\n")

      task = described_class.new(
        component: 'RHDL::SpecFixtures::ExportTaskDummy',
        lang: 'verilog',
        out: temp_dir,
        tool: export_tool,
        tool_args: ['--bar']
      )

      expect { task.export_single }.to output(/Wrote verilog/).to_stdout
      expect(RHDL::Codegen).to have_received(:verilog_via_circt).with(
        RHDL::SpecFixtures::ExportTaskDummy,
        top_name: nil,
        tool: export_tool,
        extra_args: ['--bar']
      )
    end

    it 'raises for legacy backend' do
      task = described_class.new(
        component: 'RHDL::SpecFixtures::ExportTaskDummy',
        lang: 'verilog',
        out: temp_dir,
        backend: 'legacy'
      )

      expect { task.export_single }.to raise_error(ArgumentError, /Unknown export backend/)
    end
  end

  describe '#clean' do
    let(:task) { described_class.new(clean: true) }

    it 'removes all Verilog files' do
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

      test_file = File.join(temp_dir, 'test.v')
      File.write(test_file, 'module test; endmodule')

      expect { task.clean }.to output(/Cleaned/).to_stdout

      expect(File.exist?(test_file)).to be false
    end

    it 'removes empty subdirectories' do
      allow(RHDL::CLI::Config).to receive(:verilog_dir).and_return(temp_dir)

      test_subdir = File.join(temp_dir, 'gates')
      FileUtils.mkdir_p(test_subdir)
      test_file = File.join(test_subdir, 'test.v')
      File.write(test_file, 'module test; endmodule')

      task.clean

      expect(Dir.exist?(test_subdir)).to be false
    end
  end
end
