# OrbitHub — Agent Instructions

## 1. 项目定位与设计基准

- **OrbitHub** 是从零独立开发的 macOS 原生极坐标扇环快捷启动器（Swift 6 + SwiftUI + AppKit，零第三方依赖，GPL-3.0 开源）。
- 所有产品功能边界、交互状态机、目录结构与五阶段实施路线均以 `docs/DESIGN.md` 为唯一设计基准；开始任何模块开发或修改前，请先阅读 `docs/DESIGN.md`。

## 2. 本机工具链与工程约束

- 本机开发环境为 **macOS Command Line Tools（Swift 6.4+）**，未安装完整 `Xcode.app`（`xcodebuild` 不可用）。
- 工程必须基于 `Package.swift`（Swift Package Manager）配合 `scripts/build_app.sh` 与 `scripts/build_dmg.sh` 组织，确保在纯终端环境下可通过 `swift build`、`swift test` 直接编译验证，并组装出含 `Info.plist`、资源文件与本地签名的标准 `OrbitHub.app`；同时保持标准 SPM 目录布局以兼容他人用 Xcode 打开。
- 当前 SDK 中 SwiftUI 的 `@State`、`@Entry`、`#Preview` 等属于宏，其插件 `SwiftUIMacros` 仅随 Xcode 提供，Command Line Tools 无法展开；视图状态须直接声明为 `State<T>` 存储属性（通过 `wrappedValue` / `projectedValue` 读写），不得使用上述宏语法。`@Observable`（Observation 宏）可正常使用。
- 目标部署基线统一为 `macOS 14.6`；针对 `macOS 26.0` 的 `Liquid Glass` 接口（如 `.glassEffect`）必须使用 `#available(macOS 26.0, *)` 与 SDK 编译条件做兼容保护。

## 3. 编码、并发与版权红线

- **严格并发隔离**：启用 Swift 6 语言模式，所有视图模型、窗口控制器及 `CGEventTap` 计时回调必须明确运行于 `@MainActor`，避免后台队列回调触碰主线程隔离状态。
- **版权洁净度**：所有源码、几何路径计算、`Canvas` 动态漩涡特效与矢量图标均须原创编写，严禁从外部非商业许可证（如 PolyForm Noncommercial）项目复制代码片段或图片纹理资源。
- **隐私与本地化**：配置存储于 `~/Library/Application Support/OrbitHub/`，禁止引入任何外部网络请求或第三方依赖库；新增界面文案须同步写入 `en.lproj` 与 `zh-Hans.lproj` 双语本地化文件。
