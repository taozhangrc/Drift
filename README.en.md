<p align="center"><a href="README.md" lang="zh-Hans">简体中文</a> · English</p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">Use your own videos and Apple Aerials as screen savers with a desktop image of your choice.</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">Download for Mac</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Choose one video or rotate through local clips and downloaded Apple Aerials. Keep the default still frame on your desktop or choose a photo or video frame. **Your current video and desktop image stay in place after you quit the main app.**

## Install

Open the [latest DMG](https://github.com/taozhangrc/Drift/releases/latest) and drag Drift to Applications. Drift uses an ad hoc signature and lacks Apple notarization. If macOS blocks the first launch, see [Apple’s guidance](https://support.apple.com/en-us/guide/mac-help/mh40616/mac) or build from source.

> **First use** — In **System Settings → Wallpaper**, download an Apple Aerial and apply it to all Spaces and displays. Use that same Aerial as your screen saver so the two are linked. Drift relies on the macOS 27 wallpaper catalog and settings format. System updates may affect compatibility.

**Upgrading to v1.4.0**

1. Before replacing Drift, turn off **Play Video on Lock** or set **Lock Screen Video** to **Screen Saver Only** in the old version. Then quit Drift.
2. Install and open the new version. In settings at the bottom right, choose **Lock Screen Video → Smooth Transition**. If you see **Allow…**, click it and approve the background item in System Settings. You can then quit the main app.
3. If your saved desktop image is missing, click **Set as Wallpaper** again on the current video. This pauses rotation. Turn it back on if needed.

## Use Drift

Drift automatically selects English or Simplified Chinese based on your system language. Open settings at the bottom right or choose **Drift → Language** (Drift → 语言) to select **System Default**, **简体中文**, or **English**.

1. **Import** MOV, MP4, or M4V files by dragging them in or pressing ⌘O. Drift keeps the originals and adds silent, center-cropped 16∶9 HEVC copies to **Drift · My Videos** in Wallpaper settings. Syncing needs extra disk space and briefly refreshes the wallpaper service.
2. **Preview** a clip with its original audio. Press Space to pause, ⌃⌘F for full screen, and Esc to return. The lock screen stays silent.
3. **Rotation** switches videos every 12 hours by default. Select at least two clips and click the play button in the bottom bar. Alternate between My Videos and Apple Aerials or shuffle everything together. Choose **Set as Wallpaper** to keep a single clip.
4. **Desktop Image** lets you choose **Per Video** for a different picture with each clip or **One Image** for all clips. Choose a local photo or pause the preview and capture the current frame.

## Lock Screen Video

Open settings at the bottom right and use **Lock Screen Video** to choose how playback works with a custom desktop image. You can leave **Open Drift at Login** off.

| Mode | When you lock your Mac | After quitting the main app |
| --- | --- | --- |
| Screen Saver Only | The image stays visible until macOS starts the Aerial screen saver. | No background helper |
| Smooth Transition | The image hides to reveal the macOS Aerial player and fades back in after unlock. | The DriftDesktop helper keeps displaying the image. |

In **Smooth Transition**, **Keep Lock Screen On** defaults to **System Default**. You can choose 5 minutes, 15 minutes, or **Always on AC Power**. Keeping the display awake uses extra power. The request ends when you unlock.

macOS controls when playback starts and how the screen changes on unlock. Results may vary with separate wallpapers for different displays or Spaces. Drift leaves password requirements, sleep settings, screen saver timers and hot corners unchanged.

**Turn Off Desktop Image** links the wallpaper and screen saver again and keeps all saved images. **Reset** removes only the image copy for the current video or the shared image.

Drift stays in the menu bar after you close the window only when Rotation is on. Press ⌘Q to quit the main app and stop scheduled changes.

## Restore and uninstall

Before uninstalling, open settings at the bottom right. Choose **Screen Saver Only**, turn off **Open Drift at Login**, then click **Undo Wallpaper and Screen Saver Changes…**. This restores your previous selection and removes Drift’s category from Wallpaper settings.

Restoring keeps your library. To move an imported copy to the Trash, right-click the clip and choose **Remove Copy…**. Drift includes no videos. It stores your library, preview audio, desktop images, and recovery records in `~/Library/Application Support/AerialMix/` for compatibility with earlier versions.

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
