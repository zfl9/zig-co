# `z_lower.zig` 坏味道普查（第二轮，2026-10-25）

第一轮（`2026-10-24-zlower-smell-census.md`）测了六个经典维度并逐条裁定。这一轮**不重复测它们**，
而是去测那六个维度的**盲区**——因为一个测了六个维度的仪器，最容易漏掉的正是它没定义成维度的东西。

只测量，不改代码。

仪器：`work/tools/zlower-smell-census.py`（本轮新增 `small copies`／`orphan docs`／`abbreviations` 三节）。
对象：`work/zig-src/src/z_lower.zig`，**10,532 行**，**293 个 `fn` 声明**。
水线 `69089d1408719c0a9d42ef36cd5bb7e2f9e278796ea55d0133256bc6f2a86a15`。

复现：

```sh
python3 work/tools/zlower-smell-census.py --top 10
```

## 1. 基线（与第一轮对比）

构成：代码 7,354 行 ／ 注释 2,754（**26%**）／ 空行 424。第一轮是 7,316 ／ 2,653（25%）／ 417：注释
比例涨了一个百分点，函数从 288 增到 293。

| 维度 | 本轮 | 第一轮 | 判断 |
|---|---|---|---|
| 大函数（≥80 own 行） | 20 | 20 | 持平。`visit` 361、`emitPlan` 331、`emitBody` 321（第一轮 362／328／316）|
| 长参数（≥8） | 8 | 8 | 持平，`Layout.init` 仍 12 |
| 嵌套（≥7 层） | 5 | 5 | 持平，仍是那五个 |
| 长行（>110） | 90（code 76 ／ string 14）| 107（code 76 ／ string 31）| 注释类长行降了 17，代码类一字未动 |
| 无 `///` 的 `fn` | 102/293 | 102/288 | 持平 |
| `TODO`／非 ASCII | 0 ／ 0 | 0 ／ 0 | 纪律成立 |
| `ice` ／ `gateFail` | 41 ／ 22 | 41 ／ 22 | 持平 |
| `std.debug.assert` | 7 | 10 | 降 3 |
| mutex `lock` ／ `unlock` | 14 ／ 13 | 17 ／ 16 | 仍差 1，仍是 `resolveChildFrameType` 那个故意的中途解锁 |
| duplicate pairs（J ≥ 0.40） | 6 | 9 对（真候选 5）| 降 3，`verifyLoweredAir`↔`findUnskipped` 那个 0.65 的真重复已不在表上 |

第一轮的三条候选里：**F1 已完全处置**（`DeclineReason.emit_shape` 现在带 `[]const u8`，18 个
`body-walk-*` step 名上了用户报文，只剩 1 处无 step 的漏斗兜底）；F3／F4／F6 维持原裁定。

## 2. 盲区测量的三个新维度

### `small copies` — 12 行以下被抓漏

`duplication` 节有 `len(...) < 12: continue` 的地板。**五行函数写两遍**既躲过地板，也躲过读者：
副本太短，两边都不像值得抽出来的东西。把地板降到 4 行、阈值提到 Jaccard ≥ 0.80，抓出 2 对：

| J | 左 | 右 |
|---|---|---|
| **1.00** | `childBodyId`（L6004，`OrderWalk`）| `childBodyId`（L7471，`Emitter`）|
| **1.00** | `childBodyIdAux`（L6012，`OrderWalk`）| `childBodyIdAux`（L7481，`Emitter`）|

两对都是**逐字相同**，只有 `self` 类型不同（`*const OrderWalk` / `*Emitter`），而两者都持
`survey: *const Survey`。查找条件（`info.owner == owner and info.slot == slot`，Aux 版再加
`info.aux_data == aux`）各写两遍——**改一处漏一处不会报错，只会静默查不到**。

### `orphan docs` — 字段 doc 长短是信号

字段文档正常一到三行。**十行不断开**说明几段文档粘在了一起，而它们描述的字段已经搬走。
判据：块 ≥ 10 行 **且**块内没有空 `///` 分隔 **且**紧跟一行字段声明。抓出 2 处：

```
  10 lines  L7425  -> body: std.ArrayListUnmanaged(Air.Inst.Index),
  11 lines  L7445  -> loop_switch_head: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
```

`Emitter.body` 头上挂了 **6 段**互不相干的文档（"Real Task layout…"、"Frame slot a station result
lands in…"、"Pseudos whose result goes through a stack slot…"、"Value containers whose slot went to
the entry zone…"、"Stores a station result already filled…"、"Locals the promotion decision left on
the stack…"）。`loop_switch_head` 头上挂了 **5 段**（其中只有最后一段是它自己的）。

对照 `PlanTables`：**16 个字段一个 `///` 都没有**。所以这十段不是"重复"，是**搬家的途中掉在
原地**：字段去了 `PlanTables`，文档留下了。读者读 `Emitter` 会以为这些字段还在它身上。

判据的取值过程：阈值 8 会把 `drains_used`（8 行，一段连贯说明）误报；阈值 10 加上"无空 `///`"
两个真阳性零假阳性。`FlatPlan.sites`（6 行）、`site_rank`（5 行）、`unreported_ref`（10 行但有
空 `///` 分段）都正确排除——**这三个是连贯的一段**，不是孤儿。

仪器的已知局限：只抓**长**孤儿。三行粘两行的短孤儿测不出来。

### `abbreviations` — 两边都用才是发现

| 短 | 长 | 判断 |
|---|---|---|
| `ty` 639 ／ `type` 143 | `type` 侧是 `u32_type`(31)、`void_type`(17)、`typeInfo`(15)、`typeOf`(10) | **不是不一致**：`_type` 后缀是 InternPool 常量命名，`typeInfo`/`typeOf` 是上游 API |
| `idx` 542 ／ `index` 138 | `idx` 侧 `idx`(57)、`inst_idx`(42)；`index` 侧 `index`(37)、`func_index`(37) | 第一轮已记账（`Air.Inst.Index` 的 Zig 惯例）|
| `opt` 22 ／ `optional` 29 | `opt_anyopaque_ty`(9)、`opt_anyopaque_ref`(3) 对 `optional_anyopaque_ty`(3)、`optional_anyopaque_ptr_ty`(2) | **真不一致，见 S3** |
| `val` 20 ／ `value` 71 | `val` 侧 `dbg_var_val`(8) 是上游 AIR tag 名 | 基本不是问题 |
| `ptr` 555 ／ `pointer` 9 | `pointer`(5)、`pointer_operand`(4) | 可议，量太小，记账 |

第一次跑这一节只输出计数，`ty/type` 看起来像 841 对 148 的严重不一致——**是误导**。加上"列出具体
标识符"之后才看得出真相。仪器不该替人下结论，只该摆事实。

加上之后又暴露了仪器自己的一个 bug：841 里有 **202 个是假阳性**——正则的 `[a-z]` 前缀分支把
`ensureUnusedCapacity` 末尾的 `ty` 算成了缩写。改成"整个标识符、下划线分隔的部分、驼峰前缀"
三种形态后降到 639，`Capacity` 类噪声清零。代价是**驼峰后缀**（`resultTy`）不再被统计；本文件以
snake_case 为主，漏掉这种形态比把每个 `-ity` 名词都算进来便宜。

（这条修正顺手验证了仪器对别的文件也成立：拿 `src/Air/Liveness.zig` 跑，`ty` 46 对 `type` 11，
其中 `type` 侧是 `inst_type`，`ty` 侧是 `ty_pl`/`aggregate_ty`/`ty_op`——全是真缩写。）

## 3. 发现（按后果排序）

### S1 `Emitter` 的十段孤儿文档 · 注释失效 · 中

字段搬去 `PlanTables`，文档留在原地粘到了 `body` 和 `loop_switch_head` 上，而 `PlanTables` 的 16 个
字段**全部无文档**。后果不是"注释旧了"，是**十个字段的语义已经丢失**——`station_slot`、
`dropped_store`、`value_free_yields`、`alloc_insts` 这些名字本身说明不了"这个 slot 什么时候用、
谁写谁读"，而解释它们的唯一文字现在挂在两个无关的字段上。

### S2 `childBodyId` 与 `childBodyIdAux` 各两份 · DRY · 中

见 §2。两份逐字相同，只有 `self` 类型不同，而两者都持同一个 `survey`。查找条件漂移是**静默**的：
少一个 `and`，查找就返回 `null`，而 `null` 在调用点常常只意味着"这个 body 不归我管"。

### S3 `anyopaque` 指针的三种局部名 · 命名 · 低

同一个概念（`anyopaque` 指针及其 optional）在四推导四处，局部名有 `anyopaque_ptr_ty`／
`optional_anyopaque_ptr_ty`（L310–311）、`anyopaque_ptr_ty`／`opt_anyopaque_ty`（L923–924）、
`anyopaque_ptr_ty`／`opt_anyopaque_ty`（L4006–4008）。`pt.ptrType`／`pt.optionalType` 是 interning，
重复调用不贵，所以这不是性能问题——是**同一件东西两个缩写**，`AGENTS.md` §3 点名的那一类。

### S4 `Emitter` 24 字段、`SpawnSite` 21 字段 · 容器规模 · 记账

`Emitter` 24 字段 18 个方法，是文件里最大的容器。`SpawnSite`／`DriveDecode` 那类 21／8 字段的是
decode 结果，字段多是**事实多**，不是逻辑多。没有具体后果，记账。

## 4. 测过但排除的

| 维度 | 读数 | 为什么不报 |
|---|---|---|
| flag 参数（`bool` 形参） | **1 个函数**（`assertAlways(ok: bool)`）| 干净。经典坏味道里这条在本文件不存在 |
| 魔法数字 | 82 处／43 个值 | 多数是命名常量（`max_body_nesting = 1024`、`z_task_field_*`）或类型尺寸。`[6] outer_else` 看着最像，但它带着 "Six is exact: the canceling arm contributes three…, the hook one or two, and the join branch one"——**上限有推导，不是拍出来的** |
| 长条件（>90 字符） | 13 处 | 最长几条是 `!try verifyEmittedBody(sema, …, …)` 这种多参数调用的固有长度，折行只会把参数搬到下一行 |
| 深嵌套 | 5 处 ≥7 层 | 第一轮已判：都是"遍历体 × 分派 × 三态返回"的形状 |
| 重复推导 | 56 个表达式在 2+ 函数出现 | 绝大多数是 API 调用（`sema.air_instructions.items(.tag)` 20 处），不是推导。真信号只有 `@intCast(sema.air_instructions.len)`（10 处）和 `anyopaque` 那对——后者进了 S3 |
| 长行 | 90 处 | 第一轮已裁定：`docs/conventions.md` 没有行宽条款，`zig fmt` 不折注释与字符串，同仓 `Sema.zig` 有 975 行同形 |

## 5. 结论

三个新维度里两个立刻产出真发现（S1、S2），第三个（`abbreviations`）产出一个小的（S3）。这说明
**盲区不在经典清单里，在"经典清单的量纲之外"**：`duplication` 有行数地板，就漏掉了五行重复；
`docs` 只问"有没有 `///`"，就不问"这个 `///` 说的是不是它下面那个东西"。

本轮全部为测量，未改代码。S1／S2／S3 待裁定。

## 6. 处置（同日）

三条都落地，各一笔提交：

| 发现 | 提交 | 做法 |
|---|---|---|
| S1 | `99346af4` | 10 段各归其位：9 段到 `PlanTables` 的字段，1 段其实属于 `Layout.yield_direct`；`body`／`loop_switch_head` 各留一句说它们自己是什么 |
| S2 | `8c37e853` | 挂到 `Survey`（与 `innermostLoop`／`suspendInLoopBody` 同族），14 个调用点改 `self.survey.`，净减 13 行 |
| S3 | `cbd1bc4e` | `optional_anyopaque_ptr_ty` → `opt_anyopaque_ty`，2 行 |

两处判断值得记：

- **S1 里有一段不属于任何 `PlanTables` 字段**。它的原话是 “Yield resume values read straight out of
the task payload”，描述的是 `Layout.yield_direct`——那张表决一个 resume 值到底要不要 slot。若按
“注释一定属于被搬走的字段”去配，它会配给 `yield_slot`，那就把“用 payload”和“用 frame slot”
两件相反的事写在了同一个字段上。
- **S3 的长名字其实更准**（它是 optional 的**指针**类型）。它输给多数派：`BaseRefs` 那个字段已经
叫 `opt_anyopaque_ty` 且有 7 处引用，而上一行 `pt.optionalType(anyopaque_ptr_ty.toIntern())` 已经
把“什么被 optional 了”写清楚了。

`rename-identifiers.py` 拒了 S3：它禁止新名已在文件里出现（防半改名的设计），而合并到既有名字正是
它禁止的形态。两行手工改，用“旧名 0 残留”验证。

处置后的读数：`orphan docs: 0`、`small copies: 0`。

## 7. 横扫：同样的检测器跑其它文件

仪器接受任意路径，所以这三个维度不必只看 `z_lower.zig`。把我们改过的十六个文件全跑一遍：

| 文件 | 行数 | `small copies` | `orphan docs` |
|---|---|---|---|
| `src/z_lower.zig` | 10,522 | 0 | 0 |
| `src/Zcu.zig` | 4,921 | 2（上游）| 0 |
| `src/Zcu/PerThread.zig` | 4,550 | 0 | 0 |
| `src/Air/Liveness.zig` | 2,080 | 0 | 0 |
| `src/Air/Liveness/Verify.zig` | 651 | 0 | 0 |
| `src/Air/Legalize.zig` | 2,925 | 0 | 0 |
| `src/Air/types_resolved.zig` | 583 | 0 | 0 |
| `src/Air/print.zig` | 1,137 | 0 | 0 |
| `src/Air.zig` | 2,341 | 0 | 0 |
| `lib/std/ztask.zig` | 135 | 0 | 0 |
| `lib/std/zig/Zir.zig` | 5,418 | 0 | 0 |
| `lib/std/zig/AstRlAnnotate.zig` | 1,136 | 0 | 0 |
| `lib/std/zig/tokenizer.zig` | 1,773 | 0 | 0 |
| `lib/std/zig/Parse.zig` | 3,768 | 0 | 0 |
| `lib/std/zig/Ast.zig` | 4,152 | 0 | 0 |
| **`lib/std/zig/AstGen.zig`** | **14,431** | **0** | **0** |

上游大文件也有命中，但命中都是上游的：

| 文件 | 行数 | `small copies` | 判定 |
|---|---|---|---|
| `src/codegen/llvm.zig` | 13,810 | 19 | 每 AIR 指令一个转发臂（`airAnd`／`airOr` 各 6 行）——上游形态 |
| `src/Sema.zig` | 39,314 | 8 | 每 ZIR 指令一个 arm（`zirFrameType`／`zirResume`…）——上游形态 |
| `src/Zcu.zig` | 4,921 | 2 | 两个独立 `Optional` 各自的 sentinel `unwrap`——上游的 parallel enum 设计 |

三条判定都核过：`llvm.zig` 那 19 对里 **0 个**函数是我们新增的（grep `z[A-Z]` 无命中）；`Zcu.zig` 的两处
`unwrap` 分别属于 `Nav.Optional` 与 `File.Optional`，两者都用 `none = maxInt(u32)` 这个 sentinel，展开
自然同形。

**最有力的一个读数**：`AstGen.zig` 是我们 z 方言改动最密的上游文件（14,431 行），两个新维度**都是 0**。

横扫也照出仪器自己的一个误导：`llvm.zig` 的 19 对看上去像 19 处该抽的东西，实际是“每个 tag 一个臂”的
必然同形。仪器现在在命中 ≥ 8 时印一句说明，`z_lower.zig`（0 对）不印。

结论：这两个检测器在**我们自己的代码**里已经清零；剩余命中是上游的既有形态，不属于本仓的修理范围。

## 8. S4：`Emitter` 是不是一个占着多个阶段的容器

S4（“24 字段、18 方法”）本轮之前只是记在账上，没判。要判“阶段混住”，光看字段数没有意义；
要看的是**哪些方法读哪些字段**。字段-方法关联矩阵（`work/tmp/smell/fields.py`，只读）：24 字段、
16 方法（census 报的 18 把嵌套声明也算进去了）。

**判定：不是。** 八个字段（`pt`、`sema`、`gpa`、`writer`、`body`、`tables`、`survey`、`plan`）分别被 5 到 8
个方法读——那是一个阶段的宽上下文，不是两个阶段共住的 struct。剩余字段被 1 到 3 个方法读，每个都是
emission 真需要的事实。唯一读者集合完全相同的字段对是 `child_ty` 与 `child_slot`（都只被 `emitStation`
读），而它们是同一个概念的两半，不是一块碎片。

**但矩阵顺手测出一个死字段**：`result_ty` 读者数为 **0**——构造函数用局部的 `result_ty` 给它赋了值，
之后再无人提及（局部本身仍活着：它喂 `void_result`、`planTables` 和帧布局）。已删（`5a0ee0ac`）。

### 探针自己的 bug，以及它为什么值一记

第一版探针输出了一个“10 个字段无内部读者”的名单，其中包括 `drains_used` 和 `decline`——这两个明明
在 `emitCancelGuard` 和 `declineStep` 里被写。原因：`span()` 逆着全局 `masked` 遍历，却收到的是
**region 内偏移**，于是每个方法的边界都错位，扫描区间全落在别处。

这个错误的形状值得记：它**不是噪声，是系统性的伪造**——错位的扫描区间会稳定地漏掉一整类字段，产生
一个看起来干净的假结论。所以判据不是“只有一条可疑”，而是**结果太整齐就怀疑仪器**：一个真实 struct
不可能有十个字段无人读。

顺带一提，这是本轮仪器第三次被自己的输出纠正（前两次：`ty/type` 的纯计数误导、`Capacity` 里的
`ty` 误匹配）。三次都是同一个教训：仪器摆事实，但事实必须细到能判，而“太整齐”本身就是一个该查的信号。
