# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'
require 'open3'

require_relative '../../../../examples/ao486/utilities/import/cpu_importer'

RSpec.describe 'AO486 shared memory primitive staging' do
  it 'forwards masked writes on narrow port A and preserves the full word on port B' do
    skip 'Icarus Verilog unavailable' unless HdlToolchain.iverilog_available?

    source = File.expand_path('../../../../examples/common/memories/altsyncram.v', __dir__)
    Dir.mktmpdir('ao486_asymmetric_ram') do |dir|
      File.write(File.join(dir, 'tb.sv'), <<~VERILOG)
        module tb;
          reg clk = 0;
          reg [1:0] mask;
          wire [15:0] a;
          wire [31:0] b;
          altsyncram #(.width_a(16), .width_b(32), .width_byteena_a(2),
                       .address_reg_b("UNREGISTERED")) dut (
            .clock0(clk), .clocken0(1'b1), .clocken2(1'b1), .clocken3(1'b1),
            .aclr0(1'b0), .addressstall_a(1'b0), .addressstall_b(1'b0),
            .address_a(8'd0), .address_b(8'd0), .data_a(16'h1234), .byteena_a(mask),
            .wren_a(1'b1), .rden_a(1'b1), .rden_b(1'b1), .q_a(a), .q_b(b)
          );
          initial begin
            dut.mem[0] = 32'hcafe_beef;
            mask = 2'b01;
            #1 $display("%h %h", a, b);
            clk = 1;
            #1 $display("%h %h", a, b);
            clk = 0;
            mask = 2'b10;
            #1 $display("%h %h", a, b);
            clk = 1;
            #1 $display("%h %h", a, b);
          end
        endmodule
      VERILOG
      log, status = Open3.capture2e('iverilog', '-g2012', '-s', 'tb', '-o', 'ram.vvp', source, 'tb.sv', chdir: dir)
      expect(status).to be_success, log
      log, status = Open3.capture2e('vvp', 'ram.vvp', chdir: dir)
      expect(status).to be_success, log
      expect(log.lines.map(&:strip)).to eq(['be34 cafebeef', 'be34 cafebe34', '1234 cafebe34', '1234 cafe1234'])
    end
  end

  it 'stages shared memories and does not stub altdpram or altsyncram' do
    Dir.mktmpdir('ao486_shared_memories_out') do |out_dir|
      Dir.mktmpdir('ao486_shared_memories_ws') do |workspace|
        importer = RHDL::Examples::AO486::Import::CpuImporter.new(
          output_dir: out_dir,
          workspace_dir: workspace,
          keep_workspace: true
        )

        diagnostics = []
        command_log = []
        prepared_source = importer.send(:prepare_import_source_tree, workspace, diagnostics: diagnostics, command_log: command_log)
        expect(prepared_source[:success]).to be(true), diagnostics.join("\n")

        prepared = importer.send(:prepare_workspace, workspace, strategy: :tree)

        expect(prepared[:stub_modules]).not_to include('altdpram')
        expect(prepared[:stub_modules]).not_to include('altsyncram')
        expect(prepared[:include_paths]).to include(File.join(workspace, 'tree', 'common', 'memories', 'altdpram.v'))
        expect(prepared[:include_paths]).to include(File.join(workspace, 'tree', 'common', 'memories', 'altsyncram.v'))
      end
    end
  end

  it 'imports altsyncram without duplicating sequential state names', timeout: 480 do
    # Reuse the same unpatched CPU import as the source-backed unit suite.
    result = AO486UnitSupport::RuntimeImportSession.current.import_result
    expect(result.success?).to be(true), Array(result.diagnostics).join("\n")

    mlir = File.read(result.normalized_core_mlir_path)
    memory = mlir[/hw\.module @altsyncram\b.*?^  }/m]
    expect(memory).not_to be_nil

    registers = memory.scan(/^\s*(%[A-Za-z0-9_$.]+) = seq\.firreg/).flatten
    expect(registers).not_to be_empty
    expect(registers).to eq(registers.uniq)
  end
end
