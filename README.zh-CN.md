# leon-book

[English](README.md) | [简体中文](README.zh-CN.md)

一款用于写作、记录灵感和整理个人内容的原生 macOS 工作台。将文章、本地微博、问答、待办、图片、音视频、画板与聊天集中在同一个工作空间，并按自己的习惯布置首页。

应用基于 **SwiftUI、AppKit、WebKit 和 SQLite** 构建。核心写作与资料管理功能完全支持离线使用，运行时无需 Node.js 服务、外部浏览器或本地 HTTP 服务。所有文章、结构化记录与媒体都保存在你选择的本地数据目录中。

[快速开始](#快速开始) · [手机同步](#手机同步) · [数据与备份](#数据与备份) · [自动化接入](#自动化接入) · [开发说明](#开发说明)

![LeonBook 工作区概览](docs/screenshots/leonbook-dashboard.jpg)

<details>
<summary>更多截图：文章阅读、知识图谱、微博与问答（演示工作区）</summary>

![文章阅读页，包含大纲和双链](docs/screenshots/leonbook-article.jpg)

![文章知识关系图](docs/screenshots/leonbook-graph.jpg)

![本地微博时间线](docs/screenshots/leonbook-moments.jpg)

![问答详情](docs/screenshots/leonbook-qna.jpg)

</details>

**迁移到另一台 Mac** 时先备份工作区。将数据库与媒体一起迁移，再打开一篇带附件的文章，确认正文和附件都能读取。

## 快速开始

构建要求：**macOS 13+**、**Swift 5.10+** 和 macOS SDK。提供相应工具链的 Command Line Tools 即可，无需安装完整 Xcode。

在项目根目录指定数据目录启动：

```bash
LEON_BOOK_WORKDIR="$HOME/Documents/LeonBookData" ./scripts/leonblog open
```

或直接使用上次记住的工作区目录启动：

```bash
./scripts/leonblog open
```

脚本会在应用缺失或过期时先构建，再打开 `macos/dist/leon-book.app`（使用适合本机运行的临时签名）。首次构建使用 Debug，之后沿用已安装版本的构建模式。

未设置 `LEON_BOOK_WORKDIR` 时，应用优先使用上次记住的目录，再回退到仓库默认路径 `/Volumes/T7Shield/myblog`。如果该目录不存在，应用会提示重新选择。每个本地用户拥有独立的工作空间。

## 主要功能

| 功能 | 可以做什么 |
| --- | --- |
| 自定义首页 | 组合文字、图片、音频、视频、文章、待办、统计、最近编辑和 365 天创作活动热力图；拖动模块排序、调整尺寸并保存布局。 |
| 使用统计 | 在首页顶部查看近 7、30、90 或 365 天的创作趋势，按活动类型筛选，查看星期和时段分布。文章概览展示可见文章的累计阅读排行、分类和篇幅分布。 |
| 文章写作 | 编辑 HTML 富文本，使用标题、列表、表格、代码框、高亮框和附件；通过 `/` 快捷插入，保存草稿、比较版本并恢复编辑快照。 |
| 文章资料库 | 使用最多五级目录组织文章，在列表、表格、卡片、看板和日历之间切换，配合分类、标签与类型化属性整理内容。 |
| 搜索与关联 | 使用 SQLite FTS5 搜索文章和微博，通过大纲、反向链接、出链和知识图谱浏览内容，收藏文章、标题与搜索条件。 |
| 画板与无限画布 | 在文章中插入离线 Excalidraw 画板；也可将文章、微博、便签、网页和文件放入无限画布，分组、连线，并导入导出 `.canvas`。 |
| 微博与问答 | 记录包含图片、MP4 视频与 MP3 音频的本地动态，支持单列及 2–4 列瀑布流、沉浸式浏览、评论与回复；围绕问题沉淀 Markdown 长回答。 |
| 图片与相册 | 创建相册，从 Finder 拖入或批量导入图片，多选、搜索与排序，并通过缩放和键盘切换浏览大图。 |
| 影音库 | 独立分组管理视频和音频，添加介绍、搜索内容，使用原生控件播放并记忆播放进度。 |
| 待办 | 设置优先级、截止日期和备注，按未完成、今天、逾期或已完成筛选，也可将待办清单放到首页。 |
| 工作空间与隐私 | 切换本地用户，在不同窗口中独立导航，保存命名的阅读或写作布局；支持标记私密内容，并在主导航栏一键切换隐私模式。 |
| 移动端 | 在 Android 或 iOS 上离线编辑文章、微博和待办，与配对的 Mac 工作区双向同步。 |
| 聊天 | 集成 LeonApp Mac 能力：Agent 与群聊、消息与附件、搜索收藏、分支、上下文、通知、用量，以及将对话归档为文章草稿。 |

> **离线与联网边界**：文章“发布”和微博发布仅作用于本地资料库，不会上传至任何互联网平台。仅当你主动使用 **AI 辅助阅读**、**发送邮件（SMTP）**、**聊天**、**手机同步（局域网）**，或在导出/阅读包含远程网页与远程媒体的内容时才会发起网络请求。

### 写作与快捷操作

在段落开头输入 `/`，可使用 `/h1`、`/code`、`/callout`、`/task`、`/table`、`/whiteboard` 等命令。画板保存为可编辑的场景文件，并在文章中显示预览；双击预览可继续绘制。

停止输入 3 秒后会自动保存恢复快照，版本历史支持比较与恢复。“保存草稿”和“发布”仍是正式保存文章的操作。

| 快捷键 | 操作 |
| --- | --- |
| `⌘O` | 快速查找并打开文章 |
| `⌘P` | 打开命令面板 |
| `⇧⌘F` | 打开全文搜索 |

命令面板支持最近使用和固定命令，可在“设置 → 命令与快捷键”中调整快捷键。搜索支持 `tag:写作`、`status:draft`、`type:article`、`[属性名:值]` 等筛选条件。

### AI 辅助阅读

文章阅读页点击星光按钮或切换阅读面板的“AI 聊天”，问答详情右侧也有 AI 阅读助手。可选择 DeepSeek `deepseek-flash` 或 OpenAI，在“设置 → AI 阅读设置”中保存各自的 API Key；OpenAI 自动加载账号可用的文字模型，通过下拉框选择，也可点击刷新按钮更新列表。密钥按工作空间隔离并保存在本机钥匙串。

点击发送时，会将当前文章正文或问题标题与正文，以及该内容的聊天上下文发送给所选服务。回复逐步显示，可停止、复制和继续提问；聊天记录按文章、问题及工作空间分别保存在 SQLite 中。单条回复或整段聊天可一键转为本地文章评论或问题回答，超过 2000 字评论 / 10000 字回答的限制时会打开编辑窗口。转存会保留已有的手写回答草稿。

### 文章导出与分享

在文章阅读页点击“导出与分享”，或从文章库顶部打开同名入口。文章库入口会带入当前筛选结果，可继续筛选、全选或勾选文章。

- **PDF**：A4 自动分页，保留标题、正文、图片、表格和代码。
- **独立 HTML**：内嵌图片及音视频等媒体，单个文件可以离线阅读；内嵌媒体总量上限为 256 MB，较大的内容请使用文章包。
- **文章包**：ZIP 内包含 HTML、原始本地附件与目录页；解压后打开 `index.html` 即可浏览。

批量 PDF 和 HTML 同样输出 ZIP，每篇文章为独立文件；批量 HTML 和文章包中的已导出文章链接会改写为相对链接。可选择是否包含分类、标签、更新时间和摘要。远程图片及媒体需要在导出时联网下载，网页嵌入转换为来源链接。导出读取已保存内容；找不到附件时提示错误，取消或失败不会覆盖已有导出。完成后可在访达中查看或使用系统分享菜单。

### 发送邮件

在“设置 → 邮件设置”中填写 SMTP 服务器、端口、登录账号、发件邮箱和授权码，支持 TLS（通常为 465）和 STARTTLS（通常为 587），也可设置默认收件人。配置按工作空间隔离，授权码只保存在本机 macOS 钥匙串，不随资料库备份导出。

微博卡片的“更多操作”、待办行的菜单、待办页“发送清单”、文章阅读页的信封按钮，以及问答详情均可打开邮件窗口。“发送清单”包含当前筛选结果；问答包含问题和已保存的回答。发送前可修改收件人、主题、纯文本正文，并选择是否附带本地媒体。多个收件人用逗号或分号分隔；远程媒体以链接发送，编码后的邮件大小上限为 25 MB。

点击“发送邮件”后直接通过配置的 SMTP 服务发送，需要联网，无需打开系统邮件客户端。成功提示表示 SMTP 服务器已接受邮件，最终送达由邮箱服务商处理。若提示发送未确认，请先查看收件箱再重试，以免重复发送。

### 隐私模式与外观

文章、微博和问答均支持设为私密内容。点击主导航栏底部的锁图标可一键切换隐私模式，多窗口实时同步隐藏或显示私密内容，无需重启应用。

切换用户时，当前窗口会在内存中按工作空间保留已隐藏的微博和回答草稿。关闭窗口前请保存重要内容。导出画布时，私密或已失效的文章和微博引用会替换为占位卡片，画布上的手写文字仍会导出。

应用支持浅色与深色主题、自定义阅读排版，以及在“设置”中切换简体中文与英文界面。

## 手机同步

Android 和 iOS 移动版在设备上离线保存文章、微博、待办、草稿及已下载的附件，可与一个配对的 Mac 工作区双向同步，并提供编辑冲突处理选项。移动端支持文章目录、续读、正文插图和附件上传；画板编辑在 Mac 上进行。

安装移动 App 后，在 Mac 的“设置 → 手机同步”中选择同一局域网内的地址并启动服务，再用手机扫描生成的配对码。Mac 同步服务需要 Node.js 22.13 或更高版本，并在 `mobile/` 目录运行 `npm ci` 安装依赖。局域网连接使用未加密的 HTTP，请在可信 Wi-Fi 上使用；退出 Mac 应用会停止服务。

平台要求、构建命令、附件限制、重连和冲突处理见[移动端安装与配对](mobile/README.md)。

## 聊天

打开主导航中的“聊天”，在“设置 → 连接”中填写 LeonApp 服务地址和访问令牌。首次进入聊天页面时客户端才会尝试连接。同一账号的服务器会话、消息、收藏和 Agent 可以同步；LeonBook 使用独立设备身份，不会自动导入独立 LeonApp 中未发送的草稿。

聊天支持 Agent 与群聊、附件、Markdown 与图表、搜索、分支、上下文、通知和用量。通过“新对话”或 `/export` 可将对话归档为当前 LeonBook 资料库用户的文章草稿。完整功能与数据边界见[聊天集成说明](docs/LEON_CHAT_INTEGRATION.md)。

## 数据与备份

应用按以下顺序选择数据根目录：

1. 环境变量 `LEON_BOOK_WORKDIR`。
2. 应用记住的上次选择目录。
3. 仓库当前默认路径 `/Volumes/T7Shield/myblog`。

典型的数据目录结构如下：

```text
data-root/
├── leon-book.sqlite          # 本地用户与当前用户设置
├── users.json                # 兼容性导出
├── active-user.json          # 兼容性导出
└── workspaces/
    └── <user-id>/
        ├── leon-book.sqlite  # 内容索引及结构化记录
        ├── articles/         # HTML 文章及兼容性文件
        ├── drafts/           # 草稿恢复副本
        ├── media/            # 图片、音频、视频与画板素材
        ├── canvases/         # 已保存的 .canvas 文档
        ├── moments/          # 微博导出及时间线索引
        ├── activity/         # 创作活动记录
        ├── trash/            # 回收站内容
        └── extensions/       # 可选的声明式扩展包
```

当前文章编辑使用 **HTML 富文本**，正式内容保存为 `.html` 文件。SQLite 保存文章索引，以及评论、版本历史、收藏、待办、首页布局、相册和影音分组等记录。这些结构化记录也是用户数据的一部分，只备份 `articles/` 无法保留完整工作空间。媒体仍以普通本地文件保存。

旧 Markdown 内容保留兼容读取和单向转换路径。Markdown/Obsidian 导入与挂载入口已退出常规设置流程；已有挂载工作区可通过“设置 → 文章格式 → 切回应用内资料库”返回。自动化 API 也可接收 Markdown，并在输入时转换为 HTML。

### 备份

在“设置 → 备份”中选择独立目录。发生数据变化后，默认最多每小时生成一个自动快照，保留 90 天、最多 60 个，并要求至少剩余 10 GB 可用空间。以上策略均可调整，也可手动备份。每个资料库独立计算保留数量。自动清理只处理当前资料库校验通过的快照，并保留至少一个有效恢复点。移动或复制资料库后，原路径的快照与旧版无资料库标识的快照仍可手动恢复，不参与自动清理。损坏的快照也需手动管理。

快照包含数据根目录及其中的用户工作空间。未变化的文件优先使用 APFS 克隆，或复用、复制上一快照中的文件。应用提供快照校验与整个资料库恢复，恢复前会先创建安全快照。备份目录必须位于当前数据目录之外；旧工作区挂载的外部文章目录需单独备份。备份为本地未加密文件，不会自动上传。

## 自动化接入

CLI 通过 JSON 命令和 JSON Lines 接口向外部工具及 AI 助手提供内容操作能力：

```bash
./scripts/leonblog api capabilities
./scripts/leonblog api articles.list --json '{"limit":20}'
./scripts/leonblog api --stdio
```

应用运行时，CLI 连接其本地 Unix Socket；应用关闭时，直接使用同一套存储逻辑。`--root` 指向包含 `workspaces/` 的数据根目录，`--user` 可指定本地用户。首次调用可能需要编译 CLI。

应用还支持 `leonbook://new`、`leonbook://open?slug=example`、`leonbook://search?q=example`、`leonbook://today`，并提供对应的 macOS 快捷指令/App Intents。

方法发现、输入格式、并发规则与 Python 示例见 [AI 自动化接入](docs/AI_AUTOMATION.md)。

## 应用管理命令

以下命令均在项目根目录执行：

| 命令 | 行为 |
| --- | --- |
| `./scripts/leonblog open` | 按需构建并打开应用；`start` 是它的别名 |
| `./scripts/leonblog restart` | 正常退出当前应用，按需构建并重启，默认使用 Debug |
| `./scripts/leonblog restart --release` | 使用优化后的 Release 构建重启 |
| `./scripts/leonblog build` | 构建并打包 Release，不启动应用 |
| `./scripts/leonblog test` | 运行原生测试与检查 |
| `./scripts/leonblog coverage` | 运行单元测试并生成覆盖率报告 |
| `./scripts/leonblog mobile-sync --help` | 查看从终端运行手机同步服务的选项 |
| `./scripts/leonblog help` | 查看命令帮助 |

<details>
<summary>构建引擎、编辑器资源快速更新与缓存路径说明</summary>

- `open`、`start`、`restart`、`build` 均支持 `--debug` 和 `--release`。Debug 在可用时采用 native 构建引擎，缓存与常规 Release 构建分开；自动选择时若该引擎不可用，会回退到工具链默认引擎。可设置 `LEON_BOOK_BUILD_SYSTEM=default` 显式使用工具链默认引擎。
- 仅修改文章编辑器的 `RichArticle*.js`、`RichArticle*.css` 或 `RichArticleEditor.html` 时，`open` / `restart` 会复用现有程序，只更新资源并重新签名，跳过 Swift 编译。内容清单同时检测新增、删除和时间戳未改变的修改；Swift、构建配置或其他资源变化仍正常构建，`build` 始终强制走 Swift 构建。旧应用首次使用新流程需构建一次以建立清单。
- 构建缓存位于 `~/Library/Caches/leon-book/<项目标识>/`，按引擎、测试、覆盖率和性能检查隔离，不再依赖临时目录。可用 `LEON_BOOK_BUILD_CACHE_DIR` 指定缓存父目录。切换到新目录后首次构建需要预热；不会搬运包含绝对路径的旧 Swift 缓存。

</details>

## 开发说明

```text
scripts/leonblog                    # 应用管理与自动化命令入口
macos/Package.swift                # SwiftPM 产品与 target 定义
macos/Sources/LeonBookApp/          # 应用入口与 App Intents
macos/Sources/LeonBook/             # 界面、编辑器、存储及宿主适配
macos/Sources/LeonBookCLI/          # JSON CLI 与 JSON Lines 通信
macos/Sources/LeonChat/             # 集成聊天客户端与内置渲染资源
macos/Sources/LeonBookModuleKit/    # 第一方模块契约
macos/Sources/LeonBook*Module/      # 搜索、图谱、发布、备份、采集和待办
macos/Sources/LeonBookExtensionKit/ # 声明式扩展契约
macos/Whiteboard/                   # Excalidraw 资源构建源码
macos/Tests/                       # 原生、模块与自动化测试
macos/Checks/                      # 应用及存储专项检查
macos/scripts/                     # 构建、测试、覆盖率与性能脚本
mobile/                            # Android/iOS 移动端与局域网同步服务
```

第一方模块可在设置中独立启停。声明式扩展通过版本化的 `extension.json` 提供命令、模板变量、文本/JSON 导入器和围栏渲染器，格式见 [扩展示例](macos/Examples/DeclarativeExtension/extension.json)。

常规 Swift 构建直接使用仓库内的资源，无需 Node.js。移动端及同步服务、重新构建画板资源时需要 Node.js/npm，操作见[移动端安装与配对](mobile/README.md)和[画板开发说明](macos/Whiteboard/README.md)。

进一步阅读：[macOS 开发与使用说明](macos/README.zh-CN.md) · [性能说明](macos/PERFORMANCE.md) · [AI 自动化接入](docs/AI_AUTOMATION.md) · [聊天集成说明](docs/LEON_CHAT_INTEGRATION.md)。
