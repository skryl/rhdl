# circt-ao486

AO486 Verilog system and CPU importers.

```ruby
require 'circt/examples/ao486'

importer = CIRCT::Examples::AO486::Import::CpuImporter.new(
  source_path: 'rtl/ao486/ao486.v', output_dir: 'build'
)
importer.stage_verilog(workspace: 'staged')
```

Supply your own RTL sources. Set `CIRCT_EXAMPLES_ROOT` to a workspace's
`examples/` directory to use its reference tree and patch profiles.
Source discovery works without a compiler. Full import requires the pinned CIRCT tools.
