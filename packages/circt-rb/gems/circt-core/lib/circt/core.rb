# frozen_string_literal: true

require 'circt/namespace'
require 'circt/verifier'
require 'rhdl/codegen'

module CIRCT
  Codegen = RHDL::Codegen
  Compiler = RHDL::Codegen::CIRCT::Compiler
  FrontendError = RHDL::Codegen::CIRCT::FrontendError
  Design = RHDL::Codegen::CIRCT::Design
  Host = RHDL::Codegen::CIRCT::Host
  Tooling = RHDL::Codegen::CIRCT::Tooling

  def self.compile(input, frontend:, **options)
    Compiler.new.compile(input, frontend: frontend, **options)
  end
end
