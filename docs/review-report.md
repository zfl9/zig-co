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
|28 | `src/codegen/llvm.zig` |291|24|后端主块|中-高|✅|⚠️ 需脑|13 MOD（10 deliveness +2 ABI +1 genBody P0）+7 ADD，单文件风险见详述 |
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
