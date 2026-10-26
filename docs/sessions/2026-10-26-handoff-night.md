# 2026-10-26 夜交接（家 → 办公室；注释普查收官 ＋ 按需提升机制定档）

> 承接 `2026-10-25-handoff-home.md`。当晚是**回家后追加一轮**：注释普查做了两轮补充，
> 然后把"按需提升到 frame"这件事从头查清并定档。
> 交接时 `HEAD` = `097d91d0`（办公室那笔 docs），本档提交后自增一笔。

---

## 一、当前状态（可直接开工）

| 项 | 值 |
|---|---|
| `HEAD` | `097d91d0` ＋ 本档一笔 |
| 工作树 | clean（本档提交后） |
| **水线指纹** | **`333ce50f7461574edd23fda1b043599ab7e249ebcd9890157d7c9c4c4ddcb66e`** |
| 台账 | `docs/review-zlower.md` **D1–D174** 无缺号 |
| 四腿 | **558/558** ＋ **70/70（含 26 闸）** ＋ 70/70 ＋ 12 探针 ＋ 1 例文档化崩溃 |
| 闸数 | **26**（`grep -cE '\|\| status=1$' work/run-reject.sh`） |
| 语料 | `tests/` 559、`tests-reject/` 70、`tests-probe/` 15、`tests-gen/` 156、`tests-bug/`＝`tests-fail/`＝0 |

**水线说明**：`097d91d0` 只加文档（3 文件 / +751 / −1），源码未动，所以指纹不变。
开工前先 `cat work/zig-src/build/stage3/.source-stamp` 核对；不等就是树被动过。

---

## 二、本段做完的事

### 1. 注释普查收官（三轮，共 6 个发现）

| 轮 | 范围 | 我们写的注释行 | 发现 |
|---|---|---|---|
| 已有 | `z_lower.zig` | 2,772 行 | **5 个** |
| 本轮 | 3 个上游侵入文件（`Zcu.zig`／`Air/Liveness.zig`／`Air/Legalize.zig`） | 154 行 | **1 个** |
| 本轮 | 其余 36 个上游侵入文件 | 1,140 行 | **0 个** |

- 上游足迹总量：**39 文件 / +3,760 / −142**，其中纯新增注释 **1,294 行**。
- 唯一的新发现：`Air/Legalize.zig` 的 `legalizeBody` 把 9 个 z tag 收进一个 `=> {}` 臂，两行注释
  解释了 residue（6 个）与 `z_br`/`z_condbr`，**`.z_label` 两类都不属于**。改为按 `Air.zig` 已有的
  两个谓词命名两类（`Air.isZResidueTag` / `Air.isZPlantedTag`），读者可据此 grep。
- 第三轮**不是逐行读**：方法是"结构数字 ＋ 跨文件符号 ＋ 时间性声明"三类可腐烂声明逐条核，
  加全部块的首行扫描（887 行 / 78%）。**覆盖率边界写在 D173 里，交接不粉饰。**
- 机械筛（backtick 失效引用）在这三轮里**命中全为假阳性**：泛型占位符（`T`/`A`/`B`/`S`/`N`）、
  参数（`a`/`b`/`r`）、语法标记（`_`）、slice sentinel（`s`）。探针的已知盲区。

⇒ **密度递减本身是结论**：自己写的机制注释（2,772 行 / 5 个）比围着他人的代码写的注释
（1,140 行 / 0 个）更容易过期。

### 2. 按需提升机制查清并定档（`docs/zlower-alloc-promotion.md`）

用户问"locals 和 spills 是按需提升还是无脑全量"，答案是**按需**，本轮把边界、判据、实测
全部写进常驻文档。要点：

- 三层按需：`spillAnalyze`（`needs_slot`）、`allocStaysOnStack`（七条 `AllocDemote`）、
  `blockStaysOnStack`/`pseudoReadsStayInRun`。
- **段的定义**：station = `z_yield` 或 `z_call`；**`@spawn` 不是 station**（立即返回，不开段）。
  `seg_of(inst)` = 严格在它之前的 station 数。
- **七条规则**逐个写了判据、理由、伪代码例子，并标明判定顺序（前两条立即返回，后五条只记录）。
- **实测**：历史全量分布 `different_segment` 163/94、`loop_carried` 97/59、`use_shape` 73/60、
  `no_segment` 26/24、`station_arg` 2/2；本轮抽样 14 个含 suspend 的测试 **0/33 驻留**；
  三个隔离探针证明"同段"是**必要非充分**条件。
- **诚实边界**：实战收益 ≈ 0（不是缺陷，是 z 程式的形状）；槽位**不复用**；spills 侧收益未单独测量。

### 3. `AllocDemote.later_segment` → `different_segment`（D174）

判据是 `if (user_seg != alloc_seg)` —— **不等**，不是**更晚**。发射顺序里 container 的 child body
先于其后的成员落位，所以 `user_seg < alloc_seg` 是真实形状。名字窄一档，读日志的人就会以为
那种情况不存在。

- 走 `work/tools/rename-identifiers.py`（`--allow-undeclared`：它的声明检查只认 `fn`/`const`/`var`，
  enum 变体是裸标识符加逗号 —— 工具的能力边界，用 grep 补了声明证据，3 处与工具报的一致）。
- 活文档同步 4 处（含 **`zpass-final.md` 的规格契约**）；`docs/sessions/**` 6 个文件保留旧名
  （dated snapshot，AGENTS.md 明文豁免）。
- 安全性先查后改：`reason=` 名字不被任何门读（`check-carrier-reach.py` 只用 `loop_carried`）、
  `frame-bytes-census.py` 的 `DEMOTE_RE` 是通配抓取 ⇒ 改名自适应。

### 4. 一个必须记住的操作事实：**计量出口默认关**

`alloc promotion` / `alloc demote` 这些行是"按需提升"唯一的计量出口，但 `main.zig` 的自定义
`logFn` 要求**两个条件同时成立**才输出：

```bash
./zig build-exe <test>.zig -femit-bin=work/tmp/x \
    --zig-lib-dir work/zig-src/lib --debug-log z_lower 2>&1 | grep 'alloc '
```

`log.debug` 在 Debug 构建下**也不会**自动出现。我今天在这上面先踩了一次（grep 到 0 行以为
读数不存在）。`zpass-policy.md` 的"日志形状"清单只说这些行存在，**没说怎么打开** —— 这是待补的
文档缺口（见 §四）。

---

## 三、本段的判断与教训（复用价值最高）

1. **"仪器读数整齐"要继续怀疑，但这次是反过来**：`0/33 驻留` 太整齐，第一反应是"仪器坏了"。
   于是构造最小正例（`var x` 只在第一段用），得到 `stack_resident=1` ⇒ 机制活着，读数是真的。
   **整齐的读数既可能是仪器坏了，也可能是结论本身**，区别只能靠正例证伪。
2. **"名字比判据窄"是一种会复发的缺陷**。`later_segment` 不是写错，是写得不够宽，而窄名字会
   主动误导读者去排除真实形状。同族缺陷：`SpawnSite` 把字段写成 `zcall`（D148 发现 ④）。
   查法：把判据表达式和理由名并排读一遍。
3. **探针要隔离单一变量，否则读数无意义**。我第一个 `probe-resident` 自己在 `@yield()` 之后读了
   `x`，于是得到 `different_segment` —— 探针测的是它自己的 bug。
4. **文档缺口和代码缺陷一样值钱**。`--debug-log` 这个打开方式在台账里出现过多次，但 policy 里
   没有；结果是"唯一计量出口"对第一次读它的人不存在。
5. **跨会话共享工作树要先看 stamp**。本轮中途另一个会话在同一棵树上 build（`LibCDirs.zig` 的
   未提交改动一度在树里），我的改名因此被编进它的 bin。`git status` ＋ `.source-stamp` 是唯一
   可靠的分辨手段；**别在别人构建途中 stash**。

---

## 四、下一步可选方向

1. **补 `zpass-policy.md` 的日志打开方式**（小、明确、有判据）：在"日志形状"清单开头加一句
   `-Dlog` ＋ `--debug-log <scope>` 才能看到 `log.debug`，并把 `frame-bytes-census.py` 的
   复现命令指出来。这是我今天踩过的坑，收益可验证。
2. **给 spills 侧加一条比率读数**（中）：`spillAnalyze` 的 `needs_slot` 判据清楚但没有比率日志，
   所以"spills 按需省了多少槽位"目前无法量化。加一条 `spill promotion: defs=… slots=…` 的形状，
   并让 `frame-bytes-census.py` 读它。
3. **给 13 道未记录的门补牙的实测证据**（成本较高，一次性）：`docs/review-zlower.md` 的闸自检
   （D171）记录 26 道闸里 13 道没有"牙已验证会红"的实证，包括 `check-zon-z-keywords`、
   `check-ir-verifier`、`audit-borrows`、`check-zir-data-lockstep`、`check-glossary-anchors`、
   `check-spec-refs`、`check-source-doc-refs`、`check-air-data-lockstep`、`check-walk-lockstep`、
   `check-body-container-lockstep`、`check-tag-placement`、`check-reject-annotations`、
   `check-duplicate-diagnostics`。每道一次变异 ＋ 验证红 ＋ 撤销。
4. **槽位复用**（大且有设计空间）：`FrameLayout.appendSpill`/`appendLocal` 每个 def 一个独立槽位。
   生命周期不重叠的 spill 可以共享，但这是帧版式改动 ⇒ 要动 `zpass-final.md` 的帧契约、
   `zpass-perf-baseline.md` 的读数、以及 `--debug-log` 的 census 口径。**先确认收益再动**。

---

## 五、复现命令与判据

```bash
# 状态
cat work/zig-src/build/stage3/.source-stamp      # 应是 333ce50f7461…
git status --short; git log --oneline -3

# 四腿
bash work/build.sh                                # 或 work/build-fast.sh
bash work/run-tests.sh                            # 558/558
bash work/run-reject.sh                           # 70/70 ＋ 26 闸
bash work/run-unit.sh                             # 70/70
bash work/run-probe.sh                            # 12 PASS ＋ 1 例文档化崩溃

# 按需提升的读数（关键：必须带 --debug-log）
./zig build-exe tests/locals-var.zig -femit-bin=work/tmp/x \
    --zig-lib-dir work/zig-src/lib --debug-log z_lower 2>&1 | grep -E 'alloc (promotion|demote)'

# 全量 census（读历史日志里的 reason 分布）
python3 work/tools/frame-bytes-census.py

# 改名完整性
python3 work/tools/rename-identifiers.py --verify-sweep <old_name> --except docs/sessions/
```

**判据**（改任何帧/提升相关代码前逐条确认）：

- `stack_resident` 上升必须伴随 `run-tests.sh` 全绿 —— 少给槽位的错是**运行期读到陈旧值**，
  只能在跑起来之后暴露。
- 新增 demote 理由必须同时给 doc（说明它在防什么）和 census 可读的名字。
- 动 `seg_of`/station 集合（例如把 `@spawn` 改成 station）会**同时**影响 spill 三层，
  不是局部改动。

---

## 六、边界与诚实记录

- **第三轮注释普查没有逐行读完** 1,140 行。方法、覆盖率和未读部分写在 D173，不在本文重复粉饰。
- **本轮 0/33 驻留是事实，不是缺陷**。若哪天有人报告"栈驻留率太低"，先看 `loop_carried` 的占比
  —— 那是 z 程式的真实形状。
- **探针文件不在版本控制里**（`work/tmp/framecensus/`）。三条 readout 已抄进
  `docs/zlower-alloc-promotion.md` §6.3，复跑需要重建 probe。
- **`station_arg` 我只读到代码路径和语料 2 次的读数，没有造出命中它的探针**（两次都先被
  `use_shape` 截住，因为 `&x` 通常经过 `ref`/cast）。这条规则的形状描述来自注释与代码，不是我的
  实测 —— 若要证据，需要 dump AIR 找到 `&x` 直接等于 `alloc` 的形态。
- **另一个会话（办公室）今天独立做了两篇 docs**：`2026-10-26-native-target-and-bundled-libc.md`
  （`-target native` 为何用宿主头文件/crt，未决）和
  `2026-10-26-self-referential-locals-across-suspend.md`（自引用 local 跨挂起：**能与不能**）。
  后者与本文主题相邻：它讲"进 frame 之后 `&node` 如何保持有效"，本文讲"什么时候进 frame"。
  两边结论不冲突，读的时候交叉着看。
