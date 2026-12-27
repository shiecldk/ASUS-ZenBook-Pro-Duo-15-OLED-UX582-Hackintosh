#!/bin/bash
# Build on macOS. "sudo bash build.sh install" also installs the tool, the PAM module and HelloID.app.
# It does not turn HelloID on.
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
flags=(-Wall -Werror -Os -mmacosx-version-min=12.0)
xcrun clang "${flags[@]}" -Wno-deprecated-declarations -fobjc-arc -framework Foundation -framework IOKit -framework Vision \
  -framework Cocoa -framework AVFoundation -framework QuartzCore -framework Security -lpam \
  -sectcreate __TEXT __info_plist Info.plist IRCamera.m Setup.m Panel.m App.m face.m -o "$out/ux582-face"
xcrun clang "${flags[@]}" -bundle -framework CoreFoundation -framework Security -lpam pam_face.c -o "$out/pam_ux582_face.so"
app="$out/HelloID.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$out/HelloID.iconset"
"$out/ux582-face" icon "$out/icon.tiff"
for size in 16 32 128 256 512; do
  sips -s format png -z $size $size "$out/icon.tiff" --out "$out/HelloID.iconset/icon_${size}x$size.png" >/dev/null
  sips -s format png -z $((size * 2)) $((size * 2)) "$out/icon.tiff" --out "$out/HelloID.iconset/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$out/HelloID.iconset" -o "$app/Resources/HelloID.icns"
rm -r "$out/HelloID.iconset" "$out/icon.tiff"
cp "$out/ux582-face" "$app/MacOS/HelloID"
cp Info.plist "$app/"
chmod -R a+rX "$out/HelloID.app"
codesign -f -s - "$out/ux582-face" "$out/pam_ux582_face.so" "$out/HelloID.app"
if [ "${1:-}" = install ]; then
  mkdir -p /usr/local/libexec
  chown root:wheel /usr/local/libexec
  install -o root -g wheel -m 755 "$out/ux582-face" /usr/local/libexec/
  install -o root -g wheel -m 444 "$out/pam_ux582_face.so" /usr/local/libexec/
  rm -rf /Applications/HelloID.app
  cp -R "$out/HelloID.app" /Applications/
  chown -R root:wheel /Applications/HelloID.app
  rm -r "$out"
else
  echo "$out"
fi
