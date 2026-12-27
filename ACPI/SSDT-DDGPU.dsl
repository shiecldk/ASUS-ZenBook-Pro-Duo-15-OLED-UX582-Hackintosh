/*
 * Turns the NVIDIA GPU off for macOS, which has no driver for it, at startup and, through SSDT-NWAK, after each wake.
 *
 * While the fan controller believes the GPU is on, it reads the GPU's own temperature sensor. After 30 failed reads it
 * records an error and holds both fans at full speed. Only its shutdown code clears that error. Windows and Linux tell
 * it that the GPU is on, and a restart resets the GPU but not the controller. So a restart from them into macOS could
 * leave the fans at full speed until the next shutdown. The offsets are those of BIOS 305, controller UX582LR.308.
 */
DefinitionBlock ("", "SSDT", 2, "UX582", "DDGPU", 0x00000001)
{
    External (_SB.PCI0.LPCB.EC0, DeviceObj)
    External (_SB.PCI0.LPCB.EC0.BRAD, FieldUnitObj)
    External (_SB.PCI0.LPCB.EC0.BRAH, FieldUnitObj)
    External (_SB.PCI0.LPCB.EC0.BRAI, FieldUnitObj)
    External (_SB.PCI0.LPCB.EC0.CMUT, MutexObj)
    External (_SB.PCI0.LPCB.EC0.RRAM, MethodObj)    // 2 Arguments
    External (_SB.PCI0.LPCB.EC0.WEBC, MethodObj)    // 3 Arguments
    External (_SB.PCI0.PEG0.PEGP._OFF, MethodObj)    // 0 Arguments

    Device (RMD1)
    {
        Name (_HID, "RMD10000")  // _HID: Hardware ID
        If (_OSI ("Darwin"))
        {
            Method (_INI, 0, Serialized)  // _INI: Initialize
            {
                \_SB.PCI0.LPCB.EC0.WEBC (0x08, Zero, Zero) // GPU off, sent before its power goes, as PG00._OFF does
                \_SB.PCI0.PEG0.PEGP._OFF ()
                Local0 = \_SB.PCI0.LPCB.EC0.RRAM (0xCC, 0x11) // 0x10 board sensor, 0x20 GPU sensor, 0x40 processor
                If (((Local0 & 0x70) == 0x20)) // undo the error only if no other sensor failed
                {
                    Acquire (\_SB.PCI0.LPCB.EC0.CMUT, 0xFFFF)
                    \_SB.PCI0.LPCB.EC0.BRAH = 0xC6 // the page with the fan state. The BIOS selects 0xC9 before each use
                    \_SB.PCI0.LPCB.EC0.BRAI = 0x55
                    If ((\_SB.PCI0.LPCB.EC0.BRAD == Local0)) // the same byte again, so the offsets fit this controller
                    {
                        \_SB.PCI0.LPCB.EC0.BRAD = (Local0 & 0xDC)
                        \_SB.PCI0.LPCB.EC0.BRAI = 0x10 // left fan, bit 0x40 is full speed
                        \_SB.PCI0.LPCB.EC0.BRAD &= 0xBF
                        \_SB.PCI0.LPCB.EC0.BRAI = 0x20 // right fan
                        \_SB.PCI0.LPCB.EC0.BRAD &= 0xBF
                    }

                    \_SB.PCI0.LPCB.EC0.BRAH = 0xC9
                    Release (\_SB.PCI0.LPCB.EC0.CMUT)
                }
            }
        }
    }
}
