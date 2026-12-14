#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="iDigiPlayer"
REPO_SLUG="Moltas-su/iDigiPlayer"
SCHEME="iDigiPlayer"
PROJECT="iDigiPlayer.xcodeproj"
INFO_PLIST="Resources/Info.plist"
APPCAST_FILE="$ROOT_DIR/appcast.xml"
BUILD_ROOT="$ROOT_DIR/build/release"
DERIVED_DATA="$BUILD_ROOT/DerivedData.noindex"
STAGING_DIR="$BUILD_ROOT/dmg-staging.noindex"
SPARKLE_TOOLS_VERSION="2.11.0"
SPARKLE_TOOLS_DIR="$ROOT_DIR/build/tools.noindex/sparkle"

usage() {
    cat <<'EOF'
Usage: scripts/release.sh <version> [options]

Builds a Universal (arm64 + x86_64) Release iDigiPlayer.app with embedded
Sparkle 2 auto-updater, packages it into a drag-and-drop macOS .dmg, signs
the update for Sparkle, updates appcast.xml, tags the commit, and publishes
a GitHub Release.

Options:
  --build <number>       Set CFBundleVersion explicitly (default: auto-increment on version change)
  --skip-tests           Skip running `swift test`
  --bump-only            Only update version in Resources/Info.plist and exit
  --dmg-only             Build .app, .dmg, and appcast.xml locally without git/GitHub publish
  --notes <text>         Inline release notes for GitHub Release and appcast
  --notes-file <path>    File containing release notes for GitHub Release and appcast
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

for cmd in xcodebuild create-dmg hdiutil codesign lipo git python3; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: Required tool '$cmd' not found." >&2
        exit 1
    fi
done

if ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
    if [[ "$DMG_ONLY" -eq 0 || ! -x "$SPARKLE_TOOLS_DIR/bin/sign_update" ]]; then
        echo "Error: Authenticated GitHub CLI ('gh') is required." >&2
        exit 1
    fi
fi

ensure_sparkle_tools() {
    local sign_bin="$SPARKLE_TOOLS_DIR/bin/sign_update"
    if [[ -x "$sign_bin" ]]; then
        return 0
    fi
    echo "==> Downloading Sparkle $SPARKLE_TOOLS_VERSION CLI tools..."
    mkdir -p "$SPARKLE_TOOLS_DIR"
    gh release download "$SPARKLE_TOOLS_VERSION" \
        -R sparkle-project/Sparkle \
        -p "Sparkle-${SPARKLE_TOOLS_VERSION}.tar.xz" \
        -D "$SPARKLE_TOOLS_DIR" \
        --clobber
    tar -xf "$SPARKLE_TOOLS_DIR/Sparkle-${SPARKLE_TOOLS_VERSION}.tar.xz" -C "$SPARKLE_TOOLS_DIR"
    if [[ ! -x "$sign_bin" ]]; then
        echo "Error: sign_update not found in $SPARKLE_TOOLS_DIR/bin" >&2
        exit 1
    fi
}

ensure_sparkle_tools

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
MIN_SYS_VER="$("$PLIST_BUDDY" -c "Print :LSMinimumSystemVersion" "$APP_PATH/Contents/Info.plist")"
echo "==> Built $APP_NAME.app version $BUILT_VERSION ($BUILT_BUILD), macOS >= $MIN_SYS_VER"

MAIN_ARCHS="$(lipo -archs "$APP_PATH/Contents/MacOS/$APP_NAME")"
echo "==> Main binary architectures: $MAIN_ARCHS"

HELPER_PATH="$APP_PATH/Contents/Helpers/iDigiOpticalHelper"
if [[ ! -x "$HELPER_PATH" ]]; then
    echo "Error: Missing bundled helper at $HELPER_PATH" >&2
    exit 1
fi
HELPER_ARCHS="$(lipo -archs "$HELPER_PATH")"
echo "==> Optical helper architectures: $HELPER_ARCHS"

SPARKLE_FW="$APP_PATH/Contents/Frameworks/Sparkle.framework"
if [[ ! -d "$SPARKLE_FW" ]]; then
    echo "Error: Sparkle.framework was not embedded at $SPARKLE_FW" >&2
    exit 1
fi
echo "==> Embedded Sparkle.framework verified."

echo "==> Verifying code signature..."
codesign --verify --deep --strict "$APP_PATH"

DMG_NAME="$APP_NAME-$VERSION.dmg"
DMG_PATH="$BUILD_ROOT/$DMG_NAME"
rm -f "$DMG_PATH"

# Generate a clean 600x400 DMG background using CoreGraphics via Swift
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

let bgGradient = NSGradient(
    colors: [
        NSColor(srgbRed: 0.16, green: 0.175, blue: 0.20, alpha: 1.0),
        NSColor(srgbRed: 0.09, green: 0.10, blue: 0.115, alpha: 1.0)
    ]
)!
bgGradient.draw(in: bounds, relativeCenterPosition: NSPoint(x: 0.0, y: 0.15))

NSColor(white: 1.0, alpha: 0.018).setStroke()
for y in stride(from: 0.0, to: Double(height), by: 2.0) {
    let line = NSBezierPath()
    line.lineWidth = 1.0
    line.move(to: NSPoint(x: 0, y: y))
    line.line(to: NSPoint(x: Double(width), y: y))
    line.stroke()
}

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
    .foregroundColor: NSColor(white: 0.94, alpha: 0.95)
]
let title = "iDigiPlayer"
let titleSize = title.size(withAttributes: titleAttrs)
title.draw(at: NSPoint(x: (Double(width) - titleSize.width) / 2.0, y: Double(height) - 56), withAttributes: titleAttrs)

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(white: 0.72, alpha: 0.9)
]
let subtitle = "Drag iDigiPlayer into Applications to install"
let subSize = subtitle.size(withAttributes: subAttrs)
subtitle.draw(at: NSPoint(x: (Double(width) - subSize.width) / 2.0, y: 42), withAttributes: subAttrs)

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
DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
DMG_BYTES="$(stat -f%z "$DMG_PATH")"
echo "SHA-256: $DMG_SHA256 ($DMG_BYTES bytes)"

# Remove intermediate .app bundles so only the .dmg remains
rm -rf "$DERIVED_DATA" "$STAGING_DIR" "$BG_IMAGE"

echo "==> Signing $DMG_NAME for Sparkle EdDSA..."
SIGN_BIN="$SPARKLE_TOOLS_DIR/bin/sign_update"
ED_SIG="$("$SIGN_BIN" -p "$DMG_PATH")"
"$SIGN_BIN" --verify "$DMG_PATH" "$ED_SIG"
echo "==> Verified Sparkle EdDSA signature: $ED_SIG"

TAG="v$VERSION"
DOWNLOAD_URL="https://github.com/${REPO_SLUG}/releases/download/${TAG}/${DMG_NAME}"
RELEASE_LINK="https://github.com/${REPO_SLUG}/releases/tag/${TAG}"
PUB_DATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"

NOTES_CONTENT=""
if [[ -n "$NOTES_FILE" && -f "$NOTES_FILE" ]]; then
    NOTES_CONTENT="$(cat "$NOTES_FILE")"
elif [[ -n "$NOTES" ]]; then
    NOTES_CONTENT="$NOTES"
fi

echo "==> Updating $APPCAST_FILE..."
python3 - "$APPCAST_FILE" "$VERSION" "$BUILT_BUILD" "$MIN_SYS_VER" "$DOWNLOAD_URL" "$RELEASE_LINK" "$PUB_DATE" "$DMG_BYTES" "$ED_SIG" "$NOTES_CONTENT" <<'PY'
import email.utils
import html
import os
import sys
import xml.etree.ElementTree as ET

(
    appcast_path,
    short_version,
    build_version,
    min_system,
    download_url,
    release_link,
    pub_date,
    byte_length,
    ed_signature,
    notes_text,
) = sys.argv[1:11]

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"
ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)

def sparkle_tag(name: str) -> str:
    return f"{{{SPARKLE_NS}}}{name}"

if os.path.exists(appcast_path):
    tree = ET.parse(appcast_path)
    rss = tree.getroot()
    channel = rss.find("channel")
else:
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "iDigiPlayer Updates"
    ET.SubElement(channel, "description").text = "Updates for iDigiPlayer."
    ET.SubElement(channel, "language").text = "en"
    tree = ET.ElementTree(rss)

# Remove any existing item for the same build or shortVersionString
for existing in list(channel.findall("item")):
    v_el = existing.find(sparkle_tag("version"))
    sv_el = existing.find(sparkle_tag("shortVersionString"))
    if (v_el is not None and v_el.text == build_version) or (
        sv_el is not None and sv_el.text == short_version
    ):
        channel.remove(existing)

item = ET.Element("item")
ET.SubElement(item, "title").text = f"iDigiPlayer {short_version}"
ET.SubElement(item, "link").text = release_link
ET.SubElement(item, sparkle_tag("version")).text = build_version
ET.SubElement(item, sparkle_tag("shortVersionString")).text = short_version
ET.SubElement(item, sparkle_tag("minimumSystemVersion")).text = min_system
ET.SubElement(item, "pubDate").text = pub_date

if notes_text.strip():
    lines = [html.escape(line.strip()) for line in notes_text.strip().splitlines() if line.strip()]
    body_html = "<br/>".join(lines)
    desc_el = ET.SubElement(item, "description")
    desc_el.text = f"<p>{body_html}</p>"

ET.SubElement(
    item,
    "enclosure",
    {
        "url": download_url,
        "length": byte_length,
        "type": "application/octet-stream",
        sparkle_tag("edSignature"): ed_signature,
    },
)

# Insert new item right after channel metadata (title/description/language)
insert_idx = 0
for idx, child in enumerate(list(channel)):
    if child.tag in ("title", "description", "language", "link"):
        insert_idx = idx + 1
channel.insert(insert_idx, item)

ET.indent(tree, space="    ")
tree.write(appcast_path, encoding="utf-8", xml_declaration=True)
with open(appcast_path, "a", encoding="utf-8") as f:
    f.write("\n")
PY

if [[ "$DMG_ONLY" -eq 1 ]]; then
    echo "==> Done (--dmg-only). DMG: $DMG_PATH | Appcast: $APPCAST_FILE"
    exit 0
fi

if git rev-parse "$TAG" >/dev/null 2>&1; then
    echo "Error: Git tag '$TAG' already exists locally." >&2
    exit 1
fi

if ! git diff --quiet || ! git diff --cached --quiet || [[ -n "$(git status --porcelain)" ]]; then
    echo "==> Committing release changes for $TAG..."
    git add -A
    git commit -m "Release $TAG"
fi

if ! git remote get-url origin >/dev/null 2>&1; then
    echo "Error: No git 'origin' remote configured." >&2
    exit 1
fi

echo "==> Tagging $TAG and pushing to origin..."
git tag -a "$TAG" -m "iDigiPlayer $VERSION"
git push -u origin main
git push origin "$TAG"

echo "==> Publishing GitHub Release $TAG..."
RELEASE_ARGS=(
    "$TAG"
    "$DMG_PATH"
    "$APPCAST_FILE"
    --title "iDigiPlayer $VERSION"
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
