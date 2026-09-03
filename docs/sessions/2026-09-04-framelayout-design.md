# FrameLayout 单表化设计（阶段 B1 产出）

> 日期：2026-09-04；基线 master（334/0）；计划：`docs/sessions/2026-09-04-pass-refactor-plan.md`
> 目标：Zcu 21 张 z 表 → 1 个 FrameLayout map（key=func instance），为 z_lower pass 提供统一布局接口

## 1. 现状（代码实证）

### 1.1 两阶段建帧流程
```
声明期 funcCommon (Sema 14745-14793)：
  非泛型 z_fn：登记 user_param_tys → frame_pending 置位 →
  占位帧（空 locals，children/promotions 准确）→ 21 表全建
探测趟 PerThread.analyzeFnBodyInner (3200-3260)：
  Air 后扫真实 locals → 过滤（cross 集）→ 重建 frame_ty + 覆盖各表
  （5 轮迭代不动点：probe cross 集 → 伪帧槽 → 传染闭包）
```

### 1.2 21 表 key/值语义分类

| 表 | key | 值 | 阶段 | 性质 |
|---|---|---|---|---|
| z_fn_user_ret_ty | ZIR func inst (u32) | 用户返回类型 | 声明期 | 身份标记（模板级） |
| z_fn_frame_ty | func_index | Frame 类型 | 声明期+探测 | **主产物** |
| z_fn_frame_pending | func_index | void | 声明期→探测 | 构建哨兵 |
| z_fn_frame_func | frame_ty | func_index | 双向索引 | 反查（@resume） |
| z_fn_local_tys | func_index | locals 类型[] | 探测 | locals 布局 |
| z_fn_probe_locals | func_index | probe 候选[] | 探测期 | **探测中间态** |
| z_fn_probe_inferred | func_index | {alloc zinst→槽} | 探测期 | 中间态 |
| z_fn_probe_alloc_tys | func_index | {zinst→类型} | 探测期 | 中间态 |
| z_fn_probe_const_tys | func_index | {zinst→类型} | 探测期 | 中间态 |
| z_fn_probe_local_zinsts | func_index | alloc zinsts[] | 探测期 | 中间态 |
| z_fn_probe_cross_locals | func_index | {zinst→void} | 探测期 | **不动点核心** |
| z_fn_promoted_tys | func_index | 提升类型[] | 声明期+探测 | 布局 |
| z_fn_promoted_calls | func_index | {zinst→槽} | 同上 | 提升映射 |
| z_fn_snapshot_reads | func_index | {zinst→槽} | 同上 | 快照映射 |
| z_fn_promoted_zcalls | func_index | zcall indices[] | 同上 | 提升映射 |
| z_fn_user_param_tys | func_index | 用户参数类型[] | 声明期 | 布局 |
| z_any_task_ty | 全局单例 | @Task() 类型 | 懒 | 全局 |
| z_task_header_ty | 全局单例 | Header | 懒 | 全局 |
| z_fn_task_tys | func_index | @Task(f) 类型 | 声明期+探测 | 布局 |
| z_bound_task_tys | task_ty | void | 同上 | 反查集合 |
| z_event_ty | 全局单例 | Event 类型 | 懒 | 全局（未启用） |

## 2. FrameLayout 数据结构设计

```zig
/// 每个 z_fn 实例一份的完整帧布局（探测趟收敛后只读；声明期为占位态）
pub const FrameLayout = struct {
    /// 用户声明的返回类型（state.done 未来落点，当前 frame.result）
    user_ret_ty: InternPool.Index,
    /// 用户参数类型（不含 2 隐参；comptime 参数已在声明期滤除）
    user_param_tys: []const InternPool.Index,
    /// locals 槽：纯局部变量（跨段 spill 集），分析序
    local_tys: []const InternPool.Index,
    /// 与 local_tys 同序的 alloc ZIR insts（spill 判定用）
    local_zinsts: []const u32,
    /// 跨段必需集 {alloc ZIR inst}（不动点收敛结果）
    cross_locals: std.AutoHashMapUnmanaged(u32, void),
    /// 提升的 z_call 结果类型（locals 尾槽 l{n+j}）
    promoted_tys: []const InternPool.Index,
    /// {z_call ZIR inst → 提升槽 pj}
    promoted_calls: std.AutoHashMapUnmanaged(u32, u32),
    /// 提升的 z_call ZIR body indices（zirZCall 消费）
    promoted_zcalls: []const u32,
    /// const 快照读提升 {validate_const zinst → 槽}
    snapshot_reads: std.AutoHashMapUnmanaged(u32, u32),
    /// 子帧类型（children union 成员，分析序）
    child_frame_tys: []const InternPool.Index,

    // ── 派生（可由上计算，缓存避免重复 resolveLayout）──
    frame_ty: InternPool.Index,      // @Frame(f) 构建产物
    task_ty: InternPool.Index,       // @Task(f) 构建产物

    // ── 状态 ──
    pending: bool,                   // 占位态（探测趟未完成）
};
```

### key 统一
- **所有表统一 key = func_index（InternPool func instance）**。唯一例外 z_fn_user_ret_ty
  是模板级身份标记（ZIR inst key），但它其实可并进"函数属性"（见 §4）。
- 反查表（frame_func / bound_task_tys / frame_ty）由 map 派生：FrameLayout 存
  frame_ty/task_ty 后，反查 = 遍历 map 或维护单向 side map（见 §5）。

## 3. 生命周期

```
声明期 funcCommon:
  layouts.put(func_index, .{ .pending = true, user_param_tys, child_frame_tys,
                            promotions..., locals 空 })
探测趟:
  layouts.getPtr(func_index).pending = true（复用）
  5 轮不动点写 probe 中间态（暂存 layout 内 or 局部）
  收敛后: layouts.put(func_index, 完整版 .{ pending=false, frame_ty, task_ty, ... })
  覆盖式更新 frame_ty/task_ty/locals
消费方:
  getZFnFrameType(func_index) = layouts.get(func_index).?.frame_ty（pending 时 null）
```

## 4. 迁移策略（B2：逐表迁移）

**原则**：每张表迁一步，中间态可编译可测（334/0 每步验证）。表并入 FrameLayout 后，
Zcu 原字段删除；访问点改 `layouts.get(func).?.field`。

迁移顺序（依赖序）：
1. 建 `Zcu.FrameLayout` struct + `z_frame_layouts` map（key=func_index）
2. 纯值表（无 probe 中间态）：user_param_tys / promoted_tys / promoted_zcalls /
   promoted_calls / snapshot_reads / user_ret_ty → 迁入
3. frame_ty / frame_pending / frame_func / local_tys / task_tys / bound_task_tys → 迁入
4. probe 中间态 5 表（probe_locals/local_zinsts/cross_locals/inferred/alloc_tys/const_tys）
   → 迁入（layout 内保留 probe 期字段）
5. 全局单例（any_task/header/event）→ 独立全局字段（不属于 per-func layout）
6. 删 Zcu 原 21 字段 + deinit 同步

## 5. 反查（frame→func / task→bound）处理

- frame_func：@resume 需 frame_ty → actor func。FrameLayout 存 func_index 后，
  反查 = 遍历 layouts 找 frame_ty 匹配（O(n)，n=z_fn 数，可接受）；或保留 side map。
  **决策**：保留 `z_frame_to_func` 单 side map（frame_ty→func_index），不并入 layout。
- bound_task_tys：field 访问重定向识别（structFieldPtr 33573）。Task 类型→是否 z Task
  = side set。**决策**：保留 `z_bound_task_tys` side set（task_ty→void）不并入。

## 6. 对 z_lower 的接口（阶段 C/D 视角）

```
z_layout.zig 将提供：
  pub fn getFrameLayout(pt, func_index) ?*const FrameLayout
  pub fn getFrameType(pt, func_index) ?InternPool.Index   // pending 感知
  pub fn getTaskType(pt, func_index) ?InternPool.Index
```
Sema/PerThread 不再直摸 Zcu 表；搬迁完成后只剩 layout 访问接口。
