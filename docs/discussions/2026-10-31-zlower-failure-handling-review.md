# `z_lowering` 失败处理复审：四类结果、文档漂移与收敛方案

> **记录日期 2026-10-31**。性质：只读审查与设计提案；本文只新增此档，不改源码、测试、构建配置或规范。
> 讨论档按 `docs/README.md` 的层级只作参考，不作判据；可执行项若要转正，只改
> `docs/open-issues.md`，语义/契约仍以 `docs/z-spec.md` 为准。
>
> **基线**：仓 HEAD `67cc09cb`（`refactor(naming): finish the naming review alignment`），工作树干净。
> `src/z_lowering.zig` 的 sha256 为
> `72453e93f4ecd61dbb1565afb8de7e6eeb1224b8db10f310b069c6752b756b40`，`wc -l` 为 **11561**。
> `docs/failure-handling.md` 的 sha256 为
> `de381213378049dff6af6dacb6efaf44eaac007384da3d7da98e129c435959f3`，236 行。
> 行号只对上述快照有效；动手前用函数名/符号名重新定位。
>
> 本文以最新代码为准。`docs/failure-handling.md` 的计数和部分机制描述已落后于代码；凡是两者冲突，
> 以本文记录的代码事实为审查依据，并在落地时同步修正文档。
>
> **落地更新（2026-11-01）**：assert/panic 第一批已落地。`ice` 与 `gateFail` 合并为
> `abortCompilation`，`assertAlways` 改名为 `alwaysAssert`，`debugAssert` 是 `std.debug.assert`
> 的别名；`gateFail` 不再存在。同日第二批已把 `DeclineReason` 收敛为 `Failure`
> （`shape`/`internal`）＋ `Decline.cause`，并把自检统一到 `internal.check`。同日第三批已引入
> `StepResult(T)` 与 `SpawnResult(T)`：五个 decoder 不再用 null 兼表 decline，三套 spawn 联合
> 收敛为同一泛型结果，`spawnSkip`/`spawnSkipCause` 只负责构造 skip。下文 §1.2/§3 的旧分类保留为
> 审查快照，活代码与活文档以 `docs/failure-handling.md` 和 `docs/conventions.md` 为准。

---

## 0. 结论摘要

`z_lowering` 的失败处理骨架是成立的：first cause sticky、形状与内部错误分族、zfn 整体快照回滚、
`assert*` 永远 panic、`check*` 允许 decline、拒绝日志与用户原因同源。问题不在“检查太多”，而在
**三类不同层次的信息被塞进了同一个枚举**：

1. **结果类别**：用户可修的形状问题，还是编译器自己的 bug；
2. **发生阶段**：survey / drive / spawn / body walk / emit / verify；
3. **调试标签**：`decline step=...`、`spawn skip: ...`。

用户真正能感知的失败结果只有 **4 类**：

| 结果 | 谁能修 | 恢复方式 | 当前机制 |
|---|---|---|---|
| 形状拒绝 | 用户改程序 | append 前直接返回；append 后回滚 | `return false` / `decline*` |
| 编译器自检失败 | 编译器 | 回滚，仍给出诊断 | `check*` + `self_check` / `survey_audit` |
| 内部不变量破坏 | 编译器 | 无恢复，panic | `ice` / `gateFail` / `assert*` |
| 基础设施错误 | 编译器 | 向上传播 | `Zcu.SemaError` |

`null` 查找未命中不是失败；`AnalysisFail` 是“已经有诊断了，不要重复报”的短路，也不同于 OOM。

代码里看起来模式很多，是因为 `DeclineReason` 有 **8 个顶层变体**、**7 个 decline 助手**、
**3 个 panic 原语**、**3 套 spawn 结果联合**，还把约 **55 个 `decline step` 标签**和
**33 个 `spawn skip` 标签**混在“失败模式”的叙述里。这些标签是观测点，不是结果类别。

建议的目标模型：**两层 `Failure`（shape / internal）+ 阶段/标签作为数据**；用户文案基本不变，
调试标签全部保留。先修文档与 `catch unreachable`，再单独一批做失败分类收敛。

---

## 1. 按最新代码清点

### 1.1 计数口径

下面的数字来自 `rg`/脚本对 `src/z_lowering.zig` 的调用点统计，**不是 AST 级精确计数**；
`return false` 尤其包含大量普通谓词回答，不应直接当成失败数。

| 机制 | 数量 | 真实含义 |
|---|---:|---|
| `return false` | 181 | 包含普通谓词、append 前拒绝、append 后 emit/check 拒绝；只有约 40 个位于接收 `*DeclineReason` 的函数里 |
| `return null` | 61 | 大部分是查找未命中；少数 decoder 在记录 decline 后返回 null |
| `declineAt*` / `declineSelfCheck` / `declineOperandWalk` | 72 个调用点 | 记录拒降理由；日志与 decline 同源 |
| `DeclineReason` 顶层变体 | 8（含 `.none`） | 5 个形状类 + 2 个内部类 + 1 个哨兵 |
| `ice` | 约 52 个直接调用点 | 内部矛盾 panic |
| `gateFail` | 29 个直接站点 + 24 个 `assertAlways` 包装 | 门后不可能分支或必真断言 panic |
| `assertAlways` | 24 个调用点 | `gateFail` 的布尔断言包装 |
| `return error.AnalysisFail` | 1 个直接站点 | 已有诊断；抑制二次报告 |
| `catch unreachable` | 1 | `writeSwitchBody` 的 `divCeil`，与“本 pass 禁用 unreachable”冲突 |
| debug step 标签 | 约 55 个 + 33 个 spawn skip | 观测点，不是用户可见模式 |

`return false` 的 181 个站点里，典型非失败例子包括：

- `valueContainerStaysOnStack` 返回 false 表示“这个值不留在栈上”，调用方走 frame slot；
- `brNamesContainer` 返回 false 表示“这个 `br` 不指向该容器”；
- `isRegisterValue` / `contains` / `emitsNothing` 等纯谓词。

同一语法同时承担“谓词回答”“形状拒绝”“自检拒绝”三种语义，是“分不清”的第一个来源。
`docs/failure-handling.md` 把 `return false` 直接列成“拒绝通道 171 处”，在概念上就是错的。

### 1.2 `DeclineReason` 的实际分层

当前定义在 `src/z_lowering.zig` 的 `DeclineReason`（约 103 行）：

```text
none                 ← 哨兵；报告时用于 residual
survey_reason        ┐
operand_walk         │
spawn_skip           ├─ 形状类：用户能改
drive_step           │
body_walk            ┘
self_check           ┐
survey_audit         ┘─ 内部类：编译器 bug
```

五个形状变体：

| 变体 | 用户文案 | 备注 |
|---|---|---|
| `survey_reason` | 嵌套超过上限 / survey 未完成 | 当前只剩 `nest_depth` 一个真实成员 |
| `operand_walk` | unsupported instruction（或 wasm/GPU 目标说明） | 操作数走查拒绝 |
| `spawn_skip` | task head + child frame 超过 u32 / spawn shape 未识别 | 带结构化 `SpawnSkip.Cause` |
| `drive_step` | `@resume`/`@cancel` could not be expanded | step 只进 debug log |
| `body_walk` | unsupported instruction / control-flow shape 不支持 | step 只进 debug log，tag 进报文 |

两个内部变体，以及 `.none` 哨兵：

| 变体 | 用户文案 | 备注 |
|---|---|---|
| `self_check.emitted_body` | `internal compiler error` + `emit-verify-*` note | `checkEmittedBody` / `checkSlotAlign` |
| `self_check.lowered` / `.plan` / `.unnamed` | 同上，note 说明具体检查 | `checkLowered` / `checkPlan` / 兜底 |
| `survey_audit` | `internal compiler error` + `survey-*` note | survey 自己的六张表检查 |
| `.none` | 残留 z 指令未展开 / 无 decline 原因 | 哨兵，不是独立的结果类别 |

`.none` 同时承担两个角色：

- `declineFirstCause` 的“还没有原因”哨兵；
- 最终报告里“普通函数残留 z 指令、没有 decline 原因”的输入。

这种双重身份让报告函数必须为 `.none` 单独写一个 internal 分支，也让“没有原因”和“有内部原因”
在类型上不可区分。建议改成可选原因（见 §3.3）。

### 1.3 `assert*` 与 `check*` 当前是清楚的

最新代码里：

- `assert*` 全部 panic：
  - `assertAlways`（布尔断言 → `gateFail` → `ice`）
  - `assertLoweredAir`（AIR 自描述 tripwire）
  - `assertBodyShape`、`assertFrameSignature`、`assertFrameParamsSeeded`、
    `assertParamSlotSequence`、`assertSpawnHeadSeeded`、`assertHookIsLastTouch`
- `check*` 全部非 panic：
  - `checkLowered`（返回 false，调用方回滚并报 `self_check.lowered`）
  - `checkEmitOrder`（返回 false，`checkLowered` 汇总）
  - `checkPlan`（返回 reason 字符串，`buildPlan` 转成 `self_check.plan`）
  - `checkEmittedBody` / `checkSlotAlign`（返回 false，`declineSelfCheck` 记录）

`ice`、`gateFail`、`assertAlways` 是**同一个 panic 通道的三种调用形状**：

- `ice`：内部矛盾，直接带事实 panic；
- `gateFail`：门已经保证不可能，常用于 `orelse`/`else =>`/有值位置；
- `assertAlways`：布尔断言包装，避免 `std.debug.assert` 在 release 下被优化掉。

这三个名字不应合并成一个，否则会丢失“门保证”和“内部矛盾”的归因，但文档应明确它们不是三种
失败模式，而是同一种不可恢复结果的三种写法。

### 1.4 基础设施错误

`Zcu.SemaError = error{ OutOfMemory, AnalysisFail }`：

- `OutOfMemory`：真正的分配失败，向上传播；
- `AnalysisFail`：诊断已经记录，调用方不应再补一条；`lowerFnBody` 在
  `failed_analysis`/`transitive_failed_analysis` 非空时返回它，并用 debug 行记录残留。

因此 `docs/failure-handling.md` 的“`error` 是 OOM/append/intern 失败”并不完整。`AnalysisFail`
是**已报告短路**，不是基础设施故障，也不是形状拒绝。

### 1.5 前端与 pass 的边界

`tests-reject/` 的 81 条主要属于 Sema 前端拒绝，不是 `z_lowering` 的失败模式。pass 只处理
Sema 已经放行的 AIR 形状。实际用户可见的 pass 形状拒绝很少，大多数复杂分支是内部自检和调试
步骤。把 81 条 reject 算进 pass 的失败分类，会让模式数量看起来比实际大得多。

---

## 2. 文档与代码的漂移

这一节是落地时必须先修的部分。`docs/failure-handling.md` 和 `docs/conventions.md` 的部分说法
已经与最新代码相反。

### 2.1 计数过期

`docs/failure-handling.md` 顶部表格写于 2026-10-20：

- `return false` 171；
- `assertAlways` 18；
- `gateFail` 18；
- `ice` 14；
- `unreachable` 0。

当前按同一 grep 口径已明显变化：`return false` 181、`assertAlways` 24、`gateFail` 29 个直接
站点 + 24 个 `assertAlways` 包装、`ice` 约 52、实际存在 1 个 `catch unreachable`。更关键的是，
`return false` 的口径本身混入了谓词，数量不能代表模式数。

建议：删除这些易腐计数，改成稳定的“结果类别”表；如果保留测量，必须写明日期、命令和“不是契约”。

### 2.2 不存在的 assert 三件套

`docs/failure-handling.md` 写：

- `assertLowered` / `assertChildren` / `assertEmitOrder` 组成“自检套件”；
- 三个函数共 8 个调用点；
- 它们是“故意不 panic”的回滚套件。

最新代码里这三个函数**都不存在**。当前非 panic 自检是 `checkLowered` / `checkEmitOrder` /
`checkPlan` / `checkEmittedBody` / `checkSlotAlign`；当前 `assert*` 全部 panic。

这不是“改名”问题，而是文档把旧实现当成了现行契约。必须改写，否则读者会去找不存在的函数，
或者误以为 `assertLoweredAir` 也是非 panic 的。

### 2.3 `?T` 返回约定不成立

`docs/failure-handling.md` 的“返回约定”写：

> `?T`：可选查找；null = 没有，永远不表示出错。

但当前 `decodeCallSite` 有 12 个 `return null`，其中至少：

- `call-ensure` 失败后记录 decline 再返回 null；
- `ies-unresolved` 后记录 decline 再返回 null；
- child frame lookup 缺失后返回 null。

`splitBodyParams`、`buildPlanTables`、`countReads`、`emitDriveSequence` 也有“null = 已记录
decline”的用法。因此这条约定目前不成立。

建议二选一：

1. 用显式 `StepResult(T)` 取代这些 overloaded null（推荐，见 §3.4）；
2. 或者在文档里逐个列出例外，并明确“只有这些 decoder 的 null 可能是失败”。

### 2.4 `AnalysisFail` 没有单独说明

文档把 `error` 统一说成 OOM/append/intern。实际 `AnalysisFail` 是“诊断已记录，停止分析”的
控制流，不应被当作故障，也不应再加一条用户诊断。应单独列出：

- `OutOfMemory`：基础设施失败；
- `AnalysisFail`：已报告短路；
- `false`：拒绝；
- `null`：absence（重构后）。

### 2.5 `docs/conventions.md` §8.4 与代码冲突

现文写：

> 同一失败语义只有一个通道：形状不支持走返回值 + decline，编译器自检不成立走 panic。

最新代码里，编译器自检（`checkLowered` / `checkEmittedBody`）**不 panic**，而是回滚并给出
`internal compiler error` 诊断。panic 只留给内部不变量和门后不可能分支。

建议改为：

> 形状不支持走返回值 + decline；编译器自检走 `check*` + decline + rollback；只有内部不变量/
> 门后不可能分支才 panic。

这条规则同时约束命名：`assert*` panic、`check*` decline，不要混用。

### 2.6 `catch unreachable` 的实际违例

`src/z_lowering.zig` 约 4877 行：

```zig
const hint_bag_count = std.math.divCeil(usize, unwrapped.cases_len + 1, 10) catch unreachable;
```

分母是常量 10，实际不会失败；但 `docs/failure-handling.md` 明确写“本 pass 禁用 `unreachable`：
release 构建里是未定义行为”。这是一处纪律破口。

建议改成无错误通道的算术：

```zig
const hint_bag_count = (unwrapped.cases_len + 10) / 10;
```

或保留 `divCeil` 并 `catch |err| ice("...", .{err})`。前者更简单，也避免把不会发生的错误通道
写进代码。

---

## 3. 建议的目标模型

### 3.1 四类结果与 2×2 判据

按“谁能修”和“能否恢复”两个轴：

| | 用户能修 | 编译器 bug |
|---|---|---|
| 可恢复 | 形状拒绝（decline） | 自检失败（check + rollback） |
| 不可恢复 | 不应存在（用户形状绝不 panic） | 内部不变量（ice/gateFail/assert*） |

基础设施错误在这个矩阵之外，向上传播。`null` 查找不是失败。

决策树：

1. 普通谓词回答？→ `false`/`null`，不是失败。
2. 用户形状不支持？→ shape failure；append 前直接返回，append 后回滚 + decline。
3. 编译器自检不成立？→ internal check；回滚 + `internal compiler error` 诊断。
4. 内部不变量已破？→ panic（`ice`/`gateFail`/`assert*`）。
5. OOM / `AnalysisFail`？→ 传播；`AnalysisFail` 不再加诊断。

### 3.2 `Failure` / `Decline` 类型

建议把 `DeclineReason` 收敛成两层：

```zig
const Failure = union(enum) {
    shape: Shape,
    internal: Internal,
};

const Shape = union(enum) {
    nesting_limit,
    unsupported_instruction: Air.Inst.Tag,
    unsupported_control_flow: []const u8, // debug step
    drive: []const u8,                    // debug step
    spawn: SpawnSkip,
};

const Internal = union(enum) {
    check: struct {
        token: []const u8,  // survey-*, emit-verify-*, assert-lowered, plan, ...
        detail: ?[]const u8 = null,
    },
    residue: ?Air.Inst.Tag,
};
```

`Decline` 只负责 first cause：

```zig
const Decline = struct {
    cause: ?Failure = null,

    fn record(self: *Decline, failure: Failure) void {
        if (self.cause == null) self.cause = failure; // first cause sticky
    }
};
```

`reportDeclineAtSource` 接收 `?Failure`：

- `shape`：按 `Shape` 的五个分支生成用户文案；
- `internal`：统一 `beginSelfCheck`，token/detail 进 note；
- `null` 且有 residual tag：`internal.residue(tag)` 的内部诊断；
- `null` 且没有 residual tag：`gateFail("decline without a cause")`，因为“报告失败却没有原因”
  本身就是 bug。

这样 `.none` 不再同时扮演“未设置”和“残留”的两个角色。

### 3.3 现有变体映射

| 当前 | 新模型 |
|---|---|
| `survey_reason.nest_depth` | `shape.nesting_limit` |
| `survey_reason.none` | `internal.check` 的未归类检查，或 `gateFail`；不要留在形状类 |
| `operand_walk(tag)` | `shape.unsupported_instruction(tag)` |
| `spawn_skip` | `shape.spawn(SpawnSkip)` |
| `drive_step(step)` | `shape.drive(step)` |
| `body_walk` 有 tag | `shape.unsupported_instruction(tag)` |
| `body_walk` 无 tag | `shape.unsupported_control_flow(step)` |
| `self_check.*` | `internal.check(token, detail)` |
| `survey_audit(token)` | `internal.check(token)` |
| `.none` + residual | `internal.residue(tag)` |

用户可见文案基本可以原样保留：

- control-flow nesting 超过上限；
- unsupported instruction；
- control-flow shape 不支持；
- spawn frame too large / spawn shape 未识别；
- `@resume`/`@cancel` could not be expanded；
- `internal compiler error` + check note；
- z instruction was not expanded。

**减少的是类别，不是诊断信息。**

### 3.4 `StepResult(T)`：让 null 不再兼任 decline

建议引入：

```zig
fn StepResult(comptime T: type) type {
    return union(enum) {
        ok: T,
        declined: void,
    };
}
```

用于当前“null 可能是 absence，也可能是已记录 decline”的函数：

- `decodeCallSite` → `StepResult(CallSite)`；
- `splitBodyParams` → `StepResult(BodyParams)`；
- `buildPlanTables` → `StepResult(PlanTables)`；
- `countReads` → `StepResult(u32)`；
- `emitDriveSequence` → `StepResult(DriveSequence)`。

规则：

- `?T`：真正的“没有这个对象”，**永远不记录 decline**；
- `StepResult(T)`：要么有值，要么已经记录了 decline；
- `!bool`：false 是拒绝，error 是基础设施；
- 纯谓词的 `bool`：false 只是“不”，不是失败。

`decodeCallSite` 是最典型的例子：它现在有 12 个 `return null`，调用方又在 null 上补一个
`declineAtWalkStep("decode")`，导致“具体原因”和“泛化原因”混在一起。改成显式结果后，
每个失败路径要么记录具体 step，要么返回 `declined`，不再靠 null 猜。

### 3.5 `SpawnResult(T)`：合并三套同构联合

当前：

```text
SpawnAdmission = site | skip
ChildFrameLookup = frame_ty | skip
SpawnOutcome = done | skip
```

它们只是同一件事的三个实例。建议：

```zig
fn SpawnResult(comptime T: type) type {
    return union(enum) {
        ok: T,
        skip: SpawnSkip,
    };
}
```

得到：

- `SpawnResult(SpawnSite)`
- `SpawnResult(Type)`
- `SpawnResult(void)`

同时把 `spawnSkip` / `spawnSkipSite` / `spawnSkipSiteCause` / `spawnSkipType` 四个构造器
收敛成一个泛型 `spawnSkip(T, reason, cause)`。这不改变任何用户文案，只删掉三套同构类型和
四个近似构造器。

### 3.6 普通函数与 zfn 的回滚不对称

这是“分不清”的另一个来源，但不建议强行统一：

| body 类型 | 失败时 |
|---|---|
| 普通函数 | 没有 snapshot；失败的 drive/spawn 保留 z 指令，最终按 residual z instruction 报 |
| zfn | 整个 body 有 snapshot；drive/spawn/lower/verify 任一失败都回滚，再按 decline 报 |

这是有意的成本取舍：

- 普通函数的展开是原位改写，失败站点留在 AIR 里就是最准确的证据；
- zfn 的 frame/plan 是一体的，必须整体回滚，否则会留下半套 frame/plan。

因此 `expandDrive` / `expandSpawn` 虽然接收 `*DeclineReason`，普通函数的终端报告并不读它；
普通函数的失败记录是 AIR 里的残留 z 指令。`DeclineReason` 主要是 **zfn 的失败记录**。

建议在文档里加这张表，并明确这条边界。若以后要消掉侧信道，可以让 expansion 返回
`SkipSummary`，由调用方决定记录 decline 还是留给 residual；这不属于第一批重构。

---

## 4. 落地顺序

### 4.1 第一步：文档纠偏与 `catch unreachable`

风险最低，先做：

1. 更新 `docs/failure-handling.md`：
   - 删除失真的 171/18/14 计数，改成稳定通道表 + 带日期的测量命令；
   - 删除不存在的 `assertLowered` / `assertChildren` / `assertEmitOrder`；
   - 明确 `assert*` = panic，`check*` = decline；
   - 修正 `?T` 返回约定，列出 decoder 例外或准备 `StepResult`；
   - 单独写清 `AnalysisFail` 的“已报告短路”语义；
   - 增加普通函数/zfn 回滚表。
2. 修正 `docs/conventions.md` §8.4 的“自检走 panic”表述。
3. 把 `catch unreachable` 改为无错误通道的算术或 `ice`。

这一步不改行为，只让文档与代码一致。

### 4.2 第二步：引入 `Failure` / `Decline`

- 保留 `SpawnSkip` 作为 shape payload；
- 合并 `self_check` + `survey_audit` 为 `internal.check`；
- 合并 `operand_walk` / `body_walk` 的 tag 分支为 `shape.unsupported_instruction`；
- `body_walk` 无 tag → `shape.unsupported_control_flow`；
- `drive_step` → `shape.drive`；
- `.none` → `?Failure` + `internal.residue`；
- 所有用户文案保持不变，更新 `reportDeclineAtSource` 和 decline 助手；
- 同批更新 `work/tools/gates/check-decline-helpers.py` 和
  `work/tools/gates/check-zverifier-teeth.sh` 的期望形状；
- 用单元测试枚举 `Failure` 的分类，防止新变体误挂到 shape/internal 另一侧。

这一步完成后，`DeclineReason` 顶层从 8 个变体降到 2 个类；阶段成为 payload，不再是并列的
“失败模式”。

### 4.3 第三步：清理返回约定

- `StepResult(T)` 替换 `decodeCallSite` / `buildPlanTables` / `splitBodyParams` / `countReads` /
  `emitDriveSequence` 的 overloaded null；
- `SpawnResult(T)` 替换三套 spawn union；
- 可选：让 `checkPlan` 返回 `?Internal` 而不是 `?[]const u8`，统一内部 token。

### 4.4 第四步（可选）：expansion 返回 skip 摘要

如果还想进一步减少 `DeclineReason` 的侧信道，可以让 `expandDrive` / `expandSpawn` 返回
`?SkipSummary`，由 `lowerFnBody` 根据 body 类型决定：

- zfn：记录为 shape failure；
- plain：不记录，保留 residual。

这不是必须的，除非希望把“普通函数失败”和“zfn decline”也彻底统一。

---

## 5. 不建议做的“简化”

- **不要把形状失败合并成一句 “unsupported shape”**。用户需要知道是嵌套、指令、spawn frame
  还是 drive；减少类别不等于减少信息。
- **不要删掉 55 个 debug step 标签**。它们是排查用的观测点，只是不该出现在 `DeclineReason`
  的顶层分类里。
- **不要合并 `ice` 和 `gateFail` 的语义标签**。它们最终都 panic，但 `gateFail` 表示门已保证
  不可能，`ice` 表示内部矛盾；保留区别有助于定位。可以统一实现，不要统一诊断文字。
- **不要把 `assert*` 换成 `std.debug.assert`**。这正是 `assertAlways` 存在的原因：release
  构建里 debug assert 会被优化掉，然后静默错编。
- **不要为了“统一”给普通函数也加 snapshot**。普通函数保留 residual 是有意的证据链；统一会
  增加每次降级的复制成本。
- **不要直接用 error union 替换所有 `bool`**。纯谓词的 `false` 是正常答案；只有“可能记录
  decline 且可能没有值”的函数才需要 `StepResult`。

---

## 6. 待确认问题

以下是实施时需要再核对、但不应阻塞文档纠偏的点：

1. `survey_reason.none` 的可达性：`walkBody` 只在 `nest_depth` 降级，`declineAudit` 另走
   `survey_audit`；若 `.none` 实际不可达，报告分支应改成 `gateFail`，而不是继续保留一个
   形状类的空原因。
2. `StepResult(T)` 是否覆盖所有 decoder，还是只覆盖 `decodeCallSite`、`buildPlanTables`、
   `splitBodyParams`、`countReads`、`emitDriveSequence`。先小范围，避免一次改太多返回类型。
3. `SpawnResult(T)` 的泛型是否值得引入，取决于工具/测试是否直接依赖
   `SpawnAdmission`/`ChildFrameLookup`；当前看是内部类型，风险低。
4. `checkPlan` 的字符串 reason 是否要改成内部 token 枚举。字符串进 note 已经可读，改枚举会
   增加维护量，可以留到需要统一内部 token 时再做。
5. `DeclineReason` 这个名字是否改成 `Failure`/`LoweringFailure`。建议改，因为 `self_check` 和
   `survey_audit` 并不是“decline reason”；若不想动公开/历史引用，可保留类型名，只调整变体。

---

## 7. 验证与门

任何一批落地都必须保持现有诊断文案和 `tests-reject/` 的 `// error:` / `// note:` 对账不变；
若故意改文案，先按 AGENTS 的“测试是 specification”规则与用户确认。

建议验证：

- `./work/build.sh`
- `./work/run-unit.sh`
- `./work/run-tests.sh`
- `./work/run-reject.sh`
- `./work/run-shape.sh`
- `./work/gates.sh`
- 注解门读数（`check-reject-annotations.sh`）
- `work/tools/rename-identifiers.py --verify-sweep`（如改名）
- `work/tools/gates/check-decline-helpers.py --file src/z_lowering.zig`
- `git diff --check`

若改 decline 助手集合或 `emit-verify-*` token，必须同批更新
`check-decline-helpers.py` / `check-zverifier-teeth.sh`；若改 `decline step=` 名称，先确认
census 工具和 gate 正则没有依赖。

---

## 8. 附：审查证据索引

| 证据 | 位置 |
|---|---|
| `DeclineReason` 定义与注释 | `src/z_lowering.zig` 约 103 行 |
| decline 助手族 | 约 176–248 行 |
| `ice` / `gateFail` / `assertAlways` | 约 794–820 行 |
| `lowerFnBody` 与残余检查 | 约 1694 行起 |
| `reportDeclineAtSource` / `beginSelfCheck` | 约 1913–2040 行 |
| `Survey.Reason` / `Survey.Audit` | 约 3683–3770 行 |
| `checkLowered` | 约 3317 行 |
| `checkEmittedBody` | 约 9355 行 |
| `checkSlotAlign` | 约 9539 行 |
| `SpawnAdmission` / `ChildFrameLookup` / `SpawnOutcome` | 约 5149–5172 行 |
| `spawnSkip*` 构造器 | 约 5200–5245 行 |
| `decodeCallSite` 的 null 路径 | 约 2273–2350 行 |
| `emitDriveSequence` 的 `!?` | 约 4174 行 |
| `splitBodyParams` 的 `!?` | 约 11074 行 |
| `catch unreachable` | 约 4877 行 |
| `AnalysisFail` 抑制二次报告 | 约 1847–1890 行 |
| `docs/failure-handling.md` 计数与旧 assert 套件 | 文件顶部表格、“进程内失败”节、“返回约定”节 |
| `docs/conventions.md` §8.4 冲突句 | “同一失败语义只有一个通道……” |

---

## 9. 总判断

当前失败处理的核心架构是成立的：

- first cause sticky；
- 形状与内部错误分族；
- zfn 整体快照回滚；
- `assert*` 永远 panic，`check*` 允许 decline；
- decline 日志与用户原因同源；
- 禁止 `unreachable` 的意图正确（但有一处实际违例）。

真正需要重新设计的是**分类层**：把“阶段”和“调试标签”从 `DeclineReason` 顶层拿出来，收敛成
`shape` / `internal` 两类，把 `.none` 改成可选原因，把 `decodeCallSite` 这类 null/decline 混用
改成显式 `StepResult`。这样代码里的失败路径会从“七八种看起来并列的模式”变成“两个类别 + 一组
可检索的阶段标签”，既保留诊断能力，也能让后来的人一眼分清。

这轮只记录审查与方案，不改代码。建议先落地文档纠偏与 `catch unreachable`，确认无行为变化后，
再单独做 `Failure` 模型那一批。
