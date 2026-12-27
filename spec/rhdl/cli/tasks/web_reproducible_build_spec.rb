# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_apple2_arcilator_build'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_riscv_arcilator_build'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_apple2_verilator_build'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_riscv_verilator_build'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_compiler_build'

RSpec.describe 'Web simulator build inputs' do
  tasks = RHDL::CLI::Tasks
  [tasks::WebApple2ArcilatorBuild, tasks::WebRiscvArcilatorBuild].each do |builder|
    it "makes #{builder} independent of Arc model enumeration order" do
      globals = %w[a b].map do |name|
        "@_arc_mod_name_#{name} = internal constant [1 x i8] c\"#{name}\"\n" \
          "@arcRuntimeModel_#{name} = global ptr @_arc_mod_name_#{name}\n"
      end
      code = "@other = global i64 0\ndefine void @eval() {\n  ret void\n}\n"
      wasm = builder.rewrite_llvm_ir_for_wasm32(globals.join + code)
      expect(wasm).to eq(builder.rewrite_llvm_ir_for_wasm32(globals.reverse.join + code))
      expect(wasm.lines.sort).to eq((globals.join + code).lines.sort)
      expect(wasm).to end_with(code)
    end
  end

  [tasks::WebApple2VerilatorBuild, tasks::WebRiscvVerilatorBuild].each do |builder|
    it "excludes checkout and tool paths from #{builder} diagnostics" do
      allow(builder).to receive(:resolved_verilator_root).and_return('/opt/test/verilator')
      expect(builder).to receive(:system) do |tool, *args|
        expect(tool).to eq('verilator')
        expect(args).to include(File.basename(builder::VERILOG_FILE), chdir: builder::VERILOG_DIR)
        true
      end
      expect(builder).to receive(:system) do |tool, *args|
        expect(tool).to eq('em++')
        expect(args).to include('-ffile-prefix-map=/opt/test/verilator=verilator',
                                "-ffile-prefix-map=#{builder::PROJECT_ROOT}=rhdl")
        true
      end
      builder.generate_verilator_cpp('objects')
      builder.compile_cpp_to_obj('source.cpp', 'out.o')
    end
  end

  it 'remaps Cargo paths without discarding flags or splitting paths at spaces' do
    env = { 'CARGO_HOME' => '/path to/cargo', 'RUSTFLAGS' => '-C opt-level=2' }
    flags = RHDL::CLI::Tasks::WebCompilerBuild.wasm_environment(env).fetch('CARGO_ENCODED_RUSTFLAGS')
    expect(flags.split("\x1f")).to include('-C', 'opt-level=2', '--remap-path-prefix=/path to/cargo=cargo')
  end
end
