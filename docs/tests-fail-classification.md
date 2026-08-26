# tests-fail 分类与清算计划（V65 起点）

> 2026-08-26。原则（用户定）：**架构限制的不做实现；其余全部要实现**，
> 尤其常用的 Zig 用语/构造式。当前 13 个用例 = A 类 4 + B 类 7 + C 类 2。

## A. 架构限制 / 语言边界 —— 永久 expect-fail（4 个）

守卫测试：验证编译器**正确优雅拒绝**，报错信息已精准，无需动。

| 用例 | 拒绝理由 | 报错质量 |
|---|---|---|
| fail-zfn-recursive | z_call 自身 → 帧类型内嵌自身（children union）= 无限递归类型 | ✓ 精准点名函数 |
| fail-spawn-not-zfn | @spawn 目标必须是 z_fn（无帧类型） | ✓ |
| fail-task-in-plain-fn | @task 仅限 z_fn | ✓ |
| fail-yield-in-plain-fn | @yield 仅限 z_fn | ✓ |

间接递归环也走 recursive 同款兜底诊断。

## B. 待实现 —— 近期（7 个，全是常用构造式）

按机制缺口分三组，每组一个改造点：

### B1 纯值链跨挂起提升（1 个）
- **fail-shadowed-const-cross**：`const w = v + 10` 纯计算 const 跨挂起。
  M2.5 只提升了「z_call 直接结果」；普通纯值链（add/sub 等，无调用）
  尚未纳入 promote 扫描。现报错：`air %22 add_safe would be lost`。
  方向：scanZCallPromotions 的候选集从「call」扩到「纯值指令闭包」，
  或分析期对这些 const 补帧槽。

### B2 复合形态 z_call 结果提升（2 个）
- **fail-block-multi-zcall-result**：`if (c) z_call a() else z_call b()`
  两分支 merge 出的 block 结果。报错建议 "use a z_call result"——
  它本身就是 z_call 结果，**建议自相矛盾**。
- **fail-catch-errswitch-cross**：`z_call maybe(n) catch |e| switch(e){...}`。
  报错一边说 "error unions lift into the frame" 一边拒绝其 catch 结果，
  **自相矛盾**。
- 共同方向：PCandidate 识别从「裸 call inst」扩到 block_result /
  catch_wrap / errswitch 包装形态，提升槽记录包装前驱。

### B3 locals 可提升类型集扩展（4 个）
- **fail-taggedunion-local-cross**：tagged union 整体赋值 + switch。
  union 不在提升类型集（消息如实列出支持集，但 union 缺席）。
- **fail-structarray-elem-cross**：`grid[0].x += z_call leaf(10)` 数组
  元素字段级更新跨挂起（elem_ptr/load 链）。
- **fail-arraylist-local-cross**：`var list: std.ArrayList(u32)` 显式
  类型仍被判丢——**泛型实例化类型**不在惰性解算集（phase2 降级）。
- **fail-locals-generic**：`var b: Box(u32)` 同上根因。
- 共同方向：①union 进帧布局类型集；②elem_ptr 字段链提升；
  ③泛型实例化类型的惰性解补全（call 指令入惰性集）或 spawn 期单态化
  后按具体类型布局。

## C. 待实现 —— 远期，需 spawn 期单态化（2 个）

- **fail-zfn-comptime-param**：comptime 值参数。可行路径：@spawn 实参
  处取 comptime 值做单态化键，重入点查表回填。
- **fail-zfn-generic-param**：泛型 z_fn（type 参数）。Zig 最常用构造之一，
  最终必须支持；依赖同一套 spawn 期单态化基建，工程量大单独立项。
- 当前均为前置拦截 + 友好消息（消息质量 ✓），不会崩溃。

## 附：报错质量问题清单（本轮审查发现，随各组实现一并修）

1. **建议与事实矛盾**（最伤人）：`var list: std.ArrayList(u32)` /
   `var b: Box(u32)` 已是显式类型绑定，仍被建议 "bind it to an
   explicit-typed variable"——应对泛型实例化类型给出专门说明。
2. **"use a z_call result" 对 block/catch 内的 z_call 结果无效**——
   建议 2 例自相矛盾。
3. **位置漂移**：B 组多数报错指到 fn 头（如 4:1）而非真实跨挂起点/
   声明行，定位成本高。应携带 decl 与 use 双坐标。
4. catch-errswitch 的消息模板与判定逻辑脱节（说 error unions 可提升
   却拒绝 catch 结果）。

## 清算顺序建议

B2（2 个，复用 M2.5 提升基建，改动面小）→ B1（纯值链）→ B3（类型集，
union→元素链→泛型解算）→ 报错质量统一打磨 → C 类单独立项。
每转正一个：移入 tests/ 并在本档登记。
