#!/bin/bash
# Copyright (C) 2026 avalon-biskup
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds "build/GOG UNPACKER.app": Intel (macOS 10.6+) and Apple silicon (macOS 11+).
# Usage: build.sh [folder holding innoextract's bin/ and lib/]
set -euo pipefail
cd "$(dirname "$0")"
INNO="${1:-vendor/innoextract}"
APP="build/GOG UNPACKER.app"; C="$APP/Contents"
rm -rf build; mkdir -p "$C/MacOS" "$C/Resources" build/obj

FLAGS="-Os -fno-objc-arc -Wall -Werror=unguarded-availability -Wno-deprecated-declarations -Wno-format-extra-args"
for target in x86_64:10.6 arm64:11.0; do
  arch=${target%%:*}; min=${target##*:}
  clang $FLAGS -arch $arch -mmacosx-version-min=$min Sources/*.m \
    -framework Cocoa -framework CoreServices -lz -o "build/obj/$arch"
done
lipo -create build/obj/x86_64 build/obj/arm64 -output "$C/MacOS/gog-unpacker"
strip -x "$C/MacOS/gog-unpacker"

cp Resources/Info.plist "$C/"; printf 'APPL????' > "$C/PkgInfo"
cp Resources/AppIcon.icns LICENSE "$C/Resources/"
if [ -x "$INNO/bin/innoextract" ]; then
  cp -R "$INNO" "$C/Resources/innoextract"
  find "$C/Resources/innoextract" -type f \( -name '*.dylib' -o -name innoextract \) -exec codesign -f -s - -o runtime {} \; 2>/dev/null
else
  echo "warning: no innoextract in $INNO; Windows installers won't be supported" >&2
fi
xattr -cr "$APP"
# The hardened runtime keeps other code from being loaded into the app; GOG's setup script may show a dialog.
cat > build/obj/entitlements.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>
P
codesign -f -s - -o runtime --entitlements build/obj/entitlements.plist "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1)), $(lipo -archs "$C/MacOS/gog-unpacker")"
