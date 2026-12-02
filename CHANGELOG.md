# Changelog

All notable changes to **OrbitHub** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-02

### Added
- Fixed-angle single radial launcher ring supporting 1–12 customizable slots.
- Support for macOS applications (`.app`), local folders/files, and custom URLs / deep links.
- Dual trigger modes: modifier long-press gesture (`Option` / `Command` / `Control`) and custom shortcut toggle (`⌥Space`) with center safe-cancel zone.
- Concentric sector-card rendering with four materials (Translucent Glass, macOS 26 Liquid Glass, Pure Light, Deep Charcoal) and trackpad haptic feedback.
- Dual-context center hub: programmatic vortex to quit running preset apps (preserving the slot) and instant external file AirDrop.
- Visual slot composer in Settings with live radial preview, Finder drag-and-drop, right-click quick actions, onboarding guide, live bilingual switching (`en` / `zh-Hans`), and JSON config import/export.
- Command-line packaging scripts (`scripts/build_app.sh` and `scripts/build_dmg.sh`) producing Universal (`arm64` + `x86_64`) `.app` and `.dmg` artifacts with optional Developer ID signing and Apple notarization (`APPLE_TEAM_ID` / `NOTARY_PROFILE`).
- Homebrew Cask template (`Casks/orbithub.rb`) and GitHub Actions CI & tag-triggered Release workflows (`.github/workflows/ci.yml`, `.github/workflows/release.yml`).

[Unreleased]: https://github.com/OberynKC/OrbitHub/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/OberynKC/OrbitHub/releases/tag/v0.1.0
