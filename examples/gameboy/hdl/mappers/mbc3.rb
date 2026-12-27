# MBC3 Memory Bank Controller with RTC
# Corresponds to: reference/rtl/mappers/mbc3.v
#
# MBC3 supports:
# - Up to 2MB ROM (128 banks, MBC30: 256 banks)
# - Up to 32KB RAM (4 banks)
# - Real Time Clock (RTC)
#
# Memory Map:
# - 0x0000-0x3FFF: ROM Bank 0
# - 0x4000-0x7FFF: ROM Bank 1-127 (or 1-255 for MBC30)
# - 0xA000-0xBFFF: RAM Bank 0-3 or RTC registers
#
# Registers:
# - 0x0000-0x1FFF: RAM/RTC Enable (0x0A enables)
# - 0x2000-0x3FFF: ROM Bank Number (7-bit, bank 0 maps to 1)
# - 0x4000-0x5FFF: RAM Bank or RTC Register Select
# - 0x6000-0x7FFF: Latch Clock Data

require_relative '../../../../lib/rhdl'
require_relative '../../../../lib/rhdl/dsl/behavior'
require_relative '../../../../lib/rhdl/dsl/sequential'

module RHDL
  module Examples
    module GameBoy
      class MBC3 < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk
    input :ce
    input :reset
    input :enable, default: 1  # Active mapper on a shared cartridge bus

    input :savestate_load
    input :savestate_data, width: 16
    output :savestate_back, width: 16

    # MBC30 mode (extended ROM)
    input :mbc30

    # CPU interface
    input :cpu_addr, width: 16
    input :cpu_di, width: 8
    input :cpu_wr
    input :cpu_rd
    input :cram_di, width: 8
    output :cram_do, width: 8
    output :cart_oe

    # RTC clock (32.768 kHz)
    input :ce_32k
    # The host toggles bit 32 with every new Unix timestamp. A backup
    # contains the timestamp and the game clock in little-endian words.
    input :rtc_time, width: 33
    input :bk_rtc_wr
    input :bk_addr, width: 17
    input :bk_data, width: 16
    output :rtc_timestamp_out, width: 32
    output :rtc_savedtime_out, width: 48
    output :rtc_inuse

    # Cart size info
    input :rom_mask, width: 8    # ROM bank mask
    input :ram_mask, width: 3    # RAM bank mask (0-7)
    input :has_ram               # Cart has RAM

    # Cart type for battery detection
    input :cart_mbc_type, width: 8

    # Outputs
    output :rom_bank, width: 8   # ROM bank for 0x4000-0x7FFF
    output :ram_bank, width: 3   # RAM bank for 0xA000-0xBFFF
    output :ram_enable           # RAM enabled (not RTC mode)
    output :has_battery          # Battery backed
    output :rtc_mode             # RTC mode active

    # RTC outputs
    output :rtc_seconds, width: 6
    output :rtc_minutes, width: 6
    output :rtc_hours, width: 5
    output :rtc_days, width: 9
    output :rtc_halt
    output :rtc_overflow

    # Internal registers
    wire :ram_en                 # RAM/RTC enable register
    wire :rom_bank_reg, width: 8 # 8-bit ROM bank register
    wire :ram_bank_reg, width: 3 # 3-bit RAM bank register
    wire :mode                   # 0=RAM mode, 1=RTC mode
    wire :rtc_index, width: 3    # RTC register index

    wire :rtc_subseconds, width: 15
    wire :rtc_secs, width: 6
    wire :rtc_mins, width: 6
    wire :rtc_hrs, width: 5
    wire :rtc_dys, width: 9
    wire :rtc_hlt
    wire :rtc_ovf
    wire :rtc_latch

    wire :timestamp_toggle
    wire :saved_timestamp, width: 32
    wire :saved_clock, width: 32
    wire :elapsed, width: 32
    wire :advanced

    behavior do
      rtc_mode <= mode
      ram_enable <= enable & ram_en & ~mode & has_ram
      rom_bank <= mux(rom_bank_reg == lit(0, width: 8), lit(1, width: 8), rom_bank_reg) & rom_mask
      ram_bank <= ram_bank_reg & ram_mask
      has_battery <= (cart_mbc_type == lit(0x0F, width: 8)) |
                     (cart_mbc_type == lit(0x10, width: 8)) |
                     (cart_mbc_type == lit(0x13, width: 8))

      # The surrounding cartridge supplies ROM data. External RAM and the
      # timer share A000-BFFF, even on timer cartridges with no RAM.
      ram_window = cpu_addr[15..13] == lit(5, width: 3)
      cart_oe <= enable & cpu_rd & ~cpu_wr &
                 (~cpu_addr[15] | (ram_window & ram_en & (mode | has_ram)))
      open_bus = lit(0xff, width: 8)
      rtc_byte = case_select(rtc_index, {
        0 => cat(lit(0, width: 2), rtc_seconds),
        1 => cat(lit(0, width: 2), rtc_minutes),
        2 => cat(lit(0, width: 3), rtc_hours),
        3 => rtc_days[7..0],
        4 => cat(rtc_overflow, rtc_halt, lit(0, width: 5), rtc_days[8])
      }, default: open_bus)
      cram_do <= mux(enable & ram_en, mux(mode, rtc_byte, mux(has_ram, cram_di, open_bus)), open_bus)

      # Match the mapper and RTC backup layouts, including reserved bits.
      savestate_back <= cat(ram_en, mode, lit(0, width: 2), ram_bank_reg, lit(0, width: 1), rom_bank_reg)
      rtc_savedtime_out <= cat(lit(0, width: 19), rtc_hlt, rtc_ovf, lit(0, width: 1),
                               rtc_dys, rtc_hrs, rtc_mins, rtc_secs)
    end

    sequential clock: :clk, reset: :reset, reset_values: {
      ram_en: 0, rom_bank_reg: 1, ram_bank_reg: 0, mode: 0, rtc_index: 0,
      rtc_subseconds: 0, rtc_secs: 0, rtc_mins: 0, rtc_hrs: 0, rtc_dys: 0,
      rtc_hlt: 0, rtc_ovf: 0, rtc_latch: 0, rtc_seconds: 0, rtc_minutes: 0,
      rtc_hours: 0, rtc_days: 0, rtc_halt: 0, rtc_overflow: 0, rtc_inuse: 0,
      timestamp_toggle: 0, rtc_timestamp_out: 0, saved_timestamp: 0, saved_clock: 0,
      elapsed: 0, advanced: 0
    } do
      write = enable & ce & cpu_wr & ~savestate_load
      window = cpu_addr[15..13]
      select_bank = write & (window == lit(2, width: 3))
      rom_number = mux(mbc30, cpu_di, cat(lit(0, width: 1), cpu_di[6..0]))
      adjusted = mux(rom_number == lit(0, width: 8), lit(1, width: 8), rom_number)

      ram_en <= mux(~enable, lit(0, width: 1), mux(savestate_load, savestate_data[15],
                    mux(write & (window == lit(0, width: 3)), cpu_di[3..0] == lit(0xa, width: 4), ram_en)))
      rom_bank_reg <= mux(~enable, lit(1, width: 8), mux(savestate_load, savestate_data[7..0],
                          mux(write & (window == lit(1, width: 3)), adjusted, rom_bank_reg)))
      ram_bank_reg <= mux(~enable, lit(0, width: 3), mux(savestate_load, savestate_data[11..9],
                          mux(select_bank & ~cpu_di[3], cpu_di[2..0], ram_bank_reg)))
      mode <= mux(~enable, lit(0, width: 1), mux(savestate_load, savestate_data[14],
                  mux(select_bank, cpu_di[3], mode)))
      rtc_index <= mux(select_bank & cpu_di[3], cpu_di[2..0], rtc_index)

      # Buffer the four words before the commit strobe. A partial backup
      # transfer must not change the running clock.
      backup = enable & bk_rtc_wr
      addr = bk_addr[7..0]
      saved_timestamp <= mux(backup & (addr == lit(0, width: 8)), cat(saved_timestamp[31..16], bk_data),
                         mux(backup & (addr == lit(1, width: 8)), cat(bk_data, saved_timestamp[15..0]), saved_timestamp))
      saved_clock <= mux(backup & (addr == lit(2, width: 8)), cat(saved_clock[31..16], bk_data),
                     mux(backup & (addr == lit(3, width: 8)), cat(bk_data, saved_clock[15..0]), saved_clock))
      restore = backup & (addr == lit(4, width: 8))
      rtc_inuse <= rtc_inuse | restore | (select_bank & cpu_di[3])

      # Wall time timestamps the backup. The game owns the RTC registers.
      # A halted or future-dated save has no elapsed game time to replay.
      rtc_write = write & (window == lit(5, width: 3)) & mode & ram_en
      set_seconds = rtc_write & (rtc_index == lit(0, width: 3))
      set_control = rtc_write & (rtc_index == lit(4, width: 3))
      count = ce_32k & ~rtc_hlt & ~rtc_write
      second = count & (rtc_subseconds == lit(32_767, width: 15))
      rtc_subseconds <= mux(restore | set_seconds, lit(0, width: 15),
                            mux(count, rtc_subseconds + lit(1, width: 15), rtc_subseconds))
      host_update = enable & (rtc_time[32] != timestamp_toggle)
      timestamp_toggle <= mux(enable, rtc_time[32], timestamp_toggle)
      rtc_timestamp_out <= mux(host_update, rtc_time[31..0],
                               mux(second, rtc_timestamp_out + lit(1, width: 32), rtc_timestamp_out))

      delta = mux((rtc_timestamp_out > saved_timestamp) & ~saved_clock[28],
                  rtc_timestamp_out - saved_timestamp, lit(0, width: 32))
      # Space catch-up ticks by a clock to allow carry propagation.
      fast_tick = (elapsed != lit(0, width: 32)) & ~advanced & ~second & ~rtc_write & ~rtc_hlt
      elapsed <= mux(restore, delta, mux(fast_tick, elapsed - lit(1, width: 32), elapsed))
      advanced <= ~restore & (fast_tick | second)
      tick_s = fast_tick | second
      tick_m = tick_s & (rtc_secs == lit(59, width: 6))
      tick_h = tick_m & (rtc_mins == lit(59, width: 6))
      tick_d = tick_h & (rtc_hrs == lit(23, width: 5))
      overflow = tick_d & (rtc_dys == lit(511, width: 9))

      rtc_secs <= mux(restore, saved_clock[5..0], mux(set_seconds, cpu_di[5..0],
                      mux(tick_m, lit(0, width: 6), mux(tick_s, rtc_secs + lit(1, width: 6), rtc_secs))))
      rtc_mins <= mux(restore, saved_clock[11..6], mux(rtc_write & (rtc_index == lit(1, width: 3)), cpu_di[5..0],
                      mux(tick_h, lit(0, width: 6), mux(tick_m, rtc_mins + lit(1, width: 6), rtc_mins))))
      rtc_hrs <= mux(restore, saved_clock[16..12], mux(rtc_write & (rtc_index == lit(2, width: 3)), cpu_di[4..0],
                     mux(tick_d, lit(0, width: 5), mux(tick_h, rtc_hrs + lit(1, width: 5), rtc_hrs))))
      rtc_dys <= mux(restore, saved_clock[25..17],
                 mux(rtc_write & (rtc_index == lit(3, width: 3)), cat(rtc_dys[8], cpu_di),
                 mux(set_control, cat(cpu_di[0], rtc_dys[7..0]), mux(tick_d, rtc_dys + lit(1, width: 9), rtc_dys))))
      rtc_hlt <= mux(restore, saved_clock[28], mux(set_control, cpu_di[6], rtc_hlt))
      rtc_ovf <= mux(restore, saved_clock[27], mux(set_control, cpu_di[7], rtc_ovf | overflow))

      # Reads see the most recent 00,01 latch sequence across all registers.
      latch_write = write & (window == lit(3, width: 3)) & (cpu_di[7..1] == lit(0, width: 7))
      capture = latch_write & ~rtc_latch & cpu_di[0]
      rtc_latch <= mux(latch_write, cpu_di[0], rtc_latch)
      rtc_seconds <= mux(capture, rtc_secs, rtc_seconds)
      rtc_minutes <= mux(capture, rtc_mins, rtc_minutes)
      rtc_hours <= mux(capture, rtc_hrs, rtc_hours)
      rtc_days <= mux(capture, rtc_dys, rtc_days)
      rtc_halt <= mux(capture, rtc_hlt, rtc_halt)
      rtc_overflow <= mux(capture, rtc_ovf, rtc_overflow)
    end
      end
    end
  end
end
