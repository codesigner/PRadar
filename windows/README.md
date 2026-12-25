# PRadar for Windows

Windows 10 x64 build 19041 or newer · Windows 11 x64

Run `PRadar-1.2.0-win-x64-Setup.exe` or extract the portable ZIP and run `PRadar.exe` from its folder. Both packages include .NET Desktop and Python. The automatic Gitea registration window uses Microsoft Edge WebView2. If that component is missing, use a client ID, personal token, password or a signed-in CLI account. The installer is unsigned.

## Windows v1.2.0

- 同步读取超时时，分别等待 1 秒和 2 秒重试同一页。重试期间显示进度，成功后恢复原阶段。诊断日志增加 PR 编号、接口类型、分页和请求次数，不保存仓库名称或请求地址。

- Mac 和 Windows 共用「评审清单」标签和同步阶段文案。

- 对照 Mac 的登录流程，授权成功后直接回到队列查看首次同步进度。账号页会临时加宽，退出时恢复原宽。同步报错标明账号和服务器，并显示重试倒计时。
- 已配置账号且未固定时，启动后默认收起。可通过屏幕边缘拉手、托盘或 Alt+R 打开。全局快捷键移到通用设置，注册冲突时会给出提示。
- 同一账号下同一 PR 的评审邀请合并展示，提及单独保留。同步时内容未变的卡片保留预览和滚动位置。自选提醒时间在卡片旁展开。
- 首次同步不批量弹出历史通知。旧通知的操作不会误处理后来收到的新邀请。托盘和侧栏菜单都可以暂停通知、管理通知和全部标为已读。

## 同步与诊断

- 登录和账号管理在侧栏内完成。浏览器授权和自建 Gitea 的应用注册仍会打开浏览器或专用窗口。
- 首次同步依次显示团队、评审邀请、已评审 PR、提及、逐条核对和保存。只有逐条核对时显示已处理数、总数和百分比，计数包含缓存命中和失败的条目。单个账号同步结束后再计算下一次刷新时间。
- 从「设置 → 通用 → 打开诊断日志」查看本机的 `%LOCALAPPDATA%\PRadar\Logs\sync.log`。按同一个 `run` 值关联一轮请求。每条记录包含本地时间、经过毫秒数，并按事件列出调用方式、同步阶段、计数、错误分类、可用的 HTTP 状态码或命令退出码。数值 0 表示没有相应的错误码。每份约 512 KiB，保留当前和上一份。
- 程序只记录指定字段，不写入账号名、服务器地址、仓库名、PR 文本、请求正文、命令行原始输出或登录凭据。日志保存在本机，不会自动上传。

## 使用

运行安装程序即可，也可以解压便携包后启动其中的 `PRadar.exe`。便携版要保留整个文件夹。两种方式共用当前 Windows 用户的设置和账号数据。安装包没有代码签名。

- 第一次启动可使用 GitHub 设备码、Gitea 或已登录的 gh / gt。自建 Gitea 在没有发布 OAuth 配置时会尝试通过 WebView2 辅助注册。如果系统缺少 WebView2，可从「高级选项」填写已有 Client ID 或个人令牌，也可以使用密码登录。
- 用 Alt+R、托盘图标或屏幕边缘的拉手展开。用 Ctrl+, 打开设置，Ctrl+R 刷新。快捷键冲突时可在「设置 → 通用」更换。
- 方向键选择，空格预览，Enter 打开，D 标为已处理，Esc 关闭预览或收起未固定的侧栏。右键卡片可标记未读或静音仓库。时钟按钮可延后提醒。
- 拖动标题到屏幕四边停靠。在左、右侧固定时，应用会请求 Windows 预留桌面工作区，尝试移动需要让位的普通窗口。取消固定或正常退出时恢复未手动调整的窗口。全屏、提权、最小宽度受限的窗口可能仍会重叠。
- 触控板手势依赖设备驱动提供双指接触位置。Windows 可能同时把手势传给前台应用。在设置中可以关闭。
- 点击「… → 退出」停止后台同步。卸载保留账号和本地数据。建议先在账号页退出相应账号。令牌由当前用户的 Windows DPAPI 保护。缓存、通知正文和本地已读状态可能包含私有仓库信息。
- 数据位于 `%LOCALAPPDATA%\PRadar`。安装目录默认为 `%LOCALAPPDATA%\Programs\PRadar`。开机启动由当前用户的启动文件夹中的快捷方式控制。
- 加上 `--demo --zh-Hans` 可预览示例数据，不连接真实账号，不注册快捷键、手势或系统通知，也不会移动其他应用窗口。演示中的外部链接指向示例地址。

## Source layout

`Accounts/` handles sign-in and sync, `Inbox/` owns the queues and PR previews, and `Docking/` handles window placement and gestures. The shell, project file and installer live beside this guide. The [worker](../shared/worker/) and [translations](../shared/Resources/) are shared with macOS.

## Build and verify

Use an interactive Windows x64 session with PowerShell 7 and the .NET 10 SDK. Run from the repository root.

```powershell
./windows/build.ps1
```

The script restores NuGet packages, verifies the SHA-256 hashes of the embedded Python distribution and Inno Setup tools, publishes a self-contained application and runs offline tests. Use `-SkipInstaller` to build only the portable directory. Use `-Dotnet` to specify the SDK executable path. When the SDK is installed privately, set `DOTNET_ROOT` to its directory for the test projects.

| Output | Purpose |
| --- | --- |
| `build/PRadar-1.2.0-win-x64/PRadar.exe` | Portable entry point. Distribute the entire directory. |
| `build/PRadar-1.2.0-win-x64-Setup.exe` | Per-user installer |
| `build/checks-*/` | WPF renders from each smoke test |
| `tests/windows/accounts/` | Fixture worker for the real process, vault and account management code |
| `tests/windows/dock/` | Two-process test of resizing, restoration and preserving manual changes |

The Windows shell starts the shared Python worker through redirected streams. A GitHub release is offered in Settings only if it has a higher three-part version and includes a Windows installer named `PRadar-X.Y.Z-win-x64-Setup.exe`. Updating requires user action.

## 验证边界

自动化测试覆盖离线数据、双进程窗口让位、界面操作和三种语言。真实服务授权、系统通知操作、登录后自动启动、不同缩放比的多显示器、实体触控板和最大化窗口的工作区预留需要在对应环境中实测。macOS 仍使用原有 Swift 界面。
