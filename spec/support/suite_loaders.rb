# frozen_string_literal: true

# Each loader requires a group of specs for standalone use. Directory
# discovery already finds every member. Remove the loaders before splitting
# work across processes, which otherwise run the same examples concurrently.
module SuiteLoaders
  PATHS = %w[cli hdl/arithmetic hdl/combinational hdl/debug hdl/gates hdl/memory hdl/sequential].map do |name|
    "spec/rhdl/#{name}_spec.rb"
  end.freeze
  FILES = PATHS.map { |path| File.expand_path("../../#{path}", __dir__) }.freeze
  PATTERN = %r{(?:\A|/)#{Regexp.union(PATHS)}\z}
end
