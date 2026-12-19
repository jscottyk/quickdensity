#!/bin/sh
# Builds the app and the release zip: one folder holding QuickDensity.app, README.txt,
# NOTICE.txt and LICENSE.txt. Output: dist-out/QuickDensity-<version>-beta<build>.zip
set -e
cd "$(dirname "$0")"
./build.sh
VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(tr -d '[:space:]' < BUILD_NUMBER)
NAME="QuickDensity $VERSION Beta $BUILD"
STAGE=$(mktemp -d)
mkdir "$STAGE/$NAME"
ditto build/QuickDensity.app "$STAGE/$NAME/QuickDensity.app"
cp dist/README.txt dist/NOTICE.txt "$STAGE/$NAME/"
cp LICENSE "$STAGE/$NAME/LICENSE.txt"
xattr -cr "$STAGE/$NAME"
mkdir -p dist-out
ZIP="$PWD/dist-out/QuickDensity-$VERSION-beta$BUILD.zip"
rm -f "$ZIP"
(cd "$STAGE" && ditto -c -k --norsrc --keepParent "$NAME" "$ZIP")
rm -rf "$STAGE"
codesign -v "build/QuickDensity.app"
echo "zip: $ZIP"
shasum -a 256 "$ZIP"
