// Windows sleeps this laptop in S0, so the firmware leaves waking on lid open switched off for S3. EC register 0x3B bit 1
// switches it on. EC0W sets the bit again after each wake when WOLO is set, so set both here. The lid also needs _PRW on
// the EC's GPE, because the firmware never lists it as a wake source.
DefinitionBlock ("", "SSDT", 2, "UX582", "LIDWAKE", 0x00000001)
{
    External (_SB.WOLO, FieldUnitObj)
    External (_SB.PCI0.LPCB.EC0.LID, DeviceObj)
    External (_SB.PCI0.LPCB.EC0.ST9E, MethodObj)

    If (_OSI ("Darwin"))
    {
        Scope (\_SB.PCI0.LPCB.EC0.LID)
        {
            Name (_PRW, Package () { 0x27, 0x03 })
        }

        \_SB.WOLO |= One
        \_SB.PCI0.LPCB.EC0.ST9E (0x3B, 0x02, 0x02)
    }
}
