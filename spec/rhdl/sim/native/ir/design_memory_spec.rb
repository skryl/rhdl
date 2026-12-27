# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'Native CIRCT payload validation and design memory' do
  let(:simulator) { RHDL::Sim::Native::IR::Simulator }

  def initialized_memory(width, words)
    component = stub_const("LoadedRam#{width}", Class.new(RHDL::Sim::Component))
    component.include RHDL::DSL::Memory
    component.input :clk
    component.input :we
    component.input :addr, width: 2
    component.input :d, width: width
    component.output :q, width: width
    component.memory :mem, depth: 4, width: width, initial: words
    component.sync_write :mem, clock: :clk, enable: :we, addr: :addr, data: :d
    component.async_read :q, from: :mem, addr: :addr
    component.to_circt_design
  end

  def memory_with_enable(enable)
    component = stub_const('EnabledRam', Class.new(RHDL::Sim::Component))
    component.include RHDL::DSL::Memory
    component.input :clk
    component.input :sel, width: 2
    component.input :addr, width: 2
    component.input :inhibit
    component.input :d, width: 4
    %i[comb sample word].each { |name| component.output name, width: 4 }
    component.memory :mem, depth: 4, width: 4, initial: [1, 7, 9, 4]
    component.sync_write :mem, clock: :clk, addr: :addr, enable: enable, data: :d
    component.sync_read :sample, from: :mem, clock: :clk, addr: :addr, enable: enable
    component.async_read :comb, from: :mem, addr: :addr, enable: enable
    component.async_read :word, from: :mem, addr: :addr
    component
  end

  { 'a wide signal' => :sel, 'a nested expression' => [:sel, :&, [:inhibit, :^, 1]] }.each do |kind, enable|
    it "uses bit zero of #{kind} for asynchronous reads, synchronous reads and writes" do
      component = memory_with_enable(enable)
      ruby = component.new('memory')
      design = component.to_circt_design(fresh: true)
      outputs = %i[comb sample word]
      # A disabled read drives zero or holds the previous sample. The
      # unguarded word also exposes any spurious write on the same edge.
      vectors = [
        [1, 0, 0, [10, 1, 10]],
        [0, 1, 0, [0, 1, 7]],
        [2, 2, 0, [0, 1, 9]],
        [3, 3, 0, [13, 4, 13]]
      ]
      vectors << [1, 1, 1, [0, 4, 7]] if enable.is_a?(Array)

      sims = []
      [design, design.runtime_json, design.mlir].each do |payload|
        sims << simulator.new(payload, backend: :interpreter)
      end
      vectors.each do |sel, addr, inhibit, expected|
        [0, 1, 0].each do |clk|
          { sel: sel, addr: addr, inhibit: inhibit, d: addr + 10, clk: clk }.each do |port, value|
            ruby.set_input(port, value)
            sims.each { |sim| sim.poke(port.to_s, value) }
          end
          ruby.propagate
          sims.each { |sim| clk == 1 ? sim.tick : sim.evaluate }
        end
        expect(outputs.map { |port| ruby.get_output(port) }).to eq(expected)
        sims.each { |sim| expect(outputs.map { |port| sim.peek(port.to_s) }).to eq(expected) }
      end
    ensure
      sims&.each(&:close)
    end
  end

  %i[interpreter jit compiler].each do |backend|
    %i[mlir runtime_json].each do |format|
      it "preserves wide memory images through writes and reset on #{backend} from #{format}" do
        [80, 129, 257].each do |width|
          words = [(1 << (width - 1)) | 9, (1 << width) - 1, 0, 11]
          payload = initialized_memory(width, words).public_send(format)
          sim = simulator.new(payload, backend: backend)
          read = lambda do |address|
            sim.poke('addr', address)
            sim.evaluate
            sim.peek('q')
          end
          expect(4.times.map(&read)).to eq(words)

          sim.poke('addr', 0)
          sim.poke('we', 1)
          sim.poke('d', 23)
          sim.poke('clk', 1)
          sim.tick
          expect(read.call(0)).to eq(23)
          sim.reset
          expect(4.times.map(&read)).to eq(words)
        ensure
          sim&.close
        end
      end
    end

    it "initializes a named memory at a nonzero offset on #{backend}" do
      sim = simulator.new(RHDL::HDL::ROM.to_circt_runtime_json, backend: backend)
      expect(sim.write_memory('mem', [0x7d, 0x83], offset: 5)).to eq(2)
      sim.poke('en', 1)
      [4, 5, 6].zip([0, 0x7d, 0x83]).each do |addr, expected|
        sim.poke('addr', addr)
        sim.evaluate
        expect(sim.peek('dout')).to eq(expected)
      end
      expect { sim.write_memory('unknown', [0]) }.to raise_error(KeyError, /unknown/)
      expect { sim.write_memory('mem', [1], offset: -1) }.to raise_error(ArgumentError, /offset/)
    ensure
      sim&.close
    end

    it "isolates RAM and reset state when reusing the same compiled design on #{backend}" do
      payload = RHDL::HDL::ROM.to_circt_runtime_json
      first = simulator.new(payload, backend: backend)
      first.write_memory('mem', [0x59])
      second = simulator.new(payload, backend: backend)
      second.write_memory('mem', [0x26])
      read = lambda do |sim|
        sim.poke('en', 1)
        sim.poke('addr', 0)
        sim.evaluate
        sim.peek('dout')
      end
      expect([read.call(first), read.call(second)]).to eq([0x59, 0x26])
      first.reset
      expect([read.call(first), read.call(second)]).to eq([0, 0x26])
    ensure
      first&.close
      second&.close
    end

    it "rejects unresolved inputs and unknown operations on #{backend}" do
      payload = JSON.parse(RHDL::HDL::BitwiseNot.to_circt_runtime_json)
      assign = payload.fetch('modules').first.fetch('assigns').first
      assign['expr'] = { 'kind' => 'signal', 'name' => 'missing', 'width' => 8 }
      expect { simulator.new(payload, backend: backend) }.to raise_error(/unknown signal.*missing/i)
      assign['expr'] = { 'kind' => 'unary', 'op' => 'mystery', 'width' => 8,
                         'operand' => { 'kind' => 'literal', 'value' => 0, 'width' => 8 } }
      expect { simulator.new(payload, backend: backend) }.to raise_error(/unsupported unary.*mystery/i)
      assign['expr'] = { 'kind' => 'literal', 'value' => 'invalid', 'width' => 8 }
      expect { simulator.new(payload, backend: backend) }.to raise_error(/invalid.*integer/i)
    end

    it "rejects unsupported and corrupt runtime payloads on #{backend}" do
      payload = JSON.parse(RHDL::HDL::BitwiseNot.to_circt_runtime_json)
      invalid = payload.merge('circt_json_version' => 2)
      expect { simulator.new(invalid, backend: backend) }.to raise_error(/circt_json_version/)
      mod = payload.fetch('modules').first
      mod.fetch('assigns').first['expr'] = { 'kind' => 'unknown' }
      expect { simulator.new(payload, backend: backend) }.to raise_error(/unknown/)
      mod.fetch('assigns').first['expr'] = { 'kind' => 'expr_ref', 'id' => 0, 'width' => 8 }
      expect { simulator.new(payload, backend: backend) }.to raise_error(/Expression ref id 0 out of range/i)
      mod['exprs'] = [mod.fetch('assigns').first['expr']]
      expect { simulator.new(payload, backend: backend) }.to raise_error(/cycl/i)
    end
  end
end
