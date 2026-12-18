#!/usr/bin/env bash
# C1 secrets: gitleaks over the full history of the checked-out commit.
# Usage: checks/secrets.sh <repo-dir> [--policy-dir <dir>] [--must-run]. Exit 0 passed, 1 violation, 2 could not check.
# Old cases: the policy's .gitleaksignore (the repo's own, unless the gate gives --policy-dir); every
# fingerprint needs a '# reason' line directly above. Allowlist: checks.secrets.allow in the policy config.
#
# Limits (stated, printed on every run as 'limits:'):
#   - content git treats as binary (a NUL byte, UTF-16 text) is not scanned by gitleaks, and a commit that also
#     changes a text file still counts as scanned;
#   - content inside compressed or committed git objects (a committed .git directory, archives) is not scanned;
#   - a secret whose shape no rule knows (gitleaks' defaults plus the platform rules in gitleaks-default.toml) is
#     not found; a 're_' key made only of letters and '_' is read as an identifier (see that file);
#   - a fingerprint or allowlist commit id names a commit: after a squash or rebase merge the id changes and the
#     entry has to be listed again on the default branch (docs/gate.md).
set -u
source "$(dirname "$0")/lib/common.sh"
need_repo "$@"
load_config secrets
skip_if_off secrets

WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"; TOOLDIR="$(mktemp -d "$WORK/checks-tools.XXXXXX")" || check_stop "no temp dir"
trap 'rm -rf "$TOOLDIR"' EXIT
require_git_min
GL=$(bash "$CHECKS_DIR/fetch-tool.sh" gitleaks "${CHECKS_TOOLS_DIR:-$TOOLDIR}") || exit 2

git_() { clean_env git -C "$REPO" "$@"; }
[ "$(git_ rev-parse --is-shallow-repository)" = "false" ] || check_stop "shallow clone: fetch full history (fetch-depth: 0)"
COMMITS=$(git_ rev-list --count HEAD 2>/dev/null) || check_stop "cannot count commits"
[ "${COMMITS:-0}" -gt 0 ] || check_stop "0 commits to scan"

[ -f "$REPO/.gitleaks.toml" ] && echo "note: $REPO/.gitleaks.toml is ignored by the gate (platform default rules only)"

# Old cases and allowlist come from the POLICY dir only (the default branch's copy in the gate).
# Old cases: each fingerprint needs a reason comment on the line directly above.
IGN="$POLICY/.gitleaksignore"; BAD=0; LISTED=0
if [ -f "$IGN" ]; then
  prev=""
  while IFS= read -r line || [ -n "$line" ]; do
    t="${line#"${line%%[![:space:]]*}"}"
    case "$t" in
      "") ;;
      "#"*) ;;
      *) LISTED=$((LISTED+1))
         p="${prev#"${prev%%[![:space:]]*}"}"
         if ! printf '%s' "$t" | grep -qE '^[0-9a-f]{40}:.+:[A-Za-z0-9._-]+:[0-9]+$'; then
           check_fail "old case is not a full fingerprint: $t"
           check_fix "needs the full commit:file:rule:line (40 hex commit id first); a commit-less 'file:rule:line' would hide every later secret at that place"; exit 2; fi
         if [ "${p#\#}" = "$p" ] || [ -z "$(printf '%s' "${p#\#}" | tr -d '[:space:]')" ]; then
           check_fail "old case without a reason comment directly above: $t"; BAD=1; fi ;;
    esac
    prev="$line"
  done < "$IGN"
  [ "$BAD" -eq 0 ] || { check_fix "add a '# reason' line directly above each fingerprint in .gitleaksignore"; exit 1; }
fi

# Scan a fresh bare copy of HEAD's history, not the checkout: git applies .gitattributes (binary, -diff,
# textconv) of a work tree to 'git log -p', which would hide content from gitleaks (review F1). A bare
# repo ignores committed attributes on most gits, but 2.43 to 2.45.2 read them from HEAD, so every git on the mirror also gets
# an empty attribute source (GIT_ATTR_SOURCE, below). HOME is a temp dir so no user-level attributes apply either.
# -m shows the diff of merge commits (F2). gitleaks runs in a fresh dir (see GLWD), so the only ignore file it can read
# is the policy's .gitleaksignore whose reasons were checked above (F7, 6-1).
# Exit code 7 is used for leaks so that any other non-zero (crash, bad path) is 'could not check'.
# gitleaks also reads a .gitleaksignore from its working directory and from its source dir: it runs in a fresh
# empty dir holding only a copy of the policy's .gitleaksignore (whose reasons were checked above), and its
# source stays the bare mirror below, which has no work-tree files (review 6-1, V7-3).
GLWD="$TOOLDIR/glwd"; mkdir -p "$GLWD"; [ ! -f "$IGN" ] || cp "$IGN" "$GLWD/.gitleaksignore"
GLCFG="$TOOLDIR/gitleaks.toml"; ALLOWS=$(cfg_get allow)
python3 -I -c 'import json,sys;print(json.dumps({"allow":json.loads(sys.argv[1])}))' "$ALLOWS" >"$TOOLDIR/allow.json" || check_stop "cannot read the allow list"
python3 -I "$CHECKS_DIR/gl-config.py" "$CHECKS_DIR/gitleaks-default.toml" "$TOOLDIR/allow.json" >"$GLCFG" || check_stop "cannot build the gitleaks config"
NALLOW=$(python3 -I -c 'import json,sys;print(len(json.loads(sys.argv[1])))' "$ALLOWS")
mkdir -p "$TOOLDIR/empty"
if ! ( cd "$GLWD" && clean_env env HOME="$TOOLDIR/home" "$GL" dir "$TOOLDIR/empty" --config "$GLCFG" --no-banner >"$TOOLDIR/cfgcheck.log" 2>&1 ); then
  sed 's/\x1b\[[0-9;]*m//g' "$TOOLDIR/cfgcheck.log" | tail -3 >&2
  check_stop "gitleaks cannot load the generated config (an allow entry names a rule id that does not exist in the platform rule set?): checks.secrets.allow"
fi
echo "scope: $NALLOW allow entries from the policy config; extra platform rules: $(grep -c '^\[\[rules\]\]' "$CHECKS_DIR/gitleaks-default.toml")"
OUT=$(mktemp "$WORK/gl.XXXXXX"); trap 'rm -rf "$TOOLDIR" "$OUT" "$OUT.log"' EXIT
HEADSHA=$(git_ rev-parse HEAD) || check_stop "cannot resolve HEAD"
MIRROR="$TOOLDIR/mirror.git"; mkdir -p "$TOOLDIR/home"
# An attribute source that cannot carry attributes: gits 2.43 to 2.45.2 read .gitattributes from HEAD in a bare repo, so
# '* -diff' would hide diffs. GIT_ATTR_SOURCE (git 2.41) is inherited by the git that gitleaks starts itself.
EMPTY_TREE=$(clean_env git hash-object -t tree /dev/null) || check_stop "cannot make the empty tree id"
clean_env git init -q --bare "$MIRROR" || check_stop "cannot create scan copy"
clean_env git -C "$MIRROR" fetch -q --no-tags "$REPO" "+${HEADSHA}:refs/scan/head" || check_stop "cannot copy history for scanning"
clean_env git -C "$MIRROR" update-ref --no-deref HEAD "$HEADSHA" || check_stop "cannot set scan HEAD"
# gitleaks compares the ignore file with 'commit:file:rule:line' and with 'file:rule:line' as plain strings, so a file
# named '<listed commit>:f.txt' would spell a reviewed full fingerprint (review R6). While old cases are listed,
# no path in the scanned history may contain ':'.
if [ "$LISTED" -gt 0 ]; then
  COLON=$(clean_env env HOME="$TOOLDIR/home" GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_SOURCE="$EMPTY_TREE" git -C "$MIRROR" log -m --name-only -z --format= --no-renames HEAD | tr '\0' '\n' | grep -m3 ':' || true)
  if [ -n "$COLON" ]; then
    check_fail "a path in the history contains ':' while old cases are listed: $(printf '%s' "$COLON" | head -3 | tr '\n' ' ')"
    check_fix "rename the file (no ':' in the path); a ':' in a path can spell a reviewed fingerprint and hide a new secret"; exit 2
  fi
fi
echo "limits: content git treats as binary (a NUL byte, UTF-16 text) is not scanned by gitleaks, and a commit that also changes a text file still counts as scanned"
START=$(date +%s); rc=0
( cd "$GLWD" && clean_env env HOME="$TOOLDIR/home" GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_SOURCE="$EMPTY_TREE" "$GL" git "$MIRROR" \
    --config "$GLCFG" --ignore-gitleaks-allow \
    --log-opts "-m HEAD" --exit-code 7 --no-banner --redact --report-format json --report-path "$OUT" >"$OUT.log" 2>&1 ) || rc=$?
SECS=$(( $(date +%s) - START ))
SCANNED=$(sed 's/\x1b\[[0-9;]*m//g' "$OUT.log" | sed -n 's/.* \([0-9][0-9]*\) commits scanned.*/\1/p' | tail -1)
# gitleaks counts a commit when its diff touches at least one file that still exists after it (a commit
# that only deletes whole files is not counted); count the same way from the attribute-free copy.
EXPECTED=$(clean_env env HOME="$TOOLDIR/home" GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_SOURCE="$EMPTY_TREE" git -C "$MIRROR" log -m -p --no-color --no-ext-diff --no-textconv --format='@@@%H' HEAD 2>/dev/null |
  python3 -I -c 'import sys,re
seen=set(); cur=None
for raw in sys.stdin.buffer:
    if raw.startswith(b"@@@"): cur=raw[3:].strip(); continue
    if raw.startswith(b"+++ b/") or (raw.startswith(b"Binary files ") and b" and b/" in raw): seen.add(cur)
print(len(seen))' || echo "")
case "$rc" in 0|7)
  case "$SCANNED" in ""|*[!0-9]*) check_stop "gitleaks did not report how many commits it scanned (got '${SCANNED:-nothing}')";; esac
  case "$EXPECTED" in ""|*[!0-9]*) check_stop "could not count the commits that add content (got '${EXPECTED:-nothing}')";; esac
  [ "$SCANNED" = "$EXPECTED" ] || check_stop "gitleaks scanned $SCANNED commits but $EXPECTED commits of the $COMMITS add content (a check that scanned less than it should)";;
esac
case "$rc" in
  0) check_pass "no secrets: gitleaks scanned $SCANNED commits of $COMMITS ($LISTED old cases listed, ${SECS}s)"; exit 0 ;;
  7) check_fail "secrets found in history ($SCANNED commits scanned):"
     python3 -I -c 'import json,sys,collections
fs = json.load(open(sys.argv[1]))
for f in fs[:20]: print("  %s:%s rule=%s fingerprint=%s" % (f["File"],f["StartLine"],f["RuleID"],f["Fingerprint"]))
if len(fs) > 20: print("  ... and %d more" % (len(fs) - 20))
c = collections.Counter(f["RuleID"] for f in fs)
print("  by rule: " + ", ".join("%s=%d" % (k, v) for k, v in sorted(c.items())) + " (%d findings)" % len(fs))' "$OUT" >&2 || true
     check_fix "rotate the secret; for a reviewed false positive add its fingerprint to .gitleaksignore with a '# reason' line above"
     exit 1 ;;
  *) tail -5 "$OUT.log" >&2; check_stop "gitleaks failed to run (exit $rc)" ;;
esac
