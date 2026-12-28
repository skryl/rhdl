# frozen_string_literal: true

require 'circt/version'

module RHDL
  module Sim
  end

  def self.minimal_runtime?
    (defined?(ENV) && ENV['RHDL_MINIMAL_RUNTIME'] == '1') || (defined?(RUBY_ENGINE) && RUBY_ENGINE == 'mruby')
  end
end

module CIRCT
  Sim = RHDL::Sim
end
