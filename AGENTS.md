# AGENTS.md — AI 工具工作约束

本文件供 AI 工具修改本仓库时读取：只列**必须遵守的约束、不可破坏的不变量与提交前验证**。交接背景、构建环境、文件地图与检查清单见 `handoff.md`；功能展示见 `README.md`；技术细节见 `memory.md`。

## 0. 技能路由（新增需求 / bug 修改）

- 开始任何新增需求或 bug 修复前，先用 `skill` 加载 `.agents/skills/empirical-research`、`.agents/skills/design-principles`、`.agents/skills/project-goals`；纯文档或机械单行修改可跳过 `design-principles`。

## 1. 工作方式（不要自由发挥）

- 行为对齐 Android：有疑问查 `app/` 对应实现，不凭直觉设计；优先系统组件（`bindMenu`/`HdsTabs`/`Refresh` 等），除非明确要求自定义。
- 标记已读/星标乐观更新：UI 立即响应，服务端只用于纠正状态；同步期间未读徽标/计数实时刷新，不等整个 sync 完成。
- 真机行为以用户提供日志为准；本地可编译但不能安装/运行 HAP。
- 新增文字统一 `fs(15)`（随系统字号缩放）并走字体：标题 `fs(19)`、正文 `fs(15)`、描述 `fs(13)`、分组抬头 `fs(14)`，全部 `fontFamily(this.appFont())`；破坏性确认用应用内自建层，不用系统弹窗（不走 `appFont`/字号/主题）。

## 2. 不可破坏的不变量

**同步 / tick**：结束 tick 只由 `RssRepository.doSync()` 的 `finally` 发出（`syncAll()` 按账号单飞行），服务只发首批 tick；`syncActive` 用计数器（多账号同步可并发，最后一个结束才置 false），空态/“刷新中”按 `isAccountSyncing(当前账号)` 判断，`notifySyncFinal` 带账号 id、列表忽略非当前账号的结束信号；后台同步走 WorkScheduler 扩展进程，进入/每 5s 用 `isAppForeground` 判断（无心跳文件），同步前必须拿 DB `sync_lease`（130s 过期），服务循环用 `backgroundSyncAborted()` 协作中止；`UiReadySignal` 只发首批、不发 `syncFinishedTick`；行刷新走 `syncRowsTick`（每次提交必发、无节流），`feedDataTick` 800ms 节流只刷徽标；`doSync()` 先 `await readStatusStore.flush()` 再对账，pending id 不被服务端旧状态覆盖；ID 流截断则跳过该方向对账，GReader `ot` 只取正文不做状态权威，正文只抓未读+星标；Miniflux 仅已入库条目推进游标、增量正文不过滤状态；Fever 首装限制仅首装、ID 不可用回退全量；自选批次正文失败必须折半重试。

**状态 / 列表**：DB 已提交但服务端失败的标记放 `remoteReads`/`remoteStars`，不回写 `diffs`；`@Watch` tick 全用单调计数，不用 `Date.now()`；行 key 只含 id（`articleRowKey`）——key 变化即节点销毁重建，state 进 key 会让滚动标记重建磨砂栏后仍渲染的行、导航栏背景闪；已读/星标/图标视觉走行内 tick（`readStatusTick`/`rowsTick`/`feedIconTick`）+ `liveArticleFor`/`iconSrcFor` 实时回调原地重渲染，可变状态不得来自复用节点的 `@Prop` 副本；父 `@Watch` 改行读的共享结构（`applyTo` 重投影、重建 `iconSrcMap`）后必须在变更之后 `bumpTick('rowsTick')`——行的 tick 重渲染可能先于 `@Watch` 执行且该 tick 已消耗；列表侧一律原地改字段（禁止换数组元素，换元素断闭包），`setLocalRead/Starred` 与 `setArticles` 必须 `bumpTick('rowsTick')`；滚动标记已读对齐 Android（每次停稳重扫视口上方未读，`collectScrollMarkIndices`），**无游标**——游标会让手动标未读的行永远免于滚动标记；`setArticles` 用 `layoutGen`/`firstVisibleGen` 挡过期视口下标，sweep 另需 `userScrolledSinceLayout`（`onDidScroll` Dragging/Inertial 置位、`setArticles`/`beginContextSwitch` 清零）——无步长重锚兜底时迟到的大跳变 onScrollIndex 不得触发挥扫；`onDataReloaded` 只出自 `replace()`，行级变更用 `notifyKeysChanged`、追加用 `notifyAppended`，滚动路径禁止全量重载；上/下篇与范围标记按可见快照 index（`listIds`/`neighborIdsFromList`/`selectMarkDirectionIds`），不用 DB 全表或时间戳；抽屉数组用 `@Link` 不用 `@Prop`；`syncLoad(true)` 禁用于网络 URL；账号切换先清 articles、按稳定身份映射（`remapSelectionToAccount`）；`FilterBarView` 使用处必须 `.hitTestBehavior(HitTestMode.Transparent)`——自定义组件包装节点是底部横带最上层节点，默认 Default 会全宽阻塞下层 List（胶囊附近点击无效的根因），子组件内部的 Transparent 救不了包装层。

**数据 / 设置**：`dbId` 分隔符 `$`，账号清理前缀 `${accountId}$`；`themeIndex` 按下标持久化，`THEME_PALETTES` 按强调色色相升序排列（灰色在前，蓝色默认在索引 11），重排会漂移用户已选主题，改动须同步迁移或明确说明；外观模式 `themeMode` 持久化为 `0` 自动 / `1` 深色，旧布尔 `darkMode` 仅在缺失 `themeMode` 时迁移（true→深色、false→自动），`AppStorage('darkMode')` 只存解析后的有效值。

## 3. 提交前验证

- **每次代码/配置/资源修改后，必须编译并跑完整测试，循环修复直到构建成功且测试全部通过才可声明完成**；OpenCode 下用 `harmony-verify` skill，其他工具与脚本入口见 `handoff.md` §3。回复须给出验证证据；纯文档修改可豁免全量验证，但须检查交叉引用一致。守卫报错先怀疑全量重载回归，**不要删守卫**。
- **新增功能或发现 bug 回归，如有必要须同步补自动化测试（UI 相关可以忽略）**，与实现同一提交；纯逻辑抽纯函数写单测，`@Component` 接线类回归用 `testcases/list_notifications.py` 源码守卫。新增单测必须在 `harmony/entry/src/test/List.test.ets` 加 import 与调用；根 `.gitignore` 的 `/test/` 已锚定，勿改回未锚定。
- 构建自动递增 `AppScope/app.json5` 的 `versionCode`，**不要回退该文件**；构建/测试/CI 命令见 `handoff.md`。

## 4. 设备运行与 UI 截图

- 顺序固定：先 `devecocli build` 成功，再 `devecocli run --skip-build` 启动；输出 `Smoke: PASS` 即安装 + 冷启动通过，可作为运行期 Smoke test 的证据。
- 先 `devecocli device list` 确认设备；单设备自动选择，多设备用 `question` 让用户选择或传 `--device <serial>`。真机优先。
- UI 操作与取证（可脚本化）：`devecocli ui click <x> <y>`、`devecocli ui swipe <x1> <y1> <x2> <y2>`、`devecocli ui layout --format json`（dump 组件 bounds 排查布局/残留问题）、`devecocli ui screenshot --path <file>`（路径不可复用，已存在会报错，用新文件名）。
- 截图裁剪排查用 `ffmpeg -vf "crop=W:H:X:Y"`；不要用 `sips -c`（按中心裁剪，`--cropOffset` 语义与预期不符，易误判区域）。
- 运行日志：`devecocli log --bundle-name me.ash.reader.harmony --from 10m --tail N`。
