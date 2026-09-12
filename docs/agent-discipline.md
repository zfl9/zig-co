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

## 有用知识沉淀纪律

- 机制级确认的结论（liveness 定律、extra 卫生、forensics 打法等）必须记 `.md`
  （见 `docs/sessions/2026-09-07-zpass-liveness-laws.md`），避免重推重踩。
- TEMP 调试打印（`z-tmp*`）破案后必删；报案时贴“症状→抓手”而非原始 log 堆砌。
- Zig 语法坑：块体 `for` 后禁 `;`（单语句体 `for ... if ... {};` 才可）；`z_*` tag 用引号形式
 （`.@"z_call"`）；Ref 编码 bit31＝1 即指令号（先算术解码，勿猜）。
