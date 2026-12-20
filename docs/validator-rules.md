# Validator rules

Non-negotiable structural rules for Cribl packs.
The CI `validate` job runs the shared `scripts/validate-pack-structure.sh` from
`jpe-cribl/.github/scripts/` (checked out to `.gh-shared/` in CI) to enforce the
machine-checkable subset; the rest are conventions to follow.

| Rule | What it means | Enforced by |
| --- | --- | --- |
| Pack ID format | `cc-edge-<source>-io` for Edge, `cc-stream-<source>-io` for Stream | CI (warning) |
| No pipeline named `main` | All pipelines must have descriptive names | `routes.test.ts` |
| All routes use `output: __group` | Never `input_id` (breaks on source rename) | `routes.test.ts` + CI (warning) |
| Default catch-all route | Exactly one enabled `id: default` route, last in order, with filter `"true"`, `final: true`, and a `passthru` or `devnull` pipeline | `routes.test.ts` |
| All sources have `metadata.datatype` | So route filters can match | Convention; verify locally |
| Filters must be dynamic | Never literal `false` / `0` | `routes.test.ts` |
| No hardcoded paths | Use environment variables (`$MY_LOG_PATH`) | Code review |
| No hardcoded credentials | Use Cribl secrets | Code review |
| PII fields masked | `email`, `username`, `*_id`, `src_ip`, etc. before destinations | Code review |

## Running the deep validator locally

```sh
make build      # produces <pack-name>-<version>.crbl
```

Run the deep structural validator of your choice against the `.crbl` file.
`make validate` builds the pack and prints a reminder to run it.
