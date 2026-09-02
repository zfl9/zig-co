# 交接：locals 按需 spill + @spawn allocator 抽离（2026-09-03 凌晨）

> 状态：**待实施**（用户压缩 context 后授权自主模式执行）
> 分支：`z-architecture-lazy-frame` · HEAD `f2dc2cc0`（已 push 至 `642b3b47`，
> 本地 f2dc2cc0 未 push？——执行前先 `git status`/`git push` 确认）
> 矩阵：328 pass / 0 fail / 0 crash
> 编译器：`./zig`（软链 → work/zig-src/build/stage3/bin/zig）；build-fast ~4m

## 决策背景（已定案，勿再讨论）
- **方向 B（参数回归 ABI）已否决**，保留 M1（双参 ABI + 全量 store
  frame.params）——论证见 `docs/discussions/2026-09-03-params-regain-abi.md`
- 参数侧无优化空间（ABI 无用户参数位，全量 store 必然）
- **locals 侧有优化空间**：探测趟收集全量显式 alloc（只滤类型），不跨段
  的也白进帧 → 做"只收真跨段"（liveness-spill.md 调研已完成，有结论）
- **@spawn allocator 抽离**：allocator 混入 .call args_body 是历史偷懒，
  需独立（用户签名 `@spawn(allocator, f, args)` 不变）

## 任务 1：locals 按需 spill（只提升真跨段 locals）

### 现状机制（已核实）
- 探测趟收集：`zirAlloc`/`zirAllocMut`（~7758/7813）与推断 alloc
  （~7993）的 pending 分支调 `zProbeAppendLocal`（Sema.zig 2219）→
  Zcu `z_fn_probe_locals`（func 键，全量）
- 建帧过滤：PerThread 3182 / zSpawnInstantiateGenericZFn 11155——
  `filtered_locals` 只滤 `isGenericPoison`/`comptimeOnly`/`!hasRuntimeBits`
- 段序机制已完整：`z_yield_seq`（Sema:93，zirSuspendBlock/zirZCall 递增）、
  `z_alloc_seq`（Sema:133，alloc 点登记 7768/7819）、`z_inst_seq`
  （Sema:134，AIR def 段）
- **跨段检测已跑**：`zCheckCrossSegmentUse`（3960）探测趟完整执行（无
  pending 早退），内部 `def_seq < sema.z_yield_seq` 判跨段（~4010）；
  但 `zMayFailCrossSegmentUse`（4905）pending 时**把 z_cross_seg_use 清空
  吞掉**（4908-4912）——检测能力在，结果没记录

### 实施要点（liveness-spill.md 结论：不需要 Liveness，只需记录+过滤）
1. **探测趟记录跨段消费证据**：zCheckCrossSegmentUse 判定"bad_ai 跨段"
   时（~4010 def_seq < z_yield_seq 命中处），若 pending 则把该值的
   **alloc 根**记入集合（如 Zcu `z_fn_probe_cross_seg` 或复用 map）——
   注意要记 alloc 的 ZIR inst/槽位，不是消费点
2. **注意区分**：zCheckCrossSegmentUse 拦的是"留栈 alloc 跨段"（拒绝
   路径）；入帧的 locals 是"提升 alloc"——真正要收集的跨段证据是
   **被帧槽 load 消费的 alloc**？需细究：探测趟里已提升 alloc 的读走
   帧槽（z_local_ptrs），跨段安全；**不跨段的 alloc 若也被提升就浪费**。
   所以过滤判据 = "该 alloc 是否有跨段消费"（有 → 保留入帧；无 → 不
   入帧，留栈即可——因为单段内用，栈就够）
3. **风险（关键）**：alloc 的"跨段消费"判定要覆盖所有消费形态——
   直接引用、指针链派生（&x → ptr 跨段）、帧槽 load……不能只记
   zCheckCrossSegmentUse 的拒绝路径（那是给留栈 alloc 的）。**建议**
   先在探测趟对**每个提升 alloc** 记录"定义段 seq"，建帧时…… 其实
   更简单：**消费点记录**——zRedriveLocals/reload 消费的槽才需要。
   需读 liveness-spill.md 全文（它已给出方案：zCheckCrossSegmentUse
   每次触发即消费证据，记录即可）+ zProbe* 现有收集点，设计最小改动
4. **槽序稳定性**：过滤后 locals 槽序仍是"分析序"（只是少了不跨段的）
   ——探测/正式两趟同判据即可（两趟都跑同检测）
5. **验证**：全量 328/0 + 帧大小检查（可用 dbg 对比几个测试的帧尺寸
   是否变小）+ 回归快照/z_call/泛型家族

## 任务 2：@spawn allocator 从 callee args 抽离

### 现状（已核实）
- AstGen `zSpawnExpr`（9298）：`@spawn(allocator, f, args)` 编成
  `.call(z_spawn_kw)`，arg_list = [allocator, 用户实参...]（9295 注释
  明说复用 .call 容器），args_body = 各参数 body 结束偏移数组
  （allocator_end 顶替用户0 起点）
- Sema `zirZSpawn`（11210+）：args_len = 1+N，`args_len-1` 取用户数；
  allocator body 单独解包（11296-11300 alloc_body =
  args_body[args_len..args_body[0]]）
- 泛型实例化 `zSpawnInstantiateGenericZFn`（10838）：param_insts[2..]、
  `args_body[j]` 对齐依赖 allocator_end 顶替、user_params = len-2、
  comptime_args[j % len] 取模 hack
- scan/事件机制对 z_spawn_kw 的依赖：scanZCallPromotions 2362 把
  z_spawn_kw 纳入 pcalls 候选；ZLoopSuspendScan 9363 对 z_spawn_kw
  "不让出也无害"；11533 收集层已把 z_spawn_kw call 纳入 pcalls

### 目标形态（用户拍板："只要不混入 callee args 列表都行"）
- **用户签名不变**：`@spawn(allocator, f, .{args})`
- allocator 独立于 args_body（候选：独立 ZIR tag/extended 指令 vs
  .call + 独立 extra 字段——实施时选改动最小且干净的）
- 消除：`args_len-1`、allocator_end 顶替、泛型实例化里 allocator 特判

### 实施要点
1. **ZIR 形态选择**：优先看"独立 extended 指令" vs "call extra 加字段"
   哪个改动小。注意 zWalkBodyInsts/scan 遍历 .call 的 args 机制（
   zWalkCallArgBodies 1590+）——若 @spawn 不再是 .call，scan 的
   .call 分支不用再特判 z_spawn_kw（pcalls 候选是否还包含 @spawn？——
   11533 注释"收集层已把 z_spawn_kw call 纳入 pcalls"要查清 @spawn
   结果 const 绑定的提升是否依赖此）
2. **AstGen**：zSpawnExpr 改发新形态（allocator 单操作数 + callee +
   args 独立）
3. **Sema**：zirZSpawn 改读新结构；zSpawnInstantiateGenericZFn 的
   args_body 变纯用户实参（-1/顶替消失，param_insts 对齐简化但仍含
   隐式参数 [2..]——注意 M1 保留所以 param_insts 前 2 仍是隐式！）
4. **scan**：确认 z_spawn_kw 不再出现在 .call 后，各处 modifier 判定
   是否要清理（或保留无害）
5. **验证**：全量 328/0 + @spawn 家族（basic-spawn/nested/multi-task/
   泛型 spawn 家族）+ run-probe

## 纪律（自主模式遵守）
- 每步小改 → `./zig ast-check -t` 快速验证语法 → 行为改动 build-fast +
  全量 run-all；纯注释挑样本
- 禁止 `zig dump-zir`（OOM）；/tmp 禁用（用 work/tmp|run|log）
- run-all 直接跑或 `2>&1 | tail`；kw 过滤 `bash work/run-all.sh <kw>`
- 删除用逐簇小步 edit/python，删完 ast-check
- 每步 commit；push 前 review
- 探测表/槽序改动后：先跑 zcall/snapshot/泛型家族样本，再全量

## 完成定义
- 任务 1：帧 locals 只含真跨段 alloc；全量 328/0；样本帧尺寸对比记录
- 任务 2：@spawn allocator 独立（用户签名不变）；全量 328/0；无
  args_len-1/allocator_end 特判残留
- 文档：两任务各更新 liveness-spill.md（标记实施）与决策文档

## 执行顺序建议
1. 先做任务 1（locals spill）——机制最熟、风险可控、收益明确（帧瘦身）
2. 再做任务 2（allocator 抽离）——ZIR 形态改动，影响面广，需仔细
3. 每任务内部再分子步，每子步独立验证+commit
