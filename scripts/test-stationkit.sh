#!/bin/bash
# Runs the StationKit tests, each in its own process and in parallel. A test
# that does not finish in time is reported by name instead of blocking the run.
set -uo pipefail
cd "$(dirname "$0")/../Packages/StationKit"
swift build --build-tests 2>&1 | grep -E "error|Build complete" || exit 1
bundle="$(swift build --show-bin-path)/StationKitTests.xctest/Contents/MacOS/StationKitTests"
[ -f "$bundle" ] || { echo "test bundle not found: $bundle"; exit 1; }
helper="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"
platform="$(xcrun --show-sdk-platform-path)/Developer"
export DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib"
logs="$(mktemp -d)"; trap 'rm -rf "$logs"' EXIT

run() {
  "$helper" --test-bundle-path "$bundle" --testing-library swift-testing --filter "$1" "$bundle" > "$logs/$1" 2>&1 &
  local pid=$! i
  for i in $(seq 1 150); do kill -0 $pid 2>/dev/null || break; sleep 0.1; done
  if kill $pid 2>/dev/null; then wait $pid 2>/dev/null; echo "FAIL $1 (timed out)"; tail -3 "$logs/$1"; return 1; fi
  wait $pid && grep -q "Test run with [1-9]" "$logs/$1" && { echo "ok   $1"; return 0; }
  echo "FAIL $1"; grep -E "✘|↳" "$logs/$1"; return 1
}

tests="$(sed -nE 's/^ *@Test.*func ([A-Za-z]+)\(.*/\1/p' Tests/StationKitTests/GatewayTests.swift) ModelTests"
pids=(); for test in $tests; do run "$test" & pids+=($!); done
status=0; for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit $status
