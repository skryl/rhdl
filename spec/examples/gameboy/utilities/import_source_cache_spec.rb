# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'stringio'
require_relative '../../../../examples/gameboy/utilities/cli'
require_relative '../../../../examples/gameboy/utilities/runners/verilator_runner'
require_relative '../../../../examples/gameboy/utilities/runners/arcilator_runner'

RSpec.describe 'Game Boy imported source selection and caching' do
  around do |example|
    Dir.mktmpdir('gameboy_source_cache') do |dir|
      @dir = dir
      example.run
    end
  end

  before do
    root = File.join(@dir, '.mixed_import')
    Dir.mkdir(root)
    @staged = File.join(root, 'pure_verilog_entry.v')
    @normalized = File.join(root, 'gb.normalized.v')
    @core = File.join(root, 'gb.core.mlir')
    @video = File.join(root, 'video.sv')
    @clock = File.join(root, 'speedcontrol.v')
    top = File.join(root, 'gb.v')
    File.write(top, 'module gb(input isGBC, isSGB, boot_rom_do, output boot_rom_addr); endmodule')
    File.write(@normalized, File.read(top).sub('endmodule', 'localparam COLOR = 0; endmodule'))
    File.write(@staged, [top, @video, @clock].map { |path| %(`include "#{path}"\n) }.join)
    File.write(@video, <<~SYSTEMVERILOG)
      `ifdef EXTRA_VIDEO
      `include "extra_video.svh"
      `endif
      module video; localparam COLOR = 0; endmodule
    SYSTEMVERILOG
    File.write(@clock, 'module speedcontrol; localparam RATE = 0; endmodule')
    File.write(@core, 'hw.module @gb() { hw.output }')
    File.write(File.join(@dir, 'import_report.json'), JSON.generate(
      mixed_import: { pure_verilog_entry_path: @staged, normalized_verilog_path: @normalized,
                      top_file: top, core_mlir_path: @core },
      components: [{ module_name: 'speedcontrol', staged_verilog_path: @clock }],
      import_wrapper: { class_name: 'Gameboy', module_name: 'gameboy' }
    ))
  end

  # Exercise CLI routing through the real runner. Stop before building native code.
  def cli(mode, *flags)
    @error = StringIO.new
    catch(:cache_key) do
      RHDL::Examples::GameBoy::CLI.run(
        ['--mode', mode, '--source', @dir, '--pop', '--headless', *flags], err: @error
      )
    end
  end

  def key(mode, *flags)
    result = cli(mode, *flags)
    expect(@error.string).to be_empty
    expect(result).to be_a(String)
    result
  end

  def edit(path, old, replacement)
    stamp = File.mtime(path)
    File.write(path, File.read(path).sub(old, replacement))
    File.utime(stamp, stamp, path)
  end

  it 'keeps saved-core support for direct Arcilator callers' do
    runner = RHDL::Examples::GameBoy::ArcilatorRunner
    allow_any_instance_of(runner).to receive(:check_tools_available!) do |instance|
      throw :source, instance.send(:source_kind)
    end

    expect(catch(:source) { runner.new(hdl_dir: @dir, use_core_mlir: true) }).to eq(:core_mlir)
    File.delete(@staged)
    expect(catch(:source) { runner.new(hdl_dir: @dir) }).to eq(:core_mlir)
  end

  { 'verilog' => [RHDL::Examples::GameBoy::VerilogRunner, :check_verilator_available!],
    'circt' => [RHDL::Examples::GameBoy::ArcilatorRunner, :check_tools_available!] }.each do |mode, (runner, check)|
    context "with --mode #{mode}" do
      before do
        allow_any_instance_of(runner).to receive(check) do |instance|
          throw :cache_key, instance.send(:build_artifact_stem)
        end
      end

      it 'tracks only the selected HDL and its includes even when timestamps and sizes stay unchanged' do
        staged = key(mode)
        normalized = key(mode, '--use-normalized-source')
        expect(staged).to eq(key(mode, '--use-staged-source'))
        expect(normalized).not_to eq(staged)
        edit(@video, 'COLOR = 0', 'COLOR = 1')
        expect(key(mode)).not_to eq(staged)
        expect(key(mode, '--use-normalized-source')).to eq(normalized)

        staged = key(mode)
        edit(@normalized, 'COLOR = 0', 'COLOR = 1')
        expect(key(mode, '--use-normalized-source')).not_to eq(normalized)
        expect(key(mode)).to eq(staged)

        normalized = key(mode, '--use-normalized-source')
        edit(@clock, 'RATE = 0', 'RATE = 1')
        expect(key(mode, '--use-normalized-source')).not_to eq(normalized)
        expect(key(mode)).not_to eq(staged)
      end

      it 'reports a missing selected Verilog source even when the saved core exists' do
        File.delete(@staged, @normalized)
        expect(cli(mode)).to eq(1)
        expect(@error.string).to include('staged')
        %w[staged normalized].each do |kind|
          expect(cli(mode, "--use-#{kind}-source")).to eq(1)
          expect(@error.string).to include(kind)
        end
      end
    end
  end
end
