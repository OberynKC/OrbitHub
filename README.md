<h1 align="center">OrbitHub</h1>

<p align="center">
  <strong>A native, gesture-driven radial launcher for macOS built for muscle memory.</strong>
</p>

<p align="center">
  English • <a href="README.zh-CN.md">简体中文</a> • <a href="docs/DESIGN.md">Architecture & Design</a> • <a href="CONTRIBUTING.md">Contributing</a> • <a href="LICENSE">GPL-3.0 License</a>
</p>

---

**OrbitHub** is a lightweight menu bar companion for macOS that summons a customizable radial ring of your favorite apps, folders, and URLs right at your cursor. Everything runs locally on your Mac with zero external dependencies and zero network telemetry.

> [!NOTE]
> **Project Status**: Active initial development (`v0.1.0` in preparation). Full product specifications and system architecture are documented in [docs/DESIGN.md](docs/DESIGN.md).

## Key Features

- **Fixed-Slot Muscle Memory**: Configure 1 to 12 dedicated radial slots at fixed angles so every swipe becomes effortless muscle memory.
- **Unified Launch Targets**: Pin macOS applications (`.app`), local folders/files, and custom URLs (web links or deep-link URL schemes).
- **Dual Invocation Modes**:
  - **Hold-and-Release Gesture**: Long-press a single modifier key (default: `Option ⌥`), glide toward a sector card, and release to launch.
  - **Shortcut Toggle**: Press a custom global shortcut (default: `⌥Space`) to keep the ring open for click, arrow/`Tab`, `1–9`, or first-letter navigation (including Chinese Pinyin initials).
  - **Safe Center Cancel**: Move the cursor back to the center or outside the ring before releasing to cancel cleanly.
- **Crafted Sector Cards & Materials**: Concentric annular-sector geometry with staggered spring physics, radial edge resistance, subtle trackpad haptic ticks, and four surface materials:
  - Translucent Frosted Glass (macOS 14.6+)
  - Native Liquid Glass (automatically unlocked on macOS 26+)
  - Pure Light & Deep Charcoal
- **Dual-Context Center Hub**:
  - Drag a **currently running app card** into the center vortex to quit it with a particle-dissolve effect while keeping its preset slot intact.
  - Drag **external files from Finder** into the center to share instantly via **AirDrop**.
- **Visual Slot Composer & Portable Config**: Live radial preview + drag-to-reorder list in Settings, direct drag-and-drop from Finder, right-click quick actions on cards, and one-click JSON config import/export.

## Requirements

- **macOS 14.6 (Sonoma)** or later (Universal Binary: Apple Silicon & Intel).
- **Accessibility Permission** (`System Settings -> Privacy & Security -> Accessibility`) for global hotkey and modifier gesture detection.

## Installation (Upcoming Releases)

### Homebrew Tap (Recommended for Unsigned/Ad-hoc Builds)
```bash
brew install --cask --no-quarantine <your-github-username>/tap/orbithub
```

### Manual DMG Download
1. Download the latest `OrbitHub.dmg` from **Releases** and drag `OrbitHub.app` to `/Applications`.
2. Because community builds use ad-hoc code signing by default, clear the macOS quarantine attribute once before first launch:
   ```bash
   xattr -cr /Applications/OrbitHub.app
   ```
3. Launch **OrbitHub** and grant Accessibility permission when prompted.

## Building from Source

OrbitHub uses Swift Package Manager (`Package.swift`) paired with shell packaging scripts, so it builds cleanly with **macOS Command Line Tools** alone (full Xcode IDE is optional).

```bash
# Compile and run unit tests
swift build
swift test

# Assemble signed OrbitHub.app bundle
./scripts/build_app.sh

# Package universal DMG installer
./scripts/build_dmg.sh
```

`build_app.sh` writes `build/OrbitHub.app` and signs it ad-hoc by default. Optional environment variables:

| Variable | Effect |
| :--- | :--- |
| `UNIVERSAL=1` | Builds `arm64` and `x86_64` and merges them into one universal binary |
| `CONFIGURATION=debug` | Debug build instead of release |
| `CODESIGN_IDENTITY="Developer ID Application: …"` | Signs with a Developer ID certificate and the hardened runtime |
| `VERSION` / `BUILD_NUMBER` | Overrides `CFBundleShortVersionString` / `CFBundleVersion` from `Config/Info.plist` |

An ad-hoc signature changes with every build, so macOS asks for Accessibility permission again after each rebuild.

## Acknowledgments

OrbitHub is an independent clean-room implementation inspired by two wonderful radial interface projects:
- **[Orbit](https://github.com/yuzeguitarist/Orbit)** by Yuze Pan — for its refined concentric sector-card aesthetics, spring fan-out physics, and center drop interactions on macOS.
- **[Kando](https://github.com/kando-menu/kando)** by Simon Schneegans — for pioneering customizable, muscle-memory-oriented pie menus for desktop launchers.

## License

Copyright (C) 2026 KangChen and contributors.

This program is free software: you can redistribute it and/or modify it under the terms of the **GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version**. See [LICENSE](LICENSE) for the full text.
