# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/gameboy/hdl/gameboy'

# Game Boy PPU (Video) Component Tests
# Tests the main Video unit which handles:
# - Background tile rendering
# - Window tile rendering
# - LCD timing and mode control
# - VRAM and OAM access arbitration
# - DMA transfers
RSpec.describe RHDL::Examples::GameBoy::Video do
  def clock_cycle(component, enable_ce: true)
    component.set_input(:ce, enable_ce ? 1 : 0)
    component.set_input(:clk, 0)
    component.propagate
    component.set_input(:clk, 1)
    component.propagate
  end

  def clock_cycles(component, n, enable_ce: true)
    n.times { clock_cycle(component, enable_ce: enable_ce) }
  end

  let(:video) { build_video }

  def build_video
    video = described_class.new.cache_combinational_behavior!(static_expressions: true)
    video.set_input(:reset, 0)
    video.set_input(:clk, 0)
    video.set_input(:ce, 1)
    video.set_input(:ce_n, 0)
    video.set_input(:ce_cpu, 1)
    video.set_input(:is_gbc, 0)
    video.set_input(:isGBC_mode, 0)
    video.set_input(:megaduck, 0)
    video.set_input(:boot_rom_en, 0)
    video.set_input(:cpu_sel_oam, 0)
    video.set_input(:cpu_sel_reg, 0)
    video.set_input(:cpu_addr, 0)
    video.set_input(:cpu_wr, 0)
    video.set_input(:cpu_di, 0)
    video.set_input(:vram_data, 0)
    video.set_input(:vram1_data, 0)
    video.set_input(:dma_data, 0)
    video.set_input(:extra_spr_en, 0)
    video.set_input(:extra_wait, 0)
    video.set_input(:savestate_oamram_addr, 0)
    video.set_input(:savestate_oamram_wren, 0)
    video.set_input(:savestate_oamram_write_data, 0)
    video.propagate
    video
  end

  describe 'component instantiation' do
    it 'creates a Video component' do
      expect(video).to be_a(RHDL::Examples::GameBoy::Video)
    end

    it 'has LCD control outputs' do
      expect { video.get_output(:lcd_on) }.not_to raise_error
      expect { video.get_output(:lcd_clkena) }.not_to raise_error
      expect { video.get_output(:lcd_data) }.not_to raise_error
      expect { video.get_output(:lcd_data_gb) }.not_to raise_error
      expect { video.get_output(:lcd_vsync) }.not_to raise_error
    end

    it 'has interrupt outputs' do
      expect { video.get_output(:irq) }.not_to raise_error
      expect { video.get_output(:vblank_irq) }.not_to raise_error
    end

    it 'has mode outputs' do
      expect { video.get_output(:mode) }.not_to raise_error
      expect { video.get_output(:oam_cpu_allow) }.not_to raise_error
      expect { video.get_output(:vram_cpu_allow) }.not_to raise_error
    end
  end

  describe 'reset behavior' do
    it 'initializes with LCD on after reset (post-boot state)' do
      # Apply reset
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)

      # LCDC defaults to 0x91 (LCD enabled, BG enabled)
      expect(video.get_output(:lcd_on)).to eq(1)
    end

    it 'initializes registers to post-boot values' do
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)

      # Read LCDC (0x40) - should be 0x91
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x40)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0x91)

      # Read BGP (0x47) - should be 0xFC
      video.set_input(:cpu_addr, 0x47)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0xFC)
    end
  end

  # Capture one real Ruby scanline once. All timing and bus assertions
  # below use the same trace, including every dot at the mode boundaries.
  describe 'PPU mode timing and bus access' do
    before(:context) do
      dut = build_video
      dut.set_input(:reset, 1)
      clock_cycle(dut)
      dut.set_input(:reset, 0)
      dut.set_input(:cpu_sel_reg, 1)
      dut.set_input(:cpu_addr, 0x44)
      dut.propagate
      @first_ly = dut.get_output(:cpu_do)
      dut.set_input(:cpu_addr, 0x41)
      dut.propagate
      @modes, @vram, @oam, @stat = Array.new(456) do
        values = %i[mode vram_cpu_allow oam_cpu_allow cpu_do].map { |pin| dut.get_output(pin) }
        clock_cycle(dut)
        values
      end.transpose
      dut.set_input(:cpu_addr, 0x44)
      dut.propagate
      @next_ly = dut.get_output(:cpu_do)
    end

    it 'starts in mode 2 (OAM search) at beginning of line' do
      expect(@modes.first(80)).to eq([2] * 80)
    end

    it 'transitions through modes during a scanline' do
      expect(@modes).to eq([2] * 80 + [3] * 172 + [0] * 204)
    end

    it 'enters mode 0 (HBlank) after drawing' do
      expect(@modes.drop(252)).to eq([0] * 204)
    end

    it 'reads LY register (0x44) - current scanline' do
      expect([@first_ly, @next_ly]).to eq([0, 1])
    end

    it 'reflects current mode in STAT register (0x41)' do
      expect(@stat.map { |status| status & 3 }).to eq(@modes)
    end

    it 'releases VRAM one dot after STAT enters HBlank' do
      expect(@vram.drop(252)).to eq([0] + [1] * 203)
    end

    it 'denies VRAM access during drawing (mode 3)' do
      expect(@vram.take(79)).to eq([1] * 79)
      expect(@vram[79, 174]).to eq([0] * 174)
    end

    it 'denies OAM access during OAM search (mode 2)' do
      expect(@oam.first(80)).to eq([0] * 80)
    end

    it 'denies OAM access during drawing (mode 3)' do
      expect(@oam[80, 172]).to eq([0] * 172)
    end

    it 'allows OAM in HBlank until the dot before the next search' do
      expect(@oam.drop(252)).to eq([0] + [1] * 202 + [0])
    end
  end

  describe 'VBlank boundary in the Ruby component' do
    before(:context) do
      dut = build_video
      dut.set_input(:reset, 1)
      clock_cycle(dut)
      dut.set_input(:reset, 0)
      dut.set_input(:cpu_sel_reg, 1)
      dut.set_input(:cpu_addr, 0x44)

      # Step each LY transition by setting only the horizontal position.
      # The MLIR test in video_pipeline_spec clocks the complete 154 lines
      # without changing any state between dots.
      @line_numbers = Array.new(143) do
        dut.write_reg(:h_cnt, 113)
        dut.write_reg(:h_div_cnt, 3)
        clock_cycle(dut)
        dut.get_output(:cpu_do)
      end
      clock_cycles(dut, 452)
      @ly, @mode, @vram, @oam, @irq = Array.new(10) do
        values = %i[cpu_do mode vram_cpu_allow oam_cpu_allow vblank_irq].map { |pin| dut.get_output(pin) }
        clock_cycle(dut)
        values
      end.transpose
    end

    it 'enters VBlank (mode 1) at line 144' do
      expect(@line_numbers).to eq((1..143).to_a)
      expect(@ly).to eq([143] + [144] * 9)
      expect(@mode).to eq([0] * 4 + [1] * 6)
    end

    it 'allows VRAM access during VBlank (mode 1)' do
      expect(@vram).to eq([1] * 10)
      expect(@oam).to eq([1] * 10)
    end

    it 'generates VBlank interrupt at line 144' do
      expect(@irq).to eq([0] * 4 + [1] + [0] * 5)
    end
  end

  describe 'LY, STAT and access at a normal line boundary' do
    # Sample the last four dots and the first two of the following line.
    # The physical counters stay separate from the FF44 bus value.
    def boundary(line)
      video.write_reg(:v_cnt, line)
      video.write_reg(:h_cnt, 113)
      video.write_reg(:h_div_cnt, 0)
      video.write_reg(:pcnt, 160)
      Array.new(6) do
        video.set_input(:cpu_addr, 0x44)
        video.propagate
        ly = video.get_output(:cpu_do)
        video.set_input(:cpu_addr, 0x41)
        video.propagate
        sample = [ly, video.get_output(:cpu_do) & 7, video.get_output(:irq), video.get_output(:oam_cpu_allow)]
        clock_cycle(video)
        sample
      end.transpose
    end

    [0, 1].each do |color|
      it "exposes LY 103 three dots before the #{color == 1 ? 'CGB' : 'DMG'} comparator fires", timeout: 30 do
        video.set_input(:is_gbc, color)
        video.set_input(:isGBC_mode, color)
        video.set_input(:cpu_sel_reg, 1)
        video.set_input(:reset, 1)
        clock_cycle(video)
        video.set_input(:reset, 0)
        video.write_reg(:lyc, 103)
        video.write_reg(:stat, 0x40)
        ly, status, irq, oam = boundary(102)
        expect(ly).to eq([102] + [103] * 5)
        expect(status).to eq([0, 0, 0, 0, 6, 6])
        expect(irq).to eq([0, 0, 0, 0, 1, 0])
        expect(oam).to eq([1, 1, 1, 0, 0, 0])
        ly, status, irq, = boundary(103)
        expect(ly).to eq([103] + [104] * 5)
        expect(status).to eq([4, 4, 4, 4 * color, 2, 2])
        expect(irq).to eq([0] * 6)
      end
    end
  end

  describe 'last line of VBlank' do
    # Relative to next mode 2, the upstream video.v exposes 153 for
    # dots -459..-454 (DMG) or -459..-452 (CGB). LYC has its own latch.
    [0, 1].each do |color|
      it "compares LYC and raises STAT independently of FF44 on #{color == 1 ? 'CGB' : 'DMG'}", timeout: 30 do
        video.set_input(:is_gbc, color)
        video.set_input(:isGBC_mode, color)
        video.set_input(:cpu_sel_reg, 1)
        video.set_input(:reset, 1)
        clock_cycle(video)
        video.set_input(:reset, 0)
        [153, 0].each do |lyc|
          video.write_reg(:v_cnt, 152)
          video.write_reg(:h_cnt, 113)
          video.write_reg(:h_div_cnt, 0)
          video.write_reg(:lyc, lyc)
          video.write_reg(:stat, 0x40)
          ly, status, irq = Array.new(13) do
            video.set_input(:cpu_addr, 0x44)
            video.propagate
            value = video.get_output(:cpu_do)
            video.set_input(:cpu_addr, 0x41)
            video.propagate
            result = [value, video.get_output(:cpu_do) & 7, video.get_output(:irq)]
            clock_cycle(video)
            result
          end.transpose
          expect(ly).to eq([152] + [153] * (6 + 2 * color) + [0] * (6 - 2 * color))
          matched = lyc == 153 ? (4...(11 + color)) : (12..12)
          expect(status).to eq(Array.new(13) { |i| matched.cover?(i) ? 5 : 1 })
          expect(irq).to eq(Array.new(13) { |i| i == matched.first ? 1 : 0 })
        end
      end
    end
  end

  describe 'register read/write' do
    before do
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)
    end

    it 'writes and reads SCY register (0x42)' do
      # Write SCY
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x42)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0x55)
      clock_cycle(video)

      # Read back
      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0x55)
    end

    it 'writes and reads SCX register (0x43)' do
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x43)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0xAA)
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0xAA)
    end

    it 'writes and reads LYC register (0x45)' do
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x45)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0x90)  # Line 144
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0x90)
    end

    it 'writes palette registers' do
      # Write BGP (0x47)
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x47)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0xE4)  # Standard palette
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0xE4)

      # Write OBP0 (0x48)
      video.set_input(:cpu_addr, 0x48)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0xD0)
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0xD0)
    end

    it 'writes window position registers WY/WX' do
      # Write WY (0x4A)
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x4A)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0x10)
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0x10)

      # Write WX (0x4B)
      video.set_input(:cpu_addr, 0x4B)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0x07)  # Standard window X offset
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0x07)
    end
  end

  describe 'DMA transfer' do
    before do
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)
    end

    it 'triggers DMA when writing to DMA register (0x46)' do
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x46)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0xC0)  # DMA from 0xC000
      clock_cycle(video)

      # DMA should be active
      expect(video.get_output(:dma_rd)).to eq(1)
    end

    it 'generates correct DMA address during transfer' do
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x46)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0xC0)
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)

      # DMA address should start at 0xC000
      expect(video.get_output(:dma_addr)).to eq(0xC000)
    end
  end

  describe 'STAT register' do
    before do
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)
    end

    it 'sets LYC=LY coincidence flag' do
      # Set LYC to 0 (current line)
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x45)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0)
      clock_cycle(video)
      video.set_input(:cpu_wr, 0)

      # Read STAT
      video.set_input(:cpu_addr, 0x41)
      video.propagate

      stat = video.get_output(:cpu_do)
      # Bit 2 is LYC=LY coincidence flag
      expect(stat & 0x04).to eq(0x04)
    end
  end

  describe 'LCD disable' do
    before do
      video.set_input(:reset, 1)
      clock_cycle(video)
      video.set_input(:reset, 0)
      clock_cycle(video)
    end

    it 'stops mode transitions when LCD is disabled', timeout: 45 do
      # Disable LCD by clearing bit 7 of LCDC
      video.set_input(:cpu_sel_reg, 1)
      video.set_input(:cpu_addr, 0x40)
      video.set_input(:cpu_wr, 1)
      video.set_input(:cpu_di, 0x00)  # LCD off
      clock_cycle(video)

      video.set_input(:cpu_wr, 0)
      clock_cycles(video, 100)

      expect(video.get_output(:lcd_on)).to eq(0)
      expect(video.get_output(:mode)).to eq(0)
      expect(video.get_output(:lcd_clkena)).to eq(0)
      video.set_input(:cpu_addr, 0x44)
      video.propagate
      expect(video.get_output(:cpu_do)).to eq(0)
    end
  end
end
