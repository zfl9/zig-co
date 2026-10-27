# 2026-10-27 傍晚交接（ztask port 差距清单：给下一个 agent 的处理单）

接续自 `docs/discussions/2026-10-27-task-ctx-pointer-recovery.md`（只读调研，源码零改动）。
本档不是过程记录，而是"z 方言 vs C++ ztask（`~/ztask/`）"对照调研的**问题清单与处置建议**，
供下一个会话直接接手。

> **并发提示**：本档写作时同一工作树上还有另一个会话在跑（写作时 HEAD `80c46ebe`，一次
> leaf/compositor 词汇的改名重构）。动手前先 `git log -1` + `git status` 复核；本档只给范围，
> 不假设 HEAD 不变，也不要顺手提交别人未落盘的文件。

## 0. 结论与读数边界（先读）

- **方言本体没有发现实现 bug**。本轮实测：正例 **558/558**、拒降 **70/70 ＋ 26 门**
  （`./work/run-tests.sh`、`./work/run-reject.sh`）；另写了 20 余个探针把 C++ ztask 的核心形状
  （waiter 挂起/回调驱动/超时/取消/异步取消、泛型 channel、泛型调度器、多模块、epoll data.ptr、
  ctx→task 回推、defer 内驱动）全部跑通。探针在 `work/tmp/ztask-port-probe/`（gitignored）。
- **缺的是运行时库**（`z_env`/`z_epoll`/`z_timer`/`z_fd`/`z_net`/`z_channel`/`z_ssl`，约 2000 行）。
  这是已知的应用层，**不在本档的处理范围**；本档的运行时库一节只列参考实现与建议顺序。
- 本档要处理的是四类：**需用户裁定的口径**（5 条，agent 不得自行改 spec）、**文档/注释错误**
  （5 条）、**语料缺口**（2 条）、**可选 API 提案**（1 条）。
- 读数边界：上面的 558/70 是**改名重构之前**那棵树上的构建测的；当前 `.source-stamp` 是
  `28320dde…`，HEAD `80c46ebe` 之后**未重建**。接手后先 `./work/build.sh`，再按纪律报数
  （全量只留给源码改动收口；纯注释/用例改动可用 keyword 子集，但"新总数"必须来自全量）。

## 1. 优先级总表

| # | 项 | 类型 | 谁能定 | 阻塞 port？ |
|---|---|---|---|---|
| 2.1 | 全局单一 `Result` | 设计口径 | **用户** | 是（决定 API 形状） |
| 2.2 | 全局单一 `ResumeArg` ＋ root-only `ZTaskContext` | 设计口径 | **用户** | 是（决定库 API） |
| 2.3 | 禁 mix（`@yield` ＋ `z_call`） | 设计口径（已裁定 A） | 用户（若要重开） | 否（有等价改写） |
| 2.4 | 终态不可重驱 / 挂起不可 free / 关机策略 | 设计口径 | **用户** | 是（决定事件循环契约） |
| 2.5 | `init`/`on_finish`/`free` 的形状约束 | 设计口径（parity） | **用户/架构** | 是（决定 TCB 布局） |
| 3.1 | `open-issues` 的 `running` → `spawning` | 文档错误 | agent（直接改） | 否（但风险最高） |
| 3.2 | `tests/lib/epoll.zig` 两条过时注释 | 注释错误 | agent（直接改） | 否 |
| 3.3 | `z-guide.md` 缺 `on_finish`/`free`/refcount/包线 | 文档缺口 | agent（直接改） | 否 |
| 3.4 | `README.md` 水线数字过期 | 文档错误 | agent（重建后改） | 否 |
| 3.5 | glossary 锚点 `synthesizeChildCall` 过期（`80c46ebe` 引入） | 文档错误 | agent（先确认对方是否已修） | 否（但当前门红） |
| 4.1 | 小对齐 ctx ＋ `@fieldParentPtr` 无钉子 | 语料缺口 | agent（直接补） | 否 |
| 4.2 | 4 个已 PASS 探针未转正 | 语料整洁 | agent（直接搬） | 否 |
| 5.1 | `Task.fromCtx` helper | API 提案 | **用户**（改 std 契约） | 否（可选） |

## 2. 需用户裁定的口径（BLOCKED：不要自行改 spec / 实现）

> 这一节的五条都是**用户已裁定或必须由用户拍板**的语义，不是 NYI。agent 不要为了"更顺手"去放宽，
> 也不要把它们当 bug 修。每条给出证据、选项与"不要做什么"。

### 2.1 全局单一 `Result`

- **现象**：所有 `@spawn` 目标必须**精确**返回 `ZTaskContext.Result`；同一程序里不能 spawn
  `void` 任务和 `u32` 任务。
- **证据**：`tests-reject/rej-spawn-result-type-mismatch.zig`、
  `rej-spawn-result-errset-{superset,dual-set,dual-payload}.zig`；
  `Result` 内联在 `state.done` 里（`lib/std/ztask.zig`），所以它同时是 head 预算的一部分。
- **与 C++ 的差**：`z_root_deinit` 用 `z_ignore_result()`，根结果被丢弃 ⇒ C++ 对 root 返回类型零约束，
  也没有 per-task 结果载荷。
- **实测成本**：`Result` 从 `u32` 换成 64B 结构，head 从 32 → 96（`work/tmp/ztask-port-probe/head-size/`）。
- **选项（用户定）**：`Result = void`（最省、最像 ztask）／统一 union（想读结果时）／wrapper。
- **不要做**：不要改 `@spawn` 的 Result 检查、不要把 `done` 改成 out-param、不要给 head 加"可选结果指针"。

### 2.2 全局单一 `ResumeArg` ＋ root-only `ZTaskContext`

- **现象**：`@yield()` 的返回类型是程序级的一个类型；`ZTaskContext` **只在编译根模块生效**，非 root
  模块再声明一份会被**静默忽略**。
- **证据**：spec 的 root 声明节；`tests-probe/multi-module-context/`（root 胜出，预期 `hook=A` 两次）；
  本轮多模块探针（库模块定义 `Event`，root 用 `pub const ResumeArg = worker.Event` 才通）。
- **与 C++ 的差**：C++ 用全局 `z_Event` ＋ `void *arg`，任何库都能塞私有 payload；Zig 的库要么
  泛型化（`fn Lib(comptime Event: type) type`），要么由 app root 定义一个覆盖所有库事件的 union。
- **实测成本**：`ResumeArg` 也内联在 `state.resuming`；64B 的 arg 同样让 head 32 → 96。C++ 的
  `z_EventCtx` 是调用方栈上的指针，per-task 只占 8B。
- **选项（用户定）**：照 C++ 的形状，`ResumeArg` 保持"tag ＋ 指针"的小类型（推荐），胖 payload 用
  指针/boxed；库的 `Event` 类型由库定义、root re-export。
- **不要做**：不要给 `ZTaskContext` 加"每个模块各一份"的能力（会破坏 `zcu.z_ctx_validated` 的单点
  断言）；不要把 `state.resuming` 改成指向调用方栈的指针（会引入悬垂）。

### 2.3 禁 mix（`@yield` ＋ `z_call` 同体）

- **现状**：用户 2026-09-14 裁定 A（维持禁令），**不是 NYI**。裁定依据见
  `docs/discussions/2026-09-14-d1-mixing-route.md`（该档也自认与"普通 fn 加一个 `@yield` 就变 z_fn"
  的总纲有张力，但裁定是维持）。
- **等价改写**：把裸 `@yield()` 包成 leaf 再 `z_call`（范本 `tests/stress-yield-zcall-mix-cross.zig`）；
  语义等价，代价是裸 yield 多一层帧。
- **对 port 的影响**：C++ ztask 库内 `z_call` 出现 **0 次**（全是 leaf ＋ 普通函数调用），所以移植
  该库不受影响；只影响应用层写法。
- **不要做**：不要删 AstGen 的 mix 守卫、不要让 comp 路由承载 `@yield`（这是 D1 的选项 B，未实施）。

### 2.4 终态不可重驱 / 挂起任务不可 free / 关机策略

- **现状**：`@resume` 只对 `.yielded` 合法，重驱终态 = 安全构建 panic / fast UB
  （`tests/resume-after-done-panics.zig`）；`Task.free` 仅终态（`tests/task-free.zig` 的 assert，
  并在 spec 的释放契约里写明）；`@cancel` 对终态是 no-op。
- **与 C++ 的差**：`z_Task::resume` 对 `terminated` **静默早退**；`z_Ref` drop 会直接析构**挂起中**的
  任务（析构链 → `terminate()` → 子任务/用户 `deinit()`）。
- **影响**：事件循环必须只 resume `.yielded`；关机 = cancel → drive 到终态 → free；"丢弃挂起任务"的
  C++ 捷径不可用。正面：Zig 的 cancel 回卷会跑 `defer`（C++ 的 drop 不进 body）。
- **不要做**：不要把 drive guard 改成"终态 no-op"（那会把配对错误变成静默）；不要放宽 `Task.free`
  的终态断言（挂起任务的帧会被遗弃）。

### 2.5 `init` / `on_finish` / `free` 的形状约束

- **现状**：`init` 返回 `void`（**不能返回错误**）；`on_finish` 是普通函数（**不能是 z_fn**），
  签名固定 `fn (*@This(), *@Task()) void`，**不能挂起**；`Task.free` 需要调用方提供 allocator
  （头里只有长度与对齐）。三条都有 reject 钉子：`tests-reject/rej-spawn-ctx-init-*`（6 例）、
  `rej-spawn-ctx-on-finish-*`（8 例）。
- **与 C++ 的差**：C++ ctor 也返回不了业务错误（只有 OOM），`deinit()` 也不能挂起 ⇒ 属 parity；
  但 Zig 没有析构函数，所以 allocator 必须由用户存进 `ctx`，异步清理必须写在 z_fn 的 cancel 路径
  （不能写在 hook 里）。
- **选项（用户/架构定）**：TCB 里放 `allocator` ＋ `refs` ＋（可选）`owner: *@Task()`；
  钩子只做同步收尾；需要 flush 的清理放在 body 里 `if (@task().canceling) { ... _ = @yield(); }`。
- **不要做**：不要让 `on_finish` 变成 z_fn（它由 pass 直接调用，z_fn 的机器签名会多三个隐藏参）；
  不要给 `init` 加错误返回（会改变 spawn 的 OOM 通道）。

## 3. 文档/注释错误（可直接改，改完跑对应门）

### 3.1 `docs/zpass-open-issues.md` 的 `running` → `spawning`（最高优先）

- **位置**：`docs/zpass-open-issues.md` 第 0 节"std ↔ pass 契约面"，`state` 变体序写作
  `running/yielded/resuming/done/canceled`。
- **实际**：`lib/std/ztask.zig` 与 spec 都是 **`spawning`**（`spawning` 是改名后的现行名；台账别处
  也记过这次改名）。而这一节是契约面的**按名证明**说明（`TaskHead.resolve` 校验名字 ＋ 索引 ＋ 类型）。
- **风险**：读者照文档把实现改名成 `running` ⇒ `TaskHead.resolve` 直接 ICE。
- **动作**：只改文档里的名字（`running` → `spawning`），**代码不动**。
- **验收**：`grep -n "running/yielded" docs/zpass-open-issues.md` 无命中；`./work/run-reject.sh`
  仍全绿（这道门本来就绿，改文档不改变它，但按纪律跑一遍）。

### 3.2 `tests/lib/epoll.zig` 两条过时注释

- **位置与现状**：
  - 文件头第 8-9 行："`@resume/@cancel` inside generic bodies do not lower (the pass visits concrete
    roots only)" —— 已被证伪：泛型 fn、泛型结构体方法、泛型 z_fn 里驱动都过（本轮探针
    `p-generic-drive` / `p-generic-scheduler` / `p-generic-zfn-drive`；在册正例
    `tests/resume-cross-function.zig`、`tests/task-array-dynamic-index.zig`）。
  - 第 52 行："the pass resolves drives via the same-body spawn chain" —— 同样过时；
    `resume-cross-function.zig` 的注释正是"driver 不再需要 spawn 链在作用域内"。
- **动作**：改写这两段，说明"mock 里不写 z_fn"是**调度策略/可读性**的选择，不是 pass 的限制；
  driver 可以是泛型/数组/跨函数。保留 `isReady`/`ReadySpec` 的示例价值。
- **验收**：`grep -n "do not lower\|same-body spawn chain" tests/lib/epoll.zig` 无命中；
  `./work/run-tests.sh net-` 全绿（这些用例都走这个 lib）。

### 3.3 `docs/z-guide.md` 缺 port 直接要用的四块

- **缺口**：
  - `on_finish`（spec、实现、`tests/ctx-on-finish.zig`、`tests/spawn-ctx-on-finish.zig` 都有，指南零提及）；
  - `Task.free` 的明确说明（现在只在 z-guide 的"运行时注意"一节含混说"由调用方按 @spawn 的请求释放"）；
  - refcount ＋ `launch` 模式（范本 `tests/task-ctx-refcount.zig`，含 `@fieldParentPtr` 回推与无泄漏证据）；
  - 嵌套包线（`max_body_nesting = 1024`，约 512 层源级；超出是干净拒绝；指南未记）。
- **动作**：在 `z-guide` 的 ZTaskContext 一节补 `on_finish` 的签名/三条终态路线/"钩子后不得再读 task"；
  在运行时注意一节补 `Task.free` 与 refcount/launch；在"会被拒绝的形状"一节补包线（写"约 512 层源级"
  与"干净拒绝"）。
- **验收**：`./work/run-reject.sh` 的 `source doc refs` / `anchors` 门仍绿；文档内不引入 spec 节号
  （仓库规则是"指名规则，不写裸节号"）。
- **注意**：指南的"除此之外'合法形状被拒'已无已知项"这句要顺带对齐包线，否则仍是 overstated。

### 3.4 `README.md` 水线数字过期

- **现状**：`README.md` 的现状表停在 2026-09-21：501/501、49/49、八道门；当前是 558/558、
  70/70 ＋ 26 门（台账最新水线），`tests-gen` 也不在四条腿里。
- **动作**：**先 `./work/build.sh` 再实测**，按实测更新表格与"诚实边界"的计数；不要照抄台账旧数字。
  同时把日期改成实际测量日。
- **验收**：README 数字与同树上的 `run-tests`/`run-reject`/`run-unit`/`run-probe` 摘要一致。

### 3.5 当前 HEAD 的已知红项：glossary 锚点

- **现状**：本档写作时 `python3 work/tools/check-glossary-anchors.py` 红（rc=1）：
  `stale anchor: synthesizeChildCall`。来源是并发会话的改名提交 `80c46ebe`（子调用合成器改名），
  `docs/zpass-glossary.md` 的锚点列仍写旧名（约在第 85 行的 `hidden args` 行）。
- **动作**：若接手时仍红，按新名修 `docs/zpass-glossary.md` 的锚点（用 `git grep` 找新符号名），
  不要改源码去迎合旧锚点。写作后复跑时，对方已在工作树里把它改成 `appendChildCall`（未提交），
  门已回绿；本条只在接手时仍红时处理。
- **验收**：`check-glossary-anchors.py` rc=0、`stale=0`。

## 4. 语料缺口（可直接补）

### 4.1 小对齐 ctx ＋ `@fieldParentPtr` 回推（正例钉子）

- **缺口**：语料里只有 `tests/task-ctx-refcount.zig` 的 align-8 ctx（含 `Allocator`），它恰好不需要
  `@alignCast`；"ctx 只有 u32 字段（align 4）⇒ Task align 8 ⇒ 需要 `@alignCast`" 这个边界没有钉子。
- **事实**（详见 `docs/discussions/2026-10-27-task-ctx-pointer-recovery.md`）：
  `@alignCast(@fieldParentPtr("ctx", p))` 是正确写法且可靠；`@alignCast(@ptrCast(p))` 能编译但**错**
  （ctx 偏移实测 0/8/24/28，不是 0）。
- **动作**：新增 `tests/task-ctx-recover-small-align.zig`：
  - `ZTaskContext` 只含 `u32` 字段（保证 ctx align 4、Task align 8）；
  - 一个 z_fn 挂起后做 `taskOf(&t.ctx) == @task()`（`taskOf` 用 `@alignCast(@fieldParentPtr(...))`）；
  - `main` 里对 `&t.ctx` 再回推一次；
  - 安全构建下 `@alignCast` 的对齐检查就是见证（Debug/ReleaseSafe 会插检查）。
- **验收**：`./work/run-tests.sh task-ctx-recover` PASS；按纪律报数（全量留给源码收口；用例改动可用
  keyword 子集，并沿用"上一轮全量 ＋ 本轮子集"口径）。
- **注意**：不要把"ctx 偏移"写死进测试（偏移随 `Result`/`ResumeArg`/ctx 形状变化）；断言用
  `@fieldParentPtr` 的回推结果，不要用 `@ptrCast` 或常量偏移。

### 4.2 4 个已 PASS 探针转正

- **文件**（`tests-probe/`）：`zcall-child-declared-later.zig`、`resume-in-catch-body.zig`、
  `resume-in-if-arm.zig`、`spawn-in-if-arm.zig`。本轮实测全部 PASS（`./zig run`）。
- **动作**：按 `tests/` 的风格补/改头注释（它们现在带 "probe/staged" 语气），`git mv` 到 `tests/`；
  更新 `tests-probe/README.md` 里对应的"staged/graduated"叙述。转正后 `tests-probe/` 应只剩
  8 个 `perf-*` ＋ `void-switch-plain.zig`（既定的文档化崩溃对照，**不要**转正或删除）＋ README ＋
  `multi-module-context/`（README 里手动跑的那对模块）。
- **验收**：`./work/run-probe.sh` 的 PASS 只剩 perf 子集（`./work/run-probe.sh perf-` 8/8），
  `void-switch-plain` 仍是那 1 例文档化崩溃；`./work/run-tests.sh zcall resume spawn` 全绿；
  文档里的探针计数（若有）同步。

## 5. 可选 API 提案（先问用户，别自行落）

### 5.1 `Task.fromCtx`（把 `@alignCast` 收到一处）

- **动机**：现在每个"从 `*Context` 回推 task"的调用点都要自己写
  `@alignCast(@fieldParentPtr("ctx", ctx))`；旁边的 `@ptrCast` 写法看起来等价，但偏移不是 0，是陷阱。
- **形态**（3 行，加在 `lib/std/ztask.zig` 的 `Task` 里）：

```zig
/// Recover the task that owns this context (the inverse of `@task().ctx`).
/// `@fieldParentPtr` subtracts the real comptime offset; `@alignCast` restates
/// the parent's alignment, which every live task already satisfies.
pub fn fromCtx(ctx: *Context) *@This() {
    return @alignCast(@fieldParentPtr("ctx", ctx));
}
```

- **可用性**：已实测"类型表达式上的方法调用"可用（同 `@Task().free(t, gpa)`），所以
  `@Task().fromCtx(ptr)` 从任意函数都能调到。
- **代价**：只加方法、不加字段，不改 ABI；但 `lib/std/ztask.zig` 是编译器契约，按纪律要重建 ＋ 全量四条腿。
- **不要做**：不要改 `@Task()` 的字段/顺序/对齐，不要给 `@fieldParentPtr` 加编译器特例。

## 6. 运行时库（已知缺失，不在本轮范围）

只列参考实现与建议顺序，供用户决定是否开工：

| C++ （`~/ztask/src`） | 行数级别 | Zig 侧的参考 |
|---|---|---|
| `z_waiter.hpp` / `z_list.hpp` / `z_ref.hpp` / `z_util.hpp` | 小 | 本轮 `p-waiter-leaf.zig`（帧内侵入式节点 ＋ 回调 `@resume`）、`tests/task-ctx-refcount.zig` |
| `z_timer.*` / `z_env.*` / `z_epoll.*` | 中 | `tests/lib/epoll.zig`（调度策略 mock）、`tests/net-*`（12 例场景） |
| `z_fd.*` / `z_net.*` / `z_sleep.*` / `z_signal.*` | 中大 | `tests/net-*`、`tests/dogfood-task-pool-deadline.zig` |
| `z_channel.hpp` / `z_ssl.hpp` / `z_log.hpp` | 中 | 本轮 `p-generic-channel.zig`（泛型结构体里的 z_fn 方法 ＋ `z_call`）、`net-producer-consumer` |

C++ 的 `z_ref_counted` / `z_ref_creator` / `z_Ref` / `z_launch` 没有内置实现：Zig 侧靠用户态
`refs: u32` ＋ `on_finish` ＋ `Task.free`（范本 `tests/task-ctx-refcount.zig`，含 fire-and-forget 的
`launch`），约 100~150 行。

建议顺序：先定"全局单一 Result"与"全局单一 ResumeArg"两条口径（决定库 API），再按 `Ref`/`launch` → `Waiter`/`Timer` →
`Env`/`Epoll` → `Fd`/`Net` → `Channel` 落地；关机统一 cancel → drain → free。

## 7. 已核实**不是**问题（禁止"修"）

- `defer`/`errdefer` 内禁挂起：与 C++ 析构/`deinit()` 不能挂起等价，不是缺口。
- comptime 内禁用原语、`z_call` 递归禁：C++ 无 comptime；递归在 C++ 因"子任务按值内联成成员类型"
  同样表达不了。
- `@spawn`/`@cancel`/`@task` 放在 `defer` 体内：**允许**（本轮实测 `p-defer-drive.zig`）；不要加禁令。
- 取消的"异步完成"（leaf 观察到 canceling 后再 yield 等待）：`tests/cancel-idempotent.zig` 已钉住；
  不要再补"取消必须一次驱动就到终态"的假设。
- `tests-probe/void-switch-plain.zig` 的崩溃：用 `/usr/local/bin/zig`（原版 0.15.2）复现同样 core dump，
  是上游 bug；不要在 zpass 里追。
- `alloc_size > u32`：`frame-too-large` 是干净拒绝，不是截断；不要改成 u64（头预算与契约都按 u32）。
- 任务头保留字段的写门：`@memset` / 经函数参数转手的写确实拦不住（文档已声明边界）；但字段名形式的
  `@Task()` 字面量**会**被拦（本轮实测 `.entry = undefined` 被拒）。不要试图把它做成"密不透风"。
- `state` 变体名：代码是 `spawning`，错的是文档（见"open-issues 的 running 改 spawning"一条）；**不要**把变体改名去迎合文档。
- 小对齐 ctx 需要 `@alignCast`：这是 Zig typed pointer 的语义，cast 可靠；不要改 head 布局/对齐去
  "消除"它（`entry` 是指针，head 对齐 ≥8 是结构性的）。要改只改 API（见 `Task.fromCtx` 一条）。
- 帧偏移不落盘（`F = alignForward(S, A)` 两端现算）：这是有意的单一布局定义；不要加回 `frame_off` 字段。
- `@spawn` 目标/实参必须 comptime 已知；`const f = ns.helper` 可用，运行时选择只能 `switch` 到
  comptime 已知的 z_fn（`rej-zfn-address.zig`、`rej-zfn-as-fnptr.zig`）。C++ `z_spawn(T)` 同样编译期，
  属 parity；不要为了"运行时表"去给 z_fn 加一等公民/取址能力。
- `@task()` 在普通 fn 里是编译错（`rej-task-in-plain-fn.zig`）：这是设计，不是缺口；框架要把
  `*@Task()` 显式传下去（`on_finish` 的第二参就是这个用途）。

## 8. 复核命令

```sh
./work/build.sh                      # 源码改动后先重建；注意 stale 守卫
./work/run-tests.sh                  # 正例全量（源码收口/里程碑）
./work/run-tests.sh net-             # 改 epoll lib 后的子集
./work/run-reject.sh                 # 拒降 + 26 门（含文档类门）
./work/run-unit.sh                   # 编译器源码单测
./work/run-probe.sh                  # 探针（转正后应只剩 perf-*）
./work/run-probe.sh perf-            # 探针时序子集
```

- 纯注释/用例改动：按 conventions 用 keyword 子集；**不要**把"想拿一个新总数"当全量的理由。
- 改 `lib/std/ztask.zig` / 编译器源码：必须全量四条腿 ＋ 重建后的实测数字。
- 报数要写清模式（Debug/Release*）；未跑的模式不隐含通过。
