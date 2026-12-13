# 特性清单：去掉三指相关手势收尾与系统全屏 AX 精修

- **日期**：2026-12-13
- **关联分支 / 基线**：`main`（基于 `fa68b9d` / `v0.2.0`）

## 1. 核心目标

1. 完成「去掉三指轻触 / 三指双击 / 三指物理点按」大重构的边界修复与二次去复杂性瘦身，只保留三指合并与四指手势，权限收敛为单一「辅助功能」。
2. 在不抢应用快捷键、不受系统语言影响的前提下，精修 `ActionDispatcher` 的 `AXUIElement` 窗口全屏控制，消除跨进程同步超时阻塞与误回退问题。

## 2. 关键架构与代码变更

### 2.1 `MotiTouchCore`（纯值状态机与模型）
- **合并冗余抽象**：将仅剩四指点按判定的 `PhysicalClickArbiter`（及 `PhysicalClickArbiterTests`）直接并入 `ClickEventSequencer.handleMouseDown(activeFingerCount:actionIsActive:now:)`，保留 `0.12s` 防抖常量与吞噬配对逻辑。
- **防抖期消费标记修复**：120ms 防抖期内拦截四指按下时仍输出 `.markPhysicalClickConsumed`，阻止快速二次四指轻按抬起时误触发 `fourFingerTap`。
- **热路径快照瘦身**：移除 `ActiveTouchSnapshot` 中不再被业务消费的 `isThreeFingerDragging`、`maxFingerDisplacement` 与 `averageDensity`，同步移除 `GestureStateMachine` 每帧最大值计算与 `GestureKind.singleTapCounterpart`。
- **旧配置兼容升级**：在 `KeyedDecodingContainer.decodeGestureActionMap` 解码入口安全跳过已删三指旧键，并统一将历史 `.keyCombo(.toggleFullScreen)` 自动归一化为 `.toggleFullScreen`。

### 2.2 `MotiTouchSystem` & `MotiTouchApp`
- **精修全屏 AX 调度（`ActionDispatcher`）**：
  - 前台应用切换监听中同步缓存 `(bundleID, pid)`，消除后台线程访问 `NSWorkspace.shared.frontmostApplication`；
  - 新增独立 `fullScreenQueue` 执行 `.toggleFullScreen`，避免跨进程 AX IPC 阻塞常规中键/快捷键 `dispatchQueue`；
  - 引入三态结果 `FullScreenAXOutcome`（`.toggled` / `.unsupportedByWindow` / `.fallbackToShortcut`），统一设置 `0.2s` 超时（含绿灯按钮 `button`），增加 `kAXFullScreenButtonSubrole` 校验防误点 Zoom 按钮，明确不可全屏/无窗口/进程超时时不回退 `⌃⌘F`。
- **事件拦截与唤醒稳定性**：
  - `EventTapInterceptor` 防抖改用单调时钟 `ProcessInfo.processInfo.systemUptime`；
  - `MultitouchDeviceManager` 将唤醒后 `eventTapInterceptor?.start()` 移至后台 `reloadQueue`（消除主线程最长 1s 阻塞），删除已失效的 `bridge.reloadDevices()` 死分支，并将 `resetTapSequenceRecognizers()` 改为 `removeAll()`（消除未使用返回值编译警告与指针键堆积）；
  - 抽取公共 `SendableBox<T>`，消除三处重复定义。
- **UI 与文档同步**：清理 `SettingsView`、`PermissionManager`、`README.md`、`GEMINI.md` 与 `motitouch-swift-testing` 技能中的三指/输入监控/IOHID 残留。

## 3. 验证记录

- `make test`：全量纯逻辑单测通过（详见本次提交验收结果）。
- 无缓存 `clean build`：零编译错误、零 Swift/Clang 代码告警。
- `make coverage`：核心模块 `MotiTouchCoreTests` 保持 99%+ 覆盖率。
