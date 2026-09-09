# 交接（2026-09-09 晨，家 → 公司，HEAD=`6818577a`）

## 基线（本场结束）
- **矩阵 99/21/0/0 total=120，Debug/ReleaseFast 双模式全同**（`run-probe-0909-074216.log`
  为 ReleaseFast 轮；Debug 轮 `run-probe-0909-073912.log`）。
- 分支 `z-pass`；HEAD=`6818577a`；工作区已推干净（push 见本文档末）。
- stage3：`0.15.2+ztask.2ccc6c9e9`（llvm_only；`./zig` symlink 即它）。
- **里程碑：P4-2 容器族全收官**（nested-block/while-cond/switch-yield/try-yield）。
  至此 P4-1（循环）/P4-2（容器）/P4-5（普通 call＋早退族）全收官；剩余真缺口 8 项
  ＝P4-3 值流 4 刀＋P4-4 难形 4 刀；恒红 13 项不变（rej-* 10＋defer-suspend×2＋
  panic-parity）。8 刀全绿后矩阵 **107/13/0/0**（历史关账口径 104/13 恒红版的
  差额 3 项待回查 `2026-09-08-zpass-p4-plan.md §4` 论证口径）。

## 本场 commit 链（z-pass，老 → 新，全部 09-09 凌晨～晨产出）
| hash | 内容 | 矩阵 |
|---|---|---|
| `f04af32f` | P4-2 首刀：bnd-nested-block 转绿——**孤儿引用过滤**（zReachableSet） | 96/24 |
| `7824bfcc` | docs §7.40 | |
| `6588cd66` | docs §7.41（while-cond 设计） | |
| `69e5d199` | bnd-while-cond 转绿——loop cond 位消费站装配（双站化） | 97/23 |
| `bf1e29c2` | docs §7.42 | |
| `2ccc6c9e` | docs §7.43（switch 容器设计） | |
| `ae1001c6` | bnd-switch-yield 转绿——comp switch 容器臂站 | 98/22 |
| `dcb8a942` | docs §7.44 | |
| `702bdfb8` | docs §7.45（try-yield catch 容器设计） | |
| `3154f088` | bnd-try-yield 转绿——catch 容器原样发射＋结果帧化（**P4-2 收官**） | 99/21 |
| `d26e931e` + `6818577a` | docs §7.46＋ReleaseFast 双模式对齐确认 | 99/21 双同 |

设计图/机制逐刀详见 `2026-09-05-zpass-step1.md §7.40–§7.46`。

## P4-2 四刀机制速查（供 P4-3/P4-4 复用）

### ① bnd-nested-block（96/24）——孤儿引用过滤（地基修复）
- **根因**：Sema 内联 label 块（`break :blk 值`）后扁平 AIR 残留**孤儿 br**
  （不在 main_body/任何体列表但仍在 flat），其 operand 引用段 def；全 flat 门扫描
  把孤儿当真实用点 → `outside` → 误拒。诊断 signature：`diag: seg-gate outside
  src=<段def> user=<孤儿br> tag=br`。
- **根治**：`zReachableSet`（z_lower.zig:2287，文件域 helper，复用 `zAssertKids`
  DFS；覆盖 block/cond/loop/try/dbg_inline/switch 臂）＋四处全 flat 门扫描过滤
  （`if (!reach_set.contains(user)) continue;`，在 user==zd/src/zm/ainst 跳过之后）：
  分段支配门（~4625 区）/marker 用点门/param 用点预验/z_task 门。remap 期全 flat
  **不动**（覆盖安全冗余）。**语义修正：真实用点＝可达体成员；孤儿指令引用不计数。**

### ② bnd-while-cond（97/23）——loop cond 位消费站
- 形：wrap→loop{cond 块（每轮 `z_call(bool) more`＋cond_br 直用 marker 结果）＋
  then=[z_call bump＋br 回 cond 块]}——**每轮双挂起**（cond 站+体站交替）。
- 改动：ZLoopSite 扩 cond 字段；zLoopSiteOf 臂形分支识别 cond 站；cond 块载荷重建
  （setup→R_cond 标→重派生→call→cmp→存 pc→z_condbr(EXIT,CONT_c)→bool load→
  cond_br operand 改写）；编号双站化（z_ns=2，R_cond=1/R_body=2）；cond res 槽入
  frame（spill_base 恒位）。
- **排障**：cond 站与体站子帧可异型（more 有局部 var 槽 vs bump 无）→ 删"同型门"
  改走 `zMaxUnionTy`（child 槽 max union）；尾收敛三形泛化（常量／单 var 槽 load
  ／interned ptr 全局 load——无顶层 var 时卡此门即原 REJECT 主因之一）。

### ③ bnd-switch-yield（98/22）——comp switch 容器臂站
- 形：main_body=[透传, 单 block{switch_br}, 块后尾码（load g＋ret）]；三臂各=
  [dbg, 恰一 z_call, br 带 void 值出容器]。
- 机制：`zSwitchSiteOf`（z_lower.zig:637，定位器：容器前只容透传、容器后容
  load/ret/dbg；**臂扫须排除尾 br**——只扫 arm[0..len-1]）；`zSwitchRewriteAll`
  （:833，全臂重建 flat 铺平）；`lowerCompSwitch`（:2984，switch_br 骨架原位保留，
  臂体站段 splice 同 loop 同构；编号 z_ns=臂数 N，R_臂=1..N，EXIT/DONE=N+1/N+2，
  CONT=N+3+i；块后尾码原样发射＋ret remap=[store result_ptr?, z_br DONE]）。
- **关键修 ①（4b use-before-def 根治）**：switch 形 pre_code **不收集**（容器后尾码
  统一尾处理发射）——若进 pre_code 会被 4b pre spill 存（label0 后）先行引用 →
  `zassert: dangling operand ref %21`（use-before-def）。loop 形无害（pre_code 经
  emitSegFlow 先行发射）；switch 因尾码后置必须整类跳过收集。
- **关键修 ②**：臂尾 br operand 重写 `.void_value`（原=marker void 值，marker
  过滤后 dangling）。
- **关键修 ③**：三处 DFS（zReachableSet/zAssertLowered/zAssertEmitOrder）补
  switch 臂展开（zAssertKids 定长 [2] 槽装不下多臂）。
- 门位置：loop 门后、总空门前（~4590 区总空门 `sites==0 and arm==0 and loop==null
  and switch==null` 前）；互斥+ret_inst 存在+swop 为 .arg/常量+逐臂 void 子门。

### ④ bnd-try-yield（99/21）——catch 容器原样发射＋结果帧化（最小刀，零新装配）
- 形：main_body=[透传, block{u32 结果}, dbg_var_val(%6), z_call, load g, add(%6,g),
  ret]；容器体=[普通 fallible call, is_non_err, cond_br{then:[unwrap payload,
  br 带值], else:[err trace 写链＋unwrap_errunion_err, br 带值]}]——**catch 无挂起**。
- 机制：`zCatchOf`（z_lower.zig:2418，识别器纯读零变异：体白名单＋恰一 call/
  is_non_err＋cond_br operand 直判 is_non_err(call)＋双臂 br 带值目标=容器＋else 臂
  须见 unwrap_errunion_err）→ 主扫描 block 分支认领→**占位 pre_code**；cond 收集器
  跳过（站后位也放行，early 判定前 continue）。
- **零装配改动**：容器 R0 原样发射（emitSegFlow 非 erets 原样 append；块内原生
  cond_br 双臂自成 LLVM BB）；容器结果（block 值）作普通 pre 值——分段支配门
  （user=add later→4b 登记；user=inner call pre 哨兵放行）＋实参源门（%6∈pre_code
  →4d 登记）＋S_END 段 4b 取（remap）＋4b pre 存（store 槽, 块值——LLVM phi 位
  在容器后可用）全复用。
- **经验**：容器结果帧化不需 phi——block 值引用与普通 pre 值同构，4b/4d 登记
  统一覆盖；**识别（门）比发射（机制）重要**。

## 架构关键认知（本场沉淀，P4-3/4 必守）
1. **孤儿引用过滤**：所有全 flat 门扫描须经 reach_set 过滤（真实用点=可达体成员）。
2. **pre 区 4b 陷阱**：容器后尾码若进 pre_code → 4b pre spill 存 use-before-def
   （switch 教训）；容器（catch 形）占位 pre_code 则安全（原样发射先行）。
3. **LLVM 支配**：resume 可跳过 pre 及任一段头 → pre/段 def 跨挂起 use 必须走帧
   （4b/4d），任何 SSA 直连皆断；cond_br 双臂自成 LLVM BB；z_condbr 平铺终结 BB
   致后续无 BB——原生 cond_br 判路。
4. **RefWalker 语义**：覆 .@"z_call" 只访 extra[pay+1]（inner call ref）——用户实参
   归 inner `.call` extra 所有；站点实参帧化走 sites.args 直改（4d），不走 RefWalker。
5. **容器发射三选一**：cond 容器原位 splice（值走 frame）／早退容器溶解（emitSegFlow
   展开，then=[res_store?+z_br DONE] else=[z_br CONT]）／catch 容器原样＋结果帧化；
   switch 骨架原位＋臂 splice。容器族已闭环。

## 剩余 8 缺口 spec（下一刀手册，按 plan 顺序 P4-3 → P4-4）
P4-3 值流（中频，先做）：
- **bnd-errdefer-fired**（最简立柱）：errdefer 真实触发（error 返回路径）＋z_call
  共存，体内无 suspend。期望：fail=false→1；fail=true→error.Boom＋g==5001。探针注释：
  keep-body 后 PASS（errdefer 在错误路径执行——注意 errdefer 通常由 Sema 展开为
  errdefer 容器/错误码判路，先取证 AIR 形）。
- **bnd-errunion-ret**：z_fn 返回 error union（try＋错误返回路径）——Sema 侧已一次
  通过（无拒），拒点只在 pass 整函数 TODO；keep-body 后 PASS（错误返回走 ret 改写
  done 路——与早退容器 then=[ret 常量] 同构，注意 err union 的 ret payload 是错误值
  而非 done payload，ResultType 校验已过）。
- **bnd-addr-local**：&var 指针实参跨 suspend 读写（promotion 活例）。期望 16
  （x 走 promotion——leaf 侧 `plant-nested-alloc` 经验：alloc 提升到帧+指针实参
  remap；comp 侧 param 指针取帧？先取证）。
- **bnd-slice-derive**：局部数组派生 slice 跨 suspend 经指针读写。期望 14（buf
  promotion——聚合 alloc 帧化，比 addr-local 多 slice 头尾字段）。
P4-4 难形（低频，收官战）：
- **bnd-loop-yield**：while 内 z_call＋计数器/累加器跨段（n=3 → 6）——P4-1 已绿
  同类？卡点待取证（注释称 loop＋var-alloc 跨块——可能已是 loop 快道覆盖外的
  var 形态）。
- **bnd-while-capture**：while (opt)|v| 捕获＋体内变异 opt＋z_call（→140）。
- **bnd-for-yield**：for 迭代内 z_call＋累加器（→10）——for 的 AIR 形先取证。
- **bnd-event-loop**：while(true)＋switch(@yield()) 三重组合（leaf 形！）——leaf
  loop/switch 已通，卡三重组合门（→12）。

## 未开线程（按推荐序）
1. **P4-3 值流四刀**（errdefer-fired 立柱 → errunion-ret → addr-local → slice-derive）。
2. **P4-4 难形四刀**（loop-yield → while-capture → for-yield → event-loop）。
3. **关账**：8 刀全绿 → 矩阵 107/13/0/0 → 双模式对齐 → 回查 plan §4 关账口径
   （104/13 恒红版 vs 107/13 差额 3 项论证转 A）→ phase-2 入口（IR 指令会计验收＋
   spill/promote 收紧）。
4. **已绿路径统一重构**（低优先，防回归风险）：old P3-2 early-exit（arg 谓词 select
   路径）与溶解（erets）互补并存，统一重构（删 select 机）留容器族收敛后一次清理。

## 续跑手册
- `git pull`（z-pass）→ `./zig version` 应 `0.15.2+ztask.2ccc6c9e9`（或更新）。
- 改完码：`git diff` 自审 → `./zig ast-check <file>` → `./work/build-fast.sh | tail -n4`
  → `./work/run-probe.sh | tail -n3`（build/run 分开调用；禁止 python 改源文件，
  一律 edit tool）。
- 取证：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-probe.sh <keyword>`（AIR 用
  `--verbose-air`）；分探针 c.log 在 `work/run/probe/zprobe_*/`；**禁直调
  `zig build-exe`**（纪律）。
- ReleaseFast 双模式：`ZIG_CO_ZFLAGS="-O ReleaseFast" ./work/run-probe.sh` 全矩阵
  （每次行为改动后与 Debug 对齐）。
- 纪律档：`docs/agent-discipline.md`；总进度：`docs/progress.md` 顶部会话续接点；
  P4 计划：`docs/sessions/2026-09-08-zpass-p4-plan.md`（§1 状态表随刀更新）；
  机制细节：`2026-09-05-zpass-step1.md §7.40–§7.46`。
- 锚点：z_lower.zig（8342 行）——zLoopSiteOf:376 / zSwitchSiteOf:637 /
  zSwitchRewriteAll:833 / zMaxUnionTy:2138 / zReachableSet:2287 / zEarlyRetOf:2349 /
  zCatchOf:2418 / emitSegFlow:2500 / lowerCompLoop:2591 / lowerCompSwitch:2984 /
  lowerCompLoopBodyFast:3167 / lowerCompPlant1b1（comp 主装配）:3586 /
  zAssertKids:6966 / lowerCompositor:6655；cond 收集器 ~3900 区；站点实参源门 :4614；
  分段支配门 :4676；marker 用点门 :4770；comp param 用点预验 :4874；
  frame 布局 ~4910 区（spill 槽自动计）；4d setup-spill ~5750 区；S_END 4b 取 ~6090 区。
- work/tmp 已空；探针 120 项在 `tests-probe/`（README 有分拣纪律）。
