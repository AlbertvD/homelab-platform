#!/usr/bin/env bash
# One worktree per task, next to the repo, never inside it.
#
#   worktree.sh new <repo-dir> <task> [base]   make <repo-dir>-worktrees/<task> on branch <task>
#   worktree.sh remove <repo-dir> <task>       remove it once the work is merged and the folder is clean
#
# new:    fetches origin, then branches from [base] (default: origin/<default branch>).
#         Refuses when the folder or the branch already exists.
# remove: refuses unless the branch is merged into origin's default branch and the folder is clean.
#         Also refuses when the folder holds ignored files that no install or build makes again (anything outside
#         node_modules, dist, dist-prerender, .husky/_, .react-router, supabase/.temp and .branches, and caches):
#         they would go with the folder. Move or delete them yourself.
#         "Merged" is checked two ways, and the output says which one held:
#           ancestor  the branch tip is in the default branch's history (merge or rebase)
#           tree      merging the branch into the default branch changes nothing (squash merge)
#         Deletes the worktree and its branch. Never touches the main checkout.

set -euo pipefail

die() { echo "worktree: $*" >&2; exit "${2:-1}"; }
usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[ $# -ge 1 ] || usage
cmd="$1"; shift
[ $# -ge 2 ] || usage
repo="${1%/}"; task="$2"
[ -e "$repo/.git" ] || die "not a git checkout: $repo"
repo="$(cd "$repo" && pwd -P)"
wt_root="$repo-worktrees"
wt="$wt_root/$task"

# ignored paths that an install or a build makes again
REMADE='(^|/)(node_modules|dist|\.cache|__pycache__|\.pytest_cache|\.mypy_cache|\.ruff_cache|\.vite|\.turbo|\.husky/_|\.react-router|dist-prerender|supabase/\.(temp|branches))(/|$)|\.(tsbuildinfo|pyc)$|(^|/)\.eslintcache$'

# git against the repo, whatever the caller's GIT_* variables say
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$repo" "$@"; }

default_branch() {
  local ref
  ref="$(g symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)" || ref=""
  if [ -z "$ref" ]; then
    ref="$(g ls-remote --symref origin HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\(.*\)[[:space:]]HEAD$|origin/\1|p')"
  fi
  [ -n "$ref" ] || die "cannot tell origin's default branch"
  echo "${ref#origin/}"
}

case "$cmd" in
  new)
    base="${3:-}"
    g check-ref-format --branch "$task" >/dev/null 2>&1 || die "not a valid branch name: $task"
    [ ! -e "$wt" ] || die "folder exists: $wt"
    if g show-ref --verify --quiet "refs/heads/$task"; then die "branch exists: $task"; fi
    g fetch --quiet origin || die "fetch failed"
    [ -n "$base" ] || base="origin/$(default_branch)"
    mkdir -p "$wt_root"
    g worktree add --quiet --no-track -b "$task" "$wt" "$base" || die "could not create the worktree"
    echo "worktree: $wt (branch $task from $base)"
    ;;
  remove)
    [ -d "$wt" ] || die "no such worktree: $wt"
    g worktree list --porcelain | grep -qxF "worktree $wt" || die "not a registered worktree: $wt"
    # Only a worktree on a branch is removed: a detached HEAD may hold commits no branch has.
    branch="$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$wt" symbolic-ref -q --short HEAD)" \
      || die "refusing: $wt is not on a branch (detached HEAD); check out its branch first"
    default="$(default_branch)"
    [ "$branch" != "$default" ] || die "refusing: $wt is on the default branch"
    [ -z "$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$wt" status --porcelain --untracked-files=normal)" ] \
      || die "refusing: worktree is not clean (uncommitted or untracked files in $wt)"
    # status does not show ignored files, and 'worktree remove' deletes them without a word
    ignored="$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$wt" -c core.quotePath=false ls-files --others --ignored --exclude-standard)" \
      || die "cannot list the ignored files in $wt"
    kept="$(printf '%s' "$ignored" | grep -vE "$REMADE" || true)"
    if [ -n "$kept" ]; then
      echo "worktree: $(printf '%s\n' "$kept" | wc -l | tr -d ' ') ignored files in $wt would be deleted:" >&2
      printf '%s\n' "$kept" | awk 'NR<=20 {print "  " $0}' >&2
      die "refusing: keep what you need somewhere else, delete the rest, then run remove again"
    fi
    g fetch --quiet origin || die "fetch failed"
    target="origin/$default"
    how=""
    if g merge-base --is-ancestor "refs/heads/$branch" "$target"; then
      how="ancestor"
    else
      merged_tree="$(g merge-tree --write-tree "$target" "refs/heads/$branch" 2>/dev/null)" \
        || { merged_tree=""; echo "worktree: tree check unavailable or conflicting (needs git 2.38+); only the ancestor check counted" >&2; }
      if [ -n "$merged_tree" ] && [ "$merged_tree" = "$(g rev-parse "$target^{tree}")" ]; then
        how="tree"
      fi
    fi
    [ -n "$how" ] || die "refusing: branch $branch is not merged into $target (checked ancestor and tree)"
    g worktree remove "$wt"
    g branch -D "$branch" >/dev/null
    echo "worktree: removed $wt and branch $branch (merged into $target, checked by $how)"
    ;;
  *) usage ;;
esac
