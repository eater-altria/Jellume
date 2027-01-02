# Jellume Connect 协议与安全边界

[使用和架构](../../CONNECT.md) · [媒体定位](media.md) · [验证](testing.md)

协议版本为 `1`。电视持有授权、输入草稿、页面、播放和队列状态。Dart 端以 [protocol.dart](../../lib/core/connect/protocol.dart) 的指令表、[security.dart](../../lib/core/connect/security.dart) 和 [state.dart](../../lib/core/connect/state.dart) 的投影为准。网页实现见 [connect-channel.mjs](../../assets/remote/connect-channel.mjs)。传输层不操作页面，控制器只能提交意图。

## 信任前提

- 使用可信局域网。电视只绑定选中的本机局域网地址。手机只连接二维码指定的数字 IP 和端口，不将媒体服务器代理用于该连接。发现只提供候选地址。只有已配对设备能证明它持有对应凭据。
- 扫码链接形如 `http://<IP>:<port>/connect#<ticket>`，IPv6 使用方括号。片段不随 HTTP 请求发送。网页读取后立即移除片段。系统相机、浏览器、剪贴板和截图仍可能保留链接，不要转发或记录二维码。
- 电视通过 HTTP 加载网页，首次下载脚本的完整性依赖网络。主动中间人可以替换代码并读取片段。应用层加密无法解决这个问题。在不可信网络中不要使用该功能。手机应用内扫码使用本机已安装代码。所有配对都应核对双方数字。
- [MDN 对 Web Crypto 的说明](https://developer.mozilla.org/en-US/docs/Web/API/Crypto/subtle)要求在安全上下文使用 `subtle`。局域网 HTTP 走随应用打包的 AES-GCM 和 HKDF/SHA-256 实现，随机数用 [getRandomValues](https://developer.mozilla.org/en-US/docs/Web/API/Crypto/getRandomValues)。运行时无需 CDN。依赖、锁文件和许可证保存在 [tool/connect_web](../../tool/connect_web) 和生成模块内。
- Connect v1 用预共享密钥握手和独立方向密钥。它没有前向保密性。不要把它当作经过外部审计的通用安全传输协议，或用它代替媒体源的 HTTPS、证书和逐连接 HTTP 授权。

## 配对与握手

```mermaid
sequenceDiagram
  participant C as 手机或网页
  participant H as 电视 Host
  participant U as 电视用户
  U->>H: 打开配对页，生成限时单次票据
  C->>H: 通过 /connect/ws 升级
  H-->>C: challenge，hostId 与全新 sessionId
  C->>H: authenticate，deviceId、clientNonce、加密 hello
  H->>H: 验证证明、能力与票据，原子占用票据
  H-->>C: waiting
  H->>U: 设备名、验证码和授权选项
  U->>H: 核对后允许或拒绝
  H-->>C: approved，授予的设备身份和新凭据
  C->>H: ready
  H-->>C: snapshot，权限和完整授权视图
  H->>H: 收起配对页，保留会话
```

1. 票据来自 32 字节系统安全随机数，默认 180 秒，采用无填充、规范化 Base64URL。QR 显示、手动更新、过期、领取及离页都由 Host 管理。用户未同意前不可执行指令。默认焦点在拒绝。一次输入在展示二维码前锁定发起搜索的控件，刷新票据不会更换目标。退出配对页后，核对账号、控件、焦点和输入会话才允许发送内容。若原字段无法恢复、含敏感内容、超长或仍在组字，授权失效。
2. 只接受 `GET /connect/ws`，`Host` 和 `Origin` 必须与电视实际监听的 IP、端口及 HTTP 来源匹配。拒绝查询字符串、请求体、任意文件名、其他来源和不允许的对端。静态文件白名单、CSP、同源资源策略、不缓存、禁嵌入和连接预算参照 [OWASP WebSocket 安全指南](https://cheatsheetseries.owasp.org/cheatsheets/WebSocket_Security_Cheat_Sheet.html)。Host 和 Origin 检查不能代替配对。
3. 两个明文文本问候均包含 `protocolVersion` 和 `messageType`，最多 4096 字符。电视的 `challenge` 给出固定的 16 字节 `hostId` 和本次随机的 24 字节 `sessionId`。控制端的 `authenticate` 包含 `deviceId`、24 字节随机 `clientNonce` 与 `proof`。首次配对用字符串 `pair`，重连用 16 字节设备 ID。二进制字段在文本中统一用无填充 Base64URL。
4. 使用 [HKDF-SHA-256](https://www.rfc-editor.org/rfc/rfc5869.html)。输入是票据或已记住的 32 字节配对密钥。盐依次拼接两个解码后的随机值 `sessionId`、`clientNonce`。上下文为 UTF-8 的 `Jellume Connect/1/<hostId>/<deviceId>`。输出 68 字节。前 32 字节用于控制端到电视，随后 32 字节用于电视到控制端，末尾 4 字节按大端无符号数取模 1000000，补零为六位核对码。六位码无法单独建立连接。
5. 每个方向从序号 0 开始，使用 AES-256-GCM。96 位 nonce 为 8 个零字节和 32 位大端序号。AAD 两个字节依次为版本号和方向，控制端发出为 0，电视发出为 1。二进制帧为 UTF-8 JSON 的密文后接 16 字节标签，nonce 不上传。严格连续校验，两侧派生新的连接密钥。认证、序号或会话校验失败即终止，计数器耗尽后不得复用。参见 [RFC 5116 的 nonce 约束](https://www.rfc-editor.org/rfc/rfc5116.html#section-3.1)。
6. `proof` 封装第一条已加密 `hello`，其负载含 `name`、`type`、`code`、`capabilities`。电视在证明有效后才消费票据和请求批准。已授权重连无需再传原密钥或再次批准。初次 `approved` 在加密通道内下发每设备独立随机凭据。确认 `ready` 后才发布状态。重复登录同一设备替换旧连接。长期授权仅供原生应用，由双方平台安全存储保存，不写入媒体备份、普通偏好、诊断或网页存储。

设备断开后即释放控制权。若手机无法清除上次选台偏好，另在安全存储写入 `resumeBlocked`，阻止重启时误连原电视。手动重连并保存成功可恢复自动重连。电视撤权时立即让旧会话失效，尝试写入中断标记并保存收紧后的授权表。即使标记写入失败，仍会尝试删除安全存储中的旧凭据。若重启后仍有中断标记，会清除不确定的授权并要求重新配对。安全存储和偏好同时不可写时设备会提示存储错误，不能保证操作跨重启生效。请先解决存储问题，再核对设备列表并重新撤销。

## 命令与事件

```mermaid
sequenceDiagram
  participant P as 控制端
  participant H as 电视会话
  participant B as 业务桥
  participant L as 本地播放器
  H-->>P: snapshot，stateRevision 1
  P->>H: command，requestId，playback.seek
  H->>H: 鉴权、限流、去重、关联取消
  H->>B: 校验播放实例、能力和参数
  B->>L: 进入现有播放器跳转逻辑
  L-->>B: 位置、播放或缓冲事件
  B-->>H: 局部状态和执行结果
  H-->>P: event，递增 stateRevision
  H-->>P: result，原 requestId
```

- 每条密文消息包含 `protocolVersion`、`messageType`、`sequence`、`sessionId`、`timestamp` 和对象 `payload`。时间戳是发送端 Unix 毫秒。防重放由新会话、序号和认证保证，无需两台设备校时。
- `command` 还包含随机 16 字节 `requestId`、`action` 和已知的 `stateRevision`。`result` 对应相同请求，失败携带 `errorCode`。结果与状态事件可能先后交错。UI 以电视状态为准。失败码由本机翻译，不回传原始异常。
- `snapshot` 在顶层给出 `host` 和 `permissions`。`event` 使用两级差量。一级是 `navigation`、`input`、`playback`、`queue`、`artwork` 或 `technical`，二级是字段。`null` 删除，数组及更深对象整体替换。修订号按接收者独立递增。切换设备、重连、权限变化和状态冲突重新收取投影。不要把旧控制动作重发到新会话。
- 按键携带 `key` 和页面 `revision`。输入提交携带 `inputSessionId`、`revision`、`text`、`selection.base` 和 `selection.extent`。选择区按 UTF-16 偏移，拒绝拆分代理对。组合中的字符暂留输入法，编辑只更新电视草稿。首个编辑获得所有权，断开、失焦、提交、取消或本地修改释放旧会话。方向重复由控制器限速，松开和断开停止。长按确认是单独的 `longSelect`。
- `maxLength` 与选区都以 UTF-16 代码单元计数。超出上限时保留本机文本，待用户缩短后再同步。电视拒绝包含敏感内容的草稿时，允许原编辑者修正或取消。网页离开时尝试取消未提交的输入。仅暂时隐藏时先暂停同步，若隐藏 30 秒后仍占用该字段则尝试释放。系统冻结浏览器计时器时由电视在连接超时后释放。
- 原生 `sendScoped` 将可撤回的请求绑定到本机 `RequestScope`。写出前取消不会占用传输序号。写出后用同一 `requestId` 发 `cancel`，接收端只取消本会话的对应任务。迟到的答复不匹配新请求。已经起播的媒体不会被当成待办请求关闭。
- 播放命令要求当前 `playbackId`。例如 `playback.setPlaying` 使用布尔 `playing`，`playback.seek` 使用整数 `positionMs`。所有控制器的播放器操作串行进入业务层。电视关键事件即时推送，稳定播放约每秒校准一次。`info.subscribe` 仅在面板需要时开启，最后一个订阅者离开后停采。
- 1.39.8 新增可选的接续校验。具备播放信息、播放控制和媒体启动授权的原生应用可以从 `media.current` 和指定起点的 `media.play` 结果读取 `seekRevision`、`seekable`、`playing` 及 `positionMs`。校准使用 `playback.seek`，除目标位置及实例外同时提交 `expectedSeekRevision` 和 `expectedPositionMs`。暂停源端的 `playback.handoff` 也可携带这对字段。显式跳转后旧修订失效，位置偏差超过 4 秒时拒绝按旧位置执行。普通跳转仍只发送实例和目标位置。
- `queue.page` 按 `revision` 和 `offset` 读取，单页最多 80 行。删除、跳转、移动使用稳定条目 ID。`queue.move` 的 `beforeId` 为目标前插位置，空值移至末尾。`queue.thumbnail` 仅接受当前队列中存在的 ID。原生端在播放信息和媒体启动授权同时有效时可收到 `libraryArt` 或 `queueArt` 缓存提示。浏览器只收到经过处理的缩略图。
- 从 1.39.6 起，原生控制器看到 `queue.match` 标记为真时，可发送同名只读指令。它要求播放信息、媒体启动和队列管理三项权限。请求含 `revision` 和 1 至 128 个唯一的 `keys`。键为 [queue_membership.dart](../../lib/core/connect/queue_membership.dart) 定义的小写 SHA-256 十六进制摘要。响应包含相同的修订号和 `entries` 数组，每项只返回命中的 `key` 和队列行 `id`。自 1.39.7 起，遇到一个摘要对应多行时，响应中的 `ambiguous` 数组会列出这类摘要，`entries` 跳过这些行。选片页提示用户前往队列确认具体项目，避免误删。匹配结果不转交原始地址、文件路径或认证参数。浏览器及未获全部权限的控制端无法查询。

## 授权与运行边界

| 权限 | 可用操作 | 额外保护 |
| --- | --- | --- |
| `navigation` | 导航、请求打开配置页 | 路由动画、物理确认页、敏感控件和弹窗阻止穿透。播放器内还需播放控制。 |
| `textInput` | 申请输入、草稿、提交、取消 | 单次输入只限搜索。字幕及弹幕搜索还需播放信息和控制权。敏感字段不注册。 |
| `playbackControl` | 暂停、定位、换轨、播放选项 | 动态能力随当前后端变化。电视菜单还需导航权，接续还需媒体启动权。 |
| `mediaLaunch` | 打开详情、播放、接续、追加 | 浏览器不接受任意定位。浏览器可以在电视上操作焦点，启动播放还需要播放控制。 |
| `playbackInfo` | 当前媒体、队列、技术面板 | 受控缩略图，无播放源登录信息或流地址。 |
| `queueManagement` | 排序、移除、模式、清空、播放队列项 | 播放还需控制，追加还需媒体启动和信息权限。 |
| `configuration` | 独立的原有手机配置流程 | Connect 普通会话永不授予，`config.open` 仅请求打开电视页面。 |

通过遥控器打开配置时，默认随该控制器断开而结束。在用同一部手机切换到系统相机前，用电视实体遥控器选择「用这部手机扫码」。电视作废原码，按独立配置入口重新发码，允许手机离开遥控页面。旧连接和未决确认均不能继承。配置必须单独扫码并在电视上再次确认。退出配置页、切到后台或闲置十分钟会关闭配置连接，普通遥控的长期授权不受影响。

| 资源 | v1 上限与处置 |
| --- | --- |
| 帧与在途请求 | 控制端帧 24 KiB，电视帧 512 KiB，已含认证标签。每会话最多 12 个在途请求。写入排队有界，超时取消。 |
| 连接 | 最多 12 个并发对端，最多 32 条设备记录。临时断网重连窗口默认两分钟。一次输入最多三分钟。 |
| 频率 | 每秒 14 个导航动作、10 个一般操作、4 次入队、1 个播放启动、详情或配置请求，短时突发分别可到 16、14、8、2。每设备记住最近 512 个请求 ID。去重不跨进程或重启。 |
| 超时 | 导航 2 秒，输入 6 秒，启动媒体、切集等最长 120 秒，其余 25 秒。`cancel` 取消未完成工作。已提交给播放器的副作用不能用超时回滚。 |
| 心跳 | `ping` 与 `pong` 间隔 15 秒，失联约 45 秒后释放。`end` 主动断开。七次快速重试后仅当前记住的电视可在前台低频重试。 |
| 关闭码 | 4401 未授权、4403 拒绝、4404 过期、4406 不兼容、4410 主动断开、4412 忙、4422 无效、4429 限流、4450 存储失败。 |

## 扩展指令

1. 在 `connectActions` 中注册动作，定义精确参数、权限交集、超时、错误码和幂等语义。为敏感操作增加物理确认。
2. 通过 `ConnectBus.bind` 注册对应业务处理器。核对当前实例、路由或修订，异步等待后再次检查 `command.check()` 及目标身份。销毁时解除绑定。
3. 只在可用时发布动作。先加状态白名单与权限投影，再更新 Flutter、网页、翻译和测试。不可把任意后端对象直接作为消息返回。
4. 加入成功、断线、重放、过期版本、越权和跨实现回归。新增可选字段可兼容旧端，变更密文或原有字段语义时升级协议版本，并明确拒绝未知版本。
