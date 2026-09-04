# z-pass leaf 改写设计（2026-09-04，待批 D1–D4）

> 前置：`2026-09-04-zpass-status.md`（恢复入口）、`zpass-abi.md`、
> `2026-09-04-z-semantics-spec.md` §5。基线 `7de8d5a9`，工作区干净。

## 0. 输入形状（已实证，探针 AIR）

| 标记 | AIR 形状 | 值语义 |
|---|---|---|
| `z_yield` | `ty_op{ty=ResumeArg, operand=void_value}` | 值为 ResumeArg（醒来消费 `state.resuming`） |
| `z_task` | `ty_op{ty=*@Task(), operand=void_value}` | 当前 task 指针 |
| `z_call` marker | `ty_pl{ty=R, payload=Call{args_len}}`，无操作数 | 值为 callee 用户返回 R |
| `z_param` | `ty_pl{ty=T, payload=Param{i}}`，无操作数 | 第 i 个 user param（类型 T），callee 只 load 不存 |
| `z_spawn` | `ty_pl{ty=!*@Task(), payload=ZSpawn{allocator, call=marker}}` | Sema **未发 alloc**，内存分配全由 pass 合成（L2） |
| `z_resume/z_cancel` | `ty_pl{ty=void, payload=Bin{t, coerced_arg}}` | driver 展开（L2） |
| leaf 签名 | `(task:*@Task(), frame:*anyopaque, result:?*anyopaque) ActorRet` **恒 3 ABI 参数**，user params 不在签名（总纲 §82） |

leaf 例（arityok）：`z_param(u32,0) + 3 ABI args(task,frame,result) + z_yield + ret`。
注意：此前误将 Sema 中间态（user params 以 `arg` 进 ABI 槽）当成目标 ABI，
已纠偏——Sema 对 z_fn 不再给 user params 建 `arg`，只发 `z_param` marker。

## 1. 切片（D1，待批）

- **L1a body-only**：frame 合成＋`z_param`→frame load＋yield/done＋task 映射＋入口 dispatch；
  driver 不动 → 探针仍 `TODO (LLVM)`，验证 = AIR 中 `z_yield/z_task` 消失，
  出现 frame/dispatch/`ret .done`（`--verbose-air` 核对）。
- **L1b spill**：SSA/alloc 跨 yield 进 frame，一般 leaf 放行。
- **L2 driver**：spawn（alloc+init+首调）/resume（注 arg+调 actor）/cancel（置位+resume 路径）
  ＋state 回写＋root result 经 `&task.state.done` payload → 真正可运行。

## 2. 待批决策

- **D2 pc 形态**：spec 定 blockaddress＋indirect jump，但 AIR 无间接分支原语
  （仅 `switch_br`/`cond_br`/`br`）。提案 **u32 pc＋`switch_br` dispatch，首入 pc=0 落 start**；
  "恒 dispatch、无首入分支"精神不变，纯 pass 内部细节。批则同步给 spec 打补丁。
  另 Sema 需同步发 `z_param` marker（user param 引用不再建 `arg`，见 D3），
  故原语包共 3 个 tag：`z_blockaddr`＋`z_indirectbr`＋`z_param`。
- **D3 params 存储责任（已决：caller 存，总纲不变，D3 提案撤回）**：actor 恒 3 ABI 参数
  `(task, frame, result)`，user params 不在签名（总纲 §82；此前 leaf-doc §0 误写
  user-leading 已订正）。spawn（总纲 §95）／z_call 首入（总纲 §106）一次性
  store 到 callee `frame.params`，callee body 经 `z_param` 只 load（总纲 §155 不可变）。
  性能依据：user params 若进 ABI 槽，每次 resume/z_call 都要填一堆无用 undef，
  纯费 ABI 寄存器零收益。原"callee 首入自存"提案作废。
  实施分工：load 侧（`z_param`→frame load）归 L1a；store 侧（spawn/z_call 合成
  store）归 L2 driver。
- **D4 L1a 跨 yield 从严**：线性 index 扫描，`def < yield < use`
  （`arg` 豁免、dbg 操作数豁免）→ clean error（IES 同款 staged），L1b 消除。
  代价：`const x=…; @yield(); f(x)` 类写法 L1a 拒、L1b 放行。

## 3. 已定机械细节（实施照做）

- frame 版式：扁平 `struct{pc, p0..pn}`（pc 类型随 D2 计算 goto 走 label 地址，
  即 LLVM blockaddress，frame 内记为地址宽整数）；field 按位直编，pass 内闭环；
  L1b 尾部追加 spill 槽。
- `z_task`：原地 tag→`bitcast`、operand 指 task 隐藏 arg（类型同，uses 不动，
  零扫描；`air_instructions.set` 有 Sema 内先例）。
- params 的 `z_param` uses：新建 frame-load＋替换 uses（`arg` 已不存在，
  只有 3 个 ABI arg：task/frame/result，body 不直接碰）；写集中式 `replaceRef`
  全载荷 Ref 槽扫描器（对 `Air.zig` 穷举，一处维护，port 好搬）。
- done 改写：非 void R → `cond(result != null)→store result.*→ret .done`；
  void → 直 `ret .done`。
- yield 改写：`store pc=N; ret .yielded`；恢复点读 `state.resuming`→切 `.running`
  （void ResumeArg 跳过 load，直接 void_value）。
- 文档债（L1a 顺手）：`abi.md §2`（ActorRet 否决论）标 superseded；
  跨 yield 限制记入 status；spec D2 若批则补丁 pc 条款。

## 4. L1a 验证基线

- 5 pass-through：仍 `TODO (LLVM)`（driver 未展开）＋ AIR 证据更新。
- 11 拒绝：不变。
- 新增 1 探针：跨 yield 数据 → clean error（L1b 时转正）。
