# frozen_string_literal: true

require 'open3'
require 'tmpdir'

# Native AOT libraries embed one design's signal layout. Build and select
# them per example so the scalar, pipeline and dynamic compilers can run
# in any order, even in parallel with a normal native build.
RSpec.shared_context 'xv6 native AOT compiler' do
  around do |example|
    Dir.mktmpdir('rhdl-xv6-aot-') do |dir|
      @aot_dir = dir
      example.run
    end
  end

  def build_xv6_aot_library(design)
    ir = RHDL::Sim::Native::IR
    crate = File.dirname(ir::COMPILER_EXT_DIR)
    input = File.join(@aot_dir, 'design.rhdp')
    source = File.join(@aot_dir, 'aot_generated.rs')
    File.binwrite(input, ir.compiled_plan(design, backend: :compiler).bytes)
    env = { 'CARGO_TARGET_DIR' => @aot_dir, 'RHDL_AOT_SOURCE' => source }
    [
      %w[run --locked --release --quiet --bin aot_codegen --] + [input, source],
      %w[build --locked --release --quiet --lib --features aot]
    ].each do |args|
      output, status = Open3.capture2e(env, 'cargo', *args, chdir: crate)
      raise "cargo #{args.first} failed for #{design.top.name}\n#{output}" unless status.success?
    end

    File.join(@aot_dir, 'release', ir.cargo_cdylib_name('ir_compiler'))
  end

  before do
    skip 'Cargo is required to build the native AOT simulator' unless HdlToolchain.which('cargo')

    library = build_xv6_aot_library(aot_design)
    configs = RHDL::Sim::Native::IR::Simulator::BACKEND_CONFIGS
    compiler = configs.fetch(:compiler).merge(lib_path: library, available: File.file?(library))
    stub_const('RHDL::Sim::Native::IR::Simulator::BACKEND_CONFIGS', configs.merge(compiler: compiler).freeze)
  end
end
