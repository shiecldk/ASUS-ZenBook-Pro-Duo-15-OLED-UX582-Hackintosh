# PanelFirmware

A driver for the UX582LR with BIOS 305. It runs next to AsusSMC and adds what AsusSMC does not have:

- ScreenPad brightness
- fan modes, full speed, and your own fan curve
- the processor's power limits for each fan mode
- screens that wake without a green flash or a white line
- processor and graphics values for [PowerGadget](../../Software/PowerGadget)

[ScreenPad Workspace](../../Software/ScreenPadWorkspace) has the controls for brightness and fans.

**It writes to the embedded controller of the UX582LR, so do not load it on another laptop.** The power limits are for the i9-10980HK. ASUS gives the i7 less, from 46 W in Standard and from 70 W in Performance. If you have the i7, change `Watts` in `limitPower()` first.

## Properties

| Property | Use |
|---|---|
| `ScreenPadLevel` | 10 to 255. Lower values are refused so that the screen stays readable |
| `FanMode` | 0 Standard, 1 Quiet, 2 Performance |
| `FanFullSpeed` | `true` runs both fans at full speed, `false` ends it |
| `FanCurve` | 32 bytes, see [Fans](#fans) |
| `Refresh` | Reads `ScreenPadPower`, `ScreenPadLevel`, `FanMode`, `FanRPM`, `Fan2RPM`, and `FanTemperature` again |

These are read only: `FanCustom` (whether a curve is running), `PowerSustained` and `PowerBurst` in watts, `GraphicsMHz`, and `ProcessorRegisters`. `ioreg` does not list the last two, so programs ask for them by name.

Only root and the person logged in at the laptop can set anything. The driver reads back every write.

## Screens after sleep

| Moment | macOS alone | With this driver |
|---|---|---|
| OLED wakes | Its light comes 0.9 to 1.4 s before the picture, a green flash | The light waits for the picture |
| ScreenPad wakes | Its light comes before the picture | The same |
| OLED goes to sleep | 3 ms between light and picture, a white line | 200 ms, as the display table in the BIOS asks |
| OLED powers on after sleep | 0.37 or 1.03 s | 0.24 s |

Both screens light up after 10 seconds at the latest. If the ScreenPad stays dark, press its key.

## Fans

The controller runs each fan from a table of eight steps. ASUS has one table per mode, ending at 2300 RPM in Quiet, 3400 in Standard, and 5500 in Performance. The fan key goes through Quiet, Standard, Performance, full speed, and your last curve. It also works at the login window.

A curve is eight temperatures in C and eight speeds in hundreds of RPM for the left fan, then the same for the right one. The driver writes it into the controller, which follows it even if macOS hangs.

- Temperatures go from 30 to 95 C and speeds from 1500 to 5500 RPM. No step may be lower than the one before it.
- At 80 C both fans must run at 2300 RPM or more.
- Below the first step the fan stands still.
- Another mode or full speed ends the curve. Sleep does not.
- A restart or shutdown brings ASUS's table back, so Windows and Linux start with it.

ASUS's tables also keep the fans off until the board is warm. A curve leaves that out. The driver switches it off while macOS starts too, because the processor reached 92 C with both fans standing still.

## Processor power

In Windows, ASUS sets the power limits together with the fan mode. macOS stayed at 45 W.

| Mode | Sustained | Burst |
|---|---|---|
| Quiet | 35 W | 45 W |
| Standard | 51 W | 80 W |
| Performance, full speed | 100 W | 135 W |

The values come from the thermal table in the BIOS. With all cores busy and the laptop warm, the same work took about 6% less time in Standard than at 45 W. The processor still slows down at 92 C. The driver leaves the limits alone if they are locked or if the processor is not a 45 W model.

## Registers

`ProcessorRegisters` has 139 numbers of 64 bits. The list is fixed, and no program can write to them.

| Number | Register | What it holds |
|---|---|---|
| 0 | `0x1A2` | Highest temperature (bits 23:16), and how far below it the processor slows down (29:24) |
| 1 | `0x1B1` | Package temperature, counted down from the highest (22:16), and whether it is slowing down (0) |
| 2 | `0x1B2` | Temperatures at which the package raises an interrupt |
| 3 | `0x614` | Design power |
| 4 | `0x610` | Power limits |
| 5 | `0x64D` | Energy of the whole laptop, on models that measure it |
| 6 | `MCHBAR 0x59A0` | Power limits again. The processor follows the lower ones |
| 7 | `MCHBAR 0x5998` | Highest graphics clock (7:0), in steps of 50 MHz |
| 8 | `MCHBAR 0x5948` | Graphics clock now (25:17), in steps of 16.67 MHz |
| 9 | Graphics `0xA008` | Graphics clock macOS asked for (31:23), in the same steps |
| 10 | | Register of the clock requests below, `0x774` or `0x199` |
| 11 + 2 n | `0x19C` | Temperature of thread n, like number 1 |
| 12 + 2 n | see 10 | Clock macOS asked for on thread n |

They are described in volume 4 of Intel's [manual](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html) and volume 2 of the [datasheet](https://cdrdv2-public.intel.com/615212/615212-003.pdf).

iStat Menus 6 looks for the driver class of Intel Power Gadget before it asks for clocks. PanelFirmware has an empty class with that name, so Intel's driver cannot load beside it.

## Build

```sh
git clone https://github.com/acidanthera/MacKernelSDK ~/MacKernelSDK
SDK=~/MacKernelSDK bash build.sh ~/Desktop
```

Load it after AsusSMC with `MinKernel` 22.0.0 and `MaxKernel` 25.99.99. It was tested on macOS 13.7.8 and 26.7.5, not on 14 or 15.
