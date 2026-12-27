// When only the password will do. These are the rules Apple documents for Touch ID:
// https://support.apple.com/guide/security/sec9479035f1/web
#include <stdbool.h>
#include <stdint.h>

/// When the password was last typed and the Mac last unlocked by face, in seconds since the start of the Mac, the misses
/// since either, and which start that was. That clock runs during sleep and nobody can set it.
struct History {
    int64_t password, face, misses;
    uint64_t start;
};

enum { Misses = 5, Hour = 3600 };

/// The exit status of "ux582-face verify" for someone who uses HelloID and now has to type the password.
enum { PasswordNeeded = 2 };

static inline bool faceAllowed(struct History h, uint64_t start, int64_t now) {
    const int64_t unlock = h.face > h.password ? h.face : h.password;
    if (h.start != start || h.misses < 0 || h.misses >= Misses || unlock > now) return false;
    return now - unlock <= 48 * Hour && (now - h.password <= 156 * Hour || now - h.face <= 4 * Hour);
}

/// The history once macOS has accepted a password. At the login window of someone with automatic login (stored) it may be the
/// password macOS keeps, which nobody typed: at the first login after a start, and after a face was accepted there. That one
/// counts only if the owner chose so.
static inline struct History passwordAccepted(struct History h, uint64_t start, int64_t now, bool stored, bool counts) {
    if (stored && !counts && h.start != start) return (struct History){.misses = Misses, .start = start};
    if (stored && !counts && now - h.face < 60) return h;
    return (struct History){.password = now, .start = start};
}
