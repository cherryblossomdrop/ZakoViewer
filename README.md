# ZakoViewer

**ZakoViewer（v3.2.0+104）** 是一款基于 Flutter 与 Dart 构建的跨平台通用媒体播放器与资讯阅读器，以「**通用空壳宿主 + 零信任 QuickJS-NG 插件生态**」为核心架构，完整覆盖 **Android (`arm64-v8a`)** 与 **Windows 11 (`x86_64` 绿色便携版)**，不内置任何第三方视频源站，开箱仅自带可手动删除的 `assets/plugins/msn_news.js` 资讯插件。

---

## 📊 工程源码规模统计

截至 **v3.2.0+104**，全仓库实测核心源码与配置共计 **336** 个文件、**111,655** 行（分层 LOC 门禁：`lib/` 源码 ≤ 800 行硬上限、600 行软提醒；`test/` 测试 ≤ 1,000 行硬上限）：

| 语言 / 模块类型 | 文件数 | 源码行数 | 核心职责 |
| :--- | :---: | :---: | :--- |
| **Dart 业务与基座 (`lib/`)** | 259 | 76,615 | `2 × 3` 正交设计系统与 WinUI 3 中性灰阶、Material 3 `ZakoAmbientHaloBackdrop` 动态氛围光晕（延伸至顶栏后方）与零掉帧磨砂卡、横屏侧栏/竖屏底栏导航表面统一、`ProfilePage` 头部随列表滚动与设置页正文裁切、`keepAlive` 缓存胶囊防闪烁、QuickJS-NG 零信任插件沙箱（含 `v3.2.0-sdk.1` `host.capabilities`、受控同会话 `transport: "webview"` 抓取通道、Client Hints 自动采集与透传、`host.codec` / `host.hls` / 扩展 `host.crypto` 厚本体原语、可选 `minHostVersion` 兼容拦截、「剪贴板导入」复用本地 `.js` 安检确认管线）与双向净荷消毒阀门、**全链路统一可控网络代理路由**（`direct` / `system` / `custom`，覆盖 Dio 池、插件、封面、下载、流媒体代理、`libmpv` 与双端内置 WebView，回环永远直连且保持目标 SSRF 防线）、全链路结构化日志与幂等全局脱敏/限流/异常生命周期可观测体系、动态 `FilterCatalog` 排序透传与四级优先级解析、双内核通用播放器（`media_kit`/`libmpv` + Android 原生 Media3 ExoPlayer `video_player`「系统内核 (省电)」及 `network_security_config.xml` 仅回环明文策略、Windows 自动归一为 `libmpv`、内嵌/全屏无缝移交、平板退出全屏自由旋转解锁、防盗链头 HLS 本地代理与 `0x47` 脏头剥离、精确 `Content-Length`/RFC 7233 `Range` 416/206、禁用 `reconnect_at_eof=1` 防分片错位、起播 `start` 原生续播+首帧落地校验重试与低进度防倒洗、起播 `Failed to open`/连续 403 自动切线、双向规范化 `videoId` 别名索引与历史去重合并及离线下载兜底、手势 HUD、多画质与速率胶囊）、宿主 Master M3U8 自动接管清晰度展开与 `BANDWIDTH × 时长` 体积估算、HLS 真分片测速与防 1ms 失真路由、HLS/HTTP 多节点并发分片下载器与 Android 通知栏下载保活、GitHub API 403/429 限流网页重定向降级检查更新、Drift v8 响应式持久化与流式 ZIP 备份、全链 SSRF/路径穿越防线（已完成 **29/29 模块 100% 白名单接口封口**） |
| **自动化测试套件 (`test/`)** | 58 | 31,321 | 统一代理路由解析/认证/回环防死锁/Keep-Alive SSRF 防线、`NetworkProxySettingsPage` 交互、Client Hints 白名单消毒与注入、`transport: "webview"` 沙箱安全边界与真 QuickJS-NG DLL 端到端闭环、剪贴板插件导入回归测试、v3.1.0 双内核分发/平台归一/`SystemPlayerKernel` 适配器与 `system_engine_proxy` 路由回归测试、MD3 侧栏/底栏表面一致与平板退出全屏方向解锁及缓存胶囊防闪烁回归测试、起播 `start` 属性/续播落地重试/低进度防倒洗与双向别名 ID 匹配及历史去重合并回归测试、发版前代理 Range/EOF/断流重试与 `CdnProbe` 标签及 `minHostVersion` 回归测试、厚本体 SDK 原语与 Master M3U8 接管测试（含真 DLL 集成）、插件沙箱安全与真 QuickJS-NG DLL 集成、全链路日志幂等脱敏/限流/播放器诊断与导出头测试、libmpv 选项/HLS 代理/起播切线/真分片测速与更新 403 降级测试、动态排序与别名 ID 删除隔离、Android 下载保活与检查更新、SSRF/路径/魔数安全回归、播放器生命周期与别名/离线兜底、`2 × 3` 主题与 WinUI 3 控件对齐、HLS 下载与 Work-Stealing 降并发、Drift 持久化与 Windows 便携隔离测试 |
| **原生宿主、构建与脚本** | 19 | 3,719 | `pubspec.yaml`、`analysis_options.yaml`、Android Kotlin/Gradle/Manifest/FileProvider/下载前台服务/回环明文安全配置/`androidx.webkit` `ProxyController`、Windows Win32/CMake/RC/`WebView2` 原生 `HttpOnly` Cookie 与 WinHTTP 系统代理桥接、桌面快捷方式脚本、架构/禁词/分层行数门禁与增量索引脚本、双端并行打包脚本 |
| **总计** | **336** | **111,655** | **纯插件化零信任架构、全链路统一代理路由、WebView 同会话传输、双端单架构精简构建、绿色便携零残留** |

---

## ⚡ 核心架构与功能特性

### 1. 🧩 零信任 QuickJS-NG 插件生态与默认纯洁态
- **物理剥离内置视频源**：主程序不包含任何写死的第三方视频源域名、解析器或默认回退 ID，开箱默认仅释放可随时手动删除的 `assets/plugins/msn_news.js`（文章资讯阅读视图）。
- **两阶段插件门禁与三种导入方式**：默认锁定外部 `.js` 插件导入，于「关于」页版本号 5 连击解锁 `externalPluginsUnlocked` 后，可滚动「安装外部插件」弹窗支持 **本地导入**、**剪贴板导入**（仅显式点击时读取纯文本、落盘前执行字节上限校验、写入临时 `.js` 复用本地导入的静态体检/版本校验/权限审查弹窗管线，并在 `try ... finally` 中始终清理临时文件）与 **链接安装**（HTTPS URL），启用后自动激活对应视图。
- **零信任防线与真 JS 沙箱**：
  - 安装前执行零执行静态审计、权限声明与权限变更 Diff 人工复核、`sha256` 校验与 `.bak` 原子回滚；
  - 运行期基于独立 `Isolate` + `QuickJS-NG` C 桥接库隔离执行，强制单插件内存/超时与 256KiB KV 配额、并发配额相互隔离、DNS 防重绑定与 SSRF 内网拦截（兼容 TUN Fake-IP）、跨主机重定向自动剥离 `Authorization` 与显式 `Cookie`、导出结构由 `JsPayloadValve` 强制校验、熔断器自动隔离异常插件，支持覆盖更新热重载（自动清除隔离状态并失效缓存）；
  - 下游播放器、HLS 解析器、CDN 智能路由与封面缓存均配备独立的 URL 安全、Redirect 跟踪与文件名防穿越守卫。
- **插件开发契约（SSOT）**：编写或校验外部 JS 插件时，统一以主仓权威文档 [`docs/PLUGIN_SDK.md`](docs/PLUGIN_SDK.md)（`v3.2.0-sdk.1`，保持 `apiVersion: 1` 100% 向后兼容）为准；**v3.2.0** 新增 `host.capabilities`、受控同会话 `host.http.request({ ..., transport: "webview" })`（需 `webviewChallenge` 权限、共享 12 次 HTTP 配额、禁插件脚本）、Windows 原生 `ICoreWebView2CookieManager` `HttpOnly` Cookie 采集、Client Hints（`Sec-CH-UA*`）白名单透传，以及全链路统一可控代理路由（`direct` / `system` / `custom`，回环永远直连且目标强制校验 SSRF）；**v3.1.0** 新增 `host.codec`、`host.hls.parseM3u8`、扩展 `host.crypto`、宿主 Master M3U8 自动接管与可选 `minHostVersion` 门禁。

### 2. 🎨 `2 × 3` 正交双设计系统与双端桌面/移动适配
- **单一根底座无损热切换**：`MaterialApp.router` 内嵌 `FluentTheme`，支持 `ThemeMode`（跟随系统 / 浅色 / 深色）× `AppVisualStyle`（`Material 3` / `Fluent Mica` / `Fluent Acrylic`）六态实时热切换，保留路由栈、焦点与滚动位置。
- **WinUI 3 纯正中性灰阶与平台边界**：`Fluent Mica` / `Fluent Acrylic` 锁定 `R == G == B` 纯正中性灰阶与官方强调色规范；Windows 11 支持原生 Mica / Acrylic、无边框自绘标题栏（最小 `360×540`）、`Segoe UI` + `Microsoft YaHei UI` 字体回退与一键创建桌面快捷方式；Android 支持 8 组莫奈线条动态图标与沉浸式状态栏。
- **三维正交与 Zygote 基座**：视觉令牌 `AppTokens` $f(x)$、断点布局 `AppLayoutSpec` $g(w, h)$ 与有界密度 `AppDensitySpec` $d(w, h)$ 完全解耦；上下文/多选菜单与单行 `ZakoDropdown` 全宽对齐，严格执行四字对齐规范与 `Esc` 逐层退出。
- **「我的」页、设置页焕新与平板大屏自适应**：Material 3 下通过延伸至顶栏后方的 `ZakoAmbientHaloBackdrop`（`RepaintBoundary` + `IgnorePointer`）与零掉帧半透明柔光玻璃卡（滚动列表内零 `BackdropFilter`）重构个人页正圆玻璃环品牌头、三列片库概览与精简常用工具，支持顶栏滚动平滑微着色、`ProfilePage` 头部随列表滚动及 `SettingsPageScaffold` 正文在透明顶栏下自然裁切；统一纯净线框图标、双行节奏与状态胶囊；缓存体积等异步指标由共享保活 Notifier 维护且刷新期间不清空旧值，杜绝平板弹性回弹与频繁触控滚动闪烁；MD3 横屏侧栏（`ZakoAdaptiveSideNav`）与竖屏底栏（`ZakoAdaptiveBottomNav`）共用同一柔和微着色导航表面 Token 与 `1px` 分割线，Windows Fluent Mica/Acrylic 保持透明透传。

### 3. 🎬 双内核通用播放器、HLS 多节点下载与智能路由
- **通用空壳双内核播放器**：默认 `media_kit` / `libmpv`（Windows 0% JVM 依赖，平台诚实仅暴露 `libmpv` 并自动归一历史配置）；Android 端新增真正基于官方 `video_player`（Media3 ExoPlayer）的「系统内核 (省电)」选项，配以仅放行 `127.0.0.1` / `localhost` 的 `network_security_config.xml` 并复用 `LocalStreamProxy`（`proxyReason=system_engine_proxy`），严格执行 HTTP Range/416/精确 `Content-Length` 并禁用 `reconnect_at_eof=1`；支持内嵌 16:9 与全屏零重载无缝移交、动态内核热切换、原生起播续播校验与低进度防倒洗历史、平板大屏（`shortestSide >= 600dp`）退出全屏自由旋转解锁（手机短暂竖屏过渡后自动解锁，详情与直退双路径一致）、动态节点 HappyEyeballs 竞速与路由切换、多画质保进度切换、无边框手势 HUD 与缓冲速率胶囊；兼容插件规范化返回的 canonical `videoId` 别名映射（统一详情/下载/收藏/历史与续播匹配），并在已下载视频远端详情超时或失败时自动基于本地下载元数据离线兜底并播放本地文件。
- **多节点并发、HLS 下载与保活更新**：支持多节点 Range 分片并发（Work-Stealing 尾部分片窃取与 `429`/超时阶梯降并发 `32→16→8→4→2→1`）、HLS Master/Media 分片下载、后台 `Isolate` AES-128 解密合并、伪装 TS 分片 `0x47` 同步字节脏头剥离、403 失败线路退避与自动刷新续传（续传优先沿用上次活跃线路以保留 HLS 分片进度）、超长 ID SHA-256 路径安全与魔数硬校验；**v3.0.1** 新增 Android 通知栏前台下载保活与「关于」页可选启动检查更新（默认关闭）。

### 4. 💾 Windows `./data/` 绿色便携 & 响应式 Drift 持久化
- **Windows `./data/` 零残留**：运行时数据库（`data/db/`）、封面缓存（`data/cache/`）、版本隔离诊断日志（`data/logs/`）、偏好设置（`data/config/`）及插件目录（`data/plugins/`）全部收口于可执行文件同级 `./data/`，不写入 `%AppData%`、`%LocalAppData%` 或注册表。
- **Drift v8 与流式备份**：响应式 `ZakoDatabase` + `Isolate` 流式 ZIP 备份/还原，向后兼容历史备份格式；内置安全路径验证的弹出式文件/目录浏览器与公共导出目录支持。

---

## 📂 目录结构概览

```text
ZakoViewer/
├── lib/
│   ├── main.dart, app.dart                 # 惰性启动入口与 2×3 双主题单根外壳
│   ├── core/                               # cdn, config, cover, download, duration, js_engine, logger, network, platform, player, router, search, share, theme, webview (15/15 封口)
│   ├── data/                               # backup, local(Drift), models, repositories, source(PluginHost/Valve) (5/5 封口)
│   ├── shared/widgets/                     # 抽象原子组件与 Zygote 弹窗/菜单/卡片基座
│   └── features/                           # detail, downloads, favorites, history, home, news, player, settings, watchlater (9/9 封口)
├── assets/plugins/                         # 内置可删除的 msn_news.js 资讯插件
├── docs/PLUGIN_SDK.md                      # 权威 JS 插件 SDK 契约手册（SSOT）
├── test/                                   # 58 套单元、UI 回归与沙箱/真 DLL 测试
├── android/ & windows/                     # arm64-v8a Android 宿主与 Win11 x86_64 原生 Runner
└── scripts/                                # 架构/禁词/行数门禁、增量索引校验与单架构并行打包脚本
```

---

## 🛠️ 本地门禁验证与双端构建

### 1. 五道架构与质量门禁
```powershell
dart scripts/check_imports.dart --check-loc --progress
flutter analyze
flutter test
$env:LIBQUICKJSC_TEST_PATH = "$PWD\build\windows\x64\runner\Release\quickjs_c_bridge_plugin.dll"
flutter test --no-pub test/v300_concurrent_quota_quarantine_dialog_test.dart test/v300_js_plugin_host_and_msn_test.dart test/v300_js_sandbox_security_test.dart test/v300_plugin_hot_reload_update_test.dart test/v300_sandbox_download_challenge_hotfix_test.dart test/v310_host_sdk_primitives_test.dart --timeout 20s -r expanded
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/index_delta.ps1 -Verify
```

### 2. 双端 Release 并行构建 (`scripts/build_all.ps1`)
先串行执行 `flutter pub get`，随后并行启动 Windows (`x86_64` 绿色便携 ZIP) 与 Android (`arm64-v8a` 单架构 APK) Release 构建，统一输出至 `dist/` 并执行 PE `0x8664` 与 APK ABI 纯净度校验：
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build_all.ps1
```
