# 交接文档 · 2026-08-28 晚（修复轮 Day 1 收官）

> 接续 `docs/handoff-20260828-morning.md`（V73 WIP）。本日完成：探针收官两批
> （第五/六波）→ 集中修复轮两刀（V74-1/V74-2）。**在账 31 → 16，双矩阵
> 251/251 双后端全绿**。HEAD=`7058a5ac`，已推送。
>
> 回家后目标：**继续消除剩余 16 个 bug**。本文档含全部线索/技巧/坑。

---

## 0. 快速上手（回家第一件事）

```bash
cd /root/zig-co
git log --oneline -5          # 确认 HEAD=7058a5ac
./work/build-fast.sh          # 增量构建（改 Sema.zig ≈5min）
./work/run-all.sh -j8         # x86_64 矩阵
./work/run-all.sh --llvm -j8  # llvm 矩阵（机制改动必须双矩阵全量）
```

- 矩阵现状：**tests/ 239 + tests-fail 12 = 251 全绿**；tests-bug/ 16 个复现文件（不进矩阵）
- 验证某个 tests-bug：`cp tests-bug/xxx.zig tests-probe/ && ./work/run-probe.sh xxx`（四态分拣 PASS/REJECT/CRASH/RUNFAIL），**跑完 `rm tests-probe/*.zig`**（probe 目录保持空，README 保留）
- 修好后转正：`mv tests-probe/xxx.zig tests/ && git rm tests-bug/xxx.zig`（**注意 git rm 静默失败陷阱，见 §7**）

---

## 1. 今日战果（两刀）

### 刀 1（V74-1，`94f65c5b`）：重放重算错值家族——6 例根治

**根因**：V67 快照提升只认 `validate_const → load/elem/field → alloc` 链；
bin_op 形态（`const v = x * 2`）链下潜失败 → 不入表 → 重放期按**槽引用重算**
（x 被写 5 → 5*2=10），守卫也放行（只认 load/transform 形态）→ 静默错值。

**修复（Sema.zig 三端）**：
- **scan 端**：链下潜 else 分支识别算术/移位/位/比较表达式根
  （`zirIsBinExprTag`），`zSnapOperandTy`/`zSnapLeafTy` 递归叶子推类型
  （alloc→alloc_tys、elem、field、as/shift、常量 `.int/.int_big/.float/.str/
  .enum_literal` 跳过、嵌套算术递归；非常量叶子类型不一致 → 不入表）；
  cmp 恒 bool；shift 结果类型 = lhs 类型
- **重放端**：`zReplaySnapshotRead` tag 判定扩 bin_op 家族
- **守卫端**：`zDependentSnapshotDirty` 加 bin_op 分支（`zAirMemReadDirty`
  递归 AIR 操作数树找内存读，根 stack_local/被写槽 → 脏拒绝——**推不出
  类型的形态优雅拒绝兜底，绝不静默重算**）

**转正 6**：neg-arith（94→42）、replay-expr-u32/elem-expr/cmp/shift、
replay-load-chain（崩→2）。

### 刀 2（V74-2/V74-2b，`f5dadde0`/`7058a5ac`）：SYM-ZERO 根治 + 参数槽——9 例清账

**普适修复 ①（错误交付）**：`zMayFailCrossSegmentUse` 创建 err_msg 后
**既不 put failed_analysis 也不 sema.err**——消息泄漏 → 编译 rc=0 + 坏二
进制 → link 层 `NAV ... assigned symbol but not allocated` 次生崩。改走
`failWithOwnedErrorMsg(block, err_msg)`——**拒绝从此可见**。这一个修复让
p06/p10/p12 三个 reached-unreachable（实为同一根因）直接变成清晰拒绝。

**普适修复 ②（symtab 健壮性）**：`ZigObject.zig` updateSymtabSize 空名
local symbol 由 `assert(name.len>0)` 改 `continue`（分析失败 nav 的 atom
已分配但名字未注册——跳过 symtab 输出）。**无门控 SYM-ZERO 打印顺带删除**。

**根治 ③（参数槽快照登记）**：用户参数类型**不在 block.params**（那里只有
ABI 隐式 task/frame 两参），**param inst 也不在 body 而在 `fn_info.param_body`**，
类型在 param inst 的 extra type body（形态 `[type_insts..., break_inline]`，
取 break 的 `.@"break".operand` ref → `zSnapDestTy`）。登记进 alloc_tys +
链下潜/`zSnapLeafTy` 加 `.param` 分支 → **slice-param PASS**（59 ✓ 参数跨段
读写 main buffer）。

**改写转正 7**（var 显式类型 lift 形态）：
- p06 @atomicLoad、p10 @frameAddress、p12 @errorReturnTrace（跨段一致性断言）
  ——原 reached-unreachable 三兄弟全部根治 PASS
- crypto-random（泛型方法 var 显式）、custom-generic-method（`var x: u32 = w.get()`）
- errset-error-path：**连带治愈**——rt.result 现正确呈现 `error{B}!u32`
  （err=B），转正为 if 解包断言版

**拒绝边界文档化（tests-fail 新 3，含改写指引）**：
- `fail-generic-method-const-bind`：泛型方法 const 推断绑定（is_generic 模板
  ret ty 扫描期不可反推）→ 改写 `var x: u32 = w.get()`
- `fail-arena-methodchain-cross`：方法链中间值（arena.allocator().alloc）
  → 改写：arena 放 main 侧传入
- `fail-splititerator-ptr-cross`：迭代器指针形态 → 改写：collect 后遍历

**插桩**：QDIAG 9 处 + SNAPDIAG 残留全清（**但 CodeGen.zig:185565 的
"ZFN dead-track" 无门控打印仍在**——见 §3 死参数族，修它时顺带删）。

---

## 2. 在账 16 最新盘点（今晚 run-probe 实测状态）

| # | 文件 | 状态 | 特征 / 线索 | 下一步 |
|---|------|------|------------|--------|
| 1 | errunion-param-cross | **CRASH** | c.log 仅 2 行：`ZFN dead-track func=...job inst=%20 tag=block short=dead` 后 core。错误联合**值参数**跨段 → codegen 遇 dead block | ① 死参数族（见 §4） |
| 2 | optional-param-cross | **CRASH** | 同上（?u32 参数） | 同 1 |
| 3 | union-param-cross | **CRASH** | 同上（union(enum) 参数 + payload 捕获） | 同 1 |
| 4 | comptime-if-cross | **CRASH** | `if (comptime true) x else y;` **语句**形态 reached unreachable。**表达式形态 PASS**（tests/comptime-if-expr-cross ✓）——崩点在语句/块路径 | 找语句形态的 condbr/comptime 处理分支 |
| 5 | int-ptr-roundtrip-cross | **CRASH** | **守卫报错路径自崩**：`zSnapshotViolationFail` → `zInstSrc`（原 Sema.zig:5556，现行号已漂移）unreachable——报错时取源崩 | zInstSrc 对该形态的 src 定位失败 → 优雅 fallback |
| 6 | shuffle-splat-cross | **CRASH** | `zirShuffle` 内 `resolveTypeOrPoison` null 后 `.?` unwrap（原 Sema.zig:29412） | poison 后不 unwrap，走拒绝 |
| 7 | errset-merge-cross | **RUNFAIL rc=1** | **错值 58 vs 42**：`const v = e catch 0`（catch 解包绑定）重算污染——**bin_op 已修但 catch 是 block 形态不同路径**（AstGen: catch → block + unwrap_errunion_payload）。家族第 3 例 | 参照 bin_op 修法：catch 解包结果的落槽（zBlockBodyHasSuspend 值块登记路径） |
| 8 | upcast-cross | **RUNFAIL rc=134** | @yield 处窄类型（i8）重算溢出——「重放重算」家族的 cast 形态 | 查 upcast 绑定的提升形态（@as 窄型 cast 链） |
| 9 | container-readonly-cross | **RUNFAIL rc=134** | **容器只读也崩**（yield 前 append、后只读 items[0] → SIGABRT）——**值保存本身损坏**，非方法调用问题。对照：managed ArrayList 单层 PASS（tests/arraylist-local-cross） | 值保存 vs 布局差异：unmanaged 无 allocator 字段、嵌套泛型实例——查帧槽拷贝/重放对容器的处理 |
| 10 | p14-string-hashmap-cross | **RUNFAIL rc=134** | managed StringHashMap，崩在 @yield 行（恢复瞬间） | 同 9 |
| 11 | unmanaged-arraylist-cross | **RUNFAIL rc=134** | 单层 unmanaged 也崩（managed 单层过！） | 同 9——对比两者 struct 布局找分界 |
| 12 | unmanaged-hashmap-cross | **RUNFAIL rc=134** | 同上 | 同 9 |
| 13 | nested-generic-cross | **RUNFAIL rc=134** | ArrayList(ArrayList(u8)) 嵌套泛型，outer.append 崩 0x30 | 同 9 |
| 14 | alloc-free-cross | **REJECT**（原 RUNFAIL——参数槽修复后变优雅拒绝） | `var p: []u32 = alloc2.alloc(...)` 仍拒：链上 alloc 是**泛型方法**（同 custom-generic-method 边界） | **建议归 tests-fail**（同 fail-generic-method 家族，改写指引：自己封装非泛型 wrapper 或传 buffer） |
| 15 | const-deref-binding | **REJECT（误拒）** | `const v = (<@ptrCast 指针>).*.**类型错乱**` "expected '*u8', found 'u8'"——非泛型 plain fn 对照正常 → z_fn const 绑定 deref 路径 bug | 单独修：deref 形态进快照收集的链下潜（ty_op.operand 分组） |
| 16 | nested-spawn-symtab-crash | **RUNFAIL 超时>60s** | 子任务完成信号传播死循环（子任务已完成，父 @resume 不返回 1）——调度层语义，独立于 Sema | ztask 运行时（rt 调度）层查 |

**家族收敛**：①死参数族 3 ②容器 5 ③编译崩散点 3 ④错值/cast 2 ⑤误拒 1 ⑥死循环 1。

---

## 3. 建议刀序（按「一刀多杀」排序）

1. **死参数族（3 例一刀）**：errunion/optional/union 值参数跨段。特征链：
   Sema 分析疑似中途停止分析（stop-analysis）→ codegen 走到 dead block
   → `ZFN dead-track` 打印 → core。**先删 CodeGen.zig:185565 无门控打印**
   （换成 log.debug 或删除——插桩纪律），再看真实崩栈。对照今天修的
   参数槽登记（基础类型 PASS）——差异在「多表示类型」（error union/
   optional/union）的参数槽合成。入口：synthesizeZFnFrameType 的参数
   字段布局 + @spawn 的参数 store 链。
2. **容器家族（5 例一刀）**：先做 managed/unmanaged 单层对照实验（同一段
   代码把 ArrayList 换 ArrayListUnmanaged），diff 帧槽类型布局/大小。
   怀疑点：容器 struct 含 slice 字段的帧槽 load/store 在重放段的重放
   语义（zRedriveLocals/zReloadZCallResults 对复合类型的处理）。
3. **errset-merge（错值，最高优先级语义）**：`const v = e catch 0` 的
   AstGen 形态先 `--ast-check` 看指令序列（catch → block？condbr？），
   参照 bin_op 三端修法把解包结果落槽。**注意 zBlockBodyHasSuspend 的
   值块登记路径可能已部分覆盖**。
4. **三个编译崩散点**：各自独立，一次一个：
   - int-ptr-roundtrip：`zSnapshotViolationFail` 报错路径的 zInstSrc
     fallback（src 定位失败给 fn 头坐标而非崩）
   - shuffle-splat：zirShuffle 的 poison unwrap 加 null 检查走拒绝
   - comptime-if 语句形态：对比表达式形态（PASS）的 AstGen 差异
5. **alloc-free 归 tests-fail**（边界确认，5 分钟）。
6. **upcast / const-deref / nested-spawn** 散点收尾。

---

## 4. 机制地图（z_fn 跨段四端架构）

z_fn 跨段快照机制的**四个环节**，修 bug 前先定位是哪端：

```
① scan 端（声明期）     scanZCallPromotions (Sema.zig ~2477)
   - validate_const 链下潜 → root alloc/参数/bin_op → snaps 表 → 尾部提升槽 pj
   - alloc_tys：alloc 家族 + param（V74 新增，来自 param_body）
   - pcalls：普通 call/field_call + 紧随 validate_const 窗口（16/8）
② 分析端              zirValidateConst → zPromoteConstSnapshotRead (Sema.zig ~8494)
   - 查 z_fn_snapshot_reads 表 → val_ref store 槽 + z_call_result_reloads（key=operand inst）
   - V71 no-op 链（as_node/bitcast）中间 inst 同 key 登记
③ 守卫端              zReanalyzeDependents (Sema.zig ~5560) + zMayFailCrossSegmentUse (~5330)
   - zIsConstSnapshotTarget（validate_const 全表扫）→ 未提升 + 脏 → 拒绝
   - zDependentSnapshotDirty(Full)：load/transform/bin_op 分支
   - z_cross_seg_reject=true 时 AnalysisFail 必须传播（否则吞错→崩）
   - 拒绝必须走 failWithOwnedErrorMsg（err_msg 不交付 = 泄漏 + rc=0 坏二进制！）
④ 重放端              zReplaySnapshotRead (~4636) + zReloadZCallResults (~11670)
   - tag ∈ {elem_val_node, load, field_val} ∪ bin_op 家族 + reload 表命中 → 短路槽 load
   - locals 的 pj=maxInt 条目不短路（要推新值）
```

**其他关键坐标**：
- `scanZFnLocals`（~2391）：显式 typed alloc → zirTypeInstLazy；inferred → zInferredLiftTy
- `funcCommon` 的 z_fn 分支（~14400-14540）：frame 类型合成、z_fn_user_param_tys/z_fn_frame_ty 等注册表
- `zirZSpawn`（~11062）：ensureFuncBodyAnalysisQueued（V73 修复 G）
- `analyzeFuncBody`（Zcu/PerThread ~1683）：**分析失败静默标记 transitive（rc=0 的路径）**——若 job 没排 codegen，先查这里
- `codegen_func`（Compilation ~5060）：`typesFullyResolved` false → **静默跳过**（本次未触发但要知道）
- `zReanalyzeDependents` 的 AnalysisFail catch：z_cross_seg_reject 传播 / 否则 zDiscardSemaErr 吞

---

## 5. 调试工具箱（今天实战验证过的方法）

### 四态分拣 + 日志取证
```bash
cp tests-bug/xxx.zig tests-probe/ && ./work/run-probe.sh xxx
# 日志位置：work/run/probe/zprobe_<pid>/x_<name>.c.log（编译）/.r.log（运行）
# 注意取【最新 zprobe 目录】——find work/run 会捞到旧的！用 ls -td | head -1
```

### 门控打印追执行序（今天最有效的方法）
```bash
# 临时打印模式（用完必清！grep Z_CO_QDIAG/Z_CO_SNAPDIAG 数 0 才算清干净）
if (std.posix.getenv("Z_CO_QDIAG") != null) std.debug.print("QDIAG xxx\n", .{});
# 坑：打印后 .zig-cache 复用会给假象 → rm -rf .zig-cache 再跑
```

### 看 ZIR
`zig ast-check file.zig` 只报错不打 ZIR。看 ZIR 的方法：编译器 panic 时
自带 "Analyzing ... %N = tag(...)" 转储（reached unreachable 会打）；
或临时在 Sema 加 dump。**重要 ZIR 布局备忘**（0.15.3）：
- 算术/比较全族 = `.pl_node` + `Zir.Inst.Bin{lhs,rhs}` extra
- param = `.pl_tok` + `Zir.Inst.Param{name, type{body_len,is_generic}}`，
  **类型 body 形态 `[type_insts..., break_inline]`**，取 break 的
  `.@"break".operand`（operand 在 data 不在 extra）
- `.param inst 在 fn_info.param_body，不在 body`（getFnInfo）
- `block.params` 只有 ABI 隐式参数（z_fn 是 task/frame 两个）
- AIR：除法族 `.div_exact/.div_floor/.div_trunc/.rem`（无 rem_trunc）；
  xor 是 `.xor` 非 bit_xor；elem val 是 `.slice_elem_val/.ptr_elem_val/
  .array_elem_val`（无 ptr_slice_elem_val）

### 环境变量门控（现存）
- `Z_CO_SNAPDIAG` / `Z_CO_QDIAG` / `Z_CO_DIAG`——快照/泛型诊断（当前代码中已全清）
- **残留无门控插桩**：`CodeGen.zig:185565 "ZFN dead-track"`（修死参数族时删）

### ZIR/类型查询 API（scan 期声明层用）
- `zSnapDestTy`：类型 ref 双路径（interned 直解 / inst 走 zirTypeInstLazy）
- `containerElemTy(zcu, ty_intern)`：array/vector/pointer（含 slice）→ elem
- `zInferredLiftTy`：inferred alloc 的惰性类型
- `zirStructMethodRetTy`：struct_decl ZIR 反查方法 ret ty（泛型 ret=T 时
  `ret_ty.is_generic` 位 → 保守 null——**这是泛型方法 const 绑定拒绝的根**）

---

## 6. 语义边界图（V74 确立，改写指引随附）

```
跨段 const 绑定的值语义（「读后写」暴露）：
  纯 load (const a = s)            ✅ 值快照（V67）
  参数槽 elem/load                 ✅ 值快照（V74 参数槽登记）
  plain call / 具体 field_call     ✅ 值快照（V73/V74 收集）
  算术/移位/位/比较 bin_op          ✅ 值快照（V74-1 三端）
  catch 解包 (const v = e catch 0) ❌ 重算污染（errset-merge 58）——待修
  @as 窄型 cast (upcast)           ❌ 重算溢出——待修
  泛型方法 const 绑定              🚫 优雅拒绝（is_generic 模板不可反推）
                                   → 改写 var x: T = f()
  方法链中间值 (arena.allocator()) 🚫 优雅拒绝 → 改写：引用传参
  迭代器指针 (splitScalar)          🚫 优雅拒绝 → 改写：collect 后遍历
  @atomicLoad/@frameAddress/       ✅ var 显式类型 lift（改写转正）
  @errorReturnTrace/随机数
任务内 @panic                      ✅ SIGABRT 消息正常（符合 Zig 语义）
```

**万能改写**：`var x: T = <expr>;`（显式类型 → lift 进帧槽）。
**never-mutated lint**：`_ = &x;` 取址抑制；或给 x 真实写。

---

## 7. 今日踩坑清单（别再踩）

1. **打印后缓存假象**：改诊断打印 → build → 跑没变化？`rm -rf .zig-cache` 再跑
   （ZIR 未变时增量缓存直接复用旧产物/旧错误消息）。
2. **旧 probe 日志**：`find work/run -name x_xxx.c.log | head -1` 会捞到旧
   zprobe 目录——**必须 `ls -td work/run/probe/zprobe_* | head -1`**。
3. **git rm 静默失败**：`git rm -q ... 2>/dev/null` 失败无提示，磁盘文件
   还在 → 收尾 `ls tests-bug/` 核对 + `git status` 看 D 标记。
4. **grep 插桩漏删**：无门控打印不一定含 QDIAG 字样（ZFN dead-track 实证）
   ——清理时按「所有 debug.print 残留」排查，不止门控名。
5. **scan 期不能用 sema.func_index**：funcCommon 中 func 还在创建
   （funcInfo unreachable 崩）——需要 fn_tracked 就在调用方算好传参。
6. **err_msg 必须交付**：创建 Zcu.ErrorMsg 后要么 failWithOwnedErrorMsg
   要么 destroy——直接 `return error.AnalysisFail` = 泄漏 + 用户无感知。
7. **AIR/ZIR tag 名先 grep 再写**：今天 rem_trunc/bit_xor/ptr_slice_elem_val
   三个都猜错（实际 .rem/.xor/.slice_elem_val）。
8. **switch 分支字面量要显式类型标注**：`const k: u32 = switch (m) ...`
   否则 "comptime_int depends on runtime control flow"。
9. **@addWithOverflow**：0.15 是 2 参（返回 tuple `struct{u32,u1}`，取
   `r[1]`，`!= 0` 比较）；std.sort.block（mem.sort 已废）；@ptrCast 单参。
10. **双矩阵纪律**：机制改动（Sema/link/CodeGen）→ 全量双矩阵；纯用例增删
    → run-all.sh keyword filter 子集即可。

---

## 8. 工作纪律（conventions.md 摘要 + 今日新增）

- **脚本自治**：build-fast.sh / run-all.sh / run-probe.sh，日志自动落盘
  work/log/ 与 work/run/——**禁止手动重定向/管道**
- **探针落 tests-probe/** → 四态分拣 → PASS 转正 tests/（核心值断言）、
  REJECT 转 tests-fail/（首行 `// error:` 注解 + 改写指引）、CRASH/RUNFAIL
  转 tests-bug/（症状+崩点+初判注释）
- **插桩零残留**：清理后 `grep -rn 'QDIAG\|SNAPDIAG\|dead-track\|SYM-ZERO'
  work/zig-src/src/` 必须 0 命中（门控名之外的无门控打印也要抓）
- **每刀一 commit**：修复说明 + 根因 + 转正清单 + 矩阵结果；push 前双矩阵
- 用户原则：**要么编译期优雅拒绝（明确原因、绝不 panic），要么正常运行带
  断言；静默错值 = 最严重形态，0 容忍**

---

## 9. 提交历史（本日）

```
7058a5ac V74-2b: tests-bug 磁盘残留清理 + 在账口径修正（31→16）
f5dadde0 V74-2: SYM-ZERO 根治 + 错误交付 + 参数槽——在账 31→14（→16 修正口径）
94f65c5b V74-1: 重放重算错值家族根治——bin_op 快照提升三件套（6 例转正）
1e484f25 V73.5-f: 第六波——重放重算边界测绘收官（4 转正 + 8 入账）
f24674d5 V73.5-e: 第五批收官——3 转正 + 7 入账，根因家族成型
```

矩阵演进：219（V73.5-d）→ 251（tests 239 + tests-fail 12）。
progress.md 已含 V74-1/V74-2 章节；tests-probe/README 与 tests-bug/README
的历史段已同步。
