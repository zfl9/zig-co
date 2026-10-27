> Archived 2026-10-18 from `docs/review-report.md`: frozen historical review (R2/R3 and earlier close reads).
> New findings go to `docs/review-zlower.md`; the root file is now a redirect.

# Review Report（自动追加，防丢失）

> 规则（用户令 2026-09-11）：本文件是唯一可以自动写入的 review 落档文件。review 中发现的任何问题、提问、建议，不用逐次授权，直接追加到这里，避免对话中遗忘丢失。
> 工具链口径（铁律）：永远用项目内的 `./zig`（指向 `work/zig-src/build/stage3/bin/zig`），系统自带的 `zig` 视为不存在。
> 写法说明（2026-09-16）：本文件用完整中文句子记录；代码里的标识符保留英文原文；项目术语（门、站、帧、段、槽、接管等）沿用 docs 词汇表，不再另造缩写。
> 路径口径（2026-10-18）：条目按**当时**的树写，里面引用的探针、工具、临时文件在其后删除或转正（如 `tests-probe/*.zig`、`work/tmp/*`）时就按历史读；要找活文件以 `tests/`、`tests-reject/`、`work/tools/` 的当前内容为准。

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
|14 | `src/Air.zig` |136|0|AIR 加 12 个 Tag|低|✅|✅|7 个 Sema 伪指令加 5 个 plant 合成伪指令，每个都注明了对应的上游指令 |
|15 | `src/Air/print.zig` |79|2|打印加标量兼容|低|✅|✅|9 个打印函数，select 打印接受标量 |
|16 | `src/Air/types_resolved.zig` |40|0|校验|极低|✅|✅|校验项与 Air 的 payload 定义逐一对应 |
|17 | `src/Air/Legalize.zig` |7|0|合法化直通|极低|✅|✅|12 个伪指令直接通过 |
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
|33 | `src/print_zir.zig` |22|0|打印|极低|✅|✅|z_call 复用普通调用的打印，加 5 个伪指令打印 |
|34 | `src/zig_llvm.cpp` |2|4|断言常开|极低|✅|✅|断言开关只管两处 verifier |

> 注：瘦身之后只有 LLVM 后端是活的，其余后端加的防御分支属于“编译期不可达”代码，不会漏网。

### 1) 架构正确性判定：✅ 正确

- **分层清晰**：流水线是 `tokenizer → Parse → Ast → Zir → AstGen → Sema（发伪指令）→ Air（伪指令）→ z_lower（展开）→ llvm（发射）`。Sema 阶段“只打标、不改变形状”，展开全部留给 `z_lower`——这个边界在代码里有显式注释（进入 `z_lower` 的三个前置条件：Sema 还活着、AIR 已定稿、Liveness 还没开始）。
- **伪指令语义自洽**：8 个 ZIR 节点（z_call 等）对应到 12 个 AIR 伪指令（7 个 Sema 伪指令加 5 个 plant 合成伪指令），payload 布局、字段选型（ty_pl/ty_op/pl_op）、类型查询与必降表、校验分类全部对齐，没有孤儿伪指令。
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
- **架构正确**：✅ 是。分层、伪指令、类型、校验、后端五层各自闭环，且与 spec（`docs/zpass-final.md`）同构；断言常开加 `--verbose-air` 可观测，错误路径都是响亮的。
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

- `@@-14` 的 `z_hidden_param_count` 引自 AstGen（单一源头，comptime_int 类型两边用都不需要类型转换）；`@@-1522` 的 `is_z_fn` 初始化加 actor 预扫（数 `.arg` 个数）；`@@-4699` 四个字段加 `@@-4785` 的 `z_label_bbs.deinit`（释放闭环 ✅）；`@@-5113` 的伪指令泄漏 7 个分支全走 `todo()`（响亮报错而非 unreachable ✅，信息里带 z_lower 待实现）；`@@-5989` 的 `zGetLabelBlock`（按 id 懒创建基本块）加五个发射函数（边的 incoming 计数和 Builder 内部断言配对，注释逐一标了对应的上游函数）；`@@-9544` 的 `airArg` 未定义路（用户参数段给 undef，by-ref 类型补指针形状——注释解释了因果 ✅）。
- 隐式不变式（建议级）：`z_total_args - z_hidden_param_count` 没有下溢断言。静态看是成立的：AstGen 恒贴 3 个隐藏参，extern z_fn 在前端就被拒，所以总数恒大于等于 3。但没有 `assert` 护栏，建议补一行（移植和重构时防漂移）。
- 移植合并规则 C1：新增段和上游零交叠，直接保留。

#### D. genBody 终结符分支（最高优先级，唯一的共享路径 ⚠️，已收敛为精确残留加收紧建议）

- 改动：上游 9 个终结符分支（ret、ret_safe、ret_load、cond_br、switch_br、loop_switch_br、loop、trap、unreach）加新增 3 个 z_* 分支，原来发射完直接 return，现在改为“发射后如果同一函数体后面还有指令就继续、没有就返回”。
- 静态证据链（只读）：
  1. 用户手写的直线代码不可能成为后继指令——AstGen 前端拒收终结符后面的语句（`AstGen.zig:455/2582` 两处报“unreachable code”，双处静态确认）。
  2. 普通调用分支没动：noreturn 调用仍走老路；而且该分支里的上游 TODO 注释自证“noreturn 调用后面本来就有后续指令”，这条路径行为零差异。
  3. `airDbgStmt` 和 `airDbgEmptyStmt`（llvm.zig:7328 起）只写调试位置、返回空值，**不发射任何 Builder 指令**——最常见的必降伪指令后继（调试类）即使被多发射也是无操作，安全。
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

#### 伪指令覆盖盘点（✅ 覆盖，附例外）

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
     → **✅ 已实施并结项（2026-09-18，按需提升 C1）**：判定与普查落地（`sessions/2026-09-18-c1-alloc-census.md`；
     发射器里的 on-demand promotion 相位在 `z_lower.zig:7899`，判据进 spec §3.1 六条，钉子 `tests/promote-*.zig`
     与 `tests/branch-promote-*.zig`）；其后的帧字节基线已是提升后口径 ⇒ 下方第 2 项随之关闭 ✓。
  1. **`z_lower.zig` 文件头的分区索引（第 19–25 行）仍列着已删除的 Part 8 / 12 / 13 / 14**，
     新读者会被指到不存在的东西上；属注释级修正，但仍需重建（编译器源码变更）。
  2. **第 4 章指针提升的显式偏离**（“全部帧化”对“spec 要按需提升”）仍需复核是否依旧全部帧化，
     phase-2 收紧时才有账可对。
  3. **comp-legacy 的“取址乘跨挂起”保护链审计**是否仍适用，需先确认 comp 路今天还剩下多少。
  4. 帧字节基线重打、`log.debug` 清理、垃圾 pc 校验排期（原有条目，状态未变）。
     → **结账 2026-10-18**：分区索引已对齐实际 ✓（见下节追加）；第 4 章“按需提升”已落地 ✓（FIND-13 闭）；
     comp-legacy 审计对象已随旧路退役消失 ✓（Q-04 节）；帧字节基线已按提升后口径重打 ✓（`zpass-perf-baseline.md`）；
     `log.debug` 有意不做 ✓（是普查依赖的常备诊断）；**垃圾 pc 校验免做** ✓ —— 前置（有界索引派发）已满足，
     但触发面已结构性消失：pc 只由 pass 写（`@resume`/`@cancel` 不收 pc），重驱动有终态守卫
     （`emitDriveSequence` 只放行 `.yielded`，其余态（`.spawning`/`.resuming`/`.done`/`.canceled`）走 `reached_unreachable`
     安全 panic；`resume-after-done.zig`、`resume-after-done-panics.zig`、`cancel-after-done.zig` 钉住），
     越界 pc 至多选到分派 else 臂（安全构建 panic，ReleaseFast 是 `unreach`，与上游同语义）。
     zig-0.10.1 的 `gen_assert_resume_id` 针对的是“pc 可来自用户/间接跳转”的设计，本设计两者皆无 ⇒ 加了只会是死码。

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
- **`dead-decl-scan.py` 的盲区（2026-10-18 已回写工具）**：它报“dead (0)”却漏掉 `PlantSurvey`——**自指型死码**（仅被自己的
  方法引用）被它算作“有引用”。回写后 `scan` 把**声明自己范围内**的出现从计数里扣掉（自指不算引用）；同轮修了
  `declaration_end` 对“单行 `const X = struct { … };`”的 extent 误判（它会把后面声明直到某个 `};` 的行全归给该声明，
  把**真实**引用当成自指扣掉 ⇒ 反方向漏报；修前在本树误报 `ZChildren`/`OwnBodyWindow` 两个活名字，修后归零）。
  度量：在 `1fd83afb^`（`PlantSurvey` 被删前）旧工具 **0** / 新工具 **15**（`PlantSurvey` + 旧路一串：`ResumeRegion`、
  `RetDispatch`、`CatchJoin`、`NestedExit`、`RegionPatch`、`ZArmSite`、`ZSwitchSite`…）；在本树 HEAD 两者同为 **0**（无误报）。
  剩余已知限制：**互相引用成环**的名字（互为递归）仍读作存活（计数不是可达性走查）。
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

---

## 2026-09-29 — 新一轮 review（基线 `15a2fd51` → HEAD `ff374215`）

> 用户令 2026-09-29：系统过一遍 vendor 到 HEAD 的全部源码差异，检查是否足够干净、正确、port-friendly。
> 发现的任何问题或疑点一律追加到本文件，不必逐次授权，等用户统一处置。
> 口径：基线 `15a2fd51`（vendor 0.15.2）→ HEAD `ff374215`；编译器指纹 `abebffe0…`。
> 注意：上一轮 §7/§8 的 HEAD 是 `c5f92b47`，期间 `2db36e6d` 退役旧路等大量变更，旧 FIND 的适用性需重核
> （多数已消解，见 2026-09-17 状态复核那一节）。本轮发现另起 `R2-` 编号，避免与旧 `FIND-` 混淆。

### 本轮差异总览

- 非 z_lower 差异：38 个文件、+11174 / −104（含 `z_lower.zig` 的 +7796，它作为新增文件另按骨架印象处理）。
- 文件状态：新增 2（`lib/std/ztask.zig`、`src/z_lower.zig`）、修改 36、删除 0。
- review 进度：**Group 1 前端语法层**（`std.zig` / `tokenizer` / `Ast` / `Render` / `ZonGen` / `Parse` / `AstRlAnnotate`）已过；
  **Group 2 AST→ZIR**（`BuiltinFn` / `print_zir` / `Zir` / `AstGen`）已过；
  **Group 3 类型与状态**（`InternPool` / `Type` / `Zcu` / `Zcu/PerThread` / `Sema`）已过；
  **Group 4 AIR 层**（`Air` / `Air/print` / `Air/types_resolved` / `Legalize` / `Liveness` / `Verify`）已过；
  **Group 5 LLVM 后端**（`codegen/llvm.zig` / `codegen.zig` / `arch/*` stub / `codegen/c.zig` / `aarch64/Select.zig`）已过；
  **Group 6 构建与 runtime**（`CMakeLists.txt` / `build.zig` / `dev.zig` / `main.zig` / `Compilation/Config.zig` / `zig_llvm.cpp` / `lib/std/ztask.zig`）已过；
  **Group 7 `z_lower.zig` B 轮（收尾专项）**：已深读正确性骨架（Part 15 `RefWalker`、Part 16 `ZSnapshot`/自校验族）与 Part 19 发射器入口，全文已做风险模式扫描。
  仍未逐行：Part 18/19 约 3500 行发射器主体与 Part 17 展开机制全链（本轮按重点/扫描覆盖，未声称全量）。
- 本轮发现编号：`R2-01`…`R2-28`（见下）。
- `z_lower.zig` 目前只做骨架印象（导航图 Parts 1–19 与实际 banner 一致 ✅；挂点 `PerThread.zig:3052` 调 `zLowerFnBody`），细节留到 group 4 展开。

### 本轮发现

**R2-01（文档指针泄漏 · 应修）**：`lib/std/zig/BuiltinFn.zig:123` 注释仍引 `docs/sessions/2026-09-04-z-semantics-spec.md`。
`73a723f5`（去 `docs/sessions/*` 引用）只扫了 `src/`，`lib/std/zig/` 漏网；全树 `src/` 与 `lib/std/ztask.zig` 之外**仅此一处**
（`work/zig-src/build/stage3/` 是安装副本，不算）。建议删指针、把语义内联，与“源码注释自洽”纪律一致。 → **✅ 已处理（`c598665a`）**：删指针，语义内联为“the suspension and drive entry points of the z task runtime”。

**R2-02（疑点/交叉确认 · Sema 是否两条 z_call 都吃）**：ZIR 里 `z_call` 有两条表示——直接调用用 tag `.@"z_call"`（复用 `Call` payload），
字段/方法语法用 `.field_call` + `Call.Flags.is_z_call = true`（因 `Call` payload 放不下 receiver，`AstGen.zCallExpr` 注释自证）。
需在 Group 3 确认 Sema 对两条路径等价处理（`zirZCall` 与调用分类），否则字段语法会漏标。 → **✅ 已核（2026-10-18）**：两条表示在 Sema 汇于同一点——`.field_call + is_z_call` 由 `zirZFieldCall` 接手（`Sema.zig:6812` 分流、`:7863` 定义，doc 首句即“the same site as `zirZCall`”），与直接 tag 路径同走 `zCallExpand`；字段/方法语法的正例由 `tests/zcall-method-syntax.zig`、`tests/method-callarg-zcall.zig` 等覆盖。无漏标面。

**R2-03（疑点 · 结果位置）**：`AstRlAnnotate` 的 `.z_call` 分支透过包装给内层 call 做标注，但**不给自身结果位置**（返 false）。
若 `z_call f()` 落在期望类型的位置（匿名结构体、切片字面量等），结果位置不传递。需与 `AstGen.zCallExpr` 及 Sema 的 z_call 返回类型推导对齐，
确认这是既定语义而非疏漏。 → **✅ 已核：非缺陷（2026-09-30）**：`.z_call` 分支与上游 `.call` 族逐字同构，后者同样 `return false` 并注明 “TODO: once function calls are passed result locations this will change”。result location 目前根本不传进 call（`.ptr` RL 的语义是“表达式把结果写进 ptr”，而 call 只产值、不写 ptr），Fork 0.15.2 上游同此。实证：`leaf-aggregate-result-yield.worker`（`return z_call leaf()`）的 AIR 里 z_fn 实际返回 `ActorRet`（UserRet 由 z lowering 物化到任务结果槽），不存在“z_call 结果落在函数返回槽”的 RL 场景。若将来要实现 call-RLS，应把 `.call` 与 `.z_call` 作为独立特性一起做，不属本项。

**R2-04（疑点 · 泛型分类词法化）**：z_fn 的 leaf/compositor 分类（`has_yield` / `has_call`）是 `fnDeclInner` 尾部的**单次词法扫描**
（注释明说“不随泛型实例重复”）。需确认 spec 对泛型 z_fn 的期望与此一致——若同一函数体按不同 comptime 参数实例化后会有不同的挂起/调用形态，
词法化分类会误判。 → **✅ 用户裁定 2026-09-30**：无问题——泛型 z_fn 也不允许混用 `@yield`/`z_call`（即使各自在 comptime 分支里不同时存在）。可关闭。

**R2-05（建议 · 对称断言）**：隐藏三参手工合成的 `break_inline` 目标 `astgen.instructions.len + 1` 与上游普通参数
（`AstGen.zig:4409–4414`）逐字同构，已对照 `addParam`（恰好追加 1 条指令）确认 `+1` 命中 `param` 指令索引。
但上游普通参数有 `assert(param_inst_expected == param_inst)`，隐藏路径未加同款断言；建议补一行，防漂移。
→ **✅ 已处理 2026-09-30**：捕获 `addParam` 返回值并补 `assert(hidden_expected == hidden_param_inst)`，与上游 4414–4415 对称（隐藏路径的合成顺序漂移会在源处响亮失败）。

**R2-06（已复验 · Tag 拓宽）**：`Zir.Inst.Tag` 由 `u8` 拓宽到 `u16` 是本组最高风险改动。本轮实证 `@ptrCast([]u16 → []u8)` 保留的是**字节长度**
（3 元素 → len 6），故 `Zcu.saveZirCache` / `loadZirCacheBody` 两侧同构、round-trip 字节数一致；tag 值全 < 256，高位字节恒 0。
重建后清缓存跑出 518/518 即该路径端到端验证。移植说明（上游若回收或扩容可对照）已在注释内写清，符合 port-friendly。
`PackedArgsLen` 全树仅 `Zir.zig:3126` 一处使用。

**R2-07（好评 · 防御断言）**：`Zir.zig` 新增的 comptime 断言逐个校验 `Data` union 字段与 `Data.FieldEnum` 同名、同序、连续，
直接钉死“一处加字段而另一处漏加会剪切 union 安全 tag”的隐患——把历史教训变成自动检查，应保留。

**R2-08（疑点 · drain 缓冲别名）**：`AstGen.zEmitSiteDrain` 用 `makeSubBlock`（共享 caller 缓冲）+ `unstack` 回卷 + 先 splice 后经 caller 的 `gz` 发伪指令的顺序
手工管理别名，注释详尽。需在 Group 3/4 交叉核对：Sema 侧如何 side-store 该 clone range、flat emitter 如何把它拼到站点 done 路的 cancel 臂；
重点确认“无 live plain defer 时不发伪指令、不建 Sema 表项”与 Sema 的对应约定一致。 → **✅ 已加固（2026-09-30）**：三层契约核实一致——AstGen 无 live plain defer 时不发伪指令（`zEmitSiteDrain` 在加 trailing break 前判空）；Sema `zirZDeferDrain` 对空 range 或无关联 site 退化为 skip、不建表项；flat emitter 对“已记录却未 splice”的 drain 直接 `ice`（`z_lower.zig` 发射尾部契约检查）。加固：新增 `assert(extra.len - index == body_len)` 钉住 `countBodyLenAfterFixupsExtraRefs` 与 `appendBodyWithFixupsExtraRefsArrayList` 一致（否则 pseudo-instruction 的 `len` 会错，Sema `bodySlice` 欠读/越读）；doc 注明 splice 必须在 `unstack` 前并写明三层契约。水线 518/62/63。

**R2-09（观察 · 命名）**：`Zir.Inst.Tag.z_task_ty` 文档措辞 “returns the type value `@Task()`” 去掉 markdown 强调符后易读成“返回 `@Task()` 类型值”，
其实现就是任务结构体类型本身；与 `@Task`(类型标记) / `@task`(任务指针) 的区分一致，非缺陷，仅记录以免误读。 → **✅ 已处理（`c598665a`）**：原文的 `*@Task()*` 是 markdown 强调符，改述为 “the task type instruction (evaluates to the task struct type itself; a task handle is `*@Task()`)” 以消除歧义。

**R2-10（InternPool 记账遗漏 · 低危）**：`InternPool.zig:11278` 的 `dumpStatsFallible` 里 `.type_tuple` 字节数写成
`@sizeOf(TypeTuple) + 4 * 2 * fields_len`，**没算**新增的字段对齐字（`align_words`）；紧邻的 `.type_union` 分支则已经正确地加上了对齐尾。
影响面：只影响 InternPool 统计输出（诊断用途），不影响序列化与内存布局（读取走 `extraDataTrail` 的实际 `end`），因此是**度量不准**而非正确性缺陷。
建议：补上 `if (info.flags.any_aligned_fields) ((info.fields_len + 3) / 4) * 4 else 0`，与 `.type_union` 同构。
→ **✅ 已处理 2026-09-30**：补对齐尾（与 `.type_union` 同构）。仅影响 `--stats` 输出，序列化/布局不受影响，行为 Δ0。

**R2-11（InternPool 函数身份 · 交叉确认）**：`Key.FuncType` 的 hash/eql 把 `return_type` 的“错误联合剥离”由无条件改为
“`indexToKey(return_type) == .error_union_type` 才剥离”，以容纳 actor 返回（`ActorRet`，非错误联合）。修法本身必要（否则对非错误联合调 `errorUnionPayload` 会断言失败）。
需交叉确认：`Key.FuncType` 不含 `func_return_override`，两个仅用户返回类型不同的 actor 函数是否会因共享 `ActorRet` 而在**纯类型**层面去重；
完整函数身份（`GetFuncDeclIesKey`）含 `func_return_override`，推测无碍，但要确认内部池的 `func_type` 去重不会把两种用户返回混为一谈。 → **✅ 已核（2026-10-18）**：`GetFuncDeclIesKey` 含 `func_return_override`（`InternPool.zig:9420`）⇒“仅用户返回类型不同”的两个 actor 声明**键不同**，且该字段直接决定建出的类型（`:9503`）。`Key.FuncType` 层面共享的是**机器**类型（参数 + `ActorRet`）——本就该共享，用户返回由 `z_fn_user_ret_types` 侧表承载（双真相拆分）。剥离分支已成条件式且带注（`:2885`、`:3040` “strip error unions only”）。无混淆面。

**R2-12（Type.zig 元组对齐 · 观察）**：`abiAlignmentInner` 对元组先 `if (val != .none) continue`（跳过 comptime 字段）再应用 `declared_aligns[i]`，
即 **comptime 字段的声明对齐被忽略**。因 comptime 字段无运行期存储，应是正确的；记录以防将来元组语义变化时误读。
另外 `actorAbiHiddenStart` 把原先散在 LLVM 后端的 `count - z_hidden_param_count` 收成单一函数并带 `assert(count >= z_hidden_param_count)`，是**好评**（单点 + fail-fast）。

**R2-13（PerThread 静默回退 · 建议）**：`analyzeFnBodyInner` 的 `z_body_ret_ty` 三级查表（`func_index` → `owner_nav` → `generic_owner.owner_nav`）全 miss 时
回退 `fn_ty_info.return_type`（即 ActorRet）。注释自认这是“内部 bug 路径”。建议 Debug 下加 `assert` 或响亮报错，
避免“返回检查对着 ActorRet 跑”这种静默错误（与项目 `gateFail`/fail-fast 风格一致）。
→ **✅ 已处理 2026-09-30**：改为恒开 `std.debug.panic`（不再降级类型检查）。核实注册面：非 IES 路径 `zRecordUserRetTy`（`Sema.zig:10909`，由 `funcCommon` 调用）注册 `func_key`+`owner_nav` 双键；IES 路径 `Sema.zig:10864/10865` 注册同双键；`analyzeFnBodyInner` 只对 `funcCommon` 产出的 `func_index` 调用，故一级（`func_index`）必中。全套（Debug，恒开断言生效）518/62/63 绿，回退从未触发。

**R2-14（暴露 pub + 嵌套同步分析 · 交叉确认）**：`analyzeFnBodyInner` 由 private 改为 `pub`，供 spawn 展开 miss 时嵌套同步分析被调方。
需确认：(a) `z_expand_active` 对递归 z_call 的守卫覆盖所有嵌套入口；(b) 嵌套同步分析不会破坏异步分析队列的前提
（同一 PerThread 重入 Sema 的状态、`sema.air_*` 的保存/恢复）。
→ **✅ 已核并收尾 2026-10-12**：(a) 覆盖——z_fn 的嵌套同步分析入口只有两处（`decodeStationSite` 的 z_call 被调方、`expandSpawn` 的 spawn 被调方，均 `ensureFuncBodyUpToDate`），都经 `z_expand_active` put/remove；Sema 另有 `zCallRecordEdge` 做真环诊断，guard 是兜底（命中即 skip）。ctx `init`（`Sema.zig:8110`）与上游 IES（`36576`）非 z 递归，不需守卫。(b) 安全——嵌套 `ensureFuncBodyUpToDate` 新建独立 Sema（自有 arena / `air_*` / `comptime_err_ret_trace`），外层 Sema 从不被重入，故无需 `sema.air_*` 保存/恢复；`decodeStationSite`/`expandSpawn` 且显式在嵌套前把 args 拷成 owned，防返回后切片悬垂（v6 教训）。**收尾**：`analyzeFnBodyInner` 全树无外部调用者，`pub` 系残留，收回私有（`fn`）；`z_expand_active` 注释补“跨线程同 callee 展开也走 skip”语义。`spawn zcall cancel` 98/98、BUILD OK。

**R2-15（观察 · 侧状态）**：`Zcu` 新增 8 个 z-pass 边表/记忆字段（`z_lower_fns`/`z_frame_ty_of`/`z_expand_active`/`z_fn_user_ret_types`/`z_fn_task_types`/`z_drain_ranges`/`z_actor_ret_ty`/`z_task_ty`/`z_call_edges`），
均带文档注释、`deinit` 闭合（含 `z_call_edges` 逐值释放 ✅）。“双真相拆分”（ActorRet vs UserRet）的落地点，状态量偏多但**都是 Sema 之外唯一存放处**；记录以便将来评估能否收拢。
→ **✅ 已核（2026-10-12）**：P2 已删只写不读的 `z_lower_fns`，现为 8 个字段。分三类且各有不可替代来源——双真相外置（`z_fn_user_ret_types`/`z_fn_task_types`，UserRet 未全进 `Key.FuncDecl.func_return_override`）、跨层信息（`z_frame_ty_of`/`z_drain_ranges`/`z_call_edges`，InternPool 无对应键）、惰性单例（`z_actor_ret_ty`/`z_task_ty`）；`z_expand_active` 是唯一瞬时项。观察项，无需动作。

### Group 3 核心：`Sema.zig`（+1580/−10）review

> 主体是 `zirCall` 后一处 +1362 行整块（25 个新增 z 函数），加若干小 hunk。总体评价：注释密度高、失败路径响亮、契约显式；
> 但有几处“同一逻辑多处手写”的维护风险，已在下面逐条记下。

**R2-16（维护风险 · 双份毒化臂）**：`zEvalGenericRetTy` 手工复制了 `analyzeCall` 里 `resolved_ret_ty` 的 poison 臂，
注释自认“kept upstream-pristine on purpose for porting; keep the two in sync by hand, tests backstop divergence”。
两份实现将来会漂移（上游改了其中一支而另一支不改）。建议至少加一条编译期/测试锚点，或抽成带 `port-stable` 注释的共享函数。

**R2-17（维护风险 · UserRet 查找/注册链三处手写）**：`func_index → owner_nav → generic_owner.owner_nav` 的 UserRet 回退链分别出现在
`PerThread.z_body_ret_ty`、`zUserRetTyOfCallee`、`resolveInferredErrorSet` 三处；注册也有三条路径（`funcCommon` 非 IES、`funcCommon` IES、`analyzeCall` 实例诞生）。
与已经成功单点化的 `actorAbiHiddenStart` 形成对比。建议抽一对共享 helper（lookup/register），避免四处漂移。
→ **🔄 部分落地 2026-09-30（lookup 已单点）**：查表链经实测为 **4 处**（`PerThread.z_body_ret_ty`、`Sema.zUserRetTyOfCallee`、`Sema.resolveInferredErrorSet`（仅 2 级）、`z_lower.emitPlan` 作用域门）。已抽 `Zcu.zUserRetTypeOf`（内部持 `comp.mutex`、返 `?InternPool.Index`，调用方各自决定 miss 语义）并全部改走它。`resolveInferredErrorSet` 原为 2 级，统一为 3 级（严格超集；IES 实例在 level-1 必中），518/62/63 绿。**register 链未动**：各注册点键不同（`zRecordUserRetTy` 与 IES 路径键同为 func+owner_nav，但 `zGetTaskInfo` 的取用时机不同；`analyzeCall` 用 `func_instance`+`shadow_owner`；非 IES 模板另注册 nav-only），且 task 类型与 user ret 成对注册，抽 helper 会牵动 `comp.mutex` 作用域与 `zGetTaskInfo` 调用点，收益/风险比不高，暂留观察。

**R2-18（设计边界 · 记录）**：`zCheckReservedTaskStore` 在注释里**显式声明两条绕过**：经无关指针类型逃逸（`&task.canceling` 再写）与字节级写（`@memset`）。
因缺少别名/区间分析，前端无法全堵；属“故意记录极限、不假装安全”。建议 spec 也把这层“保留字段可被非法写、但不保证安全”写明（属 spec 决策，待用户定）。 → **🔄 2026-09-30 实测修正**：原文的 `const flag = &task.canceling; flag.* = true` 例子**是错的**（Sema 仍能追到字段指针指令，照样报错）；真正逃逸的只有两类：①地址经**函数参数**离开跟踪链（callee 存指针参数）；②不经 `storePtr2` 的写（`@memset`）。三探针两逃一拒（逃逸者运行时确实把 `canceling` 写成 true）。已据此修正 `zCheckReservedTaskStore` 的注释；`docs/z-guide.md §5e` 原本也带同一个错误例子（“经无关指针类型逃逸的别名”），一并改为实测的两类真实逃逸。**仍未在 spec `zpass-final.md §5.2` 明示**，待用户决策是否补。 → **✅ 用户裁定 2026-09-30：采纳（写进 spec）**：spec §5.2 已改述——守卫只看 `storePtr2` 指针链、不要求密不透风，明示两类不受保护形态与“防呆为主、非形式化证明”。

**R2-19（复杂度 · 需专项测试）**：`analyzeCall` 为 generic z_fn + Inferred UserRet 造了一个“**shadow 实例**”（同 instantiation、带 inferred set、从不被调/引用，只为拥有该 set），
并把 UserRet/task 注册到 `func_instance` 与 `shadow_owner` 两组键。逻辑自洽且注释详尽，但分支嵌套深；建议确认 `tests/zfn-inferred-errset-*.zig` 确实钉住了 shadow 路径。

**R2-20（重复 · 低）**：`"function is a z_fn; call it with 'z_call'"` 在 `zirCall`/`zirBuiltinCall`/`analyzeCall` 三处重复（错误文案也逐字重复）。
分层防御本身合理（analyzeCall 为 catch-all），但建议把文案收成单一常量或单一帮助函数，防文案漂移。

**R2-21（脆耦合 · 记录）**：`zirZDeferDrain` 用 `sema.z_last_zcall`/`z_last_zcall_func` 把 drain 绑到“最近的 z_call 站点”，依赖 AstGen “drain 紧跟站点”的发射顺序。
失配时降级为 skip（安全降级）✅。属跨阶段的隐式时序耦合，建议用一条反向测试钉住（drain 不在站点后时确实 skip）。

**R2-22（脆依赖 · 已有 Port note）**：`zCallExpand` 按**列表位置**（非 AIR 索引）把内层 actor call 从块流中切出，注释已详细论证 `analyzeCall` 只追加故区间连续。
这是对 `analyzeCall` “只追加”不变式的隐式依赖，上游若引入重用/回填会静默错。建议在此处加一条断言（切点必须落在 `[call_start, len)` 且目标为单条），把不变式变响。

**R2-23（观察 · 小 TODO）**：`zGetTaskTypes` 直接实例化 `std.ztask.Task` 泛型，注释留有 `TODO: Sema-level memo`（依赖 InternPool 实例化去重）。量小，记录待排。

### Group 4：AIR 层（`Air.zig`/`Air/print.zig`/`Air/types_resolved.zig`/`Legalize`/`Liveness`/`Verify`）

**R2-24（命名纪律违规 · 应修）**：源码注释里残留 4 处不透明阶段代号 `P3`——`Air.zig:1753`、`Air.zig:1925`、`codegen/llvm.zig:6178`、`codegen/llvm.zig:6189`（形如 `z-pass P3: ...`）。
这违反 `AGENTS.md` 第 3 节 2026-09-29 新固化的“No Opaque Process Codenames”纪律（`46d88cc6` 清理批漏了 `work/zig-src/src/` 内带 `z-pass` 前缀的这些）。
建议改写成“症状＋机理”实述（如 `z_br/z_condbr 静态终结符`）。 → **✅ 已处理（`c598665a`）**：4 处 `z-pass P3` 改实述。

**R2-25（潜在正确性 · 建议）**：`Air.mustLower` 把 `.z_yield` 归入 `false`（“pure-value pseudo-instructions”），但 `@yield` 是**挂起副作用**而非纯值。
`mustLower` 被后端在 `fgIsUnused(inst) and !mustLower(inst) ⇒ continue` 处咨询；若将来某个形状让 z_lower 婉拒/漏展开而把 `z_yield` 泄到 LLVM 后端
（常见的 `_ = @yield()` 结果未用 ⇒ `fgIsUnused=true`），后端会**静默丢弃挂起**而不是踩响亮的 `todo()` 回退。
当前靠“z_lower 必定展开所有 pseudo-instruction + Liveness 对 z_* `unreachable`”保证不死，但 `mustLower=false` 削弱了泄漏回退。建议 `z_yield` 改 `true`（与 `z_call/z_spawn/z_resume/z_cancel` 一致），或加注释说明为何不需要。

**R2-26（dump 不完整 · 低）**：`Air/print.zig` 的 `writeZSpawn` 只打印 `allocator/call/alloc`，**漏了 `ctx`、`init_fn`、`init_args_len`**；对照 `Air.ZSpawn` 的完整字段与 `Sema` 侧用户数据的两条形成路径，
`--verbose-air` 看不到 ctx/init 信息。建议补齐（调试友好性）。
→ **✅ 已处理 2026-09-30**：补齐 `ctx_value`/`init_fn` 与尾随 `init_args`（按 `extra.end` 迭代，operand 索引 3、4、5+i）。build OK + spawn 套件 20/20；同族 `writeZLabelId` 在 `--verbose-air` 下已实际打印（`z_label(id=0..3)`），证明 `writeZ*` 分派路径通。

**R2-27（校验缺口 · 低）**：`Air/types_resolved.zig` 里 `.@"z_call"` 分支是空操作（`const extra = ...; _ = extra;`），
**不校验**尾随的内层 `.call` ref；`.z_spawn` 校验了 `allocator/call/alloc` 但**不校验 `ctx`/`init_fn`**。该文件的职责就是校验类型/ref 已解析，这两处是口径缺口。
（属防御深度问题；若尾随 ref 永不失效则无实际错，但既然是校验 pass 就该查。）
→ **✅ 已处理 2026-09-30**：`.z_call` 补 `checkType(ty)`，并校验被切出块流的内层 `.call`（tag 必为 `.call`、`checkRef` 其 callee 与 args——该 orphan 不在任何 body walk 中）；`.z_spawn` 补 `ctx_value`/`init_fn`（另一形态下为 `.none`，显式跳过，因 `checkRef` 对 `.none` 会 assert）与尾随 `init_args`。全套 518/62/63 绿。

**好消息（保留）**：`Air.zig` 对每个新 tag 都写明了语义与对应的上游指令（`label`/`br`/`cond_br`）；`z_label`/`z_br` 共用一个 payload（`ZBr = ZLabel` 别名，注释说明“一个结构体少一次 port 对齐”）；
`Legalize`/`Liveness`/`Verify` 对 z_* 统一 `unreachable`（泄漏即响）；`writeSelect` 的标量兼容改动被 `zigTypeTag == .vector` 守护，上游路径零行为差异（port-friendly）。

**R2-28（命名不一致 · 应整理）**：`@spawn` 第四参的命名跨层不一致，且 `ZSpawn.ctx` 在 ZIR 与 AIR 两层**含义不同**。
用户给出的规范签名是 `(allocator, callee, args, ctx_init_args)`。现状：

| 位置 | 实际命名 | 所指 |
|---|---|---|
| `BuiltinFn.zig:811` | “the task's **user data**” | 第四参（旧词残留）|
| `Zir.zig:1095`（`z_ctx_ty` 文档）| “`@spawn`'s optional **user data** argument (returns the **traits** type value)” | 旧词 + “traits”残留 |
| `Zir.zig:3180`（`ZSpawn.ctx`）| 字段名 `ctx`；“the arguments to call it with” | **第四参（init 实参）** |
| `AstGen.zig:9457/9467` | “**user data** argument” / “the **traits** type's constructor arguments”；局部名 `ctx`、`ctx_ty` | 第四参 |
| `Sema.zig` | ZIR 侧 `extra.ctx`（第四参）；局部 `init_args`（拆包）、`ctx_ref`（无 init 时物化的 ctx 字段值）、`info.init_fn`/`init_param_tys` | 混合 |
| `Air.zig`（`ZSpawn.ctx`）| 字段名 `ctx`，注释“A context type without `init` gets the field's value materialized here” | **物化的 ctx 字段值**（与 ZIR 的 `ctx` **不同义**）|
| `Air.zig`（`init_fn`/`init_args_len`）| `init_fn` + 尾随 `init_args_len` 个实参 | init 调用 |
| `print_zir.zig:650` | “The **user data** argument” | 第四参 |

核心问题：ZIR 的 `ZSpawn.ctx` 是“第四参（init 实参）”，而 AIR 的 `ZSpawn.ctx` 是“物化好的 ctx 字段值”，同名不同义；
另外 “user data” / “traits type”（`ztask_traits` 已改名为 `ZTaskContext`）等旧词仍在注释里。
建议：把 **ZIR 第四参**统一改为 `ctx_init_args`（或 `init_args`），**AIR 的 ctx 字段值**保留 `ctx`（或改 `ctx_value`），注释里的 “user data”/“traits” 统一换成 `ZTaskContext`/`ctx`。
此举只改字段名与文案（Δ0 行为），但会触及 ZIR payload 字段名（`ZSpawn.ctx`）与跨层调用点，需同步 `Zir.zig`/`AstGen.zig`/`Sema.zig`/`Air.zig`/`print_zir.zig`。 → **✅ 已处理（`c598665a`）**：按用户裁定，ZIR 第四参改 `ctx_init_args`（tag `z_ctx_init_args_ty`、handler `zirZCtxInitArgsTy`），AIR 侧保留 `ctx`；“user data”/“traits” 旧词一并清除。
→ **后续 2026-09-30 用户再裁定**：AIR `ZSpawn.ctx` 再改名 `ctx_value`（避免与 Task 头的 `ctx` 字段同名混淆；值为 Sema 物化的默认 ctx 值，有 `init` 时为 `.none`）；ZIR 侧 `ctx_init_args` 不变。仅字段名与文案，行为的 Δ0。

### Group 5：LLVM 后端（`codegen/llvm.zig` +289/−25；`codegen.zig`；`arch/*`、`codegen/c.zig`、`aarch64/Select.zig` stub）

**R2-24（扩充 · 命名纪律违规）**：除 `Air.zig:1753/1925` 的 `z-pass P3` 外，`codegen/llvm.zig` 还有三处不透明代号：
`llvm.zig:1533`（`isomorphic with master G4`）、`llvm.zig:5151`/`5175`（`master V55`）、`llvm.zig:6178/6189`（`z-pass P3`）。同属 `AGENTS.md` 第 3 节禁用的不透明代号，建议一并改写为实述。 → **✅ 已处理（`c598665a`）**：`master G4`/`master V55`/`z-pass P3` 全部改实述。

**R2-29（重大设计决策 · 需确认）**：`codegen.zig:wantsLiveness` 把 `.stage2_llvm` 加入 `false` 列表——**整个 LLVM 后端的 liveness 被关闭**（上游仅 `.stage2_aarch64` 关闭）。
这是“deliveness”（emit everything + 依赖 LLVM DCE 兜底）的开关，但作用域是 **所有** LLVM 函数，而非仅 z_fn。
影响面：与上游行为大范围分歧；一切“未用指令在上游被剪掉、因此从未被 LLVM 后端发射”的路径，现在全都会走到。
已知被补的就是 `airSaveErrReturnTraceIndex`（见 R2-32）与 `airArg`（user arg 给 undef）。建议要么把开关收窄到 `is_z_fn`（`wantsLiveness` 已能拿到 `nav`），要么论证“所有 LLVM 发射点对 unused 都安全”并把它定为显式决策。 → **✅ 已处理 2026-09-30**：最终口径不是 `is_z_fn`，而是 **“body 是否还带 z tag”**——liveness 跑的充要条件就是无 z tag（`Air.Liveness` 对每个 z tag `unreachable`）。`.stage2_llvm` 分支改为 `!air.hasZTag()`。

调研过程（两步实证，比 review 估计更复杂）：
1. 先按 review 建议用 `!isZFn(nav)`：正向 518 里 **32 例 CRASH**（均含 `@cancel`），崩在 liveness **verifier**（`Air/Liveness/Verify.zig` 的 `.block` 取不到 `br` 目标）。dump AIR 定位：`expandCancelOne` 合成的 endpoint gate block 两个臂都直接 `br` 到 outer block，gate 自身从未被任何 `br` 指向 ⇒ 违反“非 noreturn block 必须是分支目标”。**这是 pass 的真实 bug**，只因 liveness 一直关着而未暴露。已单笔修复（`fix(zpass): make the cancel gate block its own branch target`），仅多一个空跳，Δ0。
2. gate 修好后再用 `isZFn`：正向 518/518 绿，但 **reject 19/62 CRASH**，这次崩在 `Liveness.analyze` 的 z-tag `unreachable`：分析已失败（“already failing”）的函数仍进 codegen，AIR 里残留未展开的 `z_*` 伪指令。故 `is_z_fn` 不够——必须看 body 本身。

最终：新增 `Air.hasZTag()`；`wantsLiveness(pt, nav, air)` 的 `.stage2_llvm` 返 `!air.hasZTag()`（lowered z_fn 必带 `z_label`/`z_br` ⇒ 覆盖 `is_z_fn`；plain-fn 展开体经 gate 修复后无 z tag ⇒ 正确拿到上游 liveness；残留伪指令体 ⇒ 跳过）。正向 518/518、reject 62/62（mismatch 0）、unit 63/63、anchors 74/5/0。

**deliveness 审计负债（2026-09-30）**：deliveness 换来的是“每个发射点未被使用时也要安全”的审计义务，不能静默。三个已知发射点已全部收口：`airSaveErrReturnTraceIndex`（补 0 路）、`airArg`（给 undef）、`airErrReturnTrace`（核安全，不需 0 路，见 R2-32）。新增 AIR tag / 改发射点时必须逐个复核；清单与口径已写入 spec §5.6、guide §7、术语表 `deliveness` 行。

**R2-30（潜在正确性 · 改动不完整）**：tuple 布局的对齐源被改成 `fieldAlignment`（`llvm.zig:3363`，`lowerType` 路径），但 **`lowerValue` 的 tuple 常量路径（`llvm.zig:3989`）与 debug type（`llvm.zig:2326`）仍用 `abiAlignment`**。
已证实 `Type.fieldAlignmentInner` 对 `tuple_type` 会读 `tuple.aligns`（`declared_aligns`），而 **`z_lower.zig:1119` 正是用非空 `field_aligns` 造 frame tuple**。
若某个带声明对齐的 tuple 被当作**常量值**降低，类型布局（用 `fieldAlignment`）与常量布局（用 `abiAlignment`）会不一致，撞上 `assert(fields[i] == structTy.structFields[i])`。
当前 frame tuple 只作类型用、可能不触发，但属“改了一半”的隐患。建议 `lowerValue`/debug 路径同步换成 `fieldAlignment`。

**R2-31（port 脆弱性 · 全程序生效）**：`llvm.zig` 新增的 `zTerminatorFollowedByLabel` 在“终结符后跟随非 `z_label` 指令”时 **`std.debug.panic`**，且该判定 **不限于 z_fn**（`ret`/`ret_safe`/`ret_load`/`trap`/`unreach`/`br`/`cond_br`/`switch_br`/`loop` 全部接入）。
上游语义是“遇终结符即 `return`”（宽容地丢掉后续）；新语义把“终结符后有其它指令”当成降级 bug 直接 panic。
对一个良构 AIR 而言这条不变式大概成立（编译器自举 + 518/518 通过侧面佐证），但这是对上游的全局行为加严。建议要么把 panic 限定到 z 函数/仅当 `is_z_fn`，要么至少把该不变式写入文档。 → **✅ 已处理 2026-09-30**：`zTerminatorFollowedByLabel` 改为按 `is_z_fn` 首行早退，非 z_fn 回到上游语义（终止符即结束 body，不检查追随者，静默 stop）；z_fn 内仍保持“只有 `z_label` 可跟随，否则 panic”。考证：`z_label` 只由 flat emitter（`lowerBody`，仅 `is_z_fn` 调用）合成，plain-fn 分支只跑 `expandSpawn` 不产 `z_label`；label 块背靠背发射，故某区域以终止符结束时，下一区域的 `z_label` 紧跟其后，这正是需要 `continue` 的唯一情形。历史：`bf34da0f` 初版即 `print`+`return false`（当时已声明“非 z body 与上游一致”），`e1a3809e` 改成全局 panic 才引入过度收紧。

**R2-32（已核安全 · deliveness 副作用）**：`airSaveErrReturnTraceIndex` 在 `err_ret_trace == .none` 时新增“返 `intValue(field, 0)`”分支（字段确为整数 trace index，合法 ✅）。
但同组的 `airErrReturnTrace`（`llvm.zig:8172`）仍保留 `assert(self.err_ret_trace != .none)`。deliveness 下若 AIR 里存在 `error_return_trace` 而函数无 trace，该 assert 会响。
需确认 `error_return_trace` 在无 trace 时不会被 Sema 发射，或补同款 0 路。 → **✅ 已核安全（2026-09-30）**：`airErrReturnTrace` **不需 0 路**。Sema 只在函数确有 trace 时发射 `.err_return_trace`——`cc == .auto` 由调用方 param，`cc != .auto` 由 `setupErrorReturnTrace`（`PerThread.zig:2997`，条件 `any_error_tracing and has_error_trace and cc != .auto`）插入的 `set_err_return_trace` 序曲；后者是 `mustLower`（`Air.zig:1978`），deliveness 也照发，且插在函数入口支配所有读。实测 `.c` 函数（无 trace param）含 `@errorReturnTrace()` 的 AIR：`set_err_return_trace` 恒先于 `err_return_trace`（探针已删，非钉子）。故断言处 `err_ret_trace` 恒非 `.none`；保留断言以维持 fail-loud，不变式已作注释写入 `airErrReturnTrace`，审计清单同步更新（spec §5.6）。

**R2-33（悬空引用 · 注释）**：`airZLabel` 注释自述“isomorphic with master `airLabel` / `master label`”，但全树 **不存在 `airLabel`，也不存在 `label` 这个 Air tag**。
（`grep` 全树仅命中这两行注释本身。）属“引用不存在的上游对应物”的死指针，与 R2-01 同类。建议改为实名或不写。 → **✅ 已处理（`c598665a`）**：重写 airZLabel 文档为自述语义，删除 `airLabel`/`master label` 幻影引用。

**好消息（保留）**：`zPseudoResidue` 是干净的 fail-loud 回退（不是 `todo`、不是 `unreachable`，且带源码位置）；
`arch/{x86_64,riscv64,sparc64,wasm}/CodeGen.zig`、`codegen/c.zig`、`aarch64/Select.zig` 对新 pseudo-instruction 全统一 `unreachable`；
`airWrapErrUnionPayload`/`airWrapErrUnionErr` 的 `ret_ptr != .none` 守卫只影响“by-ref AIR 返回类型但 LLVM ABI 无 sret”这一 z 特有情形，上游不变。

### Group 6：构建与 runtime（`CMakeLists.txt` / `build.zig` / `dev.zig` / `main.zig` / `Compilation/Config.zig` / `zig_llvm.cpp` / `lib/std/ztask.zig`）

**R2-34（潜在缺陷 · 应核）**：`Compilation/Config.zig` 的 `use_llvm` 短路 `if (target_util.hasLlvmSupport(target, target.ofmt)) break :b true;` 放在 `options.use_llvm` 与 `build_options.have_llvm` 判定之前，
**只查 target 能力，不查本二进制是否链了 LLVM**。后果：用 `-Denable-llvm=false`（`build.zig` 注释自己推荐的“无 LLVM 上游对比构建”）编译的二进制，碰到有 LLVM 支持的 tripe 依然会 `use_llvm=true`，后果是在运行时才发现 LLVM 不可用。
同理 `-fno-llvm`（main.zig 静默忽略）在 `-Ddev=full` 下也不再能关掉 LLVM。LLD 短路（`if (use_llvm) break :b true;`）同理未查 `build_options.have_llvm`。建议短路加上 `build_options.have_llvm` 前提。 → **✅ 用户裁定 2026-09-30**：按设计，本 fork 只考虑 LLVM+LLD 强制启用，不作修改。可关闭。

**R2-35（低 · 边界）**：`lib/std/ztask.zig` 的 `alloc_size: u32` 无对应的注释/值检查。`alloc_align` 有“32 位够用”的论证，但 `alloc_size` 没有；若帧 >4GiB 会截断，`Task.free` 按截断值释放。实际不可达，但口径宜补。
→ **✅ 已处理 2026-09-30**：补 `alloc_size` 的“32 位够用”注释，与 `alloc_align` 平行——真正收窄在 spawn lowering（`z_lower.zig:3723` 的 `@intCast`），帧 >4GiB 在 safe 构建即 trap；实际不可达。仅注释，行为 Δ0。

**R2-36（命名纪律 · 构建文件）**：构建/入口文件注释里的不透明代号与 doc 指针：
`CMakeLists.txt:49`（`V64 lesson`）、`src/dev.zig:80`（`review §12.6`）、`src/main.zig`（`linker slimming (B)`）；
以及 `CMakeLists.txt:42` 的 `docs/conventions.md §6`（源码/构建注释引 doc 文件，与“源码注释不引 doc”同精神）。同 R2-24，建议改为实述/rationale 内联。 → **✅ 已处理（`c598665a`）**：`V64 lesson`/`review §12.6`/`linker slimming (B)` 与 `docs/conventions.md §6` 指针全部改为 rationale 内联。

**R2-37（观察 · 白名单可泄露）**：`src/dev.zig` 的 `llvm_only` 特性开关以 `else => Env.full.supports(feature)` 收尾，
即**未来新增的 feature 会默认在 `llvm_only` 下被启用**，与“只留 LLVM/LD”意图相反。建议改为 `else => false`（或对新增 feature 强制显式归类）。 → **复核 2026-10-18：不改，记录口径**。该 `else` 是上游 Env 的**委托惯用法**（上游各 env 亦写 `else => Env.<更宽 env>.supports(feature)`，见 `15a2fd51:dev.zig`）；`llvm_only` 的定义是“除 LLVM 后端与 LLVM 系链接器外全保留”，改 `false` 会把命令、`sema`/`ast_gen`/`incremental` 一并砍掉。真实泄漏面只在**新增 feature** 上，处置 = 拉上游时把 `Feature` 增量逐个显式归类（已写入 `zpass-port-checklist.md` 的 `src/dev.zig` 行）。

**R2-38（观察 · 故意）**：`src/zig_llvm.cpp` 把 `assertions_on` 从 `#ifndef NDEBUG` 改为**恒 `true`**（作用两处 `VerifierPass`，已确认仅 2 处）。
这是 liveness 移除后的替换门（LLVM verifier 常开），release 下也有验证开销；注释已说明为有意。仅记录。

**好消息（保留）**：版本策略（`0.15.2+ztask.<hash>` 建元数据、semver 优先级等于上游）注释自洽且有因；`build.zig` 拒绝 `llvm_only + !enable_llvm` 的错误配对（早失败）；
`dev.zig` 的 `llvm_only` 与 `bootstrap` 并列、结构对称；`ztask.zig` 头部字段逐个写明“为何 32 位/为何不读 offset”且把名字契约指向 `z_lower.TaskHead.resolve` 与 `tests/task-head-layout.zig`（实文件，无死指针）。

### Group 7（收尾专项）：`z_lower.zig` B 轮 —— 重点机制审读

> A 轮（架构层）已在 §8 完成。本轮 B 轮先深读了**正确性骨架**（Part 15 `RefWalker`、Part 16 `ZSnapshot`/自校验族）与 Part 19 发射器入口，并对全文做了风险模式扫描（`catch`/`.?`/`panic`/递归/魔术值）。
> 结果：骨架机制**设计优秀、防御密**；发现集中在少数低危项与文案/一致性。逐行全量审计（尤其 Part 18/19 约 3500 行发射器）仍是单独工作量，本报告不声称已覆盖。

**好评（保留 · 这是全 diff 质量最高的部分之一）**：
- **`RefWalker`（Part 15）**：反射枚举 `Air.Inst.Data` 成员的 `Air.Inst.Ref` 字段作为操作数槽（既不漏也不造）；`Index` 字段=容器、整数=载荷的约定写死；
  另有 **`collectUnenumerated` + comptime `@compileError`**：任何“持有 ref 但反射走不到”的 Data 字段直接编译失败，从根上堵死“漏算操作数”。
  `container_fields` 登记表要求每个 `Index` 容器字段列出读者；`payloadWindow`/`narrow_window_tags` 有 `check-air-data-lockstep.py` 锁步门。
- **`ZSnapshot`（Part 16）**：全量拷贝 tags/datas/extra + 回滚；`BodyRef` 用 offset 句柄，`restore` 是唯一缩短长度处，跨界的句柄会在 `BodyRef.get` 响亮报错（不会悬垂）。
- **`assertLowered`/`assertEmitOrder`（Part 16）**：成功路自校验——操作数引用完整性（悬垂/乱序即 false→回滚）、残留伪指令检测、真发射序 DFS。
- **`TaskHead.resolve`**：逐个头部字段按名解析并与布局常量比对，重命名/重排会响亮失败。
- **`gateFail`/`assertAlways`**：**恒开**（不被 `runtime_safety` 编译掉），并写明“`unreachable` 在 Release 构建里是 UB”的因。
- **Part 19 标签集审计**：`auditTagSet`/`auditTagSetsDisjoint` + `tag_count`，标签集漏成员/重叠/上游新增 tag 未归类均**编译失败**。
- **comptime 布局 pin**：`Index`/`Ref` 均 4 字节在编译期钉住（护住全文件 ~28 处 `@ptrCast`）。

**R2-39（低 · 静默）**：`z_lower.zig:7766/7767` 对 `zcu.z_frame_ty_of.put(...)` 用 `catch {}` 吞掉 OOM。纯备忘表，但属“静默失败”（低内存下缓存少项）。建议至少 `catch |e| log`。 → **✅ 已核（2026-10-18）**：`catch {}` 已不在树内（`z_lower.zig` 全文件 0 处）；现为 `try zcu.z_frame_ty_of.put(...)`（`:8505`/`:8506`）且在 `zcu.comp.mutex` 锁下——随 OOM 错误传播收紧一并消失（本文件里的 `catch {}` 类静默收尾已整体清零）。

**R2-40（观察 · 开销）**：`zLowerFnBody` 每个函数最多做两次**全 AIR 快照**（tags+datas+extra 三数组全量拷贝）作为回滚手段。大函数下是 O(n) 内存/拷贝；
设计上有因（回滚契约），但若将来在意编译性能，可收窄为“只快照被改动的区间”。目前不构成问题。

**R2-41（极低 · 静默降级）**：`assertLowered` 的 `bodies.items.len > 1024` 直接 `return false`（当作形状不支持而婉拒）。恰有一千个以上嵌套体的合法 actor 会被当成“未支持形状”；实际不可达，记录口径。
→ **✅ 已处理 2026-09-30**：把裸 `1024` 提为具名 `max_bodies`，并注明它是**防御性工作上界、非形状检查**（超界即婉拒，由调用方显式拒绝）。仅命名/注释，行为 Δ0。
→ **后续订正（2026-10-18）**：该上界被证伪为**形状悬崖**（发射体入口分派每站一臂 ⇒ 站数 ≥1023 命中）而非工作量网，已整体删除（`e0ab7769`，回归钉 `tests/many-stations-wide-dispatch.zig`）；`max_bodies` 现全树 0 处。详见本文件 `assertLowered` 观察 1 与 `zpass-open-issues.md` 的“宽分派形状悬崖”。

**R2-42（一致性 · 低）**：文件里 6 处直接 `std.debug.panic`（头部 prologue ×3、终序钩后×1、splice×1）旁的命名助手（`ice`/`gateFail`/`assertAlways`）并未被统一使用。两者都响亮，但风格不一致；建议统一走助手。
附：`z_lower.zig:2279/2807/3474/4248` 的散文里用了 `TODO` 一词（实指 codegen 的 `todo()` 回退，非任务标记）；grep 型工具会误报，可改为引号/改写。 → **✅ 已处理（`c598665a`）**：5 处裸 `std.debug.panic` 改走 `ice`；4 处散文 `TODO` 改引 `todo()`。

### 2026-09-30 追加：任务头 store 防护覆盖复核（用户令）

用户问 `state` 的另一条带 payload 变体 `resuming` 是否漏防。复核 `std.ztask.Task` 头定义与 `zCheckReservedTaskStore` 的指针链走法：

- 头字段共 6 个：`ctx`（用户可写）、`entry`、`alloc_align`、`alloc_size`、`state`、`canceling`（后五者保留，与 `z_task_reserved_fields` 一一对应，**无遗漏**）。
- `state` 的 payload 走法**不是特判**：守卫沿 `struct_field_ptr*` 链回溯，先命中 union 变体（`done`/`resuming`），再上溯到 task 头的 `state` 字段名 ⇒ 命中保留表。故 `state.done = x`、`state.resuming = x`、整 union `state = .{...}` 三者皆拒（探针实测，`state.resuming` 与整 union 均报 `cannot assign to @Task().state`）。
- `ctx` 的嵌套写（`t.ctx.field = x`）正确放行：链上 `struct_field_ptr(task, ctx)` 命中 task_ty 但字段名 `ctx` 不在保留表，函数 `return` 放行。

结论：**无漏防**。原 `rej-task-state-payload-store.zig` 只钉了 `done`，本轮补 `tests-reject/rej-task-state-resuming-store.zig` 钉 `resuming`，证明守卫对 union payload 通用而非特判。探针已删。

### 2026-09-30 追加：already-failing 的函数为何仍进 codegen（z_lower 残留伪指令）

背景：R2-29 把 liveness 收窄时，reject 19/62 崩在 `Liveness.analyze` 的 z-tag `unreachable`（本函数 AIR 仍带 z tag 却跑了 liveness）。

- **"分析失败"指 Zcu 全局**：`zLowerFnBody` 的 already-failing 判定是 `zcu.failed_analysis.count() != 0 or zcu.transitive_failed_analysis.count() != 0`，即"整个编译已有至少一处失败"，**不是**"本函数的 z_lower 拒绝"。本函数自身的 pass 拒绝走 `else` 分支，正常 `sema.failWithOwnedErrorMsg` 报 `z pass could not lower X`。
- **为何进 codegen**：already-failing 分支只 `log.err("...(already failing)")`，**不挂 Sema 错误、返回成功**；`analyzeFnBody` 随后无条件 `queueJob(.codegen_func)`（`PerThread.zig:1748`）。于是"AIR 有残留伪指令、但本函数分析算成功"的函数流入 codegen。
- **与自身声明矛盾**：PerThread hook 处注释本意是"残留伪指令在函数源处报（AnalysisFail channel），不泄漏到后端"；log-only 为避免二次报错，却让伪指令泄漏到后端。安全网 = 后端 `zPseudoResidue`（`llvm.zig:4833`，报 "was not lowered by the z pass (usually a consequence of an earlier error)"）+ 本次 `Air.hasZTag` 的 liveness 跳过。
- **上游无对应**：上游没有 z_lower，原则是"要么完整分析、要么记为 failed 因而不 codegen"，从不 codegen 畸形 AIR。继续分析/编发"独立"函数（收诊断、支持增量）是上游模式，但"分析成功而 AIR 不完整"是 fork 特有。
- **处置（2026-09-30 已实施）**：`zLowerFnBody` 在 already-failing 分支改为 `return error.AnalysisFail`（**不挂第二条诊断**）。调用链 `ensureFuncBodyUpToDate` 发现该 unit 不在 `failed_analysis` ⇒ 记为 `transitive_failed_analysis`；`analyzeFuncBody` 在 `analyzeFnBodyInner` 返回错误后不再排 codegen。清编译仍照旧在函数源处报 `z pass could not lower`。实证：回退该行重编后，reject 有 21 例后端 backstop 报错（annotation `uncovered=21`）；修复后 `uncovered=0`。新增门 `work/tools/check-pseudo-residue.sh` 钉住“后端 backstop 不得出现”。
- **未决细节**：reject 侧 annotation `uncovered=0` ⇒ 后端 `zPseudoResidue` 未额外报错——该 body 要么只含 pass 的 `z_label`/`z_br`/`z_condbr`（后端能处理）、要么 codegen 被跳过；`isZFn` 未拦住的可能解释是 failed nav 上 `navValue().typeOf()` 不可靠。`Air.hasZTag` 直接读 AIR，规避了此问题。

### 2026-09-30 续：R2-25 / R2-30 落地与 tuple 字段对齐全路径审计（用户令）

**R2-25 ✅ 已处理**：`Air.mustLower` 把 `.z_yield` 从“纯值”组（`false`）移入“副作用必降”组（`true`，与 `z_call/z_spawn/z_resume/z_cancel` 同组），并写明“挂起是副作用；泄漏时走到后端响亮的 residue 回退而非静默丢弃”。`.z_task`/`.z_task_ty` 留 `false`（纯值）。带 z tag 的 body 跳过 Liveness，故只影响 `genBody` 的泄漏回退；合法程序零行为差异。全套 518/62/63 绿。

**R2-30 ✅ 已处理**：`lowerValue` 的 tuple 常量路径与 debug type 改用 `ty.fieldAlignment(i)`，与 `lowerType` 一致（vendor 三处皆 `abiAlignment`；fork 只改了 `lowerType`，本次补齐）。`isByRef` 的 tuple 分支不算偏移，无需改。全套绿。

**tuple 对齐 feature 审计（R2-30 牵出）**：fork 给 tuple 字段加 `aligns`（frame 需表达 local 的 `align(N)`），按数据流全查一遍，结论与处置如下。
- 表示/去重 ✅：`TupleType.aligns` + `TupleTypeInit.field_aligns`（断言等长）+ `getTupleType` 打包（全 `none` 归一为空，旧字节不变）+ `extraTypeTuple` 回读 + hash/eql 含 aligns（空时 hash 不变）+ `Key.TupleType` 空对齐。非空 `field_aligns` 唯一产出是 `z_lower FrameLayout.tupleType`，其余调用点全走默认空。
- 布局数学：`fieldAlignmentInner`（max 自然/声明）✅；`abiAlignmentInner`（计入声明，含零尺寸 runtime 字段）✅；`abiSizeInner` 经 `structFieldOffset`——**有缺口，已修**（见下）。
- **缺口（真 bug，已修）**：`Type.structFieldOffset` 的 tuple 分支把“零尺寸”等同“comptime”一起跳过（先跳过再读对齐），而 `lowerType`/`abiAlignmentInner` 先读声明对齐再判零尺寸。frame tuple 的字段全 `.none`（强制 runtime），故 `var z: [0]u8 align(64)` 的 slot 会让 Zig 侧 size/offset 与 LLVM 结构分叉。实证（探针，`var a: u32` + `var z: [0]u8 align(64)` + `var b: u32` 跨挂起）：修前 frame tuple `struct {u8,u32,[0]u8,u32,usize}` 的 LLVM 结构 128B（含 `[56 x i8]` 垫片），而 `spawn_alloc` 只给 `head64+frame24=88B`（`structFieldOffset` 跳过 f2 的 align 64）；GPA 掩盖，紧凑分配器必越界。修后 `spawn_alloc` 为 `64+128=192B`，IR 与行为一致。修复只把 comptime 与零尺寸 runtime 分开（后者仍计对齐/进位、不计尺寸），用户 tuple 无 runtime 零尺寸字段（Sema 归为 comptime），行为 Δ0。全套绿。
- 钉子：新增 `tests/frame-align-zero-sized-cross.zig`（零尺寸对齐 slot 夹两有值 local；断言地址对齐/值正确 + `alloc_align==64`/`alloc_size==192`，修前为 88，直接判别）。PASS。
- 补齐（用户令，低危一致性）：`Tag.encodings.type_tuple` 的 schema 补 `field_aligns: ?[]Alignment` + 条件式 config（照 `type_struct` 写法；逻辑描述，打包细节由 `Alignment.Slice` 负责）。该 schema 无运行时序列化消费（仅 comptime 校验 + x86_64 自举 `dbHelper` + `Payload()` 取 `.payload`），故纯文档/防未来序列化漏字段。重建 OK，frame-align 家族 4/4。`lowerValue` 的零尺寸跳过保持上游原样（frame 从不作为常量值 lowering，不可达）。

### P2 批处置（2026-09-30 深夜，用户令并入 z_lower_fns + 死文档）

- **R2-20 ✅**：三处 `"function is a z_fn..."` 收单为 `Sema.failZFnOrdinaryCall` helper（`zirCall`/`zirBuiltinCall`/`analyzeCall` 改走它）。手动验证诊断原文仍触发；全套绿。
- **R2-23 ✅**：`TODO: Sema-level memo` 系 stale 注释——memo 已存在（顶部 fast path + 实例化后写 `zcu.z_task_ty`），删 TODO 留实述。零行为。
- **R2-22 ✅**：`zCallExpand` 在 `analyzeCall` 后加 `assert(block.instructions.items.len >= call_start)`，把“只追加” port 不变式变响（上游若重用/回填，此处先响而非静默错切）。
- **R2-19 ✅（reasoning 关闭）**：`zfn-inferred-errset-*-cross` 四例恰为 shadow 触发条件（泛型 `anytype`/`comptime T` + 推断 `!@TypeOf`/`!T`），且创建无条件；若注册缺失则 UserRet 回退 ActorRet，`try r1.state.done` 编不过——通过即钉住，无需新测试。
- **R2-21 ✅（reasoning 关闭）**：skip 分支不可达——AstGen 只在 `z_call` 站点后发射 drain（`AstGen:10500`），Sema 按序分析且 pseudo-instruction 创建无条件覆盖 `z_last_zcall`，配对是构造保证；正向由 cancel/defer 测试覆盖。用户代码无法构造反向触发，故不写不可达测试。
- **R2-16 ✅（reasoning 关闭）**：注释已明示 upstream-pristine（不动上游 `analyzeCall`），抽共享函数违背既定 port 策略；泛型 z_fn 测试（返回值依赖泛型参，必走 poison 臂）即锚点，分歧会以类型/值错显形。
- **R2-17 余项 ✅（确认暂缓）**：register 链键各异（`func_instance`+`shadow_owner` vs nav-only）、`comp.mutex` 作用域与 `zGetTaskInfo` 时机牵连，报告“收益/风险比不高”结论仍成立，不动。
- **z_lower_fns ✅（死表移除）**：`Zcu.z_lower_fns` 只写（`put`）不读（无 `get`，全树三处：声明/`put`/`deinit`），删字段 + `deinit` + `put` 块 + 随之无用的 `gpa` 局部。本地 `record` 仍被读（计数/形状判定），保留。
- **死文档 ✅（扫完干净）**：源码 `docs/` 命中仅构建路径（`Compilation:docs/main.js|wasm`）与外部 URL（clang/gcc/git），无死指针；`.md` 引用零。
- **Test 锚点 saga（教训）**：删 `Zcu` 的 `z_lower` 导入后单测 63→53——`z_lower` 不在 test 构建图中（PerThread 未被 test 遍历），且空挂 import 不触发语义分析（lazy），必须有 USE 才注册 test 块。加 `test "z_lower unit tests are reachable"` 锚点引用 `ZFnRecord`，回 64/64（53+10 恢复+1 新锚）。结论：test 发现要 USE，桥必须显式钉。
- **验证（指纹 `ae00f60d`，stage3；test 锚点不进生产）**：正向 **519/519**、reject **62/62**（双门 OK）、单测 **64/64**、锚点 **76/5/0**。

## 2026-10-12 — `z_lower.zig` 完整精读（Part 17/18）

> 承接 R2 全清后启动的逐行精读。方法：逐行读 + 不变量交叉验证（AIR 形状 / `extra` 索引 / 标签集 / 偏移数学 / 锁 / 生命周期）+ 测试对照；发现落 `R3-`（与 `R2-` 区分）。
> 本段覆盖 **Part 17 展开机制（2520–3952）** 与 **Part 18 `LowerWriter`（3953–4249）**；Part 19 flat plan（4250–7788）待续。
> 总体印象：Part 17 的 decode/synthesis 分离（所有跨 `addExtra` 的切片在读前 re-fetch、索引写、owned 拷贝）执行得很严格，且每处都带“为何”注释；`BodyRef` 越界即 `ice`、`verifyLoweredAir` 全程 fail-loud。发现集中在“剥空的 instrument”与“上限/参数残留”。

**R3-01（死代码 · 低）**：`Survey.run` 末尾 2679–2695 的“In-arm tag forensics / Container forensics”循环——读 `tags`/`body_of`/`bodies` 算出 `owner`/`owner_body_idx`/`cond_body_info`/`body_owner_inst` 后**什么都不做**（无 log、无写入，结尾 `if (...) continue` 两条路等价）。注释自认 “resident, zero behavior”，显然是剥空/未完成的 instrument。建议删除，或补回它本应产出的结构 gate 输入。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：删除死循环（连带两条注释）。`body_of` 仍被 `bodyOwnerOf`/`assertEmitOrder`/loop-carried 三处使用，未受影响。

**R3-02（一致性 · 低）**：`locatePseudoRec` 的深度上限是 **8**（`z_lower.zig:3228`），而其余所有 walker 一律 **64**（`verifyBody:895`、成员检查:2463、`findUnskippedRec:3188`、`walkBody:2724`），且 2463 处注释明确写着“上限必须与发射器的 64 一致，否则把发射器愿意铺的形状读成成员缺口”。后果：嵌套 9–64 层的 z_spawn/z_resume 会被 `findUnskipped` 选中、却 `locatePseudoBody` 定位失败 ⇒ skip（残留伪指令 → decline）。安全，但属**假性 decline**；应提到 64，或注明 8 的理由。
- **✅ 已处理 2026-10-15（`09bee04b`）**：取值 **64**，并把五个上限收敛为一个具名常量 `max_body_nesting`（`:88`，注释写明 survey 的 `.nest_depth` 是执行点、偏小即把发射器愿意铺的形状读成缺口、超限仍是响亮 decline）。`locatePseudoRec` 补上理由注释（reach 必须与移交 target 的搜索一致）。
- **后续（2026-10-15，`b51c7bee`）**：包线改为 **256** 层，并给 `.nest_depth` 加了专属报文（不再打印内部标签）。依据见下节「嵌套深度包线评估」的决定段。
- **证据（老二进制先证门、新二进制再证修）**：12 层嵌套的 spawn 站点探针（`tests-probe/deep-nest-spawn-12.zig` → 毕业后改名 `tests/spawn-deep-nesting-12.zig`）：旧二进制 **REJECT**，日志直指机制：`spawn skip: const alloc_loc = locatePseudoBody(sema, alloc_idx)` → `decline step=body-walk-tag tag=z_spawn`；新二进制 **PASS**（`pass=1`）。
- **包线实测（同形状二分）**：28 层 `if` 过、30 层起拒，报 `z pass could not lower z_call (nest_depth)`——即“每个容器 ≈ 2 层”的计数汇率下 64 ≈ 30 层构造，且超限是**可归属的响亮 decline**（不崩、不错码）。仓库测试最深约 4 层。故 64 保持；**128 无必要**（除非将来真出现 >≈30 层构造的真实程序：那只该连同边界测试一起有意拍板，而不是盲提；`OrderWalk`/`Survey.walkBody` 是包线本体，单提 locate 只会重现旧不一致）。

**R3-03（清理 · 低）**：`expandSpawn(pt, func_index, sema, decline)` 的 `func_index` 从未使用（`_ = func_index;`，:3481），两个调用点（:1398、:1421）仍传它。删参数即可。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：参数已删，两个调用点同步。

**R3-04（死代码 · 低）**：`verifyBody` 的 `seen` 参数与成员唯一性分支（:906–910）**恒不生效**——唯一入口 `verifyLoweredAir` 传 `&.{}`，递归只透传，`seen.len != 0` 永假。文档已说明“成员唯一性故意不查”，则该机制是残留，应删（参数 + 分支 + doc 句）。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：`seen` 参数、唯一性分支、`&.{}` 实参、递归透传全部删除；doc 句保留但去掉自引（改为“故意不查：重写会把一个值列在多条路上”）。

**R3-05（观察 · 极低）**：`expandDrive` 每轮首调 `verifyLoweredAir`（:2820），`expandSpawn` 无（:3480 的循环直接从 `findUnskipped` 开始）。差异虽无害（下一轮 `findUnskipped` 走 `BodyRef.get`，越界即 `ice`；末尾 :1427 还有整 AIR `verifyLoweredAir`），但两兄弟对称性不同，注释也未解释。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：选择补上而不是注释——`expandSpawn` 每轮首也调 `verifyLoweredAir`（沿用 drive 的理由：每轮改写 AIR、下一轮搜索要读它）。对称性恢复，开销与 drive 同量级；522/522 无假报警。

**Part 18 其余无发现**：所有 `append*` 助手均有调用（无死方法）；`appendZSwitchBr` 的 payload 尺寸有 `assert(items.len == first_word + payload_words)` 兑底，`caseExtraItems` 按字段序展开（不依赖 struct 布局）；`appendZSwitchBr` 的 `hint_bags = (n + 1 + 9) / 10` 与 `Air.SwitchBr` 的 bitset 打包一致。

## 2026-10-15 — `z_lower.zig` 完整精读（Part 19）

> 承接上节 Part 17/18。本段覆盖 **Part 19 flat plan / 发射器（4250–7788）**，并对 Part 15/16 的关键助手做契约交叉核对（`BaseRefs`、`compChildCall`、`emitEntryDispatch`、`decodeStationSite`、`FrameLayout`、`ZSnapshot`）。
> **结论：读出一个 P0 编译器崩溃（LLVM `Instruction does not dominate all uses`）和一个 P0/P1 门漏洞（`verifyEmittedBody` 的 CFG 不建 dispatch 边）——后者正是崩溃没被自家门拦住的原因。**

**R3-06（P0 · 编译器崩溃 / 假性 decline）**：`relinkSiteArgs`（`z_lower.zig:5644`）重写的是**全部** site 的 plan 实参拷贝，而不是当前 user 这一个。两个调用点都带 `site_of.contains(user)` 守卫但都没把 site 传进去：`placeReads`（:5702，机制 A）与 spill 重写（`emitPlan` :7603，机制 B）。同一个跨挂起值被两个站当实参时，按 AIR 索引先处理的那个站把自己的 load 盖进**两个**拷贝，于是另一个站的 setup store 读的 load 并不支配它。
- 实证（探针，`run-probe.sh`，日志 `work/log/run-probe-1015-1138*/`）：
  - `tests-probe/zcall-shared-arg-two-sites-seq.zig`（同一值 → 两个顺序站）= **CRASH**：`Instruction does not dominate all uses! %30 = load i32, ptr %11 / store i32 %30, ptr %40` + `LLVM ERROR: Broken module found, compilation aborted!`。注意日志里 `emit func=23032 bodies=5 sites=2` 已打出：flat 面**提交成功**，pseudo-instruction 残留兜底根本没触发。
  - `tests-probe/zcall-shared-arg-two-sites.zig`（同一值 → 两个 cond_br 臂各一站）= **REJECT** `emit_shape`，末条 decline 是 `emit-verify-dominance tag=store block=13`（`def_pos=41 def_block=9 use_pos=76 use_block=13`：else 臂 setup 读 then 臂的 load）。
  - `tests-probe/zcall-shared-spill-arg-two-sites.zig`（机制 B：普通寄存器 def）= 同款 REJECT（`def_block=8 use_block=5`），证明两个机制同病。
- 修法很小：`relinkSiteArgs` 收下 site（两个调用点手里都有 `user`），只重写该 site 的 `args`。函数上方注释 "only a read placed for that station may stand in for it" 已经写对了规则，是签名表达不了。
- 影响面：任何把同一跨挂起值传给两个 z_call 站的正规程序，顺序形态让编译器 abort，分支形态被误拒。当前证据是崩溃/误拒，**未观察到静默错值**——但这依赖 LLVM 自己报 dominance（见 R3-07）。
- 已登记：`tests-bug/zcall-shared-arg-two-sites-seq.zig`（CRASH）与 `tests-bug/zcall-shared-arg-two-sites-arms.zig`（REJECT）；修好后两例应升 `tests/`。
- **✅ 已处理 2026-10-15（`d9fe3009` + 测试升级 `11711695`）**：`relinkSiteArgs` 收下 pseudo-instruction，只重写该 site 的 `args`（两处调用点同步改；序言物化那几轮跨站点重写的是支配一切的序言材料，未动）。验证：三个探针 CRASH/REJECT → 全 PASS（`pass=3`）；两个 `tests-bug` 例 → PASS 后毕业为 `tests/zcall-shared-arg-two-sites.zig`、`tests/zcall-shared-arg-branch-arms.zig`、`tests/zcall-shared-spill-arg-two-sites.zig`（机制 B 那例从 `tests-probe/` 一并升级）；`tests-bug/` 回到空池。水线：519/519、62/62、64/64。

**R3-07（P0/P1 · 门漏洞：verify 的 CFG 不建 dispatch 边）**：`verifyEmittedBody` 用 `blockTargets`（:6691 附近）建块图，只认 `z_br`/`z_condbr`/`ret`/`ret_safe`/`ret_load`/`unreach`/`trap`。入口 dispatch 是 `appendZSwitchBr`（:4144）造的**上游 `switch_br`**（case body 在 `air_extra` 里、目标是 continuation 标签），`blockTargets` 不认它：它的后继只剩“顺序落到下一块”。少边 ⇒ `reachable` 是真实可达集的子集 ⇒ `dominates` 被高估 ⇒ `visible` 把 resume 边能绕过的定义当成可见。
- 后果：R3-06 的顺序形态**通过了** `verifyEmittedBody`（日志 `emit func=23032`），最后死在 LLVM 而不是在 pass 内 decline——恰好是这道门存在的意义（`emitPlan` 自己的注释："a structural mistake declines and falls back instead of reaching the backend as a broken module"）。
- 修法（二选一，推荐 a）：(a) 给 `blockTargets` 补 `.switch_br`/`.loop_switch_br` 分支：`unwrapSwitch(inst)` 遍历 case + else，case body 是单条 `z_br`（见 `appendZSwitchBr`），取 id 经 `label_block` 映射即可；else body 是 `unreach`，无边。(b) 或把每个 continuation 标签所在块显式列为 CFG 根。图只服务 dominance 判定，改完只会更严格。
- **✅ 已处理 2026-10-15（同 `d9fe3009`）**：选 (a)，并额外把"分支目标查不到 label 块"从静默跳过改为响亮（新助手 `branchTargetBlock` 直接 `gateFail`——缺边只会高估支配，正是这类洞的成因；`switchBodyTargets` 以同一规则解码 case body，嵌套 switch 递归）。门效证明（关键一步）：只装这一半（构建 `247335a9`）时，顺序探针不再到 LLVM，而是在 pass 内 decline：`decline step=emit-verify-dominance tag=store block=10`（`def_pos=35 use_pos=69 def_block=7 use_block=10`，dispatch 边使 block 10 可绕过 block 7 直达）。

**R3-08（P2 · 内部状态泄漏，兄弟站点已修）**：`decodeStationSite`（:1671–1676）在 `pt.ensureFuncBodyUpToDate` 的错误路上不删 `z_expand_active` 条目（`swapRemove` 只在成功路），后续同一 callee 的展开会读成 cycle 而 skip/decline。`expandSpawn`（:3586–3591）同样的 acquire，却在错误路上显式清理并写明了理由（"a failed wait must not leave the child marked as already being expanded"）。同一把守卫、两种清理纪律。
- 影响面：低（嵌套失败本身已经让编译失败，泄漏只改变后续站点的 decline 理由），但它违反兄弟站点自己声明的约束，也让后续诊断看不到真正原因。修法：照抄 `expandSpawn` 的 catch 块（重新加锁 → `swapRemove` → `return null`）。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：整个锁块重排成 `expandSpawn` 的形状（`defer unlock` 只在块级保留一次；wait 前手动 unlock；catch 里 lock→swapRemove→return；正常路 lock→swapRemove）。附带修掉下面 R3-10。

**R3-09（P3 · 文档与代码不一致）**：`FlatPlan.site_rank` 字段注释（:~4278）说 "Position of a suspend site inside `sites`, one past the entry, which is the index its continuation carries in the entry dispatch. The pc stores this value."，但 `planBuild` 存的是**0 基位置**（`sites.items.len - 1`），`resumePcRef` 在落 pc 时才 `rank + 1`（:~6218），`planAudit` 也是按 0 基 enumerate rank 比。注释描述的是 dispatch 索引（值 +1），不是存进字段的值。改注释即可。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：注释改为“0 基位置；pc 记的是 rank+1（dispatch 首项是 entry 标签），`resumePcRef` 落 `rank + 1`”。

**R3-10（P1/P2 · 并发 · 读 R3-08 时新发现）**：`decodeStationSite` 的原锁块用 `defer zcu.comp.mutex.lock()` 当“wait 后重新加锁”，但 defer 要到**作用域退出**才执行，于是 `ensureFuncBodyUpToDate` 返回后的 `_ = zcu.z_expand_active.swapRemove(interned_index)`（正常路）是在**未持锁**状态下改共享表；另一线程同时 put/rehash 即是数据竞争（UB）。`expandSpawn` 旁注释早已写明“wait 返回时锁是自由的，表只能在锁下再碰”，姐妹站点也确实是显式 lock→swapRemove。
- **✅ 已处理 2026-10-15（`a08fd1c3`）**：与 R3-08 同一处重排解决（正常路改为显式 `lock → swapRemove`，块级 `defer unlock` 收尾）。

**Part 19 其余观察（无需动作）**：
- `emitBody` 的 `.@"try"` 臂先发 `try_join` 再发多一个 `cont` 标签：错误路的 `br` 落到 `try_join`，而它紧接着就是 `cont`，两个标签串在一起（pass-through）。无功能影响，只是多一个空块。
- `switch_br`/`loop_switch_br` 在 `planBuild` 里领了 `after_label`（`planAudit` 的 fall-through 检查要求它存在），但发射器让 case body 直接 join 父体的 join，没有任何分支指向 switch 的 join ⇒ 每个 switch 白烧一个 label id。无正确性影响。
- `Emitter.emitBody` 的 `.loop_switch_br` 臂实际不可达：带任何 `continue` 的 labeled switch 必产 `switch_dispatch`，而 `RefWalker` 对它有意 abstain（:1986 注释）⇒ 提前 decline。tag 集合完整性需要保留该臂。
- `appendZSwitchBr` 的 payload 尺寸/`hint_bags`/`caseExtraItems`、`naturalPtrType` 的“自然对齐即事实”约定、`resolveIesUnion` 的 post-body memo 读取、`z_fn_task_types`/`z_frame_ty_of` 的三级回退、cancel-drain 接线 `ice`，逐条核对无异常。

## 2026-10-15 — 嵌套深度包线评估（`max_body_nesting`）

> 缘起：R3-02 收尾时问“为什么要有深度上限？源码有限深度，编译器自己设限是否不干净？什么程序会触发？触发会怎样？能不能去掉？”
> 结论先说：**上限不是防崩的**（上游 AstGen/Sema 在更浅处就先栈溢出，与 z pass 无关），它唯一的实际作用是**把“站点埋在深嵌套里”时的超线性编译时间关在笼子里**；但现值 64（≈29 层嵌套构造）比任何可观测断裂点都紧 20 倍，会拒掉本可正确编译的程序。建议**保留上限、把值提到 ≈256 层、并把 decline 诊断改写清楚**。

### 触发形状与触发后的行为

- 触发：**任一被 z pass 降级的函数体**（z_fn，或含 spawn/resume 站点的普通函数如 `main`）里，某个站点（`@yield`/`z_call`/`@spawn`/`@resume`）位于**多于 `max_body_nesting` 层容器**之内。容器 = `cond_br` 臂、`block`、`loop`、`try` 体、switch 臂；实测一个 `if (c) { ... }` ≈ **2 层**（cond_br + 其块作用域），所以 64 层 ≈ **29 层源码嵌套**。
- 触发后：**硬错误**，无静默错码、无回退：
  `tests-probe/deep-zfn-400.zig:6:1: error: z pass could not lower z_yield (nest_depth)`（位置=函数声明，`(nest_depth)` = survey 的 reason 标签）。
- 关键点：**survey 在超限处截断子树**（`walkBody` 直接 `mark(.nest_depth)` 返回）⇒ 荒谬深度的程序也是**秒级拒绝**（400 层 4s），不会把工作量花下去。

### 实测（构建 `ad512013` = 临时把 `max_body_nesting` 设为 1_000_000）

| 形状（源码嵌套 `if` 层数） | 默认 8MB 栈 | 1GB 栈 | 编译时间 |
|---|---|---|---|
| plain 函数（无 z pass 参与）100 / 600 / 800 | 过 / 过 / **崩** | 800、2000 过；5000 崩 | 恒定 3–4s |
| z_fn + 站点在**顶层**、嵌套深 400 | 过 | — | 6s |
| z_fn + 站点在**深处** 100 / 200 / 400 / 600 | 过 / 7s / 39s / 119s | 2000 超时（>600s） | 超线性 |

- 两形态阈值**完全一致**（8MB 栈：600 过、800 崩；1GB 栈：2000 过、5000 崩）⇒ z pass 的递归不是约束点，崩溃来自上游；`gdb` 停点 = `compiler_rt.stack_probe.zig`（栈探针），无 z_lower 帧。
- cap=64 时 `deep-zfn-5000` **仍崩（1s）**：崩在 AstGen/Sema，早于/独立于本上限 ⇒ **上限防不住崩溃**。
- 超线性只在“**站点埋在深处**”时出现（同深度站点在顶层：400 层 6s；埋在深处：38s）⇒ 嫌疑在“站点 × 块数”的每站点工作（liveness/spill/reloc/dominance 一类），已记为 R3-11。

### 评估与建议

1. **不能裸去掉**：去掉后 30–600 层这段“本可编译”的形状会变成“编译几分钟后崩在更深处”，比现在的秒级明确拒绝更差。
2. **现值 64 过紧**：实测 ≤120 层嵌套构造只需 ≤5s 且结果正确（100/600 层都能编译并跑对）；64（≈29 层构造）会拒掉机器生成的长 `else if`/分派链一类真实形状。
3. **建议取值 ≈256 层**（≈115 层源码构造）：4× 余量、最坏准入代价 ≈5s；超过即秒级 decline。
4. **建议改诊断**：`(nest_depth)` 是内部标签；应改成自解释串（如 `body nesting deeper than {max_body_nesting} levels is not supported`），常量直接进消息。
5. **文档口径**：常量 doc 应写明“这是服务包线（时间/工作量的承诺），不是崩溃防护——更深的输入由上游先崩”，避免下一位读者以为它在保护什么。
6. 若将来真要大幅提高包线，先做 R3-11（把“站点 × 深度”的代价压平），再谈取值。（**前置已满足**：R3-11 ① 与 ②④ 均已落地、深层轴已复测结项；包线已于 2026-10-18 取 **1024**（≈512 源级，换算比 2 体层/源级），见 `sessions/2026-10-18-pass-residual-and-envelope.md` ✓。）

**R3-11（P3 · 性能 · 评估时新发现）**：站点位于深嵌套内部时，z pass 编译时间随嵌套深度超线性增长（同形状：100 层 5s、200 层 7s、400 层 39s、600 层 119s；对照：站点在顶层 400 层 6s、无站点 400 层 3-4s），2000 层 >600s。当前 `max_body_nesting = 64` 恰好让该区间不可达，所以只有把上限调高（或去掉）才会暴露。建议后续用 perf 采样定位（嫌疑：每站点对各块/各段的重复扫描，或 `verifyEmittedBody` 的 dominance 检查按块数平方计费）。

- **定位（2026-10-15，eu-stack 采样；修法其后均已落地或作废，见下两条）**：临时把包线设为 1e6（构建 `e2a6224f…`，已回退）重现 400 层 `if`的 z_fn：站点埋深 **39.3s** vs 站点在顶层 **11.4s**（差 ≈28s）。用 `eu-stack -p <zig-pid> -d -n 30`（每 ≈0.85s 一次，无 `perf`/`callgrind` 可用）采到 46 样本（埋深）+ 9 样本（对照）：埋深样本 **87% 含 `z_lower` 帧，其最内 `z_lower` 帧 36/46 是 `parentBody`**，调用链 `emitPlan → spillAnalyze → useIsLoopCarried → stationRunsAfterUse → commonLoopBody → parentBody`，自耗时几乎全在 `body_of` 哈希查找（+wyhash）；对照组只 3/9 进 `z_lower` 且无一走 `commonLoopBody`。
- **机制**：`spillAnalyze` 是 `for order_walk.order.items |def| { for (0..inst_count) |user_idx| { … useIsLoopCarried … } }` 的 **N² 双重循环**，而 `useIsLoopCarried → stationRunsAfterUse → commonLoopBody(a,b)` 每次调用都从 `a` 沿 `parentBody`（每层一次 `body_of.get`）爬完整条祖先链（O(depth)）；只有一个站点时 `seg_of` 使几乎每对都进该分支。量级对上：约 1M 对 × 平均 ~200 层 ≈ 2×10^8 次 `body_of.get` ≈ 28s ✓。这也解释了对照组为什么还要 ~7s：N² 双重循环本身在，只是每对便宜；depth 把每对变贵。
- **修法建议（其后均已落地或作废：① `31775c83`、③ `0cf73c9b`、② 随 ④ 整段删除）**：① `commonLoopBody` 的祖先爬链换成**每体预计算的 loop-祖先链**（无循环时为空链 ⇒ O(1) 早退，彻底去掉每对的 depth 因子）；② `station_body`/`station_pos` 等与 use 无关的量提出 `for stations` 乃至双重循环；③ `body_of`/`pos_of` 的每用户查找在双重循环里重复，可按体缓存。①收益最大且最小。
- **与包线的关系**：256 层内（≈128 层构造）实测 120 层构造埋站 **5.7s** vs 顶层站 4.9s（差 0.8s），超线性区已被包线挡在**不可达处**；因此①应在“将来抬包线”之前做，而非现在（当前收益 <1s）。
- **① 已落地（2026-10-17，`31775c83`）**：`commonLoopBody` 的祖先爬链换成每体预计算的 loop-祖先链（无循环 O(1) 早退、否则 O(loop 深度)、零 `body_of` 查找）；同一条改动同时把宽度轴从 72s / 133s 压到 5s 级（见“z_fn 的代价还有一条宽度轴”条目的处置节）。**② 已落地（2026-10-18，`0cf73c9b`）**：`body_of`/`seg_of`/`pos_of` 改为按 AIR 索引稠密数组 ⇒ arms 5.03→4.11s、seq 5.71→4.00s、站点密集 26.84→5.68s；③ **已关闭** ✓（相位实测调用点 ≤2.5ms ⇒ nil，非外推的 0.3s ✓）；**⑥ 的 `.value` 半边已落地（`6a21d857`，站点密集 5.68→2.89s；`.local` 半边随后亦按实测关闭 ✓（≤1.0ms））**；**④ 已落地（`b047167e`：arms 4.08→3.97s、seq 4.02→3.84s，pass 不再含 O(defs × insts) 项）**；包线取值 **已定：256 → 1024** ✓（`a5fd8c08`）。（收尾见 `sessions/2026-10-18-pass-residual-and-envelope.md` ✓。）
- **深层轴已复测（2026-10-17，同机同形状）**：本条的 400 层埋站数字（39.3s / 11.4s）与 eu-stack 定位早于本轮改动，且当年的形状探针已不在树内 ⇒ 用 `work/tools/gen-deep-shape.py` 重建同形三档（埋站 / 顶层站 / plain 对照）在**同一台机器**上重测（两侧都需临时把包线抬到 1e6 的构建，用完即回退、指纹复原）：
  - **包线外 400 层**：埋站 **78.15s → 5.82s**（13.4×）、顶层站 **105.98s → 5.69s**（18.6×）、plain 2.66s ⇒ 两档**收拢到同一条线**（站点埋深不再有代价）；
  - **包线内 100 层**（shipped 二进制可直接测）：埋站 **2.967s**、顶层站 **2.966s**（差 **1ms**）、plain 2.534s ⇒ 与记录里“120 层埋站比顶层站贵 0.8s”同向对照，深度因子已消失；
  - 注意口径：旧记录与新读数**不同形状不同构建**，不可直接比大小；可比的是各自“埋站 vs 顶层站”的**差值**（旧 0.8s/27.9s ⇒ 新 1ms/0.14s）。
  读数与生成器见 `docs/zpass-perf-baseline.md` §2.6。本条**到此结项**（① 已落地、深层轴已复测）。


### 决定与落地（2026-10-15，`b51c7bee`）

按推荐采纳 **B（256 层）+ 自解释诊断**：`max_body_nesting` 64 → **256**，常量 doc 重写为“这是**工作量**包线、不是栈保险（上游更浅处先崩）、256 是测试最深形状的 4 倍余量”；`.nest_depth` 走专属报文
`z pass could not lower {tag}: control-flow nesting deeper than {d} levels is not supported`（其余 survey reason 仍打印标签）。

- 边界复验（新构建 `670edbb2…`）：同一形状 **60 层嵌套构造（≈130 层）由 REJECT 变 PASS**；**200 层构造（≈440 层）秒级 REJECT**，报文即上面那句。
- 水线：523/523、62/62（含全部门）、64/64、`tests-bug/` 空池。

**R3-12（P2 · 内联 pseudo-instruction 不可见 ⇒ 不透明拒绝）**：`inline fn` 里允许 `@spawn`/`@resume`/`@cancel`（AstGen 只把 `@yield`/`@task`/`z_call` 绑到 z_fn，未对 inline 设界），这些 pseudo-instruction 会被内联进**调用者**的 AIR，包在 `dbg_inline_block` 的 `air_extra` 窗口里。census 是平铺扫表（看得见：`is_z_fn=false pseudos call=1 spawn=1 resume=1`），但**展开器的两处结构遍历 `findUnskippedRec`（:3173）/`locatePseudoRec`（:3219）只下探 `block`/`loop`/`cond_br`，不认 `dbg_inline_block`** ⇒ 找不到 pseudo-instruction ⇒ 一个都不展开 ⇒ 残留后报 `z pass could not lower z_call: unknown`（`decline` 未记录，日志里没有任何 skip/decline 行）。
- 证据：同 body 去掉 `inline`（`direct-spawn-in-plain.zig`）= PASS；加 `inline`（`inline-spawn-into-plain.zig`）= REJECT；`--debug-log z_lower` 显示调用者的 census 那行。
- 意义：这是“为什么不能靠 AstGen/Sema 预打标”的直接证据（AstGen 看到的调用者没有 pseudo-instruction），同时是一处功能缺口：把“spawn+drive”助手标 `inline` 是自然写法，却得到不透明拒绝。
- 修法选项：(a) **支持**——两处遍历补 `dbg_inline_block` 分支（payload `{func, body_len}`，body 从 payload+2 起），并让写入侧 `ownerBodyOf`/`writeBodyAt`/`spliceAtLoc` 的 `.body` 分支认识 inline 体（它们现在按 `Air.Block` 解码，会把 `func` 当 `body_len`、body 起点错一格——locate 现在看不到 inline 体，所以这三处目前不会误读，属“一旦放开就会错”）；(b) AstGen 直接禁掉 inline fn 里的 pseudo-instruction（`ZFnScope` 加一个 inline 位 + 清晰报文，约 3 行）；(c) 暂缓。**推荐 (a)**：inline 与否不该改变 pseudo-instruction 语义，且 survey/emitter/plan 已能处理 inline 体，缺的只是展开器的两条腿。

**R3-13（P3 · 常开 tripwire 的臂覆盖窄于发射器）**：`verifyBody`（:896 起，唯一入口 `verifyLoweredAir`，每个被 hook 的函数都跑）只下探 `block`/`loop`/`cond_br`/`try`，不认 `dbg_inline_block`，也不认 `switch_br` 的 case/else 体（同样的窄臂也存在于 R3-12 的两处遍历）。后果是覆盖缺口而非错码：这些窗口里的越界成员/窗口不会被这道 tripwire 报出，交给后续读它的 walker（那里是 `ice`）。修 R3-12 时值得把“body 槽位集合”在一处枚举，三处遍历共用。
- **✅ 已处理 2026-10-15（`c3c4d549`）**：单体容器的集合已收敛到 `singleBodyWindow`（R3-12 同一提交），`verifyBody` 现在下探 `dbg_inline_block`（越界报文改为 `single-body window out of range`）；`switch_br` case/else 体仍不在这组遍历内（该位置现在只在 `singleBodyWindow` 的 doc 里声明一次：它们的体在 per-case extra，靠 residue 喊声拒绝而非错降）。

- **✅ 已处理 2026-10-15（`c3c4d549`）**：按 **(a)** 实现。新增 `singleBodyWindow`（单体容器层的唯一解码点：`block`/`loop` 的 `Block{body_len}` 与 inline 体的 `DbgInlineBlock{func, body_len}`，`len: u32` + `start: usize`），`findUnskippedRec`/`locatePseudoRec`/`verifyBody` 三处走同一个解码；写入侧 `ownerBodyOf` 转调 `ownBodyOf`，`writeBodyAt` 的 `.body` 路改走 `writeOwnBody`（重定向 payload 时**保留 inline 体的 `func` 字**）；`setPayload` 的 `ty_pl` 集合补 `dbg_inline_block`（原先直接 **ICE**：`gateFail("payload-carrying container tag only")`）。回归测例两例：`tests/inline-helper-spawn-resume.zig`（普通 fn 中内联助手：spawn+resume+cancel，两个调用点、其中一处在循环体内）、`tests/inline-helper-resume-in-zfn.zig`（z_fn 经内联助手驱动子任务）。

## 2026-10-15 — `z_lower.zig` Pass C 逐行精读（行 1–1713）

> 范围：Part 1 头部/导航、Part 2 AIR reader/prologue/terminal 族、Part 3 frame/task routing（BaseRefs/TaskHead/verifyBody/FrameLayout/FrameAccess/zLowerFnBody/residue 报告）、Part 4 门、Part 9 comp 助手、Part 10 `decodeStationSite`、Part 13 `ZSite`。
> 方法：逐行 + 不变量交叉验证（布局索引数学 / `@ptrCast` 尺寸与对齐 / 锁 / 越界与回落 / 诊断路径），并对可疑点做构造探针实证。
> 总体印象：Part 2 的 `BodyRef`/`BodyCursor` 借用纪律、`TaskHead.resolve` 的“按名证明而非按位信任”、`zLowerFnBody` 的三路由（leaf/comp 互斥、actor、plain）+ 快照/回滚 + 残留伪指令报告，读下来都自洽且有“为何”注释。发现的缺陷集中在“位图/索引空间上界”与“命名点名的残留集合”。

**R3-14（P1/P2 · 真缺陷 · 编译器 panic）**：`assertPrologueSeeded`（:264）用 `u64` 位图记录“该 base 的哪些字段已被写”，位来自 `seeded |= @as(u64, 1) << @intCast(field_index);`（:299）。`u64` 的移位量是 `u6`，字段索引 ≥ 64 时 `@intCast` 溢出：Debug 构建的编译器直接 panic（"integer does not fit in destination type"），Release 构建则移位未定义。而 frame 的字段索引空间就是**用户实参个数**（`pc=0`、参数 `1..n`），没有任何上界可依。
- 触发面两处（同一函数、不同调用点）：① `@spawn` 的实参元组 ≥ 64 项（frame 参数槽索引到 64，调用点 `:3928`）；② `z_call` 站点的用户实参 ≥ 64 项（调用点 `:6074`，`emitStation` 的子帧 prologue）。
- 实证（探针 `work/tmp/probe-args-63/64.zig`）：63 参数 **PASS**；64 参数 **panic**，栈顶 `z_lower.zig:299 in assertPrologueSeeded` ← `z_lower.zig:3928 in expandSpawnOne`。第二路（`work/tmp/probe-zcall-args64.zig`，64 参 child 经 `z_call`）同样 panic，栈顶同址 ← `z_lower.zig:6074 in emitStation`。
- 修法：把“一次性位图”改成**逐需求槽位查询**（新助手 `prologueSeedsField`：单次扫描 `insts`，看是否存在写入该 base 该字段的 store/`set_union_tag`）。需求槽位数极小（head ≤ 6；frame = `1 + param_count`），复杂度 O(需求 × 指令数)，无分配、无上界、无序依赖，且删掉了 `@intCast` 移位这一类 UB。
- 回归钉：`tests/manyarg-64-cross.zig`（64 参 z_fn；直接 spawn 钉 `:3928` 路，经 `z_call` 站点钉 `:6074` 路；两路各得 0..63 之和 = 2016）。修前形状即两探针的 panic 形状，判别力直接。

**R3-15（P3 · 诊断点名错）**：`countZPseudos`（:1498）与 `firstResidueTag`（:1511）把 `.z_task`/`.z_task_ty` 一并计为“残留伪指令”，但这两个是 R2-25 定性的**纯值**伪指令（backend 自己就能 lower，`mustLower=false`）。于是在一个**降级失败**的 z_fn 里，只要 `@task()` 出现在真残留伪指令之前，报告就会点名它。
- 实证：`@task()` + 200 层深埋 `@yield`（`work/tmp/probe-deep-task-200.zig`）得到 `error: z pass could not lower z_task: control-flow nesting deeper than 256 levels is not supported` —— 真正没展开的是 `z_yield`。
- 安全性论证：z_fn 的形状铁律（AstGen：“must contain z_call or @yield”）保证任何 z_fn 至少有一个真伪指令，故把纯值伪指令排除出残留集合**不会**让“该报未报”（只让点名正确）。
- 修法：两个扫描只计 `z_call`/`z_spawn`/`z_yield`/`z_resume`/`z_cancel`（doc 写明理由）。

**R3-16（P3 · 一致性 · 文件自述策略）**：`fieldPtrBase`（:681）的 `else => unreachable` 是全文唯一裸 `unreachable`，与文件自己写下的策略冲突（`:468` `gateFail` doc：“`unreachable` is undefined behavior in a Release-built compiler … 值位置也该用 `gateFail`”）。改为 `else => gateFail("field-pointer tag expected")`。

**R3-17（P3 · 一致性 · 静默失败类）**：`FrameLayout.advance`/`audit` 及同族前置条件（`appendPc`/`appendChild`/`childSlot`）用 `std.debug.assert`（14 处），而 `audit` 的自述失败模式恰恰是“`a boundary that disagrees with the list is a silent mis-offset rather than a visible failure`”，且它在生产路径上被调用（`emitPlan` 建帧处 `:7452`）。同族另一处：`appendZSwitchBr` 的 payload 长度对账（`:4244`，注释自述“gap … silently hands the reader whatever the other writer parked there”）。这些都在“每函数一次/每次 switch 一次”的量级，转 `assertAlways` 无成本顾虑，改为恒开。
- **不改而记录**：`:4792`（`subjectRedefinedBefore` 内的 survey 一致性断言）位于 R3-11 点名的 N² 循环内，恒开化会把一次廉价断言变成热路径分支，保持 debug 级；`:6175`/`:6177`（dbg 标签集成员）由 `comptime` 的 `auditTagSet` 证明，运行时断言只是文档，保持 debug 级（若要收紧，应直接改成 `comptime` 断言而非恒开运行时断言）。

**R3-18（P3 · 死指针）**：文件头的导航图与 Part 3 banner（`:17`、`:840`）写 `routeTopInst`/`seg*`，但 `routeTopInst` 全树仅此一处引用（符号不存在，疑似早期重构残留），`seg_of` 实际在 Part 17（`OrderWalk`，`:4504`）。改为 Part 3 实际内容（`BaseRefs`/`verifyBody`/`FrameLayout`/路由）。

**R3-19（nit · 观察）**：`emitTerminalSequence` 的 `outer_else: [6]`（`:770`）恰好被写满（canceling 臂 3 + hook 2 + join 1），无注释/断言兜住“再多一条就越界”。已补一句边界说明（不动代码结构）。

- **验证（指纹 `b3156eaf`）**：正向 **526/526**（含新钉 `tests/manyarg-64-cross.zig`）、reject 62/62（双门 OK）、单测 64/64、anchors 76/5/0；两条探针：64 参 spawn 与 64 参 station 由 panic 变 **PASS**（另测 63/128 参 PASS）；`@task()` + 深埋 yield 的报错由 `z_task` 变 `z_yield`。

## 2026-10-15 — `z_lower.zig` Pass D 逐行精读（Part 15/16：`Walker`/`visit`/`extra` 与 `ZSnapshot`/自检族）

> 范围：Part 15 `Walker`/`visit`（反射层 + 逐 tag 例外）/`extra`/`visitStationArgs`/`narrow_window_tags`/`dataHoldsRef`/`reportMissedRef`/`scanUnreportedRefs`/`walkUser`/`relinkSiteArgs`；Part 16 `ZSnapshot`/`assertLowered`/`assertChildren`/`assertEmitOrder`，并交叉核对 `verifyEmittedBody` 及其 `emitPlan` 调用点。
> 方法：逐行 + 三方对账（`Air.zig` 的 tag doc = **契约**、`Sema.zig` 的写入方 = **事实**、上游 `Air/Liveness.zig` 的消费方 = **参照**；注意上游对全部 z tag是 `unreachable`，所以伪指令载荷的读者只有本 pass）；可疑点全部做最小探针实证；性能问题用 `--debug-log z_lower` 的**日志时间轴夹逼相位**。
> 总体印象：Part 15「反射层管通用、逐 tag 例外管特殊、未知即 abstain」三段式、`extra()` 的“窗口内才读”纪律，Part 16 的自检族（结构 / 发射序 / 支配 / 残留伪指令）读下来自洽，**未发现错降**；新问题集中在 **skip 路径留下的 `.none` 槽**、**同一 word 的三方契约不一致**，以及一条**宽度代价**实测（补上 R3-11 未测的那条轴）。
> 本轮为**只读**（未改任何源码）：基线 HEAD `1456ee5e`、指纹 `b3156eaf`、水线 526/526、62/62、64/64、76/5/0。证据全在 `work/tmp/passd/`。（2026-10-16 记：该 scratch 目录与 `work/log/passd-audit-all/` 已随本轮 hygiene 清理 ⇒ 本节与各条目引用的探针/日志需按记录的形状重建。）

**R3-20（P1/P2 · 真缺陷 · 编译器 abort）：spawn 被 skip 后，`z_spawn` 的 `.none` 上下文槽走进 `Ref.toIndex` 的断言**

- **契约**：`Air.ZSpawn.ctx_value` 的 doc 明写「`.none` when `init_fn` is present」（`Air.zig:1331-1334`）；反向 `init_fn` 在上下文不声明 `init` 时为 `.none`（`:1335-1338`）。而 `Ref.toIndex()` 的第一行是 `assert(ref != .none)`（`Air.zig:1173-1176`）。
- **机理**：`visit` 的 `.z_spawn` 臂（`z_lower.zig:2105-2120`）注释自述 “visit all four slots”，第 4 槽正是 `ctx_value`，经 `slot()`（`:1798`）→ `value_ref.toIndex()` ⇒ walker 只要看到**带着 `init` 的存活 spawn 伪指令**就 abort。该臂只读前四个 word，`init_fn`（`.`none` 的常见侧：上下文无 `init`）从不被它读到 —— 这正是这条路今天才被发现的原因。
- **可达性**：正常路径下 spawn 伪指令在 walker 之前就被展开掉，所以该臂只在伪指令**存活**时可达，即 `expandSpawnOne` 的每一条 `spawnSkip` 路（`:3600-3878`，约 30 个原因；例如子帧越过 32 位分配尺寸检查 `frame_start + frame_size > maxInt(u32)`，`:3704`）。skip 本身是**设计内**行为（`z_lower` 自己的解码大量用 `toIndexAllowNone` + `spawnSkip`，如 `:3623`/`:3717`/`:3720`），所以“存活的伪指令必须能被 walker 安全读”是必须成立的。
- **实证（一对探针，唯一差别是有无 `init`）**：
  - `work/tmp/passd/probe-none-ctx.zig`（`ZTaskContext.init` 存在 + 子帧 `[4_294_967_270]u8`）：**rc=134 Aborted**；栈 `assert(debug.zig:559) ← Air.zig:1174 toIndex ← z_lower:1799 slot ← :2116 visit(fourth_ptr) ← :5715 walkUser ← :4655 countReads ← :7155 emitPlan ← :6924 lowerBody ← :1422 zLowerFnBody ← :3665 expandSpawnOne ← :3569 expandSpawn ← :1444 zLowerFnBody`（panic 发生在含 skip spawn 的那个函数自己的 `emitPlan` 里，遍历的正是它体里存活的 `z_spawn`）。
  - `work/tmp/passd/probe-none-ctl.zig`（同帧，无 `init`）：**rc=1**，`error: z pass could not lower z_call: spawn_shape` —— 干净拒绝。
  - 即：**同一形状，有 `init` 时崩、无 `init` 时按设计拒绝**，差异只在那一槽是否 `.none`。
- **面宽**：全文断言式 `.toIndex()` 只此一处（`:312`/`:329` 用 `orelse continue`、`:4673` 用 `orelse return`、`:6834`/`:6835` 是 option 且只记日志）；`toInterned*` 在 `z_lower.zig` 里 **0 次**出现 ⇒ 不存在“把 index 当 interned 解”的次生面。
- **建议处置（其后由下条落地）**：`slot` 改读 `toIndexAllowNone()` —— 对所有非 `.none` ref 语义完全一致（find/verify/replace 三态都不变），`.none` 落到“无操作数”。修后这里也**不改变过/拒**：`countReads` 会正常返回（内层 `.call` 的实参仍由 `visitStationArgs` 覆盖），随后同样落到 `spawn_shape` 的残留伪指令拒绝，报文与对照探针一致。顺带在 `.z_spawn` 臂补一句「`ctx_value` 在 `init_fn` 存在时按契约为 `.none`」，让注释与 doc 对齐。
- **处置（2026-10-16，`20abafb1`）**：按上述修法落地（`slot` → `toIndexAllowNone()` + `.z_spawn` 臂契约注释），并新增 reject 钉 `tests-reject/rej-spawn-skip-ctx-none.zig`。修前该钉 rc=**134**（栈与本节点逐帧一致：`Air.zig:1174 toIndex ← :1799 slot ← :2116 visit`），修后编译为同一 `spawn_shape` 拒绝且 annotation 门吻合。验证（指纹 `7b5d8915`）：正向 **526/526**（操作数审计 942/59,672/92/**0**）、reject **63/63**（annotation 64 matched / 0 mismatch，pseudo residue OK，guard coverage 30/25/0）、单测 **64/64**。
  顺带核对（不成账）：`z_spawn` 的 init 实参不进 walker，但它们是体内 `aggregate_init`/`struct_field_val` 链的结果 ref，提升/alloc 改写落在产生侧，故无 stale 面。

**R3-22（P3 · 一致性/文档 · 危险的死臂）：`z_call` 尾字的“三方契约”不一致**

- **契约**：`Air.zig` 对 `.@"z_call"` 的 doc 说「+ trailing unique inner `.call` **ref**」（`:918-923`；`ZSpawn` 侧同措辞 `:1314`）。
- **事实**：Sema 写的是**裸 `Air.Inst.Index`**：`sema.air_extra.appendAssumeCapacity(@as(u32, @intFromEnum(inner_idx)))`（`Sema.zig:7841`；spawn 前缀的那个 z_call 同法 `:8182`）。
- **两读**：`visitStationArgs`（`z_lower.zig:1934-1945`，真通路）按 **Index** 解（`@enumFromInt(...)`），再走内层 `.call` 的实参表；`visit` 的 `.@"z_call"` 臂（`:2100-2104`）按 **Ref** 解并送进 `slot()`。
- **为何今天无害**：本版指令 ref 是 **bit31 = 1**（`Air.zig:1173-1186`），裸 index 的 bit31 = 0 ⇒ 该臂把它解成“interned ref”，`toIndexAllowNone` 返回 null ⇒ 既不 `find` 也不 `replace`（`replace` 比 `operand_idx != replacement.old` 恒不成立）。所以这臂是**死读**，代价只有一次解码。
- **陷阱**：换一种读法就会变脸 —— 若按 Index 解并要求“内层 call 已是 body 成员”，`find`/`verify` 会永远找不到（内层 `.call` 被 Sema 从块流里剪掉、不属于任何 body，`seen`/`defined` 里都没有）⇒ `verify` 族会**拒绝所有含 z_call 的程序**。正确写法是让该臂显式 abstain（理由 `visitStationArgs` 的 doc 已写明：伪指令只是“站进”内层 call，不复制 ref），内层实参仍由 `visitStationArgs` 覆盖。
- **同族死码核对**：AIR 侧 `.z_task_ty` **从不产生**（`Sema.zirZTaskTy:7658-7663` 返回 `Air.internedToRef(task_types.task_ty.toIntern())`；`src/` 其余命中只有 Air.zig 自己的 tag 集与 `print_zir` 的 ZIR 分派）⇒ `visit`/`assertEmitOrder`/`non_register_tags`/`zpass_tags`/发射器 decline 组里的 `.z_task_ty` 全是防御项。`.z_task` **会**产生（`Sema.zig:7599`）且在 walker 之前被就地改写成 task 实参的 `.bitcast`（`z_lower.zig:7029-7035`）⇒ 无残留伪指令。

- **处置（2026-10-16，`38ec7dcc`，零行为）**：三处对齐数据模型 —— `visit` 的 `.@"z_call"` 臂不再把尾字当 `Ref` 送 `slot`，而是显式声明“本指令无自有操作数”（尾字是内层 `.call` 的 `Index`；用户实参由同一 `walkUser` 里的 `visitStationArgs` 走）；`Air.zig` 的 tag doc 从“trailing inner `.call` **ref**”改为“inner `.call` 的 instruction index（`Index`，不是 `Ref`）”并写明原因（内层 call 被剪出块流、无 body 拥有、实参留在其 arg table）；`Sema.zig` 两处发射注释同步。find/verify/replace 三态下与旧行为逐位等价（旧读法靠 bit31 巧合），但**陷阱来源已消除**：该臂现在不读任何 word，后人无从“顺手”把它改成“按 Index 解并要求内层 call 是 body 成员”。

**R3-21（P2 · 性能 · 实测，接住 R3-11）：z_fn 的代价还有一条“宽度”轴，256 包线不覆盖它**

| 形态（源探针） | 100 臂 | 200 臂 | 400 臂 | 700 臂 | 同形 plain 对照 |
|---|---|---|---|---|---|
| `work/tmp/passd/probe-zbulk-*`（每臂独立条件） | 6.51s | 22.46s | 133.96s | — | `probe-pbulk-400` **3.29s** |
| `work/tmp/passd/probe-cap-*`（700 臂共用同一条件：寄存器定义 ~4 个，survey bodies=1201、air_len=2824） | — | — | 72.18s | 354.48s | `probe-cap-400-plain` **3.49s** / `probe-cap-700-plain` **3.42s** |

- 对照恒定（≈3.4s，且不随臂数变）⇒ 增长全部来自 z pass；两条形态的指数都在 **2～3 之间**（zbulk：6.51→22.46→133.96；cap：72.18→354.48）。
- **相位夹逼**（`work/tmp/passd/timeline400.txt`，`--debug-log z_lower` 加时间戳）：2 秒内到达 1084 行日志，然后**整整 67 秒一行日志都没有**，之后是 alloc-promotion 的日志。空档前的最后两行是 `plan func=… air_len=2824` 与 `survey: func=… bodies=1201 yields=1 …`，空档后的第一行是 `alloc no segment: side=user tag=store member=0`。所以热点窗口**恰为** `order_walk` 构建 + `lowerTries` + `spillAnalyze` —— 与 R3-11 的 eu-stack 定位（`emitPlan → spillAnalyze → useIsLoopCarried → stationRunsAfterUse → commonLoopBody → parentBody`）吻合。
- **对 R3-11 前提的修正**：R3-11 只测了**深度**轴，并由“256 层内 120 层构造埋站 5.7s vs 顶层 4.9s”推出“当前收益 <1s”。**宽度轴当时没测**，而 `max_body_nesting` 只管嵌套深度 ⇒ 400 臂的体在**包线之内**就要付 70s（700 臂 354s）。因此 R3-11 ①（把 `commonLoopBody` 的每对祖先爬链换成**每体预计算的 loop-祖先链**）不只是“抬包线之前的前置”，它同时是这条宽度代价的修法；②（把 `body_of`/`pos_of` 的每用户查找按体缓存/提出循环）是第二档。
- **已落地（2026-10-17，`31775c83`；指纹 `2f239bc2`）**：两半都改了，宽度轴从 72s / 133s 降到 5s 级。
- **归因（临时相位计时器 + pair 计数器，构建 `db915eaa`，已删）**：72.04s 里 `spillAnalyze` 独占 **70.4s**（survey 2ms、plan-build 1ms、lower-tries 2ms、order-walk 4ms、promote 1ms），`verifyEmittedBody` 不在其中 —— 相位夹逼记下的“67 秒无日志空档”由此获得精确落点。pair 循环计数：`defs=408 × insts=2824 ⇒ pairs=1 152 192`，其中 **99.8% 进入 `useIsLoopCarried`**，而它当时的第一步 `subjectRedefinedBefore` 会**扫读用户所在整个 body**（脊上用户 ≈400 成员）⇒ ≈4.6×10⁸ 次哈希查找 ≈ 那 70s。
- **修法一（求值顺序，行为不变）**：`useIsLoopCarried` 先问廉价半 `stationRunsAfterUse`（两次位置查 + loop 祖先比较），`subjectRedefinedBefore`（整 body 扫描）只在必要时跑。布尔等价（`!A && B` ≡ `B && !A`），且**调用方的 pair 循环本身未动** ⇒ 每对的答案与 decline、报文逐位不变。
- **修法二**：`Survey.BodyInfo` 增 `enclosing_loop`，在全部体登记后**按 id 一趟**填好（`assert(parent < body_id)` 把“父先于子”钉成不变量）；`Survey.innermostLoop`（自身是 loop body 即返回自身，否则返回其 `enclosing_loop`）；`commonLoopBody` 改为**两条预计算链的锁步外走**：相等即真，否则较深一侧外走一格，任一侧为空即假 ⇒ “不在任何循环里”**O(1)** 早退（绝大多数 pair 的答案），否则 O(loop 深度)，且**零 `body_of` 查找**。旧实现按对从 `a` 沿 `parentBody` 逐层爬（每层一次哈希）—— 正是“站点埋在深处”条目 eu-stack 里 36/46 个最内帧落在 `parentBody` 的那条链。
- **等价性证据（Δ0 差分）**：临时以 `ZIG_CO_AUDIT_LOOP_ANCESTRY` 挂上旧爬链实现，两侧并算并要求逐位一致 —— 全量语料（538 例）+ 两个宽体形状（1.15×10⁶ 次查询）**零断言**；对照实现与计时器随后全部删除（源码 0 残留）。
- **残余（2026-10-18 普查后重述）**：pair 循环本身仍是 `defs × insts`（arms-400 实测 1.15s，即 5s 级耗时里的大头；每对 7 次哈希查找、一次 ≈130–150ns）。普查（`docs/sessions/2026-10-18-spill-cost-census.md`、`docs/zpass-perf-baseline.md` §2.7）把残余拆成四项并给出实测/外推：**② 稠密化**（已落地 `0cf73c9b`：arms 5.03→4.11s、seq 5.71→4.00s、站点密集 26.84→5.68s）、**④ 反向边索引**（已落地 `b047167e`：arms 4.08→3.97s、seq 4.02→3.84s；索引按指令序建 ⇒ 输出逐位不变；等价性经临时双向对照自检验证后删净）、**⑥ 屏障 O(1)**（`.value` 半边已落地 `6a21d857`：站点密集 5.68→2.89s，等价性经临时对照自检（Δ0）验证后删净 ✓ 成员枚举的性质改由 `InstTable.setFresh` 在登记处把关；`.local` 半边需每 alloca 的 store 列表，未做）、**③ 站点子树最大位置**（普查实测仅 0.3s / 站点密集 2.6%）**与 ⑥ 的 `.local` 半边、以及降级扫描的「每候选 × 全指令」`.find` 扫，均已按 2026-10-18 的相位计量关闭**：三者的调用点分别在 `spill`/`order`（≤2.5ms）与 `frame`（≤1.0ms）相位内 ⇒ 实测 nil（见 `sessions/2026-10-18-pass-residual-and-envelope.md`、`zpass-perf-baseline.md` §2.10）。**包线取值已定：256 → 1024**（换算比 2 体层/源级 ⇒ ≈512 源级；129/400 源级可编、400 层跑通、520 干净拒绝），常量理由按实测重写（旧注释引用的 pair loop 与 body-count 死网均已不存在）。**它们之后剩下的唯一超线性项 —— `verifyEmittedBody` 的支配检查（arms-400 884ms / seq-400 1042ms）—— 已于同日重写**：边表建一次 + 一次支配树（Cooper/Harvey/Kennedy）+ 前序区间 + 可见性谓词，替掉逐块割边可达性与逐块物化集合；对照自检（先以反转参照侧的阳性对照证明它确实在跑）在 538 语料 + 5 热点形状上零分歧，arms-400 3.97 → 2.79/3.16s、seq-400 3.84 → 2.82/2.88s，水线 538·63·64·8，指纹 `1fc4a77b`。
- **与包线的独立关系**：256 包线只管深度，宽度轴从来不在其覆盖内 ⇒ 本修法与包线取值彼此独立；“站点埋在深处”的深层轴机制同源（同一条爬链），已在 2026-10-17 复测（见上一条：400 层埋站 78.15s → 5.82s，与顶层站收拢到同一条线）⇒ **抬包线的前置已满足**，取值仍是独立决策（需宽 × 深同时在内的形状读数）。

**观察（记录，不改代码）**

1. `assertLowered` 的 `max_bodies = 1024`（`:2383`）：BFS 走的是**发射后**的体，而 `assertChildren`（`:2431`）只认 `block`/`loop`/`dbg_inline_block`/`cond_br`/`try`/`try_cold`/`try_ptr`/`try_ptr_cold`；发射体把源 `cond_br` 臂铺成 `z_condbr` + `z_label`（不认），而宽 `switch_br` 在发射体里**仍是 `switch_br`**（case 体被换成 `z_br` 到 label，见下条 `--verbose-air` 实测），`assertChildren` 同样不认它 ⇒ 400 臂（survey bodies=1201）与 1100-case 两条探针都照常编译。**现已关闭**：`assertLowered` 只在 z_fn 的 leaf/compositor/actor 路由上跑（`:1394`/`:1423`），而这三条路由的体已被发射器展平成 z 标签 + 一个入口 `switch_br`（实测五个真实 z_fn 体：`zfn-error-union.half`、`zcall-in-loop.worker`、`inline-helper-spawn-resume.cancellable/counter`、`inline-helper-resume-in-zfn.outer` —— 容器全为“一个 `switch_br` + z_*”），`assertChildren` 只认源容器 ⇒ BFS 计数恒 ~1；带 pseudo-instruction 的**普通函数**（如 `main`）根本不跑它（`:1425-1455`），因为 plain 体**不被展平**（实测 `main` 的 AIR 保留 `block`/`cond_br`/`try`/`loop`，交给普通后端 codegen），它的结构检查由 `verifyLoweredAir` + 残留伪指令检查承担。所以 1024 这条上界在当前设计里是**死安全网**。**（2026-10-18 更正 ✗：这个结论错了** —— 它只看 `assertChildren`（发射体里确实不认），漏了同一次 BFS 里的 **switch 臂展开**（`switch_br`/`loop_switch_br` 的每个 case 体都 append 一个体），而发射体的入口分派正是“每站一臂” ⇒ 上界在**站数 ≥1023** 时就命中：1100 个 `@yield()` 的合法 z_fn 实测被拒（`z pass could not lower z_yield: emit_shape`）✗。它不是工作量上界，是**形状悬崖**。**已删除**（`e0ab7769`）：BFS 收集的体是嵌套的、每个只入队一次 ⇒ 走查对 AIR 线性，无需上界；回归钉 `tests/many-stations-wide-dispatch.zig`（`inline for` 展开 1100 站，编译并跑对）钉住该形状。水线 539 · 63 · 64 · 8。）
2. skip 路径的诊断点名的是**留在体里的伪指令**（`z_call`）而机制在 decline reason（`spawn_shape`）；reason 字符串是源码条件原文（如 `if (frame_start + frame_size > std.math.maxInt(u32))`）。对维护者可读，对用户只有 `+ reason`，可考虑照 256 那条先例给用户可见的专属报文。
3. `.none` 合法槽在 walker 可达面里只有两处：`ZSpawn.ctx_value`（有 `init` 时）与 `ZSpawn.init_fn`（无 `init` 时），后者不被 `.z_spawn` 臂读取。文档写明“操作数恒 `Ref.none`”的 tag（`wasm_memory_size`/`work_item_id`/`work_group_size`/`work_group_id`，`Air.zig:837-914`）在 `z_lower.zig` 里 **0 次**出现 ⇒ 在降级体里会落到 walker 的 else 臂 abstain ⇒ decline（不是 panic）；`wasm_memory_grow` 出现在 `:2038` 的成员操作数组（其操作数是真 ref）。所以 panic 面**恰为 1 个槽宽**。
4. 读下来判为自洽、无需动作（覆盖记录）：`memberOperands` 的反射分派（Index 字段 = 容器名、整数 = 载荷、类型 ref 解 null）、`extra()` 的“窗口内才读” + `writableExtra`、`narrow_window_tags`（`:5289`）的成员精度窗口（`work/tools/check-air-data-lockstep.py` 钉住）、`dataHoldsRef`/`reportMissedRef`/`scanUnreportedRefs` 的“确认/abstain/受限”三态、`walkUser = visit + visitStationArgs`、`relinkSiteArgs` 的 `use_after_growth` 拷贝纪律、`ZSnapshot` 的 arena 标记 + 安装/回滚、`assertLowered` 的越界/重复定义/发射序/支配四段、`verifyEmittedBody` 的 label 分区 + 支配遍、`zLowerFnBody` 三路由与残留伪指令报告。

**R3-23（P2 · 合法程序被拒 · 已实证）：z_fn 体里的 `switch … continue :sw <操作数>`（状态机惯用法）被 pass 拒绝**

- **触发**：`sw: switch (x) { .a => continue :sw .b, … }` —— Zig 的 labeled-switch continue（`continue` 必须带新操作数，否则 AstGen 报 `cannot continue switch without operand`，见 `AstGen.zig:2311`）。源放进 z_fn 体即被拒。
- **AIR 形状（铁证）**：plain 对照组 `--verbose-air` 打印出的 `machine` AIR 是：一个 `loop_switch_br` 容器，其 case 体末尾是 `switch_dispatch(%26, <新操作数>)`（`%26` 即该 `loop_switch_br`）—— 语义是“用新操作数重新分派这个 switch”。
- **机理**：`visit` 没有 `switch_dispatch` 臂（`.br` 臂只认 `.br`；该 tag 在 `work/tools/check-walk-lockstep.py:103` 已被明列为“有意 abstain”）⇒ 全表 `visit(.replace)` 改写走 `ok=false` ⇒ 参数提升改写（`:7570-7577`）与分配器改写（`:7628-7636`）各自提前放弃（日志分别为 `decline step=rewrite` / `decline step=alloc-rewrite`）⇒ 函数降级整体 decline。
- **实证（探针均在本目录）**：`probe-switch-continue.zig`（带参 → `decline step=rewrite`）、`probe-switch-continue-noparam.zig`（无参 → `decline step=alloc-rewrite`）均 rc=1，报文 `error: z pass could not lower z_yield: emit_shape`；对照 `probe-switch-continue-ctl.zig`（同源普通函数 rc=0）与 `probe-switch-continue-helper.zig`（状态机放 plain 助手、z_fn 只调它 → rc=0）⇒ 触发条件恰是“**该 tag 落在 z_fn 自己的 AIR 里**”。普通 `switch` 放在循环里（`probe-dispatch-1/2.zig`）不受影响（rc=0）；其降级后 AIR 实测为 `%77 = switch_br(%73, [@.zero_u8] => { … %75 = z_br(id=0) … })` —— case 体改成 `z_br`，容器 tag 仍是上游 `switch_br`。
- **与既有记录的关系**：Pass B 已记 `Emitter.emitBody` 的 `.loop_switch_br` 臂“实际不可达”（本文件 Pass B 节），锁步门也把它列为有意 abstain。Pass D 新增三点：① 一对探针把“合法程序被拒”钉成事实并定位到两个具体 decline 点；② 用户可见报文点名的是**无关的存活伪指令**（`z_yield`）加内部标签（`emit_shape`）—— 正是 `(nest_depth)` 那次决定要消灭的那类口径；③ 明确了触发面恰为“continue 带操作数的 switch”。
- **处置选项（两步均已落地）**：**(i) 诊断口径**（`bc760254` ✓）：改写走拒绝时记录并上抛“拒绝它的那个 tag”，用户报文写成“z_fn 体里的 `switch … continue` 尚不支持”并补一条 reject 钉把报文钉住。**(ii) 支持**（真活，`55fe7e9c` ✓，记录 `f08e2fe3`）：walker 补 `switch_dispatch` 臂（读 `br.operand`，`block_inst` 是索引），并把 loop-switch 形态降级成“存新操作数 + 跳到该容器的分派点”—— 与 pass 自己的入口分派（`appendZSwitchBr` + pc 槽，`:4223-4253`）同构；顺带让发射体那条 `.loop_switch_br` 臂从“不可达”变成受测。

- **处置决定（2026-10-16，用户拍板）**：**先做 (i) 诊断口径，随后必须做 (ii) 真支持**；两步都只入账，本轮不动手。活台账已立案（「`switch ... continue :label` 在 z_fn 体里被拒」节）。规划如下。

**第一步 (i) 诊断口径 —— 实施规划（实施记录见下节）**

1. **记下卡住改写的那个 tag**：两个改写现场（参数改写 `:7587`、分配器改写 `:7646` 的 `decline step=…` 返回点）都持有失败的 `user`（`tagOf(sema, user)` 一句可得）⇒ 给 `DeclineReason` 增一支带 `Air.Inst.Tag` 的原因（如 `.walk_unsupported`）。
2. **优先级口径**：`declineMark` 是“先到先得”，而 `.emit_shape` 会先占位 ⇒ 新原因按“**输入事实优先于 pass 阶段**”覆盖阶段值（或给它独立槽位、报文优先读它），否则报文仍退回旧文案。
3. **报文**：只讲源级构造（`switch ... continue :label`），不回退到内部 tag/阶段名；未知 tag 的兜底只给 tag 名（诚实优先，但不再点名无关的存活伪指令）。
4. **防漂移**：报文表与锁步门 `ACK_ABSTAIN`（它今天把 `switch_dispatch` 记为唯一“读真操作数”的有意弃权）交叉校验，任一侧变动必须同步，不同步即门报错。
5. **钉子与探针**：`tests-reject/` 加一条 reject 钉住报文文本；本条目的三个探针已随 `work/tmp/passd/` 清理而消失，实施时按本条目记录的源形状重建（先入 `tests-probe/`，定稿后转正）。
6. **收尾**：本条目 + 活台账 + roadmap 状态更新；水线全绿。

**第一步 (i) 诊断口径 —— 已落地（2026-10-16，`bc760254`）**

- **落地内容**：`DeclineReason` 增一支 `walk_unsupported: Air.Inst.Tag`（**输入事实**类）；助手
  `markWalkUnsupported(decline, sema, user)` 在“操作数 walk 答 `!ok` 就此放弃”的现场记录该 tag；报文表
  `walkAbstainNote` 把它翻成用户可见口径 —— `switch_dispatch` ⇒ “`switch ... continue :label` in a z_fn
  body is not supported yet”，其余（4 个 GPU tag 与任何未知 tag）⇒ 只给 tag 名（兜底 “unsupported
  instruction {tag}”）；报文模板对该原因改为“**z pass could not lower this function: …**”（不再点名无关的
  存活伪指令；tag 仍在残留日志行的 `detail=` 里）。
- **超出规划范围的读数**：规划只点了“参数改写 / 分配器改写”两处，逐行核后把**全部**“walk 答 `!ok` ⇒ 放弃”
  的现场都标了 —— 共 **12 处**（流水线顺序：`countReads`（pseudo-reads 判定）、`lowerTries` find/rewrite、
  `spillAnalyze`、参数改写、分配器改写、返回指针改写、spill find/rewrite、`placeReads` find/rewrite、
  `verifyEmittedBody`）。理由：只有“第一处放弃”的现场才有资格点名；少标一处，那种形状就退回阶段名（实证
  见下）。**容忍 abstain 的现场有意不标**（继续扫描的 `dataHoldsRef`/`scanUnreportedRefs`、降级到帧槽的
  层级判定 `pseudoReadsStayInRun`/`blockStaysOnStack`、`demoteAlloc` 把 `visitor` 计成降级理由、以及
  `assertLowered`/`assertEmitOrder` 这类自检按自己的口径报告），规则写在 `markWalkUnsupported` 的 doc 里。
- **优先级**：不需要新优先级表 —— `.emit_shape` 是 `lowerBody` 在 `emitPlan` 返回 false **之后**才标的
  （`emitPlan` 内先放弃的现场先标）⇒“输入事实优先于阶段”由既有“first cause sticks”顺序天然实现；
  `.survey`/`.plan_audit`/`.spawn_shape`/`.drive_shape` 等更早的原因依旧先到先得。
- **防漂移（两道）**：① 报文表与锁步门交叉校验（`check-walk-lockstep.py` 新增：`walkAbstainNote` 的标签集
  必须**等于** `ACK_ABSTAIN` 的键集，双向报错；负向实证：把标签改宽、删掉标签各报一条并 exit 1）；
  ② reject 钉 `tests-reject/rej-zfn-switch-continue.zig` 钉住报文文本（`// error: this function:` 起）. ⇒
  (ii) 落地覆盖 `switch_dispatch` 时，`ACK_ABSTAIN` 的“已被覆盖”检查、标签集检查、reject 钉三处会同时
  要求做决定。
- **证据（7 个 staged 探针，`tests-probe/switch-continue-*.zig`）**：全部 rc=1（REJECT、0 crash），报文
  均为构造口径；各形状“第一处放弃”的现场（`--debug-log z_lower` 的 `decline step=`）：

| 探针 | 形状 | 第一处放弃现场 |
|---|---|---|
| `-param` | 带参 + 局部跨挂起 | `rewrite`（参数改写） |
| `-local` | 无参 + 局部跨挂起 | `alloc-rewrite`（分配器改写） |
| `-aggregate-ret` | 无参无局部 + 复合结果 | `ret-ptr-rewrite`（返回指针改写） |
| `-resume-value` | resume 值跨再挂起（yield 槽） | `yield-find`（`placeReads`） |
| `-spill-value` | resume 值派生值跨挂起 | `yield-find` |
| `-spill-after-suspend` | 值跨挂起 + dispatch 在挂起后 | `spill-type`（`spillAnalyze` 的 walk） |
| `-spill-call` | 纯声明体（无可改写物） | `emit-verify-dominance`（`verifyEmittedBody`：发射体把 `switch_dispatch` 铺进了体） |

- **顺带记下两条**（(ii) 的输入）：① `-spill-call` 走到的路径说明**发射体今天确实会为 `loop_switch_br`
  铺体**（此前记作“plan/发射体那条臂不可达”），只是铺出来的体在自检里被支配遍拦下 ⇒ 安全，但 (ii) 落地时
  要按这个既有臂的形状对齐；② `spillAnalyze`/`countReads`/`lowerTries` 的 walk 在流水线上**早于**参数改写，
  这正是“12 处全标”的理由。
- **已知边界**：报文只在该 abstain **确实**是第一原因时才讲构造；更早的第一原因（`spawn_shape`/`survey`/
  `plan_audit` 等）依旧按自己的口径报。(ii) 落地后本条的报文表条目随 `ACK_ABSTAIN` 一起退休。
- **水线（指纹 `a81b9298`）**：正向 **527/527**、reject **64/64**（annotation 65 matched / 0 mismatch /
  0 uncovered、pseudo residue OK、guard coverage 30/25/0）、单测 **64/64**、anchors **83/5/0**；探针
  **0 pass / 7 reject / 0 crash**。

**第二步 (ii) 真支持 —— 设计规划（未动手）**

- **AIR 契约（已取证）**：`loop_switch_br` 的操作数是一个**可写槽**：上游 x86_64 `airLoopSwitchBr` 把操作数存进该指令自己的 tracking，`airSwitchDispatch` 写槽后**回到该 switch 的分派点重分派**（`Air/Liveness.zig:96-97` 的 loop 分析把 `switch_dispatch` 的目标按循环/break 目标处理）。`switch_dispatch` 用 `br` 字段：`block_inst` = 目标 `loop_switch_br` 的**指令 Index**，`br.operand` = 新操作数（真 Ref）。
- **落地形状**：把 `loop_switch_br` 当可降级容器（`container_tags` 已含它 `:4406`、plan 的 walk 已有臂 `:4618` ⇒ 今天只是不可达）：操作数物化进**帧槽**；头部分派 = `load 槽 → switch_br`（case 体各自 label）；`switch_dispatch` = `store 槽, 新操作数; z_br(分派 label)`；进容器前存**初值** ⇒ 槽在首次分派前有定义。
- **难点（先设计后动手）**：该槽是 **loop-carried**（本次迭代写、下次头部读）⇒ 必须接进 spill/loop-carried 判定（现有 `useIsLoopCarried`/`stationRunsAfterUse` 链是给站的；pc 槽是同构先例）；`block_inst` 是 Index ⇒ 结构字段不参与改写（与 z_call 尾字同纪律：walk 只读 `br.operand`，分派目标经 plan 的 label 映射解析）。嵌套 continue、与 `break :sw` 混用、新操作数本身是站结果，各需用例。
- **门与文档**：`ACK_ABSTAIN` 移除 `switch_dispatch`（它变成受测臂；`z_lower.zig:2033-2037` 的 abstain 注记改写为已覆盖）；plan/发射体那条 `.loop_switch_br` 臂从“不可达”转为受测。此形状落地后不再走 (i) 的报文，但 (i) 的机制保留给其余/未来 abstain tag。
- **测试计划**：三个探针转实名正例（带参 / 无参 / 状态机跨挂起），加「新操作数是站结果」与「嵌套或多臂」两条；reject 侧只留 (i) 的报文钉（(ii) 落地后删除该钉或改为正例）。

**第二步 (ii) 真支持 —— 已落地（2026-10-17，`55fe7e9c`；指纹 `f49c0853`）**

- **落地形状（与规划一致）**：`loop_switch_br` 成为可降级容器。`emitPlan` 用 `collectBodyTaggedIn`（递归进所有带体的 tag，嵌套容器在内）收集它们；每个容器按**操作数类型**在帧里 `appendLocal` 一个槽（`view.typeOf(pl_op.operand)` —— `pl_op` 载荷没有 `ty`，类型只能从操作数 ref 取），并在序言里 `appendFieldPtr`（与其余帧槽同位：重驱动会再跑该区，续体读写的正是本次驱动拥有的槽）。发射体：`switch_br/loop_switch_br` 臂对 loop switch 先“**存初值 → 开 head label → 载槽**”，比较链改用载值；新增 `switch_dispatch` 臂 = “**存槽 + `z_br(head)`**” 后 `return true`（terminator，与既有 `.br` → 值载体的 “store + `z_br` + terminator” 完全同构）。`loop_switch_ptr` 由 plan 给；`loop_switch_head` 在发射期由“开标签的那一臂”填入（case 体必然在其容器臂内被铺，故 dispatch 读表时标签已在）。
- **walker 侧**：`switch_dispatch` 并入 `.br` 的 `memberOperands` 臂（只读 `br.operand`；`block_inst` 是结构字段，被 `memberOperands` 按名跳过）；`walkAbstainNote` 退掉该条目（表内只剩 4 个 GPU tag）。
- **难点（loop-carried spill）的处置**：槽由帧承载（与 pc 槽同构），头部 `load` 与 dispatch `store` 都是普通值读写 ⇒ 跨挂起/跨 run 的值由既有 spill 链按原规则处理。实证：`-spill-after-suspend`、`-spill-call` 与新增的 `-case-suspend`（挂起在 case 体内，resume 后**跨 run** 才回到分派）转正后全 PASS。
- **门与钉**：`check-walk-lockstep.py` 的 `ACK_ABSTAIN` 退掉该行（`visit 217→218`、`abstain 5→4`；发射体新增臂使 `check-air-data-lockstep.py` 的 `arms 194→195`）—— 两侧门自证一致；reject 钉 `tests-reject/rej-zfn-switch-continue.zig` **删除**（不是改正例：它钉的报文已不存在）；7 个 staged 探针 `git mv` 转正 + 新增 4 例。
- **用例（`tests/switch-continue-*.zig`，11 例）**：`-param`、`-local`、`-aggregate-ret`、`-resume-value`、`-spill-value`、`-spill-call`、`-spill-after-suspend`、`-nested`（嵌套双 switch，各自 head/slot）、`-station-operand`（**新操作数是站结果**）、`-case-suspend`（挂起在 case 体内 + cancel 变体）、`-break-mixed`（同一 switch 上 `break :sw` 与 `continue :sw` 并存）。
- **水线（指纹 `f49c0853`）**：正向 **538/538**（527+11）、reject **63/63**（annotation 64 matched / 0 mismatch / 0 uncovered、pseudo residue OK、guard coverage 30/25/0/5）、单测 **64/64**、anchors **83/5/0**；`tests-probe/` 转正后只剩 README。
- **已知边界**：发射体三处内部一致性守卫（`body-walk-loop-switch-slot` / `-dispatch-slot` / `-dispatch-head`）与两处“station 结果仍站在原地”检查按构造不可达；万一将来收集漏容器，它们会以 `.emit_shape` 兜底报出（不是静默错值）。
- **顺带实证（与形状无关的既有规则）**：一个 `@yield`/`z_call` 都没有的纯状态机不是合法 z_fn（`z_fn must contain z_call or @yield`）；`-break-mixed` 首稿因此被拒，补挂起点后通过。
- **追补（2026-10-17，`aaff3802`）：两处槽类型读取曾跨 append 用长期 `view`**。`emitPlan` 在入口绑一份 `airViewOf(sema)`（**快照**指令切片），而 `lowerTries` 的 stand-in 追加会移动该数组 ⇒ “帧槽类型”与“序言槽指针类型”那两处 `view.typeOf` 读的是**旧切片**。借出审计（`work/tools/audit-borrows.py`）的 `use_after_growth` 正是为这类形状设的门，本节落地时它已经变红 —— 当轮水线只看 `tail` 的汇总行（reject 计数与其余门全绿、报错行被截掉）⇒ 未被察觉；此后一律核对 `run-reject.sh` 的退出码。现在两处各取 `airViewOf(sema)`，并在绑定处写明“首次指令追加即失效，此后只可用于走活 `extra` 指针的读（`getMainBody`）”；审计回到 0 findings，`run-reject.sh` 退出码 0。

**Pass D 追加证据**

1. **操作数差分审计全量跑**（`ZIG_CO_AUDIT_AIR_OPERANDS=1` + `--debug-log z_lower`，日志根 `work/log/passd-audit-all/run-tests-1015-230001`）：正例 **526/526** 全过（wall 5m08s），审计完成 **942** 次（每次 = 一个被降级体），累计核对 **59,672** 条指令、覆盖 **92** 个 tag，**不一致 0**（`not reported by the walk` / `past the air` / `air changed` / summary 计数全 0）。子集对照：61 例 36.7s / 93 次完成 / 0 不一致。审计自身的构造性盲区（容器族、`.br`/`.repeat`、全部 z tag被跳过）见其 doc：容器操作数由静态锁步门承担。
2. **`ZSnapshot` 回滚覆盖面核对**：`capture` 是 `air_instructions` 的 tag/data 与 `air_extra` 的**整表拷贝**（不是长度标记），`restore` 先 memcpy 回旧内容再截长度 ⇒ pass 的**就地改写**（`setTag`/`setPayload`/隐藏槽回填/`z_task`→`.bitcast`/alloc size 占位回填）全部随回滚复原，不会漏到“残留伪指令报告/后端兜底”那一侧。hook 点（`Zcu/PerThread.zig:3038` 的 `zLowerFnBody` 调用；`:3043-3045` 的 defer 把两张表清空并把切片交回该函数的 body info）⇒ **每函数的 pass 只面对本函数的 AIR**，快照成本 O(本函数 AIR)，不是全局；嵌套 lowering（`ensureFuncBodyUpToDate(child)`）走各自的 `Sema`，快照天然成栈。
3. **覆盖打卡**：`audit_skip_tags = {br, repeat}`、`auditSkips = zpass_tags ∪ audit_skip_tags ∪ containerTag`，且 `comptime` 断言 `zpass_tags` 与容器族不相交；上游 `Air/Liveness.zig` 对全部 z tag是 `unreachable`（`:690`/`:990`）⇒ 伪指令载荷的唯一读者是本 pass，锁步门的 “live” 侧对 z tag 是“保持 unreachable”的不变量，而非实现参照。

**构造电池（合法但不常见的形状，每个一个探针）**

| 形状（探针均在本目录） | 结果 |
|---|---|
| `@call(.never_inline, helper, .{x})` 在 z_fn（`probe-battery-callmod.zig`） | **rc=0** ✓ |
| `@call(.always_tail, helper, .{x})` 在 z_fn（`probe-battery-tailcall.zig`） | **rc=1**：Sema 报 `unable to perform tail call: type of function being called 'fn (u32) u32' does not match type of calling function 'fn (u32, *anyopaque, *anyopaque, ?*anyopaque) ztask.ActorRet'`；同源 plain 对照（`probe-battery-tailcall-plain.zig`）**rc=0** ⇒ 这是 **actor ABI 的固有后果**（隐藏三参 + `ActorRet` 改写了签名），不是 pass 缺口，且报文本就点明了两侧类型 —— 记为“已解释的限制”。 |
| `@atomicRmw(u32, &cell, .Add, 5, .seq_cst)`（`probe-battery-atomicrmw.zig`） | rc=0 ✓（走 walker 的显式 `.atomic_rmw` 臂：成员 operand + extra.operand） |
| labeled switch + `break :sw`（`probe-battery-labeledswbreak.zig`） | rc=0 ✓（降级体里是 `switch_br`，不是 `loop_switch_br`） |
| `for (…) … else { … }`（`probe-battery-forelse.zig`） | rc=0 ✓ |
| `@setRuntimeSafety(false)` + 溢出（`probe-battery-nosafety.zig`） | rc=0 ✓ |

**四条覆盖事实**

- **decline 即拒绝**：526 例全量审计跑（`work/log/passd-audit-all/…`）的日志里 `decline` 计数 **0** ⇒ 任何一次 decline 都以拒绝收尾；反过来，pass 日志里的 `decline step=…` 就是“某合法体被拒”的信号 —— R3-23 正是这么发现的。
- **`try_ptr` 通路是接线完整但未受测**：它由 AstGen 的“`try` 结果被按引用请求”（`ri.rl == .ref/.ref_coerced_ty`，`AstGen.zig:6135`）产生，pass 侧九处一致接线（`:577` / `:1581` / `:1878` extra 臂 / `:2046` visit 臂 / `:2475` assertChildren / `:2802` survey / `:4397` container_tags / `:4621` plan / `:4704`+`:4713` lowerTries / `:6261` 发射体）。四个候选源形状（`try p.*`、字段、数组元素、值，`probe-tryptr-shapes.zig`）只生成普通 `try`；`&(try p.*)` 被 Sema 按类型拒（`probe-tryptr2.zig`）⇒ 臂接线完整，但正例套件与探针都没把它逼出来，记为“未受测”。 → **✅ 已实测结项（2026-10-16 节，`38ec7dcc` + `3ed2195e`）**：断点计数显示既有正例已命中 8/9 臂；唯一 0 命中的 `assertChildren` 臂结构性不可达（结构自检走发射后体）；并新增站结果派生操作数的行为用例。
- **`loop_switch_br` 只在 switch-continue 形态出现**：普通 switch 在循环里（`probe-dispatch-1/2.zig`）与 labeled switch（`probe-battery-labeledswbreak.zig`）降级体里都是 `switch_br`；而 continue 形态已在 R3-23 被拒 ⇒ 发射体与 plan 里那些 `loop_switch_br` 臂在今天的输入下不可达（Pass B 已记），它是 R3-23 方案 (ii) 的对象（**已落地 `55fe7e9c`**：见「z_fn 体里的 `switch … continue` 被拒」条目的 (ii) 节 —— 该臂现已受测）。
- **两条路由的自检分工（实测，解释了 `assertLowered` 为何只挂 z_fn）**：z_fn 的体被展平成 z 标签（容器只剩入口 `switch_br`），自检 = `assertLowered`（结构/越界/重复定义/发射序/支配/残留伪指令）+ `verifyEmittedBody`（发射后：重复指令/槽对齐/漏引用/操作数/支配）；plain 路只做 `expandDrive`/`expandSpawn` 的就地展开（append-only），体保持普通 AIR 交后端 ⇒ 自检 = `verifyLoweredAir` + 残留伪指令报告。函数末尾的注释把理由写明了：claimed body 可能把被取代的伪指令留在死代码里（死代码后端不走，且 `assertLowered` 已证可达体干净），而未被声称的体才会把活伪指令交出去。

- **状态**：Pass D 未改任何源码；指纹与水线维持 `b3156eaf` / 526·62·64·76-5-0。待定向后实施：`slot` 读 `.none`（R3-20）、`z_call` 臂改 abstain（R3-22）、switch-continue 的诊断或支持（R3-23）、宽度代价与 R3-11 ①（R3-21）。（R3-20 已由 `20abafb1` 实施，见其节处置行。）**（2026-10-18 补记：该清单全部结项 ✓ —— R3-20 `20abafb1`、R3-22 契约对齐、R3-23 两步（`bc760254` + `55fe7e9c`）、R3-21 ①②③ 与宽度轴（`31775c83` + `0cf73c9b` + `b047167e`）、包线取值 256 → 1024。）**

## 2026-10-16 — `z_lower.zig` 逐行覆盖清单（结项）

> 缘起：此前按轮次记发现，但没有一处汇总“哪一段由哪一轮读过”，“是否读全”要靠翻各轮标题推断。此节按
> 当前树（7935 行）结项。各轮读到的是**当时修订**，其后被提交改动的 hunk 由那些提交自身的 diff 复验覆盖
> （本报告不声称“改动之后全文重读”）；命中形状仍以各轮探针与对应节为准。

| 当前行段（2026-10-16） | 内容（Part 分区表） | 逐行轮次 |
|---|---|---|
| 1–1756 | Part 1 头部/导航、2 AIR reader、3 frame/task 路由、4 门、9 comp 助手、10 station 解码、13 `ZSite` | Pass C（2026-10-15；“行 1–1713” = 当轮修订的同一区间，其后 R3-14..19 的改动把边界推到今天） |
| 1757–2567 | Part 15 `RefWalker`/`visit`/`extra`、Part 16 自检族 | Pass D（2026-10-15，逐行 + 探针，R3-20..23） |
| 2568–4333 | Part 17 drive/expand/spawn、Part 18 `LowerWriter` | 2026-10-12 轮（“Part 17 2520–3952 + Part 18 3953–4249”） |
| 4334–7935 | Part 19 flat plan/发射器 | 2026-10-15 轮（“Part 19 4250–7788”，R3-01..13） |

- **结论**：Part 分区表里的每个 Part 都至少经过一轮逐行精读，相邻轮次的区间在边界处相接，无未读空洞；最近一个落地项是 R3-20（`20abafb1`）。
- **已全部结项（2026-10-18）**：“宽度轴”处置节列出的**四项残余**（②稠密化、④反向边索引、⑥屏障 O(1)、③站点子树最大位置）与**包线取值**都处置完毕 ✓ —— ② `0cf73c9b`、④ `b047167e`、⑥ 的 `.value` 半边 `6a21d857`（`.local` 半边按相位实测关闭 ✓）、③ 按相位实测关闭 ✓；包线 **256 → 1024** ✓（正确性风险早先已排除；真笼子实测只有数十毫秒 ⇒ 无需 map 化）；pass 里最后的超线性项（验证器支配检查）同日重写 ✓（arms-400 884ms ⇒ ≈0，见 `zpass-perf-baseline.md` §2.11）。（R3-22 与 R3-23 均已结项，见各自条目的处置行。）
- **记录不改**：Pass C 节保留的两处 debug 级断言（N² 热循环内那一处、comptime 已证的那一处）；`try_ptr` 通路与覆盖已实测结项（见 2026-10-16 节）。
- **兜底面**（设计分工，非读数缺口）：容器操作数由静态锁步门 `check-walk-lockstep.py` 承担；伪指令载荷由残留伪指令门（`check-pseudo-residue.sh`）与操作数差分审计（`ZIG_CO_AUDIT_AIR_OPERANDS=1`）承担。

---

## 2026-10-16 — try_ptr 通路覆盖实测（结项）

Pass D 记「`try_ptr` 通路接线完整但未受测」。本轮按**测试缺口**处置，口径是实测而非阅读推断。

**方法**：Debug 版 stage3 编译器上做 gdb 断点计数 —— 9 条 `try_ptr` 臂各下一 `break` + `commands/silent/printf/continue`，跑完整一次编译后数命中（脚本 `work/tmp/gdb-tryptr.cmds`，原始输出 `work/tmp/gdb-tryptr-{existing,new}.txt`）；断点行号对应当前树。

| 臂（`z_lower.zig`） | `tests/try-ptr-cross-yield.zig` 命中 |
|---|---|
| `collectBodyTaggedIn` try_ptr（`:577`） | 1 |
| `surveyBodyMembers`（`:1582`，含 std 体） | 82 |
| `Walker.extra` 读 `TryPtr.ptr`（`:1881`） | 3 |
| `Walker.visit -> extra`（`:2048`） | 3 |
| `assertChildren`（`:2481`） | **0** |
| `Survey.walkBody`（`:2808`） | 1 |
| `OrderWalk.walk`（`:4629`） | 1 |
| `lowerTries` 指针分支（`:4721`） | 1 |
| `Emitter.emitBody`（`:6271`） | 1 |

- **结论 1（原记录被推翻）**：既有正例已命中 **8/9** 臂。Pass D 当时只查了探针（`probe-tryptr-shapes.zig` 的四种源形状 + `&(try p.*)` 被 Sema 按类型拒），漏了语料里的 `tests/try-ptr-cross-yield.zig`（`340a8fbe` 引入，注释里已写明该形状）。
- **结论 2（唯一 0 命中臂）**：`assertChildren` 的 try/try_ptr 两臂**结构性不可达**：`assertLowered` 走的是**发射后**的 main body，而 try/try_ptr 在那里已被 stand-in（flag + payload + 内联错误路）取代；对值 try 兄弟臂用 `tests/zfn-try-call.zig` 复核同样 0 命中。两臂保留：将来扁平体里若真留下 try，它们会正确枚举子体，而不是被 `else` 静默当叶子。
- **新增行为覆盖（`3ed2195e`）**：`tests/try-ptr-station-operand.zig`（正例 527）——try_ptr 的操作数**由站结果派生**：`e = z_call maybe(n)` 把 errunion 落进帧槽，`&(try e)` 使 `TryPtr.ptr` 指向 pass 自己写过的帧槽地址，payload 指针再跨一个 z_call 站。实测 AIR 证据：`is_non_err_ptr` / `unwrap_errunion_payload_ptr` 作用在该帧槽地址上，payload 指针经 store/load 跨站（与既有参数形用例互补）。
- **未发现缺陷**：该形状本就正确（新用例首跑 PASS）；缺的是覆盖，不是行为。
- **锁步门的臂数变化**：`z_call` 走查臂不再读任何成员 ⇒ `check-air-data-lockstep.py` 的映射臂数 **195 → 194**，正是本轮改动的预期（该臂的实参面由 `visitStationArgs` 承担）。

**水线**（指纹 `dd2eff68`）：正向 **527/527**；reject **63/63**（annotation 64 matched / 0 mismatch、pseudo residue OK、guard 30/25/0）；anchors 83/5/0；air data lockstep `tags=222 narrow=35 overrides=35 cited=8 arms=194`；walk lockstep `222/217/222/33/5`；操作数审计 902 指令 / 6 pin；载体门 `pseudo=2 container=2 spill=104`；单测 **64/64**。
