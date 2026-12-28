# frozen_string_literal: true

require_relative "lib/rhdl/version"
require_relative "packages/circt-runtime/ruby_sources"

Gem::Specification.new do |spec|
  spec.name          = "rhdl"
  spec.version       = RHDL::VERSION
  spec.authors       = ["Alex Skryl"]
  spec.email         = ["rut216@gmail.com"]

  spec.summary       = "Ruby Hardware Description Language - A Ruby DSL for hardware design"
  spec.description   = <<~DESC
    RHDL (Ruby Hardware Description Language) is a Domain Specific Language for designing
    hardware using Ruby's syntax. It provides gate-level HDL simulation with signal propagation,
    MOS 6502 and custom 8-bit CPU implementations, HDL export to Verilog, interactive terminal
    GUI for debugging, and diagram generation (SVG, PNG, DOT formats).
  DESC
  spec.homepage      = "https://github.com/skryl/rhdl"
  spec.license       = "MIT"
  spec.required_ruby_version = ">= 3.1.0"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/master/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  # This unregistered compatibility project is for the checkout only. RubyGems
  # already has an unrelated rhdl gem. Releases use packages/circt-rb instead.
  spec.metadata['allowed_push_host'] = 'https://local.invalid'

  # Use an explicit source list, including in source archives without Git.
  # Never walk board ROMs, OS images, reference submodules or build trees.
  spec.files = Dir.glob(%w[
    LICENSE README.md CHANGELOG.md docs/*.md exe/rhdl
    lib/**/*.rb lib/rhdl/sim/native/port_abi.h
    examples/*/bin/* examples/*/firmware/*.s
    examples/frontends/*.mjs examples/backends/*.rb
    examples/*/utilities/{,*/}*.{rb,h,hpp}
    examples/mos6502/utilities/simulators/isa_simulator_native/{Cargo.toml,Cargo.lock,build.rs,src/*.rs}
  ], base: __dir__).select { |file| File.file?(File.join(__dir__, file)) }

  # Retain the checkout compatibility gem for existing local workflows. Expand
  # only package payloads, including source files under native directory links.
  native_dir = 'lib/rhdl/sim/native'
  spec.files += CirctRuntime::RubySources.files(File.join(__dir__, native_dir)).map do |source|
    File.join(native_dir, source)
  end
  Dir.glob('packages/circt-rb{,-examples}/gems/*/*.gemspec', base: __dir__).each do |file|
    package = Gem::Specification.load(File.join(__dir__, file))
    spec.files += package.files.map { |entry| File.join(File.dirname(file), entry) }
  end
  spec.files = spec.files.uniq.sort

  spec.bindir = "exe"
  spec.executables = ["rhdl"]
  spec.require_paths = ["lib"]

  # Runtime dependencies
  spec.add_dependency "base64"
  spec.add_dependency "fiddle", ">= 1.1.1"
  spec.add_dependency "syntax_tree"
  spec.add_dependency "tsort", "~> 0.1"

  # Development dependencies (for those developing the gem itself)
  spec.add_development_dependency "benchmark"
  spec.add_development_dependency "benchmark-ips", "~> 2.12"
  spec.add_development_dependency "irb"
  spec.add_development_dependency "parallel_tests", "~> 4.0"
  spec.add_development_dependency "pry"
  spec.add_development_dependency "rake", "~> 13.0"
  spec.add_development_dependency "rubocop"
  spec.add_development_dependency "rspec", "~> 3.12"
  spec.add_development_dependency "stackprof"
  spec.add_development_dependency "webrick"
end
