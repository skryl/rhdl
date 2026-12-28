# Ruby examples for CIRCT

Add a single board gem to your Gemfile to use that design. The umbrella
`circt-examples` gem installs all seven boards and loads each one on first
use. The implementation lives in each gem's `lib/` directory, so installing
one board does not require a checkout of the other examples.

```ruby
# Gemfile
gem 'circt-cpu8', '= 0.1.0.pre.1'
```

```ruby
require 'circt/examples/cpu8'

cpu = CIRCT::Examples::CPU8::Harness.new(memory_contents: [0xA0, 5, 0xF0])
cpu.step
puts cpu.acc # 5
```

For the umbrella gem, use `require 'circt/examples'` and the same constants.

| Gem | Require path | Example under `CIRCT::Examples` |
| --- | --- | --- |
| [circt-cpu8](gems/circt-cpu8) | `circt/examples/cpu8` | `CPU8::Harness` |
| [circt-mos6502](gems/circt-mos6502) | `circt/examples/mos6502` | `MOS6502::Assembler` |
| [circt-apple2](gems/circt-apple2) | `circt/examples/apple2` | `Apple2::Apple2` |
| [circt-gameboy](gems/circt-gameboy) | `circt/examples/gameboy` | `GameBoy::Gameboy` |
| [circt-riscv](gems/circt-riscv) | `circt/examples/riscv` | `RISCV::CPU`, `RISCV::Pipeline::CPU` |
| [circt-ao486](gems/circt-ao486) | `circt/examples/ao486` | `AO486::Import::CpuImporter` |
| [circt-sparc64](gems/circt-sparc64) | `circt/examples/sparc64` | `SPARC64::Import::SystemImporter` |

## What each gem needs

The five hand-written designs depend on `circt-components` and can run Ruby
simulation without a CIRCT installation. To compile a design, use a native
harness, or load a generated Game Boy tree, also install and require the
matching `circt` SDK. The [Game Boy importer](gems/circt-gameboy) has a
separate `circt/examples/gameboy/import` entry point. Compilation needs the
pinned CIRCT tools. The AO486 and SPARC64 gems depend on the full SDK
because they import RTL.

Supply ROMs, disk images, and reference RTL separately. The importer examples
use the workspace's `examples/` directory for reference sources and optional
patch profiles. Set `CIRCT_EXAMPLES_ROOT` before requiring a gem to select a
different examples directory. You can also pass source paths directly, as
shown in the [AO486](gems/circt-ao486) and [SPARC64](gems/circt-sparc64)
examples. Generated designs and simulator build caches stay in the workspace.

## Development

Use the root Gemfile to work on the SDK and boards together. The existing
`examples/*` commands, utilities, and relative require paths use the same
Ruby files through compatibility links. The board gems contain the reusable
models and importers. CLI launchers, benchmarks, reference submodules and
test fixtures stay in the development checkout.

Build an individual gem from its directory with RubyGems.

```sh
cd packages/circt-rb-examples/gems/circt-cpu8
gem build --strict --output /tmp/circt-cpu8.gem circt-cpu8.gemspec
```

With the SDK and all eight example gems installed in an isolated
`GEM_HOME` and `GEM_PATH`, run the following from the workspace root
outside Bundler.

```sh
ruby packages/circt-rb-examples/test/installed.rb
```

The test starts a fresh Ruby process per gem in a temporary directory with
no compiler on `PATH`. It checks the installed payload and activated
dependencies, exercises each simulation or importer, and verifies that the
umbrella loads the same modules through the legacy and public namespaces.
