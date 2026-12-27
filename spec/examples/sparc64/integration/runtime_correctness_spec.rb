# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/sparc64/utilities/integration/programs'

RSpec.describe 'SPARC64 runtime benchmark correctness', slow: true do
  include Sparc64IntegrationSupport

  RHDL::Examples::SPARC64::Integration::Programs.all.map(&:name).each do |program_name|
    it "reaches the expected mailbox value for #{program_name} with no unmapped accesses", timeout: 2400 do
      skip_unless_ir_compiler!
      skip_unless_program_toolchain!

      runner = build_headless_runner(mode: :ir, sim: :compile, compile_mode: :rustc)
      expect_benchmark_trace!(runner, program_name)
    end
  end
end
