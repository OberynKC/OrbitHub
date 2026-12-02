# Contributing to OrbitHub / 参与贡献指南

Thank you for your interest in contributing to **OrbitHub**! This document outlines the development environment, coding conventions, and pull request workflow.

感谢关注并参与 **OrbitHub** 开发！本文档说明本地构建环境、代码规范与提交流程。

---

## 1. Architecture Reference / 架构基准

Before implementing new features or major refactors, please read [docs/DESIGN.md](docs/DESIGN.md) to align with the established scope, geometry model, and module boundaries.

在提交新功能或较大改动前，请先阅读 [docs/DESIGN.md](docs/DESIGN.md)，对齐项目的单环固定槽位定位、几何模型与模块职责。

## 2. Development Environment / 开发环境

- **OS**: macOS 14.6+ (macOS 26 SDK optional for testing `Liquid Glass` branches).
- **Toolchain**: Swift 6.0+ via **macOS Command Line Tools** (`xcode-select --install`) or Xcode 16+.
- **External Dependencies**: Zero third-party libraries. Stick strictly to native Apple frameworks (`SwiftUI`, `AppKit`, `CoreGraphics`, `ApplicationServices`, `ServiceManagement`, `UniformTypeIdentifiers`).

## 3. Build & Test Commands / 构建与测试

```bash
# Build debug binary
swift build

# Run unit tests
swift test

# Build release .app bundle locally
./scripts/build_app.sh

# Package universal DMG installer locally
./scripts/build_dmg.sh
```

## 4. Coding & Clean-Room Guidelines / 编码与合规规范

1. **Swift 6 Strict Concurrency**: Keep UI state, window controllers, and hotkey timer handlers explicitly isolated to `@MainActor`.
2. **Clean-Room Originality**: All code, shaders/canvas drawings, and visual assets contributed to this repository must be your original work or compatible with **GPL-3.0-or-later**. Do not copy source code or image assets from non-GPL-compatible or noncommercial-licensed repositories.
3. **Privacy First**: Never introduce network telemetry, analytics SDKs, or unsolicited outbound HTTP calls.
4. **Localization**: User-facing strings must be added to both `en.lproj/Localizable.strings` and `zh-Hans.lproj/Localizable.strings`.

## 5. Commit & Pull Request Convention / 提交与 PR 规范

- Use clear, imperative commit messages following Conventional Commits (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`).
- Ensure `swift build` and `swift test` pass without warnings before opening a PR.
- Keep each Pull Request focused on a single cohesive change.

## 6. License Agreement / 贡献许可确认

By submitting a contribution to OrbitHub, you agree that your contribution is licensed under the [GNU General Public License v3.0](LICENSE) (or later).
