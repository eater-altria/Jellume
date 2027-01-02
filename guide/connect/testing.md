# 平台支持与验收方法

[使用和架构](../../CONNECT.md) · [协议与安全](protocol.md) · [媒体路径](media.md) · [性能](performance.md)

## 支持边界

| 目标 | 实现 | 需要核实的环境 |
| --- | --- | --- |
| Android 手机和平板 | 全屏二级遥控路由，应用内相机与离线 ZXing，NSD，平台安全存储，系统媒体会话 | 相机对焦、OEM 后台限制、锁屏样式、Wi-Fi 与 VPN 路由 |
| iPhone 和 iPad | 同一套 Flutter 页面，AVFoundation 扫码，Bonjour，钥匙串。折叠屏有原生预留区时共用竖向玻璃导航 | 相机权限、局域网提示、物理折叠、真机输入法。纯遥控仅提供应用内控制 |
| Android TV | 应用级 Host、设备管理、电视遥控焦点、播放器和队列桥接、网页与独立配置 | 遥控器厂商键值、硬解、直通、系统媒体音量、休眠 |
| Apple TV | tvOS 独立目标，复用不含相机代码的发现桥、原有播放器与本地兼容链路 | Siri Remote 返回与按住、切网、影音输出链和休眠 |
| 手机和桌面浏览器 | 离线页面、触控板与方向键、搜索、播放、音轨、字幕、弹幕、队列、技术信息和独立配置入口 | Safari 首次聚焦可能要求手势。桌面可用方向键，选片在电视上完成。页面关闭后需重新扫码 |

### 电视顶部导航

`test/connect_tv_tabs_test.dart` 在 960 × 540 逻辑像素（1080p、320 dpi）的中英文界面分别检查五个标签和 Connect 的完整点击区域。还覆盖 1280 × 720 繁体中文、800 × 450 英文、640 × 360 日文大字，以及带安全区的 1920 × 1080 中英文 Apple TV。测试从首页逐键移动到 Connect，返回搜索，展开并关闭键盘，验证焦点恢复。真机使用实体遥控器重复此流程，确认末端图标、焦点轮廓和搜索提示没有被屏幕边缘裁切。

### 局域网与权限

- 电视只监听用户选定的一个局域网地址。选网保存接口及地址族，优先 IPv4，支持私网 IPv6 ULA。排除回环、链路本地、蜂窝、常见虚拟隧道和公网地址。首次检测到多张网卡时，需用电视遥控器选择手机能访问的地址。选择前不监听、不广播。原网卡或地址族不再可用时，即使仅剩一张网卡也会要求重新选择。同一接口及地址族内的 DHCP 变化可以自动恢复。双栈设备应选择双方可达的同一地址族。没有广播密钥、片名、账户或媒体服务器地址。
- 服务类型 `_jellume._tcp`。TXT 仅含不透明 `id`、显示名 `name` 和版本 `v`。广播受限、客户端隔离或系统 VPN 劫持路由时，附近列表可能为空。先重试发现，再扫码。扫码只跳过发现，仍需要 IP 互通、有效票据和电视确认。
- Android 使用系统 [网络服务发现](https://developer.android.com/develop/connectivity/wifi/use-nsd) 和网络回调。相机硬件可选，手机扫码才请求相机权限。只有发现 API 明确拒绝访问时才显示权限提示，其他失败保留普通网络错误。参见 [NsdManager 的权限错误](https://developer.android.com/reference/android/net/nsd/NsdManager#FAILURE_PERMISSION_DENIED)。当前目标 SDK 为 36，依照 [Android 局域网权限说明](https://developer.android.com/privacy-and-security/local-network-permission) 使用既有网络权限。后续目标升级到 37 或更高时，需要重新评估局域网运行时授权、拒绝后提示、电视的入站连接和 NSD。
- Apple 配置 `NSLocalNetworkUsageDescription` 与 [NSBonjourServices](https://developer.apple.com/documentation/bundleresources/information-property-list/nsbonjourservices)，相机用途仅在 iOS 声明。拒绝后可到系统隐私设置重新允许。未全局放宽 ATS，未引入要求 tvOS 注册相机插件的依赖。参见 [Apple 局域网隐私说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。
- Android 使用 [MediaSession](https://developer.android.com/reference/android/media/session/MediaSession) 标记远程播放。播放、暂停、前后项和定位按真实能力处理。手机本地播放优先，不申请虚假音频焦点。展示受系统和用户通知设置影响。应用进程被挂起或回收后不能保证锁屏操作。iOS 没有与本机播放器关联的远程音频会话，纯遥控不占用本机 Now Playing，不用静音保活。参见 [MPNowPlayingSession](https://developer.apple.com/documentation/mediaplayer/mpnowplayingsession) 与 [Apple 播放会话要求](https://developer.apple.com/videos/play/wwdc2019/501/?time=1854)。
- 关闭 Connect 后监听、发现和会话随之释放，播放仍由电视管理。要删除已记住的访问权，另行撤销设备。手机自动重连只尝试已授权的身份。默认退避从 450 毫秒开始，基数上限 15 秒，加入约 20% 抖动。七次快速重试后，只有当前选中的已记住电视可以在手机应用前台每隔 60–90 秒尝试一次。电视重新广播时可提前重连。主动断开、撤权、明确拒绝本地网络权限、关闭自动重连都会停止重试。

## 自动化复现

遵守仓库根目录的构建顺序。Flutter 构建和原生测试串行运行。仅在专用测试模拟器上进行集成测试，部分流程会写入或清理测试包的数据。所有媒体与登录信息均为合成夹具。真实发布密钥、设备码、二维码和个人媒体截图都不应加入仓库。

### 协议、界面与浏览器

```sh
flutter pub get --enforce-lockfile
npm ci --prefix tool/connect_web --no-audit --no-fund
node tool/connect_web/bundle.mjs --check
tool/connect_web/node_modules/.bin/playwright install webkit
export PLAYWRIGHT_PATH="$PWD/tool/connect_web/node_modules/playwright"
export JELLUME_PLAYWRIGHT="$PLAYWRIGHT_PATH"
flutter analyze
flutter test
JELLUME_WEBKIT=1 flutter test test/remote_host_test.dart test/remote_browser_test.dart test/tv_remote_configuration_test.dart
node test/connect_web_browser.mjs
node --test test/connect_camera_tunnel_test.mjs test/connect_android_chrome_test.mjs
python3 -m unittest discover -s tool -p 'test_*.py'
python3 -B -m unittest discover -s tool/connect_safari
ruby tool/test_direct_release.rb
flutter test tool/connect_benchmark_test.dart -r expanded
```

Chrome 使用已安装的稳定版。`CONNECT_SCREENS=1 flutter test test/connect_mobile_visual_test.dart` 可导出实际 Flutter 渲染到 `.tmp/connect/screens/flutter`，使用测试字体。非标准字体路径用 `CONNECT_CJK_FONT` 指向本机有权使用的中文字体。浏览器渲染位于 `.tmp/connect/screens/web`。原生手机页面用 `connect_mobile_native_test.dart` 和现有驱动生成到 `docs/verification`。截图夹具只控制测试媒体与平台事件。相机权限、真实镜头解码和系统媒体控制由单独测试覆盖。

### Apple

- 使用项目已有的 Flutter、flutter-tvos、CocoaPods 与模拟器工具链。选择已启动的专用模拟器，将 UUID 分别赋给 `IOS_DEVICE` 和 `TVOS_DEVICE`。tvOS 包装脚本只在本次构建临时设置 SMB 模拟器切片。测试结束确认 `pubspec.yaml` 未残留模拟器钩子。
- 先按 [README](../../README.md) 生成媒体并启动 `node tool/fixture_server.cjs`。仅监听 `127.0.0.1:5277`。不要将夹具发布到真实网络。测试时不要并发使用会重置同一夹具的流程。
- 扫码布局 XCTest 使用真实取景控制器但不启动摄像头。导出的图片不含相机帧。模拟器框架需要有效本地签名。iOS 26.2 模拟器缺少相应中文字形时，可为移动端驱动增加 `--dart-define=CONNECT_CAPTURE_LANGUAGE=en`，中文另用带字体的模拟器或 Flutter 渲染核实。键盘截图覆盖应用面板，系统输入法另测。
- macOS 上的 `flutter test test/connect_apple_test.dart` 使用系统 DNS-SD 注册仅本机可见的合成记录。它覆盖发布后的解析、撤回、端口变化、再次发现和错误分类。仅当 Bonjour 明确报告权限受限时显示系统设置指引，普通超时不会误报为拒绝。真实 Wi-Fi 组播和系统授权弹窗需另测。

```sh
flutter build ios --simulator --debug
xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug \
  -destination "platform=iOS Simulator,id=$IOS_DEVICE" \
  -only-testing:RunnerTests/RunnerTests -parallel-testing-enabled NO \
  -resultBundlePath "$PWD/.tmp/ConnectScan.xcresult" CODE_SIGN_IDENTITY=-
flutter drive -d "$IOS_DEVICE" --debug --driver=test_driver/integration_test.dart \
  --target=integration_test/connect_mobile_native_test.dart
python3 tool/tvos_simulator.py build tvos --simulator --debug
python3 tool/verify_tvos_privacy.py --app build/tvos/Debug-appletvsimulator/Runner.app
python3 tool/tvos_simulator.py drive -d "$TVOS_DEVICE" --debug \
  --driver=test_driver/integration_test.dart --target=integration_test/connect_tv_native_test.dart
python3 tool/connect_camera_check.py --device "$TVOS_DEVICE" --browser webkit --search-only
python3 tool/connect_camera_check.py --device "$TVOS_DEVICE" --browser chrome
```

### Android

- Android 原生单测使用 `android/gradlew -p android :app:testDirectDebugUnitTest --tests app.altriayu.jellume.ConnectTest`。项目的 `tool/run_android_test.py` 核对已隔离的 `.performance` 包。电视使用专用 `Jellume_Connect_TV`、端口 5560，手机使用 `Jellume_Connect_Phone`、端口 5562。Apple Silicon 可用 ARM64 系统镜像。Android TV API 34 遇到宿主图形驱动卡住时，可为模拟器选 `-gpu swiftshader -feature GuestAngle,Vulkan`。
- 普通测试先为目标模拟器设置 `adb -s "$DEVICE" reverse tcp:5277 tcp:5277`。使用 `python3 tool/run_android_test.py "$DEVICE" --mode debug --target integration_test/connect_tv_native_test.dart` 验证电视。加 `--define CONNECT_CAPTURE_TV_TABS=true` 可将无配对码的首页、Connect 焦点和搜索页存入结果 JSON 的 `tabs_home`、`tabs_connect`、`tabs_search` 字段，均为 Base64 编码的 PNG。tvOS 使用 `--dart-define=CONNECT_CAPTURE_TV_TABS=true`。默认使用简体中文。复核英文标签时，在 Android TV 加上 `--define CONNECT_CAPTURE_LANGUAGE=en`，在 tvOS 加上 `--dart-define=CONNECT_CAPTURE_LANGUAGE=en`。手机使用 `connect_mobile_native_test.dart`。`connect_handoff_native_test.dart` 使用两个独立的应用状态和真实播放器，位于同一进程。通过目标端协商 503 和正常起播两条路径验证进度归属。
- `python3 tool/connect_system_media_check.py` 只接受指定的手机模拟器。它定向操作测试包的媒体会话，核对本机播放抢占、恢复和结束，避免影响其他播放器。
- 在专用手机模拟器先用 `adb -s emulator-5562 emu avd name` 确认名称为 `Jellume_Connect_Phone`，再执行 `python3 tool/run_android_test.py emulator-5562 --mode debug --target integration_test/connect_discovery_native_test.dart --define CONNECT_DISCOVERY_AVD=true`。它用真实 Android NSD 在模拟器的私有 NAT 接口发布、解析、撤回和重新发布，检查端口变化后认证恢复、同名未授权广播不触发连接，以及发现和监听释放。
- 电视模拟器到开发机浏览器使用受限的测试连接跨越模拟器 NAT。`python3 tool/connect_camera_check.py --tv-android emulator-5560 --browser chrome --search-only` 保留真实浏览器套接字。换成 `webkit` 时，由 Playwright 向同一台电视转接 WebSocket 帧。生产代码没有该转接，tvOS 模拟器两种引擎均可直连。省略 `--search-only` 测试普通配对再进入搜索。
- 验证扫码时先关闭专用手机 AVD，设置 `ANDROID_AVD_HOME` 指向专用测试 AVD 根目录。先构建隔离版主应用，再让脚本以只读镜像启动 Android 模拟器。tvOS 模拟器生成的 QR 只通过临时本机连接传递到虚拟相机，测试不会打印票据。必须用物理手机另测对焦和光照。

```sh
ORG_GRADLE_PROJECT_performanceTest=true flutter build apk --debug --flavor direct \
  --target-platform android-arm64 --target lib/main.dart
python3 tool/connect_camera_check.py --device "$TVOS_DEVICE" \
  --android emulator-5562 --apk build/app/outputs/flutter-apk/app-direct-debug.apk
```

### 在系统浏览器中复现扫码搜索

`tool/connect_safari_check.py` 使用两台专用模拟器。将已启动的 iOS 模拟器命名为 `Jellume-Connect-Duo`，tvOS 模拟器命名为 `Jellume-Connect-tvOS`。脚本核对设备名称、平台、UUID 和运行状态。可改为在 `emulator-5560` 启动上文所述 Android TV。每条命令独立构建一次临时 XCUITest 测试包，结束时移除测试包。

```sh
mkdir -p .tmp/connect
printf '%s\n' "$IOS_DEVICE" > .tmp/connect/duo-sim
printf '%s\n' "$TVOS_DEVICE" > .tmp/connect/tv-sim
python3 tool/connect_safari_check.py --submit button
python3 tool/connect_safari_check.py --submit return
python3 tool/connect_safari_check.py --tv-android emulator-5560 --submit button
python3 tool/connect_safari_check.py --tv-android emulator-5560 --submit return
```

MobileSafari 经一次性本机重定向收到配对地址。tvOS 由 Safari 直接访问。Android TV 使用专用模拟器的临时端口。测试适配器只接受本机页面和固定的电视服务，改写测试用主机名与来源，两个端点负责加密和解密。它未更改系统代理。脚本核对两端验证码、授权范围、聚焦无搜索、输入「星际」后仍为草稿、只提交一次、命中合成影片和授权释放。网页按钮与键盘动作分别运行。iOS 测试注入已提交的文字，组字阶段另由浏览器事件测试覆盖。

Android 浏览器检查要求 API 36 的专用 Google Play 模拟器 `Jellume_Connect_Chrome` 使用端口 5564。启动已完成首次设置且未登录的 Chrome 并只保留一个空白标签页，或安装 Chromium 测试用 ContentShell 并只打开 `about:blank`。检查脚本不会代用户接受条款。ContentShell 的测试结果只适用于该引擎。

```sh
python3 tool/connect_android_chrome_check.py --preflight --android emulator-5564 --content-shell
python3 tool/connect_android_chrome_check.py --device "$TVOS_DEVICE" --android emulator-5564 --content-shell
```

使用 Google Chrome 时省略 `--content-shell`。浏览器开发协议仅连接专用模拟器。测试合成组字和提交事件，在电视端观察草稿、确认后的查询和单次授权结束。Android 真机 Gboard、中文手写和语音输入仍需另测。

### 从独立的手机应用启动电视播放

关闭测试手机模拟器，保留上述 tvOS 模拟器和合成服务器。指定 `ANDROID_AVD_HOME` 并构建带合成媒体库的隔离测试包。该入口需要调试构建、专用参数、手机模拟器及 `.performance` 包名。测试按原生扫码流程打开应用。通过不同反向代理前缀查询同一部影片，核对独立的详情请求、原画协商和进度上报。脚本定向操作该手机模拟器的媒体会话和屏幕控件，最后只结束该测试应用，检查电视播放时钟仍递增。

```sh
ORG_GRADLE_PROJECT_performanceTest=true flutter build apk --debug --flavor direct \
  --target-platform android-arm64 --target integration_test/support/connect_phone_fixture.dart \
  --dart-define=CONNECT_CAMERA_PHONE=true
python3 tool/connect_camera_check.py --device "$TVOS_DEVICE" --android emulator-5562 \
  --apk build/app/outputs/flutter-apk/app-direct-debug.apk --play-on-tv
```

### 文件与播放回归

启动仓库的 [文件夹具](../../tool/file_media_fixture)。大文件测试使用 `ADVANCED=1 HIGH_BITRATE=1 STRESS=1 UHD=1`。Android 模拟器还要为 5268 和 5445 做反向端口映射。原生用例 `integration_test/connect_files_native_test.dart` 需要 `FILE_TEST_HOST=127.0.0.1`。高规格样本另加 `FILE_TEST_ADVANCED=true` 与 `FILE_TEST_UHD=true`。无音频设备的 Apple 模拟器可加 `FILE_TEST_HEADLESS_AUDIO=true`。Dart 参数在 Android 测试工具中使用 `--define`，Flutter 驱动使用 `--dart-define`。交付前重新完整构建 Android release，并用 `python3 tool/verify_android_release.py` 核对相应渠道及 ABI。

### Emby STRM 与原画回退

先启动合成服务器。使用专用 Android TV 模拟器时将 5277 反向映射到开发机。tvOS 使用上文的专用模拟器。原用例先测试播放器的 STRM 模式，开启 `CONNECT_STRM` 后另跑一遍 Connect 选片、跳转和控制端退出。媒体 API、重定向和内容分发都由测试进程中的回环代理模拟。指令只传稳定的服务器、账号、条目和版本定位。测试要求电视独立请求原画，控制器退出后仍持续播放。该用例不允许直接提交任意文件内的 URL。

```sh
python3 tool/run_android_test.py emulator-5560 --mode debug \
  --target integration_test/strm_playback_native_test.dart \
  --define CONNECT_STRM=true --output .tmp/connect-strm-android.json
FLUTTER_TEST_OUTPUTS_DIR="$PWD/.tmp/connect-strm-tvos" \
python3 tool/tvos_simulator.py drive -d "$TVOS_DEVICE" --debug \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/strm_playback_native_test.dart \
  --dart-define=CONNECT_STRM=true --dart-define=CONNECT_STRM_SIMULATOR="$TVOS_DEVICE"
```

## 逐项真机检查

准备 Android TV、Apple TV、Android 手机、iPhone 或 iPad。两台电视分别验证一次。使用独立测试账户，记录系统版本、网络、测试片源和实际音视频输出设备。没有操作过的组合要标为未测。

| 场景 | 操作与通过标准 |
| --- | --- |
| 1. iPhone Safari 搜索 | Android TV 用实体方向键选搜索，进入字段后点扫码输入。系统相机打开网页，核对六位数字。拼音组字、手写、Emoji 和日文韩文分别试一次。确认后只执行一次搜索，取消不污染原字段。 |
| 2. 原生遥控 | Android 手机扫描 Apple TV 配对码。允许后关闭配对页，检查上下左右、移动重复、长按、确认、弹窗返回和焦点恢复。收起手机页，回到原海报位置。重开仍连接。 |
| 3. 第二屏 | 在电视播放有多条音轨和字幕的片源。核对主图、片名、进度和轨道，切换字幕、延迟、音轨、弹幕和倍速。关闭技术面板后不再采集运行统计。 |
| 4. 原画启动 | 手机从 Jellyfin 与 Emby 详情页各选一次电视播放，覆盖重头、继续、指定集和版本。核对服务器记录为原画，退出手机应用后电视继续读取。 |
| 5. 文件源 | WebDAV 和 SMB 分别在两端使用不同连接、目录根和独立库 ID。核对对应文件。多版本、删除、改名和不同账户应提示选择或拒绝，不能自动播放同名替代品。 |
| 6. 双向接续 | 手机转电视，再从电视转回手机。目标起播后源端才暂停。让目标端离线或取消选择，源端应继续播放。核对服务端没有旧进度覆盖和错误已看标记。 |
| 7. 两部控制器 | 同时连接两部手机。第一台暂停、切集，第二台观察。交替跳转和排序，发生冲突应刷新列表。打开同一部剧的选片列表，连续加两集，点第一集的减号移除。核对另一部手机刷新、重新进入仍保留正确标记、非零滚动位置不变，正在播放项不能移除。两台争用输入只能有一方提交。 |
| 8. 网络恢复 | 切断手机 Wi-Fi、锁屏，稍后恢复。电视保持播放，控制器重新认证并获取当前快照。再测试 DHCP 换址、Bonjour 拒绝、VPN 和网络隔离。 |
| 9. 撤权 | 在电视撤销一部手机。旧会话立即失效，旧凭据不能重连。另一部仍可用。试暂停新连接并恢复，最后撤销全部。 |
| 10. 配置隔离 | 普通控制无法揭示服务器令牌、密码和备份。打开配置后先测请求方离线自动关闭，再用电视选择「用这部手机扫码」。系统相机重新扫独立二维码，确认后配置并退出，普通遥控仍可恢复。 |
| 11. 媒体压力 | 按[性能记录](performance.md)在同一网络和显示链比较关闭、空闲、一个控制器、两个控制器、连续指令、跳转和技术面板。至少包含 4K、DV、HDR、TrueHD、STRM，记录解码和真实显示输出。 |
| 12. 完全停用 | 播放中在电视关闭 Connect。确认浏览器和手机失去控制、广播和端口释放，实体遥控器仍可操作，影片不中断。重开后核对记住的设备与已撤销设备区别。 |

另在 Android Chrome、桌面 Chrome、iOS Safari 横竖屏下检查安全区域、系统键盘、复制粘贴、深色、字体放大及减少动态效果。使用 VoiceOver 和 TalkBack 验证焦点顺序、选中状态、可读标签、数值与关闭操作。
