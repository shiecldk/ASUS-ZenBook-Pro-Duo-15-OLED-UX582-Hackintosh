# ScreenPad Workspace and Fan Control

**ScreenPad Workspace** is a menu bar app for the two screens of the UX582LR. It puts a tool bar on the ScreenPad, places windows in zones, swaps the windows of both screens, and sets the brightness and the fans. **Fan Control** is a smaller app with only the fans.

Brightness and fans need [PanelFirmware](../../Drivers/PanelFirmware), which is in the EFI folder. The rest works without it.

## Build

```sh
bash build.sh
```

This puts both apps into `~/Applications`. To start one at login, add it in System Settings, General, Login Items.

## First start

1. Turn off mirroring, unplug other monitors, and put the ScreenPad below the main screen in System Settings, Displays.
2. Choose **Recovery and pairing** in the app's menu, then **Identify displays**. Confirm that A is on the main screen and B on the ScreenPad.
3. Choose **Request Accessibility**. The app needs it to move the windows of other apps. macOS may ask again after a new build.

## The bar

It sits on any edge of the ScreenPad. Drag its icon to move it, or click the icon for its menu:

- **Full bar** has every tool, and **Thin strip** the most used ones in one row. **Touch Bar** adds the macOS Touch Bar of the app in front.
- **Stay**, **Fade**, or **Hide when idle** decides what happens after five seconds without use.
- **Brightness follows the main screen** dims both together.

A window you drag stops at the bar. Push on, and it goes underneath or to the other screen.

## Keys

While the app runs, the Task Swap key swaps the windows of both screens, F10 turns the cameras off and on, F12 opens Siri, F8 opens the display settings, F9 locks the screen, and F11 opens Screenshot.

You can turn on more shortcuts under **Input**. All of them use Control + Option + Command:

| Key | Action |
|---|---|
| Up, Down | Send the window to the other screen |
| 1, 2, 3 | Left, center, or right third of the ScreenPad |
| S | Swap the windows of both screens |
| F | Find a window by app or title |
| R | Bring back the saved layout |
| Z | Undo |
| B | Hide or show the bar |

Drop zones for dragged windows are under **Input** too, and halves, two thirds, and full width under **Layouts**.

## Fans

Choose Quiet, Standard, Performance, Full speed, or Custom. For Custom, drag the points of the curve in **Fans** or in Fan Control. The fan controller follows the curve by itself, so cooling goes on if the app quits. After a restart the curve returns once one of the apps runs.

## Other tools

- **Task Groups** opens up to eight apps in saved places.
- **Quick Keys** presses menu commands of the app in front. It only knows English menus.
- **Reader** shows one text file across both screens.
- **Scratchpad** is a page to draw on. Closing it erases the drawing.
- If [HelloID](../HelloID) is on, the app starts it on the lock screen after the screens wake.

## Limits

- Dialogs and minimized, hidden, or full-screen windows are never moved, and neither are windows on other monitors.
- The Touch Bar uses private functions of macOS and can stop working after an update.
- Tested on macOS 13.7.8 and 26.7.5 on one laptop.
