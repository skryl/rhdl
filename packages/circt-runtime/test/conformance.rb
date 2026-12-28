# frozen_string_literal: true

# Integration check for circt-workspace. The Rust example emits MLIR bytecode,
# the Ruby host lowers it, and the Rust session clocks the resulting plan.
require 'json'
require 'open3'
require 'tmpdir'
require 'circt/sim/rust'

def cargo(dir, *args)
  system('cargo', *args, '--locked', chdir: dir, exception: true)
  metadata, status = Open3.capture2('cargo', 'metadata', '--no-deps', '--locked', '--format-version', '1', chdir: dir)
  raise "cannot locate artifacts in #{dir}" unless status.success?

  File.join(JSON.parse(metadata).fetch('target_directory'), 'debug')
end

runtime = File.expand_path('..', __dir__)
examples = File.expand_path('../circt-rs-examples', runtime)
fixture = JSON.parse(File.read(File.join(runtime, '../circt-conformance/counter.json')))
raise 'unknown counter format' unless fixture.fetch('format') == 'circt.conformance.counter.v1'

backends = case ARGV
           when [] then %w[interpreter]
           when ['--all'] then %w[interpreter jit compiler]
           else abort 'usage: conformance.rb [--all]'
           end
bin = cargo(examples, 'build')
runner = cargo(runtime, 'build', '--example', 'check')
libs = cargo(runtime, 'build', *backends.flat_map { |name| ['-p', "circt-#{name}"] })
extension = RbConfig::CONFIG['EXEEXT']
prefix, suffix = case RbConfig::CONFIG['host_os']
                 when /darwin/ then %w[lib dylib]
                 when /mswin|mingw/ then ['', 'dll']
                 else %w[lib so]
                 end
emit = File.join(bin, "circt-rs-examples#{extension}")
check = File.join(runner, 'examples', "check#{extension}")
Dir.mktmpdir('circt-rust-') do |dir|
  bytecode = File.join(dir, 'module.mlirbc')
  cases = [{ 'bits' => 8, 'counts' => nil }] + fixture.fetch('cases')
  cases.each do |test_case|
    counts = test_case.fetch('counts')
    width = test_case.fetch('bits')
    system(emit, bytecode, width.to_s, counts ? 'counter' : 'register', exception: true)
    design = CIRCT.compile(File.binread(bytecode), frontend: :mlir)
    raise 'unexpected generated design' unless design.top_name == (counts ? 'Counter' : 'Reg8')

    backends.each do |backend|
      model = CIRCT::Backends.default.build(design, backend: backend.to_sym, cache: dir)
      library = File.join(libs, "#{prefix}ir_#{backend}.#{suffix}")
      flags = backend == 'compiler' ? ['--compile'] : []
      puts "Testing #{backend} with the #{width}-bit #{design.top_name}"
      system(check, *flags, library, model.path, model.model_id, *Array(counts).map(&:to_s), exception: true)
    end
  end
end
