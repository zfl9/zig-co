# 会话交接：2026-09-20 凌晨（家里机器 → 公司机器接续 ✓）

> 上一棒（含细节全记录 ✓）：`docs/sessions/2026-09-19-switch-dispatch-plan.md`（§9–§12.5 ✓）。
> 本档不写自身提交哈希 ✗（见 `docs/conventions.md` 的文档纪律 ✓）：**本档提交 = `b992944a` 的后继提交** ✓。

## 0. 一页速览 ✓

* **HEAD（交接时）= `b992944a`** ✓，已推送 ✓（`origin` 仅 `master` ✓）；工作区**干净** ✓。
* **编译期指纹** = `0.15.2+ztask.c30aac30…` ✓（源码即 HEAD ✓，日志 `work/log/build-0920-000027.log` ✓）；
  版本串语义 = 上游 `0.15.2` + z-task 扩展 + **源戳**（`work/build.sh` 生成 ✓）。
* **本段四件事** ✓：
  1. **稠密序号 + `switch` 派发**（上一棒已落地 ✓，`295e3b89` / `8579abda` ✓）；
  2. **① pc 位宽自适应** ✓（`u8/u16/u32` ✓）⇒ 帧字节 **−532 B / −6.2%** ✓；
  3. **Route B：tuple 逐字段声明对齐** ✓ ⇒ **帧槽对齐链路闭环** ✓（局部/子帧的 `align(N)` 不再是“巧合通过”或“静默错位” ✗）；
  4. **清残留 + 两个新钉子 + 活账本刷新** ✓（`9899b7d4` / `23438b9b` / `56af0e92` / `b992944a` ✓）。
* **水线（全部在 HEAD 上实测 ✓）**：Debug **495/495** ✓、ReleaseFast **495/495** ✓、单测 **58/58** ✓、
  reject **42/42** + **七关** ✓、矩阵 **156/156** ✓ + metrics **Δ0** ✓、census **491 有帧 / 884 帧** ✓。
* **唯一待办 = 发布动作 A** ✓（tag / 产物 / 版本串说明 ✓，见 §5 ✓）；工程面**已收口** ✓。

## 1. 变更链（本段 ✓）

| 提交 | 内容 | 关键证据 |
|---|---|---|
| `295e3b89` + `8579abda` | 派发改 **稠密序号 + `switch_br`** ✓（pc 写点 4 条 → 1 条常量 store ✓）；文档 ×7 ✓ | 矩阵 `actor_insts` 14449 → **14109** ✓；模块 `blockaddress` 28 → 12 ✓、`indirectbr` 8 → 4 ✓；真 pass 输出下 4 actor 链折成 1 ✓、跳 actor 调用 0 ✓ |
| `8c149c3f` | `z_labeladdr` / `z_indirectbr` **全链路退役** ✓（19 文件 ✓ 净 −178 行 ✓） | 双模式 492/492 ✓ + 七关 ✓（指纹 `1dbaee87…` ✓） |
| `69948cd5` | **① pc 位宽** ✓ + **Route B 声明对齐** ✓（`InternPool` / `Type` / `codegen/llvm` / `z_lower` ✓）+ 两条 aligncast 显式 `align(4)` ✓ + 探针转正 ✓ | 帧字节 8604 → **8072** ✓；census `pc` 4.0 → **1.0 B/帧** ✓；Debug/ReleaseFast 493/493 ✓ |
| `9899b7d4` | 声明对齐改**下界语义** ✓（`max(声明值, 自然对齐)` ✓，原为替换 ✗）；`maxUnionTy` 删同尺寸比对齐的**残留** ✗；LLVM tuple 分支 `packed` 保底**死码** ⇒ 删 ✓ | 矩阵 **Δ0** ✓、census **逐组一致** ✓（纯提纯 ✓） |
| `23438b9b` | 新钉子 `tests/frame-align-child-mixed.zig` ✓（帧小但要 64 的子帧 ✓） | **反向验证敏感** ✓：中和 child 槽声明对齐 ⇒ FAIL ✓（实测 `%64 = 16` ✗） |
| `56af0e92` | 新钉子 `tests/frame-align-hostile-alloc.zig` ✓（敌意分配器 ✓）+ 卡记两条负面对照 ✓ | 反向验证 ✓：`alloc_align` 改 `task_align` ⇒ FAIL ✓（实测 `before=8` ✗）；另发现既存钉子 `tests/spawn-align-request.zig` 早已钉住该契约 ✓ |
| `b992944a` | 活账本刷新 ✓（roadmap §17.1 / §2 C1 / §17.2 / §17.5 ✓；open-issues §0.1 / §0.2 / §5.0 ✓；perf-baseline 计数 + 新行 ✓） | 见 §3 水线 ✓ |

## 2. 机制现状（一句话版 ✓）

* **帧版式** = `{pc, params, locals, spills, child}` ✓；**槽对齐** = `max(类型自然对齐, 声明对齐)` ✓
  （`Type.zig` 三处：`abiAlignmentInner` / `fieldAlignmentInner` / `structFieldOffset` ✓；后端 LLVM 走 `fieldAlignment` ✓
  —— 实测证明**后端那条路才是承重者** ✓）；声明通道只被 **locals（提升进帧的 alloc ✓）** 与 **child 槽** 使用 ✓。
* **对齐闭环三层** ✓：① Task 头是 comptime 造的 auto struct ✓；② 帧是 tuple，字段可带声明对齐 ✓
  （`TupleTypeInit.field_aligns` ✓，**默认关** ✓：不带对齐 ⇒ extra/key/hash **逐字节不变** ✓）；
  ③ child 槽挂**最严子帧对齐** ✓（`step=child-type-align` decline 已退役 ✓）。
* **帧基址兑现 = 分配请求 + 偏移** ✓：`alloc_align = @max(task_align, frame_align)` ✓ + `frame_off = alignForward(task_size, frame_align)` ✓
  —— 两者**都必需** ✓（偏移只保证“是倍数” ✗，基址仍须分配器兑现 ✓，已实测证明 ✓）。
* **pc 语义** = 稠密序号 ✓（0 = 入口 ✓，k+1 = `site_rank` ✓），入口 = `switch_br` ✓，default = `unreachable` ✓。
* **`z_fn` 形状铁律**（本段新增钉子就是按它设计的 ✓）：`z_fn` 必含 `z_call` 或 `@yield` ✓；
  **不可混用** ✓（⇒ `z_call` 链底部必是 yield 叶子 ✓）。

## 3. 水线与复现命令 ✓（照抄即可 ✓）

| 项 | 结果 | 命令 / 日志 |
|---|---|---|
| build | ✓ `0.15.2+ztask.c30aac30…` | `./work/build.sh` ✓（`build-0920-000027.log` ✓） |
| Debug 全量 | **495/495** ✓ | `./work/run-tests.sh` ✓（`run-tests-0920-002605` ✓） |
| ReleaseFast 全量 | **495/495** ✓ | `ZIG_CO_ZFLAGS="-OReleaseFast" ./work/run-tests.sh` ✓（`run-tests-0920-001713` ✓） |
| 单测 | **58/58** ✓ | `./work/run-unit.sh` ✓（`run-unit-0920-002344` ✓） |
| reject + 七关 | **42/42** rc=0 ✓ | `./work/run-reject.sh` ✓ |
| 矩阵 + metrics | **156/156** ✓，`frame_bytes` 8072 ✓ / `actor_insts` 14109 ✓ / `actor_blocks` 4201 ✓ | `python3 work/tools/gen-shape-matrix.py metrics` ✓（`run-gen-0919-224543` ✓） |
| census | 491 例有帧 / **884 帧** ✓、均帧 **15.3** ✓、`pc` 1.0（8.4% ✓）/ `params` 3.0 / `locals` 4.0 / `spills` 1.2 / `child` 2.8 ✓ | `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh` ✓ ⇒ `python3 work/tools/frame-bytes-census.py <logdir>` ✓ |

## 4. 公司机器接续清单 ✓（按顺序 ✓）

1. **同步仓库** ✓（`git log --oneline -3` 应见 `b992944a` ✓；`work/log/**`、`work/tmp/**`、`tests-gen/**` 均 gitignore ✓，
   `tests-gen/` 用 `python3 work/tools/gen-shape-matrix.py gen` 重建 ✓）。
2. **发布动作 A** ✓ — 三项口径见 §5 ✓，**需要用户拍板** ✗（在别处也要问 ✓）。
3. **本机复验水线** ✓（§3 命令 ✓）；改过 `work/zig-src/**` 时**必跑单测** ✓（`conventions.md` §1.7 ✓）。
4. （可选 ✓）`docs/zpass-port-checklist.md` 的“上游改动面”补本段新增：
   `src/InternPool.zig`（tuple 对齐 extra/key/hash ✓）、`src/Type.zig`（三处 tuple 版式 ✓）、
   `src/codegen/llvm.zig`（tuple 聚合走 `fieldAlignment` ✓）⇒ 移植时这三处属**新增**、需逐 hunk 核 **零删除** ✓。
5. （可选，phase-2 ✗）性能专题：`@yield`/`z_call` 的**内联**面（派发已去掉 `indirectbr`/`blockaddress` ⇒ 内联不再被 LLVM 硬性拒绝 ✓，
   **但“帧槽提升进寄存器/分配消除”仍未被观察到** ✗ —— 这是新的可测方向 ✓）。

## 5. 发布清单（A）✓ —— 只差用户拍三项

1. **tag 名** ✓：`0.15.2` ✓（编译期串 = `0.15.2+ztask.<源戳>` ✓）。
2. **是否发布构建产物** ✗（`build/stage3/bin/zig`，≈75 MB ✓）。
3. **版本串说明口径** ✗（README / `docs/z-guide.md` 里怎么写这个 `+ztask.<sha>` ✓）。

**建议序列** ✓：账本已刷新 ✓ ⇒ 冻结 ✓ ⇒ 打 tag（附 `docs/zpass-final.md` / `docs/z-guide.md` / `docs/zpass-perf-baseline.md` ✓）
⇒ 决定产物 ✓ ⇒ 记录 tag 哈希 ✓。

## 6. 未决 / 诚实边界 ✗

* **“零拒绝”是语料测得** ✓（495 例 + 156 形状 ✓ + dogfood 一例 `tests/dogfood-task-pool-deadline.zig` ✓），
  对任意合法程序**无证明** ✗（与 roadmap §17.5 同性质 ✓）。
* **性能收益口径** = 帧字节 ✓；**寄存器/分配**两档已实测证伪 ✗（不要把“阶梯”讲成寄存器收益 ✗）。
* `docs/zpass-open-issues.md` 内仍存**历史里程碑行**（483/485/488 例 ✓）—— 那是**时点证据** ✓，按惯例保留 ✗ 勿据此判断当前水位 ✓。
* `docs/zpass-port-checklist.md` 未含本段上游改动面 ✓（§4 第 4 条 ✓）。

## 7. 阅读顺序（新会话上手 ✓）

1. `docs/zpass-final.md`（**spec，最高判据** ✓）
2. `docs/zpass-roadmap.md` §17（离出厂还差多少 ✓）
3. `docs/sessions/2026-09-19-switch-dispatch-plan.md`（本段主施工图 + §12.5 全记录 ✓）
4. `docs/zpass-perf-baseline.md`（数字口径与历史 ✓）
5. `docs/conventions.md` + `docs/agent-discipline.md`（纪律 ✓）
6. `docs/z-guide.md`（用户向指南 ✓）

## 8. 本仓纪律速查 ✓（别踩的雷 ✗）

* 所有源码 / 注释 / 日志 / 提交 = **英文** ✓；`docs/` = 中文 ✓（`zpass-policy.md` 英文 ✓）。
* 编辑后三连 ✓：`git diff` 自审 → `./zig ast-check <单文件> && echo "AST OK"` ✓ → `./work/build.sh` ✓（无参数 ✓）。
* **一次 bash 只做一种任务** ✓（build / run / ast-check / git / 文件操作不串联 ✗）；禁 `> /dev/null` 掩盖 rc ✗。
* 禁 `/tmp` ✗（用 `work/tmp` / `work/log` ✓）；行宽 ≤110 ✓；禁 `@constCast` ✗；阶段标记/魔法值禁入 ✓。
* 测试即规约 ✓：**不得**为了通过而改测试期望 ✗（改“测试钉住之物”须用户确认产品决定或先论证测试陈旧 ✓）。
* 钉 tripwire 必须**实测会响** ✓（本段两个新钉子都做了反向对照 ✓）。
* 文档**不得写自身提交哈希** ✓（要写就拆后继提交 ✓）。
* 不手造 zig 命令行 ✗（走 `./work/run*.sh` ✓）；宽过滤只在改 `work/zig-src/**` 收口/里程碑时用全量 ✓。
