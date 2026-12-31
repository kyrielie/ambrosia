#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

failures=0

report_check() {
    local description="$1"
    local output="$2"
    if [[ -n "$output" ]]; then
        echo "FAIL: $description" >&2
        echo "$output" >&2
        failures=$((failures + 1))
    else
        echo "OK: $description"
    fi
}

out1="$(grep -rn 'AppDelegate\.shared' Ambrosia/ | grep -v '^Ambrosia/App/' || true)"
report_check "No AppDelegate.shared outside Ambrosia/App/" "$out1"

out2="$(grep -rnE '^import SwiftUI\b' Ambrosia/Database/ || true)"
report_check "No import SwiftUI in Ambrosia/Database/" "$out2"

out3="$(grep -rnE '^import AppKit\b' Ambrosia/Database/MetaDB/ Ambrosia/Database/Stores/ || true)"
report_check "No import AppKit in Ambrosia/Database/MetaDB/ or Stores/" "$out3"

out4="$(grep -rnE 'swiftlint:disable.*\b(file_length|type_body_length)\b' Ambrosia/ Modules/ AmbrosiaWidgets/ || true)"
report_check "No swiftlint:disable file_length or type_body_length in production Swift" "$out4"

if [[ "$failures" -ne 0 ]]; then
    echo "Architecture guardrail check failed ($failures violation(s))." >&2
    exit 1
fi

echo "All architecture guardrails passed."
