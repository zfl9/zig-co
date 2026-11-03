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
| 非目标 | 同 module 内联（已成立：`tests/zcall-result-three-tier.zig` 的优化后 IR 里 `multi_yield` 被完全内联）。 |

## 3. aligned tuple 的边界收敛（open，潜在错码）

**状态**：open（2026-10-29 对齐审查）；三条**当前都不可达**，因为用户源码构造不出
“字段声明对齐超过自然对齐”的 tuple，而 frame tuple 只经指针使用。一旦内部 frame tuple
出现在下列通道上，它们是静默错位而不是响亮失败。

| 面 | 症状与机理 | 修法 |
|---|---|---|
| `lowerValue` 的 zero-bit 顺序 | tuple 常量路径在 `fieldAlignment`/`forward(offset)` **之前**就 `continue` 跳过零位字段；而 `lowerType` 是“先 forward + 插 padding，再决定是否推进 offset”，`structFieldOffset` 同构 ⇒ 带 declared align 的零位字段既不插 padding 也不计入 `big_align`，末尾 padding 可能偏小，`assert(llvm_index == llvm_len)` 在 ReleaseFast 下失去意义 | 把零位判断移到对齐与 padding 之后，与 `lowerType`/struct 的常量分支同构；退路是在该分支对 `aligns.len != 0 && 零位` fail-loud |
| 非 LLVM 布局读者 | `link/Dwarf.zig` 的 tuple 成员偏移、`codegen/c/Type.zig` 的 `alignas`、self-hosted `codegen/aarch64/Select.zig` 与 `arch/x86_64/CodeGen.zig` 的 tuple 聚合读写都仍按 `abiAlignment` 手工算 | 改为 `fieldAlignment`/`structFieldOffset`，与 LLVM 主路径共用规则；最低成本是在这些分支对 `aligns.len != 0` 显式未支持 |
| `@typeInfo` 的 tuple 分支 | `Sema` 的 `.@"struct"` → `.tuple_type` 路径用 `Type.fromInterned(field_ty).abiAlignment(zcu)` 填 `StructField.alignment`，不是 `fieldAlignment` ⇒ 反射值与布局不一致（同一行对 struct 的 `align(N)` 也一样） | 统一走 `fieldAlignment`，或在注释里写明“aligned tuple 是内部类型，不进入 `@typeInfo`” |

**复现**：三条都要先构造内部 aligned tuple 才能触达，属代码走查结论；逐行定位见
`docs/discussions/2026-10-29-task-frame-alignment-and-tuple-align-review.md` §3.3/§3.4。

**修法纪律**：fail-fast 优先 —— 能让不支持的路径响亮拒绝，就不要让它按自然对齐静默算。

**验收**：`Type.zig`/`InternPool.zig`/`z_lowering.zig` 补 aligned tuple 的单测（`getTupleType` 的 all-`none` 归一化、hash/eql、extra 回读；`abiAlignment`/`structFieldOffset`/`abiSize` 在“声明 < 自然”“声明 > 自然”“零位字段在中间/末尾”三种形状下的期望值）；普通 tuple 的行为与字节不变。

**回归钉**：暂无（上述单测即钉子）。

**非目标**：把 tuple 的 declared align 变成 struct 字段 `align` 那样的可降语义（它是 floor，判词见 `closed-issues.md` 的「tuple 的 declared align 是下界」行）。

## 4. 术语收口：cleanup 命名与 `demote`（open；三项已拍板待施工，`demote` 待议）

**状态**：open。2026-11-03 用户拍板三项（§4.1），并裁定裸 `cleanup` 保留（§4.2）；
`demote` 的替代名未定（§4.3），下一会话先议。本批不动行为，只动名字与 doc。

### 4.1 已拍板待施工的三项

| 项 | 拍板 | 现状 → 目标与位置 |
|---|---|---|
| `zirZResumeCancel` | 改名 **`zirZResumeOrCancel`**：一名两 tag，名字直接说清 | `src/Sema.zig:7816` 定义；`:1317`/`:1318` 两行 dispatch；`tests-reject/rej-cancel-task-operand.zig:2` 的注释也点名了它 |
| `CleanupBodies` | 改名 **`CleanupBodyIter`**：它是持锁迭代器，不是集合 | `src/z_lowering.zig:3393` 定义、`:3397`/`:3402`/`:3406` 三个方法签名、`:3423` 的 doc，以及 `:1351`/`:3429`/`:4862`/`:4934` 四处 `CleanupBodies.init`（共 9 处） |
| `z_cancel` 的 ZIR doc | **只补一句 doc，不改名**：写明 `@cancel` = 置 `Task.canceling` 并驱动任务（`canceling=true + resume`），已到终态的任务不动 | `lib/std/zig/Zir.zig` 的 `z_cancel` tag doc；与 `src/Air.zig` 的同名 tag doc 同义，不复制实现细节 |

**施工纪律**（三项同一批）：

- 标识符改名一律走 `work/tools/rename-identifiers.py --file … --map old=new`；完成后
  `--verify-sweep`（旧名从活树消失；`docs/sessions/`、`docs/discussions/` 显式 `--except`）。
- 工具之外再 `grep -rn '<旧名>'` 复核注释、doc、门、测试头：`zirZResumeCancel` 已经有一处
  在 `tests-reject` 的注释里，这类引用工具看不见。
- `./zig ast-check <file>` → `./work/build.sh` → 定向 `./work/run-tests.sh cancel` ＋
  `./work/run-reject.sh cancel` → 收口全量矩阵＋`./work/run-unit.sh`＋`./work/gates.sh`；
  更新 §6 水线。
- 验收：三项旧名在活树只剩 frozen 记录；本批不碰日志 key、不改行为，门禁应保持全绿。

### 4.2 已裁定：裸 `cleanup` 保留

`FuncCleanup` / `CleanupBody` / `cleanup_ranges` / `BodyKind.cleanup_body` /
`BodyKey.cleanup_ordinal` 的 `cleanup` **不加 `cancel_` 前缀**。理由：模块与 doc 已把
“cancel cleanup”限定清楚；`BodyKind` 成员要短，且与 `block_body`/`then_body`/`try_body`
同族；`z_cleanup_ranges` 的键形状（`func` + 拥有它的 zcall 站）已经说明归属。
将来真出现第二种 cleanup（例如 error cleanup）再按“一个概念一个词”重新分层；现在加前缀
只制造长名，不消除歧义。

### 4.3 `demote` / `demotion`（待议）

**现状**：fork 的 `LocalDemote`（`z_lowering.zig:7346`，七个成员）、
`localStaysOnStack(..., demote: *LocalDemote)`（out 参数）、事件 `local-demote:` /
`local-demote-also:`、`frame-bytes.py` 的 `DEMOTE_RE` 与表头 `allocation demotion reasons`、
`check-live-across-suspend-reach.py` 的 `DEMOTE_LINE`/`saw_demote`、`failure-handling.md` 四处、
`perf-baseline.md` 的历史行、两个 loop-carried 测试注释，以及 `closed-issues.md` 的判词。
上游/无关、不动：`translate_c.zig` 的 `opaque_demotes`、x86 `cldemote`、wasm
`f32_demote_f64`、SPIR-V `OpDemoteToHelperInvocation`。

**为什么它不是这个方向的词**：

- “demote/demotion” 在编译器里的标准语义是**表示收窄**：C 的整型提升/降级、LLVM/MLIR
  的类型或地址空间 demote、SPIR-V 的 `OpDemoteToHelperInvocation`；寄存器分配里偶尔说
  “demote a value to memory”，但标准词是 **spill**。
- 协程的标准框架是 **frame allocation**：地址或生命周期跨挂起点的 alloca 被分配进协程帧
  （LLVM coroutine pass、C++ 的 “stored in the coroutine frame”、Rust generator 的
  “saved local”）。值级对应词才是 **spill**。
- 本仓同一个方向已经叫 **promotion**：`z-spec.md` §2 “动作：出生即帧内”、§3.1
  “帧内提升判据”、pass 的 “On-demand promotion” 注释、perf 阶段名 `promote`。
  `demote` 是同一件事的第二个词，违反“一个概念一个词”（`conventions.md` §8.1）。
  **该退役的是 `demote`，不是 `promote`**。

**候选**（拍板前先读）：

| 候选 | 新名 | 优点 | 缺点 |
|---|---|---|---|
| A（最小改动） | `LocalPromotionReason` / `local-promotion:` / `local-promotion-also:`；表头 “allocation promotion reasons” | 与 spec、pass 注释、perf 阶段名一致；不造新词；只改诊断面 | “promotion” 在编译器语里常含“变快/变精确”，这里是进更慢的帧；doc 必须点明是“帧内提升” |
| B（最标准） | `LocalFrameReason` / `local-frame:`；表头 “allocation frame reasons” | 贴协程标准（frame-allocated），不误导速度方向 | 事件名偏短；要彻底一致，还得把 pass 的 “On-demand promotion” 与 spec 的“提升”一起收口（spec 是权威 #1，需单独拍板） |
| C（最字面，不推荐） | `StackHomeRefusal` / `local-stack-refusal:` | 与 `localStaysOnStack`、`local-stack-residency:` 完全对称 | `refusal` 已被 `spawnRefusal` 占用为“用户可避的形状拒绝”，语义会串 |

**建议**：A 或 B，不选 C。A 的收益是零 spec 改动、立刻消除两词；B 的收益是行业内
最准的词，代价是同一批要决定 spec 的“提升”是否改成“帧内分配/帧内放置”。

**若拍板后施工的同步面**：`z_lowering.zig`（类型、out 参数、两个事件、注释）、
`frame-bytes.py`（`DEMOTE_RE`、`demoted`、`file_demoted`、表头）、
`check-live-across-suspend-reach.py`（`DEMOTE_LINE`、`demoted`、`saw_demote`、输出行与 gap 名）、
`check-log-schema.py`（EVENTS 两项＋注释）、`work/tools/README.md`（“demotion reasons”）、
`docs/failure-handling.md`（219/230/309/312）、`docs/perf-baseline.md`（历史行措辞）、
`tests/loop-carried-local.zig`、`tests/loop-carried-value-read.zig`、`docs/closed-issues.md` 判词。
两个注意点：

- **sweep 名单不能只写 `demote`**：`demotion` 不是它的子串，`DEMOTE_RE` / `DEMOTE_LINE` 是
  大写标识符，`demote` 的 bounded 匹配都看不到它们。完整名单至少
  `LocalDemote,demote,demotion,DEMOTE_RE,DEMOTE_LINE`，再加文本 `grep` 扫
  `local-demote` / `allocation demotion reasons` / `saw_demote`。
- `demote-behind` 是已删工具的原名（`work/tools/README.md` 的 Retired 段与
  `docs/perf-baseline.md` 的历史行），`demote` 的 sweep 会命中它。两条引用应当**去掉这个
  名字**（README 已声明已删文件的名字由 git 保管），而不是 `--except` 整个文件——那会把
  同文件里的活词一起放过。

`local-demote:` 事件不带 `inst` 字段（只记每函数的原因计数），改名不改变工具口径；
`local-demote-also:` 带 `inst`，随新词改为 `local-promotion-also:` 或 `local-frame-also:`。

## 5. 复现命令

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

## 6. 当前水线（唯一基准）

指纹 `df2808d6a25b72f9cd03672d9dbf9f260bfc9edcc9d2461220db28607a3a84ec`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本指纹上的全量验证（2026-11-03，Debug）：**BUILD OK**；`./work/run-unit.sh` **75/75**；
`./work/run-tests.sh` **630/630 PASS**；`./work/run-reject.sh` **81/81 REJECT**；
`./work/gates.sh` **33/33 pass / 0 red / 0 skip**。

未跑的模式（`-OReleaseFast`／`-OReleaseSmall`）不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），不拿旧指纹对账。
更早的水线与每轮的读数在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。
