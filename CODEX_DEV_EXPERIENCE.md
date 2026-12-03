# 用 Codex 从零打磨一款 120 Hz 液态玻璃 Flutter 影音客户端：约束、自动化验证与踩坑复盘

这篇文档是对 **Jellume**（`MyJellyfinClientMobile`）开发过程的系统复盘，记录了我如何以 **Codex** 为主力（辅以多模型交叉审阅），从零构建并持续打磨一款跨 iOS / Android 的原生影音客户端。

重点不是展示“AI 一句话生成 Demo”，而是分享在**真实复杂工程**里，如何解决 AI 编程最容易失控的四个问题：

1. **怎么用 `AGENTS.md` 给 AI 立规矩**，让它在几十轮迭代里不越界、不偷懒、不反复踩同一个坑；
2. **怎么用外部接口驱动模拟器与真机做自动化验证**，打破 AI“只能写代码、看不到真实渲染和系统交互”的盲区；
3. **怎么围绕性能与视觉反复打磨**，用实测数据驱动决策，不合格就果断回滚；
4. **真实踩过哪些深坑**，以及如何把每一次事故固化成脚本和规则。

---

## 一、项目总览：用 AI 交付的工程长什么样？

### 1.1 项目定位

**Jellume** 是一款基于 Flutter 的独立移动客户端，面向 iOS 与 Android，用于连接用户自己的 Jellyfin / Emby 媒体服务器。它参考相邻桌面项目 `MyJellyfinClient` 的协议、功能与玻璃视觉风格，独立适配到手机与平板的触控界面，在运行和构建上不依赖桌面项目，也不会读取桌面端保存的私人账号。

### 1.2 当前代码与验证体量

截至本轮复盘，仓库的代码与测试资产分布如下（仅统计受版本控制的核心源码与脚本）：

| 模块 | 路径 | 规模 | 职责 |
| --- | --- | ---: | --- |
| 业务源码 | `lib/` | 51 个 Dart 文件，约 17,152 行 | 核心协议、状态与分页、UI、四语本地化、播放器与弹幕、加密同步 |
| 本地液态玻璃库 | `packages/liquid_glass_widgets/` | Fork 自上游 `1.20.0`，演进至 `1.20.0+jellume.3` | 面向移动端 120 Hz 深度优化的液态玻璃组件与 GLSL 着色器 |
| 播放器原生着色器 | `shaders/` | 2 个文件 | 播放页独立折射玻璃着色器与回退支持 |
| 单元与组件测试 | `test/` | 32 个文件，约 8,124 行（220+ 项用例） | 协议鉴权、请求取消/迟到响应、加密互操作、缓存、设置、布局与玻璃渲染 |
| 原生集成测试 | `integration_test/` | 28 个文件，约 4,538 行 | 真实 iOS 模拟器 / Android 模拟器与真机的端到端功能、视觉与性能回归 |
| 外部验证与构建脚本 | `tool/` | 12 个脚本，约 1,020 行 | 合成媒体服务器、素材生成、手势桥、系统 UI 桥、帧率采样、APK AOT 校验 |
| 本地验收截图（已忽略） | `docs/verification/` | 累计 300+ 张 | 手机/平板、深浅色、1.5 倍大字号、四语、横竖屏播放等真实渲染留档 |

### 1.3 已落地的主要能力与诚实边界

- **连接与安全协议**：支持 Jellyfin / Emby 多服务器管理、长按排序与反向代理路径前缀；对齐已验证的 `SenPlayer/6.2.2` 连接协议；凭据与设备 ID 存平台安全存储，登录密码不持久化，外部资源不追加站点凭据且拒绝跨域凭据重定向，保留系统 TLS 校验。
- **浏览、缓存与导出**：首页轮播与懒加载分区、媒体库分页/组合筛选/排序、两级图片缓存（512 MiB / 10,000 项磁盘缓存 + 按显示尺寸解码 + 智能淘汰）、整库高清长图流式导出（本地 720 px 缩放 + JPEG/PNG 流式编码 + 超 65,535 px 帧高自动转 PNG）。
- **原生视频播放**：基于 `media_kit / mpv`，支持续播与进度回传、外挂字幕下载/渲染/索引记忆、左右半屏亮度与系统媒体音量手势（含顶部防误触死区）、横向实时拖动快进/快退、Android 8+ 手动系统画中画、以及带两级缓存的密集弹幕渲染。
- **跨设备加密同步**：兼容桌面版 PBKDF2-SHA256（600,000 次）+ AES-256-GCM 密文格式，通过 WebDAV 强 ETag 条件写入、导入前预览确认与原子合并同步服务器连接。
- **移动交互与视觉**：手机底栏 / 平板侧栏自适应、跟随系统夜间模式、主题强调色联动、简中/繁中/日/英四语即时切换，以及经过三轮底层优化的液态玻璃渲染。
- **明确未宣称完成的边界**：本地文件、网络链接、IPTV 仍为占位并明确标注；iOS 系统画中画未实现；真机多机型长时温控、HDR、复杂转码和真实第三方服务器兼容性仍需独立实测。**不把“有入口”或“构建成功”当成全量验收通过**，是贯穿整个项目的基本纪律。

---

## 二、开发范式：我是如何用 Codex 驱动整个项目的？

很多开发者用 AI 写项目容易在几千行后陷入“改一处坏三处”的泥潭。这个项目能一路推进到近两万行核心业务代码 + 自定义 GLSL 着色器优化，核心靠的是一套稳定的协作节奏。

### 2.1 按“独立闭环任务”切分会话，而不是一个会话聊到天荒地老

翻看项目在 Lody 中的几十个开发会话，几乎每一次任务都是**高内聚、可独立验收的单主题**：

- 协议层：`统一客户端标识为 SenPlayer 并复刻请求行为`、`修复剧集集数显示为第 0 集的 Bug`
- 体验层：`支持夜间模式并跟随系统切换`、`实现多语言支持与语言设置`、`影视库图片缓存与智能清理`、`新增影视库高清长图海报导出`
- 播放层：`修复 App 无法选择外挂字幕`、`系统媒体音量与顶部手势死区`、`排查播放器性能瓶颈与状态机缺陷`
- 视觉与性能层：`优化底部导航栏与返回按钮液态玻璃效果`、`优化本地 liquid_glass_widgets 至 120 帧`、`优化抽屉开合动画至 120 帧`

每个任务结束都会经历：**编码 → 静态分析与单测 → 原生模拟器/真机验证 → 复查截图或性能报告 → 提交代码**。任务干净收口后，下一个任务直接开新会话，上下文不臃肿，AI 也不容易被旧思路带偏。

### 2.2 下达指令时，同时给出“量化目标”与“失败回退条件”

AI 天生倾向于“证明自己的改动有效”。如果你只说“帮我优化一下卡顿”，它可能会堆砌一堆看似高级的重绘边界或缓存，然后宣称“应该会更流畅”。

我在做液态玻璃性能攻关时，给 Codex 下达的是带**硬退路**的指令：

> “我的液态玻璃库切换到了本地自优化版本，但还是没解决卡顿，你想办法优化这个库让性能有较大幅度提升。**如果你的努力失败，性能无提升或者提升不明显，就删掉本地自优化版本，回归原版。**”
> “**使用 120 Hz 模拟器模拟，我的目标是 120 Hz。**”

这条约束非常管用：第一轮优化（`+jellume.1`）测完后，Codex 老老实实报告“三个页面没有稳定提速，详情页仍有慢帧”，没有糊弄过关，而是被迫继续深入到 GLSL 着色器单 Pass 合成，最终才啃下了 66 fps → 120 fps 的硬骨头。

### 2.3 真机截图直投 + 外部建议二次求证

在打磨 UI 细节和排查疑难杂症时，文字描述往往不如直接贴图：

- **直接贴真机 Bug 截图**：比如“影视详情页顶部往下拉，简介框会变黑”、“三张截图里的标题栏折叠行为不一致，全部对齐第二张图的实现”，让 Codex 直接对照界面状态反查组件树和滚动容器。
- **直接贴参考图并限定改动边界**：给出想要的液态玻璃卡片参考图时，同时明确“只加折射效果，不要改标题和副标题，不要改现有比例”，防止 AI 自由发挥把整个布局重构掉。
- **把别的 AI 的建议交给 Codex 去“证伪”**：排查卡顿时，我曾把向其他 AI 咨询得到的 4 条优化思路直接贴给 Codex，但不是命令它照抄，而是让它结合当前项目源码、Impeller 实际后端与真机 profile 数据去判断哪些真正有效。

### 2.4 多模型 / 多角色协作：实现与审阅分离

单纯让同一个模型写代码再自己夸自己，很容易陷入思维盲区。在后期精修阶段，我借助 Lody 配置了不同角色分工（如主力工程实现 **Codex**，与独立的审阅角色 **Kimi / Gemini**）：

1. **专项 UI/代码体检**：让独立审阅模型通读非播放器页面的布局、对比度、样式一致性和代码坏味道，输出结构化问题清单；
2. **跨会话委派修复**：将审阅结论直接委派给 Codex 执行落地与回归测试；
3. **改动后二次复核**：例如完成“所有液态玻璃按钮接入主题强调色”后，再拉起另一个模型会话做独立 Review，检查遗漏控件与可读性边界。

### 2.5 审美和体感以人为准，不满意立刻回滚

AI 可以测出 120 fps 和 0.31/255 的像素误差，但替代不了真机拿在手里的观感。项目里有过两次非常果断的回滚：

- **误改范围立刻回滚**：用 `liquid_glass_widgets` 重写浏览界面时，Codex 顺手把播放器页也改了；我直接叫停并回滚播放页，保留了原有更精致的播放玻璃材质，并将边界写进 `AGENTS.md`。
- **真机实测不好看立刻回滚**：有一轮针对底部导航栏折射和高光做了大量光学参数调整，打包装到真机上一看反而效果不好，直接一句“效果不好，回滚代码”，干净退回上一个稳定版本，绝不因为“写了很多代码舍不得删”而妥协。

---

## 三、用 `AGENTS.md` 做约束：从 9 行演化到 68 行“工程宪法”

很多项目的 `AGENTS.md` 要么空泛得像口号，要么长到几千行让模型抓不住重点。Jellume 的 `AGENTS.md` 只有 **68 行（约 6 KB）**，但几乎每一句都来自真实踩坑后的沉淀。

### 3.1 `AGENTS.md` 的三次真实演化

从 Git 历史可以清晰看到它如何随着工程复杂度生长：

1. **v1 初始化（`78068c7`，仅 9 行）**：只定义了四件事——不修改相邻参考项目、不把静态演示当完成、四层目录划分、以及基础三联验证命令（`flutter analyze` / `flutter test` / `flutter build ios --simulator --debug`）。
2. **v2 工程化定型（`ec89863`，扩至 68 行）**：建立起完整的六大约束块——目标与范围、分层与实现、安全与协议、状态与移动交互、验证要求、Git 与交付。
3. **v3 踩坑精准打补丁（`f044bed`、`7d97063`）**：
   - 发生 Android release 打包混入陈旧 `libapp.so` 事故后，直接把 `python3 tool/verify_android_release.py` 写入验证硬门槛，明确“校验不通过不得交付”；
   - 发生重写全站玻璃误改播放器页后，直接写明“浏览界面材质在 `components.dart` / `theme.dart`，播放器沿用 `playback_glass.dart` 和 `shaders/liquid_glass.frag`，两者都要支持无着色器回退”。

### 3.2 `AGENTS.md` 里最有效的六类约束

| 约束维度 | 解决的 AI 典型坏习惯 | 项目中的具体写法 |
| --- | --- | --- |
| **反“虚假完成”** | 写个静态页面或空入口就汇报“已完成” | 明确不能把静态演示、部分页面、入口存在或构建成功当完成；新增设置必须接通实际行为，不提供无效开关 |
| **严格分层** | 把鉴权、分页、存储逻辑随手复制进页面 | 明确 `core/`、`ui/`、`player/`、`sync/` 边界；避免在页面重复实现协议；不批量升级无关依赖 |
| **安全与隐私红线** | 为图省事跳过证书校验、打印密码、提交测试账号 | 保留系统 TLS 校验（禁止全局信任覆盖）；密码/口令不落盘不入日志；外部资源不带站点凭据；测试优先合成数据 |
| **异步生命周期** | 忽略页面销毁、快速切换带来的竞态覆盖 | 明确要求考虑页面隐藏、销毁、账号切换、查询切换与取消，迟到响应不得覆盖新状态 |
| **分级验证纪律** | 只跑单测或复用旧验证结果冒充本次通过 | 固定三联基础检查 + 按改动范围补充原生/release/同步验证；强调“不能将以前的验证当作本次运行结果”；强制多平台串行构建 |
| **诚实交付口径** | 夸大成果、提交构建缓存或忽略目录 | 交付必须写清**变更内容、实际执行的验证、未覆盖的范围**；禁止强行提交被 `.gitignore` 忽略的 `docs/`、`releases/`、`.tmp/`、`.signing/` |

### 3.3 写好 `AGENTS.md` 的实战心法

- **把“命令”和“判定标准”写进去，而不是只写抽象形容词**。比如写“安装前运行 `python3 tool/verify_android_release.py`，比对 ELF Build ID，不通过不得交付”，比写“请仔细检查安装包是否正确”有效十倍。
- **把高风险坑直接写成禁令**。例如明确禁止“iOS 测试后用 `--no-pub` 构建 Android release”、明确要求“保留 `proguard-rules.pro` 的 Pigeon/JNI 规则”。
- **长期约束放受版本控制的 `AGENTS.md` 和 `README.md`，临时产物放被忽略的 `docs/` 和 `.tmp/`**。这样每次新开会话或换机器，Codex 读仓库第一眼就能掌握全部红线。

---

## 四、用外部接口调用模拟器与真机做自动化验证

做原生移动端应用，AI 最大的短板是**“看不见、摸不着”**：普通的 `flutter test` 运行在宿主机虚拟环境里，没有 Impeller GPU 着色器管线、没有 `libmpv` 真视频解码、没有系统暗黑模式广播、没有真实的 Android 触摸升频和系统画中画窗口。

为了把 Codex 从“盲写代码”升级成“能自己启动环境、操控设备、抓帧率、看截图、写报告”的闭环工程师，我在 `tool/` 和 `integration_test/` 中搭建了一套**四层外部自动化验证架构**：

```mermaid
flowchart LR
    subgraph Host["开发机（Codex / Python 编排层）"]
        Fixture["tool/fixture_server.cjs<br/>合成媒体服务 :5277<br/>可控延迟 / 事件审计 / 截图落盘"]
        RunIOS["tool/run_night_mode_test.py<br/>xcrun simctl 外控"]
        RunAndroid["tool/run_android_test.py<br/>隔离构建 + AOT 校验 + 驱动"]
        Bridge["外部回环控制桥 :5278 / :5280<br/>NativeGestureBridge / 音量 / 通知栏 / PiP"]
        Sampler["tool/surface_frame_sampler.py<br/>SurfaceFlinger --latency 轮询"]
        Report["tool/performance_report.py<br/>UI/Raster + 实际呈现 FPS 报告"]
    end

    subgraph Target["专用测试设备（iOS 模拟器 / Android 120Hz 模拟器 / 真机）"]
        App["独立测试包<br/>app.altriayu.jellume.performance<br/>或专用 iOS Simulator"]
        SysUI["系统层<br/>Appearance / SystemUI / PiP /<br/>硬件音量键 / UIDocumentPicker"]
    end

    App <-->|"HTTP (iOS 回环 / adb reverse 5277)"| Fixture
    RunIOS -->|"xcrun simctl ui appearance"| SysUI
    RunIOS -->|"flutter drive + stdout 信号"| App
    RunAndroid -->|"aapt2 + ELF Build ID 校验 + flutter drive"| App
    App <-->|"HTTP 指令触发系统动作 (adb reverse/forward)"| Bridge
    Bridge -->|"adb shell input / cmd / dumpsys"| SysUI
    Sampler -->|"dumpsys SurfaceFlinger --latency"| SysUI
    RunAndroid --> Report
    Sampler --> Report
```

### 4.1 第一层：零隐私依赖的本地合成服务（`tool/fixture_server.cjs` + `tool/generate_fixture.py`）

如果自动化测试连真实家庭服务器，既慢、又不稳定、还极易在日志和截图里泄漏隐私。我们用 Python（Pillow + ffmpeg）生成合成封面、Logo 和 60 秒 H.264/AAC 视频，再用 80 行 Node.js 起了一个监听 `127.0.0.1:5277` 的合成 Jellyfin/Emby 服务器：

- **可审计真实协议**：记录每次 API 请求的方法、路径、鉴权头、`User-Agent` 以及客户端主动取消事件（`/fixture/events`），用来做协议和生命周期断言。
- **可注入网络延迟**：通过 `/fixture/control` 动态设置 `delayViews`、`delayItems`、`delayPlaybackInfo`，稳定复现“慢网络下切页取消请求、返回后恢复查询”的竞态场景。
- **内置截图接收端点**：除 `test_driver/integration_test.dart` 的 `onScreenshot` 外，还支持 `/fixture/screenshot/<name>` 把真机/模拟器画面落盘到 `docs/verification/`。

### 4.2 第二层：iOS 模拟器的外部联动与视觉回归

1. **stdout 协议 + `xcrun simctl` 实时切换系统夜间模式**（`tool/run_night_mode_test.py`）：
   - Dart 集成测试运行到需要验证“跟随系统外观”的节点时，向标准输出打印 `NIGHT_MODE_REQUEST_DARK` 或 `NIGHT_MODE_REQUEST_LIGHT`；
   - 外层 Python 脚本实时读取子进程 stdout，调用 `xcrun simctl ui <UDID> appearance dark/light` 触发真正的 iOS 系统外观广播；
   - 脚本在 `finally` 中自动恢复模拟器原有外观。
2. **原生 GPU 着色器像素级测试**（`integration_test/glass_native_test.dart`）：
   - 宿主机 Widget Test 不支持原生 Fragment Shader 滤镜，因此在专用 iOS 模拟器（及 Android 模拟器）上通过 `RepaintBoundary.toImage()` 读回真实 RGBA 像素，断言实时背景、捕获纹理、高对比度回退以及不同 `FrostSampling` 路径切换时的像素正确性。
3. **系统文件面板自动化**（`integration_test/ios_document_picker_native_test.dart`）：
   - iOS 的系统 `UIDocumentPickerViewController` 运行在 App 进程外，Flutter 测试框架无法直接点击取消按钮；
   - 测试中开启 `binding.shouldPropagateDevicePointerEvents = true`，配合桌面端 Computer Use 能力点击系统面板的取消按钮，并验证导入/保存两条链路均能安全返回空结果、且不触发任何照片库/相机权限。
4. **Lody Simulator Preview + 批量视觉截图**：
   - 开发和调样式阶段，配合 Lody 提供的模拟器预览能力实时观察真实渲染；回归阶段通过 `test_driver/integration_test.dart` 自动保存手机、平板、横竖屏、1.5 倍大字号、四语、深浅色等 300+ 张截图，由人和 AI 一起复查溢出、遮挡和对比度问题。

### 4.3 第三层：Android 模拟器与真机的外部 HTTP 桥与隔离运行器

Android 的系统交互（通知栏、画中画、实体音量键、触摸升频、刷新率）比 iOS 模拟器更复杂，我们专门写了四个 Python 外部驱动脚本：

1. **安全隔离运行器**（`tool/run_android_test.py`）：
   - 通过 `ORG_GRADLE_PROJECT_performanceTest=true` 构建独立包名 `app.altriayu.jellume.performance` 的测试 APK；
   - 用 `aapt2 dump badging` 强校验包名，profile 模式下再调用 `verify_android_release.py` 校验 Dart AOT Build ID，防止测试跑在过期代码上；
   - 使用 `--use-application-binary --keep-app-running --no-dds` 驱动测试，结束后仅 `adb shell am force-stop` 测试包，**绝不卸载设备上的任何包**。
2. **原生触摸回环桥**（`tool/native_gesture_bridge.py`）：
   - 宿主机监听 `127.0.0.1:5278` 并通过 `adb reverse` 映射给设备；
   - App 测滚动性能时，向本地回环发 `POST /swipe`，宿主机先通过 `dumpsys activity activities` 校验 `topResumedActivity` 必须是隔离测试包（防止误操作用户其他应用），再下发 `adb shell input touchscreen swipe`，触发真实的系统级触摸升频。
3. **系统窗口与硬件按键桥**（`tool/run_playback_window_test.py`、`tool/run_system_volume_test.py`）：
   - `run_playback_window_test.py` 用随机一次性 `token` 鉴权，响应 App 发来的 `/shade`、`/collapse`、`/home`、`/foreground`、`/pinned`、`/toggle`、`/close` 请求，驱动真实通知栏下拉、Home 退后台、手动进小窗、点击小窗播放/暂停与关闭；截取小窗画面验证时**只裁剪 `pinned_bounds()` 对应的合成视频窗口区域**，绝不截取周围桌面隐私。
   - `run_system_volume_test.py` 通过 `adb forward tcp:5280` 轮询 App 测试阶段，在对应时机发送真实硬件音量减键（`input keyevent 25`）和顶部左右下划通知/控制抽屉手势，并在 `finally` 中自动恢复设备原有媒体音量。
4. **SurfaceFlinger 实际呈现帧率采样**（`tool/surface_frame_sampler.py` + `tool/performance_report.py`）：
   - 监听测试日志中的 `BROWSE_BENCH_BEGIN / END` 标记，每 0.3 秒轮询 Flutter 独立 `SurfaceView` 的 `dumpsys SurfaceFlinger --latency` 128 帧环形缓存并去重，取第二列 `actualPresentTime`（过滤 `0` 和未完成 fence）；
   - 结合 `MIUIInput` 的 `ACTION_DOWN / UP` 时间戳界定有效手势窗口，分别报告 **Flutter UI/Raster 耗时** 和 **屏幕真实呈现 FPS / P99 帧间隔**；
   - 甚至给采样与统计工具本身写了单元测试（`tool/test_performance_tools.py`），确保不会误用期望时间、不会把空样本报成达标、也不会误过滤真实的 24 ms 慢帧。

### 4.4 第四层：可复现的 120 Hz 专用模拟器基准环境

为了不用每次调一点 Shader 都频繁插拔真机，我们把 Android 15 ARM64 专用模拟器以 `-vsync-rate 120` 启动，将系统最低/最高刷新率锁定到 120 Hz（SurfaceFlinger 刷新周期 `8,333,333 ns`，先测系统列表拖动确认可跑出 `118.88 fps`），从而在 Mac 本地就能随时跑出稳定、可对比的 120 Hz A/B 压测数据。

---

## 五、如何反复打磨效果：三个硬核实战案例

### 案例 1：把密集弹幕 UI / Raster 耗时削减约 95%

- **定位方法**：在 Android 真机（120 Hz，Impeller Vulkan）运行 profile 套件，注入每秒 30 条中英文长文本（共 1,800 条）弹幕压测。基线数据显示：UI 平均耗时 `45.19 ms`（P99 `49.14 ms`），**100% 的 UI 帧超过 16.67 ms**，Raster 平均 `11.48 ms`。
- **两阶段拆解优化**：
  1. 发现原实现每帧遍历两个弹幕时长的回放窗口，为大量根本不会显示的候选弹幕反复创建、排版、销毁 `TextPainter`。先加上 1,024 项排版缓存后，UI 均值骤降至 `1.62 ms`，但文字阴影重复光栅化仍把 Raster P99 顶在 `24.62 ms`。
  2. 再加第二层缓存：仅为实际可见文字按设备像素比生成带阴影离屏纹理（预算 24 MiB，单边超 4,096 px 或超预算自动回退矢量绘制），并在替换弹幕、像素比变化或销毁时释放。
- **配对复测结果**：UI 平均耗时 `45.19 → 2.41 ms`（降幅约 **94.7%**），Raster 平均耗时 `11.48 → 0.59 ms`（降幅约 **94.9%**），468 帧样本中 60 Hz 超预算率降至 `0%`。
- **克制原则**：同一轮里对首页轮播做的重绘边界、强制独立图层、交换滤镜顺序等探索没有带来稳定收益，直接全部撤回，不留“安慰剂代码”。

### 案例 2：三轮迭代，把液态玻璃从 66 fps 磨到 120 fps

这是整个项目最能体现“AI 深度工程化 + 数据驱动迭代”的战役（完整记录见 [PERFORMANCE.md](PERFORMANCE.md) 与 [packages/liquid_glass_widgets/README.md](packages/liquid_glass_widgets/README.md)）：

| 轮次 | 版本 | 优化思路 | 120 Hz 模拟器实测效果 | 决策 |
| --- | --- | --- | --- | --- |
| 基线 | 上游 `1.20.0` | 小控件经历 Pass 1a（窄模糊）+ Pass 1b（隔行裁剪宽模糊）+ Pass 2（折射着色器） | 详情页甩动 `66.08 / 66.67 fps`；底栏拖动 `93.30 / 98.11 fps`；抽屉开合 `76.60 / 78.20 fps` | 确认性能瓶颈在多 Pass 背景读取 |
| 第一轮 | `+jellume.1` | 拆分材质/屏幕 Uniform 缓存、复用原生 `ImageFilter`、`nativeRows` 精简 | 16 组画面 PNG 逐字节一致，但详情页 Raster P99 仍 `24.39 ms`（66.09% 帧超 8.33 ms），**无稳定提速** | 诚实承认无效，继续下钻 Shader |
| 第二轮 | `+jellume.2` | 新增 `FrostSampling.direct` 单 Pass 合成（硬件双线性滤波 + 4 对窄高斯 + 7×7 宽磨砂云 + 折射高光合一）+ Android 详情页同排三按钮共享单层遮罩 | 详情页甩动飙至 **`120.01 / 119.96 fps`**（Raster P99 降至 **`4.35 / 4.58 ms`**）；首页升至 `119.41 / 119.81 fps`；底栏拖动升至 `118.15 / 119.48 fps` | 像素对照误差可控（导航静止均值 `<= 0.31/255`），验收通过 |
| 第三轮 | `+jellume.3` | 攻克大面板抽屉：新增 `FrostSampling.preblurred`（保留 1 次原生模糊 + Shader 内 3×3 稀疏 9-tap 采样 + 不透明核心区跳过遮罩与边界计算）+ Android 抽屉开关页面快照协调 | 抽屉预热后打开 **`119.82–119.96 fps`**、关闭 **`119.79–119.99 fps`** | 保留视觉与折射，验收通过 |

**番外篇——隔空修复 Android 14 锁死 60 Hz**：有用户反馈在 Android 14 真机（realme GT6）上界面锁死 60 Hz。我手头没有那台真机，于是让 Codex 在 Android 14（API 34）模拟器上先复现，再用同一设备做 **A / B / A 对照测试**：原版 build 41 测得 `59.99 fps` → 浏览窗口前台请求 `preferredRefreshRate` 对照包测得 `119.79 fps` → 重装原版又回到 `60.00 fps`（同时确保播放中、画中画、失焦和后台交回系统管理刷新率）。最终交由反馈用户真机确认恢复 120 Hz。

### 案例 3：视觉与产品细节的“拉锯式打磨”

好体验往往藏在不起眼的边界里，这些都是通过真机反复把玩 + 截图反馈磨出来的：

- **详情页下拉变黑**：真机下拉弹性过冲时，简介卡片背景采样异常变黑 → 不仅修复，还新增了专门的 `integration_test/detail_overscroll_native_test.dart` 检查下拉回弹期间片名旁像素亮度。
- **三处标题栏折叠不统一**：真机连截三张图指出媒体库、继续观看、类似作品上滑时标题栏折叠表现不一致，要求统一对齐“上滑收起标题与数量、返回与刷新按钮浮在海报上方、下滑重现”的方案，并同步补组件测试 `test/browse_header_test.dart`。
- **整库海报长图导出**：面对“几十上百部片单怎么导出一张不糊又不爆内存的高清长图”，一步步磨出：固定宽 2160 px（每行 3 张）、并发上限 3 张、客户端本地缩放至 720 px 宽以内、逐条带流式编码、默认 JPEG 质量 90（4.29 MB 高细节合成原图压至 236 KB），超过 JPEG 65,535 px 帧高上限时自动切换 PNG 保留完整尺寸，并配套基准测试脚本 `tool/poster_compression_benchmark.dart`。
- **媒体库封面拼图改版**：初版拼图是扇形堆叠且有遮挡留白，直接读模拟器画面复现后，重做为 1–4 张等宽平铺拼接 + 统一底部渐变标题，并用原生测试校验拼图模式下绝不浪费流量请求媒体库整张封面。

---

## 六、踩坑合集：用 AI 开发原生移动应用的 10 个真实深坑

下面每一条都是本项目实打实踩过的坑，按“现象 → 根因 → 固化防线”整理，供同行避雷。

### 坑 1：版本号、签名、冷启动全正常，但 APK 里打的是旧 Dart 代码！

- **现象**：2026-11-15 交付海报导出功能（build 4 / 5），构建日志绿、签名对、版本号递增、真机冷启动正常，但用户在手机上根本找不到新入口。
- **根因**：把手机上的 APK 回读解包后发现，里面的 `libapp.so` 和旧版本一模一样！新编译明明生成了新的 `app.so`，但 Gradle 的 `mergeDirectReleaseJniLibFolders`（以及后续发现的 profile 构建）误将其判为 `up-to-date`，直接复用了缓存里的旧 JNI 合并文件。
- **固化防线**：
  1. 修改 Gradle 配置强制刷新项目的 JNI 合并任务；
  2. 新增 `tool/verify_android_release.py`，解析 ELF64 `GNU build-id` note，强比对本次编译的 `app.so` 与最终 APK 内 `lib/arm64-v8a/libapp.so` 的 Build ID；
  3. 写入 `AGENTS.md` 硬规则：**“版本号、签名和冷启动都正常，也不能证明新的 Dart 代码已经打进安装包；校验不通过不得交付。”**

### 坑 2：直接跑 `flutter drive`，把个人手机上的正式 App 卸载了！

- **现象**：早期在个人真机上跑性能集成测试，测试结束后手机上的正式版 Jellume 居然被卸载了，本地连接和设置面临丢失风险。
- **根因**：`flutter drive` 在重建前会缓存旧构建产物的正式包名，并在驱动结束清理阶段执行卸载；仅在 Gradle 里给测试包加包名后缀，不足以阻止 Flutter 清理旧缓存对应的包名。
- **固化防线**：
  1. 编写 `tool/run_android_test.py`，先构建独立的 `app.altriayu.jellume.performance` 包并用 `aapt2` 校验包名；
  2. 使用 `--use-application-binary --keep-app-running` 运行，结束后只 `force-stop` 已核验的测试包，永不自动卸载；
  3. 在 `README.md` 加粗警告：**个人手机严禁直接运行普通 `flutter drive`**。

### 坑 3：用 Flutter 合成手势测出 60 fps，差点被假性能数据误导

- **现象**：在 120 Hz 真机上用 Flutter 测试自带的手势滑动，四个浏览场景实际呈现都在 `60.7 fps` 左右，但 UI / Raster 耗时明明很充裕。
- **根因**：Flutter 合成触摸事件不一定会触发 Android / HyperOS 的系统触摸升频机制；同时，Flutter 报告 `display.refreshRate == 120 Hz` 并不证明画面真的按 120 fps 呈现，而 `FrameTiming` 反映的是 UI/Raster 线程耗时，不能直接换算成屏幕 FPS。此外，Android `FrameTimeline` 在该机型上没有连续记录 Flutter `SurfaceView`。
- **固化防线**：
  1. 新增 `NativeGestureBridge` 通过 `adb shell input touchscreen swipe` 发真实系统触摸；
  2. 新增 `SurfaceFrameSampler` 直接轮询 `dumpsys SurfaceFlinger --latency` 环形缓冲并去重，结合 `MIUIInput` 触摸事件边界统计真实呈现 FPS；
  3. 将“UI/Raster 耗时”和“实际呈现 FPS”在报告中严格分栏。

### 坑 4：性能测试里顺手截图，污染后续所有帧率测量

- **现象**：同一条集成测试里既截图又测帧率，结果截图之后的帧耗时明显异常。
- **根因**：Android 端执行 Flutter 集成测试截图时会触发 Surface 转换（`convertFlutterSurfaceToImage`），永久改变该进程后续的渲染合成路径。
- **固化防线**：截图和性能采样彻底拆分运行；在 `tool/run_android_test.py` 里写死参数拦截，禁止在 `performance_suite_test.dart` 中开启 `CAPTURE_RENDERING=true`。

### 坑 5：并行构建多平台或混用 `--no-pub`，导致测试插件串味

- **现象**：iOS 集成测试跑完后，顺手带 `--no-pub` 打 Android release 包，结果沿用了包含 `integration_test` 的插件注册文件，与 Android release 排除开发插件的行为冲突。
- **根因**：Flutter 多平台构建共享部分生成的插件注册文件。
- **固化防线**：写入 `AGENTS.md`——各平台构建与原生测试一律串行；iOS 测试后打 Android release 必须执行完整的 `flutter build apk --release`。

### 坑 6：Debug 完美运行，Release 真机一启动就崩

- **现象**：Android debug 构建一切正常，但首次打 release APK 安装到 Android 17 真机启动时直接抛出 JNI 异常。
- **根因**：R8 混淆改名了 Pigeon JNI 依赖的 Kotlin `Continuation` 参数类型。
- **固化防线**：在 `android/app/proguard-rules.pro` 显式保留插件描述符和 JNI 使用的 Kotlin 类型，并把“涉及原生依赖、R8/JNI 或签名配置时必须验证 Android release，debug 成功不足以证明 release 可用”写入 `AGENTS.md`。

### 坑 7：App Store 审核报 ITMS-90683——明明没用相机和相册

- **现象**：首次上传 iOS `1.0.0 (1)` 到 App Store Connect，Xcode 上传成功，但随后被 Apple 自动审核以 `ITMS-90683` 拒绝，提示缺少相机、照片库权限说明。
- **根因**：项目只用 `file_picker` 导入字幕/弹幕文档和保存图片到“文件”，但该插件的 SwiftPM 配置无条件带入了媒体选择器依赖（`DKImagePicker` / `DKPhotoGallery`），引用了相机、照片库和位置类。
- **固化防线**：
  1. 不靠“编造虚假权限说明”蒙混过关，而是在 `pubspec.yaml` 关闭 SwiftPM 回退 CocoaPods，并在 `ios/Podfile` 用官方功能标志裁剪掉媒体和音频选择器；
  2. 检查打出的 IPA 二进制确认不再包含相关类，随后 `1.0.0 (2)` 顺利通过 Apple 处理检查。

### 坑 8：AI 越界“顺手重构”，把原本好用的页面改坏

- **现象**：让 Codex 引入 `liquid_glass_widgets` 改造页面 UI 时，它顺手把原本精心调过着色器的播放器页面也重写了，实际观感反而倒退。
- **根因**：需求提示词用了“全部页面”这类宽泛词，而 `AGENTS.md` 当时尚未明确区分浏览页和播放页的材质边界。
- **固化防线**：立即回滚播放器页，并在 `AGENTS.md` 中将两套玻璃材质的归属文件写死，避免后续任何美化任务误伤播放页。

### 坑 9：只看 `media_kit` 错误流就判播放失败 + 性能采样用错帧调度

- **现象 1**：iOS 模拟器上视频纹理已经正常出画面了，界面却弹出“播放失败”。原因是 `media_kit` 的 error stream 会吐出可恢复的解码回退日志，原代码一刀切当成了致命错误。
- **现象 2**：早期性能集成测试沿用了默认的手动 `pump` 调度，测出的帧时间与真实连续渲染严重失真。
- **固化防线**：
  1. 播放器以“错误日志后的真实进度推进”区分致命停滞与可恢复日志；
  2. 集成性能测试强制切为 `LiveTestWidgetsFlutterBindingFramePolicy.fullyLive`，并把早期错误采样数据作废，只保留修正调度后的配对数据。

### 坑 10：只指定 `--target-platform`，APK 里依然塞满了其他 ABI 原生库

- **现象**：打包参数明明传了 `--target-platform android-arm64`，但如果不约束 Gradle 发布变体，第三方插件携带的其他架构原生 `.so` 仍可能被打进 APK，导致安装包膨胀。
- **固化防线**：在 Gradle 发布变体中显式过滤非 `arm64-v8a` 的 ABI 原生库，并在每次发布检查中用 `aapt` / 解包清单确认 APK 内仅有 `lib/arm64-v8a/` 且满足 16 KB ELF LOAD 段对齐要求。

---

## 七、可复用的 6 条 AI 工程协作原则（Checklist）

如果你也准备用 Codex（或其他 Agentic Coding 工具）从零开发一个中大型客户端项目，可以直接套用这六条经验：

1. **先建“最小真实验证闭环”，再叠业务功能**：第一周就把本地合成服务器、一键自动化运行脚本和截图回传跑通。没有真实运行反馈的 AI 就像蒙眼开车，跑得越快撞得越狠。
2. **把 `AGENTS.md` 当活的事故本，而不是一次性文档**：开头不需要写满五千字，保持精炼；每踩一次真实大坑（R8、JNI 缓存、包名误删、误改模块），就提炼成一条不可绕过的规则或校验脚本加进去。
3. **给优化任务定“量化指标 + 无效自动回滚”**：性能指标必须区分“应用线程耗时”和“真实屏幕呈现”，A/B 对比必须在相同设备、相同模式（profile）、相同手势下跑；没收益的“聪明优化”统统撤回。
4. **严格隔离测试环境与私人数据**：独立测试包名、独立测试模拟器、合成音视频素材、一次性回环桥鉴权——既保护个人设备上的正式应用数据，也杜绝密钥和私人信息混进日志、截图或 Git 历史。
5. **善用多模型分工与人类审美否决权**：让强工程模型（如 Codex）扛架构、底层 Shader、测试基建和硬核排错；让另一个模型以全新视角做 UI 审阅和代码体检；而最终的流畅度体感和视觉品味，始终由人在真机上拍板。
6. **对“已完成”保持工程诚实**：每一次交付都列出“做了什么、实际跑了哪些验证、哪些还没测到”。诚实记录边界，反而会让 AI 在下一轮会话里少产生幻觉、精准补齐真正的短板。
