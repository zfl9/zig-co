# z-pass leaf 改写设计（2026-09-04，待批 D1–D4）

> 前置：`2026-09-04-zpass-status.md`（恢复入口）、`zpass-abi.md`、
> `2026-09-04-z-semantics-spec.md` §5。基线 `7de8d5a9`，工作区干净。

## 0. 输入形状（已实证，探针 AIR）

| 标记 | AIR 形状 | 值语义 |
|---|---|---|
| `z_yield` | `ty_op{ty=ResumeArg, operand=void_value}` | 值为 ResumeArg（醒来消费 `state.resuming`） |
| `z_task` | `ty_op{ty=*@Task(), operand=void_value}` | 当前 task 指针 |
| `z_call` marker | `ty_pl{ty=R, payload=Call{args_len}}`，无操作数 | 值为 callee 用户返回 R |
| `z_spawn` | `ty_pl{ty=!*@Task(), payload=ZSpawn{allocator, call=marker}}` | Sema **未发 alloc**，内存分配全由 pass 合成（L2） |
| `z_resume/z_cancel` | `ty_pl{ty=void, payload=Bin{t, coerced_arg}}` | driver 展开（L2） |
| leaf 签名（Sema 中间态） | `(user..., task, frame, result)`（宽类型；目标 ABI 窄化为恒 3 参，见 D3） |

leaf 例（arityok）：`arg(u32,0) + 3 hidden args(task,frame,result) + z_yield + ret`。
注意：这是 Sema 中间态（宽类型＋`arg`），目标 ABI（恒 3 参、无 user arg）由
LLVM 原型收窄实现（Design W，见 D3），z_lower 的输入就是此宽形状。

## 1. 切片（D1 已批；L1a 首刀已落地，见 §5）

- **L1a body-only**：frame 合成＋user-arg uses→frame load＋yield/done＋task 映射＋入口 dispatch；
  driver 不动 → 探针仍 `TODO (LLVM)`，验证 = AIR 中 `z_yield/z_task` 消失，
  出现 frame/dispatch/`ret .done`（`--verbose-air` 核对）。
- **L1b spill**：SSA/alloc 跨 yield 进 frame，一般 leaf 放行。
- **L2 driver**：spawn（alloc+init+首调）/resume（注 arg+调 actor）/cancel（置位+resume 路径）
  ＋state 回写＋root result 经 `&task.state.done` payload → 真正可运行。

## 2. 待批决策

- **D2 pc 形态（已决：dispatch-v3 base+offset，对照 ztask，总纲 R5）**：AIR 无间接分支
  原语 → 新增 `z_blockaddr`（placed marker＋取值，usize）＋`z_indirectbr`（pc＋目标 id 表）
  （已落地 `8b1d18c6`）。dispatch 式：入口恒 `indirect_jump(base + pc)`，base 在 actor 内
  首 label 处命名；`pc: u32` 为相对偏移，首入 = 0（合法首入口）；@yield 存
  `&&label − &&base`。caller 只写整数 0，无地址命名问题，root/嵌套统一；全程零分支
  零哨兵。bool+select 备选（v2）、prologue init-check（cond_br）均作废。
- **D3 params 存储责任（已决：caller 存，总纲不变；Design W：Sema 零改动）**：目标 ABI
  恒 3 参数 `(task, frame, result)`，user params 不在签名（总纲 §82）。spawn（总纲 §95）／
  z_call 首入（总纲 §106）一次性 store 到 callee `frame.params`，callee body 只 load
  （总纲 §155 不可变）。性能依据：user params 若进 ABI 槽，每次 resume/z_call 都要填
  一堆无用 undef，纯费 ABI 寄存器零收益。原"callee 首入自存"提案作废；"Sema 发
  z_param marker"方案亦否决（prologue 拿不到 param 已分析类型＋破坏 arg-前N 不变量）。
  落地实现：Sema 保持宽类型＋`arg`照发；收窄点移到 LLVM（`iterateParamTypes` zig_index
  起跳＋debug 循环跳过＋user-arg 给 undef，`8b1d18c6`）；z_lower 只改写 uses。
  实施分工：load 侧（user-arg uses→frame load）归 L1a；store 侧归 L2 driver。
- **D4 L1a 跨 yield 从严**：线性 index 扫描，`def < yield < use`
  （`arg` 豁免、dbg 操作数豁免）→ clean error（IES 同款 staged），L1b 消除。
  代价：`const x=…; @yield(); f(x)` 类写法 L1a 拒、L1b 放行。

## 3. 已定机械细节（实施照做）

- frame 版式：扁平 tuple `{pc: u32, p0..pn}`（pc = 相对 &base 偏移，R5；`getTupleType`
  合成，免 ZIR）；field 按位直编，pass 内闭环；L1b 尾部追加 spill 槽。
- `z_task`：原地 tag→`bitcast`、operand 指 task 隐藏 arg（类型同，uses 不动，
  零扫描；`air_instructions.set` 有 Sema 内先例）。
- params 的 user-`arg` uses：新建 frame-load＋替换 uses（集中式 `replaceRef` 待写，
  AIR 无现成全量 use 改写器）；user-`arg` def 变死代码（Liveness tombstone，LLVM 侧
  给 undef，`8b1d18c6` 已处理）；3 hidden arg（task/frame/result）是最后三个 `.arg`，
  body 不直接碰（`z_task` 原地映射 task 参）；写集中式 `replaceRef`
  全载荷 Ref 槽扫描器（对 `Air.zig` 穷举，一处维护，port 好搬）。
- done 改写：非 void R → `cond(result != null)→store result.*→ret .done`；
  void → 直 `ret .done`。
- yield 改写：`store pc=N; ret .yielded`；恢复点读 `state.resuming`→切 `.running`
  （void ResumeArg 跳过 load，直接 void_value）。
- 文档债（L1a 顺手）：`abi.md §2`（ActorRet 否决论）标 superseded；
  跨 yield 限制记入 status；spec D2 若批则补丁 pc 条款。

## 4. L1a 验证基线

- 5 pass-through：仍 `TODO (LLVM)`（driver 未展开）＋ AIR 证据更新。
- 11 拒绝：不变。
- 新增 1 探针：跨 yield 数据 → clean error（L1b 时转正）。

## 5. L1a 首刀落地记录（直线性 leaf：无参＋void＋单终结 ret）

- 范围：`lowerLeaf` 只啃 `is_z_fn＋有 yield＋无 driver 标记＋R=void＋3 隐藏参＋顶层直连`
  （arg/dbg/err_trace/z_yield/ret），其余一律跳过（标记残留→TODO，基线不变，16/16 ✅）。
- 布局：主 body＝[透传＋地址类（bitcast/fieldptr/base 置顶）＋entry＋chunks]；
  entry＝[load/intcast/add/indirectbr]；chunk＝[resume_marker?, sub, trunc, store, ret]；
  终结 chunk 首另有未用锚点 marker（z-region 标识用，Liveness 跳过）。
- 首刀实战修 7 处：①items 切片 append 后悬空（拷贝＋每轮重取）；②yield 存偏移应指
  下一 chunk（否则首入自环）；③sub/trunc 须进 chunk body（操作数悬空）；
  ④entry 内 def 不得被 chunk 用（Liveness 不知 indirectbr 边，地址类置顶）；
  ⑤`struct_field_ptr` 类型须 *u32（非 u32）；⑥indirectbr 边记账 incoming+=1
  （Builder finish 断言）；⑦Verify ret 检查 Verify 侧放宽（z_depth 计数，见下）。
- Verify 结论（根因）：sibling noreturn-ret 块＋共享动态值 ⇒ forward-live 复活 ⇒
  ret 检查必炸（Sema 从不发射此形状）。修法：Verify block arm 扫体含 z_blockaddr
  即 z-region（z_depth++），ret arm 仅 z_depth==0 断言；操作数复用/死亡检查不变
  （曾真抓到跨块复用 bug）。Liveness 分析、LLVM 不动。Sema 零影响
  （从不发射 z_blockaddr）。
- 证据：litresume.leaf 经 Sema→z_lower→Liveness→Verify→LLVM 全管线零报错
  （仅剩 comp 的 z_call TODO，与基线同）；AIR 见 §1 验证项。
- 残留（L2 时收）：LLVM verifier 未跑（comp TODO 阻断整模块验证）；真执行证明
  待 L2（leaf 禁取址/禁调，孤立 codegen 不可达，by design）。
- 增量 2（params）：frame 追加槽＋replaceRef 改写 uses；增量 3（z_task 映射✅）：
  z_task 原位改写 bitcast(task_arg)，类型复用 Sema 真 *@Task()，残留 marker 清零；
  L1b（spill✅）：跨 yield 标量值落 frame 槽（store 就地＋用 chunk 头 load＋改写用点）。
  L1b：spill；L2：driver。

## 6. 增量 2 落地记录（frame params＋RefWalker，解 arityok）

- frame：tuple `{pc: u32, p0..}`，param 类型取自前导 `.arg` 自描述（与 Sema 发射序
  一致；L2 store 侧同谓词同序闭环）；无 uses 的 param 只留槽不 load（L2 布局不断）。
- loads：仅 used param，顶层一次性（params 不可变，resume 重载无害），支配全块。
- RefWalker（`z_lower.zig`）：layer-1 全 tag switch（变体归属以 print.zig 分组为
  唯一真源——bare union 不可 switch/activeTag，只能手写映射；误归类=坏解码，
  宁漏进 else）；layer-2 逐 tag 处理含 Ref extra（StructField/Call/Bin 系/
  VectorCmp/UnionInit/FieldParentPtr/Cmpxchg/AtomicRmw）；未知→ok=false 跳过函数
  （基线安全）。toIndex 守卫防类型/const 串扰。walker 内禁 append。
- D4 跨块检查（前瞻 chunk 分配）：chunk 内 def 被他 chunk 用→跳过（含 @yield 值
  外传，天然包含）；顶层 def 支配全块可任意用；alloc 系归当前 chunk（栈槽不跨挂起）。
- 形状门转 deny-list（禁控制/嵌套体/发散；终结须 ret），dbg/调用/内存操作放行。
- Liveness 根因（clone 修）：`analyzeInstBlock` 的 `move()` 丢弃后继 needs——对真发散
  正确，对 entry（chunks 经 indirectbr 的前驱）致命：chunk 用的顶层 load 在 entry
  处被 drop，def 误判 immediate_death。L1a 侥幸（entry 复用了全部 top def）。
  修法：体含 z_blockaddr 的 z-region 块改 clone 保守传递（多活=多 lowering 正确；
  少活=跳过必需致命）；Sema 零影响（从不发射该 tag）。entry 另加未用锚点 marker
  （body[0]，Liveness 跳过零 IR 影响）以被识别——base 在顶层，entry 本无 marker。
- 证据：paramuse（add＋global store＋plain call 直传参三路）全管线零报错；
  arityok 帧 `{u32,u32}`；16/16 ✅。

## 7. L1b 落地记录（跨 yield spill）

- 动机：chunk_of 曾把非控制 tag 全标 TOP 漏检跨块边；spilluse（chunk0 的 add 被
  chunk1 用）Liveness 响亮失败（非静默错）——spill 把边消掉，问题按构造消失。
- 规则（从严）：跨块边中 void→void_value 改写（无槽）；标量（int/float/bool/enum/
  error_set：无指针可能，store 即值捕获，来源无关，操作数侧免检）→spill；其余
  （z_yield resume 值待 L2、alloc 栈槽不跨挂起、指针/聚合/零位宽/noreturn）→跳过函数。
- 布局：frame 尾部追加 spill 槽 `{pc, p0.., s0..}`（field=1+n_users+k，与 L2 store 同序）。
- 物料预合成（walker 未运行时）：每 def 一组 store（def 同 chunk 就地存，支配 suspend）；
  每 (def,用 chunk) 一组 load（用 chunk 头部载；yield-arm 负责新 chunk 头，ret-arm 只在
  chunk0 直终结时补——双插曾致同一 load 出现两次，death 记两次"killed again"）。
- 改写（全部 append 后）：只改跨块用点，同 chunk 用保持直连。
- 证据：spilluse（单 yield）/spilluse2（双 yield，中间 chunk 存载兼有）leaf 全 clean；
  指针跨 yield（spillskip）优雅跳过无 panic；16/16 ✅。
