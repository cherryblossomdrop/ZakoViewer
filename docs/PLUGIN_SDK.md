# ZakoViewer v4.0.0 JS 插件 SDK 契约手册

- **契约版本**：`v4.0.0-sdk.2`
- **适用宿主版本**：`ZakoViewer v4.0.0+204`（硬切 `apiVersion: 2`，**彻底废除 `apiVersion: 1` 兼容**）
- **最后更新日期**：`2026-12-25`

> 本手册是 ZakoViewer 插件契约的唯一权威文档（SSOT），全部数字、字段名与出口限制均取自宿主源码：
> `lib/core/js_engine/src/{js_plugin_manifest, js_static_auditor, js_bootstrap_lockdown, js_host_bridge, js_plugin_kv_store, js_host_codec, js_host_crypto, js_host_hls, js_network_guard, js_webview_transport, platform_js_webview_transport, js_output_sanitizer, js_quota_pool, js_sandbox_runtime, quickjs_isolate_executor}.dart`
> 与 `lib/data/source/src/{hls_master_m3u8_helper, plugin/js_video_data_source, plugin/js_article_data_source, plugin/js_payload_valve, plugin/js_payload_valve_extra, plugin/js_plugin_manager, plugin/js_plugin_storage_helper}.dart`。
> 宿主架构与契约同步规范见 [`../AGENTS.md`](../AGENTS.md)。

---

## 1. 插件生命周期与 v4.0.0 硬切说明

```
导入 → 静态审计（零执行：体积/编码/字节码/Manifest/apiVersion === 2/域名/禁词）
     → 宿主版本兼容校验（可选 minHostVersion → HOST_VERSION_TOO_LOW）→ 防降级 + Diff 预览
     → 原子写入 → 冷启自检（锁定脚本 + 插件源码求值 → __zakoInspectExports 必需导出校验）
     → 失败自动回滚旧版本（PLUGIN_HEALTH_CHECK_FAILED）
调用 → 每次导出调用独立配额会话 → 返回 JSON 消毒（≤ 2 MiB / 深度 ≤ 16）→ JsPayloadValve 出口裁剪
```

- **硬切 `apiVersion: 2`（`UNSUPPORTED_API_VERSION`）**：ZakoViewer v4.0.0 彻底废除 `apiVersion: 1` 历史兼容与降级分支。任何 `apiVersion !== 2` 的插件在零执行静态审计与冷启加载阶段均会被直接拒绝，返回错误码 `UNSUPPORTED_API_VERSION` 并提示用户升级至适配 ZakoViewer v4 的 `apiVersion: 2` 插件。
- **核心架构升级**：
  1. **推荐页受控板块引擎**：新增 `getHomeSections()`（支持 `carousel` / `horizontal_rail` / `grid` 与 `landscape` 16:9 / `portrait` 2:3 画幅），搜索与分页统一收口至干净 `getFeed({ page, category, sort, filters, entityFilter, keyword })`；
  2. **详情页受控板块引擎**：精简 `VideoItem` 强类型内核，详情页下半区由 `sections: DetailSection[]`（`metrics` / `text` / `chips` / `playlist` / `gallery` / `media_rail` / `media_grid` / `comments`）驱动；
  3. **统一流与画质单一真相源**：详情只声明 `lines: VideoStreamLine[]`，播放、测速、画质探测与下载全部通过 `resolveStream(line)` 返回权威 `ResolvedStream`（保留多档直链 MP4 与宿主自动 Master M3U8 展开/HEAD 体积探测）；
  4. **通用 `accessLock` 与 `playlist` 合集批量下载**：零业务硬编码的受限锁定遮罩与合集多选批量入队。

---

## 2. Manifest（`@zako-manifest`）

### 2.1 位置与格式
- 文件开头（允许 UTF-8 BOM、空白、`//` 行注释在前）第一个块注释必须是 `/* @zako-manifest { ... } */`，内部为严格 JSON（不允许尾逗号与注释），≤ **32 KiB**。
- JSON 内不得出现 `*/`（会提前截断注释块）。
- 未知字段会被忽略（人机验证入口由运行期 `host.throwChallenge(url)` 指定）。

```js
/* @zako-manifest {
  "id": "demo_video",
  "name": "Demo Video",
  "version": "2.0.0",
  "author": "Community",
  "description": "示例视频数据源插件（apiVersion 2）",
  "contentType": "video",
  "contentRating": "sfw",
  "apiVersion": 2,
  "minHostVersion": "4.0.0",
  "videoIdPattern": "^demo_[0-9]{1,12}$",
  "allowedDomains": ["example.com", "cdn.example.com"],
  "permissions": ["network"]
} */
(function () {
  "use strict";
  // 纯定义，顶层禁止调用 host.*
  globalThis.plugin = {
    getFilterCatalog,
    getHomeSections,
    getFeed,
    getDetail,
    resolveStream,
    getComments,
  };
})();
```

### 2.2 字段表

| 字段 | 必填 | 类型 | 校验规则 |
| :--- | :---: | :--- | :--- |
| `id` | ✅ | string | 匹配 `^[a-z0-9][a-z0-9._-]{1,63}$`（2–64 字符，仅小写）；不得含 `..`；不得为 Windows 保留名 |
| `name` | ✅ | string | trim 后 1–64 字符 |
| `version` | ✅ | string | trim 后 1–32 字符；按语义化版本比较（可带 `v` 前缀、`-pre`、`+build`） |
| `author` | ✅ | string | trim 后 1–64 字符 |
| `description` | ✅ | string | trim 后 1–256 字符 |
| `contentType` | ✅ | string | `video` 或 `article`（大小写不敏感） |
| `contentRating` | ⬜ | string | `sfw` 或 `nsfw`（大小写不敏感）；**省略、为空或非法值严格 Fail-Closed 归为 `nsfw`** |
| `apiVersion` | ✅ | int | **必须严格等于 `2`**（非 `2` 在静态审计与冷启加载期以 `UNSUPPORTED_API_VERSION` 拒绝） |
| `allowedDomains` | ✅ | string[] | 非空；自动小写并去掉末尾 `.`；见 2.3 |
| `permissions` | ✅ | string[] | 可为空数组；元素只能是 2.5 表内权限（大小写敏感） |
| `videoIdPattern` | ⬜ | string | ≤ 128 字符并通过防 ReDoS 校验（见 2.4）；空串视为未声明 |
| `minHostVersion` | ⬜ | string | 可选 SemVer（如 `"4.0.0"`，≤ 32 字符）；宿主版本低于该值时抛出 `HOST_VERSION_TOO_LOW` |

### 2.3 `allowedDomains` 规则
- 匹配规则：请求主机 `== 域名` 或以 `.域名` 结尾（声明 `example.com` 即覆盖全部子域）。
- 静态审计拒绝（`UNSAFE_ALLOWED_DOMAIN`）：含 `*`、`/`、`:`、`@`、`\` 或空白；`localhost`、`*.localhost`、`*.local`、`*.internal`、`*.lan`、`*.home.arpa`；任何 IP 字面量及十进制/十六进制/八进制/缩写 IPv4；不含 `.` 的单级名。
- 校验时机：每次 `host.http.request` 的初始 URL、**每一跳重定向**、`host.throwChallenge` 目标。

### 2.4 `videoIdPattern` 防 ReDoS 规则（`REDOS_PATTERN_REJECTED`）
1. 长度 ≤ 128；
2. 禁止反向引用 `\1`–`\9`、`\k<name>`；
3. 禁止后行断言 `(?<=` / `(?<!`；
4. 分组带量词时，组内不得再有量词或 `|` 分支；
5. 禁止相邻无限通配 `.*.*` / `.+.*`；
6. 必须能被 Dart `RegExp` 编译。

### 2.5 权限枚举与 `host.capabilities`

| 权限 | 解锁能力 | 未声明时 |
| :--- | :--- | :--- |
| `network` | `host.http.request` | `Permission denied: plugin '<id>' lacks 'network'` |
| `webviewChallenge` | `host.throwChallenge` 与 `host.http.request({ ..., transport: "webview" })` | 同上（`webviewChallenge`） |
| `kvStorage` | `host.kv.get/set/remove` | 同上（`kvStorage`） |

`host.html.*`、`host.crypto.*`、`host.codec.*`、`host.hls.*`、`host.log` 无需额外权限。

宿主注入只读 `host.capabilities` 供插件运行时探测：

```js
// host.capabilities（v4.0.0-sdk.1）
{
  sdkVersion: "v4.0.0-sdk.1",
  apiVersion: 2,
  homeSections: true,
  detailSections: true,
  unifiedStreams: true,
  accessLock: true,
  playlistBatchDownload: true,
  supportsWebViewTransport: true,
  supportsClientHints: true,
  supportsProxyRouting: true,
  supportsFilterGroups: true,
  supportsToggleFilterGroup: true,
  supportsEntityFilter: true,
  supportsDetailGallery: true,
  supportsCoverHeaders: true,
  supportsContentRating: true,
  supportsPlaylist: true,
  supportsPaginatedComments: true
}
```

---

## 3. 沙箱运行时约束

| 项目 | 值 |
| :--- | :--- |
| 单次导出调用 CPU 超时 | **8 s**（`host.http.request` 等待期间暂停计时；初始化同样 8 s） |
| 内存上限 / 栈上限 | **24 MiB** / **512 KiB** |
| 源码体积 | ≤ **512 KiB** |
| 返回值 / 宿主参数 JSON | ≤ **2 MiB**，嵌套深度 ≤ **16**；`__proto__` / `constructor` / `prototype` 键被剥除 |
| 熔断阈值 | 连续 **3** 次可计数故障 → `PLUGIN_QUARANTINED`；任一次成功清零 |
| 被删除的全局 | `eval` `Function` `Atomics` `SharedArrayBuffer` `WebAssembly` `Intl` `std` `os` `bjson` `print` `sendMessage` `setTimeout` `console` |
| 被封杀的构造器 | `function`、`async function`、`function*`、`async function*` 原型上的 `constructor` |
| 顶层调用 `host.*` | 禁止（`HOST_CALL_DURING_INIT`） |

熔断计数范围：执行超时、OOM / 栈溢出、Isolate 崩溃、未捕获的 `JsSecurityViolationException`（`DNS_EMPTY` 与 `DOMAIN_NOT_ALLOWED` 除外）。不计数：人机验证、网络 / TLS / Socket / 超时 / 取消、插件自行抛出的业务错误。

---

## 4. `host.*` API 参考

所有方法均返回 `Promise`；宿主侧错误以 `Error` reject，`message` 形如 `__ZAKO_HOST_ERR__:<reqId>:<异常描述>`。

### 4.1 每次导出调用配额（并发调用采用引用计数隔离配额池）

| 配额 | 上限 | 超限异常码 |
| :--- | :--- | :--- |
| `host.http.request` 次数 | **12**（`http` 与 `webview` 共享；重定向跳不重复计数） | `HTTP_QUOTA_EXCEEDED` |
| 重定向跳数 | **5** | `TOO_MANY_REDIRECTS` |
| 请求体 / 响应体 | **512 KiB** / **4 MiB** | `REQUEST_BODY_TOO_LARGE` / `RESPONSE_TOO_LARGE` |
| 请求 URL / 请求头 | URL ≤ 4096 B；头 ≤ 24 个（名 ≤ 64、值 ≤ 2048，禁 CR/LF/NUL） | `HOST_ARG_TOO_LARGE` / `TOO_MANY_HEADERS` / `HEADER_CRLF_INJECTION` |
| `host.html.select` + `selectAttr` | **30**（HTML ≤ 2 MiB，CSS ≤ 256 字符，单次返回 ≤ 500 节点） | `HTML_QUOTA_EXCEEDED` / `CSS_SELECTOR_TOO_LONG` |
| `host.crypto.*` | **30**（单次明文/密文 ≤ 1 MiB） | `CRYPTO_QUOTA_EXCEEDED` |
| `host.codec.*` | **200**（输入/解码输出 ≤ 2 MiB，`resolveUrl` ≤ 4096 B） | `CODEC_QUOTA_EXCEEDED` / `CODEC_OUTPUT_TOO_LARGE` |
| `host.hls.parseM3u8` | **30**（清单 ≤ 2 MiB，`baseUrl` ≤ 4096 B） | `HLS_QUOTA_EXCEEDED` |
| `host.log` | **20** / 单条 ≤ **1024** 字符 | `LOG_QUOTA_EXCEEDED` |
| `host.kv` | 键 ≤ **128** B / 单值 ≤ **32 KiB** / 总量 ≤ **256 KiB** | `KV_KEY_INVALID` / `KV_VALUE_TOO_LARGE` / `KV_QUOTA_EXCEEDED` |

### 4.2 `host.http.request(opts)` → `Promise<Response>`
- 参数：`{ url, method = "GET", headers = {}, body?, timeoutMs = 8000, followRedirects = true, transport = "http" | "webview" }`。
- 返回：`{ status: int, url: string, headers: { [小写键]: string }, body: string }`（非 2xx 不抛异常）。
- `transport: "webview"` 需声明 `webviewChallenge` 权限，强制 `https://`、仅 `GET`/`POST`/`HEAD`、禁传音视频/二进制流（`WEBVIEW_TRANSPORT_MEDIA_BLOCKED`）。
- 自动行为：插件专属内存 Cookie 罐、人机验证后全量 Cookie（含 `HttpOnly`）+ `User-Agent` + `Sec-CH-UA*` Client Hints 注入、跨主机重定向剥离 `Authorization` 与显式 `Cookie`、遵循全局代理并强制执行 Proxy + SSRF 双重防线（仅直连 DNS 解析的 TUN Fake-IP `198.18.0.0/15` 放行）。

### 4.3 `host.html` / `host.crypto` / `host.codec` / `host.hls` / `host.log` / `host.kv` / `host.throwChallenge`
- `host.html.select(html, css)` → `string[]`；`host.html.selectAttr(html, css, attr)` → `string[]`。
- `host.crypto`：`md5`、`sha256`、`hmacSha256(key, msg)`、`randomHex(1..64)`、`base64Encode`、`base64Decode`、`aesDecrypt(cipherText, key, iv = "", mode = "cbc"|"ecb"|"gcm", options?)`。
- `host.codec`：`base64Encode/Decode`、`base64UrlEncode/Decode`、`base64ToHex`、`hexToBase64`、`decodeHtmlEntities`、`parseSetCookies`、`mergeCookieHeader`、`resolveUrl`。
- `host.hls.parseM3u8(content, baseUrl, durationSec?)` → `{ isMaster, variants, segmentCount, totalDurationSec, isEncrypted, hasInitMap, firstSegmentUrl, estimatedBytes }`。
- `host.log(level, msg)`：`DEBUG` / `INFO` / `WARN` / `ERROR`。
- `host.kv`（需 `kvStorage`）：`get(key)`、`set(key, stringValue)`、`remove(key)`。
- `host.throwChallenge(url)`（需 `webviewChallenge`，仅 `https://`）：总是 reject，插件必须**原样 rethrow** 至导出函数外以触发宿主 WebView 人机验证。

---

## 5. `video` 插件导出函数契约（`apiVersion: 2`）

| 导出 | 必需 | 入参 | 返回 |
| :--- | :---: | :--- | :--- |
| `getFilterCatalog()` | ⬜ | 无 | `FilterCatalog`（抛错或未导出时宿主回退默认目录） |
| `getHomeSections()` | ⬜ | 无 | `HomeSection[]` 或 `{ sections: HomeSection[] }`（默认无筛选无搜索首页优先调用；未实现或返回空自动回落 `getFeed({ page: 1 })`） |
| `getFeed(q)` | ✅ | `{ page, category?, sort?, filters?, entityFilter?, keyword? }` | `VideoPage`（`page ≥ 1`；搜索统一传 `keyword`） |
| `getDetail(id)` | ✅ | `id: string` | `VideoItem`（含 `lines` 与 `sections`） |
| `resolveStream(line)` | ⬜ | `{ id, name, url, headers, isDirect, forceRefresh, durationSeconds? }` | `ResolvedStream` 或 `null` |
| `getComments(q)` | ⬜ | `{ videoId, page, cursor? }`（仅展开评论区或点击加载更多时按需调用） | `VideoCommentsPage` |
| `getCapabilities()` | ⬜ | 无 | `{ defaultCoverHeaders?: { Referer?, Origin?, Accept?, "User-Agent"? } }` |
| `estimateDownloadBytes(req)` | ⬜ | `{ url, headers, durationSeconds?, bandwidth? }` | 正数字节数（非正数或未导出时宿主自动走 HEAD / Range-0 探测） |

> **已彻底废除的 v1 导出名**：`getRecommend`、`getVideoLists`、`searchVideos`、`getVideoDetail`、`getVideoComments` 不再被识别；`video` 插件冷启自检强制校验 `getFeed` 与 `getDetail` 存在。

### 5.1 强类型精简 `VideoItem` 模型

```json
{
  "id": "demo_10086",
  "canonicalId": "demo_10086",
  "aliasIds": ["legacy_10086"],
  "title": "标题",
  "subtitle": "卡片第二行副文案（可选，如作者/系列）",
  "badges": ["4K", "1.2万"],
  "coverUrl": "https://cdn.example.com/10086.jpg",
  "coverHeaders": { "Referer": "https://example.com/" },
  "duration": "24:00",
  "publishDate": "2026-12-24",
  "isNsfw": false,
  "posterSeed": 10086,
  "accessLock": {
    "badge": "受限",
    "title": "当前内容暂不可播放",
    "subtitle": "请稍后重试或完成解锁"
  },
  "lines": [
    {
      "id": "line_1",
      "name": "主线路",
      "url": "https://example.com/play/10086",
      "headers": { "Referer": "https://example.com/" },
      "isDirect": false
    }
  ],
  "sections": [ /* DetailSection[]，详情态专用，见 5.4 */ ]
}
```

- `badges` 最多保留 **4** 个（每项 ≤ 32 字符）；`subtitle` ≤ 128 字符。
- `accessLock` 为可选通用受限锁定对象（`badge` ≤ 24 字符、`title` ≤ 128 字符、`subtitle` ≤ 256 字符）：卡片渲染角标，播放器渲染统一锁定遮罩与「重新检测」按钮。
- `isNsfw`：当 Manifest `contentRating !== "sfw"` 时，出口阀门强制覆盖为 `true`。
- 历史旧站展示字段（`company` / `series` / `barcode` / `likesCount` / `likeRatio` / `resolution` / `tags` / `description` / `galleryUrls` / `metadataLinks` / `relatedVideos` / `trendingVideos` / `videoLines` / `mp4Lines` / `namedLines` / `isVip`）已全部移除，请通过 `subtitle`、`badges`、`accessLock`、`lines` 与 `sections` 表达。

### 5.2 推荐页受控板块引擎（`getHomeSections()`）

总出口上限：最多 **12** 个板块、单板块最多 **50** 条、总卡片 ≤ **200** 条。支持 3 种受控板块类型，画幅 `cardAspect` 支持 `"landscape"`（16:9，默认）与 `"portrait"`（2:3 竖版海报）：

1. **`carousel`**（顶部焦点横幅/轮播）：
   ```json
   { "type": "carousel", "items": [/* VideoItem[] */] }
   ```
2. **`horizontal_rail`**（横向滑动栏，可选 `moreQuery` 点击「更多」直达 `getFeed`）：
   ```json
   {
     "type": "horizontal_rail",
     "id": "rail_hot",
     "title": "本周精选",
     "cardAspect": "portrait",
     "items": [/* VideoItem[] */],
     "moreQuery": {
       "category": "anime",
       "sort": "hot",
       "filters": { "year": ["2026"] },
       "entityFilter": { "kind": "studio", "value": "studio_a", "label": "某工作室" },
       "keyword": ""
     }
   }
   ```
3. **`grid`**（多列网格；位于末尾且 `hasMore: true` 时，触底分页自动调用 `getFeed({ page: 2, ... })` 并追加到该网格）：
   ```json
   {
     "type": "grid",
     "title": "最新更新",
     "cardAspect": "landscape",
     "items": [/* VideoItem[] */],
     "hasMore": true
   }
   ```

### 5.3 筛选目录（`getFilterCatalog()`）与 `getFeed(q)`

```json
{
  "categories": [
    { "label": "推荐", "value": "" },
    { "label": "番剧", "value": "anime", "defaultOrder": "latest" }
  ],
  "sortOptions": [
    { "label": "最新发布", "value": "latest" },
    { "label": "最多观看", "value": "views" }
  ],
  "filterGroups": [
    {
      "id": "region",
      "label": "地区",
      "controlType": "chips",
      "multiSelect": false,
      "options": [{ "label": "日本", "value": "jp" }]
    },
    {
      "id": "hide_locked",
      "label": "仅看可播",
      "controlType": "toggle",
      "onValue": "1",
      "offValue": ""
    }
  ],
  "supportsTimeRangeFilter": true
}
```

- `getFeed(q)` 仅透传干净查询参数：`{ page, category, sort, filters, entityFilter, keyword }`（彻底废除 `category.order` 强制锁、`mr`/`mv` 兜底、宿主特供 VIP 开关与 `tagQuery` 兼容）。
- `VideoPage`：`{ items: VideoItem[], totalCount?: int, page?: int, pageSize?: int, hasMore?: bool }`（也可直接返回 `VideoItem[]`）。

### 5.4 详情页受控板块引擎（`VideoItem.sections`）

详情页上半区固定为播放器 + 标题/元数据 + 操作栏 + 「画质与体积」卡；下半区按插件返回顺序渲染 `sections`（上限 **20** 个板块），支持 **7** 种受控语义积木：

1. **`metrics`**（指标条，最多 12 项，点击可复制）：
   ```json
   { "type": "metrics", "items": [{ "icon": "like", "label": "好评", "value": "94%" }, { "icon": "code", "label": "编号", "value": "DEMO-01" }] }
   ```
   支持图标名：`like` / `view` / `play` / `code` / `copy` / `date` / `time` / `info`。
2. **`text`**（3 行折叠文本块，最多 4000 字符）：
   ```json
   { "type": "text", "title": "简介", "content": "剧情介绍..." }
   ```
3. **`chips`**（实体/标签芯片组，最多 40 项；点击以 `entityFilter = { kind, value, label: "$title · $label" }` 跳转首页）：
   ```json
   { "type": "chips", "title": "标签", "items": [{ "label": "科幻", "kind": "tag", "value": "sci_fi" }] }
   ```
4. **`playlist`**（合集/选集，最多 100 集；驱动播放器上下集、自动连播与**多选批量下载**）：
   ```json
   {
     "type": "playlist",
     "title": "全集选集",
     "currentIndex": 0,
     "items": [
       { "id": "demo_10086", "title": "第 1 话", "label": "EP 01", "duration": "24:00", "isCurrent": true },
       { "id": "demo_10087", "title": "第 2 话", "label": "EP 02", "duration": "23:45" }
     ]
   }
   ```
5. **`gallery`**（预览图集，最多 24 张，仅允许 `https://` URL）：
   ```json
   { "type": "gallery", "title": "剧照预览", "items": [{ "url": "https://cdn.example.com/1.jpg", "thumbUrl": "https://cdn.example.com/1_s.jpg" }] }
   ```
6. **`media_rail` / `media_grid`**（关联推荐横滑或网格，各自最多 50 项，支持 `cardAspect: "landscape" | "portrait"`）：
   ```json
   { "type": "media_rail", "title": "相关推荐", "cardAspect": "landscape", "items": [/* VideoItem[] */] }
   ```
7. **`comments`**（严格懒加载评论区锚点；折叠态 0 请求，展开后按需调用 `getComments({ videoId, page, cursor })`）：
   ```json
   { "type": "comments", "title": "评论", "totalCount": 42 }
   ```

### 5.5 统一流与画质模型（`resolveStream(line)`）

```json
{
  "url": "https://cdn.example.com/video/10086_1080p.mp4",
  "headers": { "Referer": "https://example.com/" },
  "qualities": [
    {
      "id": "2160p",
      "label": "2160P",
      "height": 2160,
      "url": "https://cdn.example.com/video/10086_2160p.mp4",
      "headers": { "Referer": "https://example.com/" },
      "estimatedBytes": 3221225472
    },
    {
      "id": "1080p",
      "label": "1080P",
      "height": 1080,
      "url": "https://cdn.example.com/video/10086_1080p.mp4",
      "headers": { "Referer": "https://example.com/" }
    }
  ],
  "estimatedBytes": 1610612736,
  "durationSeconds": 1440
}
```

- 播放、测速、详情页「画质与体积」卡、播放器切画质、下载确认弹窗与断点续传全部统一消费该模型。
- 若返回单条 Master `.m3u8`，宿主自动拉取并展开最多 8 个画质变体并按 `BANDWIDTH × 时长 / 8` 估算体积；
- 若返回多档直链 MP4（各档位支持独立 `headers`），宿主完整保留全部画质选项，并对缺少 `estimatedBytes` 的档位执行标准 HTTP `HEAD` / `Range: bytes=0-0` 体积探测。

---

## 6. `article` 插件导出函数契约（`apiVersion: 2`）

| 导出 | 必需 | 入参 | 返回 |
| :--- | :---: | :--- | :--- |
| `getCategories()` | ✅ | 无 | `(string \| { id, label })[]` |
| `getArticles(q)` | ✅ | `{ category, page, liveMode }` | `ArticleItem[]` 或 `{ items: ArticleItem[] }` |
| `getArticleDetail(a)` | ✅ | `{ id, title, summary, sourceUrl, liveMode }` | `ArticleItem` |

Manifest 同样必须声明 `"apiVersion": 2`。内置默认资讯插件 `assets/plugins/msn_news.js` 已随 v4.0.0 升级至 `version: "2.0.0"`、`apiVersion: 2`。

---

## 7. `JsPayloadValve` 出口硬上限速查

| 对象 | 上限 |
| :--- | :--- |
| `getHomeSections` 板块数 / 单板块卡片 / 总卡片 | 12 / 50 / 200 |
| `getFeed` 每页视频 | 100 |
| `getDetail` `lines` / `sections` | 12 / 20 |
| `DetailSection`：`metrics` / `chips` / `playlist` / `gallery` / `media_*` | 12 / 40 / 100 / 24 / 50 |
| `ResolvedStream.qualities` | 8 |
| `VideoItem.badges` / `aliasIds` | 4 / 16 |
| `getComments` 单页顶级评论 / 单条 `replies`（严格 1 层） | 100 / 20 |
| `FilterCatalog`：`categories` / `sortOptions` / `filterGroups` / 单组 `options` / 总选项 | 24 / 12 / 16 / 120 / 500 |
| 文本长度：`title` / `subtitle` / `badge` / `text.content` / 评论 `content` | 300 / 128 / 32 / 4000 / 1000 |

所有文本均剥离 ANSI 转义、控制字符与 Unicode BiDi 覆写字符；URL 仅放行安全 `http://` / `https://`（`gallery` 与评论 `avatarUrl` 严格仅放行 `https://`）；声明式请求头严格过滤危险头与 CRLF 注入。

---

## 8. 插件抛错与错误码约定（`video` 插件）

- 插件业务错误统一以带码格式抛出：`throw new Error("[<code>] <message>")`，`code` 为 HTTP 语义三位码（`100`–`599`），例如 `[400]` 参数无效、`[403]` 上游拒绝、`[404]` 内容不存在、`[429]` 限流、`[503]` 上游不可用；内部格式/解密失败可用 `[-1]`。
- 宿主 `JsVideoDataSource`（`getFeed` / `getDetail` / `getComments` / `getHomeSections`）与 `JsStreamLineResolver.resolveStream` 将行首 `[code]` 解析为 `DataSourceException(code, message)`（`message` 去掉 `[code]` 前缀）；`[-1]`、未带码或越界码一律映射为 `500`。仅在文本中包含 `429` 的旧格式仍兼容映射为 `429`，新插件不得依赖该兼容路径。
- `host.*` 宿主侧错误（网络 `SocketException`、人机验证 `CloudflareChallengeException` 等）必须原样 rethrow 至导出函数外，不得包装成带码 `Error`，否则宿主无法恢复其原始类型。
