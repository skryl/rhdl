# frozen_string_literal: true

require 'json'
require 'tsort'

module Workspace
  ROOT = File.expand_path('..', __dir__)
  MAP = JSON.parse(File.read(File.join(__dir__, 'projects.json')))
  PROJECTS = MAP.fetch('projects')
  REQUIREMENTS = PROJECTS.transform_values { |project| project.fetch('requires') }
  module_function

  # When given a single root, visit only that project and its build dependencies.
  def order(graph, roots = graph.keys)
    TSort.tsort(roots.method(:each), ->(key, &block) { graph.fetch(key).each(&block) })
  end

  def projects
    raise 'Unknown workspace map' unless MAP.fetch('schema') == 1
    directories = Dir.glob('circt-*', base: ROOT).sort
    raise "Update projects.json for #{directories}" unless directories == PROJECTS.keys.sort

    PROJECTS.each do |name, project|
      siblings = project.fetch('requires') + project.fetch('optional', [])
      invalid = siblings - (PROJECTS.keys - [name, 'circt-workspace'])
      raise "#{name} has invalid dependencies: #{invalid.join(', ')}" unless invalid.empty?
    end
    order(REQUIREMENTS)
  end
end
