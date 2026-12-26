# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'
require_relative '../component_clock'
require_relative '../../../../../examples/gameboy/hdl/apu/sound'
require_relative '../../../../../examples/gameboy/utilities/import/system_importer'

RSpec.describe 'Handwritten Game Boy APU against gbc_snd.vhd', slow: true do
  def stimulus
    # A write takes one cycle followed by an idle read of NR52. PCM12
    # and PCM34 can be inspected on that same clock without advancing it.
    rows = []
    write = lambda do |offset, *bytes|
      bytes.each_with_index do |value, i|
        rows << [1, 1, offset + i, value] << [1, 1, 0x16, -1]
      end
    end
    sample = lambda do |count, enable = 1|
      count.times do
        rows << [1, enable, 0x16, -1] << [0, enable, 0x66, -1] << [0, enable, 0x67, -1]
      end
    end

    write.call(0x16, 0x80)
    write.call(0x20, *Array.new(16) { |i| (i * 43 + 10) & 0xff })
    write.call(0x01, 0xc0, 0x28, 0xff, 0x87)
    write.call(0x06, 0x40, 0x48, 0xfe, 0x87)
    write.call(0x10, 0, 0xb0, 8, 0x80)
    write.call(0x20, 0xab, 0xcd)
    write.call(0x0a, 0x80, 0, 0x20, 0xff, 0x87)
    write.call(0x14, 0x53, 0xf7)
    sample.call(198)
    # Live envelope writes, a clock-enable stall, then a change in direction.
    write.call(2, 0x28)
    write.call(7, 0x48)
    write.call(17, 0xb8)
    sample.call(40)
    sample.call(8, 0)
    write.call(2, 0x21)
    write.call(7, 0x41)
    write.call(17, 0xb1)
    sample.call(152)
    [2, 7, 17, 10].each { |offset| write.call(offset, 0) }
    sample.call(104) # Include the first DAC decay step.
    write.call(0x16, 0)
    rows
  end

  def reference(rows, pops)
    importer = RHDL::Examples::GameBoy::Import::SystemImporter.new
    Dir.mktmpdir('gb_sound') do |dir|
      paths = %w[bus_savestates reg_savestates gbc_snd].map do |name|
        path = File.join(importer.reference_root, 'rtl', "#{name}.vhd")
        importer.send(:stage_vhdl_source, path: path, staged_root: dir)
      end
      args = %w[--std=08 -fsynopsys -fexplicit]
      out, err, status = Open3.capture3('ghdl', '-a', *args, *paths, File.join(__dir__, 'sound_probe.vhd'), chdir: dir)
      expect(status.success?).to be(true), out + err
      input = rows.map { |row| row.join(' ') + "\n" }.join
      out, err, status = Open3.capture3('ghdl', '--elab-run', *args, 'sound_probe', "-gremove_pops=#{pops}",
                                        '--ieee-asserts=disable', stdin_data: input, chdir: dir)
      expect(status.success?).to be(true), out.lines.last(6).join + err
      out.lines.map { |line| line.split.map { |word| Integer(word) } }
    end
  end

  [0, 1].each do |pops|
    it "matches both stereo samples, NR52 and PCM with remove_pops=#{pops}", timeout: 300 do
      rows = stimulus
      expected = reference(rows, pops)
      expect(expected.size).to eq(rows.size)
      GameboyComponentClock.run(RHDL::Examples::GameBoy::Sound, clock: :clk, ce: 1,
                                is_gbc: 1, remove_pops: pops) do |apu|
        apu.tick(3, reset: 1)
        apu.drive(reset: 0)
        rows.each_with_index do |(clocks, enable, offset, value), index|
          apu.drive(s1_addr: offset, s1_writedata: value & 0xff, s1_write: value.negative? ? 0 : 1,
                    s1_read: value.negative? ? 1 : 0, ce: enable)
          apu.tick(clocks)
          data, left, right = expected.fetch(index)
          context = "transaction #{index + 1}, offset #{offset}, data #{value}"
          expect([apu[:snd_left], apu[:snd_right]]).to eq([left, right]), context
          expect(apu[:s1_readdata]).to eq(data), context if value.negative?
        end
      end
    end
  end
end
