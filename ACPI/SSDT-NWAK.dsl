/*
 * Wake wrapper. BIOS 305 calls NWAK with the sleep state, and OpenCore renames the original method to XWAK.
 * The first version took no argument, so another system started through OpenCore lost the state and could stop
 * before the rest of _WAK. macOS keeps skipping the original, which only restores PCI memory attributes.
 */
DefinitionBlock ("", "SSDT", 2, "UX582", "NWAK", 0x00000002)
{
    External (_SB.PCI0, DeviceObj)
    External (_SB.PCI0.LPCB.EC0.ST9E, MethodObj)    // 3 Arguments
    External (_SB.PCI0.XWAK, MethodObj)    // 1 Arguments
    External (FNKL, IntObj)
    External (KFSK, IntObj)
    External (RMD1._INI, MethodObj)    // 0 Arguments

    Scope (\_SB)
    {
        If (_OSI ("Darwin"))
        {
            If ((KFSK == Zero))
            {
                \_SB.PCI0.LPCB.EC0.ST9E (0x3C, 0xFF, 0x04)
            }
        }
    }

    Method (\_SB.PCI0.NWAK, 1, NotSerialized)
    {
        If (_OSI ("Darwin"))
        {
            If ((KFSK == Zero))
            {
                \_SB.PCI0.LPCB.EC0.ST9E (0x3C, 0xFF, 0x04)
                FNKL = Zero // SSDT-ATKD's own copy of the Fn lock
            }

            If (CondRefOf (\RMD1._INI))
            {
                \RMD1._INI () // SSDT-DDGPU: the firmware powers the NVIDIA GPU again on resume
            }
        }
        Else
        {
            XWAK (Arg0)
        }
    }
}
