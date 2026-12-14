#!/usr/bin/env bash
#
# Validator self-test — proves every check in scripts/validate-pack.sh fails
# when it should.
#
# Derives deliberately broken packs at runtime from the valid fixture in
# tests/fixtures/validator/base/ (one mutation per case, so each run proves
# exactly one check trips — and that nothing else over-fires), runs the
# validator against each, and asserts the expected failure message appears.
# A control case runs the untouched fixture through a complete .crbl and
# asserts the validator passes it.
#
# `make validate` runs this after the real checks, so local runs and CI both
# exercise the proof on every change to the validator or its fixtures.
#
# Usage: bash tests/validator-selftest.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VALIDATOR="$TEMPLATE_ROOT/scripts/validate-pack.sh"
BASE="$TEMPLATE_ROOT/tests/fixtures/validator/base"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/validator-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

FAILURES=0

note_failure() {
	echo "selftest FAIL: $*"
	FAILURES=$((FAILURES + 1))
}

# new_case <name> — copy the valid base fixture into a fresh case dir.
new_case() {
	local name="$1"
	rm -rf "${TMP:?TMP not set}/$name"
	cp -r "$BASE" "$TMP/$name"
	echo "$TMP/$name"
}

# pack_crbl <case-dir> <out.crbl> [omit-list] — pack the fixture the way
# `make build` does; omit-list is an optional comma-separated subset of the
# INCLUDE entries to leave out of the tarball.
pack_crbl() {
	local dir="$1" out="$2" omit="${3:-}"
	local -a include=(data default package.json README.md)
	if [[ -n $omit ]]; then
		local -a kept=()
		local entry skip
		for entry in "${include[@]}"; do
			skip=0
			[[ ",$omit," == *",$entry,"* ]] && skip=1
			((skip)) || kept+=("$entry")
		done
		include=("${kept[@]}")
	fi
	(cd "$dir" && tar -czf "$out" "${include[@]}")
}

# expect_fail <name> <message-regex> — the case dir must already be mutated;
# the validator must exit nonzero, print exactly one FAIL line, and match the
# regex.
expect_fail() {
	local name="$1" pattern="$2" dir out rc n_fail
	dir="$TMP/$name"
	out="$TMP/$name.output"
	set +e
	bash "$VALIDATOR" --pack-root "$dir" --crbl "$TMP/$name.crbl" >"$out" 2>&1
	rc=$?
	set -e
	if ((rc == 0)); then
		note_failure "$name — validator exited 0, expected failure"
		return
	fi
	n_fail="$(grep -c '^FAIL:' "$out" || true)"
	if [[ $n_fail != 1 ]]; then
		note_failure "$name — expected exactly 1 FAIL line, got $n_fail:"
		sed 's/^/    /' "$out"
		return
	fi
	if ! grep -Eq "$pattern" "$out"; then
		note_failure "$name — output does not match /$pattern/:"
		sed 's/^/    /' "$out"
		return
	fi
	echo "selftest ok: $name"
}

# ---- cases -----------------------------------------------------------------

# 1. package.json missing a required field.
dir="$(new_case package-json-missing-field)"
jq 'del(.description)' "$dir/package.json" >"$dir/package.json.tmp" &&
	mv "$dir/package.json.tmp" "$dir/package.json"
pack_crbl "$dir" "$TMP/package-json-missing-field.crbl"
expect_fail package-json-missing-field 'package\.json missing required field\(s\): description'

# 2. route references a pipeline that does not exist.
dir="$(new_case route-missing-pipeline)"
sed -E 's/^(    pipeline: )passthrough$/\1ghost/' \
	"$dir/default/pipelines/route.yml" >"$dir/route.yml.tmp" &&
	mv "$dir/route.yml.tmp" "$dir/default/pipelines/route.yml"
pack_crbl "$dir" "$TMP/route-missing-pipeline.crbl"
expect_fail route-missing-pipeline \
	"route 'passthrough' references pipeline 'ghost' but .*conf\.yml does not exist"

# 3. lookup function references a file that is not in default/lookups/.
dir="$(new_case lookup-function-missing)"
cat >"$dir/default/pipelines/passthrough/conf.yml" <<'YAML'
output: default
streamtags: []
groups: {}
asyncFuncTimeout: 1000
description: References a lookup file that does not exist.
functions:
  - id: lookup
    filter: "true"
    disabled: false
    conf:
      matchMode: specific
      matchType: specific
      reloadPeriodSec: 60
      addToEvent: false
      inFields:
        - eventField: host
          lookupField: host
      ignoreCase: false
      file: missing_table.csv
      outFields:
        - lookupField: team
          eventField: team
YAML
pack_crbl "$dir" "$TMP/lookup-function-missing.crbl"
expect_fail lookup-function-missing \
	"pipeline 'passthrough' references lookup 'missing_table\.csv' but .*default/lookups/missing_table\.csv does not exist"

# 4. an eval expression references a missing lookup via C.Lookup(...).
dir="$(new_case lookup-expression-missing)"
cat >"$dir/default/pipelines/passthrough/conf.yml" <<'YAML'
output: default
streamtags: []
groups: {}
asyncFuncTimeout: 1000
description: References a lookup from an eval expression that does not exist.
functions:
  - id: eval
    filter: "true"
    disabled: false
    conf:
      add:
        - name: team
          value: "C.Lookup('missing_expr.csv', 'team').match(host) || 'none'"
YAML
pack_crbl "$dir" "$TMP/lookup-expression-missing.crbl"
expect_fail lookup-expression-missing \
	"references lookup 'missing_expr\.csv' but .*default/lookups/missing_expr\.csv does not exist"

# 5. a sample file does not parse.
dir="$(new_case sample-unparseable)"
printf '{ "broken":\n' >"$dir/data/samples/broken.json"
pack_crbl "$dir" "$TMP/sample-unparseable.crbl"
expect_fail sample-unparseable 'samples/broken\.json does not parse as JSON or NDJSON'

# 6. README missing a section the template README has.
dir="$(new_case readme-missing-section)"
grep -Fxv '## Usage' "$dir/README.md" >"$dir/README.md.tmp" &&
	mv "$dir/README.md.tmp" "$dir/README.md"
pack_crbl "$dir" "$TMP/readme-missing-section.crbl"
expect_fail readme-missing-section "README\.md missing required section '## Usage'"

# 7. packed .crbl missing a required file (packed without README.md).
dir="$(new_case crbl-missing-file)"
pack_crbl "$dir" "$TMP/crbl-missing-file.crbl" "README.md"
expect_fail crbl-missing-file "is missing required entry 'README\.md'"

# 8. credential-like string in a shipped file.
#    The key is fabricated for this fixture (not a real credential), shaped
#    so gitleaks' default aws-access-token rule fires.
dir="$(new_case secret-token)"
printf '{"note": "deliberately fake credential for validator selftest", "aws_key": "AKIAJ2PGS5ZBHXJM4Q6A"}\n' >"$dir/data/samples/token.json"
pack_crbl "$dir" "$TMP/secret-token.crbl"
expect_fail secret-token 'aws-access-token'

# 9. internal network address in a shipped file.
#    RFC 1918 addresses are reserved for examples; the custom rule in
#    .gitleaks.toml must flag them.
dir="$(new_case internal-address)"
printf '{"src_ip": "192.168.10.7"}\n' >"$dir/data/samples/internal_ip.json"
pack_crbl "$dir" "$TMP/internal-address.crbl"
expect_fail internal-address 'internal-network-address'

# 10. control — the untouched fixture with a complete .crbl must pass.
dir="$(new_case control-valid-pack)"
pack_crbl "$dir" "$TMP/control-valid-pack.crbl"
out="$TMP/control-valid-pack.output"
set +e
bash "$VALIDATOR" --pack-root "$dir" --crbl "$TMP/control-valid-pack.crbl" \
	>"$out" 2>&1
rc=$?
set -e
if ((rc != 0)); then
	note_failure "control-valid-pack — validator exited $rc on a valid pack:"
	sed 's/^/    /' "$out"
else
	echo "selftest ok: control-valid-pack"
fi

# 11. required README sections must stay in sync with the template README's
#     own "##" headings.
if ! diff -u \
	<(grep -E '^## ' "$TEMPLATE_ROOT/README.md" | sed -E 's/^## //') \
	<(bash "$VALIDATOR" --print-required-sections) >&2; then
	note_failure "readme-sections-sync — template README headings and the validator's REQUIRED_SECTIONS list differ"
else
	echo "selftest ok: readme-sections-sync"
fi

echo ""
if ((FAILURES > 0)); then
	echo "validator self-test FAILED: $FAILURES case(s). See scripts/validate-pack.sh and tests/fixtures/validator/."
	exit 1
fi
echo "validator self-test passed: every check fails on its broken fixture, and the valid fixture passes."
