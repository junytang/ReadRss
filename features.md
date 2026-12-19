# Android / HarmonyOS 功能差异清单

对比对象：`app/`（Android 原版 ReadYou）与 `harmony/`（HarmonyOS 移植）。

说明：Android 本身也没有的能力（如界面内翻译、生物识别锁、文章多选批量）不计入“缺失”。
按日常使用影响排序。

## P0：日常核心功能缺口

1. **后台 / 定时同步**：完全缺失。Android 用 WorkManager 做周期同步（15min–1day）、仅 Wi-Fi、仅充电、启动同步；鸿蒙只有“启动时同步 + 下拉刷新 + 加账号后同步”，App 不在前台不会同步。
2. **每账号同步设置**：`syncInterval/syncOnStart/syncOnlyOnWiFi/syncOnlyWhenCharging/keepArchived/syncBlockList` 在模型和 DB 里都有，但无 UI、无执行逻辑；清理文章只用全局 `keepArticleDays`。
3. **通知完善**：鸿蒙只在同步时发一条普通文本通知；缺 `requestEnableNotification` 权限申请、总开关/按源开关、点击通知打开对应文章、通知分组与渠道。
4. **接收其他应用分享的链接去订阅**：鸿蒙 `module.json5` 只有桌面入口，没有 share/view skills；Android 支持 URL、RSS/Atom/JSON 文件、文本自动进入订阅流程。
5. **订阅管理细节**：鸿蒙只能改名/移动分组；缺“修改 Feed URL、重新加载图标、分组重命名/删除 UI（service 有方法无调用）、分组预设（通知/全文/浏览器）、单源预设（通知/全文/浏览器）、清空该源文章”。
6. **列表“下拉到底：加载下一篇 / 标记本组已读并下一篇”**：Android `pullToLoadNextFeed` 有；鸿蒙没有。
7. **浏览器/打开原链接策略**：Android 可选自动 Custom Tabs、默认浏览器、指定浏览器、每次询问，且列表菜单可直接“打开原链接”；鸿蒙仅在阅读页 more 菜单能打开，且无策略设置。
8. **阅读页底部操作栏**：Android 有上/下篇按钮、手动标记已读/未读、TTS 朗读；鸿蒙只有下拉/上拉翻篇 + more 菜单（可星标/打开浏览器/复制/分享），不能手动改已读状态。

## P1：外观与阅读体验

9. **阅读位置持久化**：Android 至少用 `rememberSaveable` 保存当前滚动位置；鸿蒙退出阅读页即丢失位置（两者都没做“按文章持久化到 DB”）。
10. **外观增强**：Android 有 AMOLED 纯黑、跟随系统深色/自动、壁纸动态取色（Material You）；鸿蒙是 16 套固定调色板 + 手动深色开关（无纯黑、无跟随系统自动、无壁纸取色）。
11. **阅读样式**：鸿蒙已有字号/边距/行距/字距/对齐，但缺：阅读主题预设（Reeder/Paper/Custom）、标题字号/加粗/大写/对齐、正文加粗、图片圆角与最大宽度、自动隐藏工具栏、下拉翻篇开关、渲染器选择（WebView / 原生渲染）。
12. **语言与关于**：Android 有 41 种界面语言、更新检查、GitHub/Telegram/赞助/开源许可、崩溃报告页；鸿蒙没有语言选择、更新检查、许可页、崩溃报告（只有版本号与 fork 声明）。
13. **交互初始状态**：Android 可设初始页面（Feeds/Flow）与初始过滤（未读/星标/全部）、隐藏空分组；鸿蒙固定从“未读文章”开始、空分组仍显示。
14. **分享内容格式**：Android 可选“仅链接 / 标题+链接”；鸿蒙固定分享链接。
15. **搜索**：鸿蒙是 `LIKE` 匹配标题/摘要/正文（与 Android 基本同级，无 FTS 排名，不算硬缺口）。

## P2：平台集成与安全

16. **桌面卡片**：Android 有“文章列表卡片 + 单文章卡片 + 配置页 + 随同步更新”；鸿蒙完全没有 FormExtension/widget。
17. **客户端证书**：鸿蒙账号里存了 alias，但 HTTP 请求从未使用；Android 通过 KeyChain 真实建立 TLS 客户端证书。
18. **偏好备份/恢复**：Android 支持把 DataStore 偏好导出/导入 JSON；鸿蒙无导出入口。
19. **疑难解答**：Android 有同步错误日志列表、WorkManager 任务状态、Bug 报告入口；鸿蒙只有“清缓存 / 清文章”两个维护项。

## 已实现但“入口未接通”的潜在低垂果实

- 独立订阅页 + 内置推荐源（`SubscribeView` / `suggestedFeeds`）已写好但 `openSubscribe()` 从未调用。
- 推送文章列表 `ROUTE_FLOW` 路由已写但无人跳转。
- 分组重命名/删除、按源/按组标记已读等 service 方法已实现，缺 UI 调用。
- 通知已有发送逻辑，补权限申请、开关和点击路由即可接近 Android。

## 鸿蒙反超 Android 的部分（供参考）

- 原生 **Miniflux** 支持（Android 主线没有）。
- 16 套手工调校的阅读配色（按强调色色相排序）。
- 平板/折叠屏分栏阅读、可拖拽分栏宽度。
- HDS 沉浸光感标题栏与系统一致的导航按钮效果。
