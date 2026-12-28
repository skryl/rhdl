# frozen_string_literal: true

require 'spec_helper'

require_relative 'coverage_manifest'

RSpec.describe AO486UnitSupport::RuntimeImportSession do
  include AO486UnitSupport::RuntimeImportRequirements

  def find_assign(mod, target)
    Array(mod.assigns).find { |assign| assign.target.to_s == target.to_s }
  end

  it 'builds a source-backed inventory from the default ao486 emitted import tree', timeout: 480 do
    require_reference_tree!
    require_import_tool!

    session = described_class.current
    inventory = session.inventory_records

    aggregate_failures do
      expect(inventory.length).to eq(RHDL::Examples::AO486::Unit::COVERED_MODULE_COUNT)
      expect(session.inventory_by_source_relative_path.length).to eq(RHDL::Examples::AO486::Unit::COVERED_SOURCE_FILE_COUNT)
      expect(
        session.inventory_by_source_relative_path.transform_values { |records| records.map(&:module_name).sort }
      ).to eq(RHDL::Examples::AO486::Unit::COVERED_SOURCE_FILES)
    end

    ao486 = session.module_record('ao486')
    l1_icache = session.module_record('l1_icache')

    aggregate_failures 'record metadata' do
      expect(ao486.source_relative_path).to eq('ao486/ao486.v')
      expect(ao486.generated_ruby_relative_path).to eq('ao486/ao486.rb')
      expect(File.file?(ao486.source_path)).to be(true)
      expect(File.file?(ao486.staged_source_path)).to be(true)
      expect(File.file?(ao486.generated_ruby_path)).to be(true)
      expect(ao486.component_class.verilog_module_name).to eq('ao486')

      expect(l1_icache.source_relative_path).to eq('cache/l1_icache.v')
      expect(l1_icache.generated_ruby_relative_path).to eq('cache/l1_icache.rb')
      expect(File.file?(l1_icache.source_path)).to be(true)
      expect(File.file?(l1_icache.staged_source_path)).to be(true)
      expect(File.file?(l1_icache.generated_ruby_path)).to be(true)
      expect(l1_icache.component_class.verilog_module_name).to eq('l1_icache')
    end
  end

  it 'keeps flattened instance output links for the l1_icache snoop fifo after regenerating MLIR from Ruby', timeout: 480 do
    require_reference_tree!
    require_import_tool!

    session = described_class.current
    mod = session.module_record('l1_icache').component_class.to_circt_design(top_name: 'l1_icache', fresh: true).flat
    empty_assign = find_assign(mod, 'isimple_fifo_empty')

    expect(empty_assign).not_to be_nil
    expect(empty_assign.expr).to be_a(RHDL::Codegen::CIRCT::IR::Signal)
    expect(empty_assign.expr.name.to_s).to eq('isimple_fifo__empty')
    expect(find_assign(mod, 'isimple_fifo__empty').expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
  end

  # The staged module, the in-memory projection and the rebuilt Ruby each
  # have to execute. A partial evaluator silently zeroed unknown signals.
  %i[imported projected regenerated].each do |source|
    it "holds a CPU request through all 128 startup clocks on the #{source} cache", timeout: 480 do
      require_reference_tree!
      require_import_tool!

      session = described_class.current
      circt = RHDL::Codegen::CIRCT
      design = case source
               when :imported
                 circt::Design.from_mlir(File.read(session.import_result.normalized_core_mlir_path), top: 'l1_icache')
               when :projected
                 mlir = circt::MLIR.generate(session.source_result.modules)
                 circt::Design.from_mlir(mlir, top: 'l1_icache')
               when :regenerated
                 cache = session.module_record('l1_icache').component_class
                 cache.to_circt_design(top_name: 'l1_icache', fresh: true)
               end
      RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
        sim.reset(:RESET, clock: :CLK)
        sim.expect(:state, 0).expect(:update_tag_addr, 0).expect(:CPU_REQ_hold, 0)
        128.times do |index|
          sim.poke(:CPU_REQ, index.zero? ? 1 : 0).step(:CLK)
          sim.expect(:state, index == 127 ? 1 : 0)
          sim.expect(:update_tag_addr, (index + 1) % 128).expect(:CPU_REQ_hold, 1)
        end
        sim.reset(:RESET, clock: :CLK)
        sim.expect(:state, 0).expect(:update_tag_addr, 0).expect(:CPU_REQ_hold, 0)
        99.times { sim.step(:CLK) }
        sim.expect(:update_tag_addr, 99).reset(:RESET, clock: :CLK)
        sim.expect(:state, 0).expect(:update_tag_addr, 0)
      end
    end
  end
end
