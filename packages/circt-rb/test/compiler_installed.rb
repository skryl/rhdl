# frozen_string_literal: true

# Run in an empty project. A pure compiler client can ingest and export
# verified designs without a Ruby hardware frontend or a simulator.
require 'circt/core'
File.write('tiny.sv', 'module tiny(input [7:0] a, b, output [7:0] y); assign y = a ^ b; endmodule')
compiled = CIRCT.compile('tiny.sv', frontend: :systemverilog, top: 'tiny')
raise 'Unexpected frontend dependency' if defined?(CIRCT::DSL)
raise 'Wrong export' unless CIRCT::Codegen.verilog(compiled).include?('module tiny')
raise 'Unexpected component discovery' unless CIRCT::Codegen.discover_components.empty?
begin
  CIRCT.compile('missing.vhd', frontend: :vhdl)
  raise 'Expected explicit import dependency'
rescue CIRCT::FrontendError => error
  raise unless error.message.include?('circt/import')
end

require 'circt/import'
report = CIRCT::Import.from_mlir(compiled.bytecode, top: 'tiny', strict: true)
raise 'Typed import failed' unless report.success? && report.modules.map(&:name) == ['tiny']

require 'circt/raise'
raised = CIRCT::Raise.to_components(compiled.mlir, top: 'tiny', strict: true)
raise 'Could not raise verified MLIR' unless raised.success?

component = raised.components.fetch('tiny')
dut = component.new('example')
dut.set_input(:a, 0x5a)
dut.set_input(:b, 0xff)
dut.propagate
raise 'Incorrect Ruby result' unless dut.get_output(:y) == 0xa5

# Re-enter through Ruby elaboration, never reuse the original import's MLIR.
regenerated = CIRCT.compile(component, frontend: :ruby, top: 'regenerated')
raise 'Unexpected design identity' unless regenerated.top_name == 'regenerated' &&
                                         regenerated.fingerprint != compiled.fingerprint

require 'circt/sim/rust'
CIRCT::Session.open(regenerated, backend: :interpreter) do |sim|
  sim.poke(:a, 0x5a).poke(:b, 0xff).evaluate.expect(:y, 0xa5)
end
puts 'Verified standalone import, Ruby raising, re-elaboration and native simulation.'
