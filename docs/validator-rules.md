# Validator rules

Non-negotiable structural rules for Cribl packs.
`make validate` is the one validation command for packs built from this
template: it builds the pack, runs `scripts/validate-pack.sh`, and re-runs the
broken-fixture proof in `tests/validator-selftest.sh` — locally and in CI.
CI currently runs the shared `scripts/validate-pack-structure.sh` from
`jpe-cribl/.github/scripts/` (checked out to `.gh-shared/`); point the
`validate` job at `make validate` so local and CI run the same command.

| Rule | What it means | Enforced by |
| --- | --- | --- |
| Pack ID format | `cc-edge-<source>-io` for Edge, `cc-stream-<source>-io` for Stream | CI (warning) |
| package.json required fields | `name`, `version`, `description`, `author`, `tags` non-empty | `make validate` |
| Route pipelines exist | Every route's pipeline has `default/pipelines/<name>/conf.yml` | `routes.test.ts` + `make validate` |
| Lookup references resolve | Lookup `conf.file` and `C.Lookup('...')` refs exist in `default/lookups/` | `make validate` |
| Samples parse | Every file in `data/samples/` parses as JSON or NDJSON | `make validate` |
| README sections | The template README's `##` sections are present | `make validate` |
| `.crbl` completeness | The packed artifact contains the required entries | `make validate` |
| No secrets or internal addresses in shipped files | gitleaks default rules + the `internal-network-address` rule (`.gitleaks.toml`) over `default/`, `data/`, `package.json`, `README.md`, `LICENSE` | `make validate` |
| No pipeline named `main` | All pipelines must have descriptive names | `routes.test.ts` |
| All routes use `output: __group` | Never `input_id` (breaks on source rename) | `routes.test.ts` + CI (warning) |
| All sources have `metadata.datatype` | So route filters can match | Convention; verify locally |
| Filters must be dynamic | Never literal `false` / `0` | `routes.test.ts` |
| No hardcoded paths | Use environment variables (`$MY_LOG_PATH`) | Code review |
| No hardcoded credentials | Use Cribl secrets | `make validate` (gitleaks) + code review |
| PII fields masked | `email`, `username`, `*_id`, `src_ip`, etc. before destinations | Code review |

## Running the validator

```sh
make validate
```

Needs `jq`, `yq`, `gitleaks`, `tar` (all in the dev shell; no Node or Docker).
To validate a specific pack root or artifact:

```sh
bash scripts/validate-pack.sh --pack-root <dir> --crbl <file>.crbl
```

`tests/validator-selftest.sh` derives one deliberately broken pack per rule
from `tests/fixtures/validator/base/` and asserts the validator fails on each
with the expected message (and passes the untouched fixture) — `make validate`
runs it after the real checks, so the proof itself is exercised on every run.
