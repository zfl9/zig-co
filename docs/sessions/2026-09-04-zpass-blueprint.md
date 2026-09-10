# z-pass 新架构施工蓝图（z-pass 分支顶层设计）

> 日期：2026-09-04；分支：z-pass（自 master fc300ecc 切出，master 冻结为旧架构参考）
> 参考：`2026-09-03-slim-review-and-plan.md`（§1-12 定案）、`2026-09-04-z-inventory.md`（现状盘点）、
>       `2026-09-04-framelayout-design.md`（表语义/生命周期）
> 语义契约：334 tests 不动（run-all 334/0）+ run-bug 0/2/1

## 0. 战略

- **语法层**：与 master 相同（只收敛优化，不重写）—— AstGen 的 z 语法已最小
- **Sema 层**：最小侵入（不可能 0，但控制范围/量）—— 只留"类型识别 + ZIR→AIR 原语翻译"
- **lowering 机制层**：**删旧写新**（不在中间态停留）—— 新写独立 pass `z_lower.zig`
- 新架构必须是**独立 PASS**，对上游语义/逻辑/源码做最小修改/侵入/耦合

## 1. 三层清单（施工边界）

### 1.1 保留（继承 master，只收敛）
| 内容 | 位置 | 理由 |
|---|---|---|
| z 语法（z_fn/z_call/@yield/@spawn 等） | AstGen/Zir/Parse | 语言层，天然 |
| z AIR tag（label/label_addr/indirect_jump/z_store_index 等） | Air.zig | LLVM 免费映射 |
| @Task(f)/@Task()/@Frame 类型构建 | buildZFnFrameType 等（Sema 1476-1600 区） | 类型层，用户可见 |
| 泛型实例化链 | zSpawnInstantiateGenericZFn 等 | 上游 Sema 机制 |
| 334 tests + 测试基建 | tests/ tests-reject/ run-all.sh | 语义契约 |

### 1.2 删除（lowering 机制，在 Sema 中彻底移除）
| 族 | 代表函数 | 行数估算 |
|---|---|---|
| 探测趟/不动点 | zProbe*（6 函数）+ PerThread probe 循环 | ~400 |
| 提升/重放 | scanZCallPromotions/zPromote*/zReplay*/zReloadZCallResults/zRegisterFrameLoadReload | ~600 |
| 快照守卫 | zMarkUserStores*/zUserStoreBetween/zDependentSnapshot*/zSnapshotViolation/zReanalyzeDependents/zAirMemReadDirty/zSnapLocalScope/zRestoreLocalScope | ~500 |
| 段管理/dispatch | setupZFnDispatch/finalizeZFnDispatch/zEnterResumeSegment/zRedriveLocals/zReloadUserParams/zLocalSlotOf/zEmitSuspendExit/deriveZFnFramePointers | ~700 |
| 跨段检查 | zCheckCrossSegmentUse/zRegisterDependent/zMayFailCrossSegmentUse/zNotePromotedResolve | ~300 |
| 链式重放 | zChain*/zPureChainReplayable/zBlockReplaySafe/zAirPureRecomputable 等 | ~400 |
| 关联字段 | Sema 40 字段中 lowering 相关（z_yield_seq/z_suspend_labels/z_jump_inst/z_cancel_jumps/z_inst_seq/z_cross_seg_use/z_local_ptrs/z_seg_ranges/z_user_stores 等） | - |
| Zcu 21 表 | 全部（frame_ty 保留为接口产物） | - |

### 1.3 新写（z_lower.zig 独立 pass）
```
z_lower.zig（新模块，挂载于 PerThread.analyzeFnBodyInner 尾部）
  pub fn lower(func, air) !Air
  职责：
    1. 读单态 AIR，找 z 原语点（suspend_block→yield 点、z_call 点、spawn alloc）
    2. Liveness 活分析 → live across suspend 值 → spill 集
    3. 算 FrameLayout（帧槽：params/locals/children/result）
    4. 改写 AIR：入口 dispatch（load index→computed goto）、
       yield 点后插 resume label、spill store/load、z_call 级联挂起展开
    5. size 回填（spawn alloc 的 interned 占位 → 真值）
  输入：单态 AIR + Sema 元数据（见 §2）
  输出：改写后 AIR（codegen 直接消费）
```

## 2. Sema→pass 接口契约（施工前置，必须钉死）

### 2.1 Sema 保留产出的"原语 AIR"
Sema 分析 z_fn body 时**只发**（其余一律不收）：
1. `suspend_block` → 一个 `z_yield` 标记 AIR 指令（或保留 suspend_block 语义 → pass 识别）
   —— 现状是 Sema 直接展开成 label/store/jump，**改为只留标记**
2. `z_call foo()` → 普通 `.call` + `z_call_kw` 标记（现状已在 ZIR，AIR 侧需标记）
3. `@spawn` → 普通 `alloc(size=占位)` + call（占位 size pass 回填）
4. `@yield` 返回值 → void（当前语义，不动）
5. `ret` → 用户 return 的普通 ret（pass 负责改造成"done 时跳统一出口"）

### 2.2 Sema 产出的元数据（每 z_fn 一份）
```
ZFnMeta {
  func_index,
  user_ret_ty,          // 声明期已知
  user_param_tys,       // 声明期已知
  is_generic_instance,  // 单态实例
}
```
- **不需要**：yield 点清单（pass 自己扫 AIR 找）、locals 类型（pass 扫 alloc 找）、
  children 帧（pass 沿 z_call 图递归查 callee meta）
- Sema 侧新增/收敛：z_fn 声明时登记 ZFnMeta 到一个小 map（替换 21 表的身份部分）

### 2.3 pass→codegen 产出
- 改写后 AIR（含 label/label_addr/indirect_jump/z_store_index —— 这些 tag 保留在
  Air.zig，只是**发射权从 Sema 移到 pass**）
- @Task(f) 类型仍由 Sema 构建（§1.1 保留），但 frame 的 locals 槽由 pass 决定 →
  **问题**：@Task(f) 类型构建需要 locals 类型，而 locals 由 pass 扫 AIR 才知 →
  需解决"类型先行"死结（见 §3）

## 3. 关键死结：@Task(f) 类型 vs pass 布局时序

**矛盾**：@spawn 需 @Task(f) 类型（含 frame）做 alloc → 类型必须先于 pass 存在；
但 frame 的 locals 槽（spill 集）需 pass 扫 AIR 才知。

**候选解**（需选型）：
1. **声明期占位 + pass 重建**（master 现状思路）：先建空 locals 占位帧，
   pass 后重建覆盖。类型可能被多处引用（@sizeOf/@spawn），重建要处理引用一致性。
2. **两段式类型**：@Task(f) 公开类型只有 header+state+frame_ptr（帧指针），
   帧本体 opaque？—— 与 §7 否决的 opaque 冲突。
3. **pass 先行算 locals，再触发类型构建**：@spawn 处 Sema 若发现 frame 未定稿，
   **先跑 pass 的布局分析**（读 AIR）再继续 —— 即 pass 前置于 spawn 分析点。
   （对应 0.10.1 的惰性 resolve：@sizeOf(@Task(f)) 触发 resolve_async_frame）
4. **单态 AIR 先行**：@spawn 的目标 z_fn 是已单态化 func → 在 spawn 分析点
   **先分析完 callee body 得 AIR**，pass 扫它算 locals → 建帧类型 → 再发 alloc。
   —— 现状 zirZSpawn 已 ensureFuncBodyUpToDate(callee)，AIR 已可得，只差"pass 扫"。

**我的倾向**：解 4 最干净 —— @spawn/z_call 分析点天然有 callee 的 func_index，
先 ensureFuncBodyUpToDate 得单态 AIR → 调 z_lower 的 `computeLayout(air)` 得 locals →
建帧类型 → 发 alloc。即 **pass 的"布局计算"部分前置于 spawn 点，AIR 改写部分后置**
（同一 z_lower 模块两个入口）。这与 LLVM 一致：CoroSplit 前 coro.id/alloc 已发射，
pass 只回填 —— 但我们的 alloc 类型依赖布局，所以布局计算必须先行。

**请确认这个时序解，或提出更优方案** —— 这是新分支第一个施工决策。

## 3.4 归零重启战略（用户定案 2026-09-04）

**只保留两层，其余全部移除，干净开始（当作全新项目）**：
1. **语法层**：z_fn 关键字（func_fancy is_z_fn bit）、z_call/z_spawn modifier、
   @yield（→suspend_block）、@spawn（z_spawn_fn）、@resume（z_resume）、
   @task（z_task）、@cancel（z_cancel）—— BuiltinFn/Zir/AstGen 定义
2. **LLVM 后端层**：AIR label/label_addr/indirect_jump/z_store_index 的 LLVM 映射
   （computed goto 支持，llvm.zig 现有）

**删除**：Sema 全部 z 机制（85 函数/62 分支/40 字段）+ PerThread probe +
Zcu 21 表。**不继承任何旧 lowering 结构**（不做占位帧/21 表/探测趟的迁移）。

**先决——fail 化**：Sema 机制删净后遇 z 程序必须优雅报错而非 unreachable 崩：
- z_fn 声明（func_fancy is_z_fn）→ fail（复用 failWithUseOfAsync 模式）
- @yield/suspend_block → fail
- z_call/z_spawn modifier → fail（在 zirCall 的 modifier 分支）
- @resume/@task/@cancel builtin → fail
- @spawn builtin → fail
- 消息示例："z_fn has not been implemented in the new pass architecture yet"

**流程（方案 A 定案）**：
1. **fail 化**：Sema 所有 z 入口先优雅报错（"未实现"，类 zig 0.10.1 async 现状）。
   目标中间态：tests/ 全 FAIL（编译失败但 0 ABORT），tests-reject/ 全 PASS（expect-fail 兼容）。
2. **分批删净** Sema z 机制（§3.5，ast-check 每步）。
3. 从零写 z_lower.zig 独立 pass（AIR 层 size 回写 + AIR 层 lowering z 原语/AIR 重写）。
4. pass 实现一个语义 → 对应 tests 复活一批。master 冻结为行为参照。

## 3.5 删除纪律（用户定案 2026-09-04）

- **不要一次性删太多**：Sema lowering 删除按依赖分批，每批只删一个自洽单元
  （一个函数 + 其专属调用点，或一组强耦合小函数）。
- 每删一批：`zig ast-check src/Sema.zig`（+ 关联文件）通过，才删下一批。
- 所有批次删完：最后 build 验证（334/0）。
- 删除只在"pass 已接管该机制"之后进行（先建后拆，任何时刻可回退）。
- 批次划分（删除执行清单，按依赖序）：
  1. 探测趟中间态写表（zProbe* 写 Zcu 表）——pass 布局接管后
  2. 跨段检查钩子（resolveInst/analyzeBodyInner 内）——pass spill 接管后
  3. 提升/重放族（scanZCallPromotions/zPromote*/zReplay*）——pass 提升接管后
  4. 快照守卫族（V66.5/V70 全族）——pass 全量 spill 后自然消解
  5. 段管理/dispatch 发射（setup/finalize/zEnterResumeSegment/zRedrive*）——pass 改写接管后
  6. Zcu 21 表清空（只留 ZFnMeta 身份部分）——以上全部完成后
  7. Sema 40 字段清理——以上全部完成后

## 4. 施工顺序（z-pass 分支内）

1. **契约验证**：先写 pass 骨架 + 最小 z_fn（无 locals/无 z_call 的纯 yield）
   跑通端到端（Sema 只发原语 → pass 展开 → 334 中最小子集通过）
2. **locals spill**：pass 加 Liveness → spill 集 → 帧槽（对应测试：locals-* 系列）
3. **z_call 级联**：pass 加子帧管理/级联挂起/结果读（对应：zcall-* 系列）
4. **@spawn 类型时序**：按 §3 选定解实现
5. **泛型实例**：pass 对每个单态实例独立 layout（对应：zfn-generic-* 系列）
6. **错误/取消**：pass 加 err 传播/取消检查（对应：err-*/cancel-* 系列）
7. **收尾**：Sema 全部 lowering 删除 + Zcu 21 表清理 + 334/0 全量

每步：build + 对应测试子集 + 全量 334/0（结构改动跑全量保险）。

## 5. 最终语法定案（全新架构，2026-09-04 逐步确认）

### 5.1 z_fn 函数（定案）
- 函数签名与普通函数**完全一致**：`z_fn foo(a: u32) u32 { ... }`，user params 原样保留，
  **无隐式 task/frame 参数**（旧架构双隐参设计废弃）
- 所有 rewrite/lowering 逻辑在 z_lower.zig（pass 自己注入所需指针/帧访问）
- 语法层：fn_proto 检测 `z_fn` token → is_z_fn bit（参考 master 机制）

### 5.2 z 原语 ZIR tag（定案）
- **全部用独立 ZIR tag**，不用旧 suspend_block（0.10.1 残留）
- @yield → 独立 tag（返回值 = ResumeArg）
- 后续：@resume(task, arg) / @spawn / z_call 等各独立 tag

### 5.3 @yield / @resume（定案）
- `@yield() -> ResumeArg`：挂起并返回 ResumeArg（deepdive §13.2 state 机）
- `@resume(task, arg)`：**内置函数**（用户本次定案，非方法化）
- ResumeArg = root.resume_arg_type or void（默认 void）

### 5.4 ResumeArg 来源（~~定案~~ → **已作废，被 §5.15 ztask_meta 取代**）
- ~~root.resume_arg_type~~ → 并入 ztask_meta.ResumeArg
- ~~root.ztask_header~~ → ztask_meta 本身即 header

### 5.5 z_call 帧内联（定案 2026-09-04）
- **z_call 保留，帧内联，不允许动态分配** —— 值帧模型是 z 相对 async/await 的
  立身之本（帧链=逻辑栈、无堆分配，deepdive §10.2-6）
- caller 帧内联 callee 帧（children union / 复用槽），pass 布局时算 size
- @spawn 是顶层任务创建（唯一动态分配点，带 allocator）

### 5.6 首期 Task 形态（~~定案~~ → **已作废，被 §5.8 唯一形态取代**）
- **单形态 `@Task(f)` 起步**，不做三族/类型擦除（@Task(T)/@Task() 二期）
- 实证：net 类测试用 `@TypeOf(@spawn())` + 同型数组 [N]F，无擦除需求
- `@spawn(alloc, f, args) -> !@Task(f)`（task 值，含内联帧；旧架构验证过）
- `@resume(task, arg)` / `@cancel(task)` 内置（首期）

### 5.7 首期 Task 布局（~~草案~~ → **已作废，被 §5.15 ztask_meta/@Task() 合成取代**）
```zig
@Task(f) = struct {
    header: TaskHeader,     // 首期简化：canceled 等
    state: union(enum) {
        running,
        yielded,
        resuming: ResumeArg, // @resume 注入（arg 暂存，等 @yield 消费）
        done: T,             // f 的返回类型
        canceled,
    },
    frame: Frame(f),        // 帧内联
};
Frame(f) = { index/resume点, params, locals, children(union 内联子帧), result }
```

### 5.8 @Task 唯一形态定案（2026-09-04，重大简化）
- **root z_fn（@spawn 目标）只能 void 返回**（无值、无 error，编译器强制）
  → 无 @Task(T) 变体；全程只有 **`*@Task()`** 一种形态，无值类型 Task，无其他变体
- `@spawn(alloc, f, args) -> !*@Task()`：返回擦除 Task 指针
- `@resume(t: *@Task(), arg)` / `@cancel(t: *@Task())`：擦除指针操作
- **@Task() 与具体 root frame 零绑定**：Sema 无需知道 root frame 布局
- 内部 z_fn（被 z_call）可有返回值：结果走帧 result 槽（pass 处理），用户不可见
- Sema 真正做到**零感知**：唯一需求 = @spawn 内部 root frame size 回写（AIR 层，已定案）
- 用户可见类型：`@Task()`（header+state 固定布局）；root frame 内存尾随 @Task() 之后
  （@spawn 内部算总 size = @sizeOf(@Task()) + frame_size(f)，pass 回写 alloc size）

### 5.9 z 原语清单（定案：全部独立 ZIR/AIR tag，pass 识别）
| 原语 | 用户语法 | 语义 |
|---|---|---|
| z_fn | `z_fn foo(args) void` | 协程函数（root 必须 void） |
| @yield | `@yield() -> ResumeArg` | 挂起，返回 ResumeArg |
| @resume | `@resume(task: *@Task(), arg) void` | 恢复 task（写 state.resuming；见 §5.17 R1） |
| @cancel | `@cancel(task: *@Task(), arg) void` | 置 canceling + resume（薄封装） |
| @spawn | `@spawn(alloc, f, args) -> !*@Task()` | 创建 root task（alloc size 占位→pass 回写） |
| z_call | `z_call callee(args)` | 帧内联调用子 z_fn（可返回 T） |

- @spawn/@yield/z_call/@resume/@cancel 都是 z 原语（ZIR/AIR 独立 tag），z pass 识别统一处理
- Sema 只发原语 + 类型检查（root void 强制、z_fn 标记），不做任何 lowering

### 5.10 state 机与 spawn 检查细化（2026-09-04 定案）
- **state.done 保留**：root void 返回时 done 无 payload，仅作终态标记
  `state: union(enum) { running, yielded, resuming: ResumeArg, done, canceled }`
- **@spawn 合法性 = Sema 层检查**：检测目标 f 的 user return type（纯 Zig 层面，
  声明期可得，零函数体分析）；非 void 直接 Sema 拒绝
  （不依赖"是否被 spawn"上下文，纯类型检查）
- root void 下结果获取：out 指针参数 / 共享状态 / ResumeArg 通道（用户侧设计）

### 5.11 z_call callee 无返回限制（2026-09-04 定案）
- **z_call 的 callee 无任何返回类型限制**（可返回 T/error 等）—— 任何普通 fn
  都应能简单改写为 z_fn（加 z_fn 标记即协程化）
- **唯一限制**：@spawn 的直接目标（root z_fn）必须 void 返回（Sema 层检查）

### 5.12 驱动 API 定案（~~2026-09-04~~ → **返回状态方案作废，§5.17 R1：返回 void + switch(task.state)**）
- `@resume(task: *@Task(), arg: ResumeArg) -> 状态`：返回 resume 后 task 状态
  （yielded/done——task.state 字段现成，@resume 内部基于 state 返回）
- 驱动侧轮询：`while (@resume(t, arg) == .yielded) {}` 或 `const s = @resume(t, arg);`
- @resume/@spawn 无特殊上下文限制：z_fn 内可 resume 别的 task（普通调用语义）
- 驱动侧与 z_fn 侧无硬边界

### 5.13 最终语法全貌（首期）
```zig
// root.zig（可选）
pub const resume_arg_type = struct { fd: i32, ev: u32 };  // 缺省 void

// 用户 z_fn（签名 = 普通 fn + z_fn 标记）
z_fn proc(id: u32, out: *i32) void {          // 内部 z_fn，可返回任意 T
    @yield();                                  // -> ResumeArg
    out.* = @as(i32, @intCast(id * 100));
}
z_fn root() void {                             // root：void（被 @spawn）
    var r: i32 = 0;
    z_call proc(42, &r);                       // z_call callee 无返回限制
}

// 驱动侧
const t = try @spawn(alloc, root, .{});        // !*@Task()
@resume(t, .{});                               // void
switch (t.state) { .yielded => ..., .done => ..., .canceled => ... }
```

### 5.14 @cancel 定案（2026-09-04）
- `@cancel(task: *@Task(), arg: ResumeArg) -> 状态`（与 @resume 同形态）
- 本质 = 薄封装：`set task.canceling = true; return @resume(task, arg);`
- 幂等：若 task.canceling 已设置 → 不重复 resume，直接返回适当状态
- Task 布局含隐藏 `canceling: bool`（header 后、state 前，deepdive §14.1）
- 取消是协作式：z_fn 侧观察 canceling 自行清理/回卷（z_call 尾段强制检查由 pass 插入）

### 5.15 ztask_meta 统一声明（2026-09-04 定案，替换 5.4 分散方案）
```zig
// root.zig（可选；无声明则全缺省）
pub const ztask_meta = struct {
    pub const ResultType = u32;      // root z_fn 返回类型；spawn 时强制检查
    pub const ResumeArg = struct { fd: i32, ev: u32 };  // @resume 参数 / @yield 返回
    // 运行时字段（timer/waiter 等）——本 struct 即 @Task() 的 header
    timer: ?Timer = null,
    waiter: z_Waiter = .{},
};
```
- **一个 decl 三职责**：ResultType + ResumeArg 两个编译期 decl + header 运行时字段
- 收敛了 deepdive 的 Header 可插拔（ztask_header）+ ResumeArg/ResultType 声明为单一声明
- **@Task() 合成**（唯一形态）：
  ```zig
  @Task() = struct {
      meta: root.ztask_meta or struct{},   // 可插拔 TCB（无声明→struct{} ZST）
      canceling: bool,                     // 隐藏位
      state: union(enum) {
          running,
          yielded,
          resuming: ResumeArg,  // = ztask_meta.ResumeArg or void
          done: ResultType,     // = ztask_meta.ResultType or void
          canceled,
      },
  };
  ```
- header 字段名 = **`meta`**（与 ztask_meta 命名统一；deepdive 旧名 header 废弃）

### 5.16 state 流转语义（定案 2026-09-04，命名/流转精确化）
```
@spawn              → state = .running（首入）
z_fn 内 @yield      → state = .yielded，挂起返回
@resume(t, arg)     → state = .resuming(arg)，触发执行
z_fn 恢复至 @yield 处 → @yield 语句【消费】arg 作返回值，state 同步切回 .running
再 @yield           → state = .yielded ...
z_fn return         → state = .done（root 收尾；done 无 payload 时仅终态标记）
@cancel(t, arg)     → canceling = true + @resume 同路径
```
- 字段名 **`resuming`**（非 resumed）：arg 只在 .resuming 期间暂存，被 @yield 消费后即切 .running
- @yield 返回值 = 消费的 arg（= ResumeArg）；.resuming 不残留
- @spawn 检查：目标 callee user return type == ResultType（纯声明期类型检查，零函数体分析）
- 缺省：无 ztask_meta → header=struct{}，ResultType=void，ResumeArg=void
  （与 §5.4/§5.10 之前的 root.resume_arg_type/result_type 分散声明方案**作废**）

### 5.17 语法表核对修订（2026-09-04，最终版修订集）

**R1. @resume/@cancel 返回 void（推翻 §5.12 返回状态）**
- `@resume(t: *@Task(), arg: ResumeArg) -> void`
- `@cancel(t: *@Task(), arg: ResumeArg) -> void`（置 canceling=true + resume，幂等：已 canceling 则不再 resume）
- 完成探测 = **用户 switch(task.state)**（task.state 公开可读）——更符合 Zig 哲学
- state 用户可见态：.yielded / .done / .canceled（.running 瞬态、.resuming 几乎不可观测）

**R2. @yield 完整唤醒机制（语义精确化）**
```
@resume(t, arg):
  1. store arg -> task.state.resuming
  2. 调用 root actor（入口 computed-goto dispatch 跳到上次挂起的 z_call 恢复点）
  3. 沿 z_call 链递归下潜（每个 actor 重新入口 dispatch）→ 最终进入上次
     @yield 所在的 leaf z_fn
  4. @yield 醒来：从 task.state.resuming 读 arg 作为表达式值
  5. 同步切 state => .running（resuming 是瞬态，几乎无法被外界观测）
```
- ResumeArg 任意类型/大小：用户责任，编译器只保证正确语义

**R3. z_fn 二分形态（用户澄清 2026-09-04：z_fn = 普通 fn 超集）**
- **z_fn 是普通 fn 的超集**：任何普通 fn 能写的代码（计算/控制流/普通 call）
  z_fn 都支持；z_fn 只是增加了可 yield/resume 的特性
- 唯一约束（z 元素间）：**z_call 与 @yield 不混用**（编译错）：
  - **compositor z_fn**：任意普通代码 + z_call（无 @yield）；yield 由子叶透传
  - **leaf z_fn**：任意普通代码 + @yield（无 z_call）；典型 `while(true){ const arg = @yield(); ... }`
- **z_fn 内完全无 z 元素（无 z_call 无 @yield）→ 编译错**（无挂起点无意义，普通 fn 即可）
  —— AstGen/ZIR 层扫描即可确认（语法层检查，不需 Sema）
- z_call callee **必须是 z_fn**（普通 fn 不允许）；普通 fn 调用用普通语法 `foo()`

**R4. @spawn allocator 确认**
- `@spawn(alloc: std.mem.Allocator, f, args)`：标准 Zig allocator（vtable 接口），符合 Zig 惯例

### 5.18 完整生命周期闭环（2026-09-04 演绎确认）

**Lowering 形态**：z_fn → `fn actor(task: *@Task(), frame: *Frame(f)) enum{yielded, done}`
- **actor 恒 2 个 ABI 参数**（*@Task(), *Frame(f)），user params 不在签名里
- user params 在 spawn/z_call 首入时**一次性 store 到 frame.params 槽**（参数不可变，
  后续 resume/z_call 重入不重 store）；actor 内部从 params 槽 load
- frame.index 记录恢复点；@yield/z_call 展开为保存恢复点 + 级联返回

**@spawn(alloc, f, args)（立即执行，无 resume_arg）**：
```
1. Sema 检查：f 是 z_fn 且返回 == ResultType
2. alloc(u8, @sizeOf(@Task()) + frame_size(f))     ← size pass 回写
3. 初始化：@Task() 头（meta 默认/canceling=false）+ Frame.index=0
4. store args -> root_frame.params 槽
5. state = .running（无 arg，不需 .resuming）
6. call actor(task, &frame)
   - .yielded → state = .yielded（spawn 返回，驱动侧可见挂起）
   - .done → 读 root_frame.result → state = .done
7. 返回 *@Task()
```

**@resume(t, arg)**：
```
1. store arg -> task.state.resuming
2. call root actor → 入口 dispatch（frame.index）→ 恢复点继续
   - 沿 z_call 链递归下潜（各级 actor 重新入口 dispatch）
   - 最终到上次 @yield 的 leaf：@yield 醒来读 resuming 作返回值，切 .running
   - leaf 继续执行 → 再 @yield（.yielded 级联上浮）或 return .done
   - compositor 的 z_call 看到 callee .yielded → 自己存 frame.index + return .yielded
     callee .done → 继续（不挂起）
3. actor 返回：
   - .yielded → state = .yielded
   - .done → 读 root_frame.result → state = .done
```

**@cancel(t, arg)**：canceling=true（已 true 幂等直接返回）+ 同 @resume 路径；
leaf 观察 canceling 清理回卷；终局 state = .canceled（与 .done 互斥）

**z_call 展开形态**：callee 子帧（children union 槽）index=0 重置 → store args ->
callee_frame.params 槽（首入一次性）→ call callee actor：
- callee .yielded → caller 存自己 frame.index（z_call 后恢复点）+ return .yielded（级联上浮）
- callee .done → 读 callee_frame.result 作 z_call 表达式值，继续（不挂起）
- **重入路径**：resume 重新 dispatch 到 caller 的 z_call 恢复点（z_call 之后），
  不重跑 z_call（不重 store params——参数不可变，子帧 params 槽保留）

**级联挂起模型**：z_call 的 callee .yielded → caller 存自己 frame.index 后 return .yielded
→ 逐级上浮至 resume 站点 → state = .yielded。恢复 = resume 重新调 root actor，
每级 dispatch 自己的 frame.index（root→L1→...→leaf LY1），z_call 前的子帧重置 index=0。

**state 观测性**：对外可见 .yielded/.done/.canceled；.running 仅 spawn 后、@yield 消费后
的瞬态；.resuming 仅 resume 站点与 @yield 醒来之间（actor 同步执行中，不可观测）

### 5.19 语义闭环收尾定案（2026-09-04）
- **.resuming 存活窗口** = resume 站点 store 到 leaf @yield 消费之间（actor 同步调用链，
  无并发无观测者）；到达 leaf 即被 @yield 消费 → .running
- **重复 resume 已终态 task = UB**：pass 在 actor 入口插 unreachable
  （state==.done/.canceled 时触发；debug/release-safe 可查，release-fast 消检）
  理由：多少次 @yield 就有多少次 @resume，严格配对；违反 = 驱动侧逻辑错误
