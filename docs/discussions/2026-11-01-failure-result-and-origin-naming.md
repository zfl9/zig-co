# 失败结果与拒绝原点：命名收敛复审

> **记录日期 2026-11-01**。性质：设计讨论（`docs/discussions/` 记录，只作参考，不作判据）。
> 基线：`c16e380a`（`refactor(z-lowering): carry step and spawn outcomes in result types`）。
> 本文只记录方案，没有修改源码、测试、工具或构建配置。
>
> **状态（2026-11-01）**：命名方案已逐项确认，准备进入实施；源码仍未修改。
>
> **后续更正（2026-11-01）**：日志拼写已从 `failure origin=` / `spawn refusal: origin=` 统一为
> `failure: origin=...` / `spawn-refusal: origin=...`；本文的日志示例是历史方案，现行契约见
> `docs/failure-handling.md`。
>
> 范围：`src/z_lowering.zig` 的失败结果类型、`Failure` shape 分类、失败累加器、拒绝原点
> 日志，以及由它们派生的 gate、测试注释和活跃文档。`docs/archive/**`、`docs/sessions/**`、
> 历史 `docs/discussions/**` 与 `research/**` 是冻结记录，不在改名范围。

---

## 0. 结论摘要

当前失败模型的方向是对的：`Failure` 已经分出 `shape`/`internal`，first cause sticky，
结果类型开始取代 null 重载。但还有三组名字没有收敛：

1. **结果类型仍是两套**：`StepResult(T)` 的 `.declined` 没有 payload，失败原因走
   `*Decline` 侧信道；`SpawnResult(T)` 的 `.skip` 自带 payload。两者是同一个“值或失败”，
   应合并成一个 `FailureOr(T)`。
2. **失败累加器和拒绝原点仍用过程词**：`Decline` 不是失败分类，`step` 既像 pipeline 阶段
   又像日志标签。建议用 `FirstFailure` 表示 first-cause 累加器，用 `origin` 表示失败发生的
   命名位置。
3. **`SpawnSkip` 的 `Skip` 太中性**：它实际上是“本次 spawn 展开被拒绝”的 payload，不是
   一个无关紧要的跳过。建议改名为 `SpawnRefusal`，字段 `origin`/`cause` 不变。

目标词汇表：

```text
Failure        唯一失败分类：shape / internal
FailureOr(T)   值或失败：ok / failure
FirstFailure   只记录 first cause 的累加器
SpawnRefusal   spawn 展开被拒绝的 payload
origin         失败发生的命名位置，不是 pipeline step
```

删除：

```text
StepResult
SpawnResult
SkipSummary / ExpansionResult
Decline
decline step=
SpawnSkip
```

---

## 1. 当前代码的形状

### 1.1 结果类型

```zig
StepResult(T) = union(enum) { ok: T, declined: void };
SpawnResult(T) = union(enum) { ok: T, skip: SpawnSkip };
```

两者都是“有值或拒绝”，差别只在失败分支是否携带 payload：

- `StepResult` 的 `.declined` 是空的，原因由调用方通过 `*Decline` 记录；
- `SpawnResult` 的 `.skip` 直接携带 `SpawnSkip`。

这不是两个语义，而是历史通道不同造成的两套表示。既然已经决定用返回值报告失败，
就应让两个分支都携带 `Failure`，并删除 `SpawnResult`。

### 1.2 `SpawnSkip`

```zig
const SpawnSkip = struct {
    step: []const u8,
    cause: Cause = .unclassified,

    const Cause = union(enum) {
        unclassified,
        frame_too_large: FrameTooLarge,
    };
};
```

它挂在 `Failure.Shape.spawn` 下，描述“某个 `@spawn` z 指令没有被展开”。

`Skip` 的问题：

- 它听起来像“有意跳过”，但实际是形状无法支持，属于失败；
- `SpawnSkip` 和 `SpawnResult.skip` 一起出现时，读起来像两个层面的 skip；
- 用户已经指出“完全看不出它是什么”。名字应该直接说明“spawn 展开被拒绝”。

### 1.3 两个 drive helper

```zig
declineAtDriveStep(decline, origin, ...)  // 单个 resume/cancel 步骤的具体失败
declineAtDriveSkip(decline, skipped)      // 循环末尾的跳过数量/兜底记录
```

它们不是并列的两种失败：

- `declineAtDriveStep` 是 **per-site failure**，携带具体 origin 和现场字段；
- `declineAtDriveSkip` 是 **loop-level fallback**，只在某个 skip 没有自己记录原因时补一个
  `drive-skip`。由于 `Decline.record` first cause sticky，正常情况下它不会覆盖具体原因。

名字把“具体失败”和“循环兜底”做成两个看似对称的 `drive*`，容易误导。新模型下
每个 per-site expansion 必须返回 `Failure`，兜底不再需要；数量只进 debug log。

---

## 2. 目标结果模型

### 2.1 `FailureOr(T)`

```zig
fn FailureOr(comptime T: type) type {
    return union(enum) {
        ok: T,
        failure: Failure,
    };
}
```

约定：

- `.ok`：步骤产出值；
- `.failure`：步骤拒绝，携带完整 `Failure`（shape 或 internal）；
- `error`：仍然只表示 `OutOfMemory`/`AnalysisFail` 等基础设施问题；
- `?T`：只表示真正的 absence，永远不表示“已经拒绝”。

`FailureOr` 用于所有 step/decoder/expansion：

```zig
fn decodeCallSite(...) Zcu.SemaError!FailureOr(CallSite);
fn splitBodyParams(...) Zcu.SemaError!FailureOr(BodyParams);
fn buildPlanTables(...) Zcu.SemaError!FailureOr(PlanTables);
fn countReads(...) Zcu.SemaError!FailureOr(u32);
fn emitDriveSequence(...) Zcu.SemaError!FailureOr(Sequence);
fn SpawnSite.decode(...) Zcu.SemaError!FailureOr(SpawnSite);
fn resolveChildFrameType(...) Zcu.SemaError!FailureOr(Type);
fn expandSpawnOne(...) Zcu.SemaError!FailureOr(void);
fn expandDrive(...) Zcu.SemaError!FailureOr(void);
fn expandSpawn(...) Zcu.SemaError!FailureOr(void);
```

`expandDrive`/`expandSpawn` 不需要 `SkipSummary`/`ExpansionResult`。`.ok` 表示全部展开成功，
`.failure` 携带 first failure；跳过数量只写 debug log。除非将来有调用方真的消费这个数量，
否则不要为它造第二个结果类型。

### 2.2 `FirstFailure`

```zig
const FirstFailure = struct {
    cause: ?Failure = null,

    fn record(self: *FirstFailure, failure: Failure) void {
        if (self.cause == null) self.cause = failure;
    }
};
```

它只做一件事：把多个独立步骤的失败聚合成 first cause。`Decline` 这个名字把“动作/态度”
当成了类型；`FirstFailure` 直接说明语义。

`FirstFailure.record` 只应出现在 body/plan 边界，不应再作为 decoder/expansion 的输出参数。

### 2.3 `Failure.Shape` 的命名

去掉 `unsupported_` 前缀，variant 名描述对象/事实，不重复父级分类：

```zig
const Shape = union(enum) {
    nesting_limit,
    instruction: Air.Inst.Tag,
    control_flow: []const u8,
    drive: []const u8,
    spawn: SpawnRefusal,
};
```

`Shape` 已经说明“这是一个不被支持的形状”，和 `.drive`/`.spawn`/`.nesting_limit` 保持一致。
`reportShapeFailure` 里的用户文案仍然可以写 “unsupported instruction …” 或
“a control-flow shape this pass does not support yet”，内部 variant 名不承担用户措辞。

不建议反向把 `.drive`/`.spawn` 改成 `.unsupported_drive`/`.unsupported_spawn`：
`unsupported_spawn` 会让人误以为 spawn 本身不支持，实际只是某个 spawn 形状被拒绝。

### 2.4 `SpawnRefusal`

```zig
const SpawnRefusal = struct {
    origin: []const u8,
    cause: Cause = .unclassified,

    const Cause = union(enum) {
        unclassified,
        frame_too_large: FrameTooLarge,
    };

    const FrameTooLarge = struct {
        allocation_size: u64,
        frame_size: u64,
        max_size: u64,
    };
};
```

命名理由：

- `Refusal` 表达“本次展开被 pass 拒绝”，不是运行时失败；
- `Failure.Shape.spawn: SpawnRefusal` 读作“spawn 的拒绝原因”，主语明确；
- `origin` 是稳定的 debug key，`cause` 是唯一允许进入用户诊断的结构化事实；
- `SpawnSkip` 仍可作为历史文档里的旧名，但活跃代码不再使用。构造器
`spawnSkip`/`spawnSkipCause` 同步改成 `spawnRefusal`/`spawnRefusalCause`，日志函数改成
`logSpawnRefusal`；`expandSpawn` 的 `first_skip` 改成 `first_refusal`。

候选对比：

| 名称 | 评价 |
|---|---|
| `SpawnRefusal` | **推荐**。精确表达 pass 拒绝展开某个 spawn |
| `SpawnFailure` | 可读，但和 `Failure.Shape.spawn` 叠加后略显重复 |
| `SpawnUnsupported` | 暗示“spawn 本身不支持”，不准确 |
| `SpawnSkip` | 太中性，像有意跳过，不是失败 |
| `SpawnExpansionFailure` | 精确但过长，且 `Failure` 已在外层 |

---

## 3. `driveFailure` 与 `driveSkipFailure`：不是两个类别

建议删除 `driveSkipFailure`，只保留 per-site 的 `driveFailure`。

理由：

1. `driveFailure(origin, ...)` 描述一个 resume/cancel 展开步骤的拒绝；
2. `driveSkipFailure` 只是循环结束后的兜底，不应该和 per-site failure 并列；
3. `FailureOr` 契约要求每个 `expandResumeOne`/`expandCancelOne` 在 `.failure` 中给出
   `Failure.Shape.drive`，所以不存在“skip 但没有原因”的正常路径；
4. 循环末尾只需要一条 debug 日志：

```zig
if (skipped.count() != 0) {
    log.debug("drive skipped={d} z_inst(s) keep the baseline", .{skipped.count()});
}
```

这条日志不需要 `record`，因为 `FailureOr` 已经携带 first failure。

如果出于防御保留 fallback，必须命名为 `driveSkipSummary`，并明确它是“没有 per-site
origin 时的兜底”，不能叫成与 `driveFailure` 对称的第二个 failure。

---

## 4. `step` → `origin`：范围与例外

### 4.1 结论

与拒绝相关的 `step` 应改为 `origin`：

- `SpawnSkip.step` → `SpawnRefusal.origin`；
- `decline step=` → `failure origin=`；
- `declineAt*` 的参数 `step` → `origin`；
- `Failure.Shape.drive`/`.control_flow` 的 payload 文档写成 origin；
- `Failure.debugDetail` 的局部变量改为 `origin`；
- 测试注释、gate、活跃文档同步。

`origin` 明确回答“失败从哪里来”，不会与 pipeline step、call site、spawn site 混淆。

### 4.2 但不能全局替换 `step`

`rg` 显示 `src/z_lowering.zig` 有大量 `step`，并不只在 debug log：

- 拒绝原点：`decline step=`、`SpawnSkip.step`、helper 参数、注释；
- 非拒绝日志：`abiSizeOrFail(step)` 的 `fail step=`、`logAllocStore(step)` 的
  `store-of-alloc step=`、`redirectUses(step)` 的 `rewrite-abstain step=`；
- 普通 prose：`two steps`、`each step`、`the step owns…`；
- 其他模块：`src/Value.zig` 的 pointer derivation step、`translate_c.zig`、build/SPIR-V
  的 step，与失败模型无关。

所以只改“拒绝原点”这一族。非拒绝日志建议：

- `abiSizeOrFail` 的失败点如果确实是失败来源，改成 `fail origin=`；
- `logAllocStore`/`redirectUses` 是操作上下文，改成 `context=`，或者保留；不要把它们
  伪装成 rejection helper；
- 普通 prose 里的 `step` 如果表示执行阶段，可以改成 `stage`/`operation`，但这是独立
  prose 清理，不是失败模型的一部分。

---

## 5. `decline` 的全面清扫

### 5.1 判断

`decline` 不是标准的编译器失败分类术语。它描述“拒绝的动作”，而不是“失败的原因”：

- 优化器 prose 里可以说 “decline to vectorize”，但那是选择不做某个优化；
- 这里的 `Decline` 同时装 `shape` 和 `internal`，而 `internal` 是编译器 bug，不是
  “用户代码暂不支持”；
- 所以不要用 `Unsupported` 作为总称。`Failure` 才是唯一分类。

### 5.2 映射

| 旧 | 新 |
|---|---|
| `Decline` | `FirstFailure` |
| `Decline.cause` | `FirstFailure.cause` |
| `Decline.record` | `FirstFailure.record` |
| `decline` 变量 | `first_failure` |
| `declineAtWalkStep` | `walkFailure(origin)` |
| `declineAtWalkStepWithFields` | `walkFailureWithFields(origin, ...)` |
| `declineAtWalkStepWithTag` | `walkFailureWithTag(origin, tag)` |
| `declineAtDriveStep` | `driveFailure(origin, ...)` |
| `declineAtDriveSkip` | 删除；只保留 `drive skipped` 日志 |
| `declineSelfCheck` | `selfCheckFailure(...)` |
| `declineOperandWalk` | `operandFailure(...)` |
| `reportDeclineAtSource` | `reportFailureAtSource` |
| `driveStatusTyOrDecline` | `driveStatusTy`（返回 `FailureOr(Type)`） |
| `decline step=` | `failure origin=` |
| `SpawnSkip` | `SpawnRefusal` |
| `SpawnSkip.step` | `SpawnRefusal.origin` |
| `SpawnSkip.Cause` | `SpawnRefusal.Cause` |
| `spawnSkip` | `spawnRefusal` |
| `spawnSkipCause` | `spawnRefusalCause` |
| `spawnSkipLog` | `logSpawnRefusal` |
| `first_skip`（局部量） | `first_refusal` |
| `decline without a cause` | `failure without a cause` |
| `survey declined without a cause` | `survey failed without a cause` |
| `body walk declined without naming a step` | `body walk failed without naming a failure origin` |
| `check-decline-helpers.py` / `decline-helpers` | `check-failure-origins.py` / `failure-origins` |

helper 的命名用结果导向的 `*Failure`，而不是继续用 `decline*`：

```zig
fn walkFailure(origin: []const u8) Failure;
fn walkFailureWithFields(origin: []const u8, ...) Failure;
fn walkFailureWithTag(origin: []const u8, tag: Air.Inst.Tag) Failure;
fn driveFailure(origin: []const u8, ...) Failure;
fn selfCheckFailure(...) Failure;
fn operandFailure(...) Failure;
```

这些 helper 在发现点写 `log.debug("failure origin=...")`，返回 `Failure`；body 边界再
`FirstFailure.record(failure)`。日志现场仍在发现点，返回值只携带语义原因。

### 5.3 不要改的边界

- `Failure`：保留，它是唯一失败分类。
- `Failure.Internal`：保留；internal 不是 unsupported。
- `SpawnSkip` 之外的历史文档旧名：冻结记录不改。
- 用户公开 z 语法、ABI、`zcall`/`z_call` 分层：与本轮无关。
- 上游已有 `step`（如 `Value.zig`、`translate_c.zig`、SPIR-V）：不改。
- 普通 prose 的 “step”：只有在与拒绝原点混淆时才改；不要机械替换。

---

## 6. 日志、gate、测试与文档

### 6.1 日志 key

```text
decline step=decode
→ failure origin=decode

spawn skip: frame-too-large
→ spawn refusal: origin=frame-too-large
```

`drive skipped={d}` 保留为循环统计，不写成 failure。

### 6.2 gate

`check-decline-helpers.py` 的职责从“`decline step=` 日志必须由同时 `record` 的 helper 写”
改为“`failure origin=` 日志必须由返回 `Failure` 的 helper 写，`FirstFailure.record` 只在
body 边界出现”。

建议：

- 文件：`work/tools/gates/check-failure-origins.py`；
- 门名：`failure-origins`；
- `work/gates.sh`、`work/tools/README.md`、`sweep-gate-teeth.sh` 同步；
- teeth 注入从 `decline.record(...)` 改为一个 helper 返回 `Failure`、但缺少 boundary record
  的场景，或注入一个 origin 日志不在允许 helper 内的场景。

### 6.3 测试与文档

- `tests/drain-*.zig`、`tests/drain-task-query.zig` 中 `decline step=...` 的注释更新。
- `tests-reject/README.md` 的 “decline guard” 改成 “failure guard”。
- `docs/failure-handling.md`、`docs/conventions.md`、`docs/glossary.md`、
  `docs/open-issues.md` 的活描述更新。
- `docs/discussions/**`、`docs/archive/**`、`docs/sessions/**` 不改写。
- 用户文案不必逐字保留；最终以正确的 `// error:`/`// note:` 为准，测试同步新文案，
  不为了兼容旧词保留双通道。

---

## 7. 已确认的落地顺序

1. **类型与 payload**
   - `StepResult` → `FailureOr`，`.declined` → `.failure: Failure`；
   - 删除 `SpawnResult`，spawn decode/resolve/expand 全改 `FailureOr`；
   - `Failure.Shape` 去掉 `unsupported_` 前缀；
   - `SpawnSkip` → `SpawnRefusal`，`.step` → `.origin`。
2. **去掉侧信道**
   - step/expansion 函数删除 `*Decline` 参数；
   - 每个拒绝点返回 `Failure`；
   - `expandDrive`/`expandSpawn` 返回 `FailureOr(void)`；
   - `FirstFailure.record` 只在 body 边界。
3. **命名清扫**
   - `Decline` → `FirstFailure`；
   - `declineAt*` → `*Failure`；
   - `decline step=` → `failure origin=`；
   - `driveSkipFailure` 删除；
   - gate/测试/文档同步。
4. **验证**
   - `./zig fmt`；
   - build、unit、tests、reject、shape、gates、annotation；
   - 更新 `docs/open-issues.md` §5 的最终 source stamp 与读数；
   - 提交后工作树干净。

中间可分成可编译提交，但最终树里不保留旧名别名。

---

## 8. 已确认决策与实施注意

命名决策已经确认，没有剩余命名分歧：

1. `FailureOr(T)` 采用 `.ok` / `.failure: Failure`，删除 `StepResult`、`SpawnResult`、
   `SkipSummary`、`ExpansionResult`。
2. `FirstFailure` 采用；它是 `?Failure` 的 first-cause 累加器，不再叫 `Decline`。
3. `SpawnRefusal` 采用；`SpawnSkip` 删除，`.step` 全部改为 `.origin`，构造器改为
   `spawnRefusal` / `spawnRefusalCause`。
4. `driveSkipFailure` 删除；`expandDrive` 只保留 per-site `driveFailure(origin, ...)`，
   循环末尾的跳过数量只写 `drive skipped={d}` 日志。
5. `Failure.Shape` 去掉 `unsupported_` 前缀：`instruction`、`control_flow`、`drive`、
   `spawn`、`nesting_limit`；用户文案仍可写 “unsupported …”。
6. `origin` 作为拒绝原点：`failure origin=`、`SpawnRefusal.origin`、helper 参数与
   `Failure.debugDetail` 的局部量统一。
7. 非拒绝日志：`logAllocStore` / `redirectUses` 的 `step` 改为 `context`；
   `abiSizeOrFail` 的 `fail step=` 改为 `fail origin=`。
8. 活跃代码、测试注释、gate、活文档同步清扫；冻结文档不改写。

实施时仍要注意，但这些不是命名分歧：

- `check-decline-helpers.py` 要重写为 `check-failure-origins.py`，新契约是
  “`failure origin=` 日志由返回 `Failure` 的 helper 写，`FirstFailure.record` 只在 body 边界”。
- `sweep-gate-teeth.sh` 的注入要按新契约重写，不能只改字符串。
- 用户文案允许变化；只要最终 `error:` / `note:` 正确、可理解，测试同步新文案，不为了
  兼容旧词保留双通道。
- 中间可以有可编译提交，但最终树里不保留旧名别名。

---

## 9. 证据索引

- `src/z_lowering.zig`：`Failure`、`StepResult`、`SpawnResult`、`SpawnSkip`、
  `Decline`、`declineAt*`、`step` 日志与 helper。
- `work/tools/gates/check-decline-helpers.py`：当前 decline log 与 record 同源的 gate。
- `work/tools/gates/sweep-gate-teeth.sh`：`decline.record(...)` 注入。
- `tests/drain-*.zig`、`tests/drain-task-query.zig`：`decline step=...` 注释。
- `docs/failure-handling.md`：返回约定、拒绝步骤日志与 decline 记录。
- `docs/conventions.md` §8.4：`StepResult`/`SpawnResult` 与 `decline*` 词表。
- `docs/glossary.md`：`Failure / Decline`、`StepResult / SpawnResult` 词条。
- `docs/open-issues.md`：诊断措辞分族、`StepResult`/`SpawnResult` 台账行。

---

## 10. 总判断

这一轮不是继续加抽象，而是把失败结果和失败原点的词汇收成一套：

```text
Failure        分类
FailureOr(T)   返回通道
FirstFailure   聚合器
SpawnRefusal   spawn 拒绝 payload
origin         拒绝原点
```

`SpawnSkip`、`StepResult`、`SpawnResult`、`SkipSummary`、`Decline`、`decline step=` 都应在
最终树里消失。这样与 panic 原语那轮的收敛方向一致：一个分类、一个返回原语、一个累加器，
不再为同一语义保留第二套名字。
