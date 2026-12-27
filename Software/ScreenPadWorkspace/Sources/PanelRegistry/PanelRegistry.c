#include "PanelRegistry.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <string.h>

enum { spUpper, spLower, spPanelCount };
enum { spRoot, spPlatform, spExpert, spPCI0, spBridge, spGPU, spFrame, spConnection, spScreen, spDepth };
enum { spMaxChildren = 32 };

typedef struct {
    uint32_t vendor, product, height, index, connector;
    const char *location, *displayClass;
    CFIndex length;
} Panel;

static const Panel panels[spPanelCount] = {
    {0x4c83, 0x4143, 2160, 0, 0x0002, "0", "AppleBacklightDisplay", 256},
    {0x09e5, 0x085f, 1100, 3, 0x0400, "3", "AppleDisplay", 128},
};

static bool listed(CGDirectDisplayID a, CGDirectDisplayID b, CGDirectDisplayID extra, bool online) {
    // Leave one spare slot to detect truncation. List order can change.
    CGDirectDisplayID ids[4] = {0};
    uint32_t count = 0;
    CGError error = online ? CGGetOnlineDisplayList(4, ids, &count)
                           : CGGetActiveDisplayList(4, ids, &count);
    if (error != kCGErrorSuccess || count != (extra ? 3u : 2u)) return false;
    bool upper = false, lower = false, external = false;
    for (uint32_t i = 0; i < count; ++i) {
        if (ids[i] == a) upper = true;
        if (ids[i] == b) lower = true;
        if (ids[i] == extra) external = true;
    }
    return upper && lower && (!extra || external);
}

static bool desktop(const CGDirectDisplayID ids[spPanelCount], CGDirectDisplayID extra, bool active) {
    if (!listed(ids[spUpper], ids[spLower], extra, true) ||
        !listed(ids[spUpper], ids[spLower], active ? extra : 0, false) ||
        CGMainDisplayID() != ids[spUpper]) return false;
    if (extra) {
        if (CGDisplayIsOnline(extra) != 1 || CGDisplayIsActive(extra) != active ||
            CGDisplayIsAsleep(extra) != !active || CGDisplayIsBuiltin(extra) || CGDisplayIsMain(extra) ||
            CGDisplayIsInMirrorSet(extra) || CGDisplayIsInHWMirrorSet(extra) ||
            CGDisplayMirrorsDisplay(extra) != kCGNullDirectDisplay) return false;
        uint32_t vendor = CGDisplayVendorNumber(extra), model = CGDisplayModelNumber(extra);
        if (!vendor || !model || vendor == UINT32_MAX || model == UINT32_MAX) return false;
        for (unsigned i = 0; i < spPanelCount; ++i)
            if (vendor == panels[i].vendor && model == panels[i].product) return false;
    }
    for (unsigned i = 0; i < spPanelCount; ++i) {
        CGDirectDisplayID id = ids[i];
        if (CGDisplayIsOnline(id) != 1 || CGDisplayIsActive(id) != 1 ||
            CGDisplayIsAsleep(id) || CGDisplayIsMain(id) != (i == spUpper) ||
            CGDisplayIsBuiltin(id) != (i == spUpper) || CGDisplayRotation(id) != 0.0 ||
            CGDisplayIsInMirrorSet(id) || CGDisplayIsInHWMirrorSet(id) ||
            CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay ||
            CGDisplayVendorNumber(id) != panels[i].vendor ||
            CGDisplayModelNumber(id) != panels[i].product) return false;
    }
    return true;
}

static io_service_t acquireFrame(CGDirectDisplayID display) {
    // Core Graphics owns the returned send right. Retain our own reference
    // before any registry call, even when two lookups yield the same port.
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#endif
    io_service_t borrowed = CGDisplayIOServicePort(display);
#if defined(__clang__)
#pragma clang diagnostic pop
#endif
    return borrowed && IOObjectRetain(borrowed) == KERN_SUCCESS ? borrowed : 0;
}

static bool drop(io_object_t object) {
    return !object || IOObjectRelease(object) == KERN_SUCCESS;
}

static uint64_t identity(io_registry_entry_t entry) {
    uint64_t id = 0;
    if (!entry || IORegistryEntryGetRegistryEntryID(entry, &id) != KERN_SUCCESS ||
        id == UINT64_MAX) return 0;
    return id;
}

static bool absent(io_registry_entry_t entry, CFStringRef key) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!value) return true;
    CFRelease(value);
    return false;
}

static bool number(io_registry_entry_t entry, CFStringRef key, uint32_t expected) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!value) return false;
    int64_t n = -1;
    bool ok = CFGetTypeID(value) == CFNumberGetTypeID() &&
              !CFNumberIsFloatType((CFNumberRef)value) &&
              CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &n) && n == expected;
    CFRelease(value);
    return ok;
}

static bool data(io_registry_entry_t entry, CFStringRef key, CFIndex length, uint32_t expected) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!value) return false;
    bool ok = CFGetTypeID(value) == CFDataGetTypeID() &&
              CFDataGetLength((CFDataRef)value) == length;
    const UInt8 *p = ok ? CFDataGetBytePtr((CFDataRef)value) : NULL;
    if (p) {
        for (CFIndex i = 0; i < length; ++i) {
            if (p[i] != (expected & 0xff)) ok = false;
            expected >>= 8;
        }
    }
    ok = ok && p != NULL;
    CFRelease(value);
    return ok;
}

static bool timing(const UInt8 *t, uint32_t height) {
    unsigned x = t[2] | ((t[4] & 0xf0u) << 4);
    unsigned y = t[5] | ((t[7] & 0xf0u) << 4);
    unsigned xb = t[3] | ((t[4] & 15u) << 8);
    unsigned yb = t[6] | ((t[7] & 15u) << 8);
    unsigned xp = t[8] | ((t[11] & 0xc0u) << 2);
    unsigned yp = (t[10] >> 4) | ((t[11] & 12u) << 2);
    unsigned xw = t[9] | ((t[11] & 0x30u) << 4);
    unsigned yw = (t[10] & 15u) | ((t[11] & 3u) << 4);
    return (t[0] || t[1]) && !(t[17] & 0x80) && x == 3840 && y == height &&
           xw && yw && xp + xw <= xb && yp + yw <= yb;
}

static bool edid(CFTypeRef value, const Panel *panel) {
    static const UInt8 header[8] = {0, 255, 255, 255, 255, 255, 255, 0};
    if (!value || CFGetTypeID(value) != CFDataGetTypeID() ||
        CFDataGetLength((CFDataRef)value) != panel->length) return false;
    const UInt8 *p = CFDataGetBytePtr((CFDataRef)value);
    if (!p || memcmp(p, header, sizeof header) || (1 + p[126]) * 128 != panel->length ||
        (256u * p[8] + p[9]) != panel->vendor || (256u * p[11] + p[10]) != panel->product ||
        p[18] != 1 || p[19] > 4 || (p[19] < 4 && !(p[24] & 2)) || !(p[20] & 128) ||
        !timing(p + 54, panel->height)) return false;
    for (CFIndex block = 0; block < panel->length; block += 128) {
        if (block && !p[block]) return false;
        unsigned sum = 0;
        for (int i = 0; i < 128; ++i) sum += p[block + i];
        if (sum & 255) return false;
    }
    return true;
}

// Each nonzero return from either walk transfers one reference.
static io_registry_entry_t onlyParent(io_registry_entry_t child) {
    io_iterator_t iterator = 0;
    if (IORegistryEntryGetParentIterator(child, kIOServicePlane, &iterator) != KERN_SUCCESS ||
        !iterator) return 0;
    io_object_t one = IOIteratorNext(iterator);
    io_object_t extra = one ? IOIteratorNext(iterator) : 0;
    bool ok = one && !extra && IOIteratorIsValid(iterator);
    if (!drop(extra)) ok = false;
    if (!drop(iterator)) ok = false;
    if (ok) return one;
    drop(one);
    return 0;
}

static bool className(io_object_t object, io_name_t name) {
    return IOObjectGetClass(object, name) == KERN_SUCCESS && name[0] &&
           memchr(name, 0, sizeof(io_name_t));
}

static io_registry_entry_t displayChild(io_registry_entry_t parent, const char *expected) {
    io_iterator_t iterator = 0;
    if (IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator) != KERN_SUCCESS ||
        !iterator) return 0;
    io_registry_entry_t match = 0;
    bool ok = false;
    for (unsigned i = 0; i <= spMaxChildren; ++i) {
        io_object_t child = IOIteratorNext(iterator);
        if (!child) {
            ok = IOIteratorIsValid(iterator) && match;
            break;
        }
        io_name_t type = {0};
        if (i == spMaxChildren || !className(child, type)) {
            drop(child);
            break;
        }
        // A framebuffer can have unrelated clients. A second connection or
        // display, even of another subclass, makes the branch ambiguous.
        if (!strcmp(type, "IODisplayConnect") || !strcmp(type, "AppleDisplay") ||
            !strcmp(type, "AppleBacklightDisplay") || !strcmp(type, "IODisplay") ||
            IOObjectConformsTo(child, "IODisplayConnect") || IOObjectConformsTo(child, "IODisplay")) {
            if (match || strcmp(type, expected)) {
                drop(child);
                break;
            }
            match = child;
        } else if (!drop(child)) break;
    }
    if (!drop(iterator)) ok = false;
    if (ok) return match;
    drop(match);
    return 0;
}

static bool node(io_registry_entry_t entry, unsigned step, const Panel *panel) {
    static const char *const classes[] = {
        "IORegistryEntry", "IOPlatformExpertDevice", "AppleACPIPlatformExpert",
        "IOACPIPlatformDevice", "AppleACPIPCI", "IOPCIDevice", "AppleIntelFramebuffer",
        "IODisplayConnect"
    };
    static const char *const names[spDepth] = {
        [spRoot] = "Root", [spPCI0] = "PCI0", [spGPU] = "IGPU", [spConnection] = "display0"
    };
    const char *location = step == spFrame ? panel->location :
                           step == spGPU ? "2" : step == spPCI0 ? "0" : NULL;
    const char *expected = step == spScreen ? panel->displayClass : classes[step];
    io_name_t type = {0}, name = {0}, address = {0};
    if ((step != spRoot && !IORegistryEntryInPlane(entry, kIOServicePlane)) ||
        !absent(entry, CFSTR("IOPCITunnelled")) ||
        !absent(entry, CFSTR("IOClassNameOverride")) ||
        !className(entry, type) || strcmp(type, expected)) return false;
    if (names[step] &&
        (IORegistryEntryGetNameInPlane(entry, kIOServicePlane, name) != KERN_SUCCESS ||
         strncmp(name, names[step], sizeof name))) return false;
    if (location &&
        (IORegistryEntryGetLocationInPlane(entry, kIOServicePlane, address) != KERN_SUCCESS ||
         strncmp(address, location, sizeof address))) return false;
    if (step == spGPU)
        return data(entry, CFSTR("vendor-id"), 4, 0x8086) &&
               data(entry, CFSTR("device-id"), 4, 0x9bc4) &&
               data(entry, CFSTR("class-code"), 4, 0x030000) &&
               data(entry, CFSTR("built-in"), 1, 0);
    if (step == spFrame)
        return number(entry, CFSTR("IOFBDependentIndex"), panel->index) &&
               data(entry, CFSTR("connector-type"), 4, panel->connector) &&
               number(entry, CFSTR("IOFBTransform"), 0);
    if (step == spScreen)
        return number(entry, CFSTR("DisplayVendorID"), panel->vendor) &&
               number(entry, CFSTR("DisplayProductID"), panel->product);
    return true;
}

typedef struct {
    uint64_t ids[spDepth];
    CFTypeRef property;
    bool hasOriginal;
} Route;

static bool reverseLink(io_registry_entry_t child, uint64_t parentID) {
    io_registry_entry_t parent = onlyParent(child);
    bool ok = parent && identity(parent) == parentID;
    return drop(parent) && ok;
}

// The caller owns the framebuffer and releases the property even on failure.
static bool walk(io_service_t frame, const Panel *panel, uint64_t rootID, Route *route) {
    io_registry_entry_t path[spDepth] = {[spFrame] = frame};
    bool ok = false;
    for (int i = spFrame; i > spRoot; --i) {
        path[i - 1] = onlyParent(path[i]);
        if (!path[i - 1]) goto done;
    }
    path[spConnection] = displayChild(frame, "IODisplayConnect");
    if (!path[spConnection]) goto done;
    path[spScreen] = displayChild(path[spConnection], panel->displayClass);
    if (!path[spScreen]) goto done;
    for (unsigned i = 0; i < spDepth; ++i) {
        uint64_t id = identity(path[i]);
        if (!id || (i == spRoot && id != rootID) || !node(path[i], i, panel)) goto done;
        for (unsigned j = 0; j < i; ++j)
            if (id == route->ids[j]) goto done;
        route->ids[i] = id;
    }
    if (!reverseLink(path[spConnection], route->ids[spFrame]) ||
        !reverseLink(path[spScreen], route->ids[spConnection])) goto done;

    route->property = IORegistryEntryCreateCFProperty(
        path[spScreen], CFSTR("IODisplayEDID"), kCFAllocatorDefault, 0);
    if (!edid(route->property, panel)) goto done;
    CFTypeRef original = IORegistryEntryCreateCFProperty(
        path[spScreen], CFSTR("IODisplayEDIDOriginal"), kCFAllocatorDefault, 0);
    route->hasOriginal = original != NULL;
    if (original) {
        bool same = edid(original, panel) && CFEqual(original, route->property);
        CFRelease(original);
        if (!same) goto done;
    }
    ok = true;
done:
    for (unsigned i = 0; i < spDepth; ++i)
        if (i != spFrame && !drop(path[i])) ok = false;
    return ok;
}

static bool oneProvider(const Route routes[spPanelCount]) {
    for (unsigned i = 0; i <= spGPU; ++i)
        if (routes[spUpper].ids[i] != routes[spLower].ids[i]) return false;
    for (unsigned i = spFrame; i < spDepth; ++i)
        for (unsigned j = spFrame; j < spDepth; ++j)
            if (routes[spUpper].ids[i] == routes[spLower].ids[j]) return false;
    return true;
}

// Acquire both mappings before reading either route. Never use a port name
// itself as a registry identity. The two walks take opposite orders.
static bool observe(const CGDirectDisplayID ids[spPanelCount], Route routes[spPanelCount],
                    unsigned first) {
    io_registry_entry_t root = IORegistryGetRootEntry(kIOMainPortDefault);
    uint64_t rootID = identity(root);
    if (!drop(root) || !rootID) return false;

    io_service_t frames[spPanelCount] = {0};
    uint64_t keys[spPanelCount] = {0};
    bool ok = false;
    for (unsigned i = 0; i < spPanelCount; ++i) {
        frames[i] = acquireFrame(ids[i]);
        keys[i] = identity(frames[i]);
        if (!keys[i]) goto done;
    }
    if (keys[spUpper] == keys[spLower]) goto done;
    for (unsigned n = 0; n < spPanelCount; ++n) {
        unsigned i = n ? 1 - first : first;
        if (!walk(frames[i], &panels[i], rootID, &routes[i]) ||
            routes[i].ids[spFrame] != keys[i]) goto done;
    }
    ok = oneProvider(routes);
done:
    for (unsigned i = 0; i < spPanelCount; ++i)
        if (!drop(frames[i])) ok = false;
    return ok;
}

// A retained port can still have its old registry ID after a detach. Rejoin
// the last CG mapping to the provider and both direct display edges.
static bool stillAttached(CGDirectDisplayID id, unsigned panel, const Route *route) {
    io_service_t frame = acquireFrame(id);
    io_registry_entry_t gpu = 0, connection = 0, screen = 0;
    bool ok = false;
    if (identity(frame) != route->ids[spFrame] ||
        !IORegistryEntryInPlane(frame, kIOServicePlane)) goto done;
    gpu = onlyParent(frame);
    if (identity(gpu) != route->ids[spGPU]) goto done;
    connection = displayChild(frame, "IODisplayConnect");
    if (identity(connection) != route->ids[spConnection] ||
        !IORegistryEntryInPlane(connection, kIOServicePlane) ||
        !reverseLink(connection, route->ids[spFrame])) goto done;
    screen = displayChild(connection, panels[panel].displayClass);
    ok = identity(screen) == route->ids[spScreen] &&
         IORegistryEntryInPlane(screen, kIOServicePlane) &&
         reverseLink(screen, route->ids[spConnection]);
    // Both framebuffers must still name the same GPU. Check its parent once,
    // after the last display, while we still own the GPU reference.
    if (ok && panel == spPanelCount - 1)
        ok = IORegistryEntryInPlane(gpu, kIOServicePlane) && reverseLink(gpu, route->ids[spBridge]);
done:
    if (!drop(screen)) ok = false;
    if (!drop(connection)) ok = false;
    if (!drop(gpu)) ok = false;
    return drop(frame) && ok;
}

static bool verifyPair(uint32_t upper, uint32_t lower, uint32_t extra, bool active) {
    if (!upper || !lower || upper == lower) return false;
    const CGDirectDisplayID ids[spPanelCount] = {upper, lower};
    Route before[spPanelCount] = {0}, after[spPanelCount] = {0};
    bool ok = desktop(ids, extra, active) && observe(ids, before, spUpper) &&
              desktop(ids, extra, active) && observe(ids, after, spLower);
    for (unsigned i = 0; ok && i < spPanelCount; ++i) {
        ok = !memcmp(before[i].ids, after[i].ids, sizeof before[i].ids) &&
             before[i].hasOriginal == after[i].hasOriginal &&
             CFEqual(before[i].property, after[i].property);
    }
    for (unsigned i = 0; i < spPanelCount; ++i) {
        if (before[i].property) CFRelease(before[i].property);
        if (after[i].property) CFRelease(after[i].property);
    }
    for (unsigned i = 0; ok && i < spPanelCount; ++i)
        ok = stillAttached(ids[i], i, &before[i]);
    return ok && desktop(ids, extra, active);
}

bool SPHasIntegratedPair(uint32_t upper, uint32_t lower) {
    return verifyPair(upper, lower, 0, false);
}

bool SPHasIntegratedPairWithExternal(uint32_t upper, uint32_t lower, uint32_t external, bool active) {
    if (!external || external == UINT32_MAX || external == upper || external == lower) return false;
    return verifyPair(upper, lower, external, active);
}
