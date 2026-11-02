# `Failure.Internal.Check` 的成员命名：四个 check 怎么叫才算说清

> **记录日期 2026-11-02**。性质：设计讨论（`docs/discussions/`，只作参考、不作判据）。
> **状态：已裁定并落地（2026-11-02）**，落地形状与验收读数以 `docs/open-issues.md` §2 为准；本文
> §1–§5 的分析与清单保留当时的提法。裁定：§6 三条按“同批拆 token／note 同词／前缀 `lowered-`”执行，
> 并追加两条——token 与既有 `self-check:` 日志词**同拼法**（族前缀 + 本名，同一个字符串），
> 以及原本无日志行的五条不变量同批补行。两处落地时与本文提案不同：枚举名取与 `emitted_body` 对称的
> `EmittedBodyViolation`（而非 `EmitViolation`），`nesting_deeper` 取 `nesting_beyond_cap`（"deeper"
> 没写比什么深）。
> 基线：仓 HEAD `4db9da26`（已 push，工作树干净）。文内行号只在该 HEAD 上有效，重做时按符号名定位。
> 触发点：用户读 `internal.check{emitted_body|lowered|plan|survey}` 时指出“光看名字其实完全不知道是
> 什么 check 失败了”，并追问这是否说明命名不够好。结论是不好，但缺陷不在“名字不好听”，而在
> 两处拼法与一处信息丢失（§3）。

---

## 1. 结论

`Internal.Check` 的四个成员回答的是“**pass 的哪个产出没过验证**”，而“**哪条不动量破了**”本该由 payload
回答。这个分工本身是对的（`Internal.Decode` 也是同一分工：`air`/`spawn`/`drive` 回答“读的是什么”），
但四个成员里有三个没做到，其中 `.lowered` 是真正的信息丢失：

1. 三个成员与自己的 note 不同拼法（`plan` 对 “the plan audit”、`survey` 对 “the body survey”、
   `lowered` 对 “the lowered body”）；
2. `lowered` 是过去分词、无对象（§8.2 明令禁止的形态，参照已退役的 `z_ctx_validated`），
   也读不出它与 `emitted_body` 的分工；
3. `Kind` 是空名；
4. **`.lowered` 把八条不同不动量压成一个 `false`**，token 只写 `check-lowered`（把阶段名再说一遍），
   于是 note 只能把三种可能并列写出来（“an index dangles, a body cannot be read back, or a use
   precedes its definition”）——**check 已经知道是哪一条，报文却让排查的人自己猜**。

## 2. 概念表（现状）

| 成员 | 实际检查什么（符号名） | note | debug token |
|---|---|---|---|
| `emitted_body: Kind` | 每个发射体提交前：指令恰好落一次、操作数在每条路上先定义、槽指针对齐（`checkEmittedBody` + `checkSlotAlign`） | `the emitted body failed \`X\`` | `emit-verify-{duplicate,missed-ref,dominance,slot-align}`（4 条，具名） |
| `lowered` | 整个 lowered AIR 的自足性（`checkLowered` → `checkEmitOrder`）：主体可读、索引不悬垂、容器子体可读、结构引用在全集内、嵌套未超上限、无 residue、操作数 walker 没漏、use 不先于 def | `the lowered body is not self-contained: an index dangles, a body cannot be read back, or a use precedes its definition` | `check-lowered`（1 条，无名） |
| `plan: []const u8` | plan 表审计的 18 条 verdict（`checkPlan`，如 `loop body without a repeat tail`） | `the plan audit could not account for this body: {s}` | 那句 verdict 原文（另有 `plan-audit-fail: reason=` 日志） |
| `survey: Audit` | survey 表的容量与 `z_yield` 普查（`Survey.Audit`） | `the body survey failed \`X\`` | `survey-air-table-{block,cond,try,try-ptr,inline}`、`survey-yield-table`（6 条，具名） |

`checkLowered` 的八条拒绝在**日志层已经各自有名字**（`self-check:` 事件），只是从来没有进入 `Failure`：

| 不动量 | 现有日志行 | 今天的 token |
|---|---|---|
| 主体在 `air_extra` 里读不出来（两处越界判定） | 无 | `check-lowered` |
| 指令索引越过 live AIR | 无 | 同上 |
| 容器子体读不出来（`childrenOf` 返回 null） | 无 | 同上 |
| 结构引用不在全集内 | 无 | 同上 |
| 嵌套超过 pass 上限（发射器本该先拒） | 无 | 同上 |
| 可达体里还有 residue | `self-check: residual-z-inst tag=… inst=…` | 同上 |
| 操作数 walker 漏了一个 ref | `self-check: operand-walk-missed-ref tag=… inst=…` | 同上 |
| 使用先于定义（emit order） | `self-check: dangling-or-out-of-order-use tag=… inst=…` | 同上 |

## 3. 缺陷

### 3.1 一个概念两种拼法（§8.1）

note 里叫 `the plan audit`、`the body survey`、`the lowered body`，成员却叫 `plan`、`survey`、`lowered`。
读者在报文里看到的词，回到代码里搜不到；反过来，`internal.check.plan` 读起来像“plan 这一步失败了”，
而实际含义是“plan 审计发现它没法把某个体记上账”。

### 3.2 `lowered` 是过去分词、无对象（§8.2）

`lowered` 既没有对象（lowered 什么？），也不带动作的施受关系。同一个文件里 `emitted_body` 是有对象的
名词短语，于是两个兄弟成员一个回答“哪个体”，另一个回答“一个过去分词”——读者无法从名字看出分工
（整个 lowered AIR vs 每个发射出来的平坦体）。

### 3.3 `Kind` 是空名

`Check.Kind = {duplicate, missed_ref, dominance, slot_align}` 枚举的是四条发射期验证拒绝；
`Kind` 只说“某种 kind”，读者必须读到 `token()` 才知道它是 `emit-verify-*` 那一族。

### 3.4 token 层：两条具名、两条不具名

家族里已经有两条“每个拒绝一个具名 token”的先例（`emit-verify-*`、`survey-*`），两条没有：

- `.lowered` 的 `check-lowered` 把阶段名又说了一遍，在 transcript 里等于没有名字，`Failure.debugDetail`
  与 `residue:` 行的 `failure_detail=` 因此都拿不到可查的标识；
- `.plan` 的 payload 是一句自由文本。这是**有意的**（§4 的“不做”），但它意味着四个成员里
  `failure_detail` 的取值有三种形态：token、token、句子、token——读者无法预期第 4 个字段是名字还是话。

### 3.5 复核更正：`checkLowered` 的文档与实现一致

初读时怀疑 `checkLowered` 的注释声称“(2) zero z instruction residue in reachable bodies”而函数体里没有
residue 判定。复核后确认**没有这处不符**：residue 检查在它调用的 `checkEmitOrder` 里
（`Air.isZResidueTag` 分支，带自己的 `self-check:` 日志）。这条记在这里是为了不让下一轮复审重复怀疑。

## 4. 方案

### 4.1 改名（必做，纯机械）

| 现 | 新 | 消除的误读（§8“改名的证明责任”） |
|---|---|---|
| `Check.lowered` | `Check.lowered_body` | 现在读成“lower 这个动作/过去分词”；改后与 note 的主语同形，且与 `emitted_body` 构成一对可比较的体 |
| `Check.plan: []const u8` | `Check.plan_audit: []const u8` | 现在读成“plan 这一步”；改后与 note 的 “the plan audit” 同词 |
| `Check.survey: Audit` | `Check.survey_audit: Audit` | 同上；note 顺带统一成 “the survey audit failed \`X\`”（今天写 “the body survey”） |
| `Check.Kind` | `EmitViolation` | `Kind` 不说是什么的 kind；改后点名“发射期验证的拒绝”，且 `Violation` 是 `self-check:` 已在用的词族 |

改完四个成员名与各自 note 的主语逐字同形：`internal.check.emitted_body` / `lowered_body` /
`plan_audit` / `survey_audit`。

### 4.2 给 `lowered_body` 真名字（建议同批）

`checkLowered` 由 `bool` 改 `?LowerViolation`，`checkEmitOrder` 同改（或返回同型），把 §2 表里的八条
不动量变成具名成员，名字直接沿用已有的 `self-check:` 词：

| 成员 | token | 现有日志行 |
|---|---|---|
| `main_body_unreadable` | `lowered-main-body-unreadable` | 新增（今天无日志） |
| `dangling_inst` | `lowered-dangling-inst` | 新增 |
| `nested_body_unreadable` | `lowered-nested-body-unreadable` | 新增 |
| `structural_ref_absent` | `lowered-structural-ref-absent` | 新增 |
| `nesting_deeper` | `lowered-nesting-deeper` | 新增 |
| `residue` | `lowered-residue` | `self-check: residual-z-inst` |
| `operand_missed` | `lowered-operand-missed` | `self-check: operand-walk-missed-ref` |
| `use_before_def` | `lowered-use-before-def` | `self-check: dangling-or-out-of-order-use` |

note 从“并列三种可能”变成一句：`the lowered body failed \`lowered-use-before-def\``。收益是 ICE 诊断
从“三种可能之一”变成“就是这一条”，代价是两个函数签名 + 8 个 token + 单元测试。

**边界**：token 前缀用 `lowered-` 而不是 `check-`，与 `emit-verify-`、`survey-` 构成三条互不混淆的族；
`self-check:` 日志行保持原样（它们是日志契约，改名要另走一次日志词表变更）。

### 4.3 不做：把 `.plan_audit` 的 18 句 verdict 变成 token

`checkPlan` 的返回是具体句子（`loop body without a repeat tail`、`survey walk downgraded`），
`plan-audit-fail: reason=` 也已原样进 transcript。换成 token 只买到“grep 形状统一”，代价是 18 个新词
与一张“token → 句子”的对照表，而读者今天读到的已经是能直接行动的话。按 §8.9（不要矫枉过正）保留。

## 5. 影响面与验收（落地时照此执行）

**代码**：`Failure.Internal.Check`（4 个成员名 + 枚举名，4.2 再加 8 个成员）、`reportInternalFailure`
的 4 条 note、`checkLowered`/`checkEmitOrder` 的返回类型与 8 处 `return false`、`checkPlan`/`checkSlotAlign`
的构造点各 1 处、单元测试 `the failure model keeps shapes and internal failures on their own side`。

**门**：`check-failure-origins.py` 的家族文字（`internal.check.emitted_body` → 其余成员的描述）、
`check-log-schema.py` 的 `FIELD_KEYS`（若新 token 以字段形式出现）、`teeth`（sweep 里若有注入
`check-lowered` 的用例需同步）。

**文档**：`docs/failure-handling.md` 的分类表与 helper 表、`docs/open-issues.md` 的两行决策表
（“诊断措辞按谁能修分族”“诊断标签”）、`docs/conventions.md` §8.4/§8.8（若列到这些成员名）。

**验收**：`./work/build.sh`、`./work/run-unit.sh z_lowering`、按主题抽样的 `run-tests.sh`
（收口时一次全量）；`./work/gates.sh` 全绿。改名走 `work/tools/rename-identifiers.py`
（`--map` 一次给全表，改完 `--verify-sweep` 断言旧名消失）。

## 6. 待裁定

1. 只做 4.1（改名），还是 4.1 + 4.2（改名 + 拆 token）同批？建议同批：否则 `lowered_body` 的 token
   仍是 `check-lowered`，下一轮还得再来一次，文档要改两遍。
2. `.survey_audit` 的 note 是否一并从 “the body survey failed \`X\`” 改为 “the survey audit failed \`X\`”
   （与成员名同词）。
3. 4.2 的 8 个 token 前缀用 `lowered-`（与 `emit-verify-`/`survey-` 并列）是否认可；若不认可，
   替代是 `verify-`（`verify-lowered-use-before-def`，更长但与 `emit-verify-` 更近）。
