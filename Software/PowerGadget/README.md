# Power library and PowerLog

iStat Menus and other programs read the processor's power and clocks through Intel Power Gadget. Its driver lets any program read and write processor registers and map physical memory. Intel [recommends removing it](https://www.intel.com/content/www/us/en/security-center/advisory/intel-sa-01037.html) and makes no new version.

This folder replaces the framework and the `PowerLog` command. The functions have the names from Intel's [description of the API](https://web.archive.org/web/20191230201750/https://software.intel.com/en-us/blogs/2012/12/13/using-the-intel-power-gadget-api-on-mac-os-x), so programs written for Intel's framework find this one. No code in it comes from Intel.

## Install

Uninstall Intel Power Gadget first. [PanelFirmware](../../Drivers/PanelFirmware) 1.6.0 or newer must be loaded.

```sh
clang -o /tmp/check check.c PowerGadget.c -framework IOKit -framework CoreFoundation && /tmp/check
sudo ./install.sh
```

The check takes 5 seconds, loads all threads for 2 of them, and ends with `passed`.

## PowerLog

```sh
cd "/Applications/Intel Power Gadget"
./PowerLog -duration 60 -resolution 100 -file ~/minute.csv
./PowerLog -file ~/build.csv -cmd make -C ~/project
```

The file has the 24 columns of Intel's version 3.7.0 and four more for the graphics unit. The resolution is in milliseconds, 50 by default. `-cmd` must come last, and PowerLog ends with the exit status of the command.

## Where the values come from

| Value | Source |
|---|---|
| Energy of the package, cores, graphics unit, and memory | Power statistics of the macOS kernel |
| Clock and use of each core | The same |
| Temperatures, requested clocks, power limits, graphics clock | PanelFirmware, a fixed list of registers it only reads |
| Use of the graphics unit | macOS's Intel graphics driver |
| Base clock and highest clock | The processor's own description |

`powermetrics` and this library measured the same six seconds on Ventura:

| | Two busy threads | Six busy threads |
|---|---|---|
| `powermetrics` | 32.57 W, 4290 MHz | 54.87 W, 3695 MHz |
| This library | 32.56 W, 4284 MHz | 55.43 W, 3701 MHz |

## Limits

- `ReadMSR` always returns false, and the `EnergyDriver` functions are missing. They reach any register or memory address.
- There is no window with graphs.
- Two samples with a sleep between them give no answer, and PowerLog leaves that row out.
- The energy counter starts again after 262144 J, 44 minutes at 100 W. Take samples more often than that.
- Tested with iStat Menus 6 on the UX582LR only, on macOS 13.7.8 and 26.7.5.
