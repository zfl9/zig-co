# 会话交接：P4-1 comp 循环内 z_call（2026-09-08 通宵场 → 公司接续）

> 基线：`89/31/0/0 (total=120)` 双零（crash/runfail 双零），HEAD=`13d45255`＋工作区未提交 1 文件（`arm_owned/arm_hints` 11 行，ast-check 已过，未 build）。
> P4 总规划见 `docs/sessions/2026-09-08-zpass-p4-plan.md`。本文件只讲 P4-1 当前仗。

## 1. 一句话状态

- P4-1 立柱探针 `comp-loop-nospill-min`（while 内单 `z_call`，无 var 跨挂起）仍 **REJECT**（`z_call marker reached codegen`）；
  门链（定位→解码→臂体门→frame 布局→var 帧化改写）已全线立柱且**零回归**，装配函数 `lowerCompLoop` 仍是**恒 false 骨架**——下一步就是把它写实，探针即转绿。
- 同组另两探针（`comp-loop-call-min` 有 var 跨挂起／`comp-whiletrue-min` while(true)）形已取证（见 §5），立柱转绿后按序增量。

## 2. 工作区现状（commit & push 已做，本文件落盘后还会再做一次）

- 已提交 9 个（`git log --oneline -9` 自查，`7e972d43 → 13d45255`）：
  门立柱→去死参→var 登记→frame 布局→prologue 派生→改写收敛→槽类型根治（pointee 值槽）→臂体门。
- 未提交：`work/zig-src/src/z_lower.zig` **11 行**（`ZLoopSite.arm_owned/arm_hints`＋定位快照＋deinit；`git diff` 自查，ast-check 已过，**未 build 未跑矩阵**）。
- 交接动作要求：写完本文档后 `commit & push`（见 §8）。

## 3. 关键 AIR 形（`comp-loop-nospill-min.comp`，`--verbose-air` 实证）

```
%0=arg(n) %1..3=隐藏参 %6=alloc(*u32) %7=store_safe(%6,0)   ← 顶层 alloc（var i）
%9=block{ %10=loop{ %11=block{ i<n?求值…; %29=cond_br(
    then:[dbg,%18=z_call(void),dbg*,load i,add 1,store i,br %11],  ← 挂起臂（pos=1）
    else:[br %9]) } %30=repeat(%10) } }                      ← 循环骨架
%31=ret_safe(void)
```

- 循环骨架＝`wrap block{loop{body_block{…cond}, repeat}}`，体块尾必为 `cond_br`，挂起臂恒 then。
- 挂起臂体＝`[dbg, z_call, dbg, dbg_empty, dbg, load, dbg, add_safe, store_safe, br]`（`arm_len=10, pos=1`）。
- `z_call` trailing 内层 `.call` 经 `ty_pl.payload+1` 取（sites 同款）；`child_r_ty=void`（立柱只接 void 子）。

## 4. 门链现状（`lowerCompPlant1b1` 内，全部零回归实证）

| 门 | 位置／函数 | 判定 |
|---|---|---|
| 循环定位 `zLoopSiteOf` | 文件域 fn（~274 行）：顶层透传＋单 block 包单 loop＋体块尾 cond＋then 单 z_call＋else 尾 br | 纯读零变异，失败→null 落旧路 |
| 主扫描分流 | `else` 分支内 `tg==.block` 先行定位，命中 `wrap` 即 `continue`（不进 sites） | 旧扫描至此必拒 block 非纯，故循环形恒至此 |
| marker 解码 | 门段（~2416 行）：sites 同款 inner/callee/args/ptypes/child_ty＋`ensureFuncBodyUpToDate`＋frame 查表 | void 子立柱；非 void→false |
| 臂体门 | 门段（~2480 行）：快照一致性（`arm.len/pos/marker`）＋臂内余项 discipline＋实参 prologue 支配（.arg／常量） | 他形→false |
| frame 布局 | `frame_ty` 块：`{pc,params..,var槽×N,child,carriers×3,spill..}`；`var_base=1+n_users`，`child_slot=var_base+var_slots` 全派生 | 旧路零槽零变异 |
| var 帧化改写 | params 取帧后：逐 alloc entry 派生 `struct_field_ptr`（`singleMutPtr(pointee)` 合成，leaf 1132 同款）＋walker 全 flat 替换；`!ok→false` | leaf `plant var 帧化`同构 |
| 快照携带 | `ZLoopSite{args,ptypes,alloc_defs,alloc_tys,arm_owned,arm_hints}` owned 全拷＋deinit | 防 extra 重分配悬空（F12） |

类型根治结论（leaf 三行号同构，钉死勿改）：frame 存**值槽**（pointee `T`，leaf 1092 `a_ty.toIntern()`）；
槽指针 `*T` 经 `singleMutPtr` 现场合成（leaf 1132）；alloc 指令 `Data.ty` 系 `*T` 整指针，禁直存（差一层间接）。

## 5. 另两探针形（立柱后增量序）

- `comp-loop-call-min`：同骨架，挂起臂同形；差异＝尾 `ret i`（`load i` 跨挂起→spill 登记＋尾收敛，P4-1 第二刀）。
- `comp-whiletrue-min`：`loop{block{早退 cond}, z_call, i+=1, repeat}`——挂起点**不在 cond 臂内而在 loop 体直系**，定位器现形（体块尾 cond 必备）会 null；第三刀再接（leaf `plant-loop-min` 同构：R 落 loop 体，条件重算天然）。

## 6. 下一步（公司接续，第一刀：`lowerCompLoop` 写实）

函数签名已冻（~1900 行，32 参全上游现成量：`t_arg/casted/base/u32/usize/zero/yielded/done/anyopaque/null/child_slot/max_child/ids/frame_ty` 等；恒 false 骨架）。
装配＝leaf 嵌套 splice 同构（`znest` 段 ~1265 行照抄结构，z_call 版）：

1. **快照臂体复用** `ls.arm_owned`（禁二次定位；`pos/arm_len` 会计校验）。
2. **现合成 R 段物料**（定义点落臂内先于使用点）：`setup`（子 pc=0＋args 存子帧，flat S 段 3300 行同构）→`R1 标`→重派生（child 槽→bitcast 子帧→cany）→`compChildCall`（task 用 `t_arg` 直引？见下 NOTE）→`cmp_eq(yielded)`→存 pc（主帧 `casted` field0）→`select(cmp→EXIT,CONT)+jump`→`CONT 标`。
3. **双置放**：`[臂头原码, setup, R1…CONT标, 臂尾原码(i+=1, br 回体块)]`；marker 原位替换，`.alloc` 跳过（帧化残留死指令，leaf 1325 同款）。
4. **回写整 cond 载荷**（`arm_hints` 保留，`writeBodyAt` 同款；旧体孤儿）。
5. **主路**：`z_main` 附 `wrap` 容器原样（骨架不动）＋尾 `ret→跳 DONE`＋双尾（leaf 同构）；`setMainBody`＋`frame_ty_of` 双 key 登记（旧路 3591 行同款）。
6. **walker 改写**：var 全换已做；R 区边（cond 求值链臂内重算天然支配，无跨挂起）＋尾 ret（void 无 store）皆无事——立柱形改写零动作，首绿后 call-min 再加 spill 边。

> NOTE（task 直引 vs carriers）：flat/5a 用 carriers 系因 SSA 不跨 cond；循环 R 落**同一臂内**（setup→R1 线性支配，无跨 cond），`t_arg/casted` 直引合法（leaf 臂内 splice 同款：`pc_ptr/casted` 臂内直用）。若首绿爆 `LivenessInvalid`，再退 carriers 不迟——先直引，爆了再说。

id 编号：`z_ns = sites+arms+1`（loop 占 1，已有 3088 行）；`R1=1, EXIT=N+1, DONE=N+2`（leaf 同构）；CONT＝直跳目标须进 `ids` 表（`appendZIndirectBr` 快照覆盖即合法，flat S_END 同款）。

## 7. 验证链（纪律：禁手拼 zig，一律 `work/*.sh`；edit→`git diff` 自审→ast-check→build→探针→全矩阵）

```bash
./zig ast-check work/zig-src/src/z_lower.zig
./work/build-fast.sh 2>&1 | tail -n 1
./work/run-probe.sh comp-loop-nospill-min 2>&1 | tail -n 4
./work/run-probe.sh comp-loop-call-min comp-whiletrue-min 2>&1 | tail -n 4
./work/run-probe.sh 2>&1 | tail -n 4   # 全矩阵 89+N/余/0/0，crash/runfail 双零
```

取证：`ZIG_CO_ZFLAGS="--verbose-air --debug-log z_lower" ./work/run-probe.sh <kw>`，读 `work/run/probe/zprobe_*/x_*.c.log`（Begin/End Function AIR）＋`work/log/run-probe-*.log`。
`/tmp` 禁用（`work/tmp` 替代）；有价值 case 放 `tests-probe/` 根（禁 `work/tmp`）。

## 8. 交接动作（本文件落盘后执行）

- [x] ast-check 已过（未提交 11 行）。
- [ ] `./work/build-fast.sh`（未提交含新字段，须重建）→ `./work/run-probe.sh` 全矩阵确认 89/31/0/0。
- [ ] `git add work/zig-src/src/z_lower.zig docs/sessions/2026-09-08-zpass-p4p1-handoff.md` → commit（例：`z-pass P4-1交接：arm_owned快照+下步lowerCompLoop装配协议（89/31/0/0）`）→ `push` 前 review（`git diff`＋本文件 §6 对照）。
- [ ] 公司首刀：§6 步骤二写实，`comp-loop-nospill-min` 转绿（90/30/0/0）即 commit；再 `call-min`（spill＋尾收敛）→ `whiletrue`（loop 体直挂）。

## 9. 风险备忘

- `zLoopSiteOf` 全函数 flat 扫 alloc（O(n) 常数小，门期零 append 安全；phase-2 会计再收紧）。
- `arm_hints` 已快照，回写须保留（`writeBodyAt` 同款，否则 hints 丢）。
- 循环形 `sites` 恒空：`segs/spill/zspill` 全空转；`max_child_ty` 取 `loop_site.child_ty`（2838 行已有三选一）；`is_flat_line` 为假（`sites==0`），循环分支须在 flat 前（已有 3602 行）。
- 通宵纪律延续：架构／方案选择记 `.md` 跳过（除非依赖）；其余直接执行；禁魔术值；根治禁补丁；port friendly。

## 10. 第一刀落盘实录（2026-09-08 公司场，`comp-loop-nospill-min` 转绿，90/30/0/0）

- 装配 `lowerCompLoop` 写实（恒 false 骨架删除）：新臂＝[臂头原码, setup（子 pc=0＋args 存子帧）, R1 标＋重派生＋`compChildCall`＋cmp＋主帧存 pc＋select(EXIT,CONT)+jump, CONT 标＋臂尾原码]；cond 载荷重建（旧 then 孤儿，hints 保留）；wrap 原样附后；尾跳 DONE＋双尾；`setMainBody`＋`frame_ty_of` 双 key 登记。编号 R1=1/EXIT=2/DONE=3/CONT=4（N+3 进 ids 表）。
- R 实参直用（门保 prologue 支配，flat 4a load-back 恒 no-op 故省）；setup 每轮重跑＝新子调用（旧子已 done，同一槽复用安全，手推闭环见会话记录）。
- 装配联调根治 5 则（皆门侧漏接，零回归）：
  1. 预定位命中后 wrap 分流被 `loop_site==null` 守卫跳过→落 early-exit-or-false：分流改预定位命中即 `continue`。
  2. 顶层 alloc 扫描拒：alloc 进 pre_code（死 replay；`dbg_var_ptr` pass2 附着不断）。
  3. dbg pass2 上条的另一面（先修 2 才暴露）：分段支配门把 var-alloc 源当跨段拒→帧化源豁免（改写全量替换＋fail-fast 兜底）。
  4. `max_child_ty` else 分支空 `arm_sites[1..]` 切片 panic→loop 路（双空）跳过 union 循环。
  5. 装配内缓存 `tags/datas/tmp_air` 切片跨 append 悬空（extraData crash）→F12 现取重写（`_ =` 误伤下函数注释一行已恢复）。
- arm 内 select＋indirectbr 首跑即过（leaf 脊柱同构，`.noret` mid-body 有先例；无新定律）。
- TEMP（`z-tmploop1` 系 8 处＋`gate-dump` 无残留）破案即删，已清零（`grep -c z-tmp == 0`）。
- 下刀：call-min（非 void R 尾收敛＋spill；门 `r_ty void-only`／支配门豁免外的值流）→whiletrue（else 臂挂起；门 `then_arm`）。

## 11. 第二刀落盘实录（2026-09-08 公司场，`comp-loop-call-min` 转绿，91/29/0/0）

- 非 void R 尾收敛：DONE 臂＝[单 var 槽重载（entry 派生同构，slot0）／常量直存 → store result_ptr → ret done]（flat 非 void 同构，R4）；void 路不动。门：load 形须单 var＋类型 match（尾线性无夹存），常量直通。签名加 `result_ptr: ?Ref`（prologue 预合成透传）。
- 联调根治 2 则：1. 定位器顶层 allow-list 无 `.load` → call-min 尾 `load i`（return i）在 wrap 扫描 `else→null`（nospill 尾无 load 故一直 HIT）：加 `.load`（主扫描收 pre_code＋支配门 spill 登记，下游全覆盖；死 spill 槽认账 4 字节）。2. 门内新取 `.load` Data 用错变体（ty_pl→ty_op，unreachable crash）。
- 取证教训：TEMP interior walk 复刻了定位器 15 步却全绿——因为复刻时绕过了真正的拒点（wrap 扫描），用自实现代替被测实现做对照是无效取证；以后 TEMP 断言必须打在被测代码内部（分级 log），而不是外部复刻。
