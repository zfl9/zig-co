# 2026-09-03 大瘦身与干净设计评审（15a2fd51 → 7673d640）

> 基线：上游 0.15.2 入库 `15a2fd51`；当前 `HEAD 7673d640`（master，334/0）；已剔 `V86 backend-slim` 噪音（`arch/sparc64` 等 -7643）。

## 1. 改动总览（`work/zig-src` 核心 +7325 -299 net +7026，剔瘦身）

| 文件 | + / - | 净 | 说明 |
|---|---|---|---|
| `Sema.zig` | +6312 -41 | +6271 | 86% 增量，见 §2 |
| `PerThread.zig` | +649 -40 | +609 | 非泛型探针 while5 迭代、泛型占位→真帧 |
| `Zcu.zig` | +183 -62 | +121 | `z_fn_probe_*` 6 张表 |
| `InternPool.zig` | +81 -32 | +49 | `Frame/Task` 类型 |
| `Air.zig` | +52 | +52 | `z_yield/z_spawn` AIR tag |
| `Air/Liveness*.zig` | +70 | +70 | 跨段特赦/校验 |
| `Ast/Parse/AstGen` | ~+500 | | `z_fn/z_yield/z_call/z_spawn` 4 关键字+9 Ast tag+ZIR 复用 |
| `x86_64/CodeGen` | +417 | | 帧地址、状态机 switch、重载 |
| `llvm.zig` | +139 | | 帧 lowering |
| 其余 | ~+30 | | `Compilation/Config` 等 plumbing |

瘦身噪音（已隔离）：`arch/sparc64/* + codegen/*` +573 -7643 net -7070，删 sparc64 后端、收敛 codegen 到 LLVM+C，与 z_fn 无关。

## 2. Sema 新增 45 个 fn z* 分族

- **A 帧型 6 个** `buildZFnFrameType/buildTaskHeaderType/buildBoundTaskType/getZFnFrameType/...` ~400 行 — 必需，GCC/LLVM/Rust/Zig0.10 同有。
- **B 猜型家族 已删** `d590c83c` 删 1117 行（`scanZFnLocals/zInferredLiftTy/zCallResultTy/zSnapDestTy/plainCallRetTy/...`）— 现 `scanZCallPromotions` 仅结构 walk + 查探针表，已干净。
- **C 重算 22 个** `zCheckCrossSegmentUse/zNotePromotedResolve/zRegisterDependent/zReanalyzeDependents/zChainRoot*/zBlockReplaySafe/zPureChainReplayable/...` ~2200 行 — 把 `var` 写内存也当纯值重算，`acc+=tmp1` 被重跑才连带 `tmp1`，需 5 轮迭代补。
- **D 快照尾槽 10 个** `zPromotePlainCallResult/zPromoteConstSnapshotRead/zUserStoreBetween/zAirMemReadDirty/zDependentSnapshotDirty...` ~1500 行 — `const v=arr[0]` 脏检查二分。
- **E 探针 5 个** `zProbeRecord*/scanZCallTargets/scanZCallPromotions` ~600 行 — 收 alloc 活 + const 类型表。
- **F 取消/错误/计算goto** ~400 行。

## 3. 对标成熟编译器

- **GCC coro.cc ~500 行 / LLVM CoroSplit ~2000 行**：`live = LiveIn(succ(suspend)) ∩ defBefore` → `alloc` spill，**0 重算、0 猜型**，复用既有 Liveness。
- **Rust async**：糖成 `enum State{0{...},1{...}}` 字段=活变量，**0 重算**。
- **Zig 0.10 async**：`suspend` 直接 `store frame`，`var` 全进帧，`hasRuntimeBits` 即判，**0 重算**，~2000 行（含堆分配）。
- **当前**：功能对（334/0），但 C+D 约 3700 行为“重算补猜型”的绕路；`tmp1` 案例证 `var` 不该重算。

## 4. 大瘦身干净设计（目标 Sema 回 ~600 行）

**原则**：`var` 内存语义与纯值分离；复用 `Air.Liveness`；单趟定 truth。

1. **删 C 对 var 的重算**：`zRegisterDependent` 仅接受 `zAirPureRecomputable` 为真且结果在 `yield` 后活；`store/add` 写内存的永不登记。`tmp1` 不连带，5 轮迭代自然消失，`zChainStackLocalRoot` 迭代可删。
2. **D 合并为“活 const 即尾槽”**：`const v` 若 `def<yield<use` 且无显式 `var: T`，直接尾槽 spill，删 `DirtyFull/Transform` 分支，快照检查简化为 `liveConst -> spill`。
3. **E 只收活**：探针只存 `Air->ZIR` + `cross`，`Type` 用分析后真实 `Type`，`z_fn_probe_const_tys` 保留但仅服务 D 的尾槽类型，不作猜型。
4. **用 Liveness 替代手写 def<use**：`PerThread` 探针后直接用 `Liveness.liveIn` 求 `alloc` 活，过渡期保留 `z_alloc_seq/z_inst_seq` 作校验，稳定后删。

**实施顺序**：① C-1 行级开关（store 不重算）→ 测 `probe-min6` 与 334/0；② D 合并；③ E+Liveness 替换，文档与 `run-all` 全绿即合。

## 5. 下一步行动

- 本文档为决策锚点；下一步按 §4.1 切小步改 `Sema::zRegisterDependent` 与 `zCheckCrossSegmentUse`，先验证 `tmp1` 不进帧且 334/0。

## 6. 2026-09-03 补充审视：能否 AIR 层完全 lowering？（Sema 最少介入）

### 盘点补充（15a2fd51→7673d640 完整）
- Sema ~88 新 fn z*，Zcu 17 张表，Air +7 tag（indirect_jump/label/label_addr/z_load_frame_root/z_load_task_root/z_store_index），AstGen/Parse +555，InternPool Frame/Task，x86_64 +435，llvm +144。
- 结构结论：跨段管理全部堆在 Sema 分析期逐指令特判，无单一 pass。

### AIR-only 是否可行？—— 结论：**不能完全**，两个死结：
1. **类型先行死结**：`@spawn`/`z_call` 处返回类型 `*Task(F)` 必须在分析点确定；`F`（帧）字段 = 函数体 locals 类型 → 依赖函数体分析结果。Zig 类型 InternPool **不可变**、无 RAUW → 无法"先占位后填字段"。=> 至少一趟 Sema 预分析（探测/占位）是类型系统本质要求。
   - 对照：LLVM CoroSplit 能在 IR 层做是因为 LLVM IR 类型可重建/后填；Rust 用 `impl Future` 不透明逃开；GCC **前端**（cp/coroutines.cc）建帧 record type —— 佐证帧类型必须前端建。
2. **Air 不可变死结**：Air 由 Sema 一次生成直接给 codegen，无重建 pass 先例（无 RAUW/重映射基建）；spill 需插入 store/load、dispatch 需改签名 → 需先建 Air 重建器（大工程）。

### 可行的中间态（值得做）：
- **Sema 只留两件事**：① 直通分析（@yield 普通指令、不做跨段特判、locals 全栈 alloc）；② 一趟"探测"仅取帧类型所需类型集。
- **决策后移为 pass**：spill/promote/dispatch/快照判定放 Sema 后、codegen 前的独立 pass，复用 `Air.Liveness`（活分析现成）。
- 收益：Sema -3000~4000 行，17 表→~3，5 轮/跨段守卫/快照脏全删，与 LLVM CoroSplit 同构。
- 风险：帧类型先行仍需探测趟（不可省）；pass 若改 Air 需重建基建，若只读 Air 则需 llvm 后端配合按"帧规格"发码。

### 可选路径
- A. 全 AIR pass（建 Air 重建器）——最像 LLVM，工程最大。
- B. 探测趟 + 后端规格 pass——Sema 砍半、可控。
- C. 保守：Sema 内按 D1-D3 瘦身（去 5 轮、纯值才重算、Liveness 化）。

## 7. 2026-09-03 架构对齐：FrameLayout 合并设计（待讨论定稿）

### 7.1 用户模型对齐（代码实证）
- `@spawn(alloc, f, args) -> !*@Task(f)`；用户只用指针 `*@Task(f)/*@Task(t)/*@Task()`。
- `@Frame(F) = extern struct { index: usize, params: struct{p_i...}, locals: struct{l_i...}, result: T }`，非 leaf 增 `children: union(c_i: F_i)`（bare union, auto, runtime_tag=none）。
- 用户**从不**按名访问帧字段（无字段访问、无值持有）；`z_call foo(args)` 是唯一子帧用法（朴素串行 call，无多帧并发）。
- 实证点：`buildBoundTaskType`(1534) / `buildZFnFrameType`(1476) / `buildFieldUnion`(1378, bare) / `zirZCall` 同步分析 callee + union 建 children / `zirZSpawn`(11338) / probe 趟(PerThread 3063, zProbeGenericZFnInstance 10812) / `zDeriveParamPtr/LocalPtr`(24868/24954)。

### 7.2 关键结论（已讨论对齐）
1. **opaque 化不可行**：caller 的 children union 需要 callee 帧 concrete size/align → 布局必须在 Sema 期先行 intern。`@Frame(F)` 对用户不可见已成立；"全 opaque（[N]u8 成员）"改动大收益零 → 否决。
2. **真架构债**：不是"帧是否物化"，而是 **17 张 Zcu 表 + 占位帧 + 5 轮迭代趟的组织混乱**。
3. **方案**：合并成一张 `FrameLayout` 记录（fields 类型列表 + size/align + spill 集 + promotions 表），probe 趟一次产出，正式趟与 codegen 只读。

### 7.3 FrameLayout 合并设计（草案）
- `FrameLayout` = func_key 维度的唯一记录：
  - `frame_ty`（intern struct，或布局字段列表）
  - `local_tys / spill 集（cross）`（已过滤、重编号后）
  - `param_tys`（过滤 comptimeOnly）
  - `promotions`（promoted_zcalls / plain_calls / snapshot_reads / tys）
  - `user_ret_ty`、`task_ty`（bound）
- 替换：`z_fn_frame_ty/z_fn_local_tys/z_fn_promoted_tys/z_fn_promoted_zcalls/z_fn_promoted_calls/z_fn_snapshot_reads/z_fn_user_param_tys/z_fn_task_tys/z_fn_user_ret_ty` 等 17 张表 → 1 map。
- probe 趟一次产出后：正式趟与 codegen 只读，删占位帧覆写/重 scan 逻辑。
- 5 轮迭代：待 D1（纯值才重算）验证后可去。

## 8. 2026-09-03 架构定案：@Task(T) = {header, state} + 布局后移 P 方案

### 8.1 用户模型定案（用户拍板，代码实证）
- `@Task(T) = struct { header, state: tagged union }`，其中 `state.done` 的 value 即返回结果 T。
- T = 目标 z_fn 的返回值类型（声明期已知，零函数体分析）。
- `@spawn` 返回 `*@Task(T)`；用户只用指针，`t.result` 语法不变（302 tests 兼容）。
- root_frame / 帧布局彻底退出用户类型，变编译器私有布局记录（FrameLayout）。
- 依据：docs/discussions/2026-09-02-zig-0101-async-deepdive.md（state/done 原设计）+ 代码实证 `"result"` 4 处深访问（1525/2591/11888/24622/33573）。

### 8.2 size 回写（alloc 的 size 常量）——正确方向，查 0.10.1 @frameSize 参考
- @spawn 的 `allocator.alloc(size)` 中 size 现为 AIR interned 常量（Sema 期必须知）。
- 0.10.1 `get_async_frame_align_bytes` / frame 分析在 `type_resolve(ResolveStatusSizeKnown)` 才定 size → **@frameSize 确实是完整分析后才确定**（参考点：stage1_analyze.cpp 4781/4911）。
- 若 AIR 不可回填 → 需保留"先算 size 再 alloc"（probe/布局表先行）或 AIR 后期重写。

### 8.3 P 方案（整体后移独立 PASS）解锁条件
- ✅ 已解锁：result 移 state（用户类型与帧布局解耦）
- ⏳ 待解锁：size 常量回写（AIR 可变/后期回填）→ 核心障碍
- 解锁后：Sema 完全不感知 z 语义（@yield 当普通同步控制流），spawn/z_call 只排边，帧布局/spill/dispatch 全在独立 pass（对标 LLVM CoroSplit）。
- 收益：Sema -5000 行、port 到新版 Zig 只需改 pass 与少量 ZIR tag，用户语义干净。

## 8.4 zirZCall 真实 lowering 实证（11670-12040 读码）

zirZCall 结构（真实代码）：
1. 同步分析 callee（ensureFuncBodyUpToDate）→ callee 定稿帧
2. child_ptr = &parent.frame.children.c{k}（子帧嵌 caller 帧内 union，非独立堆）
3. 首入：args store 进 child.params；child.index = 0
4. resume label l_k（computed-goto 落点；重放时跳过构造，子帧 index 自驱）
5. 重发 child actor：(task, child_frame) → analyzeCall → sig = u8（zYieldSignal 0/1）
6. cmp(sig,0) cond_br：yield(0) → store parent.frame.index=&l_k + indirect_jump 统一出口(ret 0)；done(1) → 落 block 继续
7. result_ref = load(children.c{k}.result)
9b. zPromoteZCallResult：结果可能跨后续挂起 → locals 尾部槽
9c. cancel 传播：load(header.canceled) → 置位 → store index=&ldone + jump done 尾
10. z_yield_seq += 1

### 与用户模型逐点对齐
| 点 | 用户模型 | 真实代码 |
|---|---|---|
| u8 信号 | callee 真返回 u8（0=yield/1=done） | 一致：sig=analyzeCall(actor)，cmp(sig,0) |
| 级联 | 每层真 return | 子帧嵌 caller union + 子帧自驱 computed-goto；yield 时 caller 存自己 index + ret 0；恢复=从 root 重进 + 重发 z_call |
| cancel | 逐层传 | header.canceled + z_call 后检查（ztask z__do_return 语义） |
| children union | 单活子帧串行 | 一致：union c{k}，k=z_call_count |

### 后移边界（P 方案下 Sema 残留面）
zirZCall 全部 = call + cmp(sig) + 条件挂起/继续；帧布局只用于 children/params/result 寻址。
布局表化后 Sema 只剩：
  child_sig = call(actor, child_frame_ptr);      // 普通调用返 u8
  if (child_sig == 0) { store my.index = l_k; return 0; }   // 级联挂起
  result = load(child.result)                    // 表寻址
callee 内部布局 Sema 无需知道 → 后移边界清晰。

## 8.5 独立 PASS 天然兼容 comptime（实例化已前移）——实证

### 论断成立（代码实证）
- comptime 全部在 Sema 期求值：`.param_comptime/.alloc_comptime_mut/.comptime_*` 在 analyzeBodyInner dispatch（2890 区）内 `block.isComptime()` 分支处理。
- 泛型在 Sema 期实例化：zirCall/@spawn 泛型 → instantiateGeneric / zSpawnInstantiateGenericZFn（10988 区）→ comptime_args 固化成独立实例 func（generic_owner + comptime_args），每实例单态。
- → **PASS 介入时 AIR 已单态、comptime 已求值、类型全 concrete**；PASS 不需要懂泛型/comptime。
- 注意：每泛型实例 = 独立 func_index + 独立 FrameLayout（17 表本就是 func 键）；实例化爆炸成本在 Sema 期，PASS 不增加。

### 措辞修正：不是"切段"，是"插 label + 入口计算 goto dispatch"
- @yield/z_call 不需要把 CFG 切成多段；只需在挂起点后插入 **resume label**，并在函数入口放 **computed-goto dispatch**（switch frame.index → 各 label）。
- 保存现场 = store frame.index = &label；恢复 = 入口 dispatch 跳到 label。
- 控制流仍是单函数体线性展开（label 之间是 fall-through），无多段跳转图。

## 9. 2026-09-03 实施前最后系统性盘点（PASS 化核心目标）

### 9.1 当前 z 语义落点分布（代码实证）
| 层 | 落点 | 量 |
|---|---|---|
| Sema 专属 fn | `fn z*/zirZ*/scanZ*/buildZ*/setupZ*` | 74 |
| Sema 核心 fn 内钩子 | analyzeBodyInner（每指令 zMayFailCrossSegmentUse+zRegisterDependent+reanalyze）、resolveInst（zCheckCrossSegmentUse+zNotePromotedResolve）、zirLoad/zirStore/zirAlloc/zirRetNode/zirTry/zirCall/zirValidateConst | 8 函数 |
| Sema z 字段/分支 | z_* 30+ 字段、func_is_z_fn 引用 | ~510 |
| Zcu 表 | z_fn_* | 17 |
| codegen | 自研 x86_64 已删（V86）；LLVM 后端 llvm.zig | ~20 处 |

### 9.2 障碍清单（修正后）
1. **z AIR tag（降级为几乎免费）**：LLVM 层每个 tag = 原生能力直映射
   - z_load_frame_root = args[1]（函数第 2 参，SSA fresh，零成本）
   - z_load_task_root = args[0]
   - z_store_index = store(val, args[1])（普通 store，offset 0）
   - label_addr = blockaddress+ptrtoint（LLVM 原生 computed goto）
   - indirect_jump = inttoptr+indirectbr（LLVM 原生）
   - → 无 regalloc 残留问题（自研 x86_64 已删，之前引用是过时概念）。
   - 真成本 = Sema 发射时机/顺序（z_yield_jumps/z_cancel_jumps 回填、label 前插 br、targets 列表）→ PASS 统一承担即可。
2. **Sema 74 fn 机制搬迁**（pass 承担）：段管理（zEnterResumeSegment/zRedriveLocals/zReloadZCallResults/zReloadUserParams/zReanalyzeDependents）+ 提升（zPromote*/zReplay*）+ spill 判定（zCheckCrossSegmentUse/zRegisterDependent/z_alloc_seq/z_inst_seq，pass 用 Liveness 重做）。
3. **Sema 核心 8 函数钩子移除**：移除后 Sema 回归纯 zig；跨段拒绝/提升改 pass 报错（错误时机后移，须保错误质量）。
4. **ZIR/AstGen 层保留**：z_yield/z_call/z_spawn 是用户语言特性，词法+tag 保留。
5. **错误/defer/cancel 跨段**：zirTry/zirRetNode 跨段 + header.canceled 传播，pass 重实现（~400 行）。

### 9.3 渐进 PASS 化边界（定案）
- Sema 保留：@spawn/@yield/z_call 的 ZIR→AIR 翻译（普通 call+cmp+条件返回 + Task={header,state} 用户类型 + 少量 z tag 发射），**不做**跨段分析/提升/spill/重派生。
- 独立 pass（Sema 后）：读 AIR（含 z tag）→ 帧布局/spill 集/提升/重派生 → 输出布局表（codegen 消费）。
- codegen：认布局表（LLVM tag 免费映射）。
- 目标：Sema 74 fn → ~10（翻译层），17 表 → 1 布局表，analyzeBodyInner/resolveInst 钩子全删。
- port 新 Zig：只重写 pass 的 AIR 适配层 + 少量 ZIR tag。

### 9.4 PASS 天然兼容 comptime（§8.5 摘要）
泛型实例化与 comptime 求值全在 Sema 完成 → PASS 见到的 AIR 单态/concrete；每泛型实例 = 独立 func_index + FrameLayout，PASS 按 func_index 处理，不增加实例化成本。不需要"切段"——只需插 resume label + 入口 computed-goto dispatch。

## 10. defer 机制澄清（障碍移除）——@yield 无需 defer 特判

### 实证：Zig 0.15 defer 是 AstGen 展开，不是 Sema 出口机制
- `defer body` → `deferStmt`(AstGen 3167) 生成 Scope.Defer（记录 body 的 ZIR extra index/len）。
- `return` → `ret()`(AstGen 8200+) 调 `genDefers(gz, defer_outer, scope, .normal_only)` —— 把所有在作用域内的 defer body 逐层复制展开到 ret_node 之前。
- 结论：defer 执行 = 编译期把 defer body 复制到每个用户 return 出口前（非运行时栈）。

### 推论：@yield 的 defer 抑制天然成立
- defer 展开只发生在 AstGen 的 ret() —— 只针对用户写的 return 语句。
- @yield 在源码不是 return → AstGen 不会为它展开 defer。
- z_fn { defer cleanup(); @yield(); return x; }：
  - @yield lowering（store index + ret 0）由 Z 模块做，AstGen 不展开 defer ✅
  - return x → AstGen 展开 defer（cleanup 复制到 ret 前）✅
- 语义自动正确：yield 不触发 defer、return 触发 defer —— 零特判。

### 修正
- 先前 §9.2 障碍 5 中"@yield 的 defer 抑制需 Sema 小特判"是误判（defer 想成 Sema 出口机制，实际是 AstGen return 展开）。
- 正确架构：Sema 只需发射 yield/spawn/z_call 原语；defer 语义由 AstGen 的 return 机制自动保证。
- 补充：Sema 侧唯一注意点 = z_fn 的 return 要被 AstGen 正常展开 defer（用户 return 语义不变），@yield 不产生 return ZIR。

### §10 补充：yield = 保存恢复地址 + 裸 ret（概念定案）
- @yield lowering：store frame.index = &resume_label; ret 0（真实退出函数调用）。
- resume = 重新调用 z_fn → 入口 computed-goto dispatch 读 frame.index → indirectbr 到 resume_label。
- defer/errdefer 均不触发（AstGen 只在用户 return 展开 defer；@yield 非 return）。
- 现状差异：yield 分支经 indirect_jump 汇聚到统一出口 lyield: ret 0（zEmitSuspendExit 注释：AIR Liveness 把中间 ret 当函数终结、清空 live set 会杀挂起点后要用的值）—— 单函数体 AIR 架构的 Liveness 工程约束，非语义必需。
- 新架构（独立 pass + LLVM）：每 yield 点直接 store + ret 0 即可（LLVM 原生多 ret；每次 resume 独立调用，无 AIR Liveness 线性传播问题）→ 模型比现状更简单。

## 11. 新架构下"跨段拒绝"消失（障碍 9 移除）

### 定案
- 旧架构拒绝（snapshot violation："bind it to var: T"）根源：spill 机制只覆盖 var(alloc)，不覆盖 const SSA 中间值 → 用拒绝当逃生口。
- 新架构（独立 pass + 全自动 spill）：live across suspend 的值一律 spill 进帧（LLVM CoroSplit 标准行为）。
  - const v = arr[0]; arr[0]=9; @yield(); use(v) → v 段 0 store 帧槽，resume load 得 5 → 快照语义天然成立，零拒绝。
- 合法 Zig 程序 → 全部编译通过（跨段活值自动 spill，用户零负担）。
- 唯一拒绝 = z_fn 递归（帧自引用/size 无限）—— 与现有 fail-zfn-recursive(expect-fail) 一致。
- 快照类 19 tests（snapshot-field-mid-mutation 等）= 正确通过，非拒绝。

### 连带删除（新架构不再需要）
- V66.5 快照守卫 / V70 dirty / zUserStoreBetween / zAirMemReadDirty / zDependentSnapshotDirty*
- zSnapLocalScope/zRestoreLocalScope/zMarkUserStoresBegin/End（快照脏窗口）
- ~1500 行 + 相关补丁链（V67/V70/V75 等快照族）

## 12. 最终架构形态定案：新增 z_*.zig 模块为主，Sema 接口化

### 目标
z fork 核心代码量都在**新增 .zig 模块**；已有模块（Sema/Air/ZIR）只做**接口式轻量适配**。Port 新 Zig 时核心模块随迁，Sema.zig 本体零冲突（fork 只改接口行）。

### 代码实证（可行性）
- z_fn 在 Sema 类型层已是普通函数：`funcCommon` 收到 is_z_fn → actor_ret_ty = u8（信号），用户 T 拆存 z_fn_user_ret_ty 表（Sema 31631-31648）。
- @yield/z_call/@spawn = 普通原语（ret u8 / call / alloc+call）。
- 机制（spill/提升/dispatch/layout/size回填）全在 pass。

### 模块划分
```
新增（核心，~2000-3000 行）：
  z_astgen.zig    —— AstGen 侧 z 语法（或并入 AstGen 小适配）
  z_sema.zig      —— 被 Sema 在 3-5 点调用：zirCall 识别 z_call、zirZSpawn、zirZYield、is_z_fn 拆 T
  z_lower.zig     —— 独立 pass：AIR 改写/layout/spill/dispatch/size 回填
  z_layout.zig    —— FrameLayout 表（取代 17 张 Zcu 表）

已有模块改动（接口化，~50 行）：
  Sema.zig        —— 5 个调用点 + is_z_fn 标记
  Zir.zig/Air.zig —— +tag（数据定义）
```

### 收益
- Sema 本体：74 fn + 30 字段 + 510 分支 → **5 接口调用点**
- Port 新 Zig：只改 z_sema 的调用点适配新 API；Sema.zig 零冲突
- 心智：z 语义收进独立模块，与核心解耦

### 已确认的架构前提（§8-11）
1. Task(T)={header,state}，用户只用指针，t.result 语法不变
2. @yield = 裸 ret（store index + ret u8=0），defer 由 AstGen 天然保证
3. 无跨段拒绝：合法程序全编译，跨段活值自动 spill（LLVM CoroSplit 式）
4. LLVM 后端 z tag 免费映射（args/blockaddress/indirectbr）
5. comptime 已前移，pass 只见单态 AIR
6. x86_64 196k 残留待删
7. size 回填 = AIR 点替换（interned 常量换 arg 引用），非重编号

### §12 补充：AIR 重写基础设施归属（定案）
- **在 z_lower.zig 内部**（私有工具），不进 Air.zig/Sema.zig。
- 理由：
  1. AIR 重写是 z lowering 私有能力（只有 z_lower 需要改 AIR，普通 Zig 函数不碰）。
  2. z_lower 改写的是自己刚生成的 AIR（label/store/indirectbr 自己插的），最清楚哪些 inst 可改。
  3. 避免污染核心（Air 是纯数据结构，无需改其逻辑）。
- 挂载点（代码实证）：`PerThread.analyzeFnBodyInner` 尾部（resolveFnTypes 后、return Air 前，PerThread ~3350 区）：
  ```zig
  return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
  ```
  → 插入 `if (is_z_fn) air = z_lower.lower(air);`（1 行接口）。
- Air.instructions/extra 均 pub，z_lower 直接操作，无 Air.zig 改动。
- 形态：
  ```
  z_lower.zig:
    pub fn lower(func, air) !Air    // Sema 后 codegen 前
    fn computeLayout(air) FrameLayout
    fn insertDispatch(...)          // 入口 computed goto
    fn insertLabels(...)            // yield 点后插 label
    fn rewriteAllocSize(...)        // size 点替换
  ```
- 模块占比（代码实证 4316 行 z 代码）：z_lower ~50-55%（2200-2500 行），z_sema ~15%（翻译层），z_layout ~16%（帧类型），快照族 ~18% 删除。AIR 重写辅助计入 z_lower。

### §12 补充 2：AIR 重写本质 = 展开 z 原语为 LLVM 认识形态（定案）
- z 原语在 ZIR/AIR 的真实形态（代码实证）：
  | 原语 | ZIR | 语义 |
  |---|---|---|
  | @yield | suspend_block（.pl_node，body 一个 break_inline）| 挂起点标记 |
  | z_call foo() | .call + modifier=.z_call_kw | 普通 call + 修饰位 |
  | @spawn | 特殊 builtin | alloc + call |
  | z_fn | .func + is_z_fn bit | 普通函数 + 标记 |
- 当前 Sema 已展开成（要移给 z_lower 的）：suspend_block→label_addr+z_store_index+indirect_jump+ret 0；z_call→同步分析 callee+children 槽+call+cmp+condbr；入口→setupZFnDispatch 的 computed-goto 序列；帧→buildZFnFrameType extern struct。
- 目标：Sema 只发原语 + 元数据；z_lower 展开：
  ```
  suspend_block → store frame.index=&L; ret 0; L:(resume label)
  z_call        → call(actor); cmp sig; condbr → 级联挂起/继续
  入口          → load index; computed-goto dispatch
  spawn         → 回填 alloc size
  ```
- 只需考虑 LLVM（importBackend 只认 .stage2_llvm/.stage2_c；x86_64 死代码）：label_addr(blockaddress)/indirect_jump(indirectbr) 均 LLVM 原生，零后端适配。
