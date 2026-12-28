# z 语言使用指南（zig-co 的协作式并发原语）

> 面向**使用者** ✓。语义的权威定义在 `docs/z-spec.md`（spec ✓）；本档只讲“怎么写、什么会被拒、什么不承诺” ✓。
> 本档列出的每条限制都已由 `tests/`（期望通过）或 `tests-reject/`（期望被拒）实测钉住 ✓。

---

## 1. 是什么 / 不是什么

* **是** ✓：给 Zig 加的**协作式**并发原语 —— `zfn`（可挂起函数，帧是值类型、零栈外分配 ✓）、
  `@yield`（挂起点，返回事件 ✓）、`zcall`（**同栈**嵌套调用，子帧内联进父帧；站点内联（当前纯尾判据）时连子帧都省去 ✓）、
  `@spawn`/`@resume`/`@cancel`/`@Task`（任务化与事件驱动 ✓）；
* **不是** ✗：async/await（上游 0.15 已把 async 语法整体删除 ✓，本仓只做加法 ✓）、也不是生成器（generator ✓）；
* **协作式** ✓：取消是**请求标志** ✓ —— `@cancel` 置位并驱动一次 ✓，`zfn` 侧在**挂起点**自查并清理 ✓
  （终态 `.canceled` 与 `.done` 互斥 ✓）；不会强行打断 ✓。精确的切断点：只有 `zcall` 站点的
  done 路会被切（`@yield` 不会），切掉的是它之后的 caller 代码，唯一还会跑的用户代码是该站点的
  清理集合（cleanup body：站点处 live 的 plain `defer` 与 `errdefer`，按错误退出序执行）；
  该站点的结果位置里是 last-write 值 —— 不是 undefined、不是 UB，
  但**不等于**一定是本次调用的结果（见 `z-spec.md` §5.5 之后的“取消切断边界”小节）；
* **后端** ✓：只有 **LLVM** 后端支持 z 原语 ✓。发布构建（`dev.Env.llvm_only`）把其余后端
  编译期排除 ✓，选中它们只会触发开发环境断言 ✓；自建 `-Ddev=full` 即使包含那些后端，第一条
  z AIR 也在断言处停下 ✓ —— 不存在“能编译但行为不同”的后端 ✓。

## 2. 最小可用例子

```zig
const std = @import("std");

pub const ZContext = struct { // 声明钩子：必须在主模块（main_mod）根源文件里声明，且四个名字都必须是 pub
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 { // 含 @yield 或 zcall 的函数就是 zfn
    @yield(); // 挂起点：返回事件，控制权交回驱动（ResumeArg=void 时无需丢弃）
    return v;
}

zfn worker(n: u32) u32 {
    const a = zcall leaf(n); // 同栈嵌套调用；结果在同一个 segment 里用掉
    const b = zcall leaf(a + 1); // 实参是普通表达式
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{5}); // 分配 Task + 帧；驱动一次
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {}); // 驱动直到终态
    std.debug.print("result = {d}\n", .{task.state.done});
}
```

更多可跑的形状见 `tests/` ✓：`basic-*.zig` ✓（最小原语）、`net-*.zig` ✓（事件循环/超时/取消）、
`dogfood-task-pool-deadline.zig` ✓（任务池 + 截止期取消 ✓）、`zcall-*.zig` ✓（调用面）。

把原语组合成真实程序的完整范例（事件循环库 + 应用、多任务、取消、`on_finish` 收尾）见
`docs/event-loop-example.md` ✓；代码就是 `tests/event-loop-task-contract.zig` 与 `tests/lib/event_loop.zig`。

`@import("this")` 返回当前文件所属 module（current module）自身的源文件 namespace，`@embedFile("this")`
读取该源文件；`this` 是保留导入名，不能作为 `--dep` 的导入别名覆盖（模块自身仍可命名为 `this`，只能经其他别名引用）。详见 `z-spec.md` §1.4。

## 3. 声明钩子：`ZContext`

在**主模块（`main_mod`）根源文件**声明 ✓（**固定名字 + 运行时字段；下面四个 decl 之外的声明不是方言钩子** ✓）

```zig
pub const ZContext = struct {
    pub const Result = u32;          // 任务的返回值类型（决定 state.done 的载荷）
    pub const ResumeArg = void;      // @resume 传进来的参数类型
    // 可选钩子在下文给出：pub fn init(...) void / pub fn on_finish(...) void
};
```

* 只认**主模块（`main_mod`）根源文件**里的那一份：普通 `build-exe`/`run` 与 `--test` 下 `main_mod == root_mod`；
  标准 `zig test` 下取被测项目模块而不是 test_runner；`std_options`、`panic`、`@import("root")` 仍按编译根 `root_mod`。
  被 `@import` 的依赖模块里再声明一份**不会生效**，也**不报错**（只是被忽略）✓；`main_mod` 无根源文件时
  回退 `DefaultContext`，不回退 `root_mod`。编译器只按 `Result`／`ResumeArg`／`init`／`on_finish` 四个名字发现契约，
  逐项缺省、签名校验与消费者见 `z-spec.md` §1.3.1 ✓；`ZContext` 本体与这四个名字都必须是 `pub`
  声明或直接缺省：声明在主模块根源文件里，读它的是任意文件里的 z 站点，私有声明（即使在主模块根源文件里）
  一律报 `'<name>' is not marked 'pub'`，不会被当成缺省 ✓；
* 结构体本体会**内联**进 `Task.ctx` ✓（可经 `@task().ctx` 读 ✓，不是指针 ✓）；
* `@spawn` 时该字段有两种成形方式，由 `ZContext` **有没有 `init`** 决定：
  * **无 `init`** ⇒ 以该类型的**默认字段值**初始化 ✓（等价于 `Context{}` ✓，在**首次驱动之前**就已写入 ✓）；
    某个字段**没有默认值** ⇒ spawn 处**编译错** ✓（与上游 `T{}` 同一条规则 ✓，钉子 `tests-reject/rej-spawn-ctx-no-default.zig` ✓）；
    此时 **不接第 4 参**（写了 ⇒ 编译错 ✓，`tests-reject/rej-spawn-ctx-init-required.zig` ✓）。
    正例钉子 `tests/spawn-ctx-default.zig` ✓（兼钉“首驱前已就位” ✓ 与“挂起后仍对” ✓）。
    `ctx` 字段本身**归用户所有**（头字段写禁只禁另外五个）✓：zfn 与驱动双向写同一头
    `tests/spawn-ctx-write.zig` ✓。
  * **有 `init`**（`pub fn init(self: *@This(), ...) void`）⇒ spawn **分配后**用它构造该字段，首参是
    `&task.ctx`；这是**自引用构造**唯一可行的通道（`prev = next = self` 需要先有地址）✓。
    第 4 参**必须**给出，是 `init` 的**位置实参元组**（零尾参写 `.{}`，省略 ⇒ 编译错 ✓，
    `tests-reject/rej-spawn-ctx-init-missing-fourth-zero-tail.zig`、
    `tests-reject/rej-spawn-ctx-init-missing-fourth-with-params.zig` ✓），在 spawn 处求值后转发 ✓。
    签名被 Sema **严格**校验（首参必须是 `*@This()`、返回 `void`、非泛型、无 `comptime` 形参）——
    因为 pass 只组装 call，不重读签名 ⇒ 拒绝钉子 `tests-reject/rej-spawn-ctx-init-*.zig` ✓。
    头在 `@spawn` **返回前**已构造完（hook 在首次 lowered zfn 调用之前跑）⇒ 调用者先读头也是安全的 ✓；
    正例 `tests/spawn-ctx-init-{selfref,noargs,runtime-args}.zig` ✓。
    * **hook 里怎么写才不白拷**（上游 RLS 规则，源码依据 `lib/std/zig/AstGen.zig`）：
      写 `self.* = .{ .a = x, .b = y }`（**匿名** `.{}`）时，左值是指针 ⇒ 每个字段的值**直接以该字段为
      result location** 求值 ⇒ AST 层就展开成 `field_ptr + store`，**零中间值、零拷贝** ✓；
      而 `self.* = T{ .a = x }` 被上游**刻意排除在 RLS 之外**（`AstGen.zig` 注释原文
      `Typed inits do not use RLS for language simplicity`）⇒ 先聚合成一个临时值再拷进去，**多一次整块拷贝**。
      逐字段写 `self.a = x` 同样零拷贝。两种写法生成的 AIR 形态与优化级别无关；机器码里的临时值
      在 Release 下可能被优化掉，但字段读写顺序带来的语义差异仍在。完整源码考据见
      `docs/discussions/2026-10-29-result-location-semantics.md`。
  * **有 `on_finish`**（`pub fn on_finish(self: *@This(), task: *@Task()) void`）⇒ 每次进入**终态**时
    调用一次，且**只在终态**（`.yielded` 上不跑）✓。第二参必需：钩子是普通函数，拿不到
    `*@Task()` 就够不着任务。三条终态路线都跑它：spawn 首驱直达 `.done`、驱到 `.done`、驱到
    `.canceled` ✓（钉子 `tests/spawn-ctx-on-finish.zig` ✓，含与 `init` 共存的形状）。
    **顺序不变量** ✓：终局判定后**先提交终态 tag**（`canceling ? .canceled : .done`），**再**调钩子——
    所以钩子里读 `task.state` 看到的就是终态；读到别的，说明框架提前动了任务、或钩子跑错了路线。
    **钩子之后不得再读 task** ✓：它是任务存活的最后一个用户代码点，适合做释放
    （见 §6 的 refcount 模式）。

* `@spawn` 的目标**必须**是 `zfn` ✓，实参必须是**元组** ✓，返回类型必须与 `Result` 一致 ✓
  （不符 ⇒ 编译错 ✓，见 `tests-reject/rej-spawn-{not-zfn,args-not-tuple,result-type-mismatch}.zig` ✓）；
  参数个数不是 3/4 ⇒ `@spawn expects 3 or 4 arguments` ✓（`tests-reject/rej-spawn-operand-count.zig` ✓）；
  有 `init` 却省略第 4 参 ⇒ `@spawn requires a fourth argument when ZContext declares init` ✓
  （`tests-reject/rej-spawn-ctx-init-missing-fourth-zero-tail.zig`、
  `tests-reject/rej-spawn-ctx-init-missing-fourth-with-params.zig` ✓）。

## 4. 原语速查

| 原语 | 可用位置 | 语义 |
|---|---|---|
| `zfn` | 容器内函数声明 | 可挂起函数；**必须**含 `@yield`、`zcall` 或 `zfor` ✓；**不**能 `@yield` 与 `zcall`/`zfor` 混用 ✓ |
| `@spawn(alloc, f, args[, init_args])` | 任意代码（普通 `fn` 亦可 ✓） | 分配 `Task` + 帧并驱动一次；失败（OOM）需自行处理 ✓；第 4 参是 `ZContext.init` 的实参元组：有 `init` 必传（零尾参写 `.{}`），无 `init` 禁传 |
| `@resume(t, arg)` | 任意代码 | 驱动一个**挂起中**（`.yielded`）的任务 ✓；**重复驱动终态任务是 UB** ✗ |
| `@cancel(t, arg)` | 任意代码 | 置取消标志并驱动一次 ✓；前提：`t` 有效且不是当前 task 自己（自取消 = UB ✗），也不与其他 drive 未同步并发 ✗；`canceling` 已置位或终态任务 = no-op ✓（幂等，不追溯改判 ✓） |
| `@yield()` | `zfn` 内（非 comptime） | 挂起，返回到驱动；恢复后**返回** `ResumeArg` ✓ |
| `zcall f(args)` | `zfn` 内（非 comptime） | 同栈调用另一个 `zfn` ✓；实参是**普通表达式** ✓；结果可跨挂起使用 ✓；`return zcall ...` 的站点在 `inline_candidate` 与类型判据满足时把 callee body 内联进当前 body，没有 child frame 与参数副本 ✓ |
| `zfor (it) \|x\| { ... }` | `zfn` 内（非 comptime） | 驱动 `next` 是 `zfn` 的迭代器：条件处发 `zcall`，每轮可能挂起 ✓；普通 `for` 仍拒绝 zfn `next` ✓ |
| `@task()` | `zfn` 内 | 取当前任务句柄 ✓（普通函数里用 ⇒ 编译错 ✓） |
| `@Task()` | 任意代码 | 任务句柄类型 ✓（`t.state` ∈ `.spawning`/`.resuming`/`.yielded`/`.done`/`.canceled` ✓） |

> **取消清理与 `errdefer`**：`zcall` 站点 cancel cleanup 包含站点处 live 的 plain `defer` 与 `errdefer`
> （错误退出 cleanup 集合，内层先、同层逆声明序，直接复用上游 `genDefers` 的 scope 链遍历，无 cleanup
> 专用排序）。Zig 只有 `defer` 与 `errdefer` 两种延后执行形式（后者可带 `|err|` 捕获），取消 cleanup
> 复用这两者，不引入第三种清理原语。`errdefer |err|` 在取消 cleanup 展开里捕获编译期常量
> `error.ZTaskCanceled`，类型是单元素错误集 `error{ZTaskCanceled}`；它不会进入任何 zfn 的返回错误集，
> 也不沿 `zcall` 链传播错误值。普通错误返回站点的 errdefer 仍捕获真实错误。
> 已有 errdefer 的副作用现在可能由取消触发；需要区分时写 `errdefer |err| if (err == error.ZTaskCanceled)`，
> 或把操作数拓宽为 `@as(anyerror, err)` 后 `switch` 并带 `else`（直接 `switch (err)` 在 cleanup 展开只接受
> `error{ZTaskCanceled}` 集合内的 case）。
>
> **leaf 的处理范式（协作式取消）**：leaf 没有 `zcall` guard，取消不会自动打断它；leaf 应在挂起点
> 主动感知取消——读 `@task().canceling`，或用 `ResumeArg`（如 tagged union 的 `.task_cancel`）接收
> cancel 通知。感知后按业务契约完成必要收尾/等待底层请求真正完成（例如事件循环里 `req.cancel()`
> 后继续 yield 等 `.req_done` 回调），然后正常返回一个合法哨兵 `Result`（结果会被 caller guard 丢弃）；
> plain `defer` 照常在 leaf 正常返回时执行。**不要**写 `return error.ZTaskCanceled` 来触发 leaf 自己的
> `errdefer`：那会把一个取消时可能永远不可观察的错误塞进 leaf 的 UserRet/错误集，污染 caller 的静态
> 错误处理；leaf 的 `errdefer` 只对应真实错误返回，取消清理用 plain `defer` 或显式协作代码。

> **任务句柄的用户面边界** ✓：`@Task()` 是取**任务结构体类型**的内置接口，`@task()` 是取当前 zfn
> 任务指针（`*@Task()`）的内置接口；嵌套 `zcall` 里 `@task()` 仍返回根任务，钉子
> `tests/task-pointer.zig` ✓。两者都不需要经过标准库，用户代码**不应引用标准库里的 Task 模板** ✗：
> `std.co.Task` 是编译器实例化 `@Task()` 用的纯实例化模板（Sema 传入 context 与两个载荷类型，
> 模板自己不按名读取声明），Sema 按名查它、lowering pass 按字段名解析任务头；单独改它而不重建
> 编译器是非法用法 ✗（字段改名或重排会被 pass 拒降，声明缺失会让 `@Task()` 构造失败）。
> `@Task().Result` 与 `@Task().ResumeArg` 是这两个载荷类型在用户面的出口，库代码可据此做编译期
> 自检（钉子 `tests/event-loop-task-contract.zig` ✓）。句柄自带的 `free` 与 `from_ctx` 直接经 `@Task()` 用即可 ——
> `task.free(alloc)`、`const task: *@Task() = .from_ctx(ctx);` 或 `@Task().from_ctx(ctx)`，
> 都不需要 import `std.co` ✓（钉子 `tests/task-ctx-recover-small-align.zig` ✓ 同时覆盖两条
> `from_ctx` 写法，`tests/task-ctx-refcount.zig` ✓ 钉回推结果就是活任务）。
> 用户自己的方法挂在 `task.ctx` 上（`ZContext` 本体内联进头，`@task().ctx` 读到的是值 ✓）；
> 任务头的其余字段是保留字段，读可、写禁（见 §5 e) 的任务头条目）。

### 4.1 可挂起迭代：`zfor`

`next` 是 `zfn` 的迭代器由 `zfor` 驱动：每次条件求值是一条 `zcall`，所以解析到一半的中间状态
留在 `next` 自己的帧里，循环按**元素粒度**推进 ✓。

```zig
const MsgIter = struct {
    conn: *Conn,
    buf: [4096]u8 = undefined,
    end: usize = 0,

    // compositor：不够一帧就 zcall 读 I/O（leaf 在那里 @yield）。
    zfn next(self: *MsgIter) ?Msg { /* ... */ },
};

zfn session(ctx: *Ctx) u32 {
    {
        var it = MsgIter{ .conn = ctx.conn };
        defer it.deinit(); // 块作用域管清理：正常退出、break、return 各一次
        zfor (&it) |msg| {
            _ = zcall handle(ctx, msg);
        }
    }
    return 0;
}
```

* 操作数：值操作数或**一级指针**，其类型（或指针目标）的 `next` 必须是 `zfn`、非泛型、返回 `?T`
  （`?E!T` 也接受，payload 是 `E!T`，body 自己 `try`/`catch`）；接收者仍是
  `Self`/`*Self`/`*const Self`。值操作数与指针操作数正交于接收者：值操作数（局部、参数、capture、
  字段/元素/全局、`p.*`、`it.?`、`@field`、call/`make().it`）复制进 mutable `iterator_slot`，
  `zfor (it)` 是循环 owned 的快照，原对象不前进；指针操作数（`&place`、`p`、返回指针的 call）
  借用 pointee，`zfor (&it)` 配 `next(*Self)` 推进原对象。`Self` 只是从 `iterator_ptr` load copy，
  指针接收者直接传 `iterator_ptr`；`*const` 指针配 `*Self` 报 mutable receiver，值操作数的
  mutable 副本不受源 const 影响 ✓。
* 只有 `zfor` 能驱动 zfn `next`；普通 `for` 遇到 zfn `next` 报错并提示 `zfor` ✓。反过来
  `zfor` 只接受迭代器：indexable 操作数、纯 range、与有界 range 混用都拒绝（用 `for`）✓。
* 索引写 `zfor (&it, 0..)` ✓：无界 range 与迭代器可以任意顺序（`zfor (0.., &it) |i, x|` 的
  捕获列表随输入顺序），起点也可非零（`1..` 从 1 数起）；带**终点**的 range（`0..n`）不能与
  迭代器组合，理由与 `for` 相同——迭代器没有长度，等长规则无从检查 ✓。
  `else`/`break`/标签与 `for` 同义 ✓。
* **`deinit` 不在协议内** ✓：资源拥有型迭代器写显式块作用域 + `defer` 或 `errdefer`；
  `zfor` 站点的取消清理跑的就是循环头作用域链上 live 的 plain `defer` 与 `errdefer` ✓。迭代器不需要清理、也不需要循环后观察状态时，
  直接写 `zfor (makeIterator())`，循环把值操作数复制进 `iterator_slot` ✓。
* 取消：`next` 挂起期间 `@cancel`，站点在 `canceling` 下跳到取消臂 ⇒ 未投递的 `?T` 不会被
  观察到，循环体与 `else` 都不跑，也不会再调 `next` ✓；站点处仍存活的 plain `defer` 与 `errdefer` 各跑一次，
  终态 `.canceled` ✓（`tests/zfor-cancel-cleanup.zig`、`tests/cancel-cleanup-errdefer.zig`）。
* 位置限制与 `zcall` 相同：`zfor` 不能在普通 `fn`、`defer`/`errdefer`、comptime 块里；leaf
  与 `zfor` 互斥；`inline zfor` 拒绝（挂起循环不按索引展开）✓。

钉子：`tests/zfor-*.zig`（18 例：leaf/compositor `next`、条件站落在子帧、值操作数快照/借用、
`&place`/指针借用、返回指针的 call 跨挂起、`0..`、`else`、`break`/`continue`/标签、循环表达式、
空体、payload 跨 zcall、payload 形状（`?void`/`?u0`/`?*T`/`??T`/`?noreturn`）、嵌套、泛型实例、
`Self`/`*const Self`、取消、资源 `defer`、`?E!T`）与 `tests-reject/rej-zfor-*.zig`（18 例）、
`rej-for-next-zfn.zig`。

> `nosuspend` 关键字是 async/await 时代的遗留语料 ✓，与本方言原语**无关** ✗（裸 `resume`/`suspend` 已是普通标识符）：
> `nosuspend` 是纯标记，既不报错也不限制挂起 ✓——`nosuspend { _ = @yield(); }` 与 `nosuspend zcall f()`
> 照常挂起 ✓（2026-10-22 实测）。判断“这段挂不挂起”只看 `@yield`/`zcall` 本身 ✓。

## 5. 会被**编译期拒绝**的形状（a)–e) 是语义拒绝，f) 是实现深度包线；两组都有 `tests-reject/` 钉子 ✓；除此之外“合法形状被拒”已无已知项）

**a) 语言层的“窄拒绝清单”** ✓（spec §5.2 ✓ —— 这三类是**有意**保留的拒绝 ✓）：

* `defer` / `errdefer` **体内**挂起（`@yield`、`zcall` 或 `zfor`）✓；
* **comptime 内**使用原语（`@spawn`/`@resume`/`@cancel`/`@yield`/`zcall`/`zfor`/`@task` ✓）；
* **递归**（直接 ✓ 或间接 ✓）—— 指 `zcall` 链上的递归：调用点的边先记入 zcall 图，闭合环的那次调用
  在 Sema 报 `recursive zfn`。未内联站点还会把子帧按值嵌进父帧，环会让帧类型无限；内联后的站点
  不产生子帧，但同一道图判定仍拒绝递归（源码级展开没有不动点保证）。`@spawn` 的递归（自 spawn /
  互相 spawn）**不受此限** ✓：新 task 单独分配，发起 @spawn 的帧只存指针，环只是用户程序。

**b) `zfn` 自身的形状** ✓：

* 空体 / 无体（`zfn` 必须含 `@yield`、`zcall` 或 `zfor` ✓）；`@yield` 与 `zcall`/`zfor` 混用 ✓；
  `inline` ✓；`export` ✓；变参 ✓；非默认调用约定 ✓；
* 写成类型（`zfn (u32) u32`、`*const zfn (u32) u32`）✓ —— 类型只能经 `@TypeOf(f)` 取；
* 取其地址 ✓ / 当作函数指针 ✓ / 把普通 `fn` 强转成 `zfn` ✓；
* 返回的 **comptime-only** 或**无值**类型（`type`、`comptime_int`、`noreturn`、`error{}`）✓。
  推断错误集 `!T` 与显式错误集都是支持形状（spec §1.1）；只有与 `ZContext.Result` 不兼容时才在
  `@spawn` 点拒绝 ✓（正例 `tests/spawn-result-errset-*`、`tests/zfn-inferred-errset-*`）。

**c) 调用面** ✓：

* 像普通函数那样调用 `zfn` ✓（必须走 `zcall` ✓），手工补隐藏参数 ✓，`z` 调用修饰符语法 ✓；
* `zcall` 的**操作数不是调用** ✓ / 被调者不是 `zfn` ✓ / 实参个数或类型不符（含把 `void` 值传给非 `void` 形参）✓；
* 在普通 `fn` 或 comptime 里用 `zcall` ✓；
* `zfor` 的位置：普通 `fn`、`defer`/`errdefer`、comptime 块、`inline zfor` ✓；
* `zfor` 的操作数：不是迭代器（indexable ✓、纯 range ✓、与有界 range 混用 ✓、没有 `next` ✓）；
  `next` 不是 zfn（配普通 `for` 时同样拒，提示换成 `zfor` ✓）；
  `next` 形状不对（泛型 ✓、非 optional ✓、`!?T` ✓、接收者不是 `Self`/`*Self`/`*const Self` ✓）；
  对迭代器元素做 `|*x|` 捕获 ✓；
* `@spawn` 的分配对齐 **`A > 32768`** ⇒ 编译错 ✓（任务头的 `alloc_align` 是 u16 字节字段，最大可表示
  的 2 的幂是 32768；`tests-reject/rej-spawn-align-too-large.zig` ✓）。

**d) 任务原语的位置** ✓：`@yield` 在普通 `fn` 或 comptime ✓；`@spawn`/`@resume`/`@cancel` 在 comptime ✓；
`@spawn` 目标不是 `zfn` ✓；`@task()` 在普通 `fn` 或 comptime ✓。

**e) 任务头的保留字段** ✓（用户决策 2026-09-20 ✓，spec §5.2 ✓）：

* **写** `@Task()` 的 `entry` / `alloc_align` / `alloc_size` / `state`（含 `state.done = x` 穿透）/ `canceling` ⇒ 编译错 ✓（逐字段钉子 `tests-reject/rej-task-head-entry-store.zig`、
  `rej-task-head-alloc-align-store.zig`、`rej-task-head-alloc-size-store.zig`、
  `rej-task-head-field-store.zig`、`rej-task-state-payload-store.zig`、
  `rej-task-state-resuming-store.zig`；整头 `t.* = v` 由 `rej-task-head-whole-store.zig` 钉住 ✓）；
* **读**全部合法 ✓（`@task().canceling` 是协作取消的正规读法 ✓）；**`ctx` 是唯一可写字段** ✓；
  读 `entry` 也合法，但只用于观察函数指针 ✓ —— **经 `t.entry(...)` 调用不是支持通道** ✗：它绕过
  drive 状态机、resume 协议与取消门卫，属 UB ✗（源码类型是四参擦除签名；Debug 开 error tracing
  时机器原型多一个前导 trace 指针，ReleaseFast/Small 没有，`@typeInfo` 只看见源码四参）；
* **边界** ✗：守卫只看 `storePtr2` 的指针链，所以两类写法**拦不住** ✗：①地址经**函数参数**离开跟踪链（callee 在其指针参数上写）✓；②不经 store 路径的写（`@memset`/`@memcpy` 等）✓ —— 别把保留字段当本地可改状态 ✓。
  反过来，`const p = &t.canceling; p.* = true` 这类**常量别名仍被拦** ✓（Sema 仍解析到同一条字段指针指令；实测）。

> 口径 ✓：**“合法程序零拒绝”** ✓ —— 除上述清单外，任何合法形状都应被接受 ✓；
> 目前这道线是**语料测得**的 ✓（558 例正例 ＋ 156 种形状组合 ✓），不是形式化保证 ✓。

> **零位形参是支持形状** ✓（不在拒绝清单里）：运行期形参可以是单值类型（`void`、`struct {}`、
> `[0]T`、单变体 `enum`/`union(enum)`，以及泛型或 `anytype` 实例化成这些的）。它**不占帧槽、不
> store、不 load**，body 里的引用直接是该类型的唯一值（spec §3.1）；把它写在首位、中间、末位都
> 一样，后面的形参不会错位 ✓。`Result`/`ResumeArg` 用 `void`/`u0`/单变体 enum 也照常接受
> （spec §1.3）；拒绝 comptime-only（`type`/`comptime_int` 之类）与**没有任何值**的类型
> （`noreturn`、`error{}`）——判据是编译器自己的 `Type.isNoReturn`（“读它的值永远不会返回”），
> 不是类型名清单。`noreturn` body 永不返回 ⇒ 任务永不进终态 ⇒ `Task.free`（只接受终态）恒不
> 成立；`error{}` 不指名错误，完成载荷存了也读不出来（读它被 `Type.isNoReturn` 判为永不返回）。
> `ResumeArg` 写这两类则 `@resume`/`@cancel` 都形成不了实参。要“永不返回的 body”就写 `void`，
> 在挂起点读 `@task().canceling` 后 `return`，任务仍可取消、可释放。同在边界但**接受**：
> `?noreturn`（唯一值 `null`）与 `error{}!T`（有成功载荷）。
>
> **inline asm 的操作数不在此列** ✓：零位值（空枚举、`void`、`struct {}`、`[0]T` 等）和
> comptime-only 值（含裸函数体值）不能作为 asm 的输入或输出；Sema 以
> `inline assembly input/output ... has no runtime representation` 拒绝（钉子
> `tests-reject/rej-asm-*`）。函数指针写 `&f`；零位局部的地址（`&x`、`@intFromPtr(&x)`）仍可
> 传给 asm。

**f) 嵌套深度包线** ✓（实现策略，不是语言规则）：一个 `zfn` 体的 body 嵌套上限是 **1024 层**
（`max_body_nesting`）。源级每层条件构造占两级（`then` 与 `else` 各是一个 body），所以相当于
**约 512 层源级 `if`**；520 层的形状会**干净拒绝**（指名理由，不会崩，钉子
`tests-reject/rej-zfn-nesting-cap.zig`）✓。
这是一条 **fail-fast 策略**而非功能边界：前端的自身递归才是源级嵌套的实际天花板（约 400 层能分析，
几千层耗尽 AstGen），手写代码到不了这里；越过包线是秒级拒绝，不用先付前端的代价。
**宽度不在此列** ✓ —— 400 臂的探针 body 数超过这个上限照样下降 ✓。

## 6. 运行时注意（都是实测过的行为 ✓）

* **`&local` 交给 `@spawn`/`@resume`/`@cancel` 的存活边界** ✓（用户裁定 2026-11-04 ✓）：指针只在**那一次
drive** 内保证可用 —— 被调方在本次同步执行里读它没问题 ✓（这是普通同步调用，C/Zig 惯用法 ✓）；
被调方把它存下、在**后续 segment** 里再读 = use-after-free ✗（UB ✓，`docs/z-spec.md` §6.7 第 8 条 ✓）。
`zcall` 不同 ✓：caller 在调用点挂起、callee 的帧内联在 caller 帧里，callee 跨挂起使用输入输出指针是该原语的
正常用法 ✓（`tests/addr-local.zig` ✓）。也不要把它当“变量活到作用域结束” ✓：一个局部量完全可能
在你还能写出它的名字时已经不可用了。
* **跨线程 drive 的 `threadlocal`**（用户裁定 2026-11-15，2026-12-18 修订 ✓，spec §6.9 第 9 条 ✓）：
  drive 是同步的，同一个 task 的不同 drive **可以**在不同线程上跑 ✓（运行期不要求亲和 ✓），但 lowering
  把一个 zfn body 当作“显式结构体状态 + 普通函数”：挂起就是保存状态并 return，resume 就是按保存的状态
  重新执行。线程上下文只在承载它的那次 drive 的求值点取样，跨挂起保存的 thread id、`&tls_var` 指针、
  `runtime_nav_ptr` 派生链都只是普通的 spill value：定义点存进 `frame.locals`，恢复后读回同一份保存值，
  **不做重定位、修补或在后续 drive 上 replay** ✗。
  * `g = zcall idx(42)` 的目的地指令在挂起前发出时，保存的是当时那条线程的 `g` 地址，完成后仍写那条
    线程的实例 ✓（`tests/zcall-store-delivery-threadlocal-cross-thread.zig` ✓）；
  * `zcall f(&g)` 的实参在首次到达调用点那次 drive 求值一次并写进帧，之后无论谁 drive 都写**那一次**
    的 `g` ✓（`tests/zcall-threadlocal-frozen-arg.zig`、`tests/spawn-threadlocal-frozen-arg.zig` ✓）；
    `const p = &g` 被前端折进使用点后也是同理：折进后的 AIR 指令仍在发射位置，跨挂起就按普通 spill value
    保存（`tests/zcall-threadlocal-folded-const.zig` ✓）。
  * 如果用户需要当前 drive 的线程上下文，应当在操作点**显式调用线程 API 或实时访问 TLS 变量**（例如
    在挂起之后写 `g`，使 `runtime_nav_ptr` 位于续点之后的 drive 代码中）✓；保存 id／指针后期望自动
    重新绑定不是契约 ✓。需要固定线程上下文的程序不要迁移 ✓（运行期不诊断 ✓）。TLS 实例的寿命仍属于
    宿主线程：线程 join 之后再用保存的指针访问它就是 UAF ✗。
* **取消的生效延迟取决于“任务离下一个挂起点有多远”** ✓：任务停在某个挂起点上而收到取消请求时，
  可能需要**额外 1–3 次驱动**才转为 `.canceled` ✓（终态与数据都是对的 ✓，只有**轮数**不保证 ✓；
  原始记录见 git 历史 ✓）。
* **被取消的 body 不产生可观察结果，也不跑调用点之后的 tail** ✓（`tests/cancel-*.zig` ✓，spec §5.5 ✓）；
  取消臂上的内层 compositor 不写它给下一层的结果位置（frame 本身完好，字节也没被改成 undef）；
  站点处 live 的 plain `defer` 与 `errdefer` 会以错误退出 cleanup 集合的顺序执行（`errdefer |err|`
  捕获 `error.ZTaskCanceled`）；
  leaf 在 canceling 下正常 return 写出的值也是 dead store（spec §5.5 的「取消路径上的结果位置语义」条）✓；
  拥有资源的返回值由 callee 自己释放（spec §5.5 的「资源所有权陷阱」条）✓。取消者若持有错误（`error` 值 ✓）也一并被放弃 ✓
  （`tests/cancel-try-call.zig` ✓）。
* **句柄可以放进数组** ✓，**动态下标**也支持 ✓（`tests/task-array-dynamic-index.zig` ✓）；
  早期注释里“数组句柄不下降”的说法**已作废** ✗。
* **`@spawn` 用 `alloc` 分配 `Task` + 帧** ✓；帧尺寸与对齐由编译器决定 ✓；回收走
  `Task.free(task, allocator)` ✓（`tests/task-alloc-count.zig` ✓）—— 字节长度与对齐从任务头按位传回分配器，
  所以必须用**同一个** allocator ✓。**前置条件：只在终态**（`.done` / `.canceled`）调用 ✓；
  安全构建里对挂起任务调用会 `assert` 失败 ✓（挂起态释放会把续体帧搞浅，属于配对错误，与“重驱终态”同一条规则）✓。
  `alloc_size > u32` 的形状会在**编译期**被拒 ✓。
* **分配器选择**（读数见 `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`
  §4.1、§5.6）：`@spawn` 只有**一次**分配（头＋帧），但真实占用由分配器的 size-class 决定 —— 33 B 的
  minimal 任务在 `smp_allocator` 下占 64 B、在 libc 下占 48 B；1 KB 级帧（1064 B）是 2048 / 1072 B。
  ⇒ 单线程事件循环用 **libc 或池**；多线程用 `smp_allocator` 或每线程一个 libc/池。运行期**不要求**
  线程亲和：drive 是同步的，同一个 task 的不同 drive 可以在不同线程上执行（spec §6.9）。若分配器或其它资源
  是线程亲和（每线程 pool、`ArenaAllocator` 背后的池、依赖线程本地的缓存），task 就**因你的选择**变成亲和的
  —— 那种情况下不要迁移，或在迁移前把资源交回正确的线程。**不要**用 `GeneralPurposeAllocator` 的 Debug 配置做基准或高频分配：实测 163 B/任务、
  约 22 µs/任务（safety ＋ 6 帧栈回溯 ＋ 空 bucket 逐次归还页），那是分配器的成本，不是协程的成本。
  `Result`/`ResumeArg`/`ctx` 直接进头预算（16 B `ctx` ⇒ 头 48；64 B 载荷 ⇒ 头 96），跨过一个
  size-class 边界就是每任务多一倍，胖载荷用指针/box 或放进 `ctx` 之外的存储。池化不是本仓/std 的职责：
  `@spawn` 接受任意 `Allocator`，按需用 `std.heap` 的对象池或自己的 size-class 池。
* **refcount ＋ `launch` 模式** ✓（范本 `tests/task-ctx-refcount.zig` ✓）：框架**不**内置引用计数
  （Zig 没有析构函数），推荐在 `ctx` 上做用户态计数 —— 两个用户侧方法 `ref`（取一份）／`unref`
  （放一份，归零就 `Task.free`）；`on_finish` 就是**执行流那一份的 `unref`**（框架保证它在终态调用、
  之后不再碰任务 ⇒ 在钩子里释放是安全的 ✓）；创建者用 `defer` 配对自己的份额（C++ `z_Ref` RAII 的用户态答案）；
  `launch` 包装器**开头就丢掉创建者的份额**，于是钩子里的 `unref` 归零、在钩子内释放，句柄此后不再被命名 ✓。
  范本里用 `@fieldParentPtr` 从 `ctx` 回推到任务头 ✓，通用分配器的 clean bill 就是“每个任务恰好释放一次”的证据 ✓。
* **从 `ctx` 回推任务** ✓：`const t: *@Task() = .from_ctx(&someone.ctx);`（decl literal；
  也可写 `@Task().from_ctx(p)`）。参数是 `*const Context`、返回可变的 `*@Task()` —— 与 C 的
  `container_of` 同构：**前提是**这个 ctx 确实是某个活任务的 `ctx` 字段（`@spawn` 分配的、`init` 写过的），
  那种值永远可变，`*const` 只是调用方的只读视角；回推一份独立副本、或回推已释放的任务，是 UB ✓。
  手写 `@alignCast(@fieldParentPtr("ctx", p))` 只能从**可变**指针出发（Zig 拒绝隐式丢掉 const）；
  并且**不要**写 `@alignCast(@ptrCast(p))` —— `ctx` 偏移不是 0，那个写法能编译但指针落在错的字节上 ✓。
  钉子 `tests/task-ctx-recover-small-align.zig`（小对齐 ctx，两条路都钉）与 `tests/task-ctx-refcount.zig` ✓。

## 7. 不承诺（实现细节，别依赖 ✗）

* `Task` 的字段布局与偏移 ✓（`alloc_align`/`alloc_size` 是实现通道 ✓，帧偏移由 `alignForward(@sizeOf(@Task()), alloc_align)` 现算，字段顺序可变 ✓）、**帧的内部版式** ✓；
* 局部放哪（栈还是帧）✓：契约只管“能不能用”，不管“存在哪” ✓ —— 编译器可以比你写的生命周期更保守地
  把它放进帧，所以别把“这个字节数/这个布局下能跑”当成语义 ✓；
* 具体**驱动次数**（除测试钉子外 ✓）、生成的 IR/机器码形状、诊断文案与日志格式 ✓；
* 编译期 codegen 的 liveness/deliveness 策略 ✓（含 z tag 的 body 用 deliveness、其余走上游 liveness ✓）——实现细节，别依赖其剪枝行为 ✓；
* 跨版本 ABI ✓（本仓是给 0.15.2 的改造 ✓，别与上游二进制混用 ✓）。
* `@typeName`/`@typeInfo` 看到的 `zfn` 类型是**机器签名** ✓：含 AstGen 追加的四个隐藏形参、返回 `DriveStatus` ✓
  （类型名以 `zfn (` 开头，与普通 `fn (` 区分 ✓）；用户写的返回类型在编译器侧表里、不在类型里 ✗，
  这个类型也没有可写的拼写 —— `zfn (…) T` 类型表达式是编译错，取它用 `@TypeOf(f)` ✓。
  error tracing 的前导 trace 指针是 `auto` 调用约定按构建配置补的机器参数（Debug 默认有，ReleaseFast/Small
  没有），不在 `@TypeOf`/`@typeInfo` 的参数表里 ✓。`Task.entry` 同一条边界：可读、不可调用 ✓。

## 8. 参考

`docs/z-spec.md`（spec ✓ 权威）· `docs/glossary.md`（术语 ✓）· `docs/open-issues.md`（当前待办与水线 ✓）·
`docs/closed-issues.md`（已评估、不做的方向与重开判据 ✓）· `docs/event-loop-example.md`（完整范例 ✓）·
`tests/`（可跑的形状库 ✓）· `tests-reject/`（拒绝清单 ✓）。
