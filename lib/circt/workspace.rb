# frozen_string_literal: true

# For source checkouts and --disable-gems. Installed SDK gems instead rely on
# RubyGems to supply their declared dependencies.
base = File.expand_path('../../packages', __dir__)
Dir.glob('{circt-rb,circt-rb-examples}/gems/*/lib', base: base).each do |relative|
  dir = File.join(base, relative)
  $LOAD_PATH << dir unless $LOAD_PATH.include?(dir)
end
