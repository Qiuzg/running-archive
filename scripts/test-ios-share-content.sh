#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-share-content-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -module-cache-path "$TEST_DIR/cache" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync/ShareContent.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/ShareContentTests.swift" \
  -o "$TEST_DIR/share-content-tests"
"$TEST_DIR/share-content-tests"
