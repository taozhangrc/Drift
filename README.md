<p align="center">简体中文 · <a href="README.en.md" lang="en">English</a></p>
<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">把个人视频和已下载的 Apple 航拍设为屏保，桌面图片由你选择。</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">下载 Mac 版</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Drift 是一款原生 Mac 墙纸工具。你可以固定使用一段视频，也可以按计划轮换。桌面可以保留航拍的定格画面，或使用你选的照片或视频帧。**退出主程序后仍可使用当前视频和桌面图。** 流畅过渡模式会保留一个轻量助手来显示桌面图。

## 安装

在 [Releases](https://github.com/taozhangrc/Drift/releases/latest) 下载 DMG，打开后把 Drift 拖到「应用程序」。发布包仅使用本地签名，未通过 Apple 公证，macOS 可能会阻止首次打开。可参考 [Apple 的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)，也可以在本机从源码构建。

> **首次使用**　请先在「系统设置 → 墙纸」选择并下载一个 Apple 航拍，将它应用到所有空间和显示器，并用作屏幕保护程序，让桌面和屏保联动。Drift 依赖 macOS 27 的用户级墙纸目录和配置格式，系统更新可能影响兼容性。

**从旧版升级**　替换应用前先将「锁屏播放」切到「仅屏保」，或关闭旧版的「锁屏时播放视频」。更新后再选回所需模式。若之前的解锁图没有显示，在当前视频上重新点「设为墙纸」。这一步会暂停轮换，按需重新开启即可。

## 使用

**界面语言**　Drift 默认根据系统语言自动选择简体中文或英文。打开右下角的设置，或在菜单栏选择「Drift → 语言」（Drift → Language），即可选择「跟随系统」（System Default）、「简体中文」或「English」。

1. **导入**　拖入 MOV、MP4 或 M4V，或按 ⌘O。Drift 会保留原文件，生成居中裁切的 16∶9 HEVC 静音副本，加入系统的「Drift · 我的视频」。同步需要额外空间，墙纸服务会短暂刷新。
2. **预览**　点「预览」播放原声。按空格暂停，⌃⌘F 进入全屏，Esc 返回。系统锁屏保持静音。
3. **轮换**　点「设为墙纸」固定使用一段视频。也可以勾选至少两段，点底栏播放按钮，选择两组交替或全部随机。默认每 12 小时切换。
4. **解锁图片**　选「按视频」为每段视频单独配图，或选「固定一张」让所有视频共用一张图。你可以选取本地图片，也可以在预览中暂停并截取当前帧。

## 桌面和屏保如何配合

将 Drift 安装到「应用程序」。在右下角的设置中选择「锁屏播放」。如果 macOS 要求批准后台项目，请按提示在系统设置中允许。主程序的「登录时打开 Drift」独立控制，可以保持关闭。

| 模式 | 直接锁屏 | 退出主程序后 |
| --- | --- | --- |
| 仅屏保 | 配图时保持桌面静图，macOS 启动屏保后才播放 | 无助手 |
| 按需切换 | 锁屏时刷新用户的墙纸服务并切到航拍，画面可能短暂停顿 | 锁屏和解锁时分别短暂启动助手 |
| 流畅过渡 | 始终使用原生航拍，锁屏时隐藏静图，解锁后淡入 | 独立的 DriftDesktop 保持运行，只显示静图 |

**流畅过渡** 使用系统航拍播放器循环视频。静图助手监听系统通知，图片只有在选择或屏幕尺寸改变时才需要重新加载。助手不播放视频，不需要定时刷新。原图片保留在本地，常规高位深 RGB 静图使用 10 位显示缓冲区。

「锁屏亮屏时间」默认跟随系统，也可选 5 分钟、15 分钟或接电时持续亮屏。仅在锁屏播放期间临时请求防止显示器因闲置关闭。解锁、切换用户或显示器休眠时解除。计时结束后由 macOS 决定何时熄屏，亮屏会额外耗电。

Drift 不改密码要求、系统休眠设置、屏保计时或触发角。此功能依赖 macOS 27 的墙纸配置和通知，独立设置多个显示器或桌面空间可能影响效果。

「停用解锁图」会恢复桌面和航拍屏保联动，保留所有已选图片。「重置为原生」会删除对应的图片副本，按视频设置时只删除当前视频的配图，固定一张时只删除共用图片。

只有开启轮换时，关窗后 Drift 才会留在菜单栏。未开启轮换时，关窗即可退出。按 ⌘Q 可随时完全退出，停止定时切换，保留当前墙纸和屏保。

## 数据和卸载

应用不附带任何视频。资料库、预览音轨、解锁图片和恢复记录保存在 `~/Library/Application Support/AerialMix/`。该目录名沿用早期版本，以便识别已有片库。

卸载前，在右下角设置里选择「恢复原墙纸」，撤下自定义分类并还原原有选择。将「锁屏播放」切到「仅屏保」并关闭「登录时打开 Drift」。恢复墙纸会保留资料库。右键选择「移除副本」可将单段视频的应用副本移到废纸篓。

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
