#!/bin/sh
# Run from a Unix host with Go, zip and Python 3. Optionally pass a public app ID.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
out="$PWD/.build/Codex-RPC-Windows-x64.zip"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pkg="$tmp/Codex-RPC"
mkdir "$pkg"
cp LICENSE windows/README.md "$pkg/"
printf '%s\r\n' '@echo off' 'start "" /wait "%~dp0codex-rpc.exe" doctor' > "$pkg/Check.cmd"
python3 - "$pkg/config.json" "${1:-}" <<'PY'
import json, re, sys
with open('config.example.json') as source:
    config = json.load(source)
value = sys.argv[2]
if value and not re.fullmatch('[1-9][0-9]{16,19}', value):
    sys.exit('Expected a numeric Discord Application ID')
config['applicationID'] = value
with open(sys.argv[1], 'w') as dest:
    json.dump(config, dest, indent=2)
PY
cd windows
export GOOS=windows GOARCH=amd64 CGO_ENABLED=0
go build -trimpath -buildvcs=false -ldflags="-s -w -H=windowsgui" -o "$pkg/codex-rpc.exe" .
cp "$(go env GOROOT)/LICENSE" "$pkg/LICENSE-Go.txt"
cp "$(go list -m -f '{{.Dir}}' github.com/Microsoft/go-winio)/LICENSE" "$pkg/LICENSE-go-winio.txt"
cp "$(go list -m -f '{{.Dir}}' golang.org/x/sys)/LICENSE" "$pkg/LICENSE-x-sys.txt"
cd "$tmp"
zip -q -r package.zip Codex-RPC
mv package.zip "$out"
printf '%s\n' "$out"
