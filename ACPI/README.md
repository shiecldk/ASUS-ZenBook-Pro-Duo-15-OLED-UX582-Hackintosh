# ACPI sources

These tables were changed or added for BIOS 305 of the UX582LR. Do not use them with another laptop or BIOS without checking the names and offsets. `iasl FILE.dsl` compiles them.

| Table | Use |
|---|---|
| SSDT-ATKD | Function keys: touchpad, camera, F12, fan, ScreenPad, Fn lock, and keyboard light. The Task Swap key sends F18 |
| SSDT-DDGPU | Turns the NVIDIA card off. Clears an error that kept both fans at full speed after a restart from Windows or Linux |
| SSDT-ETPD | Gives the trackpad its real interrupt, GPIO pin 0x57, in place of polling |
| SSDT-LidWake | Opening the lid wakes the laptop |
| SSDT-NWAK | Turns the NVIDIA card off again after each wake, since the BIOS powers it up |
| SSDT-SPLC | The ScreenPad key turns the screen back on at its last brightness |
| SSDT-ALC294 | Speaker settings for CodecCommander. Both are off, since SpeakerInit sets the speakers up before macOS starts |
