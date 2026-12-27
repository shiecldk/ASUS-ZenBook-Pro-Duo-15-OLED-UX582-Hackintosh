// Run: cc Stored_test.c -o /tmp/t && /tmp/t
#include "Stored.h"
#include <assert.h>

int main(void) {
    char four[] = "\x09\xec\x21\x57\xd2\xbc\xdd\xea\xa3\xb9\x1f\x7d"; // "test" as macOS stores it
    assert(storedPassword(four, 12) == 4 && !strcmp(four, "test"));
    char twelve[] = "\x1c\xe8\x33\x42\xb3\xdd\xbc\x8b\xc2\xd8\x7e\x1f"; // the key starts again after 11 bytes
    assert(storedPassword(twelve, 12) == 12 && !memcmp(twelve, "aaaaaaaaaaab", 12));
    assert(storedPassword(four, 0) == 0 && storedPassword(four, -1) == 0); // empty or unreadable
    return 0;
}
