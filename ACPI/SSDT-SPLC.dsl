/*
 * UX582LR ScreenPad power key under macOS. EC block 0x12 reads {status, level} and 0x13 writes {selector, value}.
 */
DefinitionBlock ("", "SSDT", 2, "UX481", "SPLC", 0x00000000)
{
    External (_SB_.PCI0.LPCB.EC0_, DeviceObj)
    External (_SB_.PCI0.LPCB.EC0_.REBC, MethodObj)    // 2 Arguments
    External (_SB_.PCI0.LPCB.EC0_.WEBC, MethodObj)    // 3 Arguments

    Name (SPBL, Buffer (0x02)
    {
         0x01, 0xFF
    })
    Scope (_SB.PCI0.LPCB.EC0)
    {
        Method (SPRS, 0, Serialized)
        {
            SPBL [Zero] = One
            WEBC (0x13, 0x02, SPBL)
        }

        Method (SPSW, 0, Serialized)
        {
            If (DerefOf (SPBL [Zero]))
            {
                // Remember the level in use so that the next press restores it. Windows never goes below 10.
                Local1 = DerefOf (REBC (0x12, 0x02) [One])
                If ((Local1 >= 0x0A))
                {
                    SPBL [One] = Local1
                }

                SPBL [Zero] = Zero
                Local0 = SPBL
                Local0 [One] = 0x82
                WEBC (0x13, 0x02, Local0)
            }
            Else
            {
                SPRS ()
            }
        }

        If (_OSI ("Darwin"))
        {
            SPRS ()
        }
    }
}
