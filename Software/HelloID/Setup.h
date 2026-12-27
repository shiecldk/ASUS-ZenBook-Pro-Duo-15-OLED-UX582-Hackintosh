// The setup window: the camera picture inside a ring whose eight parts fill as the head turns towards them.
#import <Foundation/Foundation.h>

enum { SetupParts = 8, SetupAll = (1 << SetupParts) - 1 };

/// Which part of the ring a head turn points at, counted clockwise from the top, or -1 while it is too small.
int SetupPart(CGPoint turn);

/// Show the color camera, or the infrared frames when macOS does not allow the color one, while the infrared camera
/// does the recognizing. Show the window while the work runs beside it. Returns NO if the person closed the window.
BOOL SetupRun(void (^work)(BOOL (^cancelled)(void), void (^show)(NSData *frame, unsigned filled, NSString *hint)));
