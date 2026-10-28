# 让 `spawn skip` 的拒绝报文说人话

> **记录日期 2026-10-28**。性质：设计提案（`docs/discussions/` 记录，只作参考，不作判据）。
> 除新增本文件外，本文没有修改任何源码、测试或构建配置。
>
> **基线**：仓 HEAD `dc2617cc`（`z_lower` 命名收束后的树）。本文按**符号名**描述，不依赖具体
> 行号；若落地前 HEAD 再前进，按符号重新定位即可。
>
> **适用范围**：`work/zig-src/src/z_lower.zig` 的 `@spawn` 拒绝诊断。语义、ABI、拒绝条件都不改，
> 只改“拒绝时告诉用户什么”。

---

## 1. 问题

现有拒绝用例的输出是：

```text
$ ./zig run tests-reject/rej-spawn-skip-ctx-none.zig
tests-reject/rej-spawn-skip-ctx-none.zig:25:1: error: z pass could not lower z_call: spawn_shape
z_fn driver() u32 {
^~~~~~~~~~~~~~~~~
```

这条报文对用户几乎没有信息量，原因不是措辞不够漂亮，而是三个独立事实都被丢掉了：

1. **主语错了**。用户写的是 `@spawn`；`z_call` 是 `Sema.zirZSpawn` 为它生成的伴生伪指令，属于
   内部实现。报文把内部伴生伪指令当成了用户写的构造。
2. **原因名是内部枚举标签**。`spawn_shape` 是 `DeclineReason` 的 union variant 名，不是原因。
   `reportDeclineAtSource` 的 `else` 分支直接 `@tagName(decline)`，连 payload 里的
   `"spawn-skip"` 都没用上。
3. **真正原因只在 debug log 里**。这个用例的实际原因是 `frame-too-large`：task head 的
   `alloc_size` 是 `u32`，head 加子帧放不进 32 位。它由 `SpawnSite.decode` 的
   `spawnSkipSite("frame-too-large")` 记录，随后 `expandSpawn` 只留下泛化的
   `.spawn_shape = "spawn-skip"`；用户默认看不到 `frame-too-large`。

复现证据（同一次构建、开启 `z_lower` 日志）：

```text
debug(z_lower): frame bytes: pc=1 params=0 locals=4294967270 spills=0 child=0 total=4294967271 align=1
debug(z_lower): spawn skip: frame-too-large
debug(z_lower): pseudo residue: func=... pseudos=2 decline=spawn_shape detail=spawn-skip (already failing)
tests-reject/rej-spawn-skip-ctx-none.zig:25:1: error: z pass could not lower z_call: spawn_shape
```

这里的 `frame bytes` 是子帧；当前 fixture 的 task head 为 32 字节，帧起始偏移
`frame_start = 32`，所以总分配是

```text
frame_start + frame_size = 32 + 4294967271 = 4294967303
u32 上限                 = 4294967295
```

只超出 8 字节。这不是崩溃，也不是新引入的语义拒绝；它是 `Task.alloc_size: u32` 的固有表示上限。
诊断应该说清这件事，而不是把 `spawn_shape` 这样的内部标签丢给用户。

---

## 2. 当前链路（按符号名）

1. `Sema.zirZSpawn` 发射一个 `z_spawn` 伪指令，以及一个包住内层 `.call` 的伴生 `z_call`。
2. `SpawnSite.decode` 在测量尺寸时执行：

   ```zig
   if (frame_start + frame_size > std.math.maxInt(u32)) {
       return spawnSkipSite("frame-too-large");
   }
   ```

   `spawnSkipSite` 只写 `spawn skip: frame-too-large` 的 debug 行，然后返回 `null`。
3. `expandSpawn` 看到 `expandSpawnOne` 返回 `false`，把该伪指令放进 `skipped`；循环结束后只标：

   ```zig
   if (skipped.count() != 0) declineMark(decline, .{ .spawn_shape = "spawn-skip" });
   ```

4. `zLowerFnBody` 在退出检查里发现残留的 `z_call`，调用
   `reportDeclineAtSource(sema, fn_src, decline, residual_tag)`；此时 `residual_tag` 是
   `z_call`，`decline` 是 `.spawn_shape`。
5. `reportDeclineAtSource` 的 `switch` 没有 `.spawn_shape` 分支，落到 `else`：

   ```zig
   else => try sema.errMsg(
       fn_src,
       "z pass could not lower {s}: {s}",
       .{ subject, @tagName(decline) },
   ),
   ```

   于是用户看到 `z_call: spawn_shape`，定位也停在 `fn_src`（`driver` 的声明），而不是
   `@spawn` 所在行。

**根因**：拒绝原因在 `SpawnSite.decode` 里已经知道，但返回类型是 `?SpawnSite`，只能表达
“收/不收”，不能表达“为什么”。`frame-too-large`、尺寸数字和具体 `@spawn` 的位置都在返回途中丢了。

---

## 3. 目标

落成后的诊断至少满足：

1. **主语是用户写的构造**：报文必须出现 `@spawn`，不能出现伴生 `z_call`。
2. **原因是人话**：对 `frame-too-large` 必须给出“task head 加子帧放不进 u32 的 `alloc_size`”这一
   机制，并给出实际总大小与上限；不能出现 `spawn_shape`、`frame-too-large` 这类内部标签。
3. **保留 debug 诊断契约**：`spawn skip: <step>` 仍然是 `--debug-log z_lower` 的稳定 grep key；
   `pseudo residue: ... detail=...` 也应继续给出具体 step，而不是退回 `spawn-skip`。
4. **不改变拒绝语义**：`frame-too-large` 仍然拒绝；不抬高上限、不截断、不把 4 GiB 帧变成运行期错误。
5. **不丢首因**：`declineMark` 的“首因粘住”语义保持；多个 spawn 被跳过时，报文对应第一个跳过的
   spawn，而不是最后一个。
6. **诊断位置尽量贴近 `@spawn`**：能做到就做到；暂时做不到时至少要在函数声明处明确说“这个 `@spawn`”，
   不能让读者以为是 `z_call` 或整个函数。

非目标：

- 不在这次修改里把 `SpawnSite.decode` 的三十多个内部形状原因全部翻译成用户文案。只给
  `frame-too-large` 一个结构化原因，其余落到明确的通用文案；后续按需增加。
- 不顺手重构 `DeclineReason` 的 `emit_shape`/`drive_shape` 全部语义。它们属于同一类问题，但应
  分开评估，见“相关但不混入本次的同类问题”节。

---

## 4. 推荐修法：把 skip 原因带出 decode

核心原则：**debug 用 step，用户看 cause**。`step` 是给日志和排障的稳定标签；`cause` 是只允许
诊断层翻译的结构化事实。两者在 `SpawnSkip` 里并列，但只有 `cause` 能进入用户报文。

### 4.1 新数据结构

在 `DeclineReason` 附近增加：

```zig
/// Why one `@spawn` pseudo-instruction stayed in the AIR.
///
/// `step` is the debug-log key used by `spawnSkipLog`; it is never rendered as the user's
/// reason. `cause` is the part the diagnostic may translate, and it carries the numbers a
/// user needs to change the program. A refusal with no user-actionable wording stays
/// `.unclassified`, so the message names the construct without leaking an internal step.
const SpawnSkip = struct {
    step: []const u8,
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

`SpawnSite.decode` 的返回类型从 `!?SpawnSite` 改为一个显式结果：

```zig
const SpawnDecode = union(enum) {
    site: SpawnSite,
    skip: SpawnSkip,
};
```

子帧查找也需要把“没找到”和“为什么没找到”一起带出来，不能继续用裸 `?Type`：

```zig
const ChildFrameLookup = union(enum) {
    frame_ty: Type,
    skip: SpawnSkip,
};
```

`expandSpawnOne` 返回：

```zig
const SpawnOutcome = union(enum) {
    done,
    skip: SpawnSkip,
};
```

这些名字是为了表达载荷，不必机械照抄；但**不要让 `decode` 继续返回裸 `?SpawnSite`**，否则
原因还是会在第一跳就丢失。

### 4.2 把 `frame-too-large` 变成结构化原因

`SpawnSite.decode` 的检查本身不改，只把返回改成带数字的 cause：

```zig
const allocation_size = frame_start + frame_size;
if (allocation_size > std.math.maxInt(u32)) {
    return spawnSkipSiteCause("frame-too-large", .{ .frame_too_large = .{
        .allocation_size = allocation_size,
        .frame_size = frame_size,
        .max_size = std.math.maxInt(u32),
    } });
}
```

辅助函数的形状建议如下（`spawnSkipLog` 仍然是唯一写 debug 行的地方）：

```zig
inline fn spawnSkipSite(reason: []const u8) SpawnDecode {
    spawnSkipLog(reason);
    return .{ .skip = .{ .step = reason } };
}

inline fn spawnSkipSiteCause(reason: []const u8, cause: SpawnSkip.Cause) SpawnDecode {
    spawnSkipLog(reason);
    return .{ .skip = .{ .step = reason, .cause = cause } };
}
```

`spawnSkipType` 改为返回 `ChildFrameLookup`；`resolveChildFrameType` 的每个成功
`return Type...` 改成 `return .{ .frame_ty = ... }`，所有 `return null` 改成返回 `.skip = ...`。
`decode` 中原来的：

```zig
const frame_ty = (try resolveChildFrameType(...)) orelse return null;
```

改为：

```zig
const frame_ty = switch (try resolveChildFrameType(...)) {
    .frame_ty => |ty| ty,
    .skip => |skip| return .{ .skip = skip },
};
```

`decode` 末尾原来的 `return site;` 改为 `return .{ .site = site };`。

### 4.3 `expandSpawn` 保留第一个 skip 的完整原因

当前 `expandSpawn` 只看 `skipped.count()`，原因在循环里丢了。改成在循环中保存第一个 skip：

```zig
fn expandSpawn(...) Zcu.SemaError!void {
    ...
    var first_skip: ?SpawnSkip = null;
    while (true) {
        ...
        const outcome = try expandSpawnOne(pt, sema, pseudo);
        switch (outcome) {
            .done => {},
            .skip => |skip| {
                if (first_skip == null) first_skip = skip;
                try skipped.put(gpa, pseudo, {});
            },
        }
    }
    if (first_skip) |skip| {
        declineMark(decline, .{ .spawn_skip = skip });
    }
}
```

这样和当前行为等价：只要有一个 skip 就 mark；`.declineMark` 仍然让更早的 `drive_shape` 等原因
粘住。区别只是 payload 从 `"spawn-skip"` 变成第一个 skip 的真实原因。

`expandSpawnOne` 开头的 decode 分支相应改成：

```zig
const decoded = try SpawnSite.decode(pt, sema, pseudo);
var site = switch (decoded) {
    .site => |site| site,
    .skip => |skip| return .{ .skip = skip },
};
```

末尾 `return true;` 改成 `return .done;`；`spawnSkip("actor-ret-type-missing")` 的返回类型也改成
`SpawnOutcome`。

### 4.4 诊断层按 cause 写人话

`DeclineReason` 的对应字段改为：

```zig
/// A `@spawn` the expansion skipped. `step` remains the debug-log key; `cause` is the
/// user-facing fact and must never be rendered as a raw tag.
spawn_skip: SpawnSkip,
```

`reportDeclineAtSource` 增加显式分支，不再依赖 `else`：

```zig
.spawn_skip => |skip| switch (skip.cause) {
    .frame_too_large => |info| try sema.errMsg(
        fn_src,
        "z pass could not lower this @spawn: the task head plus child frame needs " ++
            "{d} bytes (child frame {d}), but the task head stores the allocation size " ++
            "in a u32 (maximum {d})",
        .{ info.allocation_size, info.frame_size, info.max_size },
    ),
    .unclassified => try sema.errMsg(
        fn_src,
        "z pass could not lower this @spawn: the spawn shape was not recognized",
        .{},
    ),
},
```

对应本 fixture 的实际文案是：

```text
z pass could not lower this @spawn: the task head plus child frame needs 4294967303 bytes (child frame 4294967271), but the task head stores the allocation size in a u32 (maximum 4294967295)
```

这里主语固定为 `this @spawn`，**不读 `residual_tag`**。残留的 `z_call` 是内部证据，不是用户写的
构造。

`zLowerFnBody` 的 debug 明细也要跟着改，否则日志会退回泛化原因：

```zig
.spawn_skip => |skip| skip.step,
```

于是 `pseudo residue` 行显示 `decline=spawn_skip detail=frame-too-large`，仍然满足
`docs/failure-handling.md` 的“每条拒绝都有稳定标签”契约。

### 4.5 同一 switch 里移除 `else`

当前 `reportDeclineAtSource` 的 `else` 是 `spawn_shape` 泄漏到用户的直接原因。建议这次把
`switch` 改成穷尽分支，并给 `.drive_shape` 一个显式的人话分支（即使它的具体原因还不在这次
范围里）：

```zig
.drive_shape => |_| try sema.errMsg(
    fn_src,
    "z pass could not lower this function: a @resume or @cancel could not be expanded",
    .{},
),
```

这样以后再增加 `DeclineReason` variant 时，编译器会强制作者决定用户文案，而不是悄悄落进
`@tagName(decline)`。

`emit_shape` 是否在这次一起改成用户文案，可以另开一笔；它不是 `@spawn` 这条链路的阻塞项。
但至少不要再新增任何 `@tagName(decline)` 的用户可见出口。

---

## 5. 可选的定位增强：把错误钉到 `@spawn` 行

“推荐修法：把 skip 原因带出 decode”一节已经解决“说什么”，但错误位置仍在 `driver()` 声明处。原因是 `zLowerFnBody` 只拿到
`fn_src`，而 `Air` 的 `z_spawn` 目前没有携带源节点。若要把位置也修到位，推荐单独一笔改动：

### 5.1 在 fork 自己的 `Air.ZSpawn` 里保存源节点

在 `src/Air.zig` 的 `Air.ZSpawn` 字段表末尾增加：

```zig
/// Source node of the `@spawn` expression, relative to the function body, kept only so a
/// later lowering refusal can point at the construct the user wrote instead of the
/// declaration that contains it.
source_node: u32,
```

它加在 `init_args_len` 之后、尾随 init 实参之前。`Air.ZSpawn` 的五个 `Ref` 偏移因此不变，只有
尾随 init 实参的起点从 `payload + 6` 变成 `payload + 7`。

`Sema.zirZSpawn` 填值：

```zig
const payload = sema.addExtraAssumeCapacity(Air.ZSpawn{
    .allocator = alloc_ref,
    .call = pseudo,
    .alloc = sa_mem,
    .ctx_value = ctx_ref,
    .init_fn = info.init_fn,
    .init_args_len = @intCast(init_args.len),
    .source_node = @intCast(@intFromEnum(inst_data.src_node)),
});
```

`inst_data.src_node` 是相对函数体的节点偏移；`z_spawn` 节点在函数内部，取 `u32` 是安全的。若不想
依赖这一点，也可以存 `i32` 并同步放宽 `check-walk-lockstep.py` 的 `KNOWN_SCALAR_TYPES`，但那会多出
无意义的转换。

### 5.2 `z_lower` 读取并生成 `LazySrcLoc`

`expandSpawn` 已经有 `pseudo`，可以从 payload 里读出源节点；再把 `fn_src.base_node_inst` 作为
基准，构造一个精确位置：

```zig
fn spawnSource(fn_src: Zcu.LazySrcLoc, sema: *const Sema, pseudo: Air.Inst.Index) Zcu.LazySrcLoc {
    const payload = dataOf(sema, pseudo).ty_pl.payload;
    const source_node: u32 = sema.air_extra.items[payload + 6];
    return .{
        .base_node_inst = fn_src.base_node_inst,
        .offset = Zcu.LazySrcLoc.Offset.nodeOffset(@enumFromInt(source_node)),
    };
}
```

`SpawnSkip` 增加一个可选位置字段（或者只在 `expandSpawn` 里把位置附加到要 mark 的记录上）：

```zig
source: ?Zcu.LazySrcLoc = null,
```

`expandSpawn` 记录第一个 skip 时填：

```zig
if (first_skip == null) {
    var located = skip;
    located.source = spawnSource(fn_src, sema, pseudo);
    first_skip = located;
}
```

`reportDeclineAtSource` 在写 `sema.errMsg` 前选位置：

```zig
const diagnostic_src = switch (decline) {
    .spawn_skip => |skip| skip.source orelse fn_src,
    else => fn_src,
};
```

### 5.3 这条增强需要同步的地方

| 位置 | 改动 |
|---|---|
| `work/zig-src/src/Air.zig` | `Air.ZSpawn` 增加 `source_node`，更新结构说明 |
| `work/zig-src/src/Sema.zig` | `zirZSpawn` 填 `source_node`；说明这是诊断用的相对节点 |
| `work/zig-src/src/z_lower.zig` | 读取偏移；`ZSpawn{...}` 相关注释与尾随 init 实参起点从 `+6` 改 `+7`；`SpawnSkip` 带位置 |
| `work/zig-src/src/Air/print.zig` | 结构体字段由 `extraData` 自动读取；是否打印源节点可选 |
| `work/zig-src/src/Air/types_resolved.zig` | 结构体字段自动读取，无需手改 |
| `work/tools/check-walk-lockstep.py` | `ZSpawn` 的 trailing 行改为 `payload+7+k`，citation 从“第六字”改为“第七字” |
| `work/tools/audit-borrows.py` | 改完 `z_lower` 后按惯例跑一次；本改动不新增借用 |
| 测试 | 检查 reject transcript 的 `file:line:col` 指向 `@spawn` 行，而不只是函数声明 |

如果这笔增强被推迟，第一条修法仍然值得先落地：用户至少能看到 `@spawn` 和 `frame-too-large` 的人话原因。
**不要用“在源码里搜 `@spawn`”之类的文本猜测来伪造位置**；节点偏移是编译器已经知道的事实。

---

## 6. 测试与验收

### 6.1 更新现有拒绝钉子

`tests-reject/rej-spawn-skip-ctx-none.zig` 第一行现在是：

```zig
// error: z pass could not lower z_call: spawn_shape
```

改为实际新文案，例如：

```zig
// error: z pass could not lower this @spawn: the task head plus child frame needs 4294967303 bytes (child frame 4294967271), but the task head stores the allocation size in a u32 (maximum 4294967295)
```

同时把文件头注释从“walker 安全”扩展到当前事实：子帧 `[4294967270]u8` 加 task head/padding 后
总分配超过 `maxInt(u32)`，`SpawnSite.decode` 因此按设计跳过，拒绝原因必须点名
`frame-too-large`，而不是只留下 `spawn_shape`。

如果落地了“可选的定位增强：把错误钉到 `@spawn` 行”一节，还要在验收里人工确认错误行是 `@spawn` 所在的 `26:...`（以实际源码为准），而不是
`driver` 声明所在的 `25:1`。位置目前没有自动 annotation 门禁，建议至少在落地记录里贴一次
`./zig run` 的实际首行。

### 6.2 必须跑的命令

```bash
./zig ast-check work/zig-src/src/z_lower.zig
./work/build.sh
./work/run-unit.sh
./work/run-reject.sh rej-spawn-skip-ctx-none
./work/run-tests.sh
```

若改了 `Air.ZSpawn` / `Sema.zirZSpawn` / `z_lower` 的 payload 读取，还必须：

```bash
./work/tools/check-walk-lockstep.py
```

`run-reject.sh` 会自动带上 `check-reject-annotations.sh` 与 `check-pseudo-residue.sh`；后者的要求
不变：reject transcript 里不能出现后端 “was not lowered by the z pass” 的 backstop。

### 6.3 验收判据

- `./zig run tests-reject/rej-spawn-skip-ctx-none.zig` 返回 rc=1，干净拒绝，不崩溃。
- 首错不再是 `z_call: spawn_shape`，而是以 `this @spawn` 为 subject，并包含实际总大小与 u32 上限。
- `--debug-log z_lower` 仍能看到 `spawn skip: frame-too-large`；`pseudo residue` 的 `detail`
  是 `frame-too-large` 而不是 `spawn-skip`。
- `tests-reject` 的 annotation 对账通过（0 mismatch）。
- 若做了“定位增强”，首错位置指向 `@spawn` 行；否则位置仍在函数声明，但文案已经明确主语是 `@spawn`。
- 全套正向用例不变；没有新增拒绝，也没有改变已有拒绝集合。

---

## 7. 相关但不混入本次的同类问题

`reportDeclineAtSource` 里还有两类用户可见的内部标签：

- `.drive_shape`：和 `spawn_shape` 同构，实际原因只在 `decline step=...` 日志里；本次至少给它
  一个显式人话分支，避免继续走 `@tagName`。
- `.emit_shape`：当前会把 `body-walk-switch-case`、`emit-verify-dominance` 这类步骤名直接写进
  用户报文（`docs/discussions/2026-10-28-zlower-naming-review.md` 已指出）。这属于发射器的
  诊断面，和 `@spawn` 的 `frame-too-large` 不是同一条链路，建议单独提案：同样按“debug step /
  user wording”分层，而不是简单改名。

还有 `walkAbstainNote` 永远返回 `null` 的问题（同文档的“`walkAbstainNote` 名不副实”节）；它与本提案无关，不要借这次改动
一起改。

---

## 8. 落地清单

| 文件 | 动作 |
|---|---|
| `work/zig-src/src/z_lower.zig` | 增加 `SpawnSkip`/`SpawnDecode`/`ChildFrameLookup`/`SpawnOutcome`；`SpawnSite.decode` 与 `resolveChildFrameType` 带原因返回；`expandSpawn` 保留第一个 skip；`DeclineReason.spawn_shape` 改为 `spawn_skip: SpawnSkip`；`reportDeclineAtSource` 增加人话分支并移除 `else` 兜底；同步更新所有相关 doc comment |
| `tests-reject/rej-spawn-skip-ctx-none.zig` | 更新第一行 `// error:` 文案；更新根因说明，明确 `frame-too-large` 与 32 位 `alloc_size` |
| `work/zig-src/src/Air.zig` | 仅“定位增强”节：`Air.ZSpawn.source_node` |
| `work/zig-src/src/Sema.zig` | 仅“定位增强”节：`zirZSpawn` 填 `source_node` |
| `work/tools/check-walk-lockstep.py` | 仅“定位增强”节：更新 `ZSpawn` trailing 偏移与 citation |
| `docs/open-issues.md` | 可选：若要把本提案转成在账事项，只加一条链接与状态；本文本身不作为判据 |

建议分两笔提交：

1. **诊断文案**：只改 `z_lower` 与 reject 钉子，保持 AIR 形状不变。风险最低，先让用户看到
   `@spawn` + `frame-too-large`。
2. **定位增强**：再改 `Air.ZSpawn`/`Sema`/`z_lower`/lockstep gate，把首错钉到 `@spawn` 行。
   如果第二笔被推迟，第一笔仍然是独立完整的改进。

---

## 9. 备选方案与否决理由

| 方案 | 结论 | 理由 |
|---|---|---|
| 只把 `spawn_shape` 重命名为 `spawn_step` | 否决 | 用户会看到 `spawn_step`，仍然没有原因；改名不改变信息丢失 |
| 在 `reportDeclineAtSource` 里打印 `.spawn_shape` 的 payload `"spawn-skip"` | 否决 | `spawn-skip` 仍是泛化内部标签，不是用户能行动的 `frame-too-large` |
| 把 `SpawnSite.decode` 的每个 step 都直接写进用户报文 | 否决 | 大部分 step 是内部形状不匹配；用户无法行动，且会把实现细节固化成接口 |
| 不跳过超 4 GiB 的 spawn，改为截断/运行期报错 | 否决 | 违反 `alloc_size: u32` 的 ABI 契约，且会引入静默错码风险 |
| 继续在函数声明处报错，只改善措辞 | 可接受为第一笔 | 信息量已恢复；但若成本允许，“定位增强”节的精确位置更符合“诊断可操作” |
| 在源码文本里搜索最近的 `@spawn` 来猜位置 | 否决 | 无法处理宏式展开、嵌套、同函数多个 spawn；编译器已有节点偏移，不应猜 |
| 把多个 skip 的原因全部打印出来 | 否决 | 首因契约要求一个原因；多原因会把简单错误变成日志堆砌，debug log 里已有全部 step |

---

## 10. 一句话结论

`z_call: spawn_shape` 不是“措辞不好”，而是拒绝原因在 `SpawnSite.decode` 到
`reportDeclineAtSource` 的返回途中被压成了布尔值和枚举标签。把 `frame-too-large` 连同数字和
`@spawn` 主语一起带出来，这个错误就会从“编译器内部状态”变成用户能直接理解、能直接改程序的一条
诊断。
