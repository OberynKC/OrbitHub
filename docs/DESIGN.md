# OrbitHub 产品规格与技术架构设计

## 1. 项目概述

**OrbitHub** 是一款面向 macOS 14.6（Sonoma）及以上系统的原生极坐标扇环快捷启动器，使用 **Swift 6 + SwiftUI + AppKit** 构建，无第三方库依赖，采用 **GNU General Public License v3.0 (GPL-3.0)** 协议开源。

核心设计目标：
- **固定方位肌肉记忆**：全局维护单一精炼扇环（1–12 个固定预设槽位），每个槽位角度恒定，配合手势滑选形成稳定的方向肌肉记忆。
- **统一启动中枢**：每个槽位可挂载 macOS 应用程序（`.app`）、本地目录或文件、以及自定义 URL（网页链接与软件 URL Scheme 深度链接）。
- **精致扇叶视觉与物理触感**：采用同心圆弧扇叶几何造型、双阶弥散阴影与四档表面材质（含半透明毛玻璃与 macOS 26 液态玻璃），支持触控板跨卡刻度震动与径向拖拽阻尼。
- **全命令行可构建工程**：基于 Swift Package Manager（`Package.swift`）与打包脚本组织工程，仅凭 macOS Command Line Tools 即可在终端完成编译、测试、`.app` 封装与 `.dmg` 制作，同时支持直接使用 Xcode 打开调试。

---

## 2. 交互与功能规范

### 2.1 全局唤起与安全取消

| 模式 / 动作 | 行为定义 |
| :--- | :--- |
| **长按修饰键手势模式** | 默认长按 `Option ⌥`（可选 `Command`、`Control` 或单独关闭，触发阈值 `100–300ms` 步进可调）在光标处（或屏幕中心）展开扇环；滑向目标扇叶后松开修饰键立即执行启动。计时期间若按下任意其他按键则立即取消计时，避免干扰日常组合快捷键。 |
| **组合快捷键驻留模式** | 支持自定义录制全局组合快捷键（默认 `⌥Space`）。点按后扇环保持驻留，可通过鼠标左键点击、方向键 / `Tab` 循环、数字键 `1–9` 直达，或按快捷字母定位后按 `Enter` 执行启动。 |
| **空白区安全取消** | 当鼠标移回圆心空白区（半径 `< 60pt`）或移出扇环外围时，自动清除鼠标悬停选中态；此时松开修饰键、点击空白区域或按下 `Esc` 键，扇环逆序收拢关闭并恢复原前台应用焦点。 |

### 2.2 扇叶卡片几何、版式与材质体系

1. **极坐标扇环几何（`SectorGeometry`）**
   - 每张卡片为上下同心圆弧、左右径向倾斜（`±10°`）、四角经三角函数 $\arcsin(r / R)$ 内切圆弧平滑过渡的扇环切片。
   - 1 号槽位固定于正上方 12 点钟方向（`0°`），按顺时针排布；步进角随槽位数量自适应（≤6 项为 `30°`，7–8 项为 `28°`，9–12 项为 `26°`）。当总弧长超过 `270°`（超过 10 个槽位）时，自动按比例放大圆环半径与承载面板尺寸，防止首尾卡片重叠。
   - 前序卡片在 Z 轴上自然压叠后序卡片；选中态立即提升至顶层、放大至 `1.1x`，同步加深景深阴影并加粗高亮描边。
   - 展开时以 `20ms` 间隔沿圆弧执行错峰阻尼弹簧动画（起点前 `14%` 行程内渐显以消除堆叠阴影伪影）；收拢时按逆序弹簧收回。

2. **卡片内部版式与运行态指示**
   - 扇叶内部保持「高清图标 + 单个大写快捷字母」极简排布（中文名称自动转换为拉丁拼音并提取首字母，支持用户在配置中手动指定字母）；当前高亮槽位的完整名称展示于圆心悬浮胶囊内。
   - 针对应用程序类型的槽位，当目标软件处于运行状态时，在卡片底部显示一枚微光状态小圆点（类似 macOS Dock 运行指示点，可在设置中开关）。

3. **四档卡片材质与外观调节**
   - **半透明毛玻璃（Translucent Glass）**：基于系统原生材质背景配合微高光细描边，在 macOS 14.6 与 15 上提供通透磨砂质感。
   - **液态玻璃（Liquid Glass）**：在 macOS 26.0 及以上系统自动开放，调用系统原生 `.glassEffect(Glass.regular, in: cardShape)` 呈现动态折射高光。
   - **纯净浅白（Pure Light）**：高对比纯白底色与浅灰描边。
   - **深邃炭灰（Deep Charcoal）**：`white: 0.22` 低饱和深灰底色，选中态叠加柔和白色外发光（`radius: 10`）。
   - 支持调节卡片尺寸（小 / 中 / 大 / 超大）、开启「固定圆环于屏幕中心」、开启「图标与字母始终保持正立」（施加反向旋转角度补偿），以及调节动画速率倍率（`0.5x–2.0x`）。

4. **触控板物理刻度反馈（Haptic Feedback）**
   - 基于 `NSHapticFeedbackManager`，在光标划过扇叶切换选中槽位、以及拖拽运行中应用进入圆心临界区时提供细腻刻度震动反馈（设置中可独立开关）。

### 2.3 三类预设目标与执行行为

| 目标类型 | 图标解析机制 | 启动执行逻辑 |
| :--- | :--- | :--- |
| **应用程序（`.app`）** | 提取应用 Bundle 高清图标并写入内存缓存（支持用户自定义替换） | 未运行时直接启动；已运行时取消隐藏并激活至最前台，若通过 `CGWindowListCopyWindowInfo` 检测到当前无可见标准窗口，自动调用 `NSWorkspace` 触发应用重建主窗口 |
| **本地文件夹 / 文件** | 提取系统目录或文件关联图标（支持选用内置 SF Symbols 或自定义图片） | 目录在 Finder 中打开；文件使用系统默认关联程序打开 |
| **自定义 URL** | 软件 URL Scheme 自动通过 `NSWorkspace.urlForApplication(toOpen:)` 获取对应本地软件图标；网页链接支持内置 SF Symbols 图标库或自定义图片 | 调用 `NSWorkspace.shared.open(url)` 打开网页或触发目标应用深度链接 |

### 2.4 圆心双上下文拖拽交互

```mermaid
flowchart LR
    subgraph AppCardDrag["拖拽预设扇叶卡片"]
        DragStart["按住卡片拖拽\n(切向自由 / 径向边缘线性阻尼)"] --> CheckRunning{"是否为正在运行的\n应用程序卡片?"}
        CheckRunning -->|"是"| ShowVortex["圆心浮现 Canvas 动态引力漩涡\n距圆心 < 60pt 触发卡片微抖 + 触感反馈"]
        ShowVortex --> ReleaseCenter{"在圆心内松手?"}
        ReleaseCenter -->|"是"| DissolveQuit["播放 0.8s 金橙色粒子向心消散动画\n执行优雅退出 (2.0s 超时转强制终止)\n槽位卡片淡入复位并熄灭运行圆点"]
        ReleaseCenter -->|"否"| SpringBack["弹簧动画回弹至原槽位"]
        CheckRunning -->|"否 (未运行应用 / 目录 / URL)"| SpringBack
    end

    subgraph ExternalFileDrag["拖拽外部 Finder 文件"]
        FileEnter["拖入外部文件至面板"] --> FileCenter["进入圆心半径 < 80pt 区域\n展示脉冲呼吸 AirDrop 指示器"]
        FileCenter --> FileDrop["松开鼠标\n调用 NSSharingService(.sendViaAirDrop)"]
    end
```

### 2.5 槽位可视化编排与配置迁移
- **首次启动预填**：首次运行无本地配置时，自动扫描 `/System/Applications` 与 `/Applications` 预填 6–8 个本机已安装的常见应用，确保开箱即刻可用。
- **双栏设置编排器**：
  - 实时极坐标圆环方位预览区（直观展示 1–12 号槽位实际排布角度）。
  - 可拖拽调序列表：支持从 Finder 直接拖入 `.app` 或文件夹添加槽位，支持新建/编辑自定义 URL、修改显示名称、指定单字母快捷键、切换图标样式。
  - 本地 JSON 配置导入与导出：支持将槽位列表与外观触发偏好一键导出为 `.json` 备份文件或从备份恢复。
- **悬浮圆环右键菜单**：在呼出状态下右键点击任意扇叶卡片，弹出快捷菜单（「编辑此槽位…」「更换目标…」「移除此槽位」「打开设置…」）。

---

## 3. 系统架构与工程目录规划

### 3.1 分层架构图

```mermaid
flowchart TD
    Trigger["GlobalTriggerService\nCGEventTap 长按监听 + 自定义组合快捷键拦截"] --> Controller["OverlayPanelController\n跨桌面全屏辅助无边框 NSPanel + 文件拖拽容器"]
    Controller --> RingVM["RadialRingViewModel\n扇环动画编排 / 键盘与首字母导航 / 安全取消 / 拖拽状态机"]
    SettingsUI["SettingsWindowView & SlotComposerView\n实时圆环预览 / Finder 拖入 / 拖拽排序 / 快捷键录制"] --> EditorVM["SlotEditorViewModel"]
    EditorVM --> Store["SlotStore & AppPreferences\nJSON 持久化 / 首次预填 / 配置导入导出"]
    RingVM --> Store
    RingVM --> Executor["LaunchExecutor\n三类目标启动唤醒 / 窗口可见性检查 / 运行态监听 / 进程终止"]
    RingVM --> AirDrop["AirDropService\n外部文件解析与系统隔空投送"]
    RingVM --> Haptics["HapticService\n触控板刻度震动"]
    RingVM --> Views["RadialRingView & SectorCardView\n四档材质渲染 / 扇环几何 Shape / Canvas 引力漩涡与粒子消散"]
    Views --> Icons["IconResolver\n图标提取缩放与 NSCache 缓存"]
```

### 3.2 目录结构规范

工程采用 Swift Package Manager 标准结构配合应用包组装脚本，无需依赖完整 Xcode IDE 即可在命令行完成全流程构建，同时支持在 Xcode 中直接打开 `Package.swift`：

```text
OrbitHub/
├── LICENSE                          # GNU General Public License v3.0 标准全文
├── README.md                        # 英文主文档
├── README.zh-CN.md                  # 简体中文完整文档
├── CONTRIBUTING.md                  # 贡献指南与开发规范
├── CHANGELOG.md                     # 版本变更记录
├── AGENTS.md                        # AI 编程助手协作上下文规范
├── Package.swift                    # Swift 6.0+ 包配置（macOS 14.6 部署基线）
├── docs/
│   └── DESIGN.md                    # 产品规格与技术架构文档（本文件）
├── Config/
│   ├── Info.plist                   # 应用包元数据（LSUIElement / 版本号 / 权限说明）
│   └── OrbitHub.entitlements        # 权限声明（关闭 App Sandbox 以支持跨进程管理）
├── Sources/
│   └── OrbitHub/
│       ├── App/
│       │   └── OrbitHubApp.swift    # 菜单栏常驻入口 (.accessory)、状态栏菜单与窗口管理
│       ├── Models/
│       │   ├── LaunchSlot.swift     # 统一槽位数据模型（App / Folder / URL）
│       │   ├── AppPreferences.swift # 全局触发、材质、尺寸、动画与触感配置
│       │   └── InteractionState.swift # 悬停、拖拽偏移（含 0.5pt 亚像素去抖）与中心交互状态
│       ├── Services/
│       │   ├── GlobalTriggerService.swift # 主线程安全的 CGEventTap 修饰键与快捷键服务
│       │   ├── SlotStore.swift      # 槽位 JSON 存储、首次预填器与配置导入导出
│       │   ├── LaunchExecutor.swift # 目标打开、前台唤醒、可见窗口检测、进程监控与退出
│       │   ├── IconResolver.swift   # 多源图标提取缩放与 NSCache 内存缓存
│       │   ├── AirDropService.swift # 外部文件 URL 提取与系统 AirDrop 分享服务
│       │   ├── HapticService.swift  # 触控板震动反馈服务
│       │   └── LaunchAtLoginService.swift # SMAppService 开机自启动封装
│       ├── ViewModels/
│       │   ├── RadialRingViewModel.swift  # 悬浮圆环核心视图模型
│       │   └── SlotEditorViewModel.swift  # 槽位可视化编排器视图模型
│       ├── Views/
│       │   ├── Overlay/
│       │   │   ├── OverlayPanelController.swift # 跨空间无边框透明 NSPanel 与 NSDraggingDestination
│       │   │   ├── RadialRingView.swift         # 扇环主视图、圆心标题胶囊与安全取消区
│       │   │   ├── SectorCardView.swift         # 四档材质扇叶卡片、径向边缘阻尼与右键菜单
│       │   │   ├── SectorGeometry.swift         # 扇环切片几何 Shape 与自适应极坐标布局算法
│       │   │   └── CenterEffectsView.swift      # Canvas 动态引力漩涡、粒子向心消散与 AirDrop 指示器
│       │   └── Settings/
│       │       ├── SettingsWindowView.swift     # 设置主窗口
│       │       ├── SlotComposerView.swift       # 实时圆环方位预览 + 拖拽排序列表 + URL/图标编辑器
│       │       ├── ShortcutRecorderView.swift   # 自定义全局组合快捷键录制组件
│       │       └── OnboardingView.swift         # 首次启动欢迎与辅助功能授权引导视图
│       └── Resources/
│           ├── en.lproj/Localizable.strings
│           └── zh-Hans.lproj/Localizable.strings
├── Tests/
│   └── OrbitHubTests/
│       └── OrbitHubTests.swift      # 几何计算、拼音首字母提取、配置导入导出与状态去抖测试
├── scripts/
│   ├── build_app.sh                 # 编译并组装 OrbitHub.app（含生成 .icns 图标与 Ad-hoc / Developer ID 签名）
│   └── build_dmg.sh                 # 将 OrbitHub.app 打包为通用架构 DMG 安装镜像（预留可选 Apple 公证）
├── Casks/
│   └── orbithub.rb                  # Homebrew Tap Cask 模板（安装后自动清理隔离属性）
└── .github/
    ├── ISSUE_TEMPLATE/
    │   ├── bug_report.yml
    │   └── feature_request.yml
    ├── PULL_REQUEST_TEMPLATE.md
    └── workflows/
        ├── ci.yml                   # 自动编译与测试工作流
        └── release.yml              # 版本 Tag 自动构建 Universal DMG 并发布 Release
```

---

## 4. 并发安全、隐私与开源发布准则

1. **Swift 6 严格并发安全**：所有 UI 状态、窗口控制器及 `GlobalTriggerService` 的长按计时回调统一隔离于 `@MainActor` 主队列，杜绝跨线程竞态与运行时隔离断言异常。
2. **纯本地零联网隐私边界**：所有预设配置（存放于 `~/Library/Application Support/OrbitHub/slots.json`）与偏好设置完全在本地读写，不集成任何遥测统计、外部服务器请求或第三方 SDK。
3. **原创代码与视觉资产**：全部源码、几何路径计算、`Canvas` 动态引力漩涡与程序化生成的矢量应用图标均独立原创实现，遵循 GPL-3.0 许可证要求，并在文档中致谢 [Orbit](https://github.com/yuzeguitarist/Orbit) 与 [Kando](https://github.com/kando-menu/kando) 的交互设计启发。
4. **免公证开源友好分发**：默认提供 Ad-hoc 签名的通用架构（`arm64` + `x86_64`）`.dmg` 安装包与 Homebrew Tap Cask 模板（支持 `--no-quarantine` 免拦截安装），脚本同时预留 `APPLE_TEAM_ID` 与 `NOTARY_PROFILE` 环境变量以便未来无缝启用 Apple 官方公证。

---

## 5. 五阶段开发路线图

1. **阶段一：工程脚手架与数据层**：建立 `Package.swift`、`Config/`、中英文词条表，完成 `LaunchSlot`、`AppPreferences`、`SlotStore`（含冷启动预填与 JSON 导入导出）、`IconResolver`、`LaunchExecutor` 及单元测试。
2. **阶段二：极坐标几何与视觉动效引擎**：实现 `SectorGeometry`、四档材质 `SectorCardView`、错峰弹簧展开收拢、径向边缘阻尼、`CenterEffectsView`（`Canvas` 引力漩涡 + 粒子消散 + AirDrop 呼吸指示器）及 `HapticService`。
3. **阶段三：全局热键、跨空间悬浮窗与拖拽交互**：实现 `GlobalTriggerService`、`OverlayPanelController`、圆心空白区安全取消、运行中应用拖入退出复位及外部文件拖入 AirDrop。
4. **阶段四：可视化槽位编排器与设置体验**：实现 `SlotComposerView`（实时圆环预览 + Finder 拖入 + 拖拽调序 + URL 图标选择器）、`ShortcutRecorderView`、悬浮卡片右键菜单与首次启动权限引导页，通过 `build_app.sh` 完成实机应用包构建校验。
5. **阶段五：自动化打包与 CI/CD 发布流水线**：完善 `build_dmg.sh`、GitHub Actions 的 `ci.yml` 与 `release.yml` 及 Homebrew Cask 模板。
