#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include "WorkspaceBridge.h"

static double number(CFDictionaryRef from, CFStringRef key) {
    double value = -1;
    CFTypeRef found = CFDictionaryGetValue(from, key);
    if (found && CFGetTypeID(found) == CFNumberGetTypeID()) CFNumberGetValue(found, kCFNumberDoubleType, &value);
    return value;
}

// IODisplayGetFloatParameter would do, but every call of it sends the message SPWatchOLED waits for.
double SPReadOLED(void) {
    const io_service_t display = IOServiceGetMatchingService(0, IOServiceMatching("AppleBacklightDisplay"));
    if (!display) return -1;
    CFTypeRef all = IORegistryEntryCreateCFProperty(display, CFSTR("IODisplayParameters"), NULL, 0);
    IOObjectRelease(display);
    double light = -1;
    if (all && CFGetTypeID(all) == CFDictionaryGetTypeID()) {
        CFTypeRef linear = CFDictionaryGetValue(all, CFSTR("linear-brightness"));
        if (linear && CFGetTypeID(linear) == CFDictionaryGetTypeID() && number(linear, CFSTR("max")) > 0)
            light = number(linear, CFSTR("value")) / number(linear, CFSTR("max"));
    }
    if (all) CFRelease(all);
    return light;
}

static void (*handler)(void);
static void notified(void *context, io_service_t display, natural_t type, void *argument) {
    (void)context, (void)display, (void)type, (void)argument;
    handler();
}

bool SPWatchOLED(void (*changed)(void)) {
    static io_service_t watched;
    static io_object_t interest;
    static IONotificationPortRef port;
    const io_service_t display = IOServiceGetMatchingService(0, IOServiceMatching("AppleBacklightDisplay"));
    if (display && watched && IOObjectIsEqualTo(display, watched)) {
        IOObjectRelease(display);
        return true;
    }
    if (interest) IOObjectRelease(interest);
    if (watched) IOObjectRelease(watched);
    interest = 0;
    watched = 0;
    if (!display) return false;
    if (!port) {
        port = IONotificationPortCreate(0);
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopCommonModes);
    }
    handler = changed;
    if (IOServiceAddInterestNotification(port, display, kIOGeneralInterest, notified, NULL, &interest) == KERN_SUCCESS)
        watched = display;
    else
        IOObjectRelease(display);
    return watched != 0;
}
