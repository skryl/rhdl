# frozen_string_literal: true

require_relative '../../../../examples/ao486/utilities/display_adapter'
require_relative '../../../../examples/ao486/utilities/runners/headless_runner'

module Ao486IntegrationSupport
  REQUIRED_RUNNER_METHODS = %i[
    software_root
    software_path
    bios_paths
    dos_path
    load_bios
    load_dos
    bios_loaded?
    dos_loaded?
    reset
    run
    state
    native?
    simulator_type
    display_buffer
    update_display_buffer
    render_display
  ].freeze

  def ao486_runner_classes
    {
      ir: RHDL::Examples::AO486::IrRunner,
      verilator: RHDL::Examples::AO486::VerilatorRunner,
      arcilator: RHDL::Examples::AO486::ArcilatorRunner
    }
  end

  def dos622_disk_path
    File.expand_path('../../../../examples/ao486/software/bin/msdos622_boot.img', __dir__)
  end

  def boot_dos622(runner)
    # The real CPU can still be echoing AUTOEXEC.BAT at eight million cycles.
    # Wait for the prompt to stay visible across two observations.
    state = runner.run(cycles: 8_000_000)
    previous = nil
    40.times do
      display = runner.render_display
      break if display == previous && runner.send(:shell_prompt_visible?, display)

      previous = display
      state = runner.run(cycles: 100_000)
    end
    state
  end

  def build_text_buffer(rows: RHDL::Examples::AO486::DisplayAdapter::TEXT_ROWS,
                        cols: RHDL::Examples::AO486::DisplayAdapter::TEXT_COLUMNS)
    Array.new(rows * cols * 2, 0)
  end

  def write_text(buffer, text, row:, col:, attr: 0x07,
                 cols: RHDL::Examples::AO486::DisplayAdapter::TEXT_COLUMNS)
    text.to_s.each_byte.with_index do |byte, offset|
      index = ((row * cols) + col + offset) * 2
      break if index >= buffer.length

      buffer[index] = byte
      buffer[index + 1] = attr
    end

    buffer
  end
end
