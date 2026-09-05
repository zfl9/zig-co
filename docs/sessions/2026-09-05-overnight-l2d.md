# 通宵 T2：compositor 纯转发展开（L2d-minimal 首绿）

> 2026-09-05 凌晨；分支 z-pass；基线 cb284a99a(T1 泛型 R 回退，26 探针 13 RUN=0)
> 结果：`4fb71975` L2d-compositor 首绿（arityok＋litresume RUN=0，27 探针 15 RUN=0 零回归）

## 设计定案（多轮 crash 演进）

1. **形态**：体形 = [3 隐藏 args, dbg 透传, z_call×K, 尾 ret]（z_fn R 恒 void、
   callee 恒 void R、无用户 params/普通代码/多段——留后增量）。
2. **frame**：tuple {pc:u32, task:*anyopaque, child_0..K-1}（leaf 系同机；task 槽中转，
   entry 存、块内载——.arg 不可被 indirectbr 目标块直引）。
3. **双 block 语义**（与 z_call 语义对齐）：drive_i（label i，子帧 pc=0＋参数入槽＋首调）
   恒只跑一次（首入）；resume_i（label i+1，重调）＝挂起恢复点。pc store 恒指向
   resume_i（drive_i 与 resume_i 同标同语义——恢复点就是 resume 块）。
4. **flat 段链**：drive_0 = [seg0, seg1, ..., segK-1, ret.done]；每个 resume_i 自带完整
   后链 [seg_i(setup=false), seg_{i+1}(setup=true)..., ret.done]（子帧槽/参数跨重入保留，
   重跑子调用须重置其子帧；后段 setup 恒跑）。

## 关键教训（Liveness/LLVM 双约束）

- **外层块必须 noreturn**：`fetchRemove(blocks).?` null panic ×3——非 noreturn block
  Verify 须在 blocks 表；cond 后接 br join 的块，br 目标未注册（cond 非 noreturn 提前
  出体）。修：drive0/resume 主块 ty=noreturn，ret.done 终结。
- **br 恒指直接外层**：上游 br 是 block-exit 语义，块间跳转不合法（F3 纪律延伸）。
  每段 cond 的 else 臂 = br 到本段自建 ob（[cond] 单指令体），cond then = store pc＋
  ret.yielded（noreturn）——原生 if 同形，cond_br 整体 noreturn，后续段直连。
- **anchor id 必须命中预建 label 表**：airZIndirectBr `z_label_bbs.get(id).?` null panic
  ——旧 2K+1 索引方案残留（nlabels），改 ids=0..nk 后 entry anchor 复用 label 0。
- 单归属：cond 双臂 def 只进臂体，ob 只住 [cond]，主 body 直连。

## 已达成路径（litresume 全链实证）
main spawn comp → comp drive leaf（无参）→ leaf yield → main resume(t, fd=41)
→ comp resume_i 重调 leaf → leaf 二次 yield → main cancel 同链 → leaf 三次 yield …
零跨函数 task 结构改动（Task 仍不存函数指针）。

## 留后（下一批）
- compositor 带用户参数/普通代码/多段（单段链已就绪，seg 前后需 pc 段索引）
- compositor 非 void R（result 槽链）
- @cancel 的 .canceled 终局翻译（root 边界）
- taskanno 加 spawn 驱动探针

## T3a：compositor 用户参数（2026-09-05 凌晨，续）

- comp frame 布局改 `{pc, p0..pN, task, c0..}`（task 槽 1+n_users 位，spawn 的
  params store field 1+ui 与 leaf 同约）；seg child_slot = 2+n_users+i。
- 顶层 param loads（主 body，frame field 1+pi）+ 全 flat uses 改写 .arg→load。
- **zcs.users_owned 二次替换**（解码早于 param 改写，拷到旧 .arg ref；seg 合成前
  按 arg_load_of 映射换 load ref）——首跑 ParamLost 根因。
- 探针 t3a-comp-param：comp(x)→z_call leaf(x)，leaf 写全局 g；yielded 时 g==42、
  done 后 g==43（resume 二次执行 leaf 尾段，参数跨 resume 存活）→ BUILD=0 RUN=0。
- 27+1 探针 16 RUN=0 零回归。

## T3b/T3c2：compositor 多段＋嵌套（2026-09-05 凌晨）

- T3b 顺序双 z_call：flat 段链天然正确（每段独立原生 if，done 直连下段），首跑 RUN=0。
- T3c2 嵌套 outer→inner→leaf：跨 comp 深度链（child 是 comp frame），三次 resume
  逐级下沉/上浮全链正确，首跑 RUN=0。
- T3c（含普通语句 g=5/6 的 comp）暴露真缺口：comp 段间普通代码（非纯转发）留后
  增量（段间代码需插入各 resume 后链，架构级；记录待办）。

## T4：compositor 段尾普通代码（2026-09-05 凌晨）

- 体形门放行「最后 z_call 之后、ret 前」直连代码进 tail_code（z_call 之间代码仍拒）。
- 尾代码按链复制（TailClone.appendAll）：原 inst 不进主 body，每条链独立 new index
  （同 index 进多 body = 单归属双杀）。链完整走完（终局）恰执行一次。
- T3c 复绿：outer z_call inner 尾代码 g=6、inner z_call leaf 尾代码 g=5，全链正确。
- 留后：z_call 之间代码（需段间语义/复制＋跨段依赖分析）。

## T5：comp task 槽 → 主 body task_alias（2026-09-05 上午）

- **问题**：comp frame 曾含 task:*anyopaque 槽（entry store ＋ 每 seg load）。
  task 是 actor ABI 每调用必传的真值（resume 也重传），帧槽纯 AIR 支配性
  workaround，零语义增益——浪费每帧一指针字段＋entry store＋seg load 访存。
- **修**：task_alias = bitcast(task_arg) 主 body 顶层（同型 bitcast 无 LLVM
  指令，纯支配性 def，leaf z_task 同构）；seg 直引 c.task_alias。frame 回
  {pc, p0..N, children}，child_slot = 1+n_users+i（删 task 槽后 -1）。
- **合法性背书**：主 body def → indirectbr 块内 use 是 Liveness z-region
  clone 机制支持的既有形状（leaf param_loads/result_ptr/yield_top 同例）。
- 零回归：29 用例 19 PASS＋10 REJECT。

## T6：children 逻辑 union 单槽（spec §3，2026-09-05 上午）

- **问题**：comp frame 曾平铺 child_0..K-1 各占独立字段（占 sum 内存）。
  spec §3 Frame(f) = {pc, params, locals, children}，children = 子帧 union
  （同一时刻至多一 child 活跃：顺序 z_call，挂起/执行唯一）——核心优势
  = 帧内联零动态分配，深度嵌套链 frame 不随链长爆。
- **实现（逻辑 union，无真 union 类型）**：frame children 单字段 = max child
  frame（abiSize 最大，tie 取 abiAlign 最大）；child_slot 恒 1+n_users；
  seg 内 ctp(*MaxChild) → bitcast *Frame(callee_i)（LLVM 双指针 bitcast
  零指令，airBitCast 直返 operand）→ setup 重置/params store/call 全走 bcp。
- **正确性**：顺序执行至多一 child 活跃；首入 setup 重写整槽（旧 child 已
  done）；resume setup=false 续用槽内自己上次状态；嵌套 comp 递归自然。
- 零回归：29 用例 19 PASS＋10 REJECT。

## #2：.canceled 终局翻译（spec §5.5，2026-09-05 上午）

- **语义定案（用户）**：@cancel = if(canceling) return; canceling=true; @resume(task,arg)
  薄封装；state 切换全在 @resume 内。driveActorInner done 臂查 task.canceling：
  true（被取消驱动）→ state=.canceled；false（自然完成）→ .done。
- **实现**：driveActorInner done 分支改嵌套原生 if：else 臂（actor done）先
  cancel_p/load is_c（Task field 1 bool）→ d_ob 块内 d_cond：canceled_c(4)/done_c(3)
  二选一 → d_br join。resume/cancel 共享（driveActorInner 唯一路径），spawn
  首调（expandSpawnOne）独立不查（canceling 初始化 false 恒 done）。
- **探针语义更新**：l2c-cancel-min 最后 resume 收尾断言 .done → .canceled
  （canceling=true 的任务终局一律 canceled，协作式取消请求后无自然 done）；
  新增 canceled-final（单 yield leaf：cancel 驱动一次即终局 .canceled）。
- 30 用例 20 PASS＋10 REJECT 零回归。

## T7a：comp 段间代码（data 内联子集，2026-09-05 上午）

- **模型**：comp 体 = 直线普通代码段 + z_call 边界。seg_code[0]=pre0（首 z_call 前，
  只首驱链）；seg_code[i]=z_call(i-1) 后到 z_call(i) 前（mid(i-1)，z_call(i-1) done
  后执行一次，yield 多次不重跑）；seg_code[nk]=尾。z_call 实参引用判定（用户裁定）：
  args def 与 z_call 同段（之间无其他 z_call）→ 无需 spill（首驱 setup 同窗口）；
  跨段（隔 ≥1 个 z_call）→ 需 locals spill（留后刀）。
- **体形门（T7a 子集）**：段只收 data 内联无 payload 指令（算术/load/store/比较/
  位运算/neg/not/no_op 组）+ 段内 def-use；普通 call/控制流/alloc/带 payload 全拒
  （留 T7b）。zcs 实参不许指任何段 def（含紧前段——重调链不 clone 紧前段却仍传
  实参 → 悬空；「同窗口放行」留 T7b 与 locals 一并设计）。
- **链复制**：appendSegClone 取代 TailClone——每链独立 new index，两遍（先浅拷建
  old→new map，再 remapDataRefs 改写副本 data 内 ref）。chain(i) 在 seg(i) join 后
  插 segs[i+1] 再递归；pre0 只在 db0（label 0）插；尾段由各链 fwd 尾 append。
- **关键教训**：
  1. dbg_stmt/dbg_empty_stmt 必须全收 top_kept（主 body 顶部透传）——LLVM 后端
     dbg 位置是全局延续状态，丢弃 = 全函数 call 无 !dbg → "inlinable function
     call in a function with debug info must have a !dbg location" + bitcode 解析失败。
  2. dbg_var_ptr/dbg_var_val/dbg_arg_inline 段中丢弃（调试信息，无功能影响）。
  3. runtime_nav_ptr 等 no_op 组须进白名单（全局地址物化，无 ref 克隆安全）。
  4. log.debug 格式串 `{}` 对 enum 歧义会炸编译器自身构建（"ambiguous format
     string"）——build 失败却以为成功（tail -1 只看末行），教训：build 必 tail -n 4。
- 零回归：31 用例 21 PASS＋10 REJECT。探针 t7-mid-code（pre/mid/tail 全局副作用
  时序 + 段内 def-use）。

## T7b-1：段间普通 call（extra 深拷，2026-09-05 上午）

- **放行**：.call/.call_always_tail/.call_never_tail/.call_never_inline（拒
  call_noreturn 发散）；callee 须静态 resolve 函数常量（段收集 gate 即查，
  resolveValue→.func；z_fn 普通调用已被 Sema 拒不重查）。返回值段内 use 或死值
  均合法（clone 后同段 remap；跨段 use 由 segRefCrosses 拒）。
- **克隆**：appendSegClone 第一遍遇 call 深拷 Call extra（addExtra(Call) 新副本
  ＋ensureUnusedCapacity(n)＋appendSlice 原 args），payload 换新；第二遍
  remapDataRefs 加 call 分支（operand＋extra args 就地改写）。segRefCrosses 同款
  分支（operand＋args 逐查 seg_of）。
- 零回归：32 用例 22 PASS＋10 REJECT。探针 t7b-plaincall-seg（带参返回值＋void
  死值 call，pre/mid/tail 三段数值推演全对）。

## T7b-2：z_call 实参紧前段同窗口放行（2026-09-05 上午）

- **gate**：zcs 解码实参 ref 段号只许 == zk（紧前段 segs[zk]）或不在任何段；
  其他段（跨 ≥1 z_call）仍拒（locals spill 后刀）。紧前段 def 与 z_call 之间
  无其他 z_call = 同窗口不需 spill（用户裁定）。
- **cur_map 机制**：CompCtx 增 seg_of（inst→段号）+ cur_map（当前链紧前段 clone
  map，由 caller 持有、appendSegClone 填充）。链序契约：chain(i) 入口 cur_map =
  segs[i] 的 clone map（db0 先 clone segs[0]；chain(i-1) 递归前 clone segs[i]）；
  resume_i 链入口 cur_map 空（紧前段不执行）。appendSegClone 签名加 map 出参
  （map.clearRetainingCapacity 复用，防每链重建）。
- **argRefs（seg 内实参定 ref）**：①cur_map 命中 → clone ref（setup 链）；②seg_of
  命中但 cur_map 无（重调链 do_setup=false）→ 子帧 param 槽 struct_field_ptr＋load
  回传（= 首驱 store 值；resume 时 callee 用帧内存值，重调传值仅形式 ABI 对齐）；
  ③外部（param load/全局/常量）原样。setup store 与 compChildCall 共用 arg_refs。
- **语义验证**：resume 链重调实参值确实不用（callee 从 frame.pc 恢复，不重跑首段）
  ——t7b2b 数值证明（leafC 首段只跑一次）。
- 零回归：34 用例 24 PASS＋10 REJECT。探针 t7b2-prevseg-arg（z_call(1) 实参指
  mid def）/ t7b2b-prevseg-arg0（z_call(0) 实参指 pre0 def）。

## comp 非 void R（#3 第一刀：comp 自身 R，子 actor 仍限 void，2026-09-05 上午）

- **切片边界**：comp 返回非 void R（被 spawn/resume root 驱动，result = state.done
  payload 槽——drive 侧已通用，l2b-r-done 同机）；z_call 子 actor 仍限 void R
  （marker ty void gate 保持——子 actor 非 void 时父 comp 整体拒，防 compChildCall
  null_opt store 崩）。
- **实现**：①arg 收集加 result_arg（隐藏第 3）；②r_ty void 门删除；③ret gate：
  R 非 void 允许带值，值只许尾段 def 或外部（跨段拒，spill 后刀）；④prologue
  result_ptr 预合成（optional_payload→bitcast *R，主 body 顶层，同 leaf）；
  ⑤appendChainTail：每链尾段 clone 后 ret 值 remap（尾段 def→cur_map 查 clone）
  →store result_ptr→ret.done（R void 时纯 ret.done 不变）。
- **教训**：断言数值推演两次算错（漏算 pre0 之后的 leafA 首段 +1）——探针先跑
  debug 打印实际值再定断言。
- 零回归：36 用例 26 PASS＋10 REJECT。探针 comp-nv-r（单 z_call）/comp-nv-r2
  （双 z_call＋mid 段）。

## z_call 子 actor 非 void R（#3 第二刀：zres 槽＋marker 值流，2026-09-05 上午）

- **gate**：z_call marker ty 放宽（非 void 放行）；use 扫描——marker 的 use（全
  AIR RefWalker find）只许在紧后段（seg_of == zk+1）或 dbg 系（丢弃）；跨段/顶层/
  其他 z_call 实参/ret 值 use → 拒（zres 槽会被后续 z_call 覆盖，spill 后刀）。
  实参引用 marker（`z_call Y(a)` 传前一 z_call 结果）自动被拒（use inst = inner
  call 无段号）。
- **frame**：加 zres 槽（children 后一位），槽类型 = max size/align R（逻辑 union
  单槽，同 children 原理——顺序 z_call 结果互斥：done 后立即 load/use 完才驱动
  下一 z_call）。无非 void z_call 时 frame 不加字段（布局不变，零回归）。
  child_slot 不变（1+n_users），zres_slot = child_slot+1。
- **值流**：compChildCall result 实参——非 void 子 actor 传 zres 槽派生指针
  （bitcast *R → *anyopaque → wrap optional）；void 仍传 typed null。seg() done
  （ob join）后合成 zres load（bitcast *R + load），存 ctx.cur_marker/cur_zres_load；
  紧后段 appendSegClone remap 时 ref == cur_marker → cur_zres_load（remapDataRefs
  加 mref/mrep 参数）。yielded 臂 ret 不达 load（分支语义天然正确）。
- **细节**：pt.optionalType 返回 Type（非 Index），nullValue 收 Type；opt 类型
  预合成存 ctx.opt_anyopaque_r（链内 wrap_optional 复用）。
- **保守拒**：非 void z_call 结果跨段 use（含传后续 z_call 实参）→ 整体拒
  （marker 残留保基线，无 crash）。
- 零回归：38 用例 28 PASS＋10 REJECT。探针 zcall-nv-child（结果尾段用）/
  zcall-nv-mid（结果 mid 用＋第二 z_call＋comp 自身非 void R）。

## locals spill 切片1：段内 def 跨段 use → frame.locals 槽（2026-09-05 下午）

- **gate**：删 segRefCrosses 全拒 → spill 扫描（def 视角全 AIR RefWalker find
  user）：use 段号 > def 段（含紧后段——resume_i 链不执行 def 段，值须 frame
  持久）→ 登记 spill；dbg 系丢弃；非段内 user（ret 值/实参）走各自既有 gate。
  标量门同 leaf（int/float/bool/enum/error_set）；void/零位宽/非标量拒。
- **frame locals 区**：zres 后尾部按 spill_defs 逐槽追加（field=当前 len），
  spill_slot_of/spill_ty_of 登记；无 spill 时布局不变（零回归）。
- **合成**：appendSegClone 段头插 spill load（smap: def→load，remap 用）；
  clone 循环内 spill def 紧跟 store 到槽；remapDataRefs 三查（map→smap→marker）。
  跨链正确性：resume_i 链不执行 def 段 → 用 frame 旧值（=locals 语义）。
- **血泪教训**：
  ① appendSegClone 循环内 append 会 realloc air_instructions → 开头取的
    tags/datas 视图悬空 → clone 读垃圾 tag（flat 84-86 变 reduce_optimized 案）。
    修复：tag/data **每轮循环重取**（F13 先 append 后读切片即悬空）。
  ② DIAG 临时打印清理时误删 `setMainBody(new_main.items)` → comp 空壳
    （LLVM "Function return type does not match... ret void"）→ 12 crash。
    教训：临时 DIAG 用独立标记块（TEMP-DIAG 起止），清理时精确核对。
  ③ .zig-cache 缓存污染：旧崩溃产物致同文件跑出不同结果（loc2c 一度 FAIL、
    重建后 PASS）——验证前必 `rm -rf .zig-cache` 全清（勿只清 tmp 子目录）。
- 探针（tests-probe/）：loc1b-spill-pre0-cross（pre0 跨 2 z_call）、
  loc2a-spill-mid-cross（mid 跨 1）、loc2c-spill-pre0-with-param（带参组合）、
  loc2d-nospill-param-control（对照组）。42 探针 32 PASS+10 REJECT 零回归。

## zres 统一：删 union 槽 → marker 走 locals spill（切片 2 前置，2026-09-05 晚）

- 动因：zres（max-union 单槽＋bitcast 链）是 spill 框架前的临时桥；切片 1 落地
  后 result ref 可当普通 local 统一处理（用户裁定）。
- 新规则：marker 视为 seg(zk) 的 def——use j=zk+1＝段内直连（同 drive 写读，
  栈 local 即可）；j>zk+1＝跨挂起 → spill 登记（精确 R 槽，done 臂 store）；
  us<zk+1＝非法（拒）；顶层/实参 use 仍拒（切片 3 前）。
- 合成：prologue 逐非 void marker 精确 R alloc（.ty=*R，上游 var 同形）→
  result 实参 bitcast alloc→*anyopaque→wrap（省一跳）；done 臂 load alloc 供
  紧后段 remap（cur_result_load）＋spilled marker 补 store 到帧槽。
- 删：max_zres_ty 计算、frame zres 字段、zres_ptr prologue、CompCtx zres 字段。
- 教训：AIR .alloc 的 Data.ty 是 `Type` 非 ref（Sema.set: `.data={.ty=final_ptr_ty}`）；
  `.ty` 字段名与 ty_pl.ty 异构，合成时注意变体。
- 探针：zresunify-cross-seg-result（r=7 跨 1 z_call，2118）；43 探针
  33 PASS+10 REJECT 零回归（含 zcall-nv-child/mid 全过，走栈 local 路径）。

## 切片 3：z_call 实参引用跨段 def → frame spill（2026-09-05 晚）

- gate 放宽：旧 `s != zk → 拒` → s==zk 紧前段同窗口（T7b-2 现状）；
  s<zk 跨挂起 → 登记 spill（标量门同切片 1，去重 contains，不进 seg_loads——
  load 在 seg() 内 argRefs 合成）；s>zk 先用后定 → 拒。
- 合成：argRefs 首查 spill（map 之前）→ 帧槽 struct_field_ptr＋load 作实参；
  setup store 照常用该值进子帧。登记点在 frame 构建前 → 槽自动分配＋def 段
  自动 store，零新增 plumbing。
- 正确性：无条件帧 load 全链正确——首驱链读新鲜 store；resume_i 链读前驱
  持久值或本链重 store（def 段在链上时）。
- 探针 argspill-cross-seg-arg（a=5 跨 z_call(0) 作 leafB 实参，1021）；
  44 探针 34 PASS+10 REJECT 零回归。

## ret 值跨段放行＋spillLoad 抽取（2026-09-05 晚）

- ret gate 放宽：旧 `s != nk → 拒` → 非尾段 def 登记 spill（标量门＋去重；
  尾段登记段头 load）。ret 是尾段的虚拟 use（us=nk，全链恒达）→ 帧槽值恒正确。
- 合成：appendChainTail 尾段 remap 未命中＋spill 命中 → 帧 load 再 store
  result_ptr。尾段 clone 头 load 同机制（smap remap 覆盖段代码内 use）。
- 重构：spill 帧槽 load 三处重复（段头／argRefs／链尾）抽 CompCtx.spillLoad
  共用（struct_field_ptr＋load 进 body，返 ref）。
- 探针 retspill-cross-seg-ret（seg0 x=5 作返回值，done==5）；
  45 探针 35 PASS+10 REJECT 零回归。

## 深度嵌套非 void R＋删 spawn 诊断日志（2026-09-05 晚）

- 探针 nestnv-outer-inner-u32：outer comp u32 → z_call inner comp u32（inner
  自含 z_call leafA）＋outer 层 r 跨段 spill；done==1118 一次过。
- 删 expandSpawnOne 临时诊断日志（spawn frame hit/miss×3，loc2c 缓存污染
  案遗留，已证伪）；常规 lowered/expanded 日志保留。
- 46 探针 36 PASS+10 REJECT 零回归。

## comp 强制回卷：z_call done 后 canceling 检查（spec §5.2/R2，2026-09-05 晚）

- 对标 ztask z_call 尾 `if (is_canceled()) return true`：seg() done join 后
  查 task.canceling → true 则直接 ret .done（不读 result、不执行后续段；
  defer 由本 actor 自然 return 触发，result 未写合语义）。
- 合成：原生 if 同形（then=ret.done，else=br join）。task 型经 z_fn_task_types
  边表取真 Task 型（隐藏参已擦除 *anyopaque，direct field 1 非法）→ bitcast
  task_alias → field 1 load。CompCtx 新增 task_fn（func_index）＋done_ref。
-  Spawn 不可能 canceling=true（任务新生，canceling=false 初始化）——spawn
  路径无检查，检查只在 comp seg done join＋resume root 终局翻译。
- 探针 cancelrewind-comp-truncate（cancel 后 leafB 永不执行，g==11＋.canceled）；
  47 探针 37 PASS+10 REJECT 零回归。
