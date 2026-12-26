#!/usr/bin/env bash
# The kit's full check, on macOS with Xcode.
#
#   ./tools/check.sh              every package has its files and builds by itself, and all tests pass on this Mac
#   ./tools/check.sh --simulator  the same tests on an iPhone simulator, where the audio session exists
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${1:-}" = --simulator ]; then
  device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
found = [d["udid"] for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if "iPhone" in d["deviceTypeIdentifier"]]
sys.exit("check: no iPhone simulator is installed") if not found else print(found[-1])')"
  xcodebuild test -quiet -scheme swift-kits-Package -destination "id=$device" -derivedDataPath build/simulator
  echo "check: all tests passed on the simulator"
  exit
fi

for package in packages/*/; do
  name="$(basename "$package")"
  for file in Package.swift README.md LICENSE; do
    [ -f "$package$file" ] || { echo "check: $name has no $file" >&2; exit 1; }
  done
  grep -q "\"$name\"" Package.swift || { echo "check: $name is missing from the root Package.swift" >&2; exit 1; }
  echo "== $name"
  swift build --package-path "$package" -Xswiftc -warnings-as-errors
done
echo "== tests"
swift test
echo "check: all packages passed"
