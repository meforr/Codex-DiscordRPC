#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product codex-rpc
binary="$(swift build -c release --show-bin-path)/codex-rpc"
if [ "$#" -gt 0 ]; then
    "$binary" config "$1"
fi
exec "$binary" install
