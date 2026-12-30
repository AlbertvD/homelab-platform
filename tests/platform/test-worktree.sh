#!/usr/bin/env bash
# Tests for scripts/worktree.sh, using temporary repos (bare origin + clone).
set -euo pipefail

PLATFORM_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$PLATFORM_DIR/scripts/worktree.sh"

# A parent shell inside a hook or worktree exports GIT_*; they would point git at the wrong repo.
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

PASS=0; FAIL=0
WORK="$(mktemp -d /tmp/worktree-test.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

ok()   { echo "PASS: $1"; PASS=$((PASS + 1)); }
bad()  { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
# check <description> <expected exit> <actual exit>
check() { if [ "$2" -eq "$3" ]; then ok "$1"; else bad "$1 (expected exit $2, got $3)"; fi; }

# fresh <name>: makes $WORK/<name>/origin.git and $WORK/<name>/repo (clone, default branch "trunk")
fresh() {
  local d="$WORK/$1"
  mkdir -p "$d"
  git init -q --bare -b trunk "$d/origin.git"
  git clone -q "$d/origin.git" "$d/repo" 2>/dev/null
  git -C "$d/repo" checkout -q -b trunk
  echo one > "$d/repo/a.txt"; git -C "$d/repo" add a.txt; git -C "$d/repo" commit -q -m one
  git -C "$d/repo" push -q origin trunk
  git -C "$d/repo" remote set-head origin trunk
  REPO="$d/repo"; WT="$d/repo-worktrees"
}
run() { RC=0; OUT=$(bash "$SCRIPT" "$@" 2>&1) || RC=$?; }

echo; echo "--- worktree.sh self-tests ---"

# new: creates folder and branch from origin's default branch, after a fetch
fresh new
git clone -q "$WORK/new/origin.git" "$WORK/new/other" 2>/dev/null
echo two > "$WORK/new/other/b.txt"; git -C "$WORK/new/other" add b.txt; git -C "$WORK/new/other" commit -q -m two
git -C "$WORK/new/other" push -q origin HEAD:trunk
run new "$REPO" t1
check "new: exits 0" 0 "$RC"
[ -f "$WT/t1/b.txt" ] && ok "new: fetched first (sees newer origin commit)" || bad "new: fetched first"
[ "$(git -C "$WT/t1" rev-parse --abbrev-ref HEAD)" = t1 ] && ok "new: branch is the task name" || bad "new: branch name"
[ "$(git -C "$REPO" rev-parse --abbrev-ref HEAD)" = trunk ] && ok "new: main checkout stays on its branch" || bad "new: main checkout moved"

run new "$REPO" t1;            check "new: refuses when folder exists" 1 "$RC"
git -C "$REPO" branch t2 origin/trunk
run new "$REPO" t2;            check "new: refuses when branch exists" 1 "$RC"
case "$OUT" in *"branch exists"*) ok "new: says why (branch exists)";; *) bad "new: branch-exists reason missing: $OUT";; esac
[ ! -e "$WT/t2" ] && ok "new: no folder left after refusing on branch" || bad "new: folder left behind"
run new "$REPO";               check "new: refuses without a task" 2 "$RC"
run new "$REPO" "bad name";    check "new: refuses an invalid branch name" 1 "$RC"

# new with explicit base
git -C "$REPO" fetch -q origin
run new "$REPO" t3 origin/trunk~1
check "new: accepts a base" 0 "$RC"
[ ! -f "$WT/t3/b.txt" ] && ok "new: base is honoured" || bad "new: base ignored"

# remove: unmerged work is refused
fresh rm1
run new "$REPO" feat
echo work > "$WT/feat/w.txt"; git -C "$WT/feat" add w.txt; git -C "$WT/feat" commit -q -m work
run remove "$REPO" feat
check "remove: refuses an unmerged branch" 1 "$RC"
case "$OUT" in *"not merged"*) ok "remove: says why (not merged)";; *) bad "remove: reason missing: $OUT";; esac
[ -d "$WT/feat" ] && ok "remove: folder kept" || bad "remove: folder removed"

# remove: merged by a real merge (ancestor)
git -C "$WT/feat" push -q origin feat
git -C "$REPO" fetch -q origin
git clone -q "$WORK/rm1/origin.git" "$WORK/rm1/m" 2>/dev/null
git -C "$WORK/rm1/m" merge -q --no-ff origin/feat -m merge
git -C "$WORK/rm1/m" push -q origin HEAD:trunk
run remove "$REPO" feat
check "remove: merged (ancestor) removes" 0 "$RC"
case "$OUT" in *"checked by ancestor"*) ok "remove: says it was an ancestor";; *) bad "remove: method not named: $OUT";; esac
[ ! -d "$WT/feat" ] && ok "remove: folder gone" || bad "remove: folder still there"

# remove: squash merge counts (same tree on origin's default branch)
fresh sq
run new "$REPO" sq1
echo work > "$WT/sq1/w.txt"; git -C "$WT/sq1" add w.txt; git -C "$WT/sq1" commit -q -m work
git clone -q "$WORK/sq/origin.git" "$WORK/sq/m" 2>/dev/null
echo work > "$WORK/sq/m/w.txt"; git -C "$WORK/sq/m" add w.txt; git -C "$WORK/sq/m" commit -q -m "squash of sq1"
git -C "$WORK/sq/m" push -q origin HEAD:trunk
run remove "$REPO" sq1
check "remove: squash-merged (same tree) removes" 0 "$RC"
case "$OUT" in *"checked by tree"*) ok "remove: says it compared the tree";; *) bad "remove: method not named: $OUT";; esac

# remove: dirty worktree refused even when merged
fresh dirty
run new "$REPO" d1
git -C "$REPO" fetch -q origin   # d1 == trunk, so it is merged
echo scratch > "$WT/d1/untracked.txt"
run remove "$REPO" d1
check "remove: refuses a dirty worktree" 1 "$RC"
case "$OUT" in *"not clean"*) ok "remove: says why (not clean)";; *) bad "remove: reason missing: $OUT";; esac
[ -d "$WT/d1" ] && ok "remove: dirty folder kept" || bad "remove: dirty folder removed"

# remove: ignored files would be deleted with the folder, so it stops unless they can be made again
fresh ign
printf 'node_modules\ndist/\n.cache/\n*.tsbuildinfo\n__pycache__/\nonly.local\nout/\n.husky/_\n.react-router/\ndist-prerender/\n.temp/\n.branches/\n' > "$REPO/.gitignore"
git -C "$REPO" add .gitignore; git -C "$REPO" commit -q -m ignore; git -C "$REPO" push -q origin trunk
run new "$REPO" i1
mkdir -p "$WT/i1/node_modules/p" "$WT/i1/web/dist" "$WT/i1/.cache" "$WT/i1/__pycache__" "$WT/i1/out/deep"
touch "$WT/i1/node_modules/p/only.local" "$WT/i1/web/dist/a.js" "$WT/i1/.cache/c" "$WT/i1/__pycache__/m.pyc" "$WT/i1/x.tsbuildinfo"
mkdir -p "$WT/i1/.husky/_" "$WT/i1/.react-router/types" "$WT/i1/dist-prerender" "$WT/i1/t/supabase/.temp" "$WT/i1/supabase/.branches"
touch "$WT/i1/.husky/_/h" "$WT/i1/.react-router/types/r.ts" "$WT/i1/dist-prerender/p.html" "$WT/i1/t/supabase/.temp/v" "$WT/i1/supabase/.branches/b"
echo only-here > "$WT/i1/only.local"; echo only-here > "$WT/i1/out/deep/é report.md"
run remove "$REPO" i1
check "remove: refuses when ignored files would be lost" 1 "$RC"
case "$OUT" in *"ignored files"*"only.local"*) ok "remove: names them";; *) bad "remove: ignored files not named: $OUT";; esac
case "$OUT" in *"out/deep/é report.md"*) ok "remove: names a file in an ignored folder, spaces and all";; *) bad "remove: nested file not named: $OUT";; esac
case "$OUT" in *node_modules*|*dist/*|*.cache*|*pycache*|*tsbuildinfo*|*husky*|*react-router*|*dist-prerender*|*supabase*) bad "remove: lists what can be made again: $OUT";; *) ok "remove: does not list what can be made again";; esac
[ -f "$WT/i1/only.local" ] && ok "remove: the folder and its files are kept" || bad "remove: ignored file deleted"
rm "$WT/i1/only.local" "$WT/i1/out/deep/é report.md"
run remove "$REPO" i1
check "remove: only reproducible ignored files left -> removes" 0 "$RC"

# remove: a setting that hides untracked files from status does not hide them from the check
fresh hid
run new "$REPO" h1
git -C "$REPO" config status.showUntrackedFiles no
echo only-here > "$WT/h1/untracked.txt"
run remove "$REPO" h1
check "remove: refuses an untracked file also with showUntrackedFiles=no" 1 "$RC"
[ -f "$WT/h1/untracked.txt" ] && ok "remove: the hidden untracked file is kept" || bad "remove: untracked file deleted"

# remove: unknown task, and never the main checkout
run remove "$REPO" nothere;    check "remove: refuses an unknown task" 1 "$RC"
# remove: a worktree on the default branch is refused by the default-branch guard itself
git -C "$REPO" worktree add -q --force "$WT/dflt" trunk
run remove "$REPO" dflt;       check "remove: refuses a worktree on the default branch" 1 "$RC"
case "$OUT" in *"on the default branch"*) ok "remove: says why (default branch)";; *) bad "remove: default-branch reason missing: $OUT";; esac
[ -d "$WT/dflt" ] && ok "remove: default-branch folder kept" || bad "remove: default-branch folder removed"

# remove: a detached worktree with a commit that is nowhere else is refused and kept
fresh detached
run new "$REPO" det
echo lost > "$WT/det/lost.txt"; git -C "$WT/det" add lost.txt; git -C "$WT/det" commit -q -m only-here
git -C "$WT/det" checkout -q --detach
git -C "$WT/det" branch -q -D det
run remove "$REPO" det
check "remove: refuses a detached worktree" 1 "$RC"
case "$OUT" in *"not on a branch"*) ok "remove: says why (detached)";; *) bad "remove: detached reason missing: $OUT";; esac
[ -f "$WT/det/lost.txt" ] && ok "remove: detached folder kept with its commit" || bad "remove: detached work deleted"
[ -d "$REPO/.git" ] && ok "remove: main checkout untouched" || bad "remove: main checkout damaged"

# Makefile: test-platform stops when temp space is short. bash and python3 are stubs, so the suite itself does not run.
mkdir "$WORK/bin"; printf '#!/bin/sh\nexit 0\n' | tee "$WORK/bin/bash" > "$WORK/bin/python3"
printf '#!/bin/sh\nprintf "h\\nd 9 9 %%s\\n" "$DF"\n' > "$WORK/bin/df"; chmod +x "$WORK/bin/"*
for c in "2097152:0" "2097151:2" ":2" "junk:2"; do
  RC=0; DF="${c%:*}" PATH="$WORK/bin:$PATH" make -C "$PLATFORM_DIR" test-platform >/dev/null 2>&1 || RC=$?
  check "test-platform with '${c%:*}' KB free" "${c#*:}" "$RC"
done

echo; echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
