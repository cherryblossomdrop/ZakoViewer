# ZakoViewer 项目专属架构与业务红线

> **规则继承与强制首读**：本项目严格继承全局 `C:\Users\sakur\.gemini\GEMINI.md`、`~/.gemini/rules/ui-design.md` 与 `~/.gemini/rules/flutter.md`（通用工程纪律、索引优先三级按需读取、Design Token 零硬编码、GPU 亚克力约束、`Isolate` 并发、职责优先与分层文件体量门禁：`lib/` 600 软提醒 / 800 硬上限、`test/` 1000 硬上限，触及即收敛单模块封口 SOP 及平台抽象原则均直接生效，此处不重复）。**通过 Gemini Bridge 等外部工具接入本仓库时，在制定方案、改代码或运行构建/测试前，必须先读取 `C:\Users\sakur\.gemini\GEMINI.md` 并按其触发条件表按需加载 `C:\Users\sakur\.gemini\rules\` 下对应规范文件。**本文件仅定义 **ZakoViewer** 专属技术栈、架构契约与业务红线。
>
> **旧源码对照策略**：`main` 分支保留原版 Kotlin 源码与旧版 `CODEBASE_INDEX.md` 作为权威业务逻辑对照表。任何阶段查阅旧逻辑时，统一通过 `git show main:<path>` 只读查看，严禁修改或破坏 `main` 分支。

---

## 1. 锁定技术栈（优先成熟库，严禁造轮子，按阶段增量引入）

| 能力域 | 锁定依赖 | 引入阶段与业务约定 |
| :--- | :--- | :--- |
| **状态与路由** | `flutter_riverpod`、`go_router` | **阶段一**；单向数据流 + 状态机，业务逻辑 100% 沉淀在 Notifier/Provider，UI 层仅做薄壳展示 |
| **双风格 UI 与桌面特效** | Material 3、`fluent_ui`、`dynamic_color`、`flutter_acrylic`、`window_manager` | **阶段一**；Android 12+ 启用莫奈取色，非 12+ 与桌面端提供 fallback 种子色；Win11 启用原生 Mica/Acrylic 与无边框自定义标题栏 |
| **数据与网络** | `drift`、`dio`、`dart:io` (`HttpServer`) | **阶段二**；Drift (SQLite) 响应式 Stream 完整映射原 4 张表结构与 `duration` 字段；原生 `HttpServer` 承接本地 Range 流代理与并发分片下载 |
| **视频播放器** | `media_kit`、`media_kit_video`、`media_kit_libs_video`、Media3 ExoPlayer（Android） | **阶段三**；默认底层原生 `libmpv`，双端硬件解码，Windows 端仅使用 `libmpv` 且保持 **0% JVM 依赖**；Android 端「系统内核 (省电)」接入原生 Media3 ExoPlayer（`system_exoplayer`），并通过仅放行回环地址的网络策略复用 `LocalStreamProxy` |
| **权限与系统能力** | `permission_handler`、`screen_brightness`、`volume_controller`、`flutter_foreground_task` | **按需引入**；Android 专属能力（动态桌面图标、外部播放器选择、`MediaStore` 公共目录导出）通过 `MethodChannel` 复用原 Kotlin 代码 |

---

## 2. 目录分层与平台抽象落位

- `lib/core/`：主题 Token 与双主题基础设施（`theme/`）、网络、下载、流代理、加解密、日志，以及平台抽象层（`platform/`：文件读写、存储权限、外部唤起、动态图标、窗口材质的纯 Dart 抽象接口及 Android / Windows 注入实现）。
- `lib/data/`：Drift 数据库、仓储、数据源插件、ZIP 备份还原。
- `lib/features/`：固定按业务分包为 `home`、`detail`、`player`、`favorites`、`downloads`、`history`、`watchlater`、`settings`。
- `lib/shared/widgets/`：跨模块公共组件与全局 Zygote 菜单/弹窗基座。

---

## 3. 核心 UI 解耦架构与三态视觉材质落地

- **页面 = 抽象原子组件 + 风格映射表 $f(x)$ + 宽高排布 $g(w, h)$ + 有界动态密度 $d(w, h)$（多维正交解耦）**：
  1. **原子组件封装**：业务页面（`lib/features/`）只由抽象好的 `ZakoCard`、`ZakoButton`、`ZakoIconButton`、`ZakoSwitch`、`ZakoCheckbox`、`ZakoSlider`、`ZakoChip`、`ZakoProgressBar`、`ZakoDropdown` 与 `ZakoDialogShell` 等基础组件组装，组件内部统一吞掉双端交互与视觉风格差异（如 WinUI 3 `ToggleSwitch`/`ComboBox`/`ContentDialog` vs MD3 控件），业务层严禁裸写 `MouseRegion`、`onSecondaryTapDown`、`InkWell`、`PopupMenuButton` 或原生 `Switch`/`Checkbox`/`Slider`/`Chip`/`AlertDialog`/按钮。
  2. **视觉风格即查表 $f(x)$ 与 Fluent 纯正中性灰阶**：以 `AppVisualStyle`（`MD3 / Mica / Acrylic`）为自变量 $x$，`AppTokens`（`ThemeExtension<AppTokens>`）作为唯一映射表，集中定义不同 $x$ 对应的圆角、着色逻辑、透明度、描边、阴影与字重；半透明卡片严禁叠加内透型 `BlurStyle.normal` 阴影，严禁对可能为 `0x00000000` 的 `surfaceColor` 调用 `.withValues(alpha: >0)`；组件直接查表渲染，严禁在业务页散落 `if (style == ...)` / `if (tokens.isFluent)` 分支或局部魔法数。**Fluent UI (`fluentMica` / `fluentAcrylic`) 红线**：双端亮/暗模式下所有主色、表面、卡片、悬浮菜单与图标均强制锁定 WinUI 3 纯正中性灰阶（`R == G == B`，零彩色偏色、零 Material `surfaceTintColor` 粉红泛色），且在 Fluent 模式下隐藏并禁用莫奈动态取色与自定义种子色。
  3. **宽高比排布与矮宽保护 $g(w, h)$**：不同平台和窗口尺寸仅通过 `AppLayoutSpec` 改变导航形态与卡片的堆叠/网格排列方式，与视觉风格 $x$ 完全正交；当窗口高度较小且 $w/h$ 偏大（分屏或压扁窗口）时，优先收紧纵向间距并切换为侧栏而非底栏，同时严格锁定卡片封面自身宽高比不被拉伸；热切换 $x$ 时只替换 `AppTokens` 参数表重绘，严禁重建页面节点结构。
  4. **有界动态密度 $d(w, h)$ 与防溢出守卫**：按钮尺寸、控件高度、字号阶梯、常规功能图标与空状态矢量图标尺寸随 `MediaQuery.sizeOf(context)` 经 `AppDensitySpec` 按风格基准（MD3 vs Fluent）做分档或 `clamp` 有界插值微调（**严禁无上限纯线性等比缩放**）；图标严格锁定 `1:1` 比例，触控端小窗视觉可收紧但点击热区强制保留 `>= 40dp`，桌面键鼠端允许更紧凑密度，并对系统 `TextScaler` 设置上限防撑爆布局；Windows 端在 `PlatformWindowBridge` 的 `window_manager` 初始化中锁定最小窗口尺寸（`360×540`），确保任意实时拖拽缩放零 `RenderFlex overflow`。
  5. **全宽对齐与 Win11 统一单行下拉控件**：所有设置分组（`SettingsGroupColumn` + `CrossAxisAlignment.stretch` + `SettingsSegmentedCard` 有界 `double.infinity`）及详情页「画质与体积」卡片必须保持 100% 全宽对齐，严禁窄内容塌缩；所有多选项设置项（深浅外观、播放内核、硬件解码、外部播放器、并发下载分片、当前激活数据源、默认优先节点、桌面图标样式）统一收口为 Win11 单行右侧弹窗下拉框（`ZakoDropdown`），行内辅助操作按钮（如「手动验证」「清除凭证」「浏览目录」）与标题同一水平行右对齐放置；下载目录卡片仅展示当前生效路径，各源站实测最佳并发建议直接整合进「并发下载分片」副标题与下拉选项说明中，禁止堆砌额外子目录说明卡或独立建议卡。
- **明暗模式（`ThemeMode`）与三态材质 `2 × 3` 正交联动**：全局提供枚举 `AppVisualStyle { material3, fluentMica, fluentAcrylic }` 与 `ThemeMode { system, light, dark }` 正交热切换（单根 `MaterialApp.router` 内嵌 `FluentTheme`，切换不丢失路由栈、当前 Tab、输入框焦点与滚动位置），壳层顶栏保留明暗快捷切换入口以便联测 `2 × 3` 组合：
  - **Windows 11**：通过 `flutter_acrylic` 对应切换 `solid` / `mica` / `acrylic` 并同步传入真实 `dark` 状态（系统不支持 Mica 时自动优雅降级至 Acrylic 或 Solid），无边框自定义标题栏文字与窗控按钮颜色随明暗自动反转；透明材质模式下必须确保原生窗口、顶层路由与根 `Scaffold` 背景透明，严禁被不透明纯色遮挡；全局 `TextTheme` 与 Fluent `Typography` 显式配置 `Segoe UI` + `Microsoft YaHei UI` 中文字体回退链，杜绝中文回退至宋体或中西文基线错位；**Windows 端禁止主题配色与动态图标定制**（隐藏「应用图标」与「主题与配色」分组，阻断 `DynamicColorBuilder` 注入系统强调色，且相关设置变更器静默忽略），并锁定原版彩色 `app_icon.ico`。
  - **Android**：同步更新系统状态栏与导航手势条图标深浅色，根骨架统一由 `SafeArea` 兜底避让刘海与手势条；`fluentMica` 与 `fluentAcrylic` 模式统一采用 WinUI 3 纯正中性灰阶（`R == G == B`）+ 1px 细描边质感，且 `fluentAcrylic` 仅对固定导航栏、弹窗与控制层启用应用内毛玻璃；**桌面图标锁定原版彩色默认**：原版彩色图标（源自 `main:app/src/main/res/`）设为 `.MainActivityAliasDefault` 默认入口，Android 外观页仅在「桌面图标样式」下拉选择「莫奈线条」时才显示「图标颜色跟随应用主题色」开关。
- **自适应浮层、网格等高与桌面键鼠手感**：
  - 统一浮层收口：窄屏优先底部抽屉，宽屏优先居中弹窗或鼠标锚点菜单；所有弹窗与抽屉必须通过 Token 强制施加 `maxWidth` 上限防宽屏拉通；网格卡片标题由 Token 锁死 `maxLines` 与 `TextOverflow.ellipsis` 保证多列同行等高。
  - 桌面键鼠体验：根部配置适配桌面端的紧凑可拖拽 `ScrollBehavior`；可交互组件统一配备悬停手型光标，全局支持按 `Esc` 逐层关闭浮层/弹窗或退出多选模式。
- **全层级无感懒加载与视口预取守卫**：懒加载原则贯穿启动层、业务逻辑/状态层、数据仓储层与 UI 视图层——冷启动仅初始化首屏最小配置，重型服务（数据库、流代理、播放器内核、下载引擎）推迟至首次业务调用按需初始化；Riverpod Provider / Notifier 采用惰性求值、派生索引/过滤结果缓存（Memoization）与 `.select(...)` 细粒度局部监听防无关重算；推荐流、收藏夹目录/视频列表、观看历史分段流、离线下载列表、稍后再看、运行日志、详情页关联推荐与目录树选择器统一采用 Sliver / Builder 按需懒加载构建，并通过 `AppTokens.scrollCacheExtent` 提供充足的视口预渲染缓冲区；未访问的导航分支按需挂载、已访问分支状态保活，确保在绝不耽误应用正常使用的前提下最小化设备运行负载。
- **通透氛围光晕与零掉帧磨砂卡**：Material 3 下的「我的」页及全套设置页统一复用 `ZakoAmbientHaloBackdrop`（`RepaintBoundary` + `IgnorePointer`）配合半透明玻璃卡（`surface` 半透明填充 + `1px` 高光描边 + 轻柔阴影）实现透光感；**严禁在滚动列表卡片内套用昂贵的 `BackdropFilter`**（防 Android 掉帧发热）；Windows Fluent Mica/Acrylic 模式下光晕组件必须透明透传，不得遮挡原生窗口透明材质。
- **平板/桌面侧栏与竖屏底栏视觉统一**：Material 3 模式下，宽屏/平板侧栏（`ZakoAdaptiveSideNav`）必须与竖屏底栏（`ZakoAdaptiveBottomNav`）使用同一套柔和微着色导航表面 Token 与 `1px` 低对比分割线，消除横屏下“纯白侧栏 ↔ 氛围光晕页”硬切色差且保证切 Tab 零跳色；Fluent Mica/Acrylic 模式继续维持透明 Layer 0 侧栏与 Layer 1 圆角内容框架。
- **视觉一致性与排版节奏**：
  - 个人页与设置页统一采用纯净同粗细线框图标（无彩色图标底块，严禁实心重图标与极细线框混排）；
  - 卡片内分割线统一左缩进对齐标题文字起点（约 `52–56dp`），不横穿左侧图标列；
  - 单行设置项保证舒展最小高度（`56–58dp`），设置总览页保持统一双行节奏并控制副标题长度，严防配合右侧状态胶囊时折成三行；
  - 品牌头像/图标在磨砂光晕背景下优先采用正圆裁切（`ClipOval`）+ 半透明玻璃外环 + 主题微光投影，避免生硬灰影与贴纸割裂感；
  - 「我的」页聚焦个人片库概览、当前源状态与高频工具，「设置」页承载完整配置，严禁两页平铺重复设置项；同组控件紧凑间距、同级按钮/菜单字数对齐、所有删除操作必须二次确认、所有颜色/圆角/图标走全局 Design Tokens（零硬编码）保持刚性生效。
- **状态管理、渲染防闪烁与大屏交互红线**：
  - **严禁在 `build()` 中现建异步 `Future`**（禁止在 `FutureBuilder` 里直接触发磁盘缓存扫描等 I/O）；缓存体积等异步指标必须收敛至 `keepAlive` / 非 `autoDispose` 的共享 Notifier/Provider 或受控 State，仅在初始化、显式变更后或超过冷却期的后台恢复时刷新，且**刷新期间严禁清空既有有效值**（绝不因 `AsyncLoading` / `waiting` 态将胶囊置空），确保在平板弹性回弹与频繁触控滚动下零重扫、零闪烁；
  - **滚动驱动的顶栏样式必须局部隔离重绘**：使用防抖阈值（如 `pixels > 8.0`）配合 `ValueNotifier<bool>` + `ValueListenableBuilder` 仅局部刷新顶栏，**严禁**在滚动监听中触发整页 `setState()`；
  - **全屏播放退出方向治理**：必须区分平板大屏（`shortestSide >= 600dp`）与手机；平板退出全屏播放**绝不**强制切回竖屏，直接解锁为自由旋转（`[]`）；手机若因全屏锁横屏退出时临时恢复竖屏，必须在短暂过渡（`300–500ms`，带 `mounted` 与并发代数保护）后自动解锁回 `[]`，严禁将 Activity 永久锁死在 `portraitUp`；详情页退出与无详情直退（`player_exit_no_detail`）两条路径必须行为一致。

---

## 4. Windows 绿色便携零残留红线

- Windows 端所有运行时数据统一收口在 `Platform.resolvedExecutable` 同级的 `./data/` 目录下：
  - `data/db/`（Drift SQLite 数据库）
  - `data/cache/`（封面与临时缓存）
  - `data/logs/`（运行诊断日志）
  - `data/config/`（应用配置持久化）
- **绝对禁止**向 `%AppData%`、`%LocalAppData%` 或 Windows 注册表写入任何数据；**禁止**在 Windows 端使用 `shared_preferences` 或第三方缓存库的默认系统路径，确保删除软件目录即 100% 物理卸载零残留。

---

## 5. Zygote 全局基座菜单、卡片交互与文案红线

- **统一菜单基座**：长按菜单（Android 底部抽屉 / Windows 右键上下文菜单）与多选顶栏 `⋮` 菜单必须复用同一套 `BaseVideoMenuAction` 枚举与三段式构建结构：
  1. **通用基座区**（顺序锁死）：`batchSelect`（批量多选）→ `addToFavorite`（加入收藏）→ `watchLater`（稍后再看）→ `videoDetail`（视频详情）→ `fileInfo`（文件信息，含副标题「查看路径、大小与本地状态」）；
  2. **页面专属插槽**（`extraActions`）；
  3. **沉底危险区**（`destructiveAction`，高亮危险色，点击必须触发二次确认）。
  - 业务页仅允许通过 `excluded` 做减法、通过 `extraActions` / `destructiveAction` 做扩展；底层裸列表渲染函数必须设为私有（`_` 封口），严禁业务页自行拼装通用菜单。
- **收藏夹多选三态**：严格区分「仅视频 / 仅目录 / 混合选中」三种选中态并动态裁剪可用操作。
- **列表卡片极简交互**：视频列表卡片右侧严禁保留独立删除按钮或 `⋮` 更多按钮（仅「下载中」卡片允许保留暂停/继续控制按钮）。
- **文案与搜索框规范**：
  - 界面文案与错误提示必须**简洁直白、无机器味**。
  - 同级弹窗按钮与菜单项严格遵循 **4 字对齐规范**（如「视频详情」「加入收藏」「稍后再看」「备份还原」「清理缓存」「删除文件」「取消操作」「确认删除」）；「清理缓存」入口隐藏尾部缓存大小数字，点击即触发清理与反馈。
  - 播放器「更多选项」菜单统一收口于 `PlayerMoreMenuButton` 中性悬浮层（内嵌播放器 7 项：`加入收藏 / 稍后再看 / 外部播放 / 节点测速 / 节点选择 / 播放内核 / 硬件解码`；全屏播放器 8 项增补 `视频详情`），严格对齐 `main` 能力集合。
  - 全局搜索框必须集成滚动失焦、点击外部失焦与提交自动失焦。

---

## 6. 核心协议与老版本数据兼容红线

- 采用「关于」页版本号 5 连击解锁外部 JS 插件导入开关（`externalPluginsUnlocked`）；应用默认仅释放并启用可手动删除的 `assets/plugins/msn_news.js`（文章资讯插件），视频源注册表默认为空，待用户自行导入视频类 `.js` 插件后自动激活视频视图；封面模糊开关 `coverBlurEnabled` 始终尊重用户手动设置，严禁静默覆盖。
- 严格沿用汉字诗词分享编解码协议。
- 全链路严格遵守 1-based 分页契约。
- **真实动态流媒体路由**：严禁在生产或测试代码中使用任何写死的地区假节点（`HK / JP / SG / US` 等），`CdnProbeNotifier` 与 `CdnSmartRouter` 必须基于当前视频实际解析到的流媒体 URL 动态生成「线路 1..N」并执行真实并发 Range 测速；同时 `AppPreferencesSnapshot.fromJson` 须向后迁移老版本节点、播放器内核与软解枚举值。
- 备份导入/导出必须向后兼容老版本 Room v4 的 ZIP 备份数据结构（含 `duration` 等字段）。

### 播放器、本地代理与持久化红线

- **`libmpv` 与 `LocalStreamProxy` 严格 HTTP 语义**：严禁对 VOD HLS 或回环代理启用 `reconnect_at_eof=1`；本地代理响应的 `Content-Length` 必须严格等于实际输出字节（含 TS `0x47` 脏头剥离后），未知长度走 chunked；面对 `Range: bytes=start-` 且 `start >= totalLength` 必须返回标准 `416 Range Not Satisfiable`，严禁忽略 `Range` 从字节 `0` 回吐 `200 OK`。
- **起播续播与历史防倒洗**：续播位置优先通过底层原生参数透传（`libmpv` `start` 属性且无续播时重置 `'none'`；ExoPlayer `initialize()` 后先 `seekTo` 再 `play`）并配合首帧/就绪后落地校验与有界重试；起播自动打点、起播失败或初始续播尚未落地前的退出（`0` / `< 3s`）**严禁**覆盖数据库中已有的非零 `lastPositionMs`（仅显式手动拖动或重播允许重置）。
- **双向别名 ID 对齐**：同 `sourceId` 下必须维护 `aliasId <-> canonicalId` 双向等价映射，打通本地下载命中、收藏识别与观看历史去重合并，同时保持各类资源的删除操作严格隔离。
- **平台能力诚实与可观测性**：严禁保留未接线的占位设置项（Windows 自动隐藏/归一为 `libmpv`；Android 真正接入 Media3 ExoPlayer（`video_player`）并通过仅放行 `127.0.0.1`/`localhost` 的 `network_security_config.xml` 复用 `LocalStreamProxy`，外网严格维持禁用明文）；关键诊断日志必须准确反映真实运行态（如 `engine=libmpv|system_exoplayer`、`probe=segment|manifest`）；上游 HTTP 4xx/5xx 诊断日志必须复用共享格式化器（`HttpDiagnosticFormatter`）输出脱敏后的关键响应头、请求来源上下文与文本正文摘要（二进制响应仅记 `<binary N bytes>`），禁止只打印裸 `statusCode`。

---

## 7. 版本号、代码索引与双端构建产物规范

- **应用标识与版本基线**：
  - Android `applicationId` 固定为 `moe.zako.viewer`，应用显示名固定为 `ZakoViewer`（严禁使用 `com.example`）。
  - 跨平台插件化架构已推进至 **`4.0.0+200`**（契约 `v4.0.0-sdk.1`，硬切 `apiVersion: 2`，彻底废除 v1 兼容）纯插件宿主基线（推荐页/详情页受控板块引擎 + 统一流/画质模型 + 通用 `accessLock` 与空页穿透 + `playlist` 合集多选批量下载 + 零信任 QuickJS-NG 插件生态）。
- **索引增量实测同步（严禁全量读码）**：每次增删改源码文件后，先运行 `scripts/index_delta.ps1 -SyncLoc` 获取自 `LAST_INDEXED_COMMIT` 起的增量变更清单（`A`/`M`/`D`/`R`）、全盘对账、实测行数同步与 5 分区统计，仅读取变更文件局部更新 `CODEBASE_INDEX.md` 并刷新顶部统计与 `LAST_INDEXED_COMMIT`（严禁读取未变更源码文件）；更新索引后必须通过 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/index_delta.ps1 -Verify` 返回 `0`。
- **单架构精准裁剪与包体控制**：拒绝塞入多套 CPU 架构库的肥胖通用包；除非后续用户明确指令针对特定架构独立分包，默认严格按目标平台单架构最小化打包，且**双端最终交付产物统一收口输出至项目根目录 `dist/` 下**（严禁将产物保留在 `build/app/outputs/flutter-apk/` 等中间编译目录）：
  - **Android 构建产物**：严格锁定 `arm64-v8a` 单一 ABI（通过 `--target-platform android-arm64` 与 Gradle `jniLibs.excludes` 双重剔除 `armeabi-v7a`、`armeabi`、`x86`、`x86_64`、`riscv64`），统一移动输出至 `dist/ZakoViewer-<versionName>-arm64-v8a-<buildType>.apk`，并清空 `build/app/outputs/flutter-apk/` 与 `build/app/outputs/apk/` 下的中间 `.apk` / `.sha1` 文件；本地 Gradle 子构建严禁附加 `--no-daemon`。
  - **Windows 构建产物**：严格锁定 64 位 `x86_64` 单一架构（64 位原生进程无需且无法加载 32 位 `x86` DLL，严禁打入 `arm64`、`x86` 32 位库及 `.pdb`/`.lib`/`.exp` 调试符号冗余），采用绿色便携 ZIP 分发，通过 `scripts/` 下打包脚本动态读取 `pubspec.yaml` 版本号并统一输出至 `dist/ZakoViewer-<versionName>-windows-x86_64-<buildType>-portable.zip`，且显式排除开发调试期生成的 `./data/{db,cache,logs,config}` 运行时目录。
- **双端编译与产物目录汇报**：每次完成代码修改与编译后，必须同步编译 **Windows** 与 **Android** 双平台产物并统一收口至 `dist/` 目录，在最终回复中明确告知产物目录及完整文件路径。
- **每窗门禁全绿自动本地存档**：每轮任务在全部四道门禁（`dart scripts/check_imports.dart --check-loc --progress`、`flutter analyze`、`flutter test`、`powershell -NoProfile -ExecutionPolicy Bypass -File scripts/index_delta.ps1 -Verify`）通过并核对 `git status --short` 无多余临时文件后，必须自动执行一次语义清晰的本地 `git commit` 存档；未经用户明确指令，严禁执行 `git push` 或创建发版 Tag。
- **架构门禁自动强校验**：`scripts/check_imports.dart`（伴生 `scripts/check_imports_arch.dart`）除检查 29/29 `*_api.dart` 封口、`show` 白名单与禁跨 `src/` 外，已升级硬拦截模块级 Tarjan 0 循环依赖、层级方向与 `core -> data` 棘轮锁、`features`/`shared` 底层库（`dio`/`drift`/`sqlite3`/`media_kit*`/`dart:io`/`Platform.`）渗漏、全仓历史禁词扫描（`forbidden_terms`）、全仓门面 0 死导出，以及分层 LOC 门禁（`lib/` >600 软提醒 / >800 硬阻断，`test/` >1000 硬阻断）。
- **发版与安全卫生**：大幅重构或架构级变更递增主/次版本号（纯文档改动不递增版本号）；发版前必须跑通五道硬门禁（`dart scripts/check_imports.dart --check-loc --progress`、`flutter analyze`、`flutter test`、`scripts/index_delta.ps1 -Verify` 与真 QuickJS-NG DLL 集成测试），并校验 `dist/SHA256SUMS.txt` 与当前代码提交完全匹配（且确认 `forbidden_terms = 0`）后方可打标发布；未完成本阶段验收并获得用户明确确认前，严禁自动执行 `git push` 或创建发版 Tag；严禁提交任何敏感凭证（`keystore.properties`、`*.jks`、`*.keystore`、`local.properties`）与 `dist/` 构建产物，且公仓文档、Commit、Tag 与 Release Notes 严禁出现任何私有插件名或第三方视频站名。

### 测试防卡死铁律

1. 业务逻辑、状态机与安全守卫优先编写纯 Dart `test()`，非必要不新增 `testWidgets`。
2. `testWidgets`（`FakeAsync`）内严禁直接 `await` 真实磁盘 I/O（如 `Directory.createTemp`、`File.readAsBytes`）或真实 `Isolate`：临时目录必须用 `createTempSync()` 或纯内存 Fake；确需等待真实异步操作时必须用 `tester.runAsync(...)` 包裹。
3. `testWidgets` 中存在加载指示器、进度条或持续动画时严禁调用 `pumpAndSettle()`，改用显式步进 `pump(Duration(...))` 或有界轮询。
4. 涉及 `QuickJsIsolateExecutor`、`ReceivePort`、`StreamController`、`Timer` 或 `HttpServer` 的测试必须在 `addTearDown` 中强制 `dispose()` / `close()`，单跑排错一律附加 `--timeout 20s -r expanded`。

### JS 插件 SDK 契约同步铁律

1. `docs/PLUGIN_SDK.md` 是 ZakoViewer JS 插件契约的唯一权威文档（SSOT）。
2. 每次修改 `lib/core/js_engine/`、`lib/data/source/src/plugin/`、`home_feed_filter_helper.dart`（筛选参数映射）、人机验证透传或下游出口守卫时，必须主动判断是否影响插件契约（Manifest 字段、权限、`host.*` API 签名与配额、出口阀门上限、熔断边界、导出函数或回传/查询参数）。
3. 只要任一变更影响插件契约，必须在同一次提交中同步更新 `docs/PLUGIN_SDK.md` 并递增顶部 `契约版本` 与 `最后更新日期`，严禁代码改完而文档滞后。
4. **v4.0.0 跨代契约硬切（`v4.0.0-sdk.1` / `apiVersion: 2`）**：彻底废除 `apiVersion: 1` 兼容与降级分支（静态审计与冷启加载期以 `UNSUPPORTED_API_VERSION` 拒绝旧版插件）；保留宿主受控原语（`host.codec` / `host.hls` / `host.crypto`）与 `minHostVersion`（`HOST_VERSION_TOO_LOW`），升级为推荐页/详情页受控板块引擎（`getHomeSections` / `DetailSection`）、干净 `getFeed`、统一流与画质模型（`resolveStream` + 宿主 Master M3U8 自动展开与 HEAD/Range-0 体积探测）、通用 `accessLock` 与 `playlist` 合集多选批量下载。

---

## 8. 增量演进治理红线（防重复造轮子、安全边界独立与测试按域归口）

1. **复用底层纯算法、但保持各业务入口安全边界独立**：
   - 新增或修改任何纯解析/校验算法（HLS/M3U8 解析、TS `0x47` 脏头剥离、URL 规范化、IP 分类、路径清理、安全文件名、重定向目标解析）前，**必须先检索 `CODEBASE_INDEX.md`**，优先复用或沉淀到现有公共底层门面，**严禁**为避开跨模块改动而在局部私自复制一套相似轮子；
   - **安全策略不强行合并**：插件沙箱、下载器、播放器本地代理、封面缓存等模块的信任边界不同，**只共享底层纯算法，各入口的信任决策与安全策略保持独立**，严禁为了减行数合并成单一的 `UniversalSecurityGuard`。
2. **测试按业务域归口、停止按版本号无限新开碎片测试文件**：
   - 后续修复 Bug 或小幅迭代，优先将回归用例追加至对应业务域的现有测试文件（在 `1,000` 行硬上限内），**不再**每次提交都新建 `v3xx_xxx_test.dart`；仅当全新独立模块落地或目标测试文件接近 1,000 行时，才按业务域拆分新文件；
   - 跨 2 个及以上测试文件复用的 Fake Downloader、Mock Dio 或本地 `HttpServer` 脚手架，优先沉淀至 `test/support/` 复用，避免在不同测试文件里反复复制数百行样板代码。
3. **高内聚优先于机械拆文件**：
   - 保持 `lib/` 600 软提醒 / 800 硬上限与 `test/` 1,000 硬上限，但**严禁**为了凑行数而强行拆散高度内聚的逻辑、制造只做转发的碎片文件。
4. **存量不动、增量清理**：
   - 不为了单纯降行数或低 ROI 目标而对已稳定的旧模块（如下载器、已完成封装的核心模块）做大面积无收益重构；但在重构或替换某项能力、或顺路修改既有重复追踪器时，必须彻底移除不再使用的死代码与过时兜底分支。

---

## 9. 实战经验固化（2026-12 迭代沉淀，宿主通用）

### 9.1 协作与验证纪律
- 诊断视频/截图必须完整看完、逐项列全问题并与日志对照后再下结论，禁止只报第一个现象就动手。
- 汇报严格区分「门禁验证了什么」与「真机还没确认什么」，禁止把测试通过说成问题已解决。
- 迭代中只跑相关测试 + analyze（analyze 失败即停），打包前跑一次全量；同类缺陷必须全仓排查同型代码并说明排查范围。
- 交付物必须可见可达：一次只给一条最新脚本并明说顺序，旧脚本作废要明说；声称已发送/已覆盖前先核对文件大小与修改时间。
- 未经明确指令不推送、不打 Tag；本地提交信息同样受禁词门禁约束（待推送提交信息纳入扫描）。

### 9.2 PowerShell 与编码避坑
- 禁止用默认编码 `Get-Content` 读写含中文的 UTF-8 文件（会转码成乱码）；一律 `[IO.File]::ReadAllText/WriteAllText` + `UTF8Encoding($false)`，或显式 `-Encoding utf8` 并注意 PS 5.1 的 BOM 差异。
- 命令输出重定向到日志文件（`>`/`>>`），不用 `Start-Transcript`（会吞测试进度与部分 git 输出）；重定向日志多为 UTF-16，读取时转码。
- `git diff --stat` 等会进分页器，统一 `git --no-pager`。
- Dart 非 raw 字符串中正则转义必须双写（`\\d`、`\\s`、`\\(`），插值字符串中的字面 `$` 必须转义为 `\$`；改完先跑 analyze 再跑测试，避免级联误报。
- 历史改写用 `python -m git_filter_repo`（pip 脚本目录可能不在 PATH）；改写前先 `git bundle` 备份，改写后 `git fsck --full --strict` 验证，旧对象用 reflog expire + gc 清理。

### 9.3 状态与数据一致性
- 跨重启的状态必须落盘持久化（如修复中标记进 DB 并写迁移），内存标记在进程被杀后丢失会造成「全部完好」式误报；扫描结论优先级：丢失 > 修复中 > 未完成 > 改名提示 > 全部完好，存在未完成任务时绝不报全部完好。
- 完成与暂停竞态：已落地的完成胜过暂停；恢复/启动时用最终文件完整性对账（体积容差守卫，半成品拒绝），完成路径统一清理临时分片/元数据残留。
- 候选线路刷新必须整线采纳（id/name/headers 一并持久化），只比 URL 会因旧标识格式卡死重试；空候选绝不启动，先经详情重拉，失败如实报错。
- 下载命名以标题为主、标识兜底、同名加后缀；存量数字名文件提供确认式批量改名并同步 DB 路径，资产文件随主文件迁移、失败回滚。
- 卸载插件必须清净其会话凭证、节点/并发配置、隔离缓存与原生 WebView Cookie（共享域名除外），且零触碰收藏/历史/下载等长期数据；卸载后活动源自动回退，复装自动激活。

### 9.4 性能与稳定性
- 大批量文件扫描/删除禁止在 UI isolate 同步执行：分片异步 + 预算截断 + 进度回调 + 防重入 + finally 复位状态，否则真机 ANR 冻结。
- 播放器 open 前必须等视频 surface 就绪；硬件解码直连失败降级软解并记住不再重试崩溃路径。
- 冷启动首帧只做增量写入，禁止全量 diff 删除；异步指标刷新期间保留旧值防闪烁。

### 9.5 插件契约与合规（宿主侧）
- 插件错误码约定 `[code]` 必须由宿主适配层完整解析（100–599），只认个别码会把业务错误误报为 500；契约变更同提交更新 SDK 文档并递增契约版本。
- 人机验证凭证采集必须校验非空才保存/关闭弹窗，空结果保留重试；应用凭证先同步生效再异步落盘，避免初始化 I/O 阻塞刷新。
- 实体聚合进入时清干净残留筛选状态，空首页自动降级关键词搜索一次；聚合页退出按钮须区分推入式（返回详情）与首页内筛选（回首页）。
- 实体/人物等标签文案由插件供给、宿主透传，宿主兜底只用中性词；宿主禁止硬编码带联想色彩的分类词，子串误伤（如「完成人机验证」）也要改写避开朴素检索。
- 禁词门禁覆盖：当前树路径+内容、待推送提交信息；词表编码存储不留明文；新数据源接入时同步扩词表（含 CDN/别名域名）。
- 错误与离线状态必须说明实际原因；需要人机验证时明说并给手动验证路径，禁止笼统报错或裸英文异常上屏。