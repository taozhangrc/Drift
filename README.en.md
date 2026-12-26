<p align="center"><a href="README.md" lang="zh-Hans">简体中文</a> · English</p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">Use your own videos and Apple Aerials as screen savers with a desktop image of your choice.</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">Download for Mac</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Choose one video or rotate through local clips and downloaded Apple Aerials. Keep the default still frame on your desktop or choose a photo or video frame. **Your current video and photo remain available after you quit Drift.** Smooth Transition keeps a lightweight helper running to display the photo.

## Install

Open the [latest DMG](https://github.com/taozhangrc/Drift/releases/latest) and drag Drift to Applications. Drift uses an ad hoc signature and lacks Apple notarization. If macOS blocks the first launch, see [Apple’s guidance](https://support.apple.com/en-us/guide/mac-help/mh40616/mac) or build from source.

> **First use** — In **System Settings → Wallpaper**, download an Apple Aerial and apply it to all Spaces and displays. Use that same Aerial as your screen saver so the two are linked. Drift relies on the macOS 27 wallpaper catalog and settings format. System updates may affect compatibility.

**Upgrading from an earlier version?** Before replacing Drift, select **Screen Saver Only** or turn off **Play Video on Lock** in older versions. Choose your preferred mode again after the update. If a saved photo is missing, click **Set as Wallpaper** again on the current video. This pauses rotation. Turn it back on if needed.

## Use Drift

Drift automatically selects English or Simplified Chinese based on your system language. Open settings at the bottom right or choose **Drift → Language** (Drift → 语言) to select **System Default**, **简体中文**, or **English**.

1. **Import** MOV, MP4, or M4V files by dragging them in or pressing ⌘O. Drift keeps the originals and adds silent, center-cropped 16∶9 HEVC copies to **Drift · My Videos** in Wallpaper settings. Syncing needs extra disk space and briefly refreshes the wallpaper service.
2. **Preview** a clip with its original audio. Press Space to pause, ⌃⌘F for full screen, and Esc to return. The lock screen stays silent.
3. **Rotation** switches videos every 12 hours by default. Select at least two clips and click the play button in the bottom bar. Alternate between My Videos and Apple Aerials or shuffle everything together. Choose **Set as Wallpaper** to keep a single clip.
4. **Desktop Image** lets you choose **Per Video** for a different picture with each clip or **One Image** for all clips. Choose a local photo or pause the preview and capture the current frame.

## Wallpaper and screen saver

Install Drift in Applications and choose **Lock Screen Video** in the lower-right settings menu. If macOS asks for approval, follow the link to System Settings. You can keep **Open Drift at Login** off.

| Mode | On direct lock | After quitting Drift |
| --- | --- | --- |
| Screen Saver Only | With a custom photo, macOS shows it until the screen saver starts | No helper |
| On Demand | Refreshes the wallpaper service to switch to the Aerial. A short pause is possible. | A helper runs briefly on lock and unlock |
| Smooth Transition | Keeps the Aerial linked. The desktop photo hides on lock and fades in after unlock. | DriftDesktop stays running to display the photo |

**Smooth Transition** uses the macOS Aerial player to loop the video. The desktop helper responds to system events and reloads the photo when the selection or screen size changes. It has no player or periodic refresh. Original images remain untouched. High-depth SDR RGB pictures use a 10-bit display surface.

**Keep Lock Screen On** follows the system by default. Choose 5 or 15 minutes, or keep the display awake on AC power. The temporary request ends on unlock, session switch or display sleep. After the selected interval macOS decides when to turn off the display. Longer playback uses additional power.

Drift leaves password requirements, sleep settings, screen saver timers and hot corners unchanged. It relies on macOS 27 wallpaper settings and notifications. Results may vary with independent displays or Spaces.

**Turn Off Desktop Image** links the wallpaper and screen saver again and keeps your saved images. **Reset** removes only the current video’s image copy in Per Video mode or the shared copy in One Image mode.

Closing the window quits Drift unless Rotation is on. During rotation, Drift stays in the menu bar. Press ⌘Q to quit and stop scheduled changes while keeping the current wallpaper and screen saver.

## Restore and uninstall

Before uninstalling, open settings in the lower-right corner and choose **Restore Original Wallpaper**. This restores your previous selection and removes Drift’s category from Wallpaper settings. Select **Screen Saver Only** and turn off launch at login.

Restoring keeps your library. To move an imported copy to the Trash, right-click the clip and choose **Remove Copy**. Drift includes no videos. It stores your library, preview audio, desktop images, and recovery records in `~/Library/Application Support/AerialMix/` for compatibility with earlier versions.

## Build and test

Use an Apple Silicon Mac with Xcode 27. The app uses only system frameworks.

```sh
./build.sh           # Build dist/Drift.app
./build.sh --dmg     # Also create a DMG and SHA-256 checksum
./Tests/run.sh       # Run isolated tests and check language resources
```

Run one suite with `./Tests/run.sh catalog` or substitute `localization`, `wallpaper`, `integration`, `audio`, or `images`. Tests use temporary settings and synthetic media. Audio and image tests require ffmpeg with libx264. Install cwebp for WebP coverage. Video encoding needs a logged-in graphical session.

Drift’s wallpaper catalog support draws on the technical notes from [AerialSwap](https://github.com/mxpalm/AerialSwap/blob/main/docs/TECHNICAL.md) and [Vidwall Hub](https://github.com/jaywcjlove/vidwall-hub).

Copyright © 2026 Drift contributors. Licensed under [GNU GPL version 3 only](LICENSE).
