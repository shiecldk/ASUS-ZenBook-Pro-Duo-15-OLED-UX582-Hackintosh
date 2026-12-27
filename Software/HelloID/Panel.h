// The HelloID panel: the same small sheet macOS shows for Touch ID, with a face instead of a fingerprint.
#import <Cocoa/Cocoa.h>

typedef NS_ENUM(int, GlyphState) { GlyphIdle, GlyphScanning, GlyphMatched, GlyphFailed };

/// A face in four corners. They close into a ring that turns in depth while scanning, and end in a check mark.
@interface FaceGlyph : NSView
@property(nonatomic) GlyphState state;
@property(nonatomic) NSColor *color; // nil picks one for the state
@end

/// The HelloID icon, drawn with the same glyph.
NSImage *FaceIcon(double side);

/// Exit statuses for the two buttons, and how long the sheet offers another try.
enum { UsePassword = 10, TryAgain = 11, RetrySeconds = 15 };

/// Show the panel until the pipe on standard input says how it ended. Returns the exit status of the process.
int PanelRun(NSString *service);
