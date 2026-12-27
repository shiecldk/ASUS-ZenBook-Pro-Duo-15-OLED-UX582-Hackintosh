#include "WorkspaceBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>

int SPTouchpadOn(void) {
    const io_service_t driver = IOServiceGetMatchingService(0, IOServiceMatching("AsusSMC"));
    if (!driver) return -1;
    CFTypeRef on = IORegistryEntryCreateCFProperty(driver, CFSTR("IsTouchpadEnabled"), NULL, 0);
    const int state = !on ? -1 : on == kCFBooleanTrue;
    if (on) CFRelease(on);
    IOObjectRelease(driver);
    return state;
}

static IOUSBDeviceInterface650 **camera(void) {
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    const int ids[] = { 0x13D3, 0x56EB };
    const CFStringRef names[] = { CFSTR("idVendor"), CFSTR("idProduct") };
    for (int i = 0; i < 2; i++) {
        CFNumberRef value = CFNumberCreate(NULL, kCFNumberIntType, &ids[i]);
        CFDictionarySetValue(match, names[i], value);
        CFRelease(value);
    }
    const io_service_t service = IOServiceGetMatchingService(0, match);
    if (!service) return NULL;
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score;
    const kern_return_t status = IOCreatePlugInInterfaceForService(
        service, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(service);
    if (status != KERN_SUCCESS || !plugin) return NULL;
    IOUSBDeviceInterface650 **device = NULL;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (void **)&device);
    IODestroyPlugInInterface(plugin);
    return device;
}

int SPCameraOn(void) {
    IOUSBDeviceInterface650 **device = camera();
    if (!device) return -1;
    UInt8 configuration = 0;
    const IOReturn status = (*device)->GetConfiguration(device, &configuration);
    (*device)->Release(device);
    return status == kIOReturnSuccess ? configuration != 0 : -1;
}

bool SPSetCamera(bool on) {
    IOUSBDeviceInterface650 **device = camera();
    if (!device) return false;
    IOReturn status = (*device)->USBDeviceOpen(device);
    if (status == kIOReturnSuccess) {
        // Configuration 0 removes every interface, so no app can see or open the camera.
        status = (*device)->SetConfiguration(device, on ? 1 : 0);
        (*device)->USBDeviceClose(device);
    }
    (*device)->Release(device);
    return status == kIOReturnSuccess && SPCameraOn() == on;
}
