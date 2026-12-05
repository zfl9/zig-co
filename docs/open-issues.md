# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

无。

## 2. 当前水线（唯一基准）

指纹 `36f10d75f165ee47e28b182d65c4736a906e909e1f6506a5c4d5c86cbbad8787`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-06 收口）：下面每个读数都在这一指纹上取得，不混入其它树的数字。当前树的指纹以
`build/stage3/.source-stamp` 为准（`docs/` 不在指纹范围内；任何 `src/` 编辑都会前进它）。

本水线读数：

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 批量口径：全量 `./work/run-tests.sh` **808/808 PASS**；
  `./work/run-reject.sh` **146/146 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=56 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的
  声明顺序；`zfn-debug-info` 与 `branch-hints` 是按需工具，不在默认 56 门里。
- 门牙齿：`./work/gates/sweep.sh` **pass=183 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- 按需工具：`check-zfn-debug-info.py` 在 Debug／ReleaseSafe／ReleaseFast 三档正例与
  `-fstrip`／ReleaseSmall 两档负例全部通过；`probe-zfn-debug.sh` 的 gdb 探针在 yield 前后读出
  参数、局部与隐藏名 `z_task`／`z_frame`／`z_result`，普通函数对照通过；`check-branch-hint.py`
  在 pre-opt IR 上通过，覆盖 lowered 分支的 `!prof` 权重、扁平 `z_cond_br` 的 cold 降级、
  `try`／`try_cold` 成对形状与 payload 读的成功侧落点。

适用范围：本水线是 Debug 全量；发布档只跑了 zfn 调试语料（IR 门与 gdb 探针）与 `release-lowering`
门的钉住形状，不隐含三档发布套件通过；拒绝语料只在 Debug 跑过。
