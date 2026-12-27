# frozen_string_literal: true

require 'spec_helper'
require_relative '../component_clock'
require_relative '../../../../../examples/gameboy/hdl/gameboy'

RSpec.describe RHDL::Examples::GameBoy::Video do
  # Reuse only the program. Each scenario receives fresh registers and RAM.
  # The row and frame scans also exercise the native MLIR reader directly.
  before(:context) do
    @mlir = described_class.to_mlir_hierarchy(fresh: true).freeze
    design = RHDL::Codegen::CIRCT::Design.from_mlir(@mlir)
    @program = design.runtime_json(compact_exprs: true).freeze
  end

  # The board's two VRAM ports return the previously requested byte.
  # Drive both banks with that same latency while counting LCD dots.
  def write_reg(addr, data)
    @video.tick(cpu_sel_oam: 0, cpu_sel_reg: 1, cpu_addr: addr, cpu_di: data, cpu_wr: 1)
    @video.drive(cpu_wr: 0, cpu_sel_reg: 0)
  end

  def read_reg(addr)
    @video.drive(cpu_addr: addr, cpu_sel_reg: 1)
    @video[:cpu_do]
  end

  def set_palette(entry, color, obj: false)
    reg = obj ? 0x6a : 0x68
    write_reg(reg, 0x80 | (entry << 1))
    write_reg(reg + 1, color & 0xff)
    write_reg(reg + 1, color >> 8)
  end

  def put_sprite(slot, x:, y: 17, tile: 1, flags: 0)
    [y, x, tile, flags].each_with_index do |byte, i|
      @video.tick(cpu_sel_reg: 0, cpu_sel_oam: 1, cpu_wr: 1, cpu_addr: 4 * slot + i, cpu_di: byte)
    end
    @video.drive(cpu_wr: 0, cpu_sel_oam: 0)
  end

  def read_oam(addr)
    @video.drive(cpu_sel_reg: 0, cpu_sel_oam: 1, cpu_wr: 0, cpu_addr: addr)
    @video[:cpu_do]
  end

  def with_lcd(color: false, ruby: true, backend: :interpreter, regs: {}, program: @program)
    cgb = color ? 1 : 0
    GameboyComponentClock.run(described_class, program: program, clock: :clk, ce: 0, ce_cpu: 1,
                             is_gbc: cgb, isGBC_mode: cgb, ruby: ruby, backend: backend) do |driver|
      @video = driver
      @banks = [Array.new(8192, 0), Array.new(8192, 0)]
      @bus = 0
      write_reg(0x40, 0)
      { 0x47 => 0xe4, 0x48 => 0xe4, 0x49 => 0xe4 }.merge(regs).each { |addr, data| write_reg(addr, data) }
      yield
    end
  end

  # The first line after an LCD restart has no OAM search and lasts
  # 453 dots. Subsequent visible lines each run for 456 dots.
  def scanline(startup: false, divided: false)
    @modes = []
    @dots = []
    @pixels = []
    @colors = []
    (startup ? 453 : 456).times do |dot|
      if divided
        # VRAM still clocks on all seven intervening system edges.
        @video.tick(7, ce: 0, vram_data: @banks[0][@bus], vram1_data: @banks[1][@bus])
        @bus = @video[:vram_addr]
      end
      # Sample after VRAM settles on clock low, before the rising edge.
      @video.tick(ce: 1, vram_data: @banks[0][@bus], vram1_data: @banks[1][@bus]) do
        yield dot if block_given?
        @bus = @video[:vram_addr]
        @modes << @video[:mode]
        if @video[:lcd_clkena] == 1
          @dots << dot
          @pixels << @video[:lcd_data_gb]
          @colors << @video[:lcd_data]
        end
      end
    end
    @video.drive(ce: 0)
  end

  it 'emits a full 160-dot row with both background bitplanes and one tile per eight pixels', timeout: 120 do
    with_lcd(program: @mlir) do
      @banks[0][0, 2] = [0x55, 0xff]
      @banks[0][0x1801] = 1
      @banks[0][16, 2] = [0xff, 0x33]
      write_reg(0x40, 0x91)
      scanline(startup: true)
      expect(@dots).to eq((92...252).to_a)
      expect(@pixels).to eq([2, 3] * 4 + [1, 1, 3, 3] * 2 + [2, 3] * 72)
      expect(@modes).to eq([0] * 78 + [3] * 172 + [0] * 203)
    end
  end

  it 'samples FF47 one dot before each LCD pixel, including the last two in HBlank', timeout: 90 do
    with_lcd(ruby: false, regs: { 0x47 => 0 }) do
      # Writes at dots 156 and 170 reach the LCD at 158 and 172 in
      # video.v. A pulse at 249 affects only the last pixel (dot 251).
      writes = { 156 => 0xff, 170 => 0, 249 => 0xff, 250 => 0 }
      write_reg(0x40, 0x91)
      scanline(startup: true) do |dot|
        if writes.key?(dot)
          @video.drive(cpu_wr: 1, cpu_sel_reg: 1, cpu_addr: 0x47, cpu_di: writes.fetch(dot))
        elsif writes.key?(dot - 1)
          @video.drive(cpu_wr: 0, cpu_sel_reg: 0)
        end
      end
      expect(@dots).to eq((92...252).to_a)
      expect(@modes[249, 3]).to eq([3, 0, 0])
      expect(@pixels).to eq([0] * 66 + [3] * 14 + [0] * 79 + [3])
    end
  end

  it 'charges fine scroll to mode 3 when the window is off', timeout: 60 do
    with_lcd(ruby: false, regs: { 0x43 => 7, 0x4b => 0 }) do
      # The last bit of tile 0 and the first bits of tile 1 must not be
      # discarded together when the fine scroll straddles a tile reload.
      @banks[0][0, 2] = [0x01, 0x00]
      @banks[0][0x1801] = 1
      @banks[0][16, 2] = [0xe0, 0xc0]
      write_reg(0x40, 0x91)
      scanline(startup: true)
      expect(@pixels.length).to eq(160)
      expect(@dots).to eq((99...259).to_a)
      expect(@pixels.first(9)).to eq([1, 3, 3, 1, 0, 0, 0, 0, 0])
    end
  end

  it 'reproduces the WX=0 edge when fine scroll reaches seven', timeout: 60 do
    # With WX=0, fine scroll 6 and 7 fetch the same first pixel.
    # The last step costs one more dot. Other WX values do not.
    [[0, 0, 7, 98], [0, 1, 1, 100], [0, 6, 6, 105], [0, 7, 6, 106], [1, 0, 6, 98]].each do |wx, scx, offset, start|
      with_lcd(ruby: false, regs: { 0x43 => scx, 0x4b => wx }) do
        @banks[0][0x1c00, 32] = [1] * 32
        @banks[0][16, 2] = [0xe0, 0xcc]
        write_reg(0x40, 0xf1)
        scanline(startup: true)
        expect(@pixels).to eq([3, 3, 1, 0, 2, 2, 0, 0].rotate(offset) * 20)
        expect(@dots).to eq((start...(start + 160)).to_a)
      end
    end
  end

  it 'wraps scrolled tile-map columns and uses the signed tile base in LCDC mode zero', timeout: 60 do
    with_lcd(ruby: false, regs: { 0x43 => 248, 0x42 => 252 }) do
      @banks[0][0x1bff] = 0x80
      @banks[0][0x1be0] = 0
      @banks[0][0x808, 2] = [0xff, 0]
      @banks[0][0x1008, 2] = [0, 0xff]
      write_reg(0x40, 0x81)
      scanline(startup: true)
      expect(@pixels).to eq([1] * 8 + [2] * 152)
    end
  end

  it 'restarts the window fetch and advances its own row only after visible window lines', timeout: 60 do
    with_lcd(ruby: false, regs: { 0x4a => 1, 0x4b => 15 }) do
      @banks[0][0x1c00] = 1
      @banks[0][16, 4] = [0xff, 0, 0, 0xff]
      write_reg(0x40, 0xf1)
      scanline(startup: true)
      expect(@pixels).to eq([0] * 160)
      scanline
      expect(@pixels).to eq([0] * 8 + [1] * 8 + [0] * 144)
      expect(@modes.count(3)).to eq(178)
      write_reg(0x40, 0xd1)
      scanline
      expect(@pixels).to eq([0] * 160)
      write_reg(0x40, 0xf1)
      scanline
      expect(@pixels).to eq([0] * 8 + [2] * 8 + [0] * 144)
    end
  end

  it 'carries a DMG WX=166 match across the line boundary', timeout: 60 do
    with_lcd(ruby: false, regs: { 0x4b => 166 }) do
      @banks[0][0x1c00] = 1
      @banks[0][16, 2] = [0xff, 0]
      write_reg(0x40, 0xf1)
      scanline(startup: true)
      expect(@pixels).to eq([0] * 160)
      scanline
      expect(@pixels).to eq([1] * 8 + [0] * 152)
      expect(@dots).to eq((94...254).to_a)
    end
  end

  it 'keeps independent CGB background and object palettes and wraps their byte indices' do
    with_lcd(color: true) do
      [[0x68, 0xab], [0x6a, 0xcd]].each do |reg, byte|
        write_reg(reg, 0xbf)
        write_reg(reg + 1, byte)
        expect(read_reg(reg)).to eq(0xc0)
      end
      [[0x68, 0xab], [0x6a, 0xcd]].each do |reg, byte|
        write_reg(reg, 0x3f)
        expect(read_reg(reg + 1)).to eq(byte)
        expect(read_reg(reg)).to eq(0x7f)
      end
    end
  end

  it 'blocks mode 3 palette access while still advancing the CGB byte index', timeout: 90 do
    with_lcd(color: true) do
      write_reg(0x68, 5)
      write_reg(0x69, 0x52)
      write_reg(0x68, 0x85)
      write_reg(0x40, 0x91)
      @video.tick(78, ce: 1)
      @video.drive(ce: 0)
      write_reg(0x69, 0x73)
      expect(read_reg(0x68)).to eq(0xc6)
      write_reg(0x68, 5)
      expect(read_reg(0x69)).to eq(0xff)
      @video.tick(172, ce: 1)
      expect(read_reg(0x69)).to eq(0x52)
    end
  end

  it 'uses bank 1 tile attributes for palette, bank select, horizontal and vertical flip', timeout: 120 do
    with_lcd(color: true) do
      # Only the rightmost pixel on row seven of the bank-1 tile is set.
      # Both flips move that one pixel to the top left of this tile only.
      @banks[1][0x1800] = 0x6b
      @banks[1][14] = 1
      set_palette(3 * 4 + 1, 0x3456)
      set_palette(3 * 4, 0x4321)
      set_palette(0, 0x1234)
      write_reg(0x40, 0x91)
      scanline(startup: true)
      expect(@pixels).to eq([1] + [0] * 159)
      expect(@colors).to eq([0x3456] + [0x4321] * 7 + [0x1234] * 152)
    end
  end

  it 'holds a new STAT request through the seven inactive CPU clocks of the divider', timeout: 30 do
    with_lcd(regs: { 0x41 => 0x40 }) do
      write_reg(0x40, 0x91)
      expect(@video[:irq]).to eq(1)
      @video.tick(7, ce: 0, ce_cpu: 0)
      expect(@video[:irq]).to eq(1)
      @video.tick(ce: 1, ce_cpu: 1)
      expect(@video[:irq]).to eq(0)
      @video.tick(7, ce: 0, ce_cpu: 0)
      expect(@video[:irq]).to eq(0)
    end
  end

  # In video.v the OAM and HBlank STAT sources come from different
  # latches than the mode bits. Measure each edge from LCD enable.
  def stat_edges(sources)
    with_lcd(ruby: false, regs: { 0x41 => sources }) do
      write_reg(0x40, 0x91)
      @video.drive(ce: 1)
      (0...912).select do
        rising = @video[:irq] == 1
        @video.tick
        rising
      end
    end
  end

  it 'requests OAM STAT two dots before each normal search', timeout: 60 do
    expect(stat_edges(0x20)).to eq([451, 907])
  end

  it 'requests HBlank STAT one dot after drawing ends', timeout: 60 do
    expect(stat_edges(0x08)).to eq([251, 706])
  end

  it 'blocks a second STAT request when the OAM source overlaps HBlank', timeout: 60 do
    expect(stat_edges(0x28)).to eq([251, 706])
  end

  it 'pulses STAT once for overlapping LY, OAM and HBlank conditions', timeout: 180 do
    with_lcd(regs: { 0x41 => 0x68 }) do
      write_reg(0x40, 0x91)
      expect(@video[:irq]).to eq(1)
      @video.tick(1, ce: 1)
      expect(@video[:irq]).to eq(0)
      @video.tick(77)
      expect(@video[:mode]).to eq(3)
      expect(@video[:irq]).to eq(0)
      @video.tick(172)
      expect(@video[:mode]).to eq(0)
      expect(@video[:irq]).to eq(0) # LYC still holds the shared line high
      @video.tick(203)
      expect(@video[:mode]).to eq(2)
      expect(@video[:irq]).to eq(0) # The HBlank and OAM sources overlapped
      @video.tick(252)
      expect(@video[:mode]).to eq(0)
      expect(@video[:irq]).to eq(0)
      @video.tick
      expect(@video[:irq]).to eq(1) # The second line has no LY match
      @video.tick
      expect(@video[:irq]).to eq(0)
    end
  end

  it 'enables the STAT line for a DMG write only while the write strobe is high' do
    [false, true].each do |color|
      with_lcd(color: color) do
        write_reg(0x40, 0x91)
        @video.drive(cpu_addr: 0x41, cpu_sel_reg: 1, cpu_di: 0, cpu_wr: 1)
        expect(@video[:irq]).to eq(color ? 0 : 1)
        @video.tick
        @video.drive(cpu_wr: 0)
        expect(@video[:irq]).to eq(0)
      end
    end
  end

  it 'clocks 154 lines through VBlank and the one-dot DMG STAT transition', timeout: 180 do
    with_lcd(ruby: false, backend: :compiler, regs: { 0x41 => 0x30 }, program: @mlir) do
      write_reg(0x40, 0x91)
      @video.drive(ce: 1)
      144.times do |line|
        expect(read_reg(0x44)).to eq(line)
        expect(@video[:mode]).to eq(line.zero? ? 0 : 2)
        expect(@video[:oam_cpu_allow]).to eq(line.zero? ? 1 : 0)
        @video.tick(line.zero? ? 76 : 78)
        expect(@video[:vram_cpu_allow]).to eq(1)
        @video.tick
        expect(@video[:vram_cpu_allow]).to eq(0)
        expect(@video[:oam_cpu_allow]).to eq(0)
        @video.tick
        expect(@video[:mode]).to eq(3)
        @video.tick(172)
        expect(@video[:mode]).to eq(0)
        expect(@video[:vram_cpu_allow]).to eq(0)
        expect(@video[:oam_cpu_allow]).to eq(0)
        @video.tick
        expect(@video[:vram_cpu_allow]).to eq(1)
        expect(@video[:oam_cpu_allow]).to eq(1)
        @video.tick(line.zero? ? 198 : 199)
        expect(read_reg(0x44)).to eq(line)
        @video.tick
        expect(read_reg(0x44)).to eq(line + 1)
        expect(@video[:irq]).to eq(0)
        @video.tick
        # At the end of line 143 the OAM source also rises. VBlank
        # replaces it two dots later without a second STAT edge.
        expect(@video[:irq]).to eq(1)
        @video.tick
        expect(@video[:irq]).to eq(0)
        expect(@video[:oam_cpu_allow]).to eq(line == 143 ? 1 : 0)
        expect(@video[:vblank_irq]).to eq(0)
        @video.tick
      end
      (144..151).each do |line|
        expect(@video[:irq]).to eq(0)
        expect(@video[:vblank_irq]).to eq(line == 144 ? 1 : 0)
        expect(@video[:mode]).to eq(1)
        expect(@video[:vram_cpu_allow]).to eq(1)
        expect(@video[:oam_cpu_allow]).to eq(1)
        @video.tick
        expect(@video[:vblank_irq]).to eq(0)
        @video.tick(451)
        expect(read_reg(0x44)).to eq(line)
        @video.tick
        expect(read_reg(0x44)).to eq(line + 1)
        @video.tick(3)
      end
      expect(read_reg(0x44)).to eq(152)
      @video.tick(452)
      # During the last physical line FF44 returns to zero well before mode 2.
      # STAT compares the new value independently, eight dots into that line.
      ly, coincidence = Array.new(13) do
        values = [read_reg(0x44), (read_reg(0x41) >> 2) & 1]
        @video.tick
        values
      end.transpose
      expect(ly).to eq([152] + [153] * 6 + [0] * 6)
      expect(coincidence).to eq([0] * 12 + [1])
      @video.tick(445)
      expect(read_reg(0x41) & 3).to eq(1)
      @video.tick
      expect(read_reg(0x41) & 3).to eq(0)
      expect(@video[:oam_cpu_allow]).to eq(0)
      @video.tick
      expect(read_reg(0x41) & 3).to eq(2)
      expect(read_reg(0x44)).to eq(0)
      expect(@video[:irq]).to eq(0)
    end
  end

  describe 'object pipeline' do
    it 'shares OAM with state transfers and locks out CPU access during mode 2', timeout: 120 do
      with_lcd do
        put_sprite(39, x: 19, y: 16, tile: 6, flags: 0x60)
        expect((156..160).map { |a| read_oam(a) }).to eq([16, 19, 6, 0x60, 0xff])
        @video.drive(savestate_oamram_addr: 159)
        expect(@video[:savestate_oamram_read_data]).to eq(0x60)
        @video.tick(savestate_oamram_wren: 1, savestate_oamram_write_data: 0x80)
        @video.drive(savestate_oamram_wren: 0)
        expect(read_oam(159)).to eq(0x80)
        write_reg(0x40, 0x93)
        expect(read_oam(159)).to eq(0x80) # No OAM search on startup
        @video.tick(453, ce: 1)
        @video.drive(ce: 0)
        expect(@video[:mode]).to eq(2)
        expect(read_oam(159)).to eq(0xff)
        put_sprite(39, x: 35)
        write_reg(0x40, 0)
        expect(read_oam(157)).to eq(19)
      end
    end

    it 'transfers 160 bytes from the DMA source on every fourth CPU clock', timeout: 60 do
      with_lcd(ruby: false) do
        write_reg(0x46, 0xc0)
        expect(read_oam(0)).to eq(0xff)
        160.times do |byte|
          expect(@video[:dma_addr]).to eq(0xc000 + byte)
          @video.tick(3, dma_data: 0xff)
          if byte == 159
            @video.tick(5, ce_cpu: 0)
            expect(@video[:dma_rd]).to eq(1)
          end
          @video.tick(ce_cpu: 1, dma_data: byte ^ 0x5a)
        end
        expect(@video[:dma_rd]).to eq(0)
        expect((0...160).map { |a| read_oam(a) }).to eq(Array.new(160) { |i| i ^ 0x5a })
      end
    end

    # The first OAM search after enabling the panel is on LY=1.
    # Test objects therefore start at Y=17 by default.
    def object_line(lcdc = 0x93)
      write_reg(0x40, lcdc)
      @video.tick(453, ce: 1)
      scanline
    end

    it 'skips OAM search on the first line after LCD enable', timeout: 60 do
      with_lcd(ruby: false) do
        @banks[0][16, 4] = [0xff] * 4
        put_sprite(0, x: 8, y: 16)
        write_reg(0x40, 0x93)
        scanline(startup: true)
        expect(@dots).to eq((92...252).to_a)
        expect(@pixels).to eq([0] * 160)
        scanline
        expect(@dots).to eq((105...265).to_a)
        expect(@pixels).to eq([3] * 8 + [0] * 152)
      end
    end

    it 'waits for the BG fetch at most once per tile, including clipped sprites and fine scroll', timeout: 90 do
      # Each tuple lists X coordinates, SCX and OBJ stall dots. These
      # are relative to the 172 + fine-scroll baseline in video.v.
      probes = [[[0], 0, 11], [[1], 0, 10], [[3], 0, 8], [[7], 0, 6],
                [[8], 0, 11], [[9], 0, 10], [[11], 0, 8], [[12], 0, 7],
                [[13], 0, 6], [[166], 0, 6], [[168], 0, 0],
                [[8, 8], 0, 17], [[8, 9], 0, 17], [[8, 12], 0, 17], [[8, 16], 0, 22],
                [[8], 1, 10], [[8], 4, 7], [[8], 7, 6]]
      with_lcd(ruby: false) do
        probes.each do |positions, scroll, penalty|
          write_reg(0x40, 0)
          write_reg(0x43, scroll)
          put_sprite(0, x: positions.first)
          put_sprite(1, x: positions.fetch(1, 255))
          object_line
          expect(@dots.length).to eq(160)
          expect(@modes.count(3)).to eq(172 + scroll + penalty), "X=#{positions}, SCX=#{scroll}"
        end
      end
    end

    it 'holds the high object plane through a full clock divider period', timeout: 60 do
      with_lcd(ruby: false) do
        @banks[0][17] = 0xff
        put_sprite(0, x: 8)
        write_reg(0x40, 0x93)
        @video.tick(453, ce: 1)
        scanline(divided: true)
        expect(@pixels).to eq([2] * 8 + [0] * 152)
      end
    end

    it 'compares clipped objects at their original X before applying DMG priority', timeout: 60 do
      with_lcd(ruby: false) do
        @banks[0][16] = 0xff
        @banks[0][33] = 0xff
        put_sprite(0, x: 5, tile: 2)
        put_sprite(1, x: 4, tile: 1)
        object_line
        expect(@pixels).to eq([1] * 4 + [2] + [0] * 155)
      end
    end

    it 'honors CGB tile priority except on color zero or with LCDC priority disabled', timeout: 60 do
      with_lcd(color: true, ruby: false) do
        @banks[1][0x1800] = 0x80
        @banks[0][2] = 0x55
        @banks[0][17] = 0xff
        set_palette(1, 0x1234)
        set_palette(2, 0x4321, obj: true)
        put_sprite(0, x: 8)
        object_line
        expect(@colors).to eq([0x4321, 0x1234] * 4 + [0, 0x1234] * 76)
        write_reg(0x40, 0)
        object_line(0x92)
        expect(@colors).to eq([0x4321] * 8 + [0, 0x1234] * 76)
      end
    end

    it 'serializes flipped tile planes, pauses the background and preserves its next dot', timeout: 180 do
      with_lcd do
        @banks[0][2] = 0x55
        @banks[0][16, 2] = [0x80, 0x80]
        @banks[0][30, 2] = [0x01, 0x02]
        put_sprite(0, x: 8, flags: 0x60)
        put_sprite(1, x: 16)
        object_line
        expect(@pixels).to eq([1, 2, 0, 1, 0, 1, 0, 1, 3, 1] + [0, 1] * 75)
        expect(@modes.count(3)).to eq(194)
        expect(@dots[8] - @dots[7]).to eq(12)
      end
    end

    it 'selects the lower tile of a vertically flipped tall sprite and clips the left edge', timeout: 60 do
      with_lcd(ruby: false) do
        @banks[0][62, 2] = [0x03, 0x01]
        put_sprite(0, x: 2, tile: 2, flags: 0x40)
        object_line(0x97)
        expect(@pixels).to eq([1, 3] + [0] * 158)
      end
    end

    it 'limits each line to the first ten intersecting OAM entries, including hidden X positions', timeout: 60 do
      with_lcd(ruby: false) do
        @banks[0][16, 4] = [0xff] * 4
        10.times { |i| put_sprite(i, x: 0) }
        put_sprite(10, x: 8)
        object_line
        expect(@pixels).to eq([0] * 160)
        write_reg(0x40, 0)
        put_sprite(0, x: 8, y: 24)
        object_line
        expect(@pixels).to eq([3] * 8 + [0] * 152)
      end
    end

    it 'applies OBJ priority to nonzero background colors and selects DMG object palette one', timeout: 60 do
      with_lcd(ruby: false, regs: { 0x49 => 0x08 }) do
        @banks[0][2] = 0x55
        @banks[0][16] = 0xff
        put_sprite(0, x: 8, flags: 0x90)
        object_line
        expect(@pixels).to eq([2, 1] * 4 + [0, 1] * 76)
      end
    end

    it 'uses CGB OAM priority unless the boot ROM selected DMG X priority in FF6C', timeout: 60 do
      [0, 1].each do |dmg_order|
        with_lcd(color: true, ruby: false) do
          @video.drive(boot_rom_en: 1)
          write_reg(0x6c, dmg_order)
          expect(read_reg(0x6c)).to eq(0xfe | dmg_order)
          @video.drive(boot_rom_en: 0)
          # In game mode writes update the readable bit, not the latched order.
          write_reg(0x6c, dmg_order ^ 1)
          @banks[1][16] = 0xff
          @banks[1][33] = 0xff
          set_palette(5, 0x1234, obj: true)
          set_palette(6, 0x5678, obj: true)
          put_sprite(0, x: 12, tile: 2, flags: 9)
          put_sprite(1, x: 8, tile: 1, flags: 9)
          object_line
          expected = dmg_order == 1 ? [0x1234] * 8 + [0x5678] * 4 : [0x1234] * 4 + [0x5678] * 8
          expect(@colors).to eq(expected + [0] * 148)
        end
      end
    end
  end
end
