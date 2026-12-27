#import "IRCamera.h"
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/usb/IOUSBLib.h>

typedef IOUSBDeviceInterface320 **Device;
typedef IOUSBInterfaceInterface700 **Interface;
enum { ControlInterface = 2, StreamInterface = 3, FaceUnit = 14, FaceSelector = 6 };
enum { SetCurrent = 0x01, GetCurrent = 0x81, GetLength = 0x85 };
enum { Batches = 8, BatchFrames = 64 };

static void *plugin(io_service_t service, CFUUIDRef type, CFUUIDBytes wanted) {
    IOCFPlugInInterface **plug = NULL;
    SInt32 score;
    void *found = NULL;
    if (IOCreatePlugInInterfaceForService(service, type, kIOCFPlugInInterfaceID, &plug, &score) || !plug) return NULL;
    (*plug)->QueryInterface(plug, wanted, &found);
    (*plug)->Release(plug);
    return found;
}

static IOReturn control(Device device, int request, int value, int index, void *data, int length) {
    IOUSBDevRequest r = {
        .bmRequestType = request == SetCurrent ? 0x21 : 0xA1, .bRequest = request, .wValue = value, .wIndex = index,
        .wLength = length, .pData = data};
    return (*device)->DeviceRequest(device, &r);
}

// Entry 1: this stream, 1 = off, 2 = light every other frame
static IOReturn illuminate(Device device, BOOL on) {
    uint8_t mode[9] = {1, StreamInterface, on ? 2 : 1};
    return control(device, SetCurrent, FaceSelector << 8, FaceUnit << 8 | ControlInterface, mode, sizeof mode);
}

typedef struct Stream Stream;
typedef struct {
    Stream *stream;
    uint8_t *data;
    IOUSBIsocFrame frames[BatchFrames];
} Batch;
struct Stream {
    Interface interface;
    UInt64 next;
    int packet, pending, filled, toggle;
    BOOL done, broken;
    IOReturn error;
    BOOL (^frame)(const uint8_t *);
    Batch batches[Batches];
    uint8_t image[IRWidth * IRHeight];
};

static void finished(void *context, IOReturn result, void *unused);

static void submit(Batch *batch) {
    Stream *s = batch->stream;
    for (int i = 0; i < BatchFrames; i++) batch->frames[i] = (IOUSBIsocFrame){0, s->packet, 0};
    IOReturn result = (*s->interface)->ReadIsochPipeAsync(
        s->interface, 1, batch->data, s->next, BatchFrames, batch->frames, finished, batch);
    s->next += BatchFrames / 8;
    if (result) {
        s->error = result;
        s->done = YES;
    } else {
        s->pending++;
    }
}

static void payload(Stream *s, const uint8_t *data, int length) {
    if (length < 2 || data[0] < 2 || data[0] > length) return;
    if ((data[1] & 1) != s->toggle) { // a new image starts
        if (s->toggle >= 0 && s->filled == sizeof s->image && !s->broken && !s->done && !s->frame(s->image)) s->done = YES;
        s->toggle = data[1] & 1;
        s->filled = 0;
        s->broken = NO;
    }
    if (data[1] & 0x40) s->broken = YES;
    length -= data[0];
    if (s->filled + length > (int)sizeof s->image) {
        s->broken = YES;
        return;
    }
    memcpy(s->image + s->filled, data + data[0], length);
    s->filled += length;
}

static void finished(void *context, IOReturn result, void *unused) {
    Batch *batch = context;
    Stream *s = batch->stream;
    s->pending--;
    if (result == kIOReturnAborted || s->done) return;
    for (int i = 0; i < BatchFrames && !s->done; i++) {
        if (batch->frames[i].frStatus && batch->frames[i].frStatus != kIOReturnUnderrun) s->broken = YES;
        payload(s, batch->data + i * s->packet, batch->frames[i].frActCount);
    }
    if (!s->done) submit(batch);
}

// Ask for the first grayscale format and return the packet size it needs.
static int negotiate(Device device) {
    uint8_t size[2] = {0}, probe[64] = {0};
    if (control(device, GetLength, 1 << 8, StreamInterface, size, 2)) return 0;
    int length = size[0] | size[1] << 8;
    if (length < 26 || length > (int)sizeof probe) return 0;
    if (control(device, GetCurrent, 1 << 8, StreamInterface, probe, length)) return 0;
    probe[0] = 1; // keep the frame interval
    probe[1] = 0;
    probe[2] = 1; // format
    probe[3] = 1; // frame size
    if (control(device, SetCurrent, 1 << 8, StreamInterface, probe, length)) return 0;
    if (control(device, GetCurrent, 1 << 8, StreamInterface, probe, length)) return 0;
    if (control(device, SetCurrent, 2 << 8, StreamInterface, probe, length)) return 0;
    return probe[22] | probe[23] << 8 | probe[24] << 16;
}

static NSString *stream(Device device, Interface interface, double seconds, BOOL (^frame)(const uint8_t *)) {
    int wanted = negotiate(device);
    if (!wanted) return @"The infrared camera refused its video format.";
    Stream *s = calloc(1, sizeof *s);
    s->interface = interface;
    s->frame = frame;
    s->toggle = -1;
    // The alternate settings differ in packet size. Take the smallest that fits.
    UInt8 direction, number, type, interval, chosen = 0;
    UInt16 size;
    for (UInt8 alternate = 1; alternate <= 7 && !chosen; alternate++) {
        if ((*interface)->SetAlternateInterface(interface, alternate)) break;
        if ((*interface)->GetPipeProperties(interface, 1, &direction, &number, &type, &size, &interval)) break;
        UInt32 packet = size;
        IOUSBEndpointProperties endpoint = {
            .bVersion = kUSBEndpointPropertiesVersion3, .bAlternateSetting = alternate, .bDirection = direction,
            .bEndpointNumber = number};
        if (!(*interface)->GetPipePropertiesV3(interface, 1, &endpoint)) packet = endpoint.wMaxPacketSize * (endpoint.bMult + 1);
        if ((int)packet >= wanted || alternate == 7) {
            chosen = alternate;
            s->packet = packet;
        }
    }
    CFRunLoopSourceRef source = NULL;
    AbsoluteTime now;
    if (!chosen || (*interface)->CreateInterfaceAsyncEventSource(interface, &source) ||
        (*interface)->GetBusFrameNumber(interface, &s->next, &now)) {
        free(s);
        return @"The infrared stream could not be opened.";
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
    IOReturn lit = illuminate(device, YES);
    s->next += 30;
    for (int i = 0; i < Batches; i++) {
        s->batches[i].stream = s;
        s->batches[i].data = malloc(BatchFrames * s->packet);
        submit(&s->batches[i]);
    }
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
    while (!s->done && CFAbsoluteTimeGetCurrent() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    s->done = YES;
    (*interface)->AbortPipe(interface, 1);
    for (int i = 0; i < 40 && s->pending; i++) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    illuminate(device, NO);
    CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
    IOReturn error = s->error;
    if (!s->pending) { // a request still in flight owns this memory
        for (int i = 0; i < Batches; i++) free(s->batches[i].data);
        free(s);
    }
    if (lit) return @"The infrared light did not turn on.";
    return error ? [NSString stringWithFormat:@"The infrared stream stopped (0x%x).", error] : nil;
}

static Device openDevice;
static Interface openInterface;

void IRClose(void) {
    if (openInterface) {
        (*openInterface)->USBInterfaceClose(openInterface);
        (*openInterface)->Release(openInterface);
    }
    if (openDevice) (*openDevice)->Release(openDevice);
    openInterface = NULL;
    openDevice = NULL;
}

NSString *IRCapture(double seconds, BOOL (^frame)(const uint8_t *)) {
    NSMutableDictionary *match = CFBridgingRelease(IOServiceMatching("IOUSBHostDevice"));
    match[@"idVendor"] = @0x13d3;
    match[@"idProduct"] = @0x56eb;
    io_service_t service = IOServiceGetMatchingService(0, (CFDictionaryRef)CFBridgingRetain(match));
    if (!service) return @"The camera is not connected.";
    Device device = plugin(service, kIOUSBDeviceUserClientTypeID, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID320));
    IOObjectRelease(service);
    if (!device) return @"The camera could not be opened.";
    IOUSBFindInterfaceRequest find = {14, 2, kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare};
    io_iterator_t list = 0;
    (*device)->CreateInterfaceIterator(device, &find, &list);
    Interface interface = NULL;
    for (io_service_t candidate; (candidate = IOIteratorNext(list)); IOObjectRelease(candidate)) {
        Interface found = plugin(candidate, kIOUSBInterfaceUserClientTypeID, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID700));
        UInt8 number = 0;
        if (found && !(*found)->GetInterfaceNumber(found, &number) && number == StreamInterface) interface = found;
        else if (found) (*found)->Release(found);
    }
    if (list) IOObjectRelease(list);
    NSString *problem = @"The infrared camera was not found.";
    if (interface) {
        IOReturn opened = (*interface)->USBInterfaceOpen(interface);
        // The program that looked last may still be stopping it.
        for (int i = 0; opened == kIOReturnExclusiveAccess && i < 30; i++) {
            usleep(100000);
            opened = (*interface)->USBInterfaceOpen(interface);
        }
        problem = opened ? [NSString stringWithFormat:@"The infrared camera is in use (0x%x).", opened]
                         : stream(device, interface, seconds, frame);
    }
    openInterface = interface;
    openDevice = device;
    return problem;
}
