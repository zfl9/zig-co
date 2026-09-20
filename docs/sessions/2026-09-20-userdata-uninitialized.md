# 2026-09-20 `Task.userdata` 从不初始化（真缺陷 ✗，发现已坐实 ✓，**已修复并落地 ✓**）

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

## 2. 修法（已裁定 ✓ / 已落地 ✓，详见 §4）

**语义** ✓（用户已给 ✓）：spawn 必须把 `userdata` 初始化成 **`UserData{}`** = 该类型的**默认初始化式** ✓
（尊重字段默认值 ✓；用 `undefined` 不行 ✗、用零不行 ✗）—— 与对标源的 `T{ctor_args}` 构造对齐 ✓。

**实现分工** ✓（沿用现有分工：Sema 造值/类型检查 ✓，pass 管头与帧的版式与 store ✓）：

1. **`Sema`** ✓：在 `@spawn` 站点构造 `UserData{}` 的值 ✓（Zig 的字段默认值必须 comptime-known ✓ ⇒ 可做成常量 ref ✓），
   并把它随 `@spawn` 的 AIR 负载传给 pass ✓（与现有 `alloc` / callee / args 同一条路 ✓）；
2. **`z_lower.zig`** ✓：在 `task_init_insts` 里加 `field_ptr(task, .userdata)` + `store` ✓（与 `entry` / `state` 等并列 ✓）；
   **零尺寸时跳过** ✓（省指令 ✓，与现状等价 ✓）；
3. **字段无默认值** ✗ ⇒ **用户 2026-09-20 裁定 (a)** ✓：spawn **编译错**（与 Zig 的 `T{}` / 上游一致 ✓）；
   实现上不另写报错 ✓ —— 直接复用 `Sema.structInitEmpty` ✓ ⇒ 报的就是上游自己的 `missing struct field: {f}` ✓；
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

---

## 4. 落地记录（2026-09-20 ✓）

提交 ✓：`feat(spawn): initialize the task head's user data from the traits type` ✓。

**改动** ✓（4 处源码 ✓ + 3 条钉子 ✓ + 2 处文档 ✓）：

* **Sema** ✓（`src/Sema.zig`）：
  * `ZTaskInfo` 增 `meta_ty` ✓（traits 类型 ✓，`getZTaskInfo` 本就取过它 ✓）；
  * `getZTaskInfo` 里**校验** traits 类型必须是 struct ✓ —— 头里要存这个类型的**值** ✓，非 struct 没有"默认值"这一形 ✓；
    检查放在**命名空间查找之前** ✓ ⇒ 保证它是**第一条**错误 ✓（否则会先撞上"对非容器类型做命名空间查找" ✗）；
  * `zirZSpawn` 里 `structInitEmpty(block, meta_ty, src, src)` ✓ —— **直接复用 `T{}` 的实现** ✓（`Sema.zig:20278` ✓）；
    位置在 **fork / join 之前** ✓ ⇒ 它物化出的任何指令都支配全部使用者 ✓；`void`（root 未声明 traits）⇒ 零尺寸 ⇒ 传 `.void_value` ✓。
* **AIR 负载** ✓（`src/Air.zig`）：`ZSpawn` **追加**第 4 个字段 `userdata: Inst.Ref` ✓
  ⇒ pass 既有的 `+1`（zcall）/ `+2`（alloc）偏移**不动** ✓（最小 diff ✓）。
* **pass** ✓（`src/z_lower.zig`）：
  * 版式常量增 `z_task_field_userdata = 0` ✓，且 `TaskHead.resolve` 按**名**证明它 ✓；
  * 负载 ref 走查（`Walker` 的 `.z_spawn` 支）从 **3 槽 → 4 槽** ✓（否则新 ref 不被记为读 ✓）；
  * spawn 站：`field_ptr(task, .userdata)` + `store` ✓ 进 `task_init_insts` ✓ ⇒ **首次 actor 调用之前**已就位 ✓；
    **零尺寸跳过** ✓（`abiSizeSema > 0` 才发 ✓ —— `void` 与 `struct{}` 都落在这一支 ✓）。
* **std** ✓（`lib/std/ztask.zig`）：`userdata` 字段注释改为"`@spawn` 用类型默认值初始化 ✓ / 缺默认值 ⇒ 编译错 ✓ / 零尺寸不写 ✓"。

**钉子** ✓：

* `tests/userdata-default.zig` ✓：`marker: u32 = 0x5A5A5A5A` ✓；**首次 resume 之前**读头 ✓、挂起后 z_fn 内 `@task().userdata` 读 ✓
  两处都钉 ✓；标记值刻意**非零且非 `0xaa`** ✓ ⇒ 零填充或 Debug 毒填充都不可能蒙混 ✓（§1 探针已实测修前必红 ✗）；
* `tests-reject/rej-userdata-no-default.zig` ✓ ⇒ `error: missing struct field: marker` ✓；
* `tests-reject/rej-userdata-non-struct.zig` ✓（`ztask_traits = u32` ⇒ 自解释报错 ✓）—— 这条是 **guard 覆盖门逼出来的** ✓：
  第一次跑 reject 时它报 `GAP` ✓（新错误文本无钉子覆盖 ✓）⇒ 正是该项目纪律的用处 ✓。

**水线** ✓（本机 ✓）：`tests/` **496/496** ✓、`tests-reject/` **44/44 + 七关** ✓（注解 `45/45 mismatch=0` ✓、
守卫 `gaps=0 allowlisted=5` ✓、借用审计 `0 findings` ✓、ZIR 锁步 ✓、术语表 `stale=0` ✓、投递阶梯 ✓、派发形状 ✓）、
单测 **58/58** ✓、形状矩阵 **156/156** ✓。

**metrics Δ0** ✓（`frame_bytes` 8072 ✓ / `actor_insts` 14109 ✓ / `actor_blocks` 4201 ✓、max 112 ✓、align {8,16} ✓）
—— 口径说明 ✓：矩阵的 `actor_insts` 数的是 **actor 体** ✓，而新增的两条指令在 **caller 的 spawn 站** ✓ ⇒ 不在该口径内 ✓
（"矩阵 Δ0"与"确实多了一次头初始化"同时为真 ✓，不是互相抵消 ✓）。

**未做**（写于当时 ✓，**现已补齐 ✓**）：显式第 4 参（路线图 **A6** ✓ ⇒ 见 §5 ✓）；头/帧字段**初值审计** ✓
（`sessions/2026-09-20-head-frame-init-audit.md` ✓，其处置 F2/F3 也已落地 ✓）。

## 5. A6 落地记录：`@spawn` 可选第 4 参（2026-09-20 ✓，用户批准 ✓）

* **语法** ✓：`@spawn(alloc, f, args[, userdata])` ✓；省略 ≡ `.{ }` ✓（与 B7 的默认构造同一处 ✓）——
  `args`（实参元组 ✓）与 `userdata`（任务头数据 ✓）语义不同 ⇒ **不合并** ✓。
* **机制** ✓：`BuiltinFn.list["@spawn"].param_count = null` ✓（变参自校 ✓，先例 `@TypeOf` ✓）+ AstGen 的 `@spawn`
  分支**首行**校验 3..4 ✓ + **新 Zir 标记 `z_userdata_ty`** ✓（`un_node` 型 ✓，Sema 侧返回 `getZTaskInfo().meta_ty` ✓）
  做第 4 参的**结果位置** ✓ ⇒ 字面量直接成 traits 类型 ✓、省略字段取默认值 ✓、类型不符 = **实参自身**的强转错误 ✓
  ⇒ **无需**任何事后 `coerce` 检查 ✓；`Zir.Inst.ZSpawn` 载荷加 `userdata: Ref`（`.none` = 省略 ✓）+ `print_zir` 同步 ✓；
  Sema 只在有值时用它 ✓，否则走原有 `structInitEmpty` ✓。
* **为什么不用“先 `.rl = .none` 再 `coerce`”** ✗（曾这么设想 ✓，读码后推翻 ✓）：读 `Sema.structInitAnon` ✓ 发现无结果类型的 `.{…}`
  会落成 **reified 匿名结构类型** ✓，且全库**无** anon→named 的强转规则 ✓ ⇒ 那种方案下 `.{}` 与“省略字段默认值”都会坏 ✗；
  结果位置（marker ✓）是唯一能让字面量“直接成 traits 类型”的做法 ✓，也正是本仓 `@resume` 已在用的做法 ✓。
* **踩到的一处穷尽性** ✓：新增 Zir tag 会命中 `AstGen.addEnsureResult` 里的 `switch (zir_tags[…])` ✓（结果既非 void 也非 noreturn ⇒
  与 `z_task_ty`/`z_resume_arg_ty` 同组 ✓）—— 首次构建即失败 ✓，已补 ✓。
* **钉子** ✓：正例 `tests/spawn-userdata-arg.zig` ✓（字面量 ✓ / 空字面量默认值 ✓ / 命名值 ✓，三条路均**跨挂起**读回 ✓）；
  reject `rej-spawn-arity.zig` ✓、`rej-spawn-userdata-type.zig` ✓（实测文案带**根文件名限定**：`expected type '<case>.ztask_traits', found 'comptime_int'` ✓）。
* **水线** ✓（本机 ✓）：tests **498/498** ✓、reject **49/49 + 七关** ✓（守卫覆盖 `guards=31 covered=26 gaps=0` ✓ ——
  新错误文案被钉子当场覆盖 ✓）、单测 **58/58** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓）。
