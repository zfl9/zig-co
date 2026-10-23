# `emitPlan` 拆分（2026-10-23）

起点：`emitPlan` **1,134 行**、184 个局部声明、36 个自然段（尺寸普查见
`docs/sessions/2026-10-23-zlower-size-census.md`）。终点（本轮）：**634 行**。每一刀都是
"整段原样搬到新函数、只改访问路径"，每刀后重建 compiler 并跑全量四条腿。

| 提交 | 切出 | 搬走 | 剩余 |
| --- | --- | --- | --- |
| `9fdbe239` | `PlanTables` + `planTables`（站位解码、交付策略、容器表、函数级存储表） | 200 行 | 957 |
| `53682685` | `Layout.init` + `childSlotSummary`（帧布局与"谁不占帧"的判定） | 207 行 | 750 |
| `df1e5f07` | `rewriteFunctionStorage`（参数 / 局部 / 返回指针的一次性重写与漏改检查） | 116 行 | 634 |

## 每次切分的形状

- **先表后帧**：表（`PlanTables`）在帧之前建，因为帧要为表里的东西分配 slot；表又在帧之后被读回，
  所以 `emitPlan` 持指针而不是每层传 16 个集合。`PlanTables` 的两遍各回答一个问题：体内有什么
  （站位 + 容器 + 任务布局）、序言要重连什么（local / ret_ptr / yield）。
- **帧与判定同处**：`Layout.init` 既排版也决定"谁不需要帧"——容器结果/站位结果的读若留在同一
  运行段，就变成 entry-zone alloca。判定本身就是要 slot 的原因，拆开会让两边各持一半知识。
  顺带把原来提前 40 行、只为喂这个块而存在的 child-slot 汇总收进 `childSlotSummary`。
- **重写三连**：参数、局部、`ret_ptr` 的三段循环共用一个 walker、一份指令数、一个"漏改即拒"检查，
  原来在三处各写一遍；现在一处，顺序不变（参数先，因为 walker 不认尚未发射的 `z_label`）。

## 剩下的 634 行与下一刀

自然边界仍在（行号为 `df1e5f07` 之后）：

| 段 | 长度 | 内容 |
| --- | --- | --- |
| spill 物化 + 三处 `placeReads` | ~160 | 跨 suspend 值的 store/load 与三种交付位置的读改写 |
| 派发 + 递归发射 + 尾块 | ~90 | `emitEntryDispatch`、`Emitter` 装配、done/yielded 尾 |
| 自检 + 排水契约 | ~45 | `verifyEmittedBody`、drain 拼接核对 |

这三段共享 `writer`/`z_main`/`use_loads`/`def_store`/`Emitter`，适合合成一个 `EmitBody` 结构
（或一个 `emitBodies` 方法），是本函数最后的体量来源。

## 同轮发现的另一个坏味道

`audit-borrows.py` 的 `slice_return` 规则扫的是**整个签名**，于是任何在泛型实参列表之后出现的
`main: []const Air.Inst.Index` 参数都会被当成"返回了 body slice"。这次 `rewriteFunctionStorage`
正好长成那个形状，闸报警；规则本意是"不许把借来的 body 交还出去"，参数是调用方仍持有的借用。
已改成只读**返回类型**，并用三份变异副本验证：slice 返回（报警）、carrier 返回（报警）、
slice 参数（不报警）。记作 D105。

## 规模之外还看到了什么

- `expandSpawnOne`（480 行）与 `emitBody`（463 行）是下一档；两者都没有 `emitPlan` 那种"帧/表/发射"
  三合一的结构，拆点更局部（spawn 的一站展开 vs 一具身体的逐指令发射）。
- `Walker.visit` 362 行由 222 个 AIR tag 分支堆成，属于"广而浅"，拆它只会把 switch 切成几段、
  失去单点穷尽性，不建议动。
- 本轮没有发现新的死代码：`isLive` 删掉后（`13727253`），243 个函数的全仓引用数都 ≥2。
