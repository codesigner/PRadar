# PRadar for macOS

[English](./README.md) · **简体中文**

PRadar 把 **GitHub 和 Gitea 的 PR** 汇总到 macOS 菜单栏。双指从触控板左边缘向右滑，就能看到谁邀请你评审、谁在评论中提到了你，以及哪些 PR 仍将你列为评审人。

**Apple 芯片 · macOS 13 或更高版本 · 内置 Python**

## 一个收件箱，两个队列

| 队列 | 显示内容 | 排序 |
| --- | --- | --- |
| **当前事件** | 个人邀请、团队邀请、再次请求评审和直接 @ 提及 | 最新事件在前 |
| **评审名单** | 你或你的团队仍在评审名单中，且没有待处理事件的开放 PR | 最近更新的 PR 在前 |

只有待处理事件计入菜单栏角标和通知。只要一条 PR 还有待处理事件，它就会暂时从评审名单隐藏。处理完最后一条事件后，如果你或你的团队仍在名单里，这条 PR 就会回到第二队列。

例如，同事先邀请你评审，又在评论里 @ 了你。你批准 PR 后，这两条事件都会自动标为已处理。之后的新提及和重新评审请求仍会进入待处理队列。

- **评审邀请**会跳过草稿、WIP 和你自己创建的 PR。提交评审（包括仅评论的评审）会自动处理此前的邀请。再次请求评审会产生新事件，单纯推送代码不会。
- **直接提及**包括普通评论、评审正文和行内回复中的 @ 提及。你可以手动处理，也可以在下次批准 PR 时自动处理此前的提及。仅提交评论、其他人的批准或打开链接都不会处理你的提及。手动标记已处理或恢复事件只影响本机。
- **评审名单**将同一 PR 的个人和团队分配合并成一条，排除草稿、WIP 和你自己创建的 PR。只有评审名单记录、没有对应邀请事件的 PR 会出现在这里。已评审的 PR 会带有「已评审」标记。

每个平台可连接一个账号。同时登录两个平台时，选择「全部」「GitHub」或「Gitea」可同时筛选两个队列。平台旁的数字是各自的待处理事件数。菜单栏和通知始终汇总两个平台。

## 快速开始

1. 在 [Releases](../../releases/latest) 下载 Apple 芯片版 `.dmg`，双击打开，将 **PRadar** 拖到右侧的「应用程序」文件夹。复制完成后推出磁盘映像，从「应用程序」启动 PRadar。当前版本使用临时签名，尚未经过 Apple 公证，macOS 首次打开时可能会拦截。
2. 登录任一平台。点击右上角的账号按钮可以连接另一个平台或退出登录。
3. 点铃铛开启系统通知。点击 PR 标题可在浏览器打开 PR 或对应的评论。

使用安装包无需额外安装 Homebrew、Xcode、Python、GitHub CLI 或 Gitea CLI。自行编译请参阅[构建与测试](#构建与测试)。

### GitHub.com

选择「使用 GitHub 登录」，将面板显示的设备码复制到打开的 GitHub 页面并确认授权，PRadar 随后自动同步。

默认只查询公开仓库。启用私有仓库时，GitHub 的 `repo` 权限也允许写入，PRadar 仅读取 PR 数据。

### 自托管 Gitea

输入你信任的服务器域名，例如 `git.example.org`，可带端口。仅支持 HTTPS 和根路径部署。切换服务器前请先退出登录。

- 选择「使用 Gitea 登录」或按回车。PRadar 会查找该站点的 OAuth 客户端标识，并打开浏览器供你确认授权。
- 使用个人访问令牌时，展开「高级选项」。建议只授予 `read:user`、`read:organization`、`read:repository` 和 `read:issue`。

令牌保存在 macOS 钥匙串的 **PRadar** 条目中，按服务器区分。退出登录仅清除本机令牌。要撤销服务端访问权限，请在对应平台的账号设置中撤销应用授权或删除个人令牌。

## 使用侧边栏

| 操作 | 方法 |
| --- | --- |
| 展开 | 双指从触控板左边缘向右滑，点击菜单栏待办数，或点击、向右拖动左侧拉手。 |
| 收起 | 向左滑、按 Esc、点击双箭头或点击面板外部。 |
| 调整宽度 | 拖动右边缘，双击恢复默认宽度。 |
| 停止同步 | 选择「退出」。只收起面板时仍会同步。 |
| 登录时启动 | 在系统设置的「登录项」中添加 PRadar。 |

PRadar 会记住面板宽度，并在小屏幕上自动调整。触控板右边缘的系统手势仍可打开 macOS 通知中心。

<details>
<summary>边缘手势如何识别</summary>

一根手指从触控板最左侧 5.5% 内起滑，另一根从最左侧 19% 内起滑，两指一起向右移动超过板宽的 8.5%。从中间起滑不会展开面板。

手势使用 macOS 非公开的 MultitouchSupport 接口。PRadar 在本机内存中判断触控位置，不保存或发送触控轨迹。前台应用也可能收到同一手势。可在面板中关闭手势。如果系统升级导致接口失效，仍可通过菜单栏和拉手展开面板。

</details>

### 通知与同步

PRadar 每 60 秒通过 HTTPS API 查询一次。通知中心显示待办总数和最新三条事件摘要。首次摘要静默发送，后续新待办可以触发提醒。点击摘要打开收件箱，清除通知不会处理待办。

首次同步从开放 PR 开始，后续也会检查最近更新的已关闭 PR 中的提及。对于 Gitea，PRadar 合并评审请求、已评审和提及三类搜索结果，再根据 PR 详情核对评审名单，并读取已追踪 PR 的行内回复。邀请以时间线记录为准。所有搜索都未返回的 PR，以及两轮查询之间已撤销的事件，仍可能遗漏。事件视图的「全部」只显示仍在追踪的事件。

### 界面语言与本地数据

应用启动时跟随 macOS 的首选语言顺序，支持英语、简体中文和繁体中文，其他语言默认使用英语。可在「系统设置 → 通用 → 语言与地区 → 应用程序」单独设置 PRadar 的语言，更改后退出并重新打开应用。切换语言不改变 PR 原文、事件分类和本地处理记录。

退出登录后可切换账号。缓存位于 ~/Library/Application Support/PRadar，处理记录位于 app.pradar.mac 偏好设置，均按站点和账号 ID 区分。共享电脑请使用独立系统用户。网络故障时可能显示上次结果。退出后移除应用即可卸载，保留本地数据。

## 构建与测试

在 Apple 芯片 Mac 上安装 Xcode 命令行工具，运行以下命令。

```sh
./build.sh
./test-package.sh
./test-drawer.sh
swiftc Swipe.swift TestSwipe.swift -o build/test-swipe
build/test-swipe
```

首次构建从 [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) 下载 arm64 CPython 3.13.18，校验固定的 SHA-256 后缓存到 build/。构建不依赖预装的 Python。构建后会生成 `build/PRadar.app` 和带版本号的磁盘映像，例如 `build/PRadar-1.6.0-arm64.dmg`。

可运行 `./package-dmg.sh` 重新打包已构建的应用。脚本用内置解释器和经过校验的 `ds_store`、`mac_alias` 设置 Finder 图标位置和安装背景。这两个工具仅保存在构建缓存中。

`./test-package.sh` 以只读方式挂载 DMG，检查「应用程序」快捷方式，将应用复制到临时目录并卸载映像，再检查签名和动态库依赖，在空白用户目录和无外部命令的 PATH 下用内置解释器执行单元测试并启动同步程序。加上 `--online` 可匿名读取一个 GitHub 公开 PR，验证 HTTPS 和数据解析。抽屉测试会短暂打开独立测试窗口。

### 分发配置

浏览器登录由发行方一次性配置，使用者无需注册应用。

| 设置 | 用途 |
| --- | --- |
| `GITHUB_CLIENT_ID` | 覆盖 PRadar 的 GitHub 公开客户端标识。自建 OAuth 应用需启用 Device Flow。 |
| `GITEA_HOST` 和 `GITEA_CLIENT_ID` | 为指定实例启用浏览器登录。注册支持 PKCE 的公开客户端，回调地址为 `http://127.0.0.1/`。 |
| `SIGNING_IDENTITY` | 指定签名身份。默认为临时签名，更新时可能再次触发钥匙串提示。 |

不要把 Client Secret 打包进应用。其他 Gitea 实例仍可使用个人访问令牌登录。

#### Gitea 浏览器登录

在目标 Gitea 实例上将 PRadar 注册为公开 OAuth 应用，回调地址填写 `http://127.0.0.1/`。要让全新安装的客户端自动发现配置，请在该站点通过 HTTPS 提供 `/.well-known/pradar.json`，将以下示例中的占位符替换为公开 Client ID。这是 PRadar 自定义的约定，需要服务器端配置。

```json
{"client_id":"YOUR_PUBLIC_CLIENT_ID"}
```

该文件应允许匿名访问且不重定向。PRadar 只读取客户端标识，授权地址始终指向输入的站点。用户选择浏览器登录时才查询配置。如果构建或偏好设置中已有对应标识，则直接使用。

如果无法发布此文件，管理员也可在每台 Mac 上配置 `~/Library/Application Support/PRadar/oauth-clients.json`。例如 `{"git.example.org":"YOUR_PUBLIC_CLIENT_ID"}` 仅匹配对应的域名和端口，不会预填服务器。站点返回 404 时，PRadar 会查找本机映射。如果两处都没有配置，仍可从「高级选项」使用令牌登录。两个文件都不要包含密码、令牌或 Client Secret。

### 源码与致谢

Swift 代码负责界面、手势、通知和钥匙串。[feed.py](./feed.py) 负责同步、事件判断和缓存，[service.py](./service.py) 负责登录和 HTTPS 请求，[github_feed.py](./github_feed.py) 负责处理 GitHub 事件。

内置运行时不会安装全局软件包。更新 Python 时，请同步更新校验值，并从对应版本完整归档的 `python/licenses` 目录更新[许可文件](./ThirdParty/Python)。构建脚本会将其复制到 `Contents/Resources/Runtime/licenses`。平台图标来自 [Simple Icons](https://github.com/simple-icons/simple-icons)。
