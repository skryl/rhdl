# frozen_string_literal: true

# Run from a checkout before packaging the Ruby bindings. The released Cargo
# workspace has no dependency on the parent repository or on Ruby.
require 'digest'
require 'json'
require 'open3'
require_relative '../ruby_sources'

runtime = File.expand_path('..', __dir__)
root = File.expand_path('../..', runtime)
native = File.join(root, 'lib/rhdl/sim/native')
sources = CirctRuntime::RubySources
all = sources.files(native)
raise 'the Rust and gates bindings must be separable' unless
  all == (sources.files(native, family: :ir) + sources.files(native, family: :netlist)).sort
raise 'unexpected Cargo manifests' unless all.count { |f| f.end_with?('/Cargo.toml') } == 6
raise 'unexpected generated files' if all.any? { |f| f.include?('/target/') || f.include?('/lib/') }
all.each do |name|
  source = File.join(native, name)
  raise "packaging a link instead of a regular file: #{name}" if File.symlink?(source)
  raise "different sources for #{name}" unless File.identical?(source, File.join(runtime, name))
end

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

output, status = Open3.capture2('cargo', 'metadata', '--no-deps', '--locked', '--format-version', '1', chdir: runtime)
raise 'cannot read the runtime workspace' unless status.success?

expected = %w[circt-runtime circt-plan circt-trace circt-interpreter circt-jit circt-compiler circt-gates circt-ffi circt-wasm]
names = JSON.parse(output).fetch('packages').map { |entry| entry.fetch('name') }
raise "unexpected packages: #{names.inspect}" unless names.sort == expected.sort

puts "Verified #{names.size} workspace packages, #{all.size} native sources and #{inputs.size} web inputs."
