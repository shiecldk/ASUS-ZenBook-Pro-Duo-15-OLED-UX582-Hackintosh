// ux582-face: recognise the owner with the infrared camera.
//   sudo /usr/local/libexec/ux582-face enroll       store face prints for the user who ran sudo
//   sudo /usr/local/libexec/ux582-face test         try a match and show the score
//   sudo /usr/local/libexec/ux582-face on|off       use it for the lock screen and password dialogs, or stop
//   sudo /usr/local/libexec/ux582-face forget       delete the face prints
//   ux582-face verify USER SERVICE   exit status 0 on a match, 2 without one, 1 for someone who does not use HelloID.
//                                    At the login window it is 2 even on a match. The PAM module calls this as root.
//   ux582-face typed USER       the password was typed and accepted. The PAM module calls this as root too.
//   ux582-face look USER SERVICE   write y or n. "verify" starts this.
//   ux582-face keys USER        open the keys of saved passwords. "verify" starts this after a match on the lock screen.
//   ux582-face store|remove     save face prints from standard input, or delete them. HelloID.app calls this as root.
//   ux582-face settings         save the list of exceptions from standard input. HelloID.app calls this as root.
// The face prints come from the model inside Apple's Vision framework, through a private request. A macOS update can
// remove it, and then nothing matches and the password is asked as before. No image is ever stored.
#import "IRCamera.h"
#import "Limits.h"
#import "Panel.h"
#import "Setup.h"
#import "Stored.h"
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <Security/Security.h>
#import <Vision/Vision.h>
#import <dlfcn.h>
#import <libproc.h>
#import <objc/message.h>
#import <pwd.h>
#import <spawn.h>
#import <security/pam_appl.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import <uuid/uuid.h>

// On 400 public grayscale faces of 40 people, 0.85 accepted none of 78,000 wrong pairs and refused 0.7% of right ones.
static const double Threshold = 0.85;
// Measured with this revision, the newest one in Ventura. Another one scores differently, so without it nothing matches.
static const NSUInteger PrintRevision = 3737841667;
static NSString *const Folder = @"/Library/Application Support/UX582Face";
// The folder and its parent belong to root. /usr/local/lib does not on a Mac with Homebrew.
static const char Tool[] = "/usr/local/libexec/ux582-face";
static NSString *const Rule = @"auth       sufficient     /usr/local/libexec/pam_ux582_face.so";
// Ends a request without a face and without a password.
static NSString *const Stop = @"auth       requisite      /usr/local/libexec/pam_ux582_face.so typed";
// Reports a typed password that macOS accepted. It never decides anything.
static NSString *const Report = @"account    optional       /usr/local/libexec/pam_ux582_face.so";
// Where the owner does without the password that Apple asks for. Everyone may read this file, only root can write it.
static NSString *const Settings = @"/Library/Preferences/local.ux582.helloid.plist";

static NSString *storePath(const struct passwd *user) {
    return [Folder stringByAppendingFormat:@"/%u.plist", user->pw_uid];
}

static NSString *historyPath(const struct passwd *user) {
    return [Folder stringByAppendingFormat:@"/%u.history", user->pw_uid];
}

// The exceptions the owner chose in HelloID.app: "restart", "logout", both or none.
NSArray<NSString *> *exceptions(uid_t user) {
    NSArray *chosen = [NSDictionary dictionaryWithContentsOfFile:Settings][@(user).stringValue];
    return [chosen isKindOfClass:NSArray.class] ? chosen : @[];
}

static BOOL setExceptions(const struct passwd *user, NSArray *chosen) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:Settings] ?: [NSMutableDictionary dictionary];
    all[@(user->pw_uid).stringValue] = chosen.count ? chosen : nil;
    if (!all.count) return !unlink(Settings.fileSystemRepresentation) || errno == ENOENT;
    umask(022);
    return [all writeToFile:Settings atomically:YES];
}

// Read and change what Limits.h needs. NO means it could not be kept, and then only the password counts.
static BOOL history(const struct passwd *user, void (^change)(struct History *h)) {
    const int file = open(historyPath(user).fileSystemRepresentation, O_RDWR | O_CREAT | O_EXLOCK | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (file < 0) return NO;
    struct History h = {0};
    const ssize_t size = pread(file, &h, sizeof h, 0);
    if (size && size != sizeof h) h = (struct History){.misses = Misses}; // damaged
    change(&h);
    const BOOL kept = pwrite(file, &h, sizeof h, 0) == sizeof h;
    close(file);
    return kept;
}

// Another number for every start of the Mac, or 0.
static uint64_t thisStart(void) {
    char text[37] = {0};
    size_t size = sizeof text;
    uuid_t name;
    uint64_t start = 0;
    if (!sysctlbyname("kern.bootsessionuuid", text, &size, NULL, 0) && !uuid_parse(text, name)) memcpy(&start, name, sizeof start);
    return start;
}

static int64_t sinceStart(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / NSEC_PER_SEC;
}

// The login window belongs to root.
static BOOL loggedIn(const struct passwd *user) {
    struct stat console;
    return !stat("/dev/console", &console) && console.st_uid == user->pw_uid;
}

// Whether macOS keeps this person's password to log in by itself after a start.
BOOL automaticLogin(const char *name) {
    NSDictionary *login = [NSDictionary dictionaryWithContentsOfFile:@"/Library/Preferences/com.apple.loginwindow.plist"];
    return [login[@"autoLoginUser"] isEqual:@(name)];
}

static BOOL allowed(const struct passwd *user) {
    const uint64_t start = thisStart();
    const BOOL here = loggedIn(user) || (automaticLogin(user->pw_name) && [exceptions(user->pw_uid) containsObject:@"logout"]);
    __block struct History now = {0};
    return start && here && history(user, ^(struct History *h) { now = *h; }) && faceAllowed(now, start, sinceStart());
}

// The login window opens the keychain with what was typed. If that fails, it can make the typed text the new password of the
// keychain, and here nothing was typed. So never tell it yes. Let macOS log in by itself instead, with the password it keeps
// for that. It does so at the first login window after a start, and this file tells it that there was one.
static void logIn(void) {
    static const char *const seen = "/var/run/com.apple.loginwindow.didRunThisBoot";
    const pid_t helper = getppid();
    char name[32] = {0};
    if (proc_name(helper, name, sizeof name) <= 0 || strcmp(name, "authorizationhost")) return;
    sleep(1); // for the check mark
    if (unlink(seen)) return;
    // Without its helper the request fails, and the login window makes way for a new one. Leave the helper's group first,
    // because launchd ends that with it.
    setsid();
    kill(helper, SIGKILL);
    // The next login window writes the file. If none comes, write it here, or a later one would log in without a look.
    for (const int64_t end = sinceStart() + 10; sinceStart() < end && access(seen, F_OK);) usleep(100000);
    close(open(seen, O_CREAT | O_RDONLY, 0400));
}

// Locking the screen also locks the keys of saved passwords. macOS opens them again with what is in the password field, and
// after a look that is empty. So give it the password it keeps for automatic login. Without automatic login the keys stay
// locked until the password is typed.
static int openKeys(const struct passwd *user) {
    enum { Locked = 1, Locking = 2 };
    int (*state)(CFDictionaryRef) = dlsym(
        dlopen("/System/Library/PrivateFrameworks/MobileKeyBag.framework/MobileKeyBag", RTLD_LAZY), "MKBGetDeviceLockState");
    const int file = automaticLogin(user->pw_name) ? open("/etc/kcpassword", O_RDONLY | O_CLOEXEC) : -1;
    char password[256] = {0};
    const size_t length = storedPassword(password, read(file, password, sizeof password));
    // Go on as the user, or something in the keychain could end up belonging to root.
    if (!state || !length || setgid(user->pw_gid) || setuid(user->pw_uid)) return 1;
    // The keys are locked ten seconds after the screen, and macOS does not take the password for them before.
    BOOL unlocked = YES;
    for (int i = 0; i < 12 && unlocked && state(NULL) == Locking; i++) {
        sleep(1);
        NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        unlocked = session && ![session[@"CGSSessionScreenIsLocked"] boolValue];
    }
    SecKeychainRef login = NULL;
    NSString *path = [@(user->pw_dir) stringByAppendingPathComponent:@"Library/Keychains/login.keychain-db"];
    if (unlocked && state(NULL) == Locked && !SecKeychainOpen(path.fileSystemRepresentation, &login))
        SecKeychainUnlock(login, (UInt32)length, password, YES);
    return 0;
}

static double mean(const uint8_t *pixels, CGRect box) {
    long sum = 0, count = 0;
    for (int y = CGRectGetMinY(box); y < CGRectGetMaxY(box); y += 2)
        for (int x = CGRectGetMinX(box); x < CGRectGetMaxX(box); x += 2, count++) sum += pixels[y * IRWidth + x];
    return count ? (double)sum / count : 0;
}

// The print of the only face in a lit frame, or nil. The unlit frame shows whether the face reflects infrared light.
// With a pose, also measure where the face points, in radians: x grows to the person's right, y upwards.
static NSData *facePrint(NSData *lit, NSData *unlit, CGPoint *pose) {
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((CFDataRef)lit);
    CGImageRef image = CGImageCreate(
        IRWidth, IRHeight, 8, 8, IRWidth, gray, (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false, kCGRenderingIntentDefault);
    Class type = NSClassFromString(@"VNCreateFaceprintRequest");
    NSIndexSet *revisions = [type respondsToSelector:NSSelectorFromString(@"supportedPrivateRevisions")]
        ? [type valueForKey:@"supportedPrivateRevisions"] : nil;
    NSData *print = nil;
    if (image && [revisions containsIndex:PrintRevision]) {
        VNRequest *request = [[type alloc] init];
        NSError *error = nil;
        ((BOOL (*)(id, SEL, NSUInteger, NSError **))objc_msgSend)(
            request, NSSelectorFromString(@"setRevision:error:"), PrintRevision, &error);
        request.usesCPUOnly = YES; // preparing the graphics card takes a second in every new process
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
        if (!error && [handler performRequests:@[request] error:&error] && request.results.count == 1) {
            VNFaceObservation *face = request.results.firstObject;
            CGRect box = VNImageRectForNormalizedRect(face.boundingBox, IRWidth, IRHeight);
            box.origin.y = IRHeight - CGRectGetMaxY(box);
            box = CGRectIntersection(CGRectInset(box, box.size.width / 5, box.size.height / 5), CGRectMake(0, 0, IRWidth, IRHeight));
            const double on = mean(lit.bytes, box), off = mean(unlit.bytes, box);
            if (face.boundingBox.size.width * IRWidth >= 70 && on > off * 1.3 && on - off > 12)
                print = [[face valueForKey:@"faceprint"] valueForKey:@"descriptorData"];
            if (print && pose) {
                VNDetectFaceRectanglesRequest *angles = [[VNDetectFaceRectanglesRequest alloc] init];
                angles.revision = VNDetectFaceRectanglesRequestRevision3;
                VNFaceObservation *seen = [handler performRequests:@[angles] error:nil] && angles.results.count == 1 ? angles.results.firstObject : nil;
                if (seen.yaw && seen.pitch) *pose = CGPointMake(-seen.yaw.doubleValue, -seen.pitch.doubleValue);
                else print = nil;
            }
        }
    }
    CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(gray);
    return [print isKindOfClass:NSData.class] && print.length >= 256 ? [print copy] : nil;
}

static double similarity(NSData *a, NSData *b) {
    if (a.length != b.length) return 0;
    const float *x = a.bytes, *y = b.bytes;
    double xy = 0, xx = 0, yy = 0;
    for (NSUInteger i = 0; i < a.length / sizeof *x; i++) {
        xy += x[i] * y[i];
        xx += x[i] * x[i];
        yy += y[i] * y[i];
    }
    return xx > 0 && yy > 0 ? xy / sqrt(xx * yy) : 0;
}

// Call back with each face print. Recognition runs beside the stream, which must not wait for it.
static NSString *watch(double seconds, BOOL measured, BOOL (^found)(NSData *frame, NSData *print, CGPoint pose)) {
    dispatch_queue_t queue = dispatch_queue_create("face", DISPATCH_QUEUE_SERIAL);
    __block NSData *previous = nil;
    __block double before = 0;
    __block BOOL busy = NO, done = NO;
    NSString *problem = IRCapture(seconds, ^BOOL(const uint8_t *pixels) {
        const double level = mean(pixels, CGRectMake(0, 0, IRWidth, IRHeight));
        NSData *frame = [NSData dataWithBytes:pixels length:IRWidth * IRHeight], *unlit = previous;
        const BOOL lit = unlit && level > before * 1.02;
        previous = frame;
        before = level;
        @synchronized(queue) {
            if (done) return NO;
            if (!lit || busy) return YES;
            busy = YES;
        }
        dispatch_async(queue, ^{
            @autoreleasepool {
                CGPoint pose = CGPointZero;
                NSData *print = facePrint(frame, unlit, measured ? &pose : NULL);
                const BOOL more = found(frame, print, pose);
                @synchronized(queue) {
                    busy = NO;
                    if (!more) done = YES;
                }
            }
        });
        return YES;
    });
    dispatch_sync(queue, ^{});
    return problem;
}

// Run this tool once more with a pipe as its standard input (0) or output (1), and keep the other end.
static pid_t start(char *const arguments[], int file, int *mine) {
    int ends[2]; // 0 to read, 1 to write
    if (pipe(ends)) return -1;
    for (int i = 0; i < 2; i++) fcntl(ends[i], F_SETFD, FD_CLOEXEC);
    signal(SIGPIPE, SIG_IGN);
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_adddup2(&files, ends[file], file);
    // The answer about the face goes to the standard output of the look. The panel must not get hold of that.
    posix_spawn_file_actions_addopen(&files, !file, "/dev/null", O_RDWR, 0);
    char *environment[] = {NULL};
    pid_t child = -1;
    if (posix_spawn(&child, Tool, &files, NULL, arguments, environment)) child = -1;
    posix_spawn_file_actions_destroy(&files);
    close(ends[file]);
    *mine = ends[!file];
    return child;
}

// The panel runs in a process of its own, so trouble with the screen can never decide who gets in.
static pid_t openPanel(const char *service, int *result) {
    return start((char *[]){(char *)Tool, "panel", (char *)service, NULL}, STDIN_FILENO, result);
}

// So does the look, because the camera takes a second to stop, and until then the process that used it cannot end.
static BOOL ask(const char *user, const char *service) {
    int answer = -1;
    char yes = 0;
    return start((char *[]){(char *)Tool, "look", (char *)user, (char *)service, NULL}, STDOUT_FILENO, &answer) > 0 &&
        read(answer, &yes, 1) == 1 && yes == 'y';
}

static BOOL look(const struct passwd *user, const char *service, BOOL talk, int *answer) {
    NSArray<NSData *> *known = [NSArray arrayWithContentsOfFile:storePath(user)];
    if (!known.count) {
        if (talk) puts("No face prints yet. Run: sudo /usr/local/libexec/ux582-face enroll");
        return NO;
    }
    __block int matches = 0, faces = 0;
    __block BOOL lit = NO, dropped = NO;
    int result = -1;
    const CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    const pid_t panel = service ? openPanel(service, &result) : -1;
    __block double best = 0;
    NSString *problem = watch(4, NO, ^BOOL(NSData *frame, NSData *print, CGPoint pose) {
        int status = 0;
        if (panel > 0 && waitpid(panel, &status, WNOHANG) == panel && WIFEXITED(status) && WEXITSTATUS(status) == UsePassword) {
            *answer = UsePassword;
            matches = 0;
            return NO;
        }
        // Every wake needs a match of its own, so a look ends when the screens go dark. It may begin before they are on.
        // It also ends when someone types, because the password field waits for it.
        const BOOL dark = CGDisplayIsAsleep(CGMainDisplayID());
        // Not the hardware state: asking for that never returns at the login window of Tahoe.
        const double typed = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown);
        if (service && ((dark && lit) || typed < CFAbsoluteTimeGetCurrent() - began - 0.3)) {
            dropped = YES;
            matches = 0;
            return NO;
        }
        if (!dark) lit = YES;
        if (!print) return YES;
        double score = 0;
        for (NSData *one in known) score = MAX(score, similarity(one, print));
        faces++;
        best = MAX(best, score);
        matches = score >= Threshold ? matches + 1 : 0;
        return matches < 2; // two frames in a row
    });
    // Without a camera there was no look, so do not say the face was wrong. Go straight to the password.
    if ((dropped || (problem && !faces)) && panel > 0 && !*answer) {
        kill(panel, SIGKILL);
        waitpid(panel, NULL, 0);
        *answer = UsePassword;
    }
    const BOOL matched = matches >= 2;
    // Two faces are enough to match, so fewer are not a miss. Count before the panel waits for an answer.
    if (service && (matched || faces >= 2)) {
        const BOOL unlock = matched && !strcmp(service, "screensaver");
        if (!history(user, ^(struct History *h) {
            h->misses = matched ? 0 : h->misses + 1;
            if (unlock) h->face = sinceStart();
        })) matches = 0;
    }
    // Light the screens, as a finger on Touch ID does.
    IOPMAssertionID activity = kIOPMNullAssertionID;
    if (service && matches >= 2) IOPMAssertionDeclareUserActivity(CFSTR("HelloID"), kIOPMUserActiveLocal, &activity);
    if (result >= 0) write(result, matches >= 2 ? "y" : "n", 1);
    if (talk) printf("%s. Faces %d, best score %.2f, needed %.2f%s%s\n", matches >= 2 ? "Match" : "No match", faces, best, Threshold, problem ? ". " : "", problem.UTF8String ?: "");
    // On the lock screen the password field waits below the panel, so do not hold it up.
    if (matches < 2 && panel > 0 && !*answer && strcmp(service, "screensaver")) {
        IRClose(); // for the next look
        int status = 0;
        if (waitpid(panel, &status, 0) == panel && WIFEXITED(status)) *answer = WEXITSTATUS(status);
    }
    if (result >= 0) close(result);
    return matches >= 2;
}

static BOOL verify(const struct passwd *user, const char *service, BOOL talk) {
    int answer = TryAgain;
    while (answer == TryAgain) {
        if (service && !allowed(user)) {
            openPanel("password", &answer);
            return NO;
        }
        answer = 0;
        if (look(user, service, talk, &answer)) return YES;
    }
    return NO;
}

NSArray<NSData *> *collect(NSString **reason) {
    // Look straight ahead first, then turn the head once around. Each direction needs its own print.
    enum { Ahead = 3 };
    NSMutableArray<NSData *> *prints = [NSMutableArray array];
    __block CGPoint center = CGPointZero;
    __block unsigned filled = 0;
    __block CFAbsoluteTime last = 0;
    __block NSString *problem = nil;
    const BOOL finished = SetupRun(^(BOOL (^cancelled)(void), void (^show)(NSData *, unsigned, NSString *)) {
        problem = watch(90, YES, ^BOOL(NSData *frame, NSData *print, CGPoint pose) {
            NSString *hint = prints.count < Ahead ? @"Look straight at the screen." : @"Slowly move your head in a circle.";
            if (!print) hint = @"Keep your face in the circle.";
            else if (prints.count < Ahead) {
                const double shift = prints.count ? hypot(pose.x - center.x / prints.count, pose.y - center.y / prints.count) : 0;
                if (shift > 0.1 || (prints.count && similarity(prints[0], print) < 0.7)) {
                    [prints removeAllObjects];
                    center = CGPointZero;
                } else if (CFAbsoluteTimeGetCurrent() - last > 0.3) {
                    [prints addObject:print];
                    center = CGPointMake(center.x + pose.x, center.y + pose.y);
                    last = CFAbsoluteTimeGetCurrent();
                }
            } else {
                const int part = SetupPart(CGPointMake(pose.x - center.x / Ahead, pose.y - center.y / Ahead));
                double known = 0;
                for (NSData *one in prints) known = MAX(known, similarity(one, print));
                // Someone else's face never joins the set.
                if (part >= 0 && !(filled & 1u << part) && known >= 0.7) {
                    [prints addObject:print];
                    filled |= 1u << part;
                }
            }
            show(frame, filled, hint);
            return filled != SetupAll && !cancelled();
        });
        IRClose();
    });
    *reason = problem;
    return finished && filled == SetupAll ? prints : nil;
}

static int save(const struct passwd *user, NSArray<NSData *> *prints) {
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtPath:Folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    umask(077);
    if (![prints writeToFile:storePath(user) atomically:YES]) {
        puts("The face prints could not be saved.");
        return 1;
    }
    return 0;
}

static int enroll(const struct passwd *user) {
    puts("Follow the circle on the screen.");
    NSString *problem = nil;
    NSArray *prints = collect(&problem);
    if (!prints) return printf("Nothing was saved. %s\n", problem.UTF8String ?: "The circle was not finished."), 1;
    if (save(user, prints)) return 1;
    puts("Saved. Try: sudo /usr/local/libexec/ux582-face test");
    return 0;
}

int AppRun(void); // App.m

// Prints from the app: a list of equally long, plausible face prints and nothing else.
static BOOL usable(NSArray *prints) {
    if (![prints isKindOfClass:NSArray.class] || prints.count < 3 || prints.count > 32) return NO;
    const NSUInteger length = [prints[0] isKindOfClass:NSData.class] ? [prints[0] length] : 0;
    for (NSData *print in prints)
        if (![print isKindOfClass:NSData.class] || print.length != length || similarity(prints[0], print) < 0.3) return NO;
    return length >= 256 && length <= 65536;
}

// Whether PAM still accepts a rules file. sudo refuses to run at all with a broken one.
static BOOL loads(const char *service, const char *user) {
    const struct pam_conv talk = {0};
    pam_handle_t *handle = NULL;
    const BOOL ok = pam_start(service, user, &talk, &handle) == PAM_SUCCESS;
    if (handle) pam_end(handle, PAM_SUCCESS);
    return ok;
}

// Put the rule above the password rules, or take it out again. The write is atomic.
static BOOL apply(BOOL on, const char *service, const char *user) {
    NSString *path = [@"/etc/pam.d/" stringByAppendingString:@(service)];
    NSString *before = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray<NSString *> *lines = [[before componentsSeparatedByString:@"\n"] mutableCopy];
    for (NSString *rule in @[Rule, Stop, Report]) [lines removeObject:rule];
    // The file starts with a comment that also contains the word auth.
    for (NSString *rule in @[Stop, Rule, Report]) { // each goes above the one before
        const NSUInteger first = [lines indexOfObjectPassingTest:^BOOL(NSString *line, NSUInteger i, BOOL *stop) {
            return [line hasPrefix:rule == Report ? @"account" : @"auth"];
        }];
        if (!lines || first == NSNotFound) return NO;
        if (on) [lines insertObject:rule atIndex:first];
    }
    BOOL (^write)(NSString *) = ^BOOL(NSString *text) {
        return [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil] && !chmod(path.UTF8String, 0444);
    };
    if (write([lines componentsJoinedByString:@"\n"]) && loads(service, user)) return YES;
    write(before);
    return NO;
}

static BOOL use(BOOL on, const char *user) {
    // Like Touch ID, not for sudo. Earlier versions put a rule there.
    BOOL done = apply(NO, "sudo", user) & apply(on, "screensaver", user) & apply(on, "authorization", user);
    // Tahoe's lock screen goes by this file. Ventura has none.
    if (!access("/etc/pam.d/screensaver_new", F_OK)) done &= apply(on, "screensaver_new", user);
    // All or none.
    if (on && !done) use(NO, user);
    return done;
}

// HelloID.app saves something only after macOS accepted the typed password. That counts as it does on the lock screen.
static BOOL typedInApp(const struct passwd *owner) {
    return history(owner, ^(struct History *h) { *h = passwordAccepted(*h, thisStart(), sinceStart(), NO, NO); });
}

// Delete the face prints, what was counted for them and the exceptions.
static BOOL forget(const struct passwd *user) {
    unlink(historyPath(user).fileSystemRepresentation);
    return (!unlink(storePath(user).fileSystemRepresentation) || errno == ENOENT) && setExceptions(user, nil);
}

static int announce(BOOL done, BOOL on) {
    if (!done) puts(on ? "macOS did not accept the new rules. HelloID is off." : "Some rules could not be removed.");
    else if (on) puts("HelloID is on for the lock screen and password dialogs. Leave the password empty and press Return to use it.");
    else puts("macOS asks for the password only.");
    return !done;
}

// HelloID.app reads one word back.
static int reply(BOOL done) {
    puts(done ? "done" : "failed");
    return !done;
}

int main(int count, char **arguments) {
    @autoreleasepool {
        NSString *action = count > 1 ? @(arguments[1]) : @"";
        if (count > 2 && [action isEqual:@"panel"]) return PanelRun(@(arguments[2]));
        if (count > 2 && [action isEqual:@"icon"])
            return ![[FaceIcon(1024) TIFFRepresentation] writeToFile:@(arguments[2]) atomically:YES];
        const uid_t person = getuid();
        if (count < 2 && geteuid()) return AppRun();
        // The lock screen calls with only its real user as root.
        if (setuid(0)) return puts("Run this with sudo."), 1;
        const char *caller = getenv("SUDO_USER");
        if ([action isEqual:@"store"]) {
            const struct passwd *owner = getpwuid(person);
            NSArray *prints = [NSPropertyListSerialization propertyListWithData:[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile]
                options:0 format:NULL error:nil];
            const BOOL saved = owner && person && usable(prints) && !save(owner, prints);
            const BOOL done = saved && typedInApp(owner) && use(YES, owner->pw_name);
            if (saved && !done) unlink(storePath(owner).fileSystemRepresentation);
            return reply(done);
        }
        if ([action isEqual:@"remove"]) {
            const struct passwd *owner = getpwuid(person);
            return reply(owner && use(NO, owner->pw_name) && forget(owner));
        }
        if ([action isEqual:@"settings"]) {
            const struct passwd *owner = getpwuid(person);
            NSArray *chosen = [NSPropertyListSerialization propertyListWithData:[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile]
                options:0 format:NULL error:nil];
            return reply(owner && person && [chosen isKindOfClass:NSArray.class] && setExceptions(owner, chosen) && typedInApp(owner));
        }
        const struct passwd *user = getpwnam(count > 2 ? arguments[2] : caller ?: "root");
        if (!user) return 1;
        if (count > 3 && [action isEqual:@"look"]) return write(STDOUT_FILENO, verify(user, arguments[3], NO) ? "y" : "n", 1) != 1;
        if ([action isEqual:@"keys"]) return openKeys(user);
        if ([action isEqual:@"typed"]) {
            // Automatic login sends the stored password through PAM too.
            const BOOL stored = automaticLogin(user->pw_name) && !loggedIn(user);
            const BOOL counts = [exceptions(user->pw_uid) containsObject:@"restart"];
            return !history(user, ^(struct History *h) { *h = passwordAccepted(*h, thisStart(), sinceStart(), stored, counts); });
        }
        if (count > 3 && [action isEqual:@"verify"]) {
            if (access(storePath(user).fileSystemRepresentation, R_OK)) return 1;
            const BOOL inside = loggedIn(user);
            // To the person in front of it, the login window is another lock screen.
            if (!ask(user->pw_name, inside ? arguments[3] : "screensaver")) return PasswordNeeded;
            if (inside) {
                // In a process of its own, so that the screen does not wait for it. In a session of its own too, or launchd
                // ends it together with the program that asked for the look.
                char *keys[] = {(char *)Tool, "keys", user->pw_name, NULL}, *environment[] = {NULL};
                posix_spawnattr_t own;
                posix_spawnattr_init(&own);
                posix_spawnattr_setflags(&own, POSIX_SPAWN_SETSID);
                if (!strcmp(arguments[3], "screensaver")) posix_spawn(&(pid_t){0}, Tool, NULL, &own, keys, environment);
                return 0;
            }
            logIn();
            return PasswordNeeded;
        }
        if ([action isEqual:@"enroll"]) return enroll(user);
        if ([action isEqual:@"test"]) return !verify(user, NULL, YES);
        if ([action isEqual:@"on"]) return verify(user, NULL, YES) ? announce(use(YES, user->pw_name), YES) : 1;
        if ([action isEqual:@"off"]) return announce(use(NO, user->pw_name), NO);
        if ([action isEqual:@"forget"]) return announce(use(NO, user->pw_name), NO) | !forget(user);
        puts("usage: sudo ux582-face enroll | test | on | off | forget");
        return 1;
    }
}
