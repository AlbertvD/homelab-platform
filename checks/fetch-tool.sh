#!/usr/bin/env bash
# fetch-tool.sh <gitleaks|node|bun> <dest-dir>
# Downloads the pinned version (checks/tools.tsv), checks its sha256, unpacks into
# dest-dir and prints the absolute path of the binary. Never uses PATH or a tool cache.
# Exit 0 ok, 2 could not fetch/verify. CHECKS_TOOLS_FILE overrides the list (tests).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${CHECKS_TOOLS_FILE:-$HERE/tools.tsv}"
name="${1:-}"; dest="${2:-}"
stop() { echo "COULD NOT CHECK: fetch-tool: $*" >&2; exit 2; }
[ -n "$name" ] && [ -n "$dest" ] || stop "usage: fetch-tool.sh <name> <dest-dir>"
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) plat=linux-x64 ;;
  Linux-aarch64) plat=linux-arm64 ;;   # no committed rows: only a test-only tools file (CHECKS_TOOLS_FILE) pins this
  Darwin-arm64) plat=darwin-arm64 ;;
  *) stop "no pinned $name for $(uname -s)-$(uname -m)" ;;
esac
line=$(awk -F'\t' -v n="$name" -v p="$plat" '$1==n && $3==p {print; exit}' "$TOOLS")
[ -n "$line" ] || stop "no pinned $name for $plat in $TOOLS"
IFS=$'\t' read -r _ ver _ url sha inner <<<"$line"
mkdir -p "$dest" || stop "cannot create $dest"
dest="$(cd "$dest" && pwd)"
bin="$dest/$name-$ver/$inner"
if [ -x "$bin" ] && [ -f "$dest/$name-$ver/.verified" ]; then echo "$bin"; exit 0; fi
rm -rf "$dest/$name-$ver"; mkdir -p "$dest/$name-$ver"
archive="$dest/$name-$ver.download"
curl -fsSL --retry 3 -o "$archive" "$url" || stop "download failed: $url"
if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$archive" | awk '{print $1}')
else got=$(shasum -a 256 "$archive" | awk '{print $1}'); fi
[ "$got" = "$sha" ] || { rm -f "$archive"; stop "checksum mismatch for $name $ver (want $sha, got $got)"; }
case "$url" in
  *.tar.gz) tar -xzf "$archive" -C "$dest/$name-$ver" ;;
  *.tar.xz) tar -xJf "$archive" -C "$dest/$name-$ver" ;;
  *.zip)    unzip -q "$archive" -d "$dest/$name-$ver" ;;
  *) stop "unknown archive type: $url" ;;
esac || stop "unpack failed"
rm -f "$archive"
[ -x "$bin" ] || stop "$inner not found in archive"
: >"$dest/$name-$ver/.verified"
echo "$bin"
