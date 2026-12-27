#!/bin/bash
# Build PanelFirmware.kext on macOS. Usage: SDK=/path/to/MacKernelSDK bash build.sh OUTPUT_DIR
set -euo pipefail
cd "$(dirname "$0")"
: "${SDK:?folder of https://github.com/acidanthera/MacKernelSDK}"
mkdir -p "${1:?}"
kext="$(cd "$1" && pwd -P)/PanelFirmware.kext"
mkdir -p "$kext/Contents/MacOS"
cp Info.plist "$kext/Contents/"
info=$(mktemp)
cat > "$info" <<'C'
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *, void *);
extern kern_return_t _stop(kmod_info_t *, void *);
KMOD_EXPLICIT_DECL(local.ux582.PanelFirmware, "1.6.1", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
C
flags=(-target x86_64-apple-macos10.15 -mkernel -nostdlibinc -DKERNEL -DKERNEL_PRIVATE -DAPPLE -Os -Wall -Werror
  -Wno-inconsistent-missing-override -isystem "$SDK/Headers")
clang "${flags[@]}" -x c -c "$info" -o "$info.1"
clang++ "${flags[@]}" -std=gnu++17 -fapple-kext -fno-rtti -fno-exceptions -c PanelFirmware.cpp -o "$info.2"
clang++ -target x86_64-apple-macos10.15 -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
  "$info.1" "$info.2" -L"$SDK/Library/x86_64" -lkmod -lcc_kext -o "$kext/Contents/MacOS/PanelFirmware"
rm "$info" "$info.1" "$info.2"
codesign -s - "$kext"
nm -u "$kext/Contents/MacOS/PanelFirmware"
