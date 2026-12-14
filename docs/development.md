# Local development

## Requirements

- Node.js 20+ (LTS recommended)
- pnpm 10+
- Docker (for the local Cribl test container)

Install Node + pnpm via your package manager of choice. Common paths:

```sh
# macOS via Homebrew
brew install node pnpm

# Linux via the pnpm standalone installer
curl -fsSL https://get.pnpm.io/install.sh | sh -

# Or via Corepack (ships with Node 16+)
corepack enable pnpm
```

## First-time setup

```sh
git clone https://github.com/<owner>/cc-stream-<pack>-io.git
cd cc-stream-<pack>-io
make install            # pnpm install in tests/ (test dependencies only)
```

Git hooks come from the Nix dev shell, not from `make install`. Enter it
(`nix develop` or direnv), then run `lefthook install` once per worktree.
Biome and lefthook come from nixpkgs. Pre-commit Biome auto-format fires on
every `git commit` going forward.

## Iterating

```sh
make validate           # build + validate structure, secrets, .crbl (no Docker)
make docker-up          # start cribl/cribl test container
make test               # vitest run (auto-discovers fixtures)
make lint               # biome check
make format             # biome format --write
make typecheck          # tsc --noEmit
make docker-down        # stop cribl
make clean              # purge node_modules, .crbl artifacts, container state
```

`make validate` needs `jq`, `yq`, `gitleaks` and `tar` — all preinstalled in
the Nix dev shell above. See [`validator-rules.md`](validator-rules.md) for
what it checks.

## Skipping the pre-commit hook

```sh
LEFTHOOK=0 git commit -m "..."
```

Use sparingly — CI runs the same checks and will catch what you skipped.

## Optional: Nix devShell

If you use Nix, the org's typescript devShell pins the toolchain (Node, pnpm,
TypeScript, Biome) so it's identical across machines:

```sh
nix develop github:JacobPEvans/nix-devenv?dir=shells/typescript
```

Or via direnv:

```sh
direnv allow            # uses flake.nix at the repo root
```

This is purely optional — the standard `brew`/`apt`/`corepack` install path
above works equally well.
