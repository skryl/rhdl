# frozen_string_literal: true

require 'circt/namespace'
require 'rhdl/codegen'

module CIRCT
  Compiler = RHDL::Codegen::CIRCT::Compiler
  FrontendError = RHDL::Codegen::CIRCT::FrontendError
  Design = RHDL::Codegen::CIRCT::Design
  Verifier = RHDL::Codegen::CIRCT::Verifier
  InvalidModule = RHDL::Codegen::CIRCT::InvalidModule
  Host = RHDL::Codegen::CIRCT::Host
  Tooling = RHDL::Codegen::CIRCT::Tooling

  def self.compile(input, frontend:, **options)
    Compiler.new.compile(input, frontend: frontend, **options)
  end
end
