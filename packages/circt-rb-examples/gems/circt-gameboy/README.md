# circt-gameboy

Game Boy hardware model and HDL loader.

```ruby
require 'circt/examples/gameboy'

timer = CIRCT::Examples::GameBoy::Timer.new('timer')
timer.set_input(:cpu_addr, 3)
timer.propagate
p timer.get_output(:cpu_do) # 248
```

Ruby simulation uses `circt-components`. For compilation or native simulation,
add the matching `circt` SDK and the pinned CIRCT tools. ROMs and other
software images are external inputs.

## Importing reference RTL

Install the matching `circt` SDK and supply a Game Boy reference tree under
`$CIRCT_EXAMPLES_ROOT/gameboy/reference`. The separate import entry point
loads the mixed Verilog/VHDL importer and runner without starting the
hand-written model.

```ruby
require 'circt'
require 'circt/examples/gameboy/import'

importer = CIRCT::Examples::GameBoy::Import::SystemImporter.new(output_dir: 'build/gb')
p importer.resolve_sources.fetch(:top)
```

Calling `importer.run` requires the pinned CIRCT tools and GHDL.
