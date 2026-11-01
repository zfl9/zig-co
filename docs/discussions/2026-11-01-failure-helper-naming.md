# 失败助手命名：按 Failure 分类收敛

> **记录日期 2026-11-01**。性质：设计讨论（`docs/discussions/` 记录，只作参考，不作判据）。
> 基线：失败结果与 origin 收敛之后的 helper 词表。方案已落地到 `src/z_lowering.zig` 与
> `work/tools/gates/check-failure-origins.py`，验证读数见 `docs/open-issues.md` 的“当前水线”节。
>
> 相关记录：《失败结果与拒绝原点：命名收敛复审》确定了 `FailureOr(T)`、`SpawnRefusal` 和
> `origin` 的语义；本文只处理失败助手（`failure origin=` 的写入者）的名字与日志约定。
>
> **后续更正（2026-11-01）**：本文记录的 `failure origin=` / `spawn refusal: origin=` 日志拼写已被
> 日志 schema 收口取代，现行形式是 `failure: origin=...` / `spawn-refusal: origin=...`。helper 的
> 名字、返回分类和 first-cause 约定不变；本文的日志行示例只作历史记录，现行契约见
> `docs/failure-handling.md`。

---

## 结论

失败助手按 `Failure` 的分类命名，不再按调用阶段命名。目标词表：

| helper | 返回 | 对应分类 |
|---|---|---|
| `controlFlowFailure(origin)` | `Failure` | `shape.control_flow{origin}` |
| `controlFlowFailureFmt(origin, fmt, args)` | `Failure` | `shape.control_flow{origin}`，只多日志字段 |
| `instructionFailure(origin, tag)` | `Failure` | `shape.instruction{tag}` |
| `driveFailure(origin, fmt, args)` | `Failure` | `shape.drive{origin}` |
| `checkFailure(kind, fmt, args)` | `Failure` | `internal.check.emitted_body{kind}` |
| `spawnRefusal(T, origin)` | `FailureOr(T)` | `.failure = shape.spawn{SpawnRefusal}` |
| `spawnRefusalCause(T, origin, cause)` | `FailureOr(T)` | 同上，带结构化 `cause` |
| `logSpawnRefusal(origin)` | `void` | 只写 `spawn refusal: origin=` 日志 |

操作数走查的调用点直接使用 `instructionFailure("operand-walk", tagOf(...))`；固定 origin 的 wrapper 不值得单独保留。

## 名字与语义

### `controlFlowFailure` / `controlFlowFailureFmt`

`controlFlowFailure` 只记录 origin：

```zig
log.debug("failure origin={s}", .{origin});
return .{ .shape = .{ .control_flow = origin } };
```

`controlFlowFailureFmt` 记录 origin 和附加日志字段，返回值仍是 `shape.control_flow`：

```zig
log.debug("failure origin=" ++ origin ++ " " ++ fmt, args);
return .{ .shape = .{ .control_flow = origin } };
```

`Fmt` 对应函数多出来的 `fmt, args`，与 `getOrPutStringFmt`、`debugNameFmt` 的用法一致。
`controlFlowFailureFmt` 的字段只进日志，不进入 `Failure`，因此不用 `WithFields` 这种会被读成
“Failure 自带字段”的名字。

`control_flow` 是 `Failure.Shape` 的 variant 名，不表示每个 origin 都是控制流构造；没有
instruction tag 可点名的普通 shape 失败都归在这里。

### `instructionFailure`

```zig
log.debug("failure origin=" ++ origin ++ " tag={s}", .{@tagName(tag)});
return .{ .shape = .{ .instruction = tag } };
```

`tag` 不只进日志，还进入 `Failure.Shape.instruction`，让用户报文能点名指令。`walkFailure`
不能同时表示 `control_flow` 和 `instruction`，所以 tag 版本独立为 `instructionFailure`，不再
叫 `walkFailureWithTag`。

### `checkFailure`

`checkFailure` 对应 `Failure.Internal.Check`，从 `selfCheckFailure` 改名；`self` 不在类型里，
放在 doc comment 中说明这是 emitted-body 自检失败：

```zig
/// Record an emitted-body self-check failure.
```

它仍然要求日志与 `Failure` 构造同源：

```zig
log.debug("failure origin=" ++ kind.token() ++ " " ++ fmt, args);
return .{ .internal = .{ .check = .{ .emitted_body = kind } } };
```

### `spawnRefusal` 保持不动

`spawnRefusal` / `spawnRefusalCause` 返回 `FailureOr(T)`，payload 类型是 `SpawnRefusal`，
日志行是专用的 `spawn refusal: origin=`。它不叫 `spawnFailure`：

- `spawnFailure` 会暗示返回 `Failure`，实际返回的是 `FailureOr(T)`；
- `Failure.Shape.spawn` 已经叫 spawn，再加 `Failure` 是重复命名；
- `Refusal` 表达“这次展开被 pass 拒绝”，比泛化的 failure 更接近事件本身；
- gate 也把它当独立家族，不混入普通 `failure origin=` 的 helper 清单。

`logSpawnRefusal` 只写日志，是这条家族里唯一不构造 `Failure` 的 helper；这是它的文档化职责，
不是遗漏返回值。

## 日志与累加器约定

- helper 自己写 `failure origin=` 前缀和字段分隔符；调用点不传前导空格：
  ```zig
  controlFlowFailureFmt("body-members", "body={d}", .{body_id})
  controlFlowFailureFmt("arg-count", "count={d}", .{arg_count})
  ```
- `instructionFailure` 的 tag 字段固定由 helper 写，调用点只传 origin 和 tag。
- `driveFailure`、`checkFailure` 同样由 helper 拼接字段分隔符。
- 日志字段与 `Failure` 构造必须在同一个 helper 里；不允许 caller 先 `log.debug`，再调用一个
  只构造 `Failure` 的 helper。
- first cause 用局部 `?Failure`，不恢复 `FirstFailure` 类型，也不使用无条件再赋值的 `orelse`：
  ```zig
  var first_failure: ?Failure = null;
  ...
  if (first_failure == null) first_failure = failure;
  ```
  这段写法在 `lowerFnBody` 的 body 边界和 `expandDrive` / `expandSpawn` 的循环里统一使用。

## 改名的理由

`walkFailure` 家族的问题是命名轴选错了：`walk` 是调用阶段，`Failure.Shape` 才是返回类型。
同一个 `walkFailure` 前缀下同时出现 `control_flow` 和 `instruction`，读者会误以为它们属于同
一个失败分类。`walkFailureWithFields` 又只把字段写进日志，名字却像在描述 `Failure` 的
payload；`selfCheckFailure` 则多了一个类型里不存在的 `self`。

改成按 `Failure` 分类命名后：

- helper 名和 `Failure` variant 基本一一对应；
- `Fmt` 明确表示只是格式化日志，不改变分类；
- `instructionFailure` 的 tag 进入 payload 的事实写在名字里；
- `checkFailure` 与 `internal.check` 对齐；
- `spawnRefusal` 继续用事件名，因为它的返回契约和 payload 都与普通 `Failure` helper 不同。

## 被否决的名字

- `walkFailureWithFields` / `WithFields`：容易被读成 `Failure` 携带字段，实际字段只进日志。
- `walkFailureWithTag`：和 `walkFailure` 并列时隐藏了“返回不同的 shape”这个事实。
- `controlFlowFailureWithLogFields`：语义准确但过长；只有两个调用点，`Fmt` 足够且更简洁。
- `controlFlowFailureEx`：`Ex` 没有稳定含义，属于需要查文档的晦涩缩写。
- `operandFailure` / `operandWalkFailure`：固定 origin `operand-walk` 的 wrapper 价值不足；调用点直接使用 `instructionFailure("operand-walk", tagOf(...))`。
- `spawnFailure`：会与 `FailureOr(T)` 的返回契约和 `Failure.Shape.spawn` 重复命名，见上。

## 落地影响

- `src/z_lowering.zig`：改名 helper、更新调用点；操作数走查直接调用 `instructionFailure("operand-walk", tagOf(...))`；
  `first_failure` 统一为 `if (first_failure == null)`。不改变 `Failure` 分类、用户文案、公开 z
  语法或 `std.ztask` ABI。
- `work/tools/gates/check-failure-origins.py`：`FAILURE_HELPERS` 改为
  `controlFlowFailure`、`controlFlowFailureFmt`、`instructionFailure`、`driveFailure`、
  `checkFailure`；spawn 家族和 `spawn refusal:` 日志保持不变；first-cause 的 pinned 形式改为
  `if (first_failure == null)`。
- `docs/failure-handling.md`、`docs/conventions.md`、`docs/glossary.md`、
  `docs/open-issues.md`：同步 helper 表和词汇表。
- `work/gates.sh`、`work/tools/README.md`：同步 gate 名称与职责描述。
- 测试注释里的 `failure origin=` 文本不变；没有新增用户可见措辞。

实施时按仓库约定跑 `./zig fmt`、build、unit、tests、reject、shape、gates 和注释检查，更新
`docs/open-issues.md` 的 source stamp，再提交。
