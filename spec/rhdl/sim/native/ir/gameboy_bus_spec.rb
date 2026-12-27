# frozen_string_literal: true

require 'spec_helper'

module RHDL::SpecFixtures
  class ImportedGameBoyClock < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk_sys
    input :ce
    input :ce_n
    input :ce_2x
    input :lcd_vsync
    output :lcd_clkena
    output :lcd_data_gb, width: 2
    output :observed, width: 3

    behavior do
      lcd_clkena <= lit(1, width: 1)
      lcd_data_gb <= lit(3, width: 2)
    end
    sequential clock: :clk_sys do
      observed <= cat(ce, ce_n, ce_2x)
    end
  end

  # The handwritten top owns the clock divider. lcd_clkena may remain
  # asserted for an entire scanline, including across host batches.
  class GameBoyLCDClock < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk_sys
    input :speedup
    input :hold
    input :pixel, width: 2
    output :lcd_ce
    output :lcd_clkena
    output :lcd_data_gb, width: 2

    behavior do
      lcd_ce <= speedup & ~hold
      lcd_clkena <= lit(1, width: 1)
    end

    sequential clock: :clk_sys do
      lcd_data_gb <= pixel
    end
  end

  class GameBoyBus < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk_sys
    input :reset
    input :speedup
    input :cart_do, width: 8
    input :boot_rom_do, width: 8
    input :lcd_vsync
    input :address, width: 15
    input :write
    input :data, width: 8
    output :ext_bus_addr, width: 15
    output :ext_bus_a15
    output :cart_rd
    output :cart_wr
    output :cart_di, width: 8
    output :sample, width: 8
    output :boot_rom_addr, width: 8
    output :lcd_ce
    output :lcd_clkena
    output :lcd_data_gb, width: 2
    output :divider, width: 3
    output :ce
    wire :speed_ctrl__clkdiv, width: 3

    behavior do
      ce <= speedup
      lcd_ce <= ce
      lcd_clkena <= ce
      boot_rom_addr <= address[7..0]
      lcd_data_gb <= cart_do[1..0]
      ext_bus_a15 <= lit(0, width: 1)
      ext_bus_addr <= address
      cart_rd <= ~write
      cart_wr <= write
      cart_di <= data
      divider <= speed_ctrl__clkdiv
    end

    sequential clock: :clk_sys, reset: :reset, reset_values: { sample: 0, speed_ctrl__clkdiv: 0 } do
      sample <= cart_do
      speed_ctrl__clkdiv <= speed_ctrl__clkdiv + lit(1, width: 3)
    end
  end
end

RSpec.describe 'Game Boy CIRCT cartridge interface' do
  def step(sim, addr, value = nil)
    sim.poke('address', addr)
    sim.poke('write', value ? 1 : 0)
    sim.poke('data', value || 0)
    sim.run_gb_cycles(1)
    sim.peek('sample')
  end

  %i[interpreter jit compiler].each do |backend|
    it "captures consecutive enabled LCD dots from the internal divider on #{backend}" do
      sim = RHDL::Sim::Native::IR::Simulator.new(
        RHDL::SpecFixtures::GameBoyLCDClock.to_circt_design, backend: backend,
        trim_batched_gameboy_state: backend == :compiler
      )
      expect(sim.gameboy_mode?).to be(true)
      sim.poke('pixel', 2)
      sim.run_gb_cycles(2)
      sim.poke('hold', 1)
      sim.poke('pixel', 1)
      sim.run_gb_cycles(3)
      sim.poke('hold', 0)
      sim.poke('pixel', 3)
      sim.run_gb_cycles(158)
      expect(sim.read_framebuffer.first(161)).to eq([2, 2] + [3] * 158 + [0])
    ensure
      sim&.close
    end

    it "commits falling-edge LCD control writes across batch boundaries on #{backend}" do
      component = stub_const('FallingGameBoyClock', Class.new(RHDL::Sim::Component))
      component.include(RHDL::DSL::Sequential)
      component.input :clk_sys
      component.input :ce
      component.input :pixel, width: 8
      component.output :lcd_clkena
      component.output :lcd_data_gb, width: 2
      component.output :lcdc, width: 8
      component.output :falling_count, width: 8
      component.wire :clk_n
      component.behavior do
        clk_n <= ~clk_sys
        lcd_clkena <= ce
        lcd_data_gb <= lcdc[1..0]
      end
      component.sequential clock: :clk_n do
        lcdc <= pixel
        falling_count <= falling_count + lit(1, width: 8)
      end

      sim = RHDL::Sim::Native::IR::Simulator.new(
        component.to_circt_design, backend: backend, trim_batched_gameboy_state: backend == :compiler
      )
      expect(sim.gameboy_mode?).to be(true)
      sim.run_gb_cycles(1)
      before = sim.peek('falling_count')
      sim.poke('pixel', 0x91)
      sim.run_gb_cycles(1)
      expect(sim.peek('lcdc')).to eq(0x91)
      sim.poke('pixel', 0x83)
      sim.run_gb_cycles(5)
      expect(sim.peek('lcdc')).to eq(0x83)
      expect(sim.peek('falling_count')).to eq(before + 6)
    ensure
      sim&.close
    end

    it "keeps the imported 8-phase clock enables across batch boundaries on #{backend}" do
      design = RHDL::SpecFixtures::ImportedGameBoyClock.to_circt_design
      sim = RHDL::Sim::Native::IR::Simulator.new(design.runtime_json, backend: backend)
      expect(sim.gameboy_mode?).to be(true)
      observations = [1, 1, 2, 1, 3, 1].map do |n|
        sim.run_gb_cycles(n)
        sim.peek('observed')
      end
      expect(observations).to eq([5, 0, 0, 3, 0, 5])
      expect(sim.read_framebuffer.first(3)).to eq([3, 3, 0])
    ensure
      sim&.close
    end

    it "gives the vertical sync edge priority over the next pixel on #{backend}" do
      design = RHDL::SpecFixtures::ImportedGameBoyClock.to_circt_design
      sim = RHDL::Sim::Native::IR::Simulator.new(design, backend: backend)
      sim.poke('lcd_vsync', 1)
      sim.run_gb_cycles(1)
      expect(sim.frame_count).to eq(1)
      expect(sim.read_framebuffer.first).to eq(0)
      sim.poke('lcd_vsync', 0)
      sim.run_gb_cycles(8)
      expect(sim.read_framebuffer.first(2)).to eq([3, 0])
    ensure
      sim&.close
    end

    it "resets Game Boy RAM, LCD and MBC1 state but retains both ROMs on #{backend}", timeout: 120 do
      design = RHDL::SpecFixtures::GameBoyBus.to_circt_design
      sim = RHDL::Sim::Native::IR::Simulator.new(design, backend: backend)
      expect(sim.gameboy_mode?).to be(true)
      rom = Array.new(4 * 0x4000, 0)
      rom[0x147] = 1 # MBC1
      rom[0x148] = 1 # four banks
      rom[0x100] = 0xc3
      rom[0x4000] = 0x41
      rom[0x8000] = 0x42
      sim.load_rom(rom)
      sim.load_boot_rom([0x31])
      sim.poke('lcd_vsync', 1)
      step(sim, 0x2000, 2)
      sim.poke('lcd_vsync', 0)
      expect(step(sim, 0x4000)).to eq(0x42)
      expect(sim.peek('boot_rom_do')).to eq(0x31)
      expect(sim.frame_count).to eq(1)
      expect(sim.read_framebuffer.first).to eq(2)

      sim.write_zpram(10, 42)
      sim.write_wram(100, 51)
      sim.write_vram(200, 67)
      expect([sim.read_zpram(10), sim.read_wram(100), sim.read_vram(200)]).to eq([42, 51, 67])

      # Leave the cartridge reset pin low to isolate the host reset.
      sim.reset
      aggregate_failures do
        expect([sim.read_zpram(10), sim.read_wram(100), sim.read_vram(200)]).to eq([0, 0, 0])
        expect(sim.frame_count).to eq(0)
        expect(sim.read_framebuffer.uniq).to eq([0])
        expect(sim.runner_read_memory(0x100, 1)).to eq([0xc3])
        expect(sim.runner_read_memory(0x4000, 1)).to eq([0x41])
        expect(step(sim, 0x4000)).to eq(0x41)
        expect(sim.peek('boot_rom_do')).to eq(0x31)
        expect(sim.read_framebuffer.first(2)).to eq([1, 0])
      end
    ensure
      sim&.close
    end

    it "retains MBC1 banks across batches without modifying internal registers on #{backend}" do
      sim = RHDL::Sim::Native::IR::Simulator.new(RHDL::SpecFixtures::GameBoyBus.to_circt_runtime_json, backend: backend)
      expect(sim.gameboy_mode?).to be(true)
      # Eight banks with distinct bytes at the same offset in each bank.
      rom = Array.new(8 * 0x4000, 0)
      rom[0x147] = 1
      rom[0x148] = 2
      8.times { |i| rom[i * 0x4000 + 0x239f] = i + 0x40 }
      sim.load_rom(rom)
      sim.poke('reset', 1)
      sim.run_gb_cycles(1)
      sim.poke('reset', 0)
      expect(step(sim, 0x639f)).to eq(0x41)
      step(sim, 0x2000, 2)
      expect(step(sim, 0x639f)).to eq(0x42)
      expect(sim.runner_read_memory(0x639f, 1)).to eq([0x42])
      expect(sim.runner_read_memory(0x239f, 1)).to eq([0x40])
      expect(sim.runner_write_memory(0xC142, [3, 4])).to eq(2)
      expect(sim.read_wram(0x142)).to eq(3)
      expect(sim.runner_read_memory(0xE142, 2)).to eq([3, 4])
      expect(sim.runner_load_memory([55], 0xFF80)).to be(true)
      expect(sim.read_zpram(0)).to eq(55)
      expect(step(sim, 0x239f)).to eq(0x40)
      expect(sim.peek('divider')).to eq(4)
      step(sim, 0x2000, 0)
      expect(step(sim, 0x639f)).to eq(0x41)
      step(sim, 0x2000, 7)
      expect(step(sim, 0x639f)).to eq(0x47)
      sim.poke('reset', 1)
      sim.run_gb_cycles(1)
      sim.poke('reset', 0)
      expect(step(sim, 0x639f)).to eq(0x41)
    ensure
      sim&.close
    end
  end
end
