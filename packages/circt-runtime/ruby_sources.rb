# frozen_string_literal: true

module CirctRuntime
  # Expand the native source directories explicitly. Git records directory
  # links in the monorepo, whereas RubyGems needs files below each link.
  module RubySources
    FAMILIES = {
      ir: %w[ir/common/*.rs ir/gameboy_wasm/*.{rs,cpp} ir/ir_{interpreter,jit,compiler}],
      netlist: %w[netlist/common/*.rs netlist/netlist_{interpreter,jit,compiler}]
    }.freeze
    CRATE_FILES = '{src/**/*.rs,build.rs,Cargo.toml,Cargo.lock,.cargo/config.toml}'

    def self.files(native_dir, family: :all)
      keys = family == :all ? FAMILIES.keys : [family]
      patterns = keys.flat_map do |key|
        *common, crates = FAMILIES.fetch(key)
        [*common, "#{crates}/#{CRATE_FILES}"]
      end
      Dir.glob(patterns, base: native_dir).sort
    end
  end
end
