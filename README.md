# MyJellyfinClient Mobile

把私人媒体库带到手机上：连接 Jellyfin / Emby，浏览电影与剧集，继续上次的观看进度，在玻璃风格界面中完成选片与播放。

MyJellyfinClient Mobile 是基于 Flutter 开发的独立移动客户端，面向 iOS 与 Android，使用 media_kit / mpv 提供原生播放能力。项目参考桌面版 `MyJellyfinClient`，将媒体浏览、播放控制、弹幕和加密连接同步适配到触控界面，并提供手机与平板两种导航布局。

本应用需要连接你已有的 Jellyfin / Emby 服务器。媒体内容、账号权限和服务端能力由所连接的服务器提供，应用默认不含媒体资源、演示服务器或预置账号。运行和构建不依赖相邻桌面项目，也不会读取桌面版保存的账号。

**项目仍在持续实现中，尚未完成桌面版全部功能与视觉效果的移动适配。** 已有入口或代码不代表通过完整验收。

## 主要功能

### 服务器连接与切换

- 支持 Jellyfin 与 Emby 登录，保存多个服务器连接并切换使用。
- 提供连接新增、编辑、删除和长按排序，使用独立设备身份。
- 支持带路径前缀的反向代理部署，连接信息保存在本机平台安全存储中。

### 浏览、搜索与收藏

- 首页展示轮播推荐、媒体库入口、继续观看、接下来和最新内容。
- 媒体库支持分页浏览、收藏、类型与风格、标签、组合筛选和排序。
- 在当前服务器内搜索，查看观看记录，并管理媒体收藏。
- 详情页展示电影与剧集介绍、季集、演职人员和类似作品，以及可用媒体版本、轨道与文件信息。

### 原生视频播放

- 使用 media_kit / mpv 播放，支持从上次位置继续观看，并向服务器回传播放进度。
- 提供横竖屏播放、倍速、音量、音轨与字幕选择、章节跳转和相邻剧集切换。
- 根据服务器返回的媒体信息协商播放方式，并提供媒体版本与码率选择。

具体可播放格式与表现取决于设备、原生解码能力及服务器提供的媒体源；不同编解码、字幕和转码场景仍需实测。

### 弹幕与连接同步

- 弹幕支持服务器插件、自定义匹配与搜索 API，以及 XML / JSON 文件导入。
- 可调整弹幕显示区域、透明度、字号、时长与时间偏移；外部来源需要自行配置。
- 通过 WebDAV 加密同步服务器连接，导入前预览合并结果，使用条件写入处理并发冲突。
- 同步密文格式与桌面参考项目兼容；同步对象为服务器连接，不包含媒体文件或完整应用设置。

### 移动界面与个性化

- 手机采用底部导航，平板采用侧栏，页面适配触控、SafeArea 和键盘输入。
- 玻璃面板结合背景模糊、高光、描边与 shader 折射；不支持相关 shader 的后端提供回退效果。
- 提供主题强调色、媒体卡片信息、播放操作和弹幕显示等设置，相关能力仍在逐项完善。

## 开始使用

1. 按下方说明构建并启动应用，在服务器页面选择“添加服务器”。
2. 选择 Jellyfin 或 Emby，填写服务器地址和账号；反向代理地址需包含实际路径前缀。
3. 登录后从首页选择媒体库，或通过搜索找到电影、剧集，进入详情开始播放。
4. 在播放页面调整音轨、字幕和倍速；退出播放时回传进度，之后可从“继续观看”接着播放。
5. 如需弹幕或跨设备连接同步，在对应设置中配置来源或 WebDAV 目录。

## 当前状态与限制

本地文件、网络链接和 IPTV 仍是占位入口。播放器缓存与会话切换、字幕匹配和记忆、弹幕边界、部分设置映射及视觉细节仍需完善。设置中的版本查询针对桌面参考项目，不是移动版自动更新服务。

已有合成服务器下的 iOS 原生流程验证及 Android release 安装、启动记录；真实 Jellyfin / Emby 部署兼容、Android 完整功能流程、真机解码、HDR、性能和 WebDAV 原生全流程需要独立验证。`web/` 是保留的平台工程，不代表 Web 播放和功能兼容已验收。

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
storeFile=../.signing/myjellyfin-mobile-release.jks
storePassword=REPLACE_WITH_LOCAL_SECRET
keyAlias=REPLACE_WITH_KEY_ALIAS
keyPassword=REPLACE_WITH_LOCAL_SECRET
```

`storeFile` 相对 `android/` 解析；示例要求对应密钥已存在。此文件、密钥和密码不得提交。已发布应用的后续更新必须沿用原签名，密钥和配置应单独备份。

```sh
flutter build apk --release
```

默认产物为 `build/app/outputs/flutter-apk/app-release.apk`。仓库不提供预编译安装包。

各平台构建和原生集成测试应串行执行，避免共享生成文件互相覆盖。iOS 集成测试之后构建 Android release 时，使用完整发布命令重新生成插件注册文件，不复用 `--no-pub` 留下的测试插件配置。修改原生依赖或混淆规则后需重新验证 release 包，debug 构建不能代替此项检查。

## 验证

基础检查在项目根目录运行：

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug
```

最近一次仓库整理时，上述检查通过，单元和组件测试共 22 项。构建成功只证明对应目标可构建，不代表真机或实际服务器验收完成。

### 原生集成测试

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

## 项目结构

| 路径 | 职责 |
| --- | --- |
| `lib/main.dart` | 应用初始化与导航外壳 |
| `lib/core/` | 模型、API、请求取消、分页、持久状态和列表表达 |
| `lib/ui/` | 页面、导航、玻璃组件和生命周期协调 |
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
