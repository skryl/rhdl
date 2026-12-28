# frozen_string_literal: true

# Run after installing the SDK, before installing any optional example gems.
require 'open3'
require 'rbconfig'
require 'tmpdir'

compile = ARGV.delete('--compile')
abort 'Usage: ruby cli_installed.rb [--compile]' unless ARGV.empty?
cli = Gem.bin_path('circt-cli', 'circt', '= 0.1.0.pre.1')
env = {
  'RUBYOPT' => nil, 'RUBYLIB' => nil, 'BUNDLE_GEMFILE' => nil,
  'CIRCT_EXAMPLES_ROOT' => nil
}
env['PATH'] = '' unless compile

Dir.mktmpdir('circt-cli') do |dir|
  env['CIRCT_WORKSPACE_ROOT'] = dir
  run = lambda do |*args, error: nil|
    output, status = Open3.capture2e(env, RbConfig.ruby, cli, *args, chdir: dir)
    success = if error
                !status.success? && output.include?(error) && !output.match?(/LoadError|NameError|ENOENT|\bfrom .*\.rb:/)
              else
                status.success?
              end
    abort "circt #{args.join(' ')} failed the installed CLI check\n#{output}" unless success
    output
  end

  listing = run.call('tui', '--list')
  abort 'Missing built-in components' unless listing.include?('arithmetic/half_adder')
  abort 'Unavailable CPU components were advertised' if listing.include?('cpu/')

  run.call('diagram', 'arithmetic/half_adder', '--format', 'dot', '--out', 'graphs')
  graph = File.read(File.join(dir, 'graphs', 'half_adder_component.dot'))
  abort 'Invalid component graph' unless graph.include?('digraph') && graph.include?('half_adder')

  diagrams = run.call('diagram', '--all', '--mode', 'component')
  abort "Invalid catalog entries\n#{diagrams}" if diagrams.include?('[ERROR]')
  abort 'Missing component diagrams' unless File.file?(File.join(dir, 'diagrams/component/sequential/counter.dot'))

  run.call('diagram', 'cpu/cpu', error: 'circt-cpu8')
  run.call('gates', '--simcpu', error: 'circt-cpu8')
  run.call('export', 'RHDL::HDL::CPU::CPU', '--lang', 'verilog', '--out', 'rtl', error: 'circt-cpu8')
  run.call('export', '--all', '--scope', 'examples', '--out', 'rtl', error: 'circt-mos6502')
  run.call('examples', 'mos6502', '--build', error: 'circt-mos6502')
  run.call('examples', 'apple2', error: 'CIRCT_EXAMPLES_ROOT')

  if compile
    run.call('export', 'arithmetic/half_adder', '--lang', 'verilog', '--out', 'rtl')
    verilog = File.read(File.join(dir, 'rtl', 'half_adder.v'))
    abort 'Invalid exported module' unless verilog.match?(/module\s+half_adder\b/) && verilog.include?('endmodule')
    run.call('export', 'arithmetic/alu_16bit', '--lang', 'verilog', '--out', 'rtl')
    alu = File.read(File.join(dir, 'rtl', 'alu_16bit.v'))
    abort 'Lost ALU width during export' unless alu.include?('[15:0]')
  end

  Dir.mkdir(File.join(dir, 'tmp'))
  run.call('clean')
  abort 'Failed to clean component diagrams' if File.exist?(File.join(dir, 'diagrams/component'))
  abort 'Clean touched unrelated project files' unless Dir.exist?(File.join(dir, 'tmp'))
end

puts 'OK installed circt-cli'
