# DeskDen

常用之物，皆在方寸之间。DeskDen 是一款原生 macOS 应用，把启动器、设备信息、空间清理、日历与提醒、用量与额度和私密资料放进同一个界面。

当前版本为 **0.7.2**。下载 [DMG 安装包](https://updates.uuthings.com/deskden/macos/releases/0.7.2-11/DeskDen-0.7.2-macos-universal.dmg)及[校验文件](https://updates.uuthings.com/deskden/macos/releases/0.7.2-11/SHA256SUMS.txt)；[v0.7.2 Release](https://github.com/uuthings/DeskDen/releases/tag/v0.7.2) 提供同一安装包的备用下载与版本说明。首次安装与旧版升级请先阅读 [安装指南](docs/install.md)。GitHub 的源码压缩包不能直接作为 App 安装。

## 主要功能

- 启动器：应用搜索、键位绑定，以及文件、网页、快捷指令和脚本入口。
- 设备与空间清理：真实硬件读数、普通清理与大文件扫描，可识别 Xcode 模拟器、项目构建产物和各类工具缓存；核对文件用途并确认后处理，保护开发依赖和正式归档。
- 日历与提醒：查看选中日期与未来七天的安排，集中管理长期待办；支持按日期或天数设置期限，并配置周末、节假日和调休的计算方式。系统日历与提醒事项在授权后接入。
- 用量与额度：独立 AI 和服务流量卡片，支持 Codex、Claude、IPRoyal 与搬瓦工；本机 Token 记录归入 AI 分类。网络监控保留实时网速与单独的周期预算。
- 私密空间：独立密码加密、自动锁定、加密备份、文字格式与完整分类管理；正确签名授权的构建可选用 Touch ID。
- 外观与桌面组件：右上角调色盘可从三浅三深六款主题中选择，也可跟随系统。Mini 同步显示所选壁纸，桌面组件沿用对应的明暗材质。
- 统一图标：应用与浏览器连接器使用浅色桌面图标。
- 软件更新：首次使用时可选「仅手动」。默认每 24 小时检查一次，发现新版显示标记，由你决定何时下载。选择「自动下载并安装」后，新版在正常退出时安装。点击「立即重启」可以提前安装。

工作台显示时提供程序坞与应用切换入口；关闭界面后继续后台运行，可从状态栏或快捷键重新打开。顶部导航与内容间距保持一致，内容随窗口空间重排；启动器可独立呼出。

## 要求与构建

App 最低运行系统为 macOS 14；从源码构建需要 **Xcode 27.0（Swift 6.4）或兼容的新版本**。当前正式构建与 CI 固定使用 Xcode 27.0，运行验证环境为 Apple Silicon，其他硬件与较早系统需单独验证。工程使用系统框架、本地 Swift Package，以及固定版本的 Sparkle 2.10.0 更新框架；初次构建需要联网解析依赖。

打开 `DeskDen.xcodeproj`，选择 `DeskDen` scheme 和当前 Mac。命令行与验证说明见 [开发指南](Launcher/README.md)；正式分发遵循 [发布流程](docs/releasing.md)。

## 使用与数据

关闭窗口只收起界面，后台服务继续运行；彻底退出通过 DeskDen 菜单确认。新配置默认使用 `⌥ D` 呼出启动器，`⌥ F` 打开工作台，已有配置保留保存的快捷键。顶部、菜单、程序坞与快捷键进入同一个工作台窗口。

系统日历、提醒事项与通知按功能请求权限。本机提醒无需系统日历授权。无有效来源的项目显示不可用；本机 Token 记录不等同于服务商额度。私密空间没有预设密码或密码找回功能，请妥善保存密码和加密备份。

[安装与升级](docs/install.md) · [使用说明](docs/usage.md) · [软件更新](docs/updating.md) · [公开范围与贡献方式](docs/public-source.md)

[模块化 Mini](docs/mini-dashboard.md)支持配置、拖动和排列小卡片；[多来源用量与额度](docs/provider-usage.md)分别展示服务余额与重置周期。DeskDen IPRoyal Connector 需要手动安装并登录官方控制台，搬瓦工使用实例 API 凭据；不包含预设账号或代理配置。

本仓库由维护者直接维护，不接受 Pull Request；问题反馈使用 Issues。当前自有源码采用 [Apache License 2.0](LICENSE)。v0.7.2 及此前发布的版本保留当时的许可状态。第三方组件、服务标识和历史背景素材的范围见[随包声明](Launcher/Resources/ThirdPartyNotices.txt)。
