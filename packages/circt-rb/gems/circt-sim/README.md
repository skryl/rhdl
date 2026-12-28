# circt-sim

Plugin registry, reusable models and signal-level simulation sessions.

```ruby
require 'circt/sim'
```

Use the same SDK version for all CIRCT Ruby packages. See the
[SDK guide](https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-rb)
for development setup, examples and compiler prerequisites.

## Optional native engines

Install the matching simulation gem and a Rust toolchain. Run the build
explicitly in a writable gem installation before requiring the plugin.
From a Bundler application, prefix the command with `bundle exec`.

```sh
circt-native build rust interpreter
circt-native build gates interpreter
```

The first command builds the interpreter from circt-sim-rust. The second builds
the gate interpreter from circt-sim-gates. Replace `interpreter` with `jit`,
`compiler` or `all` for other configurations. The command uses each engine's
locked Cargo dependencies and writes the shared library inside the installed
plugin. It never installs a Rust toolchain. Restart an existing Ruby session
after a build so the plugin detects the new library.
