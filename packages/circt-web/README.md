# CIRCT web simulator

This Bun project owns the browser application, simulation workers, fixture
checks and production bundle. The workspace's `web/` link opens this directory.
Keep the `circt-visualizer/` checkout alongside this project. Bun installs
that package locally for both the main bundle and the schematic worker.

```sh
bun install --frozen-lockfile
bun run typecheck
bun run test:short
```

Run `bundle exec rake web:check` from the RHDL workspace root to generate
the design fixtures, check the committed simulator binaries and build
`dist/`. With those inputs in place, rebuild the UI with `bun run build:prod`
and run `bun run verify:bundle` here. The verifier checks the entry point,
workers, default inputs, execution plans, checkpoints and WASM against
the source checkout. Desktop packaging uses `bun run verify:bundle --desktop`
to require a complete Ruby terminal too. To include that terminal, activate
Emscripten and run `bundle exec rake web:mruby web:check` from the workspace
root.

Use `bun run test:med` for Chromium coverage with available fixtures.
`bun run test:full` requires the complete set of optional fixtures in
both the source and production bundle. See the workspace testing guide
for asset generation.

Tools that read board software or write documentation resolve the RHDL
workspace two levels above this package. Set `CIRCT_WORKSPACE_ROOT` to
the absolute path of that workspace when using an external checkout.
