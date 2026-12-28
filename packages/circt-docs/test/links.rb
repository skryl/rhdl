# frozen_string_literal: true

# Check links offline, including other repositories when a workspace is given.
require 'pathname'
require 'uri'

DOCS = Pathname.new(__dir__).parent.realpath
WORKSPACE = Pathname.new(ARGV.fetch(0)).realpath if ARGV.any?
BRANCH = %r{\Ahttps://github\.com/skryl/rhdl/(?:blob|tree)/codex/circt-reorg(?:/(.*))?\z}
ORG = %r{\Ahttps://github\.com/circtio/([^/]+)(?:/(?:blob|tree)/main(?:/(.*))?)?\z}

def prose(path)
  fenced = false
  path.each_line(encoding: 'UTF-8').with_index(1) do |line, number|
    if line.match?(/^\s*(?:```|~~~)/)
      fenced = !fenced
    elsif !fenced
      yield line, number
    end
  end
end

def headings(path)
  ids = []
  prose(path) do |line, _|
    next unless line.start_with?('#')

    id = line.downcase.strip.gsub(/[^\p{L}\p{N}_ -]/, '').strip.tr(' ', '-')
    suffix = 0
    suffix += 1 while ids.include?(suffix.zero? ? id : "#{id}-#{suffix}")
    ids << (suffix.zero? ? id : "#{id}-#{suffix}")
  end
  ids
end

def resolve(path, url)
  return path if url.empty?

  if defined?(WORKSPACE)
    if (match = BRANCH.match(url))
      return WORKSPACE.join(match[1] || 'README.md')
    elsif (match = ORG.match(url))
      project, file = match.captures
      root = project == 'circt-workspace' ? WORKSPACE : WORKSPACE.join('packages', project)
      return root.join(file || 'README.md')
    end
  end
  return if url.match?(%r{\A(?:[a-z]+:|//)})

  path.dirname.join(url).cleanpath
end

guides = DOCS.glob('{*.md,docs/**/*.md}')
if defined?(WORKSPACE)
  patterns = %w[
    README.md AGENTS.md CHANGELOG.md diagrams/README.md
    examples/*/README.md examples/*/software/README.md examples/*/software/linux_patches/README.md
    packages/*/README.md packages/*/gems/*/README.md packages/circt-js/*/README.md docs/*.md
  ]
  guides.concat(patterns.flat_map { |pattern| WORKSPACE.glob(pattern) })
end
# The root docs link and packages/circt-docs/docs name the same guides.
guides = guides.map(&:realpath).uniq

anchors = Hash.new { |cache, path| cache[path] = headings(path) }
errors = []
count = 0
guides.each do |path|
  prose(path) do |line, number|
    line.scan(/\]\(([^)\s]+)\)/).flatten.each do |link|
      target, fragment = URI::DEFAULT_PARSER.unescape(link).split('#', 2)
      file = resolve(path, target)
      next unless file

      count += 1
      file = file.join('README.md') if file.directory? && fragment
      # GitHub cannot follow links through directory symlinks in the tree.
      if file.exist? && file.dirname.realpath != file.dirname
        errors << "#{path}:#{number} link through a directory symlink #{link} (use #{file.realpath})"
        next
      end
      valid = file.exist? && (!fragment || (file.extname == '.md' && anchors[file].include?(fragment)))
      errors << "#{path}:#{number} broken link #{link}" unless valid
    end
  end
end
abort errors.join("\n") unless errors.empty?
puts "Verified #{count} links across #{guides.size} guides."
