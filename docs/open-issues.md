# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### zfn 体内 `try` 的隐式分支提示未保留

**当前状态：** 普通函数里的 `try` / `try_ptr` 由后端 `lowerTry` 发射错误分支，带 `.unlikely` 权重（`try_cold` / `try_ptr_cold` 另带 `.cold` 假设）。zfn lowering 把 `try` 拆成 `is_non_err[_ptr]` 与 payload 替身，但 `Emitter.emitTryArm` 合成的 `z_cond_br` 传的是空提示，且不区分四个 try tag；于是 lowered zfn 的 pre-opt IR 里这条错误分支既没有 `!prof` 权重，也没有 cold 标记。运行时结果不变，丢的是优化器可见的边权重/冷块信息。

**要做的事：** 把原 tag 的提示搬到合成的分支上。该分支的条件是 `is_non_err`，then 是 continuation，else 是错误臂，所以普通 try 对应 `.then_prong = .likely` / `.else_prong = .unlikely`（与 `lowerTry` 的 `.else_likely` 同权重顺序）。`try_cold` 的 `.cold` 不能沿用同一写法：`closed-issues.md` 的“`cold` 的 per-edge 落点”裁定仍成立，扁平 `z_cond_br` 的目标 label 入口块被多个跳转共享，块级 `llvm.assume` 会误伤无关路径；要么保持该边界并只在权重上恢复普通 try，要么按那条的重开判据做 per-edge thunk / 前驱证明后再恢复 cold。用户裁定（2026-12-06）：这条提示应加回来。

**完成判据：** `tests/zfn-branch-hint.zig` 增加 ordinary / zfn 成对的 `try` 与 `try_cold` 形状，`work/gates/check-branch-hint.py` 读 pre-opt IR 断言 lowered 一侧的 `!prof` 权重与 ordinary 一侧一致，并对 cold 一侧明确断言“保留”或“按裁定不保留”的落点；只跑程序返回值不算完成，因为提示丢失在运行时不可见。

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
