// ScreenPad level, fan mode and fan curve through the methods of the ASUS firmware.
// Around sleep both panels go dark before macOS stops their picture and light again once it has one. A panel lit without a
// picture can flash green or show a white line.
#include <IOKit/IOLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <IOKit/pwr_mgt/RootDomain.h>

extern "C" {
int cpu_number(void);
void mp_rendezvous_no_intrs(void (*action)(void *), void *argument); // runs on every thread of the processor at once
int rdmsr_carefully(uint32_t number, uint32_t *low, uint32_t *high); // 0 if the processor has the register
}

// iStat Menus asks for the clocks of the processor and the graphics unit only while a driver class with this name exists.
class com_intel_driver_EnergyDriver : public IOService {
    OSDeclareDefaultStructors(com_intel_driver_EnergyDriver)
};
OSDefineMetaClassAndStructors(com_intel_driver_EnergyDriver, IOService)

class UX582PanelFirmware : public IOService {
    OSDeclareDefaultStructors(UX582PanelFirmware)
    IOACPIPlatformDevice *atk = nullptr, *ec = nullptr;
    IONotifier *sleepNotice = nullptr;
    IOLock *lock = nullptr; // one request at a time: apps, the fan key, sleep and wake all come on their own threads
    volatile UInt32 waking = 0; // one light-up at a time
    volatile bool asleep = false, woken = false;
    volatile SInt32 presses = 0; // of the fan key, not yet handled
    bool darkened = false; // this driver dimmed the ScreenPad for sleep
    uint32_t before = 100; // and its level then
    IOMemoryMap *package = nullptr; // power registers of the processor, from this offset
    static constexpr uint32_t PackageBase = 0x5930;
    mutable IOLock *reading = nullptr; // of the processor's registers
    mutable OSData *latest = nullptr; // the last reading
    mutable uint64_t readAt = 0;

    bool call(uint32_t method, uint32_t device, uint32_t value, uint32_t &result) {
        const uint32_t words[5] = { device, value, 0, 0, 0 };
        OSObject *args[] = {
            OSNumber::withNumber(0ULL, 32), OSNumber::withNumber(method, 32), OSData::withBytes(words, sizeof(words)),
        };
        const bool ok = args[0] && args[1] && args[2] &&
            atk->evaluateInteger("WMNB", &result, args, 3) == kIOReturnSuccess;
        for (OSObject *arg : args) OSSafeReleaseNULL(arg);
        return ok;
    }
    bool status(uint32_t device, uint32_t &value) { return call(0x53545344, device, 0, value); }   // DSTS
    bool request(uint32_t device, uint32_t value) {                                                // DEVS
        uint32_t result = 0;
        return call(0x53564544, device, value, result) && result == 1;
    }

    static constexpr uint32_t Power = 0x00050031, Level = 0x00050032, Fan = 0x00110019, Speed = 0x00110013;
    static constexpr uint32_t Settle = 100;   // looks at the picture before its light, 1 to 2 ms apart
    static constexpr uint32_t Longest = 10000; // ms, when to stop waiting for one

    // Registers of the Intel display engine. The OLED is on pipe A and the ScreenPad on pipe B.
    struct Display {
        IOService *found = nullptr;
        IOMemoryMap *map = nullptr;
        Display() {
            auto name = IOService::nameMatching("IGPU");
            found = name ? IOService::copyMatchingService(name) : nullptr;
            OSSafeReleaseNULL(name);
            auto gpu = OSDynamicCast(IOPCIDevice, found);
            map = gpu ? gpu->mapDeviceMemoryWithIndex(0) : nullptr;
            if (map && map->getLength() <= Last) OSSafeReleaseNULL(map);
        }
        ~Display() {
            OSSafeReleaseNULL(map);
            OSSafeReleaseNULL(found);
        }
        static constexpr uint32_t Ready = 0xC4030, Control = 0xC7204, OnDelays = 0xC7208, OffDelays = 0xC720C;
        static constexpr uint32_t Pipe = 0x1000, Last = 0xC7210, Powered = 1, Light = 4;
        volatile uint32_t &at(uint32_t offset) { return *reinterpret_cast<volatile uint32_t *>(map->getVirtualAddress() + offset); }
        bool picture(uint32_t pipe) {
            const uint32_t plane = at(0x70180 + pipe * Pipe), address = at(0x7019C + pipe * Pipe);
            return plane != UINT32_MAX && (plane >> 31) && address;
        }
        bool powered() { return at(Control) != UINT32_MAX && (at(Control) & Powered); }
        bool lit() { return powered() && (at(Control) & Light); }
        void light(bool on) { at(Control) = on ? at(Control) | Light : at(Control) & ~Light; }
        // Sleep clears both registers. macOS then listens for the ready signals of external displays only, and waits 0.3 s for
        // the OLED's. It also writes the power-on delay just before the power. Half of the time the controller missed it and
        // let its whole timer run, 0.8 s.
        bool prepare() {
            const uint32_t now = at(Ready);
            if (now == UINT32_MAX || !(now & 0x00101010)) return false; // macOS has not set the external ones yet
            if (!(now & 0x10000000)) at(Ready) = (now & ~0x03030303U) | 0x10000000; // a 1 in the low bits would clear an event
            if (!at(OnDelays)) at(OnDelays) = 0x007D0834; // the value macOS writes
            return true;
        }
    };

    // On wake macOS lights the OLED more than a second before it has a picture, and the ScreenPad comes back with its light on.
    // Only a picture that stays counts. A longer wait makes the ScreenPad visibly later than the OLED.
    // Not at the start: the firmware's picture does not count here, and macOS has none for half a minute.
    void lightUp() {
        Display display;
        bool held = false, oled = !display.map || !woken, pad = !darkened, prepared = oled;
        uint32_t shown[2] = {};
        if (!pad) {
            request(Level, 0);
            request(Power, 1);
        }
        for (const uint64_t end = uptime() + Longest; uptime() < end && !(oled && pad) && !asleep;) {
            if (!prepared) prepared = display.prepare();
            if (!oled) {
                shown[0] = display.picture(0) ? shown[0] + 1 : 0;
                if (shown[0] >= Settle) {
                    if (held && display.powered()) display.light(true);
                    oled = held || display.lit();
                } else if (display.lit()) {
                    display.light(false);
                    held = true;
                }
            }
            if (!pad && display.map) {
                shown[1] = display.picture(1) ? shown[1] + 1 : 0;
                if (shown[1] >= Settle && !(pad = padOn())) shown[1] = 0; // try again after another wait
            }
            IOSleep(1);
        }
        if (!asleep) {
            if (!oled && held && display.powered()) display.light(true);
            if (!pad) padOn();
            IOLockLock(lock);
            restoreFans();
            IOLockUnlock(lock);
        }
    }
    static void wake(void *owner, wait_result_t) {
        auto self = static_cast<UX582PanelFirmware *>(owner);
        self->lightUp(); // returns before the thread ends, or its hold on the display engine would leak
        OSBitAndAtomic(0, &self->waking);
        self->release();
        thread_terminate(current_thread());
    }
    void padOff() {
        uint32_t power = 0, now = 0;
        IOLockLock(lock);
        // A sleep that starts before the ScreenPad is lit again still has to light it later, at the first level.
        if (!darkened && status(Power, power) && (power & 1) && status(Level, now)) {
            // The firmware reports 0 when the controller does not answer in time. Keep the last level then.
            if ((now & 0xFF) >= 10) before = now & 0xFF;
            // Dim it only. Without power macOS sees the display leave, and sets both of them up twice on wake.
            darkened = request(Level, 0);
        }
        IOLockUnlock(lock);
    }
    bool padOn() {
        IOLockLock(lock);
        const bool on = request(Power, 1), lit = request(Level, before) && on;
        if (!lit) IOLog("UX582PanelFirmware: the ScreenPad did not turn on after wake\n");
        darkened = !lit;
        IOLockUnlock(lock);
        return lit;
    }

    // The OLED's display table asks for 200 ms between its light and the end of the picture. macOS leaves 3 ms.
    static IOReturn sleepNotified(void *owner, void *, UInt32 type, IOService *, void *, vm_size_t) {
        auto self = static_cast<UX582PanelFirmware *>(owner);
        if (type == kIOMessageSystemWillSleep) {
            self->padOff();
            Display display;
            if (display.map && display.lit()) {
                display.light(false);
                IOSleep(200);
            }
        } else if ((type == kIOMessageSystemHasPoweredOn || type == kIOMessageSystemWillNotSleep) && !self->waking) {
            // A sleep that was called off never powers the panels down, so macOS would not light them again.
            if (self->darkened) self->padOn();
            Display display;
            if (display.map && display.powered() && !display.lit() && display.picture(0)) display.light(true);
        }
        return kIOReturnSuccess;
    }

    // The same table asks for 500 ms between the last picture and the power off. macOS leaves 74 ms.
    void slowPanelPowerOff() {
        static constexpr uint32_t Mask = 0x1FFF0000, Wanted = 5000U << 16; // 100 us units
        Display display;
        if (!display.map) return;
        auto &delays = display.at(Display::OffDelays);
        const uint32_t now = delays;
        if (now != UINT32_MAX && (now & Mask) < Wanted) delays = (now & ~Mask) | Wanted;
        setProperty("PanelPowerOffDelay", ((delays & Mask) >> 16) / 10, 32); // ms
    }

    // One method or field of the embedded controller's ACPI device.
    bool controller(const char *method, uint32_t &result, uint32_t first = UINT32_MAX, uint32_t second = UINT32_MAX,
                    uint32_t third = UINT32_MAX) {
        if (!ec) {
            auto match = nameMatching("EC0");
            auto service = match ? copyMatchingService(match) : nullptr;
            OSSafeReleaseNULL(match);
            ec = OSDynamicCast(IOACPIPlatformDevice, service);
            if (!ec) {
                OSSafeReleaseNULL(service);
                return false;
            }
        }
        const uint32_t values[] = { first, second, third };
        OSObject *args[3] = {};
        unsigned count = 0;
        bool ok = true;
        for (; count < 3 && values[count] != UINT32_MAX; count++) {
            args[count] = OSNumber::withNumber(values[count], 32);
            ok = ok && args[count];
        }
        ok = ok && ec->evaluateInteger(method, &result, args, count) == kIOReturnSuccess;
        for (OSObject *arg : args) OSSafeReleaseNULL(arg);
        return ok;
    }
    // The BIOS hides the right fan from its 0x00110014 request, but the controller does measure it.
    bool rightFan(uint32_t &rpm) { return controller("RTAH", rpm, 1) && rpm < 10000; }

    // The controller runs each fan from a table of eight steps: from this temperature of the processor on, this speed. It loads
    // ASUS's values with every fan mode and needs no help after that, so a curve goes on cooling even if macOS hangs.
    // Its BIOS methods reach the bytes by number. These are the first ones for the left and the right fan.
    static constexpr uint32_t Flags[] = { 0x30, 0x37 }, From[] = { 0x40, 0x68 }, Back[] = { 0x48, 0x70 }, Duty[] = { 0x50, 0x78 },
        Climb[] = { 0x58, 0x80 }, Board[] = { 0x91, 0x9A }, Rate[] = { 0xB0, 0xC0 };
    static constexpr uint32_t Full = 0x40, Table = 0x38, Steps = 8; // in the flags: full speed, and which table a fan follows
    struct Curve { uint8_t from[Steps], speed[Steps]; }; // in C and in hundreds of rpm
    struct Curves { Curve fan[2]; };
    Curves chosen = {}; // the last one an app set and the mode below it, for the fan key
    uint32_t chosenMode = 0;
    bool custom = false;
    uint64_t ready = 0; // when the controller has taken in the last request

    // The BIOS returns some value even when the controller did not answer. Its error field is 0 only after an answer.
    bool get(uint32_t number, uint32_t &value) {
        uint32_t error = 0;
        return controller("RRAM", value, 0xCC, number) && controller("EROR", error) && !error && value <= 0xFF;
    }
    bool put(uint32_t number, uint32_t value) {
        uint32_t now = 0, done = 0;
        if (get(number, now) && now == value) return true;
        return controller("WRAM", done, 0xCD, number, value) && get(number, now) && now == value;
    }
    bool flags(unsigned fan, uint32_t clear, uint32_t set) {
        uint32_t now = 0;
        return get(Flags[fan], now) && put(Flags[fan], (now & ~clear) | set);
    }
    static uint64_t uptime() { // ms
        uint64_t now = 0;
        clock_get_uptime(&now);
        absolutetime_to_nanoseconds(now, &now);
        return now / 1000000;
    }

    // No step goes down. At 80 C both fans turn at least as fast as ASUS lets them in Quiet, and 1500 rpm is its slowest speed.
    static bool valid(const Curves &curves) {
        for (auto &curve : curves.fan) {
            uint8_t hot = 0;
            for (unsigned i = 0; i < Steps; i++) {
                const uint8_t from = curve.from[i], speed = curve.speed[i];
                if (from < 30 || from > 95 || speed < 15 || speed > 55) return false;
                if (i && (from < curve.from[i - 1] || speed < curve.speed[i - 1])) return false;
                if (from <= 80) hot = speed;
            }
            if (hot < 23) return false;
        }
        return true;
    }
    // Where the controller starts looking for a speed. These pairs are from ASUS's tables.
    static uint32_t duty(uint32_t speed) {
        static constexpr uint8_t Pairs[][2] = {
            { 15, 54 }, { 18, 68 }, { 23, 89 }, { 28, 113 }, { 33, 137 }, { 38, 163 }, { 43, 188 }, { 48, 220 }, { 55, 255 },
        };
        unsigned i = 1;
        while (speed > Pairs[i][0]) i++;
        const uint32_t low = Pairs[i - 1][0], width = Pairs[i][0] - low;
        return Pairs[i - 1][1] + (speed - low) * (Pairs[i][1] - Pairs[i - 1][1]) / width;
    }
    // How a fan speeds up: four distances to the wanted duty, then the step per second for each. ASUS has these in Performance.
    // With those of the other modes a fan needs half a minute from a standstill to 2900 rpm.
    static constexpr uint8_t Pace[Steps] = { 10, 30, 50, 60, 2, 10, 15, 20 };
    bool writeCurve(const Curves &curves) {
        while (uptime() < ready) IOSleep(50);
        uint32_t now = 0;
        if (!get(Flags[0], now)) return false;
        // A fan looks up its speed again when its step or its table changes. So the two trade tables every time.
        const unsigned trade = !(now & Table);
        for (unsigned fan = 0; fan < 2; fan++) {
            const unsigned table = fan ^ trade;
            for (unsigned i = 0; i < Steps; i++) {
                const uint32_t speed = curves.fan[fan].speed[i], rpm = speed * 100;
                // Slow down 4 C later. The limit from the board's own sensor would keep the fans off long after the processor is hot.
                if (!put(From[table] + i, curves.fan[fan].from[i]) || !put(Back[table] + i, 4) || !put(Duty[table] + i, duty(speed)) ||
                    !put(Climb[table] + i, Pace[i]) || !put(Board[table] + i, 0) ||
                    !put(Rate[table] + 2 * i, rpm & 0xFF) || !put(Rate[table] + 2 * i + 1, rpm >> 8)) return false;
            }
        }
        return follow(trade);
    }
    // This ends full speed as well. The controller looks once a second, and would not see two trades in between.
    bool follow(unsigned trade) {
        const bool left = flags(0, Table | Full, trade << 3), right = flags(1, Table | Full, (1 ^ trade) << 3);
        ready = uptime() + 1250;
        if (left && right) setProperty("FanFullSpeed", false);
        return left && right;
    }

    // Windows sets the processor's power limits with the fan mode, from the thermal table in the BIOS (IETM.GDDV). macOS has
    // nothing for that and stays at the 45 W the BIOS starts with, for bursts too. The table gives a range for the sustained
    // limit, which Windows lowers as the case warms: 51 to 80, 20 to 35 and 100 to 107 W. These are the warm ends, except in
    // Quiet, where 20 W leaves a full load at 2.1 GHz. The processor still slows itself down at 92 C.
    void limitPower(uint32_t mode) {
        static constexpr uint32_t Watts[][2] = { { 51, 80 }, { 35, 45 }, { 100, 135 } }; // sustained and burst, i9-10980HK
        static constexpr uint32_t Design = 0, Units = 0x08, Limits = 0x70, Field = 0x7FFF;
        if (mode > 2) return;
        if (!package) {
            // At the start the devices on the bus appear up to two seconds after this driver. Any of them reaches the host bridge.
            auto name = nameMatching("LPCB");
            auto service = name ? waitForMatchingService(name, 5000000000ULL) : nullptr;
            OSSafeReleaseNULL(name);
            auto device = OSDynamicCast(IOPCIDevice, service);
            const uint32_t registers = device ? device->configRead32(IOPCIAddressSpace(), 0x48) : 0; // of the host bridge, 0:0.0
            OSSafeReleaseNULL(service);
            if (registers == UINT32_MAX || !(registers & 1)) return;
            auto memory = IOMemoryDescriptor::withPhysicalAddress((registers & ~Field) + PackageBase, Limits + 8, kIODirectionInOut);
            package = memory ? memory->map(kIOMapInhibitCache) : nullptr;
            OSSafeReleaseNULL(memory);
            if (!package) return;
        }
        if (!ready) return; // the BIOS's 45 W are enough for the start, and quieter
        const IOVirtualAddress base = package->getVirtualAddress();
        auto &limits = *reinterpret_cast<volatile uint64_t *>(base + Limits);
        const uint64_t now = limits;
        // Only a 45 W processor that counts in eighths of a watt, with limits that are not locked.
        if ((*reinterpret_cast<volatile uint32_t *>(base + Units) & 0xF) != 3 || now >> 63 ||
            (*reinterpret_cast<volatile uint32_t *>(base + Design) & Field) != 45 * 8) return;
        const uint64_t wanted = (now & ~(uint64_t(Field) << 32 | Field)) | uint64_t(Watts[mode][1] * 8) << 32 | Watts[mode][0] * 8;
        if (now != wanted) limits = wanted;
        const uint64_t set = limits;
        setProperty("PowerSustained", (set & Field) / 8, 32); // W
        setProperty("PowerBurst", (set >> 32 & Field) / 8, 32);
    }

    // Publish only what the firmware reports now.
    IOReturn refresh() {
        slowPanelPowerOff();
        uint32_t power = 0, level = 0, fan = 0, speed = 0;
        const bool ok = status(Power, power) && status(Level, level) && status(Fan, fan) && status(Speed, speed) &&
            (power & ~1U) == 0x00010000 && (level & ~0xFFU) == 0x0001FF00 && (fan & ~3U) == 0x00060000 && (speed >> 16) == 1;
        if (!ok) {
            removeProperty("ScreenPadPower");
            removeProperty("ScreenPadLevel");
            removeProperty("FanMode");
            removeProperty("FanRPM");
            removeProperty("Fan2RPM");
            return kIOReturnNotReady;
        }
        setProperty("ScreenPadPower", power & 1, 32);
        setProperty("ScreenPadLevel", level & 0xFF, 32);
        setProperty("FanMode", fan & 3, 32);
        limitPower(fan & 3);
        setProperty("FanRPM", (speed & 0xFFFF) * 100, 32);
        if (rightFan(speed)) setProperty("Fan2RPM", speed, 32);
        else removeProperty("Fan2RPM");
        if (get(0, speed)) setProperty("FanTemperature", speed, 32);
        else removeProperty("FanTemperature");
        // A crash leaves full speed or the last curve in the controller. Start from ASUS's, but without the limit from the board's
        // sensor: that kept both fans off for the first minute of a start, with the processor at 91 C.
        if (!ready && load(fan & 3)) {
            while (uptime() < ready) IOSleep(50);
            for (uint32_t table : Board) {
                for (unsigned i = 0; i < Steps; i++) put(table + i, 0);
            }
        }
        return kIOReturnSuccess;
    }
    uint32_t published(const char *key) {
        auto number = OSDynamicCast(OSNumber, getProperty(key));
        return number ? number->unsigned32BitValue() : UINT32_MAX;
    }
    IOReturn setLevel(uint32_t level) {
        const bool accepted = request(Level, level);
        // The controller applies a level shortly after it accepts the request.
        for (int i = 0; i < 10; ++i) {
            if (refresh() == kIOReturnSuccess && published("ScreenPadLevel") == level) return kIOReturnSuccess;
            IOSleep(20);
        }
        return accepted ? kIOReturnIOError : kIOReturnNotPermitted;
    }
    // After every request the controller loads the table of the mode, in its second round at the latest. That would replace a curve.
    bool load(uint32_t mode) {
        if (mode > 2 || !request(Fan, mode)) return false;
        custom = false;
        const bool done = follow(0);
        ready = uptime() + 2500;
        return done;
    }
    IOReturn setMode(uint32_t mode) {
        const bool asked = load(mode);
        const IOReturn result = refresh();
        setProperty("FanCustom", custom);
        return result != kIOReturnSuccess ? result : asked && published("FanMode") == mode ? kIOReturnSuccess : kIOReturnIOError;
    }
    // The BIOS offers this for the left fan only, with the same bit.
    IOReturn fullSpeed(bool on) {
        const IOReturn result = on ? setMode(2) : kIOReturnSuccess;
        if (result != kIOReturnSuccess) return result;
        if (on) setProperty("FanFullSpeed", true); // first, so that a restart takes it back even if one fan refuses
        const bool left = flags(0, Full, on ? Full : 0), right = flags(1, Full, on ? Full : 0);
        if (!left || !right) return kIOReturnIOError;
        setProperty("FanFullSpeed", on);
        return refresh();
    }
    // On top of the current mode, which still sets the power limits.
    IOReturn setCurve(const Curves &curves) {
        if (!valid(curves)) return kIOReturnBadArgument;
        const IOReturn result = refresh();
        if (result != kIOReturnSuccess) return result;
        const uint32_t mode = published("FanMode");
        if (!writeCurve(curves)) {
            setMode(mode);
            return kIOReturnIOError;
        }
        chosen = curves;
        chosenMode = mode;
        custom = true;
        setProperty("FanCustom", true);
        setProperty("FanCurve", &chosen, sizeof(chosen));
        return kIOReturnSuccess;
    }
    // In Standard the controller loads ASUS's table again right after it wakes, about 0.1 s in. The panels take longer.
    void restoreFans() {
        if (!custom) {
            refresh();
        } else if (setCurve(chosen) != kIOReturnSuccess) {
            setMode(chosenMode);
        }
        report(0); // an app that asked earlier may have read a dark ScreenPad
    }
    // The message carries the key too. The property alone could already show the next one.
    void report(uint32_t key) {
        setProperty("Key", key, 32);
        messageClients(iokit_vendor_specific_msg(0x582), reinterpret_cast<void *>(static_cast<uintptr_t>(0x100 | key)));
    }

    // Quiet, Standard, Performance, full speed, the last curve if there is one, then Quiet again. An unknown mode goes to Standard.
    static void fanKey(void *owner, wait_result_t) {
        auto self = static_cast<UX582PanelFirmware *>(owner);
        do {
            IOLockLock(self->lock);
            if (self->refresh() == kIOReturnSuccess) {
                const uint32_t mode = self->published("FanMode");
                const bool full = self->getProperty("FanFullSpeed") == kOSBooleanTrue, curve = full && valid(self->chosen);
                if (curve) {
                    self->setMode(self->chosenMode);
                    self->custom = true;
                    self->setProperty("FanCustom", true); // to show it now, although the controller needs its time
                } else if (full || self->custom) {
                    self->setMode(1);
                } else if (mode == 2) {
                    self->fullSpeed(true);
                } else {
                    self->setMode(mode == 0 ? 2 : 0);
                }
                self->report(0x9D);
                while (curve && uptime() < self->ready && self->presses < 2) IOSleep(50);
                if (curve && self->presses < 2) self->restoreFans(); // another press goes on without it
            }
            IOLockUnlock(self->lock);
        } while (OSDecrementAtomic(&self->presses) > 1);
        self->release();
        thread_terminate(current_thread());
    }

public:
    IOService *probe(IOService *provider, SInt32 *score) override {
        auto device = OSDynamicCast(IOACPIPlatformDevice, provider);
        if (!device || !IOService::probe(provider, score)) return nullptr;
        OSObject *uid = nullptr;
        device->evaluateObject("_UID", &uid);
        auto name = OSDynamicCast(OSString, uid);
        const bool match = name && name->isEqualTo("ATK") && device->validateObject("WMNB") == kIOReturnSuccess;
        OSSafeReleaseNULL(uid);
        return match ? this : nullptr;
    }
    bool start(IOService *provider) override {
        if (!IOService::start(provider)) return false;
        atk = OSDynamicCast(IOACPIPlatformDevice, provider);
        lock = IOLockAlloc();
        reading = IOLockAlloc();
        if (lock && reading) sleepNotice = registerPrioritySleepWakeInterest(sleepNotified, this);
        if (!atk || !sleepNotice) {
            stop(provider);
            return false;
        }
        static IOPMPowerState states[] = {
            { kIOPMPowerStateVersion1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
            { kIOPMPowerStateVersion1, kIOPMPowerOn, kIOPMPowerOn, kIOPMPowerOn, 0, 0, 0, 0, 0, 0, 0, 0 },
        };
        PMinit();
        provider->joinPMtree(this);
        registerPowerDriver(this, states, 2);
        registerService();
        auto name = OSTypeAlloc(com_intel_driver_EnergyDriver);
        if (name && name->init() && name->attach(this)) name->registerService();
        OSSafeReleaseNULL(name);
        return true;
    }
    void stop(IOService *provider) override {
        if (sleepNotice) {
            sleepNotice->remove();
            sleepNotice = nullptr;
        }
        PMstop();
        IOService::stop(provider);
    }
    // The controller would keep every change to its tables through a restart, for any system.
    void systemWillShutdown(IOOptionBits specifier) override {
        IOLockLock(lock);
        const uint32_t mode = published("FanMode");
        load(mode < 3 ? mode : 0);
        IOLockUnlock(lock);
        IOService::systemWillShutdown(specifier);
    }
    void free() override {
        OSSafeReleaseNULL(package);
        OSSafeReleaseNULL(ec);
        OSSafeReleaseNULL(latest);
        if (lock) IOLockFree(lock);
        if (reading) IOLockFree(reading);
        IOService::free();
    }
    // The registers behind Intel Power Gadget that macOS does not offer itself. Intel's driver lets any program read and
    // write all registers and all memory. This is a fixed list, and only for reading. The README names the words.
    struct Registers {
        uint64_t package[6], bridge[3], graphics, request, threads[64][2];
    };
    static uint64_t msr(uint32_t number) {
        uint32_t low, high;
        return rdmsr_carefully(number, &low, &high) ? 0 : uint64_t(high) << 32 | low;
    }
    static void readThread(void *to) {
        auto &all = *static_cast<Registers *>(to);
        const int thread = cpu_number();
        if (thread < 0 || thread >= 64) return;
        all.threads[thread][0] = msr(0x19C); // its temperature
        all.threads[thread][1] = msr(static_cast<uint32_t>(all.request)); // the clock macOS asks for
    }
    OSObject *copyRegisters() const {
        static constexpr uint32_t Package[] = { 0x1A2, 0x1B1, 0x1B2, 0x614, 0x610, 0x64D };
        IOLockLock(reading);
        // Every reading interrupts all threads. Programs that ask more often share one.
        const uint64_t now = uptime();
        if (!asleep && (!latest || now - readAt >= 10)) {
            Registers all {};
            for (unsigned i = 0; i < 6; ++i) all.package[i] = msr(Package[i]);
            const IOVirtualAddress base = package->getVirtualAddress() - PackageBase;
            all.bridge[0] = *reinterpret_cast<volatile uint64_t *>(base + 0x59A0);
            all.bridge[1] = *reinterpret_cast<volatile uint32_t *>(base + 0x5998);
            all.bridge[2] = *reinterpret_cast<volatile uint32_t *>(base + 0x5948);
            if (all.bridge[2] >> 17 & 0x1FF) { // the graphics unit answers only while it is awake
                Display display;
                const uint32_t wanted = display.map ? display.at(0xA008) : 0;
                if (wanted != UINT32_MAX) all.graphics = wanted;
            }
            all.request = msr(0x770) & 1 ? 0x774 : 0x199; // does the processor pick its clock itself?
            mp_rendezvous_no_intrs(readThread, &all);
            OSSafeReleaseNULL(latest);
            latest = OSData::withBytes(&all, sizeof(all));
            readAt = now;
        }
        if (latest) latest->retain();
        OSObject *const result = latest;
        IOLockUnlock(reading);
        return result;
    }
    // Both are read when a program asks for them by name. The graphics clock (GT_PERF_STATUS) is 0 while the unit sleeps.
    OSObject *copyProperty(const char *key) const override {
        if (package && key && !strcmp(key, "ProcessorRegisters")) return copyRegisters();
        if (!package || !key || strcmp(key, "GraphicsMHz")) return IOService::copyProperty(key);
        const uint32_t status = *reinterpret_cast<volatile uint32_t *>(package->getVirtualAddress() + 0x5948 - PackageBase);
        return OSNumber::withNumber((status >> 17 & 0x1FF) * 50 / 3, 32);
    }
    IOReturn setPowerState(unsigned long state, IOService *) override {
        if (!state) {
            asleep = true;
            padOff();
        } else {
            woken = asleep;
            asleep = false;
            thread_t thread;
            if (!OSBitOrAtomic(1, &waking)) {
                retain();
                if (kernel_thread_start(wake, this, &thread) == KERN_SUCCESS) {
                    thread_deallocate(thread);
                } else {
                    release();
                    waking = 0;
                }
            }
        }
        return kIOPMAckImplied;
    }
    // The keyboard table reports a handled key by its own number. AsusSMC only reads its queue on 0xFF.
    IOReturn message(UInt32 type, IOService *provider, void *argument) override {
        if (type == kIOACPIMessageDeviceNotification && argument) {
            const uint32_t key = *static_cast<uint32_t *>(argument);
            // Fan, ScreenPad, touchpad, camera, MyASUS, Fn lock on and off.
            if (key == 0x9D) {
                // The firmware must not be called from inside its own notification.
                thread_t thread;
                if (OSIncrementAtomic(&presses) == 0) {
                    retain();
                    if (kernel_thread_start(fanKey, this, &thread) == KERN_SUCCESS) {
                        thread_deallocate(thread);
                    } else {
                        release();
                        presses = 0;
                    }
                }
            } else if (key == 0x6A || key == 0x6B || key == 0x85 || key == 0x86 || key == 0x4E || key == 0x4F) {
                report(key);
            }
            return kIOReturnSuccess;
        }
        return IOService::message(type, provider, argument);
    }
    IOReturn setProperties(OSObject *properties) override {
        if (IOUserClient::clientHasPrivilege(current_task(), kIOClientPrivilegeLocalUser) != kIOReturnSuccess &&
            IOUserClient::clientHasPrivilege(current_task(), kIOClientPrivilegeAdministrator) != kIOReturnSuccess) {
            return kIOReturnNotPrivileged;
        }
        auto dict = OSDynamicCast(OSDictionary, properties);
        if (!dict || dict->getCount() != 1) return kIOReturnBadArgument;
        IOLockLock(lock);
        const IOReturn result = handle(dict);
        // Other apps may show the fan mode as well, and a request that failed can have changed it. No key belongs to this.
        if (!dict->getObject("Refresh") && !dict->getObject("ScreenPadLevel")) report(0);
        IOLockUnlock(lock);
        return result;
    }
    IOReturn handle(OSDictionary *dict) {
        if (dict->getObject("Refresh")) return refresh();

        // FanFullSpeed comes from the last request. Refresh does not read it again.
        if (auto full = OSDynamicCast(OSBoolean, dict->getObject("FanFullSpeed"))) return fullSpeed(full->isTrue());
        if (auto curve = OSDynamicCast(OSData, dict->getObject("FanCurve"))) {
            if (curve->getLength() != sizeof(Curves)) return kIOReturnBadArgument;
            return setCurve(*static_cast<const Curves *>(curve->getBytesNoCopy()));
        }

        const bool fan = dict->getObject("FanMode") != nullptr;
        const char *key = fan ? "FanMode" : "ScreenPadLevel";
        auto number = OSDynamicCast(OSNumber, dict->getObject(key));
        if (!number) return kIOReturnBadArgument;
        const uint64_t value = number->unsigned64BitValue();
        // 0 Standard, 1 Quiet, 2 Performance. Windows never sets the ScreenPad below 10.
        if (fan ? value > 2 : (value < 10 || value > 255)) return kIOReturnBadArgument;

        if (!fan && darkened && waking) { // the wake lights it at this level
            before = static_cast<uint32_t>(value);
            return kIOReturnSuccess;
        }
        IOReturn result = refresh();
        if (result != kIOReturnSuccess) return result;
        if (!fan && published("ScreenPadPower") != 1) return kIOReturnOffline;
        result = fan ? setMode(static_cast<uint32_t>(value)) : setLevel(static_cast<uint32_t>(value));
        if (!fan && result == kIOReturnSuccess) darkened = false;
        return result;
    }
};
OSDefineMetaClassAndStructors(UX582PanelFirmware, IOService)
