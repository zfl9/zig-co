# Sema 报错时为什么会多出一条 `z_call marker reached codegen`（2026-09-18 傍晚 ✓）

## 1. 现象（用户报告 ✓）

`rej-zcall-arg-extra` 这类探针故意写错时 ✓，编译输出里**除真正的类型错误外**总还会多一条 ✗：

```
tests-probe/rej-zcall-arg-extra.zig:8:17: error: expected type 'u32', found 'void'
tests-probe/rej-zcall-arg-extra.zig:10:5: error: TODO (LLVM): z_call marker reached codegen (z_lower NYI)
```

那条 TODO 由 `src/codegen/llvm.zig:5226` 发出 ✓ —— 含义是"**没有被 z_lower 展开的 z 标记走到了 LLVM 后端**"✓。

## 2. 实测证据（不是推理 ✓）

用 `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-probe.sh rej-zcall-arg-extra` 抓日志 ✓：

* 全日志 **1357** 条 `z_lower` 行 ✓，但：
  * **没有任何** `is_z_fn=true` 行 ✗ ⇒ **失败的 z_fn（`comp`）根本没走到 lowering 钩子** ✓
    （钩子 `zLowerFnBody` 在 `Zcu/PerThread.zig:3051` ✓ 位于 `analyzeFnBodyInner` 的**末尾** ✓，
    而函数状态在那之前就已被置为 success ✓）⇒ 该函数体分析**提前以 `error.AnalysisFail` 返回** ✓。
  * **没有任何** `flat cfg` 行 ✓ ⇒ 与上一条一致 ✓（不是"lowering 拒绝"✓，而是"lowering 从未运行"✓）。
* 唯一一条**带标记**的钩子行是：
  ```
  func @enumFromInt(22928) is_z_fn=false markers call=1 spawn=1 yield=0 resume=0 cancel=0 task=0
  ```
  ⇒ 它是 **`main`** ✓（`@spawn` ⇒ `spawn=1` ✓）；`is_z_fn=false` ⇒ 走不到 flat 发射器的 z_fn 分支 ✓；
  且它能打出这条日志 ⇒ **`main` 的体分析是"成功"的** ✓ ⇒ `main` 被送去 codegen ✓ ⇒ 残留的 `z_call` 标记 ⇒ 第二条错误 ✓。

## 3. 机制（已证实的部分 ✓）

1. z_fn 体（`comp`）里的实参强制失败 ⇒ Sema 报错 + 该函数体分析返回 `AnalysisFail` ✓
   ⇒ **lowering 钩子不运行** ✓ ⇒ 该函数 AIR 里的标记**永远不会被展开** ✓。
2. 调用侧（`main` 的 `@spawn`）分析**成功**结束 ✓（证据 = 它打出了钩子日志 ✓），
   但它的 AIR 里**仍留着** `z_spawn`/`z_call` 标记 ✓ ⇒ main 被 codegen ✓ ⇒ 后端 `todo()` ⇒ 第二条错误 ✗。
3. ⇒ **结论**：这条 TODO 是**下游症状** ✓，不是独立缺口 ✗；它只在"**某个 z_fn 分析失败**"时出现 ✓ ——
   所以用户看到"似乎总是附带一条" ✓ 属**预期行为** ✓（编译该失败还是失败 ✓，只是多了一条误导性输出 ✗）。

## 4. 尚未查清（诚实标注 ✗；已于 §7 回答 ✓）

调用侧（`main`）的标记**为什么**留在 AIR 里 ✓，有两种可能未分辨：

* **(a) 吞错 ✗**：`@spawn` 路径把子函数的 `error.AnalysisFail` 吞掉 ⇒ 调用侧"成功" ✗；
* **(b) 时序 ✗**：调用侧的标记展开被安排在"全部分析无错之后"的某个阶段 ✓ ⇒ 一旦有错就永不运行 ✓。

区分二者的办法 ✓：读调用侧 `@spawn` 展开里对子函数分析结果的 `catch` 处理 ✓（`Sema.zig` 的 spawn 分支 ✓），
或在同一次运行里看 `main` 之后是否还有其它 phase 日志 ✓。**未做** ✗。

## 5. 建议（诊断质量，不是正确性 ✗）

正确性无碍 ✓（编译确实失败 ✓ 且第一条错误是准确的 ✓）。可选改进：

1. **随行说明化** ✓（推荐）：把这条 TODO 变成**附着在第一条错误上的 note** ✓（"因该函数未通过分析，z 标记未被展开" ✓）
   ⇒ 读者不会再误以为有两个问题 ✓；
2. **后端不再对标记报错** ✓：仅在**本次编译已有错误**时抑制它 ✓（`zcu` 侧可查 ✓）；
3. **维持现状 + 纪律** ✓：已在纪律里写明"看到 `z_call marker reached codegen` 先清同函数的 Sema 错误" ✓。

## 6. 顺带（本次新钉子 ✓）

用户手工拷进 `tests-probe/` 的变体（`z_call leaf({})` ✓ = 实参类型不匹配 ✓）与既有
`tests-reject/rej-zcall-arg-extra.zig`（实参个数不匹配 ✓）**不是同一个形状** ✓ ⇒ 已转正为
`tests-reject/rej-zcall-arg-void.zig` ✓（注解第一条错误 ✓，第二条例外行按 `uncovered` 允许 ✓）。

## 7. 已查清（2026-09-18 夜 ✓）：Sema 报错**不会**终止整个编译任务

用户的问题：难道不是“所有函数（含 z_fn）都 Sema 成功之后，才交给 z_lower 与 codegen 吗” ✗？**不是** ✗。
逐步证据 ✓：

1. **Zig 是逐函数的 ✓，没有全局刹车** ✗：函数体分析是**独立 job** ✓，失败只把那**一个**函数标为失败 ✓，
   其余函数照常分析 ✓，且**分析成功者照样交给 codegen** ✓（错误末尾统一渲染 ✓、不产出产物 ✓）。
   证据 ✓：本次运行里 lowering 钩子日志共 **1356** 条（std 一大堆函数全部走完 ✓），而额外的 TODO 只出现 **1** 次 ✓。
2. **失败的 z_fn 自己走不到钩子** ✓：钩子挂在 `analyzeFnBodyInner` 末尾（`Zcu/PerThread.zig:3051` ✓）
   ⇒ 体分析 `error.AnalysisFail` ⇒ 钩子不跑 ✓ ⇒ 它的标记永不展开 ✓；全日志**无** `is_z_fn=true` 行 ✓ 可证 ✓。
3. **`@spawn` 会共发射一条内部 `.z_call`** ✓ —— `Sema.zig:7603` 注释原文：“Sema **co-emits the inner `.z_call`**
   （reusing arg checks / generic instantiation / **body queueing**）” ✓ ⇒ 所以 `call=1 spawn=1` 完全正常 ✓
   （并非“main 里凭空冒出 z_call” ✗）。**子函数体是“排队”分析 ✓ 而非同步等待** ✓ ⇒ 子函数失败**不回溯**
   让调用者失败 ✓ ⇒ 调用者（`main` ✓，明文 `is_z_fn=false` ✓）分析**成功** ✓（它打得出钩子日志 ✓ 即证 ✓）。
4. **钩子确实尝试过展开 main 的标记** ✓：`zLowerFnBody` 末尾对“明文函数含 spawn/resume/cancel”有专门分支 ✓
   （`z_lower.zig:838-844` ✓ `expandDrive` + `expandSpawn` ✓），而 `expandSpawn` 的契约**白纸黑字**：
   “any ill-fitting step **skips that marker (residue -> codegen TODO, baseline behavior)**” ✓
   ⇒ “展不开就跳过、残留由 codegen 报 TODO” 是**设计行为** ✓，非失控 ✗。
   本例**哪一步不合适** ✗ **未证** ✗ —— 我一度写“task 类型未登记” ✓，**已被读出代码推翻** ✗：
   `zcu.z_fn_task_types` 的登记在 `funcCommon`（**声明/实例化期** ✓ `Sema.zig:10310-10324` ✓）
   与 `analyzeCall`（`:8545` ✓），**早于函数体分析** ✓ ⇒ 子函数的 task 类型应已存在 ✓。
   要真查清 ✓：让 `expandSpawnOne` 把**具体哪一步 return false** 报出来 ✓（它现在**静默**返回 false ✗，
   调用者只记一个 skip ✓）⇒ 这才是唯一缺的仪器 ✓。
5. **新发现的护栏缺口 ✗（本次 ✓）**：`verifyLoweredAir` 只做**结构**校验 ✓（body 窗口 / 成员 / 越界 ✓），
   **不检查残留标记** ✗；真正“标记必须已展开”的检查是 `assertLowered` ✓，而它只被两条**平坦 lowering 成功**的
   路径调用（`z_lower.zig:796` ✓、`:824` ✓）✗ ⇒ **明文函数那条“只做 spawn/drive 展开”的路径没有任何残留检查** ✗
   ⇒ 跳过就**静默**地变成后端 TODO ✓ —— 这是“总是多一条”的最后一块拼图 ✓。

**结论** ✓：那条 TODO = “某个下游函数失败 ⇒ 它依赖的形状不可用 ⇒ 标记按设计被跳过 ⇒ 残留被后端看见” ✓。
它**不是**第二个缺陷 ✓；但它**没能在更早的地方被响亮报出** ✗，原因是明文函数路径缺残留检查 ✗（**可加固项** ✓，见 §8 ✓）。

## 8. 可做项（诊断/护栏 ✓，正确性无碍 ✗）

1. **明文函数路径加残留检查** ✓（推荐 ✓）：`zLowerFnBody` 的 `!is_z_fn` 分支结束后检查“本函数已无 z_* 标记” ✓；
   失败时**优雅回退** ✓（不能 panic ✗ —— 输入本来就是错的 ✗），但把“因形状不足而跳过 ✓”的原因**响亮记录** ✓；
1b. **让 `expandSpawnOne` 报出失败的那一步** ✓（最便宜、最有价值的小项 ✓）：它现在只返回 `false` ✗，
   导致“为何跳过”只能猜 ✗（本次就因此写出一个后来被推翻的解释 ✗）⇒ 加一条 `log.debug` 就能定性 ✓；
2. **后端抑制 ✓**：仅当本次编译**已有错误**时 ✗，不再追加这条 TODO ✓（避免误导为第二个问题 ✓）；
3. **改成 note 附着** ✓：把这条 TODO 作为第一条错误的附注 ✓（“该子函数未通过分析，故标记未展开” ✓）；
4. 维持现状 + 纪律 ✓（已写 ✓）。

## 9. 已落地与最终结论（2026-09-18 夜 ✓，用户批“1→2→3” ✓）

### 9.1 第一项 ✓：让拒绝点名自己

`expandSpawnOne` 的 **34 处**静默 `return false` 全部改为 `spawnSkip("<触发条件原文>")` ✓
（原因字符串由脚本从**条件表达式原文**生成 ✓，不会与代码漂移 ✓；脚本只在 `expandSpawnOne` 行区间内替换 ✓，带计数断言 ✓）。

* **一个被推翻的假设 ✓**：原打算用 `@src().line` 取调用点 ✓ —— `inline fn` 里它给的**是助手自己的行** ✗
  （日志打出 `line 2789` = 助手所在行 ✓）⇒ 这才改用条件原文作原因 ✓。
* **最终结论（已实测 ✓）**：失败的场景里日志是：
  ```
  flat cfg spawn skip: pt.ensureFuncBodyUpToDate(interned_index)
  ```
  ⇒ 拒绝的**就是这一步** ✓（`z_lower.zig:2857` ✓）—— 含义：**子函数体分析失败** ⇒ spawn 展开放弃 ✓。
  ⇒ **链条闭合** ✓：依赖**确实被等待了** ✓（只不过是在 **lowering 阶段**等 ✓），而 lowering 失败**不会**让调用者“体分析”失败 ✗
  ⇒ 于是“分析成功 + lowering 拒绝 + 标记残留 + 后端报 TODO” ✓✓。
  （§7 里我推测的“task 类型未登记”**确实是错的** ✓ —— 真正的门是 `ensureFuncBodyUpToDate` ✓。）

### 9.2 第二项 ✓：明文函数路径的残留检查

新增 `countZMarkers` ✓ + 分支末的残留报告 ✓：

```
flat cfg marker residue: func=22928 markers=2 (the skip reason above is the cause)
```

⇒ 跳过不再“静默”✓（**优雅报告** ✓，不 panic ✗——输入本来就是错的 ✗）。

### 9.3 第三项 ✓：后端消息自解释

`codegen/llvm.zig` 里 7 个 z 标记的 `todo()` 消息改为：

```
z_call marker reached codegen: the z pass left it behind (usually a consequence of an earlier error)
```

**为何不选“抑制”**✗：抑制会把**真正的 port 缺陷**（标记本该被展开却没展开 ✗）藏在一条无关错误后面 ✗；
改成自解释的消息 ✓ 既能消除误导 ✓，又保留信号 ✓。见 `codegen/llvm.zig` 顶部注释指向本文档 ✓。

### 9.4 验收 ✓

tests **483/483** ✓、形状矩阵 **156/156** ✓、reject **42/42** ✓（新钉子 `rej-zcall-arg-void` ✓；
`annotations=43 matched=43 mismatch=0 noann=0` ✓、`guards gaps=0` ✓、`audit 0 findings` ✓、Data/FieldEnum 锁步 ✓）。

## 10. `@spawn` 究竟怎么等 callee（2026-09-18 夜 ✓，用户追问 ✓）

**两层等待** ✓，而第二层才是等“函数体”的那层 ✓：

1. **Sema 期 = 只排队，不等** ✓：`@spawn` 共发射的内部 `.z_call` 走普通 call 分析 ✓ ⇒ 走到
   `Zcu.ensureFuncBodyAnalysisQueued`（`Zcu.zig:3530` ✓），其文档明写：
   *“does **not** guarantee that the body will be analyzed when it returns; for that, see
   `ensureFuncBodyAnalyzed`”* ✓ ⇒ 它只 `queueJob(.{ .analyze_func = … })` ✓ + 记入
   `func_body_analysis_queued` ✓。⇒ 调用者拿到的是**签名 / 实例化**✓，**体**未必 ✓。
2. **lowering 期 = 真正等体** ✓：`expandSpawnOne` 需要子函数的 **frame 类型** ✓，而 frame 类型是
   **lowering 的产物** ✓（`zcu.z_frame_ty_of.put` 在 `flatCfgEmitPlan` 里 ✓ `z_lower.zig:5853` ✓；
   帧布局取决于 spill 分析 ⇒ 必须等体 ✓）⇒ 它调 `pt.ensureFuncBodyUpToDate(callee)` ✓（`:2857` ✓）：
   * 已失败 ⇒ **立刻** `error.AnalysisFail` ✓（`failed_analysis` / `transitive_failed_analysis` 缓存 ✓）；
   * 已分析且最新 ⇒ 直接返回 ✓；
   * 否则 **当场驱动** `pt.analyzeFuncBody` ✓ 跑完 —— 而 z_fn 体分析的**末尾就是 lowering 钩子** ✓
     ⇒ 它返回时 frame 已登记 ✓、Task 头也能测了 ✓。
   递归防护 ✓：`z_expand_active` 挡住“自己 / 互相 spawn”的链 ✓（否则
   `assert(!zcu.analysis_in_progress.contains(anal_unit))` 会炸 ✗）。
3. **失败为何不传染给调用者** ✓：钩子挂在 **`func.setFuncState(success)` 之后** ✓ ——
   上游自己的注释就写着 *“this happens after we set the function state to success above”*
   （`Zcu/PerThread.zig:3033` ✓），而 `z_lower` 钩子在更后面（`:3051` ✓）⇒ 这里发现的依赖失败
   **无法回溯**让调用者失败 ✓ ⇒ 所以 port 敢写 `catch return spawnSkip(…)` ✓（“跳过 + 残留”）；
   若写 `try` ✓，调用者的**体分析**也会失败 ✗ ⇒ 调用者不进 codegen ✗ ⇒ 你就不会看到后端 TODO ✗
   （而是换一种错误形态 ✓）。

⇒ 一句话 ✓：**“等 callee”靠的不是 Sema 同步等待 ✓，而是 lowering 在需要 frame 类型时驱动它的体分析 ✓；
而那一刻调用者已经被记为分析成功 ✓，所以失败只能变成“跳过 + 残留” ✓，不会变成“调用者失败” ✓。**

## 11. 这个调用安全吗？（用户追问 ✓）—— 是的，但站点有两处卫生缺陷 ✗

### 11.1 是的：上游标准行为 ✓，且 port 守住了契约 ✓

* **上游自己的用法 ✓**：`Sema.zig:36046` `try pt.ensureFuncBodyUpToDate(orig_func_index);` ✓ —— 同样是“在自己的分析里等另一个函数的体” ✓；
  另有 `Compilation.zig:5147`（工作队列的 `analyze_func` 任务 ✓）、`z_lower.zig:1125`（port 另一处 ✓）。
* **其明文契约 ✓**：`Zcu/PerThread.zig:1898` 的文档注释：
  *“Assumes that `comp.mutex` is **NOT** locked. It will be locked by this function where necessary.”* ✓
  ⇒ 所以 port 调用前**先 `unlock()`** ✓ 并靠 `defer lock()` 收尾 ✓ —— 这是**按契约办的必需动作** ✓，不是随意写的 ✗。
* **其他配合也到位 ✓**：`z_expand_active` 挡“自己/互相 spawn”的递归 ✓（否则
  `assert(!zcu.analysis_in_progress.contains(anal_unit))` 会炸 ✗）；`expandSpawnOne` 头部的 R5 约定
  （“decode 只读 / synthesis 才 append ✓；跨 append 的 slice 必重取 ✓”——注释里还附了一个真实旧 bug：
  *“the v6 case: splice reading freed memory writes garbage bodies”* ✓）。
* **失败是可接住的错误 ✓**：它用 `error.AnalysisFail`（而不是断言 ✗）⇒ `catch` 是正当用法 ✓。

⇒ **结论**：把它当作“上游指定的、等待 callee 分析完毕”的 API 来用 ✓ **正确 ✓**；
唯一“非上游规定”的部分是**失败后的语义**（port 选“跳过 + 残留” ✓，而不是 `try` 让调用者失败 ✗）—— 那是 port 的设计选择 ✓。

### 11.2 但该站点有两处缺陷 ✗（读码即可确定 ✓）

```zig
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();                                            // (a) 只在离开 blk 时执行
        pt.ensureFuncBodyUpToDate(interned_index) catch return spawnSkip(...);   // (b) 失败路径直接 return
        _ = zcu.z_expand_active.swapRemove(interned_index);                     // (c) 此处仍无锁 ✗
        if (zcu.z_frame_ty_of.get(...)) ...                                     // (d) 读取也无锁 ✗
```

* **(b) 守卫条目泄漏 ✗**：失败路径 `return` 绕过了 `swapRemove` ✓ ⇒ `z_expand_active` 里**永久残留**该子函数 ✓
  ⇒ 同一编译内**后续**对它的 spawn 会被误判为“already being expanded” ✗ ⇒ 额外跳过 + 额外残留 TODO ✗。
  （当前只在“编译本来就要失败”时发生 ✓ 影响小 ✓，但这是**确定性**的泄漏 ✓，不是推测 ✓。）
* **(c)(d) 无锁访问共享映射 ✗**：`defer lock()` 只在离开 `blk` 时触发 ✓ ⇒ 等完之后对
  `z_expand_active` / `z_frame_ty_of` 的**写与读都在无锁状态下**发生 ✗；而其他线程可能正在同一映射上操作 ✓
  （别的函数的 spawn 展开 ✓）⇒ 数据竞争 ✗。
  注：`defer zcu.comp.mutex.lock();` 与开头的 `defer zcu.comp.mutex.unlock();` 在离开时为 LIFO
  （先 lock 再 unlock ✓）⇒ 净效果恰好是“整个尾巴都没锁” ✓ ⇒ 该 `defer lock()` 是**无效的** ✗。

### 11.3 提案 ✓（请拍板 ✓）

```zig
        zcu.comp.mutex.unlock();
        pt.ensureFuncBodyUpToDate(interned_index) catch {
            zcu.comp.mutex.lock();
            _ = zcu.z_expand_active.swapRemove(interned_index);   // 不再泄漏 ✓
            return spawnSkip("pt.ensureFuncBodyUpToDate(interned_index)");
        };
        zcu.comp.mutex.lock();                                     // 等完立刻重新持锁 ✓
        _ = zcu.z_expand_active.swapRemove(interned_index);
```

（同时删除那句无效的 `defer zcu.comp.mutex.lock();` ✓；开头那对 lock/unlock 保持不动 ✓。）
⇒ 一次同时消除**守卫泄漏** ✓ 与**无锁竞争** ✓，不改变任何成功路径的语义 ✓。
**未做** ✗（涉及并发纪律 ✓）—— 待用户拍板 ✓。
