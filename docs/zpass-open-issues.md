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
> （2026-09-29），各节以实名标识，不再新造编号（`docs/review-zlower.md` 的 D/U 稳定锚点不在此列）。

---

## 0. 现行契约

> **范围纪律（用户明确）**：本轮工作**只优化 `z_lower.zig` 内部实现**（帧统一 / 发射器统一 /
> 扁平化 / 判定与发射分离），**不是重构或推翻 `zpass-final.md` 的语义**；actor ABI、`ZTaskContext`、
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

### 诚实边界（原路线图，已退役；§4）

* 曾有两处被写错的“缺口”，已改正：① `yield` 之后的尾巴**不是缺口**（leaf 协作式、comp 强制回卷 ⇒ 规格如此）；
  ② loop/if/switch 内站点**早已被守卫**（关卡无条件，且已有 pin 覆盖）。
* 版本串/指纹只代表**该次构建**；改动编译器源码后必须重建并重测（stale 守卫是权威判据，不拿指纹对账）。

---

## 1. 待办事项

### z_fn 推断错误集 —— 已关闭（泛型支持 2026-09-28）

* 设计：运行时实例逐位同显式泛型（ActorRet 机器返回，`inferred=false`）；每实例另立
  analysis-only 影子（同实例化、用户 payload、`inferred=true`），经上游原生路径拥有并
  解析该实例集；side table 在运行时实例键与影子（集 owner）键下双注册同一 EU，spawn
  Result 按 coercion 判定。强制点：`Air.typeOf(.call)` 从 callee 动态派生，实例必须是
  机器类型（否则实例 EU 漏进 EXP-B 比较致 codegen unreachable）；双尾与入口 ABI 读
  ActorRet，签名亦须为 ActorRet，故影子方案是唯一干净形状。
* 回归钉：`tests/zfn-inferred-errset-comptime-type-cross.zig`（匹配实例端到端）、
  `tests/zfn-inferred-errset-anytype-cross.zig`（anytype）、
  `tests/zfn-inferred-errset-comptime-errpath-cross.zig`（运行时错误路径＋同实例复用）。
  原 reject 双实例同 Result 写法按 payload-exact 语义不可满足，已删除。

### 条件站族 —— 已关闭（问题随旧发射器删除而消解，无需实施）

三例 + `zcall-in-if-return` 早在 `tests/` 全绿；旧识别器随旧发射器全删。
回归钉：`tests/zcall-arm-family.zig`。

### `@shuffle`/`@splat` 跨挂起 —— 已关闭

walker 弃权是安全网；槽指针按自然对齐后整类收口。
回归钉：`tests/vector-shuffle-splat.zig`、`tests/shuffle-const-bound.zig`。
源码注记见 `z_lower.zig:6683` 一带。

### 非标量值跨挂起 —— 已关闭

普通 `optional`/`union`/`struct`/`array`/`vector`/`error_union` 值跨挂起走同一 spill 路；
`tests/erru-*-cross.zig`、`tests/nested-region-aggregate-cross.zig` 等钉住。

### `z_resume` —— 已关闭，两条记账均已了结（2026-10-20 复核）

* z_fn 同时含 `@yield` 与 `@resume` 的混用体不下降（违反混用禁令，见 spec）；
  - **2026-10-20 更正：这条两点都不成立。** ① 事实：这类体**一直在降**——`tests/zfn-loop-spawn-pool.zig`
    （`593062f4`，2026-09-17）、`tests/cancel-after-done.zig`、`tests/zfn-pruned-yield-actor.zig` 的 z_fn 体
    都是 `@yield` ＋ `@resume`/`@cancel`，且全在正例水线里；② 规范：禁止混用的是 **`z_call` ＋ `@yield`**
    （`zpass-final.md` §1.1），而 §1.2 明写 `@resume` 可用位置“任意”，所以这个形状从未违反禁令。
    本轮补钉 `tests/leaf-drives-tasks.zig`：leaf 体跨自身挂起持有子任务句柄、`@resume` 两次（含非 void
    `yield` 值的跨挂起物化）、`@cancel` 协作取消并读到 `.canceled` 终态。
* 用户 store `.entry` 拦截：防伪造硬化，读放行写禁（用户裁定记账）。
  - **2026-10-20 已实现**：`00353a74` 起 `Sema.zCheckReservedTaskStore` 拒绝对五个保留头字段（`entry`/
    `alloc_align`/`alloc_size`/`state`/`canceling`）的 store，读全部放行；报文按字段点名，例如
    `cannot assign to @Task().entry: the head field is reserved (only ctx is user writable)`。
    钉子：`tests-reject/rej-task-head-field-store.zig`、`rej-task-head-whole-store.zig`、
    `rej-task-state-payload-store.zig`。已知边界（注释已写明、非漏洞）：指针拿到别的函数里再写、
    `@memset` 一类绕过 store 路径的写，都需要别名/范围分析，前端没有。

### 守卫覆盖工具 —— 现行

`work/tools/check-guard-coverage.sh`（守卫文案 vs `tests-reject/` 注解差集）接在
`run-reject.sh` 尾部；白名单见 `work/tools/guard-coverage-allowlist.txt`
（源码形状到不了的兜底）。

### 递归 z_fn 专用诊断 —— 已关闭

直接自调用报专用诊断。钉子：`tests-reject/rej-zfn-recursive.zig`。

### 函数末 drain 防御（勿删）

comp 退休路上的末关卡是**防御性加固**：按构造不可达，失效条件一旦成立它就从“冗余”变“必需”。
论证与沿革见 git 历史与 2026-09-13 前后 sessions。源码注记见 `z_lower.zig:6003` 一带。

### LLVM 后端 NYI 看守

`codegen/llvm.zig` 的 `todo(` 真臂（1 处转发除外）属**上游缺口**，非本 pass 引入；语料 0 命中。
已定性四族：inline asm 非法约束/重名 5 处（命中即拒非法程序）；饱和浮点 3 处、向量移位标量 rhs 5 处、
bitcast 向量↔零长数组 2 处（Sema 先拒，到不了后端）。本轮不动（LLVM-only 目标）。
复查命令：`grep -n "\.todo(" work/zig-src/src/codegen/llvm.zig`（应得真臂 + 1 转发）。

### `switch ... continue :label` 在 z_fn 体里被拒 —— 已关闭（真支持 2026-10-17，`55fe7e9c`）

两步均已落地：诊断口径（`bc760254`）让报文点名构造；真支持把 `loop_switch_br` 降成可降级容器——
操作数进帧槽，头部分派 `load 槽 → switch_br`，`switch_dispatch` 存槽后回跳（与既有“`.br` → 值载体”
同构）。槽随帧存续（loop-carried），跨挂起与跨 run 由既有 spill 链承接。
发现、取证与逐步规划见 review-report 的同名条目；回归钉：`tests/switch-continue-*.zig` 11 例
（参数 / 局部 / 复合结果 / resume 值 / 派生值 / plain call 值 / dispatch 在挂起后 / 嵌套双 switch /
站结果操作数 / case 内挂起 + cancel / `break` 混用）。

### 宽分派形状悬崖 —— 已关闭（2026-10-18 发现并删除，`e0ab7769`）

* **症状**：站数足够多的合法 z_fn 被拒。最小复现：1100 个 `@yield()`（或一行 `inline for` 展开到同样宽度）
  ⇒ `error: z pass could not lower z_yield: emit_shape`。
* **机理**：`checkLowered` 的容器 BFS 带着一条 `max_bodies = 1024` 上界，注释把它写成“防御性工作上界”；
  但发射体的**入口分派每站一臂**，每个 case 体都入队一个“体” ⇒ 上界被合法宽度命中（站数 ≥1023）。它不是
  工作量上界，是**形状悬崖**：BFS 收集的体是嵌套的、每个只入队一次，走查对 AIR 线性，本不需要上界。
* **处置**：删除上界；回归钉 `tests/many-stations-wide-dispatch.zig`（`inline for` 展开 1100 站，编译并
  跑对 `done=8`）。水线 539 · 63 · 64 · 8，指纹 `919f54d9`。
* **台账自省**：本条与本文件“功能面清零”的判断**冲突**——既有语料里没有触发它的形状（它只被“每站一臂”的
  宽度触发）。凡再遇到“某个内部上界把合法宽度/深度读成形状”的写法，按本条办：删上界（若走查本就线性），
  或换成真正的语义判据，并补一条回归钉。

---

## 2. 复现命令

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

### 现行水线（唯一基准）

指纹 `50508c6d68015151964bbf2bfdf8fb5095a487ad46e007c84ee4e583ff2d6dae`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 D184：`actorFieldRef` ⇒ `enumFieldRef`（14 处：1 声明 ＋ 13 调用）＋ 参数 `actor_ty` ⇒
`enum_ty` ＋ doc 改为按机制陈述（并去掉 9/13 这个会腐烂的计数）。**全量四腿**：正例 **563/563**
（558 ＋ 4 探针转正 ＋ 1 新钉子）、拒降 **70/70 ＋ 26 闸**、单元 **70/70**、探针 **8 ＋ 1 例文档化崩溃**。
（前一条水线 `74c2b48c…`，D183 `Task.fromCtx`；再前 `f3373619…`，D182 文档收口。
两次中间构建的读数分别为 563/563 与抽样 13/13＋12/12，完整记录见 `review-zlower.md` D182–D184。）

> **待验证（Arch 主机，下个工作日）**：上面这个指纹只在家侧（Ubuntu 24.04／GCC 14.2）验过。
> Arch 主机（GCC 16、glibc 2.44、binutils 2.47）上需跑一次 `./work/build.sh --full`，
> 两件事：① 自举链在当前树是否仍绿（`-DZIG_TARGET_TRIPLE` 会由 `gcc -dumpversion ≥ 16` 自动选中）；
> ② 「坑 14 的精确姿势」`stage3/bin/zig build-exe <test> -lc` 是否仍 exit 0。
> 取证清单与三种错误措辞的分层判据（`fatal linker error` = stub linker／`error in <f> (.sframe)`
> = 旧 GNU ld／`unknown ... type` = LLD）写在
> `docs/discussions/2026-10-27-sframe-crt-link-failure-attribution.md` §6。本条指针放这里，
> 是因为 `discussions/` 按 `docs/README.md` 的约定不进索引表，而这项验证不能跟着一起被埋。

指纹 `711219edad6dd839e12d5633b8fe8ed992815033f68710ffdff331eecd7ae9fa`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 D181：`synthesize` 词族从自有源码清除（子调用构造函数改 `appendChildCall`，与
`appendCall` 同族；spawn 展开白名单改 `spawnExpansionTag`；drive 序列累加器改名 `sequence`；35 处注释 ＋ 3 条诊断文本改 build/append 动词；allowlist pin 同步）。自有 6 文件
`grep -i synthesi` 0 命中，残留 13 处为上游原文（基线比对）。build OK、抽样
**113/113**、`run-reject.sh` **rc=0**（70/70 ＋ 26 闸）。全量四腿未重跑（无逻辑改动）。
（前一条水线 `d9655194…`，D180。）

指纹 `d965519410ff0d9ab5e68f5a377cf59480a79363cd2f1ac4f9a0089420420933`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 D180 措辞清理（子调用构造函数改名，见 D180／D181 ＋ 8 处注释 ＋
port checklist §3 重写，无逻辑改动）：build OK、抽样 **113/113**（`zcall spawn drain cancel`）、
`run-reject.sh` **rc=0**（70/70 ＋ 26 闸，含被改名触发的 `check-section-map.sh` 已同步）。
全量四腿未重跑（用户裁定：无逻辑改动）。
（前一条水线 `cad428d8…`，跨端 MachO 复测。）

指纹 `cad428d89b088b3d28754da72eda9843fe3d66f303a17ba135f4c75ee8fb4588`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 跨端 MachO 修复（`fac0ea38`，只动 `src/link/MachO/Atom.zig` ＋ 工具）之后的复测：
zpass 侧源码与前一条指纹相同，四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋
1 例文档化崩溃；13 闸牙 sweep 13/13。D176／D177／D178 的读数不受影响（口径在 z_lower），
本条证明的是这台二进制在当前树上仍然全绿。
（前一条水线 `d60efd11…`，D178。）

指纹 `d60efd11d505a47bb31a9f874acdf08f4b681fd8b749b20501dc73d1d649e04b`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 槽位复用上界（D178）：`local promotion` 补 `frame_fields`／`bytes`／`max_slot`；
上界 = `bytes - max_slot` ⇒ 全语料 **942 B**（494 body，0.95 B/帧），**80.6% 的 body 只有 0 或
1 个本地槽** ⇒ 复用不做。四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋
1 例文档化崩溃；13 闸牙 sweep 13/13（本机实测）。
（上一水线 `0ee93a9cb9b565be2f5afc3763d693c93b0929e2693be4ad07f7a8bca7a1169d`。）

指纹 `0ee93a9cb9b565be2f5afc3763d693c93b0929e2693be4ad07f7a8bca7a1169d`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 locals 侧的按需比率（D177）：`local promotion: defs=… slots=…` 覆盖站结果／容器／
allocs／resume／循环 switch 五档；全量 **926 候选 → 537 槽（58.0%）**，42.0% 未进帧；
`locals` 组 3,753 B / 12,207（30.7%，均帧 3.8 B，993 帧）。四腿 **558/558** ＋
**70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋ 1 例文档化崩溃（本机实测）。
（上一水线 `0233bea08b6cad98e075972cf64e00cfef4c4751019e9443b6f50a91dbc10beb`。）

指纹 `0233bea08b6cad98e075972cf64e00cfef4c4751019e9443b6f50a91dbc10beb`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-27 spills 侧的按需比率读数（D176）：`spillAnalyze` 记候选数，槽位落盘处打
`spill promotion: defs=… slots=…`；全量 **8,365 候选 → 207 槽（2.5%）**，97.5% 留寄存器；
`spills` 组 1,260 B / 12,207（10.3%，均帧 1.3 B）。四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋
70/70 ＋ 12 探针 ＋ 1 例文档化崩溃（本机实测）。
（上一水线 `333ce50f7461574edd23fda1b043599ab7e249ebcd9890157d7c9c4c4ddcb66e`。）

> 办公室 2026-10-26 用 detached worktree ＋ `zig_co_source_fingerprint` 复算了本表四个指纹
> （`45b8f877`／`750f72f1`／`afc2e802`／`333ce50f`），与台账首列一致；腿的读数标注了测它的机器。

指纹 `333ce50f7461574edd23fda1b043599ab7e249ebcd9890157d7c9c4c4ddcb66e`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 `AllocDemote.later_segment` 改名 `different_segment`（D174）：判据是 `!=`，
不是“更晚”；container 的 child body 先于其后的成员落位，所以 `user_seg < alloc_seg`
是真实形状。四腿（家端实测）**558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋
1 例文档化崩溃。办公室只复核了指纹与闸数，未重跑。
（上一水线 `afc2e80277f50f3de90a2701aea261999c889de1d874324e8240d253a4d91545`。）

指纹 `afc2e80277f50f3de90a2701aea261999c889de1d874324e8240d253a4d91545`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 三个上游文件（`Zcu.zig`／`Air/Liveness.zig`／`Air/Legalize.zig`）注释普查：足迹 +154/−0，逐行核对 154 行，1 个发现（`Legalize.zig` 的 `.z_label` 缺理由）已修。四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋ 1 例文档化崩溃。
（上一水线 `750f72f176d270e20a8ffb60ad4b8ad8b8bbb6983a29f289aa622942468b3949`。）
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 验证器拒绝可判读 ＋ 故障注入门：四个拒绝点交出 `emit_shape`，支配失败不再被报成“不支持这个指令”；新门 `check-zverifier-teeth.sh` 四种植入各被指名拒绝，闸 25 → **26**。四腿 **558/558** ＋ **70/70 ＋ 26 闸** ＋ 70/70 ＋ 12 探针 ＋ 1 例文档化崩溃。
（上一水线 `45b8f8770c7024460e50cf640029e5166d44e12c1621f8435634e6c48ed0a89c`。）

指纹 `45b8f8770c7024460e50cf640029e5166d44e12c1621f8435634e6c48ed0a89c`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 两个 `z_label` 共用一个 id 改为拒编（D168）：`label_block.put` 的静默覆盖
会让引用该 id 的分支走到错误的块，而查重复的探针比较的是 `Air.Inst.Index`，对这类重复
失明。改为 `getOrPut` ＋ `found_existing ⇒ gateFail("duplicate z_label id")` —— id 来自
单一计数器，重复说明计数器错了（pass 的错，不是程序的），decline 会把它报成“不支持这个
形状”。证据用源码变异（钉住 `after_label` ⇒ 真实 `loop` 体 abort），因为 id 存在
`air_extra`、注入点造不出。四腿（家端实测）558/558 ＋ 70/70 ＋ **25 闸** ＋ 70/70 ＋
12 探针 ＋ 1 例文档化崩溃。
（上一水线 `0ed17c17849df9acd2d975c2070095222150a65e74142fe65a85c4e7c4701e70`。）

指纹 `0ed17c17849df9acd2d975c2070095222150a65e74142fe65a85c4e7c4701e70`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 `-O4` 归一化撤销（D164）：`zig cc` 原样转发用户拼写，`-O4` 由 driver 视为 `-O3` 并给
deprecated 告警（`-Werror` 下直接报错），门改钉"原样转发"（`-O3` 与 `-O4` 各一条缓存条目 ＋ 同拼写
两次仍一条的对照）。门与单元腿保持绿（25 闸、单元 70/70）。
（上一水线 `06a89ae40b9ad54a4451222958811924b71edb4b39136fcfa53058e921808745`。）
指纹 `06a89ae40b9ad54a4451222958811924b71edb4b39136fcfa53058e921808745`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 C/C++ 优化级别映射落定（提案 `docs/discussions/2026-10-26-c-cpp-optimization-level-mapping.md`）：
`addCCArgs` 的 `ReleaseFast` 改 `-O3`，`.ReleaseSafe` 的交叉引用注释改自足；`zig cc` 的所有 `-O`
级别都**原样**转发进 `cc_argv`（`-O4` 也原样转发：由 driver 归一到 `-O3` 并给出 deprecated 告警，
fork 不改写用户拼写），于是级别既到达 Clang 也进入 C 对象缓存键。新增门
`check-c-opt-flags.sh`（拒降腿第 **25** 道）：参数表（九级）＋ 模块模式映射 ＋ 两条路端到端跑起来。
**本轮的腿按判别性选择**：改的是 C/C++ 编译路径，只编译 .zig 的正例语料走不到 `addCCArgs`，
所以 `run-tests`/`run-probe` 不构成证据（正例跑了一次 558/558 仅作旁证）；判别层是门本身
（改前旧编译器 ⇒ 门 FAIL；`--zig /usr/local/bin/zig` 复现同一条失败）与 `run-unit` **70/70**。
指纹 `06a89ae4…` 那一版曾把 `-O4` 归一化成 `-O3`，本轮撤销（实测：告警是用户唯一的换代信号、
`-Werror` 下直接报错并给出修法；改写一个拼写是没人要求的策略，且别名表归 Clang 维护），门因此改钉
"原样转发"——`-O3` 与 `-O4` 必须各留一条缓存条目，并带"同拼写两次仍一条"的对照。
（上一水线 `70d184dd49bced82280feda6c701b6edeb9f104fa5658a0dcb95a0818e110e54`。）
指纹 `70d184dd49bced82280feda6c701b6edeb9f104fa5658a0dcb95a0818e110e54`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 fork 默认值落定（提案 `docs/discussions/2026-10-26-zig-build-summary-default.md`）：
`lib/compiler/build_runner.zig` 把非 watch 的 `zig build` 默认摘要从 `.failures` 改为 `.all`
（`--watch` 保留 `.new`，帮助文本与成功路注释同步），并新增门 `check-build-summary-default.sh`
挂在拒降腿 —— **闸 23 → 24**。门读的是行为：默认成功必须打出 `Build Summary`，`--summary
failures`／`none` 必须沉默，`--help` 不得再称 `failures` 是默认；牙口用安装副本变异验证过
（改回 `.failures` ⇒ 门 FAIL，恢复 ⇒ OK，无需重建）。四条腿全量并逐项与上一水线相同：
正例 **558/558**、拒降 **70/70 ＋ 24 闸**、单元 **70/70**、探针 **12 ＋ 1**、`perf-` **8/8**。
（上一水线 `dc2f838dff091a5634091b10d94655f79f1a08a8e093514b830db956e263047d`。）
指纹 `dc2f838dff091a5634091b10d94655f79f1a08a8e093514b830db956e263047d`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 两项结构落地（D160 ＋ D161）：`Layout.init` 的三条投递普查抽成 `reportTierCensus`
（放在 `reportFrameBytes` 旁，日志顺序逐行不变）⇒ 四段阶梯连成一段、参数 **11 → 9**（`run: *PlanRun`）、
220 → **200 行**；`emitPlan` 补上按名字列段的**顺序契约** doc，并把"首次增长前不许 append"从注释变成
**恒常钉**（`entry_air_len` 比对 ＋ `ice`）。四条腿全量并逐项与上一水线相同：正例 **558/558**、
拒降 **70/70 ＋ 23 闸**、单元 **70/70**、探针 **12 ＋ 1**、`perf-` **8/8**。钉子的牙用变异验证过
（插一条真 append ⇒ 单例在中止点 ICE；撤回 ⇒ 558 全过）。
（上一水线 `e1da7139d468b19a652cb0aad8cd733f60491a488a6123f131cbeb898c7fad7b`。）
指纹 `e1da7139d468b19a652cb0aad8cd733f60491a488a6123f131cbeb898c7fad7b`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 短注释弧收尾：`z_lower.zig` 的 **537 个不超过四行的注释块 / 1,256 行**逐块读完（工具
`work/tools/short-comment-census.py --list 1 4`，再用区间覆盖复核"未读块 0"），十二个区里修 **11 处**
说错的注释 —— 都是"理由反了"或"规矩反了"，没有一处错别字 —— 另记 1 处改名（`actorFieldRef` ⇒
`enumFieldRef`；属代码改动，当时未做，**2026-10-27 已做**，见 `review-zlower.md` D184）。
四条腿全量并**逐项与上一水线相同**：正例 **558/558**、拒降 **70/70 ＋ 23 闸**
（`guards=49 covered=37 gaps=0 pins=16`、`audit 0 findings (83 impure scopes)`、`anchors=86 stale=0`、
`tags=221 arms=194`、`emitBody arms 36`、terminator 11/3）、单元 **70/70**（`z_lower` 过滤 22/22）、
探针 **12 ＋ 1**（`void-switch-plain` 既定崩溃）、`perf-` **8/8**。逐项相同正是这次要的证据：
注释编辑没有碰到任何一行代码。
（上一水线 `f9a1224f58ececcce7099932378ebc6863945a1321a63c1f0cb7db762e573d22`。）
指纹 `f9a1224f58ececcce7099932378ebc6863945a1321a63c1f0cb7db762e573d22`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-26 测试锚点改造（D153）：锚点从 `_ = z_lower.ZFnRecord;` 改成 `_ = z_lower.zLowerFnBody;`，
`ZFnRecord` 收回私有；机制读的是"命名空间被扫到"，最小复现证明 `&f` 会让被测函数进二进制、裸引用不会。
四条腿全量逐项与上表相同，单元 **70/70** 正是判据（那 16 个内联测试若掉队会变成 54）。详见下方锚点条目。
（上一水线 `0bd84055d0563159927e51f4e2969f0a71d87b74d5e267836b1a1edc6ba769b7`。）
指纹 `0bd84055d0563159927e51f4e2969f0a71d87b74d5e267836b1a1edc6ba769b7`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 `z_lower.zig` 注释全文普查：2,772 行注释、183 个注释块逐块核对，5 个发现（过时数字、孤儿文档、不指名的引用、字段名错、过时的“未决事项”）全部修正。四腿 **558/558** ＋ **70/70 ＋ 23 闸** ＋ 70/70。
（上一水线 `cc892575849e5383ec2a750ac364b9cd7cdd5f627a2558dac6823b792ab507dc`。）
指纹 `cc892575849e5383ec2a750ac364b9cd7cdd5f627a2558dac6823b792ab507dc`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 `emitBody` 拆分：321 → **136 行**，嵌套 8 层 → **6 层**，七个大臂抽成方法；门
`check-body-container-lockstep.py` 跟进一跳委托（变异验证过）。四腿 **558/558** ＋ **70/70 ＋ 23 闸** ＋ 12+1 ＋ 70/70。
（上一水线 `8e4c3123ebe24b847dc1f16de1410f68318f45b12af479000ba3dc4726d8ea46`。）
指纹 `8e4c3123ebe24b847dc1f16de1410f68318f45b12af479000ba3dc4726d8ea46`
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 坏味道横扫（16 文件 113k 行，我们自己的代码两项全 0，含 `AstGen.zig`）＋ S4 判定
（`Emitter` 不是阶段混住）＋ 死字段 `result_ty` 删除。四腿 **558/558** ＋ **70/70 ＋ 23 闸** ＋ 12+1 ＋ 70/70。
（上一水线 `1ed7d8bf1f320e22bcf33e31a2ac6eefa9f5f16619be033e4bc675ba1957750a`。）
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 第二轮坏味道普查（盲区三维）＋ 三条处置：孤儿文档各归其位、重复查找合并到 `Survey`、
`anyopaque` optional 统一拼法。四腿 **558/558** ＋ **70/70 ＋ 23 闸** ＋ 12+1 ＋ 70/70。
（上一水线 `69089d1408719c0a9d42ef36cd5bb7e2f9e278796ea55d0133256bc6f2a86a15`。）
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 处置弧**自我 review**（19 笔逐笔复审）：12 笔实质改动无 bug；唯一修正是一处注释不完整
（`drains_used` 改 set 只讲渐近收益，未讲常数成本）。验证：**558/558** ＋ **70/70 ＋ 23 闸**。
（上一水线 `2b9c9a7b0a56dfcd868bb5d0d7fa3fae4bdf1a6c4221f4f89311e88c9d93e03e`。）
（`cat work/zig-src/build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
2026-10-25 P5 六条（杂项）——**diff review 的 28 条 OPEN 全部清零**：R1-02 CMake 依赖改
`rev-parse --absolute-git-dir`（并两处合一）；R1-03/R1-04 把 LLVM-only 早退杀死的两个上游错误写进
注释（R1-04 实测后才知两处**结果不同**：上游走 self-hosted 能编，fork 报
`EmittingBinaryRequiresLlvmLibrary`）；R2-05/R2-06 消两处同形复制；R3-03 删 `machine_ret_ty`
的冗余写入（前提 `!has_body && is_z_fn` 不可达，由 `AstGen.zig:4185` 保证）；R6-31 `drains_used`
改 set；R6-35 写清锁的边界。四腿全量：**558/558**（含 5 个 drain 用例）、**70/70 ＋ 23 闸**、
**70/70**、**12 ＋ 1**。
2026-10-25 P4 两条（fmt 规约与卫生）：R2-03 `parser_test.zig` 补 **5** 条 fmt 往返测试（344→349），
变异验证有效；R2-04 `tests/` **210/559 → 0**（+926/−284，无 token 变化，558/558 仍绿），
顺手也清了 `tests-reject`（18）/`tests-probe`（4），四个目录现在全部 **0 不合规**。
**两个计量陷阱已记入 `upstream-diff-review.md` §36 P4 批**：`zig test` 默认读构建快照的 std（必须
`--zig-lib-dir` ＋ 测试文件移出模块树）；`fmt --check <dir>` 把不可 parse 的文件报成格式问题
（必须逐文件 `find | xargs`）。
2026-10-25 P3 三条（报文与命名契约）：R6-18 把 29 处 `spawnSkip*` 的 reason 从源码条件文本改成症状名；
R6-08 把 `.survey(else)` 与 `.emit_shape` 的括号改冒号（现在真的只有一种句型，且与 `tests/` 里
8 处注释引用的写法一致）；R6-13 重命名三个非 ICE 的 `assert*`。四腿**全量**：正例 **558/558**、
拒降 **70/70 ＋ 23 闸**、单元 **70/70**、探针 **12 ＋ 1 文档化崩溃**。
**重命名扫全仓**（纪律现场验证）：6 处代码声明/调用之外，还拉到 `check-body-container-lockstep.py`
（写死了旧名，重命名后门直接红）与 `check-glossary-anchors.py`（`stale anchor`）；两个门都按设计工作。
2026-10-25 P2 七条（判据不在现场，全改注释）：三个源码文件仅注释变动，重建后验收 **23 闸** 与
zcall 54/54、mixed 6/6。
**fmt 口径**（重要）：一律用仓库根目录的 `./zig`（symlink 到 `work/zig-src/build/stage3/bin/zig`），
**不能用宿主 `zig`**。fork 新增了 `z_fn`/`z_call` 两个关键字，宿主 0.15.2 的 fmt 会报四个假阳性
（它想删掉 `@"z_call"` 这类合法标识符上的冗余引号），而 fork 的 fmt 对同样四个文件全过。
2026-10-25 P1 六条（守卫补齐：`FrameLayout.audit` 等式、溢出即编译错、两处 `debug.assert` → `assertAlways`、
三张 drain 表长度、comptime 事实搬进 comptime 块、terminator 新门）：`z_lower.zig` 那批四腿**全量**
（正例 **558/558**、拒降 **70/70**、单元 **70/70**、探针 **12 ＋ 1 文档化崩溃**）；随后只加 `llvm.zig`
注释与新门，重建后验收 **23 闸**（新门计入）与 ret 30/30、zcall 54/54；新门两份变异各自红。
上一批 P0 四条（错误回溯注释、调试信息零位字段、结果位置标注、空版本元数据）：
R5-01 纯注释（重建＋抽样）；R3-02 改 `llvm.zig` 后四腿全量；R2-02 改 `AstRlAnnotate` 后四腿全量
并多跑 16 个 `zig-source-ast` 工具测试；R1-01 只改 `build.zig`（空串 exit 1 实测）。
上一笔 D135（`emit_shape` 带 step 名 ＋ `DrainBodies` 迭代器 ＋ 两个 doc）改了**用户可见报文**，
所以四腿**全量**重测：正例 **558/558**、拒降 **70/70 ＋ 22 闸**、单元 **70/70**、探针 **12 ＋ 1 文档化崩溃**
——与基线逐项相同，说明只有文本变了，没有形状被新拒或新放。
D132／D133（`ed60f541…`）是纯注释，按 D76 先例重建不跑四腿、抽样 35/35；D131（`f9b8ac68…`）与
D129（`ba4ee2b2…`）两棵各自**全量**且逐项相同（中性重构 Δ0）。
本表此前停在 `05cc22e1…` 未跟树：其间每次重建只在台账记读数，于是表里的单元 69/69 与探针 8/8 早已是旧值，
闸数 23 也与脚本实际（D123 之前 20、之后 21）不符——闸数的正确口径见台账 D123／D124。故 D125 一并按实测刷新：
单元 69 → **70**、探针 8 → **12 PASS ＋ 1 文档化崩溃**、闸 23 → **21**（不是删门，是口径订正）。

上一块（`emitSwitch` 拆分）接在 `expandSpawnOne` 两刀之后，最长函数换成了 `emitBody`（463 行）。`3fed209f` 把它的
switch 臂（124 行：收集每个 case 的体/项/区间五张表 → 按源序发比较链 → 递归各臂）抽成
`emitSwitch`：这条臂是整趟走查里唯一同时持有五份分配的地方，且带自己的规矩 —— **先收集再发射**，
因为发射会 append `air_extra`、搬走 case 迭代器正在读的借用切片。`emitBody` **463 → 343**，
`emitSwitch` 124；审计的 impure scope **67 → 68**（新方法 append body，与内联时同责）。
前两块分别是 `expandSpawnOne` 480 → 306（`SpawnSite.decode` 承接解码半，`906ece8b`；
`resolveChildFrameType` ＋ 统一拒绝日志，`96e6e5fa`）与坏味道审查三批（D106：`emitPlan`
1,134 → **362**、`Emitter` 34 → 23 字段、`SpillPlan.users` → `OrderWalk.users`）。
分割记录见 `docs/sessions/2026-10-23-{emitplan-split,spawn-site-split,handoff-home}.md`。
全档最长函数现为 `Walker.visit` 与 `emitPlan` 各 362 行；前者**不动**（222 个 tag 分支的单点
穷尽性），后者再切要先给 `survey`/`plan`/`spill`/`order_walk`/`spawn_calls` 一个名字。
两件顺带的整顿：`check-build-config.sh` 改用 `$ROOT_DIR/zig`（原用 PATH 上的 stock zig 评价 fork 的
`build.zig`，“能过”只是两个客户端的巧合），`run-zig-source-ast.sh` 保留 stock 0.15.2 并注明理由
（其基线夹具写死 0.15.2，换 fork 二进制直接 `BaselineDescribesAnotherZig`）。

| 腿 | 读数 |
|---|---|
| 正例 | **558/558**（`./work/run-tests.sh`；D100 新增 `tests/actor-ret-encoding.zig`） |
| 拒降 | **70/70 ＋ 23 闸 `rc=0`**：`cases=70 annotations=71 matched=71 uncovered=0 mismatch=0 noann=0 nofile=0` · `duplicate diagnostics OK logs=70 error_lines=71 duplicates=0` · `pseudo residue OK` · `guards=49 covered=37 gaps=0 allowlisted=12 pins=16` · `zon z keywords OK fixtures=3 refusals=2 panics=0` · `ir verifier OK flag=unconditional verifier_sites=2` · `build config OK stage3_dev=llvm_only mismatch=rejected` · `section map OK sections=17` · `audit done: 0 findings (83 impure scopes)` · `anchors=86 searched=5 stale=0` · `spec refs 0` · `source doc refs 0 occurrence(s) over 171 source file(s), 211 doc(s)` · 四形状 `switch=1 indirectbr=0 blockaddress=0` · `demote: loop_carried=9` · `coverage: 902 instruction(s) over 6 pin(s)` · `z renderings: z_call=5 z_condbr=21 z_yield=12` · `air data tags=221 narrow=35 overrides=35 cited=8 arms=194` · `walk tags=221 visit=217 live=221 extra_rows=34 abstain=4` · `body containers agree in all three places` · `every non-register tag has an arm` · `emitBody arms accounted for: 36 = 10 container + 23 non-register + 3 declared exception(s)` · `check-terminator-arms: 11 consulting arms, 3 skipping arms` |
| 单元 | **70/70**（`./work/run-unit.sh`） |
| 探针 | **12 PASS ＋ 1 文档化崩溃**（`./work/run-probe.sh` 全套 13 例；崩的是既有的 `void-switch-plain`，上游同形同样崩；`perf-` 子集 **8/8**） |

**2026-10-26 办公室机复核**：拉取到 `6bbf918e` 后重建，指纹与上表**逐字节相同**（`0bd84055…`），四条腿逐项复现
（正例 558／拒降 70 ＋ 23 闸／单元 70／探针 12＋1、`perf-` 8/8）。这张表此前停在 D136 之前的一棵树上，
本次按实测刷新；三处变化都属于「读数该变」：

- `tags 222 → 221`、`air data arms 195 → 194`、`emitBody arms 37 → 36`：`aca890a7` 删掉了 AIR 层没有任何
  生产者的 `z_task_ty` tag（ZIR 侧同名指令与 `Zcu.z_task_ty` 表仍在，那是另一层的东西）。
- `guards 51 → 49`、`covered 39 → 37`：`c6cd576b` 把三条 `@task`／`@yield`／`z_call` 的 `… outside z_fn`
  字面量折成 `what ++ " outside z_fn"` 一个模板，于是扫描器只看得见带前导空格的那一条；**渲染文本未变**，
  证据是拒降的注解匹配仍 `71/71`（那 3 个用例按原文各自钉着）。`gaps=0` 说明没有守卫因此失去覆盖。
- `audit 76 → 83 impure scopes`、`anchors 82 → 86`、`doc(s) 206 → 210`：新拆出的步骤各自成为 append 的位置
  （D108／D110／D146），文档与锚点随本批新档与 D136–D148 条目增加。

**2026-10-26 测试锚点改造（`f9a1224f…`）**：`Zcu.zig` 里拉 `z_lower` 进测试图的那句锚点，从
`_ = z_lower.ZFnRecord;` 改成 `_ = z_lower.zLowerFnBody;`，`ZFnRecord` 随之收回私有（D153）。锚点机制
读的是 `ScanDeclIter.scanDecl`：**命名空间被扫到**就收该文件的 `test` 声明，与引用的是类型还是函数无关；
最小复现还证明 `&f` 会让被测函数真的进二进制、裸引用不会（`work/tmp/u68/` 五变体，含"删掉锚点就只剩
1/1"的对照）。四条腿全量且逐项与上表相同（558／70＋23 闸／单元 70／探针 12＋1、`perf-` 8/8），单元仍
**70/70** 正是判据：那 16 个内联测试若掉队，总数会变成 54。本表的 `doc(s)` 读数随之 210 → **211**。

从 2026-10-22 的水线（`226f7441…`，拒降 67／闸 18）到本块的变化都属于"读数该变"的那一类：拒降 67 → **70**
（D88 补三条钩子签名钉子）、闸 18 → **20**（新增 `check-duplicate-diagnostics.sh` 与
`check-zon-z-keywords.sh`）、`uncovered` 1 → **0**（D86 的重复诊断消失）、`guards` 35 → **45**、
`covered` 29 → **39**（D88 把 `ZTaskContext` 纳入清单）；闸 20 → **21** 是 `check-ir-verifier.sh`。
`fbc9e190 → fb6fbf3c` 只是改名；`fb6fbf3c → da8d287d` 只动审计的跳过集与门限（opt-in 调试面）；
`da8d287d → 9bf8ad53` 只动 `dev.zig` 的分类断言与新增的门——三条腿读数逐项相同。
下面的日期条目是历史记录，不随本块刷新；引用旧条目时连指纹一起引。

四条腿在 2026-10-21 按同一指纹 `5bb61a85…` 逐条重测（该指纹是 D48 的谓词统一后的重建：正例 556，单元因新增两枚
单测从 64 变 66；正例含 spawn 递归两例；探针腿的口径仍是 `perf-` 子集）；
`e7200aa4…` 只改伪指令标签清单的书写顺序（按因果：`z_yield` → `z_call` → `z_spawn` → `z_resume` → `z_cancel` →
`z_task` → `z_task_ty`，switch 分支/list 元素顺序，无代码路径变化），因此按代表性 case 抽查而非全量：
`run-tests.sh spawn cancel drain zcall zfn switch` 187/187、`run-reject.sh zfn recursive residue` 16/16 ＋ 全局闸绿、
单元 66/66；上表其余读数沿用 `5bb61a85…` 的全量测量；
`a66f6266…`（D47 的修复 ＋ 新测试，正例 555→556）与 `9295cdf1…`（D45 关闭的注释订正）上也逐条重测过，
读数同表；
`c52bc608…`（D49–D53 处置：三处注释改实述 ＋ `abiSizeSema` 的 `OutOfMemory`/`AnalysisFail` 由"当成形状不符"
改为上抛 ＋ `spliceAtLoc` 加一条不可达断言，另新增 `tests/resume-in-switch-else.zig`）：行为面只动错误路径与一条
不可达断言，按抽样纪律未跑全量——`run-tests.sh resume switch spawn drain` **81/81**（含新钉）、
`run-tests.sh zcall zfn cancel defer` **134/134**、`run-reject.sh zfn residue drain` **16/16** ＋ 全局闸绿
（`pseudo residue check: OK`、`air data … arms=195`、`guards=30/25/0/5`、`source doc refs 0 over 171`）、单元
**66/66**；上表正例的 557 ＝ `5bb61a85…` 的全量 556 ＋ 新钉单跑 PASS，尚未做全量重跑；
**2026-10-21 夜间补测（欠账落实）**：回家机 `git pull` 后在 `c52bc608…` 上重建（指纹逐字节相同 ⇒ 跨机可复现），
四条腿全量重测：正例 **557/557**（全量，非合成数）、拒降 63/63 ＋ **18** 闸 `rc=0`、单元 **66/66**、探针 **8/8**。
由此确认办公室的抽样结论成立，本表不再有"合成数"。新门读数里的 doc 计数随 `docs/` 变动（同一棵树上是 199；
办公室测的 198 是他们当时的 `docs/` 少了本仓新加的一份交接档），引用时连同代码树一起引，不要跨树比这个数。
`e06f068c`（doc 指针改实述）与 `1d397fa0`（把重复的说明合并成一段）都是纯注释改动后的重测，四条腿仍全绿。
**2026-10-21 深夜（`e5e9d86b…`，D54）**：`expandSpawnOne` 的两点插入加了落空自检（与 D53 同形的另一半）。
出口按构造不可达（位置刚由定位器给出、其间无体改写），行为面零变化，但按纪律仍**全量**重测四条腿：
正例 557/557、拒降 63/63 ＋ 18 闸、单元 66/66、探针 8/8；自检本身用一次性变异验证过（把 `param_pos` 改成
永不匹配 ⇒ `tests/spawn-self-recursive.zig` 立刻崩在新加的 `gateFail` 上，回退后指纹逐字节复原）。
**2026-10-21 更晚（`93ba0a83…`，D55）**：`allocStaysOnStack` 那条 `catch` 把走查的 OOM/`AnalysisFail` 当弃权吞掉，
改为 `try`（与 D51 的统一口径对齐）。今天不可达（走查不产生错误），行为面零变化，四条腿按纪律全量重测：
正例 557/557、拒 63/63 ＋ 18 闸（`demote: loop_carried=9` 等读数不变）、单元 66/66、探针 8/8。
**2026-10-21 再晚（`731689b9…`，D56）**：`FlatPlan.sites` 与 `planBuild` 的 doc 把"按体扫描顺序"写成
"按发射顺序"，改实述（IR 实测：if 体内 yield 的 rank 大于其后父体 yield）。纯注释，行为面零变化，同样四条腿全量重测。
**2026-10-21 末（`d6d3404b…`，D57/D58）**：五处注释承诺了已退役的"第二条路"（实际 decline 即报错），
以及取消守卫的"每个站点"改成"每个 `z_call` 站点 ＋ 驱动尾巴翻译 `.canceled`"。纯注释，行为面零变化，四条腿全量重测。
**2026-10-21 收尾（`c0200f73…`，D59）**：支配区间补三条单测（菱形／回边＋自环／无前驱块），单元 **66 → 69**；
变异验证过（把 `intersectDominators` 改成保留较浅者 ⇒ 菱形单测立刻失败），回退后源码指纹复原。四条腿全量重测。
**2026-10-21 深夜（`9acc76f6…`，D60）**：`LayoutSignature.verify` 的注释补上"扫描只覆盖展开新增的指令、
既有指令被改写的另一半由 `spill_defs` 比对兜住"。纯注释，行为面零变化，四条腿全量重测。
**2026-10-21 凌晨（`dd20e838…`，D61）**：两处分节标记把"第一次 AIR 增长"说错位——分析段头写着
`read-only` 却以 `lowerTries`（每次下降追加两条替身）开头，`Mutation point` 又声称"AIR 改动从这里开始"。
顺序本身是对的（替身必须先于走查存在），改的是措辞。纯注释，行为面零变化，四条腿全量重测。
**2026-10-22（`8f327130…`，D62）**：八处注释把已退役的形驱动管线当活概念（"第二条路"/"falls back"/
"shape-driven passes"），全部改为实述——纯注释，行为面零变化，按**用户裁定**（注释与排版改动不必全量）抽样：
`run-tests.sh spawn switch resume cancel drain` **107/107**、`run-reject.sh zfn residue` **16/16** 且 `rc=0`，全局闸
绿（`pseudo residue check: OK`、`guards=30/25/0/5`、`air data … arms=195`、`source doc refs 0 over 171`）。
同一笔把覆盖表 U38 的区间从 8900–9495 更正为 8900–**9504**（文件实际行数）。
**2026-10-22（`de1210b8…`，D63）**：`LayoutSignature.verify` 的五条自比换掉——它们把 capture 的 dup 与同一批
调用方数组比，恒真；代之以 `spawnExpansionTag` 白名单，对 `[capture_len, air_len)` 的每条指令要求"一次展开会
合成的东西"，否定即 ICE。这是**行为面可变**的自检改动（不是纯注释）：错误改上抛、弃权改 ICE，所以四条腿全量
重测：正例 **557/557**、拒降 **63/63 ＋ 18 闸**（`pseudo residue OK`、`guards=30/25/0/5`、
`air data … arms=195`、`source doc refs 0 over 171`）、单元 **69/69**、探针 **8/8**；另有一次性变异验证（多
append 一条 `.alloc` ⇒ `spawn-self-recursive` 崩在新 ICE 上，回退后指纹逐字节复原）。
**2026-10-22（`81f4b24c…`，D64＋D65）**：两处 z 槽位（`z_task_ty`/`z_ctx_validated`）的发布论证改为实述
（幂等 memo ＋ 读者先自写；加锁会与 `zRecordUserRetTy` 自死锁），并修一处换行残留的重复词——**纯注释**，按裁定
抽样：`run-tests.sh spawn ctx yield resume cancel` **123/123**、`run-reject.sh task-head` **2/2** ＋ 18 闸 `rc=0`。
上表四条读数仍记在 `de1210b8` 那棵树上；本指纹只做了抽样，未重跑全量。
**2026-10-22（`87deb7f6…`，D67）**：`zirZDeferDrain` 的 drain 锚点改为**入口取** ＋ 体分析后用
`std.debug.assert` 自查（把 AstGen 的"defer 里禁 `z_call`/`@yield`"变成 Sema 侧可检事实），表键也用局部；
行为逐字不变的硬化，四条腿全量重测（本表读数就在这棵树上）。
**2026-10-22（`9794432f…`，D68）**：`TaskHead.resolve` 补证 `entry` 的三元签名（`*anyopaque`、
`*anyopaque`、`?*anyopaque`）与返回 `ActorRet`——只证"是指针"不够，因为 spawn 用 bitcast 写入、驱动按固定
三元调用。四条腿全量重测（本表读数就在这棵树上）；变异证据：对调 `ztask.zig` 的 `entry` 末两形参 ⇒ 首个 spawn
例崩在新 ICE，回退后指纹逐字节复原。
**2026-10-22（`e4b1c3f4…`，D66）**：拆掉"`z_fn` 声明分析 → 钩子校验 → 回到该声明"的自指环（四处登记只取
`task_ty`，改调 `zGetTaskTypes`），并在两段钩子校验最前面报 `z_fn` 钩子（指在钩子自己的声明上）。
拒降腿 +2 例（65/65），其余三条腿读数不变；四条腿全量重测（本表读数就在这棵树上）。
**2026-10-21 深夜交接（`dd20e838` 不变）**：交接档落盘使 doc 计数 199 → 200（本门按运行时 `docs/` 树取
文件名集，代码树未动、指纹不变的核验依据就是 `.source-stamp` 仍是 `dd20e838…`）。
**2026-10-22（`226f7441…`，办公室批）：** 水线表整体换到 `226f7441`（拒降 67 例、guard 词汇表补 `@Task`、
指纹范围改为编译器全部构建输入）；回家机 `git pull` 后重建，指纹**逐字节相同**（跨机可复现），拒降腿本地复测 67/67 ＋ 18 闸 `rc=0`。
doc 计数 200 → **201**（两份新交接档；本门按 `docs/` 树现取文件名集，与代码树无关）。
**2026-10-22 上游文件审计半轮（`226f7441…` 不变）**：台账新增「上游文件 z 残差逐 hunk 审计」一节（基线 `.git-official` 0.15.2，34 文件 +3343/−82）与 D87–D90；其中 D87/D90 只改注释（`355bb2d6`/`27802b4d`），按 2026-10-22 的裁定**不重建、不跑腿** ⇒ 指纹 `226f7441…` 描述的是「最后一次重建的那棵树」，此后任何注释改动都不在它之内（`.source-stamp` 仍是该值，不是遗留在旧提交）——
指纹按内容算，注释也算内容，所以「不重建」的代价是 `run.sh` 的陈旧判定会把树判成 stale（exit 2）：
要在不重建的前提下跑矩阵，得显式 `ZIG_CO_ALLOW_STALE=1`；这正是该变量的用途，不是绕过检查。
`uncovered=1` 的来历已入账（台账 **D86**）：`on_finish` 是 `z_fn` 时 `@spawn` 路径把同一条诊断报两次。
该重复已由 `4ff3d236` 修掉（后到者只带 `AnalysisFail`），现读数 `uncovered=0`，并新增门
`check-duplicate-diagnostics.sh` 直接盯“同一错误行出现两次”这个形状。
**2026-10-22 处置批（`fbc9e190…`，D86/D88/D89/D90）：** 四项都在本机建完并全量重测四条腿。
D86 的机理由实测改写（两次顺序入口、深度都是 1：`zirZSpawn` 与 `zirZYield` 各调一次，**不是**重入），
修法是把 `zGetTaskInfo` 拆成外壳＋Inner，失败记在 `zcu.z_ctx_validation_failed` 上，后到者只带
`error.AnalysisFail`（上游对"依赖已失败"的协议）；`uncovered` 因此从 1 归 0。
D88 补三条钩子签名钉子，并把 `ZTaskContext` 纳入守卫清单（35/29 → 45/39，gaps 仍 0）。
D89 改 docstring（z tag 的打印臂也来自本 fork ⇒ 两侧同源）。D90 把 `ZonGen` 的 `.@"z_call"` 从
`unreachable` 改成点名拒绝，行为**优于**上游（上游同类节点仍崩，但那类节点从来不是关键字）。
新增两道门：`check-duplicate-diagnostics.sh`（同一 `file:line:col: error:` 出现两次即 FAIL，合成转录验证有牙）
与 `check-zon-z-keywords.sh`（三 fixture 含阳性对照，对着修前的编译器实测 FAIL）。闸 18 → 20。
本表为此后读数的基线：指纹变了先重建再重测，不拿旧读数比新代码。
**2026-10-23（`fb6fbf3c…`，办公室侧补齐全量）：** 回家机的改名树在这里重建，版本串
`0.15.2+ztask.fb6fbf3c…` 与家机逐字节相同（跨机复现再次成立），随后四条腿**全量**重测：
正例 **557/557**、拒降 **70/70 ＋ 20 闸 `rc=0`**、单元 **69/69**、探针 **8/8**。读数与家机逐项一致，
唯一差异是 `source doc refs … 201 → 202 doc(s)`——家机测那条门时本档的交接文件还没落盘（`58d3801c`
记过这件事），门按运行时 `docs/` 树现取文件名集，与代码树无关。水线表因此整体换到 `fb6fbf3c…`，
"正例 557 仍挂在上一棵树"的欠账清掉。下一步是台账 **D95** 的实验（把 `auditSkips` 的跳过集窄到
`{z_label, z_br}`，两次重建），以及 `assertions_on` 源码形状门、D97 意图单测、D99 引拒降例。
**2026-10-23（`da8d287d…`，D95 实验落地）：** operand audit 的跳过集从"全部十个 z tag"窄到标签类
（`{br, repeat, z_label, z_br}` ＋ 容器族），`zpass_tags` 删除。读数：z tag 渲染 **0 → 38**
（`z_condbr=21`、`z_yield=12`、`z_call=5`），分歧仍 **0**；上游 tag 的 857 条不受影响。
实验同时揭出第二层事实：审计点在 `emitBody` 末尾，会展开的伪指令（`z_call`/`z_spawn`/`z_resume`/
`z_cancel`）那时已不在 AIR 里——所以 D95 原先"把六个值操作数 tag 开回来"的候选本身是空的，真正
能审的只有残留类，`z_condbr` 是其中唯一带值操作数的 fork 自写打印臂。门新加下限：`z_condbr` 零渲染
即 FAIL（用旧形状的合成转录验证过有牙）。四条腿全量重测：正例 **557/557**、拒降 **70/70 ＋ 20 闸**、
单元 **69/69**、探针 **8/8**。D95 处置节见台账；剩下三步是 `assertions_on` 源码门、D97 意图单测、
D99 引拒降例。
**2026-10-23（`9bf8ad53…`，D97 ＋ `assertions_on` 门）：** 两个"造不出读数"的决策变成可检形状。
① `dev.zig` 加 comptime 断言（反射 `Feature`）：名字以 `_backend`/`_linker` 结尾的成员，`llvm_only`
下必须答得与分类一致，否则**编不过**——把"上游新增后端默认开"的 open 失败方向关上；副本变异三组
（未分类的 `amdgpu_backend`、backend 翻回 true、linker 翻回 true）逐组红。
② 新门 `check-ir-verifier.sh`（闸二十一）：`assertions_on` 恒真、不在任何 `#if` 内、两个
`VerifierPass()` 各自被它门住；六种变异（`#ifndef NDEBUG` 包裹、翻 false、删一个门、改名、站点进
`#if 0`、重复定义）逐组红，文件缺失退 2。
四条腿全量：正例 **557/557**、拒降 **70/70 ＋ 21 闸**、单元 **69/69**、探针 **8/8**。
剩下：D99 引拒降例，D94 的 20 条第一轮表行。
**2026-10-23（`9bf8ad53…` 不变，D99 处置 + 新发现）：**allowlist 的六条现在都必须带**可重跑的 pin**
（`tests-reject/…` 则验存在且仍带 `// error:`；`source:…has(…)` 则验字面仍在），无 pin 直接 FAIL；
六条共 **10 pin**，摘要多一列：`guards=45 covered=39 gaps=0 allowlisted=6 pins=10`。四种变异
（剥 pin／指不存在的用例／改 source 字面／移 source 文件）各自报 FAIL，原文件绿。做 pin 时发现**新缺口**
（台账 D100）：词汇表漏了 `std.ztask` 一族，四条守卫（含 `@Task()` 链上的 `std.ztask.Task not found`
与两条 `ActorRet` 形状/序检查）根本不在清单里——与 D77 的 `@Task` 同一族，待裁定是否加词汇表。
只有工具/文档变动，指纹不变；拒降腿重测 70/70 ＋ 21 闸。
剩下：D94 的 20 条第一轮表行，D100 的裁定。
**2026-10-23（`9bf8ad53…` 不变，D100 裁定 (a)）：** 词汇表加 `std[.]ztask`，实测清单 **45 → 51**（比候选
多两条：`std.ztask.Task not found` 与 `std.ztask.spawn_alloc not found`，同在 `@Task()`/spawn 链上）。
六条全部 allowlist ＋ pin（五条 `source:…has(…)`；枚举顺序那条改用正例 `tests/actor-ret-encoding.zig`
——它断言 `ActorRet` 两个变体编码为 0/1，是那个 ABI 事实的正面陈述，重排枚举先在它这里红）。pin 因此多
第三种形式 `pin: tests/<file>.zig`（验存在且仍带断言），改指不存在的用例已验 FAIL。
读数：`guards=51 covered=39 gaps=0 allowlisted=12 pins=16`；正例 **558/558**；拒降 70/70 ＋ 21 闸。
**2026-10-23（`9bf8ad53…` 不变，D94 处置 — 第二轮台账收官）：** 第一轮 20 条“只有批次名”的发现逐条
考古完毕，**20 条落在 4 笔提交上**（`Batch A`=`12bdd494`、`Batch B`=`66008c48`、`数据模型批次`=`5dc240d2`、
`审计/诊断批次`=`59b3cfa4`；`U20 单元记录` 是 D6 的交叉回答而非提交）。台账补了批次→提交表与逐条
证据表（每条一个 `-S` 串或 hunk 描述），表头写死的“18 笔”也去掉——它曾与 72 行共存。二十条全部一次命中：
当初的修复各自归一笔，缺的只是映射，**病理是“映射从未落盘”而不是“修复散落”**。
D1–D100 至此全部有落地行或裁定行，本轮台账无待办。
**2026-10-23（`9bf8ad53…` 不变，D101/D102）：**补完最后一块未读的表面——`build.zig` ＋ `CMakeLists.txt`
（+103/−32），上一半轮的范围只到 `src lib/std`。四条决策各自归类：`enable_llvm` 默认开（语料）、错配构建
拒绝（**新门**）、`stage3.args` 的 `llvm_only` 与 `CMakeLists.txt` 的声明（门＋结构）、`OUTPUT`→无条件
target（结构：stage3 没重建则版本元数据是旧的，`run.sh` 陈旧门 exit 2）。新门 `check-build-config.sh`
（闸 **21 → 22**）：实跑 `zig build --help` 验错配被点名拒绝，加两条源形状；四份变异副本各自红。
另记 D102（`-Dversion-metadata=` 空串 ⇒ `0.15.2+ztask.`，今天不可达，一行候选）。
**2026-10-23（注释-only 变更 `a247dac7`，指纹待重建）：**`z_lower.zig` 的 10 个 `Part N` banner 改成
**语义小节名**（拆成 17 节），导航图重复同一串名字；旧编号→新名对照在台账 D1 节。原因：九个旧号
（4–8、11、12、14）被删后只剩空号，导航图仍在列它们（D1 的同类），而那套“稳定标识”的理由已
无人使用——全文件没有任何一处引“Part N”。新门 `check-section-map.sh`（闸 **22 → 23**）：导航图 ↔ banner
内容与顺序、重名、空节三检；五份变异副本（改名、删条目、换序、空节、重名）逐组红，实树 `sections=17`。
此次只改注释 ⇒ 未重建：**本块指纹仍是一次构建的 `9bf8ad53…`**，而工作树已不同；下次全量前先
`./work/build.sh`，或显式 `ZIG_CO_ALLOW_STALE=1`（后者就是为这种情形存在的）。拒降腿已在 `ZIG_CO_ALLOW_STALE=1`
下重测 70/70 ＋ 23 闸。
