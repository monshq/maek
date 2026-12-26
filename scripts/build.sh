#!/bin/sh
# Builds dist/<target>/, ready to copy to a server. Targets: linux-x64 (default), linux-arm64.
set -eu
cd "$(dirname "$0")/.."
target=${1:-linux-x64}
case "$target" in linux-x64|linux-arm64) ;; *) echo "unknown target: $target" >&2; exit 1 ;; esac
out="dist/$target"
rm -rf "$out"
mkdir -p "$out/systemd"
podman build -q -t maek-build deploy/build >/dev/null
# One cache for each target, so two builds can run at the same time.
podman run --rm \
    -v "$PWD/package.blood:/work/package.blood:ro" -v "$PWD/package.lock:/work/package.lock:ro" \
    -v "$PWD/src:/work/src:ro" -v "$PWD/$out:/out" -v "maek-cache-$target:/root/.cache/blood" \
    maek-build sh -c 'blood pkg fetch && blood build --target "$1" -o /out/maek' build "$target"
cp deploy/install.sh deploy/maek.sysusers.conf deploy/maek.tmpfiles.conf deploy/maek.logrotate.conf "$out/"
cp deploy/systemd/maek-webhook.service deploy/systemd/maek-work.path deploy/systemd/maek-work.service "$out/systemd/"
echo "built $out"
