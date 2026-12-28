# CIRCT web simulator

This Bun project provides the browser application, simulation workers,
checks for packaged assets and production bundle. It consumes the
[visualizer](../circt-visualizer) from the sibling package.

## Test the web UI independently

Install [Bun](https://bun.sh/). From the workspace root, run the
following commands. The `web/` compatibility link also opens this project.

```sh
cd packages/circt-web
bun install --frozen-lockfile
bun run typecheck
bun run test:short
bun run build:prod
```

These commands exercise the browser code, check the shipped simulator
binaries in unit tests and bundle the app and workers. Repeat the frozen
install after editing the visualizer. Loading the board presets also
requires the generated hardware plans, source bundles and software assets.

## Build and run the complete simulator

Follow the [workspace](../circt-workspace) setup instructions and the
[web simulator guide](../circt-docs/docs/web_simulator.md)
for the pinned CIRCT tools. Run these commands from the workspace root.

```sh
bundle exec rake web:check
(cd packages/circt-web && bun run verify:bundle)
bundle exec rake web:start
```

The `web:check` task checks the committed binaries against newly compiled
designs, generates fixtures and builds `packages/circt-web/dist/`. The
bundle verifier checks the entry point, workers, default inputs, execution
plans, checkpoints and WASM. To package the Ruby terminal for the
[desktop app](../circt-desktop), activate Emscripten
and run `bundle exec rake web:mruby web:check` before `bun run verify:bundle --desktop`
in the web directory.

Use `bun run test:med` here for Chromium coverage with available fixtures.
`bun run test:full` requires all optional fixtures in both the source and
production bundle. See the [test levels](../circt-docs/docs/web_simulator.md#run-tests)
for the required browser install and asset generation.

Tools that read board software or write documentation look for the
workspace two levels above this package. Set `CIRCT_WORKSPACE_ROOT` to
the workspace's absolute path to run them from another checkout. The
`desktop/` link points to the `../circt-desktop` sibling.
