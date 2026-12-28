# circt-apple2

Apple II system and peripheral models.

```ruby
require 'circt/examples/apple2'

apple = CIRCT::Examples::Apple2::Apple2.new('apple2')
```

Ruby simulation uses `circt-components`. For compilation or native simulation,
add the matching `circt` SDK and the pinned CIRCT tools. ROMs and other
software images are external inputs.
