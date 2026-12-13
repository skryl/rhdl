# HDL Combinational Logic Components
# Leading Zero Count

module RHDL
  module HDL
    # Leading Zero Count - counts leading zeros in input
    class LZCount < Component
      parameter :width, default: 8
      parameter :out_width, default: -> { Math.log2(@width + 1).ceil }

      input :a, width: :width
      output :count, width: :out_width
      output :all_zero

      behavior do
        w = param(:width)
        bits = param(:out_width)
        # More significant set bits take precedence. Every decision is a
        # hardware mux, including during synthesis.
        result = lit(w, width: bits)
        w.times do |i|
          result = mux(a[i], lit(w - i - 1, width: bits), result)
        end
        count <= result
        all_zero <= (a == lit(0, width: w))
      end
    end
  end
end
