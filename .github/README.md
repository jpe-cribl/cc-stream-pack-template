# `.github/` — workflow callers for Cribl packs

Most workflows in this directory call reusable workflows from shared org
repositories. `test.yml` also builds and verifies the PR pack artifact, then
calls the local `e2e.yml` workflow to test that artifact.

## Installation

These caller workflows are copied when a pack is scaffolded from the template.
Shared CI scripts are checked out under `.gh-shared/` in CI.

The template is a Stream pack, so keep `pack_type` set to `stream`. Change it
to `edge` only when scaffolding an Edge pack:

```yaml
with:
  pack_type: stream   # use edge for Cribl Edge packs
```

## Usage

| File | Runs on | Calls |
| --- | --- | --- |
| `ci-gate.yml` | PR opened, synchronized, or reopened | `_ci-gate.yml` in `JacobPEvans/.github`; reports `gate / Merge Gate` |
| `test.yml` | Every PR; push to `main` | `cribl-pack-test.yml` in `jpe-cribl/.github`, then builds and verifies the pack artifact; calls `e2e.yml` for PRs |
| `e2e.yml` | Called by `test.yml` for every PR | Installs the verified `.crbl` artifact and tests packaged samples through Pack routes |
| `pack-release.yml` | Tag `vX.Y.Z`, or `vX.Y.Z-RC<n>` / `vX.Y.Z-TC<n>` | `cribl-pack-release.yml` in `jpe-cribl/.github`; not run on the template |
| `release.yml` | Push to `main`; PR lifecycle events | `_release.yml` in `JacobPEvans/.github`; not run on the template |
| `review-thread-resolver.yml` | PR synchronized; PR review submitted | `review-thread-resolver.yml` in `JacobPEvans/.github-ai` |

Packs keep only the callers they use.

## Updating shared workflow inputs

Adding or renaming an input can affect every consumer pack. Keep input defaults
backward compatible whenever possible.

## Pinning external actions

Per [`SECURITY.md`](https://github.com/JacobPEvans/.github/blob/main/SECURITY.md):

- Trusted (`actions/*`, `pnpm/action-setup`, `softprops/action-gh-release`):
  full commit SHA pins with a comment naming the release tag (`# vX.Y.Z`)
- Untrusted (everything else): SHA pins. Renovate (per the org's
  `renovate.json`) auto-converts version tags to SHA on first run.
