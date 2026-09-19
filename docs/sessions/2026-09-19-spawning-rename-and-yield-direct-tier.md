# 2026-09-19 深夜接力卡：`.spawning` 改名 + yield **direct 档**（= 2 档定稿）

> 状态 ✓：**全部已裁定 ✓、未施工 ✗**（用户指示：先记卡，压缩 context 后再做 ✓）。
> 坐标 ✓：`HEAD = c98bc8b9` ✓、工作区 **CLEAN** ✓、已推送 ✓。

---

## 1. 用户裁定（四条 ✓，按依赖顺序 ✓）

1. **改名** ✓：`state.running` ⇒ **`.spawning`** ✓（用户提议 ✓，我赞成 ✓）。理由 = 该变体**唯一写者是 spawn 头** ✓（`expandSpawnOne:3125` ✓）且**无 payload** ✓，与 `.resuming: ResumeArg` 构成一对：**首驱（无接续上下文）** vs **接续驱（有上下文）** ✓。
2. **spec 定稿 (B)** ✓：**去掉"`@yield` 醒来会消费 `.resuming`"的设定** ✗ ⇒ 改为 `.resuming` 与 `.spawning` **存留长度相同** ✓（都 = "本次 drive 正在进行" ✓），**唯一区别 = 前者带 payload** ✓（= 接续点上下文 ✓）。⇒ spec §5.3-3 的"切 state = `.running`"必须删 ✓，同步 §2 类型层 / §5.6 流转图 / §6.5 措辞 ✓。
3. **yield 0 档 = 直读 payload** ✓ ⇒ **取代栈档** ✓（判据相同 = "读全在同一次运行内" ✓）⇒ yield 阶梯最终 **2 档：direct + frame（跨挂起）** ✓；**删 `yield_stack`** ✓、同运行 yield **连 head 都不需要**（无复制 ✓）；census 改 `direct/frame` 两列 ✓。
4. **钉子** ✓：新增"**运行中读 state**"测试 ✓，断言 drive 内 `.resuming` **持续** ✓ ⇒ 把 0 档依赖的不变量钉死 ✓（用户原话：必须用钉子彻底盯住 ✓；代价 = 永久放弃 (A) ✓，用户已知并接受 ✓）。

## 2. 本轮实测事实（防压缩丢失 ✓）

* **`@resume` / `@cancel` 共享主干 ✓**(用户判断正确 ✓):两者都 `decodeDriveChain` ✓ + `driveActorInner` ✓;`expandResumeOne` 只是 splice + clobber ✓;`expandCancelOne` = **读 canceling ✓ + `store(.bool_true)` ✓ + 端点闸门 ✓ + 同一个 `driveActorInner`** ✓(`z_lower.zig:2490` 注释自证 *"spec 5.5: @cancel = set-bit + @resume"* ✓)。**✗ 就地更正（2026-09-19 ✓）**：我先前写“cancel 无 arg ⇒ `need_arg_payload=false` ⇒ 不写 payload ⇒ `.resuming.payload` 是上一轮遗留” ✗ —— **错** ✓。实测（用户纠正 ✓）：`BuiltinFn.zig` 里 `@cancel` 与 `@resume` **同为 `param_count = 2`** ✓；`decodeDriveChain` 对两个 marker 取**同一个** `arg_ref`（`air_extra[marker_payload + 1]` ✓）；spec `:71` 原文即 `@cancel(t, arg)` ✓、`:209` 专节 ✓ ⇒ **cancel 驱动会写它自己的 payload** ✓ ⇒ 它是**一次新的接续上下文** ✓，**不存在陈旧 payload** ✗（已撤 ✓）。
  ⇒ (B) 措辞因此更干净 ✓：**`.resuming` 的 payload 在任何 drive 内都有效**（resume ✓ / cancel ✓）✓。
* **drive 收尾三分 ✓**（用户描述**有一处笔误** ✗）：`ret == .yielded` ⇒ `.yielded` ✓；`ret == .done` ⇒ **`canceling ? .canceled : .done`** ✓（**不是 `.yielded`** ✗）。见 `driveActorInner:2490-2512` ✓。
* **端点闸门 ✓**（用户未提 ✓）：`@cancel` 先读 tag ✓，∈ {`.done`, `.canceled`} ⇒ 整段跳过（幂等 ✓，不置 flag ✓）；瞬态（`.spawning`/`.resuming`）⇒ 落在 drive 守卫 ⇒ **panic** ✓（"unreachable from a driver" ✓）。
* **`.resuming` 写在 cancel 路径上不可省 ✓（重要 ✓）**：它是"**drive in progress**"标记 ✓ ⇒ 也是**重入守卫**的依据 ✓（若 cancel 期间保持 `.yielded` ✗ ⇒ 自 `@resume(self)` 会被**放行** ✗ = 重入驱动 + 帧损坏 ✗）⇒ 方案 (γ) 已否决 ✓。
* **`@task` ✓**：= 读当前 actor 的 **实参 0** ✓ = `task: *anyopaque` ✓（entry ABI 三元组 = task / frame / result ✓，见 `driveActorInner` 的 recall 实参序 ✓）。
* **原语清单 ✓**：`README.md:55` = **2 关键字**（`z_fn`/`z_call`）+ **6 原语**（`@spawn`/`@yield`/`@resume`/`@cancel`/`@Task`/`@task`）✓ ⇒ **没有别的** ✓（后两个是编译期的 ✓；z-tag 共 7 ✓）。
* **✗ 已结项（用户裁定 2026-09-19 ✓）**：`emitCancelGuard` **只挂在 station 路径** ✓（唯一调用点 `emitStation` 内）⇒ **yield-only（leaf）的 z_fn 没有强制回卷** ✓ —— 这**不是缺口** ✓，而是 spec 早写死的设计 ✓：**leaf 的取消完全协作式** ✓（自己读 `canceling` 自判 ✓），且特意要求 leaf **不返回需要释放的资源类值** ✗（fd / 堆内存等 ✓）⇒ “返回什么值”本身就是协作契约 ✓。**强制回卷只发生在含 `z_call` 的 z_fn** ✓（那些才有跨级 drain/回卷 ✓）。

## 2.1 用户伪代码核对（2026-09-19 ✓）

用户给出的 `@cancel` / `@resume` 展开伪代码（`switch (state)` 分派 + 驱动 + 调用后按 ActorRet 写回）**与实现基本逐字等价** ✓（`expandCancelOne` ✓ / `expandResumeOne` ✓ / `driveActorInner` ✓）。四处细化 ✓：

1. **cancel 的 else 不是就地 panic** ✓：闸门只有两臂 —— `is_terminal(.done || .canceled)` ⇒ 跳过 ✓；否则 ⇒ `store(canceling=true)` ✓ + **同一个 `driveActorInner`** ✓ ⇒ 瞬态（`.spawning`/`.resuming`）走驱动后被 drive 守卫 panic ✓（注释自述 *“the transient states are unreachable from a driver … reports them as the misuse they are”* ✓）⇒ **可观测结果等价** ✓（先置位再 panic ✓，无后续影响 ✓）。
2. **resume 的 payload 写是条件性的** ✓：`need_arg_payload = abiSize(arg) != 0` ✓ ⇒ 零宽 `ResumeArg`（void/`struct{}`）只切 tag ✓、不写 payload ✓（等价于“存个零字节” ✓）。
3. **`.done` 保留 payload ✓（你说得对 ✓）**：结果早由 root actor 经 `ret_ptr` 直写进 `&task.state.done` ✓；驱动的 `setUnionTag(.done)` 只动 tag ✓ ⇒ **payload 必须不被覆盖** ✓；`canceling ⇒ .canceled` 时那份字节变成**非活动变体** ✓（依 spec §6.4 协作 ✓）。
4. **spawn 尾没有 `canceling` 分支 ✓（首驱特有 ✓）**：`expandSpawnOne` 只写 `yielded`/`done` ✓（`z_state_canceled` 在两个 spawn 写点都不出现 ✓）。理由 ✓：**首驱期间没人能拿到本 task 的指针** ✗（spawn 尚未返回 ✓）⇒ `canceling` 不可能被置起 ✓；而 resume 可把 `*@Task()` 当 arg 传进来 ✓ ⇒ 从第二驱起才需要该分支 ✓ ⇒ 这正是 `.spawning` 值得独立命名的又一证据 ✓。
5. 另 ✓：**`.yielded` 由调用点写回 ✓**（actor 只 `ret` 一个 `ActorRet` 枚举 ✓，自己不动 state ✓）；嵌套子（`z_call`）**没有** state 可写 ✓（它是父帧的一部分 ✓，无 Task ✓）。

## 3. 施工单 ✓（顺序 = 依赖顺序 ✓）

**① 改名 `.running` ⇒ `.spawning`**（含栅栏 ✓，不同步就编译期炸 ✓）：
`work/zig-src/lib/std/ztask.zig:99` ✓、`work/zig-src/src/z_lower.zig:161` 的 `variantMatches(..., "running", ...)` ✓、常量 `z_state_running` ⇒ `z_state_spawning` ✓（`:90`/`:161`/`:3095`/`:3125` ✓）、`docs/zpass-final.md`（§2 ✓ / §5.5 ✓ / §5.6 ✓ / §6.5 ✓）、`docs/zpass-glossary.md`（+ 旧名桥接行 ✓）、`tests/task-anno-switch-arms.zig`（`.running` 臂 ✓）、README 若有 ✓。
**② spec 定稿 (B)**：删 §5.3-3 的切 `.running` ✓；§5.6 图改为 `.spawning/.resuming` 并列 ✓；§6.5 明写"两个瞬态都持续整个 drive ✓；`.resuming.payload` 只在 resume 驱动有意义 ✓"。
**③ yield direct 档**：版式区 `yield_slot_req` 循环 ⇒ 同运行（`flatCfgMarkerReadsStayInRun` ✓）者**不分配任何槽** ✓（入口区只算一份 payload 指针 = `task_arg` + state 字段 + `.resuming` 字段 ✓，3 条 ✓）；跨挂起者 ⇒ `frame.appendLocal` ✓ + head 复制 ✓（`emitYieldResumeHead` 只为 frame 档保留 ✓）；发射区读侧指针 = payload 指针 / 帧 `field_ptr` ✓；**删 `yield_stack` map + 字段 + `yieldSlotPtr` 的栈分支** ✓。
**④ census / 门 / 钉子**：`flat cfg yield slot: direct=… frame=…` ✓；`check-delivery-ladder.py` 的 `YIELD_TIERS = ("direct", "frame")` ✓ + 钉子 `tests/yield-slot-ladder.zig` 扩（同运行 ⇒ direct ✓ / 跨 yield ⇒ frame ✓ / 循环两形状 ✓）+ **"运行中读 state"** 新钉 ✓（`*@Task()` 自指针 = 全局或 ResumeArg 传入 ✓，断言 drive 内 state 仍是 `.resuming` ✓）。
**⑤ 复测水线**：`./work/run-unit.sh` ✓（57/57 ✓）、`./work/run-tests.sh` ✓（Debug **491+1**）+ `ZIG_CO_ZFLAGS="-OReleaseFast"` ✓（栈/生命周期类必跑 ✓）、`./work/run-reject.sh` ✓（42 + **六关** ✓，两模式 ✓）、`gen-shape-matrix.py metrics` ✓（预期矩阵仍 **0 变化** ✗ —— 生成器无有值 yield ✓）、`frame-bytes-census.py` ✓（yield census 应显示 **direct=N / frame=4** ✓）。
**⑥ 记档**：`docs/zpass-perf-baseline.md` 追一行（指令数应再降 ✓、`frame_bytes` 不变 ✓）；术语表加「yield 结果槽阶梯（**两档**）」并**改**旧行 ✗；`docs/zpass-roadmap.md` §17 更新 ✓；`docs/README.md` sessions 计数 ✓。

## 4. 不变量（0 档的正确性前提 ✓，必须写进注释 + 钉子 ✓）

> **`.resuming` 及其 payload 在本次 drive 全程有效 ✓**（= (B) 定稿 ✓）。
> 一旦有人按旧 spec 在续点补"切 `.running`" ✗，direct 档会**静默错值** ✗ ⇒ 这就是钉子存在的理由 ✓。

## 5. 落地结果 ✓（2026-09-19 深夜，同一轮 ✓）

* **① 改名** ✓：`running` ⇒ `spawning`（源码/测试 13 处 ✓ / spec 6 处 ✓ / `z-guide` 1 处 ✓ / std 注释 2 处 ✓；variant 序不变 ✓ ⇒ 无 ABI 变化 ✓；栅栏按名查询 ⇒ 漏一处就响亮失败 ✓）。
* **② spec 定稿 (B)** ✓：删去“醒来切 `.running`” ✗，明写 `.spawning`/`.resuming` **存留整个 drive** ✓、后者载本次接续上下文 ✓（resume/cancel 的 arg 都写入 ✓）。
* **③④ yield direct 档** ✓：同运行 ⇒ **不占槽、不复制** ✓（直读载荷 ✓）；跨挂起 ⇒ 帧槽 + `emitYieldResumeHead` 复制 ✓；`yield_stack`/`yieldSlotPtr` **已删** ✓；census 改 `direct/frame` ✓；门 `YIELD_TIERS` 改 `(direct, frame)` ✓；钉子注释同步 ✓（断言一字未改 ✓）。
* **⑤ 水线（最终树 ✓）**：Debug 语料 **491/491** ✓；reject **42/42 + 六关** ✓；单测 **57/57** ✓；**ReleaseFast 语料 491/491** ✓ + reject 42/42 + 六关 ✓；矩阵 156 例 **逐项与基线相同** ✓（控制组 ✓）；语料普查 **878 帧 / 均 15.8** ✓ 不变；yield 档合计 **direct=36 frame=4**（= 40 有值 yield ✓，与上轮 36/4 一致 ✓）；第六关 `yield-slot-ladder: direct=5 frame=2` ✓；`declines=0` ✓。
* **⑥ 记档** ✓：`zpass-perf-baseline.md` §2.3 重写 + 历史表追行 ✓；术语表改行 + 桥接 `yield_stack → yield_direct` ✓；roadmap §17.2 重写 ✓。
* ✗ **我自己的口算错（已更正 ✓）**：上一条汇报里我把 pin 的 census 口算成 `direct=4` ✗ —— 实为 **5** ✓（3×`1/0` + 2×`1/1` + 1×`0/0` ✓）；门本身**无跨例串联** ✓（已用 `gate-delivery-ladder` 日志逐例核过 ✓）。

## 7. 后续接续（2026-09-19 晚 ✓）

* **派发机制调研已入档** ✓：`docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` ✓（用户四问全部实测回答 ✓）。结论摘要 ✓：① “多数编译器用稠密 switch”大体成立 ✓，但**本工具链自己的 `switch` 降级就是 `@__jmptab_*` + `indirectbr`** ✗ ⇒ 写 switch 未必能摆脱 indirectbr ✓；② indirectbr **并未**阻断优化 ✓（ReleaseFast 实测 **7 → 1** ✓，存活那处还被 jump threading 分出 `.thread` 块 ✓）；③ “alloca 不能提寄存器”的根因是**地址逃逸**（槽指针交给子 ✓，实测 `%3 = alloca i32` 被传进调用 ✓），**与 dispatch 无关** ✓；④ 改造 **估 200–400 行 + 中风险** ✓、运行时收益 **≈0**（每次 park 省 3 条 ALU ✓）⇒ **ROI 低 ⇒ 不做** ✗。
  * ✗ **就本轮我自己的口误更正** ✓：我先前说 direct 档“省真实栈流量” ✗ —— 那是外推 ✓（无逃逸的 yield 槽 alloca 在 ReleaseFast 下**很可能已被提升** ✓ ⇒ 该档确定收益只是**指令数/IR 体积** ✓；栈档已删 ⇒ 要测需回退重建 ✓，记为未测项 ✓）。
  * ✗ **方法坑记录** ✓：手写 `.ll` 夹具做 A/B **不可靠**（LLVM 看穿 undef/常量传播 ⇒ 把循环与槽 store 全删 ✗）；且默认 **Debug 模式 LLVM 不优化** ✗ ⇒ 必须 `-OReleaseFast` + 真 IR ✓。
* **“运行中读 state”钉子已补** ✓：`tests/state-during-run.zig` ✓（`@task()` 读自己 state ✓：首驱 `.spawning` ✓ / 续驱 `.resuming`（在 `@yield` 返回之后 ✓）✓）；**已按 tripwire 铁律实测触发过** ✓（模拟旧 spec 切回 ⇒ `runfail` ✓，撤销后 PASS ✓，二进制字节级回一致 ✓）。语料 **491 → 492** ✓。

## 6. 遗留（别混进本轮 ✗）

* 发布口径 A ✓（tag `0.15.2` ✓ + 是否发产物 ✓）—— 用户“暂时不急” ✓。
* `.running` 第三态 ✗ —— 已被 `.spawning` 取代 ✓。
* 我上一轮曾错说"0 档可行且健全" ✓ ⇒ 已就地更正为"依赖 payload 存留不变量" ✓（见 `sessions/2026-09-19-delivery-ladder-landing.md` §5 ✓）。
