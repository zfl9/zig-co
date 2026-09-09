# plant 巨兽裂解进展（2026-09-09，z-pass @ 407a6aba）

## 目标与背景

review §13.14 结构债 P0：`lowerCompPlant` 3853 行巨兽 + 中间层长参数表。
长参数已由 PlantCtx（Loop 35→2 / Switch 23→2）与 BaseRefs 单点派生解决（df62c97a /
d6dca7f5）。本专项解决函数体本身，按「谷线 L6247 Rewrite point」分两步切。

## 已完成

### Step 1（1addff74）：PlantSurvey 会话对象

- 28 个形状解码产物（sites/pre_code/segments/spill 系列/arm_sites/loop+switch 站点/
  straight 集合/分区产物/头部解码）收进**拥有型** `PlantSurvey`，单点 `deinit`。
- ZSite/ZArmSite/ZSpillUse/ZSpillMark 文件级化。
- 动机：X 段 16+ 个散布在 1800 行里的门（return false）都可能中途拒绝，原每表一个
  defer 的清理模式无法跨函数边界；会话对象让「任意深度拒绝都自动清理」成立。
- 验证：矩阵 103/17/0/0。

### Step 2（407a6aba）：plantSurveyShape 切割

- plant：3866 → 2099 行（只剩 rewrite+装配）；plantSurveyShape：1798 行纯读 survey/门段。
- 关键设计：`PlantSurveyOutcome = union(enum) { rejected, fast_done: bool, proceed }`。
- **教训（踩坑实录）**：第一版 naive 拆分（bool 返回）让 comp-whiletrue-min crash
  （union field 误读 panic）。根因：X 段有一个**非尾部终局出口**——loop-body fast path
  的 `return try lowerCompLoopBodyFast(...)`，原语义是 plant 整体返回（不再落装配）；
  拆分后变成「survey 成功」→ plant 继续跑 Y 装配 → 二次装配。三个出口语义不同：
  rejected（上报 false）/ fast_done（透传快道 bool，函数已整降）/ proceed（落装配）。
  **教训：函数切割前先枚举全部非尾部 return 的语义出口，bool 不够就用三态 union。**
- 验证：矩阵恢复 103/17/0/0（comp-whiletrue-min 单测先行确认，再全矩阵）。

## Y 段下一步分析（Step 3 开工单）

(开工单已由 `2026-09-09-plant-y-split-design.md` 接管，下述为执行前分析存档。)

plant 剩 2099 行 / 62 个局部，子段边界（当前行号）：

| 区间 | 内容 | 规模 |
|---|---|---|
| 6320-6484 | rewrite + 帧构造 + slot 分配 | ~165 |
| 6485-6698 | arm pc/result 派生 + 派发表/分区表 | ~215 |
| 6699-7241 | pre 段 + arm/join/sink 主干部发射 | ~540 |
| 7242-7312 | flat 主 trunk + early-exit | ~70 |
| 7313-7411 | loop 装配（lowerCompLoop 内已拆，此处是其骨架衔接） | ~100 |
| 7412-7804 | S/R 段展开（emitSegFlow 游标） | ~390 |
| 7805-8108 | S_END + 双尾 + arm R 装配 | ~300 |
| 8109-8386 | else_k + spill fetch + 统一双尾 | ~280 |

注意：Y 段是**线性装配流水**（lw/z_main/游标全程共享），与 X 段「决策+收集」性质不同；
拆函数前需先统计段间共享（62 局部中跨段者），预计装配游标（z_main/lw/dispatch_ids/
z_cont_id 等）需进会话或 PlantCtx 才能拆。plant(Y) 内的 return false 是 plant 级原样
保留（无出口语义陷阱）。lowerLeaf 1334 行尚未开始（裂解依赖 leaf 侧同类会话对象）。

## Step A 落地（Y-split，103/17/0/0 双绿）

- PlantCtx 25→33 字段：+survey（*PlantSurvey，可变——委托取可变站点指针且
  setup-spill 经 survey 写 args；const 化是 audit #10 未来项）+frame_aref/z_ns/
  z_exit_id/z_done_id（PREP 产物，P_d/P_f/P_g 用）+z_cont_id: *u32（游标指针，
  plant 持有）+z_yret（P_d 产物，双尾用）+prefix（指针，plant 持有+defer，
  dispatch_ids 先例）。借用-only 契约写入 struct 注释。
- `plant_ctx` 局部改名 `ctx`（3 处）+字面量补 8 初始化+P_e 委托区改 ctx 字段
  （survey/z_main/sema 经 ctx；两委托调用取 &ctx）。
- 穿越集脚本实测：z_join/rsel/sink 与 carriers 为 P_d 内聚（last use < 委托区），
  留段内；is_flat_line 为 survey 纯函数（段函数可重算，不进 ctx）。
- 前移安全证明：P_d（6745-7312）零 survey 变异（全 append 落 z_main/局部 buf；
  frame_ty_of.put 为共享编译态与 ctx 快照无关；z_cont_id 仅经 & 游标推进），故
  25 字段字面量求值在 6745 与 7323 等价（本次字面量位置未动，B-D 剪切时再定）。
- 验证：ast-check→build→单测 3 探针→Debug 全矩阵→ReleaseFast 全矩阵，103/17/0/0 双绿全同。

## Step B 落地（plantPrepare 剪切，103/17/0/0 双绿）

- 新函数 `plantPrepare`（485 行，`lowerCompPlant` 之前）：P_a+P_b+P_c 共 424 行
  逐字搬运（仅删 5 行 storage 声明：lw/z_main+defer/dispatch_ids+defer；cut 区内
  零 `&` 获取，指针形参自动解引用故零改名）。宽签名 9 参（backbone 临时形态，
  doc 注释说明；storage 驻 plant 帧经指针传入，产物经尾部 ctx 全字面量填充
  逃逸——编译器校验 39 字段完备，survey 变异经指针）。
- 出口：5 个 `return false` 保留（3 预追加可回滚+2 G-late），单尾 `return true`
  直通 front；`SemaError!bool` 无快道陷阱（Step 2 式出口枚举已做）。
- plant 头：storage 上移（lw/z_main+defer/dispatch_ids+defer/z_cont_id=0 哑初值）
  +`var ctx: PlantCtx = undefined`+调用；7338 字面量删除（委托读 prepare 填充值，
  等价性由 P_d 零 survey 变异证明覆盖）；`const ip` 上移 head（prepare 头重派生，
  同地址零行为）。
- 下游 173 处改 `ctx.*`/`ctx.refs.*`（31 名全部单声明验证，无遮蔽；注释/字符串
  屏蔽+`&`/`.`守卫+`|捕获|`断言；编译器校验完备性）。
- **纠正 Step A 误判**：z_join/rsel/sink 非 P_d 自产自销（声明在 P_c，消费在
  P_d），已进 ctx（+3 字段）并改 6 处；prepare 内 5 个死 unpack 删除（使用端已走
  ctx.refs）。另修：残留 `var z_cont_id` 重声明行；`result_ptr_ref`→字段实为
  `result_ptr`（7 处）。
- 分阶段填充契约：`.z_yret`/`.prefix` 在 prepare 字面量中显式 `undefined`（注释
  说明），由 Step C front 在读前赋值；委托永不读（构造性证明：委托切分时 ctx
  无此二字段）；z_cont_id 哑 0 永不可观察（prepare 成功路径必赋实值）。
- 验证：ast-check→build（3m47s）→单测 3 探针→Debug 全矩阵→ReleaseFast 全矩阵，
  103/17/0/0 双绿全同（reject 集 diff 全同）。

## Step C 落地（plantFrontAssemble 剪切，103/17/0/0 双绿）

- 新函数 `plantFrontAssemble`（596 行，prepare 之后/plant 之前，管线顺序）：
  578 行逐字搬运＋头（ambient zcu/gpa/ip＋unwrap lw/z_main/z_cont_id 为指针同名）
  ＋5 处 `&` 调整＋尾 `return null`。签名 5 参（pt/func_index/sema/survey/ctx，
  存储全经 ctx，无 backbone 式宽参）。
- 出口 `?bool` 三态：null＝继续委托；true＝无 join/sink 形双尾直完（plant 完工）；
  false＝early-exit 门拒绝。E1 的 `return true` 无需转译（自动提升 ?bool）；
  plant 侧 `if (try front(...)) |verdict| return verdict;`。
- prefix 存储（decl＋defer）上移 head；`ctx.prefix = &prefix` 置 prepare 调用之后
  （prepare 字面量覆盖 undefined 占位后 fixing，顺序不可换）；`var prefix` 在 front
  体内零使用故 front 无需 unwrap。
- 真穿越仅 3（brace-depth 归属精确判定，其余候选皆 P_g 自有遮蔽）：z_yret→ctx
  （外层 decl，E1 内层无下游）2 处；prefix→ctx 3 处（全值式，指针自动解引用）；
  is_flat_line→ctx 1 处（@7445 快道门）。快照语义强制进 ctx：@7407 一次求值、
  @7445 读 const，委托区间若重算则语义漂移，故单定义＋快照（prepare 占位
  undefined，front 赋值；委托构造性不读）。
- 596 行超 500 验收：front 为最大段，接受并记档（后续按 review 意见再分子段）。
- 阶段标记铁律合规清洗：本轮新增 15 处注释全部改现在时描述（删 Step B/C、
  P_a..P_g、E1/E-gate、Y-split、cut verbatim、dual-green 验证声明等管理元数据；
  引用统一用真实函数名 plantPrepare/plantFrontAssemble；station→site 类型名）。
  历史遗留注释不动（作者侧逐批清，避免冲突）；commit 信息属 git log Proper 家，保留步骤记录。
- 验证：ast-check（brace 归属精确，一次过零未声明/零死局部）→build→单测 3→
  Debug 全矩阵→ReleaseFast 全矩阵，103/17/0/0 双绿全同（reject 集 diff 全同）。

## plant 命名复评估（2026-09-09 晚，用户问：换专业常用词？关联 §13.18）

- 现状锚点：§13.18 verdict＝留但降权（概念真 in-situ lowering；名词化学派无先例；
  新代码用 assemble/emit/lower，`plant-*` 诊断保留）。rename 波及实测约 60 处
  （PlantCtx/Survey 20＋plant* 五函数 35＋lowerCompPlant 5；诊断串 17 外部 ID 不动）。
- 承认成本：日常词碰撞（工厂/植物误读）、零文献、glossary 税真实存在。
- 候选过秤（标准：领域常用＋准确＋与 lower*/emit* 正交＋可类型化）：assemble 窄／
  dispatch 偏＋OO 误读／multi 错（flat-line 也走 plant）／state-machine 灾难（撞
  MachineInstr）／coroutine 错族（运行时词是 task；LLVM coro 特指 intrinsics）／
  splice 系换病／legalize 撞车（已有 Air/Legalize）／elaborate-desugar 层错
  （本 pass AIR→AIR 同层）／shape 偏科（类型名极佳 `ShapeSurvey`，阶段函数套不上＋
  array-shape 误读）／expand 最不坏动词（GCC expand_expr 先例，但丢特异性）／
  删词归宗 `CompCtx` 最不坏整体（借 lowerComp* 命名空间，但 comp 缩写更 vague＋
  grep 区分度倒退）。无候选全面占优。
- 结论：维持 verdict 走完 Y-split（缓解措施生效中：A-C 新代码动词全标准词，plant
  仅剩 3 族函数名＋2 类型名＋必留诊断；split 后 blast radius 更小）。Step D 只增
  2 族名，做完后若仍要换则一次 pass 全覆盖。用户接受（A），Step D 后重估。
  （本节可由作者侧 port 为 review §13.21。）

## Step D 落地（plantFlatSegments＋plantElseTail 剪切，103/17/0/0 双绿，Y-split 收官）

- 两 cut 一次验证（build 便宜 3min，矩阵贵；每 cut 独立 ast＋build＋单测，矩阵共用）：
  flat 体 573 行→`plantFlatSegments`（591 行）；else 体 456 行→`plantElseTail`
  （470 行）。皆 5 参瘦签名（与 front 统一）；单尾 `return true` 零转译（E4/E5
  即函数尾，设计 bool 成立）；`&` 调整 flat 7 处（lw×3/z_main×2/z_cont_id×2）＋
  else 1 处（lw）；unwrap 按实使用（flat 含 z_cont_id——其 `&` 两处被 attribution
  守卫隐去，人工复核补回；else 无 z_cont_id 不 unwrap，未用即错）；dispatch_ids
  两体零用（表在 front 已消费完），prefix/z_yret/is_flat_line 全 ctx 形零改名。
- 穿越：flat→else 零外流（brace 归属空集，无需新字段）；head→体仅 ambient＋存储
  ＋ctx（预分析弱屏蔽漏计 `&z_main/z_cont_id` 各 1，motion 强断言拦截，教训：预分析
  与 motion 必须同屏蔽函数）。
- motion 事故两起皆 fail-fast 捕获：else 切尾多跳 16 字节啃掉 `fn lowerCompos`
  （edit 修）；新函数签名漏 `Zcu.` 前缀＋plant 头 `ip` 变死局部（ast-check 报）。
- 终态：lowerCompPlant 71 行编排（survey→prepare→front→委托→flat/tail 二选一），
  超设计 200 行预期；四段 483/593/591/470（front/flat 超 500 验收，接受记档，
  后续按 review 再分子段）；阶段标记铁律：新 SIG 注释现在时＋真实函数名，零残留。
- 验证：ast→build→单测 4→Debug 全矩阵→ReleaseFast 全矩阵，103/17/0/0 双绿全同。
- Y-split 关账：A（会话载体）→B（prepare）→C（front＋?bool）→D（flat＋else），
  lowerCompPlant 2099→71 行；PlantCtx 40 字段（25＋8 survey/产物/游标＋6 carriers/
  join 系＋1 is_flat_line 快照）；债务移交：front/flat 超长＋
  emitSegFlow 12 参（设计 §5 顺带项，未动）。

## P1-7 落地（emitSegFlow 收 ctx，103/17/0/0 双绿）

- 11 参→4 参（pt/sema/ctx/list）：三处调用前 9 实参全同，仅 list 变化
  （pre_code/segments[fpk]/segments[last_seg]）；8 参经头 unwrap 同名恢复，体逐字
  不动；`survey` 在体零使用故不进签名；func_index/ip/zcu 体零用不引入。
- 签名取 `*PlantCtx` 可变（与 6 个同族 pt/ctx 函数统一，不另立 const 特例；借用
  契约在 prose，窄保护 theater 化不值得破统一）。
- 连带删 front/flat 头 `z_cont_id` unwrap（调用改单行后失唯一用途，编译器证零他用）。
- plantEmitResumeHead（17 参，leaf 域）不动：Y-split 设计 §5 已定本轮不动 leaf，
  移交 leaf 裂解轮。
- 验证：ast（一次修 unused 即过）→build→单测 4→Debug 全矩阵→ReleaseFast 全矩阵。

## P0-2 第一波落地（发射 helper ×4，103/17/0/0 双绿，-306 行）

- LowerWriter 新方法（跟 append* 族，不另立 emit* 姓——§13.19 三姓已够，不加第四姓；
  audit 的 emit 名是暂用名，意图（杀样板）全兑现）：appendFieldPtr（sema 经 lw.sema
  内取，少一参且永同对象——全文件 `LowerWriter{ .sema = sema }` 零例外已证）／
  appendStore／appendBitcast／appendLoad（纯字面组装）。死 helper appendTyPl（零调用）
  删除，被新家族替换。
- 247 站点转换（sfp100/bitcast55/store54/load38）：平衡扫描＋offset 精确切片＋
  注释/串掩码；实参逐字直通（求值序：字面量 ty→payload 与 helper 形参 ty→base→field
  同序，`try` 效应全同）；超 110 行转单参单行；尾注原样缀回；交集标点间隙原文断言
  无注释（1 处 7113 命中转手工保注转换）。
- 方法化红利：调用点 `&lw`/值二形统一由方法语法消化（leaf 域 `&lw` 传值点零
  处理）；附带 `plantEmitResumeHead` 17→16 参、`plantEmitMergeLoad` 7→6 参（sema 唯一
  用途被吸收，5 裸参调用点同步删实参，§13.14 验收顺方向）。
- 事故两起：脚本漏 receiver（prefix 止于 `try `）→247 补 `lw.`（手工 7113 已带，断言
  246 计数自证）；预分析弱屏蔽漏计 `&`（motion 强断言拦，与 Step D 同教训：两处屏蔽
  函数必须同一实现）。
- 验证：ast（unused 驱出两死 unwrap＋两死形参）→build→单测 4→Debug 全矩阵→
  ReleaseFast 全矩阵，103/17/0/0 双绿（reject 集 diff 全同）。627+/933-。
- 下波候选：.ret×15／.cmp_eq×11／.trunc×10／.sub×10（同 `.un_op`/`.bin_op` 形，已探明可套同脚本）。

## P0-2 第二波落地（发射 helper ×10，103/17/0/0 双绿）

- 新方法（沿第一波命名包装一致，不开 tag-泛型双机制）：appendRet（.un_op 单值）／
  appendBr（.br 双键，block 取 Index 合 AIR 定义）／binop 四件（CmpEq/Sub/Add／
  SetUnionTag）／tyop 四件（Trunc/WrapOptional/Intcast/OptionalPayload）。超宽三签名
  预折行。77 站点（15+9+11+10+3+7+10+6+3+3）零跳过转换。
- 脚本三修（conv.py 复用）：unop 解析 `}` 被括号分支影蔽致死循环→终结检查前置；
  `.br` tag/key 同名→payload 键加锚 `.br = .{`；order 检查从 `tag=='store'` 扩 binop 族；
  prefix 泛化字段赋值（`ctx.z_yret = try` 式）。另修第一波遗留：多行分支漏 `lw.`
  receiver（2 处 appendWrapOptional，排查确认仅此两处）。
- 验证：ast→build→单测 3→Debug 全矩阵→ReleaseFast 全矩阵，103/17/0/0 双绿全同。
  153+/204-。剩余发射点：call/cond_br（.pl_op 复杂形）／block/ptr_add（.ty_pl 异形）／
  零散 tag，第三波或随用随收。

## 审计 #17 关闭（unreachable 裸断言补 why，纯注释零行为）

- 16 裸点逐点取证后配注：divCeil×2（除数 10 非零，并入既有 Same-formula 行）；6120
  else（四源全空即 5408 门的 reject 条件，链与门精确对应）；6933 result_arg（hidden
  triple 惯例＋prepare 门，前置注因此行已 112 宽）；psi/fmr_si×3（门已登记，套 7037
  双行体）；fetch_outcome×4（walker 覆盖全部被测形）；fap/fap2（prologue 非 void 站
  必备／命中 marker 即已登记 alloc）。6896 误报（上行 gate 注已覆盖）。
- 教训：E1 一次 edit 误吞 Flatten 注＋var/defer 四行，diff 自查捕获并恢复；已机械证明
  纯注释（12 改＋5 增，删行皆加行前缀或注释→注释扩展）。ast 过，宽过，无矩阵（非行为）。

## 审计 #11 关闭（FieldId 裸索引清零，7+/7- 零行为双绿）

- 全文件 field 实参普查（100 站）：命名常量（frame_pc×26/state/canceling/carrier 三件）／
  变量（field/child_slot/spillSlot/**@intCast(1+j)** 子槽系）／裸数字仅 `0`×7——七处同构
  （子帧 pc 清零 `u32_ptr, *_k, 0`＋存 zero），正为既有 `z_frame_field_pc = 0` 本义，
  遂 7 处单 token 替换。fieldPayloadOf 无裸数；`_index_0/1/2` 系 tag 名非载荷，不在 scope。
- 教训：edit 子串匹配含缩进（8 空格是 12 空格子串）→双胞胎一律三行锚定。
- 验证：ast→build→Debug→ReleaseFast，103/17/0/0 双绿全同（`…212257`／`…212412`）。

## 审计 #15 关闭（isomorphic 分诊：7 改 68 留，纯注释）

- 按 §13.11 原案（真结构对应保留，仅“同样地”代词改 likewise/same as）逐点分诊 75 处：
  68 处保留（with-leaf/Top/body/sites/edge-classifier/computed-goto/zirUnreachable 等真对应，
  940 else-arm 同构计数亦留）；7 处改（checked×2→likewise；moved/registered→the same
  way as；1861 尾 likewise；1987→the same as；8036 删冗余 isomorphic）。术语表无此词，
  故非术语冲突，纯风格收敛。ast＋宽度过，无矩阵（非行为）。

## 审计 #12/#6/#18 关闭（导航横幅＋政策文档，纯注释/docs，ast 过）

- #12：18 段横幅（`// ==== Part N: 名 ====`）＋首部 19 行 TOC（无行号防腐）；纯增行，
  零挪码，blame 全保。段界按函数地图划（reader/路由/zTodo+gate/材料+loop 识别／
  switch／resume 发射／lowerLeaf／comp 小件／early-exit／PlantCtx／comp 三件／survey／
  装配四件＋Plant/Compositor／RefWalker／zAssert／drive+marker／LowerWriter）。
- #6＋#18：`docs/zpass-policy.md`（拒因五通道表：false 192／.rejected 146／zTodo 37／
  zAssert 16／unreachable ~30＋决策梯；返回六约定，紧凑）；zTodo 叶侧独占已实证
  （comp 侧零使用，与其 doc 断言一致）。
- 用户指示：纯注释/docs 只跑 ast（免 build/run，已执行：WIDTH-OK＋AST-OK）。

## 审计 #14 关闭（log 58→18，双绿）

- 去留：留 18（生命周期 11：census＋rollback×2＋lowered×7＋drive 无→resume-fail×2；
  机制 2：zTodo 双则；不变式 3：dangling×2＋residual marker；cfg 汇总 1）。超 ~10 预算
  的解释：7 则 stage-lifecycle 为必备完成信号，resume-fail 为失败信号（皆 per-func
  低频）；删 40 皆 per-item dump 与过程 chatter。
- 级联 7 处（编译器仲裁）：空 yields 循环、arm 取证循环（含悬空注释）、tmp3/bx/
  members/cpay/cdatas/bb 声明链、expandDrive 丢 func_index 形参（3→2 参，单调用点
  同步）。删文皆纯读＋日志发射，零行为；try 扫描＋孤儿预判＋逐批内容锚定（行号漂移
  教训）。2+/138-，双绿（`…214322`／`…214437`）。

## 纪律备忘

- 单测先行：`./work/run-probe.sh <kw>` 过滤单跑（勿手拼 zig 命令行）。
- 全矩阵 ~25 min；Step 2 的 bug 是「改动极小但行为变」——矩阵不可省。
- 脚本手术三查：真删除行清单审 / 非纯改名对审 / 注释字符串误伤还原；
  段内替换必须限定函数边界（5695 修复曾误伤 lowerLeaf 同形行）。
