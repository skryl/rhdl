# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'rhdl/codegen/circt/mixed_sources'

RSpec.describe RHDL::Codegen::CIRCT::MixedSources do
  let(:compiler) { RHDL::Codegen::CIRCT::Compiler.new }
  let(:vhdl) { File.join(@root, 'invert_word.vhd') }
  let(:wrapper) { File.join(@root, 'chip.sv') }

  around do |example|
    Dir.mktmpdir('rhdl-mixed-input') do |dir|
      @root = dir
      example.run
    end
  end

  before do
    skip 'GHDL is unavailable' unless HdlToolchain.which('ghdl')

    File.write(vhdl, <<~VHDL)
      library ieee;
      use ieee.std_logic_1164.all;
      entity invert_word is
        port (a : in std_logic_vector(3 downto 0); q : out std_logic_vector(3 downto 0));
      end entity;
      architecture rtl of invert_word is
      begin
        q <= not a;
      end architecture;
    VHDL
    File.write(wrapper, <<~VERILOG)
      module chip(input [3:0] a, input [3:0] mask, output [3:0] y);
        wire [3:0] inverted;
        invert_word child(.a(a), .q(inverted));
        assign y = inverted & mask;
      endmodule
    VERILOG
  end

  def origins(unit, signal)
    files = unit.debug_map.to_h.fetch('files')
    unit.debug_map.resolve(signal).map do |span|
      expect(files.fetch(span.file)).to eq(Digest::SHA256.file(span.file).hexdigest)
      [File.expand_path(span.file), span.line]
    end
  end

  it 'keeps locations in original source files when the mixed staging directory goes away', timeout: 45 do
    unit = compiler.compile(wrapper, frontend: :mixed)
    expect(unit.mlir).not_to include('.mixed_import/')
    expect(unit.hierarchy.keys).to contain_exactly('chip', 'invert_word')
    expect(unit.debug_map.to_h.fetch('files').keys.map { |file| File.expand_path(file) }).to contain_exactly(vhdl, wrapper)
    expect(origins(unit, :y)).to include([wrapper, 4])
    expect(origins(unit, 'child__q')).to include([vhdl, 8])
    expect(compiler.compile(wrapper, frontend: :mixed).fingerprint).to eq(unit.fingerprint)

    raised = RHDL::Codegen.raise_circt_components(unit, strict: true)
    expect(raised).to be_success
    fresh = raised.components.fetch('chip').to_circt_design(fresh: true)
    expect(fresh.source_map.values.uniq).to eq([:generated])
    [unit, fresh].each do |design|
      RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
        (0..15).each do |value|
          (0..15).each do |mask|
            sim.poke(:a, value).poke(:mask, mask).evaluate.expect(:y, (~value) & mask)
          end
        end
      end
    end
  end

  it 'keeps standalone VHDL operation locations after lowering through GHDL', timeout: 45 do
    unit = compiler.compile(vhdl, frontend: :vhdl)
    expect(unit.top_name).to eq('invert_word')
    expect(origins(unit, :q)).to include([vhdl, 8])
    expect(compiler.compile(vhdl, frontend: :vhdl).fingerprint).to eq(unit.fingerprint)
  end
end
