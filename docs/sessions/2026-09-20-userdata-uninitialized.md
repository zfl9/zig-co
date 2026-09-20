# 2026-09-20 `Task.userdata` 从不初始化（真缺陷 ✗，发现已坐实 ✓，修法待拍板 ✗）

> 触发（用户 ✓）：`@spawn` 初始化头字段时**跳过 `userdata`** ✗，而用户指出"**userdata 当然可以带数据**"
> （否则不叫 user data ✓），并点名它**对标** `~/ztask/src/z_task.hpp` 的 `z_Task` 任务头 ✓。

---

## 0. 结论（先摆事实 ✓）

* **真缺陷** ✗：`@spawn` 只写头的 `canceling` / `state` / `entry` / `frame_off` / `alloc_size` ✓ 与帧的 `pc` / 参数 ✓，
  **从不写 `userdata`** ✗ ⇒ 只要 root `ztask_traits` 带**数据字段**（哪怕字段有默认值 ✓），
  `@task().userdata.<field>` 读到的就是**分配器的原始字节** ✗。
* **与对标源不一致** ✓：`z_task.hpp` 的 `z_spawn` = `new (std::nothrow) T{ctor_args}` ✓
  ⇒ 用户任务对象**被构造** ✓（成员初始化器生效 ✓）。port 的 `userdata` 就是那些成员 ✓（spec 的"可插拔 TCB" ✓）。
* **与自家文档不一致** ✓：spec `docs/zpass-final.md:97` 写 `userdata: ztask_traits or struct{}   // 可插拔 TCB（内联；用户读 @task().userdata）` ✓；
  `docs/z-guide.md:62` 写"结构体本体会**内联**进 `Task.userdata` ✓（可经 `@task().userdata` 读 ✓，不是指针 ✓）" ✓。
  两处都**没有**说"内容未定义" ✗ —— 读法只能是"这就是用户的数据" ✓。
* **代码里的错误前提** ✗（根因）：
  * `z_lower.zig` spawn 初始化处注释：*"meta defaults: allocator memory uninitialized means default, skip the store"* ✗
    —— 把"分配器给的未初始化内存"当成**默认值** ✓✗：Zig 的字段默认值**不必为零** ✗，分配内存也**不保证为零** ✗。
  * `z_lower.zig:68` 的版式注释：*"userdata (user-owned, **never addressed** …)"* ✗ —— 与"用户要读它"直接冲突 ✓。
* **来源确认** ✓：Sema 把 `UserData` 取成**类型本身** ✓（`Sema.zig:7162` `task_args_buf[0] = meta_ty` ✓，
  `meta_ty` = root `ztask_traits` ✓）⇒ 带数据字段**完全合法** ✓，不是"零尺寸声明体" ✗（我最初的读法是错的 ✗）。

---

## 1. 探针（实测 ✓，探针文件用完已删 ✓）

`tests-probe/bnd-userdata-default.zig` ✓（源码存档在 §1.1 ✓）在 `ztask_traits` 里声明
`marker: u32 = 0x5A5A5A5A` ✓，在 z_fn 里读 `@task().userdata.marker` ✓：

```
userdata.marker = 0x0 (expected 0x5A5A5A5A)
done = 1000
error: UserdataNotDefault
==== probe summary ==== pass=0 reject=0 compiled=0 runfail=1 timeout=0 crash=0 (total=1)
```

⇒ 读到 **0** ✓ —— 该次分配恰好来自刚 mmap 的页（所以是 0 ✓）；**复用**的分配会读到**别的垃圾** ✗
⇒ 默认值**丢失** ✓，且**不确定** ✗。

### 1.1 探针源码（存档 ✓）

```zig
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
    marker: u32 = 0x5A5A5A5A,
};

z_fn reader(v: u32) u32 {
    const m = @task().userdata.marker;
    _ = @yield();
    if (m == 0x5A5A5A5A) return v;
    std.debug.print("userdata.marker = 0x{X} (expected 0x5A5A5A5A)\n", .{m});
    return 1000 +% (m & 0xFF);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, reader, .{7});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("done = {d}\n", .{t.state.done});
    if (t.state.done != 7) return error.UserdataNotDefault;
}
```

复现 ✓：`cp` 到 `tests-probe/` ⇒ `./work/run-probe.sh userdata` ✓（当前**必红** ✗ = 缺陷证据 ✓）。

---

## 2. 修法（待拍板 ✗）

**语义** ✓（用户已给 ✓）：spawn 必须把 `userdata` 初始化成 **`UserData{}`** = 该类型的**默认初始化式** ✓
（尊重字段默认值 ✓；用 `undefined` 不行 ✗、用零不行 ✗）—— 与对标源的 `T{ctor_args}` 构造对齐 ✓。

**实现分工** ✓（沿用现有分工：Sema 造值/类型检查 ✓，pass 管头与帧的版式与 store ✓）：

1. **`Sema`** ✓：在 `@spawn` 站点构造 `UserData{}` 的值 ✓（Zig 的字段默认值必须 comptime-known ✓ ⇒ 可做成常量 ref ✓），
   并把它随 `@spawn` 的 AIR 负载传给 pass ✓（与现有 `alloc` / callee / args 同一条路 ✓）；
2. **`z_lower.zig`** ✓：在 `task_init_insts` 里加 `field_ptr(task, .userdata)` + `store` ✓（与 `entry` / `state` 等并列 ✓）；
   **零尺寸时跳过** ✓（省指令 ✓，与现状等价 ✓）；
3. **字段无默认值** ✗ ⇒ 需裁定（二选一 ✓）：
   (a) spawn **编译错**（"缺字段默认值" ✓，与 Zig 的 `T{}` 一致 ✓ —— **推荐** ✓）；
   (b) 视为 `undefined` ✓（Zig 不允许 ✗，不推荐 ✗）；
4. **配套** ✓：spec 补一句（`userdata` 在 spawn 时按类型默认初始化 ✓；traits 体字段需带默认值 ✓）、
   `docs/z-guide.md` 一行 ✓、探针**转正**为 `tests/userdata-default.zig` ✓（覆盖"默认值非零" ✓）；
5. **显式传 userdata** ✓（2026-09-20 **用户批准要做** ✓，与上面 1–2 步同批或紧随其后 ✓）：`@spawn(alloc, actor, args, userdata)` ✓，
   且**尾参可省略** ✓ —— 省略 ≡ `.{ }` ✓（= 与第 1–2 步的默认构造**同一条路** ✓；因 `@spawn` 是 builtin ✓，这条"省略即默认"是构造上自然的 ✓）。
   **可行机制** ✓（已核上游 ✓）：`lib/std/zig/BuiltinFn.zig` 的 `param_count` 是 **`?usize`** ✓ ⇒ `null` = 变参 ✓（先例 = `@TypeOf` ✓）；
   AstGen 的通用校验是 `if (info.param_count) |expected|` ✓ ⇒ 把 `@spawn` 声明成变参 ✓ 再于 `@spawn` 分支**显式校验 3..4** ✓
   并给出自解释报错 ✓ 即可（本仓纪律：错误要响亮 ✓）。
   **边界裁定** ✓：① 显式第 4 参必须能 `coerce` 成 `UserData` ✓（报错与普通赋值一致 ✓）；
   ② `args`（**实参元组** ✓）与 `userdata`（**任务头数据** ✓）语义不同 ✓ ⇒ **不可合并**成一个参数 ✓；
   ③ 省略时**不**接受"什么都不初始化" ✗ —— 必须落 `UserData{}` ✓。
   **对标依据** ✓：`z_Task` 的 `new (std::nothrow) T{ctor_args}` ✓；langref |Faulty Default Field Values| 也建议
   "需要运行期值才能不违反不变量 ⇒ 用**接受这些值的初始化方法**" ✓。

---

## 3. 顺带待查 ✗（本轮未查 ✓）

* **子帧 `pc`** ✓：spawn 只写了**根帧**的 `pc = 0` ✓；子帧（`child` 组 ✓）的 `pc` 是否在**首次进入**前必写 0 ✓
  —— 需按 def-before-use 复查 ✓（发射端 verifier 报的是"被引用指令在每条到达路上已定义" ✓，未必覆盖"帧字段初值" ✗）。
* **同类"头/帧字段初值"面** ✓：把头的 6 个字段与帧的 5 个组逐个过一遍"谁写、何时写、读前是否必写" ✓
  ⇒ 建议做成一张表，并考虑加一道**检查器** ✓（像 `check-zir-data-lockstep.py` 那样 ✓，但需先有"初值"口径 ✓）。
