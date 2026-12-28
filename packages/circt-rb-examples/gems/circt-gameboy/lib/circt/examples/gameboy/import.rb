# frozen_string_literal: true

# Keep the optional mixed-language importer independent of the hand-written board.
unless defined?(CIRCT::CLI) && defined?(CIRCT::Sim::Native::IR)
  raise LoadError, "Install and require 'circt' before loading the Game Boy importer"
end

require_relative 'utilities/import/system_importer'
require_relative 'utilities/import/cpu_probes'
require_relative 'utilities/import/verilog_wrapper'
require_relative 'utilities/import/ir_runner'
