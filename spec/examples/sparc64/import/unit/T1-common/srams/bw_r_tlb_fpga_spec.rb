# frozen_string_literal: true

require File.expand_path("../../source_file_definition", __dir__)

RHDL::Examples::SPARC64::Unit::SourceFileDefinition.define!(
  source_relative_path: "T1-common/srams/bw_r_tlb_fpga.v",
  module_names: %w[bw_r_tlb_data_ram_fpga bw_r_tlb_fpga bw_r_tlb_tag_ram_fpga]
)
