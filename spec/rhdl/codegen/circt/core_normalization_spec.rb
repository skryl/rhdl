# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe RHDL::Codegen::CIRCT::Tooling, 'core normalization' do
  let(:simple_dff_llhd) do
    <<~MLIR
      module {
        hw.module @dff(in %clk : i1, in %d : i1, out q : i1) {
          %0 = llhd.constant_time <0ns, 1d, 0e>
          %1 = llhd.constant_time <0ns, 0d, 1e>
          %true = hw.constant true
          %false = hw.constant false
          %clk_0 = llhd.sig name "clk" %false : i1
          %2 = llhd.prb %clk_0 : i1
          %d_1 = llhd.sig name "d" %false : i1
          %q = llhd.sig %false : i1
          llhd.process {
            %4 = llhd.prb %clk_0 : i1
            cf.br ^bb1(%4, %false, %false : i1, i1, i1)
          ^bb1(%5: i1, %6: i1, %7: i1):  // 3 preds: ^bb0, ^bb2, ^bb2
            llhd.drv %q, %6 after %0 if %7 : i1
            llhd.wait (%2 : i1), ^bb2(%5 : i1)
          ^bb2(%8: i1):  // pred: ^bb1
            %9 = llhd.prb %clk_0 : i1
            %10 = llhd.prb %d_1 : i1
            %11 = comb.xor bin %8, %true : i1
            %12 = comb.and bin %11, %2 : i1
            cf.cond_br %12, ^bb1(%9, %10, %true : i1, i1, i1), ^bb1(%9, %false, %false : i1, i1, i1)
          }
          llhd.drv %clk_0, %clk after %1 : i1
          llhd.drv %d_1, %d after %1 : i1
          %3 = llhd.prb %q : i1
          hw.output %3 : i1
        }
      }
    MLIR
  end

  def prepare(text)
    Dir.mktmpdir('circt_core_normalization') do |dir|
      path = File.join(dir, 'input.mlir')
      File.write(path, text)
      result = described_class.prepare_arc_mlir_from_circt_mlir(
        mlir_path: path, work_dir: dir, strict: true
      )
      expect(File.read(path)).to eq(text)
      yield result
    end
  end

  it 'uses CIRCT to lower a normalized LLHD edge register into HW and Seq' do
    prepare(simple_dff_llhd) do |result|
      expect(result.fetch(:success)).to be(true), result.dig(:normalize, :stderr)
      expect(result.fetch(:unsupported_modules)).to be_empty
      expect(result.fetch(:transformed_modules)).to eq(['dff'])
      hwseq = File.read(result.fetch(:hwseq_mlir_path))
      expect(hwseq).to include('seq.to_clock %clk', 'seq.firreg %d', 'hw.output %q')
      expect(hwseq).not_to include('llhd.')
    end
  end

  it 'preserves the initial drive of a signal behind an empty combinational region' do
    input = <<~MLIR
      module {
        hw.module @passthrough(in %a : i1, out y : i1) {
          %sig = llhd.sig %a : i1
          llhd.combinational {
            llhd.yield
          }
          %1 = llhd.prb %sig : i1
          hw.output %1 : i1
        }
      }
    MLIR
    prepare(input) do |result|
      expect(result.fetch(:success)).to be(true)
      expect(File.read(result.fetch(:hwseq_mlir_path))).to include('hw.output %a : i1')
    end
  end

  it 'rejects invalid processes before publishing any normalized output' do
    prepare(simple_dff_llhd.sub('llhd.wait', 'llhd.invalid')) do |result|
      expect(result.fetch(:success)).to be(false)
      expect(result.dig(:normalize, :stderr)).to include('llhd.invalid')
      expect(result[:arc_mlir_path]).to be_nil
      expect(File.exist?(result.fetch(:hwseq_mlir_path))).to be(false)
    end
  end

  it 'also converts the same verified register to ARC' do
    prepare(simple_dff_llhd) do |result|
      expect(result.fetch(:success)).to be(true)
      arc = File.read(result.fetch(:arc_mlir_path))
      expect(arc).to include('arc.')
      expect(arc).not_to include('llhd.')
    end
  end
end
