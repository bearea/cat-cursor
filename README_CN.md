<div align="center">

# Cat Cursor for macOS

**一只会追着指针跑、用爪子回应点击，也会在你忙时打盹的桌面猫。**

[English](README.md) · **简体中文** · [从源码构建](#从源码构建) · [下载源码 ZIP](https://github.com/bearea/cat-cursor/archive/refs/heads/main.zip)

<img src="https://img.shields.io/badge/macOS-14%2B%20(Universal)-050505?style=flat-square&logo=apple&logoColor=E9B53A" alt="macOS 14 及以上" />
<img src="https://img.shields.io/badge/Swift-6.0-050505?style=flat-square&logo=swift&logoColor=E9B53A" alt="Swift 6" />
<img src="https://img.shields.io/badge/第三方依赖-0-050505?style=flat-square" alt="无第三方依赖" />
<a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-050505?style=flat-square" alt="MIT 许可证" /></a>

<img src="docs/media/hero-demo.gif" alt="黑猫在桌面上跟随光标，停下时坐在指针旁边" width="880" />

</div>

## 这个分支改了什么

**bearea/cat-cursor** 是 [wxwxOk/cat-cursor](https://github.com/wxwxOk/cat-cursor) 的公开分支。保留了原作的 5 种毛色和 17 段实时动画，重点降低桌面常驻时的 CPU 占用，让猫咪少挡住正在看的内容。

| 更新 | 使用时的变化 |
| --- | --- |
| 动态帧率 | 移动指针或播放动作时目标为 60 帧/秒。指针静止时，待机和坐下按 30 帧/秒绘制，睡着后降到 10 帧/秒。移动指针或切换动作会立即重绘，暂停时停止动画循环。 |
| Metal 加速 | 支持的 Mac 会用 GPU 绘制黑猫和白猫的轮廓、遮挡与阴影。带花纹的毛色、较大的渲染尺寸及爱心、星星、气泡等特效会自动使用 Core Graphics。 |
| 猫咪不透明度 | 可在 10% 到 100% 之间调节，默认 80%。猫咪和指针目标点独立显示，调淡猫咪不会让目标点变淡。 |
| 静音省资源 | 点按「音效」旁的扬声器即可静音。应用会释放音频引擎，收起分项开关，保留互动动画和原有音效偏好。 |
| 菜单栏与设置 | 记住菜单栏图标位置，弹窗按当前屏幕的可用高度显示，内容过长时可滚动。若图标被挤出菜单栏，再次打开 `CatCursor.app` 即可进入独立设置窗口。 |

> **想让猫咪少挡字？** 试试黑猫、尺寸 75%、不透明度 70%，将目标点设为「关闭」并静音。需要专心阅读时，可以把猫咪切换到「角落呆着」。

## 从源码构建

需要 macOS 14 或更高版本，以及包含 Swift 6.0 或更高版本的 Xcode 或命令行工具。这个分支目前提供源码，下面的命令会在本机生成应用。

```bash
git clone https://github.com/bearea/cat-cursor.git
cd cat-cursor
./scripts/build-app.sh
open build/CatCursor.app
```

如果下载的是源码 ZIP，解压后在项目目录打开终端，执行最后两行。构建脚本会打包图标和音效，并在本机签名。要长期使用，可退出应用后将 `build/CatCursor.app` 拖到「应用程序」文件夹。

同时支持 Apple Silicon 和 Intel 的通用版本可用 `./scripts/build-app.sh --universal` 构建。原作者发布的安装包对应上游版本，要使用上表中的改动，请从此仓库构建。

## 菜单栏与设置

点按菜单栏里的猫头图标打开面板。界面默认显示简体中文，右上角的地球按钮可以切换中英文。下图展示静音时的设置和「机制与精灵表」窗口。

<div align="center">
  <img src="docs/media/app-ui-zh.png" alt="中文设置面板显示尺寸 75%、不透明度 70% 和已静音，右侧是行走动作的逐帧预览" width="100%" />
</div>

- **跟随位置**可选「跟随光标」「伴随模式」或「角落呆着」。前两种模式可以单独选择关闭目标点、显示圆点或显示激光点。
- **音效和动画**可以分开控制。打开声音后，可分别设置点击、滚动、喵叫、晃动和睡眠音效。静音后，「音量喵叫」仍可显示 `MEOW!` 气泡，关闭对应的互动开关即可取消这个动作。
- **暂停和继续**可用面板右上角按钮或 `⌘⌥P`。启动时想直接进入设置，可以运行 `open build/CatCursor.app --args --settings`。
- **辅助功能权限**用于打字避让、跨应用点击等互动。需要时可点按面板底部的提示，前往「系统设置 → 隐私与安全性 → 辅助功能」。只用指针跟随、晃动和闲置打盹时可以跳过。

## 桌面互动

<div align="center">
  <img src="docs/media/interactions.gif" alt="猫咪拍爪、冒出爱心、翻滚、喵叫和睡醒伸懒腰的动作演示" width="840" />
</div>

| 操作 | 猫咪的反应 |
| --- | --- |
| 移动指针 | 根据速度在行走与奔跑之间切换，转弯时身体会侧倾。 |
| 左键、右键或中键点击 | 分别伸出左爪、右爪或双爪。离目标较远时先跑过去再拍。 |
| 拖拽或滚动 | 拖拽时抱住指针，滚动时团成一团，随惯性翻滚后站稳。 |
| 轻揉、左右逗弄或快速晃动 | 依次对应呼噜转身、盯住目标后扑过去、转晕倒地。 |
| 调节系统音量 | 转头喵叫，显示手绘气泡。 |
| 在输入框中打字 | 开启「打字避让」后，猫咪会让开检测到的输入位置。 |
| 停止操作 | 坐下、犯困、趴下入睡，醒来时伸懒腰。 |

### 毛色与外观

<div align="center">
  <img src="docs/media/coats-showcase.gif" alt="黑猫、橘猫、奶牛猫、白猫和狸花猫的外观对比" width="840" />
</div>

尺寸可在 60% 到 160% 之间调节。五种毛色各有不同的音高，应用使用 `AVAudioEngine` 播放 14 个随包猫声音效。

### 17 段动画与机制检视器

<div align="center">
  <img src="docs/media/all-clips-gallery.gif" alt="全部 17 段动画，包括待机、奔跑、拍爪、翻滚和睡眠" width="840" />
</div>

打开「机制与精灵表」，可在「骨骼机制」里旋转视角、显示骨骼，以 0.25 倍、0.5 倍或原速播放。点按「精灵表」中的任意一帧可查看对应姿势。「沙盒」里有可拖动的毛线球和模拟音量条。

## 渲染与性能

<div align="center">
  <img src="docs/media/mechanism-rig.gif" alt="猫咪贴纸轮廓与彩色 3D 骨骼的同步旋转对照" width="840" />
</div>

`CatCursorCore` 用四肢逆向运动学和 12 节尾巴计算三维姿势，再以 22° 俯角把身体投影为 9 个有向距离场，用 Marching Squares 提取白色贴纸描边的轮廓。Metal 和 Core Graphics 共用这套姿势数据。应用会逐帧选择合适的绘制方式，浮窗也会优先在内部移动图层，减少整扇窗口的移动次数。

动作模拟以 60 Hz 为目标，动态帧率只调整绘制频率。

**Apple M5 实测样例**

开发期间使用 Release 构建连续模拟指针移动，三轮平均进程 CPU 占用约 **8.8%**，每秒约 **60 次绘制**。每轮预热 2 秒后采样 8 秒，采用黑猫、尺寸 75%、不透明度 70%、关闭目标点和静音的组合。测试用模拟轨迹替代实际输入监听，结果会随硬件、显示缩放、毛色和动作变化。

## 开发与验证

```bash
swift test
swift test -c release
```

测试覆盖动作状态机、骨骼、帧率切换、Metal 与参考画面对比以及菜单栏面板尺寸。GPU 对比测试需要支持统一内存和 4 倍多重采样的设备。

本机构建完成后可运行以下命令检查音效、导出应用图标和渲染对照图。

```bash
.build/release/CatCursor --verify-audio
.build/release/CatCursor --export-icon icon.png 1024
.build/release/CatCursor --render-qa-sheet qa-sheet.png
```

| 要查看的实现 | 源码 |
| --- | --- |
| 动作与绘制节奏 | [CatStateMachine.swift](Sources/CatCursorCore/Core/CatStateMachine.swift) · [RenderCadence.swift](Sources/CatCursorCore/Core/RenderCadence.swift) |
| GPU 渲染与兼容路径 | [MetalCat.swift](Sources/CatCursorCore/Rendering/MetalCat.swift) · [CatRenderer.swift](Sources/CatCursorCore/Rendering/CatRenderer.swift) |
| 应用生命周期与桌面浮窗 | [AppDelegate.swift](Sources/CatCursor/App/AppDelegate.swift) · [CatOverlayWindow.swift](Sources/CatCursor/UI/CatOverlayWindow.swift) |
| 菜单栏与偏好设置 | [MenuBarPopoverView.swift](Sources/CatCursor/UI/MenuBarPopoverView.swift) · [AppSettings.swift](Sources/CatCursorCore/App/AppSettings.swift) |

## 参与贡献与许可

欢迎在 [Issues](https://github.com/bearea/cat-cursor/issues) 报告问题，在 [Discussions](https://github.com/bearea/cat-cursor/discussions) 分享配置和想法，或向 `bearea/cat-cursor` 的 `main` 分支提交 [Pull Request](https://github.com/bearea/cat-cursor/pulls)。反馈性能问题时，请附上芯片型号、macOS 版本、毛色、尺寸和触发动作。

感谢 [wxwxOk](https://github.com/wxwxOk/cat-cursor) 开源原生 macOS 版本。原项目的灵感来自网页作品 [Cat cursor](https://play.catcursor.space/)。本分支及其改动沿用 [MIT 许可证](LICENSE)。

社区交流 · [LINUX DO](https://linux.do)
