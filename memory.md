# memory.md — ReadYou HarmonyOS 移植：深入技术记忆

面向后续接手的 AI / 开发者。硬约束在 `AGENTS.md`，展示在 `README.md`。本文件记录**架构事实、协议对照、不可破坏的不变量、 regression 历史、测试与 CI**。基于 2026-11-30 对 `harmony/` 全量代码（66 个 `.ets`、27 个单测文件）的逐文件梳理。

---

## 1. 工程与构建配置

| 文件 | 当前值 / 作用 |
|---|---|
| `harmony/build-profile.json5` | `signingConfigs: []`（unsigned）；product `default`：`compatibleSdkVersion`/`targetSdkVersion = "26.0.0"`，`runtimeOS = "HarmonyOS"`；buildMode `debug`/`release`。 |
| `harmony/oh-package.json5` | `modelVersion = "7.0.0"`，`name = readyou-harmony`，无 ohpm 依赖（只用系统 Kit）。 |
| `harmony/AppScope/app.json5` | `bundleName = me.ash.reader.harmony`，`versionCode` 每次构建自动 +1，`versionName = 1.3.6`。 |
| `harmony/entry/src/main/module.json5` | entry 模块，`deviceTypes = phone/tablet/2in1`；仅 `ohos.permission.INTERNET`（**无通知权限声明**）；ability `EntryAbility`。 |
| `harmony/entry/build-profile.json5` | `apiType = stageMode`，release 混淆开启，`artifactName = ReadRss`。 |
| `harmony/hvigorfile.ts` | 每次 hvigor 构建都执行 `bumpBuildNumber()`：改 `app.json5` 的 `versionCode` +1（失败静默）。**不要回退版本改动**。 |
| `harmony/entry/hvigorfile.ts` | 纯 `hapTasks`，无副作用。 |

产物路径：`harmony/entry/build/default/outputs/default/ReadRss-unsigned.hap`（CI 同名）。真机安装需在 DevEco 配签名。

---

## 2. 启动初始化（EntryAbility）

`onWindowStageCreate()` 用 `Promise.all([windowReady, uiReady])`  gate `loadContent('pages/Index')`：

- **windowReady**：`applySafeArea`（`densityDPI/160`，fallback 28/16/800）→ 全屏透明系统栏 → 注册 `avoidAreaChange`。发布 `topInset`、`bottomInset`、`windowHeightVp`（同时写入 `WindowInsets` 静态值）。
- **uiReady**：`database.init` → `settingsStore.init` → `readStatusStore.init`（待提交 diff 在首屏查询前恢复）→ `setColorMode`（在 loadContent 前，避免字体抖动）→ `accountRepository.ensureDefault()` → 发布 `darkMode`、`activeAccountId`、`firstRunTick`、`currentFilter = unread`。
- **finishDeferredInit**（loadContent 之后）：`gReaderTokenStore.init` → 创建 10 个 tick 键（全 `setOrCreate(n,0)`）→ 异步 `cleanExpiredArticles(keepArticleDays)` → **仅当 `!isFirstRun() && syncOnLaunch`** 触发启动同步。首装不再自动同步，由 `Index` 的首次引导（Settings → Accounts → 新建账号）处理。
- 自定义字体在 `Index.aboutToAppear()` 用本页 `UIContext` 注册（`FontManager.register` + `setSystemFamily`），不在 EntryAbility（窗口上下文无绑定页面）。

`AppStorage` 键（EntryAbility 创建）：`topInset`/`bottomInset`/`windowHeightVp`、`darkMode`/`activeAccountId`/`firstRunTick`/`currentFilter`、`accountSwitchTick`/`feedDataTick`/`syncFirstBatchTick`/`syncFinishedTick`/`navBackTick`/`fontDataTick`/`listSettingsTick`/`readStatusTick`/`readStatusFlushedTick`/`feedIconTick`。

---

## 3. 导航与视图

`common/Constants.ets` 的 10 个路由（值即字面量）：`FlowPage`/`ReadingPage`/`SettingsPage`/`SubscribePage`/`AccountsPage`/`AccountEditorPage`/`ArticleListStylePage`/`ReaderStylePage`/`FontPickerPage`/`SystemStylePage`，在 `pages/Index.ets` 的 `pageMap()` 映射到各视图。根 `ArticleListView({isRoot:true})`。

`NavigationService.ets` 导出全局 `navStack: NavPathStack` 与 `openFlow/openArticle(id,scope?,listIds?)/openSettings/openSubscribe/openAccounts/openArticleListStyle/openReaderStyle/openSystemStyle/openFontPicker/openAccountEditor/goBack`（`goBack` 同时 bump `navBackTick`）。

14 个 `@Component`（`components/`）+ `Index`：
- `ArticleListView` 列表与订阅抽屉宿主；`ArticleRowView` 共享行布局（列表 + 设置预览）；`FeedListView` 受控抽屉；`FeedEditDialog` 订阅源编辑对话框（重命名/移动分组/取消订阅，左滑编辑入口）；`CenterMenuView` 共享居中菜单；`FilterBarView` 系统 `HdsTabs` 底栏。
- `ReadingView` WebView 阅读页；`ReaderImageViewer` 全屏缩放看图；`SettingsView`；`ArticleListStyleView`/`ReaderStyleView`/`SystemStyleView` 三处设置；`FontPickerView`；`SubscribeView`；`AccountsView`/`AccountEditorView`。

---

## 4. 数据层（Database.ets，1221 行）

### 表与索引

`account`（主键 `id`，含 `update_at`/`last_article_id`/6 个同步偏好列）、`feed_group`（`account_id`）、`feed`（`account_id`、`group_id`、`icon_url`）、`article`（`account_id`、`feed_id`、`published_at`、`is_read`/`is_starred`、`content`/`full_content`）。升级用 `tryExecute` 吞掉重复列错误。

12 条 `CREATE INDEX IF NOT EXISTS`：
- `idx_article_account_pub_id (account_id, published_at DESC, id DESC)` —— 「全部」与 keyset 分页；
- `idx_article_account_read_pub` / `idx_article_account_star_pub` —— 未读/星标列表；
- `idx_article_account_feed_pub` —— 单源列表；
- `idx_article_account_state` —— `articleCounts()` 聚合；
- `idx_article_feed_state` —— `listFeeds` 的每源未读/星标分组求和；
- `idx_feed_account`/`idx_group_account`/`idx_feed_group`/`idx_feed_group_only`/`idx_article_feed`/`idx_article_account`。

### 关键方法与行号

`listArticles` **564–644**；`insertArticles` 737（70 行/批 = 980 绑定变量 < SQLite 999；远端 `INSERT OR REPLACE`，本地 `ignoreExisting = true` 用 `INSERT OR IGNORE` + 预查询过滤）；`articleCounts` 1034（一次查询拿 unread/starred/total）；`listArticleStates` 1108；`neighborArticleIds` 1136；`listRemoteIds` 1197；`setStates` 885（500 id/批，单事务）；`clearFullContent` 829 / `debugClearAllArticles` 851（按账号作用域，游标重置用 `WHERE id = ?` **不是** `account_id`）。

`withTransaction`（64–89）通过 `txChain` 串行化显式事务，失败回滚且链不中断。`init()` memoize `create()`，失败清空 `store`/`initTask`。

### listArticles 的 keyset SQL

`WHERE account_id = ?` + 可选 `feed_id`；`unread` → `AND (is_read = 0 OR id IN (pending.unreadIds)) AND id NOT IN (pending.readIds)`；`starred` 同理；`group` → `feed_id IN (SELECT id FROM feed WHERE group_id = ?)`；`search` → `title/summary/content LIKE %term%`（前置通配符无法用索引）。游标 `(published_at > ? OR (= AND id > ?))`（ASC）或 `<`（DESC）；`ORDER BY published_at <dir>, id <dir> LIMIT ?`。`lightweight = true` 省略 content/full_content，正文按需取。

**非账号作用域**的方法（调用时注意）：`getFeedById`、`deleteFeedById`、`getArticle`/`getArticleMeta`、`updateArticleContent`/`updateArticleFullContent`、`setArticleRead`/`setArticleStarred`、`setStates`、`countStarredInFeed`、`deleteFeedPreservingStarred`、`fillMissingFeedTitles`。

---

## 5. 模型与纯函数助手

`model/Models.ets`：`Feed`/`Article`/`FeedGroup`/`ArticleNeighbors`/`AppSettings`（28 项）+ `defaultSettings()` + `filterFeedsByDrawer()`。默认值：`markReadOnOpen=true`、`markReadOnScroll=false`、`syncOnLaunch=false`、`keepArticleDays=30`、`fetchBatchSize=100`、字体系列 `sans-serif`、字号 17/15/13、阅读 17/16/1.75、字间距 0.5。

纯函数模块（可单测、无平台依赖）：
- `model/AccountSelection.ets` —— `remapSelectionToAccount()`：feed 按规范化 URL → 标题 → URL 路径后缀匹配，group 按名称；找不到回「全部」。`normalizeIdentity()` 做全角→半角 + 去空白 + 小写 + 去尾斜杠。`neighborIdsFromList(listIds, currentId)` = 可见列表 index±1（Android `itemSnapshotList` 对齐）。
- `model/FeedDisplay.ets` —— `normalizeFeedText()`：只把 URL 形态（含 `://` / `www.` / 首 `/`）的全角分隔符转半角，普通中文标题保留原标点。入库时调用。
- `model/RowIdentity.ets` —— `articleRowKey(article) = ${id}-${isRead}-${isStarred}`。**本版 ArkUI 对 key 不变的复用节点不刷新 `@Prop`，id-only key 会让乐观标记失效**。
- `rss/EntryPublishedTime.ets` —— `parseEntryPublishedAt()` / `gReaderPublishedAt()`：数字 <1e11 当秒 ×1000，否则 ms；仅 >24h 的未来值截断（设备时钟偏差容错）；跨协议时间一致。
- `rss/RemoteStateResolver.ets` —— `resolveRemoteItemState()`（权威 ID 流优先，截断才回退 categories）、`selectContentFetchIds()`（**只取未读+星标，已读 id 刻意忽略**）、`reconcileRemoteStates()`（返回本地 id 分组，跳过 pending）。
- `rss/FeverFirstSync.ets` —— `shouldKeepFeverFirstSyncItem()` + `FEVER_FRESH_MAX_PAGES=30`（50 条/页 = 1500）。
- `rss/ArticlePaging.ets` —— 纯分页状态机：`beginLoad`（双 seq + orderKey）、`beginLoadMore`（-1 拒绝）、`isStale`、`isPageStale`、`mergeAppend`（按 id 去重）、`updateHasMore`、`nextExpandTarget`。

---

## 6. 同步子系统

### RssRepository（门面，383 行）

- `syncAll()` **252–262**：单飞行（`syncInFlight` 存在则复用同一 Promise），finally 清空。
- `doSync()` **264–287**：`activeAccount()` → **`await readStatusStore.flush()`（先推本地标记再对账）** → `syncServiceFor(account).sync()` → catch 记录并重抛 → **finally `notifySyncFinal(succeeded, failedCount)`**（唯一的结束信号，成功失败都有）。
- 其他：`listArticles` 传 `pendingFilterIds()` 让刚星标/标未读的文章先出现在筛选页；`neighborIds`（已较少用，阅读页优先快照）；`ensureArticleContent`/`ensureFullContent`（`articleBodyInFlight`/`fullContentInFlight` 去重）；`clearFullContentCache`/`debugClearAllArticles`（按活跃账号作用域）；`markRead`/`markReadBatch`/`markStarred*` 返回**服务端确认的 id**；`markAllRead(Before)` 优先服务端批量端点。

### SyncProgress（tick）与 SyncRuntime

- `NOTIFY_INTERVAL_MS = 800`；`beginSync()` 每次同步重置 `lastNotify`/`firstBatchNotified`。
- `notifySyncBatch()`：首批必发 `syncFirstBatchTick`，`feedDataTick` 节流 800ms；`notifyContentReady()` 只保证首批 tick；`notifySyncFinal()` 一次性发 `feedDataTick`/`syncFinishedOk`/`syncFailedCount`/`syncFinishedTick`（**只能由 doSync finally 调用**）。
- `UiReadySignal` 一次性：`fire()` 只发首批 tick，**不发** `syncFinishedTick`（否则后续批次和状态对账进不了列表）。
- `SyncRuntime`：`SYNC_CONCURRENCY=3`、`UI_WINDOW_SIZE=20`、`forEachLimited()`（先同步领任务再 await）、`ContentInFlight` 去重。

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

**关键取舍**：GReader/Fever 首装限制只针对首装；Miniflux 首装限制是首装，但增量仍抓全部新条目（正确性优先，速度慢的原因）。GR 的「不抓已读正文」每次同步都生效。

### 乐观状态（ReadStatusStore / StatusDiffs / PendingStatusRegistry）

- 三张独立 map：`diffs`（本地未提交，**唯一驱动计数和行**）、`remoteReads`/`remoteStars`（DB 已提交但服务端失败，分开避免 `unreadDelta` 重复扣成 0）。
- `DEBOUNCE_MS=5000`、`MAX_ATTEMPTS=5`、退避 5s→60s；缓存文件 `read_status_diffs.txt`（只持久化 diffs，remote 队列不持久化）。
- `markRead`/`markReadLocal`/`markStarred` 把 id 加入 `pendingStatusRegistry`，清掉旧的 remote retry；`publish()` bump `readStatusTick`（单调）；flush 后 bump `readStatusFlushedTick`（单调）。
- `flush()`：若正在 flush 则 await `flushTask`（防 doSync 对账读到旧视图）；分区写入 DB + 服务端；DB 失败留 diffs 并退避；DB 成功服务端失败 → 移入 remote 队列。
- `releaseRegistry()` 只在本地 + remote 四张表都清空后才移除 id。
- `clearAccount(accountId)` 前缀必须是 `${accountId}$`（`dbId` 分隔符）——**历史上误用 `|` 导致账号级清理失效，已修**。

---

## 7. UI 关键实现

### ArticleListView（1766 行）

常量：`DISTANCE=1000`、`SLIDE_DURATION=200`、`FULL_PAGE_SIZE=100`、`EXPAND_CHUNK=100`、`LOAD_MORE_STEP=100`、`MAX_LOADED_ARTICLES=1000`、`MAX_SCROLL_MARK_STEP=30`。

`load(resetPaging=true, fromSync=false, snapToTop=true)`：`disposed` 守卫；`isSyncing && !fromSync` 直接返回；`paging.beginLoad(firstPageSize(), orderKey(), resetPaging)`；`beginContextSwitch()`；查 feeds/groups → `applyFeedFilter()`；`listArticles` → `readStatusStore.applyTo` → 赋值 articles；`finishSlide()` + `finishContextSwitch(snapToTop)`；`scheduleExpand`；`refreshCounts()`；预取。

`firstPageSize()` 用实测 `visibleCount`（首次绘制后）或按窗口高度估算，clamp [20,80] ×2。`sortAscending()` = `sortUnreadEarliest && filter===unread`（星标/全部固定 DESC，Android 对齐）。

**watcher 分工**：`onSyncFirstBatch`（停转圈 + `load(false,true)`）、`onSyncBatch`（**只** `refreshFeeds()`，不碰列表）、`onSyncFinished`（最终 reload + toast，直接读 AppStorage 的 tick 值防 @StorageProp 滞后）、`onReadStatusChanged`（applyTo + slice + refreshCounts）、`onReadStatusFlushed`（refreshFeeds）、`onAccountSwitched`（`remapSelectionToAccount` 后 `load(true,true)`）、`onListCleared`（`load(false,true)` 无 toast）、`onFontSizeChanged`/`onListSettingsChanged`/`onFeedIconChanged`。

**滚动标记护栏**：`beginContextSwitch()` 置 `suppressScrollMark`/`awaitingTopConfirm`；`finishContextSwitch(snapToTop)` 回顶（非动画 `scrollToIndex(0,false,START)`）+ 150ms 兜底；`onScrollIndex` 完全 gate 在 suppress 上，`awaitingTopConfirm` 时只有 `start===0` 确认；`markScrolledArticles` 仅在 `markReadOnScroll && filter===unread && start>lastMarkedIndex`，跳变 >30 行重锚不批量标已读；`onDidScroll` 的 Idle 状态触发标记与 flush。

**标题栏回顶**：`listScroller.scrollToIndex(0, true, START)`（try/catch）；Row 的 onClick，子按钮消费自己的点击。`toggleSearch()`：已滚动时先 pending + 回顶，800ms 兜底瞬时回顶后显示搜索栏。

**上/下篇**：`open(article)` 把 `{feedId,groupId,filter,searchText}` + `this.articles.map(a=>a.id)` 传进 `ReadingParam`；`ReadingView` 优先 `neighborIdsFromList(listIds, currentId)`，空才回退 DB 查询。

**抽屉/筛选**：`prepareSlide(direction)` 快照可见行 + `prevTopSpacer=scrollOffset`；`finishSlide()` `animateTo` 200ms。`reloadForFilterSwitch()` 跳过 feeds/groups/icon/count 查询。抽屉选中键 `__global__`/`f:<id>`/`g:<id>`。

### ReadingView（950 行）

- 常量 `PULL_TRIGGER_VP=140`、`PULL_HINT_LIFT=24`；JS Bridge 是**类** `ReaderBridgeHandler`（`onScrollBoundary`/`onPageReady`/`onImageClick`/`onLinkClick`），接口字面量 ArkTS 不接受。
- `load()`：`ensureArticleContent` → 渲染 → 后台 `ensureFullContentFor` → mark-on-open → 邻居（快照优先）；`htmlSeq`/`loadSeq` 双护栏。
- 上/下篇手势：顶/底边界由 JS 滚动监听经 bridge 回报（native `getPageHeight()` 兜底）；`delta >= 140` 触发；页面跟手 translate（阻尼 0.5、上限 160）；短文章顶底同时成立，两个 flag 独立、方向决定用途；hint 固定在非平移层、底部计入 `bottomInset`。
- `onInterceptRequest` 拦截 AVIF 虚拟 URL（`image/jpeg`）与自定义字体 URL（`font/ttf` + CORS/长缓存）；带 `baseUrl=article.link` 时 `loadData(html,'text/html','UTF-8',baseUrl,'')`（站点源提供 Referer），否则 base64。
- 更多菜单：`bindMenu` 数组（收藏、浏览器打开、复制链接、分享）；看图 `ReaderImageViewer`（4x 缩放、长按保存）；返回处理 WebView 历史（`accessBackward`/`backward`），`onBackPressed` 只调 `handleSystemBack()`。

### 平台怪癖（代码注释确认）

- `ForEach` key 不变时复用节点且不刷新 `@Prop`（`RowIdentity`、`AccountsView` 的 key 含 name、`FeedListView` 的 banner key 用 count）。
- 快照 List 始终留在树里（`Visibility.None`），否则 ArkUI 复用会混淆两个 `translate` 绑定。
- swipe 按钮固定 52×52 居中（ArkUI 宽高含 padding）；`Array<MenuElement>` 代替 `Menu()` 避免某些设备空白条。
- WebView：`getFont().registerFont` 只影响原生 Text；data: 字体不解码 → 虚拟 URL；`loadData` 异步 → 翻页等 `onPageReady`（1300ms 兜底）；Up 可能返回空 `changedTouches` → `lastPullY`。
- `ReaderImageViewer`：`GestureGroup` 吞掉长按/捏合 → 手动 500ms 定时器；长按后跟随 Tap → `longPressHandled`；自定义组件需显式 100%×100%。
- color mode 在 EntryAbility 的 `loadContent` 前设置，避免全局重排抖动。

---

## 8. 设置（28 项）

`SettingsStore.ets`：`init()` 逐项从 `preferences`（`readyou_settings`）读取；`publishAppearance()` 发布除 `customFontPath` 外的全部键（`systemFontScale` 发布为 `fontScale`）；滑块数值 setter 即时更新 cache + AppStorage、200ms 延迟落盘；列表行为 setter bump `listSettingsTick`。`customFontPath` 通过 `fontDataTick` + `FontManager` 消费。

设置页：`SettingsView`（同步开关、标记、保留天数、抓取批次、清缓存、版本）；`ArticleListStyleView`（字号/字体/排序/滑动/图标/摘要，实时 `ArticleRowView` 预览）；`ReaderStyleView`（字号/边距/行距/字间距/对齐，实时 WebView 预览，改 CSS 变量而非重载 HTML，避免白闪）；`SystemStyleView`（字号缩放 0.8–1.4、深色、字体）；`FontPickerView`（系统三种 + 外部 TTF，target=article/reader/system）。

**主题配色（themeIndex）**：16 种预设（蓝/暖灰/绯红/摩卡/杏桃/咖啡/米黄/橙黄/橄榄/淡绿/薄荷/冰青/钢青/淡蓝/藕紫/樱粉，各含 dark 变体，均为阅读调校）。排序规则：**底色第一（近中性底色最前，其余按底色色相红→紫升序）、高亮色第二（同底色系内按强调色排序）**；蓝色固定索引 0（默认）。`common/ThemePalette.ets` 是平台无关的纯函数模块，定义 `THEME_PALETTES` 与 `themePrimary`/`themeSelectedBg`/`themeStar`/`themeLink`，并把越界索引夹到默认蓝色；`DANGER_COLOR`/`SCRIM_COLOR`/`themeOnPrimary` 集中语义色。`SettingsStore.setThemeIndex()` 写 `themeIndex` 到 Preferences 并发布到 AppStorage；所有用到强调色的组件直接 `@StorageProp('themeIndex')` 绑定（与 darkMode 同样的模式），因此切换即时重绘，无需 tick。`WebViewStyle`/`HtmlBuilder` 把 themeIndex 作为**末尾可选参数**（默认 0）透传，保证旧调用点与单测不用改签名；`ReadingView`/`ReaderStyleView` 用 `@Watch('onStyleChanged'/'onPreviewChanged')` 让 WebView 链接色跟随主题。注意 themeIndex 按数组下标持久化：**调整 `THEME_PALETTES` 顺序会使已存的索引指向另一套配色**。

主题色已覆盖：主操作按钮（保存/订阅 = `themePrimary` 底 + `themeOnPrimary` 字）、**所有标题导航栏圆形按钮：底色保持中性 `surfaceColor`，图标颜色用主题高亮色 `themePrimary`（用户明确要求：底色不变、高亮色只用于图标）**；行内编辑/删除等非导航栏按钮用中性底 + `textColor`/DANGER 图标。其余已覆盖：TextInput（`placeholderColor` + `caretColor` 跟主题）、滑动操作按钮（对齐 Android tertiaryContainer+tertiary：`themeSelectedBg` 柔和底 + 强调色图标）、AlertDialog 破坏性确认（`fontColor: DANGER_COLOR`）、色板预览（暗色模式显示 dark 变体）、HdsTabs 底部筛选栏（`BottomTabBarStyle.iconStyle/labelStyle` 的 `selectedColor` 用 `themePrimary`，未选中保持系统中性灰）。**有意保留不主题化**：Toggle 白色滑块（系统默认 knob，换深色会在 OFF 灰轨道上不可见）、ReaderImageViewer 纯黑照片查看器（对齐 Android 阅读器图片页惯例）、bindMenu/promptAction 系统菜单与 Toast（系统组件不可定制）。

---

## 9. 测试与 CI

- 31 个 `.test.ets`，289 项 `it`（`List.test.ets` 是聚合器，30 个 import + 30 个调用；**新增文件必须两处都加**）。
- `./run_tests.sh`：删结果文件 → `--stop-daemon` → `hvigorw --no-daemon ... debug test` → 检查 `Tests run:`/`Failure:`/`Error:` → `python3 verify.py`（testcases/）。CI 用不同判据 `result=Failed|result=Error`。
- **MockKit 坑**：`ArgumentMatchers.any()` 在本版返回 `undefined`，多参数 stub  degenerates → 用精确值；清理用 `mock.clear(obj)`，**不要 `mock.clearAll()`**；私有方法用 `as object as Interface` 暴露；`Database.test.ets` 用 FakeStore/EmptyResultSet 而非真 RDB。
- 根 `.gitignore` 的 `/test/` 必须锚定（未锚定曾把 `harmony/entry/src/test/` 全部忽略，导致新测试文件没进提交、CI 编译失败）。新增测试用 `git add -f` 或确认未被忽略。
- CI `.github/workflows/build_harmonyos.yml`：push tag `harmonyos-*` 触发；`macos-latest`（预览器测试需 GUI）；`ErBWs/setup-ohos@v2` 版本 `26.0.0.821`；checkout `fetch-depth: 0`（release notes 需要 tag 历史）；测试 + fixture → build → upload artifact → `softprops/action-gh-release@v2`，notes 用 `git describe --match 'harmonyos-*'` 找上一个 tag，`git log --no-merges` 生成，写入 `release_notes.md` 作 `body_path`。

---

## 10. Regression 历史与教训（按时间倒序）

| 提交 | 问题 / 修复 | 教训 |
|---|---|---|---|
| 本次（未提交） | **逐批节奏第二轮（worker 锁步错峰）**：syncRowsTick 修复后真机仍是「20 → 直接 300」。UI 链路逐环复查无 bug（首窗 20 能显示证明 insert→bumpTick→@Watch→load→refreshCounts→@State 全通），真正根因 = **批次数 ≤ SYNC_CONCURRENCY=3 时 3 个 worker 在 t=0 同时领取全部批次、同构请求（同 fetchBatchSize、同服务器）完成时间几乎相同 → 3 次入库聚簇在几百 ms 内**，即便每提交必发无节流 tick，每个 tick 触发的异步 reload 的 DB 读也落在聚簇全部提交之后直接读到终值 300。批次 > 3 时 worker 动态复用领批、完成时间自然错开（用户 fetchBatchSize=100 × 300 未读 = 恰好 3 批 = 锁步边界）。修复：`forEachLimited` 加可选 `startStaggerMs`——worker slot k 在领取第一个 item 前 `await delay(k×staggerMs)`（只延迟**入池**，入池后后续领批立即；slot 0 永不延迟，首窗后第一个批次照旧 ASAP）；GReader 内容批次传 `CONTENT_START_STAGGER_MS=800`（对齐 NOTIFY_INTERVAL_MS 量级，提交彼此错开 ≥ reload 读延迟），Fever（服务端分页）/Local（按源、耗时方差大）/Miniflux（顺序 for(;;)，无锁步）不传。新增 2 单测：stagger 分离锁步入池（**测试自身教训两连**：① worker 时长必须 > stagger，否则 slot 0 先干完活重新领批、starts 压缩——生产无害（提交按批次时长错开）但测试时序依赖；最终用外部 release 门（`new Promise` 捕获 resolve + setTimeout 400ms 放行）保证三个 slot 都领完批前无人能完成，断言 gap ≥ 40 对 timer 抖动免疫（timer 只会晚不会早）；② 单 item 大 stagger（60s）不延迟（slot 0 无延迟路径））。331/331 × 5 连跑稳定 | **并发池的「锁步聚簇」是节流/信号修复不了的**：tick 修得再准时，状态存活时间 < 消费端读延迟（~200ms）时任何实现（含 Android Room invalidate）都只表现为一次跳变——要让中间状态可见必须让**提交本身时间分离**（入池 stagger），而不是加信号；同构并发请求（同大小、同端点）完成时间方差极小是锁步指纹，异构（不同源/不同页）天然错开；并发工具函数加「入池延迟」参数时只延迟首个 claim、不延迟后续队列领取，大队列总时长代价封顶 (limit-1)×stagger；**时序单测的时序断言要设计成对负载抖动单调安全**（断言下界 + 事件只会晚到），worker 完成时间参与断言时必须用外部门禁止「先干完的重新领活」改变被测时序 |
| 本次（未提交） | **逐批入库后列表实时更新（Android 对齐）**：此前列表内容只在首窗（onSyncFirstBatch）和 sync 结束（onSyncFinished）重载，中间批次只刷徽标——与 Android 不对齐（Android 的 Room PagingSource 在每次 DB 写入后自动 invalidate，列表逐批刷新）。修复：新增 `reloadSyncList()`（ArticleListView）：抓取刷新前顶部可见文章（anchorIndex + article.id）→ `load(false, true)` → 刷新后 findIndex 定位 anchor 新位置，`scrollToIndex` 对齐并把 `firstVisibleIndex`/`lastMarkedIndex` 一并重置到新位置（**滚动标记加固**：新插入到视口上方的行不会被「滚动经过」误标已读）；anchor 丢失（如 UNREAD 页被对账标读消失）则 lastMarkedIndex 取 List 当前报告位置，残余跳变仍由 MAX_SCROLL_MARK_STEP 兜底。onSyncBatch（每 800ms 节流 tick）在 refreshFeedBadges 之外追加 reloadSyncList；onSyncFirstBatch/onSyncFinished 统一改走 reloadSyncList。防碰撞门：`suppressScrollMark || slideAnimating || accountSwitchInFlight` 时直接放弃（上下文切换自己的 load 是权威，beginLoad 抢占会搁浅它的 guard/slide）；`syncListRefreshInFlight` 期间到达的 tick 合并进 `syncReloadQueued`，由 in-flight pass 的 finally 重跑一次；`markScrolledArticles` 在 in-flight 窗口内早退（load 中途把 lastMarkedIndex 清 0，Idle 误扫的风险）；onAccountSwitched 全程置 `accountSwitchInFlight`（否则 sync reload 会把旧账号行在清空与新 load 之间复活）。**每批计数聚合去重**：refreshFeedBadges 去掉 refreshCounts（其唯一调用方是 onSyncBatch，同 tick 的 reloadSyncList→load() 末尾必调 refreshCounts；被门禁挡掉的窗口由上下文/账号切换自己的 load 刷计数，最多滞后一个 800ms tick），每批从 4 次 articleCounts 聚合降为 2 次。**逐批节奏修复（syncRowsTick）**：真机观察「20 → 过一会儿 → 300」而非「20 → 120 → 220 → 300」，根因两层叠加：① feedDataTick 的 800ms 时间节流吞掉聚簇提交的第 2/3 个 tick；② GReader 内容批次并发（SYNC_CONCURRENCY=3），3 个批次几乎同时完成、提交聚簇在几百 ms 内，即便一个 mid tick 挤过节流，其异步 reload 的 DB 读也落在聚簇全部提交之后直接读到终值。修复：SyncProgress.notifySyncBatch 拆双信号——`syncRowsTick` 每次**提交必发、无时间节流**（Android parity：Room 每次 DB 写入立即 invalidate，无节流），行+计数刷新走它（onSyncRows → reloadSyncList，靠 syncReloadQueued 合并限并发）；`feedDataTick` 保留 800ms 节流只做抽屉徽标（重建重）；EntryAbility 预建 syncRowsTick=0。聚簇本身不消除（并发批次天然如此，Android 亦然）——批次间有响应时间差（用户服务端折半路径每批数秒）时 reload 能落在提交之间，节奏可见；服务端极快时聚簇 <100ms，任何实现（含 Android）都只表现为一次跳变。 | 逐批刷新列表的真正难点不是刷，是**不打断正在阅读的人**：ArkUI List 换锚（插入上方行后视口漂移）+ 滚动标记游标（lastMarkedIndex 是 index 语义，插入上方行后 index 不再等于「用户滚过的行」）两处都必须显式重锚。凡 load() 被「批次 tick」和「用户上下文切换」两类调用方共享，每加一个新调用方就要回答「它 beginLoad 抢占别人的 in-flight load 时，别人的 beginContextSwitch/finishSlide 谁来收尾」——同步路径宁可放弃本次 tick（下一个 800ms tick 自然重试），也不要与上下文切换竞争。同一 tick 里两个刷新路径（badges + list load）各自的 DB 查询面要画集合图：load() 已覆盖 listFeeds/refreshCounts，轻量路径只保留 load 不做的部分，否则每批聚合查询翻倍 |
| 本次（未提交） | **同步失败处理跨协议审计 + Miniflux 加固**（继 GReader 批次折半修复后）：FreshRSS 与 GReader 共用 GoogleReaderSyncService/GoogleReaderApi，已自动覆盖；Fever 内容流由服务端分页（每页 ~50，无客户端大批次），失败大声抛错，无此问题；Miniflux `fetchBodies` 每页拉 300 条带全文 entries（数 MB 响应），20s 读超时下有同类风险（确定性页失败 → 首屏窗口后整个 sync 抛「同步失败」）。加固：① `MinifluxApi.request` 加可选 `readTimeoutMs`（默认 20s），`getEntries` 用 30s；② `fetchBodies` 页失败时经纯函数 `nextShrunkPageLimit`（300→150→75→50，`MINIFLUX_PAGE_SPLIT_MIN=50`，到底则抛）折半重试**同一游标窗口**——关键细节：`items.length < pageLimit` 的循环终止比较必须用**当前**（可能已缩小的）limit，不能用原 pageSize，否则缩页后每页都「不满」提前 break 丢条目；`pages--` 不存在（failed 重试不计入 fresh 页数预算）。单测 nextShrunkPageLimit 5 断言。Miniflux 的 `/v1/entries/ids` 5xx 已有优雅降级（跳过本轮状态同步 + failed++），无需改 | 「大批次确定性失败、小请求成功」是所有「客户端自选批次大小」API 的通病，四个协议审计后两类免疫形态：服务端控制分页（Fever）与优雅降级已建（Miniflux state ids）；凡客户端用 fetchBatchSize/ENTRY_PAGE_SIZE 自选拉大批次正文的位置都要有「失败缩批重试」而不是整批丢弃/整体抛错；MockKit `when` 按实参个数匹配的教训再次应验（Miniflux `request` 加第 5 参后 ProtocolApi 的 4-matcher stub 失配跑真网络）——**改被 mock 方法签名时，先 grep 测试目录里该方法名的所有 stub** |
| 本次（未提交） | **GReader 每次下拉只进 20 条然后「同步完成，N 个源失败」**：用户服务端对大批次 `getItemsContents`（fetchBatchSize=100 个 id）请求失败，而 20 个 id 的首屏窗口成功 → 每次同步只有 UI_WINDOW_SIZE=20 落库，主批次全部 `result.failed++`（被误报为「N 个源失败」，实际 N 是失败批次数不是源数）；用户标记 20 条已读后下一批 20 条成为最新未读，循环往复。修复：① `GoogleReaderApi.rawRequest` 加可选 `readTimeoutMs`（默认 10s），`getItemsContents` 用 30s（100 篇全文可达数 MB，10s 读超时本身就够弄死大批次）；② 新增 `fetchItemsContentsResilient`（服务文件内导出纯函数）：批次失败即折半重试至 `CONTENT_SPLIT_MIN=10`，只有 MIN 大小仍失败的 chunk 计入 `failed`（隔离真正的坏文章），永不抛错；接入 sync 主批次循环与 `fetchContents` 预取回填。单测 3 个（不折半/按服务端上限折半/全失败 dead-end 计数），MockKit 的 `when` 按参数个数精确匹配——`rawRequest` 加参后 ProtocolApi 里 5-arg stub 失配跑真网络报 Internal error，stub 必须同步补第 6 个 matcher | 同步失败的 toast 文案（「N 个源失败」）与 `SyncResult.failed` 的真实语义（GReader=失败批次、Local=失败源、Miniflux=状态同步失败）并不一致，跨协议共用一个文案会误导诊断——排障时先问清 toast 原文再定位；「大请求失败小请求成功」是服务端请求上限/超时的指纹，对批次类 API 默认做自适应折半而不是整批丢弃；MockKit stub 按实参个数匹配，改被 mock 方法的签名时先全局搜测试里的 stub |
| 本次（未提交） | **设置页「清除本账号所有文章」确认框换应用内式样**：原为系统 `showAlertDialog`（不随 appFont/字号缩放、主题不可控），改为与 FeedEditDialog 取消订阅确认完全相同的应用内确认层：SettingsView `@State confirmingClearArticles` + `setConfirmingClearArticles()`（animateTo 220ms）+ `confirmClearArticlesCard()` Builder（scrim + 82% 卡片 + `-topInset/2` + 缩放 0.92 过渡；标题 fs(18) Medium、说明 fs(14)、取消/清除 fs(15) 文本按钮、清除 DANGER_COLOR），挂载在 Stack 中 CenterMenuView 覆盖层**之后**保证层级在顶。清除逻辑抽为 `doClearArticles()`（补 try/catch + 失败 Toast，原 showAlertDialog 回调无 catch 会吞异常）。交互流不变：点菜单项 → CenterMenuView onDismiss 关菜单 → 确认层弹出 | 系统弹窗（showAlertDialog/AlertDialog.show）与应用内自定义弹窗不可混用——字体（appFont）、字号缩放（fs/fontScale）、主题色（ThemePalette）、动画（220ms）只有自建层能全控；同一破坏性确认式样（scrim+82%+`-topInset/2`+fs(18)/fs(14)/fs(15)+DANGER 确认）已在 FeedEditDialog/AccountsView/SettingsView 三处统一，后续新增确认框直接复用该形态；async 回调无 catch = 未处理 Promise 拒绝，迁移旧代码时顺手补上 |
| 本次（未提交） | **订阅编辑页「取消订阅」加二次确认**：FeedEditDialog 的取消订阅按钮原为直删（单点击即 `rssRepository.removeFeed`）。新增自管理确认层：`@State confirmingUnsubscribe` + `setConfirmingUnsubscribe()`（animateTo 220ms 包裹状态翻转，与本对话框宿主挂载契约一致——`.transition()` 的进出动画都由状态翻转处的 animateTo 提供）；确认卡片沿用 AccountsView「删除账号」确认框的布局（标题 fs(18) Medium、说明 fs(14) secondary、纯文本 取消/确认 按钮 fs(15) layoutWeight(1) 居中，确认色 DANGER_COLOR），外层 scrim+82% 卡片+`-topInset/2`+缩放 0.92 过渡即本项目对话框标准形态；scrim 点击只关确认层不关宿主对话框。**未用系统 showAlertDialog**（SettingsView 清文章用过）：系统弹窗不走 appFont/fs 缩放，违背「字体，主题要求」 | 破坏性操作（删除/取消订阅）必须二次确认且确认按钮用 DANGER_COLOR；应用内弹窗一律用自建层（scrim+82%+`-topInset/2`+220ms）而非系统 AlertDialog——系统弹窗字体不随 appFont/fontScale，主题也不可控；嵌套确认层要点：Stack 后声明者在顶层、确认层 scrim 拦截点击只关自身、状态翻转必须包在 animateTo 里否则 transition 不播放 |
| 本次（未提交） | **切换 filter 后抽屉 banner 计数不更新**：未读→星标/全部后，抽屉顶部 banner badge 仍显示未读数。回归来源 = `8cc5d33a`（11/21 filter/feed 切换提速）引入的 `reloadForFilterSwitch()` 快路径——注释称「count queries 不受 filter 影响」而**跳过了 refreshCounts()**，但抽屉 banner 数是**按当前 filter 发布**的（`applyCountsDelta()` → `drawerTotalCount()`：星标→globalStarred、全部→globalAll、未读→globalUnread + bump drawerBannerTick），旧路径（load() → refreshCounts → applyCountsDelta）在切换时会用新 filter 重发，快路径丢掉了这一步，banner 停留在上一个 filter 的数直到下一个 mark/sync 事件碰巧触发。修复：`reloadForFilterSwitch()` 开头调 `applyCountsDelta()`（无 DB 访问，缓存基线 + 本地 delta 立即按新 filter 重发 banner）。**回归防线**：扩展 `testcases/list_notifications.py` 守卫——断言 `reloadForFilterSwitch` 必调 `applyCountsDelta(`、`load` 必调 `refreshCounts(`；红绿验证通过（精确删除 reloadForFilterSwitch 里的调用 → 守卫报 1 项违规 exit 1 → 恢复通过；注意第一次红验证用模糊缩进匹配删错了 refreshCounts 里的同名调用，守卫没报——红验证的注入必须精确命中目标点，否则验证的是错误命题） | **「跳过 X 查询」的快路径优化必须审计 X 的所有副作用**——refreshCounts 不只是查数，还链着 applyCountsDelta 的「按当前 filter 发布 banner」副作用；凡「按当前状态 A 发布派生值」的函数，切换状态 A 的每条路径都必须重发，这条不变量适合进源码守卫（struct 接线不可 Hypium）；红验证注入要精确到目标调用点（同缩进同名调用遍布文件），否则会得到「守卫通过」的假阴性结论并误信守卫无效 |
| 本次（未提交） | **「标记以下为已读」漏掉紧邻行**：真机症状 = 滑到底部、倒数第 4 条长按「标记以下为已读」后，倒数第 3 条仍是未读、怎么都标不上，只有打开全文才标上。根因：`menuMarkByDate` 的选择谓词是**严格时间戳比较**（`publishedAt < menuArticleTime`，对齐 Android `date < article.date`）——倒数第 4 与倒数第 3 的 `publishedAt` 相同（同 feed 同步批次共享时间戳很常见），严格 `<` 把平局行排除；由于列表按 publishedAt 排序，无平局时位置选择与日期选择完全等价，平局时平局行永远跳过。修复：选择逻辑抽成纯函数 `model/MarkDirection.ets selectMarkDirectionIds(articles, pressedId, above)`——**按列表位置选择**（与阅读上/下篇 `ReadingParam.listIds` 同哲学：位置语义用可见快照，不用可碰撞的键），above=pressedIndex 之前的未读、below=之后的未读，自排除、已读排除；`menuMarkByDate` 改调它；顺手删除孤儿状态 `menuArticleTime`（只赋值不读取）。新增 `MarkDirection.test.ets` 7 用例（下方选择/平局行必含（回归用例）/上方选择/上方平局/自身永不选/未知 id 空集/全已读空集）注册进 List.test.ets。**对齐说明**：Android 原版同样有平局跳过（严格比较），此处是有意偏离——无平局时集合与 Android 完全一致，平局按菜单文案「下面」的字面位置语义处理 | 位置语义（上面/下面/相邻）永远不要用可碰撞的键（时间戳）推导，直接用可见列表快照的 index——排序键相同 ≠ 同一行；对齐 Android 时要区分「实现细节」与「用户可感知行为」，实现细节（日期比较）可替换为等价但更健壮的实现（位置比较），用户可感知行为（无平局时的选择集合）保持不变；严格比较（`<`/`>`）出现在「范围选择」语义里时，先问一句：相等的键该归哪边？答案不明就是要用位置语义的信号；纯函数抽取让 struct 里的行为可回归测试，比留在 struct 里裸奔强 |
| 本次（未提交） | **滚动闪烁回归防线**：为「LazyForEach 全量重载闪烁」类回归加自动化守卫 `testcases/list_notifications.py`（挂进 `run_tests.sh` 第 3 步）。原理：Hypium 覆盖 `ArticleDataSource` 自身语义（317 单测），但闪烁的真正风险在 `ArticleListView`（`@Component` struct，Hypium 无法实例化）把热路径接回重通知方法——单测全绿也拦不住。守卫 = Python 源码扫描（架构 fitness function）：括号平衡提取方法体（先剥注释；识别「定义」要求参数列表后跟可选返回类型 + `{`，跳过调用点与文档提及），断言 `onReadStatusChanged`→`notifyKeysChanged` 且无 `.replace(`/`setArticles(`、`fetchAppend`→`notifyAppended` 且无全量重载、`markScrolledArticles` 恰好一次 `notifyChanged`（整批单 tick）、文件含 `.cachedCount(`/`articleRowKey(`、`ArticleDataSource` 中 `onDataReloaded` 只出自 `replace()`。已做「红绿验证」：临时把 onReadStatusChanged 改回 replace() → 守卫准确报 2 项违规 exit 1 → 恢复后通过。同步更新 AGENTS.md §4 测试说明 | `@Component` struct 无法被单测实例化 → **struct 内的接线逻辑（调了哪个方法）只能靠源码扫描守卫**，这类守卫要先做「红验证」（故意注入回归确认能抓住）再信任；方法体提取必须先剥注释 + 区分定义/调用点（`name(` 后跟 `: Type {` 才是定义，否则文档注释里的 `notifyAppended():` 会把整个类当方法体）；守卫报错时永远先怀疑是不是真要引入全量重载，不许删守卫 |
| 本次（未提交） | **滚动阅读屏幕闪烁（第二轮，真正根因）**：真机症状 =「有新的未读文章滚出屏幕，手指释放时闪一下」。链路：手指释放 → List 进入 Idle → `onDidScroll` 触发 `markScrolledArticles`（把滚出视口的未读行换成 isRead=true 的新实例 + silent markRead + 一次 `notifyChanged`）→ readStatusTick++ → `onReadStatusChanged` → **无条件 `dataSource.replace()` → `onDataReloaded()` 全量重载**——滚出屏幕的行 key 变了（isRead 进 key）必须重建，但可见行 key 根本没变，却被全量重载连累（re-key 全部物化行 + List 重锚定 = 肉眼可见的闪）。修复：`ArticleDataSource` 构造注入 key 函数并维护 `keys[]` 镜像（replace/notifyAppended/notifyKeysChanged 三路同步）；新增 `notifyKeysChanged()` —— 全量 diff key，**只对 key 变化的行发 `onDataChange(index)`**（SDK 语义：key 变化→该节点重建，key 不变→不更新）；`onReadStatusChanged` 从 replace 改为 notifyKeysChanged，乐观标记只通知受影响行，不再重锚定列表。附带收益：`onFontSizeChanged`/`onFeedIconChanged` 仍走全量 replace（刻意保留）。第一轮修的 fetchAppend 尾部追加（notifyAppended/onDataAdd）方向正确但不完整——loadMore/expand 只在触底/首屏触发，用户滚出未读的闪烁路径在 Idle 的滚动标记上 | LazyForEach 闪烁排查要**沿「tick → watcher → 通知类型」逐条审**：`onDataReloaded` 是重量级全量重载（re-key+重锚定），任何滚动中/滚动结束路径都不能用；行级状态变化用 `onDataChange(index)` + **key 镜像 diff**（只有 key 变的行才通知，可见行 key 未变时零通知）；`onDataChange` 与 `onDataReloaded` 的选择标准 =「变化是否局限于已知行」，只要能枚举受影响行就永远不用全量重载。数据源维护 key 镜像的成本 = 每次 O(n) 字符串拼接，远低于一次 onDataReloaded |
| 本次（未提交） | 真机反馈「文章列表滚动阅读时屏幕闪一下」：LazyForEach 迁移后 `fetchAppend`（`onReachEnd`→loadMore 触底分页 + `expandToFullPage` 首屏 16ms 分块展开）每次都走 `setArticles`→`replace()`→**`onDataReloaded()` 全量重载**，恰好在用户 fling 中落地——ForEach 时代同样的数组重赋值只是廉价 key 重 diff（key 不变零节点churn 无感），LazyForEach 的 onDataReloaded 却会 re-key 全部可见行 + List 重锚定 → 可见闪烁。修复：`ArticleDataSource` 新增 `notifyAppended(count)`（尾部 `onDataAdd` 精确通知，只建新增行）；`fetchAppend` 改为向**同一数组**（dataSource 持引用）push 尾部新行后调 `notifyAppended`，零新增时不再 reload；新增 4 个单测锁定 replace 持引用契约/notifyAppended 索引/0-count no-op/多监听者 | LazyForEach 的 `onDataReloaded` 是**重量级全量重载**（re-key 全部 + 重锚定），绝不能用于高频/滚动中路径；append 场景必须用 `onDataAdd(index)` 精确通知（先 push 后通知，顺序不能反）；ForEach→LazyForEach 迁移时每个「数组重新赋值」调用点都要重新评估：全量替换语义才用 replace，尾部追加/单行变更用精确通知，否则 ForEach 时代的无感重赋值会变成 LazyForEach 时代的滚动闪烁 |
| 本次（未提交） | 列表 ForEach→LazyForEach 迁移的 code review + 五项收尾：① 删除只写死状态 `scrollMarksPending`/`flushScrollMarks()`（6 处写入、0 处读取，注释还宣称"deferred"实际 tick 立即应用）；② 修正 `ArticleDataSource` docstring 失实描述（声称 "in-place edits notify update(index)"，实际全库只有全量 `replace()`→`onDataReloaded`，无任何 per-index 更新路径）；③ 当前 List 补 `.cachedCount(4)`（ForEach 时代全行预建，LazyForEach 默认缓存窗口小，快速 fling 会白行闪现）；④ 新增 `ArticleDataSource.test.ets` 6 用例（replace 镜像/双监听者通知/重复注册去重/反注册停报/未知反注册 no-op/getData 越界哨兵），已注册进 `List.test.ets`；⑤ `getData` 加越界保护（越界返回 `EMPTY` 空白行哨兵而非越界 crash）。review 关键验证：SDK `lazy_for_each.d.ts` 确认 keyGenerator 收 `(item, index)`（`(article: Article) => articleRowKey(article)` 签名正确，id+isRead+isStarred key 不变量保住）；`onDataReloaded` 对 key 变化的行重建节点、key 不变的行复用；所有 `this.articles` 赋值收敛到 `setArticles()`→`replace()`，唯一就地元素写（markScrolledArticles）靠 `markRead(silent)`+末尾一次 `notifyChanged()` 单 tick 闭环 | ForEach→LazyForEach 迁移的红线是 **keyGenerator 签名**（SDK 收 item 而非 index）与 **key 含显示状态**（onDataReloaded 只重建 key 变化的行，id-only key 会让乐观标记失效——与 ForEach 同一条不变量）；死状态（只写不读的 flag）比死代码更危险，注释描述的机制一旦失实就会误导下一轮排查；LazyForEach 迁移后必须显式设 `cachedCount`，否则 fling 白行闪现是必然回归；数据源类（IDataSource）的单测重点在**通知语义**（注册/去重/反注册/每次 replace 恰好一次 onDataReloaded）与 **getData 越界不 crash** |
| 本次（未提交） | 真机（Pura X）冷启动 25s 后 **APP_INPUT_BLOCK appfreeze 被杀**：文章列表首帧布局时主线程阻塞 >8s。faultlog 栈：主线程 `condition_variable wait` ← `DownloadManagerImpl::DownloadSyncWithPreload`（libace_network）← `ImageProvider::DownLoadImage` ← `ImagePattern::LoadImageDataIfNeed/OnModifyDone` ← LazyForEach 建行（`ArticleRowView.ts:406` initialRender），伴随 hilog `Sync Task of netstack ... maximum waiting period exceed` 与 22 条 `Feed icon download failed`（`http://freshrss.kiri.localhost/f.php?...` 服务器不可达）。根因链：`FeedIcon.src()` 图标缓存未命中时**回退返回原始网络 URL**（FeedIcon.ets:15）→ `ArticleRowView` 行内 `Image(feedIconSrc).syncLoad(true)`（原 :126）→ `syncLoad(true)` 使 ArkUI 在列表布局的主线程上**同步下载**网络图，netstack 经 VPN 黑洞挂起直到最大等待超时 → watchdog 判输入无响应杀进程。修复：新增 `isRemoteIconSrc()`（http/https 前缀判定），图标 `Image` 改 `.syncLoad(!isRemoteIconSrc())`——file://缓存、data:、$r 资源保持同步加载（防闪烁），仅网络 URL 走异步；全库审计其余 syncLoad 点位（:110/:129 资源、:115 文章缩略图本就 `syncLoad(false)`）均安全 | **`syncLoad(true)` 绝不能作用于可能是网络 URL 的 Image source**——它把下载搬进主线程布局路径，服务器不可达/慢时直接 APP_INPUT_BLOCK；feed 图标这类「本地缓存优先、网络兜底」的 src，兜底网络路径必须 async，判定式 `.syncLoad(!isRemote(src))` 或拆分支渲染；`FeedIcon.src` 的缓存未命中回退是隐藏的网络源，组件层看不见，靠「一切外部 src 都可能延迟」的假设写 Image 属性 |
| 本次（未提交） | 三项：① 抽屉头部「＋/✕」文字字形大小不可调平（全角 ＋ 墨迹远小于窄排 ✕，等 fontSize/等盒仍肉眼不一致）→ 弃用文字字形，新增 `ic_add.svg`/`ic_close.svg`（同 24dp viewBox、同 14dp 墨迹框的 Material 路径，`fillColor(secondary)` 主题化），28×28 Row 盒内 20×20 Image，图标对像素级等大；② UiKit 全量迁移：剩余 14 个组件（FeedListView/SettingsView/ArticleListView/ArticleRowView/CenterMenuView/ReadingView 等）的内联 `fs()`（`size * this.fontScale`）与 `appFont()`（`fontDataTick >= 0 ? FontManager.familyFor(...) : 'sans-serif'`）全部改为 `uiFontSize/uiFont`；11 个文件 FontManager import 随之移除（FontPickerView/ReaderStyleView/ReadingView 有直接 `FontManager.familyFor` 调用保留 import）；③ 抽屉改并列推入：主内容 Column 与 FilterBarView 加 `.translate({ x: showFeedDrawer ? '66%' : '0%' })`（与 showFeedDrawer 同一 animateTo 驱动），去掉全屏 scrim，改全尺寸透明 catcher（点击关闭 + 屏蔽推入页交互），`DRAWER_WIDTH='66%'` 常量统一面板宽与位移；④ 抽屉动画补丁：面板过渡从固定 `-240` 改 `TransitionEffect.translate({x:'-100%'})`（自身宽即位移距离，任意屏宽下右缘全程与页面左缘贴合，消除开/关时闪出的白色窗底），根 Stack 补 `themeBackground` 兜底，推出页面加 32% 黑遮罩层（随页面同 translate、同 animateTo 内 0→0.32 渐变），catcher 加 `OPACITY.animation(240ms)` 过渡保证关闭动画全程持续挡点击；⑤ 遮罩层上线后整页按钮失灵——遮罩是无事件处理器的全屏 Column，误以为「无 handler 即不参与命中测试」，实际 ArkUI 渲染节点默认 `HitTestMode.Default` 参与触摸分发并拦截下方兄弟节点，必须显式 `.hitTestBehavior(HitTestMode.None)` 才纯视觉穿透 | 文字字形（全角 vs 窄符号）永远调不平视觉大小，成对的头部按钮直接用同 viewBox 的 SVG 图标对；多文件机械迁移用脚本+严格断言一次完成，但正则替换必须先在单文件试跑（本次 fs 正则错插 `this.` 导致 14 处编译错，靠 arkts_check 立即暴露）；「并列抽屉」= 内容平移 + 透明 catcher（保点击关闭与模态性），不要保留 scrim（会盖住并排内容）；进出过渡距离必须用相对值（'-100%'）与位移百分比同源，固定像素值（-240）与 66% 位移在不同屏宽下错位露底；**纯视觉覆盖层（遮罩/装饰）必须显式 `.hitTestBehavior(HitTestMode.None)`**——ArkUI 全屏节点默认参与触摸分发并阻塞下方兄弟，有无事件处理器不是判定标准，漏加会让整页点击失灵 |
| 本次（未提交） | 全协议「添加订阅」功能：抽屉头部 ✕ 左侧加「＋」（同款字形按钮）→ 新建 `FeedSubscribeDialog.ets`（名称选填/地址必填/分组选择/订阅按钮，CenterMenuView 式 scrim+82% 卡片；成功 toast + onSubscribed 关闭并 refreshFeeds+load，失败保持打开 toast）；`SyncService.subscribe(account,url,title?,groupId?)` 四实现——GReader quickAdd+一次 subscriptionEdit 同时传 `a`(label)/`t`(title)、Miniflux createFeed(+groupId→remoteNumber)+title 非空再 updateFeed、Local 查重+fetch/parse+INSERT OR IGNORE、**Fever 无服务端订阅端点→本地 fetch+parse+insert（`canAddSubscription=true`；只有初始 parse 的文章，之后不增量刷新——协议限制，已在代码注释注明）**；分组选择器抽成共享 `GroupPickerView.ets`（FeedEditDialog 与 FeedSubscribeDialog 复用：分组单选列表+首行「新建分类」内联输入，`destFeed` 经 props 传入控制是否发服务端请求）；`FeedEditDialog` 重构改用 GroupPickerView + `ungroupedOption()`（feed 现组不在列表时补「未分组」项，其 groupId 保留 feed 原值使选中为 no-op）；新增 `Subscribe.test.ets` 11 用例（GReader 组 id 回归/订阅 title+group/默认回退、Miniflux 三路径+addGroup、Local 查重+解析插入、Fever 本地回退） | Fever 类「无写端点」协议的订阅走本地实现时必须向用户/文档声明「后续不增量」；共享交互组件（分组选择）抽 props 驱动复用而非复制；`destFeed` 为 undefined 时 GReader addGroup 不发请求（label 随订阅 `a=` 参数落服务端） |
| 本次（未提交） | GReader 新建分组服务器出现名为 "user/-/label/xxx" 的分类：`GoogleReaderSyncService.addGroup` 把组 id 存成 `dbId(account.id, categoryStreamId(name))`（含完整 stream 前缀），而 sync 存储用 `categoryIdFromStreamId` 纯名 → 双重前缀；且后续 moveFeed 再套一层 categoryStreamId。修复：addGroup 组 id 改纯名 `dbId(account.id, newGroupName)`，与 sync :324 一致；`Subscribe.test.ets` 首用例回归锁定 | **同一实体（分组）的 remote id 格式必须与 sync 写入路径逐字对齐**——写入端用了 stream id 形态、读取端用纯名，就会造出前缀字面量命名的服务器分类；组 id remote 部分一律纯名，stream 形态只在请求参数处由 categoryStreamId 现场拼 |
| 本次（未提交） | 测试技巧：`Subscribe.test.ets` 需要捕获 subscribe() 内部构造的 Feed/FeedGroup（含 Date.now/random 字段，MockKit 精确参数 stub 无法匹配）；手工 `dbAccess.upsertFeed = ...` 替换方法被 `arkts-no-method-reassignment` 禁止；`let captured: X \| undefined = undefined` + `captured !== undefined && captured.id` 会把类型窄化成 never（闭包内赋值不参与流分析）。最终方案：`mockPrivateFunc(database, 'db')` + 本地 `CaptureStore`（记录 executeSql 的 sql/args，querySql 返回 EmptyResultSet，beginTransaction/commit/rollBack 空实现），让真实 upsertFeed/upsertGroup/insertArticles 跑在假 store 上，断言捕获 SQL 参数中的确定性字段（id/title/groupId 在 args[0]/[2]/[4]） | MockKit 未匹配 stub 会透传原方法（真 DB 会炸），每个被调用的 mock 必须有匹配 stub；hypium `ArgumentMatchers.any()` 返回 undefined 会让多参 stub 退化为匿名 key 永不匹配；内部构造对象的断言走「假 store 捕获 SQL 参数」而不是替换对象方法 |
| 本次（未提交） | 编辑对话框保存/退订后抽屉不刷新（关开抽屉才更新）：`FeedListView` 的 `feeds`/`groups` 由 `@Prop` 改 `@Link`（@Prop 数组对本版 ArkUI 的已挂载子组件 re-sync 不可靠，@Link 共享父 @State 引用，`Comp({ aLink: this.aState })` 语法不变；@Link 禁止本地初始化）；同时行 key 从 id-only 改为含 `title/groupId/group.name/members.length`（articleRowKey 同款防同 key 复用节点冻结，重命名/移动/退订均实时刷新）；对话框头部右上加 `✕` 关闭按钮 | 抽屉受控组件的数组 props 用 @Link 不用 @Prop；ForEach key 携带可变展示字段是本项目两处（文章行/抽屉行）验证过的唯一可靠刷新手段 |
| 本次（未提交） | 抽屉订阅源「编辑」功能：左滑改编辑图标按钮（52x52 `themeSelectedBg` 圆 + `ic_edit` primary 图标，与文章列表 swipeActionButton 同款）；新建 `FeedEditDialog.ets`（scrim + 82% 卡片、图标/URL 头、重命名 TextInput、分组单选列表首行「新建分类」条目（点击翻转为内联 TextInput+确定，`RssRepository.addGroup(name)` 门面：GReader subscriptionEdit / Miniflux createCategory / Local 纯 DB 随机 id，Android addGroup→selectedGroup parity；Fever 无 addGroup → toast 报错）、未分组项、取消订阅/保存按钮，居中偏移 `-topInset/2`、缩放淡入过渡，复用 CenterMenuView 模式）；`RssRepository.updateFeed(id,title,groupId)` 门面（canUpdate 检查 → title 变化调 service.renameFeed → groupId 变化调 service.moveFeed，服务端先成功再本地 upsert）；`LocalSyncService` 补 renameFeed/moveFeed（纯 DB，Android 基类 parity）；Fever 只读（canUpdate=false）→ 对话框 catch 后 toast 报错；保存/退订后 `refreshFeeds()` 实时刷新抽屉 | 编辑类操作走「服务端权威 → 本地 upsert」顺序；只读协议不造假编辑（sync 会回滚）；对话框挂 ArticleListView 根 Stack（抽屉仅 66% 宽装不下），zIndex 50；**GReader 无独立建分类端点——subscription/edit 必须带目标 feed（`s`），空 `s` 会 HTTP 400，建分类=编辑订阅源挂 label（Android addGroup(destFeed,name) parity）** |
| 本次（未提交） | 弹窗菜单统一：全 app `bindMenu` 清零，新建 `CenterMenuView.ets` 共享居中菜单（60% 宽、可选 title 抬头、`CenterMenuItem` 行、缩放+淡入过渡），接入文章长按/标记已读/阅读页更多/设置 3 处；宿主 boolean + animateTo 挂载，onDismiss 清状态播退场；对话框 `.offset({y:-topInset/2})` 纠正「宿主 Stack 从状态栏下开始导致几何中心偏低」 | 多处同类菜单收敛为单一组件；自定义组件 usage 处必须显式 `.width('100%').height('100%')` 否则内部百分比塌缩；onDismiss 不清状态退场过渡不播 |
| 本次（未提交） | 复审 2 项（低）：① load() 空账号分支先创建 feeds/groups Promise 再查账号数，提前 return 时未 settle 这两个 Promise，非「没有可用账号」的 rejection 会成为 unhandled；空账号分支显式 `await Promise.all` + 吞掉异常。② `ensureArticlesContents` 逐 id `getArticle`（N 次全行读，白 marshal 已缓存正文/全文）+ `id.substring(0, id.indexOf('$'))` 无 `$` 时误分组；新增 `Database.listIdsMissingContent`（单条过滤 IN 查询，分块 ≤400）+ `accountPrefixOf` 助手（无 `$`/空前缀返回 '' 被跳过），`fetchContents` 接口改为只收 `ids: string[]`（两个实现本来就只用 `article.id`） | 提前 return 前要 settle 已创建的 Promise；批量判断「是否缺正文」应在 SQL 过滤而不是逐行读出再丢；`$` 分隔的 id 操作统一走 dbId/remoteId/accountPrefixOf 助手 |
| 本次（未提交） | 复审 2 项：① `ensureArticlesContents` 把 `service.fetchContents` 摘成局部变量再调用 → this 丢失 → 实现里 `this.api(account)` 抛 TypeError 被 catch 吞掉，批量正文回退从未生效（Srv#4 空转）；改回 `service.fetchContents(account, articles)` 对象调用。② 账号切换空窗：`onAccountSwitched` 只更新账号名，旧账号 `articles` 一直显示到新 load() 完成；切换起始即 `this.articles = []` | 摘取方法引用即丢 this——凡是实现里 deref `this` 的服务方法必须对象调用（`ensureArticleContent` 旁注释早有警告，同文件仍犯）；账号切换 = 身份立即变 + 数据异步换，旧数据必须先清 |
| 本次（未提交） | 真机 OOM：400+ 文章列表快速滚动「一卡一卡」后 `SharedHeap::AllocateHugeObject` 崩溃（栈：FullContentFetcher maskScripts/clean/fetch）。根因：onScrollIndex 每 3 行触发 `ensureWindow`，fling 期间对每行发起原文页抓取 + 4MB 上限的解码/正则/DOM 树构建，全部在 UI 线程共享堆上，3 并发持续分配把堆打爆。修复：滚动中不预取（删 onScrollIndex 的 ensureWindow/lastPrefetchIndex），改 onDidScroll `ScrollState.Idle` 时预取（Android 本就没有滚动预取，其 ReaderWorker 是后台 Semaphore(2)）；prefetcher 解析并发降为 2（Android parity）；`MAX_HTML_BYTES` 4MB→2MB；`HtmlDom.parse` 加 `MAX_NODES=50000` 节点预算 | 列表滚动路径上的任何网络+大字符串解析都会乘上行数；对齐 Android：预取只在静止/加载时发生，重解析并发 ≤2，单页内存要有上限 |
| 本次（未提交） | 第三方 code review 高/中优先级修复：阅读页空正文不再阻塞首帧（getArticle 先渲染、ensureArticleContent 转后台回调重渲）；onShown 改 `load(false,…)` 保留分页深度；load() 账号检查与 feeds/groups 三读并发（窄化 catch 只吞「没有可用账号」）；搜索防抖走 `reloadForSearch` 轻量 reload；load 返回 boolean + 账号切换传预读列表（被 seq 丢弃才回退 refreshFeeds）；GReader `ot` 流只在未读流截断时才拉；Fever 首屏 body 交给主循环首轮复用、首装复用探测期 unread/saved CSV（省 2 请求）、对账迁移 `reconcileRemoteStates` 差分式（无 unread 端点时跳过读方向，不再全标未读）；批量正文管道 `fetchContents`（GReader contents 批量 / Fever with_ids≤50 / Miniflux 留单条）→ `RssRepository.ensureArticlesContents` → prefetcher drain 先批量后逐篇；新建 `rss/HtmlText.ets` 统一 plainTextDecoded/WithBreaks/Raw 三变体 + firstImage（Miniflux 顺带修复 data: 跳过与 enclosure 优先，Android findThumbnail parity）；RssParser.parseDate 接 `parseEntryPublishedAt`（未来日期 clamp 对齐 Android `takeIf { !it.isFuture }`）；`Database.applyStateGroups` + `SyncService.addFeedNotify` + `Database.appendFeedGroupScope`（6 处 feed/group scope 手拼收敛，4 个 count/list 站点 + listArticles('a.' 前缀) + neighborArticleIds，可别前缀默认 ''）；HtmlBuilder 各 regex pass 加前置 test 守卫、ReadingView `setHtml` 缓存签名免每次全文 FNV；新增 `HtmlText.test.ets` | review 里「绝对式对账缺权威数据」类问题，对齐截断规则应是跳过该方向而非全体回退；三份近似拷贝合并时逐 variant 保留微差并配 parity 测试；WebViewStyle 换 ThemePalette 后旧测试的硬编码色值要跟着改成断言 palette 函数 |
| 本次（未提交） | 上/下篇在 2 篇未读时仍可一路翻到隐藏已读 → 改为传 `listIds` 快照 + `neighborIdsFromList` | Android 用 `itemSnapshotList`，不要按 DB 全表做邻居查询 |
| 本次（未提交） | `clearAccount` 前缀误用 `|`（`dbId` 是 `$`）→ 账号级清缓存失效 | 与 id 格式相关的字符串操作统一走 `dbId`/`remoteId` 助手 |
| `51f67918` | Fever 首装入库几千篇 → 只留未读/星标 + 30 页上限；清缓存/清文章按账号作用域 | 与 GR 的性能优化保持一致；账号隔离要覆盖 DB/diff/游标 |
| `c17f16f8` | 根 `.gitignore` 的 `test/` 未锚定，吞掉 `harmony/entry/src/test/` | 忽略规则要锚定，CI 才能拿到全部测试 |
| `1629e03b` | 两个新测试文件被忽略没进提交，CI 报 `Cannot find module` | 新增文件后核对 `git status` 与 `List.test.ets` import |
| `826eb464` | 一组跨协议/排序修复：GR 权威状态 + 已读正文不抓、时间解析统一、首屏按 published_at、feed 名全角规范化、账号切换映射、行 key 含状态 | 文档里的设计约束必须变成可执行测试（`DesignInvariants.test.ets`） |
| `b2cb8acd` | keyset 分页、批量标记端点、12 个索引、同步正确性修复 | 之前的重复前缀重载导致乱序；次级排序 `id DESC` 必须保留 |
| 更早 | ForEach id-only key 让乐观标记看似失效；搜索栏在滚动时闪现；下拉刷新误标屏幕外文章 | ArkUI 节点复用、stale offset、空 id 校验是本工程的三大高发区 |

**接手检查清单**：
1. 改同步：先确认 tick 归属（final 只在 doSync finally）、flush 顺序、pending 保护、截断处理。
2. 改列表：先确认 `loadSeq`/`pageLoadSeq`/`orderKey`/`suppressScrollMark` 不被破坏，ForEach key 含读/星。
3. 改协议：核对首装 vs 增量、游标推进条件、正文范围、对账时机；用 parity 测试验证跨协议一致。
4. 改文档/测试：同步更新 `AGENTS.md`（约束）、`README.md`（展示）、`memory.md`（细节）、`List.test.ets`（注册）。
