# Drivers

This page names the source of every enabled driver in `EFI/OC`. Each one keeps its own license.

## Changed or built from source

Numbers in the source column are pull requests or issues at the original project.

| Driver | Source | Why it differs |
|---|---|---|
| AppleALC 1.9.9 | [comet-lake-h-laptops](https://github.com/magnaprog/AppleALC/tree/comet-lake-h-laptops): master plus [999](https://github.com/acidanthera/AppleALC/pull/999) | About one start in ten had no sound device |
| WhateverGreen 1.7.2 | [comet-lake-force-wake](https://github.com/magnaprog/WhateverGreen/tree/comet-lake-force-wake): master plus [131](https://github.com/acidanthera/WhateverGreen/pull/131) | A workaround for rare graphics hangs was off for this processor |
| SMCProcessor and SMCBatteryManager 1.3.9 | [ux582/installed](https://github.com/magnaprog/VirtualSMC/tree/ux582/installed): master plus [87](https://github.com/acidanthera/VirtualSMC/pull/87), [88](https://github.com/acidanthera/VirtualSMC/pull/88), and [89](https://github.com/acidanthera/VirtualSMC/pull/89) | Wrong power and battery values, needless wakeups |
| VoodooPS2 2.3.7 | [ux582/installed](https://github.com/magnaprog/VoodooPS2/tree/ux582/installed): master plus [71](https://github.com/acidanthera/VoodooPS2/pull/71) and a timestamp for keys released at wake | A key pressed during a wake could switch the keyboard off |
| VoodooI2C 2.9.1 | [e3ac3ed](https://github.com/VoodooI2C/VoodooI2C/tree/e3ac3ed) plus [patch](patches/VoodooI2C-2.9.1.patch), sent as [606](https://github.com/VoodooI2C/VoodooI2C/pull/606) and [608](https://github.com/VoodooI2C/VoodooI2C/pull/608) | Recovers from a missed interrupt and needs far fewer of them |
| VoodooGPIO | [733dc80](https://github.com/VoodooI2C/VoodooGPIO/tree/733dc80) plus [patch](patches/VoodooGPIO-2.9.1.patch) | Interrupts were not restored after sleep. The authors have fixed this since |
| VoodooI2CHID 2.9.1 | [a478fd6](https://github.com/VoodooI2C/VoodooI2CHID/tree/a478fd6) plus [patch](patches/VoodooI2CHID-2.9.1.patch), partly sent as [92](https://github.com/VoodooI2C/VoodooI2CHID/pull/92), [93](https://github.com/VoodooI2C/VoodooI2CHID/pull/93), [94](https://github.com/VoodooI2C/VoodooI2CHID/pull/94), and [95](https://github.com/VoodooI2C/VoodooI2CHID/pull/95) | NumberPad, taps and pen on both screens, touches land on the screen you touch |
| VoodooInput 1.1.7 | [d897813](https://github.com/acidanthera/VoodooInput/tree/d897813) plus [patch](patches/VoodooInput-1.1.7.patch), sent for all touchpads as [29](https://github.com/acidanthera/VoodooInput/pull/29) | Two-finger scrolling often moved the pointer |
| IntelBluetoothFirmware 2.5.0 | [ux582/installed](https://github.com/magnaprog/IntelBluetoothFirmware/tree/ux582/installed): master plus [522](https://github.com/OpenIntelWireless/IntelBluetoothFirmware/pull/522) and the first commit of [518](https://github.com/OpenIntelWireless/IntelBluetoothFirmware/pull/518) | Bluetooth could be missing after a restart |
| ForbiddenItlwm 0.8.0 for Tahoe | [v0.8.0-alpha.2](https://github.com/retropineaple/ForbiddenItlwm/tree/v0.8.0-alpha.2) plus [ondemand](patches/ForbiddenItlwm-0.8.0-alpha.2-ondemand.patch) ([208](https://github.com/retropineaple/ForbiddenItlwm/pull/208)) and [late](patches/ForbiddenItlwm-0.8.0-alpha.2-late.patch) ([215](https://github.com/retropineaple/ForbiddenItlwm/issues/215)) | Lower ping, and a card that answers late still starts |
| ForbiddenItlwm 0.8.0 for Ventura | The same version plus [load](patches/ForbiddenItlwm-0.8.0-alpha.2-load.patch) ([206](https://github.com/retropineaple/ForbiddenItlwm/pull/206)), [ondemand](patches/ForbiddenItlwm-0.8.0-alpha.2-ondemand.patch), and [cached](patches/ForbiddenItlwm-0.8.0-alpha.2-cached.patch) ([211](https://github.com/retropineaple/ForbiddenItlwm/pull/211)) | It did not load, and sending took almost twice the processor time |
| AuxDim 0.4.0 | [main](https://github.com/instinct457/AuxDim) plus [4](https://github.com/instinct457/AuxDim/pull/4) and [5](https://github.com/instinct457/AuxDim/pull/5) | Hardware brightness of the OLED |
| AsusSMC 1.4.1 | [7c64a35](https://github.com/Qonfused/AsusSMC/tree/7c64a35) plus [patch](patches/AsusSMC-1.4.1.patch), partly sent as [117](https://github.com/hieplpvip/AsusSMC/pull/117) | Speeds of both fans, and a missing check at the start |
| HoRNDIS 9.3 | [tx-stall-and-checks](https://github.com/magnaprog/HoRNDIS/tree/tx-stall-and-checks), see [issue 10](https://github.com/TomHeaven/HoRNDIS/issues/10) | Possible crashes and stalled uploads. No phone has been tried yet |
| NVMeFix 1.1.4 | [de71dd7](https://github.com/acidanthera/NVMeFix/tree/de71dd7), unchanged | Has a memory fix that is not in a release yet |
| PanelFirmware 1.6.1 | [PanelFirmware](PanelFirmware) | New: ScreenPad brightness, fans, power limits, screens after sleep |
| SpeakerInit.efi | [SpeakerInit](SpeakerInit) | New: Windows can leave the speakers switched off, and this turns them on before macOS starts |
| AirportItlwm 2.4.0 for Ventura, off | [ux582/installed](https://github.com/magnaprog/itlwm/tree/ux582/installed) | Replaced by ForbiddenItlwm |
| RTCMemoryFixup 1.0.7, off | [fix-excluded-write](https://github.com/magnaprog/RTCMemoryFixup/tree/fix-excluded-write): master plus [3](https://github.com/acidanthera/RTCMemoryFixup/pull/3) | A blocked write read the wrong address |

## Official releases

| Driver | Use |
|---|---|
| [Lilu](https://github.com/acidanthera/Lilu) 1.7.2 | Needed by most other drivers |
| [VirtualSMC](https://github.com/acidanthera/VirtualSMC) 1.3.8 | The controller chip of a Mac |
| [CPUFriend](https://github.com/acidanthera/CPUFriend) 1.3.0 | Processor power settings, from `CPUFriendDataProvider.kext` |
| [CpuTscSync](https://github.com/acidanthera/CpuTscSync) 1.1.2 | Keeps the clocks of the cores in step |
| [RestrictEvents](https://github.com/acidanthera/RestrictEvents) 1.1.6 | macOS updates in System Settings |
| [BlueToolFixup](https://github.com/acidanthera/BrcmPatchRAM) 2.7.2 for Tahoe, 2.6.9 before | Bluetooth with macOS's own driver |
| [BTLEAdvFixup](https://github.com/retropineaple/ForbiddenItlwm) 0.9.15 | AirDrop over Bluetooth, on Tahoe and Ventura |
| [AirportItlwm](https://github.com/OpenIntelWireless/itlwm) 2.3.0 | Wi-Fi for the older versions of macOS and Sonoma |
| [IntelBluetoothInjector and IntelBTPatcher](https://github.com/OpenIntelWireless/IntelBluetoothFirmware) 2.4.0 | Bluetooth on older versions of macOS |
| [XHCI-unsupported](https://github.com/RehabMan/OS-X-USB-Inject-All) 0.9.2 | The USB controller of this chipset |
| `USBPorts.kext` | The USB port map of this laptop |

`AudioDxe`, `OpenCanopy`, `OpenHfsPlus`, `OpenRuntime`, and `CleanNvram` belong to [OpenCore 1.0.8](https://github.com/acidanthera/OpenCorePkg/releases/tag/1.0.8). `modGRUBShell` is from [grub-mod-setup_var](https://github.com/datasone/grub-mod-setup_var).

## Sound on Tahoe

macOS 26 needs [SimpleHDA 1.0.3](https://github.com/laobamac/SimpleHDA/releases/tag/v1.0.3) for sound. It has no license, so it is not in this repo. Put `SimpleHDA.kext` into `EFI/OC/Kexts` and enable its entry in `config.plist`. Keep AppleALC on, since it gives the sound controller its id.

## Boot arguments for this laptop

| Argument | Use |
|---|---|
| `-auxdimintel auxdimmaxnits=528 auxdimminnits=10` | Brightness of the OLED, from 10 to 528 nits |
| `igfxonln=1 igfxonlnfbs=0x3` | Keeps the two built-in screens connected, and only those |
| `-asussmcrawfan asussmcfans=2` | Reads both fans |
| `ps2kbdonly=1` | Does not wait for a PS/2 mouse after sleep |
| `-itlawdlondemand` | Listens for AirDrop only while macOS asks for it |
| `-btleadv` | Turns on BTLEAdvFixup, which AirDrop needs |
