# 2026-09-20 头 / 帧字段初值审计（谁写、何时写、读前是否必写 ✓）

> 触发 ✓：`Task.userdata` 未初始化缺陷（B7 ✓，已修 ✓）引出的同族问题 —— "头的 6 个字段 + 帧的 5 个组，
> 有没有第二个'从没被写就有人读'的字段？" ✓ 以及那条悬着的疑点：**子帧 `pc`** ✓。
> 口径 ✓：**"写者 / 写时机 / 读者 / 读前是否必写"** ✓，逐条给代码锚点（行号为 2026-09-20 的 `z_lower.zig` ✓）。

---

## 0. 结论（先摆事实 ✓）

* **头 6 字段**：**全部**由 spawn 站在**首次 actor 调用之前**写入 ✓ ⇒ 无第二处漏写 ✓（B7 是唯一一处 ✓）。
* **帧 5 组**：**全部**满足"读前必写" ✓ —— 根帧由 spawn 初始化 ✓，子帧由 **z_call 站**在调用前初始化 ✓，
  其余（`locals` / `spills`）随各自定义点写入 ✓。
* **子帧 `pc` 疑点 ⇒ 排除** ✓：z_call 站在调用前**显式写 0** ✓（`setup_pc_store` ✓），
  且这段 setup 位于 **continuation label 之前** ✓ ⇒ 只在**首次进入**执行 ✓；resume 时经 label **跳过** setup ✓，
  实参从**同一批参数槽读回**首次写入的值 ✓（`emitStation` 的注释与代码一致 ✓）。
* **发现两处"口径/文档"问题** ✗（都不是语义缺陷 ✗，但值得处理 ✓）：见 §3 的 F2 / F3 ✓。

---

## 1. 头的 6 个字段 ✓

| 字段 | 写者 ✓ | 写时机 ✓ | 读者 ✓ | 读前必写 ✓ | 锚点 ✓ |
|---|---|---|---|---|---|
| `userdata` | **spawn** ✓（Sema 造 `UserData{}` 值 ✓ + pass store ✓） | 首次 actor 调用前 ✓ | 用户 `@task().userdata` ✓（内/外皆可 ✓） | ✓（2026-09-20 修 ✓，此前**就是漏的这个** ✗） | `z_lower.zig:3188-3194` ✓；`Sema.zig` 的 `zirZSpawn` ✓ |
| `entry` | **spawn** ✓（`@actor` 擦除成指针 ✓） | 同上 ✓ | **drive**（`@resume` / `@cancel` ✓） | ✓ | 写 `:3154-3158` ✓；读 `:2494` ✓ |
| `frame_off` | **spawn** ✓ | 同上 ✓ | **drive** ✓ | ✓ | 写 `:3171` ✓；读 `:2448` ✓ |
| `alloc_size` | **spawn** ✓ | 同上 ✓ | 释放者（`free` 需要长度 ✓） | ✓ | 写 `:3180` ✓ |
| `state` | spawn（`.spawning` ✓）→ 同站分支（`.yielded`/`.done` ✓）→ drive（`.resuming` ✓）→ cancel ✓ | 每次迁移**之前** ✓ | 用户 ✓ + drive 守卫 ✓ | ✓ | 写 `:3146` ✓、`~:3231-3245` ✓、`:2428` ✓、`:2839` ✓；读 `:2376` ✓ |
| `canceling` | spawn（`false` ✓）→ `@cancel` 挂起臂（`true` ✓） | 同上 ✓ | actor（`@task().canceling` ✓）+ drive ✓ | ✓ | 写 `:3143` ✓、`:2815` ✓；读 `:2527` ✓ |

**`.done` 载荷的**先写后置位 ✓：actor 把结果写进 `state.done` 的载荷后才返回 `.done` ✓ ⇒ 用户看到 `.done` 时载荷必已就位 ✓
（`.resuming` 载荷由 `@resume`/`@cancel` 在驱动前写 ✓）。

---

## 2. 帧的 5 个组 ✓

| 组 | 写者 ✓ | 写时机 ✓ | 读者 ✓ | 读前必写 ✓ | 锚点 ✓ |
|---|---|---|---|---|---|
| `pc` | **spawn**（根帧 = 0 ✓）；**z_call 站**（子帧 = 0 ✓）；**actor 自己**（挂起前写 `rank+1` ✓、调用返回后写 `rank+1` ✓） | 进体前 / 挂起前 / 调用后 ✓ | actor 入口的 pc 派发（`switch` ✓）、drive 入口 ✓ | ✓ | 根帧 `:3210-3216` ✓；子帧 `:4780-4790` ✓；调用后 `:4862` ✓；挂起前 `:5021-5024` ✓ |
| `params` | **spawn**（根帧：实参 ✓）；**z_call 站**（子帧：实参 ✓，并在 resume 时从**同一槽读回** ✓） | 首次调用前 ✓ | callee 序言（`emitParamLoad` ✓） | ✓ | `:3217-3226` ✓、`:4791-4804` ✓ + 读回 `:4827-4836` ✓ |
| `locals` | **actor 自己**（赋值点 ✓；C1 只把"跨挂起"的局部放进帧 ✓） | 定义点 ✓ | actor 自己 ✓ | ✓（Zig 的 def-before-use ✓ + AIR 级支配性 ✓） | C1 ✓ |
| `spills`（含 carriers ✓） | **pass**（合成的存储 ✓） | 使用前 ✓ | pass 合成的读 ✓ | ✓（发射期纪律 ✓；**verifier 不覆盖内存级** ✗ 见 F2 ✓） | — |
| `child`（内联子帧 ✓） | **z_call 站**（子帧 `pc` + 实参 ✓）；子帧内部由子 actor 写 ✓ | 调用前 ✓ | 子 actor ✓ | ✓ | `:4777-4804` ✓ |

**子帧 `pc` 的完整证据链** ✓：`setup_ptr` = 本帧 `child` 槽 ✓ → `setup_typed` = 子帧指针 ✓ →
`setup_pc_ptr` = 子帧 `pc` ✓ → `setup_pc_store` = 写 0 ✓ → 逐实参写子帧参数槽 ✓ → **然后**才 `emitLabel(cont)` ✓ →
（resume 时从 label 进入 ✓，跳过 setup ✓，参数自槽读回 ✓）→ `call` ✓。⇒ 子帧在**任何一次进入**之前 `pc` 都是 0 ✓。

---

## 3. 发现 ✓

### F1（子帧 `pc` 疑点）⇒ **无缺陷** ✓

见 §2 证据链 ✓。原文疑点是"spawn 只写了根帧的 `pc` ✓，子帧的 `pc` 是否在首次读前必写 ✗" ✓ ——
答案是**子帧由调用方（z_call 站）写** ✓，职责与根帧对称 ✓。

### F2（覆盖口径缺口 ✗，无现状缺陷 ✓）

* 发射端 verifier（`flatCfgVerifyBody` ✓）做的是**指令级**定值与支配性 ✓（`emit-verify-operand` ✓、
  `emit-verify-place` / `emit-verify-dominance` ✓），并在 store 上记形状用于诊断 ✓（`verify-store` ✓）。
* 它**不做内存级"写先于读"** ✗ ⇒ 帧槽初值目前靠**发射期纪律 + 行为测试** ✓，**不是**形式化保证 ✓。
  （`locals`/`params` 有 Zig 语言层 def-before-use 兜底 ✓；`pc`/`spills`/`child` 则纯靠纪律 ✓。）
* **低成本形式化建议** ✗（待拍板 ✓）：在**展开期**加"**初始化完整性**"断言 ✓ ——
  spawn 展开断言头 6 字段 + 根帧 `pc` + 每个实参槽都发过 store ✓；z_call 站断言子帧 `pc` + 每个实参槽都发过 store ✓。
  它把"今天靠人脑保证"的部分变成**代码里的不变量** ✓，成本约几十行 ✓，且不碰上游 ✓。

### F3（`lib/std/ztask.zig` 注释与代码不符 ✗）

* 注释（`entry` 字段处 ✓）称："Reserved: **user stores are rejected**, reads are harmless" ✗。
* **实测** ✓：全库找不到该检查 ✗ —— `grep -rn "reserved"` 在 `Sema.zig`/`z_lower.zig` 只命中**注释** ✓；
  `grep` 全 `tests*/` 也**没有任何**"用户写保留字段"的钉子 ✗；`@Task()` 类型可命名 ✓（`tests/task-head-layout.zig` 就写了 `const Task = @Task();` ✓）
  ⇒ 用户代码**可以**写 `@task().canceling = true` / 手写 `entry` ✓，**编译器不拦** ✗。
* 同一句的另一半是**真的** ✓："a hand-written task literal that misses it is a compile error" ✓
  —— 保留字段无默认值 ✓ ⇒ 字面量漏写必然 `missing struct field` ✓。
* **两个可选处置** ✗（待拍板 ✓）：**(a) 只订正注释** ✓（把"rejected"改成事实口径 ✓，最省 ✓）；
  **(b) 实现该拒绝** ✓（在 Sema 拦"对 `@Task()` 保留字段的 store" ✓，需裁定哪些字段算保留 ✓、
  错误文案 ✓、以及"读无害但写禁"的边界 ✓ —— 属新功能 ✓，可单开一项 ✓）。

---

## 4. 复现 / 锚点 ✓

* 审计用到的读点全部是**现行**代码 ✓（行号基于 `56a23684` 的树 ✓）。
* `flatCfgVerifyBody` ✓：`z_lower.zig:5311` 起 ✓；`verifyBody`/`verifyLoweredAir` ✓：`:515-570` ✓、`:986` ✓、`:2220` ✓。
* `tests/task-head-layout.zig` ✓ 钉的是**头尺寸/对齐预算**（24 B / 8 ✓），并明写“声明序号那半由 pass 的形状检查保证” ✓
  —— 与本文 §1 的 `TaskHead.resolve`（按名 + 下标逐字段证明 ✓）一致 ✓。

---

## 5. 处置方案（**用户已批准 ✓**：F2 要做 ✓；F3 注释 + 实现都做 ✓）

### 5.1 语义裁定 ✓：头的 6 个字段，**只有 `userdata` 用户可写** ✓

| 字段 | 用户可写？ | 语义理由 ✓ |
|---|---|---|
| `userdata` | **可写 ✓** | 它**就是**“用户数据” ✓（命名即契约 ✓）；pass 只在 spawn 时写**一次初值** ✓，之后归用户 ✓（跨任务、跨挂起都能改 ✓）。 |
| `entry` | 禁 ✗（读允许 ✓） | drive 层**信任**它做间接调用 ✓（`@resume` / `@cancel` ✓）⇒ 用户改 = 把任务身份换成任意函数 ✗（控制流完整性问题 ✓）。 |
| `frame_off` | 禁 ✗ | drive 用它算**帧指针** ✓ ⇒ 改 = 越界/错位内存访问 ✗（最危险的一项 ✓）；且它由**帧类型**推得 ✓，用户**不可能**给出正确值 ✓。 |
| `alloc_size` | 禁 ✗ | 释放路径把它当**分配长度** ✓ ⇒ 改 = 错长度 `free` ✗（分配器 UB ✓）；同样由 pass 量得 ✓，用户无从得知 ✓。 |
| `state` | 禁 ✗（**读允许 ✓**） | 驱动协议的状态机 ✓：`.resuming` 载荷由 `@resume`/`@cancel` 写 ✓、`.done` 载荷由 actor 写 ✓ ⇒ 用户伪造成 `.done` 会让**读者读到从未写过的载荷** ✗；而用户**读** `t.state == .yielded` ✓ 是官方用法 ✓（钉子很多 ✓）。**注意穿透** ✓：`t.state.done = x` 这类也要一起禁 ✓ ⇒ 检查须**沿指针链回溯** ✓。 |
| `canceling` | 禁 ✗（读允许 ✓） | 协作取消协议位 ✓：驱动置它、actor **读**它 ✓；用户置/清会伪造或抹掉取消请求 ✗（要么泄漏任务 ✗、要么提前中止 ✗）。 |

**诚实边界 ✓（必须写进注释 ✓）**：编译器只能拦**直接**的 store 形态（含 `t.state.done = x` 的嵌套穿透 ✓）；
**别名逃逸**（`const p = &t.canceling; p.* = true;` ✗）**拦不住** ✗ —— 这层边界与“读无害 ✓”一起写在字段注释里 ✓。

### 5.2 F3(b) 实现落点 ✓

* Sema 的 store **唯一漏斗** ✓：`zirStoreNode`（`Sema.zig:5408` ✓）⇒ `storePtr2` ✓；新助手 `zRejectReservedTaskStore(block, src, ptr) CompileError!void` ✓：
  1. 任务类型未知（新增缓存 `zcu.z_task_ty == .none` ✓）⇒ 直接放过 ✓ —— 能拿到 `*@Task()` 的代码必然已经解析过 `@Task()`/`@spawn` ✓ ⇒ 缓存已填 ✓；
  2. **pointee == task_ty** ⇒ 报“整头赋值禁止” ✗（`t.* = v` ✓）；
  3. 否则**沿 ptr 的 AIR 定义回溯**（有界 ✓，≤ 8 层 ✓）：`struct_field_ptr` ⇒ 读 `Air.StructField{struct_operand, field_index}` ✓ ⇒ 若 base 类型是 task（值或指针 ✓）
     且字段名 ∈ 保留集 ⇒ 报错 ✓；否则以 base 继续回溯 ✓（覆盖 `t.state.done` ✓）。
* 新增 `Zcu.z_task_ty: InternPool.Index = .none` ✓（沿用 `z_actor_ret_ty`（`Zcu.zig:202` ✓）的 mutex 惯例 ✓），在 `getZTaskInfo` 里填 ✓。
* 保留字段**按名**判定 ✓（`entry` / `frame_off` / `alloc_size` / `state` / `canceling` ✓）—— 与 `TaskHead.resolve` 的“按名证明”同源 ✓，Sema **不**复制下标常量 ✓。
* 报错文案 ✓（自解释 ✓、英文 ✓）：`cannot assign to @Task().{s}: the task head field is reserved (only userdata is user writable)` ✓；整头：`cannot assign to the whole @Task(): the task head fields are reserved (only userdata is user writable)` ✓。
* **不碰上游** ✓；**不影响 pass** ✓（pass 直接造 AIR ✓ 不经 Sema ✓）。

### 5.3 F2 实现落点 ✓

* `z_lower.zig` 两个展开点各加一次**自检** ✓（**panic 型** ✓，因为只可能由**发射器自身**不一致触发 ✓，用户形状无法触发 ✓）：
  * **spawn** ✓：`task_init_insts` 必须覆盖头 5 字段 ✓ + （`userdata_size > 0` 时）`userdata` ✓、根帧 `pc` ✓、每个实参槽 ✓；
  * **station** ✓：子帧 `pc` ✓ + 每个实参槽 ✓。
* 做法 ✓ = 扫这两串指令里的 `store` ✓，看其 `struct_field_ptr` 基址是否分别落在 `task_idx` / `frame_typed_idx` / `setup_typed` ✓，收集字段下标集合与预期集比对 ✓（只读 ✓、O(指令数) ✓）。

### 5.4 配套 ✓

* F3(a) 注释订正 ✓（`lib/std/ztask.zig` ✓：把“user stores are rejected”改成**事实口径** ✓ + 明写**别名逃逸不拦** ✓ + 保留字段名单 ✓）；
* 新 reject 钉子 ✓×3：`rej-task-head-field-store.zig` ✓（`@task().canceling = true` ✓）、`rej-task-head-whole.zig` ✓（`t.* = v` ✓）、`rej-task-state-payload-store.zig` ✓（`t.state.done = x` 穿透 ✓）；
* spec 补一句 ✓（头字段：**仅** `userdata` 用户可写 ✓、其余只读 ✓）+ `docs/z-guide.md` 一行 ✓；
* 正面钉子 ✓：合法写入 `@task().userdata` 已由 `tests/userdata-default.zig` 覆盖读取 ✓ ⇒ 再加一条**写回**用例 ✓（在 z_fn 内改 `userdata` ✓ 并跨挂起读回 ✓）。
* 预期水线 ✓：tests 497+ ✓、reject 47+ ✓ + 七关 ✓（新错误文本必须被钉子覆盖 ✓，否则 guard 门会 `GAP` ✓）、单测 58 ✓、矩阵 156 ✓ + metrics Δ0 ✓（新增仅 Sema 检查 + 发射期自检 ⇒ 无优化前指令变化 ✓）。

---

## 6. 落地记录 ✓（2026-09-20 ✓）

**已全部落地 ✓**（一次重建 ✓，指纹 `0.15.2+ztask.20b46707…` ✓，落地提交 `00353a74` ✓）：

* **F2 初值完整性自检** ✓：`z_lower.zig` 新增 `PrologueSlots` + `assertPrologueSeeded` ✓（扫 init 指令串的 `store`/`set_union_tag` ✓，按字段下标集合与预期集比对 ✓，失败即 `std.debug.panic` ✓）；
  spawn 断言头 5 字段 + （`userdata_size > 0` 时）`userdata` ✓ + 根帧 `pc` ✓ + 每个实参槽 ✓；z_call 站断言子帧 `pc` ✓ + 每个实参槽 ✓。
* **F3(a) 注释订正** ✓：`lib/std/ztask.zig` 的 `userdata` 注释改成事实口径 ✓（唯一可写字段 ✓ + 五个保留字段禁写 ✓ + 读合法 ✓）；`entry` 注释里"user stores are rejected" ✗ 这句**未实现**的声明删掉 ✓。
* **F3(b) 写拒绝** ✓：`Zcu.z_task_ty` 单槽缓存 ✓（免锁 ✓）；Sema 新增 `zTaskReservedFieldName` + `zCheckReservedTaskStore` ✓，挂在**所有 store 的唯一漏斗** `storePtr2` ✓ —— 首版挂在 `zirStoreNode` ✗（那只是其中一条入口 ✓）被钉子当场抓住 ✓；整头赋值单独分支 ✓；回溯沿指针链并**穿过 bitcast** ✓。
* **三条钉子** ✓：`rej-task-head-field-store.zig` ✓、`rej-task-head-whole-store.zig` ✓、`rej-task-state-payload-store.zig` ✓（`state` 穿透 = 首版漏掉的形状 ✓）；正面用例 `tests/userdata-write.zig` ✓（z_fn 内写 `userdata` ✓ + 驱动侧写 ✓ + 跨挂起读回 ✓ ⇒ 终值 101 同时证明两侧地址同一个头 ✓）。
* **两个实现陷阱（现场记录 ✓）**：
  1. 在 `getZTaskInfo` 里给缓存**加锁 ⇒ 死锁** ✗（该路径本身已在 `comp.mutex` 下 ⇒ 递归取锁 ✓）⇒ 改为免锁写入 ✓（读写同处分析期同一临界区 ✓）；
  2. **前 4 个字段下标是独立 AIR tag** ✓（`struct_field_ptr_index_0..3` ✓，base 在 `.ty_op.operand` ✓；≥4 才走 `.struct_field_ptr` + `Air.StructField` ✓）—— 只认后者会**静默漏判** ✗（`state` 的 tag 正是 `_3` ✓）⇒ 两种形状都解码 ✓（F2 的扫描器同步补齐 ✓）。
* **水线（最终树实测 ✓）**：tests **497/497** ✓、reject **47/47 + 七关** ✓、单测 **58/58** ✓、矩阵 **156/156** ✓、metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓、align `{8,16}` ✓、max 112 ✓）。
