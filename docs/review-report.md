# Review Report（自动追加，防丢失）

> 规则（用户令 2026-09-11）：本文件是唯一可以自动写入的 review 落档文件。review 中发现的任何问题、提问、建议，不用逐次授权，直接追加到这里，避免对话中遗忘丢失。
> 工具链口径（铁律）：永远用项目内的 `./zig`（指向 `work/zig-src/build/stage3/bin/zig`），系统自带的 `zig` 视为不存在。
> 写法说明（2026-09-16）：本文件用完整中文句子记录；代码里的标识符保留英文原文；项目术语（门、站、帧、段、槽、接管等）沿用 docs 词汇表，不再另造缩写。

## 2026-09-16 — 已清空（历史内容过时）

- 原因：用户令 2026-09-16 — 09-11 那一轮全量 review（FIND-01~07 等）已经过时；期间 `z_lower.zig` 一直在做架构和实现层面的重构（语义层面没动），旧发现不再适用。
- 动作：本文件已清空，后续 review 发现重新追加在下面。

---

## 2026-09-16 — Port-friendly 排查：HEAD vs 15a2fd51（原始上游 0.15.2，不含 z_lower.zig）

> 指令：差异集是否保持移植友好、架构是否正确（核心目标）。`work/zig-src/src/z_lower.zig` 是完全新增的文件，另做专题，本节不计。

### 0) 差异集总览（不含 z_lower）

- 基线：`15a2fd51 vendor: zig 0.15.2` → `HEAD=c5f92b47`
- 范围：`git diff 15a2fd51 HEAD -- work/zig-src`，剔除 `z_lower.zig` 之后
- 统计：**37 个文件，共 +2324 行、−82 行**；差异块（hunk，按 -U0 口径数）共 207 个，其中纯新增 144 个、改动 56 个、纯删除 7 个
- 7 个纯删除块已经逐一核对过：CMakeLists 4 处（版本号转交、 responsiveness 转交、stage3 改为每次都构建等构建脚本重整）、build.zig 1 处（同上相关）、llvm.zig 1 处（两行代码上移位置，语义不变）、zig_llvm.cpp 1 处（`#else` 分支删除，断言改为常开）。**没有悄悄删掉上游逻辑的地方。**
- 文件状态：新增 1 个（`lib/std/ztask.zig`）、修改 36 个、删除 0 个——**没有删除任何上游文件**，符合“只做编译期剔除、不删文件”的铁律
- 大块集中在 Sema（27 块）、llvm（27 块）、AstGen（28 块）三处，其余文件都是 5 个以内的小块。整体是“中间大、两头小”，符合高内聚、低耦合、最小侵入的预期

#### 总表（按路径排序，`+`/`-` 为 --numstat 行数）

| # | 路径 | + | - | 变更类型 | 侵入性 | 架构正确 | 移植友好 | 小结 |
|---|------|---|---|---------|--------|----------|----------|------|
| 1 | `CMakeLists.txt` |107|21|构建脚本重写|低|✅|✅|版本号加 `+ztask` 后缀、stage3 改为每次都构建、dev 配置收到单一源头；注释写得像文档，移植时照抄即可 |
| 2 | `build.zig` |61|9|构建脚本|低|✅|✅|enable_llvm 与 dev 开关改缺省值、版本号推导逻辑；与 CMakeLists 同源 |
| 3 | `lib/std/std.zig` |2|0|导出 1 行|极低|✅|✅|导出 ztask 模块，只有一行 |
| 4 | `lib/std/ztask.zig` |64|0|**新增文件**|极低|✅|✅|用户态的 Task/Meta/ResultType/ResumeArg 加 ActorRet/spawn_alloc 模板；不依赖上游代码 |
| 5 | `lib/std/zig/tokenizer.zig` |6|0|新增 2 个关键字|极低|✅|✅|`z_call`/`z_fn` 各三处注册 |
| 6 | `lib/std/zig/Parse.zig` |19|1|语法改动 1 处加新增|低|✅|✅|z_fn 复用普通函数的语法节点，z_call 的前缀优先级有注释 |
| 7 | `lib/std/zig/Ast.zig` |8|0|节点分类 2 处|极低|✅|✅|首尾 token 登记加节点文档 |
| 8 | `lib/std/zig/Ast/Render.zig` |1|0|渲染加 1 个分支|极低|✅|✅|与 nosuspend/comptime 走同一个分支 |
| 9 | `lib/std/zig/ZonGen.zig` |2|0|防御分支 1 个|极低|✅|✅|ZON 子集里直接拒绝 |
|10 | `lib/std/zig/BuiltinFn.zig` |51|0|注册 6 个原语|极低|✅|✅|两张表都按字母序插入，resume 的引号写法前后一致 |
|11 | `lib/std/zig/Zir.zig` |85|4|枚举扩容加分类|中|✅|⚠️ 有条件|Tag 从 u8 扩到 u16、is_z_fn 标志位、8 个新 Tag、payload 定义；本身正确，但上游如果自己加 Tag 需要同步（见下文） |
|12 | `lib/std/zig/AstRlAnnotate.zig` |23|1|结果位置标注|低|✅|✅|z_call 看透包装标注，5 个原语标为无结果位置 |
|13 | `lib/std/zig/AstGen.zig` |260|5|前端主块|中|✅|✅|5 处单行改动加隔离栈、defer 深度计数、隐藏三参、6 个内建分支；注释充分 |
|14 | `src/Air.zig` |136|0|AIR 加 12 个 Tag|低|✅|✅|7 个 Sema 标记加 5 个 plant 合成标记，每个都注明了对应的上游指令 |
|15 | `src/Air/print.zig` |79|2|打印加标量兼容|低|✅|✅|9 个打印函数，select 打印接受标量 |
|16 | `src/Air/types_resolved.zig` |40|0|校验|极低|✅|✅|校验项与 Air 的 payload 定义逐一对应 |
|17 | `src/Air/Legalize.zig` |7|0|合法化直通|极低|✅|✅|12 个标记直接通过 |
|18 | `src/Air/Liveness.zig` |6|0|活性分析开关|极低|✅|✅|一个多标签块，LLVM 专属路径跳过活性分析 |
|19 | `src/Air/Liveness/Verify.zig` |3|0|校验开关|极低|✅|✅|同上 |
|20 | `src/InternPool.zig` |17|1|类型 key 加位|低|✅|✅|is_z_fn 进入函数类型 key，双键去重正确 |
|21 | `src/Type.zig` |9|0|谓词函数|极低|✅|✅|先判断类型再读字段，防止错读 |
|22 | `src/Zcu.zig` |36|0|状态表|低|✅|✅|5 张边表加 1 个缓存，锁与释放齐全 |
|23 | `src/Zcu/PerThread.zig` |37|2|缝合点|低|✅|✅|PerThread 与 z_lower 的钩子，前置条件注释正确 |
|24 | `src/Sema.zig` |865|5|语义核心|中|✅|✅|5 处单行改动，其余是新增函数与类型；Sema 只打标、不展开；截断区间与双重检查都有注释 |
|25 | `src/Compilation/Config.zig` |15|0|配置强制|低|✅|✅|强制开 LLVM/LLD（特殊目标回退老路） |
|26 | `src/dev.zig` |38|0|功能矩阵|低|✅|✅|llvm_only 保留完整命令，其余砍掉，清单清晰 |
|27 | `src/codegen.zig` |3|1|活性开关|极低|✅|✅|加 `.stage2_llvm` 分支 |
|28 | `src/codegen/llvm.zig` |291|24|后端主块|中-高|✅|⚠️ 需动脑|15 个改动块（10 处去活性、4 处 ABI 收窄、1 处 genBody）加 7 个新增块，共 22 块，详见 §7.12 |
|29 | `src/codegen/aarch64/Select.zig` |13|0|后端防御|极低|✅|✅|与下面 4 个 arch 后端、c 后端共 6 处同构的防御分支 |
|30 | `src/arch/*CodeGen.zig`×4 |8|0|同上|极低|✅|✅|同上 |
|31 | `src/codegen/c.zig` |2|0|同上|极低|✅|✅|同上 |
|32 | `src/main.zig` |6|2|命令行容忍|极低|✅|✅|`-fno-llvm/-fno-lld` 改为忽略，注释指向 Config |
|33 | `src/print_zir.zig` |22|0|打印|极低|✅|✅|z_call 复用普通调用的打印，加 5 个标记打印 |
|34 | `src/zig_llvm.cpp` |2|4|断言常开|极低|✅|✅|断言开关只管两处 verifier |

> 注：瘦身之后只有 LLVM 后端是活的，其余后端加的防御分支属于“编译期不可达”代码，不会漏网。

### 1) 架构正确性判定：✅ 正确

- **分层清晰**：流水线是 `tokenizer → Parse → Ast → Zir → AstGen → Sema（打标）→ Air（标记）→ z_lower（展开）→ llvm（发射）`。Sema 阶段“只打标、不改变形状”，展开全部留给 `z_lower`——这个边界在代码里有显式注释（进入 `z_lower` 的三个前置条件：Sema 还活着、AIR 已定稿、Liveness 还没开始）。
- **标记语义自洽**：8 个 ZIR 标记（z_call 等）对应到 12 个 AIR 标记（7 个 Sema 标记加 5 个 plant 合成标记），payload 布局、字段选型（ty_pl/ty_op/pl_op）、类型查询与必降表、校验分类全部对齐，没有孤儿标记。
- **类型系统闭环**：`Zir.FuncFancy.is_z_fn`（借用备用位）→ `InternPool.FuncType.is_z_fn`（双键）→ `Type.isZFn` → `Zcu` 边表 → `Sema` 把返回类型重写为 `ActorRet`，去重和兼容都正确（z_fn 和普通函数互斥，有顶层门禁拦着）。
- **后端隔离**：`codegen.zig`、`Legalize`、`Liveness`、`Verify` 的防御分支，和 `llvm.zig` 里对空 Liveness 的容忍，形成闭环，属于已经定案的“LLVM 专属路径跳过活性分析”方案，没有分支死亡的风险。

### 2) 移植友好度判定：✅ 友好（1 处需要动脑，1 处有条件）

**友好的原因**：
- **没有删除文件**，**新增的 1 个文件**（`ztask.zig`）零耦合，可以整体向前搬运。
- **36 个修改文件里 30 多个都是“纯新增段、单行门禁、分类表加分支”**，diff 全带 `// z-pass` 段注，用 `git grep z-pass|isZFn|z_` 就能抽出补丁。
- **关键改动可逆**：`Zir.Tag` 从 u8 扩到 u16 留了移植说明（上游如果自己扩容可以 revert）；`z_hidden_param_count=3` 在四处同名定义（AstGen 拥有，其他三处引用），虽然靠人工同步，但语义单点、量小。
- **构建脚本和语义零耦合**：`CMakeLists`/`build.zig` 的改动全是版本、缓存、单一源头的事，移植时先搬语义再搬构建，互不阻塞。

**唯二需要注意的地方**：

1. **`Zir.Tag 扩到 u16`（有条件友好）** — 上游如果新增 Tag 把 u8 填满，会和本分支同向扩容，冲突可以自动合并；上游如果保持 u8，本分支的 u16 要保留（移植时保留扩宽），不影响语义，只是指令编号空间变大了。

2. **`src/codegen/llvm.zig` 的 `genBody` 共享路径（唯一需要动脑的地方，最高优先级）** — 12 个终结符分支（上游 9 个：ret、ret_safe、ret_load、cond_br、switch_br、loop_switch_br、loop、trap、unreach；新增 3 个 z_*），原来发射完直接 return，现在改为：如果同一函数体后面还有指令就继续、没有就返回。这样 `z_lower` 种植在后面的 `z_label` 才能被发射出去。这个块和上游的 `genBody` 处在同一个主循环里，合并时需要人工确认 `continue` 的语义（代码里配了 V55 同构注释）。其余 21 个块都是隔离段或防御分支，容易合并。

### 3) 侵入性分级（按行数和耦合度）

- **极低（10 行以内，纯新增或单个分支）**：`std.zig`、`Ast/Render`、`ZonGen`、`Ast`、`tokenizer`、`Liveness` 系列、`Legalize`、`Type`、c 与 arch 后端、`main`、`zig_llvm.cpp` 等 18 个文件——可以直接整体搬运。
- **低（10–100 行，分类表、打印、状态表）**：`Zir`、`Air`、`print`、`types_resolved`、`InternPool`、`Zcu`、`PerThread`、`Config`、`dev`、`BuiltinFn`、`AstRlAnnotate`、`Parse` 等 12 个文件——多是在 `isNoReturn`、`isAlwaysVoid`、`data_field_map` 四处同步加分支，漏加会在编译期直接报错，容易发现。
- **中（100 行以上，语义主体）**：`AstGen 260`、`Sema 865`、`llvm 291`——集中度高，但 `Sema` 的 5 处改动全是单行容纳（`resolveValue` 放宽、`call_tag`、参数个数检查、函数类型 key、naked 函数），`AstGen` 的 5 处改动也全是单行容纳，其余是新函数和新类型，**没有改上游的控制流主干**。

### 4) 逐文件改动内容（精要）

- **前端 6 个文件**：`tokenizer` 加 2 个关键字；`Parse` 里 z_fn 复用普通函数节点、z_call 前缀优先级；`Ast` 首尾 token；`Render` 前缀同分支；`ZonGen` 防御；`std.zig` 导出。——都是固定模式的改动，没有风险。
- **注册表 3 个文件**：`BuiltinFn` 登记 6 个原语；`Zir` 加 8 个 Tag、扩宽、is_z_fn 位、payload、4 张分类表；`AstRlAnnotate` 看透标注。——分类表加得齐全是亮点。
- **AstGen**：函数隔离栈、defer 深度计数、`fnDecl` 四条禁令、隐藏三参手工合成、尾部分类检查、6 个内建分支、`zCallExpr`。——职责边界注释清晰（Sema 侧先拒绝）。
- **Sema**：`zEvalGenericRetTy`（和 analyzeCall 手工同步，spec 要求）加 `zRecordUserRetTy`、`zCalleeUserRetTy`、`getZTaskInfo`、`zGuardRuntime`、5 个 `zirZ*` 发射器、`zirZCall` 隐藏参双检、`zirZSpawn` 分配链、`CallOperation`、`trailing_undefs`、互斥顶门。——改动最深，但也最规范。
- **AIR 6 个文件**：`Air.zig` 的 12 个 Tag 每个都注明了对应的上游指令（label、label_addr、indirect_jump、br、cond_br）；`print` 加 9 个打印函数和标量兼容；`types_resolved` 逐一对齐；`Legalize`、`Liveness`、`Verify` 都是防御分支。
- **类型和状态 4 个文件**：`InternPool`、`Type`、`Zcu`、`PerThread` 都是“标志位、表、谓词”增量，`Zcu` 的锁和释放闭环已经审计过。
- **后端 9 个文件**：`llvm` 有 10 处去活性（空 Liveness 容忍、`fgIsUnused`、`canElideLoad`）、4 处 ABI 收窄（调试参数起点、参数迭代器起点、两处 result 指针判空）、1 处 genBody、7 处新增（标签块懒创建等）；`codegen.zig`、arch 后端、c 后端是防御分支。
- **链接和构建 5 个文件**：`Config`、`dev`、`main`、`zig_llvm.cpp`，加 `CMakeLists`/`build.zig`（构建脚本改动，见总表第 1–2 行）。

### 5) 结论

- **移植友好**：✅ 是。差异块是“纯新增 144、改动 56、纯删除 7”的结构，改动块里绝大多数是机械合并，只有一个需要动脑（llvm 的 genBody）。**没有悄悄混入的改动**，用 grep 就能抽补丁，支持“先搬新文件和纯新增块，再处理改动块”的单向搬运顺序。
- **架构正确**：✅ 是。分层、标记、类型、校验、后端五层各自闭环，且与 spec（`docs/zpass-final.md`）同构；断言常开加 `--verbose-air` 可观测，错误路径都是响亮的。
- **建议**：移植时按本报告总表自上而下搬运，先验证 `Zir u16` 和 `llvm genBody` 两处，其余文件可以脚本化合并；`z_hidden_param_count` 四处同步建议加一条编译期相等断言（一行成本，防止漂移）。

<!-- z_lower.zig 专题待展开 -->

### 7.12 `src/codegen/llvm.zig` 详审（用户令 2026-09-16：22 个差异块逐个展开）

> 方法：纯只读静态分析（只读文件和搜索，不编译不执行）。基线是 `git diff -U3 15a2fd51 HEAD`。
> 结论先行：**15 个改动块（10 处去活性、4 处 ABI 收窄、1 处 genBody）加 7 个新增块**；去活性和 ABI 全部机械隔离，对上游零行为差异；
> 唯一真正的风险在 genBody 的终结符分支（最高优先级），已经收敛为“理论上可达、实践中罕见”的精确残留，外加一条可落地的收紧建议。
> 口径说明：-U3 数出来是 22 块；按 -U0 数是 27 块（13 加 13 加 1），内容相同，只是切得更碎——其中按 -U0 切出来的 1 个“纯删除”块其实是两行代码上移位置，语义不变。

#### A. 去活性 10 处改动（机械 ✅，对上游零行为差异）

去活性（deliveness）的意思：对 z 函数关闭 Liveness 死代码剪枝，没有活性信息就保守地全部发射，靠 LLVM 自己的 DCE 兜底。

- 8 处把 `liveness.isUnused(inst)` 换成 `fgIsUnused(self, inst)`（散布在 try、 switch payload、错误联合体几处）：新函数的意思是“有活性信息才判断，没有就当作有用”。普通函数的活性信息都在，和上游逐行同义；z 函数没有活性信息，就保守全发射。纯包装，没有语义分支。
- `@@-1501` 把 `.liveness = liveness.*.?` 改成 `liveness.*`：只是删掉断言，**函数签名没动**（收的还是可空值），上游合并零冲突。
- `@@-4666` 字段类型放宽为可空：类型放宽之后，所有使用点已经同步换成 `fgIsUnused` 或显式判空，没有遗漏的直接访问（搜索确认只剩 `== null` 和 `.?` 两种合法形态）。
- `@@-9736` 的 `canElideLoad` 首行加空回退：没有活性信息就不做 load 消除（只损失优化，不损失正确 ✅）；有活性信息的路加 `.?`，和上游同义。
- `@@-7983` 的 `err_ret_trace` 为空走 0 值路：**10 处里唯一带新语义的一个**——去活性之后，这条指令过去总在发射前就死掉了，trace 恒为空，现在取“0 值”这条路。上游的路（trace 非空）代码原样后移，零行为差异；z 函数这边的正确性由 spec 背书（注释里引用了）。归类：机械合并加 spec 语义，移植时照搬。
- 移植合并规则 D1：上游以后新增的任何 `liveness.isUnused`、`categorizeOperand` 使用点，一律套 `fgIsUnused` 或判空，同构处理。

#### B. ABI 收窄 4 处改动（隔离 ✅，全由 `is_z_fn` 或 `ret_ptr` 门禁管着）

- `@@-2607` 调试参数循环初值改成 `z_start`（z 函数跳过隐藏参数个数，否则为 0）：上游恒为 0，零行为差异。
- `@@-12652` 的 `iterateParamTypes` 初值从 0 改成 `z_skip`（同上）：函数原型、实参填充、调用三处消费者走同一个迭代器，自然一致，注释写明了。重构风险低（上游如果改迭代器，重贴一行初值）。
- `@@-8070/8109` 把 `directReturn = isNextRet(body_tail)` 追加 `and ret_ptr != .none`（两个错误联合体包装函数，对称两处）：上游的不变式（sret 槽恒在）下同义；z 函数体（lowering 拒收、用户错误联合体寄在 ActorRet 之下、无槽可写）回落到 alloca。注释双向写清了何时走哪条路。
- 移植合并规则 B1：这 4 处都是“门禁表达式追加”，合并时保留追加的右半部分即可。

#### C. 7 处新增（隔离 ✅）

- `@@-14` 的 `z_hidden_param_count` 引自 AstGen（单一源头，comptime_int 类型两边用都不需要类型转换）；`@@-1522` 的 `is_z_fn` 初始化加 actor 预扫（数 `.arg` 个数）；`@@-4699` 四个字段加 `@@-4785` 的 `z_label_bbs.deinit`（释放闭环 ✅）；`@@-5113` 的标记泄漏 7 个分支全走 `todo()`（响亮报错而非 unreachable ✅，信息里带 z_lower 待实现）；`@@-5989` 的 `zGetLabelBlock`（按 id 懒创建基本块）加五个发射函数（边的 incoming 计数和 Builder 内部断言配对，注释逐一标了对应的上游函数）；`@@-9544` 的 `airArg` 未定义路（用户参数段给 undef，by-ref 类型补指针形状——注释解释了因果 ✅）。
- 隐式不变式（建议级）：`z_total_args - z_hidden_param_count` 没有下溢断言。静态看是成立的：AstGen 恒贴 3 个隐藏参，extern z_fn 在前端就被拒，所以总数恒大于等于 3。但没有 `assert` 护栏，建议补一行（移植和重构时防漂移）。
- 移植合并规则 C1：新增段和上游零交叠，直接保留。

#### D. genBody 终结符分支（最高优先级，唯一的共享路径 ⚠️，已收敛为精确残留加收紧建议）

- 改动：上游 9 个终结符分支（ret、ret_safe、ret_load、cond_br、switch_br、loop_switch_br、loop、trap、unreach）加新增 3 个 z_* 分支，原来发射完直接 return，现在改为“发射后如果同一函数体后面还有指令就继续、没有就返回”。
- 静态证据链（只读）：
  1. 用户手写的直线代码不可能成为后继指令——AstGen 前端拒收终结符后面的语句（`AstGen.zig:455/2582` 两处报“unreachable code”，双处静态确认）。
  2. 普通调用分支没动：noreturn 调用仍走老路；而且该分支里的上游 TODO 注释自证“noreturn 调用后面本来就有后续指令”，这条路径行为零差异。
  3. `airDbgStmt` 和 `airDbgEmptyStmt`（llvm.zig:7328 起）只写调试位置、返回空值，**不发射任何 Builder 指令**——最常见的必降标记后继（调试类）即使被多发射也是无操作，安全。
  4. 所以只有一种情况会产生行为差异：上游形状的 AIR 里，Sema 内部产物把“必降且真发射指令”的指令放到了终结符后面（上游直接 return 跳过，我们会发射进已终结块）。
- 判定：**理论上可达、实践中罕见**（触发要三个条件叠满；手写直线代码已被前端排除）。不拦路，但必须留下合并规则。
- 收紧建议 S-P0（给 z_lower 轨确认）：把继续条件收紧为“下一条是 `.z_label` 才继续，否则返回”——按设计，plant 在终结符后面放的后继指令恒为同体的 `z_label`（代码注释多处自证），收紧之后非 z 路径和上游行为完全一致，plant 不受影响。注意：需要对照 plant 后继指令全清单，确认没有非 z_label 的后继（属于 z_lower 轨，本节不断言）。
- 移植合并规则 D1（强制）：上游以后新增或改动的任何终结符分支，一律套同样的包装（或收紧版）；`// zig fmt: off` 区域注意保持。

#### E. 本文件移植合并清单（一页纸）

1. 先合 7 处新增（零冲突），再合 10 处去活性（套规则 D1），再合 4 处 ABI（保留门禁右半），最后看 genBody（套规则 D1，逐个分支确认）。
2. `fgIsUnused`、`zGetLabelBlock`、`airZ*`、`z_*` 这些字段函数名全带 `z` 或 `fg` 前缀，用 grep 可以整体提取。
3. 行数账：`+291/-24` 里面没有一行是直接改变上游原有行为的（全部门禁、包装、新增）；唯一改共享控制流的是 genBody，且已经收敛（见 D）。

### 7.13 z 标识全覆盖审计（用户令 2026-09-16：有没有标识冲突和命名歧义？只读实证）

> 方法：基线碰撞扫描加新增标识符清单盘点加易混对逐一核对。结论：**基线零碰撞；37 个文件的新增标识符除 2 个遗漏外全带 z 标记；另有 2 处易混名加 1 对大小写内建需要关注。**

#### 三项检查确认无冲突（基线 15a2fd51）

1. `z_call`、`is_z_fn`、`ZSpawn`、`spawn_alloc`、`ActorRet`、`ResumeArg`、`z_label`、`z_indirectbr`、`fgIsUnused`、`z_hidden_param` 全基线搜索——零命中（唯一命中是第三方 C++ 代码里 `mz_calloc` 的子串误报，无关）。
2. 基线 `BuiltinFn` 里没有 `Task`、`spawn`、`resume`、`cancel`、`yield` 内建——6 个新原语零冲突。
3. 基线 `lib/std` 加 `src` 里没有人拿 `z_fn`、`z_call` 当标识符——上游自带代码不受关键字化影响（外面存量代码如果有人用了这两个名字，属于引入关键字已知且可接受的代价）。

#### 标记覆盖盘点（✅ 覆盖，附例外）

- ZIR 的 8 个 Tag、AIR 的 12 个 Tag 全是 `z_` 前缀；Sema 的 z 系列函数、AstGen 的 z 系列函数和字段、FuncGen 的 `is_z_fn` 等字段、llvm 局部变量 `z_skip`、`z_start`、Zcu 7 个字段里 6 个——全覆盖。
- `is_z_fn` 在 `Zir.FuncFancy`、`InternPool.FuncType`、`FuncGen` 几个结构体里同名复用：一致不歧义 ✅。`trailing_undefs`（给上游 `CallArgsInfo` 结构体加字段）配了 `z-pass:` 注释：上游结构体的字段沿用语义名加注释标记是正确模式 ✅。`fgIsUnused` 以宿主 FuncGen 为命名空间加 fg 前缀 ✅。`resolveValue` 和 `analyzeFnBodyInner` 只放宽 pub 没有改名 ✅。枚举字面 `.@"z_call"` 的引号是必需的，因为 z_call 在 fork 里是关键字，不加引号写不出合法代码，非风格问题 ✅。

#### FIND-08（命名歧义）：`ZSpawn` 同名不同形，有两处

- `Zir.Inst.ZSpawn{allocator, callee, args}`（Zir.zig:3128）对比 `Air.ZSpawn{allocator, call, alloc}`（Air.zig:1333）——同名、结构不同、分属两个命名空间。同名暗示是同一个东西，实际是两个阶段各自定义的 payload。建议：改名其中一个（比如 Zir 这边叫 `ZSpawnArgs`，和它的 `callee+args` 语义贴合），或者两边注释互指“不是另一个 ZSpawn”。

#### FIND-09（建议级）：`zCallUserRetTy` 和 `zCalleeUserRetTy` 只差两个字符

- Sema.zig:7039 的前者是调用点适配器（拆开内部 `.call` 取出 callee 再委托），:7059 的后者是 callee 解析器（查返回类型表）。语义分工正当（调用点对比被调方），但字形上只差 "ee"，看错、用错的风险高。建议前者改名 `zCallSiteUserRetTy`（把调用点写显式），或者合二为一。

#### FIND-10（建议级）：遗漏 2 个无标记的 fork 专属名

1. `Zcu.frame_ty_of`（Zcu.zig:185）——frame 是 z 帧概念，同一结构体 7 个字段里 6 个带 z，只有它没有。建议改 `z_frame_ty_of`（释放点同步改，共 2 行）。
2. `dev.Env.llvm_only`——fork 专属的枚举值没有标记。改名会牵连 `-Ddev=` 传参（CMakeLists、文档、脚本三处），如果改要同步；或者至少在定义处加一行 `// z-pass fork-only` 注释。改名还是加注，由用户定夺。

#### 观察 O-1（spec 层，不擅动）：`@Task` 和 `@task` 大小写对

- 上游内建没有“只差大小写”的先例（`@Type` 等都没有小写孪生），这一对容易误用（只差一个字母大小写），review 和测试要刻意区分。附带 `z_task` 和 `z_task_ty` 用后缀区分是一致的 ✅，`std.ztask.Task` 和 `@Task` 跨命名空间同名属于刻意设计 ✅。改名属于 spec 语义层变更，需要用户明确决策，本节只记录不给方案。
- **待定：不改（用户 2026-09-17 裁定）** ✅。理由：**上游本就有同类先例**——`@frame()` 取当前函数的
  async 帧指针、`@Frame(f)` 取目标函数的帧类型，同样是“只差大小写”的一对。因此本节首句
  “上游没有只差大小写的先例” ✗ **是错的** ✗，`@Task`/`@task` 沿用上游风格即可；附带教训：
  下“上游没有先例”这类判断前，先查上游。

## 2026-09-17 — 状态复核（换机后实测）：旧路径退役已落地，本文 §8 清单与 FIND-12/14 过期

> 方法：只读 + 计数（不改写上文既有条目）。背景：`2db36e6d`（retire the old lowering road
> in favour of flat cfg）已经执行；本文 §8.1 那一版清单与 §8.5 的待改进清单都是退役前的快照。

- **实测行数**：`work/zig-src/src/z_lower.zig` 从本文 §8.1 记的 **15693 行**降到 **5899 行**
  （少约 1 万行；退役是“整条旧路一次切掉”，而不是当初计划的“按族接管、每族删一次”）。
- **逐个符号复核（`grep -c` 全词）**：`plantFlatSegments` 0、`plantElseTail` 0、`plantFrontAssemble` 0、
  `lowerCompSwitch` 0、`lowerCompLoopBodyFast` 0、`enable_flat_cfg_spike` 0 —— **均已删除**；
  `lowerLeaf`、`plantSurveyShape`、`lowerCompPlant`、`lowerCompLoop`、`lowerCompositor`、`plantPrepare`
  仅剩**注释命中**（文件头第 19–25 行的分区索引，加正文里几处引用），**无活代码**。
- **FIND-12（删除债）已基本党现**：删除既然已经发生，且比逐族更彻底，“双路并行、改一个 bug 要改两处”
  的风险随之消失。当初要求先建的“按族归属表”不再必需（但它留下的教训仍有效：**接管一段就删一段**）。
- **FIND-14（开关定性）随之消解**：`enable_flat_cfg_spike` 常量已不存在，双入口分发不存在。
- **FIND-11（`plantFlatSegments` 与 `flatCfg` 同词两义）随删除自动消失**，不再需要改名。
- **仍然成立、需要排期的开项**：
  0. **FIND-13（“全部帧化”对 spec 第 4 章“按需提升”）—— 用户 2026-09-17 裁定：先记账、后实施** ✓。
     按需 spill 是**必须做**的事 ✗（否则无栈协程相比有栈协程没有内存优势 ✓），但顺序上排在
     **功能面与 bug 清零之后** ✓；待办已记入 `docs/zpass-open-issues.md` 的“待办排期”节 ✓。
  1. **`z_lower.zig` 文件头的分区索引（第 19–25 行）仍列着已删除的 Part 8 / 12 / 13 / 14**，
     新读者会被指到不存在的东西上；属注释级修正，但仍需重建（编译器源码变更）。
  2. **第 4 章指针提升的显式偏离**（“全部帧化”对“spec 要按需提升”）仍需复核是否依旧全部帧化，
     phase-2 收紧时才有账可对。
  3. **comp-legacy 的“取址乘跨挂起”保护链审计**是否仍适用，需先确认 comp 路今天还剩下多少。
  4. 帧字节基线重打、`log.debug` 清理、垃圾 pc 校验排期（原有条目，状态未变）。

### 本节追加：§7.12 的收紧建议（S-P0）已落地

- **改动**：`codegen/llvm.zig` 的 `genBody` 里 12 处“终结符后只要还有指令就继续”
  收紧为“**下一条是 `.z_label` 才继续，否则返回**”；判定抽成新助手 `zTerminatorFollowedByLabel`，
  遇到非 `z_label` 后继时直接 `std.debug.panic`（**打印与中止同时发生，构建当即失败**）而不是静默丢弃——
  曾经试过只 `std.debug.print`，但那样只是往日志里多一行、构建照样成功，契约违例会被淹没，
  所以改成 panic；`std.debug.runtime_safety` 不参与门控，ReleaseFast 下同样中止。
  “加强守卫”正是原建议的本意。当初挂起的理由（需对照 plant 后继指令全清单）随 plant 删除而消失。
- **证据（同轮实测，panic 版）**：`tests/` **458/458** 绿、形状矩阵 **156/156** 绿、`tests-reject/` 37/37（`gaps=0`、
  audit 0 findings）、bug 池不变（1 例 runfail）、probe 空；两份日志里 `contract violation` **0 次**
  ⇒ “终结符后只可能是 `z_label`”在 **614** 个用例（458 + 156）上成立。
  （无需故障注入即可知 panic 会中止：本轮 item 18 的崩溃已实证编译器 panic 会让 harness 报 `crash=1`。）
- **收益**：非 z 路径的活动与上游“发射终结符即 return”**完全一致**（port 友好性）；
  今后若有新形状破坏该契约，会立即爆声而不是产出错码。
- **遗留**：`.br` / `.repeat` / `.switch_dispatch` 三个上游终结符仍是“直接 return”（上游原样）；
  flat 发射器走的是 `z_br` / `z_condbr`，本次未动。

### 本节追加（第二批）：Q-04 的对象已不存在，残留路径已清

- **Q-04 的实际情形**：该审计针对的是 **comp-legacy 的“取址 × 跨挂起”保护链**（选择性槽 + 门禁）。
  而 comp-legacy 已随 `2db36e6d` 退役 ✗ ⇒ **审计对象消失** ✓。今天“取址 × 跨挂起”的正确性
  **只由 flat 发射器的“全部帧化”承担** ✓ ⇒ 剩下该做的只有两件，且与**按需 spill** 同源（用户已排期 ✓）：
  **(a)** 确认“全部帧化”是**全覆盖**的（每个取址局部都落进帧槽）；**(b)** 清掉只为旧路存在、
  如今白挡形状的残留门禁（按台账“核心目标”，这类拒绝一律算 NYI 待办）。
- **已清（实测）**：`PlantSurvey`（旧路调查结构体）全树只有 2 次引用——声明加它自己的
  `deinit` ⇒ 从未被实例化 ⇒ **整块 130 行删除**（`z_lower.zig` 5899 → 5768 行）；你点名的
  `straight_allocs` 与 `has_join_station` 就长在它里面，随之消失；另两条陈旧注释也一并修掉。
- **`dead-decl-scan.py` 的盲区**：它报“dead (0)”却漏掉 `PlantSurvey`——**自指型死码**（仅被自己的
  方法引用）被它算作“有引用”。需回写工具（本次未做，记为待办）。
- **顺带清理的残留路径**：`zLowerFnBody` 里 leaf 与 comp 两个分支的**实现逐字相同**（终点都是同一个
  `flatCfgLowerBody`）⇒ 合并为一条（谓词用异或 `(yield>0) != (call>0)`，与原先两条谓词等价，
  继续把禁用的 mix 排除在外）；两条 `zassert ... rollback` 诊断**原样保留**（普查与报案都引用它们）。
- **其余开项处理结果**：FIND-08 采用 review 的替代方案（两侧互指注释，不改名——工具按整标识符替换，
  `Sema.zig` 里 `Zir.Inst.ZSpawn` 与 `Air.ZSpawn` 同时存在，盲替会把 Air 那个也改掉且往返校验查不出）；
  FIND-09 改名为 `zUserRetTyOfInnerCall` / `zUserRetTyOfCallee`（区别词换成不同位置上的整词）；
  FIND-10 的 `frame_ty_of` 加 `z_` 前缀、`llvm_only` 只加注释不改名（已核实它确实是 fork 新增）；
  §7.12 C 的下溢断言已补，但**限定在 `is_z_fn` 内**（`z_total_args` 只对 z 函数赋值，无条件断言会在普通函数上误爆）。
- **流程偏离记录（§8.4 那条）已结** ✓：spike 原定“分支隔离、master 只收文档” ✗，实际直接落 master ✓ —— 这
  已被后续采纳的**主干开发**路线覆盖 ✓（各 WIP 分支已合并、本地分支已删、只剩 `master` ✓），
  不再需要补记“为何未按原计划分支”：那是计划变了，而不是执行走偏 ✓。
- **有意不做**：`log.debug` 的 73 处**不能一键清** ✗ —— 其中含着普查依赖的**常备诊断**（`flat cfg plan`、
  `flatCfgNoteAllocStore`、`flat cfg verify-store` 等），清错就把度量工具本身拆了；
  帧字节基线与垃圾 pc 校验归入**按需 spill**那批（前者是收紧前后的判据，后者要有界索引派发先行）。

### 本节追加：`z_lower.zig` 分区索引已对齐实际

- 文件头的导航图（Parts 1–18）与实际 banner（只存在 2/3/4/6/9/10/12/13/15/16/17/18/19）不符：
  Part 5/7/8/11/14（plant 材料、leaf、PlantCtx、plant 组装）随旧路删除后已无 banner。
- 处理：导航图删去那 5 行、补入实际存在的 Part 19（flat CFG plan），并保留编号不重排
  （正文里散着大量 `Part N` 引用，重排会把它们全部指错）；顺带修三条 banner 标题里的
  已删名字（`leaf narrow gate`、`Switch/LoopBodyFast`、`plantSurveyShape`）。属注释级修正。

---

## 8. 2026-09-16 — z_lower.zig 专题 review（A）：现状、架构、业界对标

> 范围：设计和实现思路层面（代码细节逐行审计放在后续 B 轮）。方法：纯只读。输入：`zpass-final.md`（spec 第 1–5 章、第 8 章）加 `uniform-lowering-study.md`、`unified-frame-and-lowering.md`、`zlower-architecture-review.md`、`discussions/2026-09-14-flat-cfg-spike.md`（第 1.1–1.18 节）加 `zpass-glossary.md` 全文，加 `z_lower.zig` 15693 行结构测绘，加业界锚点第一手抽查（LLVM 的 suspend 加 switch 形态、zig-0.10.1 的 `gen_suspend_begin` 加 `LLVMAddCase`，`ref/` 下四家都在）。
> 度量口径：引用文档记载的数字时标注“（文档记载）”，本次实际测量的标注“（实测）”。矩阵和 423 例的数字因为只读禁执行没有复测，一律转述 spike 文档第 1.16–1.18 节（09-15），特此说明。

### 8.1 新旧架构同时存在：用户猜想证实 ✅（已量化）

| 路径 | 代码体 | 行数（实测，按函数起止） | 世代 | 状态 |
|---|---|---|---|---|
| plant comp 管线 | plantSurveyShape 2088 行、plantPrepare 500 行、plantFrontAssemble 681 行、plantFlatSegments 483 行、plantElseTail 396 行、lowerCompLoop 549 行、lowerCompSwitch 183 行、LoopBodyFast 约 430 行、lowerCompPlant 117 行、lowerCompositor 888 行 | **5538 行** | 旧（flatten 加形状动物园世代，早于 keep-body 决策） | comp 的回落兜底，还在承接用例 |
| lowerLeaf | 本体约 1340 行 | **1340 行** | 旧（leaf 独立世代） | leaf 的回落兜底 |
| flat（第 19 分区） | FlatPlan、FlatCfgEmitter、发射器、探针 | **2068 行**（13625→15693 行） | 新（keep-body 加 CFG 世代，09-14 启动） | leaf 和 comp 两个入口都优先试它 |
| 共享 | 辅助函数、survey、drive、spawn、writer、verify、assert | 约 6700 行 | 跨世代 | FrameLayout 等已经收敛 |
| **合计** | | **15693 行** | | 09-14 的 13288 行 → **增加了 2404 行** |

- 两个入口都用事务方式（`zLowerFnBody:803` 的 leaf 侧加 `lowerCompPlant:11434` 的 comp 侧）：如果开着 flat 开关，就先探针、再快照、再试 `flatCfgEmitPlan`，成功直接返回，失败回滚加清理帧键，然后走旧路——两边模式一致，纪律执行得好（快照回滚加断言门加帧键清理）。
- 增长解释：增加的 2404 行几乎全是第 19 分区的增量（spike 落地中），**零删除提交**（最近 15 个提交全是加多删少）——过渡期并行是预期的，但删除那一侧还没有启动（见 FIND-12）。
- 分区导航图已经更新（第 19 分区 spike 入图 ✅），`getTupleType` 全文件只剩 1 处（实测 ✅，S0 收敛保持）。

### 8.2 Spec 符合度审计（逐节）

- **第 1 章语义总纲 ✅**：三域分发（leaf、comp、drive-spawn）与“禁 mix、无 z 元素就拒”一致；`emitEntryDispatch` 共用 4 处（含 flat:15593）等于 R5 的 `base+pc` 计算跳转落地一致；FrameLayout 的角色没有 Result（appendPc、Param、Var、Child、Carriers、SpillLike）等于 R4“帧里没有 result 字段” ✅；`spawnMarkerThroughJoin` 零命中（实测 ✅，第 3 章同体链退役落实）。
- **第 2 章 keep-body ✅（新路）/ ⏳（旧路过渡保留）**：flat 就是 keep-body（函数体变标签、站点变续接点、没有 chunk）；plant 的 segments、chunks、deny-list 痕迹还在（过渡期兜底，等删）。术语表已经把 chunk 标成旧词 ✅。
- **第 3 章 Task.entry ✅**：drive 经 entry 间接调用（前轮已核），无回退。
- **第 4 章指针提升 ⚠️ 偏离（FIND-13）**：spec 要“按需提升”（不跨挂起的留在栈上、帧不膨胀），实现是**全部帧化**——leaf 的 `plant var framing`（2477 行起，全部分配进帧）加 flat 的“每个 alloc 都占一个帧槽”（第 19 分区）加门注释（1301 行“无栈残留”）。正确性上是“宁可多提”的极限形态（安全 ✅），但与第 4 章的成本模型（栈局部零成本、帧最小化）**明示冲突**，而且测试度量的帧字节水位会被系统性抬高（正中 study 第 6 章“质量回退”预警）。要求：记为**显式偏离**（不是默许），phase-2 收紧时有账可对；另外 comp-legacy 主路**没有**变量帧化（plantPrepare 注释原话“Legacy path has no var framing”），走的是选择性槽——三条路的帧策略不统一，见 Q-04。
- **统一指令（unified-frame 文档）⏳ 进行中**：帧和前导材料统一 ✅（构造器加四个函数共用）；发射器统一就是 flat 本体（进行中）；“z_call 结果等于普通局部变量”在途（最近 d0a92e14、f16eb513 两个提交正向推进）。`plantPrepare:10380` 和 flat:15593 的帧注册两套规矩并存，等收敛。

#### Q-04（需要审计，先不定 verdict）：comp-legacy 的取址跨挂起保护链

- leaf 和 flat 靠全部帧化保证正确性；comp-legacy 靠选择性槽加门禁。`straight_allocs` 追踪和若干 alloc 相关拒因都存在，但“取址局部跨挂起，在 comp-legacy 下面要么被拒、要么帧化、要么静默错”三选一**没有显式总账**。spec 第 4 章纪律明言漏提等于静默错（没有响亮模式），这类候选必须逐条查清。要求：对 comp-legacy 做一次“取址乘跨挂起”保护链审计（从 survey straight_allocs:7505/7967/8501/8803 和 `plant-alloc-void-nyi` 等拒因查起），结论记档；如果发现门禁范围有遗漏，按 fail-fast 补拒因（进度风险），绝不放过。

### 8.3 业界对标独立复核（第一手锚点已验）

- 研究映射公允 ✅：LLVM 的 `coro.suspend` 加 switch 恢复形态、zig-0.10.1 的 `gen_suspend_begin`（2780 行）加 `LLVMAddCase(switch)`（2786 行）加 resume_index 回存（2787 行）都亲手验证过；`ref/` 下面 llvm、gcc、rust、zig-0.10.1、zig-history 都在，对照可复现。“变换只做在控制流已经退化为块加标签的那一层”四家共识成立；plant 在结构化 AIR 层做劈分确实离群（D1 我独立认同）。
- flat 正在向共识收敛 ✅：函数体变块标签、站点变续接标签、入口单动态派发，和 CoroSplit、actor、StateTransform 是同一种结构的不同写法。GCC 的“await 提前提成临时变量、容器保持原生”（统一的语法树变换）和 flat 的“每体终止符就地处理加 join 标签”同构——这是研究报告着墨不足的一处**走向一致的证据**，补记在这里。
- 剩下的差异都有 spec 条款依据，是有意这样设计的，我没有异议：(i) 派发编码用 base+offset 间接跳转，不用有界索引 switch（研究报告 2.1 节已定为正交的后续工作）；(ii) 值类型帧单次分配（2.1 节 child 联合体就是 ztask 核心设计 ✅）；(iii) 没有 destroy 存根（defer 代行析构，spec 5.2 节 ✅）；(iv) 协作式取消（spec 5.5 节 ✅）。
- 还没吸收的业界经验（排期建议）：(a) zig-0.10 的 `gen_assert_resume_id`（2740–57 行）式垃圾 pc 校验——间接跳转下垃圾 pc 等于未定义行为，有界索引之后可以补，属于健壮性工作；(b) Rust 的逐挂起点存活变量数据流就是我们的 stage-2 省略层（已计划，不提前）；(c) LLVM“放弃每站独立 resume 函数”的教训是从外部支持删除 plant（支撑 FIND-12）。

### 8.4 干净度：FIND 加值得肯定的做法

- **FIND-11（命名冲突）**：`plantFlatSegments`（plant 管线里的“直筒段流”发射器，它的 flat 是直线段的意思）对比 `flatCfg*`（新的“扁平 CFG”发射器，它的 flat 是 flattened CFG 的意思）——同一个词两种意思，并存 483 加 2068 行。建议前者改名 `plantStraightSegments`（直筒本义），术语表同步。
- **FIND-12（删除债，最高优先级管理项）**：flat 增长 2404 行、删除提交 0 个；“按族接管加每族删除旧代码”（已裁定的路线）还没有兑现首例。风险：双路并行期间修一个 bug 要在两处各改一遍，文件继续膨胀。要求：建**按族归属表**（if、switch、block、nested、loop、try 每个族标 flat 拥有、plant 拥有还是两边都在改，加计划删除时间），每接管一族删一族，不积压。当前矩阵 76 通过（文档记载 09-15）里面还没有整族全绿的，所以删除还没启动是对的，但归属表必须先建。
- **FIND-14（开关定性）**：`enable_flat_cfg_spike = true`（13630 行常量）已经从“spike 探针开关”（原意是评估前先关）演变为**双入口永久分发**。如果终态是 flat 全接管后删 plant 加删开关，必须显式标注“过渡态加删除计划”（见 FIND-12 的表），否则就固化成当初明确否掉的“双路并行加开关”。
- **观察**：`log.debug` 有 118 处（实测；spike 期间的探针日志可以接受，收尾时清理并记下来）；`return false` 有 378 处（门禁防火墙，设计使然 ✅）；verifier 的 `plantPreconditionViolation` 加故障注入可失败证明（spike 文档 1.12.1 节）是**把 F1 的教训变成自动检查机制，做得很好** ✅；第 19 分区入导航图 ✅；`FrameLayout` 单一构造器 ✅。
- **流程偏离记录**：spike 原定“一次性分支隔离、master 只收文档”，现在 flat 直接落在 master 主线（git 记录全是 master 新功能）。如果是重新裁定的补一行决策记录；如果只是“分支已合”就无事——要求确认并记一笔（花几分钟就行）。

### 8.5 待改进清单（按序）

1. **最高优先级**：FIND-12 的按族归属表加第一次删除（任一 flat 全绿的族就删对应的 plant 发射器，验证“可删行数”度量）；Q-04 的 comp-legacy 取址保护链审计。
2. **高优先级**：FIND-13 偏离记账（全部帧化对比第 4 章，phase-2 收紧项立案）；FIND-11 改名；S-P0 收紧（§7.12 的 D 节，继续条件限 `.z_label` 后继，需要 plant 后继指令全清单对照）；垃圾 pc 校验排期（有界索引之后）。
3. **普通优先级**：`log.debug` 清理；测试度量的帧字节基线重打（全部帧化下的数字和第 4 章目标分开记，不要混在一起）；`plantPreconditionViolation` 的前件随 flat 接管扩展（flat 侧拒绝位已经自命名 ✅，见 f16eb513 提交）。
4. **不做**：轴 B 改 switch（正交的后续工作）；动 spec（范围纪律见 unified 文档 0.1 节，真遇到先停下讨论）。
