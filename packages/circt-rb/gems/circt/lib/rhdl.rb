# frozen_string_literal: true

require 'circt'
require 'rhdl/version'

# The checkout always provides CPU8. An installed SDK loads its optional
# example only when legacy clients first reference the CPU namespace.
unless RHDL.minimal_runtime? || RHDL::HDL.const_defined?(:CPU, false)
  RHDL::HDL.autoload(:CPU, 'circt/examples/cpu8')
end
