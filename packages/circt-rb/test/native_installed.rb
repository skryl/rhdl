# frozen_string_literal: true

# Exercise installed, independently built gems from an empty directory.
# Run without Bundler or the checkout on RUBYLIB. No simulator is loaded
# before the command has explicitly built the selected native libraries.
require 'rubygems'
require 'open3'
require 'rbconfig'
require 'tmpdir'

engines = case ARGV
          when [] then %i[interpreter]
          when ['--all'] then %i[interpreter jit compiler]
          else abort 'Usage: native_installed.rb [--all]'
          end
gem 'circt-sim', '= 0.1.0.pre.1'
executable = Gem.bin_path('circt-sim', 'circt-native', Gem.loaded_specs.fetch('circt-sim').version)
help, _, status = Open3.capture3(RbConfig.ruby, executable, '--help')
raise 'missing circt-native help' unless status.success? && help.include?('circt-native build')

_, _, status = Open3.capture3(RbConfig.ruby, executable, 'build', 'rust', 'unknown')
raise 'accepted an invalid engine' unless status.exitstatus == 2

_, error, status = Open3.capture3({ 'PATH' => '' }, RbConfig.ruby, executable, 'build', 'rust')
raise 'should report missing Cargo' unless status.exitstatus == 1 && error.include?('Cargo is required')

mode = engines.size > 1 ? 'all' : 'interpreter'
%w[rust gates].each do |family|
  system(RbConfig.ruby, executable, 'build', family, mode, exception: true)
end

require 'circt/sim/rust'
require 'circt/sim/gates'

source = <<~MLIR
  hw.module @Register(in %clk: !seq.clock, in %d: i1, out q: i1) {
    %r = seq.compreg %d, %clk : i1
    hw.output %r : i1
  }
MLIR
design = CIRCT.compile(source, frontend: :mlir)
netlist = CIRCT::Synth::Lower.from_components(design)

Dir.mktmpdir('circt-installed-') do |cache|
  engines.each do |engine|
    gates = CIRCT::Sim::Native::Netlist::Simulator.new(netlist, backend: engine, lanes: 1)
    begin
      raise 'expected a native gate simulator' unless gates.native?
      CIRCT::Session.open(design, backend: engine, cache: cache) do |session|
        [1, 0, 1].each do |value|
          session.poke(:d, value).step(:clk).expect(:q, value)
          gates.poke('Register.d', value)
          gates.tick
          raise "gate mismatch for #{engine}" unless gates.peek('Register.q') == value
        end
      end
    ensure
      gates.close
    end
    puts "Installed Rust and gate #{engine} engines passed."
  end
end
