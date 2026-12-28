# frozen_string_literal: true

require 'circt/version'

module RHDL
  module Sim
  end

  def self.minimal_runtime?
    RUBY_ENGINE == 'mruby' || ENV['RHDL_MINIMAL_RUNTIME'] == '1'
  end
end

module CIRCT
  Sim = RHDL::Sim
end
