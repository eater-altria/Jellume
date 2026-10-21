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

- 首页展示轮播推荐、媒体库入口、继续观看、接下来和最新内容。
- 媒体库支持分页浏览、收藏、类型与风格、标签、组合筛选和排序。
- 在当前服务器内搜索，查看观看记录，并管理媒体收藏。
- 详情页展示电影与剧集介绍、季集、演职人员和类似作品，以及可用媒体版本、轨道与文件信息。

剧集卡片、详情与播放标题按服务器返回的季 / 集号显示，兼容整数和整数字符串；缺失或无效编号时省略对应编号，不再默认显示为第 0 集。服务器明确返回的 0 编号仍保留，不根据观看进度猜测集数。

### 原生视频播放

- 使用 media_kit / mpv 播放，支持从上次位置继续观看，并向服务器回传播放进度。
- 提供横竖屏播放、倍速、音量、音轨与字幕选择、章节跳转和相邻剧集切换。
- 根据服务器返回的媒体信息协商播放方式，并提供媒体版本与码率选择。

播放器主控件提供“上一个视频 / 下一个视频”，与“显示上一个 / 下一个视频按钮”设置联动。所有操作按钮保持同一行，进度条在上方；窄屏按钮超出可用宽度时横向滑动，不换行或缩小点击区域。选季播放沿用当季列表；从单集入口进入时自动读取所属剧集的服务端列表，按返回顺序切换，首尾按钮禁用，列表失败可在更多播放设置中重试。独立电影未提供播放列表时不显示切换按钮。切换保留横竖屏、画面模式、倍速、音量与应用亮度，回传旧视频进度并取消旧会话请求。

视频画面左半边上下滑动调节应用亮度（5%–100%），右半边调节播放器音量（0%–100%，开启音量增强时上限 150%），画面显示当前百分比。退出播放恢复进入时的应用亮度状态；手势不写入设置，原来的单击、双击和长按倍速继续可用。

具体可播放格式与表现取决于设备、原生解码能力及服务器提供的媒体源；不同编解码、字幕和转码场景仍需实测。

### 弹幕与连接同步

- 弹幕支持服务器插件、自定义匹配与搜索 API，以及 XML / JSON 文件导入。
- 可调整弹幕显示区域、透明度、字号、时长与时间偏移；外部来源需要自行配置。
- 通过 WebDAV 加密同步服务器连接，导入前预览合并结果，使用条件写入处理并发冲突。
- 同步密文格式与桌面参考项目兼容；同步对象为服务器连接，不包含媒体文件或完整应用设置。

### 移动界面与个性化

- 手机采用底部导航，平板采用侧栏，页面适配触控、SafeArea 和键盘输入。
- 玻璃面板结合背景模糊、高光、描边与 shader 折射；不支持相关 shader 的后端提供回退效果。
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

本地文件、网络链接和 IPTV 仍是占位入口。播放器缓存与会话切换、字幕匹配和记忆、弹幕边界、部分设置映射及视觉细节仍需完善。设置中的版本查询针对桌面参考项目，不是移动版自动更新服务。

播放画面支持横向拖动实时快进 / 快退：向右前进、向左后退，拖动期间持续跳转真实视频并显示相对起点的 `+n 秒` / `-n 秒` 和目标时间，松手立即提交最终位置，保留原来的播放 / 暂停状态。设置 → 手势 → 横向拖动灵敏度默认 120 秒/屏宽，可调 30–300 秒/屏宽，数值越大，同样距离跳转越远；手机、平板和横竖屏按实际播放区域宽度换算，并限制在视频起止位置。纵向亮度 / 音量、点击和长按倍速手势保留，进度条和按钮独立接收触摸。

实时跳转采用 80 ms 间隔和最新目标合并，避免慢解码时堆积旧位置；画面更新仍受网络、转码和实际解码速度限制。未知时长、尚未就绪或失败的媒体不启用横向跳转。系统取消触摸、多指、进入后台、尺寸变化和媒体切换会丢弃尚未执行的请求；已应用的跳转保留在实际播放位置。

播放器下拉通知栏等暂时失去焦点的场景继续播放，真正进入后台时暂停。支持系统画中画的 Android 8.0 及以上设备可点击播放器工具栏的“小窗播放”手动进入系统小窗；返回桌面不会自动进入。小窗隐藏播放器控件与弹幕，保留系统播放 / 暂停、关闭和返回全屏操作，关闭小窗或 Activity 不再可见时暂停，回到应用后由用户手动恢复。系统需允许此应用使用画中画；不支持时不显示入口。当前未实现 iOS 系统画中画。

SenPlayer 对齐依据为桌面参考项目的源码和其 SenPlayer 6.2.2 连接记录，范围是已知连接及 API 鉴权协议；不能据此宣称复刻 SenPlayer 的全部网络行为。参考项目未实现的 `System/Ext/ServerDomains` 备用线路同步本版同样未实现；媒体、封面和字幕继续使用现有移动端链路及实际 mpv 能力协商，外部资源不追加服务器凭据。TLS、真实服务器限制、真机解码及完整 SenPlayer 行为仍需独立验证。

已有合成服务器下的 iOS 原生流程验证及 Android release 安装、启动记录；真实 Jellyfin / Emby 部署兼容、Android 完整功能流程、真机解码、HDR、性能和 WebDAV 原生全流程需要独立验证。`web/` 是保留的平台工程，不代表 Web 播放和功能兼容已验收。

首页媒体分区已改为按可见区域懒加载，保留各行横向滚动位置；内容面板复用已模糊的背景，避免整条长列表再次进行背景模糊与折射。导航、弹层和播放控件仍保留原玻璃效果。封面按显示区域和设备像素比解码，保持原图比例及 cover / contain 行为，减少小卡片使用大图的内存与纹理开销。2026-10-19 已补充 SM8750 / Android 17 真机 profile 采样，范围、数据和仍存在的慢帧见 [PERFORMANCE.md](PERFORMANCE.md)，不能外推到所有设备和媒体源。

交互时进一步复用主题、玻璃滤镜与首页轮播媒体快照：普通设置变化不再重建整套主题，搜索输入仅更新输入区域，媒体结果仍按原来的 450 ms 防抖查询。滤镜在圆角物理尺寸或 shader 程序变化时重建，动态背景、模糊强度、折射、阴影及布局保持原有逻辑。带阴影的玻璃卡片仍独立处理背景；原生像素检查确认直接共享这些卡片的背景输入会改变阴影，不能仅凭主机组件测试采用该方案。

“设置 → 列表 → 媒体库封面 → 封面来源”提供两个互斥选项，默认“服务器封面”；选择“库内封面拼图”后，“我的媒体”中的媒体库入口直接使用已加载的库内影视封面拼接，不请求媒体库整张封面。拼图按已有列表顺序取最多 4 张可用且不重复的封面，等宽铺满卡片，不旋转或重叠；统一底部渐变与标题，复用图片缓存；库内数据到达后自动更新，空库或没有可用封面时显示名称与分类图标。服务器模式保留加载中、缺图和失败时的拼图回退；关闭“显示预览图片”时两种模式均不加载图片。该设置立即生效并持久保存，不改变影视条目本身的封面 / 章节图偏好。

影视库图片使用两级缓存：Flutter 按显示尺寸保留解码图片，本地磁盘按需缓存海报、背景、演员头像、章节预览图和 LOGO 的原始响应，同一图片的不同解码尺寸共用磁盘文件。相同请求合并，最多同时下载 4 张图片；单张最多 20 MiB。磁盘上限为 512 MiB / 10000 项，启动首次访问及使用期间定期检查，30 天未使用的图片删除；超限时结合最近使用时间和衰减后的访问频率排序，清理至上限的 80%，避免频繁触发淘汰。界面重建和一分钟内重复展示不重复累计频次。应用未运行时不执行后台定时清理，系统也可能回收应用缓存。

“设置 → 列表 → 图片缓存”可查看图片数、占用和清空。清空会阻止此前的下载重新写回；服务器、账号及令牌变化使用独立缓存键，文件名和索引不保存原始地址或令牌。图片 tag、URL 或请求尺寸变化会生成新缓存；磁盘命中超过 7 天时先显示本地图片，再后台尝试刷新（失败保留本地，5 分钟内不重复尝试）。已解码的内存图片会在重新加载时使用更新内容；本功能不等于离线媒体库，未访问过的图片和媒体元数据仍需网络。缓存损坏会失效重试，磁盘不可用时仍尝试在线加载；仅允许同源图片重定向，外部图片不追加媒体服务器鉴权。

密集弹幕现在复用文字排版，并将可见文字及阴影按设备像素比缓存；排版最多 1024 项，纹理最多 24 MiB，超长文本回退到矢量绘制，退出和替换弹幕时释放资源。Android 页面转场使用支持快照及预测返回的 Flutter 转场，减少动画期间重复绘制玻璃页面；仍有首次进入详情等短暂慢帧，不承诺全程 120 fps。

## 产品标识

产品名称为 **Jellume**，Dart 包名为 `jellume`，Android applicationId / namespace 与 iOS Bundle ID 均为 `app.altriayu.jellume`，iOS 测试包为 `app.altriayu.jellume.RunnerTests`。Web 工程的标题和安装名称也使用 Jellume。

更换包标识后，系统将其视为独立应用，不能直接覆盖旧包，也不会自动迁移旧包的安全存储、连接与设置。需要保留连接时，可在旧版通过 WebDAV 加密同步，再在 Jellume 中预览确认导入；普通设置仍需重新配置。现有本机签名密钥和 `android/key.properties` 不因品牌改名而重命名或替换，下面的密钥路径仅为新配置示例。

应用品牌与连接兼容标识分别维护：已验证的 `SenPlayer/6.2.2` 请求标识继续保留；WebDAV 文件名 `myjellyfinclient-servers-v1.json`、格式标记和加密 AAD 保持兼容。桌面参考项目名称、目录和 GitHub 更新地址仍指向原项目。正式 Logo 采用方案 A 的蓝紫玻璃 j，主图位于 `assets/branding/jellume-icon.png`；已接入 Android（含自适应图标）、iOS 与 Web 图标。

## 开发环境

- 当前本机验证使用 Flutter **3.44.2**、Dart **3.12.2**；`pubspec.yaml` 要求 Dart `^3.12.2`。
- iOS 开发需要 macOS、Xcode、iOS Simulator，以及 CocoaPods（当前视频插件仍有 CocoaPods 依赖）。真机运行还需配置开发团队和签名。
- Android 开发需要 Android SDK 与 JDK 17；Gradle Wrapper 已纳入仓库，版本由项目配置管理。
- 合成集成测试另外需要 Node.js、Python 3、Pillow 和带 libx264 编码器的 ffmpeg；部分单元测试也使用 Node.js 校验加密互操作。

先确认 Flutter 环境与目标设备：

```sh
flutter doctor -v
flutter pub get
flutter devices
flutter run -d <设备ID>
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
flutter build apk --debug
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
flutter build apk --release --target-platform android-arm64
```

默认产物为 `build/app/outputs/flutter-apk/app-release.apk`。release 配置只打包 ARMv8（`arm64-v8a`），不支持 32 位 ARM 或 x86 Android 设备；debug / profile 保留其他架构的测试能力。命令中的 `--target-platform android-arm64` 同时避免编译无用的 Dart AOT 架构。仓库不提供预编译安装包。

发布变体还会排除插件携带的其他 ABI 原生库；仅传入 `--target-platform` 不足以约束这些依赖。2026-10-19 的 release 构建已检查 APK 内只有 `lib/arm64-v8a/`，包含 Flutter AOT、引擎及 mpv 库；本次没有连接 Android 设备，未复验安装、启动或真机帧率。

各平台构建和原生集成测试应串行执行，避免共享生成文件互相覆盖。iOS 集成测试之后构建 Android release 时，使用完整发布命令重新生成插件注册文件，不复用 `--no-pub` 留下的测试插件配置。修改原生依赖或混淆规则后需重新验证 release 包，debug 构建不能代替此项检查。

## 验证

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

保持服务运行，在另一个终端依次执行：

```sh
# 登录、首页、分页、详情、解码、播放控件和进度回传
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/app_test.dart -d <iOS模拟器UDID>

# 两种协议的固定 SenPlayer 标识、登录顺序与通用设置（含大字号）
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/client_identity_native_test.dart -d <iOS模拟器UDID>

# 玻璃滤镜复用、动态背景、圆角/像素比更新与高对比度往返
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

测试会写入平台安全存储和设置，并在结束清理阶段尝试恢复原连接与设置，建议使用专门的测试模拟器。素材生成在 `.tmp/fixture/`，截图生成在 `docs/verification/`，均不纳入 Git。结束后在服务终端按 Ctrl+C 停止服务。

### Android 真机性能采样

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

默认完整流程使用内存合成连接，记录首页和网格滚动、标签切换、搜索、详情往返、播放控件显示 / 隐藏及每秒 30 条密集弹幕，同时记录进程 RSS、图片缓存、首个视频帧等待和 mpv 解码掉帧计数。采样使用 `fullyLive` 帧调度，拖动按设备报告刷新率发送；UI / raster 数组可分别按 60 Hz（16.67 ms）和 120 Hz（8.33 ms）分析，不能当作实际屏幕 FPS 或视频解码帧率。系统的自适应刷新率仍可能改变呈现节奏。

优化后用相同命令保存为 `.tmp/performance/after.json`，然后将两个路径一起传给 `tool/performance_report.py`。只有滚动时使用 `--target integration_test/scroll_performance_test.dart`。`--define PERF_GLASS_DIAGNOSTICS=true` 额外采集关闭折射的诊断对照，`--define TRACE_SCROLL=true` 保存滚动时间线；比较时两次参数必须一致。测试地址默认通过 adb reverse 访问开发机回环地址，可用 `--define TEST_SERVER_URL=<合成服务地址>` 改写。

截图应单独运行滚动入口，追加 `--define CAPTURE_RENDERING=true --define CAPTURE_PREFIX=android-after`，产物为 `docs/verification/android-after-library.png` 和 `android-after-home-rows.png`。Android 截图表面转换会影响后续渲染，因此运行器禁止在完整性能流程中开启该截图选项。

原生画面、缓存边界与预测返回回归：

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

## 项目结构

| 路径 | 职责 |
| --- | --- |
| `lib/main.dart` | 应用初始化与导航外壳 |
| `lib/core/` | 模型、API、请求取消、分页、持久状态和列表表达 |
| `lib/ui/` | 页面、导航、玻璃组件和生命周期协调 |
| `lib/l10n/` | 四语文案、占位参数、系统语言解析和 Flutter 本地化委托 |
| `lib/player/` | 播放会话、媒体协商、控件与弹幕 |
| `lib/sync/` | 加密格式、WebDAV 条件读写与连接合并 |
| `shaders/` | 玻璃背景 shader；不支持的后端使用模糊、高光和描边回退 |
| `test/` | 单元和组件测试、测试 API |
| `integration_test/`、`test_driver/` | 原生集成流程与截图驱动 |
| `tool/` | 合成素材生成与测试 HTTP 服务 |
| `android/`、`ios/`、`web/` | 平台工程与必要资源 |

## 数据与安全

媒体令牌、连接资料和设备身份使用平台安全存储；一般设置存入 SharedPreferences。媒体密码只用于登录，不持久化；WebDAV 密码与加密口令只保留在当前同步页面。

请求保留反向代理路径前缀和系统 TLS 校验，媒体 API 拒绝携带凭据跨域重定向，外部媒体资源不自动附加本站令牌。同步采用 PBKDF2-SHA256（600000 次）与 AES-256-GCM，并通过强 ETag 条件写入避免覆盖并发变更；它同步的是服务器连接，不是媒体文件。

## 仓库维护

维护约束见 [AGENTS.md](AGENTS.md)。Git 保留源码、测试、构建脚本、必要资源、依赖锁文件和根目录说明；`.gitattributes` 统一文本换行并保留 Windows 批处理脚本的 CRLF。

`.gitignore` 排除构建缓存、本机配置、密钥、`.tmp/` 测试素材、`docs/` 本地验收资料和 `releases/` 发布产物。这些文件不会随克隆提供，克隆后无需预先创建；新结论和维护必需信息应更新到受版本控制的说明中。

多语言文案以 `lib/l10n/catalog.dart` 中的简体中文模板为键，三列依次为英语、繁体中文、日语；新增文案须同时补齐三列，并保留 `{0}` 等参数编号。显示时使用当前 `BuildContext` 的本地化资源，异步错误保留原始对象到渲染时翻译，不翻译持久设置值或 API 协议字段。语言选择不包含在 WebDAV 服务器连接同步中。
