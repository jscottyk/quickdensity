#!/bin/sh
# Builds QuickDensity.app with the Command Line Tools (no Xcode needed).
# Version comes from VERSION (e.g. 0.1.00). The build number comes from BUILD_NUMBER,
# an integer raised by one for every build that is installed or shared.
set -e
cd "$(dirname "$0")"
VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(tr -d '[:space:]' < BUILD_NUMBER)
rm -rf build && mkdir -p build/QuickDensity.app/Contents/MacOS
swiftc -O -parse-as-library -target arm64-apple-macos14 QuickDensity.swift -o build/QuickDensity.app/Contents/MacOS/QuickDensity
mkdir -p build/QuickDensity.app/Contents/Resources
cp icon/QuickDensity.icns build/QuickDensity.app/Contents/Resources/
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Info.plist > build/QuickDensity.app/Contents/Info.plist
codesign --force -s - build/QuickDensity.app
echo "built build/QuickDensity.app v$VERSION Beta ($BUILD)"
