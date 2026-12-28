# HDL Combinational Logic Components
# Sign Extender

module RHDL
  module HDL
    # Sign Extender
    class SignExtend < Component
      parameter :in_width, default: 8
      parameter :out_width, default: 16

      input :a, width: :in_width
      output :y, width: :out_width

      behavior do
        bits = port_width(:a)
        extra = port_width(:y) - bits
        y <= (extra.positive? ? cat(a[bits - 1].replicate(extra), a) : a)
      end
    end
  end
end
