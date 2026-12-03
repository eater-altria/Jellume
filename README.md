# Jellume

把私人媒体库带到手机上：连接 Jellyfin / Emby，浏览电影与剧集，继续上次的观看进度，在玻璃风格界面中完成选片与播放。

Jellume 是基于 Flutter 开发的独立移动客户端，面向 iOS 与 Android，使用 media_kit / mpv 提供原生播放能力。项目参考桌面版 `MyJellyfinClient`，将媒体浏览、播放控制、弹幕和加密连接同步适配到触控界面，并提供手机与平板两种导航布局。

本应用需要连接你已有的 Jellyfin / Emby 服务器。媒体内容、账号权限和服务端能力由所连接的服务器提供，应用默认不含媒体资源、演示服务器或预置账号。运行和构建不依赖相邻桌面项目，也不会读取桌面版保存的账号。

**项目仍在持续实现中，尚未完成桌面版全部功能与视觉效果的移动适配。** 已有入口或代码不代表通过完整验收。

## 主要功能

### 服务器连接与切换

- 支持 Jellyfin 与 Emby 登录，保存多个服务器连接并切换使用。
- 提供连接新增、编辑、删除和长按排序，使用独立设备身份。
- 支持带路径前缀的反向代理部署，连接信息保存在本机平台安全存储中。
- Jellyfin / Emby 的客户端名称与设备名称固定为 `SenPlayer`，版本固定为 `6.2.2`，通用设置仅显示标识；旧设备名称设置和同步连接中的旧客户端名称不影响实际请求，独立设备 ID 保持不变。

请求参照桌面项目已验证的 SenPlayer 连接协议：手选协议后先登录，再携带新会话的 `UserId` / `Token` 读取公开元数据；登录 JSON 同时发送 `Username`、`Pw`、`Password`。API 使用 `MediaBrowser` 鉴权和 `SenPlayer/6.2.2` User-Agent，Jellyfin 发送双鉴权头，Emby 默认使用 `X-Emby-Authorization`，登录后附加 `X-Emby-Token`；已验证的旧 `authorizationOnly` 入口继续保留。新 Emby 地址幂等补 `/emby`，保留反向代理前缀及旧连接已验证入口，并支持去除复制地址中的 `/web/...` 路径。元数据读取失败不丢弃有效登录，登录失败或取消不保存连接，密码不持久化。

### 浏览、搜索与收藏

- 首页轮播推荐下方可以直接继续观看，再往下是媒体库、接下来和最新内容。
- 媒体库支持分页浏览、收藏、类型与风格、标签、组合筛选和排序。
- 搜索结果保留服务器排序。电影、剧集和合集用海报网格展示，单集用横向剧照，音乐专辑用方形封面，观看记录按行显示。
- 在详情页点星形按钮可以直接收藏或取消收藏。「更多操作」里有从头播放和标记观看状态。
- 详情页展示电影与剧集介绍、季集、演职人员和类似作品，以及可用媒体版本、轨道与文件信息。

剧集卡片、详情与播放标题按服务器返回的季 / 集号显示，兼容整数和整数字符串；缺失或无效编号时省略对应编号，不再默认显示为第 0 集。服务器明确返回的 0 编号仍保留，不根据观看进度猜测集数。

### 原生视频播放

- 使用 media_kit / mpv 播放，支持从上次位置继续观看，并向服务器回传播放进度。
- 提供横竖屏播放、倍速、音量、音轨与字幕选择、章节跳转和相邻剧集切换。
- 应用通过可取消的 HTTP 请求下载服务器外挂字幕，再把原始字节交给 mpv。同源请求会带上服务器鉴权信息，外部地址不附带账号凭据，并拒绝跨源重定向。缺少 `DeliveryUrl` 时，程序按媒体版本、字幕索引和文本格式拼出下载地址，外挂规则按服务器提供的路径匹配。字幕列表会显示加载状态和失败原因；加载成功后记住服务器字幕索引，再次打开时可以恢复。单份字幕限制为 16 MiB，临时文件在退出播放时清理。
- 根据服务器返回的媒体信息协商播放方式，并提供媒体版本与码率选择。

播放进度条以实白色显示播放位置，以透明度更高的白色显示播放器已缓冲到的位置，未缓冲部分保留更淡的底条；暂停时缓存更新仍会刷新。缓存条来自当前播放内核上报的缓冲时间，不代表媒体已离线保存；未知时长时不显示缓存长度。

播放器主控件提供“上一个视频 / 下一个视频”，与“显示上一个 / 下一个视频按钮”设置联动。所有操作按钮保持同一行，进度条在上方；窄屏按钮超出可用宽度时横向滑动，不换行或缩小点击区域。选季播放沿用当季列表；从单集入口进入时自动读取所属剧集的服务端列表，按返回顺序切换，首尾按钮禁用，列表失败可在更多播放设置中重试。独立电影未提供播放列表时不显示切换按钮。切换保留横竖屏、画面模式、倍速、音量与应用亮度，回传旧视频进度并取消旧会话请求。

横屏播放时，点「更多播放设置」和「横竖屏切换」之间的「DLNA 投屏」，再选择同一 Wi-Fi 下已开启 DLNA 接收的电视。手机会用 SSDP 发现电视，通过 UPnP AVTransport 启动播放，并用临时的局域网地址中转所选媒体版本的原始视频。电视开始读取后，手机会暂停本地播放，并尝试让电视跳到当前进度。投屏期间请保持播放器在前台。点「结束投屏」或退出播放器会关闭中转。媒体服务器的登录令牌只用于手机向服务器发出的请求。这种方式需要电视本身支持原片格式，字幕、弹幕和电视播放进度回传目前还不支持。在 iOS 真机上发现电视，需要允许访问本地网络，签名描述文件也必须经过 Apple 批准并包含 multicast 授权。不同电视型号和真机 Wi-Fi 的兼容性还需要实际测试。[UPnP AV 架构](https://upnp.org/specs/av/UPnP-av-AVArchitecture-v2.pdf) · [Apple 本地网络权限说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

在视频画面左半边上下滑动可以调节应用亮度（5%–100%），在右半边则直接调节系统媒体音量（0%–100%）。播放设置里的音量滑杆会和实体音量键双向同步。播放器内部增益固定为 100%，不再提供音量增强开关，旧的增强设置会在迁移时删除。提示和滑杆显示从系统读回的实际音量档位，切集和退出时不会重置系统音量。屏幕顶部边缘的竖向手势死区高度为系统顶部安全区高度加 32 逻辑像素，且至少 64 逻辑像素。手势按最初按下的位置锁定，从死区开始再滑入画面也不会调节音量或亮度，横竖屏下都生效。失焦、取消、多指操作或尺寸变化时，会清除待处理的手势。退出播放后，应用亮度会恢复到进入时的状态；手势调节不会写入设置，原有的单击、双击和长按倍速继续可用。iOS 模拟器无法验证系统音量是否实际调节，需要用 iOS 真机单独验证。

具体可播放格式与表现取决于设备、原生解码能力及服务器提供的媒体源；不同编解码、字幕和转码场景仍需实测。

### 弹幕与连接同步

- 弹幕支持服务器插件、自定义匹配与搜索 API，以及 XML / JSON 文件导入。
- 可调整弹幕显示区域、透明度、字号、时长与时间偏移；外部来源需要自行配置。
- 通过 WebDAV 加密同步服务器连接，导入前预览合并结果，使用条件写入处理并发冲突。
- 同步密文格式与桌面参考项目兼容；同步对象为服务器连接，不包含媒体文件或完整应用设置。

### 移动界面与个性化

- 手机采用底部导航，平板采用侧栏，页面适配触控、SafeArea 和键盘输入。
- 浏览界面使用基于 Liquid Glass Widgets 1.20.0 的[本地优化版](packages/liquid_glass_widgets)，最低支持 iOS 15。小型磨砂控件可在一次绘制中采样实时背景，Android 详情页同排的播放、收藏和更多按钮可共用这一层。在 120 Hz Android 模拟器上，详情页快速甩动两轮的实际平均帧率从原版的 66–67 fps 提升到约 120 fps，首页和媒体库约为 119–120 fps。真机和 iOS 上的提升幅度还需实测。播放器沿用独立的折射着色器，不支持着色器时改用模糊材质，高对比度模式下使用实色面板。测量方法和画面差异见[120 Hz 性能记录](PERFORMANCE.md#120-hz-模拟器上的实时玻璃)。
- 首页的媒体分区，以及详情页的简介、剧集、演职人员和类似作品，都共用页面背景，靠标题、留白和对齐来分组。详情页的背景图延伸到屏幕顶边，返回按钮叠在图上，避开状态栏。上滑时，背景图的下缘随正文一起移动，渐渐融入带有影片色调的页面背景。返回按钮固定在顶部，正文可以从它下方滚过。设置首页把九个入口分成三组，同组条目共用半透明圆角底板，中间用细线隔开。设置子页和 WebDAV 同步页沿用冰蓝波纹背景和分组样式。手机底部导航默认使用纯白强调色，选中项沿用白色玻璃透镜、灰阶图标和加粗标签。在“设置 → 通用 → 主题强调色”中选择其他颜色后，选中项的透镜、图标和标签会跟着着色，色调比较柔和。纯白排在色板第一位。旧版选用黄色的用户，升级后会切换到纯白。选季菜单、设置选择器弹层、服务器表单和海报导出页使用液态玻璃。海报标签仍使用轻量玻璃材质，影视海报和媒体库封面保留圆角高光。
- 详情页的播放、收藏和更多操作按钮和返回按钮一样，都使用液态玻璃材质。在媒体库、「继续观看」和「类似作品」列表中，卡片随手势滚动，标题和条目数会随滚动距离通过渐变遮罩淡出。慢慢拖动再停住，标题会停在当时的透明度，回到列表顶部时再逐渐恢复。返回和刷新按钮始终浮在海报上方。从首页打开「最新电影」等分区的完整列表时，海报还可以滚到状态栏背后。
- 在“设置 → 通用 → 主题强调色”中切换颜色后，所选颜色会立刻应用到以下控件：页面的返回、刷新和更多按钮，首页海报上的操作按钮，详情页的播放和收藏按钮，玻璃选择器，以及播放器控件。海报上的浅色按钮会使用较深的同色图标，视频上的深色控制条会使用较亮的图标和进度条。选择纯白可恢复中性配色。
- 在“设置 → 通用 → 外观”选择“跟随系统 / 浅色 / 深色”，默认跟随系统并实时响应系统夜间模式开关；手动选择持久保存。背景、玻璃面板、导航、输入框和媒体说明随主题切换，高对比度模式使用实色玻璃回退。
- 支持简体中文、繁体中文、日本語和 English。默认跟随系统语言列表，按顺序选择首个支持的语言，无匹配时回退英语；中文明确脚本优先，未指定脚本时台湾、香港和澳门使用繁体，其他地区使用简体。在“设置 → 通用 → 语言”可手动选择或恢复跟随系统，选择立即生效并保存在本机，切换不重置当前页面。媒体名称、简介、类型等服务器原文不做机器翻译；音轨和字幕偏好独立于界面语言。iOS 权限弹窗由系统决定语言，已提供四语本地网络用途说明。
- 提供主题强调色、媒体卡片信息、播放操作和弹幕显示等设置，相关能力仍在逐项完善。

## 开始使用

1. 按下方说明构建并启动应用，在服务器页面选择“添加服务器”。
2. 选择 Jellyfin 或 Emby，填写服务器地址和账号；反向代理地址需包含实际路径前缀。
3. 登录后从首页选择媒体库，或通过搜索找到电影、剧集，进入详情开始播放。
4. 在播放页面调整音轨、字幕和倍速；退出播放时回传进度，之后可从“继续观看”接着播放。
5. 如需弹幕或跨设备连接同步，在对应设置中配置来源或 WebDAV 目录。

## 当前状态与限制

**交付更正（2026-11-15 build 6）**：此前 build 4 / 5 的版本号、签名和冷启动检查不能证明功能已进入 APK。从用户手机读回 build 5 后确认，里面的 `libapp.so` 和旧版本完全一样，不包含海报导出代码；虽然这次编译已经更新了输出，但 `mergeDirectReleaseJniLibFolders` 错误地把它判为 up-to-date，结果还是保留了旧的 JNI 合并文件。因此，下文里 build 4 和 build 5 的模拟器功能验收，不能算作对应 Android 安装包的验收，旧包不应继续作为海报功能的交付版本。

现在 release 构建会强制刷新 JNI 合并，并新增了 `tool/verify_android_release.py`，用来比对编译输出和 APK 里的 ELF Build ID。这个脚本准确拦下了旧包；两次完整的 Android direct release 构建也都在新包校验中通过。从手机读回的 build 6 APK 和交付文件的完整 SHA-256 一致，Dart Build ID 为 `b718850927628cfff90d3cfafe50a878`，已确认包含导出代码，冷启动正常，也保留了原有的应用数据。本轮静态分析和 iOS 模拟器 debug 构建都通过了。首次跑全量测试时，原有的封面缓存计时用例失败；单独重跑该文件的 12 项测试后通过，随后在不并行构建的情况下跑完整个 183 项测试也都通过。当前 Android 模拟器不可用；本轮没有读取用户账号或用私人媒体测试导出，也没有检查第三方分享接收端。

在影视库标题栏的「更多操作」菜单中选择「导出海报长图」。进入后先分页统计总部数，再选择每张长图的部数：可以输入任意正整数、使用 18 / 30 / 60 快捷选项，或选择「整库一张」，页面会同步显示预计张数和最大像素尺寸。导出时会重新读取整个库，不受当前筛选条件或已浏览页数影响。电影、剧集（每部一张）、音乐视频和家庭视频按对应库类型递归读取，合集库导出里面的影视条目，音乐库不提供这个入口。

长图生成后，页面会自动滚动到导出结果。这里可以预览长图、逐张保存或分享，也可以分享全部图片。底部的「重新生成」按钮随时可见。

入口识别以首页 `/Views` 返回的媒体库来源为准，不依赖服务端将 `Type` 固定标记为 `CollectionFolder`，所以返回 `Folder`、`UserView` 或缺少类型字段的库也能进入影视库并显示导出入口。2026-11-15 build 5 修复了之前过窄的显示条件，补充了从首页卡片进入的四种类型回归测试，以及排除音乐库和普通子目录的用例。该版本通过了静态分析、183 项单元 / 组件测试、从首页开始的 iOS 原生导出流程、iOS 模拟器 debug 构建和 Android direct ARM64 release 构建。已检查原生入口截图，并将同签名的 build 5 保留数据覆盖安装到用户指定手机，启动正常。真实服务器的具体 Type 字段没有读取，不能只凭截图确定它的值。

海报长图默认导出为质量 90 的 JPEG，也可以选择 PNG。客户端每行最多同时下载 3 张海报，按原比例解码到宽 720 像素、高 2160 像素以内，小图保持原尺寸。缩放后的像素直接用来合成，整张长图逐条带编码。导出完成后会显示文件总大小。保存时，iOS 用系统文档选择器复制临时文件，Android 用系统文档选择器选定目标后流式写入。

长图固定宽 2160 像素，每行放 3 张约 672 × 1008 像素的海报，附带片名、年份、序号和库内范围。高度随实际部数增长，不会为了塞进更多内容而缩小海报或限制最长边；默认每张 18 部，30 部时尺寸为 2160 × 11976 像素。JPEG 的帧高度上限是 65535 像素，超过这个高度时会提示，并自动改用 PNG 来保留完整尺寸，仍然不拆分也不缩小用户选定的长图。图片逐行绘制，由后台编码器流式写入 PNG 或带重启间隔的 JPEG。应用内按需加载小图块来预览，可以上下滑动；导出和分享使用的是完整长图，扩展名和 MIME 类型都会匹配实际格式。导出过程支持显示进度、取消、逐张保存、逐张分享和全部分享。切换账号、离开页面或应用退到后台时，正在运行的任务会被取消；取消或失败后会清理未完成的文件。缺失或下载失败的海报会保留片名占位并提示具体数量，可以重新生成来重试；登录失效会终止导出。

客户端压缩的合成数据基准测试可以运行 `flutter test tool/poster_compression_benchmark.dart`，结果和样图会保存在被忽略的 `.tmp/poster-compression-benchmark/` 目录下。2026-11-15 实测结果：一张 1440 × 2160 的高细节合成 PNG 从 4,291,805 字节压缩成了 720 × 1080、236,040 字节的 JPEG；用 75 部相同的合成源图按整库一张生成 2160 × 29376 长图时，JPEG 为 13,808,998 字节，PNG 为 39,173,648 字节，两者都经过了相同的客户端源图压缩。这不代表用户真实片单的体积预测，实际耗时和文件大小会受图片内容、服务器响应和设备影响。

2026-11-15 build 7 压缩验证：静态分析、187 项单元 / 组件测试、补充的旋转元数据图片测试、iOS 模拟器 debug 构建，以及完整的 Android direct ARM64 release 构建都已通过。测试覆盖了 720 像素本地缩放和实际 JPEG 重编码、小图不放大、宽高比 / 透明度 / 旋转元数据、损坏图片和取消操作、JPEG 重启间隔跨条带 / 循环 / 末行边界的双解码器像素核对，以及超过 65535 像素时自动改用 PNG 保留尺寸的逻辑。在专用 iOS 模拟器上，合成 HTTP 服务故意忽略 720 像素请求参数，直接返回 1344 × 2016 的图片，用来验证 31 部资源的默认 JPEG 导出、真实 JPEG 头部尺寸和原生解码，以及手机 / 平板大字号界面和体积显示。免费 build 7 已通过发布签名和 AOT Build ID 校验，保留数据覆盖安装后冷启动正常；从手机读回的完整 APK SHA-256 与构建输出一致，确认包含 JPEG 编码代码。本轮没有用用户私人媒体做压缩对比，也没有完整验收第三方接收应用。

清晰度仍然取决于服务器原图。超长图片最终如何打开、分享或压缩取决于接收应用，部分原生解码器会缩小超过纹理限制的图片；导出的完整文件尺寸不变，建议以原图或文件形式发送。整库导出需要足够的临时存储空间。分享过的临时图片至少保留一天，之后在下次导出时清理，避免接收应用还没复制完就被删掉；未分享的结果在离开页面后清理。

2026-11-15 海报导出验证：`flutter analyze`、178 项 `flutter test`、`flutter build ios --simulator --debug`，以及完整的 `flutter build apk --release --flavor direct --target-platform android-arm64` 都已通过。单元 / 组件测试覆盖了分页原始偏移、未知总量、去重、异常分页、取消与迟到响应、失败重试、账号切换、自定义部数和整库尺寸计算、PNG 像素和不完整输出、损坏海报占位及失败清理，并用回环 HTTP 验证了代理前缀、跨域凭据边界和下载取消。在专用 iOS 模拟器上，用 31 部合成资源验证了每张 30 部生成两张原图（首张 2160 × 11976）、按行滚动预览、缺图计数、手机 / 平板尺寸和 1.5 倍字号，并检查了截图；系统分享面板已人工检查打开和取消操作，没有选择接收者。Android `direct` release 已校验发布签名、ARM64、无 Billing 权限和无 debug kernel，并在用户指定的 Xiaomi 15 上保留数据覆盖安装，冷启动正常。本轮没有验证真实影视服务器、数千部资源的耗时和存储峰值、Android 真机的完整导出流程，以及第三方分享接收端的兼容性。

本地文件、网络链接和 IPTV 还没实现，设置里已经移除了对应的入口。以下部分还需要继续完善：播放器缓存与会话切换、字幕匹配和记忆、弹幕边界、部分设置映射，以及视觉细节。通用设置里也移除了「关于与更新」分组。

播放画面支持横向拖动实时快进 / 快退：向右前进、向左后退，拖动期间持续跳转真实视频并显示相对起点的 `+n 秒` / `-n 秒` 和目标时间，松手立即提交最终位置，保留原来的播放 / 暂停状态。设置 → 手势 → 横向拖动灵敏度默认 120 秒/屏宽，可调 30–300 秒/屏宽，数值越大，同样距离跳转越远；手机、平板和横竖屏按实际播放区域宽度换算，并限制在视频起止位置。纵向亮度 / 音量、点击和长按倍速手势保留，进度条和按钮独立接收触摸。

实时跳转采用 80 ms 间隔和最新目标合并，避免慢解码时堆积旧位置；画面更新仍受网络、转码和实际解码速度限制。未知时长、尚未就绪或失败的媒体不启用横向跳转。系统取消触摸、多指、进入后台、尺寸变化和媒体切换会丢弃尚未执行的请求；已应用的跳转保留在实际播放位置。

播放器下拉通知栏等暂时失去焦点的场景继续播放，真正进入后台时暂停。支持系统画中画的 Android 8.0 及以上设备可点击播放器工具栏的“小窗播放”手动进入系统小窗；返回桌面不会自动进入。小窗隐藏播放器控件与弹幕，保留系统播放 / 暂停、关闭和返回全屏操作，关闭小窗或 Activity 不再可见时暂停，回到应用后由用户手动恢复。系统需允许此应用使用画中画；不支持时不显示入口。当前未实现 iOS 系统画中画。

SenPlayer 对齐依据为桌面参考项目的源码和其 SenPlayer 6.2.2 连接记录，范围是已知连接及 API 鉴权协议；不能据此宣称复刻 SenPlayer 的全部网络行为。参考项目未实现的 `System/Ext/ServerDomains` 备用线路同步本版同样未实现；媒体、封面和字幕继续使用现有移动端链路及实际 mpv 能力协商，外部资源不追加服务器凭据。TLS、真实服务器限制、真机解码及完整 SenPlayer 行为仍需独立验证。

已有合成服务器下的 iOS 原生流程验证及 Android release 安装、启动记录；真实 Jellyfin / Emby 部署兼容、Android 完整功能流程、真机解码、HDR、性能和 WebDAV 原生全流程需要独立验证。`web/` 是保留的平台工程，不代表 Web 播放和功能兼容已验收。

手机底部导航和页面返回按钮使用低模糊度的液态玻璃，海报和列表的颜色可以透出来。底部的选中透镜在点击或横向拖动时会滑动并折射背景。开启减少动态效果时，选中状态直接切换。高对比度模式下使用实色面板，着色器不可用时改用模糊效果。

在 Android 上，随列表滚动的详情简介、剧集、媒体信息和服务器卡片直接使用页面背景。搜索框和平板侧栏使用实时磨砂玻璃。媒体库、搜索和观看记录会根据视口宽度和系统字号计算网格排列，滚动时复用仍在屏幕上的海报卡片。

在 Xiaomi 15 的 120 Hz profile 测试中，详情页快速甩动时，光栅化超过 8.33 ms 的帧占比从 42.29% 降到 14.48%。媒体库构建海报网格的耗时也有所下降。首页仍有偶发慢帧。测试方法和各场景数据见 [Android 性能记录](PERFORMANCE.md#2026-11-24-液态玻璃与海报网格)。

首页只加载可见区域内的媒体分区，并保留各行的横向滚动位置。长列表共用页面背景，封面按显示区域和设备像素比解码，同时保持 cover / contain 的显示行为。改版前在 SM8750 / Android 17 真机上的采样范围、数据和慢帧记录见 [PERFORMANCE.md](PERFORMANCE.md)。

普通设置变化时，会复用已创建的主题；首页轮播复用媒体快照。搜索输入时只更新输入区域，媒体结果按 450 ms 防抖查询。

“设置 → 列表 → 媒体库封面 → 封面来源”提供两个互斥选项，默认“服务器封面”；选择“库内封面拼图”后，“我的媒体”中的媒体库入口直接使用已加载的库内影视封面拼接，不请求媒体库整张封面。拼图按已有列表顺序取最多 4 张可用且不重复的封面，等宽铺满卡片，不旋转或重叠；统一底部渐变与标题，复用图片缓存；库内数据到达后自动更新，空库或没有可用封面时显示名称与分类图标。服务器模式保留加载中、缺图和失败时的拼图回退；关闭“显示预览图片”时两种模式均不加载图片。该设置立即生效并持久保存，不改变影视条目本身的封面 / 章节图偏好。

影视库图片使用两级缓存：Flutter 按显示尺寸保留解码图片，本地磁盘按需缓存海报、背景、演员头像、章节预览图和 LOGO 的原始响应，同一图片的不同解码尺寸共用磁盘文件。相同请求合并，最多同时下载 4 张图片；单张最多 20 MiB。磁盘上限为 512 MiB / 10000 项，启动首次访问及使用期间定期检查，30 天未使用的图片删除；超限时结合最近使用时间和衰减后的访问频率排序，清理至上限的 80%，避免频繁触发淘汰。界面重建和一分钟内重复展示不重复累计频次。应用未运行时不执行后台定时清理，系统也可能回收应用缓存。

“设置 → 列表 → 图片缓存”可查看图片数、占用和清空。清空会阻止此前的下载重新写回；服务器、账号及令牌变化使用独立缓存键，文件名和索引不保存原始地址或令牌。图片 tag、URL 或请求尺寸变化会生成新缓存；磁盘命中超过 7 天时先显示本地图片，再后台尝试刷新（失败保留本地，5 分钟内不重复尝试）。已解码的内存图片会在重新加载时使用更新内容；本功能不等于离线媒体库，未访问过的图片和媒体元数据仍需网络。缓存损坏会失效重试，磁盘不可用时仍尝试在线加载；仅允许同源图片重定向，外部图片不追加媒体服务器鉴权。

从详情页返回时，上一页已经显示的海报会从转场第一帧起继续显示。即使内存缓存中的海报已被淘汰，卡片也会保留原图，等同一张图重新解码后再替换。切换媒体、账号或清空缓存后，卡片会按新的图片标识加载。

密集弹幕现在复用文字排版，并将可见文字及阴影按设备像素比缓存；排版最多 1024 项，纹理最多 24 MiB，超长文本回退到矢量绘制，退出和替换弹幕时释放资源。Android 页面转场继续使用快照动画。用侧边手势返回时，拖动过程中只显示当前页面，松手确认后才返回上一页；取消手势会停留在当前页。首次进入详情等操作时，仍可能出现短暂慢帧。

## 产品标识

产品名称为 **Jellume**，Dart 包名为 `jellume`。Android 自发行版 applicationId、Android namespace 与 iOS Bundle ID 为 `app.altriayu.jellume`；Google Play 版 applicationId 为 `app.altriayu.jellume.play`，显示名称为 Jellume Play。iOS 测试包为 `app.altriayu.jellume.RunnerTests`。Web 工程的标题和安装名称也使用 Jellume。

更换包标识后，系统将其视为独立应用，不能直接覆盖旧包，也不会自动迁移旧包的安全存储、连接与设置。需要保留连接时，可在旧版通过 WebDAV 加密同步，再在 Jellume 中预览确认导入；普通设置仍需重新配置。现有本机签名密钥和 `android/key.properties` 不因品牌改名而重命名或替换，下面的密钥路径仅为新配置示例。

应用品牌和用于兼容连接的标识分开维护。已验证过的 `SenPlayer/6.2.2` 请求标识继续保留，WebDAV 文件名 `myjellyfinclient-servers-v1.json`、格式标记和加密 AAD 也保持兼容。桌面参考项目的名称和目录仍指向原项目。正式 Logo 采用方案 A 的蓝紫玻璃 j，主图位于 `assets/branding/jellume-icon.png`，已用于 Android（含自适应图标）、iOS 和 Web 图标。

## 开发环境

- 本项目在 Flutter **3.50.1** 和 Dart **3.14.0** 环境下验证过。`pubspec.yaml` 要求 Flutter `>=3.50.1` 和 Dart `^3.14.0`。
- iOS 开发需要 macOS、Xcode、iOS Simulator 和 CocoaPods。目前 `media_kit_video` 和 `media_kit_libs_ios_video` 仍然依赖 CocoaPods。Flutter 3.50.1 提示未来版本将要求使用 Swift Package Manager，之后升级时需要再检查这两个插件是否支持。在真机上运行还需要配置开发团队和签名。
- Android 构建使用 Android SDK 36、Gradle 9.5.0、Android Gradle Plugin 9.3.1 和 Kotlin 2.4.20，仓库包含 Gradle Wrapper。请用 JDK 21 运行 Gradle，应用的 Java 和 Kotlin 编译目标仍为 17。另外，Flutter 提示 `file_picker`、`package_info_plus`、`share_plus` 和 `wakelock_plus` 仍在使用独立的 Kotlin Gradle Plugin，后续升级时需要重新检查内置 Kotlin 支持。
- 合成集成测试另外需要 Node.js、Python 3、Pillow 和带 libx264 编码器的 ffmpeg；部分单元测试也使用 Node.js 校验加密互操作。

先确认 Flutter 环境与目标设备：

```sh
flutter doctor -v
flutter pub get
flutter devices
flutter run -d <iOS设备ID>
flutter run --flavor direct -d <Android设备ID>
```

应用默认不含服务器或账号。启动后添加自己的 Jellyfin / Emby 服务器；反向代理地址应包含实际部署前缀。

## 构建

### iOS 模拟器

```sh
flutter build ios --simulator --debug
```

产物为 `build/ios/iphonesimulator/Runner.app`。真机调试可在 Xcode 打开 `ios/Runner.xcworkspace` 配置签名，再通过 `flutter run` 启动。

### Android

调试构建：

```sh
flutter build apk --debug --flavor direct
```

发布构建使用独立签名。在本机创建 `android/key.properties`：

```properties
storeFile=../.signing/jellume-release.jks
storePassword=REPLACE_WITH_LOCAL_SECRET
keyAlias=REPLACE_WITH_KEY_ALIAS
keyPassword=REPLACE_WITH_LOCAL_SECRET
```

`storeFile` 相对 `android/` 解析；示例要求对应密钥已存在。此文件、密钥和密码不得提交。已发布应用的后续更新必须沿用原签名，密钥和配置应单独备份。

```sh
flutter build apk --release --flavor direct --target-platform android-arm64
python3 tool/verify_android_release.py
```

安装前必须核对 APK 里的 `libapp.so` 与本次编译结果的 ELF Build ID，校验工具失败时不得分发。2026-11-15 排查入口缺失时，发现 build 4 / 5 虽然有新版本号和有效签名，但 APK 里仍是旧的 Dart 程序，原因是 JNI 合并阶段把过期输出误判为了最新。现在 release 构建会强制重新合并项目的 JNI，并用校验工具防止旧的 AOT 代码再次混入。Play 渠道运行 `python3 tool/verify_android_release.py --flavor play`。这项检查不能替代真机功能验收。

自发行产物为 `build/app/outputs/flutter-apk/app-direct-release.apk`。release 配置只打包 ARMv8（`arm64-v8a`），不支持 32 位 ARM 或 x86 Android 设备；debug / profile 保留其他架构的测试能力。命令中的 `--target-platform android-arm64` 同时避免编译无用的 Dart AOT 架构。仓库不提供预编译安装包。

发布变体还会排除插件携带的其他 ABI 原生库；仅传入 `--target-platform` 不足以约束这些依赖。2026-10-19 的 release 构建已检查 APK 内只有 `lib/arm64-v8a/`，包含 Flutter AOT、引擎及 mpv 库；本次没有连接 Android 设备，未复验安装、启动或真机帧率。

### 免费发行渠道

Jellume 的 Android 自发行版、Google Play 版和 iOS 版都可以免费浏览和播放媒体。打开应用会直接进入主界面，连上自己的 Jellyfin 或 Emby 服务器就能用。新版移除了购买、试用、恢复购买、权益检查和 RevenueCat SDK。

| 渠道 | 包标识 |
| --- | --- |
| Android `direct` | `app.altriayu.jellume` |
| Android `play` | `app.altriayu.jellume.play` |
| iOS | `app.altriayu.jellume` |

构建 Android 版本时，请明确指定 `--flavor direct` 或 `--flavor play`。两个 Android 渠道可以同时安装，各自保存连接、安全存储和设置。需要转移连接时，可以用 WebDAV 加密同步并预览确认。覆盖升级沿用对应渠道的包标识和签名。

```sh
flutter build appbundle --release --flavor play --target-platform android-arm64
flutter build apk --release --flavor play --target-platform android-arm64
python3 tool/verify_android_release.py --flavor play
```

Play AAB 生成在 `build/app/outputs/bundle/playRelease/app-play-release.aab`。iOS 归档和提交步骤见 [iOS 免费版发布指南](IOS_RELEASE.md)。商店价格、旧商品和商店披露需要发布者在商店后台核对。双语隐私政策和使用条款的源码在 [`legal-site/`](legal-site/README.md)。

`test/distribution_test.dart` 测试了三个渠道直接进入主界面和打开通用设置的流程。原生测试在 `integration_test/distribution_native_test.dart`，只用内存设置和空连接，不需要模拟服务器。

### iOS 文档选择器

iOS 上，`file_picker` 只用来导入字幕 / 弹幕文档，以及把视频截图和海报长图保存到“文件”，不需要相机、照片库或位置权限。目前在 `ios/Podfile` 里用官方功能标志关闭了媒体和音频选择器，只保留文档功能。本项目也在 `pubspec.yaml` 里关闭了 Swift Package Manager，改用 CocoaPods，因为这个插件现有的 SwiftPM 配置会无条件带入媒体选择器。对应的 Pod 锁文件随配置一起维护，不修改本机插件缓存。未来 Flutter 移除 SwiftPM 退出选项时，需要升级到支持只保留文档功能的插件方案，并重新验收。

`integration_test/ios_document_picker_native_test.dart` 是专用 iOS 模拟器上的交互验收入口：运行 `flutter drive --driver=test_driver/integration_test.dart --target=integration_test/ios_document_picker_native_test.dart -d <专用模拟器ID> --no-dds`，依次打开文档导入和截图保存面板并点击取消，不选择私人文件。2026-10-25 首次因电脑控制无法发送输入而中止；恢复控制后修正验收脚本的设备输入转发和语义句柄清理，完整重跑通过。实际两个系统面板均能打开，取消后返回空结果；这不等于已验证选中文件的内容读取或实际文件写入。

2026-10-25 首次上传的 `1.0.0 (1)` 虽被 Xcode 接收，随后被 Apple 处理检查以 ITMS-90683 拒绝，原因是未使用的媒体选择器引用相机和照片库。上述文档功能裁剪用于修复此问题，不添加与实际功能不符的权限用途说明。当前 Flutter 的 iOS 插件生成逻辑尚不排除仅开发依赖，正式归档仍包含 `integration_test` 原生插件；这不同于 Android release 的开发插件过滤，不能将 Android 的无测试插件结论推广到 iOS。正式 Dart 入口保持 `lib/main.dart`。

2026-10-25 裁剪 iOS 文档选择器后，静态分析、156 项测试、iOS 模拟器构建和 `1.0.0 (2)` 发布 IPA 构建都已通过。检查过发布包，里面不再包含 DKImagePicker / DKPhotoGallery 依赖，文件选择器也不再引用相机、照片库和位置相关的类。Apple 处理构建 2 时，没有再报权限用途错误。

各平台构建和原生集成测试应串行执行，避免共享生成文件互相覆盖。iOS 集成测试之后构建 Android release 时，使用完整发布命令重新生成插件注册文件，不复用 `--no-pub` 留下的测试插件配置。修改原生依赖或混淆规则后需重新验证 release 包，debug 构建不能代替此项检查。

## 验证

Android 详情页的顶部拉伸测试使用合成影片，检查下拉和回弹时片名旁的背景亮度，以及松手后列表能否正常滚动。在已连接的 Android 设备上，可以用独立测试包运行以下命令。

```sh
python3 tool/run_android_test.py <设备ID> --target integration_test/detail_overscroll_native_test.dart --mode profile
```

2026-11-24，Liquid Glass Widgets 1.20.0 改版通过了 `flutter analyze`、全部 198 项单元和组件测试，以及 iOS 模拟器 debug 和 Android direct ARM64 release 构建。在专用 iOS 模拟器上，用合成数据检查了玻璃面板的背景采样、高对比度回退、手机和平板布局、表单、确认框和播放控件。横屏返回设置时发现的侧栏溢出问题已修复，滚动和进入弹幕设置的操作也重新验证过。Android APK 通过了 Dart AOT Build ID 校验。这一轮没有测真机帧率和功耗。

2026-11-15：首页、媒体库和设置页减轻玻璃效果的改动已通过 `flutter analyze`、187 项单元和组件测试，以及 `flutter build ios --simulator --debug`。在专用 iOS 模拟器上，玻璃滤镜切换与动态背景、合成媒体库图片、四种语言在手机和平板上的大字号布局、深色与高对比度布局，以及真实系统外观切换等回归检查均已通过；本轮的媒体库截图以及浅色、深色设置页截图也已复查。播放页代码和默认玻璃效果没有改动。随后用完整的 `flutter build apk --release --flavor direct --target-platform android-arm64 --build-number 8` 命令构建了免费版 release 包，核对原签名和 Dart AOT Build ID 后，在保留数据的情况下覆盖安装到用户指定的 Android 手机，冷启动成功。从手机回读的完整 APK 的 SHA-256 与本地构建的 APK 一致，Dart Build ID 为 `b7188509739c0aa6f90d3cfa99e2dc01`，与旧版不同，且和本次编译结果一致。目前还没有测量真机在优化前后的帧耗时，安装启动和模拟器结果不能代表真机上的性能提升幅度。

2026-10-25 已上传构建 1.0.0 (3)，Apple 完成处理后按实际标准 AES 加密和不在法国分发填写出口合规；撤回旧构建 2 的 Beta 审核（未删除或使其过期），将构建 3 加入现有外部测试组并提交 Beta 审核，当时状态为“正在等待审核”（后续已撤回并替换为构建 4），保留现有 1 名测试员和审核通过后自动通知。Xcode 上传有第三方媒体框架 dSYM 缺失及 ITMS-90068（2027 年 4 月起最低 iOS 版本要求）的非阻塞警告，Apple 处理邮件未要求重新上传。

基础检查在项目根目录运行：

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug
```

本次渲染优化的静态分析、26 项单元和组件测试及 iOS 模拟器 debug 构建通过。新增测试覆盖手机和平板、大字号和高对比度模式的 40 个媒体库懒加载、横向位置恢复，以及图片实际解码尺寸、比例和缓存区分。构建成功只证明对应目标可构建，不代表真机或实际服务器验收完成。

2026-10-19 使用专用 iPhone 模拟器完成 Jellyfin 合成浏览回归、滚动采样入口验证和首页 / 媒体库截图检查。采样流程已验证能输出数据，但此次为 iOS debug 运行，不作为 Android 性能结论。

2026-10-19 固定 SenPlayer 标识的回归通过静态分析及 35 项单元 / 组件测试，覆盖真实回环 HTTP 请求头、登录载荷与顺序、旧连接入口和设备 ID、失败回滚、取消及 WebDAV 地址边界。专用 iPhone 模拟器通过两种协议的原生连接流程，并检查普通与 1.5 倍字号设置截图。此次未验证 Android 真机和真实媒体服务器；未据此宣称完整 SenPlayer 兼容。

2026-10-19 Jellume 品牌改名后重新通过 `flutter analyze`、35 项 `flutter test`、`flutter build ios --simulator --debug` 与完整 `flutter build apk --release`。已在专用 iPhone 模拟器安装、启动新 Bundle ID，并确认显示名称；Android APK 元数据已检查新包名、显示名称和启动 Activity。此次无 Android 设备，未验证 Android 安装启动；正式 Logo 等待选择。

2026-10-19 方案 A 正式图标替换后再次通过静态分析、35 项测试、iOS 模拟器 debug 构建与启动，以及 `flutter build apk --release --target-platform android-arm64`。APK 已验证发布签名、应用标识、Android 自适应图标资源及仅含 `arm64-v8a` 原生库。此次无 Android 测试设备，未验证 Android 安装启动或不同桌面的实际裁切效果。

2026-10-19 交互性能优化通过 `flutter analyze` 和 44 项单元 / 组件测试，覆盖主题复用及监听转移、搜索局部更新与迟到响应、首页缓存失效及取消恢复。专用 iPhone 模拟器通过原生玻璃滤镜回归：缓存后的半径 / 像素比更新与新建滤镜像素一致，高对比度往返及动态背景正常；合成首页 / 媒体库滚动流程通过，并检查本轮独立截图。最终代码串行通过 `flutter build ios --simulator --debug` 与完整 `flutter build apk --release --target-platform android-arm64`，APK 签名及仅含 ARM64 原生库检查通过。该滚动运行使用 iOS debug，只验证流程与视觉；本次无 Android 设备，未验证安装启动或优化前后的真机帧耗时。

2026-10-19 剧集编号修复通过 `flutter analyze`、49 项单元 / 组件测试与 `flutter build ios --simulator --debug`。回环 HTTP 测试覆盖 Jellyfin / Emby 的继续观看和接下来响应；专用 iPhone 模拟器通过手机、平板尺寸及 1.5 倍字号的编号显示断言，包含缺失、无效及明确的 0 编号，并检查三种布局的原生截图。验证使用合成媒体，未验证实际服务器返回的编号或 Android 真机显示。

2026-10-19 播放器切换与亮度 / 音量手势通过 `flutter analyze`、61 项单元 / 组件测试及专用 iPhone 模拟器合成媒体回归：主控件切换、重复点击保护、首尾禁用、横屏保持、音量保留、返回续播、旧请求取消、停止进度回传和零有效进度的转码清理均有断言，并检查竖屏手势提示与横屏切换截图。亮度通过原生插件事件及退出读值验证；模拟器不能证明真机面板亮度或扬声器响度。最终串行通过 iOS 模拟器 debug 构建与完整 Android ARM64 release 构建；APK 已校验原发布签名、应用标识和仅含 `arm64-v8a` 原生库。实际服务器与 Android 真机安装、启动及手势效果仍需独立验证。

2026-10-19 播放器按钮单行调整再次通过静态分析、61 项单元 / 组件测试及专用 iPhone 模拟器播放回归，检查了竖屏与横屏单行截图。220 / 320 / 800 宽度的大字号组件测试验证所有按钮同高排列、点击尺寸保留和横向滑动后的操作可达。最终串行通过 iOS 模拟器 debug 与 Android ARM64 release 构建；本轮未验证 Android 真机显示。

2026-10-20 夜间模式通过 `flutter analyze`、74 项单元 / 组件测试和 `flutter build ios --simulator --debug`。专用 iPhone 模拟器验证运行中真实系统外观切换，以及深色首页、通用设置和弹层在手机 / 平板尺寸、1.5 倍字号与高对比度下的显示；原生玻璃滤镜动态背景、缓存与回退回归通过。设置测试覆盖手动覆盖系统、持久化恢复、重置及保持当前路由。随后通过完整 `flutter build apk --release --target-platform android-arm64`，发布 APK 已校验签名及仅含 `arm64-v8a` 原生库。本轮未验证 Android 真机安装、启动或外观切换。

2026-10-20 多语言支持通过 `flutter analyze`、87 项单元 / 组件测试和 `flutter build ios --simulator --debug`。专用 iPhone 模拟器通过四语手机 / 平板尺寸、1.5 倍字号下的全部设置分组、服务器表单、同步错误与播放器按钮原生回归，并检查稳定转场后的四语截图。测试覆盖系统语言列表与英语回退、中文地区及脚本匹配、手动覆盖、运行中切换、当前路由保留、持久化恢复、重置、媒体原文保留和排序协议值不变；iOS 构建包已确认包含四语本地网络用途说明。本轮未验证 Android 构建 / 真机、iOS 真机和实际服务器兼容性。

2026-10-21 影视库图片本地缓存通过 `flutter analyze`、102 项单元 / 组件测试和 `flutter build ios --simulator --debug`。缓存测试覆盖请求合并、账号及 URL 隔离、重启离线命中、访问频率 / 时间淘汰、容量及数量上限、损坏恢复、重定向边界、失败重试、磁盘不可用及清空后的迟到请求。专用 iPhone 模拟器以真实回环 HTTP 图片验证跨解码尺寸复用、损坏图片重试和关闭服务器后的磁盘读取，验证手机 / 平板尺寸与 1.5 倍字号下的非空占用统计和清空，并检查本轮截图。随后通过完整 `flutter build apk --release --target-platform android-arm64`，校验发布签名、应用标识及 APK 中仅含 `arm64-v8a` 原生库。分发文件经回读 SHA-256 验证一致；本轮未验证 Android 安装启动、真机性能对比、真实媒体服务器和 CDN 兼容性。

2026-10-21 横向实时拖动快进 / 快退通过 `flutter analyze`、117 项单元 / 组件测试、`flutter build ios --simulator --debug` 和完整 Android ARM64 release 构建。专用 iPhone 模拟器在手指未松开且视频暂停时，比较实际解码帧并验证向前 / 向后拖动已改变视频画面，验证 60 与 120 秒/屏宽的灵敏度、横竖屏和原播放器切换 / 续播回归；原生流程覆盖手机 / 平板尺寸、大字号、触摸取消、多指、尺寸变化及媒体替换，后台取消由组件生命周期测试覆盖。四语设置页原生回归和本轮截图检查通过，包含英文大字号长单位的换行。release APK 已校验原发布签名、应用标识及仅含 `arm64-v8a` 原生库。本轮未验证 Android 真机交互、远程转码拖动延迟、HDR 和真实媒体服务器兼容性。

2026-10-21 媒体库封面来源选择通过 `flutter analyze`、121 项单元 / 组件测试、`flutter build ios --simulator --debug` 和完整 Android ARM64 release 构建。新增测试覆盖设置持久化 / 重置、与影视条目偏好隔离、未知值回退、切换不重复查询媒体列表、最多 4 张可用封面及去重、迟到列表更新、空库与关闭图片。专用 iPhone 模拟器以独立回环图片服务验证拼图模式不请求媒体库整张封面、实际图片解码、设置即时切换和服务器图片 404 后的拼图回退，完成四语手机 / 平板尺寸、1.5 倍字号布局及原生截图检查。APK 已校验原发布签名、应用标识和仅含 `arm64-v8a` 原生库；本轮未验证 Android 真机显示和真实媒体服务器返回的封面数据。

2026-10-21 媒体库拼图视觉修复前读取了当前 iOS 模拟器画面，并在专用模拟器复现旧版扇形堆叠。新版改为 1–4 张封面等宽拼接，去除遮挡与多余留白，统一标题渐变与空库样式。`flutter analyze`、123 项单元 / 组件测试、iOS 模拟器 debug 构建及完整 Android ARM64 release 构建通过。原生截图复查包含完整首页、1–4 张封面、长标题、空库、服务器封面失败回退和四语大字号设置；组件测试验证封面区域不重叠及深浅色高对比度大字号标题边界。APK 已校验原发布签名和仅含 `arm64-v8a` 原生库。本轮未验证 Android 真机显示或真实媒体服务器的海报裁切效果。

### 原生集成测试

2026-11-15，系统媒体音量与顶部死区的改动通过了 `flutter analyze`、198 项 `flutter test`、主应用的 `flutter build ios --simulator --debug`，以及专用 iOS 模拟器的播放器切换和手势回归测试。在 Android 真机上，独立 debug 包通过了以下验证：读写实际系统音量、滑杆与实体按键同步、0–100% 音量范围、横竖屏顶部起点锁定、下拉通知抽屉和控制抽屉时不误调音量，以及切集和退出后保留音量；测试结束后已恢复原有的系统媒体音量。实体按键需要在 Android 原生键盘分发前处理，避免被 Flutter 消费，媒体流档位和系统音量面板仍由系统负责。iOS 模拟器无法验证系统音量的实际变化，本轮也未使用 iOS 真机、蓝牙设备或固定音量输出设备。

同轮完整构建了 Android direct ARM64 release `1.0.0 (10)`，保留原签名和应用数据覆盖安装到用户指定的手机上。`python3 tool/verify_android_release.py` 校验显示，APK 与当前编译结果的 Dart Build ID 一致（`b7188509b38e9530f90d3cfa17787104`），且不同于原来的 build 9。从手机回读的完整 APK SHA-256 与交付文件一致（`a25b11d46836e0904e9115cdb69ef368a225691cbbde92298d0b37bbf3497cd1`）。正式版冷启动成功，进程持续运行，没有出现原生、JNI 或类加载崩溃记录。系统音量和抽屉功能验收使用的是独立 debug 包和合成视频，正式版安装后没有读取用户的私人媒体来测试播放。

2026-11-15，服务器外挂字幕的修复通过了 `flutter analyze`、190 项 `flutter test`、`flutter build ios --simulator --debug`，以及专用 iPhone 模拟器和 Android 真机上的独立合成播放测试。原生测试断言覆盖了以下场景：SRT / ASS 实际文本显示与切换、需要请求头鉴权的字幕、缺少 `DeliveryUrl` 时的地址回退、HTTP 失败重试、无效内容导致的 mpv 加载失败、记住并恢复所选字幕索引，以及取消迟到的下载，同时也复查了字幕显示和列表内错误提示的截图。首次跑完整测试时，原有的图片缓存布局用例失败了，但单独复跑和后续完整复跑都通过了，该用例未作改动。Android 上使用的是独立的 `app.altriayu.jellume.performance` debug 包，没有覆盖或清理正式应用。本轮不交付 release 安装包，也未验证真实的 Jellyfin / Emby 服务、其他编码字幕、图片字幕或转码烧录兼容性。

随后按用户请求，完整构建了 Android direct ARM64 release `1.0.0 (9)`，通过了发布签名比对和 `python3 tool/verify_android_release.py` 校验。APK 与当前 Dart 编译结果的 Build ID 均为 `b71885090e8f52f1f90d3cfa64fbf06f`，不同于手机上原来的 build 8。已在用户指定的 ADB 手机上用 `adb install -r` 保留数据覆盖安装；从手机回读的 APK SHA-256 与构建及交付文件一致（`6ef313b52fae23560250b1c3435a8fc939eab3e6571f7dfe233122d85cfc734f`）。正式版冷启动后进程持续运行，没有出现原生、JNI 或类加载崩溃记录。本次安装检查没有使用用户的私人媒体验证字幕播放。

2026-11-18，字幕渲染的基础字号从 32 调大到 48（增加 50%），同时保留播放器的视口自适应缩放。调整期间通过了静态分析、198 项完整测试复跑、iOS 模拟器 debug 构建和合成字幕的原生流程测试，并检查了字幕截图。首次完整测试时，原有的图片缓存计时用例失败，但单文件复跑和完整复跑均已通过。随后完整构建了 Android direct ARM64 release `1.0.0 (11)`（构建参数 `--build-number 11`），核对了原发布签名并通过 `python3 tool/verify_android_release.py` 校验；Dart Build ID 为 `b71885099484ebfff90d3cfaec8cfb7e`，不同于手机上原来的 build 10。已按用户请求保留数据覆盖安装，从手机回读的 APK SHA-256 与构建文件一致（`17b39304d98fd738e5641158188fddc77548a426809b5f492a49842ab615ffc5`），冷启动成功且进程持续运行，未见启动崩溃记录。本次没有使用用户的私人媒体验证 Android 字幕播放。

2026-10-19 通知栏与手动小窗改动通过 `flutter analyze`、70 项单元 / 组件测试、iOS 模拟器 debug 构建及 Android ARM64 release 构建。生命周期测试覆盖暂时失焦、真正后台、可见小窗、迟到状态和退出清理；专用 iPhone 模拟器通过原有合成播放器切换、手势、横竖屏及进度回传流程，并检查本轮控件截图。Android 真机使用独立测试包和合成视频，通过通知栏展开时进度持续前进、Home 暂停且不自动进入小窗、竖屏 / 横屏手动进入画中画、系统播放 / 暂停、同一会话返回全屏及关闭小窗后暂停的流程，并检查裁剪后的小窗画面。最终 release 已校验签名及仅含 ARM64 原生库，并在同一手机覆盖更新、冷启动成功。`tool/run_playback_window_test.py` 的 HyperOS 菜单定位按本机校验，其他系统的控件定位可能需要适配；系统菜单会自动收起，脚本按实际播放状态核验操作结果。真实媒体源、其他机型、HDR 和锁屏的实际行为仍需独立验证。

2026-10-19 本轮完成 Android 17 / SM8750 真机性能分析及弹幕、转场优化：密集弹幕 UI / raster 平均耗时由 45.19 / 11.48 ms 降至 2.41 / 0.59 ms；详情切换仍有短暂慢帧。静态分析、65 项测试、Android 原生视觉 / 预测返回和播放器回归、iOS 模拟器 debug 构建及完整 Android ARM64 release 构建通过。完整数据、限制和测试安装事件见 [PERFORMANCE.md](PERFORMANCE.md)；个人 Android 设备使用下方核验 APK 的独立运行器。

测试服务器仅监听开发机 `127.0.0.1:5277`，使用合成媒体和虚构账号，不读取桌面项目数据。以下命令面向同一台 Mac 上的 iOS Simulator；真机及 Android 模拟器不能直接沿用此回环地址。

首次准备素材（Python 依赖可装入本地虚拟环境）：

```sh
python3 -m venv .tmp/venv
.tmp/venv/bin/python -m pip install Pillow
.tmp/venv/bin/python tool/generate_fixture.py
node tool/fixture_server.cjs
```

```sh
# 用合成数据检查搜索、记录、服务器表单、设置、同步和海报导出
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/glass_pages_native_test.dart -d <iOS模拟器UDID> --no-dds
```

保持服务运行，在另一个终端依次执行：

```sh
# 服务器外挂字幕：真实 SRT / ASS 显示、切换、失败重试、记忆与取消。
# 先启动上面的合成服务；仅在专用测试模拟器执行。
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/subtitle_native_test.dart -d <iOS模拟器UDID> --no-dds

# 整库海报长图、自定义部数、手机 / 平板大字号与真实 PNG 解码
# 此项自带回环图片服务，不需要额外运行合成服务器。
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/poster_export_native_test.dart -d <iOS模拟器UDID>
# 可追加 --dart-define=POSTER_SHARE_CHECK=true 检查系统分享面板，
# 在面板出现后手动关闭（不选择接收者），测试继续完成。

# 登录、首页、分页、详情、解码、播放控件和进度回传
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/app_test.dart -d <iOS模拟器UDID>

# 两种协议的固定 SenPlayer 标识、登录顺序与通用设置（含大字号）
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/client_identity_native_test.dart -d <iOS模拟器UDID>

# 验证实时背景采样、原生玻璃渲染、圆角设置和高对比度切换
# 使用原生后端验证 shader；此项不需要合成服务器或已保存账号
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/glass_native_test.dart -d <iOS模拟器UDID>

# 多语言：四语通用设置、全部设置分组、表单、同步错误与播放器按钮，手机 / 平板及大字号
# 使用内存数据，不读取已保存账号或设置
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/localization_native_test.dart -d <iOS模拟器UDID>

# 媒体库封面：拼图不请求媒体库整张封面、设置即时切换、失败回退及四语大字号布局
# 自带回环合成图片服务，不依赖素材服务器，不读取保存的连接
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/library_cover_native_test.dart -d <iOS模拟器UDID>

# 图片缓存：真实回环图片下载、跨尺寸复用、重启离线读取，以及手机 / 平板大字号缓存管理
# 使用合成图片和临时目录，不读取已保存连接
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/artwork_cache_native_test.dart -d <iOS模拟器UDID>

# 夜间模式：深色手机 / 平板布局、大字号、高对比度和真实系统外观切换
# 使用内存合成数据，不读取账号；运行器会恢复模拟器原先的外观
python3 tool/run_night_mode_test.py --device <iOS模拟器UDID>

# 剧集集号显示：手机、平板尺寸、大字号、缺失编号及明确的 0 编号
# 使用内存合成媒体；此项不需要合成服务器或已保存账号
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/episode_number_native_test.dart -d <iOS模拟器UDID>

# 横向实时拖动：手指未松开时检查真实解码帧变化、偏移提示、灵敏度和横竖屏
# 包含原播放器回归及手机 / 平板尺寸、大字号、取消 / 多指 / 媒体切换；后台取消由组件测试覆盖
# 需要上述合成媒体服务器；不读取已保存连接
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/swipe_seek_native_test.dart \
  --dart-define=CAPTURE_PREFIX=horizontal -d <iOS模拟器UDID>

# 播放器主控件切换、左右滑动亮度 / 音量、续播与迟到会话取消
# 需要上述合成媒体服务器；只使用内存测试账号，不加载已保存连接
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/player_controls_native_test.dart -d <iOS模拟器UDID>

# 浏览生命周期、封面回退、分类与收藏
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/browse_native_test.dart \
  --dart-define=TEST_PROTOCOL=jellyfin -d <iOS模拟器UDID>

# 同一浏览流程的 Emby 协议分支
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/browse_native_test.dart \
  --dart-define=TEST_PROTOCOL=emby -d <iOS模拟器UDID>
```

在专用 iOS 模拟器上运行 DLNA 投屏测试前，先启动合成媒体服务器。测试会用回环网络模拟电视，验证未找到设备、重新搜索、电视拒绝播放、视频分段读取和结束投屏。

```sh
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/dlna_native_test.dart -d <iOS模拟器UDID>
```

测试会写入平台安全存储和设置，并在结束清理阶段尝试恢复原连接与设置，建议使用专门的测试模拟器。素材生成在 `.tmp/fixture/`，截图生成在 `docs/verification/`，均不纳入 Git。结束后在服务终端按 Ctrl+C 停止服务。

### Android 系统音量与顶部手势验收

启动合成服务器后，用独立测试包验证系统媒体音量滑杆、实体音量键、横竖屏顶部死区、真实通知 / 控制抽屉，以及切集和退出后音量是否保持不变：

```sh
adb -s <Android设备ID> reverse tcp:5277 tcp:5277
python3 tool/run_system_volume_test.py <Android设备ID>
adb -s <Android设备ID> reverse --remove tcp:5277
```

运行器会临时建立 `5280` 的 ADB forward，如果已有映射会拒绝覆盖；结束时清理这个 forward，并恢复测试前的系统媒体音量。测试只在合成媒体的独立测试包里运行，不读取私人通知内容或账号，也不清理正式应用的数据。测试期间不要操作手机。iOS 模拟器的原生播放器回归测试不验证系统音量的实际变化，iOS 真机音量和蓝牙 / 固定音量输出设备仍需单独验证。

### Android 真机性能采样

Android 14（API 34）模拟器支持 120 Hz，默认按 60 Hz 渲染，但允许前台应用请求更高的刷新率。测试时保持系统默认的最低和最高刷新率，每轮在 Jellume「设置 → 列表」连续滑动四次，用 SurfaceFlinger 记录稳定后的实际帧率。

| 安装顺序 | 测试条件 | 平均帧率 |
| --- | --- | ---: |
| 原版 build 41 | 浏览窗口使用系统默认值 | 59.99 fps |
| Android 14 对照包 | 浏览窗口用 `preferredRefreshRate` 请求 120 Hz | 119.79 fps |
| 重新安装原版 build 41 | 恢复原版窗口行为 | 60.00 fps |

提反馈的用户已在 realme GT6（RMX3800，realme UI 5.0，Android 14）上确认，使用对照包后，浏览时的刷新率恢复到了 120 Hz。上表的帧率来自模拟器测量。

正式版沿用对照包的实现。在 Android 14 上，浏览窗口在前台获得焦点时，会请求当前分辨率支持的最高刷新率。播放会话激活、进入画中画、窗口失焦或应用退到后台时，刷新率交回系统决定。

2026-11-15，在用户指定的手机上用独立的 profile 包复测了 build 8 的浏览界面。测试使用 Android 原生触摸，按 Flutter SurfaceView 的实际呈现时间统计。最终的六轮样本中，媒体库、设置列表和设置详情的滚动帧率约 120 fps，进入设置约 116 fps，返回约 120 fps。这些预热合成场景达到了平均 90 fps 的目标，但首页和转场仍有个别 16–25 ms 的慢帧，还算不上每一帧都达标。系统刷新率设置没有修改，正式版数据也已保留。对照优化没有稳定效果，因此没有保留额外的界面改动。方法、边界和明细见 [PERFORMANCE.md](PERFORMANCE.md#2026-11-15-媒体库与设置页专项复测)。

多架构 APK 在运行时使用设备匹配的原生库，拆分 ABI 主要减少下载和安装包大小，不能代替渲染性能优化。性能数据应在同一台 Android 真机、相同刷新率和系统状态下使用 profile 模式比较，debug 或 iOS 模拟器数据不能代表 Android release 表现。

启动上述合成服务器后执行：

```sh
adb -s <Android设备ID> reverse tcp:5277 tcp:5277
python3 tool/run_android_test.py <Android设备ID> \
  --output .tmp/performance/before.json
python3 tool/performance_report.py .tmp/performance/before.json
adb -s <Android设备ID> reverse --remove tcp:5277
```

运行器先构建并校验 `app.altriayu.jellume.performance` 独立 APK，再用 `--use-application-binary --keep-app-running --no-dds` 启动测试，结束时仅停止测试进程。**个人手机不要直接使用普通 `flutter drive` 命令**：Flutter 可能在构建前缓存旧 APK 的包名，并在结束时卸载该包，删除它的本地数据；仅在 Gradle 中改包名不足以规避这个问题。运行器不会自动卸载测试包，也不清理正式包。

浏览专项使用以下入口，运行前先启动上面的合成服务器，并建立 `5277` 映射。`--native-input` 会临时建立 `5278` 回环手势桥，只在独立测试包处于前台时接受点击和滑动，测试结束后自动清理；测试期间不要操作手机。普通 Flutter 测试手势可能不会触发系统触摸升频，所以不能把它的 60 fps 结果直接当成真机触摸表现。profile 构建也会强制重新合并 JNI，并核对 APK 和本次编译的 Dart Build ID 是否一致。

```sh
python3 tool/run_android_test.py <Android设备ID> \
  --target integration_test/browsing_performance_test.dart --native-input \
  --output .tmp/performance/browsing.json \
  --surface-timings .tmp/performance/browsing-surface.json
python3 tool/performance_report.py \
  .tmp/performance/browsing.json .tmp/performance/browsing-surface.json
python3 -B -m unittest discover -s tool -p test_performance_tools.py
```

实际呈现采样会轮询 SurfaceFlinger 的 128 帧环形记录并去重。目前的原生触摸边界解析已经在本轮 HyperOS 的 `MIUIInput` 日志上验证过；如果其他系统没有这份日志，新采样会报告无效，不能把包含命令等待间隔的原始数据和这份结果按同一标准比较。Flutter UI / raster 耗时与实际呈现帧率会分开报告，静止页面不要求持续绘制 90 帧。

默认完整流程使用内存合成连接，记录首页和网格滚动、标签切换、搜索、详情往返、播放控件显示 / 隐藏及每秒 30 条密集弹幕，同时记录进程 RSS、图片缓存、首个视频帧等待和 mpv 解码掉帧计数。采样使用 `fullyLive` 帧调度，拖动按设备报告刷新率发送；UI / raster 数组可分别按 60 Hz（16.67 ms）和 120 Hz（8.33 ms）分析，不能当作实际屏幕 FPS 或视频解码帧率。系统的自适应刷新率仍可能改变呈现节奏。

优化后用相同命令保存为 `.tmp/performance/after.json`，然后将两个路径一起传给 `tool/performance_report.py`。只有滚动时使用 `--target integration_test/scroll_performance_test.dart`。`--define PERF_GLASS_DIAGNOSTICS=true` 额外采集关闭折射的诊断对照，`--define TRACE_SCROLL=true` 保存滚动时间线；比较时两次参数必须一致。测试地址默认通过 adb reverse 访问开发机回环地址，可用 `--define TEST_SERVER_URL=<合成服务地址>` 改写。

截图应单独运行滚动入口，追加 `--define CAPTURE_RENDERING=true --define CAPTURE_PREFIX=android-after`，产物为 `docs/verification/android-after-library.png` 和 `android-after-home-rows.png`。Android 截图表面转换会影响后续渲染，因此运行器禁止在完整性能流程中开启该截图选项。

在 Android 上验证原生画面、缓存边界和侧边手势返回：

```sh
python3 tool/run_android_test.py <Android设备ID> --mode debug \
  --target integration_test/rendering_native_test.dart

# 需合成服务器和 adb reverse；覆盖播放切换、横竖屏与手势
python3 tool/run_android_test.py <Android设备ID> --mode debug \
  --target integration_test/player_controls_native_test.dart \
  --define CAPTURE_PREFIX=android-player

# 需合成服务器及 5277 的 adb reverse；核验独立测试 APK 后操作系统通知栏和小窗
# 额外临时监听本机 127.0.0.1:5278，退出时移除对应的 reverse 映射
# 需 Pillow；仅保存合成视频小窗区域，HyperOS 菜单按已验证位置操作
.tmp/venv/bin/python tool/run_playback_window_test.py <Android设备ID>
```

### 添加服务器抽屉的 120 Hz 实测

本地玻璃库 `1.20.0+jellume.3` 在大面板上保留一次原生高斯模糊，在折射着色器内采样第二层磨砂。在 Android 上打开或关闭抽屉时，服务器列表和底栏会临时共用一张页面快照，滑动期间，表单和边缘折射继续渲染。打开、关闭或拖动回弹结束时，页面恢复实时绘制。

2026-12-01 在 1080 × 2400、120 Hz 的 Android 15 ARM64 模拟器上，用五个内存中生成的连接和独立 profile 包复测了「添加服务器」。帧率由 SurfaceFlinger 统计，计算范围是从点击到路由动画结束之间的实际呈现时间。预热后，旧版打开和关闭的平均帧率分别为 76.60 和 78.20 fps。新版分两次独立启动，每次各测五轮，打开为 119.82–119.96 fps，关闭为 119.79–119.99 fps。新版首次打开的帧率为 84.32 和 100.11 fps。预热后的呈现帧间隔 P99 仍在 13.57–13.75 ms（打开）和 16.63–19.13 ms（关闭），超过了 120 Hz 对应的 8.33 ms 预算。真机帧率仍待实测。

复测只需要一台专用 Android 设备，测试数据由内存提供。

```sh
python3 tool/run_android_test.py <Android设备ID> --mode profile \
  --target integration_test/sheet_performance_test.dart \
  --output .tmp/performance/sheet.json \
  --surface-timings .tmp/performance/sheet-surface.json
python3 tool/performance_report.py .tmp/performance/sheet.json .tmp/performance/sheet-surface.json
```

## 项目结构

| 路径 | 职责 |
| --- | --- |
| `lib/main.dart` | 应用初始化与导航外壳 |
| `lib/core/` | 模型、API、请求取消、分页、持久状态和列表表达 |
| `lib/ui/` | 页面、导航、玻璃组件和生命周期协调 |
| `lib/l10n/` | 四语文案、占位参数、系统语言解析和 Flutter 本地化委托 |
| `lib/player/` | 播放会话、媒体协商、控件与弹幕 |
| `lib/sync/` | 加密格式、WebDAV 条件读写与连接合并 |
| `lib/ui/components.dart`、`lib/ui/theme.dart`、`lib/ui/playback_glass.dart` | 浏览页的玻璃材质和播放器原版控件。播放器使用 `shaders/liquid_glass.frag`，浏览页的着色器由 `liquid_glass_widgets` 提供 |
| `test/` | 单元和组件测试、测试 API |
| `integration_test/`、`test_driver/` | 原生集成流程与截图驱动 |
| `tool/` | 合成素材生成与测试 HTTP 服务 |
| `android/`、`ios/`、`web/` | 平台工程与必要资源 |

## 数据与安全

媒体令牌、连接资料和设备身份使用平台安全存储；一般设置存入 SharedPreferences。媒体密码只用于登录，不持久化；WebDAV 密码与加密口令只保留在当前同步页面。

请求保留反向代理路径前缀和系统 TLS 校验，媒体 API 拒绝携带凭据跨域重定向，外部媒体资源不自动附加本站令牌。同步采用 PBKDF2-SHA256（600000 次）与 AES-256-GCM，并通过强 ETag 条件写入避免覆盖并发变更；它同步的是服务器连接，不是媒体文件。

图片浏览和海报导出都通过请求头向同源媒体服务器认证，图片缓存按账号和凭据摘要隔离。API、字幕和导出请求复用账号的 HTTP 客户端，图片缓存复用自己的 HTTP 客户端。取消一个页面的请求不会影响其他页面。交给原生播放器的同源直连或转码 URL 中，有一部分带有令牌，排查问题时不要记录或分享完整的播放地址。

iOS 正式构建使用本机的签名团队配置。同步功能使用独立的 AES 实现，应用在 Info.plist 中声明使用非豁免加密，分发地区和出口合规沿用发布流程。CocoaPods 只在 Debug 和 Profile 中链接集成测试插件。Android 使用本仓库锁定的 Flutter 工具链和 Gradle 兼容配置，调试帧率实验只在 debug 变体中启用。

## 仓库维护

维护约束见 [AGENTS.md](AGENTS.md)。Git 保留源码、测试、构建脚本、必要资源、依赖锁文件和根目录说明；`.gitattributes` 统一文本换行并保留 Windows 批处理脚本的 CRLF。

`.gitignore` 排除构建缓存、本机配置、密钥、`.tmp/` 测试素材、`docs/` 本地验收资料和 `releases/` 发布产物。这些文件不会随克隆提供，克隆后无需预先创建；新结论和维护必需信息应更新到受版本控制的说明中。

多语言文案以 `lib/l10n/catalog.dart` 中的简体中文模板为键，三列依次为英语、繁体中文、日语；新增文案须同时补齐三列，并保留 `{0}` 等参数编号。显示时使用当前 `BuildContext` 的本地化资源，异步错误保留原始对象到渲染时翻译，不翻译持久设置值或 API 协议字段。语言选择不包含在 WebDAV 服务器连接同步中。
