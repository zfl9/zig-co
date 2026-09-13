# 2026-09-13 下午：Task.entry 实施（z_resume 族清空）

## 结论

- `docs/zpass-final.md` §3 的 **Task.entry 设计已实施**：actor 身份随任务值旅行，驱动不再需要
  spawn 链在作用域内。`tests-bug` 的两个 `z_resume` 例（`stress-100-tasks`、`task-alloc-count`）转正，
  **G3 z_resume 清零**。
- **连带解锁跨函数 resume/cancel**（spawn 在一处、驱动在另一处），已立钉子。
- 水位：`tests/` **361**（Debug 与 ReleaseFast 逐项一致）、`tests-reject/` **27/27**（注解 mismatch=0）、
  `tests-bug/` **83**（81 reject + 2 runfail：G1 62 / G3 18 / G5 2 / G6 1）。

## 实施分解（提交链）

| 提交 | 内容 |
|---|---|
| `c1a1f72d` | `Task` 尾部追加保留字段 `entry`（index 3；`meta:0/canceling:1/state:2` 与 `z_task_field_*` 零改动） |
| `fe60a4e7` | spawn 展开写入 entry：`struct_field_ptr(…,3)` + `bitcast` 到擦除签名 + `store` |
| `42ea7f9d` | 驱动改为 `load entry` → 间接调用；输入集全部从任务值类型推导；删同体链反查 |
| `4afc6b29`/`7340370f` | 两例转正 + 4 个钉子（容器 / 形参 / 跨函数 / 取消变体） |
| 其余 | 文档：item 25 结案、水位、§5.0 待裁定总表、drive 注释刷新 |

### 实现要点（供复查）

- **驱动输入集推导**：`*@Task()` → `childType` → struct fields[2] 为状态 union → tag 类型 +
  `unionFieldTypeByIndex(.done)` 取结果载荷；`entry_ty = task.fieldType(3)`。
- **间接调用可行性**：`codegen/llvm.zig:5369-5374` 的 `.call` 允许 callee 类型为 `.pointer`
  （取 `childType` 得 `fn_info`）⇒ 运行时 callee 天然支持；擦除签名 `is_z_fn=false` ⇒ 只传
  `(task, frame, result)` 三个指针。
- **用户形参抹除**：codegen 侧早已实现（`iterateParamTypes` 的 `zig_index = param_types.len - 3`
  跳越 + `airArg` 对用户形参返回 undef，配 `Sema.zig` 的 `return_type = ActorRet` 改写），
  本次只做核对对齐；旧的“重传 user_args”逻辑已随驱动重写删除。
- **顺序不再承重**：drive 与 spawn 展开互不依赖（注释已刷新）；两者都是 append-only 合成器。

## 新发现（已入账）

1. **z_fn 同时含 `@yield` 与 `@resume` → 无人认领**：leaf 要 yield-only、comp 要 z_call-only、
   drive 要 plain fn ⇒ 该体不下降，marker 泄漏为 `TODO (LLVM)`。属 G1/G5 的“路由表”家族（NYI）。
   最小形状：`z_fn drain(t: *@Task()) u32 { _ = @yield(); while (t.state == .yielded) @resume(t, .{}); return t.state.done; }`。
   附带观测（诊断质量）：该体失败会**连带同体其它无关 spawn 不展开**，报错定位落在第一个 spawn 语句。
2. **Sema 守卫决定合法形状**：resume-only 的 z_fn 被 must-contain 拒；`z_call` 不能在 plain fn 内。
   ⇒ 跨函数 resume 的可用形状 = “plain fn 驱动 + 形参任务指针”（已钉 `tests/resume-cross-function.zig`）。
3. ④ 用户 `store .entry` 拦截：**已记账，暂不实施**（用户裁定，属防伪造硬化）。

## 下一动作

按 `docs/zpass-open-issues.md` §5.0 待裁定总表：等用户拍板 D1（一体一原语）、D3（cancel 跳过 defer，
需先二分 item 18）、D5（`zfn-erru-cancel` 断言改指 `.canceled`）；D2 建议与 D1 合并考虑。
