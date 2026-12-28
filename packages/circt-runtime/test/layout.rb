# frozen_string_literal: true

# Standalone CI checks the crate and source inventory. The default mode
# also requires the compatibility links and browser stamp in circt-workspace.
require 'digest'
require 'json'
require 'open3'
require_relative '../ruby_sources'

def cargo_metadata(dir)
  output, status = Open3.capture2(
    { 'CARGO_TARGET_DIR' => nil, 'CARGO_BUILD_TARGET_DIR' => nil },
    'cargo', 'metadata', '--offline', '--no-deps', '--locked', '--format-version', '1', chdir: dir
  )
  raise "cannot read Cargo workspace in #{dir}" unless status.success?

  JSON.parse(output)
end

standalone = ARGV == ['--standalone']
abort 'Usage: ruby test/layout.rb [--standalone]' unless standalone || ARGV.empty?

runtime = File.expand_path('..', __dir__)
root = File.expand_path('../..', runtime)
native = standalone ? runtime : File.join(root, 'lib/rhdl/sim/native')
sources = CirctRuntime::RubySources
all = sources.files(native)
raise 'the Rust and gates bindings must be separable' unless
  all == (sources.files(native, family: :ir) + sources.files(native, family: :netlist)).sort
manifests = all.select { |f| f.end_with?('/Cargo.toml') }
raise 'unexpected Cargo manifests' unless manifests.size == 6
raise 'unexpected generated files' if all.any? { |f| f.include?('/target/') || f.include?('/lib/') }
all.each do |name|
  source = File.join(native, name)
  raise "packaging a link instead of a regular file: #{name}" if File.symlink?(source)
  raise "different sources for #{name}" unless File.identical?(source, File.join(runtime, name))
end

# The six pre-existing build commands must still use their own lockfiles
# and target/release directories, even from a compatibility link.
manifests.each do |manifest|
  relative = File.dirname(manifest)
  dir = File.join(native, relative)
  raise "missing lockfile for #{relative}" unless all.include?(File.join(relative, 'Cargo.lock'))

  metadata = cargo_metadata(dir)
  raise "unexpected workspace for #{relative}" unless File.identical?(metadata.fetch('workspace_root'), dir)
  raise "unexpected crate name for #{relative}" unless
    metadata.fetch('packages').map { |package| package.fetch('name') } == [File.basename(dir)]

  target = metadata.fetch('target_directory')
  raise "unexpected build path for #{relative}" unless
    File.basename(target) == 'target' && File.identical?(File.dirname(target), dir)
end

packages = cargo_metadata(runtime).fetch('packages')
packages.each do |package|
  package.fetch('targets').each do |target|
    source = File.realpath(target.fetch('src_path'))
    raise "target outside the runtime workspace: #{source}" unless source.start_with?(File.realpath(runtime) + '/')
  end
end
expected = %w[circt-runtime circt-plan circt-trace circt-interpreter circt-jit circt-compiler circt-gates circt-ffi circt-wasm]
names = packages.map { |entry| entry.fetch('name') }
raise "unexpected packages: #{names.inspect}" unless names.sort == expected.sort

puts "Verified #{names.size} workspace packages, #{manifests.size} legacy crates and #{all.size} native sources."
exit if standalone

# The web stamp validates the source bytes, including the AOT build script,
# without having to recompile any WASM for a filesystem-only move.
stamp = JSON.parse(File.read(File.join(root, 'web/assets/pkg/.web_build_stamp')))
inputs = stamp.fetch('inputs').select { |path, _| path.start_with?('common/', 'gameboy_wasm/', 'ir_compiler/', 'ir_interpreter/') }
packaged = sources.files(native, family: :ir).filter_map do |f|
  next if f.include?('/.cargo/') || f.start_with?('ir/ir_jit/')

  f.delete_prefix('ir/')
end
raise 'WASM source inventory differs from the packaged files' unless packaged == inputs.keys.sort
inputs.each do |path, digest|
  raise "WASM input changed: #{path}" unless Digest::SHA256.file(File.join(native, 'ir', path)).hexdigest == digest
end
puts "Verified #{inputs.size} web inputs."
