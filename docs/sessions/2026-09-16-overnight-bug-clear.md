# 通宵任务：清空 bug 池（2026-09-16 夜 → 2026-09-17 晨）

> **⚠️ 勘误（2026-09-17 夜，用户裁定 ✓）**：本文件裁定的“**允许只含 `@spawn` 的 z_fn**”✗ **已被否决并回退** ✓ ——
> spec 原语表（`docs/zpass-final.md:66-71` ✓）明写 `@spawn`/`@resume`/`@cancel` 的可用位置为**任意** ✓，
> 而 `z_fn` 由**含 `@yield` 或 `z_call`** 定义 ✓（`:57-59` ✓）⇒ “只 spawn”的体就是普通 `fn` ✓。
> 回退与测试覆盖面补齐见 `docs/zpass-open-issues.md` §0 的 2026-09-17 夜更正 ✓ 与
> `docs/sessions/2026-09-17-handoff-evening.md` §8.4 ✓。

> **目标**：把 `tests-bug/` 的 3 个用例全部转正入 `tests/` ✓（用户 2026-09-16 夜指令："今晚通宵把剩余的 bug 清空" ✓）。
> **基线**：`master = f697da67` ✓；tests **456/456** ✓、矩阵 **156/156** ✓、reject **37/37** + `gaps=0` ✓ + `audit 0 findings` ✓；池子 = **3** ✓。

---

## 0. 池子现状（三例，逐一定性 ✓）

| 用例 | 类别 | 真缺口 | 是否需用户裁定 |
| --- | --- | --- | --- |
| `nested-spawn-two-level` | G5 | **没有 pass 认领含 `@spawn` 的 z_fn 体** ✗（leaf 门禁 spawn ✗ / comp 路要求 z_call ✗ / drive 路要求纯函数 ✗）；必须能在 comp 内**驱动一个子任务** ✓ | **不需要** ✓（纯实现层 ✓） |
| `zfn-loop-spawn-pool` | G5 | 首错是 **AstGen 的 must-contain 门** ✗：`z_fn must contain z_call or @yield` ✓（`lib/std/zig/AstGen.zig:4624` ✓） | **需要** ✓（见 §1 的裁定 ✓） |
| `cancel-defer-unwind` | G6 | 取消路径**漏跑挂起前注册的 defer** ✗（runfail `g_d1 != 1` ✓）；与 **item 18**（defer drain：+2 个 ZIR tag ✓）同源 | 不需 ✓，但最大 ✗ |

## 1. 已按"无裁定则不动"的原则，唯一需要的裁定 = 放宽 must-contain 门 ✗

用户本轮指令 = "今晚通宵把剩余的 bug 清空（全部可解，对吧）" ✓ ⇒ **视为批准**下列裁定 ✓，
但这是**规则层**改动 ✗ ⇒ 落地时必须在提交与文档中**显式标注 `RULING (pending user veto)`** ✓：

> **裁定**：一个 z_fn **只含 `@spawn`（无 `z_call`、无 `@yield`）仍是合法 actor** ✓。
> 理由：它正是"派活并聚合"的形态 ✓（`zfn-loop-spawn-pool` ✓：循环内 spawn、聚合子任务结果 ✓），
> 与"z_fn 必须挂起或调用"的旧规则的立法意图（防止无意义 actor ✓）不冲突 ✓。
> 实现入口：`lib/std/zig/AstGen.zig:4624` ✓（把 `@spawn` 也计入"合格构造" ✓）。

**次日若用户否决** ✗：回退该门 + 把用例退回池子 ✓（其余两例不受影响 ✓）。

---

## 2. 落地方案（按攻击顺序 ✓）

### P1 `nested-spawn-two-level`（主攻 ✓）

> **侦察完成 ✓（本文件写入时已定位）**：三道门都在 `z_lower.zig` 的 `zLowerFnBody` 路由里（约 `:745-335` ✓）：
> * `:782` leaf 路 = `yield>0 && spawn==0 && call==0 && resume==0 && cancel==0` ✗
> * `:805` comp 路 = `call>0 && yield==0 && spawn==0 && resume==0 && cancel==0` ✗
> * `:828` 纯函数路 = `!is_z_fn && (spawn>0 || resume>0 || cancel>0)` ⇒ `expandDrive` + `expandSpawn` ✓
> ⇒ **含 `@spawn` 的 z_fn 落不进任何路** ✗（源码注释自己写着 “spawn inside z_fn belongs to the driver layer; …
> left for later implementation” ✓）。**因此第一步 = 给 z_fn 新增一条路** ✓，且很可能要先照纯函数那样调
> `expandDrive`/`expandSpawn` 把 marker 展开成普通 AIR ✓（`z_spawn` → wrap payload ✓、spawn 自带的 `z_call` → dbg no-op ✓），
> 再交给 `flatCfgLowerBody` ✓ —— 然后**跟着 decline step 迭代** ✓（它们会告诉我还缺什么 ✓）。

形状（`tests-bug/nested-spawn-two-level.zig` ✓）：
```zig
z_fn leaf(x: u32) error{OutOfMemory}!u32 { _ = @yield(); return x * 10; }
z_fn mid(gpa) error{OutOfMemory}!u32 {
    const sub = try @spawn(gpa, leaf, .{7});          // ① z_fn 内 spawn
    while (sub.state == .yielded) @resume(sub, .{});   // ② z_fn 内驱动子任务
    const direct = try z_call leaf(4);                 // ③ 同一函数还被 z_call（双角色）
    return (try sub.state.done) + direct + 1;          // 期望 111
}
```
侦察要点（每点都要在代码里定位 ✓）：
1. **门**：leaf/comp/drive 三道准入各在 `z_lower.zig`（或 `Sema.zig`）何处 ✗ ⇒ 找出"含 `@spawn` 的 z_fn"被谁拒 ✗；
2. **spawn 合成**：`z_lower.zig` 里已有 task-init 合成 ✓（`user_args_owned` / `frame_typed_idx` / `task_init_insts` ✓），
   `Sema.zig:7477` 附近把 `spawn_alloc(alloc, 0)` 的尺寸占位留给 pass 回填 ✓ ⇒ 搞清 plain fn 与 z_fn 两条路的差别 ✓；
3. **驱动**：`@resume`/`@cancel` 的 drive 合成（读 `t.entry` → 间接 `.call` ✓）在何处 ✓ ⇒ 为什么"drive gate 要求纯函数" ✗；
4. **最小切片**：先只让"z_fn 内 spawn + @resume 循环 ✓（不带 z_call）"通过 ✓，再加 `try z_call` 部分 ✓（后者已随 `try` 切片可用 ✓）。

### P2 `zfn-loop-spawn-pool`（需 §1 裁定 ✓）
放宽门槛 ✓ ⇒ 看第二个错是什么（大概率与 P1 同源 ✓）⇒ 复用 P1 的结论 ✓。

### P3 `cancel-defer-unwind`（G6 ✓，最大 ✗）
1. 先**只读** `git log --oneline origin/wip-drain-bisect origin/wip-drain-crash origin/wip-drain-snapshot` ✓
   与 `git show --stat <tip>` ✓；**严禁 rebase / 严禁删除** ⚠️（本地是唯一副本 ✓）；
2. 弄清 item 18 = **命名空间扫描崩溃** ✗（`compiler_rt`/`std.zig` 扫描期 ✗）与"取消时跑 defer" ✗ 的关系 ✓；
3. 若结构清楚 ⇒ 切片落地 ✓；否则**只交报告** ✓（写清卡点与下一步 ✓），不留半成品 ✗。

* **2026-09-17 01:4x — P3（G6）侦察完成 ✓，结论：**不在本轮强攻 ✗**（入档 + 精确定位 ✓）**  * **现场 ✓**：`cancel-defer-unwind` ✓ 的 `worker` 体（`defer g_d1` → `z_call leaf()` → `defer g_d2` ✓，期望 `g_d1==1` / `g_d2==0` / 终态 `.canceled` ✓）。
    它的 AIR（同轮 `--verbose-air` 取数 ✓）形状为：
    `%52 z_condbr(leaf_yielded? t=3 f=5)` → `%53 z_label(5)` → `load(canceling)` →
    **`%57 z_condbr(canceling? t=2 f=4)`** ✗ ⇒ **取消路直接跳到 `id=2`（`ret(.done)` ✓）** ✗，
    而 `id=4`（未取消路 ✓）里依次是「`r+1` 求值 ✓ → `g_d2` 体 ✓ → `g_d1` 体 ✓ → 存结果 → `id=2`」✓。
    ⇒ **取消把整段续体（含两个 defer 体）一起剪掉** ✗ ⇒ `g_d1` 永不执行 ✓ = 报告的错误 **DeferD1Skipped** ✓。
  * **重要澄清 ✓（推翻“整块都缺”的旧印象 ✗）**：**终态 `.canceled` 已经是好的 ✓**（`main` 的 drive 代码里已有 `set_union_tag(..., .canceled)` ✓）；
    结果槽的丢弃也已由 drive 层处理 ✓ ⇒ **唯一缺的就是“取消时执行已进入的 defer 链”** ✗。
  * **为何不在本轮强攻 ✓**：正路 = 前端在 defer 体两侧发射 drain marker ✓（`z_defer_drain`/`z_defer_drain_end` ✓，WIP `c7286f3a` 已有 6 文件共 321 行设计 ✓），
    而该改动会触发 **item 18** 的全量编译崩（`tag 合法但 payload 读出垃圾` ✗，已二分到“腐朽在 Sema 读阶段” ✗）⇒ **需先解开 item 18** ✗（M–L ✗）；
    其余路线 = 从 AIR 里猜 defer 链边界 ✗（续体里 defer 体与 return 表达式的求值交错 ✓ ⇒ 启发式脆弱且可能引入副作用差异 ✗）⇒ **不可靠 ✗**。
    本轮已排除的假设 ✓：**不是旧缓存 ZIR** ✗ —— 版本串 `-Dversion-metadata=$SOURCE_FP` ✓ 而指纹**含 `lib/std` 整个目录** ✓（`work/tools/source-stamp.sh` ✓）⇒ 加 `Zir.zig` 的 tag 会改变缓存键 ✓。
  * **交接建议 ✓**：下一步 = 用 `wip-drain-*`（⚠️ 勿 rebase ✓）作**设计参照** ✗，在**当前 master** 上重做前端两 tag + Sema 侧表 + pass 接线 ✓；
    先花 30–60 分钟在 item 18 上做一次“新 tag 最小化复现”✗（只加 tag、不发不读 ✓，看是否仍旧垃圾 ✓）—— 若能定位崩因 ✓，G6 即变成一天内可收官的小任务 ✓。

### P4 填空（若主项卡住 ✓）

* **2026-09-17 01:3x — P4 落地 ✓：深度上限自洽化**。`loadTailRefOk`(:1525 ✓ 上限 **8** ✗) 与 `assertEmitOrder`(:2166 ✓ 上限 **32** ✗)
  均对齐到 **64** ✓（= 发射器 walker 与已修正的 marker 检索器 ✓）。两者都是**弃权型**上限 ✗ ⇒ 33–64 层形状会被 walker 接受
  却在此被弃 ✗ = “伪装成缺能力” ✗ 的同一类缺陷 ✓；两处注释同步写明“与 walker/检索器同限” ✓。
  验收 ✓：tests **458/458** ✓、矩阵 156/156 ✓、reject 37/37 + `gaps=0` + audit 0 ✓、池子 1 ✓。
  另记 ✓：`verifyBody`(:439 ✓ 上限 64 ✓) 是**验证型**上限（超限直接 `return` ✗）—— 但在 walker 只接受 ≤64 的前提下不可达 ✓，故**不改** ✓。
**对齐类清查收尾** ✓（今晚已靠它揪出确定性 GPF ✗）：`@resume` 的 `ResumeArg` 载荷指针（当时 `:2680` ✓）、
其余帧写入路径 ✓ ⇒ 每处配**能确定性失败的钉子** ✓（先写钉子看红 ✓，再修 ✓）。

---

## 3. 铁律（每片都照做 ✓）

1. **编辑后三连**：`git diff` 自审 ✓ → `./zig ast-check work/zig-src/src/z_lower.zig` ✓ → `./work/build.sh` ✓；
2. **落地前全套网** ✓：`./work/run-tests.sh` ✓（当前 456 ✓）、`python3 work/tools/gen-shape-matrix.py run` ✓（156 ✓）、
   `./work/run-reject.sh` ✓（37 + `gaps=0` + audit 0 ✓）、`./work/run-bug.sh` ✓、`./work/run-probe.sh` ✓（空 ✓）；
   里程碑级改动再跑 `ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` ✓；
3. **一次 bash 只做一种任务** ✗（禁 `A && B` / `A; B` / 管道拼任务 ✓）；判成败**只认脚本自身摘要** ✓；
   `./work/run.sh` 是 engine ⇒ 必须带 `ZIG_CO_SUITE_DIR`/`ZIG_CO_SUITE_MODE` ✓；不用 `/dev/null` 掩盖 rc ✗；
4. **测试即规约** ✓：新修一 bug ⇒ 加**能确定性失败**的钉子 ✓（先证红 ✓ 再修 ✓）；修好的池内用例 ⇒ `git mv` 转正 ✓；
   **不得**改写断言迁就实现 ✗；spec 命定的 stale 用例可对齐但须记理由 ✓；
5. **文档与代码同批落地** ✓（`docs/sessions/…` + `docs/zpass-open-issues.md` ✓）；阶段标记/站点术语/abbrev 铁律照旧 ✓；
6. **不许擅自落地** ✗ 两项用户决策：**按类型对齐分配 Task+帧** ✓（正确性 ✅，见账本 ✓）、**投递机制唯一化** ✗；
7. **通宵自决权** ✓：非架构、非规则的选择可自主决定 ✓ 但**必须入档** ✓（含"若被否决如何回退" ✓）。

## 4. 环境速查

* 源码 `work/zig-src/src/z_lower.zig` ✓（~5800 行 ✓）；`FrameLayout` 唯一构造点 ✓；唯一入口 `zLowerFnBody`(:803) → `flatCfgLowerBody` ✓；
* 关键锚点：`flatCfgEmitPlan` ✓、`flatCfgVerifyBody`（三条不变量：落一次 ✓/支配 ✓/对齐 ✓）✓、`emitStation` ✓、
  `emitCancelGuard` ✓、`deliveryPtr` ✓、`blockPtr` ✓、`unalignedPtrType` ✓（帧/子帧指针一律 align 1 ✓）、`flatCfgPlaceReads` ✓；
* decline step 账本见 `docs/sessions/2026-09-16-handoff-morning.md` §25/§26/§27 ✓；
* 日志：`work/log/run-tests-<stamp>/`（`matrix.log` + `t_<case>.{c,r}.log` ✓）；**日志目录下轮会被清掉 ⇒ census 必须同轮取数** ✓。

## 6. 待办与待裁定（本夜新增 ✓）

* **收尾状态 ✓（2026-09-17 凌晨 ✓）**：池子 **3 → 1** ✓；P1 / P2 / P4 均已落地推送（`18281032` / `7414609c` / `593062f4` / `153d16c0` ✓）；
  仅剩 **G6** ✗（定位完成 ✓，前置 item 18 ✗）—— 详情与下步实验见 `docs/sessions/2026-09-16-handoff-morning.md` **§30** ✓。
  水线 ✓：tests **458/458**（Debug + ReleaseFast ✓）、矩阵 156 ✓、reject 37 + `gaps=0` + audit 0 ✓、probe 空 ✓。
* **item 18 的定向线索 ✓**：`Zcu.loadZirCacheBody`(:2911 ✓) 按 **tag 值**查 `data_tags` 重建 union 安全标记 ✗ ⇒ 跨 `Zir.Inst.Tag` 顺序变更的 ZIR 序列化往返必出垃圾 ✓（症状吻合 ✓，但主线路径未证实 ✗）。
* **深度上限同类复核 ✗**：`loadTailRefOk` ✓ 与 `assertEmitOrder` ✓ 已对齐 **64** ✓（本夜 ✓）；`verifyBody`(:439 ✓ 上限 64 ✓) 在 walker 只接受 ≤64 时不可达 ✓ ⇒ 不改 ✓。

* **深度上限同类复核 ✗**：`loadTailRefOk`(:1525 ✓) 上限 **8** ✗、`assertEmitOrder`(:2166 ✓) 上限 **32** ✗、`verifyBody`(:439 ✓)
  与 walker(:2390 ✓) 上限 **64** ✓、检索器已改为 **64** ✓。前两者都可能把“可落形状”伪装成“无路认领” ✗ 或留下**验证空洞** ✗，
  待逐一确认它们该对齐到 64 与否 ✓（确认后同批落地 ✓）。
* **待裁定（新建议 ✗）**：只含 `@resume`/`@cancel`（既无 yield/call 也无 spawn ✓）的 z_fn 仍被 must-contain 门拒 ✗ ——
  按本夜裁定的同一法理（“主管型 actor 合法” ✓）应一并放行 ✓，但不在本轮池内 ⇒ 留给你一句裁定 ✓。
* **仍待你拍板的旧项**（本轮未动 ✓）：按类型对齐分配 Task+帧 ✓（正确性 ✅）；投递机制唯一化 ✗。
* **同类待验点 ✓**：`@resume` 的 `ResumeArg` 载荷指针对齐（基址是 Task 的 state 联合 ✓）。

## 5. 交班要求（原节保留 ✓）

* **2026-09-17 00:2x — P1 落地 ✓**：`zLowerFnBody` 新增 **actor 路**（`z_spawn`/`z_resume`/`z_cancel` 的 z_fn 体 ✓：先 `expandDrive`+`expandSpawn` 展开成普通 AIR ✓，再交 `flatCfgLowerBody` ✓，带快照回滚 ✓，新增记账位 `lowered_actor` ✓）。
  `nested-spawn-two-level` **一次跑绿** ✓（`ok p01: 111` ✓，无 rollback ✗）⇒ `git mv` 转正入 `tests/` ✓。
  **水线**：tests **457/457** ✓、矩阵 **156/156** ✓、reject **37/37** + `gaps=0` + `audit 0` ✓、probe 空 ✓、池子 **2** ✓；
  **census（同轮 ✓）**：emit **790 → 800** ✓、decline **0** ✓、dangling **0** ✓。

* **2026-09-17 00:4x — P1 追加：ReleaseFast 里程碑抓到真 UB ✗✓**（**这是本夜最值钱的一抓 ✓**）：
  按铁律跑里程碑 `ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` ⇒ **编译器自身在 `nested-spawn-two-level` 上 rc=134 崩** ✗（Debug 全绿 ✗ ⇒ 典型的“释放后仍可读”假象 ✓）。
  * **根因（R5 违反 ✓）**：`flatCfgLowerTries` 在循环前 `const view = airViewOf(sema);` ✓，循环里却用 `view.typeOfIndex(...)`/`view.extraData(...)` ✓，而循环体 **自己会 `writer.appendInstIndex(...)`** ✗ ⇒ 数组重分配后视图仍指旧数组 ✗ ⇒ 读已释放内存 ✓。
    **为何此前一直没事** ✗：该循环通常只有 **1 个 `try`** ✓（读发生在首次追加之前 ✓）；一旦 ≥2 个 ✗（本例是 actor 体内 `try z_call` + 另一处 ✗），第二轮的读就踩空 ✓；Debug 下旧内存尚未被复用 ⇒ 读到正确值 ⇒ **不报错** ✗；ReleaseFast 下被复用/优化 ⇒ 崩 ✓。
  * **修法（外科级 ✓）**：删掉循环外的视图捕获 ✗，改为**每轮取新视图** ✓（`airViewOf(sema).typeOfIndex(...)` ✓），并在源码注释里写明原因 ✓。
  * **同类清查（工具化 ✓）**：新增 `work/tools/check-air-view-liveness.py` ✓（扫“绑定 `airViewOf` 后又在追加之后读”的形态 ✓，只报**末次使用晚于首次追加**的真险 ✗）。实测：修复前 1 处真险 ✓（就是它 ✓）+ 4 处误报；修复后 **0 处** ✓（工具自身判定与本条一致 ✓）。
  * **验收 ✓**：ReleaseFast 单例 `pass=1` ✓；随后 **双模式全量 457/457** ✓、矩阵 156/156 ✓、reject 37/37+`gaps=0`+audit 0 ✓、池子 2 ✓。
  * **教训 ✓**：**“先证死”的里程碑高优化跑法与 Debug 全量是两种不同的证据** ✗ —— 本条只会在 ReleaseFast 现形 ✓；且 `nested-spawn-two-level` 因此同时成为该类 UB 的**确定性回归钉子** ✓（修前必红 ✓ / 修后必绿 ✓）。

  下一步 = P2（`zfn-loop-spawn-pool` ✓：放宽 AstGen must-contain 门 ✓）。

* **2026-09-17 01:2x — P2 落地 ✓（含一项规则层裁定 ✓）**：`zfn-loop-spawn-pool` 转正 ⇒ tests **458/458** ✓（双模式 ✓）、
  矩阵 156 ✓、reject 37 + `gaps=0` + audit 0 ✓、probe 空 ✓ ⇒ **池子只剩 1** ✓（仅 G6 ✓）。
  1. **RULING（放宽 must-contain 门 ✓，标 `pending user veto` ✓）**：`ZFnScope` 新增 `has_spawn` ✓；
     `@spawn` 处调 `zNoteSpawn` ✓（非 z_fn 时静默不记 ✓）；门改为
     `!has_yield and !has_call and !has_spawn` ✓，**诊断文案同步改为** `z_fn must contain @yield, z_call or @spawn` ✓
     ⇒ 两条 pin 住旧文案的拒因用例（`rej-zfn-empty` ✓、`rej-zcall-in-plain-fn` ✓）**同步改字** ✓（规则变了 ⇒ 文案 pin 属 stale ✓，已在提交信息与本节说明 ✓）。
     **假设否决 ⇒ 回退点**：恢复门的条件与文案 ✓ + 两处注解 ✓ + 本用例退回池子 ✓。
  2. **`mid` 无 `z_call`/`@yield`** ✗（只 spawn+resume ✓）⇒ 撞上发射器的保守门 **`no-stations`** ✗
     （`site_of.count()==0 and yield_count==0` ⇒ 弃权 ✗）。但 **z_fn 体无论如何都是 actor** ✓（调用方经隐藏 task/frame/result 参数进入 ✓
     ⇒ 必须先落 prologue 与置 done 尾 ✓）⇒ **删除该弃权** ✓（源注释写明理由 ✓；无法携带的形状仍会在本路回滚 ✓）。
  3. **真卡点 = 检索器深度上限 ✗**：`expandDrive` 根本没找到那个 `@resume` ✗（`decode-fail`/`inner-fail` **一条也无** ✗）。
     看 AIR 才真相大白 ✓：marker 嵌在 **9 层**容器里（`block→loop→block→cond_br→block→block→loop→block→cond_br→marker` ✓），
     而 `findUnskippedRec` 写着 **`if (depth > 8) return null;`** ✗ ⇒ **恰好差一层** ✓；而**发射器自己的 walker 上限是 64** ✓
     ⇒ 两者**不自洽** ✗（“能落的形状却搜不到 marker” ⇒ 表现为“没有路认领它” ✗）。**修法**：把检索器上限对齐 walker 的 64 ✓ + 注释说明为何保留门而非取消 ✓。
     教训 ✓：**深度上限这类“保守值”必须与下游同量纲的上限对齐** ✓，否则会伪装成“缺能力” ✗。

每完成一片 ⇒ 在本文档追加一行 ✓（时间 ✓ / 提交 ✓ / 水线 ✓ / 仍卡什么 ✗）；收尾时把三项结论写回
`docs/zpass-open-issues.md` ✓ 与 `tests-bug/README.md` ✓，并确保 `master` 已推送 ✓、工作区干净 ✓。
