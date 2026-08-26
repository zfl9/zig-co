# tests-fail 分类与清算计划（V65 起点）

> 2026-08-26。原则（用户定）：**架构限制的不做实现；其余全部要实现**，
> 尤其常用的 Zig 用语/构造式。原 13 个 = A 类 4 + B 类 7 + C 类 2；
> **V65 清算完成：B 组 7 个全部转正，余 A 守卫 4 + C 远期 2（tests-fail=6）**。

## A. 架构限制 / 语言边界 —— 永久 expect-fail（4 个）

守卫测试：验证编译器**正确优雅拒绝**，报错信息已精准，无需动。

| 用例 | 拒绝理由 | 报错质量 |
|---|---|---|
| fail-zfn-recursive | z_call 自身 → 帧类型内嵌自身（children union）= 无限递归类型 | ✓ 精准点名函数 |
| fail-spawn-not-zfn | @spawn 目标必须是 z_fn（无帧类型） | ✓ |
| fail-task-in-plain-fn | @task 仅限 z_fn | ✓ |
| fail-yield-in-plain-fn | @yield 仅限 z_fn | ✓ |

间接递归环也走 recursive 同款兜底诊断。

## B. 近期待实现 —— ✅ 全部完成（V65：B2×2 + B1×1 + B3×4 共 7 个转正）

原三组机制缺口：

### ✅ B1 纯值链跨挂起搬运（1 个）——V65 已转正
- **shadowed-const-cross**（tests/）：根治=跨段检查新增「纯值链搬运」：
  zAirPureRecomputable（AIR 算术/比较/位运算白名单）+ zPureChainReplayable
  （ZIR 操作数闭包=参数/常量/帧槽指针，遇 call/load/未知即拒）→ 登记定义
  指令后**立即在当前段重算**并经 zCheckCrossSegmentUse 返回替换值——
  消费者当场拿到活值。z_cur_block 字段补齐 resolveInst 链路缺失的块上下文。
- 教训：首版只登记不重算、靠消费者连带登记补救 → stale 值漏网
  （ZFN dead-track block）；立即重算是正解。

### ✅ B2 复合形态 z_call 结果提升（2 个）——V65 已转正
- **block-multi-zcall-result**（tests/）：根治=①值块登记判据从单维
  「无挂起子树」改为 zBlockReplaySafe（子树每个 call 都已在重载表且无裸
  suspend_block → 重放安全）；②重放期已提升 call 短路（zReplayPromotedCall：
  直接用边界重载的段内新鲜 load，不重新生成调用=双执行根治）。
- **catch-errswitch-cross**（tests/）：根治=zCallResultTy 扩展认识
  switch_block_err_union 包装（操作数=z_call → local 类型=错误联合载荷），
  推断提升照常走 locals 槽机制。

### ✅ B3 locals 可提升类型集扩展（4 个）——V65 已全部转正
四例根治分三路，全部复用「声明期/分析期同函数同判据」的槽对齐原则：
- **taggedunion-local-cross**（tests/）：zStaticInitTy 新增 `.struct_init`
  臂（向前窗口找 validate_struct_init_ty 取类型表达式）与 `.array_init`
  臂（MultiOp 布局 args[0]=类型 ref）→ 推断分配 `var s = St{...}` /
  `var g = [_]P{...}` 提升进帧。
- **structarray-elem-cross**（tests/）：跨段检查新增「帧根指针链搬运」：
  zChainRooted（AIR 链根化检查）+ zCollectChainPath（ZIR 链收集）+
  zReplayNow（登记+立即重算，链中间指令一并刷新）；load 快照语义保护=
  zUserStoreBetween（定义点至今无用户 store，框架 reload 区间经
  z_seg_ranges 跳过）。
- **arraylist-local-cross + locals-generic**（tests/）：zirTypeInstLazy 的
  block_comptime 臂遇 call/field_call 结果时官方机制执行子体
  （makeSubBlock+resolveInlineBody，全 comptime 零运行时 AIR）取类型值
  ——Box(u32)/std.ArrayList(u32) 等泛型实例化类型进帧。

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

✅ B 组 7 个全部转正完毕（B2→B1→B3）。剩余：A 类永久守卫 4 +
C 类远期 2（spawn 期单态化，单独立项）。可选后续：报错质量统一打磨。

## 进度台账
- V65-B2 ✅ block-multi-zcall-result、catch-errswitch-cross（9380050a）
- V65-B1 ✅ shadowed-const-cross（9ae6ef11）
- V65-B3 ✅ taggedunion-local-cross、structarray-elem-cross、
  arraylist-local-cross、locals-generic（本节）
