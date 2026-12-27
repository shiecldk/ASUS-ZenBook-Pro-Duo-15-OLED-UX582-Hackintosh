// The password that macOS keeps in /etc/kcpassword for automatic login. Only root can read the file, and a fixed key hides it.
#include <string.h>
#include <sys/types.h>

/// Uncover the contents of the file in place. The answer is the length of the password, which zeros follow.
static inline size_t storedPassword(char *text, ssize_t size) {
    static const unsigned char key[] = {0x7d, 0x89, 0x52, 0x23, 0xd2, 0xbc, 0xdd, 0xea, 0xa3, 0xb9, 0x1f};
    for (ssize_t i = 0; i < size; i++) text[i] ^= key[i % sizeof key];
    return size > 0 ? strnlen(text, size) : 0;
}
