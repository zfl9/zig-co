# `z_lowering` 日志、调试开关与字符串盘点

> **记录日期 2026-11-01**。性质：只读盘点与设计提案；本文只新增此档，不改源码、测试、工具或规范。
> 讨论档按 `docs/README.md` 的层级只作参考，不作判据；可执行项若要转正，只改
> `docs/open-issues.md`，诊断行的现行契约仍以 `docs/failure-handling.md` 为准。
>
> **基线**：仓 HEAD `aba8af07`（`docs(failure): align rollback and origin notes with the code`），
> 工作树干净。`src/z_lowering.zig` 的 sha256 为
> `6494aff292a09b1eba00188b4048067c53abe3082027f87b72f2939c4c4f31d0`，`wc -l` 为 **11480**。
> `docs/failure-handling.md` 的 sha256 为
> `defd460247df1d61d83296b5ec71d15cdbf0b54b745a496aac696c9842027586`，280 行。
> 行号只对上述快照有效；动手前用函数名、事件前缀重新定位。

>
> **落地更新（2026-11-01）**：用户裁定 `ZIG_CO_AUDIT_AIR_OPERANDS` 与 `ZIG_CO_ZVERIFY_MUTATE` 两个
> 调试开关都不再需要，`auditPrintedOperands`／`mutateEmittedBody` 与门 `operand-audit`／`zverifier`
> 一并删除；外部 census/审计事件名改为 kebab-case，并新增门 `log-schema`（词法、字段表、无 `getenv`；
> 失败记录的归属仍由 `failure-origins` 管）。本文 §3.8 的“保留开关”建议已被该裁定取代。
>
> 同日的后续裁定把最后两条例外也并入了普通事件语法：失败记录改为 `failure: <origin>` /
> `spawn-refusal: <origin>`，自检日志改为 `self-check: <violation>`，回滚改为
> `rollback: func=...`；`Check.token()` 中返回自由文本的那一个改名为 `Check.detail()`，
> `local-no-segment` 的 `side=alloc|user` 改为 `role=def|use`。日志字段 `user`、`user_tag`、
> `user_pos` 也分别改为 `use_inst`、`use_tag`、`use_pos`；`user_seg` 局部量并入 `use_seg`。代码里
> 表示 AIR 使用指令的 `user`（`UsersIndex`、`user` 参数）保留，它与“人类用户”和 `use` 边区分。
> 本文 §4.2、§6 中“保留两个精确前缀”的建议是历史方案，现行契约以 `docs/failure-handling.md` 与
> `docs/open-issues.md` 为准。

---

## 0. 结论摘要

`z_lowering` 的日志不是“太多”，而是**没有单一词汇来源**：失败原点、每函数普查、落位普查、
自检细节、环境开关各写一套，行首格式、字段命名和字符串参数各随作者习惯。50 个日志调用点里
能数出 **34 种行首写法、65 个字段 key**；其中真正有外部消费者的只有失败原点、spawn 拒绝、
帧/槽位普查和操作数审计，其余是纯调试细节。

三个有外部消费者的层面必须当接口：

1. **失败记录**：`failure origin=`、`spawn refusal: origin=`（门 `failure-origins`、teeth 注入、
   `docs/failure-handling.md`）。
2. **census**：`frame bytes:`、`frame padding:`、`spill placement:`、`body slot placement:`、
   `call result delivery:`、`value container placement:`、`yield value placement:`、
   `local demote:`、`carried:`（`census-frame-bytes.py`、`census-corpus-footprint.py`、
   `check-delivery-ladder.py`、`check-carrier-reach.py`、`docs/perf-baseline.md`）。
3. **按需审计**：`operand audit:`（门 `check-operand-audit.py`）。

其余行（`zassert:`、`verify-*`、`walk-abstain`、`rewrite-abstain`、`spill-rewrite`、
`note=store-of-alloc`、`drive skipped`、`plan audit fail`、`z_inst residue`、`func ...`）
只进 debug transcript 和活文档，可以按统一 schema 重排，但重排是**接口变更**：工具、门和活文档
必须同批改，`docs/sessions/**`、`docs/archive/**`、历史 `docs/discussions/**` 不追改。

两个 `getenv` 都是文档化的门开关（`ZIG_CO_AUDIT_AIR_OPERANDS`、`ZIG_CO_ZVERIFY_MUTATE`），
不是散落的临时探针；它们的问题在别处：POSIX-only、每次 body 重读、未知值只记日志不失败。
源码里没有 `std.debug.print` 或手写 stdout；唯一的打印是操作数审计用 `AirPrint` 渲染指令，
以及 82 处 `abortCompilation` 的 panic 报文。

建议的收敛方向是**三层 + 一套词法**，而不是继续加日志：

- 失败层：保留现有 `failure origin=` / `spawn refusal: origin=` 的精确拼写；
- 普查层：事件名统一为 kebab-case（`frame-bytes:`、`spill-placement:` …），字段名统一为
  snake_case，值只用 tag 名、kebab token 或数字；
- 细节层：只在拒绝路径打印，事件名 + `key=value`，不再把说明文字塞在值后面。

并用一道 `check-log-schema.py` 把事件名、字段名和“每个日志行都有事件头”钉住，避免下一次
编辑又长出 `note=`、`t=`、`air=` 这类一次性写法。

---

## 1. 计数与分层

| 口径 | 读数 | 说明 |
|---|---:|---|
| `log.debug` 调用 | 44 | 含 5 个失败助手、1 个 spawn 助手、5 个操作数审计、1 个未知注入值 |
| `log.err` 调用 | 6 | 操作数走查/审计的失败信号、未知注入值 |
| `log.warn` / `log.info` | 0 | 本文件不用 |
| 行首事件写法 | 34 | 见 §2；有的带冒号，有的不带；有的是 `key=` 开头 |
| 字段 key | 65 | 从日志字面量提取；`controlFlowFailureFmt` 等助手调用方传入的字段另计 |
| 失败助手 | 6 | `controlFlowFailure`、`controlFlowFailureFmt`、`instructionFailure`、`driveFailure`、`checkFailure`、`spawnRefusal` |
| `abortCompilation` 带字面量报文的调用 | 82 | panic 报文，不是 debug log；另有定义与 `alwaysAssert` 的转发 |
| 环境变量 | 2 | 都在 `build_options.enable_debug_extensions` 下 |

按用途分层：

| 层 | 行首 | 何时打印 | 外部消费者 |
|---|---|---|---|
| 失败记录 | `failure origin=`、`spawn refusal: origin=` | 任何拒绝 | `check-failure-origins.py`、`sweep-gate-teeth.sh`、`docs/failure-handling.md` |
| 阶段括号 | `func ...`、`survey:`、`plan func=`、`emit func=` | 每个 zfn/函数一次 | 活文档、人工排查 |
| census | `frame bytes:`、`frame padding:`、`body slot placement:`、`spill placement:`、`call result delivery:`、`value container placement:`、`yield value placement:`、`local demote:`、`local stack residency:`、`carried:` | 每个落成的帧/每次分析 | 四个普查/门工具 |
| 细节追踪 | `zassert:`、`verify-*`、`walk-abstain`、`rewrite-abstain`、`spill-rewrite`、`note=store-of-alloc`、`drive skipped` | 拒绝或异常路径 | 活文档 |
| 自检/残留 | `zassert zfn rollback`、`plan audit fail:`、`z_inst residue:` | 自检失败 | 活文档 |
| 按需审计 | `operand audit:` | 仅 `ZIG_CO_AUDIT_AIR_OPERANDS` 开启 | `check-operand-audit.py` |
| 环境错误 | `unknown ZIG_CO_ZVERIFY_MUTATE value:` | 注入值拼错 | 无门，靠人工 |

---

## 2. 行首事件清单

行号是基线快照中的第一个调用点；同一前缀的其余行在括号里列出。

| 行首 | 级别 | 行号 | 主要字段 | 消费者 |
|---|---|---|---|---|
| `failure origin=` | debug | 222、234、241、253、265 | `origin`、`tag`、各 origin 自己的字段 | 失败原点门、teeth、活文档 |
| `fail origin=` | debug | 881 | `origin`、`err` | 无；见 §3.2 |
| `func ...` | debug | 1754 | `func`、`is_zfn`、`z_insts`、六个计数 | 活文档 |
| `z_inst residue:` | debug | 1872 | `func`、`z_insts`、`failure`、`detail` | 活文档 |
| `zassert:` | debug | 2460、2474、3486、3497、3502 | 无固定 key；见 §3.4 | 活文档 |
| `survey:` | debug | 3897 | `func`、`bodies`、`yield_sites`、`in_loopbody`、`complete`、`reason`、`audit` | 活文档 |
| `drive skipped=` | debug | 4114 | `skipped` | 活文档（讨论档） |
| `spawn refusal:` | debug | 5228 | `origin` | spawn 拒绝门、活文档 |
| `note=store-of-alloc` | debug | 6692 | `context`、`idx`、`air_len` | 活文档 |
| `walk-abstain` | debug | 6945 | `user` | 活文档 |
| `local no segment:` | debug | 7079、7135 | `side`、`tag`、`member` | 活文档 |
| `local demote also:` | debug | 7162 | `alloc`、`reason`、`also` | 活文档 |
| `carried:` | debug | 7214、7317、10780 | `kind`、`user`、`anchor` | 普查工具、carrier 门、活文档 |
| `operand walk missed a reference:` | err | 7527 | `user`、`tag`、`target`、`offset` | 活文档 |
| `operand audit:` | debug/err | 7621、7630、7651、7660、7666、7668 | 进度、分歧、提前停止 | 操作数审计门、活文档 |
| `unknown ZIG_CO_ZVERIFY_MUTATE value:` | err | 7759 | 值 | 无门 |
| `verify-operand` | debug | 9425 | `ref`、`tag`、`user`、`user_pos` | 活文档 |
| `verify-store` | debug | 9435 | `air`、`air_len`、`ptr`、`value` | 活文档 |
| `verify-place` | debug | 9447 | `def_pos`、`use_pos`、`def_block`、`use_block` | 活文档（未列入现行清单） |
| `zassert zfn rollback` | debug | 9590 | `func` | 活文档 |
| `plan audit fail:` | debug | 9727 | 自由文本原因 | 活文档 |
| `local demote:` | debug | 10279 | `reason` | 普查工具、carrier 门、活文档 |
| `local stack residency:` | debug | 10285 | `allocs`、`stack_resident` | 活文档 |
| `spill placement:` | debug | 10369 | `candidates`、`placed` | 普查工具、活文档 |
| `frame bytes:` | debug | 10436 | `pc`、`params`、`body_slots`、`spills`、`child`、`total`、`align` | 两个普查工具、活文档 |
| `frame padding:` | debug | 10441 | `pc`、`params`、`body_slots`、`spills`、`child`、`tail` | 普查工具、活文档 |
| `call result delivery:` | debug | 10471 | `direct`、`stack`、`frame`、`stack_bytes`、`frame_bytes` | delivery 门、活文档 |
| `value container placement:` | debug | 10489 | `stack`、`frame`、`stack_bytes`、`frame_bytes` | delivery 门、活文档 |
| `yield value placement:` | debug | 10507 | `direct`、`frame`、`direct_bytes`、`frame_bytes` | delivery 门、活文档 |
| `body slot placement:` | debug | 10556 | `candidates`、`placed`、`frame_fields`、`bytes`、`largest_bytes` | 普查工具、活文档 |
| `rewrite-abstain` | debug | 10684 | `context`、`user` | 活文档 |
| `spill-rewrite` | debug | 10785 | `user` | 活文档 |
| `plan func=` | debug | 11151 | `func`、`air_len` | 活文档 |
| `emit func=` | debug | 11451 | `func`、`bodies`、`suspend_points` | 活文档 |

---

## 3. 具体问题

### 3.1 `func={}` 打印的是枚举成员名，不是函数编号

`func_index` 是 `InternPool.Index`，一个 `enum(u32)`。Zig 的 `{}` 对枚举打印
“已知成员名”或 `@enumFromInt(N)`：

```zig
log.debug("func {} is_zfn={} ...", .{ func_index, ... });          // 1754
log.debug("survey: func={} ...", .{ func_index, ... });            // 3897
log.debug("zassert zfn rollback func={}", ...);                    // 9590
log.debug("plan func={} air_len={}", .{ func_index, ... });        // 11151
log.debug("emit func={} bodies={} ...", .{ @intFromEnum(func_index), ... }); // 11451
```

同一个量在六行里有两种打印法：1754、3897、11151 直接传 `func_index`，可能打出
`.u32_type` 这类成员名或 `@enumFromInt(12345)`；1872、9590、11451 传
`@intFromEnum(func_index)`，打出十进制编号。跨构建对照日志时，读者无法判断
`func=.u32_type` 是函数还是类型表项。应统一为 `{d}` + `@intFromEnum(func_index)`。

这是本轮盘点里唯一会**直接误导读数**的格式缺陷，建议先修。

### 3.2 `fail origin=` 不在失败原点的封闭集合里

`abiSizeOrFail` 在测量失败时写：

```zig
log.debug("fail origin={s} err={s}", .{ origin, @errorName(err) });
```

它返回的是 `Zcu.SemaError`，不是 `Failure`，所以不能走 `controlFlowFailure`；但它用了
和失败原点只差一个词的 `fail origin=`。后果有两个：

1. 门 `check-failure-origins.py` 只匹配 `failure origin=`，这一行完全在契约之外；
2. `docs/failure-handling.md` 的“诊断行保留清单”没有它，但文档同时声明清单是封闭的。

它是一条有用的 error-propagation 面包屑，不建议删。应改成独立事件，例如
`abi-size-fail: origin={s} err={s}`，并把它登记进清单，明确“它不是 `Failure` 的原点”。

### 3.3 `note=store-of-alloc` 把事件名写成了字段名

```zig
log.debug("note=store-of-alloc context={s} idx={d} air_len={d}", .{ ... });
```

其他行都是“事件头 + 字段”，这一行是“`note=` 字段 + 事件值”。grep `store-of-alloc`
能找到，但 grep `^note=` 会把所有笔记行混在一起，而 grep 事件名又拿不到行首锚点。
应改成 `store-of-alloc: context={s} inst={d} air_len={d}`。

### 3.4 事件头缺失或标点不一致

同一类记录有多种开头：

- `plan func=`、`emit func=`、`drive skipped=` 没有冒号；
- `zassert:` 与 `zassert zfn rollback` 是同一家族，一个带冒号一个不带；
- `local demote:`、`local demote also:`、`local no segment:` 是三个事件，但读者要读到第二个词
  才知道它们是同一分析的不同分支；
- `operand audit:`、`operand walk missed a reference:`、`frame bytes:` 用空格分词，不是单个
  grep token；
- `verify-operand`、`verify-store`、`verify-place`、`walk-abstain`、`rewrite-abstain`、
  `spill-rewrite` 没有冒号。

这些不影响功能，但让 `grep '^event:'` 这种最自然的检索方式失效。

### 3.5 字段 key 与角色不副实

| 行 | 现状 | 实际角色 | 问题 |
|---|---|---|---|
| `verify-operand`（9425） | `user={s}` | 用户指令的 tag 名 | 其他行的 `user` 都是指令编号；同一 key 两种类型 |
| `verify-store`（9435） | `air={d}` | 指令索引 | `air` 不是量；`air_len` 才是表长 |
| `verify-store`（9435） | `ptr={s}`、`value={s}` | 两个 tag 名 | 名字像指针/值，实际是 tag |
| `verify-operand`（9425） | `ref={d}` | 候选指令索引 | 代码里 `Ref` 是 `Air.Inst.Ref`，这里是 `Index` |
| `local no segment`（7135） | `member={d}` | `@intFromBool(isBodyMember)` | 0/1 冒充编号；应 `is_member={}` |
| `local demote also`（7162） | `alloc={d}`、`also={s}` | 指令索引、另一个降级原因 | `alloc` 是角色不是量；`also` 不是名词 |
| `driveFailure`（4180、4260） | `t={}` | task 的 `Air.Inst.Ref` | 单字母 key，读者要回代码才知道 |
| `note=store-of-alloc`（6692） | `idx={d}` | 指令索引 | 与 `user`、`air`、`alloc` 同义不同拼法 |
| `operand walk missed`（7527） | `tag={s}`、`target={d}`、`offset={d}` | user 的 tag、目标指令索引、payload 偏移 | `tag` 未说明是谁的；`offset` 未说明是什么偏移 |

这些不是审美问题：按 `user=` 去聚合同一类事件时，`verify-operand` 会把一个 tag 名混进来；
按 `air=` 去 grep 指令索引时，又会漏掉所有写 `user=` 的行。

### 3.6 字段拼写与计数口径

- `in_loopbody`（3897）少一个下划线；其他复合词都是 `snake_case`。
- 每函数 z 指令普查用 `yield`、`call`、`spawn`、`resume`、`cancel`、`task` 作计数 key，
  而它们的 tag 名是 `z_yield`、`z_call`、…；`call` 与“调用动作”同形，读数时容易误读。
  建议 key 与 tag 名一致（`z_yield=` …），`z_insts` 继续表示总数。
- `drive skipped={d} z_inst(s) keep the baseline`：数字后面跟说明文字，解析器只能取到数字，
  人类又要读句子。建议 `drive-skip: skipped={d}`，把“保留 baseline”留在注释里。
- `z_inst residue: ... (already failing)`：括号里的状态没有 key；建议
  `already_failing={}`，让“为什么打这行”也可以被查询。

### 3.7 字符串化的 context/origin 参数

有五个参数是 `[]const u8`，调用点传自由字符串，编译器无法阻止拼错或语义漂移：

| 函数 | 取值 | 用途 |
|---|---|---|
| `emitChild(inst, body_kind, origin)`（8564） | `"block"`、`"inline"`、`"loop"` | 拼成 `body-walk-<origin>-body` / `-join` |
| `logAllocStore(rhs, context)`（6689） | `"call-param"`、`"block-value"`、`"ret-deliver"`、`"spill-def"` | `store-of-alloc` 的分类 |
| `redirectUses(..., context)`（10662） | `"rewrite"`、`"alloc-rewrite"`、`"ret-ptr-rewrite"`、`"ret-ptr-scratch"` | `rewrite-abstain` 的分类 |
| `placeReads(..., origin)`（10826） | `"spill-single-value"`、`"block-reads"`、`"call-result-reads"`、`"yield-reads"`、`"zero-width-reads"` | 零宽形状的失败原点 |
| `abiSizeOrFail(origin, ty)`（879） | `"drive-arg-size"`、`"drive-task-size"`、`"spawn-task-size"`、`"spawn-frame-size"`、`"spawn-ctx-size"` | 测量失败的 origin |

`emitChild` 最明显：它同时收 `BodyKind` 和字符串 `origin`，两者可以不一致；`origin` 完全
可以从 `BodyKind` 推导。其余四组是封闭的小集合，适合改成 enum + `token()`，让“新增一个
context”变成一次显式声明，而不是随手写一个新字符串。

另外两个 origin 重名值得单独看：

- `callee-not-a-function`（5328、5479）表示“callee key 不是 `.func`”；
  `callee-not-a-fn`（5331）表示“函数值取不到函数类型”。第二个名字读起来像第一个的同义词，
  实际是不同失败；建议改成 `callee-func-type-unavailable` 一类能读出区别的名字。
- `drive-status-missing` 同时出现在 `driveStatusTy`（4260，`driveFailure`）和
  `emitPlan`（11165，`controlFlowFailure`）；`ies-unresolved` 同时出现在 `decodeCallSite`
  （2340）和 `emitPlan`（11175）。如果 origin 要承担“哪一步拒的”，这两处应带阶段前缀；
  如果 origin 只承担“什么原因”，则应在文档里写明“同因可跨阶段复用”。现状是两者都像，
  读者无法从 origin 判断。

### 3.8 环境开关：不是临时探针，但有三处可收口

两个开关都在 `build_options.enable_debug_extensions` 内，都是文档化的门开关：

| 变量 | 位置 | 作用 | 门 |
|---|---|---|---|
| `ZIG_CO_AUDIT_AIR_OPERANDS` | `auditRequested`（7607） | 让操作数走查与 `AirPrint` 做差分 | `check-operand-audit.py` |
| `ZIG_CO_ZVERIFY_MUTATE` | `mutateEmittedBody`（7696） | 向发射体注入四种缺陷 | `check-zverifier-teeth.sh` |

它们不是“临时 getenv 调试代码”，不应按临时探针删除。可收口的是：

1. **POSIX-only**：`std.posix.getenv` 在 Windows 目标上会 `@compileError`。目前
   `enable_debug_extensions` 为假时整段不会被分析，但 stage3 是 Debug 构建（扩展默认开），
   所以在 Windows 上构建 Debug 编译器会在这里断。若 fork 仍声明宿主可移植，应改用
   `std.process.hasNonEmptyEnvVarConstant` / `std.process.getEnvVarOwned`；若只支持 Linux/WSL，
   则应在 `docs/build-guide.md` 写明，避免下一个人把它当跨平台代码改。
2. **值语义**：`auditRequested` 只判断 `!= null`，所以 `ZIG_CO_AUDIT_AIR_OPERANDS=0` 也会开启
   审计。文档写的是 `=1`，实现是“存在即开”。要么按文档解析布尔值，要么把文档改成“非空即开”。
3. **未知值不失败**：`ZIG_CO_ZVERIFY_MUTATE=dominanec` 只写一行 `log.err` 就返回，编译继续，
   注入没有发生；如果没有人看门日志，这和“注入跑过且通过”不可区分。门用的是合法值，所以不会
   触发，但人工排障时会误导。建议把未知值改成 `abortCompilation`，让拼写错误立刻停在眼前。
4. **每次 body 重读**：两个函数在每个 zfn body 的发射路径上各调用一次 `getenv`。这不是性能
   热点，但把变量名、解析和错误处理集中到一个 `debug_switches` 小模块，会让“这个文件里到底有
   哪些调试开关”只需读一处。

### 3.9 活文档漂移

`docs/failure-handling.md` 的“诊断行保留清单”声明是封闭集合，但以下行没有登记：

- `fail origin=`（881，见 §3.2）；
- `drive skipped=`（4114）；
- `verify-place`（9447）；
- `unknown ZIG_CO_ZVERIFY_MUTATE value:`（7759）。

另外两处是**格式本身**进了文档：

- 文档第 184 行写 `func {} is_zfn=...`，正好把 §3.1 的枚举打印法当成契约；
- 文档第 188–203 行写的是带空格的 `frame bytes:` / `body slot placement:` 等。若本轮决定
  改成 kebab-case，文档和四个工具必须同批改。

### 3.10 打印与 panic 报文

- 本文件没有 `std.debug.print`、`std.io.getStdOut` 或手写 stderr。
- 唯一的“打印指令”是 `auditPrintedOperands` 用 `AirPrint.writeInst` 渲染到 `Allocating`
  writer，再把文本里的 `%N` 与走查结果对账。这是审计仪器，不是调试输出。
- `abortCompilation` 统一加 `z_lowering ICE: ` 前缀，82 条报文大多是小写开头、无句号；
  `Task head ...` 一族大写是因为 `Task` 是类型专名。没有发现随手 `unreachable` 或
  `@panic` 混入。
- `abortCompilation` 的报文不是本轮重点；若以后要统一，应按“主语 + 矛盾事实”检查，而不是
  为了句号或大小写做全量改写。

---

## 4. 建议的目标 schema

### 4.1 词法

| 元素 | 规则 | 例 |
|---|---|---|
| 事件头 | 小写 kebab-case，行首，后接 `:` | `frame-bytes:`、`local-demote:`、`verify-operand:` |
| 失败记录 | 保留现有精确拼写，不改 | `failure origin=decode`、`spawn refusal: origin=frame-too-large` |
| 字段 | 小写 snake_case，`key=value`，单空格分隔 | `user_tag=store user=42` |
| 数字 | `{d}`；指令索引可保留 `%{d}` 的 AIR 记法 | `inst=%42`、`air_len=17` |
| 布尔 | `{}`，即 `true`/`false`；不要用 `0/1` 冒充编号 | `is_member=true` |
| 字符串 | tag 名用 `@tagName`（snake_case）；origin/context 用 kebab-case；值内不许有空格 | `tag=z_spawn`、`context=ret-deliver` |
| 自由文本 | 只允许作为最后一个字段的值，且字段名说明它是文本 | `reason=<plan audit phrase>` |
| 行尾 | 不加说明句、不加括号状态；状态写成字段 | `already_failing=true` |

### 4.2 事件名映射（建议）

> 落地时按用户裁定：`operand audit` 与 `unknown ZIG_CO_ZVERIFY_MUTATE value` 两行不执行——相关代码
> 与门整体删除，而不是改名；其余映射已落地。

| 现行 | 建议 | 说明 |
|---|---|---|
| `frame bytes:` | `frame-bytes:` | 普查工具同步 |
| `frame padding:` | `frame-padding:` | 普查工具同步 |
| `body slot placement:` | `body-slot-placement:` | 普查工具同步 |
| `spill placement:` | `spill-placement:` | 普查工具同步 |
| `call result delivery:` | `call-result-delivery:` | delivery 门同步 |
| `value container placement:` | `value-container-placement:` | delivery 门同步 |
| `yield value placement:` | `yield-value-placement:` | delivery 门同步 |
| `local demote:` | `local-demote:` | 普查/carrier 门同步 |
| `local demote also:` | `local-demote-also:` | 字段改 `also_reason=` |
| `local no segment:` | `local-no-segment:` | 字段改 `is_member=` |
| `local stack residency:` | `local-stack-residency:` | 无工具解析 |
| `carried:` | `carried:` | 已是单词，保留 |
| `operand audit:` | `operand-audit:` | 操作数审计门同步 |
| `operand walk missed a reference:` | `operand-walk-miss:` | 字段补 `user_tag=`、`target_inst=`、`payload_offset=` |
| `plan audit fail:` | `plan-audit-fail:` | 原因作为最后一个 `reason=` |
| `drive skipped=` | `drive-skip:` | `skipped={d}` |
| `note=store-of-alloc` | `store-of-alloc:` | `inst={d}` |
| `func ...` | `z-census:` | 计数 key 改 `z_yield=` 等 |
| `survey:` | `survey:` | 保留；`in_loop_body=` |
| `plan func=` | `plan:` | `func={d}` |
| `emit func=` | `emit:` | `func={d}` |
| `z_inst residue:` | `residue:` | `already_failing={}` |
| `zassert zfn rollback` | `zassert:` | `detail=rollback func={d}` |
| `verify-operand` | `verify-operand:` | 字段改名见 §3.5 |
| `verify-store` | `verify-store:` | 字段改名见 §3.5 |
| `verify-place` | `verify-place:` | 保留字段 |
| `walk-abstain` | `walk-abstain:` | |
| `rewrite-abstain` | `rewrite-abstain:` | |
| `spill-rewrite` | `spill-rewrite:` | |
| `fail origin=` | `abi-size-fail:` | 见 §3.2 |
| `unknown ZIG_CO_ZVERIFY_MUTATE value:` | 改成 `abortCompilation` | 见 §3.8 |

`failure origin=` 与 `spawn refusal: origin=` 是唯一两个不按 kebab-case 冒号格式的例外；
它们由失败门、teeth 和活文档共同钉住，收益不足以抵消改动。

### 4.3 字段词表（建议的最小集）

| key | 含义 | 备注 |
|---|---|---|
| `func` | 函数编号 | 总是 `{d}` + `@intFromEnum` |
| `body_id` | body 编号 | 替代裸 `body` |
| `inst` | 指令索引 | 替代 `air`、`idx`、`alloc`（当它是索引时） |
| `user` | 使用某定义的指令索引 | 与 `inst` 区分：有向边的使用者 |
| `user_tag` | 使用者的 tag 名 | 替代 `verify-operand` 的 `user=` 和裸 `tag=` |
| `target_inst` | 被引用的指令索引 | 替代 `target` |
| `candidate_inst` | 候选指令索引 | 替代 `ref` |
| `anchor` | 载体分析的锚点指令 | 保留 |
| `context` | 分析/改写分类 | 用 enum token，不再自由字符串 |
| `reason` | 降级/失败原因 | 用 tag 名或 kebab token |
| `origin` | 失败原点 | 只给失败记录和 `abi-size-fail` |
| `tag` | 指令/类型 tag | 只有在上下文已说明是谁的 tag 时使用；否则写 `*_tag` |
| `arity`/`count`/`len` | 计数/长度 | 沿用 conventions §8.3 |

---

## 5. 建议的落地顺序

按“先钉契约，再改工具接口，最后收字符串参数”的顺序，避免一次改动同时动源码、工具和文档而无法
逐项判读。

### 5.1 第一批：格式缺陷与缺口（不改外部事件名）

- `func` 五行统一 `{d}` + `@intFromEnum`。
- `fail origin=` → `abi-size-fail: origin= err=`，并把 origin 收成 enum。
- `note=store-of-alloc` → `store-of-alloc:`。
- `zassert` 家族统一个事件头；`verify-*`、`walk-abstain`、`rewrite-abstain`、`spill-rewrite`
  补冒号。
- `verify-operand`/`verify-store`/`local no segment`/`local demote also`/`driveFailure` 的字段
  按 §3.5 改名。
- `in_loopbody` → `in_loop_body`；z 普查计数 key 改成 tag 名。
- `drive skipped`、`z_inst residue` 去掉行尾说明，改成字段。
- 同步 `docs/failure-handling.md`：补登 `abi-size-fail`、`drive-skip`、`verify-place`、
  未知注入值；把 `func {}` 改成 `func={d}`。
- 验证：`./zig ast-check src/z_lowering.zig`、`./work/build.sh`、
  `./work/run-unit.sh z_lowering`；因为只动日志文本，跑一组 `run-tests` keyword 即可，
  但 `run-reject` 仍要跑（失败原点文本进入 reject 注解的唯一路径是 helper，未改格式则应保持绿）。

### 5.2 第二批：census/审计事件改成 kebab-case

- 源码改 §4.2 中带“工具同步”的行。
- 同批改四个 Python 工具的正则与文档：
  `census-frame-bytes.py`、`census-corpus-footprint.py`、`check-delivery-ladder.py`、
  `check-carrier-reach.py`、`check-operand-audit.py`。
- 删除 `census-frame-bytes.py` / `census-corpus-footprint.py` 里 `(?:body_slots|locals)` 的旧组名
  兼容（当前源码只写 `body_slots`，兼容分支已经没有消费者，只会掩盖下一次改名）。
- 更新 `docs/failure-handling.md` 的普查行、`docs/perf-baseline.md` 的引用、
  `work/tools/README.md` 的解析形状。
- 验证：`./work/gates.sh --only failure-origins,delivery-ladder,carrier-reach,operand-audit`
  （若门名不同，用 `--list` 查），再跑一次带 `ZIG_CO_ZFLAGS="--debug-log z_lowering"` 的
  keyword 子集并执行两个 census 工具，确认读数非零且与帧表对齐。

### 5.3 第三批：字符串参数收成 enum

- `emitChild` 去掉 `origin` 参数，从 `BodyKind` 推导。
- `logAllocStore`、`redirectUses`、`placeReads`、`abiSizeOrFail` 的 context/origin 改成
  enum + `token()`；`controlFlowFailure` 接受 `[]const u8` 的 token。
- 重名 origin 按 §3.7 处理：`callee-not-a-fn` 改成能读出区别的名字；`drive-status-missing` /
  `ies-unresolved` 决定“带阶段前缀”还是“文档写明可跨阶段复用”，二者选一。
- 验证：`./work/run-unit.sh z_lowering`、`./work/run-tests.sh` 全量、`./work/run-reject.sh`
  全量、`./work/gates.sh`。这一批动的是 origin 字符串，跨构建对照日志前要重新生成。

### 5.4 第四批：环境开关收口（可与第三批并行）

- 把两个变量名、解析和错误处理集中到一个 `debug_switches` 小结构；源码里只留一处
  `std.posix.getenv`（或改成便携 API）。
- `auditRequested` 按文档解析布尔值，或把文档改成“非空即开”，二者选一。
- 未知 `ZIG_CO_ZVERIFY_MUTATE` 改成 `abortCompilation`，并让错误报文列出合法值。
- 若决定支持 Windows 宿主，改用 `std.process` 的便携 API；否则在 `docs/build-guide.md`
  写明“本 fork 的 Debug 编译器按 POSIX 宿主编译”。

### 5.5 第五批（可选）：独立的 trace scope

当前 `--debug-log z_lowering` 只给阶段/census/拒绝行；如果要看“每条 z 指令展开成了什么”，
建议新增 `z_lowering_trace` scope，而不是再加一个环境变量。这样：

- 默认零输出；
- `--debug-log z_lowering_trace` 单独开启高体积追踪；
- 失败记录和 census 仍留在 `z_lowering`，不会被 trace 淹没。

这一步不是本轮必须项，只有在“静默 miscompile 需要逐指令追踪”时才做。

---

## 6. 验证与接口影响

- 日志 key 是**硬接口**：旧运行目录仍可读，但新工具不再解析旧 key；改 census 事件名后必须
  重跑矩阵再生成读数（`docs/open-issues.md` 已记录这条口径）。
- 失败原点门只认 `failure origin=` 和 `spawn refusal: origin=` 的精确拼写；本轮建议不改这两个。
- `check-operand-audit.py` 的正则直接匹配 `operand audit:` 的句子；改成 `operand-audit:` 时
  要同步 `AUDIT_RUN`、`Z_RENDER`、`MISS`、`PAST_AIR`、`AIR_CHANGED`、`SUMMARY` 以及
  `line.split("audit: ", 1)`。
- `census-frame-bytes.py` 和 `census-corpus-footprint.py` 解析 `frame bytes:`；改成
  `frame-bytes:` 时两个文件都要改，不能只改一个。
- `check-carrier-reach.py` 的 `kind=`、`reason=` 值保持不变（`z_inst`/`container`/`spill`、
  `loop_carried` 等），只改事件头。
- 收口前按 `docs/conventions.md` §2 跑：`git diff` 自审、`./zig ast-check`、`./work/build.sh`、
  `./work/run-unit.sh`、`./work/run-tests.sh`、`./work/run-reject.sh`、`./work/gates.sh`；
  报数时写明模式与是否全量。

---

## 7. 待定决策

1. **外部事件名是否改成 kebab-case？** 建议改，理由是 grep 以单个 token 为锚；代价是四个工具、
   两个 census 工具、`docs/failure-handling.md` 与 `docs/perf-baseline.md` 同批改。
2. **是否新增 `check-log-schema.py`？** 建议新增：它只读源码，检查“每个 `log.*` 行有事件头、
   事件名在允许集、字段名匹配 snake_case、失败记录只由助手写”。没有它，下一次编辑还会长出
   `note=` 和 `t=`。
3. **`ZIG_CO_AUDIT_AIR_OPERANDS=0` 是否关闭审计？** 建议按文档语义关闭；门仍然用 `=1`。
4. **未知 `ZIG_CO_ZVERIFY_MUTATE` 是否 abort？** 建议 abort；这是门专用开关，静默不注入比
   编译失败更危险。
5. **是否支持 Windows 宿主 Debug 构建？** 若支持，两个 `std.posix.getenv` 必须改便携 API；
   若不支持，文档写明，避免下一个人按跨平台代码“修复”。
