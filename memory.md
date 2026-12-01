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
- `ArticleListView` 列表与订阅抽屉宿主；`ArticleRowView` 共享行布局（列表 + 设置预览）；`FeedListView` 受控抽屉；`FilterBarView` 系统 `HdsTabs` 底栏。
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
|---|---|---|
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
