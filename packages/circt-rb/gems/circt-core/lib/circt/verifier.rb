# frozen_string_literal: true

# Keep the initial verifier-only gem's focused entry point available.
require 'circt/version'
require 'rhdl/codegen/circt/verifier'

module CIRCT
  Verifier = RHDL::Codegen::CIRCT::Verifier
  InvalidModule = RHDL::Codegen::CIRCT::InvalidModule
end
