# frozen_string_literal: true

require 'spec_helper'
require_relative '../component_clock'

# MBC3 Memory Bank Controller Tests
# Tests bank switching, RAM enable, and Real Time Clock (RTC)

RSpec.describe 'RHDL::Examples::GameBoy::MBC3' do
  before(:all) do
    require_relative '../../../../../examples/gameboy/hdl/gameboy'
  end

  # Helper to clock the component
  def clock_cycle(component)
    component.set_input(:clk, 0)
    component.propagate
    component.set_input(:clk, 1)
    component.propagate
  end

  # Helper to write to a mapper register
  def write_register(component, addr, data)
    component.set_input(:cpu_addr, addr)
    component.set_input(:cpu_di, data)
    component.set_input(:cpu_wr, 1)
    clock_cycle(component)
    component.set_input(:cpu_wr, 0)
  end

  let(:mbc3) { RHDL::Examples::GameBoy::MBC3.new('mbc3') }

  before do
    # Initialize with default values
    mbc3.set_input(:clk, 0)
    mbc3.set_input(:ce, 1)
    mbc3.set_input(:enable, 1)
    mbc3.set_input(:reset, 0)
    mbc3.set_input(:mbc30, 0)  # Standard MBC3
    mbc3.set_input(:cpu_addr, 0)
    mbc3.set_input(:cpu_di, 0)
    mbc3.set_input(:cpu_wr, 0)
    mbc3.set_input(:cpu_rd, 0)
    mbc3.set_input(:ce_32k, 0)  # RTC clock
    mbc3.set_input(:rom_mask, 0x7F)  # 128 banks (2MB)
    mbc3.set_input(:ram_mask, 0x03)  # 4 RAM banks (32KB)
    mbc3.set_input(:has_ram, 1)
    mbc3.set_input(:cart_mbc_type, 0x10)  # MBC3+TIMER+RAM+BATTERY

    # Apply reset
    mbc3.set_input(:reset, 1)
    clock_cycle(mbc3)
    mbc3.set_input(:reset, 0)
    clock_cycle(mbc3)
  end

  describe 'Component Definition' do
    it 'is a SequentialComponent' do
      expect(RHDL::Examples::GameBoy::MBC3.ancestors).to include(RHDL::HDL::SequentialComponent)
    end

    it 'has the expected inputs' do
      input_names = RHDL::Examples::GameBoy::MBC3._port_defs.select { |p| p[:direction] == :in }.map { |p| p[:name] }
      expect(input_names).to include(:clk, :ce, :reset)
      expect(input_names).to include(:mbc30)
      expect(input_names).to include(:cpu_addr, :cpu_di, :cpu_wr, :cpu_rd)
      expect(input_names).to include(:ce_32k)
      expect(input_names).to include(:rom_mask, :ram_mask, :has_ram)
      expect(input_names).to include(:cart_mbc_type)
    end

    it 'has the expected outputs' do
      output_names = RHDL::Examples::GameBoy::MBC3._port_defs.select { |p| p[:direction] == :out }.map { |p| p[:name] }
      expect(output_names).to include(:rom_bank, :ram_bank)
      expect(output_names).to include(:ram_enable, :has_battery)
      expect(output_names).to include(:rtc_mode)
      expect(output_names).to include(:rtc_seconds, :rtc_minutes)
      expect(output_names).to include(:rtc_hours, :rtc_days)
      expect(output_names).to include(:rtc_halt, :rtc_overflow)
    end
  end

  describe 'Reset Behavior' do
    it 'sets ROM bank to 1 after reset' do
      expect(mbc3.get_output(:rom_bank)).to eq(1)
    end

    it 'sets RAM bank to 0 after reset' do
      expect(mbc3.get_output(:ram_bank)).to eq(0)
    end

    it 'disables RAM after reset' do
      expect(mbc3.get_output(:ram_enable)).to eq(0)
    end

    it 'is in RAM mode (not RTC) after reset' do
      expect(mbc3.get_output(:rtc_mode)).to eq(0)
    end

    it 'clears RTC registers after reset' do
      expect(mbc3.get_output(:rtc_seconds)).to eq(0)
      expect(mbc3.get_output(:rtc_minutes)).to eq(0)
      expect(mbc3.get_output(:rtc_hours)).to eq(0)
      expect(mbc3.get_output(:rtc_days)).to eq(0)
      expect(mbc3.get_output(:rtc_halt)).to eq(0)
      expect(mbc3.get_output(:rtc_overflow)).to eq(0)
    end
  end

  describe 'RAM Enable Register (0x0000-0x1FFF)' do
    it 'enables RAM when 0x0A is written' do
      write_register(mbc3, 0x0000, 0x0A)
      expect(mbc3.get_output(:ram_enable)).to eq(1)
    end

    it 'disables RAM when other values are written' do
      write_register(mbc3, 0x0000, 0x0A)  # Enable first
      expect(mbc3.get_output(:ram_enable)).to eq(1)

      write_register(mbc3, 0x0000, 0x00)
      expect(mbc3.get_output(:ram_enable)).to eq(0)
    end

    it 'only checks low 4 bits for 0x0A' do
      write_register(mbc3, 0x0000, 0xFA)  # Low nibble is 0xA
      expect(mbc3.get_output(:ram_enable)).to eq(1)
    end
  end

  describe 'ROM Bank Register (0x2000-0x3FFF)' do
    it 'sets ROM bank to written value' do
      write_register(mbc3, 0x2000, 0x10)
      expect(mbc3.get_output(:rom_bank)).to eq(0x10)
    end

    it 'maps bank 0 to bank 1 (quirk)' do
      write_register(mbc3, 0x2000, 0x00)
      expect(mbc3.get_output(:rom_bank)).to eq(1)
    end

    it 'uses 7 bits for standard MBC3 (128 banks)' do
      write_register(mbc3, 0x2000, 0x7F)
      expect(mbc3.get_output(:rom_bank)).to eq(0x7F)
    end

    it 'masks bit 7 for standard MBC3' do
      write_register(mbc3, 0x2000, 0xFF)  # Bit 7 set
      expect(mbc3.get_output(:rom_bank)).to eq(0x7F)  # Masked to 7 bits
    end

    it 'applies ROM mask' do
      mbc3.set_input(:rom_mask, 0x0F)  # 16 banks
      write_register(mbc3, 0x2000, 0x1F)
      expect(mbc3.get_output(:rom_bank)).to eq(0x0F)  # Masked
    end
  end

  describe 'MBC30 Extended ROM Support (256 banks)' do
    before do
      mbc3.set_input(:mbc30, 1)
      mbc3.set_input(:rom_mask, 0xFF)  # 256 banks
    end

    it 'uses 8 bits for MBC30 (256 banks)' do
      write_register(mbc3, 0x2000, 0xFF)
      expect(mbc3.get_output(:rom_bank)).to eq(0xFF)
    end

    it 'can access banks 0x80-0xFF' do
      write_register(mbc3, 0x2000, 0x80)
      expect(mbc3.get_output(:rom_bank)).to eq(0x80)
    end
  end

  describe 'RAM Bank / RTC Select Register (0x4000-0x5FFF)' do
    it 'sets RAM bank when value is 0x00-0x03' do
      write_register(mbc3, 0x4000, 0x02)
      expect(mbc3.get_output(:ram_bank)).to eq(2)
      expect(mbc3.get_output(:rtc_mode)).to eq(0)  # RAM mode
    end

    it 'switches to RTC mode when bit 3 is set (0x08-0x0C)' do
      write_register(mbc3, 0x4000, 0x08)  # RTC seconds register
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end

    it 'applies RAM mask' do
      mbc3.set_input(:ram_mask, 0x01)  # 2 banks
      write_register(mbc3, 0x4000, 0x03)
      expect(mbc3.get_output(:ram_bank)).to eq(0x01)  # Masked
    end
  end

  describe 'RTC Register Selection' do
    before do
      # Enable RTC mode and latch values
      write_register(mbc3, 0x6000, 0x00)
      write_register(mbc3, 0x6000, 0x01)  # Latch RTC
    end

    it 'selects RTC seconds (0x08)' do
      write_register(mbc3, 0x4000, 0x08)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end

    it 'selects RTC minutes (0x09)' do
      write_register(mbc3, 0x4000, 0x09)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end

    it 'selects RTC hours (0x0A)' do
      write_register(mbc3, 0x4000, 0x0A)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end

    it 'selects RTC day low (0x0B)' do
      write_register(mbc3, 0x4000, 0x0B)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end

    it 'selects RTC day high/flags (0x0C)' do
      write_register(mbc3, 0x4000, 0x0C)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)
    end
  end

  describe 'RAM Enable with RTC Mode' do
    it 'disables RAM access in RTC mode' do
      mbc3.set_input(:has_ram, 1)
      write_register(mbc3, 0x0000, 0x0A)  # Enable RAM
      expect(mbc3.get_output(:ram_enable)).to eq(1)

      # Switch to RTC mode
      write_register(mbc3, 0x4000, 0x08)
      expect(mbc3.get_output(:ram_enable)).to eq(0)  # Disabled in RTC mode
    end

    it 're-enables RAM when switching back to RAM mode' do
      write_register(mbc3, 0x0000, 0x0A)  # Enable RAM
      write_register(mbc3, 0x4000, 0x08)  # RTC mode
      expect(mbc3.get_output(:ram_enable)).to eq(0)

      write_register(mbc3, 0x4000, 0x00)  # Back to RAM mode
      expect(mbc3.get_output(:ram_enable)).to eq(1)
    end
  end

  describe 'Battery Detection' do
    it 'reports battery for type 0x0F (MBC3+TIMER+BATTERY)' do
      mbc3.set_input(:cart_mbc_type, 0x0F)
      mbc3.propagate
      expect(mbc3.get_output(:has_battery)).to eq(1)
    end

    it 'reports battery for type 0x10 (MBC3+TIMER+RAM+BATTERY)' do
      mbc3.set_input(:cart_mbc_type, 0x10)
      mbc3.propagate
      expect(mbc3.get_output(:has_battery)).to eq(1)
    end

    it 'reports battery for type 0x13 (MBC3+RAM+BATTERY)' do
      mbc3.set_input(:cart_mbc_type, 0x13)
      mbc3.propagate
      expect(mbc3.get_output(:has_battery)).to eq(1)
    end

    it 'reports no battery for type 0x11 (MBC3 only)' do
      mbc3.set_input(:cart_mbc_type, 0x11)
      mbc3.propagate
      expect(mbc3.get_output(:has_battery)).to eq(0)
    end

    it 'reports no battery for type 0x12 (MBC3+RAM)' do
      mbc3.set_input(:cart_mbc_type, 0x12)
      mbc3.propagate
      expect(mbc3.get_output(:has_battery)).to eq(0)
    end
  end

  describe 'Bank Selection Range' do
    it 'can select all 128 ROM banks' do
      (1..0x7F).each do |bank|
        write_register(mbc3, 0x2000, bank)
        expect(mbc3.get_output(:rom_bank)).to eq(bank),
          "Bank #{bank}: expected #{bank}, got #{mbc3.get_output(:rom_bank)}"
      end
    end

    it 'can select all 4 RAM banks' do
      (0..3).each do |bank|
        write_register(mbc3, 0x4000, bank)
        expect(mbc3.get_output(:ram_bank)).to eq(bank),
          "Bank #{bank}: expected #{bank}, got #{mbc3.get_output(:ram_bank)}"
      end
    end
  end

  describe 'CE (Chip Enable) Signal' do
    it 'ignores writes when CE is low' do
      initial_bank = mbc3.get_output(:rom_bank)

      mbc3.set_input(:ce, 0)
      write_register(mbc3, 0x2000, 0x10)

      expect(mbc3.get_output(:rom_bank)).to eq(initial_bank)
    end

    it 'responds to writes when CE is high' do
      mbc3.set_input(:ce, 1)
      write_register(mbc3, 0x2000, 0x10)

      expect(mbc3.get_output(:rom_bank)).to eq(0x10)
    end
  end

  describe 'has_ram Input' do
    it 'disables RAM when has_ram is 0' do
      mbc3.set_input(:has_ram, 0)
      write_register(mbc3, 0x0000, 0x0A)
      expect(mbc3.get_output(:ram_enable)).to eq(0)
    end

    it 'allows RAM enable when has_ram is 1' do
      mbc3.set_input(:has_ram, 1)
      write_register(mbc3, 0x0000, 0x0A)
      expect(mbc3.get_output(:ram_enable)).to eq(1)
    end
  end

  describe 'Typical Usage Pattern' do
    it 'follows standard game initialization with RTC' do
      # Step 1: Enable RAM/RTC
      write_register(mbc3, 0x0000, 0x0A)
      expect(mbc3.get_output(:ram_enable)).to eq(1)

      # Step 2: Select ROM bank 5
      write_register(mbc3, 0x2000, 0x05)
      expect(mbc3.get_output(:rom_bank)).to eq(5)

      # Step 3: Select RAM bank 2
      write_register(mbc3, 0x4000, 0x02)
      expect(mbc3.get_output(:ram_bank)).to eq(2)
      expect(mbc3.get_output(:rtc_mode)).to eq(0)

      # Step 4: Latch RTC
      write_register(mbc3, 0x6000, 0x00)
      write_register(mbc3, 0x6000, 0x01)

      # Step 5: Read RTC seconds
      write_register(mbc3, 0x4000, 0x08)
      expect(mbc3.get_output(:rtc_mode)).to eq(1)

      # Step 6: Back to RAM mode
      write_register(mbc3, 0x4000, 0x00)
      expect(mbc3.get_output(:rtc_mode)).to eq(0)

      # Step 7: Disable RAM/RTC when done
      write_register(mbc3, 0x0000, 0x00)
      expect(mbc3.get_output(:ram_enable)).to eq(0)
    end
  end

  describe 'Cartridge bus and persistence' do
    def with_mapper(**options, &block)
      inputs = { enable: 1, ce: 1, rom_mask: 0x7f, ram_mask: 3, has_ram: 1, cart_mbc_type: 0x10 }
      GameboyComponentClock.run(RHDL::Examples::GameBoy::MBC3, clock: :clk, **inputs.merge(options), &block)
    end

    def write(mapper, addr, byte)
      mapper.tick(cpu_addr: addr, cpu_wr: 1, cpu_rd: 0, cpu_di: byte)
      mapper.drive(cpu_wr: 0)
    end

    def write_rtc(mapper, index, byte)
      write(mapper, 0x4000, index)
      write(mapper, 0xa000, byte)
    end

    def latch(mapper)
      write(mapper, 0x6000, 0)
      write(mapper, 0x6000, 1)
    end

    def restore(mapper, timestamp:, state:)
      [timestamp & 0xffff, timestamp >> 16, state & 0xffff, state >> 16, 0].each_with_index do |word, addr|
        mapper.tick(bk_rtc_wr: 1, bk_addr: addr, bk_data: word)
      end
      mapper.tick(bk_rtc_wr: 0)
    end

    it 'drives ROM and enabled external RAM reads only and masks disabled RAM data' do
      with_mapper do |m|
        m.drive(cpu_rd: 1, cpu_addr: 0x7fff, cram_di: 0x56)
        expect(m[:cart_oe]).to eq(1)
        m.drive(cpu_addr: 0xa123)
        expect([m[:cart_oe], m[:cram_do]]).to eq([0, 0xff])
        write(m, 0, 0x0a)
        m.drive(cpu_rd: 1, cpu_addr: 0xbfff)
        expect([m[:cart_oe], m[:cram_do]]).to eq([1, 0x56])
        [0x8000, 0x9fff, 0xc000, 0xffff].each do |addr|
          m.drive(cpu_addr: addr)
          expect(m[:cart_oe]).to eq(0)
        end
        m.drive(cpu_addr: 0xa000, cpu_rd: 0, cpu_wr: 1)
        expect(m[:cart_oe]).to eq(0)
        m.drive(cpu_rd: 1, cpu_wr: 0, has_ram: 0)
        expect([m[:cart_oe], m[:cram_do]]).to eq([0, 0xff])
      end
    end

    it 'allows a timer-only cartridge to select the latched clock without enabling RAM' do
      with_mapper(has_ram: 0, cart_mbc_type: 0x0f) do |m|
        expect(m[:rtc_inuse]).to eq(0)
        write(m, 0, 0x0a)
        write_rtc(m, 8, 37)
        latch(m)
        m.drive(cpu_rd: 1, cpu_addr: 0xb701, cram_di: 0x32)
        expect([m[:cart_oe], m[:cram_do], m[:ram_enable], m[:rtc_inuse]]).to eq([1, 37, 0, 1])
        write(m, 0, 0)
        write(m, 0xa000, 13)
        latch(m)
        expect(m[:rtc_seconds]).to eq(37)
        m.drive(cpu_rd: 1, cpu_addr: 0xa000)
        expect([m[:cart_oe], m[:cram_do]]).to eq([0, 0xff])
      end
    end

    it 'reads all latched clock registers and packs day 8, halt and carry into the control byte' do
      with_mapper do |m|
        write(m, 0, 0x0a)
        bytes = [52, 48, 22, 0xab, 0xc1]
        bytes.each_with_index { |data, n| write_rtc(m, 8 + n, data) }
        latch(m)
        reads = (8..15).map do |index|
          write(m, 0x4000, index)
          m.drive(cpu_addr: 0xa000, cpu_rd: 1)
          m[:cram_do]
        end
        expect(reads).to eq(bytes + [0xff] * 3)
        expect([m[:rtc_days], m[:rtc_halt], m[:rtc_overflow]]).to eq([0x1ab, 1, 1])
      end
    end

    it 'latches only on an exact zero-to-one command and keeps the snapshot across live writes' do
      with_mapper do |m|
        write(m, 0, 0x0a)
        write_rtc(m, 8, 14)
        latch(m)
        write_rtc(m, 8, 19)
        [1, 0, 3, 0].each do |data|
          write(m, 0x6000, data)
          expect(m[:rtc_seconds]).to eq(14)
        end
        write(m, 0x7fff, 1)
        expect(m[:rtc_seconds]).to eq(19)
      end
    end

    it 'releases the data bus and ignores accesses and state loads while deselected' do
      with_mapper(enable: 0) do |m|
        write(m, 0, 0x0a)
        write(m, 0x2000, 42)
        m.tick(cpu_addr: 0x4000, cpu_rd: 1, savestate_load: 1, savestate_data: 0xc62a)
        expect([m[:cart_oe], m[:ram_enable]]).to eq([0, 0])
        m.tick(enable: 1, savestate_load: 0)
        expect([m[:rom_bank], m[:ram_bank], m[:rtc_mode], m[:ram_enable]]).to eq([1, 0, 0, 0])
      end
    end

    it 'round trips bank, mode and RAM enable through the 16-bit mapper save bus' do
      with_mapper do |m|
        write(m, 0, 0x0a)
        write(m, 0x2000, 42)
        write(m, 0x4000, 3)
        write(m, 0x4000, 8)
        snapshot = m[:savestate_back]
        expect(snapshot).to eq(0xc62a)
        m.tick(reset: 1)
        expect(m[:savestate_back]).to eq(1)
        m.tick(reset: 0, ce: 0, savestate_load: 1, savestate_data: snapshot)
        expect([m[:rom_bank], m[:ram_bank], m[:rtc_mode], m[:ram_enable]]).to eq([42, 3, 1, 0])
        expect(m[:savestate_back]).to eq(snapshot)
        m.tick(savestate_data: 0x842a)
        expect([m[:ram_bank], m[:rtc_mode], m[:ram_enable]]).to eq([2, 0, 1])
      end
    end

    it 'samples the host timestamp on each toggle and never overwrites the game clock with Unix time' do
      with_mapper do |m|
        m.tick(rtc_time: 0x1_65ab_1234)
        expect(m[:rtc_timestamp_out]).to eq(0x65ab_1234)
        m.tick(rtc_time: 0x1_65ab_5678)
        expect(m[:rtc_timestamp_out]).to eq(0x65ab_1234)
        m.tick(rtc_time: 0x65ab_5678)
        expect(m[:rtc_timestamp_out]).to eq(0x65ab_5678)
        expect(m[:rtc_savedtime_out]).to eq(0)
      end
    end

    it 'stages four little-endian backup words, then restores hours, day and flags on the commit word' do
      with_mapper do |m|
        packed = 27 | (22 << 6) | (19 << 12) | (315 << 17) | (3 << 27)
        m.tick(bk_rtc_wr: 0, bk_addr: 4, bk_data: 1)
        expect(m[:rtc_inuse]).to eq(0)
        m.tick(bk_rtc_wr: 1, bk_addr: 2, bk_data: packed & 0xffff)
        m.tick(bk_addr: 3, bk_data: packed >> 16)
        m.tick(bk_addr: 5, bk_data: 0)
        expect(m[:rtc_savedtime_out]).to eq(0)
        m.tick(bk_addr: 4)
        m.tick(bk_rtc_wr: 0)
        latch(m)
        expect(m[:rtc_inuse]).to eq(1)
        expect(m[:rtc_savedtime_out]).to eq(packed)
        expect(%i[rtc_seconds rtc_minutes rtc_hours rtc_days rtc_overflow rtc_halt].map { |pin| m[pin] })
          .to eq([27, 22, 19, 315, 1, 1])
      end
    end

    it 'catches up an older save without 32 kHz strobes and stops after the exact elapsed seconds' do
      with_mapper do |m|
        m.tick(rtc_time: 0x1_1235_0002)
        restore(m, timestamp: 0x1234_fffe, state: 58 | (59 << 6) | (23 << 12) | (511 << 17))
        m.tick(12)
        latch(m)
        expect([m[:rtc_seconds], m[:rtc_minutes], m[:rtc_hours], m[:rtc_days]]).to eq([2, 0, 0, 0])
        expect(m[:rtc_overflow]).to eq(1)
        expect(m[:rtc_timestamp_out]).to eq(0x1235_0002)
        expect(m[:rtc_savedtime_out]).to eq((1 << 27) | 2)
        m.tick(10)
        expect(m[:rtc_savedtime_out]).to eq((1 << 27) | 2)
      end
    end

    it 'never runs backwards or advances a halted save during catch-up' do
      with_mapper do |m|
        m.tick(rtc_time: 0x1_0000_0100)
        restore(m, timestamp: 0x105, state: 23)
        m.tick(10)
        expect(m[:rtc_savedtime_out]).to eq(23)
        restore(m, timestamp: 0xff, state: (1 << 28) | 12)
        m.tick(10)
        expect(m[:rtc_savedtime_out]).to eq((1 << 28) | 12)
      end
    end

    it 'ticks at exactly 32,768 enables per second and halts on command', timeout: 60 do
      with_mapper(ruby: false) do |m|
        write(m, 0, 0x0a)
        write_rtc(m, 8, 59)
        m.tick(32_767, ce_32k: 1)
        expect(m[:rtc_savedtime_out]).to eq(59)
        m.tick
        expect(m[:rtc_savedtime_out]).to eq(1 << 6)
        expect(m[:rtc_timestamp_out]).to eq(1)
        m.drive(ce_32k: 0)
        write_rtc(m, 12, 0x40)
        m.tick(32_768, ce_32k: 1)
        expect(m[:rtc_savedtime_out]).to eq((1 << 28) | (1 << 6))
      end
    end
  end
end
