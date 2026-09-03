# z_fn 独立 PASS 化重构计划（2026-09-04 启动）

> 蓝图锚点：`docs/sessions/2026-09-03-slim-review-and-plan.md`（§1-12 + 3 补充，架构定案）
> 语义锚点：`docs/discussions/2026-09-02-zig-0101-async-deepdive.md`（§13-17，z 语义设计——仅语义，与实现无关）
> 基线：`master` @ 3be7f633，run-all **334/0**（run-all-llvm-0903-093447.log 全绿）
> 构建：`work/build-fast.sh`（LLVM 模式，~5min）；验证 `work/run-all.sh`；另 `work/run-bug.sh` 0/2/1

## 1. 目标架构（回顾）

```
Sema.zig        —— 只发 z 原语（spawn/z_call/yield 的 ZIR→AIR 翻译） + is_z_fn 标记，无机制
z_lower.zig     —— 独立 pass：读单态 AIR → FrameLayout → 插 dispatch/resume label →
                   spill（live across suspend）→ size 回填 → 改写完的 AIR
z_layout.zig    —— FrameLayout 表（取代 Zcu 17 张表）：fields 类型列表 + size/align + spill 集
z_sema.zig      —— （后续阶段）zirZCall/zirZSpawn 翻译收进独立模块，Sema 只留 ~5 接口点
```

对照 LLVM：前端发原语（coro.id/alloc/suspend）→ CoroSplit pass 建帧/outline/spill → 回填 size。
我们 = Zig 版 switched-resume + 类 CoroSplit 独立 pass（§12 补 2 / §13 对照已定案）。

## 2. 语义不变式（来自 deepdive，仅语义层面——重构不得破坏）

| # | 语义 | 出处 |
|---|---|---|
| S1 | `z_fn f(args) T` 声明期返回 T；用户只持 `*@Task(f)/*@Task(T)/*@Task()` 指针 | §13.1-13.2 |
| S2 | Task 前缀三态：`header`(可插拔) + `canceling` + `state:union(enum)`，`state.done:T` 存结果 | §13.2/14.1 |
| S3 | `@spawn` 分配 `@Task(f)`（含 Frame），返回指针；`@resume`/`@cancel` 为 Task 方法或内置糖 | §16 |
| S4 | `@yield()` 返回 ResumeArg（叶事件循环），挂起=store index + 裸 ret 0（不触发 defer） | §10/§13.2 |
| S5 | `z_call callee()` 同步语义直到 callee 挂起；取消由 `z_call` 尾段强制检查回卷 | §17.1 |
| S6 | 结果 = `state.done`（`t.result` 语法 302 处兼容）；root 终态由 spawn/resume 收尾拷贝 | §13.2 |
| S7 | z_fn 体二选一：compositor（仅 z_call）或 leaf（唯一 @yield 事件循环）——语义设计 | §13.4 |
| S8 | 无跨段拒绝：合法程序全编译，跨段活值自动 spill（快照语义天然成立） | §11 |
| S9 | 帧 = `{index, params, locals, children, result}` 语义不变（布局细节归 z_layout） | §13.1/现状 |

> 注：§13.4 的 compositor/leaf 二分与 §16 方法化等属**后续语义演进**，本次重构先保持现有语义
> 全兼容（334 tests 是证明集），只动架构不动物理形态。

## 3. 分阶段实施（每阶段结束：334/0 + git diff 自审 + 提交）

### 阶段 A（先行清理，无行为变化）
- [x] A1. 现状盘点：精确定位 Sema.zig 中所有 z 代码（74 fn/30 字段/510 分支）的边界，产出"搬迁清单"
      （每族：函数名、行号、依赖、目标模块）。存 `docs/sessions/2026-09-04-z-inventory.md`
- [x] A2. **修正**：快照守卫在当前 Sema 架构是【活机制】（实证：zMarkUserStoresBegin/
      zUserStoreBetween/zDependentSnapshotDirty/zReanalyzeDependents 等全被核心路径调用，
      支撑跨段值恢复），【不可提前删】。删除须等阶段 D/E pass 搬迁后自然消解。
      A2 改为：清理确认无引用的死函数。已完成：删 deriveZIndexPtrForSuspend
      （V76 寄存器化后无引用残留，334/0 验证）。zirTryOperandTy 属核心非 z 代码，留给核心清理。
- [ ] A3. ~~Task={header,state} 收敛~~ **已推迟**：代码实证当前语义（@yield=void/@resume→u8/
      Task={header,root_frame}/结果=frame.result）与 deepdive §13.2 state 机是根本语义差距，
      334 tests 全依赖当前语义。state.done/Event/ResumeArg 属【独立语义演进任务】，
      留到新架构（pass 化）落地后再实现（届时 Sema 已解耦，语义改动面小）。

### 阶段 B（FrameLayout 单表化）※ 当前进行中
- [ ] B1. 设计 FrameLayout 数据结构（key=func instance → {params tys, locals tys, children 帧列表,
      result ty, size/align, spill 集, promotions}）
- [ ] B2. Zcu 17 表 → 1 map 迁移（每张表迁移一步，保持中间态可编译可测）
- [ ] B3. probe 趟收敛：探测趟一次产出 FrameLayout，正式趟只读（删 5 轮迭代不动点）
- [ ] B4. 334/0 验证 + 性能对比（build 时间不回退）

### 阶段 C（z_lower pass 骨架）
- [ ] C1. 新模块 `src/z_lower.zig`：入口 `pub fn lower(func_inst, air: Air) !Air`
- [ ] C2. 挂载点：`PerThread.analyzeFnBodyInner` 尾部（resolveFnTypes 后、return Air 前）
      `if (is_z_fn) air = try z_lower.lower(air);`
- [ ] C3. 最小骨架先跑通：z_lower 只做"读 AIR → 产出 FrameLayout 元数据 → 原样返回 AIR"，
      Sema 机制暂不动 —— 验证挂载点无破坏（334/0）
- [ ] C4. AIR 轻量改写器（z_lower 内部私有）：遍历+按需插入指令（label/store/indirectbr）+
      extra 管理。先写单测覆盖插入/回填路径

### 阶段 D（机制搬迁：dispatch/label/spill）
- [ ] D1. 入口 dispatch 构建（setupZFnDispatch 3422）→ z_lower：读 AIR 找 suspend 点 → 插入口
      computed-goto（load index → indirect_jump）
- [ ] D2. resume label 插入（每个 suspend 点后插 label）→ z_lower；Sema 停止发射 label 机制
- [ ] D3. spill 分析（live across suspend → 帧槽 store/load）→ z_lower（读 Liveness）
- [ ] D4. size 回填（spawn alloc 的 interned size 占位 → 真值）→ z_lower
- [ ] D5. 每步 334/0 验证；Sema 中对应机制函数逐个删除

### 阶段 E（z_sema 抽模块 + 收尾）
- [ ] E1. zirZCall/zirZSpawn/@yield 翻译收进 `src/z_sema.zig`，Sema 只留接口点
- [ ] E2. Sema 核心 8 函数钩子移除（analyzeBodyInner/resolveInst 等）→ Sema 回归纯 Zig
- [ ] E3. Zcu 17 表全删 + PerThread z 字段清空
- [ ] E4. 全量验证：334/0 + run-bug 0/2/1 + probe 集 + 性能对比
- [ ] E5. 文档收尾：架构对照表更新、设计文档与代码同步

## 4. 风险与对策

| 风险 | 对策 |
|---|---|
| AIR 改写器破坏 codegen（label/indirectbr 语义） | C4 先做单测；D 阶段每步 334/0 |
| FrameLayout 迁移中表不一致 | B2 每张表独立迁移+验证 |
| probe 收敛改动引入误判 | B3 后跑 probe 全集（probe-min6-final 113 ok） |
| 阶段 A2 删快照守卫误伤 | A2 前先跑快照类 tests 确认是"通过"非"拒绝" |
| 大重构中途 build 时间/回归 | 每阶段独立提交，可回退 |

## 5. 纪律

- 每步改动前 git diff 自审；build 前确认工作区预期状态
- 所有文件放项目下（无 /tmp）
- 每阶段结束提交 + 记录进展到本计划（勾选清单）
- 行为改动全量 run-all（334/0 基线）；结构纯重构也要跑（保险）
- 文档自动记录，无需每次确认
