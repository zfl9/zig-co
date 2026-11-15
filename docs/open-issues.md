# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

### `threadlocal` 目的地在跨线程 drive 上写入错误实例

**症状**：`tests-bug/threadlocal-store-cross-thread.zig`（`./work/run-bug.sh threadlocal` → RUNFAIL，
`error.WorkerStoreLost`）。形状：`threadlocal var g` 由 zfn 里 `g = zcall idx(42)` 写入，任务在 A 线程
驱动一次停住、交给 B 线程驱动到完成；实测 `worker_g=0 main_g=42`——B 的 drive 把值写进了 A 的实例。

**机理**：两层，第二层才是错码。

1. 准入的 `.nav`-threadlocal 支是**死代码**：`Sema.analyzeNavRefInner` 对 threadlocal（以及
   dllimport、pcrel extern）不 intern 常量指针，而是发 `runtime_nav_ptr` 指令，所以这个目的地由准入的
   **指令支**拒掉，`constAddressSurvivesResume` 的 `isThreadlocalNav` 永远问不到。代码注释已写明它是
   “a rule rather than an observation”，但 `tests/zcall-store-delivery-threadlocal-target.zig` 钉的是
   指令支，不是 threadlocal 规则。
2. 退回 caller-side slot 后，那条 store 的**目的地**是一个跨挂起读：`runtime_nav_ptr` 被当成普通定义，
   `analyzeSpills` 把它的值停车进 frame 的 `locals` 槽，续点多一次 load 再用。地址因此被冻结成“算它的
   那次 drive 所在线程”的实例。IR 可直接看：`--verbose-llvm-ir` 里是
   `store ptr @…g, ptr %frame_slot` … `load ptr, ptr %frame_slot`。准入的拒绝只挡住 `direct` 路径，
   不触及这条冻结。

**先决（契约未定）**：`z-spec.md` 与 `lib/std/ztask.zig` 都没写“一个 task 的 drive 必须同线程”；
`z-guide.md` 的分配器建议里出现“任务不跨线程”，而准入的注释以“driver 可能换线程 resume”作拒绝理由。
两者矛盾，而现行实现（冻结地址）隐含假设同线程。二选一：

- **thread affinity**：冻结是对的 ⇒ 准入的 threadlocal 理由改写成“保守地损失一次优化”，spec 补一条
  契约（跨线程顺序驱动属于契约外，与“重驱终态”同性质）。只改文档与注释，不动代码。
- **任意线程可顺序驱动**：冻结是错码 ⇒ `runtime_nav_ptr` 要成为**可重算**定义：不占帧槽，读者各自
  重算（或每个 drive 在序言发一份，让所有续点都支配它）。同一修法顺带治 dllimport／pcrel 的同类冻结
  （那两个地址进程内稳定，冻结只多花一个槽，不影响正确性）。

**修法**：若选可重算，在 `analyzeSpills`／`placeReads` 给 `runtime_nav_ptr` 一档：读者前重新 append
一条同 payload 的指令（与形参 load 的重读同形），或序言发一份并重定向全部读者。

**验收**：`tests-bug/threadlocal-store-cross-thread.zig` 转正（`worker_g=42 main_g=0`）；该形状的
`register-value-placement`／`frame-bytes` 变化记进 `perf-baseline.md`（可重算档省掉那 8 B 指针槽）。

**回归钉**：`tests/zcall-store-delivery-threadlocal-target.zig` 仍 `direct=0 stack=1`；其它
`runtime_nav_ptr` 形状（dllimport／pcrel，见跨编译探针档）从帧槽换成每读者重算后不得掉进新裂口——
它们没有线程依赖，同档处理即可。

**参考**：`src/Sema.zig:33182`（`runtime_nav_ptr` 的产生条件）、`src/codegen/llvm.zig:8601`
（`airRuntimeNavPtr` 走 `lowerNavRefValue`，返回 global 常量）、准入的 threadlocal 段；
`docs/z-guide.md` 的分配器建议段（“任务不跨线程”）。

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
