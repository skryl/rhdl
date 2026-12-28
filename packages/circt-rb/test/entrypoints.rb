# frozen_string_literal: true

# Run each public entry point independently. No Bundler or monorepo load path
# may supply a dependency that was left out of the gem.
require 'rubygems'
require 'rbconfig'

entries = {
  'circt/core' => 'CIRCT::Compiler',
  'circt/import' => 'CIRCT::Import',
  'circt/raise' => 'CIRCT::Raise',
  'circt/synth' => 'CIRCT::Synth',
  'circt/dsl' => 'CIRCT::Component',
  'circt/components' => 'CIRCT::HDL::HalfAdder',
  'circt/sim' => 'CIRCT::Session',
  'circt/sim/rust' => 'CIRCT::Sim::Native::IR::Simulator',
  'circt/sim/verilator' => 'CIRCT::Sim::Native::Verilog::Verilator::Runtime',
  'circt/sim/arcilator' => 'CIRCT::Sim::Native::MLIR::Arcilator::Runtime',
  'circt/sim/gates' => 'CIRCT::Sim::Native::Netlist::Simulator',
  'circt/test' => 'CIRCT::Test',
  'circt/diagram' => 'CIRCT::Diagram',
  'circt/debug' => 'CIRCT::Debug',
  'circt/tui' => 'CIRCT::TUI',
  'circt/cli' => 'CIRCT::CLI',
  'circt' => 'CIRCT::Verifier'
}

entries.each do |entry, constant|
  env = { 'RUBYOPT' => nil, 'RUBYLIB' => RbConfig::CONFIG.values_at('rubylibdir', 'archdir').join(File::PATH_SEPARATOR), 'BUNDLE_GEMFILE' => nil }
  code = <<~'RUBY'
    require 'rubygems'
    entry, constant = ARGV
    name = entry.tr('/', '-')
    gem name, '= 0.1.0.pre.1'
    require entry
    Object.const_get(constant)
    abort "missing #{name}" unless Gem.loaded_specs.key?(name)
  RUBY
  abort "Failed to load #{entry}" unless system(env, RbConfig.ruby, '-e', code, entry, constant)
end
puts "Loaded #{entries.length} SDK gems independently."
