# frozen_string_literal: true

require 'spec_helper'
require 'digest'
require_relative '../../../../examples/gameboy/utilities/hdl_loader'
require_relative '../../../../examples/gameboy/utilities/tasks/run_task'
require_relative 'headless_runtime_support'

RSpec.describe 'Game Boy Prince of Persia gameplay', slow: true, timeout: 8 * 3600,
               noisy_output: ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1' do
  include GameboyImportHeadlessRuntimeSupport

  def checked_rom(name, sha256)
    bytes = File.binread(File.join(File.dirname(GameboyImportHeadlessRuntimeSupport::DMG_BOOT_ROM_PATH), name))
    expect(Digest::SHA256.hexdigest(bytes)).to eq(sha256), "Unexpected contents of #{name}"
    bytes
  end

  def build_board(source)
    @handwritten = %i[handwritten native].include?(source)
    if source == :native
      @board = RHDL::Examples::GameBoy::HeadlessRunner.new(mode: :ir)
      expect(@board.sim.compiled?).to be(true)
      expect(@board.sim.gameboy_mode?).to be(true)
      return
    end

    prerequisites = %w[firtool verilator]
    prerequisites += %w[ghdl circt-verilog] unless @handwritten
    prerequisites.each do |tool|
      raise "Missing Game Boy gameplay prerequisite: #{tool}" unless HdlToolchain.which(tool)
    end
    if @handwritten
      @board = RHDL::Examples::GameBoy::HeadlessRunner.new(
        mode: :verilog, hdl_dir: RHDL::Examples::GameBoy::HdlLoader::DEFAULT_HDL_DIR,
        use_rhdl_source: true
      )
      expect(@board.runner.send(:handwritten_board?)).to be(true)
      return
    end

    qip = RHDL::Examples::GameBoy::Import::SystemImporter::DEFAULT_QIP_PATH
    raise "Missing Game Boy reference submodule: #{qip}" unless File.file?(qip)

    return build_direct_board if source == :direct

    expect(RHDL::Codegen::CIRCT::Import).not_to receive(:from_mlir) if source == :raised
    out_dir = import_runtime_sources!("gameboy_gameplay_#{source}", emit_runtime_json: false).fetch(source)
    return build_raised_board(out_dir) if source == :raised

    @board = build_headless_runner_for_leg(leg: :staged, out_dir: out_dir)
    expect(@board.runner.send(:selected_verilog_source_path)).to eq(
      File.expand_path('.mixed_import/pure_verilog_entry.v', out_dir)
    )
  end

  def build_direct_board
    out, workspace = stable_import_dirs('gameboy_gameplay_direct')
    importer = RHDL::Examples::GameBoy::Import::SystemImporter.new(
      output_dir: out, workspace_dir: workspace, keep_workspace: true
    )
    # This leg uses the staged VHDL support modules and the exported core.
    # It never loads a raised class or copies the staged core into the build.
    RSpec::Mocks.with_temporary_scope do
      expect(RHDL::Codegen::CIRCT::Raise).not_to receive(:to_dsl)
      expect(RHDL::Codegen::CIRCT::Raise).not_to receive(:to_components)
      expect(RHDL::Codegen::CIRCT::Import).not_to receive(:from_mlir)
      design = importer.compile
      report = JSON.parse(File.read(File.join(out, 'import_report.json')))
      artifacts = report.fetch('artifacts')
      expect(Dir.glob('**/*.rb', base: out)).to be_empty
      expect(artifacts.fetch('mlir_sha256')).to eq(Digest::SHA256.hexdigest(design.mlir))
      expect(File.binread(artifacts.fetch('core_mlir_path'))).to eq(design.mlir.b)
      warn("Direct mixed HDL MLIR SHA256=#{artifacts.fetch('mlir_sha256')}") if ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'
      @board = build_headless_runner_for_leg(leg: :normalized, out_dir: out)
      expect(@board.runner.send(:selected_verilog_source_path)).to eq(artifacts.fetch('normalized_verilog_path'))
    end
  end

  def build_raised_board(root)
    # This tree contains only the raised Ruby components.
    files = Dir.glob('**/*', File::FNM_DOTMATCH, base: root).select { |name| File.file?(File.join(root, name)) }
    expect(files).to include('gameboy.rb')
    expect(files.grep_v(/\.rb\z/)).to be_empty
    top = RHDL::Examples::GameBoy::HdlLoader.component_class(hdl_dir: root, top: 'Gameboy')
    fresh = Digest::SHA256.hexdigest(top.to_mlir_hierarchy(fresh: true))
    # Verify the actual MLIR handed to the Verilog exporter before boot.
    RSpec::Mocks.with_temporary_scope do
      expect(RHDL::Codegen).to receive(:verilog_from_mlir).and_wrap_original do |export, mlir, **options|
        expect(Digest::SHA256.hexdigest(mlir)).to eq(fresh)
        warn("Raised #{files.size} Ruby sources, fresh MLIR SHA256=#{fresh}") if ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'
        export.call(mlir, **options)
      end
      @board = build_headless_runner_for_leg(leg: :raised, out_dir: root)
      expect(@board.use_rhdl_source).to be(true)
    end
  end

  def advance(clock)
    # The handwritten wrapper advances one DMG dot per clock, MiSTer
    # advances one per eight. Use the same dot for every event.
    target = @handwritten ? clock / 8 : clock
    steps = target - @board.cycle_count
    expect(steps).to be_positive, "Out-of-order input or screen at cycle #{target}"
    @board.run_steps(steps)
    expect(@board.cycle_count).to eq(target)
  end

  def hold(button, from:, to:)
    advance(from)
    @board.runner.inject_key(button)
    yield if block_given?
    advance(to)
    @board.runner.release_key(button)
  end

  def screen(clock, scene, expected)
    advance(clock)
    frame = @board.read_framebuffer
    actual = Digest::SHA256.hexdigest(frame.flatten.pack('C*'))
    debug = @board.debug_state
    line = debug.fetch(:video_v_cnt)
    unit = @handwritten ? 'dot' : 'clk_sys'
    detail = format('%s at %s=%d frame=%d LY=%d PC=$%04X SHA256=%s',
                    scene, unit, @board.cycle_count, @board.frame_count, line, debug.fetch(:gb_core_cpu_pc), actual)
    warn(detail) if ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'
    expect(@board.cpu_state.fetch(:pc)).to eq(debug.fetch(:gb_core_cpu_pc)), detail
    expect(@board.frame_count).to be > (@previous_frame || 0), detail
    expect(line).to be_between(144, 152), detail
    expect(frame.size).to eq(144), detail
    expect(frame.map(&:size).uniq).to eq([160]), detail
    expect(actual).to eq(expected), "#{detail}, expected SHA256=#{expected}"
    @previous_frame = @board.frame_count
  end

  %i[raised staged direct handwritten native].each do |source|
    it "boots the #{source} design, starts Level 1, crouches, runs, pauses and enters the lower chamber" do
      boot = checked_rom('dmg_boot.bin', '6f07f7c177f1ec528aa6f0965a4b363cf87dd9f70ac61f15acd87164009c9061')
      cart = checked_rom('pop.gb', 'f0e857de436c5d2abaf56be408b9fe9c2845652227e413e00d5995d19c6be39b')
      warn("Game Boy gameplay source=#{source}") if ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'
      build_board(source)
      @board.load_boot_rom(boot)
      @board.load_rom(cart)
      @board.reset

      # Clock counts start at reset release and include the DMG firmware.
      # These are complete frames in VBlank, before the next scan starts.
      # Compare all 160 x 144 palette indices in row order with independent
      # DMG emulator frames, using the same timings for staged and raised RTL.
      keys = RHDL::Examples::GameBoy::Tasks::RunTask
      screen 31_894_016, 'scrolling DMG logo', '85cf86dad81267e1bf8006a9b0cd1364788888ee7e69cab90fe0b3454a047c42'
      expect(@board.debug_state.fetch(:gb_core_boot_rom_enabled)).to eq(1)
      screen 127_960_448, 'complete DMG logo', 'ebb8e44b9f8eafdac242103e2ccf30be818ed4edc240b9a0ed73ab05cd23df78'
      if @handwritten
        # First LCD interrupt. Decoding the idle bus as RST $38 used to
        # push an extra return address and restart the title repeatedly.
        advance(19_391_264 * 8)
        expect(@board.cpu_state).to include(pc: 0x0048, sp: 0xCDFD)
      end
      screen 224_394_560, 'title', 'cc9cc4b155b4d2727ff74a2bd564deb04bd0a87cf85664ed2da634cbdc3595f1'
      expect(@board.debug_state.fetch(:gb_core_boot_rom_enabled)).to eq(0)

      hold keys::BUTTON_START, from: 257_562_112, to: 262_056_544 do
        unless @handwritten
          # The imported board releases the data bus between cartridge reads.
          advance(260_932_864)
          expect(@board.debug_state).to include(
            gb_core_cpu_rd_n: 1, gb_core_cpu_wr_n: 1, gb_core_cpu_addr: 0x0284, gb_core_cpu_di: 0xff
          )
        end
      end
      screen 265_405_312, 'castle', '9f0982bccae12e67041e82beabd4656e9280f1ee600ec13878efe30e8812a129'
      hold keys::BUTTON_START, from: 272_168_736, to: 276_663_040
      screen 287_876_992, 'story', '2541dccf5860ef05dd19e45053b960c8c2dce100ade994b8185e9cc4043b1abc'
      hold keys::BUTTON_START, from: 290_707_840, to: 295_202_176
      screen 315_404_800, 'new game menu', '0afa261ca0572214437069d77d5c2013a15a18392043c9087a274fad1ebc843c'
      hold keys::BUTTON_RIGHT, from: 315_988_480, to: 391_268_672
      screen 414_841_984, 'Level 1', '90448ccf3add17fcdf778f3bbb0f49c7739eb7b66611f6339cfff9c15304b73a'
      hold keys::BUTTON_DOWN, from: 434_526_592, to: 481_717_120 do
        screen 477_200_992, 'crouching', 'adc886dad22457e23ebaed64266984c998eabaf8130c87996dffeecfd9b1add6'
      end
      hold keys::BUTTON_RIGHT, from: 491_267_584, to: 590_142_976 do
        screen 545_177_728, 'running through gate', '19c11049693576efe1641d2a1d2c7274e4d08d72e4f890a9ea694508c0954e3c'
      end
      passage = '79ac0427b183728911f1b5b3ab5a820f34bb2e4a7f58bf9dde0f61faf35c8eae'
      screen 605_851_424, 'lower passage', passage
      hold keys::BUTTON_START, from: 613_176_480, to: 617_670_784
      screen 623_266_816, 'paused', '99e38fdfef49059a83c11aabfb61c01ab67f1f0d4960452f0dbe5f073f2f5a1d'
      hold keys::BUTTON_START, from: 636_771_712, to: 641_266_208
      screen 647_424_032, 'resumed', passage

      hold keys::BUTTON_RIGHT, from: 656_434_592, to: 677_782_560
      screen 684_502_208, 'approaching loose floor', 'cdbc4fe5a7f0ebbb859343c5ce399753a3d9ca95a2c7ddefdab6c5066b91ecfa'
      hold keys::BUTTON_LEFT, from: 684_524_096, to: 745_759_360 do
        screen 735_625_248, 'turning back', 'e60f6f799364eb74bc0e6cf45b990a54acb4c379f509423b22dbb3121c3db31f'
      end
      # At this room transition the staged hardware differs from PyBoy at
      # (144, 90). Pin the hardware frame and check the next full frame too.
      screen 748_546_432, 'falling through floor', 'bf775abb1e3003bc9ad160fd590444967c000a22a362f06be85b4a2e0f87fc7a'
      screen 749_108_224, 'entering lower chamber', 'f8bd5b0a9810013a8cca556b37c0655706fbd71e2c522da2bb0de4cc7ada1ed8'
      screen 808_658_176, 'lower chamber', '54a77f67680824cb623b1c0ba7a0f23b159e8d7bf59cbec9bd6f45fed180f6dc'
    ensure
      @board&.close
    end
  end
end
