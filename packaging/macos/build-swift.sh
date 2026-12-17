#!/bin/bash
# Build Pakon (macOS 14+) from the native Swift rewrite: one native binary
# (PakonApp + PakonCore + PakonImage + PakonScan + PakonUSB + PakonProto + PakonSidecar)
# linking only Apple system frameworks (no Rust, no Python, no libusb, no third-party deps).
#
#   packaging/macos/build-swift.sh [VERSION]
#
# Output: dist/macos/Pakon.app

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
VERSION="${1:-0.1.0}"
DEPLOY="14.0"
export MACOSX_DEPLOYMENT_TARGET="$DEPLOY"

CACHE="$HERE/.cache"
OUT="$REPO/dist/macos"
APP="$OUT/Pakon.app"
RES="$APP/Contents/Resources"

step() { printf '\n==> %s\n' "$*"; }

[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}(-beta\.[0-9]+)?$ ]] \
    || { echo "version must look like 1.2, 1.2.3 or 1.2.3-beta.1, got '$VERSION'" >&2; exit 1; }

IDENTITY="${PAKON_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1 || true)}"

mkdir -p "$CACHE" "$OUT"
rm -rf "$APP"

# --- Icon (use Pillow script if available, else built-in sips + iconutil) -----
if [ ! -f "$CACHE/AppIcon.icns" ] || [ "$REPO/brand/logo.png" -nt "$CACHE/AppIcon.icns" ]; then
    step "icon"
    PY=""
    for p in "${PAKON_PYTHON:-}" "$REPO/.venv/bin/python" python3; do
        if [ -n "$p" ] && "$p" -c 'import PIL' 2>/dev/null; then
            PY="$p"
            break
        fi
    done
    rm -rf "$CACHE/AppIcon.iconset"
    if [ -n "$PY" ]; then
        "$PY" -B "$HERE/make_icon.py" "$CACHE/AppIcon.iconset"
    else
        mkdir -p "$CACHE/AppIcon.iconset"
        for sz in 16 32 128 256 512; do
            sips -z "$sz" "$sz" "$REPO/brand/logo.png" --out "$CACHE/AppIcon.iconset/icon_${sz}x${sz}.png" >/dev/null
            sz2=$((sz * 2))
            sips -z "$sz2" "$sz2" "$REPO/brand/logo.png" --out "$CACHE/AppIcon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
        done
    fi
    iconutil -c icns "$CACHE/AppIcon.iconset" -o "$CACHE/AppIcon.icns"
fi

# --- Build native Swift release binary ---------------------------------------
step "swift build -c release"
(cd "$REPO" && swift build -c release)
BIN_DIR="$(cd "$REPO" && swift build -c release --show-bin-path)"
BIN_EXE="$BIN_DIR/Pakon"
[ -x "$BIN_EXE" ] || { echo "missing release executable at $BIN_EXE" >&2; exit 1; }

# --- Assemble .app bundle -----------------------------------------------------
step "bundle Pakon.app"
mkdir -p "$APP/Contents/MacOS" "$RES/resources/f135plus" "$RES/firmware"
cp "$BIN_EXE" "$APP/Contents/MacOS/Pakon"

# Copy SwiftPM resource bundle for PakonImage if emitted
if [ -d "$BIN_DIR/OpenPakon_PakonImage.bundle" ]; then
    cp -R "$BIN_DIR/OpenPakon_PakonImage.bundle" "$RES/"
fi

# Copy runtime data trees expected by AppPaths.discoverResourceRoot
cp "$REPO"/resources/*.pakscan "$REPO"/resources/*.pakfw "$RES/resources/"
cp "$REPO"/resources/f135plus/*.pakscan "$RES/resources/f135plus/"
cp "$REPO"/firmware/*.hex "$REPO/firmware/README.md" "$RES/firmware/" 2>/dev/null || true
cp -R "$REPO/profiles" "$REPO/oem" "$RES/"
cp "$REPO/LICENSE" "$REPO/NOTICE" "$RES/"
cp "$CACHE/AppIcon.icns" "$RES/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pakon</string>
    <key>CFBundleDisplayName</key><string>Pakon</string>
    <key>CFBundleIdentifier</key><string>com.pakon.scanner</string>
    <key>CFBundleExecutable</key><string>Pakon</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$DEPLOY</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>AGPL-3.0-or-later. Not affiliated with Kodak or Pakon.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"

# --- Codesign & Verify --------------------------------------------------------
step "codesign"
if [ -n "$IDENTITY" ]; then
    codesign --force --deep --options runtime --timestamp --entitlements "$HERE/entitlements.plist" --sign "$IDENTITY" "$APP"
    echo "signed with identity: $IDENTITY"
else
    codesign --force --deep --options runtime --entitlements "$HERE/entitlements.plist" --sign - "$APP"
    echo "signed ad hoc (local Mac)"
fi

step "verify bundle"
codesign --verify --deep --strict "$APP"

NON_SYS="$(otool -L "$APP/Contents/MacOS/Pakon" | tail -n +2 | awk '{print $1}' | grep -v -E '^(/System/Library/|/usr/lib/|@rpath/)' || true)"
otool -L "$APP/Contents/MacOS/Pakon"
if [ -n "$NON_SYS" ]; then
    echo "ERROR: non-system libraries linked:" >&2
    echo "$NON_SYS" >&2
    exit 1
fi

printf '\n==> Built %s cleanly\n' "$APP"
