# frozen_string_literal: true

require File.expand_path("../../source_file_definition", __dir__)

RHDL::Examples::SPARC64::Unit::SourceFileDefinition.define!(
  source_relative_path: "T1-common/srams/bw_r_rf16x160.v",
  module_names: %w[bw_r_rf16x160 bw_r_rf16x2]
)
