# Jellume iOS 免费版发布指南

Jellume 的 Bundle ID 是 `app.altriayu.jellume`。用户打开应用后，可以直接连接自己的 Jellyfin 或 Emby 服务器，免费浏览和播放媒体。

## 构建与验证

用 Xcode 打开 `ios/Runner.xcworkspace`，选择 `Runner` scheme，为 Runner 目标配置现有的开发团队和发布签名。覆盖升级时使用相同的 Bundle ID。按仓库要求依次执行以下命令，提交前把示例构建号 `50` 改成这次使用的构建号。

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug
flutter build ipa --release --build-number=50
```

生成的归档在 `build/ios/archive/`，IPA 在 `build/ios/ipa/`。用 Xcode Organizer 验证归档后，再上传到 App Store Connect。

在 TestFlight 上检查首次启动、从旧版本覆盖升级、连接服务器和实际播放。发布前还要确认，已保存的服务器和偏好设置在升级后能正常使用。

## 商店资料

在 App Store Connect 核对免费下载价格、旧版内购商品状态、商店描述、截图和 App 隐私申报。隐私政策和使用条款的本地维护说明见 [双语法律页面](legal-site/README.md)。

审核资料应包含可以从外网访问的专用媒体服务器、审核用测试账号和操作步骤。使用合成或有权分发的媒体素材，不要把本机回环地址当作审核服务器。应用包含 WebDAV 加密同步，按实际实现填写出口合规问卷。
