<p align="center">简体中文 · <a href="README.en.md" lang="en">English</a></p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">把个人视频和已下载的 Apple 航拍设为屏保，桌面图片由你选择。</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">下载 Mac 版</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Drift 是一款原生 Mac 墙纸工具。你可以固定使用一段视频，也可以按计划轮换。桌面可以保留航拍的定格画面，或使用你选的照片或视频帧。**退出主程序后，当前视频和桌面图仍然有效。**

## 安装

在 [Releases](https://github.com/taozhangrc/Drift/releases/latest) 下载 DMG，打开后把 Drift 拖到「应用程序」。发布包仅使用本地签名，未通过 Apple 公证，macOS 可能会阻止首次打开。可参考 [Apple 的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)，也可以在本机从源码构建。

> **首次使用**　请先在「系统设置 → 墙纸」选择并下载一个 Apple 航拍，将它应用到所有空间和显示器，并用作屏幕保护程序，让桌面和屏保联动。Drift 依赖 macOS 27 的用户级墙纸目录和配置格式，系统更新可能影响兼容性。

**升级到 v1.4.0**

1. 替换应用前，先在旧版中关闭「锁屏时播放视频」，或将「锁屏播放」设为「仅屏保」，然后退出 Drift。
2. 安装新版并打开 Drift，在右下角设置中选择「锁屏播放 → 流畅过渡」。如果出现「前往授权…」，请按提示在系统设置中允许后台项目。设置完成后可完全退出主程序。
3. 如果之前的解锁图没有显示，在当前视频上再点一次「设为墙纸」。此操作会暂停轮换，需要时可重新开启。

## 使用

**界面语言**　Drift 默认根据系统语言自动选择简体中文或英文。打开右下角的设置，或在菜单栏选择「Drift → 语言」（Drift → Language），即可选择「跟随系统」（System Default）、「简体中文」或「English」。

1. **导入**　拖入 MOV、MP4 或 M4V，或按 ⌘O。Drift 会保留原文件，生成居中裁切的 16∶9 HEVC 静音副本，加入系统的「Drift · 我的视频」。同步需要额外空间，墙纸服务会短暂刷新。
2. **预览**　点「预览」播放原声。按空格暂停，⌃⌘F 进入全屏，Esc 返回。系统锁屏保持静音。
3. **轮换**　点「设为墙纸」固定使用一段视频。也可以勾选至少两段，点底栏播放按钮，选择两组交替或全部随机。默认每 12 小时切换。
4. **解锁图片**　选「按视频」为每段视频单独配图，或选「固定一张」让所有视频共用一张图。你可以选取本地图片，也可以在预览中暂停并截取当前帧。

## 锁屏播放

打开右下角设置中的「锁屏播放」菜单，选择配有解锁图片时的播放方式。「登录时打开 Drift」可以保持关闭。

| 模式 | 直接锁屏 | 退出主程序后 |
| --- | --- | --- |
| 仅屏保 | 保持桌面静图，直到 macOS 启动航拍屏保 | 无后台助手 |
| 流畅过渡 | 锁屏时隐藏静图，使用系统航拍播放器，解锁后静图淡入 | DriftDesktop 助手继续显示静图 |

在「流畅过渡」模式下，「锁屏亮屏时间」默认为「跟随系统」。可选 5 分钟、15 分钟或「接电时持续亮屏」。延长亮屏会增加耗电。解锁后自动解除亮屏请求。

macOS 控制视频开始播放的时机和解锁时的画面过渡。为显示器或桌面空间分别设置墙纸可能影响效果。Drift 不更改密码要求、系统休眠设置、屏保计时或触发角。

「停用解锁图」恢复桌面和屏保联动，保留所有图片。「重置为原生」只删除当前视频的配图或共用图片副本。

只有开启轮换时，关窗后 Drift 才会留在菜单栏。按 ⌘Q 退出主程序会停止定时切换。

## 数据和卸载

应用不附带任何视频。资料库、预览音轨、解锁图片和恢复记录保存在 `~/Library/Application Support/AerialMix/`。该目录名沿用早期版本，以便识别已有片库。

卸载前，打开右下角设置，将「锁屏播放」切到「仅屏保」，关闭「登录时打开 Drift」，再点「还原墙纸和屏保设置…」。Drift 会撤下自定义分类并保留资料库。右键选择「移除副本…」可将单段视频的应用副本移到废纸篓。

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
