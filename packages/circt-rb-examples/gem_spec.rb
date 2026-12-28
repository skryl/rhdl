# frozen_string_literal: true

module CirctExamplesGem
  VERSION = '0.1.0.pre.1'

  def self.build(path, summary:, dependencies:)
    dir = File.dirname(path)
    Gem::Specification.new do |spec|
      spec.name = File.basename(path, '.gemspec')
      spec.version = VERSION
      spec.authors = ['Alex Skryl']
      spec.summary = summary
      spec.homepage = 'https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-rb-examples'
      spec.license = 'MIT'
      spec.required_ruby_version = '>= 3.1'
      spec.metadata['source_code_uri'] = "#{spec.homepage}/gems/#{spec.name}"
      spec.metadata['documentation_uri'] = 'https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-docs/docs'
      spec.metadata['rubygems_mfa_required'] = 'true'
      spec.metadata['allowed_push_host'] = 'https://rubygems.org'
      spec.require_paths = ['lib']

      # Only ship the implementation. Reference RTL, ROMs, local builds and
      # development utilities belong in a separate workspace.
      spec.files = %w[LICENSE README.md] + Dir.glob('lib/circt/**/*.rb', base: dir)
      dependencies.each { |name| spec.add_runtime_dependency name, "= #{VERSION}" }
    end
  end
end
