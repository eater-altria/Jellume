# MyJellyfinClient Mobile

基于相邻 `../MyJellyfinClient` 重建的独立 Flutter 移动客户端。代码与数据不依赖桌面应用运行目录；不会读取桌面应用已保存的账号。

当前状态：**持续实现中，尚未完成全部功能与效果的逐项对齐。** 功能范围、已验证证据和剩余工作见 [完整复刻清单](docs/parity.md)。

目前已接入 Jellyfin / Emby 登录、媒体首页、分页媒体库、筛选排序、搜索、观看记录、电影/剧集详情、mpv 播放、进度回传、字幕音轨、章节、弹幕和 WebDAV 加密同步。它们的验证程度不同，不以入口或代码存在代表完成。

## 运行

需要 Flutter、Xcode 和 iOS Simulator；Android 构建另需 Android SDK。

```sh
flutter pub get
flutter run
```

默认不含演示服务器或账号。添加自己的服务器，或使用下面的独立合成测试服务器。

## 验证

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug --no-codesign
```

原生集成测试先运行以下两个命令（素材只写入被忽略的 `.tmp/fixture/`）：

```sh
python3 tool/generate_fixture.py
node tool/fixture_server.cjs
```

素材生成需要 Pillow 和 ffmpeg。另一个终端运行：

```sh
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/app_test.dart -d <iOS模拟器UDID>
```

集成测试通过真实 HTTP、Keychain 和原生视频纹理验证登录、分页、播放、进度回传及横竖屏；仅使用合成媒体与虚构账号，不访问真实服务器。测试临时保存的连接会恢复为测试前的连接。截图写入 `docs/verification/`。

验证记录见 [iOS 模拟器验收](docs/verification/README.md)。

## Android release

本次 [release APK](releases/MyJellyfinClientMobile-1.0.0-release.apk) 与 [SHA-256](releases/SHA256SUMS) 已生成，详见 [包信息、校验与签名说明](docs/android-release.md)。

```sh
flutter build apk --release
```

先配置本机 `android/key.properties`，包含 `storeFile`、`storePassword`、`keyAlias` 和 `keyPassword`；路径相对 `android/`。本次使用独立发布签名：`.signing/myjellyfin-mobile-release.jks`。密钥与配置均已排除版本控制；后续更新沿用这两个本机文件，并单独备份。

发布构建使用上面的完整命令，让 Flutter 重新生成不含测试插件的正式注册文件。不要与其他平台构建并行运行，也不要直接复用 iOS 调试构建后 `--no-pub` 留下的注册文件。

## 代码结构

版本控制保留源码、平台工程、Gradle Wrapper、依赖锁文件、测试、工具及根目录仓库说明；构建缓存、测试临时素材、签名密钥和本机配置由 `.gitignore` 排除。`docs/` 验收资料（含截图）和 `releases/` 发布产物仅在本地保留，上文中的相应链接指向本地副本，不随 Git 克隆提供。

- `lib/core`：协议、模型、分页、列表表达、安全存储和设置。
- `lib/ui`：手机底部导航、平板侧边导航、玻璃组件和页面。
- `lib/player`：播放会话、媒体协商、控件、弹幕解析与绘制。
- `lib/sync`：与桌面相同的 PBKDF2-SHA256 / AES-256-GCM 密文格式、WebDAV 条件读写。
- `shaders/liquid_glass.frag`：Impeller 背景边缘折射与轻微色散，正文独立绘制；不支持 shader filter 的后端使用模糊、高光与描边回退。

媒体令牌与设备身份存于平台安全存储。媒体密码仅用于登录；WebDAV 密码和加密口令只保留在当前同步页面。保留系统 TLS 校验，拒绝将媒体 API 凭据跨域重定向，外部媒体 URL 不自动获得本站令牌。
