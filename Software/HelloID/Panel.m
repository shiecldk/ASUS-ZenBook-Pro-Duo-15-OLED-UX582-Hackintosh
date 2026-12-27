#import "Panel.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>

// Four corner brackets, or the four quarters of a circle. Both use the same number of points, so Core Animation can
// turn one into the other.
static CGPathRef corners(double s, BOOL circle) {
    enum { Points = 24 };
    const double edge = 0.12, radius = 0.14, arm = 0.2, arc = radius * M_PI_2, straight = arm - radius, all = arc + 2 * straight;
    CGMutablePathRef path = CGPathCreateMutable();
    for (int i = 0; i < 4; i++) {
        CGAffineTransform turn = CGAffineTransformMakeTranslation(s / 2, s / 2);
        turn = CGAffineTransformScale(CGAffineTransformRotate(turn, i * M_PI_2), s, s);
        for (int n = 0; n <= Points; n++) {
            const double t = (double)n / Points, along = t * all;
            double x, y; // from the middle of the glyph, for the lower left corner
            if (circle) {
                x = 0.4 * cos(M_PI + t * M_PI_2);
                y = 0.4 * sin(M_PI + t * M_PI_2);
            } else if (along < straight) {
                x = edge - 0.5;
                y = edge + arm - along - 0.5;
            } else if (along > straight + arc) {
                x = edge + radius + along - straight - arc - 0.5;
                y = edge - 0.5;
            } else {
                const double angle = M_PI + (along - straight) / radius;
                x = edge + radius + radius * cos(angle) - 0.5;
                y = edge + radius + radius * sin(angle) - 0.5;
            }
            if (n) CGPathAddLineToPoint(path, &turn, x, y);
            else CGPathMoveToPoint(path, &turn, x, y);
        }
    }
    return CFAutorelease(path);
}

@implementation FaceGlyph {
    CAShapeLayer *_face, *_frame, *_second, *_check;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    self.wantsLayer = YES;
    const double s = NSWidth(frame);
    CGMutablePathRef face = CGPathCreateMutable();
    for (int side = -1; side <= 1; side += 2) { // eyes
        CGPathMoveToPoint(face, NULL, s * (0.5 + side * 0.15), s * 0.63);
        CGPathAddLineToPoint(face, NULL, s * (0.5 + side * 0.15), s * 0.56);
    }
    CGPathMoveToPoint(face, NULL, s * 0.51, s * 0.63); // nose
    CGPathAddLineToPoint(face, NULL, s * 0.51, s * 0.48);
    CGPathAddQuadCurveToPoint(face, NULL, s * 0.51, s * 0.45, s * 0.47, s * 0.45);
    CGPathMoveToPoint(face, NULL, s * 0.36, s * 0.36); // smile
    CGPathAddQuadCurveToPoint(face, NULL, s * 0.5, s * 0.25, s * 0.64, s * 0.36);
    CGMutablePathRef check = CGPathCreateMutable();
    CGPathMoveToPoint(check, NULL, s * 0.33, s * 0.5);
    CGPathAddLineToPoint(check, NULL, s * 0.45, s * 0.38);
    CGPathAddLineToPoint(check, NULL, s * 0.68, s * 0.63);
    CAShapeLayer *(^stroke)(CGPathRef) = ^(CGPathRef path) {
        CAShapeLayer *layer = [CAShapeLayer layer];
        layer.frame = CGRectMake(0, 0, s, s);
        layer.path = path;
        layer.fillColor = NULL;
        layer.lineWidth = s * 0.05;
        layer.lineCap = kCALineCapRound;
        layer.lineJoin = kCALineJoinRound;
        [self.layer addSublayer:layer];
        return layer;
    };
    _face = stroke(face);
    _frame = stroke(corners(s, NO));
    _second = stroke(corners(s, YES));
    _check = stroke(check);
    CGPathRelease(face);
    CGPathRelease(check);
    [self setAccessibilityElement:YES];
    [self setAccessibilityRole:NSAccessibilityImageRole];
    self.state = GlyphIdle;
    return self;
}

- (void)updateLayer {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        const CGColorRef color = (self->_color ?: NSColor.systemBlueColor).CGColor;
        for (CAShapeLayer *layer in @[self->_face, self->_frame, self->_second, self->_check]) layer.strokeColor = color;
    }];
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

// Turn a ring in depth, the way Face ID does while it looks.
static void spin(CAShapeLayer *ring, double x, double y, double seconds) {
    CAKeyframeAnimation *turn = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    NSMutableArray *steps = [NSMutableArray array];
    for (int i = 0; i <= 12; i++) { // small steps, because Core Animation takes the short way round
        CATransform3D step = CATransform3DIdentity;
        step.m34 = -1 / (4 * ring.bounds.size.width);
        [steps addObject:@(CATransform3DRotate(step, i * M_PI / 6, x, y, 0))];
    }
    turn.values = steps;
    turn.duration = seconds;
    turn.repeatCount = HUGE_VALF;
    turn.beginTime = [ring convertTime:CACurrentMediaTime() fromLayer:nil] + 0.3; // after the corners have closed
    [ring addAnimation:turn forKey:@"spin"];
}

- (void)setState:(GlyphState)state {
    const BOOL ring = state == GlyphScanning || state == GlyphMatched, was = _state == GlyphScanning || _state == GlyphMatched;
    const BOOL still = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    _state = state;
    CGPathRef shape = corners(NSWidth(self.bounds), ring);
    if (ring != was && !still) {
        CABasicAnimation *morph = [CABasicAnimation animationWithKeyPath:@"path"];
        morph.fromValue = (__bridge id)_frame.path;
        morph.duration = 0.3;
        morph.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_frame addAnimation:morph forKey:@"morph"];
    }
    _frame.path = shape;
    // Without motion the face stays, so scanning never looks like an empty circle.
    _face.opacity = state == GlyphMatched || (ring && !still) ? 0 : 1;
    _second.opacity = state == GlyphScanning && !still ? 0.45 : 0;
    _check.opacity = state == GlyphMatched ? 1 : 0;
    _check.strokeEnd = state == GlyphMatched ? 1 : 0;
    [_frame removeAnimationForKey:@"spin"];
    [_second removeAnimationForKey:@"spin"];
    if (state == GlyphScanning && !still) {
        spin(_frame, 0.35, 1, 1.5);
        spin(_second, 1, -0.35, 1.5);
    }
    if (state == GlyphFailed && !still) {
        CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
        shake.values = @[@0, @-10, @10, @-7, @7, @-3, @0];
        shake.duration = 0.5;
        for (CAShapeLayer *layer in @[_face, _frame]) [layer addAnimation:shake forKey:@"shake"];
    }
    self.accessibilityLabel = state == GlyphMatched ? @"Face recognized" : state == GlyphFailed ? @"Face not recognized" : @"HelloID";
    self.needsDisplay = YES;
}
@end

NSImage *FaceIcon(double side) {
    FaceGlyph *glyph = [[FaceGlyph alloc] initWithFrame:NSMakeRect(0, 0, side * 0.6, side * 0.6)];
    glyph.color = NSColor.whiteColor;
    [glyph updateLayer];
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    const NSRect tile = NSInsetRect(NSMakeRect(0, 0, side, side), side * 0.1, side * 0.1); // the margin of macOS icons
    NSGradient *blue = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.05 green:0.36 blue:0.86 alpha:1]
        endingColor:[NSColor colorWithSRGBRed:0.24 green:0.62 blue:1 alpha:1]];
    [blue drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:tile xRadius:side * 0.18 yRadius:side * 0.18] angle:90];
    CGContextTranslateCTM(context.CGContext, side * 0.2, side * 0.2);
    [glyph.layer renderInContext:context.CGContext];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *icon = [[NSImage alloc] initWithSize:NSMakeSize(side, side)];
    [icon addRepresentation:bitmap];
    return icon;
}

@interface HelloPanel : NSPanel
@end
@implementation HelloPanel
- (BOOL)canBecomeKeyWindow {
    return NO;
}
+ (void)password:(id)sender {
    exit(UsePassword);
}
+ (void)again:(id)sender {
    exit(TryAgain);
}
@end

// The lock screen and macOS password dialogs cover every ordinary window. Private SkyLight calls put this one in a
// space above them.
static void raiseAbove(NSWindow *window) {
    void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    if (!sky) return;
    int (*connection)(void) = dlsym(sky, "SLSMainConnectionID");
    int (*create)(int, int, int) = dlsym(sky, "SLSSpaceCreate");
    int (*level)(int, int, int) = dlsym(sky, "SLSSpaceSetAbsoluteLevel");
    int (*show)(int, CFArrayRef) = dlsym(sky, "SLSShowSpaces");
    int (*add)(int, int, CFArrayRef, int) = dlsym(sky, "SLSSpaceAddWindowsAndRemoveFromSpaces");
    if (!connection || !create || !level || !show || !add) return;
    const int us = connection(), space = create(us, 1, 0);
    level(us, space, 400);
    show(us, (__bridge CFArrayRef)@[@(space)]);
    add(us, space, (__bridge CFArrayRef)@[@(window.windowNumber)], 7);
}

static NSTextField *text(NSString *string, NSFont *font, NSColor *color, NSRect frame) {
    NSTextField *label = [NSTextField wrappingLabelWithString:string];
    label.font = font;
    label.textColor = color;
    label.alignment = NSTextAlignmentCenter;
    label.selectable = NO;
    label.frame = frame;
    return label;
}

static NSButton *button(NSString *title, SEL action, double y) {
    NSButton *button = [NSButton buttonWithTitle:title target:HelloPanel.class action:action];
    button.controlSize = NSControlSizeLarge;
    button.frame = NSMakeRect(16, y, 228, 30);
    return button;
}

int PanelRun(NSString *service) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    // The sheet has the size and layout of the Touch ID one, and covers the password dialog it answers for.
    // The lock screen keeps its own password field, so only the glyph appears below it.
    const BOOL hint = [service isEqual:@"password"], lock = hint || [service isEqual:@"screensaver"];
    const NSSize size = hint ? NSMakeSize(260, 132) : lock ? NSMakeSize(132, 132) : NSMakeSize(260, 306);
    const NSRect screen = NSScreen.screens.firstObject.frame;
    const NSRect frame = NSMakeRect(NSMidX(screen) - size.width / 2,
        NSMaxY(screen) - NSHeight(screen) * (lock ? 0.6 : 0.2) - size.height, size.width, size.height);
    HelloPanel *panel = [[HelloPanel alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.level = NSScreenSaverWindowLevel;
    panel.canBecomeVisibleWithoutLogin = YES;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSVisualEffectView *glass = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    glass.material = lock ? NSVisualEffectMaterialHUDWindow : NSVisualEffectMaterialPopover;
    glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    glass.state = NSVisualEffectStateActive;
    const double radius = lock ? 26 : 12;
    NSImage *mask = [NSImage imageWithSize:NSMakeSize(radius * 2 + 1, radius * 2 + 1) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
        return YES;
    }];
    mask.capInsets = NSEdgeInsetsMake(radius, radius, radius, radius);
    mask.resizingMode = NSImageResizingModeStretch;
    glass.maskImage = mask;
    panel.contentView = glass;
    FaceGlyph *glyph = [[FaceGlyph alloc] initWithFrame:hint ? NSMakeRect(102, 60, 56, 56) : lock ? NSMakeRect(28, 28, 76, 76) : NSMakeRect(94, 214, 72, 72)];
    [glass addSubview:glyph];
    NSTextField *title = text(@"HelloID", [NSFont boldSystemFontOfSize:13], NSColor.labelColor, NSMakeRect(16, 176, 228, 18));
    NSTextField *body = text(@"Look at the camera or enter your password to allow this.", [NSFont systemFontOfSize:11], NSColor.labelColor, NSMakeRect(16, 112, 228, 56));
    NSButton *again = button(@"Try HelloID Again", @selector(again:), 54);
    if (!lock) {
        for (NSView *view in @[title, body, button(@"Use Password…", @selector(password:), 16)]) [glass addSubview:view];
    }
    if (hint) [glass addSubview:text(@"Your password is required to enable HelloID.", [NSFont systemFontOfSize:11], NSColor.labelColor, NSMakeRect(16, 18, 228, 30))];
    [panel orderFrontRegardless];
    raiseAbove(panel);
    if (hint) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); });
        [app run];
    }
    glyph.state = GlyphScanning;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char result = 0;
        if (read(STDIN_FILENO, &result, 1) != 1) exit(0); // the caller is gone
        dispatch_async(dispatch_get_main_queue(), ^{
            const BOOL matched = result == 'y';
            glyph.state = matched ? GlyphMatched : GlyphFailed;
            NSAccessibilityPostNotificationWithUserInfo(app, NSAccessibilityAnnouncementRequestedNotification,
                @{NSAccessibilityAnnouncementKey: glyph.accessibilityLabel, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh)});
            if (!matched && !lock) {
                title.stringValue = @"Face Not Recognized";
                body.stringValue = @"Try again or enter your password.";
                [glass addSubview:again];
            }
            const int64_t shown = matched || lock ? 900 * NSEC_PER_MSEC : RetrySeconds * NSEC_PER_SEC;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, shown), dispatch_get_main_queue(), ^{ exit(0); });
        });
        if (result != 'y' && !read(STDIN_FILENO, &result, 1)) exit(0); // the request was withdrawn
    });
    [app run];
    return 0;
}
