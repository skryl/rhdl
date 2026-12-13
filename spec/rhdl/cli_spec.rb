# frozen_string_literal: true

# Preserve the standalone CLI suite entry point. During directory discovery
# RSpec already selects these files, possibly on different parallel workers.
if RSpec.configuration.files_to_run.one?
  require_relative 'cli/config_spec'
  require_relative 'cli/examples_spec'
  require_relative 'cli/task_spec'
  require_relative 'cli/tasks/diagram_task_spec'
  require_relative 'cli/tasks/export_task_spec'
  require_relative 'cli/tasks/gates_task_spec'
  require_relative 'cli/tasks/tui_task_spec'
  require_relative 'cli/tasks/apple2_task_spec'
  require_relative 'cli/tasks/deps_task_spec'
  require_relative 'cli/tasks/benchmark_task_spec'
  require_relative 'cli/tasks/generate_task_spec'
end
