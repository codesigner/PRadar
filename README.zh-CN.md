<p align="center">
  <img src="./docs/images/pradar.png" width="112" alt="PRadar 猫头鹰，左眼是 Git 分支，右眼是评审对勾">
</p>
<h1 align="center">PRadar for macOS</h1>
<p align="center"><strong>Never miss a review.</strong></p>
<p align="center"><a href="./README.md">English</a> · <strong>简体中文</strong></p>

**不用离开编辑器，就能知道哪些 PR 在等你评审。** PRadar 把 GitHub 和自托管 Gitea 的评审邀请、再次评审请求和 @ 提及放进同一个 Mac 侧边栏。即使收起侧栏，菜单栏猫头鹰旁的数字也会告诉你还有几件待办。

<p align="center"><a href="#双指滑动展开和收起">双指滑动</a> · <a href="#将-pradar-固定在左侧">固定在左侧</a> · <a href="#快速开始">快速开始</a> · <a href="#哪些-pr-需要我处理">待办规则</a> · <a href="#侧边栏操作">侧边栏操作</a> · <a href="#构建与测试">构建与测试</a></p>

## 双指滑动，展开和收起

两根手指从**触控板左边缘向右滑**，展开 PRadar。未固定时，双指向左滑即可收起。

![两根手指从触控板左边缘向右滑，展开 PRadar，再向左滑收起侧栏。](./docs/images/workflow-zh-Hans.gif)

## 将 PRadar 固定在左侧

点击侧栏顶部的**图钉**。图钉变蓝后，切回编辑器时侧栏也会留在左侧。再点一次即可取消固定。

开启**辅助功能**权限后，PRadar 会把其他窗口向右移，必要时自动缩窄。未授权时，侧栏会悬浮在其他窗口上方。

![点击图钉，PRadar 固定在左侧，编辑器向右移动。再次点击图钉，编辑器恢复原位。](./docs/images/pin-zh-Hans.gif)

## 哪些 PR 需要我处理？

昨天你已经批准了一个 PR。今天同事推了修复，在评论里 @ 你，又点了一次请求评审。**这条提及和这次邀请都会出现在「待处理」里。** 如果同事只推了代码，PRadar 不会因此新增待办。

| 去哪里看 | 里面有什么 | 怎么处理 |
| --- | --- | --- |
| **当前事件 → 待处理** | 个人邀请、团队邀请、重新评审请求和 @ 提及，最新事件排在最前面 | 点击标题，直接打开 PR 或跳到对应评论。 |
| **评审名单** | 你或团队仍在评审名单中、当前没有待办的开放 PR，按最近更新时间排序 | 有空时再看。你评审过的 PR 会标记为「已评审」。 |

菜单栏只统计待处理事件。同一 PR 的个人和团队邀请合并为一条待办和一条通知。每条 @ 提及单独计数。标记完成后收到新邀请，PR 会重新进入待处理。最后一条处理完后，如果你仍在评审名单里，这个 PR 就会回到第二个队列。

<details>
<summary>什么时候算已处理？</summary>

- 提交评审（包括仅评论的评审）会处理之前的评审邀请。批准 PR 还会处理之前对你的提及。其他人的批准不会清掉你的提及。
- 打开链接、清除系统通知都不会清掉待办。「标为已处理」和「恢复待办」只改变本机记录。
- 评审邀请和评审名单会排除草稿、WIP 和你自己创建的 PR。个人和团队同时在名单里时，同一个 PR 只列一次。行内回复和评审正文里的 @ 提及也会进入当前事件。

</details>

## 快速开始

**Apple 芯片 · macOS 13 或更高版本**。应用已内置 Python，运行时无需安装 Homebrew、GitHub CLI 或 Gitea CLI。

1. **安装 PRadar。** 从[最新版本](https://github.com/codesigner/PRadar/releases/latest)下载 Apple 芯片版 DMG，或[从源码构建](#构建与测试)。打开磁盘映像，将 PRadar 拖入「应用程序」文件夹，再从那里启动。默认构建采用临时签名，尚未经过 Apple 公证，macOS 可能会拦截首次启动。
2. **连接账号。** GitHub 用户复制设备码，在浏览器中确认授权。Gitea 用户输入 HTTPS 服务器域名，选择浏览器授权或密码登录。点击右上角账号按钮，可再连接另一个平台。
3. **查看第一条待办。** 点击菜单栏猫头鹰，或从触控板左边缘双指右滑。切换「全部」「GitHub」「Gitea」可同时筛选两个队列，菜单栏和通知仍汇总两个平台。

点击**铃铛**开启通知。点击图钉时，如果还没有权限，请选择「打开辅助功能设置」，开启 PRadar。若列表里没有 PRadar，请点「+」从「应用程序」中添加。选择「暂不」也能固定侧栏，其他窗口会保持原位，之后可从侧栏顶部进入设置。

<details>
<summary>登录方式、私有仓库权限和 Gitea 配置</summary>

### 使用命令行工具已登录的账号

首次启动时，选择检测到的 **gh**（GitHub.com）或 **gt**（Gitea）账号即可连接，也可以点「暂不」。两个平台可以同时使用。之后可在「账号」的 GitHub 登录区选择 **gh**，或在 Gitea 登录区选择 **gt**。若未找到账号，请先在终端运行 `gh auth login` 或 `gt auth login`，再重试。

PRadar 通过命令行工具发起只读请求，使用该账号已有的访问权限，包括可访问的私有仓库。PRadar 保存服务器和账号标识，不导入工具的令牌。请保留工具并保持登录。「退出登录」只断开 PRadar，不影响终端。切换身份时，请先断开再选择新账号。

### GitHub.com

选择「使用 GitHub 登录」，将面板显示的设备码复制到打开的 GitHub 页面并确认授权，PRadar 随后自动同步。

默认只查询公开仓库。启用私有仓库时，GitHub 的 `repo` 权限也允许写入，PRadar 仅读取 PR 数据。

### 自托管 Gitea

输入你信任的服务器域名，例如 `git.example.org`，可带端口。仅支持 HTTPS 和根路径部署。切换服务器前请先退出登录。

- 选择「使用 Gitea 登录」。服务器已发布 PRadar 登录配置时，会直接打开浏览器授权。否则，请在临时打开的 Gitea 设置窗口中登录。PRadar 会查找已有的公开应用，找不到时会预填注册表单，等你核对并确认创建。随后在默认浏览器中授权，浏览器可能需要再次登录。
- 选择「密码」，输入 Gitea 用户名或已验证的邮箱及密码。启用两步验证时，请填写六位验证码。邮箱登录需要分别验证查询用户名和创建令牌两次请求，请按提示输入下一枚验证码。此方式无需 Client ID。每次登录都会通过 [Gitea API](https://docs.gitea.com/development/api-usage/#generating-and-listing-api-tokens) 创建一个名为 `PRadar-…` 的只读令牌。应用仅保存令牌用于同步。可在 Gitea 的应用设置中撤销不再使用的令牌。服务器禁用密码认证时，请使用浏览器或个人令牌。
- 使用个人访问令牌时，展开「高级选项」。建议只授予 `read:user`、`read:organization`、`read:repository` 和 `read:issue`。

</details>

## 侧边栏操作

![同一条待办在 368 点完整列表、160 点窄栏和 46 点图标栏中的显示效果](./docs/images/widths-zh-Hans.png)

- **调宽度**。拖动侧栏右边缘，列表最窄可到 160 点。双击右边缘恢复默认宽度 245 点。
- **只留图标**。继续向左拖，看到缩略模式提示时松开。鼠标悬停可临时展开，移开就收起，其他窗口保持原位。点击最下方的图标恢复之前的宽度。
- **没有触控板也能用**。点击菜单栏猫头鹰或屏幕左侧拉手即可打开。未固定时，按 Esc 或点击外部即可收起。收起后仍会同步，选择「退出」才会停止。
- **登录时启动**。在「系统设置」的「登录项」中添加 PRadar。

<details>
<summary>固定后哪些窗口会移动？</summary>

PRadar 会记住宽度和固定状态，重启后仍然生效。获得辅助功能权限后，PRadar 会调整同一屏幕上的普通窗口。手动拖动过的窗口会保留原位，直到取消固定。取消固定或正常退出时，其他未手动调整的窗口会恢复原位。全屏窗口、对话框和有最小尺寸限制的窗口仍可能重叠。如果更新临时签名版本后窗口不再右移，请重新检查 PRadar 的辅助功能权限。

</details>

<details>
<summary>边缘手势如何识别</summary>

一根手指从触控板最左侧 5.5% 内起滑，另一根从最左侧 19% 内起滑，两指一起向右移动超过板宽的 8.5%。从中间起滑不会展开面板。

触控板右边缘仍可用于打开 macOS 通知中心。手势使用 macOS 非公开的 MultitouchSupport 接口。PRadar 在本机内存中判断触控位置，不保存或发送触控轨迹。前台应用也可能收到同一手势。可在面板中关闭手势。如果系统升级导致接口失效，仍可通过菜单栏和拉手展开面板。

</details>

## 通知与隐私

PRadar 每 60 秒同步一次。在 macOS 通知中心展开 PRadar 通知组，可以逐条查看待办，点击即可打开对应的 PR 或评论。首次同步静默发送，之后每个账号每次同步最多响一次。

**通知预览可能包含私有仓库的标题和评论摘录。** 可在「系统设置 → 通知 → PRadar」限制预览。建议保留钥匙串保护，让本地登录凭据保持加密。

<details>
<summary>同步范围和限制</summary>

首次同步从开放 PR 开始，后续也会检查最近更新的已关闭 PR 中的提及。对于 Gitea，PRadar 合并评审请求、已评审和提及三类搜索结果，再根据 PR 详情核对评审名单，并读取已追踪 PR 的行内回复。邀请以时间线记录为准。所有搜索都未返回的 PR，以及两轮查询之间已撤销的事件，仍可能遗漏。事件视图的「全部」只显示仍在追踪的事件。

</details>

<details>
<summary>钥匙串、令牌存储与退出登录</summary>

PRadar 默认使用 AES-256-GCM 加密 GitHub 和 Gitea 的会话，macOS 钥匙串只保存一把随机密钥。迁移完成后，每次启动只读取一次密钥，退出应用时清除内存中的会话和密钥。刷新时无需访问钥匙串。首次升级可能仍需逐个授权读取旧账号，应用校验新文件后才会尝试清理旧凭据。

账号页的「使用 Mac 钥匙串保护凭据」开关同时控制两个账号。关闭时，已解锁的令牌会改为**明文保存**。启动时拒绝授权会导致原会话无法解密，重新登录后可使用本地明文存储。如系统返回通用错误，可重启应用重试或手动关闭保护。

凭据保存在 `~/Library/Application Support/PRadar/Credentials/`。目录权限为 `0700`，文件权限为 `0600`，同一用户下的其他进程仍可能读取明文令牌。退出登录会从当前文件中移除对应账号。无法访问的旧钥匙串条目可能仍然保留。要撤销访问权限，请在服务端撤销应用授权或删除令牌。

</details>

<details>
<summary>界面语言与本地数据</summary>

应用启动时跟随 macOS 的首选语言顺序，支持英语、简体中文和繁体中文，其他语言默认使用英语。可在「系统设置 → 通用 → 语言与地区 → 应用程序」单独设置 PRadar 的语言，更改后退出并重新打开应用。切换语言不改变 PR 原文、事件分类和本地处理记录。

退出登录后可切换账号。缓存位于 ~/Library/Application Support/PRadar，处理记录位于 app.pradar.mac 偏好设置，均按站点和账号 ID 区分。共享电脑请使用独立系统用户。网络故障时可能显示上次结果。退出后移除应用即可卸载，保留本地数据。

</details>

## 构建与测试

在 Apple 芯片 Mac 上安装 Xcode 命令行工具，在仓库根目录运行以下命令。前两条命令会构建应用并打开输出文件夹。双击其中的 PRadar 磁盘映像开始安装。

```sh
./build.sh
open build/

# 可选测试
./test-package.sh
./test-drawer.sh
swiftc Swipe.swift TestSwipe.swift -o build/test-swipe
build/test-swipe
```

首次构建从 [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) 下载 arm64 CPython 3.13.18，校验固定的 SHA-256 后缓存到 build/。构建不依赖预装的 Python。构建后会生成 `build/PRadar.app` 和带版本号的磁盘映像，例如 `build/PRadar-1.0.0-arm64.dmg`。

可运行 `./package-dmg.sh` 重新打包已构建的应用。脚本用内置解释器和经过校验的 `ds_store`、`mac_alias` 设置 Finder 图标位置和安装背景。这两个工具仅保存在构建缓存中。

`./test-package.sh` 以只读方式挂载 DMG，检查「应用程序」快捷方式，将应用复制到临时目录并卸载映像，再检查签名和动态库依赖，在空白用户目录和无外部命令的 PATH 下用内置解释器执行单元测试并启动同步程序。加上 `--online` 可匿名读取一个 GitHub 公开 PR，验证 HTTPS 和数据解析。抽屉测试会短暂打开独立测试窗口。

### 分发配置

GitHub 使用发行方配置的客户端标识，Gitea 的注册方式取决于服务器。

| 设置 | 用途 |
| --- | --- |
| `GITHUB_CLIENT_ID` | 覆盖 PRadar 的 GitHub 公开客户端标识。自建 OAuth 应用需启用 Device Flow。 |
| `SIGNING_IDENTITY` | 指定签名身份。默认为临时签名，更新时可能再次触发钥匙串提示。 |

#### Gitea 浏览器登录

PRadar 只提供一个安装包，无需手动填写 Client ID。首次配置使用独立的临时 WebKit 窗口，不保留登录状态。PRadar 会在指定服务器的标准 Gitea 应用设置页查找名为 **PRadar**、回调地址为 `http://127.0.0.1/` 的公开应用。读取公开 ID 后，授权成功才会按域名和端口记住它。需要重新查找时，选择「高级选项 → 在 Gitea 中查找 PRadar」。

如果服务器限制用户注册应用、定制了应用设置页面，或希望直接跳转授权，管理员可统一注册支持 PKCE 的公开客户端，并通过 HTTPS 在 `/.well-known/pradar.json` 发布下列 JSON。这是 PRadar 的可选约定，文件应允许匿名访问且不重定向。请勿发布 Client Secret。

```json
{"client_id":"YOUR_PUBLIC_CLIENT_ID"}
```

### 源码与致谢

Swift 代码负责界面、手势、通知和钥匙串。[feed.py](./feed.py) 负责同步、事件判断和缓存，[service.py](./service.py) 负责登录和 HTTPS 请求，[github_feed.py](./github_feed.py) 负责处理 GitHub 事件。

内置运行时不会安装全局软件包。更新 Python 时，请同步更新校验值，并从对应版本完整归档的 `python/licenses` 目录更新[许可文件](./ThirdParty/Python)。构建脚本会将其复制到 `Contents/Resources/Runtime/licenses`。平台图标来自 [Simple Icons](https://github.com/simple-icons/simple-icons)。
