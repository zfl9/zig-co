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
