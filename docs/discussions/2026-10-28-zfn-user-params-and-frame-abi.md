# z_fn 的用户参数：签名里没有、值走 frame.params、undef 不占槽

> **落档（2026-10-28）**：源码走读结论。读的是本仓 fork 的 AstGen / z_lower / codegen 实现；
> **未改源码，本文不含实测读数**（IR 核对命令见 §8，结论不依赖读数）。本文只作参考，不作判据。
>
> **基线**：源码 HEAD `00fcfbd0`。文中一律引用符号名而非行号：调用点会随重构移动。

## 1. 结论

1. **机器 ABI 恒 3 个指针参数**：`*anyopaque`（task）、`*anyopaque`（frame）、`?*anyopaque`
   （result）。用户参数一个都不进签名，也不存在“给它留了寄存器/栈位置再填掉”的影子槽。

> **2026-10-29 补记（result 归属）**：上面的“非 void 结果经 result 指针交付”只对**有位**结果
> 成立。当前源码只在 `result_ty == .void_type` 时传 typed null；零位非 void 结果在
> `@spawn`/drive 路径仍取 `state.done` 地址，`z_call` 路径还可能回退到父函数的 `result_ptr`，
> callee 也仍会建立 `ResultPointer` 并 store。正确规则是：每个 `z_call` 使用本层 caller 的
> 投递位置（本层 result location、容器 slot、store 目标、stack/frame slot），零位且有 OPV 的
> 结果传 null，callee 不 store，读者取 OPV；零位且无值的类型走 unreachable/拒绝。详见
> `docs/discussions/2026-10-28-zst-comptime-edge-review.md` §10 与 `docs/open-issues.md` 的
> “z_fn 零位值存储路径触发 LLVM zero-bit lower”。
2. **skip 是编译期换路，不是运行时开关**：LLVM 侧没有“先传进去再删掉”的阶段，也没有任何
   标志位或参数计数。
3. **用户参数的值走内存**：站点把每个实参 `store` 进子帧/新任务的 `frame.params[i]`，callee
   入口 `load` 出来，并把正文里所有引用改指到这个 load。
4. **`undef` 只出现在 codegen 的 callee 侧兜底**（`airArg`）：它是 SSA 常量，不产指令、不占
   寄存器、不占栈。AIR 里保留的只是 `.call` 的 extra 实参数组，而那个数组从不被 codegen 读取。
5. **前端检查完全不受影响**：`FuncType.param_types` 仍是完整列表，类型、arity、实参 coercion、
   body 分析都发生在“带用户参数的函数类型”上。
6. **代价在帧上，不在寄存器上**：每个在 body 里以 `.arg` 出现的参数恒占一个帧槽（未使用也一样），
   外加站点一次 `store` 与入口/段首若干 `load`。

## 2. skip 的定义点

整个机制只有一个定义点（`src/Type.zig`）：

```zig
pub fn actorAbiHiddenStart(is_z_fn: bool, count: u32) u32 {
    if (!is_z_fn) return 0;
    std.debug.assert(count >= std.zig.AstGen.z_hidden_param_count);
    return count - std.zig.AstGen.z_hidden_param_count;   // 恒 3
}
```

三个消费者都从 `zig_index = skip` 起步，所以“原型、实参、callee 取值”三处一致是结构保证，
不是需要维护的约定：

| 消费者 | 用哪个计数 | 结果 |
|---|---|---|
| `iterateParamTypes`（原型与 `airCall` 实参） | `param_types.len` | LLVM 原型与 call 指令只看到末尾 3 个 |
| `airArg`（callee 侧取值） | `z_total_args`（AIR 的 `.arg` 条数） | user 的 `.arg` 返回 `undef` |
| 调试类型的形参表 | `param_types.len` | DWARF 子程序类型只列末尾 3 个 |

两个计数口径不同是刻意的：`param_types` 含 `comptime` 参数，AIR 里没有它们的 `.arg`；但隐藏
参数恒在末尾，`param_types.len - 3` 仍然正好是“前置参数个数”。`z_total_args` 与
`z_arg_ordinal` 都以 `.arg` 条数计，所以 ordinal 判别与 AIR 顺序同构。

## 3. 前端不变的部分

- `InternPool` 的 `FuncType.param_types` 保存 `[user..., task, frame, result]`，不会被裁短；
  `@typeInfo`、`@TypeOf(f)` 看到的仍是完整签名。
- AstGen 在 `z_fn` 末尾追加三个 **无名** 隐藏参数，类型写死为 `*anyopaque` / `*anyopaque` /
  `?*anyopaque`（与布局无关，Sema 按位置解释，pass 填真实值）。
- `z_fn` 禁 variadic，`extern z_fn` 在前端被拒 ⇒ “末尾恒 3 个”是结构性前提，
  `actorAbiHiddenStart` 的断言可以无条件成立。
- `@spawn` / `z_call` 的实参按声明的用户参数类型做常规 coercion；arity、类型不匹配都是普通
  编译错。
- 唯一“看不见”的地方是调试信息：`debug_param_types` 从 `z_start` 开始收集，`airArg` 对 user
  arg 在 `debugParameter` 之前就返回，所以 actor 的 DWARF 形参表里没有用户参数。这是 ABI 抹除
  的连带影响，不是运行时差异。

参数在 AIR 里的存在形式也由上游决定：`Zcu/PerThread.zig` 为每个**运行期且不止一个可能值**的
参数发一条 `.arg`（`one possible value` 的参数直接绑常量）。因此 `void` 之类单值参数根本没有
`.arg`，既不进帧，也没有 store/load；`comptime` 参数同理。

> **2026-10-28 补注**：本段的“既不进帧，也没有 store/load”只在 **callee 侧** 成立。站点侧的
> `emitSpawnFrame` / `emitChildCall` 仍按完整实参列表 store/load，导致单值运行期形参的帧槽
> 错位；见 `docs/discussions/2026-10-28-zfn-param-support-review.md` 与 `docs/open-issues.md`。
> **2026-11-05 补注**：该错位已修复，帧参数槽与 `.arg` 序列同源，单值运行期形参两侧都不占槽；
> 审查文档已删除，规则以 `z-spec.md` §3.1 为准。

## 4. 值路径：站点写、callee 读、正文改指

### 4.1 站点侧

`@spawn` 的新任务帧由 `emitSpawnFrame` 铺：`pc = 0`，然后逐参数

```zig
field_ptr(frame, z_frame_field_param_base + i)   // base = 1，pc 占 0
store(param_ptr, arg_ref)
```

`z_call` 的子帧在 `emitChildCall` 里做同一件事（写进父帧的 `child` 槽），并用
`assertPrologueSeeded(... .param_count = args.len)` 断言“pc 和所有参数槽都在 call 之前写过”。

`z_call` 还有一个支配关系的细节：参数在 continuation label **之前**写入，但 label 之后重新
`load` 一遍再填进 call 的 extra 表——因为 resume 边从 label 进来，label 之前的定义不支配它。
这些 reload 只服务于实参数组的形状（见 §5），最终由 LLVM 删掉。

### 4.2 callee 侧

入口铺料由 `BodyPrologue.rewriteStorage` 完成：对每个 user `.arg` 调 `emitParamLoad` 生成

```
%p = struct_field_ptr(frame, 1 + i)
%v = load %p
```

然后 `redirectUses` 先改 call-site 表的实参槽，再对全部已有指令做 `RefWalker` 替换。defer /
errdefer 体是同一段 AIR body 里的指令，所以它们的引用也一起被改指。此后 user 的 `.arg` 没有
任何用户，`z_main` 仍把它放在 body 开头（定义先于 frame access），但发射时它只是一个死值。

跨挂起的读者由 `loads_by_user` 记录：值只在需要的段首补 `load`，不是每段无条件重读。

## 5. `undef` 的准确位置

`airArg` 因为 `mustLower(.arg) == true` 必须为每条 `.arg` 产一个值；对 user arg 它不索引
`self.args`（那里只有隐藏实参），而是构造一个 `undef`：

- 类型按该参数在 ABI 里的形态给：`isByRef` 时给“指向它的指针”的 undef，其余给值类型的 undef；
- 它是 LLVM 常量，不是指令：不参与寄存器分配，不占栈，不产生代码；
- 正常路径上没有任何读者，所以连“先物化再删除”都谈不上。

AIR 层唯一保留用户参数位置的是 `.call` 的 extra 实参数组：`appendChildCall` 仍写
`user_args.len + 3` 个 ref，只是为了让 `ParamTypeIterator.nextCall` 的 `zig_index` 索引对所有
调用点保持同一套下标；`nextCall` 从 `skip` 开始读，从不碰这些位置。它们既不是 undef，也不会
被发射。

因此“参数寄存器槽位浪费”不成立：签名里没有那个槽，`.arg` 也没有指令。

## 6. 机器层形状

- x86-64 SysV：`rdi` = task、`rsi` = frame、`rdx` = result；返回值 `ActorRet`（`enum{yielded,
  done}`，u1 标签）在 `al`，零扩展到 `eax`。没有 `sret`：非 void 结果经 result 指针交付。
- 三个参数都是普通指针（无 align/sentinel/addrspace），所以没有 `byref`/`byval` 属性、没有
  slice 拆双寄存器、没有 i128 拆对。
- 三条调用路径同一形状：`@spawn` 首次驱动（直调）、`@resume`（经 `task.entry` 间接调用）、
  `z_call` 子调用。`task.entry` 的字段类型在 z_lower 里有 `ice` 钉死：
  `fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet`；spawn 用 bitcast 写入，所以“任意函数指针
  都能塞进去”不会破坏这个形状。

## 7. 成本账

| 项 | 代价 |
|---|---|
| skip 本身 | 0 条指令、0 分支、0 元数据 |
| 站点 | 每个参数 1 条 `store`（值必须先算出来，副作用照常） |
| callee 入口 | 每个被读参数 1 条 `load`；跨段读者在段首再 `load` |
| 帧 | 每个以 `.arg` 出现的参数一个槽，未使用也建；偏移由 pc 位宽与各槽对齐推出 |
| result | void 结果仍传一个 typed null 指针：统一 ABI 的固定成本 |
| 优化空间 | 只有 actor 被内联进站点时才可能把 store→load 转发掉；跨 resume 的再次进入必然是真实内存读 |

所以准确说法是“**参数从寄存器传参换成帧内存传参**”，这是“参数必须能跨挂起存活”的设计交换。
未使用参数仍占帧字节这件事，属于按需提升判据之外的一类（locals/spills 有按需规则，params 没有）；
要不要做“首段用寄存器、挂起时再落帧”是另一个设计问题，代码没有回答。

## 8. 复现与核对

读代码的位置（按符号名检索）：

| 关注点 | 符号 |
|---|---|
| skip 定义 | `Type.actorAbiHiddenStart`；`std.zig.AstGen.z_hidden_param_count` |
| 隐藏参数的类型 | `AstGen` 的 `is_z_fn` 追加段（`*anyopaque` / `?*anyopaque`） |
| 原型/实参/callee 三处一致 | `iterateParamTypes`、`ParamTypeIterator.nextCall`、`airArg` |
| `.arg` 的产生 | `Zcu/PerThread.zig` 的 `analyzeFnBody` 入口段 |
| 站点写槽 | `emitSpawnFrame`、`emitChildCall`、`appendChildCall` |
| callee 读槽与改写 | `BodyPrologue.rewriteStorage`、`emitParamLoad`、`redirectUses`、`loads_by_user` |
| 版式断言 | `assertPrologueSeeded`、`FrameLayout.appendParam` |

IR 层面的核对方法（本文未附读数；按下面的命令可自行核对）：

```sh
./zig build-obj -OReleaseFast --cache-dir work/tmp/probe-cache \
    --global-cache-dir work/tmp/probe-gcache --verbose-llvm-ir \
    work/tmp/zparam-probe.zig -femit-bin=work/tmp/zparam-probe.o 2>work/tmp/zparam-probe.ir
grep '^define' work/tmp/zparam-probe.ir            # actor 的形参应只有 3 个 ptr
grep -n 'store .*%frame\|load .*%frame' work/tmp/zparam-probe.ir   # 站点 store / 入口 load
```

帧字节的现成仪表：`--debug-log z_lower` 会打印 `frame bytes:` 与 `frame padding:` 两行（按
pc/params/locals/spills/child 分组），可用它核对“未使用参数仍占一个 params 槽”。
