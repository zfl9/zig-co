# tests-bug/ —— 已确认 bug 的固化复现（run-all.sh 不扫描本目录）

本目录收录**当前行为错误**（编译器崩溃 / 运行期错值）的测试用例。它们既不是
预期拒绝（→ `tests-fail/`），也不是已通过（→ `tests/`），而是待修复的 bug 铁证。
修复后应将对应用例移入 `tests/` 并补严格断言。

> 注意：panic 路径存在固有线程池竞态，崩溃类用例本地复现 rc 可能是 134 或 124
> （超时），均属同一 panic。

## 当前状态（V70）：**1 项在账**（p14 独立 link bug）

### struct-method-call-link-crash（V69 发现，未修，独立 bug）

- **现象**：方法调用 `c.get()` 形态 z_fn 跨挂起 → link 段 panic
  `assert(name.len > 0)`（ZigObject.zig:~L845），symbol 名空的独立路径。
  非 Sema 层，与快照守卫无关。
- **待修**：ZigObject symbol 命名路径排查。

### 已关账四项（V70 用户写反打标关账，全部转正 → tests-fail/）

| 用例 | 形态 | 新归宿 |
|---|---|---|
| probe-bitcast-snapshot-crash-9009 | `@bitCast(f)` 值变换+写 | tests-fail/fail-bitcast-snapshot.zig |
| probe-optional-unwrap-field-snapshot-9009 | `opt.?.x` 字段读+写 | tests-fail/fail-opt-unwrap-field-snapshot.zig |
| probe-try-unwrap-snapshot-9009 | `try val` 内容读+写 | tests-fail/fail-try-unwrap-snapshot.zig |
| probe-as-intcast-snapshot-9009 | `@as(u32, small)` intcast+写 | tests-fail/fail-as-intcast-snapshot.zig |

**根因与路线（V70+）**：dep 边界守卫现只接纯读形态；transform 形态的正确拦截需要区分【用户写】与【框架回填写】（zReloadZCallResults 的 store 形态相同、现有 zUserStoreBetween 判不准）——一刀切误伤 zfn-try-call 支持契约（V59 起实测通过），放行则放过 p11/p13。引入「框架回填写」store 标记位后收口（Sema.zig zDependentSnapshotDirtyFull 注释有完整推导）。

## 已清账（历史）

### fail-snapshot-field-anon-crash（V68 发现 → **已修复，移入 tests-fail/**）

- **原现象**：匿名 struct local 的字段快照读跨挂起（定义与挂起之间遭用户写）
  → link 段 panic "symbol 1939 but not allocated!"（rc=134）。
- **根因**：①zChainRootKind/zChainStackLocalRoot 不识别 `.alloc_mut` → 守卫放行 → 崩；
  ②zReloadZCallResults put 在 zReanalyzeDependents 之前 → inst_map start 偏移错位。
- **修复**：链识别扩展到 `.alloc_mut` + put 移到 zReanalyzeDependents 之后。
- **终态**：匿名 struct 类型声明期不可解，提升不可行，优雅拒绝 → `tests-fail/`。

### fail-snapshot-field-mid-mutation（V68 发现 → **已修复，转正 tests/**）

- **原现象**：具名 struct 字段快照读 `const v = s.x; s.x = 9; @yield();` →
  静默错值 9009（期望 5009）。
- **根因**：同上 inst_map start 偏移错位导致 promoted reload 值丢失。
- **修复**：zReloadZCallResults put 顺序修复 → 提升生效 → 5009。

## 历史（V66-V67）：

| 用例 | 去向 | 说明 |
|---|---|---|
| snapshot-load-mid-mutation | → `tests/snapshot-load-mid-mutation.zig` | V67 提升实现转正 |
| comptime-inlinefor-crash | → `tests/inlinefor-zcall.zig` | V61.5 重放层修复 |
| labeled-block-break-value | → `tests/labeled-block-break-zcall.zig` | V62 airBr 跨段 |
| zcall-arg-valuesibling | → `tests/zcall-arg-valuesibling.zig` | V62 纯值链 |
| slice-fill-wrongresult | → `tests/slice-fill-cross-suspend.zig` | V62 断言修正 |
| method-callarg-zcall | → `tests/method-callarg-zcall.zig` | V62 接收者新鲜化 |
| recursive-zfn-loop | 删除（与 `tests-fail/fail-zfn-recursive` 重复） | |
| two-tasks-shared-helper | 删除（同上家族） | |

## 关联机制坐标（Sema.zig）

- `zWalkBodyInsts` / `zWalkCallArgBodies`：声明期 ZIR 遍历
- `zRegisterDependent` / `zReanalyzeDependents` / `zReloadZCallResults`：跨段依赖
- `zBoundarySeq` + `zArgBodyPure`：analyzeCall 实参跨越检测
- `scanZCallPromotions` + `z_fn_promoted_calls`：M2.5 提升机制
- `zChainRootKind` / `zChainStackLocalRoot` / `zDependentSnapshotDirty`：V66.5+ 守卫链
