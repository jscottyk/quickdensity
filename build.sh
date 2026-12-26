#!/bin/sh
# Builds an app with the Command Line Tools (no Xcode needed): ./build.sh [AppName]
# QuickDensity, the default, has its files at the top of the repo. Any other app has them in
# a folder of its own name. Spotread.swift is compiled into each.
# Version comes from VERSION (e.g. 0.1.00). The build number comes from BUILD_NUMBER,
# an integer raised by one for every build that is installed or shared.
set -e
cd "$(dirname "$0")"
APP=${1:-QuickDensity}
SRC=.; [ "$APP" = QuickDensity ] || SRC=$APP
[ -f "$SRC/$APP.swift" ] || { echo "no app named $APP" >&2; exit 1; }
VERSION=$(tr -d '[:space:]' < "$SRC/VERSION")
BUILD=$(tr -d '[:space:]' < "$SRC/BUILD_NUMBER")
OUT=build/$APP.app
rm -rf "$OUT" && mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
swiftc -O -parse-as-library -target arm64-apple-macos14 Spotread.swift "$SRC/$APP.swift" -o "$OUT/Contents/MacOS/$APP"
cp "$SRC/icon/$APP.icns" "$OUT/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$SRC/Info.plist" > "$OUT/Contents/Info.plist"
codesign --force -s - "$OUT"
echo "built $OUT v$VERSION Beta ($BUILD)"
