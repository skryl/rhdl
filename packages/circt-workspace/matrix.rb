# frozen_string_literal: true

# Run via packages:matrix, after check.rb installs the Ruby SDK into a
# temporary gem home. Exercise packaged clients, independent of workspace
# links or pre-existing npm, Cargo and model build directories.
require 'fileutils'
require 'tmpdir'

module FrontendMatrix
  ROOT = File.expand_path('..', __dir__)
  BACKENDS = %i[interpreter jit compiler arcilator verilator].freeze
  module_function

  def prepare_clients
    File.write('package.json', '{"private":true,"type":"module"}')
    system('npm', 'pack', '--offline', '--ignore-scripts', '--silent',
           File.join(ROOT, 'circt-js/core'), exception: true)
    system('npm', 'install', '--offline', '--ignore-scripts', '--no-audit', '--no-fund',
           File.expand_path(Dir.glob('circt-core-*.tgz').fetch(0)), exception: true)
    FileUtils.cp(File.join(ROOT, 'circt-js-examples/counter.mjs'), '.')
    File.write('emit.mjs', <<~JS)
      import { writeFile } from 'node:fs/promises'
      import { compileMLIR } from '@circt/core'
      import { counter } from './counter.mjs'
      await writeFile('js.mlirbc', await compileMLIR(counter(Number(process.argv[2]))))
    JS

    system('cargo', 'package', '--locked', '--offline', '--allow-dirty', '--no-verify',
           '--manifest-path', File.join(ROOT, 'circt-rs/Cargo.toml'), '--target-dir', 'build', exception: true)
    FileUtils.mkdir_p(%w[circt-rs circt-rs-examples])
    archive = Dir.glob('build/package/circt-*.crate').fetch(0)
    system('tar', 'xzf', archive, '--strip-components=1', '-C', 'circt-rs', exception: true)
    %w[Cargo.toml Cargo.lock src].each do |entry|
      FileUtils.cp_r(File.join(ROOT, 'circt-rs-examples', entry), 'circt-rs-examples')
    end
  end

  def designs(bits, component)
    system('node', 'emit.mjs', bits.to_s, exception: true)
    system('cargo', 'run', '--locked', '--offline', '--manifest-path', 'circt-rs-examples/Cargo.toml',
           '--', 'rs.mlirbc', bits.to_s, 'counter', exception: true)
    {
      rb: CIRCT.compile(component, frontend: :ruby, top: 'Counter'),
      js: CIRCT.compile(File.binread('js.mlirbc'), frontend: :mlir),
      rs: CIRCT.compile(File.binread('rs.mlirbc'), frontend: :mlir)
    }
  end

  def check
    prepare_clients
    cases = 0
    steps = 0
    CounterVectors.each do |bits, component, program, reference|
      designs(bits, component).each do |language, design|
        raise "Unexpected #{language} top" unless design.top_name == 'Counter'

        BACKENDS.each do |backend|
          label = "#{language} #{bits}-bit counter on #{backend}"
          puts "Checking #{label}"
          CIRCT::Session.open(design, backend: backend, cache: File.expand_path("models/#{language}")) do |sim|
            raise "Ruby mismatch for #{label}" unless CIRCT::Test.check(sim, program) == reference
          end
          cases += 1
          steps += program.length
        end
      end
    end
    raise 'Missing counter vectors' if steps.zero?

    puts "Verified #{cases} frontend and backend combinations across #{steps} pin vectors."
  end
end

$stdout.sync = true
version = ARGV.fetch(0) { abort 'Run bundle exec rake packages:matrix from the workspace.' }
gem 'circt', "= #{version}"
native = Gem.bin_path('circt-sim', 'circt-native', version)
system(RbConfig.ruby, native, 'build', 'rust', 'all', exception: true)
require 'circt'
require_relative '../circt-rb/test/counter_vectors'

Dir.mktmpdir('circt-matrix') { |dir| Dir.chdir(dir) { FrontendMatrix.check } }
