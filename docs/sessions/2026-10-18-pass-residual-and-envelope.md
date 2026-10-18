# pass 余量普查与包线取值（2026-10-18）

④ 之后，宽度轴的「每定义 × 每指令」代价已经消失（`b047167e`）。这一轮问两件事：**剩下的 pass 时间
落在哪，还有没有别的二次项**；以及**包线该取多少**（记录里 2026-10-15 的门槛「先做 R3-11，再谈取值」
已由 ①+②+④ 与深层轴复测满足）。普查查出了 pass 里唯一的超线性项——验证器的支配检查——这一轮把它
一并重写了（结论三）。

## 方法

临时给 `emitPlan` 装相位计量（`ZIG_CO_AUDIT_PASS_COST` 门控的 `PhaseCost`，`log.debug` 打出每段
微秒数），并在 `zLowerFnBody` 入口与 `ZSnapshot.capture` 处各加一个总时长标记；同一个构建另在
`gen-deep-shape.py` 上加 `--width W`（每层多 W 条 `x +%= …`），以生成「宽 × 深」同时在包线内的形状。
仪器构建 `6b264d5f` / `0c7126c2`，读数取完 `git checkout HEAD -- work/zig-src/src/z_lower.zig` 复原，
重建后指纹回到 `49db2513`（= ④ 的水线产物）；仪器未入库。每个形状一个全新 cache、`-fno-emit-bin`。

相位边界：`plan`（survey + planBuild + 漏报扫描 + planAudit）/ `prep`（作用域门到跨挂起分析之前）/
`tries`（lowerTries）/ `order`（段与位置表 + 体序 walk + drain）/ `spill`（溢出分析含 ④ 的索引）/
`frame`（帧推导含提升/降级扫描 + `frame.audit`）/ `wire`（帧访问、结果指针、store 落位、入口分派）/
`emit`（`Emitter.emitBody`）/ `verify`（`verifyEmittedBody` + `setMainBody`）。

计数口径：`zfn` 标记在主函数的 hook 处成对出现，而 `@spawn` 会让被 spawn 的 z_fn 在主函数的 hook
**内**被分析 ⇒ 标记是嵌套的，不能求和；下面取最外层那一次（arms-400 的 907ms 已包含 z_fn 的 900ms）。

## 读数一：四个热点形状的相位分解

| 形状 | pass 总 | verify | 其余各相位 |
|---|---|---|---|
| `perf-wide-arms-400` | **907ms** | **884ms** | plan 1.7 · prep 1.4 · tries 0.3 · order 2.5 · spill 0.7 · frame 1.0 · wire 1.1 · emit 2.6 · capture 0.1（ms） |
| `perf-wide-sequence-400` | ≈1052ms | **1042ms** | plan 1.4 · prep 1.0 · tries 0.2 · order 2.1 · spill 0.8 · frame 0.9 · wire 1.0 · emit 2.9 |
| `perf-station-dense-100` | 15.1ms | 12.8ms | 其余全 ≤0.6ms |
| `perf-deep-100-buried` | 66.5ms | 64.5ms | 其余全 ≤0.4ms |

对照组 `perf-wide-arms-400-plain`（同形普通函数）的 hook 总时长 16.3ms ⇒ arms-400 的 pass 自身
≈**0.91s**；墙上时间差 1.44s 里剩下的 ≈0.5s 是前端为 z_fn/spawn 形状多做的事，不是 pass。
结论：**pass 的残余就是一处 —— `verifyEmittedBody`（占 97%～99%）**，其余相位合计个位数毫秒 ⇒
宽度轴与深度轴都没有第二个二次项。

## 读数二：宽 × 深矩阵（全部在当时的 256 包线内的形状）

| 形状（源级 × 每层语句） | 墙上 | pass 总 | verify |
|---|---|---|---|
| `gen-deep-shape.py 32 --width 4` | 3.33s（前端主导） | 17.1ms | 15.6ms |
| `64 --width 4` | 2.80s | 64.4ms | 61.3ms |
| `100 --width 0`（= 既有探针） | 2.84s | 65.1ms | 63.2ms |
| `100 --width 4` | 2.93s | 146.1ms | 141.7ms |
| `100 --width 16` | 3.17s | 366.2ms | 354.8ms |
| `128 --width 4` | 3.02s | 235.8ms | 230.3ms |
| `240 --width 4/16/32` | 2.8s **rc=1** | —（超 256 包线，pass 未进相位） | — |
| `240 --width 32`（plain 对照） | 2.77s | — | — |

两条结论：① 包线内**任何形状的 pass 都在亚秒级、且只有 verify 长**（`verify ≈ 块数 × 指令数`，
是其唯一超线性项）；② 超包线的形状是「秒级拒绝」而不是「分钟级编译」——240 源级 × 32 语句（4MB 源）
失败也只用 2.8s，且与同形 plain 对照（2.77s）几乎相同 ⇒ 代价全在前端。

## 结论一：包线的换算与取值 ✓（`max_body_nesting` 256 → 1024）

* **换算比 = 2 体层/源级**：一个嵌套的运行时 `if` 计入它的 `then` 与 `else` 两个体。实测（256 档）：
  128 源级 rc=0、**129 源级 rc=1**（报文 `deeper than 256 levels`）⇒ 256 体层 = 128 源级。
* **理由重写**：原注释用「spill pair loop 每定义每指令」与「body-count 自检」论证包线，两者都已不存在
  （④ 删了前者；后者是 `assertLowered` 里的死网）。新注释写实测事实：前端自身的递归才是源级嵌套的
  实际上限（400 层可分析、几千层先在 AstGen 崩），而 pass 对指令线性（当时 verify 是例外，结论三已把
  它重写成支配树，常量 doc 随后也跟着改）⇒ 包线是 **fail-fast 策略**而非峭壁；宽度不在其覆盖内（套件
  里的 400 臂探针体数已经超过这个上限）。
* **取值 1024**（≈512 源级）：合法程序零拒绝是总目标，旧值 256 会把 129～512 源级的合法程序拒掉；
  1024 与套件里已有的 400 臂探针同量级（1201 体），没有引入新的代价。
* **冒烟**：129 源级 rc=0（旧包线下被拒）、400 源级 rc=0 且**跑通**（输出 `ok 7`，与既有 100 层探针
  逐字相同）、520 源级干净拒绝（`deeper than 1024 levels`）。水线 538 / 63（各门同基线）/ 64 / 8；
  指纹 `a5fd8c08`。

## 结论二：三项挂账按实测关闭

* **③ 站点子树最大位置**：其调用点（`stationRunsAfterUse`）落在 `spill`/`order` 相位，实测 ≤2.5ms
  ⇒ 无价值，关闭。
* **⑥ 的 `.local` 半边**：其唯一查询点（提升/降级扫描里的 `.local` 屏障）落在 `frame` 相位，实测
  ≤1.0ms ⇒ 无价值，关闭（连同「每 alloca store 列表」的设计一并撤销）。
* **降级扫描（普查漏记的「每候选 alloca × 全指令」`.find` 扫）**：同在 `frame` 相位 ≤1.0ms ⇒ 关闭。

三者的共同前提是套件里没有「多取址局部 + 宽体」的形状；若将来出现，重新量一次即可（读数一是方法）。

## 结论三：验证器支配检查重写 ✓（已落地）

`verifyEmittedBody` 的支配关系原来逐块问一次：把候选块的出边割掉做一次可达性（每个「定义块 × 使用块」
对都重算，且每次可达性还要重扫一遍经过的块），再为每个块物化一遍「支配它的块的全体定义」（块数 ×
指令数的哈希插入）。实测这是 pass 里**唯一**剩下的超线性项（arms-400 884ms / 907ms、seq-400 1042ms /
1052ms，其余相位合计个位数毫秒）；它在任何构建模式下都在跑（不是 `std.debug.assert`，而是显式 `if` +
decline 的自检），所以用户侧编译大 z_fn 会付这笔钱。

改造后的形状：

* **边表建一次**：`blockTargets` 的结果进 CSR（每块一段），不再按需重扫块。
* **一次支配树**（`dominatorIntervals`）：反向后序（深度优先一次得到后序，倒读即反向后序）+ Cooper/
  Harvey/Kennedy（用已定型前驱求交，迭代到不动点；发射体是 pass 自己的输出、可能把同一臂体嵌两次，
  所以用不动点而不是假设可归约），再由子表一次 DFS 得到**前序区间** `tin`/`tout`（入口到不了的块留
  哨兵，任何区间测试都命中不了）。
* **可见性改成谓词**（`VerifyVisibility.contains`）：定义块支配使用块（区间包含）∨ 同块且更早（标签
  除外）；入口到不了的块对「块外一切定义」答 true——与旧的逐块可达性答案一致（那种块本来就从入口的
  道路里掉出去了）。每个块只走自己的区间（原来每块都把整条体扫一遍）。

等价性论证：旧的两条规则（支配块的定义 ∨ 同块更早的定义）与谓词逐条对应；「D 支配 B」与「割掉 D 的
出边后 B 不可达」在所有可达对上等价（标准支配关系），入口到不了的块按上面的规则单独处理。

证据：

* 临时差分 oracle（`ZIG_CO_AUDIT_VERIFY_VISIBILITY`，验证后删净）：对同一块重建旧的支配位集与物化
  集合，与谓词逐块比对（集合大小 + 逐个成员），分歧即 `ice`。
* **阳性对照**：把参照侧条件反转后重建，跑一个多块用例立刻 panic（`verify-visibility divergence`）
  ⇒ oracle 确实在跑，不是死码（一个从不触发的审计什么都证明不了）。
* 零分歧：538 正向语料 + 5 个热点形状（arms-400 / seq-400 / 站点密集 / deep-100 埋站 / 顶层站）；
  删净后 `grep -c verifyVisibility` = 0，重建指纹 `1fc4a77b`。

读数（fresh cache、`-fno-emit-bin`、两次取样，单次噪声 ±0.15s）：

| 形状 | 重写前 | 重写后 |
|---|---|---|
| `perf-wide-arms-400` | 3.97s | **2.79 / 3.16s** |
| `perf-wide-sequence-400` | 3.84s | **2.82 / 2.88s** |
| `perf-station-dense-100` | 2.79s | 2.80 / 2.88s |
| `perf-deep-100-buried` | 2.82s | 2.81 / 2.82s |

arms / seq 各降 ≈0.8–1.0s，与仪器给出的 verify 884ms / 1042ms 吻合；站点密集与 deep-100 的 verify
本来就只有十几毫秒，落回噪声里。水线（`1fc4a77b`）：538 / 63（annotation `63·64·0·0`、pseudo 无回退、
guard `30·25·0·5`、借出 0、air lockstep `222·35·35·8·195`、walk lockstep `222·218·222·33·4`、
operand audit `902·6`）/ 64 / 8。

## 复现

```bash
# 形状（宽 × 深，均在包线内）
python3 work/tools/gen-deep-shape.py 100 buried --width 16 > work/tmp/env/d100w16-buried.zig
# 计量（需临时仪器：PhaseCost + zLowerFnBody/捕获标记）
ZIG_CO_AUDIT_PASS_COST=1 work/zig-src/build/stage3/bin/zig build-exe <shape>.zig \
    --cache-dir <fresh> --global-cache-dir work/tmp/timing/gcache -fno-emit-bin --debug-log z_lower
# 包线换算比
python3 work/tools/gen-deep-shape.py 129 buried > work/tmp/env/d129.zig   # 旧 256 档下应被拒
```
