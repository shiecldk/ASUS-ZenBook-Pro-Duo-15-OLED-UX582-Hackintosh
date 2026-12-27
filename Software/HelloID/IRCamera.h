// Reads the infrared stream of the UX582 camera (13d3:56eb). macOS lists only the colour camera, so this talks to the
// second video function directly. Microsoft documents the illumination control as MSXU_CONTROL_FACE_AUTHENTICATION.
#import <Foundation/Foundation.h>

enum { IRWidth = 640, IRHeight = 360 };

/// Calls back with each grayscale frame until it returns NO or the time runs out. Returns nil or an error message.
/// The camera stays open, because it takes a second to stop. IRClose stops it, and so does the end of the program.
NSString *IRCapture(double seconds, BOOL (^frame)(const uint8_t *pixels));
void IRClose(void);
