# comp 1b 切片计划：plant 原语重写 lowerCompositor（2026-09-06）

## 1. 现状与病根（取证 `t3a-comp-param`）

- leaf 已 plant 化（输出干净）；comp 仍走旧 chunk 机（`seg_code/top_kept`）。
- 旧机输出双病（与 §7.9 同源）：
  1. `block(noreturn, {...})` 包裹直线派发序列（无 entry 语义，Liveness 不变量违）。
  2. `%%22: dead operand %%9 reused and killed again`（frame bitcast 跨 wrap 块复用，
     线性 kill 跟踪错乱）。
- 结论：旧机不可修（wrap 即原罪），必须按 plant-label 重写发射；旧机的**语义部分**
  （child frame 内联、call＋判 yielded、cancel 检查）可搬，**发射形**全弃。

## 2. 新模型（plant-comp：与 leaf 同构＋三处扩展）

- **挂起点**：comp 无自有 `@yield`（语义禁 mix）；挂起点＝`z_call` 站点（子 yielded 即父 yielded）。
  survey 需记 `zsites[]`（inst＋body＋slot＋pos），与 `yields[]` 同权驱动 splice。
- **R 语义＝重驱（re-drive）**：resume 从头进＋dispatch 到 R_k；R_k ＝原站点代码原样重跑
  （子 frame 在父 frame 内持久，子内部分派到子 R 继续/完成；幂等，leaf"prologue 重算"同构）。
  故 splice 形状与 leaf 一致：`[store pc, 跳yielded] + [R_k 标定＋原站点代码]`，控制流零新增。
- **frame 版式**：`{pc, params, allocs, spills, children}`；children＝**逻辑 union 单槽**
  （旧案 T6 `91dbed5c` 照搬：单字段＝max child frame，站点内 bitcast 到 callee 帧型，LLVM 零指令；
  顺序 z_call 同时至多一子活跃；`child_slot` 恒为 params/allocs/spills 后首字段）。
- **值**：子 done 值（non-void z_call）＝普通跨挂起值走 spill 槽（R-head 现载点在父 R_k 内，
  load 源为子 frame 结果槽/调用返回值——调用返回 SSA 在重驱路径上重算，同迭代有效）。
  注意：重驱后子 done 值是**新调用返回值**（SSA 重算），非 frame 装载——天然正确，无需 spill！
  唯跨 R 用点（站点后 def 在更后 R 用）走正常 spill。
- **cancel**：父 canceling 置位→子 cancel 位透传（`z_cancel` 原语复用，站点代码内联检查）。
- **嵌套 comp**：子 frame 亦为 actor frame（actor 签名统一），递归同路，无特判。

## 3. 切片序（垂直，每步一探针，全矩阵验收）

- 1b-1：直线单 z_call（void 子，`t3a-comp-param` 转绿；frame＋站点＋重驱＋yielded 收敛）。
- 1b-2：子 non-void 值（`comp-nv-r`；done 值直用＋return）。
- 1b-3：多站点顺序（`t3b-comp-multi`；R1..RN＋EXIT/DONE，ids 扩展）。
- 1b-4：comp 内 plain-call/spill 跨站点（`t7b*`；spill 槽复用 leaf 通路）。
- 1b-5：臂内 z_call（cond/switch/loop 臂；splice 复用 leaf 三槽＋loop 路径）。
- 1b-6：嵌套 comp（comp 调 comp；children 槽套 frame）。
- 1b-7：cancel 透传（`cancelrewind-comp-truncate` 等）。
- 之后：44 红收敛＋phase-2 会计（重驱去冗等；union 已终态，无收缩项）。

## 4. 验收线

- 每步：目标探针 PASS＋全矩阵零回归（crash/runfail 恒 0）。
- 旧机代码整刀删除（不留双机并存；`lowerCompositor` 全文 plant 化）。
- 语义 spec 对齐（`docs/sessions/2026-09-04-z-semantics-spec.md` comp 章；`z_task.hpp` 父子模型）。
