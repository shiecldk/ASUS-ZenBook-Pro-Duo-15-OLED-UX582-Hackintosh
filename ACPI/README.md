# ACPI

These tables belong to the UX582LR with BIOS 305. Do not use them with another laptop or BIOS without checking the names and offsets.

## Changed for this laptop

The sources are in this folder. `iasl FILE.dsl` compiles them.

| Table | Use |
|---|---|
| SSDT-ATKD | Function keys: touchpad, camera, F12, fan, ScreenPad, Fn lock, and keyboard light. The Task Swap key sends F18 |
| SSDT-DDGPU | Turns the NVIDIA card off. Clears an error that kept both fans at full speed after a restart from Windows or Linux |
| SSDT-ETPD | Gives the trackpad its real interrupt, GPIO pin 0x57, in place of polling |
| SSDT-LidWake | Opening the lid wakes the laptop |
| SSDT-NWAK | Turns the NVIDIA card off again after each wake, since the BIOS powers it up |
| SSDT-SPLC | The ScreenPad key turns the screen back on at its last brightness |

## The other enabled tables

`iasl -d FILE.aml` turns the file in `EFI/OC/ACPI` back into readable source.

| Table | Use |
|---|---|
| SSDT-KBLC | Keyboard backlight |
| SSDT-PNLF | Backlight device that macOS looks for |
| SSDT-OC-XOSI | Answers the BIOS as Windows does, so that macOS gets the same devices |
| SSDT-GPRW | Stops devices from waking the laptop right after it goes to sleep |
| SSDT-PLUG | Power management of the processor |
| SSDT-EC-USBX | USB power, also during sleep |
| SSDT-RHUB | Hides the BIOS's USB ports, so that macOS uses the map in `USBPorts.kext` |
| SSDT-AWAC | Turns the classic clock on in place of the newer one, which macOS cannot use |
| SSDT-TB3, SSDT-DTGP | Thunderbolt 3. DTGP is a helper |
| SSDT-ARTC, DMAC, FWHD, PMCR, SBUS-MCHC, XSPI | Devices that a real Mac has |

ATKD, SPLC, and KBLC come from [Qonfused's UX481 EFI](https://github.com/Qonfused/ASUS-ZenBook-Duo-14-UX481-Hackintosh). ARTC and FWHD are from [OC-Little-Translated](https://github.com/5T33Z0/OC-Little-Translated), and RHUB is from [Dortania's ACPI guide](https://github.com/dortania/Getting-Started-With-ACPI).

## Renames in `config.plist`

A table can only replace a method of the BIOS after OpenCore has renamed the original.

| Rename | For |
|---|---|
| `_Q0D`, `_Q0E`, `_Q0F`, `_Q12`, `_Q17`, `_Q18`, `_Q30`, `_Q31`, `_Q32`, `_Q73`, `_QD5` | The keys in SSDT-ATKD |
| `SBFI` to `SBFG` in the trackpad's `_CRS` | SSDT-ETPD |
| `NWAK` | SSDT-NWAK |
| `GPRW` | SSDT-GPRW |
| `_OSI` | SSDT-OC-XOSI |
| `SAT0`, `HDAS`, `HECI`, `MEI` | Names that macOS expects |
