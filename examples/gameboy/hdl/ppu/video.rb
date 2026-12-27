# Game Boy PPU (Pixel Processing Unit)
# Corresponds to: reference/rtl/video.v
#
# The PPU handles:
# - Background tile rendering
# - Window tile rendering
# - Sprite/OBJ rendering
# - LCD timing and mode control
# - VRAM and OAM access arbitration
#
# PPU Modes (from STAT register):
# - Mode 0 (H-Blank): CPU can access VRAM and OAM
# - Mode 1 (V-Blank): CPU can access VRAM and OAM
# - Mode 2 (OAM Search): CPU can access VRAM only
# - Mode 3 (Drawing): CPU cannot access VRAM or OAM

require_relative '../../../../lib/rhdl'
require_relative '../../../../lib/rhdl/dsl/behavior'
require_relative '../../../../lib/rhdl/dsl/sequential'
require_relative '../../../../lib/rhdl/dsl/memory'

module RHDL
  module Examples
    module GameBoy
      class Video < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential
    include RHDL::DSL::Memory

    # Standalone tests start after boot. The board supplies a cold reset value.
    parameter :reset_lcdc, default: 0x91

    input :reset
    input :clk
    input :ce              # 4 MHz CPU clock enable
    input :ce_n            # 4 MHz inverted clock enable
    input :ce_cpu          # CPU clock enable (4 or 8 MHz)
    input :is_gbc           # Game Boy Color mode
    input :isGBC_mode      # GBC mode enabled
    input :megaduck        # Megaduck mode

    input :boot_rom_en     # Boot ROM enabled

    # CPU interface
    input :cpu_sel_oam     # OAM access
    input :cpu_sel_reg     # Register access
    input :cpu_addr, width: 8   # CPU address (low byte)
    input :cpu_wr          # CPU write
    input :cpu_di, width: 8     # CPU data in
    output :cpu_do, width: 8    # CPU data out

    # LCD interface
    output :lcd_on
    output :lcd_clkena
    output :lcd_data, width: 15    # RGB555 pixel data
    output :lcd_data_gb, width: 2  # 2-bit DMG pixel data
    output :lcd_vsync

    # Interrupt outputs
    output :irq            # STAT interrupt
    output :vblank_irq     # VBlank interrupt

    # VRAM interface
    output :mode, width: 2
    output :oam_cpu_allow
    output :vram_cpu_allow
    output :vram_rd
    output :vram_addr, width: 13
    input :vram_data, width: 8

    # VRAM bank 1 (GBC)
    input :vram1_data, width: 8

    # DMA interface
    output :dma_rd
    output :dma_addr, width: 16
    input :dma_data, width: 8

    # Extra sprite feature
    input :extra_spr_en
    input :extra_wait

    # Save state interface (simplified)
    input :savestate_oamram_addr, width: 8
    input :savestate_oamram_wren
    input :savestate_oamram_write_data, width: 8
    output :savestate_oamram_read_data, width: 8

    # Internal registers
    # FF40 - LCDC (LCD Control)
    wire :lcdc, width: 8
    wire :lcdc_on              # Bit 7: LCD enable
    wire :lcdc_win_tile_map    # Bit 6: Window tile map select
    wire :lcdc_win_ena         # Bit 5: Window enable
    wire :lcdc_tile_data_sel   # Bit 4: BG/Window tile data select
    wire :lcdc_bg_tile_map     # Bit 3: BG tile map select
    wire :lcdc_spr_siz         # Bit 2: Sprite size (0=8x8, 1=8x16)
    wire :lcdc_spr_ena         # Bit 1: Sprite enable
    wire :lcdc_bg_ena          # Bit 0: BG enable (DMG) / BG priority (CGB)

    # FF41 - STAT (LCD Status)
    wire :stat, width: 8

    # FF42-FF43 - SCY, SCX (Scroll)
    wire :scy, width: 8
    wire :scx, width: 8

    # FF44 - LY (Line counter, read-only)
    wire :h_cnt, width: 7      # Horizontal counter (0-113 at 1MHz)
    wire :h_div_cnt, width: 2  # Divide by 4
    wire :v_cnt, width: 8      # Physical line (0-153)
    wire :ly, width: 8         # CPU-visible line
    wire :lyc_match

    # FF45 - LYC (LY Compare)
    wire :lyc, width: 8

    # FF46 - DMA
    wire :dma_reg, width: 8
    wire :dma_active
    wire :dma_cnt, width: 10

    # FF47-FF49 - Palettes (DMG)
    wire :bgp, width: 8
    wire :obp0, width: 8
    wire :obp1, width: 8

    # FF4A-FF4B - WY, WX (Window position)
    wire :wy, width: 8
    wire :wx, width: 8

    # FF68-FF6B - Color palettes (GBC)
    wire :bgpi, width: 6
    wire :bgpi_ai
    wire :obpi, width: 6
    wire :obpi_ai

    wire :opri
    wire :prio_dmg
    wire :palette_wr
    wire :palette_addr, width: 7
    wire :palette_data, width: 8
    wire :color_lo, width: 8
    wire :color_hi, width: 8

    # FF69 and FF6B expose two banks of 32 little-endian RGB555 colors.
    memory :palettes, depth: 128, width: 8 do |m|
      m.write_port clock: :clk, enable: :palette_wr, addr: :palette_addr, data: :cpu_di
    end

    # Mode signals
    wire :stat_level
    wire :stat_last
    wire :mode_wire, width: 2
    wire :vblank
    wire :oam_eval
    wire :mode3
    wire :drawing_last_dot
    wire :line_end
    wire :dot, width: 9
    wire :fetch_active
    wire :row_valid
    wire :window_start
    wire :window_active
    wire :window_carry
    wire :window_clip, width: 3
    wire :pcnt, width: 8        # Visible dots emitted on the current line
    wire :win_line, width: 8    # Counts only lines on which the window drew
    wire :discard, width: 3
    wire :fetch_phase, width: 3
    wire :fetch_col, width: 5
    wire :tile_num, width: 8
    wire :tile_attr, width: 8
    wire :tile_lo, width: 8
    wire :tile_byte, width: 8
    wire :fifo_lo, width: 8
    wire :fifo_hi, width: 8
    wire :fifo_attr, width: 8
    wire :pixel_color, width: 2
    wire :palette_color, width: 2
    wire :pixel_pop
    # Bit 7 enables the DMG shade, bit 6 selects OBJ and bits 5..3
    # select the CGB palette. Bit 2 selects OBP1 and bits 1..0 are color.
    wire :palette_index, width: 8
    wire :palette_valid
    wire :lcd_valid
    wire :lcd_shade, width: 2
    wire :lcd_rgb, width: 15

    # OAM search, DMA and OBJ tile fetch. Each queue entry carries
    # the rank, BG priority, CGB palette, DMG palette and color (4+1+3+1+2).
    wire :draw_dot, width: 9    # Current dot excluding waits for OBJ data
    wire :obj_ce
    wire :obj_scan_ready
    wire :obj_x, width: 8
    wire :obj_tile, width: 6
    wire :last_obj_tile, width: 6
    wire :obj_elapsed, width: 4
    wire :obj_delay, width: 3
    wire :obj_reset
    wire :obj_match
    wire :obj_active
    wire :obj_done
    wire :obj_addr, width: 11
    wire :obj_attr, width: 8
    wire :obj_index, width: 4
    wire :obj_clip, width: 3
    wire :obj_phase, width: 3
    wire :obj_byte, width: 8
    wire :obj_lo, width: 8
    wire :obj_bits_lo, width: 8
    wire :obj_bits_hi, width: 8
    wire :obj_visible
    wire :oam_we
    wire :oam_addr, width: 8
    wire :oam_data, width: 8
    wire :oam_byte, width: 8
    8.times { |lane| wire :"fifo_obj_#{lane}", width: 11 }

    instance :sprites_unit, Sprites
    port :clk => [:sprites_unit, :clk]
    port :obj_ce => [:sprites_unit, :ce]
    port :ce_cpu => [:sprites_unit, :ce_cpu]
    port :lcdc_spr_siz => [:sprites_unit, :size16]
    port :lcdc_spr_ena => [:sprites_unit, :sprite_en]
    port :is_gbc => [:sprites_unit, :is_gbc]
    port :lcdc_on => [:sprites_unit, :lcd_on]
    port :v_cnt => [:sprites_unit, :v_cnt]
    port :obj_x => [:sprites_unit, :h_cnt]
    port :oam_eval => [:sprites_unit, :oam_eval]
    port :obj_match => [:sprites_unit, :oam_fetch]
    port :obj_reset => [:sprites_unit, :oam_eval_reset]
    port :obj_done => [:sprites_unit, :sprite_fetch_done]
    port [:sprites_unit, :sprite_fetch] => :obj_active
    port [:sprites_unit, :sprite_index] => :obj_index
    port [:sprites_unit, :sprite_addr] => :obj_addr
    port [:sprites_unit, :sprite_attr] => :obj_attr
    port [:sprites_unit, :sprite_clip] => :obj_clip

    port :dma_active => [:sprites_unit, :dma_active]
    port :oam_we => [:sprites_unit, :oam_wr]
    port :oam_addr => [:sprites_unit, :oam_addr_in]
    port :oam_data => [:sprites_unit, :oam_di]
    port [:sprites_unit, :oam_do] => :oam_byte
    port :savestate_oamram_addr => [:sprites_unit, :savestate_oamram_addr]
    port :savestate_oamram_wren => [:sprites_unit, :savestate_oamram_wren]
    port :savestate_oamram_write_data => [:sprites_unit, :savestate_oamram_write_data]
    port [:sprites_unit, :savestate_oamram_read_data] => :savestate_oamram_read_data

    # Combinational logic
    behavior do
      # LCDC bit extraction (with Megaduck differences)
      lcdc_on <= mux(megaduck, lcdc[7], lcdc[7])
      lcdc_win_tile_map <= mux(megaduck, lcdc[3], lcdc[6])
      lcdc_win_ena <= mux(megaduck, lcdc[5], lcdc[5])
      lcdc_tile_data_sel <= mux(megaduck, lcdc[4], lcdc[4])
      lcdc_bg_tile_map <= mux(megaduck, lcdc[2], lcdc[3])
      lcdc_spr_siz <= mux(megaduck, lcdc[1], lcdc[2])
      lcdc_spr_ena <= mux(megaduck, lcdc[0], lcdc[1])
      lcdc_bg_ena <= mux(megaduck, lcdc[6], lcdc[0]) | (is_gbc & isGBC_mode)

      # LCD on output
      lcd_on <= lcdc_on

      # Restarting the LCD skips OAM search and begins at dot 3.
      # Drawing starts 78 clocks later, at dot 81. The next lines
      # each have 456 dots including 80 for OAM search. Mode 3 ends
      # after 160 pixels regardless of scroll, window and object stalls.
      dot <= cat(h_cnt, h_div_cnt)
      line_end <= ce & (dot == lit(455, width: 9))
      vblank <= lcdc_on & (v_cnt >= lit(144, width: 8))
      first_line = ~obj_scan_ready
      oam_eval <= lcdc_on & ~vblank & (dot < mux(first_line, lit(81, width: 9), lit(80, width: 9)))
      mode3 <= lcdc_on & ~vblank & ~oam_eval & (pcnt < lit(160, width: 8))
      fetch_active <= mode3 & (draw_dot >= lit(86, width: 9))

      # A window left of X=0 starts fetching during the hidden dots.
      # In the WX=0 case the first SCX step delays the fetch by a dot,
      # and SCX=7 keeps the same first pixel as SCX=6.
      fine = scx[2..0]
      wx_zero = (wx == lit(0, width: 8)) & (fine != lit(0, width: 3))
      clipped = mux(wx < lit(7, width: 8), lit(7, width: 3) - wx[2..0], lit(0, width: 3))
      window_clip <= mux(wx_zero, mux(fine == lit(7, width: 3), lit(6, width: 3), fine), clipped)
      first_dot = lit(92, width: 9) + fine + wx_zero - window_clip
      visible = row_valid & (discard == lit(0, width: 3))
      before_left = (wx < lit(8, width: 8)) & (draw_dot == first_dot)
      onscreen = (wx >= lit(8, width: 8)) & visible & (pcnt == (wx - lit(7, width: 8))[7..0])
      # On DMG the WX=166 match survives HBlank and VBlank. The next
      # line begins with a window tile in place of the first BG tile.
      ordinary = (before_left | onscreen) & (v_cnt >= wy) & (is_gbc | (wx != lit(166, width: 8)))
      carried = window_carry & (draw_dot == lit(86, width: 9))
      window_start <= mode3 & lcdc_win_ena & lcdc_bg_ena & ~window_active & (ordinary | carried)
      # The first line following LCD enable bypasses OAM search.
      # Otherwise mode 2 evaluates one entry every two dots.
      obj_ce <= ce & (~oam_eval | (obj_scan_ready & h_div_cnt[0]))
      obj_reset <= reset | ~lcdc_on | line_end

      # Compare the eight hidden X positions in order before X=8
      # reaches the first visible dot. X=0 stalls but emits no pixels.
      hidden = (draw_dot >= lit(84, width: 9)) & (draw_dot < lit(92, width: 9))
      obj_x <= mux(hidden, (draw_dot - lit(84, width: 9))[7..0], (pcnt + lit(8, width: 8))[7..0])
      obj_match <= mode3 & (hidden | (visible & ~window_start))

      # The first object on a tile waits 0–5 dots for its background
      # fetch to finish. Subsequent objects there cost only six dots.
      position = mux(window_active, (obj_x - wx - lit(1, width: 8))[7..0],
                     (obj_x + scx[2..0])[7..0])
      obj_tile <= cat(window_active, position[7..3])
      wait_bg = (obj_tile != last_obj_tile) & (position[2..0] < lit(5, width: 3))
      obj_delay <= mux(wait_bg, lit(5, width: 3) - position[2..0], lit(0, width: 3))
      obj_phase <= mux(obj_elapsed < obj_delay, lit(0, width: 3), (obj_elapsed - obj_delay)[2..0])
      obj_done <= ce & obj_active & (obj_phase == lit(5, width: 3))
      pixel_pop <= ce & mode3 & visible & ~window_start & ~obj_active
      lcd_clkena <= ce & lcdc_on & lcd_valid

      # Synchronous VRAM needs one address cycle and one data cycle.
      # Fetch the next tile in parallel with draining the current row.
      window = window_start | window_active
      map_bit = mux(window, lcdc_win_tile_map, lcdc_bg_tile_map)
      col = mux(window_start, lit(0, width: 5), fetch_col)
      y = mux(window, win_line, (v_cnt + scy)[7..0])
      map_addr = cat(lit(3, width: 2), map_bit, y[7..3], col)
      row = mux(tile_attr[6], ~y[2..0], y[2..0])
      # Signed IDs 80..FF refer to the same bytes as unsigned 80..FF.
      tile_page = ~lcdc_tile_data_sel & ~tile_num[7]
      tile_addr = cat(tile_page, tile_num, row, fetch_phase[2])
      tile_read = (fetch_phase[2..1] == lit(1, width: 2)) | (fetch_phase[2..1] == lit(2, width: 2))
      bg_addr = mux(tile_read & ~window_start, tile_addr, map_addr)
      # Restore the stalled BG address on the last sprite dot so the
      # synchronous port is ready when the background fetch resumes.
      # The RAM clocks even when CE is low. Keep driving the high
      # plane through every intervening system clock.
      reading_obj = obj_active & ~obj_done
      vram_addr <= mux(reading_obj, cat(lit(0, width: 1), obj_addr, obj_phase[2]), bg_addr)
      tile_byte <= mux(tile_attr[3], vram1_data, vram_data)

      cgb = is_gbc & isGBC_mode
      obj_byte <= mux(cgb & obj_attr[3], vram1_data, vram_data)
      obj_bits_lo <= mux(obj_attr[5], cat(*8.times.map { |i| obj_lo[i] }), obj_lo) << obj_clip
      obj_bits_hi <= mux(obj_attr[5], cat(*8.times.map { |i| obj_byte[i] }), obj_byte) << obj_clip

      bg_color = cat(fifo_hi[7], fifo_lo[7])
      bg_opaque = lcdc_bg_ena & (bg_color != lit(0, width: 2))
      behind = mux(cgb, lcdc[0] & (fifo_obj_0[6] | fifo_attr[7]), fifo_obj_0[6])
      obj_visible <= lcdc_spr_ena & (fifo_obj_0[1..0] != lit(0, width: 2)) & ~(bg_opaque & behind)
      pixel_color <= mux(obj_visible, fifo_obj_0[1..0], bg_color)

      # The DMG resolves transparency and priority before looking up
      # the shade in BGP, OBP0 or OBP1.
      palette = mux(palette_index[6], mux(palette_index[2], obp1, obp0), bgp)
      shade = palette_index[1..0]
      palette_color <= mux(shade == lit(0, width: 2), palette[1..0],
                       mux(shade == lit(1, width: 2), palette[3..2],
                       mux(shade == lit(2, width: 2), palette[5..4], palette[7..6])))
      lcd_data_gb <= mux(lcd_clkena, lcd_shade, lit(0, width: 2))

      palette_addr <= cat(cpu_addr[1], mux(cpu_addr[1], obpi, bgpi))
      palette_reg = (cpu_addr == lit(0x69, width: 8)) | (cpu_addr == lit(0x6b, width: 8))
      palette_wr <= is_gbc & isGBC_mode & ce_cpu & cpu_sel_reg & cpu_wr & palette_reg & ~mode3
      palette_data <= mem_read_expr(:palettes, palette_addr)

      color = cat(palette_index[6..3], palette_index[1..0])
      color_lo <= mem_read_expr(:palettes, cat(color, lit(0, width: 1)))
      color_hi <= mem_read_expr(:palettes, cat(color, lit(1, width: 1)))
      grayscale = case_select(lcd_data_gb, {
        0 => lit(0x7fff, width: 15),
        1 => lit(0x5294, width: 15),
        2 => lit(0x294a, width: 15)
      }, default: lit(0, width: 15))
      lcd_data <= mux(lcd_clkena, mux(is_gbc & isGBC_mode, lcd_rgb, grayscale),
                      lit(0, width: 15))

      # VSync signal - high during first line of VBlank
      lcd_vsync <= (v_cnt == lit(144, width: 8)) & (h_cnt < lit(20, width: 7))

      # Mode calculation
      # On the DMG, STAT exposes mode zero for the last blanking dot.
      # VBlank still asserts the shared interrupt line until mode 2.
      dmg_gap = ~is_gbc & (v_cnt == lit(153, width: 8)) & (dot == lit(455, width: 9))
      mode_wire <= mux(vblank & ~dmg_gap,
                       lit(1, width: 2),  # Mode 1: VBlank
                       mux(oam_eval & obj_scan_ready,
                           lit(2, width: 2),  # Mode 2: OAM search
                           mux(mode3,
                               lit(3, width: 2),  # Mode 3: Drawing
                               lit(0, width: 2))))  # Mode 0: HBlank

      mode <= mode_wire

      # STAT and the RAM arbiter switch at different times. The first
      # and last fetch guard dots bracket mode 3 even when OBJ stalls it.
      last_line = v_cnt == lit(153, width: 8)
      next_visible = (v_cnt < lit(143, width: 8)) | last_line
      before_search = next_visible & (dot == lit(455, width: 9))
      before_draw = ~vblank & (dot == mux(first_line, lit(80, width: 9), lit(79, width: 9)))
      video_bus = lcdc_on & (before_draw | mode3 | drawing_last_dot)
      oam_cpu_allow <= ~((oam_eval & obj_scan_ready) | (lcdc_on & before_search) | video_bus | dma_active)
      vram_cpu_allow <= ~video_bus

      # VRAM read always active during mode 3
      vram_rd <= mode3

      # DMA takes the OAM bus from the CPU for 160 four-clock reads.
      cpu_oam = oam_cpu_allow & (cpu_addr < lit(160, width: 8))
      dma_write = dma_active & (dma_cnt[1..0] == lit(3, width: 2))
      oam_we <= ce_cpu & (dma_write | (cpu_sel_oam & cpu_wr & cpu_oam))
      oam_addr <= mux(dma_active, dma_cnt[9..2], cpu_addr)
      oam_data <= mux(dma_active, dma_data, cpu_di)
      dma_addr <= cat(dma_reg, dma_cnt[9..2])
      dma_rd <= dma_active

      # FF44 advances three dots ahead of the physical line. It briefly
      # shows 153, then returns to zero while VBlank stays active.
      early = mux(dot >= lit(453, width: 9), v_cnt + lit(1, width: 8), v_cnt)
      zero_dot = mux(is_gbc, lit(5, width: 9), lit(3, width: 9))
      ly <= mux(last_line & (dot >= zero_dot), lit(0, width: 8), early)

      # LYC compares at the mode boundary, plus a second comparison
      # eight dots into the last line. DMG clears a match one dot early.
      compared = mux(last_line & (dot >= lit(8, width: 9)), lit(0, width: 8), v_cnt)
      gap = mux(last_line, dot == lit(7, width: 9), dot == lit(455, width: 9))
      lyc_match <= (compared == lyc) & (is_gbc | ~gap)

      # Interrupts
      vblank_irq <= (v_cnt == lit(144, width: 8)) & (h_cnt == lit(0, width: 7)) & (h_div_cnt == lit(0, width: 2))
      # All four STAT sources share one line. Switching between asserted
      # sources without dropping the line does not request a second IRQ.
      stat_write = ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x41, width: 8))
      sources = mux(stat_write & ~is_gbc, lit(0xff, width: 8), stat)
      # The OAM source spans the last two dots of a visible line and
      # the first two of the next search. The HBlank request starts
      # one dot after mode 3 ends and overlaps OAM for one dot.
      oam_source = ~vblank & ((dot >= lit(454, width: 9)) | (obj_scan_ready & (dot < lit(2, width: 9))))
      hblank = ~vblank & ~oam_eval & ~mode3 & ~drawing_last_dot & ~before_search
      stat_level <= lcdc_on & ((sources[6] & lyc_match) | (sources[5] & oam_source) |
                               (sources[4] & vblank) | (sources[3] & hblank))
      irq <= stat_level & ~stat_last

      # CPU read data mux
      unavailable = lit(0xff, width: 8)
      color_data = mux(is_gbc & isGBC_mode & ~mode3, palette_data, unavailable)
      cpu_do <= mux(cpu_sel_oam, mux(cpu_oam, oam_byte, unavailable),
                case_select(cpu_addr, {
                  0x40 => lcdc,
                  0x41 => cat(lit(1, width: 1), stat[6..3], lyc_match, mode_wire),
                  0x42 => scy,
                  0x43 => scx,
                  0x44 => ly,
                  0x45 => lyc,
                  0x46 => dma_reg,
                  0x47 => bgp,
                  0x48 => obp0,
                  0x49 => obp1,
                  0x4A => wy,
                  0x4B => wx,
                  0x68 => mux(is_gbc, cat(bgpi_ai, lit(1, width: 1), bgpi), unavailable),
                  0x69 => color_data,
                  0x6a => mux(is_gbc, cat(obpi_ai, lit(1, width: 1), obpi), unavailable),
                  0x6b => color_data,
                  0x6c => mux(is_gbc, cat(lit(0x7f, width: 7), opri), unavailable)
                }, default: lit(0xFF, width: 8)))
    end

    # Sequential logic
    # Note: LCDC initialized to 0x91 (post-boot-ROM state: LCD on, BG enabled)
    # This allows simulation without running the boot ROM
    sequential clock: :clk, reset: :reset, reset_values: {
      lcdc: :reset_lcdc,
      stat: 0x00,
      stat_last: 0,
      bgpi: 0,
      bgpi_ai: 0,
      obpi: 0,
      obpi_ai: 0,
      opri: 0,
      prio_dmg: 0,
      scy: 0x00,
      scx: 0x00,
      lyc: 0x00,
      dma_reg: 0x00,
      bgp: 0xFC,
      obp0: 0xFF,
      obp1: 0xFF,
      wy: 0x00,
      wx: 0x00,
      h_cnt: 0,
      h_div_cnt: 0,
      v_cnt: 0,
      dma_active: 0,
      dma_cnt: 0,
      pcnt: 0,
      win_line: 0,
      window_active: 0,
      window_carry: 0,
      discard: 0,
      fetch_phase: 0,
      fetch_col: 0,
      tile_num: 0,
      tile_attr: 0,
      tile_lo: 0,
      row_valid: 0,
      fifo_lo: 0,
      fifo_hi: 0,
      fifo_attr: 0,
      draw_dot: 80,
      drawing_last_dot: 0,
      palette_index: 0,
      palette_valid: 0,
      lcd_valid: 0,
      lcd_shade: 0,
      lcd_rgb: 0,
      obj_scan_ready: 1,
      obj_elapsed: 0,
      last_obj_tile: 31,
      obj_lo: 0
    }.merge(8.times.to_h { |lane| [:"fifo_obj_#{lane}", 0] }) do
      # Hold while LCDC.7 is low. On a rising LCD enable, preload the
      # divider so the first line lasts 453 dots.
      enable_lcd = ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x40, width: 8)) & cpu_di[7]
      h_div_cnt <= mux(~lcdc_on, mux(enable_lcd, lit(3, width: 2), lit(0, width: 2)),
                       mux(ce, h_div_cnt + lit(1, width: 2), h_div_cnt))
      h_cnt <= mux(~lcdc_on | line_end, lit(0, width: 7),
                   mux(ce & (h_div_cnt == lit(3, width: 2)), h_cnt + lit(1, width: 7), h_cnt))
      v_cnt <= mux(~lcdc_on, lit(0, width: 8),
               mux(line_end, mux(v_cnt == lit(153, width: 8), lit(0, width: 8), v_cnt + lit(1, width: 8)), v_cnt))
      pcnt <= mux(~lcdc_on | line_end, lit(0, width: 8), mux(pixel_pop, pcnt + lit(1, width: 8), pcnt))

      # The FIFO advances in mode 3. Look up its palette on the next
      # dot, then put the registered data and validity on the LCD pins.
      # The final two pixels can appear after the mode has changed.
      cgb_palette = mux(obj_visible, fifo_obj_0[5..3], fifo_attr[2..0])
      index = cat(lcdc_bg_ena | obj_visible, obj_visible, cgb_palette, fifo_obj_0[2], pixel_color)
      palette_index <= mux(pixel_pop, index, palette_index)
      palette_valid <= lcdc_on & mux(ce, pixel_pop, palette_valid)
      lcd_valid <= lcdc_on & mux(ce, palette_valid, lcd_valid)
      lcd_shade <= mux(ce & palette_valid, mux(palette_index[7], palette_color, lit(0, width: 2)), lcd_shade)
      lcd_rgb <= mux(ce & palette_valid, cat(color_hi[6..0], color_lo), lcd_rgb)

      draw_dot <= mux(~mode3, lit(80, width: 9), mux(ce & ~obj_active, draw_dot + lit(1, width: 9), draw_dot))
      drawing_last_dot <= lcdc_on & mux(ce, mode3, drawing_last_dot)
      obj_scan_ready <= lcdc_on & (obj_scan_ready | line_end)
      start_window = ce & window_start & ~obj_active
      window_active <= mux(~lcdc_on | line_end, lit(0, width: 1), window_active | start_window)
      win_line <= mux(~lcdc_on | vblank, lit(0, width: 8),
                      mux(line_end & window_active, win_line + lit(1, width: 8), win_line))
      window_carry <= mux(~lcdc_on, lit(0, width: 1),
                      mux(line_end & ~vblank, ~is_gbc & (wx == lit(166, width: 8)) & (v_cnt >= wy), window_carry))

      fetch = ce & fetch_active & ~window_start & ~obj_active
      read_id = fetch & (fetch_phase == lit(1, width: 3))
      read_lo = fetch & (fetch_phase == lit(3, width: 3))
      push = fetch & (fetch_phase == lit(5, width: 3))
      fetch_phase <= mux(~mode3, lit(0, width: 3), mux(start_window, lit(1, width: 3),
                         mux(fetch, fetch_phase + lit(1, width: 3), fetch_phase)))
      fetch_col <= mux(~mode3, scx[7..3], mux(start_window, lit(0, width: 5),
                       mux(push, fetch_col + lit(1, width: 5), fetch_col)))
      tile_num <= mux(read_id, vram_data, tile_num)
      tile_attr <= mux(read_id, mux(is_gbc & isGBC_mode, vram1_data, lit(0, width: 8)), tile_attr)
      tile_lo <= mux(read_lo, tile_byte, tile_lo)

      # Fine scrolling consumes pixels without advancing the LCD column.
      shift = fetch & row_valid
      discard <= mux(~mode3, scx[2..0], mux(start_window, window_clip,
                     mux(shift & (discard != lit(0, width: 3)), discard - lit(1, width: 3), discard)))
      row_valid <= mux(~mode3 | start_window, lit(0, width: 1), row_valid | push)
      fifo_attr <= mux(push, tile_attr, fifo_attr)
      next_lo = mux(tile_attr[5], cat(*8.times.map { |i| tile_lo[i] }), tile_lo)
      next_hi = mux(tile_attr[5], cat(*8.times.map { |i| tile_byte[i] }), tile_byte)
      fifo_lo <= mux(push, next_lo, mux(shift, cat(fifo_lo[6..0], lit(0, width: 1)), fifo_lo))
      fifo_hi <= mux(push, next_hi, mux(shift, cat(fifo_hi[6..0], lit(0, width: 1)), fifo_hi))

      obj_elapsed <= mux(~obj_active | obj_done, lit(0, width: 4),
                         mux(ce, obj_elapsed + lit(1, width: 4), obj_elapsed))
      # Non-window tile 31 is outside the fetched range of X + fine scroll.
      last_obj_tile <= mux(~mode3, lit(31, width: 6), mux(obj_done, obj_tile, last_obj_tile))
      obj_lo <= mux(ce & obj_active & (obj_phase == lit(3, width: 3)), obj_byte, obj_lo)

      # The first opaque sprite wins on DMG. CGB rank priority lets
      # an earlier entry in OAM overwrite pixels queued by a lower X.
      rank_order = is_gbc & isGBC_mode & ~prio_dmg
      8.times do |lane|
        entry = send(:"fifo_obj_#{lane}")
        shifted = lane == 7 ? lit(0, width: 11) : send(:"fifo_obj_#{lane + 1}")
        pixel = cat(obj_bits_hi[7 - lane], obj_bits_lo[7 - lane])
        take = (entry[1..0] == lit(0, width: 2)) | (rank_order & (obj_index < entry[10..7]))
        insert = obj_done & (obj_x != lit(0, width: 8)) & (pixel != lit(0, width: 2)) & take
        data = cat(obj_index, obj_attr[7], obj_attr[2..0], obj_attr[4], pixel)
        entry <= mux(~mode3, lit(0, width: 11), mux(insert, data, mux(pixel_pop, shifted, entry)))
      end

      # IF samples requests only on a CPU enable. Hold the edge until
      # that sample, including when the clock divider is active.
      stat_last <= mux(ce_cpu, stat_level, stat_last)

      # The CGB auto-increment still fires on writes blocked by mode 3.
      color_wr = ce_cpu & cpu_sel_reg & cpu_wr & is_gbc
      set_bg = color_wr & (cpu_addr == lit(0x68, width: 8))
      set_obj = color_wr & (cpu_addr == lit(0x6a, width: 8))
      next_bg = color_wr & isGBC_mode & (cpu_addr == lit(0x69, width: 8)) & bgpi_ai
      next_obj = color_wr & isGBC_mode & (cpu_addr == lit(0x6b, width: 8)) & obpi_ai
      bgpi <= mux(set_bg, cpu_di[5..0], mux(next_bg, bgpi + lit(1, width: 6), bgpi))
      bgpi_ai <= mux(set_bg, cpu_di[7], bgpi_ai)
      obpi <= mux(set_obj, cpu_di[5..0], mux(next_obj, obpi + lit(1, width: 6), obpi))
      obpi_ai <= mux(set_obj, cpu_di[7], obpi_ai)
      set_opri = color_wr & (cpu_addr == lit(0x6c, width: 8))
      opri <= mux(set_opri & (boot_rom_en | isGBC_mode), cpu_di[0], opri)
      prio_dmg <= mux(set_opri & boot_rom_en, cpu_di[0], prio_dmg)

      # DMA engine
      dma_active <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x46, width: 8)),
                        lit(1, width: 1),
                        mux(ce_cpu & (dma_cnt == lit(639, width: 10)),  # 160*4-1
                            lit(0, width: 1),
                            dma_active))

      dma_cnt <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x46, width: 8)),
                     lit(0, width: 10),
                     mux(dma_active & ce_cpu,
                         dma_cnt + lit(1, width: 10),
                         dma_cnt))

      # Register writes
      lcdc <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x40, width: 8)),
                  cpu_di, lcdc)
      stat <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x41, width: 8)),
                  cpu_di, stat)
      scy <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x42, width: 8)),
                 cpu_di, scy)
      scx <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x43, width: 8)),
                 cpu_di, scx)
      lyc <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x45, width: 8)),
                 cpu_di, lyc)
      dma_reg <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x46, width: 8)),
                     cpu_di, dma_reg)
      bgp <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x47, width: 8)),
                 cpu_di, bgp)
      obp0 <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x48, width: 8)),
                  cpu_di, obp0)
      obp1 <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x49, width: 8)),
                  cpu_di, obp1)
      wy <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x4A, width: 8)),
                cpu_di, wy)
      wx <= mux(ce_cpu & cpu_sel_reg & cpu_wr & (cpu_addr == lit(0x4B, width: 8)),
                cpu_di, wx)
    end
      end
    end
  end
end
