# 形状矩阵：组合式覆盖与基线度量（Option 4 落地）

日期：2026-09-14（夜）。状态：**工具已入库、矩阵已跑通、发现已取证；修复未开工**。
关联：`./2026-09-14-zlower-architecture-review.md`（本文实现其"选项 4"）、`./2026-09-14-uniform-lowering-study.md`
（组合爆炸的论证）、`docs/zpass-final.md` §1（语义总纲）与 §2 §6（窄拒绝清单）。

---

## 1. 为什么要有它

手的语料按"一次一族"增长，所以 bug 以族出现（inbox 30 例里 24 例同源）。形状识别器的盲区是
**组合**：同一条源码语义、换一个结果类型、换一条臂尾码，走的就是另一段识别器。手写覆盖不了这个空间。

工具 `work/tools/gen-shape-matrix.py` 把空间建出来：

- **scenario** = 站（`z_call`）的**位置模板**（13 个：直尾 / 单臂返 / 单臂存 / 单臂存+另一臂常量 / 双臂各存 /
  双臂各返 / switch 三臂 / 环体 / 嵌套 if / 块 break / if 表达式 / try 解包 / catch 常量回落）；
- **profile** = 站的**结果类型**（14 个：u32/u64/i32/bool/f64/void/?u32/`error{ErrA}!u32`/\*const u32/
  `[]const u8`/struct/`[4]u8`/tagged union/`@Vector(4,u32)`）；
- **case** = 交集 ⇒ 当前 **156 例**（scenario × profile 减去类型不适用的格子）。

**期望语义（关键）**：每个生成用例都是**合法程序**，而规约 §2 §6 的验收线是"合法程序零拒绝"，
所以 156 例**全部期望 PASS**（编译 + 运行到断言值）。违背期望 = **发现（finding）**，不是"测试坏了"；
manifest 里同时标注该格是否已被台账/切片记账（`booked`），于是**新洞不会被已知洞掩盖**。

**语料策略**：生成物落 `tests-gen/`（**gitignore**，由工具字节级可复现），工具本身入库；运行**复用唯一矩阵引擎**
（`ZIG_CO_SUITE_DIR=tests-gen ZIG_CO_SUITE_MODE=forward ./work/run.sh`），不自造第二套 harness
（`conventions.md` §2.5）。triage 后值得长期留的格子再按惯例升格进 `tests/` 或 `tests-bug/`。

---

## 2. 矩阵结果（2026-09-14 夜，156 例）

首轮（修复前）：`pass=29  reject=125  crash=2`（两例 ICE，见 F1）。
修复后定稿：`pass=31  reject=125  **crash=0**  runfail=0  timeout=0  (total=156)`。

```
scenario                        u32  u64  i32 bool  f64 void opt32 err32 ptr32 slice struct arr4 union vect
tail-return                      P    P    P    P    P    R    P    P    P    P    R     R    R     P
if-one-arm-return                P    P    P    P    P    P    P    R    P    P    R     R    R     P
if-one-arm-store                 R    R    R    R    R    R    R    R    R    R    R     R    R     R
if-one-arm-store-other-const     R    R    R    R    R    R    R    R    R    R    R     R    R     R
if-both-arms-store               P    P    P    P    P    R    P    R    P    P    R     R    R     P
if-both-arms-return              R    R    R    R    R    R    R    R    R    R    R     R    R     R
switch-arms                      R    R    R    R    R    R    R    R    R    R    R     R    R     R
loop-body                        R    R    R    R    R    R    R    R    R    R    R     R    R     R
nested-if                        R    R    R    R    R    R    R    R    R    R    R     R    R     R
block-break                      R    R    R    R    R    R    R    R    R    R    R     R    R     R
if-expr                          R    R    R    R    R    P    R    R    R    R    R     R    R     R
try-unwrap                       .    .    .    .    .    .    .    P    .    .    .     .    .     .
catch-const                      .    .    .    .    .    .    .    R    .    .    .     .    .     .
```

读法：**同一行**（形状相同）在类型列之间红绿不同 ⇒ 形状与类型是两个独立维度；**同一列**（类型相同）在
scenario 行之间红绿不同 ⇒ 位置维度亦然。**绿格只出现在已转正的三种形状**：`tail-return`、`if-one-arm-return`
（D-1a）、`if-both-arms-store`（D-1b）——且都只覆盖部分类型列。

---

## 3. 发现（按价值排序，均已取证）

### F1（最高）：两例 **ICE**，不是拒绝 —— fail-loud 违约 ✗【**已修（2026-09-14 深夜）** ✓】

| 用例 | 现象 |
|---|---|
| `if-one-arm-return--void` | `z_lower ICE` rc=134 |
| `if-expr--void` | `z_lower ICE` rc=134 |

栈顶：`z_lower.zig:9884`（`plantFrontAssemble`）：

```zig
const tail_ret_value = survey.z_ret_value orelse gateFail("site-less arm requires the tail ret constant");
```

**根因**：`void` 结果**没有常量**可投递，而**无站臂**的合成段要求 `survey.z_ret_value` 非空。
即**准入门放行了 void 形状、发射侧却硬要求常量** ⇒ 正是"准入与发射必须同批落地"这条纪律的反例
（`docs/discussions/2026-09-13-container-admission-frontier.md` §5.5b 的教训同型）。

**最小复现**（工具生成物，可直接用引擎跑）：

```bash
python3 work/tools/gen-shape-matrix.py gen
ZIG_CO_SUITE_DIR=tests-gen ZIG_CO_SUITE_MODE=forward ./work/run.sh if-one-arm-return--void
```

**两条修法**：(a) 准入门对 void 形状**干净拒绝**（S，最小，但 void 仍是盲区）；
(b) 发射侧对 `void` 结果**跳过常量 store**（S，规约对齐：void 是合法结果类型，应零拒绝）。

**已采用 (b)** ✓：`plantFrontAssemble` 的无站臂段改成「void ⇒ 只发 `label + z_br(DONE)`；非 void ⇒ 仍要求
尾常量（缺则 ICE 兜底）」；新增钉子 `tests/void-result-arm-return.zig`（站臂 / 无站臂**两条路都驱动**）。
验收：全矩阵复跑 `pass=31 reject=125 **crash=0**` ✓（恰好 +2，即原两例 ICE）；`tests/` 双模式 **422/422** ✓；
reject 37/37 + `gaps=0` ✓；在账例首错复验 ✓。**F5（其余 void 格）仍是独立缺口**，未被此修影响 ✓。

### F2：已转正形状在 **error union / void** 结果下仍拒 ✗

- `if-one-arm-return--err-u32` REJECT（D-1a 已转正，但只对非 error 结果）
- `if-both-arms-store--err-u32` REJECT（D-1b 已转正，同上）
- `if-both-arms-store--void` REJECT

⇒ 已落地的三片各自只覆盖了**类型维度的一部分**；台账（C1–C5）是按形状切的，没有类型维度这一说，
这正是"形状动物园"的第二个轴。

### F3：leaf 侧 `z_yield` 在**聚合结果**上拒 ✗

`tail-return--{arr4, struct2, union-tag}` 全部 REJECT，首个错误是 **`z_yield pseudo-instruction reached codegen`**
（即**孩子**（leaf）没降下来，不是 comp 侧）。`vector` / `slice-u8` / `*const u32` 反而 PASS。
⇒ 与 G3 `z_yield` 族同源（`array-union-cross` 就是数组×联合），但**该族没有按类型铺开**，矩阵给出了完整清单。

### F4：`catch-const` 与台账口径不符 ⚠️【**已定性（2026-09-14 深夜）** ✓】

`catch-const--err-u32`（`return z_call child(1) catch 0;` 作 comp 尾）REJECT，而台账把 catch-join 记为**已落地**
（`tests/zfn-const-catch.zig` 已转正）。**差分实验**（其余字节完全相同，只把 catch 结果先绑定再返回）：

| 形状 | 结果 |
|---|---|
| `return z_call child(1) catch 0;`（**尾表达式 catch**） | **REJECT**（`comp plant bail site=survey`：扫描到首个体块即退出） |
| `const bound = z_call child(1) catch 0; return bound;`（先绑定再返回） | **PASS** ⇒ 已转正为 `tests/catch-bound-then-return.zig` |

⇒ 口径澄清：catch-join 落地的是**绑定形状** ✓；**尾位置 catch 是独立的新形状**（尚未记账，矩阵可复现 ✓）。
error-union 结果类型与 catch 机制本身都**不是**原因（`tail-return--err-u32` 与上表第二行均 PASS ✓）。

### F5：`void` 结果整体是盲区

`tail-return--void`（**最基本的形状**）、`if-both-arms-store--void`、`if-one-arm-store*--void` 全红，
加上 F1 的两例 ICE ⇒ void 需要作为一个独立小专题（先修 ICE，再让它跟其它类型一样走通）。

### 与记账的对照

| scenario | 记账 | 矩阵结论 |
|---|---|---|
| `if-one-arm-store` / `-other-const` | 切片 **C1**（单臂站） | 全红 ✓ 与记账一致 |
| `switch-arms` | 切片 **C3** | 全红 ✓ |
| `loop-body` | 切片 **C4** | 全红 ✓ |
| `nested-if` | 切片 **C5** | 全红 ✓ |
| `block-break` | 台账 `labeled-block-break-zcall` | 全红 ✓ |
| `if-both-arms-return`、`if-expr` | **未记账** | 全红 ⇒ **新增两族**（双臂各返站结果 / if 表达式容器） |
| `tail-return`、`if-one-arm-return`、`if-both-arms-store` | 已转正 | 部分绿 ⇒ 见 F2/F5 |

---

## 4. 基线度量（D6 的第一个数据点）

命令与口径：

```bash
python3 work/tools/gen-shape-matrix.py metrics --filter tail-return
# 口径：frame = 根 spawn 的分配字节（@Task() 头 + 帧）；insts/blocks = 该用例**全部 actor**
# （<module>.<fn>）在 -O0 IR 里的指令/基本块数；红例无产物（记 "-"）。
```

| case | frame B | actor insts | actor blocks |
|---|---|---|---|
| `tail-return--bool` | 64 | 84 | 16 |
| `tail-return--f64` | 80 | 85 | 16 |
| `tail-return--ptr-u32` | 80 | 83 | 16 |
| `tail-return--slice-u8` | 96 | 83 | 16 |
| `tail-return--u32` | 72 | 90 | 18 |
| `tail-return--u64` | 80 | 91 | 18 |
| `tail-return--vector` | 112 | 92 | 18 |
| `tail-return--i32` | 72 | 95 | 20 |
| `tail-return--opt-u32` | 72 | 97 | 18 |
| `tail-return--err-u32` | 72 | 104 | 21 |

产物落 `work/log/run-gen-<stamp>/metrics.tsv`（glossary 未新增术语；口径写死在工具 docstring）。

---

## 5. 对 spike（Option 1）的意义

1. **支持"重构"判断**：矩阵证明形状维度**不是一维**——同一形状要在"类型 × 臂尾码"上再铺一遍；
   逐形状补丁的成本要**乘**上类型维度，而统一发射器（值一律走帧槽）天然两个维度都平。
2. **安全网**：spike（以及将来按族接管）落地后，重跑本矩阵即可看到"绿格数"是否单调上升、
   有无回归（每格都是带断言的完整程序）。
3. **验收判据**：spike 的 4 例（if 族）恰好是矩阵的 4 个 scenario × 14 列 = 56 格，
   比手写 4 个用例严格得多。

---

## 6. 用法与纪律

```bash
python3 work/tools/gen-shape-matrix.py gen            # 生成测试集（tests-gen/，gitignore）
python3 work/tools/gen-shape-matrix.py run [kw...]    # 走引擎跑矩阵
python3 work/tools/gen-shape-matrix.py report [dir]   # 对照 manifest 分类 + 网格图
python3 work/tools/gen-shape-matrix.py metrics [--filter kw]   # 带上 --verbose-llvm-ir 度量
python3 work/tools/gen-shape-matrix.py list           # 只打印计划（不落盘）
```

- 语料是**派生数据**：只改生成器，不手改 `tests-gen/`；红格要长期保留时按惯例升格（`tests/` 正例 /
  `tests-bug/` 铁证），不留存量在生成目录之外。
- 工具不新增 harness：运行一律经 `work/run.sh`（引擎自带的陈旧检测、缓存隔离、超时与判词口径全都用到）。

---

## 7. 下一步（待拍板）

1. ~~F1 的 ICE~~ ✓ **已按 (b) 修**（见 §3 F1）+ `tests/void-result-arm-return.zig` 钉子；
2. ~~升格铁证~~ ✓ **F3 代表格已入账** `tests-bug/leaf-aggregate-result-yield.zig`（inbox 30→31）；
   F1 因已修复改为 `tests/` 正例（不入 inbox）；
3. ~~F4~~ ✓ **已定性**：catch-join 落地的是**绑定形状**，**尾位置 catch 是独立的新形状**（见 §3 F4）；
   边界钉为 `tests/catch-bound-then-return.zig`；
4. **F5**（void 其余格：`tail-return--void`、`if-one-arm-store*--void`、`if-both-arms-store--void` 等）
   与 **F2**（已转正形状的 error-union 列）作为下一批专题候选；
5. 然后回到 **Option 1 spike**（`wip-flat-cfg-spike`），用本矩阵的 56 格 if 族作验收面。
