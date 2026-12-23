# FluidCursor for macOS

轻量、丝滑的 macOS 动态变形指针与流光拖尾桌面工具：快速移动时箭头融进流线拖尾，停下后自然舒展恢复为指针。

> **Forked from [lyfiiu/FluidCursor](https://github.com/lyfiiu/FluidCursor)**（Windows x64 原版，C++23 + Direct3D 11 + DirectComposition + HLSL，基于上游 v1.6.0）。
> 本仓库在原版基础上移植了 macOS（Apple Silicon / Intel，macOS 14+）原生实现，并保持 Windows 源码与构建脚本不变。上游完整的 Windows 文档、配置表与预览图请见原仓库。

## 效果与特性

- 原版全部视觉与物理行为：统一 SDF 液态形变、CW/CCW 方向恢复、Catmull-Rom 拖尾（最多 128 节点）、6 种颜色主题、5 种指针样式（含纸飞机）、5 种拖尾风格、速度分级配色、空间斩击、火花粒子、点击反馈、物理运动模糊、晃动放大定位、变形保持箭头朝向、静止自动隐藏。
- macOS 14+ 原生：AppKit 叠层窗口 + Metal 渲染，共享同一套 `config.cpp` / `motion_engine.cpp` 核心，`config.json` schema 与 Windows 版一致。
- 菜单栏常驻图标（无 Dock 图标）、AppKit 设置面板、Carbon 全局快捷键、配置文件热重载。

## 构建

需要 Xcode Command Line Tools。

```bash
mac/build.sh                 # 生成 build-mac/FluidCursor.app
open build-mac/FluidCursor.app
```

## 使用

- 菜单栏图标：切换启用/暂停、颜色主题、指针样式、拖尾风格、自动隐藏、高速特效、打开设置、退出。
- 快捷键：`Ctrl+Alt+S`（`⌃⌥S`）打开设置，`Ctrl+Alt+M`（`⌃⌥M`）暂停/恢复；可在设置中自定义或关闭。
- 命令行：`FluidCursor --settings` 启动时直接打开设置面板。
- 配置文件：`~/Library/Application Support/FluidCursor/config.json`（手动修改约 1 秒内热重载）。
- 文字输入（I-Beam）/ 链接（手型）识别需要「系统设置 → 隐私与安全性 → 辅助功能」授权；未授权时始终为箭头。菜单栏「辅助功能权限…」可触发授权。

## 对原版做的修改

**新增 `mac/`（macOS 实现）**

| 文件 | 说明 |
| --- | --- |
| `mac/shaders_msl.h` | 原 HLSL 着色器逐行移植为 Metal Shading Language，运行时编译 |
| `mac/renderer.h/.mm` | Metal 渲染器，constant buffer 布局与 D3D11 原版一致，预乘 alpha 混合 |
| `mac/platform.h/.mm` | 每屏一个 `NSWindow` 叠层 + `CAMetalLayer`；`CGEvent` 轮询指针与按键；`SetsCursorInBackground` + 透明 `NSCursor` 隐藏系统指针；Accessibility 命中测试识别 I-Beam/手型；`disabledProcesses` 前台 App 暂停 |
| `mac/main.mm` | AppKit 应用入口、菜单栏 `NSStatusItem` 菜单、Carbon 全局快捷键、设置窗口、配置热重载 |
| `mac/build.sh` | 编译生成 `build-mac/FluidCursor.app` |
| `mac/README.md` | macOS 构建/使用说明与 Windows → macOS 实现对照表 |

**共享代码最小跨平台改动**（Windows 行为不变）

- 新增 `src/cursor_types.h`：把 `CursorShape` / `CursorControlMode` 等枚举从 Win32 头中抽出，`cursor_guard.h` 与 `motion_engine.h` 改为引用它，`motion_engine.cpp` 零改动。
- `src/config.h` / `src/config.cpp`：`FILETIME` → `std::filesystem::file_time_type`，文件流改用 `std::filesystem::path`，`COLORREF` / `UINT` / `ParseHotkeySpec` 等 Win32 专用部分加 `#ifdef _WIN32` 守卫并提供非 Windows 兜底。

**未移植 / 不适用**：UIAccess 安装器与守护进程、DirectComposition/Present 相关逻辑、`pauseInFullscreen`（读取但不生效，全屏窗口下叠层仍可覆盖）。

## License

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

采用 [MIT + NO CLAUDE License (MITNC-1.0)](https://github.com/the-shop/mitnc)（SPDX: `LicenseRef-MITNC-1.0`）：对所有人（除 Anthropic, PBC 及其关联方、代表其行事的个人、其爬虫与模型/训练/评测管线外）提供 MIT 风格的自由使用、修改、分发、再许可与销售许可；保留全部文本与数据挖掘权利。详见 [LICENSE](LICENSE)。上游 FluidCursor 原有代码仍保留其 MIT 版权与许可声明。
