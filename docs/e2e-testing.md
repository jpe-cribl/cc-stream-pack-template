# End-to-end testing

`e2e/run.ts` exercises the built `.crbl` artifact against a real Cribl Stream
routing engine. It installs that artifact through the management API, connects
the worker route to the installed Pack, sends every packaged sample from
`data/samples/` through the Pack's routes, and compares the output with the
matching `tests/fixtures/<pipeline>/<sample>.expected.json` fixture. Output
event counts must match exactly, and every expected field must match.

Run it locally after building the pack:

```sh
make build
node --experimental-strip-types e2e/run.ts "$(jq -r '.name + "-" + .version + ".crbl"' package.json)"
```

The E2E runner starts a `cribl/cribl` container and uses the input and
filesystem output definitions in `e2e/cribl/`. It does not install a separate
scenario pack or route sample events through a copied pipeline. The `.crbl`
under test supplies the Pack ID, sample data, pipelines, and Pack routes.

## CI

The `Test` workflow runs the shared lint, typecheck, and pipeline test suite,
builds a `.crbl` from the PR head commit, and uploads it under an artifact name
that includes that commit SHA. A later job downloads the named artifact and
checks that it is a readable Cribl archive. For every pull request, the
workflow then calls `e2e.yml`, which downloads that same artifact and runs the
end-to-end proof against it.

## Inspecting the instance before it's destroyed

Set `KEEP=1` to leave the container running for inspection:

```sh
KEEP=1 node --experimental-strip-types e2e/run.ts "$(jq -r '.name + "-" + .version + ".crbl"' package.json)"
```

The Cribl UI is available at <http://localhost:19000> (admin/admin). The next
run recycles the container; remove it manually with `docker rm -f cribl-e2e`.

GitHub-hosted runners do not expose the container to the network. Reproduce
locally with `KEEP=1` to inspect the same artifact and routing setup used by
CI.
