# Jellume iOS 上架与 RevenueCat 配置指南

本指南适用于当前仓库的 iOS 版本：应用免费下载，主动领取后可免费体验 7 天，通过 Apple 应用内购买一次性解锁永久版；体验不自动收费。按顺序完成 App Store Connect、RevenueCat、本机构建、TestFlight 验证和正式审核。

菜单可能随后台语言与版本调整，按文中的英文功能名定位。以下商品 ID 和 Offering ID 是建议值；已建立正式商品时沿用自己的 ID，保持各处完全一致。

## 配置值对应表

| 项目 | 本项目使用的值 | 填写位置 |
| --- | --- | --- |
| 应用名 | Jellume，商店名称需确认可用 | App Store Connect、RevenueCat |
| Bundle ID | `app.altriayu.jellume` | Xcode、Apple Identifiers、App Store Connect、RevenueCat |
| Apple 商品类型 | Non-Consumable，非消耗型 | App Store Connect 的 In-App Purchases |
| Apple Product ID 示例 | `app.altriayu.jellume.pro.lifetime` | Apple 创建商品，RevenueCat 导入同一商品 |
| RevenueCat Entitlement ID | 默认 `pro`；已有 `jellume_pro` 时沿用实际值 | RevenueCat 权益、本机 `RC_ENTITLEMENT_ID` |
| RevenueCat Offering ID 示例 | `default`；已有 `default_2` 时沿用实际值 | RevenueCat Offering |
| Package 类型 | 标准 Lifetime，标识为 `$rc_lifetime` | Offering 内添加 Package |
| iOS 公开 SDK Key | 后台生成的 `appl_…` | 本机 `RC_APPLE_SDK_KEY` |

Apple 商品决定用户买什么和支付多少；Entitlement 决定买完能获得什么权限；Offering 与 Package 决定客户端展示哪些商品。付费商品使用标准 Lifetime Package；免费体验使用单独配置的 Custom Package 和独立权益，其他 Custom 商品不会显示。

## 一 准备 Apple 开发者账号与签名

1. 确认已加入 Apple Developer Program，账号有效。Xcode 中只有 Personal Team 时，尚不能发布到 App Store。[Apple 账号说明](https://developer.apple.com/help/account/basics/about-your-developer-account)
2. 登录 [App Store Connect](https://appstoreconnect.apple.com/)，在 Business 等协议入口接受待处理协议。销售内购需要完成 Paid Apps Agreement、税务和银行资料，以后台显示的状态为准。[Apple 内购前置条件](https://developer.apple.com/help/app-store-connect/configure-in-app-purchase-settings/overview-for-configuring-in-app-purchases/)
3. 在项目根目录打开工作区：

   ```sh
   open ios/Runner.xcworkspace
   ```

4. 在 Xcode 左侧选择 Runner 工程，再选 TARGETS 下的 Runner，进入 Signing & Capabilities。勾选 Automatically manage signing，Team 选择付费开发团队，确认 Bundle Identifier 为 `app.altriayu.jellume`。检查 Debug、Profile、Release 所用团队，解决签名错误。
5. 检查 Runner 的 In-App Purchase capability；如未添加，通过 `+ Capability` 添加，并在开发者后台确认该 App ID 支持应用内购买。

首次上传前确认 Bundle ID 属于你的团队。正式发布后应保持一致；更换标识会被视为另一个应用。发布前应再次核对 [Apple 当前 SDK 要求](https://developer.apple.com/news/upcoming-requirements/)。

## 二 创建 App Store 应用和永久商品

### 创建应用记录

在 Apple Developer 的 Certificates, Identifiers & Profiles → Identifiers 注册对应的显式 Bundle ID；已有相同记录则沿用。随后在 App Store Connect → Apps → `+` → New App 填写：

- Platforms：iOS。
- Name：Jellume，若名称不可用需选择可用名称。
- Primary Language：商店资料的主要语言，例如简体中文。
- Bundle ID：`app.altriayu.jellume`。
- SKU：自己的内部编号，例如 `jellume-ios`，不展示给用户。

Bundle ID 必须与 Xcode 完全一致。本方案在 Pricing and Availability 中将应用下载价设为免费，永久解锁价格单独在内购商品中设置。[Apple 创建应用说明](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app)

### 创建永久解锁商品

进入此应用 → Monetization → In-App Purchases → `+`：

| 字段 | 示例 |
| --- | --- |
| Type | Non-Consumable |
| Reference Name | Jellume Pro Lifetime |
| Product ID | `app.altriayu.jellume.pro.lifetime` |
| 简体中文 Display Name | Jellume 永久版 |
| Description | 一次购买，解锁 Jellume 完整功能，无自动续费 |

设置价格、销售国家或地区，添加本地化资料、审核截图与必要审核说明，补齐后台提示的缺失字段，并确认适用的税务类别。描述应与实际功能一致；当前永久版仍要求定期联网验证，不应承诺永久离线可用。

本项目不销售月付、年付或新自动续费订阅试用，因此此处使用 In-App Purchases，不需要为永久版创建自动续费订阅组。Apple 商品元数据更新同步到沙盒可能需要最多一小时。[Apple 创建内购说明](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/create-consumable-or-non-consumable-in-app-purchases/)

## 三 创建 RevenueCat 项目并连接 Apple

### 创建项目和 App Store 应用

登录 [RevenueCat Dashboard](https://app.revenuecat.com/)，创建名为 Jellume 的 Project。在项目的 Apps 或 Apps & Providers 中新增 Apple App Store 应用，名称可填 Jellume iOS，Bundle ID 填 `app.altriayu.jellume`。

如果已有测试项目，可在同一项目中新增真正的 App Store 应用。Test Store 用于开发测试；TestFlight 与正式版必须使用 App Store 应用对应的公开 SDK Key。

### 配置必需的 In-App Purchase Key

1. 在 App Store Connect → Users and Access → Integrations → In-App Purchase，生成密钥，例如命名 `RevenueCat Jellume IAP`。
2. 下载 `.p8` 文件并安全备份。Apple 只提供一次下载机会。
3. 回到 RevenueCat 的 iOS 应用设置，在 In-app purchase key configuration 上传该 `.p8` 文件。
4. 填写对应的 Issuer ID；如果界面要求 Key ID，填写 Apple 中该密钥对应的 Key ID。
5. 保存并运行凭据验证，确认显示 Valid credentials。若 Issuer ID 不显示，按官方说明先生成 App Store Connect API Key，使 Issuer ID 出现。

这是购买验证所必需的后台配置。这里上传的必须是 In-App Purchase Key；下节的 App Store Connect API Key 用途不同。[RevenueCat 内购密钥说明](https://www.revenuecat.com/docs/service-credentials/itunesconnect-app-specific-shared-secret/in-app-purchase-key-configuration)

### 配置 App Store Connect API Key 以导入商品

建议同时配置，便于 RevenueCat 导入 Apple 商品与价格：

1. 在 App Store Connect → Users and Access → Integrations → App Store Connect API，创建团队 API Key，角色至少选择 App Manager。
2. 下载这把密钥的 `.p8` 文件，记录 Issuer ID 和 Key ID。
3. 在 RevenueCat iOS 应用设置的 App Store Connect API 区域上传，并填写对应资料；若要求 Vendor Number，在 Apple 的 Payments and Financial Reports 中查找。
4. 保存并确认连接正常。它不能替代上一节的 In-App Purchase Key。

两种 `.p8` 都只上传到可信后台并安全备份，不放入 Flutter 配置、应用资源或 Git。[RevenueCat App Store Connect API Key 说明](https://www.revenuecat.com/docs/service-credentials/itunesconnect-app-specific-shared-secret/app-store-connect-api-key-configuration)

### 配置 Apple 服务器通知

在 RevenueCat 的 iOS 应用设置找到 Apple Server to Server notification settings。可使用 Apply in App Store Connect 自动配置；手动配置时：

1. 复制该应用的完整 Apple Server Notification URL。
2. 在 App Store Connect → 应用 → App Information → App Store Server Notifications，将 URL 分别填入 Production Server URL 和 Sandbox Server URL。
3. 两者选择 Version 2 并保存。按后台提供的测试能力检查连通性，并在后续沙盒交易中检查 RevenueCat 通知接收状态。

永久商品的退款自动同步依赖这项配置。本项目无需为此另外部署订单服务器。[RevenueCat Apple 通知说明](https://www.revenuecat.com/docs/platform-resources/server-notifications/apple-server-notifications)

## 四 配置商品 权益与 Offering

### 导入 Apple 商品

进入 RevenueCat → Product catalog → Products，为刚创建的 App Store 应用导入商品 `app.altriayu.jellume.pro.lifetime`。若手动新增，商品标识必须逐字一致，确认类型为 Non-Consumable。[RevenueCat 一次性商品说明](https://www.revenuecat.com/docs/platform-resources/non-subscriptions)

### 绑定付费 pro 权益

进入 Product catalog → Entitlements → New entitlement：Identifier 填 `pro`，显示说明可填 Jellume Pro。打开该权益，使用 Attach 关联刚导入的 Apple 永久商品。

**商品必须关联到 `pro`。** 仅在 Offering 中添加商品不能保证购买后获得本项目检查的权限。[RevenueCat 权益说明](https://www.revenuecat.com/docs/getting-started/entitlements)

### 建立独立的 7 天免费体验

按照 [Apple 审核指南 3.1.1](https://developer.apple.com/app-store/review/guidelines/) 的非订阅试用规则，在 Apple 另建 Non-Consumable：商品 ID 为 app.altriayu.jellume.trial7days，显示名称为 7-day Trial，价格为免费（$0），补齐地区、描述和审核截图。客户端会在领取前披露 7 天时长、可用功能、到期失去访问权限及永久版的商店价格。

在 RevenueCat 的 Jellume iOS 中导入同一 SKU，类型为 Non-consumable；新建独立权益 jellume_trial 并只关联此免费 SKU。**不得将它关联付费权益 jellume_pro / pro。** 在实际 Offering（例如 default_2）另加 Custom Package trial_7days，选择免费商品；保留原有 Lifetime Package 和付费商品。

本机设置 RC_TRIAL_ENTITLEMENT_ID=jellume_trial、RC_APPLE_TRIAL_PRODUCT_ID=app.altriayu.jellume.trial7days，重新构建。用户点击开始后由 Apple 确认领取，客户端按原始交易时间计算连续 7×24 小时；到期后仍须手动买断，不发起自动扣费。恢复不会重新计时，退款或撤销后不开放访问。此方案目前仅适用于 iOS。后台建档不等于 Apple 商品已可用，还须完成协议并进行真实 Sandbox / TestFlight 验证。

### 建立 Lifetime Package

进入 Product catalog → Offerings，新建 Offering，Identifier 可填 `default`，然后：

1. 在该 Offering 中 Add package。
2. 从标准类型中选择 Lifetime，确认 Package 标识是 `$rc_lifetime`。
3. 在 Apple App Store 产品位置选择刚导入的永久商品。
4. 保存，将该 Offering 设为 Default Offering。

本机 `RC_OFFERING_ID` 留空时，客户端使用 RevenueCat 返回的 current Offering；默认 Offering 在无其他定向规则时成为 current。首次配置可暂不设置实验或定向规则。也可以将 `RC_OFFERING_ID` 明确设为 `default`，但若写错，客户端不会回退到其他 Offering。[RevenueCat Offering 说明](https://www.revenuecat.com/docs/offerings/overview)

配置完成后应能核对以下两条付费关系；免费体验另用前述独立权益与 Custom Package：

```text
Apple 永久商品 app.altriayu.jellume.pro.lifetime
  → 关联 Entitlement pro → 决定购买后的访问权限

Offering default
  → 标准 Package $rc_lifetime
  → 关联同一个 Apple 永久商品 → 决定购买页显示的商品
```

目前应用已经自行绘制购买页，无需额外建立 RevenueCat 托管 Paywall。只发布 iOS 时可以先完成 Apple 商品关联，Google Play 配置以后再补。

## 五 填写本机编译配置

在 RevenueCat 的 iOS 应用设置或 API Keys 入口，复制该 App Store 应用的公开 SDK Key，前缀为 `appl_`。公开 SDK Key 可用于客户端；`sk_` 私有 API Key 和 Apple `.p8` 只用于后台。[RevenueCat API Keys 说明](https://www.revenuecat.com/docs/projects/authentication)

在项目根目录创建本机配置。下面命令仅在文件不存在时从模板复制，已有配置会保留：

```sh
if [ ! -e .env.revenuecat.json ]; then
  cp config/revenuecat.example.json .env.revenuecat.json
fi
```

用编辑器填写，示例中的 Key 和 `example.com` 地址必须替换成自己的真实配置：

```json
{
  "RC_APPLE_SDK_KEY": "appl_REPLACE_WITH_YOUR_PUBLIC_SDK_KEY",
  "RC_GOOGLE_SDK_KEY": "",
  "RC_ENTITLEMENT_ID": "pro",
  "RC_OFFERING_ID": "",
  "RC_TRIAL_ENTITLEMENT_ID": "jellume_trial",
  "RC_APPLE_TRIAL_PRODUCT_ID": "app.altriayu.jellume.trial7days",
  "SUBSCRIPTION_PRIVACY_URL": "https://example.com/privacy",
  "SUBSCRIPTION_TERMS_URL": "https://example.com/terms"
}
```

| 字段 | 填写规则 |
| --- | --- |
| `RC_APPLE_SDK_KEY` | 该 RevenueCat App Store 应用的真实 `appl_…` 公开 Key |
| `RC_GOOGLE_SDK_KEY` | 仅发布 iOS 时留空 |
| `RC_ENTITLEMENT_ID` | `pro`，大小写须与后台一致 |
| `RC_OFFERING_ID` | 留空使用 current，或填写实际 Offering ID |
| `SUBSCRIPTION_PRIVACY_URL` | 可公开访问的有效 HTTPS 隐私政策 |
| `SUBSCRIPTION_TERMS_URL` | 可公开访问的有效 HTTPS 使用条款 |

代码沿用 `SUBSCRIPTION_` 参数名，付费新购只提供永久版，iOS 另提供独立的免费体验领取。缺少有效法律链接时购买按钮禁用；缺少有效 SDK Key 时正式版会显示服务未开放。配置通过编译注入，修改 JSON 后需要重新构建，Hot Reload 不会更新这些值。该本机文件已被忽略，不提交。

当前应用不以媒体服务器账号作为 RevenueCat 身份，而是使用匿名计费身份。用户重装后应使用同一 Apple 商店账号执行恢复购买；不要把 Jellyfin 或 Emby 登录资料填入 RevenueCat 用户字段。若调整 RevenueCat 的 Restore Behavior，应复验重装与恢复。匿名身份不保证 iOS 与 Android 购买共享。[RevenueCat 恢复行为说明](https://www.revenuecat.com/docs/projects/restore-behavior)

## 六 测试购买

### 没有真机时使用 StoreKit 本地测试

仓库已提供 `ios/JellumeLocal.storekit` 和独立共享 Scheme `Jellume-StoreKit`。先用本机 JSON 和 `RC_ENABLE_IN_DEBUG=true` 构建 iOS 模拟器 debug 包，再在 Xcode 中选择该 Scheme 与专用测试模拟器运行，具体命令见 [README 的模拟器购买说明](README.md#revenuecat-配置)。测试商品为美国测试商店的 `$1.99` 永久版，实际 App Store 价格不受影响。

本地测试不需要沙盒 Apple 账号，不会实际扣费；可检查商品展示、取消、购买、恢复、重启和 Xcode 本地撤销。它不能证明 Apple 实际商店交易、服务器通知或真机播放正常。后续可通过 TestFlight 邀请有 iPhone 的测试人员验证；上传归档不要求连接实体 iPhone。正式归档使用 Runner Scheme，保留专用 StoreKit Scheme 供本地调试。[Apple StoreKit 本地测试说明](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/overview-of-testing-in-sandbox)

### 有真机时使用 Apple 沙盒

在 App Store Connect → Users and Access → Sandbox Testers 创建专用沙盒账号。在当前 iOS 的 Settings → Developer → Sandbox Apple Account 登录；位置以系统版本为准。使用专用测试设备或先保护好自己的连接资料。[RevenueCat Apple 沙盒说明](https://www.revenuecat.com/docs/test-and-launch/sandbox/apple-app-store)

在项目根目录执行，把占位符替换为真实设备 ID：

```sh
flutter devices
flutter run -d <iPhone设备ID> \
  --dart-define=RC_ENABLE_IN_DEBUG=true \
  --dart-define-from-file=.env.revenuecat.json
```

`RC_ENABLE_IN_DEBUG=true` 让 iOS debug 构建启用商店付费流程。这里使用真实 `appl_` Key 和 Apple Sandbox；如果改用 RevenueCat Test Store 的 `test_` Key，只能验证其测试商店，不能替代 Apple 交易验证。release 会拒绝 `test_` Key。

至少逐项验证：

- 未购买时显示一次性商品名称、价格和有效法律链接，取消购买后不解锁。
- 完成沙盒购买后，客户端解锁；RevenueCat Customers 中可看到该一次性交易及有效 `pro`。查看时启用 Sandbox Data。
- 退出并重启后保持正确权益；专用环境中重装后，使用相同 Apple 商店账号恢复购买成功。
- 模拟待确认、网络失败与重试，不应错误解锁或引导已购用户重复支付。
- 在沙盒支持的退款测试路径中撤销购买，核对 Apple 通知、RevenueCat 权益以及客户端刷新后的状态。
- 断网与恢复联网行为符合 README 中最多 24 小时的验证缓存限制。

Apple 后台商品尚未正式审核通过时可以进行沙盒测试。模拟网关与 Test Store 测试不能作为真实 Apple 购买验收结果。

## 七 构建并上传 TestFlight

准备正式候选版本时，串行执行仓库要求的检查和发布构建。先将下面的版本与构建号改成此次要上传的值，每次新上传使用未使用过的构建号：

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug
flutter build ipa --release \
  --build-name=1.0.0 \
  --build-number=1 \
  --dart-define-from-file=.env.revenuecat.json
```

归档位于 `build/ios/archive/`，IPA 位于 `build/ios/ipa/`。用 Finder 打开实际生成的 `.xcarchive`，在 Xcode Organizer 执行 Validate App，解决验证问题后 Distribute App → App Store Connect → Upload。也可使用 Apple Transporter 上传生成的 IPA，选择其中一种上传方式即可。[Flutter iOS 发布说明](https://docs.flutter.dev/deployment/ios)

使用上述带参数的 Flutter 命令生成候选归档，避免直接重新 Archive 时遗漏编译配置。TestFlight 包同样使用真实 `appl_` Key；其内购由 Apple 沙盒处理。构建处理完成并补齐出口合规资料后，在 TestFlight 创建内部测试组，添加有权限的内部测试人员并安装；外部测试按后台要求另走 Beta 审核。[Apple TestFlight 说明](https://help.apple.com/xcode/mac/current/en.lproj/dev2539d985f.html)

在 TestFlight 再次检查购买、恢复、启动和真实媒体播放，确认发布归档包含正确配置。测试购买不会变成正式商店的永久购买记录。[RevenueCat TestFlight 说明](https://www.revenuecat.com/docs/test-and-launch/sandbox/apple-app-store)

## 八 准备商店审核并发布

在 App Store Connect 补齐下列资料，并选择经过 TestFlight 验证的构建：

- 应用介绍、关键词、分类、版权、支持网址及真实功能截图，覆盖支持的 iPhone 和 iPad 尺寸。
- 隐私政策、App 隐私问卷、年龄分级、内容版权和目标销售地区要求。根据实际 SDK、后台及数据用途申报 RevenueCat 的匿名计费身份和交易处理。
- 审核联系方式和完整操作步骤。提供审核人员可从外网访问的专用媒体服务器及测试账号，内容使用合成或有权分发的素材；开发机 `127.0.0.1:5277` 不能直接作为审核服务器。
- 解释先进行永久解锁购买、再连接媒体服务器的步骤；审核账号是媒体测试账号，不提供开发者 Apple 账号。审核说明中给出购买、恢复和播放的操作路径。
- 准确描述现有能力：本地文件、网络链接、IPTV 仍是占位，不列为已实现功能；当前没有 iOS 系统画中画。

测试服务应在审核期间保持可用。[Apple 审核准备说明](https://developer.apple.com/app-store/review/)

本项目有 WebDAV 的 PBKDF2-SHA256 与 AES-256-GCM 加密同步，需按实际实现填写出口合规问卷，确认所需材料后再设置相关声明；不要为消除提示直接声明“没有加密”。[Apple 加密申报说明](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation)

**首次 Non-Consumable 商品与应用版本必须在同一审核提交中。** 在内购商品页面 Add for Review，并确认 App Review 的同一个草稿提交内包含应用版本与永久商品，再 Submit for Review。只有创建商品、导入 RevenueCat 或上传构建都不会自动完成这一步。首次发布可选择手动发布，待应用与商品均审核通过后再上线。[Apple 首次内购提交说明](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/)

## 常见问题排查

| 现象 | 优先检查 |
| --- | --- |
| 显示服务未开放 | 是否传入 JSON；是否使用该 iOS 应用的 `appl_` Key；JSON 修改后是否重新构建 |
| 购买按钮禁用 | 两个法律链接是否为有效 HTTPS 地址且内容可访问 |
| 商品列表为空 | Apple 商品和地区、协议状态；RevenueCat 商品 ID；current Offering；标准 `$rc_lifetime` Package；指定 Offering ID 是否写错 |
| 永久商品有价格，但免费体验按钮不可用 | 单独核对免费 SKU 是否由 Apple 返回、价格是否为零、独立体验权益及 Custom Package 是否一致；显式刷新需等 SDK 同步套餐，普通 getOfferings 可能立即返回旧缓存。1.0.0 (4) 已接入同步读取；完全退出重开可重建当前进程的缓存。不能只凭本地 StoreKit 文件测试通过判断真实商店可用 |
| 密钥验证失败 | 是否混淆两种 `.p8`；Issuer ID、Key ID、Bundle ID 是否匹配；密钥是否有效 |
| Apple 购买成功但未解锁 | In-App Purchase Key 是否有效；商品是否绑定 `pro`；本机权益 ID 是否一致；RevenueCat 是否有对应沙盒交易 |
| 看不到测试交易 | RevenueCat 是否开启 Sandbox Data；是否误看其他 Project、App 或用户 |
| 退款后未及时撤权 | Production 和 Sandbox 是否都配置 V2 通知；通知是否送达；客户端是否完成权益刷新 |
| 重装后无法恢复 | 是否为同一 Apple 商店账号；是否执行恢复购买；RevenueCat Restore Behavior 与匿名身份关联情况 |
| 无法重复测试首次买断 | Non-Consumable 会保留 Apple 购买历史；使用沙盒清理购买历史功能或新测试账号，仅删除 RevenueCat 用户不能清除 Apple 历史 |
| 后台找不到首次内购提交入口 | 检查内购商品必填项，并从商品 Add for Review 加入包含新应用版本的同一个审核草稿 |

## 发布前核对

- [ ] Apple 会员、协议、银行和税务状态正常，Release 签名通过。
- [ ] Apple 永久商品的类型、价格、地区、本地化和审核资料齐全。
- [ ] RevenueCat 的 Apple 购买密钥验证正常，商品关联 `pro` 和标准 `$rc_lifetime`。
- [ ] Default Offering 或明确指定的 Offering 正确，正式包使用 `appl_` Key。
- [ ] Apple Production 和 Sandbox V2 通知均已配置并检查接收情况。
- [ ] 隐私政策、条款可访问，隐私及出口合规资料与实际行为一致。
- [ ] 真机沙盒和 TestFlight 的购买、取消、恢复、重装、退款及失败路径已记录实际结果。
- [ ] 候选版本完成仓库检查与原生验收，审核用媒体服务可从外网访问。
- [ ] 应用版本与首个永久商品进入同一审核提交，发布方式已确认。

本清单用于记录每次发布的实际状态；仓库已有的历史构建和合成测试记录不能代替本次真实商店验收。
