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

  it 'keeps ROMs read only by an instance operand or a write port during re-emission' do
    source = <<~MLIR
      hw.module @sink(in %d: i8, out y: i8) {
        hw.output %d : i8
      }
      hw.module @fabric(in %clk: i1, in %a: i1, out direct: i8, out after: i8) {
        %clock = seq.to_clock %clk
        %first = hw.aggregate_constant [86 : i8, 18 : i8] : !hw.array<2xi8>
        %d = hw.array_get %first[%a] : !hw.array<2xi8>, i1
        %y = hw.instance "sample" @sink(d: %d: i8) -> (y: i8)
        %second = hw.aggregate_constant [120 : i8, 52 : i8] : !hw.array<2xi8>
        %word = hw.array_get %second[%a] : !hw.array<2xi8>, i1
        %ram = seq.firmem 0, 1, undefined, port_order : <2 x 8>
        %on = hw.constant true
        seq.firmem.write_port %ram[%a] = %word, clock %clock enable %on : <2 x 8>
        %q = seq.firmem.read_port %ram[%a], clock %clock : <2 x 8>
        hw.output %y, %q : i8, i8
      }
    MLIR
    circt = RHDL::Codegen::CIRCT
    input = circt::Design.from_mlir(source)
    emitted = circt::Design.from_mlir(circt::MLIR.generate(input.typed_modules))
    raised = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, top: 'fabric', strict: true)
    expect(raised).to be_success, raised.diagnostics.map(&:message).join("\n")
    top = raised.components.fetch('fabric')
    [input, emitted, top.to_circt_design, top.to_circt_design(fresh: true)].each do |design|
      RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
        sim.poke(:a, 0).step(:clk).expect(:direct, 18).expect(:after, 52)
        sim.poke(:a, 1).step(:clk).expect(:direct, 86).expect(:after, 120)
      end
    end
  end

  it 'lowers shared conditional array updates once and keeps last enabled write priority' do
    # Each stage sees the previous array on both branches. Expanding this
    # graph as a tree would generate a write port for every control path.
    stages = (1..8).map do |n|
      base = n == 1 ? '%words' : "%stage#{n - 1}"
      <<~MLIR
        %en#{n} = comb.extract %mask from #{n - 1} : (i8) -> i1
        %d#{n} = hw.constant #{n} : i8
        %write#{n} = hw.array_inject #{base}[%a], %d#{n} : !hw.array<2xi8>, i1
        %stage#{n} = comb.mux %en#{n}, %write#{n}, #{base} : !hw.array<2xi8>
      MLIR
    end.join
    source = <<~MLIR
      hw.module @writes(in %clk: i1, in %a: i1, in %mask: i8, out q: i8, out preview: i8) {
        %clock = seq.to_clock %clk
        #{stages}
        %words = seq.firreg %stage8 clock %clock : !hw.array<2xi8>
        %q = hw.array_get %words[%a] : !hw.array<2xi8>, i1
        %preview = hw.array_get %stage8[%a] : !hw.array<2xi8>, i1
        hw.output %q, %preview : i8, i8
      }
    MLIR
    unit = RHDL::Codegen::CIRCT::Design.from_mlir(source)
    expect(unit.top.write_ports.size).to eq(8)
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      words = [0, 0]
      [1, 0x15, 0xff, 0, 0x42, 0, 0, 4].each_with_index do |mask, i|
        address = i & 1
        sim.poke(:a, address).poke(:mask, mask).evaluate.expect(:q, words[address])
        words[address] = mask.bit_length unless mask.zero?
        sim.expect(:preview, words[address]).step(:clk).expect(:q, words[address])
      end
    end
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

  # circt-opt can canonicalize a bank of registers to a whole-array
  # pipeline stage. Both registers must sample the previous state.
  let(:snapshot) do
    <<~MLIR
      hw.module @snapshot(in %clk : i1, in %we : i1, in %addr : i2, in %data : i8, out y : i8) {
        %clock = seq.to_clock %clk
        %updated = hw.array_inject %words[%addr], %data : !hw.array<4xi8>, i2
        %next = comb.mux %we, %updated, %words : !hw.array<4xi8>
        %words = seq.firreg %next clock %clock : !hw.array<4xi8>
        %delayed = seq.firreg %words clock %clock : !hw.array<4xi8>
        %q = hw.array_get %delayed[%addr] : !hw.array<4xi8>, i2
        hw.output %q : i8
      }
    MLIR
  end

  def snapshot_trace(payload, backend)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
    [[1, 2, 15], [1, 2, 23], [1, 1, 73], [0, 2, 55], [0, 1, 0], [0, 0, 0]].map do |we, addr, data|
      sim.poke('we', we)
      sim.poke('addr', addr)
      sim.poke('data', data)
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
    it "snapshots every word on a clock edge on #{backend}" do
      expect(snapshot_trace(snapshot, backend)).to eq([0, 15, 0, 23, 73, 0])
    end
  end

  it 'preserves the previous array value through raising and fresh export' do
    raised = RHDL::Codegen.raise_circt_components(snapshot, namespace: Module.new, top: 'snapshot', strict: true)
    expect(raised.success?).to be(true), raised.diagnostics.map(&:message).join("\n")
    design = raised.components.fetch('snapshot').to_circt_design(fresh: true)
    [design.mlir, design.runtime_json].each do |payload|
      expect(snapshot_trace(payload, :interpreter)).to eq([0, 15, 0, 23, 73, 0])
    end
  end

  it 'resolves a shared LLHD array probe declared after both memory write drivers' do
    mlir = <<~MLIR
      hw.module @shared(in %clk : i1, in %we : i1, in %addr : i2, in %data : i8, out y : i8) {
        %delay = llhd.constant_time <0ns, 0d, 1e>
        %empty = hw.aggregate_constant [0 : i8, 0 : i8, 0 : i8, 0 : i8] : !hw.array<4xi8>
        %Memory = llhd.sig %empty : !hw.array<4xi8>
        %clock = seq.to_clock %clk
        %zero = hw.constant 0 : i2
        %const = hw.constant 42 : i8
        %true = hw.constant true
        %other = comb.xor %we, %true : i1
        %a = hw.array_inject %probe[%addr], %data : !hw.array<4xi8>, i2
        %mix = comb.mux %we, %a, %probe : !hw.array<4xi8>
        %b = comb.mux %we, %mix, %Memory_0 : !hw.array<4xi8>
        %Memory_0 = seq.firreg %b clock %clock {name = "Memory"} : !hw.array<4xi8>
        llhd.drv %Memory, %Memory_0 after %delay : !hw.array<4xi8>
        %c = hw.array_inject %probe[%zero], %const : !hw.array<4xi8>, i2
        %d = comb.mux %other, %c, %Memory_1 : !hw.array<4xi8>
        %Memory_1 = seq.firreg %d clock %clock {name = "Memory"} : !hw.array<4xi8>
        llhd.drv %Memory, %Memory_1 after %delay : !hw.array<4xi8>
        %probe = llhd.prb %Memory : !hw.array<4xi8>
        %q = hw.array_get %probe[%addr] : !hw.array<4xi8>, i2
        hw.output %q : i8
      }
    MLIR
    expect(RHDL::Codegen::CIRCT::Import).not_to receive(:from_mlir)
    direct = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
    expect(snapshot_trace(direct, :interpreter)).to eq([15, 23, 73, 23, 73, 42])
    raised = RHDL::Codegen.raise_circt_components(mlir, namespace: Module.new, top: 'shared', strict: true)
    expect(raised.success?).to be(true), raised.diagnostics.map(&:message).join("\n")
    fresh = raised.components.fetch('shared').to_circt_design(fresh: true)
    expect(snapshot_trace(fresh.mlir, :interpreter)).to eq([15, 23, 73, 23, 73, 42])
  end

  it 'preserves initialized words through strict import and DSL regeneration' do
    design = RHDL::SpecFixtures::InitializedRam
    mlir = design.to_mlir_hierarchy
    result = RHDL::Codegen::CIRCT::Raise.to_sources(mlir, strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    expect(result.sources.values.first).to include("initial: #{(2032..2047).to_a.reverse}")
  end

  def simulate_memory_verilog(dut, bench)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'mem.sv'), "#{dut}\n#{bench}")
      log, status = Open3.capture2e('iverilog', '-g2012', '-o', 'mem.vvp', 'mem.sv', chdir: dir)
      expect(status).to be_success, log
      log, status = Open3.capture2e('vvp', 'mem.vvp', chdir: dir)
      expect(status).to be_success, log
    end
  end

  it 'addresses initialized ROM words in firtool output with Icarus' do
    skip 'Icarus Verilog is required' unless HdlToolchain.iverilog_available?

    dut = RHDL::SpecFixtures::SynthRom.to_verilog_hierarchy(top_name: 'rom')
    simulate_memory_verilog(dut, <<~SV)
      module bench;
        reg [1:0] addr;
        wire [7:0] q;
        rom dut(.*);
        initial begin
          addr = 0; #1 if (q !== 1) $fatal(1, "Incorrect first word");
          addr = 2; #1 if (q !== 254) $fatal(1, "Incorrect high bit");
          addr = 3; #1 if (q !== 4) $fatal(1, "Incorrect last word");
        end
      endmodule
    SV
  end

  it 'emits a shared FIRRTL expression once and keeps two independent ROM addresses' do
    skip 'Icarus Verilog is required' unless HdlToolchain.iverilog_available?

    chain = (1..12).map { |i| "%v#{i} = comb.or %v#{i - 1}, %v#{i - 1} : i8" }
    design = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @lookup(in %a: i2, in %b: i2, in %sel: i1, out q: i8) {
        %packed = hw.constant 0x04030201 : i32
        %rom = hw.bitcast %packed : (i32) -> !hw.array<4xi8>
        %ra = hw.array_get %rom[%a] : !hw.array<4xi8>, i2
        %rb = hw.array_get %rom[%b] : !hw.array<4xi8>, i2
        %v0 = comb.mux %sel, %ra, %rb : i8
        #{chain.join("\n")}
        hw.output %v12 : i8
      }
    MLIR
    firrtl = design.firrtl
    expect(firrtl.scan('wire _rom_').size).to eq(2)
    expect(firrtl.scan('or(').size).to eq(12)
    result = Dir.mktmpdir { |dir| CirctHelper.firtool_to_verilog(firrtl, base_dir: dir) }
    expect(result[:success]).to be(true), result[:error]
    simulate_memory_verilog(result[:verilog], <<~SV)
      module bench;
        reg [1:0] a, b;
        reg sel;
        wire [7:0] q;
        lookup dut(.*);
        integer i;
        initial for (i = 0; i < 32; i = i + 1) begin
          {sel, a, b} = i[4:0];
          #1 if (q !== (sel ? a : b) + 1) $fatal(1, "Wrong ROM word");
        end
      endmodule
    SV
  end

  it 'unpacks signed and wide memory images at the exact element boundaries' do
    [[4, 129, (3 << 128) | 1, [(1 << 128) | 1, 1, 0, 0]],
     [3, 5, -2, [30, 31, 31]], [3, 5, 0x7ffe, [30, 31, 31]]].each do |depth, width, bits, expected|
      mlir = <<~MLIR
        hw.module @rom(in %addr: i2, out q: i#{width}) {
          %packed = hw.constant #{bits} : i#{width * depth}
          %rom = hw.bitcast %packed : (i#{width * depth}) -> !hw.array<#{depth}xi#{width}>
          %word = hw.array_get %rom[%addr] : !hw.array<#{depth}xi#{width}>, i2
          hw.output %word : i#{width}
        }
      MLIR
      expect(RHDL::Codegen::CIRCT::Design.from_mlir(mlir).flat.memories.first.initial_data).to eq(expected)
    end
  end

  it 'imports an integer bitcast into an array without dropping high ROM words' do
    mlir = <<~MLIR
      hw.module @image(in %a: i4, out q: i11) {
        %packed = hw.constant 0xffe00000000000000000000000000000000000000005 : i176
        %rom = hw.bitcast %packed : (i176) -> !hw.array<16xi11>
        %word = hw.array_get %rom[%a] : !hw.array<16xi11>, i4
        hw.output %word : i11
      }
    MLIR
    design = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
    [mlir, design.runtime_json].each do |payload|
      sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: :interpreter)
      [5, *Array.new(14, 0), 2047].each_with_index do |word, address|
        sim.poke('a', address)
        sim.evaluate
        expect(sim.peek('q')).to eq(word)
      end
    ensure
      sim&.close
    end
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
    simulate_memory_verilog(dut, bench)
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
  it 'keeps low element numbering across array concatenation, slices, packing and fresh Ruby' do
    text = <<~MLIR
      hw.module @Window(in %index: i2, in %a: i8, in %b: i8, in %c: i8, in %d: i8, out y: i16) {
        %hi = hw.array_create %a, %b : i8
        %lo = hw.array_create %c, %d : i8
        %all = "hw.array_concat"(%hi, %lo) : (!hw.array<2xi8>, !hw.array<2xi8>) -> !hw.array<4xi8>
        %pair = hw.array_slice %all[%index] : (!hw.array<4xi8>) -> !hw.array<2xi8>
        %bits = hw.bitcast %pair : (!hw.array<2xi8>) -> i16
        hw.output %bits : i16
      }
    MLIR
    design = RHDL::Codegen::CIRCT::Design.from_mlir(text)
    raised = RHDL::Codegen.raise_circt_components(design, strict: true)
    expect(raised).to be_success
    [design, raised.components.fetch('Window').to_circt_design(fresh: true)].each do |unit|
      RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
        sim.poke(:a, 1).poke(:b, 2).poke(:c, 3).poke(:d, 4)
        [0x0304, 0x0203, 0x0102].each_with_index do |expected, i|
          sim.poke(:index, i).evaluate.expect(:y, expected)
        end
      end
    end
  end

end
