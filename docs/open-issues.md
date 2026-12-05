# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### zfn 体内 `try` 的隐式分支提示未保留

**当前状态：** 普通函数里的 `try` / `try_ptr` 由后端 `lowerTry` 发射错误分支，带 `.unlikely` 权重（`try_cold` / `try_ptr_cold` 另带 `.cold` 假设）。zfn lowering 把 `try` 拆成 `is_non_err[_ptr]` 与 payload 替身，但 `Emitter.emitTryArm` 合成的 `z_cond_br` 传的是空提示，且不区分四个 try tag；于是 lowered zfn 的 pre-opt IR 里这条错误分支既没有 `!prof` 权重，也没有 cold 标记。运行时结果不变，丢的是优化器可见的边权重/冷块信息。

**要做的事：** 把原 tag 的提示搬到合成的分支上。该分支的条件是 `is_non_err`，then 是 continuation，else 是错误臂，所以普通 try 对应 `.then_prong = .likely` / `.else_prong = .unlikely`（与 `lowerTry` 的 `.else_likely` 同权重顺序）。`try_cold` 的 `.cold` 不能搬成块级 assume：`closed-issues.md` 的“`cold` 的 per-edge 落点”裁定仍成立，扁平 `z_cond_br` 的目标 label 入口块被多个跳转共享，挂上去会误伤无关路径。

**Cold 的折中方案：** 把 `.cold` 降级为边权重保留。`airZCondBr` 现在把 `.then_cold` / `.else_cold` 映射成 `.none`；改成 `.then_cold → .else_likely`（then=1、else=2000）与 `.else_cold → .then_likely`（then=2000、else=1）。`!prof` 是边级信息，挂在共享 label 的分支上安全；代价是丢掉冷块布局 / `cold` assume 那层收益，但保住“哪条边极不可能”。这影响所有扁平 `z_cond_br`，包括显式 `@branchHint(.cold)`；`condBrHint` 目前让 then 侧 cold 压过一切，两个 prong 都 cold 的冲突形状要明确写死（沿用 then 胜出，或降级 `.unpredictable`）。用户裁定（2026-12-06）：这条提示应加回来，cold 用降级权重作为折中。

**完成判据：** `tests/zfn-branch-hint.zig` 增加 ordinary / zfn 成对的 `try` 与 `try_cold` 形状，`work/gates/check-branch-hint.py` 读 pre-opt IR 断言 lowered 一侧的 `!prof` 权重与 ordinary 一侧一致。对 cold 分两类断言：switch case / else 仍保留块级 `cold` bundle；扁平 `z_cond_br`（含显式 `@branchHint(.cold)` 与 try 的 cold 臂）升级为 `cold bundle = 0` 且带方向正确的 `!prof` 权重，而不是“无提示”。只跑程序返回值不算完成，因为提示丢失在运行时不可见。

### zfn `try` 的 payload 替身在分支前落读

**当前状态：** `Emitter.emitTryArm` 为了让 payload 替身支配 continuation 里的所有消费者，在 `z_cond_br` 之前发出 `unwrap_errunion_payload[_ptr]`。普通后端 `lowerTry` 则把 payload 读放在成功块。于是 lowered zfn 的错误臂也会执行一次 payload 字段读（by-ref payload 时是 load/memcpy），而该值在错误臂无人使用。2026-12-06 的探针读数：默认档 emitted IR 里分支前的 load 仍在；`-OReleaseFast` 下标量 / `noinline` 与大 by-ref payload 都被 LLVM 下沉进成功块，说明常见形状能被优化器消掉，但这是后续 pass 行为，不是 lowering 的保证，Debug 与 pre-opt 仍付这次读。

**候选做法：**

1. 把 payload 替身的发射推迟到 `z_cond_br` 之后、continuation 标签之前，让错误臂不经过它。要同步 `EmissionOrder.recordBody` 的记录顺序、`SuspensionGraph` 的 try 边规则和槽位 load 锚点，再由 `EmittedBody` 的支配检查证明消费者仍只在成功侧。代价是计划/发射顺序契约改动，收益是不依赖 LLVM。
2. 替身保持 payload 指针（`unwrap_errunion_payload_ptr`），真正的 load 交给 `SlotLoads` 在成功侧消费者或锚点发出。对 by-ref 大 payload 更自然，但标量值会多一层槽/指针，且替身类型换指针会波及 consumer 重指与 `try_ptr` 分支。
3. 保持现状靠 LLVM sinking：成本最低，但 Debug 与未优化档不消除，不能当作零开销口径。

**完成判据：** 增加一条 zfn `try` 形状（callee `noinline`、payload 为 by-ref 聚合）的 pre-opt IR 门，断言 payload 的 load/memcpy 不在分支前块、错误臂块内也没有该读；成功路径的值与现有跨挂起/spill 门保持绿。用户裁定（2026-12-06）：该开销应继续找办法消除并记录。

## 2. 当前水线（唯一基准）

指纹 `26e0e447f249191488b7ffa751a7bed3d18b4b4b579ff53bfe3c7705b6746f19`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-05 收口）：下面每个读数都在这一指纹上取得，不混入其它树的数字。当前树的指纹以
`build/stage3/.source-stamp` 为准（`docs/` 不在指纹范围内；任何 `src/` 编辑都会前进它）。

本水线读数：

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 批量口径：全量 `./work/run-tests.sh` **806/806 PASS**；
  `./work/run-reject.sh` **146/146 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=56 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的
  声明顺序；`zfn-debug-info` 与 `branch-hints` 是按需工具，不在默认 56 门里。
- 门牙齿：`./work/gates/sweep.sh` **pass=183 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- zfn 调试信息：`check-zfn-debug-info.py` 在 Debug／ReleaseSafe／ReleaseFast 三档正例与
  `-fstrip`／ReleaseSmall 两档负例全部通过；`probe-zfn-debug.sh` 的 gdb 探针在 yield 前后读出
  参数、局部与隐藏名 `z_task`／`z_frame`／`z_result`，普通函数对照通过。

适用范围：本水线是 Debug 全量；发布档只跑了 zfn 调试语料（IR 门与 gdb 探针）与 `release-lowering`
门的钉住形状，不隐含三档发布套件通过；拒绝语料只在 Debug 跑过。
