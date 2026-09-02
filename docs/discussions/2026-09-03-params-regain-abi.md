# 决策：保留 M1 双参数化 —— 方向 B（参数回归 ABI）否决的完整论证

> 日期：2026-09-02 深夜 → 2026-09-03 凌晨 · 分支 `z-architecture-lazy-frame`
> 状态：**定案——保留 M1 历史设计（用户最终拍板）**。本文档记录方向 B 的
> 探索全过程与否决理由，避免未来重复此探索。
> 关联：`docs/discussions/2026-08-25-m1-frame-task-rework.md`（M1 原文）、
> `docs/discussions/2026-09-02-astgen-zfn-hidden-params.md`（AstGen 隐式参数后移）、
> `docs/discussions/2026-09-02-zig-0101-async-deepdive.md`（0.10.1 参照）。

## 0. 结论一句话

**保留 M1**：z_fn 用户参数不进 ABI，调用点全量 store 进 frame.params 槽。
"用户参数回归 ABI + 按需 spill"（方向 B）在 ABI 双参约束下不可行——用户参数
没有 ABI 位，actor 首段读参数唯一通道就是帧，全量 store 是必然。

## 1. 方向 B 的提出（最初动机）

用户观察：params 与 locals 本质无区别，都可视为 locals，共同参与 spill
机制；某些参数只在 first yield 前用一下，无脑 store 到 frame.params 槽
纯属浪费；frame.params 或可删除由 frame.locals 覆盖。且 M1 的 AstGen 隐式
参数注入、`-2`/`[2..]`/`j % len` 偏移 hack 不干净，希望回归 Zig 原生函数
模型（方便 port 新 zig）。

## 2. 探索过程（决策依据）

### 2.1 已确认的架构事实
- M1 ABI：actor = `fn(task: *@Task(), frame: *Frame(f)) u8`，fn type 只含
  2 个 *anyopaque；用户参数经 frame.params 槽传递（调用点 store，actor
  内 zReloadUserParams 读）
- 重入路径（@resume / z_call 重放）只传 (task, frame) 2 实参——调度器
  没有用户参数值
- LLVM 后端（唯一活跃后端）：z_fn = 单函数 + computed goto（blockaddress
  + indirectbr），每次 resume 是独立函数调用，参数 SSA fresh；x86_64/
  riscv64 CodeGen.zig 只是保留参照（已瘦身出编译产物）
- 入口 dispatch 已存在：每次进入（首调/重入）重跑入口，按 frame.index
  computed-goto 跳到对应段

### 2.2 方向 B 的核心障碍（用户最终确认）
方向 B 想让用户参数"正常参与 ABI"，首段直接用 ABI 值、只 spill 跨挂起者。
但 M1 的 ABI 是双参 (task, frame)——**用户参数没有 ABI 位**。因此：

- **不跨挂起的参数**：actor 首段要读它，但 ABI 上没有它的位置 → 唯一通道
  是帧 → 调用方必须 store
- **跨挂起的参数**：同样必须 store（持久）

→ **调用方无法区分"只 store 跨挂起者"**——全量 store 是双参 ABI 约束下的
必然。"按需 spill"必须以"用户参数有 ABI 位"为前提，而给 ABI 位又引出
重入问题（见 2.3）。**论证闭环：M1 全量 store 无可优化空间（在双参 ABI 内）**。

### 2.3 若强行给用户参数 ABI 位（方向 B 的各种形态）
- **选项 2'（单函数 + 重入传 undef 占位）**：fn type = [task, frame,
  user...]，@resume/z_call 重放调用要填满 N 个实参（undef）。LLVM IR 层
  函数声明 N 参则调用必须给 N 实参；undef 实参可能接近零成本但不保证，
  ABI 位仍占。改动量中（Sema 参数处理 + 调用点 + spill），codegen 几乎
  不动。
- **选项 5C（LLVM coroutine 式拆 ramp/resume）**：ramp 带用户参数、resume
  只带帧指针。但 LLVM coroutine 的拆由 coro-split pass 做；我们自管帧 +
  computed goto 是自包含方案。Sema 层拆多函数 = AIR 发射重构（千行级），
  引 coro intrinsics = 推翻自管帧依赖 LLVM pass。成本高、收益低。
- 两者都推翻 M1 的核心权衡（帧自包含、ABI 稳定），且收益（省 N 次首调
  store / 少传 undef 位）在 328/0 稳定体系前不成比例。

### 2.4 附带决策（探索中确认的独立项）
- **6.1 类型化 ABI 参数（*@Task()/*Frame(f) 替代 *anyopaque）**：方向 B
  否决后此议不再适用（ABI 保持 *anyopaque 双参）。但"类型信息有用、
  *anyopaque 不安全"的观察仍成立——可作为 M1 内的独立改进评估（把 fn
  type 的 *anyopaque 换成 *@Task()/*Frame(f)，不涉及参数 ABI 变化；
  已核查无类型环，唯一障碍是 funcCommon 合成时序）。**暂不实施，记录在案**。
- **6.3 @spawn allocator 独立**：独立于方向 B 仍值得做（allocator 混入
  .call args 容器导致 -1/顶替偏移 hack）。用户签名 `@spawn(allocator, f,
  args)` 保留；ZIR 形态候选：独立 tag vs call+独立字段，实施时细化。
  **仍列待办**。
- **AstGen 隐式参数后移**：方向 B 否决后，"删 AstGen 注入 + Sema 合成"的
  后移仍可作为独立架构清理评估（ZIR 参数实体仍在，只是注入点问题）。
  影响面大（泛型实例化/探测/PerThread 预填 ~15 处偏移），收益是 AstGen
  干净（port 友好）。**暂不实施，记录在案**（见 astgen-hidden-params.md）。

## 3. 最终结论

- **保留 M1**（双参 ABI + 全量 store frame.params）——用户拍板
- 方向 B 的"按需 spill 参数"在双参 ABI 内逻辑上不可行（论证见 2.2）
- 附带的 6.1（类型化 ABI）/ AstGen 后移列为**独立可选改进**，不并入任何
  大重构，未来单独评估 ROI
- 6.3（@spawn allocator 独立）**保留待办**（独立的代码干净化，与参数
  ABI 无关）

## 4. 遗留问题（不再探索，除非有新动机）
- 帧模型文档（frame-model-final.md）仍有效：{index, params(user), locals,
  children, result}——params 字段保留
- 若未来要支持"参数按需 spill"，前提是给用户参数 ABI 位（方向 B 全量
  形态）——那是推翻 M1 的架构决策，需新动机（如性能实测证明 store 是
  瓶颈）再议
