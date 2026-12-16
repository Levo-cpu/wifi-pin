#!/bin/sh
# Builds build/WiFiPin.app. Needs the Xcode Command Line Tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
APP=build/WiFiPin.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
clang -fobjc-arc -O2 -Wall \
    -framework Cocoa -framework CoreWLAN -framework CoreLocation \
    src/WiFiPin.m -o "$APP/Contents/MacOS/WiFiPin"
codesign -s - --force "$APP"
echo "Built $APP"
