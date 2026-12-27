# ASUS-ZenBook-Pro-Duo-15-OLED-UX582-Hackintosh
Hackintosh installation guide for ASUS ZenBook Pro Duo 15 OLED UX582

<p>
<img src="https://raw.githubusercontent.com/shiecldk/ASUS-ZenBook-Pro-Duo-15-OLED-UX582-Hackintosh/main/images/UX582.png" alt="UX582" class="center"></p>

## What's included
| Folder | Content |
| ----------- | ----------- |
| `EFI` | OpenCore 1.0.8 (DEBUG build) with the settings, drivers, and ACPI tables |
| [Drivers](Drivers) | Source and patches of every driver that is not an official release |
| [ACPI](ACPI) | Source of the changed ACPI tables |
| [Software](Software) | Optional apps for the ScreenPad, the fans, the camera, and power readings |

The drivers and settings were tested on a UX582LR with the i9-10980HK, BIOS 305, and macOS Tahoe 26.7.5. Before that, almost the same files ran on Ventura 13.7.8. The settings for older versions of macOS are still there, but have not been tried with this update. There is no Wi-Fi driver for Sequoia.


## Before the first start
1. Create your own serial numbers for `MacBookPro16,1` with [GenSMBIOS](https://github.com/corpnewt/GenSMBIOS) and put them into `PlatformInfo > Generic` in `config.plist`. The ones in the file are the same for everyone who downloads it.
2. For sound on Tahoe, [add SimpleHDA](Drivers/README.md#sound-on-tahoe).
3. If you have the i7-10870H, change the power limits in [PanelFirmware](Drivers/PanelFirmware) or turn that driver off.
4. Keep a copy of your old EFI folder and try this one from a USB stick first.

Before a macOS update, turn off `BTLEAdvFixup.kext` and `BlueToolFixup-Tahoe.kext` and restart. Both change Bluetooth's program in memory, and an update that checks the file [can fail](https://github.com/retropineaple/ForbiddenItlwm/blob/main/docs/INSTALL.md#before-a-macos-update). Turn them on again afterwards.


## License
This repo is protected by GNU GPL license. Any commercial use of this project without authorization is strictively prohabited. Please refer to this repository when making any distribution.


## External Guide
<p>
<a href="https://www.insanelymac.com/forum/topic/349049-guide-asus-zenbook-pro-duo-15-oled-ux582/">macOS Installation Guide on InsanelyMac</a><br>
<a href="https://www.tonymacx86.com/threads/guide-asus-zenbook-pro-duo-15-oled-ux582-opencore.315661/">macOS Big Sur Installation Guide on Tonymacx86</a></p>


## Spec
| Component | Brand |
| ----------- | ----------- |
| CPU | Intel Core i9-10980HK (varient: Intel Core i7-10870H) |
| iGPU | Intel UHD Graphics 630 |
| dGPU | Nvidia RTX 3070 (won't work; disabled to save battery; could be enabled with <a href="https://github.com/acidanthera/UEFIGraphicsFB"> UEFIGraphicsFB.kext </a> for HDMI port without graphics acceleration) |
| Audio | Realtek ALC294 |
| Ram | 32GB DDR4L 2933 MHz (varient: 16GB DDR4L 2933 MHz) |
| Wifi + Bluetooth | Intel AX201 Wifi 6, Bluetooth 5.0 |
| Storage | Samsung PM981A 1TB M.2 SSD (replacement needed) |
| Camera | Windows Hello HD Camera with IR |
| Trackpad | ELAN1406, 04F3:3101 |
| Display | 15.6" (3840x2160) OLED; 14" (3840x1100) IPS ScreenPad Plus |
| Touch Screen| ELAN9008, \_SB.PCI0.I2C1.TPL0, 04F3:2C56; ELAN9009, \_SB.PCI0.I2C1.TPL1, 04F3:2C23 |
| Stylus | ASUS Pen SA201H  |
| Ports | 1x USB 3.2 Gen 2 Type-A; 2x Thunderbolt 3; 1x HDMI 2.1; 1x 3.5mm Combo Audio Jack; 1x DC-in |
| Battery | 92Wh 15.48v 5810mAh |


## ToDo List
- [ ] Brightness auto adjustment with ambient sensor
- [ ] Thunderbolt 3 for eGPU (need more SSDT and DROM patches)


## Current progress

### What's working
- [x] macOS Tahoe
- [x] macOS Ventura
- [x] macOS Monterey, Big Sur, and Catalina (with earlier versions of this EFI)
- [x] Intel UHD Graphics 630, with H.264 and HEVC in hardware
- [x] Intel WiFi 6 (speed could be slow on some very few routers)
- [x] Intel bluetooth
- [x] Internal stereo speaker (Tahoe needs [SimpleHDA](Drivers/README.md#sound-on-tahoe))
- [x] Internal microphone
- [x] Combo audio jack
- [x] Camera
- [x] Battery indication
- [x] CPU SpeedStep
- [x] Main touchscreen
- [x] Secondary ScreenPad Plus
- [x] Brightness control of both screens in hardware (the ScreenPad Plus with [ScreenPad Workspace](Software/ScreenPadWorkspace))
- [x] Stylus pen (works on both screens without sense of pressure)
- [x] Keyboard
- [x] Trackpad (GPIO mode)
- [x] NumberPad (hold the top right corner of the trackpad for 1.5 seconds)
- [x] FN keys for volume, brightness, keyboard backlight, and enable/disable trackpad
- [x] Keys for the fans and the ScreenPad Plus (the camera key and the window swap key need [ScreenPad Workspace](Software/ScreenPadWorkspace))
- [x] Fan modes and fan curves
- [x] USB 3.2 Gen2 Type-A
- [x] USB 3 Type-C
- [x] USB 3 Type-C to DP/HDMI (only one port works due to macOS restriction)
- [x] Thunderbolt 3 (only non-eGPU devices work for now)
- [x] Power adaptor
- [x] Sleep/wake, also by closing and opening the lid
- [x] iCloud
- [x] Continuity

Not tried on Tahoe yet: FN keys, combo audio jack, stylus pen, a monitor on USB-C, AirDrop, and Continuity Camera.

### What's not working for now
- [ ] Nvidia RTX 3070 (won't work due to no driver in macOS)
- [ ] HDMI port (routed to Nvidia RTX 3070; same as above)
- [ ] Ambient light sensor
- [ ] Thunderbolt eGPU (WIP; need to work with DROM and SSDT)

## HiDPI on ScreenPad Plus in macOS Ventura
To enable HiDPI on the ScreenPad Plus in macOS Ventura:

1. Use [one-key-hidpi](https://github.com/xzhih/one-key-hidpi) to enable HiDPI.
2. Use either [RDM](https://github.com/avibrazil/RDM) or SwitchResX to switch to HiDPI resolutions.

Note: In macOS Ventura, only 2560x733 and 2048x587 HiDPI resolutions are currently working on the ScreenPad Plus. The previously functional 1920x550 (HiDPI) resolution is no longer available. The native resolution remains 3820x1100.


## Support this Project
If you like this guide, please consider donating me through PayPal or crypto. Developement of this hackintosh consumes a lof of time. You can contribute to this project by buying me a cup of coffee to keep this repo up-to-date.

<p>
<a href="https://www.paypal.com/donate/?hosted_button_id=YK65DJNB4UK2L">
         <img alt="Paypal" src="https://raw.githubusercontent.com/shiecldk/ASUS-ZenBook-Pro-Duo-15-OLED-UX582-Hackintosh/main/images/PayPal.png"
          height="140"></a><br>
<a href="https://www.paypal.com/donate/?hosted_button_id=YK65DJNB4UK2L">Donate with PayPal</a></p>

<p>BTC Address: 1jUMQVzq9e64erkytLYuD1LTt7nMkAFXs<br>
ETH Address: 0x09bbd23a1fe39cc70aba2232dcd9d1aa64a3fb2d<br>
SOL Address: HPrnqBfDArW3xcQqGZZ1Y51QSbJMFtoVtmtnufySqynD<br>
ADA Address: Ae2tdPwUPEZMsWbd5xpjBD9rvurtkdPq4p7mPZMsmbcbTR1wAhsYkGVMGza</p>


## Credits
- Apple for macOS
- acidanthera for OpenCore and most kexts
- atrslb for many things I couldn't achieve
- gvkt for ScreenPad VoodooI2C fix
- Qonfused for developing and maintaining the project
- [wern-apfel (as he complained here)](https://github.com/hieplpvip/AsusSMC/issues/108#issuecomment-1422929407) for some SSDTs for Qonfused's work
- Rehabman
- OpenIntelWireless and retropineaple for the Intel Wi-Fi and Bluetooth drivers
- instinct457 for AuxDim
- laobamac for SimpleHDA
- TomHeaven for HoRNDIS
- Many others
