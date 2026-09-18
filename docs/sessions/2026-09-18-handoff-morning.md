# 2026-09-18 晨间交接（家里机器 → 公司机器）

> 用途：**换机接续**。家里机器（`/home/zfl9/zig-co`）本夜（09-17 夜 → 09-18 凌晨）的全部状态、
> 证据、待拍板项与纪律，让公司机器（`/root/zig-co`）能**不看聊天记录**直接开工。
> 配套阅读：`docs/zpass-final.md`（spec ✓ 最高优先级）、`docs/zpass-roadmap.md`（现状与待办 ✓）、
> `docs/zpass-open-issues.md`（活台账 ✓）、`docs/sessions/2026-09-17-handoff-evening.md`（当晚施工图 +
> **§0 最新简报** + §7/§8 逐段落地记录 ✓）。

---

## 1. 仓库与工作区状态

* **路径**：家 = `/home/zfl9/zig-co`；公司 = `/root/zig-co`；同一远端 `github.com:zfl9/zig-co` ✓。
* **`HEAD = origin/master = a0709633` ✓ 已推送 ✓**；工作树 **CLEAN** ✓（仅剩本文这一次提交 ✓）。
* **本夜 6 个提交**（旧 → 新 ✓）：

| 提交 | 类型 | 内容 |
|---|---|---|
| `3dc37960` | fix | **规则层回退**：`z_fn` 由 `@yield`/`z_call` 定义 ✓，`@spawn` 只是普通原语 ✓（用户裁定 ✓）；补 5 个 comptime 拒因 + 1 个“任意位置”正向钉 ✓ |
| `3e54b859` | fix | **b1 对齐**：`spawn_alloc` 增对齐实参 ✓ ⇒ 分配基址按 `max(alignOf(Task), alignOf(frame))` 对齐 ✓（新钉 `spawn-align-request` ✓）|
| `8a3ef7eb` | docs | b1 落地记录 + 帧偏移待决三选项 + metrics 基线 ✓ |
| `0112bb8f` | refactor | **死码清理**：删 15 个退役声明 ✓（含递归自调的 `loadTailRefOk` ✓），净 −279 行 ✓ |
| `70f91d8d` | docs | 死码清理入档 + 扫描器局限回写 ✓ |
| `a0709633` | docs | 晨间简报 + 水线刷新 + C1/C3 行更新 ✓ |

* **本地二进制版本串**：`0.15.2+ztask.45a2c32af2316a7082e92cee0ee340d1157765adfee2162fd5d685fe9375242e`
  （= 删码后那次**增量**构建 ✓；之后只改过文档/工具注释 ✗ ⇒ 无需重建 ✓）。
  **注意**：版本串是**源码内容指纹** ✓ —— 公司侧同步后若 **stale 守卫**报警 ⇒ 跑一次 `./work/build.sh`（**无参数** ✓）
  即可；**不要拿指纹对账** ✗（权威判据永远是 stale 守卫 ✓）。
* **其它分支**：**已于 2026-09-18 全部删除 ✓**（远端 + 本地 ✓，仅保留 `master` ✓ —— 与本项目上一轮清理口径一致 ✓，
  见 `docs/zpass-open-issues.md:821` ✓）。两者相对 `master` 各带 1 个**未合并**提交 ✓，均为**已被取代的现场** ✗：
  * `c7286f3a`（旧 `wip-drain-crash` / `wip-drain-snapshot` **同点** ✓）= cancel-drain 的**旧未验证实现**
    （6 文件 321+/55−，基于 `d4ba5650` ✓）⇒ 已被 `bf41fef1` 的正式落地取代 ✓（G6 已毕业 ✓），只剩**设计参照**价值 ✓。
  * `b1a82582`（旧 `wip-drain-bisect`）= item 18 的**二分现场**（AstGen/Sema 挖空 ✗ = 人为损坏的树 ✓，**不是修复** ✓）。
  * 两者的**结论与二分结果**均已入档 ✓（`docs/zpass-open-issues.md` 的 item 18 段 ✓、`:967-969` ✓）
    ⇒ 删分支**不丢线索** ✓；若他日要重跑 item 18 二分，按 `docs/sessions/2026-09-17-cancel-drain-namespace-scan-crash.md` 重现即可 ✓。
  * ⚠️ 删除后若要取回旧对象，只能靠 GitHub 侧 dangling object（按 SHA ✓，**不保证长期存在** ✗）。
* **本夜新增文件**：`tests/spawn-align-request.zig` ✓、`tests/spawn-anywhere-plain-fn.zig` ✓、
  `tests-reject/rej-{yield,task,spawn,resume,cancel}-in-comptime.zig` ✓（5 个 ✓）。

---

## 2. 水线（最新实测 ✓）

| 套件 | 结果 | 命令 |
|---|---|---|
| `tests/` | **475/475** ✓（Debug ✓ + **ReleaseFast 475/475** ✓）| `./work/run-tests.sh` / `ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` |
| 形状矩阵 | **156/156** ✓（156 种形状全部可下降 ✓）| `python3 work/tools/gen-shape-matrix.py run` |
| `tests-reject/` | **42/42** ✓ + 注解检查 `matched=43 mismatch=0 noann=0` ✓ | `./work/run-reject.sh` |
| 守卫覆盖 | `gaps=0` ✓（`guards=30 covered=25 allowlisted=5`）| 同上一并跑 ✓ |
| 借用审计 | `audit done: 0 findings (56 impure scopes)` ✓ | 同上 ✓ |
| Data/FieldEnum 锁步 | `PASS: ... (25 fields, 25 members)` ✓ | 同上 ✓ |
| `tests-bug/` | **0** ✓ | — |
| `tests-probe/` | **0** ✓ | — |

**沿革** ✓：466（09-17 晚）→ 468（B1 终态取消）→ 472（`error_union` 值跨挂起）→ 473（item 22 结项）→
474（原语位置覆盖面）→ **475**（b1 对齐 + `spawn-align-request`）。

---

## 3. 本夜落地详情

### 3.1 `3dc37960` 规则层回退：`@spawn` 不是定义性原语 ✓

**用户纠正** ✗⇒✓：`@spawn`/`@resume`/`@cancel` 是**普通原语**（无挂起语义 ✓，可在**任意**代码处使用 ✓，含普通 `fn` ✓）；
**只有** `@yield`/`z_call`/`@task()` 限在 `z_fn` 内且禁在 comptime 块内 ✓。
**spec 依据**：`docs/zpass-final.md:66-71`（原语表：`@spawn`/`@resume`/`@cancel` 可用位置 = **任意** ✓）、
`:57-59`（**comp = 含 `z_call`**、**leaf = 含 `@yield`**、混用 = 编译错 ✓）⇒ **`z_fn` 的定义即“含 `@yield` 或 `z_call`”** ✓
⇒“只含 `@spawn`”的体**不是** z_fn ✗，它就是普通 `fn` ✓。

**已回退** ✓：分类门回 `!has_yield and !has_call` ✓、诊断文案回 `z_fn must contain z_call or @yield` ✓、
删掉 `ZFnScope.has_spawn` + `zNoteSpawn` + 其调用点 ✓、两处拒因注解回退 ✓
（`tests-reject/rej-zfn-empty.zig` ✓ / `rej-zcall-in-plain-fn.zig` ✓）、两个按错误语义写的用例改为 spec 合法形状 ✓
（各加一个 `@yield` ✓：`tests/zfn-loop-spawn-pool.zig` 的 `mid` ✓、`tests/cancel-after-done.zig` 的 `driver` ✓ ——
场景不变 ✓，反而成为**新覆盖**：叶子 actor 既自己挂起、又在循环里 spawn/驱动子任务 ✓）。
**保留**：**actor 路由** ✓（`zLowerFnBody` 第三条 `if` ✓）—— 它才是 D2 的真缺口 ✓（z_fn 体内含
`@spawn`/`@resume`/`@cancel` 时需先展开标记再走统一发射器 ✓）。

**测试覆盖面补齐** ✓（用户要求 ✓）：代码侧 `Sema.zGuardRuntime`（`Sema.zig:7171` ✓）其实**五者全覆盖** ✓
（`@yield:7182` ✓、`@task:7240` ✓、`@resume`/`@cancel:7285` ✓、`@spawn:~7488` ✓，且都是处理器**第一条**语句 ✓）
⇒ 缺的只是 test ✗ ⇒ 新增 `tests-reject/rej-{yield,task,spawn,resume,cancel}-in-comptime.zig` ✓
＋ `tests/spawn-anywhere-plain-fn.zig` ✓（**普通 helper 函数**里 spawn/resume/cancel ✓ = “任意位置”在非 root 深度的钉 ✓）。
**写这类用例的两个坑** ✗✓：① comptime 块必须在**被 main spawn 的 z_fn 体内**（否则惰性分析 ⇒ 错误根本不出现 ✓）；
② `@resume(x, .{})`/`@cancel(x, .{})` 的实参要先能过类型检查 ⇒ 用例需声明
`pub const ztask_meta = struct { pub const ResultType = ...; pub const ResumeArg = struct {}; };` ✓，否则首错会落在实参上 ✗。

### 3.2 `3e54b859` b1：分配基址按类型对齐 ✓

**问题**：一次分配同时放 **Task 头** + **尾随的 frame** ✓；头经 `*Task` 访问、帧经 `*frame_ty` 访问 ✓，
两种**指针类型本身就声称自然对齐** ✓；而 `spawn_alloc` 原来是 `a.alloc(u8, n)` ✓ ⇒ 只保证**1 字节**对齐 ✗
⇒ IR 层过声称 = UB ✗（LLVM 可能发对齐访存/原子 ✗；x86 侥幸 ✓，ARM/RISC-V 致命 ✗）。

**改法（用户批准取 b1 ✓）**：

1. `work/zig-src/lib/std/ztask.zig:26` ✓：`spawn_alloc(a, n, align_bytes: usize) error{OutOfMemory}![]u8`，
   内部 `a.rawAlloc(n, mem.Alignment.fromByteUnits(align_bytes), @returnAddress()) orelse return error.OutOfMemory; return ptr[0..n];` ✓。
   **为何 `rawAlloc` 而非 `alignedAlloc`** ✗✓：`alignedAlloc` 的对齐参数是 **comptime** ✗ ⇒ 只能“取固定上限 N”（不健全 ✗，
   任意 2 的幂对齐都存在 ✓）或“新增超高对齐=编译错”（新语义限制 ✗）；`rawAlloc` 的对齐是**运行期** `Alignment` ✓
   ⇒ 无需上限 ✓、无需新限制 ✓。
2. `work/zig-src/src/Sema.zig:7555` ✓：`var sa_args_buf: [3]Air.Inst.Ref = .{ alloc_ref, .zero_usize, .one_usize };`
   ⇒ Sema 发 `spawn_alloc(alloc, 0, 1)` ✓，**尺寸与对齐都作占位** ✓，pass 回填 ✓（与尺寸同一套机制 ✓）。
   **为何占位用 `1` 而非 `0`** ✗✓：`Alignment.fromByteUnits(0)` 会断言 ✓ ⇒ 万一某条 decline 让占位值留在树里，
  用 1 是合法值 ✓、用 0 是 UB ✗。
3. `work/zig-src/src/z_lower.zig` ✓（`expandSpawnOne` `:2774` ✓）：
   * 算 `task_align = task_ty.abiAlignment(zcu)` ✓、`frame_align = frame_ty.abiAlignment(zcu)` ✓、
     `alloc_align = @max(task_align, frame_align)` ✓；
   * 回填 `extra_items[alloc_call_payload + 3] = @intFromEnum(alloc_align_ref);` ✓（`:3047` ✓），
     并把 alloc 形状校验从 “exactly 2 args” 改成 **3** ✓（否则 pass 直接 decline ✗）；
   * **`total` 仍是 `task_size + frame_size`** ✓（b1 不膨胀请求尺寸 ✓ ⇒ spec `:393` 的记账口径不变 ✓）。
4. 矩阵工具 `work/tools/gen-shape-matrix.py` ✓：`FRAME_RE`（`:403` ✓）改为同时捕获 **尺寸 + 对齐** ✓，
   `metrics.tsv` 新增 **`alloc_align`** 列 ✓（`:416` ✓）—— 这一步**必须做** ✗：旧正则会因为多出的第 3 实参
   **匹配不到** ✗ ⇒ “帧尺寸”指标会**静默失真为 0** ✗。

**实测证据** ✓：

* 新钉 `tests/spawn-align-request.zig` ✓（记账分配器记录对齐 ✓、并**真的**用 `page_allocator.rawAlloc(len, ptr_align, ret_addr)`
  兑现 ✓），输出 `allocs=1 align=16 task_align=8 vec_align=16` ✓ —— 请求 = `max(8,16) = 16` ✓、返回基址真 16 对齐 ✓。
* 矩阵 metrics ✓：**标量族请求 8** ✓、**向量族请求 16** ✓（如 `switch-arms--vector` 68/16 ✓）。
* `tests/task-alloc-count.zig` ✓：`calls=1 len=32` ✓ ⇒ u32 结果的 **Task 头 = 24 字节**（32 − 帧 8 ✓）。

**刻意未做 ✗（架构选择 ⇒ 等你拍 ✓，见 §4.1）**：**帧的起始偏移**仍是 `task_size`（未 padding ✗）⇒
**帧内槽位**只有字节对齐 ✓（`unalignedPtrType`（`:4908` ✓）与 tripwire（`flatCfgVerifyBody` `:4695` ✓）**原样保留** ✓）。
**保留**：`spawn_alloc` 仍返回**分配自身基址** ✓ ⇒ “把任务指针 `@ptrCast` 回字节切片即可回收”这条既有姿势继续成立 ✓
（`tests/task-alloc-count.zig` 就是这么干的 ✓，未来 `spawn_free` 也能与 `spawn_alloc` 对称 ✓）。

### 3.3 `0112bb8f` 死码清理：15 个退役声明 ✓

删掉（净 **−279 行** ✓）：`ZArmSite`、`ZSwitchArmSite`、`ZSwitchSite`、`ZLoopSite`、`ZEarlyExit`、`ZEarlyRet`、
`NestedExit`、`RetDispatch`、`ZSpillUse`、`ZSpillMark`、`CatchJoin`、`isAnyDbgDecoration`、`isDbgDecoration`、
`FindWalker`、**`loadTailRefOk`** ✓；并把已空的 `Part 10` 节标题收敛 ✓（该节仍有活成员 `decodeStationSite` ✓）。

**方法论（重要 ✓）**：扫描器 `work/tools/dead-decl-scan.py` 报的是“**名字只出现一次**”的**不动点** ✗ ——
它**不是可达性** ✗ ⇒ `loadTailRefOk` **只被自己递归调用** ✗ ⇒ 扫描器看不见它是死的 ✓，
而 `FindWalker`/`isAnyDbg` 两谓词**只被它用** ✓ ⇒ 三条一起被误判为“活” ✗。
⇒ 本轮做法：**顺使用者链手工回溯 ✓，再用编译器判决** ✓（删后 `./work/build.sh` 通过 ✓ = 15 个确为死 ✓；
扫描器随即报 `dead (0)` ✓）。该局限已写进工具 docstring ✓（正解 = 以**可达性**替代名字计数 ✓）。
**注意**：`z_lower.zig` 里还有若干**悬空注释块** ✗（描述已删函数 ✓，如 “Expand the pure-forwarding compositor …” ✓）
—— 未在本轮处理 ✓，列为后续小清理项 ✓。

### 3.4 文档提交 `8a3ef7eb` / `70f91d8d` / `a0709633` ✓

b1 落地记录 + 帧偏移三选项 ✓、死码清理与工具局限 ✓、交接 §0 晨间简报 + 水线刷新 + 路线图 C2/C3 行 ✓。

---

## 4. 待你拍板（两项，都属于“架构选择” ⇒ 本夜未动 ✗）

### 4.1 帧起始偏移（b1 的剩下一半 ✗，最高优先）

**现状**：帧起点 = `task + @sizeOf(@Task())` ✓（`z_lower.zig:2943` ✓ 与驱动侧 `:2216` ✓ 两处一致 ✓）
⇒ 帧的对齐 = `task_size` 与 `frame_align` 的关系 ✗ ⇒ 实测 u32 结果时 `task_size = 24` ✗、向量帧要 `16` ✗
⇒ **24 mod 16 = 8** ✗ ⇒ 向量帧恰好落在错 8 字节处 ✓（现由“字节对齐声明”兜住 ✓ ⇒ 不现形 ✓，但**用户对帧内局部量取址**
得到的过对齐指针仍是谎言 ✗，`vector-value-cross` 一类 ✓）。

**硬约束（本夜新查明 ✗）**：**驱动层只能从任务指针复算帧** ✓ —— `@resume`/`@cancel` 不知道被调者的帧类型 ✗
（同一个 `@Task()` 类型可被**同签名的不同 actor** 共用 ✓），现有实现因此从 `task_size` 复算 ✓
（`z_lower.zig:2216` 处注释原文：*“frame_ty irrelevant, Task size self-sufficient”* ✓）
⇒ **帧偏移只能是 Task 类型的函数** ✗，不能依赖帧自身的对齐 ✗。

**三选项**：

1. **给合成的 `Task` 加一个字段**（如 `frame_align` 或 `frame_off` ✓）：spawn 写 ✓、drive 读 ✓
   ⇒ 帧偏移可任意对齐 ✓ ⇒ 完成后**槽指针可恢复自然对齐** ✓、可退掉 `unalignedPtrType` 与 tripwire ✓
   （真正的减法 ✓）。代价 = Task ABI 多一字段 ✗（生成式 ABI ✓，`@sizeOf` 记账自动吸收 ✓；spec 需同步一句 ✓）。
2. **隐藏尾指针的“中位语义”改为“任务基址”** ✓：由**被调者**自行推导帧 ✓（它知道自己的帧类型 ✓）
   ⇒ 驱动侧反而**更简单** ✓（少一次偏移运算 ✓）。代价 = 改 ABI **语义** ✗ —— 与你早先“外层 ABI 仍是
   `task/frame/result` 三尾指针”的裁定**精神相左** ✗ ⇒ 我不推荐 ✗。
3. **维持现状** ✗：帧内槽位继续只声称字节对齐 ✓（sound ✓、只是保守 ✓）。代价 = 用户级过对齐指针仍是谎言 ✗。

**我的倾向：选 (1)** ✓ —— 它保住现有 ABI 语义 ✓、代价仅一字 ✓，并且**完成后能顺手把 §3.2 里刻意保留的
保守声明全部退掉** ✓（这是真正的收敛 ✓）。

### 4.2 投递机制唯一化（已并入 C1 ✓）

**你的裁定** ✓：不做独立决策 ✓ ⇒ **并入 C1** ✓，用 `python3 work/tools/gen-shape-matrix.py metrics` 的**实测数据**拍 ✓
（矩阵已新增 `alloc_align` 列 ✓，measure 口径可直接沿用 ✓）。
现状 = `MarkerTarget` / `flatCfgStoreDeliveryOk` / `flatCfgDirectDeliveryOk` / `dropped_store` ≈ **百行** ✓
（快路 = 站结果**恰一个消费者且是投递形状** ⇒ 子任务直接写终点 ✓、不占帧槽 ✓）；
删掉它 ⇒ 机制唯一 ✓ 但每站结果都要占帧槽 ✗。**判断依据就是 metrics 的 `frame_bytes` / `actor_insts` 对比** ✓。

---

## 5. 已核实为“文档滞后于现状”的项（本夜实测 ✓，无需开工 ✗）

* **B3（陈旧断言）** ✅：`tests/zfn-erru-cancel.zig` ✓ 与 `tests/cancel-basic.zig` ✓ **早已**断言 `.canceled` ✓
  且带“读非活跃联合字段会得 0xAA”的理由注释 ✓；全库 `.done` 读取复查 ✓ 都发生在**正常完成**的任务上 ✓
  （`tests/cancel-in-loop.zig:5` 还留了警示注释 ✓）⇒ **本项无需再动** ✗。
* **B4 / item 10** ✅：台账早记“item 12 清掉后已无此崩 ✓ + **已加纵深防御**（`directReturn = isNextRet(...) and self.ret_ptr != .none`）” ✓
  ⇒ 路线图原行是**陈旧误读** ✗ ⇒ 已就地更正 ✓（当年 ReleaseFast 472/472 ✓ 佐证 ✓）。
* **教训（本夜值了四次 ✓）**：**先实测、再看文档** ✓ —— A1/A2、B3、B4、item 24 都是“文档写待办/待裁定 ✗，代码其实早已完成 ✓”。

---

## 6. 刻意未做 / 建议起点

1. **§4.1 帧偏移** ✓（最高优先；拍定即可开工 ✓）。
2. **B2 函数末关卡 / drain** ✓ —— 设计已定 ✓、**接力卡已写全** ✓（见 `docs/sessions/2026-09-17-handoff-evening.md` **§8.2** ✓）：
   前置 = site 锚冲突 ✗（推荐给 `.z_defer_drain` 载荷加 `is_fn_end` 区分字段 ✓）；5 个施工点 ✓、4 条验收 ✓（含
   **标签分层**防 defer 双跑 ✓）；纪律：两表锁步 ✓、改 `Zir.zig` ⇒ 清空全部 Zig 缓存 ✗。
3. **C1（按需 spill + 帧最小化）+ C3（投递唯一化）** 合并批次 ✓ —— 最大收益块 ✓，先用 metrics 固化基线 ✓。
4. **低优先** ✓：切片 ②（裸顶层 `switch_br`，`tests/taggedunion-local-cross.zig` ✗，需 A/B/C 拍板 ✓）、
   T2.5（`z_call` 方法语法 ✓ 已批但延后 ✓）、F2/F5 ✓、F② 回退健康测量 ✓、
   把 `Zir.Inst.Tag` 布局纳入 ZIR 缓存/序列化键 ✓（能根除“改 `Zir.zig` 后必须清缓存”这一最阴的坑 ✗）、
   `z_lower.zig` 悬空注释块清理 ✓（§3.3 末 ✓）。

---

## 7. 本夜新增的纪律与教训（可直接复用 ✓）

1. **两张不同的表** ✗✓：**“哪几个原语定义一类函数”**（`@yield`/`z_call` ⇒ `z_fn` ✓）与
   **“哪些原语能用在哪里”**（`@spawn`/`@resume`/`@cancel` = 任意 ✓）是**两张表** ✗ ⇒ 改分类/准入前**先读 spec 原语表** ✓；
   语义变更**先停下讨论** ✓（标 `pending veto` 不能替代请示 ✗）。
2. **`./work/build.sh` 无参数** ✓ = 自动选择（bootstrap 树齐备 ⇒ **增量** ✓，按**文件内容**做缓存键 ✓，
   改 `lib/std/**` 也是增量 ✓）；`--full` 只在 **bootstrap 链**变化（`CMakeLists.txt` ✓、`zig1.wasm` ✓、`src/*.cpp` ✓、
   新语法超出 zig1.wasm 理解力 ✓）或**首次构建**时需要 ✓（它顺带清两个缓存 ✓）。
3. **死码扫描器 = 名字计数 ≠ 可达性** ✗ ⇒ **递归自调**会保住一个死函数 ✓、并让它用到的名字“看似还活” ✗
   ⇒ **手工回溯使用者链 + 编译器判决** ✓。
4. **诊断指标的正则必须与 IR 同步** ✗✓：`gen-shape-matrix.py` 的 `FRAME_RE` 若不跟着 `spawn_alloc` 的实参个数走，
   指标会**静默失真** ✗（不是报错 ✓）⇒ 改 IR 形状时**同时**检查指标抓取 ✓。
5. **`Alignment.fromByteUnits(0)` 会断言** ✗ ⇒ 对齐类占位一律用合法值（如 1 ✓）。
6. **`edit` 工具是整调用原子** ✗✓：任一条 `oldText` 不匹配 ⇒ **本次调用一条都不落** ✓（本夜那次“标题写错”被整体拒绝 ✓，
   没有半成品 ✓）⇒ 大改动后**必须核对“替换了几块”** ✓ 与 `git diff --stat` ✓；锚点尽量用**读出来**的原文 ✓
   （文件名/标题凭记忆容易错 ✗）。
7. **一次 bash 只做一种任务** ✗ —— 本夜**又踩了** ✓（`ls … && ls …` ✓、`grep … && grep …` ✓、`git status && git log` ✓）
   ⇒ 已记入交接自警 ✓：`build`/`run-*`/`ast-check`/`git`/文件操作**不得串联或并联** ✓，**判成败只认脚本自身摘要** ✓。
8. **测试即规约** ✓：B3 核实后**不改测试** ✓（它们本来就是对的 ✓）；改测试只有两种合法理由 ✓：
   用户确认的产品裁定 ✓、或可举证的 stale（规格被取代 ✓，需在注释与台账写明 ✓）。

---

## 8. 命令与工具速查

```bash
# 构建（无参数 = 增量 ✓）
./work/build.sh

# 单文件语法自检（注意：只收一个文件 ✓）
./zig ast-check work/zig-src/src/Sema.zig

# 套件（kw-filter ✓；全量留给编译器源码改动 ✓）
./work/run-tests.sh [kw]
ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh      # 里程碑：ReleaseFast（与 Debug 是两类证据 ✓）
./work/run-reject.sh [kw]                            # 含注解检查 + 守卫覆盖 + 借用审计 + 锁步 ✓
./work/run-probe.sh [kw] ; ./work/run-bug.sh [kw]    # 两个池子现在都是 0 ✓
python3 work/tools/gen-shape-matrix.py run           # 形状矩阵 156 ✓
python3 work/tools/gen-shape-matrix.py metrics       # 帧尺寸/对齐/指令数基线 ✓（C1 用 ✓）

# 诊断（env ✓）
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh <kw>   # decline step / 站点细分 ✓
ZIG_CO_ZFLAGS="--verbose-air" ./work/run-tests.sh <kw>         # AIR 形状 ✓
ZIG_CO_ZFLAGS="--verbose-llvm-ir" ...                          # IR（metrics 用的就是它 ✓）

# 工具 ✓
python3 work/tools/dead-decl-scan.py work/zig-src/src/z_lower.zig [--base <rev>]
python3 work/tools/check-air-view-liveness.py ...               # R5 陈旧视图 ✓
```

* **日志目录**：`work/log/run-tests-<stamp>/`（`matrix.log` ✓ + 每例 `t_<case>.c.log` / `.r.log` ✓）、
  `run-gen-<stamp>/`（含 `metrics.tsv` ✓）、`run-reject-<stamp>/`、`build-<stamp>.log` ✓。
  ⚠️ **下次运行会清掉旧目录** ✗ ⇒ 需要的数据（如 census/metrics ✓）必须**同轮取走** ✓。
* **别用 `> /dev/null` 掩盖 rc** ✗；`run.sh` 是 engine ✓，直接调它时必须带
  `ZIG_CO_SUITE_DIR`/`ZIG_CO_SUITE_MODE` ✓。
* **日常只跑 Debug** ✓；ReleaseFast 只在里程碑 ✓（放宽准入、动 AIR 合成、对齐类改动 ⇒ **双模式各证一次** ✓）。

---

## 9. `z_lower.zig` 关键锚点（行号随版本漂移 ✗，以下是 `a0709633` 处的实测值 ✓）

| 符号 | 行 |
|---|---|
| `FrameLayout` / `tupleType` | `493` / `633` |
| `emitFrameAccess` | `654` |
| `driveActorInner`（驱动侧帧偏移 `frame_off_ref`）| `2187`（`:2216`）|
| `expandResumeOne` / `expandCancelOne` | `2644` / `2667` |
| `expandSpawnOne` | `2774`（帧偏移 `:2943` ✓、对齐回填 `:3047` ✓）|
| `flatCfgSpillAnalyze`（值类型白名单 ✓）| `3672` |
| `flatCfgVerifyBody`（**槽对齐 tripwire** ✓）| `4695` |
| `unalignedPtrType`（槽指针 = 字节对齐 ✓）| `4908` |
| `flatCfgEmitPlan`（帧版式唯一构造点 ✓）| `4934` |

其它文件的锚点 ✓：`Sema.zig` `sa_args_buf :7555` ✓、`zGuardRuntime :7171` ✓；
`lib/std/ztask.zig` `spawn_alloc :26` ✓；`work/tools/gen-shape-matrix.py` `FRAME_RE :403` ✓。

---

## 10. 恢复路径（万一）

1. `git fetch origin && git log --oneline -1 origin/master` ⇒ 期望 **`a0709633`** ✓。
2. `git merge --ff-only origin/master` ✓（本地无未推送提交时 ✓）。
3. `./work/build.sh`（无参数 ✓）—— **仅当** bootstrap 链变化或首次构建才 `--full` ✓。
4. 跑 §2 五项水线 ✓；若 stale 守卫报警 ⇒ 说明二进制与源码不同步 ✓ ⇒ 重建即可 ✓（**别对指纹** ✗）。
5. 真要回退本夜改动：`git revert 3e54b859` ✓（b1 对齐）与 `git revert 3dc37960` ✓（规则层回退本身**不要**再反转 ✗ ——
   它已按 spec 与用户裁定定型 ✓）；`0112bb8f`（删死码）**不要**回退 ✓（无行为面影响 ✓）。
