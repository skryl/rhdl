# frozen_string_literal: true

# Run outside Bundler so package installation and require resolution exercise
# RubyGems, including on CI hosts which use bundle config path.
require 'fileutils'
require 'json'
require 'rubygems/package'
require 'rubygems/installer'
require 'rubygems/user_interaction'
require 'stringio'
require 'tmpdir'
require 'tsort'

module Workspace
  ROOT = File.expand_path('..', __dir__)
  MAP = JSON.parse(File.read(File.join(__dir__, 'projects.json')))
  PROJECTS = MAP.fetch('projects')
  VERSION = Gem::Version.new('0.1.0.pre.1')
  module_function

  def order(graph)
    TSort.tsort(graph.method(:each_key), ->(key, &block) { graph.fetch(key).each(&block) })
  end

  def projects
    raise 'Unknown workspace map' unless MAP.fetch('schema') == 1
    directories = Dir.glob('circt-*', base: ROOT).sort
    raise "Update projects.json for #{directories}" unless directories == PROJECTS.keys.sort

    order(PROJECTS.transform_values { |project| project.fetch('requires') })
  end

  def specifications
    paths = projects.filter_map do |project|
      next unless PROJECTS.fetch(project).fetch('kind') == 'gems'

      File.join(ROOT, project, 'gems/*/*.gemspec')
    end
    owners = {}
    packages = {}
    Dir.glob(paths).sort.each do |path|
      spec = Gem::Specification.load(path) or raise "Cannot load #{path}"
      raise "Duplicate package #{spec.name}" if packages.key?(spec.name)
      raise "Inconsistent version #{spec.full_name}" unless spec.version == VERSION
      raise "Name mismatch at #{path}" unless File.basename(File.dirname(path)) == spec.name

      spec.files.each do |file|
        absolute = File.join(File.dirname(path), file)
        unless File.file?(absolute) && !File.symlink?(absolute) && File.realpath(absolute).start_with?("#{ROOT}/")
          raise "Invalid package source #{absolute}"
        end
        next if %w[README.md LICENSE].include?(file)

        raise "Duplicate owners for #{file}: #{owners.fetch(file)}, #{spec.name}" if owners.key?(file)
        raise "Generated file in #{spec.name}: #{file}" if file.match?(%r{(?:/target/|\.(?:so|dylib|wasm|gem|gb)$)})

        owners[file] = spec.name
      end
      packages[spec.name] = spec
    end
    graph = packages.transform_values do |spec|
      spec.runtime_dependencies.filter_map do |dep|
        next unless dep.name.match?(/\Acirct(?:-|$)/)
        raise "Unpinned SDK dependency #{spec.name}: #{dep}" unless dep.requirement == Gem::Requirement.new("= #{VERSION}")

        dep.name
      end
    end
    order(graph).map { |name| packages.fetch(name) }
  end

  def install(home, specs)
    ui = Gem::StreamUI.new($stdin, StringIO.new, $stderr)
    Gem::DefaultUserInteraction.use_ui(ui) do
      specs.each do |spec|
        file = File.join(home, spec.file_name)
        # Materialize only declared inputs with checkout modes. A private
        # umask should not make README.md fail a strict build.
        Dir.mktmpdir(spec.name) do |dir|
          spec.files.each do |entry|
            source = File.join(File.dirname(spec.loaded_from), entry)
            destination = File.join(dir, entry)
            FileUtils.mkdir_p(File.dirname(destination))
            FileUtils.install(source, destination, mode: File.executable?(source) ? 0o755 : 0o644)
          end
          Dir.chdir(dir) { Gem::Package.build(spec, false, true, file) }
        end
        Gem::Installer.at(file, install_dir: home, wrappers: true).install
      end
    end
  end

  def check(native: false, matrix: false)
    sdk, examples = specifications.partition { |spec| spec.loaded_from.start_with?(File.join(ROOT, 'circt-rb/')) }
    Dir.mktmpdir('circt-install') do |home|
      Gem.use_paths(home, [home, *Gem.path])
      environment = {
        'GEM_HOME' => home, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR),
        'BUNDLE_GEMFILE' => nil, 'RUBYOPT' => nil,
        'RUBYLIB' => RbConfig::CONFIG.values_at('rubylibdir', 'archdir').join(File::PATH_SEPARATOR)
      }
      Dir.mktmpdir('circt-consumer') do |dir|
        run = lambda do |test, *args|
          system(environment, RbConfig.ruby, File.join(ROOT, test), *args, chdir: dir, exception: true)
        end
        install(home, sdk)
        run.call('circt-rb/test/entrypoints.rb')
        run.call('circt-rb/test/cli_installed.rb', *(native ? ['--compile'] : []))
        if native
          run.call('circt-rb/test/native_installed.rb')
          run.call('circt-rb/test/conformance.rb')
          run.call('circt-rb/test/compiler_installed.rb')
        end
        run.call('circt-workspace/matrix.rb', VERSION.to_s) if matrix

        install(home, examples)
        run.call('circt-rb-examples/test/installed.rb')
      end
      puts "Verified #{sdk.size} SDK and #{examples.size} example gems in the #{PROJECTS.size}-project workspace."
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort 'Usage: check.rb [--native | --matrix]' unless [[], ['--native'], ['--matrix']].include?(ARGV)
  Workspace.check(native: ARGV.include?('--native'), matrix: ARGV.include?('--matrix'))
end
