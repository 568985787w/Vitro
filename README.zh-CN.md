<p align="center">
  <img src=".github/images/icon-default.png" alt="Vitro 图标" width="128">
</p>

<h1 align="center">Vitro</h1>

<p align="center">
  <a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a>
</p>

> **简体中文汉化版说明**
> 本仓库基于 [jhao941/Vitro](https://github.com/jhao941/Vitro)（MIT License）构建，为 Vitro 提供完整的 macOS 简体中文界面本地化（`Resources/zh-Hans.lproj/Localizable.strings`），并配置了每日自动追踪上游更新的 GitHub Actions 工作流（`scripts/workflows/sync-upstream.yml`）与漏翻检查脚本（`scripts/check-l10n.py`）。
>
> - **低冲突架构**：采用标准 Apple `.lproj` 本地化机制，在中文 macOS 下自动显示简体中文界面，英文系统保持英文原版；`.icon` 文稿格式与 `vitro` 命令行工具与上游 100% 兼容。
> - **一键同步上游**：本地运行 `./scripts/sync-upstream.sh` 即可拉取上游最新提交并检测新增未翻译界面文案。
> - **从源码构建中文版**：在 macOS 27 + Xcode 27 环境下直接运行 `./run.sh`。

Vitro 是一款 Mac app，用于设计 Liquid Glass app 图标，也用于研究 Liquid Glass 本身。它能打开和存储 Icon Composer 文稿，用系统内建的渲染器绘制图标，还能把不同系统版本的玻璃放在同一张画布上对照。

<!-- 视频，15–20 秒：分层 3D 视图转动；iOS 26、iOS 27 和 macOS 27 的玻璃在同一张画布上；最后是 Refraction 视图。 -->

## 功能

- **编辑 Icon Composer 文稿。** 打开和存储 `.icon` 文件，支持组、图层、Liquid Glass 和全部六种外观，适用于 iOS、macOS 和 watchOS。
- **不止于 Icon Composer。** 旋转、翻转和拉伸图层；添加形状、文字和多色渐变；拆分、改色和合并 SVG；把图层链接到 Illustrator、Figma 或 Inkscape 的文件。结果都存成普通图稿，在 Icon Composer、Xcode 和设备上看起来一样。
- **添加 Icon Composer 画不出的效果。** 让描边在交叉处上下交织、添加色散，并把这些 Vitro Effects 以图像形式存入图标。
- **对齐图标网格。** 把图层缩放到网格的方框或圆中，拖动时自动吸附，还能添加同心环或蓝图网格。
- **对照各版本的玻璃。** 每个组可以选用 26 或 27 版的图标玻璃，或者 macOS 27 和已安装 iOS 模拟器运行时的系统材质，无需启动模拟器。
- **看清图标的内部。** 把 Mac 或 iOS 模拟器中的 app 图标拆成图层打开，在 3D 中分开各层，并在画布上叠加显示玻璃的高度、方向和折射。
- **导出图标集。** 一次导出各外观的所有尺寸，附带 .icns 文件和总览图，小尺寸可以逐像素预览。
- **在 Pixelmator Pro 中编辑。** 把一个外观拆成带混合模式的分层图像，在 Pixelmator Pro 中修改后再带回图标。
- **使用命令行或 agent。** `vitro` 命令可以新建、修改、渲染、检查和导出图标；随附的 app-icons skill 能引导 Claude Code 等 agent 从设计做到交付。

## 系统要求

- 装有 macOS 27 的 Mac。Vitro 使用 macOS 27 内建的图标渲染器和玻璃材质。
- Xcode 27：用于构建 Vitro；`vitro verify` 也要用到其中的 `actool` 和 Icon Composer 来编译、比对图标。
- iOS 模拟器运行时：用于 iOS 玻璃（可选，在 Xcode Settings > Components 中安装）。
- Pixelmator Pro：用于以分层图像编辑图标（可选）。

## 快速上手

1. 从[最新版本](https://github.com/jhao941/Vitro/releases/latest)页面下载磁盘映像。
2. 打开磁盘映像，把 Vitro 拖到“应用程序”文件夹。
3. 打开 Vitro。

Vitro 启动后显示一个空图标，和 File > New Icon 新建的一样。要把玻璃放在图片或视频上，请选取 File > New Scene；要打开已有的图标，请选取 File > Open；要打开某个 app 的图标，请选取 File > Import Icon。

### 从源代码构建

1. 克隆仓库：

   ```bash
   git clone https://github.com/jhao941/Vitro.git
   ```

2. 在 Vitro 文件夹中运行：

   ```bash
   ./run.sh
   ```

   脚本会把 Vitro 构建到 `.build/Vitro.app`，然后打开它。

### 使用命令行

要在任意文件夹中使用 `vitro` 命令，请把它链接到 PATH 中的某个文件夹。搭载 Apple 芯片的 Mac 上可能还没有 `/usr/local/bin`；创建这个文件夹以及在其中建立链接都需要管理员密码：

```bash
sudo mkdir -p /usr/local/bin
```

```bash
sudo ln -s /Applications/Vitro.app/Contents/Resources/vitro /usr/local/bin/vitro
```

如果是从源代码构建的，请改为链接到 `"$PWD/.build/Vitro.app/Contents/Resources/vitro"`。

运行 `vitro help` 可查看全部命令；在 `vitro help` 后面加上命令名称，可查看该命令的选项。例如，用两个 SVG 文件新建图标，再给它单独设置深色外观的背景：

```bash
vitro new Sun.icon --group Sun=sun.svg --group Hills=hills.svg --background "#FFD27A"
```

```bash
vitro set Sun.icon fill=system-dark --appearance dark --in-place
```

`vitro add`、`remove`、`move`、`duplicate` 和 `merge` 用来增删和调整图层与组：

```bash
vitro move Sun.icon --group Hills --front --in-place
```

`vitro replace` 用来更换图层的图片，可以在所有外观中更换，也可以只更换深色或单色外观。`vitro align`、`distribute`、`flip` 和 `rotate` 用来排列图层，`vitro fit-grid` 把图形缩放到图标网格的方形或圆形：

```bash
vitro align Sun.icon center middle --group Sun --together --in-place
vitro fit-grid Sun.icon circle:820 --group Sun --in-place
```

`vitro set` 也能修改 Vitro 独有的设置，例如色散、半透明方向和多色渐变。`vitro highlight` 和 `vitro intersect` 用来添加跟随其他图层的图层：

```bash
vitro highlight Sun.icon --group Sun --in-place
```

`vitro draw` 用来添加形状、文字、同心圆环和蓝图网格，之后可以用 `vitro set` 修改。`vitro combine` 对形状做布尔运算，`vitro outline` 把文字转换为形状，`vitro crossings` 设置每个交叉处哪一笔在上：

```bash
vitro draw Sun.icon star points=8 size=500 --group Sun --name Rays --in-place
vitro set Sun.icon --layer Rays points=12 inner=0.6 --in-place
```

### 安装 agent skill

```bash
vitro skill install
```

这会把 app-icons skill 安装到 `~/.claude/skills`，Claude Code 会从这里读取它。如果使用其他 agent，请用 `--dir` 指定该 agent 的 skill 文件夹。这个 skill 需要查看渲染图，请搭配支持图像输入的模型使用。

## 工作原理

**图标。** Vitro 使用 macOS 绘制 app 图标的渲染器，与 Icon Composer 和 `ictool` 使用的是同一个。因此，图标在 Vitro 中的样子与在系统上一致；`vitro verify` 可以测量它与 Icon Composer 之间仍然存在的细微差异。

**系统玻璃。** 场景中的材质直接取自系统。Vitro 每次启动时都会读取 macOS 27 中 SwiftUI 和 AppKit 定义的玻璃预设，因此预设始终与当前系统一致。iOS 玻璃则由一个小型辅助程序绘制：Vitro 在 Xcode 已安装的每个 iOS 模拟器运行时中运行它，它用该运行时自带的 SwiftUI 绘制玻璃，不启动模拟器，也不打开窗口，然后把结果交回画布。

## 致谢

- unixzii 的 [**SimRun**](https://github.com/unixzii/SimRun)（MIT 许可证）展示了如何在自己的进程中运行 iOS 模拟器运行时的代码，Vitro 的 iOS 玻璃辅助程序沿用了这一做法。
- kylebshr 的 [**decant**](https://github.com/kylebshr/decant) 启发了 Vitro 将 app 图标导入为图层的功能。
- 图标浏览器中的 Cover Flow 视图基于 Kavsoft 的 [Cover Flow 教程](https://www.youtube.com/watch?v=XCWYi34cmlY)。

## 免责声明

Vitro 是独立项目，与 Apple Inc. 无关联，也未获得 Apple Inc. 的赞助或认可。

Vitro 依赖 macOS 和 iOS 模拟器运行时中的私有框架，因此无法通过 App Store 分发；今后的 macOS 或 Xcode 更新也可能改变它的行为或使它无法使用。更新之后，可以运行 `vitro doctor` 检查它是否仍能正常工作。

本仓库不含任何 Apple 图标、插图或其他素材。从 Mac 上的 app 中打开的图标归其所有者所有，请仅用于学习研究，不要再次分发。

Apple、Mac、macOS、iOS、watchOS、Xcode 和 SwiftUI 是 Apple Inc. 的商标。其他名称是其各自所有者的商标。如果你是权利人并希望修改或移除某些内容，请提交 issue。

## 许可证

本仓库中的代码以 [MIT 许可证](LICENSE)授权。该许可证不涵盖 Apple 的软件、图标或素材。
