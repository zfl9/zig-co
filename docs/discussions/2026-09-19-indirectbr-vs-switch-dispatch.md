# 调研：`indirectbr` 动态派发 vs `switch` 状态机（2026-09-19 ✓）

> 问题（用户提出 ✓）：我们目前用 `indirectbr`（target = base + pc，等价 C/C++ 计算 goto ✓）做恢复点派发；
> 多数编译器的 async lowering 似乎用 **稠密 `switch`**（case 从 0 连续 ✓）—— 这是真的吗 ✗？文档说 `indirectbr`
> 会阻断很多 LLVM 优化 pass ✓，是否连"alloca 提升进寄存器"也是被它挡住 ✗？改成 `switch` 要多少工作量 ✓、收益多少 ✓、
> 有无负面（性能/内存 ✓）、ROI 如何 ✓？
>
> 状态：**已实测 ✓，结论 = 不做 ✗（ROI 低 ✓）**；本文含可复现命令 ✓ 与诚实边界 ✓。

---

## 1. 现状（代码锚点 ✓）

* 派发形状 ✓：`pc = &label − &base`（**字节偏移 ⇒ 稀疏** ✗）→ 进入时 `zext pc` + `add base` + `inttoptr` +
  `indirectbr %ptr, [label …]` ✓。代码 ✓：`appendZIndirectBr`（`work/zig-src/src/z_lower.zig:3472` ✓）、
  入口派发材料（`:820-847` ✓）、AIR tag `.z_indirectbr`（payload = `ids_len` + id 列表 ✓）。
* 每次 park（yield ✓ / station ✓）要写 pc ✓：`z_labeladdr` + `sub` + `trunc` + `store` = **4 条** ✓
  （`z_lower.zig:4741-4745` ✓；station 同构 ✓）。
* 于是"改成 switch"的**前提**是先把 pc 从"字节偏移"改成"**稠密序号**"（0 = entry ✓）✓ —— 这不是换个指令 ✓，
  而是 pc 语义变更 ✓。

## 2. "大多数编译器用稠密 switch" —— 大体成立 ✓，但在**本工具链**上不等于"没有 indirectbr" ✗

* 概念上 ✓：状态机（Rust async / C# async / 手写 CPS ✓）普遍是 `switch (state)` + 稠密 case ✓；
  稠密很关键 ✓：LLVM 对 `switch` 的降级 = 稠密 ⇒ 跳表（jump table ✓）/ 小 N ⇒ 比较链 ✓、稀疏 ⇒ 位测试/二分 ✗。
* **本仓实测反例** ✓：我们自己的**优化前 IR** 里，Zig **自己的** `switch` 就降级成
  `@__jmptab_*` + `load` + `indirectbr`（blockaddress 跳表 ✓）—— 例如
  `work/tmp/ir/loop-pre.ll:155996-156002` ✓（同一函数里 7 处 ✓）。
  ⇒ **在这个工具链上，"写 switch" 未必能摆脱 indirectbr** ✗；能改变的只是 **case 是否是常量/稠密** ✓。

## 3. `indirectbr` 是否阻断优化 ✗（实测 ✓）

命令 ✓：
```
ZIG_CO_ZFLAGS="-OReleaseFast --verbose-llvm-ir=work/tmp/ir/rf-pre.ll -femit-llvm-ir=work/tmp/ir/rf-post.ll" \
  ./work/run-tests.sh control-yield-in-loop
```
结果 ✓：`indirectbr` 计数 **pre 7 → post 1** ✓（LLVM 自己消掉 6 个 ✓）；存活那处的目标里出现
**`ZLabel7.thread`** ✓ —— 那是 **jump threading 复制出来的块** ✓ ⇒ 说明 LLVM 不但没被挡 ✓，
还在 indirectbr 周围做**块分裂 + 跳线** ✓。

诚实的限制面 ✓（仍然真实存在 ✓，但**很窄** ✗）：
* 含恢复点 label 的循环**不能展开** ✓（未单独实测 ✗，按 LLVM 对 blockaddress 的一般处理记录 ✓）。
* ✗ **更正（2026-09-19 实测 ✓）**：本档早前写“取过块地址的函数不能内联 ⇒ 内联本来没门 ✗” —— **是错的** ✗。
  * **实测 ①（真 IR ✓）**：z_call 链里父 actor 对子的调用是**直接调用** ✓（`call fastcc i1 @…multi_yield(…)` ✓ = 字面符号 ✓，**不是**函数指针 ✓）⇒ 内联**有门** ✓（只有 spawn/resume/cancel 侧才是间接调用 ✓）。
  * **实测 ②（真 IR + 提高阈值 ✓）**：把 `-inline-threshold=20000` 交给同一 LLVM 的 inline pass 重跑整模块（该 pass **确实跑了** ✓：整模块 call 数 182 → 413 ✓），父 actor `two_reads` **一字未变** ✓（39 行 / 1 call / 1 indirectbr ✓）⇒ 今天**没内联** ✓；而 40 行的被调方远低于阈值 ⇒ **大概不是成本** ✓（但阈值 flag 在新 PM 下是否生效未单独验证 ✗）。
  * **实测 ③（极小对照 ×3 ✓）**：含 `blockaddress` 的被调方**照样被内联** ✓（三次对照里调用都消失 ✓）⇒ **blockaddress 不是内联障碍** ✗。
  * **实测 ②b（优化级别对照 ✓，2026-09-19 追加 ✓）**：拿**真模块的优化前 IR**（含嵌套 `z_call` ✓）分别过同一 LLVM 的 `opt -O2` / `opt -O3` ✓ ⇒ **两者一模一样** ✓（`multi_yield` 调用点 8 → 8 ✓、定义仍在 ✓、无 `.i` 内联痕迹 ✓）⇒ **不是 O2/O3 差别** ✓。同时确认 ✓：Zig 的 LLVM 后端对**所有非 Debug 模式**都用 `.Aggressive`（= `-O3` ✓，`work/zig-src/src/codegen/llvm.zig:1015` ✓）⇒ 本文前面看的 ReleaseFast 真 IR **本就是 O3 产物** ✓。
  * **已排除的原因清单 ✓**（均为实测/代码核对 ✓）：① blockaddress 本身 ✗（见实测 ③ ✓）；② inline 成本（被调方 40 行 ✓ vs 阈值 20000 ✓）；③ 优化级别（O2 = O3 ✓）；④ `noinline` / `optnone` 属性 ✗（真 IR 里没有 ✓，且 `llvm.zig:1173` 只在用户写 `noinline` 时才打 ✓，`z_lower.zig`/`Sema.zig` 均无相关设置 ✓）。**剩下未定案的候选** ✗：被调方在 inliner 看来仍带着**活的 `indirectbr`** 这一点本身 ✓ —— 四次夹具都没能构造出“活 indirectbr 到达 inliner”的对照 ✗（每次都被优化器提前消解 ✓）⇒ **记为假设、未证实** ✗。
  * ⇒ **结论** ✓：**“为什么没内联”尚未定案** ✗（候选只剩“成本模型的判定”，未被钉死 ✓）；但两点已定 ✓：**(a)** 内联通道是**开的** ✓（直接调用 ✓）、**(b)** 它**不因 blockaddress 关闭** ✗。⇒ **对 ROI 无影响** ✓（今天没内联 ⇒ 不改也不损失 ✓；改动也解锁不了“今天就能拿却没拿”的收益 ✓）。
  * ✗ **方法教训（重要 ✓）**：三次极小夹具都被优化器**看穿** ✗（`and 1` 掩码 ⇒ 折叠 ✓；`@g = global … 0` ⇒ 常量传播 ✓；改成 `external` 后仍被“非法 pc = UB ⇒ 只能走 p0”论证吃掉 ✓）⇒ **验证 LLVM 行为时，夹具必须与真实 IR 同构，否则测的是夹具** ✓。
* 别的 pass（GVN/LICM/SCCP/InstCombine/DSE ✓）照常工作 ✓（§3 的 7→1 ✓ 就是证据 ✓）。

### 3.1 定案 ✓（2026-09-19 ✓，LLVM remark 原文 ✓）

**用户提议的极小真程序** ✓（约 20 行 ✓，`@yield` + `z_call` 各一处 ✓）：

```zig
z_fn child(x: u32) u32 { _ = @yield(); return x + 1; }
z_fn parent() u32 { return z_call child(41); }
```

手段 = 真程序取优化前 IR ✓ + `opt -passes='cgscc(inline)' -pass-remarks-missed=inline` ✓ ⇒ **LLVM 亲口说出拒绝理由** ✓：

| 被调方（`child`）状态 | LLVM 原话 ✓ | 结果 |
|---|---|---|
| 带 `indirectbr` ✓（原状 ✓） | `has uninlinable pattern (indirect branch)` / `should never be inlined (cost=never): indirect branch` ✓ | 不内联 ✗ |
| 去掉 indirectbr、**只剩 `blockaddress`** ✓ | `should never be inlined (cost=never): blockaddress used outside of callbr` ✓ | 不内联 ✗ |
| **两者都去掉** ✓ | `'…child' **inlined into** '…parent' with (cost=-30, threshold=337)` ✓ | **内联成功** ✓ |

**结论（以本表为准 ✓，盖过前面两轮的说法 ✗）**：

* 我们的 actor 派发**同时**带 `indirectbr` ✓ 与 `blockaddress` ✓（pc 计算 ✓）⇒ 在 LLVM 层面被**硬性禁止内联** ✓ —— 不是成本 ✗、不是优化级别 ✗、不是 `noinline`/`optnone` ✗、也不是“块不能被复制”这种间接效应 ✗，而是 inliner 的**显式 `NeverInline` 判定** ✓。
* 该限制**只针对被调方** ✓：作为**调用方**的 z_fn 带 `indirectbr` **不**妨碍内联 ✓（上表第三行里 `parent` 自已有 ✓）。
* ⇒ **若把派发改成“稠密序号 `switch`”**（不取任何 blockaddress ✓、无 indirectbr ✓），**z_call 链的 actor 就能被内联** ✓ —— **已在真 pass IR 上实测证明** ✓。
* ✗ **由此更正 §5 的 ROI 结论** ✓：先前写“内联本来没门 ⇒ 不给 ROI 加分 ✗”**是错的** ✗ ⇒ 收益清单要加一项 ✓：**解锁 z_call 链内联**（量级未测 ✗ —— 需在 switch 版本上量“帧访问前送/调用开销”两题 ✓）。⇒ ROI 由“低 ⇒ 不做”改为 **“待实测 ⇒ 暂不做”** ✓（代价不变 ✓：200–400 行 + 中风险 ✓）。
* ✗ **方法教训（三次翻车的总和 ✓）**：手写 `.ll` 夹具在此题上**连续失败** ✗（掩码折叠 ✓、常量全局常量传播 ✓、“非法 pc = UB”✓）⇒ 正解是**真程序 + `-pass-remarks`** ✓，让编译器自己出庭作证 ✓；本题是用户提议“写个极小真程序”才得以定案的 ✓。

## 4. 关键：`alloc → 寄存器` 被挡的**不是** indirectbr ✗（实测 ✓）

* **有站**用例（`zcall-result-three-tier` ✓，ReleaseFast ✓）：
  `zcall-result-three-tier.two_reads` / `.crossing` 各留 `%3 = alloca i32, align 4` ✓，且该 alloca
  **被传进调用** ✓（`call … %3` ✓）⇒ 地址**逃逸** ⇒ SROA/mem2reg 从原理上就不能提升 ✗ ✓。
  ⇒ 这是**设计使然** ✓（站结果槽的指针就是要交给子去写 ✓ = 我们 3 档里的 `stack` 档语义 ✓），
  与 dispatch 机制**无关** ✓。
* **无站**用例（`control-yield-in-loop-switch.worker` ✓，ReleaseFast ✓）：`alloca = 0` ✓
  —— 该 actor 只有 yield ✓，direct 档落地后**根本不再分配槽** ✓ ⇒ 更谈不上提升 ✓。
* ⇒ **回答用户第 3 问** ✓：indirectbr **不是**阻碍 ✓；早前"栈槽不能提进寄存器"的记录 ✓ 其**普适论证**
  （地址交给子 ⇒ 逃逸 ✓）依然成立 ✓，本轮实测**与它一致** ✓、不是反例 ✓。
* ✗ **更正我在本轮早些时候的一句话** ✓：我说 direct 档"省真实栈流量"✗ —— 那是**外推** ✓。
  无逃逸的 yield 槽 alloca 在 ReleaseFast 下**很可能已被提升** ✓（⇒ store/load 本来就免费 ✓）；
  所以该档在 ReleaseFast 的确定收益只是**指令数与 IR 体积** ✓，栈流量是否真省**未测** ✗（栈档已删 ⇒ 只能回退提交才能测 ✓）。

## 5. 改造成 `switch` 派发：工作量与收益（估算 ✓）

**工作量（中等 ✓，且**敏感** ✗）**：pc 语义 字节偏移 → 稠密序号 ✓ ⇒ 波及：
* 入口派发合成（`:820-847` ✓）＋ `appendZIndirectBr` ✓ ⇒ 改用**已有**的 AIR `.switch_br` ✓（**不需要新 tag** ✓，风险降低 ✓）；
* 所有 pc 写点 ✓：yield（`:4741-4745` ✓）、station setup（`:4677` ✓）、spawn 帧初始化（`:3174` ✓）、
  以及 **cancel/rewind** 里可能存在的 pc **算术/比较** ✗（"回退到上一个恢复点" ✓ —— 需要逐处复核 ✓）；
* 派发表校验 ✓（`.z_indirectbr` 的 `ids_len` 检查 ✓、flat 校验器的"每个恢复点都在表里" ✓）需要等价物 ✓；
* 门/钉子 ✓、全量水线 ✓（Debug + ReleaseFast + 语料 + reject + 矩阵 ✓）。
⇒ 估 **约 200–400 行** diff ✓（`z_lower.zig` 为主 ✓）＋ 一轮完整水线 ✓；风险 = **中** ✗
（pc 是 spawn/resume/cancel/嵌套四个方向的承重件 ✓；错了的表现是"卡住"或"静默错值" ✓，钉子能抓 ✓）。

**收益（实测/推算 ✓）**：
* 每次 park 省 **3 条** AIR 指令 ✓（常量 `store` 取代 `labeladdr+sub+trunc` ✓）⇒ 语料层面量级 ≈ 数千条**静态** IR ✓，
  但**运行时**是每次驱动 3 条 ALU 运算 ✓ ⇒ 实际**≈0** ✗（一次 resume 的其它工作远比这多 ✓）。
* 真正的想象空间是"小 N ⇒ 比较链 ⇒ 不再有 blockaddress" ✓ ⇒ CFG 变换解禁 ✓ —— 但 §3 已证
  **内联本来没门** ✓、**跳线本来就在做** ✓ ⇒ 解禁的东西价值不明 ✗。
* 反面风险 ✓：稠密序号需要在 plan 里维护 pc ↔ 恢复点映射 ✓（今天 = 一条 `sub` ✓、零维护 ✓）；
  N 大时照样变跳表 ✓ ⇒ 无内存收益 ✓；可能**丢掉**今天"pc 就是代码地址"这个**自证**属性 ✓
  （今天 pc 与 label 地址天然一致 ✓，序号则需要额外不变量 ✓）。

**结论（ROI ✓）**：**低 ⇒ 不做** ✗。理由三条 ✓：① 运行时收益 ≈0 ✓（3 条 ALU/驱 ✓）；
② 真正被 indirectbr 挡住的东西**我们本来也用不上** ✓（内联 ✗、展开价值不明 ✗）；
③ 代价是**承重语义变更 + 中风险 + 一轮水线** ✓。**保留条件** ✓：若将来出现"每驱开销主导"的真实负载 ✓
（例如单任务被 resume 到千万次级别 ✓ 且 pc 算术占比可测 ✓），再回来做 ✓；届时本文的对照数据可直接复用 ✓。

---

## 6. 复现与坑（诚实记录 ✓）

* **坑 1 ✗**：手写 `.ll` 夹具做 A/B **不可靠** ✓ —— 我写的第一版里"合法路径之外可直达 seg2" ⇒ LLVM 认定为
  undef/UB ⇒ 它**删掉了循环、槽 store、alloca** ✗；加了入口初始化前导后依然被常量传播搅乱 ✗
  （`work/tmp/dispatch_experiment.ll` 保留作反例 ✓）。⇒ **结论：这类问题只能拿真 IR 测** ✓。
* **坑 2 ✗**：`-femit-llvm-ir` 是**优化后** IR ✓、`--verbose-llvm-ir` 是**优化前** ✓；且**默认 Debug 模式**下
  LLVM **不优化** ✓ ⇒ 我第一次看的是 Debug IR ✗（3 条 alloca 还在 ✓ 属正常 ✓）⇒ **必须 `-OReleaseFast`** ✓。
* 复现命令 ✓（均在 `work/tmp/ir/` 下 ✓，gitignore ✓）：§3 与 §4 的两条 ✓。
* 工具 ✓：本机 `/usr/lib/llvm-20/bin/{opt,llc,llvm-mca,llvm-as}` ✓（= 我们编译器所用的同一 LLVM 20 ✓）。

## 7. 待办（本文之外 ✓）

1. ✅ **已补（2026-09-19 ✓）**：`tests/state-during-run.zig` ✓ —— z_fn 用 `@task()` 读自己的 state ✓：首驱断言 `.spawning` ✓、两次续驱都断言`.resuming`（**在 `@yield` 返回之后** ✓）⇒ 值错就返回 43/44/45 ✓ 而非 42 ✓。
   **已按 tripwire 铁律实测触发** ✓：临时在续点插入“切回 `.spawning`”（模拟旧 spec ✓）⇒ 该钉子当时报 `runfail: state-during-run`（`error.StateDuringRunWant42` ✓）✓，撤销后 PASS ✓（二进制指纹回到 `a5eeb613…` ✓ 字节级一致 ✓）。
   语料计数因此 **491 → 492** ✓（§2.2 已重测：**488 例 / 879 帧 / 均 15.7** ✓，yield 档仍 `direct=36 frame=4` ✓ —— 新钉子的两个 yield 是零宽 ✓ ⇒ 不进任何档 ✓）。
2. **未测项** ✗：yield 槽 alloca 在 ReleaseFast 下是否真被提升 ✓（需回退到 direct 档之前重建 ✓，成本 ≈4 分钟 ✓，
   收益仅"账目更准" ✓）。
