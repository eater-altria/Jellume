# 移动端维护

本目录是独立 Flutter 项目；参考项目为相邻 `../MyJellyfinClient`。不要修改或重置参考项目中的用户改动。

实现目标是原项目全部已实现功能与玻璃视觉的移动适配，不能将静态演示或部分页面当作完成。功能范围及证据见 `docs/parity.md`。本地文件、网络链接、IPTV 在参考项目中仍为占位，保持准确说明。

分层：`lib/core` 模型/API/持久状态，`lib/ui` 组件与页面，`lib/player` 播放与弹幕，`lib/sync` 加密同步。凭据存入平台安全存储，不存媒体密码；设置存 SharedPreferences。HTTP 保留反向代理前缀，不向外部资源追加媒体服务器凭据，保留 TLS 校验。

验证：`flutter analyze`、`flutter test`、`flutter build ios --simulator --debug`。真机解码、HDR、性能与实际服务器兼容需要独立证据。新增设置必须接通实际行为，否则明确标记尚未接通，不提供无效开关。
