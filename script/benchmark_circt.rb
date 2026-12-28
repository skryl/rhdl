# frozen_string_literal: true

# Run this script from either checkout with the checkout's own bundle.
# Give each invocation an empty TMPDIR to isolate compiled libraries.
# See docs/performance.md for the paired, CPU-pinned comparison.
require 'benchmark'
require 'json'
require 'tmpdir'
$LOAD_PATH.unshift(File.expand_path('lib', Dir.pwd))
require 'rhdl'
require 'rhdl/codegen'
require 'rhdl/sim/native/ir/simulator'

module CIRCTBenchmark
  IR = RHDL::Sim::Native::IR
  module_function

  def component(name)
    case name
    when 'counter'
      require 'rhdl/hdl/sequential/counter'
      RHDL::HDL::Counter
    when 'cpu8'
      require File.expand_path('examples/8bit/hdl/cpu/cpu', Dir.pwd)
      RHDL::HDL::CPU::CPU
    when 'mos6502'
      require File.expand_path('examples/mos6502/hdl/cpu', Dir.pwd)
      RHDL::Examples::MOS6502::CPU
    else
      abort 'Usage: bundle exec ruby script/benchmark_circt.rb counter|cpu8|mos6502'
    end
  end

  def export(klass, cache)
    if IR.respond_to?(:compiled_plan)
      design = klass.to_circt_design
      [design.mlir, IR.compiled_plan(design, backend: :compiler, cache: cache).bytes]
    else
      [klass.to_mlir_hierarchy, IR.sim_json(klass.to_flat_circt_nodes, backend: :compiler)]
    end
  end

  def median(count)
    Array.new(count) { 1000 * Benchmark.realtime { yield } }.sort.fetch(count / 2).round(3)
  end

  def run(name)
    klass = component(name)
    results = { design: name, format: IR.respond_to?(:compiled_plan) ? 'rhdp' : 'json' }
    Dir.mktmpdir('models-') do |cache|
      output = sim = nil
      results[:cold_ms] = median(1) { output = export(klass, cache) }
      results[:warm_ms] = median(5) do
        raise 'Non-deterministic export' unless output == export(klass, cache)
      end
      results[:mlir_bytes], results[:input_bytes] = output.map(&:bytesize)
      results[:first_load_ms] = median(1) { sim = IR::Simulator.new(output.last, backend: :compiler) }
      raise 'Compiler unavailable' unless sim.compiled?

      results[:cached_load_ms] = median(3) do
        copy = IR::Simulator.new(output.last, backend: :compiler)
        copy.close
      end
      results[:ticks_ms] = median(5) do
        sim.reset
        sim.run_ticks(100_000)
      end
      if File.readable?('/proc/self/status')
        results[:peak_mib] = (File.read('/proc/self/status')[/^VmHWM:\s+(\d+)/, 1].to_i / 1024.0).round(2)
      end
    ensure
      sim&.close
    end
    puts JSON.generate(results)
  end
end

CIRCTBenchmark.run(ARGV.first) if $PROGRAM_NAME == __FILE__
