# circt-sim-rust

CIRCT simulation with the Rust interpreter, JIT and native compiler.

Before requiring the plugin, install Rust and build the desired engine in
a writable gem installation. Use `bundle exec` in a Bundler application.

```sh
circt-native build rust interpreter
```

Choose `jit`, `compiler` or `all` in place of `interpreter` to build other
engines. The plugin probes for the libraries when loaded. Requiring it
never invokes Cargo.

```ruby
require 'circt/sim/rust'
```

Use the same SDK version for all CIRCT Ruby packages. See the
[SDK guide](https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-rb)
for development setup, examples and compiler prerequisites.
