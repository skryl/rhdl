# frozen_string_literal: true

require 'spec_helper'
require 'open3'

RSpec.describe 'RHDL gem' do
  let(:root) { File.expand_path('../..', __dir__) }
  let(:gemspec) { Gem::Specification.load(File.join(root, 'rhdl.gemspec')) }

  it 'resolves every local path gem from within a board checkout with a frozen lockfile' do
    env = { 'BUNDLE_GEMFILE' => File.join(root, 'Gemfile'), 'BUNDLE_FROZEN' => 'true' }
    script = 'puts Gem.loaded_specs.keys.grep(/\Acirct(?:-|$)/).sort'
    output, status = Open3.capture2e(env, RbConfig.ruby, '-rbundler/setup', '-e', script,
                                   chdir: File.join(root, 'examples/gameboy'))
    expect(status).to be_success, output
    names = Dir.glob('packages/circt-rb{,-examples}/gems/*/*.gemspec', base: root)
    expect(output.lines.map(&:strip).grep(/\Acirct/)).to match_array(names.map { |file| File.basename(file, '.gemspec') })
  end

  it 'links to the packaged changelog on the default branch' do
    expect(gemspec.files).to include('CHANGELOG.md')
    expect(gemspec.metadata.fetch('changelog_uri')).to eq("#{gemspec.homepage}/blob/master/CHANGELOG.md")
  end

  it 'requires a Ruby with Array#intersect? for netlist clock detection' do
    expect(gemspec.required_ruby_version).not_to be_satisfied_by(Gem::Version.new('3.0.7'))
    expect(gemspec.required_ruby_version).to be_satisfied_by(Gem::Version.new(RUBY_VERSION))
  end

  it 'requires Fiddle with unsigned integer argument types for the simulator ABI' do
    fiddle = gemspec.runtime_dependencies.find { |dep| dep.name == 'fiddle' }
    expect(fiddle.requirement).not_to be_satisfied_by(Gem::Version.new('1.1.0'))
    expect(fiddle.requirement).to be_satisfied_by(Gem::Version.new('1.1.1'))
  end

  it 'packages the typed host, built-in adapters and independent frontend and backend examples' do
    host = RHDL::Codegen::CIRCT::Host
    sources = host::SOURCES.map { |path| path.delete_prefix("#{root}/") }
    expect(gemspec.files).to include(*sources, 'lib/rhdl/sim/native/port_abi.h',
                                     'lib/rhdl/sim/native/ir/common/runtime_plan.rs',
                                     'examples/frontends/adder.mjs', 'examples/backends/truth_table.rb')
  end

  it 'ships a lockfile beside each native crate and no orphaned locks' do
    manifests = gemspec.files.grep(%r{/Cargo\.toml\z})
    expect(manifests).to include('examples/mos6502/utilities/simulators/isa_simulator_native/Cargo.toml')
    expect(gemspec.files.grep(%r{/Cargo\.lock\z})).to match_array(
      manifests.map { |path| path.sub(/\.toml\z/, '.lock') }
    )
  end

  it 'keeps the checkout gem local and excludes ROMs, disks and firmware images' do
    expect(gemspec.metadata.fetch('allowed_push_host')).to eq('https://local.invalid')
    expect(gemspec.files.grep(%r{/software/|\.(?:gb|bin|rom|img|dsk|cpio|dtb|elf)\z}i)).to be_empty
  end

  it 'includes the library and example assets without vendoring submodules or generated builds' do
    files = gemspec.files
    expect(files).to include('exe/rhdl', 'lib/rhdl.rb', 'examples/gameboy/bin/gameboy',
                             'examples/sparc64/firmware/dual_core_sum_squares.s')
    expect(files.grep(%r{\Aexamples/[^/]+/(?:reference|software/linux)/})).to be_empty
    expect(files.grep(%r{/target/})).to be_empty
  end
end
