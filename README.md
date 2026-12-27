# ASUS ZenBook Pro Duo 15 OLED UX582 Hackintosh

An OpenCore EFI for running macOS on the UX582, with the sources of its changed drivers and apps for the ScreenPad Plus, the fans, and the infrared camera.

<img src="images/UX582.png" alt="ASUS ZenBook Pro Duo 15 OLED UX582">

| macOS | Tahoe 26.7.5. Ventura 13.7.8 ran with almost the same files |
|---|---|
| **OpenCore** | 1.0.8, DEBUG build |
| **Tested on** | UX582LR, i9-10980HK, BIOS 305 |
| **Mac model** | `MacBookPro16,1` |

[What works](#what-works) | [Install](#install) | [macOS updates](#before-a-macos-update) | [Hardware](#hardware) | [Drivers](Drivers) | [ACPI](ACPI) | [Software](Software)

## What is in this repo

| Folder | Content |
|---|---|
| `EFI` | OpenCore with the settings, drivers, and ACPI tables |
| [Drivers](Drivers) | Where each driver comes from, with the source or patch of the changed ones |
| [ACPI](ACPI) | What each table does, with the source of the changed ones |
| [Software](Software) | Optional apps, to build on the laptop |

## What works

| Part | Notes |
|---|---|
| Graphics | Intel UHD 630, with H.264 and HEVC in hardware |
| Both screens | Brightness is set in hardware. The ScreenPad Plus needs [ScreenPad Workspace](Software/ScreenPadWorkspace) for it |
| Touchscreens and pen | Both screens, without pen pressure |
| Trackpad and NumberPad | Hold the top right corner of the trackpad for 1.5 seconds to switch the NumberPad on or off |
| Keyboard | Backlight and FN keys. The camera and window swap keys need [ScreenPad Workspace](Software/ScreenPadWorkspace) |
| Sound | Speakers, microphone, and combo jack. Tahoe needs [SimpleHDA](Drivers/README.md#sound-on-tahoe) |
| Wi-Fi, Bluetooth, iCloud, and Continuity | Wi-Fi can be slow on a few routers |
| Camera | [HelloID](Software/HelloID) can unlock the lock screen with the infrared camera |
| Fans and power | Fan modes, your own fan curve, and the power limits Windows uses, with [PanelFirmware](Drivers/PanelFirmware) |
| Battery and sleep | Closing the lid sleeps, opening it wakes |
| USB-A and USB-C | A monitor works on one of the two USB-C ports |
| Thunderbolt 3 | Devices other than graphics cards |

Not tried on Tahoe yet: FN keys, combo jack, pen, a monitor on USB-C, AirDrop, and Continuity Camera.

**Older macOS.** Monterey, Big Sur, and Catalina worked with earlier versions of this EFI. Their settings are still here but untested with this update. There is no Wi-Fi driver for Sequoia.

### What does not work

- **NVIDIA RTX 3070 and the HDMI port.** macOS has no driver for the card, and the port is wired to it. The card is switched off to save power. [UEFIGraphicsFB](https://github.com/acidanthera/UEFIGraphicsFB) could give a picture on HDMI without acceleration.
- **Ambient light sensor**, so the brightness does not adjust by itself.
- **Graphics cards on Thunderbolt.** They need more work on the SSDT and DROM.

## Install

1. Keep a copy of your old EFI folder.
2. Copy `EFI` to the EFI partition of a USB stick.
3. Create your own serial numbers for `MacBookPro16,1` with [GenSMBIOS](https://github.com/corpnewt/GenSMBIOS). Put them into `PlatformInfo > Generic` in `config.plist`. The ones in the file are the same for everyone who downloads it.
4. For sound on Tahoe, [add SimpleHDA](Drivers/README.md#sound-on-tahoe).
5. If you have the i7-10870H, change the power limits in [PanelFirmware](Drivers/PanelFirmware) or turn that driver off.
6. Start from the stick. When everything works, copy the folder to the EFI partition of the internal disk.
7. Build the [apps](Software) you want.

These older guides show how to install macOS itself:

- [InsanelyMac: ASUS ZenBook Pro Duo 15 OLED UX582](https://www.insanelymac.com/forum/topic/349049-guide-asus-zenbook-pro-duo-15-oled-ux582/)
- [tonymacx86: the same laptop with Big Sur](https://www.tonymacx86.com/threads/guide-asus-zenbook-pro-duo-15-oled-ux582-opencore.315661/)

### HiDPI on the ScreenPad Plus

These steps are for Ventura:

1. Turn HiDPI on with [one-key-hidpi](https://github.com/xzhih/one-key-hidpi).
2. Choose the resolution with [RDM](https://github.com/avibrazil/RDM) or SwitchResX.

Only 2560x733 and 2048x587 work in Ventura. 1920x550 is gone. The native resolution is 3840x1100.

## Before a macOS update

1. Turn off automatic updates, so that you can prepare each one.
2. Set `BTLEAdvFixup.kext` and `BlueToolFixup-Tahoe.kext` to off in `config.plist` and restart. Both change Bluetooth's program in memory, and an update that checks the file [can fail](https://github.com/retropineaple/ForbiddenItlwm/blob/main/docs/INSTALL.md#before-a-macos-update).
3. Install the update and turn them on again.
4. If you use HelloID, set it up again in its window.

AirDrop needs a Wi-Fi driver that [knows the new macOS build](https://github.com/retropineaple/ForbiddenItlwm/blob/main/docs/TESTED-HARDWARE.md#macos-builds). Several drivers stop at macOS 26 on purpose, so macOS 27 will need a new version of this EFI.

## Hardware

| Component | Model |
|---|---|
| Processor | Intel Core i9-10980HK (variant: i7-10870H) |
| Graphics | Intel UHD Graphics 630, NVIDIA RTX 3070 Laptop |
| Memory | 32 GB DDR4L 2933 MHz (variant: 16 GB) |
| Disk | Samsung PM981A 1 TB M.2 SSD (replacement needed) |
| Main screen | 15.6", 3840x2160 OLED, touch ELAN9008 (`04F3:2C56`) |
| ScreenPad Plus | 14", 3840x1100 IPS, touch ELAN9009 (`04F3:2C23`) |
| Trackpad | ELAN1406 (`04F3:3101`) |
| Pen | ASUS Pen SA201H |
| Camera | Windows Hello HD camera with infrared |
| Sound | Realtek ALC294 |
| Wi-Fi and Bluetooth | Intel AX201, Wi-Fi 6 and Bluetooth 5.0 |
| Ports | 1 USB-A 3.2 Gen 2, 2 Thunderbolt 3, 1 HDMI 2.1, 1 combo jack, power |
| Battery | 92 Wh, 15.48 V, 5810 mAh |

## Support this project

If this guide helped you, you can buy me a coffee through PayPal or crypto. It helps me keep this repo up to date.

<p>
<a href="https://www.paypal.com/donate/?hosted_button_id=YK65DJNB4UK2L">
         <img alt="Paypal" src="images/PayPal.png"
          height="140"></a><br>
<a href="https://www.paypal.com/donate/?hosted_button_id=YK65DJNB4UK2L">Donate with PayPal</a></p>

<p>BTC Address: 1jUMQVzq9e64erkytLYuD1LTt7nMkAFXs<br>
ETH Address: 0x09bbd23a1fe39cc70aba2232dcd9d1aa64a3fb2d<br>
SOL Address: HPrnqBfDArW3xcQqGZZ1Y51QSbJMFtoVtmtnufySqynD<br>
ADA Address: Ae2tdPwUPEZMsWbd5xpjBD9rvurtkdPq4p7mPZMsmbcbTR1wAhsYkGVMGza</p>

## Credits

- Apple for macOS
- [acidanthera](https://github.com/acidanthera) for OpenCore and most kexts
- atrslb for many things I couldn't achieve
- gvkt for ScreenPad VoodooI2C fix
- Qonfused for developing and maintaining the project
- [wern-apfel (as he complained here)](https://github.com/hieplpvip/AsusSMC/issues/108#issuecomment-1422929407) for some SSDTs for Qonfused's work
- Rehabman
- [OpenIntelWireless](https://github.com/OpenIntelWireless) and [retropineaple](https://github.com/retropineaple/ForbiddenItlwm) for the Intel Wi-Fi and Bluetooth drivers
- [instinct457](https://github.com/instinct457/AuxDim) for AuxDim
- [laobamac](https://github.com/laobamac/SimpleHDA) for SimpleHDA
- [TomHeaven](https://github.com/TomHeaven/HoRNDIS) for HoRNDIS
- [VoodooI2C](https://github.com/VoodooI2C) for the trackpad and touchscreen drivers
- [hieplpvip](https://github.com/hieplpvip/AsusSMC) for AsusSMC
- Many others

## License

This repo is under the [GNU GPL v3](LICENSE). Any commercial use of this project without authorization is strictly prohibited. Please refer to this repository when you distribute it. The drivers in `EFI` and the patches in `Drivers` keep their own licenses.
