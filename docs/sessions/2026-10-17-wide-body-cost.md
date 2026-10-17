# 2026-10-17 宽体代价修法 —— 宽度轴 14×/23×、跨 append 视图修复、深层轴复测待办

> 承接 `docs/sessions/2026-10-16-handoff-evening.md` 之后的 `switch ... continue` 真支持落地（止于
> `f08e2fe3`，指纹 `f49c0853`）。本轮（本机）做的是报告里「**z_fn 的代价还有一条宽度轴，256 包线不覆盖它**」
> 条目的 **①**：先把热点测准（不是按记录推断），再改，再以差分 oracle 证等价，最后落账。中途还发现并修掉了
> 一条**跨 append 的陈旧视图读**（借出审计的门一直是红的，被管道的 `tail` 掩盖）。

## 水线（当前）

- 正向 **538/538**、reject **63/63**（annotation `64 matched / 0 mismatch / 0 uncovered`、pseudo residue OK、
  guard coverage `30/25/0/5`、**借出审计 0 findings**、操作数审计 `902 指令 / 6 pin`、air lockstep
  `tags=222 narrow=35 overrides=35 cited=8 arms=195`、walk lockstep `222/218/222/33/4`、载体门
  `pseudo=2 container=2 spill=104`、demote `loop_carried=9`）、单测 **64/64**、anchors **83 searched=5 stale=0**、
  `tests-probe/` **7/7 PASS**（本轮新入的 7 个计时探针：4 个宽体 + 3 个深层）。
- stage3 指纹 `0.15.2+ztask.2f239bc24a8c9958335e069cd36eb6b40c44219d13f4f0422a64844ce0c0937a`（短号 `2f239bc2`）。
- 代码两笔：`aaff3802`（视图修复）、`31775c83`（性能修法）；文档笔紧随其后。工作树在代码笔后是干净的。

## 归因（先测量，再动手）

记录里当初把宽度代价归给「`commonLoopBody` 的每对祖先爬链」（那确实是深层轴的 eu-stack 证据），但实测不是它：

- 临时相位计时器（构建 `db915eaa`，随后删除）：`perf-wide-arms-400` 的 **72.04s 里 `spillAnalyze` = 70.4s**
  （survey 2ms、plan-build 1ms、lower-tries 2ms、order-walk 4ms、promote 1ms）；`verifyEmittedBody` 不在其中。
  相位夹逼记下的「67 秒无日志空档」由此获得精确落点。
- `spillAnalyze` 内 pair 计数：`defs=408 × insts=2824 ⇒ pairs=1 152 192`，其中 **99.8% 进入 `useIsLoopCarried`**，
  而它当时**先**跑 `subjectRedefinedBefore` —— 那会扫读用户所在整个 body（脊上用户 ≈400 成员）
  ⇒ ≈4.6×10⁸ 次哈希查找 ≈ 那 70s。

## 两处修法

1. **求值顺序**（`useIsLoopCarried`）：先问廉价半 `stationRunsAfterUse`（两次位置查 + loop 祖先比较），
   昂贵的 `subjectRedefinedBefore`（整 body 扫描）只在必要时跑。布尔等价（`!A && B` ≡ `B && !A`），
   且**调用方的 pair 循环本身未动** ⇒ 每对的答案与 decline、报文逐位不变。
2. **loop 祖先链**（即记录的 ①）：`Survey.BodyInfo` 增 `enclosing_loop`，在全部体登记后**按 id 一趟**填好
   （`assert(parent < body_id)` 钉住“父先于子”）；新 `Survey.innermostLoop`；`commonLoopBody` 改为
   **两条预计算链的锁步外走**（相等即真；较深一侧外走一格；任一侧为空即假）⇒ “不在任何循环里”**O(1)** 早退，
   否则 O(loop 深度)，**零 `body_of` 查找**（旧实现按对沿 `parentBody` 逐层爬，每层一次哈希）。

**等价性证据（Δ0 差分）**：临时以 `ZIG_CO_AUDIT_LOOP_ANCESTRY` 同时挂上旧爬链实现并断言两侧答案一致 ——
全量语料（538 例）+ 两个宽体形状（1.15×10⁶ 次查询）**零断言**；oracle 与计时器随后全部删除（源码 0 残留）。

## 读数（Debug、`-fno-emit-bin`、每测一个全新 cache）

| 形状（`tests-probe/`） | 修前（`f49c0853`） | 修后（`a1edaac4`；终态 `2f239bc2` 同值） | 倍数 | plain 对照 |
|---|---|---|---|---|
| `perf-wide-arms-400.zig` | 72.04s | **5.03s** | 14.3× | 2.53s（修前修后同值） |
| `perf-wide-sequence-400.zig` | 133.32s | **5.71s** | 23.3× | 2.53s |

复现：

```bash
work/zig-src/build/stage3/bin/zig build-exe tests-probe/perf-wide-arms-400.zig \
    --cache-dir work/tmp/timing/cache-arms --global-cache-dir work/tmp/timing/gcache -fno-emit-bin
```

相位分解需重插计时器（仪器说明见 `docs/zpass-perf-baseline.md` §2.6）。

## 顺带修掉：两处跨 append 的陈旧视图读（`aaff3802`）

「switch-continue 真支持」给 loop switch 的槽取类型时用了 `emitPlan` 入口绑定的 `view`（`airViewOf(sema)`
的**快照**），而 `lowerTries` 追加 stand-in 会移动指令数组 ⇒ 帧槽类型与序言槽指针类型那两处读的是**旧切片**。
借出审计（`work/tools/audit-borrows.py`）的 `use_after_growth` 正是为这类形状设的门，它在 `55fe7e9c` 之后即为红 ——
当轮水线只看 `tail` 的汇总行（reject 计数与其余门全绿、报错行被截掉）⇒ 未被察觉。**此后一律核对 `run-reject.sh`
的退出码。** 现在两处各取 `airViewOf(sema)`，并在绑定处写明“首次指令追加即失效，此后只可用于走活 `extra`
指针的读（`getMainBody`）”。

## 探针与文档

- `tests-probe/perf-wide-{arms,sequence}-400.zig` + 两个 `-plain` 对照（宽体档）+ `perf-deep-100-{buried,top,plain}.zig`
  （深层档，由 `work/tools/gen-deep-shape.py` 生成；本轮入 staging，README 增「timing class」节；
  运行 `./work/run-probe.sh -j8 perf-`；全量探针 7/7 PASS）。
- 报告：宽度轴条目补处置节（归因、两半修法、Δ0、残余、与包线的独立关系）；「站点埋在深处」条目补 ① 已落地与
  **深层轴复测**（结项）；switch-continue 条目补视图修复的追补；报告末「仍是开放的」行改写。
- `docs/zpass-perf-baseline.md` 增 §2.6（wall-clock 仪器口径 + 读数 + 相位分解）并改 §4 的“未测 wall-clock”行。

## 深层轴复测（本轮完成）

记录里「站点埋在深处时编译时间随深度超线性增长」的那条轴，机制与本轮修法同源（同一条 owner 链爬链，
eu-stack 里 36/46 个最内帧落在 `parentBody`）。当年的形状探针已不在树内 ⇒ 用 `work/tools/gen-deep-shape.py`
重建同形三档（埋站 / 顶层站 / plain 对照；三档只差站点位置），在同机重测；包线外那一档两侧都需临时把
`max_body_nesting` 抬到 1e6 的构建（用完即回退，指纹复原到 `2f239bc2` —— 与水线所跑的产物同一）。

| 形状 | 修复前 | 修复后 | 差值（埋站−顶层站） |
|---|---|---|---|
| 100 层（包线内，shipped 二进制） | —（异构建旧对照 5.7s / 4.9s） | 埋站 **2.967s** / 顶层站 **2.966s** / plain 2.534s | **1ms**（旧对照 0.8s） |
| 400 层（包线外，临时抬包线） | 埋站 **78.15s** / 顶层站 **105.98s** / plain 2.66s | 埋站 **5.82s** / 顶层站 **5.69s** / plain 2.57s | **0.14s**（修复前 28s，且方向相反） |

⇒ 400 层两档从 78s / 106s 降到 5.8s / 5.7s（13.4× / 18.6×）并**收拢到同一条线**，站点埋深不再有代价；
包线内 100 层本来就是 1ms 级。⇒ 抬包线的前置（先把深度代价压平）已满足；**包线取值仍是独立决策**。
读数与生成器见 `docs/zpass-perf-baseline.md` §2.6。

## 下一步（未完成）

1. ~~深层轴复测~~ **已完成**（见上节；`work/tools/gen-deep-shape.py` + 临时抬包线构建，两侧数字同机）。
2. **残余常数**：②`body_of`/`pos_of` 稠密数组（pair 循环仍是 `defs × insts`，2824 指令时 ≈1.2s）；
   ③站点子树最大位置（`stationRunsAfterUse` 仍是“每对 × 每站”线性扫）——留给站点密集的极宽体。
3. **包线取值**（独立一项）：① 落地后“抬包线之前先修代价”的前置已满足，但决策需要**宽 × 深同时在内**的形状读数。
4. 杂项：`work/tmp/timing/` 是计时缓存（gitignored，可随时清）。
