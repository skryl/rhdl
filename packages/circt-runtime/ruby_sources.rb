# frozen_string_literal: true

module CirctRuntime
  # Expand the native source directories explicitly. Git records directory
  # links in circt-workspace, whereas RubyGems needs files below each link.
  module RubySources
    SHARED_FILES = {
      ir: %w[ir/common/*.rs ir/gameboy_wasm/*.rs ir/gameboy_wasm/*.cpp],
      netlist: %w[netlist/common/*.rs]
    }.freeze
    CRATE_FILES = '{src/**/*.rs,build.rs,Cargo.toml,Cargo.lock,.cargo/config.toml}'

    def self.files(native_dir, family: :all)
      keys = family == :all ? SHARED_FILES.keys : [family]
      keys.flat_map do |key|
        shared = SHARED_FILES.fetch(key).flat_map do |pattern|
          matches = Dir.glob(pattern, base: native_dir)
          if matches.empty?
            raise ArgumentError, "Missing circt-runtime sources for #{pattern}. Check the checkout and Git symlinks."
          end

          matches
        end
        engines = %w[interpreter jit compiler].flat_map do |engine|
          crate = "#{key}/#{key}_#{engine}"
          files = Dir.glob("#{crate}/#{CRATE_FILES}", base: native_dir)
          %w[Cargo.toml Cargo.lock src/lib.rs].each do |entry|
            path = "#{crate}/#{entry}"
            raise ArgumentError, "Missing circt-runtime source #{path}" unless files.include?(path)
          end
          files
        end
        shared + engines
      end.sort
    end
  end
end
