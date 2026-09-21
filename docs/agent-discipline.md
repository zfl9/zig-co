# Agent 工作纪律（2026-09-07，用户指令沉淀）

> 违反 ⟹ 直接返工。除“方案选择／方向讨论”外一切无需授权，直接执行＋必要记档。

1. **禁 `/tmp`**：一律 `work/tmp`（`work/tmp|log|run` 已 ignore）。
   有价值的 test case／文件必须进非 ignore 目录（如 `tests-probe/`），不许丢在被
   ignore 的目录里。
2. **禁手造 `zig` 命令**（`ast-check` 这种无副作用的除外）：一律 `work/*.sh`
   现有基础设施（缓存隔离、坑已填平）。脚本自带重定向控制，无需手动再重定向。
3. **编辑后三连**：`git diff` 自审（确认代码逻辑 OK）→ `ast-check`（排低级问题）
   → 再 build。批量标识符重命名**禁止 `sed -i`**／随手脚本替换：走
   `work/tools/rename-identifiers.py`（词边界＋双向字节等价证明＋原子写，见 `conventions.md` §2.5）。
4. **无需授权**：除方案选择、方向讨论等重要议题，其他直接执行；必要时记档
   （方便回溯），无需请示。
5. **禁魔术值／禁补丁式修复**：架构正确优雅，bug 根治；考虑 port 到新版本 zig
   的 friendly 程度（逻辑收敛到 `z_lower` 内部，AstGen/ZIR/Sema/AIR/CodeGen 只做
   最小必要改动）。
6. **善用 zig debug 选项**（`zig build-exe --help` 可查）：`--verbose-air`、
   `--verbose-llvm-ir`、`--debug-log [scope]`（常用 scope：`liveness`、`z_lower`）。
7. **一次 bash 只用一种任务**：`build` / `run-*` / `ast-check` / `git`／文件操作**不得串联**
   （不写 `A && B`、`A; B`、`A | tail`）。管道的 rc 是末段命令的 rc，`&&` 守卫会静默失效
   （2026-09-13 实例：`build.sh | tail -n2 && run-bug.sh` —— 构建失败仍继续跑，据此误判）。
   每步单独调用、以脚本自身摘要（`BUILD OK` / `==== <suite> summary ====`）判成败；
   查历史去 `work/log/`，不把输出管进 `tail/grep`。
   **2026-09-17 实例（commit/push）**：把 `git commit -F - <<'MSG' … MSG` 与 `git push` 串进一条 `&&` 链 ✗
   —— 这本身已违反本条 ✓（commit 与 push **应当分开调用** ✓）。
   当时它报 `Could not read from remote repository` ✗，我一度归因于“heredoc 占掉 stdin” ✗——
   **该推测已被否证 ✗**：随后两次**独立且无 heredoc** 的 `git push` 同样失败 ✗，而**原命令重试即成功** ✓
   ⇒ 真相是**推送在该链路下间歇失败** ✗（`git ls-remote` 只读访问始终正常 ✓；同一分钟里失败与成功交替 ✓）。
   ⇒ 运维结论 ✓：**推送失败先单独重试一次** ✓，再怀疑网络/权限；**不要**为它发明机制 ✗，
   更**不要**把未证实的机制写进文档 ✗（本条即为此自警 ✓）。

## 有用知识沉淀纪律

- 机制级确认的结论（liveness 定律、extra 卫生、forensics 打法等）必须记 `.md`
  （见 `docs/sessions/2026-09-07-zpass-liveness-laws.md`），避免重推重踩。
- TEMP 调试打印（`z-tmp*`）破案后必删；报案时贴“症状→抓手”而非原始 log 堆砌。
- Zig 语法坑：块体 `for` 后禁 `;`（单语句体 `for ... if ... {};` 才可）；`z_*` tag 用引号形式
 （`.@"z_call"`）；Ref 编码 bit31＝1 即指令号（先算术解码，勿猜）。

## 回退纪律（2026-09-21 命中一次 ✗，已自警 ✓）

- 用 `git checkout -- <file>` 回退**故障注入**之前，必须先把**落地代码提交** ✓ ——
  本轮在**未提交**状态下回退，把刚写好的 11 处护栏一并抹掉 ✗（指纹从 `054365b3…` 掉回 `d2fea655…` ✓，
  两个数字都来自内容戳 ✓）。
- 改正 ✓：逐字**重做同一编辑** ✓，并以**内容指纹**自证重做精确 ✓（重建后指纹回到 `054365b3…` ✓
  ⇒ 与注入前逐字节一致 ✓，故注入实验的证据仍然有效 ✓）。
- 结论 ✓：`git checkout --` 只能回退**已提交**的树 ✓；对未提交改动一律用 `edit` 做反向编辑 ✓。
