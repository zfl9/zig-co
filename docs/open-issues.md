# z-dialect 待办（open issues）

> 本文件只放**当前 open** 的事项：症状、机理、修法、验收、回归钉。
> 已关闭的判词与“不做”的裁定在 `closed-issues.md`；语义权威是 `z-spec.md`；纪律与命名在
> `conventions.md`；失败与诊断在 `failure-handling.md`。
>
> **过程与旧读数不在这里**：要查某次改动或某条旧水线，用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md`（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查。
>
> **总纲（最小惊讶，用户复述）**：普通 `fn` 直接改成 `zfn`、加 `@yield` 或 `zcall` 就应该能编译、
> 能跑对。凡本文件或别处出现“只准入 X”的记述，一律读作 **NYI（暂未实现）**，而不是设计边界；
> 经用户决策的语义性拒绝只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）。

## 1. zfn 内的优化面缺口（open，优化质量）

**状态**：open（2026-10-29 派发形状审查；表内两项与 §1.1 都不影响正确性）。

审查结论：派发形状本身是对的（入口 = `load pc` + dense `switch`，无 `blockaddress`/`indirectbr`；
`zcall` 与 `@spawn` 首驱都是直接调用，同 module 内可被 LLVM 内联）。表内两项是同一份审查里
落在优化面的缺口，按修法风险从低到高排；§1.1 另列一项代码走查发现的冗余。

| 缺口 | 症状与机理 | 修法 | 验收 |
|---|---|---|---|
| 循环内挂起让 loop 多入口 | resume 的 switch case 直接跳进循环体，loop header 不再支配 latch ⇒ `print<loops>` 报不到 natural loop，`LoopInfo` 依赖的 LICM/unroll/vectorize/loop-idiom 都不作用于该循环。**只影响“多轮才挂起一次”的循环**：每轮都挂起的循环在单次 drive 内本来没有回边 | 先量：真实语料里有多少 zfn 循环是“多轮才挂起”；收益成立才设计 loop-aware lowering | 先出 `print<loops>` 统计读数，再谈实现 |
| hidden params 无 `noalias`/TBAA | task/frame/result 是 `*anyopaque`/`?*anyopaque`（align 1）且无 `noalias` ⇒ LLVM 不能证明 `zcall` 子调用不碰 caller frame 的其他槽，跨调用的帧槽 load 不能转发；`task.entry` 的 load 也不能在 resume 循环里 hoist | 先证别名契约再加：`@spawn` 的 result 指向 `task.state.done` **内部**，task 与 result 重叠 ⇒ 不能对两者都加 `noalias`；更稳的一步是把“entry 不可变”表达成 LLVM 可读的属性 | 跨 module、未内联的 `zcall` 上，caller store → callee → caller reload 的往返消失（探针形状见 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.3） |

**复现**：`work/tools/gates/check-dispatch-shape.py`（派发形状）＋上表两处引用的探针形状。

**非目标**：帧版式 padding 重排（`docs/perf-baseline.md` 已论证收益 ≤4%）；头部大小随 `Result`/`ResumeArg` 增长（设计取舍）。

### 1.1 zcall 恢复点的 user args 重载（open，性能/ABI）

**状态**：open（2026-11-03 代码走查；不影响正确性，暂无探针）。

`emitChildCall` 在 continuation label 之后从 child frame 重新 load 每个 user arg，再交给
`appendChildCall`。参数实际不是靠 call 的 user args 传递：caller setup 已把参数写进
`child.params`，callee prologue 又把每个 user `.arg` 的 use 改成从 frame load。因此就 lowered
callee 的参数读取而言，这些 call args 是死的；重载不是参数传递。

重载仍存在，是因为 direct zcall 的 `.call` 按 callee 的完整函数类型构造（user params + hidden
triple）；resume 的 dispatch 边不支配 label 之前的 SSA args，只能用 child frame 里的同类型值填满
这些位置。

影响：每次进入这个 call site（首入和 resume）多 N 条 frame load；callee 被内联后 LLVM 可能 DCE，
不内联就是真实开销。候选修法：direct zcall 也走 hidden-triple-only 的 erased ABI（`emitDriveCall`
已如此），或证明 callee 不读这些位置后传 undef 或其它不依赖 frame load 的值。前者是 ABI 改动，
后者是跨函数不变量；两者都不与命名清理混做。

**验收**：resume 后不再为每个 user arg 发 frame load，或给出必须保留的判词；若改 ABI，补一个
resume 后参数位置的形状钉与性能读数。

### 1.2 局部放置：把“地址发布即进帧”换成逃逸/别名判据（open，重构）

**状态**：open（用户裁定 2026-11-04：def-use 分析重构为支持指针逃逸分析，`&x`、`x[start..end]` 这类
派生地址都要跟进，只有**真正跨过挂起点**的访问才进帧）。不影响正确性：当前判据只是保守。

**现状与代价**（测量口径 2026-11-04，`./work/run-tests.sh` 全量 631 例，`z_lowering` 日志）：
`alloc-placement: total=460 stack=53 frame=407`，其中因 `address_outlives_run` 进帧 **93 行 / 77 例** —— 这就是本项的目标面。
判据目前以“提到 local 的那条指令”为单位：`localUseIsPlainAccess` 只认 `load`、写自己的 `store`、`dbg_*`，
其余一律算发布。于是“取了地址、但派生使用都在同一段内”的局部也被提进帧：`x[i]`、`x[start..end]`、
`&x.field`（`ptr_elem_ptr` / `slice_elem_ptr` / `ptr_add` / `struct_field_ptr` …）、一层 `@ptrCast`/`@alignCast`、
`@intFromPtr` 往返，以及 `@spawn(..., .{&x})` 这种把地址交给 drive 的实参（实参元组是
`aggregate_init` → `struct_field_val` → 实参槽，没有任何一条提到 local 的指令能看出目的地，见 spec §3.1 第 ④ 条）。

**目标判据**：对每个 `alloc` 建一张**存储访问**表 —— 从 alloc 出发沿可追踪的派生（指针运算、字段、切片、
cast、整数往返、optional 包装、元组构造与取字段）收集“真正读写该存储”的指令（`load`、`store`、atomic；
把地址交给未知 callee 属另一类），再对**这些访问**跑段判据与环回携带判据：同段且不被环回携带 ⇒ 留栈；
有访问落在别的段或被环回携带 ⇒ 进帧。即进帧的唯一理由是“**存储的访问**真的跨了 `@yield`/`zcall`”，
而不是“地址被提过一次”。这也把 drive 实参的语义（spec §6.7 第 8 条：只在该次 drive 内有效）与放置对齐，
前提是链可追。

**必须保留的保守边界**（追不到 ⇒ 进帧，这是防静默错值的唯一保障）：普通调用实参（callee 可能存下指针，
无过程间分析）、写进全局或别的存储（无内存别名分析）、`return` 出去的地址、`asm`、atomic 家族、
走查读不懂的操作数（`unmodeled_operands`）、漏报的引用（`missed_ref`）。这几种形状就是今天
`address_outlives_run` 里除“可追踪派生”之外剩下的部分，动工前先量出来。

**验收**：
1. 同段派生使用留栈：`p = &x[i]` / `&x.field` / `x[a..b]` 只在定义段内用 ⇒ `alloc-placement` 报 `stack=1`（形状钉）。
2. 跨段派生使用仍正确：`p = &x[i]; @yield(); p.*` ⇒ 进帧且读到帧槽里的值（值断言）。
3. `tests/frame-addr-taken-cross-suspend.zig` 四形状仍绿：裸指针走段判据，其余三种走保守边界。
4. drive 实参：`@spawn(alloc, f, .{&x})` 且子任务只在本次 drive 内读 ⇒ 留栈；后续 run 再读是 UB，不写断言。
5. 帧字节：`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh` + `work/tools/instruments/frame-bytes.py`，
   在 `docs/perf-baseline.md` 追一行；`allocs`/`stack` 读数同时记在本条目。
6. `docs/z-spec.md` §3.1 第 ④ 条按新判据重写（`address_outlives_run` 的名字与语义同时收敛）。

**回归钉**：新增 `tests/local-derived-address-same-segment.zig`（留栈 + 值对）与
`tests/local-derived-address-cross-segment.zig`（进帧 + 值对）；放置读数用 `alloc-placement` 计数复核。

**非目标**：过程间分析（“普通调用返回了该指针”仍按逃逸处理）、内存别名分析（写进全局再读仍是保守进帧）、
把段判据推广到“所有逃逸形状”的正式证明（本仓的判据是工程保守，不是形式化健全性证明）。

## 2. 跨 `-M` module 的 `zcall` 不内联（open，待裁定）

**状态**：open（2026-10-29 探针记录；当前构建的行为，不是 z lowering 的语义）。

| 项 | 内容 |
|---|---|
| 症状 | 同一 Zig module 内（同 root 下的 `@import`），`zcall` 的 lowered zfn 可被内联、链可折叠成一个函数；用 `-Mdep` 分模块时，优化后 IR 仍保留 `call fastcc i1 @dep.leaf`，尽管 `dep.leaf` 与 caller 都在最终 module 里且是 `internal fastcc`、无 `noinline`。 |
| 机制 | 不在 `zcall` lowering 里：pass 发的就是直接调用。差异出在 module 边界与内联时机；本次只确认了现象，机制未定案。 |
| 影响 | 依赖 `zcall` 链折叠的热路径，跨 package/module 边界时掉出该假设。不是错码。 |
| 修法 | 先定案“为什么这个构建里 LLVM 不跨 module 内联”，再决定是否给 `zcall` 边加内联提示；后者要跟代码膨胀一起权衡。exported zfn 的形状也未测。 |
| 验收 | 跨 `-M` 的两个模块在优化构建下二选一：call 消失，或保留 call 且给出机制结论。 |
| 回归钉 | 暂无（探针未入库；形状写在 `docs/discussions/2026-10-29-zfn-lowering-dispatch-and-optimization-review.md` §5.3）。 |
| 非目标 | 同 module 内联（已成立：`tests/zcall-result-placement.zig` 的优化后 IR 里 `multi_yield` 被完全内联）。 |

## 3. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量（只跑这一套语料）
./work/gates.sh                # 结构门全跑（guard 覆盖、借用审计、锁步门…；需先有 reject transcript）
./work/gates.sh --only a,b     # 迭代期只跑点名的门（与全量同一命令行、同一缓存角色与证据位置；
                               #   全量留在收口，且抽样要能看见改动面）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（现为空）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lowering\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

## 4. 当前水线（唯一基准）

指纹 `64a0930515bd74e7c8e23012886ccb3a273801f44d869b764ba651c0523eefc7`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的验证（2026-11-04，Debug）：**BUILD OK**；`./work/run-unit.sh` **76/76**；
`./work/run-tests.sh frame-align typeinfo tuple spawn-align` **7/7 PASS**；
`./work/run-reject.sh` **81/81 REJECT**；
`./work/gates.sh --only source-doc-refs,glossary,work-tree` **3/3 pass / 0 red / 0 skip**（filtered=30）。
上一指纹（`6a64192f`）的全量读数是 `./work/run-tests.sh` **631/631 PASS**、`./work/gates.sh` **33/33**；
按“上一轮全量 + 本轮 keyword 子集”的口径引用，不把它当成当前指纹的全量覆盖。

未跑的模式（`-OReleaseFast`／`-OReleaseSmall`）不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
