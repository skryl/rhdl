# frozen_string_literal: true

# Use a fresh interpreter for every require. RubyGems may otherwise activate
# a gem left out of the dependencies, hiding a broken focused installation.
require 'rbconfig'
require 'rubygems'

# Test the isolation boundary even on machines with no other SDK installed.
abort "Unexpected consumer gem paths: #{Gem.path}" unless Gem.path == [Gem.dir]
%w[CIRCT_WORKSPACE_ROOT CIRCT_EXAMPLES_ROOT RHDL_MINIMAL_RUNTIME].each do |name|
  abort "Consumer inherited #{name}" if ENV.key?(name)
end
abort 'Found a CPU board before installing examples' unless Gem::Specification.find_all_by_name('circt-cpu8').empty?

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

env = { 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil, 'RUBYLIB' => nil, 'PATH' => '' }
entries.each do |entry, constant|
  code = <<~'RUBY'
    require 'rubygems'
    entry, constant = ARGV
    name = entry.tr('/', '-')
    gem name, '= 0.1.0.pre.1'
    declared = Gem.loaded_specs.keys
    require entry
    Object.const_get(constant)
    spec = Gem.loaded_specs.fetch(name)
    source = File.join(spec.full_gem_path, 'lib', "#{entry}.rb")
    abort "#{entry} came from outside the installed package" unless $LOADED_FEATURES.include?(source)
    extra = (Gem.loaded_specs.keys - declared).grep(/\Acirct(?:-|$)/)
    abort "#{entry} loaded undeclared dependencies: #{extra}" unless extra.empty?

    if defined?(CIRCT::Backends)
      expected = {
        'circt/sim/rust' => %i[interpreter jit compiler],
        'circt/sim/arcilator' => [:arcilator],
        'circt/sim/verilator' => [:verilator],
        'circt' => %i[interpreter jit compiler arcilator verilator]
      }
      actual = CIRCT::Backends.default.entries.keys
      abort "Unexpected backends for #{entry}: #{actual}" unless expected.fetch(entry, []).sort == actual.sort
    end

    if entry == 'circt/core'
      require 'circt/verifier'
      require 'rhdl/codegen/source/component_tree'
      abort 'Core pulled in the Ruby interpreter' if defined?(RHDL::Sim::Component)
      abort 'Missing host sources' unless CIRCT::Host::SOURCES.all? { |file| File.file?(file) && !File.symlink?(file) }
    elsif entry == 'circt/sim'
      require 'fiddle'
      version = Gem.loaded_specs.fetch('fiddle').version.to_s
      abort "Activated Fiddle #{version} but loaded #{Fiddle::VERSION}" unless Fiddle::VERSION == version
    elsif entry == 'circt'
      require 'rhdl'
      require 'rhdl/cli'
      abort 'Incompatible legacy require' unless CIRCT::HDL.equal?(RHDL::HDL)
    end
  RUBY
  system(env, RbConfig.ruby, '-e', code, entry, constant, exception: true)
end

# Bypass RubyGems entirely. Only Ruby's standard library and the two selected
# lib directories are visible. No compiler, native backend or board is loaded.
paths = %w[circt-core circt-dsl].map do |name|
  File.join(Gem::Specification.find_by_name(name, '= 0.1.0.pre.1').full_gem_path, 'lib')
end
minimal = <<~'RUBY'
  require 'circt/dsl'
  class AndGate < CIRCT::Component
    include CIRCT::DSL::Behavior
    input :a
    input :b
    output :y
    behavior { y <= a & b }
  end
  gate = AndGate.new('and')
  [0, 1].product([0, 1]).each do |a, b|
    gate.set_input(:a, a)
    gate.set_input(:b, b)
    gate.propagate
    abort 'wrong reference result' unless gate.get_output(:y) == (a & b)
  end
  abort 'unexpected dependencies' if defined?(Gem) || defined?(CIRCT::Compiler) || defined?(CIRCT::Session)
RUBY
system(env.merge('RHDL_MINIMAL_RUNTIME' => '1'), RbConfig.ruby, '--disable-gems', '-I',
       paths.join(File::PATH_SEPARATOR), '-e', minimal, exception: true)
puts "Loaded #{entries.length} SDK gems independently and ran the tool-free interpreter."
