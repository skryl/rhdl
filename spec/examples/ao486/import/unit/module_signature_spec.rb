# frozen_string_literal: true

require 'spec_helper'

RSpec.describe AO486UnitSupport::ModuleSignature do
  def signature(source)
    report = RHDL::Codegen.import_circt_mlir(source, strict: true, top: 'Cache')
    expect(report.success?).to be(true), report.diagnostics.map(&:message).join("\n")
    described_class.new.signature(report.modules.find { |mod| mod.name == 'Cache' })
  end

  let(:hierarchy) do
    <<~MLIR
      hw.module @Bank(in %a : i8, out q : i8) {
        hw.output %a : i8
      }
      hw.module @Cache(in %x : i8, in %y : i8, out first : i8, out second : i8) {
        %q0 = hw.instance "way.0" @Bank(a: %x: i8) -> (q: i8)
        %q1 = hw.instance "way.1" @Bank(a: %y: i8) -> (q: i8)
        hw.output %q0, %q1 : i8, i8
      }
    MLIR
  end

  it 'traces through named probes and escaped instance names' do
    probe = hierarchy.gsub('way.', 'way_').sub('hw.output %q0,', <<~MLIR.strip)
      %p = hw.wire %q0 name "way_0_q" : i8
        hw.output %p,
    MLIR
    expect(signature(probe)).to eq(signature(hierarchy))
  end

  it 'detects a swapped result or changed same-width instance operand' do
    original = signature(hierarchy)
    expect(signature(hierarchy.sub('%q0, %q1', '%q1, %q0'))).not_to eq(original)
    expect(signature(hierarchy.sub('a: %y', 'a: %x'))).not_to eq(original)
  end

  it 'rejects a collision between an escaped scope and an existing name' do
    expect { signature(hierarchy.sub('way.1', 'way_0')) }.to raise_error(/Ambiguous instance way_0/)
  end
end
