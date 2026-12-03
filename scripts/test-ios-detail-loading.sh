#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-detail-loading-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
NATIVE_SOURCE="$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync"
# Compile production Store and request-pool logic, replacing only SwiftData/HealthKit IO.
awk 'BEGIN { print "import Combine" } !/^import SwiftData$/ { print }' \
  "$NATIVE_SOURCE/ArchiveStore.swift" > "$TEST_DIR/ArchiveStore.swift"
cat >> "$TEST_DIR/ArchiveStore.swift" <<'SWIFT'
extension ArchiveStore {
    func expirePresentationForTest(id: String, at date: Date) { presentationDates[id] = date }
    func presentationDateForTest(id: String) -> Date? { presentationDates[id] }
    func expireRawWorkoutForTest(id: String, at date: Date) {
        if let saved = rawWorkouts[id] { rawWorkouts[id] = (date, saved.workout) }
    }
    func finishInvalidationsForTest() async { for task in invalidationTasks.values { await task.value } }
    func memoryCacheCountsForTest() -> (detail: Int, metrics: Int) { (detailCache.count, metricsCache.count) }
    func memoryCacheIDsForTest() -> (detail: Set<String>, metrics: Set<String>) {
        (Set(detailCache.keys), Set(metricsCache.keys))
    }
}
SWIFT
awk 'BEGIN { print "import Foundation" }
  /^struct RunningFormMetricsView/ { exit }
  !/^import Charts$/ && !/^import SwiftUI$/ { print }' \
  "$NATIVE_SOURCE/ActivityHealthMetrics.swift" > "$TEST_DIR/WorkoutMetricPresentation.swift"
xcrun swiftc -module-cache-path "$TEST_DIR/cache" \
  "$NATIVE_SOURCE/RuntimeSupport.swift" "$NATIVE_SOURCE/Models.swift" "$NATIVE_SOURCE/ArchiveModels.swift" \
  "$NATIVE_SOURCE/TrainingJournal.swift" "$NATIVE_SOURCE/MonthlyReport.swift" "$NATIVE_SOURCE/TrainingAnalysisMath.swift" \
  "$NATIVE_SOURCE/ExportFileWriter.swift" "$NATIVE_SOURCE/AnalysisExport.swift" "$NATIVE_SOURCE/ExportAnalysisMath.swift" \
  "$NATIVE_SOURCE/ActivityKilometerSplits.swift" "$TEST_DIR/WorkoutMetricPresentation.swift" \
  "$TEST_DIR/ArchiveStore.swift" "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/ActivityDetailLoadingTests.swift" \
  -o "$TEST_DIR/detail-loading-tests"
"$TEST_DIR/detail-loading-tests"
