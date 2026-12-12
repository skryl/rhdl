# HDL Combinational Logic Components
# Bit Reverser

module RHDL
  module HDL
    # Bit Reverser
    class BitReverse < Component
      parameter :width, default: 8

      input :a, width: :width
      output :y, width: :width

      behavior do
        y <= cat(*port_width(:a).times.map { |i| a[i] })
      end
    end
  end
end
