#!/usr/bin/env bash
#
# Secret scan over the pack's files — the gitleaks half of `make validate`.
#
# Usage: scripts/secret-scan.sh [--check] [target-dir]
#
#   --check      only verify that gitleaks resolves and .gitleaks.toml exists
#                (exit 0), scanning nothing. `make validate` runs this first
#                so a missing gitleaks fails with the install message below
#                before any pack check runs.
#   target-dir   optional; defaults to the repository root. Used by
#                scripts/validate-teeth.sh to rescan a broken pack copy that
#                falls outside the teeth-fixture allowlist.
#
# Scans working-tree files with `gitleaks dir` (not git history) using the
# repo's .gitleaks.toml, which extends gitleaks' default ruleset with an
# internal-address rule. Fails (exit 1) on any finding.
#
# gitleaks is resolved from PATH, then .tools/bin (scripts/install-gitleaks.sh
# installs there). Without either, exit 2 with install instructions.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CHECK_ONLY=0
if [[ ${1:-} == --check ]]; then
	CHECK_ONLY=1
	shift
fi

TARGET="${1:-$ROOT}"

if [[ ! -d $TARGET ]]; then
	echo "ERROR: scan target does not exist: $TARGET" >&2
	exit 2
fi
if [[ ! -f "$ROOT/.gitleaks.toml" ]]; then
	echo "ERROR: .gitleaks.toml not found next to scripts/ — run from the pack repo" >&2
	exit 2
fi

GITLEAKS="$(command -v gitleaks || true)"
if [[ -z $GITLEAKS ]]; then
	for candidate in "$ROOT/.tools/bin/gitleaks" "$HOME/.local/bin/gitleaks"; do
		if [[ -x $candidate ]]; then
			GITLEAKS="$candidate"
			break
		fi
	done
fi
if [[ -z $GITLEAKS ]]; then
	echo "ERROR: gitleaks not found — install it with one of:" >&2
	echo "  scripts/install-gitleaks.sh   # pinned release into .tools/bin" >&2
	echo "  brew install gitleaks" >&2
	echo "  nix develop                   # dev shell ships gitleaks" >&2
	exit 2
fi

if [[ $CHECK_ONLY -eq 1 ]]; then
	echo "-> gitleaks found ($("$GITLEAKS" version)) — secret scan ready"
	exit 0
fi

echo "-> secret scan (gitleaks $($GITLEAKS version) over ${TARGET#"$ROOT"/})"
# --redact is gitleaks' default; findings print without the secret itself.
if ! "$GITLEAKS" dir --no-banner --no-color -c "$ROOT/.gitleaks.toml" "$TARGET"; then
	echo "ERROR: secret scan found finding(s) — see the gitleaks report above."
	exit 1
fi
echo "   no secrets found"
