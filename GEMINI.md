# ⚡ MotiTouch Quick Memory

MotiTouch 核心架构蓝图、领域规则、开发规范与防坑记忆。AI Agent 在进行任何代码变更前必须阅读并遵循。

---

## 0. 长期记忆与抽象母规则

### 0.1 记忆管理协议 (Memory Protocol)
- **历史索引**：[memory_index.md](./memory_index.md) 是全仓开发的特性历史索引。
- **更新守则**：重大特性开发、架构重构或核心逻辑修复后，必须执行：
  1. 在 `memory/YYYY-MM-DD/` 下创建详细的 `feature_manifest.md` 特性清单；
  2. 将清单挂载到 `memory_index.md` 顶部；
  3. 同步更新本 `GEMINI.md` 核心业务契约。

### 0.2 四大约束母规则
1. **热路径零阻塞**：`MultitouchSupport` 帧回调与 `CGEventTap` 回调内严禁主线程同步等待、严禁高频 I/O 或日志刷屏、严禁直接驱动 SwiftUI 状态刷新；仅通过 `OSAllocatedUnfairLock` 更新轻量快照并向专用队列异步派发。
2. **纯值状态机与硬件解耦**：所有触控滤波、手势判定、防误触算法必须收口于零 AppKit 依赖的纯 Swift 模块 `MotiTouchCore`，100% 确定性单元测试覆盖；严禁将手势判定逻辑散落在 C 桥接回调或 `CGEventTap` 中。
3. **高频状态专仓隔离**：低频配置、权限态与开关归属 `@MainActor AppState`；60–120Hz 触控诊断帧仅在调试面板 `onAppear` 时向设备管理器按需订阅并限频（约 30fps）进入 `TouchMonitorStore`，`onDisappear` 立即退订，严禁全局广播高频触控数据。
4. **工程声明式驱动**：Xcode 工程唯一权威源为 `project.yml`（通过 `xcodegen generate` 生成），严禁手改 `.xcodeproj` 工程文件；编译、测试、固定签名与运行统一由根目录 `Makefile` 代理。

---

## 1. 项目架构蓝图与模块索引

### 1.1 目标运行环境与分发形态
- **系统基线**：macOS 15.0+（本机主力开发与运行环境为 macOS 15.8.3 Sequoia, Apple Silicon `arm64`；Release 分发构建支持 `arm64 x86_64` Universal）。
- **工具链**：Xcode 26.1 / Swift 6.0 严格并发检查 / XcodeGen。
- **应用形态**：极简菜单栏常驻应用（`LSUIElement = YES`，无 Dock 图标）+ 原生 SwiftUI 设置与按需触控雷达诊断窗口，配备 `Assets.xcassets/AppIcon` 应用图标并通过 `.release.env` + `scripts/release.sh`（`macos-homebrew-release`，Release 使用本机固定证书签名）以 Homebrew Cask 形式分发。

### 1.2 核心模块职责
- **`Sources/MotiTouchCore/`**: 纯 Swift 值类型与确定性手势状态机（`TouchModels`、`GestureModels`、`PalmRejectionFilter`、`GestureStateMachine`）。零系统框架 GUI 依赖，直接被 `MotiTouchCoreTests` 独立装载运行。
- **`Sources/MotiTouchBridge/`**: `MultitouchSupport.framework` 动态加载与 Objective-C/C 桥接层（`MultitouchBridge.h/m`、`MotiTouch-Bridging-Header.h`），通过 `dlopen`/`dlsym` 绑定私有符号并将 `MTTouch` 帧转换为扁平 `MTBridgeTouch` 结构。
- **`Sources/MotiTouchSystem/`**: 系统能力与事件调度层：
  - `MultitouchDeviceManager`: 统筹帧桥接、手掌过滤、状态机驱动、休眠唤醒重连（`0.5s` 延迟）及限频诊断订阅。
  - `EventTapInterceptor`: `CGEventTap` 全局 `leftMouseDown` / `leftMouseUp` 拦截与配对吞噬。
  - `ActionDispatcher`: 唯一动作调度中枢（按前台应用 `bundleIdentifier` 裁决规则并派发中键或快捷键）。
  - `PermissionManager` / `ConfigStore` / `LaunchAtLoginService`: 辅助功能权限检查、配置持久化与 `SMAppService` 开机自启。
- **`Sources/MotiTouchApp/`**: SwiftUI 菜单栏托盘（`MenuBarExtra`）与分栏设置界面（手势映射、灵敏度与防误触、应用规则、触控雷达诊断、权限与系统防冲突向导）。
- **`Tests/MotiTouchCoreTests/`**: 无 `TEST_HOST` 独立纯逻辑单元测试集。

### 1.3 模块调用拓扑
`MotiTouchBridge` -> `MotiTouchSystem (MultitouchDeviceManager / EventTapInterceptor)` -> `MotiTouchCore (PalmRejectionFilter / GestureStateMachine)`  
`GestureTrigger` -> `MotiTouchSystem (ActionDispatcher)` -> `CGEventPost`  
`MotiTouchApp (Views)` -> `AppState` / `TouchMonitorStore` -> `MotiTouchSystem`

---

## 2. 开发规范与最佳实践

### 2.1 语言与并发规范 (Swift 6)
- **中文第一**：所有新增代码注释、文档字符串、日志输出与文档均使用**简体中文**。
- **严格并发**：默认启用 Swift 6 并发模型；跨域数据模型统一遵循 `Sendable`、`Equatable`、`Codable`；共享可变状态优先使用 `OSAllocatedUnfairLock` 或 `@MainActor` 隔离。
- **单一职责与唯一调度中枢**：动作规则解析（全局配置 + 按 `bundleIdentifier` 覆盖）与事件注入统一收口在 `ActionDispatcher`，严禁在 UI 或 `EventTapInterceptor` 各自手写快捷键派发逻辑。

### 2.2 测试边界与 UI 验收规范
- **专属测试生态技能**：详见 [`.agents/skills/motitouch-swift-testing/SKILL.md`](./.agents/skills/motitouch-swift-testing/SKILL.md)（含三层测试金字塔、沙盒穿透红线、`make coverage` 覆盖率报告及状态机回放模板）。
- **确定性纯逻辑单测**：`make test` 必须零硬件、零辅助功能权限弹窗、秒级独立通过；新增或调整状态机阈值与边界规则时必须同步补全 `MotiTouchCoreTests`。
- **UI 验收**：若调整 SwiftUI 设置面板或诊断雷达视图，需遵循 `apple-ui-verification` 规范：为交互组件保留稳定 `accessibilityIdentifier`，通过构建验证与截图检查确保无截断、重叠与越界。

### 2.3 本地签名与权限持久性规范
- `CGEventTap` 拦截物理按压依赖「辅助功能（Accessibility）」权限；Ad-Hoc 签名每次编译会变更二进制 CDHash 导致授权失效。
- 启动时 `AppState` 自动检查辅助功能权限及代码签名状态（`PermissionManager.currentCodeSigningStatus()`）；未授权时自动弹出「权限与防冲突」向导页并启动 1s 轻量轮询，用户授权后免重启自动激活。
- `Makefile` 的 `make sign` / `make install` / `make run` 自动检索钥匙串中的 `MotiTouch Dev`、`Developer ID Application` 或 `Apple Development` 证书重签，保证本机授权只需勾选一次、升级永久保留。

---

## 3. 核心领域模型与 macOS 15 防坑契约

| 核心概念 / 组件 | 核心边界 / 身份 | 关键规则与不变量 |
| :--- | :--- | :--- |
| **核心手势 (`GestureKind`)** | `threeFingerMerge`<br>`tipTapLeft` / `tipTapRight`<br>`fourFingerTap` / `fourFingerDoubleTap`<br>`fourFingerClick`<br>`fiveFingerClick` | 1. 双击动作默认关闭；只有对应双击映射启用时，单击才延迟最多 **350ms** 以区分双击，并由第二次轻触优先触发双击；<br>2. 四指/五指物理点按触发后立即标记周期已消费，抬指时禁止重复触发 Tap/TipTap；<br>3. 三指合并在单次触摸周期内触发一次即锁定 `hasTriggeredMerge = true`，抬指归零后重置；<br>4. 单指锚定左右轻触（TipTap）要求锚点首次单独停留 `>= tipTapAnchorMinHold`（默认 80ms），且锚点需满足 `y >= tipTapAnchorMinY`、两指 `|dy| <= tipTapMaxVerticalOffset`（排除底边拇指搭放与上下错位轻点），单指移动超过 `tipTapAnchorSettleDrift` 要重新停稳计时；伴随指轻触抬起时触发并保留锚点以支持不抬中指连续触发，已进入连续触发后不再因锚点微晃锁死周期；出现 3 指时立即锁定本周期防误触；<br>5. **三指轻触 / 三指双击 / 三指点按已彻底移除**（枚举、仲裁、暂扣、IOHID、输入监控权限、系统三指拖拽探测全部删除）；`MotiTouchConfig` / `AppGestureRule` 解码持久化配置时忽略这些旧键，同时将旧 `.keyCombo(.toggleFullScreen)` 自动归一化为 `.toggleFullScreen`、未知已删动作自动回退为 `.none`，不得因旧键使整份配置作废。 |
| **三指拖拽互斥保护 (`GestureStateMachine`)** | `isThreeFingerDragging`<br>`dragLockCentroidThreshold`<br>`mergeMinConvergenceRatio` | 1. 质心平移 `>= 0.04` 且指距保持比 `> 0.82` 时立即进入本周期拖拽锁定（首次进入通过 `didEnterThreeFingerDragLock` 上报一次诊断日志至触控雷达），后续即使手指顺势并拢也不得触发 `threeFingerMerge`；<br>2. 收缩触发需满足收缩主导比（收缩幅度相对质心平移主导），避免拖拽窗口/划选文本时误关闭标签页。 |
| **边缘防误触 (`PalmRejectionFilter`)** | `x < marginX` 或 `x > 1 - marginX` 或 `y < marginY` | 仅当触点位于边缘且接触面积 `size > palmMaxEdgeSize` 时过滤，避免误杀合法边角多指手势；非接触态（hover/leaving）不计入活跃手指数。 |
| **休眠唤醒与设备热插拔 (`MultitouchHotplugMonitor`)** | `NSWorkspace.didWakeNotification`<br>`AppleMultitouchDevice` IOKit 通知 | 1. 唤醒时先停用释放旧 `MTDeviceRef`，延迟 **0.5s** 单次重建；失败后等待热插拔通知或用户手动重连再试；<br>2. 手动重连/停止时必须取消并使已排队的唤醒任务失效，防止旧任务在恢复后再次重启监听器；<br>3. 通过 IOKit 监听 `AppleMultitouchDevice` 的 `kIOFirstMatchNotification` / `kIOTerminatedNotification`，蓝牙或外接触控板插拔后延迟 **1.0s** 自动重建并刷新 UI。 |
| **多设备隔离 (`MultiDeviceGestureEngine`)** | `deviceID` 独立状态机<br>`primaryDeviceID` 主快照 | `MultitouchBridge` 透传 `deviceID`（`frameHandler` 为 `atomic`），每台触控板维护独立 `GestureStateMachine`，防止内建与外接蓝牙触控板混流或空帧清零手势；对外以主活跃设备快照（含 `isTipTapInteractionActive`）驱动点按裁决与触控雷达。 |
| **物理点按与伴生左右键拦截 (`ClickEventSequencer` + `EventTapInterceptor`)** | 专用线程 RunLoop<br>左/右键 `Down` / `Dragged` / `Up` | 1. `CGEventTap` 订阅左键及右键的按下/拖动/抬起，运行在独立 `.userInteractive` 线程 RunLoop，必须等 RunLoop 就绪且系统确认 tap 已启用后才报告启动成功；被系统禁用时记录诊断并请求重新启用；<br>2. 四指 / 五指物理点按按压即时拦截（系统没有四指/五指拖拽）：吞掉按下、拖动与抬起，两者共用单调时钟 `120ms` 防抖（防抖期内仍标物理点按已消费并吞噬，仅抑制重复派发）；<br>3. TipTap 伴生左右键抑制：由 `ActiveTouchSnapshot.isTipTapInteractionActive`（候选期/连击期事前拦截，仅当前上下文启用 TipTap 时生效）+ 触发后 `250ms` + 周期全部抬指后 `150ms` 尾帧窗口协同覆盖，左右键吞噬状态互相隔离；普通双指同时落下与底边拇指不激活该交互态；<br>4. 三指合并伴生左键拖拽轻量抑制（零暂扣）：由 `ActiveTouchSnapshot.isThreeFingerMergeInteractionActive`（收缩期/已触发期事前拦截，数学上与 `dragLockMinRadiusRatio` 互斥，仅当前上下文启用三指合并时生效）+ 触发后 `250ms` + 周期全部抬指后 `150ms` 尾帧窗口协同覆盖，仅拦截左键且不影响右键与正常平行三指拖移；<br>5. 每次按下重置对应按键的吞噬状态（无需超时兜底，长按不会漏出孤立抬起，抬起丢失也不影响下一次点击）；触控雷达页面可见且本应用处于前台时，`ActionDispatcher` 启用 `dryRunInSelfApp` 屏蔽真实事件注入。 |
| **窗口全屏与优雅退出控制 (`ActionDispatcher`)** | `AXUIElement` + `fullScreenQueue`<br>`⌃⌘F` 受控兜底<br>`NSRunningApplication.terminate()` | 1. 前台应用切换时同步缓存 `(bundleID, pid)`，并在独立 `fullScreenQueue` 执行 AX 控制，不阻塞中键/快捷键 `dispatchQueue`；<br>2. 优先读写 `AXFullScreen`，次选校验 `kAXFullScreenButtonSubrole` 后的绿灯按钮 `kAXPressAction`，所有 AX 对象统一 `0.2s` 超时；<br>3. 严格区分三态结果：`.cannotComplete` / `.apiDisabled` / 无窗口 / 绿灯 `!isEnabled` 返回 `.unsupportedByWindow` 直接结束，仅窗口未暴露标准 AX 全屏属性时回退 `⌃⌘F`；<br>4. `.terminateApp` 通过 `NSRunningApplication.terminate()` 发送标准退出请求（非模拟 `⌘Q`），仅对 `.regular` 前台应用生效，且显式拦截 MotiTouch 自身与 Finder (`com.apple.finder`)。 |
| **自注入防死循环** | `eventSourceUserData = 0x4D544348` | 所有由 `ActionDispatcher` 通过 `CGEventPost` 注入的鼠键事件必须写入 `0x4D544348`（"MTCH"）标记；`EventTapInterceptor` 入口见此标记直接放行。 |
| **系统手势防冲突提示** | macOS 系统设置 → 触控板 | 引导用户在系统设置中调整「查询与数据检测器」（避免三指误抢占）及按需关闭「拇指与三指捏合（启动台）」。 |

---

*文档版本: v0.5 | 维护原则: 保持高密度架构事实与契约，变更特性后同步更新 memory_index.md 与 feature_manifest.md。*
