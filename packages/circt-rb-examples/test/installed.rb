# frozen_string_literal: true

# Run against an installed SDK and all example gems, outside Bundler.
require 'tmpdir'
require 'rbconfig'

BOARDS = %w[cpu8 mos6502 apple2 gameboy riscv ao486 sparc64].freeze
VERSION = '0.1.0.pre.1'

if ARGV.empty?
  root = File.expand_path(__FILE__)
  # An empty PATH prevents an accidentally installed compiler from masking
  # dependencies in the Ruby simulation and source discovery checks.
  env = {
    'RUBYOPT' => nil,
    'RUBYLIB' => RbConfig::CONFIG.values_at('rubylibdir', 'archdir').join(File::PATH_SEPARATOR),
    'BUNDLE_GEMFILE' => nil,
    'RHDL_GAMEBOY_HDL_DIR' => nil,
    'CIRCT_WORKSPACE_ROOT' => nil,
    'PATH' => ''
  }
  (BOARDS + %w[gameboy/import examples examples/import-first]).each do |entry|
    Dir.mktmpdir("circt-#{entry.tr('/', '-')}") do |dir|
      env['CIRCT_EXAMPLES_ROOT'] = File.join(dir, 'boards')
      abort "Failed to load #{entry}" unless system(env, RbConfig.ruby, root, entry, chdir: dir)
    end
  end
  exit
end

entry = ARGV.fetch(0)
board = entry.split('/').first
name = "circt-#{board}"
feature = board == 'examples' ? 'circt/examples' : "circt/examples/#{entry}"
gem name, "= #{VERSION}"
gem 'circt', "= #{VERSION}" if entry == 'gameboy/import'
dependencies = Gem.loaded_specs.keys
require 'circt' if %w[gameboy/import examples/import-first].include?(entry)
require 'circt/examples/gameboy/import' if entry == 'examples/import-first'
require feature
spec = Gem.loaded_specs.fetch(name)
raise "Expected installed #{name}" unless $LOADED_FEATURES.include?(File.join(spec.full_gem_path, 'lib', "#{feature}.rb"))
Dir.glob('**/*', base: spec.full_gem_path).each do |path|
  absolute = File.join(spec.full_gem_path, path)
  raise "Unexpected symlink #{path}" if File.symlink?(absolute)
  next if File.directory?(absolute) || %w[README.md LICENSE].include?(path)
  next if board == 'examples' && path == 'lib/circt/examples.rb'
  next if board != 'examples' && path.match?(%r{\Alib/circt/examples/#{board}(?:/.*)?\.rb\z})

  raise "Unexpected payload #{name}/#{path}"
end

def check(actual, expected)
  raise "Expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
end

case entry
when 'cpu8'
  cpu = CIRCT::Examples::CPU8::Harness.new(memory_contents: [0xA0, 5, 0xF0])
  cpu.step
  check(cpu.acc, 5)
when 'mos6502'
  bytes = CIRCT::Examples::MOS6502::Assembler.new.assemble('LDA #$2A')
  memory = CIRCT::Examples::MOS6502::Memory.new
  memory.load_program(bytes)
  check(memory.dump(0x8000, 2), [0xA9, 42])
when 'apple2'
  rom = CIRCT::Examples::Apple2::CharacterROM.new('character')
  rom.set_input(:addr, 8)
  [0, 1].each do |clk|
    rom.set_input(:clk, clk)
    rom.propagate
  end
  check(rom.get_output(:dout), 4)
when 'gameboy'
  timer = CIRCT::Examples::GameBoy::Timer.new('timer')
  timer.set_input(:cpu_addr, 3)
  timer.propagate
  check(timer.get_output(:cpu_do), 0xf8)
when 'gameboy/import'
  raise 'Loaded hand-written model during import' if defined?(CIRCT::Examples::GameBoy::Gameboy)
  File.write('gb.v', "module gb; endmodule\n")
  File.write('files.qip', "set_global_assignment -name VERILOG_FILE gb.v\n")
  importer = CIRCT::Examples::GameBoy::Import::SystemImporter.new(
    reference_root: '.', qip_path: 'files.qip', top_file: 'gb.v'
  )
  check(importer.resolve_sources.fetch(:top).fetch(:file), File.expand_path('gb.v'))
when 'riscv'
  branch = CIRCT::Examples::RISCV::BranchCond.new('branch')
  branch.set_input(:rs1_data, 0xffff_ffff)
  branch.set_input(:rs2_data, 1)
  branch.set_input(:funct3, CIRCT::Examples::RISCV::Funct3::BLT)
  branch.propagate
  check(branch.get_output(:branch_taken), 1)
  branch.set_input(:funct3, CIRCT::Examples::RISCV::Funct3::BLTU)
  branch.propagate
  check(branch.get_output(:branch_taken), 0)

  alu = CIRCT::Examples::RISCV::ALU.new('alu')
  alu.set_input(:a, 0xffff_fff9) # -7
  alu.set_input(:b, 3)
  alu.set_input(:op, alu.class::OP_DIV)
  alu.propagate
  check(alu.get_output(:result), 0xffff_fffe) # -2
  alu.set_input(:op, alu.class::OP_REM)
  alu.propagate
  check(alu.get_output(:result), 0xffff_ffff) # -1
when 'ao486'
  check(CIRCT::Examples::AO486::Import::CpuImporter::DEFAULT_REFERENCE_ROOT, File.expand_path('boards/ao486/reference'))
  Dir.mkdir('rtl')
  Dir.mkdir('rtl/ao486')
  File.write('rtl/ao486/ao486.v', "module ao486(input wire a, output wire y); assign y = a; endmodule\n")
  importer = CIRCT::Examples::AO486::Import::CpuImporter.new(source_path: 'rtl/ao486/ao486.v', output_dir: 'out')
  staged = importer.stage_verilog(workspace: 'staged')
  raise 'AO486 staging failed' unless File.read(staged.fetch(:staged_system_path)).include?('assign y = a')
when 'sparc64'
  check(CIRCT::Examples::SPARC64::Import::SystemImporter::DEFAULT_REFERENCE_ROOT, File.expand_path('boards/sparc64/reference'))
  File.write('W1.v', "module W1(input wire a, output wire y); assign y = a; endmodule\n")
  importer = CIRCT::Examples::SPARC64::Import::SystemImporter.new(reference_root: '.', top_file: 'W1.v')
  check(importer.resolve_sources.fetch(:closure_modules), ['W1'])
when 'examples'
  raise 'Eagerly loaded board code' unless CIRCT::Examples.autoload?(:GameBoy)
  check(CIRCT::Examples::CPU8::CPU, RHDL::HDL::CPU::CPU)
  check(CIRCT::Examples::MOS6502::CPU, RHDL::Examples::MOS6502::CPU)
  check(CIRCT::Examples::Apple2::Apple2, RHDL::Examples::Apple2::Apple2)
  check(CIRCT::Examples::GameBoy::Gameboy, RHDL::Examples::GameBoy::Gameboy)
  check(CIRCT::Examples::RISCV::CPU, RHDL::Examples::RISCV::CPU)
  check(CIRCT::Examples::AO486::Import::CpuImporter::DEFAULT_TOP, 'ao486')
  check(CIRCT::Examples::SPARC64::Import::SystemImporter::DEFAULT_TOP, 'W1')
when 'examples/import-first'
  check(CIRCT::Examples::GameBoy::Gameboy, RHDL::Examples::GameBoy::Gameboy)
  check(CIRCT::Examples::GameBoy::Import::SystemImporter::DEFAULT_TOP, 'gb')
  raise 'Loaded unrelated boards during import' unless CIRCT::Examples.autoload?(:CPU8)
else
  abort "Unknown example #{board}"
end

loaded = Gem.loaded_specs.keys & BOARDS.map { |id| "circt-#{id}" }
check(loaded, [name]) unless board == 'examples'
check((Gem.loaded_specs.keys - dependencies).grep(/\Acirct(?:-|$)/), [])
puts "OK #{spec.full_name} (#{feature})"
