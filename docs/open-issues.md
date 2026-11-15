# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

**无。**

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

最近关闭的一项（直投 store 的形参目的地）不需要在这里复述：判词在 `z-spec.md` §6.4 的“结果传递”
不变量、`storeDeliveryDestination` 的注释，以及八个 `tests/zcall-store-delivery-*` 钉子与
`check-placement-reach.py` 的精确计数里。

## 2. 当前水线（唯一基准）

指纹 `31826590b0c37f0931abc012575e839011373ceaf0f9f3f2cfb19d121c72942f`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m33s）；
全量 `./work/run-tests.sh` **691/691 PASS**（Debug，批量，`ZIG_CO_ZFLAGS="--debug-log z_lowering"`）；
`./work/run-reject.sh` **100/100 REJECT**；`./work/run-unit.sh z_lowering` **41/41**；
`./work/gates.sh` **pass=43 red=0 skip=0 (total=43)**。八例 store-delivery 钉子的精确读数
（`check-placement-reach.py`）：`param-target` 与 `param-target-loop` **`direct=1 stack=0`**，
`derived-param-field` **`direct=0 stack=2`**，其余五例不变（`prologue-stable`／`global-target`
`direct=1`，`derived-index`／`derived-field`／`threadlocal-target` `direct=0 stack=1`）。

逐例仪器遍（`ZIG_CO_NO_BATCH=1`，691 例，目录 `run-tests-1115-121643`）：679 例有帧／1,216 帧、
组和 **13,234 B**、均帧 14.1、`padding` 3,926；`call-result-placement
total=355 direct=74 stack=213 frame=68`；`locals-placement total=8,228 frame=774`；
`register-value-placement total=7,115 frame=229`。口径与读法见 `perf-baseline.md` §2.28。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
