#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="iDigiPlayer"
SCHEME="iDigiPlayer"
PROJECT="iDigiPlayer.xcodeproj"
INFO_PLIST="Resources/Info.plist"
BUILD_ROOT="$ROOT_DIR/build/release"
DERIVED_DATA="$BUILD_ROOT/DerivedData"
STAGING_DIR="$BUILD_ROOT/dmg-staging"

usage() {
    cat <<'EOF'
Usage: scripts/release.sh <version> [options]

Builds a Universal (arm64 + x86_64) Release iDigiPlayer.app, packages it into
a drag-and-drop macOS .dmg, tags the commit, and publishes a GitHub Release.

Options:
  --build <number>       Set CFBundleVersion explicitly (default: auto-increment on version change)
  --skip-tests           Skip running `swift test`
  --bump-only            Only update version in Resources/Info.plist and exit
  --dmg-only             Build .app and .dmg locally without git commit/tag or GitHub release
  --notes <text>         Inline release notes for GitHub Release
  --notes-file <path>    File containing release notes for GitHub Release
  --draft                Create GitHub release as a draft
  --prerelease           Mark GitHub release as a prerelease
  -h, --help             Show this help
EOF
}

if [[ $# -lt 1 ]]; then
    usage
    exit 1
fi

if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    usage
    exit 0
fi

VERSION="$1"
shift

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+([.-][A-Za-z0-9.]+)?$ ]]; then
    echo "Error: Invalid version '$VERSION' (expected e.g. 1.0, 1.0.1, 1.2.0)" >&2
    exit 1
fi

EXPLICIT_BUILD=""
SKIP_TESTS=0
BUMP_ONLY=0
DMG_ONLY=0
NOTES=""
NOTES_FILE=""
DRAFT_FLAG=""
PRERELEASE_FLAG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build)
            EXPLICIT_BUILD="${2:-}"
            shift 2
            ;;
        --skip-tests)
            SKIP_TESTS=1
            shift
            ;;
        --bump-only)
            BUMP_ONLY=1
            shift
            ;;
        --dmg-only)
            DMG_ONLY=1
            shift
            ;;
        --notes)
            NOTES="${2:-}"
            shift 2
            ;;
        --notes-file)
            NOTES_FILE="${2:-}"
            shift 2
            ;;
        --draft)
            DRAFT_FLAG="--draft"
            shift
            ;;
        --prerelease)
            PRERELEASE_FLAG="--prerelease"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            exit 1
            ;;
    esac
done

PLIST_BUDDY="/usr/libexec/PlistBuddy"
CURRENT_VERSION="$("$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$INFO_PLIST")"
CURRENT_BUILD="$("$PLIST_BUDDY" -c "Print :CFBundleVersion" "$INFO_PLIST")"

if [[ -n "$EXPLICIT_BUILD" ]]; then
    NEW_BUILD="$EXPLICIT_BUILD"
elif [[ "$CURRENT_VERSION" != "$VERSION" ]]; then
    if [[ "$CURRENT_BUILD" =~ ^[0-9]+$ ]]; then
        NEW_BUILD=$((CURRENT_BUILD + 1))
    else
        NEW_BUILD="1"
    fi
else
    NEW_BUILD="$CURRENT_BUILD"
fi

echo "==> Version: $CURRENT_VERSION ($CURRENT_BUILD) -> $VERSION ($NEW_BUILD)"
"$PLIST_BUDDY" -c "Set :CFBundleShortVersionString $VERSION" "$INFO_PLIST"
"$PLIST_BUDDY" -c "Set :CFBundleVersion $NEW_BUILD" "$INFO_PLIST"

if [[ "$BUMP_ONLY" -eq 1 ]]; then
    echo "==> Updated $INFO_PLIST only (--bump-only)."
    exit 0
fi

for cmd in xcodebuild create-dmg hdiutil codesign lipo git; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: Required tool '$cmd' not found." >&2
        exit 1
    fi
done

if [[ "$DMG_ONLY" -eq 0 ]]; then
    if ! command -v gh >/dev/null 2>&1; then
        echo "Error: GitHub CLI 'gh' not found." >&2
        exit 1
    fi
    if ! gh auth status >/dev/null 2>&1; then
        echo "Error: 'gh' is not authenticated. Run 'gh auth login' first." >&2
        exit 1
    fi
fi

if [[ "$SKIP_TESTS" -eq 0 ]]; then
    echo "==> Running swift test..."
    swift test
fi

echo "==> Building Release Universal $APP_NAME.app..."
rm -rf "$DERIVED_DATA" "$STAGING_DIR"
mkdir -p "$BUILD_ROOT" "$STAGING_DIR"

xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    -destination "generic/platform=macOS" \
    clean build

APP_PATH="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Error: Expected built app at $APP_PATH" >&2
    exit 1
fi

BUILT_VERSION="$("$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")"
BUILT_BUILD="$("$PLIST_BUDDY" -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist")"
echo "==> Built $APP_NAME.app version $BUILT_VERSION ($BUILT_BUILD)"

MAIN_ARCHS="$(lipo -archs "$APP_PATH/Contents/MacOS/$APP_NAME")"
echo "==> Main binary architectures: $MAIN_ARCHS"

HELPER_PATH="$APP_PATH/Contents/Helpers/iDigiOpticalHelper"
if [[ ! -x "$HELPER_PATH" ]]; then
    echo "Error: Missing bundled helper at $HELPER_PATH" >&2
    exit 1
fi
HELPER_ARCHS="$(lipo -archs "$HELPER_PATH")"
echo "==> Optical helper architectures: $HELPER_ARCHS"

echo "==> Verifying code signature..."
codesign --verify --deep --strict "$APP_PATH"

DMG_NAME="$APP_NAME-$VERSION.dmg"
DMG_PATH="$BUILD_ROOT/$DMG_NAME"
rm -f "$DMG_PATH"

# Generate a clean 600x400 Retina-friendly DMG background using CoreGraphics via Swift
BG_IMAGE="$BUILD_ROOT/dmg-background.png"
swift - "$BG_IMAGE" <<'SWIFT'
import AppKit
import Foundation

let outPath = CommandLine.arguments[1]
let width = 600
let height = 400

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let bounds = NSRect(x: 0, y: 0, width: width, height: height)

// Brushed-slate / dark anodized aluminum radial backdrop
let bgGradient = NSGradient(
    colors: [
        NSColor(srgbRed: 0.16, green: 0.175, blue: 0.20, alpha: 1.0),
        NSColor(srgbRed: 0.09, green: 0.10, blue: 0.115, alpha: 1.0)
    ]
)!
bgGradient.draw(in: bounds, relativeCenterPosition: NSPoint(x: 0.0, y: 0.15))

// Subtle brushed horizontal lines
NSColor(white: 1.0, alpha: 0.018).setStroke()
for y in stride(from: 0.0, to: Double(height), by: 2.0) {
    let line = NSBezierPath()
    line.lineWidth = 1.0
    line.move(to: NSPoint(x: 0, y: y))
    line.line(to: NSPoint(x: Double(width), y: y))
    line.stroke()
}

// Header title
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
    .foregroundColor: NSColor(white: 0.94, alpha: 0.95)
]
let title = "iDigi Player"
let titleSize = title.size(withAttributes: titleAttrs)
title.draw(at: NSPoint(x: (Double(width) - titleSize.width) / 2.0, y: Double(height) - 56), withAttributes: titleAttrs)

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(white: 0.72, alpha: 0.9)
]
let subtitle = "Drag iDigiPlayer into Applications to install"
let subSize = subtitle.size(withAttributes: subAttrs)
subtitle.draw(at: NSPoint(x: (Double(width) - subSize.width) / 2.0, y: 42), withAttributes: subAttrs)

// Subtle directional arrow between app icon (x~165) and Applications (x~435)
let arrowColor = NSColor(srgbRed: 0.68, green: 0.74, blue: 0.70, alpha: 0.75)
arrowColor.setStroke()
let arrow = NSBezierPath()
arrow.lineWidth = 3.0
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
let cy = 205.0
arrow.move(to: NSPoint(x: 265, y: cy))
arrow.line(to: NSPoint(x: 335, y: cy))
arrow.move(to: NSPoint(x: 322, y: cy + 12))
arrow.line(to: NSPoint(x: 336, y: cy))
arrow.line(to: NSPoint(x: 322, y: cy - 12))
arrow.stroke()

NSGraphicsContext.restoreGraphicsState()

if let pngData = rep.representation(using: .png, properties: [:]) {
    try pngData.write(to: URL(fileURLWithPath: outPath))
}
SWIFT

cp -R "$APP_PATH" "$STAGING_DIR/$APP_NAME.app"

VOLICON_ARGS=()
APP_ICNS="$APP_PATH/Contents/Resources/AppIcon.icns"
if [[ -f "$APP_ICNS" ]]; then
    VOLICON_ARGS=(--volicon "$APP_ICNS")
fi

echo "==> Creating DMG at $DMG_PATH..."
create-dmg \
    --volname "$APP_NAME $VERSION" \
    "${VOLICON_ARGS[@]}" \
    --background "$BG_IMAGE" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 110 \
    --text-size 13 \
    --icon "$APP_NAME.app" 165 195 \
    --hide-extension "$APP_NAME.app" \
    --app-drop-link 435 195 \
    --no-internet-enable \
    --format UDZO \
    "$DMG_PATH" \
    "$STAGING_DIR"

echo "==> Verifying DMG checksum and image integrity..."
hdiutil verify "$DMG_PATH"
shasum -a 256 "$DMG_PATH"
ls -lh "$DMG_PATH"

if [[ "$DMG_ONLY" -eq 1 ]]; then
    echo "==> Done (--dmg-only). DMG available at: $DMG_PATH"
    exit 0
fi

TAG="v$VERSION"
if git rev-parse "$TAG" >/dev/null 2>&1; then
    echo "Error: Git tag '$TAG' already exists locally." >&2
    exit 1
fi

if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "==> Committing release prep changes for $TAG..."
    git add -A
    git commit -m "Release $TAG"
fi

if ! git remote get-url origin >/dev/null 2>&1; then
    echo "Error: No git 'origin' remote configured." >&2
    exit 1
fi

echo "==> Tagging $TAG and pushing to origin..."
git tag -a "$TAG" -m "iDigi Player $VERSION"
git push -u origin main
git push origin "$TAG"

echo "==> Publishing GitHub Release $TAG..."
RELEASE_ARGS=(
    "$TAG"
    "$DMG_PATH"
    --title "iDigi Player $VERSION"
)
if [[ -n "$DRAFT_FLAG" ]]; then
    RELEASE_ARGS+=("$DRAFT_FLAG")
fi
if [[ -n "$PRERELEASE_FLAG" ]]; then
    RELEASE_ARGS+=("$PRERELEASE_FLAG")
fi
if [[ -n "$NOTES_FILE" ]]; then
    RELEASE_ARGS+=(--notes-file "$NOTES_FILE")
elif [[ -n "$NOTES" ]]; then
    RELEASE_ARGS+=(--notes "$NOTES")
else
    RELEASE_ARGS+=(--generate-notes)
fi

gh release create "${RELEASE_ARGS[@]}"
echo "==> Released $TAG successfully!"
