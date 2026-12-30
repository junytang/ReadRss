# handoff.md — ReadYou HarmonyOS 移植接手手册

面向新接手的 AI / 开发者：本文件收纳全部交接上下文（范围、环境、架构、文件地图、检查清单）。**AI 工具改动前另读 `AGENTS.md`**——那里只列必须遵守的工作约束、不可破坏的不变量与验证纪律；架构细节与协议对照查 `memory.md`；功能展示见 `README.md`。

## 1. 范围与分支

- Android 原工程（`app/`、`gradle/` 等）保持原样，禁止改动；所有移植代码在 `harmony/`，可独立用 DevEco Studio 打开。
- 分支 `main`；提交历史与工作树以 `git log` / `git status` 为准。

## 2. 用户硬性要求（背景与原因）

下列要求的权威表述在 `AGENTS.md` §2，这里补充「为什么」，避免凭直觉改坏：

1. **行为对齐 Android**：有疑问查 `app/` 对应实现。Android 用 Room PagingSource / `itemSnapshotList`，列表刷新与邻居选择都基于可见快照。
2. **优先系统组件**（`bindMenu`、`HdsTabs`、`Refresh` 等），除非明确要求自定义；例外见第 6 条的破坏性确认。
3. **标记已读/星标乐观更新**：UI 立即响应，服务端只用于纠正状态（`diffs` 同时驱动计数与行）。
4. 同步期间**未读徽标/计数实时刷新**，不等整个 sync 完成（`syncRowsTick` 无节流刷列表，`feedDataTick` 800ms 节流刷徽标）。
5. 真机行为以用户提供日志为准；本地可编译但不能安装/运行 HAP（unsigned 产物需配签名）。
6. 新增文字统一 `fs(15)`（随系统字号缩放）并走字体：标题 `fs(19)`、正文 `fs(15)`、描述 `fs(13)`、分组抬头 `fs(14)`，全部 `fontFamily(this.appFont())`。系统弹窗（`showAlertDialog`/`AlertDialog.show`）不走 `appFont`/字号/主题，因此破坏性确认一律用应用内自建层（scrim + 82% 卡片 + `-topInset/2` + 缩放 0.92 / 220ms，标题 fs(18)、说明 fs(14)、按钮 fs(15)，确认用 `DANGER_COLOR`）；该形态已在 FeedEditDialog / AccountsView / SettingsView 复用。

## 3. 环境与验证

每次功能实现或 bug 修改后都要按本节跑两步：**编译**（在 `harmony/` 下执行 `assembleHap`）→ **测试**（仓库根执行 `./run_tests.sh`），全绿才算完成。OpenCode 下可调用 `harmony-verify` skill；任何工具都可直接执行 `bash .opencode/skills/harmony-verify/scripts/verify.sh`（自动定位仓库根，依次跑测试与 release 构建，默认全量重编）。

### 构建配置

| 文件 | 当前值 / 作用 |
|---|---|
| `harmony/build-profile.json5` | `signingConfigs: []`（unsigned）；product `default`：`compatibleSdkVersion` / `targetSdkVersion = "26.0.0"`，`runtimeOS = "HarmonyOS"`；buildMode `debug`/`release`。 |
| `harmony/oh-package.json5` | `modelVersion = "7.0.0"`，`name = readyou-harmony`，无 ohpm 依赖（只用系统 Kit）。 |
| `harmony/AppScope/app.json5` | `bundleName = me.ash.reader.harmony`，`versionCode` 每次构建自动 +1；`versionName` 随发布维护，不在文档固定。 |
| `harmony/entry/src/main/module.json5` | entry 模块，`deviceTypes = phone/tablet/2in1`；仅 `ohos.permission.INTERNET`（**无通知权限声明**）；ability `EntryAbility`。 |
| `harmony/entry/build-profile.json5` | `apiType = stageMode`，release 混淆开启，`artifactName = ReadRss`。 |
| `harmony/hvigorfile.ts` | 每次构建执行 `bumpBuildNumber()`：改 `app.json5` 的 `versionCode` +1（失败静默）。**不要回退版本改动**。 |
| `harmony/entry/hvigorfile.ts` | 纯 `hapTasks`，无副作用。 |

### 构建命令（在 `harmony/` 下）

```
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
  --mode module -p product=default -p buildMode=release assembleHap \
  --analyze=normal --parallel
```

产物 `harmony/entry/build/default/outputs/default/ReadRss-unsigned.hap`（CI 同名）；上面是**验证用全量命令**，不加 `--incremental`/`--daemon` 以免缓存造成假绿；本地快速迭代可自行加这两个参数，但不作为通过依据。本地 DevEco：`/Applications/DevEco-Studio.app`，SDK API 26（`26.0.1.120`）。

### 测试

- `./run_tests.sh`：删结果文件 → `--stop-daemon` → `hvigorw --no-daemon ... debug test` → 检查 `Tests run:`/`Failure:`/`Error:` → `python3 verify.py`（testcases/ 全文 fixture）→ `testcases/list_notifications.py`（列表通知纪律源码守卫）。CI 用不同判据 `result=Failed|result=Error`。
- 31 个 `.test.ets`、约 289 项 `it`；`List.test.ets` 是聚合器（30 import + 30 调用），**新增文件必须两处都加**。根 `.gitignore` 的 `/test/` 必须锚定（未锚定曾吞掉 `harmony/entry/src/test/`，导致新测试没进提交、CI 编译失败），新增测试用 `git add -f` 或确认未被忽略。
- 新增功能或 bug 回归按需同步补测试（纯逻辑必补，UI 相关可豁免）：纯逻辑抽到 `model/`、`rss/` 的纯函数写 Hypium 单测；`@Component` struct 的接线回归（如 LazyForEach 全量重载闪烁）单测无法实例化，用 `testcases/list_notifications.py` 源码守卫，且先做「红验证」（故意注入回归确认守卫能抓）再信任。
- MockKit 陷阱、CI 细节与测试技巧见 `memory.md` §6。

### CI

- `.github/workflows/build_harmonyos.yml`：push tag `harmonyos-*` 触发；`macos-latest`（预览器测试需 GUI）；`ErBWs/setup-ohos@v2` 版本 `26.0.0.821`；checkout `fetch-depth: 0`（release notes 需要 tag 历史）；测试 + fixture → build → upload artifact → `softprops/action-gh-release@v2`，notes 用 `git describe --match 'harmonyos-*'` 找上一个 tag、`git log --no-merges` 生成，写入 `release_notes.md` 作 `body_path`。

## 4. 启动初始化与导航（架构上下文）

### 启动初始化（EntryAbility）

`onWindowStageCreate()` 用 `Promise.all([windowReady, uiReady])` gate `loadContent('pages/Index')`：

- **windowReady**：`applySafeArea`（`densityDPI/160`，fallback 28/16/800）→ 全屏透明系统栏 → 注册 `avoidAreaChange`；发布 `topInset`、`bottomInset`、`windowHeightVp`（同时写入 `WindowInsets` 静态值）。
- **uiReady**：`startupInit()`（`common/StartupInit.ets` 纯函数：`database.init` 与 `settingsStore.init` 经 `Promise.all` 并行，二者完成后才 `readStatusStore.init`——待提交 diff 在首屏查询前恢复）→ 读初始系统深浅色并按 `themeMode`（自动=跟随系统/`COLOR_MODE_NOT_SET`，深色=`COLOR_MODE_DARK`）调用 `setColorMode`（在 `loadContent` 前，避免字体抖动）→ `accountRepository.ensureDefault()` → 发布 `darkMode`、`themeMode`、`systemDarkMode`、`activeAccountId`、`firstRunTick`、`currentFilter = unread`。
- **finishDeferredInit**（`loadContent` 之后）：`gReaderTokenStore.init` → 创建 15 个 tick/状态键（全 `setOrCreate`，tick 键为 `setOrCreate(n,0)`）→ 异步 `cleanExpiredArticles(keepArticleDays)` → **仅当 `!isFirstRun() && syncOnLaunch`** 触发启动同步（首装由 `Index` 的首次引导建账号）。
- 自定义字体在 `Index.aboutToAppear()` 用本页 `UIContext` 注册（`FontManager.register` + `setSystemFamily`），不在 EntryAbility（窗口上下文无绑定页面）。
- `AppStorage` 键：`topInset`/`bottomInset`/`windowHeightVp`、`darkMode`/`themeMode`/`systemDarkMode`/`activeAccountId`/`firstRunTick`/`currentFilter`、`accountSwitchTick`/`feedDataTick`/`syncFirstBatchTick`/`syncRowsTick`/`syncFinishedTick`/`navBackTick`/`fontDataTick`/`listSettingsTick`/`readStatusTick`/`readStatusFlushedTick`/`rowsTick`/`feedIconTick`/`splitReaderBackTick`/`splitReaderMoreTick`/`splitReaderActive`/`splitPaneWidth`。

### 导航与视图

- `common/Constants.ets` 的 10 个路由（`FlowPage`/`ReadingPage`/`SettingsPage`/`SubscribePage`/`AccountsPage`/`AccountEditorPage`/`ArticleListStylePage`/`ReaderStylePage`/`FontPickerPage`/`SystemStylePage`）在 `pages/Index.ets` 的 `pageMap()` 映射；根 `ArticleListView({isRoot:true})`。
- `NavigationService.ets` 导出全局 `navStack: NavPathStack` 与 `openFlow`/`openArticle(id,scope?,listIds?)`/`openSettings`/`openSubscribe`/`openAccounts`/`openArticleListStyle`/`openReaderStyle`/`openSystemStyle`/`openFontPicker`/`openAccountEditor`/`goBack`（`goBack` 同时 bump `navBackTick`）。
- 14 个 `@Component`（`components/`）+ `Index`：`ArticleListView`（列表与订阅抽屉宿主）、`ArticleRowView`（共享行布局）、`FeedListView`（受控抽屉）、`FeedEditDialog`（订阅源编辑）、`CenterMenuView`（共享居中菜单）、`FilterBarView`（`HdsTabs` 底栏）、`ReadingView`（WebView）、`ReaderImageViewer`、`SettingsView`、`ArticleListStyleView`/`ReaderStyleView`/`SystemStyleView`、`FontPickerView`、`SubscribeView`、`AccountsView`/`AccountEditorView`。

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
| `harmony/entry/src/main/ets/common/StartupInit.ets` | 启动初始化编排纯函数：db/settings 并行 → readStatus（EntryAbility 委托） |
| `harmony/entry/src/main/ets/model/` | 纯函数助手：账号映射、feed 显示规范化、行 key、列表行投影（`FeedListRows.buildFeedListRows`）、时间解析、远程状态、标记方向 |
| `harmony/entry/src/main/ets/entryability/EntryAbility.ets` | 委托 `startupInit()` 初始化 DB/偏好/缓存、发布 AppStorage tick 与安全区 |

方法级细节（Database keyset SQL、同步服务对照、UI 关键机制、主题与测试）见 `memory.md`。

## 6. 接手检查清单

1. **改同步**：先确认 tick 归属（final 只在 `doSync` finally、`UiReadySignal` 只发首批、行刷新无节流）、flush 顺序、pending 保护、截断处理、失败折半。
2. **改列表**：先确认 `loadSeq`/`pageLoadSeq`/`orderKey`/`suppressScrollMark` 不被破坏，key 含读/星，通知类型（`onDataReloaded` / `notifyKeysChanged` / `notifyAppended`）与换锚逻辑。
3. **改协议**：核对首装 vs 增量、游标推进条件、正文范围、对账时机；用 parity 测试验证跨协议一致。
4. **改 UI / 主题**：确认 `appFont` + `fs`、应用内确认层、主题色绑定、`syncLoad` 网络兜底、受控组件用 `@Link`。
5. **改文档 / 测试**：同步更新 `AGENTS.md`（约束）、`handoff.md`（上下文/环境/检查清单）、`README.md`（展示）、`memory.md`（细节）、`List.test.ets`（注册）。

## 7. 文档导航

| 文档 | 定位 |
|---|---|
| `README.md` | → 符号链接到 `harmony/README.md`，GitHub 首页功能展示。 |
| `handoff.md` | 本文件：接手手册（范围、环境、架构上下文、文件地图、检查清单）。 |
| `AGENTS.md` | AI 工具工作约束：必须遵守的规则、不变量与验证纪律（改动前读，保持精简）。 |
| `memory.md` | 深入技术记忆（数据层、协议对照、同步机制、UI 关键机制、设置、测试/CI 细节）。 |
