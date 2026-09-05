# z 语义总纲（v1，2026-09-04 定稿）

> 状态：用户核对通过（细节修正见 §7 记录）；这是后续代码实施的**总体指导方针**
> 分支：z-pass（work/zig-src = 纯上游 0.15.2）；master 冻结为旧架构参考
> 蓝图过程稿：`docs/sessions/2026-09-04-zpass-blueprint.md`（§5.1-5.19 逐条定案记录）

## 1. 语言层（用户可见语法）

### 1.1 z_fn 声明
```zig
z_fn name(params) T { body }
```
- 语法 = 普通 fn + `z_fn` 关键字标记；**签名与普通 fn 完全一致**（无隐参）
- **z_fn 是普通 fn 的超集**：普通代码（计算/控制流/普通 call/defer/err 处理）全支持
- 分类约束（z 元素间）：
  - **compositor**：含 `z_call`（无 `@yield`）
  - **leaf**：含 `@yield`（无 `z_call`）
  - **混用 z_call 与 @yield → 编译错**
  - **完全无 z 元素 → 编译错**（无挂起点无意义；AstGen/ZIR 层扫描确认）
- z_call 的 callee 必须是 z_fn；普通 fn 调用用普通语法 `foo()`

### 1.2 原语（全部独立 ZIR tag）
| 原语 | 语法 | 可用位置 | 语义 |
|---|---|---|---|
| @yield | `@yield() -> ResumeArg` | leaf 内 | 挂起；返回本次 resume 注入的 arg |
| z_call | `z_call callee(args) -> T` | compositor 内 | 帧内联子任务调用；callee 返回任意 T |
| @spawn | `@spawn(alloc, f, args) -> !*@Task()` | 任意 | 创建并立即执行 root task |
| @resume | `@resume(t, arg) -> void` | 任意 | 恢复挂起的 task |
| @cancel | `@cancel(t, arg) -> void` | 任意 | canceling=true + resume（幂等薄封装） |
| @task | `@task() -> *@Task()` | **任意 z_fn 内** | 拿当前 task 指针（取 actor task 参，pass 映射） |

- @resume/@cancel 返回 void；完成探测 = 用户 `switch (task.state)`
- @spawn 目标约束：f 必须 z_fn 且 **user return type == ResultType**（Sema 纯类型检查，零函数体分析）
- z_call callee 返回无限制（任何普通 fn 加 z_fn 标记即可协程化）

### 1.3 root 声明（可选）
```zig
// root.zig（无声明则全缺省）
pub const ztask_meta = struct {
    pub const ResultType = u32;                       // spawn 目标返回检查
    pub const ResumeArg = struct { fd: i32, ev: u32 }; // @yield 返回 / @resume 参数
    timer: ?Timer = null,  // ... 任意运行时 TCB 字段（可插拔）
};
```

## 2. 类型层（编译器合成）

```zig
@Task() = struct {
    meta: ztask_meta or struct{},   // 可插拔 TCB
    canceling: bool,                // 隐藏位（用户不可直写）
    state: union(enum) {
        running,                    // 执行中（瞬态）
        yielded,                    // 挂起（驱动侧可见）
        resuming: ResumeArg,        // resume 注入 arg（瞬态，几乎不可观测）
        done: ResultType,           // 终态，payload = root 结果
        canceled,                   // 终态（done/canceled 互斥）
    },
};
```
- **唯一形态**：只有 `*@Task()`（擦除），无值类型、无 @Task(T)/@Task(f) 变体
- root frame 内存**尾随 @Task() 之后**（@spawn 分配总 size = @sizeOf(@Task()) + frame_size(f)）
- 用户可见字段：`t.state`（switch 探测）；`t.meta`（TCB 字段）；`t.canceling` 只读可见性待定

## 3. Frame 层（pass 内部，用户不可见）

```zig
Frame(f) = {
    pc: u32,   // 程序计数器：相对 &base 的 label 偏移（base+offset 计算 goto，见 R5）
               // 首入 = 0（= &base，函数首 label，合法首入口非哨兵），
               // @yield 后 = 恢复点 label 偏移（&&label - &&base，actor 内计算）
               // 全程无分支：入口恒 indirect_jump(base + pc)
    params,    // user params 槽（首入一次性 store）
    locals,    // 跨挂起局部变量槽（spill）
    children,  // z_call 子帧 union（帧内联，无动态分配）
};
// 无 result 字段！结果由发起者提供的 result 指针承接（见 §5.2/R4）
```

## 4. Lowering 模型（z_lower.zig pass 核心）

**z_fn → actor**：`fn actor(task: *@Task(), frame: *Frame(f), result: ?*T) enum{yielded, done}`
- **恒 3 ABI 参数**（task, frame, result）；user params 不在签名
- **result 指针由发起者提供**（spawn/resume/z_call 的 caller），callee 最终 return 时
  lowering 为 `result.* = value; return .done`（无 result 时传 null，跳过 store）
- 入口 dispatch：**恒 indirect_jump(base + frame.pc)**（无首入分支，零特殊技巧）；
  base = actor 内首 label 地址（函数内命名，唯一合法位置），pc 初始化/重置 =
  整数 0（= base 偏移，caller 可写），@yield 后 = 恢复点 label 偏移
- 重复 resume 已终态（done/canceled）→ 入口 unreachable（UB，配对违反）；
  门卫合成与否只看函数级 optimizeMode（Debug/ReleaseSafe 进 panic，ReleaseFast/Small
  静默 UB）——`@setRuntimeSafety` 细粒度开关暂不识别（局限：marker 未载 safety 位，真需时再加）

## 5. 生命周期闭环

### 5.1 @spawn(alloc, f, args) —— 立即执行
1. Sema 检查：f 是 z_fn 且返回 == ResultType
2. `alloc(u8, @sizeOf(@Task()) + frame_size(f))` ← **size 占位，pass 回写**
3. 初始化 @Task() 头（meta 默认、canceling=false、state=.running）+ Frame.pc = 0（= &base 首 label，整数零，caller 直接写）
4. **store args → frame.params 槽**（一次性）
5. **立即 call root actor**（无 arg，不需要 .resuming）
6. actor 返回：
   - `.yielded` → state = .yielded（task 挂起，spawn 返回 *@Task()）
   - `.done` → 设 state tag = .done（payload 已由 callee 经 result 指针写入
     —— result 指针 = &task.state.done 的 payload 槽，@Task() 是 Sema 可合成的
     固定类型，零 frame 布局依赖）
7. 返回 `!*@Task()`

### 5.2 z_call 展开（compositor 内）
1. 子帧（children.c{k}）pc 重置 = 0（= callee 的 &base 偏移，整数零，无地址命名问题）
2. **store args → children.c{k}.params 槽**（首入一次性；参数不可变）
3. call callee actor（传 result_ptr = caller 槽，见下条）：
   - callee `.yielded` → **caller 存自己 frame.pc = 恢复点偏移（z_call 之后 label − &base）→ return .yielded**（级联挂起）
   - callee `.done` → 读 result_ptr 指向处（callee 已 store）→ 作 z_call 表达式值 → 继续执行
4. **用户责任条款（result_ptr 与取消路径）**：result_ptr = caller 的槽（栈 local
   或 frame.locals spill 槽，pass 活分析决定）；callee 若因 canceling 提前
   `return .done`，result_ptr 处**不 store**——此时 z_call 表达式值为 undef，
   caller 不得读取（正确写法：查 canceling 后直接上浮，或任其逐级回卷）。
   子帧无合成析构：回卷即逐级 `return .done`，每级的 `defer` 自然执行——
   **用户 `defer` 就是子帧析构机制**（§7 R2）；leaf cancel 分支不得返回需析构的 result

### 5.3 leaf 的 @yield 展开
1. 存自己 frame.pc = 恢复点偏移（&&label − &&base，actor 内计算）
2. return .yielded（挂起，级联上浮到最近的 caller → … → resume/spawn 站点）
3. 恢复点（label）处醒来：**读 task.state.resuming 作 @yield 表达式值 → 切 state = .running** → 继续执行

### 5.4 @resume(t, arg)
1. store arg → task.state = .resuming(arg)
2. call root actor → 入口 dispatch（root frame.pc）→ 从恢复点继续
   - 沿 z_call 链**递归下潜**（root→L1→L2→…→leaf，每级 actor 自己 dispatch 自己的 frame.pc）
   - 最终到上次 @yield 的 leaf 恢复点 → @yield 醒来消费 arg → .running → 继续
   - leaf 再 @yield → .yielded 上浮；或 return .done → 逐级上浮
3. actor 最终返回：
   - `.yielded` → state = .yielded（再次挂起）
   - `.done` → 设 state tag = .done（payload 已由 root callee 经 result 指针
     = &task.state.done payload 槽直写，零 frame 布局依赖）

### 5.5 @cancel(t, arg)
1. `t.meta.canceling = true`（若已 true → 幂等直接返回）
2. 同 @resume 路径（store .resuming + 调 actor 下潜）
3. **取消是协作式，leaf 两种感知方式**：
   - **`@task() -> *@Task()`**（内置 fn，拿当前 task 指针）→ 检查 `task.canceling` 状态
   - **resume_arg 携带取消信号**（用户框架约定：cancel 时传的 arg 就是强取消信号）——
     推荐：leaf 代码只需 `switch (@yield()) { .fd_readable => ..., .timeout => ..., .cancel => ... }`，
     无需单独 `if (@task().canceling)` 检查（代码更干净）。
     注：该 arg 无编译器级标记——与普通 @resume 的 arg 同类型同通道，值本身不可区分
     cancel 驱动；唯一依据是 `task.canceling`（`.cancel` 变体是框架层约定，编译器不强制）
4. 回卷：z_call 的 .done case 强制检查 canceling → 逐级 return .done（defer 链执行），
   frame.result 不 store/不读（undef），无泄漏（见 §5.2 用户责任条款）
5. 终局 → state = .canceled（与 .done 互斥）

### 5.6 state 流转总图
```
@spawn → .running ──(遇 @yield)──→ .yielded
  ↑                                  │
  │           @resume(arg)           ↓
  └────── .resuming(arg) ──(下潜)── @yield 醒来: 消费 arg → .running
                                          │
                                   继续执行 → 再 @yield → .yielded ...
                                          │
                                   return → .done（result 指针已直写 payload）
                                   cancel 终局 → .canceled
```

## 6. 关键不变量

1. **yield/resume 严格配对**：多少次 @yield 就多少次 @resume；多 resume = UB（unreachable）
2. **参数不可变**：params 槽首入 store 后永不重写；重入只 dispatch 不重 store
3. **帧内联**：z_call 子帧嵌 caller 帧（children union），全程零动态分配（除 @spawn 顶层一次）
4. **结果传递**：无 frame.result 字段——result 指针由发起者提供（spawn/resume 传 &task.state.done payload / z_call 传 caller 槽），callee 最终 return 时 result.* = value；无 result 传 null
5. **state 观测性**：驱动侧可见 .yielded/.done/.canceled；.running/.resuming 是同步执行中的瞬态
6. **取消协作式**：canceling 是请求标志，z_fn 侧自行清理；终态 .canceled 与 .done 互斥

## 7. 用户核对修正记录

- **2026-09-04 R1（pc 优化）**：Frame 恢复点字段 `index`（0=首入特殊值）→ **`pc`**
  - 语义：下一个要执行的 label 地址（blockaddress），首入 = &start，恒有效无 0 特殊值
  - 收益：actor 入口 dispatch **无首入分支**（恒 indirect_jump）；z_call 目标编译期静态
    确定 → callee 的 &start 直接写入子帧 pc（编译期常量）
  - 类型：usize（label 地址）
- **2026-09-04 R2（z_call 展开 + cancel 回卷，对照 ztask z_call 宏）**：
  - 子帧 init 在 label 前（重入不重初始化）；.done case 先 cancel 检查再读 result
  - Zig 无析构：子帧无需 RAII 清理（callee 自身 defer 负责）；唯一泄漏风险 = result
  - 用户责任条款：leaf cancel 分支不得返回需析构 result（见 §5.2）
  - leaf 取消感知双通道：@task().canceling 检查 或 resume_arg 携带取消信号（推荐，代码更干净）
- **2026-09-04 R3（@task() 原语）**：`@task() -> *@Task()` 加入原语表；**任意 z_fn 内可用**
  （不只 leaf）；实现 = actor 的 task 参数（pass 展开映射），用于 canceling 检查等
- **2026-09-04 R4（result 指针模型，Frame 消除 result 字段）**：
  - actor 恒 3 ABI 参数 `(task, frame, result: ?*T)`；result 指针由**发起者**提供
  - spawn/resume：传 &task.state.done payload 槽（@Task() 固定类型，零 frame 布局依赖）
  - z_call：传 caller 的槽（栈 local 或 frame.locals spill 槽）
  - callee 最终 return → `result.* = value; return .done`；无 result 传 null 跳过 store
  - **无悬空证明**：callee 只在最终 return（终止信号，单次执行）写 result；挂起期间
    从不写。写与读发生在同一次 resume 的同一同步调用链内（caller 在 label 处重新
    发起调用时传当前栈帧地址），跨挂起期间指针失效但无人使用
  - **何时 spill**：res 在 z_call 返回后还要跨另一挂起点存活 → frame.locals 槽
    （pass 活分析决定）；否则栈 local 即可
  - Frame(f) = { pc, params, locals, children }（无 result 字段，内存最小化）
- **2026-09-04 R5（dispatch-v3：base+offset 计算 goto，对照 ztask z_task.hpp）**：
  - pc 语义：相对 &base 的 label 偏移 u32（R1 的绝对地址作废）；首入 = 0
    （= &base 本身，合法首入口非哨兵，无分支检查）；@yield 后 = 恢复点偏移
  - 入口恒 `indirect_jump(base + pc)`：base 在 actor 内命名（函数局部 blockaddress
    唯一合法位置），offset 往返代数 `(L-B)+B ≡ L` 精确成立（intptr，无连续性假设）
  - caller 只写整数 0（可命名），地址物化全在 actor 内 → root/嵌套统一，解决
    caller 跨函数命名 callee label 的不可能性；bool+select 备选（v2）作废
  - LLVM 全现成 IR（blockaddress/ptrtoint/sub/add/inttoptr/indirectbr），已落地
    原语 `z_blockaddr`/`z_indirectbr`（`8b1d18c6`）零改动；offset 合成用现有 AIR sub/add
  - 物理表示变更，可观察行为不变（首入→start、无分支、无哨兵）

## 8. 工程纪律（2026-09-04 定案）

> 与 `docs/conventions.md §7` 同源，语义侧重申分工边界。本次 `15a2fd51→8b1d18c6 36 files 1522+` 实证已达最优形态，后续 `L1a/L1b/L2` 延续此纪律。

**分工**：`Sema` 只发类型正确的 `AIR` 标记（`z_call/z_yield/z_spawn/z_resume/z_cancel/z_task` + `z_blockaddr/z_indirectbr` 由 `z_lower` 合成），`frame` 布局/`spill`/`dispatch`/`driver` 全在 `src/z_lower.zig` 单 `pass` 闭环；`Sema` 不展开控制流、不定帧版式。

**最小侵入**：`Sema 526`（`446` 连续 `z_*` 块 + `~80` 钩子）为标记层必须下限——`getZTaskInfo` 合成 `@Task()`、`zGetActorRetTy`/`zRecord`/`zCallee` 维护 `R→ActorRet` 边表、`7×zirZ*` 复用 `analyzeCall` 推导，`port` 时整块 `cp` 即可；其余 `tokenizer/Parse/Ast 20+`、`Zir 82`、`InternPool 16`、`Air 73` 均为定义/门禁，`LLVM 96` 仅 `4` 守卫。

**命名/注释**：新增一律 `z_` 前缀 + 首行 `// z-pass：` 段注（职责/时序/守卫原因），`grep -rn "z-pass\\|z_\\|isZFn" work/zig-src` 即 `port` 补丁；`36` 文件清单即清单，`z_lower` 只增不扩 `Sema`。
