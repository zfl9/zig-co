# 2026-10-19 傍晚交接 —— 审定批次收口 · D15① 收口 · D40 全清（drain 收集 ＋ 伪指令写回）

> 接续点：`36192961`（**源码水线**）——本档自身提交是 `1c008f29`，只含文档，指纹不变（doc-only 改动不进 stamp）。
> 与 `origin/master` 同步 ✓ · 工作树干净 ✓ · 构建指纹 `043ffdf3…`（stamp 与当前源码一致 ✓）。
> 本档覆盖 10-19 **全天**。前半段（U17–U24 精读收尾、Batch A/B 处置、审计/诊断三笔、数据模型/防御三批、D13、D31）
> 的每一笔都已落在 `docs/review-zlower.md` 的发现条目下（日期行）；本档第一节给导航，第二节 B 段（D15① → D40 两半）
> 是交接前最后三段，写细。

---

## 一、水线（当前）

- **构建指纹**：`043ffdf38e8f60e0e7b607cd4dca6cbcd0bbaf3c434b9e1ab4b9bf8894006fda`（短号 `043ffdf3`）
  - 读法：`cat work/zig-src/build/stage3/.source-stamp`；生成/核实：`(source work/tools/source-stamp.sh; zig_co_source_fingerprint work/zig-src)`
    （内容指纹、`LC_ALL=C`、只看 `work/zig-src` 的 `src/` ＋ `lib/std/` ＋ `build.zig` 下的 `*.zig`）。
  - 回家机第一步：`./work/build.sh`（增量 ~4 分钟）→ 核指纹与上串一致；**不一致就别信这里的读数**，先重跑水线三件套。
- **最后一次水线读数**（指纹 `043ffdf3`，全部退出码 0）：
  - 正向 **544/544** ✓（`./work/run-tests.sh`；含本轮转正的 5 个 drain 用例）
  - reject **63/63 ＋ 16 门全过** ✓（`./work/run-reject.sh`）：
    - 注解 `cases=63 annotations=64 matched=64 uncovered=0 mismatch=0 noann=0 nofile=0`
    - pseudo residue `OK (no backend backstop fired)` · 守卫覆盖 `guards=30 covered=25 gaps=0 allowlisted=5`
    - 借出审计 `0 findings (58 impure scopes)` · 术语锚点 `83 searched=5 stale=0`
    - 投递梯子 `value-block stack=1 frame=1 slots=2` / `yield direct=5 frame=2 slots=7`
    - 分派形状 a/b/job/yield_leaf `switch=1 indirectbr=0 blockaddress=0` · 载体可达 `demote: loop_carried=9`
    - 操作数审计 `coverage: 902 instruction(s) over 6 pin(s)`
    - air data lockstep `tags=222 narrow=35 overrides=35 cited=8 arms=195`
    - walk lockstep `tags=222 visit=218 live=222 extra_rows=34 abstain=4`
  - 单测 **64/64** ✓（`./work/run-unit.sh`）；perf 探针 **8/8** ✓（`./work/run-probe.sh -j8 perf-`）
- **相对 10-18 水线（`919f54d9`）只有两处读数移动**，都能指名到提交：
  - walk lockstep `extra_rows` **33 → 34**：D15① 把 `.z_spawn` 交回 `extra()` 并登记 `ZSpawn` 行。
  - 借出审计 `impure scopes`：`919f54d9` 时 58 →（Batch B 删死码）57 → **本轮 D40 第二半 58**（新增的追加者 `writeDrainBody`）。
    已用 `git show <rev>:work/zig-src/src/z_lower.zig` ＋ `audit-borrows.py` 逐提交实测复核（57 @ `211d500b`、58 @ `8c2a7a64`）。

## 二、本轮落地

### A. 同日更早（导航，不重复记账）

| 段 | 内容 | 提交 |
| --- | --- | --- |
| 精读收尾 U17–U24 | 每单元"读完即记账即推"；覆盖表 24/24 | `09847030` … `462544fe`、`08cc6263` |
| 探针 staging | drain 盲区 2 例（`05b531ee`）· 零宽 switch 操作数 ＋ 声明序对照（`1a64a499`） | 同上 |
| U20 尾账 | 入口分派 case 体对 D6 的答复 | `9df1b350` |
| Batch A（注释/文案，零行为） | 13 处注释订正 · `oracle` 退役 · `harness` 退役（含运行期串 `SUITE-ACCOUNTING-ERROR`） | `12bdd494` → `89dd344c` → `d9000e81` |
| Batch B（确定的代码清理） | `dropFrameKeys` 加锁 · `ZSnapshot.capture` 局部化＋`errdefer` · 死码删除 · 布尔化 · 工具改名 · 3 个脚本的 doc-path 引用清理 | `66008c48` → `ead3aeba` → `19d18505` |
| 审计/诊断三笔 | `verifyBody` 走 `assertChildren`（D6）· `planAudit` 具名 reason（D32）· per-site cont_label（D34）· drive 拒绝具名日志（D19） | `59b3cfa4` ＋ `2d452429` |
| 数据模型/防御三批 | D36(a) ptypes 只存用户前缀 · D10(a) 只做门不写回 · D20 `CondArm` 窄枚举 · D22 spawn callee 守卫 · D27 单遍 replace-found · D30(b) 标记数组前置检查 · D35(b) loop 体尾必须 `repeat` · D15③ 注释 · D13② 只读走 `RefReader` · D31 `golden`→baseline 全族改名 | `5dc240d2` → `10a219c6`（含台账各一笔） |

### B. 交接前三段（细）

**① D15① —— `.z_spawn` 解码搬进 `extra()` ＋ 门加行**（`ecc1bc43` 源码 / `43274485` 台账）
- `visit` 的 `.z_spawn` 臂缩成一句转发（`walker.extra(tag, payload, ctx)`）；解码进 `extra()`，读 `Air.ZSpawn` 声明的
  **五个 Ref 槽**，写成**字面**偏移 0..4（循环变量偏移会被门当成尾随约定）。
- 门加 `ZSpawn` 行：`({"z_spawn"}, {0,1,2,3,4}, None, "extra")`，门**自己**从 `Air.zig` 推期望集再比对 ⇒ 行与声明互相钉住。
- 零行为变化：成功编译里不可能遇到活的 `z_spawn`；`init_fn` 槽在三种只读 ctx 下都答 `ok=true/found=false`。
  尾随 init 实参仍不走（扩展在任何 plan 走查前把它们拷进新 `.call` 表；被拒 spawn 响亮失败），理由写在臂注释。
- 门 docstring 的 Boundary 段由"现状例外"改写为**规则**。**D15 至此全清**（③ 注释 ＋ ① 机制）。

**② D40 第一半 —— 收集改按 survey 体枚举**（`211d500b` 源码 / `d545e206` 测试 / `034c269f` 台账）
- `collectBodyTagged` 枚举 `survey.bodies`（含 drain），成员经 `surveyBodyRef`/`surveyBodyMembers` 读；
  删除手写递归 `collectBodyTaggedIn` 与随之变死的 `bodyOf`（容器布局知识归 `walkBody` 一份）。
  `.z_task` 原地改写与 `loop_switch_insts` 帧槽收集共用它，结果仍按索引排序。
- 读数**逐字相同**（除下列两形状由 REJECT 转 PASS），无布局漂移。
- 探针转正：`drain-labeled-switch`、`drain-task-query` → `tests/`，并补**取消臂可观测断言**（全局计数器）：
  drain 里的带标签 switch 必须走完两臂（操作数经帧槽回写）；drain 里的 `@task().canceling` 必须指名该 drain 的任务。

**③ D40 第二半 —— drain 内伪指令搜索 ＋ 写回**（`8c2a7a64` 源码 / `59503495` 测试 / `0ff8f928` 台账 / `36192961` 更正）
- 机制：伪指令站点是经**容器载荷**回写的，drain 没有容器——成员地址在 `zcu.z_drain_ranges`。
- 搜索：`findUnskipped`／`locatePseudoBody` 在主 body 树之后扫本函数的 drain（持 `comp.mutex` 读，成员是本分析自己的
  `air_extra` ⇒ 无需拷贝）；直属成员记 `PseudoLoc{ .arm = .drain_body, .drain_site = site }`，容器内嵌套仍走原递归。
  `PseudoLoc` 加 `drain_site`，新增 `sameBody`（两个 drain 都无 owner 容器，身份靠 site）。
- 读：`ownerBodyOf` 的 drain 臂经 `drainRangeOf` 取该 site 的 range。
- 写：`writeBodyAt` 的 drain 臂经 `writeDrainBody` 把替换体 **append-only** 写进 `air_extra`，同一把锁下重指 site 表项
  （旧成员留作孤儿，与容器体重写一致）。
- 回滚：`ZSnapshot` 增 `drains`，捕获/还原本函数的 drain 表项（**AIR 先还原、表项后还原**——表项指向的正是刚还原的
  `air_extra`）；`copyFuncDrains` 成为该表唯一读取者（`Survey.run` 也改用它 ⇒ 签发顺序与 `drain_body_base + i` 不变）。
- 自检：`verifyLoweredAir` 的根增加 drain（扩展会重写它，描述自洽的 tripwire 必须够得到）。
- 文案收束（原 D40(c)）：被拒的伪指令现在由扩展循环先记 `drive_shape`/`spawn_shape`，不再只落到 `emit_shape`。
- 探针转正：`drain-{spawn,resume,cancel}` → `tests/`，各带取消臂断言（drain 里 spawn 并驱动自己的子任务；
  resume 跨挂起点读任务局部变量并驱完子任务；cancel 后读到刚置起的标志）。

## 三、台账状态与待裁定

- **唯一记录处**：`docs/review-zlower.md`（覆盖表 24/24 · 发现 D1–D41 · 疑点 Q1–Q2 · 逐单元记录 · 各笔日期处置行）。
  `docs/review-report.md` 冻结为历史，**不再追加**。
- **本轮关闭**：**D15 全清**（③ ＋ ①）· **D40 全清**（(a) 两半 ＋ (c) 顺带）。
- **仍开**：
  - **Q1**：编译器自身不变量被违反时 decline vs `ice`/`gateFail` 不统一。D32 已落在 **decline ＋ 具名 reason** 一侧；
    若裁"响亮"，D32 那条要跟着挪（台账 D32 处置行已写明这一点）。
  - **Q2**：`resolveTerminalHook` 的签名校验完全依赖 Sema 旧结论（跨阶段假设）；等 spawn-meta 横切。
  - **tests 内 spec 节号 126 处**（D23 尾账，映射表已备）：用户 2026-10-19 裁"先记录、低优先级，后面再处理"。
  - 探针挂账：`tests-probe/` 仍有 D8 两例（comptime 剪枝）、D17 五例（switch 臂 drive/search 边界）、D41 两例
    （零宽 switch 操作数）、`zcall-child-declared-later.zig`（已验证的**反例对照**，promotion 候选）。
- **非代码挂账**（等用户发起）：scratch 清理（`work/tmp` 1.9G / `work/log` 5.0G，清单已给）· 发布五项继续封存。

## 四、下一步（建议顺序）

1. **D41（零宽 `loop_switch_br` 操作数 support）** —— 台账已定处置方向为 **support**，decline **不可行**：
   - 证据（在案）：`tests-probe/void-switch-operand.zig`（z_fn 形状，会终止）→ 编译**提交成功**后后端 panic
     （`codegen/llvm.zig:9991 airStore`，rc=134）；同形状放普通函数（`void-switch-plain.zig`）崩在 `llvm.zig:6631 airSwitchBr`；
     **原版 system Zig 0.15.2 同程序也崩（rc=139）** ⇒ 该形状上游本就致命，不是本 pass 引入。
     decline 会原样留下 `loop_switch_br` ⇒ 后端照样 panic，所以只能 support。
   - 方向：void 操作数**不开帧槽、不发头 store/load/compare**（void switch 没有 case 项，头只需落到 else 体），
     发射器把自己 `switch_br` 展平成 `z_condbr` 链；`switch_dispatch` 也不 store。具名零宽结果类型（`Result = struct{}`）
     实测可正常降级（rc=0）⇒ 问题只在 `void` 这个值本身。
   - 做法建议：先探针复现 + `--verbose-air`/gdb 钉住崩溃点，再动 7871-7879（开槽）与 6796/6872（两处 store），最后两例转正。
2. **D17（switch 臂搜索 ＋ 回写）**：`findUnskippedRec`/`locatePseudoRec` 不覆盖 switch case 体（`singleBodyWindow` 只管
   block/loop/dbg_inline_block；cond_br 单列）；两方向（支持 case 体 / 写成具名契约）待裁，五例探针在 `tests-probe/`。
3. Q1 裁定可顺带改 D32 的落点；tests spec 节号清扫只在用户点头后做。
4. 每次源码改动后固定三件套（＋探针）：`./work/build.sh` → `./work/run-tests.sh` → `./work/run-reject.sh` →
   `./work/run-unit.sh`（＋`./work/run-probe.sh -j8 perf-`）→ 记账 → 提交 → push。

## 五、关键文件锚点（当前树）

- **新增/改动的源码锚点**（都在 `work/zig-src/src/z_lower.zig`）：
  - `FuncDrain` ＋ `copyFuncDrains`（drain 表唯一读取者）· `ZSnapshot{ .drains }`（捕获/回滚）
  - `collectBodyTagged(sema, survey, want, …)`（survey 体枚举）＋ `surveyBodyRef`/`surveyBodyMembers`
  - `Arm = enum { body, then_body, else_body, drain_body }` · `PseudoLoc{ …, drain_site }` · `sameBody`
  - `drainRangeOf` · `writeDrainBody` · `ownerBodyOf`/`writeBodyAt` 的 drain 臂
  - `findUnskipped`／`locatePseudoBody` 的 drain 扫描段 · `verifyLoweredAir` 的 drain 根
  - `extra()` 的 `.z_spawn` 五槽臂（`visit` 只转发）
- **测试**：`tests/drain-{labeled-switch,task-query,spawn,resume,cancel}.zig`（前两支盯收集，后三支盯写回）
- **探针**：`tests-probe/README.md`（Graduated/Staged 分段即本轮账）· `void-switch-{operand,plain}.zig` ·
  `resume|spawn-in-{switch-arm,if-arm}.zig` · `resume-in-catch-body.zig` · `zcall-child-declared-later.zig` ·
  8 个 `perf-*` 计时探针（选择器 `./work/run-probe.sh -j8 perf-`）
- **门/工具**：`work/tools/check-walk-lockstep.py`（`EXTRA_TABLE` 新增 `ZSpawn` 行）· `audit-borrows.py` ·
  `check-operand-audit.py` · `check-carrier-reach.py` · `check-guard-coverage.sh` · `dead-decl-scan.py`（无参路径用法：`python3 work/tools/dead-decl-scan.py <file>`）
- **策略/规范**：`docs/zpass-final.md`（判据最高）· `docs/conventions.md`（术语/借用/§8 行话禁用）· `docs/review-zlower.md`

## 六、建议回读顺序（快速上手）

1. 本档第二、三、四节（10 分钟，恢复"三段落地 ＋ 两笔待做"的口径）。
2. `docs/review-zlower.md` 的 **D15 ① 处置行**、**D40 三行处置（部分/另一半点/更正）**、**D41 发现与处置候选**（15 分钟）。
3. `./work/build.sh` ＋ 核指纹 ⇒ 直接按第四节第 1 条开 D41（先探针复现，后动代码）。
