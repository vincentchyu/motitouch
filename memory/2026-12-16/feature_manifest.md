# 特性清单：单指锚定左右轻触（TipTap Left / TipTap Right）

- **日期**：2026-12-16
- **关联分支 / 基线**：`main`

## 1. 核心目标

新增类似「跷跷板轻触」的单指锚定左右轻触手势（`tipTapLeft` / `tipTapRight`）：用户将中指（或任意单指）停留在触控板上作为锚点，左侧食指轻触后抬起触发 `tipTapLeft`（默认映射 `⌘[`，浏览器后退 / 访达上一层），松开后右侧无名指轻触后抬起触发 `tipTapRight`（默认映射 `⌘]`，浏览器前进 / 访达下一层）；保持中指不抬起支持连续重复或左右交替轻触。

## 2. 关键架构与代码变更

### 2.1 `MotiTouchCore`（核心模型与状态机）
- **手势与快捷键预设（`GestureModels.swift`）**：
  - `GestureKind` 新增 `.tipTapLeft` 与 `.tipTapRight`（置于 `.threeFingerMerge` 之后，`doubleTapCounterpart` 为 `nil`）。
  - `KeyCombo` 新增 `.navigateBack`（`⌘[`）与 `.navigateForward`（`⌘]`），并在 `MotiTouchConfig.default.actions` 中默认绑定至 `.tipTapLeft` 与 `.tipTapRight`。
  - `GestureThresholds` 新增 8 个带向后兼容默认值的参数：`tipTapAnchorMinHold`（默认 `0.08s`）、`tipTapMaxDuration`（默认 `0.25s`）、`tipTapMaxAnchorShift`（默认 `0.045`）、`tipTapMinHorizontalGap`（默认 `0.03`）、`tipTapMaxTapperDisplacement`（默认 `0.055`）、`tipTapMaxVerticalOffset`（默认 `0.18`）、`tipTapAnchorMinY`（默认 `0.15`）与 `tipTapAnchorSettleDrift`（默认 `0.02`），旧配置解码通过 `decodeIfPresent` 自动回退。
- **状态机判定与防误触（`GestureStateMachine.swift`）**：
  - 锚点锁定与反双指右键：首次伴随指落下前，锚点需已单独停留至少 `tipTapAnchorMinHold`；两指同帧落下或间隔过短时立即锁定本周期 `isTipTapLockedOutInCycle`，防止普通双指操作在后续帧误判。单指阶段移动超过 `tipTapAnchorSettleDrift`（默认 `0.02`）视为滑动光标，自动重置停稳计时并解除连击免检（`isTipTapChainArmed = false`）。
  - 几何约束与方向判别：要求锚点位于底边大拇指区之上（`anchor.y >= tipTapAnchorMinY`）、两指高度差不超过 `tipTapMaxVerticalOffset`（`|dy| <= 0.18`），且水平间距满足 `tipTapMinHorizontalGap`；伴随指 `x < anchor.x` 判定为 `.tipTapLeft`、`x > anchor.x` 判定为 `.tipTapRight`；在伴随指抬起且仍保留锚点时触发，并激活 `isTipTapChainArmed` 状态以支持不抬中指连续轻触。
  - 防误触与多指互斥：锚点移动超过 `tipTapMaxAnchorShift`（如双指滚动）或触点数达到 3 指及以上时立即锁定本周期 TipTap；伴随指超时或位移超限仅取消本次候选（记录 `disqualifiedTapperID` 防止未抬指前原地复活），抬起伴随指后仍可继续使用同一锚点；与物理点按（`wasPhysicalClickConsumed`）互斥。

### 2.2 `MotiTouchApp`（设置界面）
- **预设与阈值调节（`SettingsView.swift`）**：
  - 提取文件级共享 `GestureActionPreset`，避免全局手势映射与应用规则重复定义快捷键列表，新增「后退 / 上一层 (⌘[)」与「前进 / 下一层 (⌘])」。
  - `ThresholdsTabView` 新增「单指锚定左右轻触（TipTap）」设置区块，支持滑块调节锚点最小停留时长（`60–250 ms`）与伴随指最大轻触耗时（`120–400 ms`）。
- **应用专属规则配置（`AppState.swift` + `SettingsView.swift`）**：
  - `AppState` 新增 `setAppRuleOverride(id:gesture:action:)` 支持按应用单手势覆盖或清除回退全局。
  - `AppRulesTabView` 升级为「从常用预设添加」一键添加（Safari / 访达 / Chrome / VS Code）+ 可展开卡片 `AppRuleCardView`：修复开关标签远距排版引发的“显示全部禁用”误解，展示清晰状态胶囊（全部禁用 / 已单独覆盖 N 项 / 跟随全局），展开后可逐项配置「跟随全局」或覆盖指定手势。
- **事件注入修饰键隔离与伴生点击抑制（`ActionDispatcher.swift` + `ClickEventSequencer.swift` + `EventTapInterceptor.swift`）**：
  - 将 `postMiddleClick` 与 `postKeyCombo` 的 `CGEventSource` 从 `.combinedSessionState` 改为 `.privateState`，并在 `keyUp` 清空 `flags = []`，防止注入 `⇧⌘[` / `⇧⌘]` 等组合键后 `Shift` 修饰状态残留到全局会话。
  - 在 `ClickEventSequencer` 新增 `tipTapClickSuppressionSeconds`（`200ms`）与 `recordTipTapTriggered(at:)`，当 `MultitouchDeviceManager` 触发有效 TipTap 手势时同步通知 `EventTapInterceptor.notifyTipTapTriggered()`，完整吞掉系统「轻点来点按（`Clicking = 1`）」合成的伴生左键点击（按下/拖动/抬起），且不触发 `.markPhysicalClickConsumed` 以保障连续轻触体验。
- **轻触视觉 HUD（`GestureModels.swift` + `GestureHUDController.swift` + `ActionDispatcher.swift` + `AppState.swift` + `SettingsView.swift`）**：
  - 在 `MotiTouchConfig` 新增 `isVisualHUDEnabled` 开关（默认 `true`，向后兼容旧 JSON）。
  - `ActionDispatcher.dispatchIfActive` 先同步回调通知上层展示 HUD，再异步向 `dispatchQueue`/`fullScreenQueue` 派发操作，消除提示滞后。
  - 遵循 Apple HIG（`materials.md` / `liquid-glass.md` / `motion.md` / `accessibility.md`）新建 `GestureHUDController`：采用非激活无焦点穿透 `NSPanel` + `NSVisualEffectView(.hudWindow)` 极简胶囊，位于鼠标所在屏幕底部安全区上方黄金余光区（`13%` 高度）；具备 `0.09s` 极速入场、`1.10s` 稳定驻留、`0.35s` 柔和缓出、连续触发计数（`×N`）与 SF Symbol 轻弹反馈，并完整自适应浅/深色衬底、降低透明度、增强对比度与减弱动态效果；不包含触控板触觉反馈。

### 2.3 `MotiTouchCoreTests`
- 扩展 `GestureModelsTests` 与 `GestureStateMachineTests`，新增覆盖默认映射、旧配置向后兼容、左右交替与连续触发、同帧/短间隔双指拦截、锚点滑动锁定、伴随指超时/滑动防复活、三指抬指过渡隔离、锚点先抬与物理点按互斥等测试矩阵。

## 3. 验证记录

- `make test`：51 个核心逻辑单元测试全部通过（0 失败）。
- `make build`：Debug App 编译通过，零错误。
