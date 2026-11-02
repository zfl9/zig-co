# 载体词表：`carried` / `carrier` / `loop-carried` 的术语裁定

> **记录日期 2026-11-02**。性质：设计讨论（`docs/discussions/` 记录，只作参考，不作判据）。
> **状态：已落地（2026-11-02）。** 事件、两个 python 读者、门名与四份活档按 §5 的清单一次改完，
> 事后验证见 `docs/open-issues.md` §6.14 的收口节。本文下方保留判定与清单原文，作为“为什么选这个词”的
> 依据；具体行号只在当天的快照有效，重做时按 grep 锚点定位。
>
> **后续更正（2026-11-02，同批）**：文章开头把落地排在下一次会话，实际在同日同一批里完成；
> 另有两处超出§5 清单的决定：① `carrier` 的另两处占用（借用检查的 `carrier_slice`、AIR 注释的
> “byte-arithmetic carriers”）也一并改为 `wrapper_slice`／“a pointer used for byte arithmetic”；
> ② §7 第一条（守卫清点是否纳入 `src/z_lowering.zig`）已由另一进程的两个提交（`35d28747` 分类收敛、
> `a2c612da` 纳入清点）解决，不再等裁定。
>
> 基线：仓 HEAD `c0729097`（已 push），工作树在该 HEAD 之上被另一进程继续修改。
> 触发点：`c0729097` 把 census 事件从 `carried:` 改成了 `carrier:`，用户随即指出这两个概念毫不相干、
> 名字却太近，并追问这些词到底是不是编译器的标准术语。本文是那次追问的结论。

---

## 1. 判定：一个标准词，两个自造词

| 词 | 是不是标准术语 | 判定 |
|---|---|---|
| `loop-carried` | **是** | 保留，且不要再为它找同义词。数据流分析的基本词汇：环回携带依赖、环回携带值；SSA 的 LCSSA（Loop-Closed SSA）存在就是为了让环回携带的值在循环外仍然可见。本仓 `useIsLoopCarried`、`z-spec.md` §3.1 的“环回携带”、`tests/loop-carried-*.zig` 全部对准这个词。 |
| `carried:`（census 事件） | **否** | 自造，而且与上面的标准词同形：读者看到 `carried:` 会先猜它是环回携带的计数。 |
| `carrier` | **否** | 自造，并且在本仓已被两处既有概念占用（见 §3），再借用作第三义。 |

## 2. 标准词是 liveness，不是 carrier

“一个值要活过某个边界”这个性质在编译器文献里的名字是**存活（liveness）**，不是“载体”：

- **`live across a call`** —— 寄存器分配的教科书表述，callee-saved 寄存器存在的理由就是这个短语；
- **`live across a suspend / yield`** —— 协程与 async lowering 的对应表述。LLVM 的 coroutine lowering 把
  “地址跨挂起点仍被使用”的 alloca 挪进 coroutine frame（它的动词是 spill into the frame）；Rust 的
  generator 变换同样把跨 `yield` 存活的局部存进 generator 状态，并直接说 `live across yield`。

两边命名的是**机制**（spill / frame）或**性质**（live），没有一方把值本身叫 carrier。所以 `carrier`
不是“不够标准”，而是它根本不指向这个概念：一个编译器读者看到 carrier 会想到“搬东西的类型/通道”，
而这里的语义是“这个值在挂起点之后还要被读”。

本仓的规格早就是这个说法：`docs/z-spec.md` §3.1 的原句是“局部进帧是**跨挂起存活**的必然”。
词表落成 `live-across-suspend` 之后，事件名与规格是同一句话，不是新造的比喻。

## 3. `carrier` 在本仓已有的两处用法（都要清）

| 位置 | 现词 | 实际含义 | 目标词 |
|---|---|---|---|
| `work/tools/gates/check-borrow-lifetimes.py`（docstring 的 `carrier_slice.` 段、`collect_carriers()`、`carriers` 集合、报文 `carrier_slice CHECK!`） | `carrier_slice` / `carrier` | 把一个别名或 struct 字段里的 body 切片返回给调用方，使调用方越过自己的 appends 绑定该切片——借用检查的“藏在类型里的返回” | `wrapper_slice`（别名/struct 是 wrapper，报文里已有“return a `BodyRef` handle”作对照） |
| `src/z_lowering.zig` 的 AIR 注释（锚点 `// Byte-arithmetic carriers must be [*]u8 (.many)`） | carrier | 执行字节算术的**指针类型**（`ptr_add` 在 `*u8` 上会发双索引 GEP） | “Pointers used for byte arithmetic must be `[*]u8` (.many)”——约束对象是指针类型，不是操作数 |

两处都不是用户可见报文：前者是工具内部检查名与旧读数，后者是源码注释，改动只影响 grep 与可读性。

## 4. 裁定（用户拍板的部分）

**census 事件改为 `live-across-suspend`。** 用户裁定：本 pass 有**两个**挂起原语 `@yield` 与 `zcall`，
所以 “suspend” 是最佳描述词，既符合 pass 内的术语现状，也保持了一致（`suspend point`、
`spawn-refusal` 的 `suspend` 用法同源）。

不选 `suspend-live` 的理由：词序把重心放错，读作“挂起点—活着”，而 `live-across-suspend` 读作
“存活—跨挂起”，被命名的性质在前。不选 `carrier` / `carried` 的理由见 §1–§2。
也不选 `spill`（那是三种存放方式之一：`kind=spill`），也不选 `promoted`（那是栈→帧的另一套判据词）。

## 5. `live-across-suspend` 的落地清单

事件形状不变，只换词头：`live-across-suspend: kind=... use_inst=... anchor=...`，`kind` 仍是
`z_inst` / `container` / `spill`。

| 位置 | 改法 |
|---|---|
| `src/z_lowering.zig`，锚点 `log.debug("carrier: kind=` | 三处词头 → `"live-across-suspend: kind=` |
| `work/tools/gates/check-carrier-reach.py` | `git mv` 为 `check-live-across-suspend-reach.py`；`CARRIER_{RE,KINDS,CENSUS}` → `LIVE_ACROSS_SUSPEND_{RE,KINDS,CENSUS}`；局部 `carrier` → `suspend_live`（python 标识符不能带连字符，文件注释写明它读的是哪个事件）；`RUN_ROOT`、打印的汇总行、usage 行、docstring 的 "carrier census" 措辞 |
| `work/gates.sh`，锚点 `gate carrier-reach` 及其上一行注释 | 注册名改 `live-across-suspend-reach` |
| `work/tools/gates/check-log-schema.py` 的 `EVENTS` | `"carrier"` → `"live-across-suspend"`（字母序仍在 `call-result-delivery` 之后） |
| `work/tools/census/census-frame-bytes.py` | 正则、字典名、表头 `print_table("... decisions", ...)` |
| `work/tools/README.md`（门表与 `pins.py` 那一行） | 门名与文件名 |
| `docs/failure-handling.md` 的事件条目 | 换词头，并把“载体 vs `loop_carried`”那段改写成“为什么叫 live-across-suspend” |
| `docs/perf-baseline.md` 的 census 记录行 | 历史行里的 `carrier decisions` 表名一并换（重命名要扫活档全文，旧名残留会被当成活锚点） |
| `docs/open-issues.md` §5 与 §6.14 第 2 条 | 叙述改成最终词 |

`docs/sessions/`、`docs/archive/` 与本文之前的历史档按冻结规则不回改。

**工具的实际行为（上一次 `carried → carrier` 的实测）**：`rename-identifiers.py` 会拒绝“new name 已在
文件中出现”的批次（上稿被 `"carrier decisions"` 这个表头挡住），并且它按标识符边界改写**字符串字面量
也在内**，所以预期做法是“常量与局部变量走工具、事件词头与表头走 `edit`”，最后用 grep 断言旧词在活档里
为 0。`--verify-sweep` 不可用：`carried` 在散文（`carried in by`）与标准词 `loop_carried` 里必须留存。

## 6. 验证计划（落地时）

build；`run-unit z_lowering`；`log-schema`（事件表）；门本体 `live-across-suspend-reach`——它是端到端
证明：正则没接上新词头，它会报 `live-across-suspend criterion unreachable`；`work-tree`（门改名后
注册名与文件名一致、脚本模式位仍是 755）；`source-doc-refs` 与 `spec-refs`。改动只碰日志事件、工具名与
注释，按报数口径**不重跑**正例/拒降矩阵。

## 7. 不在本文范围

- ~~`shape.{control_flow,drive,spawn}` 里“前端已校验、pass 只做解码复核”的那些拒绝是否改归 `internal`~~
  —— 已落地（`35d28747`），现在只剩三个 shape 成员，其余进 `internal.decode{air,callee,spawn,drive}`；
  守卫清点也在同轮纳入 `src/z_lowering.zig`（`a2c612da`），理由与读数见 `docs/open-issues.md` §6.14。
- 三种存放方式（`z_inst` / `container` / `spill`）作为一张阶梯是否需要在 `docs/failure-handling.md` 里
  单独成节：目前分散在 `call-result-delivery`、`value-container-placement`、`local-stack-residency` 三条
  普查行里，词换完之后再评估。
