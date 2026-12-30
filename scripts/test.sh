#!/bin/sh
# The standalone runner also works with Command Line Tools without XCTest.
set -eu
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cp Sources/MacProbe/include/MacProbe.h "$temp/"
echo 'module MacProbe { header "MacProbe.h" export * }' > "$temp/module.modulemap"
clang -Wall -Wextra -I "$temp" -c Sources/MacProbe/MacProbe.c -o "$temp/probe.o"
swiftc -parse-as-library -DSTANDALONE -I "$temp" Sources/RPC/*.swift \
    Tests/RPCTests/*.swift "$temp/probe.o" -o "$temp/checks"
"$temp/checks"
