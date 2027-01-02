/*
 * Touchpad interrupt. OpenCore makes ETPD._CRS return SBFG instead of SBFI.
 * macOS gets GPIO pin 0x57 and the pad is handed to its driver. Other systems keep the interrupt BIOS 305 gives them.
 */
DefinitionBlock ("", "SSDT", 2, "UX582", "ETPD", 0x00000001)
{
    External (_SB.PCI0.I2C1.ETPD, DeviceObj)
    External (_SB.SHPO, MethodObj)    // 2 Arguments

    Scope (\_SB.PCI0.I2C1.ETPD)
    {
        Name (GPIN, ResourceTemplate ()
        {
            GpioInt (Level, ActiveLow, ExclusiveAndWake, PullDefault, 0x0000,
                "\\_SB.PCI0.GPI0", 0x00, ResourceConsumer, ,
                )
                {
                    0x0057
                }
        })
        Name (APIN, ResourceTemplate ()
        {
            Interrupt (ResourceConsumer, Level, ActiveHigh, Exclusive, ,, )
            {
                0x0000005F,
            }
        })
        Method (SBFG, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Return (GPIN)
            }

            Return (APIN)
        }

        Method (_INI, 0, NotSerialized)  // _INI: Initialize
        {
            If (_OSI ("Darwin"))
            {
                \_SB.SHPO (0x03020017, One)
            }
        }
    }
}
