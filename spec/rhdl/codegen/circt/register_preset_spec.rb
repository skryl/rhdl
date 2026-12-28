# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'CIRCT register presets' do
  # The hardware reset is deliberately different from the power-on value.
  let(:mlir) do
    <<~MLIR
      hw.module @startup(in %clk : i1, in %rst : i1, in %data : i8, out y : i8) {
        %clock = seq.to_clock %clk
        %clear = hw.constant 3 : i8
        %state = seq.firreg %data clock %clock reset async %rst, %clear preset 0xA5 : i8
        hw.output %state : i8
      }
    MLIR
  end

  def trace(payload, backend)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
    sim.evaluate
    values = [sim.peek('y')]
    [0, 1, 0].each do |rst|
      sim.poke('rst', rst)
      sim.poke('data', 17)
      sim.poke('clk', 0)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      values << sim.peek('y')
    end
    sim.reset
    sim.evaluate
    values << sim.peek('y')
  ensure
    sim&.close
  end

  let(:raised) do
    result = RHDL::Codegen.raise_circt_components(mlir, namespace: Module.new, top: 'startup', strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    result.components.fetch('startup')
  end

  %i[interpreter jit compiler].each do |backend|
    it "preserves power-on and logical reset values through MLIR, JSON and the raised DSL on #{backend}" do
      design = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
      fresh = raised.to_circt_design(fresh: true)
      expect(fresh.mlir).to match(/seq\.firreg .*preset 0x[aA]5/)
      [mlir, design.runtime_json, fresh.mlir, fresh.runtime_json].each do |payload|
        expect(trace(payload, backend)).to eq([165, 17, 3, 17, 165])
      end
    end
  end

  %i[arcilator verilator].each do |backend|
    it "applies the initial value once and preserves a separate asynchronous reset on #{backend}", timeout: 90 do
      unit = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
      RHDL::Sim::Session.open(unit, backend: backend) do |sim|
        sim.poke(:clk, 0).poke(:rst, 0).poke(:data, 17).evaluate.expect(:y, 165)
        sim.step(:clk).expect(:y, 17)
        sim.poke(:rst, 1).evaluate.expect(:y, 3)
        sim.poke(:rst, 0).evaluate.expect(:y, 3)
        sim.poke(:data, 6).step(:clk).expect(:y, 6)
      end
    end

    it "initializes packed storage and keeps array reset and capture distinct on #{backend}", timeout: 90 do
      unit = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
        hw.module @bank(in %clk : i1, in %rst : i1, in %d : i16, out q : i16, out r : i16) {
          %clock = seq.to_clock %clk
          %words = hw.bitcast %d : (i16) -> !hw.array<2xi8>
          %data = seq.firreg %words clock %clock preset 41986 : !hw.array<2xi8>
          %copy = seq.firreg %data clock %clock reset sync %rst, %words preset 31685 : !hw.array<2xi8>
          %q = hw.bitcast %data : (!hw.array<2xi8>) -> i16
          %r = hw.bitcast %copy : (!hw.array<2xi8>) -> i16
          hw.output %q, %r : i16, i16
        }
      MLIR
      RHDL::Sim::Session.open(unit, backend: backend) do |sim|
        sim.poke(:clk, 0).poke(:rst, 0).poke(:d, 5).evaluate.expect(:q, 41986).expect(:r, 31685)
        sim.step(:clk).expect(:q, 5).expect(:r, 41986)
        sim.poke(:d, 0xABCD).poke(:rst, 1).step(:clk).expect(:q, 0xABCD).expect(:r, 0xABCD)
        sim.poke(:d, 12).poke(:rst, 0).step(:clk).expect(:q, 12).expect(:r, 0xABCD)
      end
    end
  end

  def capture_trace(payload, active_low)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: :interpreter)
    [[1, 0, 2], [0, 1, 17], [0, 0, 42], [1, 1, 37]].map do |reset, enable, data|
      sim.poke('clk', 0)
      sim.poke('rst', active_low ? 1 - reset : reset)
      sim.poke('en', enable)
      sim.poke('data', data)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      sim.peek('q')
    end
  ensure
    sim&.close
  end

  [false, true].each do |active_low|
    it "keeps one data mux and one active-#{active_low ? 'low' : 'high'} reset through repeated fresh builds" do
      reset = active_low ? '%inverted' : '%rst'
      source = <<~MLIR
        hw.module @capture(in %clk: i1, in %rst: i1, in %en: i1, in %data: i8, out q: i8) {
          %clock = seq.to_clock %clk
          %one = hw.constant true
          %inverted = comb.xor %rst, %one : i1
          %clear = hw.constant -1 : i8
          %next = comb.mux %en, %data, %state : i8
          %state = seq.firreg %next clock %clock reset async #{reset}, %clear : i8
          hw.output %state : i8
        }
      MLIR

      2.times do
        result = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, top: 'capture', strict: true)
        expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
        source = result.components.fetch('capture').to_circt_design(fresh: true).mlir
        expect(source.scan('reset async').size).to eq(1)
        expect(source.scan('comb.mux').size).to eq(1)
        expect(source).to include('comb.mux %en,')
        design = RHDL::Codegen::CIRCT::Design.from_mlir(source)
        process = design.top.processes.fetch(0)
        expect(process.reset_active_low).to eq(active_low)
        expect(process.reset_values.values.first & 0xff).to eq(255)
        [source, design.runtime_json].each do |payload|
          expect(capture_trace(payload, active_low)).to eq([255, 17, 17, 255])
        end
      end
    end
  end

  it 'restores all words of a wide preset on the native engines' do
    preset = (1 << 256) | (1 << 163) | (1 << 76) | 42
    wide = <<~MLIR
      hw.module @wide(in %clk : i1, in %data : i257, out y : i257) {
        %clock = seq.to_clock %clk
        %state = seq.firreg %data clock %clock preset 0x#{preset.to_s(16)} : i257
        hw.output %state : i257
      }
    MLIR
    design = RHDL::Codegen::CIRCT::Design.from_mlir(wide)
    %i[interpreter jit compiler].product([wide, design.runtime_json]).each do |backend, payload|
      sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
      sim.evaluate
      expect(sim.peek('y')).to eq(preset)
      sim.poke('data', 7)
      sim.poke('clk', 0)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      expect(sim.peek('y')).to eq(7)
      sim.reset
      sim.evaluate
      expect(sim.peek('y')).to eq(preset)
    ensure
      sim&.close
    end
  end

  it 'exposes the same power-on and reset values in pure Ruby' do
    chip = raised.new('chip')
    chip.propagate
    expect(chip.get_output(:y)).to eq(165)
    chip.set_input(:rst, 1)
    chip.propagate
    expect(chip.get_output(:y)).to eq(3)
  end

  it 'distinguishes power-on and logical reset in a gate netlist' do
    ir = RHDL::Codegen::Netlist::Lower.from_components([raised.new('chip')])
    sim = RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: :interpreter, lanes: 1)
    sim.evaluate
    read = -> { sim.peek('chip.y').each_with_index.sum { |bit, i| bit << i } }
    expect(read.call).to eq(165)
    sim.poke('chip.rst', 1)
    sim.tick
    expect(read.call).to eq(3)
    sim.reset
    sim.evaluate
    expect(read.call).to eq(165)
  ensure
    sim&.close
  end

  def compile_verilog(source)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'source.v')
      File.write(path, source)
      RHDL::Codegen::CIRCT::Compiler.new.compile(path, frontend: :verilog, top: 'chip')
    ensure
      expect(File.read(path)).to eq(source)
    end
  end

  def check_startup_and_shift(unit, output)
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      sim.poke(:clk, 0).poke(:d, 0).evaluate.expect(output, 1).expect(:n, 10)
      sim.step(:clk).expect(output, 0).expect(:n, 4)
      sim.poke(:d, 1).step(:clk).expect(output, 1).expect(:n, 9)
    end
  end

  it 'keeps grouped constant initializers after importing firtool-style Verilog again' do
    source = <<~VERILOG
      module chip(input clk, input d, output q, output [3:0] n);
        reg state;
        reg [3:0] word;
        assign q = state;
        assign n = word;
        always @(posedge clk) begin
          state <= d;
          word <= {word[2:0], d};
        end
        initial begin
          state = 1'h1;
          word = 4'hA;
        end
      endmodule
    VERILOG
    unit = compile_verilog(source)
    expect(unit.top.regs.to_h { |reg| [reg.name, reg.initial_value] }).to include('state' => 1, 'word' => 10)
    check_startup_and_shift(unit, :q)
  end

  it 'rejects a delayed initial procedure instead of silently converting it into a constant preset' do
    source = <<~VERILOG
      module chip(input clk, input d, output reg y);
        always @(posedge clk) y <= d;
        initial begin y = 0; #5 y = 1; end
      endmodule
    VERILOG
    expect { compile_verilog(source) }.to raise_error(ArgumentError, /delay|timing|LLHD|process|unsupported/i)
  end

  it 'keeps clocked Verilog outputs live with separate and declarative initializers' do
    source = <<~VERILOG
      module chip(input clk, input d, output y, output [3:0] n);
        reg q;
        reg [3:0] word = 4'b1010;
        assign y = q;
        assign n = word;
        always @(posedge clk) q <= d;
        always @(posedge clk) word <= {word[2:0], d};
        initial
          q = 1'b1;
      endmodule
    VERILOG
    unit = compile_verilog(source)
    expect(unit.top.regs.to_h { |reg| [reg.name, reg.initial_value] }).to include('q' => 1, 'word' => 10)
    check_startup_and_shift(unit, :y)
  end

  it 'keeps a clocked value live through an initialized combinational alias' do
    unit = compile_verilog(<<~VERILOG)
      module chip(input clk, input d, output reg y);
        reg state = 1'b1;
        always @(posedge clk) state <= d;
        always @* y = state;
        initial y = 1'b1;
      endmodule
    VERILOG
    expect(unit.mlir).not_to include('rhdl.initial')
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      sim.poke(:clk, 0).poke(:d, 0).evaluate.expect(:y, 1)
      sim.step(:clk).expect(:y, 0)
      sim.poke(:d, 1).step(:clk).expect(:y, 1)
    end
  end

  it 'distinguishes an explicit zero from an uninitialized register on the same clock' do
    unit = compile_verilog(<<~VERILOG)
      module chip(input clk, input [7:0] d, output [7:0] y, output [7:0] n);
        reg [7:0] ctrl = 8'h00;
        reg [7:0] ordinary;
        always @(posedge clk) begin
          ctrl <= d;
          ordinary <= d;
        end
        assign y = ctrl;
        assign n = ordinary;
      endmodule
    VERILOG
    presets = unit.top.regs.to_h { |reg| [reg.name, reg.initial_value] }
    expect(presets).to include('ctrl' => 0, 'ordinary' => nil)
  end

  it 'rejects conflicting initial blocks on the same variable' do
    expect do
      compile_verilog(<<~VERILOG)
        module chip(input clk, input d, output reg y);
          always @(posedge clk) y <= d;
          initial y = 1'b0;
          initial y = 1'b1;
        endmodule
      VERILOG
    end.to raise_error(ArgumentError, /conflicting.*initial|multiple drivers/i)
  end

  it 'keeps the power-on value on both halves of a dual-edge sample' do
    unit = compile_verilog(<<~VERILOG)
      module chip(input clk, input d, output reg q);
        initial q = 1'b1;
        always @(clk) q = d;
      endmodule
    VERILOG
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      sim.poke(:d, 0).poke(:clk, 0).evaluate.expect(:q, 1)
      sim.poke(:clk, 1).commit.expect(:q, 0)
      sim.poke(:d, 1).evaluate.expect(:q, 0)
      sim.poke(:clk, 0).commit.expect(:q, 1)
    end
  end

  it 'applies a declaration value until a constant synchronous reset is sampled' do
    unit = compile_verilog(<<~VERILOG)
      module chip(input clk, input [7:0] d, output [7:0] y);
        reg [7:0] ctrl = 8'h00;
        wire reset = 1'b1;
        always @(posedge clk) begin
          if (reset) ctrl <= 8'ha2;
          else ctrl <= d;
        end
        assign y = ctrl;
      endmodule
    VERILOG
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      sim.poke(:clk, 0).poke(:d, 22).evaluate.expect(:y, 0)
      sim.step(:clk).expect(:y, 0xa2)
    end
  end

  it 'uses the last blocking assignment within a single initial block' do
    unit = compile_verilog(<<~VERILOG)
      module chip(input clk, input d, output reg y);
        always @(posedge clk) y <= d;
        initial begin
          y = 1'b0;
          y = 1'b1;
        end
      endmodule
    VERILOG
    RHDL::Sim::Session.open(unit, backend: :interpreter) do |sim|
      sim.poke(:clk, 0).poke(:d, 0).evaluate.expect(:y, 1)
      sim.step(:clk).expect(:y, 0)
    end
  end

  it 'reports original include locations if a transformed import fails' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'child.v'), <<~VERILOG)
        module child(input clk, output reg y);
          initial y = 1'b1;
          always @(posedge clk) y <= missing;
        endmodule
      VERILOG
      path = File.join(dir, 'source.v')
      File.write(path, "`include \"#{dir}/child.v\"\n")
      result = RHDL::Codegen::CIRCT::Tooling.verilog_to_circt_mlir(
        verilog_path: path, out_path: File.join(dir, 'design.mlir')
      )
      expect(result[:success]).to be(false)
      expect(result[:stderr]).to match(/child\.v:3:\d+: error: .*missing/)
    end
  end
end
