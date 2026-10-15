# 2026-10-15 Pass D 交接 —— `z_lower.zig` Part 15/16 逐行精读：四类发现入账，未动一行源码

> 承接 `docs/sessions/2026-10-15-handoff-evening.md`（远端 pull 批的交接，止于 `9dbd40b6`）。
> 本机本轮做了三件事：① pull 到 `73d261ca` 并独立复验（与交接档逐项一致）；② 完成 **Pass C**
> （`z_lower.zig` 行 1–1713 逐行，R3-14..19 全部处置，2 个代码提交 + 1 个 docs 提交）；③ 完成 **Pass D**
> （Part 15/16 逐行 + 探针实证，**按用户指示只收集、不修复**，6 个 docs 提交）。
> 工作树干净，`master` 与 `origin/master` 同步。

## 水线（当前）

- 正向 **526/526**、reject **62/62**（annotation `uncovered=0 mismatch=0 noann=0 nofile=0`、marker residue OK、
  guard coverage `guards=30 covered=25 gaps=0 allowlisted=5`、锁步/借用/走查/投递/操作数全门绿）、单测
  **64/64**（4/4 steps）、anchors **76 searched=5 stale=0**、`tests-bug/` 空池。
- stage3 指纹 `0.15.2+ztask.b3156eafc1e2480829782aeaeef3e68144dc18caf5ec38ac59dc058d0c37ced3`
  （短号 `b3156eaf`）。交接时**现算复核**过：`zig_co_source_fingerprint work/zig-src` 与二进制自报串相同；
  本轮只改 `docs/`，指纹不变。
- HEAD：**代码与取证状态 = `40b746cd`**（其上只有本档与 `docs/README.md` 的 docs 提交，源码零改动；
  当前 HEAD 见 `git log -1`）。注意取证范围：**正向 526/526 是 Pass D 期间带审计开关跑出来的**
  （`work/log/passd-audit-all/run-tests-1015-230001`，wall 5m08s）；reject / unit / anchors 三串沿用 Pass C
  收口那次（同一指纹，源码零改动，故仍有效）。

## 本轮落地（按提交）

### A. Pull + 独立复验（`73d261ca` 及之前，远端）

R3-01..13 全部处置：per-site `relinkSiteArgs`（R3-06）、`blockTargets` 建 dispatch 边（R3-07）、
`decodeStationSite` 锁重排即修 R3-10、`max_body_nesting` 64→256 + 专属报文、`singleBodyWindow`
统一单体容器解码（R3-12/13 内联 marker）。复验结论与交接档一致（指纹 `2dea7f43`、526/526、62/62、64/64、
包线探针 60 层 PASS / 200 层秒拒）。

### B. Pass C（`z_lower.zig` 行 1–1713，R3-14..19）

- `9e2a6826` fix：**R3-14**（P1/P2 编译器 panic）`assertPrologueSeeded` 的 `u64` 位图移位量是 u6，
  字段索引 ≥64 即 Debug panic / Release UB；两路实证（64 参 `@spawn`、64 参 `z_call` 站点）。
  修法：新助手 `prologueSeedsField` 逐需求槽位查询（无上界、无 `@intCast` UB）。
- `40471d6b` refactor：**R3-15**（残标点名改只计 5 个必展开标记）、**R3-16**（最后一处裸 `unreachable`
  →`gateFail`）、**R3-17**（`FrameLayout` 组 14 处守卫改恒开 `assertAlways`；`:4792` 热循环与
  `:6175/:6177` comptime 已证两处**记录不改**）、**R3-18**（nav map 死指针 `routeTopInst`/`seg*`）、
  **R3-19**（`outer_else` 边界注释）。
- `1456ee5e` docs：Pass C 节 + 新钉 `tests/manyarg-64-cross.zig`（64 参 spawn 路 + `z_call` 站点路）。

### C. Pass D（Part 15/16：`Walker`/`visit`/`extra` 与 `ZSnapshot`/自检族）

六个 docs 提交：`0c8107ad`（首节）、`358e8911`（switch-continue + 追加证据）、`be242dae`（构造电池 +
覆盖事实）、`f64b94c5`（关闭 `max_bodies` 悬问 + 路由分工）、`f8fb5ab5`/`40b746cd`（行号与标题订正）。
**零源码改动**；全部结论在 `docs/review-report.md` 的 Pass D 节（81 行）。

## 本轮发现（四类，细节见报告）

**R3-20（P1/P2 · 真缺陷 · 编译器 abort，已实证）**
- 契约：`Air.ZSpawn.ctx_value` 在 ctx 声明 `init` 时为 `.none`（`Air.zig:1331-1334`）；`Ref.toIndex()`
  第一行 `assert(ref != .none)`（`Air.zig:1173-1176`）。`visit` 的 `.z_spawn` 臂（`z_lower:2105-2120`）
  却把该槽交给 `slot()`（`:1798`）⇒ **walker 看到带 `init` 的存活 spawn 标记就 abort**。
- 可达面：只在 spawn 被 **skip**（标记存活）时可达，即 `expandSpawnOne` 的约 30 条 `spawnSkip` 路
  （例：子帧 `frame_start + frame_size > maxInt(u32)`，`:3704`）。
- 一对探针（唯一差别是有无 `init`）：有 `init` **rc=134 Aborted**，栈
  `Air.zig:1174 toIndex ← z_lower:1799 slot ← :2116 visit ← :5715 walkUser ← :4655 countReads ← :7155 emitPlan`；
  无 `init` **rc=1** `error: z pass could not lower z_call: spawn_shape`（干净拒绝）。
- 面宽：全文断言式 `.toIndex()` 只此一处；`z_lower.zig` 里 `toInterned*` **0 次**出现。
- 修法（未实施，一行）：`slot` 改读 `toIndexAllowNone()`；对所有非 `.none` ref 语义等价，修后此处
  仍落到同一个 `spawn_shape` 拒绝（与对照探针同报文）⇒ 可加 reject 钉把形状与报文钉住。

**R3-23（P2 · 合法程序被拒，已实证）**
- 触发：`sw: switch (x) { .a => continue :sw .b, … }`（Zig 状态机惯用法；`continue` 必须带新操作数，
  否则 AstGen 报 `cannot continue switch without operand`，`AstGen.zig:2311`）。
- AIR 铁证（plain 对照的 `--verbose-air`）：一个 `loop_switch_br` 容器，case 体末尾是
  `switch_dispatch(%26, <新操作数>)`。
- 机理：walker 对该 tag 有意 abstain（`work/tools/check-walk-lockstep.py:103`）⇒ 两处全表
  `visit(.replace)` 改写提前放弃（参数提升 `:7570-7577` → `decline step=rewrite`；分配器 `:7628-7636`
  → `decline step=alloc-rewrite`）⇒ 整函数 decline。
- 实证：带参/无参 z_fn 版均 rc=1、报文 `error: z pass could not lower z_yield: emit_shape`（点名**无关**的
  存活标记 + 内部标签）；plain 同源版 rc=0；状态机放 plain 助手、z_fn 只调它也 rc=0 ⇒ 触发面恰为
  “该 tag 落在 z_fn 自己的 AIR 里”。
- 处置选项：(i) 诊断口径（便宜：上抛拒绝它的 tag + 专属报文 + reject 钉）；(ii) 支持（walker 补臂 +
  loop-switch 降级成“存新操作数 + 跳分派点”，与 `appendZSwitchBr`+pc 槽同构）。

**R3-22（P3 · 三方契约不一致 · 危险死臂）**
- `z_call` 尾字：`Air.zig` doc 说 “inner `.call` **ref**”（`:918-923`），Sema 写**裸 `Air.Inst.Index`**
  （`Sema.zig:7841`/`:8182`），`visitStationArgs` 按 Index 解（真通路），`visit` 的 `.@"z_call"` 臂
  （`:2100-2104`）按 Ref 解 ⇒ 死读（bit31 语义使其无害）。
- 陷阱：若按 Index 解并要求“内层 call 是 body 成员”，verify 族会**拒掉所有含 z_call 的程序**。
  正解＝该臂显式 abstain（理由 `visitStationArgs` 的 doc 已写明）。
- 同族：`.z_task_ty` **从不产生**（`Sema.zirZTaskTy:7658-7663` 返回 interned 类型 ref）⇒ 相关臂全是防御项；
  `.z_task` 会且被就地改写成 `.bitcast`（`z_lower:7029-7035`），无残标。

**R3-21（P2 · 性能实测，接住 R3-11）**
- 宽度轴：z_fn 400 臂 = 72.18s / 700 臂 = 354.48s（同形 plain 恒 ≈3.4s）；每臂独立条件 100/200/400 =
  6.51/22.46/133.96s（对照 3.29s）。指数落在 2～3 之间。
- 相位夹逼（`--debug-log z_lower` 日志时间轴，`work/tmp/passd/timeline400.txt`）：2s 内 1084 行日志 →
  **67s 零日志** → alloc-promotion 日志；空档恰为 `order_walk` 构建 + `lowerTries` + `spillAnalyze`
  （与 R3-11 的 eu-stack 定位一致）。
- 修正 R3-11 的前提：256 包线只管**深度**，宽度在包线之内就要付 70s ⇒ R3-11 ①（每体预计算
  loop-祖先链）既是“抬包线前的前置”，也是这条宽度代价的修法；②（`body_of`/`pos_of` 按体缓存）次之。

**观察/覆盖事实（不改代码）**
1. `assertLowered` 的 `max_bodies = 1024`（`:2383`）是**死安全网**：它只挂 z_fn 的 leaf/compositor/actor
   路由（`:1394`/`:1423`），而这三种体已被发射器展平成 z 标签 + 一个入口 `switch_br`（五个真实 z_fn 的
   `--verbose-air` 实测），`assertChildren` 只认源容器 ⇒ 计数恒 ~1；带 marker 的普通函数**不跑它**，
   因为 plain 体**不被展平**（`main` 的 AIR 保留 `block`/`cond_br`/`try`/`loop`，交普通后端）。
2. **decline 即拒绝**：526 例带审计的日志里 `decline` 计数 0 ⇒ 日志里出现 `decline step=…` 即“某合法体被拒”
   （R3-23 正是这样发现的）。
3. 操作数差分审计全量：942 次完成 / 59,672 条指令 / 92 个 tag / **不一致 0**（盲区：容器族、`.br`/`.repeat`、
   z 标记；容器操作数由静态锁步门承担）。
4. `ZSnapshot` 是 tag/data/extra **整表拷贝**（就地改写也随回滚复原）；hook 处 `sema.air_instructions`/
   `air_extra` 是**每函数**重置（`PerThread.zig:3038` 调用、`:3043-3045` defer）⇒ 快照成本 O(本函数 AIR)，
   嵌套 lowering 天然成栈。
5. 构造电池（6 形状）：`@call(.never_inline)`、`@atomicRmw`、labeled switch+`break :sw`、`for … else`、
   `@setRuntimeSafety(false)` 全 rc=0；仅 `@call(.always_tail)` 被 Sema 拒，原因是 actor ABI 改写了签名
   （报文自解释，属固有后果）。
6. `try_ptr` 接线完整（九处）但**未受测**（四个候选源形状只生成普通 `try`；`&(try p.*)` 被 Sema 按类型拒）。
   `loop_switch_br` 只在 switch-continue 形态出现 ⇒ 发射体/plan 里那些臂在今天输入下不可达。

## 关键机理（新增，值得记住）

- **两条路由自检分工**：z_fn 体被展平成 z 标签（容器只剩入口 `switch_br`），自检 = `assertLowered`
  （结构/越界/重复定义/发射序/支配/残标）+ `verifyEmittedBody`（重复指令/槽对齐/漏引用/操作数/支配）；
  plain 路只做 `expandDrive`/`expandSpawn` 就地展开（append-only），体保持普通 AIR 交后端，自检 =
  `verifyLoweredAir` + 残标报告。注释写明理由：claimed body 可能把被取代的标记留在死代码里，只有未声称的体
  才会把活标记交出去。
- **walker 的 abstain 面是 5 个 tag**（`work/tools/check-walk-lockstep.py` 的 `ACK_ABSTAIN`）：
  `switch_dispatch`（可达，见 R3-23）+ `wasm_memory_size`/`work_group_id`/`work_group_size`/`work_item_id`
  （native 不可达）。abstain ⇒ 全表改写集拒绝 ⇒ 整个函数被拒。
- **唯一读者**：上游 `Air/Liveness.zig` 对全部 z 标记是 `unreachable` ⇒ 标记载荷的唯一读者是本 pass，
  所以“标记操作数漏读”没有第二道防线，靠锁步门（静态）+ 差分审计（opt-in）兜。
- **`@spawn` 若被 skip，标记会留下**；留下的标记必须能被 walker 安全读（R3-20 就是这条被违反）。

## 待裁决（建议顺序）

1. **R3-20**（首选，一行 + 钉）：`slot` → `toIndexAllowNone()`；同提交补 reject 钉
   （4GiB 帧只存在于类型，编译秒级；报文期望与对照探针一致：`z pass could not lower z_call: spawn_shape`）。
2. **R3-22**（注释级，零行为变化）：`visit` 的 `.@"z_call"` 臂改显式 abstain + 说明；跑单测 + 正向即可。
3. **R3-23**：先做 (i) 诊断口径（自解释报文 + reject 钉，把“为何被拒”交给用户）；(ii) 支持留作独立特性
   （walker + survey/plan/emitter 四处）。
4. **R3-21 / R3-11 ①**：宽度代价已有 400 臂=72s 的实测数字；修法①（loop-祖先链预计算）现在做，
   收益不再只是“抬包线前的前置”。
5. 记录不改项：`:4792`（N² 热循环内的 survey 断言）、`:6175/:6177`（comptime 已证）、R2-15 观察、
   R2-17 register 侧暂缓。

## 复现 / 验证命令

```bash
./work/build.sh                                  # stage3（Debug）+ 记录源码 stamp
./work/run-tests.sh                              # 正向 526
./work/run-reject.sh                             # reject 62 + 全部静态门（自动跑）
./work/run-unit.sh                               # 单测 64
( . work/tools/source-stamp.sh; zig_co_source_fingerprint work/zig-src )   # 指纹（LC_ALL=C，跨机可比）
# 操作数差分审计全量（Pass D 用过的仪器；另附 5 个 pin 的自动门已挂在 run-reject.sh 里）：
ZIG_CO_AUDIT_AIR_OPERANDS=1 ZIG_CO_ZFLAGS="--debug-log z_lower" ZIG_CO_RUN_ROOT=work/log/passd-audit \
    ./work/run-tests.sh
# 单文件探针（在 work/tmp/passd/ 下）：../../../zig build-exe <probe>.zig -femit-bin=<out>
# 看真实 AIR（含降级后体、容器分布）：<zig> build-exe <src>.zig --verbose-air >air.log
```

## 探针原件（本机 `work/tmp/passd/`，**未提交**，公司机需按此重建）

`work/tmp/` 是 scratch（gitignore）⇒ 换机后只有报告与本档。两个关键形状：

**R3-20（`probe-none-ctx.zig` / 对照 `probe-none-ctl.zig`，差别只有 `init`）**

```zig
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
    pub fn init(self: *@This()) void { _ = self; }   // ← 删掉这行即成对照
};
z_fn child() u32 {
    var big: [4_294_967_270]u8 = undefined;          // 帧越过 32 位分配尺寸检查 ⇒ spawn skip
    big[0] = 0;                                      // 必须有写入，否则 Sema 报 unused var
    _ = @yield();
    return big[0];
}
z_fn driver() u32 {
    const r = @spawn(std.heap.page_allocator, child, .{}) catch return 3;
    _ = r;
    return 1;
}
pub fn main() !void { /* gpa + @spawn(driver) + while yielded @resume */ }
```

**R3-23（`probe-switch-continue.zig` / plain 对照 `probe-switch-continue-ctl.zig` / 助手版 `…-helper.zig`）**

```zig
const E = enum { a, b, c };
z_fn machine(n: u32) u32 {                 // plain 版把 z_fn 换成 fn ⇒ rc=0
    var acc: u32 = n;
    sw: switch (@as(E, .a)) {
        .a => { acc +%= 1; continue :sw .b; },
        .b => { acc +%= 2; continue :sw .c; },
        .c => {},
    }
    _ = @yield();
    return acc;
}
```

**R3-21 计时形状**：`probe-zbulk-N.zig` = N 个逐 k 比较的 `if (x == k) { … }`；`probe-cap-N.zig` = N 个共用
`const c = x == 0;` 的 `if (c) { unreachable; }`；对照 `probe-{pbulk,cap-…-plain}.zig`；
日志 `timeline400.txt` 是 `--debug-log z_lower` 加时间戳的相位夹逼。

## 关键文件锚点（当前树）

- `work/zig-src/src/z_lower.zig`（7930 行）：`slot:1798`（`.toIndex()` 在 `:1799`）、`visitStationArgs:1934`、
  `visit` 的 z_call 臂 `:2100-2104` / z_spawn 臂 `:2105-2120`、`assertLowered:2365`（`max_bodies:2383`）、
  `assertChildren:2431`、`appendZSwitchBr:4223`、参数改写 decline `:7577`、alloc 改写 decline `:7636`、
  `verifyEmittedBody:6674`（调用点 `:7887`）、`z_task` 就地改写 `:7029-7035`。
- `work/zig-src/src/Zcu/PerThread.zig`：hook `z_lower.zLowerFnBody` `:3038`、清表 defer `:3043-3045`。
- `work/zig-src/src/Air.zig`：`Ref.toIndex` `:1173-1176`、`.@"z_call"` doc `:918-923`、`ZSpawn` `:1327-1341`。
- `work/zig-src/src/Sema.zig`：`zirZTaskTy:7658`、z_call 尾字写入 `:7841`/`:8182`、`switch_dispatch` 创建 `:13723`。
- `work/zig-src/lib/std/zig/AstGen.zig`：switch continue 门 `:2311`、`try_ptr` 选择 `:6135`。
- `work/tools/check-walk-lockstep.py`：`ACK_ABSTAIN:98-106`（含 `switch_dispatch` 的有意 abstain）。
- `docs/review-report.md`：Pass D 节（81 行，R3-20/22/23/21 + 观察 + 追加证据 + 构造电池 + 覆盖事实）。
- 本机 scratch 待清：`work/tmp/passd/*`（约 60 个文件：探针、日志、`timeline400.txt`）、
  `work/log/passd-audit-sub/`、`work/log/passd-audit-all/`。

## 建议回读顺序（公司机快速上手）

1. `docs/review-report.md` 的 Pass D 节（本轮全部结论）。
2. 本档 §本轮发现 + §关键机理 + §待裁决。
3. `git log --oneline 9dbd40b6..HEAD`（本轮 12 个提交：pull 批 3 + Pass C 3 + Pass D 6）。
