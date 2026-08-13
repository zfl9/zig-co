# Zig suspend fn 设计文档：思路与核心算法

> 目标：为 zig 0.15.2 添加 async/await 支持（多次暂停&恢复的 suspend fn，
> 零动态分配，值类型帧，帧布局最小化，全后端可用）。
> 本文只讲**设计思路与核心算法**；AIR 指令清单、Sema 细节等实现规格另行成文。

## 1. 设计思路

### 1.1 需求定义

```zig
suspend fn worker(id: u32) void {
    for (0..10) |i| {
        step(id, i);
        suspend;                        // 暂停点：控制权交还给驱动
    }
}

suspend fn caller() void {
    var f: @Frame(worker) = worker(42); // async 调用：帧是值类型，零分配
    while (!f.done()) resume &f;        // 手动驱动
    // 或者走 await 链（见 2.4）
}
```

硬约束：① 帧是值类型（`@sizeOf(@Frame(f))` comptime 可知，放栈上/结构体里由用户决定）；② 无隐藏堆分配；③ 支持挂起中销毁（跑 defers）；④ 帧布局尽量小；⑤ 所有后端（LLVM + native）可用。

### 1.2 路线决策：帧布局前端化（三条历史证据收敛）

| 证据 | 结论 |
|---|---|
| LLVM switched ABI：`coro.size` 在 CoroSplit 后才是常量，sema 阶段不可得 | comptime 帧大小 ⇒ 回读 hack（架构逆流）；C++20/Zig 0.4.0 因此只能运行时分配 |
| retcon ABI：buffer 不足时**静默堆分配**，布局跨挂起点不稳定；async ABI：size 官方回写但循环依赖依旧 + 无 destroy + CPS 自建 | LLVM 三种 ABI 无一适配值类型帧 |
| Zig 0.5–0.10 stage1（`resume_index` 状态机，生产 4 年）+ GCC 10–16（前端 `morph_fn_to_coro` 构建帧 struct） | **前端自建帧布局是行业收敛形态** |

**决策：在 AIR 层做自研状态机 lowering**——帧是 Sema 构建的普通 struct（大小天然 comptime），函数体切分为"段 + 分发器"，全部是普通指令（switch/load/store/call），一份 lowering 全后端共享，零 LLVM 版本耦合。

### 1.3 总体架构

```
Sema: 构建帧类型（普通 struct）→ 生成带 suspend 标记的 AIR
  ↓ 新增 AIR→AIR pass（coroutine lowering，全后端共享）
切段 + 帧槽分配(spill/reload) + 分发器构建 → 普通 AIR
  ↓ 既有管线
LLVM / x86_64 / aarch64 / ... 后端（零协程特殊支持）
```

运行时**零运行时库**：所有帧操作内联为普通指令序列。帧链（子帧嵌父帧）= 逻辑栈。

## 2. 核心算法

### 2.1 帧布局

```zig
// Sema 为每个 suspend fn f 生成：
const Frame = struct {
    // ① 索引：偶数 2k=在挂起点 k 恢复，奇数 2k+1=在挂起点 k 销毁，全1=已完成
    index: IndexInt,
    // ② await 链（见 2.4）
    awaiter: ?*FrameHeader,        // 通用帧头指针（类型擦除的最小单位）
    // ③ 返回值槽（RLS）：无返回值时整个字段省略
    result_loc: ?*ReturnType,
    // ④ 跨挂起存活的局部变量（一期=全部 locals，二期=liveness 筛选）
    locals: LocalsStruct,
};
```

**IndexInt 选择算法**（挂起点数 n comptime 已知）：

```
N = 2n + 2                       // 偶数/奇数各 n 个 + 已完成 + 未挂起哨兵
IndexInt = N ≤ 2^8  ? u8 :
           N ≤ 2^16 ? u16 : u32
```

**逐字段依据**：
- 无 fn_ptr：`@Frame(f)` 类型静态已知，resume/destroy 直接调用已知函数（stage1 的 fn_ptr 和 GCC 的 `_Coro_resume_fn` 都是为类型擦除 handle 服务的；将来要 `AnyFrame` 时用独立包装类型，不摊给每个帧）；
- 无 destroy 函数指针：**奇偶复用**（GCC 方案）——destroy = `index |= 1` 后进同一个分发器，见 2.2；
- index 按需定宽（stage1 用 usize 是浪费；GCC 用 u16）；
- result_loc 用指针而非内嵌值（大返回值省得多；Zig RLS 天然契合）；
- locals 是帧大小的主要杠杆（见 2.7）。

**大小对比**（1 个 i32 局部、3 个挂起点、void 返回）：

| 方案 | 帧大小 |
|---|---|
| Zig stage1（fn_ptr+usize 索引+awaiter+全 locals） | ≈ 40 字节 |
| 本方案（u8 索引+awaiter+locals） | ≈ 16 字节 |

### 2.2 函数切分：状态机构建（核心变换）

输入：函数 AIR + 挂起点集合 `S = {s_1..s_n}`。算法：

```
1. 以挂起点为边界把函数体切成 n+1 个"段"：
   seg_0 = [入口, s_1)；seg_k = [s_k, s_{k+1})；seg_n = [s_n, 出口]
2. 构建分发器（actor）函数（帧指针为唯一参数）：
   actor(f):
     switch (f.index):
       全1          → @panic("resume 已完成的帧")      // 安全模式断言
       NOT_SUSPENDED → @panic("resume 未挂起的帧")
       2k   → 段 k 的恢复代码      // 从挂起点 k 继续正常流程
       2k+1 → 段 k 的清理代码      // 该挂起点作用域的 defer 链（逆序）
3. ramp（对外入口）：
   初始化 index → 执行 seg_0 → 到挂起点则 ret（返回帧），到出口则标记完成
```

每个挂起点的代码序列（AIR 模板）：

```
store f.index = 2k            // ① 先标记"下次从这里恢复"
ret                           // ② 控制权交还调用者（段边界）
```

段 k 内部所有跨段存活的 SSA 值 → 帧槽 spill/reload（见 2.7）。

**对外操作序列**：

```zig
fn resume(f: *Frame) void { actor(f); }                    // 直调，无间接
fn destroy(f: *Frame) void { f.index |= 1; actor(f); }     // 奇数 → 清理路径
fn done(f: *Frame) bool { return f.index == ALL_ONES; }    // 一次比较
```

与 stage1/GCC 的对应：stage1 = 每挂起点 3 分支 switch + 独立 destroy 函数；GCC = 奇偶编号 + 共享 actor（本方案取 GCC 的紧凑性，保留 stage1 的安全断言）。

### 2.3 挂起中销毁：defers 逆序执行

段 k 的清理代码（奇数 case 2k+1）= 该挂起点作用域内所有 defers 的逆序执行 + 递归销毁该作用域内存活的子帧（级联，见 2.6）。语言规则（拟）：

```zig
suspend fn f() void {
    defer log("A");                  // 作用域覆盖 suspend
    while (cond) {
        defer log("B");              // 该挂起点作用域内的 defer
        suspend;                     // ← destroy 时执行 B、A（逆序）
    }
}
```

### 2.4 await：awaiter 链（stage1 协议的直译）

```zig
fn await(f: *Frame(T)) T {
    if (f.done()) return f.result_loc.*;          // 快路径
    // 慢路径：把自己注册为 f 的 waiter
    current.index = RESUME_AT_AWAIT;              // 本帧先可恢复
    f.result_loc = &result_slot;                  // 结果写入位置（RLS）
    const prev = atomicXchg(&f.awaiter, current); // ★ 原子注册（三态）
    switch (prev) {
        null      => suspend_current();           // 挂起自己，等 f 唤醒
        ALL_ONES  => return f.result_loc.*;       // f 恰已完成 → 无竞态
        else      => @panic("double await");      // 单 waiter 规则
    }
}
```

三态 awaiter 字段：`null`（无人等待）/`ALL_ONES`（已完成）/ 帧指针（waiter）。原子 xchg 同时解决"注册窗口内被提前完成"的竞态（stage1 生产验证 4 年；比 `coro.save` 更彻底）。

### 2.5 完成与级联唤醒

```zig
// 段 n（自然完成）：
run_defers_in_scope();                            // 语言级清理
const w = atomicXor(&f.awaiter, ALL_ONES);        // 标记完成，取回 waiter
f.index = ALL_ONES;
if (w != null) resume(w);                         // ★ 级联唤醒（stage1 用尾调用）
```

唤醒是嵌套调用（栈深 = 链深）——switched 风格的固有代价；如需平栈，二期可加 best-effort tail call（stage1 正是这么做的：locals 已 spill，tail call 安全）。

### 2.6 帧生命周期与级联销毁

- 值类型帧**禁止复制**（子帧的 awaiter 可能指向父帧内部，memcpy 会破坏）；传递一律取指针。
- 规则（拟）：帧离开作用域时若未完成 → **自动 destroy**（跑 defers，级联销毁子帧）；或一期先报编译错误，二期再上自动 destroy。
- 级联：destroy(f) 的奇数路径在跑完 defers 后，对 locals 里所有未完成的子帧递归 destroy。

### 2.7 spill 决策（帧最小化的核心算法）

一期：**全量 locals 进帧**（stage1 策略——简单正确）；二期精化：

```
输入：AIR CFG + 挂起点集合
1. 对每个局部变量 v，计算活跃区间；
2. v 的活跃区间跨越任一挂起点 ⇒ 帧槽；
3. 否则留普通栈槽（挂起期间栈帧死亡，但 v 也死亡，安全）。
```

实现落点：**复用 Zig 0.15.2 现役的 `src/Liveness.zig`**，扩展"跨挂起活跃"判定。GCC 阶段 B 的"只捕获跨挂起存活的局部变量"正是同一算法（GCC 还豁免编译期临时量）。

### 2.8 递归检测

帧大小 comptime 递归（A 嵌 B 嵌 A）⇒ Sema 检测帧类型依赖环，报错并建议显式指针间接（`*@Frame`）。stage1 有同类限制。

## 3. 分期实施

| 阶段 | 内容 | 依据 |
|---|---|---|
| 1 | 语法 + Sema 帧类型 + AIR lowering（全量 locals）+ LLVM 后端 + 手动驱动（resume/destroy/done） | stage1 图纸 |
| 2 | liveness 筛选（Liveness.zig 扩展）+ native 后端 + 自动 destroy + await 链完整语义 | GCC 阶段 B |
| 3 | AnyFrame 类型擦除、事件循环库（epoll/io_uring）、尾调用平栈、errdefer 语义定型 | 0.6.0 std.event |

## 4. 参考实现指针

| 主题 | 位置 |
|---|---|
| 帧布局/resume 索引分发 | `ref/zig-0.10.1/stage1_codegen.cpp`（gen_suspend_begin、帧结构布局注释 [fn_frame_struct_layout]） |
| awaiter 原子协议 | 同上 `ir_render_await` / `gen_async_return` |
| 帧大小常量 | 同上 `gen_frame_size`（prefix data） |
| spill 决策 | `ref/zig-0.10.1/stage1_ir.cpp`（ir_build_spill_begin_gen） |
| GCC 奇偶分发/u16 索引/阶段 B 捕获 | `ref/gcc/coroutines.cc.gcc16`（morph_fn_to_coro、build_actor_fn 2627 行分发器） |
| LLVM ABI 对照 | `docs/llvm/Coroutines-20.x.rst` + `docs/llvm/proto/01..06`（语义验证原型） |

## 5. 开放问题

1. errdefer 是否属于 destroy 路径（"取消"是否算错误）？
2. 帧离开作用域未完成：编译错误 vs 自动 destroy？
3. awaiter 字段能否按"永不被 await"的逃逸分析省略？
4. suspend 表达式的值语义（`const x = suspend f()` 之类语法形态）。
