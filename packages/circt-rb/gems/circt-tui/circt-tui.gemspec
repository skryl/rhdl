# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Interactive terminal debugger for Ruby hardware simulations',
               dependencies: %w[circt-debug])
