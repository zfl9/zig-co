# 2026-09-18 帧最小化结项与最终版式（用户裁定 ✓）

> 用途：记下**收尾**后的最终状态 ✓ —— Task 头形态 ✓、帧版式 ✓、用词裁定 ✓、验收水线 ✓。
> 姊妹档：`docs/sessions/2026-09-18-task-frame-layout-and-roi.md`（成本账与 ROI ✓）、
> `docs/sessions/2026-09-18-handoff-night.md`（会话状态与待办 ✓）。

---

## 1. 用户裁定（2026-09-18 夜 ✓）

| 议题 | 裁定 |
|---|---|
| 保险 B（宽版 / 收窄 / 做成可证） | **① 保留宽版** ✓ —— 构造上安全 ✓，代价 ≈ 1.9 B/任务 ✓ |
| C3 投递唯一化 | **排到 C1 最后** ✓（先测 metrics ✓；它删的直投快路正是省帧槽的 ✓ ⇒ 与 C1 目标反向 ✗） |
| 是否继续帧最小化 | **收尾** ✓（剩余余地 < 2 B/任务 ⇒ ROI ≈ 0 ✓） |

## 2. 最终 Task 头（**24 字节** ✓，`@alignOf(@Task()) = 8` ✓）

**声明序**（⚠️ **不是内存偏移** ✗ —— Zig auto layout 会按对齐重排字段 ✓）：

| 序 | 字段 | 作用 |
|---|---|---|
| 0 | `userdata`（用户 `ztask_meta` 类型 ✓） | 用户载荷 ✓，`@task().userdata` 可读 ✓（**内联**在头里 ✓，非指针 ✓） |
| 1 | `entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet` | 根 actor 的**擦除地址** ✓ ⇒ 驱动不需要 spawn 链在作用域内 ✓ |
| 2 | `frame_off: u32` | 帧起始偏移（已按帧对齐补齐 ✓）—— 驱动侧**唯一无法自行推导**的量 ✓ |
| 3 | `alloc_size: u32` | 整块分配长度 —— **`free` 需要长度** ✓（`Allocator.free` 收 slice ✓，与 C 的 `free(void*)` 不同 ✓） |
| 4 | `state: union(enum)` | `running` / `yielded` / `resuming: ResumeArg` / `done: ResultType` / `canceled` ✓ |
| 5 | `canceling: bool` | 协作取消标志 ✓ |

⚠️ **auto layout 实测（本工具链 ✓）**：`entry`@0 ✓、`frame_off`@8 ✓、`alloc_size`@12 ✓、`state`@16 ✓、
`canceling`@17 ✓、`userdata`@16 ✓（零尺寸 ⇒ 与 `state` 共址 ✓）⇒ **声明序不决定偏移** ✗（编译器按对齐排序消填充 ✓）。
因此：

* 声明顺序只影响 **(a) 可读性** ✓ 与 **(b) `z_lower.zig` 的 `z_task_field_*` 索引值** ✗（换序必须同步常量 ✓）；
* **没有任何隐式 offset 依赖** ✓（已核 ✓）：Sema/pass 一律按**声明索引**生成字段指针 ✓；帧起点由
  **`abiSizeSema` 算出并写进头** ✓（驱动侧读回 ✓，不重算 ✓）；唯一字节算术是 `task_bytes + frame_off` ✓；
* 真正的危险是**索引漂移** ✗（改声明序忘改常量 ✓）⇒ 由**行为套件**（spawn/drive/cancel/回收 ✓）
  + pass 对 task 类型做的**形状检查**共同兜住 ✓；`tests/task-head-layout.zig` 只钉**预算**（`@sizeOf`/`@alignOf` ✓），
  **不钉偏移** ✗（钉偏移 = 钉编译器决定 ✗，只会带来无谓 churn ✗；该钉子已在本次当场点名一个错误推算 ✓）。

* **为什么仍是 24 字节** ✓：`frame_off` 由 `usize` 收窄为 `u32` ✓，`alloc_size: u32` 紧邻其后 ✓ ⇒
  两个 u32 恰好占满原先那 8 字节 ✓ ⇒ **总尺寸不变** ✓、尾部填充归零 ✓（头内 `canceling@0` / `state@1` 之后的
  6 B 填充照旧 ✓）。
* **为什么 32 位够** ✓：`@spawn` 在 lowering 期**就知道**帧尺寸与偏移 ✓ ⇒ 超出 u32 时**当场拒绝** ✓
  （`spawnSkip` ✓，理由串写明条件 ✓）⇒ 既无截断 ✗ 也无运行期检查 ✓。
* **释放姿势（现状 ✓）**：`free` 还需要**对齐** —— `max(@alignOf(@Task()), @alignOf(frame))` ✓ —— 而该值
  **不能**从头两个字段推出 ✓（与 `frame_off` 同因 ✓：驱动/释放侧拿不到帧类型 ✓）。
  故回收仍由调用方按 `@spawn` 的请求传对齐 ✓（见 `tests/task-alloc-count.zig` ✓）。
  *后续可选* ✓：pass 在 spawn 站**本来就知道帧类型** ✓ ⇒ 将来可合成 per-actor 的释放伴随函数 ✓，
  把"长度 + 对齐"一起封进去 ✓（本轮不做 ✓）。

## 3. 最终帧版式

```
{ pc, params, locals, spills, child }
```

* **`pc` 必为字段 0** ✓、**`params` 必为字段 `1..n`** ✓ —— 被站点**位置算术** `1 + arg_pos` 钉住 ✗
  （`z_lower.zig` 的实参写入 / callee 同址读回 ✓）⇒ 这两组**不可挪** ✗。
* 其余三组靠**记录索引**访问 ✓ ⇒ 顺序**自由** ✓；现行顺序 = 用户裁定的可读序 ✓
  （identity → inputs → 自身存储 → pass 的 parking → 被调者帧 ✓）。**已写进 `FrameLayout` doc** ✓。
* 组语义 ✓：
  * `locals` = **程序可见存储** ✓：不可留栈的局部 ✓ + 每站子结果槽（`child_r_ty` ✓）+ 每 `@yield` 结果槽 ✓；
    经**指针**存取 ✓、可多次写 ✓、地址可逃逸 ✓。
  * `spills` = **pass 为跨挂起值合成的 parking** ✓：SSA 式 ✓（定义后 `def_store` 一写 ✓、续点 `use_loads` 读 ✓）、
    用户代码不可寻址 ✓、**按定义必在帧内** ✓（无提升判据 ✓）。
* **换序对尺寸零影响** ✓（实测同关键词子集 ✓：`pc=32 params=36 locals=132 spills=12 child=40` ✓ ——
  换序前后**逐项一致** ✓；这同时验证了诊断的组边界逻辑已跟随新版式 ✓）。

## 4. 用词统一（`vars` → `locals` ✓、`spill-like` → `spills` ✓）

* **为何统一** ✓：与 **spec 帧字段名一致** ✓（`docs/zpass-final.md` 的 `{pc,params,locals,children}` ✓）、
  与架构档一致 ✓（`docs/unified-frame-and-lowering.md` = `pc / params / spills / child` ✓）；
  且 `spills` 是 **LLVM/GCC 的正统词** ✓（LLVM `CoroSplit` / `coro.suspend` 的 spill/reload 清单 ✓；
  GCC 协程帧里"必须活过挂起点的变量" ✓）。
* **`spill-like` 的 `-like` 是多余的谨慎** ✗：它把三类生产者（cond 站结果 ✓ / 值溢出 ✓ / 循环跨界 ✓）当成
  "像 spill 但不完全是" ✓ —— 而在 LLVM 协程模型里**这三类都算 spill** ✓ ⇒ 去掉 `-like` ✓。
* **`promote` 不宜作组名** ✗：LLVM 的 **promote = mem2reg / SROA = 把槽消掉** ✓（与本组**方向相反** ✗）；
  spec 里的 `promotes` 是**提升规则的概念名** ✓（§3 / §7 ✓）而非帧组名 ✓ ⇒ spec 保留 ✓、代码取 `locals` ✓。
* 代码侧连带 ✓：`appendLocal` / `appendSpill` / `has_locals` / `has_spills` / `localBase` ✓；
  诊断行 `flat cfg frame bytes: pc=… params=… locals=… spills=… child=… total=…` ✓（工具 `frame-bytes-census.py` 同步 ✓）。
* 历史档（更早的会话记录 ✓）保留当时用词 ✓，仅加注 ✓（不改写历史 ✓）。

## 5. 本轮改动与验收

* **改动** ✓：`Task.frame_off: u32` + 新增 `Task.alloc_size: u32` ✓；spawn 侧写两个字段 + u32 范围拒绝 ✓；
  驱动侧 `u32 load → intcast usize → ptr_add` ✓；帧组序 `{pc, params, locals, spills, child}` ✓；用词统一 ✓；
  钉子用例两个 ✓（`spawn-align-request.zig` ✓、`task-alloc-count.zig` ✓ —— 两者都以**计数分配器**为裁判 ✓，
  断言 `alloc_size == 该次分配请求长度` ✓）；普查工具 ✓。
* **水线** ✓：tests **484/484** Debug ✓ + **484/484** ReleaseFast ✓（版式 + ABI 改动 ⇒ 双模式各证一次 ✓）；
  reject **42/42** ✓ + 三关（annotation ✓ / guard coverage `gaps=0` ✓ / audit `0 findings` ✓ / Data-FieldEnum 锁步 ✓）；
  形状矩阵 **156/156** ✓。
* **诊断实证** ✓：帧字节分解在新组序下逐项不变 ✓（见 §3 ✓）。

## 6. 下一项（按建议顺序 ✓）

1. **ABI 视图收敛（方案 2 ✓）**：`Type` 层加 Actor ABI 三元组视图 ✓ + 收敛 `llvm.zig` 四处窄化补丁 ✓
   （`:2632 z_start` ✓、`:12948 z_skip` ✓、`:9808-9818 is_user_arg + undef` ✓、`:1540-1547 z_total_args` ✓）；
   **不碰 `FuncType.param_types`** ✗（与泛型实例身份共用字段 ✓）。低风险清理 ✓。
2. `log.debug` 逐条甄别 ✓ —— 决定哪些诊断长期保留 ✓（帧字节行与 `no_segment` 点名行建议留 ✓）。
3. **C3 投递唯一化** ✓ —— 排 C1 最后 ✓，先测 metrics ✓。
4. 保险 B **宽版保留** ✓ ⇒ 无需再动 ✓（将来若要压帧，唯一杠杆在此 ✓）。
