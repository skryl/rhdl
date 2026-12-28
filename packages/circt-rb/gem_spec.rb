# frozen_string_literal: true

require_relative 'gems/circt-core/lib/circt/version'

module CirctGem
  def self.build(path, summary:, dependencies:, external: {}, native: nil)
    dir = File.dirname(path)
    Gem::Specification.new do |spec|
      spec.name = File.basename(path, '.gemspec')
      spec.version = CIRCT::VERSION
      spec.authors = ['Alex Skryl']
      spec.summary = summary
      spec.homepage = 'https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-rb'
      spec.license = 'MIT'
      spec.required_ruby_version = '>= 3.1'
      spec.metadata['source_code_uri'] = "#{spec.homepage}/gems/#{spec.name}"
      spec.metadata['documentation_uri'] = 'https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-docs/docs'
      spec.metadata['rubygems_mfa_required'] = 'true'
      spec.metadata['allowed_push_host'] = 'https://rubygems.org'
      spec.require_paths = ['lib']
      spec.files = %w[LICENSE README.md] + Dir.glob('lib/**/*.rb', base: dir)
      spec.files.concat(native_files(dir, native)) if native
      if File.directory?(File.join(dir, 'exe'))
        spec.bindir = 'exe'
        spec.executables = Dir.children(File.join(dir, 'exe')).sort
        spec.files.concat(spec.executables.map { |file| "exe/#{file}" })
      end
      dependencies.each { |name| spec.add_runtime_dependency name, "= #{spec.version}" }
      external.each { |name, version| spec.add_runtime_dependency name, version }
    end
  end

  # Source checkouts use links to sibling projects. Ship regular source files,
  # never those links, Cargo build trees or prebuilt libraries.
  def self.native_files(dir, family)
    native_dir = 'lib/rhdl/sim/native'
    case family
    when :host
      # A glob silently yields an empty gem if the sibling checkout or the
      # directory link is missing. Keep this list in sync with Host::SOURCES.
      %w[host.cpp divider.h rewrite.h arc_probes.h arc_presets.h initializers.h
         lower_processes.h resolve_signals.h].map do |file|
        path = "lib/rhdl/codegen/circt/native/#{file}"
        unless File.file?(File.join(dir, path))
          raise ArgumentError, "Missing #{path}. Check out circt-host beside circt-rb with Git symlinks enabled."
        end
        path
      end
    when :abi
      ["#{native_dir}/port_abi.h"]
    when :ir, :netlist
      unless File.file?(File.expand_path('../circt-runtime/ruby_sources.rb', __dir__))
        raise ArgumentError, 'Check out circt-runtime beside circt-rb with Git symlinks enabled.'
      end
      require_relative '../circt-runtime/ruby_sources'
      files = CirctRuntime::RubySources.files(File.join(dir, native_dir), family: family)
      files.map { |file| File.join(native_dir, file) }
    else
      raise ArgumentError, "Unknown native component #{family}"
    end
  end
end
