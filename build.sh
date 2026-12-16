#!/bin/sh
# build.sh            build build/Keel.app
# build.sh install    build, then install the app to ~/Applications and `keel` to ~/.local/bin
# build.sh icon       redraw assets/AppIcon.icns from tools/mkicon.swift
#
# Swift 5 language mode keeps the code free of concurrency annotations.
set -e
cd "$(dirname "$0")"
ROOT=$(pwd)
APP="$ROOT/build/Keel.app"
BUNDLE_ID=io.github.rashedint32.keel

if [ "$1" = icon ]; then
  TMP=$(mktemp -d)
  swiftc -O -o "$TMP/mkicon" tools/mkicon.swift -framework AppKit
  mkdir "$TMP/AppIcon.iconset"
  "$TMP/mkicon" "$TMP/AppIcon.iconset"
  iconutil -c icns -o assets/AppIcon.icns "$TMP/AppIcon.iconset"
  cp "$TMP/AppIcon.iconset/icon_256x256.png" assets/icon-preview.png
  rm -rf "$TMP"
  echo "icon written"
  exit 0
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/Keel" Sources/*.swift \
  -framework AppKit -framework QuartzCore -framework CoreText -framework ImageIO -framework CryptoKit
cp assets/Info.plist "$APP/Contents/Info.plist"
[ -f assets/AppIcon.icns ] && cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signing decides whether macOS remembers folder permissions. An ad-hoc signature is a
# hash of the binary, so every rebuild is a new app and the Documents prompt comes back.
# A real identity makes it "this bundle id from this certificate", which survives
# rebuilds. The first code-signing identity in the keychain is used when there is one.
# SIGN_ID picks another; SIGN_ID=- forces ad-hoc.
if [ -z "$SIGN_ID" ]; then
  SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk 'NR==1 && $2 ~ /^[0-9A-F]+$/ {print $2}')
fi
if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != - ] && codesign --force --sign "$SIGN_ID" "$APP" 2>/dev/null; then
  echo "built $APP (signed, stable identity)"
else
  if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != - ]; then
    echo "signing with $SIGN_ID failed; falling back to an ad-hoc signature" >&2
  fi
  codesign --force --sign - "$APP"
  echo "built $APP (ad-hoc signature)"
fi

if [ "$1" = install ]; then
  DEST="$HOME/Applications/Keel.app"
  if [ -e "$DEST" ]; then
    # Replace only what is ours.
    HAVE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)
    if [ "$HAVE" != "$BUNDLE_ID" ]; then
      echo "refusing to replace $DEST: it is not Keel (bundle id '$HAVE')" >&2
      exit 1
    fi
    rm -rf "$DEST"
  fi
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  cp -R "$APP" "$DEST"
  install -m 755 bin/keel "$HOME/.local/bin/keel"
  echo "installed $DEST and ~/.local/bin/keel"
fi
