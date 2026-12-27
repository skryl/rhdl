# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/sparc64/utilities/integration/image_builder'
require_relative '../../../../examples/sparc64/utilities/integration/programs'

RSpec.describe 'SPARC64 multicore firmware' do
  let(:programs) { RHDL::Examples::SPARC64::Integration::Programs }
  let(:dual) { programs.fetch(:dual_core_sum_squares) }

  it 'keeps the single-entry benchmark set as the default and explicitly opts in two cores' do
    expect(programs.all.map(&:cores)).to eq([1, 1, 1])
    expect(programs.all(include_multicore: true)).to eq(programs.all + [dual])
    expect(dual.cores).to eq(2)
    expect(dual.expected_value).to eq([2, 3, 5, 7, 11, 13, 17, 19].sum { |n| n * n })
    expect(programs.fetch('dual_core_sum_squares')).to equal(dual)
  end

  it 'rejects unsupported hardware core counts' do
    expect { programs::Program.new(cores: 3) }.to raise_error(ArgumentError, /one or two cores/)
  end

  it 'assembles the same reset PROM for both modes but never reuses the parking prologue in dual mode' do
    tools = RHDL::Examples::SPARC64::Integration::Toolchain
    %w[llvm-mc ld.lld llvm-objcopy].each do |tool|
      skip "#{tool} unavailable" unless tools.which(tool)
    end

    Dir.mktmpdir('sparc64_dual_images') do |dir|
      builder = RHDL::Examples::SPARC64::Integration::ProgramImageBuilder.new(cache_root: dir)
      single = programs::Program.new(**dual.to_h.merge(cores: 1))
      parked_image = builder.build(single)
      dual_image = builder.build(dual)
      expect(dual_image.build_dir).not_to eq(parked_image.build_dir)
      expect(dual_image.boot_bytes).to eq(parked_image.boot_bytes)
      expect(dual_image.program_bytes).not_to eq(parked_image.program_bytes)
      expect(File.read(parked_image.program_source_path)).to include('ldstub', 'benchmark_parking_loop:')
      guest = File.read(dual_image.program_source_path)
      expect(guest).not_to include('ldstub')
      expect(guest).not_to include('benchmark_parking_loop:')
      expect(guest).to include('rd %asr26')
      expect(dual_image.program_bytes).to include([2, 3, 5, 7, 11, 13, 17, 19].pack('Q>*'))
    end
  end
end
