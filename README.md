# MotiTouch

专为 **macOS 15+ (Apple Silicon `arm64` & Intel `x86_64` Universal)** 设计的原生极简触控板手势增强工具。菜单栏常驻（`LSUIElement`，无 Dock 图标），配备轻量级触发视觉 HUD 与按应用独立覆盖规则，专注解决核心刚需手势：

- **三指合并（平行向内收拢）**：默认触发 `⌘W`（关闭当前标签页/窗口）
- **单指锚定 + 左侧轻触（食指）**：中指停留触控板、左侧食指轻触抬起，默认触发 `⌘[`（后退 / 上一层，支持连续轻触）
- **单指锚定 + 右侧轻触（无名指）**：中指停留触控板、右侧无名指轻触抬起，默认触发 `⌘]`（前进 / 下一层，支持连续交替）
- **四指轻触（Tap）**：按需配置快捷键、系统全屏或中键
- **四指快速轻触两次（Double Tap）**：按需启用与配置（默认关闭，开启后单击将短暂等待区分双击）
- **四指物理点按（Click）**：四指同时按下触控板，吞噬原左键并触发指定动作

---

## 界面预览

![MotiTouch 界面预览 1](docs/images/screenshot-1.png)

![MotiTouch 界面预览 2](docs/images/screenshot-2.png)

---

## Homebrew 安装

```bash
brew tap vincentchyu/tap
brew install --cask vincentchyu/tap/motitouch
```

### 首次启动放行与权限说明

1. 通过 Homebrew Cask 安装时会自动执行 `postflight` 清理 Gatekeeper 隔离属性，安装完成后可直接启动；若为手动下载 DMG/ZIP 安装并被系统拦截，请在终端执行放行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/MotiTouch.app
   ```
2. 首次运行后，按应用内引导在 **系统设置 → 隐私与安全性** 中勾选 **辅助功能**（用于四指物理点按拦截、窗口全屏控制与键鼠动作注入）。
3. 从 `v0.2.0` 起发布版使用固定证书签名：从 `v0.1.x` 升级时需在系统设置中重新勾选一次权限，此后版本升级将自动保留授权。

---

## 快速开始（源码构建）

```bash
# 查看所有构建指令
make help

# 生成工程并运行纯逻辑单元测试
make test

# 编译并启动（若钥匙串存在本地签名证书会自动重签）
make run

# 编译 Release 并安装至 /Applications/MotiTouch.app
make install

# 本地打包多架构 Universal DMG/ZIP 至 dist/
make release-local VERSION=v0.4.0
```

---

## 必改的 macOS 系统防冲突设置

无论是否使用第三方工具，建议在 **系统设置 → 触控板** 中调整以下两项系统手势避免抢占：

1. **光标与点按 → 查询与数据检测器**：建议将默认的「三指轻点」更改为 **「用力点按」** 或 **「关闭」**，避免系统三指手势误识别抢占三指合并。
2. **更多手势 → 启动台**：如常用三指收拢接近拇指范围，建议关闭「拇指与三指捏合」。

---

## 权限与开发期固定签名建议

由于物理点按拦截（`CGEventTap`）依赖 **系统设置 → 隐私与安全性 → 辅助功能** 权限，每次重新编译若签名哈希改变会导致授权失效。建议在「钥匙串访问」中创建名为 **`MotiTouch Dev`** 的本地自签名代码证书：

1. 打开「钥匙串访问」→ 菜单栏「钥匙串访问」→「证书助理」→「创建证书…」。
2. 名称填写 `MotiTouch Dev`，身份类型选「自签名根证书」，证书类型选「代码签名」。
3. 之后执行 `make sign` / `make run` / `make install` 均会自动使用该证书重签，无需反复重新勾选辅助功能权限。
