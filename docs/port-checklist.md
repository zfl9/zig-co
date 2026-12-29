# z-dialect port checklist（上游拉取静默假设防线）

> 地位：每次 pull/rebase 上游 tag 必走。本档只记拉取流程、静默假设与人工检查项；逐文件差异账本、
> 改动面、风险点与精读顺序归 `docs/fork-divergence.md`，这里不复制。

1. **新增 Air tag**：`git diff <old> <new> -- src/Air.zig` 看 Tag 枚举增量→逐一对
   `grep -rn "else =>" src/z_lowering` 定级：fail-closed（reject/false/null/ok=false）
   通过；fail-open（空体跳过且下游没有 gate 检查）必须改为显式 reject。
2. **Data/extra 布局**：diff `Air.Inst.Data` 联合＋各 `extraData` 结构→复核 walker
   `visit/extra` 分支、`bodyOf`、`pay+N` 偏移。Index/Ref 改 tag 类型时顶层
   comptime pin 先爆，仍需人肉确认新布局语义。
3. **emit 侧的 else-drop**：`grep -rn "else => {}," src/z_lowering` 的每处命中逐一定级 ——
   fail-closed（reject／false／null／ok=false）通过；fail-open（空体跳过且下游没有 gate 检查）
   必须改为显式 reject。发射主开关对未列出的标签由 `TagSets.non_register` ＋
   由 `check-tag-placement.py` 检查：集合内每个标签要么有专属臂、要么在拒降名列表里，缺一即 FAIL。
4. **resolveValue 语义**：diff `Sema.zig resolveValue` 系——七处 `sema_mut`
   调用依赖其"失败可转拒绝"语义；上游若改其错误发射/缓存行为，重估三处
   const-shadow 例外。
5. **命名与 z 元素**：拉取 diff 中的 z 新增、跨模块 z 符号与 lowering facade API 需符合
   `docs/conventions.md` §8.11；机械重命名走 `work/rename-identifiers.py` 并按 §8.10 验证。
6. **上游零删除复核**：`git diff <old> <new> -- src/ lib/std/` 逐 hunk 看——本仓只允许新增；
   出现删除行时必须能证明那是上游吸收了我们先前的 z 改动，否则视为移植风险。
   配套在册核对：`tokenizer.zig` 关键字表、`BuiltinFn.zig` 的 `@frame`/`@Frame`/
   `@frameAddress`、`primitives.zig` 的 `anyframe`。
7. **收尾**：照既有纪律全矩阵双绿后合入（Debug＋ReleaseFast reject 集 diff 全同）。
8. **顶层布局**：按 `docs/conventions.md` §1 的让位规则处理 `.github-upstream/`、`README-upstream.md`
   与就地修改条目；pull 后运行 `work/fetch-upstream-baseline.sh --check`、`work/fetch-upstream-baseline.sh`
   与 `work/gates/check-repo-layout.py`。
9. **零位 switch 操作数**：带 `continue` 的 switch 把操作数强制留在运行期，而 0.15.2 的 Sema 只拦
   comptime-only 类型（`operand of switch loop has comptime-only type`），零位运行期类型（`void`、
   `u0`、单变体 enum）照样以 `loop_switch_br` 到后端；`airSwitchBr` 的 jump table 规划却假定操作数有
   运行位、且 case 列表非空（tag 白名单的 `else => unreachable`、`lowerValue` 走到
   `Builder.intType(0)`、`switchCaseItemRange` 的 `min.?`）。上游自 0.16.0 起在 Sema 按
   `onePossibleValue` 把这种操作数折叠成 `loop`/`block`（`continue` 发射 `repeat`），
   `switchCaseItemRange` 同时改返回 `?[2]Value`。该形状现收在 `tests-bug/void-switch-ordinary.zig`
   （已从 `tests-probe/` 移入）；拉到上游形状后转正为 `tests/`，并复核 lowering pass 的零位 loop
   switch 折叠是否已冗余（先看 `singleValueRef` 的调用点：它同时覆盖 zfn 体内非 comptime 的零位
   ref）。
10. **`zcall` 纯尾判据的静默假设**：形状判据（`AstGen.fnDeclInner` +
    `zTailIntervalIsBookkeeping`）把三件上游行为当事实用，任一件变了都要重估；机制、发射点普查与
    “为什么不用每函数 ZIR 列表/结构化路径”的记录在站点内联讨论档的「簿记表的边界」与「为什么读
    全局指令表」两节（`discussions/2026-12-08-zcall-site-inline.md` §10.13、§10.14）。
    * `callExpr` 先占 call 槽、再把每个实参发进**自己的 sub-block**；`tail_pos` 取在 `callExpr` 返回
      之后，所以实参前缀在区间之外。核对：`git diff <old> <new> -- lib/std/zig/AstGen.zig`，看
      `fn callExpr` 里占槽与 `arg_block` 的相对次序。
    * `deferStmt` **不向语句所在指令表发射任何指令**（body 作为 range 进 `astgen.extra`）；站点之后
      声明的 defer 是靠它 body 里的指令被区间看见的。上游若给 defer 加上“语句本身”的指令，方向是
      保守（更容易拒），但“空 body 的 defer 可接受”这句结论要重写。
    * 簿记表的 tag 集合与 `.extended` 的 opcode 归属：上游可能改名、新增，或把 `dbg_empty_stmt` /
      通用 `restore_err_ret_index` 移出 `.extended`。改名会先编译失败（tag 名参与穷尽 switch），
      新增默认按 caller-authored（保守）；要放宽则按 opcode 点名，并在同一提交里带一个需要它的正例。
    锁定用例：`tests/zfn-inline.zig`（正例 `alias_tail`/`arm_tail`，负例 `alias_tail_observed`/
    `alias_arm`/`alias_defer_tail`/`alias_errdefer_tail`）、`tests/zfn-inline-cancel.zig`（取消结果）、
    gate `zcall-inline` 的 `EXPECT`（逐符号 call edge）。

## 人工核对与复测项

逐文件改动面、风险点与精读批次见 `docs/fork-divergence.md` §2、§5；本档只列 pull/merge 时不能靠 gate
自动断言、必须人工执行的检查。

- **逐 hunk 核对范围**：按 `docs/fork-divergence.md` §5 的批次顺序从词法/语法/ZIR 读到后端、构建、
  链接与新文件；重点逐行审 §3 的七处行为改写与 §4 的两处默认值，不静默保留两份上游行为。
- **新增原语/ABI 面**：新 ZIR 指令或原语会触及 `Zir.zig`／`AstGen.zig`／`BuiltinFn.zig`／`Sema.zig`／
  `print_zir.zig`；帧与 ABI 收敛会触及 `Type.zig`／`InternPool.zig`／`codegen/llvm.zig` 与 lowering pass。
  逐文件改动面与对应锁定用例以 `fork-divergence.md` §2 为准。
- **跨 LLVM 代际复测 cold 标记**（不在 gate 上）：cold 标记依赖该代 LLVM 消费 `llvm.assume` 的 `"cold"`
  operand bundle（LLVM 20 的 BPI/BFI 不读它，症状是冷块频率与父块同频）。换 LLVM 代际时用
  `--verbose-llvm-ir` 编 `tests/zfn-branch-hint.zig` 取 pre-opt IR，用系统 `opt`（与 stage3 同代，如
  `opt-20`）跑 `-passes='print<block-freq>'`，确认 `ordinary_cold_if` 的冷块比父块低一个数量级；同频即
  该代不再消费此形态，`Builder.callIntrinsicAssumeCold` 的载体要与 gate `branch-hints` 的断言同批重定。
- **上游 for fixture 的有意差异**：`test/cases/compile_errors/for.zig` 与 `for_loop_error_union.zig` 的
  not-indexable note 含 iterator 措辞与 receiver 形状说明；上游若改这两个文件，按本仓措辞合并，不要
  退回旧 note。验收语料为 `tests/iterator-*.zig` 与 `tests-reject/rej-for-*.zig`，与 `zfor` 语料分开。
