# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Raise CIRCT designs into editable Ruby hardware components',
               dependencies: %w[circt-core circt-dsl circt-import],
               external: { 'syntax_tree' => '~> 6.0' })
