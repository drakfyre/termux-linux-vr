# termux-linux-setup

A unified script to easily set up native Linux desktop environments (XFCE4, LXQt, MATE, KDE) on Android via Termux. Includes GPU acceleration, audio, Windows app support (Box64/Wine), the Chromium browser, and a comprehensive set of default tools.

## GPU acceleration

* **Meta Quest (Horizon OS):** uses VirGL, which forwards OpenGL to the headset's own Adreno driver (OpenGL ES 3.2, desktop OpenGL 2.1). Turnip/Zink can't work on Quest because Horizon OS blocks the GPU memory allocation Turnip needs. The VirGL server starts automatically with the desktop. Apps that can use OpenGL ES (Chromium, Godot's Compatibility renderer) get the most out of it.
* **Other Adreno phones:** Turnip + Zink (Vulkan).

Check it from a desktop terminal with `glxinfo -B | grep renderer`. On Quest it should say `virgl (Adreno ...)`.

Chromium needs no extra flags: it uses ANGLE on top of the GPU driver, so WebGL and WebGPU run on the GPU. Video decoding is software-only (no hardware decode is available).

## Bigger Termux:X11 window on Quest

Horizon OS opens Termux:X11 in a small 1024x640 panel. On a Quest, the setup script offers to patch the app so it opens at 1440x1000 instead. It rebuilds your installed Termux:X11 on the headset (with apktool) and re-signs it with a key made just for you (`~/.android-patch-key.jks`). Near the end you'll be asked to uninstall the official app and install the patched one.

The patch also fixes Shift-click and Ctrl-click with a Bluetooth keyboard. The stock app lets go of held Shift/Ctrl every time the controller pointer moves, so multi-selecting icons and files in XFCE doesn't work.

* After a Termux:X11 update, run `patch-termux-x11` again (or `patch-termux-x11 WIDTH HEIGHT` for a different size) and install the APK it makes. It installs over the old one.
* Keep `~/.android-patch-key.jks`. If you lose it, you'll have to uninstall Termux:X11 before installing a newly patched build.
* `~/start-linux.sh` starts X with `~/bin/termux-x11-patched`, because the stock `termux-x11` command rejects the re-signed app.

## Prerequisites

Before running this script, you must install the correct versions of the required applications on your Android device.

1. **Termux Base App**: Do not download Termux from the Google Play Store, as that version is broken and no longer receives updates. You must download the official, updated version from F-Droid:
   * [Download Termux (F-Droid)](https://f-droid.org/en/packages/com.termux/)

2. **Termux-X11 App**: This application acts as the display server (your monitor) to show the Linux desktop. **Note:** Termux-X11 is no longer available on F-Droid. You must download the official Companion APK (`app-arm64-v8a-debug.apk`) directly from their GitHub releases page:
   * [Download Termux-X11 Nightly (GitHub)](https://github.com/termux/termux-x11/releases/tag/nightly)

## How to Install

Once you have both applications installed on your phone, open the primary **Termux** app and paste the following command to automatically download and run the setup script:

```bash
curl -O https://raw.githubusercontent.com/drakfyre/termux-linux-vr/main/termux-linux-vr-setup.sh && chmod +x termux-linux-vr-setup.sh && ./termux-linux-vr-setup.sh
```

## Optional tools

Setup asks about each of these groups (yes/no). To add one later, run `install-extras` (it asks about each group), or name them: `install-extras claude quest`. `install-extras --list` shows the groups. Everything goes into `~/bin`, which the installer puts on your PATH. The sources live in [`tools/`](tools/).

* **claude**: helpers for [Claude Code](https://code.claude.com) (install Claude Code itself first).
  * `c` runs Claude in a tmux session, so closing the terminal doesn't end it. Run `c` again to get back to it; `c -c` / `c --resume` pass options through. Detach with Ctrl+B then D. Claude Code also uses Ctrl+B, so press it twice to send it to Claude. Its tmux settings (mouse scrolling, long history) are in `~/.config/c/tmux.conf`.
  * `claude-remote start|stop|status|attach` keeps `claude remote-control` running in the background so you can drive this device from the Claude app. Android always calls itself "localhost" (only root can rename it), so it makes Claude see a real name instead: your device model, or whatever you put in `~/.config/device-name`. Optional settings: `CLAUDE_REMOTE_NAME`, `CLAUDE_REMOTE_HOSTNAME`, `CLAUDE_REMOTE_DIR`, `CLAUDE_REMOTE_MODE`.
  * `claude-done "message"` pops up a notification (Android via the Termux:API app, plus the desktop's). Ask Claude to run it when it finishes a task.
* **quest** (Quest only): adb and headset tools.
  * `adb-quest`: Termux's own `adb` crashes on Quest before it even starts (its exported `__system_property_get` confuses Quest's memory allocator). This keeps a patched copy that works, re-patched automatically after updates. Plain `adb` runs it too.
  * `adb-port` finds this headset's Wireless debugging port over mDNS, so you can `adb connect 127.0.0.1:$(adb-port)`. Pair once first: `adb pair 127.0.0.1:<pairing port> <code>`.
  * `wireless-debug-settings` (desktop icon "Wireless Debugging") opens Android's real Wireless debugging page, which Horizon OS hides.
  * `vrshell-restart` (desktop icon "Restart Quest Home"): after a long uptime the Quest home can get stuck at a low frame rate. This force-stops it over adb, and it comes right back. Your Termux windows survive.
  * `apk-install`: double-clicking an APK in the file manager moves it to Download and opens Android's Files app there; tap it to install.
  * `adb-mirror-gui` (desktop icon "Mirror Device") lists devices with Wireless debugging on your Wi-Fi and mirrors/controls one with scrcpy (it offers pairing if needed). Name devices in `~/.config/adb-names` (`SERIAL Name` per line). `adb-mirror IP:PORT` is the command-line version.
  * `adb-notify "message" [title]` posts a notification on another Android device on your Wi-Fi (say, your phone) over wireless adb, with nothing installed on it. Put its adb serial in `~/.config/adb-notify`; it needs that device's Wireless debugging on and a one-time `adb pair`.
  * `quest-push HOST:PORT FOLDER [DEST]` copies a big folder to another Quest over wireless adb, with retries and a progress file.
* **x11**: desktop helpers.
  * `x11-kick-window 'title regex'`: on Termux:X11 + xfwm, new windows sometimes stay invisible until minimized and restored. This does that automatically (run it in the background just before opening the window).
  * `x11-toggle-keybar` (desktop icon "Toggle Button Bar") shows/hides Termux:X11's extra-keys bar.
  * `quest-app-menu` adds an Applications > Quest menu with every Android app on the device, icons included. Run it again after installing apps.
* **gpu**: launchers that use the real GPU.
  * `godot-gpu` runs Godot (`pkg install godot`) on the GPU through VirGL with the Compatibility renderer (~10x faster than software). It includes a small EGL fix that Godot 4.7 needs with Mesa 26.3+.
  * `blender-gpu` runs Blender 5 (TUR package `blender5`) with OpenGL 4.6 through Zink, on Android's own Adreno Vulkan driver. That needs the TUR package `pipetto-crypto-vulkan-icd-wrapper`, which the installer does **not** add for you: once it's installed, Mesa picks Zink for the whole desktop instead of VirGL. (In our tests that was as fast or faster, and much better for video in Chromium.) EEVEE crashes the Adreno shader compiler, so stay in Solid view and render with Cycles.
* **vault** (XFCE): `vault init` sets a password, then the "Open Vault" / "Close Vault" desktop icons open an encrypted folder in Thunar. Files are encrypted with rclone crypt (names too). While it's open they're decrypted on the fly in memory, never written to disk, and it closes itself after 10 idle minutes. Back up the vault's whole storage folder, both its encrypted data and its salt file: without the salt the password can't open it. `vault` with no arguments shows where it lives.

* **wifiadb** (Quest only): `wifi-adb on|off|toggle|status` (and desktop icon "Toggle Wireless Debugging") switches Wireless debugging without adb. Android only lets an app change that setting with a permission that has to be granted over adb, and Horizon OS blocks Termux's own `settings` command, so a tiny helper app ("Wireless Debug Toggle", also in your Quest library: tap it to toggle) does the switching. Once it's installed, `adb-port` turns Wireless debugging on by itself when it's off. The installer builds the app on the headset (no Android SDK needed; source in [`tools/wifi-adb/app`](tools/wifi-adb/app)), then installs it and grants the permission over adb, so set up adb first (the **quest** group, then pair once). If adb isn't connected yet, it tells you the one command to run later. Its signing key is made on first build and kept in `~/.config/wifi-adb/`: keep it, or you'll have to uninstall the app before installing a rebuild. Any app on the device can ask it to flip the switch, which is low risk: only devices that were already paired can connect.
