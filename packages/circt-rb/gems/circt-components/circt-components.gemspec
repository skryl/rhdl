# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Reusable combinational, sequential and memory components for CIRCT',
               dependencies: %w[circt-dsl])
