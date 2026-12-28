# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Verified CIRCT array reads', timeout: 60 do
  let(:circt) { RHDL::Codegen::CIRCT }

  def mux_depth(expr)
    return 0 unless expr.is_a?(circt::IR::Mux)

    1 + [mux_depth(expr.when_true), mux_depth(expr.when_false)].max
  end

  it 'keeps the 1,024-word selector ten levels deep and reads both halves as unsigned indices' do
    constants = Array.new(1024) { |i| "%word#{i} = hw.constant #{i + 1} : i16" }
    words = 1023.downto(0).map { |i| "%word#{i}" }
    design = circt::Design.from_mlir(<<~MLIR)
      hw.module @Table(in %index: i10, out y: i16) {
        #{constants.join("\n")}
        %words = hw.array_create #{words.join(', ')} : i16
        %value = hw.array_get %words[%index] : !hw.array<1024xi16>, i10
        hw.output %value : i16
      }
    MLIR
    expect(mux_depth(design.flat.assigns.first.expr)).to eq(10)
    RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
      1024.times { |i| sim.poke(:index, i).evaluate.expect(:y, i + 1) }
    end
  end

  it 'returns zero for every unused index, including a constant with the high bit set' do
    design = circt::Design.from_mlir(<<~MLIR)
      hw.module @Partial(in %index: i3, in %high: i8, out y: i8, out last: i8, out invalid: i8) {
        %a = hw.constant 11 : i8
        %b = hw.constant 22 : i8
        %c = hw.constant 33 : i8
        %d = hw.constant 44 : i8
        %four = hw.constant 4 : i3
        %seven = hw.constant -1 : i3
        %words = hw.array_create %high, %d, %c, %b, %a : i8
        %word = hw.array_get %words[%index] : !hw.array<5xi8>, i3
        %end = hw.array_get %words[%four] : !hw.array<5xi8>, i3
        %miss = hw.array_get %words[%seven] : !hw.array<5xi8>, i3
        hw.output %word, %end, %miss : i8, i8, i8
      }
    MLIR
    RHDL::Sim::Session.open(circt::Design.from_mlir(design.bytecode), backend: :interpreter) do |sim|
      sim.poke(:high, 0xc2)
      [11, 22, 33, 44, 0xc2, 0, 0, 0].each_with_index do |expected, i|
        sim.poke(:index, i).evaluate.expect(:y, expected).expect(:last, 0xc2).expect(:invalid, 0)
      end
    end
  end

  it 'distinguishes index zero from the unused bit pattern for a single live word' do
    design = circt::Design.from_mlir(<<~MLIR)
      hw.module @Single(in %index: i1, in %data: i8, out y: i8) {
        %words = hw.array_create %data : i8
        %value = hw.array_get %words[%index] : !hw.array<1xi8>, i1
        hw.output %value : i8
      }
    MLIR
    RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
      sim.poke(:data, 0x80).poke(:index, 0).evaluate.expect(:y, 0x80)
      sim.poke(:index, 1).evaluate.expect(:y, 0)
      sim.poke(:data, 0x21).poke(:index, 0).evaluate.expect(:y, 0x21)
    end
  end
end
