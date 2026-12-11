#!/usr/bin/env bash
# ==============================================================================
# scripts/release-local.sh — Build, Package, and Publish Ambrosia from Local Machine
#
# Builds Ambrosia in Release configuration on Apple Silicon macOS, ad-hoc
# signs the .app bundle, packages an unsigned DMG with /Applications symlink,
# generates SHA-256 checksum, publishes the GitHub Release via gh CLI, and
# dispatches the cask update event to kyrielie/homebrew-yggdrasil.
#
# Usage:
#   ./scripts/release-local.sh <version> [--skip-tests] [--dry-run]
#
# Example:
#   ./scripts/release-local.sh 0.2.0
#   ./scripts/release-local.sh v0.2.0 --dry-run
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="Ambrosia"
EXPECTED_USER="kyrielie"
EXPECTED_EMAIL="83477979+kyrielie@users.noreply.github.com"
TAP_REPO="kyrielie/homebrew-yggdrasil"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info()  { echo -e "${BLUE}==>${NC} $1"; }
log_ok()    { echo -e "    ${GREEN}[✓]${NC} $1"; }
log_warn()  { echo -e "    ${YELLOW}[!]${NC} $1"; }
log_err()   { echo -e "    ${RED}[✗]${NC} $1" >&2; }

# Parse arguments
VERSION=""
SKIP_TESTS=0
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    --skip-tests)
      SKIP_TESTS=1
      ;;
    --dry-run)
      DRY_RUN=1
      ;;
    -h|--help)
      echo "Usage: $0 <version> [--skip-tests] [--dry-run]"
      echo ""
      echo "Arguments:"
      echo "  <version>       Semantic version to release (e.g. 0.2.0 or v0.2.0)"
      echo "  --skip-tests    Skip pre-flight test suite and SwiftLint"
      echo "  --dry-run       Build DMG and checksum locally without pushing commit or publishing release"
      exit 0
      ;;
    *)
      if [ -z "$VERSION" ]; then
        VERSION="${arg#v}"
      else
        log_err "Unknown argument: $arg"
        exit 1
      fi
      ;;
  esac
done

if [ -z "$VERSION" ]; then
  log_err "Release version required (e.g. 0.2.0 or v0.2.0)."
  echo "Usage: $0 <version> [--skip-tests] [--dry-run]" >&2
  exit 1
fi

TAG="v${VERSION}"

echo "======================================================================"
echo " Ambrosia Local Release Pipeline: ${TAG}"
echo "======================================================================"

# ------------------------------------------------------------------------------
# 1. Identity, Branch & Clean-Tree Guards
# ------------------------------------------------------------------------------
if [ "$DRY_RUN" -eq 1 ]; then
  log_info "Dry run mode: skipping gh auth, git config, and branch/tree mutations."
else
  log_info "Verifying Git branch, clean working tree, and GitHub CLI auth..."

  CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
  if [ "$CURRENT_BRANCH" != "main" ]; then
    log_err "Releases must be cut from 'main' (currently on '$CURRENT_BRANCH')."
    exit 1
  fi
  if ! git diff --quiet || ! git diff --cached --quiet; then
    log_err "Working tree has uncommitted or staged changes. Commit or stash before releasing."
    exit 1
  fi
  log_ok "On clean 'main' branch."

  CURRENT_GH_USER=$(gh api user --jq '.login' 2>/dev/null || echo "")
  if [ "$CURRENT_GH_USER" != "$EXPECTED_USER" ]; then
    log_warn "Active gh account is '$CURRENT_GH_USER' (expected '$EXPECTED_USER'). Switching..."
    gh auth switch --user "$EXPECTED_USER"
    gh auth setup-git
    log_ok "Switched gh active account to '$EXPECTED_USER'."
  else
    log_ok "gh CLI authenticated as '$EXPECTED_USER'."
  fi

  git config user.name "$EXPECTED_USER"
  git config user.email "$EXPECTED_EMAIL"
  log_ok "Git author config aligned to $EXPECTED_USER <$EXPECTED_EMAIL>."
fi

# ------------------------------------------------------------------------------
# 2. Pre-flight Tests & Linting
# ------------------------------------------------------------------------------
if [ "$SKIP_TESTS" -eq 1 ]; then
  log_warn "Skipping pre-flight tests (--skip-tests specified)."
else
  log_info "Running XcodeGen project generation and test suite (./test.sh -q)..."
  xcodegen generate >/dev/null
  if ! ./test.sh -q; then
    log_err "Tests or SwiftLint failed. Aborting release."
    exit 1
  fi
  log_ok "All tests and SwiftLint passed."
fi

# ------------------------------------------------------------------------------
# 3. Version Bump & Project Generation
# ------------------------------------------------------------------------------
if [ "$DRY_RUN" -eq 1 ]; then
  log_info "Dry run mode: leaving project.yml untouched (passing MARKETING_VERSION=${VERSION} to xcodebuild)."
  xcodegen generate >/dev/null
else
  log_info "Updating MARKETING_VERSION to ${VERSION} and incrementing CURRENT_PROJECT_VERSION..."
  CURRENT_BUILD_NUM=$(grep -m1 -E 'CURRENT_PROJECT_VERSION:' project.yml | awk '{print $2}')
  NEXT_BUILD_NUM=$(( ${CURRENT_BUILD_NUM:-0} + 1 ))
  sed -i.bak -E "s/MARKETING_VERSION:.*/MARKETING_VERSION: ${VERSION}/" project.yml
  sed -i.bak -E "s/CURRENT_PROJECT_VERSION:.*/CURRENT_PROJECT_VERSION: ${NEXT_BUILD_NUM}/" project.yml
  rm -f project.yml.bak

  xcodegen generate >/dev/null
  log_ok "project.yml updated to ${VERSION} (build ${NEXT_BUILD_NUM}) and Ambrosia.xcodeproj regenerated."
fi

# The version-bump commit is created and pushed in section 7, only after the build
# and packaging have succeeded, so a failed build never leaves a release commit on main.

# ------------------------------------------------------------------------------
# 4. Release Build (Universal: ARM64 + x86_64)
# ------------------------------------------------------------------------------
BUILD_DIR="${TMPDIR:-/tmp}/ambrosia-release-build"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# Kept outside BUILD_DIR so the log survives cleanup and failed runs.
LOG_DIR="${TMPDIR:-/tmp}/ambrosia-release-logs"
mkdir -p "$LOG_DIR"
BUILD_LOG="$LOG_DIR/xcodebuild-${TAG}.log"

log_info "Building Ambrosia in Release configuration (Universal: ARM64 + x86_64)..."
if ! xcodebuild \
  -project Ambrosia.xcodeproj \
  -scheme Ambrosia \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$BUILD_DIR" \
  MARKETING_VERSION="${VERSION}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build >"$BUILD_LOG" 2>&1; then
  log_err "xcodebuild failed. Compiler errors:"
  { grep -E "error:" "$BUILD_LOG" | sort -u | head -30; } >&2 || true
  log_err "Full log: $BUILD_LOG"
  log_err "Nothing was committed or pushed. To revert the local version bump: git checkout project.yml Ambrosia/Resources/Info.plist"
  exit 1
fi

APP_PATH=$(find "$BUILD_DIR/Build/Products/Release" -maxdepth 1 -name "*.app" -print -quit)
if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
  log_err "Could not find built .app in $BUILD_DIR/Build/Products/Release."
  exit 1
fi
log_ok "Built application: $APP_PATH"

log_info "Verifying Universal binary architectures (lipo)..."
for bin in "$APP_PATH/Contents/MacOS/Ambrosia" "$APP_PATH/Contents/PlugIns/AmbrosiaWidgets.appex/Contents/MacOS/AmbrosiaWidgets"; do
  if [ -f "$bin" ]; then
    BINARY_ARCHS=$(lipo -archs "$bin")
    log_ok "$(basename "$bin") architectures: $BINARY_ARCHS"
    if [[ "$BINARY_ARCHS" != *"arm64"* || "$BINARY_ARCHS" != *"x86_64"* ]]; then
      log_err "Expected universal (arm64 + x86_64) binary for $bin, got: $BINARY_ARCHS"
      exit 1
    fi
  fi
done

# ------------------------------------------------------------------------------
# 5. Ad-Hoc Code Signing
# ------------------------------------------------------------------------------
log_info "Applying inside-out ad-hoc code signature..."
ADHOC_APP_ENTITLEMENTS="$(mktemp "${TMPDIR:-/tmp}/ambrosia-app-adhoc.XXXXXX.entitlements")"
ADHOC_WIDGET_ENTITLEMENTS="$(mktemp "${TMPDIR:-/tmp}/ambrosia-widget-adhoc.XXXXXX.entitlements")"
cp Ambrosia/Ambrosia.entitlements "$ADHOC_APP_ENTITLEMENTS"
cp AmbrosiaWidgets/AmbrosiaWidgets.entitlements "$ADHOC_WIDGET_ENTITLEMENTS"

WIDGET_APPEX="$APP_PATH/Contents/PlugIns/AmbrosiaWidgets.appex"
if [ -d "$WIDGET_APPEX" ]; then
  codesign --force --sign - --entitlements "$ADHOC_WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
fi
codesign --force --sign - --entitlements "$ADHOC_APP_ENTITLEMENTS" "$APP_PATH"
rm -f "$ADHOC_APP_ENTITLEMENTS" "$ADHOC_WIDGET_ENTITLEMENTS"
codesign --verify --verbose "$APP_PATH"
log_ok "Ad-hoc signing verified."

# ------------------------------------------------------------------------------
# 6. Package DMG & Checksum
# ------------------------------------------------------------------------------
STAGING_DIR="${TMPDIR:-/tmp}/ambrosia-dmg-staging"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"

cp -R "$APP_PATH" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

DIST_DIR="$REPO_ROOT/dist"
mkdir -p "$DIST_DIR"

DMG_PATH="$DIST_DIR/${APP_NAME}.dmg"
SHA_PATH="$DIST_DIR/${APP_NAME}.dmg.sha256"
rm -f "$DMG_PATH" "$SHA_PATH"

log_info "Creating compressed DMG at $DMG_PATH..."
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null
log_ok "DMG created: $(du -sh "$DMG_PATH" | cut -f1)"

log_info "Computing SHA-256 checksum..."
cd "$DIST_DIR"
shasum -a 256 "${APP_NAME}.dmg" > "${APP_NAME}.dmg.sha256"
SHA_VAL=$(awk '{print $1}' "${APP_NAME}.dmg.sha256")
log_ok "SHA-256: $SHA_VAL"
cd "$REPO_ROOT"

# Cleanup temporary build dirs
rm -rf "$BUILD_DIR" "$STAGING_DIR"

# ------------------------------------------------------------------------------
# 7. GitHub Release Publishing & Homebrew Cask Dispatch
# ------------------------------------------------------------------------------
if [ "$DRY_RUN" -eq 1 ]; then
  log_warn "Dry run mode: skipped git commit, push, and publish."
  log_ok "Dry run complete! Release assets available at:"
  echo "    DMG:    $DMG_PATH"
  echo "    SHA256: $SHA_PATH"
  exit 0
fi

# Commit and push the version bump before publishing, so the release tag points at it.
# Ambrosia.xcodeproj is gitignored and generated from project.yml via xcodegen.
if [ -n "$(git status --porcelain project.yml)" ]; then
  log_info "Committing version bump to ${VERSION}..."
  git add project.yml
  git commit -m "chore(release): bump version to ${VERSION}"
  git push origin main
  log_ok "Pushed release commit to origin/main."
else
  log_ok "Working copy version already matches ${VERSION}."
fi

log_info "Publishing GitHub Release ${TAG}..."
if gh release view "$TAG" >/dev/null 2>&1; then
  log_info "Release $TAG exists. Uploading assets with --clobber..."
  gh release upload "$TAG" "$DMG_PATH" "$SHA_PATH" --clobber
  log_ok "Assets uploaded to existing release $TAG."
else
  log_info "Creating new release $TAG..."
  gh release create "$TAG" "$DMG_PATH" "$SHA_PATH" \
    --title "$TAG" \
    --generate-notes
  log_ok "Created GitHub Release $TAG."
fi

log_info "Dispatching cask update event to ${TAP_REPO}..."
DISPATCH_ERR=$(gh api "repos/${TAP_REPO}/dispatches" \
  --field event_type="app-release" \
  --field client_payload[app]="ambrosia" \
  --field client_payload[version]="${VERSION}" \
  --field client_payload[asset_name]="${APP_NAME}.dmg" \
  --field client_payload[asset_url]="https://github.com/kyrielie/ambrosia/releases/download/${TAG}/${APP_NAME}.dmg" 2>&1 >/dev/null) && DISPATCH_OK=1 || DISPATCH_OK=0
if [ "$DISPATCH_OK" -eq 1 ]; then
  log_ok "Successfully dispatched app-release to ${TAP_REPO}."
else
  log_warn "Failed to dispatch repository event to ${TAP_REPO}: ${DISPATCH_ERR}"
fi

echo "======================================================================"
echo -e "${GREEN} Release ${TAG} published successfully!${NC}"
echo " Release URL: https://github.com/kyrielie/ambrosia/releases/tag/${TAG}"
echo " Asset:       $DMG_PATH"
echo " SHA-256:     $SHA_VAL"
echo "======================================================================"
