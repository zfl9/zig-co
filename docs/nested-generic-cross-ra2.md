# nested-generic-cross 运行时崩溃 · 第二轮取证（V83 诊断结论）

> 在账唯一 bug（tests-bug/nested-generic-cross.zig）。
> 第一轮取证见 `handoff-20260829-nested-generic-ra.md`（V77-V79，崩链定位到
> memcpy rep movsb 源=0x30）。本轮（V83 会话）用最小复现矩阵 + gdb 逐层排除，
> **推翻两轮旧假设**（①"跨挂起/帧恢复"；②中途一度怀疑的"regalloc 省略 self
> 装载"——官方 genCall 对每个参数寄存器都显式装载，不存在该优化），
> 根因收敛为 **跨块活值 spill 被生成进 panic 死区**。本文档为终版结论。

## 1. Bug 档案

- 用例：`tests-bug/nested-generic-cross.zig`——z_fn 内
  `ArrayList(ArrayList(u8))` 嵌套容器，期望 42。
- 现象族：SIGSEGV（0x28/0x10/0x5a 随用例变体不同），崩点全部在
  `new_item_ptr.* = item` 或 `gpa.free(self.allocatedSlice())`。

## 2. 最小复现矩阵（关键：全部无 @yield）

| 变体 | 内容 | 结果 |
|---|---|---|
| 普通 fn + 嵌套容器 + defer | 同构代码 | ✅ 正常 |
| z_fn + 单嵌套容器（无 defer 对照） | 单 local | ✅ 正常 |
| z_fn + outer/inner 双容器 + append | 双 local | ❌ 崩 |
| z_fn + 双容器只 append inner | 崩在 defer deinit@0x5a | ❌ 崩 |
| z_fn + 双容器只 append outer | 崩在 defer deinit@0x10 | ❌ 崩 |

**结论：与跨挂起无关**——无 @yield 直接崩。必要条件 = z_fn 帧化 +
多容器 local + 帧槽链值（struct_field_ptr_index_N）跨块存活 + defer 展开。

## 3. 根因（铁证，nested-min-only-outer 全链取证）

```
AIR:
  %88 = block(u32, { %122 = cond_br(%121,
         cold { call integerOutOfBounds; unreach },   ← panic 块（then）
         { %125 = intcast(u32, %86); br(%88) }) })    ← 正常分支（else）
  %90 = call(deinit, [%11, %5])    ← defer inner.deinit；%11 = inner 帧槽链值

生成代码（objdump 实测）:
  1140bbc: cmp %rax,%rdx            ; %88 块边界检查
  1140bc4: jae 1140bdb              ; 正常路径跳过 panic
  1140bca: call integerOutOfBounds  ; panic（noreturn）
  1140bcf: lea 0x30(%rax),%rdx      ; ★ %11 的 spill：0x1e8(%rsp) ← inner 槽
  1140bd3: mov %rdx,0x1e8(%rsp)     ; ★ 在 panic 之后 = 死代码，永不执行！
  1140bdb: jmp 1140be0              ; 正常路径汇合点 —— 未经过 spill！
  1140be0: ...（intcast + 结果）
  1140bfa: mov 0x1e8(%rsp),%rax     ; defer 参数装载 ← 读未初始化栈槽
  1140c02: call deinit              ; self = 栈垃圾 0x10
  → free(0x10) → SIGSEGV@0x10
```

**gdb 实证**：
- spill 写入地址 `[0x7fffffffd4a8]`（then 分支 rsp 基准）与 defer 读取地址
  `[0x7fffffffd3c8]`（正常路径 rsp 基准）完全不同——读到 0x10。
- rsp 全程平衡（append call 前后一致）、job 仅进入一次、参数寄存器
  （self 走 rax 的 z_call 约定）在 outer.append 处装载正确且执行正确。
- 崩溃现场 saved rip=0x1140c07（return 路径 defer 副本），栈槽残留 0x10。

**机制**：%11（struct_field_ptr 长链值）作为跨 panic 检查块的活值，
CodeGen 为 defer 调用参数将其 spill 到栈槽；spill 指令被排进 panic call
（noreturn）之后的死区；正常路径从槽读到未初始化垃圾。

## 4. 触发条件（统一解释全部症状）

z_fn 内 **defer/收尾调用的参数依赖帧槽 ptr 链** + 链值**跨 panic 检查块**
（越界/溢出/intcast 边界检查）存活 → spill 进死区 → 读垃圾。
- only-inner/only-outer：defer deinit 的 self 读垃圾 → free 崩（0x5a/0x10）。
- double-append：同一族污染在更早调用点显形（outer.append 内部崩@0x28）。
- 普通 fn：同类值是简单 alloc ptr，spill 归属正确，不触发。

## 5. 修复方向

1. **定位 spill 的 emit 源头**：airCondBr（CodeGen.zig ~179252）块生成流程中，
   确认 0x1e8 写入由哪段 emit（候选：then 分支 genBodyBlock 尾部 /
   spillCallerPreservedRegs / restoreState 重物化）。
2. **修正块归属**：跨块活值 spill 必须生成在 cond_br 两个分支**之前**（或
   汇合点之前且两分支都可见的位置），绝不能落在 noreturn 调用之后。
3. **回归**：四个最小复现（double-append/only-outer/only-inner/原用例）
   + 双矩阵全量。

## 6. 排除项备查（本轮验证过的事实）

- 帧槽地址计算正确（outer=frame+0x18、inner=+0x30）；.rodata `.empty` 常量
  items.ptr=0xaa 是正常形态（len=0 从不访问，普通 fn 同）；alloc2 参数有效；
  @sizeOf(嵌套容器)=24 正确；append 的 self 走 rax（z_call 自定义约定）且
  outer.append 实际执行正确（返回后 outer={堆,1,5}）。
