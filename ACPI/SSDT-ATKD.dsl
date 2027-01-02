/*
 * UX582LR dedicated and Fn keys under macOS. Other systems keep the BIOS handlers.
 * Pair with the config.plist renames of _QD5, _Q0D, _Q0E, _Q0F, _Q12, _Q17, _Q18, _Q30, _Q31, _Q32 and _Q73 to XQxx.
 */
DefinitionBlock ("", "SSDT", 2, "UX481", "ATKD", 0x00000000)
{
    External (_SB_.ATKD, DeviceObj)
    External (_SB_.ATKD.IANE, MethodObj)    // 1 Arguments
    External (_SB_.KBLV, IntObj)
    External (_SB_.PCI0.LPCB.EC0_, DeviceObj)
    External (_SB_.PCI0.LPCB.EC0_.SPSW, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.ST9E, MethodObj)    // 3 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ0D, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ0E, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ0F, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ12, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ17, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ18, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ30, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ31, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ32, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQ73, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.EC0_.XQD5, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPCB.PS2K, DeviceObj)

    Name (FNKL, Zero)
    Name (DKLV, One)
    Scope (_SB.PCI0.LPCB.EC0)
    {
        Method (_QD5, 0, Serialized)
        {
            If (_OSI ("Darwin"))
            {
                If ((FNKL == Zero))
                {
                    Local0 = 0x08
                    FNKL = One
                    Notify (\_SB.ATKD, 0x4E)
                }
                Else
                {
                    Local0 = 0x04
                    FNKL = Zero
                    Notify (\_SB.ATKD, 0x4F)    // Only here: the ASUS service uses 0x4E for both
                }

                ST9E (0x3C, 0xFF, Local0)
            }
            Else
            {
                XQD5 ()
            }
        }

        Method (_Q0E, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                \_SB.ATKD.IANE (0x20)
            }
            Else
            {
                XQ0E ()
            }
        }

        Method (_Q0F, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                \_SB.ATKD.IANE (0x10)
            }
            Else
            {
                XQ0F ()
            }
        }

        Method (_Q0D, 0, Serialized)
        {
            If (_OSI ("Darwin"))
            {
                Switch (ToInteger (KBLV))
                {
                    Case (Zero)
                    {
                        DKLV = Zero
                    }
                    Case (0x0F)
                    {
                        DKLV = One
                    }

                }

                If ((DKLV == One))
                {
                    \_SB.ATKD.IANE (0xC5)
                }
                Else
                {
                    \_SB.ATKD.IANE (0xC4)
                }
            }
            Else
            {
                XQ0D ()
            }
        }

        // PanelFirmware passes these notifications to Workspace, which acts on them and shows the result.
        Method (_Q12, 0, NotSerialized)  // Fn+F6, touchpad
        {
            If (_OSI ("Darwin"))
            {
                \_SB.ATKD.IANE (0x6B)    // AsusSMC switches the touchpad
                Notify (\_SB.ATKD, 0x6B)
            }
            Else
            {
                XQ12 ()
            }
        }

        Method (_Q17, 0, NotSerialized)  // Fn+F10, camera
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.ATKD, 0x85)
            }
            Else
            {
                XQ17 ()
            }
        }

        Method (_Q18, 0, NotSerialized)  // Fn+F12, MyASUS in Windows
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.ATKD, 0x86)
            }
            Else
            {
                XQ18 ()
            }
        }

        // PanelFirmware steps the fan through its four levels and tells Workspace, which shows the new one.
        // AsusSMC only reads its queue on 0xFF.
        Method (_Q30, 0, NotSerialized)  // Fan key, native event 0x9D
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.ATKD, 0x9D)
            }
            Else
            {
                XQ30 ()
            }
        }

        Method (_Q73, 0, NotSerialized)  // Fan key, native event 0x9D
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.ATKD, 0x9D)
            }
            Else
            {
                XQ73 ()
            }
        }

        Method (_Q31, 0, Serialized)
        {
            If (_OSI ("Darwin"))
            {
                // VoodooPS2 sends 0x03xx as a press and release. 0x69 is F18, which Workspace registers.
                Notify (\_SB.PCI0.LPCB.PS2K, 0x0369)
            }
            Else
            {
                XQ31 ()
            }
        }

        Method (_Q32, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                SPSW ()
                Notify (\_SB.ATKD, 0x6A)
            }
            Else
            {
                XQ32 ()
            }
        }
    }
}
