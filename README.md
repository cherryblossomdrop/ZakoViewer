# ZakoViewer

跨平台通用媒体播放器与资讯阅读器，基于 Flutter 构建，覆盖 **Android（arm64-v8a）** 与 **Windows（x86_64 绿色便携版）**。

核心架构是「**通用空壳宿主 + 零信任 QuickJS-NG 插件生态**」：主程序不内置任何第三方视频数据源，开箱仅自带可手动删除的资讯插件 `assets/plugins/msn_news.js`；视频等内容来源全部由用户自行导入的外部 JS 插件提供，宿主只负责界面、播放、下载与本地资料库。

当前版本 **4.0.0+211**，插件契约 **v4.0.0-sdk.2**（`apiVersion: 2`，硬切不兼容 v1）。

## 功能概览

- **插件宿主**：外部插件导入默认锁定，「关于」页版本号连击解锁；支持本地文件、剪贴板与 HTTPS 链接三种导入。安装前静态审计、权限审查与哈希校验；运行期在独立 Isolate + QuickJS-NG 沙箱中隔离执行，带内存/超时/KV 配额、SSRF 防护、出口净荷校验与熔断隔离。插件契约见 [`docs/PLUGIN_SDK.md`](docs/PLUGIN_SDK.md)。
- **内容浏览**：插件驱动的首页板块（轮播、横向栏、网格）、分类与筛选、搜索、实体聚合、详情页受控板块（指标、简介、标签、合集、关联推荐、评论）。
- **播放**：默认 libmpv 内核，Android 可选 Media3 ExoPlayer 系统内核；内嵌/全屏无缝移交、多画质与线路切换、起播续播、本地 Range 流代理、HLS 主清单自动展开。
- **下载**：HLS 与多节点并发分片下载、断点续传、标题命名、扫描修复与旧文件改名、后台保活。
- **资料库**：收藏夹、稍后再看、观看历史、离线下载，Drift（SQLite）持久化，ZIP 备份还原兼容历史格式。
- **内容分级**：插件声明内容分级，宿主提供 SFW-only 模式与封面模糊开关，分级判定与文案由插件供给，宿主保持中性。
- **界面**：Material 3 / Fluent Mica / Fluent Acrylic 三态材质 × 明暗模式正交热切换，自适应导航与密度，Windows 11 原生材质与无边框标题栏。
- **便携**：Windows 版全部运行时数据收口于可执行文件同级的 `./data/`，不写注册表与系统目录，删目录即卸载。

## 目录结构

```text
lib/
  core/       主题、网络、下载、流代理、日志、插件沙箱、播放器、平台抽象
  data/       数据库、仓储、数据源插件宿主、备份还原
  features/   home / news / detail / player / favorites / downloads /
              history / watchlater / settings
  shared/     跨模块原子组件与统一菜单/弹窗基座
assets/plugins/   内置可删除的资讯插件
docs/PLUGIN_SDK.md  插件契约权威文档
test/         单元、UI 回归与沙箱集成测试
scripts/      架构门禁、索引校验与双端打包脚本
android/ windows/  双端原生宿主
```

## 构建与验证

```powershell
# 架构门禁（模块封口、循环依赖、禁词、行数）
dart scripts/check_imports.dart --check-loc --progress
flutter analyze
flutter test
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/index_delta.ps1 -Verify

# 双端 Release 构建，产物统一输出至 dist/
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/build_all.ps1
```

产物：`dist/ZakoViewer-<version>-arm64-v8a-release.apk` 与 `dist/ZakoViewer-<version>-windows-x86_64-release-portable.zip`，附 `dist/SHA256SUMS.txt`。

## 说明

本仓库只包含宿主程序本身。任何具体内容来源都不属于本仓库，其插件由用户在应用外自行获取与导入，相关责任与合规由插件提供方与使用者承担。
