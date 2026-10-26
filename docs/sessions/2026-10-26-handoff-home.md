# 2026-10-26 晚交接（办公室 → 家；两个提案落地 ＋ 上游基线可复现 ＋ 验证层精读）

接续自 `docs/sessions/2026-10-26-layout-init-and-emitplan-order-reading.md`（水线 `dc2f838d`）。本段从
`9f12409c` 起，做的事分三块：把两份 fork 提案**逐个落地**（其中一份在实测后自我撤销了一半）、把
**上游基线**从"本机有就有"变成可复现的 recipe ＋ pin、以及把**发射后验证层**读清楚并记下强化计划。
产出 8 个提交，其中 3 个动源码。

## 一、当前状态（可直接开工）

- 仓库：办公室 `/root/zig-co`、家 `/home/zfl9/zig-co`；分支 `master`；**HEAD 与本档同批推送**，工作树干净。
- **构建指纹 `0ed17c17849df9acd2d975c2070095222150a65e74142fe65a85c4e7c4701e70`**
  （`cat work/zig-src/build/stage3/.source-stamp`）。最后一次重建在 `a96c6913`（`-O4` 撤销），此后的
  提交全是文档。
- **腿的读数要按指纹读，别混**（这一段的教训之一，见 §3.1）：

| 指纹 | 正例 | 拒降 | 单元 | 探针 |
|---|---|---|---|---|
| `06a89ae4…`（D163 构建） | **558/558** | 25 闸（门单独跑过） | **70/70** | 未跑 |
| `0ed17c17…`（当前，D164 构建） | **未重跑**（理由见 §3.1） | **70/70 ＋ 25 闸全绿** | **70/70** | 未跑 |

- 目录盘点：`tests/` 558、`tests-reject/` 70、`tests-probe/` 13、`tests-gen/` 158、
  `tests-bug/` 与 `tests-fail/` 均为 **0**。文档 215 篇 `.md`，`docs/sessions/` **157 篇**。
- 台账 `docs/review-zlower.md` 已到 **D167**；`docs/zpass-open-issues.md` 水线表带本轮说明。
- **上游基线已在本机重建**：`work/zig-src/.git-official`（裸 depth-1 tag 克隆，38 MB），
  `./work/tools/fetch-upstream-baseline.sh --check` 通过（`0.15.2 = e4cbd752`）。

## 二、本段做完的事（8 笔已推，不含本档）

| 提交 | 内容 |
|---|---|
| `61c7e490` | **提案二落地**：`zig build` 非 watch 默认 `.summary = .all`，watch 保 `.new`；帮助文本/注释同步；新门 `check-build-summary-default.sh`（闸 23 → 24，行为级 ＋ 安装副本变异验证） |
| `703c08ec` | **提案一落地**：`addCCArgs` 的 `ReleaseFast` → `-O3`、`ReleaseSafe` 交叉引用注释改自足；`zig cc` 全部 `-O` 级别转发（原先把 `-O1/-O2/-O3/-Ofast` 全吞掉）；新门 `check-c-opt-flags.sh`（闸 24 → 25，三层：九级参数表 / 四模式映射 / 两条路端到端跑） |
| `a96c6913` | **撤销 `-O4` → `-O3` 归一化**（实测：`-O4` 的 `[-Wdeprecated]` 告警是用户唯一换代信号，`-Werror` 下直接报错并给修法）；门改钉"原样转发"（`-O3`/`-O4` 各一条缓存条目 ＋ 同拼写两次仍一条的对照） |
| `02ad5255` | 提案一验收清单收口：两行被撤销项用删除线保留 ＋ 写明"消掉告警这个验收条件本身就是错的" |
| `d48ef6d3` | **上游基线可复现**：新工具 `fetch-upstream-baseline.sh`（clone ＋ pin 核对 ＋ 两个静默前置条件）；合计从"上次时点读数"改为实测 **39 文件 / +3,759 / −142**；旧读数用同命令在 `96abf22c` 树上复现为 36 / +3,598 / −124，逐文件 19 行对账；派生量更新（14,530 行、73.2%、3.6%）；纠正 §36 的"36 → 37" |
| `4ac2b33e` | **验证层精读**（新档 `2026-10-26-emitted-body-verifier-reading.md`）＋ D166（详见 §3.4） |
| `71682422` | 修正我自己的描述："暴力扫找像 ref 的 u32" → 位精确针（bit 31）＋ 4 字节步长 ＋ 类型派生宽度 ＋ 文档锁步；并补两条真实边界 |
| `a5097cd6` | P3 记录（D167）：参考扫描窗口改类型派生的**准确形态** —— 见 §3.6 |

## 三、本段的判断与教训（复用价值最高）

### 3.1 "四条腿"要按判别性选，不是按惯性全跑

提案一改的是 C/C++ 编译路径（`addCCArgs`）与 `zig cc` 的参数转发。**只编译 `.zig` 的语料走不到
这条路径**，所以 `run-tests`/`run-probe` 跑绿不构成任何证据 —— 这是用户当场纠正的。改判据为：

- 参数表（`zig cc` 九级落到同级别）、模式映射（`build-exe` 四条 `-O<Mode>`）、**端到端跑起来**
  （转发若弄坏参数列表，只有这一层会红）→ 全部进新门；
- 牙口：改前的旧编译器在同一道门下 ⇒ `FAIL: 'zig cc -O1' reaches Clang as '-O2'`；`--zig
  /usr/local/bin/zig`（stock）复现同一条 ⇒ 门读的是真编译器；
- 缓存：独立目录下 O1/O2/O3 三次编译留 **3 条**条目（改前共用一条）。探针在 O2/O3 下机器码相同，
  所以判据是条目数与参数表，**不是哈希**。

结论写进了水线表：**"跑过全量"不等于"这条路径被验证过"**。

### 3.2 "避免告警"这个动机要接受审查

`-O4` 归一化的理由是"避免每次 deprecated 告警"。实测后撤销：那个告警是用户唯一的换代信号，
`-Werror` 下它直接变成带修法的报错；改写一个拼写是没人要求的策略，且别名表归 Clang 维护。
代价已写明：既有 `-O4 -Werror` 项目改后会失败（改前静默按 `-O2` 编 —— 既不遵守请求也不告知）。

### 3.3 可重导出的产物不进版本库，契约是 recipe ＋ pin

`.git-official` 是**我们自己**建的裸 git-dir（不是上游的东西），一直在 `.gitignore` 里。本段把它
变成"任何机器都能重导"的 recipe：`--bare --depth 1 --branch 0.15.2`（38 MB、约一分钟）＋ pin
`e4cbd752…`，由新工具执行。两个**静默失败**的前置条件也写死在工具里：

- `core.bare=true` 时 `--work-tree` 被忽略（什么都不比较）；
- 裸克隆没有索引，`git diff <commit>` 据索引判断工作树内容 ⇒ 索引为空时**整树报删除**
  （本树实测 `0 added / 949986 deleted`，看起来像"整个上游被重写"）。

### 3.4 验证层的定位：结构检查器，不是第二套 lowering

`verifyEmittedBody` 不重算计划、不重跑 liveness、不重发射，只从**成品体**重验**关系**。它的真实职能
是"\u200b这个形状我证明不了安全 ⇒ 明确拒绝"这条 **decline 契约的可执行判据**。

### 3.5 "成熟编译器没有这层"是错的（实测行数）

| 编译器 | 验证器 | 规模 | 何时跑 |
|---|---|---|---|
| LLVM | `llvm/lib/IR/Verifier.cpp`（20.1.0） | 7,758 | `-verify-each`；pass 内按需 |
| Swift | `lib/SIL/Verifier/SILVerifier.cpp` | 7,162 | asserts 构建默认 |
| V8 TurboFan | `src/compiler/verifier.cc` | 2,297 | `--turbo-verify` |
| Cranelift | `cranelift/codegen/src/verifier/mod.rs` | 1,963 | 测试 / fuzz |
| rustc | `rustc_mir_transform/src/validate.rs` | 1,565 | `-Zvalidate-mir` |
| Go | `cmd/compile/internal/ssa/check.go` | 631 | `-d=ssa/check/on` |

协程 pass 自己更直白 —— `CoroSplit.cpp:1192`：`#ifndef NDEBUG` ＋ "we do a mandatory verification step
because we don't entirely trust this pass"。本仓分工与之一致：L1 通用良构交给 LLVM Verifier
（门 `check-ir-verifier.sh` 钉住无条件在场，**付 0 行**），L2 z 专属关系才是这 615 行（5.8%）。

### 3.6 交叉验证的精度，与它的两个边界

参考扫描（`scanUnreportedRefs`）粗看像"暴力扫"，实际有四重约束：针是**位精确编码**（bit 31 置位，
所以 label id / extra 下标结构上不可能误配）、**4 字节对齐**步长（错位拼接曾实测发生）、**窗口宽度
来自类型**（`@sizeOf(member)`）、成员归属由 `check-air-data-lockstep.py` 从 `Air.zig` 的 per-tag 文档
反推锁步。失败方向保守（命中 ⇒ `log.err` ＋ 打标 ⇒ decline 或保守入帧）。

两个真实边界：**只管 `data` 里的内联 ref**（`air_extra` 里承载的操作数不可见 —— `z_call`/`z_spawn`/
`aggregate_init`/case 体都在那）；**只查漏报、不查报错**。

P3（窗口改类型派生）的准确形态也因此修正：`Air.Inst.Data` 是**非 enum union**，tag 不携带成员，
映射只在 `Air.zig` 的文档里 ⇒ 可行形态是"**精确区间（约 40 个成员）＋ 221 行 tag → 成员映射表
（既有门校验）**"，而不是"把表删掉"。

### 3.7 本段我自己的三个错，都记在档里而不是悄悄改

1. 说 `-O4` 归一化必要（实测后撤销，D164）；
2. 说交叉验证"暴力扫像 ref 的 u32"（实际是位精确针，`71682422` 更正）；
3. D162 时写"上游文件 36 → 37"（实测应为 39，`parser_test.zig` 早已落地，`d48ef6d3` 更正）。

## 四、下一步（按顺序，含验收标准）

1. **P1 故障注入 ＋ 闸 26**（不改语义，只加 Debug-only 测试面）。前件已确认：`enable_debug_extensions`
   默认随 Debug 打开，本文件已有先例（`auditPrintedOperands` / `ZIG_CO_AUDIT_AIR_OPERANDS`）。
   做法：在 `emitPlan` 调 `verifyEmittedBody` 之前插入 `ZIG_CO_ZVERIFY_MUTATE` 注入点；新门
   `work/tools/check-zverifier-teeth.sh` 逐个注入断言"改坏的体被**指名**拒绝"，无注入时同一用例必须
   编过并跑过。注入清单与期望形态见验证层档 §6 的表（`duplicate`/`dominance`/`drop-label`/`align`）。
   验收：门在 4 个注入下各 FAIL 一次（指名报文），无注入全绿；闸数 25 → 26。
2. **修 `dup-label-id` 盲点**：`z_lower.zig:8713` 的 `label_block.put` 加存在性检查 ⇒ `gateFail`；
   同时把注入 `dup-label-id` 从"无人抓"变成"被指名拒绝"。验收：注入前后各跑一次该门。
3. **P3**：按 §3.6 的形态实施（约 40 个成员算精确区间 ＋ 221 行映射表，门校验）。验收：窗口表由
   comptime 生成；`check-air-data-lockstep.py` 仍绿；语料与单元腿同水线。
4. **P2（视需要）**：把 Sema 无关半边抽成泛型纯函数，用手写坏体做单测。

## 五、待用户拍板的四件事

1. 是否接受"为测试在编译器里加 Debug-only 注入点"（P1 的前件）。
2. `dup-label-id` 修成 `gateFail`（abort，与 `branchTargetBlock` 一致）还是可 decline。
3. P2 的纯函数单测进单元腿，还是留在 `z_lower.zig` 的 `test` 块随编译跑。
4. 是否需要**语义** oracle（解释执行 plan 对照发射体）—— 那才是真正的第二套实现（1–2k 行），
   而它想抓的错误目前由真实执行测试在抓。

## 六、常用命令

```sh
cd /root/zig-co                     # 家：/home/zfl9/zig-co
./work/build.sh --incremental       # ≈4 分钟；stage3 恒为 Debug
./work/run-tests.sh                 # 正例 558（z 语义语料）
./work/run-reject.sh                # 拒降 70 ＋ 25 道闸（跑闸就用它）
./work/run-unit.sh                  # 编译器自身单测 70
./work/run-probe.sh                 # 探针（全套 rc=1 是文档化行为：void-switch-plain 崩溃）
./work/run-probe.sh perf-           # 性能探针 8/8
./work/tools/fetch-upstream-baseline.sh --check          # 基线 pin 核对
./work/tools/fetch-upstream-baseline.sh -- src lib build.zig CMakeLists.txt   # 实测上游侵入
bash -c 'source work/tools/source-stamp.sh; zig_co_source_fingerprint work/zig-src'  # 指纹
```

## 七、坑（本段踩过或差点踩的）

1. `work/run.sh` 是引擎不是 runnable；用 `run-tests.sh` / `run-probe.sh` / `run-reject.sh`。
2. `run-reject.sh` 的闸数用 `grep -cE '\|\| status=1$' work/run-reject.sh` 数，别凭记忆。
3. `rename-identifiers.py` 没有 `+x`，用 `python3 …` 调。
4. `fmt`/`ast-check`/`test` 一律用仓库根 `./zig`（stage3 副本）；**不要**用系统 `zig fmt`。
5. 提交信息含反引号时写进 `work/tmp/commit-msg-*.txt` 再 `git commit -F`。
6. `.git-official` 被 `.gitignore` 忽略，是**刻意**的：不要 `git add -f`，它由工具重导。
7. `--debug-extensions` 默认随 Debug 构建开启（`build.zig:257`），P1 的注入点依赖这一点；若以后
   stage3 改 Release，注入点会被编译掉而门会红 —— 那是正确的报警。
8. 改完源码别忘 `ast-check` ＋ `fmt --check` ＋ 构建 ＋ **逐行读 `git diff`**，再提交。
