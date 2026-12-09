.PHONY: help generate build release release-local publish test coverage sign install run clean

PROJECT := MotiTouch.xcodeproj
SCHEME := MotiTouch
DERIVED_DATA := .derivedData
DESTINATION := platform=macOS,arch=arm64
APP_PATH := $(DERIVED_DATA)/Build/Products/Debug/MotiTouch.app
RELEASE_APP_PATH := $(DERIVED_DATA)/Build/Products/Release/MotiTouch.app
INSTALL_PATH := /Applications/MotiTouch.app
SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning | grep -oE '"(MotiTouch Dev|Developer ID Application:[^"]+|Apple Development:[^"]+)"' | head -n 1 | tr -d '"')

help: ## 显示可用命令帮助
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

generate: ## 使用 XcodeGen 重新生成 MotiTouch.xcodeproj
	xcodegen generate

build: generate ## 编译 Debug 版本
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) build

release: generate ## 编译 Release 极简版本
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) build

release-local: ## 本地打包多架构 Universal DMG/ZIP（不推送 GitHub 与 Tap）
	VERSION=$(or $(VERSION),v0.1.0) bash ./scripts/release.sh --build-only

publish: ## 发布 GitHub Release 并同步 Homebrew Tap（默认 VERSION=v0.1.0）
	VERSION=$(or $(VERSION),v0.1.0) bash ./scripts/release.sh

test: generate ## 运行纯逻辑核心单元测试（零硬件与弹窗依赖）
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) test

coverage: generate ## 运行全量单元测试并生成 xccov 覆盖率报告
	rm -rf $(DERIVED_DATA)/coverage.xcresult
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -enableCodeCoverage YES -resultBundlePath $(DERIVED_DATA)/coverage.xcresult test
	xcrun xccov view --report --only-targets $(DERIVED_DATA)/coverage.xcresult
	xcrun xccov view --report --files-for-target MotiTouchCoreTests.xctest $(DERIVED_DATA)/coverage.xcresult

sign: build ## 使用固定本地自签名证书重签 Debug App（保留辅助功能授权）
	@if security find-identity -v -p codesigning | grep -q "$(SIGN_IDENTITY)"; then \
		codesign --force --deep --sign "$(SIGN_IDENTITY)" "$(APP_PATH)"; \
		echo "已使用证书 [$(SIGN_IDENTITY)] 重签: $(APP_PATH)"; \
	else \
		echo "未找到证书 [$(SIGN_IDENTITY)]，保留 Ad-Hoc 签名。"; \
	fi

install: release ## 编译 Release 并安装到 /Applications/MotiTouch.app（若存在证书则自动重签）
	@rm -rf "$(INSTALL_PATH)"
	@cp -R "$(RELEASE_APP_PATH)" "$(INSTALL_PATH)"
	@if security find-identity -v -p codesigning | grep -q "$(SIGN_IDENTITY)"; then \
		codesign --force --deep --sign "$(SIGN_IDENTITY)" "$(INSTALL_PATH)"; \
		echo "已签名并安装到 $(INSTALL_PATH)"; \
	else \
		echo "已安装到 $(INSTALL_PATH)（Ad-Hoc 签名，建议在钥匙串创建 '$(SIGN_IDENTITY)' 证书以保持辅助功能权限）"; \
	fi

run: sign ## 编译重签并启动 Debug App
	open "$(APP_PATH)"

clean: ## 清理构建产物与派生数据
	rm -rf $(DERIVED_DATA) build dist $(PROJECT)
