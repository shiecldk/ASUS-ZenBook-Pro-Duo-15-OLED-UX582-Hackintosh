// Run on macOS: xcrun clang -fobjc-arc -framework Cocoa -framework AVFoundation Setup.m Setup_test.m -o /tmp/t && /tmp/t
#import "Setup.h"
#import <assert.h>

int main(void) {
    assert(SetupPart(CGPointMake(0, 0)) == -1 && SetupPart(CGPointMake(0.15, 0.05)) == -1);
    assert(SetupPart(CGPointMake(0, 0.3)) == 0);     // up
    assert(SetupPart(CGPointMake(0.3, 0.22)) == 1);
    assert(SetupPart(CGPointMake(0.4, 0)) == 2);     // right
    assert(SetupPart(CGPointMake(0, -0.3)) == 4);    // down
    assert(SetupPart(CGPointMake(-0.4, 0)) == 6);    // left
    assert(SetupPart(CGPointMake(-0.3, 0.22)) == 7);
    return 0;
}
