# z 提升/重载机制全景（Reload Mechanism Map）

> 2026-08-18 P0 结构化重构产出一：把"嵌入式散落的提升/重载/重分析逻辑"
> 整理为可对照代码的机制文档。所有行号随版本漂移，以函数名/注释锚点为准。
> 目标读者：10 分钟内能回答"谁登记、谁重载、谁重分析、为什么"。

---

## 一、机制要解决的根问题

replay（恢复）= 新栈帧上的**新函数调用**，直接跳到 resume label，**跳过该 label
之前的所有代码**。因此：

> **跨挂起存活的任何"值"都不能依赖"其定义指令在执行流中先执行"** ——
> 它必须在**帧内存**中有持久位置，且重放路径上每次用到它都读帧。

三件事由此产生：
1. **持久化**：值写进帧槽（z_results / locals / children.result）
2. **边界重载**：每个 resume label 后，把"本段可能用到的帧槽"重新 load 出来
   （寄存器/栈里旧值已失效），并让后续"用 ZIR ref 引用它的指令"拿到新 load
3. **依赖搬运**：一个"算术结果"（如 `c = a + b`，无语法位置的持久槽）若在
   本段生成、后续段使用 → 在后续边界**重新分析**该指令，把新鲜值"搬运"到新段

> 📌 坑 38-42/49 全部围绕 #3（依赖搬运）；#1/#2 相对稳（框架早期就建立）。

---

## 二、数据流全景（谁产生 → 谁消费）

```
[决策层] 预扫描（分析前）
  scanZCallTargets    → children 槽清单（c0..ck，z_call 序列）
  scanZFnLocals       → locals 槽清单（l0..lj，显式类型 var）
  scanZCallPromotions → promoted z_results 清单（r0..rp，跨挂 z_call 结果）
       ↓ 存进 Zcu 关联数组（z_fn_promoted_zcalls 等）+ 帧类型合成
       ↓（synthesizeZFnFrameType 按这三张清单一次性建帧，extern 布局）

[登记层] 分析期（每处定义/读取被提升值的代码）
  zirZCall (9b)    : 提升 z_call → store 结果到 r{pj} → load → 登记 z_call_result_reloads
                     [key=z_call 的 ZIR inst, cur=slot load, pj=r 下标]
  zirLoad (帧槽)   : 帧 locals 槽的读取 → 登记 z_call_result_reloads
                     [key=load 的 ZIR inst, cur=load 结果, pj=maxInt(不重派生槽指针)]

[边界层] 每个 resume label 后（zReloadZCallResults）
  主循环：遍历 z_call_result_reloads
    - pj≠maxInt：当前段重新派生 r{pj} 槽指针（从 self，防跨 call 寄存器失效——坑42）
    - load 槽 → 覆盖 inst_map[key]（ZIR ref 的后续解析 = 新 load）
  依赖段：zReanalyzeDependents
    - 遍历 z_call_dependents → 逐个重分析（幂等，累积不清空——坑41）

[消费层] 语义分析中
  resolveInst：解析到任一 reloads 的 cur → z_resolve_hit_count++（坑49 计数非布尔）
  analyzeBodyInner 指令处理末尾：
    - z_cross_seg_use 非空 → 报错（坑48：无恢复机制的值跨段，禁止）
    - z_resolve_hit_count≠0 且非 z_call/suspend_block 且非 z_reanalyzing → 登记依赖

[跨段检查层]（坑47/48，独立于重载）
  z_alloc_seq : 推断类型 var 的 alloc 段号 vs 使用段号 → 跨段报错（坑47/35）
  z_inst_seq  : 每条 AIR 指令的定义段号（Block.addInstAsIndex 登记）
  z_cross_seg_use : resolveInst 发现"引用旧段无恢复值" → analyzeBodyInner 报错（坑48）
```

## 三、各表/字段职责速查（字段区 Sema.zig ~66-170）

| 字段 | 类型 | 职责 |
|---|---|---|
| `z_call_result_reloads` | map | **核心**：登记所有"跨挂值"的持久槽 + 当前段最新 load；边界主循环的唯一遍历对象 |
| `z_call_dependents` | list | 依赖提升值的指令（ZIR inst），需在边界重分析搬运 |
| `z_resolve_hit_count` | u32 | 当前指令分析中命中提升值的次数（→ 决定登记依赖） |
| `z_reanalyzing` | bool | 重分析依赖时置位，抑制二次登记（幂等） |
| `z_result_ptrs` | list | prologue 派生的 r{pj} 槽指针（早期；边界已改从 self 重派生——坑42） |
| `z_alloc_seq` | map | 推断 var 定义段号（坑47 跨段检查用） |
| `z_inst_seq` | map | AIR 指令定义段号（坑48 检查用） |
| `z_cross_seg_use` | optional | resolveInst 标记的违规引用，待 analyzeBodyInner 报错 |
| `z_local_ptrs` | list | locals 槽 prologue 指针 + 已消费计数 |

## 四、坑索引（每条机制成因）

- 坑 35/47：推断类型 var 不帧化 → 跨段必须报错（当前形态 = 报错非提升）
- 坑 38/39：const z_call 结果的提升（显式/隐式绑定形态差异）
- 坑 40：依赖判定 = resolveInst 命中（add 的结果不是 cur，是 operand 命中）
- 坑 41：依赖累积 + 幂等重放（不能每段清空）
- 坑 42：重载/提升槽指针必须本段重派生（防跨 call 寄存器失效）
- 坑 48：无恢复机制的值（普通 call/add/bitcast）跨段 → 报错防崩溃
- 坑 49：依赖登记计数（连续指令都登记，promote-const-chain 的 c=a+b）

## 五、P0 边界（本次不动）

- 语义零变化：不改变任何判定/物化/重放行为
- 只做：机制文档 + 函数抽取（登记/消费/检查/重分析各抽为独立 helper）+ 注释
- 为未来"先验化/字节池 spill"留出清晰接口（重载层可整体替换）

## 六、派生层子系统（P0 轮2 收敛，2026-08-18）

独立于提升/重载的"指针派生"子系统（帧/索引/z_results 槽指针的来源），
P0 轮2 把散落的模板调用收敛为 helper，并固定"配套使用"关系：

| helper | 职责 | 调用点（已收敛） |
|---|---|---|
| `deriveZFnFramePointers` | 从 `z_frame_arg`(self) bitcast → 更新 `z_frame_ptr` + `z_index_ptr`（有副作用） | 3 处（z_suspend_block 6b / z_call 6b / analyzeRet return 前） |
| `zEnterResumeSegment` | **6b 配套模板**：deriveZFnFramePointers + zReloadZCallResults | 2 处（两 resume label 后统一） |
| `zEmitSuspendExit` | 挂起/取消退出模板：fresh index ptr 派生 + `store frame.index=&save` + `indirect_jump` + 登记 yield/cancel 表 | 3 处（z_suspend_block yield / z_call yield / z_call cancel） |
| `deriveZIndexPtrForSuspend` | fresh 仅挂起动作的 index ptr（避开 z_index_ptr 跨分支残留） | 仅 zEmitSuspendExit 内 |
| `deriveZResultSlotPtr` | z_results.r{pj} 槽指针（需 z_frame_ptr 已派生） | 边界重载 + 提升登记 |

关键配套关系（已用 helper 固化）：
- **resume label 后必须 const `zEnterResumeSegment`**（派生+重载），缺一即
  Liveness 残留 / 垃圾值 / 坑50 链路
- **挂起/取消出口绝不 `ret`**（Liveness 视 ret 为函数终结，清空 live set）
- finalize（PerThread.zig `finalizeZFnDispatch`）统一回填所有 exit 目标
  （entry jump targets / yield→lyield / cancel→ldone），已独立不动。
