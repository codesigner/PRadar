# PRadar for macOS

独立的 macOS 菜单栏应用，支持 GitHub.com 和自托管的 Gitea。仅支持运行 macOS 13 或更高版本的 Apple 芯片 Mac。两个平台各支持一个账号，可同时连接。无需 gt 或 gh。

## 界面语言

应用启动时跟随 macOS 的首选语言顺序，支持英语、简体中文和繁体中文，其他语言默认使用英语。可在「系统设置 → 通用 → 语言与地区 → 应用程序」单独设置 PRadar 的语言，更改后退出并重新打开应用。切换语言不改变 PR 原文、事件分类和本地处理记录。

## 安装与使用

1. 确认使用 Apple 芯片的 Mac 和 macOS 13 或更高版本。发行包内置 Python，无需安装 Python、Homebrew 或 Xcode。
2. 解压 PRadar-arm64.zip，把 PRadar.app 拖入「应用程序」并打开。当前构建只有本地签名，未经过 Apple 公证。
3. 在首次打开的账号页登录，之后可通过右上角头像添加另一个平台或退出登录。
   - 先填写你信任的 Gitea 服务器域名，例如 `git.example.org`，可带端口，仅支持 HTTPS 和根路径部署。退出登录后可切换服务器。
   - 服务器已配置 OAuth 时，选择「使用 Gitea 登录」，在浏览器确认授权。如需使用个人访问令牌，展开「高级选项」。未配置 OAuth 的服务器直接显示令牌登录。建议只授予 `read:user`、`read:organization`、`read:repository` 和 `read:issue`。
   - 选择「使用 GitHub 登录」，将面板显示的设备码复制到 GitHub 官方页面，确认授权后面板自动同步。默认只查询公开仓库。勾选私有仓库时 repo 权限也允许写入，应用仅读取数据。
   - 令牌保存在 macOS 钥匙串的 PRadar 条目中，按服务器区分。退出登录仅清除本机令牌，需在平台应用设置撤销服务端授权或删除个人令牌。
4. 点右上角铃铛允许系统通知。开启通知后，系统通知中心展示待办总数和最新三条摘要，点击可打开完整列表。首次摘要静默发送，后续新待办会提醒。清除通知不会处理待办，摘要在列表变化后重新发送。点标题进入 PR 或具体评论。双指从触控板左边缘向右滑展开，左滑收起。仅当一根手指从最左 5.5% 内起滑、另一根在最左 19% 内，并且两指一起向右移动超过板宽的 8.5% 时才会展开。普通横向滚动不会展开。前台应用仍可能收到同一个手势。可在面板中关闭边缘手势。

手势使用 macOS 非公开的 MultitouchSupport 接口，在本机内存中判断默认触控板的落点，不保存或发送触控轨迹。系统升级可能导致接口失效，初始化失败时仅保留手动入口。点击菜单栏待办数也可切换抽屉。左侧拉手支持点击和向右拖动。按 Esc、点双箭头或点击外部可收起。触控板最右边缘的系统手势仍打开 macOS 通知中心。收起后仍会同步，点右下角「退出」停止。需要登录启动可在系统设置的「登录项」中添加应用。

拖动展开后面板的右边缘即可调整宽度，双击右边缘恢复默认宽度。应用会记住宽度，切换到较小的屏幕时自动限制在可用区域内。

## 平台筛选

同时登录两个平台时，选择「全部」「GitHub」或「Gitea」可同时筛选两个队列。平台旁的数字是各自的待处理事件数。菜单栏和通知始终汇总全部平台。退出任一账号后自动恢复全部视图。平台图标来自 [Simple Icons](https://github.com/simple-icons/simple-icons)。

## 两个队列

- **当前事件**为默认队列。明确的个人邀请、团队邀请、再次请求和直接 @ 提及按事件时间倒序显示。只有这里的待处理事件计入菜单栏和通知。可按类型筛选、查看已处理事件并恢复手动处理的条目。
- **评审名单**按 PR 最近更新时间倒序显示。只包含仍将本人或本人所属团队列为 reviewer 的开放非草稿 PR，排除 WIP 和本人创建的 PR。个人与团队合并为一条。仅有名单记录的迁移 PR 不再生成邀请。已评审但仍在名单上的 PR 带有「已评审」标记。
- 同一个 PR 有任何未处理事件时，从评审名单暂时隐藏。最后一条事件处理后，仍在名单中的 PR 自动回到第二队列。合并 Gitea 的 review_requested、reviewed 和 mentioned 搜索，再以 PR 详情中的个人和团队名单为准。时间线无法辨别具体点击动作，应用以 review_request 记录为准。

## 事件和数据

每 60 秒直接通过 HTTPS API 只读查询，最新事件在前。个人和团队邀请分开显示，草稿及 WIP 暂不提醒。提交评审（含 COMMENT）自动处理此前的邀请。再次请求产生新事件，单纯推送代码不提醒。撤销、关闭或离开请求结果的邀请会移除。「全部」只包含仍在追踪的事件。

普通评论、评审正文和行内评论中的直接 @ 提及需手动处理。打开链接不改变状态。手动处理可恢复，不会修改 Gitea。首次从开放 PR 开始，后续也检查同步期间更新的已关闭 PR 的提及。已追踪的 PR 也会检查评审行内回复，即使提及搜索没有返回该 PR。三个搜索都没有返回的 PR 仍可能漏掉，轮询间已撤销的事件可能遗漏。

退出登录后可切换账号。缓存位于 ~/Library/Application Support/PRadar，处理记录位于 app.pradar.mac 偏好设置，均按站点和账号 ID 区分。共享电脑请使用独立系统用户。网络故障时可能显示上次结果。退出后移除应用即可卸载，保留本地数据。

## 开发

浏览器登录由发行方一次性配置，使用者无需注册应用。Gitea 使用公开客户端和 PKCE，回调地址为 `http://127.0.0.1/`。GitHub 需要启用 Device Flow。GitHub 默认使用 PRadar 公开标识，可用 GITHUB_CLIENT_ID 覆盖。Gitea 客户端按实例注册，构建时同时设置 GITEA_HOST 与 GITEA_CLIENT_ID 可为指定实例启用浏览器登录，不要打包 Client Secret。其他实例可使用个人访问令牌登录。可用 SIGNING_IDENTITY 指定自己的签名身份，默认临时签名。更新临时签名的程序可能再次触发钥匙串提示。

在 Apple 芯片 Mac 上安装 Xcode 命令行工具，运行以下命令。

```sh
./build.sh
./test-package.sh
./test-drawer.sh
swiftc Swipe.swift TestSwipe.swift -o build/test-swipe
build/test-swipe
```

首次构建从 [Astral python-build-standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261215) 下载 arm64 CPython 3.13.18，校验固定的 SHA-256 后缓存到 build/。构建不依赖预装的 Python。生成的应用和分发包分别是 `build/PRadar.app` 和 `build/PRadar-arm64.zip`。

`./test-package.sh` 在临时目录中解压成品，检查签名和动态库依赖，在空白用户目录和无外部命令的 PATH 下用内置解释器执行单元测试并启动同步程序。加上 `--online` 可匿名读取一个 GitHub 公开 PR，验证 HTTPS 和数据解析。抽屉测试会短暂打开独立测试窗口。

Swift 代码负责界面、通知、钥匙串和手势。feed.py 负责同步、事件判断及缓存，service.py 负责登录和请求，github_feed.py 处理 GitHub 事件。应用仅使用包内 Runtime，不安装全局软件包。运行时许可文件来自对应版本完整归档的 python/licenses 目录，随应用放在 Contents/Resources/Runtime/licenses。更新运行时版本时同步更新校验值与 ThirdParty/Python 下的声明。
