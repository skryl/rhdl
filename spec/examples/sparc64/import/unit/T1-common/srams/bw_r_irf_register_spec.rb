# frozen_string_literal: true

require File.expand_path("../../source_file_definition", __dir__)

RHDL::Examples::SPARC64::Unit::SourceFileDefinition.define!(
  source_relative_path: "T1-common/srams/bw_r_irf_register.v",
  module_names: %w[bw_r_irf_72_2x1_mux bw_r_irf_72_4x1_mux bw_r_irf_register]
)
