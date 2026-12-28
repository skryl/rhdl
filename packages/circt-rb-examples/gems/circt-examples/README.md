# circt-examples

Ruby hardware examples for CIRCT.

```ruby
require 'circt/examples'

p CIRCT::Examples::MOS6502::Assembler.new.assemble('LDA #$2A') # [169, 42]
```

The umbrella gem installs seven boards and loads their implementations on first use.
You can also install and require just one, for example `circt-gameboy` with
`require 'circt/examples/gameboy'`. ROMs and reference RTL are external inputs.
