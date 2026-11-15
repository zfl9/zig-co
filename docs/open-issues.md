# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

以下条目来自 2026-11-11 的跨挂起基础设施盘点，详细机理、探针源码与对照读数见
`docs/discussions/2026-11-11-cfg-infrastructure-review.md`。盘点同时确认：跨挂起判据与
`.alloc` 地址流各自只有一个入口；`dominatorIntervals` 是发射后验证器，不是第二套放置判据；
pre-plan body 扫描器的 reach 同步归 `docs/maintenance.md` §1.2.2。这几项不单独立项。

### 直投 store 的目的地只认「帧 `alloc`」与「interned 常量」两种形状

**症状**：`storeDestinationSurvivesResume` 放行两种目的地——帧提升的 `alloc`（`rewriteStorage`
把它的 uses 重指向序言派生的 field pointer），以及前端 interned 成常量的地址（全局的存储、
匿名声明的存储，以及从它们出发的 `field`／`eu_payload`／`opt_payload` 投影）。**有槽形参**
不在其中：`fn body(p: *T) { p.f = zcall ...; }` 里 `p` 被 `.arg` 换成形参 load（`param_rewrite`），
而该 load 的落点由 `rewriteStorage` 按 reader 的执行位置决定，可能是 reader 旁而不是序言，
于是判据看不见它、退回 caller-side slot（`direct=0 stack=1`）。

**机理**：判据问的是「这个地址在续点之后是否仍指向同一个存储」，而形参 load 的**放置四态**
（reader 旁／cleanup entry／容器 preheader／序言）里只有序言与容器 preheader 支配所有
continuation。`rewriteStorage` 跑在 `SlotLayout.init` **之后**，所以那条 load 的落点不在
准入时可得的信息里——这不是漏判 an `alloc`，是判据与放置发生在两个相反的阶段。

**修法**：把「形参 load 的落点」提到判据能问的地方，二选一。
1. 在 `SlotLayout` 里先算出序言派生的 load 集合（而不是等 `rewriteStorage` 现排），让准入读它；
提交前要把「同一 load 的落点」在两个阶段之间保持同源，否则会得到两套互相矛盾的放置。
2. 保留当前顺序，把准入改成**发射后复核**：`rewriteStorage` 排完 load 后回查每个 admitted
的 store 目的地是否确实由序言派生，不满足就撤回。代价是 `store_filled` 的写入要挪到
`BodyPrologue`，`collectCallTails` 的输入随之变化，比 1 牵动更多。

**先决**：先量出这条能拿到多少——语料里 store 形状的 `zcall` 消费者共 17 例，其中形参目标
0 例（`grep -rnE '^\s*[a-zA-Z][a-zA-Z_0-9.]*(\[[^]]*\])?\s*=\s*zcall' tests/*.zig`），
所以当前语料给不出收益读数。要先有一个真实负载形状（例如把 `*T` 形参直接写字段的 handler
型 zfn）才能判断值不值。

**验收**：形参目的地在该 load 由序言派生时得到 `direct=1`，load 落在 reader 旁时仍
`direct=0 stack=1`；两种落点各一条钉子，`check-placement-reach.py` 的精确计数随之加行；
`zcall-store-delivery-*` 六例读数不变（`prologue-stable`／`global-target` 仍 `direct=1`，
其余四条仍 `direct=0 stack=1`）。

**参考**：`docs/maintenance.md` §1.2.8（形参 load 的放置四态）；
`storeDestinationSurvivesResume` 的注释（为什么现在是这两种形状）。

## 2. 当前水线（唯一基准）

指纹 `caddf8bbaa70a0774d2e04fdc9b4066475da2dd97ee45d42d777eb9a7ea5a905`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-15）：`./work/build.sh` **BUILD OK**（增量 3m36s）；
`./work/run-unit.sh z_lowering` **41/41**；`./work/run-tests.sh zcall-operand-read-direct`
**1/1 PASS**；`./work/run-tests.sh value-container loop-carried local-derived-address`
**7/7 PASS**；`check-placement-reach.py` 与 `check-local-address-reach.py` 单跑通过（新 pin
`zcall-operand-read-direct: direct=3 frame=0`；直投 store 六例读数不变）；四道文档门
（section-map / source-doc-refs / spec-refs / glossary）单跑通过。上一个全量水线 `18ddd24b…`
的 688/688、89/89、100/100、11/12 覆盖同一份分类器代码；本指纹相对它只多出测试、测试注释与
文档（新增 case 单独 PASS），按纪律不把这些读数搬过来。全量矩阵、拒绝、探针与 `gates.sh` 汇总
未在本指纹复跑；上面的门是单脚本运行，不是全门汇总。

ReleaseSafe / ReleaseFast / ReleaseSmall **未在本指纹复跑**，不隐含通过。

本指纹上的两个钉子把直投 store 的准入从两侧钉住：`tests/zcall-store-delivery-global-target.zig`
（interned 常量地址 ⇒ `direct=1`）与 `…-threadlocal-target.zig`（`threadlocal` ⇒ `direct=0 stack=1`），
精确计数以 `check-placement-reach.py` 为准，本次单跑通过；帧字节读数未在本指纹重新采集，
`perf-baseline.md` §2.26 的读数属于上一个水线。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
