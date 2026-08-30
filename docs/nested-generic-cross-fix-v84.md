# nested-generic-cross 运行时崩溃——根因终审与修复决策（V84）

> 状态：根因已钉死，修复方案已定（方案 D），实施中。
> 前序：`nested-generic-cross-ra2.md`（第二轮取证，其中"panic 死区 spill"结论已被本轮推翻）。

## 1. Bug 现象

`tests-bug/nested-generic-cross.zig`（ArrayList 嵌套容器 + defer + try）运行时 SIGSEGV。
最小复现矩阵（`tests-probe/nested-generic-cross/`，全部无 yield）：

| 用例 | 现象 |
|---|---|
| nested-min-nopanic | 崩 @0x30（inner.deinit 的 free 垃圾 self） |
| nested-min-only-outer | 崩 @0x10 |
| nested-min-only-inner | 崩 @0x5a |
| nested-min-double-append | 崩 @0x28 |
| nested-min-nodefer（去 defer 保留 panic 块） | ✅ 正常 |

关键隔离结论：**defer 展开的跨块消费 + try/cond_br 块结构**即触发；panic 检查块非必要条件。

## 2. 根因终审（铁证链）

### 2.1 历史错误结论的推翻

- deepseek「regalloc 省略 self 的 mov」：错。genCall 无此优化，gdb 的 rdi 观察是寄存器残留。
- deepseek「传递给 z_fn 的 frame/task 是栈地址（bug）」：错。gdb 实测 job 入口：
  `rdx=0x7ffff7fc0018`（task 堆块 0x7ffff7fc0000 内偏移 0x18）= frame 参数，入口
  `mov %rdx,0x48(%rsp)` 存入专用槽（z_arg1_slot）。**@spawn 堆分配正确**。
  deepseek 观察到的栈地址（rsi=0x7fffffffd718）是运行时 trampoline 的残留寄存器，
  入口代码不消费。
- 「panic 块是必要条件」：错（D2 隔离实验推翻，见上表）。

### 2.2 崩溃机制（100% 铁证，tracking log + 插桩）

以 job 的 `%11 = struct_field_ptr_index_1(*ArrayList(u8), %9)`（inner 地址）为例：

```
birth      {long=none,        short=rax+0x30}   RZ-TMPFINISH 铁证
           ——init 规则：寄存器类形态 long=none；rax 基址=frame（堆）
spill      {long=槽24, short=槽24}               append call 前 V78 兜底，正确落槽
die        {long=槽24, short=dead}               错误分支 defer 用完
liveOut    {long=rax+0x30, short=dead}           ★ 污染源（CodeGen.zig:854 附近）
           ——ret 指令出口簿记：if (long == .none) long = short
           ——把易失寄存器形态提升为"持久位"
resurrect  {long=none, short=rax+0x30}           ★ 引爆点（try 块边界 restoreState）
           ——reuseFrame: else => |long| long，无条件恢复寄存器形态
spill      从 rax+0x30 重算 → 槽36=垃圾          成功续体 deinit 前（rax 已被 append
                                                 返回值 clobber 为 0）→ lea 0x30(0)=0x30
                                                 → free(0x10) → SIGSEGV
```

交互毒化的两个官方簿记写点：
1. **liveOut**（`airRet` 的出口处理）：`if (tracking.long == .none) tracking.long = tracking.short;`
   对 `register_offset` 形态把易失寄存器形态提升为 long；
2. **resurrect**（restoreState 的分支汇合）：`reuseFrame` 的 `else => |long| long` 无条件
   把 long 写回 short——恢复的是**形态**而非物理寄存器内容。

### 2.3 为什么普通 fn 不踩

- 普通 fn 的 locals 地址 = 本帧栈槽：官方生成 `lea_frame` 形态（`lea 0x80(%rsp)`，
  栈指针相对），**无寄存器依赖**，resurrect 复活它无害——同构 plain fn 实测正常
  （`plain-fn-try-defer.zig` → `ok plain: 7`）。
- z_fn 的 locals 在 z_frame（task 堆内存，@spawn 分配）：地址算式是**运行时指针算术**，
  形态= `register_offset{rax}`，基址寄存器被分支体内 call clobber 后形态失效。
- 官方普通 fn 中「long=none 的 register_offset 跨块活值」极罕见（本例是 z_fn 机制
  特有的 birth 形态），故官方从未暴露此交互。

## 3. 修复方案决策

| 方案 | 内容 | 评价 |
|---|---|---|
| A | resurrect 引爆点修（寄存器形态不复活） | liveOut 污染后 long 也是易失形态，需 B 配合；触碰官方通用语义，风险高 |
| B | liveOut 污染源修（跳过寄存器形态提升） | 单独不彻底：long=none 时 resurrect 得 none→消费方 UB |
| C | AIR 语义重算（resurrect 时重新派生 field_ptr 链） | 最治本但改动大，短期风险最高 |
| **D（选定）** | **块边界强制落槽**：把 V78 兜底（spillCallerPreservedRegs 扫描）从「call 前」推广到「块边界前」 | 复用现成扫描；不碰官方通用簿记；复活形态恒为槽；符合单遍架构 |

**方案 D 原理**：块边界（airCondBr 的 saveState 前、airLabel 的 resume 入口）在位置
语义上等价于一次隐式 call——边界前对 short 为 caller-saved 寄存器形态的活值执行
spill+trackSpill，使快照/复活处理的形态恒为 `load_frame`（栈槽引用，永不失效）。
分支体内随便 clobber，复活后消费点 `mov 槽,%reg` 恒正确。

不选「只针对 zframe 派生链识别」的窄方案：通用规则自动覆盖 z_fn 场景，无需链传播
分析，且消灭的是「寄存器形态跨块」这一整类问题。

## 4. 性能论证

- 只动 caller-saved（rax/rcx/rsi/rdx/r8-r11）形态；callee-saved 中的跨块值不动。
- 受影响值本就极少（典型 z_fn 1-3 个地址类值），且 V78 已在 call 前做过同样 spill——
  方案 D 只是把这些 store 提前到块边界，非翻倍新增。
- 地址类值消费频率低（defer/方法调用参数装载点各 1 次 load）。
- 编译期：扫描复用 V78 逻辑，O(活值数)。

## 5. 实施要点

- 注入点：`airCondBr`（`saveState()` 之前）+ `airLabel`（resume 入口、entry 快照恢复前）。
- 动作：复用/提取 `spillCallerPreservedRegs` 的 V78 全量扫描语义（仅 caller-saved）。
- 现场注释说明与 V78 的关系（同一兜底的两个触发时机）。
- 不改 resurrect/reuseFrame/liveOut 官方逻辑本身。

## 6. 验证计划

1. 四个最小复现转绿（nopanic/only-outer/only-inner/double-append）+ nodefer 不回归。
2. 原用例 `tests-bug/nested-generic-cross.zig`。
3. 双矩阵全量（机制改动，按 conventions §2 跑全量）。
4. 通过后移除本轮诊断插桩（RZ-RES-ENTRY / RZ-LIVEOUT-WRITE / RZ-TMPFINISH，
   CodeGen.zig 三处），重编复验。

## 7. 取证产物索引

- 插桩日志：`work/tmp/tracking-d2d.log`（含 RZ- 三类打印，531816 行）
- gdb 脚本：`tests-probe/nested-generic-cross/*.gdb`、`work/tmp/frame-addr-probe.gdb`
- 对照实验：`work/tmp/plain-fn-try-defer.zig`（普通 fn 同构正常）、
  `tests-probe/nested-generic-cross/nested-min-*.{zig,bin}`
- AIR dump：`work/tmp/air-d2.log`（job=89 条指令，相对编号）
