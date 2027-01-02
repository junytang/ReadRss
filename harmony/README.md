<div align="center">
  <img src="https://raw.githubusercontent.com/junytang/ReadRss/main/harmony/entry/src/main/resources/base/media/app_icon.png" alt="ReadRss icon" width="120" height="120" />
  <h1>ReadRss for HarmonyOS</h1>
  <p><strong>把 ReadYou 的阅读体验带到 HarmonyOS 7</strong><br />
  基于 ArkTS + ArkUI 的原生 RSS 阅读器：本地优先、多后端同步、可深度定制的阅读体验。</p>

  <p>
    <a href="https://github.com/junytang/ReadRss/blob/main/LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" /></a>
    <a href="https://github.com/junytang/ReadRss/tags"><img alt="Version" src="https://img.shields.io/github/v/tag/junytang/ReadRss?filter=harmonyos-*&label=version&style=flat-square" /></a>
    <img alt="HarmonyOS" src="https://img.shields.io/badge/HarmonyOS-7%20%7C%20API%2026-0A59F7?style=flat-square" />
    <img alt="Tech stack" src="https://img.shields.io/badge/stack-ArkTS%20%2B%20ArkUI-41B883?style=flat-square" />
    <a href="https://github.com/junytang/ReadRss/actions/workflows/build_harmonyos.yml"><img alt="Build HarmonyOS" src="https://github.com/junytang/ReadRss/actions/workflows/build_harmonyos.yml/badge.svg" /></a>
  </p>

  <p>
    <a href="#-项目亮点">项目亮点</a> ·
    <a href="#-功能一览">功能一览</a> ·
    <a href="#-后端支持">后端支持</a> ·
    <a href="#-快速开始">快速开始</a> ·
    <a href="#开发者与维护者文档">开发者文档</a>
  </p>
</div>

> **关于本仓库**：这是 [ReadYou](https://github.com/ReadYouApp/ReadYou) Android RSS 阅读器的 HarmonyOS 原生移植。Android 原工程完整保留、不改动；所有移植代码在 [`harmony/`](https://github.com/junytang/ReadRss/tree/main/harmony)，可单独用 DevEco Studio 打开。仓库根目录的 `README.md` 指向本文件，即 GitHub 首页。原项目多语言介绍见 [README-zh-CN.md](https://github.com/junytang/ReadRss/blob/main/README-zh-CN.md) 等。

## ✨ 项目亮点

- **原生移植**：ArkTS + ArkUI 重写界面与数据层，不是套壳；行为尽量与 Android 版一致。
- **多后端**：本地 RSS、Fever、Google Reader / FreshRSS、Inoreader（OAuth 2.0）、Miniflux（原生 REST）；凭据与 OAuth 刷新令牌交由系统 Asset Store Kit 加密保存（旧版 DES 数据首次读取时自动迁移），多账号数据隔离。
- **本地优先**：RDB 持久化订阅、分组、文章与已读状态；同步期间列表逐批刷新、未读徽标/计数实时更新，标记已读/星标即时生效。
- **为长文阅读打磨**：全文抓取、上下篇连续阅读（手势翻页）、图片全屏、字体与排版细项、深色模式与 16 种主题配色。
- **可验证**：命令行可编译 HAP，`./run_tests.sh` 覆盖解析、状态机、同步、数据库与列表通知纪律，另有 CI 自动构建与发版。

## 📰 功能一览

| 分类 | 已实现能力 |
|---|---|
| 账号与同步 | 四种后端多账号管理与切换；ID 流对账、批量正文抓取（大批自适应折半/缩页）、标记状态双向同步；token 持久化（30 天）与 401 自动重登；离线已读状态批处理与重试；同步期列表逐批刷新、未读徽标/计数实时更新。 |
| 订阅与文章 | 多源与分组浏览、未读/星标筛选、搜索、排序切换、LazyForEach 长列表、keyset 分页、下拉同步、按上/下标记已读、左右滑动作可配、源图标/缩略图/摘要显示开关。 |
| 订阅/分组管理 | 添加订阅（名称/地址/分组，四协议均支持，Fever 本地回退）、编辑订阅（重命名/移动分组/取消订阅）、新建分组、侧滑抽屉并排展示、二次确认删除。 |
| 阅读体验 | WebView 全文渲染与内联样式、AVIF 图片代理（默认关闭，可在设置中开启）、上/下篇手势翻页（顶/底拉且需越过阈值）、图片全屏缩放与保存、系统分享、点击标题栏回顶。 |
| 个性化 | 系统字体与外部 TTF 导入、字号缩放、深色模式、**16 种预设主题配色**（横向滚动选择、全应用实时生效），列表/阅读器/系统三处样式设置（字号、行距、字间距、对齐、粗体、图片圆角等），设置页实时预览。 |
| 数据安全 | 凭据/Token 存入系统 Asset Store Kit（设备绑定加密，旧 DES 数据自动迁移）；远端服务器强制 HTTPS（仅本机调试允许 HTTP）；按账号作用域的数据隔离与清除。 |
| 多语言 | 界面/通知/错误文案全部收拢到 `resources/base/element/string.json`（英文兜底）与 `resources/zh_CN/element/string.json`（中文），经 `common/I18n.ets` 的 `t(key, …)` 解析并支持格式化参数；后台同步进程独立初始化资源管理器。 |

> 仍在推进的 OPML 与通知见 [功能差距与路线图](#功能差距与路线图按优先级)。

## 🔌 后端支持

| 后端 | 支持情况 | 说明 |
|---|---|---|
| 本地源（Local） | ✅ | 直接抓取 RSS / Atom，自研轻量 XML 解析器，无需服务端；可添加订阅。 |
| Fever | ✅ | 分组/订阅/图标、分页文章、未读与收藏状态对账、标记读写；协议无订阅端点，添加订阅走本地抓取回退（不随后续同步更新）。首装只导入未读+星标。 |
| Google Reader / FreshRSS | ✅ | ClientLogin + Token、订阅与标签、ID 流对账、批量正文抓取（大批自适应折半）、标记读写；已读 ID 只用于对账。 |
| Inoreader | ✅ | 复用 GReader 协议栈，鉴权改为 OAuth 2.0（用户自备 Inoreader 开发者应用 Client ID/Secret，应用内 WebView 授权或浏览器授权后粘贴回调地址）；Bearer 访问令牌按实际有效期缓存、Refresh Token 存凭据保险库并支持轮换；无需写操作 T 令牌。需 Inoreader Pro/Team 套餐（每 API 分区每天 100 次请求）。 |
| Miniflux | ✅ | 原生 REST（API Token / Basic Auth）、分类订阅、图标、分页文章（页失败自适应缩页）、状态对账与订阅管理；增量走不过滤游标。 |
| 其他服务 | ➖ | Feedly 暂不提供入口。 |

各协议的速度/正确性取舍与首装 vs 增量的差异，见 [`memory.md`](https://github.com/junytang/ReadRss/blob/main/memory.md)；接手手册见 [`handoff.md`](https://github.com/junytang/ReadRss/blob/main/handoff.md)。

## 🚀 快速开始

1. 安装 **DevEco Studio 6.0+** 与 **HarmonyOS SDK API 26**。
2. 用 DevEco 打开仓库中的 `harmony/` 目录并等待同步（无第三方 ohpm 依赖，仅系统 Kit）。
3. 在 `File > Project Structure > Signing Configs` 配置调试签名，连接真机或 API 26 模拟器。
4. 选择 `entry` 模块 → `default` target → 运行；首次启动会引导创建账号。

命令行编译（**unsigned 包无法直接安装到真机**，真机部署请先配签名）：

```bash
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
  --mode module -p product=default -p buildMode=release assembleHap \
  --analyze=normal --parallel --incremental --daemon
```

运行全部自动化测试：

```bash
./run_tests.sh
```

---

## 开发者与维护者文档

### 环境要求

- DevEco Studio **6.0.0+** / SDK **API 26**；`build-profile.json5` 中 `compatibleSdkVersion` / `targetSdkVersion = "26.0.0"`，`oh-package.json5` 中 `modelVersion = "7.0.0"`。
- HarmonyOS 7 真机或 API 26 模拟器；无第三方 ohpm 依赖。
- 本地能编译但不能安装 HAP，运行时以真机日志为准。接手手册（环境/架构/文件索引）见 [`handoff.md`](https://github.com/junytang/ReadRss/blob/main/handoff.md)，关键约束见 [`AGENTS.md`](https://github.com/junytang/ReadRss/blob/main/AGENTS.md)，深入技术细节见 [`memory.md`](https://github.com/junytang/ReadRss/blob/main/memory.md)。

### 工程结构

```
harmony/
├── AppScope/                       # bundleName、图标、名称、版本
├── entry/src/main/
│   ├── module.json5                # ability、INTERNET 权限
│   ├── resources/                  # 字符串（base 英文 / zh_CN 中文）、颜色、图标
│   └── ets/
│       ├── entryability/           # EntryAbility：DB/偏好/缓存初始化
│       ├── common/ account/        # 常量路由、I18n、账号与凭据保险库（Asset Store Kit）、日志/图标/字体
│       ├── model/                  # 模型 + 纯函数助手（账号映射、显示规范化等）
│       ├── data/                   # Database（RDB + SQL）、SettingsStore
│       ├── rss/                    # 解析器、Repository、四种同步服务与 API
│       ├── components/             # 列表、阅读、订阅抽屉、设置与账号页
│       └── pages/Index.ets         # Navigation 路由与首装引导
├── build-profile.json5 / oh-package.json5 / hvigorfile.ts
```

### 与 Android 版架构对照

| Android | HarmonyOS |
|---|---|
| `@HiltAndroidApp` + Hilt | 模块级单例（`database` / `settingsStore` / `rssRepository` / `accountRepository`） |
| `RssService.get(type)` | `SyncServiceFactory.syncServiceFor(account)`（Local / Fever / GReader / Inoreader / Miniflux） |
| `AccountType` + DESUtils | `AccountType` 枚举 + `CredentialVault`（Asset Store Kit）+ 旧 `CredentialCodec`（仅迁移解码） |
| `MainActivity` | `EntryAbility`（Stage 模型） |
| Compose Navigation 3 | ArkUI `Navigation` + `NavPathStack` |
| ViewModel + Paging 3 | 页面内 `@State` + Repository；`ArticlePaging` 游标分页（keyset） |
| Room + DAO | RDB + 显式 SQL（12 个索引覆盖列表/徽标查询） |
| DataStore Preferences | `@ohos.data.preferences`（28 项设置写入即发布 AppStorage） |
| WebView + JS/CSS | `@ohos.web.webview` + `loadData` + 内联 CSS + JS Bridge |
| WorkManager 定期同步 | 启动时同步（按设置）+ 下拉刷新；无后台定时 |
| DiffMapHolder | `ReadStatusStore` + `StatusDiffs` + `PendingStatusRegistry` |

### 载入 / 同步逻辑（速览）

- tick：`syncFirstBatchTick`（首批，仅一次）、`syncRowsTick`（每提交必发、无时间节流，驱动列表逐批刷新与计数）、`feedDataTick`（每批，节流 800ms，驱动抽屉徽标）、`syncFinishedTick`（`RssRepository.doSync()` 的 `finally` 统一发，成功失败都有）。
- `ArticleListView`：首批 tick 停转圈并带锚点重载；`syncRowsTick` 每批 `reloadSyncList()`（保留阅读锚点、同步期也 expand，列表逐批增长）；`feedDataTick` 只刷抽屉徽标；结束 tick 最终 reload。同步期间外部 `load`/`loadMore` 被忽略，避免读到中间状态。
- 列表用 `LazyForEach`（`ArticleDataSource`）：追加走 `notifyAppended`、乐观标记走 `notifyKeysChanged`、全量替换才 `onDataReloaded`，避免滚动闪烁；key 含读/星状态。
- 分页用 `(published_at, id)` keyset 游标 + `loadSeq` / `pageLoadSeq` / `orderKey` 三重护栏。

### 功能差距与路线图（按优先级）

> P0 = 基本可用/半成品；P1 = 行为对齐；P2 = 体验增强；P3 = 平台外围。已完成项见上文「功能一览」。

**P0 — 优先补齐**
- [ ] OPML 导入 / 导出（导出可选是否含附加配置）；落实能力矩阵：Local 全功能 / GReader 可管理不可导 OPML / Fever 只读。
- [ ] 通知：申请权限、建渠道、点击直达文章，补 Local 同步通知；去重状态需持久化（现为内存 Map）。

**P2 — 剩余**
- [ ] 自适应双栏（列表 + 详情）+ 分栏拖拽手柄 + 三态导航按钮。

**有意裁剪**
- Feedly 实际协议（Android 同样禁用入口）；Inoreader 已通过 GReader 兼容层 + OAuth 2.0 接入。
- GReader / Fever 首装只导入未读+星标，不抓已读正文（性能取舍）；Miniflux 增量仍抓不过滤游标以保跨客户端正文。
- WebView 图片点击/保存回调与 JS Bridge：改用图片代理与系统分享替代。

### 自动化测试

- 统一入口 `./run_tests.sh`：Hypium 单测（`harmony/entry/src/test/`，28 个文件、331 项）+ 全文提取 fixture（`testcases/verify.py`）+ 列表通知纪律守卫（`testcases/list_notifications.py`，源码扫描防止 LazyForEach 滚动闪烁回归）。
- 新增单测必须同时在 `harmony/entry/src/test/List.test.ets` 注册。
- CI：推送 `harmonyos-*` tag 触发 macOS runner，跑单测+fixture、构建 unsigned HAP，并用上一个 tag 到当前 tag 的提交生成 Release notes。

### 许可

与 Android 原项目一致：GPL-3.0。详见 [LICENSE](https://github.com/junytang/ReadRss/blob/main/LICENSE)。
