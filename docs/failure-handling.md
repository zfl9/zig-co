# 失败处理：拒绝通道、诊断与返回约定

> 起因：审计 #6（拒绝原因表）与 #18（返回约定）。计数在 `work/zig-src/src/z_lower.zig` 上于
> 2026-09-22 重测（扁平发射器收尾后：`.rejected` 调查联合通道与 `todo` 缺口通道都已退役，最后
> 5 个 `unreachable` 站点改成 `gateFail`）；下面的规则对本 pass 的新代码有约束力。
> 伴生档：`archive/2026-09-10-marker-lifecycle.md` —— plant 流水线时代的伪指令状态机与排障；
> 那份记录保留当时的叫法，因为冻结快照引的是当时的代码。

## 拒绝通道：什么情况用哪个机制

| 机制 | 处数 | 含义 | 位置 |
|---|---|---|---|
| `return false` | 171 | 常规的形状不匹配：这个输入不收。不改任何东西（可回滚），调用方回退或向上传。 | 调查门 ＋ 装配门（append 之前） |
| `declineMark(reason)` | 7 | 回退路径已经改过 AIR（跑了展开，或体重写过）时，记下第一个原因。声明处的报告读它；改过之后只给一个裸 `false`，原因就丢了。 | append 之后的拒绝路径 |
| `assertAlways(ok, why)` | 18 | 本 pass 自己要守的内部法规，常开断言（调查里的伪指令位置、体句柄）。失败 = 编译器 bug，与输入形状无关。 | 就地，紧挨着那条法规 |
| `assert*` | 8 | 对本 pass 自己的产出做事后自检（快照 ＋ 回滚套件：3 个函数，`assertLowered` ×1 / `assertChildren` ×3 / `assertEmitOrder` ×4 个调用点）。失败 = 编译器 bug，与输入形状无关。 | 改写之后、Liveness 之前 |
| `gateFail(why)` | 18 | 改写之后的 fail-fast，用于**门已经保证不可能**的情况。也用在必须有值的表达式位置（`orelse`、`catch`、`else =>`）。每个站点都点名被违反的法规。绝不用于拒绝输入。经 `ice` panic。 | 门之后的装配 |
| `ice(fmt, args)` | 14 | 内部不变量被破坏：编译器对自己程序的陈述互相矛盾，用户写什么都造成不了它。带着被违反的事实 panic。 | 任意位置 |
| `unreachable` | 0 | **本 pass 禁用**：release 构建里是未定义行为（见下文那一节）。2026-09-12 清掉 29 处，最后 5 处漏网的在 2026-09-22 补完。 | — |

处数是 2026-10-20 的调用点数（重新数时一个函数定义算一处）：

```
grep -o 'return false;\|assertAlways(\|gateFail(\|ice(\|assertLowered(\|assertChildren(\|assertEmitOrder(' work/zig-src/src/z_lower.zig | sort | uniq -c
```

决策顺序：谓词不匹配 → `false`；改过之后才拒 → `declineMark` 加具名报告；自产出的不变量 →
`assert*`（必须有值时用 `gateFail`）；内部不变量或门已保证不可能 → `ice`/`gateFail`。
某个检查该落哪一档，由下面那张分桶表决定。门上的那些 `return false` 是有探针覆盖的 spec 条款，
永远不为了省行数删掉。

已退役，没有活调用方＋下文一条诊断记录就别重新引入：`return .rejected`（`PlantSurveyOutcome`
调查联合通道，随 `plantSurveyShape` 一起死的）和 `todo(cond, why)`（"收进来但还没实现"的缺口
日志；扁平发射器收尾后零调用方，helper 已于 2026-09-22 删除）。

## 进程内失败：按"谁能修"分类

裁定（用户，2026-10-20）：按**谁能修**分档，不按检查坐在哪里分；每写一个新检查就把档位定下来，
不要每次重新推。

| 档 | 判据：这个检查失败时，用户能改什么？ | 机制 |
|---|---|---|
| 用户可写的形状 | 改他的程序。从源码够得着，即便答案是"还不支持"。 | `return false`（append 前，无改动），或 `declineMark(reason)` 加声明处的具名报告。定位诊断，绝不静默。 |
| 编译器自检 | 什么都改不了：pass 在拿自己刚写出来的体对照自己的法规。 | 快照＋回滚套件（`assertLowered`/`assertChildren`/`assertEmitOrder`：还原本体重、记 `zassert … rollback`、在声明处拒绝 `emit_shape`），必须有值时用 `gateFail`。 |
| 内部不变量 | 什么都改不了，而且跟用户的程序无关：编译器的两层对编译器自己造的程序说法不一致，或某步登记和数据模型写的法规冲突。 | `ice()`：带着被违反的事实 panic。这里"优雅拒绝"会把排查引向用户的程序，而它不可能是原因。 |

`gateFail` 经 `ice` panic（"gate-guaranteed invariant violated: …"），所以响的那一族是 `ice` 和
`gateFail`。`assert*` 三件套**故意不 panic**：回滚已经把体还原，定位报告仍然拿得到，而且一个坏
体不会把整个编译的其余部分藏起来。其余所有出口都是拒绝。

现成的例子：一个体同时含源级 `z_call` 和 `@yield`（前端只放行其中之一）→ `ice`；`z_spawn`
少了配对的 `z_call` → `ice`；Task 头偏离发射器编码的版式常量（字段移位、类型变了、state 变体
重排）→ `ice`，因为这个头类型来自编译器自己的 `lib/std/ztask.zig`；z_fn 降完却没有快照 →
`ice`；零宽度的 switch 操作数 → 具名拒绝（`body-walk-loop-switch-zero-width`）；事后验证失败 →
`zassert … rollback` 加 `emit_shape`。

两条推论。一，检查不为了报文好看就换档：混用形状那条守卫早期是路由条件，路由并成两相之后它是
`ice`。二，`ice` 的报文要点名两个互相矛盾的事实，绝不只写 "unreachable"（下文直接禁用）。

## 借用纪律：AIR 表 append 会搬家

本 pass 边读 AIR 表边改它，表一长就重新分配，所以 append 之前借出来的体切片在 append 之后就是
悬垂的（三起事故：`writeBodyAt` 的 0xAA、`expandSpawnOne` v6、region 成员在 ReleaseFast 下静默
降级；硬化在 `08045ff8`）。下面的规则对新代码有约束力：

- 体一律经 `BodyRef`（偏移句柄，`get()` 每次重读都从活表重新推基址）或 `BodyCursor`（循环形态，
  `next()` 每步重推）持有。**绝不**把体切片绑住再跨过可能 append 的代码。句柄活过回滚时
  `ice("stale body handle")` 绊线在所有构建模式下都会响。
- 从走查里把体交出去的 helper 返回 `BodyRef`，不返回 `[]const Air.Inst.Index`：调用方把那个切片
  绑过自己的 append，正是句柄要防的那个 bug（`surveyBodyRef` 的形状）。
- 所在函数可能 append 时，指令表按 `tagOf`/`dataOf` 每次现读，不要绑 `.items(.tag)`／
  `.items(.data)` 切片。两张表是独立的：`addExtra` 只搬 `air_extra`，`writer.` 的追加搬
  `air_instructions`（通常也搬 `air_extra`）。
- 两个切片原语（`bodyOf`、`BodyRef.get`）只准立即用；结果不要绑过一条可能 append 的语句。
- `work/tools/audit-borrows.py`（七条具名借用规则）是门，不是风格建议；动过体的遍历之后就跑一遍
  `work/zig-src/src/z_lower.zig`。`slice_return`／`carrier_slice` 两种写法都拒：把借用当裸切片
  返回，或者包在载体类型里（一个别名，或一个结构体字段）。

## fail-fast 原语与编译器的构建模式

pass 的安全网不能取决于编译器自己是怎么构建的，所以这几个原语在设计上就与构建模式无关：

- `ice(fmt, args)` —— 无条件的内部编译器错误 panic（`std.debug.panic`），用于"足以证明降级表被
  读错了"的状态。
- `gateFail(why)` —— `noreturn` 包装，用于门已保证不可能的情况；可以用在有值的位置。命中它意味着
  门有 bug，或者输入不是调查过的那个形状。
- `assertAlways(ok, why)` —— 语句位置的不变量断言；`std.debug.assert` 在关掉运行时安全后会被编译
  掉，然后顺着内存里碰巧的内容往下跑 —— 那是静默的错编，不是报告。

所以本 pass **禁用 `unreachable`**（2026-09-12：改掉 29 处；2026-09-22：最后 5 处漏网的也改完）：
编译器一旦带优化构建，它就是未定义行为，守卫可以被优化掉，然后拿着垃圾继续执行。AIR 绊线
（`verifyLoweredAir`）现在也在所有构建模式下跑；只有它那条"仅诊断"的分配失败路径会提前返回。

构建模式：`work/build.sh` 把 stage3 钉在 Debug（`-DZIG_STAGE3_OPTIMIZE=Debug`），因为 release
编译器会把自己的 panic 变成无法归属的 SIGSEGV 并剥掉符号，崩了也不知道崩在哪。**被编译程序**的
优化级别（`ZIG_CO_ZFLAGS=-OReleaseFast`）跟上面这些无关：pass 跑在编译器进程里，不在目标里。

## 诊断：哪些日志行必须保留

每一条诊断行都是跟"以后来 grep 它的人"的契约，所以这个集合是封闭的，每个成员都有写明用途。
要加一行，就得同时把它加进这张表。

怎么看：`log.debug` 需要开 scope 过滤，Debug 构建本身**不**代表就会打 —— 调用时加
`--debug-log z_lower`，或者全量跑时用 `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh`。
普通调用下 grep 什么都拿不到，看起来和"这行根本不存在"一模一样（有人为此绕过一次弯路：
`alloc promotion` 是按需提升唯一的观测口，过滤没开就像机制没干活）。

长期保留（`log.debug`，靠环境变量开）：

- `decline step=<site>` —— 每个拒绝站点一个标签，用名字不用编号。普查靠数这些行，而一个新加的
  拒绝如果没有标签，正是静默拒绝藏起来的方式。标签会有歧义的站点带后缀
  （`step=body-walk-<shape>`、`step=emit-verify-<kind>`、`step=station-<kind>`、`step=yield-<kind>`）。
- `plan func=...` 与 `emit func=...` —— 每个 z_fn 体各一行，在过滤日志里把一个函数的降级过程括起来。
- `func {} is_z_fn=... pseudos call=... spawn=... yield=... resume=... cancel=... task=...` ——
  每函数伪指令普查；残留伪指令逃到后端时，这是第一刀。
- `survey: func=... bodies=... yields=... in_loopbody=... complete=... reason=...` —— 每函数的调查
  结论（体/挂起点数、是否 loop body、完整性及其原因）。
- `frame bytes: pc= params= locals= spills= child= total= ...` —— 帧字节普查
  （`work/tools/frame-bytes-census.py` 按这个确切形状解析，连组名一起）。
- `frame padding: pc= params= locals= spills= child= tail=...` —— 每个分组的 padding。
- `local promotion: defs=... slots=... frame_fields=... bytes=... max_slot=...` —— 每个落成的帧上，
  申请过 local 槽的值（站结果、值容器、alloc、resume 值、loop-switch 操作数）对上了实际拿到槽的
  数量，外加该帧自己的 local 字段数、字节与最大槽号。`frame_fields` 必须等于 `slots`：在计数档位
  之外塞进去的槽，否则会读成"全覆盖"。`bytes - max_slot` 给出槽位复用最多还能省多少的上界。
  `work/tools/frame-bytes-census.py` 聚合这行，两处对不上就退出。
- `spill promotion: defs=... slots=...` —— 每个落成的帧上，发射顺序提供了多少个寄存器值定义、其中
  多少个需要帧槽；差额就是线性测试留在寄存器里的那些。`work/tools/frame-bytes-census.py` 聚合
  比率。这行记在**落槽**的地方，不记在分析跑的地方：计划重建会用同样的集合重跑一遍分析，记在那里
  会把同一个体数两次。
- `station delivery: direct=... stack=... frame=...` / `value block slot: stack=... frame=...` /
  `yield slot: direct=... frame=...` —— 投递阶梯普查
  （`work/tools/check-delivery-ladder.py` 解析这些形状）。
- `carried: kind=... user=... anchor=...` —— 跨站载体普查（`work/tools/check-carrier-reach.py`；
  `frame-bytes-census.py` 也读它）。
- `alloc demote: reason=...` / `alloc demote also: ...` / `alloc no segment: ...` /
  `alloc promotion: ...` / `note=store-of-alloc ...` —— 降级、段、提升三种分析要 grep 的分类行
  （记录在 `docs/sessions/2026-09-18-c1-alloc-census.md` 与帧字节/ROI 文档里；帧字节那行是唯一
  有自己工具的）。`reason=` 就是判断"某个保守选择是真缺口还是冗余"时用的分类，所以这些名字是分析
  的一部分，不是装饰。
- `verify-store air=... air_len=... ptr=... value=...` —— emit-verify 里的 store 落位记录：交给操作数
  检查的那个形状（小的 AIR index 是源指令，计划期一体长之外的是合成材料）。
- `operand audit: ...` —— 按需的第二意见审计（`ZIG_CO_AUDIT_AIR_OPERANDS`，门
  `work/tools/check-operand-audit.py`）：渲染进度、无分歧完成、提前停止。
- `zassert: ...` —— 自检失败（悬垂操作数、残留伪指令、发射顺序）。只有不变量真的破了才打。
- `zassert z_fn rollback func=...` —— 回滚通知：z_fn 的体收了输入但事后验证失败，于是快照被还原
  （体回到落笔前的形态）。每个 z_fn 体一行：pass 把展开和降级当两相跑，不是两条路由，所以没有
  路由之分可以命名。
- 条件行：`pseudo residue: ...`、`spawn skip: <reason>`、`resume decode-fail`、
  `resume inner-fail`。残留那行在它那条**本来就失败**的分支上也保持 `log.debug`
  （`... (already failing)`）：那条分支之所以跑，是因为用户的错误已经记下，常开通道会在旁边添一条
  编译器形状的行。

常开的失败信号（`log.err`，绝不靠环境变量）：

- `operand walk missed a reference: ...` / `operand audit: ...` —— 审计的失败信号（渲染了但没上报的
  引用、打印器与走查的分歧、审计期间 AIR 被搬动）。命中了就让门失败。**不要**在没有门盯着的情况下
  加 `log.err` 行。

已退役：`cfg split: TODO ...` —— 随 `todo` 缺口 helper 一起死的（2026-09-22）；只有出现活调用方
才重新引入。

不保留：排查时临时加的探针。探针回答了它的问题之后，结论进 `docs/`、探针删掉；值得留的东西就并进
上面那张表，同时把契约（形状与消费者）写下来。

## 返回约定

- `bool`：true = 收了/降了；false = 干净拒绝（只在 append 之前可以无改动；过了改写点就用
  `gateFail`，不要用 false）。
- `?T`：可选查找；null = 没有，永远不表示出错（识别器、槽位）。
- `Zcu.SemaError!T` / `!?T`：可失败（＋可选）；错误是 OOM/append/intern 失败，绝不是形状不匹配
  （形状走 false/null）。
- `!bool`：可失败谓词。
- `void` / `!void`：过程（不可失败/可失败）。
- `*Of` 识别器：把站点结构快照下来，或返回 null；调查期间不改写 AIR（改写只发生在装配阶段）。
