#!/usr/bin/env bash
# Self-tests for C8 "rules" (checks/rules.sh, rules.py), the installer (checks/install-rules.sh) and the
# checks.rules config key. Real scripts on a throwaway platform checkout (a git copy of checks/ and fixture
# templates) and planted consumer repos; no network.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
source "$HERE/lib/testlib.sh"
SRC_CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"

# a platform checkout: the real checks/ plus two fixture templates, committed
mkplat() {
  local p; p=$(mkrepo "plat$1"); cp -R "$SRC_CHECKS" "$p/checks"; mkdir -p "$p/templates/rules"
  printf -- '---\npaths:\n  - "src/**"\n---\n# A\nrule a\n' > "$p/templates/rules/a.md"
  printf '# B\nrule b\n' > "$p/templates/rules/b.md"
  commit "$p" platform; echo "$p"
}
RCFG='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"rules":{"mode":"enforce"}}}'
P=$(mkplat 1); PSHA=$(git -C "$P" rev-parse HEAD)
INST() { bash "$P/checks/install-rules.sh" "$@"; }
C8()   { bash "$P/checks/rules.sh" "$@"; }
# consumer <name>: a repo with the rules installed and committed
consumer() { local d; d=$(mkrepo "$1"); echo "# app" > "$d/README.md"; INST "$d" >/dev/null 2>&1; commit "$d" "install rules"; echo "$d"; }
RD=.claude/rules/platform

echo "== installer"
d=$(mkrepo i1); echo x > "$d/README.md"; commit "$d"
run_expect "fresh repo: exit 0 and says what it did" 0 "installed.*$PSHA" INST "$d"
cmp -s "$P/templates/rules/a.md" "$d/$RD/a.md" && cmp -s "$P/templates/rules/b.md" "$d/$RD/b.md" && ok "files are byte copies of the templates" || bad "copies differ"
[ "$(cat "$d/$RD/.platform-version")" = "$PSHA" ] && ok "stamp is the full 40-hex platform commit" || bad "stamp: $(cat "$d/$RD/.platform-version" 2>&1)"
[ "$(ls -A "$d/$RD" | wc -l | tr -d ' ')" = 3 ] && ok "exactly two rules and the stamp" || bad "dir content: $(ls -A "$d/$RD")"
commit "$d" first
run_expect "rerun: exit 0" 0 "" INST "$d"
[ -z "$(git_ "$d" status --porcelain)" ] && ok "rerun is idempotent: the tree is unchanged (git sees no difference)" || bad "rerun changed files: $(git_ "$d" status --porcelain)"

d=$(mkrepo i2); mkdir -p "$d/.claude/rules"; echo own > "$d/.claude/rules/mine.md"; echo '{}' > "$d/.claude/settings.json"; echo "# c" > "$d/CLAUDE.md"; echo x > "$d/AGENTS.md"
INST "$d" >/dev/null 2>&1
[ "$(cat "$d/.claude/rules/mine.md")" = own ] && [ "$(cat "$d/.claude/settings.json")" = '{}' ] && [ "$(cat "$d/CLAUDE.md")" = "# c" ] && [ "$(cat "$d/AGENTS.md")" = x ] && ok "the repo's own rules, settings, CLAUDE.md and AGENTS.md are untouched" || bad "own files touched"
[ "$(ls -A "$d/.claude" | sort | tr '\n' ' ')" = "rules settings.json " ] && [ "$(ls -A "$d/.claude/rules" | sort | tr '\n' ' ')" = "mine.md platform " ] && ok "nothing else is created (no temp dir left)" || bad ".claude: $(ls -A "$d/.claude") rules: $(ls -A "$d/.claude/rules")"

d=$(mkrepo i3); mkdir -p "$d/$RD/sub"; echo old > "$d/$RD/orphan.md"; echo junk > "$d/$RD/a.md"; echo y > "$d/$RD/sub/z.md"
INST "$d" >/dev/null 2>&1
[ ! -e "$d/$RD/orphan.md" ] && [ ! -e "$d/$RD/sub" ] && cmp -s "$P/templates/rules/a.md" "$d/$RD/a.md" && ok "rerun mirrors the set: orphans and subdirectories removed, edited file restored" || bad "not mirrored: $(ls -R "$d/$RD")"

echo "== installer refusals (each exits 2 and writes nothing)"
d=$(mkrepo r1); echo x > "$d/README.md"; commit "$d"; echo "# edited" >> "$P/templates/rules/a.md"
run_expect "uncommitted change under templates/rules -> 2" 2 "uncommitted|templates/rules" INST "$d"
[ ! -e "$d/.claude" ] && ok "  nothing written" || bad "  wrote .claude"
git_ "$P" checkout -q -- templates/rules; echo "# new" > "$P/templates/rules/c.md"
run_expect "untracked template file -> 2" 2 "uncommitted|templates/rules" INST "$d"
rm -f "${P:?}/templates/rules/c.md"
NG="$T/nogit"; mkdir -p "$NG"; cp -R "$P/checks" "$P/templates" "$NG/"
run_expect "platform dir is not a git checkout -> 2" 2 "git" bash "$NG/checks/install-rules.sh" "$d"
run_expect "no argument -> 2" 2 "usage" INST
run_expect "not a directory -> 2" 2 "usage|not a directory" INST "$T/nope"
run_expect "two arguments -> 2" 2 "usage|unexpected" INST "$d" "$d"
run_expect "unknown option -> 2" 2 "unknown" INST --force "$d"
mkdir -p "$d/sub"; run_expect "a subdirectory of a repo (not the repo root) -> 2" 2 "top of its git work tree" INST "$d/sub"
[ ! -e "$d/sub/.claude" ] && [ ! -e "$d/.claude" ] && ok "  nothing written" || bad "  wrote under the repo"
run_expect "a plain directory that is not a git repo -> 2" 2 "git" INST "$T/nogit"
for which in .claude .claude/rules "$RD"; do
  d=$(mkrepo r3); echo x > "$d/README.md"; commit "$d"; tgt="$T/elsewhere"; rm -rf "${tgt:?}"; mkdir -p "$tgt"
  case "$which" in
    .claude) ln -s "$tgt" "$d/.claude" ;;
    .claude/rules) mkdir "$d/.claude"; ln -s "$tgt" "$d/.claude/rules" ;;
    *) mkdir -p "$d/.claude/rules"; ln -s "$tgt" "$d/$RD" ;;
  esac
  run_expect "$which is a symlink -> 2" 2 "symlink" INST "$d"
  [ -z "$(ls -A "$tgt")" ] && ok "  the symlink's target is untouched" || bad "  wrote through the symlink: $(ls -A "$tgt")"
done

echo "== C8 and the config key"
d=$(consumer c1); p=$(mkpol c1 "$RCFG")
run_expect "installed and committed: 0, prints the stamp commit" 0 "PASS.*$PSHA" C8 "$d" --policy-dir "$p"
p0=$(mkpol c0 "$CFG_ALL"); run_expect "key absent: off, 'not configured', exit 0, nothing compared" 0 "SKIPPED.*not configured" C8 "$d" --policy-dir "$p0"
d0=$(mkrepo c0r); echo x > "$d0/README.md"; commit "$d0"
run_expect "key absent and no rules in the repo: still 0 (not opted in -> not run)" 0 "SKIPPED" C8 "$d0" --policy-dir "$p0"
poff=$(mkpol coff '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"rules":{"mode":"off","reason":"not yet"}}}')
run_expect "mode off with a reason: SKIPPED, shows the reason" 0 "SKIPPED.*not yet" C8 "$d0" --policy-dir "$poff"
run_expect "off but the gate required it (--must-run) -> 2" 2 "must-run|required" C8 "$d0" --policy-dir "$poff" --must-run
run_expect "enforce but the repo has no rules directory -> 1, names the directory" 1 "$RD.*(missing|not found)" C8 "$d0" --policy-dir "$p"
pbad=$(mkpol cbad '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"rules":{"mode":"enforce","paths":["x"]}}}')
run_expect "checks.rules with an unknown key -> 2" 2 "unknown key" C8 "$d" --policy-dir "$pbad"
pbad=$(mkpol cbad2 '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"rules":{"mode":"off"}}}')
run_expect "checks.rules off without a reason -> 2" 2 "reason" C8 "$d" --policy-dir "$pbad"

echo "== C8 reds: whole set, each case on its own"
red() { # red <name> <want-rc> <pattern> <mutation, run in the consumer repo's root>
  local name="$1" want="$2" pat="$3" mut="$4" d; d=$(consumer "red"); ( cd "$d" && eval "$mut" ) >/dev/null 2>&1; commit "$d" mutate >/dev/null 2>&1
  run_expect "$name" "$want" "$pat" C8 "$d" --policy-dir "$p"; }
red "one byte added -> 1, names the file" 1 "a\.md" "printf '!' >> $RD/a.md"
d=$(consumer red2); echo "# a changed" >> "$d/$RD/a.md"; commit "$d" m >/dev/null; out=$(C8 "$d" --policy-dir "$p" 2>&1)
printf '%s' "$out" | grep -q "a.md" && ! printf '%s' "$out" | grep -q "b.md" && printf '%s' "$out" | grep -qF "run checks/install-rules.sh <repo-dir> from homelab-platform at $PSHA, and commit .claude/rules/platform/" && ok "  message names only the differing file and carries the copyable fix line" || { bad "  message"; printf '%s\n' "$out"; }
red "one byte removed -> 1" 1 "b\.md" "truncate -s -1 $RD/b.md"
red "a template file is missing -> 1, names it" 1 "b\.md.*missing|missing.*b\.md" "git rm -q $RD/b.md"
red "an extra file (orphan of a removed template) -> 1, names it" 1 "orphan\.md: extra file" "echo x > $RD/orphan.md"
red "an extra file in a subdirectory -> 1" 1 "sub/z\.md: extra file" "mkdir $RD/sub; echo x > $RD/sub/z.md"
red "a rule file replaced by a symlink to identical bytes elsewhere -> 1" 1 "a\.md.*(symlink|regular)" "cp $RD/a.md $T/same.md; rm $RD/a.md; ln -s $T/same.md $RD/a.md"
red "an extra symlink pointing at a template -> 1" 1 "link\.md.*(symlink|regular)" "ln -s a.md $RD/link.md"
red "the stamp is a symlink -> 1" 1 "platform-version.*(symlink|regular)" "cp $RD/.platform-version $T/st; rm $RD/.platform-version; ln -s $T/st $RD/.platform-version"
red ".claude/rules/platform is a symlink to a directory with the right files -> 1" 1 "symlink" "rm -rf $T/real; cp -R $RD $T/real; rm -rf $RD; ln -s $T/real $RD"
red ".claude/rules is a symlink -> 1" 1 "symlink" "rm -rf $T/rr; mv .claude/rules $T/rr; ln -s $T/rr .claude/rules"
red ".claude is a symlink -> 1" 1 "symlink" "rm -rf $T/cc; mv .claude $T/cc; ln -s $T/cc .claude"
red "the whole directory removed -> 1" 1 "(missing|not found)" "git rm -rq .claude"
red "executable bit alone is not a byte difference -> 0" 0 "PASS" "chmod +x $RD/a.md; git update-index --chmod=+x $RD/a.md"
red "an empty directory is not committed by git -> 0" 0 "PASS" "mkdir -p $RD/emptydir"

echo "== C8: case variants, attributes, claudeMdExcludes, two reds at once"
# redi: the mutation edits the index directly (on a case-insensitive disk 'git add -A' would drop a case-variant path)
redi() { local name="$1" want="$2" pat="$3" mut="$4" d; d=$(consumer "redi"); ( cd "$d" && eval "$mut" ) >/dev/null 2>&1; git_ "$d" commit -q -m mutate >/dev/null 2>&1
  run_expect "$name" "$want" "$pat" C8 "$d" --policy-dir "$p"; }
BL='$(echo evil | git hash-object -w --stdin)'
redi "a case-variant folder PLATFORM next to a correct install -> 1, names the path" 1 "PLATFORM.*(case|variant)" "git update-index --add --cacheinfo 100644,$BL,.claude/rules/PLATFORM/x.md"
redi "a case-variant .Claude/rules/platform -> 1" 1 "\.Claude.*(case|variant)" "git update-index --add --cacheinfo 100644,$BL,.Claude/rules/platform/x.md"
redi "a case-variant .claude/Rules -> 1" 1 "Rules.*(case|variant)" "git update-index --add --cacheinfo 100644,$BL,.claude/Rules/platform/x.md"
redi "a case-variant .Claude/notes.md (only the first level differs) -> 1" 1 "\.Claude/notes\.md.*(case|variant)" "git update-index --add --cacheinfo 100644,$BL,.Claude/notes.md"
redi "a case-variant .claude/Rules/mine.md (only the second level differs) -> 1" 1 "Rules/mine\.md.*(case|variant)" "git update-index --add --cacheinfo 100644,$BL,.claude/Rules/mine.md"
redi "a path with a similar name that is not a case variant is fine -> 0" 0 "PASS" "git update-index --add --cacheinfo 100644,$BL,.claude/rules/platform-notes/x.md"
redi "working-tree-encoding on .claude/** -> 1, names the attribute" 1 "working-tree-encoding" "printf '.claude/** working-tree-encoding=UTF-16LE\n' > .gitattributes; git add .gitattributes"
red "a filter on *.md -> 1" 1 "filter" "printf '*.md filter=x\n' > .gitattributes"
red "ident on the rule files -> 1" 1 "ident" "printf '%s\n' '.claude/rules/platform/* ident' > .gitattributes"
red "eol alone is allowed -> 0" 0 "PASS" "printf '*.md text eol=crlf\n' > .gitattributes"
red "an attribute outside the rule files (src/**) is allowed -> 0" 0 "PASS" "printf 'src/** filter=x\n' > .gitattributes"
red "claudeMdExcludes matching platform/ in .claude/settings.json -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"**/.claude/rules/platform/**\"]}' > .claude/settings.json"
red "claudeMdExcludes with an absolute rules/** pattern -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"/x/.claude/rules/**\"]}' > .claude/settings.json"
red "claudeMdExcludes naming 'rules' in any form -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"nothing-like-a-glob-rules\"]}' > .claude/settings.json"
redi "claudeMdExcludes in a committed settings.local.json -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"**/platform/**\"]}' > .claude/settings.local.json; git add -f .claude/settings.local.json"
red "claudeMdExcludes: an unrelated entry (another CLAUDE.md) is red too -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"**/other-team/CLAUDE.md\"],\"permissions\":{}}' > .claude/settings.json"
red "claudeMdExcludes: absolute <checkout>/.claude/** -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"%s/.claude/**\"]}' \"\$PWD\" > .claude/settings.json"
red "claudeMdExcludes: absolute <checkout>/** -> 1" 1 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[\"%s/**\"]}' \"\$PWD\" > .claude/settings.json"
red "claudeMdExcludes: an empty list is fine -> 0" 0 "PASS" "printf '{\"claudeMdExcludes\":[]}' > .claude/settings.json"
redi "a case-variant .claude/Settings.json with an exclude (read as settings.json on a Mac) -> 1, judged" 1 "Settings\.json.*claudeMdExcludes" "git update-index --add --cacheinfo 100644,\$(printf '{\"claudeMdExcludes\":[\"/x/**\"]}' | git hash-object -w --stdin),.claude/Settings.json"
red "claudeMdExcludes with a non-string entry -> 2" 2 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":[1]}' > .claude/settings.json"
red "a symlinked .claude/settings.json -> 2 (cannot be judged)" 2 "settings.json.*regular" "ln -s ../README.md .claude/settings.json"
red "settings.json without claudeMdExcludes -> 0" 0 "PASS" "printf '{\"permissions\":{}}' > .claude/settings.json"
red "settings.json that is not JSON -> 2 (cannot judge)" 2 "settings.json" "printf '{ nope' > .claude/settings.json"
red "claudeMdExcludes that is not a list of strings -> 2" 2 "claudeMdExcludes" "printf '{\"claudeMdExcludes\":\"x\"}' > .claude/settings.json"
red "two reds in one run: both files named" 1 "a\.md.*" "echo x >> $RD/a.md; echo x >> $RD/b.md"
d=$(consumer two); echo x >> "$d/$RD/a.md"; echo x >> "$d/$RD/b.md"; commit "$d" m >/dev/null; out=$(C8 "$d" --policy-dir "$p" 2>&1)
printf '%s' "$out" | grep -q "a.md" && printf '%s' "$out" | grep -q "b.md" && ok "  both differing files are printed" || { bad "  only one red printed"; printf '%s\n' "$out"; }

echo "== C8 stamp (not a red condition; a bad stamp is exit 2)"
red "stamp names another commit, content equal -> 0 (the pin moved, the rules did not)" 0 "PASS" "echo $(printf '%040d' 7) > $RD/.platform-version"
red "stamp missing -> 2 (broken install)" 2 "stamp" "git rm -q $RD/.platform-version"
red "stamp too short -> 2" 2 "stamp" "echo abc123 > $RD/.platform-version"
red "stamp in upper case -> 2" 2 "stamp" "echo $(printf 'A%.0s' $(seq 40)) > $RD/.platform-version"
red "stamp with two lines -> 2" 2 "stamp" "printf '%s\n%s\n' $(printf '%040d' 1) $(printf '%040d' 2) > $RD/.platform-version"
red "stamp empty -> 2" 2 "stamp" ": > $RD/.platform-version"
red "bad stamp AND a differing file: both are reported, exit 2 (2 wins)" 2 "a\.md" "echo bad > $RD/.platform-version; echo x >> $RD/a.md"

echo "== C8 compares committed blobs (stated limit: uncommitted changes are not seen)"
d=$(consumer wt); echo "# edited, not committed" >> "$d/$RD/a.md"
run_expect "uncommitted edit of a rule file is not seen -> 0" 0 "PASS" C8 "$d" --policy-dir "$p"
d=$(mkrepo crlf); echo x > "$d/README.md"; printf '*.md text eol=crlf\n' > "$d/.gitattributes"; INST "$d" >/dev/null 2>&1; commit "$d" i
rm -rf "${d:?}/${RD:?}"; git_ "$d" checkout -q -- "$RD"; grep -q $'\r' "$d/$RD/a.md" && ok "  (setup: the checkout really holds CRLF bytes)" || bad "  setup: no CRLF in the worktree"
run_expect "a .gitattributes eol=crlf filter on *.md: worktree bytes differ, blobs equal -> 0" 0 "PASS" C8 "$d" --policy-dir "$p"

echo "== C8 platform side"
PS=$(mkplat 2); git_ "$PS" rm -rq templates/rules; git_ "$PS" commit -q -m "no templates"
run_expect "platform has no templates/rules -> 2" 2 "templates" bash "$PS/checks/rules.sh" "$d" --policy-dir "$p"
PS=$(mkplat 3); mkdir -p "$PS/templates/rules/sub"; echo x > "$PS/templates/rules/sub/c.md"; commit "$PS" "subdir" >/dev/null
run_expect "a subdirectory in templates/rules -> 2 (flat set only)" 2 "templates/rules" bash "$PS/checks/rules.sh" "$d" --policy-dir "$p"
PS=$(mkplat 4); echo "# x" > "$PS/templates/rules/notmd.txt"; commit "$PS" "txt" >/dev/null
run_expect "a template that is not .md -> 2" 2 "templates/rules" bash "$PS/checks/rules.sh" "$d" --policy-dir "$p"

echo "== run.sh, --list and the validator know C8"
g=$(consumer run1); cfg "$g" "$RCFG"; commit "$g" cfg >/dev/null
R() { bash "$P/checks/run.sh" "$@"; }
out=$(R "$g" --list --policy-ref HEAD 2>&1); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -qx 'run.rules=true' && ok "--list prints run.rules=true when enforced" || { bad "--list (rc=$rc)"; printf '%s\n' "$out" | head; }
out=$(R "$g" --list --block --policy-ref HEAD 2>&1); printf '%s' "$out" | grep -q 'Rules (C8)' && ok "--list --block has a C8 line" || { bad "--block lacks C8"; printf '%s\n' "$out"; }
python3 -I "$P/checks/validate-config.py" "$(mkpol gh1 "$CFG_ALL")" --github-output | tail -1 | grep -qx 'run_rules=false' && ok "validator: absent key prints run_rules=false" || bad "validator absent"
python3 -I "$P/checks/validate-config.py" "$(mkpol gh2 "$RCFG")" --github-output | tail -1 | grep -qx 'run_rules=true' && ok "validator: enforce prints run_rules=true" || bad "validator enforce"

summary "rules"
