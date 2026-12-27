# frozen_string_literal: true

require 'spec_helper'
require_relative 'test_cartridge'
require_relative '../../../../examples/gameboy/hdl/gameboy'

# Game Boy Top-Level (GB) Unit Tests
# Tests the main Game Boy system integration module
#
# The GB uses the SequentialComponent DSL for IR compilation.
# Tests verify the component structure via IR and integration through IR runner.
#
# The GB module integrates all subsystems:
# - SM83 CPU (Z80 variant)
# - PPU (Pixel Processing Unit - Video)
# - APU (Audio Processing Unit - Sound)
# - Timer
# - Memory controllers (VRAM, WRAM, ZPRAM)
# - DMA engines (OAM DMA, HDMA for GBC)
# - Serial link port

RSpec.describe 'GameBoy GB Top-Level Module' do
  include GameBoyTestCartridge

  describe 'Module Loading' do
    it 'defines the GB class' do
      expect(defined?(RHDL::Examples::GameBoy::GB)).to eq('constant')
    end

    it 'inherits from SequentialComponent' do
      expect(RHDL::Examples::GameBoy::GB.superclass).to eq(RHDL::HDL::SequentialComponent)
    end
  end

  describe 'GB Component Structure' do
    let(:gb) { RHDL::Examples::GameBoy::GB.new('gb') }
    let(:ir) { gb.class.to_flat_circt_nodes }
    let(:port_names) { ir.ports.map { |p| p.name.to_sym } }

    describe 'Clock and Reset Inputs (via IR)' do
      it 'has reset input' do
        expect(port_names).to include(:reset)
      end

      it 'has clk_sys input' do
        expect(port_names).to include(:clk_sys)
      end

      it 'has ce (clock enable) input' do
        expect(port_names).to include(:ce)
      end

      it 'has ce_n (inverted clock enable) input' do
        expect(port_names).to include(:ce_n)
      end

      it 'has ce_2x (GBC double speed) input' do
        expect(port_names).to include(:ce_2x)
      end
    end

    describe 'Configuration Inputs (via IR)' do
      it 'has joystick input (8-bit)' do
        expect(port_names).to include(:joystick)
      end

      it 'has is_gbc input (GBC mode)' do
        expect(port_names).to include(:is_gbc)
      end

      it 'has is_sgb input (SGB mode)' do
        expect(port_names).to include(:is_sgb)
      end

      it 'has megaduck input' do
        expect(port_names).to include(:megaduck)
      end
    end

    describe 'Cartridge Interface (via IR)' do
      it 'has cart_do input (8-bit data from cart)' do
        expect(port_names).to include(:cart_do)
      end

      it 'has ext_bus_addr output (15-bit address)' do
        expect(port_names).to include(:ext_bus_addr)
      end

      it 'has cart_rd output' do
        expect(port_names).to include(:cart_rd)
      end

      it 'has cart_wr output' do
        expect(port_names).to include(:cart_wr)
      end

      it 'has cart_di output (8-bit data to cart)' do
        expect(port_names).to include(:cart_di)
      end
    end

    describe 'LCD Interface (via IR)' do
      it 'has lcd_clkena output' do
        expect(port_names).to include(:lcd_clkena)
      end

      it 'has lcd_data output (15-bit color)' do
        expect(port_names).to include(:lcd_data)
      end

      it 'has lcd_on output' do
        expect(port_names).to include(:lcd_on)
      end

      it 'has lcd_vsync output' do
        expect(port_names).to include(:lcd_vsync)
      end
    end

    describe 'Audio Outputs (via IR)' do
      it 'has audio_l output (16-bit left channel)' do
        expect(port_names).to include(:audio_l)
      end

      it 'has audio_r output (16-bit right channel)' do
        expect(port_names).to include(:audio_r)
      end
    end

    describe 'Debug Outputs (via IR)' do
      it 'has debug_cpu_pc output (16-bit PC)' do
        expect(port_names).to include(:debug_cpu_pc)
      end

      it 'has debug_cpu_acc output (8-bit accumulator)' do
        expect(port_names).to include(:debug_cpu_acc)
      end

      it 'has debug_sp output (16-bit stack pointer)' do
        expect(port_names).to include(:debug_sp)
      end
    end

    describe 'Serial Port (via IR)' do
      it 'has serial_clk_out output' do
        expect(port_names).to include(:serial_clk_out)
      end

      it 'has serial_data_out output' do
        expect(port_names).to include(:serial_data_out)
      end
    end

    describe 'IR Generation' do
      it 'can generate IR representation' do
        expect(ir).not_to be_nil
        expect(ir.ports.length).to be > 0
      end

      it 'can generate flattened IR' do
        expect(gb.class.to_flat_circt_nodes).not_to be_nil
      end

      it 'has many ports (large component)' do
        # GB is a large top-level module with many I/O ports
        expect(ir.ports.length).to be > 30
      end
    end
  end

  describe 'GB Integration Tests' do
    include_context 'compiled Game Boy board'

    # Helper to create a simple test ROM
    def create_simple_rom(code_bytes = [], entry: 0x0150)
      rom = Array.new(32 * 1024, 0x00)

      # Nintendo logo (required for boot validation)
      nintendo_logo = [
        0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B,
        0x03, 0x73, 0x00, 0x83, 0x00, 0x0C, 0x00, 0x0D,
        0x00, 0x08, 0x11, 0x1F, 0x88, 0x89, 0x00, 0x0E,
        0xDC, 0xCC, 0x6E, 0xE6, 0xDD, 0xDD, 0xD9, 0x99,
        0xBB, 0xBB, 0x67, 0x63, 0x6E, 0x0E, 0xEC, 0xCC,
        0xDD, 0xDC, 0x99, 0x9F, 0xBB, 0xB9, 0x33, 0x3E
      ]
      nintendo_logo.each_with_index { |b, i| rom[0x104 + i] = b }

      "GBTEST".bytes.each_with_index { |b, i| rom[0x134 + i] = b }

      checksum = 0
      (0x134...0x14D).each { |i| checksum = (checksum - rom[i] - 1) & 0xFF }
      rom[0x14D] = checksum

      # Entry point at 0x0100 jumps to our test code
      rom[0x100] = 0x00  # NOP
      rom[0x101] = 0xC3  # JP entry
      rom[0x102] = entry & 0xFF
      rom[0x103] = (entry >> 8) & 0xFF

      # Test code
      if code_bytes.empty?
        # Default: LD A, 0x42; HALT
        code_bytes = [0x3E, 0x42, 0x76]
      end
      code_bytes.each_with_index { |b, i| rom[entry + i] = b }

      rom.pack('C*')
    end

    describe 'Boot ROM Execution' do
      it 'starts at address 0x0000 (boot ROM)' do
        @runner.load_rom(create_simple_rom)
        @runner.reset

        pc = @runner.cpu_state[:pc]
        expect(pc).to eq(0)
      end

      it 'executes the DMG boot ROM, unmaps it and runs the cartridge program', timeout: 1800 do
        @runner.load_rom(create_simple_rom)
        @runner.reset
        @runner.run_steps(18_000_000)
        expect(@runner.debug_state).to include(gb_core_boot_rom_enabled: 1)
        expect(@runner.frame_count).to be_between(250, 255)

        @runner.run_steps(1_000_000)
        expect(@runner.debug_state).to include(gb_core_boot_rom_enabled: 0)
        expect(@runner.cpu_state).to include(pc: 0x0153, a: 0x42, halted: true)
      end
    end

    describe 'CPU peripheral bus' do
      def load_program(*bytes)
        @runner.load_boot_rom((bytes + [0x76]).pack('C*').ljust(256, "\0"))
        @runner.reset
      end

      it 'leaves the display off until the firmware enables LCDC' do
        load_program(0xF0, 0x40) # LDH A,[LCDC]
        @runner.run_steps(100)
        expect(@runner.cpu_state[:a]).to eq(0)
      end

      it 'exposes the boot options at FF50 only while the firmware is mapped' do
        # Read options into B, then execute the final LDH [FF50],A.
        boot = [0xF0, 0x50, 0x47, 0xC3, 0xFE, 0x00].pack('C*').ljust(0xFE, "\0")
        @runner.load_boot_rom(boot + "\xE0\x50".b)
        @runner.load_rom(create_simple_rom([0xF0, 0x50, 0x76]))
        @runner.reset
        @runner.run_steps(200)
        expect(@runner.cpu_state).to include(b: 0, a: 0xFF, halted: true)
      end

      it 'selects the direction and action groups through P1' do
        load_program(
          0x3E, 0x20, 0xE0, 0x00, 0xF0, 0x00, 0x47, # P14 low, read into B
          0x3E, 0x10, 0xE0, 0x00, 0xF0, 0x00, 0x4F, # P15 low, read into C
          0x3E, 0x30, 0xE0, 0x00, 0xF0, 0x00        # Neither selected
        )
        @runner.inject_key(0) # Right
        @runner.inject_key(7) # Start
        @runner.run_steps(300)
        expect(@runner.cpu_state).to include(b: 0xEE, c: 0xD7, a: 0xFF)
      end

      it 'sets and clears the interrupt request bits by writing IF' do
        load_program(
          0x3E, 0x05, 0xE0, 0x0F, 0xF0, 0x0F, 0x47,
          0xAF, 0xE0, 0x0F, 0xF0, 0x0F
        )
        @runner.run_steps(200)
        expect(@runner.cpu_state).to include(b: 0xE5, a: 0xE0)
      end

      it 'holds the priority vector through acknowledge and leaves the next request pending' do
        program = [
          0x31, 0xFE, 0xFF, # SP at $FFFE
          0x3E, 0x05, 0xEA, 0xFF, 0xFF, 0xE0, 0x0F, # Enable and request VBlank and timer
          0xFB, 0x00, 0x18, 0xFE
        ]
        program.fill(0, program.size...0x40)
        load_program(*program, 0xF0, 0x0F, 0x18, 0xFE) # Read IF at VBlank vector
        @runner.run_steps(300)
        expect(@runner.cpu_state).to include(a: 0xE4, sp: 0xFFFC)
      end

      it 'sees the mode 3 and HBlank transitions after the shorter first LCD line' do
        # Start STAT reads at dots 565 and 737 from reset. These loops
        # cross the same boundaries as the cartridge tile copy routine.
        [[32, 2, 3], [43, 1, 0]].each do |count, padding, expected|
          load_program(
            0x31, 0xFE, 0xFF,       # LD SP,$FFFE
            0x3E, 0x91, 0xE0, 0x40, # Enable LCD
            0x06, count, 0x05, 0x20, 0xFD, # LD B,count / DEC B / JR NZ
            *Array.new(padding, 0), 0xF0, 0x41 # NOPs then LDH A,[STAT]
          )
          @runner.run_steps(800)
          expect(@runner.cpu_state.fetch(:a) & 3).to eq(expected)
        end
      end

      it 'enters the LCD interrupt on the LY compare edge and resumes the polling loop' do
        # LYC=1 matches at dot 559. IF is visible at 560 as the
        # next fetch starts. MiSTer discards the JR at $001A.
        program = [
          0x31, 0xFE, 0xFF,                         # LD SP,$FFFE
          0x3E, 0x02, 0xE0, 0xFF,                  # IE = LCD
          0x3E, 0x40, 0xE0, 0x41,                  # STAT = coincidence
          0x3E, 0x01, 0xE0, 0x45, 0xAF, 0xE0, 0x0F, # LYC = 1, IF = 0
          0x3E, 0x91, 0xE0, 0x40, 0xFB, 0x00,      # Enable LCD, EI, NOP
          0xF0, 0x44, 0x18, 0xFC                   # Read LY and loop
        ]
        program.fill(0, program.size...0x48)
        load_program(*program, 0xF0, 0x44, 0xE0, 0x47, 0xD9) # Read LY, set BGP, RETI
        @runner.run_steps(580)
        expect(@runner.cpu_state).to include(pc: 0x0048, sp: 0xFFFC)
        @runner.run_steps(40)
        expect(@runner.cpu_state).to include(pc: 0x001A, sp: 0xFFFE, a: 1)
      end

      it 'accesses independent VRAM banks using VBK in CGB mode' do
        load_program(
          0x21, 0x00, 0x80, 0x36, 0x42, # Bank 0, write $42 at $8000
          0x3E, 0x01, 0xE0, 0x4F, 0x36, 0xAC, 0x46, # Bank 1, write $AC and read B
          0xAF, 0xE0, 0x4F, 0x7E # Bank 0, read A
        )
        @runner.sim.poke('is_gbc', 1)
        @runner.run_steps(200)
        expect(@runner.cpu_state).to include(b: 0xAC, a: 0x42)
      end

      it 'decodes CPU writes to both ends of OAM and excludes $FEA0' do
        load_program(
          0x21, 0x00, 0xFE, 0x36, 0x42, 0x46, # LD HL,$FE00 and store/read B
          0x2E, 0x9F, 0x36, 0xAC, 0x4E,       # Store/read C at $FE9F
          0x2C, 0x36, 0x7E, 0x7E              # Store/read A at $FEA0
        )
        @runner.run_steps(300)
        expect(@runner.cpu_state).to include(b: 0x42, c: 0xAC, a: 0xFF)
      end

      { 'WRAM' => 0xC0, 'VRAM' => 0x80, 'cartridge ROM' => 0x02 }.each do |source, page|
        it "transfers all 160 bytes of #{source} to OAM while the CPU runs in HRAM" do
          if source == 'cartridge ROM'
            @runner.load_rom(create_simple_rom(160.downto(1).to_a, entry: page << 8))
            fill_source = []
          else
            fill_source = [
              0x21, 0x00, page, 0x06, 160,
              0x78, 0x22, 0x05, 0x20, 0xFB # Fill RAM with 160, 159, ..., 1
            ]
          end
          routine = [
            0x3E, page, 0xE0, 0x46,       # Write source page to DMA
            0x3E, 40, 0x3D, 0x20, 0xFD,  # Wait for 160 machine cycles
            0x21, 0x00, 0xFE, 0x06, 160, # HL = OAM, B = expected byte
            0x2A, 0xB8, 0x20, 0x03,      # Compare (HL+) to B, stop on a mismatch
            0x05, 0x20, 0xF9, 0x76       # Repeat until B reaches zero
          ]
          load_program(
            *fill_source,
            0x21, 0x80, 0xFF, # Copy the transfer routine to HRAM
            *routine.flat_map { |byte| [0x3E, byte, 0x22] },
            0xC3, 0x80, 0xFF
          )
          @runner.run_steps(14_000)
          expect(@runner.cpu_state).to include(b: 0, a: 1, halted: true)
        end
      end
    end

    describe 'CPU Execution' do
      it 'executes LD A,n instruction' do
        code = [
          0x3E, 0x42,  # LD A, 0x42
          0x76         # HALT
        ]
        boot_test_cartridge(@runner, create_simple_rom(code))
        @runner.run_steps(100)
        expect(@runner.cpu_state[:a]).to eq(0x42)
      end

      it 'executes register transfer instructions' do
        code = [
          0x3E, 0xAB,  # LD A, 0xAB
          0x47,        # LD B, A
          0x4F,        # LD C, A
          0x76         # HALT
        ]
        boot_test_cartridge(@runner, create_simple_rom(code))
        @runner.run_steps(100)
        expect(@runner.cpu_state[:b]).to eq(0xAB)
        expect(@runner.cpu_state[:c]).to eq(0xAB)
      end
    end

    describe 'Memory Access' do
      it 'can write to and read from HRAM ($FF80-$FFFE)' do
        code = [
          0x3E, 0x55,  # LD A, 0x55
          0xE0, 0x80,  # LDH (FF80), A
          0xAF,        # XOR A (clear A)
          0xF0, 0x80,  # LDH A, (FF80)
          0x76         # HALT
        ]
        boot_test_cartridge(@runner, create_simple_rom(code))
        @runner.run_steps(200)
        expect(@runner.cpu_state[:a]).to eq(0x55)
      end
    end

    describe 'LCD Output' do
      it 'provides framebuffer data' do
        @runner.load_rom(create_simple_rom)
        @runner.reset

        # Run enough cycles for at least one frame
        cycles_per_frame = 70224
        @runner.run_steps(cycles_per_frame * 2)

        framebuffer = @runner.read_framebuffer
        expect(framebuffer).to be_a(Array)
        expect(framebuffer.length).to eq(144)  # Screen height
        expect(framebuffer[0].length).to eq(160)  # Screen width
      end
    end

    describe 'CPU State Tracking' do
      it 'provides all CPU registers' do
        @runner.load_rom(create_simple_rom)
        @runner.reset
        @runner.run_steps(1000)

        state = @runner.cpu_state
        expect(state).to have_key(:pc)
        expect(state).to have_key(:a)
        expect(state).to have_key(:f)
        expect(state).to have_key(:b)
        expect(state).to have_key(:c)
        expect(state).to have_key(:d)
        expect(state).to have_key(:e)
        expect(state).to have_key(:h)
        expect(state).to have_key(:l)
        expect(state).to have_key(:sp)
        expect(state).to have_key(:cycles)
      end

      it 'tracks cycle count' do
        @runner.load_rom(create_simple_rom)
        @runner.reset

        initial_cycles = @runner.cycle_count
        @runner.run_steps(1000)
        final_cycles = @runner.cycle_count

        expect(final_cycles - initial_cycles).to eq(1000)
      end
    end
  end
end
