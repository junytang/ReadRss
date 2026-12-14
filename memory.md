# memory.md — ReadYou HarmonyOS 移植：深入技术记忆

面向需要查细节的 AI / 开发者。交接先读 `handoff.md`（范围、环境、架构上下文、文件地图、检查清单），AI 工具改动前另读 `AGENTS.md`（必须遵守的工作约束、不变量与验证纪律）；功能展示见 `README.md`。本文件只记录**仍影响架构决策的技术细节**——数据层、协议对照、同步机制、测试/CI；权威约束清单在 `AGENTS.md`。

---

## 1. 数据层（Database.ets）

- 启动快路径：`schema_meta(key,value)` 记录 `SCHEMA_VERSION`（`Database.ets`）。冷启动先建/读该表，版本一致则跳过全部 `CREATE/ALTER` DDL（原先每次启动 ~20 条串行 DDL 卡在 `loadContent` 前）；改 schema 必须 +1 并保持 DDL 幂等，崩溃导致的缺版本会在下次启动重放。
- 表：`account`（主键 `id`，含 `update_at`/`last_article_id`/6 个同步偏好列）、`feed_group`/`feed`（`account_id`、`group_id`、`icon_url`）、`article`（`account_id`、`feed_id`、`published_at`、`is_read`/`is_starred`、`content`/`full_content`）。升级用 `tryExecute` 吞掉重复列错误。
- 索引围绕 `account_id + published_at/id`（全量与 keyset 分页）、read/star 状态、feed/group、状态聚合。
- `listArticles` 的 keyset SQL：`WHERE account_id = ?` + 可选 `feed_id`；unread 为 `(is_read = 0 OR id IN pending.unreadIds) AND id NOT IN pending.readIds`，starred 同理；group 用 `feed_id IN (SELECT id FROM feed WHERE group_id = ?)`；search 的前置 LIKE 不走索引；游标 `(published_at > ? OR (= AND id > ?))`（ASC，DESC 反向）+ `ORDER BY published_at, id LIMIT ?`。`lightweight = true` 省略正文，按需取。
- 批量写入：远端 `INSERT OR REPLACE`，本地 `INSERT OR IGNORE` + 预查询过滤，70 行/批（980 绑定变量 < SQLite 999）；`setStates` 500 id/批、单事务；`withTransaction` 用 `txChain` 串行化，失败回滚且链不中断。
- **非账号作用域**（调用注意）：`getFeedById`、`deleteFeedById`、`getArticle`/`getArticleMeta`、`updateArticleContent`/`updateArticleFullContent`、`setArticleRead`/`setArticleStarred`、`setStates`、`countStarredInFeed`、`deleteFeedPreservingStarred`、`fillMissingFeedTitles`。

---

## 2. 模型与纯函数

`model/Models.ets`：`Feed`/`Article`/`FeedGroup`/`ArticleNeighbors`/`AppSettings` + `defaultSettings()` + `filterFeedsByDrawer()`；关键默认值 `markReadOnOpen=true`、`markReadOnScroll=false`、`syncOnLaunch=false`、`keepArticleDays=30`、`fetchBatchSize=100`。

可单测、无平台依赖的纯函数：
- `model/AccountSelection.ets` —— `remapSelectionToAccount()`（feed 按规范化 URL→标题→路径后缀匹配，group 按名称，找不到回「全部」）、`normalizeIdentity()`（全角→半角/去空白/小写/去尾斜杠）、`neighborIdsFromList()`（可见列表 index±1，对齐 Android `itemSnapshotList`）。
- `model/FeedDisplay.ets` —— `normalizeFeedText()`：只把 URL 形态的全角分隔符转半角，中文标题保留标点。
- `model/RowIdentity.ets` —— `articleRowKey = ${id}-${isRead}-${isStarred}`（ArkUI 对 key 不变的复用节点不刷新 `@Prop`）。
- `model/MarkDirection.ets` —— `selectMarkDirectionIds()`：「以上/以下」按可见列表 index 选择，不用时间戳（同时间戳平局会漏行）。
- `rss/EntryPublishedTime.ets` —— 数字 <1e11 当秒 ×1000；仅 >24h 的未来值截断（设备时钟偏差容错）。
- `rss/RemoteStateResolver.ets` —— `resolveRemoteItemState()`（权威 ID 流优先，截断才回退 categories）、`selectContentFetchIds()`（只取未读+星标）、`reconcileRemoteStates()`（跳过 pending）。
- `rss/FeverFirstSync.ets` —— `FEVER_FRESH_MAX_PAGES=30`（50 条/页 = 1500）。
- `rss/ArticlePaging.ets` —— 分页状态机：双 seq + orderKey、`mergeAppend` 按 id 去重、`updateHasMore`、`nextExpandTarget`。

---

## 3. 同步子系统

### 门面与 tick

- `RssRepository.syncAll()` 单飞行（复用同一 Promise）；`doSync()`：`activeAccount()` → `await readStatusStore.flush()` → `service.sync()` → finally `notifySyncFinal()`（唯一结束信号）。`listArticles` 传 `pendingFilterIds()` 让刚星标/标未读的文章先出现在筛选页；标记方法返回服务端确认 id；`markAllRead(Before)` 优先服务端批量端点。
- `SyncProgress`：`NOTIFY_INTERVAL_MS=800`；首批必发 `syncFirstBatchTick`，`syncRowsTick` 每次提交必发、无节流（驱动列表/计数），`feedDataTick` 节流 800ms 只刷徽标；`notifySyncFinal()` 一次性发结束 tick；`UiReadySignal` 只发首批不发结束 tick。
- `SyncRuntime`：`SYNC_CONCURRENCY=3`、`UI_WINDOW_SIZE=20`、`forEachLimited()` 先同步领任务再 await，可选入池 stagger 错开同构批次。

### 四种同步服务对照

| | GReader / FreshRSS | Miniflux（原生 REST） | Fever | Local |
|---|---|---|---|---|
| 首次窗口 | 1 个未读 ID 页 + 1 次 contents（仅首装） | `firstScreenParams()`：未读 / 增量不过滤游标，**按 published_at 排序**（首装+增量都走） | `items_since('')` 取前 20（仅首装） | 无专门首屏，直接按源并发抓 |
| ID/状态流 | 未读+星标完整流（`STATE_ID_PAGES=20`）；`ot` 已读流 `READ_ID_PAGES=3` **只取正文** | `/entries/ids` 10000/页；增量状态 ID 延后取 | `unread_item_ids`/`saved_item_ids` CSV；`stateSignatures` 跳过无变化重写 | 无 |
| 正文抓取 | 只抓未读+星标（`selectContentFetchIds`），批次 `fetchBatchSize=100` | 首装未读+星标流（300/页，上限 9000）；增量**不过滤游标**（防跨客户端已读正文丢失） | `items_since` 50/页；首装只留未读/星标，30 页上限；ID 不可用回退全量 | `insertArticles(..., true)` 忽略已存在，不重置读/星 |
| 对账 | 单次 `listArticleStates` 扫描 + `reconcileRemoteStates`，pending 跳过；截断则跳过该方向 | 插入后对账，`stateIdsAvailable=false` 时不碰状态；404 回退 full streams | 插入后对账；`unread === undefined` 视为未读；新文章强制重写一次 | 无 |
| 游标 | `updateAccountSyncState(id, now, lastArticleId)`，只更新同步字段 | **只有已入库条目**推进 `maxEntryId`；探测/首屏不推进 | `dbId(account.id, lastSeenId)` | 无 |
| 写标记 | 500 id/批 `editTag`，只返回确认 id | 500/批 `updateEntries`；仅 400+'starred' 才用 `toggleBookmark` 回退 | 每 id 一次 POST（并发 3），只返回确认 id | 本地 DB，全部确认 |
| token/鉴权 | `GReaderTokenStore` 30 天，401 清 token 重登；`withRetry` 2 次 | Basic（有密码）/ Token（无密码） | md5(user:password) | 无 |

**关键取舍**：GReader/Fever 首装限制只针对首装；Miniflux 首装限制是首装，但增量仍抓全部新条目（正确性优先，速度慢的原因）；GR「不抓已读正文」每次同步都生效。客户端自选批次大小的正文 API 失败要折半重试（`fetchItemsContentsResilient` / `nextShrunkPageLimit`），不整批丢弃。

### 乐观状态

- `diffs`（本地未提交，唯一驱动计数与行）、`remoteReads`/`remoteStars`（DB 已提交但服务端失败，分开防重复扣）；`DEBOUNCE_MS=5000`、`MAX_ATTEMPTS=5`、退避 5s→60s；缓存 `read_status_diffs.txt` 只持久化 diffs。
- `markRead`/`markStarred` 加入 `pendingStatusRegistry` 并 bump `readStatusTick`（单调），flush 后 bump `readStatusFlushedTick`；`flush()` 若正在 flush 则 await 同一 task（防对账读到旧视图）。
- `clearAccount(accountId)` 用 `${accountId}$` 前缀（`dbId` 分隔符 `$`）。

---

## 4. UI 关键机制

- `ArticleListView`：`load()` 受 `disposed`/`isSyncing` 与 `paging`（`beginLoad`/双 seq/`orderKey`）护栏；`onSyncFirstBatch` 停转圈、`onSyncRows` 逐批带锚点 reload、`feedDataTick` 只刷徽标、`onSyncFinished` 最终 reload；同步 reload 与上下文切换竞争时放弃本次 tick。滚动标记只在 unread + Idle + `start>lastMarkedIndex`，跳变 >30 行重锚不批量标已读。
- `LazyForEach`/`ArticleDataSource`：追加用 `notifyAppended`、行级状态变用 `notifyKeysChanged`（key 镜像 diff），`onDataReloaded` 只出自 `replace()`（滚动热路径禁用，否则闪烁）；显式 `cachedCount(4)`。
- 上/下篇传 `ReadingParam.listIds` 快照 + `neighborIdsFromList`，不查 DB 全表邻居。
- `ReadingView`：WebView 经 `ReaderBridgeHandler`（类，接口字面量 ArkTS 不接受）；`onInterceptRequest` 拦截 AVIF 虚拟 URL 与自定义字体 URL；`loadData` 带 `baseUrl=article.link` 提供 Referer；翻页等 `onPageReady`（1300ms 兜底）。
- ArkUI 平台坑：key 不变时复用节点不刷新 `@Prop`；快照 List 留树（`Visibility.None`）避免 translate 绑定混淆；纯视觉覆盖层必须显式 `.hitTestBehavior(HitTestMode.None)`；`Image.syncLoad(true)` 禁用于网络 URL（APP_INPUT_BLOCK）；自定义组件需显式 100%×100%。

---

## 5. 设置与主题

`SettingsStore.ets`：从 `preferences`（`readyou_settings`）逐项读取，`publishAppearance()` 发布除 `customFontPath` 外全部键；滑块 setter 即时更新 + 200ms 延迟落盘；列表行为 setter bump `listSettingsTick`。设置页覆盖列表样式（实时预览）、阅读样式（改 CSS 变量而非重载 HTML，避免白闪）、系统样式（字号缩放 0.8–1.4）、字体选择。

主题：`common/ThemePalette.ets` 定义 16 套预设（各含 dark）与 `themePrimary`/`themeSelectedBg`/`themeStar`/`themeLink`；调色板按**强调色色相升序**排列（暖灰→绯红→咖啡→橙黄→米黄→橄榄→淡绿→薄荷→松石→冰青→钢青→蓝→靛蓝→藕紫→品红→樱粉），蓝色为默认（索引 11），橙黄与蓝色为保留配色；`themeIndex` 写 Preferences + AppStorage，组件用 `@StorageProp('themeIndex')` 即时重绘（无需 tick），`WebViewStyle`/`HtmlBuilder` 以末尾可选参数透传。导航栏圆按钮底色中性、仅图标用高亮色；Toggle/图片查看器/系统菜单刻意不主题化。**`themeIndex` 按下标持久化，重排会漂移用户已选主题。**

---

## 6. 测试与 CI

- 31 个 `.test.ets`（约 289 项 `it`），`List.test.ets` 是聚合器：新增测试文件必须同时加 import 与调用；根 `.gitignore` 的 `/test/` 必须锚定。
- `./run_tests.sh`：ArkTS 单测 → 全文 fixture → `list_notifications.py` 源码守卫，输出 `RESULT: ALL PASSED`。MockKit 坑：`ArgumentMatchers.any()` 返回 undefined，用精确值；`mock.clear(obj)` 不用 `mock.clearAll()`；改被 mock 方法签名先全局搜测试中的 stub。
- 完整验证入口：`.opencode/skills/harmony-verify/scripts/verify.sh`（测试 + 全量 release 构建），规则见 `AGENTS.md` §3、命令见 `handoff.md` §3。
- CI：tag `harmonyos-*` 推送触发，`macos-latest`、`setup-ohos@v2`（26.0.0.821）、`fetch-depth: 0`；测试 → build → upload artifact → release notes（`git describe`/`git log --no-merges`）。
