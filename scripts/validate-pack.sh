#!/usr/bin/env bash
#
# Self-contained validator for Cribl packs built from this template.
#
# `make validate` runs this against the pack root, then runs
# tests/validator-selftest.sh, which derives deliberately broken packs from
# tests/fixtures/validator/base/ and proves every check below fails on them.
#
# Checks (each failure names the offending file and field):
#   1. package.json has non-empty name, version, description, author, tags
#   2. every route in default/pipelines/route.yml points at an existing
#      default/pipelines/<name>/conf.yml
#   3. every lookup reference (a lookup function's conf.file, or a
#      C.Lookup('...') call in an expression) resolves to a file in
#      default/lookups/
#   4. every file in data/samples/ parses as JSON or NDJSON
#   5. README.md contains the template README's "##" sections
#   6. the packed .crbl contains the required entries
#   7. gitleaks (default rules + the internal-network-address rule in
#      .gitleaks.toml) finds nothing in the files the pack ships
#
# Tools: jq, yq (mikefarah v4), tar, gitleaks — all in the template's Nix
# dev shell (flake.nix).
#
# Usage:
#   bash scripts/validate-pack.sh [--pack-root DIR] [--crbl FILE]
#                                 [--print-required-sections]
#
#   --pack-root    Pack root to validate (default: the template repo root).
#   --crbl         Packed artifact to inspect (default:
#                  <pack-root>/<name>-<version>.crbl — what `make build`
#                  produces).
#   --print-required-sections
#                  Print the required README sections, one per line. Used by
#                  tests/validator-selftest.sh to keep the list in sync with
#                  the template README.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GITLEAKS_CONFIG="$TEMPLATE_ROOT/.gitleaks.toml"

PACK_ROOT=""
CRBL_FILE=""
PRINT_SECTIONS=0

usage() {
	cat <<'EOF'
Usage: bash scripts/validate-pack.sh [--pack-root DIR] [--crbl FILE]
                                     [--print-required-sections]

Validates a Cribl pack: package.json required fields, route -> pipeline
references, lookup references, sample files, README sections, packed .crbl
contents, and a gitleaks secret scan over the files the pack ships.

  --pack-root    Pack root to validate (default: the template repo root)
  --crbl         .crbl artifact to inspect (default: <name>-<version>.crbl
                 at the pack root, as built by `make build`)
  --print-required-sections
                 Print the required README sections, one per line
EOF
}

while (("$#")); do
	case "$1" in
	--pack-root)
		PACK_ROOT="${2:?--pack-root needs a directory argument}"
		shift 2
		;;
	--crbl)
		CRBL_FILE="${2:?--crbl needs a file argument}"
		shift 2
		;;
	--print-required-sections)
		PRINT_SECTIONS=1
		shift
		;;
	--help | -h)
		usage
		exit 0
		;;
	*)
		echo "validate-pack: unknown option '$1' (see --help)" >&2
		exit 2
		;;
	esac
done

[[ -n $PACK_ROOT ]] || PACK_ROOT="$TEMPLATE_ROOT"
PACK_ROOT="$(cd "$PACK_ROOT" && pwd)"

# Required README sections — byte-for-byte the template README's "##"
# headings, in order. tests/validator-selftest.sh diffs this list against the
# template README so the two cannot drift apart.
REQUIRED_SECTIONS=(
	"What's in the box"
	"Installation"
	"After scaffolding"
	"Usage"
	"Validation"
	"Releases"
	"Documentation"
	"Contributing"
	"License"
)

if ((PRINT_SECTIONS)); then
	printf '%s\n' "${REQUIRED_SECTIONS[@]}"
	exit 0
fi

ERRORS=0

fail() {
	echo "FAIL: $*"
	ERRORS=$((ERRORS + 1))
}

ok() {
	echo "ok: $*"
}

# ---- 0. Tools ------------------------------------------------------------

check_tools() {
	local -a missing=()
	local tool
	for tool in jq yq tar gitleaks; do
		command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
	done
	if ((${#missing[@]})); then
		for tool in "${missing[@]}"; do
			fail "required tool '$tool' is not installed — install it to run the validator (all four ship in the template's Nix dev shell; see flake.nix)"
		done
		return 1
	fi
	return 0
}

# ---- 1. package.json required fields -------------------------------------

check_package_json() {
	local pkg="$PACK_ROOT/package.json"
	if [[ ! -f $pkg ]]; then
		fail "package.json not found at pack root ($PACK_ROOT)"
		return
	fi
	if ! jq -e . "$pkg" >/dev/null 2>&1; then
		fail "package.json does not parse as JSON"
		return
	fi

	local -a missing=()
	local field
	for field in name version description; do
		jq -e --arg f "$field" '.[$f] | type == "string" and length > 0' \
			"$pkg" >/dev/null 2>&1 || missing+=("$field")
	done
	# author: npm allows a plain string or an object with a name
	jq -e '.author | (type == "string" and length > 0) or
		(type == "object" and (.name | type == "string" and length > 0))' \
		"$pkg" >/dev/null 2>&1 || missing+=("author")
	jq -e '.tags | type == "object" and length > 0' \
		"$pkg" >/dev/null 2>&1 || missing+=("tags")

	if ((${#missing[@]})); then
		local list
		list="$(printf '%s, ' "${missing[@]}")"
		fail "package.json missing required field(s): ${list%, }"
		return
	fi
	ok "package.json required fields (name, version, description, author, tags)"
}

# ---- 2. routes reference existing pipelines ------------------------------

check_routes() {
	local route_yml="$PACK_ROOT/default/pipelines/route.yml"
	if [[ ! -f $route_yml ]]; then
		fail "default/pipelines/route.yml not found — every pack needs routing"
		return
	fi
	if ! yq eval '.' "$route_yml" >/dev/null 2>&1; then
		fail "default/pipelines/route.yml does not parse as YAML"
		return
	fi

	local count
	count="$(yq '(.routes // []) | length' "$route_yml")"
	if [[ $count == 0 ]]; then
		fail "route.yml declares no routes ('routes' key missing or empty)"
		return
	fi

	local row rid pipeline conf
	while IFS= read -r row; do
		IFS=$'\t' read -r rid pipeline \
			<<<"$(printf '%s' "$row" | jq -r '[(.id // "<unnamed>"), (.pipeline // "")] | @tsv')"
		if [[ -z $pipeline ]]; then
			fail "route '$rid' has no 'pipeline' field"
			continue
		fi
		conf="$PACK_ROOT/default/pipelines/$pipeline/conf.yml"
		if [[ ! -f $conf ]]; then
			fail "route '$rid' references pipeline '$pipeline' but $conf does not exist"
		fi
	done < <(yq -o=j -I=0 '(.routes // [])[] | {"id": .id, "pipeline": .pipeline}' "$route_yml")

	ok "routes reference existing pipelines (default/pipelines/route.yml)"
}

# ---- 3. lookup references resolve ----------------------------------------

# Emit every lookup file referenced by a pipeline conf, one per line:
#   - lookup functions: conf.file
#   - expressions: C.Lookup('name') / C.Lookup("name") (either casing)
lookup_refs() {
	local conf="$1"
	yq -r '(.functions // [])[] | select(.id == "lookup") | (.conf.file // "")' \
		"$conf" 2>/dev/null || true
	grep -Eo "C\.[Ll]ookup\('[^']+'" "$conf" 2>/dev/null |
		sed -E "s/^C\.[Ll]ookup\('(.+)'$/\1/" || true
	grep -Eo 'C\.[Ll]ookup\("[^"]+"' "$conf" 2>/dev/null |
		sed -E 's/^C\.[Ll]ookup\("(.+)"$/\1/' || true
}

# A reference resolves when the named file exists in default/lookups/ as-is,
# or — for extension-less references — with a .csv/.json suffix.
resolve_lookup() {
	local lookups_dir="$1" ref="$2"
	[[ -f "$lookups_dir/$ref" ]] && return 0
	case "$ref" in
	*.*) return 1 ;;
	esac
	[[ -f "$lookups_dir/$ref.csv" ]] && return 0
	[[ -f "$lookups_dir/$ref.json" ]] && return 0
	return 1
}

check_lookups() {
	local pipelines_dir="$PACK_ROOT/default/pipelines"
	local lookups_dir="$PACK_ROOT/default/lookups"
	local conf pipeline ref refs saw_ref=0 bad=0
	while IFS= read -r conf; do
		pipeline="$(basename "$(dirname "$conf")")"
		refs="$(lookup_refs "$conf")"
		while IFS= read -r ref; do
			[[ -n $ref ]] || continue
			saw_ref=1
			if ! resolve_lookup "$lookups_dir" "$ref"; then
				fail "pipeline '$pipeline' references lookup '$ref' but $lookups_dir/$ref does not exist"
				bad=1
			fi
		done <<<"$refs"
	done < <(find "$pipelines_dir" -mindepth 2 -maxdepth 2 -name conf.yml 2>/dev/null |
		LC_ALL=C sort)
	if ((saw_ref)) && ((! bad)); then
		ok "lookup references resolve under default/lookups/"
	fi
	return 0
}

# ---- 4. sample files parse ------------------------------------------------

ndjson_ok() {
	local file="$1" line
	while IFS= read -r line; do
		[[ -n ${line//[[:space:]]/} ]] || continue
		printf '%s\n' "$line" | jq -e . >/dev/null 2>&1 || return 1
	done <"$file"
	return 0
}

check_samples() {
	local dir="$PACK_ROOT/data/samples"
	[[ -d $dir ]] || return 0

	local file bad=0
	for file in "$dir"/*.json "$dir"/*.jsonl; do
		[[ -f $file ]] || continue
		if jq -e . "$file" >/dev/null 2>&1; then continue; fi
		if ndjson_ok "$file"; then continue; fi
		fail "sample file $file does not parse as JSON or NDJSON"
		bad=1
	done
	((bad)) || ok "sample files parse (data/samples/)"
	return 0
}

# ---- 5. README sections ---------------------------------------------------

check_readme() {
	local readme="$PACK_ROOT/README.md"
	if [[ ! -f $readme ]]; then
		fail "README.md not found at pack root"
		return
	fi
	local section bad=0
	for section in "${REQUIRED_SECTIONS[@]}"; do
		grep -Fxq "## $section" "$readme" || {
			fail "README.md missing required section '## $section' (the template README's sections must be present)"
			bad=1
		}
	done
	((bad)) || ok "README sections (template README's '##' headings)"
	return 0
}

# ---- 6. packed .crbl contents ---------------------------------------------

check_crbl() {
	if [[ -z $CRBL_FILE ]]; then
		local name version
		name="$(jq -r '.name // ""' "$PACK_ROOT/package.json" 2>/dev/null || true)"
		version="$(jq -r '.version // ""' "$PACK_ROOT/package.json" 2>/dev/null || true)"
		if [[ -z $name || -z $version ]]; then
			fail "cannot derive the .crbl path from package.json name/version — pass --crbl"
			return
		fi
		CRBL_FILE="$PACK_ROOT/$name-$version.crbl"
	fi
	if [[ ! -f $CRBL_FILE ]]; then
		fail "$CRBL_FILE not found — run 'make build' first"
		return
	fi

	local -a required=(data default package.json README.md)
	[[ -f $PACK_ROOT/LICENSE ]] && required+=(LICENSE)

	local listing entries entry
	listing="$(tar -tzf "$CRBL_FILE" 2>/dev/null)" || {
		fail "cannot read tarball $CRBL_FILE"
		return
	}
	entries="$(printf '%s\n' "$listing" | sed -E 's#/.*$##; s#/$##' | LC_ALL=C sort -u)"
	for entry in "${required[@]}"; do
		grep -Fxq "$entry" <<<"$entries" ||
			fail "$CRBL_FILE is missing required entry '$entry' — check the INCLUDE list in 'make build'"
	done
	for entry in default/pack.yml default/pipelines/route.yml; do
		grep -Fxq "$entry" <<<"$listing" ||
			fail "$CRBL_FILE is missing required file '$entry'"
	done
	ok ".crbl contents ($CRBL_FILE)"
}

# ---- 7. secret scan -------------------------------------------------------

# Scan only what the pack ships (default/, data/, package.json, README.md,
# LICENSE): stage those into a temp dir and gitleaks it. Dev tooling (tests/,
# docs/, workflows, ...) is out of scope; a .gitleaksignore at the pack root
# is honored for false positives.
check_secrets() {
	local stage report entry out rc
	stage="$(mktemp -d "${TMPDIR:-/tmp}/validate-pack-secrets.XXXXXX")"
	report="$(mktemp "${TMPDIR:-/tmp}/validate-pack-gitleaks.XXXXXX.json")"
	for entry in default data package.json README.md LICENSE; do
		[[ -e "$PACK_ROOT/$entry" ]] && cp -r "$PACK_ROOT/$entry" "$stage/"
	done
	[[ -f $PACK_ROOT/.gitleaksignore ]] && cp "$PACK_ROOT/.gitleaksignore" "$stage/"

	out="$(cd "$stage" && gitleaks detect --no-git --source . \
		--config "$GITLEAKS_CONFIG" --redact --no-banner \
		--report-format json --report-path "$report" 2>&1)" && rc=0 || rc=$?
	rm -rf "$stage"

	if ((rc == 0)); then
		rm -f "$report"
		ok "secret scan (gitleaks: default rules + internal-network-address rule)"
		return
	fi
	if ((rc == 1)); then
		# Print rule id + location only — never the secret value.
		jq -r '.[] | "finding: \(.RuleID) at \(.File):\(.StartLine)"' \
			"$report" 2>/dev/null || printf '%s\n' "$out"
		rm -f "$report"
		fail "secret scan found credential-like or internal-network-address content in pack-shipped files (locations above; values are redacted). Real secrets belong in Cribl secrets, not in pack files."
	else
		rm -f "$report"
		printf '%s\n' "$out"
		fail "secret scan failed to run (gitleaks exit $rc)"
	fi
}

# ---- main ------------------------------------------------------------------

run_checks() {
	check_tools || return 1
	check_package_json
	check_routes
	check_lookups
	check_samples
	check_readme
	check_crbl
	check_secrets
}
run_checks || true

if ((ERRORS > 0)); then
	echo ""
	echo "validation FAILED: $ERRORS error(s). Fix the FAIL lines above, then re-run 'make validate'."
	exit 1
fi
echo ""
echo "validation passed: package.json, routes, lookups, samples, README, .crbl contents, secrets"
