# z-dialect 语言规范（z-spec）

> 地位：语言语义、ABI、帧版式、窄拒绝清单与出厂判据的唯一权威定义。行为由 `tests/`／`tests-reject/` 与门钉住。
> 过程、读数和待办不在本文：分别归 git、`perf-baseline.md`／`docs/discussions/`、`open-issues.md`；
> 已评估不做的方向与重开判据在 `closed-issues.md`，工作纪律在 `conventions.md`。

## 0. 使用说明

### 0.1 目标（一句话）

任意合法普通 fn → 改 `zfn` ＋ 加 `@yield`/`zcall` → 编译运行正确。

### 0.2 范围

- 在内：语言语义、ABI、帧版式与验收口径；性能读数与取舍归 `perf-baseline.md`。
- 在外：非 LLVM 后端（只搞 LLVM，其余 unreachable/todo 保持）；panic 路径（fatal/noreturn，
  与原生一致，天然在"运行正确"之外；普查带一个 panic 行为一致探针确认即可）。

### 0.3 约束（既有，不重议）

- 分支 z-dialect；conventions 唯一工具链（build/run-probe 等，不加 -j；build 前 git diff 自审，fmt/ast 由 preflight 门覆盖；行为改动全量回归）。
- `/tmp` 禁用；有价值探针进 `tests-probe/`；每步 commit。
- fail-fast：未知形状响亮拒绝（LLVM TODO），绝不错码——剩余风险是进度风险，不是正确性风险。

## 1. 语义总纲（规范）

本节是用户可见语义与编译器合成类型的契约；lowering 判据在 §2–§4，验收口径在 §5。

### 1. 语言层（用户可见语法）

#### 1.1 zfn 声明
```zig
zfn name(params) T { body }
```
- 语法 = 普通 fn + `zfn` 关键字标记；**签名与普通 fn 完全一致**（无隐参）
- **类型只能经 `@TypeOf(f)` 取**：源码写 `zfn (params) T` 类型表达式是编译错。该类型带四个隐藏形参、
  返回 `DriveStatus`，写下的 `T` 不属于它，可写的拼写只有值自己的类型。
- **zfn 是普通 fn 的超集**：普通代码（计算/控制流/普通 call/defer/err 处理）全支持
- **UserRet 必须在 spawn 点可解析**：UserRet 参与 ABI（`DriveStatus`）与帧布局（§2 的 root frame 尾随、§5.1 的
  spawn 分配式）。显式错误集声明时即定；**推断错误集（`!T`）亦支持**（具体与泛型）：
  具体函数在声明处登记，泛型函数每实例各拥其集，spawn 点按需 resolve 并按 coercion 判定
  Result 一致；解不出的集响亮失败，不进 codegen。设计细节见 `Sema` 的 inferred UserRet shadow
  注册路径与 `Zcu.zfn_user_ret_types`／`zfn_user_ret_types_by_nav` 的注释。
- 分类约束（z 元素间；`leaf`／`compositor` 只是 AstGen 的源码形状术语，Sema 与 lowering 不读取它）：
  - **compositor**：含 `zcall` 或 `zfor`（无 `@yield`）
  - **leaf**：含 `@yield`（无 `zcall`/`zfor`）
  - **混用 zcall/zfor 与 @yield → 编译错**
  - **完全无 z 元素 → 编译错**（无挂起点无意义；AstGen/ZIR 层扫描确认）
  - 分类与混用判定都读**源码形状**（AstGen 的 ZIR 扫描），Sema 的 comptime 裁剪在其后：
    `if (false) @yield();` 仍通过 leaf 判定（`zcall`／`zfor` 同理通过 compositor 判定），但进入
    lowering 的 AIR 可以没有任何挂起点；这样的 body 仍按 zfn 布局并正常驱动（`pc` 槽只写入 0、
    入口 dispatch 只有 entry case、无 child 槽）。两个 comptime 死分支分别写 `@yield` 与 `zcall`
    也仍然算混用。
- zcall 的 callee 必须是 zfn；普通 fn 调用用普通语法 `foo()`
  - callee 可为**限定名**或**方法**语法（`zcall ns.helper(v)` / `zcall obj.method(v)`）：receiver 作为**首个实参**传递，照常占用一个帧槽；callee 仍必须是 zfn
- **`zcall` 的站点内联（当前形状判据：纯尾；判据，不是诊断）**：body 的挂起类 z 元素恰好一条源码
  `zcall`、该站点是 body 最终 `ret` 的操作数本身、且**站点处**没有 live plain defer 与 live errdefer
  时，该站点在编译期把 callee 的 body 内联进本函数，替换掉站点：没有子帧、没有参数副本、没有那次 call
  （展开规则与边界见 §5.2）。AstGen 把当前形状判决写进站点 payload 的 `inline_candidate`；Sema 在站点
  再叠加 callee 与类型条件后决定是否内联。机制名是站点内联；纯尾只是当前判据，不是内联的固有条件。
  不满足判据不是错误，只是走普通 `zcall`；本特性不新增任何诊断。

> **zfn 内的 loop-switch dispatch（现行形状）**：`loop_switch_br` 进入 zfn 后被扁平化；非零宽操作数的
> lowering 把 head 做成带块参数的 `z_label(T)`：初入边以 `z_br(head, initial_operand)` 进入，每个
> `switch_dispatch` 以 `z_br(head, next_operand)` 沿回边送回下一个操作数，head 的块参数值直接作为
> label-based `z_switch_br` 的操作数，case/else 直接命名 case body 的 `z_label`。零宽/折叠 switch
> 不建块参数，head 保持 void label。操作数是 `zcall` 结果时，子调用仍把结果写进 caller-side 结果槽
> （同段 `.stack` 或跨挂起 `.frame`）；`switch_dispatch` 是普通 reader，其结果槽 load（或普通值）
> 直接作为 `z_br(head, next_operand)` 的分支实参，没有 loop-switch 专用存储槽。case hints 与
> else hint 都随 switch payload 保留；dispatch 形状不引入 `blockaddress`/`indirectbr`，非 `-ffuzz`
> 构建的 lowered zfn 仍可内联。`-ffuzz` 下源码 `cond_br` 臂与 `try` 错误臂的覆盖点和其他函数一样在 pc 表里取
> `blockaddress`，所以带覆盖点的 zfn 与带覆盖点的普通函数同受 LLVM 的永不内联规则约束；无覆盖点的
> zfn 仍可内联（`z_switch_br` 与上游 `switch_br` 一样不携带覆盖点）。user switch 与
> loop switch 的 head 都走 `z_switch_br`，上游普通 fn 的同一指令仍由后端按原生 case block ＋
> jump table/switch 发射，不受影响。纯 VM dispatch（无 suspend/zcall）应写普通 fn：zfn 至少需要一个 z 元素，且只有普通 fn 保留 direct-threading。用
> `blockaddress`/`indirectbr` 复刻上游跳表不作为默认路径（会牺牲内联）。

#### 1.2 原语（全部独立 ZIR tag）
| 原语 | 语法 | 可用位置 | 语义 |
|---|---|---|---|
| @spawn | `@spawn(alloc, f, args[, init_args]) -> error{OutOfMemory}!*@Task()` | 任意 | 创建并立即执行 root task |
| @resume | `@resume(t, arg) -> void` | 任意 | 恢复挂起的 task |
| @cancel | `@cancel(t, arg) -> void` | 任意 | canceling=true + resume（幂等薄封装） |
| @yield | `@yield() -> ResumeArg` | leaf 内 | 挂起；返回本次 resume 注入的 arg |
| zcall | `zcall callee(args) -> T` | compositor 内 | 子帧内联的调用（callee 的帧进 caller 的 `child` 槽）；callee 返回任意 T |
| zfor | `zfor (it) \|x\| { ... }` | compositor 内 | 可挂起迭代：每次条件求值发一条 `zcall` 驱动 `next`（`next` 必须是 zfn 且返回 optional）；不新增 ZIR tag，复用 `for_state`/`for_cond`/`for_capture` 与既有 `.z_call` 站点 |
| @task | `@task() -> *@Task()` | **任意 zfn 内** | 拿当前 task 指针（取当前 lowered zfn 的 task 参数，pass 映射） |

- `zfor` 的操作数与接收者正交：值操作数（非指针的迭代器值，含 `zfor (it)`、`zfor (make())`、
  `zfor (make().it)`、`zfor (getArray()[0])`、`zfor (p.*)`、`zfor (@field(...))`）复制进 mutable
  `iterator_slot`，`iterator_ptr = &slot`；指针操作数（`*It`/`*const It`，含 `&place`、`p`、返回
  指针的 call）借用 pointee，`iterator_ptr = operand`。`zfor (it)` 是快照，`zfor (&it)` 推进原对象。
  `Self` 从 `iterator_ptr` load copy，`*Self`/`*const Self` 传 `iterator_ptr`；`*const` 指针配
  `*Self` 报 mutable receiver，值操作数复制后是 mutable 副本。详见
  `docs/discussions/2026-11-16-iterator-protocol.md` §2.2。

- @resume/@cancel 返回 void；完成探测 = 用户 `switch (task.state)`
- @spawn 目标约束：f 必须 zfn 且 **user return type == Result**（Sema 纯类型检查，零函数体分析；
  泛型 f 按**实例化后**的 UserRet 逐个比较 —— 同一模板 `f(u8)` 可 spawn、`f(u16)` 被拒）
- @spawn 第 4 参由主模块 `ZContext` 是否声明有效 `init` 决定（2026-12-27 用户决策）：有 `init` 时
  **必须**给出，即使 `init` 无尾随参数也须显式写 `.{}`；该实参是 `init` 尾随参数的**位置实参元组**，
  类型不符报实参自身错误，省略则报 `@spawn requires a fourth argument when ZContext declares init`。
  无 `init` 时**不得**给出，上下文取 `ZContext` 默认字段值（无默认值的字段 ⇒ 编译错），写了则报
  `@spawn takes a fourth argument only when ZContext declares init`；参数个数不是 3/4 ⇒
  `@spawn expects 3 or 4 arguments`
- zcall callee 返回无限制（任何普通 fn 加 zfn 标记即可协程化）；**不设 Result 门** ——
  同一 zfn 经 zcall 使用时 UserRet 任意，只有作为 @spawn 目标时才比较

#### 1.3 主模块（main_mod）声明（可选）
```zig
// 主模块根源文件（无声明则全缺省）
// 声明钩子：只认下面列出的固定名字（Result/ResumeArg/init/on_finish），
// 可带任意运行时载荷字段；其余声明不是 z 方言钩子。
// 结构体本体作为运行时载荷内联进 @Task()。
// 声明序仅供阅读（实际偏移由自动布局决定）；pass 按**字段名**解析并校验索引与类型（`z_lowering.zig` 的 `TaskAbi.Head.resolve`，现位于 `src/z_lowering/TaskAbi.zig`）。
pub const ZContext = struct {
    pub const Result = u32;                       // spawn 目标返回检查
    pub const ResumeArg = struct { fd: i32, ev: u32 }; // @yield 返回 / @resume 参数
    timer: ?Timer = null,  // ... 任意运行时 TCB 字段（可插拔）
};
```

#### 1.3.1 编译器按名发现的声明

一个编译只有一个生效的上下文，且只认**主模块（`main_mod`）根源文件**里的 `ZContext`；被 `@import` 的依赖模块中的同名声明不参与契约。普通 `build-exe`/`run` 与 `--test` 下 `main_mod` 就是编译根（`root_mod`）；标准 `zig test` 下 `main_mod` 是被测试的项目模块（不再取 test_runner）；build runner 编译下是用户的 `build.zig`。`std_options`、`panic`、`@import("root")` 等 std/编译器 root 约定仍指向 `root_mod`。`main_mod` 没有根源文件时按缺省回退 `DefaultContext`，不回退到 `root_mod`。`ZContext` 声明在主模块根源文件里，而读它的 z 站点可以出现在任意文件：`Sema` 在每个 z 站点读取，并把推导出的 context 与两个载荷类型一起交给 `std.co.Task` 实例化。所以每个名字要么是 `pub` 声明、要么缺省。私有声明（即使在主模块根源文件里可访问）一律报 `'<name>' is not marked 'pub'`，不按缺省处理——否则主模块根源文件里的 z 站点看得见、被 import 文件里的 z 站点看不见，同一份程序能否编译会取决于站点位置。缺少名字才按下表取缺省。实例化出的 `@Task()` 结构体把两个类型导出为 `Result`／`ResumeArg`，库代码可据此做编译期自检。

| 名字 | 缺省 | 编译器要求的形态 | 发现者 / 消费者 |
|---|---|---|---|
| `ZContext` | 无声明（或 `main_mod` 无根源文件）⇒ `std.co.DefaultContext`（它不声明两个类型名，逐名回退后均为 `void`，无钩子） | 主模块根源文件里的 `pub` 结构体；本体是 `@task().ctx` 的运行时载荷 | `Sema.getZTypes`；其命名空间是下四项的查找范围 |
| `Result` | 缺少该 decl ⇒ `void`（逐声明回退，不要求与 `ResumeArg` 同时声明） | `pub` 类型声明；必须可跨帧持有值（拒 comptime-only、`noreturn`、`error{}`，见下文） | `Sema.getZTypes` 校验；`@spawn` 目标的 user 返回类型门；`task.state.done` 的载荷；`@Task().Result`（库内自检） |
| `ResumeArg` | 缺少该 decl ⇒ `void`（同样逐声明回退） | `pub` 类型声明；约束同上 | `task.state.resuming` 载荷；`@yield` 的返回值与 `@resume`／`@cancel` 的实参类型；`@Task().ResumeArg`（库内自检） |
| `init` | 无该 decl ⇒ 取上下文类型的默认字段值（等价 `Context{}`），不是空壳钩子 | `pub` 普通函数 `fn (*@This(), ...) void`：首参精确为 `*@This()`，其余为位置运行时形参，禁 `comptime`／泛型／变参／`zfn` | `Sema.getZContract` 校验并把函数值与余下形参交给 spawn 头；有 `init` 时第 4 个 `@spawn` 实参元组必传（零尾参写 `.{}`），在分配后、首驱前转发给它 |
| `on_finish` | 无该 decl ⇒ 不插入终态调用 | `pub` 普通函数 `fn (*@This(), *@Task()) void`：两参精确匹配，禁 `comptime`／泛型／变参／`zfn` | `Sema.getZContract` 校验并发布 nav + 指针类型；lowering pass 在每条终态路线上先提交 tag、再调它，之后不再访问 task（语义见 §5.1） |

除了主模块声明与这四个可选 decl，`ZContext` 里其他 `pub` 声明都只是普通 Zig，不会激活方言行为。编译器还会先从 `std` 按名取 `co` 命名空间，再从中取 `Task`／`DefaultContext`（`DriveStatus`／`spawn_alloc` 同样按名取），但那是实现模板的锚点，不是用户可替换的钩子；钩子由 Sema 校验后发布给 pass，pass 自己不重新查名、不重读签名。`Task` 是纯实例化模板 `Task(Context, Result, ResumeArg)`：Sema 传入已推导并校验过的三个类型，模板不再按名读取任何声明。

`Result` 与 `ResumeArg` 都跨帧边界：前者存在任务头的完成态里，后者由 driver 写进 payload 再被挂起体
读回，所以两者都必须**能持有值**，zfn 自身的 user 返回值同理。两类拒绝，机理各一句话：

- **comptime-only**（`type`／`comptime_int` 之类）没有运行期表示，写不成跨帧的值；zfn 是运行时无栈
  协程，comptime-only 的结果还会让整个体现在编译期（这也正是 comptime block 里禁用 z 原语的理由）。
  `void`、`u0`、单变体 enum 这类**零位但可表示**的类型照常接受。
- **没有值**（`noreturn`、`error{}`；用户裁定，2026-11-06）：两者都不可被值实例化，`undefined` 也不是值。判据就是编译器自己
  回答“读这个类型的值永远不会返回”的那个谓词（`Type.isNoReturn`），因此 `error{}` 不指名任何错误，
  却与 `noreturn` 同族——不靠类型名特判。读这两类值都被判为不可达（switch prong 的 capture 分析据此
  直接判该 prong 不可达），所以写进去的载荷没有消费者能被发射出来。结果侧由 body 在完成时写入、
  driver 读回：`noreturn` 让 `state.done` 永不可达 ⇒ 任务永不进终态，`Task.free` 只接受终态（§2）
  ⇒ 按契约无法释放；`error{}` 的完成载荷存了也读不出来。`ResumeArg` 由 `@resume`／`@cancel` 的实参
  写入，两个内建都形成不了这两类实参。替代写法：`void`（body 在挂起点读 `@task().canceling` 后
  `return`，任务仍可取消、可释放）；`ResumeArg` 要“无 resume 值”就写 `void` 或空 struct。

  同一个谓词圈定的边界——**接受**：`void`／`u0`／`struct {}`／`union {}`／零长数组与向量（各有一个
  值）、空 enum（唯一值是它自己的 `u0` tag）、`?noreturn`（唯一值 `null`，`return null` 走得通完成
  路径）、`error{}!T`（错误联合有成功载荷）。只看声明的类型本身：内部含无值字段的聚合（如
  `struct { e: error{} }`）不是本条的拒绝面，读该字段会让 codegen 崩在上游缺口上
  （Sema 在无值读前返回、codegen 按 liveness 跳过它，body 没有 terminator；本仓只记账）。

两族措辞：`… must not be comptime-only, found '<ty>'`、`… must be able to hold a value, found '<ty>'`；
zfn 返回类型那条另带一句说明为什么。`Result`／`ResumeArg` 缺省都是 `void`，不受影响；`ResumeArg` 取 `void` 使 `@yield()` 可直接作语句，无需 `_ =` 丢弃。

#### 1.4 特殊导入名
`@import` 在模块依赖表之前识别保留名 `std`、`root`、`builtin`、`this`：
- `std`：标准库；
- `root`：当前编译的编译根；
- `builtin`：当前 module 的 builtin 反射模块；
- `this`：当前文件所属 module（current module）自身的源文件 namespace。

`@import("this")` 按 current module 解析；`@This()` 保持上游语义（当前容器类型），与它无关。
`@embedFile` 对这四个保留名解析到对应 module 自身的源文件；没有源文件的 module 对
`@import("this")` 走普通模块缺失诊断。保留名在依赖表之前解析，不能通过 `--dep` 的导入别名覆盖；
模块自身可以命名为 `this`（`-Mthis=...` 或 `this.zig` 的隐式模块名），它只能经其他导入别名引用，
`@import("this")` 始终指向当前文件所属 module。

### 2. 类型层（编译器合成）

```zig
@Task() = struct {
    ctx: ZContext or struct{},   // 可插拔 TCB（内联；用户读 @task().ctx）
                                          // 无 init ⇒ 以该类型的默认字段值初始化（≡ `Context{}`；
                                          // 某字段无默认值 ⇒ spawn 处编译错；零尺寸/`void` ⇒ 不写）；
                                          // 有 init ⇒ 钩子就地构造（见 §5.1 第 4 步）
    entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus, // 保留字段（§3）
    alloc_align: u16,  // 保留（**分配对齐** = max(@alignOf(@Task()), frame_align(f))：@spawn 写入；
                       // free 需逐位相同的对齐（见下方“分配与释放契约”），帧偏移则由它派生；
                       // A 是 2 的幂，最大可表示 32768；更大的 A 在 @spawn 点编译期拒绝）
    alloc_size: u32,   // 保留（整块分配长度：Allocator.free 收 slice，必须知道长度）
    state: union(enum) {
        spawning,                   // 首驱中（瞬态，无 payload；唯一写者 = spawn 头）
        resuming: ResumeArg,        // 本次 drive 的接续上下文（resume/cancel 的 arg 写入；存留整个 drive）
        yielded,                    // 挂起（驱动侧可见）
        done: Result,           // 终态，payload = root 结果
        canceled,                   // 终态（done/canceled 互斥）
    },
    canceling: bool,                // 隐藏位（用户不可直写）
};
```
- **三种“顺序”不得混淆**：① **逻辑索引**（pass 内部按**名**解析并校验索引与类型 ⇒ 重排/改名在降层时
  大声失败）**等于声明顺序**；② **物理布局**由 Zig 自动布局自由决定（**索引 ≠ 内存偏移**）⇒ 用户不得
  假设任何字段偏移；③ `state` 内变体索引是 `union(enum)` 的 tag 顺序，与字段索引是两套常量
- **变体按“执行态 → 稳定态”排列**：`*-ing`（`spawning`/`resuming`）是同步 drive 内的瞬态，
  `*-ed`（`yielded`/`done`/`canceled`）是驱动侧可观察的稳定态；声明顺序就是 tag 顺序，pass 的
  `TaskAbi.StateIndex` 逐名校验它
- **字段对照表**（索引/类型/写者；物理偏移见上条 ②）：

  | 逻辑索引 | 字段 | 类型 | 写者 | 驱动侧读点 |
  |---|---|---|---|---|
  | 0 | `ctx` | `Context`（= `ZContext` 体；未声明时 `struct{}`） | `@spawn`：`init` 钩子或类型默认值 | 用户经 `@task().ctx` |
  | 1 | `entry` | `*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus` | `@spawn` | drive load → 间接 call |
  | 2 | `alloc_align` | `u16`（= `A`，字节） | `@spawn` | load → 零扩展到 `usize` → 派生帧偏移 |
  | 3 | `alloc_size` | `u32` | `@spawn` | 用户 `free`（头里携带，因任务可活过 spawn 作用域） |
  | 4 | `state` | `union(enum) { spawning, resuming: ResumeArg, yielded, done: Result, canceled }` | spawn 头 / drive / lowered zfn（`done` payload 经 result 指针） | 门卫与终态判定 |
  | 5 | `canceling` | `bool`（隐藏位） | spawn 头（false）/ `@cancel`（true） | leaf 协作感知 |

  `state` 的大小随 `Result` 变化（`.done` 的 payload 内联）⇒ `Result` 直接进头的大小预算
  （`tests/task-head-layout*.zig` 钉住）。pass 要求 prologue 必须写入的是 1/2/3/4/5，**不含 0**
  （`ctx` 的写入形态随 `init` 有无而变，由覆盖断言单独处理）

- **对齐上限**：`A` 是 2 的幂，`u16` 能表示的最大对齐是 **32768**（65535 虽在 u16 内，但不是 2 的幂）。
  `A > 32768`（例如 64 KiB 对齐的局部量）在 `@spawn` 点**编译期拒绝**，报文归
  `shape.spawn{alignment_too_large}`；不能留给运行期 `@intCast` 截断/陷阱。正常帧的 `A` 是 1–64。

- **唯一形态**：只有 `*@Task()`（擦除），无值类型、无 @Task(T)/@Task(f) 变体
- **task 与 `@Task()`**：task 是一次 `@spawn` 的整块分配（head + 尾随 root frame）；`@Task()` 只是 head
  类型，`*@Task()` 是 head/allocation-base 指针。`zcall` callee 的 child frame 内联在 caller 帧的
  `child` 槽，仍是同一个 task；task 之间没有父子关系（`@spawn` 创建并启动新 task，`@resume`/`@cancel`
  驱动目标 task）
- root frame 内存**尾随 @Task() 之后**，起始偏移按分配对齐向上取整，记 `S = @sizeOf(@Task())`、
  `A = alloc_align = max(@alignOf(@Task()), frame_align(f))` ⇒
  **帧起始偏移 = `alignForward(S, A)`**（`@spawn` 分配总 size = `alignForward(S, A) + frame_size(f)`）
- **帧对齐不变式**（两个条件必须同时成立，缺一即错位）：① 分配基址对齐 `A`；
  ② 帧偏移 = `alignForward(S, A)`，是 `A` 的整数倍（因 `S` 已是 `@alignOf(@Task())` 的倍数，而它整除 `A`）
  ⇒ 帧首地址天然对齐 ⇒ 帧内槽位（按类型布局排布）随之对齐，用户对帧内局部量取址拿到的指针不再过声称
- **头存 `alloc_align` 而非帧偏移**（改型判据）：偏移是 `A` 与**编译期常量** `S` 的纯函数 ⇒ **可派生**，
  不占头空间；`A` 不可派生（同签名的不同 zfn **共用 `@Task()` 类型、但不共用帧对齐** ⇒ 逐 task 不同）
  ⇒ 头存不可派生的原始事实 `A`，派生的偏移在使用处现算。**恒等式**：pass 原式
  `alignForward(S, frame_align(f))` 与现式 `alignForward(S, A)` **恒等**——若 `frame_align > alignOf(@Task())`
  则 `A = frame_align`，两式字面相同；若 `frame_align ≤ alignOf(@Task())` 则 `S` 同时被两者整除
  （均为 2 的幂），两式都等于 `S`。⇒ 实现须统一用 `A` 计算（消除“二者恰好相等”的隐式依赖）。
- **成本**（已审议）：每次 drive 额外 2 条 ALU（`add` + `and`；`S` 常量折叠掉），load 条数不变
  （改前 load `frame_off`、改后 load `alloc_align`，均一条 load；`alloc_align` 是 u16，读后零扩展一次到
  `usize`）；`A` 是运行时值 ⇒ **LLVM 不可折叠**
  （drive 侧是独立合成体，不知该 task 来自哪个 `@spawn` 点）⇒ ReleaseSmall 下同样存在，
  但相对一次 drive 的全部工作属噪声级（OoO 下与相邻指令并行）。**取舍**：省 4 B 常驻内存 > 2 条瞬时 ALU；
  **附带消除** `frame_off ≤ u32` 约束（不再存它），`alloc_size: u32` 的长度上限仍在
- **用户可见性**：`alloc_align` 是头保留字段（用户禁写）；`tests/spawn-align-request.zig` 改读它并现算偏移
  （该测试钉的正是帧对齐不变式，改造后继续有效）；须另立测试钉上述恒等式
- 用户可见字段：`t.state`（switch 探测）；`t.ctx`（TCB 字段）；`t.canceling`（只读；读全部合法，写禁见 §5.2）
- `entry`：lowered zfn 入口（擦除签名）。源码类型恒为四参
  `*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus`；开启 error tracing 时，
  机器原型在最前面多一个 trace 指针（Debug 默认；`-fno-error-tracing` 与 ReleaseFast/Small 没有），
  两种形状都由同一份源码生成。`@spawn` 写入、pass 侧 drive 读取，用户禁写；读放行只用于观察（例如比较
  函数指针）。**`entry` 不是用户调用通道**：`t.entry(task, frame, result, params)` 即使能通过源码
  类型检查，也绕过 drive 状态机、resume 协议与取消门卫，调用属 UB；编译器不为 pass/drive 之外的调用
  提供任何保证。四参不是 ABI 错位：源码级 `@TypeOf` 看见四个 z hidden，trace 是 `auto` 调用约定按
  构建配置补的前导参数（`zAbiHiddenStart` 只数 z hidden，不数 trace）。

**分配与释放契约（判据）**：`@spawn` 的头与帧是**一次分配**（基址 = task 指针），分配与释放走
`Allocator` 的 **raw 层**：`std.co.spawn_alloc` 用 `rawAlloc`、释放用 `rawFree`。理由与契约：
- **为何 raw 层**：`rawAlloc`/`rawFree` 是 vtable 的直接转发（`Allocator.zig` `rawAlloc`/`rawFree`），vtable
  五槽非 optional ⇒ 任何分配器实现均有，**对实现方零额外负担**；而公开的 `alloc`/`alignedAlloc`/`free`/
  `destroy` 都要求 alignment 为**编译期常量**（`[]align(A) T` 携带承诺），本项目的分配对齐
  `alloc_align = max(@alignOf(@Task()), frame_align(f))` 由 **pass 降层时**算出，类型系统无法表达
  ⇒ raw 层是唯一可行路径。
- **对齐必须逐位相同**：`resize` 槽文档明文要求 “`alignment` must equal the same value that was passed as
  the `alignment` parameter to the original `alloc` call”；GPA 的 alloc/free 用同一公式
  `size_class_index = max(bitSize - clz(len - 1), intFromEnum(alignment))`（`heap/debug_allocator.zig`
  alloc/free 两处）⇒ 传错 alignment **会算错 slot 索引**（踩相邻槽位或 Debug 下报
  “Allocation alignment does not match”），而非仅“未定义”。⇒ 分配时的 `alloc_align` **必须随头保留**
  （`alloc_size` 同理，free 需逐位相同的长度）。
- **不用 `destroy`**：`destroy` 取 `@typeInfo(ptr).alignment`，对 `*@Task()` 即 `@alignOf(@Task())`；
  当 `frame_align > alignOf(@Task())`（`tests/frame-align-hostile-alloc.zig` 钉此场景）时它会传错对齐。
- **经审偏离**：`raw*` 文档标注 “not intended to be called except from within the implementation of an
  Allocator”；本项目从使用者侧调用，属**经审议的偏离**（无公开替代 + 语义与 `free` 等价 + std 内部对
  backing allocator 同样如此调用）。
- **与 `spawn_alloc` 的封装边界**：`spawn_alloc` 只补公开 API 的 `null → error.OutOfMemory` 转换；
  `@memset(undefined)` / `@alignCast` / `[]T` 包装均不做（随后即 store 头字段；alignment 记在头里）。
- **释放入口**：`Task.free(allocator)`（库函数，`std.co.Task` 的方法）：`rawFree` 整块分配，
  长度取 `alloc_size`、对齐取 `alloc_align`，逐位回传；仅终态可释放（safety 构建断言
  `state ∈ {.done, .canceled}`，优化构建视为配对违反，与重驱终态同规则）。

### 3. Frame 层（pass 内部，用户不可见）

```zig
Frame(f) = {
    pc,        // 程序计数器：**entry label 与各 continuation label 的逻辑地址**（稠密标签地址空间：
               // 0 = entry label；k+1 = 第 k 个挂起点的续点 label，序 = `suspend_points` 顺序 ✓）
               // **位宽自适应**：按最大地址（挂起点数）取 u8/u16/u32（见 §3.1）；首入 = 0；
               // @yield/调用结果就绪时写常量（一条 store），
               // 全程无分支：入口恒 `z_switch_br(pc)` 解码到 label（LLVM 层是 `switch`；无 blockaddress、无 indirectbr ✓）
    params,    // user params 槽（**按需**：只给 `frame` 档的多值运行期参数，判据见 §3.1）
               // 首入一次性 store；`stack` 参数走 callee 的 per-drive 栈 tuple，`none` 不占槽
    locals,    // 帧内局部存储（**按需**：栈层成立就不进这里，见 §3.1）：用户 `var` 与编译器生成的
               // 局部同等对待 —— 未得栈籍的 alloc 局部、调用结果、`@yield` 的 resume 值、以及
               // 跨挂起被 spill 的寄存器值。loop-switch 操作数不在本组：head 是带块参数的
               // `z_label(T)`，只跨同一 drive 的 back edge，无存储槽（见 §1.3）。每个槽由唯一一个判决
               // 产出（`FrameSlotSource`），"为什么在这个组里"是放置的属性，不是版式的属性
    child,     // zcall 子帧逻辑 union 单槽（帧内联，无动态分配；当年旧案：单字段 =
               // max child frame（按 `abiSize` 取最大，**等大保留先者** ⇒ 选择与候选顺序无关），
               // 槽的声明对齐取所有候选 `abiAlignment` 的最大；调用点内 bitcast 到各自 callee
               // 帧型（LLVM 零指令）；顺序 zcall 同时至多一个 child frame 活跃；布局对应旧 C 原型的 child union）。
               // 内联后的站点不产生 child 槽，也不产生参数槽（§5.2）
};
// 无 result 字段！结果由发起者提供的 result 指针承接（见 §1 §5.2 与 result 指针模型条）
```

**pc 是逻辑地址**：`pc` 的取值空间是 `0..N`（`N = suspend_points.items.len`）。地址 `0` 对应 entry
label，地址 `k+1` 对应第 k 个挂起点（`suspend_points` 顺序）的 continuation label；`emitEntryDispatch`
为每个地址发一个 case，case 目标直接是该 `z_label`，表外落到 `unreach` miss arm。地址空间稠密且每个地址
恰有一个 label，所以宽度只需容纳最大地址 `N`（`pcSlotType`），入口 dispatch 就是把这个地址解码成
label 的稠密 `switch`。

#### 3.1 帧内提升判据与帧版式不变量（判据裁定：发射序 CFG 的跨挂起可达性，2026-11-09）

**提升判据（“按需提升”的可执行口径）**：`alloc` 仅在下列两条**全部不成立**时留在**栈**上，否则进帧 ——
① 没有任何由它派生的存储访问与它不在**同一个 segment** 内（`crosses_suspend`）；② 没有任何地址逃逸到分析跟不上的
持有者（`address_escape`：普通调用/`zcall` 实参、`return`、写进别的存储、`asm`、atomic 家族、无法追踪的
整数运算等）。**语义边界**：局部进帧是**跨挂起存活的必然**，不是“分析尚未完成”；栈局部只在
“其地址不跨挂起”时可证。漏参考与读不懂的操作数不是提升理由：`buildUsersIndex` 在放置前就拒绝整个 body
（`emit-verify-missed-ref`／`operand-walk`），它们到不了放置。`alloc` 或它的某个使用不在发射序里也不是
理由：`alloc_insts` 来自 body tree，成功走查记录 main、每个 cleanup body 与每个容器子体的全部成员；两者不一致
是 body 收集与走查的内部不变量破，`abortCompilation` 报 ICE，而不是静默进帧。

“同一个 segment”的判据是**发射序控制流图上的可达性**，不是写入位置上的段号比较：读与定义同 segment ⇔ 从定义的
可用点出发（`zcall` 结果与 `@yield` resume 值从续点起算，它自己那次挂起不算），到读的**每一条**路径都不穿
挂起点，即值不在任何挂起边上活跃。三种读都进帧：挂起点在定义与读之间；读被环回再次带到挂起之后（发射序上看
读写在挂起之前，`live-across-suspend` 记录这一种）；读根本不在定义的 segment 内（cleanup body 由 cancel arm
进入、没有普通指令可达它，读到的是上一次 segment 留下的值）。定义自己若在同一环上重新执行，它送的是**新**值，
绕回定义的路径不算跨挂起。

`.alloc` 的 segment 问句以存储的**建立锚点**为定义侧：默认是 `.alloc` 自身；当 `.alloc` 的最早一个 laid-down
非 silent use 是直接写该 alloc 的初始化 `.store`/`.store_safe`，且该 store 支配其余所有非 silent use 时，以该
store 作为锚点——此前没有可观察的访问、派生、观察或逃逸，每次 drive 重新建立的 entry-zone alloca 尚未被读写，
其后的全部使用才定义该局部是否跨挂起。（debug record 等 silent 记录不参与“最早 use”与支配检查，也不改变锚点。）
store 之前存在任何非 silent use、分支/多初始化路径使该 store 不支配其余 use、或首个 use 不是直接写该 alloc 的
store（派生字段写、`memset`/`memcpy` 等）时，仍以 `.alloc` 自身为锚点。该逻辑锚点不改变 AIR 指令顺序；这类栈
局部的 `.alloc` 定义由 prologue 铺在 entry zone（LLVM 本就把 AIR alloc 提到入口块），使定义支配后续 segment
的读与全部 debug record（包括位于初始化 store 之前的记录）。放置复验与帧展开证明都查询同一锚点。

第 ② 条按**地址派生闭包**判定：从 `alloc` 出发，沿指针运算、字段/切片、`@ptrCast`/`@alignCast`、
optional/聚合载体、直接 `@intFromPtr`↔`@ptrFromInt` 的 bitcast 往返、源 `.block` 的结果 ref（`br` 的操作数交给块，该结果 ref 就是后续消费者的名字）等可追踪派生传播；只有派生后的真实存储访问
（`load`/`store`/`ptr_elem_val`/`slice_elem_val`/`memset`/`memcpy` 等）和 drive 实参过第 ① 条。
派生指令本身若与 alloc 之间隔着挂起，也是一次跨 segment 的地址观察，按第 ① 条进帧（零宽地址的稳定性即此形状）。
**地址值的观察**同理：比较（严格与 `_optimized` 两种拼写、标量与向量两种形状）、指针谓词的值形式
（`is_null`/`is_non_null`/`is_err`/`is_non_err`）与 `@prefetch` 不触碰地址命名的存储，但它们读的是地址的位 ——
跨 segment 读到的必须是声明段那一份，所以它们和真实访问一样过第 ① 条。
**载体字段的读取**是第三种：`slice_len` 读切片的长度、`get_union_tag` 读 union 的 tag，读的是承载地址的聚合里
**另一个字段**，既不是地址的位、也不是地址命名的存储。它同样过第 ① 条，因为该字段同样是声明段产生的那份值；
把它与地址观察合成一类会让规则声称读了一处它没读的字节，单独一类则让“这条 use 读什么”有唯一答案。
发射器根本不落指令的调试记录（`dbg_var_*`）不在此列：没有读取点，就没有可跨的东西。
读不懂的 tag、追不到的派生和任何存储发布仍然一律进帧，这是没有形式化健全性证明时的 fail-closed 边界。
`@spawn`/`@resume`/`@cancel` 的用户操作数按 §6.7 第 8 条归为 drive 实参，不再一律触发第 ② 条；
跨 segment 使用仍是 UB，放置只承诺本次 drive。

**帧版式不变量**：`pc` 恒为 field 0（派发与单测依赖）；其后按 `params → locals → child` **组秩递增**
（`assertLayout` 断言：存在组按秩单调、非空、缺席组起点未设）；每个槽按**自身自然对齐**声明；
`pc` 位宽自适应（按最大地址、即挂起点数，取 u8/u16/u32）；帧起始偏移 = `alignForward(@sizeOf(@Task()), alloc_align)`、对齐 = `frame_align(f)`。

**参数的传递档位（`ZFnParamFact.PassingMode`）**：声明运行期参数 = 实例 `FuncType.param_types` 去掉末尾四个隐藏
参数（`comptime` 形参在实例化时已不在其中）。每个声明运行期参数按 `ParamFact.init` 分三档，
表 `zcu.zfn_param_facts` 与 `zfn_frame_types` 同批发布，caller 与 callee 观察同一份参数事实：

- **`none`**：单值参数（`void`、`struct {}`、`[0]T`、单变体 `enum`／`union(enum)`，以及泛型实例或
  `anytype` 绑定到这些类型时）。它没有 `.arg`、不占任何传递路径、不 store、不 load，body 对它的引用
  直接绑定该类型的唯一值：零宽 store 在 LLVM 下不可表示，而按声明位置寻址槽会让它后面的参数整体错位。
- **`frame`**：多值参数，且存在一个 emitted reader 与它的 `.arg` 之间有挂起点跨越（`SuspendCrossing`
  不为 `none`；`unknown` 一律计入 crossing）。它占 `frame.params` 的一个槽；槽位游标只数 `frame`
  成员，`stack` 与 `none` 不推进它。
- **`stack`**：多值参数，且每个 emitted reader 与它的 `.arg` 之间都没有挂起点跨越（`SuspendCrossing.none`；
  读在源码里写得早但被回边带到挂起之后的仍算 crossing）。它不占 `frame.params` 槽，首次驱动时按
  声明序打包进 callee 发布的 `StackParams` tuple（只含 `stack` 参数，字段类型就是声明类型），经隐藏
  第四参 `params` 传入；没有 reader 的多值参数也属于这一档，仍保留 tuple 字段并由 caller 填值。
  同一 zfn 实例的 `StackParams` 类型由 `zcu.zfn_param_facts` 的 `stack_params_ty` 发布；每个实例
  都发布一个 interned tuple，没有 `stack` 参数时是规范空元组 `.empty_tuple_type`（`abiSize = 0`、
  `abiAlignment = 1`）。运行期是否需要存储与传递槽由 `ZFnParamFact.hasStackParams()` 判断
  （`stack_params_ty != .empty_tuple_type`）。

**loop-switch 操作数不进 `locals`**：它只跨同一 drive 的 back edge —— head 的初入分支、每个
`switch_dispatch` 的分支实参与随后的 `z_switch_br` 都在同一个 drive 内（resume 的 entry dispatch
只进挂起点之后的 continuation，不回 head）。非零宽 head 是 `BlockParams` 物化的 `z_label(T)`
块参数（label 由 emitter 在 head 处铺下，id 由 `BlockParams` 统一分配），块参数值不进帧也不占
entry-zone 槽，并由 `block-param-placement` 的 `direct` 档计数；其 `frame`/`frame_bytes` 恒 0。

**成本上界（实测，2026-09-22）**：全量 497 例 / 895 帧 ⇒ 均帧 **15.2 B**（组和 11.9 + padding 3.3）；
按每帧自身对齐算 padding **地板 = 2.7 B/帧** ⇒ **自由重排最多再省 0.6 B/帧（≈ 均帧 4%）**，
且 `pc` 必留 field 0 ⇒ 真实更少 ⇒ **帧版式重设计不予采纳**（实测见 `docs/perf-baseline.md` §2.5）。

### 4. Lowering 模型（lowering pass 核心）

**zfn → lowered zfn**：`fn lowered(task: *@Task(), frame: *Frame(f), result: ?*T, params: ?*const anyopaque) enum{yielded, done}`
- **恒 4 ABI 参数**（task, frame, result, params）；user params 不在签名
- **`params`** 是 `?*const anyopaque`：首驱由 `@spawn` 或 `zcall` 的 caller 指向本次 drive 的
  `StackParams` tuple（没有 `stack` 参数时为 `null`）；`@resume`／`@cancel` 以及 `zcall` 的续体路径
  恒传 `null`（tuple 只在首驱、第一个挂起点之前有效，不跨挂起存活）
- **result 指针由发起者提供**（spawn/resume/zcall 的 caller），callee 最终 return 时
  lowering 为 `result.* = value; return .done`（无 result 时传 null，跳过 store；
  内层 compositor 的取消臂不执行这条投递，见 §5.5 的「取消路径上的结果位置语义」条）。
  `zcall` 站点的结果位置只有三种来源：caller 隐藏结果位置（`.caller_result`，仅当唯一
  laid-down reader 是紧跟站点的 `.ret`/`.ret_safe`、两侧 UserRet 经
  `resolveInferredErrorSetUnion` 解析后精确相同且 caller 有运行期结果位置时委托；callee 的
  终态写入由 §6 第 4 条的结果位置契约保证）、caller-side 共享 entry-zone 结果槽（`.stack`，
  所有 `.stack` 站点共用一个按最大 `abiSize`/`abiAlignment` 开的 alloca）或 frame locals 槽
  （`.frame`，读者跨挂起时）。源码可见目的地不再有 direct 投递：callee 只写结果槽/隐藏结果
  位置，caller 的源 store 在站点 guard 之后照常复制；取消时源目的地保持调用前最后一次写入。
  callee 的复合返回 `ret_ptr` 访问若跨挂起或逃逸，由 callee 自己在 `frame.locals` 开结果位置
  槽并在终态复制到 caller 结果位置（§6 第 4 条），调用站点不再按 callee terminal 布尔分档。
- **结果投递沿用源 return 的 safety 判决**：源 `.ret_safe`（`Sema.analyzeRet` 按所在 block 的
  `block.wantSafety()` 选定，含 `@setRuntimeSafety` scope）投递为 `.store_safe`；值静态为
  `undefined` 且结果有运行期比特时，后端按安全模式填 `0xaa`（`-fvalgrind` 下同时 mark），与
  普通函数 `airRet(..., safety=true)` 对结果槽的处理一致。`.ret` 仍是普通 `store`；共享退出尾的
  两条 `.ret` 只携带 `DriveStatus`，看不到返回值，不是这条判决的落点。钉子：
  `tests/zfn-ret-safe-fill.zig`（`mode-scope: safety-only`）。
  **内联后的站点没有自己的 `ret` 投递**：内联后执行 store 的是 caller 的 `ret`，所以 safety
  判决取 caller 的 `block.wantSafety()`，callee 的 `@setRuntimeSafety` 只覆盖内联后的 body 内部。
  defined 值没有可观察差异；`undefined` 的 fill 归属在内联后不再能通过被覆盖的预填目的地观察
  （非委派结果槽由 callee 写入，caller 复制回来），判断只由非内联对照钉住。
- 入口 dispatch：**恒稠密 `z_switch_br(frame.pc)`**（LLVM 层是 `switch`；无首入分支、零特殊技巧；
  dispatch 本身不产生 `blockaddress` 与 `indirectbr`，非 `-ffuzz` 构建整个 lowered zfn 两者均为 0 ✓ ——
  与 §1 §3 的帧草图一致，门见 `work/gates/check-dispatch-shape.py`）；
  pc 初始化/重置 = 0（entry label 的逻辑地址 ✓，caller 直接写），@yield/调用结果就绪后 = 该恢复点 label 的逻辑地址（`suspend_ordinal + 1`）
- 覆盖（仅 `-ffuzz`）：源码 `cond_br` 的两臂与 `try` 的错误臂各有一个 `CoveragePoint`；扁平化把覆盖点随
  `z_cond_br` 带到目标 `z_label`，在该 label 块入口发与普通函数相同的 counter 与 pc（门
  `work/gates/check-zfn-coverage.py`）。`z_switch_br` 与上游 `switch_br` 一样没有覆盖点。非 `-ffuzz`
  构建不创建 fuzz table，不发 counter 或 pc；`-ffuzz` 下 pc 表对非入口块取 `blockaddress`，使带覆盖点的
  函数（普通函数与 zfn 同规则）不被 LLVM 内联。
- 重复 resume 已终态（done/canceled）→ 入口 unreachable（UB，配对违反）；
  门卫合成与否只看函数级 optimizeMode（Debug/ReleaseSafe 进 panic，ReleaseFast/Small
  静默 UB）——`@setRuntimeSafety` 细粒度开关暂不识别（局限：z 指令未载 safety 位，真需时再加）；
  后者是行为面的钉子：`tests/resume-after-done-panics.zig` ✓ 钉 mode 方向，
  `tests/resume-after-done-setrt.zig` ✓ 钉 scope 不生效。后端无 `panic_fn` 时退 `.trap`
  （与 `Sema.safetyPanic` 同路：必 abort，不是 UB）

#### 4.1 隐藏参数的存储契约

前三个隐藏参数（`task`、`frame`、`result`）指向**同一块分配里的三个字节区间**，ABI 与优化器对它们的
假设只落在这三块区间上；第四个 `params` 不指向任务内存，它指向 caller 本次 drive 的栈上 tuple
（见 §5.1／§5.2），可能为 `null`：

| 参数 | 区间 | 谁写 | 谁读 |
|---|---|---|---|
| `task` | `[0, S)`，`S = @sizeOf(@Task())` 的头（分配基址） | spawn 头（`ctx`/`entry`/`alloc_align`/`alloc_size`/`state` tag/`canceling`）、drive（`state` tag、`.resuming` 载荷）、lowered body（`state` tag、`canceling`） | 驱动门卫、`@task()`、lowered body（`.resuming` 载荷） |
| `frame` | 头之后 `alignForward(@sizeOf(@Task()), alloc_align)` 起的帧；`zcall` 下是 caller 帧的 `child` 槽 | lowered body 的槽（params/locals/child）、spawn 头的首入参数与 `pc` | 同左 |
| `result` | root：`state.done` 的载荷；`zcall`：`callResultLocation` 解析出的隐藏结果位置（`.caller_result` 委托链）或 caller-side 结果槽（共享 `.stack` alloca / `.frame` 槽） | callee 终态的一次投递 | 发起者（`t.state.done` 或 zcall 结果位置的读者） |
| `params` | caller 本次 drive 的栈上 `StackParams` tuple（`zcall` 站点共享 entry-zone 存储；`@spawn` 站点自持普通栈 `.alloc`），不进帧、不进任务分配 | caller 首次驱动 setup | callee 的 `stack` 参数读者（只在其首个挂起点之前） |

**两条不变量撑住“区间两两不相交”**（它们就是上表能成立的根据；`assertHiddenRegionsStayTyped` 在每个降低的
body 上把这两条的 store 形状当内部不变量检查，违反即 `abortCompilation`：整 union store 的落点就是 `*State`，
与 head／frame 的整块 store 同一道检查）：

1. **状态迁移只改 tag**：`.spawning`/`.yielded`/`.done`/`.canceled`/`.resuming` 一律走
   `set_union_tag`（一条 tag 字节的 store），**不得整 union store**；union 载荷只有两处写者——
   drive 写 `.resuming` 载荷（`@resume` 的实参）、callee 经 `result` 写 `.done` 载荷。
2. **不整块访问**：三个区间只经字段/元素指针命名，不得有元素类型为 head／state union／frame 的
   store（`assertHiddenRegionsStayTyped` 的检查面）。字节级拷贝（`@memcpy` 过 `[*]u8`）不在检查面内：
   那种程序已经在运行时契约之外，类型层没有办法跟住洗过的指针。

**参数属性**：类型擦除给前三个参数留下 `align 1`，而后端把 pass 已经证明的事实重新声明上去——
`task` 取 `@alignOf(@Task())`／`@sizeOf(@Task())`，`frame` 取帧自身的对齐／字节数，`result` 取
`@alignOf(UserRet)`／`@sizeOf(UserRet)`（无运行期位的结果传 null：不声明 `dereferenceable`）。
`params` 不是隐藏内存区间，不声明 `noalias`；callee 总是发布一个 `StackParams` tuple 类型
（无 `stack` 参数时为 `.empty_tuple_type`）。有 stack 字段时，非空值指向该 tuple、null 值在
resume/cancel 与空站点合法，因此声明 tuple 的 `align` 与 `dereferenceable_or_null(tuple_size)`
（不声明 `nonnull` 或绝对 `dereferenceable`）；零字段 tuple 的 `abiSize = 0`、`abiAlignment = 1`，
该指针恒为 typed null，保持 `align 1` 且不声明 extent。
依据就是上面的区间表与 §2 的帧对齐不变式（分配基址对齐 `A ≥ max(@alignOf(@Task()), frame_align)`、
帧偏移是 `A` 的整数倍、`child` 槽的对齐取候选最大值）；钉子见 `work/gates/check-zfn-abi-attrs.py`。

**不声明 `noalias`**（已裁定，理由属语义）：三个指针同属一块分配，而“不相交”只在**访问**粒度成立——
root 的 `result` 就是 `state.done` 的载荷，与 `task` 读写的 `.resuming` 载荷是同一段字节；driver 在
间接 call 返回后经 `task` 读 `state.done`，`zcall` 调用方在返回后经自己的结果位置读该值。
对象级的互不相交承诺会在这些读上换出陈旧值。**`frame` 也不能单独声明**：`noalias` 约束的不是
“三块区间不相交”，而是这次调用期间帧区间只经基于 `frame` 的指针访问；语言把取址逃逸与自引用
局部放进帧，帧地址会进内存再被读回，而 LangRef 的 “based on” 派生规则不含 `load`，读回的指针
不算基于 `frame`——这些受支持的形状会因此成为 UB（实证见 `docs/discussions/2026-11-28-frame-noalias.md`）。
而且它能买到的也不存在：指针实参的 ModRef 区间是无界的，
能约束它的只有 `byval`／`sret` 这类改 ABI 的属性；跨调用转发靠的是让优化器看见被调方 body。
测量形状：`tests/zcall-noinline-frame-local.zig`（未内联的子调用前后对同一帧槽的 store/reload）。
重开判据：LLVM 给出能约束指针实参写区间的非 ABI 属性；或语料里出现没有任何跨根同字节访问、且必须靠别名承诺才能拿下的可测损失；
`frame` 另需帧地址不再跨内存往返（自引用局部与取址逃逸被移除，或被逐 body 证明不发生）。

**反射面看到的是源码签名**：`@typeInfo(@TypeOf(f)).@"fn".params` 是用户参数后接四个无名隐藏参数
（`*anyopaque`／`*anyopaque`／`?*anyopaque`／`?*const anyopaque`），`calling_convention` 仍是 `auto`；
`comptime` 形参在实例化后已不在参数表里。error tracing 的前导 trace 指针是 `auto` 调用约定按构建配置
补的机器参数，不出现在 `@TypeOf`/`@typeInfo` 的参数表里。zfn 本身不是可用的调用通道：普通调用、`@call`
与函数指针 coercion 对 zfn 一律拒绝（`function is a zfn; call it with 'zcall'`），所以反射只能看见、
不能误用。按参数个数生成代码的 comptime 助手要把这四个位置算进去（`AstGen.z_hidden_param_count`）。

### 5. 生命周期闭环

#### 5.1 @spawn(alloc, f, args[, init_args]) —— 立即执行

第 4 参是否存在由主模块 `ZContext` 是否声明有效 `init` 决定：有 `init` 必传，无 `init` 禁传。
1. Sema 检查：f 是 zfn 且返回 == Result；主模块的 `ZContext` 若声明 `init` / `on_finish`，其签名必须是
   `fn (*@This(), ...) void` / `fn (*@This(), *@Task()) void`（非泛型、无 `comptime` 形参），
   否则编译错。**零尺寸 ctx 不限制**（`less is more`：钩子只需一个指针，不需有数据可写）
2. `alloc(u8, alignForward(@sizeOf(@Task()), A) + frame_size(f))` ← **size 与对齐均占位，pass 回写**（`A` 的口径见上文）
3. 初始化 @Task() 头（canceling=false、state=.spawning、entry=callee 擦除地址、
   alloc_align=`A`、alloc_size=`alignForward(@sizeOf(@Task()), A) + frame_size(f)`）+ Frame.pc = 0
   （entry label 的逻辑地址，整数零，caller 直接写）
4. **构造 ctx 字段**（两分岔，由上下文声明决定）：
   - 无 `init` ⇒ 取上下文类型的**默认字段值**（等价 `Context{}`；某字段无默认值则编译错）✓
     —— 此时 `@spawn` **禁传第 4 参** ✓
   - 有 `init` ⇒ `call init(&task.ctx, 第4参...)`，第 4 参**必须**给出，是 `init` 的**位置实参元组**
     （在 spawn 处求值；零尾参也必须显式写 `.{}`，省略 ⇒ 编译错）✓。这是**自引用构造**
     （`prev = next = self`）唯一可行的通道：值必须先落在头上，hook 才拿得到它的地址 ✓。
     **头在 `@spawn` 返回前已构造完** ✓
4. **传递用户参数**（一次性，判据见 §3.1）：`frame` 参数 store 进 `frame.params` 槽；`stack` 参数
   打包进该 spawn 站点自持的栈上 `StackParams` tuple（普通栈 `.alloc`，不复用宿主的 zcall 槽），
   把 tuple 指针擦成 `?*const anyopaque` 作为第四实参；没有 `stack` 参数时第四实参是 typed null。
   无 `stack` 参数时发布空 tuple 元数据，运行期不建存储槽或 merge 块参数。
5. **立即 call root zfn 的 lowered zfn**（四参 `(task, root_frame, result, params)`，无 arg，不需要 .resuming）
6. lowered zfn 返回：
   - `.yielded` → state = .yielded（task 挂起，spawn 返回 *@Task()）
   - `.done` → 设 state tag = .done（payload 已由 callee 经 result 指针写入
     —— result 指针 = &task.state.done 的 payload 槽，@Task() 是 Sema 可合成的
     固定类型，零 frame 布局依赖）
     —— 终局标记（`canceling ? .canceled : .done`）**先于**任何 `on_finish` 钩子写入，
     见下方“终态通知顺序不变式”
7. 返回 `error{OutOfMemory}!*@Task()`

**终态通知顺序不变式（判据）**：终局一旦判定，**先提交终态 tag，再调用户钩子（`on_finish`），
钩子之后 pass 不再触碰该 task 的任何内存**。理由（与 §5.1 的 init 顺序同构：先内部、后外部）：
- **重入防护无需额外字段**：drive 的终态 gate 判的就是 `state ∈ {.done, .canceled}` ⇒ tag 写完即生效
  ⇒ 钩子运行期间该 task 已是终态，钩子内 `@resume`/`@cancel` 自然被 gate 挡为 no-op
  ⇒ **不需要**另加 `terminating` 标志（省一个头字段 + 一处 pass 写入）
- **异常一致**：若反过来（先调钩子后写 tag），钩子 panic 会让 task 永远停在 `.yielded`——
  外部看到“挂起中但钩子已开跑”的自相矛盾状态；先写 tag 则无论钩子如何收场，状态已提交
- **签名与可见性**：`on_finish(self: *@This(), task: *@Task()) void` —— 第二参**必需**（钩子是普通
  函数，`@task()` 在其中不可用 ⇒ 参数是其访问 task 的唯一途径）；钩子内经 `task` 直读终态与结果：
  `switch (task.state)` 即可区分 `.done`（带 `Result`）与 `.canceled`。**语义依据**：终局通知钩子
  理应能读到该 task 的最终产出，否则钩子意义大减。
- **两个钩子的形态**：`init(self: *@This(), ...)` 参数自定（可 0 个）；`on_finish` 第二参固定 task
  指针；**两者均返回 `void`**、**均允许在零尺寸 ctx 上声明**（`less is more`）、
  **均为普通函数**（禁 `@yield`/`@spawn`/`@resume`）、**panic = 进程终止**。
  Sema 严格校验：非泛型、无 `comptime` 形参、返回 `void`、形参类型精确匹配、**不得声明为 `zfn`**
  （钩子被 pass 直接调用，而 `zfn` 的机器签名会追加四个隐藏形参、返回 `DriveStatus`）。
- **命名分工（已裁决）**：`init` **不改名** —— 它承担**构造**语义（自引用构造的唯一通道），
  与 `on_xxx` 系列的**可选通知钩子**有根本区别；钩子家族统一 `on_` 前缀，构造钩子不入会。
- **覆盖**：**一切进入终态的路径都调用钩子** —— `@spawn` 首次驱动、`@resume`、`@cancel`，
  以及取消回卷（它对驱动者就是一个返回 `.done` 的常规结果，终局翻译为 `.canceled`）；
  `zcall` 子帧回卷**不产生** task 终态（终态只在 root lowered zfn 结束时发生）。此为**框架义务**，
  须有实现期自检覆盖（机制属实现细节）。
- **释放内存：允许，责任在驱动者**（已裁决）：钩子内（含经任何途径）释放内存后，**驱动者不得再读
  该 task** —— 含 `@spawn` 首次驱动即终态时那个返回值（`error{OutOfMemory}!*@Task()` 契约不变，该返回值在此情况下
  不可用，此为同一条规则而非特例）。框架侧无 UAF（钩子是最后一个动作）。
- **框架不得在钩子后访问 task（实现义务）**：钩子 call 之后不得有任何指向该 task 的字段访问，
  违反即**响亮拒降**。
    理由：采用 ctx 引用计数时，**任何一个 free 点都可能是 ref→0 的触发点**⇒ 钩子之后的任何
    访问都是 UAF，容不得半分。
- **释放内存：允许，责任在驱动者（已裁决）**：钩子内调用 `task.free(allocator)` **合法**——框架侧无 UAF
  （钩子是最后一个动作）；但**驱动者自行承担义务**：钩子释放后**不得再读该 task**。
  - 含 **`@spawn` 首次驱动即终态**的实例：钩子释放后，`@spawn` 表达式仍会返回该 task 指针
    （`error{OutOfMemory}!*@Task()` 契约不变）⇒ 该返回值在这种情况下不可用。此为**同一条规则**的实例，不另设特例。
  - **推荐模式：ctx 自建引用计数**（对译 C++ `z_Task::ref_count = 2`；Zig 无析构函数，
    `z_Ref` 无法直接移植，故框架不内建任何 refcount 字段）——用户声明 `refs: u32 = 2`
    （一份给**执行流**、一份给**创建者**）；`on_finish` 释放执行流那份（框架保证在终态调用它，
    而执行流恰在那一刻结束）；用户各自释放持有的一份；共享则各自 `fetchAdd`。
    **fire-and-forget 由用户态 `launch` 封装**（spawn 后立即减创建者那份 ⇒ 终态时自动归零，对位 `z_launch`；
    `tests/task-ctx-refcount.zig` 钉住持有式与 launch 式）。
    **前提**：采用该模式必须声明 `on_finish`（否则执行流那份无人释放，计数恒差 1）。
    限制（诚实记录）：① 框架不校验计数，“终态后再 `@resume`”仍属 UB（C++ `z_Ref` 同样保不住它）；
    ② 归零方需自持 `allocator`（用 arena 时把 arena 指针一并存进 ctx）

#### 5.2 zcall 展开（compositor 内；重驱语义＝§5.4.2 下潜的机械实现）
1. 子帧（children.c{k}）pc 重置 = 0（entry label 的逻辑地址；整数零，caller 直接写；
   **首入一次性**——恢复点标定位于其后，见下；每次重驱都重置则子无限重启，§5.4 整体不成立）
2. **传递用户参数**（首入一次性；见 §3.1；参数不可变——args 表达式求值一次；z_task 侧为每次重传
   （调用实参语义），纯表达式不可区分，有副作用者以一次为准，属有意改进）：`frame` 参数 store 进
   `children.c{k}.params` 槽；`stack` 参数打包进 caller entry-zone 的共享 `StackParams` 存储槽
   （所有 zcall 站点非空 tuple 的 `abiSize` 与 `abiAlignment` **分别取最大**；站点数不改变槽数）。
   setup 路径把 tuple 指针作为 `BlockParams` 物化的 merge `z_label(?*const anyopaque)` 的分支实参，
   resume 续体路径带 typed null；merge label 的块参数值直接作为 call 的第四实参，并计入
   `block-param-placement` 的 `direct`（无帧槽、无 `block-param-load`）。没有 `stack` 参数的站点不碰共享
   存储、不建 merge label，第四实参直接是 typed null；整个 zfn 没有非空 `stack` 站点时该入口区
   存储也不存在。
3. **恢复点标定（位于 call 之前、arg-store 之后）**＋call callee 的 lowered zfn（AIR 层恒四参
   `(task, frame, result, params)`；user args 只经 `frame.params` 与 `params` tuple 传递，单值参数除外
   （见 §3.1）；传 result_ptr = caller-result 委托的隐藏结果位置或 caller-side 结果槽，见下条）。每个站点只发**一条** `.call`：setup 路径把
   tuple 指针作为分支实参跳到 merge label；resume 续体路径带 `null` 分支实参到达同一 merge label，
   merge 的块参数直接交给 call，只发一次 call 与一次 DriveStatus 比较。因此 resume 的第四个实参
   恒为 `null`（`stack` 参数的读者全部在首驱第一个挂起点之前，tuple 无需跨挂起存活）：
   - callee `.yielded` → **caller 存自己 frame.pc = 该恢复点 label 的逻辑地址（`suspend_ordinal + 1`）→ return .yielded**（级联挂起）
   - callee `.done` → 读 result_ptr 指向处（callee 已 store）→ 作 zcall 表达式值 → 继续执行
   （注：「恢复点在 call 之前」指「参数就绪之后」，不是整个表达式之后——否则子永不推进，
   与 §5.4.2 矛盾。该位置与 z_task `zcall` 宏逐字同构，见下注。）
4. **用户责任条款（结果位置与取消路径）**：这个站点把 callee 的结果投递到**结果位置**
   （`callResultLocation` 解析出的地址），不是单一的“caller 的本地变量”。结果位置只有三种来源：

   | 结果位置的来源 | 谁写它 | 取消路径 |
   |---|---|---|
   | `.caller_result`（`return zcall f()` 且满足唯一 immediate `.ret`/`.ret_safe`、解析后 UserRet 精确相同、caller 有隐藏结果位置；callee 只终态写由 §6 第 4 条保证） | 这条链上首个执行自己终态 `ret` 投递的 lowered zfn，通常是 leaf | 写的是 caller 隐藏结果位置（root 是 `task.state.done` 载荷、嵌套是 caller 侧槽或上游隐藏位置），源码与 cleanup 不可寻址 |
   | `.stack`（其余非委托站点，读全在产生结果的同一 segment） | callee 终态写 caller-side 共享 entry-zone 槽；caller 的源 store/ret 在 guard 之后复制 | caller 的 guard 在源 store/ret 前切断，源目的地保持调用前最后一次写入 |
   | `.frame`（读者跨挂起） | callee 终态写 frame locals 槽；caller 的源 store/ret 在 guard 之后复制 | 同上，源目的地不变 |

   因此：源码可见的目的地永远只由 caller 的普通尾代码写；取消时它保持调用前最后一次写入，
   不依赖站点形状或 callee 是 leaf/compositor。`.caller_result` 只写隐藏位置；内层 compositor 的
   取消臂不执行自己的 `ret` 投递，那个隐藏/槽位置保留最后一次写入，但无人读取。
   子帧无合成析构：回卷即逐级 `return .done`，每级在站点取消 cleanup 中执行其 live 的 plain `defer` 与
   `errdefer`（错误退出 cleanup 集合，顺序同普通错误退出；`errdefer |err|` 绑定 `error.ZTaskCanceled`，
   见 §5.5）——**用户的 `defer` 与 `errdefer` 就是子帧析构机制**；
   **leaf 的 cancel 分支不得返回需析构的 result**。
   （注·与 z_task 对等性：`zcall` 宏 = [placement-new 子（标定后故首入一次）＋label＋重调＋
   子 done 显式析构＋`is_canceled → return`（≈§5.5 的「回卷」条 done-case 检查）]；差异仅两项语言层：
   (i) args 一次 vs 重传（上）；(ii) 析构由 defer/errdefer 代（Zig 无构造语义，释放点一致）。
   dispatch/label/cancel/children-union 逐字同构（union 旧案同构）。）

**大结果写法建议（性能指导，非语义规则）：** `zcall` 结果在 AIR 仍是值引用，lowering 经
caller 隐藏结果位置（仅 `.caller_result` 委托）或调用者侧结果槽（按读者跨挂起分 `.stack`／`.frame`）
由 callee 终态 store、caller 读者 load/复制；LLVM 的 sret 临时槽折叠只是普通函数后端在可证明安全时的优化，zfn 隐藏 `result`
参数没有 LLVM `sret`／`noalias` 语义、yielded drive 不写结果、取消 guard 位于源 store 之前，因此
不能依赖后端消除结果槽或目的地拷贝。通常 `UserRet` 是小标量，继续按值返回即可；超过约 32–64
字节（按目标 ABI 与实测为准，不是语言硬门槛）的聚合/error union 结果，推荐改写成显式 out 指针
参数，例如 `zfn f(out: *T, ...) void` 或只返回小 error 码/`E!void`：callee 直接写调用者提供的
目标存储，lowering 保持透明（普通指针参数；返回 `void` 时无 call-result 槽，返回 error 时只保留
小标量 error 结果；若 `out` 指向 caller 局部且跨挂起，现有地址逃逸/`PointerFlow` 规则会将该局部
提升进 frame）。取舍：out 写是 callee 的普通 store，不受 caller 站点 cancel guard 的“切断源 store”
保护，取消时可能已写或部分写，需要 callee 协作检查 `canceling`；调用者承担初始化、对齐、别名及
生命周期责任；`@spawn` 下 `out` 目标必须比 task 活得久，不能指向创建者的栈临时；小标量/小聚合
保留值返回，避免额外的指针参数槽与间接访问开销。

**站点的内联（现行形状判据：纯尾）**：上表的 `return zcall f()` 站点在满足 §1.1 的形状判据时，
**不发射 AIR `z_call`**，而是把 callee 的 body 就地内联进 caller、替换该站点。判据分两半：

- **形状（AstGen，源码级）**：① body 的挂起类 z 元素恰好一条源码 `zcall`——无 `@yield`、无 `zfor`
  （`zfor` 的条件发隐式站点，且这些站点不是最终 `ret` 的操作数）；② 该站点是 body 最终 `ret` 的
  **操作数本身**：站点与 `ret` 之间没有 coercion、`try`、块/容器或结果位置 store；identity 的 `@as`
  也在此列（即使 Sema 后来把它折成恒等，源码形状仍不满足）；③ **站点处**的 live plain defer 与
  live errdefer 均为空（按作用域链判，站点之前**已退出块**里的 defer 不算）；④ 站点之前的同步前缀
  不受限，可以含 `@spawn`／`@resume`／`@cancel`／`@task`（它们不是挂起类元素）。AstGen 在
  `fnDeclInner` 收尾时算出这组形状事实，并把“本站点是 inline 候选”写进站点的 `ZCall`／`ZFieldCall`
  payload 字段 `inline_candidate`；这里没有函数级 bit。检测仍需要整个 body，落点仍是站点。

  “操作数本身”是 **AstGen 指令区间**条件，不是 ZIR ref 相等：在**全局指令表**中，站点自己的实参前缀
  之后到最终 `ret` 指令之前，除 compiler-generated 指令（`dbg_*`、`restore_err_ret_index_*`、
  `validate_const` 等）外，不得出现任何 **caller-authored 指令**——为 caller 源码操作生成的
  store、load、call、算术、分支、容器、挂起点、defer/errdefer 都算。这个条件比“运行时确实有
  语言可见效果”更强、更保守：AstGen 不做效果分析或 DCE，不判断一段 caller 代码是否真会被执行；
  它只用结构位置保证站点的 call tail 里没有 caller-authored 指令。
  `const r = zcall f(); observed = r; return r;` 的最终 `ret` 虽然解析到同一个 `zcall` ref，
  中间仍有 caller-authored store，不满足本条；AstGen 必须检查这段指令区间，不能只比较 ref
  （实现：`AstGen.zTailIntervalIsBookkeeping`，两端都是全局指令表的位点，所以块内站点/`ret` 在退栈后
  仍指向同一条指令；站点自己的实参前缀在窗口之前，不进区间）。
  "指令"而不是"语句"是刻意的：`defer`/`errdefer` 语句本身不向任何指令表发射东西（它的 body 作为
  一个 range 进 `astgen.extra`），它的 body 指令才落在全局表里；所以站点之后声明的 defer 靠 body
  里的那条 store/call 被拒，而空 body 的 defer 可以接受——它没有可观察效果。
- **类型与可行性（Sema）**：Sema 在 `zirZCall`／`zirZFieldCall` 读出 `inline_candidate`，`analyzeCall`
  再检查 callee 是 comptime 已知的直接调用（含方法语法；receiver 是普通实参）、不是 `noinline`、不是
  变参、callee 的 UserRet 不含推断错误集（包括显式拼写指向另一个函数的推断集），且 caller 自身没有
  活跃的推断错误集（`fn_ret_ty_ies == null`）。这些条件合成 `z_inline_possible`；最后 callee 的 UserRet
  与 caller 的返回类型 `.eql` 才得到 `z_inline`。最终决定是每次分析的局部结果，泛型实例可以不同；
  ZIR 是共享的，Sema 不回写 payload。

内联后的 body 是“caller 的同步前缀 + callee 的 body 原样”：callee 的 `ret` 变成内联块的值，caller
的 `ret` 把同一值写到同一结果位置。**挂起类 z 元素的种类与数量 = callee 的**（caller 贡献 0，站点被
替换），所以 caller 的类变成 callee 的类；callee 自己的 lowered body 与帧定义不变，有消费者
（`@spawn` 目标或别的未内联站点）时照旧发布。判据保证：**若这个站点不内联**，它本来就在
`collectCallTails` 的 `cancel_guard_elided` 里（continuation 是纯 return、无 cleanup child）。
因此内联删掉站点 guard 与不内联时 pass 省掉该 guard 可观察等价：callee body 内部的站点、guard 与
cleanup 原样保留；被删的是 caller 在站点上的 guard/cleanup 宿主，切断的目标从“callee 的 `ret` +
caller 的尾巴”变成“内联体的 `ret` + 内联体的尾巴”。body 内部的切断点、顺序与 cleanup 集合不变，
只是出口从 callee 的 `ret` 变成内联体的 `ret`。这也是判据要求站点之后无 caller-authored 指令/结果读/cleanup，
而不是只要求 callee 可内联的原因：站点 guard 的唯一职责就是 cancel 时切断站点后的 caller 代码并
运行 cleanup；continuation 不是纯 return 时，删掉站点 guard 会让它在 canceling 下继续执行。

**链式**：`F -> C -> D` 中 C 自己也是纯尾体时，内联后的 body 继续按同一判据内联到 D；判定按分析根独立
进行，结论只由源码形状与类型同一性决定，不依赖优化档、缓存状态或分析顺序。callee 形状不限（leaf、
compositor，站点数不限），因为站点是被替换而不是与 callee 并存。

#### 5.3 leaf 的 @yield 展开
1. 存自己 frame.pc = 该恢复点 label 的逻辑地址（`suspend_ordinal + 1`；地址按 `plan.label_tables.suspend_points` 的顺序编）
2. return .yielded（挂起，级联上浮到最近的 caller → … → resume/spawn 点）
3. 恢复点（label）处醒来：**读 task.state.resuming 作 @yield 表达式值**（**不切 tag**：`.resuming` 存留整个 drive，见 §6.5）→ 继续执行
4. **挂起不执行 defer**：yield 不是作用域退出；本次挂起不跑当前作用域的
   `defer`，也不跑 `errdefer`。`defer` 与 `errdefer` 都留到该作用域正常/错误退出，
   或之后某个 zcall 站点的取消 cleanup；其中 `errdefer` 在 error 返回路径与取消
   cleanup（合成 error 退出）上执行。cancel 落在 yield 上只是置 `canceling` + resume
   （协作式），yield 点不跑 cleanup；body 继续执行，defer/errdefer 在之后退出其作用域时跑，
   或在某个 zcall guard 的 cleanup 里跑。

#### 5.4 @resume(t, arg)
1. store arg → task.state = .resuming(arg)
2. 经 `t.entry` 间接 call root zfn 的 lowered zfn（§3）→ 入口 dispatch（root frame = task + `alignForward(@sizeOf(@Task()), t.alloc_align)`，
   root frame.pc）→ 从恢复点继续
   - 沿 zcall 链**递归下潜**（root→一层→二层→…→leaf，每级 lowered zfn 自己 dispatch 自己的 frame.pc）
   - 最终到上次 @yield 的 leaf 恢复点 → @yield 醒来消费 arg（tag 保持 `.resuming`）→ 继续
   - leaf 再 @yield → .yielded 上浮；或 return .done → 逐级上浮
3. lowered zfn 最终返回：
   - `.yielded` → state = .yielded（再次挂起）
   - `.done` → 设 state tag = .done（payload 已由 root callee 经 result 指针
     = &task.state.done payload 槽直写，零 frame 布局依赖）

#### 5.5 @cancel(t, arg)

**安全与幂等前提**：`t` 必须指向一个仍存活的 task，且不能是当前正在执行的 task 自己：自取消时目标处于 `.spawning`／`.resuming` 瞬时态，`@cancel` 展开开头的 drive guard 直接 trap，不会进入另一次 drive（安全档 panic，优化档 UB）。
同一线程上未同步地并发驱动同一 task 也不成立：只有 `.yielded` 是 driver-visible 状态，`.spawning`／
`.resuming` 是瞬时态，drive guard 会把它们当作 misuse。满足前提后，`@cancel` 是一次性的取消 latch：
`canceling` 已置位（包括该 task 已在取消路径上）或 task 已终态时都是 no-op，不二次 drive、不重判终态；
只有第一次对挂起任务的调用 drive 一次，从 `@yield` 点唤醒。

1. `t.canceling = true`（若已 true → 幂等直接返回）
2. 同 @resume 路径（store .resuming + 经 entry 调 lowered zfn 下潜；帧地址同样由 `t.alloc_align` 派生）
3. **取消是协作式，leaf 两种感知方式**：
   - **`@task() -> *@Task()`**（内置 fn，拿当前 task 指针）→ 检查 `task.canceling` 状态
   - **resume_arg 携带取消信号**（用户框架约定：cancel 时传的 arg 就是强取消信号）——
     推荐：leaf 代码只需 `switch (@yield()) { .fd_readable => ..., .timeout => ..., .cancel => ... }`，
     无需单独 `if (@task().canceling)` 检查（代码更干净）。
     注：该 arg 无编译器级标记——与普通 @resume 的 arg 同类型同通道，值本身不可区分
     cancel 驱动；唯一依据是 `task.canceling`（`.cancel` 变体是框架层约定，编译器不强制）
4. 回卷：zcall 的 .done case 必须**切断可观察尾巴**（站点有 live plain defer 或 errdefer 时先执行
   错误退出 cleanup 集合：内层先、同层逆声明序；`errdefer |err|` 的 `err` 绑定为合成错误常量
   `error.ZTaskCanceled`，类型是单元素错误集 `error{ZTaskCanceled}`，不并入函数返回错误集、不传播错误值）→
   逐级 return .done。检查是实现手段，不是契约本身：当 done 路只剩纯 return（cleanup body 无运行期
   指令、结果经 caller-result 委托直写隐藏结果位置而本帧不读它，或站点结果零宽而返回不产生 store、
   且 `.ret_load` 仅限 caller ret location 为 `.none`）时，省略 canceling 检查与
   执行检查后的路可观察等价，终态翻译仍由 drive tail 完成（canceling 置位时的 `.done` → `.canceled`）。
   其余站点（包括所有源 store/ret/br 复制结果的站点）不得省略。
   切断点的精确范围（只切 done 路、`@yield` 上无 guard、cleanup 是唯一执行的 caller 代码）见本节之后的“取消切断边界”小节，
   那里也是“被切断的尾巴”这个词的定义。
   **且不再发散到被切断的尾巴** ⇒ **compositor 自己的 `ret` 投递**在取消臂上不执行（§6.4：根本没有
   frame.result 字段，结果位置由发起者提供）；callee 若已在正常 return 路径上把自己的结果写进
   caller-side 槽或隐藏结果位置，那个值同样是 dead（见 §5.5 的「取消路径上的结果位置语义」条），
   资源的责任在 callee（见 §5.5 的「资源所有权陷阱」条）。
5. 终局 → state = .canceled（与 .done 互斥）
6. **取消路径上的结果位置语义（统一口径：root 与嵌套 callee 一致）**：
   - 结果位置只有三种来源：`.caller_result`（caller 隐藏结果位置）、`.stack`/`.frame`（caller-side
     槽）。callee 从不直接写源码可见目的地；源 store/ret/br 复制只在 caller 尾代码中执行，取消切断
     它。因此 cleanup 看到的源目的地（局部、参数指向、全局、threadlocal）总是调用前最后一次写入。
   - **正常 return 的 callee**：它的 `return` 确实写入发起者提供的隐藏结果位置或 caller-side 槽
     （root/spawn 是 `&task.state.done` payload，`zcall` 是隐藏结果位置或栈/frame 槽，地址由
     `callResultLocation` 解析；跨挂起保存的地址/指针按普通 spill value 保存，不做重发或重定位）；但回卷**不读取、
     不消费、也不对它跑任何 defer** —— caller 在调用点 done 路上即被切断，该槽成为“写了没人看”的值，
     root 情形再由终局 tag `.canceled` 使其不可达（`.canceled` 与 `.done` 互斥）。
   - ⇒ **root lowered zfn 与嵌套 callee 的语义模型完全一致**：结果被丢弃是**设计如此**，而协作是全部前提。
   - **被切断站点的 cleanup body 读到的值**：它读的是源码变量/目的地，不是 callee 结果槽；这个值
     永远保持调用前最后一次写入，不随 callee 是 leaf/compositor 或结果放置形式改变。frame 不被
     “切断”，字节也没有被改写成 undef：`var x: T = undefined` 读到的是用户自己声明的东西，与本 lowering 无关。
   - **含 `E!T` 的错误变体** ✓：错误同样只是**结果槽里的一个普通 tag** ✓（`DriveStatus` 只有 `.yielded`/`.done` ⇒
     错误根本不走那条通道 ✓ ⇒ “done 路的强制检查”对成功与错误一视同仁 ✓）⇒ 取消路径下**错误同样不会传播** ✓
     （`try`/`catch` 属 **caller 自己的代码** ⇒ 与尾巴一起被切断 ✗）；但错误是**纯标量 tag** ✓ ⇒
     放弃它**不涉及资源** ✓ —— 与 §5.5 的「资源所有权陷阱」条“拥有资源的成功值”性质不同 ✓。
7. **资源所有权陷阱（用户可见，必须强调 ✓）**：若被丢弃的结果**拥有资源**（fd / 已分配内存 / 句柄 …），
   该句柄即不可达 ⇒ 由 **callee 自己负责** ✓（属协作式取消的范畴 ✓）：正确做法是在 return 前查
   `canceling`（据此决定**返回什么值** ✓），或用一个**按取消/所有权条件化**的释放 ✓。defer 链在**正常返回路**上照常执行 ✓；
   取消回卷只切断 **caller** 的尾巴 ✗，不影响 callee 自己的返回路 ✓。⇒ **“返回什么值”本身就是
   协作式的** ✓：契约是“取消驱动的结果会被丢弃”，callee 必须知道这一点 ✓。
   - **errdefer 属于取消 cleanup 集合**：取消在当前帧的资源拓扑上与错误退出同构——后续转移/交付
     代码被切断，资源仍归本帧。所以站点处 live 的 plain `defer` 与 `errdefer` 都进入 cancel cleanup，
     顺序与普通错误退出一致（内层先、同层逆声明序）；`errdefer` 不再被排除。Zig 只有 `defer`
     与 `errdefer` 两种延后执行形式（后者可带 `|err|` 捕获），取消 cleanup 复用这两者，不引入
     第三种清理原语；其成员与顺序直接复用上游 `genDefers` 的 scope 链遍历，没有 cleanup 专用排序。
   - **`|err|` 捕获是合成错误常量**：cancel cleanup 是一个独立的合成错误退出站点，`errdefer |err|`
     在该展开里的 `err` 是编译期常量 `error.ZTaskCanceled`，类型为单元素错误集
     `error{ZTaskCanceled}`（与源码 `return error.Foo` 站点的按站点单元素绑定同构）。
     `@TypeOf(err) == error{ZTaskCanceled}`、`@errorName(err) == "ZTaskCanceled"`；
     `err == error.X` 对任意错误名合法，并在 cleanup 展开里折成 true/false；`switch (err)`
     按该单元素集合严格检查（case 必须在集合内，无 `else` 时必须覆盖集合；跨站点兼容可 widen 到
     `anyerror` 并带 `else`，或改用 `==`）。`@errorCast` 不能逃逸到不含 `ZTaskCanceled` 的集合。
   - **不污染类型系统**：`error.ZTaskCanceled` 只存在于 cleanup side-block 的 AIR 常量；`ZTaskCanceled`
     绝不进入任何 zfn 的 UserRet、`fn_ret_ty` 或推断/声明错误集，取消也不沿 zcall 链传播错误值。
     普通错误退出站点的 `errdefer |err|` 仍绑定该站点自己的真实错误值，永远看不到 `ZTaskCanceled`。
   - **leaf 仍按协作式处理**：leaf 没有 zcall guard，取消只表现为 `canceling` 置位 + resume；leaf 应
     主动通过 `@task().canceling` 或 `ResumeArg`（如 tagged union 的 `.task_cancel`）感知取消，
     按业务契约等待底层操作/回调真正完成后正常返回一个合法哨兵 `Result`（结果被 caller guard
     丢弃），其 plain `defer` 照常运行，自己的 `errdefer` 只在真实错误返回路径上执行。leaf 不应
     为触发 errdefer 而返回 `error.ZTaskCanceled`——那会向 leaf 的 UserRet/错误集注入一个取消时
     不存在、caller 永远无法观察的静态错误并污染错误检查；leaf 的取消清理用 plain `defer` 或
     显式协作代码。
   - **行为变化提示**：已有 `errdefer` 现在会在取消时执行，其副作用可能由取消触发；需要区分取消与
     真实错误时用 `errdefer |err|` 捕获并比较 `err == error.ZTaskCanceled`。此前因无错误出口而从未
     分析的 `errdefer` body，在 live 于 zcall 站点时会因 cleanup 展开而接受类型检查。
   - **caller 的 post-call defer 不兜底**：`const res = zcall f(); defer res.free();` 的 defer
     在站点**之后**注册，不在站点 cleanup 的 live set（cleanup 取站点处 scope 链的快照）；
     站点 cancel 时 guard 直接切断站点之后的 tail，defer 从未注册，`res` 也从未绑定。要保护调用**之前**就存在的
     资源，defer/errdefer 必须写在调用之前；调用**返回的**资源，取消路径由 callee 负责。
     所有权转移式 `errdefer`（成功时转移、失败/取消时释放）可直接写在调用之前。

#### 取消切断边界（`zcall` 站点级，属 §5.5）

cancel 的“切断”是一个**站点级**的契约，不是一个“函数级回卷”。它的全部内容就是下面四条；
任何一条被读宽，都会得到与实现不同的语义。

1. **切断点是 zcall 站点的 done 路**，只有这里。`@yield` 上**没有** guard，也就谈不上被切断：
   cancel 遇到 yield 只是置 `canceling` 并 resume，body 从续点继续执行，
   之后的 defer 在正常退出其作用域时跑。所以“yield 被 cancel 强制打断”是不成立的说法 ——
   yield 是**交出控制权**，不是一次可被取消的等待。
2. **被切掉的是站点之后**到本函数出口之间的 caller 代码**与**它后面那些 zcall 站点；不是
   “帧作废”。已写入的字节不动，frame 完好，callee 的返回路不受影响（§5.5 的「资源所有权陷阱」条）。
3. **切断时唯一执行的 caller 代码是该站点的 cleanup body**（站点作用域链上 live 的 plain `defer` 与
   `errdefer`，按错误退出序执行；`errdefer` 是合成错误退出，`|err|` 绑定见 §5.5 的「资源所有权陷阱」条）。
   **“live set”的边界就是 `defer`/`errdefer` 语句在 zcall 站点的哪一侧**：写在调用**之前**的
   plain `defer`/`errdefer` 已经在作用域链上，进 live set，cancel 时执行；写在调用**之后**的那个“站位”还没走到，
   它从未注册，不执行。两个方向都已钉：`tests/cancel-defer-unwind.zig`（`d1` 在调用前 ⇒ 跑、
   `d2` 在调用后 ⇒ 不跑）、`tests/cancel-cleanup-errdefer.zig`（取消 cleanup 的 errdefer 绑定、
   所有权转移、嵌套序与 `zfor` 头条目）、`tests/cancel-cleanup-reads-result-location.zig`（在调用前注册的
   cleanup 读到的局部变量仍保持调用前的 7）。实现上 guard 的 cancel 分支直接跳 cleanup body 的 label，
   cleanup 的 join 是 `done_label`：跑完 cleanup 就逐级退，**不会回到站点**继续执行任何剩余成员。
   没有 cleanup body 时 guard 的 cancel 分支直接进 `done_label`。
4. **源码可见目的地保持调用前最后一次写入，不是 undefined、不是 UB**。callee 只写 caller-side
   结果槽或 caller 隐藏结果位置，源 store/ret 复制是 caller 尾代码，guard 在它之前切断。所以
   cleanup body 读局部/参数/全局/threadlocal 看到的就是调用前那次写入；caller-result 委托的隐藏
   结果位置源码不可寻址，不参与这个观察面。

**一处容易读偏的地方**：cleanup 读到的源目的地不是“callee 写了什么”，而是**调用前最后一次
写入**；结果槽/隐藏结果位置的内容与它无关。把两者当作同一件事的 cleanup 代码会随结果放置
形式误读。

**内联后的站点**：内联把 callee 的 body 放到 caller 的站点位置；callee body 内部仍然存在的站点
（来自 callee 的 compositor）带着自己的 guard/cleanup 原样保留，按本节第 1–4 条各自切断。被删掉的
是 **caller 在这个站点上的 guard/cleanup 宿主**；§5.2 的纯尾判据保证：若该站点不内联，pass 会将它
放进 `cancel_guard_elided`，所以删掉站点与省掉这条 guard 可观察等价。切断的目标从“callee 的 `ret` +
caller 的尾巴”变成“内联体的 `ret` + 内联体的尾巴”。

#### 5.6 state 流转总图
```
@spawn → .spawning ──(遇 @yield)──→ .yielded
  ↑                                  │
  │           @resume(arg)           ↓
  └────── .resuming(arg) ──(下潜)── @yield 醒来: 消费 arg（tag 不变）
                                          │
                                   继续执行 → 再 @yield → .yielded ...
                                          │
                                   return → .done（正常路径：result 指针已直写 payload）
                                   cancel 终局 → .canceled（payload 不读；leaf 可能已写入 dead value）
```

### 6. 关键不变量
1. **yield/resume 严格配对**：多少次 @yield 就多少次 @resume；多 resume = UB（unreachable）
2. **参数不可变**：params 槽首入 store 后永不重写（不占槽的单值参数没有 store，其引用是该类型的唯一值）；重入只 dispatch 不重 store。求值点因此只有一个，线程取样随它固定（见第 9 条）
3. **帧内联**：zcall 子帧嵌 caller 帧（children union），全程零动态分配（除 @spawn 顶层一次）
4. **结果传递**：无 frame.result 字段——结果位置由发起者提供（spawn/resume 传 &task.state.done payload；
   `zcall` 站点传 caller 隐藏结果位置（仅 caller-result 委托）、共享 `.stack` 槽或 `.frame` 槽），
   callee 最终 return 时写入该位置；无 result 传 null。callee 从不直接写源码可见目的地；`.caller_result`
   委托要求唯一 immediate `.ret`/`.ret_safe`、两侧解析后 UserRet 精确相同且 caller 有运行期结果位置；
   其余运行期位站点由 callee 终态写 caller-side 槽（读者同段 `.stack`，跨挂起 `.frame`），caller 的源
   store/ret/br 在 guard 之后复制。取消臂上的内层 compositor 不执行这条投递（位置保留最后一次写入）；
   leaf 在 canceling 下正常 return 写的值也不可观察（§5.5 的「取消路径上的结果位置语义」条）。
   **result 写入的终态契约由每个 zfn 自己保证**：`ret_ptr`（return 的 pointer RL 占位）的派生/访问/逃逸
   按与 `.alloc` 共用 `PointerFlow` 的指针派生闭包判定——无跨挂起访问、无逃逸且所有访问都在 terminal 段时，
   `ret_ptr` uses 直接重定向到 caller 隐藏 `result` 位置（无槽、无 copy）；只要存在跨挂起访问或指针逃逸，
   就在本 zfn 的 `frame.locals` 开一个 `UserRet` 结果位置槽，所有 `ret_ptr` 派生指针指向它，终态返回时
   复制到隐藏 `result` 位置（`.ret`/`.ret_safe` 仍直接终态写 `result`）。因此 hidden `result` 指针对所有
   zfn（root、嵌套 zcall、spawn/resume/cancel）只在终态写一次：root 的 `state.done` payload 不会被挂起前
   部分字段写触碰，也不会被后续 `.resuming` 实参覆盖；spawn/resume/cancel/zcall 共用同一套结果交付规则。
   `.stack` 是每次 drive 重新发放的共享 entry-zone alloca，`.frame` 是持久帧槽。非 generic 地址空间的地址
   没有可投递的形状：结果指针的 ABI 是 generic 地址空间的 `*anyopaque`，投递只做 bitcast，不做地址空间转换。
5. **state 观测性**：驱动侧可见 .yielded/.done/.canceled；.spawning/.resuming 是同步执行中的**瞬态**，
   且都**存留整个 drive**：前者无 payload（首驱，无需接续上下文），后者 = 本次接续上下文（由 resume/cancel
   的 arg 写入，drive 内始终有效）；drive 结束后由**调用点**改写为 .yielded/.canceled/.done
6. **取消协作式**：canceling 是请求标志，zfn 侧自行清理；终态 .canceled 与 .done 互斥；
   **“返回什么值”同样协作式** ✓：取消回卷下 callee 写入的结果位置不被读取/消费/defer；
   站点取消 cleanup 含 live plain `defer` 与 `errdefer`（错误退出 cleanup 集合），`errdefer |err|` 在
   cleanup 展开绑定合成常量 `error.ZTaskCanceled`（单元素错误集 `error{ZTaskCanceled}`），不进入任何
   UserRet/返回错误集；取消不传播错误值，leaf 的 errdefer 只随真实错误返回执行（见 §5.5 的「取消路径上的结果位置语义」条与
   §5.5 的「资源所有权陷阱」条）
7. **地址稳定性**（§4）：提升变量地址跨 suspend 稳定；栈地址跨 suspend 非法，由提升集全覆盖保证合法程序中不出现。
   按地址派生闭包判定：同 segment 派生访问可留栈；跨挂起访问、跨 segment 派生观察和任何逃逸进帧；
   行走未枚举的引用在放置前被拒绝（`emit-verify-missed-ref`／`operand-walk`），不进帧；
   `tests/frame-addr-taken-cross-suspend.zig` 钉住四种跨挂起形状。
8. **drive 实参的存活边界**（用户裁定 2026-11-04）✓：`&local` 交给 `@spawn`/`@resume`/`@cancel` 之后，
   指针只在**那一次 drive** 内有效 —— drive 的同步执行不会穿过 caller 指令流上的挂起点（segment 边界），
   所以“当前 segment 有效”的地址在整次调用内有效、之后不再有效。目标 task 在**后续 segment** 里再访问该地址
   = use-after-free（UB，与原生逃逸同类 ✓）：编译器不诊断，也不为它延长存储寿命。两条边界：
   ① 放置与契约对齐 —— drive 实参按本次 drive 的 segment/可达性判据决定是否留栈；跨 segment 访问仍是 UB，编译器不承诺；
   ② `zcall` 不在此列：caller 在 `zcall` 上挂起、子帧内联在 caller 帧里、只由该调用点的续点推进，
   所以给 zcall 子帧的地址必须进帧，也确实进帧（`tests/addr-local.zig`）。
9. **执行上下文与线程迁移**（用户裁定 2026-11-15；2026-12-18 修订）✓：一次 drive 是**同步**的——
   它在驱动方的线程上、用驱动方的原生栈，把 task 从当前挂起点推进到下一个挂起点或终态。运行期不创建
   线程、不取锁，也不提供任何顺序保证；**并发 drive 同一个 task 是 UB**。同一个 task 的不同 drive
   **可以**在不同线程上执行：两次 drive 之间把 task 交给另一条线程是合法用法，编译器与运行期都不检测、
   不诊断。

   **zfn body 等价于显式的结构体状态 + 普通函数**：挂起点等价于保存状态并 return，resume 等价于
   按保存的状态重新进入函数继续执行；`frame` 就是这份显式状态。线程上下文只在承载它的那次 drive 的
   线程上、在表达式求值的那一点取样；任何在挂起前求值或保存的值——包括 thread id、`&tls_var` 指针、
   `runtime_nav_ptr` 及其派生链——一旦跨越挂起，就是**普通的 spill value**：lowering 在定义点把它保存
   到 `frame.locals`（或按普通值规则放置），恢复后读回的是同一份保存值，仍指保存时那条线程的实例；
   lowering **不做**任何重定位、修补或在后续 drive 上的 replay。需要获取当前 drive 的线程上下文时，
   用户应在操作点显式调用线程 API 或实时访问 TLS 变量（位于续点之后、由当前 drive 线程执行的 TLS
   访问会派生当前线程的实例），而不是保存其 id 或指针后期望重新绑定。实参的求值点：`zcall` 是首次
   到达该调用点的那次 drive（setup 段所在 drive）；`@spawn` 是 spawn 点（spawner 的线程，它此后可以
   不 drive 这个 task）；`@resume`／`@cancel` 是发起那次 drive 的线程。前端把从未取址的 `const` 绑定
   折进使用点也不改变上述规则：折进后的 AIR 指令仍在它的发射位置求值，若跨越挂起就按普通 spill value
   保存与读回，不存在按使用点重新派生的例外。

   ⇒ zfn 可以自由使用 `threadlocal`，lowering 不拒绝任何 `threadlocal` 形状。线程迁移与跨线程保存指针
   由用户代码负责；运行期不提供诊断。TLS 实例的寿命仍属于宿主线程：线程结束（join）之后，任何 drive
   使用保存的指针再访问该实例都是 UB，与原生跨线程使用已释放地址同类。
   现有跨线程钉子（`tests/zcall-store-delivery-threadlocal-{target,cross-thread,field}.zig`、
   `tests/zcall-threadlocal-folded-const.zig`、`tests/zcall-threadlocal-frozen-arg.zig`、
   `tests/spawn-threadlocal-frozen-arg.zig`）按此口径覆盖保存值语义，挂起后实时访问 TLS 的场景另行钉住。

### 7. 工程纪律

> 与 `docs/conventions.md` §7 同源，语义侧重申分工边界。

**分工**：`Sema` 只发类型正确的 `AIR` z 指令（`z_spawn`/`z_resume`/`z_cancel`/`z_yield`/`z_call`/`z_task` + 入口派发由 `z_lowering.zig` 用 `z_switch_br` 合成；跳转拼写 = `z_label`/`z_br`/`z_cond_br`/`z_switch_br`；pc 寻址只用稠密 `switch`，dispatch 与非 `-ffuzz` 构建的 LLVM 层不产生 `blockaddress`/`indirectbr`，`-ffuzz` 覆盖点例外见 §4），`frame` 布局/`spill`/`dispatch`/`driver` 全在 lowering pass（`src/z_lowering.zig` + `src/z_lowering/`）闭环；`Sema` 不展开控制流、不定帧版式。

**命名/注释**：`z` 标记放在被限定的名词前（如 `getZContract`、`TaskAbi.publishedType`），关键字为 `zfn`/`zcall`/`zfor`，tag 保持 `z_*`；每处新增首行 `// z-dialect：` 段注（职责/时序/守卫原因）。`grep -rn "z-dialect\\|z_\\|isZFn" src/ lib/std` 即 `port` 补丁；lowering pass 只增不扩 `Sema`。

---

## 2. 恢复点与值级数据流

suspend 点落在指令边界；lowering 保持 body 结构，在挂起点就地切分：head 尾写 `pc` 并返回，后半成为带 label 的恢复块。恢复块可嵌在任意 `if`／循环／`try` 内；同一 consumer 含多个 suspend 时迭代切分并保持求值序。动态入口只有稠密 pc 派发（`z_switch_br` → LLVM `switch(pc)`）与 `z_label`／`z_br`／`z_cond_br`／`z_switch_br`，不新增跳转原语；dispatch 不使用 `blockaddress`／`indirectbr`（`-ffuzz` 覆盖点 pc 表的例外见 §4）。

### 2.1 值级 spill 判据

记 `S` 为 suspend 点、`R` 为其恢复块（split 后 `R` 仅经 `S` 可达；这里的 `R` 只是恢复块记号，返回类型一律写 `UserRet`）。对每条静态 use 边 `D → U`：

- `U` 不从 `R` 可达 ⇒ 不改写（`S` 前执行，原值仍有效）。
- `D` 支配 `S` ⇒ `store` 紧跟 `D`，`U` 改 `load`（`x=1; while(c){use(x); @yield;}` 若不在 `D` 后存槽，首遍读的是未初始化槽）。
- 否则在 `R` 根子图里 `D` 支配 `U` ⇒ 不改写（环回会重算新值）；否则在 `S` 处 `store`、`U` 改 `load`（`if(d){D} S; U` 的 `d=false` 路径读旧值本来就是 UB）。

方向纪律：多存／多载只是废操作，漏存或误改写是静默错。`R` 头物化（`.resuming` payload load、结果槽 load）按 `R` 内 def 走同一规则。纯 AIR 值走本节，有家变量走 §4；两者在帧里共用 `locals` 组，区别只在产出槽的判决。

---

## 3. 任务入口

`@Task()` 的 `entry` 是保留字段（逻辑索引 1），类型 `*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus`，`DriveStatus` 共享同一类型、无 optional（spawn 必写）。`@spawn` 把 lowered zfn 的擦除地址写入；pass 侧 `@resume`／`@cancel` 经 load 后间接调用来下潜。用户禁写；读取只用于观察——直接 `t.entry(...)` 绕过 drive 状态机、resume 协议与取消门卫，属 UB。spawn 前 task 不存在，没有“未初始化 entry”的窗口。

---

## 4. 局部地址提升

有家局部的地址跨挂起即悬空，判据看**地址出处**而不是类型：任一从局部派生的存储访问或地址观察与存储建立锚点不在同一 segment，或地址逃逸到分析跟不上的持有者，该局部就在首驱之前搬进帧（`locals` 组），`alloc` 本体改写为帧槽指针，所有使用路由到该槽。栈局部只在“地址不跨挂起”时可证；行走未枚举的引用由放置前的检查拒绝，不静默进帧。

- **出生即帧内**，不是先栈后搬：中途搬地址会改变它。
- **向多提倾斜**：帧稍大是正确代价，漏提是悬空静默错码；纯 AIR 值不走本条，走 §2。
- 槽的类型给出自然对齐；声明对齐更高、或 child 槽需容纳更严子帧对齐时，槽携带逐字段声明对齐（`TupleTypeInit.field_aligns`，取声明值与自然对齐的较大者），访问指针仍是自然指针。
- 用户把提升变量的地址逃逸到全局、task 结束后继续使用，是原生 UB；`intToPtr` 伪造地址同理。

---

## 5. 出厂判据

出厂条件：零拒绝（仅 §5.2 清单例外）＋ Debug／ReleaseFast／ReleaseSmall 三档行为一致。窄拒绝清单与验收口径以本节为准；当前水线见 `docs/open-issues.md`。

### 5.2 窄拒绝清单

defer/errdefer 体内 suspend（挂起会劫持退出路径）、comptime 内原语、递归。除本清单与下列保留字段写禁外，合法形状一律不得拒。
把普通 `fn` 改成 `zfn`、加 `@yield` 或 `zcall` 后必须能编译且运行正确（最小惊讶原则）；实现里“只准入标量／只支持某形状”的窄门是待拆的未完成项，不是设计边界。
每条拒法必须给出带定位的 clean error，并由探针钉死，零静默错。
（用户裁定，2026-09-20）**任务头保留字段的写**：`@Task()` 的 `entry` / `alloc_align` / `alloc_size` /
`state`（含 `state.done = x` 这类穿透）/ `canceling` 在用户代码里**禁写**，**读**全部合法；
`ctx` 是唯一可写字段。这五个分别是 drive 层的调用目标、分配对齐（释放需逐位相同；帧偏移由它派生）、
释放长度、驱动协议状态与取消位
——用户写会破坏驱动或内存安全，而后两者由 pass 在 lowering 期量得，用户不可能给出正确值。
守卫覆盖前端能看见的直接 store 形态（含整头 `t.* = v`）——它只看 `storePtr2` 的指针链，**不要求密不透风**：地址经**函数参数**离开跟踪链（callee 在其指针参数上写）与绕过 store 路径的写（如 `@memset`）**不在覆盖范围**，文档如实声明边界、不假装字段安全（防呆为主，不追求形式化证明）；而 `const p = &t.canceling; p.* = true` 这类**常量别名仍被拦**（Sema 仍解析到同一条字段指针指令；2026-09-30 实测）。
"合法程序零拒绝"是验收线（按此条，写保留字段的程序即不在"合法"一侧）。

### 5.6 liveness 与 deliveness（2026-09-30，用户确认）

**为什么 deliveness**：LLVM 后端自带 DCE/GVN；`Air.Liveness` 只服务两件事——跳过“结果未被使用”的纯指令（`fgIsUnused`）与 load 消冗余/重算（`canElideLoad`），都是 IR 卫生，不是正确性硬需求（无 liveness 时 `canElideLoad` 保守 `return false`）。故 pass 生成的 body 采用 **deliveness**：全量发射，交给 LLVM 清理。

**边界**：`wantsLiveness` 的 `.stage2_llvm` 分支仅在 body **无 z tag** 时开 liveness（`!air.hasZTag()`，2026-09-30 落地）。lowered zfn 必带 `z_label`/`z_br`/`z_cond_br`/`z_switch_br`，而 `Air.Liveness` 建模的是**结构化 CFG**（`br.block_inst` + `block_scopes` + 嵌套 body）；flat emitter 产的是**扁平 label CFG**（跳 `z_label(id)`，无对应 block/scope）= 这是“不实现按 label 的数据流分析”的有意取舍，不是缺陷。普通函数、以及经 pass 展开但无 z tag 的普通函数，都走上游 liveness；分析已失败而残留 z 指令的 body 也跳过。`Air/Liveness.zig` 对全部 z tag 标 `unreachable` 是**故意的 fail-loud**（z 指令类只在“已失败”编译残留；label 类才是表示鸿沟）。

**平坦控制是 pass 边界**：`Air.Legalize` 在 codegen 阶段、pass 之后运行，它的 `expand_*` feature 会把一条指令改写成嵌套 source body（LLVM 后端只开 `int_from_float_safe` 两条；别的后端开别的 `expand_*` 时同一规则适用），所以 codegen 收到的 AIR 可以带 source container。`EmittedBody.assertZFnFlatControl` 只对 pass 输出成立。平坦主 body 满足显式终结符契约：每个 block 以 terminator 结束，非末尾 terminator 后紧跟下一 block 的 `z_label`，label 前必是 terminator；`airZLabel` 只切换已终止块的 cursor，未终止即契约破裂。codegen 侧的续行规则以 `isFlatMainBody(body)`（`is_zfn` 加该函数 `Air.getMainBody()` 的 body 身份）为界，普通函数与 legalize 造的嵌套 body 走上游 return。legalize 的 `cond_br` 由 `CondBr.finish` 放在子 body 末尾，所以当前形状不触发续行检查是上游性质，不是本仓的不变量。

**平坦 CFG 的块参数**：pass 在 `BlockParams` 阶段统一物化三类 `z_label(T)` 块参数——源 `.block(T)`/`.dbg_inline_block(T)` join、runtime-bit loop-switch head、以及 stack 参数 zcall 站点的 merge。label 的指令 index 就是块参数值的定义 ref，`ty_pl.ty` 原样保留 `T`（含 `void`/零宽）；每个 `z_br(label, branch_arg)` 携带与目标 `T` 精确相等的分支实参（void 为 `.void_value`，零宽为唯一值常量），`z_cond_br`/`z_switch_br` 只指向精确 void label。块参数值跨挂起时按普通 spill 进入现有 `SpillAnalysis`/`SlotLoads` 路径（`FrameSlotSource.block_param`、`block-param-load`），有运行期位的 join 在 LLVM 为块首 `phi`；零宽/void label 不建 phi、不占槽。`noreturn` 容器不物化 label；源容器 join label 在发射序中记为 child body 之后的 parent 成员节点，合成 head/merge label 在各自站点内发射。`BlockParams` 是三者唯一的 id 分配者与 `block-param-placement` 分母来源。

**审计清单（deliveness 把负担从“liveness 剪枝”转成“每个发射点未被使用时也要安全”；新增 AIR tag 或改发射点时必须逐个复核）**：
- `airSaveErrReturnTraceIndex`（`err_ret_trace == .none` 时走 0 路；旧剪枝下此指令恒 dead）
- `airArg`（user arg 给 undef）
- `airErrReturnTrace`（**已核安全，不需 0 路**，2026-09-30）：断言不因 deliveness 而响——Sema 只在函数确有 trace 时发射 `.err_return_trace`（`cc == .auto` 由调用方 param，`cc != .auto` 由 `setupErrorReturnTrace` 插入的 `set_err_return_trace` 序曲；后者是 `mustLower`，deliveness 也照发），故断言处 `err_ret_trace` 恒非 `.none`。实测 `.c` 函数含 `@errorReturnTrace()` 的 AIR 里 `set_err_return_trace` 先于 `err_return_trace`。

**残留 z 指令不泄漏到后端**：分析已失败的编译里，`lowerFnBody` 对残留 z 指令返回裸 `error.AnalysisFail`（不挂第二条诊断），调用方 `ensureFuncBodyUpToDate` 记为 transitive failure，`analyzeFnBodyInner` 返回错误后 `analyzeFuncBody` 不再排 codegen。清编译仍在函数源处报 `z lowering pass could not lower`。回归门：`work/gates/check-z-unlowered.sh`（reject transcript 里出现后端 backstop 文案即失败）。
