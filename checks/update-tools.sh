#!/usr/bin/env bash
# Bump one pinned tool in checks/tools.tsv (owner decision D7: by hand, with a script that fetches the upstream
# checksums). Usage: checks/update-tools.sh <gitleaks|node|bun> <version>
#
# Fetches the project's own checksum file for that version, takes the sha256 of the two release files the gate
# uses (linux-x64 and darwin-arm64), rewrites those two rows, prints the old and the new rows for the owner,
# then runs the self-tests with the new rows. Fails closed: a missing or malformed checksum, a failed download
# or failing self-tests leave tools.tsv exactly as it was and exit non-zero (2 could not do it, 1 tests failed).
#
# The checksums come from the same origin as the download, so this only saves typing: compare the printed
# rows with the release page before committing the change.
# Test hooks: CHECKS_TOOLS_FILE (file to rewrite), UPDATE_TOOLS_CURL (stand-in for curl),
# UPDATE_TOOLS_TEST_CMD (replaces the self-test command).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${CHECKS_TOOLS_FILE:-$HERE/tools.tsv}"
CURL="${UPDATE_TOOLS_CURL:-curl}"
stop() { echo "COULD NOT UPDATE: $*" >&2; exit 2; }
name="${1:-}"; ver="${2:-}"
[ -n "$name" ] && [ -n "$ver" ] || stop "usage: update-tools.sh <gitleaks|node|bun> <version>"
printf '%s' "$ver" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' || stop "version must look like 1.2.3, got '$ver'"
[ -f "$TOOLS" ] || stop "$TOOLS not found"

case "$name" in
  gitleaks)
    base="https://github.com/gitleaks/gitleaks/releases/download/v$ver"; sums="$base/gitleaks_${ver}_checksums.txt"
    asset_linux="gitleaks_${ver}_linux_x64.tar.gz";    inner_linux="gitleaks"
    asset_darwin="gitleaks_${ver}_darwin_arm64.tar.gz"; inner_darwin="gitleaks" ;;
  node)
    base="https://nodejs.org/dist/v$ver"; sums="$base/SHASUMS256.txt"
    asset_linux="node-v$ver-linux-x64.tar.gz";    inner_linux="node-v$ver-linux-x64/bin/node"
    asset_darwin="node-v$ver-darwin-arm64.tar.gz"; inner_darwin="node-v$ver-darwin-arm64/bin/node" ;;
  bun)
    base="https://github.com/oven-sh/bun/releases/download/bun-v$ver"; sums="$base/SHASUMS256.txt"
    asset_linux="bun-linux-x64.zip";      inner_linux="bun-linux-x64/bun"
    asset_darwin="bun-darwin-aarch64.zip"; inner_darwin="bun-darwin-aarch64/bun" ;;
  *) stop "unknown tool '$name' (gitleaks, node or bun)" ;;
esac

SUMS="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"; NEW="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"; BACKUP="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"
trap 'rm -f "$SUMS" "$NEW" "$BACKUP"' EXIT
$CURL -fsSL --retry 3 -o "$SUMS" "$sums" || stop "cannot download the checksum file $sums"
[ -s "$SUMS" ] || stop "the checksum file is empty: $sums"

sum_of() {  # exact file name, sha256sum format 'hash  name' (optionally '*name')
  awk -v f="$1" '{n=$2; sub(/^\*/,"",n)} n==f && $1 ~ /^[0-9a-f]{64}$/ {print $1; exit}' "$SUMS"; }
sha_linux=$(sum_of "$asset_linux"); sha_darwin=$(sum_of "$asset_darwin")
[ -n "$sha_linux" ] || stop "no sha256 for $asset_linux in $sums (missing or not 64 hex characters): not updating"
[ -n "$sha_darwin" ] || stop "no sha256 for $asset_darwin in $sums (missing or not 64 hex characters): not updating"

row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$ver" "$1" "$base/$2" "$3" "$4"; }
echo "old rows ($TOOLS):"; awk -F'\t' -v n="$name" '$1==n' "$TOOLS" | sed 's/^/  - /'
{ row linux-x64 "$asset_linux" "$sha_linux" "$inner_linux"; row darwin-arm64 "$asset_darwin" "$sha_darwin" "$inner_darwin"; } >"$NEW"
echo "new rows:"; sed 's/^/  + /' "$NEW"
cp "$TOOLS" "$BACKUP"
# replace this tool's rows in place (first row's position), keep every other line as it was
awk -F'\t' -v n="$name" -v newf="$NEW" 'BEGIN{while((getline l < newf)>0) nr[++k]=l} $1==n {if(!done){for(i=1;i<=k;i++)print nr[i]; done=1} next} {print} END{if(!done) for(i=1;i<=k;i++) print nr[i]}' "$BACKUP" >"$TOOLS" || { cp "$BACKUP" "$TOOLS"; stop "cannot rewrite $TOOLS"; }

if [ -n "${UPDATE_TOOLS_TEST_CMD:-}" ]; then TESTCMD=("$UPDATE_TOOLS_TEST_CMD")
else TESTCMD=(bash -c 'cd "$1/.." && bash tests/platform/test-checks.sh && bash tests/platform/test-gate-local.sh' _ "$HERE"); fi
echo "running the self-tests with the new rows ..."
if "${TESTCMD[@]}"; then echo "OK: $name $ver is pinned in $TOOLS. Compare the rows above with the release page, then commit."; exit 0; fi
cp "$BACKUP" "$TOOLS"; echo "FAIL: the self-tests failed with $name $ver; $TOOLS is back to what it was" >&2; exit 1
