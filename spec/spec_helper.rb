begin
  require "bundler/setup"
rescue Bundler::GemNotFound, Bundler::BundlerError
  # Bundler not fully set up, continue without it
end

require "rhdl"

# Require all support files
Dir[File.expand_path("support/**/*.rb", __dir__)].each { |f| require f }

require 'timeout'
require 'stringio'

# Test timeouts (can be overridden with env vars)
# - RSPEC_TIMEOUT: Default timeout for regular tests (default: 10 seconds)
# - RSPEC_SLOW_TIMEOUT: Timeout for tests tagged :slow (default: 60 seconds)
# - Set to 0 to disable timeout
#
# To exclude slow tests: rspec --tag ~slow
# To run only slow tests: rspec --tag slow
RSPEC_TEST_TIMEOUT = ENV.fetch('RSPEC_TIMEOUT', 10).to_i
RSPEC_SLOW_TIMEOUT = ENV.fetch('RSPEC_SLOW_TIMEOUT', 60).to_i
RSPEC_QUIET_OUTPUT = ENV.fetch('RSPEC_QUIET_OUTPUT', '1') != '0'

RSpec.configure do |config|
  if (fd = ENV.delete('RHDL_WRAPPED_SPEC_PROGRESS_FD'))
    progress = IO.for_fd(Integer(fd), 'w')
    progress.close_on_exec = true
    progress.sync = true
  end

  # This pattern affects directory discovery only. An explicit suite path
  # still runs all its component specs.
  config.exclude_pattern = SuiteLoaders::FILES.join(',') if config.exclude_pattern.empty?

  # Enable flags like --only-failures and --next-failure
  # Use process-specific status file for parallel test runs
  if ENV['TEST_ENV_NUMBER']
    config.example_status_persistence_file_path = ".rspec_status#{ENV['TEST_ENV_NUMBER']}"
  else
    config.example_status_persistence_file_path = ".rspec_status"
  end

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  # RSpec picks a seed unless .rspec or the caller supplies one. Setting
  # config.seed here would replace an explicit --seed from the command line.
  config.order = :random

  # Exclude slow tests by default (run with: rspec --tag slow to include them)
  config.filter_run_excluding slow: true unless ENV['INCLUDE_SLOW_TESTS']

  # When CI provides the complete toolchain, an unavailable backend must fail.
  if ENV['RHDL_FAIL_ON_PENDING'] == '1'
    config.after(:suite) do
      count = config.reporter.pending_examples.size
      raise "Pending or skipped examples: #{count}" if count.positive?
    end
  end

  # Fail tests that take longer than timeout (default: 10s, slow tests: 60s)
  # Skip timeout if timeout value is 0
  # Custom timeout can be specified via example.metadata[:timeout]
  config.around(:each) do |example|
    timeout = if example.metadata[:timeout]
      example.metadata[:timeout]
    elsif example.metadata[:slow]
      RSPEC_SLOW_TIMEOUT
    else
      RSPEC_TEST_TIMEOUT
    end

    progress&.write("#{timeout}\n")

    run_example = proc do
      if RSPEC_QUIET_OUTPUT && !example.metadata[:noisy_output]
        original_stdout = $stdout
        original_stderr = $stderr
        $stdout = StringIO.new
        $stderr = StringIO.new
        begin
          example.run
        ensure
          $stdout = original_stdout
          $stderr = original_stderr
        end
      else
        example.run
      end
    end

    if timeout > 0
      Timeout.timeout(timeout, Timeout::Error, "Test exceeded #{timeout} second timeout") do
        run_example.call
      end
    else
      run_example.call
    end
  end
end
