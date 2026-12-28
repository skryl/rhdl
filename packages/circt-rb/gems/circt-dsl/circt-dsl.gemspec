# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Ruby hardware frontend and dependency-free reference interpreter',
               dependencies: %w[circt-core])
