# frozen_string_literal: true

require 'circt/sim'
require 'rhdl/sim/rust'

module CIRCT
  %i[interpreter jit compiler].each do |name|
    targets = [RUBY_PLATFORM]
    targets << 'wasm32-unknown-unknown' unless name == :jit
    Backends.default.register(name, Backends::Rust.new(name), targets: targets, capabilities: Backends::Rust::CAPABILITIES)
  end
end
