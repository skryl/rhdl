# circt-mos6502

MOS 6502 CPU, assembler and simulation harness.

```ruby
require 'circt/examples/mos6502'

assembler = CIRCT::Examples::MOS6502::Assembler.new
p assembler.assemble('LDA #$2A') # [169, 42]
```

Ruby simulation uses `circt-components`. For compilation or native simulation,
add the matching `circt` SDK and the pinned CIRCT tools. ROMs and other
software images are external inputs.
