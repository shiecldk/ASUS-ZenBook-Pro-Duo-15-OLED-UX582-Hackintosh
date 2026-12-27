// The HelloID window: what opening HelloID.app shows. It runs as the person at the laptop and only borrows
// administrator rights to save or delete the face prints. Like Touch ID, both need the typed password.
#import "Panel.h"
#import "Setup.h"
#import <Security/Security.h>
#import <security/pam_appl.h>
#import <security/openpam.h>

// face.m
NSArray<NSData *> *collect(NSString **problem);
NSArray<NSString *> *exceptions(uid_t user);
BOOL automaticLogin(const char *name);

static NSString *const Tool = @"/usr/local/libexec/ux582-face";

static BOOL correct(NSString *password) {
    const struct pam_conv quiet = {.conv = openpam_nullconv};
    pam_handle_t *handle = NULL;
    const BOOL ok = password.length && pam_start("checkpw", NSUserName().UTF8String, &quiet, &handle) == PAM_SUCCESS &&
        pam_set_item(handle, PAM_AUTHTOK, password.UTF8String) == PAM_SUCCESS && pam_authenticate(handle, 0) == PAM_SUCCESS;
    if (handle) pam_end(handle, PAM_SUCCESS);
    return ok;
}

// The person's password, or nil if they gave up. The usual macOS dialog will not do, because a face can answer it.
static NSString *askPassword(NSString *reason) {
    NSAlert *alert = [[NSAlert alloc] init];
    NSSecureTextField *field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 228, 24)];
    field.placeholderString = @"Password";
    alert.icon = FaceIcon(256);
    alert.messageText = @"Enter Your Password";
    alert.informativeText = reason;
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert addButtonWithTitle:@"OK"];
    [alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\e";
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        if (correct(field.stringValue)) return field.stringValue;
        alert.informativeText = @"That password is not correct. Try again.";
        field.stringValue = @"";
    }
    return nil;
}

// Run the installed tool as root. The prints travel through a pipe, never through a file or the argument list.
static BOOL asRoot(NSString *action, NSData *input, NSString *password) {
    // With the name and password at hand macOS does not ask again.
    const char *name = NSUserName().UTF8String, *secret = password.UTF8String;
    AuthorizationItem known[] = {{kAuthorizationEnvironmentUsername, strlen(name), (void *)name, 0},
        {kAuthorizationEnvironmentPassword, strlen(secret), (void *)secret, 0}};
    AuthorizationItem run = {kAuthorizationRightExecute, strlen(Tool.fileSystemRepresentation), (void *)Tool.fileSystemRepresentation, 0};
    const AuthorizationRights wanted = {1, &run};
    const AuthorizationEnvironment answers = {2, known};
    AuthorizationRef rights = NULL;
    if (AuthorizationCreate(&wanted, &answers, kAuthorizationFlagInteractionAllowed | kAuthorizationFlagExtendRights, &rights)) return NO;
    char *arguments[] = {(char *)action.UTF8String, NULL};
    FILE *pipe = NULL;
    char answer[64] = {0};
    if (!AuthorizationExecuteWithPrivileges(rights, Tool.fileSystemRepresentation, kAuthorizationFlagDefaults, arguments, &pipe)) {
        fwrite(input.bytes, 1, input.length, pipe);
        fflush(pipe);
        shutdown(fileno(pipe), SHUT_WR);
        fgets(answer, sizeof answer, pipe);
        fclose(pipe);
    }
    AuthorizationFree(rights, kAuthorizationFlagDefaults);
    return !strcmp(answer, "done\n");
}

static BOOL active(void) {
    return [[NSString stringWithContentsOfFile:@"/etc/pam.d/screensaver" encoding:NSUTF8StringEncoding error:nil]
        containsString:@"\nauth       sufficient     /usr/local/libexec/pam_ux582_face.so"];
}

// The two places where Apple always wants the typed password first. A click ends the alert, so the loop can ask for it.
static NSArray<NSButton *> *exceptionBoxes(void) {
    NSArray *chosen = exceptions(getuid());
    NSMutableArray *boxes = [NSMutableArray array];
    for (NSArray *one in @[@[@"restart", @"After a restart"], @[@"logout", @"After a logout"]]) {
        NSButton *box = [NSButton checkboxWithTitle:one[1] target:NSApp action:@selector(stopModal)];
        box.identifier = one[0];
        box.state = [chosen containsObject:one[0]];
        box.enabled = automaticLogin(NSUserName().UTF8String);
        [boxes addObject:box];
    }
    return boxes;
}

int AppRun(void) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSMenu *bar = [[NSMenu alloc] init], *menu = [[NSMenu alloc] init];
    [menu addItemWithTitle:@"Quit HelloID" action:@selector(terminate:) keyEquivalent:@"q"];
    [bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = menu;
    app.mainMenu = bar;
    NSString *result = nil;
    while (YES) {
        NSAlert *alert = [[NSAlert alloc] init];
        const BOOL on = active();
        alert.icon = FaceIcon(256);
        alert.messageText = @"HelloID";
        alert.informativeText = result ?: on
            ? @"HelloID is on. Look at the camera to unlock this Mac and answer password dialogs."
            : @"Look at the camera to unlock this Mac and answer password dialogs. Your password always works too.";
        [alert addButtonWithTitle:on ? @"Set Up Again" : @"Set Up HelloID"];
        [alert addButtonWithTitle:@"Close"].keyEquivalent = @"\e";
        NSArray<NSButton *> *boxes = exceptionBoxes();
        if (on) {
            [alert addButtonWithTitle:@"Turn Off"];
            NSTextField *title = [NSTextField labelWithString:boxes[0].enabled
                ? @"Work without typing the password first:" : @"These need automatic login:"];
            NSStackView *stack = [NSStackView stackViewWithViews:[@[title] arrayByAddingObjectsFromArray:boxes]];
            for (NSControl *line in stack.views) line.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
            stack.orientation = NSUserInterfaceLayoutOrientationVertical;
            stack.alignment = NSLayoutAttributeLeading;
            stack.frame = (NSRect){.size = stack.fittingSize};
            alert.accessoryView = stack;
        }
        [app activateIgnoringOtherApps:YES];
        const NSModalResponse choice = [alert runModal];
        if (choice == NSAlertSecondButtonReturn) return 0;
        NSString *password = askPassword(choice == NSAlertThirdButtonReturn ? @"This turns HelloID off and deletes your face data."
            : choice == NSModalResponseStop ? @"HelloID needs it to change this setting." : @"HelloID needs it before it stores a face.");
        if (!password) {
            result = nil;
            continue;
        }
        if (choice == NSAlertThirdButtonReturn) {
            result = asRoot(@"remove", nil, password) ? @"HelloID is off and your face data is deleted." : @"HelloID could not be turned off completely. Try again.";
            continue;
        }
        if (choice == NSModalResponseStop) {
            NSMutableArray *chosen = [NSMutableArray array];
            for (NSButton *box in boxes) if (box.state) [chosen addObject:box.identifier];
            NSData *list = [NSPropertyListSerialization dataWithPropertyList:chosen format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            result = asRoot(@"settings", list, password) ? nil : @"The setting did not change. macOS needs an administrator's approval.";
            continue;
        }
        NSString *problem = nil;
        NSArray *prints = collect(&problem);
        if (!prints) result = [@"Nothing was saved. " stringByAppendingString:problem ?: @"The circle was not finished."];
        else {
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:prints format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            result = asRoot(@"store", data, password) ? nil : @"HelloID was not set up. macOS needs an administrator's approval.";
        }
    }
}
