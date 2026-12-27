// Set the front camera for a face in front of a bright background. launchd runs this once each time the camera appears.
// The camera keeps these values until it loses power. Build with
//   clang -Wall -Werror -framework IOKit -framework CoreFoundation camera_light.c -o camera-light
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <stdio.h>
#include <unistd.h>
#include <xpc/xpc.h>

enum { Vendor = 0x13d3, Product = 0x56eb, Terminal = 1, Processing = 2 };
// Selectors from the USB Video Class specification, on video control interface 0
static const struct {
    const char *name;
    int unit, selector, length, value;
} settings[] = {
    {"auto exposure priority", Terminal, 0x03, 1, 1},  // default 1, macOS starts it at 0
    {"backlight compensation", Processing, 0x01, 2, 2},  // default 1, range 0 to 2
};

static IOReturn apply(io_service_t camera) {
    IOCFPlugInInterface **plugin = NULL;
    IOUSBDeviceInterface320 **device = NULL;
    SInt32 score;
    IOReturn result = IOCreatePlugInInterfaceForService(
        camera, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    if (result != kIOReturnSuccess || !plugin) return result ? result : kIOReturnNoResources;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID320), (LPVOID *)&device);
    (*plugin)->Release(plugin);
    if (!device) return kIOReturnNoResources;
    for (size_t i = 0; i < sizeof settings / sizeof *settings; i++) {
        UInt32 value = settings[i].value;
        IOUSBDevRequest request = {
            .bmRequestType = 0x21, .bRequest = 1, .wValue = settings[i].selector << 8,
            .wIndex = settings[i].unit << 8, .wLength = settings[i].length, .pData = &value};
        IOReturn set = (*device)->DeviceRequest(device, &request);
        printf("%s %d: %s\n", settings[i].name, settings[i].value, set ? "refused" : "set");
        if (set) result = set;
    }
    (*device)->Release(device);
    return result;
}

int main(void) {
    // Take the launchd event, or launchd starts this again at once.
    xpc_set_event_stream_handler("com.apple.iokit.matching", dispatch_get_global_queue(0, 0), ^(xpc_object_t event) {
        (void)event;
    });
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    const int vendor = Vendor, product = Product;
    CFNumberRef v = CFNumberCreate(NULL, kCFNumberIntType, &vendor), p = CFNumberCreate(NULL, kCFNumberIntType, &product);
    CFDictionarySetValue(match, CFSTR("idVendor"), v);
    CFDictionarySetValue(match, CFSTR("idProduct"), p);
    CFRelease(v);
    CFRelease(p);
    io_service_t camera = IOServiceGetMatchingService(0, match);
    IOReturn result = kIOReturnNoDevice;
    // macOS sets its own defaults while the camera starts. Go last.
    if (camera) {
        sleep(5);
        result = apply(camera);
        IOObjectRelease(camera);
    }
    if (result) fprintf(stderr, "camera settings failed: 0x%x\n", result);
    return result != kIOReturnSuccess;
}
