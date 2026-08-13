# LLVM IR 协程原型验证报告

> 日期：2025-08-13
> 工具链：系统 LLVM 22.1.8（opt/llc/lli）
> 目标集成版本：zig 0.15.2（内置 LLVM 20.1.2）
> 目标：为 Zig 添加 suspend fn（多次暂停&恢复、零动态分配、无 yield 生成器）

## 结论速览

| 验证项 | 结果 | 文件 |
|---|---|---|
| 调用者提供存储 = 确定性零堆分配 | ✅ 汇编确认 0 处 malloc/free | `01-basic.ll` |
| 帧大小/对齐编译期回读（coro.size → 常量） | ✅ size=24, align=8 | `02-frame-size.ll` |
| 多挂起点 + 跨挂起 spill + coro.save 分离 | ✅ | `03-multi-suspend.ll` |
| await 父子帧 + final suspend + coro.done + 级联销毁 | ✅ | `04-await.ll` |
| await 的 awaiter 链（waiter 注册 + 完成时级联唤醒，Zig 0.9 模型） | ✅ | `05-waiter.ll` |
| 子帧作为父协程 local var 自动嵌套进父帧（帧链 = 逻辑栈） | ✅ | `06-nested.ll` |
| O2 下索引 switch 折叠为直接分支 | ✅（内联后零间接调用） | `01-basic.O2.ll` |

**总结论：用 switched-resume ABI + 前端提供帧存储，可以在纯 LLVM 基础设施上
实现"零动态分配、可多次暂停&恢复、可销毁"的 suspend fn。C++20 的
"强制 malloc + 玄学 HALO"完全来自其语言规范，不是 LLVM 的限制。**

## 实验 01：零分配基本模型

对应 Zig 语义：

```zig
suspend fn counter(start: i32, limit: i32) void {
    var i = start;
    while (i < limit) { log(i); suspend; i += 1; }
}
```

关键 IR 模式（就是将来 Zig LLVM 后端要生成的代码）：

```llvm
; ramp 签名: (ptr frame.storage, 参数...)
%id  = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
%hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)  ; ← 无 malloc
%sus = call i8 @llvm.coro.suspend(token none, i1 false)
switch i8 %sus, label %suspend.block [i8 0, label %resume; i8 1, label %destroy]
```

**发现**：
1. 本实验下 `coro.begin` 返回句柄 == 传入 storage（文档警告可能偏移，需按
   align 预留余量，Zig 的 @Frame 布局要留 slack）。
2. `coro.free` 在"前端从未分配"模式下**返回 storage 指针（非 null）**！
   所以 C++ 文档里 `free.mem != null 才 free` 的协议不适用——正确做法是
   Zig 前端根本不生成 free 调用。
3. destroy 分支（case 1）正确执行"模拟 defers"的清理代码。
4. 完成后 destroy 仍然合法且必要。

## 实验 02：帧大小回读（Zig comptime 核心难题）

`coro.size`/`coro.align` 在 CoroSplit 后折叠为常量：

```llvm
define i64 @counter.frame.size() {
entry:
  store i64 8, ptr @counter.align, align 4   ; coro.align → 8
  ret i64 24                                 ; coro.size → 24
}
```

**结论**：生成一个"尺寸函数"→ 跑 CoroSplit → 回读常量，即可让
`@Frame(T)` 成为编译期可知大小的值类型。这就是 Zig 0.10 路线，IR 层已验证可行。

帧布局示例（LLVM 自动构建，前端不关心）：

```llvm
%counter.ramp.Frame = type { ptr, ptr, i32, i32, i1 }
;  resume fn | destroy fn | limit spill | i spill | 挂起索引
```

## 实验 03：多挂起点 + coro.save

- 多个挂起点 → frame 里存挂起索引，resume/destroy 里 switch 跳回（LLVM 自动生成）。
- 跨挂起存活的局部变量自动 spill 进帧（无需前端做任何事）。
- `coro.save` 与 `coro.suspend` 分离：先让帧进入"可恢复"状态再注册回调——
  io_uring/epoll 场景（回调可能在 suspend 前触发 resume）必须用此模式。

## 实验 04：await 父子帧

对应 Zig 语义：

```zig
suspend fn parent(max: i32, out: *i32) void {
    const h = child(max, out);                  // async 调用: 跑到首个挂起点
    while (!h.done()) { resume h; suspend; }    // await
}
```

验证通过：
- `async 调用` = 调 ramp（同步跑到第一个挂起点），拿句柄。
- `await` = 循环 resume + `coro.done` 判断（**子协程需要 final suspend 才能用
  coro.done**——Zig 代码生成时要自动注入 final suspend）。
- 子帧句柄跨父挂起点存活 → 自动 spill 进父帧（`%parent.ramp.Frame` 含 child.hdl 槽）。
- 销毁父帧 → 父帧 cleanup 里 destroy 子帧 = **级联销毁**（Zig 帧生命周期语义的基础）。

```llvm
%child.ramp.Frame  = type { ptr, ptr, ptr, i32, i32, i1 }  ; 含 result.slot、i、max spill
%parent.ramp.Frame = type { ptr, ptr, ptr, i1 }            ; 含 child.hdl spill
```

## 实验 05：awaiter 链（await 的最终语义模型）

04 的驱动轮询是 pull 模型（最小验证原语）；**真正的 await 应该用 push 模型**：

```
parent await child:
  child.done() ? 直接读结果                        // 快路径
  : child.awaiter = parent_hdl; parent.suspend()   // 注册 waiter + 挂起
child 完成路径（前端生成）:
  跑 defers → awaiter != null ? resume(awaiter) → final suspend
事件循环: 回调 fire → resume(child)
```

验证通过（`05-waiter.ll`），运行时输出：

```
[child] produce i=0
[child] produce i=1
[child] produce i=2
[child] defers run        ← 完成：defers → 唤醒 waiter → final suspend
[parent] woken result=2   ← parent 被级联唤醒，读结果
[parent] defers run
```

关键结论：
- **完成后的 child 无需 destroy**（值类型帧的红利）：defers 已由自己跑完，
  帧内存归拥有者（父帧/调用者栈）。destroy 只用于"取消挂起中的帧"。
- child 在"运行中"唤醒 waiter 是合法的；waiter 的契约：只读 result、
  不 resume/destroy child。代价：嵌套调用（栈深 = 链深），平栈需要 async ABI 的 musttail。
- parent 在"注册 waiter → 挂起"窗口必须用 coro.save（防止注册窗口内被提前唤醒）。
- @Frame(f) 布局 = { LLVM frame buffer, awaiter, result, 前端状态 }：
  awaiter/result 是前端字段，在 buffer 之外，与 LLVM spill 不冲突。

## 实验 06：子帧自动嵌套进父帧（帧链 = 逻辑栈）

```zig
suspend fn parent() void {
    var cf: ChildFrame = .{...};     // 子帧 = 父协程的局部变量
    const h = child(&cf.buffer, ...);
    while (!h.done()) { resume h; suspend; }
    log("{}", cf.result);            // 挂起后继续使用 cf → 跨越挂起点
}
```

split 后铁证：

```llvm
%parent.ramp.Frame = type { ptr, ptr, ptr, i1, %ChildFrame }
;                           ↑ resume fn ↑ destroy fn ↑ child.hdl spill ↑ index ↑ 子帧整体嵌入
```

结论：
- callee 的帧内存 = caller 的 local var；该 local 跨越 caller 的挂起点存活
  → LLVM def-use 分析自动把整个子帧提升进父帧，**无需前端做任何事**。
- 父帧的 `coro.size` 会自动包含嵌套子帧的大小（总大小 = 编译期常量）。
- 驱动只持有根帧一个 handle；**整棵任务树只有一处内存**：
  生命周期闭合在普通函数内 → 栈上；事件循环后台任务 → 每任务一次 malloc。
- 限制：静态递归（A→B→A）会使帧大小 comptime 无限递归 → 需要语言层规则。

## 优化行为（对性能疑问的答复）

未内联时：resume = 经帧内函数指针间接调用 + 索引 switch（与 async ABI 存
resume 指针的方案开销同级）。

O2 内联后（帧不逃逸的常见情况）：**ramp 内联进调用者，帧直接落在调用者栈上，
索引 switch 折叠为直接分支，零间接调用**——"Avoiding Heap Allocations" 文档里
描述的效果（main 变成几条直行代码）实测复现。

## LLVM 版本差异（集成 zig 时必须注意）

| 项 | LLVM 20.1.2（zig 0.15.2） | LLVM 21+（本实验环境 22.1.8） |
|---|---|---|
| `coro.end` 返回类型 | `i1` | **`void`**（21 起变更，且语义措辞改为"此后不得访问帧"） |
| `coro.size`/`coro.align` | `.i32`/`.i64` 变体都存在 | 同左 |
| `coro.id` 参数 | `(i32 align, ptr, ptr, ptr)` | 同左 |
| 其余 switched intrinsic | 不变 | 不变 |

**集成时以 20.1.2 的实际行为为准**（用 zig 的 libLLVM 复验一遍原型 IR）。

## 遗留问题（Zig 侧设计，原型未覆盖）

1. `@Frame(T)` 布局：storage buffer 大小 = coro.size + align slack；
   Zig 自有的状态字段（awaiter 链、result 等）放在 buffer 之后，不与 LLVM spill 重叠。
2. 回读时机：Zig 需要"生成尺寸函数 → 跑 CoroSplit → 回读常量"的编译期机制
   （参考 Zig 0.10 实现）。
3. 帧生命周期规则：未完成帧离开作用域 = 编译错误 or 自动 destroy（跑 defers）？
4. 递归限制：值类型帧直接递归会无限嵌套（comptime 大小爆炸）→ 需要语言层规则。
5. defers/errdefer 在 suspend 点的语义（哪些 defer 跨挂起存活）。
6. 异常路径：Zig 无异常，`coro.end` 的 unwind 分支走简单路径即可。
7. debug info：DWARF 对协程帧的支持需要验证。

## 管道备忘（LLVM 22）

```bash
# 仅协程 pass（注意: 22 里 coro-early/coro-cleanup 是 module pass）
opt -passes='coro-early,cgscc(coro-split),function(coro-elide),coro-cleanup' -S in.ll -o out.ll
# 完整优化管道（default 管道已自动包含协程 pass）
opt -passes='default<O2>' -S in.ll -o out.ll
# 运行
lli out.ll
```
