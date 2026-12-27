# HelloID

Unlocks the lock screen and answers administrator dialogs with the UX582's infrared camera. It is off until you turn it on, and your password always works.

HelloID is not Face ID. This laptop has no depth sensor and no Secure Enclave. Use it for convenience, and read the [risks](#risks) first.

## Install

```sh
sudo bash build.sh install
```

Open **HelloID** in Applications and choose **Set Up HelloID**. The same window sets it up again or turns it off, which also deletes the face data. Each of these asks for your typed password.

| Where | How to use it |
|---|---|
| Lock screen | Starts by itself after the screens wake if [ScreenPad Workspace](../ScreenPadWorkspace) runs. Otherwise leave the password empty and press Return |
| Administrator dialogs | Leave the password empty and press Return |
| `sudo` | Always asks for the password |

Apps that call Touch ID directly, keychain dialogs, and FileVault still need the password.

## When only the password works

These are [Apple's rules for Touch ID](https://support.apple.com/guide/security/sec9479035f1/web), as far as this laptop allows:

- after a restart, until you have typed the password once
- at the login window after a logout
- after five looks in a row that saw a face but not yours
- after 48 hours without unlocking the Mac
- after 156 hours without typing the password, if your face has not unlocked the Mac in the last four hours

Two switches in the HelloID window drop the first two rules. Both are off at first and work only with automatic login.

In System Settings, Lock Screen, set "Require password after screen saver begins or display is turned off" to **Immediately**. With a delay, macOS opens the desktop without asking anyone.

## How it works

The camera alternates its infrared light. HelloID compares each lit picture with the unlit one, so a face on a phone or monitor should fail. It then compares a face print from Apple's Vision framework with yours and needs two matches in a row. Only the prints are stored, in a folder that only root can read. Pictures are never saved.

A PAM module asks for the look. `build.sh` installs it, and **Set Up HelloID** adds its lines to `/etc/pam.d/authorization`, `/etc/pam.d/screensaver`, and, on Tahoe, `/etc/pam.d/screensaver_new`. HelloID checks that macOS accepts the changed files and restores the originals if it does not. It answers only for the person whose session is on the laptop's own screen. On any error, macOS asks for the password.

At the login window HelloID never answers yes, because macOS would then try the empty password on the keychain. It cancels the request, and macOS logs in the way it does after a restart.

Locking the screen also locks the keys of saved passwords. With automatic login macOS keeps your password in `/etc/kcpassword`. After a match on the lock screen, HelloID reads it there and hands it to the keychain service. Without automatic login, passwords saved in iCloud Keychain stay locked until you type yours.

## Risks

- With automatic login, anyone can restart the laptop and see your desktop.
- A face printed on paper might pass. HelloID has no depth, blink, or gaze check, and nobody has tried this yet.
- Someone who looks very similar to you might pass.
- A program with Accessibility access could open an administrator dialog and press Return while you look at the screen.
- HelloID uses private macOS interfaces. An update can stop it, and the password then takes over. Updates also replace the files in `/etc/pam.d`, so set HelloID up again after each one.

## Tested

- UX582LR with macOS 13.7.8 and 26.7.5. One person has enrolled, and nobody else has tried to unlock that laptop.
- The lock screen opened in 3.3 seconds and an administrator dialog in 3 seconds.
- With nobody in front of the camera, the lock screen, the dialog, and the login window stayed closed.
- The switch for the login window was tried with a simulated match, not with a real face.
- On a public set of 400 ordinary photos of 40 people, none of 77,221 pairs of different people matched, and 2.0% of the pairs of the same person were missed. Pictures from this camera may give other numbers.
