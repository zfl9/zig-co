# 2026-10-27 傍晚交接（lowering 词汇收口；工作区已推送）

> **并发提示**：本档写作时同一工作树上还有另一个会话（ztask port 方向）。它留下了 3 个未提交
> 路径（见 §6），本档**没有**替它提交。动手前先 `git log -1` ＋ `git status` 复核，
> 不要顺手提交别人未落盘的文件。

> **2026-10-28 文档更名**：本档之后的一轮提交给活文档改了名 —— spec 是 `docs/z-spec.md`，
> 失败处理是 `docs/failure-handling.md`，术语表是 `docs/glossary.md`，台账是 `docs/open-issues.md`，
> 性能基线是 `docs/perf-baseline.md`，上游清单是 `docs/port-checklist.md`；本档里的 `zpass-*`
> 路径按这份对照读。当前水线与读数以 `docs/open-issues.md` §5 为准 —— 本档 §1／§5 的数字是
> 2026-10-27 的测量口径（语料此后增至 563）。与 lowering 有关的后续处置见 `docs/review-zlower.md`
> D182–D184；**账本拆分**已列为 `docs/open-issues.md` §3.1 的第一项。

## 0. 一句话状态

`z_lower` 这条线**没有活口**：功能面活台账无未关闭待办，验证器弧线四个决定点全部有结论，
按需放置的两个比率与槽位复用上界已实测并据此否决，`leaf/compositor` 与 `synthesize` 两轮词汇
清理已落地。下一位接手者要做的是**新目标**，不是收尾。

## 1. 硬状态

| 项 | 值 |
|---|---|
| HEAD | 本档所在提交（`git log -1`） |
| 源码指纹 | `711219edad6dd839e12d5633b8fe8ed992815033f68710ffdff331eecd7ae9fa` |
| 二进制 | 与该指纹同步（`cat work/zig-src/build/stage3/.source-stamp`） |
| 台账 | D1–D181，无缺号 |
| 闸 | **26**（`grep -cE '\|\| status=1$' work/run-reject.sh`） |
| 语料 | 正例 558、拒降 70、单元 70、探针 13（12 PASS ＋ 1 例文档化崩溃） |

## 2. 本段做了什么

| 提交 | 内容 |
|---|---|
| `907e49d4` | 水线补 D168／D174 两条、四个指纹从 detached worktree **复算**、台账首列三义写明 |
| `41da0796` | **13 道无证据的闸逐个证明会红**（D175），固化 `work/tools/gate-teeth-sweep.sh` |
| `8537fa5e` | **spills 按需比率**（D176）：8,365 候选 → 207 槽（2.5%） |
| `0ddbf5ec` | **locals 按需比率**（D177）：926 → 537（58.0%） |
| `5cd0cbef` | **槽位复用上界**（D178）：942 B 全语料 ⇒ 否决 |
| `8dd56954` | 跨端 MachO 修复（他人 `fac0ea38`）后在**新指纹**上复测四腿 ＋ sweep |
| `3bee2b3b` | 验证器弧线结案（D179）：P2 与语义 oracle 按判据不做 |
| `60c69cb9` | leaf/compositor 核对（D180）：一条 lowering 路 ＋ 残留清单 |
| `80c46ebe` | D180 清理：`compChildCall` → 子调用构造函数，8 处注释，port checklist §3 重写 |
| （本档） | D181：`synthesize` 词族从自有源码清除（见 §3） |

## 3. 四个关键决定

1. **槽位复用不做**（D178，按实测否决）。上界 `bytes - max_slot` 全语料 **942 B**（494 body，
   0.95 B/帧），且 **80.6% 的 body 只有 0 或 1 个本地槽** —— 共享对它们毫无意义。若重开，
   需要的证据是**语料形状改变**，不是更细的读数。
2. **P2（纯函数抽取）与语义 oracle 不做**（D179，用户裁定）。各留重开判据：前者需要"CFG／idom／
   可见性里一个语料抓不到的缺陷"；后者需要"一个编译期＋执行测试都抓不到、只有独立解释器能抓的错误类"。
3. **命名落在动词家族上**（D181）：`expand*`（相一展开）／`emit*`（发射序列）／`append*`（单条 AIR）。
   `synthesize` 描述的是**来源**而不是**动作**，从自有源码中整体清除（含 `spawnSynthesisTag` →
   `spawnExpansionTag`、"decode／synthesis 两半" → "decode／emit 两半"）。跨编译器对照
   （create／build／emit／lower）写在 D181。
4. **消息文本也是代码**：`failed to synthesize @Task() type` 改成 `failed to build …` 时，
   `work/tools/guard-coverage-allowlist.txt` 的 pin **必须同步**，否则守卫覆盖门按"未覆盖"报红。

## 4. 本段实测数据（全部可复现，见台账）

| 量 | 值 |
|---|---|
| spills | 8,365 候选 → **207 槽（2.5%）**；1,260 B / 12,207（10.3%），均帧 1.3 B |
| locals | 926 候选 → **537 槽（58.0%）**；3,753 B（30.7%），均帧 3.8 B，槽均 ≈7.0 B |
| 槽位复用上界 | **942 B**（494 body）＝ **0.95 B/帧**；0–1 槽的 body **398/494（80.6%）** |
| 帧组占比 | locals 30.7% ・ params 26.9% ・ child 23.9% ・ spills 10.3% ・ pc 8.1% |
| 三处对账 | `slots == frame_fields`（537/537）・槽字节 == 帧表（3,753）・与四阶梯之和差 15/15 |

## 5. 验证矩阵（哪个指纹跑了什么）

| 指纹 | 跑了什么 |
|---|---|
| `d60efd11` | 全量四腿 558/558 ＋ 70/70＋26 闸 ＋ 70/70 ＋ 12 探针（D178 收口） |
| `cad428d8` | 同上全量复测（他人 MachO 修复后） |
| `d9655194` | D180 清理：build ＋ 抽样 113/113 ＋ `run-reject.sh` rc=0 |
| `62c48578`→`711219ed` | D181 清理：build ＋ 抽样 113/113 ＋ `run-reject.sh` rc=0（两轮） |

**当前指纹只做过 build ＋ 抽样 ＋ 拒降全量**（用户裁定：无逻辑改动）。若下次改动落在逻辑上，
按纪律跑全量四腿；否则抽样足够，但"新总数"必须来自全量。

## 6. 留给下一个会话

**本轨（z_lower / 词汇 / 帧经济）无活口**。可选的两件小事：

1. 在 `711219ed` 上补一次**全量四腿**（纯注释改动，预期不变；做了就把水线数字换成全量口径）。
2. `docs/README.md` 的 sessions／discussions 计数需要在**两条轨的档都落盘后**统一 +1／+1
   （该文件当前被另一轨改动，本轨没有触碰）。

**另一轨（ztask port 差距清单）**：见 `docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md`
与其调研档 `docs/discussions/2026-10-27-task-ctx-pointer-recovery.md`。注意它的 §3.5（glossary 锚点
`synthesizeChildCall` 过期）**已由本轨 D181 修掉**，接手时不要再改；§3.4（README 水线数字）仍待做。

**未提交（属于另一轨，本档未替其提交）**：

- `docs/README.md`（修改）
- `docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md`（新增）
- `docs/discussions/2026-10-27-task-ctx-pointer-recovery.md`（新增）

## 7. 复现命令

```bash
# 状态
git log --oneline -3; git status --short
cat work/zig-src/build/stage3/.source-stamp

# 构建与四腿
./work/build.sh --incremental
./work/run-tests.sh                      # 558/558
./work/run-reject.sh                     # 70/70 ＋ 26 闸（rc=0）
./work/run-unit.sh                       # 70/70
./work/run-probe.sh                      # 12 PASS ＋ 1 例文档化崩溃（rc=1 属预期）

# 抽样（无逻辑改动时）
./work/run-tests.sh zcall spawn drain cancel

# 读数
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
python3 work/tools/frame-bytes-census.py "$(ls -td work/log/run-tests-* | head -1)"

# 闸牙与改名
./work/tools/gate-teeth-sweep.sh
python3 work/tools/rename-identifiers.py --verify-sweep <old> \
    --except docs/sessions/ --except docs/archive/ \
    --except docs/review-zlower.md --except docs/review-report.md --except docs/discussions/
```

## 8. 坑与教训（本段踩过的，按价值排序）

1. **"没改逻辑"不等于"不用跑门"**：改一个段头 banner 后 `check-section-map.sh` 立刻红
   （顶部导航图没同步）。改名/措辞也要跑 `run-reject.sh`。
2. **禁令词要用 `grep -i`**：第一轮只查 `synthesiz`，漏了 `Synthesize` 与名词 `synthesis`；
   补查后才清干净。清理类工作先定"词族"再动手。
3. **改消息文本会牵动 allowlist pin**：`guard-coverage-allowlist.txt` 的第一列是守卫消息原文。
4. **`$?` 不能接在管道后**（读到的是 `tail` 的状态）；**`tail -N` 会截掉刚加的那节**，
   看起来像"读数没打出来"。先 `grep` 再下结论。
5. **并发工作树**：别人可以在你跑测试期间改 `docs/README.md`／新增档。提交时**只 `git add` 自己
   的路径**，并读一遍 `git status` 区分归属。
6. **改名要扫四类引用**：源码标识符、docs 活锚点、工具文本、历史叙述。历史叙述用
   `--except` 显式豁免（与 D174 `later_segment` 同例），不要假装它们不存在。
7. **重命名走 `rename-identifiers.py`**，不要手写替换；`--dry-run` 先看计数。
8. **注释重排后要复读 diff**：本段两次把折行写坏（丢了主语、留了孤行），都是 diff 复读时抓到的。

## 9. 边界

本档是索引，不是判据：读数与理由在 `docs/review-zlower.md` D176–D181，活状态在
`docs/zpass-open-issues.md` 的水线与待办节，日志形状在 `docs/zpass-policy.md`。
