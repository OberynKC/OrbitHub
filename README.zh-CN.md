<h1 align="center">OrbitHub</h1>

<p align="center">
  <strong>面向方向肌肉记忆构建的 macOS 原生极坐标扇环快捷启动器</strong>
</p>

<p align="center">
  <a href="README.md">English</a> • 简体中文 • <a href="docs/DESIGN.md">产品与架构设计</a> • <a href="CONTRIBUTING.md">贡献指南</a> • <a href="LICENSE">GPL-3.0 许可证</a>
</p>

---

**OrbitHub** 是一款轻量的 macOS 菜单栏常驻启动工具：在鼠标光标处一键呼出由常用应用、本地目录与自定义链接组成的精致扇叶圆环，依靠固定方位形成稳定的手势肌肉记忆。全部配置与运行数据均在本地处理，零第三方库依赖，无任何联网遥测。

> [!NOTE]
> **当前进度**：项目已完成 `v0.1.0` 核心功能实现、通用架构 DMG 打包脚本、Homebrew Cask 模板与自动化 CI/Release 流水线。完整功能定义与模块规划请参阅 [docs/DESIGN.md](docs/DESIGN.md)。

## 核心特性

- **固定槽位方向肌肉记忆**：全局维护 1–12 个固定角度的预设槽位，每次滑选方位恒定，熟悉后无需视觉搜寻即可盲操直达。
- **三类统一启动目标**：支持添加 macOS 应用程序（`.app`）、本地常用文件夹或文件、以及自定义 URL（网页链接或本地软件 URL Scheme 深度链接）。
- **双模式全局唤起与安全取消**：
  - **修饰键长按手势**：长按单个修饰键（默认 `Option ⌥`）展开扇环，滑向目标卡片松手即启动。
  - **自定义快捷键驻留**：点按自定义组合快捷键（默认 `⌥Space`）使扇环驻留屏幕，支持鼠标点击、方向键 / `Tab`、数字键 `1–9` 以及中英文拼音首字母快捷触发。
  - **圆心空白安全取消**：光标移回圆心空白区或移出外圈后松手（或按 `Esc`），自动清除悬停选中并安静收起圆环。
- **高质感扇叶卡片与四档材质**：采用同心内外圆弧扇叶造型、错峰阻尼弹簧展开、径向边缘阻尼与细腻的触控板跨卡刻度震动反馈，内置四档卡片材质：
  - 半透明毛玻璃（适配 macOS 14.6 及以上）
  - 原生液态玻璃（Liquid Glass，macOS 26 及以上自动解锁）
  - 纯净浅白与深邃炭灰
- **圆心双上下文拖拽交互**：
  - 将**当前正在运行的应用卡片**拖入圆心动态引力漩涡，播放粒子消散动效并退出该软件进程，预设槽位自动保留复位。
  - 将 **Finder 外部文件**拖入圆心，直接唤起系统 **AirDrop（隔空投送）** 面板快速分享。
- **可视化槽位编排与配置迁移**：设置窗口内置「实时圆环方位预览 + 拖拽排序列表」，支持从 Finder 直接拖入应用或目录、悬浮圆环右键快捷管理，以及一键导出和导入本地 JSON 配置文件。

## 系统要求

- **macOS 14.6 (Sonoma)** 或更高版本（支持 Apple Silicon 与 Intel 通用架构）。
- 需在「系统设置 -> 隐私与安全性 -> 辅助功能」中授予权限，用于监听全局唤起热键。

## 安装说明

### Homebrew Tap 安装（推荐）
```bash
brew tap <your-github-username>/orbithub https://github.com/<your-github-username>/OrbitHub
brew install --cask orbithub
```
仓库内置的 [`Casks/orbithub.rb`](Casks/orbithub.rb) 会在安装阶段自动清理 `com.apple.quarantine` 隔离属性（使用 Homebrew 4.x/5.x 时亦可附加 `--no-quarantine` 参数）。若维护独立的 `homebrew-tap` 仓库，可直接将每次发布自动渲染的 `orbithub.rb`（已填入实际版本号与 SHA-256）复制至该仓库的 `Casks/orbithub.rb`。

### 手动下载 DMG 安装
1. 从 **Releases** 页面下载最新 `OrbitHub.dmg`，将 `OrbitHub.app` 拖入 `/Applications`。
2. 社区开源构建默认采用本地 Ad-hoc 签名，首次打开前可在终端执行一行命令移除系统隔离标记：
   ```bash
   xattr -cr /Applications/OrbitHub.app
   ```
3. 启动 **OrbitHub** 并按引导授予「辅助功能」权限。

## 从源码构建

工程基于 Swift Package Manager（`Package.swift`）与命令行打包脚本构建，仅安装 **macOS Command Line Tools** 即可完成全部编译、测试与打包流程（亦可直接使用 Xcode 打开 `Package.swift`）：

```bash
# 编译与运行单元测试
swift build
swift test

# 组装并本地签名生成 OrbitHub.app（默认当前架构）
./scripts/build_app.sh

# 制作通用架构（arm64 + x86_64）DMG 安装镜像、SHA-256 校验文件与渲染后的 Homebrew Cask
./scripts/build_dmg.sh
```

`build_app.sh` 默认输出 `build/OrbitHub.app`；`build_dmg.sh` 默认构建通用架构 `OrbitHub.app` 并生成 `build/OrbitHub.dmg`、`build/OrbitHub.dmg.sha256` 与 `build/orbithub.rb`。可通过以下环境变量调整：

| 变量 | 作用 |
| :--- | :--- |
| `UNIVERSAL=1` / `UNIVERSAL=0` | 控制通用架构（`arm64` + `x86_64`）或单架构编译（`build_app.sh` 默认为 `0`，`build_dmg.sh` 默认为 `1`） |
| `SKIP_BUILD=1` | 直接复用已有的 `build/OrbitHub.app` 封装 DMG，跳过重新编译（`build_dmg.sh`） |
| `CONFIGURATION=debug` | 以 Debug 配置编译（默认 Release） |
| `CODESIGN_IDENTITY="Developer ID Application: …"` | 使用 Developer ID 证书对 `.app`（启用强化运行时）及 `.dmg` 进行签名 |
| `APPLE_TEAM_ID` | Apple 开发者团队 ID；未指定 `CODESIGN_IDENTITY` 时自动匹配钥匙串中的 Developer ID 证书，并用于公证 `--team-id` |
| `NOTARY_PROFILE` | `xcrun notarytool` 钥匙串凭据配置名，启用后自动提交 Apple 公证并执行 `stapler` 票据装订（`build_dmg.sh`） |
| `APPLE_ID` / `APPLE_APP_PASSWORD` | 无界面 CI 环境下的公证凭据替代方案，需配合 `APPLE_TEAM_ID` 使用（`build_dmg.sh`） |
| `VERSION` / `BUILD_NUMBER` | 覆盖 `Config/Info.plist` 中的 `CFBundleShortVersionString` / `CFBundleVersion` |

Ad-hoc 签名在每次构建后都会变化，因此重新构建后 macOS 会再次要求授予辅助功能权限。

## 致谢（Acknowledgments）

OrbitHub 为从零独立编写的开源实现，交互理念受到以下两款优秀径向菜单项目的启发，特此致谢：
- **[Orbit](https://github.com/yuzeguitarist/Orbit)**（作者：Yuze Pan 潘禹泽）—— 启发了同心扇叶卡片视觉质感、弹簧扇形展开手感与圆心拖拽交互。
- **[Kando](https://github.com/kando-menu/kando)**（作者：Simon Schneegans）—— 启发了面向预设启动器与方向肌肉记忆的径向菜单组织理念。

## 开源许可

Copyright (C) 2026 KangChen 及贡献者。

本项目基于 **GNU General Public License v3.0（或更高版本）** 协议开源发布，任何修改后分发的衍生版本均须同样以相同协议开放源码。完整协议文本请查阅 [LICENSE](LICENSE)。
