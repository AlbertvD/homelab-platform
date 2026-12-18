#!/usr/bin/env bash
# C1 with the real git of this machine and real gitleaks: committed .gitattributes must not hide a secret
# (T25). Two known cases: '* -diff' and '* binary'. Run on the Mac and, for git 2.43, in ubuntu:24.04 (dev VM, Podman).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; CHECKS="${CHECKS_UNDER_TEST:-$ROOT/checks}"
for v in $(env | cut -d= -f1 | grep -E '^GIT_|TOKEN|SECRET|PASSWORD|API_KEY|CREDENTIAL' || true); do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; export CHECKS_TOOLS_DIR="$T/tools"
PASS=0; FAILN=0; ok() { PASS=$((PASS+1)); echo "  ok   $1"; }; bad() { FAILN=$((FAILN+1)); echo "  FAIL $1"; }
echo "git: $(/usr/bin/git --version)"
CFG='{"version":1,"checks":{"secrets":{"mode":"enforce"},"destructive":{"mode":"enforce"},"build":{"mode":"off","reason":"none"}}}'
TOKEN="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 36)"
for attr in '* -diff' '* binary' '* -text -diff'; do
  d="$T/r$RANDOM"; mkdir -p "$d"; git -C "$d" init -q -b main; git -C "$d" config user.email t@e.invalid; git -C "$d" config user.name t
  printf '%s\n' "$CFG" > "$d/platform.config.json"; printf '%s\n' "$attr" > "$d/.gitattributes"
  echo "token = $TOKEN" > "$d/leak.txt"; git -C "$d" add -A; git -C "$d" commit -q -m leak
  out=$(bash "$CHECKS/secrets.sh" "$d" 2>&1); rc=$?
  { [ $rc -eq 1 ] && printf '%s' "$out" | grep -q "secrets found"; } && ok "attributes '$attr' do not hide a committed token (exit 1)" || { bad "attributes '$attr' (rc=$rc)"; printf '%s\n' "$out" | tail -6; }
done
d="$T/clean"; mkdir -p "$d"; git -C "$d" init -q -b main; git -C "$d" config user.email t@e.invalid; git -C "$d" config user.name t
printf '%s\n' "$CFG" > "$d/platform.config.json"; printf '* -diff\n' > "$d/.gitattributes"; echo hello > "$d/a.txt"; git -C "$d" add -A; git -C "$d" commit -q -m c
bash "$CHECKS/secrets.sh" "$d" >/dev/null 2>&1; [ $? -eq 0 ] && ok "a clean repo with '* -diff' passes (0)" || bad "clean repo with attributes"
echo "git attrs: $PASS passed, $FAILN failed"; [ "$FAILN" -eq 0 ]
