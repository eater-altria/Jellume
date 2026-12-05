<p align="center">
  <img src="assets/branding/jellume-icon.png" alt="Jellume 应用图标" width="96">
</p>

<h1 align="center">Jellume</h1>

<p align="center">
  随时在手机或平板上观看你的 Jellyfin 和 Emby 媒体库。
</p>

<p align="center">
  <a href="https://github.com/eater-altria/Jellume/releases/latest"><strong>下载 Android APK</strong></a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#开始使用">开始使用</a> ·
  <a href="#开发与构建">开发与构建</a>
</p>

## 界面预览

| 首页 | 服务器 | 观看记录 | 设置 |
| :---: | :---: | :---: | :---: |
| ![Jellume 首页的精选推荐与继续观看](assets/readme/home.jpg) | ![Jellume 的 Jellyfin 和 Emby 连接列表](assets/readme/servers.jpg) | ![Jellume 的观看记录与已看状态](assets/readme/history.jpg) | ![Jellume 的分类设置页](assets/readme/settings.jpg) |

## 开始使用

Jellume 是免费的 iOS 和 Android 客户端，用 Flutter 开发，通过 media_kit / mpv 播放。使用前请准备自己的 Jellyfin 或 Emby 服务器和账号。移动端可以独立运行和构建，不依赖桌面参考项目。

1. 打开「服务器 → 添加服务器」，选择 Jellyfin 或 Emby。
2. 输入服务器地址并登录。使用反向代理时，地址需要保留部署路径前缀。
3. 从首页的「继续观看」、媒体库或搜索结果进入详情页，即可播放。

### 功能一览

| 功能 | 支持内容 |
| --- | --- |
| 媒体库 | 在多个服务器间切换，按类型、风格或标签筛选媒体，管理收藏和观看状态。在影视库中打开「更多操作 → 导出海报长图」，可按指定部数导出 JPEG 或 PNG。 |
| 播放 | 支持续播、同步播放进度、切换媒体版本与码率、倍速、章节、音轨、字幕和切集。直接播放原片时，即使服务器为同一轨道提供了字幕提取地址，也能切换内嵌字幕轨。 |
| 手势与小窗 | 横向滑动快进或快退，在左、右半屏上下滑动分别调节亮度和系统媒体音量。Android 8.0 及以上且支持画中画的设备可以手动开启小窗。 |
| 弹幕与界面 | 通过服务器插件、自定义 API 或 XML / JSON 文件载入弹幕。手机使用底部导航，平板使用侧栏。支持简体中文、繁体中文、日语、英语和深浅主题，开启高对比度模式时会自动回退玻璃效果。 |

### DLNA 投屏

DLNA 投屏发送只在 Android 和 iOS 移动端提供。

横屏播放时，点「更多播放设置」和「横竖屏切换」之间的投屏图标，选择同一局域网内已开启 DLNA 接收的电视。原片由手机中转，投屏期间请保持播放器在前台。中途投屏时，手机会等电视开始播放后再发送跳转指令，并读回播放位置确认。如果电视一直无法确认跳转，手机会保留投屏前的进度。

投屏页显示的是电视返回的播放位置。点「结束投屏」时，手机会先读取电视的最终位置，再停止投屏，然后把本地播放器定位到同一位置并保持暂停，点播放就能继续。如果用电视遥控器停止播放，或电视断线导致无法读取位置，本地会使用最近一次确认过的进度。播放进度会沿用当前媒体账号的播放会话回传。

DLNA 投屏只发送选中的原片，电视需要支持原片的封装格式和编码。手机本地选中的外挂字幕和弹幕不会随投屏一起发送。Apple TV 可以通过支持 DLNA 接收的 tvOS 应用尝试投屏，例如 8player。iOS 真机要发现电视，需要本地网络权限和 Apple 批准的组播签名授权。[8player 的 tvOS 功能说明](https://08software.com/8player)

小米电视 6 至尊版的内置接收端返回控制响应后会直接断开连接，即使响应头里没有注明。复用 HTTP 连接时，五组实机查询的第二条指令都失败了。改成每条 AVTransport 指令单独建连接后，用应用代码连续查询十次都成功了。两次合成 MP4 测试都能正常起播，接收端都没有请求外挂 SRT。投屏失败时，手机上会显示控制阶段、HTTP / UPnP 状态码或视频请求次数，方便排查问题。

### 连接同步与隐私

在「设置 → 云端备份」中，可以手动备份或恢复服务器连接和全部应用设置（包含通用、列表、播放、播放界面、手势、视频、音频、字幕和弹幕设置）。iPhone 和 iPad 默认使用 iCloud，也可以改用 Google Drive 或 WebDAV；Android 默认使用 Google Drive，也可以改用 WebDAV，应用会记住这个选择。跨平台换机时，可以在两台设备上选择相同的 Google Drive 或 WebDAV，并使用同一个加密口令。恢复不含应用设置的旧备份时，会只合并服务器连接并保留本机设置。

iCloud 会把加密快照保存在用户的 CloudKit 私有数据库中，用记录版本检查并发更新。Google Drive 使用应用专属的隐藏目录 `appDataFolder`，每次手动备份都会新增一份快照。恢复时可以按时间选择，多台设备同时上传的快照也能分别找回。WebDAV 使用与桌面客户端兼容的 `myjellyfinclient-servers-v1.json` 文件，并通过强 ETag 条件写入防止并发覆盖。各存储位置共用 PBKDF2-SHA256（600,000 次迭代）和 AES-256-GCM 密文格式。

开发和发行配置：

- iCloud 的容器标识为 `iCloud.app.altriayu.jellume`。在 Apple Developer 中将它关联到 Runner 的 App ID，并更新签名描述文件。首次发布前，把 `ServerBackup` 记录类型和它的 `snapshot`（Asset）字段部署到 CloudKit 生产环境。
- Google Drive 需要在同一个 Google Cloud 项目中启用 Drive API，并配置 OAuth 同意页面和 `drive.appdata` 范围。为 Android 自发行版和 Play 版分别登记包名和实际安装签名的 SHA-1。为 iOS 的 `app.altriayu.jellume` 创建 OAuth 客户端，把客户端 ID 和反向 URL Scheme 填入 `ios/Flutter/GoogleDrive.xcconfig` 中的 `JELLUME_GOOGLE_IOS_CLIENT_ID` 和 `JELLUME_GOOGLE_IOS_URL_SCHEME`。这些字段都是公开标识，不需要客户端密钥。

确认恢复后，应用会检查连接能否读取媒体库。新设备可以直接使用快照中仍然有效的令牌。如果服务器返回 HTTP 401，可以选择「登录为本机设备」，输入密码，用新的设备标识建立独立会话。再次恢复同一服务器和账号时，应用会保留本机独立登录的凭据。

连接、令牌和设备身份保存在平台安全存储中，一般设置使用 SharedPreferences。媒体登录密码、WebDAV 密码和加密口令都不会保存在本地。客户端保留系统 TLS 校验，请求外部资源时不会附带媒体服务器凭据。部分同源播放地址包含令牌，请勿分享完整地址。

### 当前限制

Jellume 的 App ID 已绑定 `iCloud.app.altriayu.jellume`，开发和生产环境都已部署 `ServerBackup.snapshot`（Asset），iOS Google OAuth 客户端和回调 URL 也已配置。完整的 iOS 真机签名还要等 Apple 为这个应用批准原有的 DLNA 组播权限。云端备份上线前，还需要用测试账号在两台设备上实际验证授权、备份和恢复。

桌面版的功能和界面仍在逐项适配。本地文件播放、网络链接播放、IPTV、iOS 画中画和备用线路同步尚未实现。连接请求沿用 `SenPlayer/6.2.2` 标识。播放器缓存与会话切换、字幕匹配和记忆、弹幕边界处理以及部分设置还需要完善。真实服务器兼容性、真机解码、HDR、性能以及原生环境的 WebDAV 完整流程需要单独验证，Web 播放尚未验收。

### Android TV 预览

Android TV 默认使用轻量渲染。浏览界面和播放控件使用带细描边的静态底色，详情页保留主图，背景使用静态渐变。页面、菜单和弹窗直接切换，首页轮播用遥控器手动切换。

服务器页、媒体页、设置和应用内弹窗共用同一套电视端纵向滚动方式。按上下方向键时，焦点会移到附近可选的控件，遇到长简介、图片或列表的空档时会分段滚动。如果滚动区域里暂时没有可见控件，就用区域边框标出焦点。

Direct 提供 ARM64 和 ARMv7 安装包，安装后可以从 Android TV 或 Google TV 主屏幕打开 Jellume。如果电视只支持 32 位 ARM 应用，请选择 ARMv7 APK。电视端沿用手机端的 Jellyfin / Emby 登录方式。在服务器、搜索和媒体页面，可以用方向键移动焦点，按确认键打开项目。编辑服务器信息或搜索内容时，按确认键打开电视键盘。

播放时，按确认键暂停或继续，左右键快退或快进，上下键打开控制栏。控制栏里可以操作进度条、字幕和更多播放设置，音轨和可用的剧集列表在播放设置里。按返回键会先关闭当前菜单或控制栏，再退出播放器。

在云端备份页，按确认键打开加密口令输入。按电视键盘上的完成键返回表单，再按向下方向键，就可以选择预览并上传或预览并恢复。

电视界面目前随 Direct 渠道提供。在 macOS ARM64 的 API 34 电视模拟器上，已经验证了遥控登录、搜索、播放控制、字幕切换和续播回传。模拟器截屏里的视频区域是黑的，真机画面、硬件解码、HDR 和性能需要单独验证。

1.3.4 在 Android TV 模拟器上验证了按方向键从详情页底部回到顶部、返回后恢复搜索结果焦点，以及打开和关闭播放设置。在 ARMv7 电视真机上验证了覆盖安装和启动。

## 开发与构建

项目使用 Flutter 3.50.1 和 Dart 3.14.0。iOS 最低支持 15，开发需要 macOS、Xcode 和 CocoaPods。Android 使用 SDK 36、JDK 21 和仓库内的 Gradle Wrapper。

`packages/liquid_glass_widgets` 是 Git 子模块。克隆仓库时可以用 `git clone --recurse-submodules` 一并拉取；如果已经克隆了仓库，先在项目根目录运行 `git submodule update --init --recursive`。之后运行 `flutter pub get` 安装依赖，再用 `flutter devices` 查看设备 ID。

| 操作 | 命令 |
| --- | --- |
| iOS 调试 | `flutter run -d <iOS设备ID>` |
| Android 调试 | `flutter run --flavor direct -d <Android设备ID>` |
| 静态分析和单元、组件测试 | `flutter analyze`、`flutter test` |
| iOS 模拟器构建 | `flutter build ios --simulator --debug` |

### GitHub Actions

提交 PR 或推送到 `main` 时，会运行 Flutter 静态分析、单元测试和组件测试、iOS 模拟器构建，以及隐私站点的 dry-run。`Native smoke tests` 每晚会运行 iOS WebDAV 恢复和多语言布局测试，也可以手动触发。Android 的 WebDAV 和 DLNA 合成用例目前只手动运行，因为 GitHub 托管的模拟器在测试期间多次断开连接。真机上的覆盖安装、冷启动、播放和性能验证仍按下文执行。

手动触发 `Android release` 可以检查 Direct APK 和 Play AAB，不需要签名密钥。Google Play Alpha、隐私站点发布和凭据配置见 [CI 发布流程](CI_RELEASE.md)。

### Android 发布

推送到 `main` 后，`Direct APK release` 会用原来的 Direct 签名生成 ARM64 APK，并把 APK 和 SHA-256 校验文件发布到 [GitHub Releases](https://github.com/eater-altria/Jellume/releases/latest)。这个安装包可以覆盖同一签名的旧 Direct 版本。

自发行版 `direct` 和 iOS 的包标识是 `app.altriayu.jellume`，Google Play 版是 `app.altriayu.jellume.play`。两个 Android 渠道独立保存数据，覆盖安装时必须使用对应渠道原来的签名。自动发布的 Direct APK 是 ARM64 版本，ARMv7 版本可以按下文单独构建。

在本地创建 `android/key.properties`，里面的 `storeFile` 路径相对于 `android/` 目录解析。不要把密钥和这个配置文件提交到仓库。

```properties
storeFile=../.signing/jellume-release.jks
storePassword=REPLACE_WITH_LOCAL_SECRET
keyAlias=REPLACE_WITH_KEY_ALIAS
keyPassword=REPLACE_WITH_LOCAL_SECRET
```

自发行版 APK 会生成在 `build/app/outputs/flutter-apk/app-direct-release.apk`。安装或交付前，先比对包内 Dart AOT 和当前编译结果的 ELF Build ID，校验不通过就不能分发。

```sh
flutter build apk --release --flavor direct --target-platform android-arm64
python3 tool/verify_android_release.py
```

如果电视只支持 32 位 ARM 应用，可以单独构建 ARMv7 的 Direct APK。两次构建会输出到同一个路径，所以先把 ARM64 安装包复制到交付目录，再构建 ARMv7。

```sh
flutter build apk --release --flavor direct --target-platform android-arm
python3 tool/verify_android_release.py --abi armeabi-v7a
```

交付时按架构区分文件名，例如 `Jellume-1.3.0-direct-armv7.apk`。

Google Play 版本用 `flutter build appbundle --release --flavor play --target-platform android-arm64` 构建 AAB。如果需要交付 Play APK，把命令里的 `appbundle` 改成 `apk`，再运行 `python3 tool/verify_android_release.py --flavor play`。iOS 的归档、签名和商店提交见 [iOS 发布指南](IOS_RELEASE.md)。

## 原生集成测试

请使用专用的测试模拟器或设备，部分流程会操作安全存储和设置。各平台的构建和原生测试需要串行运行。跑完 iOS 测试后，如果要构建 Android release，请执行上面的完整构建命令，避免 `--no-pub` 继续沿用测试插件的注册文件。

合成媒体测试需要 Node.js、Python 3、Pillow 和带 libx264 的 ffmpeg。部分单元测试也会用到 Node.js。先在项目根目录准备素材并启动服务：

```sh
python3 -m venv .tmp/venv
.tmp/venv/bin/python -m pip install Pillow
.tmp/venv/bin/python tool/generate_fixture.py
node tool/fixture_server.cjs
```

服务只监听开发机的 `127.0.0.1:5277`。在同一台 Mac 上另开一个终端运行 iOS 测试。下面以 DLNA 为例，把 `IOS_SIMULATOR_UDID` 换成模拟器 ID。测试会用回环网络模拟电视，覆盖发现、重新搜索、拒播、视频分段读取和结束投屏。其他测试入口见 [integration_test/](integration_test/)。

```sh
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/dlna_native_test.dart -d IOS_SIMULATOR_UDID
```

### Android 真机性能采样

把 `ANDROID_DEVICE_ID` 换成设备 ID，使用仓库里的运行器校验并安装独立测试包。直接在个人手机上运行普通的 `flutter drive`，可能会卸载正式包并删除数据。

```sh
adb -s ANDROID_DEVICE_ID reverse tcp:5277 tcp:5277
python3 tool/run_android_test.py ANDROID_DEVICE_ID --output .tmp/performance/run.json
python3 tool/performance_report.py .tmp/performance/run.json
adb -s ANDROID_DEVICE_ID reverse --remove tcp:5277
```

验证 Android 投屏时，保留同一个端口映射，把运行器参数改为 `--mode debug --target integration_test/dlna_native_test.dart`。模拟器的帧率和真机表现需要分开测量。采样方法和数据见 [性能记录](PERFORMANCE.md)。

## 项目导航

[协议与状态](lib/core/) · [页面与玻璃组件](lib/ui/) · [播放器与投屏](lib/player/) · [加密同步](lib/sync/) · [本地化](lib/l10n/) · [维护约定](AGENTS.md) · [隐私政策与使用条款](legal-site/README.md)

## 许可证

Jellume 主项目采用 [MIT 许可证](LICENSE)。第三方依赖和 Git 子模块适用各自的许可证。
