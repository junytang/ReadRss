# memory.md — ReadYou HarmonyOS 移植：深入技术记忆

面向需要查细节的 AI / 开发者。交接先读 `handoff.md`（范围、环境、架构上下文、文件地图、检查清单），AI 工具改动前另读 `AGENTS.md`（必须遵守的工作约束、不变量与验证纪律）；功能展示见 `README.md`。本文件只记录**仍影响架构决策的技术细节**——数据层、协议对照、同步机制、测试/CI；权威约束清单在 `AGENTS.md`。

---

## 1. 数据层（Database.ets）

- 启动快路径：`schema_meta(key,value)` 记录 `SCHEMA_VERSION`（`Database.ets`）。冷启动先建/读该表，版本一致则跳过全部 `CREATE/ALTER` DDL（原先每次启动 ~20 条串行 DDL 卡在 `loadContent` 前）；改 schema 必须 +1 并保持 DDL 幂等，崩溃导致的缺版本会在下次启动重放。
- 表：`account`（主键 `id`，含 `update_at`/`last_article_id`/6 个同步偏好列）、`feed_group`/`feed`（`account_id`、`group_id`、`icon_url`）、`article`（`account_id`、`feed_id`、`published_at`、`is_read`/`is_starred`、`content`/`full_content`）。升级用 `tryExecute` 吞掉重复列错误。
- 索引围绕 `account_id + published_at/id`（全量与 keyset 分页）、read/star 状态、feed/group、状态聚合；schema v3 新增覆盖索引 `idx_article_account_feed_state(account_id, feed_id, is_read, is_starred, published_at)`（替代 `idx_article_account_state`）让 `articleCounts`/`listFeeds` 聚合走索引不读正文页。`listGroups` 用一次 `GROUP BY f.group_id` 聚合 join 取代逐组相关 `MAX` 子查询。
- `listArticles` 的 keyset SQL：`WHERE account_id = ?` + 可选 `feed_id`；unread 为 `(is_read = 0 OR id IN pending.unreadIds) AND id NOT IN pending.readIds`，starred 同理；group 用 `feed_id IN (SELECT id FROM feed WHERE group_id = ?)`；search 的前置 LIKE 不走索引；游标 `(published_at > ? OR (= AND id > ?))`（ASC，DESC 反向）+ `ORDER BY published_at, id LIMIT ?`。`lightweight = true` 省略正文，按需取。
- 批量写入：远端 `INSERT OR REPLACE`，本地 `INSERT OR IGNORE` + 预查询过滤，70 行/批（980 绑定变量 < SQLite 999）；`setStates` 500 id/批、单事务；`upsertFeeds`/`upsertGroups` 单事务多行写入，`updateArticleContents` 单事务批量更新正文；OPML 导入先一次读取已有 URL 集合再逐条插入；`deleteFeedsExcept`/`deleteGroupsExcept` 只用 id 扫描，并把扫描+删除放进同一事务，不重跑聚合/分组排序；多行 SQL 的 chunkSize 由 `SQLITE_BIND_BUDGET=990` 与列数推导（upsertFeeds 7 列→141 行、upsertGroups 4 列→247 行、articles 14 列→70 行）。`withTransaction` 用 `txChain` 串行化，失败回滚且链不中断。
- **非账号作用域**（调用注意）：`getFeedById`、`deleteFeedById`、`getArticle`/`getArticleMeta`、`updateArticleContent`/`updateArticleFullContent`、`setArticleRead`/`setArticleStarred`、`setStates`、`countStarredInFeed`、`deleteFeedPreservingStarred`、`fillMissingFeedTitles`。

---

## 2. 模型与纯函数

`model/Models.ets`：`Feed`/`Article`/`FeedGroup`/`ArticleNeighbors`/`AppSettings` + `defaultSettings()` + `filterFeedsByDrawer()`；关键默认值 `markReadOnOpen=true`、`markReadOnScroll=false`、`syncOnLaunch=false`、`keepArticleDays=30`、`fetchBatchSize=100`。

可单测、无平台依赖的纯函数：
- `model/AccountSelection.ets` —— `remapSelectionToAccount()`（feed 按规范化 URL→标题→路径后缀匹配，group 按名称，找不到回「全部」）、`normalizeIdentity()`（全角→半角/去空白/小写/去尾斜杠）、`neighborIdsFromList()`（可见列表 index±1，对齐 Android `itemSnapshotList`）。
- `model/FeedDisplay.ets` —— `normalizeFeedText()`：只把 URL 形态的全角分隔符转半角，中文标题保留标点。
- `model/RowIdentity.ets` —— `articleRowKey = article.id`（**纯 id**）。key 变化 = LazyForEach 销毁重建节点：state 进 key 会让滚动标记重建磨砂栏后仍渲染的行，栏采样重建帧导致导航栏背景闪（关滚动标记即不闪）。已读/星标/图标视觉走**行内原地重渲染**：`ArticleRowView` 订阅 `readStatusTick`/`rowsTick`/`feedIconTick` 三个 `@StorageProp`，经 `liveArticleFor`/`iconSrcFor` 回调读实时数组（ArkUI 对 key 不变的复用节点不刷新 `@Prop`，所以可变状态绝不能来自 `@Prop` 副本）。**关键：ArkUI 最小化更新只重估"渲染时读过变化状态变量"的绑定**（收集依赖，arkts-state-management-introduce）——`isReadNow`/`isStarredNow`/`iconSrcNow` 必须在方法体内**读 tick 作依赖锚点**，否则 tick bump 后行内绑定不重估（滚动标记已读视觉完全失效的回归）；**文本字段同理**：`titleNow`/`summaryNow`/`feedTitleNow`/`imageUrlNow`/`publishedAtNow` 各自读 `rowsTick` 锚点 + live 元素优先、`@Prop` 兜底，防同 id 复用节点的 title/summary/feedTitle/图/日期在 reload 后陈旧（同步 INSERT OR REPLACE、feedTitle 回填）。列表侧**原地改字段**（`article.isRead = true`，绝不换数组元素——换元素会断掉所有捕获旧对象的闭包）+ `articleById()` 惰性 id→活元素 Map（`setArticles`/`fetchAppend` 失效）。`setLocalRead/Starred` 与 `setArticles` 用 `bumpTick('rowsTick')` 唤醒复用行（revert 路径无 store 发布，必须显式 bump）。**原地翻转后传 store 的 baseline 必须是翻转前捕获的值**（`toggleRead`/`toggleStar` 的 `wasRead`/`wasStarred`，守卫强制）：翻转后再读 `article.isRead` 会把新值传给 `StatusDiffs`，target===baseline 直接丢 diff，滑动切换不落库不推服务端（UI 变、DB 不变的回归）。**@Watch 与行重渲染顺序无契约**：父组件 `@Watch` 与行自身 `@StorageProp` 重渲染的相对顺序无保证——`onFeedIconChanged` 重建 `iconSrcMap` 后、`onReadStatusChanged` 的 `applyTo`（活数组重投影）后都必须在**变更之后** `bumpTick('rowsTick')`；否则行的 tick 重渲染可能先执行、读到旧数据且该 tick 已消耗（图标：旧 map 且 `feedIconTick` 已耗尽；读状态：ReadingView 标记不在列表侧预翻转，行读到未投影数组且 `readStatusTick` 已耗尽，分屏/返回列表可见陈旧）。守卫检查 bump 在 applyTo 之后。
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

### 同步服务对照

| | GReader / FreshRSS / Inoreader | Miniflux（原生 REST） | Fever | Local |
|---|---|---|---|---|
| 首次窗口 | 1 个未读 ID 页 + 1 次 contents（仅首装） | `firstScreenParams()`：未读 / 增量不过滤游标，**按 published_at 排序**（首装+增量都走） | `items_since('')` 取前 20（仅首装） | 无专门首屏，直接按源并发抓 |
| ID/状态流 | 未读+星标完整流（`STATE_ID_PAGES=20`）；`ot` 已读流 `READ_ID_PAGES=3` **只取正文** | `/entries/ids` 10000/页；增量状态 ID 延后取 | `unread_item_ids`/`saved_item_ids` CSV；`stateSignatures` 跳过无变化重写 | 无 |
| 正文抓取 | 只抓未读+星标（`selectContentFetchIds`），批次 `fetchBatchSize=100` | 首装未读+星标流（300/页，上限 9000）；增量**不过滤游标**（防跨客户端已读正文丢失） | `items_since` 50/页；首装只留未读/星标，30 页上限；ID 不可用回退全量 | `insertArticles(..., true)` 忽略已存在，不重置读/星 |
| 对账 | 单次 `listArticleStates` 扫描 + `reconcileRemoteStates`，pending 跳过；截断则跳过该方向 | 插入后对账，`stateIdsAvailable=false` 时不碰状态；404 回退 full streams | 插入后对账；`unread === undefined` 视为未读；新文章强制重写一次 | 无 |
| 游标 | `updateAccountSyncState(id, now, lastArticleId)`，只更新同步字段 | **只有已入库条目**推进 `maxEntryId`；探测/首屏不推进 | `dbId(account.id, lastSeenId)` | 无 |
| 写标记 | 500 id/批 `editTag`，只返回确认 id | 500/批 `updateEntries`；仅 400+'starred' 才用 `toggleBookmark` 回退 | 每 id 一次 POST（并发 3），只返回确认 id | 本地 DB，全部确认 |
| token/鉴权 | `GReaderTokenStore`：ClientLogin 30 天，401 清 token 重登；Inoreader 用 OAuth2 Bearer，access token 按 `expires_in` 存 `GReaderTokenStore`（key=`inoreader:<clientId>:<email>`），refresh token 存 `CredentialVault`，401 清 access 后自动刷新；`withRetry` 2 次 | Basic（有密码）/ Token（无密码） | md5(user:password) | 无 |

**关键取舍**：GReader/Fever 首装限制只针对首装；Miniflux 首装限制是首装，但增量仍抓全部新条目（正确性优先，速度慢的原因）；GR「不抓已读正文」每次同步都生效。客户端自选批次大小的正文 API 失败要折半重试（`fetchItemsContentsResilient` / `nextShrunkPageLimit`），不整批丢弃。

### 乐观状态

- `diffs`（本地未提交，唯一驱动计数与行）、`remoteReads`/`remoteStars`（DB 已提交但服务端失败，分开防重复扣）；`DEBOUNCE_MS=5000`、`MAX_ATTEMPTS=5`、退避 5s→60s；缓存 `read_status_diffs.txt` 只持久化 diffs。
- `markRead`/`markStarred` 加入 `pendingStatusRegistry` 并 bump `readStatusTick`（单调），flush 后 bump `readStatusFlushedTick`；`flush()` 若正在 flush 则 await 同一 task（防对账读到旧视图）。diff 真实变化时把 id 记入 store 的 `changedIds`，`drainChangedIds()` 供列表只通知受影响行（避免整表重算 row key）。
- `clearAccount(accountId)` 用 `${accountId}$` 前缀（`dbId` 分隔符 `$`）。

---

## 4. UI 关键机制

- `ArticleListView`：`load()` 受 `disposed`/`isSyncing` 与 `paging`（`beginLoad`/双 seq/`orderKey`）护栏；`onSyncFirstBatch` 停转圈、`onSyncRows` 300ms 合并计数 delta + 带锚点 reload、`feedDataTick` 只刷徽标、`onSyncFinished` 最终 reload；同步 reload 在 `ScrollState != Idle` 时推迟到滚动停稳，与上下文切换竞争时放弃本次 tick。同步批次用 `load(..., rowsOnly=true)` 跳过 feeds/groups 查询（同步不改这些）；返回列表的 `onShown` 首次跳过、之后仅 rowsOnly。显示类设置靠行内 `@StorageProp` 自刷，只有排序变化才 `load()`。滚动标记**对齐 Android**（FlowPage.kt）：只在 unread + Idle，每次停稳重扫视口上方全部未读（纯函数 `collectScrollMarkIndices`，跳过已读行，稳态翻转集合与游标方案相同），**无游标、无 mark-once**——游标会让手动标未读的行永远免于滚动标记（用户报告的偏差）；过期的视口下标由 `setArticles` 的 `layoutGen`/`firstVisibleGen` 代数守卫挡住（替换后锚点 id 不变才接受 `firstVisibleIndex`，否则等 List 重报，`markScrolledArticles` 开头 `firstVisibleGen !== layoutGen` 直接返回）。**sweep 还必须过 `userScrolledSinceLayout` 门**：全量重扫没有 `MAX_SCROLL_MARK_STEP` 重锚兜底，被取消的切换前惯性滚动延迟投递的 `onScrollIndex(大 start)` 会从 onScrollIndex 正常分支被接受（gen 守卫挡不住，守卫释放后 gen=layoutGen），一次 Idle 即把视口以上整片误标；该标志在 `onDidScroll` 的 Dragging/Inertial 帧置位、`setArticles`/`beginContextSwitch` 清零，`markScrolledArticles` 未置位直接返回——只挡"无用户滚动的 settle"（程序性滚动、迟到惯性事件），快速甩动照常标记，漏掉的 settle 在重扫语义下自愈（下次停稳重扫上方）。
- `LazyForEach`/`ArticleDataSource`：追加用 `notifyAppended`、行级状态变用 `notifyKeysChanged`（key 镜像 diff），`onDataReloaded` 只出自 `replace()`（滚动热路径禁用，否则闪烁）；key 只含 id 后同 key 行靠行内 tick 重渲染，`notifyRowsChanged` 已删除（faqs-arkui-828：同 key 不重渲染，`notifyKeysChanged`/`notifyIdsChanged` 在 id-only key 下为 no-op，见 ArticleDataSource 头注释）；feed 图标下载完成靠 `feedIconTick` 行内刷新。单行乐观标记原地改元素、不再整表 replace；上/下篇 id 快照按加载缓存；显式 `cachedCount(8)`。
- 上/下篇传 `ReadingParam.listIds` 快照 + `neighborIdsFromList`，不查 DB 全表邻居。
- `ReadingView`：WebView 经 `ReaderBridgeHandler`（类，接口字面量 ArkTS 不接受）；`onInterceptRequest` 拦截 AVIF 虚拟 URL 与自定义字体 URL（字体精确 URL 校验）；正文先经 `HtmlSanitizer` 净化（去 script/事件属性/危险 URL/非白名单 iframe/SVG 动画/危险 CSS），`WebViewHtml` 注入 nonce CSP；WebView 关闭 fileAccess/domStorage、`MixedMode.None`、`onLoadIntercept` 仅放行 http(s)/about:blank/data:text/html；`loadData` 的 `baseUrl` 仅接受 http(s) `article.link`；翻页等 `onPageReady`（1300ms 兜底）。
- 导航按钮光影：内置应用标题栏按钮的“光影边框”是系统沉浸光感（HDS `TitleBarStyleOptions.systemMaterialEffect` 的底层是 ArkUI `systemMaterial`）。`common/NavBarMaterial.ets` 提供 `ImmersiveMaterial(ULTRA_THIN, interactive, lightEffect)`，`HeaderTitleRow` 的圆按钮统一 `.systemMaterial(...)`；能力不支持/越界时返回 undefined，保留原 backgroundColor+2vp 描边兜底。**系统只在 Navigation/NavDestination 标题栏与底部悬浮 TabBar 内渲染该材质**，因此所有设置/详情页已把自绘 header 迁到 `HdsNavDestination.titleBar`（`common/NavTitleBar.ets` 统一 66vp 栏高 + 主题底色 + `systemMaterialEffect`，`HeaderTitleRow` 用 `showActions:false`/`showAdd` 复用）；ArticleListView 非根页面同样走 titleBar（根页面 `hideTitleBar(true)` 保留 Index 的 HDS 栏）。按钮尺寸沿用设计稿：38vp 圆形热区 + 19vp 图标、`padTop 14/padBottom 4` 刚好占满 56vp 槽，再加 10vp `bottomBuilder`（必须是组件内 `@Builder` 方法）把栏高做成与根文章列表一致的 66vp；已有材质的按钮**不再画 border**（材质生效时 borderWidth 会被系统覆盖，低配/不支持时保留 surface 底色兜底）。阅读页 ReadingView 的沉浸浮动按钮（WebView 全屏、随滚动位移）拿不到系统材质：其滚动事件虽能通过 onWebScroll/JS 桥拿到，但 HDS 标题栏只接受 Scroller 驱动、无手动偏移接口。改为自绘近似光环 `readerNavButton`：保持 38vp 原按钮与外边距不变，填充半透明 surface（浅色 0.45、深色 0.75）、0.75vp 高光描边（浅色 onPrimary 白 0.95、深色 text 0.60）+ 宽而软的投影（radius 28、offsetY 18；浅色 text 5.5%、深色 bg 50%，主要落在下方，避免四周光晕）。模拟器与文章列表按钮同主题逐像素对比：直径 114px 一致，高光边 255 vs 254，填充 246/239/217 vs 248/239/213，蓝色主题下按钮下方 280→312 的亮度：列表 240/241/242/243/244，阅读 240/242/244/246/247，范围与近端强度一致；无按压效果。**坑：模块级 `@Builder function` 作为 `CustomBuilder` 传入（如 titleBar bottomBuilder）编译通过、运行即崩（`Cannot read property observeComponentCreation2 of undefined`）**——`list_notifications.py` 已加源码守卫禁止模块级 @Builder。
- 标题栏化后页面内的自绘遮罩（CenterMenuView/ConfirmDialogView）只能盖住标题栏以下的内容区；需要全屏遮罩的弹层一律用 `bindContentCover`（透明背景 + 220ms OPACITY + onWillDismiss）**绑在内容 Stack 上，不要绑 HdsNavDestination**——绑在目的页容器会让 HDS 标题栏自认为被覆盖、标题栏材质/返回按钮颜色做一次淡入淡出动画（文章列表绑在内容 Stack 上无此问题）；与 ArticleListView.menuCover 一致：Settings 的拉取条数/保留时间/清除缓存菜单与清文章确认、Accounts 的删除账号确认均已迁移。
- ArkUI 平台坑：key 不变时复用节点不刷新 `@Prop`；快照 List 留树（`Visibility.None`）避免 translate 绑定混淆；纯视觉覆盖层必须显式 `.hitTestBehavior(HitTestMode.None)`；`Image.syncLoad(true)` 禁用于网络 URL（APP_INPUT_BLOCK）；自定义组件需显式 100%×100%。
- **i18n**：面向用户的文案统一放在 `resources/base/element/string.json`（英文默认/兜底）与 `resources/zh_CN/element/string.json`（中文），代码经 `common/I18n.ets` 的 `t(key, a0..a3)` 解析（`getStringByNameSync`，无参字符串缓存）。`EntryAbility.onCreate` 与 `WorkSchedulerAbility.onWorkStart` 各自调 `initI18n(context)`（后台扩展是独立进程）；`onConfigurationUpdate` 调 `refreshI18n()` 清缓存。模块顶层常量/数组不要调用 `t()`（模块加载早于初始化），应存 key/`labelKey` 在渲染时解析（`FilterBarView`/`FontPickerView`/`ThemePalette`/`AccountEditorView` 选项）。本地化错误消息绝不能当控制流哨兵：用 `common/AppError.ets` 的 `errorWithCode`/`hasErrorCode`（`ERROR_CODE_NO_ACCOUNT`）；`dialogFailMessage` 仅特判内部英文 `'Unsupported'`。Hypium 下未初始化时 `t()` 返回资源 key，测试依赖 key 断言；需验证格式化参数时用 `setStringResolverForTest()` 并在用后重置。
- **Inoreader OAuth**：`AccountType.INOREADER` 由 `GoogleReaderSyncService` 处理（`SyncServiceFactory` 路由到 GReader；`GoogleReaderApi` 第四参 `GReaderOAuthOptions` 切到 Bearer 模式）。`rss/InoreaderOAuth.ets` 持有授权 URL 构造、回调解析、code 换 token、refresh、user-info；OAuth 模式不调用 `/reader/api/0/token`、所有 POST（edit-tag/items-contents/quickadd/mark-all-as-read）不带 `T=`，`Authorization: Bearer`。凭据 `RemoteCredentials` 增加可选字段 `oauthClientId/oauthClientSecret/oauthRefreshToken/oauthRedirectUri`（`CredentialVault.normalizeCredentials` 与 `CredentialCodec` 都要保留这些字段，否则读回丢失）。账号编辑页选 Inoreader 时只显示 Client ID/Secret/重定向地址 + 授权按钮：默认重定向 `https://localhost/oauth2redirect`（不会被真正访问），应用内 Web 组件 `onLoadIntercept` 拦截回调取 code；内嵌登录失败可“在浏览器中打开”后粘贴回调地址。授权成功后用 user-info 的 email 作为 `username`（同时决定 token 缓存 key），保存时 `validCredentials()` 强制 refresh + user-info 校验；refresh 响应若轮换 refresh token，经 `onRefreshToken` → `AccountRepository.updateOAuthRefreshToken()` 只重写 vault（不整行更新账号，避免覆盖同步游标）。Inoreader 的 `mark-all-as-read` `ts` 接受秒，沿用 GReader 秒换算；`stream/items/ids` 的 n 上限 1000 与 `ID_PAGE_SIZE` 一致。
- **触摸测试与自定义组件包装节点**：`HdsTabs` 在 `FilterBarView` 里只有 144vp 高，但作为**自定义组件**挂进 Stack 后，包装节点是 Stack 直接子节点 = 底部横带的**最上层节点**；其默认 `HitTestMode.Default` 让整个 144vp 带全宽阻塞下层 List（"hdstab 附近点击无效"的根因，胶囊外的行点不开），`HdsTabs` 自身的 `hitTestBehavior(HitTestMode.Transparent)` 救不了——阻塞由**最上层重叠节点**决定（ts-appendix-enums），必须在 `FilterBarView` **使用处**链 `.hitTestBehavior(HitTestMode.Transparent)`（ArticleListView，已加守卫）。胶囊内 tab 点击靠手势竞争裁决（faqs-arkui-component-1：并行链同类 onClick 最上层触发），不会误开背后文章。注意 `devecocli ui layout` 会**省略非交互容器节点**（包装节点、纯容器不出现在 dump 里），dump 看不到不代表不在触摸测试树；守卫检测的 smoke crash 检查会被设备上遗留的旧 jscrash 文件误报（模拟器无 root 删不掉，重跑即恢复），crash 归因先看文件时间戳与 versionCode。

---

## 5. 设置与主题

账号读缓存：`AccountRepository.active()` 缓存当前账号（按 activeAccountId 命中，add/update/remove/切换失效），`credentials()` 按 `accountId|securityKey` 短暂缓存解码结果（上限 16、TTL 30s，update/remove 清掉该账号项，`onBackground` 调 `clearCredentialCache` 清空明文凭据），避免每次 `listFeeds/listGroups/listArticles/articleCounts` 都重复 `getAccount`/凭据解码（Asset Store Kit，旧 DES 行首次读取自动迁移）；`RssRepository.doSync()` 在同步前从 DB 重新读一次账号，确保后台进程推进过的 `updateAt`/`lastArticleId` 游标不陈旧。同步元数据：GReader 订阅列表与两条 ID 流并发（同占 3 并发名额）、Fever groups/feeds/favicons 并发，三方元数据写库合并为批量 upsert；`ReadStatusStore.applyTo` 无 pending diff 时直接返回；All 视图 scoped/global counts 相同只查一次。

`SettingsStore.ets`：从 `preferences`（`readyou_settings`）逐项读取，`publishAppearance()` 发布除 `customFontPath` 外全部键；滑块 setter 即时更新 + 200ms 延迟落盘；列表行为 setter bump `listSettingsTick`。设置页覆盖列表样式（实时预览）、阅读样式（改 CSS 变量而非重载 HTML，避免白闪）、系统样式（字号缩放 0.8–1.4）、字体选择。

深色模式：`AppSettings.themeMode` 持久化（`0` 自动 / `1` 深色），旧布尔偏好 `darkMode` 仅在缺失 `themeMode` 时迁移（true→深色、false→自动）；`AppStorage('darkMode')` 是解析后的有效值，`AppStorage('systemDarkMode')` 由 `EntryAbility` 通过 `systemConfiguration.onColorModeUpdated`（主）+ `onConfigurationUpdate`/`onForeground` 兜底维护。自动模式调用 `setColorMode(COLOR_MODE_NOT_SET)` 跟随系统，深色强制 `COLOR_MODE_DARK`；`SystemStyleView` 用无图标弹出菜单（自动/深色）切换。

主题：`common/ThemePalette.ets` 定义 16 套预设（各含 dark）与 `themePrimary`/`themeSelectedBg`/`themeStar`/`themeLink`；调色板按**强调色色相升序**排列（暖灰→绯红→咖啡→橙黄→米黄→橄榄→淡绿→薄荷→松石→冰青→钢青→蓝→靛蓝→藕紫→品红→樱粉），蓝色为默认（索引 11），橙黄与蓝色为保留配色；`themeIndex` 写 Preferences + AppStorage，组件用 `@StorageProp('themeIndex')` 即时重绘（无需 tick），`WebViewStyle`/`HtmlBuilder` 以末尾可选参数透传。导航栏圆按钮底色中性、仅图标用高亮色；Toggle/图片查看器/系统菜单刻意不主题化。**`themeIndex` 按下标持久化，重排会漂移用户已选主题。**

---

## 6. 测试与 CI

- 31 个 `.test.ets`（约 289 项 `it`），`List.test.ets` 是聚合器：新增测试文件必须同时加 import 与调用；根 `.gitignore` 的 `/test/` 必须锚定。
- `./run_tests.sh`：ArkTS 单测 → 全文 fixture → `list_notifications.py` 源码守卫，输出 `RESULT: ALL PASSED`。MockKit 坑：`ArgumentMatchers.any()` 返回 undefined，用精确值；`mock.clear(obj)` 不用 `mock.clearAll()`；改被 mock 方法签名先全局搜测试中的 stub。
- 完整验证入口：`.opencode/skills/harmony-verify/scripts/verify.sh`（测试 + 全量 release 构建），规则见 `AGENTS.md` §3、命令见 `handoff.md` §3。
- CI：tag `harmonyos-*` 推送触发，`macos-latest`、`setup-ohos@v2`（26.0.0.821）、`fetch-depth: 0`；测试 → build → upload artifact → release notes（`git describe`/`git log --no-merges`）。
