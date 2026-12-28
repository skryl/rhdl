# circt-sparc64

SPARC64 RTL importer and component loader.

```ruby
require 'circt/examples/sparc64'

importer = CIRCT::Examples::SPARC64::Import::SystemImporter.new(
  reference_root: 'rtl', top_file: 'W1.v'
)
p importer.resolve_sources.fetch(:closure_modules)
```

Supply your own RTL sources. Set `CIRCT_EXAMPLES_ROOT` to a workspace's
`examples/` directory to use its reference tree and patch profiles.
Source discovery works without a compiler. Full import requires the pinned CIRCT tools.
