# liquid_glass_widgets（Jellume 移动端优化版）

当前版本：`1.20.0+jellume.3`（`publish_to: none`）

本目录是 Jellume 移动端浏览界面使用的液态玻璃组件库本地分支，在保留原版视觉语言与回退机制的前提下，针对移动端高刷新率渲染进行了多轮性能优化。

## Fork 来源与上游声明

- **直接 Fork 来源**：[`sdegenaar/liquid_glass_widgets`](https://github.com/sdegenaar/liquid_glass_widgets)（pub.dev [`liquid_glass_widgets`](https://pub.dev/packages/liquid_glass_widgets) `1.20.0`），作者 Sebastian Degenaar，采用 MIT 协议（见 [LICENSE](LICENSE)）。
- **底层与配套第三方来源**（沿用上游声明，完整版权与许可文本见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) 和 [lib/src/engine/ATTRIBUTION.md](lib/src/engine/ATTRIBUTION.md)）：
  - `lib/src/engine/` 底层渲染引擎源自 [`liquid_glass_renderer`](https://github.com/whynotmake-it/flutter_liquid_glass/tree/main/packages/liquid_glass_renderer) `0.2.0-dev.4`（Tim Lehmann / whynotmake.it，MIT 协议）。
  - `lib/utils/glass_spring.dart` 弹簧动画工具源自 [`motor`](https://github.com/whynotmake-it/rivership/tree/main/packages/motor) `1.1.0`（Tim Lehmann / whynotmake.it，MIT 协议）。
- **SDK 要求变化**：由于依赖 Flutter 3.50 的 `ImageFilter.shader(..., filterQuality: ...)` 采样控制以及对应的高斯模糊尺度（`GaussianBlurFilterContents::ScaleSigma`），`pubspec.yaml` 将最低 Flutter 版本从上游的 `>=3.41.0` 提升至 `>=3.50.1`。

## 性能优化改动

相对上游 `liquid_glass_widgets 1.20.0`，本分支按以下方向做了改动，所有不符合优化前置条件的场景均自动回退到原版路径：

### 1. 小型磨砂控件合并为单 Pass 直接采样（`FrostSampling.direct`，`+jellume.2`）

在上游 `1.20.0` 中，开启磨砂且 `blur` 超过着色器内建上限（`frostGhostMaxSigma`）时，单个玻璃透镜需要依次经历 Pass 1a（原生高斯模糊）、Pass 1b（隔行裁剪路径 + 可选亮度权重 `ColorFilter` + 宽半径原生高斯模糊）和 Pass 2（折射与高光着色器），高刷滚动和拖动时多次背景读取开销较高。

本分支在 `lib/src/engine/rendering/liquid_glass_render_object.dart`、`lib/src/engine/liquid_glass_layer.dart` 和 `shaders/liquid_glass_render.frag` 中引入 `FrostSampling`（`nativeRows` / `direct` / `preblurred`）：

- **单 Pass 合成**：满足条件的小型控件启用 `FrostSampling.direct`，跳过 Pass 1a 和 Pass 1b 的两次原生模糊，在单次着色器 `BackdropFilterLayer` 中直接完成窄高斯模糊（`narrowGhost`，每轴 4 对硬件双线性对称采样）、宽磨砂云（`wideCloud`，7×7 交错网格采样并结合几何遮罩与亮度权重）、折射与边缘高光。
- **启用条件**：图层独占背景输入（`ownsFrostInput`：`!_sharesBackdrop && !_hasBacker`）、纯平移变换、实时背景（非捕获纹理/非透传/非回退色）、不含 `glassContainsChild`、`frost >= 4 * blur`、`frost <= 8`、`frostGhostMaxSigma < sigma <= 5.4`，且绘制区域 `shortestSide <= 82`、`longestSide <= 600`。
- **同排按钮共享单层**：移除 `RenderLiquidGlassBlendGroup` 的 `@visibleForTesting` 限制（`lib/src/engine/liquid_glass_blend_group.dart`），允许最多 8 个不融合（`blend == 0`、`pinchStrength == 0`）、等高且互不重叠的横向药丸控件在 `direct` 路径下共用同一张几何遮罩纹理和单次渲染 Pass，减少同排操作按钮的背景读取次数。

### 2. 大型玻璃面板两阶段预模糊磨砂采样（`FrostSampling.preblurred`，`+jellume.3`）

底部抽屉、弹层等大型玻璃面板尺寸超出 `direct` 阈值，原本只能回退到包含隔行裁剪路径与第二次原生模糊的完整 `nativeRows` 流程。

- **省去隔行磨砂 Pass**：在 `LiquidGlassRenderObject`、`RenderLiquidGlassLayer` 和 `shaders/liquid_glass_render.frag`（`preblurredFrostAt`）中新增 `FrostSampling.preblurred`。保留 Pass 1a 的一次原生高斯模糊，省去 Pass 1b 的隔行裁剪、亮度权重层和第二次原生高斯模糊；在 Pass 2 折射着色器内直接对已模糊背景做 3×3 对称稀疏采样（9 taps，权重 `0.22428768 / 0.55142464 / 0.22428768`，间距 `1.2163145 * cloudSigma`，匹配截断原生高斯核的二阶和四阶矩）积分第二层磨砂。
- **核心区域免边界与遮罩采样**：为非椭圆圆角形状预计算不透明内部核心区（`_opaqueFrostCore` → `uOpaqueFrostCore`）。落在该区域内的像素跳过镜像边界计算（`sourceAt`）与几何遮罩采样（`matteAt`），直接读取背景纹理。
- **启用条件**：单形状、独占背景输入、纯平移变换、无 `glassContainsChild`、`shortestSide >= 120`、`sigma >= 4`、`0.75 * blur <= frost <= 1.25 * blur`、`frost <= 12`、`0.5 <= frostWeight <= 2`。旋转缩放、共享背景组、多形状等场景自动回退到 `nativeRows`。

### 3. 硬件双线性采样、Uniform 与原生滤镜复用（`+jellume.1` / `+jellume.2` / `+jellume.3`）

- **硬件双线性滤波**：`direct` 与 `preblurred` 路径使用 `ui.ImageFilter.shader(renderShader!, filterQuality: FilterQuality.low)` 绑定硬件双线性采样器；`shaders/liquid_glass_render.frag` 中的 `textureBilinear()` 在启用 `uDirectFrost` 时直接执行单次 `texture()`，替代原来的 4 次手动邻域采样。
- **拆分并缓存 Uniform 与遮罩绑定**：`LiquidGlassRenderObject` 将着色器参数拆分为材质状态（`_boundMaterial`）与屏幕/触摸状态（`_boundScreen`），输入未变时跳过重复 `setFloatUniforms` 上传，滚动或拖动仅更新位置相关参数；按引用缓存 `_boundMatte`，避免几何纹理未变时每帧重新调用 `setImageSampler(1, ...)`。
- **复用原生 `ImageFilter` 实例**：缓存 `backdropShaderFilter`，仅在参数、几何遮罩或采样模式变化时重建，避免每帧重复构造底层滤镜对象（实时背景仍由合成器逐帧提供），并在 `dispose()` 时释放缓存状态。
- **减少渲染树遍历**：`RenderLiquidGlassLayer.writeScreenUniforms()` 先解析 `_resolveSharing()` 再计算并缓存变换与通道矩形，避免与 `paintLiquidGlass()` 重复调用 `getTransformTo(null)` 和 `enclosingBackdropPassRect()`；`updateTransform()` 同步检测 `frostSampling` 切换以保证路径变化时完整重绘。

### 4. `nativeRows` 回退路径着色器精简（`+jellume.1`）

- **省去多余的透明通道背景采样**：在 `shaders/liquid_glass_render.frag` 的磨砂主体分支（`uFrost.x > 0.0 && hairline <= 0.0`）中，普通玻璃由几何遮罩决定覆盖度，仅当 `uPlatformViewMode > 0.5`（平台视图透传模式）时才额外读取一次 `uBackgroundTexture` 的 alpha。
- **平坦内部复用常量高斯权重**：`frostAt()` 在 `uFrost.z <= 0.3` 且采样点恰好位于纹素中心时，直接按行奇偶性复用常量权重，减少 `exp()` 调用次数并保持与边缘路径一致的累加顺序。

### 5. Android 轻量回退路径拆分模糊与饱和度滤镜（`+jellume.2`）

- 在 `lib/widgets/shared/adaptive_glass.dart` 的 `_FrostedFallback` 中，针对 Android 支持着色器滤镜且满足严格边界的小控件（不透明路由、无 `GlassBackdropGroup`、非平台视图或无障碍回退、`visibility == 1.0`、`blur <= 3`、`maxWidth <= 256`、`maxHeight <= 80`），将 `ImageFilter.compose(outer: saturation, inner: blur)` 拆分为外层高斯 `BackdropFilter` 与内层 `BlendMode.src` 饱和度 `BackdropFilter`，使色彩矩阵仅作用于裁剪后的控件目标区域。

## 改动文件总览

除空白字符整理外，本分支相对上游 `1.20.0` 的实质修改集中在以下文件：

| 文件 | 改动说明 |
| --- | --- |
| `pubspec.yaml` | 版本号标记为 `1.20.0+jellume.3`，添加 `publish_to: none`，最低 Flutter 版本提升至 `>=3.50.1` |
| `lib/src/engine/rendering/liquid_glass_render_object.dart` | 引入 `FrostSampling` 三模式判定与核参数上传、`_opaqueFrostCore`、材质/屏幕 Uniform 分离缓存、`_boundMatte` 与 `backdropShaderFilter` 复用 |
| `lib/src/engine/liquid_glass_layer.dart` | 实现 `ownsFrostInput`，接入 `FrostSampling` 与 `backdropShaderFilter`，合并变换解析并跳过被替代的原生模糊 Pass |
| `lib/src/engine/liquid_glass_blend_group.dart` | 移除 `RenderLiquidGlassBlendGroup` 的 `@visibleForTesting`，供不融合同排控件共享几何遮罩与单 Pass 渲染 |
| `shaders/liquid_glass_render.frag` | 新增 `directFrostAt()` 与 `preblurredFrostAt()`、硬件双线性快路径、透明通道采样条件化与 `frostAt()` 纹素中心权重特化 |
| `lib/widgets/shared/adaptive_glass.dart` | Android 小控件 `_FrostedFallback` 拆分高斯模糊与 `BlendMode.src` 饱和度滤镜 |
| `analysis_options.yaml` | 更新针对上游 widget 源码保留 `deprecated_member_use: ignore` 的注释说明 |

## 实测表现与已知边界

以下数据均采集自 120 Hz Android 15 ARM64 专用模拟器（Flutter 3.50.1、Impeller OpenGLES、1080×2400、DPR 2.625、独立 profile 包且校验 Dart AOT Build ID），帧率由 SurfaceFlinger 实际呈现时间戳统计：

- **`1.20.0+jellume.2` 对比上游 `1.20.0`**（含应用层同排共享接入，四次快速往返甩动，测两轮）：
  - 详情页平均帧率：`66.08 / 66.67 fps` → `120.01 / 119.96 fps`（呈现间隔 P99：`25.97 / 28.74 ms` → `10.34 / 10.19 ms`；Flutter 光栅化 P99 由 `+jellume.1` 的 `24.39 ms` 降至 `4.35 / 4.58 ms`）。
  - 首页平均帧率：`108.88 / 108.64 fps` → `119.41 / 119.81 fps`（呈现间隔 P99：`24.19 / 25.65 ms` → `14.58 / 13.59 ms`）。
  - 媒体库平均帧率：`119.97 / 120.14 fps` → `119.70 / 119.79 fps`（原版已接近刷新率上限）。
  - 底部导航 120 Hz 拖动：浅色 `93.30` → `118.15 fps`（P99 `25.71` → `16.48 ms`），深色 `98.11` → `119.48 fps`（P99 `27.55` → `11.62 ms`）。
- **`1.20.0+jellume.3` 大面板抽屉开关**（配合应用端 Android 列表与底栏快照协调，两次独立启动各测五轮）：
  - 预热后打开平均帧率由 `76.60 fps` 升至 `119.82–119.96 fps`，关闭由 `78.20 fps` 升至 `119.79–119.99 fps`；首次冷打开为 `84.32 / 100.11 fps`，预热后 P99 帧间隔为 `13.57–13.75 ms`（打开）与 `16.63–19.13 ms`（关闭）。
- **画面差异与限制**：
  - `+jellume.1` 的缓存与 `nativeRows` 精简在 16 组浅/深色静止状态中与上游 `1.20.0` PNG 逐字节一致。
  - `+jellume.2` 的 `direct` 路径在导航条静止与拖动停稳状态下，透镜区全 RGB 通道平均绝对误差不超过 `0.31/255`；高对比度棋盘格、细线与文字平移场景下小型透镜平均误差最高 `3.27/255`，少量边缘像素单通道偏差可达 `104/255`。
  - 以上基准测试均基于 120 Hz Android 模拟器（Impeller OpenGLES）和合成数据；真机（Vulkan / Metal）、长时间温控降频及 iOS 性能表现仍需单独实测，不代表所有场景均稳定满足 8.33 ms 单帧预算。

## 许可证

本库及本次改动沿用上游 [MIT License](LICENSE)，相关第三方声明见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。
