# 交接 2026-09-29 傍晚（C++ 对比复核＋IES 收尾＋一致性清理＋`ztask.zig` 整理）

> 基线 `1ad8d907`；编译器指纹
> `0.15.2+ztask.eba898a6c8cdf3d23113f0dd1eace64bb781722ba076a8502aa2495051b3ecf8`
>（`build-0929-164518.log`，增量构建；其后仅改文档，指纹仍有效）。
> 水线：正向 **517/517**、拒绝 **61/61**（注解 62/62、`mismatch=0`、`uncovered=20`）、
> 术语锚点 `anchors=91 searched=5 stale=0`、单测 **63/63**。

## 本轮交付（`47e0d8e7..1ad8d907`，15 提交）

### 推断错误集（IES）收尾
* `a77a2e77` `tests/zfn-inferred-ret.zig` 改用真推断集 `!u32`（`Result=anyerror!u32`），双路径真断言。
* `e683063b` spawn `Result` 不匹配的诊断原本打印未解析的
  `@typeInfo(...).error_union.error_set!u32`，改为打印解析后的错误集（`zSpawnResultAgree` 加
  `shown_ty` 出参）；落子集正例 `tests/spawn-result-errset-subset.zig` 与超集拒绝
  `tests-reject/rej-spawn-result-errset-superset.zig`。
* `ec037f80` 补双实例边角拒绝：载荷不同 `rej-spawn-result-errset-dual-payload`、
  集不同 `rej-spawn-result-errset-dual-set`。

### 命名与一致性批
* `c2c829f1` `ztask_traits` → `ZTaskContext`（559 文件：549 zig + 2 py + 8 活文档），
  连带 `str_ztask_traits→str_task_context`、`traits_ref→context_ref`，活区零残留。
* `f6ea9617` 注释里单字母 `R` → `UserRet`；`marker_r(_ty)` → `marker_user_ret(_ty)`（限
  `zSpawnResultAgree`）。
* `7ecfa334` `getZTaskInfo` → `zGetTaskInfo`（归 `z*` 家族）；spec/术语表补真名
  `zRecordUserRetTy`/`zUserRetTyOfCallee`。
* `568ceb54` 去 `Cfg` 前缀（`CfgSurvey→Survey`、`cfg_survey→survey`，真控制流图 `CFG` 保留）；
  清术语表幽灵锚点、20 个「（原X）」注脚、旧名桥接整节；导航图符号改实存名。
* `62193be2` 78 个测试文件名去退役前缀（`bnd-`/`plant-`/`l2a-/l2c-`），零碰撞，脚本按 glob
  发现免改接线。
* `74d513f3` 术语表删 `rsel` 行（`z_rsel_id` 概念与实现双亡，源码零命中）。
* `4ad44e51` 删死结构体/助手 89 行（`ResumeRegion`、`RegionPatch`、`ZRegionLoad`、
  `destIsResultChain`、`LowerWriter.lastRef`/`appendTrunc`/`appendBlock`）。
* `f19c60d9` `dead-decl-scan.py` 改倒排词频一次建表：`Sema.zig` 从 4m40s 超时降至 ~1.7s。

### `std/ztask.zig` 整理（本轮新弧线）
* `73a723f5`：
  * 函数内 `@import` 上提到文件头（`debug`/`mem`），4 处清零；
  * 去缩写 `a→allocator`、`n→byte_count`、`align_bytes→alignment_bytes`、`ptr→base`；
  * 注释瘦身、段间补空行、`pass-reserved` 纠回全树惯例 `z-pass reserved`；
  * **顺带清掉源码里对 `docs/sessions/*` 的引用与 `L2a`/`L2b` 过程代号**（`Air.zig`/`Sema.zig`/
    `Zcu.zig`/`z_lower.zig`/`codegen/llvm.zig`，8 文件）；rationale 内联保留，纯历史删除；
  * 工具脚本两处 discussion 引用同步摘掉（`gen-shape-matrix.py` 的 `phase-2/D6` 一并去）。
* `46a5c1c7` 参数名对齐注释：`size`/`alignment`；`free` 首行拆两句，3 个多余 `@as` 经编译器
  验证删掉。
* 纪律确认：**代码注释不引文档路径**（历史归 `git log` 与 `docs/sessions/`），已作为本轮实操口径。

### 文档 stale 修复
* `1ad8d907` 头字段 `frame_off` 早已退役（偏移由 `alignForward(@sizeOf(@Task()), alloc_align)`
  现算），修 `z-guide.md §5e/§7`、`zpass-final.md §5.4` 三处活引用；spec 里另两处 `frame_off`
  是「改前 load/改后 load」的历史对照，保留。

## C++ `~/ztask` 对比复核结论（用户拍板）

系统性对比 C++ 框架与 Zig 语言层，语言层**无能力缺失**，三条候选差距定性如下：

1. **全局单 `Result`/`ResumeArg`（可接受）**：C++ `z_Task*` 同样是类型擦除的全局句柄，
   `z_Event` 也只固定几类（WAITER/TIMER/CANCEL/_START/_NULL），靠 `z_container_of` 还原来源。
   Zig 侧可 1:1 复刻：单个 `union(enum)` 的 `ResumeArg` 可同时盖住 `Event + EventCtx`，
   `@fieldParentPtr` 即 `container_of` 等价物。且 Zig 用全局单 `Result` 换来**根任务结果可读**
   （`t.state.done`），而 C++ 根任务结果被 `z_ignore_result()` 丢弃——等价层级取舍。
   `ZTaskContext` 在 root 声明、用户按需定制框架，这是保留的语言级扩展点。
2. **无 kill 路径（按设计接受）**：Zig 帧局部是语言管理的 `var/const`，没有 C++ 的 per-frame
   deinit 钩子可跑，强杀只能抛下帧内状态 ⇒ **协作式取消是唯一正统**（与线程 kill 最佳实践一致）。
   现有实现足够好：leaf 协作式感应 `@task().canceling`，`z_call` 子帧强制回卷、defer 照跑、
   result 不写、终态 `.canceled` 触发 `on_finish`（可安全 `task.free`），用户空间可自由定制。
   更正此前笼统说法：`@cancel` 的额外驱动次数取决于取消事务复杂度；epoll 同步路径下 `@cancel`
   返回即终态，io_uring 才可能有异步完成（框架发 async-cancel SQE，CQE 触发一次 `@resume`，
   **至多 1 次**）。
3. **重入守卫（已实现，非缺失）**：`z_lower.zig:2969-3035`（`driveActorInner`，被
   `expandResumeOne`/`expandCancelOne` 共用）在切 `.resuming` **之前**合成守卫：load
   `task.state` tag → 判 `== .yielded` → 非 yielded 走坏臂，`want_safety`
   （`.Debug/.ReleaseSafe`）合成 `panic.reachedUnreachable`，否则裸 `.unreach`（零成本 UB）。
   覆盖 `.spawning/.resuming/.done/.canceled`——**包含 actor 内 `@resume(@task(), x)` 自重入**
   （此时 tag 正是 `.resuming`）。诚实边界：① 入口同步守卫，协作单线程下完备，多线程同驱有
   load/tag-store 竞态（z 不承诺多线程驱动）；② `@spawn` 首驱（`.spawning`）不走此门，但首驱
   指针在返回前不可外泄。

**`@Task()` 全程序唯一（确认）**：`Zcu.zig:205` 仅一个槽 `z_task_ty: InternPool.Index`；唯一
推导入口 `Sema.zGetTaskTypes`（`Sema.zig:7186`）顶部 `pt.doImport(file_scope, "root")` 恒解析到
编译根的 `ZTaskContext`；结果经 `InternPool` 结构性 interning 塌成同一 index，且在编译互斥锁内。
**绝不会出现两个不同的 `@Task()` 类型。**

## 待办（按优先级）

1. **守卫正例钉子（已记录，暂不加）**：目前没有用例直接钉 `driveActorInner` 的 safety panic
   （`.resuming` 自重入 / 终态重驱）。用户要求先记录、暂不落钉；将来补一个正例（预期 Debug 下
   panic、状态不被改写）。
2. Walker/RefWalker 的 `ctx: VisitContext` 参数（约 50 处）改名 `visit_ctx` 待批。
3. 人体工学条目：全仓零命中，定义丢失，**等用户口述痛点**再设计，不凭空补。
4. 死文档/死注释/死函数继续扫；`work/tools/` 逐个试用（`dead-decl-scan.py` 已确认可用并提速）。
5. **运行时用户空间专题**（下一阶段主线）：事件循环 / 调度器 / 定时器 / 真实 IO / channel /
   同步原语 / 自动所有权。已确认语言层支撑充分，不涉 z 语义改动；设计时按 C++ 示范复刻
   `Event+EventCtx` 单包络与 `@fieldParentPtr` 还原模式。
6. 发布五项（tag/产物/版本串/发布说明/上游关系）继续封存，用户主动发起。

## 备注

* 本轮 push 一度失败（GitHub 间歇性 `kex_exchange_identification`，`ssh -T` 单独测却通），
  已重试成功。
* 执行偏好不变：长任务直接阻塞跑；一次 bash 只做一种任务；验证读放在编辑之后的轮次。
