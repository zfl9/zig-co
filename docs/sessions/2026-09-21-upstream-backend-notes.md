# 上游后端如何把 AIR 翻成目标代码：对 z_lower 的对照笔记（2026-09-21）

> 性质 ✓：**只读调研记录**（证据型 ✓，不是规约 ✗）。目的 ✓ = 为续作计划 ①（前置位图 ✓）与
> ②（差分 oracle ✓）提供**上游同构物** ✓ 与**反面教训** ✗。
> 约定 ✓：每条结论带 `file:line` 依据 ✓；未核实的机制一律不写 ✗（拿不准的标为"结构观察" ✓）。
> 同族文档 ✓：`docs/sessions/2026-09-21-missed-ref-coverage-plan.md` ✓。

---

## 0. 速览（四条）

1. **"没人读"在 C 后端是一等公民** ✓：liveness 驱动"不发射" ✓ 与"槽可回收" ✓
   （`isUnused` ✓ / `die` ✓）；对应我们有槽级概念 ✓（标记槽 / 容器槽 / 溢出 ✓），但**粒度不同** ✓（§7 ✓）。
2. **它的本地槽分两类** ✓：**persistent**（`alloc` 专用 ✓、永不回收 ✓、断言钉死 ✓）与
   **temporary**（可复用 ✓、空闲表按 `(ctype, alignas)` 建 ✓）⇒ 我们"帧驻留局部 vs 槽/趟内临时"的镜像 ✓。
3. **它有独立校验器却没人调用** ✗：`Air/Liveness/Verify.zig`（649 行 ✓）独立重算 liveness 再比对 ✓
   （`error.LivenessInvalid` ✓），全仓**无调用点** ✗ ⇒ 计划 ② 的形态上游认得 ✓，**接线成门**才是我们的增量 ✓。
4. **不变量破的上游风格是 `unreachable`** ✗：`genBodyInner` 对 `inferred_alloc*` 与本 fork 的 `z_*` 标记直接
   `unreachable` ✗ ⇒ Debug 档崩溃 ✓、ReleaseFast 档 **UB** ✗。我们刚统一成"报告 + 保守动作" ✓
   ⇒ 本弧线的改进在这里得到同族代码的对照 ✓。

---

## 1. C 后端（`work/zig-src/src/codegen/c.zig`，8685 行 ✓）

### 1.1 总体形状

* `genBody`（`:3344` ✓）⇒ `genBodyInner`（`:3413` ✓）⇒ **以 tag 为键的大 switch** ✓，
  每个 tag 分派到一族 `air*` 函数 ✓（`airArg` ✓ / `airBinOp` ✓ / `airUnBuiltinCall` ✓ / `lowerBlock` ✓ …）。
* `Mir`（`:46` 起 ✓）注释点明 ✓：C 后端的 "MIR" **就是为单个函数生成的 C 文本** ✓，再并进
  `link.C` 的全局表（UAV ✓ / 类型 ✓ / 懒函数 ✓）。
* 值模型 `CValue`（`:79` ✓）：`.new_local`（新槽 ✓）/ `.local`（复用槽 ✓）/ `.local_ref`（槽的地址 ✓）/
  `.constant` ✓ / `.arg` ✓ / `.field` ✓ …；打印上 `.local_ref => "&t{d}"` ✓、`.local => "t{d}"` ✓（`:525`/`:542` ✓）。
* 不变量破的出口 = `f.fail(...)`（`:589` ✓）⇒ 交给上层回退/报错 ✓ = **我们的 `decline` 的同构物** ✓。

### 1.2 控制流

* `lowerBlock`（`:4965` ✓）：块 = **带标签的 C 块** ✓（`next_block_index` ✓）、`br` 落地为 `goto` ✓，
  并用 `f.blocks` 记录"块 → 标签 + 结果槽" ✓；`noreturn` 块不出标签 ✓；块体走 `genBodyResolveState` ✓。
* `liveness_block = f.liveness.getBlock(inst)` ✓（`:4966` ✓）⇒ 体结束后对该块的 `deaths` 逐个 `die` ✓。
* 结果槽只在"有运行期位宽 **且** 结果被使用"时分配 ✓（`:4973` ✓）。

### 1.3 槽的两类与生命周期

* `allocLocalValue`（`:486` ✓）/ `allocLocal`（`:495` ✓）/ `allocAlignedLocal`（`:508` ✓）：
  **先查 `free_locals_map`（键 = `LocalType{ctype, alignas}` ✓，`:190` ✓）复用，否则新建** ✓；
  注释明写 ✓：**"不应把可复用槽给 persistent 局部（`allocs`）用"** ✓。
* `die(f, inst, ref)`（`:8602` ✓）⇒ `freeLocal`（`:8613` ✓）：值死 ⇒ 槽还回空闲表 ✓；
  `freeLocal` 内 `assert(!f.allocs.contains(local_index))` ✓ = **用断言钉死分类不变量** ✓。
* `airAlloc`（`:3888` ✓）：persistent 槽 ✓ + `f.allocs.put(..., true)` ✓ + **返回 `.local_ref`** ✓
  ⇒ "alloc 就是它的地址" ✓（与我们的帧槽指针同构 ✓）。
* `genBodyResolveState`（`:3364` ✓）：体结束后**恢复 `value_map` 与 `free_locals_map`** ✓，
  并把体内新建的槽全部回收 ✓（alloc 除外 ✓）⇒ **作用域级回收** ✓ ≈ 我们的**快照/回滚** ✓。

### 1.4 "没人读"的一等处理

* `genBodyInner` 开头 ✓：`if (f.liveness.isUnused(inst) and !f.air.mustLower(inst, ip)) continue;` ✓。
* `mustLower`（`Air.zig` ✓）是一张"即使无人引用也必须发射"的表 ✓（`arg` ✓ / `assembly` ✓ / `block` ✓ /
  `loop` ✓ / `repeat` ✓ / `br` ✓ / `trap` ✓ / `breakpoint` ✓ / `call` ✓ …）✓
  ⇒ **纯值** 与 **有副作用/控制流** 显式分开 ✓。
* 大 switch 里对已被降掉的指令用 `unreachable` ✓（`inferred_alloc*` ✓）；
  **对本 fork 的标记**：`.@"z_call", .z_task_ty, .z_yield, .z_spawn, .z_resume, .z_cancel, .z_task,
  .z_label, .z_br, .z_condbr => unreachable` ✓，注释 = "z-pass: the pass expands these markers;
  none may reach the backend" ✓ ⇒ 这是**后端对 pass 的契约** ✓（与我们的标记生命周期规矩同向 ✓）。

---

## 2. 校验

### 2.1 `Air/types_resolved.zig`（569 行 ✓）

* `typesFullyResolved` ⇒ `checkBody`（`:13` ✓）：逐 tag 走一遍体 ✓，检查该 tag 用到的数据/类型是否已解析 ✓
  （如 `.arg => checkType(data.arg.ty.toType(), zcu)` ✓），`inferred_alloc* => unreachable` ✓，
  本 fork 的 `z_label` / `z_br` / `z_task_ty` 也在表内 ✓。
* ⇒ **"发射前的整体结构校验"以 tag 表为骨架** ✓，与我们的 `flatCfgVerifyBody`（`z_lower.zig:5794` ✓）
  + Data 的 comptime 锁步 ✓ 分工一致 ✓。

### 2.2 `Air/Liveness/Verify.zig`（649 行 ✓）

* 头注 ✓：`Verifies that Liveness information is valid.` ✓；自带 `live` / `blocks` / `loops` 三张表 ✓
  与 `Error = error{ LivenessInvalid, OutOfMemory }` ✓ ⇒ **独立重算 + 比对** ✓。
* **本树内无调用点** ✗（`grep 'Verify{'` 空 ✓）⇒ 上游写好对照器却**没接线** ✗
  ⇒ "把它挂起来跑"（门/语料 ✓）是我们的增量 ✓。

---

## 3. Liveness 的表示与消费（`src/Air/Liveness.zig`，2076 行 ✓）

* **表示** ✓（头注 ✓）：`tomb_bits: []usize` = **每条指令 4 bit** ✓ —— MSB = "无人引用" ✓、
  低 3 位 = 前 3 个操作数"死在这里" ✓；操作数多于 3 的指令走 `special` 稀疏表 → `extra` ✓
  （按 tag 解释 ✓：`cond_br` ✓ / `try`、`try_ptr` ✓ / `switch_br` ✓ / `loop_switch_br` ✓ / `block` ✓ /
  `asm`、`call`、`aggregate_init` = 额外 tomb 位 ✓）。
* **消费** ✓（`c.zig:424` 持有 `liveness: Air.Liveness` ✓）：`isUnused` ✓（`:3422` ✓ / `:3937` ✓ …）、
  `getBlock(inst).deaths` ✓（`:4966`/`:4975` ✓）、`getCondBr` ✓（`:5038` ✓）、
  `getSwitchBr(gpa, inst, cases+1).deaths` ✓（`:5426`/`:5465` ✓）⇒ **deaths 是"这条边造成哪些值死亡"** ✓
  ⇒ 逐边回收 ✓。
* `Air.Liveness.bpi` 被断言反向钉住 ✓（`c.zig:8593`：`operands.len <= bpi - 1` ✓）
  ⇒ **表示本身可作校验** ✓（位宽即上限 ✓）。

---

## 4. LLVM 后端的分工（`src/codegen/llvm.zig`，13729 行 ✓）

* AIR 层的 `alloc` / 需要内存的值落成 `buildAlloca` + `store`/`load` ✓（`buildAlloca` 用法见 `:7413` ✓、
  `:9835` ✓；`:9740` 有 "store operand to alloca, then load for result" 的注释 ✓）。
* **不在 AIR 层做提升** ✓：标量替换交给 LLVM 的优化流水线 ✓（本仓未显式引用相关 pass 名 ✗
  ⇒ 仅作**结构观察** ✓，不作机制断言 ✗）。

---

## 5. 对 z_lower 的教训（四类）

### 5.1 AIR 解析 / 走查 ✓

* 上游把"tag → Data 成员 → 操作数"写成**一处分派 + 一处位图** ✓（大 switch ✓ / `special`+`extra` ✓），
  与我们的 `RefWalker` + C 的 comptime 锁步 ✓ 同构 ✓ ⇒ 方向正确 ✓。
* 可借 ✓：`mustLower` 把"纯值"与"有副作用/控制流"显式分开 ✓ ⇒ 我们已有同向处理但**散在各处** ✓
  （`flatCfgCountReads` 跳 `dbg_var_*` ✓、`br.block_inst` 特判 ✓）⇒ 可选改进 = 收成**具名表** ✓
  （与 `container_fields` 同风格 ✓），让"漏一个 tag"重新变成看得见的事 ✓。
  **已落地 ✓（2026-09-21 ✓，`00e8ebdd` ✓）**：五张具名表 + `flatCfgTagIn` + 四个命名谓词 +
  构建期审计 + tag 漂移钉子 ✓ ⇒ 见 `docs/zpass-roadmap.md` §17.17 ✓。
* 反面 ✗：`unreachable` 式不变量破在 ReleaseFast 档 = UB ✗ ⇒ 我们已统一为 `log.err` + 保守动作 ✓。

### 5.2 校验 ✓

* 上游 = 逐 tag 结构校验 ✓（`checkBody` ✓）+ **独立重算的对照器**（✓ 但没接线 ✗）
  ⇒ 直接支持我们的 ① 与 ② ✓：**"独立重算再比对"是上游认得的形态** ✓，差别在**接线与门** ✓。
* `operands.len <= bpi - 1` ✓ ⇒ **表示可以承担校验职责** ✓（我们的 pc 位宽自适应 ✓ 同向 ✓）。

### 5.3 spill / 槽分析 ✓

* **逐边 death** ✓ 细于我们的**段**粒度 ✓；但我们的挂起把体切成段 ✓、环回携带让语句顺序不足 ✓
  （本轮 task C 已证 ✓）⇒ **不可照搬** ✗；可作**同段内的精度上限参考** ✓（将来可选的槽复用方向 ✓）。
* **按 `(ctype, alignas)` 复用槽** ✓ ⇒ 天然避免复用带来的错位/错对齐 ✓；我们当前是逐站点声明真实对齐 ✓
  ⇒ 若将来做槽复用 ✓，**必须沿用这个键** ✓（类型 + 对齐 ✓），否则就是新的错位来源 ✗。
* **两类槽 + 断言钉死** ✓（`assert(!f.allocs.contains(...))` ✓）⇒ 建议把"槽不得被当作 alloc 复用"这类
  不变量也做成**响亮断言** ✓（我们有 `assertAlways` 文化 ✓）。

### 5.4 local 提升分析 ✓

* 上游**不做** ✓（外包给 LLVM ✓）⇒ 我们的 C1（按需提升 ✓）是**替代品** ✓ ⇒ 判定口径必须可解释、可计数 ✓
  （census ✓ + `AllocDemote` 六原因 ✓ + 本轮新增 `missed_ref` ✓）⇒ 可观测性要求应**高于**上游 ✓。
* 可借 ✓：`isUnused` + `mustLower` = "**无人用的纯值可以不发射**" ✓；我们目前是"整 body 发射 + 槽/帧分层" ✓
  ⇒ 可选想法（**仅候选，勿随手做** ✗）：对"纯值且无人引用"的成员跳过发射 ✓，但须先证明它不影响
  站点序号 / 段映射 ✓。

---

## 6. 诚实边界 ✗

* 上游世界**没有挂起** ✓：控制流可直接用 C 的作用域/标签表达 ✓、回收靠逐边 death ✓；
  我们有**段 + 跨挂起存活** ✓ ⇒ 更粗但更保守 ✓，且"帧槽随任务值走"（`frame_off` ✓）在他们那里**无对应物** ✓。
* 它的提升是 **LLVM 的** ✓、它的校验器**没接线** ✗、它的不变量破是 **UB（ReleaseFast）** ✗
  ⇒ **都不可照搬** ✗ —— 恰好是本轮改动的对照面 ✓。

---

## 7. 可采纳清单（优先序）

| 优先级 | 动作 | 依据 |
|---|---|---|
| 高 ✓ 已落地 | 照续作计划 ① 做前置位图 ✓（`62c2d6d7` ✓）+ 照 ② 做差分审计并**接线成门** ✓（`dacd719b` ✓ 审计 → `b91ad20c` ✓ 门 —— 第二意见改为上游打印器 ✓） | `Liveness/Verify.zig` ✓（不可用 ✗）；计划档 §1 / §2 ✓ |
| 中 ✓ 已落地 | 把"必须发射 / 不计入读"的 tag 集合收成**具名表** ✓（`00e8ebdd` ✓） | `Air.zig` `mustLower` ✓ |
| 中 ✓ 已落地 | 槽分类不变量做成**响亮断言** ✓（`8e512fb9` ✓ —— 本仓无槽复用 ✗，故落点改为**帧分组边界** ✓，且它**承载**偏移导出 ✓） | `freeLocal` 的 assert ✓；`FrameLayout.audit` ✓ |
| 低（将来） | **同段内逐边死亡**的精细复用 ✓ + 按 `(类型, 对齐)` 键复用槽 ✓；纯值无人引用则不发射 ✓ | 逐边 death ✓ / `(ctype,alignas)` 空闲表 ✓ |

---

## 8. AIR 的名字与 C 后端的命名（2026-09-21 补）

### 8.1 AIR 只有编号 ✓，且打印区分两种编码 ✓

* `Air.Inst.Index = enum(u32)` ✓ = **指令槽位号** ✓；`Air.Inst.Ref = enum(u32)` ✓ = **引用编码** ✓
  （interned 的类型/常量是低段的**具名**成员 ✓，如 `u0_type` ✓ / `i32_type` ✓）。
* `Index.unwrap()`（`Air.zig`）✓：`bit31 == 0` ⇒ `.ref = 1<<31 | low` ✓、`bit31 == 1` ⇒ `.target = low` ✓。
* `Index.format`（`Air.zig`）✓：`%` +（`bit31` 为 1 时多一个 **`t`**）+ 低 31 位十进制 ✓
  ⇒ **`%12` = 引用** ✓、**`%t12` = 目标（容器：block/loop 等）** ✓。
  ⇒ **AIR 自己的打印把"引用 vs 目标"显式分开** ✓ —— 与我们 walker 里 `toIndex()` / `toIndexAllowNone()`
  的 `>>31` 判定 ✓ 是同一约定 ✓ ⇒ 那套判定**不是本仓私货** ✓。
* AIR 是 **SSA-ish**：每条指令只定义一次 ✓；但**局部变量走内存**（`alloc`/`load`/`store` ✓）
  ⇒ 在 AIR 里"变量"是**一段内存** ✓，不是名字 ✓。
* AIR dump 带 liveness 注解 ✓：`Air/print.zig:104` 的 `writeInst` 打印 `{f}{c}= {tag}(` ✓，
  `{c}` = **`!` 表示"无人引用"** ✓、空格表示在用 ✓ ⇒ 可读性靠**注解** ✓，不靠名字 ✓。
* **源码变量名不在指令名里** ✓：由独立指令承载 ✓（`dbg_var_ptr` / `dbg_var_val` / `dbg_arg_inline` ✓，
  `Air.zig:479-483` ✓），并与 `store` 同组归入"必须降"的一类 ✓（`Air.zig:1754-1761` ✓）。
* **未核实 ✗**：interned 引用（类型/常量）在 AIR dump 里的确切渲染形状（按类型名/常量值 ✓ 还是也带编号 ✗）
  —— 本轮未逐字确认 ✓，现场 `--verbose-air` 看一眼即可 ✓；**故不写死** ✗。

### 8.2 C 后端的三套名字 ✓（`codegen/c.zig`）

| 对象 | 名字 | 证据 |
|---|---|---|
| 临时槽 | **`t{d}`** ✓ | `writeCValue`：`.new_local, .local => \|i\| w.print("t{d}", ...)` ✓ |
| 槽的地址 | **`&t{d}`** ✓ | `.local_ref => "&t{d}"` ✓（解引用 `(*t{d})` ✓） |
| 参数 | **`a{d}`** ✓ | 打印 `:527` / `:3002` ✓；**声明** `w.print("{f}a{d}", .{trailing, param_index})` `:2671` ✓ |
| 切片参数 | `a{i}.array` ✓ | `.arg_array => .{ .identifier = "array" }` ✓ |
| 块标签 | **`zig_block_{d}:;`** ✓ | `lowerBlock` `:5005` ✓（`noreturn` 块不出标签 ✓） |
| 类型名 | 类型池内唯一（`CType.Pool.String` ✓） | 同一套转义渲染 ✓（`fmtCTypePoolString` ✓） |
| 函数/全局 | decl 名（`.nav` / `.nav_ref` ✓） | `CValue` ✓ |

* **关键 ✗**：`t{d}` 里的 `d` 是 **`f.locals` 的槽位序号** ✓，**不是 AIR 下标** ✓ —— 槽**会复用** ✓
  （`free_locals_map` 按 `(ctype, alignas)` ✓、`die`/`freeLocal` ✓）⇒ 同一个 `t3` 在不同语句处代表
  **不同的 AIR 值** ✓ ⇒ 调试映射只能靠**日志外化** ✓（`log.debug("%{d}: freeing t{d}")` ✓、`"allocating t{d}"` ✓）。
* **标识符消毒** ✓（`formatIdentOptions` ✓）：保留 `[A-Za-z_]` ✓；`.`→`_` ✓；首位数字与其它字符 → `_xx`
  十六进制 ✓；**保留字/危险名加 `zig_e_` 前缀** ✓（`isReservedIdent` ✓：C 的 `_`+大写/`_` ✓、关键字表 ✓、
  `windows.h` 的 `max`/`min`/`DUMMYSTRUCTNAME*` ✓）。
* **源码变量名 ✗**：C 后端**不给局部变量起源码名** ✓（`CValue` 无这种变体 ✓；`alloc` 拿到的是 `&t{d}` ✓；
  `dbg_var_*` 在 `c.zig` 里**只出现 1 次** ✓）⇒ 生成的 C 是**结构性命名** ✓。

### 8.3 对 z_lower 的四条结论 ✓

1. **`%tN` 证明"引用 vs 目标"是上游一等区分** ✓ ⇒ 我们对 `bit31` 的处理可作依据写进文档 ✓。
2. **"名字层与值层分离"是必然** ✓（一个 `t3` 先后承载多个 AIR 值 ✓）⇒ 我们对应物 = 帧槽偏移 /
   站点序号 / body id ✓ ⇒ 可观测性只能靠**映射日志/census** ✓（已有 ✓）。
3. **可借（成本极低）** ✓：AIR dump 把"无人引用"用 **`!`** 直接标在指令上 ✓ ⇒ 我们的
   `--debug-log z_lower` 行也可标注"该槽/站点是否被读" ✓。
4. **将来做槽复用的纪律** ✓：复用键 = **`(类型, 对齐)`** ✓ + **值死才回收** ✓（`freeLocal` ✓、逐边 `deaths` ✓）
   ⇒ 与 §7 低优先项一致 ✓，否则就是新的错位来源 ✗。
