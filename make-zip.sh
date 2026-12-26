#!/bin/sh
# Builds an app and its release zip: ./make-zip.sh [AppName] (QuickDensity by default).
# The zip is one folder holding the app, README.txt, NOTICE.txt and LICENSE.txt.
# Output: dist-out/<AppName>-<version>-beta<build>.zip
set -e
cd "$(dirname "$0")"
APP=${1:-QuickDensity}
SRC=.; [ "$APP" = QuickDensity ] || SRC=$APP
./build.sh "$APP"
VERSION=$(tr -d '[:space:]' < "$SRC/VERSION")
BUILD=$(tr -d '[:space:]' < "$SRC/BUILD_NUMBER")
NAME="$APP $VERSION Beta $BUILD"
STAGE=$(mktemp -d)
mkdir "$STAGE/$NAME"
ditto "build/$APP.app" "$STAGE/$NAME/$APP.app"
cp "$SRC/dist/README.txt" "$SRC/dist/NOTICE.txt" "$STAGE/$NAME/"
cp LICENSE "$STAGE/$NAME/LICENSE.txt"
xattr -cr "$STAGE/$NAME"
mkdir -p dist-out
ZIP="$PWD/dist-out/$APP-$VERSION-beta$BUILD.zip"
rm -f "$ZIP"
(cd "$STAGE" && ditto -c -k --norsrc --keepParent "$NAME" "$ZIP")
rm -rf "$STAGE"
codesign -v "build/$APP.app"
echo "zip: $ZIP"
shasum -a 256 "$ZIP"
