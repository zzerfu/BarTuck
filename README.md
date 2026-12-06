# BarTuck

macOS 菜单栏图标收纳工具。把平时不用的状态栏图标收起来，需要时点菜单栏箭头，用浮窗或内联展开的方式一次看全。

Swift + AppKit 实现，无第三方依赖，支持 macOS 14 及以上（在 macOS 26/27 上验证）。

## 功能

- **两种展开方式**：浮窗栏（箭头下拉一个图标网格）/ 菜单栏内联展开（图标直接回到菜单栏）。
- **锁定式收纳**：被收纳的图标用状态栏占位条覆盖，菜单栏保持干净，前台 App 的菜单仍可正常点击。
- **浮窗栏**：显示已收纳图标的快照，点一下即可激活对应 App，右键透传原始菜单；支持 ⌘ 拖拽把图标移到箭头左侧纳入收纳。
- **菜单栏箭头**：左键开合，右键只有「设置…」「退出 BarTuck」。
- **全局快捷键**：默认 ⌘⇧B。
- **自动收纳**：可设置开启后 N 秒自动收起。
- **主界面**：侧边栏 + 扁平分组列表布局（概览 / 偏好设置 / 系统权限 / 关于）；主窗口关闭后不在程序坞留图标。
- **关于页**：版本信息、GitHub 仓库与问题反馈入口。

## 安装

从 [Releases](https://github.com/zzerfu/BarTuck/releases) 下载最新的 `BarTuck-<version>-universal.dmg`，打开后把 BarTuck 拖进「应用程序」。

首次启动需要授予两项权限：

1. **辅助功能**：读取其他 App 的状态栏图标、模拟点击。
2. **屏幕录制**：抓取被收纳图标的真实像素。

> 当前分发包为 ad-hoc 签名，未做 Apple 公证。首次打开如被 Gatekeeper 拦下，请右键「打开」，或执行
> `xattr -dr com.apple.quarantine "/Applications/BarTuck.app"`。

## 从源码构建

```bash
# 开发运行（编译 + 组装 .app + 启动）
./script/build_and_run.sh

# 打 DMG（当前架构）
./script/build_dmg.sh

# 通用架构（arm64 + x86_64）
UNIVERSAL=1 ./script/build_dmg.sh

# 指定版本号 / 签名证书
APP_VERSION=1.1.0 BUILD_NUMBER=42 \
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./script/build_dmg.sh
```

产物在 `dist/` 下；`script/build_dmg.sh` 会校验图标槽位、签名、挂载回读，并输出 SHA-256。

仅需编译时：

```bash
swift build --disable-sandbox -c release
```

## 目录结构

```
App/        程序入口、应用图标绘制
Models/     数据模型（收纳项、显示模式等）
Services/   菜单栏扫描、图标捕获、状态栏占位、全局快捷键
Stores/     偏好设置持久化
Views/      主窗口与浮窗栏界面
script/     构建脚本、Info.plist 模板、图标生成
Resources/  打包进 App 的资源
```

## 已知限制

- 隐藏图标依赖状态栏占位条；极窄屏或状态栏项目极多时，macOS 可能把放不下的项目回卷到菜单栏左侧，属于系统行为。
- ad-hoc 签名不会随系统更新保留权限，重新签名后可能需要在「系统设置 › 隐私与安全性」里重新授权。
- 与 iBar、Bartender 等同类工具同时运行会互相抢占状态栏空间，建议只保留一个。

## License

未指定许可证，保留所有权利。如需复用请先联系作者。
