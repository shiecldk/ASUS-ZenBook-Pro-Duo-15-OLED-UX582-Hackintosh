# CameraLight

Makes your face lighter when there is a window or a lamp behind you. It turns the camera's backlight compensation up and lets it use longer exposures in dim light. The camera forgets both when it loses power, so launchd runs this tool each time the camera appears.

```sh
clang -Wall -Werror -framework IOKit -framework CoreFoundation camera_light.c -o camera-light
sudo mkdir -p /usr/local/libexec
sudo install -m 755 camera-light /usr/local/libexec/
sudo install -m 644 local.ux582.camera-light.plist /Library/LaunchAgents/
```

Log out and in again to start it. Delete the two installed files to remove it.

It only changes camera `13d3:56eb` and was tested on macOS 13.7.8.
