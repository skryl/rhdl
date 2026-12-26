# Game Boy Sprite Engine
# Corresponds to: reference/rtl/sprites.v
#
# Handles:
# - OAM (Object Attribute Memory) management
# - Sprite search during Mode 2
# - Sprite rendering during Mode 3
# - 10 sprites per scanline limit
# - Priority handling (DMG: X position, CGB: OAM order)

require_relative '../../../../lib/rhdl'
require_relative '../../../../lib/rhdl/dsl/behavior'
require_relative '../../../../lib/rhdl/dsl/sequential'
require_relative '../../../../lib/rhdl/dsl/memory'

module RHDL
  module Examples
    module GameBoy
      class Sprites < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential
    include RHDL::DSL::Memory

    input :clk
    input :ce
    input :ce_cpu
    input :size16          # 8x16 sprite mode
    input :is_gbc           # Game Boy Color mode
    input :sprite_en       # Sprites enabled
    input :lcd_on          # LCD on

    input :v_cnt, width: 8  # Current line
    input :h_cnt, width: 8  # Current pixel position, including 8 hidden dots

    # OAM evaluation control
    input :oam_eval        # OAM evaluation active (Mode 2)
    input :oam_fetch       # Sprite fetch active (Mode 3)
    input :oam_eval_reset  # Reset OAM evaluation
    output :oam_eval_end   # OAM evaluation complete

    # Sprite fetch interface
    output :sprite_clip, width: 3  # Number of pixels left of the display
    output :sprite_fetch   # Sprite found, needs fetching
    output :sprite_addr, width: 11  # Sprite tile address
    output :sprite_attr, width: 8   # Sprite attributes
    output :sprite_index, width: 4  # Sprite OAM index (for priority)
    input :sprite_fetch_c1          # Sprite fetch cycle 1
    input :sprite_fetch_done        # Sprite fetch complete

    # OAM interface
    input :dma_active
    input :oam_wr
    input :oam_addr_in, width: 8
    input :oam_di, width: 8
    output :oam_do, width: 8

    # Extra sprites (optional feature)
    input :extra_spr_en
    input :extra_wait
    input :tile_data_in, width: 8
    output :extra_tile_fetch
    output :extra_tile_addr, width: 12

    output :spr_extra_found
    output :spr_extra_tile0, width: 8
    output :spr_extra_tile1, width: 8
    output :spr_extra_pal
    output :spr_extra_prio
    output :spr_extra_cgb_pal, width: 3
    output :spr_extra_index, width: 4

    # Save state interface
    input :savestate_oamram_addr, width: 8
    input :savestate_oamram_wren
    input :savestate_oamram_write_data, width: 8
    output :savestate_oamram_read_data, width: 8

    # Four bytes per object. During mode 2 all four bytes of each entry
    # are inspected together on the second dot of its two-dot slot.
    wire :oam_write
    wire :write_addr, width: 8
    wire :write_data, width: 8
    memory :oam, depth: 256, width: 8 do |m|
      m.write_port clock: :clk, enable: :oam_write, addr: :write_addr, data: :write_data
    end

    wire :search_idx, width: 6
    wire :sprites_found, width: 4
    wire :scan_y, width: 8
    wire :scan_x, width: 8
    wire :scan_tile, width: 8
    wire :scan_flags, width: 8
    wire :scan_row, width: 8
    wire :match_row
    wire :candidate, width: 27
    wire :selected_idx, width: 4
    wire :selected, width: 27
    wire :consumed, width: 10
    wire :render_idx, width: 4

    # Store up to ten visible candidates in OAM order. Hidden X positions
    # count against the limit. The packed entry is X, tile row and flags.
    10.times { |slot| wire :"obj_#{slot}", width: 27 }

    behavior do
      oam_write <= oam_wr | savestate_oamram_wren
      write_addr <= mux(savestate_oamram_wren, savestate_oamram_addr, oam_addr_in)
      write_data <= mux(savestate_oamram_wren, savestate_oamram_write_data, oam_di)
      oam_do <= mem_read_expr(:oam, oam_addr_in)
      savestate_oamram_read_data <= mem_read_expr(:oam, savestate_oamram_addr)

      scan_y <= mem_read_expr(:oam, cat(search_idx, lit(0, width: 2)))
      scan_x <= mem_read_expr(:oam, cat(search_idx, lit(1, width: 2)))
      scan_tile <= mem_read_expr(:oam, cat(search_idx, lit(2, width: 2)))
      scan_flags <= mem_read_expr(:oam, cat(search_idx, lit(3, width: 2)))
      scan_row <= (v_cnt + lit(16, width: 8) - scan_y)[7..0]
      match_row <= (scan_row < mux(size16, lit(16, width: 8), lit(8, width: 8)))
      row = mux(scan_flags[6], ~scan_row[3..0], scan_row[3..0])
      # In tall mode row bit three replaces bit zero of the tile number.
      candidate <= cat(scan_x, scan_tile[7..1], mux(size16, row[3], scan_tile[0]), row[2..0], scan_flags)
      oam_eval_end <= (search_idx == lit(40, width: 6)) | (sprites_found == lit(10, width: 4))

      entries = 10.times.to_h { |slot| [slot, send(:"obj_#{slot}")] }
      first = lit(15, width: 4)
      9.downto(0) do |slot|
        x = entries.fetch(slot)[26..19]
        ready = (sprites_found > lit(slot, width: 4)) & ~consumed[slot] & (h_cnt == x)
        first = mux(ready, lit(slot, width: 4), first)
      end
      selected_idx <= first
      selected <= case_select(selected_idx, entries, default: lit(0, width: 27))
      sprite_fetch <= (sprite_en | is_gbc) & oam_fetch & (selected_idx != lit(15, width: 4))
      sprite_index <= mux(sprite_fetch, selected_idx, render_idx)
      sprite_addr <= selected[18..8]
      sprite_attr <= selected[7..0]
      sprite_clip <= mux(selected[26..19] < lit(8, width: 8),
                         (lit(8, width: 4) - selected[21..19])[2..0], lit(0, width: 3))

      # Defaults for extra sprite output
      spr_extra_found <= lit(0, width: 1)
      extra_tile_fetch <= lit(0, width: 1)
      extra_tile_addr <= lit(0, width: 12)
      spr_extra_tile0 <= lit(0, width: 8)
      spr_extra_tile1 <= lit(0, width: 8)
      spr_extra_pal <= lit(0, width: 1)
      spr_extra_prio <= lit(0, width: 1)
      spr_extra_cgb_pal <= lit(0, width: 3)
      spr_extra_index <= lit(0, width: 4)
    end

    sequential clock: :clk, reset: :oam_eval_reset, reset_values: {
      search_idx: 0, sprites_found: 0, consumed: 0, render_idx: 0
    }.merge(10.times.to_h { |slot| [:"obj_#{slot}", 0] }) do
      scan = ce & oam_eval & ~oam_eval_end
      accept = scan & match_row
      search_idx <= mux(scan, search_idx + lit(1, width: 6), search_idx)
      sprites_found <= mux(accept, sprites_found + lit(1, width: 4), sprites_found)

      10.times do |slot|
        entry = send(:"obj_#{slot}")
        entry <= mux(accept & (sprites_found == lit(slot, width: 4)), candidate, entry)
      end
      taken = lit(1, width: 10) << selected_idx
      consumed <= mux(sprite_fetch_done, consumed | taken, consumed)
      render_idx <= mux(sprite_fetch_done, render_idx + lit(1, width: 4), render_idx)
    end
      end
    end
  end
end
