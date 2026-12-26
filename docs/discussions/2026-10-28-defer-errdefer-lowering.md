# defer 与 errdefer 的 lowering：站点选择、展开形态与运行时开销

> **性质**：只读调研，参考材料，不作判据。对象是本仓 fork 的 AstGen、Sema 与 z 降级路径；
> 调研期间未改编译器源码。
>
> **口径**：x86_64-linux，`./zig build-obj -OReleaseFast`（LLVM 后端）。读数采集于 2026-11-05，
> 源码 HEAD `1d09a7d5`，stage3 指纹 `0.15.2+co.e3270105`（`./zig version`）。数字随编译器
> 版本、目标与优化级别变化；重测时整段替换，不要逐条修补。
>
> **IR 口径**：`--verbose-llvm-ir` 写的是**未优化**模块（`--help` 原文 "unoptimized LLVM IR"），
> 只用来数 lowering 展开了几份 body；`-femit-llvm-ir=<path>` 写的是**优化后**模块，凡涉及
> 内联、转发、属性与块合并的结论只以它和机器码为据。两者混读会把“后端没有动”读成“后端不敢动”
> （`docs/conventions.md` §4.1）。
>
> **锚点**：源码路径相对仓库根；定位用函数名，不记行号——行号会随上游与 fork 改动漂移。

## 1. 结论

1. **收集在前端，展开在 Sema**。AstGen 把 defer/errdefer 的 body 编译**一份**存进 `extra`，
   声明处不发指令；每个退出点只发一条引用这段 body 的指令（`.@"defer"` / `.defer_err_code`），
   Sema 在该点把同一段 body 重新分析进当前 AIR block。因此“在哪些点展开”是 AstGen 的决定，
   “展开成什么”由 Sema 的分析给出。
2. **errdefer 的“条件”是编译期的**。退出点按种类被静态分成“只跑普通 defer”与“连 errdefer
   一起跑”两类，不存在运行时的 flag、计数或清理链表。
3. **普通错误出口里唯一的运行时判断**出现在 `return <可能出错的错误联合表达式>` 且站点上有活 errdefer 时：
   一次 tag test。`try` 上的 tag test 属于 `try` 自己的语义（先取 payload 才能继续），不计入
   errdefer 的成本。z 方言的 `zcall` 站点另有独立的取消 guard（`task.canceling`）在运行期决定
   cleanup 是否执行，见 §7。
4. **代价是代码尺寸**：body 在每个能把错误带出函数的站点各复制一份。错误路径本身与手写代码
   同形——没有 unwind 表、landing pad，也没有 per-frame 记录。
5. **`return f()` 不比 `return try f()` 慢**。两者在需要判断的站点都只测一次，但 `try` 还要
   拆包再回包；站点上没有 errdefer 时，`return f()` 一次都不测（§5.3）。

## 2. 三个阶段：收集、站点选择、展开

### 2.1 收集：AstGen 只存一份 body

`AstGen.deferStmt` 做三件事：

1. 用 `gz.makeSubBlock(scope)` 把 body 编译进 `extra`，末尾补一条 `break_inline`，让分析器走完
   body 后回到站点，而不是继续读后面的指令；
2. 在 scope 链上挂一个 `Scope.Defer`，只存 `{parent, index, len, remapped_err_code}`，tag 为
   `defer_normal` 或 `defer_error`；
3. **不发任何指令**——没有栈槽，也没有“已注册”标志。

所以父指令列表看到的形状是“`%r = call f; .@"defer"(b); .@"defer"(a); ret %r`”，但每条 `.@"defer"` 只带
`{index, len}`，body 在 `extra` 的 body slice 里，并不把 `call b`／`call a` 线性铺在父列表；
Sema 在 `.@"defer"` 处才把对应 slice 分析进当前 block。

`errdefer |e|` 的捕获不存值：body 里插一条 `value_placeholder` 指令，`remapped_err_code` 记下
它的指令下标，站点展开时再绑定（§2.3）。

defer 体内禁 `return` 与 `try`（`any_defer_node`）；本仓另禁 `@yield` 与 `zcall`
（`z_defer_depth`，见 §7）。defer 体内声明的未使用局部量由 `deferStmt` 的 `checkUsed` 在
AstGen 阶段报告。

### 2.2 选择：`genDefers` 按退出点种类挑 defer

退出点统一调用 `genDefers(gz, outer_scope, inner_scope, which_ones)`：从当前 scope 往外走到
`outer_scope`，沿途每个活着的 defer 发一条指令。`which_ones` 只有三种取值，由调用点自己选：

| 退出点 | `which_ones` | errdefer 是否进代码 |
|---|---|---|
| 块自然结束 | `.normal_only` | 否 |
| `break` / `continue` | `.normal_only` | 否 |
| `return;`（无操作数） | `.normal_only` | 否 |
| `return <静态不可能出错的表达式>` | `.normal_only` | 否 |
| `return <错误联合表达式>`，站点没有活 errdefer | `.normal_only` | 否（连 test 都不发） |
| `return error.Foo` | 无捕获 `.both_sans_err`；有捕获 `.both` | 是 |
| `return <静态必错的表达式>` | `.both` | 是 |
| `return <可能出错的错误联合表达式>`，站点有 errdefer | `.both` / `.both_sans_err`（else 臂） | 是，带 tag test |
| `try x` 的错误臂 | `.both` | 是 |

“静态可能出错”由 `nodeMayEvalToError` 做语法级分类：`error_value` 是 `.always`；调用、标识符、
`if`/`while`/`switch` 等是 `.maybe`；字面量、算术运算等是 `.never`。`try` / `comptime` /
`nosuspend` 把问题转发给操作数，`catch` / `orelse` 直接算 `.maybe`。

这只是语法级过近似，**AstGen 不知道 `f()` 的返回类型**；调用一律先算 `.maybe`。`.maybe` 且站点
有活 errdefer 时，`return f()` 在 return 处发 `ret_is_non_err` + `condbr`：then 臂是普通 defer +
`ret`，else 臂是普通/errdefer + `ret`。Sema 的 `zirRetIsNonErr` 才用类型和已知值决定条件：不是
error union 折成 true、静态必错折成 false、运行期 error union 才发 AIR tag test。因此“类型只有
Sema 知道”不影响 errdefer 的正确性——AstGen 发的是保守检查，Sema 负责折叠或保留。

普通 defer 在正常退出与错误退出**都**展开；errdefer 只出现在错误退出的分支（以及本仓的取消 cleanup
展开）里。顺序由 scope 链天然给出：**内层先，同一 scope 内按声明逆序**。错误路径上普通 defer 与
 errdefer 混在同一序列里按同一规则执行——`errdefer A; defer B;` 出错时先 B 后 A。

本仓 z 方言的 `zcall` 站点 cancel cleanup 走同一次 `genDefers` 遍历，但它是独立的**合成错误退出站点**：
站点处 live 的 plain `defer` 与 `errdefer` 都进入 clone body；有捕获的 errdefer 使用 `.both`，其
`err_code` 是 clone body 里先发的一条 `.error_value("ZTaskCanceled")`，捕获类型为该站点的单元素错误集
`error{ZTaskCanceled}`（§7）。这份 clone 不是普通函数 `ret`，不改变 `return f()` 的退出核算。

### 2.3 展开：Sema 在每个站点重新分析一遍

`Sema.zig` 的分派点里，`.@"defer"` 取 `bodySlice(index, len)` 后直接
`analyzeBodyInner(block, defer_body)`——body 被分析进**当前** block，而不是新的 AIR 块；分析结果
就是站点处的一段指令。`.defer_err_code` 多两步：先 `resolveInst` 取出本站点的错误值，再用
`map.putAssumeCapacity(remapped_err_code, err_code)` 把占位符绑上去，然后同样分析 body。

由此得到两条可观察的性质：

- 同一段 body 服务任意多个站点，捕获变量在每个站点重新绑定，ZIR 里只有一份；
- AIR 与机器码里是每个站点一份——这是“复制”，不是“跳转到共享清理例程”。

AIR 层没有 defer/errdefer 标签：`.@"defer"` 分派后只留下 body 分析出的普通 AIR 指令；lowering、
codegen 与机器码不再区分 defer/errdefer。z 方言还另有一条不是 defer 标签的表示：`zcall` 站点的
cancel cleanup。它是站点 payload 的克隆 range（§7），不是 AIR 的 defer 指令。

这条表示对普通 `inline fn` 和 `zcall` 站点内联同样成立：两者都走 Sema 的 `Block.Inlining`，callee
的 `ret` 只被改成到 inline merge 的 `br`；errdefer 的 `.@"defer"` / `.defer_err_code` 在源码 `ret`
之前，Sema 已在 `ret` 变成 `br` 之前把 body 展开成普通 AIR。因此触发点仍是 callee 的错误出口；
正常 return 不跑 errdefer。z 方言的取消 cleanup 也展开站点处 live 的 errdefer（合成错误退出，捕获
`error.ZTaskCanceled`），但 leaf 的 `@yield` 或取消驱动本身仍不是 error 返回，不会触发 leaf 自己的
errdefer。错误 trace 的插入点会随 inline 变化，那是 trace/debug 的 shading，不是 errdefer 的触发条件。

### 2.4 `outer_scope` 决定走到哪一层

- **块自然结束**：`blockExpr` 传父 scope，于是只结算本 block 的 defer（内层 block 结束时
  已经各自结算过，链上不会剩下别的层）。
- **`break :blk` / `continue`**：`breakExpr` / `continueExpr` 找到目标 block 后，传给 `genDefers`
  的 `outer_scope` 是**目标 block 的 parent**。所以从嵌套块跳出时，被跳过的每一层的 defer 都会
  执行，包括目标 block 自己的 defer。
- **`return`**：`defer_outer = &astgen.fn_block.?.base`，覆盖到函数体的所有层。

换句话说：**退出点结算的是“从退出点回到目标 scope 之间”的每一层**，而不是只有一个 block。

## 3. errdefer 的站点集合

生成 errdefer 的 `genDefers` 调用在普通函数的错误出口只有四类站点，本质都是“把一个错误值变成 `ret`”：

1. `return error.Foo` —— 错误码就是字面量；
2. `return <静态必错的表达式>` —— 错误值已取出；
3. `return <可能出错的错误联合表达式>` —— 在 `ret_is_non_err` 分出的 else 臂里；
4. `try x` 的错误臂 —— AstGen 在 `tryExpr` 里生成 `err_union_code` + defers + `ret`。

所以语言层面其实只有一种错误出口：**`return`（`try` 是它的语法糖形式）**。`catch |e| return e`
走的是第 3 类站点（`e` 是标识符，AstGen 判 `.maybe`），但 `e` 的类型是 error set 而非
error union，`zirRetIsNonErr` 给出编译期 `false`，`condbr` 折叠成只剩错误臂——最终形状与第 2 类
相同，入口不同。

以下都不跑 errdefer，因为它们不是函数错误出口：

- 块结束、`break`、`continue`；
- `break :blk error.X` —— 带错误值退出的是 block，不是函数；
- `noreturn` 调用、`@panic`、`unreachable`；
- leaf 的 `@yield` 取消驱动本身（leaf 没有 zcall guard；其 errdefer 只随真实错误返回执行）。

本仓 `zcall` 站点的 cancel cleanup 不是 `ret`，但 cleanup 展开按合成错误退出站点处理：站点处
live 的 errdefer 会进入取消清理，`|err|` 绑定 `error.ZTaskCanceled`（§7）。它不写结果位置、不传播
错误值，也不改变普通错误出口的站点集合。

## 4. 两种错误出口的形状

### 4.1 `try`：静态分支，错误臂里铺开

`tryExpr` 生成 AIR `@"try"` / `try_ptr`（操作数是错误联合的指针时用后者）：成功走 payload，
失败走一个**内联的 body**，内容是 `err_union_code`（取错误码）+ 全部 defer + `ret`。IR 形状是
标准的 tag 检查加跳转：

```llvm
  %tag = load i16, ptr %err_union_tag_field
  %is_err = icmp ne i16 %tag, 0
  br i1 %is_err, label %TryRet, label %TryCont, !prof !{!"branch_weights", i32 1, i32 2000}
TryRet:
  ; err_union_code + 普通 defer + errdefer + ret，全部静态铺开
```

两个细节：

- 错误臂默认带 `.unlikely`（上面的 1:2000 权重）。如果 errdefer 体是 noreturn（例如
  `errdefer @panic(...)`），Sema 把整条 `try` 标成 `.cold`（`Air.try_cold`）；审阅代码时容易
  把“冷”误读成“无开销”。
- 若 `try` 的操作数在编译期就能判定是否出错（`analyzeIsNonErrComptimeOnly`），Sema 直接走
  成功分支取 payload，或直接分析错误臂，整条分支与测试都不存在。

### 4.2 动态 `return <错误联合表达式>`：一次 tag test

`returnValue` 在 `.maybe` 分类下先看站点有没有活 errdefer：没有就 `.normal_only` + `ret`，
一次测试都不发。有就生成：

```zig
const is_non_err = try gz.addUnNode(.ret_is_non_err, result, node);
const condbr = try gz.addCondBr(.condbr, node);
// then：普通 defer + ret（非错误值）
// else：普通 defer + errdefer + ret（错误值）
```

Sema 侧 `zirRetIsNonErr` 走 `analyzeIsNonErr`：操作数类型既不是 error union 也不是 error set
时给编译期 `true`；是 error set 时给编译期 `false`；只有 error union 且静态类型、静态值都
判不出来时才发 `.is_non_err`。所以这条运行时分支真正留在代码里的条件是三者同时成立：返回值的
静态类型是 error union、站点上有活 errdefer、错误性无法在编译期判定。

对 `return zcall f()` 且没有 live errdefer 的形状，ZIR 也不是字面上的 `z_call; ret`：
`z_call` 之后还有 `dbg_stmt`（return 行）和 `restore_err_ret_index_fn_entry(result)`，然后才是
`ret_node(result)`。`restore_err_ret_index_*` 是错误 trace 的簿记；error tracing 关闭时 Sema
不落 AIR，开启时才发 pop。`z_call` 仍是最终 `ret` 的操作数，所以源码判据成立；但“ZIR 纯尾”指
的是“中间只剩不落用户代码的簿记”，不是“两条指令相邻”。`const r = zcall f(); return r;` 的
别名形状让 `final_ret_operand == site` 成立，所以判据还检查站点到 `ret` 的指令区间
（`AstGen.zTailIntervalIsBookkeeping`）：同一别名后面若还有 caller-authored 指令，区间检查
拒绝该形状。

两个分支都以 `ret` 结束，所以优化器常把两个返回尾巴合成一个：错误路径变成“跳过一段清理”的
条件执行（§5.3 的 `direct_errd`）。错误值是字面量时两个返回的立即数不同，合并不成立，于是每个
站点各留一份。

## 5. 实测

### 5.1 口径

- 函数一律 `noinline`，编译 `-OReleaseFast`；探针源码按 §9 重建。
- 结果必须累加进一个全局变量再读。纯函数调用的结果没人用，优化器会先把调用删掉、随后把函数
  也删掉，探针便静默地只剩下一半变体。
- 三种读数各管一件事，不要互相替代：
  - **未优化 IR**（`--verbose-llvm-ir`）：数 body 出现了几次，即 lowering 复制了几份。要在 body
    里留下可 grep 的常量（下面的探针用 `100/101/102`），否则计数没有抓手。
  - **优化后 IR**（`-femit-llvm-ir=<path>`）：看常量折叠、块合并、属性与转发。LLVM 推出来的
    `nocapture` / `writeonly` / `initializes` 只在这里可见。
  - **目标文件**（`nm -S`、`objdump -d`）：函数大小与热路径的实际指令。

### 5.2 复制份数

探针：一个函数带 4 个 `return error.X` 与 1 个 `try`，errdefer 体是 3 条 `+%=`。

| 读数 | 值 |
|---|---|
| 未优化 IR 中 body 的出现次数 | **5**（4 个字面量错误返回 + 1 个 `try` 错误臂） |
| 优化后 IR 中执行 body 的块 | **5**；3 条 `+%=` 折成一条 `add 303`，块未合并 |
| 机器码 | 5 条 `addl $0x12f`，仍每站点一份 |
| 函数大小，有 errdefer | 164 B |
| 函数大小，去掉 errdefer | 105 B |

循环版本（`loopbreak`）：未优化 IR 里只有 **1** 份——`break` 退出不带 errdefer，所以不复制；
优化后 IR 里是 **0** 份——循环在 `i == 2` 就 `break`，`i == 9` 的错误出口不可达，LLVM 把整个
错误臂删掉。这个例子给出两条判读规则：

- 份数由**会产生 `ret` 的错误出口数**决定；`return error.X` 只是其中一种形态，`loopbreak` 的
  1 份来自它，`many` 的 5 份是 4 个字面量加 1 个 `try` 臂；
- 未优化 IR 的份数是 lowering 的形状，不是最终代码尺寸；要谈“落进二进制多少”只读优化后
  IR 与机器码。

### 5.3 `return f()` 与 `return try f()`（标量 `!u32`，无/有 errdefer）

| 函数 | errdefer | 热路径实际指令 | 大小 |
|---|---|---|---|
| `return f()` | 无 | `call` + 8 B load + 8 B store | **32 B** |
| `return try f()` | 无 | `call` + tag load + `test` + `jne` + 4 B load + store + tag store | 43 B |
| `return f()` | 有 | `call` + `cmp` + `je` + 8 B load + store | **45 B** |
| `return try f()` | 有 | 同上，但 tag 要进寄存器再写回；错误臂多一条 `jmp` | 51 B |
| `return f()`（24 B 结构） | 无 | `call` + 一次 32 B 拷贝（整个 error union，含 tag 与填充） | **40 B** |
| `return try f()`（24 B 结构） | 无 | `call` + test + 16 B 拷贝 + 8 B 拷贝 + tag store | 58 B |

原因在语义：`try` 必须先 `unwrap_errunion_payload` 得到 `T`，`return` 再把 `T` 包回 `!T`
（`wrap_errunion_payload`），于是 tag 单独写一次、聚合体的拷贝被拆成两段；`return f()` 转发
整块错误联合，可以一次搬完。两者都没有变成尾调用：错误联合结果先落在临时槽，再拷给调用者。

尺寸是 `nm -S` 的符号大小，指令序列是 `objdump -d` 的输出。拷贝的指令条数取决于目标的向量
支持（本次测量所用机器有 AVX，32 B 是一条 `vmovups`），字节数不变。

### 5.4 结论

- 声明处：0 成本。
- 成功路径：0 条额外指令；例外是 §4.2 的动态返回点，一次 tag test（`cmp` + 条件跳转）。
- 错误路径：body 执行后普通 `ret`，没有运行时基础设施。
- 代码尺寸：`Σ(错误出口数 × body 大小)`。把大 body 放进有很多错误返回的函数，是这套机制唯一
  的结构性代价，也是唯一值得刻意规避的写法。
- 编译期：Sema 对每个站点重新分析 body，工作量是 `O(站点数 × body 语句数)`；ZIR 存储不重复。

## 6. 推论：没有错误出口的 errdefer 不做类型检查

站点驱动是字面意思：若 errdefer 所在的 scope 没有任何错误出口，body 永远不会进入 Sema，于是
只有 AstGen 阶段能发现的错误（未声明标识符、未使用变量）会报，类型错误不会：

```zig
fn f() !u32 {
    errdefer {
        const x: u32 = "a string"; // Sema 级错误
        _ = x;
    }
    return 1; // 只有非错误出口：整个函数编译通过
}
```

把 `return 1` 换成 `return error.Boom`，同样的 body 立刻报
`expected type 'u32', found '*const [8:0]u8'`。这是“按需展开”的直接推论，不是另一套规则；
是否需要收紧属于语义决策，不在本文范围。

本仓 zfn 的站点 cancel cleanup 是另一个独立展开站点：即使函数返回类型不是 error union，站点处 live
的 errdefer 也会在 `zcall` 的取消 cleanup 里被 Sema 分析并做类型检查（捕获类型为
`error.ZTaskCanceled`）。没有 live zcall 站点的 errdefer 仍按上述按需规则不分析。

## 7. 本仓（z 方言）的差异

errdefer 的收集、站点选择与展开本身没有 fork 改动；fork 只在这条链上加了三点。

- **`.z_call` 的出错分类**：`.z_call` wrapper 包住一次调用，`nodeMayEvalToError` 显式把它归入
  `.maybe`——`zcall` 可能返回错误，返回它的站点必须按错误出口处理。
- **`z_defer_depth`**：defer/errdefer 体内禁 `@yield` 与 `zcall`，`noteZYield` / `noteZCall`
  直接报错。理由是清理代码内联在退出路径上，在其中挂起会劫持返回路径（`docs/z-spec.md` §2、
  §6）。计数按函数体隔离：`fnDeclInner` 进入新函数体时清零、退出时恢复，因此 defer 内嵌套
  声明的新函数体不受外层限制。
- **站点 payload 里的取消清理 range**：每个有活 plain defer 或 errdefer 的 `zcall` 站点额外克隆一份
  错误退出 cleanup 序列（内层先、同层逆声明序）。无捕获条目走 `.@"defer"`；有 `|err|` 捕获的
  errdefer 先在 clone body 发一条 `.error_value("ZTaskCanceled")`，再以 `.both` 的 `err_code` 参数
  发 `.defer_err_code`，使 cleanup 展开绑定单元素错误集 `error{ZTaskCanceled}`；该名字只存在于此
  cleanup side-block，不进入任何 UserRet 或返回错误集。空体不写 range（payload 里是 `(0, 0)`）；
  非空体由 AstGen 写进站点自己的 payload（direct `.z_call` → `Zir.Inst.ZCall`，field
  `.z_field_call` → `Zir.Inst.ZFieldCall`，`zfor` 条件 → `ForCond`），Sema 经
  `zCallCleanupBody` 解码、`expandZCall` 调 `attachZCallCleanup` 分析进侧块，成员以 `air_extra`
  记下、范围（`{off, len}`）写进站点自己的 `Air.ZCall` payload，由统一发射器当作普通 body 打标签、
  排序，并 splice 到该站点 done 路径的取消臂，执行由 `task.canceling` 门控。发射器在提交前把
  splice 过的 cleanup body 数量与 body tree 里的数量对账，不等即 `abortCompilation`。

三层约定（无 live defer/errdefer ⇒ payload 里无 range ⇒ 无 AIR 表项 ⇒ 无 splice）由站点 payload 的
`(0, 0)` 与 Sema 的 `zCallCleanupBody`／`attachZCallCleanup` 共同维持；`z_defer_depth` 把
“clone 的 live set 一定在站点作用域内”变成 AstGen 的本地判据。
取消清理的完整分层（ZIR tag、产物类别、执行门控与 `|err|` 捕获语义）见 `docs/glossary.md` 的
“cancel cleanup”条与 `docs/z-spec.md` §5.5。

## 8. 实践含义

- 清理逻辑要复用就写成一次函数调用；不要把大段代码直接写在 errdefer 里——它会在每个错误出口
  复制一份。
- 返回的就是被调函数的错误联合时，写 `return f()`；`try` 留给“成功值还要用”或返回类型不同的
  场合。两者都只测一次，但 `try` 多一次拆包/回包。
- 热路径上不要为了“看起来更显式”把 `return f()` 改写成 `return try f()`。
- `errdefer @panic(...)` 会让所在 `try` 的错误臂变成 cold，适合真正不可恢复的分支；反过来，
  普通的 `try` 错误臂只是 `unlikely`，不是“零成本”。

## 9. 复现

探针落在 `work/tmp/scratch/`（不入库）；两个源文件按下面原样写入即可重建同一组读数。
cache 目录用仓库内的默认对，不落到 `~/.cache/zig`：

```sh
cd "$(git rev-parse --show-toplevel)"
export ZIG_LOCAL_CACHE_DIR=work/cache/local ZIG_GLOBAL_CACHE_DIR=work/cache/global
D=work/tmp/scratch/defer-probe
mkdir -p "$D"

# 复制份数：未优化 IR、优化后 IR、目标文件三种读数一起出。
./zig build-obj -OReleaseFast \
  --verbose-llvm-ir="$D/many.pre.ll" \
  -femit-llvm-ir="$D/many.opt.ll" \
  -femit-bin="$D/many.o" "$D/many.zig"
nm -S "$D/many.o" | grep -E 'many\.(many|loopbreak|many_noerrdefer)'
grep -cE 'add i32 [^,]+, 100' "$D/many.pre.ll"   # 5：4 个 error 返回 + 1 个 try 臂
grep -cE 'add i32 [^,]+, 303' "$D/many.opt.ll"   # 5：3 条 +%= 折成 100+101+102
objdump -d --no-show-raw-insn "$D/many.o" | sed -n '/<many.many>:/,/^$/p'

# return f() 与 return try f() 的形态对比。
./zig build-obj -OReleaseFast \
  --verbose-llvm-ir="$D/ret.pre.ll" \
  -femit-llvm-ir="$D/ret.opt.ll" \
  -femit-bin="$D/ret.o" "$D/ret-tail2.zig"
nm -S "$D/ret.o" | grep -E 'direct|viatry'
objdump -d --no-show-raw-insn "$D/ret.o" | sed -n '/<ret-tail2.direct_errd>:/,/^$/p'
```

`many.zig`：

```zig
var cleaned: u32 = 0;

noinline fn many(a: u32, b: anyerror!u32) !u32 {
    errdefer {
        cleaned +%= 100;
        cleaned +%= 101;
        cleaned +%= 102;
    }
    if (a == 1) return error.A;
    if (a == 2) return error.B;
    if (a == 3) return error.C;
    if (a == 4) return error.D;
    const v = try b;
    cleaned +%= v;
    return v;
}

noinline fn loopbreak(n: u32) anyerror!u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        errdefer {
            cleaned +%= 7;
        }
        if (i == 2) break;
        if (i == 9) return error.X;
    }
    return i;
}

noinline fn many_noerrdefer(a: u32, b: anyerror!u32) !u32 {
    if (a == 1) return error.A;
    if (a == 2) return error.B;
    if (a == 3) return error.C;
    if (a == 4) return error.D;
    const v = try b;
    cleaned +%= v;
    return v;
}

var sink: u32 = 0;

pub fn main() void {
    const n: u32 = @intCast(@as(u16, @truncate(@intFromPtr(&cleaned))));
    sink +%= many(n, n +% 1) catch 0;
    sink +%= many_noerrdefer(n, n +% 1) catch 0;
    sink +%= loopbreak(n) catch 0;
}
```

`ret-tail2.zig`：

```zig
var cleaned: u32 = 0;
const Big = struct { a: u64, b: u64, c: u64 };

noinline fn leaf(x: u32) anyerror!u32 {
    return x;
}
noinline fn leaf_big(x: Big) anyerror!Big {
    return x;
}
noinline fn direct(x: u32) anyerror!u32 {
    return leaf(x);
}
noinline fn viatry(x: u32) anyerror!u32 {
    return try leaf(x);
}
noinline fn direct_errd(x: u32) anyerror!u32 {
    errdefer cleaned +%= 1;
    return leaf(x);
}
noinline fn viatry_errd(x: u32) anyerror!u32 {
    errdefer cleaned +%= 1;
    return try leaf(x);
}
noinline fn direct_big(b: Big) anyerror!Big {
    return leaf_big(b);
}
noinline fn viatry_big(b: Big) anyerror!Big {
    return try leaf_big(b);
}

var sink: u32 = 0;

pub fn main() void {
    const n: u32 = @intCast(@as(u16, @truncate(@intFromPtr(&cleaned))));
    const b = Big{ .a = n, .b = n + 1, .c = n + 2 };
    sink +%= direct(n) catch 0xAA;
    sink +%= viatry(n) catch 0xBB;
    sink +%= direct_errd(n) catch 0xCC;
    sink +%= viatry_errd(n) catch 0xDD;
    sink +%= @truncate((direct_big(b) catch Big{ .a = 0xEE, .b = 0, .c = 0 }).a);
    sink +%= @truncate((viatry_big(b) catch Big{ .a = 0xFF, .b = 0, .c = 0 }).a);
}
```

§5.3 的读数用 `ret-tail2.zig`；§5.2 的份数与 164/105 B 用 `many.zig`。同一份源码在同一编译器
指纹下可重建同一组读数。
