#!/bin/sh
# Cache the pinned, architecture-specific Node distribution on first extension use.
# The native launcher calls this only when opening the Store or running a command.
set -eu
version=22.23.5
case "$(/usr/bin/uname -m)" in
  arm64) arch=arm64; sha=e7131995759b61a0170b646010d2ad35a5d37b4cb0d471f3e8317eac6f742f3d ;;
  x86_64) arch=x64; sha=c53383238206b9ae4db23c5d8a63645e2e753bec8ab51a49cc81939aa64e9422 ;;
  *) echo "Unsupported Mac architecture" >&2; exit 1 ;;
esac
dir=$1/node-v$version-darwin-$arch
shift
progress=no
if [ "${1:-}" = "--progress" ]; then progress=yes; shift; fi
phase() {
  if [ "$progress" = yes ]; then printf '{"event":"setup","stage":"%s"}\n' "$1"; fi
}
if [ ! -x "$dir/node" ]; then
  umask 077
  /bin/mkdir -p "$dir"
  tmp=$(/usr/bin/mktemp -d "$dir/.download.XXXXXX")
  trap '/bin/rm -rf "$tmp"' EXIT
  child=
  trap 'if [ -n "$child" ]; then kill "$child" 2>/dev/null || true; fi; exit 1' HUP INT TERM
  dist=node-v$version-darwin-$arch
  phase download
  /usr/bin/curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 180 \
    "https://nodejs.org/dist/v$version/$dist.tar.gz" -o "$tmp/node.tar.gz" &
  child=$!
  if [ "$progress" = yes ]; then
    last=0
    while kill -0 "$child" 2>/dev/null; do
      /bin/sleep 1
      size=$(/usr/bin/stat -f %z "$tmp/node.tar.gz" 2>/dev/null || echo 0)
      if [ "$size" -gt "$last" ]; then
        printf '{"event":"setup","stage":"download","bytes":%s}\n' "$size"
        last=$size
      fi
    done
  fi
  wait "$child"
  child=
  phase verify
  (cd "$tmp" && echo "$sha  node.tar.gz" | /usr/bin/shasum -a 256 -c - >&2)
  phase unpack
  (cd "$tmp" && /usr/bin/tar xzf node.tar.gz "$dist/bin/node" "$dist/LICENSE")
  # Publish only verified, complete files. Concurrent first launches can safely finish in either order.
  /bin/mv -f "$tmp/$dist/LICENSE" "$dir/LICENSE"
  /bin/mv -f "$tmp/$dist/bin/node" "$dir/node"
  /bin/rm -rf "$tmp"
  trap - EXIT HUP INT TERM
  phase ready
fi
exec "$dir/node" "$@"
