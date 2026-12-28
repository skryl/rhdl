# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli'
require 'tmpdir'
require 'yaml'

RSpec.describe RHDL::CLI::Tasks::HygieneTask do
  describe 'initialization' do
    it 'can be instantiated with no options' do
      expect { described_class.new }.not_to raise_error
    end
  end

  describe '#run' do
    it 'prints success when all checks pass' do
      task = described_class.new
      allow(task).to receive(:check_submodule_parity).and_return([])
      allow(task).to receive(:check_ignore_rules).and_return([])
      allow(task).to receive(:check_tracked_ephemera).and_return([])
      allow(task).to receive(:check_duplicate_policy).and_return([])
      allow(task).to receive(:check_legacy_namespace_patterns).and_return([])

      expect { task.run }.to output(/All hygiene checks passed/).to_stdout
    end

    it 'raises when any check fails' do
      task = described_class.new
      allow(task).to receive(:check_submodule_parity).and_return(['broken submodule'])
      allow(task).to receive(:check_ignore_rules).and_return([])
      allow(task).to receive(:check_tracked_ephemera).and_return([])
      allow(task).to receive(:check_duplicate_policy).and_return([])
      allow(task).to receive(:check_legacy_namespace_patterns).and_return([])

      expect { task.run }.to raise_error(RuntimeError, /Hygiene check failed/)
    end
  end

  describe 'private checks' do
    it 'parses submodule paths from .gitmodules' do
      Dir.mktmpdir('rhdl_hygiene_gitmodules_spec') do |dir|
        File.write(File.join(dir, '.gitmodules'), <<~GITMODULES)
          [submodule "examples/foo"]
            path = examples/foo
            url = https://example.com/foo.git
          [submodule "examples/bar"]
            path = examples/bar
            url = https://example.com/bar.git
        GITMODULES

        task = described_class.new(root: dir)
        expect(task.send(:parse_gitmodules_paths)).to eq(%w[examples/bar examples/foo])
      end
    end

    it 'checks ephemeral files in both the workspace and browser indexes' do
      GitFixture.mktmpdir('circt_hygiene') do |dir|
        web = File.join(dir, 'packages/circt-web')
        { dir => '.tmp/riscv_ext_probe.s', web => 'test-results/.last-run.json' }.each do |repo, file|
          FileUtils.mkdir_p(File.join(repo, File.dirname(file)))
          system('git', 'init', '-q', repo, exception: true)
          File.write(File.join(repo, file), 'test')
          system('git', '-C', repo, 'add', '--', file, exception: true)
        end

        task = described_class.new(root: dir)
        expect(task.send(:check_tracked_ephemera)).to contain_exactly(
          a_string_ending_with('.tmp/riscv_ext_probe.s'),
          a_string_ending_with('packages/circt-web/test-results/.last-run.json')
        )
      end
    end

    it 'checks required and forbidden entries in .gitignore' do
      Dir.mktmpdir('rhdl_hygiene_gitignore_spec') do |dir|
        File.write(File.join(dir, '.gitignore'), "/.tmp/\n")
        excludes = {
          'packages/circt-web' => %w[/node_modules/ /dist/ /test-results/],
          'packages/circt-runtime' => %w[**/target/ /ir/ir_*/lib/ /netlist/netlist_*/lib/ /ir/ir_compiler/*.json]
        }
        %w[interpreter jit compiler].each do |kind|
          excludes["packages/circt-runtime/netlist/netlist_#{kind}"] = %w[/target/ /lib/]
        end
        excludes.each do |path, rules|
          FileUtils.mkdir_p(File.join(dir, path))
          File.write(File.join(dir, path, '.gitignore'), rules.join("\n"))
        end
        task = described_class.new(root: dir)
        expect(task.send(:check_ignore_rules)).to eq([])

        File.write(File.join(dir, 'packages/circt-web/.gitignore'), "/node_modules/\n/dist/\n")
        File.write(File.join(dir, '.gitignore'), "/.tmp/\nlib/rhdl/codegen/ir/sim/ir_jit/target/\n")
        expect(task.send(:check_ignore_rules)).to include(a_string_matching(%r{packages/circt-web/.*test-results}),
                                                         a_string_matching(/stale ignore/))
      end
    end

    it 'validates shared symlink policy from allowlist' do
      Dir.mktmpdir('rhdl_hygiene_symlink_spec') do |dir|
        source = File.join(dir, 'examples/apple2/software/disks/karateka.bin')
        link = File.join(dir, 'examples/mos6502/software/disks/karateka.bin')
        allowlist = File.join(dir, 'config/hygiene_allowlist.yml')

        FileUtils.mkdir_p(File.dirname(source))
        FileUtils.mkdir_p(File.dirname(link))
        FileUtils.mkdir_p(File.dirname(allowlist))
        File.write(source, 'test')
        FileUtils.ln_sf('../../../apple2/software/disks/karateka.bin', link)
        File.write(allowlist, YAML.dump({ 'shared_symlinks' => { 'examples/mos6502/software/disks/karateka.bin' => 'examples/apple2/software/disks/karateka.bin' } }))

        task = described_class.new(root: dir, allowlist_path: allowlist)
        expect(task.send(:check_duplicate_policy)).to eq([])
      end
    end

    it 'rejects forbidden legacy namespace patterns in active files' do
      Dir.mktmpdir('rhdl_hygiene_legacy_patterns_spec') do |dir|
        FileUtils.mkdir_p(File.join(dir, 'lib/rhdl'))
        FileUtils.mkdir_p(File.join(dir, 'docs'))
        package = File.join(dir, 'packages/circt-rb/gems/circt-dsl/lib')
        FileUtils.mkdir_p(package)
        File.write(File.join(package, 'stale.rb'), 'RHDL::Export.run!')

        File.write(File.join(dir, 'lib/rhdl/legacy.rb'), <<~RUBY)
          module Legacy
            STRUCTURE = RHDL::Codegen::Structure
            IR = RHDL::Codegen::IR
            SYNTH = RHDL::HDL::SynthExpr
            require 'rhdl/simulation'
            require_relative '../ir/ir'
            require 'rhdl/codegen/verilog/verilog'
            RHDL::Export.run!
            RHDL::Codegen.gate_level([], backend: :gpu)
          end
        RUBY

        task = described_class.new(root: dir)
        failures = task.send(:check_legacy_namespace_patterns)

        expect(failures).to include(a_string_matching(/RHDL::Export/))
        expect(failures).to include(a_string_matching(%r{circt-dsl/lib/stale.rb}))
        expect(failures).to include(a_string_matching(/removed codegen IR paths/))
        expect(failures).to include(a_string_matching(/removed Verilog generator/))
        expect(failures).to include(a_string_matching(/Codegen::Structure/))
        expect(failures).to include(a_string_matching(/RHDL::Codegen::IR/))
        expect(failures).to include(a_string_matching(/rhdl\/simulation/))
        expect(failures).to include(a_string_matching(/RHDL::HDL::Synth\*/))
        expect(failures).to include(a_string_matching(/RHDL::Codegen\.gate_level/))
        expect(failures).to include(a_string_matching(/legacy backend symbols/))
      end
    end

    it 'allows canonical simulation and netlist namespaces' do
      Dir.mktmpdir('rhdl_hygiene_legacy_clean_spec') do |dir|
        FileUtils.mkdir_p(File.join(dir, 'lib/rhdl'))
        File.write(File.join(dir, 'lib/rhdl/current.rb'), <<~RUBY)
          module Current
            IR = RHDL::Codegen::Netlist::IR
            SIM = RHDL::Sim.gate_level([], backend: :interpreter, lanes: 64, name: 'demo')
          end
        RUBY

        task = described_class.new(root: dir)
        expect(task.send(:check_legacy_namespace_patterns)).to eq([])
      end
    end
  end
end
