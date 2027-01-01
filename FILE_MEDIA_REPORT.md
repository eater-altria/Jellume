# Jellume 文件媒体源开发与验收记录

本次变更在本地开发分支 `feat/webdav-smb-tmdb`，基线为 `2e6b0eb`，阶段性提交为 `a5cbe27`。应用版本从 `1.36.0+177` 升为 `1.37.0+178`。本记录中的测试使用专用设备环境、合成视频和独立共享，无需访问用户 NAS。数字只描述本次测试环境。

## 使用范围

点击「服务器 → +」先选 Jellyfin、Emby、WebDAV 或 SMB。前两者继续使用媒体服务器登录流程。新增的两种来源各有专属表单。连接测试实际列出目标目录。可从服务器菜单编辑、重命名、重新连接、测试和移除来源。变更位置或账号需确认替换，原连接的本地记录和图片缓存会被清理。客户端没有删除远端文件的接口。

文件源默认进入「文件」。手机使用两列纵向网格，大屏按宽度排布。目录支持名称排序、刷新、面包屑、返回定位、重试、遥控焦点、长按和「…」菜单。非视频文件可展开查看。直接播放不需要 TMDB。可将目录设为媒体库根目录并单独发起刮削，根目录不会启动定期轮询。已经匹配的媒体在「媒体库」中按电影、剧、季和集浏览，支持搜索、筛选、收藏、继续观看、历史、下一集和版本切换。直接播放的文件先拥有本地观看记录，匹配成功后可以收藏。

本次直装包预置了 TMDB 应用只读访问。可选的个人 [API Read Access Token](https://developer.themoviedb.org/docs/authentication-application) 在「设置 → 通用 → 文件服务器 → TMDB 设置」中填写。应用先在线验证再存入安全存储，清除个人令牌即恢复应用访问。未预置的版本仍可填写个人令牌。使用官方标识及[署名要求](https://developer.themoviedb.org/docs/faq)，发行者还需根据自己的用途核对授权。This product uses the TMDB API but is not endorsed or certified by TMDB.

选择「刮削此文件夹」，可指定自动、电影或电视剧，语言默认跟随应用，提供简中、繁中、英语和日语。默认只处理未匹配文件，另可按指纹增量更新或重新处理所有未锁定文件。可关闭递归、海报和背景图预取。待确认结果支持重搜、年份、类型、候选选择、指定 TMDB ID、修正季集、解除关联、锁定和解锁。自动刮削不会覆盖手动锁定。

## 实现和模块关系

应用沿用 Flutter、Dart、AppState 与 ChangeNotifier、AppScope、Navigator、现有玻璃组件和 TV 焦点组件。仓库的可运行目标覆盖 Android 手机、平板与电视，以及 iOS、iPadOS 和 tvOS。基线中没有独立的 Quick Connect 流程，本次保留已有的登录、账号重连和电视配对流程。没有可构建的 macOS、Windows 或 Linux 应用目标。桌面参考工程不参与本次构建。

| 层 | 主要文件 | 作用 |
| --- | --- | --- |
| 账号与入口 | [models.dart](lib/core/models.dart)、[state_files.dart](lib/core/state_files.dart)、[servers.dart](lib/ui/servers.dart)、[mobile_shell.dart](lib/ui/mobile_shell.dart) | 按能力区分远端媒体库、本地媒体库、文件、共享和服务端编码。文件账号在平台安全存储中单独序列化。切源不销毁正在执行的任务。 |
| 文件访问 | [file_source.dart](lib/core/files/file_source.dart)、[webdav_provider.dart](lib/core/files/webdav_provider.dart)、[smb_provider.dart](lib/core/files/smb_provider.dart) | 统一连接、认证、测试、目录、属性、流、随机读和撤销。应用只向协议实现传递已校验的相对路径。 |
| 识别与任务 | [media_parser.dart](lib/core/files/media_parser.dart)、[tmdb_client.dart](lib/core/files/tmdb_client.dart)、[file_media_service.dart](lib/core/files/file_media_service.dart)、[scrape_runner.dart](lib/core/files/scrape_runner.dart)、[scrape_engine.dart](lib/core/files/scrape_engine.dart) | AppState 持有调度器。解析、请求、预取和写库独立于页面。每项都受取消作用域和来源身份约束。 |
| 持久化与媒体投影 | [file_database.dart](lib/core/files/file_database.dart)、[scrape_store.dart](lib/core/files/scrape_store.dart)、[file_catalog.dart](lib/core/files/file_catalog.dart)、[file_library_api.dart](lib/core/files/file_library_api.dart) | 复用现有媒体查询、详情、历史、队列和播放接口。文件源的通用媒体服务器请求及鉴权头被禁用。 |
| 浏览与任务界面 | [file_browser.dart](lib/ui/files/file_browser.dart)、[scrape_pages.dart](lib/ui/files/scrape_pages.dart)、[scrape_tasks.dart](lib/ui/files/scrape_tasks.dart)、[tmdb_editor.dart](lib/ui/files/tmdb_editor.dart)、[scrape_overlay.dart](lib/ui/files/scrape_overlay.dart)、[file_messages.dart](lib/l10n/file_messages.dart) | 两种协议共用界面，电视有遥控操作和任务入口。播放、弹窗及输入时进度浮层避让。 |
| 播放 | [file_playback.dart](lib/player/file_playback.dart)、[file_range.dart](lib/player/file_range.dart)、[file_tracks.dart](lib/player/file_tracks.dart)、[hevc_parameters.dart](lib/player/hevc_parameters.dart)、[session.dart](lib/player/session.dart) | 本地范围读取适配现有中继、轨道探测和播放会话。保留原有远端媒体服务器、STRM 与平台解码分支。 |
| 平台 | [scrape_notifications.dart](lib/core/files/scrape_notifications.dart)、[ScrapeService.kt](android/app/src/main/kotlin/app/altriayu/jellume/ScrapeService.kt)、[AppDelegate.swift](ios/Runner/AppDelegate.swift)、[tvOS 构建检查](tool/verify_tvos_smb.sh) | 前台服务、有限后台时间、授权处理、通知跳转和原生库检查。 |

### 依赖

| 组件 | 用途、许可和边界 |
| --- | --- |
| [dart_smb2 0.8.2](https://pub.dev/packages/dart_smb2/versions/0.8.2) | BSD-3-Clause。通过原生库提供 SMB2/3、共享枚举、异步连接池和按偏移读取。Android、iOS 和 tvOS 都需要对应 ABI 的原生资源。 |
| [libsmb2-r28](https://github.com/ales-drnz/dart_smb2/releases/tag/libsmb2-r28) 和 OpenSSL libcrypto | 动态库中的 libsmb2 使用 LGPL-2.1-or-later，所含 libcrypto 使用 Apache-2.0。已登记[许可证和声明](assets/third_party/)并注明[对应构建源码](https://github.com/ales-drnz/libsmb2-scripts/tree/e12634dae4a5079aefd6579c36e9ba0603aafb07)。分发前仍需核对目标渠道的源码提供、重新链接和签名要求。 |
| [sqflite 2.4.8](https://pub.dev/packages/sqflite/versions/2.4.8)、[sqflite_tvos 0.0.3](https://pub.dev/packages/sqflite_tvos/versions/0.0.3) | BSD-2-Clause。手机和 Android TV 使用前者及其平台实现，Apple TV 使用后者接入系统 SQLite。 |
| sqflite_common_ffi 2.3.7+1 与 sqlite3 2.9.4 | 主机测试依赖，分别使用 BSD-2-Clause 和 MIT，执行真实事务与迁移。 |
| code_assets 和 hooks 2.2.0 | Dart 构建钩子，BSD-3-Clause。同步更新对应锁文件以及相关间接依赖，给 SMB 原生资源选择正确的平台切片。 |

WebDAV 复用 Dart HTTP、XML 事件解析和项目网络策略。TMDB 使用已有 HTTP 客户端和图片缓存。没有引入新的服务器、托管刮削代理或转码服务。测试容器、FFmpeg、uv 和 Playwright 不随客户端分发。

## 协议、播放和数据边界

* WebDAV 支持 HTTP 与 HTTPS、自定义端口、反代前缀、根目录、匿名、Basic 和常用 Digest 认证。保留证书校验，明文文件源需确认。对分段编码、同源跳转、跨源临时下载地址、验证器、HEAD、206 和 Content-Range 分别处理。跨源请求不带原认证信息。目录正文限 16 MiB 和 50,000 个响应，拒绝 DTD、实体声明和越界路径，大文档交给可取消的 isolate。
* SMB 支持主机、IPv4/IPv6、端口、域、访客、手填或枚举共享、签名和 SMB3 加密。三条工作连接中保留一个交互工作线程，空闲两分钟回收连接池。依赖提供会话重连和偏移读取，读取块 512 KiB，预读受限。没有启用 SMB1 或 Kerberos。工作站或 NAS 的真实权限和链接解析以服务器为准，建议使用独立只读账号并限制共享边界。
* 播放器只收到临时回环地址。中继从 WebDAV 范围请求或 SMB 偏移流获取原始字节，保留背压、取消与并发拖动。不会预下载整部影片或在服务器端转码。WebDAV 忽略 Range 时最多顺序跳过 1 MiB，更远的位置明确报错。文件源不向外部播放器、DLNA 或 Trakt 发送文件路径。未匹配文件的自定义弹幕搜索需明确确认关键词。
* MKV 和 MP4 只探测有限的容器头与索引。HEVC 色彩信息结合 SPS、VUI 和封装标签判定。设备仍按原有 mpv、MediaCodec、Media3 或 AVPlayer 协商，必要时可使用项目现有的本地重封装、音频处理和 Profile 7 兼容能力。这里的原画指保留原始视频链路，具体硬解、HDR 输出、音频解码与直通取决于设备。
* 同目录外挂字幕遵循原有匹配规则和语言偏好，支持 SRT、VTT、ASS、SSA 等文本文件。独立文本 SUB 可交给 mpv，成对的 VobSub IDX/SUB 会被过滤。合并多集的一个文件可关联多个剧集，自动连播跳过已播放的同一物理文件。没有章节点时不能精确定位合并集的单集起点。

### 存储和任务

* `jellume-files.db` 是单独的 SQLite 数据库。旧 Jellyfin 和 Emby 账号、偏好和同步密文格式不变。文件账号、凭据和个人 TMDB 令牌保存在安全存储，排除在云备份、电视配对和普通 SQLite 表之外。本地数据库包含文件路径、标题、观看状态和查询结果，应按私人媒体数据处理。iOS 将索引目录排除在备份外，tvOS 缓存可能被系统回收。
* `file_roots` 记录用户选择的根目录。`fc_file` 按服务器及相对路径保存大小、时间、远端标识、ETag、可用性、指纹、锁和版本。`fc_item` 保存元数据与用户状态，`fc_link` 保留多版本和多集映射，`fc_facet` 支持筛选，`fc_playback` 以会话去重。重新识别时保留手动锁和用户观看记录。
* `scrape_task`、`scrape_directory`、`scrape_video` 保存配置、阶段、时间、错误、目录队列、视频检查点和分类结果。计数触发器与文件关联处于同一个事务，目录错误单列。扫描不完整时不会批量标记缺失。按来源保留最近 50 个终态任务及约 10 万条视频快照，最近一次超大任务可单独超出该上限。取消、结束和重启都会清理旧记录，可恢复及手动暂停的任务受保护。
* 新建库直接达到版本 2。版本 1 在事务中补目录标识，并按旧表列补回播放版本、指纹、会话、实测时长和任务索引。拒绝破坏性降级。没有用完整视频哈希做增量判断。
* 调度器一次运行一个任务，按目录取数，每批最多写入 96 条，按 48 个文件分批交给解析 isolate，同时识别最多 3 个视频。播放期间降至 1 个并在批间延时 320 ms，暂停预取。每次仅保留一个扫描目录，隐藏的浏览路由共享 8,192 条缓存预算。SMB 列表超过 512 项后每批最多向后台解析器传递 2,048 项。单目录超过 100,000 项时报错，底层仍需先返回该目录，无法保证超大单目录的原生内存峰值。扫描最多深入 128 层，递归队列上限为 100,000 个目录。
* TMDB 对标题、原名、别名、年份、类型和季集综合评分，明确 ID 优先。低置信度和相近候选留给用户。复用相同请求及剧、季详情，缺失字段按语言回退。元数据缓存上限为 256 个响应、8 MiB，过期时间为 30 分钟。响应 [429](https://developer.themoviedb.org/docs/rate-limiting) 时处理 Retry-After，超过重试预算保留任务供继续。图片复用应用缓存，默认 512 MiB、10,000 项、单图 20 MiB，按访问时间和容量清理。

### 后台任务与通知

扫描总量未知，显示不定进度和已发现数量。识别阶段按物理视频计数，已处理数等于成功、失败、跳过和待确认之和。状态变化立即刷新，同阶段的系统进度按内容去重，每秒最多更新一次。终态停止持续通知，成功和失败即使为零也会显示。完成事件按任务与本次运行标识去重。权限、数据库与通知中心分属不同系统，进程若在提交完成状态和投递通知之间退出，以任务中心的数据库记录为准。

| 平台 | 执行与入口 | 本机证据及限制 |
| --- | --- | --- |
| Android、Android TV | 目标 SDK 36。以 `dataSync` 前台服务运行，用固定进度通知 ID、通知渠道、静默更新和 ongoing 标志。结果可移除，点击进入对应任务。 | API 35 扫描、进度、后台、点击跳转、暂停、继续、强停及重启已验证。暂停时 102 项，强停时 159 项，重启后从 159 继续至 400 成功、0 失败。已处理 API 36 划掉进度通知后重复出现的问题。[Android 13 通知权限](https://developer.android.com/develop/ui/views/notifications/notification-permission)、[Android 14 可移除性](https://developer.android.com/about/versions/14/behavior-changes-all)和 [Android 15 后台配额](https://developer.android.com/develop/background-work/services/fgs/timeout)限制系统展示和执行。各厂商电视的通知面板表现可能不同。 |
| iOS、iPadOS | UIKit [有限后台时间](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)，到期保存检查点并停止工作。应用内可持续查看，授权后通过本地通知报告真实完成结果。 | iPhone 模拟器中第 36 项后切后台，到期停在 162。重新进入后继续，第 189 项强制结束，重启恢复至 400 成功、0 失败。收到一次完成通知，点击进入对应任务。未启用 Live Activities，未假定系统会无限运行。 |
| tvOS | 遥控器从主标签按上键进入任务中心。应用内显示进度与完成提醒，挂起后恢复。 | 没有常驻系统通知。系统回收缓存时可能需要重新索引。 |
| 桌面 | 本仓库没有桌面构建目标。 | 未交付桌面系统通知或桌面可执行程序。 |

## Swarm 协作和独立审查

通过 Lody 使用 12 个独立 Codex Astra 子会话。先由 10 个会话并行只读审计，再统一账号、文件、元数据、目录、播放与任务契约并分配文件所有权。之后增加命名解析与测试服务两个会话。主会话负责公共模型、任务引擎、跨模块接入、依赖、冲突处理、凭据配置、原生设备、构建和最终验证。Flutter 平台构建与设备测试串行执行。

| 会话 | 实现与复核职责 |
| --- | --- |
| accounts | 账号、类型选择及专属表单，四协议共存验证。独立检查后台服务和 Apple 模拟器故障栈。 |
| provider | 本地媒体库适配、搜索与详情、版本选择、中继基准和高级格式测试。独立检查播放链路。 |
| browser | 文件浏览、目录预算、手机和原生集成测试。独立检查账号表单、任务页及遥控交互。 |
| television | 任务配置、纠错、进度、电视焦点、弹幕关键词确认、令牌覆盖界面。独立检查浏览、详情和检索。 |
| playback | 本地中继、播放会话、选轨、字幕和色彩探测。独立检查媒体识别。 |
| database | 媒体目录、索引、事务、播放历史及批量写入。独立检查调度、重试与中断。 |
| background | 原生服务、通知和生命周期。独立检查凭据、备份、任务性能及目录内存。 |
| webdav | WebDAV、目录解析、重定向与分段读取。独立检查 SMB 并补充断线集成测试。 |
| smb | SMB 会话、共享、随机读与取消。独立检查 WebDAV 及 Android TV 输出诊断。 |
| metadata | TMDB 请求、语言回退、纠错与图片缓存。独立检查目录数据和观看进度。 |
| parser | 命名解析、匹配与规模基准。独立检查元数据请求和隐私边界。 |
| fixtures | 只读 WebDAV、Samba、合成样片、压力环境和发布步骤的密钥传递。独立检查发布配置和隐私说明。 |

首轮 9 份审查记录 46 项，集成后 3 份记录 13 项，性能和隐私复核又记录 8 项，最后 3 份记录 6 项。去除重复的根目录裁剪、旧通知清理和合并集连播 3 项后，按审查记录统计共 70 项。已处理 69 项，SMB 单目录峰值一项已限制应用层并发和复制规模，仍受原生枚举接口限制。另有两份针对模拟器渲染故障的分析，不重复计数。主要修复如下。

* 身份、通知和隐私。凭据读失败时保留旧数据，撤销后禁止旧连接重新认证，删除来源时清理结果通知和本地索引。修复混合账号下电视编辑器、Trakt 开关、旧请求、授权未决丢通知和启动时生命周期判断。未经确认不再用未匹配文件名自动请求自定义弹幕 API。
* 目录和协议。修复同名子目录裁剪、同源跳转鉴权、临时地址 ETag 混用、错误多状态响应、无 Range 时长距离丢弃、SMB 微秒时间戳和 4 GiB 偏移覆盖。限制大目录并行度，使用可转移的 XML 字节缓冲，释放隐藏网格。单个 SMB 目录原生枚举峰值仍有局限。
* 队列和目录数据。修复快速暂停继续、半批中断后目录变化、旧任务重试覆盖修正、写失败重启、同层任务冲突和历史清理。批量读取文件版本，合并同一批中对剧和季的重复写入，减少进度游标写库和非媒体批次的空查询。
* 识别和展示。合并别名候选后评分，保留多集区间和特别篇，识别跨季歧义，核对后续季年份。修复限流引发批量失败、损坏响应缓存、图片下载取消、搜索末页、焦点恢复、错误消息翻译、详情默认版本、搜索刷新、目录计数和 Top Shelf 接入。
* 播放。修复先播放后刮削导致的进度丢失、实测时长覆盖、会话重复计次、合并多集文件重播、失效记录干扰下一集、MP4 音轨语言和字幕选择。连续跳转的预期取消不会再变为未捕获异常。Android TV 文件源先释放 mpv 输出再交还纹理，防止旧播放器访问已经销毁的表面。

最后一轮由 WebDAV、元数据和命名解析负责人独立检查 SMB、目录和播放器。SMB 未新增问题。另六项均已修复并通过定向回归。

1. 正常结束时，在同一事务中重新读取结果计数并决定任务状态。最后一批完成后立即纠错或解除匹配，通知仍与结果相符。
2. 迁移直播放历史时，只有收藏信息的集仍可继承合并文件的播放记录，已有观看状态优先。
3. 恢复部分目录时，归还清理的队列名额。以 99,996 行检查点重放首批，最终完整登记 100,000 行。
4. MP4 的 `moov` 大于 2 MiB 时，跳过大采样表，按需提取轨道配置。最多再读 8 次、合计 512 KiB。遇到损坏结构或超过预算时保留常规播放回退。
5. HEVC 码率和 CPB 大小允许合法的长编码，保留截断和循环上限检查。
6. 读取 MP4 `tkhd` v0 和 v1 旋转矩阵，避免把旋转的竖屏视频送入只适用于未旋转画面的直出链路。

## 验收环境与可复现步骤

使用 Apple M4 开发机、Flutter 3.50.1、Dart 3.14、Android SDK 36、JDK 21、Xcode 和项目锁定的 flutter-tvos。实际文件服务是 WsgiDAV 4.3.3 和 Samba，Compose 只发布本机回环端口。服务使用共享的合成视频和独立测试账号。稳定回归使用符合 API 结构的测试 HTTP 响应，另使用授权的只读令牌联调官方 TMDB API 及图片服务。Jellyfin 和 Emby 的自动化回归使用仓库合成服务器。

### 自行检查完整用户流程

1. 选择一台专用模拟器。按 [中文构建说明](README.zh-CN.md) 安装工具链并启动下方文件服务。Android 先设置端口反向转发。不要把含真实媒体的目录挂进测试容器。
2. 打开「服务器 → +」。逐一检查四个入口的名称和说明。选择某一项后只能看到对应登录流程，编辑已有账号跳过类型选择。
3. WebDAV 填 `http://127.0.0.1:5268/dav/`，SMB 填 `127.0.0.1`、端口 `5445`、共享 `Media`。两套临时服务的账号是 `fixture`，密码是 `fixture-pass`。WebDAV 的明文确认只用于本机合成服务。SMB 先枚举再试手填共享。另用同一主机的 WebDAV 路径 `/public/` 测试匿名浏览，再勾选 SMB 访客并手填共享 `只读访客`。两处应只看到边界测试目录中的内容。
4. 分别测试连接、保存、改名并切换。检查「高级设置」中的超时。用错误密码、错误共享和 `denied` 目录核对不同错误。重试后应能继续浏览。
5. 两个来源都从「文件」进入。在手机上检查两列和纵向滚动。进入「剧集 → Example → Season 01」然后返回。检查原位置及焦点，试名称排序、刷新、空目录及展开其他文件。
6. 打开「影片 中文 → Film.2024.mp4」。选择同目录中文字幕、切换内嵌字幕，连续拖动进度条，退出后重开核对续播。检查同一文件在另一来源没有继承进度。
7. 在设置中核对使用的是应用或个人 TMDB 只读令牌。长按包含测试媒体的文件夹，选择刮削，核对语言、类型、递归和海报设置。没有令牌时可用下方离线用例验证流程。若要联调真实 TMDB，请只选择测试服务中的 `tmdb` 文件夹。里面的四个文件只包含测试图案和测试音。
8. 执行时切换标签和服务器并播放另一部视频。检查任务入口、暂停、继续，以及取消确认。Android 允许通知后检查扫描阶段无虚假百分比、识别阶段更新同一通知和点击跳转。电视从主标签按上键进入任务中心。
9. 对专用设备执行后台、断网和强制退出实验，恢复后确认已提交进度保留，失败项可重试。对照完成通知和四类结果，逐项核对成功数加失败数加跳过数加待确认数等于处理数。
10. 从待确认项手动输入 TMDB ID 或编辑片名、年份与季集，选择候选并锁定。重扫后检查手工结果仍在。测试解除匹配与解锁。使用受控测试响应可稳定复现成功和歧义分支。
11. 在「媒体库」查看电影、剧、季和单集。核对搜索、过滤、版本选择、收藏、最近添加和继续观看。打开已匹配视频，检查同一物理文件的历史、下一集与字幕。
12. 再次增量扫描，核对未改变文件跳过。用独立测试库的文件新增、修改、受限目录和离线场景检查缺失标记。可直接运行 `test/file_scrape_service_test.dart`，无需更改 NAS。
13. 选择 `bandwidth/Pattern.2026.mp4` 和 `advanced/UHD.mkv`。分别观察初次播放、与刮削同时播放、连续跳转以及退出重开。HDR 显示和音频直通要在兼容显示器与音响设备上另行核对。
14. 在专用设备上执行 Jellyfin 和 Emby 登录、备份预览、恢复和跨来源切换。文件账号、TMDB 令牌和本地媒体库应留在本机。删除文件来源后再次运行只读服务校验，确认远端文件仍完整。
15. 结束后停止测试容器，撤销测试端口转发。测试用的 Node 服务应从对应终端停止，不要终止其他进程。

### 运行命令

下列平台操作一次运行一项，避免 Flutter 插件注册互相覆盖。混合账号与原有播放器回归还需要 [README 中的 Node 合成服务](README.md#native-integration-tests)，设备通过回环地址访问 5277，tvOS 部分样例使用 5279。

```sh
UHD=1 ADVANCED=1 HIGH_BITRATE=1 STRESS=1 tool/file_media_fixture/run.sh up
UHD=1 ADVANCED=1 HIGH_BITRATE=1 STRESS=1 tool/file_media_fixture/run.sh verify
flutter analyze
flutter test -r expanded --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_TEST_STRESS=true
flutter test -r expanded --dart-define=FILE_BENCH=true test/file_performance_test.dart
flutter test -r expanded --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_TEST_STRESS=true --dart-define=FILE_RELAY_BENCH=true --dart-define=FILE_RELAY_SECONDS=180 test/file_relay_performance_test.dart
python3 -B -m unittest discover -s tool -p 'test_*.py'
ruby tool/test_direct_release.rb
```

将环境变量 `ANDROID_DEVICE`、`IOS_SIM` 和 `TV_SIM` 分别设为专用模拟器标识。`IPAD_SIM` 使用全宽 11 英寸 iPad Pro。iOS 高级格式测试中的 `FILE_TEST_HEADLESS_AUDIO` 仅用于没有可用音频设备的模拟器。在真机上移除此选项。只有生命周期测试使用独立的真实安全存储命名空间，需在未创建媒体库的专用设备上启动。该用例首次运行会添加合成来源并开始任务。之后按 Home、强停、重新启动同一应用，检查中断恢复与完成通知。

```sh
for port in 5268 5445 5277 5279; do
  adb -s "$ANDROID_DEVICE" reverse "tcp:$port" "tcp:$port"
done
python3 tool/run_android_test.py "$ANDROID_DEVICE" --mode debug --target integration_test/file_sources_ui_test.dart --define FILE_TEST_HOST=127.0.0.1
python3 tool/run_android_test.py "$ANDROID_DEVICE" --mode debug --target integration_test/file_mixed_accounts_native_test.dart --define FILE_TEST_HOST=127.0.0.1
python3 tool/run_android_test.py "$ANDROID_DEVICE" --mode debug --target integration_test/file_media_native_test.dart --define FILE_TEST_HOST=127.0.0.1 --define FILE_NATIVE_STRESS=true
python3 tool/run_android_test.py "$ANDROID_DEVICE" --mode debug --target integration_test/file_advanced_native_test.dart --define FILE_TEST_HOST=127.0.0.1 --define FILE_TEST_ADVANCED=true --define FILE_TEST_UHD=true
flutter drive --driver=test_driver/integration_test.dart --target=integration_test/file_media_native_test.dart --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_NATIVE_STRESS=true -d "$IOS_SIM" --no-dds --keep-app-running
flutter drive --driver=test_driver/integration_test.dart --target=integration_test/file_advanced_native_test.dart --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_TEST_ADVANCED=true --dart-define=FILE_TEST_UHD=true --dart-define=FILE_TEST_HEADLESS_AUDIO=true -d "$IOS_SIM" --no-dds --keep-app-running
flutter drive --driver=test_driver/integration_test.dart --target=integration_test/file_sources_ui_test.dart --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_TEST_TABLET=true -d "$IPAD_SIM" --no-dds --keep-app-running
flutter run -d "$IOS_SIM" --target=integration_test/file_lifecycle_app.dart --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_ISOLATED_DEVICE=true
python3 tool/tvos_simulator.py drive --driver=test_driver/integration_test.dart --target=integration_test/file_advanced_native_test.dart --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_TEST_ADVANCED=true --dart-define=FILE_TEST_UHD=true --dart-define=FILE_TEST_PREFER_HARDWARE=true -d "$TV_SIM" --no-dds --keep-app-running
python3 tool/tvos_simulator.py build tvos --simulator --debug
python3 tool/verify_tvos_privacy.py --app build/tvos/Debug-appletvsimulator/Runner.app
FLUTTER_DART_DATA_ASSETS=true flutter-tvos build tvos --release --no-codesign
python3 tool/verify_tvos_privacy.py --app build/tvos/Release-appletvos/Runner.app
flutter build ios --simulator --debug
flutter build ios --release --no-codesign
flutter build apk --release --flavor direct --target-platform android-arm64
python3 tool/verify_android_release.py
for port in 5268 5445 5277 5279; do
  adb -s "$ANDROID_DEVICE" reverse --remove "tcp:$port"
done
tool/file_media_fixture/run.sh down
```

## 原生播放实测

本节来自 [文件源原生集成测试](integration_test/file_media_native_test.dart) 的四次双协议压力运行。客户端在专用模拟器上运行调试构建，通过回环地址或 ADB 反向端口连接同一台开发机的只读服务。Android 手机和 tvOS 的压力数据采集于本次开发中途，后续另跑过播放回归。整组数据适合定位功能和稳定性问题，不能据此预测用户网络、真机续航或正式包的内存使用。

### 起播

每格依次列出 WebDAV、SMB 的毫秒数。计时从打开播放器路由开始，普通路径记录 Flutter 首帧回调，tvOS 记录播放器报告有效视频尺寸、可用播放时钟和非缓冲状态的时刻。测试已经连接目录，首次打开播放器仍需建立播放会话。这些值不包括启动应用、登录和枚举目录，且每格仅代表一次运行。

| 模拟器 | 未匹配 MP4 | 续播 | 刮削后 | 36 Mbps 影片 |
| --- | ---: | ---: | ---: | ---: |
| Android API 36 | 511、274 | 301、246 | 250、311 | 302、267 |
| Android TV API 34 | 347、161 | 174、143 | 152、143 | 159、190 |
| tvOS 27.2 | 963、537 | 648、510 | 510、515 | 657、317 |
| iOS 27.1 | 879、421 | 431、240 | 385、372 | 407、419 |

### 持续播放、并行刮削和反复跳转

每次播放 812,552,198 字节的 1080p H.264 合成影片，约 36 Mbps。先观察 25 秒，再播放 120 秒并同时刮削 400 个带指定 ID 的文件。接着在片中跨位置跳转 30 次，恢复后再观察 6 秒。8 次运行合计 240 次原生跳转。每个任务最终均成功 400 项，失败 0 项。TMDB 响应由本机测试程序生成。

下表中，三段观察时间各为「实际经过秒数 / 播放时钟推进秒数」。缓冲事件和时钟间隔按单独播放、同时刮削、跳转后三段排列。跳转延迟统计从提交请求到播放位置到达目标且恢复非缓冲播放的时间，按最近秩计算分位数。时钟约每 100 ms 采样，最大间隔包含轮询周期。RSS 是整个调试进程的采样峰值。

| 模拟器和协议 | 单独播放 | 同时刮削 | 跳转后 | 缓冲次数 | 并行期间成功 | 跳转 P50 / P95 / 最大值，ms | 时钟最长间隔，ms | RSS，MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Android 36 WebDAV | 25.063 / 25.041 | 120.007 / 120.000 | 6.059 / 6.167 | 0 / 0 / 0 | 348 | 256 / 576 / 587 | 125 / 133 / 140 | 944 |
| Android 36 SMB | 25.112 / 25.125 | 120.077 / 120.084 | 6.009 / 6.084 | 0 / 0 / 0 | 350 | 200 / 385 / 402 | 124 / 128 / 121 | 944 |
| Android TV 34 WebDAV | 25.032 / 25.000 | 120.061 / 120.042 | 6.006 / 6.125 | 0 / 0 / 0 | 349 | 246 / 758 / 760 | 123 / 135 / 136 | 910 |
| Android TV 34 SMB | 25.083 / 25.083 | 120.076 / 120.083 | 6.064 / 6.125 | 0 / 0 / 0 | 352 | 204 / 492 / 499 | 121 / 136 / 121 | 788 |
| tvOS 27.2 WebDAV | 25.049 / 25.100 | 120.014 / 120.002 | 6.049 / 5.957 | 0 / 0 / 0 | 356 | 224 / 476 / 533 | 119 / 129 / 131 | 778 |
| tvOS 27.2 SMB | 25.068 / 25.099 | 120.096 / 120.100 | 6.058 / 5.997 | 0 / 0 / 0 | 357 | 190 / 523 / 528 | 118 / 130 / 225 | 773 |
| iOS 27.1 WebDAV | 25.085 / 25.083 | 120.046 / 120.000 | 6.062 / 6.083 | 0 / 0 / 0 | 357 | 111 / 201 / 339 | 123 / 128 / 117 | 1115 |
| iOS 27.1 SMB | 25.080 / 25.125 | 120.047 / 120.042 | 6.064 / 6.083 | 0 / 0 / 0 | 357 | 99 / 323 / 328 | 120 / 127 / 117 | 1041 |

三个观察段都没有收到缓冲事件。Android 手机上的 WebDAV 在计时前约 1.2 秒的预热期采到一次缓冲。跳转期间的等待包含在跳转延迟内。iOS 及 Android TV 34 的 mpv 计数器在单独和同时播放段都记录到 0 个解码丢帧和 0 个输出丢帧。跳转后的 6 秒中，Android TV 34 的 WebDAV 记录到 1 个输出丢帧。另两端没有采集相同的丢帧计数。测试没有覆盖跨小时播放或互联网波动。

## 目录与索引性能

本机读已连接服务器上的单个 10,000 项目录，从发起列表请求到返回完整记录，最后一次 Samba 为 142.6 ms，WsgiDAV 为 757.2 ms。四次同规模读取中，Samba 为 94.3 至 142.6 ms，WsgiDAV 为 725.3 至 757.2 ms。两边都核对了首尾条目，并成功在偏移 4,294,967,296 字节处读出预期内容。计时不含登录、卡片布局、图片下载或屏幕刷新。

[索引基准](test/file_performance_test.dart) 每次使用新的磁盘 SQLite 数据库和空缓存，运行相同的中文剧集集合。目录传输和 TMDB HTTP 响应使用合成数据，解析器、客户端缓存、匹配、编排和数据库均为项目实现。关闭图片预取，每 50 ms 采样测试进程 RSS。每行所有文件均成功入库，失败、待确认及未预期请求均为 0。写库耗时包含事务等待，已计入扫描和识别时间。

| 结构 | 视频数 | 目录数 | 扫描 ms | 扫描项/秒 | 识别及入库 ms | 识别项/秒 | TMDB 请求数 | 写库 ms | RSS 峰值 MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 单目录 | 100 | 1 | 38.0 | 2,631 | 322.9 | 309.7 | 3 | 152.5 | 169 |
| 剧与季分目录 | 100 | 3 | 18.3 | 5,459 | 248.4 | 402.6 | 3 | 94.9 | 177 |
| 单目录 | 1,000 | 1 | 58.9 | 16,967 | 1,215.6 | 822.6 | 12 | 887.7 | 204 |
| 剧与季分目录 | 1,000 | 12 | 83.4 | 11,993 | 1,085.3 | 921.4 | 12 | 819.7 | 185 |
| 单目录 | 10,000 | 1 | 584.5 | 17,109 | 11,596.2 | 862.4 | 120 | 8,953.7 | 210 |
| 剧与季分目录 | 10,000 | 111 | 866.9 | 11,536 | 11,317.3 | 883.6 | 120 | 8,970.4 | 224 |

10,000 集对应 10 部剧、100 季。请求来自 10 次搜索、10 次剧详情和 100 次季详情。启用批量写入和游标节流前，同一分目录用例的识别及入库实测 13,430.6 ms，扫描 672.6 ms。最后一次识别用时减少约 16%，扫描阶段多用约 194 ms。两次均为单次观测。真实网络、限流、图片和不同影片数量都会改变结果。

## 高级格式和原有功能

[高级格式测试](integration_test/file_advanced_native_test.dart) 先通过真实文件协议探测轨道，再打开播放器，核对来源、DirectPlay、音视频轨道、时钟、暂停、反向和正向跳转。每轮为两种协议各四条样片。测试明确设置了非零的默认码率，文件源仍然使用原文件。4K 样片约 91 MB、10 秒，HEVC 3840 × 2160、10 位、PQ、BT.2020，约 73 Mbps。下表的耗时从路由打开到视频输出就绪，顺序为 WebDAV、SMB。

| 平台 | 4K 输出就绪，ms | 验证内容 |
| --- | ---: | --- |
| Android 手机 API 36 | 769、473 | OpenSL ES，TrueHD 与 AC-3 来回切换，FLAC，内嵌 PGS。两种协议均读到 10 位解码输出和 PQ、BT.2020 标识。 |
| Android TV API 34 | 623、294 | 同样验证音轨、PGS 与 10 位画面。电视使用遥控器路径。 |
| iPhone Duo，iOS 27.1 | 468、408 | mpv 从 TrueHD、AC-3 和 FLAC 输出 48 kHz PCM，PGS 可切换。无声设备仍经过真实解码和滤镜。 |
| Apple TV，tvOS 27.2，软件解码 | 680、464 | 播放器报告软件解码，核对系统截图、音轨、字幕和时钟。 |
| Apple TV，tvOS 27.2，优先硬件 | 677、615 | 播放器实际报告 `videotoolbox-copy`。该输出名称不能证明真机使用了特定硬件单元。 |

Android 手机、Android TV 34 与 iPhone 在约第 7 秒和第 1 秒核对了解码截图变化。tvOS 通过原生视图输出，另用系统截图复核。Dolby 样片含 Profile 8.1 配置、TrueHD、FLAC、SRT、PGS 及 ASS。测试核对轨道、杜比配置和 PGS 选择，另跑了原有平台专用 Dolby 流程。未使用真实 Profile 7 MEL 或 FEL 长片，未验证外接显示器触发 HDR 或 Dolby 模式，也未验证功放直通。

### 设备回归与故障处理

* iOS 上使用合成 Jellyfin 和 Emby 服务分别登录，逐一验证反代前缀、请求头、首页、隐藏页面的取消、缺图回退、收藏、组合筛选和搜索恢复。Duo 的纵向导航使用图标。原回归测试在真机布局中强制修改物理分辨率，引发语义树断言。改用逻辑测试尺寸和明确的安全区，保留 320 像素、大字号、剧集宽度和悬停标题断言。原生流程通过可访问性标签定位侧栏。
* Android 手机和 iPhone 都通过四类账号切换、重启加载、备份隔离、双协议表单、媒体库、字幕与续播测试。iPad Pro 11 英寸模拟器通过双协议完整表单、宽屏网格、刮削、媒体库、跨源隔离和六次播放。iPad 的服务器页签和首页切换器使用相同图标，测试改为限定侧栏。iPadOS 26.2 的系统主屏和应用同时缺少部分中文字形，切换系统语言与地区仍未恢复，不能判定中文视觉验收通过。
* Android 手机原有 STRM、TrueHD、Dolby、WebDAV 备份恢复、默认码率和代理测试通过。iOS 原有 Dolby、TrueHD、STRM、WebDAV 恢复测试通过。Android TV 34 通过 TrueHD、Dolby、代理、电视控件和 STRM 测试。tvOS 通过 AVPlayer、Dolby、本地解码、代理、电视控件和原始文件测试。
* Android TV 用 ADB 发送方向、确认、长按确认和返回按键。Apple TV 用 XCUIRemote 检查任务入口、焦点恢复、四入口、共享表单与键盘进出。均为模拟器按键，未验证实体遥控器。电视自动化还检查了任务更新、菜单与播放时的浮层避让。
* 使用同一组本机只读服务验证 SMB 2、SMB 3.1.1、签名、加密、两者并用、访客、网络断开后继续读取，以及 WebDAV Basic 和匿名读取。验证脚本逐块比对双协议内容，确认登录失败、拒绝写入和 4 GiB 以上范围读取。另用本机回环 HTTP 服务覆盖 Digest、跳转、凭据隔离、认证失效、异常 XML、截断、慢读取和取消。未连接真实 Windows、Unraid 或商业 NAS。
* iPhone 无可用音频设备时原测试的 `aid` 变为 `no`。测试显式选择模拟器无声输出并核实输出名称、解码器、采样率和轨道切换。应用内没有强制静音。Android 36 手机有一次宿主模拟器进程退出，重启后先通过表单再通过 8 次高级格式播放。
* tvOS 模拟器曾在 4K 软件解码上传纹理时触发 MTLSimDriver 崩溃。仅在模拟器中限制 [MoltenVK 公布的扩展](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Configuration_Parameters.md)，并在请求硬件解码时使用 [mpv 的复制输出模式](https://mpv.io/manual/stable/)。两条路径重新运行均通过，设备构建保留原有策略。

## 中继吞吐与随机读取

[中继基准](test/file_relay_performance_test.dart) 复用已连接的提供器，先核对 4 GiB 边界，再通过应用回环 HTTP 中继持续消费稀疏文件，限速 12 MiB/s，约 101 Mbps。另起三路并发请求从真实 MP4 的随机位置取样，逐字节核对。每种协议单独和并行各运行 180 秒，共 720 秒。为优先给手机安装，完成两组 WebDAV 后中断了运行器，之后单独从头运行两组 SMB。每组都有完整的 180 秒结果，未把中断时的半段 SMB 计入统计。

首字节计时包含来源解析和首次小范围请求。P50、P95 和最大值是校验完整个随机区间的时间。停顿统计扣除测试消费者主动限速等待。RSS 每 250 ms 采样。这里测的是数据交付能力，画面和解码稳定性见上面的原生测试。

| 协议与负载 | 实收 MiB/s | 首字节 ms | 随机读取数 | P50 / P95 / 最大值，ms | 最大非限速间隔 ms | ≥100 ms 数据停顿 | RSS 峰值 MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| WebDAV 单独 | 12.000 | 34.0 | 540 | 14.5 / 20.2 / 29.7 | 19.7 | 0 | 310 |
| WebDAV 同时刮削 | 11.999 | 15.8 | 540 | 14.1 / 20.1 / 31.6 | 28.3 | 0 | 283 |
| SMB 单独 | 12.000 | 28.4 | 540 | 15.1 / 19.5 / 28.7 | 12.1 | 0 | 286 |
| SMB 同时刮削 | 11.986 | 9.5 | 540 | 12.4 / 22.0 / 402.0 | 13.2 | 0 | 293 |

持续流共校验 9,056,726,131 字节，2,160 次随机读取另校验 238,878,720 字节。并行场景复用实际目录传输并在测试中展开成 1,000 集，模拟 TMDB 各请求 28 次。观察结束时两组仍在刮削，分别完成 514 和 512 集，均未报告失败。SMB 并行时有一次约 402 ms 的慢请求。因有主动限速，未测出无限速峰值，首次请求差异也不能说明并行刮削可以加速。

## TMDB 与发布凭据

* [构建脚本](tool/build_with_tmdb.py) 从环境或 macOS 钥匙串获取 `TMDB_READ_ACCESS_TOKEN`，以临时私有文件传给 Flutter。Android 发布验证、Direct APK、Play AAB 和未签名 iOS 构建接收 [GitHub Actions Secret](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets)。普通 CI、PR 和签名步骤不传递令牌。没有将 API Key 作为另一套凭据打入应用。
* 在目标仓库中已配置相应 Secret，本机钥匙串已验证。应用使用编译时默认值，个人令牌只在用户设置后写入平台安全存储。没有个人令牌时，应用不会把编译值复制到安全存储。客户端内的应用访问可以被提取。请按[构建说明](CI_RELEASE.md#tmdb)管理权限和轮换。
* TMDB 官方认证接口通过。另以 [真实网络测试](test/file_live_tmdb_test.dart) 经 WsgiDAV 和 Samba 分别索引四个合成视频。片名搜索和明确编号都指向电影 157336，保留两个物理版本。电视剧 1396 正确聚合成一季两集。核对了 IMDb 编号、原标题、简介、演职人员、海报、剧集关联和原文件分段读取。每个来源首次成功 4 项，失败与待确认均为 0，增量重扫各跳过 4 项。
* 要复测真实联网，先启动本报告的测试容器，通过本地凭据管理器提供同名环境变量，再运行下方命令。测试仅向 TMDB 查询固定的公开作品，使用临时数据库和图片缓存。普通测试不需要访问 TMDB。

```sh
flutter test -r expanded --dart-define=FILE_TEST_HOST=127.0.0.1 --dart-define=FILE_LIVE_TMDB=true test/file_live_tmdb_test.dart
```

## 验收结论

### 自动化与构建

| 项目 | 实际结果 |
| --- | --- |
| Flutter 静态分析 | `flutter analyze` 无问题。 |
| Flutter 自动化 | 带本机服务、万文件目录和浏览器支持的最终整套运行通过 1,920 项，失败 0 项。默认跳过的 11 项均已独立启用并通过，包括 6 项索引规模、4 项持续中继和 1 项真实 TMDB 联调。合计 1,931 个不同用例。此前的重复运行、设备流程和额外 WebKit 回归未计入这个数字。 |
| 工具和流程 | 19 项 Python 测试通过。Ruby 发布工作流检查、Shell 语法、法律站点隔离构建均通过。未部署该网站。 |
| 格式 | 对 116 份变更的 Dart 文件运行严格格式检查。其中 5 份仍有格式差异。与基线逐段比对，76 处差异全部已存在，本次新增 0 处。涉及 `glass_pages_native_test.dart`、`catalog.dart`、`localization_test.dart`、`settings_test.dart` 和 `tv_navigation_test.dart`，未对无关代码批量排版。 |
| Android Direct | ARM64、ARMv7 Release APK 均构建、签名验证通过。校验 Dart AOT 和 libdovi Build ID，并比对 SMB 已加载区段。ARM64 的 11 个原生库均达到 16 KiB 对齐，ARMv7 的 SMB 库为 4 KiB。[Android 对齐检查说明](https://developer.android.com/guide/practices/page-sizes)列出了需要重点核验的 64 位架构。 |
| Android Play | 双架构 AAB 构建并按 ABI 验证通过。两份 Dart AOT 均含应用只读访问。未安装 Play 版，未上传商店。 |
| Apple | iOS 与 tvOS 模拟器 Debug、未签名设备 Release 均通过，已核对原生 SMB 库平台和应用默认令牌。tvOS Runner、Top Shelf 及插件隐私清单通过。未签名 iOS IPA 解包校验通过。未提交给商店。 |

桌面主机的自动化通过环回服务及生成目录运行。tvOS 设备版本没有签名。ARMv7、Windows 文件共享、实体电视、路由器休眠及公网弱网条件仍需独立实测。没有拿真实用户账号测试 Jellyfin 或 Emby。构建提示部分插件将来需要迁移到 Swift Package Manager 或内置 Kotlin，当前工具链可完成构建。

### 签名包实测

用同一份签名 ARM64 APK 在专用 API 36 手机模拟器冷启动，Android 报告 1,048 ms。实际点选类型、填写连接、确认明文风险、枚举 SMB 共享并手动测试连接。用应用提供的默认令牌在 WebDAV 选择简体中文、在 SMB 选择英文，两边均显示成功 4 项、失败 0 项。系统完成通知中的分类计数与任务详情一致。实际检查了海报墙、剧集层次、重启后的继续观看、第二个电影版本、动态测试画面和中文字幕。Android TV 34 的方向键、菜单键及返回恢复到原文件夹也已复核。

已通过无线 ADB 将 Direct 版从 `1.36.0+177` 原位更新到 `1.37.0+178`。更新前核对包名、签名及已编译内容，更新后从手机读取版本确认安装成功。未清除数据、改动 Play 版或操作用户媒体。这里仅记录实体手机的安装结果，未将模拟器上的操作算作实体手机测试。安装包、密钥、测试截图和日志均未放入 Git。

### 仍未通过的设备场景

* Android 36 手机模拟器的默认 EGL 路径报告 `EGL_BAD_ATTRIBUTE`。仅在独立测试设备上为应用选择 ANGLE 后图像正常。Android TV 36 在 ANGLE 上仍无法通过 HDR10 画面变化检查。软件回读有颜色变化，原生 GPU 回读及系统截图为黑色，改用其他模拟图形后端还触发过驱动崩溃。用相同 APK 在 Android TV 34 复测，两种协议各四种高级格式全部通过，4K 画面可见并随跳转变化。未把软件回读当成显示成功，没有对实体设备强制修改驱动或降为 8 位。
* iPadOS 26.2 模拟器系统和应用界面均有中文字形缺失。iPhone Duo 模拟器、Android 与电视上的中文路径和相关界面已有独立核对。实体 iPad 的中文显示仍需验证。
* 不保证任意文件服务器、系统通知常驻、所有硬件和编解码组合或无限时长后台执行。发布工作流已在本地检查，尚未推送分支或触发 GitHub Actions 远程打包。

### 协作耗时

从 2027 年 1 月 1 日北京时间 19 时 33 分开始，到次日零时 1 分约 4 小时 28 分，包含保存分支后等待继续开发的间隔。12 个子会话复用于并行审计、实现和独立复核，主会话单独负责集成、设备及发布验收。Lody 返回了执行状态和任务结果，没有提供覆盖全部会话的实际 Token 消耗统计。
