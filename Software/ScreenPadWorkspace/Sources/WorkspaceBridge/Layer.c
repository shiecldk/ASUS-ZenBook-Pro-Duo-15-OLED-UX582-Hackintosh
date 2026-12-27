#include "WorkspaceBridge.h"
#include <dlfcn.h>

static void *skylight(void) {
    static void *server;
    if (!server) server = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    return server;
}

static CFArrayRef list(CFNumberType type, const void *value) {
    CFNumberRef number = CFNumberCreate(NULL, type, value);
    CFArrayRef array = CFArrayCreate(NULL, (const void **)&number, 1, &kCFTypeArrayCallBacks);
    CFRelease(number);
    return array;
}

// While desktops slide, the window server draws the glass of the windows on them as flat gray. After a swipe that
// springs back it stays gray. The Dock avoids this with a space of its own, which never slides. There is no public
// call for one. Level 0 sorts its windows among those of the desktop, so menus still open above them.
void SPPinWindow(uint32_t window) {
    static bool tried;
    static int connection;
    static CFArrayRef space;
    static int (*add)(int, CFArrayRef, CFArrayRef);
    if (!tried) {
        tried = true;
        void *server = skylight();
        if (!server) return;
        int (*connect)(void) = dlsym(server, "SLSMainConnectionID");
        uint64_t (*create)(int, int, CFDictionaryRef) = dlsym(server, "SLSSpaceCreate");
        int (*setLevel)(int, uint64_t, int) = dlsym(server, "SLSSpaceSetAbsoluteLevel");
        int (*show)(int, CFArrayRef) = dlsym(server, "SLSShowSpaces");
        add = dlsym(server, "SLSAddWindowsToSpaces");
        if (!connect || !create || !setLevel || !show || !add) return;
        connection = connect();
        const uint64_t created = create(connection, 1, NULL);
        if (!created) return;
        setLevel(connection, created, 0);
        space = list(kCFNumberSInt64Type, &created);
        show(connection, space);
    }
    if (!space) return;
    CFArrayRef windows = list(kCFNumberSInt32Type, &window);
    add(connection, windows, space);
    CFRelease(windows);
}

// There is no public call for this either. A window as large as the display can also be an ordinary one.
uint64_t SPDesktop(uint32_t display, bool *full) {
    *full = false;
    void *server = skylight();
    if (!server) return 0;
    int (*connect)(void) = dlsym(server, "SLSMainConnectionID");
    uint64_t (*current)(int, CFStringRef) = dlsym(server, "SLSManagedDisplayGetCurrentSpace");
    int (*type)(int, uint64_t) = dlsym(server, "SLSSpaceGetType");
    CFUUIDRef id = CGDisplayCreateUUIDFromDisplayID(display);
    if (!id) return 0;
    CFStringRef name = CFUUIDCreateString(NULL, id);
    uint64_t desktop = 0;
    if (connect && current && type) desktop = current(connect(), name);
    if (desktop) *full = type(connect(), desktop) == 4;
    CFRelease(name);
    CFRelease(id);
    return desktop;
}
