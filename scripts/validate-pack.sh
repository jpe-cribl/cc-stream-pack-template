#!/usr/bin/env bash
#
# Structural pack validator — the machine-checkable half of `make validate`.
#
# Usage: scripts/validate-pack.sh <pack-root> [crbl-file]
#
#   pack-root   directory containing package.json, default/, data/, README.md
#               (the repository root for a normal run)
#   crbl-file   optional path to a built .crbl; when omitted, a throwaway
#               tarball is built from pack-root with the same whitelist the
#               Makefile `build` target uses
#
# Fails (exit 1) with one `ERROR:` line per problem when:
#   - package.json lacks a non-empty name, version, description, author, tags
#   - a required pack metadata file (default/pack.yml, default/inputs.yml,
#     default/samples.yml) is missing or does not parse as YAML
#   - a route references a pipeline that does not exist
#   - a pipeline or pipeline function references a lookup file that does not
#     exist (Lookup('<id>', ...) in eval expressions, or conf.lookup.file in
#     Lookup functions)
#   - a sample file under data/samples/ does not parse as JSON
#   - README.md lacks a section the template README requires
#   - the packed .crbl is missing a required file
#
# YAML parsing uses the Go yq (mikefarah/yq) when that is what is on PATH,
# else python3 + PyYAML — the Python yq (kislyuk) wraps jq and rejects the
# -o=json flag, so it is never used here. Override the autodetection with
# VALIDATE_YAML_BACKEND=yq|python3.
#
# Teeth fixtures under tests/fixtures/validator/ feed deliberately broken pack
# copies through this script — see scripts/validate-teeth.sh.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PACK_ROOT="${1:-$TEMPLATE_ROOT}"
CRBL_FILE_ARG="${2:-}"

if [[ ! -d $PACK_ROOT ]]; then
	echo "ERROR: pack root does not exist: $PACK_ROOT" >&2
	exit 2
fi

ERRORS=0
err() {
	printf 'ERROR: %s\n' "$*"
	ERRORS=$((ERRORS + 1))
}

require_tool() {
	local tool="$1"
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "ERROR: required tool '$tool' not found on PATH" >&2
		exit 2
	fi
}

require_tool jq
require_tool tar

# ---- YAML → JSON helper (yq preferred, python3+PyYAML fallback) ----------

yaml_to_json() {
	local file="$1"
	local backend="${VALIDATE_YAML_BACKEND:-}"
	if [[ -z $backend ]]; then
		# The -o=json invocation below is the Go yq (mikefarah) syntax. The
		# Python yq (kislyuk) passes flags through to jq, which exits 2 on
		# the unknown -o option — so only trust a yq that identifies itself
		# as mikefarah's, and fall back to python3 + PyYAML otherwise.
		if command -v yq >/dev/null 2>&1 &&
			yq --version 2>&1 | grep -qi 'mikefarah'; then
			backend=yq
		else
			backend=python3
		fi
	fi
	case $backend in
	yq)
		yq -o=json '.' "$file"
		;;
	python3)
		python3 - "$file" <<'PY'
import json, sys
try:
    import yaml
except ImportError:
    sys.stderr.write(
        "python3 lacks PyYAML and yq is unavailable — install one of:\n"
        "  brew install yq   |   pip3 install pyyaml   |   nix develop\n")
    sys.exit(2)
with open(sys.argv[1], encoding="utf-8") as fh:
    json.dump(yaml.safe_load(fh), sys.stdout)
PY
		;;
	*)
		echo "VALIDATE_YAML_BACKEND must be 'yq' or 'python3'" >&2
		return 2
		;;
	esac
}

# ---- 1. package.json required fields -------------------------------------

echo "-> package.json required fields"
PKG="$PACK_ROOT/package.json"
if [[ ! -f $PKG ]]; then
	err "package.json not found at pack root"
else
	for field in name version description author tags; do
		if ! jq -e --arg f "$field" '(.[$f] | length) > 0' "$PKG" >/dev/null 2>&1; then
			err "package.json: missing required field '$field' (empty or absent)"
		fi
	done
fi

# ---- 2. required pack metadata parses as YAML ------------------------------

echo "-> required pack metadata parses as YAML"
# The pack manifest and its input/sample catalogs must exist and parse —
# Cribl rejects a pack whose metadata is malformed, and a file that is
# missing outright is as broken as one that does not parse.
REQUIRED_PACK_YAML=(
	"default/pack.yml"
	"default/inputs.yml"
	"default/samples.yml"
)
for rel in "${REQUIRED_PACK_YAML[@]}"; do
	if [[ ! -f "$PACK_ROOT/$rel" ]]; then
		err "$rel is missing from the pack"
	elif ! yaml_to_json "$PACK_ROOT/$rel" >/dev/null; then
		err "$rel does not parse as YAML"
	fi
done

# ---- 3. routes reference pipelines that exist ------------------------------

echo "-> routes reference existing pipelines"
ROUTE_YML="$PACK_ROOT/default/pipelines/route.yml"
PIPELINES_DIR="$PACK_ROOT/default/pipelines"
if [[ ! -f $ROUTE_YML ]]; then
	err "default/pipelines/route.yml not found"
else
	if ! route_json="$(yaml_to_json "$ROUTE_YML")"; then
		err "default/pipelines/route.yml does not parse as YAML"
	else
		routes="$(printf '%s' "$route_json" | jq -c '.routes // [] | .[]' 2>/dev/null || true)"
		if [[ -z $routes ]]; then
			err "default/pipelines/route.yml declares no routes"
		else
			while IFS= read -r route; do
				[[ -z $route ]] && continue
				rid="$(printf '%s' "$route" | jq -r '.id // "<unnamed>"')"
				pipeline="$(printf '%s' "$route" | jq -r '.pipeline // ""')"
				if [[ -z $pipeline ]]; then
					err "route '$rid' does not declare a pipeline"
					continue
				fi
				if [[ ! -f "$PIPELINES_DIR/$pipeline/conf.yml" ]]; then
					err "route '$rid' references pipeline '$pipeline' but default/pipelines/$pipeline/conf.yml does not exist"
				fi
			done <<<"$routes"
		fi
	fi
fi

# ---- 4. pipeline lookup references exist ----------------------------------

echo "-> pipeline lookup references exist"
LOOKUPS_DIR="$PACK_ROOT/default/lookups"

lookup_exists() {
	local ref="$1" f
	[[ -e "$LOOKUPS_DIR/$ref" ]] && return 0
	# Reference without extension ('lut_demo') → accept any lut_demo.*
	for f in "$LOOKUPS_DIR/$ref".*; do
		[[ -e $f ]] && return 0
	done
	return 1
}

# Eval expressions: Lookup('lut_demo', ...) / Lookup("lut_demo", ...)
lookup_refs_from_text() {
	local conf="$1"
	{
		grep -hoE "Lookup\( *'[^']+" "$conf" 2>/dev/null | cut -d"'" -f2
		grep -hoE 'Lookup\( *"[^"]+' "$conf" 2>/dev/null | cut -d'"' -f2
	} | sort -u
}

shopt -s nullglob
for conf in "$PIPELINES_DIR"/*/conf.yml; do
	rel="${conf#"$PACK_ROOT"/}"
	if ! conf_json="$(yaml_to_json "$conf")"; then
		err "$rel does not parse as YAML"
		continue
	fi
	lookup_refs="$(
		{
			lookup_refs_from_text "$conf"
			printf '%s' "$conf_json" |
				jq -r '.functions[]? | .conf.lookup.file // empty' 2>/dev/null
		} | sort -u
	)"
	while IFS= read -r ref; do
		[[ -z $ref ]] && continue
		if ! lookup_exists "$ref"; then
			err "$rel references lookup '$ref' but no default/lookups/$ref file exists"
		fi
	done <<<"$lookup_refs"
done
shopt -u nullglob

# ---- 5. sample files parse as JSON ----------------------------------------

echo "-> data/samples/*.json parse"
# Only parse what is there — an empty data/samples/ is legal (pass-through
# packs without UI sample data); a file that does not parse is not.
for sample in "$PACK_ROOT"/data/samples/*.json; do
	[[ -e $sample ]] || continue
	rel="${sample#"$PACK_ROOT"/}"
	if ! jq -e . "$sample" >/dev/null 2>&1; then
		err "$rel does not parse as JSON"
	fi
done

# ---- 6. README has the template's sections --------------------------------

echo "-> README.md required sections"
# Keep in sync with the template README's `##` headings. Packs may add
# sections freely; these are the ones every pack must keep.
REQUIRED_README_SECTIONS=(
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
README_FILE="$PACK_ROOT/README.md"
if [[ ! -f $README_FILE ]]; then
	err "README.md not found at pack root"
else
	for section in "${REQUIRED_README_SECTIONS[@]}"; do
		if ! grep -Eq "^## +${section}[[:space:]]*\$" "$README_FILE"; then
			err "README.md missing required section '## ${section}'"
		fi
	done
fi

# ---- 7. packed .crbl contains the required files ---------------------------

echo "-> .crbl required contents"
# Mirrors the whitelist of the Makefile `build` target and the shared
# scripts/build-crbl.sh from jpe-cribl/.github (release path).
CRBL_REQUIRED=(
	"package.json"
	"README.md"
	"default/pack.yml"
	"default/inputs.yml"
	"default/samples.yml"
	"default/pipelines/route.yml"
)

TMP_CRBL=""
cleanup() {
	[[ -n $TMP_CRBL && -e $TMP_CRBL ]] && rm -f "$TMP_CRBL"
}
trap cleanup EXIT

build_whitelist_tarball() {
	local out="$1"
	local include=(data default package.json README.md)
	[[ -f "$PACK_ROOT/LICENSE" ]] && include+=(LICENSE)
	tar -C "$PACK_ROOT" -czf "$out" "${include[@]}"
}

if [[ -n $CRBL_FILE_ARG ]]; then
	CRBL="$CRBL_FILE_ARG"
else
	TMP_CRBL="$(mktemp "${TMPDIR:-/tmp}/validate-pack-XXXXXX.crbl")"
	CRBL="$TMP_CRBL"
	if ! build_whitelist_tarball "$CRBL"; then
		err "could not build a whitelist tarball from pack root (see tar error above)"
		CRBL=""
	fi
fi

if [[ -n $CRBL ]]; then
	if [[ ! -f $CRBL ]]; then
		err "built .crbl not found: $CRBL (run 'make build' first)"
	else
		if ! tar_list="$(tar -tzf "$CRBL" 2>/dev/null)"; then
			err "could not read tarball: $CRBL"
		else
			crbl_name="${CRBL##*/}"
			for entry in "${CRBL_REQUIRED[@]}"; do
				if ! grep -qx -- "$entry" <<<"$tar_list"; then
					err "$crbl_name is missing required file '$entry'"
				fi
			done
		fi
	fi
fi

# ---- summary ---------------------------------------------------------------

if [[ $ERRORS -gt 0 ]]; then
	echo "Pack validation FAILED with $ERRORS error(s) — fix the ERROR lines above."
	exit 1
fi
echo "Pack validation OK."
