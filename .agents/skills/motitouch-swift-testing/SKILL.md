---
name: motitouch-swift-testing
description: MotiTouch（macOS 15 / Swift 6 / Apple Silicon）专属 Swift 测试生态技能，覆盖无 TEST_HOST 纯逻辑单元测试、触控帧与震动裁决回归回放、macOS SwiftUI 离屏快照与审图验收（联动 apple-ui-verification）、xccov 代码覆盖率门禁及沙盒执行红线。
---

# ⚡ MotiTouch Swift/macOS 测试生态专属技能 (`motitouch-swift-testing`)

本技能为 **MotiTouch**（macOS 15+ / Apple Silicon `arm64` / Swift 6.0 严格并发 / XcodeGen）提供**零硬件依赖、毫秒级反馈、防回归闭环**的原生测试与验证工作流。

---

## 1. 三层测试金字塔与边界红线

| 层级 | 覆盖目标 | 工程位置 | 核心硬约束 |
| :--- | :--- | :--- | :--- |
| **Layer 1：纯值状态机单测** | `PalmRejectionFilter`、`GestureStateMachine`、`MotiTouchConfig` 规则与向后兼容解码 | `Tests/MotiTouchCoreTests/` | **零 AppKit 依赖、零 `TEST_HOST`、零硬件、零权限弹窗**；单套运行耗时须 `< 0.5s` |
| **Layer 2：事件/触控真机回归闭环** | `EventTapInterceptor`（22ms 震动裁决、0ms 并发 `leftMouseUp` 竞态、拖拽放行）、`IOHIDButtonMonitor`、`ActionDispatcher` 演练模式 | 触控雷达「演练模式」日志 + `MotiTouchCoreTests` 抽象回放 | 利用雷达页内置 `dryRunInSelfApp` 安全采样毫秒级时序日志；每修复一例实机竞态 Bug，必须沉淀对应的确定性回放测试 |
| **Layer 3：macOS SwiftUI 视觉验收** | `SettingsView` 5 大面板与 `MenuBarExtra` 布局截断、浅/深色、文本溢出检查 | 联动全局技能 `apple-ui-verification` | 交互控件统一收口于 `MotiAccessibilityID`；修改 SwiftUI 视图后通过离屏快照渲染并用 `read_file` 亲眼审图确认 |

---

## 2. macOS 15 + Swift 6 + Agent 执行红线

1. **沙盒穿透执行（Xcode / Macro 限制）**：
   - 本工程使用 `@Observable` Swift Macro；在受限沙盒内直接运行 `xcodebuild` 会触发 `swift-plugin-server` 的 `sandbox-exec: sandbox_apply: Operation not permitted`。
   - **AI Agent 执行 `xcodebuild` / `make test` / `make coverage` / `make sign` 时，必须显式设置 `BypassSandbox: true`**。
2. **声明式工程同步**：
   - 新增或删除任何 `.swift` / 测试文件前，无需手改 `.xcodeproj`；若调整目录结构或依赖，必须修改根目录 `project.yml` 后再执行 `xcodegen generate`。
3. **固定证书重签保权限**：
   - 本地运行与真机测试统一使用 `make run` / `make sign`，自动选用本机钥匙串固定证书重签，避免辅助功能（TCC）权限随编译哈希失效。

---

## 3. 测试与覆盖率命令速查

```bash
# 1. 运行全套纯逻辑单元测试（秒级独立通过）
make test

# 2. 精确运行单个测试类或测试方法
xcodebuild -project MotiTouch.xcodeproj -scheme MotiTouch \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .derivedData \
  -only-testing:MotiTouchCoreTests/GestureStateMachineTests test

# 3. 生成全量代码覆盖率报告（Xcode xccov）
make coverage

# 4. 手动查看指定文件的行覆盖详情
xcrun xccov view --report --files-for-target MotiTouchCoreTests.xctest .derivedData/coverage.xcresult
```

> [!TIP]
> 也可以配合已挂载的 `XcodeBuildMCP` 工具（`get_coverage_report`、`get_file_coverage`）读取测试覆盖率详情。

---

## 4. 标准测试编写模板

### 4.1 多帧触控序列确定性回放模板 (`XCTest`)

```swift
import XCTest

final class GestureReplayTests: XCTestCase {
    func testReplayTouchSequence() {
        let machine = GestureStateMachine()

        // 1. 构建起始帧（t = 0.00s，归一化坐标 [0, 1]）
        let t0 = TouchFrame(timestamp: 100.00, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.50, size: 1.0, density: 1.35, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.60, size: 1.0, density: 1.38, phase: .touching),
            TouchPoint(id: 3, x: 0.75, y: 0.50, size: 1.0, density: 1.36, phase: .touching)
        ])
        XCTAssertNil(machine.process(frame: t0).triggeredGesture)

        // 2. 模拟拖拽/收拢帧或外部事件状态注入
        // ...

        // 3. 抬指归零验证是否按预期触发或抑制
        let release = machine.process(frame: TouchFrame(timestamp: 100.12, points: []))
        XCTAssertNil(release.triggeredGesture)
    }
}
```

### 4.2 配置向后兼容解码回归模板

每当向 `GestureThresholds` 或 `MotiTouchConfig` 新增持久化字段时，**必须**同步验证历史 JSON 缺少新字段时能安全回退默认值，防止用户本地 `UserDefaults` 配置丢失：

```swift
func testLegacyThresholdsJSONDecodesWithDefaults() throws {
    let legacyJSON = """
    {
      "tapMaxDuration": 0.20,
      "tapMaxDisplacement": 0.03,
      "mergeRatioThreshold": 0.55,
      "mergeMinStartRadius": 0.045,
      "palmEdgeMarginX": 0.05,
      "palmEdgeMarginY": 0.05,
      "palmMaxEdgeSize": 2.2
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(GestureThresholds.self, from: legacyJSON)
    XCTAssertTrue(decoded.enableThreeFingerDragProtection)
    XCTAssertEqual(decoded.dragLockCentroidThreshold, 0.04, accuracy: 0.0001)
}
```

### 4.3 macOS SwiftUI 离屏快照检查要点（联动 `apple-ui-verification`）

需要验收 `SettingsView` 面板布局时，使用 `NSHostingView` 挂载对应子视图并以 `cacheDisplay(in:to:)` 导出 PNG 至 `.derivedData/ui_snapshots/`，随后用 `read_file` 亲眼核查：
- 左侧 `NavigationSplitView` 边栏文字与图标是否截断；
- 「触控雷达」演练模式横幅与底部 10 条滚动日志区是否挤压画布；
- 「手势映射」下拉菜单最长项（如 `进入 / 退出全屏 (⌃⌘F)`）是否完整显示无省略号。

---

## 5. 实机日志防回归闭环 SOP

1. 在「触控雷达」页开启**演练模式**测试边界手势（避免误关窗口），或切到外部应用测试后切回「触控雷达」点击「复制诊断日志」。
2. 根据日志关键字段定位时序或物理特征：
   - `wait` / `delay`：事件到达与 `stage=1` 震动回馈时差（典型值 `0~10ms`）；
   - `dens`：指尖电容密度（拖拽/轻放约 `1.1~1.49`，重按约 `1.58~1.78`）；
   - `disp`：归一化指尖最大位移；
   - `hidBtn` / `stage`：IOKit HID 开关与 Force Touch 震动阶段。
3. 修复逻辑后：
   - 在 `MotiTouchCoreTests` 补全对应回归用例；
   - 运行 `make test` 与 `make coverage` 确认无回归；
   - 更新 `GEMINI.md` 契约表及 `memory/YYYY-MM-DD/feature_manifest.md`。
