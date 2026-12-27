#!/bin/bash
# Put our library and PowerLog in the place of Intel Power Gadget. Run with sudo on the laptop.
# It needs PanelFirmware 1.6.0. Uninstall Intel Power Gadget first.
set -euo pipefail
cd "$(dirname "$0")"
framework=/Library/Frameworks/IntelPowerGadget.framework
driver=/Library/Extensions/EnergyDriver.kext/Contents
folder="/Applications/Intel Power Gadget"
if [ -e "$driver/MacOS" ] || [ -e "$folder/Intel Power Gadget.app" ]; then
  echo "Intel Power Gadget is still installed"
  exit 1
fi
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
new=$build/${framework##*/}
flags=(-O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0)
mkdir -p "$new/Versions/A/Resources" "$new/Versions/A/Headers"
install -m 644 Headers/*.h "$new/Versions/A/Headers/"
ln -s A "$new/Versions/Current"
for name in Headers Resources IntelPowerGadget; do ln -s "Versions/Current/$name" "$new/$name"; done
clang "${flags[@]}" -c -o "$build/c.o" PowerGadget.c
clang++ "${flags[@]}" -std=c++17 -c -o "$build/cpp.o" IntelPowerGadgetLib.cpp
clang "${flags[@]}" -dynamiclib -install_name "$framework/Versions/A/IntelPowerGadget" -current_version 1 -compatibility_version 1 \
  -o "$new/Versions/A/IntelPowerGadget" "$build/c.o" "$build/cpp.o" -framework IOKit -framework CoreFoundation
clang "${flags[@]}" -o "$build/PowerLog" PowerLog.c "$new/Versions/A/IntelPowerGadget"
# Programs look for the name and the version of Intel's last one.
info=$new/Versions/A/Resources/Info.plist
plutil -create xml1 "$info"
while read -r key value; do plutil -insert "$key" -string "$value" "$info"; done <<'KEYS'
CFBundleExecutable IntelPowerGadget
CFBundleGetInfoString Works like Intel Power Gadget 3.7.0, not made by Intel
CFBundleIdentifier com.intel.framework.PowerGadget
CFBundleInfoDictionaryVersion 6.0
CFBundleName IntelPowerGadget
CFBundlePackageType FMWK
CFBundleShortVersionString 3.7.0
CFBundleVersion 3.7.0
KEYS
codesign -s - "$new/Versions/A" "$build/PowerLog"
rm -rf "$framework"
mv "$new" "$framework"
mkdir -p "$folder" "$driver"
mv "$build/PowerLog" "$folder/PowerLog"
# iStat Menus also looks for a version number here. macOS ignores the folder because it holds no driver.
plutil -create xml1 "$driver/Info.plist"
plutil -insert CFBundleVersion -string 3.7.0 "$driver/Info.plist"
launchctl kickstart -k "gui/$(stat -f %u /dev/console)/com.bjango.istatmenus.status" || echo "iStat Menus is not running"
