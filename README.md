# ZakoViewer

**ZakoViewer（v2.2.0+98）** 是一款基于 Flutter 与 Dart 构建的跨平台资讯聚合与阅读客户端，完整覆盖 **Android (`arm64-v8a`)** 与 **Windows 11 (`x86_64` 绿色便携版)**，融合 `2 × 3` 正交双设计系统（WinUI 3 纯正中性灰阶与 Material 3）、Win11 单行弹出下拉控件、MSN 多频道后台 `Isolate` 解析、Drift 响应式本地持久化，以及 Windows `./data/` 零残留便携隔离架构。

---

## 📊 工程源码规模统计

截至 **v2.2.0+98**，全仓库实测核心源码与配置共计 **273** 个文件、**77,024** 行（所有 `.dart` 源码及测试单文件均遵循单一职责（常态 150–450 行、软目标 600 行、硬上限 700 行））：

| 语言 / 模块类型 | 文件数 | 源码行数 | 核心职责 |
| :--- | :---: | :---: | :--- |
| **Dart 业务与基座 (`lib/`)** | 218 | 57,538 | 正交主题与密度引擎、WinUI 3 官方视觉规范对齐与强调色体系、`ZakoDropdown` 单行下拉控件、双端平台抽象桥接、HLS 分片下载与内容硬校验、Drift v5 响应式数据库与原子仓储、横向列表卡片统一基座（支持元数据 1–2 行自适应折行）、无边框手势提示与全幅状态覆盖层、MSN 资讯客户端与后台 `Isolate` 解析、统一多选 Zygote 基座、结构化诊断日志体系与各业务视图模块（已完成 28/28 模块 100% 白名单封口） |
| **自动化测试套件 (`test/`)** | 37 | 16,471 | 响应式断点与 `2 × 3` 主题热切换、WinUI 3 官方规范与强调色/玻璃切片校验、卡片元数据 1–2 行自适应折行回归、诊断日志脱敏/折叠与 HLS 下载校验、跨源历史共存与播放器生命周期孤儿音频回归、Windows 便携目录存储隔离、Drift 持久化与核心交互回归测试 |
| **原生宿主、构建与脚本** | 18 | 3,015 | `pubspec.yaml`、`analysis_options.yaml`、Android Kotlin/Gradle/Manifest/FileProvider、Windows Win32/CMake/RC、桌面快捷方式脚本、架构门禁与增量索引脚本及双端并行打包脚本 |
| **总计** | **273** | **77,024** | **双端单架构精简构建、绿色便携零残留、零静态分析警告** |

---

## ⚡ 核心架构与功能特性

### 1. 🎨 `2 × 3` 正交双设计系统、WinUI 中性灰阶与有界动态密度
- **单一根底座无损热切换**：固定单根 `MaterialApp.router` 内嵌 `FluentTheme`，支持 `ThemeMode`（跟随系统 / 浅色 / 深色）× `AppVisualStyle`（`Material 3` / `Fluent Mica` / `Fluent Acrylic`）六态实时热切换，切换过程保留路由栈、当前频道、输入框焦点与滚动偏移。
- **WinUI 3 纯正中性灰阶与平台能力隔离**：`Fluent Mica` 与 `Fluent Acrylic` 模式下全链路锁定纯正中性灰阶（`R == G == B`，零彩色偏色与材质泛色），并隐藏莫奈动态取色与自定义种子色；Windows 端锁定桌面中性风格与原版彩色图标，屏蔽系统主题强调色注入。
- **三维正交函数解耦**：视觉映射 $f(x)$ 收敛于 `AppTokens`（`ThemeExtension`），屏幕断点与矮宽分屏保护 $g(w, h)$ 由 `AppLayoutSpec` 驱动，控件/间距/字号/图标尺寸经 `AppDensitySpec` $d(w, h)$ 有界插值（保障触控热区 `>= 40dp` 与 `TextScaler` 上限）。
- **Win11 原生桌面融合与 CJK 字体规范**：Windows 11 端通过 `flutter_acrylic` 与自定义 `win32_window.cpp` / `Runner.rc` 驱动 Mica / Acrylic 材质、无边框透明标题栏与原生应用图标（最小窗口 `360×540`），便携包根目录附带 `创建桌面快捷方式.bat` 一键生成桌面快捷方式，并显式配置 `Segoe UI` + `Microsoft YaHei UI` 回退链。
- **统一操作基座、全宽对齐与 Win11 单行下拉控件**：上下文菜单与多选顶栏统一收口于公共操作基座，执行四字对齐规范与 `Esc` 逐层退出；设置分组与多选项统一全宽对齐并采用 `ZakoDropdown` 单行右侧弹窗下拉选择；频道列表、目录树与收藏列表统一基于 `Sliver` + `scrollCacheExtent` 按需构建与视口预取。

### 2. 📰 MSN 频道资讯聚合与后台 `Isolate` 解析
- **多频道即时阅读**：内置 `要闻`、`科技`、`财经`、`生活` 四大资讯频道，支持离线精选回退、瀑布流 / 分页布局切换、时间窗过滤与发布时间排序。
- **后台 `Isolate` 零阻塞解析**：`MsnNewsClient` 结合 `Isolate.run` 在独立工作线程完成 JSON 资讯流与 HTML 正文段落清洗解析，保障快速滑动零掉帧。
- **本地收藏、阅读足迹与无痕阅读**：支持资讯正文沉浸阅读（`/news/:articleId`）、一键加入资讯收藏夹、复合布尔关键词检索，以及无痕阅读模式（开启后不记录阅读足迹与搜索关键词）。

### 3. 💾 Windows 绿色便携零残留 & Drift 响应式本地持久化
- **Windows `./data/` 零残留模式**：所有运行时数据严格隔离在可执行文件同级 `./data/{db,cache,logs,config}`（含偏好配置 `preferences.json`、封面缓存、版本隔离日志与 SQLite 数据库），绝不写入 `%AppData%`、`%LocalAppData%` 或注册表，删除程序目录即完成卸载。
- **Drift 响应式 SQLite**：`ZakoDatabase`（`zakoviewer.db`）采用冷启动零同步 I/O 惰性打开与无阻塞写链，支持响应式 Stream 实时更新与历史本地数据平滑迁移。

### 4. 🌐 分层网络池、封面磁盘缓存与诊断日志体系
- **分层网络与布尔检索**：`NetworkClientProvider` 为不同网络场景提供独立超时的 Dio 连接池；`SearchQueryParser` 支持复合布尔检索语法解析并集成搜索框自动失焦交互。
- **封面持久缓存治理**：`CoverCacheManager` 提供磁盘封面缓存管理与一键安全清理，清理缓存不会影响个人偏好设置与已收藏资讯。
- **环形缓冲与版本隔离日志**：`ZakoLogger` 与 `FileLogSink` 采用内存环形缓冲区与按版本号隔离的本地日志文件，支持应用内日志查看与一键导出诊断日志。

### 5. 🔁 流式备份还原、内置文件选择器、Win11 圆角与多选 Zygote 统一基座（v2.0.10–v2.2.0）
- **流式备份与还原**：基于 `Isolate` + `ZipFileEncoder`（Store）与 `InputFileStream` / `OutputFileStream` 磁盘直写，解决 Android 大归档内存溢出导致的还原卡死；备份/还原全程输出诊断日志，并以不可关闭的进度弹窗保护（含百分比与屏幕常亮），附结果汇总与分享。
- **内置弹出式文件/目录选择器**：支持返回上级、盘符切换、新建文件夹与存储权限提示；用于自定义缓存目录与备份文件选择。
- **用户可见的公共导出目录**：Android 备份与日志导出至 `Download/ZakoViewer/{Backups,Logs}/` 并支持系统分享，Windows 导出至 `./data/{exports/Backups,logs}/`。
- **v2.0.11 收口打磨**：统一日志与备份导出弹窗底部三按钮为等高单行胶囊排布（`360px` 窄窗零溢出）；强化 Fluent Acrylic 磨砂玻璃通透度、32.0 模糊半径、玻璃高光层及播放器控制浮层毛玻璃质感（与 Fluent Mica 拉开清晰层次）；「关于应用」页支持长按「开源仓库」经 `PlatformCapabilitiesBridge` 唤起系统默认浏览器；完成 `features/settings` 白名单接口封口（`3/28`）。
- **v2.0.12 专项升级**：补齐 `analysis_options.yaml` 编译器清废规则；Fluent Mica / Acrylic 升级至 Win11 WinUI 3 圆角层级（控件 `5–6dp`、卡片/菜单/分组 `8dp`、Banner/Toast `10dp`、弹窗/抽屉 `12dp`）与同心内裁剪；构建统一多选基座 `showZakoBatchActionMenu` 与 `ZakoSelectableListItem`，合拢 `favorites` 伪碎片并完成相关业务模块白名单封口（`7/28`）。
- **v2.0.13 交互与卡片统一升级**：补齐 `flutter_localizations` 简体中文本地化（`zh_CN`）与 `TextFieldTapRegion(onTapUpOutside)` 防工具栏点击失焦；升级 Drift 数据库至 v5 持久化作者与阅读统计并提供跨表回填；收敛各列表页至统一横向卡片与封面组件基座，支持本地缓存内联标记、真实体积优先、封面回退链与占位过滤；重构导出日志/备份弹窗为右上角矢量 `×` 关闭 + 底部双按钮；完成 `core/cover` 模块封口（`8/28`）。
- **v2.0.14 播放器视觉打磨与状态覆盖层重构**：移除播放器瞬态手势 HUD 外层描边方框，按暂停/继续圆形轻量图标、快进/亮度/音量柔和胶囊、长按倍速顶部居中胶囊分层呈现；重构播放器状态覆盖层为全幅柔和渐变蒙层 + 无边框居中排版，优化受限内容与线路异常的分层提示与重试体验；完成 `9/28` 模块白名单接口封口。
- **v2.0.15 下载断流根治**：下载 `Dio` 池超时调整为 `20s/45s/15s` 并新增 25s 流静默裁剪；单分片超时/断流改为分片级隔离重试（指数退避 + 线路轮换），超时与 `429/503` 同级纳入 `32→16→8→4→2→1` 阶梯降并发，固定 Worker 池严格封顶在飞请求数；`.meta` 恢复与重分配时自动剔除空分片并合并相邻区间，杜绝分片数滚雪球；异常中断任务保留「连接超时 / 网络中断 / 链接已失效」等原因并在卡片提示「点击右侧重试」。
- **v2.1.0 WinUI 3 官方视觉规范对齐与卡片自适应换行**：全面校准 Fluent Mica / Fluent Acrylic 双风格材质透明度（下调浅色原生亚克力 tint 与叠白遮罩，落实 WinUI 3 官方 `LayerFillColorDefault`、`CardBackgroundFillColorDefault` 与 `1px` 描边体系）；引入 WinUI 3 官方强调色纪律（浅 `#005FB8` / 深 `#60CDFF`），将分类标签、筛选 Chip、分页码、下载 Tab 与图标激活态统一重构为官方 `SelectorBar` 玻璃切片 + 底部 `16×3px` 强调色短条及 `20×20` `RadioButton`；修复横向 `ZakoVideoCard` 标题下方元数据单行截断问题，支持按需 1–2 行自适应折行。
- **v2.1.1 诊断日志升级与核心稳定性修复**：升级 `core/logger`（6 位十六进制 `sessionId`、敏感凭据自动脱敏、2 秒高频重复折叠、导出头运行态摘要、`LogViewerPage` 单条点击复制与全局异常 / `ProviderObserver` 兜底）并补齐下载、片库、播放器、路由与验证链路埋点；补齐 HLS Master/Media 分片下载、后台 `Isolate` AES-128 解密合并与魔数/最小体积硬校验；将观看历史改造为单条原子 `upsertEntry` 并打通离线/多数据源共存持久化；加固播放器异步代际守卫、消除重复流解析、自动回收未认领移交并确保退出全屏/详情页零孤儿后台发声。
- **v2.2.0 多画质播放与下载、体积预估与下载器加固**：新增数据源/线路级多画质能力契约（播放端保进度无缝切画质、下载端单选画质入队与续传保清晰度）、全源站下载文件体积异步预估、基于 `libmpv` `cache-speed` 的在线播放无边框缓冲速率胶囊；根治下载速度/「等待中」闪烁，多线路流解析升级为波次并发“首胜即停”，补齐 HLS 403 自动刷新续传与超长 `videoId` 定长哈希路径防超长异常。

### 6. 📱 双端原生能力桥接 (`MethodChannel` & 桌面原生实现)
- **Android (`PlatformCapabilitiesHandler.kt`)**：默认锁定原版彩色桌面图标，支持在外观设置中切换「彩色图标 / 莫奈线条」双风格（含 8 组莫奈线条 `<activity-alias>` 动态色盘与「图标颜色跟随应用主题色」联动），同时集成 `MediaStore.Downloads` 公共目录导出与运行时存储权限检测。
- **Windows (`PlatformCapabilitiesBridge` & `PlatformWindowBridge`)**：提供桌面文件导出、原生窗口材质（Mica / Acrylic）联动与无边框窗口最小尺寸约束。

---

## 📂 目录结构概览

```text
ZakoViewer/
├── lib/
│   ├── main.dart, app.dart                 # 惰性启动入口与 2×3 双主题单根外壳
│   ├── core/
│   │   ├── config/                         # 版本常量、./data/config/ 偏好存储与全局设置状态
│   │   ├── cover/                          # 封面持久缓存与安全字节格式化 (CoverCacheManager)
│   │   ├── logger/                         # 环形缓冲区与版本隔离 FileLogSink
│   │   ├── network/                        # 独立超时 Dio 连接池 (NetworkClientProvider)
│   │   ├── platform/                       # 存储、窗口材质与原生能力抽象桥接
│   │   ├── router/                         # GoRouter 声明式路由与 StatefulShellRoute 保活
│   │   ├── search/                         # 复合布尔搜索语法解析器
│   │   └── theme/                          # AppTokens f(x)、AppLayoutSpec g(w,h)、AppDensitySpec d(w,h)
│   ├── data/
│   │   ├── local/                          # ZakoDatabase、SQLite 加载器与响应式 DAO
│   │   ├── models/                         # 不可变领域模型
│   │   ├── repositories/                   # Drift/内存仓储与 Riverpod 状态机
│   │   └── source/msn/                     # MSN 资讯客户端、模型与 Isolate 解析器
│   ├── shared/widgets/                     # ZakoCard/Button/Dropdown/DialogShell/ChromeBar/SearchBar 等原子组件
│   └── features/                           # home, news, favorites, history, settings 等业务模块
├── test/                                   # 37 套单元、集成与 UI 回归测试
├── android/ & windows/                     # arm64-v8a Android 宿主与 Win11 x86_64 原生 Runner
└── scripts/                                # 单架构打包、并行双端构建与 ABI/PE 校验脚本
```

---

## 🛠️ 本地验证与双端并行打包

### 1. 静态分析与全量测试门禁
```powershell
flutter analyze
flutter test
```

### 2. 一键并行打包双端产物 (`scripts/build_all.ps1`)
先串行执行一次 `flutter pub get`，随后并行拉起 Windows (`x86_64` 绿色便携 ZIP) 与 Android (`arm64-v8a` 单架构 APK) 构建任务（透传 `-NoPub` 避免并行竞争 `.dart_tool/package_config.json`），全部产物统一收口至 `dist/` 目录并执行 PE/ABI 纯净度校验：
```powershell
# 默认并行构建双端 Release 产物
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build_all.ps1

# 同步构建双端 Release + Debug 全量 4 份产物
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build_all.ps1 -AllBuildTypes
```

### 3. 单平台独立打包脚本
```powershell
# Windows 11 x86_64 绿色便携版（输出 dist/ZakoViewer-<ver>-windows-x86_64-<type>-portable.zip）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_windows_portable.ps1 -BuildType Release

# Android arm64-v8a 单架构 APK（输出 dist/ZakoViewer-<ver>-arm64-v8a-<type>.apk）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_android_apk.ps1 -BuildType Release
```
