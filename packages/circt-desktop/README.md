# CIRCT desktop simulator

This Electrobun application serves a verified copy of the web simulator.
Its type check and packaging tests run without board files or a web checkout.

```sh
bun install --frozen-lockfile
bun run typecheck
bun run test
```

Prepare the web simulator with `bundle exec rake web:check` in the RHDL
workspace. The desktop build looks for a sibling `circt-web/` checkout.
Set `CIRCT_WEB_ROOT` to another web checkout's absolute path if needed.

```sh
bun run scripts/prebuild.ts
bun run build:dev
```

Electrobun also runs the prebuild script during packaging. It invokes
`bun run verify:bundle` in the web project. A missing or stale bundle
triggers `bun run build:prod` and another verification. Only a successful
verification allows the build to replace `src/simulator/` from `dist/`.
Make simulator changes in the web checkout.
