# frozen_string_literal: true

module Apple2RomFixtures
  ROM_PATH = File.expand_path('../../examples/apple2/software/roms/appleiigo.rom', __dir__)
  KARATEKA_MEM_PATH = File.expand_path('../../examples/apple2/software/disks/karateka_mem.bin', __dir__)

  def load_apple2_rom
    @rom_available = File.file?(ROM_PATH)
    @rom_data = File.binread(ROM_PATH).bytes if @rom_available
  end

  def load_karateka_fixtures
    load_apple2_rom
    @karateka_available = File.file?(KARATEKA_MEM_PATH)
    @karateka_mem = File.binread(KARATEKA_MEM_PATH).bytes if @karateka_available
  end

  def create_karateka_rom
    rom = @rom_data.dup
    rom[0x2FFC, 2] = [0x2A, 0xB8] # Reset vector points to $B82A.
    rom
  end
end
