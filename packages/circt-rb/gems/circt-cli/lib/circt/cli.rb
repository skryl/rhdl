# frozen_string_literal: true

require 'circt/components'
require 'circt/diagram'
require 'circt/import'
require 'circt/raise'
require 'circt/sim/gates'
require 'circt/tui'
require 'rhdl/cli/config'
require 'rhdl/cli/task'
require 'rhdl/cli/tasks/diagram_task'
require 'rhdl/cli/tasks/export_task'
require 'rhdl/cli/tasks/import_task'
require 'rhdl/cli/tasks/gates_task'
require 'rhdl/cli/tasks/tui_task'
require 'rhdl/cli/tasks/apple2_task'
require 'rhdl/cli/tasks/mos6502_task'
require 'rhdl/cli/tasks/ao486_task'
require 'rhdl/cli/tasks/generate_task'
require 'rhdl/cli/tasks/hygiene_task'
require 'rhdl/cli/tasks/disk_convert_task'

module CIRCT
  CLI = RHDL::CLI
end
