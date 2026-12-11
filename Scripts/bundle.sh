#!/bin/bash
# Builds build/SimpleSKP.app (host architecture); a release build is also installed into /Applications (INSTALL=0 to skip).
# The SketchUp SDK framework ships inside the app (D1): $SKETCHUP_SDK, else Vendor/SketchUpAPI.framework, else Unity's copy.
# Usage: Scripts/bundle.sh [debug|release]   (default: release)
# SIGN_IDENTITY="Developer ID Application: …" Scripts/bundle.sh   signs with that identity ("-" for ad hoc)
# NOTARIZE=1 Scripts/bundle.sh   also has Apple notarize the app and staples the ticket (Developer ID, notarytool profile "notary")
set -euo pipefail
cd "$(dirname "$0")/.."
# The version shown by the Finder, About and the status bar: bump it here, and only here (CHANGELOG.md says
# what changed; a release is tagged vX.Y.Z). The build number counts commits.
VERSION="1.6.1"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
CONFIG="${1:-release}"

APP="${APP:-build/SimpleSKP.app}"
# It is deleted below: only ever a bundle under build/.
if [[ "$APP" != build/*.app || "$APP" == *..* ]]; then
    echo "error: APP must be a .app under build/ (got $APP)" >&2
    exit 1
fi

if [ ! -f Resources/AppIcon.icns ]; then
    swift Scripts/make-icon.swift
fi

swift build -c "$CONFIG" --product SimpleSKP
swift build -c "$CONFIG" --product simpleskp-mcp
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build
cp "$BIN/SimpleSKP" "$APP/Contents/MacOS/SimpleSKP"
cp "$BIN/simpleskp-mcp" "$APP/Contents/MacOS/simpleskp-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Stamped in the bundle's copy only: Resources/Info.plist keeps the placeholders
sed -i '' -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" "$APP/Contents/Info.plist"
BUILD_DATE="$(date '+%Y-%m-%d %H:%M')"
/usr/libexec/PlistBuddy -c "Delete :CFBundleBuildDate" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleBuildDate string $BUILD_DATE" "$APP/Contents/Info.plist"
if grep -q '@VERSION@\|@BUILD@' "$APP/Contents/Info.plist"; then
    echo "error: the version was not stamped into the app's Info.plist" >&2
    exit 1
fi
plutil -lint "$APP/Contents/Info.plist" >&2
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Localisations: AppKit shows its own strings (Sans titre / Untitled, Ouvrir / Open…) in French or English.
for LPROJ in Resources/*.lproj; do
    [ -d "$LPROJ" ] && cp -R "$LPROJ" "$APP/Contents/Resources/"
done

# The SketchUp SDK framework, so that the app reads files with no SketchUp installed (D1). Not committed (Vendor/ is ignored).
SDK="${SKETCHUP_SDK:-}"
[ -n "$SDK" ] || [ ! -d Vendor/SketchUpAPI.framework ] || SDK=Vendor/SketchUpAPI.framework
[ -n "$SDK" ] || SDK="$(ls -d /Applications/Unity/Hub/Editor/*/Unity.app/Contents/Frameworks/SketchUpAPI.framework 2>/dev/null | sort -V | tail -1 || true)"
if [ -z "$SDK" ] || [ ! -f "$SDK/Versions/A/SketchUpAPI" ]; then
    echo "error: SketchUpAPI.framework not found (set SKETCHUP_SDK or put the SDK in Vendor/): the app does not work without it" >&2
    exit 1
fi
FW="$APP/Contents/Frameworks/SketchUpAPI.framework"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SDK" "$FW"
rm -rf "$FW/Headers" "$FW/Versions/A/Headers"
ARCH="$(uname -m)"
# The SketchUp.app copy lacks these (its libCommon*.dylib live beside it and need the app's rpath): use the SDK or Unity's.
if ! ls "$FW"/Versions/A/Libraries/*.dylib >/dev/null 2>&1; then
    echo "error: $SDK has no Versions/A/Libraries/*.dylib: not a self-contained SDK (take the SketchUp SDK or Unity's copy)" >&2
    exit 1
fi
for MACHO in "$FW/Versions/A/SketchUpAPI" "$FW"/Versions/A/Libraries/*.dylib; do
    if [[ " $(lipo -archs "$MACHO") " != *" $ARCH "* ]]; then
        echo "error: $MACHO is built for $(lipo -archs "$MACHO"), not for this Mac ($ARCH)" >&2
        exit 1
    fi
    if [ "$(lipo -archs "$MACHO")" != "$ARCH" ]; then
        lipo -thin "$ARCH" "$MACHO" -output "$MACHO.thin"
        mv "$MACHO.thin" "$MACHO"
    fi
done
echo "SketchUp SDK: $SDK" >&2

# Optional Syphon.framework & libndi.dylib (for live video projector streams)
SYPHON_SRC="${SYPHON_FRAMEWORK:-}"
[ -n "$SYPHON_SRC" ] || [ ! -d "/Library/Frameworks/Syphon.framework" ] || SYPHON_SRC="/Library/Frameworks/Syphon.framework"
[ -n "$SYPHON_SRC" ] || [ ! -d "$HOME/Programmation/emotion/lib/Syphon/build/Release/Syphon.framework" ] || SYPHON_SRC="$HOME/Programmation/emotion/lib/Syphon/build/Release/Syphon.framework"
if [ -n "$SYPHON_SRC" ] && [ -d "$SYPHON_SRC" ]; then
    ditto "$SYPHON_SRC" "$APP/Contents/Frameworks/Syphon.framework"
    rm -rf "$APP/Contents/Frameworks/Syphon.framework/Headers" "$APP/Contents/Frameworks/Syphon.framework/Versions/A/Headers"
    echo "Syphon.framework: $SYPHON_SRC" >&2
fi

NDI_SRC="/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
if [ -f "$NDI_SRC" ]; then
    cp -L "$NDI_SRC" "$APP/Contents/Frameworks/libndi.dylib"
    chmod +w "$APP/Contents/Frameworks/libndi.dylib"
    echo "libndi.dylib: $NDI_SRC" >&2
fi

# Signing. Resolve SHA-1 hashes to avoid codesign 'ambiguous' errors when multiple certificates exist (G121).
IS_DEV_ID=0
if [ -z "${SIGN_IDENTITY:-}" ]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    DEV_ID_HASH="$(echo "$IDENTITIES" | grep '"Developer ID Application: Adrien Mondot (KJ2CG4YTE4)"' | head -1 | awk '{print $2}')"
    [ -n "$DEV_ID_HASH" ] || DEV_ID_HASH="$(echo "$IDENTITIES" | grep '"Developer ID Application: ' | tail -1 | awk '{print $2}')"
    if [ -n "$DEV_ID_HASH" ]; then
        SIGN_IDENTITY="$DEV_ID_HASH"
        IS_DEV_ID=1
    else
        DEV_HASH="$(echo "$IDENTITIES" | grep '"Apple Development: ' | head -1 | awk '{print $2}')"
        SIGN_IDENTITY="${DEV_HASH:--}"
    fi
elif [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
    IS_DEV_ID=1
fi
# Developer ID: hardened runtime + secure timestamp (notarization). Pass --entitlements only to executables, never to dylibs/frameworks.
if [ "$IS_DEV_ID" = "1" ]; then
    LIB_SIGN_FLAGS=(--timestamp --options runtime)
    BIN_SIGN_FLAGS=(--timestamp --options runtime --entitlements Resources/SimpleSKP.entitlements)
else
    LIB_SIGN_FLAGS=(--timestamp=none)
    BIN_SIGN_FLAGS=(--timestamp=none)
fi
# Inside out: the framework's dylibs, the frameworks, the MCP binary, then the app.
sign_all() {
    local sign_id="$1"
    for LIB in "$FW"/Versions/A/Libraries/*.dylib "$FW"; do
        codesign --force "${LIB_SIGN_FLAGS[@]}" --sign "$sign_id" "$LIB" || return 1
    done
    if [ -d "$APP/Contents/Frameworks/Syphon.framework" ]; then
        if [ -d "$APP/Contents/Frameworks/Syphon.framework/Versions/A" ]; then
            codesign --force "${LIB_SIGN_FLAGS[@]}" --sign "$sign_id" "$APP/Contents/Frameworks/Syphon.framework/Versions/A" || return 1
        fi
        codesign --force "${LIB_SIGN_FLAGS[@]}" --sign "$sign_id" "$APP/Contents/Frameworks/Syphon.framework" || return 1
    fi
    if [ -f "$APP/Contents/Frameworks/libndi.dylib" ]; then
        codesign --force "${LIB_SIGN_FLAGS[@]}" --sign "$sign_id" "$APP/Contents/Frameworks/libndi.dylib" || return 1
    fi
    for BIN_ITEM in "$APP/Contents/MacOS/simpleskp-mcp" "$APP"; do
        codesign --force "${BIN_SIGN_FLAGS[@]}" --sign "$sign_id" "$BIN_ITEM" || return 1
    done
}
if ! sign_all "$SIGN_IDENTITY" 2>build/codesign.log; then
    echo "warning: signing with '$SIGN_IDENTITY' failed ($(tail -1 build/codesign.log)); signing ad hoc instead" >&2
    SIGN_IDENTITY="-"
    IS_DEV_ID=0
    LIB_SIGN_FLAGS=(--timestamp=none)
    BIN_SIGN_FLAGS=(--timestamp=none)
    sign_all "-"
fi
codesign --verify --deep --strict "$APP"
echo "signed: $SIGN_IDENTITY" >&2
echo "app size: $(du -sh "$APP" | awk '{print $1}')" >&2

# NOTARIZE defaults to 1 on release builds signed with Developer ID Application (pass NOTARIZE=0 to skip)
if [ "${NOTARIZE:-$([ "$CONFIG" = release ] && echo 1 || echo 0)}" = "1" ]; then
    if [ "$IS_DEV_ID" = "1" ]; then
        ditto -c -k --keepParent "$APP" "$APP.notarize.zip"
        xcrun notarytool submit "$APP.notarize.zip" --keychain-profile "${NOTARY_PROFILE:-notary}" --wait
        rm -f "$APP.notarize.zip"
        xcrun stapler staple "$APP"
        echo "notarized and stapled" >&2
    elif [ "${NOTARIZE:-}" = "1" ]; then
        echo "error: NOTARIZE=1 needs a Developer ID Application certificate" >&2
        exit 1
    fi
fi

INSTALL_DIR="${INSTALL_DIR:-/Applications}"
if [ "${INSTALL:-$([ "$CONFIG" = release ] && echo 1 || echo 0)}" = 1 ]; then
    TARGET="$INSTALL_DIR/SimpleSKP.app"
    if pgrep -f "$TARGET/Contents/MacOS/SimpleSKP" >/dev/null; then
        echo "note: SimpleSKP is running from $TARGET — quit and reopen it to get this build" >&2
    fi
    rm -rf "$TARGET.new"
    ditto "$APP" "$TARGET.new"
    rm -rf "$TARGET"
    mv "$TARGET.new" "$TARGET"
    echo "installed: $TARGET" >&2
fi
echo "$APP"
