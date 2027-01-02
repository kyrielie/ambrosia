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

out6="$(grep -rnE '\bmetaDB\??\.[a-z][A-Za-z0-9_]*' Ambrosia/LibraryUI/ Ambrosia/Preferences/ Ambrosia/Reader/ | grep -vE ':[0-9]+:[[:space:]]*//' | grep -vE '\bmetaDB\??\.(ao3MetadataStore|annotationStore|readingHistoryStore|visibilityRuleStore|maintenanceStore|facetQueryStore|activityEventStore|relevanceQueryStore|seriesStore|ao3RemoteStatusStore)\b' || true)"
report_check "No direct raw metaDB calls in LibraryUI/, Preferences/, or Reader/ (use Database/Stores/)" "$out6"

out7="$(grep -rnE '\b(ReaderPreferences|ThemePaletteStore|AnnotationBackupManager|LibraryRegistry)\.shared\b' Ambrosia/Reader/ | grep -v 'Ambrosia/Reader/ReaderHostContext\.swift:' | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
report_check "No app-singleton .shared calls in Ambrosia/Reader/ outside ReaderHostContext.swift" "$out7"

out8="$(grep -rnE '(^|[^A-Za-z0-9_.])print[[:space:]]*\(' Ambrosia/ | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
report_check "No raw print( in production Swift under Ambrosia/ (use AmbrosiaLog or os.Logger)" "$out8"

out9="$(grep -rnE '\b(try!|as!)\b' Ambrosia/ | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
report_check "No try! or as! in production Swift under Ambrosia/" "$out9"

out10="$(grep -rn 'UserDefaults\.standard' Ambrosia/ | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
report_check "No raw UserDefaults.standard in Ambrosia/ (use AppEnvironment-isolated UserDefaults)" "$out10"

if [[ "$failures" -ne 0 ]]; then
    echo "Architecture guardrail check failed ($failures violation(s))." >&2
    exit 1
fi

if grep -rnE "^import (AppKit|SwiftUI|WebKit)" "$ROOT_DIR/Modules/AmbrosiaQuery/Sources" "$ROOT_DIR/Modules/AO3EPUBKit/Sources" 2>/dev/null; then
  echo "ERROR: UI framework imports are forbidden in Modules/AmbrosiaQuery and Modules/AO3EPUBKit." >&2
  exit 1
fi
echo "OK: No AppKit/SwiftUI/WebKit imports in Modules/AmbrosiaQuery or Modules/AO3EPUBKit"

if grep -rnE "^import SQLite\b" "$ROOT_DIR/Modules/AmbrosiaQuery/Sources" 2>/dev/null; then
  echo "ERROR: SQLite imports are forbidden in Modules/AmbrosiaQuery/Sources." >&2
  exit 1
fi
echo "OK: No SQLite imports in Modules/AmbrosiaQuery/Sources"

echo "All architecture guardrails passed."
