# ZakoViewer v3.2.0 JS 插件 SDK 契约手册

- **契约版本**：`v3.2.0-sdk.2`
- **适用宿主版本**：`ZakoViewer v3.2.0+104`（向下兼容 `v3.1.0+` / `v3.0.x+`）
- **最后更新日期**：`2026-12-22`

> 本手册是 ZakoViewer 插件契约的唯一权威文档（SSOT），全部数字与字段名取自宿主源码：
> `lib/core/js_engine/src/{js_plugin_manifest, js_static_auditor, js_bootstrap_lockdown, js_host_bridge, js_plugin_kv_store, js_host_codec, js_host_crypto, js_host_hls, js_network_guard, js_webview_transport, platform_js_webview_transport, js_output_sanitizer, js_quota_pool, js_sandbox_runtime, quickjs_isolate_executor}.dart`
> 与 `lib/data/source/src/{hls_master_m3u8_helper, plugin/js_video_data_source, plugin/js_article_data_source, plugin/js_payload_valve, plugin/js_plugin_manager, plugin/js_plugin_storage_helper}.dart`。
> 宿主架构与契约同步规范见 [`../AGENTS.md`](../AGENTS.md)。

---

## 1. 插件生命周期速览

```
导入 → 静态审计（零执行：体积/编码/字节码/Manifest/域名/禁词）→ 宿主版本兼容校验（可选 `minHostVersion` → `HOST_VERSION_TOO_LOW`）→ 防降级 + Diff 预览
     → 原子写入 → 冷启自检（锁定脚本 + 插件源码求值 → __zakoInspectExports 必需导出校验）
     → 失败自动回滚旧版本（PLUGIN_HEALTH_CHECK_FAILED）
调用 → 每次导出调用独立配额会话 → 返回 JSON 消毒（≤ 2 MiB / 深度 ≤ 16）→ JsPayloadValve 出口裁剪
```

## 2. Manifest（`@zako-manifest`）

### 2.1 位置与格式
- 文件开头（允许 UTF-8 BOM、空白、`//` 行注释在前）第一个块注释必须是 `/* @zako-manifest { ... } */`，内部为严格 JSON（不允许尾逗号与注释），≤ **32 KiB**。
- JSON 内不得出现 `*/`（会提前截断注释块）。
- 未知字段会被忽略（**没有** `challengeEntryUrl` / `webChallengeEntryUrl` 字段；人机验证入口由运行期 `host.throwChallenge(url)` 指定）。

```js
/* @zako-manifest {
  "id": "demo_video",
  "name": "Demo Video",
  "version": "1.0.0",
  "author": "Community",
  "description": "示例视频数据源插件",
  "contentType": "video",
  "apiVersion": 1,
  "videoIdPattern": "^demo_[0-9]{1,12}$",
  "allowedDomains": ["example.com", "cdn.example.com"],
  "permissions": ["network"]
} */
(function () {
  "use strict";
  // ... 纯定义，顶层禁止调用 host.*
  globalThis.plugin = { getRecommend, getVideoLists, getVideoDetail, searchVideos };
})();
```

### 2.2 字段表

| 字段 | 必填 | 类型 | 校验规则 |
| :--- | :---: | :--- | :--- |
| `id` | ✅ | string | 匹配 `^[a-z0-9][a-z0-9._-]{1,63}$`（2–64 字符，仅小写）；不得含 `..`；不得为 Windows 保留名（`con`/`prn`/`aux`/`nul`/`com1-9`/`lpt1-9`） |
| `name` | ✅ | string | trim 后 1–64 字符 |
| `version` | ✅ | string | trim 后 1–32 字符；按语义化版本比较（可带 `v` 前缀、`-pre`、`+build`） |
| `author` | ✅ | string | trim 后 1–64 字符 |
| `description` | ✅ | string | trim 后 1–256 字符 |
| `contentType` | ✅ | string | `video` 或 `article`（大小写不敏感） |
| `contentRating` | ⬜ | string | 内容分级：`sfw` 或 `nsfw`（大小写不敏感，归一为小写）；**省略、为空或任意非法值严格 Fail-Closed 归为 `nsfw`**；只读声明，宿主不提供用户手动覆写 |
| `apiVersion` | ✅ | int | 必须严格等于 `1` |
| `allowedDomains` | ✅ | string[] | 非空；自动小写并去掉末尾 `.`；见 2.3 |
| `permissions` | ✅ | string[] | 可为空数组；元素只能是下表权限（大小写敏感） |
| `videoIdPattern` | ⬜ | string | ≤ 128 字符并通过防 ReDoS 校验（见 2.4）；空串视为未声明；宿主用它判定某个 videoId 是否归属本插件，未声明时恒为不归属 |
| `minHostVersion` | ⬜ | string | 可选语义化版本号（如 `"3.1.0"`，允许可选 `v` 前缀、`-pre`、`+build`，≤ 32 字符）；省略或为空串时不限制（100% 兼容旧插件）；当宿主版本按 SemVer 严格小于 `minHostVersion` 时，安装/更新阶段抛出 `HOST_VERSION_TOO_LOW` |

### 2.3 `allowedDomains` 规则
- 匹配规则：请求主机 `== 域名` 或以 `.域名` 结尾（声明 `example.com` 即覆盖全部子域）。
- 静态审计拒绝（`UNSAFE_ALLOWED_DOMAIN`）：含 `*`；含 `/` `:` `@` `\` 或空白；`localhost`、`*.localhost`、`*.local`、`*.internal`、`*.lan`、`*.home.arpa`；任何 IP 字面量及十进制 / 十六进制 / 八进制 / 缩写 IPv4；不含 `.` 的单级名。
- 校验时机：每次 `host.http.request` 的初始 URL、**每一跳重定向**、`host.throwChallenge` 目标。

### 2.4 `videoIdPattern` 防 ReDoS 规则（`REDOS_PATTERN_REJECTED`）
1. 长度 ≤ 128；
2. 禁止反向引用 `\1`–`\9`、`\k<name>`；
3. 禁止后行断言 `(?<=` / `(?<!`；
4. 分组带量词时，组内不得再有量词或 `|` 分支（拒绝 `(a+)+`、`(a|b)*`、`(\w+\s?)*`）；
5. 禁止相邻无限通配 `.*.*` / `.+.*`；
6. 必须能被 Dart `RegExp` 编译。

### 2.5 权限枚举

| 权限 | 解锁能力 | 未声明时 |
| :--- | :--- | :--- |
| `network` | `host.http.request` | `Permission denied: plugin '<id>' lacks 'network'` |
| `webviewChallenge` | `host.throwChallenge` 与 `host.http.request({ ..., transport: "webview" })` | 同上（`webviewChallenge`）；声明后审计给出 info 级提示 |
| `kvStorage` | `host.kv.get/set/remove` | 同上（`kvStorage`） |

`host.html.*`、`host.crypto.*`、`host.codec.*`、`host.hls.*`、`host.log` 无需额外权限。

> **向下兼容策略（`apiVersion: 1`）**：`v3.2.0-sdk.2` 完整保留 `apiVersion: 1` 与全部 `v3.0.x`/`v3.1.x` `host.*` 函数签名、参数及返回值语义，现存插件无需任何修改即可正常运行。新插件如需感知宿主能力，可通过 `host.capabilities` 运行时探测：
> ```js
> const caps = host.capabilities || {};
> const hasWebViewTransport = caps.supportsWebViewTransport === true;
> const hasClientHints = caps.supportsClientHints === true;
> const hasProxyRouting = caps.supportsProxyRouting === true;
> const hasFilterGroups = caps.supportsFilterGroups === true;
> const hasToggleFilterGroup = caps.supportsToggleFilterGroup === true;
> const hasEntityFilter = caps.supportsEntityFilter === true;
> const hasDetailGallery = caps.supportsDetailGallery === true;
> const hasCoverHeaders = caps.supportsCoverHeaders === true;
> const hasContentRating = caps.supportsContentRating === true;
> const hasVideoRatingMetrics = caps.supportsVideoRatingMetrics === true;
> const hasPlaylist = caps.supportsPlaylist === true;
> const hasPaginatedComments = caps.supportsPaginatedComments === true;
> const hasCodec = typeof host.codec === "object" && host.codec !== null;
> const hasHls = typeof host.hls === "object" && host.hls !== null;
> const hasHmac = typeof host.crypto.hmacSha256 === "function";
> ```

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

## 4. `host.*` API 参考

所有方法均返回 `Promise`；宿主侧错误以 `Error` reject，`message` 形如 `__ZAKO_HOST_ERR__:<reqId>:<异常描述>`。

### 4.1 每次导出调用配额（`JsSandboxPolicy` 默认值）

| 配额 | 上限 | 超限异常码 |
| :--- | :--- | :--- |
| `host.http.request` 次数 | **12**（每次调用计 1 次，重定向跳不重复计数） | `HTTP_QUOTA_EXCEEDED` |
| 重定向跳数 | **5** | `TOO_MANY_REDIRECTS` |
| 请求体 | **512 KiB** | `REQUEST_BODY_TOO_LARGE` |
| 响应体 | **4 MiB**（声明长度或流式累计超限立即中止） | `RESPONSE_TOO_LARGE` |
| 请求 URL | ≤ 4096 字节 | `HOST_ARG_TOO_LARGE` |
| 请求头 | ≤ 24 个；名称 ≤ 64 且为合法 token；值 ≤ 2048 且无 CR/LF/NUL | `TOO_MANY_HEADERS` / `INVALID_HEADER_NAME` / `HEADER_CRLF_INJECTION` |
| `host.html.select` + `selectAttr` 次数 | **30**（共享） | `HTML_QUOTA_EXCEEDED` |
| HTML 输入 | ≤ **2 MiB** | `HOST_ARG_TOO_LARGE` |
| CSS 选择器 | ≤ **256** 字符 | `CSS_SELECTOR_TOO_LONG` |
| 单次返回节点数 | ≤ **500**（超出部分静默截断） | — |
| `host.crypto.*` 次数 | **30**（共享） | `CRYPTO_QUOTA_EXCEEDED` |
| 加解密输入 | ≤ **1 MiB**（Base64 / 密文文本参数 ≤ 2 MiB，解码后 ≤ 1 MiB） | `HOST_ARG_TOO_LARGE` / `CRYPTO_QUOTA_EXCEEDED` |
| `host.codec.*` 次数 | **200**（共享，零网络访问） | `CODEC_QUOTA_EXCEEDED` |
| `host.codec.*` 单次输入 / 输出 | 输入 ≤ **2 MiB**（`resolveUrl` 单参 ≤ 4096 字节），解码输出 ≤ **2 MiB** | `JSON_PAYLOAD_TOO_LARGE` / `HOST_ARG_TOO_LARGE` / `CODEC_OUTPUT_TOO_LARGE` |
| `host.hls.parseM3u8` 次数 | **30**（零网络访问） | `HLS_QUOTA_EXCEEDED` |
| `host.hls.parseM3u8` 清单输入 | ≤ **2 MiB**（`baseUrl` ≤ 4096 字节） | `JSON_PAYLOAD_TOO_LARGE` / `HOST_ARG_TOO_LARGE` |
| `host.log` 次数 / 单条长度 | **20** / **1024** 字符（超长截断） | `LOG_QUOTA_EXCEEDED` |
| KV 键 / 单值 / 总量 | **128** 字节 / **32 KiB** / **256 KiB**（按插件隔离） | `KV_KEY_INVALID` / `KV_VALUE_TOO_LARGE` / `KV_QUOTA_EXCEEDED` |

> **并发调用配额隔离**：同一插件并发执行多个导出调用时，宿主采用引用计数配额池——每次在途调用进入时按 `12 (http) / 30 (html) / 30 (crypto) / 200 (codec) / 30 (hls) / 20 (log)` 独立扩容，退出时立即收紧为 `min(allowed, used + inFlight * perCallLimit)`（全部在途调用结束时归零），保证并发线路互不踩爆且已完成调用的剩余配额绝不泄漏给仍在运行的调用。

### 4.2 `host.http.request(opts)` → `Promise<Response>`

| 参数 | 类型 | 默认 | 说明 |
| :--- | :--- | :--- | :--- |
| `url` | string | 必填 | 仅 `http` / `https`；禁止空白与控制字符（含 `%0a` 等编码形式）、`\`、`//` 开头、`user:pass@`；主机须在白名单内且 DNS 解析结果不得为内网 / 保留地址 |
| `method` | string | `"GET"` | `GET` `POST` `HEAD` `PUT` `DELETE` `PATCH` |
| `headers` | object | `{}` | `host` `content-length` `transfer-encoding` `proxy-authorization` `proxy-connection` `connection` `keep-alive` `upgrade` `te` `trailer` 会被静默丢弃 |
| `body` | string | — | 非字符串会被 `toString()`；UTF-8 编码后 ≤ 512 KiB |
| `timeoutMs` | int | 8000 / 10000 | `"http"` 夹取到 100–8000；`"webview"` 夹取到 100–15000；连接、响应头、响应体读取各自适用 |
| `followRedirects` | bool | `true` | `false` 时 3xx 原样返回，由插件读取 `headers.location` |
| `transport` | string | `"http"` | `v3.2.0` 新增：可选 `"http"` 或 `"webview"`。使用 `"webview"` 必须额外声明 `webviewChallenge` 权限（否则 Fail-Closed 抛 `PERMISSION_DENIED`），与常规 `"http"` **共享单次调用 12 次 HTTP 配额池**，强制 `https://`、仅允许 `GET`/`POST`/`HEAD`、严格校验初始 URL 与最终 URL 均命中 `allowedDomains`、严禁传输音视频/二进制流（`WEBVIEW_TRANSPORT_MEDIA_BLOCKED`）、严禁注入插件自定义脚本；响应体同样受 4 MiB 上限约束（`RESPONSE_TOO_LARGE`）。若命中 WAF/人机质询特征（403/503/429），干净返回状态码与正文而不挂死 |

返回：`{ status: int, url: string, headers: { [小写键]: string }, body: string }`
- `url` 为最后一跳的地址；同名多值响应头以 `", "` 合并；`body` 以 UTF-8（容错）解码。
- **非 2xx 不抛异常**，插件必须自行检查 `status`。
- 自动行为：未设置 `User-Agent` 时使用宿主默认 UA；插件专属内存 Cookie 罐自动收集 `Set-Cookie` 并在后续请求中合并到 `Cookie` 头（插件显式传入的同名 Cookie 会被罐内值覆盖）；人机验证过关后，宿主同时采集全量 Cookie（含 Windows 原生 `ICoreWebView2CookieManager` `HttpOnly` 与 Android `CookieManager`）、`User-Agent` 与白名单消毒后的 Client Hints（`Sec-CH-UA`、`Sec-CH-UA-Mobile`、`Sec-CH-UA-Platform`、`Sec-CH-UA-Platform-Version`、`Sec-CH-UA-Full-Version-List`、`Sec-CH-UA-Arch`、`Sec-CH-UA-Bitness`、`Sec-CH-UA-Model`），并在命中验证域名（缺省为全部 `allowedDomains`）时自动注入；跨主机重定向同时剥离 `Authorization` 与显式 `Cookie`（保留 `Referer` / `Origin` / `User-Agent`，目标域 Cookie 仍由插件 Cookie 罐按域隔离补齐）；303 或 POST 遇到 301/302 改为 GET 并清空请求体；网络路由遵循用户配置的全局代理策略（`direct` 默认直连并兼容 TUN / `system` 跟随系统代理 / `custom` 自定义 HTTP/HTTPS 代理），在任何代理模式下仍强制校验目标 URL 白名单与防 SSRF 边界（禁止目标为内网/回环/保留 IP），且 TLS 严格校验证书与 SNI；Fake-IP 段 `198.18.0.0/15` 仅当直连模式下由域名 DNS 解析得到时放行。

### 4.3 `host.html`
| 签名 | 返回 |
| :--- | :--- |
| `host.html.select(html: string, css: string)` | `string[]`：每个匹配节点的**纯文本**（`textContent`），不含子节点 HTML |
| `host.html.selectAttr(html: string, css: string, attr: string)` | `string[]`：每个匹配节点的属性值，缺失为 `""`；`attr` ≤ 128 字节 |

每次调用都会重新解析整段 `html`；尽量一次取全量属性，避免在循环中调用。

### 4.4 `host.crypto`（零额外权限，配额 30 次/调用）
| 签名 | 返回 | 说明 |
| :--- | :--- | :--- |
| `md5(input: string)` | 小写 hex | 对 UTF-8 字节求摘要 |
| `sha256(input: string)` | 小写 hex | 对 UTF-8 字节求摘要 |
| `hmacSha256(key: string, message: string)` | 小写 hex | `v3.1.0` 新增；HMAC-SHA256 摘要 |
| `randomHex(byteLength: int)` | 小写 hex | `v3.1.0` 新增；密码学安全随机字节，`byteLength` 限定 `1..64`（越界抛 `CRYPTO_INVALID_LENGTH`） |
| `base64Encode(input: string)` | string | 对 UTF-8 字节编码（标准 Base64） |
| `base64Decode(input: string)` | string | 先去除空白；结果按 UTF-8 **容错**解码，二进制内容会失真 |
| `aesDecrypt(cipherText, key, iv = "", mode = "cbc", options?)` | string | 兼容 `v3.0.x` 4 参调用；`mode` 支持 `cbc` / `ecb` / `gcm`；`key` 解码后须为 16/24/32 字节（`CRYPTO_INVALID_KEY`），CBC `iv` 须为 16 字节，GCM `iv` 须为 12–64 字节且认证失败抛 `CRYPTO_AUTH_FAILED`。`v3.1.0` 可选第 5 参数 `options`：`{ cipherEncoding?: "base64"\|"hex"\|"utf8", keyEncoding?: "utf8"\|"hex"\|"base64", ivEncoding?: "utf8"\|"hex"\|"base64", outputEncoding?: "utf8"\|"hex"\|"base64", aad?: string, aadEncoding?: "utf8"\|"hex"\|"base64", tagLengthBits?: 96\|104\|112\|120\|128 }` |

### 4.5 `host.codec`（`v3.1.0` 新增，零额外权限，零网络，配额 200 次/调用）
单次字符串输入与解码输出均限制 ≤ **2 MiB**（`resolveUrl` 单参 ≤ 4096 字节）。

| 签名 | 返回 | 说明 |
| :--- | :--- | :--- |
| `base64Encode(text: string)` | string | UTF-8 文本转标准 Base64（带 `=` 填充） |
| `base64Decode(input: string)` | string | 容错空白与缺失 `=` 填充；非法字符/长度抛 `CODEC_INVALID_BASE64`；输出 UTF-8（容错） |
| `base64UrlEncode(text: string)` | string | UTF-8 文本转 URL-safe Base64URL（无 `=` 填充） |
| `base64UrlDecode(input: string)` | string | 自动处理 `-` / `_`、空白与缺失 `=` 填充，输出 UTF-8（容错） |
| `base64ToHex(input: string)` | string | 兼容标准 Base64 与 Base64URL，二进制安全输出小写 hex |
| `hexToBase64(hex: string)` | string | 容错空白与 `0x` 前缀，二进制安全输出标准 Base64；非法抛 `CODEC_INVALID_HEX` |
| `decodeHtmlEntities(html: string)` | string | 仅解码实体、不剥离标签；覆盖常用命名实体（`&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;` `&hellip;` `&mdash;` `&ndash;` 等）及十进制 `&#...;` / 十六进制 `&#x...;` 数值实体（非法码点原样保留） |
| `parseSetCookies(setCookieHeader: string)` | `{ [name]: value }` | 按 RFC 规则剥离 `Expires=Wed, 21 Oct ...` 日期逗号后拆分多条 `Set-Cookie`，仅提取名值，忽略 `Path`/`Domain`/`HttpOnly`/`Secure`/`SameSite`/`Max-Age`/`Expires` 等属性 |
| `mergeCookieHeader(existingCookie, setCookieHeader)` | string | 将新 `Set-Cookie` 合并覆盖到既有 `Cookie` 头（新值为空删除对应键），返回规范化 `k1=v1; k2=v2` |
| `resolveUrl(baseUrl, relativeUrl)` | string | 基于 Dart `Uri.resolve` 安全解析相对链接，仅放行 `http` / `https`，拒绝 `javascript:`、`data:`、`file:` 等危险协议及控制字符/反斜杠（非法返回 `""`） |

### 4.6 `host.hls`（`v3.1.0` 新增，零额外权限，零网络，配额 30 次/调用）
单次 `content` 输入 ≤ **2 MiB**，`baseUrl` ≤ **4096** 字节。

| 签名 | 返回 |
| :--- | :--- |
| `parseM3u8(content: string, baseUrl: string, durationSec?: number)` | `{ isMaster: bool, variants: Variant[], segmentCount: int, totalDurationSec: double, isEncrypted: bool, hasInitMap: bool, firstSegmentUrl: string \| null, estimatedBytes: int \| null }` |

- `variants` 按 `bandwidth`、`height`、`width` 从高到低排序，每项为 `{ url, bandwidth, width, height, label, codecs }`；`url` 经 `resolveUrl` 转为绝对 URL（危险 URI 自动丢弃），`label` 优先取 `"${height}P"` 否则取 `NAME` 属性。
- `estimatedBytes` 仅在存在有效 `bandwidth > 0` 与有效时长（清单内 `#EXTINF` 累加时长或可选 `durationSec`）时返回 `round(bandwidth * durationSec / 8)`，否则为 `null`。

### 4.7 `host.log(level, msg)` → `Promise<true>`
- `level`：`DEBUG` / `INFO` / `WARN`（或 `WARNING`）/ `ERROR`，大小写不敏感，其他值按 `INFO` 处理。
- `msg` 被压成单行、去除 ANSI / BiDi 控制字符、截断到 1024 字符并自动脱敏 Token，日志标签为 `[JsPlugin:<id>]`。
- 超过 20 次会抛错，建议封装 `_safeLog` 吞掉日志自身的异常。

### 4.8 `host.kv`（需 `kvStorage`）
| 签名 | 返回 |
| :--- | :--- |
| `host.kv.get(key)` | `string \| null` |
| `host.kv.set(key, value)` | `true`；`value` 必须是字符串（`KV_VALUE_INVALID`），对象请先 `JSON.stringify` |
| `host.kv.remove(key)` | `true` |

持久化到 `<pluginsDir>/kv/<id>.json`（原子写入），按插件隔离，卸载插件时清空。

### 4.9 `host.throwChallenge(url)`（需 `webviewChallenge`）
- `url` 必须在白名单内且为 **HTTPS**（`CHALLENGE_REQUIRES_HTTPS`）。
- **总是 reject**：宿主抛出 `CloudflareChallengeException`，并携带排序后的 `allowedDomains` 作为 WebView 可访问范围。
- 插件必须把 reject 的原始错误对象**原样 rethrow** 到导出函数之外，宿主才能识别为挑战并弹出验证；挑战异常会重置熔断计数。
- 用户过关后宿主按插件 ID 持久化全量 Cookie（含 `HttpOnly`）、`User-Agent` 与白名单消毒后的 `clientHints`（`Sec-CH-UA*`），并注入到本插件 Cookie 罐（目标主机 + 全部 `allowedDomains`），冷启动时自动恢复。

## 5. 导出函数契约

宿主以位置参数调用导出函数（`args` 数组展开），返回值可以是普通值或 `Promise`。冷启自检通过 `__zakoInspectExports` 列出 `globalThis.plugin` 上的全部函数并校验必需项。

### 5.1 `video` 插件

| 导出 | 必需 | 入参 | 返回 |
| :--- | :---: | :--- | :--- |
| `getRecommend()` | ✅ | 无 | `VideoItem[]` 或 `{ items: VideoItem[] }` |
| `getVideoLists(q)` | ✅ | `{ page, order, keyword, channel, tags, limit, filters?, entityFilter? }`（`page ≥ 1`，`limit` 夹取到 1–100；`filters` 单选值为 `string`、多选值为 `string[]`；`entityFilter` 为 `{ kind, value, label? }`，仅非空时传入） | `VideoPage` |
| `searchVideos(q)` | ✅ | `{ keyword, page }` | `VideoPage` |
| `getVideoDetail(id)` | ✅ | `id: string` | `VideoItem` |
| `getVideoComments(q)` | ⬜ | `{ videoId, page, cursor? }`（`page ≥ 1`；仅在用户展开详情页评论区或点击加载更多时按需懒加载） | `VideoCommentsPage` |
| `getFilterCatalog()` | ⬜ | 无 | `FilterCatalog`；抛错时宿主回退默认目录 |
| `getCapabilities()` | ⬜ | 无 | `{ defaultCoverHeaders?: { Referer?, Origin?, Accept?, "User-Agent"? } }`；可选声明插件级封面/图集默认安全请求头 |
| `resolveStream(line)` | ⬜ | `{ name, url, headers, isEmbed, forceRefresh, durationSeconds? }` | `ResolvedStream` 或 `null` |
| `estimateDownloadBytes(req)` | ⬜ | `{ url, headers, durationSeconds?, bandwidth? }` | 正数字节数；非正数 / 抛错时宿主回退 HTTP HEAD / Range 探测 |

数据源错误映射：插件抛错消息含 `429` → `DataSourceException(429)`，其余沙箱错误 → `DataSourceException(500)`；挑战异常与熔断隔离错误（`PLUGIN_QUARANTINED` / `EXECUTOR_QUARANTINED`）原样上抛，供上层立即短路。

**`VideoPage`**
```json
{ "items": [/* VideoItem */], "totalCount": 240, "page": 1, "pageSize": 20 }
```
也可直接返回 `VideoItem[]`（`totalCount` 取条数）；`totalCount` 小于条数时取条数，`pageSize` 夹取到 1–100。

**`VideoItem`**（`id` 或 `title` 为空的条目会被丢弃）
```json
{
  "id": "demo_10086",
  "title": "标题",
  "coverUrl": "https://cdn.example.com/10086.jpg",
  "barcode": "ABC-123", "author": "作者", "company": "机构", "series": "系列",
  "viewsCount": 12345, "viewsLabel": "1.2万", "publishDate": "2026-12-01",
  "timestampDaysAgo": 14, "duration": "01:58:00", "sizeLabel": "1.2 GB",
  "resolution": "1080P", "category": "分类", "tags": ["标签A", "标签B"],
  "isVip": false, "isNsfw": false, "vipUnlockDays": null, "vipUnlockMessage": null, "posterSeed": 10086,
  "likesCount": 73, "likeRatio": 0.92,
  "commentsCount": 42,
  "playlist": {
    "title": "合集选集",
    "currentIndex": 0,
    "items": [
      { "id": "demo_10086", "title": "第 1 话", "label": "EP 01", "duration": "24:00", "isCurrent": true },
      { "id": "demo_10087", "title": "第 2 话", "label": "EP 02", "duration": "23:45", "isCurrent": false }
    ]
  },
  "description": "可选视频简介（≤ 4000 字符，HTML 实体解码并清洗控制/BiDi 字符）",
  "galleryUrls": ["https://cdn.example.com/preview_1.jpg"],
  "metadataLinks": [
    { "kind": "actor", "label": "人物名", "queryValue": "actor_01" },
    { "kind": "studio", "label": "机构名", "queryValue": "studio_01" },
    { "kind": "series", "label": "系列名", "queryValue": "series_01" },
    { "kind": "tag", "label": "标签A", "queryValue": "tag_a" }
  ],
  "coverHeaders": { "Referer": "https://example.com/" },
  "namedLines": [
    { "name": "线路 1", "url": "https://example.com/e/abc", "isEmbed": true,
      "headers": { "Referer": "https://example.com/" } }
  ],
  "videoLines": ["https://cdn.example.com/hls/10086/index.m3u8"],
  "mp4Lines": ["https://cdn.example.com/mp4/10086.mp4"],
  "comments": [{
    "author": "用户",
    "date": "2026-12-02",
    "content": "评论内容",
    "likesCount": 12,
    "replyCount": 1,
    "isSpoiler": false,
    "avatarUrl": "https://cdn.example.com/avatar.jpg",
    "replies": [{ "author": "回复者", "date": "2026-12-03", "content": "回复内容" }]
  }],
  "relatedVideos": [/* VideoItem，不再展开嵌套 */],
  "trendingVideos": [/* VideoItem，不再展开嵌套 */]
}
```
数值字段可为数字或数字字符串；`posterSeed` 缺省取 `id` 哈希；非法 URL 被丢弃（封面变为空串）。
- `galleryUrls`（可选，上限 **24** 张）仅允许合法 `https://` URL，拒绝 `http://`、`file://`、`javascript:` 等并自动去重。
- `metadataLinks`（可选，上限 **60** 项）`kind` 仅接受 `"actor" | "studio" | "series" | "tag"`；点击后通过首页结构化 `entityFilter` 精确聚合而不污染 `keyword`；旧插件省略时自动保留 `author`/`company`/`series`/`tags` 跳 `/home?q=` 兜底。
- **封面请求头优先级（P2-1）**：`item.coverHeaders` → `getCapabilities().defaultCoverHeaders` → 默认同源 `Referer` / `User-Agent`；宿主通关 `Cookie` 始终独立保留，声明式头仅放行白名单 `Referer`、`Origin`、`Accept`、`User-Agent`（严格剔除 `Cookie`、`Authorization`、`Host` 等敏感/违禁头）。
- **内容分级出口强约束（`v3.2.0-sdk.1`）**：当插件 Manifest 的 `contentRating` 为 `nsfw`（含未声明/非法值 Fail-Closed）时，宿主 `JsPayloadValve` 与 `JsVideoDataSource` 强制将该插件产出的全部 `VideoItem` 设为 `isNsfw = true`（不允许单条伪装为 `false`）；当 `contentRating` 为 `sfw` 时默认 `isNsfw = false`，并支持单条显式声明 `isNsfw: true`（混合源预留）。
- **视频点赞与好评率指标（`v3.2.0-sdk.2`）**：
  - `likesCount`（可选非负整数）：接受整数或纯整数字符串，拒绝负数、`NaN`/非有限数及超过 `1,000,000,000` 的异常值，非法回退 `null`；
  - `likeRatio`（可选浮点数）：接受数值或数字字符串，严格限定有限值 `0.0 <= value <= 1.0`（例如 `0.92` 表示 `92%`，严禁传百分数 `92` 猜测缩放），非法回退 `null`；
  - 两者均缺省时均为 `null`，详情页不占位、行为 100% 向后兼容。
- **有序播放清单 / 选集（`playlist`，`v3.2.0-sdk.2`）**：
  - 可选字段 `playlist: { title?, currentIndex?, items: VideoPlaylistEntry[] }`，每项为 `{ id, title, label?, coverUrl?, duration?, isCurrent? }`；
  - `items` 上限 **100** 条，按消毒后的安全 `id` 去重，丢弃 `id` 或 `title` 为空的项；`title` ≤ 128 字符、`label` ≤ 64 字符、`duration` ≤ 32 字符、`coverUrl` 经 URL 消毒；
  - `currentIndex` 优先取合法范围内的索引，否则自动推导自 `isCurrent === true` 或等于当前视频 `id` 的项；仅当有效条目数 `> 1` 时在详情页与播放器启用选集入口、最高优先级有序上下集切换与可选自动连播；省略时为 `null`，100% 兼容旧插件。
- **按需分页评论与富评论结构（`getVideoComments` + `CommentItem`，`v3.2.0-sdk.2`）**：
  - `VideoItem.commentsCount`（可选非负整数，上限 `1,000,000,000`）用于在折叠态准确显示评论总数角标，缺省回退 `comments.length`；
  - `CommentItem` 扩展可选字段：`likesCount`（非负整数，上限 `1,000,000,000`）、`replyCount`（非负整数，上限 `1,000,000`）、`replies`（**严格限 1 层嵌套**、上限 **20** 条，子回复内嵌套 `replies` 一律剥离）、`isSpoiler`（剧透折叠布尔标记）、`avatarUrl`（严格仅允许 `https://` URL，宿主通过 `CoverCacheManager` 走源默认头与代理缓存渲染，绝不裸连）；
  - 可选导出 `getVideoComments({ videoId, page, cursor? })` 返回 `VideoCommentsPage`：`{ items: CommentItem[], totalCount?: int, nextCursor?: string, hasMore: bool }`（单页最多 **100** 条顶级评论，`nextCursor` ≤ 256 字符并清洗控制/BiDi 字符）。宿主在详情页折叠评论区时绝不自动调用，仅在用户主动展开或点击「加载更多」时按需发起请求；旧插件未导出该函数时自动回退展示 `video.comments`。

**`ResolvedStream`**（`url` 非法时整个结果视为 `null`）
```json
{
  "url": "https://cdn.example.com/hls/10086/master.m3u8",
  "headers": { "Referer": "https://example.com/" },
  "qualities": [
    { "id": "auto", "label": "自动", "url": "https://cdn.example.com/hls/10086/master.m3u8", "isAuto": true },
    { "id": "1080p", "label": "1080P", "url": "https://cdn.example.com/hls/10086/1080.m3u8",
      "height": 1080, "bandwidth": 5000000, "estimatedBytes": 2147483648 }
  ],
  "capabilities": { "supportsQualitySelection": true, "isHls": true, "supportsSizeEstimate": true },
  "estimatedBytes": 2147483648,
  "durationSeconds": 7080
}
```
- `qualities[].id` 非法时回退为 `q_<序号>`，`label` 为空时取 `id`。
- `supportsQualitySelection` 在画质数 > 1 时自动为 `true`；`isHls` 在 URL 含 `.m3u8` 时自动为 `true`。
- `durationSeconds > 0` 会按线路 URL 缓存，供下载体积估算使用。
- **宿主 Master M3U8 自动接管（`v3.1.0`）**：插件可直接返回一个 Master `.m3u8` URL（及对应 `headers`）而无需在插件内耗费额外 HTTP 配额展开子清单。宿主在播放协调（`PlaybackSourceCoordinator`）、下载探测（`DownloadProbeService`）与 HLS 下载器（`HlsStreamDownloader`）阶段会自动拉取并审计 Master M3U8、展开最多 8 个画质变体、按目标清晰度（如 `1080P` / `720P` / 最高画质）选流，并在插件未提供 `estimatedBytes` 时基于 `BANDWIDTH × 时长 / 8` 自动补齐体积估算；已提供真实大小、直链 MP4 或已展开 Media M3U8 均保持原有行为不变。

**`FilterCatalog`**
```json
{
  "categories": [
    "推荐",
    { "label": "最新", "defaultOrder": "latest", "channelId": "new", "tagQuery": "" },
    { "label": "热门", "order": "hot_locked", "channelId": "hot" }
  ],
  "tags": ["标签A", { "label": "标签B", "queryValue": "tag-b" }],
  "sortOptions": [
    { "label": "最新发布", "orderValue": "latest" },
    { "label": "最多观看", "orderValue": "views" }
  ],
  "filterGroups": [
    {
      "id": "region",
      "label": "地区",
      "multiSelect": false,
      "options": [{ "label": "华语", "value": "zh" }]
    },
    {
      "id": "genre",
      "label": "题材",
      "controlType": "chips",
      "multiSelect": true,
      "options": [{ "label": "剧情", "value": "drama" }]
    },
    {
      "id": "hd_only",
      "label": "仅看高清",
      "controlType": "toggle",
      "onValue": "1",
      "offValue": ""
    }
  ],
  "supportsTimeRangeFilter": true,
  "supportsVipFilter": false
}
```
`categories` 为空时宿主补一个 `推荐`；`channelId` 非空的分类会出现在远端分类列表中。`filterGroups` 上限 **16** 组、单组 `options` 上限 **120** 项、全目录总选项数上限 **500** 项；每组支持 `controlType`（`"chips"` | `"toggle"`，缺省 `"chips"`）：
- `"chips"` 组保持单选/多选语义；当单组选项数 `> 16` 时，筛选面板默认折叠展示并在展开后提供纯本地关键词搜索；
- `"toggle"` 组渲染为布尔开关，即使 `options` 为空也合法通过；`onValue`（≤ 64 字符）为开启态透传至 `filters[group.id]` 的字符串值（缺省回退 `options[0].value`，仍空回退 `"1"`），`offValue`（≤ 64 字符，默认空串）为空时关闭态直接省略 `filters[group.id]`，非空时关闭态传该值；
`supportsTimeRangeFilter` 缺省 `true`，设为 `false` 时筛选面板隐藏本地时间范围项。宿主首页把选中项映射为 `getVideoLists` 入参：
- `channel` ← 选中分类的 `channelId`；
- `tags` ← 选中标签的 `queryValue`（无则标签文本）与分类 `tagQuery` 去重后以逗号合并（如 `"catTag,selectedTag"`），**严禁再将 `tagQuery`/`selectedTag`/`filters` 拼入 `keyword`**；
- `filters` ← 仅含非空有效组；`multiSelect: false` 与 `controlType: "toggle"` 为 `string`，`multiSelect: true` 为 `string[]`（`toggle` 组关闭且 `offValue` 非空时也会传该 `string`）；
- `entityFilter` ← 详情页点击 `metadataLinks` 芯片进入时传入 `{ kind, value, label? }`；
- `order` 按以下五级优先级解析：
  1. **旧分类强制锁定排序**：选中分类的 `category.order` 非空时直接透传（向后兼容存量插件）；
  2. **插件动态排序**：`sortOptions` 非空且用户在排序弹窗中选中有效项时，原样透传该项的 `sortOptions[].orderValue`（可覆盖 `category.defaultOrder`，宿主不会拼接升降序后缀）；
  3. **分类非锁定默认排序**：选中分类的 `category.defaultOrder` 非空且用户未手动覆盖排序时生效；切回无 `defaultOrder` 分类时自动清除由上一分类带来的默认排序；
  4. **旧插件手动排序兼容**：`sortOptions` 为空且用户手动排序时，回退传 `mr`（发布日期）或 `mv`（观看数）；
  5. **非全时段兜底**：`supportsTimeRangeFilter` 为 `true` 且仅限定时间范围（非全时段）时传 `mr`，否则为 `""`（默认 `'推荐'` 分类且无任何筛选/实体聚合/排序条件发往 `getVideoLists` 时回落 `'mv'`）。

### 5.2 `article` 插件

| 导出 | 必需 | 入参 | 返回 |
| :--- | :---: | :--- | :--- |
| `getCategories()` | ✅ | 无 | `(string \| { id, label })[]`（也接受 `name` 作为 `label`） |
| `getArticles(q)` | ✅ | `{ category, page, liveMode }` | `ArticleItem[]` 或 `{ items: ArticleItem[] }` |
| `getArticleDetail(a)` | ✅ | `{ id, title, summary, sourceUrl, liveMode }` | `ArticleItem`（缺失字段由列表项补齐）；返回非对象时沿用列表项 |

**`ArticleItem`**（所有文本先剥离 `<script>` / `<style>` 与 HTML 标签并反转义常见实体）
```json
{
  "id": "news_123", "title": "标题", "summary": "摘要（缺省取标题，也接受 abstract）",
  "providerName": "来源（缺省 资讯源）", "publishDate": "2026-12-15",
  "readTimeMin": 3, "category": "要闻",
  "imageUrl": "https://img.example.com/1.jpg", "sourceUrl": "https://example.com/news/123",
  "paragraphs": ["第一段", "第二段"], "imageUrls": ["https://img.example.com/2.jpg"],
  "posterSeed": 123
}
```
`readTimeMin` 夹取到 1–60（缺省 3）；`paragraphs` 为空时以 `summary` 填充；列表内重复 `id` 只保留第一条。

## 6. `JsPayloadValve` 出口硬上限速查

### 6.1 条数上限

| 对象 | 上限 |
| :--- | :--- |
| 每页视频 / 推荐列表 | 100 |
| `relatedVideos` / `trendingVideos`（各自） | 50 |
| `playlist.items`（按安全 `id` 去重） | 100 |
| `comments` / `getVideoComments` 单页顶级评论 | 100 |
| 单条评论 `replies`（严格 1 层嵌套） | 20 |
| `namedLines` / `videoLines` / `mp4Lines`（各自） | 12 |
| `qualities` | 8 |
| `tags`（视频与筛选目录；不区分大小写去重） | 30 |
| 筛选分类 / 文章分类 | 24 |
| `filterGroups` / 单组 `options` / 全目录总选项 | 16 / 120 / 500 |
| `metadataLinks` / `galleryUrls`（仅 `https://`） | 60 / 24 |
| `sortOptions` | 12 |
| 每页文章 / 文章段落 / 文章图片 | 100 / 200 / 30 |

### 6.2 文本长度上限（字符，超出截断）

| 字段 | 上限 |
| :--- | :--- |
| `title` | 300 |
| `description`、`vipUnlockMessage`、文章 `summary`、每个 `paragraphs` 项 | 4000 |
| 评论 `content` | 1000 |
| `author`、`company`、`series`、`playlist.title`、`playlist.items[].title` | 128 |
| `getVideoComments` `nextCursor` | 256 |
| `barcode`、`viewsLabel`、`sizeLabel`、`category`、标签、线路 `name`、画质 `label`、筛选项各字段、评论作者、`playlist.items[].label`、文章 `providerName` / `category` | 64 |
| `publishDate`、`duration`、`resolution`、评论 `date`、`playlist.items[].duration` | 32 |

所有文本都会去除 ANSI 转义、控制字符与 Unicode BiDi 覆写字符。

### 6.3 ID、URL 与 Header 消毒

| 对象 | 规则 |
| :--- | :--- |
| `id`（视频 / 画质 / 文章） | 删除 NUL 与全部 `..` → `/ \ : * ? " < > \|` 替换为 `_` → 删除控制字符 → trim → 剥离首尾 `_` → **截断到 64 字符**；空串或 Windows 保留名直接丢弃该条目 |
| URL（封面、线路、画质、文章链接 / 图片） | 仅 `http` / `https`；拒绝空白 / 控制字符（含 `%00-%1f`、`%7f`）、`\`、`//` 开头、`user:pass@`、`localhost` 与内网后缀、内网 / 保留 IP、非常规 IP 写法；不合格的 URL 被丢弃并记 WARN 日志 |
| Header（线路 / `resolveStream` / 估算请求） | 最多 24 个；非法名称或含 CR/LF/NUL、超过 2048 字符的值逐个剔除；hop-by-hop 头（`host`、`content-length`、`connection` 等）静默丢弃 |
| 封面 Header（`defaultCoverHeaders` / `coverHeaders`） | 严格白名单，仅放行 `Referer`、`Origin`、`Accept`、`User-Agent`；`Cookie`、`Authorization`、`Host` 等敏感或非白名单头一律剔除 |
| 下游 M3U8 | 下载器会对 `#EXT-X-KEY` / `#EXT-X-MAP` / `#EXT-X-MEDIA` / `#EXT-X-I-FRAME-STREAM-INF` 的 `URI` 与每个分片执行同样的 URL 校验 |
