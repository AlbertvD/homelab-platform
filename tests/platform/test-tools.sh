#!/usr/bin/env bash
# Self-tests for checks/tools.tsv and everything that reads it (T25): the format, the readers, the no-second-source
# rule, the semgrep lock, the git minimum in C1 and the semgrep install step. No network, no real semgrep.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
TSV="$CHECKS/tools.tsv"; LOCK_REL="checks/semgrep-requirements.txt"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAILN=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAILN=$((FAILN+1)); echo "  FAIL $1"; }
TAB=$'\t'

echo "== tools.tsv format (the contract with the dev-box installer)"
# Validator: prints one line per problem. Reads the file given as $1, the lock is looked up under $2 (repo root).
validate() {
  awk -F'\t' -v root="$2" '
    function err(m) { print FILENAME ":" NR ": " m }
    /^#/ || NF==0 { next }
    { if (NF != 6) { err("expected 6 tab-separated fields, got " NF); next }
      n=$1; v=$2; p=$3; u=$4; s=$5; q=$6
      if (n !~ /^[a-z0-9-]+$/) err("bad name " n)
      if (v !~ /^[0-9]+\.[0-9]+\.[0-9]+$/ && v !~ /^>=[0-9]+\.[0-9]+(\.[0-9]+)?$/) err("bad version " v)
      if (p !~ /^(linux-x64|darwin-arm64|pypi-linux-x64|system)$/) err("bad platform " p)
      if (v ~ /^>=/) { if (p != "system") err(">= version needs platform system"); if (u != "-" || s != "-" || q != "-") err("a >= row has - in url, sha256 and path") }
      else if (p == "system") err("platform system needs a >= version")
      else { if (u !~ /^https:\/\/[^ ]+$/) err("url must be https://"); if (s !~ /^[0-9a-f]{64}$/) err("sha256 must be 64 hex characters") }
      if (p == "pypi-linux-x64") { if (q !~ /^checks\/[A-Za-z0-9._-]+$/) err("a pypi row holds its lock file path in column 6"); else if (system("test -f \"" root "/" q "\"") != 0) err("lock file " q " does not exist") ; if (u !~ /^https:\/\/files\.pythonhosted\.org\//) err("a pypi row url must be on files.pythonhosted.org") }
      else if (p != "system" && q == "-") err("path inside the archive is missing")
      k=n SUBSEP p; if (k in seen) err("duplicate row " n " " p); seen[k]=1 }' "$1"
}
probs=$(validate "$TSV" "$ROOT"); [ -z "$probs" ] && ok "every row of tools.tsv is well-formed" || { bad "tools.tsv format"; echo "$probs" | sed 's/^/       /'; }
grep -q '^semgrep'"$TAB" "$TSV" && grep -q '^git'"$TAB" "$TSV" && ok "tools.tsv has a semgrep row and a git row" || bad "semgrep or git row missing"
# the validator itself must reject bad rows
mkbad() { printf '%b\n' "$1" > "$T/bad.tsv"; [ -n "$(validate "$T/bad.tsv" "$ROOT")" ] && ok "validator rejects: $2" || bad "validator accepts: $2"; }
H=$(printf 'a%.0s' $(seq 64))
mkbad "x\t1.2.3\tlinux-x64\thttps://e.x/a\t$H" "five fields"
mkbad "X\t1.2.3\tlinux-x64\thttps://e.x/a\t$H\tx" "upper-case name"
mkbad "x\t1.2\tlinux-x64\thttps://e.x/a\t$H\tx" "version X.Y on a download row"
mkbad "x\t>=1.2\tlinux-x64\t-\t-\t-" ">= on a platform other than system"
mkbad "x\t>=1.2\tsystem\thttps://e.x/a\t-\t-" ">= row with a url"
mkbad "x\t1.2.3\tlinux-x64\thttp://e.x/a\t$H\tx" "http url"
mkbad "x\t1.2.3\tlinux-x64\thttps://e.x/a\t${H%?}\tx" "63-character sha256"
mkbad "x\t1.2.3\tfreebsd\thttps://e.x/a\t$H\tx" "unknown platform"
mkbad "x\t1.2.3\tlinux-x64\thttps://e.x/a\t$H\tx\nx\t1.2.3\tlinux-x64\thttps://e.x/a\t$H\tx" "duplicate name and platform"
mkbad "x\t1.2.3\tpypi-linux-x64\thttps://files.pythonhosted.org/a.whl\t$H\t-" "pypi row without a lock path"
mkbad "x\t1.2.3\tpypi-linux-x64\thttps://files.pythonhosted.org/a.whl\t$H\tchecks/nonexistent.txt" "pypi row whose lock file does not exist"
mkbad "x\t1.2.3\tpypi-linux-x64\thttps://evil.example/a.whl\t$H\t$LOCK_REL" "pypi url outside files.pythonhosted.org"
mkbad "x\t1.2.3\tlinux-x64\thttps://e.x/a\t$H\t-" "download row without an inner path"

echo "== the semgrep lock and the git row"
srow() { awk -F'\t' '$1=="semgrep" && $3=="pypi-linux-x64"' "$TSV"; }
IFS=$'\t' read -r _ SV _ SURL SSHA SLOCK <<<"$(srow)"
[ "$SLOCK" = "$LOCK_REL" ] && ok "semgrep row column 6 is $LOCK_REL" || bad "semgrep row column 6 is '$SLOCK'"
LOCK="$ROOT/$LOCK_REL"
grep -qE "^semgrep==$SV( |\\\\|$)" "$LOCK" && ok "the lock pins semgrep==$SV (the row's version)" || bad "lock does not pin semgrep==$SV"
awk -v want="$SSHA" '/^semgrep==/{f=1;next} f&&/^[^ ]/{f=0} f&&index($0,"--hash=sha256:" want){hit=1} END{exit !hit}' "$LOCK" && ok "the lock lists the row's wheel sha256 among semgrep's hashes" || bad "wheel sha256 is not in the lock"
[ "$(grep -c '^[A-Za-z0-9._-]*==' "$LOCK")" -gt 10 ] && [ "$(grep -c '^[A-Za-z0-9._-]*==' "$LOCK")" -eq "$(awk '/^[A-Za-z0-9._-]+==/{p=1} /--hash=sha256:/&&p{n++; p=0} END{print n+0}' "$LOCK")" ] && ok "the lock pins its dependencies (more than 10; as many packages as hash blocks)" || bad "the number of pinned packages differs from the number of hash blocks (or the lock has 10 or fewer packages)"
awk '/^[A-Za-z0-9._-]+==/{if(p&&!h)bad=1; p=1; h=0} /--hash=sha256:/{h=1} END{if(p&&!h)bad=1; exit bad}' "$LOCK" && ok "every pinned package has at least one hash" || bad "a package in the lock has no hash"
grep -qE -- '--only-binary :all:|--only-binary=:all:' "$LOCK" && ok "the lock header records --only-binary :all:" || bad "lock header lacks --only-binary :all:"
grep -qE 'x86_64-manylinux_2_34' "$LOCK" && ok "the lock header records the platform" || bad "lock header lacks the platform"
case "$(basename "$SURL")" in *manylinux_*x86_64.whl) ok "the row's wheel is a manylinux x86_64 wheel";; *) bad "the row's wheel is not manylinux x86_64";; esac
IFS=$'\t' read -r _ GV GP GU GS GQ <<<"$(awk -F'\t' '$1=="git"' "$TSV")"
{ [ "$GP" = system ] && [[ "$GV" == '>='* ]] && [ "$GU$GS$GQ" = "---" ]; } && ok "git row: '$GV' on platform system, - - -" || bad "git row is wrong: $GV $GP"
sed -n '1,/^[^#]/p' "$TSV" | grep -qi 'pypi-linux-x64' && sed -n '1,/^[^#]/p' "$TSV" | grep -qi 'system' && sed -n '1,/^[^#]/p' "$TSV" | grep -q '>=' && ok "the header comment explains pypi-linux-x64, system and >=" || bad "header comment does not explain the new row kinds"

echo "== readers keep working with the new rows"
out=$(bash "$CHECKS/fetch-tool.sh" semgrep "$T/ft" 2>&1); rc=$?
{ [ $rc -eq 2 ] && echo "$out" | grep -q "COULD NOT CHECK" && echo "$out" | grep -qi "semgrep" ; } && ok "fetch-tool.sh refuses the semgrep row cleanly (2)" || { bad "fetch-tool semgrep (rc=$rc)"; echo "$out" | tail -3; }
out=$(bash "$CHECKS/fetch-tool.sh" git "$T/ft" 2>&1); rc=$?
{ [ $rc -eq 2 ] && echo "$out" | grep -q "COULD NOT CHECK"; } && ok "fetch-tool.sh refuses the git row cleanly (2)" || bad "fetch-tool git (rc=$rc)"
[ ! -e "$T/ft/semgrep-$SV" ] && ok "fetch-tool.sh created nothing for semgrep" || bad "fetch-tool left files for semgrep"
grep -n "tools.tsv" "$CHECKS/build.sh" | grep -q . && awk -F'\t' '$1=="node"{n++} $1=="bun"{b++} END{exit !(n==2&&b==2)}' "$TSV" && ok "build.sh reads node and bun by name; the new rows do not collide" || bad "build.sh readers"

echo "== update-tools.sh with the new rows"
UT="$T/ut"; mkdir -p "$UT/srv" "$UT/checks"
cat > "$UT/curl" <<'STUB'
#!/bin/sh
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
f="$UT_SRV/$(echo "$url" | sed 's|^https://||; s|/|_|g')"; [ -f "$f" ] || { echo "stub curl: 404 $url" >&2; exit 22; }
cp "$f" "$out"
STUB
chmod +x "$UT/curl"; export UT_SRV="$UT/srv"
H1=$(printf 'c%.0s' $(seq 64)); H2=$(printf 'd%.0s' $(seq 64))
printf '%s  gitleaks_9.9.9_linux_x64.tar.gz\n%s  gitleaks_9.9.9_darwin_arm64.tar.gz\n' "$H1" "$H2" > "$UT/srv/github.com_gitleaks_gitleaks_releases_download_v9.9.9_gitleaks_9.9.9_checksums.txt"
cp "$TSV" "$UT/checks/tools.tsv"; cp "$LOCK" "$UT/checks/semgrep-requirements.txt"
before_sem=$(srow); before_git=$(awk -F'\t' '$1=="git"' "$TSV"); before_lock=$(cat "$LOCK")
CHECKS_TOOLS_FILE="$UT/checks/tools.tsv" UPDATE_TOOLS_CURL="$UT/curl" UPDATE_TOOLS_TEST_CMD=true bash "$CHECKS/update-tools.sh" gitleaks 9.9.9 >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ok "bumping gitleaks works with the new rows present" || bad "bump gitleaks (rc=$rc)"
[ "$(awk -F'\t' '$1=="semgrep" && $3=="pypi-linux-x64"' "$UT/checks/tools.tsv")" = "$before_sem" ] && [ "$(awk -F'\t' '$1=="git"' "$UT/checks/tools.tsv")" = "$before_git" ] && [ "$(cat "$UT/checks/semgrep-requirements.txt")" = "$before_lock" ] && ok "bumping gitleaks leaves the semgrep row, the git row and the lock byte-identical" || bad "a gitleaks bump changed the semgrep or git row"
# supabase bump: release asset names supabase_<v>_linux_amd64.tar.gz / _darwin_arm64.tar.gz, checksum file checksums.txt
H5=$(printf 'e%.0s' $(seq 64)); H6=$(printf 'f%.0s' $(seq 64)); H7=$(printf '7%.0s' $(seq 64))
printf '%s  supabase_9.9.9_linux_amd64.tar.gz\n%s  supabase_9.9.9_darwin_arm64.tar.gz\n%s  supabase_9.9.9_linux_arm64.tar.gz\n' "$H5" "$H6" "$H7" > "$UT/srv/github.com_supabase_cli_releases_download_v9.9.9_checksums.txt"
cp "$UT/checks/tools.tsv" "$UT/checks/tools.before-sb"
CHECKS_TOOLS_FILE="$UT/checks/tools.tsv" UPDATE_TOOLS_CURL="$UT/curl" UPDATE_TOOLS_TEST_CMD=true bash "$CHECKS/update-tools.sh" supabase 9.9.9 >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ok "bumping supabase works" || bad "bump supabase (rc=$rc)"
[ "$(awk -F'\t' '$1=="supabase" && $3=="linux-x64" {print $2, $4, $5, $6}' "$UT/checks/tools.tsv")" = "9.9.9 https://github.com/supabase/cli/releases/download/v9.9.9/supabase_9.9.9_linux_amd64.tar.gz $H5 supabase" ] && [ "$(awk -F'\t' '$1=="supabase" && $3=="darwin-arm64" {print $2, $4, $5, $6}' "$UT/checks/tools.tsv")" = "9.9.9 https://github.com/supabase/cli/releases/download/v9.9.9/supabase_9.9.9_darwin_arm64.tar.gz $H6 supabase" ] && ok "the supabase rows carry the new version, asset url, checksum and inner path" || bad "supabase rows after the bump are wrong"
[ "$(grep -v '^supabase'"$TAB" "$UT/checks/tools.tsv")" = "$(grep -v '^supabase'"$TAB" "$UT/checks/tools.before-sb")" ] && ok "bumping supabase leaves every other row and comment byte-identical" || bad "a supabase bump changed another row"
cp "$UT/checks/tools.before-sb" "$UT/checks/tools.tsv"
CHECKS_TOOLS_FILE="$UT/checks/tools.tsv" UPDATE_TOOLS_CURL="$UT/curl" UPDATE_TOOLS_TEST_CMD=true bash "$CHECKS/update-tools.sh" supabase 8.8.8 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && cmp -s "$UT/checks/tools.tsv" "$UT/checks/tools.before-sb"; } && ok "a supabase bump with no checksum file fails (2) and changes nothing" || bad "supabase bump without checksums (rc=$rc)"
# semgrep bump: PyPI JSON by pattern, regenerate the lock through uv, keep the other rows
WH="semgrep-9.9.9-cp310.cp311.cp312.cp313.cp314.py310.py311.py312.py313.py314-none-manylinux_2_35_x86_64.whl"
S3=$(printf '3%.0s' $(seq 64)); S4=$(printf '4%.0s' $(seq 64))
mkjson() {  # mkjson <host-of-the-x86_64-wheel>
cat > "$UT/srv/pypi.org_pypi_semgrep_9.9.9_json" <<JSON
{"urls":[
 {"filename":"semgrep-9.9.9-none-macosx_11_0_arm64.whl","url":"https://files.pythonhosted.org/packages/aa/semgrep-9.9.9-none-macosx_11_0_arm64.whl","digests":{"sha256":"$S4"}},
 {"filename":"semgrep-9.9.9-none-manylinux_2_35_aarch64.whl","url":"https://files.pythonhosted.org/packages/bb/semgrep-9.9.9-none-manylinux_2_35_aarch64.whl","digests":{"sha256":"$S4"}},
 {"filename":"$WH","url":"https://$1/packages/cc/$WH","digests":{"sha256":"$S3"}},
 {"filename":"semgrep-9.9.9-none-musllinux_1_2_x86_64.whl","url":"https://files.pythonhosted.org/packages/dd/semgrep-9.9.9-none-musllinux_1_2_x86_64.whl","digests":{"sha256":"$S4"}},
 {"filename":"semgrep-9.9.9.tar.gz","url":"https://files.pythonhosted.org/packages/ee/semgrep-9.9.9.tar.gz","digests":{"sha256":"$S4"}}]}
JSON
}
# a stand-in for 'uv pip compile': writes a lock that pins semgrep==<version from stdin> with $UT_LOCKSHA
cat > "$UT/uv" <<'STUB'
#!/bin/sh
echo "$@" > "$UT_UVARGS"; v=$(sed -n 's/^semgrep==//p'); out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; *) shift;; esac; done
printf 'semgrep==%s \\\n    --hash=sha256:%s\n' "$v" "$UT_LOCKSHA" > "$out"
STUB
chmod +x "$UT/uv"; export UT_UVARGS="$UT/uv.args"
sut() { CHECKS_TOOLS_FILE="$UT/checks/tools.tsv" UPDATE_TOOLS_CURL="$UT/curl" UPDATE_TOOLS_UV="$UT/uv" UPDATE_TOOLS_TEST_CMD=true bash "$CHECKS/update-tools.sh" semgrep "$@"; }
resetut() { cp "$TSV" "$UT/checks/tools.tsv"; cp "$LOCK" "$UT/checks/semgrep-requirements.txt"; }
resetut; mkjson files.pythonhosted.org; export UT_LOCKSHA=$S3
out=$(sut 9.9.9 2>&1); rc=$?
[ $rc -eq 0 ] && ok "update semgrep: exit 0" || { bad "update semgrep (rc=$rc)"; echo "$out" | tail -4; }
new=$(awk -F'\t' '$1=="semgrep"' "$UT/checks/tools.tsv")
{ echo "$new" | grep -q "^semgrep${TAB}9.9.9${TAB}pypi-linux-x64${TAB}https://files.pythonhosted.org/packages/cc/$WH${TAB}$S3${TAB}$LOCK_REL\$"; } && ok "update semgrep: the one manylinux x86_64 wheel (not arm64, musl, mac, sdist) with its sha256 and the lock path" || { bad "update semgrep row: $new"; }
grep -q "^semgrep==9.9.9" "$UT/checks/semgrep-requirements.txt" && ok "update semgrep: the lock is regenerated for the new version" || bad "update semgrep: lock not regenerated"
grep -q -- '--generate-hashes' "$UT/uv.args" && grep -q -- '--only-binary' "$UT/uv.args" && grep -q 'x86_64-manylinux_2_35' "$UT/uv.args" && grep -q -- '--python-version 3.13' "$UT/uv.args" && ok "update semgrep: uv gets --generate-hashes --only-binary :all: --python-version 3.13 and the tag of the chosen wheel" || { bad "uv arguments"; cat "$UT/uv.args"; }
{ [ "$(awk -F'\t' '$1!="semgrep"' "$UT/checks/tools.tsv")" = "$(awk -F'\t' '$1!="semgrep"' "$TSV")" ]; } && ok "update semgrep: every other row is unchanged" || bad "update semgrep changed another row"
resetut; mkjson evil.example; before=$(cat "$UT/checks/tools.tsv"); sut 9.9.9 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/checks/tools.tsv")" = "$before" ]; } && ok "update semgrep: a wheel url outside files.pythonhosted.org -> 2, untouched" || bad "wheel host not checked (rc=$rc)"
resetut; mkjson files.pythonhosted.org; export UT_LOCKSHA=$S4; before=$(cat "$UT/checks/tools.tsv"); blk=$(cat "$UT/checks/semgrep-requirements.txt"); sut 9.9.9 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/checks/tools.tsv")" = "$before" ] && [ "$(cat "$UT/checks/semgrep-requirements.txt")" = "$blk" ]; } && ok "update semgrep: the new lock lacks the wheel's sha256 -> 2, rows and lock restored" || bad "lock without the wheel sha accepted (rc=$rc)"
resetut; rm -f "$UT/srv/pypi.org_pypi_semgrep_9.9.9_json"; before=$(cat "$UT/checks/tools.tsv"); sut 9.9.9 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/checks/tools.tsv")" = "$before" ]; } && ok "update semgrep: PyPI JSON cannot be fetched -> 2, untouched" || bad "failed PyPI fetch (rc=$rc)"
resetut; mkjson files.pythonhosted.org; export UT_LOCKSHA=$S3; grep -v manylinux "$UT/srv/pypi.org_pypi_semgrep_9.9.9_json" > /dev/null
python3 -I -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));d["urls"].append(dict(d["urls"][2],filename=d["urls"][2]["filename"].replace("2_35","2_28")));json.dump(d,open(p,"w"))' "$UT/srv/pypi.org_pypi_semgrep_9.9.9_json"
before=$(cat "$UT/checks/tools.tsv"); sut 9.9.9 >/dev/null 2>&1; rc=$?
{ [ $rc -eq 2 ] && [ "$(cat "$UT/checks/tools.tsv")" = "$before" ]; } && ok "update semgrep: two manylinux x86_64 wheels -> 2 (never a guess)" || bad "ambiguous wheels (rc=$rc)"

echo "== no second source of a semgrep version"
SCOPE=(.github checks evals hooks scripts tests scaffold templates examples Makefile)
scan_second_source() {  # scan_second_source <root>: prints every hard-coded semgrep version
  local r="$1" d files=()
  for d in "${SCOPE[@]}"; do [ -e "$r/$d" ] && files+=("$d"); done
  ( cd "$r" && grep -rnE --exclude=tools.tsv --exclude=semgrep-requirements.txt --exclude=test-tools.sh \
      -i -e 'semgrep[a-z_-]*["'"'"']?[[:space:]]*[=@:~<>!]*[[:space:]]*["'"'"']?v?[0-9]+\.[0-9]+' -e "$SV" "${files[@]}" 2>/dev/null )
}
hits=$(scan_second_source "$ROOT"); [ -z "$hits" ] && ok "no workflow or script hard-codes a semgrep version (scope: ${SCOPE[*]})" || { bad "hard-coded semgrep version"; echo "$hits" | sed 's/^/       /'; }
mkdir -p "$T/ss/.github/workflows" "$T/ss/tests"; echo "run: pip install semgrep==1.2.3" > "$T/ss/.github/workflows/x.yml"
[ -n "$(scan_second_source "$T/ss")" ] && ok "the scan catches 'semgrep==1.2.3'" || bad "scan misses semgrep=="
echo "# 1.188.0 needs 3.10" > "$T/ss/.github/workflows/x.yml"; [ -n "$(scan_second_source "$T/ss")" ] && ok "the scan catches the bare current version string" || bad "scan misses the bare version"
# Accepted limits: a version split across a variable (V=1.189.0; semgrep==$V), and files outside SCOPE (a new root
# requirements-ci.txt, say). Add the file to SCOPE when one appears.
# the forms the first pattern missed (review T25-final point 3); each in a workflow, and once in the root Makefile
while IFS='|' read -r label line; do
  echo "$line" > "$T/ss/.github/workflows/x.yml"; rm -f "$T/ss/Makefile"
  [ -n "$(scan_second_source "$T/ss")" ] && ok "the scan catches $label" || bad "scan misses $label"
done <<'MUT'
a range, pip install 'semgrep>=1.150'|run: pip install 'semgrep>=1.150'
a compatible release, semgrep~=1.189|run: pip install semgrep~=1.189
an image tag, semgrep/semgrep:1.189.0|image: semgrep/semgrep:1.189.0
an env var, SEMGREP_VERSION=1.189.0|SEMGREP_VERSION=1.189.0
an env var in upper and lower case, Semgrep_Version: 1.189.0|Semgrep_Version: 1.189.0
a hyphenated key, semgrep-version: "1.189.0"|semgrep-version: "1.189.0"
a uv tool pin, semgrep@1.189.0|run: uv tool install semgrep@1.189.0
pipx with quotes, 'semgrep==1.188.0'|run: pipx install 'semgrep==1.188.0'
MUT
echo "semgrep:" > "$T/ss/.github/workflows/x.yml"; echo "	pip install semgrep==1.2.3" > "$T/ss/Makefile"
[ -n "$(scan_second_source "$T/ss")" ] && ok "the scan reads the root Makefile" || bad "scan misses the Makefile"
echo "run: semgrep scan --config auto" > "$T/ss/.github/workflows/x.yml"; echo "	semgrep --version" > "$T/ss/Makefile"
[ -z "$(scan_second_source "$T/ss")" ] && ok "the scan ignores semgrep without a version (control)" || bad "scan flags a command without a version"
rm -f "$T/ss/Makefile"

echo "== C1 stops on a git below the row's minimum"
GMIN=${GV#>=}
mkgit() {  # mkgit <name> <version text>
  printf '#!/bin/sh\necho "git version %s"\n' "$2" > "$T/$1"; chmod +x "$T/$1"
}
gv() { CHECKS_GIT_VERSION_CMD="$T/$1" bash -c 'source "$1/lib/common.sh"; require_git_min "$2"' _ "$CHECKS" "${2:-$GMIN}" 2>&1; }
mkgit g-old 1.0.0;                    out=$(gv g-old); rc=$?; { [ $rc -eq 2 ] && echo "$out" | grep -q "COULD NOT CHECK"; } && ok "git 1.0.0 < $GMIN -> COULD NOT CHECK (2)" || bad "old git accepted (rc=$rc)"
mkgit g-apple "999.54.0 (Apple Git-157)"; gv g-apple >/dev/null; [ $? -eq 0 ] && ok "'999.54.0 (Apple Git-157)' parses and passes" || bad "Apple-style version"
mkgit g-apple2 "2.54.0 (Apple Git-157)"; gv g-apple2 2.46 >/dev/null; [ $? -eq 0 ] && ok "'2.54.0 (Apple Git-157)' >= 2.46" || bad "Apple Git 2.54.0"
mkgit g-rc "2.46.0.rc0";                gv g-rc 2.46 >/dev/null; [ $? -eq 0 ] && ok "'2.46.0.rc0' parses as 2.46.0 (>= 2.46)" || bad "rc version"
mkgit g-245 "2.45.2";                   out=$(gv g-245 2.46); rc=$?; [ $rc -eq 2 ] && ok "2.45.2 < 2.46 -> 2" || bad "2.45.2 vs 2.46 (rc=$rc)"
[ "$GMIN" = "2.41" ] && ok "the git row's minimum is 2.41 (GIT_ATTR_SOURCE arrived in 2.41.0)" || bad "git minimum is $GMIN, not 2.41"
mkgit g-240 "2.40.0";                   out=$(gv g-240); rc=$?; { [ $rc -eq 2 ] && echo "$out" | grep -q "2.40.0 is older than 2.41"; } && ok "git 2.40.0 -> COULD NOT CHECK (2), names 2.41" || bad "2.40.0 accepted (rc=$rc)"
mkgit g-241 "2.41.0";                   gv g-241 >/dev/null; [ $? -eq 0 ] && ok "git 2.41.0 passes" || bad "2.41.0 refused"
grep -rnE 'git 2\.40|2\.42-2\.45|2\.42 to' "$ROOT/checks" "$ROOT/docs/gate.md" | grep -q . && bad "a stale git 2.40 / 2.42-2.45 remains" || ok "no stale git 2.40 or 2.42-2.45 in checks/ or docs/gate.md"
mkgit g-same "$GMIN.0";                 gv g-same >/dev/null; [ $? -eq 0 ] && ok "exactly the minimum passes" || bad "the minimum itself"
printf '#!/bin/sh\necho "not a version"\n' > "$T/g-junk"; chmod +x "$T/g-junk"; gv g-junk >/dev/null; [ $? -eq 2 ] && ok "an unparsable git --version -> 2" || bad "junk version"
# the real check runs the /usr/bin git through clean_env, and secrets.sh calls it before anything else
grep -q 'require_git_min' "$CHECKS/secrets.sh" && ok "secrets.sh calls require_git_min" || bad "secrets.sh does not check the git version"
grep -n 'clean_env.*git --version\|clean_env "\${CHECKS_GIT_VERSION_CMD' "$CHECKS/lib/common.sh" | grep -q . && ok "the version comes from 'clean_env git --version' (the /usr/bin git C1 uses)" || bad "version is not read through clean_env"

echo "== the semgrep install step (install-semgrep.sh)"
INST="$CHECKS/install-semgrep.sh"
[ -f "$INST" ] && ok "checks/install-semgrep.sh exists" || bad "checks/install-semgrep.sh is missing"
if [ -f "$INST" ]; then
  stubuname() { mkdir -p "$T/bin-$1"; printf '#!/bin/sh\ncase "$1" in -s) echo %s;; -m) echo %s;; *) echo %s;; esac\n' "$2" "$3" "$2" > "$T/bin-$1/uname"; printf '#!/bin/sh\necho "glibc %s"\n' "$4" > "$T/bin-$1/getconf"; chmod +x "$T/bin-$1/"*; }
  run_inst() { PATH="$T/bin-$1:$PATH" INSTALL_SEMGREP_DRY_RUN=1 bash "$INST" "$T/venv-$1" 2>&1; }
  stubuname arm Linux aarch64 2.39; out=$(run_inst arm); rc=$?; { [ $rc -eq 2 ] && echo "$out" | grep -qi "x86_64"; } && ok "install-semgrep: aarch64 -> 2 with a clear message" || { bad "arm64 (rc=$rc)"; echo "$out" | tail -3; }
  stubuname mac Darwin arm64 2.39; out=$(run_inst mac); rc=$?; [ $rc -eq 2 ] && ok "install-semgrep: macOS -> 2" || bad "darwin (rc=$rc)"
  stubuname old Linux x86_64 2.31; out=$(run_inst old); rc=$?; { [ $rc -eq 2 ] && echo "$out" | grep -q "2.34" && echo "$out" | grep -q "2.31"; } && ok "install-semgrep: glibc 2.31 < the wheel's manylinux_2_34 -> 2, names both" || { bad "old glibc (rc=$rc)"; echo "$out" | tail -3; }
  stubuname good Linux x86_64 2.39; out=$(run_inst good); rc=$?; [ $rc -eq 0 ] && echo "$out" | grep -q -- "--require-hashes" && echo "$out" | grep -q -- "--no-deps" && echo "$out" | grep -q -- "--only-binary :all:" && ok "install-semgrep: x86_64 glibc 2.39 -> installs with --require-hashes --no-deps --only-binary :all: (dry run)" || { bad "good platform (rc=$rc)"; echo "$out" | tail -5; }
  echo "$out" | tail -1 | grep -q '/exposed$' && ok "install-semgrep: the last line is <venv>/exposed (not <venv>/bin)" || bad "install-semgrep last line: $(echo "$out" | tail -1)"
  # a full run with stubbed uv: the printed directory holds only symlinks to semgrep and pysemgrep, no python*
  mkdir -p "$T/bin-full"; cp "$T/bin-good/"* "$T/bin-full/"
  cat > "$T/bin-full/uv" <<'UV'
#!/bin/sh
if [ "$1" = venv ]; then for a; do v="$a"; done; mkdir -p "$v/bin"
  for f in python python3 python3.13 pip; do printf '#!/bin/sh\nexit 0\n' > "$v/bin/$f"; done
  for f in semgrep pysemgrep; do printf '#!/bin/sh\necho %s\n' "$UT_SGVER" > "$v/bin/$f"; done; chmod +x "$v/bin/"*; fi
exit 0
UV
  chmod +x "$T/bin-full/uv"
  out=$(UT_SGVER=$SV PATH="$T/bin-full:$PATH" bash "$INST" "$T/venv-full" 2>&1); rc=$?; exp=$(echo "$out" | tail -1)
  { [ $rc -eq 0 ] && [ -d "$exp" ]; } && ok "install-semgrep (stubbed uv): runs, prints a directory" || { bad "stubbed full run (rc=$rc)"; echo "$out" | tail -3; }
  [ "$(ls "$exp" 2>/dev/null | sort | paste -sd' ' -)" = "pysemgrep semgrep" ] && ok "the printed directory holds exactly semgrep and pysemgrep" || bad "printed directory holds: $(ls "$exp" 2>/dev/null | paste -sd' ' -)"
  ls "$exp" 2>/dev/null | grep -q '^python' && bad "the printed directory has a python*" || ok "the printed directory has no python* (GITHUB_PATH must not shadow the system python3)"
  { [ -L "$exp/semgrep" ] && [ -L "$exp/pysemgrep" ] && [ "$("$exp/semgrep")" = "$SV" ]; } && ok "both are symlinks into the venv and work" || bad "exposed entries are not working symlinks"
  # the lock must pin the row's version and contain the row's wheel sha
  mkdir -p "$T/lk/checks"; cp "$TSV" "$T/lk/checks/tools.tsv"; printf 'semgrep==0.0.1 \\\n    --hash=sha256:%s\n' "$SSHA" > "$T/lk/checks/semgrep-requirements.txt"
  out=$(PATH="$T/bin-good:$PATH" CHECKS_TOOLS_FILE="$T/lk/checks/tools.tsv" INSTALL_SEMGREP_DRY_RUN=1 bash "$INST" "$T/venv-lk" 2>&1); rc=$?; [ $rc -eq 2 ] && ok "install-semgrep: a lock pinning another version -> 2" || bad "lock version not checked (rc=$rc)"
  printf 'semgrep==%s \\\n    --hash=sha256:%s\n' "$SV" "$H" > "$T/lk/checks/semgrep-requirements.txt"
  out=$(PATH="$T/bin-good:$PATH" CHECKS_TOOLS_FILE="$T/lk/checks/tools.tsv" INSTALL_SEMGREP_DRY_RUN=1 bash "$INST" "$T/venv-lk" 2>&1); rc=$?; [ $rc -eq 2 ] && ok "install-semgrep: a lock without the row's wheel sha256 -> 2" || bad "lock sha not checked (rc=$rc)"
fi

echo "== workflows install semgrep from the row, hash-checked"
for wf in semgrep.yml platform-ci.yml; do
  f="$ROOT/.github/workflows/$wf"
  grep -q 'install-semgrep.sh' "$f" && ok "$wf installs through checks/install-semgrep.sh" || bad "$wf does not use install-semgrep.sh"
  grep -q 'tail -1 .*>> "\$GITHUB_PATH"' "$f" && ! grep -qE 'semgrep-venv/bin|venv/bin' "$f" && ok "$wf puts only the script's last line (the exposed dir) on GITHUB_PATH" || bad "$wf puts something else on GITHUB_PATH"
  grep -qE 'pipx install|pip install .*semgrep' "$f" && bad "$wf still installs semgrep by name" || ok "$wf has no install by name"
  grep -q 'actions/setup-python' "$f" && grep -q "python-version: '3.13'" "$f" && ok "$wf pins Python 3.13 (the version the lock is proven on)" || bad "$wf does not pin Python 3.13"
done
awk '/Install Semgrep/{i=NR} /Checkout homelab-platform for the scan script/{c=NR} END{exit !(c&&i&&i>c)}' "$ROOT/.github/workflows/semgrep.yml" && ok "semgrep.yml installs after the .platform checkout" || bad "semgrep.yml installs before .platform is checked out"
pc="$ROOT/.github/workflows/platform-ci.yml"
grep -q 'id: py' "$pc" && grep -q 'update-environment: false' "$pc" && grep -q 'steps.py.outputs.python-path' "$pc" && ok "platform-ci.yml: setup-python does not replace the system python3 (id: py, update-environment: false, PATH for the install only)" || bad "platform-ci.yml setup-python replaces the system python3"
grep -q 'system python3' "$pc" && ok "platform-ci.yml says why (the self-tests use the system python3, which has PyYAML)" || bad "platform-ci.yml lacks the reason comment"
grep -q '\.platform/checks/install-semgrep.sh' "$ROOT/.github/workflows/semgrep.yml" && ok "semgrep.yml reads .platform/checks" || bad "semgrep.yml does not use .platform/checks"
grep -q 'tools.tsv' "$ROOT/docs/gate.md" && grep -q 'pypi-linux-x64' "$ROOT/docs/gate.md" && grep -q 'system' "$ROOT/docs/gate.md" && ok "docs/gate.md describes tools.tsv and both new row kinds" || bad "docs/gate.md lacks the tools.tsv section"

echo "== test-semgrep-scan.sh compares the semgrep on PATH with the row"
grep -q 'tools.tsv' "$ROOT/tests/platform/test-semgrep-scan.sh" && ok "test-semgrep-scan.sh reads the row" || bad "test-semgrep-scan.sh does not compare with the row"

echo; echo "tools: $PASS passed, $FAILN failed"; [ "$FAILN" -eq 0 ]
