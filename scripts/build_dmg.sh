#!/usr/bin/env bash
# OrbitHub — package OrbitHub.app into a universal macOS DMG installer (with optional Apple notarization).
# Licensed under GNU General Public License v3.0 or later (GPL-3.0-or-later).
#
# Usage:
#   ./scripts/build_dmg.sh                                  # universal (arm64 + x86_64) release DMG, ad-hoc signed
#   UNIVERSAL=0 ./scripts/build_dmg.sh                      # single-architecture DMG for quick local verification
#   SKIP_BUILD=1 ./scripts/build_dmg.sh                     # package an existing build/OrbitHub.app without recompiling
#   APPLE_TEAM_ID="TEAMID1234" NOTARY_PROFILE="orbithub-notary" ./scripts/build_dmg.sh
#   CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID1234)" \
#     APPLE_TEAM_ID="TEAMID1234" APPLE_ID="dev@example.com" APPLE_APP_PASSWORD="xxxx-xxxx-xxxx-xxxx" \
#     ./scripts/build_dmg.sh
#
# Environment variables:
#   CONFIGURATION       debug | release (default: release)
#   UNIVERSAL           1 builds universal arm64 + x86_64 app bundle (default: 1); 0 builds native arch only
#   SKIP_BUILD          1 reuses existing APP_BUNDLE instead of invoking build_app.sh (default: 0)
#   OUTPUT_DIR          destination folder for .app, .dmg, .sha256, and rendered cask (default: ./build)
#   APP_BUNDLE          path to OrbitHub.app when packaging (default: $OUTPUT_DIR/OrbitHub.app)
#   DMG_NAME            output disk image filename (default: OrbitHub.dmg)
#   VOL_NAME            mounted Finder volume name (default: OrbitHub)
#   VERSION             CFBundleShortVersionString override forwarded to build_app.sh
#   BUILD_NUMBER        CFBundleVersion override forwarded to build_app.sh
#   CODESIGN_IDENTITY   "-" for ad-hoc signing (default when APPLE_TEAM_ID is unset) or Developer ID Application
#   APPLE_TEAM_ID       optional Apple Developer Team ID for signing identity lookup and notarization
#   NOTARY_PROFILE      optional xcrun notarytool keychain profile name for Apple notarization + stapling
#   APPLE_ID            optional Apple ID email for headless CI notarization (used with APPLE_APP_PASSWORD & APPLE_TEAM_ID)
#   APPLE_APP_PASSWORD  optional app-specific password for headless CI notarization
#   SKIP_NOTARIZATION   1 forces skipping notarization even when credentials are present (default: 0)
#   RENDER_CASK         1 writes $OUTPUT_DIR/orbithub.rb populated with version and SHA-256 (default: 1)
#   GITHUB_REPOSITORY   optional "owner/repo" slug substituted into the rendered Homebrew cask

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="OrbitHub"
CONFIGURATION="${CONFIGURATION:-release}"
UNIVERSAL="${UNIVERSAL:-1}"
SKIP_BUILD="${SKIP_BUILD:-0}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/build}"
APP_BUNDLE="${APP_BUNDLE:-$OUTPUT_DIR/$APP_NAME.app}"
DMG_NAME="${DMG_NAME:-$APP_NAME.dmg}"
VOL_NAME="${VOL_NAME:-$APP_NAME}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
APPLE_ID="${APPLE_ID:-}"
APPLE_APP_PASSWORD="${APPLE_APP_PASSWORD:-}"
SKIP_NOTARIZATION="${SKIP_NOTARIZATION:-0}"
RENDER_CASK="${RENDER_CASK:-1}"

DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
SHA_PATH="$DMG_PATH.sha256"
CASK_TEMPLATE="$ROOT_DIR/Casks/orbithub.rb"
RENDERED_CASK_PATH="$OUTPUT_DIR/orbithub.rb"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/orbithub-dmg.XXXXXX")"
MOUNT_DIR="$WORK_DIR/mount"

cleanup() {
    if [[ -d "$MOUNT_DIR" ]] && mount | grep -Fq "on $MOUNT_DIR "; then
        hdiutil detach "$MOUNT_DIR" -force -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

require_tool() {
    command -v "$1" >/dev/null 2>&1 || fail "required tool not found: $1 (install the Command Line Tools with: xcode-select --install)"
}

for tool in hdiutil codesign lipo plutil ditto xattr shasum sed awk; do
    require_tool "$tool"
done

# ---------------------------------------------------------------------------
# 1. Resolve signing & notarization configuration
# ---------------------------------------------------------------------------

if [[ -z "$CODESIGN_IDENTITY" ]]; then
    if [[ -n "$APPLE_TEAM_ID" ]]; then
        require_tool security
        CODESIGN_IDENTITY="$(security find-identity -v -p codesigning \
            | sed -n "s/.*\"\(Developer ID Application:.*(${APPLE_TEAM_ID})\)\".*/\1/p" \
            | head -n 1)"
        [[ -n "$CODESIGN_IDENTITY" ]] || fail "no 'Developer ID Application' signing identity found in keychain for APPLE_TEAM_ID='$APPLE_TEAM_ID'"
    else
        CODESIGN_IDENTITY="-"
    fi
fi

NOTARIZE_MODE="none"
if [[ "$SKIP_NOTARIZATION" != "1" ]]; then
    if [[ -n "$NOTARY_PROFILE" ]]; then
        NOTARIZE_MODE="profile"
    elif [[ -n "$APPLE_ID" || -n "$APPLE_APP_PASSWORD" ]]; then
        [[ -n "$APPLE_ID" && -n "$APPLE_APP_PASSWORD" && -n "$APPLE_TEAM_ID" ]] || fail \
            "headless Apple ID notarization requires APPLE_ID, APPLE_APP_PASSWORD, and APPLE_TEAM_ID to all be set"
        NOTARIZE_MODE="apple_id"
    fi
fi

if [[ "$NOTARIZE_MODE" != "none" ]]; then
    [[ "$CODESIGN_IDENTITY" != "-" ]] || fail \
        "Apple notarization requires a 'Developer ID Application' certificate (set CODESIGN_IDENTITY or APPLE_TEAM_ID; cannot notarize an ad-hoc build)"
    require_tool xcrun
    xcrun --find notarytool >/dev/null 2>&1 || fail "xcrun notarytool is unavailable on this system"
    xcrun --find stapler >/dev/null 2>&1 || fail "xcrun stapler is unavailable on this system"
fi

# ---------------------------------------------------------------------------
# 2. Build or validate OrbitHub.app
# ---------------------------------------------------------------------------

if [[ "$SKIP_BUILD" == "1" ]]; then
    log "Using pre-built bundle at $APP_BUNDLE (SKIP_BUILD=1)"
else
    [[ -x "$ROOT_DIR/scripts/build_app.sh" ]] || fail "missing executable $ROOT_DIR/scripts/build_app.sh"
    CONFIGURATION="$CONFIGURATION" \
    UNIVERSAL="$UNIVERSAL" \
    CODESIGN_IDENTITY="$CODESIGN_IDENTITY" \
    APPLE_TEAM_ID="$APPLE_TEAM_ID" \
    OUTPUT_DIR="$OUTPUT_DIR" \
    VERSION="${VERSION:-}" \
    BUILD_NUMBER="${BUILD_NUMBER:-}" \
    "$ROOT_DIR/scripts/build_app.sh"
fi

[[ -d "$APP_BUNDLE" ]] || fail "application bundle not found at $APP_BUNDLE"
[[ -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" ]] || fail "executable missing in $APP_BUNDLE/Contents/MacOS/$APP_NAME"
[[ -f "$APP_BUNDLE/Contents/Info.plist" ]] || fail "Info.plist missing in $APP_BUNDLE/Contents/Info.plist"

codesign --verify --strict --verbose=2 "$APP_BUNDLE" || fail "code signature verification failed on $APP_BUNDLE"

ARCHITECTURES="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"
if [[ "$UNIVERSAL" == "1" ]]; then
    case " $ARCHITECTURES " in
        *" arm64 "*) ;;
        *) fail "UNIVERSAL=1 requested, but $APP_BUNDLE does not contain arm64 (got: $ARCHITECTURES)" ;;
    esac
    case " $ARCHITECTURES " in
        *" x86_64 "*) ;;
        *) fail "UNIVERSAL=1 requested, but $APP_BUNDLE does not contain x86_64 (got: $ARCHITECTURES)" ;;
    esac
fi

SHORT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP_BUNDLE/Contents/Info.plist")"
BUNDLE_VERSION="$(plutil -extract CFBundleVersion raw "$APP_BUNDLE/Contents/Info.plist")"

# ---------------------------------------------------------------------------
# 3. Stage DMG contents (OrbitHub.app + /Applications drop link)
# ---------------------------------------------------------------------------

STAGING_DIR="$WORK_DIR/staging"
mkdir -p "$STAGING_DIR" "$OUTPUT_DIR"

log "Staging $APP_NAME.app and Applications symlink"
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

codesign --verify --strict "$STAGING_DIR/$APP_NAME.app" || fail "staged app signature check failed"

# ---------------------------------------------------------------------------
# 4. Create compressed UDZO disk image
# ---------------------------------------------------------------------------

TMP_DMG="$WORK_DIR/$DMG_NAME"
rm -f "$DMG_PATH" "$SHA_PATH"

log "Creating compressed disk image $DMG_PATH"
create_attempt=1
max_attempts=3
until hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    -quiet \
    "$TMP_DMG"
do
    if (( create_attempt >= max_attempts )); then
        fail "hdiutil create failed after $max_attempts attempts"
    fi
    log "hdiutil reported transient busy error; retrying ($create_attempt/$max_attempts)..."
    sleep 2
    create_attempt=$((create_attempt + 1))
done

mv "$TMP_DMG" "$DMG_PATH"

# ---------------------------------------------------------------------------
# 5. Optional Developer ID DMG signature & Apple notarization
# ---------------------------------------------------------------------------

NOTARIZATION_SUMMARY="skipped (ad-hoc / open-source mode)"

if [[ "$CODESIGN_IDENTITY" != "-" ]]; then
    log "Signing disk image with \"$CODESIGN_IDENTITY\""
    codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH" || fail "disk image signature verification failed"
    NOTARIZATION_SUMMARY="skipped (Developer ID signed, notarization not requested)"
fi

if [[ "$NOTARIZE_MODE" == "profile" ]]; then
    log "Submitting $DMG_NAME to Apple Notary Service (profile: $NOTARY_PROFILE)"
    notary_args=(submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait)
    if [[ -n "$APPLE_TEAM_ID" ]]; then
        notary_args+=(--team-id "$APPLE_TEAM_ID")
    fi
    xcrun notarytool "${notary_args[@]}"
    log "Stapling and validating notarization ticket"
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    NOTARIZATION_SUMMARY="notarized & stapled (profile: $NOTARY_PROFILE)"
elif [[ "$NOTARIZE_MODE" == "apple_id" ]]; then
    log "Submitting $DMG_NAME to Apple Notary Service (Apple ID: $APPLE_ID, Team: $APPLE_TEAM_ID)"
    xcrun notarytool submit "$DMG_PATH" \
        --apple-id "$APPLE_ID" \
        --password "$APPLE_APP_PASSWORD" \
        --team-id "$APPLE_TEAM_ID" \
        --wait
    log "Stapling and validating notarization ticket"
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    NOTARIZATION_SUMMARY="notarized & stapled (Team ID: $APPLE_TEAM_ID)"
fi

# ---------------------------------------------------------------------------
# 6. Verify disk image structure & embedded app bundle
# ---------------------------------------------------------------------------

log "Verifying $DMG_NAME integrity and mounted layout"
hdiutil verify -quiet "$DMG_PATH" || fail "hdiutil verify failed for $DMG_PATH"

mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_PATH" -mountpoint "$MOUNT_DIR" -nobrowse -readonly -noverify -quiet
[[ -d "$MOUNT_DIR/$APP_NAME.app" ]] || fail "$APP_NAME.app missing inside mounted DMG"
[[ -L "$MOUNT_DIR/Applications" ]] || fail "Applications symlink missing inside mounted DMG"
codesign --verify --strict "$MOUNT_DIR/$APP_NAME.app" || fail "mounted $APP_NAME.app failed code signature verification"
hdiutil detach "$MOUNT_DIR" -quiet
rmdir "$MOUNT_DIR"

# ---------------------------------------------------------------------------
# 7. Compute SHA-256 checksum & render Homebrew Cask
# ---------------------------------------------------------------------------

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
(
    cd "$OUTPUT_DIR" || exit 1
    shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$SHA_PATH")"
)

resolve_repo_slug() {
    if [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
        printf '%s' "$GITHUB_REPOSITORY"
        return
    fi
    if command -v git >/dev/null 2>&1; then
        local remote_url
        remote_url="$(git config --get remote.origin.url 2>/dev/null || true)"
        if [[ "$remote_url" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
            printf '%s' "${BASH_REMATCH[1]}"
            return
        fi
    fi
    printf '%s' "YOUR_GITHUB_USERNAME/OrbitHub"
}

CASK_OUTPUT_NOTE="not rendered"
if [[ "$RENDER_CASK" == "1" && -f "$CASK_TEMPLATE" ]]; then
    REPO_SLUG="$(resolve_repo_slug)"
    REPO_OWNER="${REPO_SLUG%/*}"
    sed \
        -e "s|version \"[^\"]*\"|version \"$SHORT_VERSION\"|" \
        -e "s|sha256 :no_check|sha256 \"$SHA256\"|" \
        -e "s|YOUR_GITHUB_USERNAME/OrbitHub|$REPO_SLUG|g" \
        -e "s|YOUR_GITHUB_USERNAME/orbithub|$REPO_OWNER/orbithub|g" \
        -e "s|/OrbitHub\\.dmg\"|/$DMG_NAME\"|" \
        "$CASK_TEMPLATE" > "$RENDERED_CASK_PATH"
    CASK_OUTPUT_NOTE="$RENDERED_CASK_PATH"
fi

# ---------------------------------------------------------------------------
# 8. Summary
# ---------------------------------------------------------------------------

DMG_SIZE_HUMAN="$(du -h "$DMG_PATH" | awk '{print $1}')"

log "Packaged $DMG_PATH"
printf '    Version:        %s (%s)\n' "$SHORT_VERSION" "$BUNDLE_VERSION"
printf '    Configuration:  %s\n' "$CONFIGURATION"
printf '    Architectures:  %s\n' "$ARCHITECTURES"
printf '    DMG Size:       %s\n' "$DMG_SIZE_HUMAN"
printf '    Signature:      %s\n' "$([[ "$CODESIGN_IDENTITY" == "-" ]] && echo "ad-hoc" || echo "$CODESIGN_IDENTITY")"
printf '    Notarization:   %s\n' "$NOTARIZATION_SUMMARY"
printf '    SHA-256:        %s\n' "$SHA256"
printf '    Checksum File:  %s\n' "$SHA_PATH"
printf '    Rendered Cask:  %s\n' "$CASK_OUTPUT_NOTE"
