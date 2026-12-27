/*
 * CodecCommander commands for the ALC294 speaker path.
 * Windows can leave bit 10 of coefficient 0x1B clear. The codec keeps it across a
 * restart and the speakers stay silent. Linux applies the same value
 * (ALC294_FIXUP_ASUS_COEF_1B).
 */
DefinitionBlock ("", "SSDT", 1, "hack", "ALC294", 0x00000000)
{
    External (_SB_.PCI0.HDEF, DeviceObj)

    Name (_SB.PCI0.HDEF.RMCF, Package ()
    {
        "CodecCommander", Package ()
        {
            "Custom Commands", Package ()
            {
                Package () { },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x05, 0x00, 0x0F }, // coefficient 0x0F
                    "On Init", ">y",
                    "On Sleep", ">y",
                    "On Wake", ">y"
                },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x04, 0x77, 0x74 },
                    "On Init", ">y",
                    "On Sleep", ">n",
                    "On Wake", ">y"
                },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x05, 0x00, 0x45 }, // coefficient 0x45
                    "On Init", ">y",
                    "On Sleep", ">y",
                    "On Wake", ">y"
                },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x04, 0x52, 0x89 },
                    "On Init", ">y",
                    "On Sleep", ">n",
                    "On Wake", ">y"
                },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x05, 0x00, 0x1B }, // coefficient 0x1B
                    "On Init", ">y",
                    "On Sleep", ">y",
                    "On Wake", ">y"
                },
                Package ()
                {
                    "Command", Buffer () { 0x02, 0x04, 0x4E, 0x4B },
                    "On Init", ">y",
                    "On Sleep", ">n",
                    "On Wake", ">y"
                }
            },
            "Send Delay", 0x64,
            "Sleep Nodes", ">n",
            "Update Nodes", ">n"
        }
    })
}
