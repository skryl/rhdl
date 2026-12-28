# circt-cpu8

Educational 8-bit CPU and simulation harness.

```ruby
require 'circt/examples/cpu8'

cpu = CIRCT::Examples::CPU8::Harness.new(memory_contents: [0xA0, 5, 0xF0])
cpu.step
p cpu.acc # 5
```

Ruby simulation uses `circt-components`. For compilation or native simulation,
add the matching `circt` SDK and the pinned CIRCT tools. ROMs and other
software images are external inputs.
