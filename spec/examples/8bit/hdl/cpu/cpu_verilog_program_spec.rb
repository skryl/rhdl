# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'HDL CPU Verilog Program Execution', :slow do
  before do
    skip "Icarus Verilog not installed" unless HdlToolchain.iverilog_available?
  end

  # Test helper to run a program in both Ruby simulation and Verilog simulation
  def run_program_comparison(name:, program:, initial_memory: {}, expected_memory:, expected_acc: nil, max_cycles: 100)
    base_dir = File.join("tmp/hdl_cpu_test", name)
    FileUtils.mkdir_p(base_dir)

    # Run Ruby simulation first
    cpu = RHDL::HDL::CPU::Harness.new(name: "ruby_cpu")
    cpu.load_program(program)
    initial_memory.each { |addr, val| cpu.write_memory(addr, val) }
    cpu.reset
    ruby_cycles = cpu.run(max_cycles)

    ruby_results = {
      acc: cpu.acc_value,
      pc: cpu.pc_value,
      halted: cpu.halted,
      memory: expected_memory.keys.to_h { |addr| [addr, cpu.read_memory(addr)] }
    }

    # Generate Verilog files
    write_verilog_modules(base_dir)
    write_cpu_testbench(base_dir, program: program, initial_memory: initial_memory,
                        check_addrs: expected_memory.keys, max_cycles: max_cycles)

    # Compile and run Verilog simulation
    result = compile_and_run_verilog(base_dir)
    expect(result[:success]).to be(true), "Verilog simulation failed: #{result[:error]}"

    # Parse Verilog results
    verilog_results = parse_verilog_output(result[:stdout], expected_memory.keys)

    expect(ruby_results[:halted]).to be_truthy, "Ruby CPU did not halt"
    expect(verilog_results[:halted]).to eq(1), "Verilog CPU did not halt"
    expect(verilog_results[:pc]).to eq(ruby_results[:pc])
    expect(verilog_results[:acc]).to eq(ruby_results[:acc])
    expect(verilog_results[:acc]).to eq(expected_acc) if expected_acc
    expect(ruby_results[:memory]).to eq(expected_memory)
    expect(verilog_results[:memory]).to eq(expected_memory)

    { ruby: ruby_results, verilog: verilog_results, ruby_cycles: ruby_cycles }
  end

  def write_verilog_modules(base_dir)
    # CPU.to_verilog is hierarchical and already contains submodule definitions.
    File.write(File.join(base_dir, 'cpu.v'), RHDL::HDL::CPU::CPU.to_verilog)
  end

  def write_cpu_testbench(base_dir, program:, initial_memory:, check_addrs:, max_cycles:)
    program_init = program.each_with_index.map do |byte, i|
      "    mem[#{i}] = 8'h#{byte.to_s(16).rjust(2, '0')};"
    end.join("\n")

    mem_init = initial_memory.map do |addr, val|
      "    mem[#{addr}] = 8'h#{val.to_s(16).rjust(2, '0')};"
    end.join("\n")

    mem_checks = check_addrs.map do |addr|
      "    $display(\"MEM #{addr} %d\", mem[#{addr}]);"
    end.join("\n")

    testbench = <<~VERILOG
      `timescale 1ns/1ps

      module tb;
        reg clk;
        reg rst;
        wire [7:0] mem_data_in;

        wire [7:0] mem_data_out;
        wire [15:0] mem_addr;
        wire mem_write_en;
        wire mem_read_en;
        wire [15:0] pc_out;
        wire [7:0] acc_out;
        wire [7:0] sp_out;
        wire halted;
        wire [7:0] state_out;
        wire zero_flag_out;

        reg [7:0] mem [0:65535];
        integer i;
        integer cycle_count;

        cpu_cpu cpu (
          .clk(clk),
          .rst(rst),
          .mem_data_in(mem_data_in),
          .mem_data_out(mem_data_out),
          .mem_addr(mem_addr),
          .mem_write_en(mem_write_en),
          .mem_read_en(mem_read_en),
          .pc_out(pc_out),
          .acc_out(acc_out),
          .sp_out(sp_out),
          .halted(halted),
          .state_out(state_out),
          .zero_flag_out(zero_flag_out)
        );

        initial begin
          clk = 0;
        end
        always #5 clk = ~clk;

        initial begin
          for (i = 0; i < 65536; i = i + 1) begin
            mem[i] = 8'h00;
          end

      #{program_init}

      #{mem_init}
        end

        assign mem_data_in = mem[mem_addr];

        always @(posedge clk) begin
          if (mem_write_en) begin
            mem[mem_addr] <= mem_data_out;
          end
        end

        task print_results;
          begin
            $display("HALTED %d", halted);
            $display("ACC %d", acc_out);
            $display("PC %d", pc_out);
            $display("CYCLES %d", cycle_count);
      #{mem_checks}
          end
        endtask

        initial begin
          rst = 1;
          cycle_count = 0;

          // Hold reset for a couple of edges so sequential state initializes.
          repeat (2) @(negedge clk);
          rst = 0;

          while ((halted !== 1'b1) && cycle_count < #{max_cycles}) begin
            @(negedge clk);
            cycle_count = cycle_count + 1;
          end

          print_results();
          $finish;
        end
      endmodule
    VERILOG

    File.write(File.join(base_dir, "tb.v"), testbench)
  end

  def compile_and_run_verilog(base_dir)
    verilog_files = %w[cpu.v tb.v]

    compile_cmd = ["iverilog", "-g2012", "-o", "sim.out"] + verilog_files
    compile_result = run_command(compile_cmd, base_dir)
    return { success: false, error: "Compilation failed: #{compile_result[:stderr]}\n#{compile_result[:stdout]}" } unless compile_result[:success]

    run_result = run_command(["vvp", "sim.out"], base_dir)
    return { success: false, error: "Simulation failed: #{run_result[:stderr]}" } unless run_result[:success]

    { success: true, stdout: run_result[:stdout] }
  end

  def run_command(cmd, base_dir)
    stdout_path = File.join(base_dir, ".cmd_stdout.log")
    stderr_path = File.join(base_dir, ".cmd_stderr.log")

    success = system(*cmd, chdir: base_dir, out: stdout_path, err: stderr_path)
    {
      success: success && $?.success?,
      stdout: File.exist?(stdout_path) ? File.read(stdout_path) : '',
      stderr: File.exist?(stderr_path) ? File.read(stderr_path) : ''
    }
  end

  def parse_verilog_output(output, check_addrs)
    result = { memory: {} }

    output.each_line do |line|
      case line
      when /HALTED\s+(\d+)/
        result[:halted] = $1.to_i
      when /ACC\s+(\d+)/
        result[:acc] = $1.to_i
      when /PC\s+(\d+)/
        result[:pc] = $1.to_i
      when /CYCLES\s+(\d+)/
        result[:cycles] = $1.to_i
      when /MEM\s+(\d+)\s+(\d+)/
        result[:memory][$1.to_i] = $2.to_i
      end
    end

    result
  end

  describe 'Simple arithmetic program' do
    it 'computes 3 + 5 and stores result' do
      # LDI 3, STA 10, LDI 5, ADD 10, STA 11, HLT
      program = [
        0xA0, 0x03,  # LDI 3
        0x2A,        # STA 10
        0xA0, 0x05,  # LDI 5
        0x3A,        # ADD 10
        0x2B,        # STA 11
        0xF0         # HLT
      ]

      result = run_program_comparison(
        name: 'simple_add',
        program: program,
        expected_memory: { 10 => 3, 11 => 8 },
        max_cycles: 50
      )

      expect(result[:verilog][:acc]).to eq(8)
    end
  end

  describe 'Loop countdown program' do
    it 'counts down from 3 to 0' do
      # LDI 3, STA 15, SUB 14, JNZ 2, HLT
      # mem[14] = 1 (decrement value)
      program = [
        0xA0, 0x03,  # 0: LDI 3
        0x2F,        # 2: STA 15
        0x4E,        # 3: SUB 14
        0x92,        # 4: JNZ 2
        0xF0         # 5: HLT
      ]

      result = run_program_comparison(
        name: 'loop_countdown',
        program: program,
        initial_memory: { 14 => 1 },
        expected_memory: { 14 => 1, 15 => 1 },  # mem[15]=1 is last stored value before ACC becomes 0
        max_cycles: 50
      )

      expect(result[:verilog][:acc]).to eq(0)
    end
  end

  describe 'Fibonacci sequence program' do
    it 'computes first 6 Fibonacci numbers' do
      # Skip over the nibble-addressed scratch byte and the result array.
      program = [0xF9, 0x00, 0x20].fill(0, 3...32) # JMP_LONG 32
      program.concat([0xA0, 1, 0x21, 16, 0x21, 17]) # F(0) = F(1) = 1
      4.times do |i|
        program.concat([
          0x2F,             # STA 15, save F(i+1)
          0x11, 16 + i,     # LDA F(i)
          0x3F,             # ADD 15
          0x21, 18 + i      # STA F(i+2)
        ])
      end
      program << 0xF0

      result = run_program_comparison(
        name: 'fibonacci',
        program: program,
        expected_memory: {
          16 => 1,  # F(0)
          17 => 1,  # F(1)
          18 => 2,  # F(2)
          19 => 3,  # F(3)
          20 => 5,  # F(4)
          21 => 8   # F(5)
        },
        max_cycles: 100
      )

      expect(result[:verilog][:acc]).to eq(8)
    end
  end

  describe 'Multiplication program' do
    it 'multiplies 6 * 7 using repeated addition' do
      # Data at 10..13 must not overwrite the loop in this unified memory.
      program = [
        0x1B, 0x3A, 0x2B, # result += multiplier
        0x1C, 0x4D, 0x2C, # counter -= 1
        0x90,             # JNZ 0
        0x1B, 0xF0        # LDA result, HLT
      ]

      result = run_program_comparison(
        name: 'multiply',
        initial_memory: { 10 => 7, 11 => 0, 12 => 6, 13 => 1 },
        program: program,
        expected_memory: { 10 => 7, 11 => 42, 12 => 0, 13 => 1 },
        expected_acc: 42,
        max_cycles: 200
      )

      expect(result[:verilog][:acc]).to eq(42)
    end
  end

  describe 'Factorial program' do
    it 'computes 5! = 120' do
      program = [
        0xA0, 1,          # LDI 1
        0xF1, 0x20,       # MUL 2
        0xF1, 0x21,       # MUL 3
        0xF1, 0x22,       # MUL 4
        0xF1, 0x23,       # MUL 5
        0x2E, 0xF0        # STA 14, HLT
      ]

      result = run_program_comparison(
        name: 'factorial',
        initial_memory: { 0x20 => 2, 0x21 => 3, 0x22 => 4, 0x23 => 5 },
        program: program,
        expected_memory: { 14 => 120 },
        expected_acc: 120,
        max_cycles: 50
      )

      expect(result[:verilog][:acc]).to eq(120)
    end
  end

  describe 'Division program' do
    it 'computes 100 / 7 = 14' do
      program = [
        0xA0, 0x07,  # 0: LDI 7
        0x2A,        # 2: STA 10
        0xA0, 0x64,  # 3: LDI 100
        0xEA,        # 5: DIV 10 (100 / 7 = 14)
        0x2B,        # 6: STA 11
        0xF0         # 7: HLT
      ]

      result = run_program_comparison(
        name: 'division',
        program: program,
        expected_memory: { 10 => 7, 11 => 14 },
        max_cycles: 25
      )

      expect(result[:verilog][:acc]).to eq(14)
    end
  end

  describe 'Bitwise operations program' do
    it 'performs AND, OR, XOR, NOT operations' do
      # Use a separate code region so that STA 10..15 cannot modify operands.
      program = [0xF9, 0, 0x10].fill(0, 3...16)
      program.concat([
        0x1A, 0x5B, 0x2C, # AND
        0x1A, 0x6B, 0x2D, # OR
        0x1A, 0x7B, 0x2E, # XOR
        0x1A, 0xF2, 0x2F, # NOT
        0xF0
      ])

      result = run_program_comparison(
        name: 'bitwise',
        initial_memory: { 10 => 0xAA, 11 => 0x0F },
        program: program,
        expected_memory: {
          10 => 0xAA,
          11 => 0x0F,
          12 => 0x0A,  # AND result
          13 => 0xAF,  # OR result
          14 => 0xA5,  # XOR result
          15 => 0x55   # NOT result
        },
        max_cycles: 60
      )

      expect(result[:verilog][:acc]).to eq(0x55)
    end
  end

  describe 'Conditional branching program' do
    it 'correctly handles JZ and JNZ branches' do
      program = [
        0xA0, 0x00, 0x84, 0xF0, # 0: JZ 4, halt early on failure
        0xA0, 0x11, 0x2A,       # 4: STA 10
        0x9C, 0xF0,             # 7: JNZ 12, halt early on failure
        0, 0, 0,                # 9: gap for data
        0xA0, 0x33, 0x2B, 0xF0  # 12: STA 11, HLT
      ]

      result = run_program_comparison(
        name: 'branching',
        program: program,
        expected_memory: { 10 => 0x11, 11 => 0x33 },
        expected_acc: 0x33,
        max_cycles: 40
      )
    end
  end

  describe 'CALL and RET program' do
    it 'correctly handles subroutine calls' do
      # Main: call subroutine that doubles ACC, return and store
      program = [
        # Main
        0xA0, 0x15,  # 0: LDI 21
        0x2A,        # 2: STA 10 (setup for doubling)
        0xC8,        # 3: CALL 8 (call double subroutine)
        0x2B,        # 4: STA 11 (store result = 42)
        0xF0,        # 5: HLT

        0x00,        # 6: NOP (padding)
        0x00,        # 7: NOP (padding)

        # Subroutine at addr 8: double ACC
        0x3A,        # 8: ADD 10 (double it)
        0xD0         # 9: RET before the data at address 10
      ]

      result = run_program_comparison(
        name: 'subroutine',
        program: program,
        expected_memory: { 10 => 21, 11 => 42 },
        expected_acc: 42,
        max_cycles: 30
      )

      expect(result[:verilog][:acc]).to eq(42)
    end
  end

  describe 'Compare instruction program' do
    it 'correctly compares values and sets zero flag' do
      program = [
        0xA0, 42, 0xF3, 0x20,  # 0: compare 42 with 42
        0x86, 0xF0,            # 4: JZ 6
        0xA0, 1, 0xF3, 0x20,   # 6: compare 1 with 42
        0x9C, 0xF0,            # 10: JNZ 12
        0x21, 0x21, 0xF0       # 12: store preserved ACC, HLT
      ]

      result = run_program_comparison(
        name: 'compare',
        program: program,
        initial_memory: { 0x20 => 42 },
        expected_memory: { 0x20 => 42, 0x21 => 1 },
        expected_acc: 1,
        max_cycles: 40
      )
      expect(result[:verilog][:memory][0x21]).to eq(1)
    end
  end
end
