<p align="center"><a href="README.md" lang="zh-Hans">简体中文</a> · English</p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">Play your own lock screen videos alongside Apple Aerials on macOS.</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">Download for Mac</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Choose one video or rotate through local clips and downloaded Apple Aerials. After unlocking, keep the native still frame or show a photo or video frame.

## Install

Open the [latest DMG](https://github.com/taozhangrc/Drift/releases/latest) and drag Drift to Applications. Drift uses an ad hoc signature and lacks Apple notarization. If macOS blocks the first launch, see [Apple’s guidance](https://support.apple.com/en-us/guide/mac-help/mh40616/mac) or build from source.

> In **System Settings → Wallpaper**, download an Apple Aerial, apply it to all Spaces and displays, and use it as your screen saver. Drift relies on the macOS 27 wallpaper catalog and settings format. System updates may affect compatibility.

## Use Drift

Drift automatically selects English or Simplified Chinese based on your system language. Open settings at the bottom right or choose **Drift → Language** (Drift → 语言) to select **System Default**, **简体中文**, or **English**.

1. **Import** MOV, MP4, or M4V files by dragging them in or pressing ⌘O. Drift keeps the originals and adds silent, center-cropped 16∶9 HEVC copies to **Drift · My Videos** in Wallpaper settings. Syncing needs extra disk space and briefly refreshes the wallpaper service.
2. **Preview** a clip with its original audio. Press Space to pause, ⌃⌘F for full screen, and Esc to return. The lock screen stays silent.
3. **Rotation** switches videos every 12 hours by default. Select at least two clips and click the play button in the bottom bar. Alternate between My Videos and Apple Aerials or shuffle everything together. Choose **Set as Wallpaper** to keep a single clip.
4. **Desktop Image** lets you use a photo or preview frame for one clip or all clips. Resetting to the native still removes the corresponding image copy.

With a single video and the default still frame, closing the window quits Drift. macOS continues to play the Lock Screen video. With rotation or a custom desktop image active, Drift stays in the menu bar when you close its window. It shows the same image behind the icons on every display. Press ⌘Q to stop rotation and reveal the system wallpaper. **Turn Off Desktop Image** keeps your saved images.

## Restore and uninstall

Before uninstalling, open settings in the lower-right corner and choose **Restore Original Wallpaper**. This restores your previous selection and removes Drift’s category from Wallpaper settings. Turn off launch at login if you enabled it.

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
