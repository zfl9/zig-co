# 会话交接：V61 高频模式支持（③②①）+ F5 推断类型 spill（2026-08-25 晨）

> **状态：WIP——三大功能主体完成、本地 111/117，剩 6 个回归待修。**
> 本文是公司续接的完整上下文。基线 commit=7ab5875a（V60），本轮改动**未提交**，
> 工作树含 Sema.zig / AstGen.zig 修改 + 4 个新/转正测试。
> 构建产物 = work/zig-src/build/stage3/bin/zig（最后成功构建 build-f26.log，07:38；
> 之后 f27/f28 加了一个未完成的调试打印并中断——见 §5 调试打印清单，二进制可能滞后源码）。

---

## 一、本轮已完成（全部有探针验证）

### ③ inferred error set 支持（✅ 完成）
- **发现**：Parse.zig:684 `_ = p.eatToken(.bang)` —— fn 返回类型的 `!` 被 Parse 直接吃掉，
  Sema 收到的是裸 T + `is_inferred_error` bit。所以「推断错误集」实际是「裸类型+标志位」。
- **修法**（最小改动）：Sema.zig zirFuncFancy 尾部（~28694 行）把
  `z_fn f() !T` 的用户返回类型物化为 `anyerror!T`（帧 result 槽需要声明期可布局类型；
  anyerror 语义即"可能以任意错误失败"）。同时 funcCommon 里原 z_fn 推断集拒绝点改为
  `if (inferred_error_set and !is_z_fn)`（z_fn 不走普通函数的 IES func-type 路径）。
- 测试：tests/zfn-inferred-ret.zig（从 tests-fail 转正，加了成功/错误双路径断言）。

### ② 显式类型 const 提升（✅ 完成）
- **发现**：AstGen 对 const local 走 validate_const 快路径（无 alloc，ident 引用直接替换为
  init 值）→ 帧提升机制无从抓手 → `const b: u32 = z_call maybe() catch 7;` 跨段被拒。
- **修法**（AstGen.zig）：
  - GenZir 加字段 `is_z_fn: bool = false`；makeSubBlock 传播；fnProto 的 body_gz 设
    `.is_z_fn = z_fn_tok_tag == .keyword_z_fn`（~4480 行）。
  - varDecl 的 const 分支快路径条件追加 `and !gz.is_z_fn`（~3300 行）——z_fn 内 const
    一律走慢路径（alloc+store+make_ptr_const），流入既有显式类型 local 提升链路。
- 测试：tests/zfn-const-catch.zig（显式 const + catch 解包跨挂起，双路径）。

### ① F5 推断类型自动 spill（✅ 主体完成，phase1+2）
**机制总览（关键！续接必读）**：
- 核心思想：显式类型 local 在 zirAlloc 时提升进帧槽（z_local_count 序号 ↔ frame.locals.l{k}）。
  推断类型声明期无类型 → 新增 **zInferredLiftTy 共享惰性推导 helper**，声明期 scanZFnLocals
  与运行时 zirAllocInferred 调用同一函数，天然对齐槽序号。
- **zInferredLiftTy(sema, block, alloc_zir) ?Type**（Sema.zig ~2000 行）：
  1. 从 alloc_zir 线性向后扫 ≤64 条 ZIR，找第一条 `store_to_inferred_ptr(lhs==alloc)`，
     遇 resolve_inferred_alloc 未命中即停（store 不在同层）；
  2. 取 value inst，支持两种形态：
     - 直接 `.call(z_call_kw)` → 类型 = callee 帧 result 字段（照抄 scanZCallPromotions 的
       callee 解析链）；phase2 扩展：`.block` 包裹且块内**恰一个** z_call、无自身 suspend_block、
       直线层有 `is_non_err(call)`（catch/if-unwrap 形态信号；payload_unsafe 在 condbr prong
       里直线层看不到）→ 类型 = payload；
     - 其他 → null（留栈，跨段时走既有友好拒绝，安全降级）。
- **运行时接入点 = zirAllocInferred（alloc 时刻即提升，非 resolve 时！）**：
  - dispatch 已改为传 inst：`.alloc_inferred => try sema.zirAllocInferred(block, inst, true)` 等。
  - 提升分支：领槽（z_local_count++、z_local_ptrs.append、z_local_insts.append(alloc_zir)、
    z_inferred_lifts.put(alloc)）→ 返回 new_slot_ptr。
  - **不发射 inferred_alloc AIR**——后续 store/resolve 拿到的是具体指针：
    - zirStoreToInferredPtr 的 switch else 从 unreachable 放宽为
      `else => try sema.storePtr2(block, src, ptr, src, operand, src, .store)`；
    - zirResolveInferredAlloc 开头：alloc ∈ z_inferred_lifts →
      `z_inferred_resolve.put(alloc, inst)`（记录 resolve ZIR inst）→ 直接 return ptr 透传。
- **边界重驱动双覆盖**（zRedriveLocals ~22170 行）：对每个 z_local_insts[i] 除了
  zPutInstMap(alloc_zir, l_ptr)，还查 z_inferred_resolve.get(alloc) 得 resolve_zir 并覆盖——
  因为推断 local 的 ident 引用走 resolve inst 而非 alloc inst。
- 新 Sema 字段：`z_inferred_lifts: AutoHashMapUnmanaged(Zir.Inst.Index, void)`、
  `z_inferred_resolve: AutoHashMapUnmanaged(Zir.Inst.Index, Zir.Inst.Index)`（deinit 已加）。
- 测试：
  - tests/inferred-zcall-cross-suspend.zig（fail-cross-suspend-inferred 转正，
    `var a = z_call leaf();` 形态）
  - tests/inferred-catch-cross-suspend.zig（c2 形态转正：`const b = z_call maybe(n) catch 7;`
    无显式类型，payload 推导）

### 曾尝试并放弃的方案（避免重蹈）
- **resolve 时提升**（在 zirResolveInferredAlloc 里改写 AIR + 重放 placeholder stores）：
  触发三连坑——①残留 .inferred_alloc tag 被 Air/types_resolved.zig checkBody assert；
  ②改写为槽链尾指令拷贝后 Liveness.zig:178 live_set 断言崩；③%29 被误登记依赖后重放
  走 else unreachable。已整体回滚，现方案（alloc 时提升）与显式路径完全同构，无这些坑。

---

## 二、当前卡点：6 个回归失败（**续接第一优先级**）

全量回归 tests/ 105 过 6 败：
```
promote-const-chain  stress-promote-chain  task-pointer
zcall-two-in-expr    zfn-try-call          zfn-try-two-call
```

### 根因分析（已定位到链条，未修完）
这 6 个全是「显式 const = z_call 结果」或类似形态。AstGen 改动让它们从
validate_const 快路径（无 alloc 指令）变成慢路径（alloc + store_node + make_ptr_const）：

```
%28 = alloc(@u32_type)            ← 新出现
%31 = call(.z_call_kw, ...)
%33 = store_node(%28, %31)
%35 = make_ptr_const(%28)         ← 新出现；ident 引用 key 变成 %35（旧世界=call 结果 ref）
```

崩溃点（promote-const-chain 实测栈）：
`analyzeBodyInner(%35) → zRegisterDependent(%35,...) → sema.typeOf(air_inst) → Air.typeOfIndex unreachable`
- 链条：%35 分析时 resolveInst(%28)=slot_ptr ∈ z_local_ptrs →
  **zNotePromotedResolve 对帧槽指针 hit_count+1**（bug#1 修复的"取址类使用登记"分支，
  见 Sema.zig ~3630 行注释）→ zRegisterDependent 处理 %35 → typeOf(make_ptr_const 的
  AIR 结果) 崩（typeOfIndex 不认识该形态/operand 链）。
- 附带问题（修完 typeOf 崩后会暴露）：**%35 的边界刷新**。旧世界 const a 的引用 key =
  z_call 结果 ref（reload 表承载）；新世界 key = %35 = cast(旧段 slot 链)。zRedriveLocals
  只覆盖 %28 → 第二段引用 inst_map[%35] 是旧段 cast 死值。需要：
  - 方案甲（推荐）：把 `.make_ptr_const` 纳入「以帧槽指针为输入的纯包装指令」处理——
    登记依赖（重放时 resolveInst(%28) 得新槽 → 重新发射 cast → putInstMap(%35,新cast)
    ✓ 与 bug#1 取址类使用同一机制），前提是修好 typeOf 崩溃（查 Air.typeOfIndex 对
    ptr_const_cast/cast 的支持，可能要补 tag 分支或换用 ty 字段直接取）。
  - 方案乙：AstGen 层对 z_fn 内 const 的 make_ptr_const 特殊化——若 ptr 已是帧槽指针则
    不发射 cast（LocalVal 直接用 alloc ref？不行 LocalVal 是值语义）。需评估 zig 主线语义。
  - 方案丙：zRedriveLocals 双覆盖推广——建「slot 输入的 cast 链」表（类似 z_inferred_resolve），
    边界时逐个重发射。工程量大于甲。
- 注意 zRegisterDependent 已有的豁免表（alloc 类/load store 类/call 类）——**不要**
  把 make_ptr_const 放进豁免：豁免 = 不登记 = 第二段引用死 cast（错值）。正确方向是
  「能安全重放」而非「不重放」。
- task-pointer/zcall-two-in-expr/zfn-try-call/two-call 大概率同根因（都有显式 const 绑定
  z_call 结果 + 后续挂起引用），修好一处应批量恢复。stress-promote-chain 同。

### 快速验证命令
```bash
cd /home/zfl9/zig-co && ./work/build-fast.sh   # ~4-5min，确认 BUILD_DONE 且 error 计数 0
rm -rf /tmp/r && work/zig-src/build/stage3/bin/zig run \
  --cache-dir /tmp/r --global-cache-dir /tmp/r/g tests/promote-const-chain.zig
```

---

## 三、待办清单（按序）

1. **修 6 个回归**（§2 方案甲：make_ptr_const 可重放化 + typeOf 崩修复）
2. **清理调试打印**（§5 清单；f27/f28 加的 regdep 打印还在源码里，二进制可能没编进去）
3. 全量回归：tests/ 应 ≥113 全绿 + tests-fail/ 10 个正确拒绝（inferred-ret 已移出）
4. 双后端全矩阵：`./work/run-all.sh -j6` 和 `./work/run-all.sh --llvm -j6`（各 ~6-8min）
5. progress.md V61 正式记录 + git commit + push
6. **④按需 spill（用户点名的大目标）**：真正跨暂停点的 locals 才提升（含显式类型），
   帧最小化。思路预告：
   - scanZFnLocals 增加跨段活性分析：local decl inst 与 last-use inst 之间是否存在
     suspend 点（@yield suspend_block / z_call），存在才入 locals 列表；
   - 循环保守近似：区间判断即可（多提不漏提）；注意 z_call 结果 promotions 表
     （scanZCallPromotions）同样可做「后面没有更晚 suspend 点就不提升」裁剪；
   - 显式 const 现在也占槽（本轮 AstGen 改动副作用），④一并裁剪；
   - 完成后用 @sizeOf 类探针验证帧缩小（task-alloc-count.zig 有帧尺寸断言基建）。
7. F5 phase3（可选）：更多 init 形态的类型推导（plain call、orelse、block 直线表达式等）

## 四、探针/测试位置速查

| 文件 | 内容 | 状态 |
|---|---|---|
| /tmp/pp/inf1.zig | `var a = z_call leaf(); a+=1; yield; return a` | ✅ rc=0 |
| /tmp/pp/c2.zig | `const b = z_call maybe(n) catch 7;`（n=5→id105→err→7） | ✅ rc=0 |
| /tmp/pp/c3.zig | 显式 const 版（= tests/zfn-const-catch.zig） | ✅ |
| tests/zfn-inferred-ret.zig | !u32 物化为 anyerror!u32，成功/错误双断言 | ✅ |
| tests/inferred-zcall-cross-suspend.zig | fail-cross-suspend-inferred 转正 | ✅ |
| tests/inferred-catch-cross-suspend.zig | c2 转正 | ✅ |
| tests-fail/ 剩余 10 个 | 均应拒绝（fail-zfn-inferred-ret/fail-cross-suspend-inferred 已移出） | 待复跑 |

## 五、调试打印清单（当前源码里还留着的）

Sema.zig：
- zRegisterDependent 开头（~3560 行附近）：`ZFN regdep: ... air_tag=...` 打印（f28 加的，
  用于定位 typeOf 崩溃的 tag——**正是续接要用的信息**，修复前别删，修完删）
- 其余 ZFN 打印已清（grep ZFN 只剩 2 条历史注释）

构建日志序列：build-f26（最后干净版）→ f27/f28（regdep 打印，f28 被中断）。
**续接第一步建议**：直接重新 `./work/build-fast.sh` 拿到与源码一致的二进制再复现回归。

## 六、关键行号索引（改动落点）

- Sema.zig：
  - zInferredLiftTy：~1990-2085（scanZFnLocals 前）
  - scanZFnLocals 回调的 inferred 分支：~2110
  - zirAllocInferred 提升分支：~6115-6145
  - zirStoreToInferredPtr 放宽 else：~7000 区
  - zirResolveInferredAlloc 透传：~6060 区（搜 z_inferred_lifts.contains）
  - zRedriveLocals 双覆盖：~22175
  - z_inferred_lifts/z_inferred_resolve 字段：~155-160（deinit ~1210）
  - funcCommon inferred_error_set 改条件：~11856
  - zirFuncFancy anyerror 物化：~28695-28712
- AstGen.zig：
  - GenZir.is_z_fn 字段：~12025
  - makeSubBlock 传播：~12105
  - body_gz 设标志：~4480
  - varDecl 快路径条件：~3298
