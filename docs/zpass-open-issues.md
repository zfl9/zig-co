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

---

## 0. 现行契约

> **范围纪律（用户明确）**：本轮工作**只优化 `z_lower.zig` 内部实现**（帧统一 / 发射器统一 /
> 扁平化 / 判定与发射分离），**不是重构或推翻 `zpass-final.md` 的语义**；actor ABI、`ZTaskContext`、
> `Result`/`ResumeArg`、两原语与禁 mix 规则、以及既有测试期望**一律不动**。判据是
> “**行为等价的实现更简单**”。

> **std ↔ pass 契约面**：`lib/std/ztask.zig` 是**人能改的源语声明** ⇒ pass 对它的依赖一律
> **按名证明、失败即响亮拒降**，不靠“记得同步”。现四条：① Task 头 5 个保留字段（`entry`/`alloc_align`/
> `alloc_size`/`state`/`canceling`）**名 → 声明 index**；② 这些字段的**类型形状**；③ `state` 的 **5 个变体序**
> （`running/yielded/resuming/done/canceled`）—— 以上三条在 `TaskHead.resolve`，每个 actor 解析一次；
> ④ `ActorRet` 的 **2 个变体序**（`yielded`/`done`）—— 在 `Sema.zGetActorRetTy`。
> 帧侧不需要名字表：帧元组是 pass **自己造**的，无外部声明可改序。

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

### `z_resume` —— 已关闭，另有两条记账（暂不实施）

* z_fn 同时含 `@yield` 与 `@resume` 的混用体不下降（违反混用禁令，见 spec）；
* 用户 store `.entry` 拦截：防伪造硬化，读放行写禁（用户裁定记账）。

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

### `switch ... continue :label` 在 z_fn 体里被拒 —— 待办（诊断口径已落地，真支持待做）

状态（2026-10-16）：**第一步（诊断口径）已落地（`bc760254`）；第二步（真支持）未动手**。发现、实证
与逐步规划见 review-report 的「z_fn 体里的 switch…continue 被拒」条目（R3-23）。

* **现状（第一步落地后）**：`sw: switch (x) { .a => continue :sw .b, ... }` 是合法 Zig（`continue` 必须
  带新操作数），放进 z_fn 体仍被拒（这是弃权，不是错编译），但报文已点名构造：
  `z pass could not lower this function: \`switch ... continue :label\` in a z_fn body is not supported yet`。
  根因未变：走查没有 `switch_dispatch` 臂（锁步门 `ACK_ABSTAIN` 里唯一“读真操作数”的有意弃权）。
* **第一步（诊断口径，已落地）**：12 处“walk 答 `!ok` ⇒ 放弃”的现场记录卡住的 tag（`walk_unsupported`），
  报文表 `walkAbstainNote` 翻成构造口径、未知 tag 只给 tag 名；报文表与 `ACK_ABSTAIN` 由锁步门交叉校验，
  reject 钉钉住报文文本；7 个形状入 `tests-probe/switch-continue-*.zig`（现均 REJECT，转正条件是真支持）。
* **第二步（真支持）**：`loop_switch_br` 当可降级容器 + `switch_dispatch` 当“写操作数槽 + 回跳分派点”
  （AIR 契约：槽由 `switch_dispatch` 写、头部 switch 读；`block_inst` 是指令 Index，属结构不参与改写）。
  难点是该槽的 loop-carried spill 判定；落地面与测试计划见报告条目。落地时：`ACK_ABSTAIN` 退掉该行、
  报文表退掉该条目、reject 钉改成正例（三者会同时报错，逼做决定）。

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
