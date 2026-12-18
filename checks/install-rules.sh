#!/usr/bin/env bash
# Copy the platform's rule files into a repo: <repo-dir>/.claude/rules/platform/, plus the stamp .platform-version
# (the full platform commit). Run it from the platform checkout at the commit the repo pins, then commit the result.
#
#   checks/install-rules.sh <repo-dir>
#
# Copy-on-install: the repo has no runtime dependency on the platform. The directory is MIRRORED: it is replaced with
# the template set, so a rerun is idempotent and removes orphans (a rule the platform dropped or renamed). Nothing
# outside .claude/rules/platform/ is touched; the repo's own rules in .claude/rules/*.md live beside it.
# Refuses (exit 2, nothing written): a platform dir that is not a git checkout, uncommitted or untracked changes under
# templates/rules (the stamp names a commit, so the copies must be that commit's), and a symlink at .claude,
# .claude/rules or .claude/rules/platform. The file list is checks/rules.py's, the same one C8 compares against.
# .platform-version is not loaded as a rule: Claude Code discovers .md files under .claude/rules/.
set -u
source "$(dirname "$0")/lib/common.sh"
TARGET=""
while [ $# -gt 0 ]; do
  case "$1" in
    --*) check_stop "unknown option: $1" ;;
    *) [ -z "$TARGET" ] || check_stop "unexpected argument: $1 (usage: install-rules.sh <repo-dir>)"; TARGET="$1"; shift ;;
  esac
done
[ -n "$TARGET" ] && [ -d "$TARGET" ] || check_stop "usage: install-rules.sh <repo-dir> (the repo to install into; '$TARGET' is not a directory)"
REPO="$(cd "$TARGET" && pwd -P)"
TOP=$(clean_env git -C "$REPO" rev-parse --show-toplevel 2>/dev/null) || check_stop "$REPO is not a git work tree"
[ "$(cd "$TOP" && pwd -P)" = "$REPO" ] || check_stop "$REPO is not the top of its git work tree ($TOP is); give the repo root"
for p in .claude .claude/rules .claude/rules/platform; do
  [ ! -L "$REPO/$p" ] || check_stop "$p in $REPO is a symlink: refusing to write through it (replace it with a real directory)"
done
[ ! -e "$REPO/.claude" ] || [ -d "$REPO/.claude" ] || check_stop ".claude in $REPO is not a directory"
[ ! -e "$REPO/.claude/rules" ] || [ -d "$REPO/.claude/rules" ] || check_stop ".claude/rules in $REPO is not a directory"

LIST=$(python3 -I "$CHECKS_DIR/rules.py" templates --require-clean) || exit 2
SHA=$(printf '%s\n' "$LIST" | sed -n 1p)
NAMES=$(printf '%s\n' "$LIST" | sed 1d)
[ -n "$NAMES" ] || check_stop "the platform has no rule templates"
PLAT="$(cd "$CHECKS_DIR/.." && pwd -P)"

mkdir -p "$REPO/.claude/rules" || check_stop "cannot create .claude/rules"
TMP=$(mktemp -d "$REPO/.claude/.platform-rules.XXXXXX") || check_stop "cannot make a temp dir under .claude"
trap 'rm -rf "${TMP:?}"' EXIT
n=0
while IFS= read -r name; do
  clean_env git -C "$PLAT" cat-file blob "HEAD:templates/rules/$name" > "$TMP/$name" || check_stop "cannot read template $name at $SHA"
  n=$((n+1))
done <<<"$NAMES"
printf '%s\n' "$SHA" > "$TMP/.platform-version"
chmod 755 "$TMP"; chmod 644 "$TMP"/* "$TMP"/.platform-version
rm -rf "${REPO:?}/.claude/rules/platform"
mv "$TMP" "$REPO/.claude/rules/platform" || check_stop "cannot move the new rules into place"
trap - EXIT
echo "installed $n rule files from homelab-platform at $SHA into $REPO/.claude/rules/platform (with the stamp .platform-version); commit it"
