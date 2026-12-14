#!/usr/bin/env bash
#
# Install a pinned gitleaks release into .tools/bin (checksum-verified).
#
# Usage: scripts/install-gitleaks.sh
#
# Environment:
#   GITLEAKS_VERSION      release tag to install (default v8.30.1)
#   GITLEAKS_INSTALL_DIR  destination bin dir (default <repo>/.tools/bin)
#
# Used by CI (.github/workflows/validate.yml) before `make validate`, and by
# contributors who don't have gitleaks via brew/nix. No-op when gitleaks is
# already on PATH. When running inside GitHub Actions, the install dir is
# appended to GITHUB_PATH so later steps see it.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION="${GITLEAKS_VERSION:-v8.30.1}"
DEST_DIR="${GITLEAKS_INSTALL_DIR:-$ROOT/.tools/bin}"

if command -v gitleaks >/dev/null 2>&1; then
	echo "gitleaks already on PATH: $(command -v gitleaks)"
	exit 0
fi

case "$(uname -s)/$(uname -m)" in
Linux/x86_64) platform=linux_x64 ;;
Linux/aarch64 | Linux/arm64) platform=linux_arm64 ;;
Darwin/arm64) platform=darwin_arm64 ;;
Darwin/x86_64) platform=darwin_x64 ;;
*)
	echo "ERROR: unsupported platform: $(uname -s)/$(uname -m)" >&2
	exit 2
	;;
esac

version_number="${VERSION#v}"
asset="gitleaks_${version_number}_${platform}.tar.gz"
base_url="https://github.com/gitleaks/gitleaks/releases/download/${VERSION}"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

echo "Downloading gitleaks ${VERSION} (${platform})…"
curl -fsSL -o "$tmp_dir/$asset" "$base_url/$asset"
curl -fsSL -o "$tmp_dir/checksums.txt" "$base_url/gitleaks_${version_number}_checksums.txt"

# Verify against the published checksums.txt before extracting.
expected="$(grep " ${asset}\$" "$tmp_dir/checksums.txt" | cut -d' ' -f1)"
if [[ -z $expected ]]; then
	echo "ERROR: $asset not found in published checksums" >&2
	exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
	actual="$(sha256sum "$tmp_dir/$asset" | cut -d' ' -f1)"
else
	actual="$(shasum -a 256 "$tmp_dir/$asset" | cut -d' ' -f1)"
fi
if [[ "$expected" != "$actual" ]]; then
	echo "ERROR: checksum mismatch for $asset (expected $expected, got $actual)" >&2
	exit 1
fi

mkdir -p "$DEST_DIR"
tar -xzf "$tmp_dir/$asset" -C "$DEST_DIR" gitleaks
chmod +x "$DEST_DIR/gitleaks"

echo "Installed: $DEST_DIR/gitleaks ($("$DEST_DIR/gitleaks" version))"
if [[ -n "${GITHUB_PATH:-}" ]]; then
	echo "$DEST_DIR" >>"$GITHUB_PATH"
fi
