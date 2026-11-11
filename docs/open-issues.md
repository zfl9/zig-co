# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

没有 open 条目。

新症状先登记为条目再动手，写明症状（可复现的命令或用例）、机理（哪张表／哪条边／哪段代码）、
修法、验收（钉子）与回归钉。准入以 `z-spec.md` §5.2 的窄拒绝清单为唯一的语义性拒绝；其余
“只准入 X”按 **NYI** 登记。结果位置与任务字段的良构条件见 `z-spec.md` §1.1、§5.2。

## 2. 当前水线（唯一基准）

指纹 `976ec878946dc18600aa694d830b3a1255fb6f583670d042d8e0743702ce608d`
（`cat build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。

本指纹上的读数（2026-11-11）：`./work/build.sh` **BUILD OK**；`./work/run-tests.sh` Debug
**677/677 PASS**（批量 unit）；`./work/run-unit.sh` **82/82**；`./work/run-reject.sh`
**100/100 REJECT**；`./work/gates.sh` **41/41 pass / 0 red / 0 skip**；`./work/run-probe.sh`
**11/12**（唯一 CRASH 是 `tests-probe/void-switch-plain.zig`：零位 loop-switch 操作数在普通函数里
本来就致命，它是对照而不是回归）；`tests-bug/` 空。ReleaseSafe／ReleaseFast／ReleaseSmall
**未在本指纹复跑**，不隐含通过。

指纹与读数只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据），
不拿旧指纹对账。更早的水线与每轮读数在 git 历史里。
