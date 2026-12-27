#include "WorkspaceBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <string.h>

static int number(io_service_t driver, CFStringRef key) {
    int value = -1;
    CFTypeRef found = IORegistryEntryCreateCFProperty(driver, key, NULL, 0);
    if (found && CFGetTypeID(found) == CFNumberGetTypeID()) CFNumberGetValue(found, kCFNumberIntType, &value);
    if (found) CFRelease(found);
    return value;
}

static int flag(io_service_t driver, CFStringRef key) {
    CFTypeRef found = IORegistryEntryCreateCFProperty(driver, key, NULL, 0);
    const int value = !found ? -1 : found == kCFBooleanTrue;
    if (found) CFRelease(found);
    return value;
}

// Send one property to the driver, unless `key` is NULL, and copy what it read back from the firmware last.
static SPPanel request(CFStringRef key, CFTypeRef wanted) {
    SPPanel panel = {-1, -1, -1, -1, -1, -1, -1, -1, false, {0}};
    const io_service_t driver = IOServiceGetMatchingService(0, IOServiceMatching("UX582PanelFirmware"));
    if (!driver) return panel;
    const kern_return_t status = key ? IORegistryEntrySetCFProperty(driver, key, wanted) : KERN_SUCCESS;
    if (status == KERN_SUCCESS) {
        if (number(driver, CFSTR("ScreenPadPower")) == 1) panel.level = number(driver, CFSTR("ScreenPadLevel"));
        panel.fan = number(driver, CFSTR("FanMode"));
        panel.rpm = number(driver, CFSTR("FanRPM"));
        panel.rightRPM = number(driver, CFSTR("Fan2RPM"));
        panel.temperature = number(driver, CFSTR("FanTemperature"));
        panel.custom = flag(driver, CFSTR("FanCustom"));
        panel.sustained = number(driver, CFSTR("PowerSustained"));
        panel.burst = number(driver, CFSTR("PowerBurst"));
        panel.fullSpeed = flag(driver, CFSTR("FanFullSpeed")) == 1;
        CFTypeRef curve = IORegistryEntryCreateCFProperty(driver, CFSTR("FanCurve"), NULL, 0);
        if (curve && CFGetTypeID(curve) == CFDataGetTypeID() && CFDataGetLength(curve) == sizeof(panel.curve))
            CFDataGetBytes(curve, CFRangeMake(0, sizeof(panel.curve)), panel.curve);
        if (curve) CFRelease(curve);
    }
    IOObjectRelease(driver);
    return panel;
}

static SPPanel requestNumber(CFStringRef key, int value) {
    CFNumberRef wanted = CFNumberCreate(NULL, kCFNumberIntType, &value);
    const SPPanel panel = request(key, wanted);
    CFRelease(wanted);
    return panel;
}

SPPanel SPReadPanel(void) {
    return requestNumber(CFSTR("Refresh"), 1);
}

SPPanel SPLastPanel(void) {
    return request(NULL, NULL);
}

bool SPSetPadLevel(int level) {
    return level >= 10 && level <= 255 && requestNumber(CFSTR("ScreenPadLevel"), level).level == level;
}

bool SPSetFanMode(int mode) {
    return mode >= 0 && mode <= 2 && requestNumber(CFSTR("FanMode"), mode).fan == mode;
}

bool SPSetFanFullSpeed(bool on) {
    const SPPanel panel = request(CFSTR("FanFullSpeed"), on ? kCFBooleanTrue : kCFBooleanFalse);
    return panel.fan >= 0 && panel.fullSpeed == on;
}

bool SPSetFanCurve(const uint8_t curve[32]) {
    CFDataRef wanted = CFDataCreate(NULL, curve, 32);
    const SPPanel panel = request(CFSTR("FanCurve"), wanted);
    CFRelease(wanted);
    return panel.custom == 1 && !memcmp(panel.curve, curve, sizeof(panel.curve));
}

static void (*handler)(int key);

// Since version 1.5 the notice carries the key and 0x100. The property can already hold the next key.
static void notified(void *context, io_service_t driver, natural_t type, void *argument) {
    (void)context;
    if (type != iokit_vendor_specific_msg(0x582)) return;
    const uintptr_t key = (uintptr_t)argument;
    handler(key & 0x100 ? (int)(key & 0xFF) : number(driver, CFSTR("Key")));
}

bool SPWatchKeys(void (*pressed)(int key)) {
    const io_service_t driver = IOServiceGetMatchingService(0, IOServiceMatching("UX582PanelFirmware"));
    if (!driver) return false;
    handler = pressed;
    static io_object_t interest;
    IONotificationPortRef port = IONotificationPortCreate(0);
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopCommonModes);
    const kern_return_t status = IOServiceAddInterestNotification(port, driver, kIOGeneralInterest, notified, NULL, &interest);
    IOObjectRelease(driver);
    return status == KERN_SUCCESS;
}

bool SPSetTouchBounds(int product, int x, int y, int width, int height) {
    const int values[4] = {x, y, width, height};
    CFMutableArrayRef bounds = CFArrayCreateMutable(NULL, 4, &kCFTypeArrayCallBacks);
    for (int i = 0; i < 4; i++) {
        CFNumberRef value = CFNumberCreate(NULL, kCFNumberIntType, &values[i]);
        CFArrayAppendValue(bounds, value);
        CFRelease(value);
    }
    bool set = false;
    io_iterator_t drivers = 0;
    IOServiceGetMatchingServices(0, IOServiceMatching("VoodooI2CTouchscreenHIDEventDriver"), &drivers);
    for (io_service_t driver; (driver = IOIteratorNext(drivers)); IOObjectRelease(driver)) {
        int found = -1;
        CFTypeRef id = IORegistryEntrySearchCFProperty(
            driver, kIOServicePlane, CFSTR("ProductID"), NULL, kIORegistryIterateRecursively | kIORegistryIterateParents);
        if (id && CFGetTypeID(id) == CFNumberGetTypeID()) CFNumberGetValue(id, kCFNumberIntType, &found);
        if (id) CFRelease(id);
        if (found == product &&
            IORegistryEntrySetCFProperty(driver, CFSTR("TouchDisplayBounds"), bounds) == KERN_SUCCESS)
            set = true;
    }
    if (drivers) IOObjectRelease(drivers);
    CFRelease(bounds);
    return set;
}
