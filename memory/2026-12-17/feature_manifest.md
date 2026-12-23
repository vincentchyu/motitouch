# 特性清单：修复 TipTap 伴生文字选中与右键点击误触

- **日期**：2026-12-17
- **关联分支 / 基线**：`main`

## 1. 核心目标

彻底解决中指锚定 + 食指/无名指左右轻触（TipTap）时在可编辑/可点击界面触发**选中文字**以及在支持右键的软件中触发**右键菜单（辅助点按）**的问题，同时确保普通单指点击与双指右键 100% 正常放行。

## 2. 根因总结

1. `EventTapInterceptor` 原先仅订阅了左键事件（`leftMouseDown` / `leftMouseDragged` / `leftMouseUp`），完全未拦截右键事件，导致系统「双指轻点辅助点按」直接穿透。
2. 伴生点击抑制仅靠触发后 `200ms` 事后窗口，存在跨线程竞态（`MultitouchBridge` 与 `CGEventTap` 独立线程并发）：在候选期、连续触发未抬指期间、或中指最终抬起超出 `200ms` 后产生的系统左/右键按下事件无法被提前拦截，放行按下后中指微移即演变为拖选文字或双击选词。
3. 多屏开启 `focusHoveredWindowBeforeAction` 时，`MultitouchDeviceManager` 仅检查前台应用规则而非悬停规则，存在漏开抑制窗口的场景。

## 3. 关键变更

### 3.1 `MotiTouchCore`（状态机与点击序列器）
- **`TouchModels.swift`**：`ActiveTouchSnapshot` 新增 `isTipTapInteractionActive`（候选期 `tipTapCandidate != nil` 或连击周期 `hasTriggeredTipTapInCycle == true` 时为 `true`）。
- **`GestureStateMachine.swift` & `MultiDeviceGestureEngine.swift`**：`StateMachineStepResult` 新增 `didEndTipTapCycle` 标记，在曾触发 TipTap 的周期归零抬指时发出，且普通双指同时落下与底边拇指场景绝不激活 TipTap 交互态。
- **`ClickEventSequencer.swift`**：
  - 拆分为 `isSwallowingLeftPress` 与 `isSwallowingRightPress` 独立配对状态；
  - `tipTapClickSuppressionSeconds` 调整为 `0.25s`，新增 `tipTapCycleEndSuppressionSeconds = 0.15s` 与 `recordTipTapCycleEnded(at:)`；
  - `handleMouseDown` 与新增的 `handleRightMouseDown` / `handleRightMouseDragged` / `handleRightMouseUp` 均在「TipTap 交互期事前抑制（需当前上下文启用 TipTap）」或「触发后 250ms / 周期结束 150ms 窗口」内吞噬按下、拖动与抬起。

### 3.2 `MotiTouchSystem`（事件拦截与调度）
- **`ActionDispatcher.swift`**：新增内存态零阻塞查询 `isTipTapEnabledInCurrentContext()`，综合全局开关、前台应用与悬停多屏覆盖规则判断是否开启 TipTap。
- **`EventTapInterceptor.swift`**：`CGEventTap` 掩码增加 `.rightMouseDown` / `.rightMouseDragged` / `.rightMouseUp`，新增 `notifyTipTapCycleEnded()` 并在左右键按下时协同 `snapshot.isTipTapInteractionActive` 与上下文开关进行全链路抑制。
- **`MultitouchDeviceManager.swift`**：在 `handleBridgeFrame` 捕捉 `didEndTipTapCycle` 通知拦截器，并将 `dispatchGesture` 判定统一切换至 `isTipTapEnabledInCurrentContext()`。

### 3.3 `MotiTouchCoreTests`
- 扩展 `ClickEventSequencerTests` 与 `GestureStateMachineTests`，新增覆盖事前/事中/事后左右键抑制、左右键互不串扰、上下文关闭放行、状态机生命周期及普通双指右键防误杀等测试（共 55 用例全通过）。

---

## 4. 新增：五指点按直接退出应用（非 ⌘Q）

### 4.1 设计目标
- 提供高指向性、极低误触率的五指物理点按手势（`GestureKind.fiveFingerClick`），默认绑定「直接退出应用（非 ⌘Q）」（`GestureAction.terminateApp`）。
- 与四指点按一样，macOS 无五指拖拽手势，按下即可在 `CGEventTap` 回调中即时裁决并吞噬，零暂扣、零额外权限。

### 4.2 关键变更
- **`GestureModels.swift`**：新增 `GestureKind.fiveFingerClick` 与 `GestureAction.terminateApp`（含完整容错 `Codable`），默认配置将 `.fiveFingerClick` 设为 `.terminateApp`。
- **`ClickEventSequencer.swift` & `EventTapInterceptor.swift`**：`handleMouseDown` 支持 `fiveFingerClickActive`，与四指点按共用 120ms 防抖并吞噬按下/拖动/抬起及标记 `.markPhysicalClickConsumed`。
- **`ActionDispatcher.swift`**：通过 `NSRunningApplication(processIdentifier: pid)?.terminate()` 发送标准 AppleEvent 优雅退出前台应用（未保存文档会弹窗提示），严格限定 `activationPolicy == .regular`，并显式拦截自身与 Finder（`com.apple.finder`）。
- **`SettingsView.swift` & `GestureHUDController.swift`**：新增「直接退出应用（非 ⌘Q）」预设选项与 `power` 图标「退出应用」视觉 HUD 反馈。
- **`MotiTouchCoreTests`**：新增 `GestureModelsTests.testTerminateAppRoundTripAndUnknownActionFallback` 与 `ClickEventSequencerTests.testFiveFingerClickDispatchesSwallowsAndSharesDebounceWithFourFingerClick`。
