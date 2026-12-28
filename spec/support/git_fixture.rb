# frozen_string_literal: true

require 'tmpdir'

module GitFixture
  # Git hooks can leave GIT_DIR and GIT_INDEX_FILE pointing at another
  # checkout even after chdir. Cover both the fixture and its child tools.
  def self.mktmpdir(prefix)
    inherited = ENV.select { |key, _| key.start_with?('GIT_') }
    inherited.each_key { |key| ENV.delete(key) }
    ENV.update(
      'GIT_ALLOW_PROTOCOL' => 'file',
      'GIT_CONFIG_NOSYSTEM' => '1',
      'GIT_CONFIG_GLOBAL' => File::NULL,
      'GIT_CONFIG_COUNT' => '2',
      'GIT_CONFIG_KEY_0' => 'core.hooksPath', 'GIT_CONFIG_VALUE_0' => File::NULL,
      'GIT_CONFIG_KEY_1' => 'core.excludesFile', 'GIT_CONFIG_VALUE_1' => File::NULL
    )
    Dir.mktmpdir(prefix) do |dir|
      ENV['GIT_CEILING_DIRECTORIES'] = File.dirname(File.realpath(dir))
      yield dir
    end
  ensure
    ENV.delete_if { |key, _| key.start_with?('GIT_') }
    ENV.update(inherited)
  end
end
