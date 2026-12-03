#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-kilometer-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
NATIVE_SOURCE="$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync"
awk 'BEGIN { print "import Foundation" }
  /^struct RunningFormMetricsView/ { exit }
  !/^import Charts$/ && !/^import SwiftUI$/ { print }' \
  "$NATIVE_SOURCE/ActivityHealthMetrics.swift" > "$TEST_DIR/WorkoutMetricPresentation.swift"
xcrun swiftc -module-cache-path "$TEST_DIR/cache" \
  "$NATIVE_SOURCE/RuntimeSupport.swift" "$NATIVE_SOURCE/Models.swift" "$NATIVE_SOURCE/ArchiveModels.swift" \
  "$NATIVE_SOURCE/TrainingJournal.swift" "$NATIVE_SOURCE/MonthlyReport.swift" "$NATIVE_SOURCE/TrainingAnalysisMath.swift" \
  "$NATIVE_SOURCE/ExportFileWriter.swift" "$NATIVE_SOURCE/AnalysisExport.swift" "$NATIVE_SOURCE/ExportAnalysisMath.swift" \
  "$NATIVE_SOURCE/ActivityKilometerSplits.swift" "$TEST_DIR/WorkoutMetricPresentation.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/ActivityKilometerSplitsTests.swift" \
  -o "$TEST_DIR/kilometer-tests"
"$TEST_DIR/kilometer-tests"
