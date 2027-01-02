#!/bin/bash
# Build Pakon (macOS 27+) from the native Swift rewrite: one native binary
# (PakonApp + PakonCore + PakonImage + PakonScan + PakonUSB + PakonProto + PakonSidecar)
# linking only Apple system frameworks (no Rust, no Python, no libusb, no third-party deps).
#
#   PAKON_BUILD_CONFIG=fast|debug|release packaging/macos/build.sh [VERSION]
#
# Output: dist/macos/Pakon.app (PAKON_BUILD_CONFIG defaults to release)

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
VERSION="${1:-0.1.0}"
BUILD_CONFIG="${PAKON_BUILD_CONFIG:-release}"
DEPLOY="27.0"
export MACOSX_DEPLOYMENT_TARGET="$DEPLOY"

CACHE="$HERE/.cache"
OUT="$REPO/dist/macos"
APP="$OUT/Pakon.app"
RES="$APP/Contents/Resources"

step() { printf '\n==> %s\n' "$*"; }

[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}(-beta\.[0-9]+)?$ ]] \
    || { echo "version must look like 1.2, 1.2.3 or 1.2.3-beta.1, got '$VERSION'" >&2; exit 1; }
BUNDLE_VERSION="${VERSION%%-*}"

IDENTITY=""
if [ -n "${PAKON_SIGN_IDENTITY:-}" ]; then
    IDENTITY="$PAKON_SIGN_IDENTITY"
elif [ "$BUILD_CONFIG" = "release" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1 || true)"
fi

mkdir -p "$CACHE" "$OUT"
if [ "$BUILD_CONFIG" = "release" ]; then
    rm -rf "$APP"
fi

# --- Icon (built-in macOS sips + iconutil) -----------------------------------
if [ ! -f "$CACHE/AppIcon.icns" ] || [ "$REPO/brand/logo.png" -nt "$CACHE/AppIcon.icns" ]; then
    step "icon"
    rm -rf "$CACHE/AppIcon.iconset"
    mkdir -p "$CACHE/AppIcon.iconset"
    for sz in 16 32 128 256 512; do
        sips -z "$sz" "$sz" "$REPO/brand/logo.png" --out "$CACHE/AppIcon.iconset/icon_${sz}x${sz}.png" >/dev/null
        sz2=$((sz * 2))
        sips -z "$sz2" "$sz2" "$REPO/brand/logo.png" --out "$CACHE/AppIcon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$CACHE/AppIcon.iconset" -o "$CACHE/AppIcon.icns"
fi

case "$BUILD_CONFIG" in
    fast)
        SWIFT_BUILD_ARGS=(-c debug -Xswiftc -O --product Pakon --scratch-path "$REPO/.build/fast")
        ;;
    debug)
        SWIFT_BUILD_ARGS=(-c debug --product Pakon)
        ;;
    release)
        SWIFT_BUILD_ARGS=(-c release --product Pakon)
        ;;
    *)
        echo "PAKON_BUILD_CONFIG must be 'fast', 'debug', or 'release', got '$BUILD_CONFIG'" >&2
        exit 1
        ;;
esac

# --- Build native Swift binary -----------------------------------------------
step "swift build ($BUILD_CONFIG)"
(cd "$REPO" && swift build "${SWIFT_BUILD_ARGS[@]}")
BIN_DIR="$(cd "$REPO" && swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
BIN_EXE="$BIN_DIR/Pakon"
[ -x "$BIN_EXE" ] || { echo "missing executable at $BIN_EXE" >&2; exit 1; }

# --- Assemble .app bundle -----------------------------------------------------
step "bundle Pakon.app"
mkdir -p "$APP/Contents/MacOS" "$RES/resources/f135plus" "$RES/firmware"
# Unlink before copying so Apple Silicon AMFI never sees an in-place overwrite of a signed Mach-O vnode.
rm -f "$APP/Contents/MacOS/Pakon"
cp "$BIN_EXE" "$APP/Contents/MacOS/Pakon"

# Sync SwiftPM resource bundle for PakonImageCore
if [ ! -d "$BIN_DIR/OpenPakon_PakonImageCore.bundle" ]; then
    echo "ERROR: missing SwiftPM resource bundle at $BIN_DIR/OpenPakon_PakonImageCore.bundle" >&2
    exit 1
fi
rsync -a --delete "$BIN_DIR/OpenPakon_PakonImageCore.bundle/" "$RES/OpenPakon_PakonImageCore.bundle/"

# Sync runtime data trees expected by AppPaths.discoverResourceRoot (using --delete so stale files never linger)
rsync -a --delete --include='*.pakscan' --include='*.pakfw' --exclude='*' "$REPO/resources/" "$RES/resources/"
rsync -a --delete --include='*.pakscan' --exclude='*' "$REPO/resources/f135plus/" "$RES/resources/f135plus/"
rsync -a --delete --include='*.hex' --include='README.md' --exclude='*' "$REPO/firmware/" "$RES/firmware/"
rsync -a --delete "$REPO/profiles/" "$RES/profiles/"
rsync -a --delete "$REPO/oem/" "$RES/oem/"
rsync -a "$REPO/LICENSE" "$REPO/NOTICE" "$CACHE/AppIcon.icns" "$RES/"

PLIST_TMP="$(mktemp "${TMPDIR:-/tmp}/pakon-info.XXXXXX")"
trap 'rm -f "${PLIST_TMP:-}"' EXIT
cat > "$PLIST_TMP" <<PLIST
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
    <key>CFBundleVersion</key><string>$BUNDLE_VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$DEPLOY</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Original OpenPakon © 2025-2026 Jorge Rangel; macOS Swift port © 2026 Stefan Dierauf. AGPL-3.0-or-later. Not affiliated with Kodak, Pakon, or Fujifilm.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$PLIST_TMP"
chmod 0644 "$PLIST_TMP"
if [ ! -f "$APP/Contents/Info.plist" ] || ! cmp -s "$PLIST_TMP" "$APP/Contents/Info.plist"; then
    mv "$PLIST_TMP" "$APP/Contents/Info.plist"
else
    rm -f "$PLIST_TMP"
fi
PLIST_TMP=""

# --- Codesign & Verify --------------------------------------------------------
step "codesign"
if [ -n "$IDENTITY" ]; then
    codesign --force --deep --options runtime --timestamp --entitlements "$HERE/entitlements.plist" --sign "$IDENTITY" "$APP"
    echo "signed with identity: $IDENTITY"
elif [ "$BUILD_CONFIG" = "release" ]; then
    codesign --force --deep --options runtime --entitlements "$HERE/entitlements.plist" --sign - "$APP"
    echo "signed ad hoc (local Mac, release)"
else
    codesign --force --entitlements "$HERE/entitlements.plist" --sign - "$APP"
    echo "signed ad hoc (local dev, $BUILD_CONFIG)"
fi

if [ "$BUILD_CONFIG" = "release" ] || [ -n "$IDENTITY" ]; then
    step "verify bundle"
    codesign --verify --deep --strict "$APP"
fi

NON_SYS="$(otool -L "$APP/Contents/MacOS/Pakon" | tail -n +2 | awk '{print $1}' | grep -v -E '^(/System/Library/|/usr/lib/|@rpath/)' || true)"
otool -L "$APP/Contents/MacOS/Pakon"
if [ -n "$NON_SYS" ]; then
    echo "ERROR: non-system libraries linked:" >&2
    echo "$NON_SYS" >&2
    exit 1
fi

printf '\n==> Built %s cleanly\n' "$APP"
