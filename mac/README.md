# FluidCursor for macOS

macOS 原生移植版：AppKit 透明叠层窗口 + Metal 渲染（MSL 由原 HLSL 逐行移植）+ 复用同一套 `config.cpp` / `motion_engine.cpp`（液态 SDF 形变、Catmull-Rom 拖尾、火花、晃动定位等）。

## 构建

需要 Xcode Command Line Tools（macOS 14+）。

```bash
mac/build.sh          # 输出 build-mac/FluidCursor.app
open build-mac/FluidCursor.app
```

## 使用

- 启动后常驻菜单栏（🖱 图标），无 Dock 图标（`LSUIElement`）。
- 菜单栏菜单可切换启用/暂停、颜色主题、指针样式、拖尾风格、自动隐藏、高速特效。
- 设置面板：菜单栏「打开设置…」或快捷键 `Ctrl+Alt+S`（mac 上即 `⌃⌥S`）；暂停/恢复快捷键 `Ctrl+Alt+M`（`⌃⌥M`）。快捷键字符串支持 `Ctrl`/`Alt`/`Shift`/`Win`(=⌘) 与字母、数字、F1~F20。
- 命令行 `FluidCursor --settings` 启动时直接打开设置面板。
- 配置文件：`~/Library/Application Support/FluidCursor/config.json`，手动编辑后约 1 秒内热重载（与 Windows 便携版同一份 schema）。
- 退出：菜单栏「退出 FluidCursor」。退出 / SIGINT / SIGTERM 时会自动恢复系统指针。

## macOS 端实现说明

| Windows 实现 | macOS 实现 |
| --- | --- |
| Direct3D 11 + DirectComposition 全屏叠层 | 每块屏幕一个 `NSWindow`（`NSScreenSaverWindowLevel`、`ignoresMouseEvents`、`CanJoinAllSpaces`），`CAMetalLayer` + Metal 管线（预乘 alpha、相同 constant buffer 布局） |
| HLSL 着色器 | `mac/shaders_msl.h`，启动时用 `newLibraryWithSource` 运行时编译 |
| `GetCursorPos` / RawInput | `CGEventCreate(NULL)` + `CGEventGetLocation` 每帧轮询；`NSEvent.pressedMouseButtons` 检测按下/抬起 |
| `SetSystemCursor` 隐藏系统指针 | 仅用 CoreGraphics 连接属性 `SetsCursorInBackground`（`dlsym` 调用 `CGSMainConnectionID`/`CGSSetConnectionProperty`）让后台进程可驱动系统光标，配合 `[NSCursor hide]` 隐藏光标（避免其他 App 悬停重设光标导致系统指针闪烁），并每帧 `set` 一张全透明 `NSCursor` 作为兜底。隐藏状态属于本进程连接，正常退出/被杀（含 SIGTERM）后系统自动恢复；正常退出路径另外 `[NSCursor arrowCursor] set` |
| 指针形状识别 | 通过 Accessibility 命中测试（`AXUIElementCopyElementAtPosition`）识别文本输入 (I-Beam) / 链接 (Hand/Grabbing)；需在「系统设置 → 隐私与安全性 → 辅助功能」授权（菜单栏「辅助功能权限…」触发授权弹窗）。未授权时恒为箭头 |
| Win32 设置窗口 / 托盘菜单 | AppKit 设置窗口（`NSStackView` 表驱动滑块/开关/下拉）+ `NSStatusItem` 菜单（当前选中项显示勾选：启用开关、主题/指针/拖尾/自动隐藏各选其一、高速特效开关，`menuWillOpen:` 时刷新） |
| 窗口置顶 / 显示桌面 | 叠层窗口层级 `kCGCursorWindowLevel - 1`；`collectionBehavior` 用 `CanJoinAllSpaces + Stationary + FullScreenAuxiliary + IgnoresCycle + CanJoinAllApplications`（`Stationary` 与 `Transient` 互斥，去掉 `Transient` 以免被 Exposé/显示桌面隐藏）；Space 切换/应用激活/唤醒时及每秒 `orderFrontRegardless` 重新置顶；启动 App Nap 抑制断言；单实例（二次启动会唤起已运行实例的设置窗口） |
| `RegisterHotKey` | Carbon `RegisterEventHotKey`（无需辅助功能权限） |
| `WDA_EXCLUDEFROMCAPTURE` | `NSWindow.sharingType = NSWindowSharingNone`（配置项 `excludeFromCapture`） |
| DPI / 多显示器 | 引擎坐标 = Quartz 全局点 × 当前屏幕 `backingScaleFactor`（物理像素）；渲染时按各叠层屏幕的 scale 做换算，`drawableSize = 点 × scale`，`layer.contentsScale = scale` |
| 全屏自动暂停 / UIAccess / 守护进程 / 更新检查 | 不适用或未移植：`pauseInFullscreen` 读取但不生效；全屏窗口仍可覆盖（叠层处于 screen saver 层级、跨空间）；`disabledProcesses` 按前台 App 名称 / Bundle ID / 可执行文件名匹配暂停 |
