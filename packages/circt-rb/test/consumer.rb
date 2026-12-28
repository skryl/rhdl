# frozen_string_literal: true

require 'fileutils'
require 'rubygems'
require 'tmpdir'

module PackageConsumer
  CLEAN_ENV = {
    'BUNDLE_GEMFILE' => nil, 'RUBYOPT' => nil, 'RUBYLIB' => nil, 'RUBYGEMS_GEMDEPS' => nil,
    'CIRCT_WORKSPACE_ROOT' => nil, 'CIRCT_EXAMPLES_ROOT' => nil, 'RHDL_MINIMAL_RUNTIME' => nil
  }.freeze

  module_function

  # A third-party dependency may share its gem home with an older SDK or
  # optional boards. Copy just its installed payload, including native code.
  def copy_dependency(spec, home)
    path = File.join(home, 'specifications', File.basename(spec.loaded_from))
    FileUtils.cp(spec.loaded_from, path)
    copy = Gem::Specification.load(path) or raise "Cannot load #{path}"
    FileUtils.cp_r(spec.full_gem_path, copy.full_gem_path)
    return if spec.extensions.empty?

    FileUtils.mkdir_p(copy.extensions_dir)
    FileUtils.cp_r(spec.extension_dir, copy.extension_dir)
  end

  def with_home(dependencies)
    previous_home, previous_paths = Gem.dir, Gem.path
    Dir.mktmpdir('circt-install') do |home|
      Gem.ensure_gem_subdirectories(home)
      dependencies.each { |spec| copy_dependency(spec, home) unless spec.default_gem? }
      Gem.use_paths(home, [home])
      yield home, CLEAN_ENV.merge('GEM_HOME' => home, 'GEM_PATH' => home)
    end
  ensure
    Gem.use_paths(previous_home, previous_paths)
  end
end
