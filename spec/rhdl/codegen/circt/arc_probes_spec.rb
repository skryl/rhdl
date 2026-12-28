# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/codegen'

RSpec.describe RHDL::Codegen::CIRCT::Host, 'Arcilator probes' do
  let(:source) do
    <<~MLIR
      hw.module private @Registers(
          in %din : i62,
          in %byte : i8,
          out data : i8) {
        hw.output %byte : i8
      }
      hw.module @Board(in %state : i62, in %input : i8, out result : i8) {
        %out = hw.instance "cpu" @Registers(din: %state: i62, byte: %input: i8) -> (data: i8)
        hw.output %out : i8
      }
    MLIR
  end

  it 'observes input and output ports on a copy and slices a packed state bus' do
    observed = described_class.tap_ports(source, top: 'Board', ports: { 'cpu/din' => 16, 'cpu/data' => 8 })
    expect(observed).to include('comb.extract %din from 0 : (i62) -> i16')
    expect(observed).to include('names = ["din"]} : i16', 'names = ["data"]} : i8')
    expect(observed.scan('arc.tap').size).to eq(2)
    expect(source).not_to include('arc.tap')
  end

  it 'rejects an unknown path and a slice wider than the port' do
    %w[other/din cpu/missing cpu/data].each do |path|
      expect { described_class.tap_ports(source, top: 'Board', ports: { path => 16 }) }
        .to raise_error(ArgumentError, /#{Regexp.escape(path)}/)
    end
  end
end
