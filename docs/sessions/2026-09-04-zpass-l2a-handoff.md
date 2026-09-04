# L2a 交接文档（2026-09-04 夜）

> 给接手的 pi：从 `z-pass` 分支 `a15d70f2` 继续。先读 §1–§2 建立状态，
> 要动手先读 §8（复现），卡住时查 §6（debug 全记录），改代码前重读 §9（规矩）。

## 0. 一句话状态

- **基线可信**：`z-pass` @ `a15d70f2`（已推送），16/16 探针 ✅。
- **未提交工作**：5 文件 `+362/-2`（L2a pass 侧＝spawn 展开，功能已通，卡在最后一个 assertion）。
- **工作区另有 2 个非本轮 M**（`docs/conventions.md`、`docs/sessions/2026-09-04-z-semantics-spec.md`），**别提交、别动**。

## 1. 基线（已提交，可信）

```
5a5f7160 增量3：z_task原位映射bitcast(task_arg)（真*Task类型，marker清零）
6a848ff9 L1b：跨yield标量spill（frame槽+store就地+chunk头load+chunk_of漏检修正）
a15d70f2 L2a-Sema侧：spawn_alloc发射+marker trailing inner ref+ZSpawn.alloc（行为中性）
```

- L1a（直线性 leaf 改写）＋增量 2（frame params＋RefWalker）＋增量 3（z_task 映射）＋L1b（跨 yield 标量 spill）全落地，leaf 全管线零报错。
- 三处上游适配（皆 Sema 零行为影响，以“体含 z_blockaddr”为统一约定）：LLVM（2 原语＋原型收窄＋预扫描＋边记账）、Verify（z_depth ret 放宽）、Liveness（z-region clone 传 needs）。
- `a15d70f2` 内容（Commit 1，行为中性，已验证 16/16）：
  1. `lib/std/ztask.zig`：`spawn_alloc(a, n) ?[]u8` helper（`catch null`；注意必须 `@import("mem.zig").Allocator`，`mem/Allocator.zig` 的符号不是 pub——已踩过，见 §6.1）。
  2. `Sema.zirZSpawn`：发射 `spawn_alloc(alloc, 0)` 调用（`?[]u8`，size 占位 0，pass 回填；**必须在内层首调之前发射**，pass 展开体插在 alloc 之后、首调之前；用 `analyzeCall` plain 路径，仿 `getZTaskInfo` 的 Task 具现写法；lookup 代码是 дублированный minimal（主 lookup 在后面，顺序不能倒）。
  3. `Sema.zirZCall` ＋ spawn 路径的 z_call marker：trailing 追加 inner `.call` ref（`ensureUnusedCapacity(Call+1)` ＋ `addExtraAssumeCapacity` ＋ `appendAssumeCapacity(@as(u32, @intFromEnum(idx)))`；inner 取自 `analyzeCall` 返回值 `toIndexAllowNone()`，原先 `_ =` 丢弃。注意：zirZCall 原有注释“payload = callee + args_len”是**过期注释**（从未实现），已被改写。
  4. `Air.ZSpawn` 加 `alloc: Inst.Ref` 字段；`print.zig writeZSpawn` 同步打印三槽。
  5. `RefWalker`（z_lower.zig 内）：`z_call` 臂（trailing 唯一 inner ref；args_len 仅记数）＋`z_spawn` 臂（allocator/call/alloc 三槽）。
  6. `Liveness.zig` 两处：categorize（alloc→操作数位 2）＋analyze（`{allocator, call, alloc}`）。
  7. `Verify.zig`：z_spawn 臂同步三操作数（**漏了它会 panic**：`verifyOperand: assert(!dies)`——分析侧记了 alloc 的 death，验证侧读 `.none`（const）却 dies=true，已踩过，见 §6.2）。
  8. `types_resolved.zig`：z_spawn 加 alloc 检查。
- 设计结论（ irreversibly decided，不要重议）：marker trailing 只存 inner ref（callee＋实参全在 inner 上，marker 不重复拥有）；`?[]u8` helper 免 Sema try（pass 包裹 is_null 判定）；残留 marker 响亮 TODO（mustLower(z_*)=true 保持不动，展开侧原位消除）。

## 2. 未提交工作（Commit 2：pass 侧展开，5 文件 +362/-2）

`git status`：`Air/Liveness.zig`（leak 打印 instrument）、`Sema.zig`（`resolveValue` 加 pub 1 词）、`Zcu.zig`（`frame_ty_of`＋`z_expand_active` 两 map＋deinit）、`Zcu/PerThread.zig`（`analyzeFnBodyInner` 加 pub＋codegen 函数名打印 instrument）、`z_lower.zig`（主体＋hook 内 AIR dump instrument）。

### 2.1 z_lower.zig 主体（`expandSpawn`＋`expandSpawnOne`，约 300 行）

- 门限（`lowerFnBody`）：`if (!is_z_fn and rec.n_z_spawn > 0) try expandSpawn(...)`。z_fn 内的 spawn 留 L2d；resume/cancel 留 L2c；compositor（z_call）留 L2b。
- `expandSpawn`：逐个找顶层 `.z_spawn` → `expandSpawnOne`；skip 的进 `skipped` 集防无限循环（展开不产生新 z_spawn，必终止）。
- `expandSpawnOne` 两阶段（**铁律**：decode 期只读零 append——append 可致数组重分配使切片失效；合成期读一律重取、写一律按索引）：
  - decode：marker（Eu=`!*@Task()`→E/R/Task；ZSpawn 三槽）→ zcall（R＋trailing inner）→ inner `.call`（callee＋用户实参；**Call extra 不含 callee**，布局为 `[用户实参.., 隐藏×3]`，callee 在 `pl_op.operand`——切偏一位的 bug 已修，见 §6.4）→ callee `resolveValue` → `frame_ty_of` 双 key 查（func→owner_nav，mirror `z_fn_user_ret_types`）→ miss 则**同步嵌套分析**（见 §2.2）→ Task（`resolveFields`＋`typeToStruct`＋`unionTagType`）→ 实参类型（`tmp_air.typeOf`，合成前一次取全）→ alloc 形状（`.call` 且恰 2 实参）→ 定位（alloc < inner < zcall < marker 全须顶层命中）。
  - 合成 EXP-A（alloc 后插入）：is_null → OOM 分支（outer Block＋cond_br，体 extra 独占，见 §2.3）→ optional_payload → slice_elem_ptr → bitcast *Task → canceling=false（`.bool_false`）→ state=.running（`set_union_tag`，bin_op{ptr,tag}，Sema 20011 同形）→ meta 跳过（分配器内存未初始化即默认）→ *u8＋ptr_add（total）→ *anyopaque → *FrameTy → pc=0 → params 逐槽 store → result 槽（void R 传 `.null_value`；非 void 取 state.done payload `struct_field_ptr_index_3`，L2b 就绪）→ 回填 alloc size（extra 按索引写）＋inner 隐藏三槽（task/frame_any/res）。
  - 合成 EXP-B（inner 后插入）：cmp_eq(ar, ActorRet.yielded) → cond_br（then: state=.yielded；else: state=.done；双 rejoin 无 br——绿了，别动）。
  - 收尾：splice＋setMainBody；marker 原位消除（zcall→`dbg_empty_stmt`/`no_op`；zspawn→`wrap_errunion_payload{Eu, task}`，ty_pl→ty_op 等 footprint 改写，z_task 改写先例）。
- `LowerWriter.appendCondBr`：CondBr payload＋trailing 双体（Sema 18705 同形；`branch_hints = .{}`）。
- `lowerLeaf` 成功尾：`frame_ty_of` 双 key 登记（func＋owner_nav，mirror user_ret 表）。

### 2.2 同步嵌套分析（定序根因的修法，必读）

- 根因：Sema 队列异步，**caller hook 时 callee 必未 lowering**（实测 `frame_ty_of.count()==0`，见 §6.5）。任何依赖 caller-after-callee 的设计必死。
- 修法：frame miss 时 `pt.analyzeFnBodyInner(fi)` 同步嵌套分析 callee（generic 实例化有嵌套先例），hook 内已跑完 lowering，回来重查表。`z_expand_active` 做 cycle-guard（递归 z_call 重入即跳过；返回 false，不抛错）。
- 已知代价：嵌套跑完整 Sema（返回的 Air 自行 `deinit`；队列稍后会重跑一次，hook 幂等——lowerLeaf 门限保证已改写体不再命中）。
- 配套可见性：`analyzeFnBodyInner` 加 pub（1 词）、`resolveValue` 加 pub（1 词）。

### 2.3 分支形状铁律（血换来的，合成新分支时重读）

1. **diverging-then 的 cond_br 必须 outer Block＋else-br**（Sema try/bounds-check 同形）：bare cond_br 在 diverging-then 下丢 fallthrough 侧 death（`%9` 复杀案，见 §6.7）。
2. **含 br 的体必须 extra 独占**：同一 index 进 main body 又进嵌套体会被走两遍，第二遍时 outer scope 已注销（`block_scopes.get(...).?` panic，见 §6.8）。
3. **plain rejoin 体可 flat**（EXP-B 现状，绿了别动；双访幂等：fetchPut 去重，immediate_death 重复置位无害）。
4. marker 消除用原位 tag 改写，不删 inst（mustLower=true 的残留即 TODO，符合 loudly-fail 原则）。

### 2.4 查询备忘（全已验证可用）

`errorUnionSet/errorUnionPayload/childType/optionalChild/unionTagType/typeToStruct/resolveFields(pt)/abiSizeSema(pt)(catch→false)/enumValueFieldIndex/intValue/pt.intern(.{.err=...})/singleMutPtrType/ptrType(.{ .child = ... })`。**禁用**：`loadStructType`（泛型实例不认，unreachable，见 §6.6）、`abiSize`（实例上断言炸，用 `abiSizeSema`，见 §6.6）、`getErrorValueFromSlice`（上游签名疑似坏掉，别用，直接 `pt.intern(.err)`）。

## 3. 展开正确的证据（接手后回归用）

`work/tmp/spawn1.zig`（1参 leaf，G=a，单 yield）在修完前曾打出**完全正确的 AIR**（以此为回归基准）：
`spawn_alloc` size=10 回填；`call leaf, [41, %30(task), %37(frame), null]`；is_null→OOM ret；optional_payload→task/frame 初始化→pc=0；cmp(ar)==yielded→state 分支；zcall→dbg_empty_stmt；zspawn→wrap_errunion_payload(task)。（该 dump 出自 `--verbose-air`，位置：`Begin Function AIR: spawn1.main`。）

## 4. 当前 blocker（唯一）：codegen-time Liveness 泄漏 `%25`

- 现象：`spawn0/spawn1/spawnskip` 均在 `runCodegenInner → Liveness.analyze → assert(live_set.count()==0)` 崩。**注意 Liveness 只在 codegen 跑**（`PerThread.zig:4491` 前后；Sema 期不跑——以前看到的 `invalid liveness` 也全是 codegen 路径报的）。
- 泄漏集打印（instrument 还在）：`z-tmp leak: %%25`。但 Sema-time 主 body 只有 24 条指令（%0–%23）——**%25 在 Sema AIR 里不存在**。
- 单线程（`-j1`）已定死 crasher 就是 `spawnskip.main` 本人（codegen-fn 打印 instrument 还在）。
- 关键对照：`spawnskip` 的 leaf 是指针跨 yield（**跳过 lowering，展开也跳过**，main 基本是 Sema 原形＋Commit 1 附加物）依然崩；而 `genspawn` 同构却绿。两者的差分即破案线索（§7 给出三条最可疑的线）。
- 时间线警告：Sema-AIR dump（hook 内 instrument 打的）显示 main 形状正常，无 %25。所以 %25 的引入点在 **hook 之后、codegen-Liveness 之前**，即 `Legalize`（codegen 前唯一变量）。但 Legalize 的 z_ 臂是透传（`Legalize.zig:293`），还没定罪——这是停工时正在查的点，**从这里继续**。

## 5. 工作区 instrument 清单（4 处，破案后全删）

1. `z_lower.zig:73`：hook 内 Sema-AIR dump（`dbg_air.write`）。
2. `Zcu/PerThread.zig:4490`：`z-tmp codegen {fqn}`（codegen 函数名）。
3. `Air/Liveness.zig:178`：leak 集打印（`z-tmp leak`）。
4. （已删：s1/s2/s2b/s2c/s2d/s3 分段打印——如果还要分段，照 §6.5 的位点重加。）

## 6. Debug 全记录（按时间线，别跳过——每个都是否决过一个假设）

### 6.1 `Allocator` 非 pub（已解决）
现象：5 个 TODO 探针全变 + 3 个 reject 探针全过（系统性变色）。根因：`@import("mem/Allocator.zig").Allocator`——符号本身不是 pub（`mem.zig` re-export 的才是）。修法：`@import("mem.zig").Allocator`。教训：探针大面积变色先看 stdlib 编译错误，不要先怀疑 pass。

### 6.2 Verify z_spawn 臂漏 alloc（已解决）
现象：`verifyOperand: assert(!dies)` panic。根因：Liveness 分析臂加了 alloc（记 death），Verify 臂还读旧三元组（`.none` 是 const 却 dies=true）。修法：Verify.zig z_spawn 臂同步三操作数。**铁律**：任何枚举 inst 操作数的 switch（Liveness×2、Verify、types_resolved、walker）必须同序同步改——加字段时逐个 grep。

### 6.3 `_ = inner` 编译错（已解决）
`pointless discard of local constant`——inner 已被 trailing 使用，删掉该行。

### 6.4 Call extra 不含 callee（已解决，险些静默错码）
现象：spawn0（0 参）`ic_args[1..0]` slice panic（`start index 1 is larger than end index 0`）。根因：Call extra 布局是 `[用户实参.., 隐藏×3]`，callee 在 `pl_op.operand` 里单放。修法：`user_args = ic_args[0..nargs-3]`。后怕：spawn1（1 参）切出空集，全程无 panic——param store 全漏，若不是 liveness assert 拦下就是静默错码。教训：off-by-one 切片必须配 0 参/1 参/多参三档用例。

### 6.5 定序问题 mapcount=0（已解决，见 §2.2）
排查链：z-tmp s1（marker 解码✓）→s2（zcall✓）→s2b（inner 是 call✓）→s2c（resolve✓）→s3（frame 命中✗）。`frame_ty_of.count()==0` 一锤定音：不是 key 不对，是表根本空的——caller hook 注定先跑。dual-key（mirror user_ret 表）属于顺手加固，不是根因修法。

### 6.6 泛型实例三连坑（已解决）
`loadStructType`（switch 不认实例，unreachable）→ 换 `zcu.typeToStruct`（orelse false）；`abiSize`（实例上断言炸，崩在 `sizeT` 行）→ 换 `abiSizeSema(pt) catch return false`；`getErrorValueFromSlice`（上游 arity 疑似坏）→ 弃用，直接 `pt.intern(.err)`。另：`indexToKey(fi).func` 在非 func key 上是 unreachable panic——callee 经 Sema `isZFn` 校验过，当前可信。

### 6.7 diverging-then 丢 death（已解决，见 §2.3-1）
现象：`%28: dead operand %9 reused and killed again`（%9=alloc，被 is_null(cond) 和 optional_payload(fallthrough) 各记一次 death）。根因：then-body 发散（ret）时 reconcile 丢了 fallthrough 侧的 live，cond 用点把 %9 又加了一次。修法：outer Block＋else-br（Sema try 同形）。注意 EXP-B 的纯 rejoin cond_br 是绿的，不要顺手“统一”它。

### 6.8 br 双访 scope panic（已解决，见 §2.3-2）
现象：`analyzeInstBr: block_scopes.get(...).?` null。根因：`oom_cond` 同时在 main body 和 outer body 里（flat 残留），主路先访 cond→else→br，此时 outer scope 还没注册（backward 后访）。修法：cond/then/else 体 extra 独占，main body 只留 outer/isnull/后续。推论：Sema 从不双重引用，凡双重引用必崩。

### 6.9 误报排除：Legalize 初查无辜（未定罪，继续点）
`cond_br/br/block/try` 在 Legalize 里全是纯递归（`Legalize.zig:524-556`），z_ 臂透传。但它是 Sema-AIR 与 codegen-AIR 之间**唯一的**变量，§4 的 %25 只能从它（或其调用的 scalarize/其它 feature 门）来。**注意**：`legalizeFeatures` 是按 target feature 门控的，`scalarize` 只动 vector——main 无 vector，理论应无 append。反证方向：如果 Legalize 真的没 append，那么 %25 来自更早的地方（双重分析污染？见 §7 线索 3）。

## 7. 接手的三条破案线（按推荐顺序）

1. **Legalize 差分**：在 `runCodegenInner` 里 legalize 前后各 dump 一次 main AIR（复用 hook 内的 `air.write` 写法），diff 找 %25 的来源。最直接，半小时见分晓。
2. **spawnskip vs genspawn 差分**：两者 main 同构、一崩一绿。把两个 Sema-AIR dump 并排 diff（hook 内 dump instrument 还在，对 genspawn 跑一次就有），差分即嫌疑。重点看 inner call 的 callee 形态（单态 leaf vs 泛型实例）和 try 体。
3. **嵌套分析污染**：spawnskip 崩而 genspawn 绿，也可能差在嵌套分析跑的 callee 不同（单态 leaf 全量 Sema＋deinit vs 泛型实例）。验证法：临时把嵌套调用注释掉（纯 miss→skip），崩消失则定罪嵌套（注意：这会回到“帧永远 miss”的死局，定罪不等于修法；修法方向是让嵌套跑在无共享副作用的上下文，或改走 §8 备选）。

## 8. 复现命令（`cd /root/zig-co` 先）

```bash
# 基线（任何改动前后必跑）
./work/build-fast.sh  # 约4.5min；看 BUILD_DONE
# 16探针（tests-probe/zpass/：5 TODO＋10 reject＋genrule anchor，见各文件头注释的期望）
# L2a 回归用例（work/tmp/，已存在）：spawn0（0参）、spawn1（1参，§3 基准）、spawnc（catch 形，当前优雅跳过）、spawnskip（指针 leaf，跳过）、spilluse/spilluse2（L1b）、taskuse/paramuse（增量2/3）
work/zig-src/build/stage3/bin/zig build-exe work/tmp/spawn1.zig -femit-bin=work/tmp/spawn1
work/zig-src/build/stage3/bin/zig build-exe work/tmp/spawn1.zig -femit-bin=work/tmp/spawn1 --verbose-air  # 看展开形状
work/zig-src/build/stage3/bin/zig build-exe work/tmp/spawnskip.zig -femit-bin=work/tmp/spawnskip -j1  # 单线程定序
```

## 9. 规矩（沿用，勿破）

1. 每次 build 前：`zig ast-check <改过的文件>` ＋ `git diff` 自查（用户明确要求，破过一次：`_ = inner` pointlessly discard 就是自查能抓的）。
2. `git diff` 自我 review 后才 build；不动 `docs/conventions.md` 和 `docs/sessions/2026-09-04-z-semantics-spec.md`（非本轮 M）。
3. 根因＋小步＋自动记账（docs 落字）；实证链：AIR dump > 推理；0 参/1 参/多参三档用例；16 探针是基线红线。
4. 所有 `work/tmp` 验证文件放 `work/tmp/`，禁 `/tmp`；`TMPDIR=work/tmp`。
5. Sema 零行为改动原则：本轮破例的三处（resolveValue/analyzeFnBodyInner 加 pub、ZSpawn 加字段＋trailing、spawn_alloc 发射）都是加法；动 Liveness/Verify/types_resolved 的臂必须同序同步（§6.2 铁律）。

## 10. 术语速查（新 pi 别被绕晕）

- z_fn→actor：恒 3 ABI（task, frame, result）；user params 不在签名，spawn/z_call 首入一次性 store 到 frame.params。
- frame = {pc:u32, params.., spills.., children..}；pc 是相对 base 的 label 偏移，首入恒 0（整数零，非哨兵，caller 可写）；dispatch-v3 = `base+pc` 纯 computed-goto（`z_blockaddr`/`z_indirectbr` 两个 AIR 原语）。
- `@yield` = 存 pc＋bare ret；resume = 重调＋dispatch；cancel 协作式双通道；result 指针 caller 提供。
- leaf（含 @yield，无 z_call）vs compositor（含 z_call，无 @yield）vs 混用（两边门限都拒→TODO，优雅）。
- L2 切片：L2a plain-fn spawn（本轮）→ L2c plain-fn resume/cancel（真执行证明）→ L2b compositor z_call（块头最大，§2.3 的 site-loop 设计已在头脑里，落字在 unsettled：site_head 重调＋carry 槽已证伪，k+2 头直载 result 才对——细则开工再议）→ L2d compositor 内 spawn。
