#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-chart-timeline-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
# Exercise the actual plot-coordinate and persistent-selection helpers without a UI runtime.
awk 'BEGIN { print "import Foundation"; print "import CoreGraphics" }
  /^enum ActivityChartInteraction/ { copying = 1 }
  /^final class ActivityChartSelectionStore/ { exit }
  copying { print }' \
  "$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync/ActivityCharts.swift" > "$TEST_DIR/ActivityChartInteraction.swift"
xcrun swiftc -module-cache-path "$TEST_DIR/cache" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync/ActivityChartTimeline.swift" \
  "$TEST_DIR/ActivityChartInteraction.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/ActivityChartTimelineTests.swift" \
  -o "$TEST_DIR/chart-timeline-tests"
"$TEST_DIR/chart-timeline-tests"
