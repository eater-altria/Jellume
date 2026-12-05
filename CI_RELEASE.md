# GitHub Actions 发布流程

## Android

1. 在 `pubspec.yaml` 里更新语义化版本号和构建号，把发布提交推到 `main`，再给同一个提交打上对应的 `v<版本>` 标签并推送。
2. 从 `main` 手动运行 Actions 里的 `Android release`。默认会在不带签名凭据的任务中构建 Direct APK 和 Play AAB，并校验包标识、构建号、ARM64 和 Dart AOT ELF Build ID。
3. 发布到 Google Play 时，填入 `release_tag`、勾选 `publish_play`，简体中文版本说明可按需填写。工作流完成签名后，会继续校验上传证书和 AOT，读取 Play 上已有的版本号，再上传到 Alpha。如果 Play 上已有正在进行的审核，提交会报错，并保留原有审核。

`google-play-alpha` 环境只接受来自 `main` 的部署。先在 Play Console 注册一个独立于 Direct 的上传密钥，给 `app.altriayu.jellume.play` 的服务账号授予发布到测试轨道的权限，再配置 Google Workload Identity Federation，只允许这个仓库的 `google-play-alpha` 环境换取服务账号凭据。

| 类型 | 环境项 |
| --- | --- |
| Secret | `PLAY_UPLOAD_KEYSTORE_BASE64`、`PLAY_UPLOAD_STORE_PASSWORD`、`PLAY_UPLOAD_KEY_PASSWORD` |
| Variable | `PLAY_UPLOAD_KEY_ALIAS`、`PLAY_UPLOAD_CERT_SHA256`、`DIRECT_SIGNING_CERT_SHA256`、`PLAY_WORKLOAD_IDENTITY_PROVIDER`、`PLAY_SERVICE_ACCOUNT` |

Direct 发行包用原密钥在本地签名。如果需要公开分发，可以先校验 APK、在真机上完成覆盖安装和冷启动，再把包上传为 GitHub Release 附件。

## 隐私站点

在 `legal-site` 环境中，配置 Cloudflare 站点所在账号的 `CLOUDFLARE_ACCOUNT_ID` 变量，以及限制了权限的 `CLOUDFLARE_API_TOKEN` Secret。之后从 `main` 手动运行 `Deploy legal site`，工作流会先检查构建和 Wrangler dry-run，再发布站点。

## iOS

GitHub Actions 负责运行模拟器构建和原生测试。完整的 TestFlight 发布仍按 [iOS 发布指南](IOS_RELEASE.md) 执行，等 Apple 批准 DLNA 组播权限并提供包含该权限的发行描述文件后，再把签名和上传接入 CI。
