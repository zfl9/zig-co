# 交接：走查覆盖弧线收官（2026-09-21 夜 → 2026-09-22 凌晨；公司机接续）

> 性质 ✓：**会话交接 + 现场快照** ✓（不是规约 ✗）。上一版 = `docs/sessions/2026-09-20-handoff-late-night.md` ✓。
> 写档时点 = 弧线刚全部落地并推送 ✓；**认树不认 HEAD** ✗ —— 本档自身还会前进一格提交 ✓，
> 故现场一律以**代码树指纹**为准 ✓（`work/zig-src/build/stage3/.source-stamp` ✓）。

## 1. 现状一句话 ✓

计划 ① 前置位图 ✓ 与计划 ② 差分 oracle ✓ **均已落地**；上游笔记 §7 的**高/中两档全部关账** ✓；
census 证明本轮全部落地**零帧漂移** ✓；**仅剩**一项**待拍板的设计变更**（帧 padding 回收 ✓ 上限 −22% ✓）
与两项**等您一句话**的杂项（发布口径 A ✗、`3.3.3.3.` 语义 ✗）。

| 项 | 值 |
|---|---|
| 代码树指纹 ✓ | `ce3bb874d9eb58a9354ba80e9350f6e842523a2a8ecedc057f0da36310d8013a` ✓ |
| HEAD ✓ | 本档之后一格 ✓ ⇒ `git log --oneline -1` ✓ |
| 工作区 ✓ | CLEAN ✓；未推送 = **0** ✓ |
| 本会话提交 ✓ | **16 个**（不含本档 ✓；含本档 ⇒ `git log --oneline aeb5a521..HEAD \| wc -l` ✓） |
| 水线 ✓ | Debug **501/501** ✓、ReleaseFast **501/501** ✓、单测 **61/61** ✓、reject **49/49 + 九道自检** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓） |

## 2. 这 16 个提交做了什么 ✓（弧线）

**A 计划 ①：前置位图**（`62c2d6d7` ✓ + 档 `3e73ba68` ✓）
两处**不带 target** 的 verify 家族（`assertEmitOrder` ← `assertLowered` ✓；`flatCfgVerifyBody` ✓）套不上
typed 护栏（`flatCfgDataHoldsRef` 要 target ✗）⇒ 走查漏读会让**验证变弱** ✗。落地
`flatCfgScanUnreportedRefs` ✓（每函数一次只读扫描 ✓：扫 Data 载荷的**自然对齐字** ✓，用 Air 自己的
ref 解码取候选 ✓ ⇒ interned 类型/常量自动出局 ✓，再以 `.find` 问走查 ✓）⇒ 位图入 `FlatPlan.unreported_ref` ✓，
两站点**置位即 decline** ✓。

**B 计划 ②：差分 oracle → 仪器 → 门**（`dacd719b` ✓、`6e304419` ✓、`b91ad20c` ✓ + 三份档 ✓）
`flatCfgAuditPrintedOperands` ✓：用**上游打印器**作第二意见 ✓（渲染每条值操作数指令 ✓、抽 `%N` ✓、
逐个 `.find` 问走查 ✓、不一致即 `log.err` 点名 ✓）；开关 `ZIG_CO_AUDIT_AIR_OPERANDS` ✓（默认零开销 ✓、
无打印器即整体编译掉 ✓）。门 = `work/tools/check-operand-audit.py` ✓ 挂 `work/run-reject.sh` ✓。

**C 上游笔记 §7 中优先项：槽分类不变量**（`8e512fb9` ✓ + 档 `40365ab7` ✓）
C 后端用 `freeLocal` 的 assert 守槽分类 ✓；本仓**不做槽复用** ✗ ⇒ 洞不存在 ✓，但**记录下来的分组边界**
（`local_start`/`spill_start`/`child_start`/`param_count` ✓）**无人核** ✗，而**帧偏移全由它们导出** ✓ ⇒
落 `FrameLayout.audit()` ✓（存在组按秩单调 ✓、存在组非空 ✓、缺席组起点未设 ✓、`param_count` 对上 ✓）。
单测 60 → **61** ✓。

**D 帧预算两笔测量**（`b78e0d7b` ✓、`8770813a` ✓ + 档 `4d358011` ✓、`7cc67d2e` ✓）
`frame-bytes-census.py` ✓ 增补 **padding 归属** ✓（按"紧随其后的字段所属组" ✓ + `tail` 单列 ✓ +
**自校验** ✓：各档之和必须 == 帧表 `padding` ✓，否则 `sys.exit` ✓）；`z_lower.zig` 帧分解块同步加该诊断 ✓。

**E 其它**（`9d6b72c2` ✓、`1e5b939c` ✓）
第二意见的**独立性结论**与一次**有据回退** ✓；移植清单补**新依赖边** ✓（`z_lower` 现直接 `@import`
`Air/print.zig` + `build_options` ✓ ⇒ 上游改签名即**编译期红** ✓，不是静默失配 ✓）。

## 3. 仪器与判据现态 ✓（`work/zig-src/src/z_lower.zig`）

| 件 ✓ | 落点 ✓ | 触发方式 ✓ |
|---|---|---|
| `flatCfgScanUnreportedRefs` ✓ | 前置位图 ✓ | 恒开（每函数一次 ✓）；命中即 `log.err` ✓ |
| `FlatPlan.unreported_ref` ✓ | 位图 ✓ | 两处 verify 站点查位图 ⇒ 置位 `decline` ✓ |
| `flatCfgAuditPrintedOperands` ✓ | 差分审计 ✓ | `ZIG_CO_AUDIT_AIR_OPERANDS=1` ✓（+ `--debug-log z_lower` 看读数 ✓） |
| `flat_cfg_zpass_tags` / `flat_cfg_audit_skip_tags` ✓ | 审计跳过集 ✓ | 编译期 + 跳过 ✓ |
| `FrameLayout.audit()` ✓ | 帧分组边界 ✓ | 布局完成、读边界的诊断之前 ✓（`std.debug.assert` ✓） |
| 帧 padding 诊断 ✓ | `flat cfg frame padding:` ✓ | `--debug-log z_lower` ✓ |

**门（`work/run-reject.sh` ✓ 九道）** ✓：`check-reject-annotations.sh` ✓ → `check-guard-coverage.sh` ✓ →
`audit-borrows.py` ✓ → `check-zir-data-lockstep.py` ✓ → `check-glossary-anchors.py` ✓ →
`check-delivery-ladder.py` ✓ → `check-dispatch-shape.py` ✓ → `check-carrier-reach.py` ✓ →
**`check-operand-audit.py` ✓（本会话新增 ✓）**。

## 4. 读数账 ✓（本会话实测 ✓）

**差分审计** ✓：全量 **895 次审计收束 / 55,891 条指令 / 未命中 0 / 越界渲染 0 / `air changed` 0** ✓；
门钉子 = **10 次 / 857 指令 / 0 分歧** ✓（5 例 ✓：`marker-slot-loop-carried` ✓ `while-let-loop-suspend` ✓
`control-loop-continue-label` ✓ `zcall-multi-sites` ✓ `switch-yield-cross` ✓）。

**帧预算** ✓（497 例 / **895 帧** / 组和 **11.9** / 均帧 **15.2** ✓）：

| 组 | 均/帧 | 占比 | | padding 归属 | 均/帧 | 占比 |
|---|---|---|---|---|---|---|
| `locals` | 3.9 | 32.6% | | **`params`** | **1.6** | **49.0%** ✗ |
| **`padding`** | **3.3** | **21.7%** | | `locals` | 0.9 | 27.0% |
| `params` | 3.0 | 25.0% | | `tail`（帧级取整） | 0.4 | 10.9% |
| `child` | 2.8 | 23.5% | | `spills` | 0.2 | 6.9% |
| `spills` | 1.2 | 10.5% | | `child` | 0.2 | 6.2% |
| `pc` | 1.0 | 8.4% | | `pc` | 0.0 | 0.0% |

**零漂移 ✓**：`frames=895` ✓ / 组和 11.9 ✓ / 均帧 15.2 ✓ / 载体 `spill 356·19` ✓ `container 6·6` ✓
`marker 2·1` ✓ / 降级 `later_segment 163·94` ✓ `loop_carried 97·59` ✓ `use_shape 73·60` ✓
`no_segment 26·24` ✓ `station_arg 2·2` ✓ —— **与会话开头台账逐项相等** ✓。

## 5. 注入手册 ✓（取证的标准动作 ✓）

**规矩 ✓**：钉子/门**必须被实测触发** ✓ ⇒ 每枚都做**禁用/篡改对照** ✓，且**撤净后要证明复原** ✓
（`git diff` 空 ✓ 或指纹回原值 ✓）。注入手法 ✓：Zig 禁 `return` 之后代码 ✗ ⇒ 用**置空 / `false and`** ✓；
未用变量 ✗ ⇒ `_ = x;` ✓。

1. **差分审计能红** ✓：把 `flatCfgAuditPrintedOperandsGated` 里的
   `const found = try flatCfgWalkUser(&walker, user, .{ .find = operand });` ✓
   换成 `_ = try flatCfgWalkUser(...); const found = RefWalker.VisitResult{ .ok = true, .found = false };` ✓
   ⇒ 门 `rc=1` ✓ 并**点名计数** ✓（单例 96 条 ✓；门五例 146/48/96/88/26 ✓）。撤净 ⇒ `git diff` 空 ✓。
2. **帧边界审计能红** ✓：去掉 `appendLocal` 里的 `self.local_start = @intCast(self.types.items.len);` ✓
   ⇒ 崩溃栈点名 **`z_lower.zig:801 in audit`** ← `flatCfgEmitPlan` ✓。
3. **前置位图能红** ✓：`flatCfgScanUnreportedRefs` 里 `@memset(marked, false)` ✓ → `true` ✓
   ⇒ 语料 **`pass=4 / reject=497 / crash=0`** ✓ + 621 条 decline 日志 ✓。

**注意 ✗（本轮血泪 ✓）**：`work/run.sh` 的 **`CRASH` = 编译器崩** ✓（`rc=128+signal` ✓），**不是**程序段错误 ✗
—— 我第一轮把它读成"审计扰动发射" ✗，是**误读** ✓；崩溃栈在 `t_*.c.log` 里 ✓，读栈要先看**最内层帧** ✓。

## 6. 关键结论与边界 ✓

* **独立性 ✓**：上游 `Air/Liveness.zig` **+6/0** ✓、`Verify.zig` **+3/0** ✓、`print.zig` **+64/−2** ✓
  （两处 MOD 均在 `select` 打印 ✓）⇒ 上游 tag 枚举**未被 fork 改动** ✓。
* **不可用的第二意见 ✗**：`categorizeOperand`（`.none` 兼表"提到了但存活" ✓）；`Liveness/Verify.zig`
  （`z_* => unreachable` ✓ ⇒ 对 z_fn AIR 走不通 ✓）。
* **打印器对容器族 = 两处皆不可用 ✗**：改写后渲染 ⇒ SIGSEGV ✓；**在 `zLowerFnBody` 入口**（原始 AIR ✓）
  渲染 ⇒ **仍 `CRASH` rc=134 ✓ + 四例 `compile timeout(>60s)`** ✓ ⇒ **既不稳又太贵** ✓ ⇒ 排除成立 ✓、
  **不留** `include_containers` 死开关 ✗。容器族侧继续由**容器层判据**覆盖 ✓。
* **审计的盲区 ✓（已写进门/仪器头注 ✓）**：① 单方向 ✓（只报"渲染了而走查没报" ✓；走查**多读**是保守侧 ✓
  只涨帧 ✓，不报 ✗）；② 容器族与 `br`/`repeat` 在范围外 ✓；③ **信任打印器** ✓（它是**第二意见**不是权威 ✓）。
* **padding 的 −22% 是上限** ✗：对齐的**必然**需求仍在 ✓；精确下界要按每帧 `frame_align` 另算 ✗。

## 7. 下一棒候选 ✓（按价值序）

1. **待您拍板 ✗：帧 padding 回收** ✓ = **设计变更** ✓。收益上限 = 均帧 **15.2 → 11.9（−22%）** ✓
   （近半是"1 字节 `pc` 槽之后的过渡对齐" ✗）；代价 = **字段置换间接层** ✓（槽下标在 `appendSlot` 时
   已发出 ✓）+ 触碰**组秩不变量** ✓（`pc` = field 0 ✓，被 dispatch 与单测依赖 ✓）。
   **若拍板做 ✓**：先算**理论下界**（按每帧 `frame_align` ✓），再设计置换层 ✓ —— 不要直接动手 ✗。
2. **待您一句话 ✗**：发布口径 A（tag `0.15.2` ✓ / 是否出产物 ✓ / 版本串说明 ✓）；`3.3.3.3.` 语义 ✓。
3. **低档（数据已备 ✓，未开工 ✗）**：① 槽按 `(类型, 对齐)` 复用 ✓ —— 靶子是 **`locals` 3.9**
   （**不是** `spills` 1.2 ✓，后者已被载体/降级判据压到最小档 ✓）；② 同段内**逐边死亡**精细复用 ✓；
   ③ 纯值无人引用则不发射 ✓（**须先证**不影响站点序号/段映射 ✗）。
4. **可选 ✓**：把 padding 的**理论下界**补进 census ✓（现只给上限 ✗）；容器族若要差分覆盖 ⇒ 只能
   **自建枚举或换源** ✓（打印器已证不可用 ✗）。

## 8. 纪律速查 ✓（本轮踩过或重申的 ✓）

* **一次 bash 只做一种任务** ✓；**运行类动作直接执行** ✓；判成败只认脚本自身摘要 ✓。
* **`ast-check` 只认** `./zig ast-check <单文件> && echo "AST OK"` ✓（禁 `| tail` 后再看 `rc` ✗）。
* **编辑后三连** ✓：`git diff` 自审 → `ast-check` → build ✓。
* **新文件未 `git add` 前 `git commit --only <新路径>` 会报 `pathspec … did not match`** ✗ ⇒ 先 `add` ✓。
* **中性重构以 Δ0 度量闭环** ✓（本会话以**全量 census 逐项相等**闭环 ✓）。
* **交接档不得钉自身提交哈希** ✗ ⇒ 钉**代码树指纹** ✓ + 让读者 `git log -1` ✓。
* **CJK 密集长锚点不可靠** ✗ ⇒ 改**行号定点 python 编辑 + 每步 `assert`** ✓；锚点**不得跨行拼接** ✗。
* **`git commit -m` 单引号 + 消息内禁 ASCII 撇号** ✓（本轮两次 amend 即为此 ✗）。
* **上游 merge 前先跑** `python3 work/tools/check-zir-data-lockstep.py` ✓ 与 `check-glossary-anchors.py` ✓。

## 9. 落档索引 ✓

* `docs/zpass-roadmap.md` **§17.18 – §17.23** ✓（本会话逐条记档 ✓，含两处**响亮更正** ✓）。
* `docs/sessions/2026-09-21-missed-ref-coverage-plan.md` ✓（计划 ① / ② 原始蓝图 + §2.5 复核结论 +
  §2.6 已落地 ✓）。
* `docs/sessions/2026-09-21-upstream-backend-notes.md` ✓（C 后端心得 + §7 采纳清单**全关账** ✓）。
* `docs/zpass-port-checklist.md` ✓（新依赖边 ✓ + 阅读顺序 ✓）。
* 工具 ✓：`work/tools/check-operand-audit.py` ✓、`work/tools/frame-bytes-census.py` ✓（新增 padding 档 ✓）。

## 10. 开工三条命令 ✓

```sh
cd ~/zig-co 2>/dev/null || cd /root/zig-co
git pull --ff-only && git log --oneline -1 && cat work/zig-src/build/stage3/.source-stamp
./work/build.sh && ./work/run-unit.sh
./work/run-reject.sh          # 49/49 + 九道自检；末三行 = 载体门 / 审计门读数
# 需要帧账时（会多花一次全量）：
#   ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh && python3 work/tools/frame-bytes-census.py
```

**公司机注意 ✓**：树只要与指纹 `ce3bb874…` 一致 ✓ ⇒ 水线读数应逐项复现 ✓；`build/` 是本地缓存 ⇒
必须重新 `./work/build.sh` ✓（版本串 `0.15.2+ztask.<指纹>` ✓ 即认树的凭据 ✓）。
