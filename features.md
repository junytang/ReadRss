# Android / HarmonyOS 功能差异清单

对比对象：`app/`（Android 原版 ReadYou）与 `harmony/`（HarmonyOS 移植）。

说明：Android 本身也没有的能力（如界面内翻译、生物识别锁、文章多选批量）不计入“缺失”。
按日常使用影响排序。

## P0：日常核心功能缺口

1. **接收其他应用分享的链接去订阅**：鸿蒙 `module.json5` 只有桌面入口，没有 share/view skills；Android 支持 URL、RSS/Atom/JSON 文件、文本自动进入订阅流程。
2. **订阅管理细节**：鸿蒙只能改名/移动分组；缺“修改 Feed URL、重新加载图标、分组重命名/删除 UI（service 有方法无调用）、分组预设（通知/全文/浏览器）、单源预设（通知/全文/浏览器）、清空该源文章”。
3. **浏览器/打开原链接策略**：Android 可选自动 Custom Tabs、默认浏览器、指定浏览器、每次询问，且列表菜单可直接“打开原链接”；鸿蒙仅在阅读页 more 菜单能打开，且无策略设置。

## P1：外观与阅读体验

4. **语言与关于**：Android 有 41 种界面语言、更新检查、GitHub/Telegram/赞助/开源许可、崩溃报告页；鸿蒙没有语言选择、更新检查、许可页、崩溃报告（只有版本号与 fork 声明）。

## P2：平台集成与安全

5. **桌面卡片**：Android 有“文章列表卡片 + 单文章卡片 + 配置页 + 随同步更新”；鸿蒙完全没有 FormExtension/widget。
6. **客户端证书**：鸿蒙账号里存了 alias，但 HTTP 请求从未使用；Android 通过 KeyChain 真实建立 TLS 客户端证书。
7. **偏好备份/恢复**：Android 支持把 DataStore 偏好导出/导入 JSON；鸿蒙无导出入口。
8. **疑难解答**：Android 有同步错误日志列表、WorkManager 任务状态、Bug 报告入口；鸿蒙只有“清缓存 / 清文章”两个维护项。

## 已实现但“入口未接通”的潜在低垂果实

- 独立订阅页 + 内置推荐源（`SubscribeView` / `suggestedFeeds`）已写好但 `openSubscribe()` 从未调用。
- 推送文章列表 `ROUTE_FLOW` 路由已写但无人跳转。
- 分组重命名/删除、按源/按组标记已读等 service 方法已实现，缺 UI 调用。

## 鸿蒙反超 Android 的部分（供参考）

- 原生 **Miniflux** 支持（Android 主线没有）。
- 16 套手工调校的阅读配色（按强调色色相排序）。
- 平板/折叠屏分栏阅读、可拖拽分栏宽度。
- HDS 沉浸光感标题栏与系统一致的导航按钮效果。
