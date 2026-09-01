# Zig 0.10.1 async 实现深挖（`ref/zig-0.10.1`）

> 源：`ref/zig-0.10.1/stage1_analyze.cpp` 10446行 + `stage1_ir.cpp` 26627行 + `stage1_codegen.cpp` 11034行
> 目的：为 `z_fn` 的 C 懒合成（具现化后排帧）提供 0.10.1 对照，回溯点只读本文件。

## 1. 流水总览

```
Parse → AstGen → scan_decls → resolve_top_level_decl → analyze_fn_body(IR) → analyze_fn_async(推断) → resolve_async_frame(排帧) → codegen
                                    |                         |                         |
                                    |   Air/IR 已有 concrete type  |   按 Air 扫 alloca 别名   |
                                    +------- comptime 已求值 -------+--------------------------+
```

* **stage1 全自研**：0.5 起抛 `LLVM coro intrinsics`（`docs/llvm/Coroutines-20.x.rst` 对照），帧是前端手排的 `struct`，`codegen_llvm.zig` 只发 `getelementptr/load/store`，不发 `coro_*`。
* **一次 IR 足以排帧**：无 Zir/Air 双轨，`Stage1AirInst` 即唯一中端，帧排布读它。

## 2. `ZigFn` 生命周期

```cpp
enum FnAnalState { Ready, Probing, Complete, Invalid };
struct ZigFn {
  AstNode *proto_node, *body_node;
  ZigType *type_entry;          // FnTypeId 含 cc/param/ret
  Stage1Zir *stage1_zir;
  Executable analyzed_executable { begin_scope, basic_block_list, alloca_gen_list, call_list, await_list };
  const AstNode *inferred_async_node = nullptr; // 见 §3
  ZigFn *inferred_async_fn = nullptr;           // 导致 async 的 callee
  AstNode *assumed_non_async = nullptr;         // 已被当非 async 调用的点（后验报错）
  ZigType *frame_type = nullptr;                // ZigTypeIdFnFrame
  TypeIdFnFrame { ZigFn *fn; ZigType *locals_struct; resolve_loop_type/src_node; }
  uint32_t field_index; // alloca 在帧 fields 里的索引
}
```

`!is_generic` 断言贯穿排帧路径（`5181 assert(!fn_type->data.fn.is_generic)`），泛型先单态化才进 async。

## 3. async 推断：`inferred_async_node` 三态机

```cpp
static const AstNode *inferred_async_checking = (AstNode*)0x1;
static const AstNode *inferred_async_none     = (AstNode*)0x2;
nullptr = 未推断, checking = 推断中, none = 已证非 async, else = 导致 async 的 AST 节点
```

* **显式 async**：`cc==Async` 直接 `inferred_async_node=proto_node`（`3892`）。
* **推断 async**：`analyze_fn_async(g,fn,resolve_frame)`：
  ```cpp
  if (inferred==checking) { inferred=none; return; } // 环检测
  if (inferred==none) return;
  if (inferred!=nullptr) { if(resolve_frame) resolve_async_fn_frame(g,fn); return; }
  inferred=checking;
  must_not_be_async = (cc != Unspecified);
  for (call in call_list) analyze_callee_async(...);
  for (await in await_list) analyze_callee_async(...);
  inferred=none;
  ```
* **callee 判定** `analyze_callee_async`：
  * `modifier==NoSuspend` → 同步
  * `cc==Async` → 异步
  * `anal_state==Ready` → 先 `analyze_fn_body(callee)` 再 `analyze_fn_async(callee,true)` 递归
  * `anal_state==Complete` → `fn_is_async(callee)` 直接用
  * `inferred==nullptr/checking` → 乐观 `assumed_non_async=call_node`（后若变 async 报“unable to infer”）
  * 一旦 `callee_is_async` 且 `must_not_be_async` / `bad_recursion(inferred==none)` / `assumed_non_async!=nullptr` 均报错，`add_async_error_notes` 链式追因。

**关键**：推断在 `analyze_fn_body` **之后**，此时 `call_list/await_list` 已是具现化后的 `ZigFn*`（含 `comptime T` 单态），父看到子是 `u32` 实例。

## 4. 帧排布：`resolve_async_frame`

入口 `resolve_async_fn_frame(g,fn) → type_resolve(frame,SizeKnown) → resolve_async_frame`。

```cpp
Error resolve_async_frame(g, frame_type) {
  if (locals_struct) return None;
  fn = frame_type->data.frame.fn; assert(!is_generic);
  if (resolve_loop_type) return SelfDep;
  switch (fn->anal_state) { Ready: analyze_fn_body(fn); Probing: error; }
  analyze_fn_async(fn,false);
  if (!fn_is_async(fn)) { // 非 async 帧：6 固定字段，无 locals
    fields=[@fn_ptr,@resume_index,@awaiter,@result_ptr_callee,@result_ptr_awaiter,@result,+stack_trace]
    locals_struct=get_struct_type(fields);
    return;
  }
  // async 帧：
  need_err_code_spill → alloca err
  all_calls_alloca = alloca void @async_call_frame
  for (call in call_list) {
    if (fn_entry==nullptr && cc!=Async) continue;
    if (probing) error;
    callee_frame=get_fn_frame_type(callee);
    frame->resolve_loop_type=callee_frame; // 环哨兵
    analyze_fn_body(callee); analyze_fn_async(callee,true);
    if (!fn_is_async(callee)) continue;
    mark_suspension_point(call->scope);
    type_resolve(callee_frame,SizeKnown);
    largest_call_frame = max(abi_size);
    call->frame_result_loc = all_calls_alloca;
  }
  if (largest) all_calls_alloca->type = ptr(largest);

  for (await in await_list) { if (nosuspend/comptime/non-async) continue; mark_suspension_point(await->scope); spill await result if needed; }
  for (SuspendFinish) mark_suspension_point
  for (instr in blocks) if (scope_needs_spill(instr->scope) && has_bits && runtime) instr->spill = alloca instr->type
  // 最终布局 [fn_frame_struct_layout]
  fields=[
    @fn_ptr: fn_type, @resume_index:usize, @awaiter:usize,
    @result_ptr_callee/@result_ptr_awaiter: *Ret, @result:Ret, @stack_trace...,
    @arg0..@argN, @local0..@localM
  ]
  for (alloca in alloca_gen_list) {
    if (!has_bits || ref_count==0 || comptime) continue;
    type_resolve(child,SizeKnown);
    fields.append(name, child, align); instruction->field_index = fields.length;
  }
  locals_struct=get_struct_type(fields); abi_size/align=size;
  largest_frame_fn = max;
}
```

* **对齐** `get_async_frame_align_bytes` 取 `locals_struct` 最小对齐（`[fn_frame_struct_layout]`）。
* **环**：`resolve_loop_type/src_node` 在递归排子帧前置位，子调父即报 `depends on itself`。
* **复用**：所有子帧压到同一 `all_calls_alloca`（`largest_call_frame_type`），不是每 `call` 一槽。
* **溢出**：`needs_spill` 由 `mark_suspension_point(scope)` + `scope_needs_spill` 决定，`await x+y` 中 `x` 的临时也会被 spill。

## 5. 挂起点与 `nosuspend`

* `ScopeSuspend / ScopeNoSuspend`：`create_suspend_scope / create_nosuspend_scope` 决定子树是否允许挂起。
* `CallModifierNoSuspend` / `await.is_nosuspend` / `@asyncCall` 显式切同步。
* 次阶段才 `mark_suspension_point`，`comptime` 已知 `await` 不 spill。

## 6. comptime / 泛型交互

* `get_generic_fn_type` 产 `is_generic=true` 的 `ZigTypeIdFn`，**永不进 `resolve_async_frame`**（断言）。
* 单态化：`generic_fn_type_id_hash/eql` 以 `params: ZigValue[]` 为 key（`5778`），`analyze_callee_async` 里 `analyze_fn_body(callee)` 触发现场单态化，父在推断时看到的是 `callee(u32)` 实例。
* `type_has_bits / type_resolve(ZeroBitsKnown/SizeKnown)` 在扫 `alloca` 前必调，`comptime` 变量 `value.special != Runtime` 跳过。

## 7. 上下文与 `anyframe`

* `get_any_frame_type(result_type)` 单例 `anyframe`，`get_fn_frame_type(fn)` 每 `ZigFn` 一 `FnFrame`。
* `anyframe` 为擦除 `Ret` 后的句柄，`await` 的 `result_loc` 即 `anyframe.result`。

## 8. 对 `z_fn` C 方案的启示

| 0.10.1 | 当前 `z`（脆） | C 目标 |
|---|---|---|
| `IR/Air 具现化后` 扫 `alloca_gen_list` | `Zir` 声明期 `scanZFnLocals` 猜类型 | 改 Air 期扫 `air.types[alloc]`，`Ty` 已 concrete |
| 以 `instance` 为 key 建帧，模板不建 | 以 `zir_body` 为 key，先建后补 `placeholder u32` | 以 `InternPool.Index instance` 为 key，模板 `23070` 永不建，`23260` 懒建 |
| 环用 `resolve_loop_type` 哨兵+`checking` | `l0→l30 hack` 追 `Air alloc` | 同 0.10.1 哨兵，帧先 `opaque` 再回填 |
| 子帧 `largest` 复用 `alloca void` | 每 `c{k}` 驻 `children` | 保留 `children` 内联（语义差异），但布局时机同 0.10.1：具现化后按 `max(abi_size)` 定 `children` 联合 |

**结论**：`z` 需把 `ZirWalk / zInferredLiftTy / zCallResultTy / placeholder` 全删，帧合成推迟到 `PerThread.analyzeFnBodyInner(instance) is_z_fn && !is_generic` 的 `comptime` 求值后，走 `Air` 扫 `alloca/comptimeOnly` 再 `synthesizeZFnFrameType`。后续重构以此文档为锚。

## 9. 关键源码锚点

* `stage1_analyze.cpp:4910 resolve_async_fn_frame / 5047 analyze_fn_async / 5000 analyze_callee_async / 467 get_fn_frame_type / 1646 get_generic_fn_type / 6649 resolve_async_frame / 4781 get_async_frame_align_bytes / 5782 generic_fn_type_id_hash / 3883 is_generic`
* `stage1_ir.cpp: <ir_create_alloca/mark_suspension_point/Stage1AirInstAlloca>`
* `stage1_codegen.cpp: <resolve_llvm_types_async_frame / alloca field_index codegen>`

---

## 10. 附录：`lazy frame` 后与 0.10.1 的剩余差异统计（22 项）

> `C` 抹平最脆的 4 项帧排布核差异，剩余 18 项为有意分叉（`ztask` 值语义方向），不回归。

### 10.1 C 补齐后即平齐（4 项）—— 差异清零

| # | 0.10.1 | 现 `z`（脆） | C 目标 |
|---|---|---|---|
| 1 排帧时机 | `analyze_fn_body` 后扫 `alloca_gen_list` | `Zir` 声明期 `scanZFnLocals` 猜 `zInferredLiftTy` + `placeholder u32` | `Air concrete` 后扫 `air.types[alloc]`，删 800 行 |
| 2 泛型 key | `GenericFnTypeId(params:Value[])` 单态后才排帧，模板永不建帧 | `zir_body→frame` 先建 | `instance:InternPool.Index → frame`，模板 `23070` 永不建，`23260` 懒建 |
| 3 环检测 | `resolve_loop_type/src_node` + `inferred==checking` | `l0→l30 hack` | 同 0.10.1 哨兵，帧先 `opaque` 再回填 |
| 4 子帧容量 | `largest_call_frame` 复用 `alloca void` | `children{c0,c1}` 每 call 一槽 | 保留 `children`（见 10.2-2），但 `max(abi_size)` 计算时机对齐 |

### 10.2 帧模型差异（6 项）—— 设计取舍，保留

| # | 0.10.1 | `z` | 备注 |
|---|---|---|---|
| 5 帧身份 | `FnFrame` + `anyframe`（擦 `Ret`） | `Frame(f)` 值类型 + `@Task(f)/@Task()` 前缀布局单例 | `z` 为 `ztask` 值语义，非堆句柄 |
| 6 子帧归宿 | 运行时栈外单块 `all_calls_alloca`（`largest`） | 编译期 `children` 嵌套进父帧（`01-06` 原型） | `帧链=逻辑栈` 由类型系统保证 |
| 7 参数 | `params` 进帧字段 | `task,frame` 2 隐藏参 + `user` 字段，`z_fn_user_param_tys` 单表 | M1 双参化 |
| 8 结果 | `@result/@result_ptr_*` 3 字段 + `awaiter` | `result: T` 单字段，`resume→u8` 信号 | `z` 结果即值 |
| 9 状态 | `@resume_index:usize` 全局 | `header.state:u8` + `TaskHeader` | 更紧凑 |
| 10 对齐 | `target_fn_align` 动态 | `synthesizeFieldStruct` 去重，`header` 单例 | 一致 |

### 10.3 控制流/运行时差异（8 项）—— 核心语义分叉

| # | 0.10.1 | `z` |
|---|---|---|
| 11 声明 | 推断 `async`（调 `async fn` 即变 async，`cc==Async` 显式） | 显式 `z_fn`，调 `z_fn` 不自动传染，`z_call` 显式 |
| 12 挂起点 | `suspend/await/@asyncCall` 混用 | `@yield()` 唯一挂起，`z_call` 不额外挂（靠 `yield` 传递），`@spawn/@resume` 边界 |
| 13 调度 | `await frame` 隐式恢复，`nosuspend` 作用域 | `resume` 方法化（`0=yielded,1=done`），`Event{canceled}` |
| 14 并发 | 单帧 `await`，无取消 | `z_spawn→Task` 并发，`cancel` 方法化 + `errdefer` 跨挂起点 |
| 15 分配 | `allocator` 堆分配帧（`@frame()`） | 值类型帧，调用方栈/父帧内联，无分配器 |
| 16 错误 | `err_return_trace` 进帧 | `error union` 正常值（`E!T` 已支持），无独立 trace 字段 |
| 17 栈追踪 | `stack_trace/instruction_addresses` 进帧 | 复用普通 `std.debug.StackTrace`，不进帧 |
| 18 指针 | `anyframe->anyframe` 擦除 | `*Task` + `*Frame` 双参传递 |

### 10.4 外围/工具差异（4 项）

| # | 内容 |
|---|---|
| 19 | `0.10.1` 的 `call_list/await_list` 全局表 → `z` 的 `scanZCallTargets/Promotions`（C 后仅留 `z_call` 子帧表） |
| 20 | `0.10.1` 无 `comptime type/anytype/[N]T` 压力 → `z` 已补 `anytype dedup/array N`（`4190073f`） |
| 21 | 后端：`0.10.1` 全后端手写 `locals_struct` → `z` 仅 `LLVM+C`（V86 瘦身） |
| 22 | 调试：`0.10.1` 无 ZIR 打印 → `z` `print_zir.zig` + `ZFN_DEBUG_*` |

**小结**：`C` 后核差异清零，剩余 18 项中 `5-6,11-15` 为 `z` 立身点（对齐 `ztask`），不回归；其余可逐项在 `design.md` 对照表固化。

---

## 11. 附录：`lazy frame` 后与 `~/ztask` 的剩余差异（12 项）

> `ztask` 锚：`src/z_task.hpp` 1.9k 行 + `README.md`，C++23 `computed goto` + 宏状态机，`z_fields/z_call` 手写。
> `z`（lazy 后）：编译器合成帧 + `computed goto` 间接跳转（`Air: label/label_addr/indirect_jump → LLVM indirectbr / x86_64 jmp *reg`），前端排帧后直出。

### 11.1 形态差异（5 项）

| # | `ztask` (C++) | `z` (Zig) | 备注 |
|---|---|---|---|
| 23 代码生成 | `z_fields / z_function / z_begin / z_yield / z_call` 宏展开为 `goto *resume_point`，`fields` 手写，漏写即错 | `z_fn` 关键字 + `synthesizeZFnFrameType` 自动合成 `frame{header,params,locals,children,result}` | `lazy frame` 后彻底自动化，前者需人工维护 `state ≥ yield` |
| 24 帧复用 | `union z_SubTaskU { SubTaskA a; SubTaskB b; }` 手选 `largest` 复用 | `children struct{ c0:FrameA, c1:FrameB }` 自动 `computed goto` 分发（`label_addr + indirect_jump`），`largest` 由编译器算 | 形态一致，来源相反 |
| 25 调度线程 | `z_Task::resume(event,ctx)` 由 `z_env/epoll/timer` 直接 `callback → resume` | `@spawn` 产 `Task(f)` 值，`@resume(task)` 由用户侧 `epoll` 循环驱动（`tests/net-epoll-basic`） | `z` 不绑运行时，`ztask` 自带 `z_env` |
| 26 引用计数 | `ref_count=2`（执行流+创建者），`z_Ref<z_Task>` 侵入式 `u32`，`drop_ref→delete` | 无 `ref`，`Frame` 值语义随父帧/栈存活，`@spawn` 返回的 `Task` 为值句柄（`*Task` 擦除） | `ztask` 为 C++ 无 GC 的 RAII，`z` 借 Zig 所有权 |
| 27 构建 | `#pragma once` + `build.zig` 编 `libztask.a`，`LTO(full)` | 仅 `LLVM+C` 后端，`stage3 zig` 产 `ELF`，无 `lib` | 工具链差异 |

### 11.2 语义差异（7 项）

| # | 语义点 | `ztask` | `z` | 对齐度 |
|---|---|---|---|---|
| 28 函数签名 | `z_function(Result, args) bool operator()` 返回 `true=done/false=yield`，`_z_result:Result*` 写回 | `z_fn f(args) T` 返回 `T` 即 `result`，`resume→u8(0/1)` 信号 | 同 `true/false` 对 `1/0`，`z` 更 Zig 原生 |
| 29 参数幂等 | `z_call` 的 `args...` 在 `resume` 路径重求值，要求幂等（警惕局部指针） | `params` 快照进帧，`zReloadUserParams` 重放保证幂等（已修 `comptime` 偏移） | `z` 已补齐，语义平齐 |
| 30 嵌套调用 | `z_call(taskname,result,args)` `placement new` + `deinit` 栏，`is_canceled()→return true` 自动截断 | `z_call callee(args)` 表达式，`@yield` 后 `computed goto` 分发子帧，取消由 `Event.canceled` 显式处理 | `z` 取消更显式（`Event`），`ztask` 隐式截断 |
| 31 事件 | `z_Event{WAITER,TIMER,CANCEL,_START}` + `z_EventCtx{waiter/timer,arg}` | `Event{none,canceled}` + `@yield()→Event` 返回值，`waiter/timer` 由用户 `epoll` 注入 | `z` 极简 2 事件，`ztask` 4 事件（多 `_START/_NULL`） |
| 32 取消 | `cancel()` 同步置 `canceled=true` + `resume(CANCEL)`，`z_call` 后自动 `if(canceled) return true`，leaf 可异步提交 `io_uring` 取消 | `task.cancel()` 同步，`@yield` 返回 `Event.canceled`，`z_call` 不自动截，需 `errdefer`/`if(Event)` 手动 | `z` 取消意图同步、完成可异步（同 ztask），但表现层从隐式变显式 |
| 33 超时 | `z_timer_arm/disarm/restart` 宏绑 `z_Task::timer`，`z_env::add/del_timer` | 无内置 `timer` 字段，超时由 `tests` 侧 `std.time.Timer` + `@yield()` 组合 | `z` 刻意不绑 `timer`（保持值帧纯净），留给 `lib/epoll.zig` |
| 34 错误 | `C++ noexcept` 全禁异常，错误码 `int` 手传 | `error union E!T` 原生，`z_fn` 可 `try`，`@spawn` 边界禁错（`design §4.8`） | `z` 更 Zig |

**统计**：`lazy frame` 后与 `ztask` 形态/语义共 12 项差异，核 **0 项需回归**——`23` 的自动化正是 `z` 立项动机（`docs/design.md §4.6` 嵌套自动化），`26,31-33` 的简化是 Zig 值语义取舍，其余 `28-30` 已平齐。唯一待补的是 `34` 的 `timer` 是否进 `TaskHeader`，现决定不进（保持与 `ztask` 的 `waiter/timer` 独占不同，`z` 的 `waiter` 由用户态 `epoll` 外置）。


---

## 12. 命名约定：`synthesize` → `build`（待改名）

> 决议：`synthesizeZFnFrameType / synthesizeFieldStruct / synthesize*` 全量更名为 `build*`，`lazy frame` 对外暴露 `getZFnFrameType`。

* 理由：`synthesize` 偏“综合/捏造”（`LLVM synthesizeDebugType` 偶用），`build` 强调“排布字段 → 组 `struct`”，与 `lazy frame` 的“具现化后按 `Air` 组帧”最贴；对齐 `0.10.1` 的 `get_fn_frame_type / get_any_frame_type / type_resolve` 动词风格（`get/resolve` 查表，`build` 构造）。
* 映射：`synthesizeZFnFrameType → buildZFnFrameType`，`synthesizeFieldStruct → buildFieldStruct`，`synthesizeTaskHeaderType → buildTaskHeaderType`，`synthesizeAnyTaskType → buildAnyTaskType`，内部 `synthesize*` 私有 helper 同步。
* 实施：`z-architecture-lazy-frame` 设计稿冻结后，全仓 `s/synthesize/build/` + `grep synthesize` 清零，`Sema/Zcu/Type/InternPool` 同步，`docs` 交叉引用随改。

---

## 13. 最终设计：`@Frame` / `@Task` 三族（定案）

> 综合 2026-09-02 全天对齐，`lazy frame` 后按此实现；`§12 build` 更名一并生效。

### 13.1 `@Frame(f): type` — 精确帧（debug / 计量）

* **定义**：每个 `z_fn f` 独一无二的 `Frame` 结构类型，`@Frame(f)` 即 `buildZFnFrameType(f)` 产物，`@sizeOf(@Frame(f))` 为帧内存计量。
* **布局**（4 段，无其他字段）：
  ```zig
  @Frame(f) = struct {
      index: usize,                // computed goto resume 点（现绝对 label_addr，后可 u32 相对）
      params: struct{user...},     // 仅 user params（foo(u32,u64) 的 u32,u64），首调 store，续调重读 params 槽
      locals: struct{l0:T0...},    // 仅跨 yield 的 alloca/表达式中间值（scope_needs_spill），非跨点不进帧
      result: Ret(f),              // return 暂存，caller 读 frame.result（需跨点则 spill 到 locals）
  };
  ```
* **关键约定**：
  * `*@Task()` / `*@Frame(self)` 两指针走 **原生 ABI**，不进 `params`（每次 `resume` 重传，`@Task` 堆址稳态，`@Frame = @Task + @offsetOf(Task(f),"frame")` 为 `comptime known` 偏置，省 `Frame` 常驻）。
  * `@Frame` **不擦**、不含 `header`，`z_call` 已内联子帧，无需经它。

### 13.2 `@Task` 三重载（同名 `comptime` 分流，非真重载）

```zig
@Task(f: z_fn type) -> type  // 绑帧
@Task(T: type)      -> type  // 绑结果
@Task()             -> type  // 完全擦除
```
  `Sema` 判 `T.tag==.Fn and is_z_fn(T)` 走 `f` 分支，否则走 `T` 分支；标准 Zig 无真重载，`comptime single-dispatch` 即可模拟，`builtin` 为触 `InternPool` 懒壳更干净。

| 形态 | 布局 | 语义 | 对应 |
|---|---|---|---|
| `@Task(f)` | `struct{ header:Header, canceling:bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:T, canceled:void }, frame:@Frame(f) }`，外 `done` 直存（与 `frame.result` 同值双写至 `state.done`，`codegen` 别名投影） | 绑帧任务，`@spawn` 分配即 `@sizeOf(@Task(f)) = header+canceling+state+Frame` | `ztask RootTask<Ret>` / `0.10.1 FnFrame` |
| `@Task(T)` | `struct{ header:Header, canceling:bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:T, canceled:void } }` | 绑结果的擦除任务（帧擦） | `z_Task+T` / `0.10.1 anyframe(T)` |
| `@Task()` | `struct{ header:Header, canceling:bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:void, canceled:void } }` | 完全擦除（帧/结果皆擦，`done:void`） | `z_Task` 基类 |

* **`Header` 可插拔 TCB（唯一头）**：`Header = @TypeOf(root.ztask_header) or struct{}`（`root` 可选，无则 `struct{}` 零大小，`TaskHeader` 已移除）。`Header` 可为任意常规 `struct`（含字段/方法/`decl`/`usingnamespace`），`UserHeader` 语义即 `Header` 本身。
* **`canceling` 隐藏 pending 位**：`canceling:bool`（`private`，初始 `false`），`task.cancel()` 时 `if(canceling) return; canceling=true; task.resume(arg)` 复用 `resuming` 通道唤醒叶 `@yield`。`canceling==true` 时任务仍 `running`，允许叶发 `async_cancel` 等清理并再次 `@yield` 等 `CQE`，直至叶最终 `return`。
* **`state` tagged union（新增 2026-09-02，闭环）**：`ResumeArg = root.resume_arg_type or void`（缺省 `void`，`0` 位 `ZST` 不占内存；`T=void/ZST` 同理）。`state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:T, canceled:void }` 为任务全生命周期状态机：`@spawn→running`，`@yield→yielded`，`@resume(arg)→resuming(arg)` 至叶 `@yield` 消费后切 `running`，`root return→ done(result)` 或 `canceling` 终局 `→canceled` 终态（`done/canceled` 互斥）。用户不可直访 `task.state.resuming/done` 的 `payload`（`private` 落脚），仅经 `@resume(task,arg)` 写入 `resuming`、`@yield()->ResumeArg` 读出（`load resuming` 后原子切 `running`），自然串联 `resume→yield`（对齐 `ztask event+event_ctx`，`user space` 完全定制）。`lazy` 期 `ResumeArg` 与 `Header` 同步 `lookupInRoot` 懒取，`ZST` 时 `union` 退化为单 `tag`。
* **`result` 收尾拷贝（职责分离）**：`z_fn` 自身只 `store frame.result`（对 `@Task` 形态零感知，任意 `z_fn` 皆可作 root）；**`@spawn`/`@resume` 检测 `state==.done/.canceled` 时负责 `frame.result → state.done` 或 `→canceled` 收尾**。`Task(T)` 无 `Frame` 故仅外 `done/canceled`，形态统一；代价 `1×Ret` 冗余存储，换取 `*@Task(f)→*@Task(T)→*@Task()` 前缀 `bitcast` 逐级退化（见 §15）。`Debug/ReleaseSafe` 下 `tag` 越态读写直接 `panic`，`ReleaseFast` 消检零成本。
* **前缀兼容**：三者 `header+canceling+state` 为公共前缀；`*@Task(f) ↔ *@Task(T)` 前 `header+canceling+state` 亦字节级一致，可 `bitcast` 读 `header` 与 `state`；`actor` ABI 即 `fn(task:*@Task(), frame:*@Frame(self))`，`task` 擦除故不知 `Ret`，只读 `header/state.tag`。

### 13.3 `lazy frame` 下的解析

* `getZFnFrameType(instance)` 壳（`AutoHashMap[instance→frameIdx]`）命中即返，未命中 `new_type(Frame)` 不算大小；
* 首次 `@sizeOf(@Frame(f)) / @sizeOf(@Task(f)) / type_resolve(SizeKnown)` 触发 `buildZFnFrameType(instance)` 扫 `Air` 后 `intern` 填体（`@Task(f)` 大小含外 `result`）；
* `@Task(T)/@Task()` 不触 `f`，`buildAnyTaskType(T)` / `buildTaskHeaderType` 单例；
* `pendingBuild` 哨兵同 `0.10.1 resolve_loop_type` 防 `Frame` 自递归环；
* `@Task/@Frame` 类型解析亦二段式：`get` 壳不触 `SizeKnown`，仅 `@sizeOf`/`type_resolve(SizeKnown)` 触发 `build`，故 `lazy` 不引入新增循环依赖。

### 13.4 体裁二分：`compositor` vs `leaf`（定案 2026-09-02，硬约束）

* **定义**：`z_fn` 体**二选一**，`Sema` 编译期强制检查，混用即 `error: z_fn cannot mix z_call and @yield; split into compositor and leaf`：
  * `compositor z_fn`：体**仅含 `z_call`**（可含普通控制流/计算，但无 `@yield`）——纯编排，帧仅 `children`，`yield` 能力由子叶透传
  * `leaf z_fn`：体**唯一 `@yield()`**（文本上一个，运行期在 `while(true){ const arg:ResumeArg = @yield(); ... }` 事件循环中反复触发）——纯事件循环，帧仅 `locals` 无 `children`
* **等价改写**：需“先 `@yield` 再 `z_call`”时，将裸 `@yield()` 包装为 `leaf` 再 `z_call` 该叶，语义等价：
  ```zig
  // 禁止的混合
  z_fn mixed() void { const a = @yield(); z_call foo(a); }
  // 合法拆分
  z_fn yieldLeaf() ResumeArg { return @yield(); }
  z_fn mixed() void { const a = z_call yieldLeaf(); z_call foo(a); }
  ```
* **收益**：`leaf` 归属唯一，`§17` 的 `canceling` 禁新 `z_call` 无需判层级；帧合成极简 `compositor→state+children / leaf→state+locals` 二路径，无 `locals+children` 交织的 `largest` 复用；心智模型清晰，`defer` 分层与取消上卷天然对齐。

### 13.5 开放点

* `index` 后续可 `u32` 相对化；

---

## 14. 可插拔 TCB：`root.ztask_header` 单头 + 扁平访问糖（定案）

> 源 `ztask z_Task{waiter,timer,ref_count}` 硬编码 → `z` 收敛为 **单 `Header` 可插拔 TCB**（`TaskHeader` 已移除，`Header` 即 `UserHeader`），调度策略完全由用户定，编译器只保前缀兼容。

### 14.1 合成

```zig
// root.zig 可选，无则 Header = struct{}（零大小，不膨胀）
pub const ztask_header = struct {
    timer: ?Timer = null,
    waiter: z_Waiter = .{},
    myQueue: MyQueue = .{},
};
```

```zig
// 编译器 lazy 期 Header = @TypeOf(root.ztask_header)（取不到即 struct{}），ResumeArg = root.resume_arg_type or void，get/build 二段
Task(f) = struct{ header: Header, canceling: bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:T, canceled:void }, frame:@Frame(f) } // done/canceled 由 spawn/resume 在终态时从 frame.result 拷贝或置位
Task(T) = struct{ header: Header, canceling: bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:T, canceled:void } }
Task()  = struct{ header: Header, canceling: bool, state: union(enum){ running:void, yielded:void, resuming:ResumeArg, done:void, canceled:void } }                  // actor ABI 首参 task:*@Task()
```

* `Header` 可为任意常规 Zig `struct`（含字段、方法、`decl`、`usingnamespace`），编译器仅作值字段嵌入，不特判语义；
* `canceling` 为隐藏 `bool`（`private`，不经 `Header` 糖暴露），`@sizeOf(@Task(f)) = header + canceling + state + Frame` 即 `@spawn` 分配大小（`state` 含 `ResumeArg/Result`，`void/ZST` 时仅 `tag`，零负载不膨胀）；
* `getZFnFrameType` 壳后 `buildZFnFrameType` 定 `offset`，`Task(f).frame` 偏置含 `Header` 自然收敛；
* `Header` 须为 `struct` 且无 `z_fn` 依赖，`lazy` 判 `is_comptime` 跳环。

### 14.2 扁平糖（方案 A，定案）

存分层、访扁平，显式优于隐式（`Header` 单头仍保留糖，字段直访）：

```zig
task.timer      // → task.header.timer
task.myQueue    // → task.header.myQueue
task.header     // 仍可显式兜底
```

* `Sema.fieldAccess(task, name)` 回退链：`Task` 自身 → `Header`（`canceling/state` 为 `private` 不参与糖），命中即 `Gep` 重定向；
* `method` 同理，`task.cancel()` 等可后续经同一回退暴露。

> 定稿：`§13` 三族 + `§14` 单头扁平共同为 `z-architecture-lazy-frame` 的类型基座。

---

## 15. 退化规则：仅指针、`@ptrCast` 显式（定案）

* `*@Task(f) → *@Task(T) → *@Task()` **逐级指针退化**，均 **须 `@ptrCast`** 显式（符合 Zig 显式优于隐式）：`f→T` 依 `header+canceling+state` 前缀 `bitcast`（`state` 含 `done/canceled tag`），`T→()` 依 `header+canceling+state` 前缀；
* **值类型 `Task` 不允许退化**（切片拷贝语义，避免 `Frame` 被切）；
* 设计动机：`@spawn` 分配 `@Task(f)`（大小含 `result+frame`），用户 **必须 `@ptrCast` 为 `*@Task(T)` 或 `*@Task()`** 后存入容器（否则与具体 `z_fn` 绑定，失去类型擦除能力）。

---

## 16. Task 方法化：`@cancel/@resume` 不作 builtin（定案）

* `task.cancel()` / `task.resume(arg: ResumeArg)` 等 **作为 `@Task()` 的 `method`**（`Sema` 在 `buildTask*` 时为 `Task` 类型合成 `decl` 方法），而非 `@cancel(task)` / `@resume(task)` 独立 builtin，减少 builtin 污染；
* `task.cancel()` 语义：`if(canceling) return; canceling=true; task.resume(arg)` 复用 `resuming` 通道唤醒叶 `@yield`，叶侧 `if(@task().canceling)` 自检后协作式清理（可再 `async_cancel→@yield→CQE`），仍 `running` 可被正常 `resume`；
* `task.resume(arg)` 即 `state=.resuming(arg)` 后 `resume` 分发（`state` 对用户隐藏落脚，仅 `@resume`/`@yield` 配对可见，`@yield` 处 `load resuming` 后原子切 `running`）；
* `@spawn` 保留 builtin（构造 `@Task(f)` 并 `alloc`），`@yield()` 为 builtin（挂起至调度），`@task()` 为 `actor` 内取首参 `*@Task()` 的 builtin 糖（`frame` 另由 `@frame()` 取 `*@Frame(self)`）。
* `@cancel/@resume` 外，`@Task()` 方法优先，builtin 仅作语法糖兜底。

---

## 17. 取消语义：协作式 + 编译期强制回卷（定案 2026-09-02）

> 两类取消通用：强制 `kill/pthread_kill` vs 协作式 `cancel→检查点`。`z` 选协作式为主、两段结合，避免强制 `kill` 的资源泄漏/状态损坏，同时消除用户层重复 `if(canceling) return`。（对齐 `~/ztask/README.md` 的同步/异步取消论述）

### 17.1 两段式

* **阶段一 协作**：`task.cancel()` 置 `canceling=true` 后走 `resume` 路径唤醒叶 `@yield`，叶 `if(@task().canceling)` 自行决定同步 `return` 或异步 `async_cancel→@yield→CQE→return`，期间 `state` 仍 `running`，可被正常 `resume`（`CQE` 才能回）。
* **阶段二 强制**：叶最终 `return` 后，控制流回到 `z_call` 调用方，`z_call` `lower` 展开的尾段强制检查：
  ```zig
  // z_call 经 Sema lower 后伪码
  %r = call actor(task, &frame.child)
  if (task.canceling) return undefined; // 触发当前帧 defer/errdefer，返回值 poison，上层永不读
  // 未取消路径续行，读 %r
  ```
  不经 `error.Canceled`（避免被 `catch` 吞），由编译器统一插入，省去用户层重复检测与吞错风险。
* **终态**：沿 `z_call` 链逐帧强制 `return undefined` 直至 `root`，`root` 的 `return undefined` 处判 `canceling` 后 `state=.canceled`（非 `done`）；单层 `root==leaf` 亦同路径（`undefined` 永不拷贝至 `done`）。

### 17.2 禁令：`canceling` 期禁新 `z_call`

* **原因**：`canceling` 期再 `z_call newChild` 会偷换 `leaf` 归属，`newChild return` 后的强制回卷与叶原有清理（`async_cancel→CQE`）时序错位，致二次截断/`defer` 漏调。
* **实现**：`z_call` `lower` 首条即 `if(task.canceling) unreachable`——`Debug/ReleaseSafe` 触发 `safety panic`，`ReleaseFast` 标 `cold+unreachable` 供 `LLVM` 消掉零成本。`async_cancel` 等非 `z_call` 的 `header` 直发不受限。

