# zpass 路线图：功能完整度现状与剩余工作

> 性质：**长期指导档**（不是会话记录 ✓）。维护方式：**只追加 dated 更新行** ✓，不重写历史结论 ✓。
> 初版 2026-09-17 晚 ✓。判据来源：`docs/zpass-open-issues.md`（活台账 ✓）+ 实际水线 ✓。
> 关联：`docs/zpass-final.md`（spec ✓，最高优先级）、`docs/sessions/2026-09-17-handoff-evening.md`（当晚接力卡 ✓）。

---

## 1. 现状：语义上已过"最危险的一段" ✓，功能上还差若干**优雅降级**项 ✗

**水线（2026-09-18 凌晨，最新 ✓）**：`tests/` **475/475** ✓（Debug ✓ + **ReleaseFast ✓**）、形状矩阵
**156/156**（156 种形状**全部**可下降 ✓）、`flat cfg decline` **0** ✓、verifier 回滚 **0** ✓、
`run-reject.sh` **42/42** ✓ + `gaps=0` ✓ + `audit 0 findings (56 impure scopes)` ✓ + lockstep ✓、
`tests-bug/` 池 **0** ✓、`tests-probe/` **0** ✓。
> 沿革：466（09-17 晚 ✓）→ 468（B1 终态取消 ✓）→ 472（`error_union` 值跨挂起 ✓）→ 473（item 22 结项 ✓）→
> 474（原语位置覆盖面 ✓）→ **475**（b1 对齐 + 新钉 `spawn-align-request` ✓）。指纹随源码内容变化 ✓
> （权威判据是 stale 守卫 ✓，不要拿指纹对账 ✗）。

**这些数字意味着什么** ✓：主路径上**没有已知的形状缺口** ✓、**没有静默错值** ✓（危险的一类已关账 ✓）。
**但"功能完整"不等于达成** ✗：下面 A 组是**已定性、只差实现**的功能项 ✓，它们全都**优雅弃权**
（编译期 reject 或走 fallback ✓）——即"不支持但不骗人" ✓。

---

## 2. 剩余清单

### A. 已定性待实现的功能项 ✗
| # | 项 | 台账 | 状态 |
|---|---|---|---|
| A1 | **条件站族变体**（`arm_sites`：单臂 / 非 void 子结果 / 臂内后置码） | item 22 | **已消解 ✅（无需拍板）**：三例 + `zcall-in-if-return` 早在 `tests/` 全绿 ✓；旧机器随 L2d 全删 ✓（`straight_allocs`/`arm_sites` 0 命中 ✓）；新增 7 形状回归钉 `tests/zcall-arm-family.zig` ✓ |
| A2 | **非标量值跨挂起**（白名单扩族） | item 24 | **①② 已实施 ✓**（`362b86de`+`8afda9b5` ✓）；**`error_union` 亦已落地 ✓**（2026-09-17 夜 ✓，4 钉子 ✓）；**③ 亦已闭合 ✓**（2026-09-18 ✓：探针实测“嵌套区域聚合值跨挂起” **PASS ✓** ⇒ 转正 `tests/nested-region-aggregate-cross.zig` ✓；详见台账 item 24 ✓） |
| A3 | `@shuffle`/`@splat` 跨挂起 | item 23 | ✅ **已支持（2026-09-18 更正 ✓）**：`tests/vector-shuffle-splat.zig` 已在 `tests/`、**双模式全绿** ✓（本机 483/483 ✓）；item 23 真因（槽指针**对齐过声称** ✗）已于 `82a3943a` 修 ✓、整类于 `60e10144` 收口 ✓（自然对齐 + tripwire 反向钉住 ✓），根部修法（b1 + `frame_off`）亦已落地 ✓ ⇒ **不再被对齐阻塞** ✓。**剩余边界** ✗ = **无** ✅（2026-09-18 夜实测更正 ✓）：探针去掉 `_ = &w;` 的纯 **const 绑定**形状 **PASS（40 ✓）** ⇒ 值照样进帧槽 ✓、挂起后读回正确 lane ✓ ⇒ 已转正为新钉 `tests/shuffle-const-bound.zig` ✓（旧“扫描期无法推断类型”说法作废 ✗ —— `Air.typeOfIndex` 对两 tag 直接回答 `ty_pl.ty` ✓）。历史注 ✓：更早一次放行失败源于**改名前的 `shuffle` tag** ✗（静默错码 ✓）⇒ walker 与下行必须同时落 ✓ |
| A4 | `z_fn` 推断错误集 `!T` | item 21 | 现为**编译错**（spec §1.1 明示 ✓）⇒ **用户 2026-09-17 夜决定：暂不做** ✓（保持现状 ✓） |
| A5 | spawn-only `z_fn` 收尾口径 | §5 待裁定 | **已关闭 ✅（2026-09-17 用户裁定）**：**不需要放行** ✗ —— spec 明写 `@spawn`/`@resume`/`@cancel` 可用位置是**任意** ✓，而 `z_fn` 由 `@yield`/`z_call` 定义 ✓ ⇒ “只含 `@spawn`”的体本就是普通 `fn` ✓；分类门/文案/两处注解已回退 ✓（详见 `docs/zpass-open-issues.md` §0 的 2026-09-17 夜更正 ✓） |
| A6 | **显式 userdata（`@spawn` 可省尾参）** | 台账 B7 / `sessions/2026-09-20-userdata-uninitialized.md` | **已落地 ✅（2026-09-20 ✓，用户批准要做 ✓；`64c3592f` ✓）**：`@spawn(alloc, actor, args, userdata)` ✓，**尾参可省略** ✓（省略 ≡ `.{ }` ✓，与 B7 的默认构造**同一条路** ✓）；机制 ✓ = `BuiltinFn.list` 的 `param_count = null`（变参 ✓，先例 `@TypeOf` ✓）+ AstGen 的 `@spawn` 分支**首行**显式校验 3..4 ✓ + **新 Zir 标记 `z_userdata_ty`**（`un_node` 型 ✓，与 `z_resume_arg_ty` **同族** ✓：AstGen 拿它做第 4 参的**结果位置** ✓ ⇒ 字面量直接成 traits 类型 ✓、省略字段取默认值 ✓、类型不符 ⇒ 实参自身强转错误 ✓ —— 因此**无需**事后 `coerce` ✓）；`Zir.Inst.ZSpawn` 载荷加 `userdata: Ref`（`.none` = 省略 ✓）+ `print_zir.writeZSpawn` 同步 ✓；`args`（实参元组 ✓）与 `userdata`（任务头数据 ✓）语义不同 ⇒ **不可合并** ✓；对标 `z_Task` 的 `ctor_args` ✓ |
| A7 | **保留头字段的写拒绝**（Sema ✓） | `sessions/2026-09-20-head-frame-init-audit.md` §5.1-5.2、§6 | **已落地 ✅（2026-09-20 ✓，用户批准要做 ✓；`00353a74` ✓）**：`entry` / `frame_off` / `alloc_size` / `state` / `canceling` **禁写** ✓（读允许 ✓），**仅 `userdata` 用户可写** ✓；落点 = store 唯一漏斗 `storePtr2` ✓ + 新助手沿 AIR 指针链回溯 ✓（含 `t.state.done = x` 穿透 ✓、含整头 `t.* = v` ✓、穿 bitcast ✓）；保留集**按名**判定 ✓；边界如实声明 ✓：别名逃逸（`&t.canceling` 再写 ✗）与字节级写入（`@memset` ✗）拦不住 ✗；spec §5.2/§6 + guide §5e 已同步 ✓；三钉子 + 一正面用例 ✓ |

### B. 稳健性 / 小裁定（都小 ✓）
| # | 项 | 状态 |
|---|---|---|
| B1 | **终态任务 `@cancel` ⇒ 崩进程** ✗ | **已落地 ✅（2026-09-17 晚，家里机器 ✓）**：`expandCancelOne` 增**终态门** ✓（终态 ⇒ no-op、不置 flag ✓）；钉子 `tests/cancel-after-done` ✓ + `tests/cancel-idempotent` ✓；tests **468/468** ✓ |
| B2 | **函数末关卡 / drain**（comp 退休路上再查一次 ✓） | ✅ **已裁定 = 防御性加固（不可达 ✓，有证明 ✓）**：四步不可达性证明 + 失效条件 + 零成本防御见 `docs/zpass-open-issues.md` 的 “B2 unreachability” 条 ✓（**不需新裁定 ✓**，也**不要删** ✗ —— 失效条件一旦成立它就从“冗余”变“必需” ✗） |
| B3 | 陈旧断言/小裁定：`zfn-erru-cancel`（改指 `.canceled` ✓）、`cancel-basic:22`（死断言 ✓）、`zfn-loop-spawn-pool` 一例 ✓ | ✅ **已核完（2026-09-18 凌晨）**：前两处**早已修好** ✓（两文件现都断言 `.canceled` ✓ 且带“读非活跃联合字段”的理由注释 ✓；全库 `.done` 读取复查 ✓ 均发生在正常完成的任务上 ✓，`cancel-in-loop:5` 还留了警示 ✓）；第三例已随 `zfn-loop-spawn-pool` 重写处理 ✓ ⇒ 本项**无需再动** ✓ |
| B4 | **item 10 状态待复核** ✗：`z_fn` 错误联合返回的 `ret_ptr` 未设 ⇒ **ReleaseFast-only 编译器崩溃** ✗ | **已闭环 ✅**：台账 item 10 早记“item 12 清掉后已无此崩 ✓ + **已加纵深防御**” ✓（本行原写“台账未标已修”✗ ⇒ **勘误见 §7** ✓）；2026-09-17 夜 ReleaseFast 里程碑 tests **472/472** ✓ 佐证 ✓ |
| B5 | **帧/头初值完整性自检**（F2 ✓） | `sessions/2026-09-20-head-frame-init-audit.md` §5.3、§6 | **已落地 ✅（2026-09-20 ✓，用户批准要做 ✓；`00353a74` ✓）**：verifier 只做**指令级**定值/支配性 ✓，**不覆盖内存级“写先于读”** ✗ ⇒ 在 spawn / station 两处展开点各加一次**发射期自检** ✓（`PrologueSlots`/`assertPrologueSeeded` ✓：头 5 字段 + `userdata`（非零尺寸时 ✓）+ 根帧/子帧 `pc` + 每个实参槽 ✓），失败即 `std.debug.panic` ✓（只可能是发射器自身不一致 ✓）；`state` 以 `set_union_tag` 入账 ✓；全量 497 例零响 ✓ |

### C. 性能 / 布局（已排期的阶段 ✓）
| # | 项 | 说明 |
|---|---|---|
| C1 | **按需 spill / 帧最小化** ✓ | ✅ **已落地三档 ✓（2026-09-19 ✓）**；下句“保守策略：所有跨挂起值一律落帧槽”**已作废** ✗（追溯保留 ✓）：**保守策略**：所有跨挂起值一律落帧槽 ✓（`flatCfgSpillAnalyze` ✓） |
| C2 | **按类型对齐分配 Task+帧** | ✅ **已全部落地（2026-09-18 ✓）**：分配基址按 `max(alignOf(Task), alignOf(frame))` ✓（b1 ✓）+ **帧起始偏移**改用 `frame_off`（spawn 算、drive 读回 ✓）+ `alloc_size` ✓ ⇒ **两半都已定 ✓**（详见 §8/§16 ✓）。⚠️ 本行末原写“剩：帧起始偏移仍为 `task_size`” ✗ 已作废 ✓ |
| C3 | **投递机制唯一化** ✓ | ✅ **已并入 C1（用户裁定 ✓，2026-09-18）**：不做独立决策 ✓，用 `gen-shape-matrix.py metrics` 的**实测数据**拍 ✓（直投快路 vs 每站结果占帧槽 ✓）；矩阵已新增 `alloc_align` 列 ✓，measure 口径可直接沿用 ✓。现状：`MarkerTarget`/`flatCfgStoreDeliveryOk`/`flatCfgDirectDeliveryOk`/`dropped_store` ≈ 百行 ✓（快路 = 站结果恰一个消费者且是投递形状 ⇒ 子任务直接写终点 ✓，不占帧槽 ✓） |

---

## 3. 关键结论：**C1 与 A2 是同一件事** ✓

"非标量值跨挂起" ✗ 进不去的根因是：**跨挂起值必须能落进帧槽** ✓ —— 而这正是**按需 spill / 帧最小化**
要建的那套机制 ✓。因此：

* **不必"等功能全做完"再开性能阶段** ✓；相反，**按需 spill 批次本身就会补上最后一个功能缺口** ✓。
* 结论：**性能阶段 ≈ 功能收尾阶段** ✓ —— 这也是值得尽早开工的原因 ✓。

---

## 4. 建议顺序 ✓

1. **A1（条件站族，已裁定 ✓）+ B1/B2（两个 cancel 项 ✓）** —— 都是小项 ✓；做完后 `tests-bug/` 与
   `tests-probe/` 双归零 ✓、最后一处"崩进程"消失 ✓。
2. **C1 + A2 合并批次**（按需 spill + 非标量跨挂起 ✓）—— **最大收益块** ✓，也是早就排期的那一班 ✓。
3. **A3/A4 按需** ✓（`@shuffle`/`@splat` ✓、`!T` ✓）—— 语言特性向 ✓，可在 spill 批次之后再评估 ✓。
4. **B4（ReleaseFast 复核 ✓）+ §5 各裁定** 随里程碑一起过 ✓。

---

## 5. 复核命令（照抄 ✓）

```bash
./work/run-tests.sh            # 全量（仅落地时；研发期用关键词）
./work/run-gen.sh              # 形状矩阵（156）
./work/run-reject.sh           # 安全网：37 例 + guard 覆盖 + audit + Data/FieldEnum 锁步
./work/run-probe.sh            # 探针
./work/run-bug.sh              # triage 池（当前空）
```
记录口径 ✓：**日常只跑 Debug** ✓；**ReleaseFast 只在里程碑** ✓（`docs/conventions.md` §2 ✓）——
B4 正是这条口径的风险面 ✓。

---

## 7. 勘误（2026-09-17 夜，家里机器 ✓）

本文初版（当晚另一台机器 ✓）有三行状态是从**旧台账片段**读出来的 ✗，与台账当前正文不符 ✗；按本文自己的“条目状态以台账为准 ✓”予以更正 ✓（已就地改行 ✓，此处留因 ✓）：

* **A1**：本行原写“方案 A 已裁定（2026-09-13 用户）✓” ✗ —— 台账 item 22 末尾的裁定是
  **“方案 C：先记账，继续清其他案例”** ✓，且明写“**重启此档时先定 A/B**” ✓ ⇒ **A1 是待拍板项** ✗，不是待实现项 ✓。
  两个备选：**A（通用）**= “臂形状认 straight 槽”（同时解锁 loop/switch + 可变局部 ✓，杠杆最大 ✗风险也大）、
  **B（窄）**= 条件结果走 result chain（复用已有 join/sink ✓，只解 `r = z_call; return r;` 类窄形状 ✓）。
* **A2**：本行原写“NYI ✗” ✗ —— 台账 item 24 已记 **①② 已实施**（`362b86de` + `8afda9b5` ✓：白名单加
  `.optional/.union/.struct/.array/.vector` ✓，三例 + `struct-value-cross` + `vector-value-cross` 已转正 ✓）；
  **本轮又把 `error_union` 补上** ✓（4 条钉子 ✓ = 成功半边/错误半边/聚合载荷/comp 站点路各一 ✓）。
  仅剩 ③ 嵌套区域聚合值 ✓（台账明写“单独评估” ✓）。
* **B4**：本行原写“台账未标已修” ✗ —— 台账 item 10 已记“item 12 清掉后全量 ReleaseFast 已无此崩 ✓，
  并加纵深防御（`directReturn = isNextRet(...) and self.ret_ptr != .none`）” ✓。

**勘误后的真实待办**（按可行性排 ✓）：

1. **A1 已消解 ✅**（2026-09-17 夜二次更正 ✗⇒✓）：A1 **不需要** A/B 拍板 ✗ —— 三例已绿 ✓、旧机器已随 L2d
   整体删除 ✓（`straight_allocs`/`arm_sites` **0 命中** ✓）、新增 7 形状回归钉 `tests/zcall-arm-family.zig` ✓ ⇒
   上面第 2 项（“A1 待拍板”）**作废** ✗；详情见 `docs/zpass-open-issues.md` item 22 的“复核与结项” ✓。
2. **B2 函数末 drain** ✓（用户点名 ✓，设计已定 ✓）—— 见 §8.2 接力卡 ✓；**不需要新裁定** ✓。
3. ③ 嵌套区域聚合值 ✓（item 24 尾巴）、A3 `@shuffle`/`@splat` ✓（item 23 ✓，须 walker + 下行同时落 ✓）、
   A4 `!T` ✓（**用户已决定暂不做** ✓）、§5 三个待裁定 ✓。
4. **死码清理** ✅ **已完成（2026-09-18 凌晨 ✓，`0112bb8f` ✓）**：删掉 **15 个**退役残留 ✓（原列 14 个 + **`loadTailRefOk`** ✓ —— 它**只被自己递归调用** ✗ ⇒ 名字计数不动点看不见它 ✓，而 `FindWalker`/`isAnyDbgDecoration`/`isDbgDecoration` 又**只被它用** ✓ ⇒ 一并删 ✓）；净 −279 行 ✓，扫描器现报 `dead (0)` ✓，编译器判决通过 ✓（构建 ✓ + tests 475/475 ✓ + reject 42/42 ✓ + 三道门 ✓）。
   它不属于“优化内部实现”之外的范围 ✗ ⇒ 属清洁但值得（会误导读者 ✗）。
5. **B3 陈旧断言清理** ✓（`zfn-erru-cancel` 改指 `.canceled` ✓、`cancel-basic:22` 死断言 ✓、`zfn-loop-spawn-pool` 一例 ✓）—— 小项 ✓。

**当时水线（2026-09-17 夜 ✓）**：tests **473/473** ✓（Debug；error_union 那批另跑了 **ReleaseFast 472/472** ✓）、
矩阵 156/156 ✓、reject 37/37 + `gaps=0` ✓ + `audit 0 findings (56 impure scopes)` ✓ + lockstep ✓、
`tests-bug/` 与 `tests-probe/` **双空** ✓。


---

## 6. 诚实边界（勿丢 ✓）

* 上述"剩余清单"以**台账为准** ✓；本文只是**索引与结论** ✓，条目状态以 `docs/zpass-open-issues.md` 为准 ✓。
* 曾有两处被写错的"缺口"，已改正 ✓：① `yield` 之后的尾巴**不是缺口** ✓（leaf 协作式、comp 强制回卷 ⇒ **规格如此** ✓）；
  ② loop/if/switch 内站点**早已被守卫** ✓（关卡在 `emitStation` 无条件 ✓，且已由 6 个 pin 实测覆盖 ✓）。
* 版本串/指纹 `e045aaa5…` 只代表**该次构建** ✓；改动编译器源码后必须 `--full` 重建并重测 ✓。

---

## 8. 更新（2026-09-18）

* **C2（按类型对齐分配 Task+帧）分两半，两半都已定 ✓**：
  * **分配基址对齐** ✓ 已落地（`3e54b859` ✓，`spawn_alloc` 带对齐实参 ✓）；
  * **帧起始偏移** ✓ **已落地**（`90c80a5b` ✓）—— 形态 = 给 `@Task()` 加保留字段 `frame_off` ✓
    （`@spawn` 写入 ✓、drive 只读 ✓、`total = frame_off + frame_size` ✓）；实测 `frame_off = 32`
    （`head = 24` ✓、向量帧对齐 16 ✓）且**帧内槽位真实地址已自然对齐** ✓；详见
    `docs/sessions/2026-09-18-frame-offset-landing.md` ✓。
* **“退掉 `unalignedPtrType` / 槽对齐 tripwire”归入 C1** ✓：侦察发现该 helper 有 **20 个调用点** ✓ 且混着
  “任务头/联合体字段（本来就真的不对齐 ✗ ⇒ 必须保留 ✗）”与“帧内槽位（现已自然对齐 ✓ ⇒ 可升级 ✓）”
  两种语义 ⇒ 正确形态是**逐调用点按真实对齐声明** ✓，**不是**删函数 ✗；且它已**不再是 UB 修复** ✓
  （隐患已被 `frame_off` 消除 ✓，剩下的只是保守 ✓ sound ✓）⇒ 与按需 spill / 帧最小化同批 ✓。
  * **已落地 ✓（2026-09-18 下午 ✓，`60e10144` ✓）**：`byteAlignedPtrType` 已删 ✓ —— 全部 21 处改为自然对齐
    （`naturalPtrType` ✓），且**没有手工分类** ✓：先把 `flatCfgVerifyBody` 的槽对齐 tripwire 从“必须字节对齐”
    翻成“必须自然对齐” ✓ ⇒ 它当场点名 **594 处**未升级站点（全部优雅拒绝 ✓ 无错码 ✓）⇒ 修完归零 ✓。
    tripwire 现在**反向钉住**不变量 ✓（帧派生指针若少声称 ⇒ 当场 decline ✓）。水线：tests **483/483** Debug ✓
    + **483/483** ReleaseFast ✓、矩阵 **156/156** ✓（帧字节零变化 ✓ 8932/57.3/112 ✓）、reject **41/41** ✓。
    详见 `docs/sessions/2026-09-18-slot-alignment-sweep.md` ✓。
* **待确认的 spec 措辞** ✗：`docs/zpass-final.md:106` 的“总 size = `@sizeOf(@Task()) + frame_size`”
  **已收尾 ✓（2026-09-18 ✓）**：规范现已写成 `frame_off(f) + frame_size(f)` ✓（`frame_off(f) = alignUp(@sizeOf(@Task()), frame_align(f))` ✓）
  且新增“**帧对齐不变式**”两条 ✓；历史会话快照里的旧措辞不回改 ✓。

---

## 9. 更新（2026-09-18 第二轮）

* **新增 A 项：`z_call` 的限定名 / 方法调用语法是功能缺失 ✗**（用户 2026-09-18 判定 ✓：这是**常见 Zig 写法** ✓，必须支持 ✓）：
  * **现状** ✗：`z_call ns.helper(v)` / `obj.method(v)`（callee 是 `.field_access` ✓）被拒 ✓，
    形状钉在 `tests-reject/rej-zcall-method-syntax.zig` ✓。
  * **根因** ✓：这道门是**纯语法**的（`AstGen.zig` 的 z_call 检查点 ✓）—— AstGen **无法区分**
    “命名空间限定”与“方法调用” ✓ ⇒ 两个形状一起被挡 ✗。
  * **今日绕法** ✓：先绑定再调（`const f = ns.helper; z_call f(v);` ✓）即为绿 ✓；方法调用的**实参**
    是 z_call 本来就行 ✓（`tests/method-callarg-zcall.zig` ✓）。
  * **修法方向（本条原判不完整 ✗，实际落地见下）** ✓：只放行**形状层**不够 ✗ —— `callExpr` 的 `.field`
    分支固定发射 `.field_call` 标签 ✓，而 `Call` 与 `FieldCall` 是**两种载荷** ✓（后者才装得下 receiver ✓，
    且 receiver 的 lvalue→指针提升只在它上面 ✓）。
  * **落地（2026-09-18 ✓）**：① `Call.Flags` 增 `is_z_call` 位 ✓（`args_len` 由 `u27` 收窄为 `u26` ✓，
    布局仍 32 位 ✓ —— 三个使用者共享同一 flags ✓）；② AstGen 不再拒 `.field_access` ✓，改发**带位**
    的 `.field_call` ✓（标签不变 ⇒ 不新增 ZIR 标签 ✓、不动两表锁步 ✓）；③ Sema 把 `zirZCall` 的
    尾巴抽成共享 `zCallExpand` ✓，新增 `zirZFieldCall`（`fieldCallBind` 区分限定名/方法 ✓，
    receiver 作 `bound_arg` ✓ 并计入 marker 的 `args_len` ✓）。
  * **证据** ✓：`tests/zcall-method-syntax.zig` ✓（限定名 `ns.helper` ✓、真方法 `c.bump`（`*Counter` receiver ✓）、
    值 receiver `c.scaled`（`Counter` 副本 ✓）、先绑定旧绕法 ✓ ⇒ 41+1+3+10=55 ✓）；`rej-zcall-method-syntax.zig` 已删 ✓ ⇒ reject 42→**41** ✓，
    guard coverage 30/25→**29/24**（该 guard 本身退役 ✓，gaps=0 ✓）；tests **481/481** ✓、矩阵 **156/156** ✓。
  * **依赖与优先级** ✓：已结项 ✓；与 C1 无依赖 ✓。

> 注：上节原编号与家机侧“## 7. 勘误”撞号 ✗，此处已改为 §8 ✓（只改编号，不动其内容 ✓）。

---

## 10. 更新（2026-09-18 第三轮）

* **B2（函数末 drain）重定位为“防御性加固（不可达，有证明 ✓）”** ✗⇒✓（用户推导 + 探针实测 ✓，全文见
  `docs/zpass-open-issues.md` 的 “B2 unreachability” 条 ✓）：flag 只能由驱动一个 `.yielded` 任务置上 ✓；
  comp 的唯一挂起点是 `z_call` ✓ ⇒ 挂起中的 comp **必然**停在某个站点 ✓ ⇒ 该站点 done-road 上的关卡
  **无条件**发射且**切断而非继续** ✓ ⇒ 任何带 flag 的恢复流都先撞关卡 ✓ ⇒ **到不了函数末** ✓；
  leaf（含“根就是 leaf” ✓）不归本议题 ✓（协作式 ✓）。
  * **因此** ✓：B2 不再列为“必做”✓，但**不要删除** ✗ —— 它的**失效条件**是“出现某站点完成路绕过
    关卡、或新增非站点挂起点” ✗ ⇒ 一旦成立 ✓，函数末 drain 立刻从“冗余”变“必需” ✗。
  * **已有零成本防御** ✓：排水接线契约（记录了却无人拼接 ⇒ `std.debug.panic` ✓）捕获“关卡被漏掉”这一类 ✗；
    无存活 defer 的站点不发标记 ✓（零成本 ✓，且本就无 defer 可排 ✓）。
  * **代码侧** ✓：不新增推测型断言 ✗（未证实的 assert 会把合法形状变成编译器崩溃 ✗）；
    改为在 `emitCancelGuard` 与站点调用点写**不变量注释**（含前提与失效条件 ✓，零成本 ✓）。

---

## 11. 更新（2026-09-18 第四轮）

* **新增 pin：`tests/cancel-try-call.zig`** ✓ —— 取消 × 错误联合结果（单站点 ✓）：leaf 感知取消后返回 error ✓ ⇒
  caller 的 `try`/`catch` 探测**不执行** ✓、error **被放弃** ✓、tail 不执行 ✓、终态 `.canceled` ✓。口径见 spec §5.5.6 ✓。
* **新增 pin（4 个，2026-09-18 ✓）**：`tests/cancel-try-chain.zig` ✓（链上两级探测都被切断 ✓；补全了
  `cancel-no-tail-effects` 未带探测的那半 ✓）、`tests/zcall-catch-comp-callee.zig` ✓、`tests/zcall-try-comp-callee.zig` ✓、
  `tests/zcall-catch-omit-capture.zig` ✓。
* **❗误记更正（当日 ✓）**：“错误联合探测 × comp 被调者 = NYI / A 组缺口”**作废** ✗ —— 真因是我自己在 catch 臂写了
  `_ = err;` ✗ ⇒ Sema 报 `error set is discarded` ✓ ⇒ catch 容器 AIR 不完整 ⇒ 站点展不开 ⇒ **下游**才冒
  `z_call marker reached codegen (z_lower NYI)` ✗；四个探针（`tests-probe/` 已清空 ✓）全 PASS ✓ ⇒ **本就支持** ✓。
  **新纪律**：见到 `z_call marker reached codegen` 先清同函数的 Sema 错误，再看它 ✗（它是下游症状 ✓）。
* **【裁定】丢弃错误 = 上游规则 ✓（非 zpass 约束 ✓，非可用性缺口 ✓）**：`_ = err;` ⇒ `error set is discarded` ✓；
  `catch |_|` ⇒ `discard of error capture; omit it instead` ✓ ⇒ 正规写法 = **省略捕获** ✓（`catch { ... }` ✓）。

---

## 12. 更新（2026-09-18 第五轮）

* **新增 pin：`tests/zcall-method-syntax.zig` 补值 receiver** ✓（`z_call c.scaled(2)`，`self: Counter` 按值 ✓）= 限定名 + 指针
  receiver + 值 receiver + 先绑定旧绕法 ✓，手算 55 ✓；`zcall` 家族 45/45 ✓（`8bf85771` ✓）。
* **receiver 对 `z_lower` 透明 ✓（已钉）**：Sema 之上就拆完糖 ✓ —— marker 的 `args_len` **只作计数** ✓、**实参本体在内层 `.call`** ✓
  （walker 注释“args_len counts only; user args belong to inner, no double ownership” ✓），发射器 `.@"z_call"` 仅 `emitStation` ✓ ⇒
  站点按**位置**处理实参 ✓，对 receiver/隐藏参一无所知 ✓。
* **【勘误 + 裁定】z_fn ABI 里的 user params（2026-09-18 ✓）**：
  * **勘误 ✗**：上一轮我判断“每次调用照传 N 个 user args ⇒ 占寄存器 ⇒ 纯浪费” ✗ —— **错** ✓。`llvm.zig` **早已窄化** ✓：
    `iterateParamTypes`（`:12942-12950` ✓，“the actor ABI drops leading user params … only the trailing (task,frame,result)” ✓）、
    `:4724-4726` ✓、user arg 发 `undef`（`:9801-9818` ✓）、调试信息只发射三元组（`:2625-2632` ✓）⇒ **真实 ABI 只有 3 个参数** ✓
    ⇒ **性能收益 = 0** ✗（已到手 ✓）。
  * **裁定 ✓（用户批准）**：**不动 FuncType 的 `param_types`** ✗ —— 它与**泛型实例身份**共用字段 ✗（`Sema.zig:8514`
    `getFuncInstance{ .param_types = runtime_param_tys }` ✓ ⇒ 抹掉会**实例撞键/错去重** ✗），且 arity（`:7856/7875` ✓）与
    `.arg` 定型（`:8282` ✓）都按它算 ✗。⇒ 改走**方案 2：ABI 视图收敛** ✓（`Type` 层新增三元组视图 ✓，收敛 `llvm.zig` 的
    4 处窄化补丁 ✓）⇒ **排期 = C1 之后的低风险清理项** ✓（详见台账同日条 ✓）。
* **C1 开工（2026-09-18 ✓）**：按需 spill / 帧最小化 ✓（含 `byteAlignedPtrType` 逐站自然对齐升级 ✓、C3 投递唯一化 ✓、C2 剩余半 ✓）。
  * **更新（2026-09-18 第五轮 ✓）**：**“同段局部留栈”翻转已落地 ✓**（`4f031d52` ✓；字节扫描保险 `34282c98` ✓）——
    实测留栈局部 **18/368（4.9% ✓）**、分布 12 个用例 ✓；矩阵帧字节**零变化** ✓（语料里没有可留栈局部 ✓）；
    水线 tests **483/483 ✓** / 矩阵 **156/156 ✓** / reject **41/41 ✓**；新钉子 `tests/holder-alias-cross.zig` ✓。
    照妖镜探针**未响** ✓（被“整函数保守”先拦下 ✓）⇒ 护栏的“必要性”**尚未证明 ✗**（详见台账同日条 ✓）。
  * **更新（2026-09-18 第六轮 ✓）**：**槽对齐声明收敛已落地 ✓**（`60e10144` ✓）—— `byteAlignedPtrType` 删 ✓、
    21 处全改自然对齐 ✓、tripwire 反转为“必须自然对齐” ✓（点名 594 处 ⇒ 修完归零 ✓）；tests **483/483** Debug
    + **483/483** ReleaseFast ✓、矩阵 **156/156** ✓（帧字节不变 ✓）、reject **41/41** ✓；**C2 已全部落地 ✓**
    （b1 ✓ + `frame_off` ✓）⇒ C1 批次只剩 **C3 投递唯一化** ✓ 与 **保险 B 取舍 / 隔离探针** ✓。
  * **更新（2026-09-18 第七轮 ✓）**：判据现报 `reason=…` ✓ ⇒ 全量 483 例：`backstop` **194** ✗（误判为主 ✓）、
    `later_segment` 71 ✓、`use_shape` 58 ✓、`no_segment` 25（待查 ✗）、`station_arg` 2 ✓、`visitor` **0** ✓
    ⇒ **收益卡在保险 B 的误判** ✗（下次拍板三选一：保留宽版 / 收窄到更晚段 / 把覆盖做成可证 ✓）。

---

## 13. 更新（2026-09-18 第六轮，家里机器 ✓）

* **C1 量尺先行** ✓：新增**帧字节分解**诊断 ✓ + 工具 `work/tools/frame-bytes-census.py` ✓
  ⇒ 全量 483 例 / 859 帧：每帧均值 **17.3 字节** ✓（padding 0.9 ✓）；
  分组占比 **vars 30.1% ✓ / pc 24.3% ✓ / child 20.6% ✓ / params 18.1% ✓ / spill 6.8% ✓ / carriers 0 ✓**
  ⇒ **剩余的局部性杠杆只剩保险 B 的误判** ✓（194 个 ✓、约 11% ✓）；`spill` 已近地板 ✓；
  `pc`（固定 4 字节 ✓，但缩宽也省不下 ✓）与 `child`（仅一个共享槽 ✓ = 各被调者帧的 max ✓）**结构性不可动** ✓。
* **“参数按需”关闭并重述** ✗（构造性反证 ✓）：参槽是**唯一传递通道** ✓ —— 调用者按 `1+arg_pos` 写入
  **调用者帧内的子帧区** ✓、callee 从同址读 ✓、ABI 刻意丢 user args ✓ ⇒ 删槽 = 静默错值 ✗；
  不改 ABI 则无替代通道 ✗ ⇒ 收益 = 0 ✗。详见 `docs/sessions/2026-09-18-frame-bytes-and-no-segment.md` ✓。
* **`no_segment` 结项** ✅：25 例全为 `side=user tag=store member=0` ✓ ⇒ pass 自造替身 store ✓
  （不属任何受查体 ✓）⇒ **非走查覆盖缺口** ✓，保守提升正确 ✓。
* **水线**：tests **483/483** Debug ✓ + **483/483** ReleaseFast ✓、reject **42/42** ✓ + 三关 ✓、矩阵 **156/156** ✓。

---

## 14. 更新（2026-09-18 第七轮，家里机器 ✓）：成本账与 ROI

> 全文见 `docs/sessions/2026-09-18-task-frame-layout-and-roi.md` ✓。

* **Task 头 = 24 字节（常见情形）+ `state` 载荷** ✓：`meta`(用户类型 ✓) / `canceling`(1 ✓) /
  `state`(1 + 载荷 ✓) / `entry`(8 ✓) / `frame_off`(8 ✓)；实测 `head=24 task_align=8` ✓，**含 6 字节填充** ✗。
  **ROI ≈ 0** ✗：重排/打包省不到（结构对齐 8 ⇒ 仍取整回 24 ✓）；去 `frame_off`（−8 ✓）
  需要“帧对齐有上界” ✗ —— 任意 `align(N)` 合法 ✓ ⇒ 不健全 ✗。
* **Frame 均值 17.3 字节** ✓（859 帧 ✓）：`locals` 30.1% ✓ / `pc` 24.3% ✓ / `child` 20.6% ✓ /
  `params` 18.1% ✓ / `spill` 6.8% ✓ / `carriers` 0 ✓ / padding 0.9 ✓。
  **剩余可动 ≈ 1.9 字节/任务** ✗（只在保险 B 误判那一项 ✓）⇒ **建议帧最小化收尾** ✓
  （机制已就位 ✓：同段留栈 ✓ + 保险 A/B ✓ + 自然对齐 ✓ + tripwire ✓）。
* **`params` 结构性不可省** ✓（用户 2026-09-18 确认 ✓）：caller 不可能知道 callee 内部是否跨挂起地使用参数 ✓
  ⇒ 必须把**全部**参数交出去 ✓，否则函数语义不完整 ✗ ⇒ 不给槽就**没有传递通道** ✗（死结 ✓）。
* **顺带发现（已记账 ✗、未实施 ✓）**：`FrameLayout.appendCarriers` + `carrierBase`/`carrierFrame`/`carrierTask`/
  `carrierResult` **全无调用点** ✓ ⇒ `carriers` 组**从不被追加** ✓（这正是普查恒为 0 的原因 ✓）。
  连带可清：`has_carriers` ✓、`spillBase()` 的 carriers 回退支 ✓、rank 5→4 ✓、`:1151` 的陈旧布局注释 ✗。
  排期 = 下次触碰 `z_lower.zig` 时合并 ✓（本轮受上下文预算法约束未动 ✗）。
* **A3 行两次就地更正** ✓：原写“NYI” ✗（陈旧 ✓）⇒ 改为“已支持 + 剩余边界” ✗ ⇒ **再更正为“已支持，无剩余边界”** ✓
  （探针实测 PASS ✓，已转正 `tests/shuffle-const-bound.zig` ✓）。
* ⚠️ **纪律自警（2026-09-18 夜，家里机器 ✗）**：新增 1 个用例 ⇒ **却跑了全量** ✗ ——
  违反 `docs/conventions.md:82`（“纯注释/单用例改动用 keyword 过滤子集即可 ✓，全量只留给机制改动收口 ✓”）；
  报数口径 = **上一轮全量 + 本轮 keyword 子集** ✓。已就地补严 ✓；本轮水线：Debug **484/484** ✓（含新钉 ✓，
  该全量本不该跑 ✗）、ReleaseFast 上次全量 **483/483** ✓ + 新钉子集 **3/3** ✓。

---

## 15. 更新（2026-09-18 第九轮，家里机器 ✓）：代码卫生 + 状态存档

* **`carriers` 死码整组清除** ✅（`74f73625` ✓，净 **−58 行** ✓）：`appendCarriers` + 四个 `carrier*` 访问器
  + `carrier_start`/`has_carriers` + 无调用点的 `spillBase` + rank 5→4 ✓；三处陈旊注释修正 ✓
  （`:122`/`:486`/`:1151` ✓）、`ztask.zig` 分配公式更正 ✓、帧字节日志列 6→5 ✓（工具同步 ✓）、
  `dead-decl-scan.py` 补登第二盲区（**不进容器** ✓）。**零行为变化** ✓，已由 484/484 + reject + 矩阵复验 ✓。
* **帧布局顺序的“为何如此”已入注释** ✓：`pc` 字段 0 ✓ / `params` 字段 `1..n` ✓ 被**站点位置算术**钉住 ✗；
  其余组靠**记录索引**访问 ⇒ 顺序自由 ✓，仅跟随生产者完成顺序 ✓；pass 自己的 parking 槽放最后 ✓
  （程序可命名的东西留在低位稳定区 ✓）。⇒ **不挪字段** ✗（无收益 ✓，且会与构建器的追加顺序打架 ✗）。
* **压缩前状态与待办存档** ✓：`docs/sessions/2026-09-18-handoff-night.md` ✓（含待拍板三项：保险 B 三选一 /
  C3 置后 / 是否继续帧最小化 ✓；及可自主推进的 ABI 视图收敛等四项 ✓）。
* 水线：tests **484/484** Debug ✓、reject **42/42** ✓ + 三关 ✓、矩阵 **156/156** ✓。

---

## 16. 更新（2026-09-18 第十轮，家里机器 ✓）：帧最小化结项与最终版式

---

## 17. 更新（2026-09-19 凌晨，家里机器 ✓）：离出厂还差多少（对账 spec §5.1.7 ✓）

判据（spec §5.1 第 7 条 ✓）：**零拒绝（窄清单除外 ✓）＋ Debug/ReleaseFast 行为一致 ⇒ 出厂** ✓。

### 17.1 已达标 ✓（本节全为实测 ✓）

* `tests/` **501/501** ✓ Debug + **501/501** ✓ ReleaseFast（同一二进制 ✓，2026-09-20 夜在 HEAD 复跑 ✓，日志 `run-tests-0920-212116` ✓ / `run-tests-0920-212614` ✓；含三个新钉子 `loop-carried-local` ✓ / `loop-carried-value-read` ✓ / `marker-slot-loop-carried` ✓）；
* **2026-09-20 夜 ✓**：跨挂起存活判据改**环回携带** ✓（`loop_carried` ✓：同环体 + 站在读之后 ⇒ 落帧/槽 ✓；同体更早写 = 屏障 ✓，子体内的写不算 ✗）；**raw-word 兜底退役** ✓（净 −38 行 ✓、`actor_insts` **−4** ✓）；四处同类站点同步 ✓ 且火线**常驻** ✓（`flat cfg carried: kind=…` ✓）—— 实测 ✓：溢出改写 **356 次 / 19 例** ✓、容器槽 **6 例** ✓（真用例 ✓）、标记槽由新钉子 `marker-slot-loop-carried` **命中** ✓ 且**禁用后变红** ✓（陈旧载荷读 ⇒ 想要 3 得 6 ✓）= **见证** ✓；`work/tools/census-demote-behind.py` **退役** ✓（兜底桶已归零 ✓）。
* **单测 ✓**：`./work/run-unit.sh` ⇒ **58/58** ✓（其中 `z_lower` 的 9 个 ✓；改 `work/zig-src/**` 时必跑 ✓，见 `conventions.md` §1.7 ✓）；
* 形状矩阵 **156/156** ✓（156 形状全可下降 ✓）；`flat cfg decline` **0** ✓；verifier 回滚 **0** ✓；
* reject **42/42** ✓ + **七关** ✓（含派发形状门 ✓ / annotation ✓ / guard `gaps=0` ✓ / borrow audit 0 ✓ / ZIR lockstep ✓ / glossary `stale=0` ✓ / delivery ladder ✓）；
* `tests-bug/` **空** ✓（仅 README ✓）、`tests-probe/` 空 ✓；
* 功能缺口 **A 组全闭** ✓（A1 条件站族 ✓、A2 非标量跨挂起 ✓、A3 无剩余边界 ✓、A4 = spec 明示编译错 ✓ 用户已定不做 ✓、A5 已关闭 ✓）；
* 稳健性 B1 ✓ / B3 ✓ / B4 ✓；布局 C2 ✓（b1 + `frame_off` + `alloc_size` ✓）；
* ⚠️ **“切片 ② 需 A/B/C 拍板”作废** ✗：`tests/taggedunion-local-cross.zig` 在最近一次全量 **PASS** ✓、
  `tests-bug/` 空 ✓ ⇒ **无需拍板** ✓（此前记的“搁置 ✗”已失效 ✓）。

### 17.2 未达标（剩 2 类 ✓，按阻塞度排 ✓）

1. **文档 / 出厂口径 ✗**（都不难，但必须有人做 ✓）：
   * ✅ **用户向 z 使用/限制指南：已写 ✓**（`docs/z-guide.md` ✓，8 节 ✓）：两关键字＋六原语 ✓ + `ztask_traits` ✓
     + **窄拒绝清单全集** = spec §5.2 三条（defer/errdefer 内挂起 ✓、comptime 内标记 ✓、递归 ✓）
     + `tests-reject/` 42 例归类出的**契约性拒绝** ✓ + 仅 LLVM 后端 ✓ + 不承诺项（`frame_off`/`alloc_size` 等保留字段 ✓）；
     已进 `docs/README.md` 索引 ✓、顶层 `README.md` 目录结构也已补链 ✓（2026-09-19 ✓）。
   * ✅ **陈旧行更正** ✓：本档 §2 的 C2 行 ✓ + §2 的 B2 行 ✓ 已就地更正 ✓；`docs/zpass-marker-lifecycle.md`
     §4（plant 装配）已标“已退役” ✓；顶层 `README.md` 的篇数与目录树也已刷新 ✓（2026-09-19 ✓）。
   * **出厂动作口径需你定 ✗**（方案选择 ✓）：① 打 tag＋文档就位 ✓；② 是否发布构建产物 ✓；③ 版本串说明 ✓。
     **用户 2026-09-19：暂不急 ✓**（先把台账上的收尾做完 ✓）。
2. ✅ **已完成（2026-09-20 盘点核实 ✓）** ⇒ 下方“现状 = 只有**两档** ✗”与“**本轮未动实现** ✗”两句**均已过时** ✗（追溯保留 ✓）。
   * 原计划（追溯 ✓）：**性能项（用户 2026-09-19 批准路径 ✓）：投递三档阶梯** ✓ ——
   **直投（0 槽 ✓）→ 栈槽（同段使用 ✓）→ 帧槽（跨挂起 ✓）**。
   现状 = 只有**两档** ✗（直投 ✓ / **一律**堆帧槽 ✗；兼 `value_blocks` 也无条件进帧 ✗），缺的正是**栈槽**那档 ✓。
   **✅ 已度量（2026-09-19 通宵 ✓，全量 485 例 / 262 个站结果 ✓）**：direct **37（14.1%）** ✓、
   **slot_same_run 153（58.4%，725 B）** ✓、slot_crossing 72（27.5%，383 B）✓ ⇒ 第二档适用面**过半** ✓、
   可动 **≈0.84 B/帧（帧均 17.3 B 的约 5%）** ✓；真收益更可能在“alloca 可被 LLVM 提升进寄存器” ✓（未测 ✗）。
   **✗ 实测更正（2026-09-19 ✓）**：**不会**被提升 ✓ —— 每个 z_fn 必有标记 ⇒ 必有恢复点 ⇒ `indirectbr` ⇒ LLVM 不可内联 ✓
   ⇒ 写入槽的 store 永远看不见 ✓（优化后 IR 实测 ✓）；⇒ 三档阶梯的收益**只有帧字节** ✓，直投档仍是零内存那档 ✓
   （`sessions/2026-09-19-hardening-round.md` §1-③ ✓）。
   详见 `docs/sessions/2026-09-19-overnight-delivery-census.md` ✓（含：`seg_of` 语义坑 ✗、健全性三条论证 ✓、落地草图 4 触点 ✓）。
   **不阻塞出厂** ✓；**本轮未动实现** ✗（按上下文预算法 ✓ —— 它要改投递核心 ✓，留新会话专门做 ✓）。
   **✅ 已落地（2026-09-19 ✓，用户裁定后当日实施 ✓）**：第二档已实现并进主干 ✓ ——
   * **机制** ✓：`flatCfgMarkerReadsStayInRun` ✓（旧名 `flatCfgStationReadsStayInRun`，2026-09-19 因 yield 复用而改名 ✓）判“读是否全在同一次运行内” ✓ ⇒ 是者用**入口区 `alloc`** 作投递槽 ✓
     （`station_stack` ✓；入口区支配每个 continuation ✓，重驱 = 全新调用 ⇒ 指针总是当次的 ✓）；否则仍走**帧 `locals`** ✓。
   * **度量 ✓**（矩阵 156 例 ✓）：`frame_bytes` 合计 **8932 → 8876** ✓、均 **57.3 → 56.9** ✓；
     `actor_insts` 均 **93.1 不变** ✓、`actor_blocks` **20.8 不变** ✓（`field_ptr` → `alloc` ⇒ 指令数不增 ✓）。
   * **证据 ✓**：Debug **488/488** ✓ + **ReleaseFast 488/488** ✓（栈槽生命周期类必跑 ✓）+ 钉子
     `tests/zcall-result-three-tier.zig` ✓（同段两读 = 栈档 ✓ / 跨第二个站点 = 帧档 ✓ / 子 actor 挂起三次后返回 ✓）；
     诊断行升级为按档报数 ✓：`flat cfg station delivery: direct=… stack=… frame=… stack_bytes=… frame_bytes=…` ✓。
   * **残留 ✗**（诚实标注 ✓）：三档**无测试级 tripwire** ✗（删掉栈档测试不会红 ✗，与直投快路同类风险 ✓）；
     **已补（2026-09-19 ✓）**：新门 `work/tools/check-delivery-ladder.py` ✓ 挂进 `run-reject.sh` ⇒ **六关** ✓，
     两条钉子保证站三档（`zcall-result-three-tier` ✓）与容器两档（`value-block-slot-ladder` ✓）真的被走到 ✓，且**实测会响** ✓。
   * **值容器槽也走同一阶梯（2026-09-19 ✓）**：`flatCfgBlockStaysOnStack` ✓ 判据 = 写者与读者同段 ✓（写者 = 投递的 `br` + 把结果投进该容器的 station ✓，
     两者都**不被 use walk 上报** ✓ ⇒ 必须显式找 ✓，否则**不健全** ✗ —— 自审时正是这样抓到一次 ✗）；实测 `frame_bytes`
     **8876 → 8604** ✓（均 56.9 → **55.2** ✓）而 `actor_insts` **93.1 → 92.6** ✓（更少指令 ✓）、最大帧 **112** 不变 ✓ ⇒ **−272 B / 156 例** ✓。
     观察点 = `work/log/run-gen-*/metrics.tsv` 的 `frame_bytes` ✓。详见
     `docs/sessions/2026-09-19-delivery-ladder-landing.md` ✓（含两个踩坑 ✓）。**出厂阻塞解除 ✓**。
   * **yield 恢复值槽也走同一阶梯（2026-09-19 ✓，终态 = direct / frame 两档 ✓）**：`flatCfgMarkerReadsStayInRun` ✓
     判据 = 该 yield 的读全在同一次运行内 ✓ ⇒ 是者 **direct 档**（`yield_direct` ✓：**不占槽、不复制** ✗，
     直接读 `task.state.resuming` 载荷 ✓ —— 驱动在 dispatch 前把 `@resume`/`@cancel` 的 arg 写进去 ✓），
     否则 **`yield_slot`（帧 ✓）**：`emitYieldRejoin` ✓ 在续点 `load` ⇒ `store` 进槽 ✓。
     **前提** ✓（随本轮 spec 定稿 ✓）：`.resuming` 及其 payload **存留整个 drive** ✓（§5.3-3/§6.5 ✓）⇒ 同运行直读才成立 ✓。
     **✗ 响亮更正（两处）**：① 本档曾写“`yield_slot`（驱动投递）⇒ **必跨挂起** ⇒ 设计即应进帧” ✗ —— **是错的** ✓（详见
     `docs/sessions/2026-09-19-delivery-ladder-landing.md` §5 ✓ 与 `sessions/2026-09-19-yield-slot-ladder-plan.md` ✓）；
     ② 中间版的**栈档已被 direct 档取代** ✗（判据相同 ⇒ 不是叠加 ✓；`yield_stack` 已退役 ✓，`alloc` 与 head 都不再需要 ✓）。
     实测 ✓：`tests/yield-slot-ladder.zig` ⇒ yield **direct=5 frame=2** ✓、station **stack=1 frame=1** ✓、`declines=0` ✓；
     诊断行 `flat cfg yield slot: direct=… frame=… direct_bytes=… frame_bytes=…` ✓；第六关三 pin ✓（`YIELD_TIERS = (direct, frame)` ✓）。
     **循环风险面已钉** ✓（用户点名 ✓）：`@yield` 在循环内同迭代读写 ⇒ **direct** ✓（驱动每驱重写载荷 ✓）、
     读跨同迭代内第二个 yield ⇒ **帧** ✓；`z_call` 循环内跨第二个站 ⇒ **帧** ✓（栈会让读者读到**后一驱**的字 ✗）；
     loop-carried 局部（prev/i）仍留帧 ✓（`alloc promotion: stack_resident=0` ✓）。

### 17.3 已结 / 已裁定（**本节修正上轮记录** ✗⇒✓）

* ✅ **`Zir.Inst.Tag` 纯成员增量即崩：已结 ✓**（根因 = `Data` 字段表与 `Data.FieldEnum` 成员表失步 ✓；
  三重防呆已落地 ✓ = comptime 断言 ✓ + `assertSafetyTagLayout` 运行期自检 ✓ + `check-zir-data-lockstep.py` 门禁 ✓；
  详 `docs/sessions/2026-09-17-zir-safety-tag-lockstep.md` ✓）⇒ **出厂前不再需归属** ✓；
  残留仅剩“两个源内护栏的负路径未故障注入” ✓（非阻塞 ✓）。
* ✅ **B2 函数末关卡 / drain：已裁定 = 防御性加固（不可达，有证明 ✓）** ⇒ **非阻塞** ✓、**不需新裁定** ✓、
  **不要删** ✗（失效条件一旦成立即变必需 ✓）。

### 17.4 明确不在 phase-1 出厂范围 ✓（spec 已划 ✓）

* **phase-2 性能专题** ✓：**已开工 ✓、未做完 ✓** —— 仪器已落地 ✓（`metrics.tsv` 的 `frame_bytes`/`alloc_align`/
  `actor_insts`/`actor_blocks` ✓ = D6“无质量度量” ✗ 的解药 ✓）、帧/槽基线已记 ✓（帧 8932／均 57.3／均 17.3 B 逐组占比 ✓；
  逐局部降级原因普查 ✓）、一次收紧已落地 ✓（同段局部留栈 `4f031d52` ✓）。
  **✅ 真欠账已销项（2026-09-19 ✓）**：AIR 指令数基线**已记档** ✓ —— 见 `docs/zpass-perf-baseline.md` ✓
  （156 形状矩阵：`frame_bytes` 8604 / 均 55.15 / `actor_insts` 均 **92.62** / `actor_blocks` 均 **20.75** / `alloc_align` {8,16} ✓；
  490 语料逐组分解 ✓；含复现命令、历史、诚实边界 ✓）。
* **“参数按需”** ✓：**已正式关闭** ✓（构造性反证：参槽是唯一传递通道 ✓ —— 删槽 ⇒ 调用者仍按 `1+arg_pos` 写 ✓
  ⇒ 写进下一字段 ⇒ **静默错值** ✗；不改 ABI 无替代 ✓）；**“prologue 每次 resume 重载 params”同此** ✗。
* **C1 剩余的帧最小化余地** ✓（用户已裁定收尾 ✓：保险 B 宽版 ≈1.9 B/任务 ✓）；
* **A4 `!T`** ✓（spec 明示编译错 ✓）、`dead-decl-scan` 可达性化 ✓（已定不做 ✓）、`Zir.Inst.Tag` 入缓存键 ✓（已降为增强 ✓）；
* **`z_lower.zig` 识别器单测** ✓：**经查不成立 ✗（2026-09-19 通宵 ✓）** —— 9 个 `*Of` 助手**全部**以 `*Sema`/`Zcu` 为参 ✓
  （需 AIR/Sema 夹具才能造出输入 ✓，本仓无此类夹具 ✓）⇒ 不值得为此造夹具 ✗；**真正在岗的回归网** = 形状矩阵 156 ✓ +
  480+ 语料 ✓ + 发射端 verifier ✓（“每个被引用指令在每条到达路上已定义” ✓，缺定义 ⇒ **响亮 decline** ✓）⇒ 该项**关闭** ✓。
  **⚠️ 部分更正（2026-09-19 晚 ✓）**：上列“不值得”只对 **Sema 依赖面**成立 ✓ —— **纯面是可测的、且已测** ✓：
  `FrameLayout` 索引记账 + `br` 判据的纯核 ⇒ **4 个新用例** ✓（两次实测红过 ✓）；入口 `./work/run-unit.sh` ✓
  （过滤 47 s ✓ / 全量 57 例 87 s ✓，其中上游自带用例全绿 ✓）；详见 `docs/sessions/2026-09-19-unit-test-assessment.md` ✓。

### 17.6 更新（2026-09-19 晚，家里机器 ✓）：入口派发改成稠密序号 + `switch` ✓（已落地 ✓）

* **动因** ✓：LLVM 对含 `indirectbr` 或 `blockaddress` 的**被调方**是硬性 never-inline（实测 remark ✓）⇒ 旧派发形状让 z_call 链永不可内联 ✗（详见 `docs/discussions/2026-09-19-indirectbr-vs-switch-dispatch.md` §3.1 ✓；我方预研：`docs/sessions/2026-09-19-switch-dispatch-plan.md` §5 ✓）。
* **落地** ✓：pc = 稠密序号（0 = 入口 ✓、k+1 = `site_rank` ✓）；入口 = `switch_br`（case 体一跳 `z_br` ✓、default `unreachable` ✓ —— pass 是 pc 唯一写者 ✓）；pc 写点 **4 条 → 1 条常量 store** ✓（每次 park 省 3 条 ✓）；`z_labeladdr`/`z_indirectbr` **全链路退役** ✓（tag + payload + 分类表 ×5 + LLVM 处理 + 后端哨兵列表 ✓，独立提交 ✓）。
* **实测收益** ✓：矩阵 `actor_insts` **14449 → 14109**（−340 ✓）；模块 `blockaddress` 28 → 12 ✓、`indirectbr` 8 → 4 ✓；真 pass 输出下 4 actor 链折叠为 **1** ✓、跳 actor 调用 **0** ✓。
* **成本/未兜现（如实记 ✗）**：`actor_blocks` **3245 → 4201**（+956 ✓ 平凡块 ✓，LLVM 会折 ✓）；帧字节 **Δ0** ✓（pc 仍 u32 ✓）；② “帧槽提升进寄存器” **未发生** ✗、③ “分配消除” **未观察到** ✗。
* **⚠️ 部分更正（2026-09-20 ✓，公司机器实测 ✓）**：上条 ② 只对**帧档**成立 ✓ —— 派发改 `switch` 之后，**栈档**的投递槽 `alloca` 已能被 LLVM **彻底消除** ✓（`two_reads` 汇编无 `sub rsp`、无 `call` ✓，`v*10` 与 `r+r` 折叠为 `×20` ✓；真实程序 `dogfood` 的 `step` 亦被内联 ✓）⇒ 栈档收益 = 帧字节 **+ 消除内存往返** ✓；②（帧槽 ✗）、③（分配 ✗）两条仍成立 ✓。详 `docs/sessions/2026-09-20-llvm-inlining-measurement.md` ✓。
* **下一步 ①** ✓：pc 位宽自适应（⌈log2 N⌉ ⇒ u8/u16 ✓）—— `pc` 占帧字节 **24.3%** ✓（§14 ✓）⇒ 这是本次**唯一确定能省帧字节**的一项 ✓，而且帧类型是 pass 自己造（`zcu.z_frame_ty_of` ✓）⇒ 好做 ✓。
* **新门** ✓：`work/tools/check-dispatch-shape.py`（actor IR 内不得有 `indirectbr`/`blockaddress` ✓；已双向实测 ✓：旧 IR ⇒ RED ✓、新 IR ⇒ GREEN ✓）。

### 17.5 结论与最大证据缺口 ✓

* 功能面 **无已知缺口** ✓；剩余 = **文档/口径** ✓ + **性能项（三档阶梯 ✓，不阻塞 ✓）** ⇒ 真正阻塞出厂的
  只剩文档 + 口径选择 ⇒ 粗估 **1–2 个工作日** ✓。
✅ **已补 ✓（2026-09-19 ✓）**：dogfood 已做 —— `79e753ee` ✓ + 常驻用例 `tests/dogfood-task-pool-deadline.zig` ✓（事件循环 + 任务池 + 超时/取消 ✓）；下方“建议”句保留追溯 ✓。

* **最大证据缺口 ✗**：判据“零拒绝”是**语料测得**的 ✓（485 例 + 156 形状 ✓），对“**任意合法程序**”无证明 ✗
  ⇒ 建议出厂前做一次 **dogfood** ✓：用 z 重写一个小型真实并发程序（事件循环 + 任务池 + 超时/取消 ✓），
  以捕获语料外的形状 ✗ —— 比再添合成形状更有信息量 ✓。

* **用户三项裁定** ✓：保险 B **保留宽版** ✓ / C3 **排到 C1 最后** ✓ / 帧最小化 **收尾** ✓。
* **Task 头最终形态** ✅：声明序 `userdata` / `entry` / **`frame_off`:u32** / **`alloc_size`:u32** / `state` / `canceling`
  ⇒ **仍是 24 B** ✓（`entry`8 + 两个 u32 8 ✓，头内无尾填充 ✓）。
  ⚠️ **auto layout 会重排** ✗（实测 `entry`@0 ✓、`userdata` 与 `state` 同 @16 ✓）⇒ 声明序只影响可读性与
  **`z_task_field_*` 索引** ✗；**无隐式 offset 依赖** ✓，钉子只钉预算（`@sizeOf`/`@alignOf` ✓）。
  `alloc_size` 的动机 = **Zig 的 `free` 收 slice ⇒ 必须知道长度** ✓（`tests/task-alloc-count.zig` 以前只能靠
  计数分配器旁记 ✗，现改为读头字段并交叉验证 ✓）；超 u32 的帧在 spawn 站拒绝 ✓（非运行期截断 ✗）。
  释放**对齐**仍不可由头推出 ✓（后续可选：pass 生成 per-actor 释放伴随函数 ✓）。
* **帧版式最终形态** ✅：`{pc, params, locals, spills, child}` ✓；换序**不改尺寸** ✓（实测逐项一致 ✓）；
  诊断行与 `frame-bytes-census.py` 同步 ✓。
* **用词统一** ✅：`vars`→`locals` ✓、`spill-like`→`spills` ✓（spec 帧字段名本就叫 `locals` ✓；`spills` 亦正统 ✓）。
* 水线：tests **484/484** Debug ✓ + **484/484** ReleaseFast ✓、reject **42/42** ✓ + 三关 ✓、矩阵 **156/156** ✓。

### 17.7 公司机复验（2026-09-20 ✓，公司机器 ✓）

* **同步** ✓：`git pull --ff-only` 快进 `63519e02` → **`d3d19dac`** ✓（55 笔 ✓，线性压在本地两笔之上 ✓，无冲突、无历史改写 ✓）。
* **本机重建是必需的** ✓：本机 stage3 仍为 pull 前产物 ✗ ⇒ `./work/build.sh` ⇒ 指纹 `0.15.2+ztask.44b86fd7…` ✓（日志 `work/log/build-0920-084045.log` ✓）。
* **水线（本机实测 ✓，逐项与家里一致 ✓）**：Debug **495/495** ✓（`run-tests-0920-084533` ✓）、ReleaseFast **495/495** ✓（`run-tests-0920-090027` ✓）、单测 **58/58** ✓（`run-unit-0920-085121` ✓）、reject **42/42 + 七关** ✓（注解 43/43 ✓、守卫 `gaps=0` ✓、借用审计 0 ✓、ZIR 锁步 ✓、术语表 `stale=0` ✓、投递阶梓 tier 读数 ✓、派发形状 `switch=1 indirectbr=0 blockaddress=0` ✓）、矩阵 **156/156** ✓（`run-gen-0920-085606` ✓）。
* **基线对账 ✓**：metrics 合计 `frame_bytes` **8072** ✓ / `actor_insts` **14109** ✓ / `actor_blocks` **4201** ✓；`alloc_align` ∈ **{8,16}** ✓；最大帧 **112** ✓ ⇒ 与 `docs/zpass-perf-baseline.md` §2 当前行**逐项相符** ✓。
* **✗ 踩坑（值得留给后续机器 ✓）**：`tests-gen/**` 是 gitignore ✗ 且 `work/run-gen.sh` **只消费不重建** ✗ ⇒ 在改过“生成器所用语言面”的提交之后（本例 = `ResultType`→`Result` 改名 ✓），旧语料会让矩阵**整体假红** ✗ —— 症状 = `pass=0 reject=156` ✓ 且每条都是 `@spawn target must return Result 'void', found '…'` ✓（看似全局回归 ✗，实为输入陈旧 ✗）。**处置** ✓ = `python3 work/tools/gen-shape-matrix.py gen` ✓（本次：旧名残留 **156 → 0** ✓，矩阵随即 **156/156** ✓）。
* **README 数字订正** ✓：根 `README.md` 的 `492 / 492` ✗、`六道结构门` ✗（缺“派发形状”一条 ✓）、`57 / 57` ✗，以及引言与设计结论里的“**计算 goto**（`indirectbr` 分发器）” ✗ 均已过时 ⇒ 现改为 **495 / 495** ✓、**七道门** ✓、**58 / 58** ✓、**稠密恢复点序号 + `switch` 分发器**（不用 `indirectbr`/`blockaddress` ✓）。
* **未复跑** ✗（非 pass/fail 门 ✓）：`work/tools/frame-bytes-census.py` ✓ —— 家里在 HEAD 已记（491 例 / 884 帧 ✓，均帧 15.3 ✓）；需要时重取命令见 §3 ✓。
* **待办** ✗：发布动作 A 三项仍待用户拍板 ✓（tag 名 / 是否发产物 / 版本串口径 ✓）—— 用户 2026-09-20 明确“**先不急**” ✓。

### 17.8 `Task.userdata` 初始化修复（2026-09-20 ✓，公司机器 ✓）

* **缺陷** ✗：`@spawn` 写头的其余 5 个字段与帧的 `pc`/参数 ✓，但**从不写 `userdata`** ✗ ⇒ 带数据字段的 `ztask_traits` 读到分配器原始字节 ✗（探针实测 `0x0` vs 期望 `0x5A5A5A5A` ✗）。台账 **B7** ✓、详档 `docs/sessions/2026-09-20-userdata-uninitialized.md` ✓。
* **修法** ✓（用户裁定：缺默认值 ⇒ 与上游一致的编译错 ✓）：Sema 在 `zirZSpawn` 直接**复用 `T{}` 的实现** `structInitEmpty` ✓ ⇒ 值随 `Air.ZSpawn`（**追加**第 4 字段 `userdata` ✓，旧偏移 `+1`/`+2` 不动 ✓）递给 pass ✓ ⇒ pass 在 `task_init_insts` 里 `store` 进 `z_task_field_userdata` ✓（零尺寸跳过 ✓）；`TaskHead.resolve` 按名证明该字段 ✓；`Walker` 的 `.z_spawn` 3 槽 → 4 槽 ✓。
* **钉子** ✓：`tests/userdata-default.zig` ✓（首驱前与挂起后两处都读 ✓、标记非零非 `0xaa` ✓）、`tests-reject/rej-userdata-no-default.zig` ✓（`missing struct field: marker` ✓）、`tests-reject/rej-userdata-non-struct.zig` ✓（**guard 覆盖门逼出来的** ✓：新错误文本无钉子 ⇒ 当场 `GAP` ✓）。
* **水线** ✓：tests **496/496** ✓、reject **44/44 + 七关** ✓、单测 **58/58** ✓、矩阵 **156/156** ✓；metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓，口径是 actor 体 ✓，新指令在 caller 的 spawn 站 ✓）。
* **新增待办** ✗：显式第 4 参（**A6** ✓，含“尾参可省略 ≡ `.{ }`” ✓）；头/帧字段**初值审计** ✓（含子帧 `pc` 疑点 ✓）。

### 17.9 字段索引类型收敛为 `usize`（2026-09-20 ✓，用户提出 ✓）

* **动因** ✓（用户观察 ✓）：`structFieldIndexByName` 返回 `?u32` ✗ ⇒ `TaskHead.resolve` 里派生出一批 `@as(usize, …)` 噪音 ✗；根因是**把“存储格式”当成了“语义类型”** ✓ —— Zig 的字段索引 API（`Type.fieldType` ✓、`structFieldCount` ✓、`unionFieldTypeByIndex` ✓）全是 `usize` ✓；而 u32 的真实来源 = **AIR 的附加通道本就是 u32 字数组** ✓（`Sema.air_extra: ArrayListUnmanaged(u32)` ✓、`Air.Inst.Index`/`Ref = enum(u32)` ✓，上游设计 ✓）。
* **做法** ✓（用户选定方案 B ✓）：`structFieldIndexByName` → `?usize` ✓；`z_task_field_*`（6 个 ✓）与 `z_frame_field_pc` ✓ → `usize` ✓；`appendFieldPtr(field: usize)` ✓ ⇒ **唯一一次 `@intCast` 收敛到 AIR 边界那一个点** ✓（`appendFieldPayload` 调用处 ✓），正合本文件自己的教条 ✓（“AIR layout/emission helpers: upstream trailing-layout knowledge lives only here” ✓）。
* **不动** ✗：`z_state_*` / `z_actor_*` 与 `variantMatches` 保持 u32 ✓ —— 它们是 **enum tag 值 / 变体索引** ✓，比较对象是 AIR tag 载荷 ✓。
* **账** ✓：删 **11** 处 cast ✓（`@as(usize, <局部>)` ×5 ✓、`@as(usize, z_task_field_*)` ×4 ✓、`@as(usize, z_frame_field_pc)` ×2 ✓）、删 1 处多余窄化 `@intCast(1 + cursor)` ✓、加 **1** 处（`appendFieldPtr` 内 ✓）—— `z_state_done` 当**联合载荷字段索引**用那处**不必加** ✓（u32 comptime 常量隐式加宽到 usize ✅，比预估更好 ✓）。
* **水线** ✓（本机 ✓）：tests **496/496** ✓、reject **44/44 + 七关** ✓、单测 **58/58** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓）。

### 17.10 头/帧初值审计 + 保留字段写拒绝 + 发射期初值自检（2026-09-20 ✓，用户批准 ✓；落地 `00353a74` ✓）

* **审计** ✓（`sessions/2026-09-20-head-frame-init-audit.md` ✓）：头的 6 字段全部由 spawn 站在首次 actor 调用前写入 ✓；帧的 5 组均满足"读前必写" ✓；**子帧 `pc` 疑点排除** ✓（z_call 站调用前显式写 0 ✓，setup 在 continuation label **之前** ⇒ 只在首次进入执行 ✓，resume 经 label 跳过 setup ✓，实参从同一批槽读回 ✓）。两条口径发现：verifier 只做**指令级**定值/支配性 ✓、不做内存级"写先于读" ✗；`lib/std/ztask.zig` 曾称保留字段 "user stores are rejected" ✗ 而无实现 ✓。
* **F2 发射期初值自检** ✓（路线图 **B5** ✅）：`PrologueSlots`/`assertPrologueSeeded` ✓ ⇒ spawn 断言头 5 字段 + （非零尺寸）`userdata` + 根帧 `pc` + 每个实参槽 ✓；z_call 站断言子帧 `pc` + 每个实参槽 ✓；失败即 `std.debug.panic` ✓（只可能由发射器自身不一致触发 ✓）⇒ 全量 497 例零响 ✓。
* **F3 保留字段写拒绝** ✓（路线图 **A7** ✅，用户裁定：只有 `userdata` 可写 ✓）：`Zcu.z_task_ty` 缓存 ✓ + Sema `zCheckReservedTaskStore` ✓ 挂在 store 唯一漏斗 `storePtr2` ✓；覆盖直接字段写 ✓、整头 `t.* = v` ✓、`state.done = x` 穿透 ✓；**边界如实声明** ✗（别名逃逸 / 字节级写入拦不住 ⇒ spec §5.2 + §6 + guide §5e ✓）。
* **两个实现陷阱** ✓：在 `getZTaskInfo` 里给缓存加锁 ⇒ **死锁** ✗（该路径本已在 `comp.mutex` 下 ✓）；**前 4 个字段下标是独立 AIR tag** ✓（`struct_field_ptr_index_0..3` ✓）⇒ 只认 `.struct_field_ptr` 会静默漏判 ✓。
* **水线** ✓（本机 ✓）：tests **497/497** ✓、reject **47/47 + 七关** ✓、单测 **58/58** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓、align `{8,16}` ✓、max 112 ✓）；指纹 `0.15.2+ztask.20b46707…` ✓。

### 17.11 A6：`@spawn` 可选第 4 参（显式 userdata）（2026-09-20 ✓，用户批准 ✓；落地 `64c3592f` ✓）

* **动因** ✓：B7 让头字段的用户数据有了**默认初始化**（`UserData{}` ✓）；A6 把同一个字段的**显式初值**也开放 ✓ —— 两路共用一处构造点 ✓，`args`（实参元组）与 `userdata`（任务头数据）保持不合并 ✓。
* **机制** ✓（用户方案里的三条边界全部按原样实现 ✓）：
  1. `BuiltinFn.list["@spawn"].param_count = null` ✓（“变参由 builtin 自校”这一形 ✓，先例 `@TypeOf` ✓），AstGen 的 `@spawn` 分支**首行**校验 `params.len ∈ {3,4}` ✓ ⇒ `@spawn expects 3 or 4 arguments, found N` ✓（**第一条**错误 ✓）；
  2. **新 Zir 标记 `z_userdata_ty`** ✓ —— 与 `z_resume_arg_ty` **同族**（`un_node` ✓，Sema 侧返回 `getZTaskInfo().meta_ty` ✓）：AstGen 拿它做第 4 参的**结果位置** ✓ ⇒（a）`.{ .field = v }` **直接**成 traits 类型 ✓（**省略字段取默认值** ✓ ⇒ `.{}` ≡ 省略 ✓），（b）类型不符变成**实参自身**的强转错误 ✓ ⇒ **不需要**任何事后 `coerce` 检查 ✓；
  3. `Zir.Inst.ZSpawn` 载荷加 `userdata: Ref` ✓（`.none` = 省略 ✓）+ `print_zir.writeZSpawn` 只在有值时打印 ✓（三参 spawn 的 dump 形状不变 ✓）；
  4. Sema `zirZSpawn` ✓：`extra.userdata != .none` ⇒ 直接用该值 ✓；否则走原有 `structInitEmpty` 默认构造 ✓（`void` traits ⇒ `.void_value` ✓，零尺寸 ⇒ 发射期跳过 store ✓）。
* **为什么不用“先 `.rl = .none` 再 `coerce`”** ✓：读代码发现**无结果类型的 `.{…}` 会落成 reified 匿名结构类型** ✓（`Sema.structInitAnon` ✓，`Type` 层无 anon→named 的强转规则 ✓）⇒ 那种方案下 `.{}`/省略字段默认值都要坏 ✗；结果位置（marker ✓）是唯一能让字面量“直接成 traits 类型”的做法 ✓，也正是本仓 `@resume` 已经在用的做法 ✓。
* **落地踩到的一处穷尽性** ✓：新增 Zir tag 会命中 `AstGen.addEnsureResult` 里的 `switch (zir_tags[…])` ✓（结果既非 void 也非 noreturn ⇒ 与 `z_task_ty`/`z_resume_arg_ty` 同组 ✓）。
* **钉子** ✓：正例 `tests/spawn-userdata-arg.zig` ✓（显式字面量 ✓ / 空字面量默认值 ✓ / 命名值 ✓，每条都**跨挂起**读回 ✓ + 驱动侧读同一头 ✓）；reject `rej-spawn-arity.zig` ✓ + `rej-spawn-userdata-type.zig` ✓（实测文案带**根文件名限定**：`expected type '<case>.ztask_traits', found 'comptime_int'` ✓，根文件声明的标准渲染 ✓）。
* **水线** ✓（本机 ✓）：tests **498/498** ✓、reject **49/49 + 七关** ✓（守卫覆盖 `guards=31 covered=26 gaps=0` ✓ —— 新错误文案被钉子当场覆盖 ✓）、单测 **58/58** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓、align `{8,16}` ✓、max 112 ✓）；指纹 `0.15.2+ztask.e17b134d…` ✓。

### 17.12 照妖镜探针真因结项（2026-09-20 ✓）

* **真因** ✓：`tests/holder-alias-cross.zig` 基线的 `reason=backstop` ✓ 只是**扫描顺序**上的巧合先响应 ✗；
  临时停掉字节扫描（故障注入 ✓，**已回退并重建** ✓，指纹与落地版**逐字节一致** ✓）后，理由变为 **`later_segment`** ✓、
  `stack_resident` 仍 0 ✓、帧字节仍 8 ✓ ⇒ 那个局部**本就必需进帧** ✓（visitor 看见了对它的引用 ✓，引用落在**挂起之后**的 segment ✓，
  即挂起后 `holder.*` 那一次读 ✓ —— `holder` 是 `const` ⇒ 它是 `x` 的 alloc 引用本身 ✓，不是独立局部 ✓）。
  ⇒ 当年的“未响”**完整解释** ✓：**降级正确** ✓，不是保险 A ✗、也不是判据缺口 ✗（§5 推测的 `no_segment` ✗ 被实测推翻 ✓）。
* **口径更正** ✗（重要 ✓）：`reason=` 只报**第一条**命中的规则 ✓ ⇒ **§6 的 `backstop` 194 不等于“可回收的 194 个局部”** ✗。
* **普查已完成** ✅（2026-09-20 ✓）：369 条降级里 `backstop` 214 条 ✓，其中 **185 条另有真规则** ✗（162 `later_segment` ✓、
  10 +`use_shape` ✓、8 `use_shape` ✓、3 +`no_segment`+`use_shape` ✓、1 +`no_segment` ✓、1 `no_segment,use_shape` ✓）
  ⇒ **收窄字节扫描一条都省不下来** ✓；剩 **29 条“仅 backstop”** 逐条按 `Air.Inst.Data` 成员声明核对 ✓ ⇒ **全部是巧合** ✓
  （24 条落在 offset=8 = 成员之外 ✓ = 编译器**隐藏安全 tag / 填充** ✓；其余 = 行号/列号 ✓、计数 / 名字串下标 ✓、类型下标 ✓、错位 ✓）
  ⇒ **visitor 引用表无缺口** ✓、**帧最小化可正式收尾** ✓（`pc`/`child`/`params` 结构性不可动 ✓、`spill` 近地板 ✓）。
  详 `docs/sessions/2026-09-18-c1-alloc-census.md` §8 ✓。
* **新发现（真问题 ✗）**：字节扫描的**可读长度随构建模式变** ✗（`Air.Inst.Data` 在安全构建会加隐藏 tag ✓，
  非安全构建断言 `@sizeOf(Data) == 8` ✓ 见 `Air.zig:1286-1293` ✓）⇒ **同一份源码 Debug 与 ReleaseFast 帧布局不同** ✗
  （Debug 能扫到 offset=8 ✓、ReleaseFast 不可能 ✓）；**可证的修法** = 把扫描**钳到前 8 字节** ✓（成员最大 8 B ✓ +
  变长载荷在 `air_extra` 且 visitor 已覆盖 ✓ ⇒ 不丢真引用 ✓）⇒ 两模式收敛 ✓ + 不再读私有字节 ✓。
  **已落地** ✅（用户 2026-09-20 裁定 ✓，`b5038dfd` ✓）：offset≥8 命中**归零** ✓、`backstop` 214→**115** ✓、`later_segment` 70→**152** ✓
  （被盖住的真规则露出 ✓）、留栈 18→**21** ✓；而 **§8.3 预测的“24 条回留栈”实测只有 3 条** ✗（其余继续扫
  又撞载荷内巧合 ✓，`dbg_stmt` 行号居多 ✓）⇒ **巧合税不能靠钳位免除** ✗（根治需“按 tag 的有类型扫描” ✗）；
  **metrics 不变** ✓（那 3 个不在矩阵里 ✓）⇒ 基线**无需**重记 ✓。详 census §8.4 ✓。
* **诊断已落地** ✓：`flat cfg alloc demote also: …` ✓（规则全集 ✓）+ `flat cfg alloc backstop: user=… tag=… offset=…` ✓
  （命中点名 ✓），行为中立 ✓（tests **498/498** ✓、单测 **58/58** ✓、reject **49/49 + 七关** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓）；
  解析工具 `work/tools/census-demote-behind.py` ✓；**落地哈希** ✓：`e9bd8a60`（诊断 + 工具 ✓）+ `0a935492`（文档 ✓）。
  **证据边界** ✓：“帧布局分叉”由源码断言 ✓ + 本机 Debug 实测的 offset=8 命中 ✓ 推定 ✓，**尚未**用 ReleaseFast 实测 ✗（约定：ReleaseFast 只在里程碑跑 ✓）。
* **配方沉淀** ✓：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh <keyword>` ✓ ⇒ 逐用例日志里读 `reason=` ✓ /
  `promotion: locals=… stack_resident=…` ✓ / `frame bytes: …` ✓；要分“第一条规则”与“真正的理由” ⇒ 临时停掉先响那条再跑 ✓（用完回退重建 ✓）。

### 17.13 RefWalker 槽位推导方案（backstop 退役 ✓，待实施 ✗）

* **审计结论** ✗：raw-word 兜底**结构上不可能**命中真引用 ✓ —— `Air.Inst.Ref` 的指令引用**带 bit31** ✓（`Air.zig:995-1008` ✓），
  而扫描的针是**裸下标** ✗ ⇒ **零防护 + 纯成本** ✗（巧合税 ✓ / 读未定义字节 ✓ / 构建模式分叉 ✓）。
* **目标架构** ✓（正确 & 干净 ✓）：`tag → Air.Inst.Data 成员` 声明（**穷尽 `switch`、无 `else`** ✓，上游新增 tag = 编译期报错 ✓）
  + **反射枚举槽位** ✓（`Ref` 字段解码比对 ✓、`Index` 字段按 `.target` ✓）⇒ **漏槽从“靠人”变成“靠类型”** ✓；
  只读声明字段 ✓ ⇒ UB 读与模式分叉**一并消失** ✓；**删除扫描与钳位** ✓，保险改由**架构**提供 ✓。
* **方案档** ✓：`docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` ✓（证据链 E1–E8 ✓、步骤 ✓、验收命令 ✓、残余风险 ✓、恢复现场状态 ✓）。
* **已拍板** ✅（2026-09-20 用户 ✓）：按方案实施 ✓，**含 use-index ✓ + debug 交叉断言 ✓**（**不做**生产用第二意见 ✗）；
  **接受 metrics 基线重记** ✓（**预期变小 = 收益** ✓）；实施顺序 ①→②→③→④→⑤ ✓，每步照方案 §5 验收 ✓。
* **2026-09-20 夜进展** ✓：**步骤① 已落地** ✓（槽位由类型反射推导 ✓；三轴 Δ0 ✓：tests **498/498** ✓、
  metrics **Δ0** ✓、普查 **Δ0** ✓）；**步骤② 被阻断** ✗ —— 删扫描后 `net-poll-multi` **运行期错值** ✓
  （`alloc=6` 被错误留栈 ✓，旧拦它的是 `dbg_stmt` 行号**巧合** ✓）⇒ **顺序反转** ✓：先加 diagnostic typed 检查
  （`Air.Inst.Ref.toRef(idx)` ✓）定位“漏引用 / 漏规则” ✓，补真规则 + 加钉子 ✓，**然后**才退役 ✓。
  交接档 = `docs/sessions/2026-09-20-backstop-retirement-handoff.md` ✓；census **§9** ✓ 已更正 §8 的“纯成本”结论 ✗。

* **2026-09-22 更新 ✓**：本条"待实施"的两步均已落地 —— 步骤① 由 §17.14 收口 ✓；步骤②（退役 raw-word 兜底）
  已在 `12d7ad90` 落地 ✓，残留注释与记账已清 ✓（`8884073e` ✓）；`alloc` 却不留栈的那类形状归 `loop_carried`
  真规则 ✓、经 `air_extra` 交子任务归 `station_arg` ✓。另：use-index 提速**已量测且不值得** ✗（895 函数 /
  199,307 走查调用 / 55,891 指令 ⇒ 比值 3.57 ✓，绝对量级仅数十毫秒/整轮 ✗）⇒ 记账关闭 ✓（`856a24a2` ✓）。

### 17.14 环携带判据落地 + 载体可达门（2026-09-21 ✓）

* **§17.13 的顺序反转已由方案 B 承接并收口 ✓**（家里机器 `7e07d079` ✓、`12d7ad90` ✓；公司机复验 501/501 ✓）：
  真缺陷 = `seg_of` 是**线性位置** ✗ ⇒ 环体第 2 次进入与第 1 次同段 ⇒ `later_segment` 对**环回携带**失明 ✗
  （`net-poll-multi` 的 `stage` 原本只靠 `dbg_stmt` 行号**巧合**托住 ✗）。
  修法 = 判据**增补不取代** ✓（线性段 ∨ 环携带 ✓ ⇒ 严格更强 ✓）+ 同体更早定值屏障 ✓；
  删兜底因此**全绿且帧字节变小** ✓（组和 12.0→11.8 ✓、`locals` 4.0→3.8 ✓）。
* **保留 typed 交叉断言** ✓（不上生产 ✓）：`flatCfgDataHoldsRef` 用**精确编码针** `Air.Inst.Ref.toRef(idx)` ✓
  （`0x80000000 | idx` ✓）写回兜底位 ✓ ⇒ Debug 命中即 `panic` ✓、语料 **0 误报** ✓
  （它回答的是“walker 漏引用” ✗ 这一**另一个问题** ✓，与“决策兜底”分开 ✓）。
* **新门（第七关）** ✓：`work/tools/check-carrier-reach.py` ✓ 挂进 `work/run-reject.sh` ✓ —— 断
  `kind=marker|container|spill` 与 `reason=loop_carried` **各自非零** ✓（判据悄悄不可达时，帧变大而已 ✗、其余全绿 ✗
  ⇒ 只有跑一遍看得见 ✓；阶梯门读的是用例自印 stdout ✗，读不到 pass 日志 ✗）。
  三钉子 = `marker-slot-loop-carried` ✓ / `while-let-loop-suspend` ✓ / `control-loop-continue-label` ✓。
  **双向实测** ✓：绿 = `marker=2 container=2 spill=104` ✓、`loop_carried=9` ✓；注入（判据恒 false ✓）
  ⇒ rc=1 且**点名** `no hit for marker, spill, demote:loop_carried` ✓。
  副产物 ✓：该判据**承重** ✓ —— 注入版 `marker-slot-loop-carried` 运行期真失败 ✗（`error.YieldBoundWant3` ✓）；
  且 container 判据**独立**于它 ✓（仍 =2 ✓）。详见 `docs/sessions/2026-09-21-next-arc-plan.md` §1 ✓。
* **见证状态（如实 ✗）**：alloc ✓ 与 marker ✓ 有注入见证 ✓；container ✓ 可达（第二票 ✓）；
  **溢出/环携带 = 已达但无见证** ✗ ⇒ 下一棒 = 计划档 §3 ✓（形状：环携带读是**唯一用途** ✓，两站同关注入 ⇒ 必须红 ✗）。
* **2026-09-21 溢出半边实测定论（公司机器 ✓）**：两站同关 ⇒ tests **501/501** ✓、仅关集合半边时另加单测 58/58 ✓
  + 形状矩阵 156/156 ✓ + reject 49/49 ✓ ⇒ **整个水线全绿** ✗（无行为见证 ✗）；而判据**并非空转** ✓：
  356 候选对里 **331 对是空转** ✓（walker 不把 `def` 当操作数 ✗）、**25 对真实改写** ✓、
  **槽仅靠环携带而来的 def = 13 个** ✓；新门在此注入下点名 `no hit for spill` ✓。
  ⇒ **判据保留** ✓（保守侧 ✓：漏一个 = 读被挂起销毁的存储 ✗，多一个只花帧字节 ✓）；
  若要见证，形状须 = **纯环携带 def + 真实操作数 use + 两者间夹着一个站** ✓（语料无此形 ✗）。
  **✔ 用户裁定（2026-09-21 ✓）：不再追造见证** ✓ —— 判据与 alloc/marker 两半共用同一谓词 ✓、而那两半已证承重 ✓；
  保留即保守侧 ✓（多一个槽只花帧字节 ✓、漏一个 = 静默错值 ✗）；本轮实测已足以定性 ✓。
  若要收口，更省的路子 = 读发射器回答“站是否可能落在 def 与环携带 use 之间” ✓。
  详见 `docs/sessions/2026-09-21-next-arc-plan.md` §3 C-实测 ✓。
* **⚠️ 挂起（跨机口径 ✓）**：家里机器记录的树指纹 `7ea366bf…` 与**已提交源码不符** ✗ —— 内容戳 =
  `src/lib/std/build.zig` 下全部 `.zig` 的**纯内容**哈希 ✓；本机从 **git 对象**复算 `694dafc4` = `8f77bf63…` ✓，
  且弧线内**无提交**匹配 `7ea366bf…` ✗ ⇒ 那边工作树里有**不进 git 的东西** ✗
  （最可能 = `work/zig-src/` 下被 gitignore 的 `.zig` ✓，故 `git status` 仍 CLEAN ✓）。核对脚本见计划档 §5 ✓。

### 17.15 操作数走查表 × `Air.Inst.Data` 构建期锁步（2026-09-21 ✓，落地 `0db41d54` ✓）

* **动机**：类 B「静默漏读」（walker 自以为知道 ✗）此前只有 alloc 路径有 typed 交叉检查 ✓
  （`flatCfgDataHoldsRef` 仅 `:4291` 一处 ✓）；通道 = `memberOperands` 只认“恰好 `Air.Inst.Ref`”
  的**直接**字段 ✓ ⇒ 上游把 Ref 放进聚合（`[2]Ref` / 嵌套 struct ✗）即**无人可见** ✗，
  且留栈/槽级/溢出四类决策都会跟着做错 ✗。
* **门 ✓**：comptime 枚举 `Data` 全字段 ✓ —— 含 Ref 却非恰好 `Ref` ⇒ `@compileError` ✓；
  `Index` 字段须在具名容器清单里（附读者 ✓）。**双向实测 ✓**：真 `Data` 绿 ✓；注入嵌套 Ref ⇒
  以 `… cannot reach: nested.inner` 点名而红 ✗ ✓；回退后重建指纹 `d2fea655…` ✓ = 逐字节复原 ✓。
* **验收**：单测 60/60 ✓、Debug 501/501 ✓、ReleaseFast 501/501 ✓、reject 49/49 + 八关 ✓、
  矩阵 156/156 ✓、metrics Δ0 ✓（8072 / 14105 / 4201 ✓）。纯编译期 ✓，行为中性 ✓。
* **边界 ✗**：语料全绿 ≠ walker 表完整 ✓（旧守卫只在 alloc 目标的 `!refs.found` 分支跑 ✓、只看 8 字节
  Data ✓ ⇒ `air_extra` 不可见 ✗）；未覆盖 = tag→成员映射写错 ✗、layer-2 `extra` 偏移错 ✗
  ⇒ 建议后续工具 = 测试级差分（对上游 `Air/Liveness.zig` / `Air/print.zig` 的操作数枚举 ✓）。
* **评估结论 ✓**：(a) typed 检查补进 marker/container/spill ✗、(b) 集中式位图 ✗ —— 本轮不做 ✓；
  将来若要运行期保险，只加 marker/container（进帧 ✓，只花帧字节 ✓），不加 spill ✗
  （`decline` ⇒ 可能变编译拒绝 ✗，而 `ok=false` 那档它本来就已经 decline ✓）。

### 17.16 操作数走查命中：全路径响亮化 + `log.err` 通道（2026-09-21 ✓，落地 `b8c0e584` ✓）

* **范围**：`flatCfgWalkUser` 12 站 + 直呼 `walker.visit` 8 站已清点 ✓；读 `found` 的站全部加护栏 ✓，
  并补上**只看改写、不看 `found`** 的三处重定向环 ✓（param / alloc / ret-ptr ✓）。
* **动作**：alloc ⇒ 降级进帧（新原因 `missed_ref` ✓）；marker/container ⇒ 进帧 ✓；
  溢出集合、计划读、站改写、试降级替身、计数读 ⇒ `decline` ✓（编译中止 ✓，响亮 ✓）。
* **通道**：统一 `log.err` ✓ —— 探针实测 ReleaseSmall 下 `warn` 会被丢 ✗、`err` 恒在 ✓；消息含
  `user/tag/target/word` ✓；不再 panic ✓ ⇒ 順带修掉 panic 参数被吞 ✗。
* **注入 ✓**：恒命中 ⇒ `pass=4 / reject=497 / runfail=0 / crash=0` ✓、497 条 decline 全带日志 ✓、
  4 个 PASS 从未触及护栏 ✓ ⇒ 无静默命中 ✓；回退后指纹 `054365b3…` ✓ = 逐字节复原 ✓。
* **验收**：Debug 501/501 ✓、ReleaseFast 501/501 ✓、单测 60/60 ✓、reject 49/49 + 八关 ✓、
  矩阵 156/156 ✓、metrics Δ0 ✓（8072 / 1336 / 14105 / 4201 ✓）、零假阳性 ✓。
* **边界 ✗**：两处 verify 家族无 target ⇒ 套不上 typed 护栏 ✓（后果 = 验证变弱 ✗，需“前置位图”那类手段 ✓）；
  扫描仍只看 8 字节 Data ✓ ⇒ `air_extra` 仍在护栏之外 ✓。

### 17.17 平铺发射器的 tag 集合收成具名表 + 漂移钉子（2026-09-21 ✓，落地 `00e8ebdd` ✓）

* **动机**：上游后端笔记 §5.1/§7 的中优先项 ✓ —— 我们“必须发射 / 不计入读”的 tag 知识散在四处 ✗
  （`flatCfgContainerTag` ✓、`flatCfgRegisterValue` ✓、`flatCfgCountReads` 的 `dbg_var_*` 跳过 ✓、
  `flatCfgPlaceReads` 的同款 + `br` 特判 ✓、`emitBody` 的两个调试臂 ✓）；上游把同向知识写成**具名表** ✓
  （`Air.zig` 的 `mustLower` ✓）⇒ 收成表才好维护 ✓。
* **落地**：五张表 ✓ —— `flat_cfg_container_tags` ✓、`flat_cfg_non_register_tags` ✓、
  `flat_cfg_emitted_nothing_tags` ✓、`flat_cfg_no_read_tags` ✓、`flat_cfg_kept_void_tags` ✓ +
  `flatCfgTagIn` ✓ + 四个命名谓词 ✓（`flatCfgContainerTag` ✓ / `flatCfgRegisterValue` ✓ /
  `flatCfgEmitsNothing` ✓ / `flatCfgReadsNothing` ✓）；四处站点改为**查表** ✓，`emitBody` 的两臂各带
  `std.debug.assert` ✓ 钉住“臂 ⊆ 表” ✓。
* **构建期审计 ✓**：容器集与非寄存器集**不重叠** ✓；`no_read ⊆ emitted_nothing` ✓、
  `emitted_nothing ⊆ non_register` ✓、`kept_void ⊆ non_register` ✓；集合内不重复 ✓ ⇒ 违反即
  `@compileError` **点名 tag** ✓。**tag 漂移钉子 ✗**：`Air.Inst.Tag` 成员数 ≠ `flat_cfg_tag_count` ⇒
  构建失败并打印**实际数目** ✓（上游 merge 加 tag ⇒ 先归类再进 ✓）。
* **钉子实测会响 ✓**：注入重叠 ⇒ `flat cfg tag sets overlap on block` ✓；注入漏 `dbg_var_ptr` ⇒
  `flat cfg tag set is missing dbg_var_ptr` ✓；撤净重建 ⇒ 指纹 `33bd85cb…` ✓ = 逐字节复原 ✓。
  另：钉子**首跑即真命中** ✓ —— 字面量先写 223 ✗，真值 **222** ✓。
* **行为中性 ✓**：`dbg_arg_inline` **故意不并入**“不计入读” ✗ —— 走查确实读到它 ✓ ⇒ 保留这次计数
  = 投递规则的保守侧 ✓ ⇒ 本项为纯结构整理 ✓。验收：Debug 501/501 ✓、单测 60/60 ✓、
  reject 49/49 + 八关 ✓（carried `marker=2 container=2 spill=104` ✓、`demote loop_carried=9` ✓ = Δ0 ✓）、
  矩阵 156/156 ✓、metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓）。
* **边界 ✗**：`flatCfgAllocUseIsPlainAccess` 的 `dbg_var_*` 臂**未**并入 ✓ —— 它问的是“是否只做普通访问” ✗，
  与“是否发射 / 是否读”不是同一个问题 ✓（强行并表 = 假共享 ✗）。

### 17.18 前置位图：两处 `verify` 家族补上走查漏读的覆盖（2026-09-21 ✓，落地 `62c2d6d7` ✓）

* **缺口 ✗**：`assertEmitOrder`（zassert 家族 ✓，`z_lower.zig:2064` ✓）与 `flatCfgVerifyBody`（emit-verify ✓，
  `:5873` ✓）都不带 target ✗ ⇒ typed 护栏（`flatCfgDataHoldsRef` ✓）套不上 ✓ ⇒ 走查漏读会让**验证变弱** ✗
  （不是直接决策 ✗）—— 该漏读可能穿过后端才现形 ✗。
* **落地 ✓**：`flatCfgScanUnreportedRefs` ✓（每函数一次 ✓、只读 ✓）：逐指令扫 **Data 载荷的自然对齐字** ✓
  （步长 `@alignOf(Air.Inst.Ref)` ✓），用 **Air 自己的 ref 解码**（`toIndexAllowNone` ✓）取候选 ✓
  （⇒ interned 类型/常量自动出局 ✓、裸整数不误命中 ✓），再以 `.find` 问走查 ✓：`ok ∧ !found` ⇒ 置位 ✓ +
  `flatCfgReportMissedRef` ✓。位图落在 **`FlatPlan.unreported_ref`** ✓（与 `FlatOrderWalk` 同级 ✓、
  生命周期随该次 lowering ✓）；两处 verify 站点**查位图** ✓ ⇒ 置位即 `decline` ✓（响亮 ✗）。
* **行为 ✓**：语料内 `missed a reference` = **0 次** ✓ ⇒ 零假阳性 ✓、零多余 decline ✓（真态 Δ0 ✓）。
* **注入双向 ✓**：`@memset(marked, true)`（位图恒置位 ✗）⇒ **`pass=4 reject=497 compiled=0 runfail=0 crash=0`** ✓
  —— 与护栏注入基线**逐项相同** ✓；decline 日志 621 行 ✓（`flat cfg decline step=emit-verify-missed-ref` ✓）
  ⇒ 条条带日志 ✓；`zassert` 侧 0 行 ✓（leaf/compositor 路径先 decline ✓，两家族覆盖不同路径 ✓）；
  撤净重建 ⇒ 指纹 `7f208e93…` ✓ = 逐字节复原 ✓。
* **验收 ✓**：Debug **501/501** ✓（带 `--debug-log z_lower` ✓）、ReleaseFast **501/501** ✓、单测 **60/60** ✓、
  reject **49/49 + 八关** ✓（carried `marker=2 container=2 spill=104` ✓、`demote loop_carried=9` ✓ = Δ0 ✓）、
  矩阵 **156/156** ✓、metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓）。
* **边界 ✗**：扫描只看 8 字节 Data ✓ ⇒ `air_extra`（extra-array 引用的家 ✓）仍在位图之外 ✓ ——
  那是计划 ②（独立重算再比对 ✓）的辖区 ✓。

### 17.19 走查差分审计：对上游打印器比对操作数（2026-09-21 ✓，落地 `dacd719b` ✓）

* **动机 ✓**：计划 ② 的正面件 ✓ —— C（构建期锁步 ✓）只看 `Data` 字段形状 ✓、护栏只看已识别决策点 ✓，
  剩下的“tag→成员映射写错 ✗ / `extra` 偏移长度错 ✗”两者都到不了 ✗ ⇒ 需要一个**独立第二意见** ✓。
* **独立性核对 ✓（硬证据）**：相对纯上游 `15a2fd51`：`Air/Liveness.zig` **+6/0** ✓、
  `Air/Liveness/Verify.zig` **+3/0** ✓、`Air/print.zig` **+64/−2** ✓（两处 MOD 均在 `select` 打印 ✓）
  ⇒ **上游 tag 的操作数枚举 = 上游原样** ✓。换源结论 ✗：`categorizeOperand` 不是 mention oracle ✗
  （`.none` 兼表“提到了但存活”与“没提到” ✓）；`Liveness/Verify.zig` 对 z_fn AIR 不可用 ✗
  （`z_* => unreachable` ✓）。
* **形态 ✓**：`flatCfgAuditPrintedOperands` ✓ —— 渲染每条值操作数指令 ✓、抽 `%N` ✓（`%tN`/`%bN`/字面量
  天然不匹配 ✓）、逐个 `.find` 问走查 ✓、不一致即 `log.err` 点名 tag+ref ✓；**开关**
  `ZIG_CO_AUDIT_AIR_OPERANDS` ✓（默认零开销 ✓；无打印器即整体编译掉 ✓ = port-friendly ✓）。
* **读数 ✓**：**895 次审计收束 / 55,891 条指令 / 未命中 0 / 越界渲染 0 / `air changed` 0** ✓（= 真态零分歧 ✓）。
* **越界也记账 ✓**（`6e304419` ✓）：渲染出的 `%N` 若**不在 AIR 内** ✓（= 打印器解出 AIR 里不存在的引用 ✓，
  正是 **`extra` 偏移错**从审计侧看到的样子 ✓）⇒ **响亮计数** ✗，不再静默跳过 ✓ ⇒ 审计对“打印器渲染的
  每个引用”都**有账** ✓。
* **能红 ✓（注入对照）**：把走查答案钉成 `found=false` ⇒ **96 条未命中 + 2 条汇总** ✓（点名
  `ret_safe`/`bitcast`/`struct_field_ptr` ✓）、且用例仍 `pass=1` ✓ ⇒ **只记不改** ✓。
* **两处实证排除 ✓**：`br`/`repeat` ✓（块/循环目标以裸 `%N` 打印 ✓ = 假阳性通道 ✓）；**容器族** ✓
  （打印器递归进入**改写中的体** ⇒ SIGSEGV ✗，栈 = `print.zig:408 writeBlock` ← `:274` ✓）⇒
  并入跳过集后全量 `timeout` **86 → 0** ✓。
* **容器族不可用 = 两处皆证 ✓**（试后撤净 ✓）：另试“在 `zLowerFnBody` **入口**（= Sema 交出的
  原始 AIR ✓）也审容器 ✓”⇒ 仍 **`CRASH` rc=134** ✓ + 四例 `compile timeout(>60s)` ✗（与全量 `timeout=86`
  同一签名 ✓）⇒ 打印器对容器体**既不稳又太贵** ✓ ⇒ **排除成立** ✓、**不加** `include_containers` 开关 ✗
  （**不留死能力** ✓）；容器族侧继续由容器层判据覆盖 ✓。
* **响亮更正 ✓**：早期把该崩溃读成“审计扰动发射” ✗ —— 实为**编译器段错误** ✓（`work/run.sh:20` 明载
  `CRASH` = 编译器崩 ✓）；且 `air changed` 计数 = 0 ✓（长度不变式未触发 ✓）、开闸 metrics **Δ0** ✓
  ⇒ pass **未被扰动** ✓。
* **中性 ✓**：开闸矩阵 metrics **Δ0** ✓（8072 / 1336 / 14105 / 4201 ✓）；真态水线 Debug **501/501** ✓、
  ReleaseFast **501/501** ✓、单测 **60/60** ✓、reject **49/49 + 八关** ✓（Δ0 ✓）、矩阵 **156/156** ✓。
* **指纹 ✓**：含审计树 = `74682e7f…` ✓。

### 17.20 帧布局分组边界不变量：具名断言（2026-09-21 ✓，落地 `8e512fb9` ✓）

* **动机 ✓**（上游笔记 §7 中优先项 ✓）：C 后端用 `freeLocal` 的 `assert(!f.allocs.contains(...))` 守住
  **槽分类** ✓；本仓对应物 = `FrameLayout` 的**五个分组秩**（pc=0 / params=1 / locals=2 / spills=3 /
  child=4 ✓）。
* **现状复查 ✓**：`advance` **已有** `assert(stage <= rank)` ✓（守**调用顺序** ✓）；且本仓**不做槽复用** ✗
  ⇒ C 那类“复用把持久槽当临时槽”的洞**不存在** ✓。但**记录下来的边界**（`local_start` /
  `spill_start` / `child_start` / `param_count` ✓）**无人核** ✗ —— 而**帧字段偏移全由它们导出** ✓、
  帧字节分解诊断也**按它们切 `frame.types.items`** ✓ ⇒ 一旦错 ✗ ⇒ **静默错偏移** ✗（不是可见失败 ✗）。
* **落地 ✓**：`FrameLayout.audit()` ✓ —— 存在组起点**按秩单调** ✓、存在组**非空** ✓、缺席组起点**未设** ✓、
  `param_count` 与 pc 槽之后的参数槽**逐一对上** ✓；调用点 = 布局完成、**读边界的诊断之前** ✓。
* **钉子实测会响 ✓**：注入（砍掉 `local_start` 记账 ✗）⇒ 崩溃栈点名 **`z_lower.zig:801 in audit`** ←
  `flatCfgEmitPlan` ✓；撤净 ⇒ diff **`78 insertions / 0 deletions`** ✓、注入行零残留 ✓、指纹 `db12b347…` ✓。
* **验收 ✓**：单测 **61/61** ✓（60 → 61 ✓ = 新钉入册 ✓）；Debug **501/501** ✓、ReleaseFast **501/501** ✓、
  reject **49/49 + 八关** ✓（Δ0 ✓）。

### 17.21 操作数审计接线成门（2026-09-21 ✓，落地 `b91ad20c` ✓）

* **动机 ✓**：审计是**开关门控** ✓（`ZIG_CO_AUDIT_AIR_OPERANDS` ✓）⇒ 开关失效时它**读起来是干净的** ✗
  （无审计行 ✓、所有计数为 0 ✗）⇒ 只有**跑一遍**才看得见 ✓ —— 故必须断言“**每例都真的跑过审计**” ✓。
* **形态 ✓**（`work/tools/check-operand-audit.py` ✓，照载体门风格 ✓）：私有 `ZIG_CO_RUN_ROOT` ✓ +
  五钉子 ✓（`marker-slot-loop-carried` ✓ / `while-let-loop-suspend` ✓ / `control-loop-continue-label` ✓ /
  `zcall-multi-sites` ✓ / `switch-yield-cross` ✓）；断言：① 每例 `audits > 0` ✓（否则点名“开关是否还认” ✓）；
  ② 覆盖率非零 ✓；③ `misses` / `past the air` / `air changed` 全为 0 ✓；④ **审计自账目一致** ✓
  （每行计数 == 汇总行 ✓）。
* **实测 ✓**：绿 = **10 次审计 / 857 指令 / 0 分歧** ✓（读数写进门文档 ✓，不用魔术阈值 ✓）。
* **能红 ✓（对出厂形 ✓）**：注入“走查恒 not-found” ⇒ **rc=1** ✓、每例**点名计数** ✓（146/48/96/88/26 ✗）、
  3 条名额 + `... and N more` ✓、并同时报“no audit ran / covered no instruction” ✓；撤净 ⇒ `git diff` 空 ✓、
  指纹 `abec554a…` ✓。
* **接线 ✓**：`work/run-reject.sh` ✓（紧接载体门之后 ✓）⇒ 全量 reject 跑完 **49/49** ✓ + 九道自检读数 ✓。

### 17.22 会话末全量 census：三笔落地零帧漂移 + 帧预算档位（2026-09-21/22 ✓）

* **命令 ✓**：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh` ✓ + `work/tools/frame-bytes-census.py` ✓。
* **零漂移验证 ✓（中性闭环 ✓）**：`frames=895` ✓ / `mean_group_sum=11.9` ✓ / `mean_frame=15.2` ✓ /
  载体 `spill 356·19` ✓ `container 6·6` ✓ `marker 2·1` ✓ / 降级 `later_segment 163·94` ✓
  `loop_carried 97·59` ✓ `use_shape 73·60` ✓ `no_segment 26·24` ✓ `station_arg 2·2` ✓
  —— **与会话开头台账逐项相等** ✓ ⇒ 本轮三笔（前置位图 ✓ 操作数审计 ✓ 帧分组不变量 ✓）均为**零行为漂移** ✓。
* **帧预算档位 ✓（新数据 ✓）**：按**均帧字节**排 = `locals` **3.9**（32.6% ✓）> **padding 3.3**（21.7% ✓）>
  `params` 3.0 ✓ > `child` 2.8 ✓ > `spills` **1.2**（10.5% ✓）> `pc` 1.0 ✓；
  组和 11.9 ✓、总计 15.2 ✓。
* **它告诉下一弧什么 ✓**：① C 笔记的“按 `(类型, 对齐)` 复用槽”若做 ✓，靶子是 **`locals` 3.9** ✓
  （**不是** `spills` 1.2 ✓ —— 后者已被本弧轮的载体/降级判据压到最小档 ✓）；② **padding 3.3/帧** 仍是
  **未分**的（“组内字段对齐” vs “组间过渡对齐”未拆 ✗）⇒ 拆它是**先测量**的自然下一刀 ✓，
  不得直接断言可回收 ✗（组序受秩不变量约束 ✓、槽下标在 append 时就已发出去 ✓）。
* **本档不加任何生产代码 ✓**：纯度量 ✓，为“低（将来）”档提供**决策数据** ✓（ROI 由用户拍板 ✓）。

### 17.23 帧 padding 归属：三档来源 + 可回收空间（2026-09-22 ✓，落地 `8770813a` ✓）

* **动机 ✓**：帧表只报一个 `padding` 数 ✓（3.3/帧 ✓ = 均帧的 21.7% ✗）⇒ **不能**回答“它是组内字段对齐 ✗、
  下一组首字段对齐 ✗、还是帧级尾部取整 ✗” ✓ —— 而这恰是任何版式变更里的**三种不同货币** ✓。
* **落地 ✓**：按“**紧随其后的字段所属组**”逐间隙归属 ✓ + `tail` 单列 ✓（`z_lower.zig` 帧分解块 ✓）；
  `frame-bytes-census.py` ✓ 增补该档 + **自校验** ✓（各档之和必须 == 帧表 `padding` ✓，否则 `sys.exit` ✓）。
* **读数 ✓（895 帧 / 2978 字节 ✓）**：`params` **1459**（1.6/帧 ✓ **49.0%** ✗）> `locals` 805（0.9 ✓
  27.0% ✓）> `tail` 325（0.4 ✓ 10.9% ✓）> `spills` 204（0.2 ✓ 6.9% ✓）> `child` 185（0.2 ✓ 6.2% ✓）>
  `pc` 0 ✓；**自校验通过 ✓**（和 == 2978 ✓）。
* **它说明什么 ✓**：**近半 padding 是“1 字节 pc 槽之后的过渡对齐”** ✗（pc 占 offset 0 ✓ ⇒ 其后首组按
  8/16 对齐 ⇒ 每帧白扔至多 7 字节 ✓）；其余大头是 `locals` 的**组内字段对齐** ✓（过对齐局部 ✓）
  与帧级取整 ✓（`tail` ✓：128/320 两帧各 48 ✓）。
* **ROI 口径 ✓（供拍板 ✓）**：**上限** = padding 全回收 ⇒ 均帧 **15.2 → 11.9（−22%）** ✓；
  但**不是免费** ✗ ⇒ 需**字段置换间接层** ✓（槽下标在 `appendSlot` 时已发出 ✓）+ 触碰**组秩不变量** ✓
  （`pc` = field 0 ✓，被单测与 dispatch 依赖 ✓）⇒ 属**设计变更** ✓，须先裁定 ✓。
  另：−22% 是**上限** ✗（对齐的**必然**需求仍在 ✓；精确下界需按每帧 `frame_align` 另算 ✗）。
* **本档不加生产决策 ✓**：纯仪器 + 度量 ✓（诊断恒算 ✓，成本与既有帧分解块同级 ✓）。

### 17.24 残留报错权收归 z_lower（2026-09-23 ✓，公司机 A-1 落地）

* **动因 ✓**：残留 marker 经后端 TODO 报出（`llvm.zig:5220–5226`，文案自认 “the z pass left it behind”）
  ⇒ 归因误导 ✗。裁定 ✓：后端臂只做**防错码兜底** ✓，报错权归 pass ✓（Sema 式报告，至少不转交 codegen ✓）。
* **形态 ✓**：`zLowerFnBody` 终点统一检查（复用 `countZMarkers` 口径 = 后端 7 臂 ✓，`z_label/br/condbr`
  在外 ✓）：干净编译 ⇒ Sema error（函数级 src，`z pass could not lower {kind}` ✓，上游简洁风 ✓，
  走标准 AnalysisFail 通道 ✓）；已有错误 ⇒ `log.err` 一行（`zcu.failed_analysis` + transitive 双表可查 ✓，
  保 double-report 决策 ✓，release 可见 ✓）。后端 7 臂角色不变 ✓，文案另笔改同词镜像（见下 §17.25 ✓）。
* **关键修正 ✓（实测逼出 ✗→✓）**：初版“表内有即报”在合法输入上误开火（`pass=4/reject=497` ✗）⇒
  成功 lowering 会留**不可达 marker 孤儿**（后端走不到 ✓，故基线绿 ✓）⇒ 检查加 `claimed` 门 ✓
  （`lowered_leaf/comp/actor` 任一认领即免检 ✓；`assertLowered` 已保可达洁净 ✓；decline-all 回滚原状，
  此时表内 = 可达 ✓；plain 路径无孤儿（原地展开 ✓），沿旧语义 ✓）。
* **证据 ✓**：注水强制开火 ⇒ `ubsan_rt.zig:161:9: error: z pass could not lower z_call` ✓（格式/src/通道 ✓）；
  门限注水（`claimed=false`）⇒ 同式复现 ✓（门活 ✓）；抑制复证（rej-zcall-arg-void ✓）⇒ 首错不变 +
  第二行换新文案 ✓ + `error(z_lower): marker residue…` 一行 ✓；耦合守卫曾 loud 熄火一次错误注法 ✓
  （`+1` 造“有数无 tag” ⇒ `gateFail` 精准点名 ✓，注水撤净指纹回原 ✓）。
* **水线 ✓**：单测 63/63 ✓、三档 501/501×3 ✓、reject 49/49 十门 ✓（annotation OK ✓、cited=8 ✓、
  审计门 857 ✓）、矩阵 156/156 ✓。
* **log 级别 ✓**：residue（1147）→ `log.err` ✓（release 可见，与 5012 同据 ✓）；rollback 三处 + skip 三处
  保持 debug ✓（用户拍板 ✓：前者或被后路恢复，后者是逐步骤面包屑，终点 err 指引 `--debug-log` ✓）。

### 17.25 后端兜底改名：`todo` → `zMarkerResidue`（2026-09-23 ✓，公司机）

* **动因 ✓**：残留走到 codegen 时报 `TODO (LLVM): …` ⇒ 把“pass 未展开”说成“后端未实现” ✗。但共享
  `todo()` 另有 8 处真 NYI（asm 约束 ×5、saturating float ×3 ✓）⇒ 不改旧函数，7 臂改调新函数 ✓。
* **形态 ✓**：`FuncGen::zMarkerResidue(tag)`（NavGen 层零新增 ✓），7 臂各缩为一词 ✓；文案
  `{kind} was not lowered by the z pass (usually a consequence of an earlier error)` ✓，与 pass 报错
  （`z pass could not lower {kind}`）同词镜像 ✓；C 后端 `unreachable` 臂不管（LLVM-only ✓）。
* **同步 ✓**：`rej-zcall-arg-void.zig` 头注 prose 换新词（注解行不动 ✓）；dated 文档一律不动 ✓。
* **验证 ✓**：实测渲染 `rej-zcall-arg-void.zig:16:5: error: z_call was not lowered by the z pass (…)` ✓；
  reject 49/49 ✓（注解门首错稳定 ✓）；Debug 501/501 ✓；单测 63/63 ✓。

### 17.26 终点报错带 decline 原因（2026-09-24 ✓，公司机通宵）

* **动因 ✓**：终点报错只说 kind 不说 why ✗；`decline step=` 面包屑纯文本、debug 级、release 不可见 ✗。
* **形态 ✓**：`DeclineReason = union(enum)`（`survey: CfgSurvey.Reason` 保 8 档明细 ✓，
  `plan_audit: []const u8` 保审计原串 ✓，皆静态生命期 ✓；余下 `emit/spawn/drive_shape` ✓）+
  `declineMark` 首因 sticky（`mark()` 前例 ✓）。**只标漏斗边界** ✓：expand 两循环出口（`skipped` 非空才标 ✓）、
  `lowerBody` 默认兜底（细因先标则让路 ✓）、`emitPlan` 内 survey/audit 两处、assert 回滚两处；**叶子站点零触碰** ✓。
  槽是函数期 transient（`zLowerFnBody` 局部 ✓，不进 `ZFnRecord` ✓，零驻留内存、零 port 面 ✓）。
* **文案 ✓**：survey ⇒ `could not lower z_yield (fits_block)`（括号档 ✓）；plan_audit ⇒ `: 原串` ✓；
  其余 ⇒ `: 类名` ✓；无标 ⇒ `: unknown`（禁 `gateFail` ✓：未标路径也须是温和报错，不能 ICE 用户输入 ✓）。
  抑制行同步加 `decline=/detail=`（err 级 ✓，无门文本依赖 ✓，已核工具链无匹配 ✓）。
* **证据 ✓**：语料普查 `spawn_shape×18` + `emit_shape×2`（漏斗活 ✓）；survey 注水（`complete=false` +
  `reason=.fits_block`）⇒ 新鲜路径 `basic-return.zig:8:1: error: … (fits_block)` ✓；`drive`/`plan_audit`
  漏斗为已复核未语料证（干净输入无生产者 ✓，属构造性不可达）—— 如实记 ✓。另：首建曾误对值用 `.*`
  （`decline.*`）⇒ 构建期类型错拦下 ✓（ast-check 过而构建挂，复核纪律有效 ✓）。
* **水线 ✓**：单测 63/63 ✓、三档 501/501×3 ✓、reject 49/49 十门 ✓（注解 OK ✓、cited=8 ✓、审计门 857 ✓）、
  矩阵 156/156 ✓。

### 17.27 field-range 探针：覆盖成立，不必立项（2026-09-24 ✓，公司机通宵）

* **判定 ✓（下钻成立）**：data 载荷经反射 `memberOperands` 穷尽 ✓（`Air.Inst.Data` 无 union 成员 ✓，
  `InferredAlloc` 系无 Ref 字段 ✓，顶层非 Ref 即标量 ✓）；extra 区间已知 tag 全解码 ✓（`aggregate_init`
  元素 ✓、`call` 参数 ✓、Bin 对 ✓、`assembly` ✓、`z_spawn` 四槽 ✓、`visitStationArgs` ✓）；未知一律
  abstain → decline ✓（`else => ok=false` ✓）。针孔只读 data 窗 ✓（`28a327f1` 限定 ✓），extra 盲区由走查 covering ✓。
* **跳过集逐项有主 ✓**：容器体 ⇒ survey + `assertEmitOrder`（发射期逐指令走查 ✓）；`z_*` ⇒ 上条覆盖 ✓；
  `br` 解码 operand（`block_inst` 是 Index ✓）；`repeat.loop_inst` 是 Index（printer `%N` 只是表象 ✓）。
* **仪器红绿 ✓**：差分审计历史已全（红 96 miss ✓，绿 55,891 指令 0 miss ✓，引文备查 ✓）；今晚补针孔红 ✓
  （否认 `struct_field_ptr_index_0` ⇒ `operand walk missed … word=4` ×2 ✓＋优雅 decline ✓＋新原因仪器新鲜路径
  `emit_shape` 首秀 ✓）；45 渲染静默绿 ✓。
* **负结果（如实记 ✓）**：真机 AIR 几乎无 `aggregate_init`（struct 本地/返回皆走 field store ✓，该臂罕被行使 ✓）；
  `struct_field_val` extra 首字是 field index 非 ref（walk 解码为无害 no-op ✓，一次无效注水已撤 ✓）。
* **定级 ✓**：覆盖成立 ⇒ **field-range 审计不必立项（N）** ✓。可选硬化（待拍板 ✗）：walk 表无锁步门 ✓
  （针窗表有 `cited=8` ✓），上游加 tag 时分组漂移无人拦 ✓。毗邻未展 ✓：survey 整 body 完备性（超出本次范围 ✓）。

### 17.28 try_ptr 走查纠偏（2026-09-24 ✓，公司机走查理解弧线）

* **动因 ✓**：走查表三方比对（我方 `visit`/`extra` × 上游 Liveness × 文档）逼出五源矛盾：文档 `ty_pl` +
  `TryPtr{ptr: Ref}` ✓、Liveness 取 `extra.ptr` ✓、我方 survey 两处已用 `ty_pl` ✓，唯 `visit:1791` 按 `pl_op`
  走（word0 = 类型索引 ✗）+ `extra:1675` 以“No Ref extra”跳过（含 Ref 的 `ptr` ✗）。B 类静默漏读候选 ✓
  （真凶永不走查 + 假凶已报 + 扫描 extra 盲 ✓）；语料零命中（仓库史上首次 try_ptr+markers 编译即 panic ✓）。
* **形态 ✓**（`z_lower.zig` 七处）：`visit` 改道 `extra(ty_pl)`（成员无 Ref，直透 ✓）；`extra` 加 TryPtr 解码
  （走首槽 `ptr`，尾 body 系 index 表跳过，仿 `struct_field_ptr` 臂 ✓）；survey/`assertChildren`/`surveyBodyMembers`
  改名 `ty_pl`（共享 `try_body` 槽按 owner tag 分派 + `gateFail` 兜陌生人 ✓，`firstResidueTag` 前例 ✓）；
  `lowerTries` 旗标指针操作数改 `is_non_err_ptr`（与下行 payload 的 `_ptr` 选择镜像 ✓，上游同布尔契约 ✓）。
* **证据 ✓**：修前探针 panic（survey `walkBody:2567`，后 `surveyBodyMembers:1289` 剥洋葱式再现 ✓）；修后三形
  干净编译 + 运行正确（param 上取址 `42` ✓、local 拷贝 `42` ✓、plain param + 无关 local `99` ✓）；回归测试
  `tests/try-ptr-cross-yield.zig`（运行时操作数限定 ✓）。单测 63/63 ✓、三档 502/502 ✓、reject 49/49 十门 ✓。
* **诚实记录 ✗**：①首版探针 `const x = 42` comptime 折叠、无 try_ptr，是**空转绿**（自缴 ✓；回归测试已换运行时形 ✓）；
  ②门输出 `arms 125→124` 系 `try_body` 槽名幻影出表（`arms.get` 只查文档 tag， verdict 无影响 ✓）；
  ③`switch_dispatch` 本次不动（else-decline 保守安全 + 注释过期，门钉 decline-accepted，另案 ✓）。

### 17.29 走查锁步门（2026-09-24 ✓，第十一门）

* **动因 ✓**：try_ptr 修完，walk 表仍是本树唯一无锁步的正确性表（§17.27 可选硬化项 ✓）；探针 v1
  的五个解析坑（window-bleed 12 行、`@"try"` 引号 Tag 截断、单行 unreachable 误判嵌套 switch、
  `inline` 头丢 tag、`inst.data` 非常规读法）证明固定窗口解析不可信 ⇒ 门必须 brace-matched ✓。
* **形态 ✓**（`work/tools/check-walk-lockstep.py`，三检查，无代号）：`member_agreement`（visit 成员 ==
  Liveness 成员 217 tags；`z_*` 须 upstream unreachable，否则红 ✓）；`extra_agreement`（定长 struct 锁 Ref
  偏移双向：Bin/VectorCmp/StructField/UnionInit/TryPtr/FieldParentPtr/Cmpxchg/AtomicRmw；trailing 约定
  注册 + 引用：Call/aggregate/assembly/shuffle；`z_resume/z_cancel` fork 行 ✓）；`skip_zero_ref`（skip 臂
  零 `walker.` 调用 + upstream 零操作数 + 零 Ref extra；abstain 精确 5 枚：switch_dispatch 故意 decline +
  wasm/work 4 枚 upstream-empty ✓）。T1a 充分性：memberOperands 反射超集 + ty over-read 唯一已知 ✓
  （门内注记，非默认假设 ✓）。
* **证据 ✓**：本树 `walk lockstep OK: tags=222 visit=217 live=222 extra_rows=33 abstain=5` ✓；五故障
  自证全红且指名（F1 try_ptr 改回 pl_op、F2 union_init 偏移、F3 CondBr 加 Ref、F4 新 tag、F5 z_call
  出 unreachable ✓，开关非空 ✓）；reject 十一门 rc=0 ✓。
* **诚实记录 ✗**：trailing 四行是存在级 pin（不断言算术，残差另案 ✓）；门输出 arms 124 的槽名幻影
  与本门无关（既有门 cosmetic，既注 ✓）。

### 17.30 AST 门三处正则迁移（2026-09-24 ✓，公司机）

* **动因 ✓**：交接档列的三处手写源码解析（`parse_tag_docs` / `parse_tag_universe` / `parse_struct_fields` ✓）
  是门里最后的行窗口 + brace 匹配 ⇒ 迁移到已有 AST 索引 ✓。**动手前先撞出工具缺陷 ✓**：
  `documentationText` 反向扫 doc 块时逐行覆写 `last` ⇒ 多行 doc 塌成首行 ✓，`is_null` 的
  “Uses the `un_op` field.”（第 3 行 ✓）丢失 ⇒ 若不先修，`narrow` 35 → 11 ✓ 而门只会“变绿地变弱” ✓。
* **形态 ✓**：`zig_source_ast_index.zig` 记块尾只记首次（+ 单测钉住多行块 ✓）；client 增
  `find_container()`（名 + kind 唯一命中 ✓，缺失/歧义均响亮 ✓）与 `fields_for_container()`
  （`field_start`/`field_count` 窗口须全属本容器 ✓），并把 `containers`/`fields` 纳入数组校验 ✓；
  新事实模块 `air_source_facts.py` 供两门共用（`air_tag_docs` ✓ / `air_struct_fields` ✓ /
  `tag_name` 去引号 ✓）；两门删净 `USES_RE`/`TAG_LINE_RE`/`parse_tag_docs`/`parse_tag_universe`/
  `parse_struct_fields`/`brace_end`/`strip_noise` ✓；air 门补两路路径注入口（walk 门先例 ✓，注入用 ✓）。
* **证据 ✓**：**差分 Δ0** ✓（退役行窗口读法 vs AST 事实：222/222 tag 键集相等 ✓、成员归属 0 分歧 ✓）；
  五故障逐条指名——I1 退回 doc 塌缩 ⇒ 单测红 + air 门红并点名 `is_null`/`alloc`/`repeat` 等 ✓；
  I2 改一句文档成员 ⇒ `is_null: override says un_op, Air.zig documents pl_op` ✓；I3 `TryPtr.ptr` 去 Ref ⇒
  `TryPtr: Air.zig Ref offsets [], table says [0]` ✓；I4 复制第二份 `Tag` enum ⇒ 两门同声
  `expected one container named Tag (enum), found 2` ✓；I5 记录级注入（错属/超长窗口）⇒ client 两次响亮 ✓。
  读数逐项不变 ✓（`tags=222 narrow=35 overrides=35 cited=8 arms=195` ✓、
  `visit=217 live=222 extra_rows=33 abstain=5` ✓）；`zig test` 6/6 ✓；静态门 + reject 49/49 十一门 rc=0 ✓。
* **诚实记录 ✗**：① 引号 tag（`@"try"` / `@"z_call"` ✓）旧窗口法看不见，事实层去引号后，air 门那条
  “walk 解析出的 key 不是 Air.Inst.Tag” 才真正有效（本次它先误报后被证实 ✓）；② 新增两个路径参数只为
  故障注入（walk 门同形 ✓，非死能力：I2/I3/I4 均经它证明 ✓）；③ 余下正则（`OVERRIDE_RE` /
  `DATAS_MEMBER_RE` / `MEMBER_READ_RE` / `EXTRA_DATA_RE` ✓）是 policy 读取而非源码结构，留在原地，
  等 expression facts 弧再动 ✓；④ 交接档步 4（CLI JSON golden fixture）未做（未排期 ✓）。

### 17.31 expression facts：两门去正则（2026-09-24 ✓，公司机）

* **动因 ✓**：§17.30 迁完三处后，门里还剩 11 条正则读源码（成员读 ×2、extra 偏移 ×2、skip ×2、helper ×2、
  operands-empty ×2、extra struct ×1、override 行 ×1）⇒ 交接档步 5 的 expression facts 弧 ✓。**真隐患 ✓**：
  正则跑在**含注释的原文**上 ⇒ 注释里写一行 `items[payload + 9]` 就会伪造偏移（实测：旧门对同一份副本
  **红** `walks [0, 9]`，新门**绿** ✓，见 I6）。
* **形态 ✓**（`zig_source_ast_facts.zig`，9 单测 ✓）：事实只带 span，文本由门侧从源码解析 ✓；四种 kind——
  `member`（`receiver.name` + receiver run + 左邻 token ✓）、`index`（顶层 `+` 操作数链 + `is_slice` ✓）、
  `call`（callee + 顶层 `,` 参数 ✓）、`struct_literal`（设计符名 + 赋值 value ✓，值覆盖点名 `.add` /
  `.@"try"` 两 token 形 ✓）。**走 token 而非字符、也不建第二个 parser ✓**：Ast 已词法化 ⇒ 注释/字符串
  永不入事实（有单测钉 ✓）。CLI schema 升 2 ✓（client 校验 kind 白名单 + struct 字面量 parts/values
  等长 ✓）；查询层 `source_expr_facts.py`（span 二分 + 按 kind/receiver/callee 取事实 ✓）。
* **门侧迁移 ✓**：walk 门**零正则**（成员读按 receiver 集合 ✓、helper 按 callee 名 + `UNRESOLVED` 响亮 ✓、
  operands-empty 按参数文本 ✓、extra struct 由 `extraData(Air.X,…)` 调用事实 + `=> Air.X` case target
  合成 ✓、extra 偏移按 `items` 事实的操作数链 ✓（新增“pinned 行读到未描述链”红 ✓）、skip = 无 walker
  调用事实 + `.{ .ok = true, .found = false }` 字面量事实 ✓、else 弃权同理 ✓）；air 门只余一条
  `STRING_LITERAL_RE`（解字符串字面量 token，非结构解析 ✓）+ writer 注释按**行计数**对齐行数 ✓。
* **证据 ✓**：**逐 tag 中间量对拍**（旧门 HEAD 插桩 vs 新门 ✓）——`live` 222/0 差异 ✓、`extra` 38/0 差异 ✓、
  `visit` 217 tag 中 27 处差异全为 `member: None → 真实成员名` ✓（旧值是 `memberOperands` 正则代理，已被
  `datas` 集合覆盖 ⇒ **判定零影响**，两门读数逐项相同 ✓）。**九故障逐条指名 ✓**：I6 注释免疫（新绿/旧红 ✓）、
  I7 偏移漂移 `union_init … walks [2], pins [1]` ✓、I8 skip 字面量缺 `found` ✓、I9 **try_ptr 类成员漂移**
  `visit reads pl_op, liveness reads ty_pl` ✓、I10 pinned 行读 `items[payload + k]` ✓、I11 struct 字面量
  值事实退化 ⇒ skip 分类塌 ✓、I12 上游 helper 改名 ⇒ `UNRESOLVED:analyzeInstCondBrV2` ✓、I13 cited 行丢
  `writer:` ⇒ `8 rows, 7 carry` ✓、I14 override 行缺 `.member` ⇒ `designs ['tag']` ✓；注水全部注在**副本**上，
  真实树零改动（`git status` 复核 ✓）。`zig test` 6/6 + 9/9 ✓；静态门 + reject 49/49 十一门 rc=0 ✓。
* **诚实记录 ✗**：① 事实是**词法**层（call 事实对函数签名同样成立 ✓，由门按 span 过滤 ✓），不是表达式树 ✓；
  ② `visit.member` 由“代理字段”变“真实读”，27 个 tag 的值变但判定不变（已量 ✓）；③ 括号配对/深度计数是
  事实层里唯一的“小解析”（已由单测覆盖：嵌套、类型空括号、字符串内括号、切片、字面量 ✓）；④ `unreachable`
  判定仍是**精确等值**文本比较（全等不可被模式骗 ✓，brace 臂自带嵌套 switch 不会误配 ✓）。

### 17.32 trailing arithmetic pin（2026-09-24 ✓，公司机，弧收口）

* **动因 ✓**：§17.29 立的四条 trailing 行（Call / aggregate / assembly / shuffle ✓）当时只钉“存在 + 带引用
  ✓”，**算术未钉** ⇒ 交接档步 6 弧 ✓。
* **形态 ✓**（walk 门第四检查 `trailing_agreement` ✓）：每条约定一张 pin 行 = **我方链** + **上游每一读者
  的链**（`categorizeOperand` 与 `analyzeInst` **两张平行表都读** ✓；shuffle 的上游是 Air.zig 的
  `unwrapShuffleOne/Two` ✓）+ **计数字**（`payload` / `args_len` / `outputs_len`+`inputs_len` ✓）+
  **长度调用**（`arrayLen`/`arrayLenIp`/`vectorLen` ✓）+ **关系**（共享操作数 ✓、assembly 长度词序
  outputs→inputs ✓、Call 记录只允许 `args_len` 一词 ⇒ `payload+1` 就是 `extra.end` ✓）；pin 行与
  `EXTRA_TABLE` trailing 行**双向闭合**（无 pin 的行 / 无行的 pin 都红 ✓）；链 = 顶层 `+` 操作数拼接 ✓，
  切片尾 `..` 保留（起点词靠 `removesuffix("..")` 匹配 ✓），接收者按**末名 `items`** 认定 ✓
  （`sema.air_extra.items` 与 `a.air.extra.items` 同表 ✓）。
* **证据 ✓**：**七故障逐条指名 ✓**——T1 我方 Call 表走远一词 `payload+2+k` ✓、T2 我方 aggregate 元素
  偏移 `+elem_idx+1` ✓、T3 上游 assembly **长度词序反转** ⇒ `names the lengths ['inputs_len',
  'outputs_len']` ✓、T3b `categorizeOperand` 的 assembly 臂（钉为“零读” ✓）擅自开始读表 ✓、T4 Air.zig
  `unwrapShuffleOne` 操作数走远 ✓、T5 `Air.Call` 多一词 ⇒ `declares ['fun_addr','args_len']` ✓、
  T6 上游 Call 长度取错字段 ✓。**其中 T3/T6 首注无效 ✓ 并逼出真缺口 ✓**：Liveness 有两张平行表，
  原 pin 只读 `analyzeInst` ⇒ 注入落在 `categorizeOperand` 时门**绿** ⇒ 扩为多读者后才红（这正是
  “每条 contract 注水”的收益 ✓）。另有一次**自纠 ✓**：长度词序检查首版收 span 后判 `sorted()` 恒真 ⇒
  T3 假绿 ⇒ 改为按源码顺序比对**词序**后 T3 才红（检查自身也要被证伪 ✓）。副本注水，真实树零改动 ✓。
* **水线 ✓**：`zig test` 6/6 + 9/9 ✓；静态门（Zir 25 字段锁步 ✓、术语锚点 77/0 stale ✓）+ reject 49/49
  **十一门 rc=0** ✓（`walk lockstep OK: tags=222 visit=217 live=222 extra_rows=33 abstain=5` ✓、
  `air data lockstep OK: … arms=195` ✓）。产品源码零改动 ⇒ 不需重建 stage3、不跑三档矩阵 ✓。
* **诚实记录 ✗**：① pin 是**声明式**的：链的期望值写死在门里，注入证明的是“门会因漂移而红”，不是“门自动
  算出正确链”（自动推导需上游 writer 语义，超出工具层 ✓）；② 词元匹配用 `endswith`（`extra.end` 命中
  `end` 类词可能过宽 ⇒ 现表用完整词且逐条注入验过 ✓）；③ `categorizeOperand` 的 assembly 臂钉为
  “零读”是**现状声明**（该臂判 `.complex` ✓），若上游改为读表需在 pin 里显式改（有意的人工闸 ✓）；
  ④ 交接档步 4（CLI JSON golden fixture）仍未做（未排期 ✓）。

### 17.33 CLI JSON golden fixture（2026-09-24 ✓，公司机，交接档步 4 关闭）

* **动因 ✓**：交接档步 4 悬着——client 只校验自己消费的字段 ⇒ **加字段 / 改 span 语义**这类仍是合法
  JSON 的 schema 漂移，两个锁步门都不会响 ⇒ 工具输出形状无人钉。
* **形态 ✓**：① CLI 拆出可测缝 `emitBatch(allocator, out, diagnostics, inputs)`，输入是
  `Input{path, source}` ⇒ 测试喂内存源码、不依赖树位置；诊断改走 `*std.Io.Writer`（原 `std.debug.print`
  写死 stderr，测试抓不到）✓。② fixture 走 `@embedFile`：`testdata/zig-source-ast-golden-input.zig`
  （**一个文件走遍每个字段** ✓）+ `-second.zig`（无函数无容器的空壳，钉“空列表而非跳过”✓）+
  `zig-source-ast-golden.json`（13.2 KB **逐字节** ✓）。③ fixture 钉死 **Zig 版本**（`GoldenZigVersion`
  = 0.15.2，不符先响再红 ✓）。④ 刷新路径 `ZIG_SOURCE_AST_ACCEPT_GOLDEN=1` + **只 openDir 不 makePath**
  （跑错目录响，不留野树 ✓）。⑤ 接进 reject 套件为**第十二门**（`run-zig-source-ast.sh test` ⇒ 走同一
  版本闸 ✓）：注释里写明“client 只查自己消费的字段，fixture 才是形状的钉”。
* **证据 ✓**：fixture 覆盖实测 = functions 4（`busyCount.parent=2` ✓）、switches 3（**嵌套 switch
  `parent=1`** ✓）、cases 6（`is_inline` 真假兼有 ✓、引号标签 `.@"try"` ✓）、containers 3（`enum`/
  `struct` 两种 kind ✓）、fields 4（**多行 doc 全文** ✓、`documentation:null` ✓）、token_facts 53
  （**四种 kind 齐** ✓、slice 1 ✓、多段 `+` 链 8 ✓、struct literal values 1 ✓）、空 base 29 ✓。
  **五条注水逐条承重 ✓**：C1 抽掉 `is_slice` 字段 ⇒ 红 ✓；C2 可选文本 null 改 `""` ⇒ 红 ✓；C3 fixture
  自己陈旧（少一字段）⇒ 红 ✓（证明是逐字节真比，不是“非空即过”✓）；C4 批次未解析完先写字节 ⇒
  “no JSON at all” 报 `expected 0, found 13` ✓；C5 谎报版本 ⇒ 先打一行再红 ✓。副本注水、真实树零改动 ✓。
* **副产物 ✓**：fixture 逼出**一处知识错误**——我原以为 Zig 有嵌套 fn 声明、拿它写 fixture，结果**解析器
  直接拒**（system `ast-check` 与 stage3 同拒）⇒ Zig 无块内 fn 声明；改用“函数体内声明 struct、其成员
  fn” ✓，顺带把 `FunctionFact.parent` 从“恒 null 的死字段”变成**可达且被钉**（`busyCount.parent=2` ✓）。
  另记：enum 成员的 `type_text` 拿到的是**值表达式**（`free,` ⇒ `"free"`，Zig 复用 `type_expr` 槽 ✓），
  fixture 照实钉住，不“修正”。
* **水线 ✓**：`run-zig-source-ast.sh test` **14/14**（CLI 2 + ast 3 + index 3 + facts 6，一次调用传递覆盖
  四文件 ✓）；两门读数不变（walk 222/217/222/33/5 ✓、air 222/35/35/8/195 ✓）；术语锚点 77/0 ✓；
  reject 49/49 **十二门 rc=0** ✓。产品源码零改动 ⇒ 不重建 stage3、不跑三档 ✓。
* **诚实记录 ✗**：① 逐字节 fixture 对**任何**改动都红，包括无害的键序调整 ⇒ 刷新要过一遍 review
  （注释已指路 `python3 -m json.tool`）；② fixture 钉的是 **0.15.2 一个版本**的 span，换版本必须重生成
  （版本闸先响，不静默）；③ `testdata/*.zig` 是**解析用**输入，不参与编译与 source 指纹（不触发重建 ✓）；
  ④ 刷新路径写死仓库根相对目录（`work/tools/testdata`），只对从根运行的调用有效——换来的是
  跑错地方**响**而不是写到别处 ✓；⑤ 门数从十一门变十二门：**历史章节的“十一门”不改**（那是当时的
  事实），当前态以本节为准 ✓。

### 17.34 帧瘦身三候选的实测上界（2026-09-25 ✓，公司机，探针→撤净）

* **动因 ✓**：交接链一直挂着“padding 回收待拍板 ✗”，但**账已漂** ✓——`zpass-final.md` §3.1 与
  `zpass-perf-baseline.md` §2.5 在 2026-09-22 就写明：padding **地板 2.7 B/帧** ✓、自由重排**最多再省
  0.6 B/帧（−4%）** ✓、**帧版式重设计不予采纳** ✓。本节把三候选（C：(类型,对齐) 复用 / 逐边死亡 /
  纯值不发射）的**上界**一次测完，让“要不要做”有硬数。
* **仪器（临时 ✓，已撤净 ✓）**：帧分解块内加一行 `PROBE frame slot: group= size= align=` ✓
  （`z_lower.zig` 单文件 ✓）⇒ 重建 `f3172ddb…` ✓ ⇒ `ZIG_CO_ZFLAGS="--debug-log z_lower"`
  `./work/run-tests.sh` **502/502** ✓ ⇒ 分析 ⇒ **撤净 + 重建回 `aa1ce00e…`** ✓
  （`grep PROBE` = 0 ✓、`git diff` 空 ✓、Debug 502/502 ✓）。
* **自校验 ✓**：探针逐组字节与 census 逐组字节 **0 不匹配**（896 帧 ✓、464 帧带槽 ✓）⇒ 逐槽数据可信。
* **读数（896 帧 / 498 例，基线 `run-tests-0925-001454`）**：内容 **11.9 B/帧** ✓、padding **3.3** ✓、
  实测帧 **15.2** ✓（地板 2.8 ✓、可回收 0.6 ✓，与 §2.5 同量 ✓）。**首次拿到内容按组分**：
  `locals` 3.9（32.6% ✓）> `child` 2.8（23.5% ✓）> `params` 3.0（25.0% ✓）> `spills` 1.2（10.5% ✓）>
  `pc` 1.0（8.4% ✓）。**集中度 ✓**：top 10% 帧占内容 **99.2%** ✓ ⇒ 任何均帧收益都来自少数大帧。
* **上界 ✓（不看活跃区间 ⇒ 乐观上界 ✓）**：同一 `(size, align)` 合槽 ⇒ 组内 `locals` **749 B =
  0.84 B/帧 = 帧字节 5.5%** ✓；`locals`+`spills` 跨组合槽 **1126 B = 1.26 B/帧 = 8.3%** ✓。
  但：**93% 的帧一个字节都省不到** ✓（834/896 ✓）；有 `locals` 的帧里 **221/304 只有单槽** ✓
  （无槽可合 ✓）⇒ 全部上界来自 **83 个多槽帧** ✓，**top 6 帧占上界 47%** ✓
  （`t_stress-big-frame` 116 B/30 槽 ✓、`t_methodchain-wrap-cross` 64 B ✓、`t_stress-wide-frame-80-cross`
  60 B ✓）。
* **不可压的部分（为什么 C 注定是小头）✓**：`pc` 恒 field 0 ✓（1.0 B/帧 ✓）；`params` 48.5% 的帧有、
  进场即**全活** ⇒ 组内**零复用空间** ✓（2663 B 硬底 ✓）；`spills` 已被载体/降级判据压到 1.2 ✓；
  `child` 是**单个 max callee 帧**槽 ✓（272 帧 ✓、中位 8 ✓、max 208 ✓）⇒ 组内无处可合 ✓。
* **结论（拍板材料）✓**：C 三项的天花板是 **5.5% / 8.3%** ✓，且是**不看活跃区间**的乐观值 ⇒
  真实值是其子集、集中于 <100 帧；换来的是“逐槽活跃区间证明 + 槽共享不变量 + 新门”三项成本。
  **建议不做 ✗**（与 §2.5 版式结论同向、但这次是候选本身的上界 ✗）。若将来某帧型成为热点
  （如 `stress-big-frame` 类），单点优化比全局机制便宜 ⇒ 留作**按热点触发**的备选 ✓。
* **诚实记录 ✗**：① 上界**不含活跃区间**（`locals` 与 `spills` 跨组合槽尤其危险：站结果须活到被消费 ✗）；
  ② `align` 取**字段自身自然对齐** ✓，未含“同 `(size, align)` 但类型不同需 bitcast 复核”的成本 ✓；
  ③ 逐槽数据只覆盖 `locals`/`spills`/`child`（`params`/`pc` 组内无复用空间 ⇒ 未插 ✓）；
  ④ 探针**不进仓** ✓，数字靠本节留存 ⇒ 复现需重插（同 §2.5 仪器 A 的纪律 ✓）。

### 17.35 body tag 三方对账（2026-09-25 ✓，公司机，survey 完备性残余关闭）

* **动因 ✓**：survey 整 body 完备性摸底结论 = **今天是完备的、但无闸** ✓。三层已核 ✓：`Slot` 十枚举在
  `surveyBodyMembers` 里**编译期穷尽** ✓；survey 建体（`CfgSurvey.walkBody` 的 tag switch ✓）与发射器的
  `container_tags` **各 10 个且相同** ✓；从上游反推“哪些 handler 读 body”得到的**恰好也是这 10** ✓
  （`repeat`/`switch_dispatch`/`br` 不读 body ✓）。残余缺口 = 上游新增 body-owning tag 时，
  tag-universe 门只逼人加 visit 臂、**不提示还要登记 body 递归** ✓。
* **形态 ✓**：walk 门第五检查 `body_tag_agreement` ✓ —— 上游集合**语义推导**：某 tag 的 liveness 臂
  （或它传递调用到的 helper）**调用 `analyzeBody`** 才算 own body ✓（`unwrapSwitch` 在 Air.zig 里
  不写 `Air.` 前缀 ✓，`records_named` 因此兼收限定/非限定 ✓）；**交叉对账**：同一链上“命名字体长度的
  记录”与“递归进 body”必须一致 ✓（否则报上游形状自相矛盾 ✓）；然后**三方相等** = 上游推导 ∩
  survey 建体 ∩ 发射器 `container_tags` ✓，两侧的缺与多都指名 ✓；派生集有下限 `MIN_BODY_TAGS = 8` ✓
  （空集不能蒙对 ✓）。
* **新事实类 ✓**：顶层 `const x = [_]Air.Inst.Tag{...}` 是 tag 集，**旧事实层读不到** ⇒ 新增第五类
  `array_literal` ✓（判别式 = `[_]` 前缀 ✓：`struct {`/`packed struct(u8) {`/`switch (x) {`/`=> {}` 一律
  不认 ✓，`_` 在 0.15.2 里是 `.identifier` ⇒ 按**文本**判 ✓）。`base` = 类型段、`parts` = 顶层元素 ✓。
  门侧用**声明名精确锚定到字面量首 token** + `base == Air.Inst.Tag` 定位那张表 ✓（读错别的表会响 ✓）。
* **证据 ✓**：推导实测 = 9 个带 body 长度的记录（`Block`/`CondBr`/`DbgInlineBlock`/`SwitchBr`/`Try`/
  `TryPtr`/`UnwrappedSwitch` + 逐 case 的 `Case`/`CaseIterator` ✓）、**10 个 tag** ✓、survey 10 ✓、
  发射器 10 ✓、逐臂两信号一致 ✓。**六条注水逐条承重 ✓**：B1 发射器漏 `dbg_inline_block` ⇒
  `emitter is missing [...]` ✓；B2 survey 漏登记 ⇒ `survey is missing` + `survey claims ['not_a_tag']`
  双红 ✓；B3 发射器多认 `repeat` ⇒ `emitter claims ['repeat']` ✓；B4 上游把 `repeat` 改派给
  `analyzeInstLoop`（**“上游长出容器”**的真实漂移形）⇒ 两侧同时报缺 `repeat` ✓；B5 判别式放宽成
  “任意 identifier 都算前缀”⇒ 单测响亮失败 ✓（`[_]` 判别被推翻时门与单测都会响 ✓）；B6 限定类型
  不再产事实 ⇒ 门**响亮退出** `FAIL: no tag list matches the declaration` ✓（不静默换表 ✓）。
  全部注水在副本或可精确复原处完成 ✓，真实树只含四个目标文件的改动 ✓。
* **Golden 顺带证明自己 ✓**：新事实类让 fixture 里刻意放的 `[_]u8{ 'a', 'b' }` 多出一条事实 ⇒
  golden **当场变红** ✓ ⇒ 刷新后逐项核对 = **只多这一条**（`array_literal`，`base='u8'`，两个元素 ✓），
  **其余字段全等** ✓ ⇒ 这就是 fixture 的价值实证（§17.33 的主张在真实变更上兑现 ✓）。
* **水线 ✓**：`run-zig-source-ast.sh test` **16/16**（+2 新单测 ✓）；walk 门读数不变
  （222/217/222/33/5 ✓）、air 门不变（222/35/35/8/195 ✓）；术语锚点 77/0 ✓；reject 49/49 **十二门
  rc=0** ✓。产品源码零改动 ⇒ 不重建 stage3 ✓。
* **诚实记录 ✗**：① 上游推导认的是“**递归进 body**”这一语义信号，不是“记录里有 body_len” ⇒ 两者
  不一致时报**上游自相矛盾**而非替它选一个 ✓；② `records_named` 的非限定名靠**首字母大写**判定 ✓，
  理论上会收进大写局部名（当前语料零命中 ✓）；③ 传递深度不设上限（只防环 ✓）⇒ 上游若引入多跳 helper
  会自动跟上 ✓，但链很长时读数会变难解释 ✓；④ `Case`/`CaseIterator` 也带 body 长度，是**逐 case 记录**
  而非容器记录 ✓，只参与逐臂对账、不进 tag 集 ✓。

### 17.36 B9 可达性结案：15 处 LLVM 后端 NYI 逐族定性（2026-09-25 ✓，公司机）

* **动因 ✓**：P1 唯一技术缺口 —— 台账 B9 已登记 15 处真 NYI，但两族定性不足（asm 5 处"按代码路径
  判定、未注水" ✓、bitcast 2 处"两次注水被 Sema 拒、未证" ✓）。
* **形态 ✓**：**探针取证、证伪后撤除 ✓** —— 10 个探针（`llvm-nyi-*` ✓）实测 **pass=4 reject=6**
  ✓，verdict 与文件头预期逐条吻合 ✓（含**对照组** ✓：合法 asm 必 PASS ⇒ 五个拒绝可归因于“畸形条目”
  而非“形状本身”✓）；用现成基础设施跑 ✓（`./work/run-probe.sh -j8 llvm-nyi` ✓，keyword 按文件名
  子串过滤 ✓）。**当轮即撤除 ✓**：它们测的是上游 LLVM backend ✗ 非本产品 ✓（z_fn 内的 asm 走
  z-pass 发射器、不进 `airAssembly` ✓，这正是语料 0 命中的原因 ✓），且 forward 套件长期挂 6 个预期
  编译错误 ⇒ 每次全跑都误报为过度严格守卫 ✓ ⇒ 取证完成后**随暂存区清空一并撤除** ✓，触发形状与
  复现坑沉淀进台账 B9 ✓（探针本体留在提交 `d6d91959` ✓）。
* **证据 ✓（asm 五处：可达，但只拒非法约束）✓**：根因 = Sema `zirAsm` **只把约束/名字当字符串存进
  extra、不验证合法性** ✓ ⇒ 非法输入直达 codegen。五处各带最小触发 ✓：输出约束首字符非 `=`/`+`
  （lvalue 侧）✓、结果型输出配 `+` ✓、输出重名 ✓、输入重名（name_map 与输出**共享** ✓）✓、模板
  `%[name]` 引用未知名 ✓。**性质 ✓**：命中即**拒绝非法程序** ✓ ⇒ 属**上游输入验证放晚**的兜底 ✗
  非能力缺口 ✓（上游自己在站点旁注了"应由 Sema 校验" ✓）。
* **证据 ✓（bitcast 两处：不可达）✓**：链条三环全钉 ✓ —— ① 两处均以 `!isByRef(数组)` 为前提 ✓，
  而 `isByRef(array) = hasRuntimeBits` ✓ ⇒ **唯一非 ref 数组是零长度数组** ✓；② 零长度类型无运行期
  位 ⇒ **Sema 折叠掉 bitcast** ✓（AIR 实测 `ret_safe(<@Vector(0, u8), .{}>)`，**无 bitcast 指令** ✓）；
  ③ 有值的向量进不了零长数组 ✓（Sema 报 `@bitCast size mismatch ... has 0 bits but ... has 32
  bits` ✓）。非零长数组**两个方向都实测走 by-ref 路径** ✓（AIR 确有两条 bitcast 指令 ✓、backend 不命中 ✓）。
* **知识修正 ✓（本轮自纠）✓**：① 头两轮注水打在**错误位置**——把 input 写进逗号后的 output 段
  （新语法 input 列表由**第二个冒号**开启 ✓）⇒ 命中的是输出站点 ✗ 误导性"命中" ✓，修正后各归各位 ✓；
  ② 曾误把该现象读成"编译器 bug" ✓，实为**我方语法错** ✓，凭 `--verbose-air` 的
  `[v] out r = (%7)` 一行定位 ✓；③ asm 操作数指向**未被 mutation 的 local** 会被 Sema 拒 ✓，
  scratch 需赋值两次 ✓。
* **水线 ✓**：`run-probe.sh llvm-nyi` **pass=4 reject=6**（与文件头预期逐条吻合 ✓），十例
  `zig ast-check` 全过 ✓；产品源码零改动 ⇒ 未重建 stage3 ✓。**台账 B9 已从"登记"升级为"全族已证"** ✓。
  **收尾 ✓**：探针当轮撤除 ✓，`tests-probe/` 回到“仅 README” 的历史状态 ✓，三处文档引用同步更新 ✓
  （不留悬空指针 ✓）。
* **诚实记录 ✗**：① 5 处 asm 仍是**真 todo**（命中即编译错误）✓，只是它们挡的是非法程序 ⇒ 不必实现
  ✓，但若上游要把它们变成 Sema 期诊断，**行为会变**（错误消息与阶段）✓；② 2 处 bitcast 的"不可达"基于
  `isByRef` 对数组恒等于 `hasRuntimeBits` ✓ —— 若上游将来让某类数组不 by-ref（如零成本大数组）✓，
  两处会**同时变成真缺口** ✓，探针会立刻转红 ✓；③ 探针依赖 stage3 默认走 LLVM 后端 ✓，
  若将来默认后端改变，这 6 个 REJECT 会变 PASS ⇒ **届时需重判** ✓。

### 17.37 userdata 构造钩子：`ztask_traits.init`（2026-09-25 ✓，公司机，规格由用户裁定）

* **动因**：`z_Task` 的 `Waiter` 内嵌自引用链表节点，C++ 靠成员默认初始化器写 `prev = next = this`，
  Zig 的 `.{}` 表达不了——**返回值工厂也不行**（返回时还没有地址）✓ ⇒ 只能在拿到地址之后构造 ✓。
  旧口径的第 4 参（"直接给 userdata 值"）天然做不到这一点，本轮把它整体换成构造钩子。
* **形态**：`@spawn(alloc, f, args, [init_args])` 的第 4 参**永远**只是 `init` 的位置实参元组 ✓。
  `ztask_traits` 声明 `pub fn init(self: *@This(), ...) void` ⇒ pass 在 spawn prologue 里
  `call init(&task.userdata, args...)` ✓，**无 `init` 则不接第 4 参**、头字段走类型默认值 ✓。
  分工照旧：Sema 做全部裁决（签名严格校验 ✓、第 4 参按参数字典序定型 ✓、解包 ✓、
  **并把 init 拉进 codegen 队列** ✓），pass 只用新通用 `appendCall` 组装 ✓（不重读签名 ✓）。
  `Air.ZSpawn` 加 `init_fn` + `init_args_len`（trailing 实参）✓，userdata 槽语义不变（仅无 init 时有意义）✓。
* **证据**：自引用正例 `tests/spawn-userdata-init-selfref.zig` ✓（`prev = next = &node` 隔挂起仍成立 ✓）；
  `.{}` ≡ 省略 `tests/spawn-userdata-init-noargs.zig` ✓；运行期实参转发 + init 内 `self.* = .{ . }` 复用默认值
  `tests/spawn-userdata-init-runtime-args.zig` ✓；无 init 默认值路径 `tests/spawn-userdata-default.zig` ✓（既有钉子，非本轮新增 ✓）。
  七条 reject：`rej-spawn-userdata-init-{required,bad-receiver,returns-value,comptime-param,zero-sized,arity,arg-type}.zig` ✓。
  水线：**三档各 504/504** ✓、单测 63/63 ✓、
  矩阵 156/156 ✓、reject 55/55（annotation 56/56 ✓、guard 0 gap ✓）、**操作数审计 11 次审计 / 902 指令 / 6 pin / 0 分歧** ✓（新 pin = `spawn-userdata-init-runtime-args` ✓，45 指令 ✓，因为那条 call 由 pass 自己发射、套件里无别处会留意走查丢失 ✓）、十二门全 rc=0 ✓、术语 77/0 ✓。
* **水线口径**：Debug / ReleaseFast / ReleaseSmall 各 504/504（`run-tests-0925-154437` / `155230` / `160223`），
  reject 55/55（`run-reject-0925-160455`）✓。
* **诚实记录**：① 第 4 参的 **arity 与元素类型由 marker 先行定型** ✓ ⇒ 写错时先撞上游 tuple/强转诊断
  （`expected at most 1 tuple fields` / `expected type 'u32', found ...`）✓，**Sema 侧的显式 arity 检查因此
  是死代码，已删** ✓（guard 数 33→31 印证 ✓）；② `comptime` 形参会先被 `is_generic` 拦下 ✓ ⇒ 检查顺序
  调整为 comptime 在前，两条消息各打各的场景 ✓；③ 有 `init` 时**字段默认值不再自动生效** ✓ ——
  未写的字段是未初始化内存 ✓，init 内 `self.* = .{ . }` 才是复用默认值的通道 ✓
  （`tests/spawn-userdata-init-runtime-args.zig` 实测钉住 ✓）；④ `init` 里 panic = 启动期直接终止，
  **不走 cancel/drain** ✓；⑤ init 是**普通函数** ⇒ `@task()`/`@yield()` 在其中不可用 ✓；
  ⑥ 本轮**未改** `Air.Inst.Data` ✓，ZSpawn 的 extra 布局由 `air-data-lockstep` 门照看 ✓。

### 17.38 终局钩子 `on_finish`：规格已定，实现待排（2026-09-25）

> **第 1–4 步已落地（2026-09-26）**：签名保持 `on_finish(self: *@This(), task: *@Task())` 不变；
> 落地前遇到的循环已查明是校验代码自身的重入（详见本节末「签名阻点」，其中曾记错的结论已纠正）。

* **规格落点**：`docs/zpass-final.md` §5.1「终态通知契约」（判据级，本段只记实现方案与源码承重）。
* **实现清单**（按依赖顺序）：
  1. ~~**抽共享终局 helper**~~ **已落地（2026-09-25）**：`emitTerminalSequence(sema, pt, writer, tag_ty, seq)`，
     `with_canceling` 区分两条路由。⚠️ 落地时踩到的坑（值得记）：**helper 不得往调用方的 owner-body
     清单里登记指令** —— AIR 的嵌套靠 `Air.Block`/`Air.CondBr` 的 body 列表表达，与指令物理相邻无关；
     终局序列的每条指令都只作为 cond 臂或 block body 可达，只有 `is_yielded_idx`（cond 操作数，
     需祖先作用域）与 `outer_block_idx`（顶层 block）由调用方放进 owner body。误登记会把每条指令
     **二次挂到 owner 顶层**，`airBr` 随即 `blocks.get(..)?` 崩（`add-overflow-cross` 首个撞上）。
     现状（重构前）：**两份独立发射** —— `driveActorInner`（`@resume` + `@cancel` 共用，**带**
     `canceling` 三岔）与 `expandSpawnOne`（首次驱动，**不带**，该路径上 `canceling` 恒 false
     ⇒ 不为此特化）。
     ⚠️ 曾误以为二者已汇聚（grep 到 `driveActorInner` 有两个调用点就下了结论，未核实 spawn 侧）⇒
     教训：**入口覆盖类断言必须逐入口 grep 实际调用**，不能靠推断。helper 抽好后，
     **钩子与“钩子后无 task 访问”自检各只实现一次**（禁止复制两份）。
  2. ~~**Sema 签名校验**~~ **已落地（2026-09-26）**：`getZTaskInfo` 拆出纯推导窄函数 `zGetTaskTypes`
     （身份与体检分离：窄函数只发布 `zcu.z_task_ty`，校验留在全量函数；`zirZTaskTy` 只走窄函数），
     校验逐条：函数 / 两参 / `*@This()` / `*@Task()` / 返回 `void` / 无 `comptime` / 非泛型非变参。
     校验经 `analyzeNavRef` 顺带给钩子 body 排队（普通 fn 不发射指令，重复调用无害）。
     钩子内的挂起由现有门自动拦（钩子是普通 fn，`@yield` 即 `@yield outside z_fn`）。
     覆盖：`tests/spawn-userdata-on-finish.zig` + 7 个 `rej-spawn-userdata-on-finish-*`。
  3. ~~**Air 载荷**~~ **已作废（方案 C）**：不改任何指令格式；pass 从 userdata 类型按名反查钩子，
     intern 一个 `base_addr.nav` 的 `.ptr`（函数值在 AIR 里是声明不是指令，零指令成本）。
  4. ~~**pass 发射**~~ **已落地（2026-09-26）**：`resolveTerminalHook`（按名反查，镜像
     `Sema.lookupInNamespace` 的 pub→priv 两级）+ `appendTerminalHookSlot`（有钩子发 call，
     无钩子发 `dbg_empty_stmt` 占位，两条路由一种形状）；`TerminalSeq` / `DriveDecode` 各带
     `userdata_ty`（decode 时只读派生）。实参组装沿用 `appendCall`（通用，非钩子专用）。
     ⚠️ 落地时踩到的坑（与第 1 步的 body-list 陷阱同族）：**call 的操作数必须与 call 同进被 walk
     的臂** —— codegen 的 `resolveInst` 先查已 lowering 表，miss 才走 `air.value`（非常量即空
     ⇒ 崩）。`userdata field_ptr` 曾悬空在臂外，`spawn-userdata-on-finish` 首个撞上（LLVM
     `airCall` 内 `attempt to use null value`）。修法：slot 回填 1–2 条指令（field_ptr + call，
     或单个占位），调用方按回填长度拼臂。
  5. ~~**pass 自检**~~ **已落地（2026-09-26）**：`assertHookIsLastTouch` 查**臂内执行序**的 slot
     之后（slot 在 buffer 里先于 cancel 检查，执行序才是判据），直接操作数（task 本体 + slot 内
     field_ptr 别名），`std.debug.panic` 拒降。探针验证：临时注入杂散 field_ptr 如约 panic
     （已 revert）。依据是 spec §5.1 判据（钩子之后不再触碰），非引用计数。
  6. ~~**零尺寸放开连带**~~ **已落地（2026-09-26）**：删 Sema 禁令；pass 侧 field_ptr 与 `init`
     call 改无条件发射，仅默认 store 跳零尺寸（`on_finish` 发射本就不在旁路内）；删
     `tests-reject/rej-spawn-userdata-init-zero-sized.zig`；补 `tests/spawn-userdata-zero-size.zig`
     （`@sizeOf` 自锁零尺寸，init/on_finish 各跑一次）。
  7. ~~**同链任务**~~ **已落地（2026-09-26）**：`frame_off: u32` → `alloc_align: u32`（头 24 B
     不变）+ `Task.free`（终态断言 + `rawFree`，`tests/task-free.zig` 以 GPA 零泄漏为 oracle 钉
     done/cancel 双路由）；drive 侧偏移现算 `((S-1)\|(A-1))+1`，实耗 sub+or+add 三条 ALU
     （spec 估两条，or-shape 为避 wrapping 陷阱）；`spawn-align-request` 改读 `alloc_align` 并断言
     “存的 A == 要的 A”。落地时连踩两坑：① view 不得跨 append 持有（文件既有纪律，违反即编译期崩）；
     ② `task_ref` 是指针，取 size 先取 child（否则量到 8，帧错位致挂）。
* **钩子是最后一个动作的源码依据**（判据只写"框架不再访问"，依据记于此）：终局序列以 `outer_block`
  收尾；`expandResumeOne` 把 `driveActorInner` 产物整体 `spliceAtLoc` 到 marker 处后即 `return`
  ⇒ 钩子之后无任何合成指令；`@cancel` 的 gate 读 `canceling` 发生在 drive **之前**。
* **诚实记录**：① 释放内存**允许**但责任在驱动者（钩子后不得再读；`@spawn` 首驱即终态时那个返回值
  同样不可用）⇒ spec 写契约、此处记取舍来源（无引用计数，UAF 只可能来自用户侧读）；
  ② 零尺寸放开会**增加**一条必然发射的 call（此前零尺寸整段跳过）——换取 `less is more`，代价已知。
* **发布口径（用户手动下令，agent 不主动询问）**：tag 名 / 是否发产物 / 版本串说明 / 发布说明 /
  上游关系五项自 2026-09-19 起挂起（清单见 `docs/sessions/2026-09-23-handoff-b-track.md` §4）。
  **前置**：本节 7 步实现完成且全电池绿之前不具备发布条件；用户会在那时手动下令。

#### 17.38.1 签名阻点：`*@Task()` 写在 traits 自身 decl 里必然循环

* **现象**：`ztask_traits.on_finish` 的第二参写 `*@Task()` ⇒ 编译期 `dependency loop detected`；
  位置报在 `on_finish` 声明处。**与 `init` 无关**（只声明 `on_finish` 即复现）。
* **机理**：`@Task()` 要实例化成 `Task(ztask_traits, Result, ResumeArg)`，需要 traits 的
  `Result`/`ResumeArg`；而 `on_finish` 正是 `ztask_traits` 的成员 decl，此刻那两者尚未就绪 ⇒ 自指。
  `init(self: *@This(), ...)` 不引用 traits 的任何 decl，所以一直没事。
  我方的 `@Task()` 走 `zirZTaskTy` → `getZTaskInfo`，是**立即**求值。
* **不是上游限制**（对照实验，编译通过）——上游的惰性解析能处理同样的自引用：
  ```zig
  fn Task(comptime T: type) type {
      const Result = @field(T, "Result");        // 读 traits 的完整信息
      return struct { userdata: T, result: Result };
  }
  const Traits = struct {
      pub const Result = u32;
      pub fn on_finish(self: *@This(), task: *Task(@This())) void { _ = self; _ = task; }
  };
  ```
  差别只在于泛型实例体是惰性的，我们不是。
* **探针矩阵**（各自的最小复现，结论自证）：

  | 形态 | 结果 |
  |---|---|
  | 第二参写 `*anyopaque` | ✅ 走通，签名校验照常生效 |
  | 无第二参（`on_finish(self: *@This())`） | ✅ 走通，签名校验照常生效 |
  | `*@Task()` 写在 traits 的 `const` 别名**且被真正使用** | ✅ 走通 |
  | 函数签名里直接写 `*@Task()` | ❌ 循环 |
  | 函数签名里经 traits 内的别名间接引用 | ❌ 循环 |

* **真因（2026-09-26 纠正：此前曾把校验制造的循环误记为签名固有的）**：循环是校验代码自己
  绕出来的，签名本身无辜 —— 干净编译器 + 同一签名**不循环**（探针 A 在干净基线一次通过）。调用链：
  `getZTaskInfo → analyzeNavRef(on_finish) → 签名里的 @Task() → zirZTaskTy → 重入 getZTaskInfo →
  再次碰 on_finish（类型正在解析栈上）` ⇒ `Sema.ensureNavResolved` 的 `analysis_in_progress.contains`
  报错。深层缺陷：`getZTaskInfo` 无入口缓存（`z_task_ty` 只写不读），每次全量重跑推导 + 校验 ——
  总是走分析，没有获取这一档。
* **解法（已落地）**：身份与体检分离 —— 拆出纯推导窄函数 `zGetTaskTypes`（发布 `z_task_ty`，入口
  fast-path，无校验），`getZTaskInfo` 先调它（publish 严格先于 validate），`zirZTaskTy` 只走窄
  函数。重入的求身份调用命中缓存，不再碰校验。签名保持 `*@Task()` 不变，此前三选一作废。
* **签名位置的意图只是类型身份**：`Func` 的参数槽要填 intern 下标，推导本身省不掉；省掉的是推导
  之外的全部动作（上游泛型能待在签名里，正因它是纯求值 + 记忆化）。
* **已验证并落地的技术前提**：钩子作为函数值在 AIR 里**不是指令**，而是 intern pool 里的一个
  `.ptr` 声明（`base_addr.nav` 指到 nav），pass 侧自己 intern 一个即可（`resolveTerminalHook`）；
  按名查 decl 的原语是 `pub_decls/priv_decls.getKeyAdapted(name, NameAdapter)`
  （`Sema.lookupInNamespace` 同款，含 pub→priv 两级）；body 排队走 Sema 侧 `analyzeNavRef`
 （经 `maybeQueueFuncBodyAnalysis`，普通 fn 不发射指令）。
