#!/usr/bin/env bash
# Run Ambrosia's test suite locally, the same way .github/workflows/tests.yml
# does in CI: SwiftLint first, then `xcodebuild test` against both
# AmbrosiaLogicTests and AmbrosiaTests. See docs/overview.md's "Repo-wide
# engineering rules" for the invariants this enforces (Invariant 12
# force-unwrap ban, Invariant 21 build gate).
#
# Usage:
#   ./test.sh                     Run lint + logic tests + full test suite
#   ./test.sh --no-lint           Skip SwiftLint, run tests only
#   ./test.sh --lint-only         Run SwiftLint only, skip tests
#   ./test.sh --filter PATTERN    Run only tests matching PATTERN
#                                  (xcodebuild -only-testing:PATTERN, e.g.
#                                  AmbrosiaTests/CollectionStoreTests or
#                                  AmbrosiaLogicTests/WidgetSuiteTests)
#   ./test.sh --universal         Also verify universal (arm64 + x86_64) compilation
#   ./test.sh -q | --quiet        Suppress xcodebuild's own output; only
#                                  print the final pass/fail summary
#   ./test.sh -h | --help         Show this message
#
# Requires Xcode (xcodebuild) and, unless --no-lint is passed, SwiftLint
# (`brew install swiftlint`). xcbeautify is used to format xcodebuild's
# output when present, and falls back to raw output otherwise.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

PROJECT="Ambrosia.xcodeproj"
LOGIC_SCHEME="AmbrosiaLogicTests"
SCHEME="Ambrosia"
TIMESTAMP="$(date +%s)"

HOST_ARCH="$(uname -m)"
RUN_LINT=1
RUN_TESTS=1
RUN_UNIVERSAL=0
QUIET=0
FILTER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-lint)
      RUN_LINT=0
      shift
      ;;
    --lint-only)
      RUN_TESTS=0
      shift
      ;;
    --universal)
      RUN_UNIVERSAL=1
      shift
      ;;
    --filter)
      FILTER="${2:?--filter requires a PATTERN argument}"
      shift 2
      ;;
    -q|--quiet)
      QUIET=1
      shift
      ;;
    -h|--help)
      sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Run './test.sh --help' for usage." >&2
      exit 1
      ;;
  esac
done

status=0
results_file="$(pwd)/testresults.txt"
{
  echo "Ambrosia test run: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  echo "Command: $0 $*"
  echo ""
} > "$results_file"

if [[ "$RUN_LINT" -eq 1 ]]; then
  if command -v swiftlint >/dev/null 2>&1; then
    echo "==> Running SwiftLint"
    echo "=== SwiftLint ===" >> "$results_file"
    set +e
    swiftlint lint --strict >> "$results_file"
    lint_status=$?
    set -e
    if [[ "$lint_status" -ne 0 ]]; then
      echo "==> SwiftLint failed" >&2
      status=1
    else
      echo "SwiftLint passed" >> "$results_file"
    fi
    echo "" >> "$results_file"
  else
    echo "==> SwiftLint not installed, skipping (install with: brew install swiftlint)" >&2
    echo "    or re-run with --no-lint to silence this notice." >&2
  fi

  if [[ -x "./scripts/check-architecture.sh" ]]; then
    echo "==> Running architecture guardrails"
    echo "=== Architecture Guardrails ===" >> "$results_file"
    set +e
    ./scripts/check-architecture.sh >> "$results_file" 2>&1
    arch_status=$?
    set -e
    if [[ "$arch_status" -ne 0 ]]; then
      echo "==> Architecture guardrails failed" >&2
      status=1
    fi
    echo "" >> "$results_file"
  fi
fi

verify_test_completeness() {
  local test_dir="$1"
  local log_file="$2"

  if [[ ! -d "$test_dir" || ! -f "$log_file" ]]; then
    return 0
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "==> python3 not found; skipping test-completeness check for $test_dir" >&2
    return 0
  fi

  python3 - "$test_dir" "$log_file" << 'PYEOF'
import glob
import os
import re
import sys

test_dir = sys.argv[1]
log_file = sys.argv[2]

declared = []
class_re = re.compile(
    r"^\s*(?:@[A-Za-z0-9_()]+\s+)*(?:final\s+|open\s+|public\s+|internal\s+|private\s+)*"
    r"class\s+([A-Za-z0-9_]+)\s*:\s*[^{]*\bXCTestCase\b",
    re.MULTILINE,
)
test_func_re = re.compile(r"^\s*func\s+test[A-Za-z0-9_]*\s*\(", re.MULTILINE)

for path in sorted(glob.glob(os.path.join(test_dir, "**", "*.swift"), recursive=True)):
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        content = fh.read()
    if not test_func_re.search(content):
        continue
    for match in class_re.finditer(content):
        declared.append((match.group(1), path))

if not declared:
    sys.exit(0)

with open(log_file, "r", encoding="utf-8", errors="replace") as fh:
    log_text = fh.read()

suite_matches = set(re.findall(r"Test Suite '([^']+)' (?:started|passed|failed) at", log_text))
case_matches = set(re.findall(r"Test Case '-\[(?:[A-Za-z0-9_]+\.)?([A-Za-z0-9_]+) ", log_text))
executed = suite_matches | case_matches

if not executed:
    print(f"==> Notice: Could not parse XCTest suite names from {log_file}; skipping completeness check for {test_dir}")
    sys.exit(0)

missing = [(cls, path) for cls, path in declared if cls not in executed]
if missing:
    print(f"==> Test completeness check failed for {test_dir}: {len(missing)} XCTestCase class(es) on disk did not run:", file=sys.stderr)
    for cls, path in missing:
        print(f"    - {cls} ({path})", file=sys.stderr)
    print("    Run 'xcodegen generate' if new test files were added since Ambrosia.xcodeproj was last generated.", file=sys.stderr)
    sys.exit(1)

print(f"==> Verified all {len(declared)} XCTestCase classes in {test_dir} executed")
PYEOF
}

run_xcodebuild_scheme() {
  local target_scheme="$1"
  local test_dir="$2"
  local derived_data_dir="$(pwd)/DerivedData/Tests"
  local result_bundle="${derived_data_dir}/${target_scheme}-latest.xcresult"
  local log_file="/tmp/${target_scheme}-test-output.log"

  mkdir -p "$derived_data_dir"
  rm -rf "$result_bundle"

  echo "==> Running tests (xcodebuild test -scheme $target_scheme)"

  local xcodebuild_args=(
    -project "$PROJECT"
    -scheme "$target_scheme"
    -destination "platform=macOS,arch=${HOST_ARCH}"
    -resultBundlePath "$result_bundle"
    CODE_SIGNING_ALLOWED=NO
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGN_IDENTITY=""
    test
  )

  if [[ -n "$FILTER" ]]; then
    xcodebuild_args=(-only-testing:"$FILTER" "${xcodebuild_args[@]}")
  fi

  local test_status=0
  set +e
  if [[ "$QUIET" -eq 1 ]]; then
    xcodebuild "${xcodebuild_args[@]}" >"$log_file" 2>&1
    test_status=$?
  elif command -v xcbeautify >/dev/null 2>&1; then
    xcodebuild "${xcodebuild_args[@]}" 2>&1 | tee "$log_file" | xcbeautify
    test_status=${PIPESTATUS[0]}
  else
    xcodebuild "${xcodebuild_args[@]}" 2>&1 | tee "$log_file"
    test_status=${PIPESTATUS[0]}
  fi
  set -e

  if [[ "$test_status" -ne 0 ]]; then
    status=1
    echo "==> $target_scheme failed (exit $test_status)" >&2
    if [[ "$QUIET" -eq 1 ]]; then
      echo "    Full output: $log_file" >&2
    fi
    echo "    Result bundle: $result_bundle" >&2
  else
    echo "==> $target_scheme passed"
    if [[ -z "$FILTER" && -n "$test_dir" ]]; then
      if ! verify_test_completeness "$test_dir" "$log_file"; then
        status=1
      fi
    fi
  fi

  {
    echo "=== Xcode Tests ($target_scheme) ==="
    if [[ "$test_status" -ne 0 ]]; then
      grep -E "error:|Test Case .* failed" "$log_file" | head -n 80 || true
    fi
    if [[ -d "$result_bundle" ]]; then
      xcrun xcresulttool get test-results summary --path "$result_bundle" 2>&1 || true
    fi
    echo ""
  } >> "$results_file"
}

if [[ "$RUN_TESTS" -eq 1 ]]; then
  if [[ -z "$FILTER" ]]; then
    run_xcodebuild_scheme "$LOGIC_SCHEME" "AmbrosiaLogicTests"
    run_xcodebuild_scheme "$SCHEME" "AmbrosiaTests"
  elif [[ "$FILTER" == AmbrosiaLogicTests* ]]; then
    run_xcodebuild_scheme "$LOGIC_SCHEME" "AmbrosiaLogicTests"
  else
    run_xcodebuild_scheme "$SCHEME" "AmbrosiaTests"
  fi
fi

if [[ "$RUN_UNIVERSAL" -eq 1 ]]; then
  echo "==> Verifying universal compilation (arm64 + x86_64)"
  univ_log="/tmp/${SCHEME}-universal-build.log"
  univ_args=(
    -project "$PROJECT"
    -scheme "$SCHEME"
    -configuration Release
    -destination "generic/platform=macOS"
    ARCHS="arm64 x86_64"
    ONLY_ACTIVE_ARCH=NO
    CODE_SIGNING_ALLOWED=NO
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGN_IDENTITY=""
    build
  )
  univ_status=0
  set +e
  if [[ "$QUIET" -eq 1 ]]; then
    xcodebuild "${univ_args[@]}" >"$univ_log" 2>&1
    univ_status=$?
  elif command -v xcbeautify >/dev/null 2>&1; then
    xcodebuild "${univ_args[@]}" 2>&1 | xcbeautify
    univ_status=${PIPESTATUS[0]}
  else
    xcodebuild "${univ_args[@]}"
    univ_status=$?
  fi
  set -e
  if [[ "$univ_status" -ne 0 ]]; then
    status=1
    echo "==> Universal build failed (exit $univ_status)" >&2
    if [[ "$QUIET" -eq 1 ]]; then
      echo "    Full output: $univ_log" >&2
    fi
    {
      echo "=== Universal Build ==="
      echo "Universal build failed (exit $univ_status)"
      grep -E "error:" "$univ_log" | head -n 40 || true
      echo ""
    } >> "$results_file"
  else
    echo "==> Universal build passed"
  fi
fi

echo "==> Results written to $results_file"

if [[ "$status" -eq 0 ]]; then
  echo "==> All checks passed"
else
  echo "==> One or more checks failed" >&2
fi

exit "$status"
