source 'https://rubygems.org'

gemspec

# Test exact SDK and example version contracts against local sources.
Dir.glob('packages/circt-rb{,-examples}/gems/*/*.gemspec', base: __dir__).sort.each do |path|
  gem File.basename(path, '.gemspec'), '= 0.1.0.pre.1', path: File.dirname(path)
end

# Validate artifacts against the neutral interchange schemas in CI.
gem 'json-schema', '~> 6.2', group: :test, require: false
