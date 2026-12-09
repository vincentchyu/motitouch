# Feature Manifest — MotiTouch v0.1 架构初始化与核心手势引擎

- **日期**: 2026-12-08
- **状态**: 已完成并通过单测与编译验证

## 1. 背景与目标
针对 Apple Silicon (macOS 15.8.3, `arm64`) 打造轻量级、低内存、零冗余模块的原生触控板手势增强工具 **MotiTouch**，聚焦 5 个核心刚需手势：
- 三指合并（平行向内收拢，默认 `⌘W`）
- 三指轻触（默认鼠标中键）
- 三指物理点按（默认鼠标中键）
- 四指轻触（可配置快捷键/中键，默认无动作或按需启用）
- 四指物理点按（可配置快捷键/中键）

## 2. AI 约束体系（对标 sonic-lens）
- `AGENTS.md` + `GEMINI.md` 确立四大母规则：热路径零阻塞、纯值状态机与硬件解耦、高频状态专仓隔离、工程声明式驱动。
- `memory_index.md` 与 `memory/2026-12-08/feature_manifest.md` 建立可追溯变更索引。
- `.agents/skills.json` 裁剪无关技能，聚焦 Swift / macOS / Apple UI 验证工作流。

## 3. 架构分层落地
- `Sources/MotiTouchCore/`: 纯 Swift 6 `Sendable` 模型、`PalmRejectionFilter`、`GestureStateMachine`。
- `Sources/MotiTouchBridge/`: `MultitouchSupport.framework` 动态加载（`dlopen`/`dlsym`），提供线程安全设备启停与休眠重载接口。
- `Sources/MotiTouchSystem/`: `MultitouchDeviceManager`、`EventTapInterceptor`、`ActionDispatcher`、`PermissionManager`、`ConfigStore`、`LaunchAtLoginService`。
- `Sources/MotiTouchApp/`: `LSUIElement` 菜单栏常驻 App、`AppState`（低频）与 `TouchMonitorStore`（限频 30fps 按需订阅）分离、原生 SwiftUI 设置面板与触控雷达。
- `Tests/MotiTouchCoreTests/`: 无硬件依赖纯逻辑单元测试。

## 4. 增量增强（同日）
- **三指拖拽互斥保护**：在 `GestureThresholds` 与 `GestureStateMachine` 新增早期拖拽锁（质心平移 `>= 0.04` 且指距保持比 `> 0.82`）与收缩主导比双防线，确保系统三指拖拽窗口/划选文本及拖拽结尾顺势并拢手指不误触发 `threeFingerMerge` 或 `threeFingerTap`。
- **物理点按与系统三指拖拽合成点击精准分离（IOKit HID + 22ms 震动裁决 + 雷达演练模式）**：
  - 新增 `IOHIDButtonMonitor`（逐台打开 `0x05AC` / `0x004C` Apple 触控板并跳过被 Karabiner 独占的键盘）联合 `NSEvent` 全局/本地 `.pressure` 监听；
  - 在 `EventTapInterceptor` 落地 `22ms` 震动裁决窗口，解决 `leftMouseDown` 比 `stage=1` 早到 6~10ms 导致误锁拖拽的问题，并监听 `leftMouseDragged` 即时放行；
  - `ActionDispatcher` 新增 `dryRunInSelfApp`，在触控雷达页前台测试时屏蔽真实快捷键/点击注入，改为打印 `[模拟执行]` 防止 `⌘W` 关闭设置窗。
- **启动授权引导与固定证书持久化**：`PermissionManager` 新增 `SecCodeCopySigningInformation` 签名持久性识别；`AppState` 启动自动检查辅助功能权限并在未授权时自动打开向导页 + 1s 轮询免重启生效；`Makefile` 自动选用钥匙串中可用证书（优先 `MotiTouch Dev` / `Developer ID Application` / `Apple Development`）重签。
