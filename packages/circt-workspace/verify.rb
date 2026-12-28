# frozen_string_literal: true

# Verify either a single Git checkout or a workspace pinned with gitlinks.
# The optional snapshot only reads local commits. It never clones or fetches.
require 'open3'
require 'tmpdir'
require 'yaml'
require_relative 'projects'

module Workspace
  # A partial clone may otherwise contact its promisor remote even during
  # read-only Git operations. The protocol limit also covers older Git.
  OFFLINE = { 'GIT_NO_LAZY_FETCH' => '1', 'GIT_ALLOW_PROTOCOL' => '' }.freeze
  module_function

  def git(dir, *args)
    out, err, status = Open3.capture3(OFFLINE, 'git', '-C', dir, *args)
    raise "#{dir}: git #{args.join(' ')} failed: #{err.strip}" unless status.success?

    out.chomp
  end

  def tree(repo, ref, recursive: false)
    git(repo, 'ls-tree', recursive ? '-rtz' : '-z', ref).split("\0").to_h do |entry|
      metadata, path = entry.split("\t", 2)
      mode, _, sha = metadata.split
      [path, [mode, sha]]
    end
  end

  def pinned_source(repo, name, pin)
    dir = File.join(ROOT, name)
    key = "submodule.packages/#{name}"
    config = %w[path url].map { |field| git(repo, 'config', '-f', '.gitmodules', '--get', "#{key}.#{field}") }
    unless config == ["packages/#{name}", "https://github.com/circtio/#{name}.git"]
      raise "#{name} has an unexpected path or URL"
    end

    # Otherwise git -C can walk back up to the parent checkout.
    unless File.exist?(File.join(dir, '.git'))
      raise "#{name} is not initialized. Run git submodule update --init -- packages"
    end

    actual = git(dir, 'rev-parse', 'HEAD')
    raise "#{name} is at #{actual}, expected #{pin}" unless actual == pin

    [dir, actual]
  end

  def sources
    components = projects - ['circt-workspace']
    repo = File.dirname(ROOT)
    entries = tree(repo, 'HEAD:packages')
    pins = entries.select { |_, (mode, _)| mode == '160000' }
    unless pins.empty? || pins.keys.sort == components.sort
      raise 'Workspace gitlinks and projects.json differ. Check that all components are pinned together.'
    end

    components.to_h do |name|
      if pins.empty?
        mode, sha = entries[name]
        raise "#{name} is not a tracked project directory" unless mode == '040000'
        raise "#{name} is a nested repository without a pin" if File.exist?(File.join(ROOT, name, '.git'))

        [name, [repo, sha]]
      else
        [name, pinned_source(repo, name, pins.fetch(name).last)]
      end
    end
  end

  # An ignored alias or a path that leaves packages/ can work in a developer
  # checkout but break when the project is extracted into a new directory.
  def check_link(name, link, trees)
    label = File.join(name, link)
    path = File.join(ROOT, label)
    unless File.symlink?(path) && !File.readlink(path).start_with?('/')
      raise "#{label} is not a relative symlink"
    end

    allowed = [name] + REQUIREMENTS.fetch(name) + PROJECTS.fetch(name).fetch('optional', [])
    parts = File.dirname(label).split('/')
    File.readlink(path).split('/').each do |part|
      case part
      when '.', '' then next
      when '..'
        raise "#{label} points outside packages" if parts.empty?

        parts.pop
      else
        parts << part
        sibling = parts.first
        raise "#{label} uses undeclared sibling #{sibling}" unless allowed.include?(sibling)
        if parts.length > 1 && !trees.fetch(sibling).key?(parts.drop(1).join('/'))
          raise "#{label} points to an untracked file"
        end
      end
    end
    raise "#{label} is a broken symlink" unless File.exist?(path)
    raise "#{label} points outside packages" if parts.empty? || !File.realpath(path).start_with?("#{ROOT}/")
  end

  # Never use an edited dependency list or link to select the contents of
  # a committed snapshot. Unrelated edits and local builds can stay in place.
  def check_committed(dir, *paths)
    changed = git(dir, 'diff', '--name-only', 'HEAD', '--', *paths)
    raise "Cannot snapshot uncommitted project metadata: #{changed}" unless changed.empty?
  end

  def check_workflows(name, paths)
    raise "#{name} has no standalone workflow" if paths.empty?

    allowed = order(REQUIREMENTS, [name])
    paths.each do |file|
      jobs = YAML.safe_load_file(File.join(ROOT, name, file)).fetch('jobs')
      jobs.each_value do |job|
        job.fetch('steps', []).each do |step|
          repo = step.dig('with', 'repository')
          next unless repo&.start_with?('circtio/')

          raise "#{name} checks out undeclared #{repo}" unless allowed.include?(repo.delete_prefix('circtio/'))
        end
      end
    end
  end

  def verify(snapshot: false)
    check_committed(File.dirname(ROOT), '.gitmodules', 'packages/circt-workspace/projects.json') if snapshot
    repos = sources
    trees = repos.transform_values { |repo, ref| tree(repo, ref, recursive: true) }
    trees.each do |name, files|
      %w[LICENSE README.md].each do |path|
        unless files.dig(path, 0)&.start_with?('100') && File.size?(File.join(ROOT, name, path))
          raise "#{name} is missing #{path}"
        end
      end
      links = files.keys.select { |path| files[path].first == '120000' }
      check_committed(File.join(ROOT, name), '.github/workflows', *links) if snapshot
      links.each { |link| check_link(name, link, trees) }
      check_workflows(name, files.keys.grep(%r{\A\.github/workflows/[^/]+\.ya?ml\z}))
    end
    repos
  end

  def snapshot(repos, project, destination)
    raise "Unknown component #{project}" unless repos.key?(project)

    # Stage beside the destination so a failed archive leaves no partial
    # snapshot. mkdir refuses existing directories, including empty ones.
    Dir.mktmpdir('circt-export', File.dirname(File.expand_path(destination))) do |stage|
      order(REQUIREMENTS, [project]).each do |name|
        repo, ref = repos.fetch(name)
        archive = [OFFLINE, 'git', '-C', repo, 'archive', '--format=tar', "--prefix=#{name}/", ref]
        extract = ['tar', '-xf', '-', '-C', stage]
        unless Open3.pipeline(archive, extract).all?(&:success?)
          raise "Cannot extract #{name}. Check that the checkout contains all Git objects."
        end
      end
      Dir.mkdir(destination)
      Dir.each_child(stage) { |name| File.rename(File.join(stage, name), File.join(destination, name)) }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  unless ARGV.empty? || (ARGV.size == 3 && ARGV.first == '--snapshot')
    abort 'Usage: verify.rb [--snapshot PROJECT NEW_DIRECTORY]'
  end

  begin
    repos = Workspace.verify(snapshot: ARGV.any?)
    puts "Verified #{repos.size} components in the CIRCT workspace."
    Workspace.snapshot(repos, *ARGV.drop(1)) if ARGV.any?
  rescue TSort::Cyclic => e
    abort "Dependency cycle in projects.json (#{e.message})"
  rescue RuntimeError, SystemCallError, KeyError => e
    abort e.message
  end
end
