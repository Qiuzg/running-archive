#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /private/tmp/running-health-authorization-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
NATIVE_SOURCE="$PROJECT_ROOT/ios/RunningArchiveSync/RunningArchiveSync"
python3 - "$NATIVE_SOURCE/HealthKitService.swift" \
  "$PROJECT_ROOT/ios/RunningArchiveSync/Tests/HealthAuthorizationTests.swift" \
  "$TEST_DIR/HealthAuthorizationTests.swift" <<'PY'
from pathlib import Path
import sys

source, tests, output = map(Path, sys.argv[1:])
text = source.read_text()
marker = "private actor HealthAuthorizationGate {"
if text.count(marker) != 1:
    raise SystemExit("Expected exactly one production HealthAuthorizationGate")
gate = text[text.index(marker):]
if "private final class HealthAuthorizationTicket:" not in gate:
    raise SystemExit("Production authorization cancellation ticket is missing")
output.write_text("import Foundation\n\n" + gate + "\n" + tests.read_text())
PY
xcrun swiftc -module-cache-path "$TEST_DIR/cache" -parse-as-library \
  -swift-version 6 -strict-concurrency=complete \
  "$TEST_DIR/HealthAuthorizationTests.swift" -o "$TEST_DIR/authorization-tests"
"$TEST_DIR/authorization-tests"
