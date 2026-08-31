# 执行模型:嵌套执行权传递(ztask 思想 × switch 分发)

> 日期：2026-08-13（设计定型）
> 参考实现：~/ztask/（C++23 computed-goto 结构化并发，宏实现，生产使用中）
> 决策：采纳 ztask 的**嵌套执行权传递**思想，拒绝其**计算 goto** 机制（改用 switch 分发），
> 否决 2026-08-13-design.md 原 awaiter 链方案（stage1 协议）。
> 本文是 2026-08-13-design.md §2.4/2.5/2.6 的修订与细化。
>
> **设计总纲**：错误就是 result 的另一种形态（普通数据，不做特殊处理）。唯一特殊的是
> **yield / resume 信号对**——yield（leaf→root，挂起整棵树）与 resume（root→leaf，下潜恢复），
> 总是成对出现。其余一切（错误/结果/参数/事件/取消标志）都是普通数据流。

## 1. 为什么否决 awaiter 链(stage1 协议)

原方案(2026-08-13-design.md §2.4/2.5,stage1 直译)的代价清单:

1. **原子协议复杂度**:三态 awaiter 字段(null / ALL_ONES / 帧指针)+ 原子 xchg,
   必须正确处理"注册窗口内被提前完成"的竞态、double-await 检查、结果写入位置(RLS)交接。
   这是 stage1 pass 里最烧脑的部件,生产 4 年才稳定。
2. **级联唤醒 = 反向间接调用链**:子完成 → 原子取出 waiter → 间接调用 resume(父)→
   父完成 → 间接调用 resume(祖父)…。每次唤醒是不可内联的间接调用,
   栈深 = 链深,这正是"对优化器不友好"的根源。
3. **内存**:每帧多一个 awaiter 指针字段;awaiter 字段因原子访问无法 SROA。

## 2. ztask 机制拆解(~/ztask/src/z_task.hpp)

| 机制 | ztask 实现 | 要点 |
|---|---|---|
| 续点分发 | `z_begin()`:`goto *z_resume_point()`;续点存为**标签相对偏移**(int32) | 计算 goto,O(1) 直跳,无 switch |
| 挂起 | `z_yield()`:存偏移 + `return false` | 挂起 = store + return |
| 子协程嵌套 | `z_call`:`placement new` 子任务进**父任务的 union**;子 yield → 父在调用点 yield;子完成 → 析构继续 | struct nested,零指针、零独立分配 |
| 恢复(重放) | resume 从**根**重新下潜:根 goto 续点 → `z_call` **重新调用**子协程(参数重传)→ 子从自己续点继续跑到下一个 yield | 执行权**正向传递**,全直接调用 |
| 参数约定 | "resume 路径上 z_call 参数表达式会重新求值,必须幂等" | **C++ 靠约定,Zig 必须编译器保证**(见 §4.3) |
| 事件注册 | 仅**叶子**任务注册 waiter/timer;执行权链靠调用栈 | 无 awaiter 指针链 |

ztask 模式的核心洞察:**执行权沿调用栈传递**——子 yield 时执行权沿返回路径一路归还到调度器;
resume 时从根沿调用路径一路下潜。整条链上只有**直接调用**(可内联),没有注册、没有反向唤醒。

### 2.1 思想渊源与独立创新(作者自述)

ztask 受 **Protothreads** 与 **达夫设备** 启发,融合后做出独立超越:

```
Protothreads:挂起 = 状态点,恢复 = 分发(switch-case 状态机)
    ×
达夫设备:case 标签可出现在任意语句位置
    ↓ 融合
computed goto:标签即续点,地址可存(_z_resume_point)、可算(goto *)
    ↓ ★ 独立超越
z_call 结构化嵌套:把扁平状态机升级为任务树,
执行权沿调用栈传递(yield 上传 / resume 下潜)——这是 Protothreads 没有的维度
```

### 2.2 生态全景(~/ztask/src/z_fd.hpp / z_waiter.hpp / z_env.hpp / z_channel.hpp)

| 观察 | 设计意义 |
|---|---|
| **一切皆内嵌子任务**:`z_Fd::z_read/z_accept/z_connect`、`z_Channel::z_read/z_write` 都是带 `z_leaf_fields()` 的嵌套 struct,用户 `z_call(fd.z_read, ...)` 将"可能要等"的 I/O 作为子任务嵌入父任务 | 任务树即程序结构本身;这回答了未来 std 库的形态问题:读/写/连接都是可 await 的叶子协程 |
| **事件注册只在叶子**:`z_WaiterList` 挂在 fd 的 `read_wq/write_wq`,EAGAIN → `z_yield()` 挂起;就绪 → `waiter_cb` → `task->resume(event, ctx)` | 二期事件循环的接口原型:fd/定时器/信号都是叶子事件源 |
| **统一 resume 入口 + 事件区分**:所有事件源(waiter/timer/cancel)汇到 `resume(z_Event, z_EventCtx)`,任务醒来后 `z_event()` 判断来源 | 直接回答开放问题"叶子事件注册的 std 接口形态" |
| **多事件源叶子**:`z_forward` 自带 waiter、idle/half 超时、双向 splice | 复杂叶子(同时等待多个事件源)的形态参考 |

### 2.3 与 Zig 方案的同构映射

| ztask | 本方案的 Zig 形态 |
|---|---|
| `z_function` + `_z_resume_point` | actor + 帧的 index |
| `z_begin` 的 goto 分发 | 入口 switch(index)(机制替换,思想保留) |
| `z_call` placement new 子任务 | z_call：子帧构造于父帧 children union 槽 |
| `z_yield` 存偏移 + return false | suspend:store index + ret |
| resume 从根下潜重放 | resume 从根下潜(§4.4) |
| 参数幂等性文档约定 | **参数提升,编译器保证**(§4.3) |
| `z_WaiterList` + 事件回调 | 二期叶子事件注册(§3.5) |

**思想/机制分离判断**:嵌套执行权传递是**思想**(独立创新,直接采纳);computed goto 只是
**分发机制**(被 switch 替代后思想无损)。

## 3. 逐点落地评估(Zig 0.15.2)

### 3.1 计算 goto → 否决,替换为 switch 分发

- AIR 无对应指令;若加指令:LLVM 侧是 `indirectbr`——LLVM 文档明确其阻碍大量优化 pass
  (跳转线程化、GVN、内联分析均跨不过);native 后端全部要跟改 → **"后端零改动"破功**。
- 讽刺点:反对 awaiter 链的理由是"间接调用对优化器不友好",而 `indirectbr` 对优化器的毒性
  比间接调用**严重一个量级**。
- switch(resume_index) 经 LLVM lower 为 jump table 后,与计算 goto 的差距仅一个常数级间接跳转;
  stage1 生产验证 4 年。
- **结论:机制换 switch,思想全保留。**

### 3.2 struct 嵌套 → 采纳

- 子帧内嵌父帧：值类型、零分配、内存连续（缓存友好）。
- **单 union 聚合全部子帧（2026-08 决策）**：z_call 同步阻塞 → 同一时刻至多一个活跃子调用 →
  全部 z_call 目标**天然互斥**，无需控制流分析；帧大小 = max(子帧) 而非 Σ，内存复用极致。
- 帧类型递归依赖（A 嵌 B 嵌 A）→ 编译错误（2026-08-13-design.md §2.8，嵌套模型下检测更简单：
  帧类型依赖图 = 调用图子集）。

### 3.3 同步 yield 传播 → 采纳(本模型的灵魂)

await 未决时,父**同步** yield(沿返回路径归还执行权);无注册、无竞态、无反向唤醒。

### 3.4 重放 + 参数提升 → 采纳,编译器显式化

ztask 的"参数幂等性"是用户约定;Zig 必须语义保证:await 调用点的参数表达式
**只在首次执行时求值一次**,存入子帧的参数槽;重放时直接传槽值(见 §4.3)。
这是折中方案新增的唯一语义负担,由 pass 机械实现。

### 3.5 叶子事件注册 → 采纳(事件循环二期接口形态)

一期手动驱动(根帧 resume 循环);二期事件循环时,只有叶子 suspend fn 注册事件源。
ztask 已给出完整原型(§2.2):`z_WaiterList` 挂在 fd/channel 上,EAGAIN → yield,
就绪 → 回调 → `resume(event, ctx)`,任务用 `z_event()` 区分事件源。
Zig 形态:`await fd.read(buf, len)` 挂起时注册到 fd 的等待队列;唤醒后区分事件类型。
`z_forward`(多事件源叶子)提示二期需支持"一个叶子同时等待多个事件源"。

## 4. 完整语义定义

### 4.1 用户视角（z 家族原语：z_fn / z_yield / z_call / z_spawn）

```zig
z_fn worker(id: u32) void {         // z_fn = 可挂起函数（替代 suspend fn，呼应 ztask 的 z_function）
    for (0..10) |i| {
        step(id, i);
        const ev = z_yield;          // z_yield 是表达式：返回醒来原因（Event），替代 ztask 的手动 z_event() 查询
        if (ev == .canceled) return; // 取消语义：同步触达、异步完成，用户自行清理
    }
}
// 嵌套调用（ztask 的 z_call 直译）：一步式"构造子任务 + 调用 + 等待"
z_fn parent() void {
    const r = z_call child(args);    // 子帧构造于父帧的 children union 槽
    use(r);
}
// root 任务：z_spawn 构造根帧 + 启动到首个挂起点，返回帧值（storage 用户自选，此处栈上）
var root = z_spawn worker(42);
while (!root.done()) root.resume(.none);  // resume 带事件入参（ztask resume(event, ctx) 同构）
// 取消：root.cancel()（同步触达、异步完成，见 §4.7）
// 需要堆？普通 Zig 手段，无需语言支持：
const p = try allocator.create(@Frame(worker));
p.* = z_spawn worker(42);   // 帧是纯值，复制安全（§4.2）
```

**关键字清单**（z 家族血统）：`z_fn`（可挂起函数声明，替代 fn 的双 token 修饰）/ `z_yield`（挂起，
表达式返回值=事件）/ `z_call`（嵌套）/ `z_spawn`（根创建）。一期 z_fn 仅支持声明位置（函数指针类型
形态二期按需，z_call 目标 comptime 可解不需要）。**不实现** `frame = async_foo(args);
result = await frame;` 两步式语法与语义；`resume` 不是关键字——它是编译器注入的帧方法
（`done()`/`resume(ev)`/`cancel()`/`is_canceled()`/`destroy()`，照搬 z_Task 公开方法语义），
方法调用是现成语法。`z_launch`（fire-and-forget）无语言支持必要，std 封装即可。

### 4.2 帧布局（修订）

```
帧 = { index: IndexInt,                    // 2k=在挂起点 k 恢复，全1=完成
       canceled: bool,                     // 取消标志（cancel() 同步置位，任务异步观察）
       event: Event,                       // 本次 resume 传入的事件（z_yield 表达式的返回值）
       params: 参数槽,                     // 自身参数（入口传入）
       locals: 跨挂起局部变量,
       children: union { c1: @Frame(f1), c2: @Frame(f2), ... },  // ★ 单 union 聚合全部 z_call 目标
       result: 返回槽 }
// 无 awaiter 字段、无原子状态（单线程驱动模型）
```

**纯值推论**：z_call 模型下帧内无指针、无自引用（子帧全值嵌套）→ 帧复制/赋值/按值传递
**天然安全**（深拷贝语义自动成立）。2026-08-13-design.md §2.6 的"禁止复制"限制（awaiter 链时代遗产）放宽：
拷贝成本 = 帧大小，由用户权衡。

### 4.3 z_call 的编译形态（pass 输出）

父函数在 z_call 点 k 切段。段 k 的统一代码（首次执行与重放共用）：

```
段 k 入口（switch case 2k）:
    if (首次进入段 k) {
        求值参数表达式 → 写入 union 槽上的子帧.params   // ★ 副作用仅此一次
        在 children union 槽上构造子帧（索引初始态）
    }
    call 子.actor(&子帧)                               // 直接调用；返回 yield 信号
    if (actor 返回 done) {
        从子帧.result 取结果 → 继续段 k+1
        if (父.canceled) 走父的完成路径（清理+done）      // ★ 级联取消检查（ztask z_call 宏末尾同款）
    } else {
        父.index = 2k; return yield 信号                // ★ 级联 yield（沿栈上浮到 root）
    }
```

要点：
- **重放 = 重新驱动子**（重新调用子的 actor，子从自己续点继续跑到下一个挂起点或完成），
  不是"只查状态"。执行权正向下潜，每层都是直接调用。
- **yield 信号 = 编译器内部类型**（如 `enum { yield, done }`，用户不可见）——actor 是编译器
  生成的内部函数，签名完全可控，比 ztask 的 bool 更类型安全。
- **级联 yield**：每层 z_call 点检测到子 yield → 自己 yield；整棵树被挂起，执行权沿栈上浮到
  root 驱动者。
- 子完成后的 result 槽：子 actor 返回 done 时结果已写入子帧.result，父直接读。
- 无原子指令:单线程驱动模型下,index/done 都是普通 load/store。
- **真实案例(ztask z_read)**:`z_Fd::z_read` 的 `buf/len` 是重放参数(文档约定幂等),
  `n_read` 是跨 yield 字段——对应 Zig 里 `await fd.read(buf, len)`:`buf/len` 首次求值入
  子帧参数槽(编译器保证副作用一次),`n_read` 天然是跨挂起局部变量。

### 4.4 resume 路径(从根下潜)

```
resume(根帧):根.actor(&根帧)
  → switch 跳到根续段 → 段内 await 点:call 子.actor
    → switch 跳到子续段 → … → 叶子从续点跑到下一个挂起点
      叶子 yield → 返回 → 父在 await 检查处发现未 done → 父 yield → 返回 → 根 yield
```

- 每次 resume 的路径长度 = 任务树深度(每层:一次直接调用 + 一个 done 分支)。
- **优化器视角**:嵌套是静态的(comptime 调用图),LTO/内联后整条下潜链可折叠合并,
  深层 await 的开销趋近于零;对比 awaiter 链的不可内联间接调用,上限更高。
- 链深 N + 叶子多次 yield 场景:每次 resume 付 O(N) 下潜(可内联),stage1 模式付 O(1)
  resume + 完成时 O(N) 间接唤醒。**静态嵌套 + 优化开启下本模型占优;动态 await 是
  stage1 模式的保留地**(见 §6)。

### 4.5 挂起中销毁(修订)

destroy(帧)= 进入清理路径(defers 逆序)→ 对 locals 中未完成的**内嵌子帧**递归 destroy。
正向递归(直接调用),无级联。RAII 语义与 ztask 的析构链同构。

### 4.6 嵌套树的编译期自动化(对比 ztask 的手动嵌套)

ztask 受 C/C++ 语法所限,嵌套是**手动**的:`z_fields` 声明子任务成员、`z_call` 手动
placement new/析构、参数幂等靠文档约定。Zig 编译器方案将其全部自动化:

| ztask 手动 | Zig 编译期自动 |
|---|---|
| `z_fields` 声明子任务 union 成员 | **await 点分析自动生成子帧字段**:Sema 遍历函数体,每个 `await child(...)` 在父帧类型生成一个 `child_frame: @Frame(child)` 字段 |
| `z_call` 手动 placement new / 析构 | 子帧是父帧普通字段,构造/递归析构由编译器生成 |
| 全部子任务塞进一个 union（粗粒度共享） | **单 union 全聚合，零分析**：z_call 同步阻塞 → 同刻至多一个活跃子调用 → 全部 z_call 目标天然互斥（比 ztask 手动 union 更彻底：连互斥分析都不需要） |
| 参数幂等文档约定 | 参数提升,编译器保证(§4.3) |

两层含义:
1. **帧类型嵌套结构(编译期生成)**:`@Frame(parent)` 内含 `@Frame(child)`——**无需全局调用图**,
   每个函数体自己的 await 点就声明了它的直接子,嵌套结构逐层合成;只要求 await 目标
   comptime 可解(§6 限制 1,动态函数指针 await 直接报错)。
2. **任务实例树(运行时自然形成)**:类型嵌套 → 实例必然嵌套,零成本、零指针。

**与帧类型构建的合并结论（决策 2）**：帧类型在**函数体分析完成时**由三份信息合成——
① z_call 点集合（children 单 union 成员）、② 挂起点集合（index 定宽）、③ 跨挂起 locals（spill 结果）；
挂点 = `analyzeFnBody` 之后，像 `resolved_error_set` 一样挂在 func analysis 上。

二期：顺序 z_call 同一函数的**槽复用**（两个 z_call 点活跃区间不重叠 → 复用同一子帧槽）。

### 4.7 事件与取消语义（照搬 z_Task 公开方法，2026-08 定案）

**帧方法全集**（编译器注入，与 ztask 同构）：`done()` / `resume(ev)` / `cancel()` /
`is_canceled()` / `destroy()`。

**Event 类型**（编译器内建，所有 z_fn 共享）：

```zig
pub const Event = union(enum) {
    none,        // 手动 resume，无事件
    canceled,    // cancel() 触发的 resume
    // 二期：waiter / timer / 信号等事件源 + payload
};
```

**z_yield 表达式**：`const ev = z_yield;` —— resume 时 actor 入口把本次事件写入
`帧.event`，z_yield 表达式读它返回。替代 ztask 的"手动 z_event() 查询"契约，类型安全、
更自然。0.15.2 骨架的 suspend 节点本就是表达式形态（"suspend expr"），语法零改造。

**cancel 语义**（ztask 同款：同步触达、异步完成）：

```
cancel(): if (!done && !canceled) { canceled = true; resume(.canceled); }
```

- 同步触达：标志立即置位，调用方无需等待；
- 异步完成：任务在 z_yield 醒来后观察 `ev == .canceled` 自行清理（跑 defers）；
- **级联取消**：z_call 点子完成后检查 `父.canceled` → 父直接走完成路径（§4.3），
  取消沿 z_call 链传播；
- 单线程模型下 cancel 只能在任务挂起时调用（执行权互斥，同 ztask 断言）。

**destroy 与 cancel 的分工**：destroy = 立即销毁（跑 defers，递归销毁子帧，不管任务意愿）；
cancel = 通知任务（任务自行清理后自然完成）。

### 4.8 错误语义：数据 vs 控制信号的二分（2026-08 定案）

**错误是普通 u16 值（Zig 错误联合的运行时表示），随“完成”路径传播；yield 是控制信号，不可 catch。**

```zig
z_fn child() !i32 {
    z_yield;                  // yield：控制信号，不可 catch，一路快速上浮到 root，挂起整棵树
    return error.NotFound;    // 错误：普通 u16，随完成路径返回
}
z_fn parent() !void {
    const r = try z_call child();   // try 照常：child 错误 → 父以错误完成（上浮）
    const v = z_call child() catch |e| handle(e);  // catch 照常：拦截后继续
}
```

要点：
- **错误不跨挂起点**：错误是“完成时刻的结果”，child done 时 result 槽里就是 u16 错误码或 T 值；
  父在 z_call 恢复点接收。错误传播是纯数据流，与挂起机制正交。
- **两条通道分离**：yield 是 actor 返回值（控制通道），错误在 result 槽（数据通道），
  不存在“错误被挂起打断”的问题；try/catch 对 z_call 表达式照常工作，零新语义。
- **错误上浮的边界 = z_spawn 消化墙（编译期强制，2026-08 定案）**：root fn（z_spawn 的目标）
  签名禁止错误联合（sema 在 z_spawn 表达式处检查，报“root 任务不能返回错误，请在树内 catch”）。
  z_call 链内部是错误传播自由区（z_fn 可返回 !T，try/catch 随便用）；错误必须被 tree 内部某层
  catch 消化，**永远到不了 root**。比 Zig main 的“!void 运行时打印退出”更严格一档（编译期 vs 运行时）。
- **error.Canceled 不内建（一期）**：取消后任务返回什么由用户自行决定（同 ztask）；
  z 家族保持最小化。
- **errdefer**：错误上浮走普通 Zig 语义（触发 errdefer）；destroy 是否触发 errdefer 待定
  （原开放问题 1）。

## 5. 工作量对比(最终结论)

| 部件 | stage1 忠实版 | ztask 忠实版(goto) | **本方案(折中)** |
|---|---|---|---|
| 分发器 | switch | **indirectbr(否决)** | switch |
| await 协议 | 原子 xchg + 三态 + 竞态处理 | — | **done 检查(普通 load)** |
| 唤醒 | 级联间接调用 | 正向重放 | **正向重放** |
| 参数语义 | 无此问题(参数存 locals) | 用户约定幂等 | **pass 参数提升(机械)** |
| 后端改动 | 零 | **全部后端加指令** | **零** |
| 总工作量 | 大 | 最大 | **最小** |

**结论:本方案砍掉了 stage1 里最烧脑的原子协议与级联唤醒;唯一的语义新增
(参数提升)是 pass 可机械实现的正交部件。ztask 忠实版因 indirectbr 是负资产。**

## 6. 语义限制(显式声明)

1. **调用图必须 comptime 可解**:await 的对象静态已知,不支持运行时帧指针的动态 await。
2. **AnyFrame / 动态 await**:二期议题;若需要,届时以独立包装类型重新引入
   awaiter 链协议(两种模型可在同一语言共存,设计上不冲突)。
3. **单线程驱动**:一期 index/done 无原子;多线程 resumability 需重新评估(事件循环二期)。
4. **resume 必须从根进入**:手动驱动时用户保证;破坏此约定 = 未定义行为(安全模式下断言)。

## 7. 开放问题(顺延)

1. errdefer 是否属于 destroy 路径（原开放问题 1，不变）。
2. 帧离开作用域未完成：编译错误 vs 自动 destroy（原开放问题 2，不变）。
3. ~~union 内嵌布局优化（§3.2）何时上~~ —— 已定型：单 union 全聚合是一期方案（§3.2）；
   二期仅剩顺序 z_call 同一函数的槽复用。
4. 叶子事件注册（§3.5）的 std 库接口形态（对齐 ztask 的 waiter/timer 模型）。
5. **root 任务创建方式（已决策 2026-08）**：语言原语 **z_spawn**（关键字）——
   `z_spawn worker(args)` 构造根帧 + 启动到首个挂起点，返回**帧值**；零隐藏分配，storage 由用户
   选择（栈/struct 字段/allocator.create 堆分配，普通 Zig 手段即可）；std 层仅二期加便利封装。
   z_spawn 必须在编译器内部实现（需编译期帧构造能力，std 函数做不到）。
   **命名定案**：z 家族血统——`z_fn`（可挂起函数声明，替代 suspend fn）/ `z_yield`（挂起）/
   `z_call`（嵌套）/ `z_spawn`（根创建）；`resume` 不做关键字，为编译器注入的帧方法。

## 8. 最终对比快照（2026-08-13，设计收官）

### 语言层（ztask 核心机制 → 本设计）

| ztask 部件 | 本设计 | 判定 |
|---|---|---|
| `z_function` | `z_fn` 关键字 | 同构 |
| `z_fields`（手动 union） | children union 编译期自动 | **更优** |
| `z_leaf_fields`（叶子区分） | 统一 z_fn（编译器看有无 z_call 自动判定） | 简化 |
| `z_begin`（计算 goto） | switch 分发（§3.1） | 替换 |
| `z_yield`（存偏移+return false） | `z_yield` 表达式返回事件（§4.7） | **更优**（类型安全） |
| `z_call`（placement new+级联） | `z_call`（union 槽构造+级联） | 同构 |
| `z_spawn`（new+start+`z_Ref`） | `z_spawn`（帧值，零分配） | **更优** |
| `z_launch` | std 封装 | 免语言支持 |
| `resume(event, ctx)` | `resume(ev)` | 同构 |
| `cancel()` / `is_canceled()` | 同名方法（同步触达/异步完成/级联） | 同构 |
| `is_terminated()` | `done()` | 同构 |
| `event()/event_ctx()` 查询契约 | `const ev = z_yield;` | **更优**（语法糖） |
| `z_return(value)` | 普通 `return` | 简化 |
| `terminate` + zombie（refcount） | destroy + 纯值析构 | 更简单（无引用计数） |
| `z_Event` / `z_EventCtx` | `Event union(enum)`（payload 二期） | 同构 |
| 参数幂等契约 | 参数提升编译器保证（§4.3） | **更优** |
| 错误处理（C++ 无对应） | 数据/控制二分 + z_spawn 消化墙（§4.8） | Zig 特有新设计 |
| `z_function` 重载（同名多签名 API 便利） | 不进入语言：Zig comptime 泛型（anytype/options struct/显式命名）是替代品 | 免语言支持 |

### 遗漏检查（ztask 其余部件）

| 项 | 结论 |
|---|---|
| `_START` 事件（首次进入标记） | 无遗漏：z_spawn 首次进入 = 函数体从头跑，无 z_yield 可查，不需要区分 |
| waiter/timer 内嵌字段 + arm/disarm | 二期事件循环（§3.5/§7） |
| `z_env` 线程局部环境 + `run()` | 二期（一期手动驱动） |
| `z_fd` leaf tasks（read/accept/connect...） | 二期 std 库（**纯库可实现，无需语言特性**） |
| `z_channel` | 二期 std 库（同上） |
| `z_forward` 多事件源叶子 | 二期（已记录） |
| `z_ref` 引用计数 | 不需要——纯值帧天然免疫；僵尸问题仅二期事件源引入时再议 |
| RAII / deinit 宏 | Zig 语言级 defer/析构替代 |

**结论：语言层 12 项核心机制全部有对应（9 项同构/更优、1 项替换、1 项免支持、1 项新设计）；
库层全部明确归入二期；channel/fd 封装的纯库可实现性 = z 家族四原语表达力边界的证明。**
