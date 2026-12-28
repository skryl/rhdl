# frozen_string_literal: true

require_relative 'circt/workspace'
require_relative 'rhdl/version'
require 'circt'
require 'circt/examples/cpu8' unless RHDL.minimal_runtime?
