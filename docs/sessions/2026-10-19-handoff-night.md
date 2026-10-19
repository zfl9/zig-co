# 2026-10-19 深夜交接 —— D41 support · D38 · D17 support ＋ D8 裁定材料

> 接续点：`1ff5ae63`（**源码水线**）——本档自身提交只含文档，指纹不变（doc-only 改动不进 stamp；
> 动过的路径只有 `docs/`，而 stamp 只覆盖 `work/zig-src` 的 `src/` ＋ `lib/std/` ＋ `build.zig`）。
> 与 `origin/master` 同步 ✓ · 工作树干净 ✓ · 构建指纹 `4e8bb88e…`（stamp 与源码实测一致 ✓）。
> 本档覆盖 10-19 **深夜段**（`866ef440` 之后）：D41 / D38 / D17 三笔收口，外加 **D8 的裁定材料实测**
> （补丁已回退，只留结论）。白天的全程见 `2026-10-19-handoff-evening.md`。

---

## 一、水线（当前）

- **构建指纹**：`4e8bb88e249d767c9e6a1c03a341c502d95107d366e1a590313a9c4fd5b625a4`（短号 `4e8bb88e`）
  - 读法：`cat work/zig-src/build/stage3/.source-stamp`；生成/核实：`(source work/tools/source-stamp.sh; zig_co_source_fingerprint work/zig-src)`
    （内容指纹、`LC_ALL=C`、只看 `work/zig-src` 的 `src/` ＋ `lib/std/` ＋ `build.zig` 下的 `*.zig`）。
  - **回家机第一步**：`./work/build.sh`（增量 ~4 分钟）→ 核指纹与上串一致；不一致就别信本档读数，先重跑水线。
- **最后一次水线读数**（指纹 `4e8bb88e`，全部退出码 0）：
  - 正向 **548/548** ✓（`./work/run-tests.sh`；比白天 +4）
  - reject **63/63 ＋ 16 门全过** ✓（`./work/run-reject.sh`）：
    - 注解 `cases=63 annotations=64 matched=64 uncovered=0 mismatch=0 noann=0 nofile=0`
    - pseudo residue `OK (no backend backstop fired)` · 守卫覆盖 `guards=30 covered=25 gaps=0 allowlisted=5`
    - 借出审计 `0 findings (59 impure scopes)` · 术语锚点 `83 searched=5 stale=0`
    - 投递梯子 `value-block stack=1 frame=1 slots=2` / `yield direct=5 frame=2 slots=7`
    - 分派形状 a/b/job/yield_leaf `switch=1 indirectbr=0 blockaddress=0` · 载体可达 `demote: loop_carried=9`
    - 操作数审计 `coverage: 902 instruction(s) over 6 pin(s)`
    - air data lockstep `tags=222 narrow=35 overrides=35 cited=8 arms=195`
    - walk lockstep `tags=222 visit=218 live=222 extra_rows=34 abstain=4`
  - 单测 **64/64** ✓（`./work/run-unit.sh`）；perf 探针 **8/8** ✓（`./work/run-probe.sh -j8 perf-`）
- **相对白天水线（`043ffdf3`）只有两处读数移动**，都能指名到提交：
  - 正向 **544 → 548**：D41 转正 1 例（`tests/switch-continue-void-operand.zig`）＋ D17 转正 3 例
    （`tests/resume-in-switch-arm.zig`、`tests/spawn-in-switch-arm.zig`、`tests/resume-in-label-switch-arm.zig`）。
  - 借出审计 `impure scopes` **58 → 59**：D17 新增追加者 `writeSwitchBody`（重写 switch 载荷）。

## 二、本轮落地

### A. D41 —— 零宽 `loop_switch_br` 操作数（support；`afb3de26` 源码 / `de8b15b9` 测试 / `d2547292` 台账）

- 机制：零宽操作数（`switch (@as(void, {}))`，合法 Zig）**不再开帧槽**（`abiSize == 0` 跳过 `appendLocal` 与
  `loop_switch_slot.put`）⇒ 槽指针签发循环 `orelse continue` ⇒ 发射器头部臂无槽时**不发头 store、不发回载**，
  只落 head label；`switch_dispatch` 臂无槽时只发一条回跳分支。带 case 项/区间则具名 decline
  `body-walk-loop-switch-zero-width`（void 不可能产生，属防御分支）。非零宽形状原路未动。
- 证据：探针 `void-switch-operand` CRASH(rc=134) → PASS，转正并**加强**（`else` 体进三轮 ⇒ 回边丢了会返回 1 而非 3；
  实测 `done == 3`）；`void-switch-plain.zig` 留 staged 作**上游致命**对照（普通函数仍崩 `airSwitchBr`，原版 system Zig 同崩）。

### B. D38 —— `resolveIesUnion` 吞掉 intern 失败（`3dc3d379` 源码 / `a5edeb77` 台账）

- 签名 `?Type` → `std.mem.Allocator.Error!?Type`，`catch null` → `try`；两个调用点（`decodeStationSite` 与 `emitPlan`
  的 `ies-unresolved` 步）各加 `try` ⇒ OOM 不再被当成"推断错误集未收口"，与同族 `naturalPtrType` 一致；doc 合并为一段，
  写明 `null` 的唯一含义。未做故障注入（OOM 无法确定性触发，与 D32/D34 同口径）。

### C. D17 —— switch 臂里的伪指令（support；`494ecbb2` 源码 / `b8a0243f` 测试 / `1ff5ae63` 台账）

- **搜索**：`findUnskippedRec` 增 `.switch_br`/`.loop_switch_br` 臂（逐 case 体与 else 体递归）。
- **定位**：`locatePseudoRec` 同；`Arm` 增 `.case_body`/`.switch_else`、`PseudoLoc` 增 `case_idx`（`sameBody` 一并比较）。
- **读回**：新 `switchArmOf(sema, owner, case_idx?)` 是 switch 臂唯一读取处；`surveyBodyMembers` 改调它，`ownerBodyOf` 增两臂。
- **回写**：新 `writeSwitchBody` —— 载荷整段重建（hint 袋逐字复制、每 case 的 items/ranges/body、被改臂新长度、else 殿后），
  再重指 `pl_op`（`setPayload` 增 `.switch_br`/`.loop_switch_br` 两臂）。先 size → 保留 → **重取视图** → 写阶段全 `AssumeCapacity`。
- **D42（本轮新入账）**：`airViewOf` 返回的 `Air` 是**值拷贝**（extra 表 ptr+len），跨 `ensureUnusedCapacity` 保留会读到
  已释放缓冲（实测崩在 `CaseIterator` 的 `items_len` 越界）；具名局部救不了，只有**重取视图**能救。窗口规则写进了函数注释。
- 证据：两个形状探针 REJECT → PASS，三例加强转正（形状/取值/resume 轮数都可观测）；三个对照探针（`*-if-arm`、
  `resume-in-catch-body`）仍 staged。

### D. D8 裁定材料（**未落地**；临时补丁已回退，指纹复原 `4e8bb88e`）

**当前路径（选项 2 = 现状，实测）**：两探针都报
`z pass could not lower z_call: spawn_shape`（第一例钉在 `@spawn` 处 17:5，第二例钉在被认领者的声明处 17:1）。真实链路：

1. `zLowerFnBody` 日志 `is_z_fn=true … yield=0 call=0 spawn=0 resume=0 cancel=0 task=0` ⇒ 三条路由都不认领；
2. 收尾残余报告条件是 `residue != 0 and (!is_z_fn or !claimed)`，而 residue **正好 0** ⇒ 连报告都不进（静默）；
3. 失败从 spawn 侧炸出（`spawn skip: the child registered no frame type`）⇒ 调用者把第一个残余标签 `z_call` 报出来。

**选项 1 实测（临时补丁 `is_z_fn && 五个计数全 0` ⇒ 按 leaf 路认领；构建指纹 `0ed58431`，已 `git checkout` 回退）**：

| 观测 | 结果 |
| --- | --- |
| 两个 staged 探针 | **PASS 2/2** |
| `Result = u32` ＋ 只在剪枝分支里的 `@yield` | 编译通过、首驱即终态，**`done == 7`** |
| 同形状再加 `@task()` | `canceling == false` ⇒ `done == 7`（task 查询在被认领的零站点 body 里照常改写） |
| 同形状再加 `asm` | 编译通过、**运行得 3** ⇒ 发射器确实吃得下零站点 body |
| `run-reject.sh` | exit 0、**63/63 报文零位移**、16 闸全绿、`0 findings (59 impure scopes)` |
| `run-tests.sh` | **548/548** ⇒ 纯增量 |
| 被禁混用（yield+call） | 条件刻意不含它 ⇒ 前端拒绝照旧（`rej-mix-yield-zcall` 通过） |

**选项 1 的残留坑**：若 `emitPlan` 仍 decline，则回滚后 residue==0 ⇒ 依旧静默（与现状同源，非新增）。实测四种形状全部
降级成功、没能造出 decline。**兜底**（8 行）：收尾加 `is_z_fn && !claimed && residue == 0` ⇒ 在声明处按已记 decline 具名报错。

**选项 2（诚实地拒）**：只加上述兜底，报文改成"源码里的 z 元素被判掉后体内无挂起点"一类 ⇒ 诊断立刻正确，但仍拒一个
按 spec §0.2 合规的程序（"leaf：含 `@yield`"是**源码级**；"完全无 z 元素 → 编译错"也不成立——源码里就有 `@yield`）。

**选项 3（前端收紧）不可行**：闸在 `AstGen.zig:4637`（`z_fn_stack` 在生成 body 时打的词法标志），AstGen 不做常量求值 ⇒
"这个分支会被剪掉"只有 Sema 之后才知道。

**建议（待裁）**：**选项 1 ＋ 兜底**。复测用的 scratch 还在（gitignored）：`work/tmp/d8-{result,task,asm}.zig` 与
`work/tmp/d8cache-{a,b,c}`。

## 三、台账状态与待裁定

- **唯一记录处**：`docs/review-zlower.md`（覆盖表 24/24 · 发现 **D1–D42** · 疑点 Q1–Q2 · 逐单元记录 · 各笔日期处置行）。
  本轮新增：**D41 处置行**、**D38 处置行**、**D17 处置行**、**D42 新条目**。`docs/review-report.md` 冻结，不再追加。
- **仍开**：
  - **D8**：等你裁（**选项 1＋兜底**（推荐）／只选项 1／选项 2），材料见 §2.D 与台账 D8 条目。
  - **Q1**：不变量被违反时 decline vs `ice`/`gateFail` 不统一；D32 已落在 decline 侧，若裁"响亮"要跟着挪。
  - **Q2**：`resolveTerminalHook` 签名校验完全依赖 Sema 旧结论；等 spawn-meta 横切。
  - **D23 尾账**：`tests*/` 126 处 spec 节号（你已裁"先记录、低优先级"）。
  - **活文档两句**（与 D8 一起收）：`zpass-roadmap.md` 头部"无已知形状缺口"、`z-guide.md` §5"拒绝清单全部有钉子"。
    D17 已收，但 D8 未裁 ⇒ 现在改也仍不成立。
  - **探针挂账**：D8 两例（`zfn-pruned-yield{,-actor}.zig`）、三个对照（`resume-in-if-arm`/`spawn-in-if-arm`/
    `resume-in-catch-body`）、`void-switch-plain.zig`（上游致命对照，长期留）、`zcall-child-declared-later.zig`（promotion 候选）。
- **非代码挂账**（等用户发起）：scratch 清理（`work/tmp` 1.9G／`work/log` 5.0G，清单已给）· 发布五项继续封存。

## 四、下一步（建议顺序）

1. **D8 落地**：裁 → 加认领路（`zLowerFnBody` 路由一之后，条件 `is_z_fn && yield==0 && call==0 && spawn==0 &&
   resume==0 && cancel==0`，复用 `ZSnapshot`/`dropFrameKeys` 形状、置 `lowered_leaf`）＋ 收尾兜底（`claimed`/`residue`
   那两行旁）→ 两探针**加强**后转正（`Result = u32` 断言 `done == 7`；actor 形状保留"已被认领的 body 去 spawn 它"并**真驱动**）
   → 水线 → 探针 README 分段改 Graduated → 台账 D8 处置行 → 提交。
2. **活文档两句**：D8 落地后即可把 `zpass-roadmap.md` / `z-guide.md` 那两句改成真话（改完顺跑文档门）。
3. **Q1/Q2 裁定**（Q1 顺带挪 D32 落点）；D23 尾账只在点头后动。
4. 每次源码改动固定：`./work/build.sh` → `./work/run-tests.sh` → `./work/run-reject.sh` → `./work/run-unit.sh`
   （＋`./work/run-probe.sh -j8 perf-`）→ 记账 → 提交 → push；指纹变了就先核 stamp 再信读数。

## 五、关键文件锚点（当前树，`work/zig-src/src/z_lower.zig`）

- `setPayload`（385，现含 `.switch_br`/`.loop_switch_br` → `pl_op`）
- `switchArmOf`（1521，switch 臂唯一读取处，`case_idx = null` 读 else）
- `Arm`（3429）· `PseudoLoc{ …, case_idx }`（3430）· `sameBody`（3441）
- `findUnskippedRec`（3492，switch 臂下探）· `locatePseudoRec`（3574，带 `case_idx` 的落点）
- `writeSwitchBody`（3766，载荷整段重建）· `writeBodyAt`（3830，switch 臂派发）
- `resolveIesUnion`（7746，`Allocator.Error!?Type`）
- D41 现场：帧块零宽跳过（8223）＋ 头部臂（7131）与 `switch_dispatch` 臂（7210）的 `loop_switch_ptr` 有无两分支
- **D8 现场**：路由一条件（1340）· `claimed`/`residue` 收尾（1417/1418，兜底要落在这里）· 前端闸 `AstGen.zig:4637`
- 测试：`tests/switch-continue-void-operand.zig` · `tests/resume-in-switch-arm.zig` · `tests/spawn-in-switch-arm.zig` ·
  `tests/resume-in-label-switch-arm.zig`
- 探针：`tests-probe/README.md`（Graduated/Staged 分段即本轮账）· `void-switch-plain.zig` · 三个对照例 · D8 两例 ·
  8 个 `perf-*`（选择器 `./work/run-probe.sh -j8 perf-`）
- 门/工具：`work/tools/audit-borrows.py`（`impure scopes` 读数）· `check-walk-lockstep.py` · `check-guard-coverage.sh` ·
  `check-reject-annotations.sh` · `source-stamp.sh`
- 策略/规范：`docs/zpass-final.md`（判据最高）· `docs/conventions.md` · `docs/review-zlower.md`

## 六、建议回读顺序（快速上手）

1. 本档第一节（水线）＋ 第二节（三笔落地 ＋ D8 材料），约 10 分钟。
2. `docs/review-zlower.md` 的 **D41 / D38 / D17 处置行** 与 **D42 条目**（15 分钟）——特别是 D42 的"视图窗口"规则，
   下一个改容器载荷的人会再踩一次。
3. 直接按 §四 第 1 条开 D8：材料已全（含复测 scratch），只等一句裁定。
