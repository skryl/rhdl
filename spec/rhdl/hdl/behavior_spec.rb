# Behavior DSL Specification
#
# Tests the unified behavior block that works for both simulation and synthesis

require 'rhdl'

RSpec.describe 'Behavior DSL' do
  describe 'Basic combinational logic' do
    # Simple AND gate using behavior block
    class BehaviorAndGate < RHDL::HDL::Component
      input :a
      input :b
      output :y

      behavior do
        y <= a & b
      end
    end

    it 'simulates AND gate correctly' do
      gate = BehaviorAndGate.new('and')

      # Test all input combinations
      [[0, 0, 0], [0, 1, 0], [1, 0, 0], [1, 1, 1]].each do |a, b, expected|
        gate.set_input(:a, a)
        gate.set_input(:b, b)
        gate.propagate
        expect(gate.get_output(:y)).to eq(expected), "AND(#{a}, #{b}) should be #{expected}"
      end
    end

    it 'generates correct Verilog' do
      verilog = BehaviorAndGate.to_verilog
      expect(verilog).to include('assign y = a & b')
    end
  end

  describe 'OR gate' do
    class BehaviorOrGate < RHDL::HDL::Component
      input :a
      input :b
      output :y

      behavior do
        y <= a | b
      end
    end

    it 'simulates OR gate correctly' do
      gate = BehaviorOrGate.new('or')

      [[0, 0, 0], [0, 1, 1], [1, 0, 1], [1, 1, 1]].each do |a, b, expected|
        gate.set_input(:a, a)
        gate.set_input(:b, b)
        gate.propagate
        expect(gate.get_output(:y)).to eq(expected)
      end
    end
  end

  describe 'XOR gate' do
    class BehaviorXorGate < RHDL::HDL::Component
      input :a
      input :b
      output :y

      behavior do
        y <= a ^ b
      end
    end

    it 'simulates XOR gate correctly' do
      gate = BehaviorXorGate.new('xor')

      [[0, 0, 0], [0, 1, 1], [1, 0, 1], [1, 1, 0]].each do |a, b, expected|
        gate.set_input(:a, a)
        gate.set_input(:b, b)
        gate.propagate
        expect(gate.get_output(:y)).to eq(expected)
      end
    end
  end

  describe 'NOT gate' do
    class BehaviorNotGate < RHDL::HDL::Component
      input :a
      output :y

      behavior do
        y <= ~a
      end
    end

    it 'simulates NOT gate correctly' do
      gate = BehaviorNotGate.new('not')

      gate.set_input(:a, 0)
      gate.propagate
      expect(gate.get_output(:y)).to eq(1)

      gate.set_input(:a, 1)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0)
    end
  end

  it 'divides local values and keeps the dividend width for both quotient and remainder' do
    divider = Class.new(RHDL::HDL::Component) do
      input :a, width: 8
      input :b, width: 4
      output :result, width: 16

      behavior do
        dividend = local(:dividend, a, width: 8)
        divisor = local(:divisor, b, width: 4)
        result <= cat(dividend / divisor, dividend % divisor)
      end
    end.new('divider')

    [[200, 7, 0x1c04], [255, 1, 0xff00], [200, 0, 0]].each do |a, b, expected|
      divider.set_input(:a, a)
      divider.set_input(:b, b)
      divider.propagate
      expect(divider.get_output(:result)).to eq(expected)
    end
  end

  describe 'Full adder' do
    class BehaviorFullAdder < RHDL::HDL::Component
      input :a
      input :b
      input :cin
      output :sum
      output :cout

      behavior do
        sum <= a ^ b ^ cin
        cout <= (a & b) | (a & cin) | (b & cin)
      end
    end

    it 'simulates full adder correctly' do
      adder = BehaviorFullAdder.new('fa')

      # Test all 8 input combinations
      expected_results = [
        [0, 0, 0, 0, 0],  # 0+0+0 = 0
        [0, 0, 1, 1, 0],  # 0+0+1 = 1
        [0, 1, 0, 1, 0],  # 0+1+0 = 1
        [0, 1, 1, 0, 1],  # 0+1+1 = 2
        [1, 0, 0, 1, 0],  # 1+0+0 = 1
        [1, 0, 1, 0, 1],  # 1+0+1 = 2
        [1, 1, 0, 0, 1],  # 1+1+0 = 2
        [1, 1, 1, 1, 1],  # 1+1+1 = 3
      ]

      expected_results.each do |a, b, cin, exp_sum, exp_cout|
        adder.set_input(:a, a)
        adder.set_input(:b, b)
        adder.set_input(:cin, cin)
        adder.propagate
        expect(adder.get_output(:sum)).to eq(exp_sum), "sum(#{a}+#{b}+#{cin}) should be #{exp_sum}"
        expect(adder.get_output(:cout)).to eq(exp_cout), "cout(#{a}+#{b}+#{cin}) should be #{exp_cout}"
      end
    end

    it 'generates correct Verilog' do
      verilog = BehaviorFullAdder.to_verilog
      expect(verilog).to include('assign sum = a ^ b ^ cin')
      expect(verilog).to include('assign cout = a & b | a & cin | b & cin')
    end
  end

  describe 'Multi-bit operations' do
    class Behavior8BitAdder < RHDL::HDL::Component
      input :a, width: 8
      input :b, width: 8
      output :sum, width: 8

      behavior do
        sum <= a + b
      end
    end

    it 'simulates 8-bit addition correctly' do
      adder = Behavior8BitAdder.new('add8')

      test_cases = [
        [0x00, 0x00, 0x00],
        [0x01, 0x01, 0x02],
        [0x0F, 0x01, 0x10],
        [0x7F, 0x01, 0x80],
        [0xFF, 0x01, 0x00],  # Overflow wraps
        [0x55, 0xAA, 0xFF],
      ]

      test_cases.each do |a, b, expected|
        adder.set_input(:a, a)
        adder.set_input(:b, b)
        adder.propagate
        expect(adder.get_output(:sum)).to eq(expected),
          "#{a.to_s(16)} + #{b.to_s(16)} should be #{expected.to_s(16)}"
      end
    end

    it 'generates correct Verilog for multi-bit signals' do
      verilog = Behavior8BitAdder.to_verilog
      expect(verilog).to include('input [7:0] a')
      expect(verilog).to include('input [7:0] b')
      expect(verilog).to include('output [7:0] sum')
    end
  end

  describe 'Concatenation masking' do
    class BehaviorSignedLiteralConcat < RHDL::HDL::Component
      input :head, width: 3
      output :y, width: 8

      behavior do
        y <= cat(head, lit(-16, width: 5))
      end
    end

    it 'masks signed literal parts to their declared width before concatenation' do
      gate = BehaviorSignedLiteralConcat.new('signed_concat')

      gate.set_input(:head, 0)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0x10)

      gate.set_input(:head, 0b111)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0xF0)
    end
  end

  describe 'Sequential local width masking' do
    class BehaviorSequentialLocalWidth < RHDL::Sim::SequentialComponent
      include RHDL::DSL::Sequential

      input :clk
      output :addr, width: 64
      output :data, width: 64

      sequential clock: :clk do
        inc = local(:inc, addr[31..0] + lit(8, width: 32), width: 32)
        addr <= cat(addr[63..32], inc)
        data <= cat(inc, inc)
      end
    end

    def clock_cycle(component)
      component.set_input(:clk, 0)
      component.propagate
      component.set_input(:clk, 1)
      component.propagate
    end

    it 'masks sequential locals to the declared width before reuse in wider expressions' do
      component = BehaviorSequentialLocalWidth.new('seq_local_width')
      component.write_reg(:addr, 0)
      component.write_reg(:data, 0)

      clock_cycle(component)

      expect(component.get_output(:addr)).to eq(0x0000000000000008)
      expect(component.get_output(:data)).to eq(0x0000000800000008)
    end
  end

  describe 'Negative literal comparisons' do
    class BehaviorNegativeLiteralCompare < RHDL::HDL::Component
      input :sel, width: 4
      output :y

      behavior do
        y <= mux((sel == lit(-2, width: 4)), lit(1, width: 1), lit(0, width: 1))
      end
    end

    it 'masks negative literals before comparison during simulation' do
      gate = BehaviorNegativeLiteralCompare.new('negative_compare')

      gate.set_input(:sel, 0b1110)
      gate.propagate
      expect(gate.get_output(:y)).to eq(1)

      gate.set_input(:sel, 0b0010)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0)
    end
  end

  describe 'Bitwise operations on multi-bit values' do
    class Behavior8BitAnd < RHDL::HDL::Component
      input :a, width: 8
      input :b, width: 8
      output :y, width: 8

      behavior do
        y <= a & b
      end
    end

    it 'simulates 8-bit AND correctly' do
      gate = Behavior8BitAnd.new('and8')

      gate.set_input(:a, 0x0F)
      gate.set_input(:b, 0xF0)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0x00)

      gate.set_input(:a, 0xFF)
      gate.set_input(:b, 0xF0)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0xF0)
    end
  end

  describe 'Comparison operations' do
    class BehaviorZeroDetect < RHDL::HDL::Component
      input :a, width: 8
      output :is_zero

      behavior do
        is_zero <= (a == 0)
      end
    end

    it 'detects zero correctly' do
      detect = BehaviorZeroDetect.new('zero')

      detect.set_input(:a, 0)
      detect.propagate
      expect(detect.get_output(:is_zero)).to eq(1)

      detect.set_input(:a, 1)
      detect.propagate
      expect(detect.get_output(:is_zero)).to eq(0)

      detect.set_input(:a, 0xFF)
      detect.propagate
      expect(detect.get_output(:is_zero)).to eq(0)
    end
  end

  describe 'Shift operations' do
    class BehaviorShifter < RHDL::HDL::Component
      input :a, width: 8
      input :amount, width: 3
      output :left, width: 8
      output :right, width: 8

      behavior do
        left <= a << amount
        right <= a >> amount
      end
    end

    it 'shifts correctly' do
      shifter = BehaviorShifter.new('shift')

      shifter.set_input(:a, 0x01)
      shifter.set_input(:amount, 4)
      shifter.propagate
      expect(shifter.get_output(:left)).to eq(0x10)
      expect(shifter.get_output(:right)).to eq(0x00)

      shifter.set_input(:a, 0x80)
      shifter.set_input(:amount, 4)
      shifter.propagate
      expect(shifter.get_output(:left)).to eq(0x00)  # Shifted out
      expect(shifter.get_output(:right)).to eq(0x08)
    end
  end

  describe 'Mux helper' do
    class BehaviorMux < RHDL::HDL::Component
      input :sel
      input :a, width: 8
      input :b, width: 8
      output :y, width: 8

      behavior do
        y <= mux(sel, a, b)  # sel ? a : b
      end
    end

    it 'selects correct input' do
      mux_comp = BehaviorMux.new('mux')

      mux_comp.set_input(:a, 0xAA)
      mux_comp.set_input(:b, 0x55)

      mux_comp.set_input(:sel, 1)
      mux_comp.propagate
      expect(mux_comp.get_output(:y)).to eq(0xAA)

      mux_comp.set_input(:sel, 0)
      mux_comp.propagate
      expect(mux_comp.get_output(:y)).to eq(0x55)
    end

    it 'generates mux in Verilog' do
      verilog = BehaviorMux.to_verilog
      expect(verilog).to include('?')  # Ternary operator in mux
    end
  end

  describe 'Bit selection' do
    class BehaviorBitSelect < RHDL::HDL::Component
      input :a, width: 8
      output :bit0
      output :bit7

      behavior do
        bit0 <= a[0]
        bit7 <= a[7]
      end
    end

    it 'selects individual bits' do
      sel = BehaviorBitSelect.new('bitsel')

      sel.set_input(:a, 0b10000001)
      sel.propagate
      expect(sel.get_output(:bit0)).to eq(1)
      expect(sel.get_output(:bit7)).to eq(1)

      sel.set_input(:a, 0b01111110)
      sel.propagate
      expect(sel.get_output(:bit0)).to eq(0)
      expect(sel.get_output(:bit7)).to eq(0)
    end
  end

  describe 'Bit slice' do
    class BehaviorBitSlice < RHDL::HDL::Component
      input :a, width: 8
      output :low, width: 4
      output :high, width: 4

      behavior do
        low <= a[3..0]
        high <= a[7..4]
      end
    end

    it 'extracts bit slices' do
      slice = BehaviorBitSlice.new('slice')

      slice.set_input(:a, 0xAB)
      slice.propagate
      expect(slice.get_output(:low)).to eq(0x0B)
      expect(slice.get_output(:high)).to eq(0x0A)
    end
  end

  describe 'Hierarchical sibling sequencing' do
    class BehaviorHierarchyLeafReg < RHDL::HDL::Component
      include RHDL::DSL::Sequential

      input :clk
      input :din
      output :q

      sequential clock: :clk do
        q <= din
      end
    end

    class BehaviorHierarchyProducer < RHDL::HDL::Component
      input :clk
      input :src
      output :out

      instance :reg, BehaviorHierarchyLeafReg

      port :clk => [:reg, :clk]
      port :src => [:reg, :din]
      port [:reg, :q] => :out
    end

    class BehaviorHierarchyConsumer < RHDL::HDL::Component
      input :clk
      input :src
      output :out

      instance :reg, BehaviorHierarchyLeafReg

      port :clk => [:reg, :clk]
      port :src => [:reg, :din]
      port [:reg, :q] => :out
    end

    class BehaviorHierarchySiblingTop < RHDL::HDL::Component
      input :clk
      input :src
      output :producer_q
      output :consumer_q

      wire :producer_wire
      wire :consumer_wire

      instance :producer, BehaviorHierarchyProducer
      instance :consumer, BehaviorHierarchyConsumer

      port :clk => [:producer, :clk]
      port :src => [:producer, :src]
      port [:producer, :out] => :producer_wire

      port :clk => [:consumer, :clk]
      port :producer_wire => [:consumer, :src]
      port [:consumer, :out] => :consumer_wire

      behavior do
        producer_q <= producer_wire
        consumer_q <= consumer_wire
      end
    end

    def tick_behavior_component(component)
      component.set_input(:clk, 0)
      component.propagate
      component.set_input(:clk, 1)
      component.propagate
      component.set_input(:clk, 0)
      component.propagate
    end

    class BehaviorHierarchyBuffer < RHDL::HDL::Component
      input :src
      output :out
      wire :buffered

      instance :gate, BehaviorAndGate
      port :src => [[:gate, :a], [:gate, :b]]
      port [:gate, :y] => :buffered

      behavior do
        out <= buffered
      end
    end

    it 'settles direct sibling connections even when the consumer runs before the producer' do
      chain = Class.new(RHDL::HDL::Component) do
        input :src
        output :out
        instance :consumer, BehaviorHierarchyBuffer
        instance :producer, BehaviorHierarchyBuffer
        port :src => [:producer, :src]
        port [:producer, :out] => [:consumer, :src]
        port [:consumer, :out] => :out
      end.new('chain')

      [1, 0].each do |value|
        chain.set_input(:src, value)
        chain.propagate
        expect(chain.get_output(:out)).to eq(value)
      end
    end

    class BehaviorHierarchyResetReg < RHDL::HDL::Component
      include RHDL::DSL::Sequential

      input :clk
      input :rst
      input :din
      output :q
      sequential clock: :clk, reset: :rst, reset_values: { q: 0 } do
        q <= din
      end
    end

    it 'propagates an asynchronous reset through dependent combinational logic with the clock low' do
      top = Class.new(RHDL::HDL::Component) do
        input :clk
        input :rst
        input :src
        output :out
        wire :reg_q
        instance :reg, BehaviorHierarchyResetReg
        port :clk => [:reg, :clk]
        port :rst => [:reg, :rst]
        port :src => [:reg, :din]
        port [:reg, :q] => :reg_q

        behavior do
          out <= reg_q
        end
      end.new('reset_top')

      top.set_input(:src, 1)
      tick_behavior_component(top)
      expect(top.get_output(:out)).to eq(1)
      top.set_input(:rst, 1)
      top.propagate
      expect(top.get_output(:out)).to eq(0)
    end

    it 'settles the hierarchy only once when no register needs updating' do
      top = BehaviorHierarchySiblingTop.new('idle_top')
      allow(top).to receive(:stabilize_component_hierarchy).and_call_original

      top.set_input(:src, 1)
      top.propagate

      expect(top).to have_received(:stabilize_component_hierarchy).with(top, max_iterations: anything).once
      expect(top.get_output(:producer_q)).to eq(0)
    end

    it 'reuses static expressions per instance without freezing wire or register values' do
      cached = BehaviorHierarchySiblingTop.new('cached').cache_combinational_behavior!(static_expressions: true)
      other = BehaviorHierarchySiblingTop.new('other').cache_combinational_behavior!(static_expressions: true)
      reference = BehaviorHierarchySiblingTop.new('reference')
      allow(RHDL::DSL::Sequential::SequentialContext).to receive(:new).and_call_original

      [1, 0, 0, 1, 1, 0].each do |bit|
        [reference, cached, other].each do |top|
          top.set_input(:src, top.equal?(other) ? 0 : bit)
          tick_behavior_component(top)
        end
        %i[producer_q consumer_q].each do |signal|
          expect(cached.get_output(signal)).to eq(reference.get_output(signal))
          expect(other.get_output(signal)).to eq(0)
        end
      end
      # Two sequential blocks per hierarchy, built once in each cached
      # component and on each of the six rising edges in the reference.
      expect(RHDL::DSL::Sequential::SequentialContext).to have_received(:new).exactly(16).times
    end

    it 'reuses settled wire-only behavior while still sampling all clock edges' do
      top = BehaviorHierarchySiblingTop.new('cached_top')
      top.cache_combinational_behavior!
      top.propagate
      allow(top).to receive(:execute_behavior).and_call_original
      top.propagate
      expect(top).not_to have_received(:execute_behavior)

      top.out_set(:producer_q, 1)
      top.propagate
      expect(top.get_output(:producer_q)).to eq(0)

      top.set_input(:src, 1)
      tick_behavior_component(top)
      expect(top.get_output(:producer_q)).to eq(1)
      expect(top.get_output(:consumer_q)).to eq(0)
      tick_behavior_component(top)
      expect(top.get_output(:consumer_q)).to eq(1)
    end

    it 'samples sequential descendants across sibling composites before any update' do
      top = BehaviorHierarchySiblingTop.new('hier_top')

      top.set_input(:src, 1)
      tick_behavior_component(top)

      expect(top.get_output(:producer_q)).to eq(1)
      expect(top.get_output(:consumer_q)).to eq(0)

      tick_behavior_component(top)

      expect(top.get_output(:producer_q)).to eq(1)
      expect(top.get_output(:consumer_q)).to eq(1)
    end
  end

  describe 'Backwards compatibility' do
    # Test that existing components with propagate() still work
    class TraditionalGate < RHDL::HDL::Component
      def setup_ports
        input :a
        input :b
        output :y
      end

      def propagate
        out_set(:y, in_val(:a) & in_val(:b))
      end
    end

    it 'still visits custom propagation methods when caching combinational DSL blocks' do
      top = BehaviorHierarchySiblingTop.new('cached_top')
      gate = TraditionalGate.new('custom')
      top.add_subcomponent(:custom, gate)
      allow(gate).to receive(:propagate).and_call_original
      top.cache_combinational_behavior!
      2.times { top.propagate }
      expect(gate).to have_received(:propagate).twice
    end

    it 'traditional propagate still works' do
      gate = TraditionalGate.new('trad')

      gate.set_input(:a, 1)
      gate.set_input(:b, 1)
      gate.propagate
      expect(gate.get_output(:y)).to eq(1)

      gate.set_input(:a, 1)
      gate.set_input(:b, 0)
      gate.propagate
      expect(gate.get_output(:y)).to eq(0)
    end
  end

  describe 'Mixed port definitions' do
    # Test that class-level port_* and instance-level input/output work together
    class MixedPortComponent < RHDL::HDL::Component
      input :a, width: 8
      input :b, width: 8
      output :y, width: 8

      behavior do
        y <= a + b
      end
    end

    it 'supports both port definition styles' do
      comp = MixedPortComponent.new('mixed')
      expect(comp.inputs.keys).to include(:a, :b)
      expect(comp.outputs.keys).to include(:y)

      comp.set_input(:a, 10)
      comp.set_input(:b, 20)
      comp.propagate
      expect(comp.get_output(:y)).to eq(30)
    end
  end

  describe 'IR generation' do
    it 'generates IR assigns from behavior block' do
      result = BehaviorAndGate.send(:behavior_to_circt_assigns)
      ir_assigns = result[:assigns]
      expect(ir_assigns.length).to eq(1)
      expect(ir_assigns[0].target).to eq(:y)
      expect(ir_assigns[0].expr).to be_a(RHDL::Codegen::CIRCT::IR::BinaryOp)
      expect(ir_assigns[0].expr.op).to eq(:&)
    end

    it 'generates complete IR module definition' do
      ir = BehaviorFullAdder.to_flat_circt_nodes
      expect(ir).to be_a(RHDL::Codegen::CIRCT::IR::ModuleOp)
      expect(ir.ports.length).to eq(5)
      expect(ir.assigns.length).to eq(2)
    end
  end
end
