# 交接文档 · V68 struct 字段快照（2026-08-27 早晨）

> 公司侧接续：家目录已实施 V68 五处修改并构建成功（stage3/bin/zig 0.15.3，
> 00:50 BUILD_DONE），但**行为未达终态**——守卫 field 形态已生效（静默错值
> 9009 → 优雅拒绝），提升未生效（未到 5009），匿名 struct 崩溃未修（根因已
> 定位）。**工作区修改未提交**，本文档随收纳用例 + Sema.zig 修改一起 commit。

## 提交链

- … → 512af9a9（V67 快照提升，HEAD，已 push）
- 工作区：Sema.zig（V68 五处修改 + 早前 alloc 臂崩溃修复）+ 本次收纳
  （tests-fail/fail-snapshot-field-mid-mutation.zig、tests-bug/README +
  fail-snapshot-field-anon-crash.zig、docs/handoff 本文件）

## V68 背景

V67 快照提升表只覆盖 `elem_val_node`/`load` 形态。`const v = s.x`（字段快照读）
暴露两个问题：

1. **具名 struct**（Pair，可提升）：`const v = s.x; s.x = 9; @yield(); return
   v*1000+s.x` → **静默错值 9009**（期望 5009）——field_val 既不提升也不守卫，
   边界重放读到改后值。
2. **匿名 struct local**（声明期类型不可解，不提升）：`var s = struct{...}{...}`
   + 快照读 + 跨段 → **link 段 panic "symbol 1939 but not allocated!"**
   （rc=134）——重放 field_val 引用已弃栈 alloc → AIR 损坏。

## V68 已实施修改（Sema.zig，构建成功）

1. **zChainRootKind / zChainStackLocalRoot**：起始下潜加 `.struct_field_val`
   （ty_pl + StructField{struct_operand}，与 struct_field_ptr 同构）；链中 case
   合并 `.struct_field_ptr, .struct_field_val`。
2. **zDependentSnapshotDirty**：cur_tag 判定加 `.struct_field_val`；`rk ==
   .stack_local` → `return true`（未提升 local 的跨段值：拒绝防崩）。
3. **zAirOperandRefs**：加 `.struct_field_val`（struct_operand 边，store 下游
   BFS 判定用）。
4. **scanZCallPromotions validate_const 臂**：xtag 加 `.field_val`（ZIR 无
   field_val_node，只有 field_val！），Field extra 取 lhs + field_name_start →
   getOrPutString intern 字段名 → struct 字段类型查询（zigTypeTag==struct →
   typeToStruct → nameIndex → field_types.get，len 防御）→ 入 snaps 槽。
5. **zReplaySnapshotRead**：tag 判定加 `.field_val`。

## 实测结果（fresh cache 双探针）

| 探针 | 形态 | V67 旧行为 | V68 当前 | 期望终态 |
|---|---|---|---|---|
| fld-ok.zig | 具名 Pair 有写 | 9009 静默错值 | **rc=1 优雅拒绝**（snapshot violation 消息）| 5009（提升）|
| fld-anon-mut.zig | 匿名 struct 有写 | link 崩 rc=134 | **link 崩 rc=134**（未修）| 优雅拒绝（终态，不可提升）|

- ✅ **守卫生效**：具名 Pair 由静默错值变优雅拒绝（V66.5 消息文本）——field_val
  形态识别 + dirty 判定链路打通。
- ❌ **提升未生效**：具名 Pair 仍走守卫拒绝，未达 5009。**待查**：validate_const
  目标是否 field_val 直链（AstGen 可能有 as/coerce 包装）？fname getOrPutString
  或 nameIndex 查询是否失败？（建议插桩：V68SCAN 打印 xtag/fname/idx 三值）
- ❌ **匿名 struct 仍崩**：**根因已定位**——`var s` 的 AIR tag 是 **`.alloc_mut`**
  （Sema.zig:2956 zirAllocMut dispatch），而 zChainRootKind/zChainStackLocalRoot
  的栈 local 识别只 switch `.alloc`（:4467/:4679 附近）→ 未提升 alloc 链判定
  `.none` → 守卫放行 → 重放崩。修复：两函数 `.alloc` case 扩为
  `.alloc, .alloc_mut, .alloc_inferred_mut`（查 Air.zig alloc 家族 tag 全集）。

## 探针收纳（本 commit）

- `tests-fail/fail-snapshot-field-mid-mutation.zig`：具名 Pair 有写 → 当前优雅
  拒绝（expect-fail ✓ 语义正确）；目标 5009 后转正回 tests/。
- `tests-bug/fail-snapshot-field-anon-crash.zig`：匿名 struct 有写 → 崩溃复现
  （tests-bug 在账 1 项，README 已更新根因 + 修复指引）；修复后移入
  tests-fail/（匿名 struct 拒绝是终态）。
- /tmp/zig-co/fld-*.zig 探针：已转正收纳，可清（按 /tmp 纪律）。

## 下一步（公司侧）

1. **修匿名崩**（10 分钟级）：zChainRootKind/zChainStackLocalRoot 的 alloc 家族
   识别 → 验证 fld-anon 探针 rc=1 优雅拒绝 → fail-snapshot-field-anon-crash
   移 tests-fail/。
2. **查提升未生效**（插桩 V68SCAN 打印 xtag/fname/idx；或先 dump-zir 看
   `const v = s.x` 的 validate_const 目标形态）→ 打通后 fail-snapshot-field-
   mid-mutation 转正 tests/（断言 5009，头注释改 V68 语义）。
3. 全量矩阵（tests/ 145 + tests-fail/ 7 + tests-bug/ 1，双后端）。
4. tests-fail 语义复述：A 组 4（spawn-not-zfn/task-in-plain-fn/yield-in-plain-fn/
   zfn-recursive）+ C 组 2（comptime-param/generic-param）+ 新 1
   （snapshot-field-mid-mutation）= 7。
