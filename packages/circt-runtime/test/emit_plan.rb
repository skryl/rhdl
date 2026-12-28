# frozen_string_literal: true

# Recreate the interchange fixture using the actual Ruby compiler.
require 'rhdl/codegen'
require 'rhdl/sim/native/ir/plan'

design = RHDL::Codegen::CIRCT::Design.from_mlir(File.binread(File.join(__dir__, 'register.mlir')))
plan = RHDL::Sim::Native::IR::Plan.compile(design, backend: :interpreter, target: 'wasm32-unknown-unknown')
File.binwrite(ARGV.fetch(0), plan.bytes)
