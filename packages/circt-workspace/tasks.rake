# frozen_string_literal: true

namespace :packages do
  def check_packages(*args)
    # Preserve locations of third-party dependencies installed by Bundler,
    # without letting its monorepo path gems leak into the isolated install.
    paths = Gem.path.dup
    %w[fiddle syntax_tree].each do |name|
      paths << Gem::Specification.find_by_name(name).base_dir
    end
    env = { 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil, 'GEM_PATH' => paths.uniq.join(File::PATH_SEPARATOR),
            'RUBYLIB' => RbConfig::CONFIG.values_at('rubylibdir', 'archdir').join(File::PATH_SEPARATOR) }
    sh env, RbConfig.ruby, File.join(__dir__, 'check.rb'), *args
  end

  desc 'Verify the project graph, Git checkouts and documentation links offline'
  task :verify do
    ruby File.join(__dir__, 'verify.rb')
    ruby File.expand_path('../circt-docs/test/links.rb', __dir__), File.expand_path('../..', __dir__)
  end

  desc 'Build and load each SDK and example gem outside the source tree'
  task :check do
    check_packages
  end

  desc 'Also build the installed interpreters and replay conformance vectors'
  task :native do
    check_packages('--native')
  end

  desc 'Compare packaged Ruby, JavaScript and Rust counters on all five session backends'
  task :matrix do
    check_packages('--matrix')
  end

  desc 'Validate the serialized artifacts from a live CIRCT compile'
  task :contracts do
    ruby File.expand_path('../circt-contracts/test/artifacts.rb', __dir__)
  end
end
