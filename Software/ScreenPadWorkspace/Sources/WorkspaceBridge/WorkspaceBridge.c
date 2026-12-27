#include "WorkspaceBridge.h"
#include <Carbon/Carbon.h>
#include <CoreGraphics/CoreGraphics.h>
#include <string.h>

bool SPDisplayBytes(uint32_t display, uint8_t *out, uint32_t capacity) {
    if (!display || !out || capacity != sizeof(CFUUIDBytes)) return false;
    CFUUIDRef key = CGDisplayCreateUUIDFromDisplayID(display);
    if (!key) return false;
    CFUUIDBytes bytes = CFUUIDGetUUIDBytes(key);
    CFRelease(key);
    memcpy(out, &bytes, sizeof(bytes));
    return true;
}

bool SPSecureInput(void) {
    return IsSecureEventInputEnabled() != 0;
}

#ifdef __APPLE__
extern AXError _AXUIElementGetWindow(AXUIElementRef window, CGWindowID *number) __attribute__((weak_import));

AXError SPWindowNumber(AXUIElementRef window, CGWindowID *number) {
    return _AXUIElementGetWindow ? _AXUIElementGetWindow(window, number) : kAXErrorNotImplemented;
}
#endif

// Index order matches WorkspaceShortcut. No event tap and no general key listener.
static const UInt32 keys[] = {
    kVK_UpArrow, kVK_DownArrow, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
    kVK_ANSI_S, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_Z, kVK_ANSI_B, kVK_F18
};
enum { count = sizeof(keys) / sizeof(keys[0]), signature = 0x53505753 };
static EventHotKeyRef refs[count];
static UInt32 registrations[count];
static UInt32 serial;
static bool held[count];
static double lastPress[count];
static EventHandlerRef observer;
static SPActionHandler callback;

static OSStatus receive(EventHandlerCallRef next, EventRef event, void *info) {
    (void)next; (void)info;
    EventHotKeyID key;
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
                                        NULL, sizeof(key), NULL, &key);
    if (status != noErr || key.signature != signature || !callback) return eventNotHandledErr;
    for (UInt32 i = 0; i < count; ++i) {
        if (!SPIsRegistered(i, key.id)) continue;
        if (GetEventKind(event) == kEventHotKeyReleased) {
            if (GetEventTime(event) >= lastPress[i]) held[i] = false;
        } else if (GetEventKind(event) == kEventHotKeyPressed && !held[i]) {
            // Swift captures focus on delivery. A stalled event queue can
            // otherwise turn an old press into a command for a new window.
            // Consume rejected presses until release so repeats cannot act.
            const double issued = GetEventTime(event);
            const double now = GetCurrentEventTime();
            if (issued <= lastPress[i]) return noErr;
            held[i] = true;
            if (issued <= now) {
                lastPress[i] = issued;
                if (now - issued < 0.250 && !SPSecureInput()) callback(i, key.id);
            }
        }
        return noErr;
    }
    return eventNotHandledErr;
}

bool SPIsRegistered(uint32_t action, uint32_t registration) {
    return action < count && refs[action] && registration && registrations[action] == registration;
}

bool SPRegister(uint32_t action, SPActionHandler handler) {
    if (action >= count || refs[action] || !handler || (callback && callback != handler)) return false;
    if (serial == UINT32_MAX) return false;
    if (!observer) {
        const EventTypeSpec events[] = {
            { kEventClassKeyboard, kEventHotKeyPressed },
            { kEventClassKeyboard, kEventHotKeyReleased }
        };
        if (InstallApplicationEventHandler(receive, 2, events, NULL, &observer) != noErr) return false;
    }
    callback = handler;
    // Leave old identities retired across unregister, wake, and re-registration.
    const EventHotKeyID key = { signature, ++serial };
    EventHotKeyRef ref = NULL;
    // SSDT-ATKD turns the ASUS Task Swap key into a plain F18 press.
    const UInt32 modifiers = keys[action] == kVK_F18 ? 0 : controlKey | optionKey | cmdKey;
    if (RegisterEventHotKey(keys[action], modifiers, key,
                            GetApplicationEventTarget(), 0, &ref) != noErr || !ref) return false;
    refs[action] = ref;
    registrations[action] = key.id;
    return true;
}

void SPUnregisterAll(void) {
    callback = NULL;
    for (unsigned int i = 0; i < count; ++i) {
        registrations[i] = 0;
        lastPress[i] = 0;
        held[i] = false;
        if (refs[i] && UnregisterEventHotKey(refs[i]) == noErr) refs[i] = NULL;
    }
    if (observer && RemoveEventHandler(observer) == noErr) observer = NULL;
}
