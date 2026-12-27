// Run: cc Limits_test.c -o /tmp/t && /tmp/t
#include "Limits.h"
#include <assert.h>

int main(void) {
    const int64_t now = 1000 * Hour;
    const uint64_t start = 7;
    assert(!faceAllowed((struct History){0}, start, now)); // nothing typed yet
    assert(faceAllowed((struct History){.password = now, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now, .face = now, .start = start - 1}, start, now)); // the Mac was restarted
    assert(faceAllowed((struct History){.password = now - 48 * Hour, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now - 48 * Hour - 1, .start = start}, start, now));
    assert(faceAllowed((struct History){.password = now - 156 * Hour, .face = now - 47 * Hour, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now - 157 * Hour, .face = now - 5 * Hour, .start = start}, start, now));
    assert(faceAllowed((struct History){.password = now - 157 * Hour, .face = now - 4 * Hour, .start = start}, start, now));
    assert(faceAllowed((struct History){.password = now, .misses = Misses - 1, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now, .misses = Misses, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now, .misses = -1, .start = start}, start, now));
    assert(!faceAllowed((struct History){.password = now + 1, .start = start}, start, now)); // damaged

    const struct History before = {.password = now, .face = now, .start = start - 1};
    struct History h = passwordAccepted(before, start, 30, true, false); // automatic login after a restart
    assert(!faceAllowed(h, start, 40));
    h = passwordAccepted(h, start, 900, true, false); // typed at the login window after a logout
    assert(h.password == 900 && faceAllowed(h, start, 901));
    h.face = 2000;
    h.misses = 1;
    h = passwordAccepted(h, start, 2005, true, false); // automatic login after a face was accepted there
    assert(h.password == 900 && h.face == 2000 && h.misses == 1);
    assert(faceAllowed(passwordAccepted(before, start, 30, true, true), start, 40)); // the owner lets automatic login count
    assert(faceAllowed(passwordAccepted(before, start, 30, false, false), start, 40)); // typed
    return 0;
}
