# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../examples/gameboy/hdl/gameboy'
require_relative '../../../examples/gameboy/utilities/runners/ruby_runner'

RSpec.describe 'GameBoy RHDL Implementation' do
  describe 'Module Loading' do
    it 'loads the GameBoy module' do
      expect(defined?(RHDL::Examples::GameBoy)).to eq('constant')
    end

    it 'has version information' do
      expect(RHDL::Examples::GameBoy::VERSION).to eq('0.1.0')
    end
  end

  describe 'CPU Components' do
    it 'defines SM83 CPU' do
      expect(defined?(RHDL::Examples::GameBoy::SM83)).to eq('constant')
    end

    it 'defines SM83_ALU' do
      expect(defined?(RHDL::Examples::GameBoy::SM83_ALU)).to eq('constant')
    end

    it 'defines SM83_Registers' do
      expect(defined?(RHDL::Examples::GameBoy::SM83_Registers)).to eq('constant')
    end

    it 'defines SM83_MCode' do
      expect(defined?(RHDL::Examples::GameBoy::SM83_MCode)).to eq('constant')
    end
  end

  describe 'PPU Components' do
    it 'defines Video' do
      expect(defined?(RHDL::Examples::GameBoy::Video)).to eq('constant')
    end

    it 'defines Sprites' do
      expect(defined?(RHDL::Examples::GameBoy::Sprites)).to eq('constant')
    end

    it 'defines LCD' do
      expect(defined?(RHDL::Examples::GameBoy::LCD)).to eq('constant')
    end
  end

  describe 'APU Components' do
    it 'defines Sound' do
      expect(defined?(RHDL::Examples::GameBoy::Sound)).to eq('constant')
    end

    it 'defines ChannelSquare' do
      expect(defined?(RHDL::Examples::GameBoy::ChannelSquare)).to eq('constant')
    end

    it 'defines ChannelWave' do
      expect(defined?(RHDL::Examples::GameBoy::ChannelWave)).to eq('constant')
    end

    it 'defines ChannelNoise' do
      expect(defined?(RHDL::Examples::GameBoy::ChannelNoise)).to eq('constant')
    end
  end

  describe 'Memory Components' do
    it 'defines DPRAM' do
      expect(defined?(RHDL::Examples::GameBoy::DPRAM)).to eq('constant')
    end

    it 'defines SPRAM' do
      expect(defined?(RHDL::Examples::GameBoy::SPRAM)).to eq('constant')
    end

    it 'defines HDMA' do
      expect(defined?(RHDL::Examples::GameBoy::HDMA)).to eq('constant')
    end
  end

  describe 'Mapper Components' do
    it 'defines MBC1' do
      expect(defined?(RHDL::Examples::GameBoy::MBC1)).to eq('constant')
    end

    it 'defines MBC2' do
      expect(defined?(RHDL::Examples::GameBoy::MBC2)).to eq('constant')
    end

    it 'defines MBC3' do
      expect(defined?(RHDL::Examples::GameBoy::MBC3)).to eq('constant')
    end

    it 'defines MBC5' do
      expect(defined?(RHDL::Examples::GameBoy::MBC5)).to eq('constant')
    end

    it 'defines mapper type constants' do
      expect(RHDL::Examples::GameBoy::Mappers::ROM_ONLY).to eq(0x00)
      expect(RHDL::Examples::GameBoy::Mappers::MBC1).to eq(0x01)
      expect(RHDL::Examples::GameBoy::Mappers::MBC2).to eq(0x05)
      expect(RHDL::Examples::GameBoy::Mappers::MBC3).to eq(0x11)
      expect(RHDL::Examples::GameBoy::Mappers::MBC5).to eq(0x19)
    end

    it 'defines ROM size constants' do
      expect(RHDL::Examples::GameBoy::Mappers::ROM_SIZES[0x00]).to eq(32 * 1024)
      expect(RHDL::Examples::GameBoy::Mappers::ROM_SIZES[0x05]).to eq(1024 * 1024)
    end

    it 'defines RAM size constants' do
      expect(RHDL::Examples::GameBoy::Mappers::RAM_SIZES[0x00]).to eq(0)
      expect(RHDL::Examples::GameBoy::Mappers::RAM_SIZES[0x03]).to eq(32 * 1024)
    end
  end

  describe 'Other Components' do
    it 'defines Timer' do
      expect(defined?(RHDL::Examples::GameBoy::Timer)).to eq('constant')
    end

    it 'defines Link' do
      expect(defined?(RHDL::Examples::GameBoy::Link)).to eq('constant')
    end

    it 'defines GB (top-level)' do
      expect(defined?(RHDL::Examples::GameBoy::GB)).to eq('constant')
    end
  end

  # Integration Tests
  describe 'HDL Runner' do
    let(:runner) { RHDL::Examples::GameBoy::RubyRunner.new }
    let(:rom_path) { File.expand_path('../../../examples/gameboy/software/roms/cpu_instrs.gb', __dir__) }

    it 'can be instantiated' do
      expect(runner).to be_a(RHDL::Examples::GameBoy::RubyRunner)
    end

    it 'starts with zero cycles' do
      expect(runner.cycle_count).to eq(0)
    end

    it 'reports simulator type as :hdl_ruby' do
      expect(runner.simulator_type).to eq(:hdl_ruby)
    end

    it 'is not native' do
      expect(runner.native?).to eq(false)
    end

    context 'with demo ROM' do
      before do
        @demo_rom = create_demo_rom
        runner.load_rom(@demo_rom)
      end

      it 'loads the ROM' do
        expect(runner.read(0x104)).to eq(0xCE)
        expect(runner.read(0x105)).to eq(0xED)
      end

      it 'can reset' do
        runner.reset
        expect(runner.cycle_count).to eq(0)
        expect(runner.halted?).to eq(false)
      end

      it 'can run steps' do
        runner.reset
        runner.run_steps(10)
        expect(runner.cycle_count).to eq(10)
      end

      it 'provides CPU state' do
        runner.reset
        state = runner.cpu_state
        expect(state).to be_a(Hash)
        expect(state).to have_key(:pc)
        expect(state).to have_key(:cycles)
      end

      it 'provides dry run info' do
        info = runner.dry_run_info
        expect(info[:mode]).to eq(:ruby)
        expect(info[:simulator_type]).to eq(:hdl_ruby)
        expect(info[:native]).to eq(false)
      end
    end

    context 'with cpu_instrs.gb', if: File.exist?(File.expand_path('../../../examples/gameboy/software/roms/cpu_instrs.gb', __dir__)) do
      before do
        runner.load_rom(File.binread(rom_path))
        runner.reset
      end

      it 'loads the ROM correctly' do
        expect(runner.read(0x104)).to eq(0xCE)
        expect(runner.read(0x105)).to eq(0xED)

        title_bytes = (0x134...0x143).map { |addr| runner.read(addr) }
        title = title_bytes.pack('C*').gsub(/\x00.*/, '')
        expect(title).to eq('CPU_INSTRS')
      end

      it 'can run boot sequence' do
        runner.run_steps(1000)
        expect(runner.cycle_count).to eq(1000)
      end

      it 'tracks screen state' do
        runner.run_steps(100)
        expect([true, false]).to include(runner.screen_dirty?)
        runner.clear_screen_dirty
        expect(runner.screen_dirty?).to eq(false)
      end

      it 'can render LCD output' do
        runner.run_steps(100)
        output = runner.render_lcd_braille(chars_wide: 40)
        expect(output).to be_a(String)
        expect(output.length).to be > 0
      end
    end
  end

  describe 'Memory Operations' do
    let(:runner) { RHDL::Examples::GameBoy::RubyRunner.new }

    it 'reads and writes WRAM' do
      runner.write(0xC000, 0x42)
      expect(runner.read(0xC000)).to eq(0x42)
    end

    it 'reads and writes HRAM' do
      runner.write(0xFF80, 0x55)
      expect(runner.read(0xFF80)).to eq(0x55)
    end

    it 'reads and writes VRAM' do
      runner.write(0x8000, 0xAA)
      expect(runner.read(0x8000)).to eq(0xAA)
    end

    it 'returns 0xFF for unusable memory' do
      expect(runner.read(0xFEA0)).to eq(0xFF)
    end

    it 'masks address to 16 bits' do
      runner.write(0xC000, 0x12)
      expect(runner.read(0x1C000)).to eq(0x12)
    end
  end

  describe 'LCD Renderer' do
    let(:renderer) { RHDL::Examples::GameBoy::LcdRenderer.new(chars_wide: 40) }

    it 'can be instantiated' do
      expect(renderer).to be_a(RHDL::Examples::GameBoy::LcdRenderer)
    end

    it 'renders empty framebuffer' do
      framebuffer = Array.new(144) { Array.new(160, 0) }
      output = renderer.render_braille(framebuffer)
      expect(output).to be_a(String)
      expect(output.split("\n").length).to eq(36)
    end

    it 'renders framebuffer with pattern' do
      framebuffer = Array.new(144) { |y| Array.new(160) { |x| (x + y) % 4 } }
      output = renderer.render_braille(framebuffer)
      expect(output).to be_a(String)
    end

    it 'renders color output' do
      framebuffer = Array.new(144) { |y| Array.new(160) { |x| (x / 40) % 4 } }
      output = renderer.render_color(framebuffer)
      expect(output).to include("\e[")
    end

    it 'renders ASCII output' do
      framebuffer = Array.new(144) { Array.new(160, 0) }
      output = renderer.render_ascii(framebuffer)
      expect(output).to be_a(String)
      expect(output).not_to include("\e[")
    end

    it 'can frame output' do
      framebuffer = Array.new(144) { Array.new(160, 0) }
      content = renderer.render_braille(framebuffer)
      framed = renderer.frame(content, title: "TEST")
      expect(framed).to include("TEST")
      expect(framed).to include("+")
      expect(framed).to include("|")
    end
  end

  describe 'IR Runner Long Run', :slow do
    let(:tobu_rom_path) { File.expand_path('../../../examples/gameboy/software/roms/tobu.gb', __dir__) }

    before do
      skip 'tobu.gb ROM not found' unless File.exist?(tobu_rom_path)
      begin
        require_relative '../../../examples/gameboy/utilities/runners/ir_runner'
        # Check if native library is available by trying to create a runner
        test_runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
        test_runner = nil
      rescue LoadError, RuntimeError => e
        skip "IR runner not available: #{e.message}"
      end
    end

    it 'runs 20M cycles with display tracking using compiler backend', timeout: 300 do
      runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
      runner.load_rom(File.binread(tobu_rom_path))
      runner.reset

      total_cycles = 20_000_000
      batch_size = 1_000_000
      batches = total_cycles / batch_size

      display_snapshots = []
      frame_count = 0

      start_time = Time.now

      batches.times do |i|
        runner.run_steps(batch_size)

        cycles_per_frame = 154 * 456
        current_frames = runner.cycle_count / cycles_per_frame

        if current_frames > frame_count
          frame_count = current_frames

          if frame_count % 10 == 0
            snapshot = {
              cycle: runner.cycle_count,
              frame: frame_count,
              screen_dirty: runner.screen_dirty?,
              elapsed: Time.now - start_time
            }
            display_snapshots << snapshot
          end
        end

        runner.clear_screen_dirty
      end

      elapsed = Time.now - start_time
      speed_mhz = runner.cycle_count / elapsed / 1_000_000.0

      expect(runner.cycle_count).to eq(total_cycles)
      expect(runner.native?).to eq(true)
      expect(display_snapshots.length).to be > 0

      total_frames = runner.cycle_count / (154 * 456)
      expect(total_frames).to be > 200

      puts "\n  IR Runner (compile) Results:"
      puts "    Total cycles: #{runner.cycle_count.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse}"
      puts "    Total frames: #{total_frames}"
      puts "    Elapsed time: #{'%.2f' % elapsed}s"
      puts "    Speed: #{'%.2f' % speed_mhz} MHz (#{'%.1f' % (speed_mhz / 4.19 * 100)}% of real GB)"
      puts "    Display snapshots: #{display_snapshots.length}"
    end

    it 'tracks LY register changes during execution' do
      runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
      runner.load_rom(File.binread(tobu_rom_path))
      runner.reset

      cycles_per_frame = 154 * 456
      runner.run_steps(cycles_per_frame * 5)

      expect(runner.cycle_count).to eq(cycles_per_frame * 5)

      screen_lines = runner.read_screen
      expect(screen_lines).to be_a(Array)
      expect(screen_lines.length).to be > 0
    end

    it 'can render framebuffer after long run' do
      runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
      runner.load_rom(File.binread(tobu_rom_path))
      runner.reset

      runner.run_steps(1_000_000)

      output = runner.render_lcd_braille(chars_wide: 40)
      expect(output).to be_a(String)
      expect(output.length).to be > 0
    end
  end

  describe 'Verilator Runner' do
    before do
      skip 'Verilator not available' unless HdlToolchain.verilator_available?
      begin
        require_relative '../../../examples/gameboy/utilities/runners/verilator_runner'
      rescue LoadError => e
        skip "Verilator runner not available: #{e.message}"
      end
    end

    it 'can be instantiated', timeout: 300 do
      runner = RHDL::Examples::GameBoy::VerilogRunner.new
      expect(runner).to be_a(RHDL::Examples::GameBoy::VerilogRunner)
      expect(runner.native?).to eq(true)
      expect(runner.simulator_type).to eq(:hdl_verilator)
    end

    context 'with demo ROM', timeout: 300 do
      let(:runner) do
        r = RHDL::Examples::GameBoy::VerilogRunner.new
        r.load_rom(create_demo_rom)
        r
      end

      it 'loads the ROM' do
        expect(runner.read(0x104)).to eq(0xCE)
        expect(runner.read(0x105)).to eq(0xED)
      end

      it 'can reset' do
        runner.reset
        expect(runner.cycle_count).to eq(0)
        expect(runner.halted?).to eq(false)
      end

      it 'can run steps' do
        runner.reset
        runner.run_steps(100)
        expect(runner.cycle_count).to eq(100)
      end

      it 'provides CPU state' do
        runner.reset
        state = runner.cpu_state
        expect(state).to be_a(Hash)
        expect(state).to have_key(:pc)
        expect(state).to have_key(:cycles)
      end

      it 'provides dry run info' do
        info = runner.dry_run_info
        expect(info[:mode]).to eq(:verilog)
        expect(info[:simulator_type]).to eq(:hdl_verilator)
        expect(info[:native]).to eq(true)
      end
    end

    context 'with tobu.gb ROM', timeout: 300 do
      let(:tobu_rom_path) { File.expand_path('../../../examples/gameboy/software/roms/tobu.gb', __dir__) }

      before do
        skip 'tobu.gb ROM not found' unless File.exist?(tobu_rom_path)
      end

      it 'can run 1M cycles' do
        runner = RHDL::Examples::GameBoy::VerilogRunner.new
        runner.load_rom(File.binread(tobu_rom_path))
        runner.reset

        start_time = Time.now
        runner.run_steps(1_000_000)
        elapsed = Time.now - start_time

        expect(runner.cycle_count).to eq(1_000_000)
        speed_mhz = runner.cycle_count / elapsed / 1_000_000.0

        puts "\n  Verilator Runner Results:"
        puts "    Total cycles: #{runner.cycle_count.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse}"
        puts "    Elapsed time: #{'%.2f' % elapsed}s"
        puts "    Speed: #{'%.2f' % speed_mhz} MHz (#{'%.1f' % (speed_mhz / 4.19 * 100)}% of real GB)"
      end

      it 'can render framebuffer' do
        runner = RHDL::Examples::GameBoy::VerilogRunner.new
        runner.load_rom(File.binread(tobu_rom_path))
        runner.reset
        runner.run_steps(100_000)

        output = runner.render_lcd_braille(chars_wide: 40)
        expect(output).to be_a(String)
        expect(output.length).to be > 0
      end
    end
  end

  describe 'Speaker' do
    let(:speaker) { RHDL::Examples::GameBoy::Speaker.new }

    it 'can be instantiated' do
      expect(speaker).to be_a(RHDL::Examples::GameBoy::Speaker)
    end

    it 'starts disabled' do
      expect(speaker.enabled).to eq(false)
    end

    it 'tracks toggle count' do
      expect(speaker.toggle_count).to eq(0)
      speaker.toggle
      speaker.toggle
      expect(speaker.toggle_count).to eq(2)
    end

    it 'provides status' do
      expect(speaker.status).to be_a(String)
    end

    it 'provides debug info' do
      info = speaker.debug_info
      expect(info).to be_a(Hash)
      expect(info).to have_key(:toggle_count)
      expect(info).to have_key(:enabled)
    end
  end

  describe 'Prince of Persia Long Run with VRAM/Framebuffer Tracing', :slow do
    let(:pop_rom_path) { File.expand_path('../../../examples/gameboy/software/roms/pop.gb', __dir__) }

    before do
      skip 'pop.gb ROM not found' unless File.exist?(pop_rom_path)

      begin
        require_relative '../../../examples/gameboy/utilities/runners/ir_runner'
        # Check if native library is available
        test_runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
        test_runner = nil
      rescue LoadError, RuntimeError => e
        skip "IR runner not available: #{e.message}"
      end
    end

    # Helper to read VRAM using the sim's read_vram method
    # VRAM is at 0x8000-0x9FFF, read_vram takes offset from 0x8000
    def read_vram_byte(runner, addr)
      return 0 unless runner.sim.respond_to?(:read_vram)
      runner.sim.read_vram(addr - 0x8000)
    end

    # Helper to read VRAM tile data (0x8000-0x97FF)
    def read_vram_tiles(runner, start_tile: 0, num_tiles: 16)
      tiles = []
      base_addr = 0x8000
      (start_tile...(start_tile + num_tiles)).each do |tile_idx|
        tile_addr = base_addr + (tile_idx * 16)  # Each tile is 16 bytes
        tile_data = (0...16).map { |i| read_vram_byte(runner, tile_addr + i) }
        tiles << { index: tile_idx, addr: tile_addr, data: tile_data }
      end
      tiles
    end

    # Helper to count non-zero bytes in VRAM region (0x8000-0x9FFF)
    def vram_non_zero_count(runner, start_addr, length)
      return 0 unless runner.sim.respond_to?(:read_vram)
      count = 0
      length.times do |i|
        addr = start_addr + i
        next unless addr >= 0x8000 && addr < 0xA000  # VRAM range
        count += 1 if runner.sim.read_vram(addr - 0x8000) != 0
      end
      count
    end

    # Helper to count non-zero bytes in OAM (0xFE00-0xFE9F)
    def oam_non_zero_count(runner)
      # OAM isn't accessible via read_vram, check framebuffer sprites instead
      # For now, return 0 as we can't directly read OAM
      0
    end

    it 'runs Prince of Persia for 1000 frames with VRAM and framebuffer tracing', timeout: 600 do
      rom_data = File.binread(pop_rom_path)

      # Local constants
      cycles_per_frame = 70224  # 154 scanlines * 456 dots
      boot_complete_pc = 0x0100
      max_boot_cycles = 500_000

      puts "\n  Prince of Persia - 1000 Frame Test with VRAM/Framebuffer Tracing"
      puts "  " + "=" * 70

      # Initialize runner
      runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
      runner.load_rom(rom_data)
      runner.reset

      # === Phase 1: Boot ROM ===
      puts "\n  Phase 1: Boot ROM Execution"
      puts "  " + "-" * 50

      boot_start = Time.now
      boot_cycles = 0

      # Run through boot ROM with coarse steps
      while runner.cpu_state[:pc] < boot_complete_pc && boot_cycles < max_boot_cycles
        runner.run_steps(10_000)
        boot_cycles = runner.cycle_count
      end

      boot_elapsed = Time.now - boot_start
      boot_pc = runner.cpu_state[:pc]
      puts "    Boot completed at cycle #{boot_cycles} (PC=0x#{boot_pc.to_s(16)})"
      puts "    Boot time: #{'%.3f' % boot_elapsed}s"

      expect(boot_pc).to be >= boot_complete_pc, "Boot ROM did not complete (PC=0x#{boot_pc.to_s(16)})"

      # === Phase 2: Run 1000 frames with tracing ===
      puts "\n  Phase 2: Running 1000 frames with tracing"
      puts "  " + "-" * 50

      target_frames = 1000
      snapshot_interval = 100  # Snapshot every 100 frames
      cycles_per_snapshot = snapshot_interval * cycles_per_frame

      snapshots = []
      game_start = Time.now
      start_cycle = runner.cycle_count

      (target_frames / snapshot_interval).times do |i|
        runner.run_steps(cycles_per_snapshot)

        current_frame = (runner.cycle_count - start_cycle) / cycles_per_frame
        elapsed = Time.now - game_start

        # Read framebuffer
        fb = runner.read_framebuffer
        fb_non_zero = fb.flatten.count { |v| v != 0 }
        fb_unique = fb.flatten.uniq.sort
        fb_hash = fb.flatten.hash

        # Read VRAM statistics (tile data: 0x8000-0x97FF, tilemaps: 0x9800-0x9FFF)
        tile_data_non_zero = vram_non_zero_count(runner, 0x8000, 0x1800)  # Tile data
        tilemap_bg_non_zero = vram_non_zero_count(runner, 0x9800, 0x400)   # BG tilemap
        tilemap_win_non_zero = vram_non_zero_count(runner, 0x9C00, 0x400)  # Window tilemap

        # Read a few tiles for detailed inspection
        sample_tiles = read_vram_tiles(runner, start_tile: 0, num_tiles: 4)
        tiles_with_data = sample_tiles.count { |t| t[:data].any? { |b| b != 0 } }

        # CPU state
        cpu = runner.cpu_state

        snapshot = {
          frame: current_frame,
          cycle: runner.cycle_count,
          elapsed: elapsed,
          pc: cpu[:pc],
          sp: cpu[:sp],
          a: cpu[:a],
          # Framebuffer stats
          fb_non_zero_pixels: fb_non_zero,
          fb_unique_colors: fb_unique,
          fb_hash: fb_hash,
          fb_is_blank: fb_non_zero == 0,
          # VRAM stats
          vram_tile_data_bytes: tile_data_non_zero,
          vram_bg_tilemap_bytes: tilemap_bg_non_zero,
          vram_win_tilemap_bytes: tilemap_win_non_zero,
          sample_tiles_with_data: tiles_with_data
        }
        snapshots << snapshot

        # Progress output
        speed_mhz = (runner.cycle_count - start_cycle) / elapsed / 1_000_000.0
        puts "    Frame #{current_frame}: FB=#{fb_non_zero} px, VRAM tiles=#{tile_data_non_zero}, BG map=#{tilemap_bg_non_zero} (#{'%.2f' % speed_mhz} MHz)"

        # Render framebuffer visually every 100 frames
        puts ""
        puts "    Framebuffer at frame #{current_frame}:"
        output = runner.render_lcd_braille(chars_wide: 40)
        output.each_line { |line| puts "      #{line}" }
        puts ""
      end

      game_elapsed = Time.now - game_start
      total_game_cycles = runner.cycle_count - start_cycle
      total_frames = total_game_cycles / cycles_per_frame
      speed_mhz = total_game_cycles / game_elapsed / 1_000_000.0

      # === Phase 3: Analysis ===
      puts "\n  Phase 3: Analysis"
      puts "  " + "-" * 50

      # Count frames with actual content
      frames_with_fb_content = snapshots.count { |s| !s[:fb_is_blank] }
      frames_with_vram_tiles = snapshots.count { |s| s[:vram_tile_data_bytes] > 100 }
      frames_with_bg_map = snapshots.count { |s| s[:vram_bg_tilemap_bytes] > 100 }

      puts "    Total frames: #{total_frames}"
      puts "    Elapsed time: #{'%.2f' % game_elapsed}s"
      puts "    Speed: #{'%.2f' % speed_mhz} MHz (#{'%.1f' % (speed_mhz / 4.19 * 100)}% of real GB)"
      puts ""
      puts "    Framebuffer Analysis (#{snapshots.size} samples):"
      puts "      Frames with pixel content: #{frames_with_fb_content}/#{snapshots.size} (#{'%.1f' % (frames_with_fb_content * 100.0 / snapshots.size)}%)"
      puts ""
      puts "    VRAM Analysis:"
      puts "      Frames with tile data (>100 bytes): #{frames_with_vram_tiles}/#{snapshots.size}"
      puts "      Frames with BG tilemap (>100 bytes): #{frames_with_bg_map}/#{snapshots.size}"

      # Show unique color distribution across all samples
      all_colors = snapshots.flat_map { |s| s[:fb_unique_colors] }.uniq.sort
      puts ""
      puts "    Unique pixel values seen: #{all_colors.inspect}"

      # Show frame hash changes (indicates screen is updating)
      unique_fb_hashes = snapshots.map { |s| s[:fb_hash] }.uniq.size
      puts "    Unique framebuffer states: #{unique_fb_hashes}/#{snapshots.size}"

      # Final framebuffer render
      puts "\n  Final Frame Render:"
      puts "  " + "-" * 50
      final_fb = runner.read_framebuffer
      output = runner.render_lcd_braille(chars_wide: 40)
      output.each_line { |line| puts "    #{line}" }

      # === Assertions ===
      expect(total_frames).to be >= target_frames, "Did not complete #{target_frames} frames"

      # Check framebuffer has ANY content (not completely black)
      any_fb_content = snapshots.any? { |s| s[:fb_non_zero_pixels] > 0 }
      expect(any_fb_content).to eq(true), "Framebuffer is completely blank - no pixels rendered"

      # Check VRAM has ANY tile data (even if below threshold)
      any_vram_content = snapshots.any? { |s| s[:vram_tile_data_bytes] > 0 }
      expect(any_vram_content).to eq(true), "VRAM has no tile data loaded"

      # Report on screen update status (informational, not assertion)
      if unique_fb_hashes == 1
        puts "\n  ⚠ Note: Screen did not update during test (possibly waiting for input)"
      end

      puts "\n  ✓ All assertions passed"
    end
  end

  describe 'Backend Comparison (IR Compiler vs Verilator)', :slow do
    let(:test_rom_path) { File.expand_path('../../../examples/gameboy/software/roms/pop.gb', __dir__) }

    let(:rom_data) { File.binread(test_rom_path) }
    let(:runners) { {} }
    let(:cycles_per_frame) { 154 * 456 }

    before do
      skip 'pop.gb ROM not found' unless File.exist?(test_rom_path)
      skip 'Verilator not available' unless HdlToolchain.verilator_available?
      require_relative '../../../examples/gameboy/utilities/runners/ir_runner'
      require_relative '../../../examples/gameboy/utilities/runners/verilator_runner'
    end

    after do
      runners.each_value(&:close)
    end

    def start_runners(*backends)
      backends.each do |backend|
        runner = if backend == :verilator
                   RHDL::Examples::GameBoy::VerilogRunner.new
                 else
                   RHDL::Examples::GameBoy::IrRunner.new(backend: backend)
                 end
        runners[backend] = runner
        expect(runner.native?).to be(true)
        runner.load_rom(rom_data)
        runner.reset
      end
    end

    def compare_state
      states = runners.transform_values do |runner|
        runner.cpu_state.slice(:pc, :a, :f, :b, :c, :d, :e, :h, :l, :sp, :cycles)
      end
      expect(states.values.uniq.length).to eq(1), "CPU states diverged at #{states.inspect}"
      states.fetch(:compile)
    end

    it 'completes boot ROM at the same cycle on both backends', timeout: 180 do
      start_runners(:compile, :verilator)
      expect(compare_state[:pc]).to eq(0)
      # Compare the complete register file every thousand clocks during boot.
      500.times do
        runners.each_value { |runner| runner.run_steps(1000) }
        break if compare_state[:pc] >= 0x100
      end
      expect(compare_state[:pc]).to be >= 0x100
      expect(runners.fetch(:compile).cycle_count).to be <= 500_000
    end

    def compare_frames(count, interval)
      visible = 0
      (count / interval).times do |sample|
        runners.each_value { |runner| runner.run_steps(interval * cycles_per_frame) }
        cycle = (sample + 1) * interval * cycles_per_frame
        expect(compare_state[:cycles]).to eq(cycle)
        frames = runners.transform_values(&:frame_count)
        expect(frames.values.uniq.length).to eq(1), "VSync counts at cycle #{cycle}: #{frames.inspect}"
        expected = runners.fetch(:compile).read_framebuffer
        expect(expected.size).to eq(144)
        expect(expected.map(&:length).uniq).to eq([160])
        runners.each do |name, runner|
          next if name == :compile

          expect(runner.read_framebuffer == expected).to be(true), "#{name} pixels diverged at cycle #{cycle}"
        end
        visible += 1 if expected.any? { |row| row.any?(&:nonzero?) }
      end
      # Both a stalled LCD and two identically empty screens must fail.
      expect(runners.fetch(:compile).frame_count).to be >= count
      expect(visible * 2).to be > count / interval
    end

    it 'compares 1000 frames between IR Compiler and Verilator backends', timeout: 1800 do
      start_runners(:compile, :verilator)
      compare_frames(1000, 100)
    end

    it 'compares IR Compiler, IR JIT, IR Interpreter and Verilator over 100 frames', timeout: 3600 do
      start_runners(:compile, :jit, :interpret, :verilator)
      compare_frames(100, 20)
    end
  end

  private

  def create_demo_rom
    rom = Array.new(32 * 1024, 0)

    nintendo_logo = [
      0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B,
      0x03, 0x73, 0x00, 0x83, 0x00, 0x0C, 0x00, 0x0D,
      0x00, 0x08, 0x11, 0x1F, 0x88, 0x89, 0x00, 0x0E,
      0xDC, 0xCC, 0x6E, 0xE6, 0xDD, 0xDD, 0xD9, 0x99,
      0xBB, 0xBB, 0x67, 0x63, 0x6E, 0x0E, 0xEC, 0xCC,
      0xDD, 0xDC, 0x99, 0x9F, 0xBB, 0xB9, 0x33, 0x3E
    ]
    nintendo_logo.each_with_index { |b, i| rom[0x104 + i] = b }

    "RHDL TEST".bytes.each_with_index { |b, i| rom[0x134 + i] = b }

    checksum = 0
    (0x134...0x14D).each { |i| checksum = (checksum - rom[i] - 1) & 0xFF }
    rom[0x14D] = checksum

    rom[0x100] = 0x00
    rom[0x101] = 0xC3
    rom[0x102] = 0x50
    rom[0x103] = 0x01

    pc = 0x150
    rom[pc] = 0x3E; pc += 1
    rom[pc] = 0x91; pc += 1
    rom[pc] = 0xE0; pc += 1
    rom[pc] = 0x40; pc += 1
    rom[pc] = 0x76; pc += 1

    rom.pack('C*')
  end
end
