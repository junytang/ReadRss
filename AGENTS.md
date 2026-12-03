# AGENTS.md — ReadYou HarmonyOS 移植接手指南

本文件只保留**接手必需**的硬性约束与不变量。功能展示见 `README.md`（GitHub 首页）；架构、协议对照、回归历史、测试与 CI 细节见 `memory.md`。

## 1. 范围

- Android 原工程（`app/`、`gradle/` 等）**保持原样，禁止改动**；所有移植代码在 `harmony/`，可独立用 DevEco Studio 打开。
- 分支 `main`；提交历史与工作树以 `git log` / `git status` 为准。

## 2. 用户硬性要求（不要自由发挥）

1. **行为对齐 Android**：有疑问查 `app/` 对应实现，不凭直觉设计。
2. **优先系统组件**（`bindMenu`、`HdsTabs`、`Refresh` 等），除非明确要求自定义。
3. **标记已读/星标乐观更新**：UI 立即响应，服务端只用于纠正状态。
4. 同步期间**未读徽标/计数实时刷新**，不等整个 sync 完成。
5. 真机行为以用户提供日志为准；本地可编译但不能安装/运行 HAP。
6. 新增文字统一 `fs(15)`（随系统字号缩放）并走字体：标题 `fs(19)`、正文 `fs(15)`、描述 `fs(13)`、分组抬头 `fs(14)`，全部 `fontFamily(this.appFont())`。

## 3. 不可破坏的核心不变量

- 同步结束 tick 只由 `RssRepository.doSync()` 的 `finally` 发出（`syncAll()` 单飞行）；服务只发首批就绪 `syncFirstBatchTick` / `feedDataTick`。
- `doSync()` 先 `await readStatusStore.flush()` 再对账；`pendingStatusRegistry` 中的 id 不能被服务端的旧状态覆盖。
- DB 已提交但服务端失败的标记放 `remoteReads`/`remoteStars`，**不能回写 `diffs`**，否则计数被重复扣成 0。
- 所有喂给 `@Watch` 的 tick 用**单调计数**（`readStatusTick`、`readStatusFlushedTick`、`drawerBannerTick`），不要用 `Date.now()`。
- ID 流被截断时**跳过该方向对账**；GReader 的 `ot` 已读流只用于取正文，不做状态权威。正文只抓未读+星标（`selectContentFetchIds`）。
- Miniflux 只有**已入库**的条目可推进高水位游标；探测/首屏窗口不推进。增量正文流必须不过滤状态。
- Fever 首装限制（未读/星标、`FEVER_FRESH_MAX_PAGES=30`）仅首装生效，ID 接口不可用时回退全量导入。
- 文章列表 `ForEach` key 必须含 `isRead`/`isStarred`（`articleRowKey`）——本版 ArkUI 对 key 未变化的复用节点不刷新 `@Prop`，id-only key 会让乐观标记失效。
- `dbId()` 的分隔符是 **`$`**；按账号清理前缀必须 `${accountId}$`（`clearAccount` 历史上误用 `|`）。
- 上/下篇按**可见列表快照**计算（`ReadingParam.listIds` + `neighborIdsFromList`），不要退回 DB 全表邻居查询（会让 2 篇未读一路翻到隐藏的已读）。
- 账号切换时选择按稳定身份映射（feed URL / group name，`remapSelectionToAccount`），找不到回「全部」。

## 4. 环境与验证

- 本地 DevEco：`/Applications/DevEco-Studio.app`，SDK API 26（`26.0.1.120`）。命令行构建（在 `harmony/` 下）：
  ```
  /Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
    /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
    --mode module -p product=default -p buildMode=release assembleHap \
    --analyze=normal --parallel --incremental --daemon
  ```
  产物 `harmony/entry/build/default/outputs/default/ReadRss-unsigned.hap`（unsigned，`signingConfigs` 为空，装真机需配签名）。`--incremental` 会吃缓存，全量重编去掉它。
- 构建会通过 `hvigorfile.ts` 自动递增 `AppScope/app.json5` 的 `versionCode` —— **不要回退该文件**。
- 全部测试：`./run_tests.sh`（Hypium 单测 + `testcases/verify.py` 全文 fixture + `testcases/list_notifications.py` 列表通知纪律守卫——源码扫描断言 `onReadStatusChanged`→`notifyKeysChanged`、`fetchAppend`→`notifyAppended`、`onDataReloaded` 只出自 `replace()`，防止 LazyForEach 滚动闪烁回归；改这些方法时若守卫报错，先想清楚是不是又要引入全量重载，不要为了过测试删守卫）。新增单测文件必须同时在 `harmony/entry/src/test/List.test.ets` 加 import 和调用；根 `.gitignore` 的 `/test/` 已锚定，勿改回未锚定的 `test/`。

## 5. 关键文件索引

| 文件 | 职责 |
|---|---|
| `harmony/entry/src/main/ets/components/ArticleListView.ets` | 列表：load/loadMore/sync、全部 watcher、分页护栏、乐观标记、滚动标记、抽屉 |
| `harmony/entry/src/main/ets/components/ReadingView.ets` | WebView 阅读页：全文渲染、上下篇手势、图片查看、更多菜单 |
| `harmony/entry/src/main/ets/components/FeedListView.ets` | 受控订阅抽屉：徽标、筛选、选中态 |
| `harmony/entry/src/main/ets/data/Database.ets` | RDB schema/索引/SQL；`listArticles` 在 564 行 |
| `harmony/entry/src/main/ets/rss/RssRepository.ets` | 门面：`syncAll()` 252 行、`doSync()` 264 行 |
| `harmony/entry/src/main/ets/rss/GoogleReaderSyncService.ets` | GReader/FreshRSS 同步（ID 流、状态对账、批量正文） |
| `harmony/entry/src/main/ets/rss/MinifluxSyncService.ets` | Miniflux 原生 REST 同步（游标、状态 ID、图标） |
| `harmony/entry/src/main/ets/rss/FeverSyncService.ets` / `LocalSyncService.ets` | Fever / 本地 RSS 同步 |
| `harmony/entry/src/main/ets/rss/ReadStatusStore.ets` / `StatusDiffs.ets` / `PendingStatusRegistry.ets` | 乐观状态、批量提交、重试、计数 delta |
| `harmony/entry/src/main/ets/rss/SyncProgress.ets` / `SyncRuntime.ets` | tick 定义与节流、并发与首批窗口 |
| `harmony/entry/src/main/ets/common/ArticleImageConverter.ets` | AVIF 代理 + 虚拟 URL 拦截 |
| `harmony/entry/src/main/ets/model/` | 纯函数助手：账号映射、feed 显示规范化、行 key、时间解析、远程状态 |
| `harmony/entry/src/main/ets/entryability/EntryAbility.ets` | 初始化 DB/偏好/缓存、发布 AppStorage tick 与安全区 |

## 6. 文档导航

- `README.md` → 符号链接到 `harmony/README.md`，GitHub 首页展示。
- `memory.md` → 深入技术记忆：协议对照、不变量详解、回归历史、测试/CI 细节。
