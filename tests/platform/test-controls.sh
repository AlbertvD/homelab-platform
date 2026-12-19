#!/usr/bin/env bash
# Self-tests for C7 "controls come from the component library" (checks/controls.sh, controls.py) and its
# config in validate-config.py. Real scripts on planted fixture repos in a temp dir; no network.
# Each case plants one hand-built control (or a look-alike that must pass) and states the exit it must get.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
source "$HERE/lib/testlib.sh"

# the intended shape for an app with a component library under src/components/ui
CCFG='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},
"controls":{"mode":"enforce","paths":["src/**"],"exclude":[
 {"glob":"src/components/ui/**","reason":"the library itself"},
 {"glob":"**/__tests__/**","reason":"tests"},{"glob":"src/test/**","reason":"test helpers"},
 {"glob":"**/*.test.tsx","reason":"tests"},{"glob":"**/*.spec.tsx","reason":"tests"}],
 "replacements":{"button":"use <Button> from components/ui","input":"use <Input> from components/ui","div":"use <Button> or a real control"}}}}'
N=0
# t <name> <want-rc> <pattern> [config]   (file content on stdin, written to src/a.tsx)
t() {
  local name="$1" want="$2" pat="$3" cj="${4:-$CCFG}" d p; N=$((N+1))
  d=$(mkrepo "c$N"); mkdir -p "$d/src"; cat > "$d/src/a.tsx"; echo r > "$d/README.md"; commit "$d"
  p=$(mkpol "c$N" "$cj")
  run_expect "$name" "$want" "$pat" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
}
# tf <name> <want-rc> <pattern> <path> [config]   (as t, but the file path is given)
tf() {
  local name="$1" want="$2" pat="$3" f="$4" cj="${5:-$CCFG}" d p; N=$((N+1))
  d=$(mkrepo "c$N"); mkdir -p "$d/src" "$(dirname "$d/$f")"; echo 'export const k = 1;' > "$d/src/ok.tsx"; cat > "$d/$f"; commit "$d"
  p=$(mkpol "c$N" "$cj")
  run_expect "$name" "$want" "$pat" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
}

echo "== C7 matches: what must fail"
t "clean: library components only -> 0" 0 "PASS" <<'EOF'
export const A = () => <Button onClick={f}>x</Button>;
EOF
t "plant: <button> -> 1, names file:line and the replacement" 1 "src/a.tsx:1: .*raw-control.*<button>.*use <Button> from components/ui" <<'EOF'
export const A = () => <button>x</button>;
EOF
t "plant: <input> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <input value="a" />;
EOF
t "plant: <select> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <select><option>a</option></select>;
EOF
t "plant: <textarea> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <textarea />;
EOF
t "plant: multi-line <button ...> -> 1, reported at the line of the '<'" 1 "src/a.tsx:3: " <<'EOF'
export const A = () => (
  <div>
    <button
      type="button"
      onClick={f}
    >x</button>
  </div>
);
EOF
t "plant: onClick on a div -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => <div onClick={f}>x</div>;
EOF
t "plant: onClick on a li -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => <li onClick={f}>x</li>;
EOF
for h in onMouseDown onMouseUp onPointerDown onPointerUp onKeyDown onKeyUp; do
t "plant: $h on a span -> 1 (F6)" 1 "handler-on-element" <<EOF
export const A = () => <span $h={f}>x</span>;
EOF
done
t "plant: role=\"button\" on a div -> 1 (F6)" 1 "role-button" <<'EOF'
export const A = () => <div role="button">x</div>;
EOF
t "plant: role={'button'} on a div -> 1" 1 "role-button" <<'EOF'
export const A = () => <div role={'button'}>x</div>;
EOF
t "role=\"presentation\" on a div -> 0" 0 "PASS" <<'EOF'
export const A = () => <div role="presentation">x</div>;
EOF
t "one hit per tag: div with onClick, onKeyDown and role=button -> hits=1" 1 "hits=1[^0-9]" <<'EOF'
export const A = () => <div onClick={a} onKeyDown={b} role="button">x</div>;
EOF
t "one hit per tag: <button onClick> is one raw-control hit -> hits=1" 1 "hits=1[^0-9]" <<'EOF'
export const A = () => <button onClick={a} onKeyDown={b}>x</button>;
EOF
t "F5 plant: arrow function in an earlier prop, then onClick on the next line -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => (
  <div onKeyDown={e => f(e)}
    onClick={g}>x</div>
);
EOF
t "F5 plant (no handler in the first prop): onFocus arrow, then onClick on the next line -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => (
  <div onFocus={e => f(e)}
    onClick={g}>x</div>
);
EOF
t "F5: '>' inside a quoted attribute does not end the tag -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => <div title="a>b" onClick={g}>x</div>;
EOF
t "F5: a brace body with strings, '>' and braces in it, then onClick -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => <div style={{ a: ">}", b: '{' }} onClick={g}>x</div>;
EOF
t "F5: a template string in a prop with '}' in it, then onClick -> 1" 1 "handler-on-element" <<'EOF'
export const A = () => <div className={`a ${b ? "}" : ">"} c`} onClick={g}>x</div>;
EOF
t "<a onClick> without href -> 1 (caught by the handler rule)" 1 "handler-on-element" <<'EOF'
export const A = () => <a onClick={f}>x</a>;
EOF

echo "== C7: what must pass (look-alikes)"
t "F3: <a href> -> 0" 0 "PASS" <<'EOF'
export const A = () => <a href="/x">x</a>;
EOF
t "F3: <a> with neither href nor handler -> 0 (not a control)" 0 "PASS" <<'EOF'
export const A = () => <a>x</a>;
EOF
t "capitalised <Card onClick> -> 0, and the limit is printed" 0 "limits:.*capitalised" <<'EOF'
export const A = () => <Card onClick={f}>x</Card>;
EOF
t "div without handler -> 0" 0 "PASS" <<'EOF'
export const A = () => <div className="x" onFocus={f}>x</div>;
EOF
t "the comparison 'i<n ;' and a generic '<string>' are not tags -> 0" 0 "PASS" <<'EOF'
export function f(n: number) { for (let i=0;i<n ;i++) { g(i); } return useRef<string>(null); }
export const A = () => <Button onClick={f}>x</Button>;
EOF
t "an aborted tag does not swallow a later onClick on another tag (no duplicate)" 1 "hits=1[^0-9]" <<'EOF'
export function f(n: number) { for (let i=0;i<n ;i++) { g(i); } }
export const A = () => <div onClick={g}>x</div>;
EOF

echo "== C7: hidden inputs (F12)"
t "F12: <input type=\"hidden\"> across lines -> 0" 0 "PASS" <<'EOF'
export const A = () => <form>
  <input
    type="hidden" name="intent" />
</form>;
EOF
t "F12: <input type={t}> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <input type={t} />;
EOF
t "F12: <input type=\"text\"> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <input type="text" />;
EOF
t "F12: a hidden input is counted as exempt in the summary line" 0 "hidden inputs exempt: 1" <<'EOF'
export const A = () => <input type="hidden" name="a" />;
EOF

echo "== C7: comments and strings are matched, not stripped (F4)"
t "F4: an apostrophe in JSX text does not hide a later <button> -> 1" 1 "raw-control" <<'EOF'
export const A = () => <p>Don't do it</p>;
export const B = () => <button>x</button>;
EOF
t "F4: a <button> in a comment is matched (stated limit) -> 1" 1 "raw-control" <<'EOF'
// the old <button> is gone
export const A = () => <Button>x</Button>;
EOF
t "the limits line names comments and strings" 0 "limits:.*comments and strings are matched" <<'EOF'
export const A = () => <Button>x</Button>;
EOF

echo "== C7: createElement and .jsx (zero-count in the real repos, so planted here)"
tf "plant: createElement('button') in a .tsx -> 1" 1 "create-element" src/b.tsx <<'EOF'
export const A = () => React.createElement('button', null, 'x');
EOF
tf "F8 plant: createElement(\"input\") in src/b.ts -> 1" 1 "create-element" src/b.ts <<'EOF'
export const make = () => React.createElement("input", {});
EOF
tf "createElement in a .js and a .mjs" 1 "create-element" src/c.mjs <<'EOF'
export const make = () => createElement(`select`, {});
EOF
tf "createElement(Button) -> 0" 0 "PASS" src/b.ts <<'EOF'
export const make = () => React.createElement(Button, {});
EOF
tf "F8 plant: paths src/** with a src/b.jsx -> 1" 1 "jsx-file" src/b.jsx <<'EOF'
export const A = () => <Button>x</Button>;
EOF
tf "F8: a <button> in a .jsx under src/** is found too -> 1" 1 "raw-control" src/b.jsx <<'EOF'
export const A = () => <button>x</button>;
EOF

echo "== C7: exclude"
tf "the library directory is excluded -> 0" 0 "PASS" src/components/ui/button.tsx <<'EOF'
export const B = (p) => <button {...p} />;
EOF
tf "a *.test.tsx is excluded -> 0" 0 "PASS" src/a.test.tsx <<'EOF'
export const B = (p) => <button {...p} />;
EOF
tf "a __tests__ file is excluded -> 0" 0 "PASS" src/__tests__/a.tsx <<'EOF'
export const B = (p) => <button {...p} />;
EOF
tf "a file outside paths is not scanned -> 0" 0 "PASS" other/a.tsx <<'EOF'
export const B = (p) => <button {...p} />;
EOF

echo "== C7: markers (F7)"
t "marker on a // line directly above -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => (
  <div>
    // controls-ok: native file picker has no library control
    <input type="file" />
  </div>
);
EOF
t "marker in a {/* */} line directly above -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => (
  <div>
    {/* controls-ok: native file picker has no library control */}
    <input type="file" />
  </div>
);
EOF
t "marker in a // comment inside the opening tag -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => (
  <input
    // controls-ok: native file picker
    type="file"
  />
);
EOF
t "marker in a /* */ comment inside the opening tag -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => <input /* controls-ok: native file picker */ type="file" />;
EOF
t "marker without a reason (//) -> 1 and says so" 1 "marker without a reason" <<'EOF'
// controls-ok:
export const A = () => <button>x</button>;
EOF
t "marker without a reason ({/* */}) -> 1" 1 "marker without a reason" <<'EOF'
export const A = () => (
  <div>
    {/* controls-ok: */}
    <button>x</button>
  </div>
);
EOF
t "marker without a reason, nothing under it -> 1" 1 "marker without a reason" <<'EOF'
// controls-ok:
export const A = () => <Button>x</Button>;
EOF
t "marker in JSX text above the tag does not count -> 1" 1 "raw-control" <<'EOF'
export const A = () => (
  <div>
    <p>controls-ok: this is text</p>
    <button>x</button>
  </div>
);
EOF
t "marker in a string above the tag does not count -> 1" 1 "raw-control" <<'EOF'
const why = "// controls-ok: this is a string";
export const A = () => <button>x</button>;
EOF
t "marker not directly above (a blank line between) -> 1" 1 "raw-control" <<'EOF'
// controls-ok: too far away

export const A = () => <button>x</button>;
EOF
t "marker trailing on the line of the tag (//) -> 0, as C2 allows" 0 "allowed by marker=1" <<'EOF'
export const A = () => <button>x</button>; // controls-ok: reviewed, trailing
EOF
t "marker trailing on the line of the tag ({/* */}) -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => (<div>{/* controls-ok: reviewed */}<input type="file" /></div>);
EOF
t "trailing marker without a reason -> 1 and says so" 1 "marker without a reason" <<'EOF'
export const A = () => <button>x</button>; // controls-ok:
EOF
t "marker in a string on the tag's line is not a comment -> 1" 1 "raw-control" <<'EOF'
export const A = () => <button title="// controls-ok: in a string">x</button>;
EOF
t "trailing marker allows only the tag line, not the next line -> 1 at line 2" 1 "src/a.tsx:2" <<'EOF'
export const A = () => <button>x</button>; // controls-ok: reviewed
export const B = () => <button>y</button>;
EOF
# v1.2 (3): the C2 rule is kept and declared. A "//" in visible text on the tag's line reads as a comment.
t "limit: '// controls-ok:' in JSX text after the tag on its line allows the tag -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => <p><button>x</button> // controls-ok: r</p>;
EOF
t "limit: a JSX-text line starting with '//' above the tag allows it -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => (
  <p>
    // controls-ok: r
    <button>x</button>
  </p>
);
EOF
t "limit: the // of a URL in visible text, then a marker word -> 0" 0 "allowed by marker=1" <<'EOF'
export const A = () => <p><button>x</button> see http://x controls-ok: r</p>;
EOF
t "marker in a single-quoted string after the tag is not read -> 1" 1 "raw-control" <<'EOF'
export const A = () => <button>x</button>; const s = '// controls-ok: r';
EOF
t "marker in a template string after the tag is not read -> 1" 1 "raw-control" <<'EOF'
export const A = () => <button>x</button>; const s = `// controls-ok: r`;
EOF
t "the fix hint names all three marker places (above, trailing, inside)" 1 "above.*trailing.*inside the tag" <<'EOF'
export const A = () => <button>x</button>;
EOF
t "a marker covers only the tag below it, not the next one -> 1 for the second" 1 "src/a.tsx:5" <<'EOF'
export const A = () => (
  <div>
    // controls-ok: reviewed
    <input type="file" />
    <button>x</button>
  </div>
);
EOF

echo "== C7: old cases (policy dir only, D1)"
oldrepo() {  # oldrepo <name> -> repo with two multi-line buttons and a policy dir; prints the repo, sets POLD
  local d; d=$(mkrepo "$1"); mkdir -p "$d/src"
  cat > "$d/src/a.tsx" <<'EOF'
export const A = () => (
  <div>
    <button
      className="one"
    >x</button>
    <button
      className="two"
    >y</button>
  </div>
);
EOF
  commit "$d"; mkpol "$1" "$CCFG" >/dev/null; mkdir -p "$T/pol-$1/platform-old-cases"; echo "$d"; }
old() { d=$(oldrepo "$1"); POLD="$T/pol-$1"; }
K1='<button className="one" >'; K2='<button className="two" >'
ent() { printf 'src/a.tsx\t%s\t%s\t%s\n' "$1" "${3:-legacy screen, rebuilt in plan step 9}" "$2"; }
# v1.2 (1): the printed key is the whole normalised tag, so it can be copied into the old-case list
d=$(mkrepo lk); mkdir -p "$d/src"; echo r > "$d/README.md"
cat > "$d/src/a.tsx" <<'EOF'
export const A = () => (
  <div>
    <button
      type="button"
      className="inline-flex items-center justify-center rounded-md border border-slate-300 bg-white px-4 py-2 text-sm font-medium text-slate-700 shadow-sm"
      onClick={() => doSomethingWithAVeryLongName(identifier, anotherIdentifier)}
    >x</button>
  </div>
);
EOF
commit "$d"; mkpol lk "$CCFG" >/dev/null; mkdir -p "$T/pol-lk/platform-old-cases"
bash "$CHECKS/controls.sh" "$d" --policy-dir "$T/pol-lk" > "$T/lk.out" 2>&1
KEY=$(sed -n 's/^ *key (copy into platform-old-cases\/controls.txt): //p' "$T/lk.out" | head -1)
if [ "${#KEY}" -gt 140 ]; then ok "a long tag prints its whole key (${#KEY} chars) on a 'key (copy ...)' line"; else bad "long key line missing or cut (got ${#KEY} chars)"; fi
printf 'src/a.tsx\t1\tlegacy screen, rebuilt in plan step 9\t%s\n' "$KEY" > "$T/pol-lk/platform-old-cases/controls.txt"
run_expect "the printed key, pasted as an old case -> 0" 0 "PASS.*1 old" bash "$CHECKS/controls.sh" "$d" --policy-dir "$T/pol-lk"
printf 'src/a.tsx\t1\tlegacy screen, rebuilt in plan step 9\t%s\n' "${KEY:0:100}" > "$T/pol-lk/platform-old-cases/controls.txt"
run_expect "a truncated key does not match -> 1" 1 "raw-control" bash "$CHECKS/controls.sh" "$d" --policy-dir "$T/pol-lk"
old o1; { ent 1 "$K1"; ent 1 "$K2"; } > "$POLD/platform-old-cases/controls.txt"
run_expect "two different multi-line buttons, each listed once -> 0 (key is the tag text, not the line)" 0 "PASS.*2 old" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o2; ent 1 "$K1" > "$POLD/platform-old-cases/controls.txt"
run_expect "only one of the two listed -> 1, names the other" 1 'className="two"' bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o3; { ent 1 "$K1"; ent 1 "$K2"; } > "$POLD/platform-old-cases/controls.txt"
printf 'export const C = () => (\n  <button\n    className="one"\n  >z</button>\n);\n' > "$d/src/c.tsx"; commit "$d"
run_expect "a third (same text as the first) in another file -> 1" 1 "src/c.tsx" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o4; { ent 1 "$K1"; ent 1 "$K2"; } > "$POLD/platform-old-cases/controls.txt"
cat >> "$d/src/a.tsx" <<'EOF'
export const A2 = () => (
  <button
    className="one"
  >z</button>
);
EOF
commit "$d"
run_expect "count rise: the same tag text a second time in the same file, 1 listed -> 1, '1 more'" 1 "1 more than the 1 listed" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o5; { ent 2 "$K1"; ent 1 "$K2"; } > "$POLD/platform-old-cases/controls.txt"
run_expect "absent old case (listed 2, present 1) -> pass with a note to shrink the list" 0 "note: .*no longer|remove" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o6; printf 'src/a.tsx\tnot-a-number\twhy\t<button>\n' > "$POLD/platform-old-cases/controls.txt"
run_expect "bad old-case line -> 2" 2 "could not check" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o7; printf 'src/a.tsx\t1\t\t%s\nsrc/a.tsx\t1\twhy\t%s\n' "$K1" "$K2" > "$POLD/platform-old-cases/controls.txt"
run_expect "old case without a reason -> 1" 1 "without a reason" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o8; rm -rf "$POLD/platform-old-cases"; mkdir -p "$d/platform-old-cases"; { ent 1 "$K1"; ent 1 "$K2"; } > "$d/platform-old-cases/controls.txt"; commit "$d"
run_expect "D1: a list only in the PR tree is not read -> 1" 1 "raw-control" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o9; rm -rf "$POLD/platform-old-cases"
run_expect "no list at all = empty list (the absent file is fine) -> 1 for the hits" 1 "raw-control" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"
old o10; { ent 1 '<button   className="one"  >'; ent 1 "$K2"; } > "$POLD/platform-old-cases/controls.txt"
run_expect "the listed text is whitespace-normalised like the tag text -> 0" 0 "PASS" bash "$CHECKS/controls.sh" "$d" --policy-dir "$POLD"

echo "== C7: could not check (exit 2)"
t "paths is not a list -> 2" 2 "paths" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce","paths":"src/**"}}}' <<'EOF'
export const A = () => <Button>x</Button>;
EOF
t "enforce without paths -> 2 (F1: no default)" 2 "paths" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce"}}}' <<'EOF'
export const A = () => <Button>x</Button>;
EOF
t "no file matches paths -> 2" 2 "no file matches" '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce","paths":["app/**"]}}}' <<'EOF'
export const A = () => <Button>x</Button>;
EOF
tf "F8: files match paths but no .tsx/.jsx is left (only .ts) -> 2" 2 "no .tsx or .jsx" lib/only.ts '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce","paths":["lib/**"]}}}' <<'EOF'
export const x = 1;
EOF
d=$(mkrepo ex1); mkdir -p "$d/src/components/ui"; echo 'export const B = () => <button/>;' > "$d/src/components/ui/b.tsx"; commit "$d"; p=$(mkpol ex1 "$CCFG")
run_expect "F8: everything under paths is excluded -> 2, never a green on nothing" 2 "no .tsx or .jsx" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
d=$(mkrepo sl1); mkdir -p "$d/src"; echo 'export const B = () => <Button/>;' > "$d/src/ok.tsx"; ln -s /etc/hosts "$d/src/out.tsx"; commit "$d"; p=$(mkpol sl1 "$CCFG")
run_expect "a symlink pointing outside the repo -> 2" 2 "symlink" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
d=$(mkrepo ur1); mkdir -p "$d/src"; echo 'export const B = () => <Button/>;' > "$d/src/ok.tsx"; echo 'x' > "$d/src/no.tsx"; commit "$d"; p=$(mkpol ur1 "$CCFG"); chmod 000 "$d/src/no.tsx"
if [ "$(id -u)" = 0 ]; then echo "  skip unreadable file (running as root)"
else run_expect "an unreadable file -> 2" 2 "cannot read" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"; fi
chmod 644 "$d/src/no.tsx"
nd="$T/notgit"; mkdir -p "$nd/src"; echo 'x' > "$nd/src/a.tsx"
run_expect "not a git work tree -> 2" 2 "git" bash "$CHECKS/controls.sh" "$nd" --policy-dir "$(mkpol ng "$CCFG")"
d=$(mkrepo gf1); mkdir -p "$d/src"; echo 'export const B = () => <Button/>;' > "$d/src/ok.tsx"; commit "$d"; p=$(mkpol gf1 "$CCFG")
run_expect "git ls-files failing -> 2" 2 "git" python3 -I "$CHECKS/controls.py" "$T/does-not-exist" "$(python3 -I "$CHECKS/validate-config.py" "$p" --check controls --json)" "$p"

echo "== C7: off, absent and --must-run (F1)"
d=$(mkrepo off1); mkdir -p "$d/src"; echo 'export const B = () => <button/>;' > "$d/src/a.tsx"; commit "$d"
p=$(mkpol off1 '{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"off","reason":"not yet"}}}')
run_expect "mode off -> SKIPPED, 0" 0 "SKIPPED.*not yet" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
run_expect "mode off with --must-run -> 2" 2 "must-run|expected|off" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p" --must-run
p=$(mkpol off2 "$CFG_ALL")
run_expect "F1: no controls key in the config -> off, reason 'not configured', 0" 0 "SKIPPED.*not configured" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"
run_expect "F1: no controls key with --must-run -> 2" 2 "must-run|expected|off" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p" --must-run
p=$(mkpol on1 "$CCFG")
run_expect "enforce with --must-run still runs -> 1 on the planted button" 1 "raw-control" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p" --must-run
run_expect "the branch's own config saying off does not matter (policy dir is read)" 1 "raw-control" bash "$CHECKS/controls.sh" "$d" --policy-dir "$p"

echo "== validator: checks.controls (F1, F2, F11)"
V() { python3 -I "$CHECKS/validate-config.py" "$@"; }
for nm in CFG_ALL CFG_SECRETS_OFF; do
  p=$(mkpol v-$nm "${!nm}")
  run_expect "existing fixture config $nm still validates, run_controls=false" 0 "run_controls=false" V "$p" --github-output
done
p=$(mkpol vl "$CFG_ALL")
out=$(V "$p" --github-output); [ "$out" = $'run_secrets=true\nrun_destructive=true\nrun_build=false\nrun_controls=false\nrun_dberrors=false\nrun_rules=false\nrun_access=false' ] && ok "--github-output prints exactly seven lines, access last (T29)" || { bad "--github-output lines"; echo "$out"; }
run_expect "absent controls: effective settings are off / not configured" 0 'effective.controls=.*"mode": "off".*"reason": "not configured"' V "$p"
p=$(mkpol von "$CCFG")
run_expect "enforce config: run_controls=true" 0 "run_controls=true" V "$p" --github-output
run_expect "--check controls --json gives paths, exclude and replacements" 0 '"replacements"' V "$p" --check controls --json
run_expect "--block has a C7 line" 0 "C7" V "$p" --block
run_expect "--block of an absent C7 says not configured" 0 "C7.*OFF.*not configured" V "$(mkpol vb "$CFG_ALL")" --block
bad_ctl() {  # bad_ctl <name> <controls-json> <pattern>
  local j pd; N=$((N+1))
  j="{\"version\":1,\"checks\":{\"secrets\":{\"mode\":\"enforce\"},\"destructive\":{\"mode\":\"enforce\"},\"build\":{\"mode\":\"off\",\"reason\":\"x\"},\"controls\":$2}}"
  pd=$(mkpol "vc$N" "$j")
  run_expect "$1 -> 2" 2 "$3" V "$pd" --github-output; }
bad_ctl "controls enforce without paths" '{"mode":"enforce"}' "checks.controls.paths"
bad_ctl "controls with an empty paths list" '{"mode":"enforce","paths":[]}' "at least 1"
bad_ctl "controls off without a reason" '{"mode":"off"}' "reason"
# v1.2 (2): paths are directory globs; a file glob would pick the extensions itself and hide a .jsx
bad_ctl "controls paths as a file glob (src/**/*.tsx)" '{"mode":"enforce","paths":["src/**/*.tsx"]}' "not file patterns"
bad_ctl "controls paths ending in .jsx" '{"mode":"enforce","paths":["src/App.jsx"]}' "not file patterns"
bad_ctl "controls paths with *." '{"mode":"enforce","paths":["src/*.ts"]}' "not file patterns"
bad_ctl "controls paths ending in .mjs" '{"mode":"enforce","paths":["lib/**/x.mjs"]}' "not file patterns"
d=$(mkrepo fg); mkdir -p "$d/src"; echo 'export const a = 1;' > "$d/src/a.jsx"; commit "$d"
run_expect "controls.py second guard: file-glob paths -> 2 (a .jsx would pass silently)" 2 "not file patterns" python3 -I "$CHECKS/controls.py" "$d" '{"mode":"enforce","paths":["src/**/*.tsx"]}' "$d"
bad_ctl "controls with an unknown key" '{"mode":"enforce","paths":["src/**"],"extra":1}' "unknown key 'extra'"
bad_ctl "controls exclude entry without a reason" '{"mode":"enforce","paths":["src/**"],"exclude":[{"glob":"x/**"}]}' "reason"
bad_ctl "controls replacements not an object" '{"mode":"enforce","paths":["src/**"],"replacements":["a"]}' "replacements"
bad_ctl "controls replacements with an empty text" '{"mode":"enforce","paths":["src/**"],"replacements":{"button":""}}' "replacements"
bad_ctl "controls mode wrong" '{"mode":"warn","paths":["src/**"]}' "mode"
# F11: a typical app config: paths, excludes with reasons and summary_paths for the excluded places
APP='{"version":1,"summary_paths":["src/components/ui/**","**/*.test.tsx"],"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"x"},"controls":{"mode":"enforce","paths":["src/**"],"exclude":[{"glob":"src/components/ui/**","reason":"the component library"},{"glob":"**/__tests__/**","reason":"tests"},{"glob":"src/test/**","reason":"test helpers"},{"glob":"**/*.test.tsx","reason":"tests"},{"glob":"**/*.spec.tsx","reason":"tests"}]}}}'
run_expect "F11: a typical app config validates, with summary_paths" 0 "src/components/ui" V "$(mkpol app "$APP")" --all-json

summary "controls"
