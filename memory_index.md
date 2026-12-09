# 记忆索引

## 2026-12-09

- **日期**: 2026-12-09
    - **聚合摘要**: 落地项目专属测试生态技能 `motitouch-swift-testing`、抽离纯值 `PhysicalClickArbiter`（覆盖率 99.07%）、补齐应用图标并接入 Homebrew Universal 发布流水线（`v0.1.0`）：
        1. 新建 `.agents/skills/motitouch-swift-testing/SKILL.md` 并在 `Makefile` 新增 `make coverage`（`xcrun xccov` 报告）；
        2. 将 22ms 震动裁决、0ms 并发 `leftMouseUp` 竞态、4 指即时拦截、静态重压兜底与 120ms 防抖下沉为纯 Swift 零依赖模块 `PhysicalClickArbiter`，供 `EventTapInterceptor` 与单测共同复用；
        3. 新增 `GestureModelsTests`、`PhysicalClickArbiterTests` 并扩充 `GestureStateMachineTests`（共 29 个用例全通过），核心模块覆盖率由 88.18% 提升至 **99.07%**；
        4. 生成全套 `Assets.xcassets/AppIcon.appiconset`，`project.yml` Release 放开 `arm64 x86_64` Universal，接入 `.release.env` 与 `scripts/release.sh` 并发布 `v0.1.0` / `v0.1.1` 至 GitHub Release 与 `vincentchyu/homebrew-tap` Cask；
        5. v0.2.0 核心漏洞修复：新增纯值 `ClickEventSequencer` 消除左键卡死/误吞抬起、将 `EventTapInterceptor` 迁移至专用线程 RunLoop、按 `deviceID` 隔离 `MultiDeviceGestureEngine`、接入 `MultitouchHotplugMonitor` 触控板热插拔重连，并切换 Release 打包为固定证书签名（42 用例全通过，覆盖率 **99.40%**）。
    - **特性清单**: [feature_manifest.md](./memory/2026-12-09/feature_manifest.md)

## 2026-12-08

- **日期**: 2026-12-08
    - **聚合摘要**: MotiTouch v0.1 工程骨架与 AI 约束体系初始化（适配 macOS 15.8.3 / arm64 / Xcode 26.1）：
        1. 对标 `sonic-lens` 落地 `AGENTS.md`、`GEMINI.md`、`memory_index.md`、`memory/2026-12-08/feature_manifest.md` 与 `.agents/skills.json`；
        2. 完成 `project.yml`（XcodeGen 声明式配置，无 TEST_HOST 纯逻辑单测靶标）与 `Makefile`（构建、测试、固定证书重签、运行全流程代理）；
        3. 实现分层核心：`MotiTouchCore`（防误触滤波 + 5 手势确定性状态机）、`MotiTouchBridge`（`dlopen`/`dlsym` 动态绑定 `MultitouchSupport.framework`）、`MotiTouchSystem`（`EventTapInterceptor` 配对吞噬、`ActionDispatcher` 中枢、休眠 0.5s 重连与权限管理）及 `MotiTouchApp`（`MenuBarExtra` + 按需订阅限频触控雷达设置面板）；
        4. 完成 `MotiTouchCoreTests` 确定性单测并通过 `xcodegen generate`、`xcodebuild build` 与 `xcodebuild test`。
    - **特性清单**: [feature_manifest.md](./memory/2026-12-08/feature_manifest.md)
