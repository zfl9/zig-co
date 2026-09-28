# z-pass 遗留问题台账（功能面 / 测试语义）

> 用途：phase-2（IR 指令会计、spill/promote 精度收紧）开工前的**功能面清零清单**。
> 建立：2026-09-11 夜。基线 commit `61629779` + 本轮 harness 洁净性修复。
> 数据来源：全量 `run-tests.sh` / `run-reject.sh` / `run-probe.sh` / `run-bug.sh`。
> 复核约定：§3/§4 属"测试语义与 z-pass 对不上"，需人工逐条核对后决定修法。
>
> **核心目标（用户 2026-09-13 复述，一切判断的总纲）**：**普通 `fn` 直接改成 `z_fn`、加 `@yield` 或 `z_call`
> 就应该能编译、能跑对**——最小惊讶原则。凡本台账里出现"只准入 X"（只准入标量跨挂起、只支持某形状、
> 只支持某类型类）的记述，一律读作 **NYI（暂未实现）**，而不是"设计边界"：那是当前实现偷懒留下的窄门，
> 功能铺开时逐个拆掉。只有 §5 那份"窄拒绝"清单（defer/errdefer 内挂起、comptime 内标记、递归）是经用户
> 决策的**语义性**拒绝；其余任何拒绝都是待办。据此复核：本台账里一切"需裁定"字样若与该目标冲突，
> 以目标为准，改记为 NYI 排期。

---

## 0. 当前水位

> **范围纪律（2026-09-14，用户明确 ✓）**：本轮工作**只优化 `z_lower.zig` 内部实现**（帧统一 / 发射器统一 /
> 扁平化 / 判定与发射分离 ✓），**不是重构或推翻 `zpass-final.md` 的语义** ✗；actor ABI、`ztask_traits`、
> `Result`/`ResumeArg`（旧名 `ResultType` ✓）、两原语与禁 mix 规则、以及既有测试期望**一律不动** ✓。
> 判据是“**行为等价的实现更简单**” ✓。见 `docs/discussions/2026-09-14-unified-frame-and-lowering.md` §0.1 ✓（已落地归档）。

> **更名（2026-09-19 ✓，用户指令）**：`ztask_traits.ResultType` → **`ztask_traits.Result`** ✓（理由：`ResumeArg` 无
> `Type` 后缀 ✗；Zig 里大驼峰本身就表示类型 ✓，标准库与语言自身都如此 ✓）。已同步 ✓：活代码
> （`lib/std/ztask.zig` ✓、`Sema.zig` 按名查找串与报错串 ✓、`z_lower.zig` 不涉 ✓）、488 个用例文件 ✓、
> 两个工具（`gen-shape-matrix.py` ✓、`check-spawn-meta.py` ✓）、活文档（spec ✓、指南 ✓、术语表 ✓、
> unified-frame ✓、tests-bug README ✓）。**报错串同步** ✓：`@spawn target must return Result '{f}', found '{f}'` ✓
> （`rej-spawn-restype-mismatch.zig` 的注记同时改 ✓）。**有意保留旧名** ✗：`docs/sessions/**`、`docs/archive/**`
> 以及**本台账的历史叙事段**（它们是时点证据 ✓，不是规约 ✗）。

> **std ↔ pass 契约面（2026-09-19 ✓）**：`lib/std/ztask.zig` 是**人能改的源语声明** ✓ ⇒ pass 对它的依赖一律
> **按名证明、失败即响亮拒降** ✓，不靠“记得同步” ✗。现四条 ✓：① Task 头 5 个保留字段（`entry`/`alloc_align`/
> `alloc_size`/`state`/`canceling`）**名 → 声明 index** ✓；② 这些字段的**类型形状** ✓；③ `state` 的 **5 个变体序**
> （`running/yielded/resuming/done/canceled` ✓）—— 以上三条在 `TaskHead.resolve` ✓，每个 actor 解析一次 ✓，
> 按字节扫描名字 ✓（不 interning ✓）；④ `ActorRet` 的 **2 个变体序**（`yielded`/`done` ✓）—— 在
> `Sema.zGetActorRetTy` ✓（2026-09-19 新增 ✓，之前是**静默洞** ✗：改 std 里的序会让 pass 把 yielded/done 弄反 ✗
> 而不报错 ✗）。**栅栏实测响过 ✓**：临时调换 std 里两个变体 ⇒ `basic` 子集 **10/10** 当场报
> `std.ztask.ActorRet variants must be (yielded, done) in that order…` ✓（Sema 阶段 = 早于 pass ✓），随后还原 ✓。
> **帧侧不需要名字表** ✓：帧元组是 pass **自己造**的 ✓（`FrameLayout` → `ip.getTupleType` ✓）⇒ 无外部声明可改序 ✓。
> 编译器侧的 ABI 常量仍在 `std.zig.AstGen.z_hidden_param_count` ✓（= 3 ✓）。

### 待办排期（2026-09-17 用户裁定）

* **2026-09-22 收口（ReleaseSmall 缺陷弧）** ✓：`-OReleaseSmall` 首次全量覆盖 ⇒ 暴露**两个预存缺陷** ✗ ——
  `TaskHead.resolve` 对**字段未解析**的 `state` union 取 tag（编译器 panic ✗ 5 例）、引用扫描**越过活跃 `Data`
  成员**读复用内存残字节（假阳性 decline ✗ 3 例）✓；两者均已根治（先解析该 union ✓ / 窗口按 tag 成员定界 ✓
  + 第十道锁步门 `check-air-data-lockstep.py` ✓）⇒ Debug / ReleaseFast / **ReleaseSmall** 三档 **501/501** ✓、
  单测 **63/63** ✓、census **零漂移** ✓。**注意** ✗：这两例均属“Debug 恒看不见、只在该档现形”的一类 ✗ ⇒
  后续若再动**类型解析 / `Air.Inst.Data` 读写面**，应按 `docs/conventions.md` §2 的例外条补一次该档 ✓。
  **残差（如实记）** ✓：窗口内**已被成员写入**的字若恰好解成活跃指令引用 ✗，仍会置位 ⇒ **响亮 decline ✓**
  （保守 ✓，绝不静默放行 ✓）；它可由“活跃成员内每个对齐字都在某声明字段范围内”的构建期审计彻底收紧 ✗
  （列为后续小项 ✓，成员内对齐字审计仍 open ✓）。

* **2026-09-23 B1-full 收口 + 暗号清理** ✓：44 个未记载 tag 逐枚读完写者（裁决表用户过目 ✓，走 (a) ✓）⇒
  8 枚入第二张表 `code_cited_window_tags`（`no_op`×4 归零 ✓、`un_op`×3/`ty`×1 减半 ✓；余 36 枚成员恰 8B
  无需行 ✓）；审计副产品 ✗：`cmp_vector_optimized` 实为 `ty_pl`（非 `bin_op`）、`struct_field_ptr_index_*`
  实为 `ty_op`（非 `ty_pl`）——“按家族推断成员”证伪 ✓。门同步改描述名 + 新增引证行校验（行缺 `writer:`
  即红 ✓，反向注出验证 ✓）；同期清理裸规则编号 ✗：本门 R1/R2/R3、借用审计 R1–R7、`BodyRef` R1–R4 与
  `R5` 引用、`run.sh` 一处注（术语表早判 R 系为坏例 ✓；R2b 未出生即废 ✓，新检查直呼 `cited_rows`）。
  水线（新指纹 `47e4760d…` ✓）：单测 **63/63** ✓、三档 **501/501** ✓、reject **49/49** 十门 ✓
  （`cited=8` ✓、借用 0 findings ✓）。

* **2026-09-24 field-range 定级 N** ✓：公司机通宵探针（roadmap §17.27 ✓，档 `fb9f5e52` ✓）⇒
  下钻成立（data 反射穷尽 + extra 已知全解码 + 未知 abstain→decline ✓），审计不必立项 ✓ ⇒ 上条
  B1-full 尾注“成员内审计仍 open”关闭 ✓（dated 行不改，另起行记终态 ✓）。

* **2026-09-25 `3.3.3.3.` 悬空指针结案** ✓（用户 2026-09-25 裁定 ✓）：该串自 `e725c22c`（09-21 交接档）起被三份
  交接档当“待您一句话”转发，但**全仓无此目标** ✓（`grep -rn "3\.3\.3\.3"` 除交接档外 **0 命中** ✓；
  `docs/zpass-final.md` §3 Frame 层**只有 §3.1** ✓；`git log -S` 证明**出生即无前身** ✓）⇒ 09-23 交接档
  “见本台账”的指引本身也是悬空 ✓。它最可能指的**帧版式**问题**早已测完结案** ✓（§3.1 ✓ +
  `zpass-perf-baseline.md` §2.5 ✓：地板 2.7 B/帧 ✓、自由重排 ≤0.6 B/帧 ≈ −4% ✓、**不予采纳** ✓）
  ⇒ 按“**无目标悬空指针**”结掉 ✓，**不再往下传** ✓。若日后有人想起它的真意，请新起一行，
  不要改动本行（dated 行不改 ✓）。

* **按需 spill（帧最小化 / spec 第 4 章“按需提升”）—— 已裁定：功能面清完后开工** ✓（用户 2026-09-17 ✓）。
  * 现状 ✗：实现是“**全部帧化**”（每个 alloc 都占一个帧槽，leaf 也全帧化），与 spec 第 4 章的成本模型
    （栈局部零成本、帧最小化）**明示冲突**；record 见 `docs/review-report.md` 的 FIND-13 ✓。
  * **为什么必须做** ✓：否则**无栈协程相对有栈协程没有内存优势** ✗ —— 帧最小化正是无栈方案存在的理由 ✓。
  * 触发条件 ✓：**功能性问题与 bug 清零之后** ✓（用户 2026-09-17 ✓）；届时需要 **帧字节基线**
    （“全部帧化”的数字与 spec 目标**分开记** ✗）作为收紧前后的度量 ✓。
  * 相关 ✗：comp-legacy 的“取址 × 跨挂起”保护链审计（review Q-04 ✓）随该路退役已大幅缩小 ✓，
    收紧时一并复核 ✓。
  * **2026-09-22 用户裁定：正式结项 ✓（本条关闭，不再开工）** —— 依据三点：① 提升判据**六条**已落地，
    并经全量普查（含载体与降级五档审计 ✓）；② 帧版式重设计的**地板实测** ✗：可回收仅 **518 B**
    （0.6/帧 ≈ 均帧 **−4%** ✗，且 `pc` 必留 field 0 ⇒ 真实更少 ✗）⇒ **重设计不值当** ✗
    （`docs/zpass-perf-baseline.md` §2.5 ✓）；③ spec §1.3 已补 §3.1（判据 + 不变量 + 实测地板 ✓）。
    与本条无关而保留的项 ✓：**保险 B 宽版**（用户已裁定保留 ✓）、因真实语义理由进帧的局部 ✓；
    将来若现超大函数的信号 = use-index 量测的尾部 **70×** ✗（`docs/zpass-roadmap.md` §17.13 ✓）。

* **ABI 视图尽调（2026-09-18 ✓）—— “把 user params 从 z_fn ABI 里抹掉”的结论：不做 ✗，改走视图收敛 ✓**：
  * 起因 ✓：用户问能否仿 `R → ActorRet` ✓ 把 user params 从 ABI 里删掉、只留 Actor 三元组 ✓（理由：省寄存器 ✓）。
  * **实测更正 ✗（我此前“照传 N 个实参占寄存器、纯浪费”的判断作废 ✓）**：**user params 早就不在 LLVM 原型里** ✓ ——
    `codegen/llvm.zig:12942-12950`（`iterateParamTypes` ✓ 原话：“the actor ABI drops leading user params (callee loads from
    frame); prototypes/args/calls uniformly lower only the trailing (task,frame,result). zig_index jumping is the narrowing” ✓）、
    `:4724-4726`（“Prototypes/args hold only the trailing (task,frame,result); leading user args still exist in AIR, lowering gives
    undef” ✓）、`:9801-9818`（user arg 在 LLVM 侧发 `undef` ✓ —— 因 `z_lower` 已把用途改写成帧 load ✓）、`:2625-2632`
    （调试信息同样只发射三元组 ✓）⇒ **真实 ABI（ELF/寄存器/栈）只有 3 个参数** ✓ ⇒ **性能收益 = 0** ✗（已到手 ✓）。
  * 真实承载（已钉 ✓）：**调用方站点**把实参直接 store 进**子帧参槽** ✓（`z_lower.zig:4222-4232` `emitStation` ✓，
    值取自 `site.args` ✓ / `ptypes` ✓）；**函数体内所有 param 读取 = 帧字段 load** ✓（`emitParamLoad` `:672-688` ✓，
    唯一调用点 `:5383` ✓；`.arg` 在发射器里是空操作 ✓ `:4320` ✓）；帧版式 `{pc:0, params.., spills..}` ✓（`:72` ✓）；
    `z_lower.zig:2364` 原文“user params live in the frame” ✓。
  * 剩余不诚实 ✗：FuncType 仍记 N+3 ✓（`Sema.zig:10326` `param_types = block.params.items(.ty)` ✓）⇒ `llvm.zig` 里留下
    4 处“窄化补丁” ✓（`z_start` `:2632` ✓、`z_skip` `:12948` ✓、`is_user_arg` + undef `:9808-9818` ✓、
    `z_total_args` 预扫 `:1540-1547` ✓）。
  * **【裁定】不动 FuncType 的 `param_types`** ✗（用户 2026-09-18 批准“先记录 + 走方案 2” ✓）。理由（两处静默错 ✗）：
    ① **泛型实例身份与 ABI 形状共用同一字段** ✗ —— `Sema.zig:8514` `getFuncInstance{ .param_types = runtime_param_tys.items }` ✓
    ⇒ 抹掉会造成实例撞键/错去重 ✗；② **arity 与 `.arg` 定型按它算** ✗ —— `checkCallArgumentCount`（`:7856/7875` ✓）、
    `Sema.zig:8282`（`arg_idx < func_ty_info.param_types.len` ✓）。
  * **改走方案 2（ABI 视图收敛 ✓）**：新增 `Type` 层“Actor ABI 参数视图”辅助（返回三元组 ✓），把上述 4 处公式与 undef 分支
    收敛到单一出处 ✓ ⇒ 拿到“删补丁 + ABI 定义唯一”的全部收益 ✓，**不碰 Sema 结构** ✓。**排期 = C1 之后的低风险清理项 ✓**
    （性能收益 0 ✓ ⇒ 不抢先 ✓）。**DWARF 无回归 ✓**（现在本就只发射三元组 ✓）。
  * **已落地 ✓（2026-09-18 深夜 ✓）**：新增 `Type.actorAbiHiddenStart(is_z_fn, count) u32` ✓（放在 `Type.zig` 的 z-pass 段，
    `isZFn` 旁边 ✓）—— 它是“隐藏尾从哪个索引开始”的**唯一定义** ✓（`count` 在原型侧 = 声明参数个数 ✓、在 AIR 侧 = 体里
    `.arg` 个数 ✓，量的是同一段前导用户参数 ✓）；非 z_fn 返回 0 ✓（普通参数全部真实 ✓），z_fn 侧在助手内 **assert** ✓
    （AstGen 必然追这三个参数 ✓ ⇒ 不足即前端不变量破裂 ✓）。
    收编 **3 处** ✓：debug 原型 `z_start` ✓（`:2625` ✓）、参数迭代器 `z_skip` ✓（`:12942` ✓）、AIR 侧 `is_user_arg` ✓（`:9800` ✓，
    原地的 assert 也进了助手 ✓）；**第 4 处**（`z_total_args` 预扫 ✗）本就不是公式而是**输入** ✓ ⇒ 保留 ✓，但它现在和其余三处
    共享同一出处 ✓。顺带删掉 `llvm.zig` 变死的常量别名 ✗（`z_hidden_param_count` 已无人用 ✓ ⇒ 死码 ✓）。
  * **验收 ✓**（行为中性 ✓，算术逐一核对等价 ✓）：AST ✓、全量 Debug **485/485** ✓、reject **42/42** + 四关 ✓、矩阵 **156/156** ✓
    （二进制 `bb203e70…` ✓）。**只跑 Debug ✓**（按 2026-09-18 新模式频率 ✓：非悬垂/生命周期/UB 类 ✓ ⇒ ReleaseFast 留给里程碑 ✓）。
* **C1 开工（2026-09-18 ✓，用户指令 ✓）**：开始“按需 spill / 帧最小化” ✓（含 `byteAlignedPtrType` 逐站自然对齐升级 ✓、
  C3 投递唯一化 ✓、C2 剩余半 ✓）。
  **第一步（2026-09-18 ✓，行为中立 ✓）**：已落“局部可留栈”判据 `flatCfgAllocStaysOnStack` + 普查行 ✓
  （局部仍一律进帧 ✓ ⇒ tests **482/482** ✓ + 矩阵 **156/156** ✓ 实测等价 ✓）。基线：帧字节合计 **8932** ✓/均值 57.3 ✓/最大 112 ✓；
  普查：含局部函数 229 ✓、局部 367 ✓、**可留栈 47（12.8% ✓，有选择偏差 ✓）** ✓。判据、保守理由（地址发布后由持有者解引用 ✓）
  与 P1 翻转的三处触点见 `docs/sessions/2026-09-18-c1-alloc-census.md` ✓。
  **第二步（2026-09-18 下午 ✓，翻转已落地 ✓，`4f031d52` ✓，`34282c98` = 字节扫描保险 ✓）**：
  三处接线齐全 ✓（帧版式跳过留栈局部 ✓、序言不再重定向它们 ✓、体走查把它们的 `.alloc` 发出来 ✓）
  + 站点实参**显式**检查 ✓（在 `air_extra` 里 ✓ ⇒ 字节扫描看不到 ✓ ⇒ 不能靠 owner tag 间接推 ✓）。
  实测：留栈局部 **18/368（4.9% ✓）**，分布 **12** 个用例 ✓（含局部函数 229 ✓）；**形状矩阵帧字节零变化** ✓
  （8932/57.3/112 不变 ✓ ⇒ 该语料无可留栈局部 ✓ ⇒ 帧字节收益在小语料上**未测出** ✓）。
  水线：tests **483/483 ✓**（含新钉子 ✓）、矩阵 **156/156 ✓**、reject **41/41 ✓** + 各门通过 ✓。
  **新钉子**：`tests/holder-alias-cross.zig` ✓ —— 地址经 `const` 持有者跨挂起读回 ✓（挂起后不再提及该局部 ✓）。
  **负面结果（如实记 ✓）**：照妖镜探针（卸掉“纯访问”+字节扫描两道护栏 ✓）**未响** ✓ ⇒ 被“整函数保守”（保险 A ✓）
  先拦下 ✓ ⇒ **“卸掉这两道护栏会出错”未证明 ✗ 也未证伪 ✗**；隔离探针需“每条指令都能被 visitor 分类”的函数 ✓（待办 ✓）。
  详见 `docs/sessions/2026-09-18-c1-alloc-census.md` §4-§5 ✓。
* **C1 批次进展（2026-09-18 下午 ✓）**：
  * **帧槽对齐声明收敛已落地 ✓（`60e10144` ✓）**：`byteAlignedPtrType` 删 ✓ —— 全部 21 处改自然对齐 ✓；
    方法可复用 ✓：先把 `flatCfgVerifyBody` 的槽对齐 tripwire 从“必须字节对齐”翻成“必须自然对齐” ✓，
    它当场点名 **594 处**未升级站点（全部优雅拒绝 ✓ 无错码 ✓）⇒ 修完**归零** ✓，且 tripwire 现在**反向钉住**该不变量 ✓。
    水线：tests **483/483** Debug + **483/483** ReleaseFast ✓、矩阵 **156/156** ✓（帧字节 8932/57.3/112 不变 ✓）、
    reject **41/41** ✓。详见 `docs/sessions/2026-09-18-slot-alignment-sweep.md` ✓。
  * **C2（按类型对齐分配 Task+帧）已全部落地 ✓**（分配基址对齐 `3e54b859` ✓ + 帧起始偏移 `90c80a5b` ✓）；
    spec 已同步为 `frame_off(f) + frame_size(f)` + “帧对齐不变式”两条 ✓ ⇒ 该项**结项** ✓。
  * **降级原因普查已落地 ✓（2026-09-18 晚 ✓，行为中立 ✓）**：判据报出 `reason=…` ✓ ⇒ 全量 483 例：`backstop` **194** ✗（以误判为主 ✓
    = 全部降级的 **55%** ✓）、`later_segment` 71 ✓、`use_shape` 58 ✓、`no_segment` **25**（待查 ✗）、`station_arg` 2 ✓、`visitor` **0** ✓。
    ⇒ **真正卡住收益的是保险 B 的误判** ✗；并**自我更正** ✓：上一条把照妖镜探针未响归因于“保险 A 先拦下”**无证据** ✗
    （A 在本语料的降级数为 **0** ✓）⇒ 探针“未响”**仍未解释** ✗，正确配方 = 在探针上直接看 `reason=` ✓（不再猜 ✓）。
  * **剩余** ✗：**保险 B 取舍 / 隔离探针** ✓（需“每条指令都能被 visitor 分类”的函数 ✗；保险 B 用户已裁定 = **保留宽版** ✓）。
  * **C3 = 投递三档阶梯** ✓：原提案（删单一消费者直投快路 ✓）**已裁定不做** ✗（那正是设计要保留的省略层 ✗）；
    改做的 **三档阶梯** ✓ **已落地 ✓（2026-09-19 ✓）**：直投 ✓ / **栈槽**（入口区 `alloc` ✓，判据 = 读全在
    同一次运行内 ✓）/ 帧槽（跨挂起 ✓）。度量 ✓：矩阵 `frame_bytes` **8932 → 8876** ✓、`actor_insts` 不变 ✓；
    证据 ✓：Debug **488/488** ✓ + ReleaseFast **488/488** ✓ + 钉子 ✓；残留 = **无测试级 tripwire** ✗。
    详 `docs/sessions/2026-09-19-delivery-ladder-landing.md` ✓。
  * **待拍板与待办（2026-09-18 第八轮 ✓）**：
    * **待你拍板 ✗**：保险 B 三选一 —— ① **保留宽版（推荐 ✓，构造上安全 ✓）**，代价 = **194/368** 局部留在帧里 ✗；
      ② 收窄到“仅更晚段”（收益**未测** ✗；同段逃逸那半失去兜底 ✗）；③ 把 visitor 的引用覆盖做成**可证** ✓（侦察下来**未见廉价做法** ✗）。
    * **推荐先做 ✓**：**参数按需** ✓ —— 用户参数目前**一律进帧** ✗（`z_lower.zig:2364` “user params live in the frame” ✓），
      而矩阵每例平均 57 字节主要来自 **params + pc + 子联合体 + spill 槽** ✓ ⇒ 同一条“同段即不占槽”判据套到参数上 ✓，
      预期收益大于局部 ✓（**待实测** ✗）；量尺已就位 ✓（`ZIG_CO_ZFLAGS="--debug-log z_lower"` + 计行 ✓）。
    * **待查** ✗：`no_segment` 那 **25** 个局部（隐缺口 or 冗余保守 ✗）；照妖镜探针**未响的真因** ✓
      （正确配方 = 在探针上打开 `reason=` 直接看 ✓，不再猜 ✓）。
    * **新观察（2026-09-18 傍晚 ✓，用户报告 ✓）**：Sema 报错时**总是**附带
      `TODO (LLVM): z_call marker reached codegen (z_lower NYI)` ✗ —— 属**下游症状** ✓（同函数 Sema 错误未清完前 ✗
      不得当独立缺口 ✗）；**已查清链条** ✓：Zig 逐函数分析（无全局刹车 ✗）⇒ 失败的 z_fn 不走钩子 ✓ ⇒
      `@spawn` 的内部 `.z_call` 使调用者成功分析 ✓ ⇒ `expandSpawn` 按契约跳过展不开的标记（“residue -> codegen TODO，
      baseline behavior”）✓ ⇒ 后端报 TODO ✓；**但“具体哪一步没关上”仍未证实** ✗（曾写过“task 类型未登记” ✗，
      读 `funcCommon` 后**自我推翻** ✗：登记在声明期 ✓、早于体分析 ✓）⇒ 缺的仪器 = 让 `expandSpawnOne` 报出失败那一步 ✓；
      **新发现的护栏缺口** ✗：明文函数那条路径**没有残留标记检查** ✓（`assertLowered` 只在两条平坦 lowering 成功路径被调 ✓）
      ⇒ 可加固项 ✓。**已全部落地 ✓（2026-09-18 夜 ✓，用户批“1→2→3” ✓）**：① `expandSpawnOne` 的 **34 处**静默拒绝
      改为 `spawnSkip("<条件原文>")` ✓ ⇒ 实测日志 `spawn skip: pt.ensureFuncBodyUpToDate(interned_index)` ✓
      ⇒ **确定拒绝步骤 = “子函数体分析失败”** ✓（依赖**确实被等待** ✓，只是在 lowering 阶段等 ✓，其失败不会让调用者体分析失败 ✗）；
      ② 明文函数路径加 `countZMarkers` 残留报告 ✓（`marker residue: func=… markers=…` ✓，优雅报告不 panic ✓）；
      ③ 后端 7 处 z 标记消息改为“the z pass left it behind (usually a consequence of an earlier error)” ✓
      （**不选抑制** ✗：抑制会把真缺陷藏在无关错误后面 ✗）。验收：tests **483/483** ✓、矩阵 **156/156** ✓、reject **42/42** ✓。
      证据与教训（`@src().line` 在 `inline fn` 里取的是助手自己的行 ✗）见
      `docs/sessions/2026-09-18-sema-error-double-report.md` §7-§9 ✓。
  * **并发卫生修复已落地 ✓（2026-09-18 傍晚 ✓，用户批准 ✓）**：`expandSpawnOne` 等 callee 的那段修两处 ✗ ——
    ① 失败路径不再**泄漏** `z_expand_active` 守卫条目 ✓（原 `catch return` 绕过了 `swapRemove` ✓）；
    ② 等完**立刻重新持锁** ✓（原 `defer lock()` 与开头 `defer unlock()` 在离开时 LIFO ✓ ⇒ 整个尾巴其实无锁 ✗）；
    成功路径语义不变 ✓。验收：tests **483/483** ✓、矩阵 **156/156** ✓、reject **42/42** ✓。
  * **本会话交接文档** ✓：`docs/sessions/2026-09-18-handoff-evening.md` ✓（含提交链、水线、待办优先级、机制知识增量、踩坑清单、常用命令 ✓）。
* **帧字节分解与 `no_segment` 结项（2026-09-18 夜 ✓，家里机器 ✓）**：新增帧字节分解诊断 ✓
  （`flat cfg frame bytes: pc=… params=… vars=… child=… carriers=… spill=… total=…` ✓）
  + 工具 `work/tools/frame-bytes-census.py` ✓ ⇒ 全量 483 例（**480** 例有帧 ✓、**859** 帧 ✓）：
  **vars 30.1% ✓、pc 24.3% ✓、child 20.6% ✓、params 18.1% ✓、spill 6.8% ✓、carriers 0 ✓**，
  每帧均值 **17.3 字节** ✓（padding 0.9 ✓）⇒ 帧内剩余可动空间 ≈ **保险 B 误判那一项（194 个局部 ✓、约 11% ✓）**；
  `spill` 已近地板 ✓、`pc`/`child` 结构性不可动 ✓（pc 缩宽也仍占同一 8 字节字 ✗；child 本就只有一个共享槽 ✓）。
  **另**：**“参数按需”经读码反证站不住** ✗ —— 参槽由调用者在**调用者帧内的子帧区**按 `1+arg_pos` 硬编码写入 ✓
  （`z_lower.zig:72` 原话“param/spill slots always derive as 1+idx” ✓）、callee 从同址 load ✓，
  且 ABI 刻意丢弃 user args ✓ ⇒ 删槽 = 调用者写进下一字段 = **静默错值** ✗；不改 ABI 则无替代通道 ✗
  ⇒ 建议关闭并重述 ✓（详见 `docs/sessions/2026-09-18-frame-bytes-and-no-segment.md` §2 ✓）。
  **`no_segment` 25 个已结项** ✅：当场点名后实测**全部**为 `side=user tag=store member=0` ✓
  ⇒ 触发者是 pass **自己合成的替身 store** ✓（不属于任何受查体 ✓，见 `appendWithReads` 契约 ✓）
  ⇒ **不是走查漏覆盖** ✗，且这类 store 本就是跨挂起停放 ✓ ⇒ 局部留在帧里**是对的** ✓（不是错失优化 ✗）；
  仅保留该诊断 ✓（数量若显著增长 ⇒ 说明出现新的替身形状 ✓ 值得回看）。
  **本机水线复验** ✓：tests **483/483** Debug ✓ + **483/483** ReleaseFast ✓、reject **42/42** ✓ + 三关 ✓、矩阵 **156/156** ✓。
* **照妖镜探针真因结项（2026-09-20 ✓）** ✅：按既定配方直接看 `reason=` ✓（`ZIG_CO_ZFLAGS="--debug-log z_lower"` ✓）
  ⇒ 基线 `reason=backstop` ✓；把字节扫描那一步临时停掉（故障注入 ✓，已回退并重建 ✓、指纹与落地版逐字节一致 ✓）
  ⇒ 变成 **`reason=later_segment`** ✓、`stack_resident` 仍 0 ✓、帧字节不变 ✓ ⇒ **该局部本就必需进帧** ✓
  （visitor 看见了引用 ✓、引用落在挂起之后 ✓），既非保险 A ✗ 亦非判据缺口 ✗ ⇒ “未响”完整解释 ✓。
  **口径更正** ✗：`reason=` 只报扫描顺序**第一条**命中 ✓ ⇒ **`backstop` 194 ≠ 可回收局部 194** ✗（巧合会抢先 ✓）；
  后续 = “第二条理由”普查 ✓（未做 ✗，路线图 §17.12 ✓）。详 `docs/sessions/2026-09-18-c1-alloc-census.md` §7 ✓。
* **“第二条理由”普查完成 + 两条结论（2026-09-20 ✓）** ✅：369 条降级 ✓ ⇒ `backstop` 214 里 **185 条另有真规则** ✗
  （收窄字节扫描省不下一条 ✓）、剩 **29 条全为巧合** ✓（24 条落在 offset=8 = `Air.Inst.Data` 成员之外 ✓ = 隐藏安全 tag ✓）
  ⇒ **visitor 无缺口** ✓、**帧最小化可收尾** ✓（census §8 ✓）。
  **新缺陷** ✗（防御性 ✓ 非错值 ✗）：字节扫描**可读长度随构建模式变** ✓（安全构建加隐藏 tag ✓、
  非安全构建 `@sizeOf(Data) == 8` ✓，`Air.zig:1286-1293` ✓）⇒ **Debug 与 ReleaseFast 帧布局分叉** ✗；
  **修法已备** ✓ = 扫描**钳到前 8 字节** ✓（可证不丢真引用 ✓）；**已落地** ✅（用户 2026-09-20 裁定 ✓，`b5038dfd` ✓）：
  offset≥8 归零 ✓、两模式可达字节集合相同 ✓、`backstop` 214→115 ✓（`later_segment` 70→152 ✓ = 真规则露出 ✓）、
  留栈 18→21 ✓；预测的“24 条回留栈”实测**仅 3 条** ✗（其余改由载荷内巧合降级 ✓）⇒ 巧合税不能靠钳位免除 ✗；
  metrics 不变 ✓ ⇒ 基线无需重记 ✓。详 census §8.4 ✓。
* **raw-word 兜底审计（2026-09-20 ✓）** ✗：查实它**结构上不可能**命中真引用 ✓（`Air.Inst.Ref` 的指令引用**带 bit31** ✓
  `Air.zig:995-1008` ✓，而扫描的针是**裸下标** ✗）⇒ **零防护 + 纯成本** ✗（巧合税 ✓ / 读未定义字节 ✓ / 构建模式分叉 ✓）。
  已给出**干净替代方案** ✓：`tag → Air.Inst.Data 成员` 声明 + **穷尽 switch** + **反射枚举槽位** ✓ ⇒ 漏槽从“靠人”
  变成“靠类型” ✓，只读声明字段 ⇒ 另两条一并消失 ✓；**删扫描与其钳位** ✓，保险改由架构提供 ✓。
  档 = `docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` ✓；**已拍板 ✅**（2026-09-20 用户 ✓）：按方案实施 ✓，
  含 use-index ✓ + debug 交叉断言 ✓（不做生产用第二意见 ✗）；**接受 metrics 基线重记** ✓（预期变小 = 收益 ✓）。
  **夜进展** ✓：**步骤① 已落地** ✓（槽位反射推导 ✓，三轴 Δ0 ✓）；**步骤② 被 `net-poll-multi` 反例阻断** ✗ ——
  兜底曾以**巧合**（`dbg_stmt` 行号 ✓）托住 `alloc=6` ✓，删掉后运行期错值 ✗ ⇒ **顺序反转** ✓：
  先加 diagnostic typed 检查（`Air.Inst.Ref.toRef(idx)` ✓）定位“漏引用 / 漏规则” ✓，补真规则 + 加钉子 ✓，**然后**退役 ✓。
  交接档 = `docs/sessions/2026-09-20-backstop-retirement-handoff.md` ✓；census **§9** ✓ 已更正“纯成本”结论 ✗。
  **收口复核 ✓（2026-09-22 ✓）**：步骤② **早已落地** ✓（`12d7ad90` ✓ `retire the raw-word demotion backstop` ✓，
  净 **−38 行** ✓；档 `docs/sessions/2026-09-20-loop-carried-liveness-landing.md` §5 ✓）⇒ 删兜底后全量仍绿 ✓
  = 巧合**从未承重** ✓，且帧字节**反降** ✓（组和 12.0 → 11.8 ✓、`locals` 4.0 → 3.8 ✓）；
  承住 `alloc=6` 那类形状的真规则 = **`loop_carried`** ✓（经 `air_extra` 交给子任务那一类 = **`station_arg`** ✓）；
  本机帧账复核 ✓（`run-tests-0922-111445` ✓）：降级理由只有五档 ✓ `later_segment` 163/94 ✓ `loop_carried` 97/59 ✓
  `use_shape` 73/60 ✓ `no_segment` 26/24 ✓ `station_arg` 2/2 ✓ ⇒ **`backstop` 桶 = 0** ✓、`missed_ref` = 0 ✓；
  代码残留 = 裸下标扫描与其钳位**已无** ✓（`air_data_payload_bytes` 保留 ✓，现由 typed 探针 `flatCfgDataHoldsRef` ✓
  与前置位图 `flatCfgScanUnreportedRefs` ✓ 共用 ✓）⇒ 唯一残迹是 `flatCfgAllocStaysOnStack` 里一句把该扫描
  说成活的注释 ✗，已随本轮更正 ✓；剩余 ✗：use-index 提速（收益未测 ✓，非正确性 ✓）；debug 交叉断言 ✓
  已由**前置位图 + 差分审计** ✓ 取代且更强 ✓。
  **use-index 测量结论 ✓（2026-09-22 ✓）**：**量过且不值** ✗ —— 临时探针（`flatCfgWalkUser` 计数器 ✓ +
  每函数一行 `log.debug` ✓，行为中立 ✓、用完**逐字节回退** ✓ 指纹回 `42bcac34…` ✓）实测全语料：
  **895 函数 / 走查调用 199,307 / 指令 55,891 / 比值 3.57** ✓（p50 **0.85** ✓、p90 4.07 ✓、p99 11.09 ✓、
  max **69.87** ✗ = 单函数 29,904 调用 / 428 指令 ✗）⇒ 绝对量级 ≈ 400 调用/用例 ≈ **数十毫秒/整轮** ✗
  （整轮编译数十秒 ✓）⇒ 不值得为它改**决策路径** ✓；`895` ✓ 与 `55,891` ✓ 两个数字与帧账 / 差分审计
  **互相印证** ✓；尾部那例（70× ✗）记为**将来**信号 ✓（若出现超大函数，索引仍可作备选 ✓）；
  读数已入 `docs/zpass-perf-baseline.md` §2.5 ✓。
* **成本账与 ROI（2026-09-18 第七轮 ✓）**：全文见 `docs/sessions/2026-09-18-task-frame-layout-and-roi.md` ✓。
  * **Task 头 = 24 B（常见）+ `state` 载荷** ✓（`meta`/`canceling`1/`state`1+载荷/`entry`8/`frame_off`8 ✓，含 6 B 填充 ✗）
    ⇒ **不可压缩** ✗（重排省不到 ✓；去 `frame_off` 需“帧对齐有上界” ✗，与任意 `align(N)` 冲突 ✗）。
  * **Frame 均值 17.3 B** ✓ ⇒ 剩余可动 ≈ **1.9 B/任务** ✗（仅保险 B 误判那一项 ✓）
    ⇒ **建议帧最小化收尾** ✓。
  * **帧 padding 地板实测 ✓（2026-09-22 ✓）**：帧表把 padding 记成**一个数** ✗（3.3/帧 ✗）⇒ 新仪器把它拆成三档 ✓
    （`params` 1.6/49.0% ✗ ← 1 字节 `pc` 槽之后的过渡对齐 ✓、`locals` 0.9/27.0% ✓、`tail` 0.4/10.9% ✓）✓，
    并按**每帧自身对齐**算出"免费重排也去不掉的地板" ✓ ⇒ 地板 = **2460 B（2.7/帧）** ✓、
    **可回收 = 518 B（0.6/帧 = 实测 padding 的 17.4%）** ✓ ⇒ 均帧 15.2 → 14.6 ≈ **−4%** ✗ ——
    与"padding 全清 = −22%" ✗ 相差甚远 ✓；而且 `pc` 必须留在 field 0 ✓（dispatch 与单测依赖 ✓）、组秩不变量 ✓
    ⇒ 真实可回收**还更少** ✗ ⇒ **帧版式重设计不值当** ✗（这是"先测量再决策"的直接结论 ✓）。
    口径 ✓：地板 = 内容按每帧 `abiAlignment` 取整 ✓（假设自由重排 ⇒ **上限** ✓，非承诺 ✗）；census 自校验 = 地板 ≤ 实测 padding ✓。
  * **“参数按需”正式关闭** ✓（用户 2026-09-18 确认 ✓）：其论据 = **caller 无法知道 callee 内部是否跨挂起地使用参数** ✓
    ⇒ 必须交出全部参数 ✓，否则函数语义不完整 ✗ ⇒ 不给槽就无传递通道 ✗（死结 ✓）。
  * **A3（`@shuffle`/`@splat`）已不再是 NYI，且现在无剩余边界** ✗⇒✅✓：`tests/vector-shuffle-splat.zig` 双模式全绿 ✓；
    旧说法“const 绑定 `@shuffle` 在扫描期无法推断类型”**已作废** ✗ —— 探针（去掉 `_ = &w;`）**PASS（40 ✓）**，
    `Air.typeOfIndex` 对 `shuffle_one`/`shuffle_two` 直接回答 `ty_pl.ty` ✓（`Air.zig:1700-1701` ✓）
    ⇒ 已转正为新钉 `tests/shuffle-const-bound.zig` ✓（tests **484/484** Debug ✓）。
    历史禁令保留 ✓：**不得只放行 tag 而不落下行** ✗（早年静默错码源于改名前的 `shuffle` tag ✓）。
  * ⚠️ **纪律自警（2026-09-18 夜 ✗）**：新增 1 个用例却跑了**全量** ✗ ⇒ 违反 `docs/conventions.md:82`
    （“单用例改动用 keyword 子集即可 ✓，全量只留给机制改动收口 ✓”）⇒ 已在 `conventions.md` 就地补严 ✓；
    报数口径 = **上一轮全量 + 本轮 keyword 子集** ✓。
  * **新记账（未实施 ✓）**：`FrameLayout.appendCarriers` 及 `carrierBase`/`carrierFrame`/`carrierTask`/
    `carrierResult` **无任何调用点** ✓ ⇒ `carriers` 组从不被追加 ✓（普查中恒为 0 ✓）；
    可清连带：`has_carriers` ✓、`spillBase()` 回退支 ✓、rank 5→4 ✓、`z_lower.zig:1151` 陈旧注释 ✗。
* **代码卫生清理已落地 ✓（2026-09-18 夜 ✓，`74f73625` + `ed3f5221` ✓，净 −58 行 ✓）**：
  `carriers` 组**整组删除** ✓（`appendCarriers` + 四个 `carrier*` 访问器 + `carrier_start`/`has_carriers` ✓
  + 无调用点的 `spillBase` ✓ + rank 5→4 ✓），并修掉三处因它陈旧的注释 ✓（`:122`/`:486`/`:1151` ✓）、
  `ztask.zig` 头部的陈旧分配公式 ✗⇒`frame_off(f) + frame_size(f)` ✓、帧字节日志列由 6 收成 5 ✓（工具同步 ✓）、
  `dead-decl-scan.py` 补登**第二盲区** ✓（**不进容器** ⇒ struct 方法看不见 ✓ —— 这正是 `carrierTask` 等一直隐形的原因 ✗）。
  另：**帧布局顺序已写成注释** ✓（`pc` 必须 0 ✓、`params` 必须 `1..n` ✓ 因站点位置算术 ✓；
  其余组靠记录索引 ⇒ 顺序自由 ✓，只跟随生产者完成顺序 ✓；pass 自己的 parking 槽放最后 ✓）。
  水线：tests **484/484** Debug ✓、reject **42/42** ✓ + 三关 ✓、矩阵 **156/156** ✓。
* **压缩前状态档** ✓：`docs/sessions/2026-09-18-handoff-night.md` ✓（状态/提交链/结论/待拍板/待办/坑/恢复清单 ✓）。
* **帧最小化结项 + 最终版式（用户裁定 ✓，2026-09-18 夜 ✓）**：
  * **Task 头**：`frame_off` 收窄 `usize→u32` ✓ + 新增 `alloc_size: u32` ✓（**Zig 的 `free` 收 slice ⇒ 需长度** ✓，
    与 C 的 `free(void*)` 不同 ✓）；两 u32 占满原先 8 B ⇒ **总数仍 24 B** ✓、尾填充归零 ✓；
    超 u32 的帧在 spawn 站**当场拒绝** ✓（非运行期截断 ✗）；释放**对齐**仍不可由头推出 ✓（后续可选伴生释放函数 ✓）。
  * **帧版式**：`{pc, params, locals, spills, child}` ✓（用户裁定 ✓）；`pc`=0 / `params`=`1..n` 被站点位置算术钉住 ✗，
    其余组靠记录索引 ⇒ 顺序自由 ✓；**换序零尺寸影响** ✓（同子集换序前后逐项一致 ✓）。
  * **用词统一**：`vars`→`locals` ✓、`spill-like`→`spills` ✓（与 spec 帧字段名 ✓ / 架构档 ✓ 一致；
    `spills` 亦 LLVM/GCC 正统词 ✓）；`promote` 是 spec 的**规则概念名** ✗ 非组名 ✓。
  * 水线 ✓：Debug **484/484** ✓ + ReleaseFast **484/484** ✓、reject 42/42 ✓ + 三关 ✓、矩阵 156/156 ✓。
  * 详细 ✓：`docs/sessions/2026-09-18-frame-minimization-closeout.md` ✓。
* **Task 头命名/版式再收口（用户裁定 ✓，2026-09-18 深夜 ✓）**：
  * 字段 `meta` → **`ctx`** ✓（用户判词：`meta`/“元数据”空洞 ✗，`ctx` 直陈其义 ✓；连写 `ctx` ✓）；
    模板参数 `Meta` → `UserData` → `Context` ✓；`ztask.zig` 去掉硬编码“index N” ✗。
  * 字段序改 `{ctx, entry, frame_off, alloc_size, state, canceling}` ✓；`z_task_field_*` 同步 ✓
    （entry:1 / frame_off:2 / alloc_size:3 / state:4 / canceling:5 ✓）、守卫改比最高保留索引 ✓、
    **`[2]` 字面量 → `z_task_field_state`** ✓（去漂移隐患 ✓）。
  * ⚠️ **实测发现（重要 ✓）**：Zig 的 auto layout **不按声明序落位** ✗（`entry` 声明第 2 位却落 @0 ✓；
    零尺寸 `ctx` 与 `state` 同 @16 ✓）⇒ 声明序**不是** ABI 声明 ✗。
  * **核查结论：zpass 无隐式 offset 依赖** ✓ —— Sema/pass 一律按**声明索引**取字段指针 ✓；帧起点由
    `abiSizeSema` 算得并**写进头**（驱动侧读回 ✓，不重算 ✓）；唯一字节算术 `task_bytes + frame_off` ✓。
    真正危险 = **索引漂移** ✗（改声明序忘改常量 ✓）⇒ 靠**行为套件** + pass 形状检查 ✓。
  * 钉子 `tests/task-head-layout.zig` ✓ 只钉**预算**（`@sizeOf`=24 ✓ / `@alignOf`=8 ✓），**不钉偏移** ✗
    （钉偏移 = 钉编译器决定 ✗）；该钉子已当场点名一次错误推算 ✓ ⇒ 价值已证 ✓。
  * **已实施 ✓（2026-09-18 深夜 ✓，见本档末条 ✓）**：① 字段形状检查 ✓（`entry` 指针 / `frame_off`·`alloc_size` u32 /
    `state` tagged union / `canceling` bool ✓）；② `struct_field_ptr_index_2/3` 字面量 ✗ ⇒ 已换成 `z_state_resuming`/
    `z_state_done` ✓（改走 `appendFieldPtr` ✓，与其余字段指针同一条路 ✓）。
* **上游 API 调查（用户提问 ✓，2026-09-18 深夜 ✓）：能不能按“字段名”访问？**
  * **AIR 层：不能** ✗ —— AIR 刻意是**索引制** ✓：`struct_field_ptr` 的 payload 就是 `StructField`（索引 + 结果类型 ✓），
    外加 `struct_field_ptr_index_0..3` 快捷 tag ✓；`Air.zig` 的文档原话：“Given a pointer to a struct or union and a
    field index” ✓。名字在**进入 AIR 之前**就被 Sema 解析完毕 ✓。
  * **InternPool 层：能** ✓✓ —— 两个都 **pub** ✓：
    `InternPool.LoadedStructType.nameIndex(ip, name) ?u32` ✓（`:3714` ✓，名字→索引 ✓）与
    `LoadedStructType.fieldName(s, ip, i) OptionalNullTerminatedString` ✓（`:3748` ✓，索引→名字 ✓）；
    union 侧同理（`loadTagType(ip).nameIndex(...)` ✓）。Sema 的 `structFieldIndex`（`:37546` ✓）只是它的
    **带诊断包装** ✗（且是私有 ✓，还需要 `Block` + `LazySrcLoc` ✗）⇒ 不适合 pass 直接用 ✗。
  * ⇒ **可行修法（推荐 ✓）**：pass 在合成时按**字段名**解析索引 ✓ —— 用 **纯扫描**（`fieldName(i)` 与
    `"frame_off"` 等字节比较 ✓）而**不用** `getOrPutString`+`nameIndex` ✗，因为前者**不改 InternPool** ✓
    （后者会 intern 字符串 ✗，可能把合成 scope 变成 impure ✗ ⇒ 碰 borrow 审计 ✓）；字段名/类型一次解析 ✓、
    解析失败就**响亮失败** ✓（`spawnSkip` ✓）⇒ **索引漂移危害消失** ✓（名字成为契约 ✓，改名不再静默 ✗）。
    同一手法可一并收掉待办 ② 的 `struct_field_ptr_index_2/3` ✗（换成 `resuming`/`done` 名字解析 ✓）。
  * **成本** ✓：z_lower 内一个小助手 ✓ + 约 10 处常量改用助手 ✓ + 双模式全量 ✓（约 20 分钟 ✓）+ 档更新 ✓。
    用户提的**保底方案** ✓（保留 index ✓ + 两侧注释 ✓ + 形状检查 ✓）也能接受 ✓，但只“体检”不“预防” ✗。
  * **已实施 ✓（2026-09-18 深夜 ✓）**：新助手 `structFieldIndexByName`/`variantIndexByName` ✓（**纯扫描 + 字节比较** ✓，
    不 intern ✓）+ `TaskHead` / `TaskHead.resolve` ✓ —— 按名解析 5 个保留字段 ✓、与 `z_task_field_*` 常量比对 ✓、
    校验类型形状 ✓、并证明 state union 的**变体序**与 `z_state_*` 一致 ✓；三处入口调用 ✓：
    `decodeDriveChain` ✓、`expandSpawnOne` ✓、`flatCfgEmitPlan` 的 actor 入口 ✓（**root actor 没有 spawn 站** ✓
    ⇒ 必须在这里补 ✓）。失败一律**响亮** ✓（decline ⇒ 无旧路可退 ⇒ 编译错 ✓）。
  * **钉子实测 ✓（项目纪律 ✓）**：故意把 `z_task_field_frame_off` 由 2 改成 1 ✗ ⇒ `task` 关键词子集 **14/15 立刻编译错** ✓，
    且诊断日志抓到 **`flat cfg decline step=task-head`** ✓ ⇒ 排除“报错来自 AIR 类型失配”的混淆 ✓；
    回退后 build 直接复用同一产物 ✓（指纹回到 `92c24f55…` ✓）。
  * **水线 ✓**：全量 Debug **485/485** ✓（改 `z_lower.zig` 时同一二进制也跑过 ReleaseFast **485/485** ✓）、
    reject **42/42** ✓ + 四关 ✓（annotation ✓ / `gaps=0` ✓ / audit 0 ✓ / 锁步 ✓）、矩阵 **156/156** ✓；
    之后 `ztask.zig` 只加注释 ⇒ 重建（`2418a683…` ✓）+ 全量 Debug 复跑 **485/485** ✓。
  * **两侧注释 ✓（用户建议 ✓）**：`z_lower.zig` 常量块 ✓ + `lib/std/ztask.zig` 头部（契约说明 ✓：按名寻址 ✓、
    改名/换序必须同步 ✓、auto layout 仍自由 ✓、预算钉子 ✓）。
* **用户裁定（2026-09-18 深夜 ✓）：源语声明钩子 `ztask_meta` → `ztask_traits`** ✓
  * 理由 ✓：`traits` 取 **C++ traits-class 义** ✓（**只有类型/常量、无行为** ✓），且标准里有对口物
    `std::coroutine_traits` ✓（协程的**定制点** ✓，产出 per-coroutine 的用户类型 ✓）；用户判 `meta`/“元数据”空洞 ✗。
  * **文档定调（必须写 ✗）**：此处 `traits` = C++ traits-class 义 ✓，**不是** Rust trait（不期待方法 ✓）。
  * 现状映射 ✓：`ztask_traits` 的**结构体本体** → 头部 `ctx` 字段 ✓（模板参数 = `Context` ✓）；
    成员 `ResultType` ✓ / `ResumeArg` ✓ 名称保持 ✓。
  * 实施要点 ✓（下次做 ✓）：
    1. 机械改名走 **`work/tools/rename-identifiers.py`** ✓（禁 `sed -i` ✗）；声明点 **498 个文件** ✗
       （`tests/` / `tests-reject/` / `tests-probe/` / `tests-bug/` 都有 ✓）；
    2. **查找点仅 `Sema.zig:7104`** ✓（`ip.getOrPutString(gpa, pt.tid, "ztask_meta", ...)` ✓ ⇒ 改字符串 ✓）；
    3. 档清扫 ✓：`ztask.zig` 头注 ✓、`docs/zpass-final.md` ✓、`docs/sessions/2026-09-04-z-semantics-spec.md` ✓
       及其它会话档 ✓（当前口径档直接改 ✓，历史档加注 ✓）；
    4. 验收 ✓：**双模式全量**（`tests/` ✓）+ reject 42 ✓ + 三关 ✓ + 矩阵 156 ✓。
  * **已落地 ✓（2026-09-18 深夜 ✓）**：`tests/` + `tests-reject/` **499 用例文件** ✓ + `work/zig-src/lib/std/ztask.zig`（6 处 ✓）
    + `work/zig-src/src/Sema.zig`（关键字字符串 + 注释 ✓）+ **两个工具** ✓（`gen-shape-matrix.py` 的模板 ✗ 不改会让
    矩阵源全废 ✓、`check-spawn-meta.py` 文档串 ✓）+ 现行档 ✓（`zpass-final.md` ✓、`zpass-test-migration.md` ✓（已于
    2026-09-19 随手归档到 `docs/archive/2026-09-10-test-migration.md` ✓）、
    `discussions/2026-09-14-unified-frame-and-lowering.md` ✓、本档 ✓）；**历史档 10 个保留旧名** ✗（如实记录当时状态 ✓，不再改 ✗）。
    全部走 `rename-identifiers.py` ✓（逐文件 ✓，含 `--allow-undeclared` ✓；**未用 `sed -i`** ✓）。
  * ⚠️ **清点方法教训 ✓（本轮踩中 ✓）**：`git grep` **只覆盖 tracked 文件** ✗ ⇒ 漏掉了 gitignore 的**生成物**
    `tests-gen/**`（每个用例源文件里都硬编码了旧声明 ✗）⇒ 首轮矩阵 **156 例全红** ✓。症状很值钱 ✓：
    `@spawn target must return ResultType 'void'` ✓ —— 因为 Sema 按**新名**查找落空 ⇒ **静默回落默认值**（`ResultType = void` ✗），
    也就是说“名字打错”不会报错而是静默降级 ✗✗（与 `ztask_traits` 缺省的正常场景同形 ✓）。
    修法 = 重新生成（`python3 work/tools/gen-shape-matrix.py gen` ✓）⇒ 矩阵 156/156 ✓。
    **此后清点重命名影响面一律用文件系统级 grep** ✓（`grep -rl --exclude-dir=.git …` ✓）。
  * **验收 ✓**：全量 Debug **485/485** ✓、reject **42/42** + 四关 ✓、矩阵 **156/156** ✓（重建后二进制 `34176474…` ✓）。
* **术语表锚点核对工具落地 ✓（2026-09-18 深夜 ✓）**：新增 `work/tools/check-glossary-anchors.py` ✓ —— 抽出
  `docs/zpass-glossary.md` 里所有反引号 token ✓，剔除决策/切片编号（C1/L2d ✓）与 DSL 记号（R_cond ✓），
  对 5 个源文件（`z_lower.zig`/`Zcu.zig`/`Air.zig`/`Sema.zig`/`lib/std/ztask.zig` ✓）按词边界核对 ✓，
  **空则 rc=0、有 stale 则 rc=1** ✓（docstring 已写四条盲区 ✓，与 `dead-decl-scan.py` 同规 ✓）。
  **首轮实测：anchors=97 / stale=24** ✗ —— 全是本周及更早重构的沉积 ✗（`plant` 旧路 4 个 ✓、loop-fast 2 个 ✓、
  comp 装配期的 join/sink/rsel/cont/done/exit 标号 6 个 ✓、改名类 9 个（`frame_ty_of`/`frame_types`/
  `zEarlyExitOf`/`resume_id_of`/`segAt`/`spillSlot`/`spill_edges`/`zDropFrameKeys`/`zYieldMatOf` ✓）、
  以及**故意保留**的 `ztask_meta`（本轮改名史 ✓ ⇒ 应加白名单 ✓））。
  **下一步（未做 ✗，深夜不仓促改表 ✓以免引入新错误陈述 ✗）**：逐条换到现名 ✓（已知映射：`z_frame_ty_of` /
  `z_fn_task_types` ✓、`FrameLayout.appendSpill` / `flatCfgSpillAnalyze` ✓、`earlyRetOf` ✓、
  `FlatPlan` / `done_id` / `yield_id` / `plan.cont_label` ✓；plant 与 loop-fast 标为**已退役** ✓），
  完成后重跑本工具 ⇒ 归零即可升格为**门** ✓。
* **杂项批次（2026-09-19 凌晨 ✓）**：
  * **F2 已闭环 ✓（实测 ✓）**：leaf 形状（有 `@yield`、无 `z_call`）里用 `@task()` 现在**有 3 个通过用例** ✓
    （`tests/cancel-basic.zig` ✓、`tests/cancel-idempotent.zig` ✓、`tests/zfn-erru-cancel.zig` ✓ ⇒ 都在 485/485 里 ✓）
    ⇒ 无需探针、也无需补测 ✓（“leaf 内 `@task()` 干净拒”已成历史 ✓）。
  * **F5 已闭环 ✓（实测 ✓）**：推断类型局部跨挂起**已在通过集** ✓（`tests/inferred-catch-cross-suspend.zig` ✓、
    `tests/inferred-zcall-cross-suspend.zig` ✓）⇒ 旧边界“显式类型能提升、推断类型拒”不再成立 ✓。
  * **F② 回退健康 ✓（实测 + 既有实证 ✓）**：`--debug-log z_lower` 跑完整矩阵 ⇒ **`flat cfg decline step=` 计 0** ✓
    （与上一轮普查一致 ✓ ⇒ 语料无 decline 面 ✓）；而“decline 后 marker 残留 ⇒ 转成编译错”这条**已被钉子实验直接证过** ✓
    （`z_task_field_frame_off=1` 时 14/15 用例报 `the z pass left it behind` ✓）⇒ 回退是**响亮**的 ✓，
    只是优先度低 ✓（无 decline 面 ✓）。附带证据 ✓：新检查在语料上**触发 0 次** ✓（`task-head` 0 ✓）；帧字节行 312 条 ✓（census 链仍通 ✓）。
  * **`dead-decl-scan.py` 改可达性（未做 ✗，给出设计 ✓）**：现版 = 名字计数 ✓ + 两盲区（名字 ≠ 可达性 ✓、不进容器 ✓）。
    可达性版需要：① 从 root/导出符号出发走**语义已建好的声明图** ✓（非文本 ✗）；② 把 struct 方法/字段算进容器 ✓（需解析类型 ✓）。
    判断 ✓：**收益有限** ✗（删死码的现行判据“编译器是判据”+ 实测删除 ✓ 已够用 ✓）⇒ 建议保持现状 ✓ 并在 docstring 里明确它是启发式 ✓
    （已写明 ✓）；除非将来出现“删了没人发现”的真实案例 ✓，否则不动 ✓。
  * **`Zir.Inst.Tag` 纳入缓存键（未做 ✗，分析改向 ✓）**：**改 `Zir.Header` 是错的层** ✗ —— 缓存文件格式一变 ✗，
    旧文件仍在同一键下被**找到** ✗ ⇒ 会变成**构建报错** ✗（正是要避免的 ✗）；正确层是**缓存键** ✓（键变 ⇒ 干净 miss ✓）。
    而现行保护已够用 ✓：键含**编译器身份** ✓（运行器每次变更都打印 `cache isolation: compiler changed` ✓）+ `assertSafetyTagLayout()`
    偏移探针 ✓ ⇒ 本项应降为“增强”而非“修复” ✓。
    **⚠️ 更正（2026-09-19 ✓）**：原先挂靠的“**仍未结的真问题**（纯 tag 成员增量即崩 ✗）”**已结 ✓** ——
    根因 = `Data` 字段表与 `Data.FieldEnum` 成员表**失步** ✓（无标签联合的隐式安全标签靠 `data_tags[tag]` 重建 ✓，
    错位 ⇒ 越界标签 ⇒ 崩在 panic 文案格式化 ✓，原文案整条丢失 ✓）；三重防呆已落地 ✓
    （`Zir.zig` comptime 断言 ✓ + `Zcu.assertSafetyTagLayout` 运行期自检 ✓ + `check-zir-data-lockstep.py` 进门禁 ✓），
    详见 `docs/sessions/2026-09-17-zir-safety-tag-lockstep.md` ✓。残留 ✓ = 两个源内护栏的负路径未做故障注入 ✓。
  * 水线 ✓：Debug **485/485** ✓ + ReleaseFast **485/485** ✓、reject 42/42 ✓ + 三关 ✓、矩阵 156/156 ✓
    （全量 485 = 原 484 + 新钉 ✓）。

### 0.2 ✅ **已落地（2026-09-20 盘点核实 ✓）**：统一发射器（flat CFG）

* **分支** ✓：只剩 `master` ✓（远端已把各 WIP 分支合并；本地已合并分支已删 ✓）。
* **里程碑（2026-09-16 夜 ✓）**：**flat decline 普查归零 ✓** —— `flat cfg emit` **790** ✓、
  verifier 回滚 **0** ✓、`flat cfg decline` **0** ✓。`tests/` **451/451** Debug ✓ + **451/451 ReleaseFast** ✓；
  矩阵 **156/156** ✓；reject 37/37 ✓ + annotation OK ✓ + guard `gaps=0` ✓ + `audit 0 findings`（79 impure scopes ✓）✓；
  `tests-bug/` 5 ✓；`tests-probe/` 0 ✓。详细交接见 `docs/sessions/2026-09-16-handoff-evening.md` ✓。
* **现状（2026-09-17 晚 ✓ **cancel 排水落地 / 池子清零 ✓**）**：`z_call` 站点的 done 路现在**先查取消标志** ✓，
  取消时把**该站点当时存活的普通 defer** 拉到 cancel 臂上恰好执行一次 ✓，随后仍退休到 `.canceled` ✓（spec 5.5.4 ✓）。
  形态 = **AstGen 记链 → Sema 侧块分析一次并存成 `air_extra` 切片 → 平面发射器把该切片当一等 body 拼上** ✓
  （`ZDrainRange {off,len}` ✓、`CfgSurvey.Slot.drain_body` ✓、显式 `walk(drain_body_id)` ✓、`emitBody(drain_id, done_id)` ✓）；
  记录过却无人拼接 ⇒ `std.debug.panic` ✓。**`tests-bug/` 池子 = 0 ✓**（`cancel-defer-unwind` 毕业到
  `tests/cancel-defer-unwind.zig` ✓；item 17 已关闭 ✓）。**水线**：tests **459/459** ✓、矩阵 **156/156** ✓、
  reject 37/37 + `gaps=0` + `audit 0 findings` ✓ + `PASS: Data/FieldEnum in lockstep (25 fields, 25 members)` ✓；
  指纹 **`e045aaa5…`** ✓。**核实后修正的边界（2026-09-17 晚第二轮 ✓）**：`yield` 之后的尾巴**不是缺口** ✓ —— leaf 协作式、
  comp 强制回卷，**规格如此** ✓；loop/if/switch 内站点、loop 体作用域 defer、多级链（含错误联合链）**已被探针 pin 实测覆盖** ✓
  （`tests/cancel-{loop-station,switch-station,arm-station,scoped-defer,chain-cascade,chain-errunion}` ✓ 加
  `cancel-no-tail-effects` ✓ —— 后者断言：回卷确实发生 ✓、**callee 返回后任何代码不得执行** ✓、**不得读取未写入的 result** ✓）。
  **函数末 drain（阶段 3）暂无复现形状** ✓ ⇒ 待给定形状或关闭 ✓。
  **新发现（2026-09-17 晚 ✓）**：对**已终态**（`.done`）任务调 `@cancel` ⇒ **`reached unreachable code` 崩进程** ✗
  （复现 `tests-probe/cancel-driver-comp.zig` ✓；现场：`@spawn` 返回时任务已 `.done` ✓、`defer=1 tail=1` ✓）。
  根因定形 ✓：**actor 除了 `z_call` 没有挂起点** ✗ ⇒ 驱动型 comp（忙等 `@resume` 子任务 ✓）**从不挂起** ✓、
  在 spawn 的那次初始调用里就跑完 ✓ ⇒ “取消 vs 已完成”竞态（调度器常见 ✓）直接撞 `unreachable` ✗。
  **已裁定（2026-09-17 晚 ✓）**：终态（`.done`/`.canceled`）⇒ **no-op** ✓（友好 ✓，不追溯改判已完成的结果 ✓）；
  `.running`/`.resuming` ⇒ **断言（逻辑错误）** ✓ —— `@cancel` 本身是**驱动源** ✓，目标在 `.running` 说明该链
  **正在被驱动** ✓ ⇒ 再驱动 = **actor 重入** ✗。设计与展开代码见 `docs/sessions/2026-09-17-handoff-evening.md` §3 ✓。
  **已实现 ✅（2026-09-17 晚，家里机器 ✓）**：`z_lower.zig` 的 `expandCancelOne` 把原来的单一 `canceling` 测试
  扩成**终态门** ✓ —— 读 state 标签 ✓、`is_terminal = (tag == done or tag == canceled)` ✓；
  **终态** ⇒ 直接跳出（**不置 flag、不驱动、不改状态** ✓）；**`.yielded`** ⇒ 置 flag + 既有 drive ✓；
  `.running`/`.resuming` ⇒ 落到 drive 的既有守卫 ✓（照旧报“误用” ✓）。新增 writer 辅助 `appendBoolOr` ✓。
  **钉子 ✓**：`tests/cancel-after-done.zig` ✓（由 `tests-probe/cancel-driver-comp.zig` 转正 ✓；修前=进程 abort ✗、
  修后=不崩 + 状态仍 `.done` + flag 未置 ✓ + defer 不重跑 ✓）与 `tests/cancel-idempotent.zig` ✓
  （协作式 leaf：察觉 flag 后再挂一次 ✓ ⇒ 对“已置 flag 的挂起任务”二次 `@cancel` 不得重复驱动 ✓）；
  `tests-probe/` 因之**回到空** ✓。验收：tests **468/468** ✓、矩阵 156/156 ✓、reject 37/37 +
  `gaps=0` ✓ + `audit 0 findings` ✓ + lockstep ✓、bug 池空 ✓、probe 空 ✓。
  **经验（写给下一次合成 AIR 的人 ✓）**：**每个 `cond_br` 臂体必须以终结指令收尾** ✗ ——
  首次尝试删掉了臂尾的 `br` ✗ ⇒ 编译器在 `llvm.zig` `genBody` 的 `unreachable` 处崩 ✗
  （`genBody` 走到体末即认为形状非法 ✓）；且**同一个 `br` 索引不得被两个体复用** ✗ ⇒ 另建一条 ✓。
* **路线图（2026-09-17 晚 ✓）**：功能完整度现状与剩余工作已收口到 **`docs/zpass-roadmap.md`** ✓
  （A 待实现功能 ✓ / B 稳健性与小裁定 ✓ / C 按需 spill 等 ✓）；关键结论：**按需 spill（C1）与“非标量值跨挂起”（A2）
  是同一件事** ✓ ⇒ **性能阶段 ≈ 功能收尾阶段** ✓。
* **新增功能缺失（2026-09-18 ✓，用户判定 ✓）**：**`z_call` 的限定名 / 方法调用语法** ✗ ——
  `z_call ns.helper(v)` / `obj.method(v)`（callee 是 `.field_access` ✓）被**纯语法门**挡下 ✗
  （`AstGen.zig` 的 z_call 检查点无法区分限定名与方法 ✓）；今日绕法 = 先绑定 ✓；修法 = 门放行到
  Sema ✓（那里 `Callee.field` **已经**做 receiver 提升 ✓）。形状钉在 `tests-reject/rej-zcall-method-syntax.zig` ✓，
  设计记录见 `docs/zpass-roadmap.md` §8 ✓。
* **B2（函数末 drain）不可达性证明（2026-09-18 ✓，用户推导 + 探针实测 ✓）**：函数末那条排水
  今天**不可达** ✓ —— 故 B2 定位为**防御性加固**（对齐 spec §5.5.4“逐级 return .done” ✓），非 bug 修复 ✗。证明：
  ① flag 被置上的**唯一**途径 = 取消一个 `.yielded` 任务 ✓（`.running`/`.resuming` 为逻辑错误 ✓、终态为 no-op ✓，皆本轮语义 ✓）；
  ② comp 的**唯一**挂起来源是 `z_call` ✓（`@yield`×`z_call` 混用 = 编译错 ✓，AstGen 强制 ✓）⇒ **挂起中的 comp 必然停在某个站点** ✓；
  ③ 该站点的 done-road 就是它回卷路径上的一步 ✓，而关卡在 `emitStation` **无条件**发射 ✓；
  ④ **关卡是“切断”而非“继续”** ✓（排水后直接 `return .done` ✓）⇒ 过了关卡的 comp **走不到函数末** ✗。
  ⇒ 两者合起来：任何带 flag 的恢复流都会先撞上关卡 ✓ ⇒ **永远到不了函数末** ✓。leaf（含“根就是 leaf” ✓）不归本议题 ✓（协作式 ✓，defer 由正常返回路跑 ✓）。
  **失效条件（未来形状 ✓，一旦成立 B2 就从“冗余”变“必需” ✗）**：若出现“**某站点的完成路绕过关卡**”的形状 ✗
  （例如容器内联导致收敛点改道、或新增“非站点的挂起点” ✗），证明立即失效 ✓ ⇒ 那时必须补 B2 ✓。
  **现有零成本防御** ✓：接线契约 `z_drain_ranges` “记录了却无人拼接 ⇒ `std.debug.panic`” ✓ —— 它恰好捕获“站点关卡被漏掉”这一类 ✗；
  无存活 defer 的站点不发标记 ✓（零成本 ✓）⇒ 它本来就无 defer 可排 ✓ ⇒ 无需告警 ✓。
* **观察项（2026-09-19 通宵 ✓，dogfood 发现 ✗）：取消的生效延迟是站点相关的** ✓ —— 同一批取消里，
  停在“某 `z_call` 之后较晚站点”的任务可能**多要 2–3 次驱动**才转为 `.canceled` ✓；最小探针（两个任务分别停在第一/第二次
  `z_call` 内 ✓）测得两者**都是 2 次驱动** ✓ ⇒ “第几次调用”不是变量 ✗，**离下一个站点的距离**才是 ✓。
  **不是语义错误** ✓（终态 `.canceled` 正确 ✓、无错误值 ✓、被取消者不写共享状态 ✓）；spec 未承诺驱动次数 ✓，
  故**暂不需拍板** ✓。若将来要做“取消当轮生效”的保证 ✓，此处即入口 ✓。证据与处置：
  `docs/sessions/2026-09-19-dogfood-task-pool.md` ✓ + 钉子 `tests/dogfood-task-pool-deadline.zig` ✓（钉语义 + 延迟上界 ✓）。
* **新 pin（2026-09-18 ✓）**：`tests/cancel-try-call.zig` ✓ —— 钉住“取消 × 错误联合结果”的 leaf 侧语义：
  leaf 感知取消后**返回 error** ✓ ⇒ caller 的**错误探测（`try`/`catch`）不执行** ✓、error **被放弃** ✓、
  调用后的 tail **不执行** ✓、终态 `.canceled` ✓（comp 侧“强制回卷、结果未写入也无人读”已由 `cancel-no-tail-effects` ✓ 覆盖）。
  口径已写进 spec §5.5.6（含 `E!T` 错误变体 ✓：`ActorRet` 只有 yielded/done ⇒ 错误不走那条通道 ✓；
  错误是纯标量 tag ⇒ 放弃它不涉资源 ✓，与 §5.5.7 性质不同 ✓）。
* **❗误记更正（2026-09-18 当日 ✓，前一条为错误归因 ✗）**：先前记的“错误联合探测 × comp 被调者 = NYI / A 组缺口”**作废** ✗。
  真因是**我自己**在 catch 臂里写了 `_ = err;` ✗ ⇒ Sema 报 `error set is discarded` ✓ ⇒ catch 容器的 AIR 不完整
  ⇒ 站点无法展开 ⇒ **下游**才冒 `TODO (LLVM): z_call marker reached codegen (z_lower NYI)` ✗。
  四个诊断探针（写于 `tests-probe/` ✓，已清空 ✓）**全部 PASS** ✓ ⇒ **`catch`/`try` × comp 被调者本来就支持** ✓。
* **新纪律（本轮教训 ✓）**：看到 `z_call marker reached codegen` 时，**先清掉同一函数里的 Sema 错误**再看 ✗ ——
  它是 Sema 失败后的**下游症状** ✓，不是独立缺口的证据 ✓（拿它给缺口定性会误判 ✓）。
* **【第 3 项裁定】丢弃错误 = 上游语言规则 ✓，非 zpass 约束 ✓**：`_ = err;`（丢弃 error **值** ✓）⇒
  `error set is discarded` ✓（`Sema.zig` 的 `zirEnsureResultNonError` ✓）；`catch |_|`（命名了却不使用的错误捕获 ✓）⇒
  `discard of error capture; omit it instead` ✓ ⇒ **正规写法是省略捕获** ✓：`catch { ... }` / `catch blk: { ... }` ✓。
* **转正 4 个 pin（2026-09-18 ✓）**：`tests/cancel-try-chain.zig` ✓（链上两级探测都被取消切断 ✓）、
  `tests/zcall-catch-comp-callee.zig` ✓（catch × comp 被调者 ✓）、`tests/zcall-try-comp-callee.zig` ✓（try × comp 被调者 ✓）、
  `tests/zcall-catch-omit-capture.zig` ✓（省略捕获的合规写法 ✓）。
* **落地（2026-09-18 ✓）：`z_call` 限定名/方法语法（A 组缺口 ✓ 已闭合）**：
  * `Call.Flags` 新增 `is_z_call` ✓（`args_len` 由 `u27` 收窄为 `u26` ✓，布局仍 32 位 ✓）；
  * AstGen 不再拒 `.field_access` ✓，改发带该位的 `.field_call` ✓ —— 标签不变（`Call` 载荷放不下 receiver ✓、
    `FieldCall` 才带 `obj_ptr`/方法提升 ✓），因此**不新增 ZIR 标签** ✓、不动 `Data`/`FieldEnum` 锁步 ✓；
  * Sema：`zirZCall` 的尾巴抽为共享 `zCallExpand` ✓；新增 `zirZFieldCall`（`fieldCallBind` 区分
    命名空间限定与方法 ✓，receiver 作 `bound_arg` ✓ 并计入 marker 的 `args_len` ✓）；
  * 证据 ✓：`tests/zcall-method-syntax.zig` ✓（41+1+3+10=55 ✓，含**指针 receiver** ✓ 与**值 receiver** ✓ 两种）；reject **41/41** ✓（42→41 ✓，拒因随 guard 退役 ✓）；
    `guards=29 covered=24 gaps=0 allowlisted=5` ✓、`audit 0 findings` ✓、锁步 PASS ✓；tests **481/481** ✓、矩阵 **156/156** ✓。
  * 待确认 ✓ 已批（2026-09-18 ✓）：spec 已补“callee 可为限定名/方法语法（receiver 作首个实参，占一个帧槽）”✓。
  水线更新（**2026-09-17 cancel-drain 落地时的记录 ✓，原文保留** ✓）：tests **466/466** ✓（+7 pin ✓）、
  矩阵 156/156 ✓、reject 37/37 + `gaps=0` + `audit 0 findings` ✓。
  详见 `docs/sessions/2026-09-17-cancel-drain-landing.md` ✓。
* **现状（2026-09-17 凌晨 ✓ **通宵清池 ✓**）**：池子 **3 → 1** ✓ —— `labeled-block-break-zcall` ✓、
  `nested-spawn-two-level` ✓（新增 **actor 路**：z_fn 内的 `@spawn`/`@resume`/`@cancel` ✓）、
  `zfn-loop-spawn-pool` ✓（**RULING ✓ 待你复核** ✓：允许“只 spawn”的 z_fn ✓）均已转正入 `tests/` ✓；
  仅剩 **G6 `cancel-defer-unwind`** ✗ —— 已**精确定位** ✓：取消路把整段续体（含 defer 体）一并剪掉 ✗，
  而**终态 `.canceled` 本已正确** ✓（drive 层已做 ✓）；前置 = **item 18** ✗。

  **⚠️ 更正（2026-09-17 夜，用户裁定 ✓）：上面那条“允许只 spawn 的 z_fn”的 RULING 已被否决并回退** ✗⇒✓。
  依据 = spec 原语表（`docs/zpass-final.md:66-71` ✓）：`@spawn`/`@resume`/`@cancel` 的“可用位置”列写的是
  **任意** ✓，而 `z_fn` 由**含 `@yield` 或 `z_call`** 定义（`:57-59` ✓）⇒ “只含 `@spawn`”的体**不是** z_fn ✗，
  它就是一个普通 `fn` ✓（`@spawn` 可在任意代码处使用 ✓）。已回退：门条件 ✓、诊断文案 ✓
  （回到 `z_fn must contain z_call or @yield` ✓）、两处拒因注解 ✓，并删掉因此变死的 `has_spawn`/`zNoteSpawn` ✓。
  **保留**：**actor 路由** ✓ —— 它是 §5 D2 的真缺口 ✓（z_fn 体内含 `@spawn`/`@resume`/`@cancel` 时无人认领 ✓；
  spec 明确允许这些原语出现在 z_fn 里 ✓）。两个按错误语义写的用例改为 spec 合法形状 ✓
  （`zfn-loop-spawn-pool` 的 `mid` 与 `cancel-after-done` 的 `driver` 各加一个 `@yield` ✓ ⇒ 反而成为**新覆盖**：
  叶子 actor 既自己挂起、又在循环里 spawn/驱动子任务 ✓，即 D2 说的“yield∩resume 的 z_fn” ✓）。
  **顺带补齐测试覆盖面** ✓：新增 `tests-reject/rej-{yield,task,spawn,resume,cancel}-in-comptime` ✓
  （原先只有 `z_call` 一例 ✓；代码里 `zGuardRuntime` 其实五者全覆盖 ✓ ⇒ 缺的是测试 ✗）
  + `tests/spawn-anywhere-plain-fn.zig` ✓（**普通 helper 函数**里 spawn/resume/cancel ✓，此前没有这个位置的 pin ✗）。
  水线：tests **474/474** ✓（Debug + ReleaseFast 各一次 ✓）、矩阵 156/156 ✓、reject **42/42** ✓ + 注解检查 OK ✓。
  **同轮附带修掉两个真 bug** ✗✓：① `flatCfgLowerTries` 的**陈旧 AIR 视图**（R5 ✓；只在 ReleaseFast 现形 ✗；
  已加常备检查器 `work/tools/check-air-view-liveness.py` ✓）；② **深度上限不自洽** ✗（marker 检索 8 ✗ /
  `loadTailRefOk` 8 ✗ / `assertEmitOrder` 32 ✗ ⇒ 一律对齐发射器 walker 的 **64** ✓）。
  **水线**：tests **458/458** ✓（Debug + ReleaseFast ✓）、矩阵 156 ✓、reject 37 + `gaps=0` + audit 0 ✓、
  probe 空 ✓、census emit **800** / decline **0** / dangling **0** ✓。
  **item 18 新增线索 ✓**：`Zcu.loadZirCacheBody`(:2911 ✓) 按 **tag 值**查 `data_tags` 重建 union 安全标记 ✗ ⇒
  跨 `Zir.Inst.Tag` 顺序变更的 ZIR 序列化往返必出“tag 合法、载荷垃圾” ✓（症状吻合 ✓；主线路径未证实 ✗，
  下步 = 加 tag 后**清空全部 Zig 缓存**再跑 ✓）。
  交接：`docs/sessions/2026-09-16-overnight-bug-clear.md` ✓ + 同日 `-handoff-morning.md` **§28–§30** ✓。
* **现状（2026-09-16 夜 ✓ **L2d 已落地 ✓**）**：flat 发射器已是**唯一**的下降道路 ✓ ——
  `enable_flat_cfg_spike` 门已删 ✓；`lowerLeaf`（叶半边）与旧 comp plant（`lowerCompPlant`/`lowerCompositor` +
  `PlantSurvey`/`PlantCtx` 族）已删 ✓；两条入口合并为 `flatCfgLowerBody` ✓（快照 + 回滚兜底 ✓）；
  纯重复的 `flatCfgSpikePlanProbe` 一并删掉 ✓（计划构建 + 审计在 `flatCfgEmitPlan` 内本就强制执行 ✓）。
  **死码不动点普查**随后又删掉 79 个顶层声明 ✓：`z_lower.zig` **15784 → 5780 行** ✓、
  二进制 **76.8 MB → 74.9 MB** ✓。
  **第二轮回补（2026-09-18 凌晨 ✓，`0112bb8f` ✓）**：扫描器又报 **15 个**顶层声明 ✓ ⇒ 全数删除 ✓
  （净 −279 行 ✓）：11 个退役站族结构体 ✓ + 两个 dbg 谓词 ✓ + `FindWalker` ✓ + **`loadTailRefOk`** ✓。
  关键教训（工具局限 ✓）：`loadTailRefOk` **只被自己递归调用** ✗ ⇒ “名字只出现一次”的不动点**看不见它是死的** ✓，
  而 `FindWalker`/`isAnyDbgDecoration`/`isDbgDecoration` 的名字**因它而存活** ✓ ⇒ 三条都被误判为活 ✗。
  ⇒ **要顺着使用者链手工回溯 ✓，再用编译器判决** ✓（删后构建通过 ✓ = 15 个确为死 ✓，扫描器随即报 `dead (0)` ✓）。
  已把该局限写进 `work/tools/dead-decl-scan.py` 的 docstring ✓（正解 = 以**可达性**替代名字计数 ✓，编译器仍是判据 ✓）。
  同时顺手收敛了 `Part 10` 节标题（它点名了已删的 early-exit 结构体 ✗；该节仍有活成员 `decodeStationSite` ✓）。
  验收：tests **475/475** ✓、reject 42/42 ✓ + 注解/守卫/审计三道门全过 ✓（纯删不可达代码 ⇒ 未跑 ReleaseFast ✗ —— 无行为面变化 ✓）。**S0′ 随退役达成 ✓**：`FrameLayout` 构造点现仅 `flatCfgEmitPlan` 一处 ✓（`:5448` ✓）。
  验收：tests **451/451** ✓、矩阵 **156/156** ✓、reject **37/37** ✓ + guard `gaps=0` ✓ + `audit 0 findings`
  （55 impure scopes ✓）✓、bug 池 **1/3/1**（与退役前逐格一致 ✓）、probe 空 ✓。
  **item 23 随后已关闭 ✅**（`82a3943a` ✓）：真因 = 帧槽指针声称的对齐超过运行期保证 ✗（帧是 `spawn_alloc`
  的 `[]u8` ✓）；`frameSlotPtrType` ✓（align 1 ✓）+ `RefWalker` 的 `shuffle_one`/`shuffle_two` 两臂 ✓ ⇒
  用例 **PASS（49 ✓）并转正入 `tests/`** ✓ ⇒ **flat decline 普查现已彻底为空 ✓**（tests **452/452** ✓、
  矩阵 156 ✓、reject 37 ✓ + `gaps=0` ✓ + audit 0 ✓、bug 池 4 ✓；详见交接 §26 ✓）。
  同一类缺陷随后**全类清查并加锁 ✅**（交接 §27 ✓）：再修掉结果指针 ✓、pc 指针 ✓、子帧基指针与子帧参数槽 ✓
  四处过对齐 ✗，并在 `flatCfgVerifyBody` 新增**第三条不变量** ✓ —— “本体解引用的槽指针必须恰好是
  `unalignedPtrType(pointee)`” ✓，违例 ⇒ 新 decline step `emit-verify-slot-align` ✓（**它当场拓出了子帧那批漏点** ✓）。
  水线：tests **453/453** ✓（新钉子 `tests/vector-result-cross.zig` ✓）。
  **待拍板 ✓（优先级已升 ✓）**：根部修法（让运行期按帧类型对齐分配 ✓；`spawn_alloc` 是用户可见 hook ✗ ⇒ 改签名或改用
  `alignedAlloc` 都属 spec 级 ✗）—— 新论据：`align(1)` 槽指针会**弱化原子操作的指针对齐语义** ✗
  （x86 无碍 ✓，ARM/RISC-V 致命 ✗）；**更强的论据（已是正确性问题，不只是清洁 ✗）**：帧只有字节对齐
  对**用户级指针类型同样是谎言** ✗（`vector-value-cross` ✓）：向量局部量被提升进帧槽后 ✓，源码语言承诺的
  对齐不成立 ✗ ⇒ LLVM 可能发对齐访存 ✗ ⇒ 非确定性错码 ✗（现只因帧恰好落高而通过 ✓）。**更进一步 ✗**：帧是 **Task 分配的
  尾随内存** ✓，而 Task 也出自 `spawn_alloc` = `a.alloc(u8, n)` ✓ ⇒ **Task 本身也只是字节对齐** ✗ ⇒ `state`/`result`/
  `entry`/`canceling` 等“任务派生”指针同样在过声称 ✗（标量 x86 无害 ✓，但**任务内原子操作**与向量同样中招 ✗）⇒
  按类型对齐分配 Task+帧 ✓ 一次性让**全部**声明成真 ✓。采纳则槽指针恢复自然对齐 ✓、
  删 `unalignedPtrType` ✓ 与 tripwire ✓，并使那类用户级声明自动成真 ✓。
  **代码核实（2026-09-17 夜，读当前实现 ✓）**：① 帧的**字段偏移不需要改** ✗ —— `FrameLayout.tupleType`
  走 `ip.getTupleType` ✓，即 Zig **自动布局元组** ✓ ⇒ 字段偏移本就自然对齐 ✓；真正无保证的**只有基址** ✓
  （`ptr_add(task_bytes, frame_off)` ✓，`task_bytes` = `spawn_alloc` 的 `[]u8` ✓，`:3266` 一带 ✓）。
  ② 过声称**不止槽指针** ✗：`task_idx`（`:3237` ✓ `bitcast(*Task, base)` ✓）与 `frame_typed_idx`（`:3260` ✓
  `bitcast(*frame_ty, …)` ✓）**指针类型本身**就声称自然对齐 ✓ ⇒ 逐点补 align 不可能补完 ✓ ⇒
  “把基址对齐”是**唯一的根法** ✓（让所有派生声明自动成真 ✓）。③ 尺寸链已就位 ✓：
  `task_size = Task.abiSizeSema` ✓、`frame_size = frame_ty.abiSizeSema` ✓（`:3121-3122` ✓）、
  `total = task_size + frame_size` ✓ 回填给 Sema 发出的 `spawn_alloc(a, 0)` 占位实参 ✓ ⇒
  根部修法有**现成插点** ✓（要么多要 `align-1` 字节后在 pass 内对齐基址 ✓，要么让 `spawn_alloc` 用
  `alignedAlloc` ✓；spec 未明文冻结 `spawn_alloc` 行为 ✗，仅在 `docs/zpass-final.md:393` 提到
  “加 `entry` 字段时**零改动**” ✓ ⇒ 改它不违反 spec 明文 ✓，但仍属运行期约定改动 ✗，需拍板 ✓）。
  另一待拍板项 ✓：**投递机制唯一化** ✗（删单一消费者直投快路 ≈ 百行 ✓ —— 但每个站结果都要占帧槽 ✗）。
  **用户裁定并入 C1 ✓（2026-09-18 ✓）**：不做独立决策 ✓，改用 `gen-shape-matrix.py metrics` 的**实测数据**拍 ✓。
  **b1 已落地 ✅（2026-09-18 凌晨 ✓，用户批准取 b1 ✓）**：`spawn_alloc` 增加**对齐实参** ✓
  （`spawn_alloc(a, n, align_bytes)` ✓，内部改走 `Allocator.rawAlloc` ✓ —— 该对齐参数在 Zig 0.15 是**运行期**
  `Alignment` ✓ ⇒ 不必取固定上限 N ✗，任意 2 的幂对齐都成立 ✓；`alignedAlloc` 的对齐是 comptime ✗ ⇒ 若走它
  就只能在“固定上限”与“新增超高对齐=编译错”之间二选一 ✗，两条都不健全 ✗）。Sema 发调用时把**尺寸与对齐**都作占位 ✓
  （尺寸 `0` ✓、对齐 `1` ✓ —— 用 1 而非 0 ✗，因为 `Alignment.fromByteUnits` 对 0 会断言 ✓），
  pass 按帧版式**回填**两者 ✓（与尺寸同一套机制 ✓）。⇒ **分配基址现按 `max(@alignOf(@Task()), @alignOf(frame))`
  对齐** ✓，于是 `*Task` 那批声明**全部成真** ✓（`state`/`result`/`entry`/`canceling` ✓），
  任务内原子操作与向量那类过声称消失 ✓。**保留**：`spawn_alloc` 仍返回**分配自身的基址** ✓
  ⇒ “把任务指针 `@ptrCast` 回字节切片即可回收”这条既有姿势继续成立 ✓（`tests/task-alloc-count.zig` ✓，
  实测 `len=32` ✓ = Task 头 24 + 帧 8 ✓），未来 `spawn_free` 也能与 `spawn_alloc` 对称 ✓。
  **仍待拍板 ✗（本夜不动 ✓）**：**帧的起始偏移** ✓ —— 现仍为 `task_size`（未 padding ✗），
  故**帧内槽位**只有字节对齐 ✓（`unalignedPtrType` + tripwire 原样保留 ✓）。原因是**架构约束** ✗（新论据 ✓）：
  **驱动层必须能从任务指针单独复算出帧** ✓（`z_lower.zig` `:2494` 一带原文："frame_ty irrelevant,
  Task size self-sufficient" ✓）⇒ 帧偏移只能是 **Task 类型的函数** ✗，不能依赖帧自身的对齐 ✗。
  ⇒ 三选项（明早拍 ✓）：**(1)** 给合成的 `Task` 加一个字段（如 `frame_align`/`frame_off` ✓，spawn 写 ✓ drive 读 ✓）
  ⇒ 任意对齐成立 ✓，代价 = Task ABI 多一字段（spec 需同步 ✓）；**(2)** 隐藏尾指针的**中位语义**由“帧指针”改为
  “任务基址” ✓，由**被调者**自行推出帧 ✓（它知道自己的帧类型 ✓）—— 驱动侧反而更简单 ✓，代价 = ABI 语义变更 ✓；
  **(3)** 维持现状 ✓（代价 = 用户对**帧内局部量**取址所得的过对齐指针仍是谎言 ✗，`vector-value-cross` 一类 ✓；
  现只因基址恰好落高而不现形 ✓）。
  **实测量化（metrics ✓，2026-09-18 凌晨 ✓）**：帧尺寸与**对齐请求**已进矩阵指标 ✓（新增 `alloc_align` 列 ✓）——
  标量族请求 **8** ✓、向量族请求 **16** ✓（如 `switch-arms--vector` 68/16 ✓）；而 u32 结果的 Task 头 = **24** ✓
  （实测总长 32 − 帧 8 ✓）⇒ 24 mod 16 = 8 ✗ ⇒ **向量帧恰落在错 8 字节处** ✓（现由字节对齐声明兜住 ✓ ⇒ 不现形 ✓）。
  新钉 `tests/spawn-align-request.zig` ✓：分配器部必须看到 ≥ `@alignOf(@Task())` ✓、且当向量参数进帧时必须 ≥ 向量对齐 ✓、
  返回基址必须真满足它 ✓（实测 `align=16 task_align=8 vec_align=16` ✓）。
  水线：tests **475/475** ✓（Debug ✓ + ReleaseFast ✓）、矩阵 156/156 ✓、reject 42/42 ✓ + 注解/守卫/审计三道门全过 ✓。
  spec **未动** ✓（`docs/zpass-final.md` 无帧基址对齐声明 ✗；`:393` 只讲 `entry` 字段的零改动 ✓ ⇒ 无陈旧表述 ✗）。教训（方法论 ✓）：**编译期是死码删除的完备检查** ✓（本 pass 全在 `src/` 内被引用 ⇒ 名字消失即编译错 ✓），
  但仍要防“名字计数不动点”漏检使用者（本轮 `ZLoopSite` ✗ ⇒ 用编译错误回补 ✓）；
  写删除脚本时注意 `const X = struct {...};` 以 `};` 结尾、单行声明与 `}` 的区分 ✗。
* **历史切片** ✓：**void 结果切片**（`eac2cc1d` ✓）——结果指针变可选 ✓、void 体不发交付材料 ✓、
  站传 `null_opt` ✓、`ret` 只 `z_br(done)` ✓、未消费的 void 站放行 ✓。
* **水线** ✓：`tests/` **424/424**（Debug ✓；ReleaseFast 属里程碑，按 `conventions.md` §2 ✓）；
  形状矩阵 **`pass=102 reject=54 crash=0`**（94 → **102**，+8 全在 `void` 列 ✓）；
  `tests-reject/` 37/37 ✓ + annotation OK ✓ + guard `gaps=0` ✓ + `audit 0 findings` ✓；
  `tests-probe/` = 在册 REJECT（`cs-if-fallback` ✓，非回归 ✓）。
* **下一步（按性价比 ✓，源自 `sessions/2026-09-15-evening-leaf-emitter.md` §8/§9 ✓）**：
  ⓠ **spill 材料重新安置** ✓ **已落地并保留 ✓**（本轮 ✓）：
  **store 放定义处**（定义支配其全部使用 ⇒ 每条到达 use 的路径都已写槽 ✓，包括不经站的路径 ✓）+ **load 放每个使用点** ✓
  （删掉 per-station 材料 ⇒ 净简化 ✓），并放宽 `ret`（任意操作数 ⇒ store 进结果位 ✓；`z_yield` 操作数视作“站” ✓：
  零位宽 resume 值下 `return v` 的 `v` 就是 `z_yield` 本体 ✓，当普通值会发悬空引用 ✗）。
  `br` 进值块**保持原判据** ✓（非站操作数仍拒 ✓；实测泛化会牵连 7 例 ✗，故不做 ✗）。
  **效果 ✓**：手写 424/424 ✓；矩阵 `pass 102 → 135` ✓（+33 格 ✓），剩余 21 格全部是已登记瓶颈 ✓（无新缺口 ✓）；
  4 个 `bnd-if-*-spill` 的侥幸正确 ✗ 一并修掉 ✓（旧机制潜伏缺陷 ✓）。详见 `sessions/2026-09-15-evening-leaf-emitter.md` §9 续三 ✓。
  ⓡ **loop 整族（`order-walk`）** ✓ **已落地 ✓**（矩阵 **+14 格** ✓：`pass 135 → 149` ✓，见 §9 续四 ✓）；
  关键陷阱已钉 ✓：`while (true)` 类循环类型是 `noreturn` ✓ ⇒ 值槽准入必须用 `isValueCarrier`（`.void`/`.noreturn` 都不是值 ✓）。
  新增已登记 NYI ✗：**产值的 loop + 站 `break`**（发射乱序 ⇒ `zassert` 回退 ✓，两条路均不支持 ✓）。
  **下一片 = ② `child-ty`** ✓（矩阵剩余 7 格全是 `--err-u32` 族 ✓）。
  ⓢ **站结果的通用消费**（= 矩阵剩余 7 格的真因 ✓，**归因已修正** ✗：不是 `child-ty` ✗）：
  站结果被 `is_non_err` / `unwrap_*` 等**非投递形状**消费时 ✗，发射器不落块本体 ⇒ 引用悬空 ✗（`zassert` ✓）。
  试验过“值块槽 + 使用处 load” ✓（与 spill 同构 ✓）：手写 424/424 ✓ 但矩阵 **149 → 136** ✗
  （`switch-arms` 14 格回退 ✗ + 2 crash ✗）⇒ **已回退** ✓（见 §9 续五 ✓）。
  **正确入口 ✓**：值块 / `loop` / 站三类“非落指令”的使用者**统一**走使用处 load ✓，**并同时删掉**
  `switch`/`cond_br`/`br`/`ret` 四处臂内的专用块分支 ✓（旧路残留会重新拒掉新路 ✗）。M 级 ✓。
  **复测（变体 A ✓，只补无专用臂的消费者 ✗）**：手写 424/424 ✓、矩阵 **`149/5/2`** ✗ —— 那 2 格
  （`block-break--err-u32` / `if-expr--err-u32`，与全量重写同一对 ✓）由 reject 变 **crash** ✗：
  `LLVM ERROR: Instruction does not dominate all uses!`（值块槽的 load 与用它的 store 不同基本块 ✗）。
  ⇒ **已回退** ✓。**先决条件 ✗**：发射端 verifier（同一 Air 指令不得落两个 body ✓ + 操作数需被支配 ✓）。
  **verifier 首版实测（续七 ✓）**：实现后 `leaf-aggregate-result-yield` **误判** ✗（模型“凡 label 即开块” ✗ vs 后端
  `airZLabel` 只在已终结时开块 ✓）⇒ 已回退 ✓。**同时挖出既存缺陷** ✓：flat 的**晚期 decline 留下 marker 残留** ✗ ⇒
  旧路 fallback 自己报 `TODO … marker reached codegen` ✗ ⇒ **degrade 不再是零成本** ✗。
  **verifier 终版（续八 ✓ 已落地 ✓）**：修完三处 verifier 自身 bug（`z_indirectbr` 尾随表 `+1` ✗、
  **支配标记写反** ✗（应标不可达集合 ✓）、`z_labeladdr` 常量豁免 ✓）⇒ 手写 **424/424** ✓、矩阵 **`149/7/0`** ✓、
  reject **37/37** ✓、guard `gaps=0` ✓、audit `0 findings` ✓ ⇒ **✅ 前置条件已达成 ✓**。
  **ⓢ 已关闭 ✅（续九 ✓ `2026-09-16`）**：站/容器结果统一为“**帧槽 + 使用处读回**”
  （`flatCfgPlaceReads` ✓ + `use_loads` ✓ + `site.args` 同步 ✓；单消费者投递形状仍走快路 ✓）⇒
  手写 **424/424** ✓、矩阵 **`156/156`** ✓（**reject 7→0** ✓、`149 → 156` ✓）。
  顺带关掉两个洞 ✓：`save_err_return_trace_index` 归回寄存器值 ✓（跨 suspend 需 spill ✓）、
  **flat 站补上协作取消守卫** ✓（spec 5.5.4 ✓ = `emitCancelGuard` ✓，与 `plantDoneSegmentGuard` 同义 ✓）。
  遗留（后续清理 ✓）：纯统一投递（全部走槽 ✓）与混合版未做对照复测 ✓；站槽快路与直接投递可再合流 ✓。
  ① loop 整族 + `order-walk`（14 格 ✓）；② `child-ty`（comp 异型站结果 ✓）；③ `yield-value`（重入臂 ✓）；
  ④ 单臂容器（旧路 `arm-count count=1` ✓）；⑤ 全覆盖后：删 `lowerLeaf` + 旧 comp 面 ⇒ 单一 `FrameLayout` 构造器
  ⇒ 关 `enable_flat_cfg_spike` 复跑全链路 ✓。
  **③ `yield-value`（重入）已落地 ✅（2026-09-16 上午）**：带运行时位的 `z_yield` 不再 decline ✓——
  它像站/容器结果一样拿一个帧槽 ✓，续接标签处发 `emitYieldRejoin`（`Task.state.resuming` 载荷 → 槽 ✓），
  每个消费者由 `flatCfgPlaceReads` 在使用处读回 ✓；零宽/void 的 yield 仍走 `value_free_yields` ✓。
  新增 decline `yield-task-ty` ✓（拿不到 Task 真型 ⇒ 读不到载荷 ⇒ 宁可不 flat ✓）。
  验收：Debug **424/424** ✓ + **ReleaseFast 424/424** ✓；矩阵 **156/156** 逐格不变 ✓；reject 37/37 ✓ +
  guard `gaps=0` ✓ + audit `0 findings` ✓；probe 在册 ✓；bug 30 一致 ✓。
  全量 census ✓：`flat cfg emit` **530** ✓、`yield-value` **消失** ✓；余下 = `child-ty` 114、`body-walk` 38、
  `body-walk-tag` 37、`station-arg` 19、`order-walk` 15、`switch-range` 1 ✓。
  **② `child-ty` 已落地 ✅（2026-09-16 上午）**：该门禁是**第一片 flat 的残留** ✓（`a567ee12` 当时唯一投递
  路径就是共享 `result_ptr` ✗），且**违背 spec §1.2** ✓：“z_call callee 返回无限制…**不设 ResultType 门**” ✓。
  改为：门禁删除 ✓，改在**直写落点**逐站校验（`flatCfgDirectDeliveryOk` ✓：`.result` 比 `result_ty` ✓、
  `.block` 比块自身类型 ✓、`.store` 走既有 `flatCfgStoreDeliveryOk` ✓），不匹配则**降到站槽路** ✓
  （站槽本就按 `child_r_ty` 定型 ✓）。**实测暴露一个潜在崩溃** ✗：孩子结果为 `void` 时 `.block` 落点指向
  一个**无槽的 void 块** ⇒ `deliveryPtr`→`blockPtr` `unreachable` panic（`bnd-switch-yield` ✓ 被套件抓到 ✓）
  ⇒ 修正：**`void` 结果的孩子在快路之前就短路** ✓（它不写任何东西 ✓，其 `br`/`ret` 由 walk 无料发射 ✓），
  而**零宽非 void** 孩子仍走原路 ✓（它确实会写指针 ✓，不能也短路 ✗）。
  验收：tests **424→426** ✓（+`zcall-child-result-type-free` 钉子 ✓ + `net-retry` 从 bug 池毕业 ✓）、矩阵
  **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、probe 在册 ✓、bug **30→29** ✓。
  全量 census ✓：`flat cfg emit` **530→573** ✓；`child-ty` **114→0** ✓；余下 = `child-type-mix` 52、
  `station-arg` 34、`body-walk-tag tag=unreach` 33、`order-walk` 20、`body-walk-tag tag=z_task` 7、
  `body-walk-switch-range` 1 ✓。
  **②⁻ 下一个自然切片 ✓**：`child-type-mix`（52 ✓）——同函数内多个站调用**不同的** callee ⇒ 子**帧**型不一致 ✗；
  旧 comp 面用 `maxUnionTy` 合成共享子帧槽 ✓，flat 面照做即可（`emitStation` 已按 `site.child_ty` 重新 bitcast ✓）。
  **②⁻ 已落地 ✅（2026-09-16 上午）**：照旧路口径用 `maxUnionTy` 按**最大尺寸**取一个子帧槽 ✓
  （子任务先于父完成 ⇒ 各站不重叠 ✓）；**多出的对齐需求仍 decline**（`child-type-align` ✓，与旧路同义 ✓）。
  验收：tests **426→435** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  bug **29→21** ✓（`pass 1→9` ✓，8 例 G3 毕业 ✓，运行值实测 `branch-promote-both` 打印 `10`/`20` ✓）；
  **probe 归零 ✓**（`cs-if-fallback` 按该目录 README 预定的毕业条款升为 `tests/zcall-catch-if-fallback.zig` ✓）。
  **下一个自然切片 ✓**（按本机 census ✓）：`station-arg` 34 ✓（站参数非直接形参 ⇒ 跨段值作实参 ✗）、
  `body-walk-tag tag=unreach` 34 ✓、`order-walk` 20 ✓、`body-walk-tag tag=z_task` 7 ✓。
  全量 census 复核 ✓：`flat cfg emit` **573→650** ✓、`child-type-mix` **52→0** ✓；余下 = `body-walk` 42、
  `station-arg` 34、`unreach` 34、`order-walk` 20、`z_task` 7、`switch-range` 1 ✓。
  另注 ✓：`net-epoll-fanout` 的 void leaf 上有一例**既存**的 verifier decline ✓（`emit-verify-place`/`-operand`/
  `-dominance tag=call` ✓，引用了 body 外的 `z_call` ref ✓）——与本次改动无关 ✓（无站函数上 `child_ty_max` 新旧等价 ✓），
  被 `assertLowered` 安全网优雅兜住 ✓ ⇒ 待单独探查 ✓。
  **②⁺ `z_task`（`@task()` 读取）已落地 ✅（2026-09-16 下午）**：flat 面在**站点解码前**把标记原地重写为
  `bitcast(task_arg)` ✓（actor ABI 的隐藏任务参数 ✓，与 leaf / comp plant 同一改法 ✓）⇒ 跨挂起分析把它当**普通值** ✓；
  `collectBodyTagged` 本就递归（block/loop/cond_br/try/switch ✓）⇒ 嵌套臂内的 `@task()` 一并覆盖 ✓。
  验收：tests **435→436** ✓（`cancel-in-loop` 从 bug 池毕业 ✓）、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ +
  audit `0 findings` ✓、probe 0 例 ✓、bug **21→20** ✓（`1 pass + 18 reject + 1 runfail` ✓）。
  census ✓：`flat cfg emit` **650→658** ✓、`z_task` decline **7→0** ✓；余下 = `station-arg` 34、`unreach` 34、
  `order-walk` 20、`switch-range` 1、verifier 4（2 例）✓。
  **度量口径订正 ⚠️**：`flat cfg emit` 日志**先于** `assertLowered` ⇒ 被回滚的尝试也计入 ✓ ⇒ 该计数是**上界** ✓；
  诚实口径 = `emits − “zassert: dangling operand”`（本轮 658−2=656 ✓）。当前回滚 2 例：`net-epoll-fanout`（既存 ✓）
  与 `task-pointer`（本轮**新暴露** ✓：原在 `z_task` 处干净下降 ✓，现先发射再回滚 ✓，卡在 `emit-verify-* tag=aggregate_init` ✓，
  **行为仍正确** ✓，仅多一次无用尝试 ✓）。另：verifier 的候选反查会**误指** ✗（`def_pos=56` = 不在 body 内
  ⇒ 首个匹配候选是假阳性 ✓，首个匹配即 `break` ✓），真实不可见操作数反而未被报出 ✗ ⇒ 诊断待改 ✓。
  **用例缺陷（非编译器回归）✓**：`cancel-in-loop` 放宽后可编译 ⇒ 其 `rt.state.done` 在 `.canceled` 激活时读**非活动
  union 字段** ✗（Debug panic ✓，rc=134 ✓）。spec 5.5.4 规定站 done 路查 cancel 并切断体尾 ✓ ⇒ 终态 `.canceled`、
  返回值按设计丢弃 ✓；按 `cancel-basic.zig` 已钉口径做**最小**修复（只钉 `.canceled` ✓，不新造数值期望 ✗）并毕业 ✓；
  用例主体（`@task().canceling` 置于 loop 内 `z_call` 之后）**保持不变** ✓。
  命名订正 ✓（用户裁定 `xxxOf` 只能是取值语义 ✓）：`setTagOf`（纯 setter ✗）→ `setTag` ✓；
  `fieldPayloadOf`（名为查询却 `addExtra` 写共享 `air_extra` ✗）→ `appendFieldPayload` ✓；其余 `*Of` 复核为
  getter 或仅改局部结构 ✓（`regionPatchOf` 是 caller 传入集合的 get-or-create ✓，`catchJoinStationOf`/`earlyRetOf`
  只改局部 ✓），**保**留 ✓；docs 内旧名出现在 dated 快照中 ✓ ⇒ 按纪律不回改 ✓。
  **②⁻ `station-arg`（站实参非直接形参）已落地 ✅（2026-09-16 下午）**。根因两层 ✓：
  ① **内层 `.call` 已被 Sema 从 block flow 中剪掉**（`Sema.zig:7395` 起 `block.instructions.items.len = inner_pos` ✓）
  ⇒ 它不是 body 成员、**没有 segment** ✓，而 `flatCfgSpillAnalyze` / 两条读重写循环都靠 `seg_of` 过滤 ✓
  ⇒ **没有任何 body 扫描能到达内层 call 的实参表** ✗；而发射器读的是 plan 期拷贝 `site.args` ✗（该拷贝在 spill 重写块里**没被同步** ✗，只在机制 A 里同步过 ✓）。
  ② 更深的根因 ✓：`emitStation` 在 `emitLabel(cont_id)` **之后**才 `compChildCall` ✓ ⇒ 实参在 **continuation 块**被使用 ✗，
  而 dispatch 的 `z_indirectbr` 也进该块 ✓ ⇒ 站前的值**不支配**它 ✗ —— 这正是 verifier `emit-verify-*` 与 LLVM
  “does not dominate”所拒的形状 ✓（读 `codegen/llvm.zig:airZLabel:6138` 判定：标签必开新块 ✓，未终结则先 `br` ✓）。
  **修法 ✓（三层）**：① `Walker.visitStationArgs` + flat 专用 `flatCfgWalkUser`（**作用域化** ✓）；
  ② `flatCfgRelinkSiteArgs` 统一机制 A/B 的 plan 拷贝同步 ✓；③ **调用实参改从子帧形参槽读回** ✓
  （continuation 之**后** `field_ptr(1+arg_pos)+load` ✓，槽由标签之前的 setup 已写入 ✓；resume 时拿到的就是首驱值 ✓
  = 旧路 resume re-call 的同一语义 ✓）。删掉 plan 期 `station-arg` 门 ✓。
  **关键教训 ✓（已实测）**：不得把放宽做进**共享** `RefWalker.visit` ✗ —— 试过：旧 comp 面立刻 `comp plant bail site=survey` ✓
  且 7 例转 **REJECT** ✗（`lowerCompositor` 自查失败 ⇒ 标记残留 ⇒ codegen TODO ✓）⇒ 回退并改为专用入口 ✓。
  同理勘误 ✓：handoff §13 “让 `emitStation` 从活 AIR 读实参”**不安全** ✗ —— 活切片指向 `air_extra` ✓，而
  `emitStation` 自身 append（会重分配 ⇒ slice 悬垂 ✗）⇒ plan 拷贝**必须存在** ✓，正确做法是同步它 ✓。
  验收 ✓：tests **436→446** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 0 ✓、bug **20→10** ✓（`pass 1→11` ✓ = 10 例毕业 ✓，均带**实值断言** ✓：`done!=20`、三段 `ea/eb/ec`、`ra=rb=465` ✓）；
  **ReleaseFast 里程碑 446/446 ✓**（重大切片按 `conventions.md` §2 ✓）。
  census ✓：`flat cfg emit` **658→711** ✓（+53 ✓）、`station-arg` **34→0** ✓；
  `unreach` **34→38** ✗（+4 是被 `station-arg` 档住的函数露出来了 ✓，非新增缺口 ✓）、`order-walk` 20 ✓、`switch-range` 1 ✓。
  **回滚数 2→7 ⚠️**：新增 5 例“发射后才 decline” ✗ —— 属**固有** ✓：
  “这个值是否支配一个动态边进入的 continuation 块”只能由**发射后**的块结构判定 ✓（无法在 plan 期判定 ✗），
  且有快照兑底 ✓（旧路仍能接管 ✓）⇒ 合规 ✓，但记入待优化 ✓。
  **②⁺⁺ `unreach`/`trap`（无后继终结符）已落地 ✅（2026-09-16 傍晚）**：plan 的 CFG **本就**把 `.ret/.ret_safe/`
  `.ret_load/.unreach/.trap` 当终结符（`flatCfgBlockTargets` ✓）⇒ 只有 `emitBody` 在拒 ✗。
  改法 ✓：照 AIR **原样发射** ✓ 并像 `.ret`/`.repeat` 一样就地结束该体 ✓（保留后端区分：`trap` 必停 ✓、`unreach` 是 UB ✓，
  都不应变成“安静回驱” ✗）；`trap` 一并放行 ✓。
  **顺带根治一个潜在 bug ✓（重要）**：`flatCfgRelinkSiteArgs` 原本只要**任何** user 命中就改 plan 拷贝 ✓
  ⇒ 实际生效的是**最后一个**命中 user 的 load ✗；那个 user 若在终结符**之后**（未发射 ✗），
  setup 就会存一个**悬空引用** ✗（实测 `def_block=8 use_block=5`、`ref=61 tag=load` ✓）。
  修正 ✓：只在 `site_of.contains(user)`（该站自己的标记 ✓）时 relink ✓ —— plan 拷贝镜像的是**站自己的调用** ✓，
  只能由该站的读代替 ✓。
  **诊断增强 ✓**：`emit-verify-operand` 现在同时报出**引用者**（`user=`/`user_pos=` ✓）—— 先前只说“缺哪个 ref” ✗，不足以定位 ✗。
  验收 ✓：tests **446→450** ✓、矩阵 **156/156** ✓、reject 37/37 ✓ + `gaps=0` ✓ + audit `0 findings` ✓、
  probe 0 ✓、bug **10→6** ✓（`pass 1→5` ✓ = 4 例毕业 ✓，均带实值断言 ✓）。
  census ✓：`flat cfg emit` **711→749** ✓、`unreach` **38→0** ✓；回滚 **11→5** ✓（relink 守卫修掉 6 例 ✓，
  其中含**既存**回滚 ✗ ⇒ 该 bug 早已存在 ✓，只是被 user 顺序掩盖了 ✓）。
  毕业生 ✓：`catch-errswitch-cross`、`slice-fill-cross-suspend`、`taggedunion-local-cross`、`zcall-switch-enum-payload` ✓。
  **剩余** ✓：`order-walk` **20** ✓（最大项 ✓）、`emit-verify` 5 ✓（含 1 例“store 存 `alloc` 结果”✗ = flat 面把 `alloc`
  从体里丢了 ⇒ 真实缺口 ✓）、`body-walk` 3 ✓、`switch-range` 1 ✓。
  **`try` 容器：实验失败并已回退 ✗（2026-09-16 夜）**。尝试方案 ✓：把 try 族（`try/try_cold/try_ptr/try_ptr_cold`）
  **原样保留** ✓ —— order walk 只 `record` 不下潜 ✓、`emitBody` 只 `append` ✓、`flatCfgRegisterValue` 把 try 族当寄存器值 ✓
  （其后端发射体真的需要 ✓），并在 plan 期加“该 try body 未被 flat 触碰”门 ✓（`site_of`/`use_loads`/`spill.slot_of` ✓）。
  **结果 ✗**：tests **450→442 pass / 6 reject / 1 runfail / 1 crash** ✗ ——
  `alloc-free-cross` 编译器崩溃 `LLVM ERROR: Broken module found` ✗、`plant-try-min` 运行值错 ✗、6 例 reject ✗。
  **根因 ✓**：`codegen/llvm.zig:lowerTry:6555` 用 **`fg.genBody(body)` 自己发射 try 的 body** ✓ ⇒ 该 body 里的 `ret` 是按
  **普通 AIR `ret`** 发射的 ✗ —— 但在 actor ABI 下每个 `ret` 必须被改写（存到调用方结果位 + `z_br(done)` ✗），
  否则就是残模块/错值 ✗。
  **最重要的教训 ✓**：**flat 自己不发射的部分就逃过它的验证器** ✗ —— `flatCfgVerifyBody` 只看**发射体** ✓、
  `assertLowered` 只查引用完整性与顺序 ✓，两者都看不到 try body 内部的 actor-ABI 非法构造 ✗ ⇒
  “原样保留一个容器”必须能证明它对后端**语义安全** ✗，而 try 不能 ✓ ⇒ **唯一正路是下潜自己发射** ✓。
  **正确设计（已定 ✓，留给后续）**：在 AIR 层**实质下降** try ✗：
  对操作数发 `is_non_err` ✓ + 用 `z_condbr` 分流 ✓（错误臂 → try body 的 label ✓，成功臂 → 继续 ✓）+ 发
  `unwrap_errunion_payload` 作为该值 ✓（两个 AIR tag 都已被 Sema 用于 `catch` ✓，见 `catchJoinStationOf` 里的 `.is_non_err` ✓）；
  `try_ptr` 族多一步“从指针取错误联合”✓；body 像 `.cond_br` 一样**下潜发射** ✓（其 `ret` 得到正确改写 ✓）。
  **已落地 ✓（2026-09-16 夜）**：实现如上，但改用**“另发替身 + 改指使用者”**（**不发地改 tag** ✗ ——
  就地改 Data 变体会被 `surveyBodyMembers` 按槽硬编码的 `pl_op.payload` 读取打中 ✗，实测 18 例编译器 panic ✗）。
  落地后 ✓：emits **759→778** ✓、`order-walk` **20→1** ✓、rollbacks 5 不变 ✓、tests **450/450** ✓（详见 handoff §17 ✓）。
  两个实测教训 ✓：①合成指令**必须被 walk 记录** ✓（否则跨挂起读不会被替换 ✗ —— 读替换机制按 `seg_of` 过滤 ✗）；
  ②合成指令不是 body member ✗ ⇒ 它们的读要用 `appendWithReads` 手动带出 ✓。
* **待用户定夺** ✗：carriers 是否进 frame schema ✓；字段序是否可归一 ✓（见 `flat-cfg-spike.md` §1.8 ✓）。

### 0.1 `tests/`（**495 例** ✓，forward，双模式全绿 ✓）

当前水位（T2 值形状 + T1 断言对齐 + switch 流容器 + 守卫前导归一化 + 跨段尾值 + dbg 延后发射 + 嵌套早返回容器 + 臂内交付 + load-tail 交付 + **D1 混用迁移** + **spawn-meta 用例缺陷修复** + **IES 用例显式化** + **net-epoll 卫生修复** + **catch-join 首期** + **return-dispatch 尾** + **纯派生准入（表达式位首期）** + **形状矩阵 Option 4** + **void 无站臂修复** + **catch 边界钉** + **flat CFG 发射器（leaf 路由）** + **void 结果切片**）：**424 pass / 0 reject / 0 runfail / 0 crash**（Debug 与 ReleaseFast
**均为全量实测**，逐项一致；最后 +1 例 `shadowed-const-cross` 为 Debug/ReleaseFast 单例实测）。

> **崩溃与 runfail 双清零**（Debug 全量）。B4/B5 清掉最后 4 例 crash（见 §1 末两节）；
> P1 逐例定性（见 §5.6）后 1 例转 pass（task-ptr 用例期望过期），2 例 OOM 用例经
> @spawn 错误路重做转 pass（见 item 9），6 例经僵尸槽/aggregate_init 根治转 pass
> （见 item 12），最后 2 例 net runfail 经 done 路 cancel guard 修复转 pass（见 item 8）；
> 剩 113 例 reject。（`90310afb` 的 empty 放行违反 spec 1.1，已回退，见 item 14。）
> 增量（见 item16）：+2 pass（泛型 R 两例翻绿）；4 例迁往 tests-reject/（实例 R 精确
> 求值后触发 ResultType 门）；总数 320→316。probe 分拣（2026-09-12）：118 绿迁入且全绿
> （总数 319→437），13 拒收迁 tests-reject/（12 守卫＋1 NYI 暂定）。
>
> 增量（2026-09-12，见 item19 末段）：+1 pass（计算型实参修复：`zirZCall` 只剪 inner call
> 本体，实参求值前缀留在 block 流内；配套准入 `array_to_slice`），`tests-bug/zcall-nested-3depth`
> 转正；总数 337→338。reject 27/27 复验未破。
>
> 增量（2026-09-12，见 item19 末段）：+1 pass（early-return 谓词链纳入段流成员：站后
> conditional early return 的 marker 使用点现可落站段；`tests-bug/zcall-post-early-ret-cross`
> 转正），总数 338→339。
>
> 增量（2026-09-12，见 item19 末段）：+3 pass（直筒作用域块内联、纯容器穿透、z_task 直筒用户；
> `tests-bug/inlinefor-zcall`、`tests-bug/net-timeout-cancel`、`tests-bug/task-pointer` 转正），
> 总数 339→342。
>
> 增量（2026-09-13，见 item20）：+1 pass（`zfn-recursive-unused`：两个互相 z_call 但不被任何代码
> 路径引用的 z_fn —— 函数体不被分析就不记录 z_call 边，故递归诊断不误伤死代码；作为该诊断的
> 边界钉子入册），总数 342→343。
>
> 增量（2026-09-13，G7 收官）：+1 pass（`panic-zfn-noreturn`：z_fn 的 noreturn 尾现在与普通 fn
> 等价 —— 编译通过、运行时进入 panic handler；该例用 `std.debug.FullPanic` 自定义 handler 把
> “panic 以正确消息从被 resume 的任务抵达且不返回”翻成退出码 0，使之可作 PASS 判据），
> 总数 343→344；tests-bug 107→106。配套两处编译器修复：
> ① 叶子形状门把 `.unreach`/`.trap` 当作**终止 tag** 放进白名单（体中部仍拒：体中部发散会静默
> 跳过其后的成员，标签模型无此表达）；
> ② `codegen/llvm.zig` 的 `genBody` 里 `.unreach`/`.trap` 不再沿用上游“终止即 return”的惯例 ——
> 发散尾之后同体还有统一出口尾（`z_label`+`ret`），return 会让这些 label 块没有 terminator
> （`Basic Block ... does not have terminator!`，即本条 booking 最初看到的症状）；与 `ret` /
> `z_indirectbr` / `z_br` 的既有特赦同判据（`if (i + 1 < body.len) continue;`）。
>
> 增量（2026-09-13，G4 定性收官）：+1 pass（`tests/zfn-fs-write.zig`：z_fn 内真实 fs
> create/write/close + defer，显式 `anyerror!void`），用例数 344→345；tests-bug 106→103
> （G4 三例经定性为“推断错误集限制”后移入 tests-reject 作 tentative NYI 钉，见 item 21）；
> reject 24→27（24 守卫 + 3 NYI 钉，已全量复验 27/27 且注解对账 0 mismatch）。本批 tests 侧只做
> kw 验证（单用例新增，无源码改动），全量留待下次源码改动时复核。
>
> 增量（2026-09-13，G2 分拣收口）：+7 pass。G2 全组 24 例经定性为 **spec 1.1 台面账**（AstGen 词法扫描
> 要求 z_fn 必含 `z_call`/`@yield`，无挂起点的 z_fn 本就不合法），处置：7 例修好转绿
> （`basic-done`/`basic-return`/`const-deref-binding`/`nested-3level-nosusp`/`spin-handshake-poll`/
> `zfn-loop-plain-call`/`zfn-loop-std-call`；其中 const-deref 证明 V75 那个 `const v = p.*` 类型推断 bug
> 已消失）， 8 例删除（与保留例近乎重复，或属已修的 nested-generic ArrayList 崩溃的隔离探针），
> 8 例改归 G1（补齐 helper 的 marker 后暴露它们本就是 mix 形状），1 例改归 G5。用例数 345→352；
> tests-bug 103→88（87 拒绝 + 1 runfail，已全量复验）。
>
> 增量（2026-09-13，G3 z_yield 族前两例）：+2 pass（`atomic-store-cross`、`asm-cross`：两者同一根因——
> `RefWalker` 不认识该 tag 的 Ref 布局（原子存 = `.bin_op`；内联汇编 = extra 里的 outputs+inputs Ref 表），
> 保守弃权 `ok=false` 被叶子的跨界扫描当成拒绝 → 整函数静默 decline → marker 泄漏；补齐后转绿），
> 用例数 352→354；tests-bug 88→86（85 拒绝 + 1 runfail）。双模式全量均已复验。
>
> 增量（2026-09-13 晨，G3 z_yield 族续）：+1 pass（`cancel-basic`：叶子侧 `z_task` 就地改写只扫**顶层 body**，
> 而 `@task().canceling` 的 `z_task` 嵌在 `if` 臂的 block 里 → 叶子虽 `plant-ok`，`assertLowered` 发现残留
> marker 后回滚；改用递归体成员收集（`collectBodyTagged`）转绿，用例断言按运行时 `.canceled` 终态对齐）。
> 用例数 354→355；tests-bug 86→85。另：`vector-shuffle-splat` 的 walker 放行尝试被实测判为**静默错码**，
> 已回退（登 item 23）；三个非标量跨挂起例经配对探针定性为**值规则 NYI**（`leafNarrowGate` 只准入标量
> 跨挂起，见 G3 z_yield 小节分类表与 item 24）。
>
> 增量（2026-09-13 午，G3 z_resume 族清空）：+2 pass（`stress-100-tasks`、`task-alloc-count`）。
> 根因不是叶子也不是调度，而是 **actor 身份没有载体**：驱动的 callee 必须静态已知，旧实现靠“同一体内
> `try @spawn(...)` 的链式反查”解决，任务指针一旦过运行时容器（数组/字段/循环变量）就链断 → 驱动阶段
> 静默放弃 → 全部 marker 泄漏。修法照 `docs/zpass-final.md` §3（2026-09-05 定案、漏实施）：`Task` 加第 4
> 字段 `entry`（擦除的 actor 地址，spawn 写入、drive 读取），驱动改为**间接调用**（callee 类型 = 擦除签名，
> `is_z_fn=false` ⇒ 只传 `(task, frame, result)` 三个指针，不再重传用户形参——同 ABI 收窄口径）；驱动输入集
> 全部从**任务值类型**推导（帧偏移/状态 union/结果载荷/entry），因此任务指针来源任意。
> 用例数 355→362（两例转正 + 五个钉子：`resume-task-in-array`、`resume-cross-function`、`cancel-cross-function`、
> `resume-task-in-struct`、`resume-in-defer`，覆盖任务指针的容器/形参/跨函数/取消变体，以及“驱动层原语在
> defer 内可用”（与 `@yield`/`z_call` 在 defer 内被禁形成对照；后两例的 defer 覆盖由 `tests-reject/` 新钉
> `rej-defer-zcall`/`rej-errdefer-zcall` 补齐，reject 27→29）；tests-bug 85→83（G3 z_resume 2→0）。
> 双模式全量均已复验（钉子入账后按 kw 复跑）。
>
> **note（ReleaseFast 全量）**：2026-09-13 夜复验：**352 pass / 0 reject / 0 runfail / 0 crash**
> （本夜机制改动后的双模式对齐：`z_lower.zig` 叶子门容忍发散尾 + `llvm.zig` `genBody` 不丢发散尾的
> 同体跟随者；Debug 侧为同树 344 全量 + 新例 kw，逐项一致）。上次复验 2026-09-12：342 pass
> （Debug 同水位一致；`ZIG_CO_ZFLAGS="-OReleaseFast"` 作用于被测用例编译侧）。更早一次复验为
> 203 pass / 113 reject（item16 后，316 例时与 Debug 一致）。`methodchain-arena-cross` 的预存在崩溃
> （见 item 10）随僵尸槽根治消失（纵深防御见 0a63a989）。probe 双模式 118/13 一致。

| 编译预算 | pass | reject | runfail | timeout | crash | total |
|---|---|---|---|---|---|---|
| 60s（默认） | 342 | 0 | 0 | 0 | 0 | 342 |

> 900s 对等性（曾与 60s 逐项一致）待下轮复验。

**结论：预算已不是判定旋钮。** B1 修前，崩溃例先白跑 300–900s 再 SIGABRT，小预算会把 `crash`
显示成 `timeout`（900s 见 68、300s 见 10、60s 见 2）；B1 修后剩余各例均在预算内快速失败，
B2/B3/B4/B5 修后仍如此（60s 与 900s **逐项一致**，`timeout=0`）。默认值 60s 即可，无需再调大。

> 历史记录（B1 修前，已不适用）：134 pass / 114 reject / 4 runfail / 68 crash；预算只影响
> 崩溃可见度，`pass`/`reject`/`runfail` 三项与预算无关。

---

> 增量（2026-09-13，容器准入第二步）：+1 pass（`tests/guard-leadin-cross.zig` 三形状钉子：
> ① 两站之间的安全检查（守卫前导被拼进普通流）② 直筒作用域块包着站 ③ 站间计算值被后站消费），
> 总数 369→370。源码改动两处（均在 `z_lower.zig` 容器规范化）：
> ① 作用域块成员准入允许**嵌套容器**（拼接后它落在顶层，交现有容器识别器处理）；
> ② 新增 `guardShapeOf(..., allow_lead_in)`：扫描侧只认"体=单分支"的窄守卫，规范化侧认宽形
> （前导 = 操作数重算 + 比较），把前导**拼进普通流**、守卫**缩回窄形**。这是必需的：守卫内部引用被
> `inGuard` 豁免 spill 登记，该豁免只在"引用均来自本段"时成立；先前直接放宽守卫识别导致
> `LLVM ERROR: Instruction does not dominate all uses`（探针 O 抓到），故改为先归一化。
> 实测：tests 369→370（Debug/ReleaseFast 各全量）；bug 79 例保持 `78 reject + 1 runfail`、**crash=0**，
> 双模式一致。**残余**：`shadowed-const-cross` 的最后一根刺已收敛为 P1 形状 =
> "尾 `z_ret` 的操作数是**跨段计算值**"（二分探针中 P1 唯一失败，P2/P3 通过），记入施工图 §5.4。

> 增量（2026-09-13，容器准入第三步 = P1）：+1 pass（`tests/cross-segment-tail-value.zig`：非 void 任务的
> 尾返回消费"首次挂起之后算出的值"），总数 370→371。源码改动一处：站位实参的"即时前驱用户集限制"
> （`z_lower.zig` 7577 附近）原本要求该值的**其他用户都落在同一段**，尾返回 `user == survey.z_ret` 被误杀；
> 下游（7695 附近）本就有"尾返回 → val-spill 登记（load 落在支配 result_store 处）"的完整设计，故只需放行。
> 双模式全量：tests **370**（Debug/ReleaseFast）+ 新铉子单例双模式 PASS；bug 79 例保持
> `78 reject + 1 runfail`、**crash=0**，双模式一致。**`shadowed-const-cross` 仍留账**：现在 survey 四阶段
> 全过、`plant-flat` 已跑，被 `assertLowered` 兜底回滚（`zassert: dangling operand ref %42` at
> `dbg_var_val %6` = emission order）——详见施工图 §5.4。
> 附：本步为定位门位，在 survey 增设 4 个 stage tracer（`spill-registration` / `marker-gate` / `child-ty` /
> `task-ty`，`--debug-log z_lower` 可见），落地账本已 booked 的"后扫描门拒绝接 tracer"。

> 增量（2026-09-13，容器准入第四步 = dbg 延后发射，`shadowed-const-cross` 转正）：+1 pass，
> 总数 371→372；tests-bug 79→78（G3 14→13）。源码改动一处（`z_lower.zig` `plantPrepare`）：
> dbg family（`dbg_var_ptr`/`dbg_var_val`/`dbg_arg_inline`）从 "Keep passthrough" 前缀**延后到
> 序言与重写块之后、dispatch 之前**发射。根因：pass2 对**操作数为 `.arg`** 的 dbg 一律 `continue`
> （钉在顶层），而 `params-take-frame` 重写又把该操作数换成**序言里新建的 load**，导致
> `dbg_var_val(%0, "v")` 与其新操作数**逆序** ⇒ `assertLowered` 报
> `dangling operand ref %26` at `dbg_var_val %6` 并回滚（`plant-flat` 已跑、无错码）。挂到
> segment / `pre_code` / straight-alloc 的 dbg 不受影响（仍随容器走，`attached` 判定保留）。
> 实测：tests **371**（Debug/ReleaseFast 各全量）+ 转正例单例双模式 PASS；bug **77 reject +
> 1 runfail + 1 pass**、**crash=0**，双模式一致。

> 增量（2026-09-13，容器准入第五步 = **嵌套早返回容器·切片 ①**，`errdefer-cancel-cross` 转正）：+1 pass，
> 总数 372→373；tests-bug 78→77。机制见施工图 §5.8：**不泛化 `earlyRetOf`**✗，改为“**嵌套早返回就地重写 +
> 容器照原样发射**”——识别 `.@"try"`（体内无 marker、以 `ret`/`ret_safe` 收尾、体允许集 = `nestedExitDataOk`
> + store/call 族），发射期把 `ret` 换成 `[store(result_ptr, 载荷), z_br(DONE)]`，容器本身仍作单一 SSA 定义
> （无需 spill/join/label）。三处踩坑已落账：① `borrowBody(sema, end, len)` 的 `end` 是**体起始**偏移
> （误当结束 ⇒ 读到保留区 `0xAA` 未定义填充并崩在 `tags[...]`）② `segFlowHolds` 需把**容器体成员**当作
> 该段成员（否则 marker 使用点门拒：`%7 = unwrap_errunion_err(%6)`）③ 准入放宽走专用谓词
> （`nestedExitDataOk`，沿用 `loopArmDataOk`/`compScalarDataOk` 拆分风格），不动 `compPureData`。
> 实测：tests **373**（Debug/ReleaseFast 各全量）+ 转正例单例双模式 PASS；bug **76 reject + 1 runfail**、
> **crash=0**；reject 37/37 + 两工具绿。切片 ②（裸顶层 `switch_br`）未做。

> **增量（2026-09-13 夜，臂内交付 = arm continuation 第一片）**：`zcall-in-if-return` 转正 ✓ ⇒ tests **373→374**、
> tests-bug **77→76**（75 reject + 1 runfail ✓）。
> 机制 = **臂路的每路径结果投递**（施工图 §5.5b ✓；实施 = `z_lower.zig` 12 处改动 ✓）：准入放行“**无站臂**（仅 dbg +
> 一条 `br` 出容器 ✓）”“**非 void 子结果**（且 `child_r_ty == result_ty` ✓）”“**臂尾 `[dbg*, ret(操作数 = marker)]`** ✓”；
> 发射侧给交付臂的 `compChildCall` 传**函数结果指针**（由 carrier 派生 ✓，与直路 `site_res` 同源思路 ✓）、该臂跳过常量投递 ✓；
> 无站臂拿到一段合成段（`label → 派生结果指针 → store 尾常量 → z_br(DONE)` ✓）。
> 验收：双模式全量 **374/374** ✓ + reject 37/37 ✓ + 注解对账 `OK` ✓ + 守卫覆盖 `gaps=0` ✓ + bug **76**（crash=0 ✓）。
> **新能力**：pass 首次支持“臂内 `ret` 的每路径交付” ✓。剩余同族：`branch-promote-if-else` **已完成（2026-09-14，D-1b 落库见下 ✓）**、
> `net-retry` / `zcall-switch-enum-payload`（switch 臂版 ✓，§5.5b 已列清单 ✓）。

> **增量（2026-09-14，D-1b 落库 = arm continuation 第二片）**：`branch-promote-if-else` 转正 ✓ ⇒ tests **374→375**、
> tests-bug **76→75**（74 reject + 1 runfail ✓）。
> 机制 = **load-tail 交付的初值成员**：准入侧此前已全通，唯一的墙是纯形状分区门要求 pre-segment 只含行号，
> 把交付槽的常量初值 `store` 拒了。一次构建定案：嫌疑门（尾不对齐）无打印即证否，真凶是 `decline step=pre-seg member=7`。
> 修法是在该门放行“常量 rhs 且 dest == 已准入交付槽（由 `survey.load_tail` 的 load 操作数推导）”的 store——
> 白名单已证该槽只写不读，var-framing 改写换其 dest，pre-segment 原文发射。
> 验收：双模式全量 **375/375** ✓ + reject 37/37 ✓ + 注解对账 `OK` ✓ + 守卫覆盖 `gaps=0` ✓ + bug **75**（crash=0 ✓）。

> **增量（2026-09-14，D1 混用迁移 = 继承资产对齐新 spec）**：用户裁定 **A 维持禁令**，62 个混用 specimen
> 按 spec §13.4 等价改写（裸 `@yield` 包成 `yield_leaf` 再 `z_call`）⇒ **32 例直接转绿**（tests **375→407**）、
> tests-bug **75→43**。**挂起次数不变**（`z_call` 只是连接器，停车由叶的 `@yield` 负责）⇒ 断言一律未改。
> 工具：`work/tools/{zfn_bodies,census-mixed-zfn,rewrite-mixed-zfn}.py`（共享扫描 + 普查 + 幂等改写）。
> 修正：初版扫描器把 `error{...}` 返回类型的花括号当函数体 ⇒ 漏了 3 个混用体，普查数由 77 校正为 **80**，
> 且**全部**只含 `z_call` + void `@yield`（0 捕获值、0 其它原语）。
> 验收：双模式全量 **407/407** ✓ + reject 37/37 ✓ + 注解对账 `OK` ✓ + 守卫覆盖 `gaps=0` ✓ + bug **43**（crash=0 ✓）。
> 详见 `docs/sessions/2026-09-14-d1-mix-migration.md`。

> **增量（2026-09-14，`@spawn` ResultType 用例缺陷清理）**：triage 暴露出一类**纯用例代码错误** —— `@spawn` 目标
> 返回类型不等于 unit 的 `ResultType`（spec 第 68 行：严格相等，Sema 比 interned 类型；缺省 `void`），这种用例
> 永远编译不过。修完 **3 例**（`fmt-allocprint-cross` 的 worker 签名漂移、`multi-comptime-param-cross` 与
> `zfn-comptime-type-zcall-cross` 的多实例硬塞单根类型 meta）⇒ **两例转正**（tests **407→409**）、一例归入 marker 队列。
> 新 lint `work/tools/check-spawn-meta.py` 又发现同源一例（`zfn-loop-spawn-pool`，已修）；留一例待裁定
> （`control-if-else-chain` 撞的是 inferred-error-set NYI，已被三个 reject 钉覆盖）。tests-bug **43→41**。
> 未改源码 ⇒ 只跑受影响关键词，未做全量回归（见用户纪律）。详见同一会话记录 §6。

> **增量（2026-09-14 深夜，形状矩阵 + void 无站臂修复）**：Option 4 的工具 `work/tools/gen-shape-matrix.py`
> 入库 —— 13 个站位置模板 × 14 个结果类型 = **156 例**组合覆盖（生成物 `tests-gen/` 为 gitignore 的派生数据，
> 运行仍走唯一矩阵引擎）。首轮 `pass=29 / reject=125 / crash=2`，两例 ICE 在 `plantFrontAssemble` 的
> “无站臂合成段”：void 结果没有载荷可投递，而该段硬要求尾常量（准入门放行 / 发射侧断言，违反“准入与发射
> 同批落地”✗）⇒ 改为 void 分支只走 `z_br(DONE)`（非 void 仍保留 ICE 兜底）⇒ **两例转 PASS**，新增钉子
> `tests/void-result-arm-return.zig`（站臂 / 无站臂两条路都驱动）⇒ **tests 421→422**；矩阵同时定出两族
> **未记账**形状（`if-both-arms-return`、`if-expr`）与 leaf 侧聚合结果缺口的完整类型清单，代表格入账
> `tests-bug/leaf-aggregate-result-yield.zig` ⇒ **inbox 30→31**。验收：双模式全量 **423/423** ✓ +
> reject 37/37 ✓ + `gaps=0` ✓ + 新在账例首错复验 ✓。**F4 已定性**：catch-join 落地的是**绑定形状**，
> **尾位置 catch 是独立的新形状**（差分实验：先绑定再返回 PASS ⇒ 边界钉 `tests/catch-bound-then-return.zig`，
> tests 422→423）；error-union 结果类型与 catch 机制本身均非原因。基线度量（frame/actor 指令数）与发现全表见
> `docs/discussions/2026-09-14-shape-matrix-baseline.md`。

### 0.2 **在账 0 例** ✓（2026-09-20 盘点核实 ✓：`tests-bug/` 已空 ✓、`tests-fail/` 与 `tests-probe/*.zig` 亦空 ✓）的优先级排序（2026-09-13 初稿／2026-09-14 更新，工作量/依赖口径）

> 用于“bug 专题”排期：T1–T3 不需新裁定；T4 需机制扩展（部分已 booked）；T5 需用户拍板（见 §5.0 D1–D3）。
> 档内按“价值 ÷ 工作量”排序。

| 档 | 内容 | 例数 | 工作量 | 依赖 / 裁定 |
|---|---|---|---|---|
| T1 | ~~`zfn-erru-cancel` 断言改指 `.canceled`~~ **已完成（2026-09-13，D5 已批 (a)）** | 1 | XS | 用例转正为 `tests/zfn-erru-cancel.zig` |
| T2 | **值形状专题**：item 24（`optional-ptr-cross`、`opt-opt-ptr-cross`、`array-union-cross`）+ item 23（`vector-shuffle-splat`） | 4 | M | **已实施（item 24 三例）；item 23 仍待做** |
| T2.5 | **`z_call` 方法语法放宽**：callee 为 `.field_access` 时透传给 Sema 的 `Callee.field`（难点 = 隐藏三参算术要把隐式接收者算进去） | 0（能力项） | S–M | **已批**：排 T2 之后（2026-09-13）；入口与语义见 item 26 |
| T3 | 独立杂项：~~`errdefer-cancel-cross`（`try` 体返回）~~ **已完成（2026-09-13，切片 ①，机制见施工图 §5.8）**、`taggedunion-local-cross`（`switch_br` 各臂返回，切片 ② **已搁置**：根因**已确定** = `7405`「survey 必须有顶层 ret」（与准入/识别器无关 ✗），需 A/B/C 方案之一，见 §5.8）、`labeled-block-break-zcall`（带值块 join，§5.6） | 2 | M | 无；切片 ① = 嵌套早返回就地重写，容器照原样发射；切片 ② 待“无顶层 ret”方案拍板 |
| T4 | 条件站 + 直返变体（item 22 方案 C 已 booked） | 4 | L | 重启需用户点头 |
| T4 | 环内站：`cancel-in-loop`、`control-while-opt-iter`、`control-loop-continue-label`、`multi-task-loop-zcall` | 4 | L（恢复路要跳回环体内部） | 无裁定，同源“组合 lowering” |
| T4 | 内层容器含站：`net-retry` | 1 | M–L（`zEarlyRetOf` 硬禁臂内 marker） | 无 |
| T5 | ~~G1 一体一原语（z_call ∩ @yield）~~ | **0（已结）** | **裁定 A（用户 2026-09-14）：维持禁令**，62 例继承资产按 spec §13.4 等价改写修复：**32 例转正**、30 例转为形状队列；残留混用体 0。见 `2026-09-14-d1-mixing-route.md` + `docs/sessions/2026-09-14-d1-mix-migration.md` | **D1 已结** |
| T6 | **D1 迁移后的形状队列**（新转入 30 例） | 30 | **待逐例定性**（首错已从“设计边界”变为真实形状：多数为 marker NYI，需按形状归入 T4 各行） | 无 |
| T5 | G5 `z_fn` 内 `@spawn` | 1（`zfn-loop-spawn-pool`；`nested-spawn-two-level` 首错现为 marker，仍归此根因） | L | **D2**（与 D1 同一张路由表） |
| T5 | G6 cancel 回卷跳过 defer | 1 | M–L | **D3**（前置 = item 18 崩因） |
| T7 | 杂项：~~spawn-meta 类型不一致 3~~（已清）／ ~~inferred-errset 1~~（已显式化转正）／ net-epoll 缺 import 3 | 3 | XS–S | 无（用例侧修复为主） |

**权威口径 = tests-bug 首错实测的 33 例** ✓（T1–T5 各行沿用旧台账口径，含已转正例与能力项，仅供排期参考；
T6 的 30 例与 T4 的 9 例存在重叠，待逐例定性后归并）。
建议起手顺序：**T6 逐例定性（把 30 例并入 T4 形状族）→ T2（item 23）→ T2.5 → T4 逐族 → T5（待拍板）**。

### 0.3 其余 suite

| suite | 结果 |
|---|---|
| `tests-reject/`（37 例，reverse） | 37 REJECT / 0 其它，全绿 |
| `tests-probe/` | 探针暂存区（1 个在册：`cs-if-fallback.zig` = catch fallback 形状边界，见其 README；不计入 suite 水位） |
| `tests-bug/` | **31 例** triage inbox（D1 混用桶已关闭；spawn-meta 桶 3→0；IES 桶→0；catch-join 首期 5 例转正；return-dispatch 尾 2 例转正；纯派生准入 2 例转正；形状矩阵入账 1 例；分档计数见其 README）|
| ↳ 首错实测（2026-09-14 迁移后 + spawn-meta / IES / net-epoll / catch-join 首期 / return-dispatch / 纯派生清理 / 形状矩阵入账） | G3 marker NYI **29**（27 z_call + 2 z_yield）／ must-contain **1** ／ runfail **1** = 31 ✓ |
| ↳ 形状族定性（T6，逐例追踪） | 6 个独立合成特性：catch 值 join **9→3**（常量 fallback 首期已收 5，见会话记录 §10；剩 `net-retry`／`catch-errswitch-cross`／`fmt-allocprint-cross`，三例各属不同形状）／ 环内站 **8** ／ if·条件位 **5** ／ switch 臂 **3** ／ 表达式位消费 **4→2**（首期 2 例已转正，见 §12.4）／ 尾返回变体（`zfn-erru-nested` 已转正，见会话记录 §11）；非形状项：spawn 语义 **2** ／ leaf 形状 **1** ／ 运行时缺陷 **1**。证据：会话记录 §9 + 2026-09-14 复检（下） |
| ↳ 卫生问题（待处理） | `net-epoll-{basic,errors,fanout}` 三例在 reorg 迁入时未随迁 `lib/`，现以 `unable to load 'epoll.zig'` 告终；补上该 import 后实测均为 G1（探针验证 ✓）；形状改写已完成，只剩 import 本身 |
| ↳ 逐例拒绝点复检（2026-09-14 下午，`--debug-log z_lower` 实测） | **表达式位消费 4 例全部落在纯运算/投影白名单之外**（`popcount`／`struct_field_val`／`ptr_elem_ptr` ×2，即 `ZRematOk` 缺条目，非新机制）——这是当前**最低价**的可收口子；**环内站 8 + if·条件位 5 + switch 臂 3 + `net-retry` = 17 例同源**（站位于容器臂/环体内，恢复路需重入容器内部 = D 本体），逐例补丁性价比低，应先出设计（见会话记录 §12） |
| ↳ 纯派生准入首期（2026-09-14 下午，已施工） | `compRematOk` 补入位内省／元素·字段派生／指针谓词族 → **`bitops-u64-cross`、`structarray-elem-cross` 转正**（tests 419→421）；两例同一族的仍停在下一道门：`arraylist-local-cross` = `block{loop}`（环内站）、`stress-bigframe-manylocals` = 纯容器体内嵌块（嵌套容器）；诊断与证据见会话记录 §12.4 |
| ↳ 降层错误与形状组合爆炸研究（2026-09-14 晚，待拍板） | 实测：`z_lower.zig` 13288 行／`plantSurveyShape` 2070 行、33 个形状字段＝10 族、发射代码 268 处形状查询、每 1–2 例 ≈ 150–340 行。对照 LLVM/GCC/Rust/zig-0.10.1（均在已展开 CFG/MIR 上做变换 + resume index switch + 跨挂起值进帧）→ 定位为**降层错误**（在结构化 AIR 上做 CFG 级协程劈分）。inbox 30 例中 17 例同源（其余 13 例为普通缺陷，不计入重构理由）。建议先做阶段 0 spike 以数据定去留。见 `docs/discussions/2026-09-14-uniform-lowering-study.md` |

---

## 1. 编译器功能面 bug（P0，阻塞 `tests/` 转绿）

4 个 crash 的签名归并（每例取栈顶首个可识别帧）：

| 编号 | 签名 | 例数 | 性质 |
|---|---|---|---|
| **B4** | `codegen/llvm.zig:9949` `resolveInst`（`air.value` 为 null） | 3 | slice 参数/写回 |
| **B5** | LLVM `Instruction does not dominate all uses!` | 1 | `zip-for-cross` |

### B1 已修：`writeBodyAt` 悬垂借用（原 53 例）

**原诊断（`findUnskippedRec` 无限递归）不成立**：该函数有 depth 上限 8。真实栈顶是
`index out of bounds: index 2863311530`（`0xAAAAAAAA` = Zig debug allocator 的释放内存填充值）。

根因在 `z_lower.zig` `writeBodyAt()`：`other_arm` 是从 `sema.air_extra.items` 借用的切片，
随后的 `sema.addExtra(...)` 可能 realloc 掉 `air_extra` 使其悬垂，再 `appendSliceAssumeCapacity`
就把释放内存（`0xAA`）拷进了 AIR body → `tags[0xAAAAAAAA]` 越界。修法：在 `addExtra` 前把该臂
拷进自有 `ArrayList`。

效果：crash **68 → 16**，pass **134 → 182**（详见 `docs/archive/2026-08-13-progress-stage1-log.md`）。其余 ~30 个变异点经逐一
核对，均用自有缓冲或已先拷贝，此为唯一遗漏点。

### B2 已修：var-framing 的 alloc 枚举越出 body 树（原 9 例）

**根因不在一处扫描，而在扫描域。** 三处 var-framing 扫描（`zLoopSiteOf`、`zLoopBodySiteOf`、
`lowerLeaf`）都遍历**整个 `air_instructions` 数组**找 `tag == .alloc`，而 Sema 会往该数组追加
**不属于任何 body** 的指令，其中一条恰好 tag 为 `.alloc`：通用函数调用为每个运行期参数生成一条
类型载体（`Sema.analyzeCall`：“We need a dummy instruction with this type … it will never be
referenced at runtime”），其 `.ty` 字段装的是**参数类型**而非指针。于是 `childType()` 去求
`usize` 的元素类型，撞 `InternPool` 的 `unreachable`。

**为何不能用“顺手判个指针类型”了事**：重写侧（`lowerLeaf` 尾）同样扫全表把 alloc 的用户换成
帧槽指针，而装配侧对 `.alloc` 一律跳过（原指令已删）。**漏注册一个真 alloc = 留下悬空 use =
静默错编**；而指针形状的哑指令若被当作 alloc，会白占一个帧槽（pointee 为 comptime-only 类型时更坏）。

**修法：把枚举域从“全指令数组”收紧为“body 树”。** `Air.getMainBody()` 是 `air_extra` 里的
**索引列表**，哑指令不在其中 ⇒ body 树是精确判据（var 本就只能声明在 body 里）。新增共享收集器
`collectBodyAllocs`，DFS 覆盖全部携带 body 的 tag（`block`/`loop`/`dbg_inline_block`/`cond_br`/
`try`/`try_cold`/`try_ptr`/`try_ptr_cold`/`switch_br`/`loop_switch_br`），最后**按指令序排序**，
使帧槽编号在集合不变处逐位保持原样。

效果：crash **16 → 7**，pass **182 → 185**、reject **117 → 123**（+3/+6 = 消解的 9 例，
无一是误伤）。9 例中 3 例转 pass（`alloc-free-cross`、`crypto-random-cross`、`sort-slice-cross`），
6 例转为干净 REJECT（`TODO (LLVM): z_yield/z_call marker reached codegen`，即下一层未实现形状
暴露，与 B1 修后同一模式）。原记录的“F1 族 / print-in-z_fn 假设”**不成立**：崩溃与 print 无关，
trigger 是通用调用的运行期参数。

### B3 已修：z_fn 用户形参的 by-ref 表示（原 3 例）

**根因在 ABI 降型与 `airArg` 造值的不一致。** actor ABI 只把尾部 `(task,frame,result)` 降型，
**前置用户形参在 LLVM 原型里没有对应形参**，`airArg` 为此造一个 undef 顶替。但它造的是
**按值 undef**，而目标层的约定是：**Zig 侧 by-ref 的类型，其 AIR arg 值是指向该类型的指针**
（`codegen/llvm.zig` 参数降型里，`.byref`/`.byval` 两条路径均如此：by-ref 类型保留指针，
其余从指针里 load）。于是每逢 by-ref 消费点就与预期不符：

| 例 | 消费点 | 结果 |
|---|---|---|
| `methodchain-arena-cross` | `%8 = call(<fn (mem.Allocator) …, [%0])`，而 `mem.Allocator` 是 struct ⇒ by-ref | 形参是 `*mem.Allocator`、实参是按值 undef ⇒ `callInner` 断言 |
| `opt-if-capture-orelse` | `%11 = is_non_null(%0)`，`?u32` 的 `isByRef` = true | `optCmpNull` 做 `gepStruct` 需指针 ⇒ `loadAtomic` 断言 |
| `zcall-switch-enum-payload` | `get_union_tag` 对 `%0: Ev`（union ⇒ by-ref） | 同上 |

三者是**同一个 bug**。修改点：`airArg` 的 z-pass 分支按同一谓词 `isByRef` 造指针形 undef
（`pt.singleMutPtrType` + `lowerType`，与 2637 行 debug 形参的既有写法同源）。

**为何 undef 够用**：z_lower 要么把用户 arg 的用处改写成帧载入（真正降低时无任何 use），
要么放弃降低、把 body 留给标记拒绝。**崩在前者**是因为拒绝发生在更后的标记处，而已有的
by-ref 消费点先撞上错误类型——所以本修把 3 例从 crash 变为**干净 REJECT**
（`z_call marker reached codegen`），而非让它们通过。

效果：crash **7 → 4**，reject **123 → 126**，pass 不变（185）⇒ 无一是误伤。

### B4/B5 已修：最后 4 例 crash 清零

| 例 | 签名（修前） | 根因 |
|---|---|---|
| `comptime-const-arg-alt` | `codegen/llvm.zig:9949 resolveInst`（`air.value` 为 null） | **z_spawn 序幕插入点过早**：锚在 alloc 位置，但序幕要读全部用户实参，而 slice 实参（`array_to_slice`）物化在 alloc 之后，于是序幕按 SSA 读了一个尚未定义的指令 |
| `slice-param-mut-cross` | 同上 | 同上 |
| `slice-return-writeback` | 同上 | 同上 |
| `zip-for-cross` | `Instruction does not dominate all uses!` | **循环前缀跃过点未分类**：回边重入落在容器之后，循环体里容器之前的前缀 def（for 脱糖的索引 load）在 resume 路上未执行，却被容器之后的成员读取；leaf 的跨界分类未覆盖此形状（compositor 侧的 `loopArmCrossingsOk` 早已处理同形） |

修法各一：B4 把插入点改为“alloc 与同体实参定义位置的最大者”；B5 新增 `LoopRegion`
（迭代区快照）+ `collectLoopRegions`（从挂起向上爬定位容器），前缀 def 入候选、容器之后的用点
归 R 区跨界，store 由 splice **在臂头发射**（前缀不在被重建的臂内）。详见 `docs/archive/2026-08-13-progress-stage1-log.md`
末两节。

> 修前的一份错误诊断（“F1 族 / print-in-z_fn 假设”，B2 一节已否定）与另一份误导向猜测
> （B5 “与 §7.53 同族：通用 def 用点漏投影”）均记录在各节：前者与 print 无关，
> 后者分类已正确、真因在支配关系。两者的共同学训：**先 `--verbose-air`，再读分类代码**。

### B6 其余功能缺口（非 crash，但堵用例）

- F2：leaf 内 `@task()` → 干净拒（`z_yield marker NYI`），可用 resume-arg 信号范式绕过。
- 126 个 reject 中的 `TODO (LLVM): z_yield/z_call marker reached codegen (z_lower NYI)`
  族与 `z_fn cannot mix z_call and @yield` 族，属明确的未实现形状（fail-fast 设计，非缺陷）。

---

### B7 **已修**（2026-09-20 发现 ✓ / 2026-09-20 修复落地 ✓）：`Task.ctx` 从不初始化 ✗

* **一行摘要** ✓：`@spawn` 写头的 `canceling`/`state`/`entry`/`frame_off`/`alloc_size` ✓ 与帧的 `pc`/参数 ✓，**但从不写 `ctx`** ✗ ⇒ root `ztask_traits` 带**数据字段**（含默认值 ✓）时，`@task().ctx.<field>` 读到分配器原始字节 ✗（探针实测 `0x0` vs 期望 `0x5A5A5A5A` ✗、`runfail=1` ✓）。
* **对标源** ✓：`~/ztask/src/z_task.hpp` 的 `z_spawn` = `new (std::nothrow) T{ctor_args}` ✓ ⇒ 用户任务对象**被构造** ✓（成员初始化器生效 ✓）；port 侧应为 **`Context{}` 默认初始化** ✓。
* **根因** ✗：`z_lower.zig` spawn 初始化处的注释把“分配器未初始化内存”当作默认值 ✗（Zig 字段默认值不必为零 ✗，分配内存也不保证为零 ✗）；`z_lower.zig:68` “userdata (user-owned, never addressed)” ✗ 与“用户要读它”直接冲突 ✓。
* **修法** ✓（用户 2026-09-20 已裁定 ✓）：
  * **缺默认值 ⇒ spawn 编译错** ✓（与上游一致 ✓ —— 直接复用 `Sema.structInitEmpty` ⇒ 报的就是 Zig 自己的 `missing struct field: {f}` ✓，`Sema.zig:20278`/`:20611` ✓）；
  * **实现分工** ✓：Sema 在 `@spawn` 站点造 `Context{}` ✓（langref：字段默认值**在 comptime 执行** ✓ ⇒ 可直接得到 ref ✓）⇒ 随 `@spawn` AIR 负载递给 pass ✓ ⇒ pass 在 `task_init_insts` 里 `store` 进 `z_task_field_ctx` ✓（零尺寸可跳过 ✓）；
  * 配套 spec 补句 ✓ + `docs/z-guide.md` 一行 ✓ + 探针转正为 `tests/spawn-userdata-default.zig` ✓（钉住“默认值非零” ✓，2026-09-25 随命名统一加 `spawn-` 前缀）；
  * **★ 增强（已批准要做 ✓）**：`@spawn` 增**可省尾参** ctx ✓（`@spawn(alloc, actor, args, ctx)` ✓；省略 ≡ `.{ }` ✓）；机制 = `BuiltinFn.list` 的 `param_count: ?usize` 支持 `null`（变参 ✓，先例 `@TypeOf` ✓）+ `@spawn` 分支显式校验 3..4 ✓；详 `docs/sessions/2026-09-20-userdata-uninitialized.md` §2 第 5 条 ✓、路线图 **A6** ✓。
* **✅ 落地（2026-09-20 ✓，提交 `feat(spawn): initialize the task head's user data from the traits type` ✓）**：Sema 在 `zirZSpawn` 用 `structInitEmpty` 造值 ✓（`ZTaskInfo` 增 `ctx_ty` ✓；`getZTaskInfo` 里先校验 traits 类型为 struct ✓，且在命名空间查找**之前** ✓ ⇒ 保证第一条错误 ✓）；`Air.ZSpawn` **追加** `ctx` ✓（旧偏移 `+1`/`+2` 不动 ✓）；pass 增 `z_task_field_ctx`（+ `TaskHead.resolve` 按名证明 ✓）、`Walker` 3 槽 → 4 槽 ✓、spawn 站 `store` 进 `task_init_insts` ✓（零尺寸跳过 ✓）。
  钉子 ✓：`tests/spawn-userdata-default.zig` ✓（钉“首驱前已就位” + “挂起后仍对” ✓、标记非零非 `0xaa` ✓）、`tests-reject/rej-spawn-userdata-no-default.zig` ✓、`tests-reject/rej-spawn-userdata-non-struct.zig` ✓（后者由 **guard 覆盖门**逼出 ✓）。
  水线 ✓：`tests/` **496/496** ✓、reject **44/44 + 七关** ✓（`gaps=0` ✓）、单测 **58/58** ✓、矩阵 **156/156** ✓；矩阵 metrics **Δ0** ✓（口径是 actor 体 ✓，新指令在 caller ✓）。详档 `docs/sessions/2026-09-20-userdata-uninitialized.md` §4 ✓。

**仍开着** ✗：显式第 4 参（路线图 **A6** ✓）；头/帧字段**初值审计**（含子帧 `pc` 疑点 ✓，同上档 §3 ✓）。

### B8 **已修**（2026-09-21 发现并落地 ✓，公司机器 ✓）：typed 交叉断言在 ReleaseFast 形状下**假警报** ✗

* **现象** ✓：`ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` ⇒ `stress-bigframe-manylocals` **编译器 panic** ✗
  （`flat cfg visitor missed ref: user=… tag=alloc word=…` ✓，断言在 `flatCfgAllocStaysOnStack` ✓）；
  而 **Debug 模式 501/501 全绿** ✓ ⇒ 是 AIR 形状差异暴露的 ✓（不是修法的错 ✗）。
* **根因 ✓**（诊断打印实测 ✓）：`flatCfgDataHoldsRef` 逐**字节**扫前 8 字节 ✗ ⇒ 针 `toRef(idx)`（`0x80000000|idx` ✓）
  会由**两个字段拼接**而成 ✗：实测 `alloc` 的 `ty_pl` = `{ty: Ref, payload: u32}` ✓，字节 `e5 08 00 00 80 f7 51 37` ✓
  只有**偏移 1** 处凑成针 ✗，**对齐偏移 0/4 都不是** ✓ ⇒ 不是 walker 漏槽 ✗，是扫描自己造的巧合 ✗。
* **修复 ✓**：扫描步长改 `@alignOf(Air.Inst.Ref)` ✓（只扫自然对齐偏移 ✓）—— 依据：`Air.Inst.Data` 成员全是普通
  struct/标量 ✓、无 packed / `align(1)` ✓（已 grep 核实 ✓）⇒ `Ref` 字段必然对齐 ✓，错位命中只可能来自拼接 ✗。
  **行为中性 ✓**：该函数只喂给守卫 ✓（panic/log ✓）、不参与决策 ✓。
* **验收 ✓**（干净树 ✓）：ReleaseFast **501/501** ✓（单例先验 ✓）、Debug **501/501** ✓、单测 **58/58** ✓、
  reject **49/49** ✓ + 八关 ✓、矩阵 **156/156** ✓。
* **两处如实记 ✗**：① 该 panic 的**参数字串会被 panic-in-panic 吞掉** ✗（`Panicked while dumping inner panic stack` ✓），
  且 harness 日志会截掉 panic 之前的输出 ✗ ⇒ 守卫的“响亮”目前打折 ✗（本次靠写文件才拿到现场 ✓）；
  ② 该守卫在 **Debug 编译的编译器**里 panic ✓，但在 **ReleaseFast 编译的编译器**里只 `log.debug` ✗
  ⇒ 真漏槽时是**静默错决策** ✗ —— 可选加固 = 命中即**降级进帧** ✓（保守方向 ✓；会改决策语义 ⇒ 需拍板 ✗）。
* **教训 ✓**：`-OReleaseFast` 会改变 **AIR 形状** ✓ ⇒ 形状敏感的断言（尤其“遍历/扫描类” ✓）**必须**在 ReleaseFast 下也跑一次 ✓ ——
  这正是 `conventions.md` §2 的那条例外 ✓，本轮它真的抓到了东西 ✓。

### 操作数走查表 × `Air.Inst.Data` 的构建期锁步（2026-09-21 ✓，落地 `0db41d54` ✓）

* **动因 ✓**（本轮核实的四路 × 两类矩阵 ✓）：**类 A「未分类」**（walker 自知 `ok=false` ✓）四路全安全 ✓
  （alloc ⇒ `.visitor` 降级进帧 ✓；marker/container ⇒ `return false` 进帧 ✓；spill 两处 ⇒ `decline` ✓）；
  **类 B「静默漏读」**（walker 自以为知道 ✗）此前**只有 alloc 路径**挂了 typed 交叉检查 ✓
  （`flatCfgDataHoldsRef` 全库仅 `:4291` 一处调用 ✓）。类 B 的通道 = `memberOperands` 只认“**恰好**
  `Air.Inst.Ref`”的**直接**字段 ✓（`:1444` `if (field.type != Air.Inst.Ref) continue;` ✓）⇒ 上游若把
  Ref 放进聚合（`[2]Ref` / 嵌套 struct ✗），走查看不见 ✗ ⇒ 留栈/槽级/溢出四类决策**都会**做错 ✗
  且**毫无报警** ✗。
* **做法 ✓**（`z_lower.zig` Part 15 末 ✓）：comptime 枚举 `Air.Inst.Data` 成员 × 字段 ✓ —— ①字段“深处
  含 Ref”却不是恰好 `Air.Inst.Ref` ⇒ `@compileError` ✓；②`Air.Inst.Index` 字段必须列在**具名容器
  清单**里（`br.block_inst` ✓ → `flatCfgBrNamesContainer` / `assertEmitOrder` ✓；`repeat.loop_inst` ✓ →
  `assertEmitOrder` ✓）⇒ 新增即红 ✓ —— 列它的时候就是决定“规则怎么读到它”的时候 ✓。
* **双向实测 ✓**：真 `Data` ⇒ 构建绿 ✓；注入合成成员
  `union { nested: struct { inner: struct { operand: Air.Inst.Ref } } }` ⇒ 构建以
  `Air.Inst.Data field the operand walk cannot reach: nested.inner` **精确点名而红** ✗ ✓；
  **回退后重建指纹 `d2fea655…` ✓ = 与落地版逐字节一致 ✓**。
  另记 ✗：第一版注入少了一层（`union { nested: struct { operand: Ref } }` ✓）⇒ **不报** ✓ —— 这不是门的
  错 ✗，而是**正确语义** ✓（struct 成员的**直接** `Ref` 字段本就是操作数 ✓）；两版合起来正好双向钉住语义 ✓。
* **验收 ✓**（干净树 ✓）：单测 **60/60** ✓（一条钉“真 `Data` 零违规” ✓、一条钉“嵌套 Ref 会被报出” ✓）、
  Debug **501/501** ✓、ReleaseFast **501/501** ✓、reject **49/49 + 八关** ✓、矩阵 **156/156** ✓；
  metrics **Δ0** ✓（`frame_bytes` 8072 ✓ / `actor_insts` 14105 ✓ / `actor_blocks` 4201 ✓）—— 纯编译期 ✓，行为中性 ✓。
* **诚实边界 ✗**：**现语料全绿不构成“walker 表完整”的证明** ✗ —— ①旧的 typed 守卫只在 **alloc 目标**的
  `!refs.found` 分支跑 ✓ ⇒ 与 alloc 无关的 marker/container 漏读在语料上**观测不到** ✗；②它只看
  **8 字节 Data 载荷** ✓ ⇒ `air_extra` 里的 ref **不可见** ✗（本次构建期检查同样到不了 extra ✗）。
  未覆盖通道 = ①**tag→成员映射写错** ✗、②**layer-2 `extra` 偏移错** ✗ ⇒ 建议工具 = **测试级差分** ✓
  （拿上游自己的操作数枚举 `src/Air/Liveness.zig` / `src/Air/print.zig` 当独立第二意见 ✓，零运行期成本 ✓，
  也不把未核实的布局接进决策 ✓）。
* **加固评估（用户 2026-09-21 询问后的结论 ✓）**：原提的 (a)「typed 检查补进 marker/container/spill」✗ 与
  (b)「集中式前置位图」✗ **本轮都不做** ✗：(b) 是为一条罕见路径造机器 ✗；若将来仍要在**已发布编译器**
  里留运行期保险 ✓，只加 **marker/container** 两处（保守动作 = 进帧 ✓，只花帧字节 ✓），**不加 spill** ✗
  （它的保守动作是 `decline` ✗ ⇒ 可能变成编译拒绝 ✗，而 `ok=false` 那档它本来就已经 decline ✓）。

### 操作数走查命中：全路径响亮化（2026-09-21 ✓，落地 `b8c0e584` ✓）

* **范围 ✓**（本轮清点 ✓）：`flatCfgWalkUser` 共 12 站 ✓、直呼 `walker.visit` 共 8 站 ✓；凡是**会读
  `found`** 的站全部加护栏 ✓，并补上**只看改写、从不看 `found`** 的三处重定向环 ✓
  （param ✓ / alloc ✓ / ret-ptr ✓，均在 `flatCfgEmitPlan` ✓）。
* **保守动作随规则定 ✓**：alloc ⇒ **降级进帧** ✓（新 demote 原因 `missed_ref` ✓，登记进普查 ✓）；
  marker ✓ / container ✓ ⇒ `return false`（进帧 ✓）；溢出集合 ✓ / 计划读 ✓（`return .find` ✓）/ 站改写 ✓ /
  试降级替身 ✓ / 计数读 ✓（`return null` ✓）⇒ `decline` ✓（= 编译中止 ✓，响亮 ✓）。
* **报告通道 = `log.err` ✓**（不是 `log.debug` 也不是 `log.warn` ✗）：探针实测 ✓（档位映射同 `main.zig:49`）
  Debug ⇒ 四档全出 ✓；ReleaseSafe/ReleaseFast ⇒ info/warn/err ✓；**ReleaseSmall ⇒ 只有 err** ✓
  ⇒ `log.warn` 在 ReleaseSmall 下**会被丢** ✗，只有 `log.err` **永不筛掉** ✓（`logFn` 的两条过滤条件都不触及 err ✓）。
  消息带 `user / tag / target / word` ✓ —— 这同时完成**加固②**：不再走 panic ✓ ⇒ panic-in-panic 吞参数 ✗ 的问题消失 ✓。
* **注入判别实验 ✓**（typed 检查恒命中 ✓，构建 `26a3961e…` ✓）：`pass=4 / reject=497 / runfail=0 / crash=0` ✓；
  **497 条 decline 全部留下日志** ✓（621 行 err ✓、497 个日志文件 ✓）、4 个 PASS 用例**从未触及**护栏 ✓（0 行 ✓）
  ⇒ **没有任何一条命中是静默的** ✓。对照旧版 ✓：同一注入下 Debug 档编译器会**崩** ✗、ReleaseFast 档编译器**什么都不说** ✗。
  回退 + 重建后指纹 `054365b3…` ✓ = 与注入前逐字节一致 ✓。
* **验收 ✓**：Debug **501/501** ✓、ReleaseFast **501/501** ✓、单测 **60/60** ✓、reject **49/49 + 八关** ✓、
  矩阵 **156/156** ✓、metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓）；两轮全量日志里消息出现 **0 次** ✓
  ⇒ 真实代码上**零假阳性** ✓。
* **诚实边界 ✗**：①两处 `verify` 家族（`assertEmitOrder` ✓、emit-verify ✓）**没有 target** ✓ ⇒ 套不上 typed 护栏 ✓
  （漏读的后果 = **验证变弱** ✗，不是直接决策 ✗）⇒ 要覆盖需先做 (b) 那类“该指令是否含未报告 ref”的前置位图 ✓；
  ②扫描仍只看 **8 字节 Data** ✓ ⇒ `air_extra` 里的 ref 仍在护栏之外 ✓（与上一条同一边界 ✓）。
* **纪律命中 ✗**：本轮在**未提交**状态下用 `git checkout --` 回退注入 ⇒ 把 11 处护栏一并抹掉 ✗
  （指纹掉回 `d2fea655…` ✓）；改正 = 逐字重做同一编辑 + 指纹自证 ✓（→ `054365b3…` ✓）。已记入 `docs/agent-discipline.md` ✓。

### B9 **已登记**（2026-09-25 ✓）：LLVM 后端 15 处真 NYI，语料 0 命中

* **口径 ✓**：`llvm.zig` 共 16 处 `todo(` 调用点 ⇒ 1 处是 `FuncGen::todo` 薄转发 ✓ ⇒ **15 处真 NYI** ✓
  （另 7 处 `zMarkerResidue` 是 marker 兜底 ✓、不算 NYI ✓；共享函数名**不得为单点语义改名** ✓）。
* **四族 ✓**（均属**上游 LLVM 后端**缺口 ✗ 非 z-pass 引入 ✓）：

  * **inline asm 约束/重名（5 处 ✓）** → **已注水证可达 ✓**（2026-09-25 ✓）：
    全在 `airAssembly` ✓。**根因 ✓**：Sema 的 `zirAsm` 只把约束/名字当**字符串**存进 extra，
    **不验证合法性** ✓ ⇒ 非法输入直达 codegen。五处各带最小触发 ✓（形状见下表 ✓）——
    **性质 ✓**：命中即**拒绝非法程序**（compile error）✓，不是"合法程序编译不出来" ⇒ 属
    **上游输入验证放晚**的兜底 ✗ 非能力缺口 ✓。

    | 站点 | 触发形状 | 消息 |
    |---|---|---|
    | 输出约束 / lvalue 侧 | `: [o] "m" (out)` | `unsupported output constraint on output type 'm'` |
    | 输出约束 / 结果型侧 | `: [r] "+r" (-> u32)` | `unsupported output constraint on result type '+r'` |
    | 输出重名 | `: [x] "=r" (a), [x] "=r" (b)` | `duplicate asm output name 'x'` |
    | 输入重名 | `: [o] "=r" (o)` 换行 `: [v] "r" (s), [v] "r" (s)` | `duplicate asm input name 'v'` |
    | 模板未知名 | 模板含 `%[ghost]` 而无该标签 | `unknown input or output name: 'ghost'` |

    **两条复现坑 ✓**（取证时各浪费一轮 ✓）：① 新语法的 input 列表由**第二个冒号**开启 ✓，
    逗号后的条目仍属 output 列表 ⇒ 曾把 input 写进 output 段而**误命中输出站点** ✓；
    ② asm 操作数指向**未被 mutation 的 local** 会被 Sema 拒（`local variable is never
    mutated` ✓），scratch 需赋值两次 ✓。
  * **饱和浮点 `+|` 类（3 处 ✓）** → **已注水证不可达 ✓**：Sema 拒 `f64 +| f64`
    （`invalid operands to binary expression` ✓）。
  * **向量移位标量 rhs（5 处 ✓）** → **已注水证不可达 ✓**：Sema 要 `@Vector(4, u3)` 而非 `u3` ✓。
  * **bitcast 向量↔非 ref 数组（2 处 ✓）** → **已注水证不可达 ✓**（2026-09-25 ✓）：
    链条三环全部钉死 ✓ —— ① 两处都以 `!isByRef(数组)` 为前提 ✓，而 `isByRef(array) =
    hasRuntimeBits` ✓ ⇒ **唯一非 ref 数组是零长度数组** ✓；② 零长度类型无运行期位 ⇒ **Sema
    折叠掉 bitcast** ✓（AIR 实测 `ret_safe(<@Vector(0, u8), .{}>)`，**无 bitcast 指令** ✓）；
    ③ 有值的向量进不了零长数组 ✓（Sema 报 `@bitCast size mismatch ... has 0 bits but ... has
    32 bits` ✓）。非零长数组两条方向都实测**走 by-ref 路径**（AIR 确有两条 bitcast 指令 ✓，
    backend 不命中 ✓）。

* **语料水位 ✓**：502 例 Debug 档日志 `grep "TODO (LLVM)"` = **0 命中** ✓ ⇒ 现有语料打不到任何一处 ✓。
* **处置 ✓**：按 §0 总纲记为**功能面 NYI 排期** ✓（非 §5 语义性拒绝 ✓）⇒ **本轮不动** ✓
  （LLVM-only 目标 ✓；实现这些臂属上游工作 ✓）。**可达性结案 ✓**（2026-09-25 ✓）：**15 处已逐族
  定性** ✓ —— 8 处不可达（饱和浮点 3 + 向量移位 5）✓、**5 处 asm 可达但只拒非法约束** ✓、
  2 处 bitcast 不可达 ✓ ⇒ **本 fork 无"合法程序打不到"的后端缺口** ✓。语料 0 命中亦有解释 ✓：
  z_fn 内的 asm 走 z-pass 发射器、**不进 `airAssembly`** ✓，故 502 例天然打不到 ✓。复查命令 ✓：
  `grep -n "\.todo(" work/zig-src/src/codegen/llvm.zig` ✓（应得 15 真臂 + 1 转发 ✓）。
* **取证副本已撤除 ✓**（2026-09-25 ✓）：10 个临时探针（`llvm-nyi-*` 族 ✓，实测
  `pass=4 reject=6` ✓，verdict 与文件头预期逐条吻合 ✓）⇒ 证伪完成后**随暂存区清空一并撤除** ✓
  （forward 套件不该长期挂 6 个预期编译错误 ⇒ 每次全跑都会误报为过度严格守卫 ✓）；触发形状与
  复现坑已写入本条 ✓，探针本体留在提交 `d6d91959` ✓。防上游漂移的轻量手段 = 上条 census ✓。
* **注水手法 ✓**（可复现 ✓）：`work/zig-src/build/stage3/bin/zig build-exe <probe> -femit-bin=/dev/null
  --cache-dir work/tmp/<cache>` ✓（不用手写完整编译命令行 ✓，不用 `/tmp` ✓；探针已删 ✓）。

## 2. 编译预算与判定（harness 语义）

### H1 已消解：预算不再是判定旋钮

B1 修前，部分崩溃例先白跑 300–900s 再 SIGABRT，小预算把它们显示成 TIMEOUT，因此必须
`ZIG_CO_CC_T=900` 才能看到真实分类。

B1 修后实测（`run-tests.sh -j16`）：**60s 与 900s 结果逐项一致**，`timeout=0`
（B1 修后 182/117/5/0/16，B2 修后 185/123/5/0/7，B3 修后 185/126/5/0/4，
B4/B5 修后 **189/126/5/0/0**）。剩余各例均在预算内快速失败，默认 60s 即可。详见 §0.1。

> 历史记录（B1 修前）：`array-dynamic-index-snapshot` 单跑 41s → CRASH、并行 >60s → TIMEOUT；
> `cancel-in-loop` / `comptime-const-arg-alt` 300s 内未完成、900s 内 → CRASH。

### H2 已修：bash 信号消息污染 verdict 流

- 现象：编译被信号杀死时，bash 追加
  `/…/run.sh: line N: PID Aborted <cmd>` 到作业 stderr，混入 OUT 文件，被解析成一条
  伪 verdict（`$2 == "line"`）→ 会计不变量报 `other=10`。
- 修法：`pool_launch` 丢弃作业 stderr；`pool_run` 只接受 6 个 verdict 开头的行，并要求
  **每例恰好 1 条**，否则记 RUNFAIL 并打印 stray 行。
- 效果：修复后全量会计不变量通过（`68+114+4+134=320`）。此前的计数静默少算。

---

## 3. `tests-reject/` 与 z-pass 语义对不上（假绿）

注解与实际首错逐字核对：**DIFF 不是失败**（它们确实被拒绝），但拒绝理由与用例本意不符，属"因为错误的原因通过"——一旦上游顺序变化就会
静默变绿。2026-09-12 处置：6 个 `rej-async-*` 用例已**整组删除**（它们跑的是上游代码路径，不属 z 扩展守卫，
且 4 例注解与首错不符；证据链与理由见 `tests-reject/README.md` 的同名注记），原表只剩真正属于本仓守卫的失配项——两行均已于 2026-09-13 销账（见下）。

**2026-09-13 销账**：原表两行均已处置——`rej-zcall-in-plain-fn` 的注解改为同时携带两条实错
（`z_call outside z_fn` + `z_fn must contain z_call or @yield`）；`rej-call-zmodifier` 的驱动改为当前
z-pass API（两参 `@resume`、`t.state.done`）并补上 `ztask_meta`，使语法错修后不会变成 arity/字段
失配。自此全部 reject 用例的注解与实测首错一致（`run-reject.sh` 自动对账：`mismatch=0`）。

一致（OK）：`rej-call-zmodifier`、`rej-zcall-plain-callee`；`rej-call-zfn-auto` 的注解与内注已于
2026-09-12 修正（隐藏参数为 **3 个尾部无名指针** task/frame/result，`z_hidden_param_count = 3`），
并同日修复了诊断顺序：`zirBuiltinCall`（`@call` 的真实入口）在 stock arity 之前也插入同一守卫，
故 `@call(.auto, z_fn, .{3})` 不再报 `expected 4 argument(s), found 1`，而是
`function is a z_fn; call it with 'z_call'`（隐藏参数不再外露）；
`rej-spawn-not-zfn`/`rej-task-in-plain-fn`/`rej-yield-in-plain-fn` 的注解文字已于同日对齐实测首错
（`@spawn target must be a z_fn` / `@task outside z_fn` / `@yield outside z_fn`）。

`rej-zfn-recursive`（2026-09-12 定性 → 2026-09-13 收官）：首错原为无关的 `z_fn cannot mix z_call and
@yield`（体内既有 `z_call` 又有 `@yield`，递归根本没被测到），补 `ztask_meta` / 去 `@yield` 后暴露
的真实问题是 marker 漏到 codegen 且**无专用诊断**（`z_lower` 重入环守卫静默 decline）。现已实现
Sema 侧 z_call 边图 + 闭环调用点诊断（`recursive z_fn is not supported`，直接与间接环均覆盖，
见 item 20），该例与新增的间接环例（`rej-zfn-recursive-indirect.zig`）一起从 Tentative 移入
by-design guards，注解同步为新消息。

新增覆盖面（2026-09-12）：`.z_call` 作为 `@call` modifier 原本只在**语法层**被拦（`z_call` 是关键字，
parser 先报 `expected expression, found '.'`），Sema 的 modifier 路径从未被跑到。补例
`rej-call-zmodifier-quoted.zig`（引号拼写 `.@"z_call"` 可解析、直达 Sema）→ 首错
`enum 'builtin.CallModifier' has no member named 'z_call'`，两层各钉一例；该例的 z_fn 体以**正确写法**
`_ = z_call leaf(3);` 开头作对照（同时满足 spec 1.1 must-contain），从而保证 must-contain 与“z_fn 禁普通调用”
规则不会先于 modifier 诊断触发。
（已退役的 `rej-defer-yield-cross` 被 `rej-defer-suspend`/`rej-errdefer-suspend` 取代，此处不再列。）

### 3.1 旧 API 残留在 reject 驱动里（2026-09-13 已修）

`rej-call-zmodifier` 的 `main` 原为 master 形态（单参 `@resume(rt)`、`rt.result` 字段）。因首错发生在
更早的语法检查，这些旧写法从未被暴露；一旦首错被修掉，用例会转为 arity/字段错误而非本意错误。
已对齐为当前 API：`while (rt.state == .yielded) @resume(rt, .{});`，并补上 `ztask_meta`（R = u32）。
复验：`run-reject.sh zmodifier` 2/2 拒绝、注解对账 0 mismatch，首错仍为 `expected expression, found '.'`。

---

## 4. `tests/` 与 z-pass 语义对不上

### 4.1 注释提及已不存在的 `rt.result` 字段

8 个文件的注释仍按 master 的 `rt.result` 描述语义（z-pass 已改为 `t.state.done` payload）：

`errdefer-cross`、`errset-error-path`（5 处）、`ret-optional-cross-suspend`、
`ret-slice-escape`、`zfn-error-union`。

### 4.2 旧 API 注释残留

`tests/nested-spawn-two-level.zig:5` 注释写 `while (@resume(leaf) != 1)`，而实际代码已是
`while (sub.state == .yielded) @resume(sub, .{})`。

### 4.3 断言风格不统一（规范 §4 要求 `return error.Name`）

| 风格 | 处数 |
|---|---|
| `return error.X` | 492 |
| `@panic(...)` | 20 |
| `std.debug.panic(...)` | 2 |

规范明文"禁 `@panic`/`std.debug.panic`（探针惯例）"，但迁移审计中判定其中 6 处为
"还原原稿"（pilot 父提交本就是 `@panic`）。当前 22 处需要在"统一风格"与"忠于原稿"
之间裁定。

### 4.4 无断言（只打印，值错也会 PASS）—— 2026-09-13 已收口

- `tests/const-deref-binding.zig`、`tests/zfn-loop-std-call.zig`：按用户裁定**已补断言**
  （`if (…) return error.SnapshotViolation;` + FAIL 打印），两例 kw 复验 PASS。
- 补 `const-deref-binding` 时立刻逮到一个**期望值认知错误**：`p` 是 `*u8` 解引用 u32，得到的是低字节
  `0x34`=52，不是整值 `0x1234`（错期望会被旧版“只打印”静静放过）；该用例的主题是解引用的**类型**
  （一级 slot 读），故按 `0x34` 钉住并在源码注释里写明。属“把隐式期望显式化”，不改用例语义。

> 2026-09-13 历史记录：这两例由 G2 分拣转入 tests/（见 §0.1）。查过历史：`const-deref-binding` 的 pilot 原稿
> （`a5c8798d`）同样是只打印（旧 API 的 `rt.result`），即缺断言是迁移“只动 API 面”规则的结果，
> 不是分拣引入的缺陷。
> 教训：**无断言的正例会把“错的期望”也放过去**，补断言的价值在本次已现场证实。

其余 6 个"无 `return error`"文件经查均有 `@panic`/`std.debug.panic` 或属纯 Zig
（`smoke-plain-zig`），断言有效。

---

## 5. 待裁定（需人工确认）

### 5.0 待裁定总表（2026-09-13 初版／2026-09-14 增补 D9）

> 本表只列**当前仍需拍板**的项，每条给出“拍板所需信息的位置 + 一行建议”。已闭环的旧条目保留
> 在下面（带删除线或标注历史），勿再据此行动。

| # | 议题 | 在账例 | 选项与代价 | 信息位置 | 建议 |
|---|---|---|---|---|---|
| D1 | **一体一原语**（z_fn cannot mix z_call and @yield） | **0（已结）** | **(a) 维持禁令 —— 用户 2026-09-14 已裁定择此**：62 例（继承自旧 spec 的资产）改测试、按等价改写避混用；已实施：32 例转正、30 例转形状队列、残留混用体 0。(b) 取消禁令 + comp plant 承载 `@yield`；(c) 局部放宽。摸底实测：80 个混用体**全部**只含 `z_call` + void `@yield`（0 捕获值、0 其它原语）⇒ B′ 曾可行，但用户取清晰性与兼容旧资产的路线 | **`docs/discussions/2026-09-14-d1-mixing-route.md`**（§7 原始理由复核 + §8 处置口径）+ **`docs/sessions/2026-09-14-d1-mix-migration.md`**（落地记录）| **已结** |
| D2 | **z_fn 内 @spawn**（drive 层 spawn-in-zfn） | G5 **2（已结 ✅）** | **已解决 ✓**：**actor 路**已认领含 `@spawn`/`@resume`/`@cancel` 的 z_fn 体 ✓（`zLowerFnBody` 第三条 `if` ✓；两例 `nested-spawn-two-level` ✓ 与 `zfn-loop-spawn-pool` ✓ 已转正 ✓）。**关键**：分类门**不因 `@spawn` 放宽** ✗ —— spec 定义 `z_fn` = 含 `@yield` 或 `z_call` ✓（`docs/zpass-final.md:57-59` ✓），而 `@spawn`/`@resume`/`@cancel` 是“任意位置”的普通原语 ✓（`:68-70` ✓） | §1 G5 + item 25 结案补充 + §0 的 2026-09-17 夜更正 ✓ | **已结** |
| D3 | **cancel 回卷跳过用户 defer**（item 17） | ✅ **已结** ✓（cancel-drain 于 `bf41fef1` 落地 ✓ ⇒ G6 毕业 ✓） | (a) Sema 侧标记 defer 体；(b) pass 侧 drain 机制；(c) 文档化为限制。两者都需先解 item 18（命名空间扫描崩溃），旧实现曾存 `wip-drain-crash` / `wip-drain-bisect` | item 17 / item 18 原文 | **现场分支已于 2026-09-18 删除** ✓（SHA 存档：`c7286f3a` ✓ / `b1a82582` ✓；结论见本台账 item 18 段 ✓ ⇒ 不丢线索 ✓） |
| D4 | **非标量值跨挂起**（item 24） | G3 z_yield **3** | 实现 = `leafNarrowGate` 放宽 + edge 分类器 + spill 三处协同 | item 24 + G3 z_yield 分类表 | **已闭合（2026-09-18，见 item 24 ③）** |
| D5 | **`zfn-erru-cancel` 断言处置** | G3 z_yield **1**（runfail） | (a) 断言改指 `.canceled`（与运行时终态 / spec 5.5 一致，同 `cancel-basic` 前例）；(b) 改运行时使 `.done` 可读（与 5.5 互斥终态冲突） | item 25 + `tests-bug/README.md` G3 | **已裁（2026-09-13）：(a)**；实测该断言在 Debug 读未定义值（0xAA）判 FAIL、ReleaseFast 假通过 ⇒ 本就是 UB 依赖的假断言 ✗；规格依据 `zpass-final.md` L92/L198/L219（.canceled 与 .done 互斥）；用例已转正 |
| D6 | **item 22（条件站非 void 子结果）**（原同项的 `zcall-in-if-return` **已转正** ✓ 2026-09-13 夜，机制见施工图 §5.5b ✓） | G3 z_call **12** | 已裁“方案 C：先记账”；重启需“臂形状认 straight 槽”四子项 | item 22 全文 | 保持 booked |
| D7 | **item 23（`@shuffle`/`@splat` 跨挂起）** | **1** | walker 分支与下行修复必须同时落地（单独放行已实测为静默错码） | item 23 | 保持 booked |
| D8 | **④ 用户 store `.entry` 拦截** | 0（硬化项） | Sema 字段写路径加守卫（读放行、写禁） | item 25 结案补充 | 已记账，暂不实施（用户裁定） |
| D9 | **降层错误／形状组合爆炸（P0 架构债）**：在结构化 AIR 层做 CFG 级协程劈分，导致“站位于容器臂/环体内”必须逐形状识别与豁免 | 受形状枚举影响 **26**（容器内站点 24：if·条件位 11 ／ 环内站 8 ／ switch 臂 3 ／ 嵌套容器 2；其中 17 为 D 本体严格子集）+ catch fallback 布局 2；非形状 **4** 不计入 | (a) **先做阶段 0 spike**：AIR flatten 成 CFG + 最小统一发射器仅覆盖 if 族 4 例，用数据决定去留（不动绿路径，可丢弃）；(b) 直接全面重构（阶段 1，数日核心重写；风险＝现绿用例代码质量回退，需阶段 2 省略层兼底）；(c) 继续逐形状补丁（现状；实测 150–340 行/例且**组合增长**）。实测：`z_lower.zig` 13288 行／`plantSurveyShape` 2070 行／33 形状字段＝10 族／发射代码 268 处形状查询。对照 LLVM `CoroSplit`·GCC actor·rustc `StateTransform`·zig 0.10.1 `gen_suspend_begin`：四者均在**已展开的 CFG/MIR** 上变换 + resume index switch + 跨挂起值进帧，无需形状枚举 | **`docs/discussions/2026-09-14-uniform-lowering-study.md`**（§2 四实现仓内源码锚点 + §2.1 我方分派编码核实）+ **`docs/discussions/2026-09-14-container-interior-station.md`**（17 例坐标 + C1–C5 切片）| **已裁（2026-09-15，用户确认）**：取 **(a) 的连续版 = 两段式统一发射器**（计划先行、发射在后），在 `wip-flat-cfg-spike` 上继续。轴 B（调度）**无需推翻**：pc 已是“基址+偏移计算 goto”、动态派发面仅 entry 一处，非形状 bug 来源；仅轴 A（变换单元）需改 |

已闭环但仍在下面的旧编号：1、5、6、9（见各自删除线/结论）；**D6/D7 亦已闭 ✓（2026-09-20 盘点 ✓：item 22 ⇒ `zpass-roadmap.md` §2 A1 ✓；item 23 ⇒ A3 ✓）**；2、3、4、7 系早期评审报告上下文
（“126 例 reject”水位与当前 27 例不符），视为历史；10 已实施；13、14 为已回退的尝试记录。

* **D9 执行序（2026-09-15，用户确认）**：①**发射端 verifier 先行**（把“门/发射不一致 ⇒ ICE”变成
  明确诊断，对两条路线都有价值，且为后续重构兼底）——**已完成同日**（`plantPreconditionViolation`；
  验收 Debug/ReleaseFast 423/423、矩阵 31/125/0、reject 37/37、crash=0；可失败证明与落地细节见
  `docs/discussions/2026-09-14-flat-cfg-spike.md` §1.12/§1.12.1）→ ②**if 族垂直切片**（矩阵 56 格；
  计划先行、发射在后，先产体标签/续接标签/站切法计划再统一发射）→ ③按度量（绿格数 / `metrics.tsv`
  帧字节与 actor 指令数 / 可删旧形状行数）决定是否铺到 loop / switch / nested。
* **D9 ②进展（2026-09-15 更新）**：计划层（体标签 / 容器 join 标签 / 续接标签 + 全部边）已落地并全语料
  审计通过（0 失败）；发射器从切片式升级为**递归计划驱动发射器**（`block` 内联 / `cond_br` 分支 /
  `switch` 比较链 / `br`·`ret` 值流 / 站切完成边落体内新标签），值模型为**每值块独立帧槽**（站的单一消费者
  决定投递目标）。首片族被吞并，并吞入 `if-expr`、`block-break`、`nested-if`、`switch-arms`：矩阵
  **pass 31→76**，`tests/` 423/423 Debug+ReleaseFast、crash=0、reject 37/37、bug 31、probe 1 不变。
  仅剩 `loop-body` 整族（回边 + 可变局部 store/load）与类型缺口。细节见
  `docs/discussions/2026-09-14-flat-cfg-spike.md` §1.13–§1.18。
* **分支收敛 + 类型缺口根因（2026-09-15 晚，用户指令）**：改为**主干开发** —— `wip-flat-cfg-spike` 并入
  `master`（合并提交 `931aaa33`，含 S0 帧布局 / 前导材料 / 发射 verifier / 计划层 / 递归发射器全部代码），
  `wip-load-tail-arm`、`z-pass`、`wip-drain-*` 本地与远端一并删除，**仅保留 `master`**；`enable_flat_cfg_spike`
  仍是安全门。类型缺口根因已定位：**result-location 协议**（聚合字面量返回时 AstGen 产 `ret_ptr` + 载入用
  `ret_load`，而非 `ret`/`ret_safe`）不在 leaf 末指令白名单（`z_lower.zig:2443-2445`）⇒ 整个 z_fn 静默不落地 ⇒
  `z_yield marker reached codegen`；且计划层已把 `z_yield` 当 suspend site（`flatCfgPlanBuild`），但发射器
  `flatCfgEmitPlan` 只给 `z_call` 填 `site_of` ⇒ 缺口实为“统一发射器缺 leaf 半边”，按
  `discussions/2026-09-14-unified-frame-and-lowering.md` §0/§3/§7 应在共享投递层一次实现（不往旧 `lowerLeaf` 打补丁）。
* **Leaf 半边首片（2026-09-15 晚）**：flat 发射器已补齐 leaf 侧形状——`z_yield` 站（`z_labeladdr(cont)`
  → pc 偏移 → store → `z_br(EXIT)`；`z_label(cont)`）、`alloc`/`ret_ptr` 帧框架（每条 `alloc` 一个帧槽；
  `ret_ptr` 接到 caller 的 `*result`）、值指令原地发射、`ret_load` 投递、leaf 无 `z_call` 时 frame 省去
  `child` union。`ast-check`/构建通过，423/423 Debug 绿，矩阵 76/80/0，reject 37/37 + 审计 0 findings，
  bug 31。**但 leaf 路由未开启**：实测 `replay-cmp-cross` 崩溃（`LLVM ERROR: Instruction does not
  dominate all uses`）——`const b = x < 10` 是**跨挂起表达式值**（非 `alloc`），resume 边从续接标签进入，
  挂起前的 SSA 定义不支配。⇒ **leaf 半边的最小前提是跨挂起值（spill）层**（即 `lowerLeaf` 的 spill 边
  分析），“所有 `alloc` 进帧”不足以绕过；下一片须先把该分析（或等价数据流判据）接入 flat 发射器，再开路由。
* **Leaf 半边方案（2026-09-15，用户确认：方案 A）**：把**跨挂起值分析做成 flat 发射器的共享组件**（不抽
  旧 `lowerLeaf`，不复制）。判据＝数据流而非形状：def→use 跨 `yield` ⇒ 分配帧 `spills` 槽；resume 后由
  共享 `plantEmitResumeHead` 重载；`z_yield` 的 resume 值（`ResumeArg`）同路。切片序：
  **L2a** 跨挂起分析 + 帧 `spills` 组（leaf 无 `child`）；**L2b** 重入接入（含 valued yield）；
  **L2c** 开 leaf 路由（先 block/cond_br/switch，再 `loop`，最后 `try`/error-union）；**L2d** 删
  `lowerLeaf` 与旧叶侧前导/交付。每片验收：423 例 + 矩阵（纯测试文件改动不重建；编译器源码变才 build+test）。
  **L2a–L2c 已落地（2026-09-15 晚）**：跨挂起分析（发射次序行走 + def/use 分段判据）+ `spills` 帧组
  （`appendSpillLike`）+ 逐站 stores/loads（park 路径存、续接标签后 load）+ leaf 路由开启。验收：
  **424 例**全绿、矩阵 **76→94**、reject 37/37 + 审计 0、bug **31→30**、probe 1（在册 REJECT）。
  `leaf-aggregate-result-yield` 转正入 `tests/`。decline 分布（后续切片优先级）：`body-walk` 249、
  `void-result` 152、`child-ty` 114、`order-walk` 45、`marker-use` 45、`yield-value` 26、`station-arg` 17。
* **前置事实（S0 已完成并验收，2026-09-15）**：帧布局三处构造收敛 + 角色访问器（`FrameLayout`）；
  前导**材料**四函数共用（`emitFrameAccess` / `emitParamLoad` / `emitResultPointer` / `emitEntryDispatch`）；
  “一条前导 + 三开关”**被证伪** —— 参数重写 walker 拒绝未知 tag（`z_indirectbr` 会触发 `gateFail`），
  故必须计划先行。验收：Debug/ReleaseFast 423/423 crash=0、矩阵 31/125/0 = 基线、reject 37/37 gaps=0、
  bug 30 reject + 1 预期 runfail。
* **放弃判据（转 (c) / 维度级机制）**：计划层在发出**第一条绿格**之前超过 ~250 行，或识别器行数不降反升。
* **红格构成（2026-09-15 复核）**：125 reject 中 **84** 为整族未准入（`block-break` / `if-both-arms-return` /
  `if-expr` / `loop-body` / `nested-if` / `switch-arms` 各 14）——类型维度翻不动它们；类型维度只能覆盖
  已准入形状内的 ~40 格中的一部分。

1. ~~**`CC_T` 默认值**~~：已消解，默认 60s 与 900s 一致（见 H1）。
2. **§3 假绿修法**：改注解对齐实际首错？还是修编译器使实际首错符合本意？后者更正确但
   涉及检查顺序（如 `must-contain` 与 `z_call in plain fn` 的先后）。
3. **§4.3 断言风格**：统一为 `return error.X`，还是保留“原稿还原”的 `@panic`？
4. **§4.4**：补断言会引入原稿没有的校验，与“只动 API 面”纪律冲突，是否放行。
5. ~~**B1 优先级**~~：已修（见 §1）。
6. **5 例 runfail 定性（已闭环，2026-09-12）**：

   | 例 | 结论 | 依据 |
   |---|---|---|
   | `task-ptr-nested-zcall`（rc=134） | 用例 bug，已修转 pass | 终态 `.canceled` 合 spec 5.5（4 探针背书）；测试读 `.done` 系前 5.5 残留 |
   | `spawn-oom-handling`、`task-oom`（rc=1） | 产品缺口，已修转 pass（item 9） | @spawn 内部 alloc 走 Sema join 块的 err 臂，OOM 成为 @spawn 值本身，用户 catch 可见 |
   | `net-epoll-timeout`、`net-graceful-shutdown`（rc=1） | 产品缺口，转 phase-2（§5.8），测试保留（pin 住 blessed 语义） | 见下 |

   net 两例同根：plant per-station done-join cancel-cut 未覆盖 effectful tail。
   实证：@cancel drive 内 `g_op` 1→2（op 照跑）后按 5.5 以 `.canceled` 终结；AIR 证实
   join（label 5）直落全局写、无 cancel 检查；探针对照（纯尾 rewind 通过）+ 二分
   （void callee 照跑，排除 callee 取值/discard 因素）。
7. **126 例 reject 的下一层形状**：多为 `z_call marker reached codegen` / `mix z_call and @yield`
   （未实现形状，fail-fast 设计）。按 ROI 排序见 phase-2 计划。
8. **plant done-join cancel-cut 覆盖 effectful tail（主形状已修，2026-09-12）**：
   `plantFlatSegments` 的 cancel 检查原在 S 段末尾（`segments[k]` 之后）：effectful tail
   已执行完才检查，且 S_END 无检查。修法：`plantDoneSegmentGuard` 在每段（含 S_END）头部
   发射 `z_condbr(canceling, DONE, cont)`，整段置于检查之后（`net-epoll-timeout`、
   `net-graceful-shutdown` 转 pass，runfail 清零）。**余项**：`plantElseTail`（if/switch
   形状）的检查仍在 `segments[k]` 之后，语义应与 flat 路径一致（无可见症状，待收）。
9. **@spawn OOM 可 catch 化（已修，2026-09-12）**：`zirZSpawn` 原先用原生 try +
   `analyzeRet` 造错误路，OOM 从 `catch` 脚底下 unwind 出函数（`spawn-oom-handling`、
   `task-oom` 在账 runfail 为凭）。修法：改为 Sema 的 join 块（`is_non_err` 双路 br，
   与上游 `try`/`if` 降糖同构），err 臂 `wrap_errunion_err` 成 @spawn 值本身，ok 臂
   `unwrap_errunion_payload` 喂内层首调；z_lower 侧 `expandSpawnOne` 改认 unwrap 形状，
   新增 `spawnMarkerThroughJoin` 让 drive 链穿过 join 块找 marker。两例转 pass，
   全量 190/126/4 → 192/126/2，probe/reject/bug 零漂移。
   **架构要点**：错误路必须落在值系统里（`catch` 只能看见表达式值），而构造它的
   职责归 Sema（coerce/trace/ret_ptr 全是它的家务）；pass 只消费成功值。
10. **z_fn 错误联合返回的 `ret_ptr` 未设（ReleaseFast-only 编译器崩溃）**：
    `-OReleaseFast` 下 `z_fn` 的 ResultType 为错误联合（如 `error{OutOfMemory}!u32`）
    且 pass decline（留下错误联合 ret）时编译期崩：`airWrapErrUnionErr` 经 `isNextRet`
    走 `self.ret_ptr`，而后者是 `.none` 哨兵（`index 536870911, len 10`）。
    **触发条件**：`wrap_errunion_err` 紧接 `ret`——ReleaseFast 无 error tracing，
    Debug 会插入 `call_never_tail(returnError)` 使 `isNextRet` 为假而走本地 alloca。
    **现状**：item 12 的根源（pass decline）清掉后，全量 ReleaseFast 已无此崩溃；
    已加**纵深防御**（`airWrapErrUnionPayload` / `airWrapErrUnionErr`：
    `directReturn = isNextRet(...) and self.ret_ptr != .none`）——by-ref 的 AIR 返回类型
    不再被当成「ABI 一定给 sret」。将来若再现「decline + 错误联合 ret」，会落到本地
    alloca 而不是用 `.none` 哨兵去 gep。
13. **（尝试后回退，2026-09-12）全局中和僵尸槽**：曾试过在 lowering 入口把
    「不在任何 body 的 Sema 槽」的 tag 改成 `.dbg_empty_stmt`（想一处解决所有 flat scan），
    结果代价明确：**31 例转 reject**（nested/cancel/demo 等 comp 形状），且被中和的槽
    `in_main=0`、去掉 `datas = undefined` 也不恢复——说明这些槽的旧 tag/data 被某些
    路径（不是简单 operand 遍历）依赖，根因未定位到可接受程度。**结论**：不采纳；
    现行方案是逐点 `CfgSurvey.isLive` 过滤（item 12）。后续若要重试，先查清哪些
    路径按索引读 `tags`/`datas`。
14. **empty z_fn（误修，已回退，2026-09-12）**：spec 总纲 1.1节明确"完全无 z 元素 -> 编译错"，`90310afb` 的放行违反 spec，已用 `git checkout 90310afb^` 按位回退两个源码文件（199 行新增整体删除）。`basic-done` 等 24 例的 reject 为 blessed 期望态（无挂起点就该用普通 fn）。原实现记录：
    当时的改法：AstGen 保留 mixing ban、放行 empty；z_lower 新增 `lowerEmptyLeaf`（帧 = 共用前缀布局
    `{pc, params...}`，参数改回帧 load，终止 ret 改为 result store + `ActorRet.done`）（记录当时的做法）。
    数字订正：当次实测为 +7 pass（201 至 208），非此前所记 +16；回退后已变回 reject。
15. **119 例 reject 的按理由分布（phase-2 输入，empty 回退后重测；名单已随 bug 分拣迁往 tests-bug/， authoritative 分组见 tests-bug/README G1-G5）**：

    | 理由 | 数量 | 性质 |
    |---|---|---|
    | `z_fn cannot mix z_call and @yield` | **62** | 需组合 lowering（两种驱动语义叠加）——最大单一缺口 |
    | `z_fn must contain z_call or @yield` | 24 | blessed（spec 1.1，无 z 元素即编译错） |
    | `z_call marker reached codegen` | 17 | pass 未覆盖的 comp 形状 |
    | `z_yield marker reached codegen` | 8 | pass 未覆盖的 leaf 形状 |
    | 泛型 z_fn 的 `expected ActorRet, found T` | 8 | item 16 |
    | `z_fn with inferred error set` | 3 | 已知限制 |
    | `z_resume marker reached codegen` | 2 | pass 未覆盖 |
    | `@spawn target must return ResultType` | 3 | 用例 meta 与函数返回不一致 |

    `must contain` 名单（24，blessed）：basic-done, basic-params, basic-return, basic-spawn, const-deref-binding, mixed-yield-zcall-defer-cross, multi-comptime-param-cross, nested-3level-nosusp, nested-3level-nosusp-b, nested-5level-yield-cross, nested-generic-cross-double-append, nested-generic-cross-nodefer, nested-generic-cross-nopanic, nested-generic-cross-only-inner, nested-generic-cross-only-outer, plain-call-generic-anytype-cross, spin-handshake-poll, stress-deep-chain, stress-yield-zcall-mix-cross, zcall-seq-order, zfn-comptime-type-zcall-cross, zfn-loop-plain-call, zfn-loop-spawn-pool, zfn-loop-std-call。
    `z_call marker` 名单（17）：branch-promote-if-else, cancel-in-loop, control-loop-continue-label, control-while-opt-iter, errdefer-cancel-cross, inlinefor-zcall, labeled-block-break-zcall, multi-task-loop-zcall, net-retry, net-timeout-cancel, opt-if-capture-orelse, shadowed-const-cross, taggedunion-local-cross, task-pointer, zcall-in-if-return, zcall-switch-enum-payload。
    （2026-09-12 更新：zcall-nested-3depth、zcall-post-early-ret-cross 已修复转正迁出；authoritative 名单见 tests-bug/README。）
    （2026-09-14 更新：本表是 phase-2 当时的快照，**已不反映现状** —— `z_fn cannot mix` 62→**0**（D1 裁定 A：
    62 例等价改写，32 转正 / 30 转形状队列）、`@spawn target must return ResultType` 3→**0**（用例 meta 漂移，已修）、
    `z_call marker` →**34**（G1 改写后显形）；现行权威口径见 §0.3 与 tests-bug/README。）
    `z_yield marker`（8）：array-union-cross, asm-cross, atomic-store-cross, cancel-basic,
    opt-opt-ptr-cross, optional-ptr-cross, vector-shuffle-splat, zfn-erru-cancel。
    `z_resume marker`（2）：stress-100-tasks, task-alloc-count。
16. **（已修，2026-09-12）泛型 z_fn 的 R 注册缺口**：`z_fn gen(comptime T: type, v: T) T`
    在声明时 R = `generic_poison` → `zRecordUserRetTy` 跳过（正确）；**实例化不重跑该
    注册钩子**，于是三级查询（func → owner_nav → generic_owner 的 owner_nav）全 miss，
    落回 fallback = `fn_ty_info.return_type`（= ActorRet）→ body 里的 `return v` 被要求
    coerce 成 ActorRet → `expected type 'ztask.ActorRet', found 'u32'`。修法（方案 A，
    实例化补注册，一次写三处读全好）：`analyzeCall` 内泛型返回求值抽成共享 helper
    `evalGenericRetTy`；`getFuncInstance` 后对 z_fn 模板求具体 R 按**实例 key**注册
    （R＋task 两表，模板 nav 永空防多实例串值）；call-site 查询改从 inner call 的
    callee 取实例（新 `zCallUserRetTy`，`zirZCall` 的查询移到 analyzeCall 之后，spawn
    本来就在之后）。8 例下落：2 翻绿（return-T、error-union-explicit）＋4 迁 reject
    （anytype／multi-instance／opt-return／array-N：实例 R 精确求出后触发 ResultType
    门，测试本身 R≠ResultType，注释即罪状）＋2 正交桶不变（nested-outer 系 mix，
    errunion-comptime-type 系 IES 不支持，见原分类）。
11. **`cancel-basic:22` 的 `.done` 断言是死代码**（该形状 reject，行永不到达）且与
    现行 spec 矛盾，改注释或归档时一并处理。
12. **（已修，2026-09-12）静默 decline 的两个根因**：僵尸指令槽被 flat scan
    误访（伪造跨 suspend 引用 → 假 decline）、walker 未覆盖 `aggregate_init`
    （spill 计划段把 abstain 当失配 → 含 struct 字面量的跨 suspend 函数全被拒）。
    修法：`CfgSurvey.isLive`（body 成员 **或** lowering 合成指令）+ Walker 补
    `aggregate_init` 分支。7 例转绿（含 `methodchain-arena-cross`、
    `splititerator-ptr-cross`），零新增 reject。
17. **cancel 回卷跳过用户 defer（待修，2026-09-12，实证）**：guard 点燃的 DONE 路不执行被切作用域的已注册 defer（`cancel-defer-mixed` 运行日志 0 字节，阳性对照正常；`plantDoneSegmentGuard`/`plantCancelGuard` 跳裸 DONE/`return .done`，新出口无 defer 体）。违反 spec §5.5.4（defer 链执行），真泄漏（fd/内存类 defer 全灭）。已定性为**产品 bug**（cancel 语义 × defer 机制的交互，非 triage 待办），pin 从退役的 `tests-probe/` 移入 **`tests-bug/cancel-defer-unwind.zig`**（G6 组，当前 runfail 在 `DeferD1Skipped`；d1 恰跑一次、d2 从未注册故不跑、终局 `.canceled`）。修法待架构讨论（defer 体在 AIR 期后不可辨，需 Sema 侧标记或 pass 侧 drain 机制）；errdefer 在 cancel-done 路上不该跑，修时别带上（当前“全跳过”对 errdefer 歪打正着）。**2026-09-17 晚关闭 ✓**：AstGen 在站点记 defer 链 ⇒ Sema 侧子块分析一次并把成员存成 `air_extra` 切片 ⇒ 平面发射器把该切片当**一等 body** 拼到 cancel 臂上（`emitBody`）✓；用例毕业到 `tests/cancel-defer-unwind.zig` ✓，池子 **0** ✓；详见 `docs/sessions/2026-09-17-cancel-drain-landing.md` ✓。
18. **cancel-drain 发射方案引发全量编译崩溃（待查，2026-09-12，已回退）**：为修 item17 而写的 6 文件改动（Zir 双 tag `z_defer_drain`/`z_defer_drain_end`＋AstGen 双发射器＋Sema side-table＋pass 接线）
     **根因已找到（2026-09-17，实测 ✓）**：`Zir.Inst.Data` 是无标签联合 ✓，Debug 下有**隐式安全标签**（实测在**第 8 字节、1 字节** ✓，tag type `u5` ✓），且**不落盘** ✗；ZIR 缓存回读时由 `Zcu.loadZirCacheBody` 用 `Zir.Inst.Tag.data_tags[tag]` **重建**它 ✓（`src/Zcu.zig:2947` ✓，写入 `HackDataLayout.safety_tag: u8` ✓）。
     ⇒ 不变式：**`data_tags` 的值必须等于该字段在 `Data` 联合里的位置** ✓，上游靠 **`Data` 联合字段表与 `Data.FieldEnum` 成员表同序锁步** 保证 ✓（实测当前 **24/24 零漂移** ✓）。
     而该 WIP 给联合加 **1** 个字段（`z_defer_drain` ✓）、给 `FieldEnum` 加 **2** 个成员（`z_defer_drain`＋`z_defer_drain_end` ✗）且**插在表中部** ✗
     ⇒ 映射整体错位 ✗、并出现联合没有的取值 ✗ ⇒ 回读写入第 8 字节后，Debug 联合字段检查在第一处 `.declaration` 访问就报错 ✓；
     而**取值越界**时，panic 文案格式化函数自己的 `@tagName(active)` 先 `invalid enum value` 炸掉 ✗ ⇒ **原文案全丢** ✓（旧记录里“看不到哪个字段活跃”的机理 ✓）。
     证据：崩溃复现日志第一行即 `Panicked while dumping inner panic stack` ✓ + `lib/std/debug.zig:55` 帧 ✓ + 第 98 行 `call("invalid enum value", ...)` ✓；
     我加的“第 8 字节探针”**未触发** ✓ ⇒ 装载器确实写了那个字节 ✓ ⇒ 病在**表的值**（非陈旧缓存 ✗、非序号位移 ✗）。
     修法：`z_defer_drain_end` 不新增 `FieldEnum` 成员 ✓，两 tag 映射到**同一个**成员即可 ✓；若确需新载荷，两表必须**同时同位置**（追加到末尾 ✓）✓。
     常设 lint：`work/tools/check-zir-data-lockstep.py` ✓（现库 PASS ✓；把 WIP 插入照原样模拟后 FAIL 并指出首个漂移点 ✓）；待接入 `run-reject.sh` 一类常设门禁 ✗。
     详见 `docs/sessions/2026-09-17-zir-safety-tag-lockstep.md` ✓；树已回退并重建到 `d8d71530…` ✓（未改产品代码 ✓）。在 `--full` 干净重建后仍让**所有**用例（含纯普通 fn、无 defer 文件）在 `compiler_rt`/`std.zig` 命名空间扫描期崩溃（`getDeclaration` 处 tag＝`.declaration` 合法但 payload 读出垃圾）。已证伪：测试缓存、构建缓存、增量过期、发射逻辑（gdb 断点零命中＋事后 `if(false)` 钝化仍红）、`z_lower` 整块（回退仍红）；`ast-check -t` 证明 AstGen 产物正常，腐烂在 Sema 读阶段。二分进展（分支 `wip-drain-bisect`）：R1 掏空 AstGen（仅留 2689 arms）仍红，R2 掏空 Sema handler＋去 hook 仍红，R3 回退 print_zir 触发 exhaustiveness 构建失败（tags 仍在，不能单撤）。回退到 `d4ba5650`＋`--full` 即绿，实为改动所致，但全部 diff 已逐行审过、无邻行误伤。实现保存在本地分支 `wip-drain-crash`（含完整 z_lower 接线，未 push）；二分现场在 `wip-drain-bisect`。后续继续二分（Zcu／Zir 骨架），勿用宿主 zig 编译器。
     **（2026-09-18 收尾 ✓）**：现场分支 `wip-drain-{bisect,crash,snapshot}`（`c7286f3a` ✓ / `b1a82582` ✓）
     已按用户裁定 **远端 + 本地一并删除** ✓（仅保留 `master` ✓）；item 18 至此**只作历史线索保留** ✓ ——
     其结论（“纯 tag 成员增量即崩” ✓、缓存与序号位移假说双双排除 ✓）与二分结果均在本段 ✓，
     ⇒ 分支删除**不丢任何线索** ✓（他日重跑按 `docs/sessions/2026-09-17-cancel-drain-namespace-scan-crash.md` 重现 ✓）。
     **只读复查（2026-09-13，未 checkout）**：分支仅 `c7286f3a` 一个 WIP 提交（6 文件 321+/55-），基于 `d4ba5650`；
     `wip-drain-snapshot` 同点。逐行核对**布局/发射面**暂未发现账目错位：① `Zir.zig` 的 `Data` 映射
     `.z_defer_drain = .z_defer_drain`（RHS 是 Data 字段名，与上游 `.extended = .extended` 同型）且
     `z_defer_drain_end` 复用同一字段⇒ 内联 `{index,len}`；与 `findTrackableInner` 的 `datas[...].z_defer_drain`
     读法一致；② `zFinishDrain` 走标准 `countBodyLenAfterFixupsExtraRefs` + `appendBodyWithFixupsExtraRefsArrayList` 克隆子体到 `extra`，
     与 `.block` 体同机制；③ 两个新 tag 已同步 `noreturn`/`void` 两表与 `print_zir`。
     **新线索（待实证）**：崩溃连“纯普通 fn、无 defer”的文件也红，说明腐化发生在 stdlib 分析期、与 z_fn 无关；
     值得优先查的是**全局状态**而非单条发射：`AstGen.z_fn_defer_scopes`（新增的 AstGen 字段，存在跨函数生命周期）
     与 `zCallExpr` 里在 `callExpr` 返回**之后**追加 `extra`（可能破坏调用方“连续追加同一 payload”的隐含假设）。
     另记一条**语义**待修（与崩因无关）：`zEmitEndDrain` 的 `defer_scope.parent != base` 过滤只会留下
     函数体顶层作用域的 defer，**嵌套块/环内的 defer 会被漏掉**（D3 修法落地时需改成“同函数层”判定）。
     下一步建议：把该线纳入 D3 拍板后一起做（需 checkout 分支 + `--full` 重建，实测代价高），或先在
     master 上做“只加 2 个 tag、不接任何逻辑”的最小重现实验（全量用例应仍绿，可快速验证 tag 面是否无辜）。

19. **compositor 段 remat 准入系列（2026-09-12，已修 3 项 + 新立 1 项）**：`z_lower` 直线段数据门
    （原 9 行连写 `inst_tag != ...` 豁免表）重构为单一谓词 `zCompRematOk`＝`compPureData`＋`zCompScalarDataOk`
    ＋段重放族（store/call/构造子/投影）；`zCompScalarDataOk` 新增 `int_from_float` 全变体（f64 例）、
    `slice_len`（slice 例）、`float_from_int`（G5 two-types 例逼出）。修的三例均已毕业：
    `zcall-f64-result-combine-cross`、`zcall-slice-len-cross`、G5 四例；tests 338/0 全量实测。
    新立 `tests-bug/zcall-post-early-ret-cross`：station 段之后的 early return 未被 plant 段路由认领
    （单 u32 call＋普通条件 early-null 即倒；station 前的 `bnd-early-ret` 是绿的）——属段路由活，
    与门表不同层，需另排专题。G5 唯一残留 `nested-spawn-two-level`：门对齐后（裁定：被 @spawn 的 f
    即 root actor，R 必等于 ResultType，同一 f 也可被 z_call——2026-09-12）无 pass 认领含 `@spawn`
    的 z_fn 体（leaf 门禁 spawn、compositor 门要求 z_call、drive 门要求普通 fn），阻塞于 drive 层
    spawn-in-zfn，属架构级。

    2026-09-12 追加（计算型实参缺口，已修）：`zirZCall` 原先剪掉 inner call 所在的**整段 block
    流**（`call_start` 取在 `analyzeCall` 之前，实参由 analyzeCall 内部按 ZIR 求值），计算型实参
    （`callee(k + 1)`）的求值指令随之被丢弃，pass 无从取得实参 source（只有 `.arg`／常量天然免
    source）→ 站前实参门 `in_pre=false` 拒收。修法：只剪 inner call 本体、保留实参求值前缀，并按
    **block 列表位置**定位剪切点（不可用 AIR index：被弃槽会让 index 与 position 错位，按下标截断会
    把列表撑到未初始化条目上，实测导致 body 混入 0xAA 全量乱象）；配套准入 `array_to_slice`
    （切片的纯派生构造，与 ptr_add/array_elem_val 同族，段内可重放）。验证：`zcall-nested-3depth`
    转正、tests 338/0 全绿、reject 27/27 未破、bug inbox 其余 17 例 z_call-marker 归因不变。

    2026-09-12 追加（tripwire，`1e4d5b56`）：同类问题不再能静默。入场检查 `verifyIncomingAir`
    在 `plantSurveyShape` 入口、pass 任何读前置一次全 AIR 体完整性扫（逻辑上的 `body member
    out of range` / `repeated` 即 `ice`）；唯一性位图每次调用一份，跨体重复也能捕。实证：把
    Sema 临时改回错版，故障从"pass 深处越界 panic（奇数的 0xAA 值）或静默错码"变为"入口
    `z_lower ICE: body member 2863311530 out of range (air len 19)`"，且栈顶直指入口——响声早、定位准。
    范围边界（实测得出）：唯一性**只对入场 AIR 成立**；pass 重写后会合法重列同一成员（段重放：
    同一值列在多条 road 上，`bnd-switch-yield` 的 drive 合成体即反例），故 `verifyLoweredAir`
    仍只查边界/payload extent。残留盲区：被回收字节恰好落在一个合法且未重复的 index 上时不可检
    测（body 表只是一串数字）——但 0xAA 类未初始化值恒越界，属于可捕面。

    2026-09-12 追加（early-return 谓词链纳入段流，`zcall-post-early-ret-cross` 转正）：站后
    conditional early return（`const v = z_call f(); if (v != 7) return null; return v;`）原先被
    **marker 使用点门**拒收：条件 `cmp_neq` 住在 early-ret 容器体里，而门只认段列表的**顶层成员**
    （容器在 `segments[0]`，链不在），落 `!in_later -> rejected`。语义上容器在 emission 时会被
    `emitSegFlow` **拼开**（谓词链逐条发射在该 segment 的位置，marker 的全局/逐段 remap 同样覆盖链内
    使用点），因此判定面应是"**属于该段流**"：顶层成员 ∪ 已识别 early-ret 容器的谓词链成员。新增
    单一谓词 `zSegFlowHolds`，并统一 gate 与 emission 的全部成员判定（`plantFlatSegments` 前一站 S 头
    /S_END 的 marker-spill fetch、`plantElseTail` 的 `has_cross_seg` 与 marker-spill fetch），避免
    "门放行但 emission 不 remap"的悬挂引用（实测中途版本正是被 `zassert: dangling operand ref` 抓住）。
    用例同时驱动**两条路**（直通 `root` 与真正取 early-exit 的 `early`，done 载荷分别为 7 与 null）。
    验证：tests 339/0 全绿、reject 27/27 未破、bug inbox 108。

    2026-09-12 追加（直筒作用域块内联，`inlinefor-zcall` 转正）：容器归一化新增第二条规则
    ——**无控制流、以 `br` 回容器自身收尾的 void 块**（`inline for` 的 comptime 展开体即此类）
    是纯词法作用域，其成员按流序拼入外层体（删去尾部 self-br）；拒绝条件是**外部 br 指向该块**
    （否则拼开的成员会获得第二个无条件入口）、非 void 块（有价值则拼入会丢值）以及成员越过
    主扫描准入面（数据/存储/调用/marker/dbg 之外的控制流）。验证：tests 340/0 全绿、
    reject 27/27 未破、bug inbox 107。

    2026-09-12 追加（纯容器穿透，`net-timeout-cancel` 转正）：主扫描新增常量 `if` 容器准入——
    **无 marker / 无 ret / 无嵌套容器、所有分支只在容器内收敛（br 目标为容器自身）**的顶层块
    （`if` 表达式/语句）以流成员原样发射，其内部 `cond_br` 两条 LLVM 分支自然成形
    （`zPureFlowContainerOk`）。两条“旁路”铁律保证逐字拷贝正确：①容器内定义值不得被容器外使用
    （拷贝只在一条 road 上定义）；②容器路由到 post 区时不得读首入区/更早段定义的值（读方向的
    同 road 问题）。`.arg`/常量/容器内值恒可读。容器记录进 `survey.pure_containers`，供 cond
    收集遍历跳过（否则它会被当成“其它形状”拒收——实测就是这处把 `conn` 卡住的）。
    同批：该用例的**轮数断言按 spec 5.5 对齐**（`@cancel` = canceling + 一次 resume，故超时
    决策那一刻也推进一步；`io(6)` 自然终局落在第 5 轮，旧值 6 是 cancel 不 resume 时代的遗留），
    实测 `round=5 g_done=1 sig={1,1,1,1}`，非默认值对不上。验证：tests 341/0 全绿、
    reject 27/27 未破、bug inbox 106。

    2026-09-12 追加（z_task 直筒用户，`task-pointer` 转正）：`z_task`（`@task()`）原先只被当作
    early-ret 链的派生源，不入流（“users 必属链内 + dbg”）；现改为**与原码同位的流成员**，并在
    重写点**原位映射为 `bitcast(task_arg)`**（与 leaf 侧同一映射：`ty_op` 形状不变，仅换 tag 与
    操作数）——同段使用直接链接，跨段使用走既有 val-spill 槽；链内引用仍由链展开头的重派生
    覆盖（按 def 索引重映射，与 tag 无关），故两条路共存不冲突。配套：`z_task` 用户门放宽到
    “dbg / 链内 / 流成员”，支配门对 z_task 的链内使用点跳过（`zInEarlyRetChain` 抽出复用）；
    段准入面新增 `.aggregate_init`（纯构造、无副作用、同操作数可重算，print 的匿名 struct 形参
    即典型成员）。验证：tests 342/0 全绿、reject 27/27 未破、bug inbox 105。

20. **递归 z_fn 专用诊断（已修，2026-09-12）**：原症状：`rej-zfn-recursive`（直接自调用）只报通用
    marker 兜底 `TODO (LLVM): z_call marker reached codegen (z_lower NYI)`，同时指向 `z_fn fact` 与
    `main`，不点名递归（取证过程——为何去掉 `@yield`、补 `ztask_meta`——见 §3 同名条目）。
    **选定的修法（覆盖直接与间接环）**：Sema 侧建立 z_call 边图——`zirZCall` 解析出 callee 函数后
    记录 `caller→callee`（`zcu.z_call_edges`，`comp.mutex` 保护，Zcu.deinit 释放），随后一次 DFS
    判“从 callee 是否能沿已记录边回到 caller”；命中即在那条**闭合环的调用**的调用点报
    `recursive z_fn is not supported`（与其它 z 语义诊断同风格：只声明不支持，不解释细节）。
    为何不放在 pass：`z_expand_active` 重入环守卫确实能看到所有环，但 pass 既无调用点 src 也无法
    优雅发用户诊断（`Sema.failWithOwnedErrorMsg` 需要一个 src，而 AIR 不带 src，`dbg_stmt` 已无
    block 可映射）；Sema 侧则天然握有调用点。为何不是只判直接自调用：间接环（a→b→c→a）同样使
    合成帧无限大，必须一并拒。
    实测：`rej-zfn-recursive.zig` 在 23:22 报该消息（span 落在 `z_call fact(...)` 的 callee 上）；
    新增 `rej-zfn-recursive-indirect.zig` 在 29:19（`cycle_c` 调 `cycle_a`）报该消息，并附
    `referenced by: cycle_b → cycle_a` 链。两者均 graceful REJECT。
    边界实测：**未被任何代码路径分析的环不会被拒**——`tests/zfn-recursive-unused.zig`（正例钉：两个
    互相 z_call 的 z_fn 均未被 main 引用）PASS；函数体不被分析就不记录边，因此诊断面 = 会被分析
    的面，不会误伤死代码。
    保留：pass 侧静默 decline 仍是最后兜底（callee 非直接函数值、或边记录分配失败时不出诊断）。
    tests-reject 侧：该两例已从 “Tentative boundaries”（现 0 项）移入 by-design guards（24 文件；随后因 G4 重新开张为 24 守卫 + 3 NYI 钉，见 item 21）。

21. **z_fn 推断错误集（`!T`）仍未支持（已定性，待实现；2026-09-13）**：守卫在 `Sema.zig:10132`
     （`zirFuncFancy`/声明处理路径的 z_user_ret 分支）：`is_z_fn and inferred_error_set` 直接
     `sema.fail("z_fn with inferred error set is not supported yet")`。这不是产品 bug 而是**有意的显式
     限制**（源码注释：“IES resolution / union semantics are Sema core, unsupported for now, explicit
     error, no half-baked states”），且用户侧有廉价等价写法——把错误集写出来即可。
     **（2026-09-14 更新）该限制已写入 spec §1.1**（“返回类型 R 必须原型期可解析 ⇒ `!T` 不支持（编译错）”，
     含原因：推断集要等体分析 ⇒ 循环依赖 + 自 spawn 死锁）；本文自此只留实现计划与状态，规则归 spec。
     同日最后一例依赖它的 forward 用例 `control-if-else-chain` 显式化为 `error{}!u8` 后**直接通过并转正** ⇒
     forward 语料再无需求驱动项（实施急迫性下降；`tests-reject/` 的三钉保留作 tentative NYI 钉）。
     因此 tests-bug 的 G4 三例（`zfn-errunion-anytype-cross`、`zfn-errunion-comptime-type-cross`、
     `zfn-fs-write`）于本日**移入 tests-reject 作 tentative NYI 钉**（加 `rej-` 前缀，见该 suite README
     的 Tentative 段）；其中 `tests/zfn-fs-write.zig`（显式 `anyerror!void`）已实测绿：**z_fn 内做真实的
     fs create/write/close + defer** 可跑通，能力本身没有问题。
     为何比对显式错误集难：声明期需要**两样**东西——① 用户裸返回类型（存 `z_fn_user_ret_types`，
     `bare_return_type` 在声明期就有）；② `@Task(R)` 类型（`getZTaskInfo`，R = 完整返回类型
     `error{...}!T`，而 IES 要等**函数体分析完**才 resolve）。也就是说 `@spawn` 点需要 task 类型时，
     必须**先逼出 callee 的体分析**再读 resolved IES（与 pass 的 `ensureFuncBodyUpToDate` 幂等重分析
     同一机制）。实现要点与风险：
     a. 把守卫后移：先算 actor_ret（`zGetActorRetTy`，与 IES 无关）并登记裸返回类型（`ret_poison`
        分支照旧），**暂不**登记 task 类型；
     b. 在 IES resolve 完成处（体分析收尾／`resolvedErrorSet` 可用点）补登 `z_fn_task_types`；
     c. 消费侧（`@spawn` 的 Sema 降级、pass 的 `expandSpawnOne`）在查表未命中时先
        `ensureFuncBodyUpToDate(callee)` 再重查；
     d. 风险：① 自 spawn（z_fn 内 spawn 自己）会形成“求 task 类型 → 逼自己的体 → 死锁”，需先拒；
        ② 泛型实例按实例键登记，模板 poison 路径要与现有一致（V84 三档回退链）；
        ③ IES 可能在多轮分析中变化（`ies_outdated`），登记需幂等。
     机制补充（2026-09-13 晨读码后，回答“是不是要递归分析 callee”）：**是传递闭包，但不是单独的递归预处理**。
     Zig 的 IES 不是一个类型，而是挂在函数 Interned 条目上的**可变累加器**（`Sema.zig` 的 `InferredErrorSet`：
     `errors` 直接名集 + `inferred_error_sets` 被引集合 + `resolved`）。填表在**体分析过程中**发生：
     `return error.Foo` 直接把名字并进 `errors`；`try e`/`catch`/`return err` 碰到另一个 IES 时只**记引用**
     （`addErrorSet` 把对方的 IES index 塞进 `inferred_error_sets`），并不立即求解。收口在每个函数体分析
     结束时：`resolveInferredErrorSetPtr` 遍历被引集合，对每个被引函数调 `resolveInferredErrorSet`（内部
     `ensureFuncBodyUpToDate` 逼出对方体分析 + `resolved` 记忆化 + `analysis_in_progress` 环检测），把它们的
     名字集并进来——所以闭包是**需求驱动的定点**，且**要求被引 callee 的体能源分析完**；真环（包括 Zig 侧
     递归函数的 IES）报 `unable to resolve inferred error set`。
     这正好解释了 z_fn 的难点：本 pass 要在**声明期**（`zirFunc` 的 z_user_ret 分支）就定下 ActorRet 与
     `z_fn_task_types`（frame 布局的 ResultType 是其中字段），而 resolved IES 只在**体分析完之后**才存在 →
     在声明期求解 IES = 逼自己的体分析 = 重入自己 → 死锁（即便不自 spawn，只要自己的 IES 引用到自己也会
     撞环检测）。所以这不是“多写几十行”的问题，而是要改**声明期时序不变量**（task 类型登记后移到体分析收尾
     + 消费侧 `ensureFuncBodyUpToDate` 后重查），代价与风险见 a–d。
     裁定（用户，2026-09-13）：**本轮不做**（工作量大、风险高，且限制已是显式报错、有写法规避）；只做定性、
     归类、机制记录与钉子。实现后三例直接转正（tests-reject 的 Tentative 段再次清空）。
     **再调研（2026-09-28 ✓）：工作量/风险下调一档，可做。**按现行代码实测，声明期其实不需要 R：
     ① `zGetActorRetTy`（Sema:6933）不取返回类型，ActorRet 是固定 ABI 枚举；② `zGetTaskTypes`
     （Sema:7136）只从 traits 实例化 Task，`z_fn_task_types` 登记从不需要 R；③ 唯一要 R 的
     `z_fn_user_ret_types`，其消费者全容忍未 resolve 的 IES（marker 指令类型可直接携带
     EU-with-IES，与普通 `!T` 调用同型；仅帧 ResultType 需尺寸，而 pass 跑在体 Sema 之后）。
     方案 = lazy + 只读记忆：守卫收窄到泛型；声明期登记未 resolve 的 EU（复用
     `zEvalGenericRetTy` 的构造模式）；pass 在 6911 处只读 `resolvedErrorSetUnordered`，
     为空则响亮 decline（`ies-unresolved`），不调 `ensureFuncBodyUpToDate`（Sema 期不逼体、
     pass 期不要 Sema ⇒ 无新死锁面）。一期只做具体函数；泛型模板自身的集上游解不出，实例路径另议。
     用户裁定（2026-09-28）：**实施**。
     **实施落点（2026-09-28 ✓）：具体函数 `!T` 已支持，转正一例、两钉保留。**改动四处：
     ① `InternPool.getFuncDeclIes` 加 `func_return_override` 键（ActorRet 机器返回，EU 照建照链，
     返回 `{func, error_union}`）；② 守卫收窄到泛型，具体者在声明后登记未 resolve 的 EU + task；
     ③ `resolveInferredErrorSet` 经注册 R 恢复 carrier（否则读错 union 字段直接 panic）；
     ④ pass 在 station 解码 + 帧 Result 处只读记忆换具体集，空则响亮 decline。实施中抓到真 bug 一枚：
     `.func` 键哈希/eql 无条件 `errorUnionPayload(func return)`，ActorRet 直接 panic，现只 strip 真 EU
     （InternPool.zig 两处）。另 spawn 的 Result 检查由全等放宽到 coercion（payload 一致、错误集按子集、
     anyerror 置顶；非 EU 形状保持全等，`rej-spawn-restype-mismatch` 原钉不动）——否则推断集无写法可毕业。
     验证：`tests/zfn-inferred-errset-fs-write.zig` 转正 ✓；两泛型钉保留（上游解不出泛型模板自身的
     IES：`@typeInfo` 点名模板集再 `||` 合并必报 `unable to resolve ... of generic function`，上游
     自带同名 compile-error 用例为证；而逐实例 try 传递正常，故泛型实例化路径需另起工作）；
     正向 **513/513** ✓、reject **60/60** ✓、unit **63/63** ✓、tests-bug 为空。

22. **条件站族（`arm_sites` 的单臂/非 void/臂内后置码变体）——方案 A 已裁定（用户 2026-09-13），待实现**：
     覆盖面：G3 的 3 例（`branch-promote-if-else`、`opt-if-capture-orelse`、`zcall-switch-enum-payload`），
     形状 = marker 在 cond 臂内，臂内 marker 之后还有 store 类后置码，容器出口接尾部。
     现状门（`z_lower.zig` 的 in-arm site 收集段 ~6640-6772）有四道硬条件：
     a. **两臂都必须显式终止**（br/ret/ret_safe）✓（已满足）；
     b. **每臂必须各含且仅含一个 `z_call`**（`found orelse return .rejected`）→ 单臂 site 直接被拒；
     c. **臂内布局仅允许**：marker 前只有 dbg 修饰，marker 后**紧接一个 `.br`**（`if (k != pos + 1) return .rejected`）
        → 臂内 store 类后置码直接被拒；
     d. **子任务结果必须 void**（`child_r_ty != .void_type` → 拒）→ 非 void 被拒；
     e. 站实参必须前序主导（`.arg`/常量）；f. `arm_sites.len != 2` → 拒。
     **选定方案 A（扩识别器加 join 变体）**，不选 B（放宽组合 lowering 使“条件臂即段”）：
     - A 是**加法**：顶层站已有的 join/sink 机制（`has_join_station`/`has_sink_station`、`PlantCtx.z_join_id`/
       `z_sink_id`、`plantFrontAssemble` 的 JOIN/SINK 发射）已能表达“臂内跑完 → 汇到尾部站/汇点”，
       缺的只是识别器把“单臂 site + 臂内后置码 + 非 void”放进来，并把臂尾从“直接落 DONE”改成“落 JOIN/SINK”；
     - B 会改**段模型本身**（与 G1 mix 的“多原语共存/条件臂即段”同一裁决），是横切改动，风险与面都大得多；
       若 A 的识别器变体以后膨胀到难维护，再把“条件臂即段”当统一方案重新评估（二者不互斥）。
     实现要点（下次直接按此施工）：① 识别器新增“单臂 site”：允许一臂无 marker（纯控制流/fall-through），
     但需确定无 marker 臂的臂尾语义（落 JOIN 还是落容器出口）；② 臂内后置码：marker 之后除 `.br` 外允许
     纯数据/store/load 到臂尾（仍需过纯度与支配门，跨段引用走臂段 spill）；③ 非 void 子结果：臂值经
     臂段 store 入 sink 槽（与顶层非 void 站同构）；④ 发射侧：臂段尾部由 `z_br(DONE)` 改为 `z_br(JOIN|SINK)`，
     并确认 cancel guard 在臂段头部（与 item 8 的 done-join cancel-cut 同判据）。
     风险与验证：属**发射层改动**（静默错码风险最高的一类），施工前先用 `--verbose-air` 把三例的入场 AIR
     逐一落盘对照，改后按单例 kw 验证 + 全量三套件回归；夜间单人不适合动，故本轮只定方向、不动代码。
     **施工图（2026-09-13 上午：入场 AIR 对照 + 识别器代码定位；更正了先前“按尾巴形状推测”的门序）**：
     三例入场 AIR 已落盘并逐一定位到“第一道门”——**三例都先撞同一道**，而不是各自独立的第一门：

     | 案例 | 臂站 child 类型 | 第一道门 | 其后还有 |
     |---|---|---|---|
     | `branch-promote-if-else` | u32（非 void） | **非 void 子结果门**（`z_lower.zig:~6745`：`child_r_ty != .void_type -> rejected`） | **臂内后置码**：pure-scan 要求 br 紧跟 marker，而 Sema 在 marker 后发 `store_safe(槽, marker)` 再 br |
     | `opt-if-capture-orelse` | u32 | 同上 | **臂站实参门**（`leaf(v)` 的 v 是臂内 `optional_payload`）+ **单臂 site**（else 臂无 marker） |
     | `zcall-switch-enum-payload` | u32 | 同上 | 同上（`x` 是 `struct_field_val`；`.nop` 无 marker） |

     关键事实（读码确定）：`z_call` marker 的 `ty_pl.ty` = **用户返回 R**，实参挂在 inner `.call` 上，3 个隐藏参数
     Sema 填 `undefined`、**由 pass 合成**（`Sema.zig:7316 zirZCall`）。非 void 的**顶层站点**已有成套做法：pass 在
     prologue 合成 `alloc(*R)` 当子结果指针（`z_lower.zig:~8043`），调用后 `load` 取回并 remap 使用者
     （~9212-9250）。而**臂站没有这套**：`ZArmSite` 无 `alloc` 字段，调用处传 `null_opt`，且硬性要求 void 子结果。

     施工分解（按依赖，逐档可验证）：
     - **A1（必需，三例共用）非 void 臂站结果投递**：`ZArmSite` 加 `alloc`；prologue 为每个非 void 臂站合成
       `alloc(*R)`；臂段调用改传该指针；调用后 `load` 并 remap marker 使用者（照拄顶层站点那套）。
     - **A2（case 1）臂内后置码**：pure-scan 放行「marker 之后 ≤ 1 个 `store(槽, marker结果)` + dbg 装饰，然后 br」，
       并把这段后置码**发射进臂段**（现状臂段不发射后置码）。值走提升槽（内存）——臂段尾仍可 `z_br(DONE)`，
       因为 Sema 的 store 已把值落槽，“尾部 load + 结果投递”由 A1 路径解决，**无需 join 标签**。
     - **A3（case 2/3）单臂 site**：`arm_sites.len == 1` 放行（另一臂需满足现有“后段纯数据”规则）。
     - **A4（case 2/3）臂内派生实参**：站实参来自臂内 SSA def → 臂前段物化进帧槽/站在其处 load。

     **A1+A2 的收敛设计（2026-09-13 上午，读发射侧后定）——“槽吸收”**：case 1 连 sink 槽/join 都不需要。
     因为 Sema 在 marker 后紧跟的 `store(槽, marker)` 意味着**子结果可以直接写进那个槽**：pass 里已有同类先例
     ——“pre-driven stations skip allocs: children write frame slots directly, zero alloc”（`z_lower.zig:~8043`）。
     于是：
     1. 臂解码：放行 `child_r_ty != void`，**当且仅当**该臂 marker 后置码 = `[dbg…] store(ptr, marker) [dbg…]` 且
        块值为 void、块后尾巴是「`load(槽) → ret_safe`」；记下槽指针（“吸收”）。
     2. 臂段：子结果指针 = `wrapOptional(bitcast(*anyopaque, 槽指针))`（不用新 alloc）；被吸收的 store 不发射
        （否则 marker remap 后会变成 dangling）。
     3. 结果投递扩展：“D result delivery”（`z_lower.zig:~8563`）除常量 `z_ret_value` 外，允许**每臂从帧槽 load 再
        store 进 result 槽**（帧 load 跨重驱动稳定，属现有“后段纯数据”范畴，可 Ra-dup）；
        同时放宽 ~7098 那道「plain-arm 非 void 时 ret 操作数必须常量」的门。
     值走内存、每臂自给自足，**不新增调度/标签**（这是本档最便宜的路径，拿 case 1 当第一颗钉子）。

     **实测修正（2026-09-13 上午，已构建验证；实验改动已回退，无残留）**：
     按上面的施工图动了四处（臂解码放行非 void + 吸收槽记录；尾部闸门；`pre_tail_code` 的 `.load` 例外；
     臂段把结果槽指针传给子任务），构建通过，但 case 1 **仍拒**；插桩（survey 区里程碑 `log.debug`）
     定位到真正的最后一道墙：

     - **阻点是 `~6620` 的 “straight-line var promotion exclusion gate”**：
       `if (survey.straight_allocs.items.len > 0 and (cond_owner != null or arm_sites.len != 0 or ...))
       return .rejected;`
       `var r: u32 = 0;` 正是 straight-line var（有 `alloc`）⇒ 与 cond 臂形状**互斥**。注释写的理由是：
       “arm/loop/switch 那些装配不认识 straight 槽；缺少重写即悬垂（missing rewrites mean dangling）”——
       因为 straight 变量的重写（`plantPrepare` 的 `straight_allocs` 那段）把 `alloc` 的用户换成挂在
       **`z_main`（入口体）** 上的 `field_ptr`，而臂段是独立体，无法引用入口体的 SSA（SSA 不跨段）。
       （绿例之所以没事：`branch-promote-*` 用的是 `const`，无 `alloc`，因此这条排除门从未被越过。）

     - 所以 case 1 的真正修复 = **新特性：arm 形状认 straight 槽**，四个子项：
       ① 帧布局：确认臂形状也把 `straight_allocs` 算进帧字段（待查，可能已无条件计）；
       ② 入口存储：臂形状下 `store(槽, 常量)` 必须发到入口（现在纯形分区门只允许入口存 dbg 装饰）；
       ③ 每臂重发射：被吸收的 `store` 必须在**臂段内**重发射，槽指针由段内帧重新推导
          （`frame.field[var_base + ...]`，即臂装配要参与 straight 槽重写）；
       ④ 非 void 子结果投递：要么“槽吸收”（子任务直接写 straight 槽），要么照顶层站点那套
          （prologue 合成 `alloc(*R)` + 子调用后 `load`/`store`）；臂侧的结果载体（`carrier_result`）
          已可现场推导，两种都能接。

     - 顺带证伪/确认的门：`compRematOk` 经 `compPureData` **已包含 `.load`**，尾部 load 不在那里被拒；
       纯形分区门的 `.load` 例外确实是必需的（改后不再在那里被拒）。
     - 定位手法（复用）：`--debug-log z_lower` 只给你 `cfg survey:`（**CFG 调查**，不是形状判定）+
       `func … is_z_fn=` + `leaf … plant-ok`；`plantSurveyShape` 的拒绝**静默无日志**，
       `zassert … rollback` / `plant-arm` 是 plant 侧路标——要定位静默拒，直接在 survey 区插里程碑日志，
       一次构建即可把范围裹到一个区间。

     **用户裁定（2026-09-13）= 方案 C：先记账，继续清其他案例**。两个备选保留在此供日后拍板：
     **A（通用）**实现“arm 形状认 straight 槽”（上述四子项，同时解锁 loop/switch + 可变局部，
     G1 62 例里很可能有一大批同形状，杠杆最大）；**B（窄）**让条件结果走 result chain
     （复用已有 join/sink，不砟 straight 槽，只解 `r = z_call; return r;` 这类窄形状，风险低）。
     重启此档时先定 A/B。

     **复核与结项（2026-09-17 夜，家里机器 ✓）：本条已消解，无需 A/B 拍板 ✓。**
     证据三层：
     * ① **三个原始案例已全绿** ✓：`branch-promote-if-else` ✓、`opt-if-capture-orelse` ✓、
       `zcall-switch-enum-payload` ✓ 连同 `zcall-in-if-return` ✓ **现在都在 `tests/` 且全绿** ✓
       —— “臂路每路径结果投递”（2026-09-13 夜 ✓）落地时就已解决 ✓。
     * ② **那道墙在代码里已不存在** ✓：本条记的 “straight-line var promotion exclusion”
       （`straight_allocs` ✗）属旧 plant/arm 装配机器 ✓，**已被 L2d 的 flat 重写整体删除** ✓
       （`grep straight_allocs|arm_sites` 在现行 `z_lower.zig` **0 命中** ✓）；臂内 marker 现在与顶站**同构**地
       走“段 + 帧槽” ✓ ⇒ “`var` 与条件臂互斥”这个前提不再成立 ✓（`tests/branch-promote-if-else.zig`
       本身就是 `var r: u32 = 0;` + 双臂 `z_call` ✓ 且绿 ✓）。
     * ③ **反向实测（新增回归钉）** ✓：`tests/zcall-arm-family.zig` ✓ 一次把**七个更狠的形状**跑绿 ✓ ——
       单臂 site（另一臂无 marker ✓）/ 臂内后置码 store+运算 ✓ / 臂内嵌套块 ✓ / switch 臂 ✓ /
       同臂双站 ✓ / 臂内循环带站 ✓ / 臂内 `var` 跨出 ✓。
     ⇒ 本条的两个备选 **A（通用：arm 形状认 straight 槽）** 与 **B（窄：条件结果走 result chain）**
     **都已失去意义** ✗ —— 它们要补的正是 flat 模型**本来就有**的能力 ✓。
     **遗留（不属本条 ✓）**：退役残留 **14 个死声明** ✓（`work/tools/dead-decl-scan.py` 实测 ✓：
     `ZArmSite`、`ZSwitchArmSite`、`ZSwitchSite`、`CatchJoin`、`ZLoopSite`、`ZEarlyExit`、`ZEarlyRet`、
     `ZSpillUse`、`ZSpillMark`、`FindWalker`、`NestedExit`、`RetDispatch`、`isDbgDecoration`、
     `isAnyDbgDecoration` ✓）⇒ 待外科式清理 ✓（它们会误导读者以为条件站另有机制 ✗ —— 本轮本人就被误导过一次 ✓）。

23. **`@shuffle`/`@splat` 跨挂起形状：walker 弃权是安全网（已回退；2026-09-13 晨）**：`vector-shuffle-splat`
     的形状是「`var w: @Vector(4,u32) = @shuffle(...)` + `_ = &w` 强制成帧 + 恢复后读 `w[0]`」。walker 原本
     没有 `.shuffle_one`/`.shuffle_two` 分支（布局其实可遍历：mask buffer 在 payload，操作数 Ref 紧随其后，
     偏移 = 结果向量长度），旧行为是优雅 REJECT。补上该分支后：**编译通过但运行错码**——`General protection
     exception` 落在恢复后的 `return w[0] * 10 + s[2]`，即向量值“成帧存储 → 恢复后读回”链路不对。
     配对探针证明与 shuffle 无关的同族形状是好的（`var v: @Vector(4,u32)` 直接跨挂起 PASS；数组 var 跨挂起
     PASS），所以不能归罪于“非标量跨挂起”本身。
     **结论/纪律**：该 walker 弃权在当前是**兜住未实现下行形状的安全网**，在向量语义真正实现前不得单独放开
     （已回退；`Walker.visit` 的 `else` 内注释指向本条）。不能只改 walker（=静默错码），也不能只改下行（=仍
     REJECT 且看不到收益）：两者必须同时落地。
     实现要点：先查清该形状下向量值在「成帧存储 → 恢复头 currently-load → 读回」链路里的处理（槽大小/对齐、
     `@shuffle` 结果自身的 spill 表示、mask 与操作数在重物化时是否被正确视为“可重算”）。
     验收：`vector-shuffle-splat` 转 PASS（kw）+ 全量三套件；并要求至少三个变体探针同绿（splat 单独、shuffle
     双操作数、结果直接作尾值 vs 存槽后再读），防止“恰好正确”。

24. **非标量值跨挂起（2026-09-18 已闭合 ✓；原 2026-09-13 定性：叶子窄门只准入标量）**：
     `leafNarrowGate`（`z_lower.zig:947` 一带）的跨挂起点值规则 = 跳过 noreturn/零宽后**只准入标量**
     （`int/float/comptime/bool/enum/error_set/pointer`），其余 `zigTypeTag` 一律 `return true`（拒），
     于是 optional/union/向量/结构体值只要跨过挂起点，整个叶子就退化成 marker 泄漏。
     **这是实现未铺开，不是设计边界**：目标形态是“普通 `fn` + `@yield`/`z_call` = `z_fn`”，非标量值
     跨挂起必须支持。
     配对探针（已删，配方）钉死触发点：把 `@yield()` 移到 optional 定义**之前** → PASS；union 跨挂起
     REJECT，但把 switch 在挂起**之前**算完、只让标量跨 → PASS；`var v: @Vector(4,u32)` 直接跨挂起 → PASS
     （顺带证明“向量 var 直接跨”没问题，问题在**值**跨）。
     实现轮廓（待细化）：① 值形状准入从“标量白名单”改为“可布局即可”（排除 comptime-only/opaque/未定长）；
     ② 叶子 spill 槽按类型算大小与对齐（现在是标量槽语义），编号/偏移随类型走；③ resume 头的 currently-load
     与重物化路径按类型走（结构体多槽、union 带 tag）；④ 与 item 23 分开做：`@shuffle` 形状即使值准入通过了
     也仍会错码，那是各自独立的一步。
     验收：三例转 PASS（kw）＋全量三套件双模式；并要求补齐边界探针（optional 跨、union 跨、结构体跨、
     向量值跨、以及“在挂起前算完只让标量跨”的对照）同绿，防止只修好一条路径。

     **已补完（2026-09-17 夜，家里机器 ✓）**：本条剩下的 `error_union` 值跨挂起**已落地** ✓。
     现行实现（flat CFG 之后）只剩**一道**值类型白名单：`flatCfgSpillAnalyze` 里的
     `switch (def_ty.zigTypeTag)` ✓（本轮定位在 `z_lower.zig:3974` ✓）。本条上面的施工图行号与符号名
     （`leafNarrowGate` ✗、`spill_ty_of` ✗）属**旧架构** ✗、已被 L2d 退役 ✓，但“单一白名单 + 帧槽类型取
     值自身类型 ⇒ 下游零改动”这一结论**仍成立** ✓。改法 = 白名单加 `.error_union` ✓（一 token ✓）；
     **下游零改动** ✓（槽类型走 `spill.ty_of` ✓ ⇒ store/load 与类型无关 ✓）。
     **钉子 4 条（全绿 ✓）**：`tests/erru-value-cross.zig` ✓（成功半边跨挂起 ✓；把源变量改成 `error.Bad` ⇒
     陈旧重读会得 100 ✓ ⇒ 断言取 8 ✓ 可分辨 ✓）、`tests/erru-error-cross.zig` ✓（**错误半边**跨挂起 ✓）、
     `tests/erru-aggregate-cross.zig` ✓（载荷是 `struct{u32,u32}` ✓ ⇒ 只拷首字的实现会现形 ✓）、
     `tests/erru-station-cross.zig` ✓（走 **comp 站点路**而非叶子 ✓ —— 已毕业的同族例**全是叶子侧** ✗ ⇒ 这条补上组合器侧 ✓）。
     验收：tests **472/472** ✓、矩阵 156/156 ✓、reject 37/37 + `gaps=0` ✓ + `audit 0 findings (56 impure scopes)` ✓ + lockstep ✓、
     `tests-probe/` 与 `tests-bug/` **双空** ✓；**ReleaseFast 里程碑 472/472** ✓（放宽准入属最高危类 ✗ ⇒ 双模式各证一次 ✓）。
     剩余未准入：③ 嵌套区域聚合值（与 `plant-nested-*` 同层，单独评估 ✓）。

     **施工图（2026-09-13 只读侦察，可直接开工）**：
     - **准入点唯一且窄**：`z_lower.zig:1018-1021` 的 `switch (def_ty.zigTypeTag(zcu))` 白名单。注意 `def_tag ==
       .z_yield` 的值在 `1009-1013` **已全类型放行** ⇒ 本条只管“挂起前定义、挂起后使用”的值。三例（`optional-ptr-cross`
       的 `?*u32`、`opt-opt-ptr-cross` 的 `??*u32`、`array-union-cross` 的 tagged union `U`）正是这个形状，
       且三例的源变量都在挂起后**被改写**（`p = null` / `arr[0] = …`）——所以必须真存值，不能靠重读帧槽。
     - **门与下游同构是硬约束**：`leafNarrowGate` 的 doc（950-959）声明它与 “downstream edge classifier”
       **item-for-item isomorphic**，契约是 gate SKIP ⇒ 下游必须 SKIP 同一条边（gate 是“拒绝前不变异”的
       fail-fast 前哨）。所以改白名单必须**同时**改下游 edge 分类器的同一判定，不能只改一处。
     - **判定助手已就位**：`Type.hasWellDefinedLayout(ty, zcu)`（`Type.zig:675`）就是“可布局”的正确口径
       （排除 comptime-only / noreturn / opaque），配合 `abiSizeSema(pt)`（`z_lower.zig:10812/10885/11451` 已在用）。
       改法：把 1018-1021 的 `switch` 换成 `if (!def_ty.hasWellDefinedLayout(zcu)) return true;`（保留 1008 的
       noreturn 前置判断）。
     - **槽语义（工作量主体）**：现值跨挂起 = **标量槽**语义，载体是 `SpillEdge` / `ZPlantMat` / `ZUseKey`
       （1028-1046）＋ 叶子下行 `lowerLeaf`（2009）与 resume 头。非标量需：① 槽按 `abiSizeSema` × 对齐分配
       （编号/偏移随类型走，不是“一值一槽”）；② resume 头的 currently-load 与重物化按类型走（结构体多槽、
       union 带 tag、optional 带 payload）；③ 与 `ZYieldMat`（1040-1046，ResumeArg 通路）区分——那条已支持任意宽度，
       不要混同。
     - **与 item 23 的边界**：`vector-shuffle-splat` 即使值准入通过也仍会错码（向量语义是独立缺口，见 item 23），
       两者必须分开验收，不得合并成一个“改完就好”的提交。
     - **建议落地顺序**：先用一个探针把白名单换成 `hasWellDefinedLayout` + 同构改动下游分类器，**只看探针**是否
       能编译过（预期：过门但下游错/错码），这一步就把“门 vs 下游”的真实缺口量出来，再决定槽语义改造的范围。
     - **三处咬合已逐一定位（2026-09-13 追加）**：
       ① 闸门 `z_lower.zig:1018-1021`（`leafNarrowGate`，白名单命中 → 放行；否则 `return true` = 拒整个叶子）；
       ② 直筒边分类器 `z_lower.zig:2320-2323`（`return false` = 放弃；命中后 `spill_edges.append` ＋
       `spill_ty_of` 记下该 def 的类型 2325-2329）；
       ③ **嵌套/区域**分类器 `z_lower.zig:2552-2557`（谓词**不含 `.pointer`**，且失败是可命名边界
       `todo(null, "plant-nested-scalar-nyi")`）。
       **重要细化**：三例的 def→user 边都是**直筒边**（`array-union-cross` 的 switch 在挂起之后，贡献的是 user 不是 def），
       故 T2 首批只需动 ①+②（＋槽语义），**不要顺手放宽 ③**——③ 是嵌套区域的独立边界，会连带打开嵌套槽语义
       （与 `plant-nested-*` 边框家族同层），应在首批验收后再单独评估。
       另：`spill_ty_of`（2325）已经把“每个被 spill 的 def 的类型”记下来了，所以槽大小/对齐改造有天然钩子。

     **已实施（2026-09-13，`362b86de` + `8afda9b5`）**：①② 的 tag 白名单加上 `.optional/.@"union"/.@"struct"/.array/.vector`
     五族（其余不动）。**未改用 `hasWellDefinedLayout`**：它是编译期序列化口径（`.opt_type => isPtrLikeOptional`、
     `.error_union => false`），会把 `??*u32` 挡在外面。**下游零改动**：帧槽类型本就取 spill 值自身类型（2714-2715），
     store/load 类型无关 ⇒ 三例一次通过。③ 嵌套分类器（2552-2557）**未动**。
     验收：三例转正为 `tests/{optional-ptr,opt-opt-ptr,array-union}-cross-snapshot.zig`；另补 `tests/struct-value-cross.zig`
     与 `tests/vector-value-cross.zig`。**向量值实测正确** ⇒ item 23 的坏路径只属于 `@shuffle`/`@splat` 形状，不是向量值本身
     （`vector-shuffle-splat` 仍 REJECT，walker 弃权安全网未失效）✓。tests **362→367**（双模式 367/367）；
     bug **83→80**（78 reject + 2 runfail = `cancel-defer-unwind` G6 + `zfn-erru-cancel` T1），无新 crash/runfail。
     未准入保留：`error_union` 值跨挂起（保守）；③ 嵌套区域聚合值（与 `plant-nested-*` 同层，单独评估）。
     **③ 结项（2026-09-18 ✓，`tests/nested-region-aggregate-cross.zig` ✓）**：③ 所依赖的分类器
     （`z_lower.zig:2552-2557` ✓）属**旧架构** ✓、已随 L2d 消失 ✓ ⇒ 新架构（扁平 CFG）是否准入该形状**从未被量过** ✗。
     探针实测：**loop 体内定义的可变聚合局部**（`var pair = Pair{…}` + `pair.b *= 2` ✓ —— 保证是真 `.alloc` 而非 SSA ✓）
     **跨该区域内 `z_call` 的挂起、并在同区域内被读取** ✓ ⇒ **PASS ✓（done == 30 ✓）** ⇒ **③ 闭合 ✓**，
     已按探针规矩转正为 `tests/nested-region-aggregate-cross.zig` ✓（`tests-probe/` 回到只剩 README ✓；水线 **481 → 482** ✓）。
     顺带证得 ✓：**提升机制在嵌套区域内可用** ✓（`pair` 正是被提升进帧的局部 ✓）—— C1 按需提升的又一前提 ✓。
     用例 bug 记录 ✓：首版 `var pair` 全程未变异 ⇒ 上游 `error: local variable is never mutated` ✓（**语言规则** ✓，非缺口 ✗）
     ⇒ 探针立项前必须先过上语言规则 ✓，与“先清上游/Sema 报错再判缺口”同型 ✓。

     **补记（2026-09-28 ✓）：裸 `fn` 类型值跨挂起无需支持。**`spillAnalyze` 白名单
     （`z_lower.zig:4936`）的 `else => return false` 把 `.fn` 挡在外面，但四探针证明没有合法程序
     能走到那里：`var f: fn..` 被上游拒（must be const or comptime）；运行时 `if` 选 fn 被上游拒
     （comptime-only type depends on runtime control flow）；`const f = dbl` 编译期已知、无需 spill
     （`work/tmp/probe-fn-const-cross.zig` 运行得 42 ✓）；`fn` 类型形参走 `frame.params` 路径
     （`work/tmp/probe-fn-param-cross.zig` 运行得 42 ✓）；`*const fn` 指针本就是 `.pointer`、早有
     `tests/fp-call-cross.zig` 钉住 ✓。**严禁顺手给白名单加 `.fn`**：下游 `abiSizeInner` 对
     `.func_type` 是 `unreachable`（`Type.zig:1418`），放行会把响亮拒绝变成编译器 ICE。

25. **`z_resume` 两例（`stress-100-tasks`、`task-alloc-count`）：已修（2026-09-13，Task.entry；两例已转正）**：
     `--debug-log z_lower` 实测确认**叶子侧无问题**：worker 的 `cfg survey: … yields=1 in_loopbody=false
     complete=true reason=none`（叶子路的 plant-ok）。而 `main` 这一 plain fn 的标记计数为
     `is_z_fn=false … spawn=2 resume=1`（stress-100-tasks）与 `spawn=1 resume=1`（task-alloc-count），
     驱动路（`z_lower.zig:11128` `.drive => tag == .z_resume or .z_cancel`，合成体发射器在 11090 一带）
     **没有把它换掉** → `z_resume` marker 泄露到 codegen。
     两例共同点（下一步的二分轴）：① `@resume` 都在**循环体**内、任务指针来自运行时容器/循环变量；
     ② `@spawn` 侧形状异常——stress-100-tasks 有一个 `@spawn` 在 **for 环内**（数组 100 个任务），
     task-alloc-count 的 `@spawn` 用**全局 allocator**（带 vtable 的 `var count_alloc`）且挂 `catch return`。
     可复用的事实：`findUnskipped`（11168 一带）递归 DFS 覆盖 main/block/loop/cond 两臂，**switch 臂载荷
     不覆盖**（有意保留基线的 residue），**深度上限 8**；`.drive`/`.spawn` 是按函数跑的独立阶段，
     任一阶段静默放弃都会让该函数的所有 marker 全部留下（与本次观测一致）。
     下一步（未做）：在 `.drive`/`.spawn` 合成的各 `return` 前插一行 `log.debug`，一次构建就能读出
     “停在哪个子步骤”；或用探针把两轴拆开（把 `@resume` 换成直筒形状、把 spawn 移出环、把全局
     allocator 换成字面 allocator）。

     **探针判定（2026-09-13，已做；三探针留在 `tests-probe/zp-resume-*.zig`，可提升为 tests-bug 最小复现）**：

     | 探针 | 形状 | 结果 | 结论 |
     |---|---|---|---|
     | `zp-resume-plain-alloc` | = task-alloc-count，但用字面 allocator 且无 `catch return` | **PASS** | **allocator / 错误路轴洗清** |
     | `zp-resume-arr-straight` | 任务指针存进数组，但 resume **全写成直筒**（无 for 环） | **REJECT** | **“任务指针过运行时容器”单独就足以触发** |
     | `zp-resume-spawn-loop` | spawn 在 for 环内（3 任务），resume 直筒 | **REJECT** | 同族 |

     于是两例（及 task-alloc-count）的真因归一为：**`@resume`/`@spawn` 的任务指针一旦经过运行时容器
     （数组元素存/取），驱动合成就静默放弃 → `z_resume` marker 泄露**。对照绿例口径完全一致：
     `tests/stress-multi-task.zig` 用 `ra..re` **五个独立局部**（从不经数组）→ 绿。
     下一步：在驱动/派生阶段找“任务操作数必须是直筒局部”的那道隐性前提（候选：marker 定位/
     `MarkerLoc` 归属判定、或 marker remap 要求 spawn 侧任务值可直接引用）；再考虑容器元素
     的重新物化或提升。

     **代码级根因（2026-09-13，已定位到门；未修）**：那道隐性前提就在 `decodeDriveChain`
     （`z_lower.zig:~10865`）的最前面：

     ```zig
     const task_ref_idx = task_ref.toIndexAllowNone() orelse return false;
     if (tagOf(sema, task_ref_idx) != .@"try") return false;   // 任务操作数必须是 try 值
     const try_operand_idx = ...;
     const spawn_marker = spawnMarkerThroughJoin(sema, try_operand_idx) orelse return false;
     ```

     即：驱动解码要求 `@resume` 的任务操作数是**同一体内 `try @spawn(...)` 的直接结果**，
     并沿 spawn 链取出三样东西：
     ① `result_ty`（从内层 `z_call` 的类型取）；
     ② `callee_ref` + **spawn 侧原始用户实参**（合成体尾部的 “Re-call the actor (fresh `.call`:
        callee + original user args + the hidden triple)”，`~11070`）——实参一项**后被证伪**（形参走帧，
        见下“续查结论”①），真正必需的是 `callee_ref`；
     ③ spawn marker（首次入场用）。

     对照实证完全契合：绿例 `tests/stress-multi-task.zig` 是 `const ra = try @spawn(...)` → `try` 值 ✓；
     红例 `zp-resume-arr-straight` 是 `@resume(tasks[0], .{})`（数组元素 load）✗ → `tag != .try` → 静默放弃。

     **修法两族（方案选择，未定）**：
     - **族 1（窄）**：只把 ①（`result_ty`）改为从任务值类型 `*@Task(R)` 上取——但 `callee` 仍需 spawn 链，
       从任务值上拿不到，所以窄解包不住“任务指针过容器”的两例（已由“续查结论”确认并升级为下面的三选一）。
     - **族 2（宽，真特性）**：让**帧携带用户形参**（spawn 时写入帧），驱动合成改为从帧/任务值自给自足——
       该族已被续查部分吸收（形参本来就已走帧）；剩下的唯一缺口是 callee，见下面的架构三选一。

     **续查结论（2026-09-13，已把问题缩到一个 ABI 事实）**：
     ① 形参不需要 spawn 侧实参—`z_lower.zig:2765` 的 ABI 注释是权威：“resume re-calls leave parameter
        slots undef, cross-suspend values must travel the frame”（形参一律走帧，重入传什么值都被忽略）；
        另有 `params-take-frame`（`arg -> load` 重写，`~8059`/`~3312`）。所以合成体尾部把 `user_args` 原样重传
        只是“顺手+类型正确”，不是必需；改为传 `undefined`（按形参类型）即可——**实参轴不是障碍**。
     ② `result_ty` 也可从任务值类型 `*@Task(Meta, R, A)` 上取（不必进 spawn 链）——**结果类型轴不是障碍**。
     ③ 真正的障碍是 **actor 身份（callee）**：`work/zig-src/lib/std/ztask.zig` 的
        `Task(Meta, ResultType, ResumeArg) = struct { meta, canceling, state }` ——**任务对象里没有函数指针/
        驱动入口**。所以“任务值可回溯到 spawn 链”是 ABI 强制的，不是实现选择。

     **更正（2026-09-13，用户指出）：这不是新“三选一”——(A) 早就是已定案设计（未实施）**。
     **状态核实**：`docs/zpass-final.md` §3 “Task.entry：actor 入口指针（**2026-09-05 定案**）”已拍板，至今**未实施**；
     当前 drive 合成用的“同体 spawn 链反查”是过渡（§3 原文：“旧状态 = 跨函数永久拒；本决策切到 Task 存 entry，
     永久拒作废”，“已决策，未实施”）。§3 实施清单（原文照抄）：
     ① Sema `getZTaskInfo`：Task 合成加第 4 字段 `entry`（index 3；`meta:0/canceling:1/state:2` 不动）；
     ② pass spawn 展开：init 序列加 entry store（callee 符号 → 擦除 → store）；
     ③ pass drive 合成：callee 来源由“同体 spawn 链反查”改为“`task.entry` load”；同体链可退化为断言；
     ④ Sema：用户 store `.entry` 拦截（clean error，有定位）；
     ⑤ 零改动：`z_task_field_*` 常量、frame 版式、`spawn_alloc`（`@sizeOf` 自动 +1 ptr）、门卫、不变量；
       附带收益：手搓 Task 字面量缺 `.entry` 即 “missing field” 编译错，天然防伪造。
     类型 = 擦除签名 `*const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet`；写入仅 `@spawn`（callee 静态
     已知），读取仅 drive 合成（load → AIR `.call` **运行时 callee**，AIR/LLVM 天然支持）；读放行、写禁。
     **一处隐性前提（§3 清单未列，实施时须对齐）**：§5.1 明写 “立即 call root actor（**无 arg**）”——擦除签名
     的头前提是 **actor 的声明签名就是那三个指针**；而当前 z_fn 的 AIR 签名仍是“用户形参 + 3 隐藏指针”
     （`worker` 的 `%0 = arg(bool,0)` 即证），合成调用也仍重传 `user_args`（值被忽略，形参已走帧）。
     直接“擦除 + indirect call”会让实参与形参寄存器错位 ⇒ 实施 entry 时须同时把 actor 的声明签名
     （或 trampoline）对齐。
     **于是现在的实际选择是**：
     - **(A) 照 §3 清单实施 Task.entry**（已定案设计；彻底解决 + 连带解锁跨函数 resume；代价 = 上述隐性前提
       的签名对齐 + Task 版式 +1 ptr）；
     - **(B) 按类型反查 actor**（查全局 spawn 点 / z_fn 实例）：无需 ABI 变更，但要求“该 `Task(Meta,R,A)` 实例
       在整个程序中唯一实例化”（否则不可判定），不唯一的形状仍需拒。实现较脆（全局唯一性分析）。
     - **(C) 放弃 §3 决策、改成文档化的设计限制**：明确“`@resume` 的任务操作数必须 SSA 可达地追溯
       到 `try @spawn(...)`”，`stress-100-tasks`/`task-alloc-count` 两例改为 by-design 拒绝（迁 `tests-reject/`），
       并向用户交代这是当前 ABI 限制（最小惊讶原则下的一个“惊讶点”）。

     **结案（2026-09-13 午）**：照 §3 实施完毕（`entry` 字段 + spawn 写入 + drive 间接调用，另按用户裁定把
     用户形参从 actor ABI 彻底抹除——该项 codegen 侧已实现，见 `llvm.zig` `iterateParamTypes`/`airArg`）；
     两例已转正至 `tests/`，另立最小钉子 `tests/resume-task-in-array.zig`。下面的定性/探针记录保留作历史。

     **结案补充（同日实测，附两条新发现）**：
     - **跨函数 resume 已解锁并立钉子**：`tests/resume-cross-function.zig`（spawn 在 `main`，驱动在**另一个** plain fn，
       任务指针走形参）。旧实现在此必然静默放弃（decode 要求 `tagOf(task_ref) == .@"try"`）；新路径只依赖
       `t.entry` + 任务值类型，故与 spawn 点所在函数无关。
     - **新发现（NYI，属 G1“一体一原语”家族，待架构裁定）**：z_fn **同时含 `@yield` 与 `@resume`** 时三条下降路
       都不匹配（纯叶子 = yield-only、纯合成 = z_call-only、驱动展开 = 仅 plain fn）→ 该体不下降 → marker 泄漏为
       `TODO (LLVM): z_yield/z_call marker reached codegen`。最小形状（探针已跑）：
       `z_fn drain(t: *@Task()) u32 { _ = @yield(); while (t.state == .yielded) @resume(t, .{}); return t.state.done; }`。
       附带观测（诊断质量）：此时**同体内其它无关 spawn 也不展开**（`expandSpawn` 单点失败即整体放弃），报错
       定位落在**第一个** spawn 语句上，易误导；若要改善，可让诊断精确到 marker 或按体汇总。
     - **已有的 Sema 守卫（无需动作，但决定合法形状）**：只含 `@resume` 的 z_fn 被 “z_fn must contain z_call or
       @yield” 拒（`rej-zfn-empty` 一族）；`z_call` 在 plain fn 内被拒（`rej-zcall-in-plain-fn`）。所以跨函数 resume 的
       可用形状 = “plain fn 驱动 + 形参任务指针”或“`@spawn` 一个 supervisor z_fn”（后者撞上面那条 NYI）。
     - **④ 用户 store `.entry` 拦截：已记账，暂不实施（用户 2026-09-13 裁定）**：属防伪造硬化，非有效程序正确性
       所需（读放行、写禁）；实施面在 Sema 字段写路径（`storePtr`/字段指针分析），先侦察口径避免误伤对 Task
       其它字段的合法写入。

26. **reject 守卫覆盖缺口（工具化清点，2026-09-13）**：新增 `work/tools/check-guard-coverage.sh`（守卫文案清单
     vs `tests-reject/` 注解集合差；`-v` 列已覆盖项）。起因是 `@yield`/`z_call` 两个挂起原语里只钉了 `@yield`——
     “有守卫、无钉子”这类洞靠记忆发现不了。首跑：**guards=30 covered=17 gaps=11 allowlisted=2**。
     收口（同日）：**covered=25 gaps=0 allowlisted=5**。
     白名单 `work/tools/guard-coverage-allowlist.txt` 共 5 条，全部是源码形状到不了的兜底：两条 AIR 形状 backstop
     （`z_call`/`z_spawn inner call must be an instruction`，AstGen 的 operand 门先行）+ 三条 `z_fn callee ...`
     （见下）。
     **补钉收口：11 条全部分类完毕（8 补钉 + 3 白名单）**：
     - ~~`z_call operand must be a function call`（AstGen:10407）~~、~~`z_call with method call syntax is not supported yet`
       （AstGen:10410）~~ —— **已补钉（2026-09-13）**：`rej-zcall-operand-not-call.zig` / `rej-zcall-method-syntax.zig`。
       后者的真实语义：门是**纯语法**的（callee 是 `.field_access` 即拒），所以 `z_call ns.helper(v)`（命名空间限定）
       与 `z_call s.m(v)`（方法）一样被拒，`const f = ns.helper; z_call f(v)` 可绕过（已探针实测）；
       注释声明放宽应发生在 Sema（`Callee.field` 已有接收者提升机制，难点是隐藏三参算术要把隐式接收者算进去）；
       **放宽已获批为“T2.5 小专题”（2026-09-13，排 T2 之后）**，见 §0.2；
       **末段（侦察完成，2026-09-13；用户决定：先延后，暂不施工）**——一行去门不够，缺的是“**字段调用形态的
       z_call**”。实测锚点：`AstGen.zCallExpr`（10410）是唯一门；`callExpr` 的 `.field` 分支**硬编码**发
       `.field_call`（10352），载荷 = `Zir.Inst.FieldCall{obj_ptr, field_name_start, flags}`；而 `.call` /
       `.field_call` 在 Sema 里**共用** `zirCall(block, inst, .direct/.field)`（`Sema.zig:1183`）——即字段调用
       解析 + 接收者提升路径**已存在**（命名空间限定 vs 真方法的区分由它解决）。但 `.@"z_call"` 走**独立**的
       `zirZCall`（`Sema.zig:1305` → `7325`），只认 `Call{callee: Ref}` 直呼；`Zir.Inst.Call.callee` 是 **Ref
       而非联合** ⇒ 不能把字段 callee 塞进现有 Call 载荷。`z_lower` 侧**无需改动**（AIR marker 用的是 Sema 已解析的
       `func`）。⇒ 两条路线（待拍）：**①（推荐）新增 ZIR tag `.@"z_field_call"`**（与 `.field_call` 同构，仍用
       `FieldCall` 载荷；改动面 = `Zir.zig`（tag 表 + `pl_node` 映射 + 两处 tag 列表 + `4800` 的 inline 分支）+
       `AstGen.zig`（去门 + `.field` 分支按 `direct_tag` 选 tag + `2687`/`620` 列表）+ `Sema.zig`（新 tag 分发 +
       把 `zirCall` 的“callee 解析 + `CallArgsInfo` 构造”抽成公共 helper 共用）+ `print_zir.zig`。隐藏参数算术不受
       影响：field 调用的 `args_len` 仍是**用户实参个数**，接收者由 `CallArgsInfo.bound_arg` 单独携带）；
       **②（最保守）复用 `.field_call` + flags 腾一位 `is_z_call`**（`args_len: u27`→`u26`），Sema 解析完成后按位
       转 z_call 路，`zirZCall` 内定向复制一小段（不动 `zirCall`）。收益（转正）=
       `tests-reject/rej-zcall-method-syntax.zig` → `tests/`（+1 正例、-1 reject，连带注解对账与守卫覆盖计数）；
       代价 ≈ M（4 个源码文件 + 3 个工具链文件）。
     - ~~`@spawn args must be a tuple`（Sema:7446）~~、~~`@spawn target must return ResultType '{f}', found '{f}'`（Sema:7562）~~
       —— **已补钉（2026-09-13）**：`rej-spawn-args-not-tuple.zig` / `rej-spawn-restype-mismatch.zig`；
     - ~~`cannot convert '{f}' to z_fn`（Sema:29272）~~ —— **已补钉（2026-09-13）**：
       `rej-coerce-plain-fn-to-zfn.zig`（形状 = `const f: @TypeOf(z_fn值) = 普通fn;`；注解须用渲染后的
       `fn (u32) u32`，形参名不参与渲染——首版注解因此 mismatch 一次，已改对）；
     - ~~`z_fn cannot be exported`（AstGen:4296）~~、~~`z_fn cannot be variadic`（AstGen:4436）~~、
       ~~`z_fn must use auto calling convention`（AstGen:4300）~~ —— **已补钉（2026-09-13）**：
       `rej-zfn-{export,variadic,callconv}.zig`（`fnDeclInner` 入口守卫，声明即触发）；
     - `z_fn callee must be a function`（Sema:7072）、`z_fn callee must be resolvable`（Sema:7068）、
       `z_fn callee user return type not resolved yet`（Sema:7085）—— **定性：入白名单**。三者同属
       `zCalleeUserRetTy`（`Sema:7059-7086`）的回退链（func → owner_nav → generic_owner），作者 doc 自述
       “All miss -> compile error (**should never happen**: z_fn declarations always pass funcCommon
       registration)”；且上游 `z_call callee must be a z_fn`（7343/7351）与 `@spawn target must be a z_fn`
       已先拦，源码形状到不了 ⇒ 已写入 `work/tools/guard-coverage-allowlist.txt`。
     工具**已接入** `run-reject.sh`（与注解对账并联，静态检查：读源码与用例、不读运行转录，故关键词过滤的子集
     也拿全局结论）；接线点 = 该脚本尾部。从此“守卫 ↔ 钉子”每次矩阵自动机检。

### G3 z_call 剩余 13 例的形状分类（2026-09-12，`--verbose-air` 实测）

分类依据是各例 **root z_fn 的入场 AIR**（容器嵌套/marker 位置），不是错误串（错误串全部相同）：

| 机制 | 案例 | 缺口 |
|---|---|---|
| 条件站（marker 在 cond/switch 臂内，臂后置代码为 store，容器出口接尾部） | branch-promote-if-else、opt-if-capture-orelse、zcall-switch-enum-payload | `arm_sites` 门要求**恰好两臂都有 site**、子值为 void、臂内 marker 后只能跟 br；需扩展到单臂 site / 非 void / 臂内 store 后置码（join 变体） |
| 条件站·直返变体（单臂 site；臂尾直接 `ret_safe(marker)`，块尾接另一个常量 `ret_safe`） | zcall-in-if-return | 同上两道门（单臂 site + 非 void 子值）；另加臂后置码纯形门（`dbg_var_val` 不在 `isDbgDecoration` 覆盖内）与“**每路径各一个结果值**”的投递（非单一 `z_ret_value` 常量）。**不撞 straight 槽墙**（`const a = z_call …` 无 `alloc`），所以与 item 22 的 `var` 案例可分头推进（**2026-09-13 用户裁定：先记录，不实施**）。**2026-09-13 复核（施工图 §5.5b）** ✓：该例属 **D-1a**（单臂站 + 臂内 `ret` 投递 ✓，有顶层 ret ⇒ **不依赖**已搁置的“尾 ret 决策” ✓）；`branch-promote-if-else` 属 **D-1b**（非 void 子结果 + 臂内 `store` ✗）—— 两例撞的道门**不同** ✗，D-1a 可单独先行 ✓。**2026-09-13 再复核（施工图 §5.5b 修正）** ✗：该结论被**推翻** —— 现有臂路的结果投递用**单常量** `survey.z_ret_value`（门 `7412` ✓，臂尾代码整段丢弃 ✓），而 `zcall-in-if-return` 的臂尾 `ret_safe(a)` 里 `a` 就是**站的子结果**（非 void ✗）⇒ D-1a 与 D-1b **不可分离** ✗，真正的切片是**一个“臂路每路径结果投递”**（代价 L ✗）。**2026-09-13 夜：已实施并转正** ✓（臂路每路径结果投递 ✓；tests 373→374、tests-bug 77→76 ✓，双模式 374/374 ✓；细节见施工图 §5.5b ✓）|
| 环内站（marker 在 loop 体内／环内捕获块内） | cancel-in-loop、control-while-opt-iter、control-loop-continue-label、multi-task-loop-zcall | 站嵌在 loop 体：恢复路需跳回环体内部（现有 loop_site 机制不含站） |
| marker 在内层容器内（catch/普通块内含站） | net-retry、shadowed-const-cross | `zEarlyRetOf` 硬禁臂内 marker（“R-road 重跑区不得承载 dispatch”）；需专门机制支持“容器内含站”的继续路 |
| 杂项 | errdefer-cancel-cross（`try z_call` 错误臂 ret）、labeled-block-break-zcall（带值 break 的标签块）、taggedunion-local-cross（站后 switch+ret）、shadowed-const-cross（保险容器） | 各自独立：错误臂早退／带值跳出块／站后 switch 尾部／嵌套保险容器 |

下一步优先级建议（每项独立验证，不破现有水位）：条件站（架构级，与 G1 mix 同源：单原语识别面
vs 组合 lowering 放宽）→ 环内站（最深）→ 杂项四例逐个。

**2026-09-13 实测复核（`--debug-log z_lower`）**：杂项四例（`errdefer-cancel-cross`、`labeled-block-break-zcall`、
`taggedunion-local-cross`、`shadowed-const-cross`）的失败模式**完全一致**——根 z_fn 的 `cfg survey` 都显示
`complete=true reason=none`（叶子侧健康），但报错都是两处 `z_call marker reached codegen` ⇒ 真因是**合成（comp）
lowering 静默放弃**，而非四套独立叶子缺口。因此：
- 我先前把它们排在独立“T3 杂项”是**错的口径**：它们是 G3 z_call 家族的**杂项子集**，优先级应服从本表（条件站 →
  环内站 → 杂项×4），且**先做诊断基建**（下表）；
- **诊断基建（建议优先，低风险）**：comp 侧与 `.drive`/`.spawn` 合成的各放弃点一律 `return false` **不打日志**
（见 `z_lower.zig:939-940` 的注释：“the comp side never uses todo; gates always reject with `return false`”），
导致“停在哪个子步骤”只能靠读源码形状反推。在合成各 `return false` 前插 `log.debug`（或在入口打阶段名）后，
上述四例、环内四例、条件站四例的诊断成本从“读形状”降为“读日志”。这是打开 T4/T5 的**先行条件**，不改变任何语义。

**插桩已落地（同日）**：`lowerCompPlant` 入口与六个放弃点全部打日志（`comp plant func=… stage=survey` /
`comp plant bail func=… site=<survey|fast-loop-slot|prepare|front-assemble|front-segment|switch|loop|flat|else-tail>`），
函数头 doc 写明缘由；全量 tests 367/367、bug 80（78 reject + 2 runfail）双确认**无语义影响**。
**实测定位**：四例（`errdefer-cancel-cross` / `labeled-block-break-zcall` / `taggedunion-local-cross` /
`shadowed-const-cross`）**全部停在 `site=survey`** ⇒ 六条装配器路径全部排除，缺口在 `plantSurveyShape` 内部
（该函数有 **150** 个 `.rejected` 出口，逐点插桩不现实）。
**下一步粒度（已备好锚点）**：在 survey 内部按块加里程碑日志——参数块 ~6040-6061、站点/被调块 ~6238-6324、
store/remat/cond 块 ~6463-6546；一次构建即可把“哪一块拒绝”读出来。

**已升级为逐指令轨迹（同日，`4c480df9`）**：主扫描/后扫描循环每迭代打一行 `comp survey scan|tail func=… inst=… tag=…`
⇒ 自 `comp plant bail` 往上读一条即得**肇事指令**。四例实测结果：

| 例 | 拒绝前的最后一条扫描 | 含义 |
|---|---|---|
| `errdefer-cancel-cross` | `inst=14 tag=try` | 错误臂展开（`try`） |
| `labeled-block-break-zcall` | `inst=6 tag=block` | 带值跳出块的标签块容器 |
| `shadowed-const-cross` | `inst=8 tag=block` | 嵌套保险块容器 |
| `taggedunion-local-cross` | `inst=17 tag=get_union_tag` | 站后 union tag 读 |

⇒ **T3“杂项四例”整体并入容器/站家族**（我此前的“独立杂项”分档作废）：真墙 = comp survey 只准入“站位于
函数体直筒顶层 + 少数容器形状”，站一旦被 `try`／`block`／裸 `switch_br` 包住即拒。`shadowed-const-cross` 归
“内层容器含站”族（与 `net-retry` 同族）。

**其中一步已补（同上提交）**：`compRematOk` 增准入 `.get_union_tag`（纯投影、无控制、同 operand 可确定性重算，
与已准入的 `array_elem_val`/`slice_len` 同类；union **值**本身靠 T2 的聚合准入负责 spill，两处缺一不可）。
效果：`taggedunion-local-cross` 的扫描从 `get_union_tag` **推进到 `inst=40 tag=switch_br`** ⇒ 真正剩余缺口 =
“顶层裸 switch 容器（站在臂内）” = 条件站族（T4）⇒ 该例已从杂项改归此族。
双模式全量复验：tests **367/367 ×2**；bug 80（Debug 78+2 / ReleaseFast 78+1+1，已知 `zfn-erru-cancel` 模式差）
——**无回归**。

**同日再修订（`--verbose-air` 单例 AIR + 门位定位）**：原稿的“四道独立的门”作废 —— 这一族**真因只有一个**：
comp 模型建立在“**站的子结果必须是 void** + 函数体只能有一个顶层 `ret_safe`（体尾、操作数为常量 `z_ret_value`）”
这根柱子上（`6763` arm / `6859` loop / `7034` switch 三处同款 void 支柱 + `7113`/`7116`/`7117-7124` 单点常量尾返回）。
四例实测落点：`zcall-in-if-return` = **`6708`**（else 臂无站）；`branch-promote-if-else` = **`6763`**（两臂各一站但子结果 `u32`）；
`cancel-in-loop` = **`6859`**（同款）；`taggedunion-local-cross` = 顶层裸 `switch_br` 无准入且顶层无 `ret_safe`（`7113`）——
它的 switch 是**尾容器**（臂内无站、两臂各自 `ret_safe`），故原“B 步 = switch 预定位”**不成立、作废**。
⇒ 真正的瓶颈是 **D = 非 void 站结果的投递**（survey 准入 + 每出口返回 + resume 实参），且它是 A 家族大半的前置；
新顺序：**D → C → A**。细节见 `docs/discussions/2026-09-13-container-admission-frontier.md`（已同步修订）。

### G3 z_yield 族（8 例）的形状分类（2026-09-13 夜，`--verbose-air` + `--debug-log z_lower` 实测）

共同形状：**marker 在头部（或紧跟首条语句），尾巴是某类“尚未准入”的值形状**（与 z_call 族的“容器/环”
结构问题不同族）。逐例尾巴：

| 案例 | 尾巴形状 | 备注 |
|---|---|---|
| `array-union-cross` | `return switch (tag0) { … }`（非 void switch 直接作尾） | 臂里取 union 载荷 |
| `asm-cross` | 内联汇编（`asm` 块）跨挂起点 | 数据的 `.assembly` 族 |
| `atomic-store-cross` | 原子存 + 全局读（tail `ret_safe`） | 见下：入场 AIR 看着完全合法却仍被静默 decline |
| `cancel-basic` | `if (@task().canceling) …` 早退（R = u32） | 与 item 8 的 cancel 语义相关 |
| `opt-opt-ptr-cross` / `optional-ptr-cross` | optional 指针链的 unwrap/取字段 | 非 void 尾值 |
| `vector-shuffle-splat` | vector shuffle/splat 构造 | 向量聚合值跨段 |
| `zfn-erru-cancel` | `@task().canceling` + `return error.Canceled`（错误联合） | 错误值作尾 |

**关键发现（已用探针二分定位到 tag，非门）**：`atomic-store-cross.job` 的入场 AIR 是完全正常、本该被承认的
叶子形状——`arg×3 / save_err_trace / dbg / atomic_store_monotonic / dbg / z_yield / dbg / load / dbg / ret_safe`
（marker 在顶层、尾是 `ret_safe`、无 loop、无 `.unreach`）——但 census 显示 `is_z_fn=true yield=1` 之后
再无任何 z_lower 日志，即 `lowerLeaf` 在某一门**静默 return false**，且该门从 AIR 表面看不出来。
`tests-probe/` 里做了一组最小探针（已删，配方如下）把范围缩到 **tag**：

| 探针体（均在 z_fn 内） | 结果 |
|---|---|
| `_ = @yield(); return 5;` | PASS |
| `_ = @yield(); return g;`（全局读） | PASS |
| `g = 5; _ = @yield(); return g;`（普通 store 在前） | PASS |
| `const v = @atomicLoad(u32, &g, .monotonic); _ = @yield(); return v;` | PASS |
| `@atomicStore(u32, &g, 5, .monotonic); _ = @yield(); return 5;` | **REJECT**（marker 泄漏） |
| `_ = @yield(); @atomicStore(u32, &g, 5, .monotonic); return g;` | **REJECT**（marker 泄漏） |

→ 结论：**与位置无关，就是 `.atomic_store_*` 这个 tag 未被准入**（普通 `.store`/`.store_safe` 全绿，原子读也绿）。
**根因与修复（2026-09-13 夜／晨，已修三例）**：`RefWalker` 对不认识的 tag 一律**保守弃权**（`ok = false`），而
`lowerLeaf` 的跨界扫描把“弃权”当拒绝（`if (!result.ok) return false;`）→ 整个函数静默 decline → marker
泄漏到 codegen。已修实例：
- `atomic-store-cross`：`visit` 的 `.bin_op` 白名单有 `.store`/`.store_safe`，却漏了四个 `.atomic_store_*`；
  而 Sema 的 `storePtr2` 对**所有** store tag 都走 `addBinOp`（形状 = `.bin_op{lhs = 指针, rhs = 值}`）。
- `asm-cross`：内联汇编的 Ref 操作数在 extra 记录里（先 outputs 指针、后 inputs 值），`visit` 没有 `.assembly`
  分支 → 弃权；且不只是“看得到”，**变量成帧重写也要靠 walker 触到这些 Ref**（asm 的 `"+r"` 输出就是
  局部变量的指针）。
- `cancel-basic`（**非 walker 类**，2026-09-13 晨）：叶子路把 `z_task` 就地改写为 `bitcast(task_arg)` 时只扫
  **顶层 body** ✗，而 `@task().canceling` 把 `z_task` 放在 `if` 臂的 block 里 → 叶子其实 `plant-ok`，但
  `assertLowered` 发现残留 `z_task` → 事务回滚 → marker 泄漏。修法：改写改用**递归体成员收集**
  （`collectBodyTagged`，由 `collectBodyAllocsIn` 泛化而来，同时消掉重复）。
修法：给 walker 补上对应 tag 的 Ref 布局、或补上未覆盖的**体成员**（`z_lower.zig`）；三例先后转绿
（已迁 `tests/`，双模式全量未破）。
定位手法（值得复用）：先用探针把“门”缩到“tag”或“形状”——`return 5` / 全局读 / 普通 store / 原子读全 PASS，
只有 `@atomicStore`（marker 前后皆然）REJECT；再在 `lowerLeaf` 五个检查点＋四个拒绝点插一行
`log.debug("leaf-probe: …")`，一次构建就读出“最后一句话”（如 `visit !ok user=atomic_store_monotonic`）
（需回滚插桩，不可入库）。`cancel-basic` 甚至连插桩都不用：`--debug-log z_lower` 现成的
`zassert: residual marker z_task` + `leaf rollback` 两行就指到了。

**剩余五例的重新分类（2026-09-13 晨，探针实测；原“逐 tag 白名单”预判被推翻）**：

| 组 | 案例 | 真因（已用配对探针判定） | 性质 |
|---|---|---|---|
| **非标量值跨挂起** | `optional-ptr-cross`、`opt-opt-ptr-cross`、`array-union-cross` | `leafNarrowGate` 的值规则只准入**标量**跨挂起（`int/float/comptime/bool/enum/error_set/pointer`），其余 `zigTypeTag` 直接 return true（拒） | **NYI 待实现**（不是设计边界，见 item 24）：把叶子 spill 扩到任意可布局类型即可 |
| 向量构造 | `vector-shuffle-splat` | walker 缺 `.shuffle_one/.shuffle_two` 分支；但**补上后 pass 会生错码**（GP fault）→ 说明弃权在兜住一个未实现的下行形状 | **item 23**（已回退，守住优雅拒绝） |
| canceling + 错误联合 | `zfn-erru-cancel` | 与 `cancel-basic` 同一个 `z_task` 缺口（已修，编译已过）；剩下的只是用例断言陈旧 | 待裁定（改指 `.canceled`） |

配对探针（已删，配方）：① `optional-ptr-cross` 把 `@yield()` 移到定义**之前** → PASS；② union 跨挂起 REJECT，
但把 switch **在挂起前**算完、只让标量跨 → PASS；③ `var v: @Vector(4,u32)` 直接跨挂起 → PASS（普通向量
var 没问题）；④ `@task()` 单独用（不读 `.canceling`）→ PASS；⑤ `if (@task().canceling)` 但 driver **不** `@cancel`
→ 仍 REJECT。结论：①②=跨挂起本身触发；④⑤=canceling 字段读触发，与 `@cancel` 无关。

---

## 6. 复现命令

```bash
./work/run-reject.sh                                        # 27 例，应全 REJECT
./work/run-tests.sh                                         # 真实水位（默认 60s 已足够）
./work/run-tests.sh -j1 zip-for-cross                        # 原 B5 形状，现应 PASS
./work/run-tests.sh -j1 slice-param-mut-cross                # 原 B4 形状，现应 PASS
grep -E '^(crash|runfail): ' work/log/run-tests/matrix.log   # 应为空 / 5 例 runfail
```

崩溃签名速查（当前应无输出 = 无崩溃）：

```bash
d=work/log/run-tests
grep -m1 -oE 'z_lower\.zig:[0-9]+|InternPool\.zig:[0-9]+' "$d/t_<case>.c.log"
```
