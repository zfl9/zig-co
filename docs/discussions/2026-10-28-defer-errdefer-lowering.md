# defer 与 errdefer 的 lowering：站点选择、展开形态与运行时开销

> **落档（2026-10-28）**：只读调研。读的是本仓 fork 的 AstGen / Sema 实现，加 `./zig` 实测的
> LLVM IR 与汇编；**未改任何源码**。本文只作参考，不作判据。
>
> **基线**：源码 HEAD `cdaf3f97`，stage3 指纹
> `0.15.2+ztask.499ea564a5dc87b423d26f066d7abf9e5f634c1551fd34c7ccadfac2d7f4a94c`。
> 机器 WSL2 / x86-64，编译命令 `./zig build-obj -OReleaseFast --verbose-llvm-ir`（LLVM 后端）。
> 探针源码见 §9；数字是这一版的读数，重测就整段换掉。

## 1. 结论

1. **收集在前端，展开在 Sema**。AstGen 把 defer/errdefer 的 body 编译**一份**存进 `extra`，
   声明处不发指令；每个退出点只发一条引用这段 body 的指令（`.@"defer"` / `.defer_err_code`），
   Sema 在那个点把同一段 body 重新分析进当前 AIR block。所以“在哪些点展开”是 AstGen 的决定，
   “展开成什么”由 Sema 的分析给出。
2. **errdefer 的“条件”是编译期的**。退出点按种类被静态分成“不带错误 defer / 带错误 defer”，
   不存在运行时的 flag、计数或清理链表。
3. **唯一的运行时判断**是 `return <错误联合表达式>` 且该 scope 里有活 errdefer 时的一次 tag test。
   `try` 上的 tag test 是 `try` 自己的语义（要先取出 payload），不能记在 errdefer 账上。
4. **代价是代码尺寸**：body 在每个“能把错误带出函数”的站点各复制一份。错误路径本身与手写代码
   同形——没有 unwind 表、landing pad、per-frame 记录。
5. **`return f()` 不比 `return try f()` 慢**。两者在该测的站点都只测一次，但 `try` 还要拆包再回包；
   没有 errdefer 时 `return f()` 一次都不测（§5.3）。

## 2. 三个阶段

### 2.1 收集：AstGen 只存一份 body

`AstGen.deferStmt`（`lib/std/zig/AstGen.zig`）做三件事：

1. 用 `gz.makeSubBlock(scope)` 把 body 编译进 `extra`，末尾补一条 `break_inline`，让分析器走完
   body 后回到站点，而不是继续读后面的指令；
2. 在 scope 链上挂一个 `Scope.Defer`，只存 `{parent, index, len, remapped_err_code}`，tag 为
   `defer_normal` 或 `defer_error`；
3. **不发任何指令**——没有栈槽、没有“已注册”标志。

`errdefer |e|` 的捕获不存值：body 里插一条 `value_placeholder` 指令，`remapped_err_code` 记下它的
指令下标，等站点展开时再绑（§2.3）。

defer 体内禁 `return` 和 `try`（`any_defer_node`）；本仓另外禁 `@yield` 与 `z_call`
（`z_defer_depth`，见 §7）。未使用的局部变量由 `deferStmt` 里的 `checkUsed` 当场报告。

### 2.2 选择：`genDefers` 按退出点种类挑 defer

退出点统一调用 `genDefers(gz, outer_scope, inner_scope, which_ones)`：从当前 scope 往外走到
`outer_scope`，沿途每个活着的 defer 发一条指令。`which_ones` 只有三种取值，调用点自己选：

| 退出点 | `which_ones` | errdefer 是否进代码 |
|---|---|---|
| 块自然结束 | `.normal_only` | 否 |
| `break` / `continue` | `.normal_only` | 否 |
| `return;`（无操作数） | `.normal_only` | 否 |
| `return <静态不可能出错的表达式>` | `.normal_only` | 否 |
| `return <错误联合表达式>`，但站点没有活 errdefer | `.normal_only` | 否（连 test 都不发） |
| `return error.Foo` | 无捕获 `.both_sans_err`；有捕获 `.both` | 是 |
| `return <静态必错的表达式>` | `.both` | 是 |
| `return <可能是错误联合的表达式>`，站点有 errdefer | `.both` / `.both_sans_err`（else 臂） | 是，带 tag test |
| `try x` 的错误臂 | `.both` | 是 |

“静态可能出错”由 `nodeMayEvalToError` 做语法级分类：`error_value` 是 `.always`；调用、标识符、
`if`/`while`/`switch` 等是 `.maybe`；字面量、算术运算等是 `.never`。

普通 defer 在正常退出与错误退出**都**展开；errdefer 只在错误退出的分支里出现。顺序由 scope
链天然给出：**内层先，同一 scope 内按声明逆序**。错误路径上普通 defer 与 errdefer 混在同一
序列里按同一规则执行——`errdefer A; defer B;` 出错时先 B 后 A。

### 2.3 展开：Sema 在每个站点重新分析一遍

`Sema.zig` 的分派点里，`.@"defer"` 取 `bodySlice(index, len)` 后直接
`analyzeBodyInner(block, defer_body)`——body 被分析进**当前** block，不是新的 AIR 块；分析结果
就是站点处的一段指令。`.defer_err_code` 多两步：先 `resolveInst` 取出本站点的错误值，再
`map.putAssumeCapacity(remapped_err_code, err_code)` 把占位符绑上去，然后同样分析 body。

由此得到两条可观察的性质：

- 同一段 body 服务任意多个站点，捕获变量在每个站点重新绑定，ZIR 里只有一份；
- AIR 与机器码里是每个站点一份——这是“复制”而不是“跳转到共享清理例程”。

### 2.4 `outer_scope` 决定走到哪一层

- **块自然结束**：`blockExpr` 传父 scope，于是只结算本 block 的 defer（内层 block 结束的时候
  已经各自结算过，链上不会剩下别的层）。
- **`break :blk` / `continue`**：`breakExpr` / `continueExpr` 找到目标 block 后，传给 `genDefers`
  的 `outer_scope` 是**目标 block 的 parent**。所以从嵌套块里跳出时，被跳过的每一层的 defer 都会
  执行，包括目标 block 自己的 defer。
- **`return`**：`defer_outer = &astgen.fn_block.?.base`，覆盖到函数体的所有层。

换句话说：**退出点结算的是“从退出点回到目标 scope 之间”的每一层**，而不是只有一个 block。

## 3. errdefer 的站点集合

生成 errdefer 的 `genDefers` 调用只有四类站点，本质都是“把一个错误值变成 `ret`”：

1. `return error.Foo` —— 错误码就是字面量；
2. `return <静态必错的表达式>` —— 错误值已取出；
3. `return <可能是错误联合的表达式>` —— 在 `ret_is_non_err` 分出的 else 臂里；
4. `try x` 的错误臂 —— AstGen 在 `tryExpr` 里生成 `err_union_code` + defers + `ret`。

所以语言层面其实只有一种错误出口：**`return`（`try` 是它的语法糖形式）**。`catch |e| return e`
属于第 2 类，不是第三类构造。以下都不跑 errdefer，因为它们不是函数错误出口：

- 块结束、`break`、`continue`；
- `break :blk error.X` —— 带错误值退出的是 block，不是函数；
- `noreturn` 调用、`@panic`、`unreachable`；
- 本仓的 cancel-drain（`z_defer_drain`）—— 取消不是错误返回，只克隆普通 defer（§7）。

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
  `errdefer @panic(...)`），Sema 把整条 `try` 标成 `.cold`（`Air.try_cold`），审阅代码时容易
  把“冷”误读成“无开销”。
- 若 `try` 的操作数在编译期就能判定是否出错（`analyzeIsNonErrComptimeOnly`），Sema 直接走
  成功分支取 payload，或直接分析错误臂，整条分支与测试都不存在。

### 4.2 动态 `return <错误联合表达式>`：一次 tag test

`returnValue` 在“可能是错误”的分类下先看站点有没有活 errdefer：没有就 `.normal_only` + `ret`，
一次测试都不发。有就生成：

```zig
const is_non_err = try gz.addUnNode(.ret_is_non_err, result, node);
const condbr = try gz.addCondBr(.condbr, node);
// then：普通 defer + ret（非错误值）
// else：普通 defer + errdefer + ret（错误值）
```

Sema 侧 `zirRetIsNonErr` 走 `analyzeIsNonErr`：若操作数的**类型**不是错误联合，结果是编译期
`true`，`condbr` 随之折叠，只剩普通 defer + `ret`。所以这条分支真正出现的条件是两个条件同时
成立：返回值的静态类型是错误联合，且站点上有活 errdefer。

两个分支都以 `ret` 结束，所以 LLVM 常常把两个返回尾巴合成一个：错误路径变成“跳过一段清理”
的条件执行（§5.3 的 `direct_errd`）。错误值是字面量时两个返回立即数不同，合并不成立，于是每个
站点各留一份。

## 5. 实测

### 5.1 方法

- 函数一律 `noinline`，编译 `-OReleaseFast --verbose-llvm-ir`，从 stderr 取 IR；
- 结果累加进一个全局变量再读：否则优化器会证明纯函数调用无副作用，把调用删掉、随后把函数也删掉。
  这个坑在探针上真实发生过（第一版只剩带 errdefer 的变体）；
- 读三样东西：IR 里 body 的份数、目标文件里函数的大小（`nm -S`）、热路径的指令序列
  （`objdump -d`）。

### 5.2 复制份数

一个函数带 4 个 `return error.X` 与 1 个 `try`，errdefer 体是 3 条 `+%=`：

| 读数 | 值 |
|---|---|
| IR 里 body 的份数 | **5**（4 个字面量错误返回 + 1 个 `try` 臂） |
| 函数大小，有 errdefer | 164 B |
| 函数大小，去掉 errdefer | 105 B |
| 机器码里的形态 | 3 条 `+%=` 折成一条 `addl $0x12f`，但仍每站点一份 |

循环里只有一个错误出口的版本，IR 里只有 **1** 份：`break` 退出不带 errdefer，所以不复制。

### 5.3 `return f()` 与 `return try f()`（标量 `!u32`，无/有 errdefer）

| 函数 | errdefer | 热路径实际指令 | 大小 |
|---|---|---|---|
| `return f()` | 无 | `call` + 8 B load + 8 B store | **32 B** |
| `return try f()` | 无 | `call` + tag load + `test` + `jne` + 4 B load + store + tag store | 43 B |
| `return f()` | 有 | `call` + `cmp` + `je` + 8 B load + store | **45 B** |
| `return try f()` | 有 | 同上，但 tag 要进寄存器再写回；错误臂多一条 `jmp` | 51 B |
| `return f()`（24 B 结构） | 无 | `call` + 一条 32 B 拷贝 | **40 B** |
| `return try f()`（24 B 结构） | 无 | `call` + test + 16 B 拷贝 + 8 B 拷贝 + tag store | 58 B |

原因在语义：`try` 必须先 `unwrap_errunion_payload` 得到 `T`，`return` 再把 `T` 包回 `!T`
（`wrap_errunion_payload`），于是 tag 单独写一次、聚合体的拷贝被拆成两段；`return f()` 转发整块
错误联合，可以一次搬完。两者都没有变成尾调用：错误联合结果先落在临时槽再拷给调用者。

### 5.4 结论

- 声明处：0 成本。
- 成功路径：0 条额外指令；例外是 4.2 的动态返回点，一次 tag test（`cmp` + 条件跳转）。
- 错误路径：body 执行后普通 `ret`，没有运行时基础设施。
- 代码尺寸：`Σ(错误出口数 × body 大小)`。大 body 放进有很多错误返回的函数，是这套机制唯一的
  结构性代价（也是唯一值得刻意规避的写法）。
- 编译期：Sema 对每个站点重新分析 body，工作量是 `O(站点数 × body 语句数)`；ZIR 存储不重复。

## 6. 推论：没有错误出口的 errdefer 不做类型检查

站点驱动是字面意思：若 errdefer 所在的 scope 没有任何错误出口，body 永远不会进入 Sema，
于是只有 AstGen 阶段能发现的错误（未声明标识符、未使用变量）会报，类型错误不会：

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
是否需要修，属于语义决策，不在本文范围。

## 7. 本仓（z 扩展）的两处差异

- **`z_defer_depth`**：defer/errdefer 体内禁 `@yield` 和 `z_call`（清理代码不允许挂起），
  AstGen 直接报错；`z_defer_drain` 的分析依赖这条规则把“站点锚点不会移动”变成断言。
- **`z_defer_drain`**：每个 `z_call` 站点额外把**普通 defer**（`.normal_only`，errdefer 不参与，
  取消不是错误返回）克隆进取消臂。空体不生成指令、不建 Sema 表项、发射器也不会去找拼接点；
  三层的契约写在 `zEmitSiteDrain` 的注释里。

errdefer 的收集、站点选择与展开本身没有 fork 改动。fork 在 `deferStmt` 里只加了
`z_defer_depth` 计数，并把 `.@"z_call"` 归入“可能出错”的求值分类；两者都不改变上面的机制。

## 8. 实践含义

- 清理逻辑要复用就写成一次函数调用；不要把大段代码直接写在 errdefer 里——它会在每个错误出口
  复制一份。
- 返回的就是被调函数的错误联合时，写 `return f()`；`try` 留给“成功值还要用”或返回类型不同的
  场合。两者都只测一次，但 `try` 多一次拆包/回包。
- 热路径上不要为了“看起来更显式”把 `return f()` 改写成 `return try f()`。
- `errdefer @panic(...)` 会让所在 `try` 的错误臂变成 cold，适合真正不可恢复的分支；反过来，
  普通的 `try` 错误臂只是 `unlikely`，不是“零成本”。

## 9. 复现

```sh
cd /root/zig-co
Z=(./zig build-obj -OReleaseFast --cache-dir work/tmp/probe-cache
   --global-cache-dir work/tmp/probe-gcache --verbose-llvm-ir)
"${Z[@]}" work/tmp/ret-tail2.zig -femit-bin=work/tmp/ret-tail2.o 2>work/tmp/ret-tail2.ir
nm -S work/tmp/ret-tail2.o | grep -E 'direct|viatry'
objdump -d --no-show-raw-insn work/tmp/ret-tail2.o | sed -n '/<ret-tail2\.direct_errd>:/,/^$/p'

"${Z[@]}" work/tmp/errdefer-many.zig -femit-bin=work/tmp/errdefer-many.o 2>work/tmp/errdefer-many.ir
nm -S work/tmp/errdefer-many.o | grep -E 'many|loopbreak'
grep -c 'add i32 .*, 100' work/tmp/errdefer-many.ir   # errdefer body 的份数：5
grep -c 'add i32 .*, 7'   work/tmp/errdefer-many.ir   # 只有 error 出口的循环：1
```

探针源码（临时文件，随时可删；重建时原样写入即可）：

```zig
// ret-tail2.zig：return f() 与 return try f() 的形态对比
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

```zig
// errdefer-many.zig：错误出口数 = body 份数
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

§5.3 的读数用 `ret-tail2.zig`；§5.2 的份数与 164/105 B 用 `errdefer-many.zig`。两段源码就是实测
用的版本，按 §9 的命令重建可得到同一组读数。
