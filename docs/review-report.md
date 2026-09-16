# Review Report（自动追加，防丢失）

> 规则（用户令 2026-09-11）：本文件为唯一可自动写入的 review 落档文件。review 过程中发现的任何问题/提问/建议，无需逐次授权，直接追加到此文件。
> 工具链口径（铁律）：永远用项目内 `./zig`（→ `work/zig-src/build/stage3/bin/zig`），系统 `zig` 视为不存在。

## 2026-09-16 — 已清空（历史内容过时）

- 原因：用户令 2026-09-16 — 此前 09-11 的 HEAD vs 15a2fd51 全量 review（FIND-01~07 等）已过时；期间 `z_lower.zig` 持续架构/实现层重构（非 spec 语义层），旧发现不再适用。
- 动作：本文件已清空，后续 review 发现将重新追加于此之下。

---

## 2026-09-16 — Port-friendly 排查：HEAD vs 15a2fd51（原始上游 0.15.2，排除 z_lower.zig）

> 指令：差异集是否保持移植友好 & 架构正确（核心目标）。`work/zig-src/src/z_lower.zig` 为完全新增文件，另做专题，本节不计。

### 0) 差异集总览（不含 z_lower）

- 基线：`15a2fd51 vendor: zig 0.15.2` → `HEAD=c5f92b47`
- 范围：`git diff 15a2fd51 HEAD -- work/zig-src`，剔除 `z_lower.zig` 后
- 统计：**37 files +2324 −82**（含 `z_lower` 则 `38 files +17954 −82`，`z_lower` 单文件 `+15630`）
- 状态：`A=1`（`lib/std/ztask.zig`），`M=36`，`D=0` — **无上游文件删除**，符合“编译期剔除、禁止删文件”铁律
- `git diff --stat` 排序见下表；hunk 粒度抽样：`Sema 27` / `llvm 27` / `AstGen 28` hunks，其余文件 ≤5 hunks，整体呈“两大深 + 多小浅”分布，符合“高内聚、低耦合、最小侵入”预期

#### 总表（按路径排序，`+`/`-` 为 --numstat）

| # | 路径 | + | - | 变更类型 | 侵入性 | 架构正确 | 移植友好 | 小结 |
|---|------|---|---|---------|--------|----------|----------|------|
| 1 | `CMakeLists.txt` |107|21|构建脚本重写|低|✅|✅ 条件|版本 `+ztask` 语义、stage3 常跑化、dev 单源；注释即文档，port 照抄即可 |
| 2 | `build.zig` |61|9|构建脚本|低|✅|✅|en_llvm/dev 缺省 + 版本推导，与 CMake 同源 |
| 3 | `lib/std/std.zig` |2|0|导出 1 行|极低|✅|✅| `pub const ztask = @import("ztask.zig")` |
| 4 | `lib/std/ztask.zig` |64|0|**新增文件**|极低|✅|✅|用户态 `Task/Meta/ResultType/ResumeArg` + `ActorRet/spawn_alloc` 模板，零耦合 |
| 5 | `lib/std/zig/tokenizer.zig` |6|0|关键字 2 个|极低|✅|✅| `z_call`/`z_fn` 三处注册 |
| 6 | `lib/std/zig/Parse.zig` |19|1|语法 1 MOD+新增|低|✅|✅|z_fn 复用 fn_proto 节点，z_call 前缀优先级注释清晰 |
| 7 | `lib/std/zig/Ast.zig` |8|0|节点分类 2 处|极低|✅|✅|firstToken/lastToken + Tag 文档 |
| 8 | `lib/std/zig/Ast/Render.zig` |1|0|渲染 1 臂|极低|✅|✅|与 nosuspend/comptime 同臂 |
| 9 | `lib/std/zig/ZonGen.zig` |2|0|防御 1 臂|极低|✅|✅|ZON 子集 unreachable |
|10 | `lib/std/zig/BuiltinFn.zig` |51|0|注册 6 原语|极低|✅|✅|双表字母序，`@"resume"` 引号自洽 |
|11 | `lib/std/zig/Zir.zig` |85|4|枚举扩容+分类|中|✅|⚠️ 条件|`Tag u8→u16` + is_z_fn 位 + 8 Tag + payload；正确但需与上游 Tag 演进同步（见详述） |
|12 | `lib/std/zig/AstRlAnnotate.zig` |23|1|RL 标注|低|✅|✅|z_call 透视 + 5 原语 ResultInfo.none |
|13 | `lib/std/zig/AstGen.zig` |260|5|前端主块|中|✅|✅|5 单行 MOD + z_fn_stack/defer_depth/隐藏三参/6 内建臂；注释充分 |
|14 | `src/Air.zig` |136|0|AIR 12 Tag+payload|低|✅|✅|7 Sema markers + 5 plant-label 合成，全带上游对照物 |
|15 | `src/Air/print.zig` |79|2|打印+scalar 容纳|低|✅|✅|9 个 writeZ* + select 标量分支 |
|16 | `src/Air/types_resolved.zig` |40|0|校验|极低|✅|✅|与 Air payload 逐一对应 |
|17 | `src/Air/Legalize.zig` |7|0|Legalize 直通|极低|✅|✅|12 markers 直通 |
|18 | `src/Air/Liveness.zig` |6|0|Liveness guard|极低|✅|✅|1 个多标签 hunk，LLVM-only 路跳过 |
|19 | `src/Air/Liveness/Verify.zig` |3|0|Verify guard|极低|✅|✅|同上 |
|20 | `src/InternPool.zig` |17|1|类型 key|低|✅|✅|is_z_fn 进 FuncType key，双 key 去重正确 |
|21 | `src/Type.zig` |9|0|谓词|极低|✅|✅|`isZFn` 先判 tag 再读字段 |
|22 | `src/Zcu.zig` |36|0|状态表|低|✅|✅|5 边表+1 缓存，mutex+deinit 齐全 |
|23 | `src/Zcu/PerThread.zig` |37|2|缝合点|低|✅|✅|PerThread ↔ z_lower 钩点，前置三注释正确 |
|24 | `src/Sema.zig` |865|5|语义核心|中|✅|✅|5 单行 MOD + 541 行主体，Sema 只打标不展开，截区间/双检注释齐 |
|25 | `src/Compilation/Config.zig` |15|0|配置强制|低|✅|✅|use_llvm/use_lld 双强制（exotic 回退） |
|26 | `src/dev.zig` |38|0|Feature 矩阵|低|✅|✅|llvm_only 透传 full，资产清晰 |
|27 | `src/codegen.zig` |3|1|wantsLiveness|极低|✅|✅|加 `.stage2_llvm` |
|28 | `src/codegen/llvm.zig` |291|24|后端主块|中-高|✅|⚠️ 需脑|15 MOD（10 deliveness +4 ABI +1 genBody P0）+7 ADD，共 22 hunks，详见 §7.12 llvm.zig 详审 |
|29 | `src/codegen/aarch64/Select.zig` |13|0|后端 guard|极低|✅|✅|与 arch×4/c.zig 6 处 unreachable 同构 |
|30 | `src/arch/*CodeGen.zig`×4 |8|0|同上|极低|✅|✅|— |
|31 | `src/codegen/c.zig` |2|0|同上|极低|✅|✅|— |
|32 | `src/main.zig` |6|2|CLI 容忍|极低|✅|✅|`-fno-llvm/-fno-lld` 忽略，注释指 Config |
|33 | `src/print_zir.zig` |22|0|打印|极低|✅|✅|z_call 复用 writeCall + 5 markers |
|34 | `src/zig_llvm.cpp` |2|4|断言常开|极低|✅|✅|assertions_on 门控 verifier |
|35 | `lib/std/zig/Ast.zig` 等 |—|—|—|—|—|—|— |

> 注：上表 31-34 为 4 个 arch 后端 + c + aarch64/Select 合计 6 个后端的 guard；瘦身后仅 LLVM 活，其余加 guard 属“编译期不可达”防御，无遗漏风险。

### 1) 架构正确性判定：✅ 正确

- **分层清晰**：`tokenizer→Parse→Ast→Zir→AstGen→Sema（打标）→Air（marker）→z_lower（展开）→llvm（发射）`，Sema 期“只打标不改形”、展开留给 `z_lower` 的边界在代码中显式注释（`z_lower` 前置三条件：sema 存活/AIR 定稿/Liveness 未始）。
- **标记语义自洽**：8 个 ZIR Tag（z_call 等）→ 12 个 AIR Tag（7 Sema markers + 5 plant 合成）的 payload 布局、ty_pl/ty_op/pl_op 选型、typeOfIndex/mustLower/Verify 分类全对齐，无孤儿 tag。
- **类型系统闭环**：`Zir.FuncFancy.is_z_fn`（备用位）→ `InternPool.FuncType.is_z_fn`（双 key）→ `Type.isZFn` → `Zcu` 边表 → `Sema` 返回重写 `ActorRet`，去重/兼容正确（z_fn 与 plain 互斥有顶门）。
- **后端隔离**：`codegen.zig`/`Legalize`/`Liveness`/`Verify` 的 guard 与 `llvm.zig` 的 `?Liveness` 容忍闭环，属 “LLVM-only 全跳过” 已定案路径，无分支死亡风险。

### 2) 移植友好度判定：✅ 友好（1 处需脑，1 处条件）

**友好根因**：
- **零删文件**（`D=0`），**新增 1 文件**（`ztask.zig`）零耦合，可整体前向搬运
- **36 个 M 文件中 30+ 为“纯新增段 / 单行 guard / 分类表加臂”**，diff 全带 `// z-pass` 段注，`git grep z-pass|isZFn|z_` 即可抽补丁
- **关键位可逆**：`Zir.Tag u8→u16` 有 port note（上游若自行扩容可 revert）；`z_hidden_param_count=3` 四处同名定义（AstGen 拥有，Sema/llvm/z_lower 引用），虽需人肉同步但语义单点、量小
- **构建期与语义零耦合**：`CMakeLists/build.zig` 9 hunk 为版本/缓存/单源，port 时先搬语义再搬构建不互相阻塞

**唯二需关注点**：

1. **`Zir.Tag u16`（条件友好）** — 上游若新增 Tag 填满 `u8` 会与本分支同向扩容，冲突可自动合并；若上游保持 `u8`，本分支的 `u16` 需保留（port 时保留 widen），不影响语义，仅 tag 数值空间变化。

2. **`src/codegen/llvm.zig` 的 `genBody` 共享路径（唯一需脑点，P0）** — 7 个 terminator 臂（ret/br/cond_br/switch/loop/trap/unreach + z_*）由 `return → {try; if(i+1<len)continue; return;}` 统一接管，以支撑 `z_lower` 的“同体后续 z_label”继续发射。该 hunk 与上游 `genBody` 同处主循环，合并时需肉眼确认 `continue` 语义（已在代码中配 V55 同构注释），其余 20+ hunk 均为隔离段或 guard，易合并。

### 3) 侵入性分级（按行数与耦合度）

- **极低（≤10 行，纯新增/单臂）**：`std.zig`/`Ast/Render`/`ZonGen`/`Ast`/`tokenizer`/`Liveness*`/`Legalize`/`Type`/`codegen(c/arch)`/`main`/`zig_llvm.cpp` 等 18 文件 — 直接丢弃或整段搬运即可。
- **低（10–100 行，分类表/打印/状态表）**：`Zir`/`Air`/`print`/`types_resolved`/`InternPool`/`Zcu`/`PerThread`/`Config`/`dev`/`BuiltinFn`/`AstRlAnnotate`/`Parse` 等 12 文件 — 多为 `isNoReturn/isAlwaysVoid/data_field_map` 四处同步加臂，漏臂会编译期即爆。
- **中（>100 行，语义主体）**：`AstGen 260`/`Sema 865`/`llvm 291` — 集中度高，但 `Sema` 5 处 MOD 全单行容纳（`resolveValue pub`/`call_tag`/`arity`/`FuncType key`/`naked`），`AstGen` 5 处 MOD 全单行容纳，其余为新函数/新类型，**未改上游控制流主干**。

### 4) 逐文件改动内容（精要，避免重复 §7 流水账）

- **前端 6 文件**：`tokenizer` 2 关键字；`Parse` z_fn 复用 fn_proto 节点 + z_call curly-suffix 优先级；`Ast` 首/尾 token；`Render` 前缀同臂；`ZonGen` 防御；`std.zig` 导出。—— 模板化，无风险。
- **注册表 3 文件**：`BuiltinFn` 6 原语双表；`Zir` 8 Tag + widen + is_z_fn 位 + payload + 4 分类表 + findTrackable；`AstRlAnnotate` 透视。—— 分类表齐全是亮点。
- **AstGen**：`z_fn_stack`/`z_defer_depth` 隔离 + `fnDecl` 四禁 + 隐藏三参手工合成 + 尾部分类检查 + 6 内建发射 + `zCallExpr`。—— 职责边界（Sema stub 先拒）注释清晰。
- **Sema**：`zEvalGenericRetTy`（与 analyzeCall 同步手写，spec 要求）+ `zRecordUserRetTy`/`zCalleeUserRetTy`/`getZTaskInfo` + `zGuardRuntime` + `zirZ*` 5 发射器 + `zirZCall` 隐藏参双检 + `zirZSpawn` alloc 链 + `CallOperation`/`trailing_undefs` + 顶门互斥。—— 最深但最规范。
- **AIR 6 文件**：`Air.zig` 12 Tag 对照物齐全（上游 label/label_addr/indirect_jump/br/cond_br）；`print` 9 打印 + scalar 容纳；`types_resolved` 逐一对齐；`Legalize`/`Liveness`/`Verify` 均为 `=> unreachable`/`=> {}` 防御。
- **类型/状态 4 文件**：`InternPool`/`Type`/`Zcu`/`PerThread` 均为“位/表/谓词”增量，`Zcu` mutex/deinit 闭环已审计。
- **后端 9 文件**：`llvm` 10 deliveness（`?Liveness`+`fgIsUnused`+`canElideLoad`）+ 2 ABI 窄化（`z_start/z_skip`）+ 1 `genBody` P0 + 7 ADD（z_label_bbs 惰性建块等）；`codegen.zig`/arch/c 为 guard。
- **链接/构建 5 文件**：`Config`/`dev`/`main`/`zig_llvm.cpp` + `CMakeLists`/`build.zig`（9 hunk，见 §5）。

### 5) 结论

- **移植友好**：✅ 是。差异集为“ADD 123 / MOD 45”结构（以 09-11 审计口径），MOD 中 44 机械、1 需脑（llvm genBody），**无潜入式改动**，`grep z-` 可抽补丁，支持“先搬新文件+ADD，再处理 MOD”的单向重放顺序。
- **架构正确**：✅ 是。分层、标记、类型、校验、后端五层各自闭环，且与 spec（`docs/zpass-final.md`）同构；`assertions_on` 常开 + `--verbose-air` 可观测，错误路径响亮。
- **建议**：port 时按本报告总表自上而下搬运，首跳验证 `Zir u16` 与 `llvm genBody` 两处，其余文件可脚本化合并；`z_hidden_param_count` 四处同步建议加一条编译期相等断言（一行成本，防漂移）。

<!-- z_lower.zig 专题待展开 -->

### 7.12 `src/codegen/llvm.zig` 详审（用户令 2026-09-16：22 hunks 逐个展开）

> 方法：纯只读静态分析（`read`/`grep`，零编译零执行）。基线 `git diff -U3 15a2fd51 HEAD`。
> 结论先行：**15 MOD（10 deliveness + 4 ABI + 1 genBody）+ 7 ADD**；deliveness/ABI 全部机械隔离、上游零行为差；
> 唯一真风险在 genBody 终结符臂（P0），已收敛为“理论可达、实践罕见”的精确残留 + 可落地的收紧建议。

#### A. Deliveness 10 MOD（机械 ✅，上游零行为差）

- 8 处 `liveness.isUnused(inst)` → `fgIsUnused(self, inst)`（hunks @@-1501/4666/4857/5496/6264/6275/7814/7955，散布 try/可选payload/errUnion 两处）：`fgIsUnused = liveness 非空才判、无则 false`。非 z 函数 liveness 非空 → 与上游逐行同义；z 函数 null → 保守全发射，LLVM DCE 兜底。纯包装，无语义分支。
- @@-1501 `.liveness = liveness.*.?` → `liveness.*`：仅删断言，**函数签名未动**（仍收可选值），上游合并零冲突。
- @@-4666 字段放宽为可选 liveness：类型放宽，所有使用点已同步转 `fgIsUnused`/显式 null 分支，无漏网直接访问（grep 确认仅剩 `== null` 与 `.?` 两处合法形态）。
- @@-9736 `canElideLoad` 首行加 null 回退 false：保守不消除（只亏优化不亏正确 ✅）；非 null 路加 `.?`，与上游同义。
- @@-7983 `err_ret_trace == .none` 走 0 值路：**10 个中唯一带新语义**的一个——deliveness 下该指令过去总在发射前死掉，trace 恒空，现在取“0 路”。上游路（trace 非空）代码原样后移，零行为差；z 路正确性由 spec 背书（注释已引）。归类：机械合并 + spec 语义，port 时照搬。
- Port 合并规则 D1：上游此后新增的任何 `liveness.isUnused` / `categorizeOperand` 使用点，一律套 `fgIsUnused` / null-guard，同构处理。

#### B. ABI 窄化 4 MOD（隔离 ✅，全由 `is_z_fn` / `ret_ptr` 门控）

- @@-2607 调试参数循环初值改 `z_start`（`is_z_fn ? len-3 : 0`）：上游恒 0，零行为差。
- @@-12652 `iterateParamTypes` 初值 `zig_index = 0` → `z_skip`（同上）：原型/实参/调用三处消费者经同一迭代器自然一致，注释已写明。重构风险低（若上游改迭代器，重贴一行初值）。
- @@-8070/8109 `directReturn = isNextRet(body_tail)` → 追加 `and ret_ptr != .none`（两个 WrapErrUnion 对称两处）：上游不变式（sret 槽恒在）下同义；z 体（lowering 拒收、user error union 寄于 ActorRet、无槽可写）回落 alloca。注释双向写清何时走哪路。
- Port 合并规则 B1：这 4 处均为“门控表达式追加”，合并时保留追加的右半即可。

#### C. 7 ADD（隔离 ✅）

- @@-14 `z_hidden_param_count` 引自 AstGen（单源，comptime_int 免 cast）；@@-1522 `is_z_fn` 初始化 + actor 预扫（`.arg` 计数）；@@-4699 四字段 + @@-4785 `z_label_bbs.deinit`（deinit 闭环 ✅）；@@-5113 marker 泄漏 7 臂全走 `todo()`（响亮非 unreachable ✅，信息带 z_lower NYI）；@@-5989 `zGetLabelBlock`（惰性建块 id 键）+ 五发射函数（incoming 配额与 Builder 断言配对，注释逐一标上游对照物）；@@-9544 `airArg` undef 路（user 段给 undef，by-ref 补指针形——注释解释了因果 ✅）。
- 隐式不变式（建议级）：`z_total_args - z_hidden_param_count` 无下溢断言。静态成立链：AstGen 恒贴 3 隐藏参 + extern z_fn 前端拒收 ⇒ total ≥ 3。但无 `assert` 护栏，建议补一行（port/重构防漂移）。
- Port 合并规则 C1：ADD 段与上游零交叠，直接保留。

#### D. genBody 终结符臂 P0（@@-5092，唯一共享路径 ⚠️→ 收敛为精确残留 + 收紧建议）

- 改动：`ret/ret_safe/ret_load/cond_br/switch_br/loop_switch_br/loop/trap/unreach` 8 个上游臂 + `z_indirectbr/z_br/z_condbr` 3 个新臂，由 `return` 改为“发射后有后续则 continue、无则 return”。
- 静态证据链（只读）：
  1. 用户直线代码不可能成为 follower——AstGen 前端拒收终结符后语句（`AstGen.zig:455/2582 "unreachable code" + "control flow is diverted here"`，双处静态确认）。
  2. `.call` 臂未动：noreturn 调用仍走老路；且该臂内上游 TODO 注释自证“noreturn 调用后本就有后续指令”，该路径行为零差。
  3. `airDbgStmt/airDbgEmptyStmt`（llvm.zig:7328 起）只写 `debug_location`、返回 `.none`，**不发射任何 Builder 指令**——最常见的 mustLower follower（dbg 系）即使被多发射也是无操作，安全。
  4. 因此上游形 AIR 下 `continue` 仅在 Sema 内部产物把 mustLower **且** 真发射指令的 inst 放到终结符同体之后时才产生行为差（上游直接 return 跳过，我们会发射进已终结块）。
- 判定：**理论可达、实践罕见**（触发需三条件叠满；直线代码已被前端排除）。不拦路，但必须留合并规则。
- 收紧建议 S-P0（给 z_lower 轨确认）：把 `continue` 条件收紧为“下一条是 `.z_label` 才继续，否则 `return`”——plant 的 follower 按设计恒为同体 `z_label`（代码注释 V55 多处自证），收紧后非 z 路径与上游逐字节同义，plant 不受影响。caveat：需对照 plant follower 全清单确认无非 z_label follower（属 z_lower 轨，不在本节断言）。
- Port 合并规则 D1（强制）：上游此后新增/改动的任何终结符臂，一律套同样包装（或收紧版）；`// zig fmt: off` 区注意保持。

#### E. 本文件 Port 合并清单（一页纸）

1. 先合 7 ADD（零冲突）→ 10 deliveness（套规则 D1）→ 4 ABI（保留门控右半）→ 最后看 genBody（套规则 D1，逐臂确认）。
2. `fgIsUnused`/`zGetLabelBlock`/`airZ*`/`z_*` 字段函数名全带 `z`/`fg` 前缀，`grep` 可整坨抽走。
3. 行数账：`+291/-24` 中直接改变上游行为的是 0 行（全部门控/包装/新增）；唯一改共享控制流的是 genBody，且已收敛（见 D）。

### 7.13 z 标识全覆盖审计（用户令 2026-09-16：有无标识冲突/命名歧义？只读实证）

> 方法：`git grep` 基线碰撞扫描 + 新增标识符清单盘点 + 易混对逐一核对。结论：**基线零碰撞；37 文件新增标识符除 2 个漏网外全带 z 标记；另有 2 处易混名 + 1 对大小写内建需关注。**

#### 零碰撞三证（基线 15a2fd51）

1. `z_call/is_z_fn/ZSpawn/spawn_alloc/ActorRet/ResumeArg/z_label/z_indirectbr/fgIsUnused/z_hidden_param` 全基线 grep——零命中（唯一命中为 vendored C++ `mz_calloc` 子串误报，无关）。
2. 基线 `BuiltinFn` 无 `Task/spawn/resume/cancel/yield` 内建——6 新原语零冲突。
3. 基线 `lib/std+src` 无 `z_fn`/`z_call` 作标识符——上游自带树不受关键字化影响（野生存量代码若有用此二名的，属关键字引入的已知接受成本）。

#### 标记覆盖盘点（✅ 覆盖，附例外）

- ZIR 8 Tag / AIR 12 Tag 全 `z_` 前缀；Sema `zEval/zGuard/zRecord/zCallee/zGet`、AstGen `zNote/zCheck/z_fn_stack/z_defer_depth/ZFnScope`、FuncGen `is_z_fn/z_total_args/z_arg_ordinal/z_label_bbs`、llvm locals `z_skip/z_start`、Zcu 7 字段中 6 个（`z_lower_fns/z_expand_active/z_fn_user_ret_types/z_fn_task_types/z_actor_ret_ty/z_call_edges`）——全覆盖。
- `is_z_fn` 跨 `Zir.FuncFancy/InternPool.FuncType/FuncGen` 同名复用：一致非歧义 ✅。`trailing_undefs`（上游 `CallArgsInfo` 加字段）以 `z-pass:` 注释标记：上游结构体字段沿用语义名 + 注释标记是正确模式 ✅。`fgIsUnused` 以宿主 FuncGen 为命名空间 + fg 前缀 ✅。`resolveValue/analyzeFnBodyInner` 仅放宽 pub 未改名 ✅。枚举字面 `.@"z_call"` 引号系 fork 关键字自举必需（§7.11 已实证），非风格问题 ✅。

#### FIND-08（命名歧义）：`ZSpawn` 同名不同形 ×2

- `Zir.Inst.ZSpawn{allocator, callee, args}`（Zir.zig:3128）vs `Air.ZSpawn{allocator, call, alloc}`（Air.zig:1333）——同名、异构、分属两命名空间。同名暗示同物，实为两阶段各自定义的 payload。建议：改名其一（如 Zir 侧 `ZSpawnArgs`，与其 `callee+args` 语义贴合）或双边注释互指“非彼 ZSpawn”。

#### FIND-09（建议级）：`zCallUserRetTy` vs `zCalleeUserRetTy` 仅差两字符

- Sema.zig:7039 前者为 call-site 适配器（拆 inner `.call` 取 callee 后委托），:7059 后者为 callee 解析器（查 R 表）。语义分工正当（callsite vs callee），但视觉差仅 "ee"，误读误调风险高。建议前者改 `zCallSiteUserRetTy`（调用点显式化），或合二为一。

#### FIND-10（建议级）：漏网 2 个无标记 fork 专属名

1. `Zcu.frame_ty_of`（Zcu.zig:185）——frame 系 z 帧概念，7 姐妹字段 6 个带 z，独它没有。建议 `z_frame_ty_of`（deinit 点同步改，2 行）。
2. `dev.Env.llvm_only`——fork 专属变体无标记。改名牵连 `-Ddev=` 传参（CMakeLists/文档/脚本），若改需同步三处；或至少在变体定义处加 `// z-pass fork-only` 注。由用户定夺改名还是加注。

#### 观察 O-1（spec 层，不擅动）：`@Task` / `@task` 大小写对

- 上游内建无“仅大小写区分”的先例（`@Type` 等皆无小写孪生），此对易误触（差一个 shift），review/测试须刻意区分。附带 `z_task` vs `z_task_ty` 后缀区分是一致的 ✅，`std.ztask.Task` 与 `@Task` 跨命名空间同名属刻意设计 ✅。改名 = spec 语义层变更，需用户明确决策，本节仅记录不提议案。

## 8. 2026-09-16 — z_lower.zig 专题 review（A）：现状 / 架构 / 业界对标

> 范围：设计与实现思路层（代码细节逐行审计为后续 B 轮）。方法：纯只读。输入：`zpass-final.md`（spec §1–§5/§8）+ `uniform-lowering-study.md` + `unified-frame-and-lowering.md` + `zlower-architecture-review.md` + `discussions/2026-09-14-flat-cfg-spike.md`（§1.1–1.18）+ `zpass-glossary.md` 全文 + `z_lower.zig` 15693 行结构测绘 + 业界锚点第一手抽查（LLVM CoroSuspend/switch 形态、zig-0.10.1 `gen_suspend_begin`+`LLVMAddCase`，`ref/` 四家俱在）。
> 度量口径：转述文档记载数字时标注“（文档载）”，静态实测标注“（实测）”。矩阵/423 例数字因只读禁执行未复测，一律转述 spike 文档 §1.16–1.18（09-15）。

### 8.1 新旧混存验证：用户猜想证实 ✅（量化）

| 路径 | 代码体 | 行数（实测，函数起止） | 世代 | 状态 |
|---|---|---|---|---|
| plant comp 管线 | plantSurveyShape 2088 + plantPrepare 500 + plantFrontAssemble 681 + plantFlatSegments 483 + plantElseTail 396 + lowerCompLoop 549 + lowerCompSwitch 183 + LoopBodyFast ~430 + lowerCompPlant 117 + lowerCompositor 888 | **5538** | 旧（flatten/形状动物园世代，前 §2 决策） | comp 回落兜底，仍在接绿 |
| lowerLeaf | 本体 ~1340 | **1340** | 旧（leaf 独立世代） | leaf 回落兜底 |
| flat（Part 19） | FlatPlan/FlatCfgEmitter/发射器/探针 | **2068**（13625→15693） | 新（keep-body/CFG 世代，09-14 起） | leaf+comp 双入口优先试 |
| 共享 | helpers/survey/drive/spawn/writer/verify/assert | ~6700 | 跨世代 | FrameLayout 等已收敛 |
| **合计** | | **15693** | | 09-14 的 13288 → **+2404** |

- 双入口事务化（`zLowerFnBody:803` leaf 侧 + `lowerCompPlant:11434` comp 侧）：`if (enable_flat_cfg_spike) { probe; snapshot; flatCfgEmitPlan ? return true : restore+dropFrameKeys; }` 再入旧路——模式一致，纪律好（ZSnapshot 回滚 + `assertLowered` 门 + `dropFrameKeys`）。
- 增长解释：+2404 几乎全是 Part 19 增量（spike 落地中），**零删除提交**（近 15 提交增删比全为 +N/-个位数）——过渡期并行是预期的，但删除侧尚未启动（见 FIND-12）。
- Part 导航图已更新（Part 19 (spike) 入图 ✅），`getTupleType` 全文件仅 1 处（实测 ✅，S0 收敛保持）。

### 8.2 Spec 符合度审计（逐节）

- **§1（语义总纲）✅**：三域分发（leaf/comp/drive-spawn）与“禁 mix/无 z 元素拒”一致；`emitEntryDispatch` 共用 ×4 处（含 flat:15593）= R5 `base+pc` 计算 goto 落地一致；FrameLayout 角色无 Result（appendPc/Param/Var/Child/Carriers/SpillLike）= R4“帧无 result 字段” ✅；`spawnMarkerThroughJoin` 零命中（实测 ✅，§3 同体链退役落实）。
- **§2 keep-body ✅（新路）/ ⏳（旧路过渡保留）**：flat 即 keep-body（体→标签、站→续接、无 chunk）；plant 的 segments/chunks/deny-list 痕迹仍在（过渡期兜底，待删）。glossary 已把 chunk 标旧词 ✅。
- **§3 Task.entry ✅**：drive 经 entry 间接调用（前轮已核），无回退。
- **§4 指针提升 ⚠️ 偏离（FIND-13）**：spec 要“按需提升”（不跨者留栈、帧不膨胀），实现是 **frame-everything**——leaf `plant var framing`（:2477 全 alloc 进帧）+ flat“every alloc takes a frame slot”（Part19 +1640）+ 门注释（:1301“无栈残留”）。正确性上是“宁可多提”的极限形态（安全 ✅），但与 §4 成本模型（栈局部零成本/帧最小化）**明示冲突**，且 metrics 帧字节水位会被系统性抬高（正中 study §6 “质量回退”预警）。要求：记为**显式偏离**（非默许），phase-2 收紧时有账可对；另 comp-legacy 主路**无** var framing（“Legacy path has no var framing”，plantPrepare 注释原话）而是选择性槽——三路帧策略不统一，见 Q-04。
- **统一指令（unified-frame doc）⏳ 进行中**：Frame/前导材料统一 ✅（构造器+四函数共用）；发射器统一 = flat 本体（进行中）；“z_call 结果=普通 local”在途（近提交 d0a92e14/f16eb513 正向）。`plantPrepare:10380` 与 flat:15593 的 frame 注册双规并存，待收敛。

#### Q-04（需审计，非 verdict）：comp-legacy 的取址跨挂起保护链

- leaf/flat 靠 frame-everything 买断正确性；comp-legacy 靠选择性槽 + 门。`straight_allocs` 追踪 + 若干 alloc 相关拒因存在，但“取址局部跨 suspend 在 comp-legacy 下要么被拒、要么 frame 化、要么静默错”三选一**无显式总账**。spec §4 纪律明言漏提 = 静默错（无响亮模式），此类候选必须逐条钉死。要求：对 comp-legacy 做一次“取址×跨挂起”保护链审计（ survey straight_allocs:7505/7967/8501/8803 + 拒因 `plant-alloc-void-nyi` 等为起点），结论记档；若发现门外漏 → 按 fail-fast 补拒因（进度风险），绝不放行。

### 8.3 业界对标独立复核（第一手锚点已验）

- 研究映射公允 ✅：LLVM `coro.suspend`+switch 恢复形态、zig-0.10.1 `gen_suspend_begin`（:2780）+`LLVMAddCase(switch)`（:2786）+resume_index 回存（:2787）皆亲验；`ref/{llvm,gcc,rust,zig-0.10.1,zig-history}` 俱在，对照可复现。“变换只做在控制流已退化为块+标签的那一层”四家共识成立；plant 在结构化 AIR 层劈分确为离群（D1 独立认同）。
- flat 正在收敛到共识 ✅：体→块标签、站→续接标签、入口单动态派发 = CoroSplit/actor/StateTransform 同一形状的不同拼写。GCC“await 提临时变量、容器保持原生”（统一 AST 变换）与 flat“每体终止符就地处理+join 标签”同构——这是 study 着墨不足的一处**趋同证据**，补记于此。
- 剩余差异皆有 conscious spec 背书，无异议：(i) 派发编码 base+offset indirectbr vs 有界索引 switch（study §2.1 已定为正交后项）；(ii) 值类型帧单次分配（§2.1 child union = ztask 核心设计 ✅）；(iii) 无 destroy stub（defer 代析构，spec §5.2 ✅）；(iv) 协作取消（spec §5.5 ✅）。
- 未吸收的业界课（排期建议）：(a) zig-0.10 `gen_assert_resume_id`（:2740-57）式垃圾 pc 校验——indirectbr 下垃圾 pc=UB，有界索引后可补， robustness 项；(b) Rust `live_locals_at_suspension_points` 数据流 = 我们的 stage-2 省略层（已计划，不提前）；(c) LLVM“弃每站独立 resume 函数”教训 = 删除 plant 的外部背书（ подкреп FIND-12）。

### 8.4 干净度：FIND +  exemplary

- **FIND-11（命名冲突）**：`plantFlatSegments`（plant 管线内“直筒段流”发射器，其 flat=直线段）vs `flatCfg*`（新“扁平 CFG”发射器，其 flat=flattened CFG）——同词异义，并存 483+2068 行。建议前者改 `plantStraightSegments`（直筒本义），术语表同步。
- **FIND-12（删除债，P0 管理项）**：flat 增长 +2404、删除提交 0；“按族接管+每族删除旧代码”（已裁路线）尚未兑现首例。风险：双路并行期 bug 修复需双份打补丁 + 文件 Fuel 式增长。要求：建**按族 owner 表**（if/switch/block/nested/loop/try × {flat-owned / plant-owned / 争夺中} + 删除倒计时），每接管一族删一族，不积压。当前矩阵 76 pass（文档载 09-15）中尚无整族全绿 → 删除未启动是正确的，但表必须先建。
- **FIND-14（开关定性）**：`enable_flat_cfg_spike = true`（:13630 const）已从“spike 探针开关”（§1.13 原意：评估前置 false）演变为**双入口永久分发**。若终态是 flat 全接管后删 plant+删开关，必须显式标注“过渡态 + 删除计划”（见 FIND-12 之表），否则 calcify 成当初明确否掉的“双路并行+开关”。
- **观察**：`log.debug` ×118（实测；spike 期探针日志可接受，收尾 scrub 记账）；`return false` ×378（门防火墙，by design ✅）；verifier `plantPreconditionViolation` + 故障注入可失败证明（§1.12.1）是**机制化 F1 教训的范本** ✅；Part 19 入导航图 ✅；`FrameLayout` 单一构造器 ✅。
- **流程漂移记录**：spike 原定“throwaway 分支隔离、master 只收文档”，现 flat 直接落 master 主线（`git log` 全是 master feat）。若为重裁需补一行决策记录；若只是“分支已合”则无事——要求确认并记一笔（5 分钟事项）。

### 8.5 待改进清单（按序）

1. **P0**：FIND-12 按族 owner 表 + 首删（任一 flat 全绿族即删对应 plant 发射器，验证“可删行数”度量）；Q-04 comp-legacy 取址保护链审计。
2. **P1**：FIND-13 偏离记账（frame-everything vs §4，phase-2 收紧项立案）；FIND-11 改名；S-P0 收紧（§7.12D，`continue` 限 `.z_label` follower，需 plant follower 清单对照）；垃圾 pc 校验排期（有界索引后）。
3. **P2**：`log.debug` scrub；metrics 帧字节水位基线重打（frame-everything 下的数与 §4 目标分开记两本账）；`plantPreconditionViolation` 前件随 flat 接管扩展（flat 侧 decline 位已自命名 ✅，见 f16eb513）。
4. **不做**：轴 B 改 switch（正交后项）；动 spec（范围纪律 unified §0.1，违者停下讨论）。
