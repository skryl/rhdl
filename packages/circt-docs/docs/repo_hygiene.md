# Repository Hygiene

## Hygiene Checks

Run either command from the [workspace root](circt.md#set-up-the-workspace).

```bash
bundle exec rhdl hygiene
# or
bundle exec rake hygiene:check
```

The hygiene task validates:

1. `.gitmodules` and gitlink parity.
2. Package-local `.gitignore` rules for Rust builds, web dependencies and test output.
3. No tracked ephemeral probe/test-run files.
4. Shared-asset symlink policy for duplicated Apple2/MOS6502 software assets.
5. Obsolete namespace and require checks in the Ruby SDK and example gems.

## Shared Asset Policy (Apple2/MOS6502)

For known identical software artifacts, Apple2 files are canonical and MOS6502
paths should be symlinks to those canonical files.

Configured mapping lives in:

- `config/hygiene_allowlist.yml` under `shared_symlinks`.

## Intentional Duplicates

Some duplicate content is intentional and allowlisted:

1. Diagram outputs under `diagrams/component/**` and `diagrams/hierarchical/**`.
2. Generated web config module pairs (`*.ts` and `*.mjs`).
