#!/usr/bin/env bash
#
# Validator teeth — proves every `make validate` check fails when it should.
#
# Usage: scripts/validate-teeth.sh
#
# For each case directory under tests/fixtures/validator/ (except `_base`
# style helpers), the script:
#   1. copies the pack into a temp dir (tracked + untracked-not-ignored files
#      only — never .git, .tools, node_modules, or .crbl artifacts)
#   2. overlays the case files on top and applies the case's delete.txt
#      removals, producing a deliberately broken pack copy
#   3. runs the validator (or, for the secrets case, the secret scan) against
#      the copy and asserts it FAILS with the diagnostic listed in the case's
#      expected-error.txt
#
# Case metadata (never overlaid into the pack copy):
#   expected-error.txt  substring that must appear in the failure output
#   delete.txt          optional; one pack-relative path per line to remove
#
# The secrets-detected case is the exception: its broken copy is checked with
# scripts/secret-scan.sh instead of the validator, which is exactly how the
# .gitleaks.toml allowlist for the fixture's in-repo path stays honest — the
# same config must flag the same token anywhere outside that path.
#
# A pristine copy must PASS first; otherwise every case below would pass
# vacuously and the run aborts.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FIXTURES_DIR="$ROOT/tests/fixtures/validator"
VALIDATOR="$SCRIPT_DIR/validate-pack.sh"
SECRET_SCAN="$SCRIPT_DIR/secret-scan.sh"

if [[ ! -d $FIXTURES_DIR ]]; then
	echo "ERROR: teeth fixtures not found: $FIXTURES_DIR" >&2
	exit 2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/validate-teeth-XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

FAILURES=0
CASES=0
teeth_ok() {
	printf '  teeth ok: %s\n' "$*"
}
teeth_fail() {
	printf 'ERROR: teeth: %s\n' "$*"
	FAILURES=$((FAILURES + 1))
}

copy_pack() {
	local dest="$1" f rel
	mkdir -p "$dest"
	while IFS= read -r f; do
		rel="${f#"./"}"
		mkdir -p "$dest/$(dirname "$rel")"
		cp "$ROOT/$f" "$dest/$rel"
	done < <(git -C "$ROOT" ls-files -co --exclude-standard)
}

# --- sanity: a pristine copy must pass --------------------------------------

base="$TMP_DIR/base"
copy_pack "$base"
if bash "$VALIDATOR" "$base" >/dev/null 2>&1; then
	teeth_ok "pristine pack copy passes the validator"
else
	teeth_fail "pristine pack copy FAILS the validator — cases below would pass vacuously; fix the pack first"
	printf '%s\n' "---- validator output on pristine copy ----"
	bash "$VALIDATOR" "$base" 2>&1 | grep '^ERROR:'
fi

# --- cases -------------------------------------------------------------------

for case_dir in "$FIXTURES_DIR"/*/; do
	name="$(basename "$case_dir")"
	[[ $name == _* ]] && continue
	CASES=$((CASES + 1))

	work="$TMP_DIR/case-$name"
	copy_pack "$work"

	while IFS= read -r f; do
		rel="${f#"./"}"
		[[ -z $rel ]] && continue
		mkdir -p "$work/$(dirname "$rel")"
		cp "$case_dir$f" "$work/$rel"
	done < <(cd "$case_dir" && find . -type f ! -name expected-error.txt ! -name delete.txt)

	if [[ -f "$case_dir/delete.txt" ]]; then
		while IFS= read -r rel; do
			[[ -n $rel ]] && rm -f "$work/$rel"
		done <"$case_dir/delete.txt"
	fi

	expected="$(cat "$case_dir/expected-error.txt")"

	if [[ $name == secrets-detected ]]; then
		out="$(bash "$SECRET_SCAN" "$work" 2>&1)" && found=0 || found=1
		if [[ $found -eq 0 ]]; then
			teeth_fail "$name: secret scan unexpectedly passed"
		elif [[ $out == *"$expected"* ]]; then
			teeth_ok "$name — secret scan fails as expected"
		else
			teeth_fail "$name: secret scan failed but without the expected diagnostic ('$expected'); output:"
			printf '%s\n' "$out"
		fi
		continue
	fi

	out="$(bash "$VALIDATOR" "$work" 2>&1)" && found=0 || found=1
	if [[ $found -eq 0 ]]; then
		teeth_fail "$name: validator unexpectedly passed (expected failure naming '$expected')"
	elif [[ $out == *"$expected"* ]]; then
		teeth_ok "$name — validator fails as expected"
	else
		teeth_fail "$name: validator failed but without the expected diagnostic ('$expected'); output:"
		printf '%s\n' "$out"
	fi
done

if [[ $FAILURES -gt 0 ]]; then
	echo "Validator teeth FAILED: $FAILURES of $CASES case(s) did not fail as expected."
	exit 1
fi
echo "Validator teeth OK: all $CASES case(s) fail exactly when they should."
