# CIRCT desktop simulator

This Electrobun application serves a verified copy of the
[web simulator](../circt-web).
Its type check and packaging tests run independently with [Bun](https://bun.sh/).

```sh
bun install --frozen-lockfile
bun run typecheck
bun run test
```

## Build the app

Start with the [workspace](../circt-workspace). Follow the
[desktop setup guide](../circt-docs/docs/web_simulator.md#desktop-app-electrobun)
to configure CIRCT and Emscripten. From the workspace root, generate the
board files and the Ruby terminal, then build the desktop app.

```sh
bundle exec rake web:mruby web:check
cd packages/circt-desktop
bun install --frozen-lockfile
bun run build:dev
```

The desktop build looks for the sibling `../circt-web` directory. For a
separate desktop checkout, set `CIRCT_WEB_ROOT` to the absolute path of the
prepared web project, such as `/path/to/rhdl/packages/circt-web`.

Electrobun runs [the prebuild hook](scripts/prebuild.ts) during packaging.
To test this step alone, run `bun run scripts/prebuild.ts`. The hook invokes
`bun run verify:bundle --desktop` in the web project. A missing or stale
bundle triggers `bun run build:prod` and another verification. Only a
successful verification allows the hook to replace `src/simulator/`
from `dist/`. Make simulator changes in the web checkout.
