# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Signal probes, breakpoints and waveform capture for Ruby hardware',
               dependencies: %w[circt-dsl])
