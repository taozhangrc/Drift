<p align="center"><img src="Assets/AppIcon.png" alt="Drift" width="116"></p>
<h1 align="center">Drift</h1>
<p align="center">Play your own lock screen videos alongside Apple Aerials on macOS.</p>
<p align="center"><a href="https://github.com/taozhangrc/Drift/releases/latest">下载 Mac 版</a> · Apple Silicon · macOS 27 · <a href="LICENSE">GPL-3.0-only</a></p>

Drift 是一款中文界面的原生 Mac 墙纸工具。你可以把一段本地视频固定为锁屏航拍，也可以让个人视频与已下载的 Apple 航拍交替播放。解锁后，桌面可以保留系统定格画面，或换成你选的照片或视频帧。

## 安装

在 [Releases](https://github.com/taozhangrc/Drift/releases/latest) 下载 DMG，打开后把 Drift 拖到「应用程序」。发布包仅使用本地签名，未通过 Apple 公证，macOS 可能会阻止首次打开。可参考 [Apple 的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)，也可以在本机从源码构建。

> Drift 依赖 macOS 27 的用户级墙纸目录和配置格式。系统更新可能影响兼容性。首次使用前，请在「系统设置 → 墙纸」选择并下载一个 Apple 航拍，应用到所有空间和显示器，并用作屏幕保护程序。

## 使用

1. **导入**　拖入 MOV、MP4 或 M4V，或按 ⌘O。Drift 会保留原文件，生成居中裁切的 16∶9 HEVC 静音副本，加入系统的「Drift · 我的视频」。同步需要额外空间，墙纸服务会短暂刷新。
2. **预览**　点「预览」播放原声。按空格暂停，⌃⌘F 进入全屏，Esc 返回。系统锁屏保持静音。
3. **轮换**　点「设为墙纸」固定使用一段视频。也可以勾选至少两段，点底栏播放按钮，选择两组交替或全部随机。默认每 12 小时切换。
4. **解锁图片**　选「按视频」或「固定一张」，再选择本地图片或截取预览当前帧。「重置为原生」移除所选范围的图片副本。

使用轮换或解锁图片时，关闭窗口后 Drift 会留在菜单栏。自定义图片通过桌面图标下方的窗口显示，所有屏幕共用。退出后会显示系统墙纸并停止轮换。

## 数据和卸载

应用不附带任何视频。资料库、预览音轨、解锁图片和恢复记录保存在 `~/Library/Application Support/AerialMix/`。该目录名沿用早期版本，以便识别已有片库。

卸载前，在右下角设置里选择「恢复原墙纸」，撤下自定义分类并还原原有选择。若启用了登录项，请将其关闭。恢复墙纸会保留资料库。右键选择「移除副本」可将单段视频的应用副本移到废纸篓。

## 开发

使用 Apple 芯片 Mac 和 Xcode 27。构建应用只需系统框架。

```sh
./build.sh           # dist/Drift.app
./build.sh --dmg     # 同时生成 DMG 和 SHA-256 校验文件
./Tests/run.sh       # 五组隔离测试
```

可单独运行 `./Tests/run.sh catalog`，或选择 `wallpaper`、`integration`、`audio`、`images`。测试使用临时配置和合成素材。音频和图片测试需要带 libx264 的 ffmpeg，安装 cwebp 后还会测试 WebP。视频编码需要图形登录会话。

墙纸目录兼容性参考了 [AerialSwap](https://github.com/mxpalm/AerialSwap/blob/main/docs/TECHNICAL.md) 和 [Vidwall Hub](https://github.com/jaywcjlove/vidwall-hub) 的技术说明。

Copyright © 2026 Drift contributors. Licensed under [GNU GPL version 3 only](LICENSE).
