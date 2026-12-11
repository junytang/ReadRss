---
name: Harmony Verify
description: Use after any code/config/resource change in this HarmonyOS repo — compile (assembleHap) and run the full test suite (run_tests.sh) until both pass. Covers failure triage, versionCode handling, and test registration. 每次代码修改后必须执行本技能完成编译与测试验证。
---

## 工作流程

在仓库任意位置执行一键脚本（全量测试 + release 构建，任一步失败即非 0 退出）：

```sh
bash .opencode/skills/harmony-verify/scripts/verify.sh
```

脚本默认全量重编、`no-daemon` 以保证验证可信。也可分开执行：测试 `./run_tests.sh`；构建命令见 `handoff.md` §3。

## 完成标准（全部满足才算完成）

- 测试输出 `RESULT: ALL PASSED`，并有 `Tests run:` 计数行、无 `Failure:`/`Error:`。
- 构建输出 `BUILD SUCCESSFUL`。
- 回复中贴出上述两行（含测试计数）作为证据，不要只口头宣称通过。

## 失败处理循环

改一处 → 重跑失败项 → 全部通过后再跑一次完整验证；不要在红状态下结束任务。

- **编译错误**：先修编译，再谈测试。
- **单测失败**：先区分真回归与测试失配。改了被 mock 的方法签名时，先全局搜测试中的 stub（MockKit 按实参个数匹配；`ArgumentMatchers.any()` 不可靠，用精确值或 `anyString`）。补测与注册规则见 `AGENTS.md` §3、`handoff.md` §3。
- **守卫失败**：先怀疑引入了全量重载（`replace()` 误用），按通知纪律修接线（追加 `notifyAppended`、已知行 `notifyKeysChanged`）；**不要删或弱化守卫**。
- **构建怪异/缓存可疑**：`verify.sh` 默认已全量重编 + `no-daemon`，无需再去掉 `--incremental`；本地手动快速迭代可加 `--incremental --daemon`，但不作为完成依据。hvigor daemon 异常时先停 daemon 再重跑（测试侧 `run_tests.sh` 已处理）。
- **fixture 失败**：检查解析/选择逻辑变更是否影响既有用例，金标用例不随意改期望。

## 注意事项

- 构建会自动递增 `AppScope/app.json5` 的 `versionCode`（测试 + release 各一次），这是预期脏文件：不要回退；分主题提交时单独成一个 chore 提交。
- 本地只能编译，不能安装/运行 HAP；真机行为以用户提供日志为准。
- 纯文档（`.md`）修改可豁免全量验证，但要检查交叉引用是否一致（路径、章节号）；代码、配置、资源改动一律全量验证。
