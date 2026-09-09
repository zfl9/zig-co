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
处已 `.rejected`，此处只处理已承认形状。铁律：门控通过前零变异；`zTodo`
软标记旁路改写（write-only，见 #20）。

## 4. 装配 assemble（plant 发射终态 AIR）

`plantFrontAssemble`／`plantFlatSegments`／`plantElseTail` 经 `LowerWriter`
append-only 发射：setup／resume 段、dispatch 表、DONE／EXIT 双尾、R 编号。
铁律：只增不改（append 族收口，字段错位推进构造期）。

## 5. 残留 residue（zAssertLowered 验收）

`zAssertLowered` 断言无标记残留（dangling／residual 诊断，fail-fast）。
任何残留＝改写漏洞，响亮失败，绝不带病落盘。

## 阶段跃迁守卫

mount→recognize：非法形状在识别门直接 `.rejected`（零变异前拒）。
recognize→rewrite：全部门控绿灯后才允许第一次写。
rewrite→assemble：skeleton 保留＋arm 段外收集（switch／loop 各走各段）。
assemble→residue：残留检查是 pass 的最后一行防线，不可跳过。
