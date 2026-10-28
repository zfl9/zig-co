# z-pass 遗留问题台账（功能面 / 测试语义）

> 用途：phase-2 开工前的**功能面清零清单**。数据来源：全量 `run-tests.sh` /
> `run-reject.sh` / `run-probe.sh` / `run-bug.sh`。
>
> **核心目标（用户复述，一切判断的总纲）**：**普通 `fn` 直接改成 `z_fn`、加 `@yield` 或 `z_call`
> 就应该能编译、能跑对**——最小惊讶原则。凡本台账里出现"只准入 X"的记述，一律读作 **NYI（暂未实现）**，
> 而不是"设计边界"。只有 spec 的窄拒绝清单（defer/errdefer 内挂起、comptime 内原语、递归）是经用户
> 决策的**语义性**拒绝；其余任何拒绝都是待办。
>
> **历史不在这里**：已关闭条目的过程记录在 git log + `docs/sessions/`；本文件只保留**活状态**
> （待办事项、现行设计依据、可复现命令）。条目编号已随引用清零全部退役
> （2026-09-29），各节以实名标识，不再新造编号。
>
> **水线历史不在这里**：本节只记**当前**水线。历史指纹用
> `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 查（两个路径都给，才覆盖改名前后），
> 单条用 `git log -S '<fingerprint>'` 反查；每次改动的读数另见
> `docs/archive/2026-10-28-zlower-review-ledger.md` 的 D 记录。

---

## 0. 现行契约

> **范围纪律（用户明确）**：本轮工作**只优化 `z_lower.zig` 内部实现**（帧统一 / 发射器统一 /
> 扁平化 / 判定与发射分离），**不是重构或推翻 `z-spec.md` 的语义**；actor ABI、`ZTaskContext`、
> `Result`/`ResumeArg`、两原语与禁 mix 规则、以及既有测试期望**一律不动**。判据是
> “**行为等价的实现更简单**”。

> **std ↔ pass 契约面**：`lib/std/ztask.zig` 是**人能改的源语声明** ⇒ pass 对它的依赖一律
> **按名证明、失败即响亮拒降**，不靠“记得同步”。现四条：① Task 头 5 个保留字段（`entry`/`alloc_align`/
> `alloc_size`/`state`/`canceling`）**名 → 声明 index**；② 这些字段的**类型形状**；③ `state` 的 **5 个变体序**
> （`spawning/yielded/resuming/done/canceled`）—— 以上三条在 `TaskHead.resolve`，每个 actor 解析一次；
> ④ `ActorRet` 的 **2 个变体序**（`yielded`/`done`）—— 在 `Sema.zGetActorRetTy`。
> 帧侧不需要名字表：帧元组是 pass **自己造**的，无外部声明可改序。

> **2026-10-27 用户复核（解除 BLOCKED）**：`docs/sessions/2026-10-27-evening-ztask-port-gap-handoff.md`
> §2 把五条语义列为“需用户裁定（BLOCKED：不要自行改 spec / 实现）”—— 全局单一 `Result`、
> 全局单一 `ResumeArg` ＋ root-only `ZTaskContext`、禁 mix（`@yield` ＋ `z_call`）、终态规则
> （不可重驱 / 挂起不可 free / 关机策略）、`init`/`on_finish`/`free` 的形状约束。
> 用户当场确认：**这五条都是预期内的设计，不是缺口、不是待办** —— 与本节“一律不动”一致。
> 那份交接保留为**参考**（逐条写了证据、与 C++ ztask 的差异、实测的 head 成本：`Result` 换 64B
> 结构 ⇒ head 32 → 96），但**不再带阻塞含义**；port 时按现行契约实现，不要为“更顺手”去放宽。
> 冻结历史不改写，故新状态只记在这里。

### 诚实边界（原路线图，已退役）

* 曾有两处被写错的“缺口”，已改正：① `yield` 之后的尾巴**不是缺口**（leaf 协作式、comp 强制回卷 ⇒ 规格如此）；
  ② loop/if/switch 内挂起点**早已被守卫**（关卡无条件，且已有 pin 覆盖）。
* 版本串/指纹只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据，不拿指纹对账）。

---

## 1. 现行机制（勿删）

这三条没有"完成"的一天 —— 它们是承重结构，删掉就会静默失去一道保护。

### 守卫覆盖工具

`work/tools/check-guard-coverage.sh`（守卫文案 vs `tests-reject/` 注解差集）接在
`run-reject.sh` 尾部；白名单见 `work/tools/guard-coverage-allowlist.txt`
（源码形状到不了的兜底）。

### 函数末 drain 防御

comp 退休路上的末关卡是**防御性加固**：按构造不可达，失效条件一旦成立它就从“冗余”变“必需”。
论证与沿革见 git 历史与 2026-09-13 前后 sessions。源码注记见 `z_lower.zig` 里 `drain` 相关的
注释（用 `grep -n 'drain' ` 定位；**本处曾写死行号，已随文件增长而错位**，故不再写）。

### LLVM 后端 NYI 看守

`codegen/llvm.zig` 的 `todo(` 真臂（1 处转发除外）属**上游缺口**，非本 pass 引入；语料 0 命中。
已定性四族：inline asm 非法约束/重名 5 处（命中即拒非法程序）；饱和浮点 3 处、向量移位标量 rhs 5 处、
bitcast 向量↔零长数组 2 处（Sema 先拒，到不了后端）。本轮不动（LLVM-only 目标）。
复查命令：`grep -n "\.todo(" work/zig-src/src/codegen/llvm.zig`（应得真臂 + 1 转发）。

---

## 2. 已关闭问题的判词（防重犯）

这些条目不再待办，但**判词和回归钉子要留着**：它们的价值是让下一个人不重做一遍，并且知道
去跑哪个钉子。过程细节（谁在哪个提交、怎么定位的）在 git log 与
`docs/archive/2026-10-28-zlower-review-ledger.md`。

| 问题 | 判词（一句话） | 回归钉 |
|---|---|---|
| z_fn 推断错误集 | 运行时实例逐位同显式泛型（ActorRet 机器返回），每实例另立 analysis-only 影子（用户 payload）经上游原生路径解析该集，双键注册同一 EU；`Air.typeOf(.call)` 动态派生 ⇒ 实例必须是机器类型 | `tests/zfn-inferred-errset-{comptime-type,anytype,comptime-errpath}-cross.zig`；原 reject 双实例同 Result 写法按 payload-exact 语义不可满足，已删 |
| 条件恢复点族 | 旧识别器随旧发射器全删，问题自行消解，**无需实施** | `tests/zcall-arm-family.zig` |
| `@shuffle` / `@splat` 跨挂起 | walker 弃权是安全网；槽指针按自然对齐后整类收口 | `tests/vector-shuffle-splat.zig`、`tests/shuffle-const-bound.zig` |
| 非标量值跨挂起 | 普通 `optional`/`union`/`struct`/`array`/`vector`/`error_union` 值跨挂起走同一 spill 路 | `tests/erru-*-cross.zig`、`tests/nested-region-aggregate-cross.zig` |
| `z_resume` 是否受限 | **曾记错并已更正**：禁混用的是 `z_call` ＋ `@yield`，`@resume` 的位置在 spec 里是“任意” ⇒ `@yield` ＋ `@resume` 的体一直在降 | `tests/leaf-drives-tasks.zig`（跨自身挂起持子任务句柄、两次 `@resume`、`@cancel` 读到 `.canceled`） |
| 用户写 `.entry` | 保留头五字段读放行、写禁；报文按字段点名。已知边界（非漏洞）：经函数参数逃逸的指针、`@memset` 一类绕过 store 的写需要别名分析，前端没有 | `tests-reject/rej-task-head-field-store.zig`、`rej-task-head-whole-store.zig`、`rej-task-state-payload-store.zig` |
| 递归 z_fn 诊断 | 直接自调用报专用诊断 ⇒ 属**语义性**拒绝，不是 NYI | `tests-reject/rej-zfn-recursive.zig` |
| `switch ... continue :label` | 真支持：`loop_switch_br` 降成可降级容器，操作数进帧槽，头部分派 `load 槽 → switch_br`，`switch_dispatch` 存槽回跳；槽随帧存续 | `tests/switch-continue-*.zig` 全族 |
| 宽分派形状悬崖 | `checkLowered` 的 `max_bodies = 1024` 被"每个挂起点一臂"的合法宽度命中；它不是工作量上界而是**形状悬崖**，走查本就线性 ⇒ **删上界**。凡再遇到"内部上界把合法宽度/深度读成形状"的写法，按本条办：删上界，或换成语义判据，并补回归钉 | `tests/many-suspend-points-wide-dispatch.zig`（`inline for` 展开 1100 个挂起点，跑对 `done=8`） |

### 2.1 现行否决与重开判据

下面四条是**现在**的裁定，不是待办。重开只认"重开判据"一栏写的证据；"顺手做一下更干净"不是理由。

| 主题 | 裁定 | 理由 | 重开判据 |
|---|---|---|---|
| 参考扫描窗口改类型派生 | 不做 | 假命中要求解码值过 `toIndexAllowNone`，而它只收 bit 31 置位的值；最常见的 `ty_pl` 两字段 bit31=0 ⇒ 结构上不可能。四个代表用例命中 0；扫描是 O(z_fn 数 × air_len)，远在噪声之下。收益≈0，代价是 221 行 tag→成员映射表及其守卫 | 实测到一例真假命中（成员尾部遗留字节被当成 ref），且该 decline 可归因到这一层 |
| 槽位复用（body_slots／spills 共享槽） | 不做 | 全语料上界 **942 B**（494 body，0.95 B/帧），且 **80.6% 的 body 只有 0 或 1 个 body 槽**，共享对它们无意义 | 语料形状改变：出现大宗"多槽且槽宽差异大"的 body（新应用面带来的常态形状，不是更细的读数） |
| 无关半边抽成纯函数 ＋ 手写坏体单测 | 不做 | 这半边没有已知缺陷；抽取只买到可测性，而端到端语料 ＋ 验证器 ＋ 注入闸已经在压它；抽取还要维护第二套计划形状（手写坏体必须与真实计划同形） | 在 CFG／支配／可见性里发现一个语料抓不到的缺陷，且成因是这半边不能独立调用 |
| 语义 oracle（解释 plan 对照发射体） | 不做 | 1–2k 行 ＝ 计划语义的第二实现；它能抓的四类（丢标签／形状不符／支配／对齐）已由验证器 ＋ 四种注入 ＋ 13 道闸的红路径实证覆盖，且没有它独有的错误类被命名 | 先点出一个编译期 ＋ 执行测试都抓不到、只有独立解释器能抓的错误类 |

判词的完整论证与实测读数在 `docs/archive/2026-10-28-zlower-review-ledger.md`，按标题检索：
参考扫描窗口的类型派生、槽位复用的上界、验证器弧线的两项否决。

---

## 3. 待办事项

### `emit_step` 把验证器名与 body-walk 名一起送进用户报文（open，诊断质量）

**状态**：open（2026-10-28 记录；`caf4ce55` 的已知保留，本轮未改）。

| 项 | 内容 |
|---|---|
| 症状 | `DeclineReason.emit_step` 的 payload 原样进入用户报文，于是 `body-walk-*` 这类内部步骤名也会出现在源码诊断里，例如 `z pass could not lower z_call: body-walk-tag`；验证器失败则显示 `emit-verify-dominance` 一类名字，读起来像“用户的形状不支持”，实际是编译器自检失败。 |
| 机制 | `emit_step` 一个字段同时承担两个受众：`Emitter.declineStep` / `declineStepTag` 写入 body-walk 步骤，`verifyEmittedBody` / `verifySlotAlign` 写入验证器步骤；`reportDeclineAtSource` 对两者都直接打印 step。`work/tools/check-zverifier-teeth.sh` 又要求注入失败的报文点名具体自检，四个注入里三个经 `emit_step`（`duplicate` / `dominance` / `align`），`drop-label` 走 `gateFail`。 |
| 影响 | 用户看到内部步骤而不是可行动的原因；验证器自检失败被措辞成源码形状问题。gate 的精确性因此绑住了所有 body-walk 步骤，而不只是验证器步骤。 |
| 修法 | 拆成两个 variant：`emit_verify_step`（验证器专用，保留在用户报文里，措辞明确为编译器自检失败）与 `emit_walk_step`（body-walk 专用，只进 debug log；用户报文用通用措辞，若要说得更具体则随 variant 携带 tag，而不是只带 step 名）。`assert-lowered` / `emit` 兜底也归 debug-only 或通用措辞。`check-zverifier-teeth.sh` 不需要改，因为 `emit-verify-*` 仍然可见。 |
| 验收 | 用户报文不再出现 `body-walk-*`；`emit-verify-*` 仍被四个注入点名；`run-reject.sh`、`check-zverifier-teeth.sh` 全绿；如新增 body-walk 拒绝夹具，其注解钉住人话而非内部步骤。 |
| 非目标 | 不把 gate 改成读 debug log（那会让用户报文退化成 `emit` 而 CI 仍绿）；不删除验证器名；不在本条内改 `DeclineReason` 之外的诊断结构。 |

结构裁决与重开判据见 §2.1；审查过程的原始记录在
`docs/archive/2026-10-28-zlower-review-ledger.md`，差异处置批次在
`docs/archive/2026-10-28-upstream-diff-review-dispositions.md`。

---

## 4. 复现命令

```bash
./work/run-tests.sh            # 正向全量（研发期用关键词过滤）
./work/run-reject.sh           # 拒绝全量 + 门（guard 覆盖、借用审计、锁步门）
./work/run-probe.sh            # 探针矩阵（triage，绿即毕业）
./work/run-bug.sh              # 缺陷池（现为空）
```

崩溃签名速查（当前应无输出）：

```bash
d=$(ls -td work/log/run-tests-* | head -1)
grep -m1 -oE 'z_lower\.zig:[0-9]+|InternPool\.zig:[0-9]+|Sema\.zig:[0-9]+' "$d"/t_*.log
```

---

## 5. 当前水线（唯一基准）

指纹 `50508c6d68015151964bbf2bfdf8fb5095a487ad46e007c84ee4e583ff2d6dae`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 D184：`actorFieldRef` ⇒ `enumFieldRef`（14 处：1 声明 ＋ 13 调用）＋ 参数 `actor_ty` ⇒
`enum_ty` ＋ doc 改为按机制陈述（并去掉 9/13 这个会腐烂的计数）。**全量四腿**：正例 **563/563**
（558 ＋ 4 探针转正 ＋ 1 新钉子）、拒降 **70/70 ＋ 26 闸**、单元 **70/70**、探针 **8 ＋ 1 例文档化崩溃**。
（前一条水线 `74c2b48c…`，D183 `Task.fromCtx`；再前 `f3373619…`，D182 文档收口。
两次中间构建的读数分别为 563/563 与抽样 13/13＋12/12，完整记录见
`docs/archive/2026-10-28-zlower-review-ledger.md` 的 D182–D184。
更早的水线在 `git log -p -- docs/open-issues.md docs/zpass-open-issues.md` 里。）

> **待验证（Arch 主机，下个工作日）**：上面这个指纹只在家侧（Ubuntu 24.04／GCC 14.2）验过。
> Arch 主机（GCC 16、glibc 2.44、binutils 2.47）上需跑一次 `./work/build.sh --full`，
> 两件事：① 自举链在当前树是否仍绿（`-DZIG_TARGET_TRIPLE` 会由 `gcc -dumpversion ≥ 16` 自动选中）；
> ② 当年那次 `.sframe` 链接失败的触发姿势 `stage3/bin/zig build-exe <test> -lc` 是否仍 exit 0。
> 取证清单与三种错误措辞的分层判据（`fatal linker error` = stub linker／`error in <f> (.sframe)`
> = 旧 GNU ld／`unknown ... type` = LLD）写在
> `docs/discussions/2026-10-27-sframe-crt-link-failure-attribution.md` §6。本条指针放这里，
> 是因为 `discussions/` 按 `docs/README.md` 的约定不进索引表，而这项验证不能跟着一起被埋。

---

## 6. 交接状态（2026-10-28）

**当前结论**：`slot` 命名与日志键批次已完成并验证全绿；`emit_step` 的用户报文问题仍是 §3 的 open 条目，留待后续。

### 已完成

- 安全唯一名：`appendTerminalHookSlot` → `appendTerminalHook`、`slot_out` → `out_insts`、`hook_slot` → `hook_insts`、`hook_slot_len` → `hook_inst_count`、`slot_alias` → `hook_field_ptr_inst`、`arg_slot` → `arg_entry`、`SlotPtr` → `SlotAccess`、`slot_ptrs` → `extra_ref_ptrs`（32 处）。
- 作用域内改名：`declineMark(slot)` → `declineMark(first_reason)`；`Walker.slot` → `Walker.visitOperand`（1 个声明 + 20 个调用）。
- `work/tools/rename-identifiers.py` 新增 `--scope-lines START:END`：只改包含行范围，前缀/后缀保持逐字节不变；用于上述两个同名局部绑定。
- 日志键改为可读的投递/放置术语（工具与文档已同步）：
  - `body slot placement: candidates= placed= frame_fields= bytes= largest_bytes=`
  - `spill placement: candidates= placed=`
  - `value container placement: stack= frame= stack_bytes= frame_bytes=`
  - `yield value placement: direct= frame= direct_bytes= frame_bytes=`
- `frame-bytes-census.py`、`check-delivery-ladder.py`、`work/tools/README.md`、`docs/failure-handling.md` 已同步；`check-walk-lockstep.py` 的 walker 方法名从 `slot` 改为 `visitOperand`。
- `docs/glossary.md` 增加 `slot` 定义：帧/栈/任务载荷存储单元；AIR 操作数字段、实参列表元素、输出参数不叫 slot。
- 保留 `ChildSlot`（shared child slot 的 type/alignment 规格）与所有真槽名（`slot_ptr`、`slot_of`、`*_slot`、`largest_slot_bytes` 等）；`Layout` / `_req` 等留给后续单点批次。

### 验证

- `./work/build.sh --incremental`：OK（2026-10-28 18:19，`f28afc70…`）。
- `./work/run-unit.sh z_lower`：22/22。
- 正向抽样 8 例：全 PASS（`zcall-result-three-tier`、`value-container-slot-ladder`、`yield-slot-ladder`、`if-dual-spill`、`spawn-ctx-init-runtime-args`、`drain-spawn`、`pseudo-slot-loop-carried`、`control-loop-continue-label`）。
- `frame-bytes-census.py` 在新日志上解析成功；`check-delivery-ladder.py` 三组阶梯全绿（`total=4/2/7`）。
- `./work/run-reject.sh`：70/70 + 全部 26 道闸全绿，包括 `walk lockstep OK`、`zverifier teeth OK`、`anchors=92 stale=0`、`source doc refs OK`。
- `zig fmt --check`、`zig ast-check`、`git diff --check` 通过。

### 注意

- 工作区另有未提交的 **zfn-param / ZST / comptime-param** 文档与探针，不属于本批；交接提交不要把它们混入。
- 日志键是硬接口：旧日志目录不会被删除，但新工具只解析新键名；重新生成 census 时必须重跑测试。
- `emit_step` 的验证器名/body-walk 名共用问题见 §3，尚未实施拆分。
- `rename-identifiers.py --scope-lines` 使用 1-based 行号，行号只在当次文件状态下有效；后续文件增长时不要复用旧范围。

### 回家接续

1. 先跑一次 `./work/run-reject.sh` 确认 `walk lockstep` 与本批提交一致。
2. 下一批建议继续 `docs/discussions/2026-10-28-zlower-naming-review.md` 的“单点名不副实”清单（`tag_ty`、`Layout`、`LivenessSubject` 等），或先处理 §3 的 `emit_step` 拆分。
3. 不要为了通过测试弱化 `check-zverifier-teeth.sh`；`emit_step` 的修法是拆 `emit_verify_step` / `emit_walk_step`，不是删验证器名。
