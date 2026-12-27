# HDL Combinational Logic Components
# Population Count (count 1 bits)

module RHDL
  module HDL
    # Population Count (count 1 bits)
    class PopCount < Component
      parameter :width, default: 8
      parameter :out_width, default: -> { Math.log2(@width + 1).ceil }

      input :a, width: :width
      output :count, width: :out_width

      behavior do
        count <= port_width(:a).times.map { |i| a[i] }.reduce(:+)
      end
    end
  end
end
