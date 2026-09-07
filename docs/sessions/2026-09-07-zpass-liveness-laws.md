# z-pass Liveness 定律与发射陷阱（2026-09-07，D-flat 实证沉淀）

> 目的：把 P0 根治过程中**机制级确认**的结论钉死，避免后人重推、重踩。
> 背景：`lowerCompPlant1b1`（`work/zig-src/src/z_lower.zig`）D-flat；
> 取证链见 `docs/sessions/2026-09-06-zpass-comp-1b-plan.md §7`。

## 一、Liveness 三定律（verify 源码级确认，禁止绕行）

设 `cond_br`，以 `Air/Liveness.zig:analyzeInstCondBr` 与 `Air/Liveness/Verify.zig`
（cond verify）为真值来源。

1. **else 从空集分析**。`analyzeInstCondBr` 对 else 臂用 `live_set.move()` 置空后
   倒排（`else_deaths` 即空集起步的死亡表）。推论：else 臂内**一切 use 都发生在
   “已死”状态下**。
2. **else 死亡最后应用**。verify 回放顺序：clone live → 应用 then 死亡 → 重放
   then → 恢复 → 应用 else 死亡 → 重放 else。then 的死亡先应用后恢复（无害），
   else 的死亡最后应用（致命）：臂后存活值若在 else 内出现即被杀。
3. **空集起步的 use 必记 tomb**。`fetchPut null → tomb`（`operandDies` 路径）；
   forward 重放（`verifyMatchingLiveness`）会提前杀值：
   `%%88: dead operand %%2 reused` 双 tomb 实锤（`%2` frame_arg 在 S2-dup 的
   `bitcast` 复用时已死）。

**合取推论（P0 原始 `different deaths across branches` 同源）：**
post-live 值永不可出现在 else 臂（mirror 杀）**且**永不可只在 else 臂使用
（tomb 杀）。精准毒判据（2026-09-07 午 5c 实证收紧：1b3  station 嵌套 cond
`comp-nv-child-min.compB` 全程绿）：毒的是**块级 mirror 语境下的不对称臂**
（R_sel 外层 block／臂内发散终结），不是 cond 本体——顶层直线脊柱嵌套 cond
（station  spine，各臂自闭包＋值全帧载）暂绿。但新发射仍一律 flat（D-flat
优先，零例外）；旧 sites 脊柱嵌套 cond 保留为回归危险区（动前重验，禁想当然
推广）。

## 二、Flat 发射原则（leaf 同构）

- leaf（`lowerLeaf`）全 flat，故从无此病：**compositor 发射必须与 leaf 同构**
  （直线脊柱＋`z_label` 站点＋`z_indirectbr` 跳转，零 cond）。
- SSA 不跨段：跨段值走帧槽（carriers），段内全新鲜派生；发散点后只许
  `select` 路由，不许任何 use 落在“臂”里（没有臂）。
- keep-alive（幂等复存）是 cond 时代的税：flat 下删除，不许回潮。
  若未来某形疑似需要 keep-alive，先重读本定律——99% 是形状错了，不是 liveness 错了。

## 三、AIR extra 切片卫生铁律

- `@ptrCast(slice)` / `@ptrCast(slice.items)`：**slice 本体，禁 `&`**。
  `&slice` 取的是 fat-pointer 头地址，写进 extra 的是 `{ptr_lo, 0, len, 0}` 垃圾
  （`z-tmp4 raw={8,6,0,...}` 血案：R1-else len 6 被写成未初始化内存）。
- `&[_]Air.Inst.Index{...}`：数组字面量**必须 `&`**（这是正确用法，与上条区分）。
- 新 `appendXxx` 封装若涉及 extra 写 body，必须先过 `z-tmp4` 式审计
  （`extra_len_before/add/bodies` 三点打印）再删 TEMP（已删，不许回潮）。

## 四、Liveness forensics 工具链（固定打法，不许手造）

- `--verbose-air`（看改写后 AIR）＋`--debug-log liveness`（看 walk）；
  走 `work/run-probe.sh` 传 `ZIG_CO_ZFLAGS`，禁手造 zig 命令（ast-check 除外）。
- 症状→抓手对照表：
  - `different deaths across branches` ⟹ 臂不对称（某臂发散终结）；
  - `dead operand X reused` ⟹ tomb（空集 use 或 forward 提前杀）；
  - `killed again` ⟹ 双插／双存同一 slot；
  - `TODO z_call marker reached codegen` ⟹ L2 未覆盖形（非 liveness 问题，别修错方向）。

## 五、已钉死的形状结论（勿重议）

- `pc:u32` 相对偏移（`base+pc`），caller 只写整数 `0`，零分支零哨兵；
- actor 三参 ABI `(task, frame, result)`＋caller-store；
- Sema 零改动（收窄点在 LLVM `iterateParamTypes`）；
- dispatch 全 actor 内物化（`blockaddress` 首 label，D 编号全 `z_ns` 相对派生）。
- 挂起存 pc 根须主帧（`casted`，禁子帧 `ctp_rk`——field0 是子 pc，写错帧主 pc 恒 0）；
  每挂起点新鲜派生 pc 字段（臂内自闭包；prologue 共享仅直线嵌套臂可用，5c 下孤儿）。
