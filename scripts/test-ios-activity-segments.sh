#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-activity-segment-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -module-cache-path "$TEST_DIR/cache" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync/Models.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync/ActivitySegmentsPresentation.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/ActivitySegmentsPresentationTests.swift" \
  -o "$TEST_DIR/activity-segment-tests"
"$TEST_DIR/activity-segment-tests"
