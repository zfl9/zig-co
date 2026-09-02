# 会话决策（2026-09-02 C2 架构定案：探测+正式两趟）

> 状态：**✅ 已实施完成（2026-09-02 深夜）**。本文沉淀 09-02 下午的架构研究
> 结论，是 C2 两趟架构的施工图；实施记录见 `2026-09-02-C2-phaseE-impl.md`
> 与 `2026-09-02-C2-plan.md`（§5 实施清单已全部完成，矩阵 328/0）。
> 相关：`docs/sessions/2026-09-02-C2-WIP.md`（WIP 现状，已被两趟取代）、
> `docs/discussions/2026-09-02-zig-0101-async-deepdive.md`（0.10.1 对照）。

## 0. 问题回顾（为什么 C2 卡住）

C2 目标：根治旧设计 `ZIR 预扫 build Frame`（`scanZFnLocals`/`zirTypeInstLazy` 在 ZIR 声明期猜类型）。
**ZIR 期无类型信息、comptime 未求值、泛型未单态化**——此时建帧必然靠猜，后续只能打补丁（master 现状）。

WIP（`99eccb61`）尝试"Air 后扫 + 事后重写"：`analyzeFnBody` 时 pending 分流（`zirAlloc` 只记录 `z_local_tys_tmp`，落栈 alloc 记 `z_local_alloc_refs_tmp`）→ 分析完建真帧 → **bitcast 重写旧栈 alloc + 事后补插 dispatch**。实证三个不可解矛盾：

1. **分析期检查被吞**：`checkZFnCrossSuspendUse`/`zMayFailCrossSegmentUse` 在 pending 时无法判跨段（帧未建），early-return 全吞 → 真违规漏检。
2. **重放机制断裂**：`zRedriveLocals` 依赖 `z_local_insts`（分析期登记），pending 时不入 → `@yield` 重放段 use 分析期旧值（LLVM does-not-dominate 崩溃，constcast 实证）。
3. **bitcast 重写是语义 hack**：把 `alloc *T` 改成 `bitcast(槽ptr)`，插入位置与"先分析的指令流"纠缠（use-before-def、Entry/非 Entry，aligncast 实证）。

## 1. 关键架构事实（0.15.2 现状）

### 1.1 分析流水（`PerThread.ensureFuncBodyUpToDate` → `analyzeFuncBody` → `analyzeFnBodyInner`）
- `ensureFuncBodyUpToDate(func_index)`：`func.analysisUnordered(ip).is_analyzed` 为 true 直接返回（**不重分析**）。
- `analyzeFnBodyInner` 是对**实例**（`InternPool.Index`）分析；泛型模板永不进（先单态化，`funcCommon` 里 `is_generic` 分支不建帧）。
- `Sema` 是一次性对象（`analyzeFnBodyInner` 内 `var sema: Sema = .{...}`，`defer sema.deinit()`）；`air_instructions`/`inst_map`/`z_*` 全是它的字段，分析完销毁。
- `sema.z_frame_ty` 在 Sema 构造后即从 `zcu.z_fn_frame_ty.get(func_index).?` 取——**pending 实例此时拿到的是占位帧**。

### 1.2 声明期建帧（`Sema.funcCommon`，非泛型 z_fn）
```
z_fn_user_param_tys.put（用户参数类型，真）
z_fn_frame_pending.put（登记 pending）
scanZCallTargets（扫 z_call callee → getZFnFrameType(child)：child 也 pending → null → children 空）
scanZCallPromotions（ZIR 猜型 — 要删的）
buildZFnFrameType(user_params, ret, child_frame_tys(空), locals(空), promotions.tys(猜))
z_fn_frame_ty.put / z_fn_frame_func.put / buildBoundTaskType / z_any_task_ty ...
z_fn_local_tys.put（空）
```
→ **占位帧**：`params` 真、`children` 空、`locals` 空、`promotions` 猜型。供 `@spawn`/`z_call` 声明期 `getZFnFrameType` 命中。

### 1.3 `getZFnFrameType`（懒壳，`Sema.zig:1565`）
```zig
pub fn getZFnFrameType(sema, func_index) ?Index {
    if (zcu.z_fn_frame_ty.get(key)) |frame| return frame;
    if (zcu.z_fn_frame_pending.contains(key)) return null;  // pending 防环
    return zcu.z_fn_frame_ty.get(key);
}
```
pending 返回 null → 声明期 `scanZCallTargets` 拿不到 pending child 帧 → **children 空**。

### 1.4 帧类型依赖图（核心难点）
`buildZFnFrameType` 的 `children` 字段（union{c0:F0,c1:F1,...}）引用 **child 的帧类型**。`zirZCall`（分析期展开）需要：
1. child 帧类型（`getZFnFrameType(child)`）
2. parent 帧的 children 槽 ptr（`structFieldPtr(parent_frame, children.c{k})`）

**嵌套环**：parent 帧 children 要 child 帧；child 帧要 child 分析完；child 分析在 parent 分析（zirZCall）里触发 → **parent 建帧（探测趟后）需要 child 已建帧** → child 必须**先于 parent 完整建帧**。

**0.10.1 无此环**：IR 不引用帧（alloca 就是 alloca，帧排布在 codegen 落），`resolve_async_frame` 递归先 `analyze_fn_body(callee)` 再排 parent 帧，`resolve_loop_type` 哨兵防环。

**0.15.2 无法照搬**：我们的分段重放（`@yield` 拆 label/indirect_jump、resume label 后 `zRedriveLocals`/`zReloadUserParams`/`zReloadZCallResults` 重派生）是 **Sema 发射层**的，AIR 指令直接引用帧槽 ptr → **帧类型必须在 `analyzeFnBody` 开始前就绪**。

## 2. 定案：探测趟 + 正式趟（两遍完整 analyzeFnBody）

### 2.1 原则
- **编译期分析两遍完全可接受**（用户拍板：架构干净/设计正确性优先，编译慢一点没关系，运行时性能&正确性必须保证）。
- 两遍都是**完整 `analyzeFnBody`**（不是部分分析、不是回滚）——第一遍收集、第二遍正式。
- **无 ZIR 猜型、无 Air 重写 hack、无事后补插**。

### 2.2 流程（`analyzeFnBodyInner` 内，pending 实例）
```
analyzeFnBodyInner(func_index):            # 实例级，泛型模板永不进
  if is_pending(instance):                 # 声明期只登记 pending + 占位帧
      # ── 探测趟 ──
      sema_probe = 独立 Sema（z_frame_ty = 占位帧）
      analyzeFnBody(sema_probe, body)      # zirAlloc 记录 z_local_tys_tmp（Air concrete、comptime 已解）
                                           # 检查函数 early-return 全吞（探测趟不判错）
      locals_tys = sema_probe.z_local_tys_tmp → 过滤（genericPoison/comptimeOnly/hasRuntimeBits）
      frame_ty = buildZFnFrameType(真帧：真 locals + 真 promotions[后续] + children[后续])
      z_fn_frame_ty.put(func, frame_ty)    # 覆盖占位
      sema_probe.deinit()                  # 探测 Air 全丢（无回滚问题——独立对象）
      # ── 正式趟 ──
      主 sema（z_frame_ty = 真帧）继续原流程：
      setupZFnDispatch / analyzeFnBody（zirAlloc 正常 lift：z_local_ptrs[count] + z_local_insts
                                       → zRedriveLocals 重放机制正常）
      finalizeZFnDispatch ...
      return 主 sema 的 Air（一次置 is_analyzed）
```

### 2.3 为什么两个独立 Sema 而不是"重置字段"
11:13 试过"分析后回滚 air_instructions/air_extra/inst_map/block"——**回滚集合大且易漏**（官方字段 `post_hoc_blocks`/`unresolved_inferred_allocs`/`base_allocs`/`maybe_comptime_allocs`/`comptime_allocs`/`exports`/`references`/`type_references`/`dependencies`/`branch_hint`/`runtime_index` + z_* 三十余字段），漏一个即状态错乱。
**两个独立 Sema 值**（`sema_probe` 局部构造 + `defer deinit`，主 sema 照旧）——**无重置问题**。

### 2.4 幂等性（两趟共享全局状态的安全性）
- **InternPool intern**：同类型返回同 index，幂等。
- **依赖登记**（`declareDependency`）：重复无害。
- **子实例分析**（探测趟触发 z_call child / 泛型实例 / 普通调用）：`ensureFuncBodyUpToDate` 全局缓存——**探测趟触发的子实例分析是第一份（正式）**，正式趟复用。**但**：child 若也 pending → child 自己走"探测+正式"两趟（递归）→ 嵌套自底向上。
- **探测趟自身不置 func 的 is_analyzed**（在 `analyzeFnBodyInner` 内部，正式趟统一置）。

### 2.5 检查函数语义（准确性恢复）
- `checkZFnCrossSuspendUse` / `zMayFailCrossSegmentUse`：**探测趟** pending early-return 全吞（无害，探测 Air 丢弃）；**正式趟** pending 已 remove → 正常判（准确报错）。
- 现有 early-return（`Sema.zig:6158`、`checkZFnCrossSuspendUse` 开头）**保留**——它保证探测趟不误报。

### 2.6 与 WIP 的差异（删什么/改什么）
- **删**：`analyzeFnBodyInner` 的"事后建帧 + bitcast 重写 + 备份/重插 dispatch"整块（`z_local_alloc_refs_tmp` 用途消失）。
- **改**：`analyzeFnBodyInner` pending 分支 = 探测趟（独立 Sema）→ 建真帧 → 正式趟（原流程）。
- **保留**：`zirAlloc`/`zirAllocMut` 的 pending 分支（探测趟只记录——但正式趟 pending 已 remove，走 `!pending` 正常 lift）；`z_local_tys_tmp`（探测趟收集用）；`toSemaError`；Liveness debug 打印（保留，配合 `--verbose-air`）。
- **`zirAlloc`/`zirAllocMut` 待确认**：探测趟的记录是否完整（含 `const` 显式 alloc 的 `pa/p`——09-02 早间取证 `ZALLOC` 仅见 `arr` 1 次，`pa/p` 未入 `tys_tmp`，疑 `func_is_z_fn` 置位时机——需在探测趟验证）。

### 2.7 探测趟的"收集完整性"
探测趟必须走完整 `analyzeFnBody` 才能不漏 alloc（alloc 可在循环/分支/泛型展开深处）。探测趟的帧相关发射（`zEnterResumeSegment`/`zirZCall`/`analyzeRet`）在占位帧下跑——WIP 已实证能跑完不崩（basic-3yields 等能分析完，只是后续重写崩）。**占位帧的 index/params/result 字段真实**，`zRedriveLocals` 因 locals 空跳过——探测趟不要求正确，只求收集全 + 不崩。

## 3. 嵌套 z_call 的帧依赖图（独立工作单元，不在首轮）

### 3.1 问题
parent 帧 children（union{c0:F_child,...}）引用 child 帧类型。child 也 pending 时：
- 声明期 `scanZCallTargets`：`getZFnFrameType(child)` → null → **children 空** → parent 占位帧无 child 槽。
- 分析期 parent 探测趟 `zirZCall(child)`：需要 child 帧 + parent children 槽 → 都没有 → 崩。

### 3.2 候选解法（未定稿，需单独设计）
- **A. 自底向上递归**：parent 探测趟的 `zirZCall` 降级为"只触发 child 完整两趟（ensureFuncBodyUpToDate 递归），不发射 children 操作"；探测趟结束 → `scanZCallTargets` 重扫拿 child 真帧 → parent 建帧。**zirZCall 需 pending 降级模式**（工作量大，易漏）。
- **B. 延迟 z_call 展开**：探测趟 z_call 完全不展开（只记 target），正式趟展开（正式趟 children 已就绪）。探测趟的 body 结构与正式趟不同 → 收集仍完整（alloc 扫描与 z_call 展开无关）——**但正式趟要重分析 z_call 展开**，需 z_call 在探测趟"跳过但继续分析参数/后续"。
- **C. child 帧先建骨架再回填**：InternPool struct 不可变 → 不可行。
- **D. 声明期触发 child 完整两趟**：`scanZCallTargets` 里对 pending child 直接 `ensureFuncBodyUpToDate(child)`（非泛型 child 无上下文依赖，可声明期触发）——**child 帧先于 parent 建好** → parent 占位帧 children 就有真 child 帧。泛型 child 在实例化点触发。
  - 风险：声明期触发分析（`ensureFuncBodyUpToDate`）是否安全（类型上下文/依赖环）——0.15.2 分析是惰性可任意点触发的（官方机制），需验证。
- **倾向**：D（声明期触发 child 两趟，parent 占位帧 children 直接引用 child 真帧）最干净——依赖图变成"调用图自底向上，声明期即可定 children"。**需验证声明期触发的可行性 + 泛型 child 实例化时序**。

### 3.3 首轮范围（不含嵌套）
首轮只做**单函数（无嵌套 z_call）**的两趟：aligncast/basic-3yields/locals-*/stress-* 等大量测试是单函数。嵌套（`zcall-nested`/`zcall-nested-3depth`/`promote-nested-depth` 等）待依赖图方案定稿后接入。

## 4. Debug 手段升级（已落地的改进，保留）

1. **`--verbose-air` 提前 dump**（`Zcu/PerThread.zig` `runCodegenInner`）：dump 移到 `Liveness.analyze` **之前**（传 `liveness=null`）——Liveness panic 时也能看到崩溃函数的完整 AIR（此前 dump 在 analyze 后，panic 直接吞掉 AIR）。已实证：`./zig build-exe tests/constcast-cross.zig -fno-emit-bin --verbose-air` 能看到 `job` 完整 AIR。
2. **`--debug-log liveness`**：Liveness 的 `log.debug`（scope `.liveness`）panic 前完整输出 live_set 轨迹（含每指令 add/remove）。已实证可见。
3. **Liveness.zig 的 live_set 残留打印**（`data.live_set.count() != 0` 时打印 live 指令 + tag 后 unreachable）：保留——比纯 assert 有用（panic 时输出残留清单）。
4. **`--verbose-llvm-ir="-"`**：LLVM "does not dominate" 崩溃时 dump 函数 IR 定位（已实证 constcast）。
5. **`ast-check -t`**：发射 ZIR 文本（禁 `dump-zir`，OOM）。已实证 `alloc_mut(@u32_type)` 等可读。
6. 常规：`bash work/build-fast.sh`（增量 ~4-5m）+ `bash work/run-all.sh`（不带 ALLOW_STALE）。

## 5. 实施清单（首轮：单函数两趟）

- [ ] `PerThread.analyzeFnBodyInner`：pending 分支改造为"探测趟（独立 Sema）→ 过滤 locals → buildZFnFrameType 真帧 → put 覆盖占位 → 正式趟（原流程）"；删 WIP 事后重写块。
- [ ] 探测趟 Sema 构造：参数/block/inst_map 预分配等初始化逻辑与主 Sema 重复——抽 helper 或复制最小集。
- [ ] 验证 `zirAlloc`/`zirAllocMut` pending 探测趟对 `const` 显式 alloc（`pa/p`）收集完整（早间疑点：`func_is_z_fn` 置位时机）。
- [ ] `z_local_tys_tmp` 过滤（genericPoison/comptimeOnly/hasRuntimeBits）后喂 `buildZFnFrameType`。
- [ ] 正式趟 pending 已 remove → `zirAlloc` 正常 lift + `z_local_insts` 登记 → `zRedriveLocals`/重放机制正常。
- [ ] 验证：`run-all -j1 aligncast` → PASS；`run-all -j1 basic-3yields` → PASS；`constcast-cross`（dominate 崩）→ PASS。
- [ ] 全量 `run-all`（328 基线）回绿。
- [ ] 嵌套 z_call 依赖图方案（§3.2 D）单独设计 + 实施。
- [ ] 清理：Liveness debug 打印决策（保留 or 还原 assert，随全绿后定）；`git diff` 自审；commit + push。

## 6. 参考锚点

- `Sema.zig`：`funcCommon`（15442，声明期占位帧）、`getZFnFrameType`（1565）、`buildZFnFrameType`（1467）、`scanZCallTargets`（1884）、`zirAlloc`（8963）/`zirAllocMut`（9037）、`checkZFnCrossSuspendUse`（~38600）、`zMayFailCrossSegmentUse`（6156）、`zRedriveLocals`（25874）、`zDeriveLocalPtr`（~25747 pub）、`zEnterResumeSegment`（~25708）、`z_local_tys_tmp`/`z_local_alloc_refs_tmp`（C2 新增）。
- `Zcu/PerThread.zig`：`analyzeFnBodyInner`（~2856）、`ensureFuncBodyUpToDate`（~1650）、`setupZFnDispatch`（3316）、`finalizeZFnDispatch`（3490）、`runCodegenInner`（~4940，verbose-air 已提前）。
- `Sema.zig` `deinit`（1209）：Sema 字段全清单（两个独立 Sema 无重置问题）。
- 0.10.1：`docs/discussions/2026-09-02-zig-0101-async-deepdive.md` §4（resolve_async_frame）、§8（对照表）、§10.1（C 补齐 4 项）。

## 7. 环境/纪律

- 分支：`z-architecture-lazy-frame`；build：`bash work/build-fast.sh`（增量 ~4-5m，自带重定向）；test：`bash work/run-all.sh`（禁 ALLOW_STALE）。
- 禁 `/tmp`（用 `work/tmp`）；管道 `set -o pipefail`；改后 `git diff` 自审；`--verbose-air` 提前 dump 已落地。
- 编译期两遍可接受；**运行时性能&正确性优先**；**无 ZIR 期 Z 语义介入**（类型/comptime 未就绪）。
