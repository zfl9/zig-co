# zcall 取消 cleanup 纳入 errdefer 的设计

> 记录日期：2026-12-26。状态：设计已定，待实现；现行实现与 `docs/z-spec.md` 仍是“取消 cleanup
> 只含 plain defer、errdefer 不参与”。本文是设计记录与落地依据，实现时同步更新 spec、glossary、
> 讨论档与测试；语义判据以落地后的 `z-spec.md` 与测试为准。

## 1. 背景与动机

### 1.1 现行形状

- AstGen 在 `zcall` 站点用 `cloneZDefers` 克隆站点作用域链上 live 的普通 defer：它调用
  `genDefers(..., .normal_only)`，把结果写进站点自己的 `ZCall`／`ZFieldCall`／`ForCond` payload
  （`cleanup_index`／`cleanup_len`）。`errdefer` 被 `.normal_only` 明确排除。
- Sema 在 `expandZCall` 里用 `zCallCleanupBody` 解码 range，再由 `attachZCallCleanup` 把这份
  body 分析进一个 side sub-block，成员记入 `air_extra`，range 写回 `Air.ZCall` 的 payload。
  它不进入正常 block 流，不产生任何 z 指令。
- lowering 把该 cleanup 当作 `z_call` 的普通 child body（`BodyKind.cleanup_body`）：
  `SuspensionGraph` 有 `z_call -> cleanup entry` 的 cancel edge，`Emitter.emitZCall` 在站点
  done 路铺 cancel guard；`task.canceling` 为真时跳 cleanup，清理后到 `done_label`，不执行站点
  之后的 caller tail，也不执行本帧自己的 `ret` 投递。`lowered zfn` 只返回 `.yielded`／`.done`，
  取消不沿调用链传播错误值；root drive tail 把 `canceling` 下的 `.done` 翻成 `.canceled`。
- 据此，现行取消只跑站点处 live 的 plain defer；`errdefer` 在取消路径上被忽略（`z-spec.md`
  §5.5、`docs/discussions/2026-10-28-defer-errdefer-lowering.md` §7、`2026-12-08-zcall-site-inline.md`
  §4.2／§5）。

### 1.2 问题：errdefer 的所有权模式在取消路径上漏掉

Zig 里“成功时把所有权转移出去、失败时释放”的惯用写法是：

```zig
const res = acquire();
errdefer release(res);
// ... 可能 zcall 挂起 ...
transferred = true; // 或 return res; 让结果交出去
return res;
```

取消发生在 `zcall` 挂起期间时，caller 的 cancel guard 在站点 done 路切断 tail，`transferred = true`
与 `return res` 都不会执行，资源仍然归本帧所有——这正是 `errdefer` 存在的场景。若 cleanup 只跑
plain defer，这类代码必须额外改写：

- 所有跨挂起资源都不能用 `errdefer`，改用 plain `defer` + 手工所有权标志/分支；
- 或在每个可能挂起点前手动判断 `@task().canceling` 并复制取消清理逻辑；
- 或在每个 `errdefer` 旁边再写一份取消专用清理。

这不仅样板化，而且让 zfn 在最需要统一清理语义的挂起边界上与普通 fn 分叉。

### 1.3 心智模型收益

项目心智模型是：**zfn 与普通 fn 一样，唯一的超能力是内部可以挂起和恢复**（`@yield` 挂起，
`zcall` 因 callee 挂起而级联挂起，`@resume` 从上次 yield 续点继续）。普通 fn 只有两种出口：

- 正常返回：结果交付，跑 plain `defer`；
- 错误返回：结果失败，跑 plain `defer` + `errdefer`，释放尚未转移的所有权。

zfn 的 `zcall` 站点还多一种情况：取消切断了 tail，结果被丢弃、没有正常交付。从当前帧的资源
拓扑看，它与错误退出同构：后面的转移／交付代码没有执行，资源仍在本帧手里。把 cancel cleanup
的集合定为错误退出集合（plain `defer` + `errdefer`），用户就能继续使用同一套所有权规则，不需要
第三种清理原语，也不需要把 zfn 与 fn 的失败路径分开理解。

## 2. 决定

用户裁定（2026-12-26）：**把 task cancel 按“错误退出清理”处理，但只在 cleanup 分类上，不把它
变成类型系统里传播的错误值。**

具体语义：

1. **站点 cleanup 集合 = 错误退出集合**：`zcall` 站点 cancel guard 在 done 路感知 `canceling`
   后，执行的 cleanup body 包含站点作用域链上 live 的 plain `defer` 与 `errdefer`，顺序与普通
   错误退出完全一致（内层先，同层逆声明序）。
2. **不传播错误值**：cancel cleanup 不写结果位置、不向 caller 传播错误；`DriveStatus` 仍只有
   `.yielded`／`.done`；各层 guard 跑完 cleanup 后走 `done_label`，root drive tail 负责把
   `canceling` 下的 `.done` 翻成 `.canceled`。任务终态与 `.done` payload 保持原契约。
3. **`errdefer |err|` 的绑定**：cleanup 展开是又一个独立的“合成错误退出站点”，其 `err_code`
   是一个 AIR error 常量 `error.ZTaskCanceled`，类型按上游既有规则取单元素错误集
   `error{ZTaskCanceled}`（等价于源码写 `return error.ZTaskCanceled` 时 `ret_err_value_code`
   产出的类型）。**不**与函数返回错误集求并，不写入 `fn_ret_ty`、`fn_ret_ty_ies` 或任何
   UserRet。
4. **普通错误退出路径不变**：普通 `return error.X` / `try` / 动态返回站点的 `errdefer` 仍绑定
   各自站点真实的错误值；那些展开里永远看不到 `error.ZTaskCanceled`。
5. **leaf 完全协作式，不为取消返回错误**：leaf（只含 `@yield`、不含 `zcall`/`zfor`）没有 zcall
   guard，取消只表现为 `canceling` 置位 + resume。leaf 按业务契约等 callback 完成（例如拿到
   request canceled），然后返回一个合法的哨兵 `Result`；caller 的 guard 在读取结果前已切断，
   运行时不会观察该结果。leaf 正常返回时 plain `defer` 照常执行；它自己的 `errdefer` 只在真实
   错误返回路径触发。**leaf 不应为了触发 errdefer 而 `return error.ZTaskCanceled`**——那会把
   一个运行时永远死掉的错误强行塞进 leaf 的 UserRet error set，并迫使 caller 的静态错误处理
   面对死分支。实现不给 leaf 返回路径增加 canceling 检查。
6. **非 error union 返回类型也合法**：AstGen/Sema 从不禁止 `errdefer` 出现在返回类型不是 error
   union 的 fn 中（上游 `test/behavior/defer.zig` 的 `errdefer used in function that doesn't
   return an error` 钉住）。cleanup 分析也不检查 `fn_ret_ty`，因此这种 zfn 的 live `errdefer`
   同样能被纳入 cleanup；其 cleanup 捕获类型就是 `error{ZTaskCanceled}`。

## 3. 调研：`errdefer |err|` 的错误集如何确定

### 3.1 机制

- ZIR 侧一个 errdefer body **只存一份**：AstGen `deferStmt` 把 body 编译进 `extra`，`Scope.Defer`
  记 `{index, len, remapped_err_code}`；带 `|err|` 捕获时额外生成一条 `.value_placeholder`
  指令，其全局指令索引用作 `remapped_err_code`。
- 每个错误退出站点由 `genDefers` 发 `.defer_err_code{err_code, payload -> {index, len, remapped}}`。
- Sema 分析 `.defer_err_code` 时，把该站点的 `err_code` Air ref 写进当前 `Block` 的 map
  （placeholder 指令索引 → Air error 值），再 `analyzeBodyInner` 分析同一段 ZIR body。因此
  每个退出点得到**独立的 AIR 指令序列**，捕获变量的类型就是该站点 `err_code` 的 Air 类型；
  同一函数内同一个 `errdefer` 在不同退出点可以有不同的捕获类型。
- cancel cleanup 的 body 由 AstGen `cloneZDefers` 克隆到新的 ZIR range，同样是一次独立分析。

### 3.2 三种错误退出形态得到的类型

| 退出形态 | `err_code` 来源 | `|err|` 的 error set 类型 |
|---|---|---|
| `return error.Foo` | `ret_err_value_code` → `zirRetErrValueCode` → `pt.singleErrorSetType("Foo")` | 单元素集合 `error{Foo}`；即使函数返回 `error{Foo,Bar}!T` 或 `anyerror!T` 也是如此 |
| `try expr` 错误臂 | `err_union_code` / `err_union_code_ptr` → `analyzeErrUnionCode` → `operand_ty.errorUnionSet` | `expr` 自身 error union 的 error set（例如 callee 的 UserRet 集合）；此处尚未被拓宽到 caller 返回类型，拓宽发生在后续 `ret_node` 的 coercion |
| `return <可能出错的动态表达式>` | 表达式先按 `ri.rl` 被写进/强转到 `fn_ret_ty`（`ret_ptr` load 或 `.coerced_ty = fn_ret_ty`），再 `err_union_code(result)` | 当前函数返回类型里的 error set（声明的集合、`anyerror`，或推断错误集的占位） |

上游 `test/behavior/defer.zig` 的 `errdefer capture` 钉住 `@TypeOf(err) == error{a}`，印证了
“按站点精确绑定”的行为。

### 3.3 cleanup 捕获 `error.ZTaskCanceled` 的观察面

cleanup 展开的 `err_code` 是 `error.ZTaskCanceled` 单元素集合常量，因此：

- `@TypeOf(err) == error{ZTaskCanceled}`。
- `err == error.Xxx`：Zig 的 error 值相等比较不走 `switch` 的集合成员检查（`zirCmpEq` 对两个
  error set 操作数直接比较 name / 发 error 值比较指令）；两边都是编译期常量时直接折叠。因此：
  - cleanup 展开里 `err == error.ZTaskCanceled` 折成 `true`，`err == error.Foo` 折成 `false`；
  - 普通错误退出展开里 `err` 是运行期值（或该站点的常量），`err == error.ZTaskCanceled` 合法且
    结果为 `false`；不需要把 `ZTaskCanceled` 加入用户的 error set。写作
    `errdefer |err| if (err == error.ZTaskCanceled) ... else ...` 可以跨所有展开点区分取消与真实错误。
- `switch (err)`：case item 会被 `resolveSwitchItemVal` 强转到操作数 error set；case 必须属于该
  集合，且无 `else` 时要覆盖全部成员。cleanup 展开的操作数集合只有 `error{ZTaskCanceled}`，
  所以：
  - 只写 `error.ZTaskCanceled` case（或无 case 的 `else`）在 cleanup 展开合法；
  - 写 `switch (err) { error.Foo => ..., else => ... }` 会在 cleanup 展开因 `error.Foo` 不在
    操作数集合内而编译失败——这与上游在 `return error.Foo` 站点上的行为相同，不是新特例；
  - 同一个 errdefer body 在每个展开点独立类型检查，想跨站点兼容可把操作数拓宽为
    `@as(anyerror, err)` 并带 `else`，或改用 `err == ...` / `@errorName`。
- `@errorCast(err)` / 赋值到不含 `ZTaskCanceled` 的具体 error set 会在编译期被拒；`@errorName(err)`
  得到 `"ZTaskCanceled"`。这保证 `error.ZTaskCanceled` 不能通过更窄类型逃逸。
- 名字是全局 error name：`pt.getErrorValue("ZTaskCanceled")` 注册后与用户若恰好声明同名错误
  共享 identity；命名上选择低碰撞率的名字，不做额外保留字强制。

### 3.4 defer/errdefer 体的既有约束

AstGen 已经强制 defer/errdefer 内不能 `return`（`ret` 的 `any_defer_node`）、不能 `try`、不能
`break`/`continue`；也不能 `@yield`/`zcall`/`zfor`（`z_defer_depth`）。cleanup body 以
`break_inline` 收尾，不含挂起点与返回出口。因此 `error.ZTaskCanceled` 不可能经返回值逃出，也不会
污染任何 UserRet；cleanup 仍是 lowering 可当作普通 child body 分析的非挂起 AIR。

## 4. 实现落点

核心修改在 AstGen 与 Sema；lowering 与 codegen 透明。

### 4.1 AstGen

- `cloneZDefers`（`lib/std/zig/AstGen.zig`）从 `genDefers(..., .normal_only)` 改为 cancel cleanup
  模式：沿当前 scope 链克隆 live plain `defer` 与 `errdefer`，保持与普通错误退出相同的遍历顺序。
  - plain defer：照旧 `addDefer`；
  - 无捕获 errdefer：照旧 `addDefer`；
  - 带 `|err|` 捕获的 errdefer：在 cleanup body 里发一条合成 error 常量 ZIR 指令，并用
    `.defer_err_code` 指向它。
- 合成错误码尽量复用上游既有 ZIR 表达，不造 cleanup 专用指令或 Sema 分析分支：
  - 上游已有 `.error_value`（以及 `.ret_err_value_code`）走 `str_tok`；Sema 的 `zirErrorValue`
    / `zirRetErrValueCode` 已经实现“取字符串 → `getErrorValue` → `singleErrorSetType(name)` →
    intern `{ .err = { .ty, .name } }`”。AstGen 只需把固定名字 `"ZTaskCanceled"` intern 进
    `string_bytes` 并发这条指令，Sema 无需新增分支；placeholder 仍由现有 `.defer_err_code`
    映射到该 Air 常量。
  - 若最终选择新增专用 ZIR tag/opcode，Sema 侧也必须调用同一段错误常量构造逻辑，不得引入
    cleanup 专用的分析路径；`print_zir` 同步。当前推荐直接复用 `.error_value`／
    `.ret_err_value_code`。
  - `str_tok` 的 `src_tok` 需要一个合法 token 偏移；`zirErrorValue` 本身不读 token，仅
    `print_zir` 显示源码位置，可选站点或语句上的合法 token。
- `cloneZDefers` 的调用点：`callExpr`（direct／field `zcall`）与 `forExpr` 的 condition 站点
  （`ForCond` 的 cleanup range）共用同一 helper，因此 `zfor` 条件站点的 cleanup 自动纳入
  header 作用域链上的 live errdefer；无需分别实现。
- `inline_site_clean = cleanup.len == 0 and !defer_counts.have_err` 保持不变：站点处有 live
  plain defer 或 live errdefer 都拒绝站点内联；纳入 errdefer 后，live errdefer 的站点 cleanup
  body 也真实携带可执行成员，内联禁令与取消清理语义一致。
- 空 body 的 errdefer／defer 保持无害：clone body 仍走现有逻辑，Sema 分析后无 AIR 成员时
  `attachZCallCleanup` 跳过；无运行期指令的 cleanup 不 veto guard 省略，无运行期可观察差异。

### 4.2 Sema

- `zCallCleanupBody` 与 `attachZCallCleanup` 结构不变：分析 cleanup side sub-block，成员写
  `air_extra`，range 写到站点的 `Air.ZCall` payload。不新增 cleanup 专用分析分支、不检查
  `fn_ret_ty` 是否 error union。
- `.defer_err_code` 现有逻辑把 placeholder 映射到 cleanup body 里的 `error.ZTaskCanceled`
  常量，再分析原 errdefer body；与普通错误退出完全同构。
- 严禁把 `ZTaskCanceled` 加进 `sema.fn_ret_ty_ies` 或调用会把错误集并入函数返回集的 coercion
  路径；它只作为 cleanup side-block 内 Air 常量的类型存在。
- 非 error union 返回的 zfn：正常返回处 errdefer 仍不展开（`nodeMayEvalToError` 折叠／
  `normal_only`），但 cleanup 由 `attachZCallCleanup` 直接分析，因此可以正常跑；此前可能从未被
  类型检查的 errdefer body 现在会在含 live errdefer 的 zcall 站点被检查——这是正确的新行为。

### 4.3 Lowering / codegen

- 预期零改动：
  - cleanup body 仍是 `z_call` 的普通 child body，成员是普通 AIR 指令（可能含 error 常量、
    比较、switch、普通调用、同步驱动原语等）；`BodyTree`／`InstView`／`EmissionOrder`／
    `SuspensionGraph`／`SlotLoads`／`Emitter` 的 cleanup 处理路径通用。
  - cancel guard 已按 `task.canceling` 跳 cleanup、cleanup 结束跳 `done_label`；
    `lowered zfn` 终态与结果位置契约不变。
  - `CallSites.collectCallTails` 的“cleanup child 含运行期指令则保留 guard”veto 会自动覆盖
    原先只有 live errdefer、cleanup range 为空而可能省 guard 的站点；实现后需用 IR 钉子确认。
  - 新的 `error.ZTaskCanceled` 常量是普通 interned error 值；比较与 switch 在 Sema 已折叠成
    `cmp_eq` 或选定分支，codegen 无需新能力。
- 不新增 AIR tag、不改变 task head、`DriveStatus`、结果位置或帧版式。

## 5. 值得注意与小心的地方

1. **不要把 `error.ZTaskCanceled` 变成返回错误**：不得进入任何 UserRet、推断/声明错误集或
   普通错误退出站点的捕获；leaf 也不应返回它。否则会产生运行时永远不可观察的静态错误 case
   与 type 检查债务。cleanup 内它是合成站点常量，body 又不能 return/try，天然隔离。
2. **leaf 的边界**：leaf 取消时正常返回哨兵，只有 plain defer 执行；若 leaf 需要取消清理，
   应使用 plain defer 或显式协作代码，不能依赖 leaf errdefer（除非真实错误返回）。文档里要
   写清楚。
3. **行为变化**：已有 `errdefer` 会在取消时执行。带副作用（错误计数、错误响应、断言）的
   errdefer 现在可能由取消触发；需要区分时使用 `errdefer |err|` 捕获并比较
   `err == error.ZTaskCanceled`（不捕获的 errdefer 无法区分，等价于“任何失败都清理”）。
4. **switch 兼容性**：cleanup 展开的捕获集合是单元素 `error{ZTaskCanceled}`，所以 errdefer
   body 里的具体错误 `switch` 会在 cleanup 展开被严格检查；case 不在 `error{ZTaskCanceled}`
   集合内会编译失败（与上游 `return error.Foo` 站点一致）。这不是新增拒绝清单，而是按站点
   类型检查的直接结果；文档与用例要覆盖兼容写法（`@as(anyerror, err)` + `else`、或
   `if (err == error.X)`）。
5. **之前是死代码的 errdefer body 现在会被分析**：非 error union 返回或没有入口错误退出的 zfn
   中，errdefer body 可能从未进入 Sema；纳入 cleanup 后，live 于 zcall 站点的 errdefer 会被
   `attachZCallCleanup` 分析，潜在类型/语义错误会暴露。这是正确的可见化，需在变更说明中记录。
6. **代码尺寸／展开成本**：errdefer body 与 plain defer 一样按站点 clone 进 cleanup，每个 live
   站点一份；errdefer body 通常大于 plain defer，站点多时 AIR／代码体积会增长。只有站点处
   live 的 errdefer 才被 clone；不存在全函数共享清理例程。
7. **`zfor` 条件站点**：cleanup 在循环头取一次快照（现有性质），纳入 errdefer 后同样包含
   header 作用域链上的 live errdefer，而不是循环体内部的 errdefer（后者在体内站点自己的
   cleanup 里捕获）；测试要覆盖。
8. **guard 省略与站点内联**：live errdefer 的站点不得省略 cancel guard（cleanup 有运行期成员时
   现有 veto 生效），也不得站点内联（`inline_site_clean` 的 `have_err` 半边保留）。要检查纯尾
   但只有 live errdefer 的形状（例如 `zcall f(); return;` 结果零宽）在新语义下 guard 必须保留。
9. **不把 cleanup 前移到 Sema 普通控制流**：`docs/closed-issues.md` 已裁定不把 cancel cleanup
   前移到 Sema 生成普通 `if`／exit；本次只改 AstGen 克隆集合与 Sema 的 body 分析，不动
   cleanup child/guard 模型。
10. **`errorReturnTrace` 等调试相关**：errdefer body 现在可能在 cleanup 展开运行；落地时确认
    body 内 `@errorReturnTrace()` 与 error tracing 形态在这些展开下与普通 defer 一致或给出明确
    边界；defer 既有禁挂起/禁返回约束不变。
11. **全局 error name**：`ZTaskCanceled` 写入 InternPool 全局 error name 表；用户若使用同名错误
    与编译器的合成错误在名字上不可区分。选名以低碰撞为准，不做特殊保留。
12. **现有 spec／测试与新决定相反，必须同批更新**：
    - `docs/z-spec.md` §5.3 第 4 条（yield 不执行 defer/errdefer 仍成立，但取消清理点语义）、
      §5.5 第 4/5/6/7 条（errdefer 不参与、资源所有权陷阱、结果位置语义）、§6 不变量 6；
    - `docs/discussions/2026-10-28-defer-errdefer-lowering.md` §3/§7（取消只克隆 normal_only、
      errdefer 不参与）；
    - `docs/discussions/2026-12-08-zcall-site-inline.md` §4.2／§5（live errdefer 拒绝内联的
      理由与取消路径不跑 errdefer 的描述）；
    - `docs/glossary.md` 的 `cancel cleanup`／`cancel guard` 条目；
    - `tests/zfn-inline-cancel.zig` 现在钉 `ErrdeferCancelMustNotRun`，应改为取消时 errdefer
      必须运行；搜索并核对其它含 errdefer + cancel 的用例（`tests/errdefer-cancel-cross.zig`
      等名字相近者要逐一看实际是否触发取消）。

## 6. 验收与测试建议

实现后至少覆盖：

- **所有权转移模式**：局部资源 + live `errdefer` 在 `zcall` 前注册；正常成功路径不跑 errdefer、
  所有权转移；取消路径 errdefer 恰好跑一次并释放；cleanup 读到的局部仍是调用前最后一次写入。
- **嵌套链**：outer -> middle -> leaf；取消时每层 compositor 的 live errdefer 各跑一次，顺序与
  plain defer 混合仍按作用域链逆序；leaf 按协作式等 callback 返回哨兵，leaf 的 errdefer 不跑、
  plain defer 跑；任务终态 `.canceled`，tail 与结果不可观察。
- **捕获观察**：cleanup 展开里 `err == error.ZTaskCanceled` 为 true、`err == error.Foo` 为
  false；普通错误退出展开里相反；`@errorName(err)`、`@TypeOf(err) == error{ZTaskCanceled}`；
  `switch (err)` 带 `error.ZTaskCanceled` 的合法形状、以及带集合外 case 的编译拒绝/需改写；
  `@errorCast` 到窄集合被拒。
- **非 error union 返回的 zfn**：有 live `errdefer` 的 compositor 返回 `u32` 等，取消时 errdefer
  运行；捕获类型为 `error{ZTaskCanceled}`；普通返回路径不跑。
- **`zfor` 条件站点**：循环头 live errdefer 在条件站点取消时运行；循环体内的 errdefer 归体内
  站点。
- **guard／内联钉子**：只有 live errdefer（无 plain defer）的站点取消 guard 仍存在，cleanup
  child 被发射；站点内联仍被拒绝；无运行期成员的 cleanup 不破坏现有省略判定。
- **空 errdefer body**：无运行期指令，行为无差异、不误触发额外 guard。
- **回归**：翻转 `zfn-inline-cancel` 期望，新增用例进 `tests/`；全量 Debug `run-tests`／
  `run-reject`／`run-unit`／`gates`；相关 IR 门（`zcall-tail-cancel` 等）与 placement 门按新
  cleanup 成员重核。Release 档按改动面在收口时补跑。

## 7. 当前开放的实现细节（落地时确认）

- 合成 error 码的 ZIR 载体：推荐直接复用上游 `.error_value`／`.ret_err_value_code` + `string_bytes`
  中的 `"ZTaskCanceled"`（Sema 零新分支），确认 `src_tok` 取合法 token 即可；若选新增 tag，
  保证 Sema 只复用同一错误常量构造逻辑，不新增 cleanup 专用语义。
- cleanup errdefer body 的 `@errorReturnTrace()` 行为在 error tracing 开启时的形状核对。
