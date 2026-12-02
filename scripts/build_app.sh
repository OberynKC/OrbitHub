#!/usr/bin/env bash
# OrbitHub — compile with Swift Package Manager and assemble a signed OrbitHub.app.
# Licensed under GNU General Public License v3.0 or later (GPL-3.0-or-later).
#
# Usage:
#   ./scripts/build_app.sh                         # release build for this Mac's architecture, ad-hoc signed
#   UNIVERSAL=1 ./scripts/build_app.sh             # arm64 + x86_64 universal binary
#   CONFIGURATION=debug ./scripts/build_app.sh     # debug build
#   CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build_app.sh
#   VERSION=0.2.0 BUILD_NUMBER=42 ./scripts/build_app.sh   # override the versions from Config/Info.plist
#
# Environment variables:
#   CONFIGURATION      debug | release (default: release)
#   UNIVERSAL          1 builds arm64 and x86_64 and merges them with lipo (default: 0, native architecture only)
#   CODESIGN_IDENTITY  "-" for ad-hoc signing (default when APPLE_TEAM_ID is unset) or a Developer ID Application identity
#   APPLE_TEAM_ID      optional Apple Developer Team ID; selects matching Developer ID Application identity when CODESIGN_IDENTITY is unset
#   OUTPUT_DIR         destination folder for OrbitHub.app (default: ./build)
#   VERSION            CFBundleShortVersionString override
#   BUILD_NUMBER       CFBundleVersion override
#
# Output: $OUTPUT_DIR/OrbitHub.app, with Info.plist, the localized resource bundle, a generated AppIcon.icns,
# and a code signature using Config/OrbitHub.entitlements. Requires only the macOS Command Line Tools.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="OrbitHub"
CONFIGURATION="${CONFIGURATION:-release}"
UNIVERSAL="${UNIVERSAL:-0}"
APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/build}"
APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"
INFO_PLIST="$ROOT_DIR/Config/Info.plist"
ENTITLEMENTS="$ROOT_DIR/Config/OrbitHub.entitlements"
LOCALIZATION_DIR="$ROOT_DIR/Sources/$APP_NAME/Resources"
RESOURCE_BUNDLE_NAME="${APP_NAME}_${APP_NAME}.bundle"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/orbithub-build.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

require_tool() {
    command -v "$1" >/dev/null 2>&1 || fail "required tool not found: $1 (install the Command Line Tools with: xcode-select --install)"
}

for tool in swift xcrun codesign iconutil lipo plutil ditto xattr; do
    require_tool "$tool"
done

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

case "$CONFIGURATION" in
    debug|release) ;;
    *) fail "CONFIGURATION must be 'debug' or 'release' (got '$CONFIGURATION')" ;;
esac

[[ -f "$INFO_PLIST" ]] || fail "missing $INFO_PLIST"
[[ -f "$ENTITLEMENTS" ]] || fail "missing $ENTITLEMENTS"
plutil -lint "$INFO_PLIST" >/dev/null || fail "Config/Info.plist is not a valid property list"

# ---------------------------------------------------------------------------
# 1. Compile
# ---------------------------------------------------------------------------

# Builds the executable and prints the directory that contains it (last line of output).
build_binary() {
    local arch="${1:-}"
    local -a arch_args=()
    if [[ -n "$arch" ]]; then
        arch_args=(--arch "$arch")
    fi
    log "Compiling $APP_NAME ($CONFIGURATION${arch:+, $arch})" >&2
    # `${array[@]+...}` keeps an empty array safe under `set -u` in the macOS system bash (3.2).
    swift build -c "$CONFIGURATION" --product "$APP_NAME" ${arch_args[@]+"${arch_args[@]}"} >&2
    swift build -c "$CONFIGURATION" --show-bin-path ${arch_args[@]+"${arch_args[@]}"}
}

if [[ "$UNIVERSAL" == "1" ]]; then
    ARM_BIN_DIR="$(build_binary arm64 | tail -n 1)"
    [[ -x "$ARM_BIN_DIR/$APP_NAME" ]] || fail "arm64 binary not found in $ARM_BIN_DIR"
    cp "$ARM_BIN_DIR/$APP_NAME" "$WORK_DIR/$APP_NAME-arm64"

    X86_BIN_DIR="$(build_binary x86_64 | tail -n 1)"
    [[ -x "$X86_BIN_DIR/$APP_NAME" ]] || fail "x86_64 binary not found in $X86_BIN_DIR"
    cp "$X86_BIN_DIR/$APP_NAME" "$WORK_DIR/$APP_NAME-x86_64"

    log "Merging arm64 and x86_64 binaries"
    lipo -create "$WORK_DIR/$APP_NAME-arm64" "$WORK_DIR/$APP_NAME-x86_64" -output "$WORK_DIR/$APP_NAME"
    RESOURCE_SOURCE_DIR="$X86_BIN_DIR"
else
    BIN_DIR="$(build_binary | tail -n 1)"
    [[ -x "$BIN_DIR/$APP_NAME" ]] || fail "binary not found in $BIN_DIR"
    cp "$BIN_DIR/$APP_NAME" "$WORK_DIR/$APP_NAME"
    RESOURCE_SOURCE_DIR="$BIN_DIR"
fi

[[ -d "$RESOURCE_SOURCE_DIR/$RESOURCE_BUNDLE_NAME" ]] || fail "resource bundle $RESOURCE_BUNDLE_NAME not found in $RESOURCE_SOURCE_DIR"

# ---------------------------------------------------------------------------
# 2. Generate AppIcon.icns from original vector drawing code
# ---------------------------------------------------------------------------

log "Generating AppIcon.icns"
cat > "$WORK_DIR/make_icon.swift" <<'SWIFT'
// OrbitHub app icon: a deep-blue plate with a fan of eight rounded sector cards around a glowing hub.
// Drawn with CoreGraphics only; writes every size of a macOS .iconset into the folder given as argument 1.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

/// Annular sector with rounded corners: the slice is shrunk by `corner`, then filled and stroked with a
/// round join of width `2 * corner` inside a transparency layer so the overlap does not double the alpha.
func drawRoundedSector(
    in ctx: CGContext,
    center: CGPoint,
    innerRadius: CGFloat,
    outerRadius: CGFloat,
    midAngle: CGFloat,
    span: CGFloat,
    corner: CGFloat,
    fill: CGColor,
    alpha: CGFloat
) {
    let inner = innerRadius + corner
    let outer = outerRadius - corner
    let half = span / 2
    let outerInset = corner / outer
    let innerInset = corner / inner

    let path = CGMutablePath()
    path.addArc(center: center, radius: outer, startAngle: midAngle - half + outerInset, endAngle: midAngle + half - outerInset, clockwise: false)
    path.addArc(center: center, radius: inner, startAngle: midAngle + half - innerInset, endAngle: midAngle - half + innerInset, clockwise: true)
    path.closeSubpath()

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(path)
    ctx.setFillColor(fill)
    ctx.fillPath()
    ctx.addPath(path)
    ctx.setStrokeColor(fill)
    ctx.setLineWidth(corner * 2)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

/// Draws the icon on a 1024 × 1024 design grid (y up), scaled to `pixels`.
func drawIcon(in ctx: CGContext, pixels: CGFloat) {
    ctx.scaleBy(x: pixels / 1024, y: pixels / 1024)
    let center = CGPoint(x: 512, y: 512)

    // Plate with a soft drop shadow, following the 824-point macOS icon grid.
    let plateRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let plate = CGPath(roundedRect: plateRect, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0, 0, 0, 0.32))
    ctx.addPath(plate)
    ctx.setFillColor(color(0.07, 0.09, 0.24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(plate)
    ctx.clip()

    let background = CGGradient(
        colorsSpace: sRGB,
        colors: [color(0.24, 0.36, 0.86), color(0.12, 0.16, 0.45), color(0.05, 0.07, 0.20)] as CFArray,
        locations: [0, 0.55, 1]
    )!
    ctx.drawRadialGradient(
        background,
        startCenter: CGPoint(x: 512, y: 640),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 512),
        endRadius: 640,
        options: [.drawsAfterEndLocation]
    )

    // Orbit line with a small satellite.
    ctx.setStrokeColor(color(1, 1, 1, 0.16))
    ctx.setLineWidth(6)
    ctx.addEllipse(in: CGRect(x: center.x - 392, y: center.y - 392, width: 784, height: 784))
    ctx.strokePath()
    let satelliteAngle = CGFloat.pi * 0.25
    let satellite = CGPoint(x: center.x + 392 * cos(satelliteAngle), y: center.y + 392 * sin(satelliteAngle))
    ctx.setFillColor(color(1, 1, 1, 0.55))
    ctx.fillEllipse(in: CGRect(x: satellite.x - 16, y: satellite.y - 16, width: 32, height: 32))

    // Eight sector cards; card 1 sits at 12 o'clock in gold, the rest fade clockwise.
    let cardCount = 8
    let step = 2 * CGFloat.pi / CGFloat(cardCount)
    for index in 0..<cardCount {
        let midAngle = CGFloat.pi / 2 - CGFloat(index) * step
        let isLead = index == 0
        drawRoundedSector(
            in: ctx,
            center: center,
            innerRadius: 168,
            outerRadius: 334,
            midAngle: midAngle,
            span: step * 0.82,
            corner: 22,
            fill: isLead ? color(1.0, 0.78, 0.34) : color(1, 1, 1),
            alpha: isLead ? 1 : max(0.20, 0.80 - CGFloat(index) * 0.085)
        )
    }

    // Glowing hub.
    let hub = CGGradient(
        colorsSpace: sRGB,
        colors: [color(1, 1, 1), color(0.78, 0.86, 1.0), color(0.55, 0.68, 1.0, 0)] as CFArray,
        locations: [0, 0.55, 1]
    )!
    ctx.drawRadialGradient(hub, startCenter: center, startRadius: 0, endCenter: center, endRadius: 96, options: [])
    ctx.setFillColor(color(1, 1, 1))
    ctx.fillEllipse(in: CGRect(x: center.x - 44, y: center.y - 44, width: 88, height: 88))

    // Gentle top sheen.
    let sheen = CGGradient(
        colorsSpace: sRGB,
        colors: [color(1, 1, 1, 0.14), color(1, 1, 1, 0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()
}

let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

for entry in entries {
    guard let ctx = CGContext(
        data: nil,
        width: entry.pixels,
        height: entry.pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("could not create a \(entry.pixels)px bitmap context")
    }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    drawIcon(in: ctx, pixels: CGFloat(entry.pixels))

    guard let image = ctx.makeImage() else { fatalError("could not render \(entry.name)") }
    let url = outputDirectory.appendingPathComponent("\(entry.name).png")
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("could not create \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(url.path)") }
}
SWIFT

ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
xcrun swiftc -O "$WORK_DIR/make_icon.swift" -o "$WORK_DIR/make_icon"
"$WORK_DIR/make_icon" "$ICONSET_DIR"
iconutil --convert icns --output "$WORK_DIR/AppIcon.icns" "$ICONSET_DIR"

# ---------------------------------------------------------------------------
# 3. Assemble the bundle
# ---------------------------------------------------------------------------

log "Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP_BUNDLE/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
    plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
fi
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

install -m 755 "$WORK_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$WORK_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# SwiftPM resource bundle (looked up by L10n from Contents/Resources). Keeping it out of the bundle root
# keeps the code signature valid.
ditto "$RESOURCE_SOURCE_DIR/$RESOURCE_BUNDLE_NAME" "$APP_BUNDLE/Contents/Resources/$RESOURCE_BUNDLE_NAME"

# Top-level .lproj folders let AppKit present system panels and menus in the same languages as the app.
for lproj in "$LOCALIZATION_DIR"/*.lproj; do
    ditto "$lproj" "$APP_BUNDLE/Contents/Resources/$(basename "$lproj")"
done

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null || fail "assembled Info.plist is invalid"

# ---------------------------------------------------------------------------
# 4. Sign
# ---------------------------------------------------------------------------

# Finder metadata and quarantine attributes would make codesign reject the bundle.
xattr -cr "$APP_BUNDLE"

if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    log "Signing ad-hoc"
    codesign --force --sign - --entitlements "$ENTITLEMENTS" --timestamp=none "$APP_BUNDLE"
else
    log "Signing with \"$CODESIGN_IDENTITY\" (hardened runtime)"
    codesign --force --sign "$CODESIGN_IDENTITY" --entitlements "$ENTITLEMENTS" --options runtime --timestamp "$APP_BUNDLE"
fi

codesign --verify --strict --verbose=2 "$APP_BUNDLE" || fail "code signature verification failed"

# ---------------------------------------------------------------------------
# 5. Summary
# ---------------------------------------------------------------------------

SHORT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP_BUNDLE/Contents/Info.plist")"
BUNDLE_VERSION="$(plutil -extract CFBundleVersion raw "$APP_BUNDLE/Contents/Info.plist")"
ARCHITECTURES="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"

log "Built $APP_BUNDLE"
printf '    Version:        %s (%s)\n' "$SHORT_VERSION" "$BUNDLE_VERSION"
printf '    Configuration:  %s\n' "$CONFIGURATION"
printf '    Architectures:  %s\n' "$ARCHITECTURES"
printf '    Signature:      %s\n' "$([[ "$CODESIGN_IDENTITY" == "-" ]] && echo "ad-hoc" || echo "$CODESIGN_IDENTITY")"
printf '    Run with:       open "%s"\n' "$APP_BUNDLE"
