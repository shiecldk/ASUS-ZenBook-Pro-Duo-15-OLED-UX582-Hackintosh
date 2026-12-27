// PAM module: succeed when ux582-face recognises the user. Every other outcome falls through to the password.
// In the account step it reports an accepted password, because the limits on faces count from there.
#include "Limits.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/AuthSession.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static const char tool[] = "/usr/local/libexec/ux582-face";
static const char mark[] = "ux582.typed", refused[] = "ux582.refused";

// The exit status of the tool, or -1 if it did not end by itself within the given tenths of a second.
static int run(const char *action, const char *user, const char *service, int tenths) {
    char *arguments[] = {(char *)tool, (char *)action, (char *)user, (char *)service, NULL}, *environment[] = {NULL};
    pid_t child;
    int status;
    if (posix_spawn(&child, tool, NULL, NULL, arguments, environment)) return -1;
    for (int i = 0; i < tenths; i++) {
        const pid_t ended = waitpid(child, &status, WNOHANG);
        if (ended == child) return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
        if (ended < 0) return -1;
        usleep(100000);
    }
    kill(child, SIGKILL);
    waitpid(child, &status, 0);
    return -1;
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *handle, int flags, int count, const char **options) {
    (void)flags, (void)options;
    const char *user = NULL, *typed = NULL, *service = NULL;
    const void *no = NULL;
    SessionAttributeBits session = 0;
    // Someone who typed a password on the lock screen wants that checked, not the camera.
    const bool given = pam_get_item(handle, PAM_AUTHTOK, (const void **)&typed) == PAM_SUCCESS && typed && *typed;
    // PAM forgets the password before the account step, so note here that there was one.
    pam_set_data(handle, mark, given ? (void *)mark : NULL, NULL);
    if (given) return PAM_IGNORE;
    // The second rule, with an option, ends the request after a failed look. Otherwise macOS would check the empty
    // password, which takes two seconds and counts as a wrong one.
    if (count) return pam_get_data(handle, refused, &no) == PAM_SUCCESS && no ? PAM_AUTH_ERR : PAM_IGNORE;
    pam_set_data(handle, refused, NULL, NULL);
    // Only for someone at the laptop. A remote shell has no graphic session.
    if (SessionGetInfo(callerSecuritySession, NULL, &session) || !(session & sessionHasGraphicAccess) ||
        (session & sessionIsRemote) || (getuid() && geteuid()) || pam_get_user(handle, &user, NULL) != PAM_SUCCESS || !user)
        return PAM_IGNORE;
    if (pam_get_item(handle, PAM_SERVICE, (const void **)&service) != PAM_SUCCESS || !service) return PAM_IGNORE;
    // The lock screen of Tahoe has a second name.
    if (!strcmp(service, "screensaver_new")) service = "screensaver";
    // A look takes four seconds, and the sheet offers another one for 15.
    const int result = run("verify", user, service, 1200);
    if (result == PasswordNeeded) pam_set_data(handle, refused, (void *)refused, NULL);
    return result ? PAM_AUTH_ERR : PAM_SUCCESS;
}

PAM_EXTERN int pam_sm_acct_mgmt(pam_handle_t *handle, int flags, int count, const char **options) {
    (void)flags, (void)count, (void)options;
    const void *given = NULL;
    const char *user = NULL;
    if (pam_get_data(handle, mark, &given) == PAM_SUCCESS && given && pam_get_user(handle, &user, NULL) == PAM_SUCCESS && user)
        run("typed", user, NULL, 20);
    return PAM_IGNORE;
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *handle, int flags, int count, const char **options) {
    (void)handle, (void)flags, (void)count, (void)options;
    return PAM_SUCCESS;
}
