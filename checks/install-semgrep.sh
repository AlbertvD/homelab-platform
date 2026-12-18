#!/usr/bin/env bash
# install-semgrep.sh <venv-dir>
# Installs the semgrep of checks/tools.tsv (the pypi-linux-x64 row) into a new venv, with every package checked by
# hash from the lock file in column 6 of that row. Makes <venv>/exposed/ holding only symlinks to semgrep and pysemgrep
# and prints that directory on the last line: put that on PATH, never <venv>/bin (it holds python3, which would shadow
# the system python3 that the self-tests use).
# Linux x86_64 with glibc >= the wheel's manylinux tag only, on purpose (the row is linux-x64 only).
# Needs python3 (3.13: the version the lock is proven on; the workflows pin it with actions/setup-python).
# Exit 0 ok, 2 could not. CHECKS_TOOLS_FILE overrides the list (tests). INSTALL_SEMGREP_DRY_RUN=1 does every check and
# prints the install command instead of running it.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${CHECKS_TOOLS_FILE:-$HERE/tools.tsv}"
stop() { echo "COULD NOT INSTALL: install-semgrep: $*" >&2; exit 2; }
venv="${1:-}"; [ -n "$venv" ] || stop "usage: install-semgrep.sh <venv-dir>"
[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] || stop "needs Linux x86_64, this is $(uname -s) $(uname -m) (the semgrep row is linux-x64 only)"
line=$(awk -F'\t' '$1=="semgrep" && $3=="pypi-linux-x64" {print; exit}' "$TOOLS")
[ -n "$line" ] || stop "no semgrep pypi-linux-x64 row in $TOOLS"
IFS=$'\t' read -r _ ver _ url sha lockrel <<<"$line"
lock="$(cd "$(dirname "$TOOLS")/.." && pwd)/$lockrel"
[ -f "$lock" ] || stop "lock file $lockrel (column 6 of the semgrep row) not found at $lock"
case "$url" in https://files.pythonhosted.org/*) ;; *) stop "the wheel url is not on files.pythonhosted.org: $url" ;; esac
tag=$(basename "$url" | sed -n 's/.*-manylinux_\([0-9]*_[0-9]*\)_x86_64\.whl$/\1/p')
[ -n "$tag" ] || stop "the wheel $(basename "$url") is not a manylinux x86_64 wheel"
need="${tag/_/.}"
libc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')
[ -n "$libc" ] || stop "no glibc here (musl?); the wheel needs glibc >= $need"
[ "$(printf '%s\n%s\n' "$need" "$libc" | sort -V | head -1)" = "$need" ] || stop "glibc $libc is older than the wheel's manylinux_$tag (needs >= $need)"
# the lock must pin the row's version and list the row's wheel sha256 (docs/gate.md)
grep -qE "^semgrep==$ver( |\\\\|\$)" "$lock" || stop "$lockrel does not pin semgrep==$ver (the row's version)"
awk -v want="$sha" '/^semgrep==/{f=1;next} f&&/^[^ ]/{f=0} f&&index($0,"--hash=sha256:" want){hit=1} END{exit !hit}' "$lock" \
  || stop "$lockrel does not list the row's wheel sha256 $sha among semgrep's hashes"
flags=(--require-hashes --no-deps --only-binary :all: -r "$lock")
if command -v uv >/dev/null 2>&1; then
  venvcmd="uv venv $venv"; installcmd="uv pip install --python $venv/bin/python ${flags[*]}"
else
  venvcmd="python3 -m venv $venv"; installcmd="$venv/bin/pip install --quiet ${flags[*]}"   # the dev box has no ensurepip, so it uses uv
fi
if [ -n "${INSTALL_SEMGREP_DRY_RUN:-}" ]; then echo "dry run: $venvcmd && $installcmd"; echo "$venv/exposed"; exit 0; fi
pyv=$(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null) || stop "python3 not found"
[ "$pyv" = "3.13" ] || echo "warning: python3 is $pyv; the lock is proven on 3.13" >&2
rm -rf "$venv"
if command -v uv >/dev/null 2>&1; then
  uv venv --quiet --python python3 "$venv" || stop "cannot create the venv $venv"
  uv pip install --quiet --python "$venv/bin/python" "${flags[@]}" || stop "uv refused the lock (a bad hash, or a package without a wheel for this Python)"
else
  python3 -m venv "$venv" || stop "cannot create the venv $venv (python3 -m venv needs ensurepip)"
  "$venv/bin/pip" install --quiet "${flags[@]}" || stop "pip refused the lock (a bad hash, or a package without a wheel for this Python)"
fi
got=$("$venv/bin/semgrep" --version 2>/dev/null | tail -1)
[ "$got" = "$ver" ] || stop "installed semgrep reports '$got', the row says $ver"
mkdir -p "$venv/exposed" || stop "cannot create $venv/exposed"
for t in semgrep pysemgrep; do
  [ -x "$venv/bin/$t" ] || stop "the venv has no $t"
  ln -s "$venv/bin/$t" "$venv/exposed/$t" || stop "cannot link $t into $venv/exposed"
done
echo "semgrep $got installed from $lockrel, every package hash-checked"
echo "$venv/exposed"
