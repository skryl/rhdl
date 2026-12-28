# frozen_string_literal: true

# Run with plain Ruby from either Ruby repository after bundle install. Resolve
# the local graph with Bundler, then exercise RubyGems with no source load paths.
require 'bundler'
require 'fileutils'
require 'rubygems/installer'
require 'rubygems/package'
require 'tmpdir'
require_relative 'consumer'

sdk = File.expand_path('..', __dir__)
root = Bundler.root.to_s
tests = root == sdk ? %w[entrypoints.rb cli_installed.rb] : %w[installed.rb]
projects = [sdk, root].uniq
packages, external = Bundler.load.specs.partition { |spec| spec.name.match?(/\Acirct(?:-|$)/) }
expected = projects.flat_map { |project| Dir[File.join(project, 'gems/*/*.gemspec')] }
abort 'Gemfile must resolve every local gem' unless packages.map(&:loaded_from).sort == expected.sort

PackageConsumer.with_home(external.reject { |spec| spec.name == 'bundler' }) do |home, env|
  # Bundler provides specifications in dependency order. Install only the
  # strict builds so omissions in the payload fail outside the checkout.
  packages.each do |spec|
    source = File.dirname(spec.loaded_from)
    file = File.join(home, spec.file_name)
    # Materialize linked sources and restore Git file modes in a temporary
    # tree. A private checkout umask otherwise fails RubyGems' strict check.
    Dir.mktmpdir(spec.name) do |stage|
      spec.files.each do |entry|
        from = File.join(source, entry)
        to = File.join(stage, entry)
        FileUtils.mkdir_p(File.dirname(to))
        FileUtils.install(from, to, mode: File.executable?(from) ? 0o755 : 0o644)
      end
      Dir.chdir(stage) { Gem::Package.build(spec, false, true, file) }
    end
    installed = Gem::Installer.at(file, install_dir: home).install
    spec.files.each do |entry|
      dest = File.join(installed.full_gem_path, entry)
      next if !File.symlink?(dest) && FileUtils.compare_file(File.join(source, entry), dest)

      abort "Missing or changed payload in #{spec.full_name}: #{entry}"
    end
  end

  Dir.mktmpdir('circt-consumer') do |dir|
    tests.each do |test|
      system(env, RbConfig.ruby, File.join(root, 'test', test), chdir: dir, exception: true)
    end
  end
end
