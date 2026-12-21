# zcall 结果放置收敛：caller-result 委托、共享 `.stack` 槽与终态写入契约

> 记录日期：2026-12-18。适用实现：编译器指纹
> `7508a7a2a092d0a00f2acead3ff541778abec8dd72cbe2da966bc93f02afabf0`（stage3 ReleaseSafe）。
> 范围：`zcall` 结果放置、取消 guard 判据、共享 `.stack` 槽与 Release 验证；块参数与 root
> `state.done` 载荷与 `.resuming` 载荷共享存储的问题不在本次初始实现内。同日后续方案已把每个
> zfn 的 `ret_ptr` 结果位置条件性放进 frame（`PointerFlow` 共享闭包 + 终态复制）并删除整套
> `remat_defs`/`emitRematPlace`，现行语义以 `docs/z-spec.md` §6 与 `docs/maintenance.md` 为准。
>
> 后续变更（2026-12-19）：值容器槽体系退役，`br` / `switch_dispatch` 的值投递改由块参数
> `z_label(T)` / `z_br(label, arg)` 承载，loop-switch head 也参数化；本文涉及 value container
> 与 loop-switch 操作数槽的段落是当时设计记录，现行机制见 `2026-12-18-block-params.md` 与
> `docs/z-spec.md`。

## 1. 决定

### 1.1 结果来源收敛为 caller-result 委托 / 共享 `.stack` / `.frame`

`zcall` 站点的运行期位结果只保留三种来源：

1. **`.caller_result`（日志 `direct`）**：唯一 laid-down reader 是紧跟站点的
   `.ret`/`.ret_safe`、两侧 UserRet 经 `TypeFacts.resolveInferredErrorSetUnion` 解析后精确相同、
   caller 有运行期隐藏结果位置。callee 自己的 `RetLocation` 决定保证结果指针写只发生在终态
   （`.direct`），或早写落在自己的 `ret_slot` 槽并在终态 `ret_load` 复制（`.frame`）；callee
   终态写 caller 的隐藏结果位置，caller 不建槽、不发射 load/store。它不是独立放置挡位。
2. **`.stack`**：其余站点中，每个 reader 都留在产生结果的同一 segment 内，且 callee 按自己的
   `RetLocation` 契约在终态写结果指针时，站点取得指向函数唯一共享 entry-zone alloca 的 typed 指针。
3. **`.frame`**：任一 reader 跨挂起时，callee 写 `locals` 槽；callee 自己的早写通过本函数
   `ret_slot` 槽与终态复制处理，不再改变调用站点档位。

`.store`/`.store_safe` 目的地、`.value_container`（`br` 进入容器）与 `.switch_dispatch`
（loop-switch 操作数槽）三种 direct 投递全部删除；源 AIR 的 store/ret/br 都是普通 reader。
（后续块参数化把 `br` 分支实参交给 `z_label(T)` 块参数、把 `switch_dispatch` 改为
`z_br(head, value)` 回边，值容器槽与 loop-switch 操作数槽均不再存在。）
`Delivery.zig` 与 place 重放代数（`DeliveryPlace`/`DeliveryRoot`/`DeliveryStep`）、
`delivery_steps`、`store_filled`、`loop_switch_delivery`、`call_result_target`、
`param_entry_load` 一并退役。`source-visible` 目的地只由 caller 尾代码写：callee 写结果槽后，
caller 在站点 guard 之后 load 结果并执行自己的源 store/ret/br。取消时源目的地保持调用前最后
一次写入，cleanup 读到的也是这个值，而不依赖 callee 是 leaf 还是 compositor。

AIR 类型判据沿用 Sema 的 coercion 形状：若 return 需要 coercion/cast，Sema 发出的
`bitcast`/错误集 wrapper 会成为站点结果的额外 reader，委托自然拒绝；两侧 `Type` 在解析后精确
比较（`resolveInferredErrorSetUnion`）避免 inferred error set 的 interned 形式漏判。

### 1.2 终态写入契约（`zfn_result_writes_terminal`，已删除的过渡实现记录）

> 用户裁定（2026-12-18）：改为 callee result location 条件性进 frame + 终态复制；本节只记录
> 7508 指纹上的过渡实现，相关表与调用点已删除（`PointerFlow` 共用闭包 + `Storage.RetLocation`）。

`ret_ptr` 是 return 结果位置的指针占位。`SessionTables.resultLocationWritesTerminal` 从所有
`ret_ptr_insts` 出发，沿指针派生 tag（bitcast、地址空间/optional/error-union cast、payload
指针、struct_field_ptr*、slice/ptr_elem_ptr、field_parent_ptr、ptr_add/sub、slice ptr/len 指针等）
做 taint，检查每个 `store`/`store_safe`/`set_union_tag`/payload-set 写的左值；只要任一写可以从
发射 CFG 到达挂起点（`SuspensionGraph.reachesSuspendFrom`，缺节点保守当 `true`），答案就是
`false`。答案不只看 store 的存在，也覆盖通过派生指针的读/写与指针逃逸。

- 计算在 body emission/verification 完成后由 `Session.publishResultWrites` 发布到
  `Zcu.zfn_result_writes_terminal`；`CallSite.decode` 读为 `callee_result_writes_terminal`，缺失
  默认 `false`（保守走 frame）。
- 非终态 callee 的调用站点在 `Storage.Placement.callResult` 强制 `.frame`，并在
  `SessionTables.collectCallResults` 拒绝 caller-result 委托；这使 entry-zone `.stack` 槽被下一次
  drive 重发、或重发的 caller 隐藏结果位置不会丢提前写入的字节。
- 契约检查是偏保守的：无法证明的写/未知节点落到 `false`，代价只是帧槽，不会把不安全的写
  误判为可委托。契约没有单独的单测，由 `tests/zcall-result-early-write.zig`、
  `tests/zcall-result-early-write-internal.zig`、`…-internal-compositor.zig`（早写复合返回强制
  frame）、`tests/zcall-result-large-aggregate.zig` 与 placement 门覆盖。
- root 隐藏结果是 `task.state.done` 载荷，与 `.resuming` 载荷共享 union 存储的覆盖风险属于另一条
  open item（`docs/open-issues.md` 的“root zfn 的 `state.done` 载荷与 `.resuming` 载荷共享存储”
  条）；本条只约束 zcall 站点写入 caller 的结果槽/隐藏结果位置。

### 1.3 `.stack` 共享 entry-zone alloca

所有 `.stack` 站点共用函数级唯一 alloca：

- 大小取各站点结果类型的最大 `abiSize`，对齐取最大 `abiAlignment`（`[max_size]u8` 原生 alloca
  带该对齐）；每个站点在入口区生成按自己结果类型的 natural pointer bitcast，callee 与 load
  都使用该 typed 指针；
- 逻辑站点字节和 `stack_bytes` 与物理 alloca 的 `stack_alloca_count`/`stack_alloca_bytes`/
  `stack_alloca_align` 在 `call-result-placement` 行分别报告，`PlacementAudit.Placements.PlacementCounts.callResult` 校验
  两者一致；
- 不需要额外的重叠/liveness 证明：`.stack` 的判据是 `zInstResultStaysInSegment`，所有 reader
  都在产生结果的同一 segment；其他 `zcall` 本身是挂起点，若 reader 落在下一次挂起之后它就会
  被判 crossing 而进 `.frame`。嵌套 `zcall` 实参的内层结果在外层 callee 终态写之前已作为实参
  复制/读取进子帧；互斥分支与循环每次执行也在下一次写之前完成读回；每次 drive 重新分配
  entry-zone alloca 保证 reissue 后指针指向本次 drive 的槽。
- 无 reader 站点仍有合法对齐的 `.stack` 槽并传给 callee，只是不铺 load、不打印
  `call-result-load` 行。`tests/zcall-result-no-reader.zig` 与 `check-call-result-load.py` 的
  no-reader pin 断言 worker 的 8-byte align-8 alloca、callee 实参确实指向它且 callee 按 align 8
  写入。

### 1.4 取消 guard 判据

`CallTailShape` 只保留两种形状：

- `.delegated_direct_return`：站点满足 caller-result 委托条件；
- `.zero_width_direct_return`：站点结果零宽，continuation 到达不产生 store 的零宽返回；`.ret`
  /`.ret_safe` 的操作数不必是站点本身，终端 `.ret_load` 仅在 caller 自身 `ret_location == .none`
  时视为空操作（runtime-bit caller 的 framed `.ret_load` 仍保留 guard）。

`collectCallTails` 只在 continuation 不含 caller-authored 代码（无 store、无结果读、只允许
不落运行期代码的记录与 ret/ret_load）且站点自己的尾形成立时省略 guard；cleanup child 只有在
其 body 含运行期指令时才 veto，只含调试/无运行期记录的 cleanup 视为没有可观察清理。原 `.store`
direct 尾形删除后，所有源 store/ret/br 复制结果的站点都保守保留 guard；`zcall-tail-cancel-pure`
的两个 store 尾负向对照与 `cancel-cleanup-reads-result-location` 按新语义更新（cleanup 读到源
目的地调用前的 7，而非 callee 槽内容）。

### 1.5 跨挂起 TLS 指针按普通 spill value（2026-12-18 用户裁定，已实施）

本指纹的实现曾用 `remat_defs`/`emitRematPlace` 在 crossing reader 前重发纯 TLS place 链。
用户裁定（2026-12-18）废除该机制：zfn body 等价于显式结构体状态 + 普通函数，挂起是保存状态并
return，resume 是按保存状态继续执行。任何在挂起前求值/保存的 thread id、`&tls_var` 或
`runtime_nav_ptr` 派生链都只是普通 spill value：lowering 在定义点放入 `frame.locals`，恢复后
读回同一份保存值，**不做**重定位、修补或 replay。需要当前 drive 的线程上下文时，用户应在
操作点显式调用线程 API／实时访问 TLS 变量。旧 remat 机制已删除；
`tests/zcall-store-delivery-threadlocal-*` 与 `tests/zcall-threadlocal-folded-const.zig` 等跨线程
钉子已改为冻结值预期，并新增 `tests/threadlocal-live-cross-thread.zig` 与
`tests/zcall-threadlocal-projection-frozen.zig`。

## 2. 取舍与未采用方向

- **代价**：非委托的大聚合返回与 store 目的地不再有 direct 拷贝消除。store 目的地至少多一次
  结果槽 store/load 与 caller 尾 store；块参数 join 的跨挂起值在 label 处 spill store、读者按组
  槽 load；loop-switch head 的回边以 `z_br(head, value)` 送入 phi（无专用操作数槽）。ReleaseFast
  优化后 LLVM 可折叠部分小槽（见 §3 的 IR 读数），Debug/ReleaseSmall 仍能看到实际槽与复制。以 `tests/zcall-result-large-aggregate.zig` 的 64-byte `Big` 为例，pre-opt IR 中
  store_root 有 3 个 alloca 与 4 个 64B `memcpy`（共 256B，含源码初始化/返回复制），
  container_root 有 5 个 alloca 与 6 个 64B `memcpy`（共 384B），而委托的 direct_root 有 0 个
  alloca/0 个 `memcpy`。这是可见的指令/字节代价，换来语义统一（源目的地只在 caller guard
  之后写）与删掉整套 place 重放/目标准入。
- **共享 `.stack`**：只减少 entry-zone alloca 数量、帧栈字节与对齐 padding；逐站点的 callee
  store 与 reader load 动态次数不变。它不减少 `.frame` 槽，也不改变无 reader 站点的 ABI 指针。
- **终态写入检查**：多一次 `ret_ptr` 派生闭包遍历与发布表；保守 false 兜底会让少数无法证明
  的形状退到 `.frame`，不丢正确性。没有采用“要求 root 结果写必须 terminal 否则拒绝”的
  严格拒绝路线，也没有在本条内实现 root 专用结果暂存或 `Task.state` 布局改动（后者是另一条
  open issue 的待讨论方向）。
- **不保留 direct store/value_container/switch_dispatch**：没有为 store 目的地（以及后来的块参数
  join／loop-switch head）保留
  `compileDeliveryPlace`/replay 机制；其复杂度与目标准入分支大于少数大聚合拷贝消除的收益，
  并且 store 直接写目的地会在取消路径上违反“源目的地在 guard 之后写”的语义。
- **不做**：块参数与 block-param `z_label(T)`/`z_br(分支实参)`、Emitter 隐式 fallthrough 契约化、
  `Task.state` ABI 布局变化、root `state.done`/`.resuming` 共享载荷隔离。设计与取舍见
  `docs/discussions/2026-12-18-block-params.md`。

## 3. 验证与读数

均在上述指纹上测得；未列出的模式/全量套件不隐含通过。

- **Build**：`./work/build.sh` **BUILD OK**（stage3 ReleaseSafe，
  `0.15.2+co.7508a7a2a092d0a00f2acead3ff541778abec8dd72cbe2da966bc93f02afabf0`）。
- **Debug 全量**：`./work/run-tests.sh` **850/850 PASS**；`./work/run-reject.sh` **150/150
  REJECT**；`./work/run-unit.sh` **158/158 PASS**；`./work/gates.sh` **pass=65 red=0 skip=0**。
- **Release 定向**（`-OReleaseFast` 与 `-OReleaseSmall`，各 **53/53 PASS**，覆盖
  `zcall-result*`、`zcall-store-delivery*`、`zfn-call-result-load*`、
  `switch-continue-call-result*`、`threadlocal*`、`zfn-inline*`；`mode-scope` 仍排除 3 个
  safety-only 用例）。
- **大聚合 `call-result-placement` 与 IR**（`tests/zcall-result-large-aggregate.zig`）：
  - direct_root：`total=1 direct=1 stack=0 frame=0 direct_bytes=64`，共享 alloca 计数 0；
    pre-opt IR 0 alloca、0 memcpy；ReleaseFast opt 33 条指令、0 alloca、0 memop。
  - store_root：`stack=1 stack_bytes=64 stack_alloca_count=1 stack_alloca_bytes=64
    stack_alloca_align=8`；pre-opt IR 3 alloca、4×64B memcpy；ReleaseFast opt 40 条指令、
    0 alloca、2 个 memop（64B memset + 64B memmove）。
  - container_root：`stack=2 stack_bytes=128 stack_alloca_count=1 stack_alloca_bytes=64
    stack_alloca_align=8`；pre-opt IR 5 alloca、6×64B memcpy；ReleaseFast opt 54 条指令、
    0 alloca、0 memop（LLVM 将复制拆成标量字段写）。
  - loop-switch 形状 `switch-continue-call-result-operand`：`stack=1 stack_bytes=1`（共享
    1B align-1 alloca）；pre-opt 模块有共享结果槽与 loop-switch 操作数槽两个 i8 alloca；
    ReleaseFast opt 38 条指令、2 alloca、7 load、7 store（其中 switch head/dispatch 的槽
    读写是独立于结果槽的操作数槽）。
- **`bench-resume`**（`./work/run-coroutine-cost.sh bench-resume`，5,000,000 rounds，pair）：
  ReleaseFast z **1,141 ps**（native 1,511；z/native 75%），ReleaseSafe z **1,080 ps**
  （native 861；125%），Debug z **6,622 ps**（native 2,111；313%）。上一水线 539fe897 的
  记录是 ReleaseFast 1,358 / ReleaseSafe 1,282 / Debug 7,297 ps；本次读数在同一台机器上
  复查，不构成跨机比较，也不以单次 probe 推断全语料收益。
- **未跑**：全量 ReleaseSafe/ReleaseFast/ReleaseSmall 测试矩阵、`run-bug.sh` 全量、
  `run-cross-targets.sh`、全量 `shape-matrix.py metrics`/`run-shape.sh`/sweep。

相关钉子：`work/gates/check-placement-reach.py` 的精确计数与新增
`stack_alloca_*` 校验；`check-call-result-load.py` 的十五个 load pin 与 no-reader pin；
`check-zcall-tail-cancel.py` 的六组纯返回/负向尾形；`check-log-schema.py` 的新字段闭集。

## 4. 值得回看的点

- **终态契约已由用户裁定（2026-12-18）迁移到 root 方案并实施。** 本文件 §1.2 的
  `SessionTables.resultLocationWritesTerminal` / `Zcu.zfn_result_writes_terminal` 及
  `CallSite.callee_result_writes_terminal` 已删除；现行方案由 `PointerFlow` 共享指针派生闭包
  判定 `ret_ptr` 的跨挂起访问/逃逸，`ret_slot` 槽 + 终态复制统一 spawn/resume/cancel/zcall
  的结果交付。
- **终态 taint 的两个漏判形状已由新方案和回归牙齿消除。** 旧检查在 `rewriteStorage` 之后读 live
  操作数，会漏掉直写 `ret_ptr` 的 `set_union_tag` 与跨挂起派生字段指针；新方案在 prologue 前
  重算 `ret_ptr` 根，`ret-location-union-early-write` 与
  `ret-location-field-pointer-cross-suspend` 钉住这两颗牙齿。
- **共享 `.stack` 的无重叠论证依赖 segment 判据。** “所有 reader 同段 + 其他 zcall 是挂起点”成立时
  共享才安全（详见 §1.3 与 `z-spec.md` §6）；若未来引入不切 segment 的新的挂起/协作原语，或改变
  `zInstResultStaysInSegment` 定义，需重新检查这一前提，不能只看共享计数门。
- **非委托站点的代价是可观察的。** `store_delivery`/值容器/loop-switch 删掉 direct 后，
  store/容器/switch 路径增加结果槽 load/store/copy（块参数化后改由块参数 phi/spill 承载）；`tests/zcall-result-large-aggregate.zig` 的
  IR 字节读数与 §3 的 ReleaseFast/ReleaseSmall 定向结果只是样本，未跑全量 Release 矩阵；
  若后续发现大聚合热路径回退，优先回看 `docs/open-issues.md` 的显式 out/大结果写法建议，而不是
  恢复针对源码可见目的地的 direct 写（会破坏取消时源目的地在 guard 之后写的语义）。
- **取消语义与跨挂起 TLS 指针的回归面。** `cancel-cleanup-reads-result-location` 现在断言 cleanup 读
  源目的地调用前的 7，`zcall-store-delivery-*` 与 `zcall-threadlocal-*` 按 §6.9 的冻结值语义
  更新；用户裁定（2026-12-18）已删除 `SpillRecord.remat_defs` / `BodyPrologue.emitRematPlace`，
  所有跨挂起保存的 thread id、TLS 指针与 `runtime_nav_ptr` 链走普通 spill 帧槽。
- **direct resume value 的续点快照。** `ret_location == .direct` 时 `ret_ptr` 写直接落到隐藏
  result；root 的隐藏 result 是 `state.done` 载荷，与 `.resuming` 共用 union 字节，resume drive 里先写
  结果字段会覆盖尚未读取的 resume 参数。direct resume value 在该条件下于 yield 续点先发一条 payload
  load 并重定向全部 reader（`SlotLoads.installContinuationSnapshot`，`anchor_kind=continuation`），
  仍然不建 frame slot；快照入口不满足不变量时直接 abort，不回退旧分组；`tests/ret-location-direct-resume-snapshot.zig` 与
  `tests/ret-location-delegated-resume-snapshot.zig` 钉住 root 与委托 zcall 链两形状，
  `check-placement-reach.py` 钉住 `ret-location direct=1 frame=0`。
- **未跑清单**（见 §3）：全量 Release 矩阵、`run-bug.sh`、跨目标与全量 shape/placement 普查；
  本轮水线以 `docs/open-issues.md` §2 记录的指纹与计数为准。
