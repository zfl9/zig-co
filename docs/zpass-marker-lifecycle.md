# marker 生命周期（挂载→识别→改写→装配→残留）

> 地位：review #9 的纯文档交付；五阶段状态机，阶段间以后置断言衔接。
> 术语：site＝识别记录，station＝运行期槽位（见 glossary）。

## 1. 挂载 mount（Sema 发射）

Sema 在分析期把 `z_yield`／`z_call`／`z_resume`／`z_cancel`／`z_spawn` 等标记指令
发进 AIR（改写对象，`wantMarkTag` 判定）。标记自带载荷（callee／args／类型），
只被 z-pass lowering 消费。

## 2. 识别 recognize（survey 纯读）

`CfgSurvey` 建 body 归属树＋挂起点表；`zLoopSiteOf`／`zSwitchSiteOf`／
`zEarlyRetOf`／`zEarlyExitOf`／`zCatchOf` 等识别器产出 site 记录（`PlantSurvey`）。
铁律：本阶段零 sema 写（已验证 7 识别器无变异调用；view 逐调用重建，禁跨 append
持有）。门控（shape／arg-source／use-point）在改写开始前全部跑完。

## 3. 改写 rewrite（RefWalker 定点替换）

`RefWalker`（find 定位→replace 改写）把标记改写成 resume 脚手架；失败形状在门控
处已 `.rejected`，此处只处理已承认形状。铁律：门控通过前零变异；`todo`
软标记旁路改写（write-only，见 #20）。

## 4. 装配 assemble（plant 发射终态 AIR）

> ⚠️ **本节已退役（2026-09-16 ✓）**：flat CFG 发射器现为**唯一**下降道路 ✓，下述三个 plant 函数已随
> 旧路径删除 ✗ ⇒ 本节仅作**历史记录** ✓（现行装配 = `FlatCfgEmitter`／`flatCfgEmitPlan` ✓）。
> 档中用词（`DONE`／`EXIT` ✓）为**当时写法** ✓；现行两名 = `done`／`yield` ✓（终标签 `done_id`／`yield_id` ✓）。

`plantFrontAssemble`／`plantFlatSegments`／`plantElseTail` 经 `LowerWriter`
append-only 发射：setup／resume 段、dispatch 表、DONE／EXIT 双尾、R 编号。
铁律：只增不改（append 族收口，字段错位推进构造期）。

## 5. 残留 residue（assertLowered 验收）

`assertLowered` 断言无标记残留（dangling／residual 诊断，fail-fast）。
任何残留＝改写漏洞，响亮失败，绝不带病落盘。

## 阶段跃迁守卫

mount→recognize：非法形状在识别门直接 `.rejected`（零变异前拒）。
recognize→rewrite：全部门控绿灯后才允许第一次写。
rewrite→assemble：skeleton 保留＋arm 段外收集（switch／loop 各走各段）。
assemble→residue：残留检查是 pass 的最后一行防线，不可跳过。

## 6. 排障速查（2026-09-10 补）

| 症状 | 含义 | 先查什么 |
|---|---|---|
| `TODO (LLVM): z_* marker reached codegen (z_lower NYI)` | 管线未接管或识别失败 → 残留态 | `zLowerFnBody` 的 marker 计数日志（分流依据）；再有就是识别器为何 null |
| `zassert: residual marker {tag} %N` | 阶段 5 抓到残留 | 哪条路径漏了 rewrite／splice；该 marker 的 body 归属 |
| `zassert: dangling/out-of-order use at {tag} %N` | 引用完整性／发射序失败 | 跨挂起 def 是否漏登 crossing（本项目最常见的根因） |
| `LLVM ERROR: Instruction does not dominate all uses!` | 同上，但**自检漏网**（更严重，编译器崩溃） | 用点分类是否用了 body 树**局部位置**；顶层投影（`outerTopPos`）会把两层嵌套错误归为同层 |
| 编译期 crash（自检未拦住） | 自检覆盖不到的边界 | **先补探针**（`tests-probe/`，非 ignore 目录）复现，再修根因——不许凭猜测下刀 |

实测教训（`§7.53`）：跨挂起用点分类有两支——“yield 返回值”支与“普通 def”支。
`§7.52` 修了前者，后者被当作“已知缺口（fail-safe）”放过，结果它是 **LLVM verify 崩溃**。
**“已知缺口”必须立刻写成探针**，否则标签会掩盖严重度。（`§7.52`／`§7.53` 用同一
`suspendBodyPos` 收口。）

## 7. 加新形状检查单（2026-09-10 补）

1. 新形状的 marker 走哪条管线？（纯读／comp／driver 的分流规则要更新吗）
2. 识别器加在哪个 `*Of`？（阶段 2：只读、零变异，门控在 rewrite 前跑完）
3. 装配在哪里 splice？（阶段 3：`spliceAtLoc`／`writeBodyAt`；改写点之后**禁** `return false`，
   改用 `gateFail`——门已保证）
4. 新形状会不会漏 marker？（阶段 5 的 `assertEmitOrder` 会抓，跑全矩阵验证）
5. 升落级分界：容量不足 → `todo`／返 false；自有输出不变量 → `assert*`；门排除的不可能 → `gateFail`
   （四者分界详见 `zpass-policy.md`）。
6. 新探针放 `tests-probe/`（**非 gitignore 目录**），并同步写期望值与手算值。

## 8. 可靠性围栏（与矩阵的关系）

任何分支改动必须跑 **Debug + ReleaseFast 双模式**全矩阵，且两份 reject 集逐字一致；
单模式验过就合批曾导致过回归（`review §13.16 🔴`）——Release 轮是合批硬门。
