#!/usr/bin/env bash
# Bump one pinned tool in checks/tools.tsv (owner decision D7: by hand, with a script that fetches the upstream
# checksums). Usage: checks/update-tools.sh <gitleaks|node|bun|supabase|semgrep> <version>
#
# Fetches the project's own checksum file for that version, takes the sha256 of the two release files the gate
# uses (linux-x64 and darwin-arm64), rewrites those two rows, prints the old and the new rows for the owner,
# then runs the self-tests with the new rows. Fails closed: a missing or malformed checksum, a failed download
# or failing self-tests leave tools.tsv exactly as it was and exit non-zero (2 could not do it, 1 tests failed).
#
# postgres (theseus-rs/postgresql-binaries, C3): there is no combined checksum file; each asset has its own <asset>.sha256
# next to it in the release. Both are fetched and put together. The version is theseus-rs's <major>.<minor>.<release>.
#
# semgrep (a pypi-linux-x64 row): reads https://pypi.org/pypi/semgrep/<version>/json, takes the one manylinux_*_x86_64
# wheel (url and digests.sha256; the url must be on files.pythonhosted.org), rewrites the row and regenerates the lock
# checks/semgrep-requirements.txt with 'uv pip compile --generate-hashes --only-binary :all:' for that wheel's
# manylinux tag on Python 3.13. The lock must pin semgrep==<version> and list the wheel's sha256, else nothing changes.
#
# The checksums come from the same origin as the download, so this only saves typing: compare the printed
# rows with the release page before committing the change.
# Test hooks: CHECKS_TOOLS_FILE (file to rewrite), UPDATE_TOOLS_CURL (stand-in for curl),
# UPDATE_TOOLS_TEST_CMD (replaces the self-test command), UPDATE_TOOLS_UV (stand-in for uv).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${CHECKS_TOOLS_FILE:-$HERE/tools.tsv}"
CURL="${UPDATE_TOOLS_CURL:-curl}"; UV="${UPDATE_TOOLS_UV:-uv}"
LOCKREL="checks/semgrep-requirements.txt"; LOCK="$(dirname "$TOOLS")/semgrep-requirements.txt"
stop() { echo "COULD NOT UPDATE: $*" >&2; exit 2; }
name="${1:-}"; ver="${2:-}"
[ -n "$name" ] && [ -n "$ver" ] || stop "usage: update-tools.sh <gitleaks|node|bun|supabase|postgres|semgrep> <version>"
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
  supabase)
    base="https://github.com/supabase/cli/releases/download/v$ver"; sums="$base/checksums.txt"
    asset_linux="supabase_${ver}_linux_amd64.tar.gz";    inner_linux="supabase"
    asset_darwin="supabase_${ver}_darwin_arm64.tar.gz"; inner_darwin="supabase" ;;
  postgres)
    base="https://github.com/theseus-rs/postgresql-binaries/releases/download/$ver"; sums=""
    asset_linux="postgresql-$ver-x86_64-unknown-linux-gnu.tar.gz";  inner_linux="postgresql-$ver-x86_64-unknown-linux-gnu/bin/postgres"
    asset_darwin="postgresql-$ver-aarch64-apple-darwin.tar.gz";     inner_darwin="postgresql-$ver-aarch64-apple-darwin/bin/postgres" ;;
  semgrep) ;;
  git) stop "the git row is edited by hand (docs/gate.md); update-tools.sh does gitleaks, node, bun, supabase, postgres or semgrep" ;;
  *) stop "unknown tool '$name' (gitleaks, node, bun, supabase, postgres or semgrep)" ;;
esac

SUMS="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"; NEW="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"; BACKUP="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"; LOCKBACKUP="$(mktemp "${TMPDIR:-/tmp}/update-tools.XXXXXX")"
trap 'rm -f "$SUMS" "$NEW" "$BACKUP" "$LOCKBACKUP"' EXIT
if [ "$name" = semgrep ]; then
  $CURL -fsSL --retry 3 -o "$SUMS" "https://pypi.org/pypi/semgrep/$ver/json" || stop "cannot download the PyPI json for semgrep $ver"
  # exactly one manylinux_*_x86_64 wheel: its url and sha256, or stop
  pick=$(python3 -I -c 'import json,re,sys
d=json.load(open(sys.argv[1])); w=[u for u in d.get("urls",[]) if u.get("packagetype","bdist_wheel")=="bdist_wheel" and re.search(r"-manylinux_\d+_\d+_x86_64\.whl$",u.get("filename",""))]
if len(w)!=1: sys.exit("expected one manylinux x86_64 wheel, found %d"%len(w))
u=w[0]; h=u.get("digests",{}).get("sha256","")
if not re.fullmatch(r"[0-9a-f]{64}",h): sys.exit("no 64-hex sha256 for "+u["filename"])
m=re.search(r"-(manylinux_\d+_\d+)_x86_64\.whl$",u["filename"])
print("\t".join([u["url"],h,m.group(1)]))' "$SUMS") || stop "PyPI json for semgrep $ver: $pick"
  IFS=$'\t' read -r wurl wsha wtag <<<"$pick"
  case "$wurl" in https://files.pythonhosted.org/*) ;; *) stop "the wheel url is not on files.pythonhosted.org: $wurl" ;; esac
  printf 'semgrep\t%s\tpypi-linux-x64\t%s\t%s\t%s\n' "$ver" "$wurl" "$wsha" "$LOCKREL" >"$NEW"
  [ -f "$LOCK" ] && cp "$LOCK" "$LOCKBACKUP" || : >"$LOCKBACKUP"
  echo "old rows ($TOOLS):"; awk -F'\t' '$1=="semgrep"' "$TOOLS" | sed 's/^/  - /'; echo "new rows:"; sed 's/^/  + /' "$NEW"
  cp "$TOOLS" "$BACKUP"
  undo() { cp "$BACKUP" "$TOOLS"; if [ -s "$LOCKBACKUP" ]; then cp "$LOCKBACKUP" "$LOCK"; else rm -f "$LOCK"; fi; }
  awk -F'\t' -v newf="$NEW" 'BEGIN{while((getline l < newf)>0) nr[++k]=l} $1=="semgrep" && $3=="pypi-linux-x64" {if(!done){for(i=1;i<=k;i++)print nr[i]; done=1} next} {print} END{if(!done) for(i=1;i<=k;i++) print nr[i]}' "$BACKUP" >"$TOOLS" || { undo; stop "cannot rewrite $TOOLS"; }
  echo "regenerating $LOCKREL with uv ($wtag, Python 3.13) ..."
  printf 'semgrep==%s\n' "$ver" | "$UV" pip compile - --generate-hashes --only-binary :all: --python-platform "x86_64-$wtag" --python-version 3.13 \
      --custom-compile-command "checks/update-tools.sh semgrep $ver (uv pip compile --generate-hashes --only-binary :all: --python-platform x86_64-$wtag --python-version 3.13)" -o "$LOCK" >/dev/null || { undo; stop "uv pip compile failed; nothing changed"; }
  grep -qE "^semgrep==$ver( |\\\\|\$)" "$LOCK" || { undo; stop "the new lock does not pin semgrep==$ver; nothing changed"; }
  awk -v want="$wsha" '/^semgrep==/{f=1;next} f&&/^[^ ]/{f=0} f&&index($0,"--hash=sha256:" want){hit=1} END{exit !hit}' "$LOCK" || { undo; stop "the new lock does not list the wheel's sha256 $wsha; nothing changed"; }
  if [ -n "${UPDATE_TOOLS_TEST_CMD:-}" ]; then TESTCMD=("$UPDATE_TOOLS_TEST_CMD")
  else TESTCMD=(bash -c 'cd "$1/.." && bash tests/platform/test-tools.sh && bash tests/platform/test-checks.sh && bash tests/platform/test-gate-local.sh' _ "$HERE"); fi
  echo "running the self-tests with the new rows ..."
  if "${TESTCMD[@]}"; then echo "OK: semgrep $ver is pinned in $TOOLS and $LOCKREL. Compare the row with https://pypi.org/project/semgrep/$ver/#files, then commit."; exit 0; fi
  undo; echo "FAIL: the self-tests failed with semgrep $ver; $TOOLS and $LOCKREL are back to what they were" >&2; exit 1
fi
if [ "$name" = postgres ]; then
  : >"$SUMS"; for a in "$asset_linux" "$asset_darwin"; do
    $CURL -fsSL --retry 3 -o "$SUMS.one" "$base/$a.sha256" || { rm -f "$SUMS.one"; stop "cannot download $base/$a.sha256"; }
    cat "$SUMS.one" >>"$SUMS"; echo >>"$SUMS"; rm -f "$SUMS.one"
  done
  sums="$base/<asset>.sha256"
else
  $CURL -fsSL --retry 3 -o "$SUMS" "$sums" || stop "cannot download the checksum file $sums"
fi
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
