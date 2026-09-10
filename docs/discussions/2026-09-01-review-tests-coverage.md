# 测试覆盖率评审（2026-09-01）：317 单矩阵后 14 项边际缺口与补测路线图

> **结论先行**：`317/317`（303 tests + 14 tests-reject）全绿后按 `comptime/runtime` × `plain/z_fn` 两轴审计，得 6 类 14 项边际缺口（P0 3 项含 `z_call` 拒绝语义已定性，P1 3 项帧/重载次高，P2 8 项完备性）。本文为覆盖率评审主文档，`z_call` 仅限 `z_fn` 为其中一项定性（见 §1）。

## 1. 语义边界定性：`z_call` 仅限 `z_fn`（由 316 审计顺带收口）

用户示例：

```zig
fn plain_b(){ z_call c(); }
```

- **现行语义**：`z_call` 仅在 `z_fn` 内合法（与 `@yield` 同约束，`tests-reject/rej-yield-in-plain-fn.zig` 已有，`z_call` 同理）。
- **取证**（`work/tmp/plain-zcall-reject.zig`）：

```
work/tmp/plain-zcall-reject.zig:3:38: error: z_call can only be used inside a z_fn
fn plain_b() u32 { return z_call leaf(); }
                                 ~~~~^~
```

- **不新增 plain→z_call 穿透**：`z_fn → plain → z_fn` 的 `plain` 中转 `z_call` 属于非法形态，测试应落在 `tests-reject/` 期望拒绝组，而非使能该路径。`zWalk` 递归扫描仅在 `z_fn` 体内生效是正确边界。

## 2. 覆盖率审计（303 + 13 = 316，全绿，0 在账）

基于 `grep comptime 25 / plain 11 / z_fn 302`、`stress-big-frame 55 行` 等存量统计，按 `comptime/runtime` × `plain/z_fn` 两轴审计，得 **6 类 14 项边际缺口**（均为坑 46/48/42 敏感区，曾触发帧槽/重载/推导回归）。

### 2.1 comptime ↔ runtime 交织（~60%）

| 已覆盖 | 缺口（P 级） |
|---|---|
| `comptime-local-cross-suspend`（comptime 常量不进帧）| **A1 comptime 分支内 @yield**：`if (comptime cond) @yield() else @yield()` 合并后使用（`branch-promote` 未覆盖 comptime 条件）— P1 |
| `comptime-if/if-expr-cross`| **A2 comptime 类型参跨段 z_call**：`z_fn f(comptime T: type, x: T){ z_call g(x); @yield(); return x; }`（R5 `j%len` 布局敏感）— P0 |
| `comptime-var-cross`| **A3 inline for 展开内 @yield**：`inline for (0..3) |i| { comptime var v=i; @yield(); }`— P2 |
| `zfn-comptime-param-cross`| **A4 comptime 字段访问跨挂起**：`@field(comptime "x", y)` 后 `@yield`— P2 |

### 2.2 plain ↔ z_fn 交织（~50%）

| 已覆盖 | 缺口（重分类，B1 已明确为拒绝语义） |
|---|---|
| `plain-call-cross-suspend`（plain const 提升）、`zfn-calls-plain-fn`（同段 plain 调用）| **B1 z_fn→plain→z_fn 链（plain 内 z_call）→ 已定性为 tests-reject 期望拒绝**，不再作为使能缺口；补 `tests-reject/rej-zcall-in-plain-fn.zig` |
| `zfn-loop-plain-call`| **B2 plain 调泛型 z_fn（comptime 已知参 + anytype 返回跨 @yield）**— P2 |
| `plain-method-const-cross`| **B3 plain 回调跨挂起**：`const cb = S.f; @yield(); cb();`— P2 |

### 2.3 帧/快照边际

- **C1 超宽帧（80+ 活值×3 挂起）**：现 `stress-big-frame` 仅 ~15 活值，未触 Air 溢出+帧槽最坏路径 — P1
- **C2 多事件交替**：`@yield×3 + z_call×2 + errdefer/defer` 交织（`defer-yield-cross` 单 defer）— P2
- **C3 多指针/切片同帧存活**：`frame-ptr-stable-across-suspend` 单指针，缺多容器同活 — P2

### 2.4 错误/取消/泛型边际

- **D1 errunion 多实例 anytype**：`E!T` 的 `T=anytype` 时 `try` 跨 `@yield` 的 2 类型实例（`u32` vs `[]u8`）— P1
- **D2 cancel × comptime**：`comptime` 条件决定是否 `cancel`— P2
- **D3 anytype 多参 dedup**：`z_fn f(a: anytype, b: anytype){ @yield(); return a+b; }` 的 `u32/u32` vs `f64/f64` 同形异实参（9041625e `comptime_args[j%len]` 最敏感）— P0

## 3. 补测路线图（conventions §2 单矩阵 -j16）

- **P0 立即补**：A2 / D3 / B1（拒绝组）
- **P1 次优**：C1 / A1 / D1
- **P2 完备**：A3 / B2 / C2 / C3 / D2 / A4 / B3
- **纪律**：每项落 `tests/`（或 `tests-reject/` 对 B1），`work/run-all.sh -j16 --filter <kw>` 逐项转正，`316→33x` 全绿后单 `git commit` 收口；`tests-bug/README` 保持 0 在账。

## 4. 下一步

1. 本讨论落盘后，依次实施 P0 三项：`A2 comptime 类型参跨段`、`D3 anytype 双参 dedup`、`B1 rej-zcall-in-plain-fn`（本文件即 B1 的语义依据）。
2. 每项按 `work/tmp/gc-<kw> --cache-dir work/tmp/cache-<kw> -femit-bin work/tmp/<kw>` 单文件快验，再进 `run-all -j16` 全量。

## 5. 参考

- 现行拒绝组：`tests-reject/rej-yield-in-plain-fn.zig`（`@yield 只能在 z_fn 内`）、`rej-spawn-not-zfn.zig`、`rej-zfn-recursive.zig`
- 关联设计：`docs/discussions/2026-08-31-design-generic-comptime.md`（R5 7 联动+R5g anytype 去重）、`docs/discussions/2026-08-31-backend-slim-v86.md`（单 LLVM）
- 规范：`docs/conventions.md §2/§5`（-j16 单矩阵、`work/tmp` 收敛、`work/log/latest` 自治）
