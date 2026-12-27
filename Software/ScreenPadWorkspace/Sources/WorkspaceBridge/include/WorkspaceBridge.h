#ifndef WORKSPACE_BRIDGE_H
#define WORKSPACE_BRIDGE_H
#include <stdint.h>
#include <stdbool.h>
#ifdef __APPLE__
#include <ApplicationServices/ApplicationServices.h>

/// The number WindowServer lists this window under. Accessibility has no public call for it.
AXError SPWindowNumber(AXUIElementRef window, CGWindowID *number);
#endif

/// Copy an opaque local display key. Never log it.
bool SPDisplayBytes(uint32_t display, uint8_t *out, uint32_t capacity);
bool SPSecureInput(void);

typedef void (*SPActionHandler)(uint32_t action, uint32_t registration);
bool SPIsRegistered(uint32_t action, uint32_t registration);
/// Register one of the ten predefined chords or the Task Swap key, returning false on conflicts.
bool SPRegister(uint32_t action, SPActionHandler handler);
void SPUnregisterAll(void);

/// Keep one of our own windows in place while desktops slide, as the Dock is. Call after each time it is ordered in.
void SPPinWindow(uint32_t window);
/// The desktop a display shows now, 0 when unknown. `full` is true for one that a full-screen app or Split View made.
uint64_t SPDesktop(uint32_t display, bool *full);

/// State read through PanelFirmware.kext. A value is -1 without the driver, and the level is -1 while the panel is off.
/// `rpm` is the left fan and `rightRPM` the right one.
/// Fan modes are 0 for Standard, 1 for Quiet and 2 for Performance. The driver steps them with the fan key.
/// `temperature` is the processor's as the fan controller sees it, -1 before version 1.5, which has no curves either.
/// `custom` is 1 while the fans follow `curve`, 0 in every other mode and -1 before the first request since the start.
/// `sustained` and `burst` are the power limits of the processor in watts.
typedef struct {
    int level, fan, rpm, rightRPM, temperature, custom, sustained, burst;
    bool fullSpeed;
    uint8_t curve[32];
} SPPanel;
SPPanel SPReadPanel(void);
/// The same as the driver read it last. This never waits for the firmware.
SPPanel SPLastPanel(void);
/// Accepts 10 through 255, the range Windows uses. Returns true once the firmware reports the new level.
bool SPSetPadLevel(int level);
bool SPSetFanMode(int mode);
/// The firmware offers no speeds in between. False hands the fans back to the current mode.
bool SPSetFanFullSpeed(bool on);
/// For the left and then the right fan eight temperatures in C and eight speeds in hundreds of rpm. It replaces the
/// fan table of the current mode until the next request for a mode or a restart. May take two seconds.
bool SPSetFanCurve(const uint8_t curve[32]);

/// Keys the firmware table reports. It has already handled the fan, ScreenPad, touchpad and Fn lock.
enum {
    SPKeyFan = 0x9D, SPKeyScreenPad = 0x6A, SPKeyTouchpad = 0x6B, SPKeyCamera = 0x85, SPKeyAssistant = 0x86,
    SPKeyFnLock = 0x4E, SPKeyFnUnlock = 0x4F
};
/// 1 on, 0 off, -1 unknown.
int SPTouchpadOn(void);
int SPCameraOn(void);
/// Off removes the color and infrared cameras from the system until they are turned on again.
bool SPSetCamera(bool on);
/// Call back on the main thread after each press. Returns false without a driver that reports them. Call once.
bool SPWatchKeys(void (*pressed)(int key));

/// The light macOS asks of the OLED, from 0 to 1 in proportion to its luminance. -1 when unknown.
double SPReadOLED(void);
/// Call back on the main thread at every change of it, several times during a fade. Call again whenever the panel may
/// have come back as another object.
bool SPWatchOLED(void (*changed)(void));

/// Tell the touchscreen driver which part of the desktop, in points, its panel covers. Zero size turns this off.
/// Returns false when the installed driver has no such setting.
bool SPSetTouchBounds(int product, int x, int y, int width, int height);
#endif
