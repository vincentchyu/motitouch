# Feature Manifest — 全场景纯值回归测试与专属测试生态落地

- **日期**: 2026-12-09
- **状态**: 已完成并通过全量覆盖率门禁与固定证书重签验证

## 1. 背景与目标
按 [motitouch-swift-testing](../../.agents/skills/motitouch-swift-testing/SKILL.md) 规范，将此前分散在系统事件拦截层中的 22ms 震动裁决与防误触策略彻底纯值下沉，并补齐覆盖配置、状态机、防误触及实机竞态回放的全场景回归测试。

## 2. 核心变更
- **纯值裁决引擎抽离**：新建 `Sources/MotiTouchCore/Engine/PhysicalClickArbiter.swift`，收口 4 指即时拦截、3 指 22ms 震动裁决、`< 15ms` 并发 `leftMouseUp` 忽略、静态重压兜底（`dens >= 1.58`）及 `120ms` 防抖逻辑；`EventTapInterceptor` 统一调用该纯值策略。
- **动作预设扩充**：`KeyCombo` 新增 `.toggleFullScreen`（`⌃⌘F`，`keyCode: 3`）并在设置页提供选项。
- **专属测试生态与覆盖率门禁**：
  - 落地项目级技能 `.agents/skills/motitouch-swift-testing/SKILL.md`；
  - `Makefile` 新增 `make coverage` 目标集成 `xcrun xccov` 报告；
  - 新增 `GestureModelsTests.swift`、`PhysicalClickArbiterTests.swift` 并扩充 `GestureStateMachineTests.swift` 至全套 29 个回归用例。
- **应用图标与 Universal / Homebrew 发布流水线落地**：
  - 生成现代 macOS Sequoia 磨砂玻璃三指波纹应用图标并切分全套 `Sources/MotiTouchApp/Assets.xcassets/AppIcon.appiconset` 尺寸；
  - 更新 `project.yml`（`Debug` 保留 `arm64` 快速编译，`Release` 启用 `arm64 x86_64` Universal 构建与 `AppIcon` 编译）；
  - 接入 `.release.env`、`scripts/release.sh`（纯 Cask 模式，集成 `macos-homebrew-release`）及 `Makefile` 的 `release-local` / `publish` 入口，并初始化公开仓库 `vincentchyu/motitouch` 发布 `v0.1.0` 至 `vincentchyu/homebrew-tap`。

## 3. 实测验证结果
- `make coverage`：执行 **29 tests, 0 failures**（总耗时 `0.046s`），`MotiTouchCoreTests.xctest` 总体覆盖率 **99.07%**（`PhysicalClickArbiter.swift` `100.00%`、`PalmRejectionFilter.swift` `100.00%`、`TouchModels.swift` `100.00%`、`GestureStateMachine.swift` `97.88%`、`GestureModels.swift` `93.22%`）。
- `make sign`：使用 `Apple Development: vincent.yeung.bo@gmail.com (8P9JTC8C5G)` 成功重签。
- `make release-local VERSION=v0.1.0`：生成 `x86_64 arm64` Universal `MotiTouch.app`（含 79K `AppIcon.icns`）、`MotiTouch-macOS-v0.1.0.dmg` 与 `.zip` 并通过 `codesign --verify --deep --strict`。
