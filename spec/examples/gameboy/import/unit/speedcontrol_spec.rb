# frozen_string_literal: true

require 'spec_helper'
require_relative 'support'

# Unlike the handwritten board's one-cycle host step, this is the physical
# SDRAM scheduler. The imported gb top has external enables, so synthesize
# the VHDL entity as its own top and exercise all six states here.
RSpec.describe 'Game Boy imported speed control' do
  include GameBoyImportUnitSupport

  before(:context) do
    top = 'speedcontrol'
    reference = RHDL::Examples::GameBoy::Import::SystemImporter::DEFAULT_REFERENCE_ROOT
    path = File.join(reference, 'rtl', "#{top}.vhd")
    unless File.file?(path)
      raise "Missing #{path}. Run `git submodule update --init examples/gameboy/reference`."
    end

    tools = RHDL::Codegen::CIRCT::Tooling
    Dir.mktmpdir('gameboy_speedcontrol') do |dir|
      staged = File.join(dir, "#{top}.v")
      analysis = tools.ghdl_analyze(vhdl_path: path, workdir: dir)
      expect(analysis[:success]).to be(true), analysis[:stderr]
      synth = tools.ghdl_synth_to_verilog(entity: top, workdir: dir, out_path: staged)
      expect(synth[:success]).to be(true), synth[:stderr]
      source = convert_verilog_to_mlir(File.read(staged), base_dir: dir, top: top)
      imported = RHDL::Codegen.import_circt_mlir(source, top: top, strict: true)
      expect(imported.success?).to be(true), diagnostic_summary(imported)
      raised = RHDL::Codegen::CIRCT::Raise.to_components(
        imported.modules, namespace: Module.new, top: top, strict: true
      )
      expect(raised.success?).to be(true), diagnostic_summary(raised)
      design = raised.components.fetch(top).to_circt_design(top_name: top, fresh: true)
      expect(design.source_map.values).to eq([:generated])
      @controller = design.mlir
    end
  end

  before do
    @sim = RHDL::Sim::Native::IR::Simulator.new(@controller, backend: :interpreter)
  end

  after { @sim&.close }

  # The VHDL process samples on the falling edge.
  def step(**pins)
    pins.each { |name, value| expect(@sim.poke(name.to_s, value)).to be(true) }
    @sim.poke('clk_sys', 1)
    @sim.tick
    @sim.poke('clk_sys', 0)
    @sim.tick
    %w[ce ce_n ce_2x refresh ff_on].map { |name| @sim.peek(name) }
  end

  def stream(length)
    Array.new(length) { step }
  end

  def enter_fast_forward
    expect(step(speedup: 1, cart_act: 1)).to eq([0, 0, 0, 0, 0])
    expect(stream(15).uniq).to eq([[0, 0, 0, 0, 0]])
    expect(step).to eq([0, 0, 0, 0, 1])
  end

  it 'divides by eight, defers pause until an idle boundary and waits 16 clocks after release' do
    step(pause: 1, cart_act: 1)
    normal = stream(8)
    expect(normal.map(&:first)).to eq([0, 0, 0, 0, 0, 0, 0, 1])
    expect(normal.map { |pins| pins[1] }).to eq([0, 0, 0, 1, 0, 0, 0, 0])
    expect(normal.map { |pins| pins[2] }).to eq([0, 0, 0, 1, 0, 0, 0, 1])
    step(cart_act: 0)
    stream(6)
    expect(stream(3).uniq).to eq([[0, 0, 0, 1, 0]])
    expect(step(pause: 0)).to eq([0, 0, 0, 1, 0])
    expect(stream(16).uniq).to eq([[0, 0, 0, 0, 0]])
    expect(step).to eq([1, 0, 1, 0, 0])
  end

  it 'delays fast-forward entry and exit, then resumes on the missing half phase' do
    enter_fast_forward
    expect(stream(3)).to eq([[1, 0, 1, 0, 1], [0, 1, 1, 0, 1], [1, 0, 1, 0, 1]])
    expect(step(speedup: 0)).to eq([0, 0, 0, 0, 1])
    expect(stream(15).uniq).to eq([[0, 0, 0, 0, 1]])
    expect(step).to eq([0, 0, 0, 0, 0])
    expect(step).to eq([0, 1, 1, 0, 0])
  end

  it 'holds normal timing while DMA blocks fast-forward and exits when DMA starts' do
    expect(step(DMA_on: 1, speedup: 1)).to eq([1, 0, 1, 0, 0])
    expect(stream(7).map(&:last).uniq).to eq([0])
    step(DMA_on: 0, cart_act: 1)
    stream(16)
    expect(step).to eq([1, 0, 1, 0, 1])
    step(DMA_on: 1)
    expect(stream(16).map(&:last)).to eq([1] * 15 + [0])
  end

  it 'pauses for the RAM busy window on a cart edge and refreshes once per 128 clocks' do
    enter_fast_forward
    expect(step(cart_act: 0)).to eq([0, 0, 0, 1, 1])
    expect(stream(2).uniq).to eq([[0, 0, 0, 0, 1]])
    expect(step).to eq([1, 0, 1, 0, 1])
    expect(step(cart_act: 1)).to eq([0, 0, 0, 0, 1])
    expect(stream(2).uniq).to eq([[0, 0, 0, 0, 1]])
    expect(step).to eq([0, 1, 1, 0, 1])
    step(cart_act: 0)
    expect(stream(119).map { |pins| pins[3] }.uniq).to eq([0])
    expect(step).to eq([0, 0, 0, 1, 1])
  end
end
