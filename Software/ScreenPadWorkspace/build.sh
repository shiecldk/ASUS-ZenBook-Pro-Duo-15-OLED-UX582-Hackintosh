#!/bin/bash
# Build both apps on the laptop. Usage: bash build.sh [FOLDER]. The default is ~/Applications. Earlier builds there are replaced.
set -euo pipefail
out=${1:-$HOME/Applications}
mkdir -p "$out"
out=$(cd "$out" && pwd -P)
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
options=(--build-system native -c release --triple x86_64-apple-macosx12.0 --scratch-path "$work/build")
xcrun swiftc -swift-version 5 -parse-as-library Icon.swift -o "$work/DrawIcon"

bundle() { # name of the app, program, Info.plist, icon
    local contents="$work/$1.app/Contents"
    xcrun swift build "${options[@]}" --product "$2"
    mkdir -p "$contents/MacOS" "$contents/Resources" "$work/$4.iconset"
    cp "$(xcrun swift build "${options[@]}" --show-bin-path)/$2" "$contents/MacOS/"
    cp "$3" "$contents/Info.plist"
    "$work/DrawIcon" "$work/$4.iconset"
    iconutil -c icns -o "$contents/Resources/$4.icns" "$work/$4.iconset"
    codesign --force --sign - "$work/$1.app"
    rm -rf "${out:?}/$1.app"
    mv "$work/$1.app" "$out/"
    echo "Built $out/$1.app"
}
bundle ScreenPadWorkspace ScreenPadWorkspace Packaging/Info.plist Workspace
bundle 'Fan Control' FanControl Packaging/FanControl.plist FanControl
