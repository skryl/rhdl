# Ruby examples for CIRCT

The `circt-examples` gem installs seven boards and loads each one on first
use. Each board also has its own gem with the full Ruby implementation.
These gems target the development version `0.1.0.pre.1` of the
[Ruby SDK](../circt-rb/README.md).

## Try the educational CPU

Use Ruby 3.1 or newer. CI uses Ruby 3.3. The SDK bundle builds the
`fiddle` extension, which needs a C compiler, Make and libffi headers
(`build-essential libffi-dev` on Debian or Ubuntu). Keep `circt-rb`,
`circt-host` and `circt-runtime` beside `circt-rb-examples` with Git
symlinks enabled. Run the following from the workspace root.

```sh
cd packages/circt-rb-examples
bundle install
ruby ../circt-rb/test/packages.rb
```

Save this as `cpu.rb` and run `bundle exec ruby cpu.rb`. The example uses
the Ruby interpreter and needs no compiler or external ROM.

```ruby
require 'circt/examples/cpu8'

cpu = CIRCT::Examples::CPU8::Harness.new(memory_contents: [0xA0, 5, 0xF0])
cpu.step
puts cpu.acc # 5
```

For the umbrella gem, use `require 'circt/examples'` and the same constants.
To depend on just one board during development, use these paths in a
Gemfile beside the `circt-rb` and `circt-rb-examples` directories.

```ruby
source 'https://rubygems.org'
gem 'circt-components', '= 0.1.0.pre.1', path: 'circt-rb/gems', glob: '*/*.gemspec'
gem 'circt-cpu8', '= 0.1.0.pre.1', path: 'circt-rb-examples/gems/circt-cpu8'
```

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
[pinned CIRCT tools](../circt-rb/README.md#compile-and-simulate).
The AO486 and SPARC64 gems depend on the full SDK because they import RTL.

Supply ROMs, disk images, and reference RTL separately. The importer examples
use the workspace's [examples directory](../../examples)
for reference sources and optional patch profiles.
Set `CIRCT_EXAMPLES_ROOT` before requiring a gem to select a
different examples directory. You can also pass source paths directly, as
shown in the [AO486](gems/circt-ao486) and [SPARC64](gems/circt-sparc64)
examples. Generated designs and simulator build caches stay in the workspace.

## Development

The workspace Gemfile and `bundle exec rake packages:check` test all 25
Ruby gems. This package's Gemfile focuses on the boards and their SDK.
The standalone check above builds local gems in strict mode and runs
[the installed tests](test/installed.rb) with no compiler on `PATH`.
It checks the installed payload and declared dependencies, exercises each
simulation or importer, and checks the legacy and public namespaces.

In the full workspace, the existing `examples/*` commands, utilities,
and relative require paths use the same Ruby files through compatibility
links. The board gems contain the reusable
models and importers. CLI launchers, benchmarks, reference submodules and
test fixtures stay in the workspace. See the
[board guides](../circt-docs/docs/overview.md)
for the runners and simulation commands.

To build an individual gem with RubyGems, start at the workspace root.

```sh
cd packages/circt-rb-examples/gems/circt-cpu8
gem build --strict --output /tmp/circt-cpu8.gem circt-cpu8.gemspec
```

If you already installed the SDK and all eight example gems into an isolated
`GEM_HOME` and `GEM_PATH`, run `ruby packages/circt-rb-examples/test/installed.rb`
from the workspace root outside Bundler.
