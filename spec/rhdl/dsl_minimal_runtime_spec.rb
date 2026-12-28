# frozen_string_literal: true

require 'spec_helper'
require_relative '../fixtures/circt/accumulator'

RSpec.describe 'Minimal Ruby runtime' do
  it 'checks the dependency-free interpreter between and at every clock edge' do
    ruby_trace = AccumulatorVectors.ruby_trace
    expect(ruby_trace.length).to eq(514)
    expect(ruby_trace.first(8)).to eq([0, 0, 0, 250, 250, 4, 4, 4])
  end
end
