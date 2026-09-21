# 下一弧线计划：载体可达门 ✓ → 移植清单 ✓ → 溢出判据见证 ✓

> 2026-09-21 ✓（公司机 ✓）｜用户点选顺序 ✓：**A 载体可达门** ✓、**B 移植清单** ✓、**C 溢出/环携带判据的见证** ✓
> （用户确认：A/B **不阻塞** C ✓，反之亦然 ✓）。压缩 context 后照本档继续 ✓。

## 0. 现状（恢复现场 ✓）

* 仓库 `/root/zig-co` ✓；`HEAD = origin/master = b99d7841` ✓（远端弧线 **21 笔**已 pull ✓，`f0cb6b36` 为祖先 ✓）；工作树 CLEAN ✓。
* 本机**已提交源码**水线 ✓：tests **501/501** ✓（`work/log/run-tests-0921-095628` ✓）、单测 **58/58** ✓
  （`work/log/run-unit-0921-100249.log` ✓）、reject **49/49 + 七关** ✓（`run-reject-0921-1003*` ✓）。
* 指纹 ✓：`0.15.2+ztask.8f77bf63e66d69dc673c01a084d455594fbb29b7dcae1cfd66df5d482e3038e` ✓
  （= 已提交源码 ✓；**从 git 对象复算 `694dafc4` 亦得此值** ✓ ⇒ 内容戳可跨机对账 ✓）。
* ✗ **挂起项（家里机 ✓）**：远端记录的 `7ea366bf…` 与"已提交源码"**不符** ✗ —— 弧线内**无任何提交**匹配它 ✓
  （`7e07d079`=`b8dadaa1` ✓、`12d7ad90`=`d6d91f7b` ✓、`f20f813b`=`828e96ee` ✓、`ab229a87`=`8f77bf63` ✓）；
  本机文件集合 712 = git 跟踪 712 ✓ ⇒ 远端 `work/zig-src/` 可能有一个**被 gitignore 的 `.zig`** ✓ 或 EOL 差异 ✓。
  核对脚本见 §5 ✓。**不阻塞本机继续** ✓（本机已提交代码全绿 ✓）。

## 1. 任务 A：载体可达门 `check-carrier-reach.py` ✅ 已完成（2026-09-21 ✓）

**问题** ✓：某条判据可能**悄悄变成不可达** ✗（重构/改名后恒 false）而所有水线仍绿 ✗。现有阶梯门只读**测试自印 stdout**
✗（`work/tools/check-delivery-ladder.py` ✓），**读不到 pass 日志** ✗ ⇒ 需新机制 ✓。

**做法** ✓（仿阶梯门 ✓：固定用例表 + 正则 + **要求计数非零** ✓，但走 `--debug-log z_lower` ✓）：
* 断言对象 ✓：
  * `flat cfg carried: kind=marker|container|spill` ✓ —— 三个 kind **各自非零** ✓；
  * `flat cfg alloc demote: reason=loop_carried` ✓ —— 非零 ✓；
  * （建议 ✓）其余 reason 只**记录**不判定 ✓（避免过紧 ✗）。
* 固定用例表 ✓（每 kind 至少一例 ✓，均为**已实测有火线**的真实用例 ✓）：
  `marker` → `tests/marker-slot-loop-carried.zig` ✓；`container` → `tests/while-let-loop-suspend.zig` ✓
  （备选 `tests/zfn-loop-std-call.zig` ✓ / `tests/control-while-opt-iter.zig` ✓）；
  `spill` → `tests/control-loop-continue-label.zig`（69 次 ✓）或 `tests/net-poll-multi.zig`（39 次 ✓）；
  `loop_carried`（alloc）→ `tests/loop-carried-local.zig` ✓ 或 `net-poll-multi` ✓。
* 接线 ✓：`work/run-reject.sh` 与既有门并列 ✓，插在 `check-dispatch-shape.py` 之后（≈`:54` ✓）：
  `python3 "$SCRIPT_DIR/tools/check-carrier-reach.py" || status=1` ✓；
  工具内部若自驱编译 ✓ 则**自己带** `ZIG_CO_ZFLAGS="--debug-log z_lower"` ✓（不要污染套件默认 ✓）。
* 验收 ✓：门**绿** ✓；**注入验证门确实会红** ✗（临时让 `flatCfgUseIsLoopCarried` 恒 false ✓ 或去掉 `kind=` 日志点 ✓）
  ⇒ 用完回退 + 重建 + 指纹回到 `8f77bf63…` ✓。
* 纪律 ✓：用例表每条写**理由注释** ✓（为何它能代表该 kind ✓）；只编 4–6 个用例 ✓（秒级 ✓，**不得**依赖全量跑 ✗）。

### A-实测 ✓（2026-09-21 ✓，公司机器 ✓）

* **绿** ✓（已挂进 `work/run-reject.sh` ✓，`check-dispatch-shape.py` 之后 ✓）：门输出
  `carried: marker=2 container=2 spill=104` ✓、`demote: loop_carried=9` ✓；逐用例
  `marker-slot-loop-carried` marker=2 ✓、`while-let-loop-suspend` container=1 spill=35 ✓、
  `control-loop-continue-label` container=1 spill=69 ✓；全量 reject **49/49 + 七关** ✓。
* **注入 ⇒ 必红** ✗：临时让 `flatCfgUseIsLoopCarried` **恒 false** ✓（一行 ✓）⇒ 重建 `1df026a3…` ✓  ⇒ 门 **rc=1** ✓，
  且**点名** ✓：`carried: marker=0 container=2 spill=0` ✓ + `demote: later_segment=8` ✓ ⇒
  `loop-carried criterion unreachable: no hit for marker, spill, demote:loop_carried` ✓。
* **门的设计据此定型** ✓：矩阵失败时**仍解析普查** ✓ —— 否则只知道“钉子红了” ✗，不知道**哪条规则死了** ✗；
  两类问题**一并列出** ✓（实现见工具的 `run_pins` 注释 ✓）。
* **顺带实证（A 的副产物 ✓）**：判据关掉后 `tests/marker-slot-loop-carried.zig` **运行期真失败** ✗
  （`error.YieldBoundWant3` ✓）⇒ 该判据**是承重的** ✓，不是纯优化 ✓；同时 **container 判据独立于它** ✓（仍 =2 ✓）。
* **回退 ✓**：`git checkout -- work/zig-src/src/z_lower.zig` ✓ ⇒ 重建指纹**回到 `8f77bf63…`** ✓
  （二进制 mtime 09:55 ✓ = 与注入前逐字节一致 ✓ = 复原的机器证明 ✓）。

## 2. 任务 B：移植清单补本轮面 ✓

* `docs/zpass-port-checklist.md` **已存在** ✓ ⇒ **追加**（不回改旧条目 ✓）：
  * A6 面 ✓：`lib/std/zig/BuiltinFn.zig` ✓、`lib/std/zig/Zir.zig`（新 tag `z_userdata_ty` ✓）、
    `lib/std/zig/AstGen.zig` ✓、
    `src/Sema.zig` ✓（分发 + `zirZUserdataTy` ✓）、`src/print_zir.zig` ✓；
  * 本轮弧线面 ✓：`src/InternPool.zig` ✓、`src/Type.zig` ✓、`src/codegen/llvm.zig` ✓、`src/z_lower.zig` ✓；
  * 注明每面各自**带的钉子**（`tests/`、`tests-reject/` ✓）⇒ 上游 merge 时的核对顺序 ✓。
* 验收 ✓：文档自洽 ✓ + `check-glossary-anchors.py` 仍绿 ✓（`stale=0` ✓）。

## 3. 任务 C：溢出/环携带判据的见证 ✓（最后做 ✓）

**目标形状** ✓：**环携带读是该值唯一用途** ✓ ⇒ 关掉子句（**两站同关** ✓）后该值**掉出溢出集** ⇒ 无槽 ⇒ 读原始 SSA ⇒ **必须红** ✗。

* 起点事实 ✓（语料可复现 ✓）：环携带对 **356** ✓（`back=0` 201 ✓ / **`back=1` 155** ✓ = 读在发射序上**早于**定义 ✓）；
  `back=1` 的 def tag 头部 ✓ `load` 79 ✓、`optional_payload` 20 ✓、`cmp_eq` 20 ✓、`call` 13 ✓、
  `array_elem_val` 10 ✓、`rem` 8 ✓。
* 方法 ✓：
  1. **临时探针** ✓（**只 log、行为中立** ✓）：改写站遍历里对 `back=1` 配对打
     `def=<idx> tag=<tag> linear_uses=<n>` ✓（`linear_uses` = 该 def 在**本体内非环携带**的用途数 ✓）
     ⇒ 筛 **`linear_uses == 0`** ✓。
  2. 有候选 ⇒ 跑"两站同关"注入版 ✓ ⇒ 该用例**必须红** ✗；若仍绿 ⇒ **查注入版 IR** ✓
     （`ZIG_CO_ZFLAGS="--verbose-llvm-ir"` ✓；**不可与 `--debug-log` 同用** ✗）⇒ 验证假设"发射器对已溢出值一律经槽取值" ✓（**尚未证实** ✗）。
  3. 无候选 ⇒ **造形状** ✓：值**只**在环内、站前被读 ✓，且**无**线性后续用途 ✓（如环内条件/重写只在该环内闭环 ✓）。
  4. 若最终仍无法见证 ⇒ **如实记"已达但无见证"** ✗ 并**保留**判据 ✓
     （架构论证：站在读与"该读下一次执行"之间 ✓；且**决定集与改写站必须同步** ✓ = 不变量 ✓，**不是优化** ✗）。
* 逃生通道（如需关子句 ✓）：容器处 `flatCfgStationRunsAfterUse` ✓；标记处 `flatCfgUseIsLoopCarried(..., .value = marker)` ✓；
  **溢出改写那条不应删** ✗。
* 验收 ✓：拿到见证 ⇒ **加钉子** ✓ + 全量水线 ✓；否则形成**可复核的"无见证"论证** ✓（含注入版 IR 证据 ✓）。

## 4. 顺序 · 纪律 · 验收 ✓

1. 任务 A（小、快、独立 ✓）⇒ 2. 任务 B（纯文档 ✓，**不需重建** ✓）⇒ 3. 任务 C（深 ✓，需注入实验 ✓）。
* 改**编译器源码** ⇒ `./work/build.sh` ✓ + 水线（tests ✓ / 单测 ✓ / reject + 七关 ✓）；纯文档 ⇒ 不建 ✓。
* 注入/探针 ✓：**测完必须回退 + 重建 + 指纹比对** ✓（`git checkout -- work/zig-src/src/z_lower.zig` ✓ ⇒ 指纹须回到
  `8f77bf63…` ✓ = 复原的机器证明 ✓）。
* 一次 bash 一件事 ✓；`--debug-log z_lower` 与 `--verbose-air` **不可同用** ✗；新钉子**必须实测敏感** ✓
  （禁用判据 ⇒ 必须红 ✗；**靠巧合通过 = 假 tripwire** ✗）。

## 5. 挂起项：家里机指纹核对 ✓（只读 ✓）

```sh
cd /home/zfl9/zig-co/work/zig-src
find src lib/std build.zig -name '*.zig' | wc -l            # 期望 712
find src lib/std build.zig -name '*.zig' | sort > ../../../work/tmp/a.txt
git -C /home/zfl9/zig-co ls-files work/zig-src/src work/zig-src/lib/std work/zig-src/build.zig \
  | sed 's#^work/zig-src/##' | grep '\.zig$' | sort > /home/zfl9/zig-co/work/tmp/b.txt
diff /home/zfl9/zig-co/work/tmp/a.txt /home/zfl9/zig-co/work/tmp/b.txt   # 期望空；非空即点名
```

发布口径三问（tag 名 ✓ / 是否发产物 ✓ / 版本串说明口径 ✓）仍"暂不急" ✓。

## 6. 参考档 ✓

* `docs/sessions/2026-09-20-handoff-late-night.md` ✓（弧线交接 ✓：判据语义 ✓、五处承重站点 ✓、见证状态表 ✓、注入手册 ✓）
* `docs/sessions/2026-09-20-loop-carried-liveness-landing.md` ✓（主记录 ✓：缺陷 ✓ / 修法 ✓ / 三注入全绿 ✗ / 假钉子教训 ✓）
* `docs/sessions/2026-09-20-backstop-retirement-handoff.md` ✓（我上一棒的兜底交接 ✓；其 §4 已被弧线以方案 B 承接 ✓）
