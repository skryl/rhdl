# frozen_string_literal: true

require 'json'

module Workspace
  ROOT = File.expand_path('..', __dir__)
  MAP = JSON.parse(File.read(File.join(__dir__, 'projects.json')))
  PROJECTS = MAP.fetch('projects')
  REQUIREMENTS = PROJECTS.transform_values { |project| project.fetch('requires') }
  module_function

  # When given a single root, visit only that project and its build dependencies.
  def order(graph, roots = graph.keys)
    # The verifier runs before bundle install. Ruby 4.1 moved tsort out of
    # the default libraries, so keep this small graph walk self-contained.
    result = []
    states = {}
    visit = lambda do |name|
      next if states[name] == :done
      raise "Dependency cycle involving #{name}" if states[name] == :visiting

      states[name] = :visiting
      graph.fetch(name).each(&visit)
      states[name] = :done
      result << name
    end
    roots.each(&visit)
    result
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
