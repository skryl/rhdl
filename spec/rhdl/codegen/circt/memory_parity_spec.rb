# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'
require_relative '../../../support/hdl_toolchain'
require_relative '../../../support/synth_memory'

RSpec.describe 'CIRCT memory parity', timeout: 90 do
  # The write address and data both depend on the old state. A mux
  # selecting a whole replacement array must not be reduced to a hold.
  let(:feedback) do
    <<~MLIR
      hw.module @feedback(in %clk : i1, in %reset : i1, in %en : i1, in %data : i8, in %rd : i2, out y : i8) {
        %clock = seq.to_clock %clk
        %zero = hw.constant 0 : i2
        %clear = hw.aggregate_constant [0 : i8, 0 : i8, 0 : i8, 0 : i8] : !hw.array<4xi8>
        %old = hw.array_get %words[%zero] : !hw.array<4xi8>, i2
        %next = comb.extract %old from 0 : (i8) -> i2
        %d = comb.add %old, %data : i8
        %updated = hw.array_inject %words[%next], %d : !hw.array<4xi8>, i2
        %active = comb.mux %reset, %clear, %updated : !hw.array<4xi8>
        %latched = comb.mux %en, %active, %words : !hw.array<4xi8>
        %words = seq.firreg %latched clock %clock : !hw.array<4xi8>
        %q = hw.array_get %words[%rd] : !hw.array<4xi8>, i2
        hw.output %q : i8
      }
    MLIR
  end

  def feedback_trace(payload, backend)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
    [[0, 1, 2, 0], [0, 1, 7, 2], [1, 0, 12, 0], [1, 1, 0, 2], [0, 1, 5, 0]].map do |reset, en, data, rd|
      sim.poke('reset', reset)
      sim.poke('en', en)
      sim.poke('data', data)
      sim.poke('rd', rd)
      sim.poke('clk', 0)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      sim.peek('y')
    end
  ensure
    sim&.close
  end

  %i[interpreter jit compiler].each do |backend|
    it "keeps conditional full-array clears and feedback on #{backend} from direct MLIR" do
      expect(feedback_trace(feedback, backend)).to eq([2, 9, 2, 0, 5])
    end

    it "keeps conditional full-array clears and feedback on #{backend} from the imported model and raised DSL" do
      design = RHDL::Codegen::CIRCT::Design.from_mlir(feedback)
      expect(design.top_mlir.strip).to eq(feedback.strip)
      expect(feedback_trace(design.runtime_json, backend)).to eq([2, 9, 2, 0, 5])
      raised = RHDL::Codegen.raise_circt_components(feedback, namespace: Module.new, top: 'feedback')
      expect(raised.success?).to be(true)
      fresh = raised.components.fetch('feedback').to_circt_design(fresh: true)
      expect(feedback_trace(fresh.mlir, backend)).to eq([2, 9, 2, 0, 5])
    end
  end

  it 'preserves initialized words through strict import and DSL regeneration' do
    design = RHDL::SpecFixtures::InitializedRam
    mlir = design.to_mlir_hierarchy
    result = RHDL::Codegen::CIRCT::Raise.to_sources(mlir, strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    expect(result.sources.values.first).to include("initial: #{(2032..2047).to_a.reverse}")
  end

  it 'initializes the same writable image in firtool output' do
    skip 'Icarus Verilog is required' unless HdlToolchain.iverilog_available?

    dut = RHDL::SpecFixtures::InitializedRam.to_verilog_hierarchy(top_name: 'ram')
    bench = <<~SV
      module bench;
        reg clk = 0, we = 0;
        reg [3:0] addr;
        reg [10:0] d;
        wire [10:0] q;
        ram dut(.*);
        integer i;
        initial begin
          for (i = 0; i < 16; i = i + 1) begin
            addr = i;
            #1 if (q !== 2047 - i) $fatal(1, "Incorrect word at %d", i);
          end
          we = 1; d = 17;
          #1 clk = 1;
          #1 if (q !== 17) $fatal(1, "Write lost");
          addr = 0;
          #1 if (q !== 2047) $fatal(1, "Corrupt word at zero");
        end
      endmodule
    SV

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'mem.sv'), "#{dut}\n#{bench}")
      log, status = Open3.capture2e('iverilog', '-g2012', '-o', 'mem.vvp', 'mem.sv', chdir: dir)
      expect(status).to be_success, log
      log, status = Open3.capture2e('vvp', 'mem.vvp', chdir: dir)
      expect(status).to be_success, log
    end
  end

  %i[interpreter jit compiler].each do |backend|
    %i[to_circt_runtime_json to_mlir_hierarchy].each do |format|
      it "reads zero-filled ROM on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::EmptyRom
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        sim.poke('addr', 3)
        sim.evaluate
        expect(sim.peek('q')).to eq(0)
      ensure
        sim&.close
      end

      it "retains unmodified initial RAM words on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::InitializedRam
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        read = lambda do |address|
          sim.poke('addr', address)
          sim.evaluate
          sim.peek('q')
        end
        expect(16.times.map(&read)).to eq((2032..2047).to_a.reverse)
        sim.poke('we', 1)
        sim.poke('d', 17)
        sim.poke('clk', 0)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        expect(read.call(15)).to eq(17)
        expect(read.call(0)).to eq(2047)
      ensure
        sim&.close
      end

      it "indexes initialized ROM words by ascending address on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::SynthRom
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        values = 4.times.map do |address|
          sim.poke('addr', address)
          sim.evaluate
          sim.peek('q')
        end
        expect(values).to eq([1, 2, 0xfe, 4])
      ensure
        sim&.close
      end

      it "samples updated data at a derived memory clock edge on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::DerivedMemory
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        sim.poke('we', 1)
        sim.poke('d', 0x42)
        sim.poke('clk', 0)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        expect(sim.peek('q')).to eq(0x42)
        sim.poke('clk', 0)
        sim.poke('d', 0x77)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        expect(sim.peek('q')).to eq(0x42)
      ensure
        sim&.close
      end

      it "samples both ports once per edge on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::SynthMemory
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        step = lambda do |clock|
          sim.poke('clk', clock)
          clock.zero? ? sim.evaluate : sim.tick
          [sim.peek('q'), sim.peek('sample')]
        end
        sim.poke('we', 1)
        sim.poke('d', 0xa5)
        sim.poke('addr', 2)
        expect(step.call(0)).to eq([0, 0])
        expect(step.call(1)).to eq([0xa5, 0])
        sim.poke('d', 0x42)
        expect(step.call(1)).to eq([0xa5, 0])
        step.call(0)
        expect(step.call(1)).to eq([0x42, 0xa5])
        sim.poke('we', 0)
        step.call(0)
        expect(step.call(1)).to eq([0x42, 0x42])
        sim.poke('addr', 1)
        expect(step.call(0)).to eq([0, 0x42])
      ensure
        sim&.close
      end
    end
  end
end
