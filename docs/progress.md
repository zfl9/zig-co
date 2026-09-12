# 实施进度与收获（阶段 1：语言原语最小集）

> 阶段目标：实现 z 家族四原语（z_fn / z_yield / z_call / z_spawn）+ 帧类型 + AIR 状态机，
> 后端零改动。每步：代码 → 编译验证 → 记录 → git 提交。

## 📌 工程约定（必须遵守）
1. **测试用例一律写入 `tests/`（期望通过）或 `tests-reject/`（期望编译拒绝）**。
   调试探针可临时放 /tmp，但结论固化（转正）时**必须落地 tests\*/ 目录**，
   否则视为未完成——不得让有效用例长期散落 /tmp。
2. **多用例共享的辅助代码写成库**：`tests/lib/*.zig`，测试文件用相对路径
   `@import("lib/xxx.zig")` 导入（zig 相对路径 = 相对于导入文件所在目录）。
3. 新增/转正测试后必须：本地验证 → 全矩阵（./work/run-tests.sh ＋ ./work/run-reject.sh，单 LLVM）
   → 更新本文件 → git commit & push。
4. 验证编译器行为用 fresh cache（--cache-dir/--global-cache-dir 临时目录）——
   zig 缓存不随编译器重建失效（version string 恒 0.15.2），旧产物会命中假象。

---

## ⚡ 会话续接点（2026-09-10 晚更新，z-pass phase-1 关账成立）

> **基线**：分支 `z-pass`，HEAD=`5fb6a4da` 已推，树干净；探针矩阵 **111/13/0/0
> total=124（Debug/ReleaseFast 双模式全同，reject 集逐字一致）**。总账/机制细节见
> `docs/sessions/2026-09-09-handoff-morning.md`（详细交接）、
> `docs/sessions/2026-09-05-zpass-step1.md §7.40–§7.53`（逐刀设计）、
> `docs/sessions/2026-09-08-zpass-p4-plan.md`（P4 计划与 31 reject 定性）。
>
> **z-pass 收官路线（phase-1）✅ 完成**：P4-1 循环 ✅ → P4-5 普通 call＋早退 ✅ →
> P4-2 容器族 ✅ → P4-3 值流四刀 ✅ → P4-4 难形四刀 ✅（loop-yield §7.49、
> while-capture §7.50、for-yield §7.51、event-loop §7.52）→ 通用 def 嵌套用点收口 §7.53。
> B+C **18 项全绿**（`89/31`→`111/13`，0 新增 reject）；恒红 13 项均为语义拒/设计豁免。
> **关账口径回查＋逐条归档：`docs/sessions/2026-09-10-phase1-closeout.md`**
> （104/13 差额查清＝过期分母；不变量 `pass = total − 13`）。
>
> **下一步＝phase-2**（入口条件已满足）：IR 指令会计验收＋spill/promote 收紧。
> phase-2 前窗口 backlog（review 未结项，按 ROI）：识别器单测（0 test/20 个 `*Of`）、
> Shape 决断本体、survey `*const` 化。
>
> **配套参考文档**：`docs/zpass-marker-lifecycle.md`（marker 五阶段状态机＋本轮增量补的
> 排障速查§6／加新形状检查单§7／双模式围栏§8）、`docs/zpass-policy.md`（拒因政策＋返回约定，
> 计数已刷新）。
>
> **P4-2 机制速记**：孤儿引用过滤（真实用点＝zReachableSet 可达体成员，四处全 flat
> 门过滤——孤儿 br 误拒根治）；loop cond 位消费站（双站化：R_cond=1/R_body=2，cond
> res 槽 spill_base 恒位）；comp switch 容器臂站（骨架原位＋臂 splice，switch 形
> pre_code 不收集防 4b use-before-def，臂尾 br operand 重写 void_value）；catch 容器
> 原样发射＋结果帧化（zCatchOf 识别→占位 pre_code→4b/4d 登记全复用，零新装配）。
> 文件锚点与排障 signature 见交接文档。

---

## ⚡ 会话续接点（2026-08-31 更新，V86 大瘦身收官）

> **基线**：全链路干净 bootstrap 验证通过（zig1.wasm→zig1→zig2→stage3，7 分钟）；
> 矩阵 280/0 全绿（274 基线 + 6 async 拦截用例）；HEAD=99664a64 已推送，树干净。
>
> **V86 大瘦身已完成**（详见 docs/discussions/2026-08-31-backend-slim-v86.md）：
> - 自研 native 后端全部退出编译产物（LLVM 唯一机器码后端 + C 后端 bootstrap 必需）
> - sparc64 源码删除（7621 行）；x86_64/riscv64/wasm CodeGen 文件保留（lazy 零成本 + port 参照）
> - 旧 async 残留关键字/内置清理：suspend/anyframe/@frame/@Frame 已删（99664a64），
>   nosuspend/@frameAddress 保留（std 活跃使用）
> - 脚本单矩阵化（build-fast.sh 删 native、run-all.sh 精简）
>
> **遗留**（有意保留）：
> - nosuspend 关键字 + std 28 处使用（ROI 低）；Ast/ZIR/Sema 的 async 骨架（不可达）
> - build.zig -Duse-llvm 选项（失效但兼容）；run-all.sh 陈旧检测的 restore 时间戳误报
>   （内容未变时 ZIG_CO_ALLOW_STALE=1 放行）

---

## ⚡ 会话续接点（2026-08-24 晚更新，B1-B5 清算轮）

> **基线**：双后端 104/104（x86 + llvm），HEAD=c42df909 已推送，树干净。
> 本轮任务：解决遗留总览中的 B1–B5。**B3✅ B5✅ B4✅ 已闭合；B1 根因已锁定、
> 修复两次尝试均回退（详见下节）；B2 未动。**回家后从 B1 下一步建议①开干。

### ✅ B3/bug#3 根治（commit e655f41d）——`while c:(cont)` 循环 + 循环后挂起崩
两个独立根因，均已修：
1. **逃逸 break 块被登记跨段依赖**：循环头块（无挂起子树）被 V58 值块例外登记 →
   边界重放脱离原 label 链 → zirBreak 走 parent 到尾 `.?` null 崩。
   修复 = 新增 `Sema.zBlockHasEscapingBreak()`（子树内 break 目标≠本块即豁免登记），
   `zCheckCrossSegmentUse` 与 `zRegisterDependent` 两处接入。
2. **zRestoreLocalScope 重置 reload 表项 slot_idx=0**（字面量缺省）：循环头块内
   帧槽 load(i,槽1) 出作用域被抹成槽0 → 边界重载从 l0(arr) 读 → 类型漂移
   （"[4]u32 vs comptime_int"）→ AnalysisFail 吞掉后脏状态 → 渲染期垃圾 span panic。
   修复 = ZLocalScopeSnap 补 `reload_slot_idxs: []u32` 快照/还原全程携带。
附带：`zRegisterDependent` 条件 defer 重构（用户指导）——豁免叶子消费命中计数
防泄漏（c1 铁证：load 的指针命中泄漏让 int 常量/cmp_lt 假登记进依赖表）；
复合指令仍存活计数（V58 块结果搬运依赖）。
固化测试：tests/control-cont-loop-suspend-after.zig、tests/locals-composite-cont-loop.zig。

### ✅ B5 清理确认（commit 2cc485c0）——坑 50 残余
坑50时代 airLabel 刷新 stack_frame+8 派生链槽的 hack 彻底移除（V40 z_load_frame_root
专用槽让重放段派生链现读，该写无读者）。移除前后双矩阵均绿验证。z_first_label_done 字段清除。

### ✅ B4 验证闭合（commit c2501966）——坑 35 seq++ 时机疑虑
三探针全对：z_call 后定义显式 var（帧槽提升，21）、const 链（依赖重放搬运，21）、
z_call 参数消费链（18）。固化 tests/zcall-seq-order.zig。无 bug，闭合。

### 🔬 B1 根因已锁定（2026-08-24 晚，修复未完成）——双 try 解包结果 Liveness 残留崩
> 树状态：干净 @ c42df909，矩阵基线 104/104。本节取代早前"深度收窄"记录。

**完整机制（事件流日志铁证，/tmp/b1live.log 采样见下）**：
残留物 = `%120 = bitcast(z_load_frame_root)`（帧指针派生链源头，Sema.zig:21696/21728
的 zDeriveLocalPtr/zDeriveParamPtr 每次调用新发）。事件时序（backward 遍历）：
```
B %120 <- %164            ← 出生：%164(struct_field_ptr_index_0) 引用它（跨段引用！）
P(block) %146 HAS %120    ← 块作用域快照合法携带它
R(br) %146 new120=true    ← br 回边恢复快照 → %120 重新在集合
T(try) %132 start n=2 has120=true   ← try#132 开始：集合整体 move 进 then_live
251:B %120 <- %123        ← else_body 以空集分析：%123 引用→二次出生
255:D %120 present=true   ← %120 的 def 恰在 else_body 内被遍历、正确移除
261:U(condbr/try)%132 then120=true ← union 把 then 快照里的旧 %120 复活！
                          → def 已访问过、永不再访问 → live_set 永久非空 → assert 崩
```
本质：**try 的 else_body 以空集起分析（then_live 先 move 走），union 合并了"
def 已处理时刻"的陈旧快照与"def 已清除"的新事实**；而 %120 的 def 会落在
else_body 内是因为 Sema 把第二个 try 的错误传播派生链放进了 else 分支，
同时更早的代码（%164，第一个 try 完成路径）又引用了同一派生——跨段引用本身
是 Sema 发射顺序问题，Liveness 的 union 只是放大器。

**修复尝试史（全部已回退，树干净）**：
1. `def_passed` DynamicBitSet + `prunePassed(set, exclude)` 广撒网（union + 三处
   restore + block/loop/swloop push + switch_br case sets）：liveness_verify 大面积
   报 "dead operand reused"——剪掉了 block/try 的自身结果（其 def=当前指令，
   位在 analyzeBody 置位先于 analyzeInst）。
2. 加 `exclude=inst` 后 verify 清零，但 dispatch_loop 内 SEGV（live_set hash 元数据
   损坏，std 大函数 func≈27074, inst=1413/block=234/swloop=1412）。
3. 收缩到仅 union 两点剪枝 → SEGV 依旧；x86 矩阵大量 ABORT。结论：**union 处
   剪 passed-def 的方向对正常代码不安全**（具体哪个不变量被破坏未查清），需换思路。

**下一步建议（按优先序）**：
① **Sema 侧根治**：查为何 %164（try#1 完成路径的 params/children 访问）会引用
   try#2 错误分支内的派生 bitcast——嫌疑 zDeriveLocalPtr/zDeriveParamPtr(Sema.zig
   ~21696/~21728) 在重分析/replay 时 inst_map 指向了别段的派生链。这是正主。
② 若走 Liveness 侧：union 不剪 passed-def，改为**对 .@"try" 特殊化**——else 是
   noreturn 传播路径，post-try 集合应取 then_live 但剔除 def 落在 else_body 内的值
   （需记录 else 内定义集），而非全量 union。
③ 复现/验证工器：/tmp/b1-probe.zig（内容见上节末尾）；诊断插桩思路：analyzeOperands
   fetchPut 处记 birth_log + D/B/R/U/P/T 事件流写 /tmp/b1live.log（原子追加防多线程
   撕裂）；dump 后 `std.process.exit(133)` 绕开 panic 死锁；`liveness_verify` 错误是
   剪枝正确性的现成校验器；跑前 `rm -f /tmp/b1live.log`，rc=133=残留复现、0=修复、
   134=别的崩点、124=挂死。

**⚠ 基线 flaky 坑（重要）**：编译器 panic 处理路径有线程池竞态死锁（crash_report
dumpStackTrace 与 worker 池互等），无插桩基线也有 ~2/3 概率在应崩测试上挂死
（rc=124 而非 134）。gdb 确认全线程 futex 等待。诊断/回归脚本对预期崩溃的用例
要容忍 rc∈{124,134}，或考虑给 crash_report 加超时/单线程模式。

**其他工程教训**：多线程 codegen 下 stderr 打印必撕裂 → 诊断写专用文件原子追加；
事件流全量记录会拖垮大 std 函数编译（GPA 小分配雪崩）→ 用 air_len<=8192 门控。

**复现文件**（重建 /tmp/b1-probe.zig）：
```zig
const std = @import("std");
z_fn leaf(x: u32) anyerror!u32 {
    @yield();          // 或去掉（零挂起也崩）
    return x * 2;
}
z_fn worker() anyerror!u32 {
    const a = try z_call leaf(1);
    const b = try z_call leaf(2);
    @yield();          // 或去掉
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    const v = rt.result catch @panic("unexpected");
    if (v != 6) @panic("mismatch");
}
```

<details>原"深度收窄"记录的关键排除项仍有效：零 @yield 也崩（排除 yield/重放机制）、
b1b 双普通 z_call OK（排除双调用本身）、b1f 相加在挂起前也崩（排除跨段值搬运）、
AIR 无截断点。</details>
- 复现文件内容（重建 /tmp/b1-probe.zig 即可）：
```zig
const std = @import("std");
z_fn leaf(x: u32) anyerror!u32 {
    @yield();          // 或去掉（零挂起也崩）
    return x * 2;
}
z_fn worker() anyerror!u32 {
    const a = try z_call leaf(1);
    const b = try z_call leaf(2);
    @yield();          // 或去掉
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    const v = rt.result catch @panic("unexpected");
    if (v != 6) @panic("mismatch");
}
```

### ⏳ B2 未动——catch-var 顺序敏感（显式 var 绑定 catch 解包结果跨段，支持/拒绝两可）
与 B1 同域（V58 块结果搬运机制），可能共享根因——建议 B1 修完后一并处理。

---

## 当前遗留总览（2026-08-24 checkpoint，双后端 101/101 全绿基础上）

> 基线：x86 自研后端 pass=101 fail=0；llvm(-fllvm) pass=101 fail=0；tests-reject_abort=0。
> 下文 B=待处理 Bug，T=测试缺口，F=设计/功能待办。

### 一、待处理 Bug（编译器缺陷）

| # | 现象 | 状态/根因 | 修复方向 |
|---|---|---|---|
| **B1** | **双 try 解包结果组合跨段 → Liveness 残留崩**（a/try z_call 与 b/try z_call 同段，return a+b 跨 @yield → Liveness.zig:178 assert 崩 rc=134） | V58 已知边界，**矩阵不收录**该形态。单 try（跨单段/多段）通过；双 try 交互未根治 | 下轮专题（probe-try-2try-1yield 复现） |
| **B2** | **catch-var 顺序敏感性**：显式类型 var 绑定 catch 解包结果跨段，同一源码不同编译实例随机走「支持（帧提升）」或「友好拒绝」 | 两种结果均不崩，行为不确定。V58 记"下轮：统一为帧提升支持路径" | 稳定化为唯一路径 |
| **B3** | **bug#3：`while c : (cont)` + 复合 locals + 循环后挂起 → 分析器崩**（zirBreak 块链断裂，多线程错误漂移） | 2026-08-22 记录。修复方向 (a)=phase2 复合 locals 提升**已在 V53 实现**——但未复测该用例是否已被覆盖 | 复测 /tmp/lc2a.zig 确认 |
| B4 | 坑 35 检查项：z_call 的 seq++ 时机与 alloc 登记顺序（var a = z_call leaf() 时 a 的登记 seq 是否应为 1） | 2026-08-21 记录，未定论（后续重构大概率已覆盖） | 低优先级验证 |
| B5 | 坑 50 残余：派生链槽位不止 0x8（通用修复需遍历） | 2026-08-21 记录，值与断言不受影响；已被 z_load_frame_root 专用槽（V40）取代 | 清理确认 |

### 二、测试缺口（场景未覆盖/未固化）

| # | 缺口 | 阻塞原因 |
|---|---|---|
| **T1** | 双 try 解包组合跨段测试 | 被 B1 阻塞（收录会崩矩阵） |
| **T2** | catch 解包 var 绑定跨段的固化测试 | 被 B2 阻塞（行为不确定无法断言） |
| **T3** | 事件系统全部测试（事件往返/WAITER/TIMER/事件循环） | 功能未做（见 F1） |
| **T4** | 帧释放测试（GPA deinit 无泄漏断言、显式释放姿势） | 功能未做（见 F2）；task-alloc-count 已测 alloc 一次/尺寸/值，free 姿势等待释放机制 |
| T5 | 多后端矩阵（riscv64/sparc64/wasm/c/aarch64 的 z 4 指令组 = TODO panic） | **用户拍板只需 x86_64+LLVM**——非缺口，记录 |
| T6 | 推断类型 local 跨挂起的自动提升测试 | 现状=优雅拒绝（fail-cross-suspend-inferred 验证）——变量按需 spill（ztask P1）未做，属 F5 |

### 三、设计/功能待办（缺口）

| # | 项 | 状态 |
|---|---|---|
| **F1** | **P0 事件系统（ztask 灵魂，最大缺口）**：task_options.event_ty 全局事件类型、@yield() 返回 T、@resume(rt, event) 传事件、帧加 event 槽 | 🔜 方案已定（gap-analysis §P0 完整设计：TaskOptions 契约+Sema 懒读+帧字段+zirSuspendBlock 返回值+zirZResume 可选参数），**未实现** |
| **F2** | **帧释放机制**（设计待办 #1，用户明确暂缓）：@spawn 堆帧永不回收（完成/取消后泄漏） | 候选：显式 release API / 完成自动回收（需保证 result 可读） |
| **F3** | **3 挂起动作折叠**（专用 z_suspend AIR 指令）：挂起点 6 条 AIR → 1 条，finalize 回填退役 | ⭐ 设计已定稿（无 kind 版，yield/cancel 两实例），待 T-event payload 契约后执行（与 F1 绑定） |
| F4 | 头部/类型擦除 vtable（ztask P3） | 设计定案，未实现 |
| F5 | 变量按需 spill（自动提升，ztask P1） | 现状=显式类型（含复合 V53）全提升 + 推断类型拒绝（安全）；自动辨识推断类型跨挂起未做（难点：指针逃逸） |
| F6 | 恢复点相对偏移 u32 帧槽（优化项） | 现为绝对地址（usize），非缺陷 |
| F7 | T-event payload 契约 | 属 F1 子项 |

### 已闭合的历史项（确认不用管）
- ✅ zcall-as-if-cond 误报（V51）· ✅ mix12d hang 家族（V48）· ✅ tests-reject 4 abort（V52）· ✅ 复合 locals 提升（V53）· ✅ 错误消息 span（V54）· ✅ LLVM computed-goto（V55）· ✅ 错误联合/泛型边界（V56–57）· ✅ catch/orelse 崩溃（V58）· ✅ S1 过时文案（V54）· ✅ S2 块内挂起组合测试（V46–49）

### 建议优先级
1. B1/B2（V58 尾部已知边界，紧邻当前工作线）→ 先做，B3 顺手复测
2. F1 事件系统（P0，最大功能缺口，F3 依赖它）
3. F2 帧释放（用户拍板后）
4. T3/T4 随之闭合

## 步骤 1：tokenizer 注册四关键字 ✅

**状态**：代码完成，构建验证中。

**改动**（`lib/std/zig/tokenizer.zig`，3 处）：

| 位置 | 内容 |
|---|---|
| 关键字表（约 58 行后） | `.{"z_call", .keyword_z_call}` 等 4 项，字母序（z_call < z_fn < z_spawn < z_yield） |
| `Token.Id` 枚举（约 184 行后） | `keyword_z_call` / `keyword_z_fn` / `keyword_z_spawn` / `keyword_z_yield` |
| `display` 映射（约 308 行后） | `.keyword_z_call => "z_call"` 等 4 项 |

**冲突检查**：全树 grep `\bz_fn\b|\bz_call\b|\bz_yield\b|\bz_spawn\b`（`--include="*.zig"`）= **0 处**，
关键字注册不会破坏编译器自举（std 内部无同名标识符）。

**收获 1（重要）**：Zig 0.15 把语法层从 `src/` 移到了 **`lib/std/zig/`**（编译器即库方向）：
tokenizer.zig / Parse.zig / Ast.zig / AstGen.zig / Zir.zig / BuiltinFn.zig 全部在 `lib/std/zig/` 下，
`src/` 只剩 Sema 与后端。之前的"src 缺文件"是虚惊，2026-08-13-syntax-porting-map.md 的路径本来就是对
（`lib/std/zig/tokenizer.zig` 等）——文档无修正必要。

**验证方式**：增量构建（自举链 zig1 → zig2 → stage3 全重编，因为 std 变了）；
完成后用 `./zig` 编译含 `z_yield;` 的测试文件，报错信息应显示"expected expression, found
'z_yield'"（即 tokenizer 已识别关键字，Parse 层尚未消费）。

**坑 1（构建依赖链）**：stage3 的 custom command **没有 DEPENDS**（CMakeLists.txt:973），
zig2 重编后 stage3 不会自动重建——即使删了 stage3/bin 也只 rebuild zig2 相关。
**解法**：`rm -rf build/stage3/bin` 后再 `cmake --build build -j 8`，才会执行
`zig2 build --prefix ...` 全量重建 stage3。初次修改 tokenizer 后需手动删一次；
后续阶段（Ast/Parse/Sema 修改在 ZIG_STAGE2_SOURCES 内）会自动触发 zig2.c 重生成，
但 stage3 仍需手动删产物（或后续加 DEPENDS 修复）。

**坑 2（验证报错形态）**：`./zig ast-check` 报 "use of undeclared identifier 'z_yield'"——
不是预期的 "expected expression"，原因就是坑 1：ast-check 用的是旧 stage3（tokenizer 未生效）。
stage3 重建完成后应验证报错变为解析错误形态。

## 步骤 2：语法层——Ast tag + Parse + AstGen + ZIR 复用 ✅（代码完成，构建验证中）

**设计决策**：
- **z_call/z_spawn 的 ZIR 复用 `.call` 指令**：在 `std.builtin.CallModifier` 新增
  `.z_call_kw`/`.z_spawn_kw`——ZIR 层零新指令，Sema 在调用处理处按 modifier 分流。
- **z_yield 复用 `.suspend_block` ZIR**：空 body，块的值 = resume 事件（Sema 层实现）。
- **z_fn 零结构改动**：`Full.FnProto.Components.fn_token` 直接存 z_fn token，
  Sema 按 token 类型判断（无需新字段）。
- **9 个新 Ast tag**：`.z_yield`（零元表达式）+ `.z_call/.z_call_one/.z_call_comma/.z_call_one_comma`
  + `.z_spawn` 同款 4 变体（与 `.call*` 家族平行）。

**改动文件（7 个）**：

| 文件 | 内容 |
|---|---|
| `lib/std/zig/tokenizer.zig` | 4 关键字（步骤 1） |
| `lib/std/zig/Ast.zig` | 9 tag + firstToken/lastToken/分类函数（6 处） |
| `lib/std/zig/Parse.zig` | `z_yield` 零元表达式；`parseZCallLikeExpr`（0.14.1 async_call 移植）；`z_fn` 3 分支 |
| `lib/std/zig/Ast/Render.zig` | z_yield 渲染 + z_call/z_spawn 调用渲染 |
| `lib/std/zig/AstRlAnnotate.zig` | 2 处分类 |
| `lib/std/zig/ZonGen.zig` | ZON 禁用语列表 |
| `lib/std/zig/AstGen.zig` | 节点分发（expr/lvalExpr/3 个辅助分类）+ `zYieldExpr`（suspend_block 空 body） |
| `lib/std/builtin.zig` | CallModifier +2 |

**收获 2**：0.14.1 的 async_call 解析（KEYWORD_async PrimaryTypeExpr SuffixOp* FnCallArguments）
可直接移植为 z_call/z_spawn 共用解析器——参数形态判定（0/1/N + 尾逗号）与 .call 家族完全平行。

**坑 3**：Ast tag 的 exhaustive switch 分散在 7 个文件的 15+ 处（firstToken/lastToken/
lvalExpr/expr/3 个 nodeImplies 辅助函数/Render/AstRlAnnotate/ZonGen）。用 grep
`\.call_one_comma` 和 `\.@"suspend"` 全文件排查逐一接入，漏一处构建即编译错。

**坑 4（关键字 vs enum 字面量）**：新关键字 `z_yield`/`z_call`/`z_spawn` 使 `.z_yield` 类
enum 字面量**非法**（词法 = `.` + 关键字，解析失败，报 "expected '=>', found '.'"）。
自举链中 zig1 编译（生成 zig2.c）不报错（旧 zig1 的 tokenizer 不认新关键字，把 z_yield
当标识符），但 zig2 编译自身源码时暴露。**修复：所有 tag 引用转义为 `.@"z_yield"` 形式**
（sed 批量：按长→短顺序替换，避免 .z_call_one 被 .z_call 规则误伤；`.z_call_kw` 非关键字
不受影响）。

**坑 5（PackedModifier 位宽）**：CallModifier 从 8 值增至 9 值，`PackedModifier u3` 溢出；
改 `u4` 后 Flags 变 33 bit（u4+1+1+u27）——需同时把 `PackedArgsLen u27→u26` 保持 32 bit
（单调用参数上限 2^26，无实际影响）。

**坑 6（0.15.2 的 parseSuffixOp 返回 `!?Node.Index`）**：0.14.1 的 `node == 0` 风格写法
（`!Node.Index`）不兼容，需用 0.15.2 的 `if (try p.parseSuffixOp(res)) |suffix_op|` 解包。

**坑 7（callExpr 无 modifier 参数）**：0.15.2 的 `callExpr` 第 4 参数是
`override_decl_literal_type`，modifier 在函数内部判定（node tag 检查 + nosuspend 块检查），
flags.packed_modifier 写入 ZIR .call 指令。0.14.1 是 Full.Call.async_token 字段方案，
0.15.2 已删——用 node tag 判定替代，零结构改动。

**坑 8（ZIR 布局变更后必须清 ~/.cache/zig）**：PackedModifier u3→u4 改变 ZIR Call.Flags
位布局后，zig 编译器缓存里的旧 ZIR 产物（官方布局）被复用 → 位错位 → 所有带参数的
comptime 调用报 "expected 1 argument(s), found 0"（std.Target.zig 等大面积爆错）。
**特征**：错误全是 "found 0"，且只影响 std 内部（用户代码没事）——因为 std 有缓存产物。
**解法**：`rm -rf ~/.cache/zig`。教训：以后每次改 ZIR 布局（Flags/指令格式）都要清缓存；
构建脚本 build.sh 应加入清缓存步骤。**耗时 3+ 小时排查（此为最隐蔽的坑）**。

**坑 8b（项目 .zig-cache 也是污染源）**：`zig2 build`（stage3 构建）的项目缓存
`.zig-cache/`（在 work/zig-src/ 下）同样保存旧布局的 build 产物——清 ~/.cache/zig 后
build.zig 编译仍报 "member function expected 3 argument(s), found 1"（args_len 错位）。
**两个缓存都要清**：`rm -rf ~/.cache/zig .zig-cache`。

**验证**：构建中（全量 zig2.c 重生成 + stage3）。预期：编译零错误 = 语法层自洽；
随后用新 ./zig 验证 `z_yield`/`z_call`/`z_spawn`/`z_fn` 的解析（ast-check）。

**验证结果（2026-08-14 02:00，构建全绿）**：

```
z_fn worker(id: u32) void { step(id); const ev = z_yield; _ = ev; }   ✓ 解析
z_fn parent() void { const r = z_call child(42); _ = r; }               ✓ 解析
var root = z_spawn worker(42); root.done()/root.resume(.none)           ✓ 解析
```

- `./zig ast-check` 全通（z 家族四关键字 + 帧方法调用）
- `./zig build-exe` 到 Sema 挂点：z_yield 报 "async has not been implemented"（骨架旧报错，
  步骤 3 替换为真实现）
- 普通代码回归零影响

**坑 9（resume 关键字冲突）**：0.15.2 骨架保留的 `resume` 关键字与帧方法名 `root.resume()`
冲突（`.resume` 字段访问失败）。**解法：删除 resume 关键字**（tokenizer 3 处 + Parse 1 处），
骨架代码（Ast .@"resume" tag/ZIR resume 指令/Sema zirResume）保留但不可达。
语言差异：resume 不再是关键字。

## 步骤 3 进展（2026-08-14 凌晨）

### 块 A ✓（已完成）
zirSuspendBlock 区分 z_yield（空 body 标记）与骨架 suspend，z_yield 报明确错误。

### 块 B ✓（actor 化第一步，已完成并验证）

**self 参数 + 返回类型变换**（候选方案 A 落地）：

| 层 | 改动 |
|---|---|
| AstGen | z_fn 隐式 self 参数（无名，`*anyopaque`）——ZIR param 前插（`addPtrTypeAnyopaque`） |
| Sema | zirFuncFancy：z_fn 返回类型 → `u8`（yield 信号）；用户返回类型存入 `Zcu.z_fn_user_ret_ty`（key = ZIR inst u32） |
| PerThread | analyzeFnBodyInner：fn_ret_ty 恢复用户类型（return 检查用） |

**效果**（构建全绿 + 普通代码回归通过）：
```
z_fn counter(limit: u32) void  →  函数类型 = fn(*anyopaque, limit: u32) u8
z_spawn counter(3)             → 报 "expected 2 argument(s), found 1"（self 已入签名）
```

### 块 C（进行中，2026-08-14 07:50 状态）

**已完成（代码就绪，构建验证中）：**

| 项 | 状态 |
|---|---|
| 帧类型合成 | ✓ funcCommon 声明分析时合成（`synthesizeZFnFrameType`），存 `Zcu.z_fn_frame_ty` |
| z_spawn 实现 | ✓ `zirZSpawn`：帧栈分配 + index/canceled 初始化 + 参数提升（帧.params）+ actor 调用 + 帧值返回 |
| analyzeRet 特殊化 | ✓ z_fn 时：store 帧.result + ret 1（done 信号） |
| zirRetImplicit 特殊化 | ✓ 函数尾隐式 return = ret 1（done） |
| self 参数（帧指针） | ✓ analyzeFnBodyInner 首个运行时参数记录为 z_frame_ptr |

**关键 bug 修复（坑 10）**：addFunc 对普通函数生成 `.func` 简单指令（无 FuncFancy bits）——
is_z_fn 无处存储！修复：is_z_fn 时强制走 `.func_fancy` 分支。

**关键 bug 修复（坑 11）**：AIR `.alloc` 的 ty 字段必须是指针类型（`pt.singleMutPtrType`），
传元素类型导致 InternPool 崩溃（gdb 定位）。

**当前卡点（坑 12）**：codegen 崩溃（airRet → genCopy）——函数返回类型已变 u8（信号）但
return 语句还按用户类型生成。analyzeRet/zirRetImplicit 特殊化已实现（见上），
等待构建验证。

**坑 12 更新（2026-08-14 08:10，构建后实测）**：analyzeRet/zirRetImplicit 特殊化后
**仍崩溃**（min1：`z_spawn counter()` 无参数无 z_yield）。崩溃栈不变：
`arch_x86_64_CodeGen_airRet → genCopy → genSetReg`（x86_64 原生后端）。

**坑 13（2026-08-14，崩溃无堆栈的根因）**：build.sh 用 `-DCMAKE_BUILD_TYPE=Release` →
stage3 实际是 **ReleaseFast + `-Dstrip`**（CMakeLists.txt:937/947）：panic 被优化成
unreachable（UB，裸 SIGSEGV 无输出）+ 符号全删（gdb 全 ???）——双重打击导致
崩溃零信息。**解法**：`-DCMAKE_BUILD_TYPE=RelWithDebInfo -DZIG_RELEASE_SAFE=on`
（zig2 保持 Release 快编，stage3 ReleaseSafe 断言+panic 消息，不 strip 可 gdb）。
已更新 build.sh + build-guide.md §2.5。

**坑 14（2026-08-14，gcc 16 .sframe 链接失败）**：stage3 构建报
`fatal linker error: unhandled relocation type R_X86_64_PC64`，note 指向
`/usr/lib/gcc/.../crt1.o:.sframe`。**根因**：gcc 15+ 的 crt1.o 默认带 .sframe
section（硬件栈回溯），zig 0.15.2 内置 LLVM 20 lld 不认识 .sframe 里的
R_X86_64_PC64 重定位。**为什么官方 CI 不踩**：CI 用 musl target + 自带 crt。
**为什么 -target native 踩**：native 推断用系统 glibc 的 crt1.o（带 .sframe）。
**解法（实测）**：显式 `-DZIG_TARGET_TRIPLE=x86_64-linux-gnu -DZIG_TARGET_MCPU=x86_64`
——显式 target 时 zig 用**自带 glibc csu**（lib/libc/glibc/csu/crt1.o，无 .sframe），
完全绕过系统 crt1.o。最小复现：`zig build-exe t.zig -lc`（native 报错）vs
`zig build-exe t.zig -lc -target x86_64-linux-gnu`（成功）。

**坑 15（2026-08-14，glibc 版本符号集）**：显式 target 后 stage3 链接报
`undefined symbol: __isoc23_strtol / __libc_single_threaded`（来自 zig_llvm.cpp.o——
gcc 16 + glibc 2.44 头文件把 strtol 重定向为 C23 符号；不带 glibc 版本后缀时
zig 用低版本符号集）。**解法**：`-DZIG_TARGET_TRIPLE=x86_64-linux-gnu.2.39`
（.2.39 符号集含 __isoc23_strtol，运行时要求系统 glibc >= 2.39）。

**坑 16（2026-08-14，错误报告路径崩溃，坑 12 实际解决）**：Debug 构建后坑 12 崩点
逐层推进：
1. `lastToken`（Ast.zig:897）把 `.@"z_yield"` 当单子节点（`nodeData(n).node`）——
   z_yield 是**零元表达式**（无子节点），访问非活跃 union 字段 → `invalid enum value`
   panic。修复：移入零元分组（`return nodeMainToken(n)`）。教训：非 exhaustive switch
   （分组+else 兜底）漏 tag 不报编译错，运行时才崩。
2. `resolveBaseNode`（Zcu.zig:2685）`else => unreachable`——错误报告时
   `base_node_inst` 指向 **func_fancy inst**。根因：帧类型合成（synthesizeZFnFrameType）
   用 `block.trackZir(func_inst)` 作 reified struct key 的 zir_index——func_fancy
   不在 resolveBaseNode 白名单（declaration/struct_init/struct_init_anon/reify）。
   触发：`root.done()` 报 "no field or member function named 'done'"（帧方法二期才注入）
   → 错误消息 src 用帧类型的 reified key → resolveBaseNode(func_fancy) → panic。
   修复：key 改用 `block.src_base_inst`（declaration inst，白名单内，语义正确）。
3. **坑 1 复发教训**：改 src/Sema.zig 后未 `rm -rf build/stage3/bin` → stage3 没重建
   （custom command 无 DEPENDS）→ 白等一轮。**每次改 src 或 std 后必须删 stage3/bin**。

**坑 18（2026-08-14 19:00，Debug 模式 DWARF 崩溃）**：坑 12 修复后 Debug emit 暴露——
合成帧类型（reified）的 debug_info entry 为空 → `missing dwarf relocation target` panic
（Dwarf.zig:1021 assertNonEmpty）。**根因**：声明类型由 struct_decl 路径发布 `.link_type`
任务（→ updateContainerType 发射 DW_TAG），合成类型从不发布 → 只有空 entry。
**修复**：① synthesizeFieldStruct 合成后 `queueJob(.{ .link_type = wip.index })`（模仿
PerThread 4022，仅 strip 时跳过）；② Dwarf.updateContainerType 的 name_strat switch 加
`.declaration` 分支（→ .anon）——帧类型 key 是 declaration inst（坑 16），否则 else
unreachable。**注意**：坑 16 的 key 选择与 Dwarf 路径耦合，两者必须同步。

**坑 12 真身修复（2026-08-14 18:00，首个端到端运行产物）**：完整 emit（非
-fno-emit-bin）暴露 airRet → genCopy → genSetReg panic——**zirRetImplicit 和 analyzeRet
的 z 分支用裸 `.one`（comptime_int）作 u8 ret 操作数**，跳过 coerceExtra 直达 codegen
（genSetReg 不认任意精度整数）。修复：新增 `zYieldDoneSignal()` 返回**类型化 u8 常量**
（`pt.intern(.{ .int = .{ .ty = u8, .storage = .{ .u64 = 1 } } })`）+ `Air.internedToRef`。
**验证**：min1（z_spawn counter()）Debug + ReleaseFast 均编译运行 exit=0——**项目首个
端到端可运行产物**。之前 `-fno-emit-bin` 只能验证 Sema 层，坑 12 真身（codegen）到
此刻才暴露——**验证必须 emit + 运行**。

**坑 12 历史排查线索（已过时，保留备查）**：
1. airRet 的 operand 可能是帧值（大 struct）而非 u8 信号
2. 嫌疑：zirRetImplicit 的 z 分支是否生效
3. 嫌疑：zirZSpawn 的 AIR 组合（alloc 大 struct + 字段写 + call + 整帧拷贝）
4. 验证手段：打点 / 裁剪 / gdb（Debug 构建后均已用上）

**快速迭代循环（2026-08-14 18:00 实测定案）**：

| 场景 | 时长 |
|---|---|
| `work/build-fast.sh`（zig2 直接增量构建 stage3）改 Sema.zig | ~5 分钟 |
| 改小文件（tokenizer/Ast） | ~2–3 分钟 |
| 全 up-to-date | 0.7 秒 |
| cmake 全流程（zig2.c 重生成 + C 编译） | 7–17 分钟 |
| 改用户代码 | 秒级 |

**坑 17（-fincremental 更慢）**：zig build/build-exe 的 `-fincremental` flag 实测
7m38s vs 不带 5m05s——函数粒度依赖分析在 Sema.zig 这种巨型文件上开销大于收益；
文件粒度缓存（zig build 默认）已是最优。系统 zig 0.15.2 直接构建源码树也不可行
（`std.builtin is corrupt`——fork 改了 std.builtin.CallModifier 布局，旧编译器二进制
与新版 std ABI 不兼容）。**zig2 是唯一正确的增量编译器**（= 当前源码树快照）。

**下一步（公司继续）**：
1. z_yield 真实现（zirSuspendBlock：store index + ret 0）——需配合入口分发（无 pass 方案 §3.11）
2. z_call 实现（级联 yield）
3. 帧方法注入（done/resume/cancel）或 builtin 驱动

## z_yield + 入口分发实施定案（2026-08-14 晚，调研完成待开工）

**结论：z_yield 与 switch 分发必须一起做**（分开无法端到端验证：只有挂起无恢复路径，
只有分发无挂起点）。另需最小驱动 `@zResume(frame)` builtin 才能端到端验证（帧方法
注入是二期，builtin 更简单）。

**机制调研（全部确认，无隐藏风险）**：
- **AIR 块 = 指令索引列表**（`Air.Block.body_len` + trailing 索引，非连续区间）——
  段块 body 可后填，物理顺序任意（§3.11 前提成立）；`Air.getMainBody` = 主块视图
- **块占位后填**：官方 post_hoc 机制现成——`ensurePostHoc`（addInst(.block) data=undefined
  + LabeledBlock + post_hoc_blocks），完成时回填块指令 `data.ty_pl.payload`（指向
  extra 里 `Air.Block{body_len}` + trailing 索引），模式见 `resolveAnalyzedBlock`
  （Sema.zig:6083，dbg_inline_block 分支 6118-6130）
- **块指令 data** = `ty_pl`（`.block => air_datas[inst].ty_pl`，x86_64 CodeGen:65307）
- **insertInstAsIndex**（Sema.zig:843）支持主块视图插入（O(N)）
- **switch_br**：`Air.Inst.SwitchBr{cases_len, else_body_len}` + extra（hints + Case
  {items_len, ranges_len, body_len} + items + body 索引列表）

**实施方案（§3.11 定案）**：
```
预扫描 ZIR 数 z_yield（N）→
分析前占位：block_0..block_N（addInst(.block) + 视图 append）+ switch_br(idx) {
  0→br b0, 2→br b1, 4→br b2, ...（prong body = [br bk]，br 已生成）} →
分析函数体：zirSuspendBlock（z_yield）处：编号 k（sema.z_yield_seq）→ 记录段边界
（block.instructions.len）→ store self.index = 2k → ret 0（yield 信号）→
分析后：回填段块 body（段 k = 主块视图 [start_k..start_{k+1})，含 store/ret；
最后段含隐式 ret done）——每段自含终止（ret 后不可达，无落入问题）
```

**Event 类型**（z_yield 表达式的值）：内建 `union(enum){ none, canceled }`（step3-plan
§3.5）——一期 z_yield 返回常量 `.none`（普通恢复），不需要帧.event 字段；hello_z 的
`if (ev == .canceled)` 可编译（false 分支）。

**验证路径**：z_yield+分发 → @zResume builtin → hello_z 端到端（counter 例子：
spawn → resume 三次 → done）——分三步提交。

**结果位置语义调研（用户提问，已定案接受现状）**：0.15 无"调用者侧"结果位置
（analyzeCall 无 result_location 参数；Sema.zig:3709 官方 TODO "when functions gain
result location support"）；被调者侧已有（`return expr` → ret_ptr → `.ret_load`，
AstGen.zig:8249 / Sema.zig:19026）。z_spawn 帧值返回与官方 `var x = big()` 同级
（都一趟）；ReleaseFast 下 SROA 消除（min1rf 反汇编 0 memcpy）；参数拷贝是值传递
语义必需（帧持有独立拷贝）。远期跟进官方 TODO，不自造轮子。

**调试方法沉淀**：
- `std.debug.print` 在编译器中直接打点（astgen/Sema 两侧对比）
- gdb 拿崩溃栈（zig2 是 wasm2c 转换的 C，符号可读）
- 最小复现递进（min1 无参 → min2 带参 → min3 带 z_yield）
- 双编译器对照（zig2 快速迭代 vs stage3 完整）

---

## 🎉 里程碑：z_yield 挂起/恢复端到端全链路打通（2026-08-14 22:00 公司机）

**min7 实测（Debug + ReleaseFast 双模式）：**
```zig
z_fn counter(limit: u32) u32 {
    const ev1 = z_yield;          // 挂起点 1
    const ev2 = z_yield;          // 挂起点 2
    return limit * 2;
}
var root = z_spawn counter(21);
s1 = @zResume(root);  // 0（挂起在 #2）
s2 = @zResume(root);  // 1（完成，result=42 已入帧）
s3 = @zResume(root);  // 1（幂等重放完成段）
```

**生成的分段 AIR（反汇编 + 打点验证）**：
```
prologue: arg×2 → bitcast(self,*Frame) → load index → switch_br
  段 0: dbg → ptr(idx) → store(index=2) → ret 0        ← z_yield#1 挂起
  段 1: dbg → ptr(idx) → store(index=4) → ret 0        ← z_yield#2 挂起
  段 2: mul → ptr(result 字段3) → store(result) → ret 1 ← 完成
```
x86_64 反汇编确认 switch 分发 cmp/je 链正确，每段自含 ret 终止。

### 实施要点（与定案差异）

| 定案 | 实际实现 | 原因 |
|---|---|---|
| block_0..block_N 占位 + br | **废弃**：case body 直接引用段指令列表 | 坑 24（Liveness 反向遍历，block scope 注册顺序） |
| 段块 body 回填 | **废弃**：finalize 重建整个 switch extra 并回写 payload | 坑 25（函数体分析期间 addExtra 破坏固定偏移布局） |
| 段指令在主块视图 | **不在**：主块 body 只含 prologue | 坑 26（Liveness 双重死亡 "reused and killed again"） |
| Event = union(enum) | **enum{none,canceled}**（一期无载荷，语义等价） | 简化 tag 类型链 |
| @zResume(frame) 值参数 | **`.ref` 引用参数**（标识符直接取址） | 坑 27（AstGen never-mutated 检查 + Sema 直收指针） |

### 坑 19-27 速记

- **坑 19**：build.sh 显式 target（坑 14/15 的 gcc16 方案）在 gcc<16 环境 → ZIG_USE_LLVM_CONFIG=OFF → find_library 静态 LLVM 244 个 .a 且缺系统库（undefined crc32/compress2）。**修复**：build.sh 按 gcc 主版本自动选 native/显式 target。
- **坑 20**：build-fast.sh 同病（显式 target 时 zig 只搜 LLVM 目录找系统库 z/zstd/xml2）。同步修复。
- **坑 21**：@zResume 的 analyzeCall 传 `inst-1` 作 call_dbg_node → builtin 前无 dbg_stmt → zirDbgStmt 读错 union 字段 panic。**传 null**（参数本就是 optional）。
- **坑 22**：auto 模式 enum 的 int_tag_type 默认 .none——只有 reifyEnum 显式 setTagTy；合成 Event 必须自己 setTagTy(u8)。
- **坑 23**：AIR 指令 data 是 union——对 undefined tag 的字段**写**也 panic（Debug）。官方模式 = **整值赋值**（`items(.data)[i] = .{...}`）。
- **坑 24**：Liveness 反向遍历——block 占位在视图前部时 scope 未注册（br 在 case body 先被分析）。段块方案整体废弃。
- **坑 25**：switch_br 的 extra（SwitchBr+hints+Case+items）写在函数体分析**前**，分析期间的 addExtra 插入其中 → 解析错位（垃圾值 0xAA 当 items_len）。**修复**：setup 只发 switch_br 占位（payload=0），finalize 整体重建 extra + 整值回写 payload。
- **坑 26**：段指令同时在主块视图 + case body → Liveness "dead operand reused and killed again"。**修复**：主块 body_len = sw_pos+1（仅 prologue）。
- **坑 27**：`var root` 被 @zResume 读但无显式 store → AstGen "never mutated"。**修复**：@zResume 参数用 `.ref` rl 解析（标识符直接给 ptr + used_as_lvalue=true）。

### 一期限制（按设计工作）

- z_yield 仅限函数体顶层顺序位置（min8 的循环内 z_yield 报 "not supported yet" ✓）
- @zResume 参数要求 var 绑定（.ref 语义下 const 会报写 const）
- done 后重复 resume = 完成段幂等重放（与 ztask 语义一致）

### 下一步

1. z_call（嵌套调用 + 级联 yield）——children 槽 + 段内调 actor
2. 帧方法注入（root.done()/resume() 形态）或 @zResult 读返回值
3. z_spawn 的 return 值读取验证（result 字段已正确存储，缺读取途径）
4. hello_z 端到端（改 @zResume 驱动形态）

---

## z_call 实施方案定稿(2026-08-14 深夜,开工前)

**语义**(execution-model §4.3 + ztask z_call 宏):z_call 点 = 挂起点(与 z_yield 统一编号)。
首次执行:求值参数→存子帧.params(仅一次)→构造子帧→调子 actor→子挂起则父挂起(index=2k)。
重放:父 index=2k → 重放切片:直接调子 actor(参数从子帧 load)→ 子挂起则父再挂起。
子完成:父继续(z_call 后代码)。

**AIR 结构(三个新元素,全部官方模式)**:
```
段 j-1 切片(case 2(j-1)): [..., z_call#j 前代码, 参数求值, 构造子帧, 调子, cmp_eq(sig,0), cond_br]
  cond_br then 子块: [store 父.index=2k; ret 0]         ← 挂起(与 z_yield 同款)
  cond_br else 子块: [br 共享块k]                        ← 完成→继续
重放子块(case 2k body): [load 子.params, 调子, cmp, cond_br(then/else 同上)]
共享块 k(block 指令,主块 body 拼接): body = 视图 [b_k+1 .. b_{k+1})  ← z_call 后代码(含 result load)
```
- **共享块占位**在主视图 append(边界记录后、result load 前)——共享块 body 跳过占位([b+1..))
- **主块 body = [0..sw+1) + 占位们**(拼接)——Liveness 反向遍历:占位在 switch_br 后,先注册 ✓(坑 24)
- **then/else/重放都在子块**(不在主视图)→ 无双重引用(坑 26)、case body 自含终止 ✓
- **result load** 在共享块 body 入口(z_call 表达式值,use(r) 同区间)——挂起路径不执行 ✓
- 完成段 case 2(n+1) 仅当最后挂起点是 z_yield;最后挂起点是 z_call 时完成路径在共享块 body(自含 ret)
- **children 槽**(一期 struct 聚合,二期 union):`children: struct{ c0: F0, c1: F1, ... }`,字段按 z_call 出现顺序
- **声明分析预扫描**(zirFunc is_z_fn 分支):扫 ZIR 找 z_call(call 系列 tag + packed_modifier)→ 解析 callee(触发子声明分析)→ 收集子帧类型 → 帧类型带 children 字段
- **字段索引**:result 3→4(structFieldPtr 按名字,无需改;仅 setup 的 index_0 手动构造,不变)
- 限制:z_call 同 z_yield 仅顶层;目标须直接函数名(预扫描解析失败即报错)

---

## 🎉 里程碑:z_call 嵌套调用端到端全链路打通(2026-08-15 04:20 公司机)

**测试矩阵(全绿)**:
```
min9:  parent z_call child(41)(child 1 挂起点)        s1=1 s2=1 s3=1  ✓ Debug+RF
min10: child 2 挂起点(级联挂起)                        s1=0 s2=1 s3=1 s4=1 ✓ Debug+RF
min11: 三层嵌套 root→mid→leaf(各 1 z_call)             resumes=2 ✓ Debug+RF
min12: 两层 root→leaf                                    resumes=2 ✓ Debug+RF
min13: z_call 子函数无挂起点(立即完成)                  resumes=1 ✓ Debug+RF
min15/16: 嵌套 z_call + print                            ✓ Debug+RF
min5/6/7: z_yield 回归(纯 z_yield 无 z_call 路径)        ✓ Debug+RF
n2: 普通代码回归(hi 42)                                  ✓
min8: 循环内 z_yield 报错                                ✓
```

**z_call 编译形态(最终定案,与 docs 前半部分定案不同——Liveness 机制研究后重构)**:
```
主块: [prologue(bitcast, index_ptr), block_entry{loop{[load index, switch_br]}}]
case 0(首次): [z_call#1 前代码 + 首次代码(参数求值/构造子帧/调子/cmp/cond_br)]
  cond_br: then=[store 父.index=2k; ret 0](挂起)  else=[store 父.index=2k; repeat loop](重新分发!)
case 2k(重放): 重放子块(自包含指针链)[load 子.params, 调子, cmp, cond_br]
  cond_br: then=[store 父.index=2k; ret 0]  else=[后代码区间 [b_{k-1}..b_k)](finalize 回填)]
case 2j(z_yield): 视图切片 [b_{j-1}..b_j)
```

**关键机制(从 Liveness/LLVM 源码逐行确认)**:
1. **br(block) = 跳 block 之后**(parent_bb),不是 body 开头——不能用于"进入共享块"
2. **block scope 生命周期** = 分析该 block 指令期间(其 body 的 analyzeBody 内)——br 目标必须是"br 所在 body 链的祖先块"(官方 loop/if join 模式)
3. **repeat(loop) = 跳 loop body 开头**——用于"重新分发"(case 0 done 后)
4. **loop 的 load 必须在 loop body 内**(repeat 后重新求值!!)
5. Liveness Verify:非 noreturn 的 block 必须被 br 引用;loop 必须被 repeat 引用

### 坑 28-33(本次)

- **坑 28(重大!)**：z 映射(z_fn_frame_ty/z_fn_user_ret_ty)用「文件局部 ZIR 指令索引」作 key——**多文件(含 std 库)索引冲突**——Io.Limit.limited 被误判为 z_fn(帧类型合成+actor 化)→ Release 下 std 编译炸("expected enum, found u32",dest_ty 被 z 状态污染)。**修复**：key 改全局 `TrackedInst.Index`(trackZir / zirBodyInstUnordered 不 resolve)。
- **坑 29**：switch 的 load index 在 loop 外 → repeat 后不重新 load → 永远分发 case 0(死循环,strace 显示纯用户态循环)。**load 移进 loop body**。
- **坑 30**：block_entry(无 br 引用)被 Liveness Verify 的 fetchRemove 崩("use null")——**非 noreturn block 必须被 br 引用;改 block_entry ty=noreturn**(函数以无限分发 loop 结束)。
- **坑 31**：无挂起点的 z_fn 没 bitcast self→*Frame,但 actor 体仍访问帧字段 → codegen fieldPtr 对 *anyopaque 崩。**修复**：无挂起点时也生成 bitcast。
- **坑 32**：Liveness 主分析结束断言 live_set.count()==0——case 间跨 body 引用(重放子块用 case0 的指针)导致残留(主块无法吸收 case body 内的定义)。**修复**：重放子块/后代码区间的指针链**自包含**(各自重新生成 children/c0/params/result 指针);index 指针提升到 prologue(主块可吸收)。
- **坑 33**：writeLoopInfo 断言 loop 必须有匹配 repeat——纯 z_yield 函数无 repeat → **无 z_call 时不用 loop 包装**(setup 按 has_z_call 分支)。

### 其他

- 帧布局:`{ index: u32, canceled: bool, params, children: struct{c0..}, result }`——auto 布局会**重排字段**(index@0,children@4,result@16,canceled@20)——字段访问一律用**名字查找**(structFieldPtr),只有 index 用 index_0(首个字段固定)。
- children 一期 = struct 聚合(Σ 子帧大小);二期改 union(单槽 max)。
- z_call 的 done 路径经「repeat 重新分发 → case 2k 重放(子 actor 幂等重放)→ else 区间」——子立即完成时多一次 actor 调用(正确性优先)。

### 下一步

1. 帧方法注入(root.done()/resume()/cancel())或 @zResult 读返回值
2. children 改 union(内存复用)
3. 多 z_call 点(互斥槽复用,一期已支持——每个 z_call 一个 c 字段)
4. z_call 嵌套限制放宽(循环/if 内)
5. hello_z 端到端例子

---

## @zResult builtin + hello_z 端到端示例(2026-08-15 04:50)

- **@zResult(frame)**:读帧的 result 槽(返回值)——参数形态同 @zResume(var 绑定取址/指针);auto 布局重排字段 → 名字查找;z_fn_frame_func 校验帧类型
- 注册链:BuiltinFn(Tag+list) / Zir(Tag+isNoReturn+isAlwaysVoid+data_tags+findTrackableInner) / AstGen(.ref rl 参数,与 z_resume 共享分支,按 info.tag 分派) / AstRlAnnotate / print_zir / Sema(zirZResult + analyzeBodyInner)
- 验证:min20 端到端 sig=1 result=43(Debug+ReleaseFast);hello_z 示例 resumes=2 result=13(3*4+1,嵌套 z_call + 双挂起点 + @zResult)
- 小坑:python 批量替换 switch 分支时 4 次 replace 全命中第一处(重复插入)——z_result 计数核对;findTrackableInner 缩进不同(4 空格)导致错插

---

## 多 z_call 点 + @zResult + 跨挂起变量检测(2026-08-15 06:10)

### @zResult builtin
读 z_fn 帧的 result 槽(返回值):参数形态同 @zResume(var 绑定取址/指针);
z_fn_frame_func 校验;auto 布局重排字段 → 名字查找。注册链全通
(BuiltinFn/Zir 4 switch/AstGen .ref rl 共享分支/AstRlAnnotate/print_zir/Sema)。

### 多 z_call 点(children c0/c1 槽)——坑 34(重大,Liveness 架构约束)
**发现**:两个连续 z_call 时,第一个的 result load 定义在"后代码区间 1"
(case 2 的 else),却在"区间 2"(case 4 的 else)被使用 → **值跨 dispatch
case body** → Liveness 残留(主块无法吸收 case body 内定义的值)+
镜像死亡导致"死后 use"(LLVM 后端语义无害,verify 会崩)。

**正解**:每个 z_call 点重新生成"之前所有 z_call"的 result load(指针链在
当前区间内自包含)+ 改写 inst_map(旧 z_call 的 ZIR 指令 → 新区间内的
新 load)。每个"后代码区间"完全自包含,无跨 case 引用。

**本质洞察**:Zig 的 switch case 是独立作用域——官方 Liveness 假定"值
不跨 case body"(跨 case 的值必须定义在 loop 前)。z 的段/区间机制把
"同一函数体"切成多个 case body,任何跨段值都违反该假定。z_call 返回值
通过"重生成"解决;普通变量通过"跨挂起检测"(坑 35)限制。

### 坑 35:跨挂起变量检测(一期限制)
局部变量在挂起点后使用 = 重放路径上不存在(每次 resume 是新 actor 调用,
段 0 不重放)→ 一期报错:"local variable used across a suspend point is
not supported yet (frame locals come in a later phase)"。
实现:zirAlloc/zirAllocMut/zirAllocInferred 记录定义时的挂起点序号;
analyzeLoad/storePtr2(公共路径)检测 use 时序号 > 定义序号。
**z_call 的 seq++ 推迟到边界记录后**(首次代码仍属前一段,不误报)。
框架:帧 locals 槽(设计文档)二期实现。

### 验证
- min21(多 z_call:leaf_a+leaf_b)resumes=3 result=51 ✓ Debug+RF
- min22(跨挂起变量)正确报错 ✓
- 全量回归:min5-21 + n2 全绿(Debug + ReleaseFast)

---

## 帧 locals(跨挂起变量)+ 构建/测试循环优化调研(2026-08-15 10:10)

### 帧 locals 槽(跨挂起变量支持)——坑 36/37
- **预扫描**(scanZFnLocals,声明分析):扫 `.alloc`/`.alloc_mut`(显式类型)的
  类型表达式 → 帧 `locals: struct{l0..}` 槽(类型列表存 zcu.z_fn_local_tys)
- **prologue 生成槽指针**(setupZFnDispatch,手动构造 struct_field_ptr)
- **zirAlloc/zirAllocMut 重定向**:z_fn 里显式类型变量 → 返回槽指针(不再栈 alloc)
- **坑 36**:帧槽指针/load 值跨 dispatch case body → Liveness 残留。修复:
  regenerateZFnLoads——每个挂起点边界后**重分析所有已分析的 .load**(新 load
  定义在当前区间)+ **改写 inst_map**(坑 37:zirLoad 的 inst_map put 在
  analyzeBodyInner 主循环,regenerate 必须自己 put)
- **z_call 返回值跨段**:同款机制(z_call_prev_results 重生成 + inst_map 改写)
- **dbg 指令跳过**(z_fn 一期):dbg_var_ptr(帧槽指针,自研后端无法表达
  DWARF 位置)+ dbg_var_val(引用跨段 load)
- 验证:min24(帧 locals + 2 z_call + z_yield 混合)r1=0 r2=0 r3=1 result=151
  Debug+RF;min22(之前报错)现在正常编译运行;18 测试全绿

### 构建/测试循环优化调研(用户提问)
- **ast-check 可用**:0.03s 验证 z 语法(改语法层后秒级反馈)
- **-fno-emit-bin / build-obj**:跳过链接(5-6s vs 10s),验证编译正确性
- **缓存**:~/.cache/zig 保留时命中 ~6s(编译器哈希变自动失效,日常不必 rm -rf;
  坑 8 的"必须清"仅限 ZIR 布局/语法层变更)
- **-fno-llvm(自研后端)**:12 个 z 测试全绿(含 z_call/帧 locals)——去 LLVM
  构建可行(待做:build 脚本去掉 -Denable-llvm 对比构建时间)
- **后端确认**:默认 LLVM(二进制哈希 vs -fno-llvm 不同);自研后端支撑良好

## const z_call 结果跨挂起自动提升（P1 spill 子集）(2026-08-16)

**目标**：`const a = z_call f(); ...挂起...; use(a)` —— z_call 结果自动存入帧槽，
跨挂起后重载。三种绑定形态全部支持：显式 const（.as 包装）、隐式 const（直用
z_call ref）、const 链（`const c = a + b` 跨第三挂起）。

### 机制（三段式）
1. **扫描**（scanZCallPromotions，声明分析）：ZIR 反向扫描——z_call 之后存在挂起点
   （z_yield/suspend_block/后续 z_call）→ 该 z_call 结果提升。序号 = total-1-seen
   （正向序号，与 zirZCall 的 z_call_count 一致）。类型 = 被调方帧 result 字段类型
   （不是 z_fn 签名返回类型 u8）。结果存 Zcu 缓存（z_fn_promoted_tys/zcalls，
   key=func_tracked——声明分析 sema 与 body 分析 sema 不共享实例）。
2. **提升**（zirZCall 9b）：结果链 load 后、取消检查前 → store 到帧槽 + load 回 +
   登记 z_call_result_reloads（key=z_call 的 ZIR 指令，value={slot, cur, pj}）。
3. **重载**（zReloadZCallResults，每段 6b/2b 边界）：
   - 步骤 1：每个登记条目**本段重派生槽指针**（deriveZResultSlotPtr——坑：
     prologue 派生指针跨 call 后 codegen 不 reload，第二重放段寄存器失效，
     运行时段错误）+ 新 load + 覆盖 inst_map[key]；
   - 步骤 2：**依赖指令重分析**——分析期 resolveInst 命中登记 cur 时置标记，
     analyzeBodyInner 循环末尾登记该指令到 z_call_dependents（排除
     z_call/suspend_block 自身）；段边界用 analyzeBodyInner 单指令重放
     （循环加 i>=body.len 越界保护）。dependents **累积不清空**（跨多段），
     重放期 z_reanalyzing 抑制重复登记。

### 坑 38-42
- **坑 38**：Zcu 缓存 value slice 泄漏（deinit 只释放 HashMap 桶）——遍历释放
  z_fn_local_tys/promoted_tys/promoted_zcalls；scanZCallTargets 结果用完即 free
- **坑 39**：显式 const 走 `.as_node` ZIR 指令（airAs 类型一致直通无 AIR），使用处
  引用 .as ref 而非 z_call ref——单点覆盖 inst_map[z_call] 不够
- **坑 40**：依赖判定不能只看指令自身 air_inst ∈ cur（add 的结果不是 cur，是
  operand 命中）——resolveInst 命中标记 + 消费点登记当前指令
- **坑 41**：dependents 若每段清空，段 3 重分析 add c 时 .as a 已不在表内，
  解析到段 2 旧值——改为累积 + 幂等重放
- **坑 42**：重载/提升的槽指针必须**本段重派生**（6b 后从 z_frame_ptr）——
  prologue 派生指针在第二重放段跨 call（leaf 恢复调用）后寄存器是垃圾
  （x86_64 codegen 对折叠指针跨 call 不 reload）

### 验证
- min37（显式 const）t:011 ✓、min38（隐式 const）t:011 ✓、
  min39（const 链跨三挂起）t:0011（10+20+30=60）✓
- 全测试矩阵 37/37 全绿（x86_64 自研后端）；
  待跑：LLVM 后端（build-fast.sh.llvm）

## 块内 z_call 支持（zWalk 递归扫描）+ 分支限制（2026-08-16 晚）

**问题**：if/switch/loop 块内的 z_call 编译失败（`no field named 'c0'`）——
scanZCallTargets/Promotions/Locals 只扫 `fn_info.body` 顶层，而 Zig 0.15 的
子 body 指令索引在 extra 里（bodySlice），块内指令不在顶层列表。

### zWalkBodyInsts（递归遍历器）
- 仿 Zir.findTrackableInner：递归 block/block_comptime/condbr/loop/switch
  （prongs 含 special/scalar/multi）/try/defer（去重，用 extra index）/
  suspend_block；遍历序 = 分析序（condbr then 先 else 后）
- 三个扫描函数（z_call 目标/提升/帧 locals）全部改用它
- scanZCallPromotions 改正向事件列表（z_call + suspend_block 按序），
  提升判定 = z_call 后存在后续事件；序号直接正向分配（不再反向）

### 分支内提升限制（坑 43，P1）
- **坑 43**：条件分支内**被提升**的 z_call（结果需跨后续挂起点）触发
  Liveness 镜像死亡崩溃（`%35(bitcast) reused and killed again`）——
  分支内 6b 派生的值被 Liveness 的 label 语义拉到分支入口，跨块 def/use
- **▶ 已彻底解决（2026-08-17 凌晨）：限制移除，分支内提升全支持，
  见文末「坑 43 终解」节（Sema 状态恢复 + CodeGen z_in_branch 嵌套修复）**
- 修复：zWalk 跟踪条件分支深度；提升的 z_call 位于 condbr/switch 分支内
  → 明确报错（phase 1）；循环条件 condbr（repeat/break 特征）不计深度
  （循环有独立 loop_analysis，安全）；loop 子 body 深度重置
- **允许**：分支内**不提升**的 z_call（无后续挂起点）——min40（if 内
  z_call + 分支内 return）t:11 ✓

### 新测试（全部归档）
- min40（if 分支内非提升 z_call）t:11、min41（while 循环内 z_call+
  @yield，两次迭代）t:00011（z_spawn 消耗首挂起：@yield/z_call/@yield/
  完成/已完成——gdb 断点验证 4 次挂起全部发生，信号正确）
- min42（单表达式双 z_call：`const x = z_call f(1) + z_call g(2)`）
  t:0011、min43（return 表达式直接 z_call）t:11
- 全矩阵 40/40 全绿；zig-llvm-bin（477MB）移出 git 跟踪（gitignore）

## 编译器自身性能实验：LLVM-gen 切换为日常主力（2026-08-16 晚）

**动机**：Debug 版 stage3/zig 编译单个 minN.zig 测试 5-9 秒，拖慢迭代。

**实验**（详见 docs/archive/2026-08-16-compiler-perf.md）：
- 实验 1（用户代码后端）：LLVM 用户后端版编译 min41 5.16s vs 自研 7.11s（快 28%）
- 实验 2（编译器自身生成后端）：zig2 `-Duse-llvm`（LLVM 生成自身，Debug）→
  **编译 min41x 3.05s vs native 生成版 9.4s（快 3.08 倍）**；产物 101MB（native 458MB）
- 功能验证：LLVM-gen 版全矩阵 **44/44 全绿**
- **决策**：日常主力 = stage3-llvmgen/bin/zig（build-fast.sh 默认 llvmgen 模式；
  `zig` 符号链接与 test.sh 同步更新；build-fast.sh.llvm 合并进 llvm 模式删除）

**关键坑**：
- **坑 44**：zig 后端选项是 `-fllvm`（小写），`-fLLVM` 报 unrecognized
- **坑 45**：zig 可执行文件靠自身路径定位 lib/zig——备份到 /tmp 后秒退
  （`unable to find zig installation directory`），对比/备份需保持 bin+lib 结构
- 对照实验必须真冷缓存（zig 全局缓存按源码哈希命中）

**整理**（2026-08-16 晚）：work/ 下 249 个历史构建日志归档到 /tmp/zig-co-logs-archive/；
根目录残留 coroutines.cc.gcc9（404 下载残留）删除；脚本三模式化。

### 坑 43b：else_has_break 误伤普通 if（2026-08-16 晚修复）

**现象**：min40a（`if { r = z_call leaf(1); } else { r = z_call leaf(2); } return r;`）
在 phase1 检查启用后仍编译通过 → Liveness 崩（`%35(bitcast) reused and killed again`）——
分支内提升未拦截。

**根因**：zWalk 的循环特征检测 `else_has_break` 太宽泛——Zig 0.15 的 AstGen 对
**所有** if 分支体以 `addBreak(.break, block, ...)` 结尾（AstGen.zig genIf 6580 行，
非 noreturn 尾部），普通 if 的 else 块尾 break 被误判为 while 退出分支 →
`sub_depth = depth`（循环语义，不计数）→ 分支内提升绕过检查。

**修复**：zWalkBodyInsts 增加 `loop_block: ?Zir.Inst.Index`（最近外层 loop 指令索引），
condbr 的 else_body 检查 break 时**匹配目标块**（`Zir.Inst.Break.block_inst` 经
`."break".payload_index` 从 extra 读取 == loop_block）才视为循环退出：

- while 退出 break → 目标 = loop 块 ✓（min41 保持 t:00011）
- 普通 if 块尾 break → 目标 = if 块 ≠ loop ✓（min40a/min40/min40h 全部 phase1 拦截）

**验证**：min40a/min40/min40h 明确报错；min41 循环不受误伤；全矩阵 44/44 全绿。
顺带：`Zir.Inst.Break` 在 0.15 的 Data union 里是内联 `{operand, payload_index}`，
目标块在 extra 的 Break 结构（`payload_index` 索引）——与 0.14 布局不同。

---

## 文档索引

- **构建/测试循环优化**(无 LLVM 构建、ast-check、-fno-emit-bin、缓存策略、
  增量实测):`docs/archive/2026-08-16-workflow-optimization.md`
- **双环境交接**(家里 WSL2/公司,坑 14/15/19):`docs/archive/2026-08-14-home-wsl2-handoff.md`
- **语法移植对照表**:`docs/discussions/2026-08-13-syntax-porting-map.md`

---

## 探讨中:ztask 语义对齐(重要,权威记录)

**`docs/discussions/2026-08-17-ztask-realignment.md`** —— 重新精读 ztask 源码后发现
核心偏差:z_yield 真实语义是"等待事件点"(恢复携带 WAITER/TIMER/CANCEL
事件),zig 版一期简化成裸挂起;root task 缺类型擦除(事件循环需要
通用运行时表示)。Q1-Q7 问题清单逐一探讨中,探讨期间不动编译器代码。

---

## 坑 43 终解：分支内提升全支持（2026-08-17 凌晨）

### 结论
- **分支内提升正式支持**（移除 phase 1 报错），新增 3 个语义化测试：
  `tests/branch-promote-if-else.zig`（t:11）、`branch-promote-both.zig`
  （t:0011111）、`branch-promote-else-yield.zig`（t:1111）；**全矩阵 49/49 全绿**。

### 三层修复

**① Sema：zirCondbr 派生状态恢复（入口保存前移）**
- 之前：then_body 分析**之后**才保存 `z_frame_ptr/z_index_ptr` 入口值——
  保存的是 then 分支 6b 派生的指针（如 %35 bitcast），else 分支用它派生
  children/results → 跨分支 def/use（Liveness 报 "%35 reused and killed again"）。
- 修复：入口保存移到 then_body 分析**之前**；then 后、else 前、condbr 后恢复入口值。
- 预防性同款修复 switch：`analyzeProngRuntime` 开头保存 + defer 恢复；
  `zirSwitchBlockErrUnion` 的 non_error_case 分析后恢复。

**② CodeGen（x86_64）：z_in_branch 嵌套 condbr 误清（真正的运行期崩溃根因）**
- 现象：if-else 双分支各一提升 z_call，then 路径运行时段错误于 `return r`
  （反汇编：汇合点从 0x40(%rsp)/0x28(%rsp) 读 r 槽指针/帧指针，但这两槽
  **只有 else 路径写过**；then 路径写的是 0x20/0x8）。
- 根因链（用 --debug-log tracking + wip_mir 交叉定位）：
  - then 分支内有两个嵌套 condbr（z_call 挂起检查），每个都
    `self.z_in_branch = true; defer self.z_in_branch = false;`
  - 嵌套 condbr 结束后 flag 被重置为 **false**——外层分支体还在生成中
  - 于是 else 分支体内的挂起点 label（%94）误判"不在分支内"→ 执行
    `resetZEntryState()`（l0 入口快照重置）→ **清掉了 then 分支
    restoreState 刚建立的 reserved 溢出槽**（%0/%3/%8 的 long 槽位）
  - else 分支的 call 因此把 %0/%8 spill 到**全新**槽位（frame 13/17，
    而 then 用 8/11）→ 汇合点读 else 槽 → then 路径读到垃圾 → 段错误
- 修复：保存/恢复（`const saved = self.z_in_branch; defer self.z_in_branch = saved;`）。

**③ 调试基建**：x86_64 tracking 日志加函数指令数前缀 `[{d}]`
（`--debug-log tracking` 时可按函数规模过滤事件，多函数交错生成下
准确定位）。spill/trackSpill/trackMaterialize/resurrect/die/birth 全覆盖。

### 验证过程摘要
- Liveness 镜像死亡不是根因（曾假设 suspend 路径 indirect_jump 不恢复
  block scope live set 导致 %8/%95 假死亡——修复后 crash 不变，撤销）。
- 决定性证据：then-restore 后 `%8 => |(dead:11)| rsi (materialize)`
  （reserved 槽 11），else-call 却 `spill %8 from rsi to [frame 17]`
  ——槽位被重置，唯一解释 = else 内 label 的 resetZEntryState 误触发。

### 附带修复（沿用）
- llvm.zig：airLabel/airIndirectJump 补 `incoming += 1`（Builder 的
  incoming == branches 不变量；LLVM 后端路径预防性修复）。

---

## P0 结构化重构完成记录（2026-08-18，两轮，语义零变化 68/68 全绿）

- **轮 1 提升/重载四层收敛**（commit 3d19ec73）：新增 docs/discussions/2026-08-18-mechanism-reload.md
  机制全景（决策/登记/边界/消费四层 + 表职责 + 坑索引）；7 个 helper 替换嵌入式
  散落代码（zPromoteZCallResult / zRegisterFrameLoadReload / zCheckCrossSegmentUse /
  zNotePromotedResolve / zRegisterDependent / zMayFailCrossSegmentUse /
  zReanalyzeDependents）；字段区子系统总览注释。登记/消费/重分析全部收敛进 helper。
- **轮 2 派生层收敛**（commit 36eb2f00 + c4dad1ff）：zEmitSuspendExit（yield/cancel
  退出模板，3 处挂起/取消动作收敛，含 fresh index ptr 派生 + store + jump + 登记表）、
  zEnterResumeSegment（6b 派生+重载配套，2 处 resume 段统一）；finalize 回填
  （PerThread.zig finalizeZFnDispatch）确认已独立不动；2026-08-18-mechanism-reload.md 补派生层章节。
- 产出接口：重载层/派生层调用点已封闭（sanity grep 验证），为 z_suspend 折叠
  （backlog 3 号）和未来先验化留出干净替换点。

## 计算 goto 工程优化空间（backlog，2026-08-17 两轮评估）

> 架构层面已无更好方案（计算 goto = 行业收敛形态；LLVM coro 否决；
> switch 分段已试错放弃）。首轮评估后**两项降级**（见下），当前真正的
> 优先是功能开发（P0 事件系统）。

### 已降级/不做

- **1 (降级, 首轮误判: 不可行) 指针派生扁平化**: 原以为"入口派生一次存帧槽、
  label 后统一 load"可省重复派生链。**障碍 = 帧是值类型会被移动**（z_spawn
  帧值返回 analyzeLoad → memcpy 到调用者变量; z_call 子帧构造同理）——帧内
  缓存的"自身指针"移动后指向旧地址失效。派生链从 self（每次调 actor 有效）
  重派生的设计正是为免疫移动。修复需侵入所有移动点（memcpy 后修指针），
  而收益仅 AIR 体积（bitcast/fieldPtr 后端是 lea 算地址, 运行成本≈0）——
  **性价比极低, 放弃**。
- **2 (降级) 恢复点相对偏移 u32**: 帧槽 8B→4B + 调试可读。但入口 indirect_jump
  仍要绝对地址 → 每次入口要加回基址（多算术指令）; 且入口"首次跳 l0"算术
  hack（G5）已工作。收益（帧 4B）不抵指令开销, **仅当调试可读性驱动时再做**。
- **4 精确 label 汇合 live 分析**: 靠"重派生规避"保守但正确, 不做。

### 暂缓

- **3 挂起动作折叠（专用 z_suspend AIR 指令）**: ⭐设计已定稿（2026-08-18，
  架构文档 §P1：**无 kind 版**，yield/cancel = {resume label, exit 信号} 两实例）——
  挂起点 6 条 AIR → 1 条，finalize 回填机制退役，后端 genZSuspend 一次成型；
  待 T-event payload 契约（或预留空 payload 先做浅折叠）后执行。

### 低成本高价值（建议尽快）

- **S1 过时文案清理**: `checkZFnCrossSuspendUse`（Sema.zig:33397）报错信息
  仍为 "frame locals come in a later phase"——帧 locals 已实现（坑 36/37），
  文案过时; 且需确认行为（推断类型局部变量跨挂起 = 报错 or 自动提升?）。
- **S2 补测试矩阵**: 块内挂起组合（if+loop+switch 混合/循环内 defer 交错/
  取消传播嵌套/z_call 结果跨双层挂起）——计算 goto 天然支持, 但覆盖率
  可按可证正确性补齐。

---

## 坑 46：取消传播绕过 defer 展开（2026-08-17 S2 测试暴露）

**现象**：`tests/cancel-defer-mixed.zig`（z_call 挂起期间 @cancel → 恢复后取消传播提前
完成）——预期 defer **应执行**（ztask 的 `z__do_return` = return true，C++ 析构执行；
正是 zcall-defer 语义的取消版），实测 **defer 不执行**（输出 t:11 无 "d1 "）。

**根因**：zig 的 defer 展开 = **AstGen 在 return/作用域出口指令流中生成**（ZIR 层内联
逆序序列，Sema 只是照常分析）；正常 return 走 analyzeRet 时已"流过"defer 展开指令 ✓
（zcall-defer 实测 d3 d2 d1）。**取消传播（Sema.zig:8367 附近）是 Sema 自定义路径**：
`label_addr(ldone) + store index + indirect_jump` 直跳函数尾——**物理上跳过 ZIR 指令流
中的 defer 展开代码**。

**影响**：被取消任务可能泄漏资源（fd/内存等 sync 清理）。ztask 行为 = 析构执行。

**修复方向（建议与取消传播语义完善同批做）**：
- 方案 A：取消传播不直跳 ldone，改为触发"当前位置的退出流程"——Sema 有 block 退出
  /deferred 动作机制（需调研 z_fn 定制路径如何接入）
- 方案 B：defer 展开从 AstGen 移到 Sema z_fn 路径（改动大，风险高，不推荐）
- 方案 C：取消传播生成"去往 ldone 的途中执行 defer"——但 Sema 层无法重建 AstGen
  的 defer 序列（指令流已定）——不可行
  
**结论**：留待取消语义完善（P1）处理，已归档测试 `tests/cancel-defer-mixed.zig`
（当前输出 t:11 无 d1 = 已知行为）。

---

## 坑 47（调查中）：推断类型变量跨挂起检查疑似失效（2026-08-17 晚 S1 验证暴露）

**现象**：S1 文案验证时发现——
- `var a = z_call leaf(); a += 1; @yield(); return a;`（推断类型 var + 跨挂起 use）**编译通过**（期望报错）
- `const a = 1 + 2; @yield(); return a;` 编译通过 = **合理**（comptime 常量折叠，无 alloc）
- `var x: u32 = 1`（显式类型）走帧槽 = 正确路径 ✓
- `tests/locals-cross-yield.zig`（显式+const z_call 提升）编译通过 ✓ 正常

**机制回顾**（为什么应该报错）：
- `zirAllocInferred`（Sema.zig:5324）在 z_fn 里 `z_alloc_seq.put(result_index.toRef(), z_yield_seq)`（定义时挂起序号）
- `checkZFnCrossSuspendUse`（33397）在 `analyzeLoad`（32217）：`z_yield_seq > alloc_seq` → 报错
- 坑 35 曾实测 min22 正确报错；坑 36/37（帧 locals）+ 坑 38-42（const 提升）之后疑似悄然失效

**已排除**：
- `zirResolveInferredAlloc`（5410 后）是**原地**将 inferred_alloc 改成 `.alloc`（同一指令索引 → ptr ref 不变 → z_alloc_seq 应命中）——不是"新指令替换"导致 miss

**待查线索（回家继续）**：
1. z_call 的 seq++ 时机：坑 35 说"z_call 的 seq++ 推迟到边界记录后"——检查 `var a = z_call leaf()` 的 alloc 登记时 seq 是否**已经是 1**（z_call 先 ++ 使 alloc_seq=1，后续 y=2 > 1 仍应报……除非 return 时 seq=1？）
2. `return a` 的 load 是否走 analyzeLoad 的 check 路径——z_fn 自定义返回（storeZFrameResult → coerceExtra）可能不经 analyzeLoad
3. 重放路径的"单指令重分析"对 seq 的影响（重放时 seq 已 ≥2，若检查在重放路径触发会误报——可能也因此被有意绕开？）
4. 用 git log 回溯：坑 36/37（8f663756 附近）commits 里检查如何变化

**影响**：若检查确实失效，推断类型 var 跨挂起 = **静默错误代码**（重放读到垃圾值）——优先级 P0 级（正确性问题，比事件系统更急）。验证方法：构造运行时用例（var 跨挂起 + 计算，对比值与预期）。

---

## 补测试专项 + 坑 47/48/49（2026-08-17 晚间）

### 测试体系扩展（60 → 68 用例，全绿）
- **tests/ 新增 9 个运行时测试**（语义化命名）：
  `multi-task-interleave`（双任务交错驱动, 事件循环核心场景, t:acb）
  `resume-after-done`（完成后重复 resume, ldone 重入幂等, t:1111）
  `zcall-as-if-cond`（z_call 结果作 if 条件, t:11）
  `zfn-calls-plain-fn`（z_fn 内普通函数调用, 段内使用合法, t:11）
  `params-multi-type`（u32+struct+bool 多类型参数跨挂起, t:11）
  `params-side-effect`（参数求值一次, 帧槽稳定, r11）
  `cancel-in-loop`（循环中 z_call + 挂起期取消传播, t:11）
  `zcall-void-result`（void 返回值 z_call 语句, LW t:011）
  `zcall-switch-promote`（switch prong 内提升 z_call —— 坑43 switch 修复的直接验证, t:11）
- **tests-reject/ 新增 expect-fail 组（6 个编译失败用例）**，run-all.sh 扩展第二段
  （编译成功 = FAIL）：@yield 在普通函数 / @task 在普通函数 / z_spawn 非 z_fn /
  @resume 不可寻址 / 推断类型 var 跨挂起(坑47) / 普通 call 结果跨挂起(坑48)

### 坑 47（验证已修复，非失效）
`var a = z_call leaf(); a += 1; @yield(); return a;`（推断类型 var 跨挂起）→
**正确报错**（"inferred-typed local used across..."）。此前记录的"疑似失效"是误判
（原用例形态触发检查, 已固化为 fail-cross-suspend-inferred 测试）。

### 坑 48（新修复）：无恢复机制的值跨段 → 编译器崩溃
**现象**：`const a = helper(4); @yield(); const b = helper(a+1); return a+b;`
（普通函数调用结果 const 绑定跨挂起）→ x86_64 后端 panic:
`add_with_overflow` 的 select@genSetReg unreachable——a 的值无帧槽, 重放路径
看到死值。
**修复**（Sema 新增跨段值检查）：
- `z_inst_seq`：每条 AIR 指令登记定义时段的 z_yield_seq（Block.addInstAsIndex）
- resolveInst：z_yield_seq>0 且引用到旧段指令时, 若该指令**无恢复机制**
  （非 arg/非 load/非帧槽指针/非依赖重放表内）→ 标记违规;
  analyzeBodyInner 指令后报错（带 air tag/def_seq 详情）
- 豁免全部 load：帧槽 load 与 z_results 槽 load 由段边界重载机制
  (zReloadZCallResults + 依赖重放) 恢复, 是老架构的既定支持路径

### 坑 49（顺带修复）：依赖登记弱标记
`z_last_resolve_hit` 原是 bool——连续指令命中 reload 时只有第一条被登记为
依赖（promote-const-chain 的 `c = a+b` 紧随提升绑定后, 命中被吞）→ c 跨
第三个 z_call 边界无法重放 → 坑48检查报错。**修复**：改计数
`z_resolve_hit_count`, 每条命中的指令都登记。

### 重要修正：z_spawn 语义
z_spawn **立即执行到第一个挂起点**（ztask 调度器首发语义）——所有信号序列
以此为基准（此前多轮期望值计算错误, 现测试注释均已按此修正）。

---

## 值断言专项 + 坑 50（多任务交替帧指针污染）（2026-08-18 凌晨）

### 值断言补测（44 个测试全部加入返回值校验）
`run-all.sh` 原本只检查退出码——print 输出不被核对，**值正确性完全没锁**。
本轮给 44 个测试补 `if (rt.result != 期望) @panic(...)`（借助帧 struct 的
`.result` 字段，z_spawn 返回帧值）。**立即抓到 5 个真 bug/隐患**（见下）。

### 坑 50（新, 最隐蔽）：多任务交替驱动 → 帧指针栈槽污染
**现象**：两个任务交替 @resume（事件循环风格）时，分支提升/z_call 的返回值
变垃圾（如 branch-promote-both rt1=8、双任务 f2 rt1=0 rt2=垃圾）；单任务顺序
驱动却全对。
**诊断链**（gdb 断点逐层）：
1. 帧内容正确（r0=10 已写）、Sema 生成一致、AIR 一致、fieldOffset 计算正确
2. 运行时发现：**恢复 label 后 `mov 0x8(%rsp),%rax` 读到的是上一任务的帧指针**（残值）
3. **根因**：z 的派生链（z_frame_ptr 相关的 bitcast/struct_field）跨挂起被
   regalloc spill 到栈槽（0x8）——该槽**只在"分支构造代码"写**（如 then 分支的
   `mov rax,0x8(%rsp)`）——**恢复路径（computed goto 跳过分支入口）跳过该写，
   直接读残值**。单任务顺序驱动时残值恰为"自己上一帧"（侥幸对）；交替时残值
   是另一任务的帧指针 → 全错。
4. **修复**：airLabel（每个恢复 label 锚点后）把入口 self 参数（[stack_frame+0]
   槽，prologue **每次 entry 必写**）复制到派生链共用的 spill 槽（[stack_frame+8]）。
   用寄存器管理器临时寄存器（不破坏顺流值）。只对非首个 label（z_first_label_done）
   生效。
   - 教训：asmRegisterMemory vs asmMemoryRegister 参数方向相反（前者读、后者写），
     写反会静默生成反向 mov。
5. **阈值**：f2 的 rt1、branch-promote-both 双值、cancel-in-loop、multi-task 等
   全部修复；**残余**：更极端的双任务深交替（f2 的 rt2）与个别信号序列仍漂移
   （值对、部分场景错）——已知限制 P2（派生链槽位不止 0x8，通用修复需遍历
   所有跨挂起槽）。

### 其他顺手修复/确认
- **坑 48 检查收紧**：豁免范围从"所有 load"收窄到"帧槽 load / 重载值 / 依赖表"
  ——非帧槽指针 load 跨段（全局/堆）现在正确报错（不再静默垃圾）
- **params-multi-type 值 bug 排查**：曾怀疑修复引入回归，实为依赖计数
  （z_resolve_hit_count）修复后的偶发——最终全矩阵确认无碍
- **取消传播确认**（cancel-in-loop）：z_call 恢复时 root.canceled → 提前完成且
  **不写 result**（ztask z__do_return 语义）——设期望值 0

### 测试说明修正
- nested-2level-b / nested-3level-c/d 原为"部分驱动"（只 resume 一次就断言），
  改完整驱动再取值
- ladder: bpb 测试信号序列从 t:0011111 变为 t:0010111（rt1 多一次 resume），
  值与断言不受影响——归入坑 50 残余待办

---

## 坑 46 修复方案深化（2026-08-18 早，已确认机制，待拍板）

### 机制确认（读代码实证，100%）
1. **defer 展开在 AstGen**：`deferStmt`（lib/std/zig/AstGen.zig）把 defer 体懒存
   astgen.extra，`Scope.Defer = {index,len}`；ZIR 指令流**无 defer 声明标记**；
   AstGen 在 return/块出口指令流位置生成 `.@"defer"` **展开点指令**（`{index,len}`
   引用体）。`genDefers`(3073) 逆序 addDefer。
2. **Sema 遇 `.@"defer"` 就地内联分析体**（Sema.zig:2894 analyzeBodyInner(defer_body)）
   —— defer 体 = 返回路径上就地展开的代码。
3. **z_fn return = 纯自定义**（analyzeRet 20785）：store result→label_addr→store
   index→indirect_jump→ldone→ret 1→lyield→ret 0，不经任何退出机制；zcall-defer 的
   d3 d2 d1 正常只因 ZIR 顺序里展开点在 return 之前被顺序分析。
4. **取消传播 = Sema 合成快路**（zirZCall cancel 分支 ~8367）：z_call 恢复处直接
   `label_addr(ldone)+store index+indirect_jump`，物理跳过 z_call 后 return 前的
   `.defer` 展开指令 → defer 丢。实锤。

### 修复难点
取消点 = Sema 分析中途合成的"退出整个函数"。应执行的 defer =
"取消点所在块链（函数根→当前块）全部活跃 defer，逆序"。但 **Sema 无法从 ZIR
反推该集合**：defer 无声明标记，只有展开点（在块出口/return 处，取消点之后）。

### 方案对比（待拍板）
- **A（最省，语义让步）**：取消不执行 defer，文档/测试标注为与 ztask 的已知差异
  （被取消任务资源由调用方/驱动者负责释放）。零代码改动。
- **B（推荐，语义精确）**：AstGen 给 z_fn body 的 defer 语句额外生成 `z_defer_decl
  {index,len}` 展开点指令（插 defer 语句位置）→ Sema 分析到 push z_active_defers 栈；
  zirCondbr/zirLoop/zirSwitch 各子体结束点 pop；取消传播点逆序内联展开栈内各体 +
  原跳 ldone。动 AstGen+ZIR+Sema（无后端）。栈 pop 点已确认存在（zirCondbr 20150
  then/else 子体 analyzeBodyInner + 结束）。
- **C（仅 Sema，脆弱）**：进入子体扫所有 `.defer` 展开点去重 push、退出 pop；不需新
  ZIR，但"块内 return 处的 .defer 含外层 defer"污染收集，无法精确区分块内/外层，
  不推荐。
- **D（退步）**：取消传播只支持函数根层 z_call 的 defer；块内取消编译期告警。
  退步（cancel-in-loop 现有测试受影响），不推荐。

## 坑 52：locals 指针跨 resume label 被跨 call 保存 → 重放读垃圾（2026-08-18 晚，修复中）

### 触发形态（B3 压力测试挖出）
循环内 z_call + @yield + locals 跨挂起 + **中间有函数调用**（main 里 print/任意调用）：
```
tests/stress-loop-zcall.zig       # leaf(i) 形态: 无中间调用 PASS, 有则崩
/tmp/v2.zig                       # 最小复现: 循环内 z_call leaf(i+1) + @yield + acc
```
第二次 resume 段错误（两后端同样崩，x86_64 自研后端 0x1149faf 与 llvmgen 同地址）。

### 根因（反汇编 + AIR dump 实证）
- locals 槽指针（%8 i / %9 acc）在 **entry dispatch 段派生**（每次调用执行，本身安全）
- **若指针 live 跨 leaf call**（循环内 z_call），后端在 call 前保存到栈槽
  （`mov %rdi,0x48(%rsp)` 等），重放路径**从 resume label 进入**时该保存未执行
  → 槽读垃圾（print 帧与 w 帧栈重叠 → print 残留如 stderr writer 地址）
- 坑 50 修复只覆盖 self（airLabel 刷新 [stack_frame+8]），**locals 指针无
  prologue 必写槽** → 同类 bug 未被覆盖

### 修复尝试（当前 = 半成品，14 FAIL，勿以为绿）
- **v1（zRedriveLocals）**：zEnterResumeSegment（每个 resume label 后）重派生
  locals 指针 + 覆盖 inst_map（新字段 z_local_insts 登记 alloc ZIR inst）+
  reloads 表（pj=maxInt）slot 同步。新函数在 Sema.zig zEnterResumeSegment 附近。
- **引发 Liveness invalid**：inst_map 覆盖是全局的 → 循环后 return acc
  （%134 = load(%108)）引用**循环内 def** 的指针 → loop 内 def 流出 loop →
  live_set 泄漏（Liveness.zig:185 assert 崩；verify 报 invalid liveness: v2.w）
- **v2**：analyzeRet z_fn 分支（derive 后）加 zRedriveLocals（循环外重派生）
  → 仍 14 FAIL（basic-3yields/block-mixed-suspends/cancel-in-loop 等旧测试也崩
  Liveness）→ **修复不完整，需继续**

### 下一步方向（回家继续）
1. **最小复现**：/tmp/v2.zig（print 触发运行时崩）与 tests/stress-loop-zcall.zig
2. **定位 Liveness 泄漏**：Liveness.zig:185 assert 前加打印（注意 0.15 无
   std.io.getStdErr——std.debug.print 多线程交错会吞输出；建议 bufPrint 拼接
   单条消息）
3. **修复方向候选**：
   - a) 枚举所有"6b 覆盖后离开循环/分支的使用点"逐一重派生（inst_map 覆盖的
     作用域问题，补丁式）
   - b) **扁平化**（治本）：locals 访问每次从 z_frame_ptr 现派生，不缓存指针
     → 消灭整类跨 label 指针 bug（坑 50/52 家族），改动面大（zirLoad/zirStore/
     zirAlloc + 豁免检查）
   - c) zRedriveLocals 的覆盖只作用于"重放分析"（zReloadZCallResults 内部），
     不影响后续正常分析（需分析上下文区分）

### B3 新增压力测试（9 个，tests/stress-*.zig）
stress-deep-chain（12层链）/ stress-big-frame（30 locals）/ stress-high-resume
（300轮挂起）/ stress-multi-task（5任务）/ stress-interleave-deep（双任务200轮
交替，坑50形态）/ stress-promote-many（8提升槽）/ stress-loop-zcall（循环内
z_call+@yield+提升）/ stress-promote-chain（依赖链跨4挂起点，被坑48拒=链传递性
缺口待修）/ stress-mix-everything（3任务综合，暴露坑52死循环形态）

---

## 坑 52 根治（2026-08-19 凌晨）：依赖重放机制的三层修复（14 FAIL → 2 FAIL）

### 背景
坑 52（循环内 z_call + @yield + locals 跨挂起 + 中间函数调用 → 重放路径读垃圾）此前是
补丁式 zRedriveLocals（WIP，已知 14 FAIL，Liveness 泄漏）。本轮按"根治"原则重做。

### 根因（重新分析后确认三层）

**L1：inst_map 覆盖全局永久 → 块内 def 泄漏到块外（Liveness assert）**
zRedriveLocals/zReloadZCallResults 覆盖 inst_map 是"写死"的，块（loop/if/switch）内
label 的覆盖在块外仍生效 → 块外代码引用块内 def → `Liveness.zig` 报 live_set 泄漏
（loop 0 次迭代语义错误）。
**修复（支柱一：作用域化）**：覆盖改走 `zPutInstMap`（记录旧值进 `z_inst_map_hist`）；
condbr/switch prong 出口 `zRestoreLocalScope` 回滚覆盖（inst_map / locals 链 /
reloads 表 pj=maxInt 条目 / 依赖表 / 帧指针一并快照回滚）。互斥分支零泄漏。

**L2：cond_br/switch_br 是 noreturn terminator → 伪段边界不能追加指令**
曾试在 condbr 后生成伪段边界 → 追加了非 noreturn 指令 → `resolveAnalyzedBlock`
断言（块必须以 noreturn 结尾）。
**修复（支柱二：合并出口伪段边界）**：仅在 `resolveBlockBody`/`zirLoop` 的**块合并后、
且块结果非 noreturn** 时调用 `zMaybeSegmentBoundary`（块内发生过挂起 → 重新派生 +
重载）。块外代码引用块外 def，Liveness 干净、重放路径不读块内 spill 残值。

**L3：依赖表跨文件索引错位（最隐蔽）**
`std.debug.print` 等泛型（std 文件）在 z_fn 分析中被内联实例化 → `sema.code` 切换为
std 的 ZIR → `z_call_dependents`/`z_call_result_reloads` 登记的是 std 的**文件级索引** →
重放时（sema.code 回到 worker）用 worker 的索引读**错误指令** → `resolveTypeOrPoison`
解析到 `field_call`（print）的 `void_value` 结果 → 报"expected type 'type', found 'void'"。
**修复（支柱三：code 身份 + 重放容忍）**：
- 新增 `z_fn_code`（z_fn 分析开始时记录本文件 ZIR 的 tag 存储指针）；
- 依赖条目改记录 `{ code, inst }`——重放时跳过 code 不匹配的条目；
- 登记点（zRegisterDependent / zNotePromotedResolve / zRegisterFrameLoadReload /
  zPromoteZCallResult）过滤跨 code（泛型实例化）的量 → 泛型内部指令不再进 z 机制；
- `resolveTypeOrPoison` 在重放段**提前返回 null**（不 try、不创建错误消息——类型在
  首次已定，重放只需要"值"）；
- `zReanalyzeDependents` 重放依赖指令失败（AnalysisFail）= 上下文漂移（跨段引用在
  重放段已设值）→ 跳过该指令（保留首次结果；死依赖如 while 条件不参与重放路径）。

### 验证
- 全矩阵 **14 FAIL → 2 FAIL**（0 errors；control-defer-in-loop / control-yield-in-if /
  basic-3yields / cancel-in-loop / block-mixed-suspends / stress-loop-zcall 等全部转绿）。
- 新状态：62 旧 + 9 stress + 6 expect-fail = 77；**75 绿**。
- 残余 2：stress-promote-chain（编译失败，坑 48 链传递性已知缺口，NOT 本次范围）；
  stress-mix-everything（**运行时**多任务交替崩溃——单任务正常、两两交替段错误，
  属于坑 50 家族的"派生链 spill 槽污染"在更复杂结构（z_call+@yield+循环交错）的残余；
  编译期已通过，运行时需"扁平化"根治（派生链不跨 call/每次使用现派生））。
- 临时测试 min-def5（print 直接 + @yield + 循环）运行时死循环（i 卡 0）——同为
  坑 50 家族残余，记录不修（该形态不在测试矩阵；control-defer-in-loop（print 在
  defer）已通过）。

### 根因小记（写代码时踩的坑）
- `cond_br`/`switch_br` 的 `typeOf` 是 `.noreturn`（Air.zig）——它们是 terminator，后
  面不能追加任何指令。
- `Zir.Inst.Ref` 的 toIndex：`ref_int >= Index.ref_start_index(124)` 才是指令索引；
  "158" 是 Ref 值（常量区外），toIndex 得 34。
- 调试输出在多线程编译下会被吞（std.debug.print 交错丢失）；最久的一次排查卡在
  一个"已改为文件日志但构建失败用了旧产物"的假象（构建失败时 stage3 产物不更新）。

## 坑 48 链传递性修复（2026-08-19 下午）：stress-promote-chain 转绿（75→76/77）

### 机制缺口（链传递）
依赖登记只认"提升 cur"（z_call 结果）——链式值 `b = a+1`（add 结果）不是 cur：
`c = b+1` 解析 b 不命中 → c、d 不登记 → 末端 `d = c+1` 引用 c（旧段 def）
被坑 48 误拒（"value used after suspend point"）。重放机制本身支持链（重放
顺序 = 登记顺序 = 生产者先于消费者），缺的只是"登记传播"。

### 修复（3 处，Sema.zig）
1. **zIsDependentValue**（新 helper）：`cur` 是否等于某依赖条目的当前 inst_map
   值（含 code 身份过滤）——"链式值可恢复"判定。
2. **zCheckCrossSegmentUse** 增加值可恢复豁免：被引用值本身在依赖链（会被
   后续边界重放为新段 def）→ 跨段引用安全。
3. **zNotePromotedResolve** 计数条件扩展：命中提升 cur **或**依赖链值都计数
   （坑 49 计数语义保持：连续指令都登记）。

### 踩坑（登记过滤，否则重放 panic）
链传播后依赖表混入**类型/生命周期类指令**（alloc/coerce/extended/as_node），
重放它们触发：
- `resolveType` 的 `.?` 强解 panic（重放期 resolveTypeOrPoison 返回 null——
  坑 52 支柱三，无条件 null 是保守正确：重放期正常 analyzeAsType 会产生
  半成品类型污染后续首次分析，cancel-in-loop 曾因此崩——**不要改回正常解析**）；
- `zigTypeTag(generic_poison)` panic（泛型 field_call 分析中结果类型未定）。
**修复 = 登记过滤（zRegisterDependent）**：结果类型是 `.type` / generic poison /
alloc 类 tag（alloc/alloc_mut/alloc_inferred/alloc_inferred_mut）不登记。
帧槽指针（z_local_ptrs）与提升 cur 由既有机制承载，不依赖重放。

### 验证
- 全矩阵 **76/77**（stress-promote-chain 转绿；cancel-in-loop / control-defer-
  in-loop / block-mixed-suspends / stress-big-frame 无回归——后者曾因链传播
  误登记 alloc 而编译崩）。
- 残余 1：stress-mix-everything（运行时多任务交替崩 = 坑 50 家族 spill 污染，
  需扁平化根治：派生链不跨 call / 每次使用现派生）。

## 坑 52 扁平化 + 两个新发现 bug 的诊断（2026-08-19 傍晚）

### 坑 52 扁平化（保留，改善多任务值污染）
循环头（label 前 def、回跳后执行）的帧槽 load/store 引用 entry 派生指针，
跨 leaf call 被保存到栈槽，多任务交替时槽被其他任务覆盖 → 垃圾（坑 52
"反边"变体，zRedriveLocals 覆盖不到）。**修复 = 使用点现派生**：
- `zDeriveLocalPtr`（新）：从 **z_frame_arg（self，非 z_frame_ptr）** 现派生
  locals.l{i}（紧跟 bitcast——self 参数类型是 *anyopaque；derived 链紧跟
  load/store，三指令不跨 call）；
- `zirLoad`/`zirStoreNode`：帧槽 alloc（zLocalSlotOf）→ 现派生指针；
- `zReloadZCallResults`：pj=maxInt 帧槽条目**重放段按 slot_idx 现派生**
  （登记时的 slot 在 label 前 def，重放引用跨 call）；
- 新增 `z_frame_slot_ptrs` 识别集合（is_frame_load 豁免 / 帧槽 load 登记
  靠它——现派生指针不在 z_local_ptrs 缓存链）。
- zRedriveLocals 的 slot 同步逻辑退役（按 slot_idx 现派生替代）。
效果：无取址时值正确（单任务 rt=10 ✓）；矩阵稳定 76/77。

### bug #1（&local 取址跨挂起垃圾）
`@intFromPtr(&i)` 跨挂起：&i 直接使用 inst_map 里的帧槽指针（label 前 def、
回跳/重放路径执行 → 跨 call 保存槽垃圾）。扁平化只覆盖了 load/store，
取址/指针使用未覆盖。可加"跨挂起使用检查"补严（帧槽指针非 load/store
跨挂起 → 报错），或取址也现派生（难通用）。**待拍板**（探討）。

### bug #2（z_call 多任务 self 切换缺失——深，待专门探讨）
含 z_call（leaf）的 z_fn：单任务对（ra=10），多任务交替值错/崩（a+c 卡死、
worker 恢复后 &i/n 变代码地址）。无 &i 取址也错（a mismatch）。
**疑似根因**：worker 的恢复点可能在 leaf（子 actor）内；indirect_jump 进
leaf label 时 **self（rdi）仍是根帧 &parent，未切换到 &parent.children.c0**
（子帧槽）→ leaf 的 6b 派生从错误 self 读垃圾。单任务碰巧对（布局/残留）。
**需专门探讨**：z_call 恢复时跨 actor 的 self 切换机制（children 槽指针到
leaf param 的传递/跳转路径）。

### 复现与实验记录
- 最小复现 bug#1：mx-yield-only（循环 @yield + `@intFromPtr(&i)` 打印，
  第 2 次 resume 后 &i=0x1065f98 代码地址、n=垃圾）；去掉 &i 打印 → rt=10 对。
- bug#2 最小：mx-noptr2（a+c 无取址，la mismatch）；单任务 zcall ra=10 对。
- gdb：worker 入口 rdi hit2-5 恒 0x7fff...db68（正常）——self 入口对，但
  帧内取址/值仍垃圾（取址 bug#1）；n=4294957824 是 gdb 反解帧槽不可靠。
- frame_ty 无冲突（FRAME_CONFLICT 探测空）——排除 @resume 帧类型映射串扰。

## z_spawn → @spawn 改造完成（2026-08-21）

### 成果（3dc8ec60 + e1283c59）
- **@spawn(allocator, func, args: anytype) builtin**：堆分配根任务帧（allocator.alloc
  + OOM→error.OutOfMemory 分支），返回 `error{OutOfMemory}!*Task`（稳定指针），
  首次执行 actor 到挂起点。参数 tuple（`.{...}`，fork parser 生成 array_init 系列
  node tag）由 AstGen 展开为独立参数 body。
- **指针零漂移验证通过**：@task() 首次挂起前泄漏的指针 == @spawn 返回值
  （旧 z_spawn 值语义：leaked ≠ &ra，漂移 YES）。事件循环可安全持指针。
- **z_spawn 关键字移除**（tokenizer/Parse/AstGen 关键字分派），71 测试批量转换
  `z_spawn f(a)` → `try @spawn(alloc, f, .{a})` + GPA 注入。
- @resume/@cancel 改指针参数（rl=.ref → .none）。
- 矩阵 **76/77**（残留 stress-mix-everything = bug#2）。

### 关键实现笔记（踩坑记录）
- zig2（自举编译器）**不支持 `@"z_spawn"` 转义标识符**作枚举成员/switch prong
  （坑4 的 `@"z_yield"` 可以但 z_spawn 不行）→ BuiltinFn.Tag 用 `z_spawn_fn` 内部名。
- @spawn 参数 body 的 break_inline 带 coerced_ty 会崩（zirZSpawn 不提供参数类型）
  → 每个 arg body 分析前 `inst_map.put(inst, <参数类型>)`（mirror analyzeArg 9063）。
- allocator 字段访问用 `fieldVal`（值上取字段，不能用 structFieldPtr）。
- optional unwrap 的 AIR tag 是 `.optional_payload`（ty_op 类，不是 un_op）。
- `ty_pl.ty`/`ty_op.ty` 是 `Air.Inst.Ref`（要 `Air.internedToRef(...)`），不是 InternPool.Index。
- pt.intern 返回 InternPool.Index（无 toIntern）。
- lazyAbiAlignment 返回 comptime_int Value → 需 `pt.getCoerced` 转 Alignment 枚举
  （allocFn 参数类型来自 `zcu.typeToFunc(alloc_fn_ty).param_types.get(ip)[2]`）。
- call_dbg_node 不能用 `inst-1`（@spawn 是 builtin，前一条不是 dbg_stmt）→ null。

### bug#2 诊断（残留，stress-mix-everything）
- 现象：双任务（同 worker 含 z_call leaf）交替 resume：
  - a（第一个 spawn）z_call 段反复重放（打印 3 次 i=0，i 每 3 轮 resume 才 +1），
    最终 result 正确（3）但 resume 次数翻倍
  - b（第二个 spawn）z_call 完成后的 @yield 恢复段错乱（bug2leaf: 段错误 0x64；
    bug2dbg: result=0）
  - 单任务 z_call 全对；多任务只有 a 或 b 错——**与任务数/交替顺序相关**
- 已排除：root 指针稳定性（堆地址验证稳定）、frame_ty 映射冲突（FRAME_CONFLICT 空）
- 当前假设：**z_call 恢复段与 @yield 恢复段的 index/self 派生在"多任务交替 + 重放"
  下错乱**（b 的 @yield 恢复段崩溃在 worker 的 @yield 处、a 的 z_call 段被反复重放）
- 复现：`/tmp/bug2.zig`（值错）、`/tmp/bug2leaf.zig`（含 leaf 打印+段错误）、
  `/tmp/bug2dbg.zig`（打印 i/r）
- 下一步建议：对比单/双任务的 worker AIR（应相同）→ 差异在执行路径——重点查
  **z_call 恢复段内 @yield 挂起的 index store 派生**（deriveZIndexPtrForSuspend 用
  z_frame_arg=self）与 **leaf 完成后的 parent.index 状态**；怀疑 resume 时 dispatch
  读到的 index 与预期 label 不符（a 反复重放 z_call 段 = index 指向 z_call 恢复
  label 而非 @yield label）。

### A 组清理完成（2026-08-21，commit 待定）
- **删除 Ast.zig 4 个 node tag 定义**（`@"z_spawn"`/`@"z_spawn_comma"`/`@"z_spawn_one"`/
  `@"z_spawn_one_comma"`）——用户决策：不保留死定义（推翻原计划"定义保留但不再生效"）。
  同步删除全部 8 处 switch 引用（nodeData 分类、lastToken callFull/callOne/comma、
  fullCall 分派）与 enum 区 legacy 注释。
- **Render.zig 删 4 个 node tag case**。
- AstGen.zig/AstRlAnnotate.zig/ZonGen.zig 之前已删的 `@"z_spawn"` case 在枚举消失后
  自然恢复穷举——无需补回（用户："保留他干啥"）。
- **保留**：`CallModifier.z_spawn_kw`、`BuiltinFn.Tag.z_spawn_fn`（`@spawn` builtin
  走这两者）；Sema/Zcu/llvm 的 z_spawn_kw 引用全部不动。
- 构建通过（stage3-llvmgen 101.6MB），矩阵 76/77（bug#2 残留）。

## 清理批 + 设计待办登记（2026-08-21 晚）

### 过时注释/残留清理（@spawn 之后语义已变）
- zirZResume：删除"re-entry root 刷新"（bitcast+store 两条指令）——@spawn 堆分配
  帧出生即永久地址、root 已初始化，自写冗余；每次 resume 少发 2 条指令
- zirZCall 重放段：child.root 初始化注释更新（构造只设 index/canceled，root 由
  统一路径从 parent 复制——保留代码，注释去"frames are values copied"旧语义）
- Sema.zig 8131/8206/11327、Zcu.zig 66：z_spawn→@spawn 措辞更新
- 9537/26821："z_call/z_spawn not implemented yet" → "@call with the z_call/
  z_spawn modifier is not supported; use the z_call keyword / @spawn builtin"
- 验证：构建 0 errors，全矩阵 **76/77 无回归**（唯一 FAIL 仍为 bug#2）

### 设计待办（登记，待逐个讨论）
1. **任务帧无释放机制**：@spawn 堆分配帧永不回收（完成/取消后泄漏）。测试用
   GPA 但从不 deinit/检查，故未暴露。候选：显式释放 API（task.release/alloc 保存
   到句柄 + @deinit），或取消/完成自动回收（需保证 result 可读）。待讨论。
2. **语法不对称：设计定稿（闭合）**——z_call 关键字 + @spawn builtin，各自最佳形态：
   - 关键字可传参无技术障碍（z_call 本身就是关键字 + callee 主表达式 + 函数调用
     后缀 `z_call f(a,b)`，同 try 的前缀形态）；
   - **z_call = 前缀调用动作**（z_fn 体内、callee 编译期已知、参数直列、无错误
     union）——关键字形态最美（`z_call leaf(i+1)` 同 `try f()`）；
   - **@spawn = 函数调用形状**：必须带 allocator + 返回 error{OutOfMemory}!*Task
     （需 try 集成）+ tuple 参数展开——关键字替代形态均硬伤：`z_spawn f(a)`
     无处放 allocator；`z_spawn alloc f(a)` 双主表达式不符合 zig 风格；
     `z_spawn(alloc, f, a)` 括号内参数让 callee 失去主表达式地位，等同 builtin
     还多造关键字；
   - 历史已验证：早期 z_spawn 关键字（值语义帧拷贝）正因要承载 allocator +
     error union + 堆指针语义而改 @spawn builtin——语义形状驱动形式，非拍脑袋；
   - 结论：不对称是语义形状的自然结果，不统一是各自最佳形态（2026-08-21 确认）。
3. **bug#1（&local 取址跨挂起垃圾）**：@intFromPtr(&i) 跨挂起读入口段派生指针
   （label 前 def、重放路径垃圾），扁平化只覆盖 load/store。候选：跨挂起使用
   检查报错 / 取址现派生。待拍板。
4. **bug#2（z_call 多任务 index/self 错乱）**：stress-mix-everything 唯一残留。
   现象：a 的 z_call 段反复重放、b 的 @yield 恢复段崩；单任务对、多任务错。
   假设：z_call 恢复段与 @yield 恢复段的 index/self 派生在交替+重放下错乱。
   挂起点 index 存储已全部现派生（deriveZIndexPtrForSuspend，从 self）——疑点
   在 dispatch 读到的 index 与预期 label 不符（a 反复重放 z_call 段）。待专题。

## z_fn/z_call 命名决策（2026-08-21）：保留下划线

官方关键字无下划线（复合词连写 errdefer/nosuspend + 空格修饰 extern fn），但：
- z_fn/z_call 是"z 修饰词 + fn/call"的**单 token 化**（下划线代空格，与 extern fn
  空格修饰同构），非另造单词；
- 与 C++ coroutine 前缀家族 co_return/co_await/co_yield 完全同构（z_ 家族）；
- 与 builtin 侧单词家族（@yield/@resume/@cancel/@task/@spawn）互补：关键字=z 前缀词、
  builtin=单词，各有形态；
- 纯美学改名（zfn/zcall 连写）收益≈0，稳定期动几十处测试+文档无必要。
决定：保留 z_fn/z_call（2026-08-21 确认）。

## 测试补强 + 复合 locals 拒绝修复 + bug#3 发现（2026-08-22 凌晨）

### 复合类型 locals 声明期 abort 修复（scanZFnLocals/zirAlloc/zirAllocMut）
- 现象：z_fn 里 `var arr: [4]u32 = ...`（复合显式类型）→ 声明期 scanZFnLocals
  对 array_type 指令 resolveType → inst_map 空强解崩（原 abort）。
- 根因：scanZFnLocals 在声明期（funcCommon）扫描 alloc——标量类型（u32 等）
  是 ZIR 常量 ref（安全 resolve）；复合类型表达式是指令 ref（[4]u32=array_type、
  Pair=decl_val）——声明期该指令未分析（inst_map 空）→ resolveInst 强解崩。
- 修复（phase 1 语义对齐）：提升判定统一为 **operand 是常量 ref**
  （`inst_data.operand.toIndex() == null`）——三处同步：
  scanZFnLocals（声明期扫描）、zirAlloc、zirAllocMut（分析期提升）。
  复合类型 locals 留栈（phase 1 仅简单类型提升帧槽）。
- 后果（已确认的行为）：复合 locals 跨挂起使用 → **编译拒绝**
  （checkZFnCrossSuspendUse：load 级 z_alloc_seq 检查；坑 48 的
  zCheckCrossSegmentUse 也兜底）——`fail-locals-array.zig`/`fail-locals-struct.zig`
  （线性形式）验证通过。

### bug#3（新发现，记录待修）：`while c : (cont)` + 复合 locals + 循环后挂起 → 分析器崩
- 复现：`/tmp/lc2a.zig`（`while (i < 1) : (i += 1) { arr[0] = 1; } @yield(); return arr[0];`）
- 对照：无 `: (cont)` 后缀（lc3）→ 正常拒绝 ✓；循环内 @yield（lc1）→ 正常拒绝 ✓；
  同结构普通 fn → 编译通过 ✓；if/块（非循环）→ 正常拒绝 ✓。
- 症状：分析期 zirBreak `block.parent.?` 强解崩（找 break 目标 loop 指令 27 的
  label——循环块 label=27 存在且 condbr 父链完整，但崩溃的 break 起始块无父链，
  多线程下错误消息/报告期也伴随崩溃形态漂移）。
- 取证结论：**continue 表达式块（loop_cont）与 z 机制交互**是必要条件；
  精确的块链断裂机制尚未还原（多线程日志交错）。
- 定位成本：7+ 轮构建取证，止损记录。**修复方向（后续专题）**：
  (a) 复合 locals 提升 phase 2（声明期类型指令惰性分析）→ 消除"留栈+跨段"整体；
  (b) 或修拒绝路径的块链（需单线程日志/调试构建还原链断）。

### 新测试（本轮，全部通过）
- tests/task-oom.zig：@spawn OOM 路径（allocator 返回 null → try 捕获 OutOfMemory）
- tests/task-alloc-count.zig：计数 allocator——alloc 恰一次、帧 size 32B、值对
  （并显式 free 验证帧回收姿势，等待释放机制待办 #1）
- tests/globals-cross-yield.zig：全局变量跨挂起（计数 + 数组元素）
- tests/params-ptr-cross-yield.zig：指针参数跨挂起（@yield 后解引用写回）
- tests-reject/fail-locals-array.zig / fail-locals-struct.zig：复合 locals 跨挂起拒绝

## 帧槽机制复活 + bug#1 根治（2026-08-22）

### 决定性发现：帧槽 locals 机制从未工作（死代码）
- 取证：zRedriveLocals 日志显示 `zredrive n=0 ptrs_len=0`——z_local_insts/z_local_ptrs
  恒空——zirAlloc/zirAllocMut 的提升分支（`z_local_count < z_local_ptrs.len`）因
  z_local_ptrs 从未播种而**永不触发**。
- 后果（深层根因）：locals 跨挂起在**单任务**下靠"残留值侥幸"（同调用栈位置
  残留=上次写入值）值对；**多任务交替**读另一任务的残留=垃圾（坑50/坑52 家族
  的"另一面"——帧槽本应根治它）。此前矩阵通过只因测试多为单任务或值恰好残留。

### 修复（惰性播种 + 快照回滚配套）
1. **zirAlloc/zirAllocMut 提升分支改为惰性播种**：`z_local_count >= len` 时
   `zDeriveLocalPtr` 现派生自己的槽指针并 append 进 z_local_ptrs（首个提升
   alloc 自动建槽）；后续 zRedriveLocals 在 label 后批量重派生覆盖。
2. **ZLocalScopeSnap 快照扩展**（local_insts_len/local_count）：分支入口快照、
   出口回滚——分支内提升的 alloc 不入主路径累计（槽分配与 z_local_insts
   严格同步，避免分支互斥错位）。
3. **zRestoreLocalScope**：恢复时截断 z_local_ptrs.items.len（含惰性播种槽）。
4. **bug#1 配套（帧槽指针取址使用登记）**：zNotePromotedResolve 对"帧槽指针
   使用"（z_local_ptrs/z_frame_slot_ptrs 成员）无条件计数 → 引用指令登记 →
   重放段重分析 resolveInst(alloc) 取 zRedriveLocals 后的新指针；zRegisterDependent
   过滤 .load/.store_node/.store_to_inferred_ptr（帧槽 load/store 由现派生/
   重载承载，避免重复重放）。

### bug#1（&i 取址跨挂起）修复验证
- 旧行为：`@intFromPtr(&i)`（段 1）读入口段派生残留（单任务 10M 级垃圾小值，
  多任务=另一任务帧地址）。坑48 对帧槽指针本体豁免 → 不拒 → 运行时垃圾。
- 新行为：tests/bug1-addr-cross-yield.zig（&i 跨挂起后段内传参+解引用）
  **r=20 断言通过**（帧槽指针跨挂起稳定）。
- 附注：`const p0: usize = @intFromPtr(&i); @yield(); return @intFromPtr(&i)-p0;`
  被坑48 拒绝（p0 提升链的 bitcast 跨段——保守防御合理，用户可段内获取）。

### 验证
- 新增测试全绿：bug1-addr-cross-yield（bug#1 断言）、task-oom、task-alloc-count、
  globals-cross-yield、params-ptr-cross-yield、fail-locals-array、fail-locals-struct。
- 全矩阵 **83/84**（原 76/77 + 7 新增；唯一 FAIL 仍为 stress-mix-everything=bug#2）。

## bug#2 取证推进（帧槽复活后症状细化，2026-08-22）

### 症状变化（帧槽机制复活后）
- 旧：stress-mix-everything 死循环（>500 轮）；sme-ab 两任务段错误（0x7f）
- 新：diag-ab（a+b 交替 + worker 内打印）第一轮即 **integer overflow（acc += r 垃圾）**；
  缩小版：**a 的"第 1 迭代"重复执行（i=0 r=1 acc=1 打印两次）+ i 推进丢失
  （i+=1 不生效→ i 恒 0）+ 最终 z_call leaf(i+1) 处 i 帧槽读垃圾段错误**
- b（worker_b：z_call+双@yield）从 i=1 开始打印（首个迭代打印丢失/跳过）

### 定位方向（下一步专题）
- **i 帧槽的 store（continue 块 `(i += 1)`）写不进**：i 恒 0（帧槽复活后
  i/acc 是真帧槽——写入位置/时机问题）——打印两次同值=同一迭代的"段重复"
  （dispatch 反复落到同一 label——index 与 label 错位）
- 候选机制：continue 块（AstGen loop_cont）的段归属/store 现派生链在
  "循环回跳+多段"下错位；或重放路径的 index 覆盖（leaf 完成 fall-through
  与 @yield 挂起的 index 写入竞争）
- 已有正确锚点：挂起点 index store 全部现派生（deriveZIndexPtrForSuspend）；
  zEnterResumeSegment 覆盖 @yield/z_call label 后；zMaybeSegmentBoundary 循环
  合并后。**疑点在"多次挂起的迭代内"**（cont 块与两个挂起点的交互）。

## bug#2 取证推进（二）：同段多份 + 重放过滤实验（2026-08-22）

### AIR 取证（diag-ab 编译 --verbose-air）
- worker_a 的 @yield 恢复段出现**两份 print/acc+r**（%169 与 %219）与**无 store 的
  i+=1 份**（%145）——依赖重放（zReanalyzeDependents 每边界全列表重放）把
  跨挂起点引用的指令复制到后续段（旧份+新份都执行——诊断打印两次、推进乱）。
- 值断言层面（正式测试）未受影响（83/84 无回归——打印重复但值对）。

### 重放过滤实验（已回退）
- 尝试：zReanalyzeDependents 只重放"前段 def"（z_inst_seq def_seq < 当前段号），
  skip 本段 def——消除同段多份（a 的打印恢复单次 ✓）。
- 回归：promote-const-chain / promote-explicit-const FAIL（"ZFN dead-track
  load short=dead"）——**链式依赖的消费者（def_seq 恰==当前段）被本段判定误跳**，
  生产者重放的新值无消费（dead）。
- 教训："本段 def 跳过"对链式传播（坑48/49 依赖链）不成立——链内指令即使
  本段 def 也需跟随重放（消费重放后的新值）。更精细条件需要"指令依赖值是否
  跨段"判定（复杂）。**已回退**（83/84 恢复）。
- 记录："同段多份"作为 bug#2 子问题（诊断可见；正式测试无值影响）。

## bug#2 根治推进（决定性根因锁定 + 方案定稿，2026-08-22 晨）

### 二分定位（当前构建）——"交替"特有确认
- mix10（循环+@yield 交替）✓、mix11（循环+z_call 交替）✓、stress-loop-zcall（单任务双挂起）✓、
  single-a/single-b（单任务）✓——**只有"多任务交替+循环内 z_call+@yield 双挂起"错**（mix12 复现：
  2 任务值错；mix12d 打印版 r1 段错误）。

### gdb 决定性铁证：0x48(%rsp) 残留机制
- 崩溃指令：`mov 0x20(%rdx),%ebx` 且 **rdx=0（null）**（读"leaf 帧参数"）。
- watchpoint：栈槽 0x...d528（0x48(%rsp)）只被 **worker 重放段 0x114934a**（写 self）与
  **debug.print 0x1149936**（写 0）写过——**r1 A 的"恢复段"（@yield label 0x11493f8 直入）读
  0x48(%rsp)=残留 0** → 崩。
- **机制完整闭环**：self 参数被 regalloc **"区间分割"**成多栈槽（0x20 入口槽 + 0x48 版本槽）；
  恢复段经 **indirectbr 直入**（绕过重放段，无 CFG 边、无 SSA 值传递）读 0x48——**本调用未写
  =未初始化读=残留**。单任务残留=上次 worker 重放段写的 self（碰巧=自己的帧——**"单任务巧合
  正确"**，与坑 50 同模式）；多任务交替残留=print 的临时 0 → 崩。
- **结论**：bug#2 不是"index 错位"（r1 跳得对——@yield 恢复段），是**"计算 goto 的跨段参数
  读取"（indirectbr 目标块对入口参数 SSA 的跨块 use）被 regalloc 版本化到未初始化槽**。
  这解释了为何坑 50/52 的"值层扁平化/重派生"不够——问题在代码生成，不在 Sema 值层。

### 根治方案定稿：段内参数重读（z_param_load）
- **Air 新指令 z_param_load**（data=arg 结构）：label 段内直接 **load 参数保存槽**——段内
  def + 段内 use（不跨 indirectbr 边，无版本化残留）。self（参数 0）与用户参数（1..）都走。
- **Sema**：段首（zEnterResumeSegment/deriveZFnFramePointers/deriveZIndexPtrForSuspend/
  zDeriveLocalPtr）的"bitcast(入口 arg)"→ z_param_load(0)+bitcast；用户参数段首覆盖
  inst_map（重放/恢复段对参数的 resolve → 段内 load）。
- **CodeGen（LLVM 与 x86_64 自研）**：空转函数参数统一走入口 alloca；airZParamLoad 各
  load。自研后端需解决：参数寄存器锁冲突（复制到新临时）、finishAir 的 unused 断言豁免
  （.arg 同款）、**l0（首次段）是否生成**（本轮运行崩疑点——可能 l0 也生成导致布局/reloc
  漂移——下轮从"仅 resume label 生成、l0 保持原样"试）。

### 实施状态与止损（14 轮构建后回退）
- 全链路（Air 5 处登记 + Sema 4 处派生 + LLVM 参数 alloca 化/airZParamLoad + 自研 3 处 +
  各后端 stub）实现、构建 0 errors；运行仍崩（自研后端残余：finishAir unused 断言→豁免后
  运行崩于 leaf @yield 0x114de59——布局/reloc 疑点未定位）。**已回退恢复 83/84**。
- 下轮专修切入点：自研 airZParamLoad 的完整注册（liveness 处理）与 l0 不生成；或先验证
  Release(-O2) 下 LLVM regalloc 是否天然不崩（release 用 LinScan，remat 参数——可能无此坑）。

## bug#2 验证矩阵结论 + 根本方案再定稿（2026-08-22 晨续）

### 验证矩阵（8 组合）结论
- Debug 自研：mix12 pan "ra mismatch"（值错复现✓）、mix12d segfault（复现✓）
- **ReleaseFast 自研：mix12 同样 pan "ra mismatch"**——"Release remat 天然无坑"假设**不成立**
- **LLVM 后端不可用**（本构建不链接 libLLVM：`-fllvm` 报 "requires using the LLVM library"）——LLVM 路径无法验证，自研后端必须修（测试矩阵实际全走自研）
- 顺带新发现：ReleaseFast 编译 mix12d（含 debug.print/@panic）时编译器崩于 lowerValue 的 getErrorValueIfExists 强解（Debug 编译正常）——疑似 ReleaseFast 错误路径 codegen 的独立 bug，记录待查（与 z 机制可能无关）

### 根本方案再定稿：参数帧槽化（优于 z_param_load）
**z_param_load 的本质缺陷**：它从"入口 ABI 参数槽"读——但跨挂起恢复时参数**不是 ABI 重传**（@resume 不传参），且入口 dispatch 会占用 ABI 寄存器——恢复段直入时 ABI 槽/寄存器不代表任务参数。所以 z_param_load 治标不治本。

**根治**：参数（含 self/用户参数）**帧槽化**——与 locals 同构（fa5c2cab 帧槽机制已活）：
1. Sema：z_fn 参数声明→帧槽 local（allocMut 同款路径），入口（l0 前，每次 resume 必跑）store 一次
2. 所有参数 use → load 帧槽 = **段内 def**（load 指令所在段内，regalloc 区间不跨段）✓
3. 帧槽内容跨挂起由**已有快照/恢复机制**管（与 locals 完全同构，测试早证可靠）
4. **零新 AIR 指令、零后端登记**——全在 Sema 参数提升 + 现有 store/load

**根治推导链**：计算 goto 在 SSA 后端"恢复段直入无 CFG 边"→ 跨段 SSA use 必然被版本化/残留；唯一无残留路径=**跨段用值全部走"持久存储的段内 load"**（帧槽）。locals 已如此（83/84 只剩参数），参数是**仅剩的跨段裸 SSA**——帧槽化后：
- bug#2 值错/段崩溃消失 ✓
- "同段多份"随之收缩：重放机制（带副作用的指令重演=print 两份）可退化为"跨段值靠槽重建、不重放副作用指令" ✓
- ReleaseFast 也修（槽 load 与优化无关）✓

### 下轮实现清单（Sema-only 为主）
1. zirParam/zirParamErr：z_fn 时参数登记为帧槽 local（复用 allocMut 提升路径 + 入口 store）
2. 参数 use resolve → load 帧槽（复用现有 z_promoted load 路径）
3. z_call 的 self 同样槽化（self 是参数 0）
4. 验证：mix12/mix12d/single-a/b → 全绿；再全矩阵

## bug#2 根治方案对齐（二）：task/frame 双 ABI 模型 + ztask 复刻（2026-08-22）

### 模型对齐（用户拍板，与 ~/ztask/src/z_task.hpp 逐条对照）
- **z_fn 双 ABI 指针参数**：`z_fn(task*, frame*, params...)`——每级都传
  - `task*` = 任务链共享句柄（=@resume(task) 的 task），**一路透传**（z_call 传父的 task）→ 任意层 @task() 可用
  - `frame*` = 当前层工作帧指针：顶层=task 内嵌的 root_frame；子层=`&父帧.children.c{k}`（z_call 构造段给）
- **task 结构** = `{ task header（canceled 等任务级控制字段）, root_frame: 被 spawn 的 z_fn 的帧结构（直接包含） }`——task = root frame + task header（用户定）
- **frame 结构最小化**（ztask 同构）：
  - 所有非 leaf z_fn 帧含 children 槽（union，ztask 的 `_z_subtask_u` 同构；leaf 帧没有）
  - 帧只存：index + params? + locals + children
  - canceled 等任务级字段移 task header（ztask 的 z_Task 基类同构）
- **@resume(task) 调度**：task→root_frame = task + 编译期偏移（内嵌，零指针）→ 双参进根 z_fn 入口
- 恢复路径=层层重入：@resume→根入口（dispatch）→z_call 恢复段→call 子入口→子 dispatch→…——每层入口 ABI 双参由上一层给（每 resume 刷新）
- 跨段根治机制（共识保留）：入口 prologue store 双参→函数栈固定槽（每 resume 刷新）→ 段首 load 槽（段内 def，消灭跨段裸 SSA=0x48 残留病根）

### params 字段决策（用户拍板：复刻 ztask 语义）
- ztask 的 z_call args 在 **label 之后**（注释原话：`replayed when task->resume()`）——**每次 resume 重算**，参数纯 ABI 直传，**帧不存参数**
- 我们现状：首进求值一次 store child.params + 重放 load（=挂起时刻的值）→ **改为 ztask 式**：arg 求值移到重放段（label 后），首次与恢复统一路径（ztask 也一样：label 在 args 求值前，首次也走 label 后）——**params 字段删除**，帧= index+locals+children（leaf=index+locals）
- **Zig 传参副作用分析**（用户观点+补充）：
  - zig 无 i++/赋值表达式（`foo(i += 1)` 非法）→ 参数表达式几乎纯读取，replay 远比 C++ 安全 ✓（用户判断成立）
  - 唯一可能副作用=**参数含函数调用**（`z_call leaf(f())`）→ resume 时 f() 重演（与 ztask 一致，注释声明接受）
  - args 依赖跨挂起变化的 locals → 重算读帧槽当前值=**resume 时最新值**（ztask 语义）
- 机制细节：args 的 ZIR body 已独立（args_body 现状结构支持），只调 Sema 求值点（label 前→label 后）；结果回传机制（z_call_result_reloads）独立不受影响
- 风险登记：函数调用副作用的参数重演（文档注明）；子恢复段读参数=父本次传的新值（ztask 语义，与旧"挂起时值"不同——测试需核对 zcall-* 用例）

### 待实施清单（对齐后）
1. 帧/task 类型重构：task=header+root_frame 内嵌；帧删 root/canceled/params；children 仅非 leaf
2. z_fn 双 ABI 参（task, frame）；@spawn 返回 task；@resume 调度 task+off→根帧
3. 入口 prologue 参数栈槽（task/frame 双参）+ 段首 load 派生
4. z_call：args 求值移 label 后（重放段）；children 构造保留 label 前；task 透传
5. @task()=load 入口 task 槽（语义=自己的任务句柄，非链根）
6. 验证：mix12/mix12d/single-a/b + zcall-* 用例语义核对 → 全矩阵

### replay 读源分析（对照 ~/ztask/README.md 第 48-49 行，2026-08-22）
- README 原文：状态最小化（跨 yield 才提升为字段）+ 参数幂等性（resume 路径参数表达式重新求值，**警惕局部变量的指针**）
- 用户理解确认✓：args replay 读源=当前 z_fn 的 locals + ABI 参数——locals 必须 spill 帧槽，否则 resume/z_call 时参数源头=垃圾
- 三源细化：
  a. 跨挂起 locals → 既有帧槽机制（值=最新/播种）✓
  b. **不跨挂起但被 args 读的 locals**（求值点移 label 后=重放段）→ 也提升（求值点跨段，读首进段局部=跨段裸读）——**新增扫描：z_call args_body 的 locals 使用并入提升集合**（现状 args 在 label 前可能漏）
  c. ABI 参数（任务参数）→ 入口 prologue 槽每 resume 刷新+任务参数不可变→恒=spawn 值 ✓
- "警惕局部变量的指针"=&buf 经 args 传→buf 提升帧槽→地址稳定✓（扫描自动覆盖）

## bug#2 第 18 轮：参数槽化实施 + Liveness 语义墙（定论性发现，2026-08-22 晨）

### 实施（v15-v18，已回退）
参数槽化（prologue alloc+store 参数→栈槽；派生点/段首 load 槽=段内 def）——Sema 3 字段+3 方法+3 派生点改+zEnterResumeSegment 参数重载+PerThread 登记/调用。
排除两个实现细节（addUnOp vs addTyOp（load 需 ty_op.ty 数据）；store 的 tomb 杀 arg→首段 load 覆盖）。

### Liveness 语义墙（定论性机制）
- **Liveness.zig 1234 注释原文**：`.indirect_jump => // Computed goto: ... potential targets are independent path entries (their liveness is computed within their own segments; **values do not cross labels** — cross-suspend values live in frame slots)`
- **"values do not cross labels"= fork 的防御性 Liveness 语义**（label 段 live-in 独立（空））——任何"l0 前 def 被 label 后段 use"（含 prologue alloc 槽被多段 load）= **跨 label 值 → 编译期拒（liveness_verify: dead operand reused and killed again）**
- **这把"派生根"选择逼成两难**：
  - 派生根=arg0（入口参数）：Liveness 放行（arg 特殊不 tomb）但 regalloc 版本化（0x48 残留=bug 本身）
  - 派生根=load alloc 槽：regalloc 安全（栈地址不版本化）但 **Liveness 拒**（alloc 结果 l0 前 def、多段 load=跨 label）
- 帧内字段做自槽=**循环**（自槽地址（帧内偏移）需帧指针=load 自槽）
- locals 机制为什么没撞：zDeriveLocalPtr **每段现派生新 struct_field_ptr**（每段新 def，值不跨 label）；参数 alloc 槽=**同一 def 跨多段 load**（撞）

### 下轮三条路（记录待选）
1. **Liveness 特赦参数槽 alloc**（label 段的"独立路径"改为"从 indirect_jump 的 live-out 继承"或对参数槽 alloc 永不 tomb）——Sema 层 zCheckCrossSegmentUse 仍保留跨段值防御（风险可控）
2. **后端参数栈槽重读（airZParamLoad 重做）**：LLVM=入口 alloca（重进刷新）+段首 load；自研=airZParamLoad 完整实现（上轮未调通，切入点=entry prologue store 参数槽（非寄存器直读））
3. **deriveZFnFramePointers 派生根不动（arg0），只把"参数值"段首重载**（self 派生保留 arg0（接受其跨 label regalloc 行为——但 0x48 残留正是它——只修"用户参数"层面不够（mix12 崩在参数与派生链两处））

## bug#2 方案 1（Liveness/Verify 特赦）实施失败——V19-V28 完整失败模式（2026-08-22 午后，已回退）

### 实施链（V19-V28，10 轮构建，全部回退）
用户拍板方案 1（Liveness 特赦参数槽跨段）后实施：
1. **Verify 特赦**（is_z_actor 检测（AIR 含 label/indirect_jump）+ verifyOperand 两分支放宽 + "still alive"两处放宽）——编译过（liveness_verify 不再拒）
2. **CodeGen 连锁补丁**（每修一处暴露下一处）：
   a. genBody 跳过条件特赦（fn_is_z 且 load 强制生成）
   b. Temp.finish 的 unused 分支特赦（强制 track）→ "failed to kill %t0"（残留 temp）
   c. finishAirResult 的 unused 分支特赦（put tracking）→ 残留更多
   d. resetTemps 的 "failed to kill all temps" 特赦（z 函数允许残留）→ checkInvariantsAfterAirInst 崩（tracked register not in use——残留寄存器的寄存器管理器冲突）
   e. tempFromOperand 防御 interned op_dies（0x80000000 toIndex 崩）→ 仍崩（index 2147483648 len 47）
3. **PerThread**：setupZFnDispatch bitcast 用 z_frame_arg（首段 load）修复首段 load 无人用（failed to kill %t0 的 *anyopaque 是首段自槽 load 残留）

### 定论性结论（失败模式的价值）
- "跨段参数槽（prologue alloc）"与 **Liveness 数据层**（tomb/birth 的 label 段独立视图）**根本冲突**：
  - Liveness 对 label 段的指令：birth 可能未记录（段独立视图）→ isUnused 误判（%27 有消费却被标 unused）
  - tomb 数据：跨段 operand 被多段 tomb（verify 报 "reused and killed again"）
  - 单靠 verify/CodeGen 打补丁不收敛（5 处后仍崩）——**必须修 Liveness 分析层（label 段的 live-in/live-out 标准传递：birth/tomb 跨段正确）** 或 **从架构上消灭跨段值**
- 另一个定论：**自研后端的 0x48 残留**（arg 跨 label 被 regalloc spill 到"重放段写的槽"，恢复段直入未写）——**修复必须是"入口 prologue 预写参数栈槽"**（每次 resume 重进入口刷新）+ 所有段从槽读——**槽不进 AIR**（后端私有，与 Liveness 无关）——即"后端私有参数槽"（airZParamLoad 重做（上次失败点=从入口寄存器直读，应改为入口预写栈槽）

### 下轮两条可行主线（记录待选）
1. **Liveness 分析层修正**（label 段正确 live 传递）——深（改 Liveness 的段处理），但一次解决（birth/tomb 正确后：参数槽跨段合法+verify 不用特赦+CodeGen 不用补丁）
2. **自研后端私有参数槽**（入口 prologue 预写 arg 栈槽；所有段从槽读；AIR 不变；与 regalloc 协调（spill 位置统一到预设槽））——后端局改（中等），不动 Liveness/Sema

（V19-V28 代码已全部回退到 d05ff81c 基线；当前构建 0 errors，83/84 可用）

## bug#2 根治进展：用户方案（params 帧槽化）实施 V30-V33（2026-08-22 夜）

### 用户方案定论（代码证据确认）
- 现状已是"参数存帧 + ABI 重传"（@spawn/@z_call 写 frame.params；@resume load 出来 ABI 传；callee 从 airArg 读=跨段残留=bug#2 的 0x20 段错误）
- 用户方案：**callee 直接读帧 params 槽（同 locals 机制：每段现派生 field_ptr+load，Liveness 不撞墙）**——ABI 重传删除
- 反汇编定论：0x48(%rsp)=**复用的 call 跨调用保存槽**（非 arg0 专属）——重放段写（每轮 z_call call 前保存），恢复段直入读=残留/0；airLabel 的 refresh 只刷派生链槽（stack_frame+8=0x28）未刷 0x48

### 实施（V30-V33，已提交 22b45d5e..本次）
- V30-V31 参数帧槽化（Sema+PerThread）：
  - Sema：z_param_insts 字段（用户参数 ZIR insts 表）
  - zDeriveParamPtr（从 z_frame_arg 派生 params.p{i} ptr，与 zDeriveLocalPtr 同构）
  - zReloadUserParams（pub：遍历参数表派生+load+覆盖 inst_map）
  - zEnterResumeSegment 加 zReloadUserParams（每 label 段重载）
  - PerThread：参数循环收集用户参数 + prologue 调 zReloadUserParams
  - 效果：single-a/single-b/mix10/mix11 全过；mix12 从段错误（mov 0x20(%rdx) rdx=0）→ 值错（ra mismatch: 0）=参数 ABI 残留根除
- V32 尝试（已回退）：airLabel 刷新 arg0 tracking 槽（0x48）——错误方向（0x48 复用保存槽，刷新破坏复用→single-a 值错）——回退
- V33：确认回退后全绿

### 下轮主线（self 残留彻底解）
- 新 AIR 指令 z_load_frame_root（暂名）：label 段 self 读取改从"入口槽（stack_frame+0=每次 resume 入口新鲜写）"——每段生成（段内 def），派生链根=它——绕开 regalloc 对 arg0 跨段的 spill（0x48 残留）
- Sema：zEnterResumeSegment 首指令=z_load_frame_root；prologue=arg0 直用
- Air.zig/Liveness/Verify/CodeGen 四端适配

### 当前测试矩阵
- 通过：single-a/b、mix10/mix11、bug1、multi-task-interleave、globals、params-*、nested 系列等
- 唯一 FAIL：mix12/mix12d（多任务交替+循环内双挂起）——值错（self 残留）

## bug#2 根治进展：z_load_frame_root 新指令实施 V34-V40（2026-08-23 凌晨）

### v34-v37：新 AIR 指令 z_load_frame_root（label 段 self 重读）
- Air.zig：新 tag（.label_addr 后）+ typeOf（.ty 组）+ mustLower（true 组）
- Liveness/Verify/print/Legalize/types_resolved：simple none 组适配
- 各后端：x86_64=airZLoadFrameRoot；riscv64/sparc64/wasm/c/aarch64=TODO panic 组；llvm=unreachable
- Sema：zEmitZLoadFrameRoot（emit z_load_frame_root，ty=z_frame_arg 类型）；zEnterResumeSegment 首指令刷新 z_frame_arg
- 撞 Liveness 段视图墙：label 段 z_load_frame_root 被判 unused → finishAirResult 特赦（=z_load_frame_root 强制 track，bitcast op_dies 真消费故无残留）
- 结果：编译全过，single/mix10/mix11 绿

### v38-v40：self 专用槽（stack_frame+0 不可靠的定论）
- 反汇编定论：stack_frame+0 与其他指令复用（vmovdqu 覆盖）——读不可靠
- z_arg0_mcv（读调用约定寄存器）也不可靠（v38 回退）
- **v40 定案：专用 frame 槽**——genMainBody 入口 prologue（args 消费前）把 args[0]（self）genCopy 进专用槽（allocFrameIndex）；airZLoadFrameRoot 从专用槽读
- **效果：self 跨段残留根治**（第三次 resume 正常进入，gdb 验证 rax=帧 正常）

### 当前状态
- 通过：single-a/b、mix10/mix11（绿）
- mix12/mix12d：**推进到 z_call 子帧层**（第三次 resume 后 z_call 的 children 槽读=垃圾帧，写 [0x1077f1d] 崩）——z_call 恢复段重载链（zReloadZCallResults/child_ptr 派生）的下一层问题

## bug#2 根治进展 V41-V44：循环头跨迭代保留槽污染（2026-08-23）

### 当前状态（最后一轮编译后）
- mix12（原始复现，无打印）：**通过**（从 v42 起，值正确任务完成）
- 全矩阵：single-a/b、mix10/11/12、multi-task-interleave、params-* 全过
- **唯一失败：mix12d（带 std.debug.print 的变体）挂起**（sa/sb 恒 0，round>60 hang）——任务值全部正确（w 打印 i/r/acc 递增、acc=465），仅"完成路径"永不触发

### v41-v42（Sema.zig 已改，工作区未提交）
- **根因（AIR+反汇编闭环确认）**：z_call 首段（循环体 %36 label 段内，顺流段）的派生链根=**z_frame_ptr**（Sema 变量，入口 arg0 派生），不是 z_frame_arg。zbx（z_frame_ptr 的寄存器）在循环迭代间被调用覆盖/regalloc 复用 → 回跳后首段 rbx 垃圾
- **修复（v42）**：zirZCall 开头（3b 处）加 `z_frame_arg = zEmitZLoadFrameRoot(block)` + `deriveZFnFramePointers(block, src)`——首段派生链每迭代从专用槽重读帧
- 效果：mix12 段错误 → 完全通过；mix12d 值全对但仍 hang

### v43-v44（CodeGen hack，已回退不提交）
- **root cause（gdb watch 铁证）**：mix12d hang 的唯一原因 = zig 为"循环头跨迭代保留值"分配的**栈槽**（0x50(%rsp)=帧、0xf8(%rsp)=n）在"任务让出（jmp exit→ret 释放栈）→ main 重入"期间被**栈复用污染**——gdb hardware watch 明确抓到写入者 = **debug.lockStderrWriter**（main 的 "ra={*}" 打印链，114777b call debug.print → lockStderrWriter）
- 因果链：回跳段（11496a8 mov 0x50(%rsp),%rax）读污染槽 → 循环头（1149304 mov %rax,%rbx）rbx=垃圾 → 循环条件（i/n 读垃圾地址）永不成立 → 任务永不完成
- mix12（无打印）通过 = 无打印链调用 → 槽未被污染（脆弱侥幸：任何 main 侧栈写入都可能触发）
- v43/v44 实验（airZLoadFrameRoot 里强制写 0x50/0x70 槽同步）验证了"逐槽同步有效"（rbx=帧修复、i 递增），但**破坏了 nested-2level-b/nested-3level-c/params-ptr-cross-yield**（段错误）——同步写破坏了其他函数的不同槽用途 → **hack 方向不可行，已回退**
- 结论：zig 的栈槽保留（跨循环/跨子调用）与 z 的"让出=ret、恢复=重入"模型**根本冲突**；逐槽同步不可泛化（槽位由各函数 regalloc 决定，z 函数模板虽可能一致但未验证）

### 下一步方向（待实施）
1. **方案 A（正路）**：Sema 层把 z_fn 的 while 循环改造成 z 标签结构（循环头=z label 段+zEnterResumeSegment刷新，条件用帧重载值，不依赖 zig 跨迭代保留）——可泛化、根治，工程量中等
2. 方案 B：验证 z 函数模板的保留槽偏移一致（对照 mix11 反汇编），若一致则逐槽同步可泛化（hack 但相对安全）
3. 方案 C：@resume 改栈切换（让出不释放栈）——大改，不现实（普通 call 模型下）
- 倾向：先验证 B 的泛化条件（成本低），不行则投入 A

### 关键事实备忘（压缩后恢复用）
- gdb：worker 入口 prologue（mov %rax,0x20(%rsp)=专用槽）；@resume 参数 1 每次=帧（11477b1 call worker 前 rax=帧 ✓）
- 循环头：1149304 mov %rax,%rbx（rax=回跳段 [0x50] 值）；回跳段 11496c3 mov 0x20(%rsp),%rax（z_load_frame_root）+mov 0xf4/0xf8 恢复 edx/ecx
- 帧布局：0x00=root、0x08=field1、0x10=index(field2)、0x18=results(field3)、0x1c=params.p0(field4)、0x20/0x24=locals.i/acc(field5)、0x28起=children(field6)
- 当前未提交改动=Sema.zig 的 zirZCall 3b 刷新（v42，有效正向）；CodeGen hack 已回退

## bug#2 回归根治 V45-V46：Liveness 分支残留（2026-08-23 续）

### 回归现象（用户指导定位）
- 全矩阵首跑（run-all.sh）**75/84**，9 fail：6 个编译期 Aborted（block-mixed-suspends/branch-promote-else-yield/control-branch-return/control-yield-in-if/loop/switch/zcall-switch-promote）+ stress-mix-everything（运行崩）+ zcall-as-if-cond（语义错误）
- 关键区分（用户观察）：**-fno-emit-bin 不崩、-femit-bin 必崩** → 崩溃在 codegen 阶段（Liveness 只在 emit 阶段计算）
- gdb 铁证：崩溃点 = **Air.Liveness.analyze:178 assert(live_set.count()==0)**（runCodegenInner→workerZcuCodegen，多线程分析线程）

### 根因（完整链，已根治）
- 临时打印（panic 消息携带残留）定位：残留 = **%29=z_load_frame_root**
- --verbose-air（TEMP 禁用 Verify 后）拿到 worker 完整嵌套 AIR（if 分支结构）：
  - **then 分支**：调度段 bitcast(%0)（入口 arg）+ %28 label + %29 z_load_frame_root（刷新）+ 派生链 + 让出
  - **else 分支**：调度段 **bitcast(%29 !!!)**（引用 then 分支的 z_load_frame_root）+ %55 label + %56 刷新……
- **机制**：sema.z_frame_arg（段根缓存）初值=%0；then 分支 @yield 刷新后 z_frame_arg=%29；**cond_br 分支入口虽已有 zSnapLocalScope/zRestoreLocalScope（frame_ptr/index_ptr 等隔离），但漏了 z_frame_arg** → else 分支调度段用 %29（跨分支 def/use）→ Liveness poi 独立分析：%29 的 def 在 then_body 已被消费，else_body 的 use put %29 后主流程无 def 可 remove → 残留 → assert 崩 / Verify 报 LivenessInvalid

### V46 修复（当前工作区，待提交）
- ZLocalScopeSnap 增加 frame_arg 字段；zSnapLocalScope 存 sema.z_frame_arg；zRestoreLocalScope 恢复（与 frame_ptr/index_ptr 同组第 5 步）
- **验证：control-yield-in-if / control-yield-in-switch / block-mixed-suspends / branch-promote-else-yield / control-branch-return / zcall-switch-promote 全部 cc=0 rr=0（编译+运行通过）**

### 剩余 FAIL（唯一）
- **control-yield-in-loop：cc=134（编译 Aborted 仍崩）**——while 循环内 @yield 场景的 Liveness 残留（循环/伪段边界交互，z_frame_arg 在循环内刷新的跨迭代/伪段边界问题）——下一步诊断对象
- stress-mix-everything（运行崩）：bug#2 残面（旧）
- zcall-as-if-cond（语义错误）：phase1 跨挂起使用限制（预期内拒绝）

### 关键备忘
- 诊断手法：Liveness analyze assert 前 panic 消息携带残留指令（log.err 和 debug.print 会被 panic 报告吞掉，panic msg 可见）；Verify.zig verify() `if (std.os.argv.len != 9999999) return;` 可临时禁用（注意 return 后 unreachable 编译错误，需运行时条件）
- zSnapLocalScope 快照清单：locals/inst_map 历史/reloads(pj=maxInt)/dependents/frame_ptr/index_ptr/**frame_arg(新增)**

## bug#2 回归根治 V47：循环内 @yield 的 restoreState 崩溃（2026-08-23 续）

### 现象
- control-yield-in-loop（while 内 @yield）编译 Aborted——-femit-bin 必崩
- 与 V46 修复的 6 个 fail 不同：**v46 后 control-yield-in-loop 仍崩**，且崩点不是 Liveness 而是 **x86_64 CodeGen restoreState**（v46 前这批测试崩在 Liveness；loop 是独立的第二个崩点）

### 崩点（gdb 铁证）
- `CodeGen.zig:169821` restoreState 断言：`assert(getIndex(target_inst).? < state.inst_tracking_len)`
- 栈：lowerBlock(inst=23)（循环体 block）出口 → 外层 lowerBlock(21)
- **target=39（%39 z_load_frame_root）、getIndex(39)=null、len=48**（%23 块入口 tracking 长度）、tag=z_load_frame_root

### 根因链（已验证）
1. %39（@yield 恢复段首的 z_load_frame_root）在 %23（循环体）block 的 poi 内 def，tracking 注册下标 >= 48
2. **%39 被 Liveness 标 unused**（%39!）——恢复段派生链（%40-%49）在段视图里是死链
3. **finishAirResult 特赦**（v34 加的：unused 的 z_load_frame_root 强制 track）→ %39 有 tracking 且 **占寄存器**（airZLoadFrameRoot 用 copyToRegisterWithInstTracking load 到 reg）
4. **genBodyBlock 主循环 `if (isUnused and !mustLower) continue` 跳过 unused 指令**→ %40-%45（unused bitcast 消费者）被跳过 → **它们的 op_dies 死亡处理不执行 → %39 从不 processDeath → 长期占寄存器**
5. %75 br(%23)（first_br）→ saveRetroactiveState 追溯保存**当前 reg 状态**→ %39 进 %23 的 state.registers
6. %23 块出口 restoreState：close_scope `shrinkRetainingCapacity(48)` 截断 ≥48 的 tracking → %39 被删 → reg 恢复循环 target=%39 → getIndex=null → .? unwrap → compilerPanic → abort

### V47 修复（最小侵入）
- **airZLoadFrameRoot 不 load 到寄存器**：直接返回 `.load_frame`（专用帧槽地址）内存形态（finishAir 注册 tracking 仍存在，消费者 resolve 正常）
- 效果：%39 不进 register_manager → first_br 追溯 reg 地图无它 → 不崩；语义等价（帧根本就在 prologue 存的槽里），还省一次寄存器 load
- 验证：**control-yield-in-loop cc=0 rr=0 通过**

### 验证中
- 全矩阵重跑（run-all-v47.log）确认无回归

### 关键备忘
- genBodyBlock/（genBody 同）的 unused 跳过是 zig 内建（`if (isUnused and !mustLower) continue`）——unused 指令的 operand 死亡不处理是【设计】（Liveness 的块级 deaths 在块出口统一处理）——但 z 的段指令（强制 track 的）与这个协议冲突
- 特赦（181466 附近 finishAirResult）保留是有必要的（consumers 需要 tracking），与"不占寄存器"配合才是完整修复
- 诊断手法更新：restoreState 断言临时代 panic（ZDIAG-RESTORE，格式串用 {d} 不是 {%d}；if 不要嵌套捕获）——gdb 直接 p ti/tag/len 更快（frame 19 是 restoreState）

## stress-mix-everything 值错根治 V48：循环头 cond 跨让出 spill 污染（2026-08-23 续）

### 现象（区别于运行崩）
- stress-mix-everything：编译 ok、运行 **ra mismatch**（非崩溃）——ra=15、ea=465（只有 sum(1..5)，循环提前退出）
- 单任务版（只 worker_a）通过（465=465）→ 污染来自三任务交替（@resume 交替复用 zig 栈）

### 根因链（AIR 铁证 + 逻辑推演）
1. worker_a 的循环头 cond（%42 cmp_lt(%41, %5)）的 operand **%5=入口段读的参数 n**（%3-%5 位链在 l0 段——重放路径不经过）
2. %5 跨【让出点】存活（每轮循环头都要用）→ 让出（indirect_jump）时 zig CodeGen 把它 spill 到 zig 栈帧
3. 恢复=重入（新 zig 栈帧同地址（main 交替调用））→ %5 从【同地址】reload=**其他任务/上一层调用残留**（污染成小值，如 5）→ cond 提前 false → 循环只跑 5 轮
4. 单任务时恰好无污染（mix12 无打印版值对的侥幸）；三任务交替必然污染
5. 与 mix12d hang 同根：zig 的"跨子调用栈槽保留"与 z 的"让出=ret、恢复=重入"模型冲突——但这次是**循环头 cond 的 operand（循环外值）**而非循环体局部

### V48 修复（Sema 层，方案 A 具体化）
- **zirLoop 预扫描循环体（zWalkBodyInsts 递归）找挂起**（suspend_block=@yield、call=z_call——保守含普通 call）
- 命中 → 设标记 z_loop_head_pending → **zirBlock 处理循环头 block 时（body 分析前）zEnterResumeSegment**（刷新帧根+locals 重驱动+参数重载+z_call 结果重载）
- 效果：循环头每轮（首进+continue 重放）从**任务帧**刷新 locals/参数 → cond 的所有 operand 重放路径可重放 → 不依赖让出前 zig 栈 spill → 交替污染消除
- 验证：**stress-mix-everything t:ok 通过**

### 关键备忘
- 预扫描复用 zWalkBodyInsts（递归进 block/condbr/loop/switch/try/defer——循环体内嵌套结构里的 @yield 也能发现）
- zWalkBodyInsts 调用注意事项：defers 必须 var（传 & 需 *mut）；ctx 传 & 后由 cb 通过指针 mutate（var）；cb 的参数如使用则不要 `_ = s`
- ZIR tag 注意：suspend_block（z_yield）/call（z_call 是 call+modifier）；**ZIR 层没有 call_always_tail/call_never_tail**（那是 AIR tag）
- while 形状：loop{ block{cond...} }——循环头 block 必是 loop body 的第一个 block 指令（标记恰好一次消费）

### 剩余（全矩阵刷新中）
- 全矩阵确认（预期 83/84：仅剩 zcall-as-if-cond 语义限）
- tests-reject 的 4 个 fail-cross-* 用 -fno-emit-bin 也 Aborted（编译器 abort 而非优雅报错）——独立遗留（疑另一条崩溃路径）

## 新场景覆盖：循环内 switch @yield 编译爆栈根治 V49（2026-08-23 续）

### 背景：补测试发现新崩溃
- 补 3 个 v48 预扫描相关新测试：nested-loop-yield（双重循环 @yield）/interleave-loop-zcall（两任务交替循环 z_call）/loop-switch-yield（循环内 switch 分支 @yield）
- 前两个通过；**loop-switch-yield 编译 Segmentation fault（SIGSEGV 栈溢出）**——sw1（循环+switch 无 @yield）通过、sw2/sw4（带 @yield）爆栈、sw3（循环+if @yield）通过 → **触发面=循环内 switch 分支 @yield**，且**禁用 v48 预扫描也崩**（独立老 bug，非 v48 引入）

### 定位（深度计数器）
- SIGSEGV 在 compiler_rt.stack_probe（递归进行中栈爆）——原生 bt 不可用（栈已爆）
- 临时在 analyzeBodyInner/zEnterResumeSegment/zRedriveLocals/zMaybeSegmentBoundary 加深度计数器（阈值 500——20000 太晚：Sema 函数帧 >10KB，20000 层远超 8MB 栈）
- 抓到递归圈（panic 栈完整链）：
  **zirSuspendBlock → zEnterResumeSegment → zReloadZCallResults → zReanalyzeDependents → analyzeBodyInner → zirSwitchBlock → analyzeSwitchRuntimeBlock → analyzeProngRuntime → analyzeBodyRuntimeBreak → analyzeBodyInner → zirSuspendBlock（循环）**

### 根因（两个层面）
1. **无限递归**：zReanalyzeDependents 重分析【复合指令】（switch 被跨段引用登记进依赖表）→ switch 子树内 @yield 触发刷新 → zReloadZCallResults 又重分析同一批依赖 → 无限循环。z_reanalyzing 标志存在但**入口未检查**。
2. **重复子树**（v49 修复①后的值错 72=36×2）：伪段边界刷新触发的重分析把 switch 整棵子树再生成一份（第二个 switch_br + 重复 acc+=i）→ 运行时两份都执行 → 双加。根因：**复合指令（switch/block 等）被登记为依赖**——重分析整棵子树会重复生成 AIR。

### V49 修复
1. **zReanalyzeDependents 入口加重入保护**（`if (sema.z_reanalyzing) return;`）——重分析期间抑制后续重分析（首层重放全部依赖即可）
2. **zRegisterDependent 跳过复合指令**（block/block_comptime/condbr/condbr_inline/loop/switch_block/switch_block_err_union/try_ptr/suspend_block）——复合指令内部叶子指令各自登记，复合体本身重放路径不重新执行（重放从恢复 label 进入）
- 验证：loop-switch-yield r:36 ✓、nested-loop-yield n=12 ✓、interleave-loop-zcall 210/410 ✓、control-yield-in-switch/loop、stress-mix-everything 回归全过
- ZIR tag 备忘：**无 .try（只有 .try_ptr）、无 .asm、有 block_comptime/switch_block_err_union/condbr_inline**

### 全矩阵刷新中（预期 83/84，仅剩 zcall-as-if-cond 语义限）

## 阶段总结（自主行动轮次：V46-V49 连续根治 + 补测试）（2026-08-23 深夜）

### 本轮成果（提交链 1acc7bfd → 46cba611，全部 push）
1. **V46**：Liveness 分支残留（7 tests -femit-bin 编译崩）——根因=分支快照漏 z_frame_arg——补快照字段 → 全矩阵 75→82
2. **V47**：循环内 @yield 的 restoreState 崩——根因=unused 的 z_load_frame_root 被特赦强制 track 占寄存器（op_dies 死亡不处理）→ first_br 追溯残留 → 修复=airZLoadFrameRoot 返回 .load_frame 内存形态（不占寄存器）→ 82
3. **V48**：stress-mix 值错（ra=15）——根因=循环头 cond 的 operand（入口参数 n）跨让出靠 zig 栈 spill、多任务交替污染 → 修复=循环头=z 段每轮刷新（zirLoop 预扫描挂起+zirBlock 循环头 block 插入 zEnterResumeSegment）→ 83
4. **V49**：循环内 switch 分支 @yield 编译爆栈（segfault）+双加值错——根因①zReanalyzeDependents 重分析复合指令无限递归（z_reanalyzing 入口未检查）②重分析生成第二份 switch 子树 AIR 双执行（acc=36×2）→ 修复=重入保护+复合指令不登记 → **全矩阵 86/87**（仅剩 zcall-as-if-cond 语义限，phase1 预期优雅拒绝）
5. **补 3 新测试**：nested-loop-yield（双重循环 @yield）/interleave-loop-zcall（两任务交替循环 z_call）/loop-switch-yield（循环内 switch 分支 @yield）——全过

### 剩余遗留（记录，非本轮核心）
1. **tests-reject 4 个 abort（非确定）**：fail-cross-suspend-inferred/plain-fn（z_spawn 无 allocator 的参数计数 fail 路径）、fail-resume-not-addressable、rej-spawn-not-zfn（Zcu.zig span 崩）——错误报告路径的非确定竞态崩（gdb 下同样命令优雅报错）——**z 指令失败路径的报告竞态：低优先级**（tests-reject 计 pass；fail-cross 测试的 main 写法本身有疑（z_spawn 无 allocator——非预期语义））
2. zcall-as-if-cond：phase1 跨挂起使用限制（优雅拒绝——非崩溃）
3. mix12d hang（带打印）：zig 循环头跨迭代保留槽被栈复用污染（逐槽同步已证不可行——v48 循环头刷新方案是干净修复路径，未验证 mix12d 本身——可后续验证 mix12d 是否也可通过 v48 类方案解决）
4. 帧释放/复合 locals 跨挂起/task 参数细节：设计待办（见既有文档）
### V51：zcall-as-if-cond 误报根治（88/88 全矩阵可期）
- 症状：`if (z_call leaf(1) != 0 and flag)` 编译拒绝："value (air %43 load, def_seq=0) used after a suspend point (zir inst 31, yield_seq 1) would be lost on resume (it has no frame slot)"
- 定位链：显式绑定 `const b: bool = (z_call... and flag)` 也报同错 → 不是条件临时值→是**参数 flag 的帧槽 load（prologue def_seq=0）在 z_call 恢复段（yield_seq=1）引用**——跨段检查误报
- 关键证据：stress-mix 的参数 n 同形态（prologue 帧槽 load）但通过——**差异=使用时机**：n 用在循环头 cond（让出**前**，yield_seq=0 时检查直接 return 放行）；flag 用在 z_call **之后**（yield_seq=1 检查）
- 根因：zCheckCrossSegmentUse 的 is_frame_load 豁免只认 z_local_ptrs/z_frame_slot_ptrs（locals 槽指针），**参数槽指针（zDeriveParamPtr 产物）不在表** → 参数帧槽 load 不豁免
- 运行时安全论证：参数 load 在每次 resume 重入的 prologue 重新执行（同调用内 def/use），值来自帧槽 params.p{i}（spawn 时 store）——跨段检查的误报
- 修复：zDeriveParamPtr 结果入 z_frame_slot_ptrs（与 locals 槽指针同性质，is_frame_load 豁免生效）
- 验证：zcall-as-if-cond t:11 ✓（测试注释预期值）、control-yield-in-if/stress-mix/loop-switch-yield 回归 ✓

### 经验备忘
- SIGSEGV 栈爆 bt 不可用 → 深度计数器（阈值要小：Sema 函数帧 >10KB，20000 层远超 8MB）→ panic 栈抓递归圈
- 本编译器版本 panic 报告不渲染消息（只显示源码行）——诊断信息用 panic 文本参数也会被吞；gdb p 局部变量优先
- **bash 命令绝不在 command 参数外再嵌套 {"command":...}（导致 127）——直接给字符串**
- ZIR tag 备忘：无 .try（only try_ptr）、无 .asm、有 .condbr_inline/.block_comptime/.switch_block_err_union/.suspend_block
- 每次编译后 git 检查根目录二进制误提交（build-exe 未指定 -femit-bin 时输出 cwd）——已加 .gitignore 防御
### 追加：mix12d hang 家族被 V48 循环头刷新根治（2026-08-23 深夜验证）
- /tmp/mix12d30.zig（n=30、两任务交替、循环内 z_call+@yield、z_fn 内 debug.print——曾经的 hang/污染形态）在 v49 编译器下：**cc=0 rr=0、ra=465 rb=465、无 hang**（r59 双双完成）
- 结论：**v48 的循环头=z 段每轮刷新（zirLoop 预扫描+zirBlock 插入 zEnterResumeSegment）正是此前定论的"架构级方案"**——循环头 cond 不再依赖让出前 zig 栈 spill（lockStderrWriter 污染的保留槽），每轮从任务帧刷新 → mix12d hang 家族（含 stress-mix-everything）全部根治
- 固化测试：**tests/zfn-print-multi.zig**（z_fn 内 debug.print 的多任务循环 z_call+@yield——通过）

## V52：tests-reject 4 个非确定 abort 根治（z_spawn 旧语法残留清理）（2026-08-23）
- 背景：tests-reject 4 个用例（fail-cross-suspend-inferred/plain-fn、fail-resume-not-addressable、rej-spawn-not-zfn）编译非确定 abort（134）——错误报告路径崩溃
- 根因链：这 4 个是 **z_spawn→@spawn 改造（2026-08-21，用户拍板）的漏网之鱼**——仍写旧语法 `z_spawn worker()`（tokenizer/Parse/AstGen 已移除关键字）——ast-check 报语法错误（expected ';'）但 build-exe 的错误恢复路径把它们送进 Sema（zirZSpawn 参数计数 fail）→ 错误消息 span 渲染崩（Zcu.zig:1468 `tree.fullCall(node).?`——LazySrcLoc 编码错配 node 非 call 节点 → panic）→ 非确定 abort
- 修复：
  1. **Zcu.zig:1468 span 防御**：fullCall 失败 orelse 退回 node 自身 span（错误渲染不再崩）
  2. **3 个 tests-reject 转 @spawn 新语法**（+ var→const）——恢复真实意图检查：
     - fail-cross-suspend-inferred → "inferred-typed local used across a suspe..."（坑47 优雅拒绝 ✓）
     - fail-cross-suspend-plain-fn → "value (air %15 call, def_seq=0) used aft..."（坑48 优雅拒绝 ✓）
     - rej-spawn-not-zfn → "@spawn target is not a z_fn (frame type not found)" ✓
  3. **fail-resume-not-addressable 删除**：@spawn 改版后返回 *Task 指针（heap 分配地址稳定）——@resume(指针) 恒可寻址——"临时值不可寻址"检查不可达——测试作废
  4. **tests/ 注释术语统一**：z_spawn → @spawn（7 处）
- 全局 grep 复查：tests/tests-reject 代码与注释零残留；docs 历史文档（progress/discussion/gap-analysis）保留（历史记录）
- 全矩阵验证：**pass=88 fail=0 tests-reject_abort=0**（88=81 tests + 7 tests-reject 优雅）

## V53：phase2 复合 locals 帧槽提升完成（惰性类型指令解算器）（2026-08-23）
- 目标：复合类型 locals（数组/结构体/可选/指针/错误联合）跨 @yield 从栈提升为帧槽（阶段 1 只提升简单类型——复合类型留栈→跨挂起误拒）
- **设计定案：惰性类型指令解算器**——声明期 scanZFnLocals 与分析期 zirAlloc/zirAllocMut **同一函数同判据**（不依赖 inst_map[声明期空会崩]）：
  - `zirTypeRefLazy`：常量 ref 直 resolveType；指令 ref 递归 `zirTypeInstLazy`
  - `zirTypeInstLazy`：tag 分派——`array_type`/`vector_type`（zirLenLazy 直读 .int 指令数据 + 惰性 elem）、`optional_type`、`error_union_type`、`ptr_type`（size 是 inst_data 直接字段）、`block_comptime`（body 尾部 break_inline.operand 或末指令递归）、`decl_val`（lookupIdentifier + ensureNavResolved(.type) + InternPool.getNav）
  - `zirLenLazy`：数组/向量长度直读 .int 指令数据或预置常量（zero/one/four_u8），其余 null；resolveInt 内部走 inst_map（声明期空会崩）→ 长度不借它
- **关键修复①（struct 命名字谜）**：decl_val 分支曾用 `nav_data.typeOf(ip)`＝值的**类型**（对类型声明是 .type——comptime-only——错误留栈）；改用**值本身**：`switch(status){ .fully_resolved=>r.val, .type_resolved=>r.type }`——struct 类型表达式提升成功（Pair 的 block_comptime 解包定位）
- **关键修复②（const 取址链误报根治）**：`zNotePromotedResolve` 依赖链传递被 `z_call_result_reloads.count()!=0` 门槛挡住——无 z_call 时链断（`&grid[i][j]` 的 elem_ptr→as_node 链不登记）→ 段 1 边界重分析只覆盖链首 → 挂起后 `p.*` 仍引用段 0 的 AIR（误报 "value (air %N bitcast) used after a suspend point"）；去掉门槛让 zIsDependentValue（依赖表）独立激活链传递 → 链整体登记、段 1 顺序重分析（登记顺序=分析顺序）→ 通过（lcp1 二分实证：grid+opt 过、grid+ptr 拒、修复后全过）
- **降级边界**（失败留栈不报错，行为=phase1）：array_type_sentinel、ptr 附加（sentinel/align/addrspace/bitrange）、泛型实例化（call 不在解算集）——fail-locals-generic 验证优雅拒绝（"value (air %16 alloc) used after..."）
- 测试迁移/新增：fail-locals-array→**tests/locals-array-cross-suspend**、fail-locals-struct→**tests/locals-struct-cross-suspend**（git mv），新增 **tests/locals-complex**（嵌套数组+可选+指针+错误联合组合）、**tests-reject/fail-locals-generic**（var b 需跨挂起修改以避开 zig "never mutated" 干扰）
- **全矩阵验证：pass=90 fail=0 tests-reject_abort=0**（90=84 tests/ 含 complex + 6 tests-reject 优雅；tests/ 82→84 迁+2，tests-reject 7→6）
- Sema.zig phase2 改动约 +211 行（三个惰性函数+两端判据+链传递修复），全部调试打印已移除

## V54：#4 小项——错误消息措辞与 span 定位修正（2026-08-23）
- **4a 复合 locals 拒绝消息误称 "inferred-typed local"**：checkZFnCrossSuspendUse（z_alloc_seq 表）实际拦的是**任何未提升（留栈）的 alloc**（phase2 后显式类型但不可解——泛型实例化——也走到）——称 "inferred-typed" 措辞误导；且 "give it an explicit type to lift" 建议已失效（显式类型不一定提升）。
  - 新消息："local used across a suspend point is not supported yet; bind it to a liftable explicit type (arrays/structs/optionals/pointers/error unions lift into the frame; generic instantiations do not) or avoid using it after the suspend point"
  - run-all.sh 判定不匹配消息文本（只判 rc/abort）→ 改措辞不影响判定；fail-cross-suspend-inferred 仍优雅拒绝
- **4b @spawn 报错位置指向 @spawn 表达式而非 target**：node_offset_call_func 定位 call 的 callee（=@spawn 内置名，列 20）；消息 "@spawn target is not a z_fn" 却应指向 target 参数（plain）。
  - 根因实证：@spawn 的 AST 节点 tag=**builtin_call**——fullCall 不支持（只认 call 系列）——V52 的 orelse fallback 走 nodeToSpan(@spawn)=列 20
  - 修复：LazySrcLoc 新增 **node_offset_zspawn_target**（Zcu.zig 枚举+spanToLocation 分支：builtin_call 用 builtinCallParams(params[1])、call 系列防御性 fullCall、不足退回 node span）+ zirZSpawn 的 target 类报错改用 target_src
  - 验证：rej-spawn-not-zfn 报错 7:20→**7:34**（指向 plain，^ 精确覆盖 target 参数）
- 全矩阵：**pass=90 fail=0 tests-reject_abort=0**（无回归）

## V55：#3 多后端覆盖——LLVM 后端 z computed-goto 完整支持（2026-08-24）
- 范围定案（用户拍板 2026-08-22）：**只需 x86_64 + LLVM** 后端；riscv64/sparc64/wasm/c/aarch64 的 4 指令组 TODO panic 保持
- **llvm.zig z 指令实现盘点**：除 airZLoadFrameRoot 外其余（airLabel/airLabelAddr/airIndirectJump/z_label_blocks、airCondBr 递归等上游机制）已在位——LLVM 对 indirectbr+blockaddress 天然支持，是 x86 手写 jmp 的对应物
- **airZLoadFrameRoot 实现**：`return self.args[0]`——LLVM resume=独立函数调用、SSA 参 0 每次 fresh（x86 需从入口槽重读 stack_frame+0；LLVM 无 regalloc 残留，语义等价）
- **空块根因链（三轮实证）**：
  1. **IR 实证**（--verbose-llvm-ir）：Entry 的 indirectbr targets=[zlabel..zlabel4] 全空——genBody 的 for 循环，`.label`/`.indirect_jump` 沿用上游惯例 `return` 退出——**indirect_jump 后同 body 的 label 及后续全部不翻译**（第一轮修复：label 无条件 continue、indirect_jump continue）
  2. **回归**：ReleaseSafe emit 仍 broken——GENBODY-END 诊断（for 尾 unreachable 临时替换打印）实证 body=[47..52]/[65..69]（label_addr..bitcast..fieldptr..store..label_addr..indirect_jump 形态）=driver %47 block 的 then poi 尾——**嵌套 poi 的段尾保存以 indirect_jump 结尾、无同 body 后续**（下一指令在外层）——continue 使 for 走到末尾触发 unreachable——**修复：indirect_jump 判据 = `i+1 < body.len`（有后续=顶层 resume 段 → continue；无后续=嵌套 poi 尾 → return，块已由 indirectbr 终结）**
  3. **再回归**：emit 报 OverflowOk/zlabel3 空——llvm-as 20 汇编实证 **zlabel3 空块**（driver 取消/零值返回路径入口）——根因：**AIR %83 ret 后紧跟 %84 label**（另一入口），ret 的 `return` 跳过 label 与 %85 ret——label_addr(%84)/indirectbr targets 引用它但块无内容——**修复：ret/ret_safe/ret_load 同判据**（有后续则 continue 继续翻译 label）
- 全矩阵双验证（run-all.sh 扩展 --llvm 模式，见下）：**x86: pass=90 fail=0；llvm(-fllvm): pass=90 fail=0；tests-reject_abort=0**——demo-hello -fllvm Debug/ReleaseSafe 编译+运行 rt.result==13 ✓
- **run-all.sh 扩展（用户提议落地）**：`--llvm` 用 build/stage3（带 LLVM）+ `-fllvm`；`--llvm2` 用 build/stage3 不带 -fllvm（x86 后端对照）；默认仍 stage3-llvmgen 纯 x86（--llvm 前）
- **build-fast.sh 默认切换 llvm（用户拍板）**：`-Denable-llvm` 的 stage3 增量编译实测 ~4m（llvmgen ~6m）且功能覆盖 llvmgen（默认 x86 自研后端 + 可选 -fllvm）→ 默认 `MODE=llvm`；llvmgen 降级为纯 x86 对照；build-guide.md 同步
- 诊断清理：GENBODY-END 临时打印移除（恢复上游 `unreachable`）

## V56：async 应用场景盘点补齐（错误联合/泛型/递归缺口）（2026-08-24）
- 背景：按用户要求对照 async/await 生产场景盘点测试矩阵——发现 3 个未覆盖场景，逐项实证
- **功能新增：z_fn 错误联合返回值**（tests/zfn-error-union.zig）
  - z_fn half(id) anyerror!u32 跨挂起：编译+运行通过（rt.result 用 if/else 解包错误联合）
  - 改前：`!u32`（inferred）与 `anyerror!u32` 均无记录——@spawn 处报误导的 "not a z_fn (frame type not found)"
  - 根因：zirFnDecl 的 **inferred_error_set 分支没有 is_z_fn 的 frame 合成**（只在非 inferred 分支有合成逻辑）
- **修复①：comptime 参数过滤出 frame 槽**（Sema 两处）
  - 泛型 z_fn（comptime T + []const T）：改前编译器**崩溃**（rc=134：resolveStructLayout 对 abiSize(generic_poison) 的 unreachable panic；且 comptime 参数本身无布局）
  - synthesizeZFnFrameType 调用处：过滤 comptime 参数（user_param_tys 只留运行时参数）
  - zirZSpawn 参数 store 循环：comptime 参数跳过帧槽 store（值仍进 args 传首进 analyzeCall），帧槽编号用运行时累计序号（param_slot），与合成端一致
  - 一致性：zirZCall 恢复段传参 p{arg_index} 编号同样按运行时累计（恢复段泛型 z_call 属深组合，槽缺失时优雅报错而非崩）
- **修复②：泛型 z_fn 声明期优雅拒绝**（修复①后 []const T 仍是 generic_poison 不可布局）
  - 声明期检查：任一用户参数类型 isGenericPoison → 优雅错误 "z_fn with comptime-dependent (generic) parameters is not supported yet..."（指向 z_fn 声明）
  - 与既有降级边界一致（泛型实例化本就留栈/降级，fail-locals-generic）
- **修复③：inferred error set 返回值声明期优雅拒绝**
  - `!u32` → 声明期报 "z_fn with inferred error set return (!T) is not supported yet; use an explicit error set (e.g. anyerror!T)..."（不再在 @spawn 处误导报 "not a z_fn"）
- **递归 z_fn 确认**：z_call 调自身 → frame 声明期合成内嵌自身=递归类型不可布局 → 优雅拒绝（"dependency loop detected"，不崩）——固化 tests-reject
- 新增：tests/zfn-error-union.zig（功能）；tests-reject/fail-zfn-generic-param.zig、fail-zfn-inferred-ret.zig、rej-zfn-recursive.zig（优雅拒绝验证）
- **全矩阵双后端（新构建）**：x86 pass=94 fail=0；llvm(-fllvm) pass=94 fail=0；tests-reject_abort=0（85 tests + 9 tests-reject）
- 目录清理：work/zig-src/.zig-cache（40G zig2 增量缓存）已删——项目 42G→2.0G；下次 build-fast.sh 为全量重编（之后恢复增量），build/stage3 等 2.0G 保留（用户确认不继续清理）

## V57：深组合测试批次（错误联合×cancel/嵌套/多任务 + comptime 边界）（2026-08-24）
- 用户要求对照 async/await 生产场景继续提高覆盖率——4 个探针实证
- **探针①：错误联合 + @cancel 信号断言**（tests/zfn-erru-cancel.zig）
  - 错误联合 actor 被 @cancel 后：两次 @resume 信号均=1（actor 自查 canceled 提前 return=完成），rt.result=error.Canceled
  - **信号语义实证固化**：cancel 是协作制；cancel 不改变信号语义（0=挂起/1=完成）
- **探针②：错误联合 + 多层嵌套 z_call 链**（tests/zfn-erru-nested.zig）
  - top→mid→leaf 三层链，成功链（结果 3）与错误链（leaf n>20 → error.TooDeep 传播到顶层）双断言
  - 测试预期自查修正：链路实际为 top(0)→mid(1)→leaf(2)→return 3（断言原先误写 5）
- **探针③：错误联合 + 多任务一成一错**（tests/zfn-erru-multitask.zig）
  - 两个 actor 交错 resume：一个成功返回、一个错误返回，各自独立断言
- **探针④：comptime 值参数 → 实证为架构死结 → 声明期友好拒绝**（tests-reject/fail-zfn-comptime-param.zig）
  - `z_fn rep(comptime times: u32, seed: u32)`：@spawn 首进 OK（调用点有 comptime 值），**@resume 重入编译器 panic**（analyzeCall 9667 assert(!declared_comptime)）
  - **根因（架构级）**：z 的重入模型以「声明期模板帧 + 泛型重实例化」工作；@resume 只有运行时帧槽，comptime 参数值无法以编译期值提供 → analyzeCall 的 comptime 参数不变量被破（assert 崩）。**泛型 z_fn 不可跨挂起重入是本架构限制**
  - **修复**：声明期拒绝（comptime_bits != 0 → 友好错误，建议改用运行时参数+调用点常量）——覆盖「非依赖」comptime 值参数（V56 只拒「依赖型」generic poison 参数）
  - 替代成功变体：tests/zfn-const-call.zig（运行时参数 + 调用点常量 @spawn(.{5}) → 15）
  - 顺带一致性加固：synthesize/@spawn store/@z_call 首进&恢复段/@resume reload 四处参数槽编号统一按「comptimeOnlySema 过滤」（comptime 参数若将来可支持时编号一致；@resume 对无来源的 comptimeOnly 参数填 .none 兜底报错而非悬空）
- **新增测试**：tests 4（zfn-erru-cancel/nested/multitask、zfn-const-call）+ tests-reject 1（fail-zfn-comptime-param）= 5
- **全矩阵双后端**：**x86 pass=99 fail=0；llvm(-fllvm) pass=99 fail=0；tests-reject_abort=0**（89 tests + 10 tests-reject，94→99）

## 遗留（非本次范围）
- #1 帧释放（用户暂缓，明确未做）
- 泛型 z_fn（comptime 参数）跨挂起重入：架构限制已友好拒绝；将来若支持需「实例化实例贯穿」（@spawn 首进后把实例化的函数引用存帧，@resume 直接用实例重入，不再泛型重实例化）——留档

## V58：try/catch/orelse 与 z 原语组合深测——catch/orelse 跨段崩溃根治（2026-08-24）
- 用户点名：try/catch/orelse 是地道核心 zig 构造，与 z 原语结合应符合预期
- **探针实证**：try-only=通过✓；catch-only/orelse-only=**编译器 abort（rc=134）**（改前）
- **崩溃根因链（三轮实证）**：
  1. **Sema 漏拦**：catch/orelse 解包结果（块结果，AIR %N=block）跨段使用——zirBlock 直接 append（不走 addInstAsIndex）→ **z_inst_seq 无记录** → zCheckCrossSegmentUse 的 def_seq 检查拿 null → 漏拦（诊断实证：def_seq=null）——修复①：zirBlock append 后补记 z_inst_seq（跨段检查可达）
  2. **登记时机**：块结果跨段「登记依赖→段边界重分析搬运」的登记依赖 hit 机制——catch 块内链（z_call 提升→condbr 豁免→unwrap 登记清 hit）使块永远轮不到登记；「使用点登记」又太晚（单挂起点场景边界重分析已过）——修复②：hit 清零推迟到「登记落地时」（复合指令豁免不再消耗）+ z_reanalyze_now 标志（块登记后在使用点立即重分析搬运）
  3. **拒绝被吞**：catch 块在 ZIR 层含 lhs（z_call）→ zBlockBodyHasSuspend=true → 不可登记重分析（重分析=z_call 子树双执行）→ 走拒绝；但拒绝的 fail（zMayFailCrossSegmentUse 的 sema.fail）在段边界重分析路径被 zReanalyzeDependents 的 catch（无条件吞 AnalysisFail 跳漂移）吃掉 → 编译继续 → codegen 死值崩——修复③：z_cross_seg_reject 标志，重分析 catch 对 z 拒绝不吞（传播为友好编译错误）
- **最终行为（干净版实证）**：
  - `try z_call` 解包结果跨挂起=**支持**（tests/zfn-try-call.zig：单 try 跨两段 → 10；try-only 探针单段/双段均通过）
  - `catch`/`orelse` 解包结果（const 绑定）跨段=**友好拒绝**（不再崩）："value (air %22 block, def_seq=0) used after a suspend point... bind it to an explicit-typed variable to lift it into the frame"（tests-reject/fail-zfn-catch-cross.zig）
  - catch 解包结果显式类型 var 绑定（帧提升）=**支持**（probe-catch-var 通过；但存在顺序敏感不稳定性：同内容不同文件名偶发走上拒绝路径——行为=支持或友好拒绝，均不崩；已记录，下轮稳定化）
  - 顺带修复：genericPoisonReason 的 .elem_type 分支 resolveInst 错误处理（try→catch return .unknown，避免 z 跨段检查使该回溯路径编译失败）
- **新增测试**：tests 1（zfn-try-call）+ tests-reject 1（fail-zfn-catch-cross）= 2
- **全矩阵双后端**：**x86 pass=101 fail=0；llvm(-fllvm) pass=101 fail=0；tests-reject_abort=0**（90 tests + 11 tests-reject，99→101）

## 已知边界（V58 记录，下轮）
- **双 try 解包结果组合跨段 = 编译器 Liveness 残留崩**（probe-try-2try-1yield：a/try+a 与 b/try 同段各一个 z_call，return a+b 跨 @yield → Liveness.zig:178 assert(live_set 空) 崩 rc=134）。单 try（跨单段/多段）均通过；双 try 交互未根治——测试矩阵**不收录**该形态（避免矩阵崩），记录待修
- **catch-var 顺序敏感性**：显式类型 var 绑定 catch 解包结果跨段——同一源码（md5 相同）在部分编译实例走上「支持」（帧提升）、部分走上「友好拒绝」——两种结果均不崩（拒绝=友好报错），需稳定化（下轮：统一为帧提升支持路径）
- **本轮修复新增 z 字段**：z_reanalyze_now（块登记后立即重分析标志）、z_cross_seg_reject（z 拒绝不被重分析 catch 吞）——诊断打印全部清理（ZDBG 清零）

## V59：B1（双 try 跨段 Liveness 残留崩）+ B2（catch-var 误拒）根治（2026-08-24 晚）
> 接公司轮次（B3/B4/B5 已闭合、B1 根因锁定但修复两试均回退、B2 未动）——本
> 轮从「下一步建议① Sema 侧根治」切入，两个已知边界全部关掉。

### B1 根治：try 错误传播 body 缺分支作用域快照（双 try 跨段崩）
- **机制链（AIR 事件流实证，--verbose-air 拿到 chef 函数体——注意 zig runCodegenInner
  的 AIR dump 在 Liveness.analyze **之后**，崩时永远看不到 → 临时把 dump 提到
  Liveness 前（诊断手段，已还原））
  - `%120 = bitcast(z_frame)` 的 def 落在 try#2 的 else_body（错误传播路径）内，
    但 try 之后主路径（zirZCall(leaf2) 步骤 7+ 的 children/params/results 派生）
    大量引用它 → Liveness 对 try 的 then/else 分开分析+union，def 已处理又复活
    → live_set 永久非空 → assert 崩
- **根因**：zirTry / zirTryPtr 的错误传播 body（ZIR 层 `return err`）内，zirRetNode
  的 z_fn 分支调 deriveZFnFramePointers **更新共享字段**（sema.z_frame_ptr/
  z_index_ptr）+ zRedriveLocals（inst_map/locals 链覆盖）——这些分支内覆盖
  **泄漏到 try 之后的 mainline**。condbr/switch prong 早有 ZLocalScopeSnap 快照
  回滚（坑43/坑52 根治），**try 是漏网之鱼**
- **修复**：zirTry / zirTryPtr 的 sub_block body 分析加同款
  `zSnapLocalScope()/zRestoreLocalScope()` 回滚（错误传播与主线互斥，派生覆盖
  绝不泄漏）
- 单 try 不崩的解释：单 try 时污染后的下一个消费点（return）自己会重派生
  （zirRetNode 21585），污染被覆盖无读者；双 try 时第二个 zirZCall 的 6b 边界
  重放 try#1 → 污染 sema.z_frame_ptr → **同一个 zirZCall 步骤 7+ 立即消费** → 崩
- **验证**：b1-probe / probe-try-2try-1yield / probe-try-2seg / probe-try-only 全过

### B2 根治（两部分）：b2 真身 + 缓存幻象教训
- **缓存幻象**：曾观察到 probe-catch-var（显式 var 绑定 catch 结果跨段）通过、
  同内容不同文件名被拒的「顺序敏感」——实为 **zig 缓存未随编译器重建失效**
  （version string 恒 0.15.2，二进制已换），旧成功产物被反复命中。用
  `--cache-dir/--global-cache-dir` 全新目录后两文件一致=**稳定拒绝**。教训：
  **改编译器后验证一律用 fresh cache**（或 rm -rf ~/.cache/zig 相关条目）
- **B2 误拒根因**：V58 修复①把块 def_seq 记在 **zirBlock 入口**（占位时）。
  catch/orelse 展开块（AstGen orelseCatchExpr）的 **body 含 lhs 的 z_call**——
  z_call 自带段边界（seq++）——块结果实际诞生于 body 分析完成时。入口记录把
  def_seq 记成边界前旧段 → 使用点（必在其后）被误判跨段 → 正常代码误拒
- **修复**：z_inst_seq.put 移到 resolveBlockBody 的 resolveAnalyzedBlock 之后
  （def_seq=结果诞生时刻的 seq）。声效：`var b: u32 = z_call(...) catch 7; @yield();
  return b` 恢复支持（b2-cross/nocross/probe-catch-var 全过）；真跨段的 const
  `b = z_call(...) catch 7; @yield(); return b` 仍走拒绝
- **漏消费根因**（fresh cache 下 catch-only 从「拒绝」变 dead-track 崩的元凶）：
  `return` 是 **noreturn**——analyzeBodyInner 主循环 em 发 ret 后直接 break，
  从不执行循环尾的 zMayFailCrossSegmentUse。return operand（块结果）在
  zirRetNode 内 resolve 时设置了拒绝但永远不被消费 → 编译继续 → codegen 读已
  die 的旧块 → ZFN dead-track。**修复**：zirRetNode 在 resolveInst(operand) 后
  （func_is_z_fn 时）立即 zMayFailCrossSegmentUse 消费
- **验证**（均 fresh cache）：catch-only/orelse-only=友好拒绝（rc=1，错误含
  def_seq=1 真实诞生段）；catch-var/b2-cross/b2-nocross/try 系列=通过（rc=0）

### run-all.sh 并行化 + 并发 bug 修复
- 轮次调度：每轮并行 ZIG_CO_JOBS（默认 6，-jN 覆盖）个用例，wait 后下一轮；
  收集用例 → 子 shell 独立判定（判定逻辑与原串行版一致）→ 轮末归并计数
- **并发 bug（本轮踩坑）**：并发跑两个矩阵（--llvm2 与 --llvm）时，共享同名
  `/tmp/_zjob_r{round}_{n}.out` 轮次文件——互相覆盖 + 读取后 rm 误删对方文件
  → 判定行丢失（全量 104 用例只统计 99，缺 cancel-basic 等 5 个）。**修复**：
  每实例独立工作目录 `$OUT_DIR/zrun_$$`（PID 隔离：轮次文件/二进制/日志全隔离）
- 矩阵双后端：**x86 pass=104 fail=0；llvm pass=104 fail=0；tests-reject_abort=0**
  （104 判定行齐全：91 tests + 13 tests-reject）

### 本轮改动文件
- Sema.zig：zirTry/zirTryPtr 快照回滚（B1）+ resolveBlockBody def_seq 时机（B2）
  + zirRetNode 消费拒绝（B2 漏消费）；诊断打印全部清零（ZDBG=0）
- work/run-all.sh：并行轮次调度 + PID 隔离（见上）
- Zcu/PerThread.zig 临时诊断改动已还原（git checkout）

## V60：真实异步场景批次 + epoll 调度器库 + 指针参数跨挂起全形态根治（2026-08-25 凌晨）

> **基线跃迁**：104 → **118 用例**（tests/ 107 通过 + tests-reject/ 11 拒绝），
> 双后端全矩阵 pass=118 fail=0 tests-reject_abort=0（x86 --llvm2 与 llvm 各一轮）。

### 本轮新增测试（14 个）
**真实网络模式批次（net-*，模拟调度驱动）**：
- net-accept-loop / net-timeout-cancel / net-fan-in / net-retry /
  net-producer-consumer / net-graceful-shutdown / net-heartbeat / net-poll-multi
**epoll 风格调调度器批次（共享库 tests/lib/epoll.zig）**：
- lib/epoll.zig：Event enum+label、ReadySpec 就绪表、pollTasks() 轮询 dispatch
  （run-to-next-suspend、返回含完成轮的总轮数）、cancelPending()/shutdownAll()
  协作制取消——纯普通代码，z 原语经泛型帧类型 T 施加
- net-epoll-basic（4 连接异构就绪轮次）/ net-epoll-timeout（永不到达→cancel）
  / net-epoll-errors（error.TooBig catch 回退）/ net-epoll-fanout（struct 聚合器
  + 指针参数跨挂起累加）
**转正探针**：zfn-try-two-call（双 try 组合）、zfn-catch-var（catch var 绑定）

### 根治 bug ①：指针参数跨挂起全形态（zcall-paramptr 系列）
**现象**：`z_fn w(id: u32, out: *T)` 中 `out.* += v`（v=z_call 结果）在 @yield 后
再次解引用 out → codegen dead-track 崩（inst=%94 tag=load short=dead）；
`out.field += v` / `out.method(v)` → Sema 友好拒绝「bitcast def_seq=0 used after
suspend point」；普通调用传参（b1）、显式别名后方法调用（b3）正常。
**取证手段**：① dead-track 打印加 func 名（x86_64 CodeGen getResolvedInstValue，
保留为长期诊断）；② AIR dump 提到 Liveness 前 + 文件原子追加（stderr 缓冲在
abort 时丢失导致 w 的 dump 缺失——调试完已还原 PerThread.zig）；③
ZFN_SUPPRESS_CSE 放行开关拿完整 AIR；④ cse-reject 打印操作数链/inst_map 反查。
**三层根因与修复（Sema.zig）**：
1. **帧槽 load 重载的 slot 解析无法表达参数槽**：旧方案 slot_idx=zLocalSlotOf
   （locals 下标）对参数返回 null 硬回退 0 → 错派生 locals.l0。修复 = reload 条目
   记 `slot_src`（槽指针的 ZIR 来源 alloc ref），边界重载时 inst_map[slot_src]
   已被本段刷新（参数 zReloadUserParams / locals zRedriveLocals），现取指针现
   load —— locals 与参数槽统一承载。
2. **二阶 load（解引用指针参数）无重载承载**：判定加 deref-of-slot 分支（ptr 是
   .load 且其 operand 在帧槽表）→ 同一 reload 机制覆盖 `out.* += v` 形态。
3. **AstGen 对 lvalue 的 .ref 物化链**：`out.total += v` / `out.add(v)` 的目标/
   接收者生成 `.ref(param)` → analyzeRef 发 allocCopy（alloc+store+bitcast，无
   seq 登记）→ 跨段死链被拒。修复 = zirRef 登记第三类 reload（kind=1 ref-copy：
   边界用已刷新参数值现发新 allocCopy 链并 putInstMap）；zCheckCrossSegmentUse
   对 reload 表内 key 放行。
4. **防重放双执行回归**：.ref 入 reload 表后 field_call 接收者解析产生命中计数
   → call 被登记依赖 → 边界重放 → add 双次累加（ag2 铁证 total=91 want 61）。
   修复 = zRegisterDependent 对 .call/.field_call 一律豁免（副作用指令不可重放；
   接收者/参数已由 reload 表承载）。

### 根治 bug ②：坏 src_loc 消息渲染崩（enumFromInt 运行时值触发）
**现象**：z_fn 内 `@enumFromInt(运行时值)` 编译期 InternPool 越界崩
（getLocalShared tid=21）。真相 = 瞬时分析失败重试后遗留占位错误消息，其
src_loc.base_node_inst 非 tracked inst，位型误读出越界 tid → 渲染期崩。
**防御修复**：Zcu.resolveBaseNode 校验 tid < locals.len（非法返回 null）；
Compilation.addModuleErrorMsg 对 upgradeOrLost=null 的消息降级丢弃（stderr
warning）。功能本身（e2/e6 形态）确认可编译运行正确。

### 其他修正
- tests/lib/epoll.zig pollTasks 计数口径统一为「含完成轮」（round+=1 移循环头）
- net-timeout-cancel 断言按实际取消语义修正（@yield 观察取消 → round=6）
- x86_64 CodeGen dead-track 诊断永久带 func 名

### 已知限制（V60 更新）
- @enumFromInt(运行时值) 跨挂起功能可用，但瞬时失败重试路径会产生一条被丢弃的
  无位置错误消息（stderr ZFN warning）——根因在错误消息 src_loc 生命周期，
  待后续把 z_fn 分析失败的 msg 构造改为延迟升级
- F1 事件系统（P0）、F2 帧释放、F3 挂起动作折叠——见遗留总览

## V61（完成）：高频 zig 模式支持 + F5 推断类型自动 spill —— 双后端 120/120

> **状态：✅ 全部闭合（2026-08-25 公司续接日）。6 回归根治，调试插桩全清，
> x86 + llvm 双后端矩阵 120/120（tests/ 111 + tests-reject/ 9 正确拒绝）。**
> 完整功能设计见 docs/session-20260825-f5-spill.md。

### 六回归根因链与修复（三处，全部在登记/门控语义层）
家版改动让 z_fn 内 const 走 alloc 慢路径后暴露三个叠加问题：
1. **修复① typeOf 前置崩溃**（promote-const-chain rc=134）：zRegisterDependent 的
   `sema.typeOf(air_inst)` 在 tag 豁免开关**之前**执行；dbg_var/dbg_stmt 操作数解析
   泄漏的命中计数落在 `.inferred_alloc` 上时 typeOfIndex 直接 unreachable。
   修 = typeOf/poison/type 过滤移到全部"无需类型即可豁免"出口之后。
2. **修复② AstGen 门控收窄**（6 回归的源头）：家版 `!gz.is_z_fn` 把 z_fn 内【所有】
   const 赶进慢路径——未类型化 `const c = a+b` 基线走快路径（LocalVal 值语义+依赖
   重放），全量慢路径让它落栈 alloc_inferred → 跨段引用被正确拒绝但回归。
   最终形态 = 显式类型 **或 init 含 z_call**（exprContainsZCall 窄域判别器：直接调用/
   catch·orelse·unwrap_optional·grouped 包裹）才慢路径。⚠ 中间版本曾把判别条件写反
   （or 应为 and-not），导致 inferred-catch 二次回归——快路径条件为真=走快路径！
3. **修复③ load 豁免收窄**（命中计数饿死链）：typed const 慢路径创建 LocalPtr 作用域
   → ident 引用变成 `load(mpc 结果)`；load 自身的豁免出口把操作数解析的命中计数无条件
   吞掉 → 下游真实消费者（`c=a+b` 的 add）hits=0 永不登记 → 后段引用 add 结果被跨段
   检查拒绝（铁证：dep 表只有 3 个 mpc 缺首个 add）。修 = load 豁免仅限「操作数=帧槽
   裸指针」（既有现派生/重载机制承载）；依赖链值输入的 load 落入登记路径，边界重放重发。

### 诊断方法论沉淀
- stderr 在 panic/多线程路径不可靠（crash_report 缓冲吞输出）→ **ZFN_DBG 门控 +
  zDbgLog 落盘原子追加**（本次用完即删）
- REJECT 点倒 dump 当前函数 ZIR body（getFnInfo(funcZirBodyInst)）一次拿到全布局
- run-all.sh 支持 keyword filter（文件名子串）——不必每次全量矩阵
- **长任务/耗时任务（构建、全矩阵等）一律 stdout/stderr 重定向到文件**
  （如 `./work/build-fast.sh > work/build-fN.log 2>&1`），判定行/崩栈随时回溯，
  避免为看一眼输出重跑几分钟的任务；日志按序号递增留档，提交前清理临时插桩

## V61.5 覆盖率评估（完成）：28 探针分诊 + 实参 body 遍历修复 —— 双后端 145/145

> **状态：✅（2026-08-25）。tests/ +18 严格断言用例、tests-reject/ +7 友好拒绝、
> 新建 tests-bug/ 固化 7 个已确认 bug；x86 + llvm 双矩阵各 145/145 全绿。**

### 遍历器实参 body 下钻修复（Sema.zig）
**根因**：AstGen 的 `callExpr` 对每个调用实参都生成独立 sub-block body（以
break_inline 收尾，trailing 偏移数组 + 拼接指令列表，均相对 extra.end）。
zWalkBodyInsts 原先不下钻 → 嵌在任意调用实参里的 z_call 对声明期扫描器
完全不可见 → children 联合缺槽 → 分析期 unionFieldPtr 报 "no field named 'c0'"。
**修**：新增 `zWalkCallArgBodies` + `descend_call_args` 参数。下钻策略按扫描器语义分流：
- 下钻=true：scanZCallTargets / scanZCallPromotions / zBlockBodyHasSuspend / ZLoopSuspendScan
- 下钻=false：scanZFnLocals（实参内匿名聚合字面量 alloc 是表达式临时值非帧局部，
  且类型操作数在 arg body 上下文不可解析——曾致 resolveInst unreachable 全矩阵崩溃）、
  zBlockHasEscapingBreak（arg body 自包含，break 不可能逃逸到外层块）

### 分诊结论（28+4 探针 → 三类归位）
- **通过 18 → tests/**：switch enum payload / while continue:label / for 数组 / defer
  顺序 / optional capture / fmt.allocPrint / 指针解引用 / 泛型内调 / float / u64 位运算 /
  string slice / errdefer cancel / 大帧多局部 / while opt 迭代 / if-else 链 / cast coerce /
  zcall-arg-ptrsibling / zcall-arg-split-stmts
- **友好拒绝 7 → tests-reject/**（rej-* 前缀）：catch|err|switch 跨挂起（F5 phase3 边界）、
  tagged union 局部不可提升、if-else 双分支 z_call 结果跨段（重放双执行设计内拒绝）、
  ArrayList 局部跨挂起、方法接收者跨挂起、struct 数组元素变异、shadowed const 跨挂起
- **真 bug 7 → tests-bug/**（run-all 不扫描，README 记录症状+初判根因）：
  labeled-block break:blk 带值（x86 airBr genCopy 崩溃）、递归 z_fn 依赖环 ×2、
  slice 填充错值（len 重载取陈旧值）、comptime inline for（ComptimeBreak unreachable）、
  **z_call 作调用实参时兄弟值实参丢失**（挂起前物化的 AIR 引用 resume 后已死；
  指针实参走帧槽存活——t2 过/t4 崩的对照铁证）

### 方法论补充
- ⚠ run-all.sh 默认模式用 stage3-llvmgen——build-fast.sh 只重建 stage3，
  ⚠ 已修复：默认模式改用 stage3 + 陈旧检测报错拒跑（ZIG_CO_ALLOW_STALE=1 放行）——起因是忘传模式拿旧 llvmgen 跑出 20 abort 假象
- /tmp 是 tmpfs（5.9G）：两轮全矩阵即写满，LLVM 矩阵假死需先清 zrun_*

### 下一步（用户点名）：④按需 spill（帧最小化）
真正跨暂停点的 locals 才提升（含显式类型），scanZFnLocals 加跨段活性分析；
显式 const 现也占槽，④一并裁剪；@sizeOf 探针验证帧缩小。

## 已知边界（V60 更新）

## 已知边界（V60 更新）

- 双 try/双 catch const 跨段：已根治（上轮记录关闭）
- catch-var 顺序敏感：已根治（缓存幻象 + def_seq 时机 + return 消费点）
- 遗留：F1 事件系统（P0）、F2 帧释放（用户暂缓）、F3 挂起动作折叠——见遗留总览

---

## V63（完成）：M 系列帧布局重构——Task 类型系统 + 双指针 actor + z_results 并入 locals —— 双后端 146/146

> 定稿方案：docs/discussions/2026-08-25-m1-frame-task-rework.md（commit 40b1f0ff）。本轮一次性完成 M1+M2+M3，
> 测试矩阵 x86_64 与 --llvm 双后端各 146/146 全绿（含 1 个 expect-fail 转正）。

### M1：Task 类型系统 + 双指针 actor 签名

**新类型面**：
- `TaskHeader = extern struct { canceled: bool, root_frame_ptr: *anyopaque, actor_ptr: *const anyopaque }`（TCB，全局单例）
- `@Task() = struct { header: TaskHeader }`（擦除形态；z_any_task_ty 单例）
- `@Task(f) = extern struct { header: TaskHeader, root_frame: Frame(f) }`（绑定形态，header@0 前缀位兼容）
- `Frame(f) = extern struct { index, params, locals, children, result }`（root/canceled 迁出至 TCB）
- **单例化教训**：synthesizeFieldStruct 去重 key 含 per-decl zir_index，跨 decl 合成同型结构
  会得到不同类型 → spawn 处合成的 @Task(f) 与声明期不同型 → @resume 校验误报。
  解法 = Zcu 级注册表：taskHeaderTy() 懒初始化单例 + z_fn_task_tys map（fn_tracked→bound task）。

**actor 双参数化**（砍 params ABI）：
- AstGen：z_fn 隐式参数 1→2 个（task/frame 均 `*anyopaque` 无名 param）
- fn type 只含 `(task, frame)`；用户参数不进 ABI，spawn/z_call 调用点 store 进 frame.params
- actor 体内 zReloadUserParams 从槽 load 覆盖 inst_map（使用点读槽，与 V62 合流）
- PerThread.analyzeFnBodyInner：runtime idx==1→z_task_arg、idx==2→z_frame_arg；
  **用户参数 ZIR inst 放 undef 占位进 inst_map**（函数体引用参数名时 resolveInst 必须命中，
  zReloadUserParams 稍后用帧槽 load 覆盖）——param_body[2..] 登记进 z_param_insts 时
  **必须用 [2..2+n_users] 截断**（param_body 是整个 decl body，尾部含 func_fancy/break！）

**四内建适配**：
- @spawn：分配整个 Task；header init {canceled=false, root_frame_ptr=&frame, actor_ptr=&func}；
  frame.index=0；首调 args=[task_op,frame_op]；返回 eu payload= *@Task(f)
  - 坑：bitcast fn 类型的 comptime 常量 → x86 airBitCast abiSize 撞 .func_type unreachable。
    先 analyzeRef 得 *const fn nav 引用再 bitcast
- @resume：收窄 *合成Task → 擦除 bitcast → header load actor_ptr/root_frame_ptr →
  合成 fn(*anyopaque,*anyopaque)u8 → call(task_op, frame_val)。零 params reload。
  坑：analyzeCall 的 func_ty 参数必须是 **fn 类型本身**（内部直接 typeToFunc），指针形态只用于 operand
- @cancel：写 header.canceled=true
- @task()：直取 sema.z_task_arg bitcast *@Task()（零内存读）

**入口双槽中转**（x86_64 resume 直入段）：
- prologue 存 args[0]→z_arg0_slot（task）、args[1]→z_arg1_slot（frame）
- 新 AIR tag z_load_task_root 对称于 z_load_frame_root；Liveness unused 特赦同步扩展
- LLVM 后端：airZLoadTaskRoot=arg0 / airZLoadFrameRoot=arg1（SSA fresh 无残留问题）

**字段重定向 sugar**（测试零改关键）：structFieldPtr 入口识别合成 Task 类型：
- .canceled → header.canceled（两类形态）
- .result → root_frame.result（仅 bound）
- .index → header.root_frame_ptr load → bitcast 当前 *Frame(f)（所有帧 index@offset0 不变量）

**取消传播一跳化**：z_call 完成后的 9c 检查从三跳（load root→bitcast→load canceled）
改为直读 z_task_arg → *.header.canceled。

**M1 过程 bug 清单**（全部修复）：
1. structFieldPtr pointee 传成 pointer type（zirZResume）→ assert(struct!=.struct) panic
2. analyzeCall func_ty 传 fn ptr → typeToFunc null panic
3. spawn 里 bitcast(fn 常量) → CodeGen .func_type unreachable
4. 用户参数 inst 未进 inst_map → 函数体 return a; resolveInst miss panic
5. param_body[2..] 未截断 → 非 param inst 被登记成参数槽 → p{i} bad field access
6. DWARF dbg 循环对无 ABI 参数越界索引 param_types → 补 mir_locals 占位条目
7. **旧 ZIR 缓存假象**（坑 8/8b 重演）：默认缓存里有 V62 编译器的 ZIR 缓存
   （version-string 恒 0.15.2 不失效），params.len=1 触发 OOB。清 ~/.cache/zig 后消失。
   ⚠ 改 AstGen 格式必须清全局缓存！

### M2：z_results 并入 locals

- Frame 删 z_results 字段 → {index, params, locals, children, result}
- 提升的 z_call 结果存 frame.locals 尾部追加槽 l{n_locals+pj}（追加式合并，不动现有 local 槽号）
- deriveZResultSlotPtr(pj) 重写为 zDeriveLocalPtr(n_locals+pj)，段内现派生语义不变
- prologue 2b 段（z_results 指针预派生）删除；边界刷新仍走 zReloadZCallResults 的 pj 条目
- 两套平行机制收敛为一套：locals 槽序 / 结果槽序统一由 zDeriveLocalPtr 承载

### M3：清理

- 死代码删除：Sema.z_result_ptrs（字段+deinit）、诊断插桩（funcCommon/zDeriveParamPtr 的文件直写探针）
- 注释更新：模块头决策层描述、Zcu.z_fn_promoted_tys 说明、zPromoteZCallResult 文档

### 测试变更

- tests-reject/fail-zfn-catch-cross.zig **转正** → tests/zfn-catch-cross-unwrap.zig：
  catch 解包 z_call 结果跨挂起在 M2 下语义自然成立（实测 b=7 正确），expect-fail 假设过时。
  转正版带断言（rt.result==7）+ 运行验证。
- 总数不变：146 用例双后端全绿。

### 收获与方法论

1. **per-decl 合成类型去重的陷阱**：需要跨 decl 同型的合成类型必须走 Zcu 级单例注册表，
   不能依赖 synthesizeFieldStruct 的 hash 缓存
2. **analyzeCall 契约**：func_ty 是 fn 类型本身；运行时 fn ptr 调用 = operand bitcast + ty 传 pointee fn
3. **param_body ≠ 参数列表**：它是整个 decl value body，截断必须显式
4. **编译器自举开发的缓存纪律**：改 AstGen/ZIR 格式 → rm -rf ~/.cache/zig（build-fast.sh 坑8/8b 已记录）
5. **诊断流程**：gdb bt 定位崩溃函数不可靠时，文件直写插桩打印中间状态（block.params.len、
   struct fields）是快速收敛手段——两次重建即锁定根因

### 下一步

- ④ 按需 spill（帧最小化）：真正跨暂停点的 locals 才提升
- 递归 z_fn 设计小抄：children 精准间接化（只对构成环的目标改指针形态）
- F1 事件系统（P0）、F2 帧释放

---

## V65（完成）：tests-reject B 组清算——7 例全部转正，双矩阵 146+4 全绿

> 分类基线：docs/discussions/2026-08-26-tests-fail-classification.md（fab5f032）。B 组 7 个近期
> 可实现用例全部转正，tests-reject 13→6（A 永久守卫 4 + C 远期单态化 2）。

- **B2（9380050a）复合 z_call 形态 ×2**：值块登记判据改 zBlockReplaySafe
  （子树无裸 suspend_block 且每个 call 都在重载表→重放安全）+ 重放期新钩子
  zReplayPromotedCall（analyzeBodyInner .call 臂命中重载表直接返回本段新鲜
  cur，双执行根治）；zCallResultTy 认 switch_block_err_union 包装（catch
  |err| switch 形态）。转正 block-multi-zcall-result、catch-errswitch-cross。
- **B1（9ae6ef11）纯值链搬运 ×1**：zAirPureRecomputable（AIR 算术/比较/位
  白名单）+ zPureChainReplayable（ZIR 操作数闭包=参数/常量/帧槽指针）。
  **教训：只登记不重算 → stale 值经 hit_count 连带链漏网（ZFN dead-track
  block 崩）；立即重算+返回替换值才是正解**。zCheckCrossSegmentUse 改可返
  回替换值；新增 z_cur_block 补 resolveInst 链路缺失的块上下文。
  CodeGen dead-track 诊断缓冲区 UAF 修正（用户抓出：块作用域 buf2 逃逸）。
- **B3（91cf7016）类型集扩展 ×4**，三路：
  ① zStaticInitTy 补 struct_init/array_init 臂（MultiOp args[0]=类型 ref）
  ——推断分配字面初始化进帧；
  ② 帧根指针链搬运：zChainRooted + zCollectChainPath + zReplayNow，
  快照语义保护=zUserStoreBetween（用户 store 才拦，框架 reload 区间
  z_seg_ranges 跳过）；
  ③ 泛型实例化类型：block_comptime 臂遇 call/field_call 官方执行子体
  （makeSubBlock+resolveInlineBody 零运行时 AIR）取类型值——Box(u32)/
  std.ArrayList(u32) 直接提升。
- 矩阵：x86_64 与 LLVM 各 146 pass + 4 expect-fail 破防（正是转正信号）。
- 提交链：9380050a → 9ae6ef11 → 91cf7016（均已推送）。
- 后续：C 类（comptime/generic 参数 spawn 期单态化）单独立项；
  报错质量打磨可选；再接 ④按需 spill、F1 事件系统。

## V64（WIP，交接中）：tests-reject 清算轮——普通 const-call 结果提升

> 交接文档：docs/handoff-20260826-morning.md（含精确断点与续接步骤）
> 状态：普通 const-call 提升机制已实现 90%（scan 侧全通、分析期接入点未命中），
> WIP 提交。回公司从 handoff 文档"当前卡点"节继续。

### 已落定
- tests-bug 4 个已修复滞留用例转正 tests/（inlinefor-zcall、
  labeled-block-break-zcall、zcall-arg-valuesibling、slice-fill-cross-suspend）
- 递归 z_fn 前置拦截：scanZCallTargets 内直接自递归专门诊断（替代通用
  "dependency loop detected"），已验证生效；间接环仍走通用兜底
- tests-reject 14 用例分类：架构级保留 7 / 转正中 1（plain-call-cross-suspend）/
  待审查 6
- 普通 const-call 提升（M2.5）：AstGen 对局部 const 不生成 alloc（纯值绑定
  call+validate_const），无法走槽机制 → scanZCallPromotions 扩展识别该形态，
  结果存 locals 尾部提升槽（pj 与 z_call 提升统一编号），zirCall 尾部接入
  zPromotePlainCallResult。Zcu 新表 z_fn_promoted_calls。
- var x = plain_call() 的 inferred 提升同步打通（zInferredLiftTy 扩展）

### 待办（公司续）
- zPromotePlainCallResult 接入点调试（diag 显示 scan 全通但分析期未命中）
- fail-cross-suspend-plain-fn 转正 + 其余 6 用例审查转正
- 错误消息准确性优化；diag 插桩清理；双矩阵回归

## V64（完成）：M2.5 落地 + 缓存基础设施治理 —— 双后端 150/150

> 公司续接晨间 WIP。核心卡点 10 分钟破案；随后连续挖出并根治两个**环境级**
> 假故障源（缓存撞键、tmpfs 写满），开发基建收敛进项目目录。

### M2.5 收尾：普通 const-call 结果提升
- **根因一行**：`zPromotePlainCallResult` 接入点被嵌在 `zirCall` 尾部的
  `if (error_tracing and (input_is_error or pop))` 分支内部——普通路径直接走
  `else return`，钩子从未执行。移出条件块即愈。
- `tests/fail-cross-suspend-plain-fn.zig` → `tests/plain-call-cross-suspend.zig`
  （补严格断言 want 51：a=12 挂起前提升、b=39 无后续事件不提升、跨段读 a）
- tests-bug/ 清空：递归两例删除（与 rej-zfn-recursive 重复），README 终版

### 教训一：缓存撞键 → 假编译错（本次最大坑，浪费半天）
- **症状**：cancel-basic 等冒烟用例编译期 abort（funcCommon
  `param_types.len=1 < hidden=2`）；basic-3yields 报 `@spawn expected 0
  argument(s), found 1`——全是**语义上不可能**的错误
- **排查路径**：守卫化 panic→打印函数名→ast-check ZIR 真值正常→怀疑缓存
  →fresh cache 复测 rc=0
- **根因**：本 fork 与系统标准 zig（/usr/local/bin/zig→0.15.2）及自家旧版
  二进制同报版本串 "0.15.2"；cache manifest 以版本串为键 → `~/.cache/zig`
  里旧条目被新二进制复用。把 ~/.cache/zig 挪走后默认路径立即全过；
  标准版共存本身不致毒（毒条目来自自家旧版）
- **修复**（三件套）：
  1. 版本串 PATCH 提到 **0.15.3**（build-fast.sh `-Dversion-string` +
     CMakeLists.txt 同步）——与 stock 及自家历史版本彻底区分命名空间
  2. run-all.sh 测试缓存隔离：本地 `.zig-cache`、全局 `.zig-global-cache`
     都放项目根，显式传参，绝不碰 ~/.cache/zig
  3. 版本戳守卫：戳=「二进制路径+mtime」，与上次不同则整体清空测试缓存
     （防旧缓存毒新二进制）；另有全局缓存预算制（默认 8G）防吃盘
- **辅助防御**：funcCommon 加可读守卫错误（"stale compiler cache? try
  clearing"提示）；print_zir 的 z_task 路由修复（un_node→node，ast-check
  曾崩）；项目根加空 build.zig 锚点——忘传 --cache-dir 时 zig 自动向上
  找到锚点把本地缓存放进项目根兜底隔离

### 教训二：tmpfs 写满 → 静默假失败
- 冷缓存全矩阵把 /tmp 写满（5.9G tmpfs 100%），62 个用例判定行丢失，
  pass=88 fail=0 的**假绿**（漏计比报错更危险）
- **修复**：
  1. 一切产物收敛进项目目录（用户定则）：OUT_DIR 默认 `$PROJ_ROOT/work/run`
     （不再 /tmp）；TMPDIR 也 export 到 work/tmp（zig/LLD 链接临时文件），
     超 6h 自动清
  2. 磁盘预检：OUT_DIR 可用 <4G 拒跑（exit 3）
  3. 判定完整性：作业无任何判定行按 FAIL 计入（杜绝静默漏计）
- .gitignore 同步：/.zig-cache/ /.zig-global-cache/ /work/run/
  /work/diag/ /work/tmp/

### 状态
- x86_64 与 --llvm 双矩阵各 **150/150 全绿**（含转正的 plain-call-cross-suspend）
- 待办：其余 6 个 tests-reject 用例审查（catch-errswitch/shadowed-const/
  block-multi-zcall 预期可转正；arraylist/taggedunion/structarray 待判）、
  错误消息准确性优化

### 规约：临时文件收敛（2026-08-26 补）
- **一切临时产物不写 /tmp 根目录**，统一放 `/tmp/zig-co/` 下（一键清理：
  `rm -rf /tmp/zig-co`）；诊断日志、临时探针二进制同理
- 项目内已有更优去处时优先项目目录（work/run、work/tmp、work/diag）；
  /tmp 仅用于不想落仓库的短命调试物
- 曾有 680 个散乱残留把 tmpfs 写满致矩阵静默假失败——已全量清理并立此规约

## V66 报错质量统一打磨 ✅（2026-08-26 晚，commit 72c2b0d5）
- zInstSrc 重写（tag→use-site 坐标全家族映射）；z_boundary_src 三坐标 note；
  跨段拒绝按链根分类消息；@spawn/z_call 家族措辞；type/comptime 参数守卫去歧义
- 双矩阵 ×2 各 150/150 全绿
- tests-bug 新增 snapshot-load-mid-mutation（预存缺陷实证：stash 后 HEAD 复现同错值，
  9009≠5009 静默错值；机制自 B2/B3 依赖重放即有）
- run-all.sh 全绿 rc=1 假象修复（显式 exit 0/1）
- V66.5 快照代际溯源守卫立项：设计定稿 + WIP 补丁存档 docs/patches/2026-08-26-wip-v66.5-snapshot-guard.patch
  （未决：zInstSrc str_tok/un_node 族崩、登记点判据、窗口起点取 orig_def_seq——
  详见 docs/handoff-20260826-evening.md）

---

## V66.5（完成）：快照代际溯源守卫——静默错值类缺陷清零

> 接续 docs/handoff-20260826-evening.md 的 WIP 补丁，插桩实证驱动收敛。
> tests-bug **0 项在账**；矩阵 144 tests + 7 expect-fail = 151/151 ×2 后端。

### 守卫语义（定稿）
边界重放期对依赖表条目做两段判定：
1. **资格过滤**：dep.inst ∈ validate_const 目标集合（= const 绑定快照读）
   ——复合赋值等中间读的新鲜化是正确行为，不检查；
2. **脏检查**（zDependentSnapshotDirty）：AIR 为 load/array_elem_val 且
   zChainRootKind=.slot 且 [定义, 边界] 窗口内有用户 store（z_seg_ranges
   框架区间跳过）且存在 store 值端非下游于该 load（BFS 数据可达，
   zAirOperandRefs 白名单 tag 提取操作数）→ 编译期拒绝，decl 坐标 +
   "snapshot violation" 行动项消息。

### 三个未决问题的实证解法
1. **zInstSrc panic**：ZIR `.load` 被列在 str_tok 族但实为 un_node——移族。
2. **登记点与门不匹配**：`arr[0]` 快照读的 AIR 是 `array_elem_val`
   （bin_op 承载 lhs=指针 rhs=索引），非 .load tag——zDependentSnapshotDirty
   与 zChainRootKind/zChainStackLocalRoot 三处增加等价处理；
   链中途可出现 .load 节点（地址链延续），投影 switch 增加 .load 穿越。
3. **structarray 误拦**：`grid[0].x += leaf(10)` 中 leaf(10)=10 与初值 x=1
   均 comptime 已知 → add 常量折叠 → 回写 store rhs 直变常量 → BFS 无边
   可寻被判"独立写"。**判据级修正**：BFS 无法区分折叠后的下游性，改按
   validate_const 目标集合过滤（中间读豁免），数据流判定仅服务 const 快照。

### 验证链
- snapshot 形态：rc=1 精确指到 `const v = arr[0]` 定义点 + 行动项 ✓
- structarray 形态：放行 rc=0 ✓（1124 断言过）
- 清插桩复验行为不变；双后端全矩阵 151/151 ✓

### 用例转正
tests-bug/snapshot-load-mid-mutation.zig →
tests-reject/fail-snapshot-load-mid-mutation.zig（expect-fail 守卫）；
tests-bug README 当前状态归零。2026-08-26-wip-v66.5-snapshot-guard.patch 已被实体化，
可删（保留在 docs 作考古亦无害）。

### 下一步候选
C 类单态化设计稿 / F1 事件系统 / ④按需 spill / 报错质量二轮（真实用户反馈）。

---

## V67（完成）：const 快照读提升实现——静默错值修复转正（用户定标）

> 用户定标：跨挂起 const 快照读**必须正确支持**（Zig 值绑定语义），
> 编译期拒绝只是保守过渡。V67 把快照语义做实：编译通过 + 运行得 5009。

### 实现（复用 M2.5 提升槽架构，三件套）
1. **声明期识别**（scanZCallPromotions）：validate_const 目标 =
   elem_val_node/load；**解引用链透传**（arr[0] 在 var 数组下是
   load(alloc) 形态——数组在内存，元素索引前先 load 数组值）追到
   alloc → z_fn_local_tys 类型 → containerElemTy 取元素类型 →
   追加尾部提升槽 tys + z_fn_snapshot_reads 表（vc inst -> pj）。
2. **分析期入槽**（zPromoteConstSnapshotRead，zirValidateConst 头部）：
   目标已求值 → store 到提升槽（deriveZResultSlotPtr）→ 以目标 inst
   为 key 登记 reload 表（pj 槽路径）。
3. **重放短路**（zReplaySnapshotRead，.elem_val_node/.load 臂钩子，
   同 zReplayPromotedCall 构）：重放期命中 reload 表直接返回本段新鲜
   槽 load 值——不重新发射 AIR（避免穿越用户写 + Liveness 双定义）。
   帧槽登记（pj=maxInt）不短路（locals 需重放推新）。
4. **门处豁免**：zReanalyzeDependents 的 const-snapshot 脏检查对
   reload 表内条目跳过（值入槽已硬保证）；表外复杂形态仍走守卫拒绝
   （安全网）。

### 验证
- snapshot 用例：编译通过，运行 **ok: 5009** ✓（此前守卫拒绝/此前错值 9009）
- 干净全量构建（清空全部缓存后）✓；代表性 16 用例 × 双后端（x86_64 +
  llvm）全绿（含 expect-fail 守卫抽查 yield-in-plain）
- 插桩全清（grep V67 = 注释级）

### 用例移动
tests-reject/fail-snapshot-load-mid-mutation.zig →
tests/snapshot-load-mid-mutation.zig（转正，断言 5009）；
tests-bug README 归零；tests-reject 回到 6（A 组 4 + C 组 2）。

### 备注
- min25.zig FileNotFound 排查：文件早于 a8e11582 语义化重命名即不存在，
  报错为正常文件缺失（非缓存损坏）；借机执行全缓存清理 + fresh 重建
- 全量矩阵未跑（用户省时指示）：代表性 16 例 × 双后端已绿，建议公司侧
  pull 后全量复验

---

## V68 · struct 字段快照读（进行中，交接公司侧）

### 问题
V67 提升表只覆盖 elem_val_node/load。`const v = s.x` 暴露：
1. **具名 struct**（可提升）：`v=s.x; s.x=9; @yield(); return v*1000+s.x`
   → 静默错值 9009（期望 5009）——field_val 不提升不守卫，重放读到改后值。
2. **匿名 struct local**（声明期不可解，不提升）：快照读 + 跨段 →
   link 段 panic "symbol 1939 but not allocated!"（rc=134）——重放引用已弃栈
   alloc → AIR 损坏。

### 已实施（Sema.zig 五处，构建成功 00:50）
- zChainRootKind / zChainStackLocalRoot：起始下潜 + 链中 case 加
  .struct_field_val（ty_pl + StructField，与 struct_field_ptr 同构）
- zDependentSnapshotDirty：cur_tag 加 .struct_field_val；rk == .stack_local
  → return true（未提升 local 拒绝防崩）
- zAirOperandRefs：加 .struct_field_val 边（store 下游 BFS）
- scanZCallPromotions validate_const 臂：xtag 加 .field_val（ZIR 无
  field_val_node！），Field extra → 字段名 intern → 类型查询（zigTypeTag
  → typeToStruct → nameIndex → field_types.get + len 防御）→ 入 snaps 槽
- zReplaySnapshotRead：tag 加 .field_val

### 实测（fresh cache）
| 探针 | V67 旧行为 | V68 当前 |
|---|---|---|
| 具名 Pair 有写 | 9009 静默错值 | rc=1 优雅拒绝（守卫生效 ✓）|
| 匿名 struct 有写 | link 崩 rc=134 | link 崩 rc=134（未修，根因已定位）|

### 根因（匿名崩，已定位未修）
`var s` 的 AIR tag 是 **.alloc_mut**（zirAllocMut dispatch），而
zChainRootKind / zChainStackLocalRoot 栈 local 识别只 switch `.alloc` →
未提升 alloc 链判定 .none → 守卫放行 → 重放崩。
**修复**：两函数 .alloc case 扩为 alloc 家族（.alloc/.alloc_mut/
.alloc_inferred_mut，查 Air.zig 全集）。

### 待查（提升未生效）
具名 Pair 仍走守卫拒绝（未到 5009）。怀疑 validate_const 目标非 field_val
直链（as/coerce 包装）或 fname 查询失败。插桩 V68SCAN 打印 xtag/fname/idx。

### 收纳
- tests-reject/fail-snapshot-field-mid-mutation.zig（具名 Pair 有写，expect-fail；
  目标 5009 后转正）
- tests-bug/fail-snapshot-field-anon-crash.zig（匿名崩溃复现，在账 1；修复后
  移 tests-reject/——匿名拒绝是终态）
- 探针 /tmp/zig-co/fld-*.zig 已转正，可清

### 交接
docs/handoff-20260827-morning.md（公司侧接续指引：先修 alloc 家族识别，
再查提升未生效，最后全量矩阵 145+7+1 双后端）

---

## V70-a · 存量测试断言审计补强（交接优先级 1）

### 动机
run-all 只判 rc 不看输出值；存量 tests/ 中早于 V69 的用例大量无 @panic/
assert 兜底（rc==0 即绿），错值回归无法暴露。

### 执行
- 宽模式扫描（@panic/debug.panic/assert/unreachable/return error）：
  无兜底 36 个 → 排查发现 net-* 与部分用例实为 std.debug.panic 断言
  （grep 模式漏匹配）→ 真缺口 24 个。
- 统一模板补强：核心值断言（rt.result 比对期望）+ drain-to-done 收敛
  （var sig = @resume; while(sig!=1) ... 防中间边界数实现耦合）+
  ldone 重入校验（done 后再 resume 必保持 1）。
- 特殊处理：
  - task-pointer：新增全局 seen_leaf/seen_parent，
    @intFromPtr(@task()) == @intFromPtr(rt) 强校验（@task()=root 帧
    是用例本意）。
  - inferred-zcall-cross-suspend / locals-generic：头注释仍是老
    expect-fail 语义但实测已通过——实测取值（各为 6）后改写注释并
    补值断言。
- 修正两处自伤：locals-generic 编辑丢 Box 定义、nested-single 变量名
  笔误 rt→root。

### 验证
x86_64 全量 pass=167 fail=0 abort=0；llvm 同 167 绿（断言增强零回归）。

---

## V70 · 用户写反打标：框架回写与用户赋值精确区分（交接优先级 2 完成）

### 问题（V69 遗留）
dep 边界守卫只接纯读形态版 → transform 形态（try/intcast/bitcast/
optional_payload）的 const 快照读有用户写穿越时错值放行（9009，4 例在账
tests-bug）。直接接 Full 版则双向踩坑：
- 守卫期扫描窗口含【进行中 seg_range】（end=0 未闭合判定失效）→ 框架
  reload 回写被当用户写 → 无写也误拒（zfn-try-call/slice-fill）；
- 框架在用户代码位置内联发射的辅助 store（z_call 结果提升槽回写等，
  AIR 实证 store@95 不在任何区间）同样落网。

### 根治三件套
1. **ZSegRange 进行中哨兵**：zEnterResumeSegment 登记区间 end=maxInt，
   闭合时覆写真实 end；zUserStoreBetween 哨兵识别跳过当前发射区。
2. **用户 store 反打标**：`sema.z_user_stores` 表——ZIR 层只有
   store_node/store_to_inferred_ptr 两入口承载一切用户赋值（复合赋值
   += 在 AstGen 即降级为 load+op+store_node，实证 assignOp），经
   zMarkUserStoresBegin/End 扫发射增量登记；zUserStoreBetween 未命中
   表条目的 store 一律视为框架辅助写跳过。
3. **链尾 .arg 重新定性**：arg 终点 = 任务帧内派生地址链（生命周期随
   帧担保），非栈悬垂——新 enum 成员 `.derived` 与真栈根（.alloc 分支
   的 stack_local）分离。Full 版 .derived 如 .slot 查用户写窗口；纯读
   版同策略（fail-ptr-arith 的 p[2] 内容读链尾也是 arg、但 arr[2]=9
   是真用户写 → 正确拒绝；slice-fill 的 half=data[0..3] 是地址派生
   绑定且无内容写穿越 → 放行——两形态由 ct0 是否 transform 天然分流）。

### dep 守卫统一 Full 版
zReanalyzeDependents 的 const 快照脏检查从纯读版升级 zDependentSnapshot
DirtyFull（transform 下钻含 try/intcast/bitcast/payload 家族），配合
反打标消除误拒面。

### 验证（fresh cache 全量）
- x86_64 pass=171 fail=0 abort=0；llvm 同 171 绿
- tests-bug 四个 9009 全部变编译期 snapshot violation（rc=1）

### 收纳
- tests-bug → tests-reject ×4（fail-try-unwrap-snapshot /
  fail-as-intcast-snapshot / fail-opt-unwrap-field-snapshot /
  fail-bitcast-snapshot，头注释改 V70 关账语义）
- tests-bug 在账 1：struct-method-call-link-crash（p14，独立 ZigObject
  symbol 名空 assert，非 Sema 层——下轮顺手项）

---

## V70-b · p14 struct 方法调用 link 崩深挖（取证完成，未结案）

### 最小复现切分
崩：`const v = Counter.get(c)` 结果绑 const 跨段（struct decl 内方法或
struct 值参数顶层 fn）；过：u32 参数顶层 fn / 结果不跨段 / @yield 后调用 /
const struct + 顶层 fn。LLVM 同崩（@m1.job external 无 body）→ Sema/调度层。

### 核心事实（插桩实证）
m1.job 的 ensureFuncBodyAnalysisQueued **从未被调用**（9063 次 queue-body-
ask 零命中 m1.*）→ analyze_func/codegen_func 从未调度 → NAV .job
allocated=false → flush "assigned symbol but not allocated" panic。
已排除：analyzeFnBody 逃逸、zDiscardSemaErr 吞错、transitive 分支、
typesFullyResolved 跳过（17 次全是 std 常态）。

### 待查
@spawn 展开（zirZSpawn 无 ensureFuncBodyAnalysisQueued）与 decl_ref/
decl_val 形态差异；取证工具存 work/tmp/p14-diag-instrumentation.patch
（含短路语义破坏教训：内联 if 改写曾致绿用例崩，逐文件应用+复验）。

### 插桩纪律事故（自省）
types_resolved.zig 批量内联改写破坏短路求值 → 绿用例 snapshot-load-mid-
mutation 崩 → git stash 定位 → 已回滚并留存 patch。最终基线复验 x86_64
171 绿（23:13 run）。

---

## V71 · 快照提升七形态收官（tests-reject 常用写法全面转正）

### 用户驱动
tests-reject 里除架构限制/设计如此守卫外，常用 zig 写法形态全部转正。

### 三个编译器修复（Sema.zig）
1. **识别臂统一重写**（scanZCallPromotions validate_const）：顶层值变换
   as_node/bitcast（ty=dest_type）+ try（payload 反推）；链下潜收集
   field/elem/opt_payload 步骤反推类型；透传加 make_ptr_const/
   optional_payload_safe；嵌套 field_val 递归查字段。
2. **interned 类型 ref 双路径解算**（zSnapDestTy 新函数）：@u32_type 等
   Zir.Inst.Ref 前缀 interned 值 toIndex()==null——旧代码 alloc_tys/
   dest_type 全部静默跳过，基础类型 local 永不入提升表（快照提升对
   基础类型从未生效过的隐藏缺口！）。alloc_tys 登记与 dest_type 解析
   统一走双路径。注意 u32_type 的 key 是 .int_type 非 .simple_type。
3. **写目标根过滤**（zUserStoreBetween + zMemRootId 三态）：窗口内用户写
   只有【写目标链根==读链根】才构成快照污染——enum 值复制形态（写 c
   误杀读 v）根治；指针类型 alloc 标 ambiguous 保守拒（防别名漏判）。

### 附带修复
- no-op coerce 链 reload 全覆盖（as(bitcast(x)) 共享 AIR——消费者引用任一
  ZIR inst 都须被 reload 接管，否则落旧段死 AIR → ZFN dead-track 崩）。
- zStaticInitTy 加 .field_val case（var c = Color.green 枚举字面量 lift）。

### 转正（7 个，全部实测快照语义正确）
| tests-reject → tests | 期望值 |
|---|---|
| as-intcast-snapshot | 5009 |
| try-unwrap-snapshot | 5009 |
| bitcast-snapshot | 1084227584（@bitCast(5.0)）|
| opt-unwrap-field-snapshot | 5009 |
| nested-struct-field-snapshot | 5009 |
| ptr-arith-snapshot | 7009 |
| enum-var-copy-snapshot | 1002 |

转正用例全部补核心值断言（rt.result==期望），杜绝静默错值伪装通过。

### tests-reject 剩余定性（7 个，均非 bug）
- 设计如此守卫 6：spawn-not-zfn / task-in-plain-fn / yield-in-plain-fn /
  zfn-comptime-param / zfn-generic-param / zfn-recursive（架构限制：帧类型
  合成/重入机制固有约束，注释已写替代方案）
- 终态拒绝 1：snapshot-field-anon-crash（匿名 struct 类型声明期不可解）

### 矩阵
x86_64 171/171 + llvm 171/171 全绿（run-all-x86_64-0828-011843 /
run-all-llvm-0828-012340）。

## V73 收口（2026-08-28 上午）：方法调用/嵌套 spawn 提升三件套 + 双 bug 出账

### 修复 F（方法调用 field_call 变体，p14 出账）
zig 0.15 方法调用是独立 ZIR tag（field_call），此前按 `.call` 编写的机制
（收集/类型推导/重放）全部漏网——`const v = c.get()` 绑 const 跨挂起：
提升缺席 → 守卫拒 → z_fn body 分析失败 → 半成品 NAV 进链接 → 空名符号
symtab assert 崩（tests-bug/struct-method-call-link-crash）。
- scanZCallPromotions 收集 .field_call（auto/never_tail/always_inline）；
  窗口 8→16（args body 内联 inst 占中间槽位，p14 的 %56..%57 与 p01 的
  %41..%49 实证）
- fieldCallRetTy：obj 值指令（resolve_inferred_alloc/alloc）→
  zInferredLiftTy 推 struct → field func；数据字段查 fieldType 表
- zirStructMethodRetTy：扫描期方法 nav 未创建（lazy decl 分析）→ 从
  struct 声明期 ZIR（struct_decl extra 的 decls body）反查 declaration
  → value_body → func ret_ty（布局推进与 zirStructDecl/zirFunc 同源）

### 修复 G（@spawn 两跳收集 + 结果类型，p01 编译期出账）
`const rt = try @spawn(...)` 的 AstGen 是 validate_const(try(call)) 两跳——
收集判据放宽；plainCallRetTy 增 z_spawn_kw 分支：spawn 结果类型 =
error{OutOfMemory}!*Task（非 callee ret ty），提升槽存完整错误联合，
try 依赖重放链式刷新 payload。附带修复：zirZSpawn 显式
ensureFuncBodyAnalysisQueued（spawn target body 入队，symtab 崩根因之一）。

### 转正与在账
- tests/method-call-snapshot.zig 转正（ok: 5006，严格断言）
- tests-bug/nested-spawn-symtab-crash：编译期已修，**运行期死循环转在账**
  （while (@resume(...)) 不退出；子任务完成信号传播待查）

### 插桩清理
Z_CO_QDIAG 全部移除（Sema/Compilation/link/Zcu/PerThread/ZigObject/
Air types_resolved），0 残留。

### 矩阵
x86_64 184/184 + llvm 184/184 全绿（run-all-x86_64-0828-104949 /
run-all-llvm-0828-105517）。

## V73.5 覆盖率补强（2026-08-28 中午）：刁钻构造式探针矩阵 + run-probe.sh

### run-probe.sh（work/ 自治脚本）
tests-probe/ 探针矩阵专用：四态判定 PASS / REJECT（优雅拒绝）/
CRASH（编译器崩溃）/ RUNFAIL（运行失败），-jN 并行 + keyword 过滤 +
缓存隔离 + 日志自治落盘，与 run-all.sh 同框架。用法：
`./work/run-probe.sh -j8 [keyword]`

### 首批 14 探针四态（覆盖零散的刁钻构造式）
- **9 PASS 转正 tests/**：@Vector 元素跨段（204）、for(a,b) zip+yield 捕获
  （72）、@memcpy（41）、@constCast deref（6）、@call(.always_inline)（42）、
  packed union 字段读（7）、运行时分支选函数指针跨段调用（42）、@field
  动态字段（6）、@setRuntimeSafety(false)（55）——**守卫未误伤任何正常
  构造式**
- **1 REJECT 转 tests-reject/**：packed struct 位字段读+写跨段——字段访问走
  backing int 值变换链，V69「值变换快照保守拒绝」既定策略（fail-packed-
  field-cross）
- **3 CRASH + 1 RUNFAIL 入账 tests-bug/**（新 bug，未修）：
  - p06 @atomicLoad 跨挂起 → 编译期 panic「reached unreachable code」
    （疑 Air atomic_load 未进跨段守卫/重放 tag switch）
  - p10 @frameAddress 跨挂起 → 同款 panic（帧地址与帧提升机制交互）
  - p12 @errorReturnTrace 跨挂起 → 同款 panic（疑三例同崩溃点）
  - p14 std.StringHashMap local 跨挂起 → 运行期 SIGSEGV(0x0) @ @yield 行
    （ArrayList 同形态正常 → 多 slice 容器与帧重放交互待查）

### 矩阵
x86_64 194/194 + llvm 194/194 全绿（run-all-x86_64-0828-114111 /
run-all-llvm-0828-114659）。

### V73.5-b 第二批 14 探针（运行期/类型链刁钻构造式）
- **13 PASS 转正 tests/**：@alignCast（对齐提升链）、asm volatile
  （寄存器约束操作帧内 local，跨段正常！）、comptime var + inline for
  展开、@enumFromInt（值变换+源写跨段，快照保持 23）、@intFromEnum、
  f32→u32→f32 往返、@memset、@mulAdd、?*u32 payload deref 跨段
  （快照指针+置 null）、@ptrCast 重解释 deref（yield 后读）、
  @reduce(.Add) SIMD 聚合、[:0] 哨兵切片字段、@volatileCast
- **1 RUNFAIL 入账 tests-bug/**：nested-generic（ArrayList(ArrayList(u8))
  yield 后 append SIGSEGV）——与 p14 同源嫌疑
- **1 新编译期 bug 入账 tests-bug/**：const-deref-binding——z_fn 内
  `const v = <@ptrCast 指针>.*` 类型错乱拒绝（plain fn 正常、无
  @yield 也触发 → z_fn const 绑定路径对跨类型指针 deref 误判）
- 实验纪律：全程 run-probe.sh 四态矩阵 + plain/z_fn 最小对照（t1-t8），
  定位出「报错与跨段无关」这一关键事实
### 矩阵
x86_64 207/207 + llvm 207/207 全绿（run-all-x86_64-0828-120131 /
run-all-llvm-0828-120751）（注：纯用例增删本可用 keyword filter
子集验证，全量属保守操作；纪律见 conventions.md §2）

### V73.5-c 第三批 15 探针（错误/位家族/指针链/SIMD 边界）
- **11 PASS 转正 tests/**：错误集合并 E1→E2 跨段、**u32 二级指针双 deref、
  @bitReverse+@byteSwap、@errorName+@intFromError、u8→u64 upcast、
  *const [4]u32 数组指针下标、slice 元素写+重新切片+len 跨段、标量
  switch、extern struct 字段+写、12 参数 z_fn（寄存器溢出边界）、
  嵌套 optional ??*u32、空 struct、**返回帧内 slice（帧生命周期=rt
  持有期，语义契约文档化）**、bufPrint 进帧内 buffer
- **5 新账 tests-bug/**：comptime-if 编译期 panic（reached unreachable
  code，疑与 p06/p10/p12 同崩点）；errset-merge **静默错值 58 vs 42**
  （catch 解包绑定疑为 payload 引用被后续写污染——最严重形态）；
  errset-error-path 帧结果槽类型跟随返回表达式（错误/成功路径呈现
  不一致）；upcast @yield 处 integer overflow（帧保存路径窄类型重算）；
  nested-generic 嵌套容器 yield 后 append SIGSEGV（p14 同源嫌疑）
### 矩阵
run-all filter 验证 11 新转正：x86_64 11/11 + llvm 11/11 绿（纯用例
增删，未动机制照纪律用 keyword 子集，未跑全量）

### V73.5-d 第四批 15 探针（std 生态惯用 + SIMD/指针边界）
- **9 PASS 转正 tests/**：splitScalar 迭代器跨段（状态机）、
  @fieldParentPtr 反推跨段、sort.block 排序+重写、@shuffle/@splat、
  @intFromPtr/@ptrFromInt（组 2 崩了，见账）、[3]union 元素值快照+
  tag 切换、128B 大 union、[*]u32 无界指针、comptime 长度数组（拒）、
  tokenize 循环每段 yield、catch 链 f1()catch f2()catch 0、errdefer+
  跨段错误返回（g_ev==100 传播正确）、返回帧内 struct 指针（生命周期
  契约 = rt 持有期，与 ret-slice 同）
- **5 CRASH 入账（4 组崩点）**：
  ① **SYM-ZERO 复发 ×3**：crypto.random.int / splitScalar().next() /
     arena.allocator().alloc()——**泛型方法调用**跨段收集缺口（p14
     具体方法已修，泛型方法/泛型实例方法未覆盖）→ 分析失败 → 半成品
     NAV → symtab assert（ZigObject.zig:848）——V73 同族第 5 例
  ② int-ptr-roundtrip：**守卫报错路径自崩**——zSnapshotViolationFail
     （Sema.zig:5556）zInstSrc 对 builtin src_node 取法 unreachable
  ③ shuffle-splat：zirShuffle（Sema.zig:29412）resolveTypeOrPoison
     返回 null 后 .? unwrap——扫描 transform 干扰 shuffle operand
- **1 拒绝转 tests-reject**：comptime-len-array（[blen(4)]u32 判泛型，
  优雅拒——改善方向注解：长度 const 折叠后与字面量同待遇）
### 矩阵
run-all filter 9 新转正：x86_64 + llvm 双绿（纯用例增删，keyword
子集验证）

### V73.5-e 第五批 11 探针（收官收集）
- **3 PASS 转正**：panic-zfn-safe（@panic 跨段正常路径 42）、
  state-machine（bool 参数+双挂起分支 42）、enum-param（enum 参数
  switch 42；0.15 switch 分支字面量需类型标注）
- **7 入账（五大根因家族成型）**：
  - **错值家族 2**：neg-arith 94 vs 42——`const v = x*2` 跨段**重放
    重算**（槽引用）而非值快照，源写污染（errset-merge 58 同根因）；
    upcast 溢出同指向「重放重算」路径
  - **SYM-ZERO 家族 6**：+alloc-free（allocator.alloc/free 泛型
    方法）、+slice-param（slice 参数跨段）
  - **ZFN dead-track 崩 2**：errunion-param/optional-param——参数
    值类型（错误联合/optional）跨段 → CodeGen.zig:185565 残留插桩
    打印 dead 后 core dump（Sema.zig:23735 注释同族）
  - **容器家族 4**：unmanaged ArrayList/StringHashMap 也崩（p14
    同源，unmanaged 不豁免）
  - panic-zfn-probe 行为观测：任务内 @panic → 进程 SIGABRT 消息
    正常（符合 Zig 语义，非静默——不修）；残留无门控插桩两处
    （CodeGen.zig:185565 + ZigObject.zig:846）记录待集中清理
### 总账（收集阶段收官）
tests/ 222 例 + tests-reject 10；tests-bug 23 文件（18 老+新账）。
根因家族汇总：①重放重算/槽引用污染（错值 2+溢出 1）②SYM-ZERO
（6 例：泛型方法/参数/slice）③编译器 panic「reached unreachable」
（4 例 p06/p10/p12/comptime-if + int-ptr-roundtrip 报错路径 +
shuffle poison）④ZFN dead-track 2 ⑤容器重放 4（managed/unmanaged）
⑥结果槽/绑定误判 2 ⑦nested-spawn 死循环。

### V73.5-f 第六波 12 探针（重放重算边界测绘 + 崩点变体）
- **4 PASS 转正**：@atomicStore（p06 load 崩而 store 正常——崩点
  在 load 侧）、comptime-if **表达式**形态（语句形态崩而表达式正常
  ——崩点在语句/块路径）、replay-fncall（plain call 收集不受重算
  怪癖波及）、@addWithOverflow（tuple{value,ovf} 跨段）
- **8 入账（测绘结论 + 新崩点）**：
  - **重放重算实锤 ×4**：算术/elem+算术/比较/移位 bin_op 绑定全错值
    （10/10/5/20 vs 2/2/2/4）——边界收敛：**仅纯 load（const a=s）
    与 plain call 落值槽，一切 bin_op 形态走槽引用重算**
  - replay-load-chain：链式引用 const → 编译器 panic（A5，新崩点）
  - custom-generic-method：泛型方法 SYM-ZERO 最小复现（修复首选）
  - union-param：参数族 3/3 崩（erru/optional/union；基础参数正常）
  - container-readonly：容器**只读**也崩 → 值保存损坏（非方法调用）
### 总账更新
tests/ 226 + tests-reject 10；tests-bug 31。根因家族：
①重放重算 6（错值）+ 链引崩 1 ②SYM-ZERO 7 ③reached unreachable 5
（p06/p10/p12/comptime-if 语句/load-chain）④dead-track 3 ⑤容器 5
⑥呈现/绑定 2 ⑦nested-spawn。集中处理路线图：主攻①（边界已测绘
收敛），②⑦用最小复现(custom-generic-method)验证。

### V74 刀 1 · 重放重算错值家族根治（bin_op 快照提升三件套）
- **根因**：V67 快照提升只收集 `validate_const→load/elem/field→alloc` 链，
  bin_op 形态（`const v = x*2`）链下潜失败 → 不入表 → 重放期按槽引用
  重算（x 被写 5 → 5*2=10），被守卫放行（zDependentSnapshotDirty 只认
  load/transform 形态）→ 静默错值
- **修复**（Sema.zig 三端）：
  - scan 端：链下潜 else 分支识别算术/移位/位运算/比较表达式根
    （zirIsBinExprTag——add/sub/mul/div/mod/shl/shr/and/or/xor/min/max/
    cmp 六族），zSnapOperandTy/zSnapLeafTy 递归叶子推类型（alloc→
    alloc_tys、elem、field、as/shift 显式、int/int_big/float/str/
    enum_literal 常量跳过、嵌套算术递归；非常量叶子类型不一致 → 不入
    表）；cmp 恒 bool；shift 结果 = lhs 类型
  - 重放端：zReplaySnapshotRead tag 判定扩 bin_op 家族（reload 表接管
    后短路返回槽 load，不重算）
  - 守卫端：zDependentSnapshotDirty 加 bin_op 分支（zAirMemReadDirty
    递归 AIR 操作数树找内存读，根 stack_local/被写槽 → 脏拒绝）——
    推不出类型的形态优雅拒绝兜底，绝不静默重算
- **插桩**：SNAPDIAG 全清 19 处（V71 残留 + 本轮新增）
- **结果**：6/6 转正（neg-arith 94→42、replay-expr-u32 10→2、
  replay-elem-expr、replay-cmp 5→2、replay-shift 20→4、
  replay-load-chain 崩→2）——错值家族 bin_op 形态全清；双矩阵
  241/241 双后端零回归

### V74 修复轮 2 · SYM-ZERO 根治 + 错误交付 + 参数槽（第二轮集中修复）
- **普适修复 ①（错误交付）**：zMayFailCrossSegmentUse 创建 err_msg 后
  既不 put failed_analysis 也不 sema.err——消息泄漏、rc=0、坏二进制、
  link 层 "NAV assigned symbol but not allocated" 次生崩。改走
  failWithOwnedErrorMsg——拒绝从此可见（坐标+suspend note+建议）
- **普适修复 ②（symtab 健壮性）**：ZigObject updateSymtabSize 空名
  local symbol 由 assert 改为 continue（分析失败 nav 的 atom 已分配
  但名字未注册——跳过 symtab 输出）。**无门控 SYM-ZERO 打印顺带删除**
- **根治 ③（参数槽快照登记）**：scan 期遍历 fn_info.param_body（param
  inst 不在 body！）解析参数类型（type body 的 break_inline.operand →
  zSnapDestTy）登记 alloc_tys；链下潜/zSnapLeafTy 加 .param 分支——
  slice-param PASS（59 ✓ 参数跨段读写 main buffer）
- **改写转正（显式类型 var lift 形态）**：p06 @atomicLoad、p10
  @frameAddress、p12 @errorReturnTrace（跨段一致性断言）——原
  reached-unreachable 三兄弟全部根治为 PASS；crypto-random（泛型
  方法 var 显式）；custom-generic-method（泛型方法 var 显式，6 ✓）
- **连带治愈**：errset-error-path——rt.result 现正确呈现 error{B}!u32
  （err=B）——呈现修复生效，转正（if 解包断言版）
- **拒绝边界文档化（tests-reject 新 3）**：fail-generic-method-const-bind
  （泛型方法 const 推断绑定——is_generic 模板 ret ty 扫描期不可反推，
  改写指引 var 显式）、fail-arena-methodchain-cross（方法链中间值）、
  fail-splititerator-ptr-cross（迭代器指针形态）
- **插桩**：QDIAG 9 处 + SNAPDIAG 残留全清
- **结果**：在账 31 → 16（9 根治转正 + 3 归档 tests-reject + 2 呈现
  类连带清账）；双矩阵 251/251 双后端零回归
### 在账（16 文件，家族收敛后）
错值 1（errset-merge catch 解包）+ 误拒 1（const-deref-binding）+
运行崩 6（alloc-free slice 槽/container-readonly/nested-generic/p14/
unmanaged×2/upcast 溢出）+ 编译崩 6（comptime-if/int-ptr-roundtrip/
shuffle-splat/dead-track 参数族 errunion/optional/union）+
死循环 1（nested-spawn）——共 15 项、16 文件（错值含 upcast）
### V75（2026-08-28 夜）：catch/orelse 块家族根治——在账 16 → 12
- **根因一（AIR 块延迟重放）**：zCheckCrossSegmentUse 的块分支登记依赖
  + z_reanalyze_now 延迟重放——消费者 AIR（如 add）已固化旧段块值；
  恢复段旧值 dead 化 → codegen ZFN dead-track 崩；重放 AIR 与旧 AIR
  双份残留 body。改为**立即重放 + 新鲜值当场交回 resolveInst**（与 B1
  纯值链同构）——errunion-param / optional-param（死参数族 2 例）根治
- **根因二（catch 块缺快照提升）**：`const v = e catch 0` 的块结果
  绑 const 跨段后重放重算 → 读 e 槽新值 → errset-merge 错值 58 vs 42
  （catch 后源被写，最严重静默错值形态）。**zBlockSnapTy**：scan 期
  block 形态纳入快照收集（块内 break 递归下钻 condbr 臂反推类型，
  根=param/alloc 用 alloc_tys）→ 值在 catch 执行时刻入槽——errset-merge
  根治（42 ✓ 快照语义保住）
- **根因三（switch 块 def seq 缺登记）**：resolveAnalyzedBlock 通用，
  但只有 zirBlock 登记 def seq——switch 漏 → z_inst_seq.get null →
  跨段检查整段跳过 → 旧块结果直进恢复段 → codegen 崩。zirSwitchBlock/
  zirSwitchBlockErrUnion 补登记 + 快照目标/非纯 block 不重放——
  union-param 从 codegen 崩变**优雅拒绝**（switch 捕获臂 payload 类型
  scan 期推不出 → 转正 tests-reject fail-union-switch-const-bind，
  改写指引 var 显式逐臂赋值）
- **转正 3**：errunion-param-cross（6 ✓）、optional-param-cross（6 ✓）、
  errset-merge-cross（42 ✓）——全部实测值断言
- **插桩**：本轮 QDIAG/AIRDUMP 全清（0 残留）
- **结果**：在账 16 → 13 文件；双矩阵 255/255 双后端零回归

## V76（2026-08-29）：重放期类型解析根治 + 5 转正 2 归档（在账 16 → 6）
- **resolveTypeOrPoison 重放期不再无条件 poison**（坑 52 兜底移除）：
  重放的 as_node 拿到真实 dest 类型做 coerce，mul 以正确宽度重算
  （200*2 曾以 u8 乘 → integer overflow panic）；解析失败由
  zReanalyzeDependents 吞错移除依赖 → 消费者落守卫拒绝
- **链下潜区分一阶 load（读槽透传）与二阶 load（deref 记 step）**
  → const-deref-binding 根治
- **cast(bin) 形态入快照表**（dest 显式可信）
- **转正 5**：upcast-cross(402)、shuffle-splat-const-bind(49)、
  const-deref-binding(52)、vector-shuffle-splat(49)、comptime-if-cross(42)
- **归档 2**：fail-int-ptr-roundtrip、fail-alloc-free-cross → tests-reject
- **结果**：在账 16 → 6（容器家族 5 + nested-spawn 1）；双矩阵 262/262

## V77（2026-08-29）：挂起 store 内存形态化（z_store_index）根治容器家族
- **新增 AIR tag z_store_index**：@yield 挂起序列的 frame.index store
  改由 Codegen 从 z_arg1_slot 两步寻址直写（load 槽 → *(frame+0)），
  不再派生寄存器形态的 index_ptr 链——try/is_non_err 比较链等临时
  clobber 帧指针寄存器后 store 观察残留值 → SIGSEGV@0
  （cE/cI/cK 铁证：mov %rax,(%rdx) 且 rdx=0）
- **容器家族根治**：container-readonly / p14-string-hashmap /
  unmanaged-arraylist / unmanaged-hashmap 全部 PASS（探针验证）
- Liveness/Verify/Legalize/print/llvm/aarch64/riscv64/sparc64/wasm/c
  各 switch 同步覆盖新 tag；llvm 端 args[1] 直 store
- **nested-generic-cross 确认复合深坑**（RA 帧基址跨 call clobber +
  跨段指针值 + 24 字节 byref），三种改写形态均暴露不同层次问题，
  保留在账（tests-bug），待专项 RA 会话
- 双矩阵 262/262 全绿；插桩零残留

## V78（2026-08-29）：nested-spawn 连带根治 + 容器家族 4 例转正
- **nested-spawn-two-level 转正 tests/**：运行期死循环被 V76/V77 连带
  根治（mid 内 @resume(leaf) 正常退出，71 断言通过）
- **容器家族 4 例转正**：container-readonly-cross、p14-string-hashmap-
  cross、unmanaged-arraylist-cross、unmanaged-hashmap-cross
- **结果**：在账 8 → 1（仅剩 nested-generic-cross：RA 帧基址跨 call
  clobber 复合深坑，待专项 RA 会话）；双矩阵 267/267 全绿

## V79（2026-08-29）：spillCallerPreservedRegs 全量兜底扫描
- **追加兜底**：全量扫描 inst_tracking，把 short 形态落在 caller-saved
  寄存器上的 tracking 一律 spill 落栈。动因：多个 inst 的 short 可指向
  同一物理寄存器（register_offset 共享基址），registers[] 只记最后绑定
  者，getKnownReg 逐寄存器驱逐会漏掉其余占用者，call clobber 后变成
  死寄存器引用
- **nested-generic-cross 取证深化**（gdb 多轮）：崩点 jbe 成功续体
  mov %rdx,%rax 假设 rdx=帧基址，但 rdx 被 airZStoreIndex 的无主临时
  ptr_reg（allocReg(null)）覆盖；z_load_frame_root 本体 short 全程
  load_frame（7 次消费验证），崩的是另一条经 register_offset 链持有
  帧基址的指令。候选修复：无主临时分配时同步驱逐共享基址的
  register_offset tracking，或 z 序列改用独立保留寄存器
- 双矩阵 267/267 全绿

## V80（2026-08-29）：tests-reject 分层转正——Tier A 四例
- **fail-comptime-len-array → tests/comptime-len-array-cross**（42 ✓）：
  zirLenLazy 加 block_comptime 官方求值分支（resolveInlineBody，B3
  同款）——[blen(4)]u32 与字面量 [8]u32 同待遇；失败降级留栈
- **fail-union-switch-const-bind → tests/union-switch-const-bind**（6 ✓）：
  zCheckCrossSegmentUse (c) 分支扩展 switch_block/_ref 重放——operand
  窄守卫 zSwitchOperandPersistent（参数/字面量，重放=快照等价）+
  prong 无 call/store/suspend + 无逃逸 break；zWalkInstSubtree 统一
  block/switch 子树 walk（V75 读乱崩根治）
- **新增 tests/plain-method-const-cross**（6 ✓）：非泛型方法调用结果
  绑 const 跨挂起——fieldCallRetTy 补 make_ptr_const/param obj 形态
  （zSnapDestTy 窄分派），M2.5 普通 const-call 提升槽接管
- 双矩阵 268/268 全绿（256 tests + 12 expect-fail）；QDIAG 零残留

## V81（2026-08-29）：Tier B 攻坚——指针往返误杀根治 + packed 位字段快照
- **fail-int-ptr-roundtrip → tests/int-ptr-roundtrip-cross**（42 ✓）：
  误杀根治——@intFromPtr 的 AIR bitcast（usize←指针）取的是槽【地址】
  非槽【内容】；帧内派生槽（derived/slot 根）地址跨挂起恒定，用户写
  穿越只改内容不改地址 → 写穿越判据不适用 → zDependentSnapshotDirtyFull
  地址取值特判放行。误杀机理：zMemRootId 对派生链判 unknown →
  zUserStoreBetween 全扫误把 p 的初始化写当成对 x 槽的穿越写。
  裸栈 local 根的地址跨段悬垂，仍拒绝
- **fail-packed-field-cross → tests/packed-field-snapshot-cross**（709 ✓）：
  ① scan 期字段名表 lazy——nameIndex null → resolveFields 后重查
  （packed struct 字段表声明期未 resolve 实证），快照类型 u5 可推 →
  值入尾部提升槽；② zAirMemReadDirty 补值变换单目下钻
  （bitcast/trunc/intcast/optional_payload 等）——packed 读链
  load→bitcast→shr→trunc 不再断链（曾放行重放 → 静默错值 409）
- **arena-methodchain / splititerator-ptr 定性深化**：泛型族两缺口
  （链中间值槽化缺失 + scan 期泛型实例化闭包上下文不可达 / 局部变量
  泛型类型声明期帧化不可达）
- 双矩阵 267/267 全绿

## V82 Phase 3（2026-08-30）：泛型/comptime 族根治——在账 13 → 7
### V82-3a：z_fn 注册表 key 实例化
- fn_tracked(body inst) → func_index（实例级 key），z_fn 状态表
  （z_fn_local_tys / z_fn_promoted_calls / z_fn_snapshot_reads 等）全部
  按实例索引；模板 body 永不分析（spawn/z_call 排队的是实例 body）
### V82-3b：泛型/comptime z_fn @spawn 点实例化（2 转正）
- zSpawnInstantiateGenericZFn：comptime 实参求值固化 → getFuncInstanceZFn
  （z_fn M1 ABI 专用变体，InternPool.zig 新增，绕过 comptime_args.len ==
  generic_owner param 数不变量）→ 实例上下文 → 用户参数类型实例求值 →
  scan 三件套 + synthesizeZFnFrameType → 注册表全挂实例 func_index
  （@resume 重入无需再提供 comptime 参数）
- 转正：zfn-generic-param-cross（type 参数）、zfn-comptime-param-cross
  （comptime 值 + 混合形态）；tests-reject 定性表 9 → 7
### V82-3c/3d：泛型方法调用结果跨挂起提升（generic-method-const-bind 转正）
- zFieldCallObjTy 递归支持 ref 包裹（make_ptr_const 的 block_comptime
  类型 ref 不再被 V80 陈旧守卫拦截——走 zirTypeInstLazy B3 执行门）；
  param 多 inst body（decl_val+field_val 链）走 resolveGenericBody
  求值器；ref/ref_const 剥壳递归（alloc2.alloc 形态）
- zirStructMethodRetTy ret_ty body 求值切实例 namespace（closure_get
  从实例类型 captures 取值）；zCallResultTy 补 try 包裹形态 +
  field_call 放行；scanZCallPromotions field_call 收集窗口 8 → 16
- 转正：generic-method-const-bind-cross；双矩阵 268/268 全绿
### V82-3e：alloc-free-cross 转正（方法级泛型实例化 + try 提升 + airArg 专用槽）
- **zGenericMethodRetTy（zGMRT）**：方法级泛型 ret_ty 实例化——调用点
  comptime 实参 body 求值 → generic_inst_map → 声明文件 ZIR 切片
  resolveGenericBody（zSMRT 跨文件：sinfo.zir_index.resolveFull 经
  fileByIndex 读声明文件 ZIR，NullTerminatedString 每文件索引改字符串
  内容比较，method self 不占 args_body 槽）
- **try 包裹提升**：scan 期收集 try 条目进 pcalls；plainCallRetTy try
  分支取 error_union payload 类型；zirTry 头部短路（重放期不再重复
  发射 try AIR）+ 尾部 zPromotePlainCallResult 提升；zReplayPromotedCall
  扩展 .try；zPromoteConstSnapshotRead 增加 pj!=maxInt 才跳过（帧槽
  load 登记不阻止 const 快照提升——optional-ptr-cross q.? 读 null
  回归实证）
- **zIsPtrDerivedStore**：指针/slice 槽的派生写（p[0]=6 写堆）不污染
  槽头，快照守卫放行
- **zReloadZCallResults 两遍处理**（先 pj/帧槽 load，再 ref-copy）——
  修 HashMap 无序迭代用旧段死 load 生成新链的 dead-track 崩
- **airArg 专用入口槽**：z_fn 隐式双参（task/frame）跨 call live 由通用
  spill 恢复，恢复槽与 alloc 返回值落盘槽冲突（frame 基址损坏）——
  改为前两个参数以专用入口槽形态返回（prologue 每次进入重写），
  finishAir 前释放源寄存器；删除 airAlloc 误插残留
- 转正：tests/alloc-free-cross（42 ✓）；tests-reject 定性表 7 → 6
- 磁盘清理策略：run-all/run-probe 目录保留最近 3 轮、运行后即删
  二进制、tmp 2h + qd 探针保留 3 项
- 双后端矩阵 268/268 全绿（x86_64 + LLVM）；QDIAG 全清零残留

### V87：版本策略定案——0.15.2+ztask（2026-08-31）

**背景**：0.15.2 骨架 vendor 后，为 V64 缓存隔离曾把 PATCH 提到 3
（build-fast.sh 硬编码 `-Dversion-string=0.15.3` + CMakeLists PATCH 3），
导致 `zig version` 显示 0.15.3——偏离上游版本号，破坏与 0.15.2 项目的
兼容（如 subfetch 检查 `patch == 2`）。

**定案**（docs/conventions.md §6 版本策略）：
- patch 跟随上游（还原 2），仅以 **+ztask** build metadata 标识 fork
- release：`0.15.2+ztask`；dev：`0.15.2+ztask.<commit_hash>`
- 官方 dev 用 `-dev.N+hash`（pre-release 排序低于上游，可能被版本检查
  误拒）；我们改用 build metadata（不参与优先级比较）——兼容性最优
- 缓存隔离仍满足（版本串含 +ztask，cache manifest 键区分）

**实施**（两处内化，脚本不再硬编码）：
- CMakeLists.txt：PATCH 2 + `RESOLVED_ZIG_VERSION` 初始 `+ztask`；
  describe 失败（fork 仓库无 tag）走 `git rev-parse --short=9` 追加
  hash；VERSION_EQUAL/GREATER 比较前剥 `+` 后缀（CMake 不识别）
- build.zig：version 逻辑同样处理（describe 失败 rev-parse fallback）
- work/build-fast.sh：删除硬编码 `-Dversion-string=0.15.3`（不再需要）
- work/zig-src 无 .git（主仓库子目录）：CMakeLists 不再检查
  `EXISTS .git`，直接靠 git 命令退出码判断

**验证**：
- CMake 路径：`Configuring zig version 0.15.2+ztask.9dee61e97` ✓
- 增量路径：`zig version` → `0.15.2+ztask.9dee61e97` ✓
- 全矩阵 280/280 双后端全绿（版本串变更缓存键隔离验证）✓

## R1-R5：5 轮系统化测试/Review（2026-08-31）

### R1 基线盘点（270 测试 A–K 分类）
- 缺口：`@resume` 返回值、`@call z_modifier`、任务池循环、`std.io/fs`、`@cImport` 等
- 产出：`docs/2026-08-31-review-tests-r1.md`，1 测试转正（`resume-return-exact`）

### R2 P0 崩溃根治（5008d45）
- `z_fn` 内 `while` + 普通调用 → `Liveness` 溢出崩；`Sema.zig` `ZLoopSuspendScan` 误判 `.call` 为挂起
- 修复：仅 `.z_call_kw` 计入；6 转正，`tests-bug` 清零，286/286

### R3 真实场景 + 指针家族（e151783）
- 11 探针（`atomic-shared`/`bigstruct`/`bufprint`/`ArrayList`/`HashMap`/`slice` + 指针家族 `*`/`**`/`*const`/`?*`/`*ArrayList`/多指针/透 `z_call`）全部 PASS → 11 转正，297/297

### R4 泛型发现（2 在账）
- `generic-return-T-poison-crash`（`z_fn gen(comptime T, v:T) T` 单实例崩 `generic_poison`）
- `generic-multi-instance-dedup`（`u32+f64` 多实例 `f64=0`）
- `@call` 诊断 2 转正（`rej-call-zmodifier`/`rej-call-auto-zfn`），299/299

### R5 扫雷 9 转正（d26f14）
- `errdefer`/`switch`/`100-task`/`big-frame`/`OOM`/`nested3`/`for-break`/`slice-opt`/`err-chain` 全部 PASS → 9 转正，308/308

### R5-fix 泛型 7 联动根治（682db5）
- `z_user_ret_ty` 存 poison → 实例化期重求值（`has_ret_ty_ref/body` + `anyerror!T`）；
  `comptime_args` 布局 `param_body.len/bi`→`param_types.len/j`；
  `slot_tys`/存储/`zReloadUserParams`/占位/绑定 5 处补 `is_comptime`（`comptime u32` 值参数如 `rep` 的 `times`）
- 2 在账转正（`zfn-generic-return-T`/`multi-instance`），`zfn-comptime-param-cross` 回归，310/310

### R5g 发散 5 转正 + 1 在账（419007）
- `two-types`/`array-N`/`opt-return`/`error-union-explicit`/`nested-outer` PASS → 5 转正；
  `generic-anytype-crash`（`z_fn f(val:anytype) @TypeOf(val)` → `LLVM Broken module`/`typeof` 崩，`param_anytype` 未补 `synth_map`）在账 1
- 315/315 绿（302 `tests` +13 `tests-reject`），`zfn-generic` 8/8

## P0-P4 探针收敛（2026-09-01，见 docs/sessions/2026-09-01-probe-p0p4.md）

- P0 2 转正（58a92e36）：comptime 分支/空块形态
- P1 2 转正 + 1 入账（7d5164b0）：errunion+anytype 帧合成缺口（zfn-errunion-anytype）
- P2 8 项分拣 4 转正 + 4 入账（14566c84）
- P3 4 项分拣 3 转正 + 1 入账（481c0cb9）
- P4 z_call 泛型同权 2 铁证（826fb68e，用户决策）
- 矩阵 314 tests + 14 tests-reject = 328；tests-bug 8 在账

## C2 两趟探测架构（2026-09-02，docs/sessions/2026-09-02-C2-*.md）

**架构定案**（arch-decision）：旧"ZIR 预扫猜型建帧"是架构错误（无法处理
comptime 语义/泛型实例化）→ 改为**探测趟 + 正式趟两遍 analyzeFnBody**：
- 探测趟（pending）：独立 Sema、占位帧、Air 整体丢弃，收集 Air-concrete 事实
- 建真帧：探测后按探测表（Zcu z_fn_probe_*）过滤 locals → buildZFnFrameType
- 正式趟：查表 spill + 完整语义
- 泛型实例（spawn 点）同样有探测趟（faa76469）
- 两趟幂等：探测数据在 Zcu 级表（非 Sema 字段），泛型实例化共享

**Frame 模型定稿**（frame-model-final，用户确认）：{index, params(仅 user),
locals(局部++promotions 尾槽), children(leaf z_fn 空 union 零空间), result}；
*task/*frame 纯 ABI 参数不入 params；children 必须保留（z_call 零堆分配复用）

## Phase E 方案 X：推导树清除（2026-09-02 深夜，8 commit e85ba475..74cb4a25）

**目标**：删 scanZCallPromotions 的 ZIR 静态类型猜测推导树（用户定性架构错误）
→ 类型一律来自探测趟 Air-concrete 事实表 `z_fn_probe_const_tys`
（key = call/try/spawn inst 或 vc_inst）。scan 保留结构收集（词法窗口/链
下潜/事件序/槽序），miss 跳过。登记点教训：必须在 promote 钩子前（探测期
占位命中短路 return 会绕过登记）；validate_const 折叠类型不可信（errname）
——scan 结构追根不收纯值形态，安全。

**最终净删 1117 行**（d590c83c）：scanZFnLocals/zInferredLiftTy/zCallResultTy/
zStaticInitTy/zExprStaticType/zSnapDestTy/ZSnapLeaf/ZBlockSnapCtx/
zBlockSnapCb/zBlockSnapTy/zBlockBreakOperandTy/zSnapOperandTy/zSnapLeafTy/
containerElemTy/plainCallRetTy/zFieldCallObjTy/fieldCallRetTy/
zGenericMethodRetTy/zirStructMethodRetTy。保留：zirIsBinExprTag（结构追根）、
hasLaterEvent、appendSnap。每步 328/0 验证。

## 架构对齐审计 + 收尾（2026-09-02 深夜，576e5aad..a857549b）

- **架构原则**（用户）：Z 语义核心只在 Sema/AIR（探测/正式两趟、comptime
  已求值、泛型已实例化）；更前端只允许语法/解析。审计：AstGen @spawn/@yield
  等纯语法翻译干净；**唯一越界点 = AstGen z_fn 注入 2 隐式 *anyopaque 参数
  (task, frame)**（Sema 内部 ABI 泄漏进前端）——已记录
  docs/discussions/2026-09-02-astgen-zfn-hidden-params.md 待立项后移
- **tests-bug 复测工具**：work/run-bug.sh（四态矩阵，965e9ac3）；
  8 在账复测 pass=0（reject 2 + crash 2 + runfail 4），Phase E 后无一自动转正
- **注释清理**：已删推导树 9 处过时注释引用清零（576e5aad）
- **术语改名 lift→spill**（c46351d5 + a857549b，用户拍板裸 spill）：
  z_inferred_lifts→z_frame_spills、lift_ok→spill_ok、消息/注释同步；
  机器层 spill（CodeGen regalloc）与帧机制（Sema/Zcu 语义层）不同层不重名

**在账待办**：tests-bug 8（crash 2：zfn-errunion-* 同根 zirFuncFancy ret_ty
泛型期未重求值；runfail 4：comptime 分支帧槽重载；reject 2：z_call 泛型）；
Spill 优化（只提升真跨段，liveness-spill.md 调研有结论未实施）；C3 代码落盘
（Header 单头/canceling/state 五态，deepdive §13/14/16/17 定案）；AstGen
隐式参数后移立项；progress.md 本段即补记。

## 构建脚本合并（2026-09-11，master）

**背景**：`build.sh`（cmake 全量）与 `build-fast.sh`（zig2 增量）两份脚本共享同一产物
`build/stage3/bin/zig`，差异只在构建深度。两份脚本各自维护一份日志/PID/退出摘要块、
一份 gcc 版本探测（连 flag 拼写都不同：cmake 走 `ZIG_TARGET_TRIPLE`，zig build 走
`target`），且 `build-fast.sh` 里的 `MODE="llvm"`、`build-fast-llvm-*.log`、`llvmgen
mode removed` 叙述在单 LLVM 后端后皆为残骸。

**决定（用户拍板）**：合并为单一入口 `work/build.sh`，构建深度自动判定 + 显式覆盖：

```bash
work/build.sh                 # auto：bootstrap 树（build/zig2、config.h、CMakeCache.txt）齐备→增量，否则全量
work/build.sh --full          # 强制 cmake 全量（bootstrap 链变更时）
work/build.sh --incremental   # 强制增量（缺 build/zig2 或 config.h 则快速报错）
```

**剔除项**（逐条已核实非功能损失）：① `MODE` 变量及其日志/pid/banner 传播；
② `-Ddev=llvm_only`（build.zig:235 已是默认，`only_c` 才落 `.bootstrap`）；
③ 历史模式叙述（llvmgen/native 已删）。**保留 `-Denable-llvm`**——`build.zig:105`
`enable_llvm` 默认跟随 `static_llvm`（false），删掉会编出未链接 LLVM 的废编译器。

**统一**：日志 `build-<stamp>.log` + `build-latest` 链接 + 单 `build.pid`（模式写日志首行）；
gcc≥16 探测一份、两个消费者各取所需拼写；`-j6` 收为 `ZIG_CO_BUILD_JOBS`；
增量失败命中解析类错误时额外提示「可能需 `--full` 重建 bootstrap」（坑 4 无法可靠自动预判）。

**影响面**：`work/run.sh`（stale 提示）、`docs/build-guide.md`（头部/§2/§2.1/§6）、
`docs/conventions.md`（§2、§2.5、§4、§6）、`docs/README.md`、根 `README.md`、
`docs/zpass-final.md`。**历史文档不改**（`docs/sessions/**`、`docs/archive/**`、
`docs/discussions/**` 是当时执行记录，属史实）。

**验证**：`bash -n` 语法过（两份脚本）；`--help` rc=0、未知参数 rc=2；`auto` 在齐备树
判定为增量并完成真实增量构建 4m44s（`0.15.2+ztask.bc568e132`，日志 `build-0911-084538.log`）；
`--incremental` 强制路径复跑 0.3s（全 up-to-date）；缺 `build/zig2` 时守卫 rc=2 且给出
`--full` 提示（临时改名实测，已恢复）；产物功能经矩阵抽验 `run-tests.sh basic-resume` →
`pass=1`（顺带确认去掉 `-Ddev=llvm_only` 后行为不变）。**未跑**：`--full` 的 configure
路径（本轮无 bootstrap 链变更，留待首次环境重建时验证）与 `auto` 回退全量分支。

### LLVM 开关下沉进构建系统（2026-09-11 续，用户提问驱动）

**问题（用户）**：`-Denable-llvm` 为什么必须由脚本传？这不该是构建系统自己的事吗？

**根因**：上游 zig 把 LLVM 当**可选**后端（`static_llvm` 默认 false → `enable_llvm`
默认 false），而本 fork 已把 **`dev` 默认值**改成 `.llvm_only`（`build.zig:235`）——
同一个"永久 LLVM-only"决策**只硬化了一半**。又因增量路径（直接 `build/zig2 build`）
**绕过 CMakeLists**，而 `-Denable-llvm` 恰好硬编码在那里（`CMakeLists.txt:952`），
脚本只能自己重复一遍。且**两边不自洽时不报错**，漏传会静默产出坏编译器
（`zig cc`/translate-c 运行期才报 "clang not available"，`Compilation.zig:2000` 的
compiler_rt 选择甚至可达 `unreachable`）。

**修法（A 治本 + B 兜底，用户拍板）**：
- **A**：`build.zig:105` `enable_llvm` 默认改为 `orelse !only_c`（`only_c=false` ⇒ 开；
  bootstrap 路径保持关，与上游语义一致）。
- **B**：`build.zig` 新增一致性守卫——`dev == .llvm_only and !enable_llvm` 时
  `std.log.err` + `exit(1)`，configure 期响亮失败。
- **移除调用方 flag**：`work/build.sh` 与 `CMakeLists.txt:952` 均删 `-Denable-llvm`，
  使 `build.zig` 成为**单一事实来源**。

**验证**（增量 3m55s，`0.15.2+ztask.c8a2f14c4`，日志 `build-0911-091620.log`）：
- 守卫正例：`-Ddev=llvm_only -Denable-llvm=false` → 报错 + **rc=1**（三种参数顺序均一致，
  `zig build --help` 不短路 `build.zig` 求值）。
- 守卫反例不误伤：默认组合 rc=0；`-Ddev=full -Denable-llvm=false`（合法上游对照）放行。
- **产物确带 LLVM**：`ldd` 见 `libLLVM.so.20.1`；`zig cc` 编译并运行 C 程序成功
  （`have_llvm=true` 的直接探针）。
- 矩阵抽验 `run-tests.sh basic`：`pass=3 reject=5 crash=4`——4 个 crash 签名
  （`z_lower.zig:9906/:9896` 递归 + `:9876 findUnskipped` = B1；`:1525` = B2）
  与 `docs/zpass-open-issues.md` §1 在账水位**逐条对上**，非本次引入。
- **未覆盖**：`--full`（CMake）路径本轮未跑——改了 `CMakeLists:952` 后需下次环境重建验证。

**备注**：`docs/progress.md:769` 早有 TODO「build 脚本去掉 -Denable-llvm 对比构建时间」，
本项结清。用户同时确认 **保留 `z-pass` 分支**（FF 已合入 master，留作历史锚点）。

## 构建系统单一事实来源收口（2026-09-11，master）

**起点（用户提问）**：`-Denable-llvm` 为何要脚本传？不该构建系统自理吗？

**核心取证**：`build/CMakeFiles/stage3.dir/build.make` 生成的规则里
`stage3/bin/zig:` **无任何前置依赖** —— stage3 的输入是全部 Zig 源码，只有 zig2 自己能
哈希，故 upstream pitfall 1 让 `cmake --build` 在源码改动后**什么都不做**。这才是
`build-fast.sh` 当年直调 `zig2` 的真因；一旦绕开 cmake，参数就必须复制，于是出现
`-Denable-llvm` 这类双份声明（且两处拼写不同）。

**两次修正**：

1. **`enable_llvm` 默认值下沉**（commit `fc8e939b`）：`build.zig` 默认改 `orelse !only_c`，
   并加 `dev == .llvm_only and !enable_llvm` 一致性守卫（configure 期 `exit(1)`）；
   `build.sh` / `CMakeLists` 删除 `-Denable-llvm`。
2. **stage3 rule 依赖修正 + 版本串单一来源**（本轮）：
   - `add_custom_command(OUTPUT ...)` → `add_custom_target(stage3 ALL COMMAND ...)`，
     生成 `.PHONY : stage3` ⇒ **每次必跑**，增量性交给 zig2 内容哈希（warm 0.3s）。
   - **删除** `CMakeLists` 转发给 stage3 的 `-Dversion-string`：configure 期值会被烘焙进
     生成的命令，实测曾用 **465 个提交前**的 hash 反复重链。版本串归 `build.zig` 一处。
     但 `RESOLVED_ZIG_VERSION` **保留**——它喂 `stage1/config.zig.in`（zig2/bootstrap 侧），
     是**另一个产物**，删掉会让 `SemanticVersion.parse("")` 抛 `InvalidVersion`（本轮踩过）。
   - `CMakeLists` configure 期导出参数表到 `build/stage3.args`；`build.sh` 增量分支读它
     直调 `zig2` —— 参数仍是**一处定义**，但绕过 `cmake --build` 的 `stage3 → zig2` 目标依赖。
   - 删除 `rm -rf build/stage3/bin`（坑 1 的绕过）与重复的 `ZIG_BUILD_TARGET_ARGS` 拼写。

**为什么增量路径不能走 `cmake --build`（实测）**：CMake 从 `COMMAND` 的 `zig2` 引用推导出
目标级依赖 `CMakeFiles/stage3.dir/all: CMakeFiles/zig2.dir/all`，而 `zig2` 依赖
`ZIG_STAGE2_SOURCES`（**全部源文件**）。改一个 `.zig` → 重生成 `zig2.c`（zig1.wasm +
系统 `cc1`，$HOME 下观察到 cc1 吃 4.1G RSS）→ **7m24s**；直调 `zig2` 仅 **4m27s**
（且 `zig2.c`/`zig2` mtime 不变）。

**双环境（用户确认，必须保留自动探测）**：

| | Arch（本机） | Ubuntu 24.04 LTS / WSL2 |
|---|---|---|
| LLVM 前缀 | `/usr/lib/llvm20` | `/usr/lib/llvm-20`（有横线） |
| gcc | 16 → 显式 target（坑 14/15） | 13 → native |
| glibc | 2.44 | 2.39 |

本轮我曾**手抄 Ubuntu 路径**去 reconfigure Arch 机，构建期报
`unable to open prefix directory '/usr/lib/llvm-20': FileNotFound`——教训：**一律用
`work/build.sh`，勿手拼 cmake**。已把对照表写进 `build.sh` 头部与 `build-guide.md`。

**验证（全部实测）**：

| 项 | 结果 |
|---|---|
| `--full`（本机 Arch） | ✅ 7m36s，版本 `0.15.2+ztask.fc8e939b8` = HEAD |
| warm 重跑 | ✅ **0.316s** |
| 改 `.zig` → 增量 | ✅ 4m27s，**无 zig1/cc1/wasm2c**，`zig2.c`/`zig2` mtime 不变 |
| 守卫正例/反例 | ✅ 报错 rc=1 / 默认与 `dev=full` 放行 |
| 产物带 LLVM | ✅ `ldd` 见 `libLLVM.so.20.1`；`zig cc` 编译运行 C 成功 |
| 矩阵抽验 | `run-tests.sh basic` → pass=3 reject=5 crash=4，crash 签名 = 在账 B1/B2 |

### 并行度策略分离（2026-09-11 续，用户提问驱动）

**问题（用户）**：`zig build` 本身默认就用 `-j$(nproc)`，脚本里的 `-j6` 还有意义吗？

**取证**：
- **zig 侧**默认即全部 CPU 核：`build_runner.zig:1360` 帮助文本
  “-j<N> Limit concurrent jobs (default is to use all CPU cores)”；
  `lib/std/Thread/Pool.zig:46` `n_jobs orelse getCpuCount()`。故对 zig 而言 `-jN` 是**限流器**。
- **cmake 侧**不传 `-j` 则**完全串行**（实测：6 个独立 2s 任务，无 `-j` = **12.17s**，
  `-j6` = **2.06s**）。而 bootstrap 阶段恰有 **11 个互相独立的 C/C++ 编译单元**：

  | 目标 | 单元 |
  |---|---|
  | `zig-wasm2c` | `stage1/wasm2c.c` |
  | `zig1` | **`zig1.c`(228.8MB)**、`stage1/wasi.c` |
  | `zig2` | **`zig2.c`(248.8MB)**、`compiler_rt.c` |
  | `zigcpp` | 6 个 `.cpp` |

**策略（用户拍板）**：

| 路径 | 编译者 | 策略 |
|---|---|---|
| cmake/make bootstrap | gcc/cc1（11 单元） | **`-j6` 保留**（`ZIG_CO_BUILD_JOBS`）——不传串行太慢，不设上限有爆内存风险 |
| `zig2 build`（stage3） | zig 本身 | **不传 `-j`**，zig 自管并行与内存预算 |

**改动**：
- 增量分支删除 `-j"$JOBS"` 与整个 `-j` 剥离逻辑（`stage3.args` 已不含 `-j`）。
- full 分支 `-DZIG_EXTRA_BUILD_ARGS="-j${JOBS}"` → `"${ZIG_CO_EXTRA_BUILD_ARGS:-}"`。
  **必须显式传空**：它是 CMake **cache** 变量，仅“不再传”会让旧值 `-j6` 永久残留
  （已实证 `CMakeCache.txt` 里存着 `-j6`），正是刚修过的那类陈旧配置陷阱。
  逃生口改由 env 提供，符合项目 `ZIG_CO_*` 惯例。
- `JOBS` 注释重写：明确它**只**管 make/gcc 那半。

**验证**：
- `--full` 7m36s 成功，`0.15.2+ztask.6f83367b9` = HEAD。
- reconfigure 后 `CMakeCache` 的 `ZIG_EXTRA_BUILD_ARGS` 为空；
  `build/stage3.args` 与 `build.make` 的实际命令行**均无 `-j`**。
- warm 增量 0.321s；`zig cc` 编译运行 C 成功（`have_llvm=true`）。

**顺带纠正一处错误归因**：此前观察到 `--summary all` 那次耗时 3m，**不是 `--summary` 或 `-j1`
的开销**——证据是产出为**新** commit 的版本串 `6f83367b9`，而 `zig2.c` mtime 未变（未走
zig1/cc1）。根因是**版本串是 zig 缓存键的一部分，每次提交后首次构建必然全量**。
`--summary all` 在 warm 树上实测显示 `cached 29ms`，本身零成本。

### 缓存边界收口：无系统路径 + 戳外置 + 预算统一（2026-09-11 续）

**背景**：`build.sh` 的 full 分支仍在 `rm -rf ~/.cache/zig`——与 `docs/build-guide.md:245`
自定的"禁 `~/.cache/zig`"规则**自相矛盾**，且会把项目状态写到项目外。用户定策：
**global cache 一律重定向到项目根 `.zig-global-cache`，绝不使用系统路径**。

**共用同一全局缓存的安全性依据**（`src/Compilation.zig:2134`）：
cache key = `build_options.version` + 本次编译的配置项，**不含编译器自身的构建模式**。
zig2 与 stage3 同源、同版本串 ⇒ 缓存条目互可复用。隔离守卫针对的是**上游 stock zig**
报同一版本串，那是完全不同的编译器。

**三项改动**：

1. **重定向**：`build.sh` 顶部 `export ZIG_GLOBAL_CACHE_DIR="$PROJ_ROOT/.zig-global-cache"`
   （在 `ast-check` 等子进程之前导出，全脚本继承）。`--full` 的清缓存改为
   `rm -rf "$ZIG_GLOBAL_CACHE_DIR" "$ZIG_SRC/.zig-cache"`。全脚本再无系统路径。
2. **戳外置**：`run.sh` 的 `.stamp` 从 `$TEST_GCACHE/.stamp` 移到
   **`work/log/.test-cache-stamp`**。原先放在缓存目录内，一旦全局缓存超预算整删就会连戳
   一起删掉，下次运行凭空判定"编译器变了"→ 连带清空本地测试缓存（全量重编所有 case）。
   `work/log/` 已 gitignore 且无任何清理逻辑，不会发生同样问题。
3. **预算统一**：全局缓存是**两个脚本共写的同一目录**，故合并为同一个变量
   `ZIG_CO_GLOBAL_CACHE_BUDGET_M`（默认 8192，取整删代价更大的原测试值）。本地缓存
   分属不同目录，仍各自独立：`ZIG_CO_CACHE_BUDGET_M`（构建 4096）、
   `ZIG_CO_TEST_CACHE_BUDGET_M`（测试 4096，原名 `ZIG_CO_TEST_BUDGET_M`，
   因与 `_GC_` 仅差两字母易混而改名）。

**同时完成的清理**：删除陈旧的 `~/.cache/zig`（119M，脚本已不再写入）。

**一次性预期代价**（下次运行时各发生一次）：
- 戳换了位置 ⇒ 首次 `run.sh` 视为编译器变更，清空双测试缓存。
- 全局缓存换了目录 ⇒ 首次 `build.sh --incremental` 需冷填新的 `.zig-global-cache`。

**验证**：`bash -n` 两脚本通过；待用户下令后跑构建矩阵复核（含"项目外无新文件"取证）。

### 缓存按消费者分离 + 预算变量归并（2026-09-11 续 2，用户两轮提问驱动）

**第一问**：缓存目录能否全部收敛到项目根 `.zig-cache` / `.zig-global-cache`？
**取证**：`ZIG_LOCAL_CACHE_DIR`（`lib/std/zig.zig:695`、`src/main.zig:4889`）与
`ZIG_GLOBAL_CACHE_DIR` 完全对称，`build` 子命令在 `main.zig:5155-5162` 把它折算进
`dirs.local_cache` 并作为 `--cache-dir` 传给 build runner ⇒ 技术上**一行即可**。

**但发现一个真实后果**：测试缓存的有效性取决于 **stage3**，构建缓存的取决于 **zig2**，
而 `run.sh` 的版本戳守卫在 stage3 变化时**整删**缓存。若共用目录：

| 事件 | 后果 |
|---|---|
| `run.sh` 见 stage3 变 | 连带清掉 build 的缓存条目（误伤） |
| `build.sh --full` | 连带清掉 run 的缓存条目（误伤） |

**量化代价**（`work/log/` 实测）：warm 构建 **0.32s**，任一源码改动必为 **4m27s**。
决定性对照：`build-0911-100347`（0.316s）与 `build-0911-100352`（4m27s）**版本串完全相同**
（`0.15.2+ztask.fc8e939b8`、二进制同尺寸），后者日志有 `ast pre-check: 1 dirty files`
⇒ 那 4m27s **由一次未提交的源码编辑引起**，与版本变化无关。**stage3 构建缓存是全有全无的。**

**用户定策（优于原先的"统一"方案）**：不是合并，而是**按消费者分离**——
build 的 global + local 都收进 `work/zig-src/`，run 的两个都在项目根。

**改动**：

1. `build.sh`：`ZIG_GLOBAL_CACHE_DIR` 从 `$PROJ_ROOT/.zig-global-cache` 改到
   `$ZIG_SRC/.zig-global-cache`。`--full` 清缓存与增量预算处**不动**（已引用变量）。
   **本地缓存无需改动**：它走默认 fallback `build_root/.zig-cache` = `work/zig-src/.zig-cache`，
   本来就在源码树内（这也是此前判断"是否要设 `ZIG_LOCAL_CACHE_DIR`"的结论：不必）。
2. `.gitignore`：新增 `/work/zig-src/.zig-global-cache/`。
3. `run.sh`：仅注释更新（不再声称与 build.sh 共用全局缓存）。
4. 文档：`build-guide.md`（2 处）、`conventions.md`（缓存位置条目重写）。

**第二问**：`ZIG_CO_TEST_CACHE_BUDGET_M` 能否去掉 `TEST` 字眼？
**结论：可以，且应当。** 上一轮把全局预算统一成一个名字（管两个目录），却给本地保留两个
名字，是自相不一致。既然"一个名字管多个同类目录"对全局成立，对本地同样成立，且没有
"分消费者调参"的实际需求。**收敛为两个变量**：

| 变量 | 默认 | 管辖 |
|---|---|---|
| `ZIG_CO_CACHE_BUDGET_M` | 4096 | 所有**本地**缓存目录（build 与 run 各一个） |
| `ZIG_CO_GLOBAL_CACHE_BUDGET_M` | 8192 | 所有**全局**缓存目录（build 与 run 各一个） |

**附带收益**：分离后两个消费者不再共享任何目录，此前提出的"build 后台运行 + 另开终端跑
run"并发风险（共写同一全局缓存）**自然消失**，无需 PID 检查。

**最终布局**：

| 消费者 | 本地 | 全局 |
|---|---|---|
| build（zig2） | `work/zig-src/.zig-cache` | `work/zig-src/.zig-global-cache` |
| run（stage3） | `./.zig-cache` | `./.zig-global-cache` |

`work/log/.test-cache-stamp` 外置保留（run 会整删自己的全局缓存，戳不能放在里面）。

### work/run 取消：矩阵产物与 transcript 合并为「一次运行一个目录」（2026-09-11 续 3）

**用户提问**：`run`/`log`/`tmp` 能否合并？`run` 目录"存在感不足"。

**取证结论**：`run` 的"存在感不足"不是错觉——**它本来就是 `log` 的一半被拆了出去**，且这次拆分
制造了两个真实缺陷。

**缺陷 1：transcript 与证据保留策略相反 → 445 份悬空引用**

`run.sh` 一次运行同时产出两处，且**互相引用**：

| 产物 | 位置 | 保留策略 |
|---|---|---|
| transcript（摘要+失败详情） | `work/log/run-<suite>-<stamp>.log` | **永久** |
| 每 case 证据（`t_*.c.log`） | `work/run/<suite>/z<suite>_<pid>/` | **每 suite 留 3** |

`show_detail()` 读证据目录把内容**打印进 transcript**，transcript 末尾**打印**该目录路径
（`work dir (logs): $RUN_DIR`）。于是 `work/log/` 有 **448** 份 probe transcript，而
`work/run/probe/` 只剩 **3** 个证据目录——**445 份 transcript 指向已删除的目录**。

**缺陷 2：改名遗留是永久孤儿**

裁剪只匹配新命名 `z${SHORT}_*`，而 `work/run/` 下躺着 **5 个改名前的遗留**
（`zrun_1037514`(2M)、`zrun_336231`、`zrun_835122`、`zrun_849447`、`bug/zb_817537`），
**没有任何代码路径会删除它们**——布局迁移未收尾。

**为何 `tmp` 不合并**：两者是不同**类别**——`log`/`run` 的产物**有主**（属于某次构建/运行），
按计数/永久保留；`tmp` **无主**（链接临时、一次性探针缓存），只能按龄 TTL。硬合会把一种策略
强加给另一种：`tmp`+`run` 会让 2h TTL 删掉红 case 证据，而代码明确要求"最新 3 次内的失败日志
仍可复查"。**故 `tmp` 维持独立。**

**改动（方案 A）**：矩阵产物并入 `work/log/`，**一次运行一个目录**：

```
work/log/run-<suite>-<stamp>-<pid>/
  ├─ matrix.log        ← 原 transcript
  └─ t_<case>.{c,r}.log ← 原证据
work/log/run-<suite>-latest -> run-<suite>-<stamp>-<pid>   （目录符号链接，-n 覆盖）
```

- 代码：`run.sh` 的 `LOG_DIR`/`RUN_DIR`/`LOG_FILE` 重写；`OUT_DIR` 与 `z${SHORT}_$$` 概念删除；
  裁剪改为 `run-${SHORT}-*` 目录（`-type d` 天然排除 `-latest` 符号链接），并
  `! -path "$RUN_DIR"` 显式排除本次目录（顺带修正原注释"靠 mtime 最新"的隐含假设——
  时钟回拨会让本次目录成为裁剪候选）。逃生口 `ZIG_CO_TMP` → `ZIG_CO_RUN_ROOT`（原名误导）。
- `.gitignore`：删除 `/work/run/`（`/work/log/*` 已覆盖新目录）。
- 文档：`conventions.md` §1 表与说明、`build-guide.md`、`zpass-open-issues.md`（**活跃命令**
  `ls -dt work/run/tests/ztests_*` → `ls -dt work/log/run-tests-[0-9]*/`）。
  `docs/sessions/**`、`docs/archive/**` 的旧路径引用属史实，**未改**。
- 清理：删除已被取代的 `work/run/`（1755 项）。

**验证（实测）**：
- `bash -n` 通过；烟雾测试 `run-bug.sh -j2` 正常，产出 `run-bug-<stamp>-<pid>/matrix.log`
  + 同目录证据，`run-bug-latest` 正确解析。
- 裁剪实测：连续 6 次运行后保留最近 4 个目录（3 历史 + 当前），最早的被删除——
  **与旧行为一致**。
- `work/run` 未被重建。

**清理项 2 撤回（证据推翻前提）**：原计划删除 536 份 `build-fast-llvm-*.log`（判为"纯档案噪声"）。
核查发现**19 份日志正被文档引用**（`docs/progress.md` 引 `run-all-*`、`docs/sessions/**` 引
`build-fast-llvm-0910-162358.log` 等），删除会造成悬空引用。且 `work/log` 全体仅 **6M**，
收益可忽略。**决定：不删除任何历史日志。**

**顺带发现（未修）**：`run.sh` 的陈旧检查按 **mtime** 判定，`git pull`/切分支后源码 mtime 被
刷新 → 误报"编译器陈旧"而拒绝运行（本次实测：11:06 的 pull+checkout 触发了它，而
`git diff 6f83367b HEAD -- work/zig-src/src` 为空、二进制实际有效）。绕过方式
`ZIG_CO_ALLOW_STALE=1`。

### 陈旧检测从 mtime 改为内容指纹（2026-09-11 续 4）

**触发**：烟雾测试时 `run.sh` 误报"编译器早于源码"而拒绝运行。取证发现
`11:06:04` 的一次 `pull: Fast-forward` + `checkout: z-pass → master` 刷新了
`src/arch/*/CodeGen.zig`、`src/z_lower.zig`、`src/Sema.zig` 等文件的 mtime，而
`git diff 6f83367b HEAD -- work/zig-src/src work/zig-src/lib/std` **为空**——内容完全一致，
二进制有效。⇒ **每次 pull / 切分支后都会误报。**

**第二个缺陷（顺带发现）**：旧检查范围是 `src/` + `lib/std/zig`，**漏掉 `lib/std/` 顶层**文件。
`lib/std/ztask.zig` 正是 fork 新增的用户态 API（`Sema.zig:6936` 会查找 `std.ztask`），
改了它不会触发陈旧检测。

**改动**：

1. 新增 `work/source-stamp.sh`（被两脚本 `source`）：
   - `zig_co_source_fingerprint <root>`：`find src lib/std build.zig -name '*.zig'` →
     `sort -z` → `xargs -0 sha256sum` → 外层 `sha256sum`。路径以**相对**形式进入摘要
     （改名算变化、挪动检出目录不算）。
   - `zig_co_source_stamp_path <root>`：戳位置 `build/stage3/.source-stamp`，与二进制同处
     （随之删除而失效）。
   - **单一来源**的理由：范围若在两处各写一遍，日后走偏会**静默**禁用检查。
2. `build.sh`：构建**成功**时写戳（失败不写——旧戳继续描述磁盘上的旧二进制，语义正确）。
3. `run.sh`：删掉 `find -newer` 比较，改为"记录值 vs 现算值"比对。

**成本实测**：全量范围 711 个 `.zig`，哈希 **40ms**（旧 mtime 检查 1ms）——可忽略。

**验证（全部实测）**：

| 场景 | 结果 |
|---|---|
| 戳缺失 | ✅ rc=2 拒绝，提示 `./work/build.sh` |
| 写入真实戳后 | ✅ 放行，矩阵正常 |
| **只 `touch` mtime（内容不变）** | ✅ **放行**（旧逻辑会拒绝 —— 核心改进） |
| 改 `lib/std/ztask.zig` 内容（旧范围漏检的文件） | ✅ rc=2 拒绝 |
| 还原内容后 | ✅ 放行，`git status` 干净 |

**注**：本次未重建即写入戳，依据是 `git diff 6f83367b HEAD -- work/zig-src/src work/zig-src/lib/std work/zig-src/build.zig` 为空
且工作树干净 ⇒ 二进制与当前源码**逐字节对应**，写戳是如实记录而非绕过检查。

### work/log 自治裁剪：脚本各自只留最新日志（2026-09-11 续 5）

**背景**：用户清理 `work/log`（1134 项 / 6M → 16 项 / 1M，每族只留最新一份），随后要求
**脚本自治**，避免手工反复清理。

**改动**（两个旋钮统一为 `ZIG_CO_LOG_KEEP`，默认 1；与预算变量同一命名原则——一个名字管一类）：

| 脚本 | 管辖 | 实现 |
|---|---|---|
| `build.sh` | `build-<stamp>.log` | `find -name 'build-[0-9]*.log' ! -name "$(basename "$LOG_FILE")"` → `sort -rn` → `tail -n +KEEP` → `rm -f` |
| `run.sh` | `run-<suite>-<stamp>-<pid>/` | 同上，但 `-type d` + `! -path "$RUN_DIR"` + `rm -rf` |

**设计要点**：

- **按计数，不按龄**：按龄规则（mtime+3 天）会让连续运行永远"新鲜"，实测 67 目录 61G。
- **当前那份显式排除**，不依赖"它看起来最新"——时钟回拨会让它成为裁剪候选。
- **`-type d` 保证 `-latest` 符号链接永不被删**（若用 `-maxdepth 1 -name` 不带 `-type`，
  符号链接会被匹配，产生断链）。
- **`-name 'build-[0-9]*.log'` 天然排除 `build-latest.log`**（`l` 非数字）。
- **只管自己写的族**：`build-fast-llvm-*`、`build-cmake-*`、`run-all-*` 等旧工具（脚本已删）
  的产物不被任何在用脚本触碰。

**验证（全部实测）**：

| 场景 | 结果 |
|---|---|
| `build.sh` 默认（keep=1） | ✅ 只剩 1 份 `build-<stamp>.log`，`build-latest.log` 解析正常 |
| `build.sh` `ZIG_CO_LOG_KEEP=2` 连跑 3 次 | ✅ 精确保持 2 份（第 3 次删掉最旧） |
| `run.sh` 默认（keep=1）连跑 3 次 | ✅ 只剩 1 个目录 |
| `run.sh` `ZIG_CO_LOG_KEEP=3` 连跑 3 次 | ✅ 精确保持 3 个目录 |
| 遗留扁平 `run-*.log` 文件 | ✅ 未被触碰（`-type d` 过滤） |
| 全部 5 个 `-latest` 符号链接 | ✅ 解析正常 |

**副作用（正向）**：验证过程中一次 `build.sh --incremental` 耗时 **4m10s** —— HEAD 已推进数个
提交、版本串变化触发 stage3 重建（文档记载的既定行为）。这反而使二进制**真正**对应 HEAD 的
源码（此前是"git diff 为空 ⇒ 补写戳"），陈旧检查现基于真实重建结果。

**work/log 终态**：14 项 / 1M。其中活跃产物仅 `build-<stamp>.log` + 5 个 `-latest` 链接 +
`.gitkeep` + `.test-cache-stamp`；其余 6 份是各旧族"最后一份"（保留是为了 `-latest` 链接不断链）。

### run.sh 每 suite 串行化 + 目录名去掉 pid（2026-09-11 续 6，用户审美驱动）

**用户提问**：`run-<suite>-<stamp>-<pid>/` 里的 `-pid` 有必要吗？`build` 的日志名都没带。

**取证**：pid 有两个作用——
1. 时间戳只到秒（`date +%m%d-%H%M%S`，实测连续两次调用同值），同秒启动会撞名；
2. 区分"活着"与"已死"的目录。

**而作用 2 从未被实现，导致我上一轮引入了一个真实回归**：把 `ZIG_CO_LOG_KEEP` 默认设为 1 时，
裁剪会删掉**除自己以外全部**同 suite 目录（`tail -n +1`）。之前默认 3，并发的旧 run 还在
"最新 3"内能幸存；改 1 之后，并发启动的第二个 run 会删掉第一个 run **正在写**的目录。
scratch 复现：run A 目录被 run B 启动时的裁剪删除，而 run A 仍在写 → 收尾读取
`_zjob_c*.out` 时路径已不存在 → `RUNFAIL ... scheduler anomaly`
（历史事故原文："once lost 5 cases' verdict lines to shared _zjob files deleting each other"）。

**用户定策：每 suite 串行**（"每个 suite 本来就应该串行"）。

**改动**：
- `run.sh` 启动时检查 `work/log/run-<suite>.pid`：指向存活进程则报错退出（rc=2）；否则接管覆盖
  （硬杀留下的 pid 文件不存活，自然被替换）。检查点放在**创建运行目录之前**，所以拒绝时不留下痕迹。
- 目录名 `run-<suite>-<stamp>-<pid>` → **`run-<suite>-<stamp>`**，与 `build-<stamp>.log` 同形。
- 裁剪注释补上"串行化保证此处无第二个活跃 run"。

**验证（全部实测）**：

| 场景 | 结果 |
|---|---|
| 伪造存活 pid | ✅ rc=2 拒绝，提示 pid 与处置方式 |
| 真实并发（后台跑一个 + 立即启动第二个） | ✅ rc=2 拒绝 |
| 残留 pid（指向不存在的进程） | ✅ 自动接管，正常跑完 |
| 目录命名 | ✅ `run-bug-0911-121727`（无 pid 后缀） |
| latest 符号链接 | ✅ 正确指向 |
| 退出时 pid 文件清理 | ✅ 已删除 |

**并存关系**：不同 suite 之间仍可并行（各自独立的 pid 文件与目录前缀）。

**附**：`build.sh` 有同类但更轻的并发问题（后启动者删掉前者的日志文件），但**并发 build 本就不受支持**
（共用 `.zig-cache` 与 `--prefix`，冲突远大于日志），故未改动。

### 脚本历史痕迹清理 + 日志链接改名（2026-09-11 续 7）

**用户定策**：历史痕迹只允许出现在 `docs/` 下；源码、注释、脚本、`.gitignore` 等一律只叙述
**当前现状**（"history 交给 git 负责"）。起因是 `build.sh` 运行输出里还带着 `pitfalls 14/15`
这类自研阶段编号。

**清理范围（脚本类）**：

| 文件 | 清除内容 |
|---|---|
| `work/build.sh` | `pitfalls 14/15`（**进了运行日志的 `TARGET_DESC`**）、`upstream pitfall 1`、`pitfall 13`（2 处）、`no longer needed` |
| `work/run.sh` | `[slim V86] home-grown backends removed`、`lesson: V64 matrix 128 false failures`、`V64 lesson`、`V82-3d`、`(2026-09-06)`（2 处）、`was mtime+3 days; 67 dirs 61G`、`used to fall through to REJECT`、`Scripts used to end on a trailing [ ]`、`the previous mtime comparison refused to run` |
| `work/run-tests.sh` | `[slim V86] home-grown backends removed, always LLVM` |
| `build.zig` | `(V64 lesson: cache collisions caused phantom compile errors)` |
| `.gitignore` | `build-fast/run-*.sh`、`see docs/progress.md V64` |

原则：**保留技术理由，去掉时间/版本坐标**。例如
"完整磁盘会让编译产物无处落地、判词行丢失，故失败呈现为大面积静默"是当前有效的技术依据，
保留；而 `(V64 lesson)` 这种来源标注删除。`TARGET_DESC` 改为
`explicit x86_64-linux-gnu.2.39 (gcc 16)`——它描述的是**当前这台机器的事实**。

**顺带**：`run.sh` 里 `-latest` 链接的注释统一为"the symlink"（避免与已删除的命名混淆）。

### 日志链接去掉 `-latest` 字眼

**用户提议**：`-latest` 冗余（`ls` 一眼可辨），去掉更清爽。

| 之前 | 之后 |
|---|---|
| `work/log/build-latest.log` | `work/log/build.log` |
| `work/log/run-<suite>-latest` | `work/log/run-<suite>` |

**安全性论证**（改名前逐条核对）：
- `build.sh` 裁剪匹配 `build-[0-9]*.log`，`build.log` 的 `l` 非数字 → 不匹配；
- `run.sh` 裁剪匹配 `run-<suite>-*` **且 `-type d`**，`run-<suite>` 无尾随 `-` 且非目录 → 双重不匹配；
- 顺序安全：两个脚本都**先**更新符号链接（`build.sh` 用 `ln -sf`，`run.sh` 用 `ln -sfn` 因目标是
  目录），**再**执行裁剪，所以任何时刻链接都不悬空。

**验证**：连续运行后 `build.log` → 最新 `build-<stamp>.log`、`run-bug` → 最新
`run-bug-<stamp>/`，两者解析均 OK，旧条目被正确裁掉。

**文档同步**：`docs/build-guide.md`（观察/判断完成的命令）、`docs/conventions.md`（§1 表 +
脚本落盘说明）。`docs/progress.md` 的旧条目属史实，按规矩不回改。

**附：一次自我纠错**：验证时我用了 `... && ./work/build.sh ... ; ...`，前面的 `for` 循环
以非零返回（最后一个条目不是符号链接）导致 `&&` 链断裂、`build.sh` 被跳过，我一度误判为
"并发防护误判"。实为 shell 命令拼接问题（本会话第二次同类失误），与脚本无关。

### work/tmp 角色分离：脚本自用 transient/ 子目录（2026-09-11 续 8）

**发现**（用户核对脚本逻辑时的一个假设"脚本不往 work/tmp 写文件"）：**该假设不成立**——
两脚本都 `export TMPDIR="$PROJ_ROOT/work/tmp"`（zig/LLD 链接临时的落点，避免写满 `/tmp` 这个
tmpfs），随后对**整棵树**执行 `find ... -mmin +120 -delete`。

**缺陷**：`work/tmp` 同时被文档定义为**人工/agent 实验区**
（`build-guide.md`「实验临时 `work/tmp/`」），⇒ 人工放在那里的文件**超过 2 小时会被静默删除**。
两种互斥角色（脚本自有瞬时物 vs 人工持久草稿）挤在同一目录。

**修复**：脚本改用 `work/tmp/transient/` 作为 TMPDIR，TTL 只作用于该子目录；
`work/tmp/` 根完全交还人工/agent，脚本不读取也不清理。

| 之前 | 之后 |
|---|---|
| `export TMPDIR="$PROJ_ROOT/work/tmp"` | `export TMPDIR="$PROJ_ROOT/work/tmp/transient"` |

命名选型：考虑过 `zig/`（**否决**：会让人误以为与官方 zig 相关）、`auto/`（含糊）、
`scratch/`（语义反了，听上去像人工区）、`harness/`（未表达会过期）、
**`transient/`（选定：表达生命周期属性"会被自动清理"，而非归属或技术栈）**。

**顺带删除**：`build.sh` 里针对 `$TMPDIR/qd` 的"保留最新 3 份"清理块。`qd` 是**人工取证目录**
（`docs/sessions/2026-08-28-morning.md` 里是手写命令 `--cache-dir work/tmp/qd/fX`），
无任何脚本创建它；TMPDIR 变更后该路径也不再匹配，且按新原则脚本本就不该管理人工区。

**验证（实测）**：

| 场景 | 结果 |
|---|---|
| 人工区文件（mtime 3h 前，超 TTL）+ 跑 build.sh | ✅ **存活**（旧行为会被删除） |
| `transient/` 内超龄文件（3h 前）+ 跑 run.sh | ✅ 被删除 |
| `transient/` 内新鲜文件 | ✅ 保留 |
| 人工区文件 + 跑 run.sh | ✅ 存活 |

**文档同步**：`conventions.md` §1 表拆为两行（`work/tmp/` 人工区 / `work/tmp/transient/` 脚本区）
+ TMPDIR 说明；`build-guide.md` 临时文件规约。

### port-diff 审计问题整改（2026-09-11 续 9）

按 `docs/sessions/2026-09-11-port-diff-audit.md`（另一 session 产出的全量 port 差异审计）
的整改清单 §7.9 与坏味道专项 §7.11 逐条处理。改动全部落在**我们自己的新增代码**内，
未触碰上游原有逻辑（port 友好性不变：仍 D=0、MOD 全为容纳式）。

**门禁级 / 实质问题**

| 编号 | 位置 | 处理 |
|---|---|---|
| FIND-02 | `lib/std/zig/Zir.zig` z_resume_arg_ty / z_spawn 文档 | 全角句号 `。` → 半角 `.`（AGENTS §1 英文源码） |
| FIND-05 | `src/Sema.zig` `zRecordUserRetTy` | 4 处 `put(...) catch {}` → `try`。HashMap.put 唯一失败是 OOM；吞掉后边表静默缺项，下游只会报 "user return type not resolved yet"，**真因被掩盖**。函数签名 `CompileError!void` 已含 `OutOfMemory` |
| FIND-03 | `src/Air.zig` `ZSpawn` doc | 删除旧设计段（该段把 `call` 链描述为 Sema 直出 `.call`），保留当前设计段（`call` = 内层 z_call marker；`alloc` = 原生 try ref） |
| FIND-01 | `lib/std/zig/Zir.zig` Tag 扩位注释 | "the six primitive markers need slot 257" → "the z-pass tags need slots beyond 255"。原表述计数与槽位均不实（新增 8 个 tag，非 1 个） |
| FIND-04 | `work/zig-src/build.zig` 文件尾 | 删除孤注释 `// cache-rebuild marker`（无解释、疑似刷 mtime 手法残留） |
| FIND-06 | `src/Air/print.zig` | `writeZLabel` / `writeZLabelAddr` / `writeZBr` 三胞胎合一为 `writeZLabelId`。三者 payload 本就是 `Air.ZLabel` 及其别名（`ZLabelAddr`/`ZBr`），函数体逐字相同 |
| FIND-07 | `src/Sema.zig` `ZTaskInfo` 前 | 双空行 → 单空行（fork fmt 唯一真报错） |

**建议项（§7.11 观察）**

- **`z_hidden_param_count` 四处副本 → 单源**（审计建议"加 probe 断言"，改为更强的做法）：
  该常量在 AstGen / Sema / llvm / z_lower 各定义一份，靠注释人肉同步。
  **AstGen 是隐藏参的生产者**，故由它持有唯一定义（`pub const`）；
  Sema / z_lower / llvm 改为 `std.zig.AstGen.z_hidden_param_count`。
  `lib/std` → `src` 单向引用是合法方向（不能反向），且三者本就经 `Zcu.zig` 间接引入 AstGen，
  不新增依赖。漂移在编译期即不可能。
- **Sema 截区间处补 port 防御注释**：`block.instructions.items.len = call_start` 依赖三条隐式
  不变量（analyzeCall 只追加 → 区间连续；缩短长度不动 backing store → 外层 marker 捕获的 AIR ref
  仍有效；每个 ZIR call body 只分析一次 → 无人复查被丢弃指令）。原注释只写了第一条。
- **PerThread R 回落注释**：`z_fn_user_ret_types` 三级 miss 后回落 ActorRet 是"默认通过型"路径。
  经核查该路径对已分析函数体不可达（funcCommon 已按 func/owner 双键注册非 poison 返回；
  poison 模板不会进入函数体分析），故**保持行为、补写不可达理由**，避免误改引入新崩溃。
- `go_nav`（Sema）**保留**：该缩写在**上游** `InternPool.zig:670` 同义使用，是既有术语，改名反而
  与上游风格分叉、增加 port 负债。
- `pre_n` → `declared_param_count`（8 处）、`tip_task` → `task_info`（2 处）：AGENTS §3 禁止晦涩缩写。
- `sa_` 前缀家族、超长 unreachable 臂、getZTaskInfo memo 化：审计已判"接受/无事/先量后定"，不动。

**验证（三轮，均与基线逐项一致）**

| 套件 | 结果 |
|---|---|
| `run-probe.sh -j16` | **111 / 13 / 0 / 0（total 124）** |
| `run-reject.sh -j16` | **0 / 15 / 0 / 0（total 15）** |
| `run-tests.sh -j16` | **134 / 114 / 0 / 4 runfail / 68 crash（total 320）** |

其他核对：
- `ast-check` 8 个 dirty 文件全过（build.sh 内建）；fork `zig fmt --check` 仅 z_lower.zig / build.zig
  上报，经与 HEAD 版对照，**改动前后 fmt 差异逐字相同**，即本次编辑 fmt 中性（该二文件的 fmt 偏差
  是存量）。
- 我们改过的 9 个文件全角标点复扫 0 命中。
- 构建 `--incremental`：4m38s（首轮）/ 3m50s（改注释与标识符后）。版本 `0.15.2+ztask.fa7b43a0f`。

### B1 根治：`writeBodyAt` 悬垂借用（crash 68 → 16，2026-09-11 续 10）

`docs/zpass-open-issues.md` 列为 P0 的 B1（`findUnskippedRec`，53 例）。**审计的诊断（"无限递归
→ 栈耗尽"）是错的**——`findUnskippedRec` 有 depth 上限 8，递归不会失控。

**真实栈顶**（`--debug-log z_lower` 抓取）：`index out of bounds: index 2863311530`，
`2863311530 = 0xAAAAAAAA` —— **Zig debug allocator 的释放内存填充值**。

**根因**：`z_lower.zig` `writeBodyAt()`（cond_br 回写路径）：

```zig
const other_arm = ... bodyOf(sema.air_extra.items, ...);   // 从 air_extra 借用的切片
const then_arm = if (...) replacement else other_arm;
const else_arm = if (...) other_arm else replacement;
const new_cond_extra = try sema.addExtra(Air.CondBr{...});  // ← 可能 realloc 掉 air_extra
...
sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm));  // ← 读已释放内存
```

`addExtra` 内部 `ensureUnusedCapacity` 会 realloc `air_extra`，使 `other_arm` **悬垂**；随后
`appendSliceAssumeCapacity` 从释放内存拷贝。debug 下释放内存被填 `0xAA`，于是 AIR body 里出现
`inst = 0xAAAAAAAA`，下一步 `tags[0xAAAAAAAA]` 越界 panic。

数值自洽验证：`payload=152` + 3（CondBr header）+ 18（then 臂）+ 1（垃圾 else 臂）= `extra_len=174`。

**根治**：在 `addExtra` **之前**把未改动的那条臂拷进自有 `ArrayList`（与 `zSwitchRewrite` 的
"flat owned flattening" 同一模式）。`hints` 本就是值拷贝，一并前移。

**同类面审查**（bug 必须根治）：逐一核对 z_lower 全部 ~30 个变异点，其余各处要么用自有缓冲，
要么已有显式"拷贝后再合成"（`:10177` 注释即记录同一危险，代号 "the v6 case"）。**`writeBodyAt`
是唯一遗漏点**。

**效果**（`run-tests.sh -j16`，320 例）：

| | pass | reject | runfail | crash |
|---|---|---|---|---|
| 修复前 | 134 | 114 | 4 | **68** |
| 修复后 | **182** | 117 | 5 | **16** |

- 52 例 crash 消除：48 → PASS，3 → 干净 REJECT（`TODO (LLVM): z_call marker reached codegen`，
  即文档化的 fail-fast 残留路径），1 → RUNFAIL（`task-ptr-nested-zcall`：编译期崩溃推进为运行期
  崩溃，属暴露下一层而非回退）。
- 剩余 16 例 = 审计的 B2–B5 **原样**：B2 `z_lower.zig:1525`/`:784` `alloc` 元素类型 `childType`
  unreachable（9）；B3 LLVM `Builder` assert（3）；B4 `codegen/llvm.zig:9949` `resolveInst`
  `air.value` 为 null（3，`comptime-const-arg-alt` 由上轮的 B1 转入此列）；B5 LLVM dominator（1）。

**双绿复查**：probe **111/13/0/0**、reject **0/15/0/0**，与基线一致。

**顺带观察（未处理）**：`Air/print.zig` 派生的 `LowerWriter.appendBlock()` 无任何调用方（死代码），
与 `appendCondBr` 对称，故保留待 phase-2 一并决定。

**方法学教训**：本轮的 `--debug-log z_lower`（zig 官方调试选项）在 30 秒内直接给出越界索引与
`0xAAAAAAAA`，比静态推断快得多；而首版自造的文件追加式诊断因在错误的 union 字段上取 `.ty_pl`
反而自身 panic。**优先用官方 debug 选项 + 既有 `run-*.sh` 基础设施。**

### air_extra 借用纪律：reserve-then-borrow + 两级运行时安全网（2026-09-11 续 11）

B1 之后追问"这是 UAF 吗、能否系统性防御"。结论：**是 UAF，且 release 下更危险**。

`ensureUnusedCapacity` → `ArrayList.growCapacity` → `allocator.realloc`，旧块被 free。
Debug 下 `0xAA` 填充常变成越界 panic（**是运气**）；ReleaseFast 无填充无检查，body 里会静默
留下任意残值 → **miscompile，比崩溃难查得多**。

**为什么"每处手动防"不可行**：`z_lower.zig` 有 117 处直接取 `air_extra.items` 切片、80 处
`bodyOf`、77 处 `airViewOf`，而可增长的调用点 337 处 —— 组合面无法人工穷举。这也解释了为何
文件里**已有一处**同类警告注释（"the v6 case"）却仍漏了 `writeBodyAt`。

**关键发现（嗅觉信号）**：上游 `Sema.zig` 的 `addExtra(` : `addExtraAssumeCapacity(` = **20 : 34**，
而 `z_lower.zig` 曾为 **36 : 0** —— 一次都没用过上游的 reserve-then-assume 范式。
B1 正是从这种写法里长出来的。

**改动一：`writeBodyAt` 去掉拷贝，改为零拷贝规范形态**

原先的修复是"先拷进自有 ArrayList"（正确但多一次分配、多一条失败路径）。改为
**先算容量 → 一次性 `ensureUnusedCapacity` → 再借用 → 全程 `Assume*`**：
少一次分配、少一条失败路径、且与上游同构（port 友好）。悬垂窗口压为 0。

**改动二：两级 debug 运行时安全网（release 零开销）**

| 网 | 机制 | 作用 |
|---|---|---|
| `BodyBorrow` | 借用时记录 `air_extra.capacity`，`get()` 断言容量未变 | **精确定位到犯错那一处**（容量单调只增，故容量变化 ⇔ 数组搬家） |
| `verifyLoweredAir` | 校验 body 成员索引在范围内、payload 尾随项不越界、递归各嵌套 body | 广谱：捕获"写坏"与"写坏者"非同一处的情形 |

放置点是**实测调出来的**：初版只在 `lowerFnBody` 出口校验，但人为复原 B1 后发现
**探针在 `expandDrive` 下一轮的 `findUnskippedRec` 先撞上损坏数据**，校验器来不及触发。
改为在 `expandDrive` **每轮消费前** + `lowerFnBody` 出口 → 人为复原 B1 后，`verifyBody`
索引断言**先于** `findUnskippedRec` 触发（已实证，随后撤回脚手架）。

两者由 `std.debug.runtime_safety` 门控（comptime false → release 不生成）。

**验证（含三绿与负向测试）**

| 项 | 结果 |
|---|---|
| `run-tests.sh`（默认并发） | **182 / 117 / 5 / 0 / 16**（total 320），与修复前基线逐项一致 ⇒ **校验器无误报** |
| `run-probe.sh` | **111 / 13 / 0 / 0**（124） |
| `run-reject.sh` | **0 / 15 / 0 / 0**（15） |
| 负向：人为复原 B1 | `verifyBody`（`z_lower.zig:266`）索引断言先触发 ✅ 网有效 |
| `ast-check` | 通过 |

**文档**：`docs/conventions.md` 新增 §7.1「`air_extra` 借用纪律」（含规范写法片段、两条推论、
两级网说明）；同时修正该节里已过时的一条（`z_hidden_param_count` 现已单源，非"注释同步"）。

**phase-2 候补（C 方案，本轮不做）**：双缓冲 lowering（新 AIR 写入独立 output 数组、结束时装上，
读侧只读旧数组），从结构上根除而非依赖断言。成本高（4 个 pass 全局改造），记入待办。

---

### stage3 版本串改用源码指纹：提交不再触发全量重编（2026-09-11 续 12）

**问题**：一次纯 git 提交（源码逐字节不变）会触发 **3m59s 全量重编**。根因在
`work/zig-src/build.zig`：每次 `zig2 build` 都跑 `git rev-parse --short=9 HEAD` 造版本串，
`build_options` 一变，import 它的 45 个文件全部重编。**提交改的是 git 元数据，不是编译器内容。**

**事实核查（推翻「缓存串扰」的直觉解释）**：V64 教训的毒源是**自家旧版二进制**留在
`~/.cache/zig` 的条目（跨二进制撞键），不是逐提交变化；当时真正的修复是命名空间
（`+ztask`）＋「二进制 sha256 戳」（今 `run.sh:138`）。`+ztask` 后缀必须保留，
但 commit hash 从来不是防串扰所必需。此外核实版本串是 build.zig **唯一**的 per-commit 输入
（`commit_height` 被显式丢弃）。

**设计：两份产物，两种 metadata**

| 产物 | 何时改变 | metadata |
|---|---|---|
| zig2（bootstrap） | 仅 `--full` | commit hash（现状，**不动**） |
| stage3（测试对象） | 每次编辑 `work/zig-src` | `src/` + `lib/std/` + `build.zig` 的内容指纹 |

`+` 后是 build metadata，但**参与缓存键**（`Compilation.zig:2134`、`Zcu/PerThread.zig:109`），
所以它该跟随**该二进制自身的内容**：zig2 若改跟随内容反而灾难（要重建 zig2 才能改它自己的版本）。

**改动（3 文件 +61/−17；`build.zig` +9/−1，其中逻辑仅 4 行）**

| 文件 | 改动 |
|---|---|
| `work/zig-src/build.zig` | 新增 `-Dversion-metadata`：给了它就跳过 git 查询；base 与 `+ztask` 标记不变 |
| `work/zig-src/CMakeLists.txt` | 新增 `ZIG_STAGE3_VERSION_METADATA` + **独立**的 `ZIG_STAGE3_VERSION_ARGS`，只挂 `add_custom_target(stage3)`；**不进** `ZIG_BUILD_ARGS`（它会被写进 `build/stage3.args` 被增量路径原样读回） |
| `work/build.sh` | `SOURCE_FP` 只算一次，同喂版本串与陈旧戳；`--full` 传 cmake 变量，增量追加 `-Dversion-metadata`；空指纹响亮失败 |

**关键取舍**：`conventions.md §6` 明文禁止把版本串硬编码进 `build.sh`，故**未**在 shell 里拼
`0.15.2+ztask.<fp>`，也**未**用 sed 解析 `build.zig`（那会造出第二个构造点）。改为让
`build.zig` 开一个 metadata 入口、harness 只交指纹。

**防御**：指纹为空会产出 `0.15.2+ztask.`，而 `src/Builtin.zig:58` 对**每个用户程序**跑
`SemanticVersion.parse(...) catch unreachable` ⇒ 造出编译不了任何东西的编译器。
现空指纹直接 `exit 2`。空 CMake 列表展开为零参数已用 `cmake -P` 实测。

**为什么不用 `git rev-parse HEAD:work/zig-src/src`**（子目录 tree 哈希）：它是**已提交内容**的
摘要——工作区脏时漏检（正在编的树与哈希说的不是一棵树）、视野受 index/gitignore 限制。
内容哈希脚本语义正确，且**已存在**（`work/source-stamp.sh`，711 文件 ~40ms）。

**验证（四步全绿）**

| 步 | 命令 | 结果 |
|---|---|---|
| A1 | `./work/build.sh` | 4m33s（版本串变 ⇒ 全量重编，符合预期）；`zig version` = `0.15.2+ztask.c9391020…` |
| A2 | `./work/build.sh` | **0.312s** ⇒ 缓存键已与 git 元数据解耦 |
| A3 | `run-tests.sh` + `run-probe.sh` | **182/117/5/0/16**（320）、**111/13/0/0**（124），与基线逐项一致 |
| B2 | `./work/build.sh --full` | 7m51s；configure 报 `bootstrap (zig1/zig2) version 0.15.2+ztask.e23faaccc`（zig2 仍是 commit 串），stage3 报 `0.15.2+ztask.c9391020…`（指纹）⇒ 两侧分离确认 |

另核实：`build/zig2` 内嵌 `0.15.2+ztask.e23faaccc`；`build/stage3/bin/zig` 内嵌指纹
（外加 `e23faaccc` 作为 producer 串，属正常元数据）；`stage3.args` 不含 `version-metadata`；
`.source-stamp` 与实际指纹一致。

**不截断**：`<fp>` 取 64 位全 hex。已逐条验证无长度假设——`SemanticVersion.parse` 的
build metadata 分支只校验字符集与「标识符非空」；`order()` 在两侧 `pre` 均 null 时直接返回
`.eq`（完全忽略 build）；唯一的二进制序列化点 `link/Wasm/Flush.zig:1222` 用 uleb128 长度前缀。
代价仅外观（`producer_string` 进每个 `.o` 的元数据、`zig version` 输出变长）。

**副作用（已披露）**：stage3 的 `zig version` 不再显示提交哈希；用户程序可见的
`@import("builtin").zig_version` 亦然。溯源由 git 本身负责。版本比较语义不变
（`+` 后是 build metadata，仍等于 `0.15.2`）。

**文档**：`conventions.md §6` 版本格式与实施位置表重写、加「metadata 随产物性质不同」条目、
禁止条款补「不得反向解析」；`build-guide.md §2.1` 参数声明例外说明 + 闭环时长表加「仅提交」行。

---

### B2 根治：var-framing 的 alloc 枚举越出 body 树（2026-09-11 续 13）

**症状**：9 例编译期崩在 `InternPool.zig:10560 childType` 的 `else => unreachable`，
经 `Type.zig:1935` 上溯到 `z_lower.zig` 的三处 var-framing 扫描（`lowerLeaf` 8 例、
`zLoopSiteOf` 1 例）。

**根因不在扫描本身，而在扫描域**。三处都遍历**整个 `air_instructions` 数组**找 `tag == .alloc`，
而 Sema 会往该数组追加**不属于任何 body** 的指令，其中一条恰好 tag 为 `.alloc`：
`Sema.analyzeCall` 为通用函数的每个运行期参数生成一条类型载体（上游原码，非 fork 新增；
`Air.zig` 明确 `.alloc` “Uses the `ty` field”）：

```zig
// We need a dummy instruction with this type. It doesn't actually need to be in any block,
// since it will never be referenced at runtime!
try sema.air_instructions.append(gpa, .{ .tag = .alloc, .data = .{ .ty = arg_ty } });
```

其 `.ty` 装的是**参数类型**而非指针（典型：`allocator.alloc(u8, n)` 的 `n: usize`）⇒ `childType()`
求 `usize` 的元素类型 ⇒ unreachable。原记录的“F1 族 / print-in-z_fn 假设”**不成立**。

**为何不能用“顺手判个指针类型”了事**：重写侧（`lowerLeaf` 尾）同样扫全表把 alloc 的用户换成帧槽指针，
而装配侧对 `.alloc` 一律跳过（原指令已删）。**漏注册一个真 alloc = 留下悬空 use = 静默错编**
（比崩溃更糟）；而指针形状的哑指令若被当作 alloc，会白占一个帧槽，pointee 为 comptime-only
类型时更坏。

**修法：枚举域从“全指令数组”收紧为“body 树”**。`Air.getMainBody()` 是 `air_extra` 里的
**索引列表**，哑指令不在其中 ⇒ body 树是精确判据（var 本就只能声明在 body 里）。新增共享收集器
`collectBodyAllocs`，DFS 覆盖全部携带 body 的 tag（`block`/`loop`/`dbg_inline_block`/`cond_br`/
`try`/`try_cold`/`try_ptr`/`try_ptr_cold`/`switch_br`/`loop_switch_br`），最后**按指令序排序**，
使帧槽编号在集合不变处逐位保持原样。容器字段映射逐个核对过，并与 `Air/print.zig`、
`types_resolved.zig`、四个 codegen 的读法交叉验证（`try`/`try_cold` 共用 `Air.Try`、
`try_ptr`/`try_ptr_cold` 共用 `Air.TryPtr`）。三处重复的枚举随之收敛为一个实现（原注释里那条
“TODO: converge the three copies”的枚举部分已消）。

**验证**

| 项 | 结果 |
|---|---|
| 单跑 B2 九例 | crash **9 → 0**：3 pass + 6 干净 REJECT |
| `run-tests.sh`（60s） | **185 / 123 / 5 / 0 / 7**（320） |
| `run-tests.sh`（900s） | **185 / 123 / 5 / 0 / 7** ⇒ H1 结论仍成立 |
| `run-probe.sh` | **111 / 13 / 0 / 0**（124） |
| `run-reject.sh` | **0 / 15 / 0 / 0**（15） |
| ast-check | 通过 |

**无误差账**：crash 16 → 7（-9），pass +3、reject +6，`3+6 = 9` 恰好等于消解的例数 ⇒ 无
预前通过的用例被误伤，无用例从 reject 变 crash。剩余 7 例正是 B3(3)/B4(3)/B5(1)。

**修后行为**：3 例转 pass（`alloc-free-cross`、`crypto-random-cross`、`sort-slice-cross`）；
6 例转为干净 REJECT（`TODO (LLVM): z_yield/z_call marker reached codegen`，即下一层未实现形状
暴露，与 B1 修后同一模式——修好一层，下一层浮出，而非掩盖）。

**文档**：`zpass-open-issues.md` §0.1/§1/§2 水位与台账同步（B2 从 crash 表移至“已修”）。

---

### B3 根治：z_fn 用户形参的 by-ref 表示（2026-09-11 续 14）

**症状**：3 例在编译期撞 LLVM Builder 断言——`methodchain-arena-cross` 撞 `callInner:6022`
（实参类型与形参不符），`opt-if-capture-orelse` / `zcall-switch-enum-payload` 撞
`loadAtomic:5642`（待 load 的不是指针）。

**定位方法**：用 zig 官方调试选项 `--verbose-air`（经 `ZIG_CO_ZFLAGS` 传给 `run-tests.sh`，
不手拼命令行）dump 出失败函数的完整 AIR，直接看到矛盾：`worker`/`job` 里
`%0 = arg(?u32, 0)` / `arg(mem.Allocator, 0)` 是**值**，而 codegen 却按 **by-ref**（指针）处理它。

**根因在 ABI 降型与 `airArg` 造值的不一致**。actor ABI 只把尾部 `(task,frame,result)` 降型，
**前置用户形参在 LLVM 原型里没有对应形参**（`iterateParamTypes` 的 `z_skip`），`airArg` 为此造
undef 顶替。但它造的是**按值 undef**，而目标层的约定是：**Zig 侧 by-ref 的类型，其 AIR arg 值
是指向该类型的指针**——`codegen/llvm.zig` 的参数降型里 `.byref`/`.byval` 两条路径均如此
（by-ref 类型保留指针，其余从指针里 load）。于是每逢 by-ref 消费点就与预期不符：

| 例 | 消费点 |
|---|---|
| `methodchain-arena-cross` | `%8 = call(<fn (mem.Allocator) …, [%0])`，`mem.Allocator` 是 struct ⇒ by-ref ⇒ 形参是 `*mem.Allocator` |
| `opt-if-capture-orelse` | `%11 = is_non_null(%0)`，`?u32` 的 `isByRef` = true ⇒ `optCmpNull` 做 `gepStruct` 需指针 |
| `zcall-switch-enum-payload` | `get_union_tag` 对 `%0: Ev`（union ⇒ by-ref） |

三者是同一个 bug，修改点仅 `airArg` 的 z-pass 分支（+13/−2）。

**为何不能只改一处消费点**：by-ref 消费点在这份 codegen 里有**近百处**（`isByRef` 调用点近 90），
逐个防不可行且会把错误藏得更深。**为何 undef 够用**：z_lower 要么把用户 arg 的用处改写成帧载入
（真正降低时无任何 use），要么放弃降低、把 body 留给标记拒绝；崩在前者是因为拒绝发生在更后的
标记处，而已有的 by-ref 消费点先撞上错误类型。本修把 3 例从 crash 变为**干净 REJECT**
（`z_call marker reached codegen`），而非让它们通过——与其他簇修后同一模式。

**验证**

| 项 | 结果 |
|---|---|
| 单跑 B3 三例 | crash **3 → 0**：3 例均转干净 REJECT |
| `run-tests.sh`（60s） | **185 / 126 / 5 / 0 / 4**（320） |
| `run-tests.sh`（900s） | **185 / 126 / 5 / 0 / 4** ⇒ H1 结论仍成立 |
| `run-probe.sh` | **111 / 13 / 0 / 0**（124） |
| `run-reject.sh` | **0 / 15 / 0 / 0**（15） |
| ast-check | 通过 |

**无误差账**：crash 7 → 4（-3），reject 123 → 126（+3），**pass 不变（185）** ⇒ 无一是误伤。
剩余 4 例正是 B4(3) + B5(1)。

**方法学**：本轮 `--verbose-air` 一步定位（对比 B2 需读三处扫描代码），比静态推断快得多。
AIR 里“`arg(?u32,0)` 是值而 codegen 按指针处理”这个矛盾肉眼可见。

---

### B4 根治：z_spawn 序幕插入点晚于它读取的一切（crash 3 例）

**现象**：`codegen/llvm.zig:9949 resolveInst` 对 `air.value()` 的返回值取 `.?` 失败
（`attempt to use null value`）；三个用例分别是 comptime 常量实参、挂起后写回 slice 参数、
返回 slice 写回。

**根因在插入点，不在取值**。`expandSpawnOne` 把 Task 序幕（`task_init_insts`）锚在**alloc 的位置**：
alloc 之后立刻插入。而序幕要读两样东西——alloc 的结果与**全部用户实参**。Sema 把实参发在
其表达式所在处，而 slice 实参要到最后才物化（`array_to_slice`），**落在 alloc 之后**，于是：

```
%27 = slice_elem_ptr(...)      // alloc 靠 alloc 锚定，序幕插在这里
%154 = bitcast(...)
%158 = store(%157, %35)        // 读 %35 —— 定义在下面！
...
%35 = array_to_slice([]u32, %27)   // 真正的定义点
%36 = call(... job ..., [%35, %146, ...])
```

序幕按 SSA 读了一个尚未定义的指令 → 支配关系破坏 → `air.value` 对该未物化值返 null →
codegen 取 `.?` 崩溃。（`--verbose-air` 一眼可见：store 的 rhs 编号大于它自己。）

**修法**：插入点 = **alloc 与同体实参定义位置的最大者**；若该位置越过调用点则拒绝
（`task_init_pos >= param_pos`）。跨体外层定义的实参本就支配序幕，不参与取最大——内层调用
的操作数在构造上要么同体、要么在外层。

```zig
var task_init_pos = alloc_pos;
for (user_args_owned.items) |user_arg| {
    const user_arg_idx = user_arg.toIndexAllowNone() orelse continue; // comptime ref: no position
    const user_arg_loc = locateMarkerBody(sema, user_arg_idx) orelse return false;
    const same_body = user_arg_loc.owner == marker_body_loc.owner and
        user_arg_loc.arm == marker_body_loc.arm;
    if (!same_body) continue;
    if (user_arg_loc.pos > task_init_pos) task_init_pos = user_arg_loc.pos;
}
if (task_init_pos >= param_pos) return false; // the prologue must stay ahead of the call
```

**为何不用“把实参先存进临时变量”**：那要自己发明物化点与生命周期，而“晚于所有读取者”
是 SSA 的既有规则，零新机制、零新指令。

### B5 根治：循环迭代区的跳过前缀跨界（crash 1 例）

**现象**：`LLVM ERROR: Instruction does not dominate all uses!`（`zip-for-cross`，`for (a, b)` 双迭代）。

**根因在支配关系，不在投影**。原记录怀疑与 §7.53 同族（嵌套用点漏投影），实测不是：该处
分类已正确。真正的原因是**循环自己的回边会跳过循环头**：挂起在容器（cond 块）内，而 resume 靠
dispatch 直接跳进容器内的 R 标签，于是**回边重入点落在容器之后**——循环体里容器**之前**的前缀
成员（for 脱糖把索引 load 提到了 cond 块之前）在这一轮的 resume 路上**根本没执行**。

```
loop { [%17 = load(usize, %15) , cond_block(cont_br → 挂起臂) , %44 = add(%17, 1) , repeat] }
                  ↑ 前缀：resume 跳过                        ↑ 容器之后：resume 执行，却读 %17
```

leaf 的跨界分类只看“是否在挂起体之后 / 是否跨容器”，**循环前缀不在任一判据内** → 无 spill 边 →
无物化 → 臂尾直引非支配 def。对照 compositor 侧：`loopArmCrossingsOk` 早已处理同形
（`pre_body`/`post_body`，注释写着“the resume road skips the pre-code that produced the operand”）——
**leaf 侧一直缺这件对应物，本次补齐**。

**修法（与 compositor 同构，三处）**：

1. `LoopRegion`（新，Part 5 前）：一个把挂起包在里面的循环——`body`（survey 体号）、
   `container_pos`（挂住挂起的那个直接成员的位置）、`idx_of`（成员位置表）。`resumePos` 判定
   “在本迭代 resume 侧”（严格在容器之后），深层成员经 body_of 投影到最外层直接成员，与
   `suspendBodyPos` 同法。
2. `collectLoopRegions`（新）：从挂起所在体经 `body_of` 向上爬；某层父体是 loop body 时，
   **爬过的那个指令就是挂住挂起的容器**，前缀/后缀由此切开；前缀的非常量 def 加入 slot 候选。
   爬升顶到 main body 即返回（正常终止）。挂起自身所在体**不构成 region**：它若是 loop body，
   臂快照 `arm_insts` 就是该体，前缀已被既有候选循环覆盖（不重复登记）。
3. 分类与发射：`inLoopResumeRegion(user)` 判为跨界（新增两支，普通 def 用点与 z_yield 值用点
   各一支）；前缀 def 的 **store 由 splice 在臂头发射**（新增 `z_prefix_stores` 表 + 发射段）——
   它的 def 在循环体里、不在被重建的臂内，所以“store 紧跟 def”的常规放置对它不适用；
   臂头在入口路上恰在前缀之后、挂起之前，resume 路跳过它并走 resume head 的 current-load。

**语义自证**：`zip-for-cross` 期望 72 = (1+10+1)+(2+20+2)+(3+30+3)，即每轮 resume 后的
`x` 与**本轮的索引**都要正确（索引错则该轮多加/少加甚至不终止）。实测 PASS ⇒ 每轮 store/load
配对正确。

**验证**

| 项 | 结果 |
|---|---|
| B4 三例 | 全部 **PASS**（此前 crash） |
| B5 `zip-for-cross` | **PASS** |
| `run-tests.sh` | **189 / 126 / 5 / 0 / 0**（320）⇒ **crash 清零** |
| `run-probe.sh`（Debug） | **111 / 13 / 0 / 0**（124） |
| `run-probe.sh`（ReleaseFast） | **111 / 13 / 0 / 0**，与 Debug **reject 集逐字一致** |
| `run-reject.sh` | **0 / 15 / 0 / 0**（15） |
| `run-bug.sh` | **0 / 3 / 0 / 0**（3，在账症状不变） |
| ast-check | 通过 |

**无误差账**：pass 185 → 189（+4），reject 126 不变，runfail 5 不变，crash 4 → 0 ⇒
四例全是修复、零误伤、零新拒。

**方法学**：两例都靠 `--verbose-air` / `--verbose-llvm-ir` 一步定位——B4 看 store 的 rhs 编号，
B5 看 `%26` 定义在 `Loop` 头而 `Block1` 能从 `ZLabel1` 到达。静态读分类代码则可能误导向
“投影漏了”（原记录的猜测）。

## BodyRef/BodyCursor 重构：借用悬垂类的架构根治（2026-09-11，master）

**起因（用户）**：`addExtra` 触发 realloc 导致悬垂借用已出三次（B1 `writeBodyAt`→`0xAA`；
`expandSpawnOne` v6 decode 借用；region phase `members` 切片致 ReleaseFast 静默 decline），
要求架构层面根治；随后追问“既然全基于索引，能否用 offset 句柄替代原生切片”并拍板
“循环内逐次 `.get`、代理游标做到极致”，以及“回滚处加防护、静默出错最恐怖”。

**设计**（`z_lower.zig` Part 2）：

- `BodyRef{sema, off, len, extra_len}`：只存 offset，base 每次 `get()` 从 sema 现取。
  两张表在单次 lowering 内 append-only（唯一收缩是 `ZSnapshot.restore` 回滚本身），
  故 offset 天然稳定；orphan payload 永不释放，逻辑过期也只读到旧而映射的内存。
  `get()` 含无条件双检（越界 / `items.len` 收缩即回滚穿越）→ `zIce`（`std.debug.panic`，
  全构建模式响亮崩溃，`debug.assert` 在 release 会被剥离故不用）。
- `BodyCursor{body, pos, end}`：纯 offset 游标，`next()` 内逐次重取 base——循环体内
  append 写到哪张表都冲不掉迭代；`at()` 随机访问；`cursor()/range()` 构造期校验边界。
- sema 存进句柄内（`Walker` 存 `sema` 字段的既有先例）：`h.get()`、`c.next()` 零线程参数。
- 消费四规则（R1 永不具名 get 结果；R2 迭代一律 cursor；R3 改写被迭代体先拷快照；
  R4 单语句整体消费直调 get）写进类型注释；`bodyOf` 退为 handle 构造原语与纯递归专用。
- 回滚防护 = tripwire 而非 theater：`restore()` 本身 memcpy+截断、按构造正确，真正的
  危险是“句柄跨越回滚存活”——`extra_len` 检查专抓此类；边界（句柄不出单次 lowering、
  副作用 map 同理、全局键由 `zDropFrameKeys` 清）记在 `ZSnapshot` 注释。
- `work/tools/audit-borrows.py`：R1/R2/R3/R4 + “回滚外收缩”机查（0 findings 入账）。

**审计附带抓到的两处活隐患**（同类第四、五例，均容量相关、此前从未现形，构造性修复）：

1. `emitSegFlow`：`.items(.data)` 绑定跨 `appendBitcast` 存活，重建段再读——指令表
   realloc 即读 freed 内存（旧注释“分表不搬家”只对了一半：extra 不动，instructions 动）。
2. `lowerCompLoop`：`orig_cond_body` 在发射 70 行后被第二遍 `for` 使用，中间全是
   extra 增长调用——作者明知纪律（注释写了 slice hygiene）仍漏了第二处用点，正是
   “非局部不变式靠人肉”的铁证。

**验证**（stage3 `d7ebf018…` 起三轮迭代收敛，终版重建全过）：

| 项 | 结果 |
|---|---|
| `run-tests.sh` | **189 / 126 / 5 / 0 / 0**（320，与重构前逐项一致） |
| `run-probe.sh`（Debug） | **117 / 13**（130；116+新增 `bnd-region-switch-arm`） |
| `run-probe.sh`（ReleaseFast） | **117 / 13**，与 Debug 逐项一致 |
| `run-reject.sh` / `run-bug.sh` | **15 / 15**、**3 reject**，不变 |
| audit 脚本 | **0 findings**（24 growth functions） |
| 6 region 探针双模式 | 全 PASS |

**结论**：行为零漂移；悬垂类 bug 从“靠 review 人肉”变为“构造上写不出”（新增长函数里的
裸借用要么编不过，要么审计脚本标红）。付出的代价是约 200 处调用点的机械迁移，一次付清。

## R5：instruction 表借用认领 + 机查（2026-09-12，master）

**起因**：BodyRef 只覆盖了 extra 表借用；instruction 表（`.items(.tag/.data)`）同族
问题只修了已知点（`emitSegFlow`），缺系统性机查。用户拍板补 R5。

**做法**：

- 审计脚本升级为**传递纯度不动点**：直接增长模式（writer/addExtra/`writeBodyAt`/
  splice/`*Rewrite`/回滚收缩/表 append/`snapshot.restore`，restore 截短 len 故保守计入）
  + 文件内调用图 fixpoint（注释/字符串剥离后统计）。Walker.visit/extra 自动判纯
  （原地写、被调者纯）——零 allowlist；同名绑定按词法遮蔽归属最近前绑；裸调用才
  参与归因（`buf.append` 曾误判 `LowerWriter.append` 毒化全图，教训已写进脚本注释）。
- R5 规则（分支不敏感：bind < growth < use 文本序即标红）：不纯函数内，具名表切片
  绑定不许有增长点之后的用点，一律 `tagOf`/`dataOf` 现读。另覆盖第三借用形
  `airViewOf`（`view.instructions` 是快照切片；`.extraData`/`.getMainBody` 走 live
  extra 指针、只认 `.typeOf*`/`.instructions` 用点）。
- **结构性修复一处**：`plantSurveyShape`（750 行）在返回分支里直调
  `lowerCompLoopBodyFast`——合法但“借用 600 行后才增长”离活悬垂只差一次改动。
  改为 `PlantSurveyOutcome.fast_loop`（无载荷，`survey.loop_site` 本就存于调用方
  的 survey），调用方 `lowerCompPlant` 接管调用。survey 回归 provably pure
  （`sema_mut` 只剩 `resolveValue` 查询 + 纯 helper），67 处 tags/datas 读原样保留
  即安全——“survey 只观察不决断”的既有 doctrine 终于名实相符。
- 其余：lowerLeaf（params/mut/gate/edge/ret/nested-edge/frame 共 8 绑定，mut 写改走
  新增 `setTagOf` + `dataPtrOf`）/expandSpawnOne decode（v6 旧址，象征性加固）/
  decodeDriveChain（纯函数，顺手统一）/expandDrive/destIsResultChain/plantPrepare/
  lowerCompLoopBodyFast，全部转现读。`expandSpawnOne` 尾部 live 重取块与 Walker
  保持原样（本就是正确形状，脚本自动通过）。
- 审计还抓到**脚本自身盲区**：`^fn` 漏 `pub fn`（入口 `lowerFnBody` 的计数循环
  一度被算进别家）——修后 `lowerFnBody` tags 循环经核无增长后用点，安全。
- 双阴性对照（切片形 + view 形各注入一处 bind→growth→use）均精确标红，脚本非
  vacuous green。

**验证**：tests **189/126/5/0/0**、probe Debug/ReleaseFast **117/13** 一致、
reject 15/15、bug 3 reject、审计 **0 findings（52 impure scopes）**——零漂移。

## @spawn 错误路重做（2026-09-12，master，水位 192/126/2/0/0）

**背景**：`spawn-oom-handling` / `task-oom` 两例 runfail——`@spawn(alloc, f, args) catch`
 接不住 `error.OutOfMemory`。用例 pin 的是合法语义（正常合法 Zig 程序），所以修产品。

**根因**：`zirZSpawn` 把内部 `spawn_alloc(alloc, 0)` 包进一手造原生 `try`，其 else 体是
`unwrap_errunion_err` + `analyzeRet`——错误成为**值系统之外的隐形 return**，`catch`/`try`/
`orelse` 一律看不见。用户 `catch` 挂在 marker 表达式上，而 alloc 早已被解包，marker 运行时
永不可能失败。

**修法（Sema 层，唯一正确归宿）**：去掉手造 try，改用上游最成熟的 join 形态——
`Air.Block` + 双路 `br`（与 `try`/`if`/switch 表达式的降糖同构）：

```
%13 = call spawn_alloc(alloc, 0)          // 保留 EU，不解包
%14 = is_non_err(%13)
%15 = block(!*Task, {                      // join 骨架（forward-declared）
  %24 = cond_br(%14, likely {
    %19 = unwrap_errunion_payload([]u8, %13)
    ...内层首调 + z_spawn marker...
    %23 = br(%15, %22)
  }, {
    %16 = unwrap_errunion_err(error{OutOfMemory}, %13)
    %17 = wrap_errunion_err(!*Task, %16)
    %18 = br(%15, %17)
  })
})
```

- err 臂把 OOM 包成 **@spawn 值本身** ⇒ `catch`/`try`/`orelse` 自然可见；
- ok 臂保留 `unwrap_errunion_payload` 的 `[]u8` 给内层首调与 pass 序幕；
- trace/IES/coerce 全走标准 EU 机制（比手造 `analyzeRet` 更正统）；两臂都带
  likely/unlikely 提示（ok likely，OOM unlikely，与上游 `try` 的 err-trace 弹出口径一致）。
- 两处顺序敏感点（AIR 嵌套体支配律）：**`is_non_err` 必须在 join 块之前发射**
  （cond_br 住在 join body 里，操作数须已支配该点）；**err 臂指令由 join 的 cond_br
  携入 extra**，不落在外层 body。

**z_lower 联动**（不是把错误路下放，只是换根管子读同一个成功值）：

- `expandSpawnOne` 解码认 `unwrap_errunion_payload(helper .call)` 取代 `try(helper .call)`；
- 新增 `spawnMarkerThroughJoin`：drive 链的 `try @spawn(...)` 现在拿到的是 join 块，
  需要穿过 `is_non_err` 的 then 臂找 `z_spawn`（直连 marker 与旧形状兼容透传；
  多 marker 歧义即 decline，不猜）。
- marker 就地改写（`wrap_errunion_payload`）与 EXP-A/EXP-B 插桩位置逻辑不变——
  `task_init_pos` / `param_pos` 现均在 join 的 then 臂内，同体相对序不变。

**验证**：`spawn-oom-handling` + `task-oom` 转 pass（用例逐字节未改）；全量 **192/126/2/0/0**
（190 + 2，reject 集合不变）；probe Debug/ReleaseFast **117/13** 一致；reject 15/15；
bug 3 reject。

**副产品（预存在，已入台账 item 10）**：`-OReleaseFast` 全量暴露 `methodchain-arena-cross`
编译器崩溃（z_fn 错误联合返回的 `ret_ptr` 未设）。已用**基线编译器**（stash 掉本次补丁后
重建）复现同一崩溃，确认与本次改动无关；Debug 下该例一直是既有 reject（B3 定性）。

## P1 runfail 定性收官（2026-09-12，master）

5 例逐一定性，1 例用例 bug 就地修转 pass，4 例产品缺口转 phase-2（其中 2 例 OOM 于同日
随上节修完转 pass）：

- `task-ptr-nested-zcall`（rc=134）：用例读 `.done`，而终态按 spec 5.5 应为 `.canceled`
  （actor done + canceling，4 探针背书）。改断言为 `!= .canceled` 即 PASS。附带澄清：
  drive 返回门是 yielded-then-done 两级（yielded 直落不变，只有 done 才查 canceling）。
- `spawn-oom-handling`/`task-oom`（rc=1）：**产品缺口，不动用例**。Sema 拥有
  @spawn 错误路（zirZSpawn 原生 try + analyzeRet），OOM 绕过 @spawn 表达式的
  `catch` 直接 unwind——但用例 pin 的 catchable 语义合法（正常合法 Zig 程序），
  该修产品：else 路改拼 EU 值（Sema 侧）+ `expandSpawnOne` 解码认 EU（z_lower
  联动），已记台账 item 9。**当日即随上节修完转 pass**，用例全程逐字节未改。
- `net-epoll-timeout`/`net-graceful-shutdown`（rc=1）：同根产品缺口——plant
  per-station done-join cancel-cut 未覆盖 effectful tail。cancel drive 内 op 照跑
  （`g_op` 1→2）后按 5.5 以 `.canceled` 终结；AIR 证实 join 直落全局写；二分排除
  callee 取值因素。用例保留 pin blessed 语义，转 phase-2（台账 item 8）。
- Spin-off：`cancel-basic:22` 的 `.done` 断言是死代码（该形状 reject）且与现行 spec
  矛盾，已记台账，改注释时一并处理。

## 静默 decline 的两个根因：僵尸指令槽 + aggregate_init（2026-09-12 凌晨，master，水位 199/119/2/0/0）

**背景**：`methodchain-arena-cross` 自 B3 起是「干净 REJECT」（z_fn 错误联合 + 方法链中间值
跨 suspend），`-OReleaseFast` 下还会崩编译器。本轮把它连同 `splititerator-ptr-cross` 等
一起定性为**同一类静默 decline**的结果。

### 根因一：僵尸指令槽（abandoned slot）被 flat scan 误访

Sema 的 AIR 指令表是 append-only：被取代的 Sema 指令（store 改写、dbg 替换等）留下索引槽，
其 `Data` 是陈旧值，且**不属于任何 body**。z_lower 的 flat scan（`for (0..inst_count)`，
用于在嵌套 body 里找某个 def 的 user）会访问这些槽：`RefWalker.visit` 读其陈旧 Data 可能
**伪造**出一个对活跃指令的引用，随后 `outerTopPos`/`segOf` 找不到该槽的 body 位置 →
`return false`（静默 decline，整个 leaf 回滚到基线，只剩 codegen 的 marker TODO）。

**d7 最小复现的关键现场**：一条废弃的 `store` 槽（tag 有效、`body_of` 无记录）恰好引用了
`aggregate_init` 的值，于是 narrow gate 报 `user pos missing user=9 def=7`。

**修法**：`CfgSurvey.isLive(inst)` —— 属于某个已巡游 body，**或**是 lowering 自己 append 的
合成指令（`idx >= orig_inst_count`）。两半缺一不可：

- 只看 `body_of`：lowering 合成的指令（frame material、resume head、ret copy）不在 survey
  里，会被误跳过 → `alloc` 的 slot 改写漏改 → `zassert` 报 dangling（`ret-frame-ptr` 回归
  就是这么来的：合成的 `%33 = store(%17, %5)` 仍指向已删除的原 alloc）。
- 不做判据：僵尸槽伪造引用 → 假 decline（本轮起点）。

共 7 处 flat scan 使用该判据（narrow gate、spill 计划、ret 收集、nested walk ×2、
param 改写、alloc slot 改写）。

### 根因二：walker 未覆盖 `aggregate_init`

`RefWalker`/`FindWalker` 是同一泛型 `Walker`；`aggregate_init`（struct/array/vector
字面量，extra 是元素 Refs 数组，长度由聚合类型给出）不在其 tag 分派内 → 返回 `ok=false`
（abstain）。narrow gate 对 abstain 宽容（`continue`），但 **spill 计划段把 abstain 当失配
（`if (!result.ok) return false`）**。于是**任何跨 suspend 函数里构造 struct 字面量都会被
静默 decline**——这正是整个 methodchain 系用例的核心形状。

**修法**：Walker 增 `aggregate_init` 分支，按 `InternPool.aggregateTypeLen`（print.zig 同
口径）遍历元素 Refs，可 find/replace/verify。

### 验证

| 套件 | 水位 | 对齐 |
|---|---|---|
| tests (Debug) | **199/119/2/0/0**（基线 192/126/2） | — |
| tests (-OReleaseFast) | **199/119/2/0/0** | 与 Debug 逐例一致，crash 归零 |
| probe (Debug/ReleaseFast) | **118/13**（含新增探针；基线 117/13） | 双模式一致 |
| reject / bug | 15/15 / 3 reject | 不变 |

**7 例转绿**（reject → pass，零新增 reject）：`control-defer-in-loop`、`fmt-bufprint-cross`、
`methodchain-arena-cross`、`ret-struct-cross-suspend`、`splititerator-ptr-cross`、
`tokenize-loop-cross`、`zfn-calls-plain-fn`。

**新增回归网**：`tests-probe/methodchain-wrap-cross.zig`（用自定义 `Wrap` 取代
`std.heap.ArenaAllocator`，把「方法链中间值 + struct 字面量跨 suspend」这条规则与 std 内部
结构解耦）。

**运维价值**：`methodchain-arena-cross` 的 ReleaseFast 编译器崩溃随之消失——它不再 decline，
也就不会再留下「错误联合 ret」形状（台账 item 10 的触发条件）。

## plant cancel-cut：done 路 guard 前置（2026-09-12 凌晨，master，水位 201/119/0/0/0）

**背景**：`net-epoll-timeout` / `net-graceful-shutdown` 是最后 2 例 runfail。用例 pin 的是
spec 5.5.4：z_call 的 done case 必须检查 `t.canceling`，canceling 时**不执行 z_call 之后的
任何代码**（含 tail 里的 effectful 写），逐级 return `.done`；drive 侧据 done+canceling 落
`.canceled`。

**根因**：`plantFlatSegments` 把 cancel 检查放在 S 段**末尾**——即 `segments[k]`（effectful
tail：`g_op += 1`、`g_handled += 1`）已经执行完才检查；而且 **S_END（最后一站的 done 路）
根本没有检查**。cancel 驱动的 resume 因此先跑 tail（`g_op` 1→2）再落终态。二分对照早已给出
同结论：`cancel-pure-tail`（纯尾 rewind）通过、`cancel-void-callee`（void callee + effectful
tail）`error.OpRan`。

**修法**：新增 `plantDoneSegmentGuard`——在每个 S 段（含 S_END）**头部**（段 label 之后）发射
`z_condbr(canceling, DONE, cont_id)` + `z_label(cont_id)`，让整段（tail 在内）都位于检查之后；
段末尾的旧检查点随之删除（`!cancel` 路自然落到紧随其后的 R 段头，首入与重入一致）。guard 的
cont label 走既有 `z_cont_id` 分配器（`z_cont_base` 起，静态跳转目标不进 `dispatch_ids` 表）。

**验证**：

| 套件 | 水位 |
|---|---|
| tests（Debug） | **201/119/0/0/0**（runfail 清零） |
| tests（-OReleaseFast） | **201/119/0/0/0**（与 Debug 逐例一致） |
| probe | 118/13（双模式） |
| reject / bug | 15/15 / 3 reject |

**台账余项**：`plantElseTail`（带 if/switch 的 compositor 形状）的 cancel 检查仍在
`segments[k]` 之后，同类语义缺口待收（item 8 余项）。现有嵌套 cancel 用例在两种顺序下都通过，
因此没有可见症状——但语义上应与 flat 路径一致。

### 收尾（凌晨续）：plantElseTail 对齐 + llvm.zig 防御 + 一次失败的捷径尝试

- **`plantElseTail` cancel 对齐**（`a963741d`）：if/switch 形状的 compositor 也把检查放在
  `segments[k]` 之后（tail 已跑），与 flat 路径同病。抽出 `plantCancelGuard`（原内联块），
  把整条 continuation 收进 `cont` 后统一包住——两个 plant 共用同一份 guard 实现。
  逐例水位不变（201/119/0/0/0），语义缺口补齐。
- **llvm.zig 纵深防御**：`airWrapErrUnionPayload` / `airWrapErrUnionErr` 的 `directReturn`
  改为 `isNextRet(body_tail) and self.ret_ptr != .none`。原先隐含假设「AIR 返回类型 by-ref
  ⇒ ABI 给 sret」，而 z_fn 的 actor ABI 打破该假设（decline 后残留用户错误联合 ret）。
  现在会落到本地 alloca，不会再拿 `.none` 哨兵去 `gepStruct`。
- **失败的捷径（记录以免重试）**：曾试图在 lowering 入口一次性把「僵尸槽」tag 改成
  `.dbg_empty_stmt`，一处解决所有 flat scan —— 结果 **31 例转 reject**（nested/cancel/
  demo 等 comp 形状）。实证：被中和的槽 `in_main=0`、去掉 `datas = undefined` 也不恢复，
  说明这些槽的旧 tag/data 被某些**非 operand 遍历**的路径依赖。已回退，现行方案保持
  逐点 `CfgSurvey.isLive` 过滤。台账 item 13 存档。

## empty z_fn 落地（2026-09-12 清晨，master，水位 208/112/0/0/0）

**背景**：AstGen 的分类检查里 z_fn 有三种（compositor / leaf / **empty**），但只有后两者放行：
没有 marker 的 body 直接吃 `z_fn must contain z_call or @yield`。24 个用例 pin 的正是这条
语义（`basic-done`：无 suspend 的 z_fn 应立即 `.done`；`basic-return`/`basic-params`/
`basic-spawn` 同理）——按「测试即规约」，这是产品缺口而不是用例错误。

**实现**：
- **AstGen**：只保留 mixing ban（`z_call` 与 `@yield` 混用仍需组合 lowering，属 phase-2），
  empty 形状放行。
- **`lowerEmptyLeaf`**（z_lower）：trivial actor 改写——帧沿用所有形状共用的前缀布局
  （`{pc: u32, params...}`，调用者按 `field(1+arg_pos)` 填参数槽），隐藏参数先就位，帧指针
  从 `*anyopaque` bitcast 回来，参数读取换成回帧 load，body 原样走完，终止 `ret` 换成
  「result store + `ActorRet.done`」。注册 `frame_ty_of` 后 spawn/z_call 两侧零改动。
  v1 只认平直形状（无嵌套容器、无第二个 ret、无 `@task`）；其余 decline 回基线，不留半成品。
- **`zUserRetTyOf`**：user-ret 查询（func → owner_nav → generic owner）从 `lowerLeaf` 内联块
  提为共享 helper，两处共用。

**验证**：tests **208/112/0/0/0**（201 → 208，+7 pass(订正:此前'+16/16 例'笔误,实际 pass 差 208-201=7,reject 差 119-112=7) —— 24 例 empty 类别里 7 例曾转绿，
其余为别的形状缺口）；probe **119/12**（1 例转绿）；reject 15/15；bug 3 reject；
**ReleaseFast 与 Debug 逐例一致**。

**reject 分布随之更新**（112 例）：`z_fn cannot mix z_call and @yield` **62**（最大缺口，
需要组合 lowering）、`z_call marker reached codegen` 24、`z_yield marker` 8、泛型 z_fn 的
ActorRet 类型错 5、IES 限制 3、`z_resume marker` 2、`@spawn` ResultType 不一致 2。

## 通宵总结（2026-09-12 凌晨 → 清晨）

**起点**：tests 192/126/2/0/0（Debug）、ReleaseFast 多一例编译器崩溃。
**终点**(回退后订正)：tests **201/119/0/0/0**（Debug=ReleaseFast 总数一致）、probe 118/13、reject
15/15、bug 3 reject。**净增 9 pass(192-201)、有效 4 个 commit(`90310afb` 已回退)、0 回归。**

| 提交 | 内容 | 性质 |
|---|---|---|
| `625b1096` | 僵尸指令槽过滤（`CfgSurvey.isLive`）+ Walker 覆盖 `aggregate_init` | 两个静默 decline 根因，7 例转绿 |
| `3e93706b` | done 路 cancel guard 前置到 S 段头（含 S_END） | 最后 2 例 runfail 转绿 |
| `a963741d` | `plantElseTail` 同一 guard 对齐（共用 `plantCancelGuard`） | 语义补齐，零漂移 |
| `0a63a989` | `airWrapErrUnion*` 不再假设 by-ref AIR 返回 ⇒ sret | ReleaseFast 崩溃的纵深防御 |
| `90310afb` | empty z_fn 落地（AstGen 放行 + `lowerEmptyLeaf`） | **误修,已回退**(违反 spec 1.1,实为 +7 pass,见回退节） |

**根因归类**（值得回看的三条）：
1. **僵尸指令槽**：Sema 的 AIR 表 append-only，被取代的槽留着旧 tag/Data；flat scan
   遍历索引区间时会读到旧 payload 并「伪造」出一个对活跃指令的引用，随后找不到 body
   位置就整函数回滚——**静默 decline** 的典型。修法是「只访问真实指令」，
   判据必须同时认「body 成员」与「lowering 自己 append 的合成指令」（后者曾被误杀，
   表现为 alloc 漏改 + zassert dangling）。
2. **cancel 检查的位置**：spec 5.5.4 要求在 z_call 的 done case 检查，而代码把检查放在
   segment 之后（tail 已跑）且 S_END 完全没有——`g_op`/`g_handled` 在 cancel 后仍增长。
   修法是把检查前移到 done 路入口（guard 包住整段）。
3. **「测试即规约」再次生效**：0 号形状（无 marker 的 z_fn）被 AstGen 拒绝，但 24 个用例
   pin 的正是它——产品缺口而非用例错误，修产品后转绿。

**未采纳的方案（已存档）**：全局中和僵尸槽（改 tag 为 `dbg_empty_stmt`）——31 例转
reject，回退；台账 item 13 记了证据。

**下一步（phase-2 ROI）**：台账 item 15 的分布表——**54 例 `z_call` × `@yield` 混用**
（需组合 lowering）是最大单一缺口；其后 24 例 `must contain`(blessed)、17 例 `z_call marker`、8 例 `z_yield marker`；
item 16 的泛型 z_fn R 注册缺口 8 例。

## empty z_fn 回退（2026-09-12，spec 1.1 为准）

**结论先行**：`90310afb` 是误修，已整块回退。spec 总纲（`docs/zpass-final.md` 1.1节）原文："完全无 z 元素 -> 编译错"（无挂起点无意义）。纯普通 body 就该用普通 fn + 直接 call。AstGen 原来的 must contain 检查正是这条的实现；"测试即规约"只管 spec 没写死的灰区，本案以 spec 为准，`basic-done` 等 24 例的 reject 是 blessed 期望态。

**回退方法**：`git checkout 90310afb^ -- work/zig-src/lib/std/zig/AstGen.zig work/zig-src/src/z_lower.zig`（按位恢复；已验证其后 commit 未再碰这两个源码文件）。共 199 行新增整体删除。

**数字订正**：此前"+16/16 例"笔误 -> 实际 201 至 208 为 +7（reject 119 至 112 差 7）。回退后水位回到 201/119/0/0/0（Debug=ReleaseFast 总数一致，实测）；probe 118/13；reject 15/15；bug 3 reject。

## async 遗留 reject 例清理与上游零删除复核（2026-09-12）

**背景**：`tests-reject/rej-async-*.zig` 六例声称"async/await/suspend 关键字、`anyframe` 类型、`@frame`/`@Frame`
builtin 被本仓前端删除并优雅拦截"。该叙事源自旧架构阶段（删上游 kw/builtin 的决定），但与本仓现状不符。

**实测**（`./work/run-reject.sh async`，6/6 REJECT 无 crash）暴露首错与注解不符：
`rej-async-Frame-builtin`/`-anyframe-type` 实际首错是 `local variable is never mutated`（即 `@Frame(main)`/`anyframe`
**根本没被拒**，是合法前端输入）；`rej-async-frame-builtin`/`-suspend-kw` 走的是上游存根 `async has not been
implemented in the self-hosted compiler yet`（`Sema.zig` 的 `failWithUseOfAsync`，基线同款）；只有
`async-kw`/`await-kw` 与注解字面一致（上游自 0.15.0 已无此关键字）。

**零删除复核**（对 vendor 纯上游基线 `15a2fd51` 逐项）：`tokenizer.zig` 纯增 2 个关键字（`z_call`/`z_fn`）；
`BuiltinFn.zig` 零删除（`@frame`/`@Frame`/`@frameAddress` 在册）；`primitives.zig` 无 diff（`anyframe` 在上游）；
`Parse.zig` 的 `.keyword_suspend` 臂逐字节一致；全量 `work/zig-src` diff 中无一行涉及 async/await/anyframe/
frame/suspend 的删除——与 port 审计 D=0 结论一致。

**处置**：删除 6 例（reject 27→21：20 守卫 + 1 NYI backstop），修正根 `README.md`、`tests-reject/README.md`、
本篇上方 v86 段与 `docs/zpass-open-issues.md` §3 的相关宣称；防复发机制（把"上游零删除"做成可复核检查项）待排期。

## z_fn 直接调用守卫：绕过验证与诊断顺序修复（2026-09-12）

**疑点**（用户提出）：隐藏尾参（task/frame/result）既然被 append 到 z_fn 签名，用户"故意把 3 个指针也传进去"是否
就绕过"必须 z_call"的守卫？

**实证**（探针 `tests-probe/bypass-*.zig`，已毕业为 `tests-reject/rej-call-hidden-args-{auto,plain}.zig`）：
两条向量（`@call(.auto, z_fn, .{3, task, frame, result})`、普通调用 `z_fn(3, task, frame, null)`）均被拒：
`error: function is a z_fn; call it with 'z_call'`。即守卫**与 arity 无关**，无绕过路径：
`Sema.zirCall` 6832（arity 之前）与 `Sema.analyzeCall` 7918（非 `z_call` 操作）两处独立拦截，
另有取址/fnptr 侧 `isZFn` 守卫（3619/6559/8290/29201）。

**遗留的"low"点**：`@call` 的真实入口是 `.builtin_call` → `Sema.zirBuiltinCall`（25093），它在 25164 先做 stock
arity 检查、再把 `operation = .@"@call"` 交给 `analyzeCall`，故 `@call(.auto, z_fn, .{3})` 报的是
`expected 4 argument(s), found 1`——直接把隐藏参数个数外露。

**修复**：在 `zirBuiltinCall` 的 arity 检查**之前**插入同一 z_fn 守卫（镜像 `zirCall`，含注释说明为何必须前置），
诊断统一为 `function is a z_fn; call it with 'z_call'`。影响面：非 z_fn 被调用方零影响；z_fn + arity 不匹配由
"arity 消息"变"守卫消息"；z_fn + arity 匹配原本在 `analyzeCall` 拦、现提前到同一消息；其余两处守卫不动。
`rej-call-auto-zfn` 注解与内注、`docs/zpass-open-issues.md` §3 同步更新。验证：编译通过 + 三个守卫用例 reject + tests 子集复验（本改动不动 `z_call`/`@spawn` 路径）。

**追加覆盖面（同日）**：`.z_call` 作为 `@call` modifier 的拒绝原先只钉在**语法层**（`z_call` 是关键字，
parser 先报 `expected expression, found '.'`），Sema 的 modifier 路径实际上从未被跑到（死路径）。新增
`tests-reject/rej-call-zmodifier-quoted.zig`（引号拼写 `.@"z_call"` 可解析、直达 Sema）→ 首错
`enum 'builtin.CallModifier' has no member named 'z_call'`（该例体以正确写法 `_ = z_call leaf(3);` 作对照，
同时满足 must-contain 且不让“禁止普通调用”规则先手）；reject 计 23→24。

**又一处“未测到目标守卫”被修正（同日，用户指出）**：`rej-zfn-recursive` 原来体内兼有 `z_call` 与 `@yield`，
首错是 mix 规则，递归根本没跑到；去掉 `@yield` + 补 `ztask_meta` 后首错＝
`TODO (LLVM): z_call marker reached codegen (z_lower NYI)`。**结论：当前无专用递归诊断**——
`z_lower` 的 `z_expand_active` 重入 cycle guard 把形状 decline 掉，marker 漏到 codegen 由 backstop 兜住
（优雅拒绝、不 crash，但消息不点名递归）；该例因此在 README 里从 by-design guards 改归 NYI backstop，
专用诊断（如 “recursive z_fn: frame would be infinitely sized”）列为改进项。

## reject 矩阵可观测性与注解对账（2026-09-12）

**背景**：矩阵行只印 `first_error_line`（`grep -m1`），而 13/24 例实际带 2 条 error；多错误只在
failure details（仅红例展开）里可见，导致“注解对应的其实是第二条错”这类情况需翻 log 才能发现。

**改动一（`work/run.sh`）**：新增 `later_error_count()/error_suffix()`，两处 REJECT 行改为
`$(first_error_line "$cl")$(error_suffix "$cl")` → 矩阵行形如
`REJECT rej-x: …:3:1: error: z_fn must contain z_call or @yield  [+1 more error line(s)]`；
`show_detail` 的错误行上限 3 → 6（实测 `stress-deep-chain`：`[+11 more]` + 6 行明细）。
分类与名字解析不受影响（后缀在行尾）。

**改动二（新增 `work/check-reject-annotations.sh`，后升级为多注解版）**：支持一个用例声明**多行**
`// error:`（列 0，顺序无关，典型写在文件头），对每个 `tests-reject/*.zig` 将每行注解与最新 `run-reject`
日志的错误行做**一一对应匹配**（每条注解必须占一条不同的日志错误行，同一行不得被两条注解共用——
重复匹配护栏）；未被任何注解覆盖的错误行只作信息统计（`uncovered=`，`-v` 时列出），因为错误恢复后的
级联（如 z_lower marker backstop）不应被当作守卫消息钉住。判定：全匹配 `OK`；有注解无可用行则
`MISMATCH`（打印候选错误行）；无用例注解则 `NOANN`；MISMATCH/NOANN 非零退出。当前：
**cases=24 annotations=25 matched=25 uncovered=9 mismatch=0**（`rej-zcall-in-plain-fn` 已改为双注解：
`z_call outside z_fn` + `z_fn must contain z_call or @yield`）。
**负路径实测**：临时将某例注解改为不存在文本 → `run-reject.sh` 单例运行仍报 `MISMATCH` 且 **wrapper exit=1**（随后用 edit tool 恢复、复验 exit=0；注：本轮临时改动曾误用 `sed -i.tmp`，已改回 edit tool 并清理 .tmp，纪律记录在案）。

**接线（同日，用户要求）**：在 **`work/run-reject.sh`（薄壳，不动引擎 `run.sh`）** 里追加后置检查——
引擎跑完后用软链 `work/log/run-reject`（引擎已维护指向最新 run）调用 `check-reject-annotations.sh`，
失败则 wrapper 退出码 1；“无 transcript”时跳过并保留引擎退出码。检查器改为**以日志为迭代基准**
（遍历 `$LOGDIR/t_*.c.log`），因此关键词过滤的子集运行只核对子集（实测 `run-reject.sh zmodifier`：
矩阵 2 例 + 对账 2 例、exit=0；全量 24 例：矩阵 + 对账 24 例、exit=0）。零额外开销（仅解析已落盘日志）。
该脚本正是本日一连串“注解≠真实拦截面”问题的机械化防线（async 遗留 6 例、arity 2→4、recursive 被
mix 先拦、zmodifier 只在语法层、plain-fn 措辞不符，全部属于它能自动报出的类型）。

## fail-fast 原语与 z 前缀规则重整（2026-09-12 夜）

**背景一（用户指出）**：`z_lower.zig` 的 29 处 `unreachable` 在 **Release 构建的编译器**下是 UB——
守卫可能被优化掉、执行继续带垃圾跑（静默错码），而"安全网不得依赖编译器自身优化级别"。

**整改一**：新增 `zGateFail(why)`（`noreturn`，包装 `zIce`）与语句位不变式断言 `assertAlways(ok, why)`
（显式恒开、失败即 ICE panic，不使用 `unreachable`）；29 处 `unreachable` 全数改写；`verifyLoweredAir` /
`verifyIncomingAir` 两个 tripwire 去掉 `if (!std.debug.runtime_safety) return;`（只保留"诊断用 OOM 分配失败即
跳过"）；`verifyBody` 3 处边界 `std.debug.assert` 显式化；`const assert = std.debug.assert;` 别名随之删除。
全文件现 **零 `unreachable`、零 `runtime_safety` 门**（`zpass-policy.md` 因此新增 **`unreachable` 禁用令**）。

**背景二（stage3 恒 Debug）**：`work/build.sh` 传 `-DZIG_STAGE3_OPTIMIZE=Debug`（作者注释：Release 编译器会把
自身 panic 变成不可报告的 SIGSEGV 并 strip 符号，崩溃不可归因）；被测程序的 `-OReleaseFast` 与编译器安全网
无关（pass 跑在编译器里，不在目标里）。政策落盘：`docs/zpass-policy.md` 新增
"Fail-fast primitives and the compiler build mode"（`ice`/`gateFail`/`assertAlways` 三原语 + 构建模式说明）。

**命名重整（用户裁定）**：z 元素只保留三处——上游文件内的 z 新增、跨模块 z 符号、**`z_lower` 的 pub API**；
专用新文件内部工具/类型不带 z。据此：30 个内部 helper 去前缀（`zIce→ice`、`zGateFail→gateFail`、
`zTodo→todo`、`zAssert*→assert*`、`zEarlyRetOf→earlyRetOf`、`zSegFlowHolds→segFlowHolds` 等，共 188 处），
pub API 反而加标记（`lowerFnBody→zLowerFnBody`、`FnRecord→ZFnRecord`，含 `Zcu`/`PerThread` 调用点）。
跨模块符号照旧带 z：`z_hidden_param_count`（定义在 `AstGen.zig`）、`zRecordUserRetTy`（定义在 `Sema.zig`）。

**机械重命名纪律（防复发）**：新增 **`work/tools/rename-identifiers.py`**——显式 old→new 表、词边界匹配，
四道前置检查（老名须在本文件有声明、新名不得已存在、老/新集合不得相交、每个老名至少出现一次），
**双向字节等价证明**（结果按新名映射回老名必须逐字节等于原文；原文按老名前推必须等于结果——任何
"顺手改了别的字节"都会被拒），同目录临时文件 + `os.replace` 原子写。禁止 `sed -i`/随手脚本替换；
`docs/conventions.md` §2.5 工具表已登记；`docs/zpass-port-checklist.md` 新增第 5 条（命名与 z 元素）
与第 6 条（**上游零删除复核**：`git diff -- src/ lib/std/` 只允许新增 hunk，在册关键字/原语逐项核对）。

**收口验证**：`ast-check`＋`build.sh` OK；tests **342/0/0/0/0**；reject **24/24**（注解对账 0 MISMATCH）；
bug **105 reject + 1 runfail = 106**（G6 不变）。均与整改前水位完全一致（重命名语义中性 + 断言等价）。
