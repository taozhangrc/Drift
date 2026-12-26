<p align="center">简体中文 · <a href="README.en.md" lang="en">English</a></p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">把个人视频和已下载的 Apple 航拍设为屏保，桌面图片由你选择。</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">下载 Mac 版</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Drift 是一款原生 Mac 墙纸工具。你可以固定使用一段视频，也可以按计划轮换。桌面可以保留航拍的定格画面，或使用你选的照片或视频帧。**完全退出 Drift 后，macOS 仍会保留当前桌面和屏保设置。**

## 安装

在 [Releases](https://github.com/taozhangrc/Drift/releases/latest) 下载 DMG，打开后把 Drift 拖到「应用程序」。发布包仅使用本地签名，未通过 Apple 公证，macOS 可能会阻止首次打开。可参考 [Apple 的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)，也可以在本机从源码构建。

> **首次使用**　请先在「系统设置 → 墙纸」选择并下载一个 Apple 航拍，将它应用到所有空间和显示器，并用作屏幕保护程序，让桌面和屏保联动。Drift 依赖 macOS 27 的用户级墙纸目录和配置格式，系统更新可能影响兼容性。

**从旧版升级**　如果之前已设置解锁图片，请在当前视频上再点一次「设为墙纸」，让 macOS 将已有图片应用为原生桌面墙纸。此操作会暂停轮换，按需重新开启即可。

## 使用

**界面语言**　Drift 默认根据系统语言自动选择简体中文或英文。打开右下角的设置，或在菜单栏选择「Drift → 语言」（Drift → Language），即可选择「跟随系统」（System Default）、「简体中文」或「English」。

1. **导入**　拖入 MOV、MP4 或 M4V，或按 ⌘O。Drift 会保留原文件，生成居中裁切的 16∶9 HEVC 静音副本，加入系统的「Drift · 我的视频」。同步需要额外空间，墙纸服务会短暂刷新。
2. **预览**　点「预览」播放原声。按空格暂停，⌃⌘F 进入全屏，Esc 返回。系统锁屏保持静音。
3. **轮换**　点「设为墙纸」固定使用一段视频。也可以勾选至少两段，点底栏播放按钮，选择两组交替或全部随机。默认每 12 小时切换。
4. **解锁图片**　选「按视频」为每段视频单独配图，或选「固定一张」让所有视频共用一张图。你可以选取本地图片，也可以在预览中暂停并截取当前帧。

## 桌面和屏保如何配合

使用自选图片时，默认由 macOS 显示桌面静图，进入屏保后再播放视频。按 ⌃⌘Q [直接锁屏](https://support.apple.com/zh-cn/guide/mac-help/mchl8e8b6a34/27/mac/27)可能一直显示静图。

要在直接锁屏时播放当前视频，请把 Drift 放在「应用程序」文件夹中，点右下角的设置，打开 **「锁屏时播放视频」**。如 macOS 提示需要允许，请按界面提示在系统设置中批准。无需开启「登录时打开 Drift」。

该选项仅在 Drift 的视频和自选图仍匹配时生效。系统在锁屏和解锁时分别唤起短时助手。锁屏时助手将当前视频设为联动航拍，刷新用户的墙纸服务。解锁后它恢复图片并退出。切换可能有短暂延迟。Drift 不更改密码要求、屏保计时或触发角。此功能依赖 macOS 27 的墙纸配置和会话通知，无法保证其他版本或独立分屏设置下的效果。

「停用解锁图」会恢复桌面和航拍屏保联动，保留所有已选图片。「重置为原生」会删除对应的图片副本，按视频设置时只删除当前视频的配图，固定一张时只删除共用图片。

只有开启轮换时，关窗后 Drift 才会留在菜单栏。未开启轮换时，关窗即可退出。按 ⌘Q 可随时完全退出，停止定时切换，保留当前墙纸和屏保。

## 数据和卸载

应用不附带任何视频。资料库、预览音轨、解锁图片和恢复记录保存在 `~/Library/Application Support/AerialMix/`。该目录名沿用早期版本，以便识别已有片库。

卸载前，在右下角设置里选择「恢复原墙纸」，撤下自定义分类并还原原有选择。若启用了「锁屏时播放视频」或「登录时打开 Drift」，也请关闭对应开关。恢复墙纸会保留资料库。右键选择「移除副本」可将单段视频的应用副本移到废纸篓。

## 开发

使用 Apple 芯片 Mac 和 Xcode 27。构建应用只需系统框架。

```sh
./build.sh           # dist/Drift.app
./build.sh --dmg     # 同时生成 DMG 和 SHA-256 校验文件
./Tests/run.sh       # 运行隔离测试并检查语言资源
```

可单独运行 `./Tests/run.sh catalog`，或选择 `localization`、`wallpaper`、`integration`、`audio`、`images`。测试使用临时配置和合成素材。音频和图片测试需要带 libx264 的 ffmpeg，安装 cwebp 后还会测试 WebP。视频编码需要图形登录会话。

墙纸目录兼容性参考了 [AerialSwap](https://github.com/mxpalm/AerialSwap/blob/main/docs/TECHNICAL.md) 和 [Vidwall Hub](https://github.com/jaywcjlove/vidwall-hub) 的技术说明。

Copyright © 2026 Drift contributors. Licensed under [GNU GPL version 3 only](LICENSE).
