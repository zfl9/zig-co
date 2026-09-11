# work/zig-src 全量差异审计（port-friendly 专项，2026-09-11）

基线：`15a2fd51`（vendor: zig 0.15.2 纯上游）→ HEAD（master，已含 z-pass FF 合并）。
方法：`git diff --numstat/--name-status` 定量 ＋ hunk 级自动分类（ADD 纯增 / MOD 含上游删行）
＋ 全部 45 个 MOD hunk 人工复核 ＋ 标记覆盖率统计。只读审计，未碰源码。

## 1. 总账

- **38 files changed, +12693 / −77**；`--name-status`：A=2（新增），M=36（修改），**D=0（零删除）**。
- 新增 2 文件：`src/z_lower.zig`（10658 行，pass 本体）、`lib/std/ztask.zig`（58 行，用户态 API）。
- 修改 36 文件共 **166 hunks**：ADD 纯增 123，**MOD（含上游删行）45**，纯删 0。
- 标记覆盖率（hunk 级，含 `z-pass/is_z/zTodo/ztask/z_call/z_spawn/z_fn/.z_` 任一）：
  **135/166 = 81%**。未标记 31 个多为“块首有标记、条目无重复标记”的表格式条目
  （如 BuiltinFn 的 `cancel/spawn/Task` 表项——块注释 `// z coroutine primitives (z-pass …)`
  在同一 hunk 上下文内，port 时以 hunk 为单位可见，不丢）。

## 2. 分层清单（按 +行数排序）

| 文件 | +/− | hunk ADD/MOD | 性质 |
|---|---|---|---|
| src/z_lower.zig（新） | +10658/0 | 1/0 | pass 本体，单文件隔离 |
| src/Sema.zig | +638/−5 | 18/5 | 5 处 MOD 全为单行容纳（见§3） |
| lib/std/zig/AstGen.zig | +259/−5 | 20/5 | 同上：thread 参数 / switch 加臂 / 条件加项 |
| src/codegen/llvm.zig | +255/−20 | 7/13 | **风险最高，见§4** |
| src/Air.zig | +141/0 | 9/0 | 纯增（新 Tag＋helpers） |
| src/Air/print.zig | +92/−2 | 2/1 | 1 处 MOD：select 打印容纳 scalar |
| CMakeLists.txt | +90/−20 | 0/4 | 构建：版本推导＋stage3（构建期差异，port 重放即可） |
| lib/std/zig/Zir.zig | +85/−4 | 7/3 | **Tag 枚举 u8→u16（tag 空间 251/256 耗尽）**，代码内已写 port note |
| lib/std/ztask.zig（新） | +58/0 | 1/0 | 用户态 API，零上游耦合（仅 `@import("mem.zig")` 行内一次） |
| build.zig | +55/−9 | 1/5 | 构建：dev.Env/版本/metadata（构建期差异） |
| lib/std/zig/BuiltinFn.zig | +51/0 | 6/0 | 纯增：6 原语注册表 |
| src/Air/types_resolved.zig | +40/0 | 4/0 | 纯增 |
| src/dev.zig | +38/0 | 2/0 | 纯增：Env+Feature 门控 |
| src/Zcu/PerThread.zig | +32/−2 | 3/2 | 2 处 MOD：analyzeFnBodyInner 可见性＋ret_ty 容纳 |
| src/Zcu.zig | +27/0 | 3/0 | 纯增（frame_ty_of 等查询表） |
| lib/std/zig/AstRlAnnotate.zig | +23/−1 | 1/1 | 1 处 MOD：@Task 零参无 RL 语义 |
| src/print_zir.zig | +22/0 | 2/0 | 纯增 |
| lib/std/zig/Parse.zig | +19/−1 | 4/1 | 1 处 MOD：`eatToken(.keyword_fn) orelse eatToken(.keyword_z_fn)`（fn_proto 复用） |
| src/InternPool.zig | +17/−1 | 10/1 | 1 处 MOD：FuncType 加 `is_z_fn: bool` 位 |
| src/Compilation/Config.zig | +15/0 | 2/0 | 纯增：use_llvm/use_lld 强制位 |
| src/codegen/aarch64/Select.zig | +13/0 | 1/0 | 纯增 |
| src/Type.zig | +9/0 | 1/0 | 纯增 |
| lib/std/zig/Ast.zig | +8/0 | 3/0 | 纯增（节点 tag 注册） |
| src/Air/Legalize.zig | +7/0 | 1/0 | 纯增 |
| src/main.zig | +6/−2 | 0/2 | 2 处 MOD：`-fno-llvm/-fno-lld` 静默忽略（CLI 瘦身铁律） |
| src/Air/Liveness.zig | +6/0 | 2/0 | 纯增（null 容忍） |
| lib/std/zig/tokenizer.zig | +6/0 | 3/0 | 纯增（4 关键字注册） |
| src/Air/Liveness/Verify.zig | +3/0 | 1/0 | 纯增 |
| src/codegen.zig | +3/−1 | 0/1 | 1 处 MOD：`.stage2_llvm` 并入 liveness-skip（aarch64 上游先例） |
| src/zig_llvm.cpp | +2/−4 | 0/1 | 1 处 MOD：`assertions_on` 常开（verifier 留守，review §9.3 定案） |
| arch/*CodeGen ×4, codegen/c.zig | +2/0 ×5 | 1/0 ×5 | 纯增：各 2 行（mustLower 豁免类） |
| lib/std/std.zig, ZonGen.zig, Ast/Render.zig | +2/+2/+1 | 全 ADD | 纯增（ztask 导出＋渲染关键字） |

## 3. Sema/AstGen MOD 全录（10 处，全部单行容纳式，port 模板级）

Sema（5）：`resolveValue` fn→pub（供 z_lower 读）／`zir_call.count` 加 `+ trailing_undefs`
（新字段单行容纳）／naked-fn switch 加 `.@"z_call"` 臂／`call_tag`→`call_tag_by_modifier`
改名＋新增 `const call_tag = call_tag_by_modifier`（actor 内调用恒 `.call`）／
FuncType key 加 `.return_type=(z_user_ret orelse bare)`＋`.is_z_fn`。
AstGen（5）：`callExpr` 尾参 thread `.call`（2 调用点＋1 定义点 `.tag=direct_tag`，
`.@"z_call"=>zCallExpr` 独立臂）／`addEnsureResult` switch 加 `.@"z_call"` 臂／
func_fancy 条件加 `or args.is_z_fn`（plain .func 无 bits 位可记）。
**判定**：无一处改上游判定逻辑，全部“加臂／加参／加或项”——port 时 upstream 同位置大概率
原样存在，冲突即改即合。

## 4. llvm.zig（13 MOD，唯一需盯防文件）

Deliveness 系（10，机械可重放）：`liveness` 字段 `Air.Liveness`→`?Air.Liveness`、
`.liveness = liveness.*.?`→`.liveness = liveness.*`、6 处 `isUnused` 守卫删除／容纳
（`fgIsUnused` null=false 包装＋`canElideLoad` 短路＋err_ret_trace 取 0 路）、
`categorizeOperand` 调用点 `fg.liveness.?`。
Actor ABI 系（2，语义窄化）：debug param 循环 `0..len`→`z_start..len`、
`iterateParamTypes` 加 `z_skip`（prototype/args/calls 三处统一窄化，注释已写明三方一致性）。
**共享路径系（1，最高风险）**：genBody 终结符派发 `=> return self.airX(inst)`（cond_br/
switch_br/loop_switch_br/loop/ret/ret_safe/ret_load 7 臂）改为
`{ try self.airX(inst); if (i+1 < body.len) continue; return; }`＋新增 z_br/z_condbr/
z_indirectbr 三臂。**这是全仓库唯一改动“所有函数共享控制流”的 hunk**：若上游重构
genBody（如改迭代器、加新终结符），此处必冲突。缓解：改动模式高度规则（每臂同构三行），
重放成本低；但 port checklist 必须单列此 hunk 为 P0 复核项。

## 5. 耦合面（新文件对上游的依赖）

- `z_lower.zig` import 面：仅 `std/Air.zig/InternPool.zig/Sema.zig/Type.zig/Zcu.zig`
  （6 个，无 codegen/llvm 依赖——读 Sema、写 AIR，单向）。
  高频符号：`Air.Inst(527)/Air.internedToRef(174)/Zcu.SemaError(68)/Type.fromInterned(58)`——
  均为上游稳定 API 层（AIR 指令构造＋类型 intern），非内部实现细节。
- `ztask.zig`：零上游耦合（纯用户态，无 @import 文件头）。
- 结论：新文件呈“薄腰”结构——port 时只要 AIR/Sema 公共 API 不变，z_lower 整文件搬运。

## 6. 总 verdict

- ✅ **Port-friendly 合格**：D=0（禁删文件铁律遵守）、MOD 全部有 z-pass 注释、
  81% hunk 标记率、Sema/AstGen/Zir/Parse/InternPool 等 10+ 文件的 MOD 全为单行容纳式。
- ⚠️ 三项 port 负债（已在代码内注释，checklist 单列）：
  1. llvm.zig genBody 终结符派发（§4，P0 复核）；
  2. Zir Tag u8→u16（若上游自行扩位/回收 tag 可 revert，代码内有 port note）；
  3. 构建文件版本/stage3 逻辑（CMakeLists＋build.zig 共 9 MOD，构建期重放，与语义无关）。
- 建议：后续 upstream-pull 时按本表自上而下重放，先搬 2 新文件＋123 ADD hunks（零冲突），
  再处理 45 MOD（其中 44 机械、1 需脑：genBody）。

## 7. 逐文件展开 review（除 z_lower.zig 外全部 37 文件，用户令 2026-09-11）

按编译管线顺序。verdict 符号：✅ 干净通过 ／ ⚠️ 有问题（编号 FIND-01..03，需整改）／
❓ 提问（不拦路）。

### 7.1 前端：tokenizer → Parse → Ast → Render → ZonGen → std.zig

- **tokenizer.zig（+6）**✅：`z_call`/`z_fn` 两关键字，三处注册（keyword 表／Tag 枚举／
  lexeme），教科书式关键字添加。注：step1 曾注册四关键字（z_spawn/z_yield 后改为
  builtin）——当前“2 关键字＋6 内建”分工是设计演进结果，一致无残留。
- **Parse.zig（+19/−1）**✅：唯一 MOD 是单行容纳
  `eatToken(.keyword_fn) orelse eatToken(.keyword_z_fn)`；z_fn 复用 fn_proto 节点
  （main_token 保留原关键字，下游以 token tag 区分，Render 零改动还原源码拼写——
  最高明的“零新节点”设计）；z_call 取 curly-suffix operand（注释写明优先级，
  `z_call f() + 1` 等价 `(z_call f()) + 1`）；container 恢复表两处加臂；type 位接受 z_fn。
- **Ast.zig（+8）**✅：z_call 进 firstToken/lastToken＋Node.Tag 文档条目，无他。
- **Render.zig（+1）**✅：z_call 与 nosuspend/comptime 同臂渲染（前缀式一致）。
- **ZonGen.zig（+2）**✅：z_call 在 ZON 子集 `=> unreachable` 防御臂（parser 先拒，
  此为纵深）。
- **std.zig（+2）**✅：`pub const ztask` 导出＋doc，一行。

### 7.2 语义注册表：BuiltinFn / Zir / AstRlAnnotate

- **BuiltinFn.zig（+51）**✅：6 原语双表注册（Tag 枚举＋list，字母序归位）：
  @cancel(2)/@resume(2)/@spawn(3,maybe-err)/@Task(0)/@task(0)/@yield(0)。
  `@"resume"` 加引号（resume 曾是关键字，后删——与 966c5dea 呼应）。块首注释带 z-pass
  标记，条目虽无逐行标记但 hunk 内聚，port 可见。
- **Zir.zig（+85/−4）**⚠️：8 新 Tag（z_call/z_task_ty/z_resume_arg_ty/z_yield/z_spawn/
  z_resume/z_cancel/z_task）＋Tag 枚举 **u8→u16**（tag 空间 251/256 耗尽，代码内有
  port note，可 revert 设计✅）＋FuncFancy.is_z_fn 位（u23→u22 备用位，无布局膨胀✅）
  ＋ZSpawn payload＋4 处分类表加臂（isNoReturn/isAlwaysVoid/对应 data_field_map 全到，
  无遗漏✅）＋findTrackable 两处（z_call 复用 Call 追踪✅）。
  ⚠️ **FIND-01**：注释写 "the six primitive markers"，实际新增 **8** 个——计数 stale
  （六原语时期遗留），改 "eight" 或删计数。
  ⚠️ **FIND-02（AGENTS 门禁级）**：L1093 与 L1098 句尾全角句号（中文标点混入源码注释），
  必须改半角。
- **AstRlAnnotate.zig（+23/−1）**✅：唯一 MOD 是 `.import` 臂加 `.Task`；z_call 透视包装
  （内层 call 按普通 RL 标注，非法内层留给 AstGen 报——保守返回 false✅）；5 原语全
  ResultInfo.none。RL 语义“无结果位置”判定正确（markers 不消费 RL）。

### 7.3 AstGen（+259/−5）：5 MOD＋大段新增，全✅，附 1 提问

- 5 MOD 全单行容纳：callExpr 尾参 `direct_tag`（2 调用点传 `.call`＋定义点用参）／
  addEnsureResult 加 z_call 臂／tryExpr 调用点补参／func_fancy 条件加 `or is_z_fn`
  （plain .func 无 bits 位可记——逼出 fancy 编码，注释写明因果✅）／lval 等三处分类加臂。
- 新增：`z_fn_stack` 嵌套隔离（defer 弹栈，注释写明存 index 不存指针防重分配✅）／
  `z_defer_depth`（deferStmt 进出 ±1，fn 进出存取清零——suspend 禁入 defer 区✅）／
  fnDecl 入口四禁（extern 无体／inline／export／callconv，响亮拒✅）＋variadic 禁／
  隐藏三参手工合成（PtrType 手工装配，注释标明镜像上游 emit 尾✅）／fn 尾分类检查
  （mix 禁／空禁，单遍扫描不随泛型重复✅）／6 builtin 发射臂（Sema stub 先拒，
  职责边界注释✅）／zCallExpr（方法调用暂禁，松绑点写明在 Sema✅）。
- ❓ 提问：`z_hidden_param_count = 3` 在 AstGen／Sema／llvm／z_lower **四处同名定义**，
  靠注释 "keep in sync" 人肉同步。跨包（lib/std vs src）无法单源，现状可接受；
  建议 probe 加一条四处值相等断言（编译期抓漂移，成本一行）。

### 7.4 Sema（+638/−5）：最大块，5 MOD＋541 行主体，全✅，附 2 提问

- 5 MOD 全单行：resolveValue fn→pub／zir_call.count 加 trailing_undefs／naked-fn switch
  加 z_call 臂／call_tag 改名＋恒 `.call`（内层 actor 调用恒普通 .call，外层 marker
  carry R✅）／FuncType key 加 return 重写＋is_z_fn。
- 主体：8 stub 派发臂／ZTaskInfo＋zGetActorRetTy（mutex 惰性缓存✅）／zRecordUserRetTy
  （nav＋func 双键，泛型 owner 回退三级✅）／zCalleeUserRetTy／getZTaskInfo（root
  ztask_meta 缺省 void✅）／zGuardRuntime（comptime 禁 suspend 系✅）／zirZYield 等
  五发射器（ResumeArg 作 RL 供 struct 字面直构，如 @as✅）／zirZCall（隐藏参 arity
  双检防 u32 下溢✅→checkCallArgumentCount 全量复检→analyzeCall 复用→截区间只留外层
  marker✅）／zirZSpawn（tuple 检查／spread＋3 undef／spawn_alloc 原生 try 错误路归
  Sema✅／ResultType 校验／error-trace 存取点✅）／CallOperation 加 z_call／
  CallArgsInfo.trailing_undefs（analyzeArg 越界填 typed undef✅）／analyzeCall 入口
  z_fn 普通调用禁（判定位于 arity 之前，注释写明防隐藏参 inflated arity 掩盖
  must-z_call✅）／funcCommon 返回重写 ActorRet＋R 入表（IES 禁，响亮拒✅）／
  coerceExtra 顶门（z_fn 与 plain 互斥，双向报错✅，fn→ptr decay 处注顶门已拦✅）。
- ❓ 提问 1：PerThread z_body_ret_ty 查表三级 miss 后回落 ActorRet——静默回落是否该响亮
  失败？（“应无 miss”假设下无害，但属默认通过型。）
- ❓ 提问 2：`block.instructions.items.len = call_start` 截区间依赖“analyzeCall 的
  addInst 全落在区间尾且连续”——上游若在 analyzeCall 尾加后处理 addInst 即错位。
  建议注释加前置假设一句（port 防御）。

### 7.5 AIR 层：Air.zig / print / types_resolved / Legalize / Liveness×2

- **Air.zig（+141）**✅＋⚠️：12 新 Tag（7 Sema markers＋5 z_lower 合成：
  z_label/z_labeladdr/z_indirectbr/z_br/z_condbr），文档块写明谁发射／payload 布局／
  上游对照物（label/label_addr/indirect_jump/br/cond_br）——对照物齐全是 port 资产✅；
  typeOfIndex 四处归位（z_task_ty 用 unreachable 注不落盘✅）；mustLower 三分组
  （effectful 真／纯值假／终结符真，z_label 与 master label 同构✅）。
  ⚠️ **FIND-03**：`ZSpawn` doc 重复两段（L1327 旧设计＋L1332 新设计）——首段 stale，
  删一段。
- **Air/print.zig（+92/−2）**✅：唯一 MOD 是 select 打印容纳 scalar（vector 走老路，
  scalar 直打——路由 select 合法化注释✅）；9 个 writeZ 打印函数＋派发臂
  （--verbose-air 可验发射✅）。
- **types_resolved.zig（+40）**✅：z_spawn 三 ref 检查／z_call payload 自检／label 系各按
  语义检查——与 Air.zig payload 定义逐一对得上，无漏（交叉核过✅）。
- **Legalize（+7）**✅：12 markers 直通空臂（pass 先展开，残留直通）。
- **Liveness＋Verify（+6/+3）**✅：三处同构 unreachable 臂（LLVM 路跳过分析，不变量破即
  响）。与 `wantsLiveness=false`＋`liveness: ?` 容忍闭环（review §8 定案一致✅）。

### 7.6 类型系统：InternPool / Type / Zcu / PerThread

- **InternPool.zig（+17/−1）**✅：FuncType key 加 is_z_fn（eql＋hash＋flags 位 u9→u8，
  无宽度膨胀✅）＋extraFuncType 回读＋getFuncType/getFuncDeclIes 双 key＋
  getFuncInstance 双路透传（含 IES 路✅）。intern 去重语义正确（z_fn 与 plain fn
  永不互换✅）。
- **Type.zig（+9）**✅：`isZFn` 谓词（先判 .fn tag 再读 union 字段，注释防错读✅）。
- **Zcu.zig（+27）**✅：5 边表＋1 缓存，comp.mutex 门控注释＋deinit 逐一释放
  （§13.13 内存审计已覆盖✅）。
- **PerThread.zig（+32/−2）**✅：analyzeFnBodyInner fn→pub（spawn 嵌套同步分析用✅）／
  z_body_ret_ty 三级回退链✅（见 §7.4 提问1）／尾部 `z_lower.lowerFnBody` 钩
  （sema 存活、AIR 定稿、Liveness 未始三前置注释✅，失败走标准 AnalysisFail✅）。

### 7.7 后端/链接/构建

- **llvm.zig（+255/−20）**：13 MOD 见 §4（10 deliveness＋2 ABI＋1 genBody P0）；
  7 ADD：z_hidden_param_count／is_z_fn＋预扫计数／z_label_bbs（deinit✅）／marker 泄漏
  todo 路（响亮非 unreachable✅）／zGetLabelBlock＋airZLabel（airLabel 同构✅）／
  airArg undef 路。单文件风险已在 §4 定级，不重复。
- **codegen.zig（+3/−1）**✅：wantsLiveness 加 `.stage2_llvm`（aarch64 上游先例注释✅）。
- **aarch64/Select＋arch×4＋c.zig（+13/+2×5）**✅：六处同构 unreachable 臂。
  注：仅 6 个后端有此臂——与 llvm_only 瘦身一致（其余后端编译期剔除，加臂无意义✅）。
- **Config.zig（+15）**✅：use_llvm/use_lld 双强制（有 LLVM 支持的 target 直接 true，
  exotic 无 LLVM 走老路优雅错✅）。
- **dev.zig（+38）**✅：llvm_only Env＋Feature 矩阵（LLVM/LLD/MachO 留，其余砍，
  else 透传 full✅）。
- **main.zig（+6/−2）**✅：-fno-llvm/-fno-lld 静默忽略（注释指 Config＋瘦身✅）。
  注：静默忽略用户显式 flag 是 UX 折衷，已文档化，接受。
- **zig_llvm.cpp（+2/−4）**✅：assertions_on 常开（§9.3 定案：deliveness 后 verifier
  留守，注释写明仅 gate 两处 VerifierPass✅）。
- **CMakeLists/build.zig（+90+55/−20−9）**：构建期差异（版本推导＋stage3＋dev.metadata），
  语义零耦合，port 重放即可（§6 负债#3）。
- **print_zir.zig（+22）**✅：z_call 复用 writeCall＋5 marker 打印＋writeZSpawn。
  小 nit：writeZSpawn 尾多一空格（风格差一格，不拦路）。

### 7.8 新文件 ztask.zig（+58）✅

用户态 Task 泛型（Meta/ResultType/ResumeArg 三参）＋ActorRet（yielded/done）＋
spawn_alloc（Allocator.alloc 透传，size 占位由 pass 回填✅）。零上游耦合
（唯一 import 是函数内一次行内引用）。doc 头写清单形单形——与 Sema getZTaskInfo
三参实例化对得上✅。

### 7.9 整改清单（本节唯一输出）

1. FIND-02（门禁级）：Zir.zig L1093/L1098 全角标点改半角。
2. FIND-03：Air.zig L1327/L1332 ZSpawn 重复 doc 删一段（留新设计段）。
3. FIND-01：Zir.zig "six primitive markers" 改 "eight"（或删计数）。
4. FIND-04（卫生级，本轮回顾新增）：build.zig 尾 `// cache-rebuild marker` 孤注释——删或注因。
5. FIND-05（错误处理）：Sema.zig zRecordUserRetTy 4 处 catch {} 吞 OOM→改 try。
6. FIND-06（建议级）：Air/print.zig writeZLabel 三胞胎合一。
7. FIND-07（fmt 卫生）：Sema.zig 双空行，fork fmt 一键修。
5. 建议（非拦路）：z_hidden_param_count 四处同步加 probe 断言；Sema 截区间处补前置假设
   注释；PerThread R 回落改响亮失败或注为何不可能；writeZSpawn 尾空格顺手。

## 7.10 构建文件补深（回顾轮 2026-09-11，用户令：确认“深度”无水分）

前轮 §7.7 对 build.zig/CMakeLists.txt 只给了概要级结论，本轮把 9 个 MOD hunk
逐个展开，补齐深度。结论：构建期差异，与语义零耦合，port 重放即可（维持 §6 负债#3
定级）。

### build.zig（1 ADD＋5 MOD→实为 6 hunk）

1. `enable_llvm` 缺省 `orelse static_llvm`→`orelse !only_c`：LLVM 默认开，仅 bootstrap
   关；显式 `-Denable-llvm=false` 留作上游对比口✅。
2. `dev` 缺省 `.full`→`.llvm_only`＋失配 guard（llvm_only 配 !enable_llvm 直接
   fail-fast，不 ship 半残编译器✅）。
3. 版本串 `+ztask` 后缀：无 tag 时 rev-parse 回退、describe 不可解析时回退、
   `-dev.N+hash` 改 `+ztask.<hash>`（semver precedence 等于上游 0.15.2，
   `patch == 2` 类检查继续过✅）；`commit_height` 显式 `_ =` 弃用✅。
4. ⚠️ **FIND-04（卫生级）**：文件尾新增一行 `// cache-rebuild marker`——无解释的
   孤立注释，疑似顶缓存改动时间戳的手法残留。要么删，要么注“为何需要”（若构建
   系统依赖它，注释必须写明；否则就是噪音）。

### CMakeLists.txt（4 MOD hunk）

1. 版本策略大注释块（§6 定案：patch 跟上游＋`+` 后 metadata＋缓存隔离 V64 教训）＋
   RESOLVED 语义澄清（bootstrap zig1/zig2 版 vs stage3 版，465-commit stale hash
   实测教训✅）——注释即文档，port 时照抄。
2. `.git` EXISTS 检查改 exit-code 判定（work/zig-src 非独立 repo，向上找父 .git✅）＋
   无 tag 时 rev-parse 路＋VERSION_EQUAL 前 strip `+` 后缀（CMake 解析不了 metadata✅）。
3. stage3 传参：删 `-Dversion-string` 转发（build.zig 单源）＋删 `-Denable-llvm`
   （dev env 接管）＋ZIG_STAGE3_DEV_ENV 缓存项＋ZIG_STAGE3_OPTIMIZE 调试口＋
   stage3.args 落盘（zig2 直调迭代路✅）。
4. `add_custom_command(OUTPUT)`→`add_custom_target` 常跑（上游坑：无文件级依赖图导致
   改源码不重编，wrapper 删二进制强刷；现常跑＋zig2 内容缓存，warm 0.3s✅）。

### 回顾总 verdict

- 差异集锁定：38 文件＋12693/−77 与审计时完全一致（其间新 commit 未碰 zig-src）✅。
- 覆盖：37 文件（除 z_lower.zig）**全部有逐 hunk 记录**——§7.1～7.8 按管线展开＋
  本节补构建文件深度，无一遗漏✅。
- 问题全记录：FIND-01（计数 stale）／FIND-02（全角标点，门禁级）／FIND-03（重复 doc）／
  FIND-04（cache-rebuild marker 孤注释，本轮新增）＋提问 3＋建议 4（含本轮：无新增
  建议，FIND-04 即输出）。
- 回答用户原问：**是，深度 review 完毕，问题全部落档 §7.9＋本节。**
  唯一未覆盖的是 z_lower.zig 本体（另轨进行中，不在本题范围内）。

## 7.11 坏味道专项（用户令 2026-09-11：命名／逻辑／zig 惯用法）

方法：2035 行新增（36 文件，已剔 z_lower）全量模式扫描＋逐项核实＋实证
（fmt 双口径对照＋fork 编译器解析实验）。while 手写循环 **0** 处／for **11** 处
（惯用法✅）；1～2 字母新声明 **0**；新增 `pub` 全部正当（新 API／payload 结构／
读侧放宽）；新增 unreachable **10** 处全是响亮防御臂✅；新增 TODO/FIXME **0**。

### FIND-05（错误处理）：`catch {}` 吞 OOM ×4（Sema.zig zRecordUserRetTy）

```zig
sema.pt.zcu.z_fn_user_ret_types.put(sema.gpa, func_index, ...) catch {};
```
HashMap.put 唯一失败是 OOM；吞掉后边表静默缺项，下游 zCalleeUserRetTy 报
"user return type not resolved yet"——**误导性错误掩盖真因**。上游惯例全线 try
（本函数签名 `CompileError!void` 已含 OutOfMemory，改 try 零成本）。修：4 处
`catch {}`→`try`。注：同模式 z_lower 另有 14 处（出本次范围，另轨跟）。

### FIND-06（重复代码，建议级）：writeZLabel 三胞胎（Air/print.zig）

writeZLabel／writeZLabelAddr／writeZBr 体同构（读 ty_pl payload 打 id），且
ZLabelAddr／ZBr 本就是 ZLabel 别名——三合一 `writeZLabelId`。小，不拦路。

### FIND-07（fmt 卫生）：Sema.zig 双空行（约 L6903，ZTaskInfo 前）

fork fmt 实测唯一报错。修：删一行（`zig fmt` 一键）。

### 工具链口径（铁律，用户令 2026-09-11：永远用项目内 zig，禁用系统 zig）

- 本轮实证：系统 zig（/usr/local/bin/zig）与 fork 语义已分叉（z_call 等关键字），
  它的一切输出（fmt／build／报错行号语义）均不可信——fmt 误报只是第一例。
- 此后一切 zig 调用（fmt／build／test／probe）一律用项目内 binary
  （项目根 ./zig → work/zig-src/build/stage3/bin/zig），系统 zig 视为不存在。
- 本节原 fmt 结论并入此条：fork fmt 实测仅 Sema.zig 一处真问题（FIND-07）；
  任何人跑系统 fmt diff 出引号归一化，一律忽略。
### 观察项（不入 FIND）

1. `sa_` 前缀家族（zirZSpawn 内 8 个，spawn_alloc 作用域仿命名空间）：块内自洽，
   接受；更干净是去前缀（块作用域已隔离）。
2. `pre_n`（zirZCall/zirZSpawn，含义不明——实为含隐藏参的全量声明数，建议
   `declared_param_count`）；`tip_task`／`go_nav` 行话级（可读，需术语表）。
3. getZTaskInfo 逐 marker 全链 lookup（doImport×2＋ensureFileAnalyzed×2＋6
   namespace＋Task 实例化，仅 ActorRet 缓存）。按“先量后定”：先 profile 再 memo，
   不预判。
4. 零新增 assert：2000+ 行无一个 `std.debug.assert`，新假设全靠注释。上游 assert
   密度高，建议关键假设（截区间连续性等）补断言——比注释更硬。
5. ❓#2 升级为“已验证安全、缺注释”：截区间 `items.len = call_start` 只动 block
   指令表（backing store 未动，索引仍有效）＋args_body ZIR 单遍分析（inst_map
   无复查）→ 孤儿引用有效且无人复用，安全成立。但全靠三段隐式不变量，
   建议注释写明（port 防御）。
6. 超长行（155 字符 unreachable 臂）：与文件既有大 switch 单行臂风格一致，
   fork fmt 通过，无事。
