# docs 文档索引

> 状态标注：**活** = 持续维护、以它为准；**归档** = 历史记录/完成态，仅考古用。
> 术语统一：**task** = 可调度实体（z_fn 树 root 帧）；**frame** = 单个 z_fn 的帧结构体。

## 活文档（docs/ 根）

| 文档 | 内容 |
|---|---|
| `progress.md` ★ | **实施日志（最权威）**：全部阶段、坑（1-46）、机制细节、测试矩阵、提交链 |
| `conventions.md` ★ | **工作规范（强制）**：文件收纳（禁 /tmp）、脚本自治、断言纪律、日志取证、提交纪律 |
| `build-guide.md` | 环境搭建与构建指南（`work/build.sh` 单入口：全量/增量自动判定） |
| `zpass-glossary.md` | z-pass 术语表（域划分／结构概念／帧值流／R 系词汇） |
| `zpass-policy.md` | z-pass 拒因政策（`false`/`.rejected`/`todo`/`assert*`/`gateFail` 何时用）＋返回约定＋fail-fast 原语与构建模式 |
| `zpass-marker-lifecycle.md` | z-pass marker 五态状态机＋排障速查＋加新形状检查单 |
| `unified-frame-and-lowering.md` ★ | **架构指令（长期）**：comp/leaf 的 Frame 与 lowering 强制统一（`z_lower.zig` 内不再区分，仅 AstGen 禁 mix）；`z_call` 结果＝普通 local ⇒ 交付机制整套删除；S0′/S1′ 阶段顺序与影响清单 |
| `uniform-lowering-study.md` ★ | **研究（长期）**：降层错误与形状组合爆炸（D9 根因）；LLVM/GCC/Rust/zig-0.10.1 四实现对照、其他设计问题清单、分阶段重构建议 |
| `zlower-architecture-review.md` ★ | **审查（长期）**：`z_lower.zig` 结构实测（三套发射器并行、判定与改写同体、无 IR/verifier/度量）；优化四选项与建议路线 |
| `discussions/` | 讨论/设计/实施记录（现行参考，30 篇，按 `YYYY-MM-DD-主题`）：`2026-08-13-history-verification, syntax-porting-map` / `2026-08-14-step3-plan` / `2026-08-15-impl-grammar-rework` / `2026-08-16-impl-grammar-g3-g5` / `2026-08-17-gap-analysis-ztask, ztask-realignment` / `2026-08-18-architecture-rethink, mechanism-reload` / `2026-08-25-m1-frame-task-rework` / `2026-08-26-tests-fail-classification` / `2026-08-30-alloc-free-cross-ra, nested-generic-ra2, nested-generic-fix-v84` / `2026-08-31-backend-slim-v86, design-generic-comptime, review-tests-r1/r2/r3/r5` / `2026-09-01-review-tests-coverage` / **`2026-09-13-container-admission-frontier`（容器准入面＝D 家族施工图）** / **`2026-09-14-d1-mixing-route`（D1 决策材料：混用放宽的实测边界与选项）** / **`2026-09-14-container-interior-station`（容器内站位＝D 本体草案：17 例实测坐标、A/B/C 选项对比与 C1–C5 切片）** / **`2026-09-14-shape-matrix-baseline`（形状矩阵 Option 4：156 例组合覆盖 + 基线度量，两例 ICE 与类型维度盲区取证）**／**`2026-09-14-flat-cfg-spike`（Flat-CFG 发射器 spike：侦察 + 首个硬发现＝帧布局层形状耦合，路线重排为先抽层后发射）** |
| `sessions/` | 会话交接(按日归档,`YYYY-MM-DD-时段-主题`):`2026-08-23-night` / `2026-08-25-bugfix, f5-spill` / `2026-08-26-morning/evening` ~ `2026-08-31-evening` / `2026-09-04`~`2026-09-08` 系(z-pass 各阶段)/`2026-09-09-handoff-morning`(P4-2 收官)/`2026-09-10-handoff-evening`(**phase-1 关账**,主线交接)+`2026-09-10-phase1-closeout`(关账口径回查+恒红归档)+`2026-09-10-english-translation-handoff`(英文翻译专项交接)/`2026-09-11-port-diff-audit`（port 友好性审计）＋`2026-09-11-handoff-evening`（B2/B3 根治＋版本串改造，主线交接）／**`2026-09-13-handoff-morning`（深夜自主推进：G7 panic parity 修复＋G4 定性＋G2 分拣，tests 352 / reject 27 / bug 88）**／**`2026-09-13-handoff-evening`（臂路每路径结果投递：D-1a 入库＋D-1b WIP＋切片②搁置，tests 374 / reject 37 / bug 76）**／**`2026-09-14-d1-mix-migration`（D1 混用迁移：32 例转正／30 例转形状队列，tests 407 / reject 37 / bug 43）**／**`2026-09-14-handoff-evening`（主线交接：纯派生准入入库＋降层错误研究 D9 待拍板，tests 421 / reject 37 / bug 30）**／**`2026-09-15-overnight-s0-frame-layout`（S0 帧布局收敛：`FrameLayout` 构造器＋三处构造点合一，`getTupleType` 仅剩 1 处；tests 423 双模式＋矩阵与基线逐格一致）** ／**`2026-09-15-evening-leaf-emitter`（统一发射器 leaf 半边：L1 形状＋L2 跨挂起 spill＋leaf 路由开启，矩阵 76→94、tests 424、bug 30；**回家交接**）** ／**`2026-09-16-handoff-morning`（早间交接：发射端 verifier 落地＋站/容器结果“值化”，矩阵 149/7→**156/0**、tests **424/424**、reject 37/37、probe 1、bug 30（28 reject＋1 runfail）；含 `wip-drain-*` 分支状态与下一步接力卡）** ／**`2026-09-16-handoff-evening`（**flat decline 普查归零**：emits 778→**790**、verifier 回滚 5→**0**、decline **0**；tests **451/451** Debug＋ReleaseFast、矩阵 156/156、reject 37/37+`gaps=0`+audit 0、bug 5、probe 0；含诊断方法论、失败实验台账与 L2d 拆旧路径入口）** ／**`2026-09-16-overnight-bug-clear`（**通宵清池接力卡**：目标=清空 `tests-bug/` 剩余 3 例（`nested-spawn-two-level` G5 主攻／`zfn-loop-spawn-pool` 需放宽 AstGen must-contain 门＋标注待否决心法／`cancel-defer-unwind` G6）；含铁律、锚点、环境速查与交班要求；基线 tests **456/456**、矩阵 156、reject 37+`gaps=0`+audit 0、池子 3）** ／**`2026-09-17-handoff-morning`（**换机交接（家→公司）**：通宵清池结果 **3→1**（`labeled-block-break-zcall`／`nested-spawn-two-level`／`zfn-loop-spawn-pool` 转正；仅剩 G6 `cancel-defer-unwind`）＋**两个真 bug**（`flatCfgLowerTries` 陈旧 AIR 视图 R5（仅 ReleaseFast 现形，附 `check-air-view-liveness.py`）；三处深度上限 8/8/32 对齐到 64）＋G6 精确 AIR 证据与 item 18 新线索（`loadZirCacheBody` 按 tag 查 `data_tags` 重建 union 标记）＋换机接续命令单；水线 tests **458/458** 双模式、矩阵 156、reject 37+`gaps=0`+audit 0、probe 空、池子 1）** ／**`2026-09-17-cancel-drain-namespace-scan-crash`（**cancel-drain 命名空间扫描崩溃：只加两个惰性 ZIR tag 即全量崩（公司机）**：按 §4.4 照抄两 tag ⇒ 热/冷缓存均崩 ✗；且 tag 本就在枚举末尾 ✗ ⇒ **陈旧缓存假说与序号位移假说双双排除** ✗✗，最小触发面 = “纯 tag 成员增量即崩”（附崩溃栈 `getDeclaration:5147 ← scanDecl ← buildRt`、可复现步骤、下一批探针）；后续又用 `--full` 否证**构建侧**缓存 ✗；实验改动已全部回退，基线指纹 `4adf645e…`）** |
| `patches/` | 补丁备份（2 个）：`2026-08-30-backup-x86-codegen-e4e5`（E4/E5 自研后端根治备份） / `2026-08-26-wip-v66.5-snapshot-guard`（快照守卫 WIP） |

## 归档（docs/archive/）

| 文档 | 归档原因 |
|---|---|
| `2026-08-13-design.md` | 早期设计（z_yield 关键字/帧方法 resume 语法），已被语法重构 + 计算 goto 推翻 |
| `2026-08-13-execution-model.md` | 早期执行模型（拒绝计算 goto 用 switch 分发），被 G1/G3/G5 计算 goto 重构推翻 |
| `2026-08-14-home-wsl2-handoff.md` | 环境交接备忘（完成态） |
| `2026-08-16-workflow-optimization.md` | 构建/测试循环优化（llvmgen 时代，已过时，完成态） |
| `2026-08-16-compiler-perf.md` | 编译器性能实验（LLVM-gen vs native，完成态） |

## 参考材料（ref/，非文档）

- `ref/llvm/`：LLVM 协程文档与 01-06 号 IR 原型（备选路线验证记录，已在 ref/llvm 提交 5dcb9060）
- `ref/rust/`：Rust 协程布局参考（coroutine_drop/layout，V66.5 快照守卫）
- `ref/zig-0.10.1/`、`ref/zig-history/`、`ref/gcc/`：历史源码考古材料
