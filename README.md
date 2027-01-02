<h1 align="center">ASUS ZenBook Pro Duo 15 OLED UX582 Hackintosh</h1>

<p align="center">
  <img src="images/UX582.png" alt="ASUS ZenBook Pro Duo 15 OLED UX582" width="500"><br>
  An <a href="https://github.com/acidanthera/OpenCorePkg">OpenCore</a> EFI for running macOS on the UX582, with drivers and apps for the ScreenPad Plus, the fans, and the infrared camera.
</p>

<p align="center">
  <a href="#macos-versions"><img src="https://img.shields.io/badge/macOS-Tahoe%2026.7.5-0c7dbe?labelColor=3f4551" alt="macOS Tahoe 26.7.5"></a>
  <a href="https://github.com/acidanthera/OpenCorePkg/releases/tag/1.0.9"><img src="https://img.shields.io/badge/OpenCore-1.0.9-0c7dbe?labelColor=3f4551" alt="OpenCore 1.0.9"></a>
  <a href="#hardware"><img src="https://img.shields.io/badge/Tested%20on-UX582LR%2C%20BIOS%20305-0c7dbe?labelColor=3f4551" alt="Tested on UX582LR, BIOS 305"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL%20v3-0c7dbe?labelColor=3f4551" alt="License GPL v3"></a>
</p>

## Quick links

- [Status](#status): [macOS versions](#macos-versions), [hardware](#hardware), and [software](#software-features)
- [Drivers and apps for this laptop](#drivers-and-apps-for-this-laptop)
- [Install](#install)
- [Before a macOS update](#before-a-macos-update)
- [Credits](#credits)
- [License](#license)

| Folder | Content |
|---|---|
| `EFI` | OpenCore (DEBUG build) with the settings, drivers, and ACPI tables |
| [Drivers](Drivers) | Where each driver comes from, with the patches of the changed ones |
| [ACPI](ACPI) | What each table does, with the source of the changed ones |

## Status

✅ works, ⚠️ works in part or not tried on Tahoe yet, ❌ does not work

### macOS versions

The Mac model is `MacBookPro16,1`.

| macOS | Status | Notes |
|---|:---:|---|
| Tahoe 26 | ✅ | Tested with 26.7.5 |
| Sequoia 15 | ❌ | No Wi-Fi driver |
| Sonoma 14 | ⚠️ | Its Wi-Fi driver is included, but it was not tested with this update |
| Ventura 13 | ✅ | 13.7.8 ran with almost the same files |
| Monterey 12, Big Sur 11, and Catalina 10.15 | ⚠️ | Worked with earlier versions of this EFI. Their settings are still here but untested with this update |

### Hardware

| Component | Model | Status | Notes |
|---|---|:---:|---|
| Processor | Intel Core i9-10980HK (variant: i7-10870H) | ✅ | Uses the same power limits as Windows, with [PowerLimits](https://github.com/magnaprog/PowerLimits) |
| Graphics | Intel UHD Graphics 630 | ✅ | H.264 and HEVC in hardware |
| | NVIDIA RTX 3070 Laptop | ❌ | macOS has no driver for it, so it is switched off to save power |
| Memory | 32 GB DDR4L 2933 MHz (variant: 16 GB) | ✅ | |
| Disk | Samsung PM981A 1 TB M.2 SSD | ❌ | Needs to be replaced with another SSD |
| Main screen | 15.6", 3840x2160 OLED, touch ELAN9008 (`04F3:2C56`) | ✅ | Brightness is set in hardware |
| ScreenPad Plus | 14", 3840x1100 IPS, touch ELAN9009 (`04F3:2C23`) | ✅ | Brightness needs [ScreenPad Workspace](https://github.com/magnaprog/ScreenPadWorkspace) |
| Pen | ASUS Pen SA201H | ⚠️ | Both screens, without pressure. Not tried on Tahoe yet |
| Trackpad and NumberPad | ELAN1406 (`04F3:3101`) | ✅ | Hold the top right corner for 1.5 seconds to switch the NumberPad on or off |
| Keyboard | Backlight | ✅ | |
| | FN keys | ✅ | The camera and window swap keys need [ScreenPad Workspace](https://github.com/magnaprog/ScreenPadWorkspace) |
| | Power button | ✅ | Hold it for about 1 second to sleep. A short press locks the screen while [ScreenPad Workspace](https://github.com/magnaprog/ScreenPadWorkspace) runs |
| Sound | Realtek ALC294, speakers and microphone | ✅ | Tahoe needs [SimpleHDA](Drivers/README.md#sound-on-tahoe) |
| | Combo jack | ✅ | Headphones work, also after sleep. For a headset microphone, choose Line In as the input |
| Camera | Windows Hello HD camera with infrared | ✅ | [HelloID](https://github.com/magnaprog/HelloID) can unlock the lock screen with it |
| Wi-Fi and Bluetooth | Intel AX201, Wi-Fi 6 and Bluetooth 5.0 | ✅ | Wi-Fi can be slow on a few routers |
| Fans | | ✅ | Fan modes and your own fan curve, with [FanControl](https://github.com/magnaprog/FanControl) |
| Ports | 1 USB-A 3.2 Gen 2 | ✅ | |
| | 2 Thunderbolt 3 (USB-C) | ⚠️ | Graphics cards do not work and need more work on the SSDT and DROM. A monitor works on one of the two ports, not tried on Tahoe yet |
| | 1 HDMI 2.1 | ❌ | Wired to the NVIDIA card. [UEFIGraphicsFB](https://github.com/acidanthera/UEFIGraphicsFB) could give a picture without acceleration |
| Battery | 92 Wh, 15.48 V, 5810 mAh | ✅ | |

### Software features

| Feature | Status | Notes |
|---|:---:|---|
| iCloud and Continuity | ✅ | |
| AirDrop and Continuity Camera | ⚠️ | Not tried on Tahoe yet |
| Sleep and wake | ✅ | Closing the lid sleeps after about 30 seconds, opening it wakes. With an external monitor it should sleep too, which is not tried yet. The ScreenPad's light flashes briefly at wake because its controller switches it on by itself. If the OLED stutters on Tahoe's lock screen, choose a still wallpaper |

## Drivers and apps for this laptop

Each one has its own repository with the source and instructions. The drivers are already in the EFI folder.

| Driver | What it does |
|---|---|
| [PanelFirmware](https://github.com/magnaprog/PanelFirmware) | Brightness of the ScreenPad, and both screens around sleep |
| [FanControl](https://github.com/magnaprog/FanControl) | Fan modes, full speed, your own fan curve, and the fan key |
| [PowerLimits](https://github.com/magnaprog/PowerLimits) | Power limits of the processor for each fan mode |
| [ProcessorReadings](https://github.com/magnaprog/ProcessorReadings) | Temperatures, clocks, and limits of the processor for PowerGadget |
| [FunctionKeys](https://github.com/magnaprog/FunctionKeys) | Tells programs which FN key was pressed |
| [SpeakerInit](https://github.com/magnaprog/SpeakerInit) | Switches the speakers on before macOS starts |

The apps are optional. Build them on the laptop with Apple's command line tools (`xcode-select --install`).

| App | What it does | Needs |
|---|---|---|
| [ScreenPad Workspace](https://github.com/magnaprog/ScreenPadWorkspace) | Window zones, a tool bar, and brightness for the ScreenPad, and an app for the fans | PanelFirmware for brightness, FanControl for the fans, and FunctionKeys for the key pictures |
| [HelloID](https://github.com/magnaprog/HelloID) | Unlocks the lock screen with the infrared camera | |
| [PowerGadget](https://github.com/magnaprog/PowerGadget) | Replaces Intel Power Gadget for iStat Menus, and has the PowerLog command | ProcessorReadings |
| [CameraLight](https://github.com/magnaprog/CameraLight) | A lighter camera picture against a bright background | |

## Install

> [!WARNING]
> This EFI is made for the UX582LR with BIOS 305. PanelFirmware, FanControl, and PowerLimits write to the laptop's controller or processor, so do not use them on another model.

1. Keep a copy of your old EFI folder.
2. Download the newest [release](https://github.com/magnaprog/ASUS-ZenBook-Pro-Duo-15-OLED-UX582-Hackintosh/releases) and copy its `EFI` folder to the EFI partition of a USB stick.
3. Create your own serial numbers for `MacBookPro16,1` with [GenSMBIOS](https://github.com/corpnewt/GenSMBIOS). Put them into `PlatformInfo > Generic` in `config.plist`. The file only has placeholders.
4. For sound on Tahoe, [add SimpleHDA](Drivers/README.md#sound-on-tahoe).
5. If you have the i7-10870H, change the power limits in [PowerLimits](https://github.com/magnaprog/PowerLimits) or turn that driver off.
6. Start from the stick. When everything works, copy the folder to the EFI partition of the internal disk.
7. Build the [apps](#drivers-and-apps-for-this-laptop) you want.

These older guides show how to install macOS itself:

- [InsanelyMac: ASUS ZenBook Pro Duo 15 OLED UX582](https://www.insanelymac.com/forum/topic/349049-guide-asus-zenbook-pro-duo-15-oled-ux582/)
- [tonymacx86: the same laptop with Big Sur](https://www.tonymacx86.com/threads/guide-asus-zenbook-pro-duo-15-oled-ux582-opencore.315661/)

### HiDPI on the ScreenPad Plus

Tahoe offers 2048x587, 2560x733, and 3200x917 in HiDPI by itself. Choose one in System Settings.

In Ventura:

1. Turn HiDPI on with [one-key-hidpi](https://github.com/xzhih/one-key-hidpi).
2. Choose the resolution with [RDM](https://github.com/avibrazil/RDM) or SwitchResX.

Only 2560x733 and 2048x587 work in Ventura. Both versions of macOS refuse 1920x550. The native resolution is 3840x1100.

## Before a macOS update

1. Turn off automatic updates, so that you can prepare each one.
2. Set `BTLEAdvFixup.kext` and `BlueToolFixup-Tahoe.kext` to off in `config.plist` and restart. Both change Bluetooth's program in memory, and an update that checks the file [can fail](https://github.com/retropineaple/ForbiddenItlwm/blob/main/docs/INSTALL.md#before-a-macos-update).
3. Install the update and turn them on again.
4. If you use HelloID, set it up again in its window.

AirDrop needs a Wi-Fi driver that [knows the new macOS build](https://github.com/retropineaple/ForbiddenItlwm/blob/main/docs/TESTED-HARDWARE.md#macos-builds). Several drivers stop at macOS 26 on purpose, so macOS 27 will need a new version of this EFI.

## Credits

- Apple for macOS
- [acidanthera](https://github.com/acidanthera) for OpenCore and most of the drivers
- [Qonfused](https://github.com/Qonfused) for the [UX481 EFI](https://github.com/Qonfused/ASUS-ZenBook-Duo-14-UX481-Hackintosh), where the tables for the function keys, the keyboard light, and the ScreenPad come from, and for the [AsusSMC](https://github.com/Qonfused/AsusSMC) version used here
- [hieplpvip](https://github.com/hieplpvip) for the original [AsusSMC](https://github.com/hieplpvip/AsusSMC)
- [wern-apfel](https://github.com/wern-apfel) for work on the function keys in ACPI
- [gvkt](https://github.com/gvkt) for the [multitouch fix](https://github.com/gvkt/VoodooI2CHID) for the ScreenPad
- [atrslb](https://github.com/atrslb) for many things I couldn't achieve
- [VoodooI2C](https://github.com/VoodooI2C) for the trackpad and touchscreen drivers
- [instinct457](https://github.com/instinct457) for [AuxDim](https://github.com/instinct457/AuxDim)
- [OpenIntelWireless](https://github.com/OpenIntelWireless) and [retropineaple](https://github.com/retropineaple) for the Intel Wi-Fi and Bluetooth drivers
- [laobamac](https://github.com/laobamac) for [SimpleHDA](https://github.com/laobamac/SimpleHDA)
- [jwise](https://github.com/jwise) and [TomHeaven](https://github.com/TomHeaven) for [HoRNDIS](https://github.com/TomHeaven/HoRNDIS)
- [RehabMan](https://github.com/RehabMan) for [XHCI-unsupported](https://github.com/RehabMan/OS-X-USB-Inject-All) and many ACPI patches
- [Dortania](https://github.com/dortania) and [5T33Z0](https://github.com/5T33Z0/OC-Little-Translated) for their guides and ACPI tables
- [datasone](https://github.com/datasone) for [modGRUBShell](https://github.com/datasone/grub-mod-setup_var)
- Many others

## License

This repo is under the [GNU GPL v3](LICENSE). Any commercial use of this project without authorization is strictly prohibited. Please refer to this repository when you distribute it. The drivers in `EFI` and the patches in `Drivers` keep their own licenses.
