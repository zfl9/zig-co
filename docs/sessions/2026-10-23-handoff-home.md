# 交接（2026-10-23 回家前）：`emitPlan` 之后的三条线

本档只记「现在在哪、下一步动什么、哪些坑已经踩过」。历史理由见各自的会话档与
`docs/review-zlower.md` 的 D106/D107。

## 一、本轮落地（全部已 push，`dirty=0`）

| 提交 | 内容 | 读数 |
|---|---|---|
| `6839758e` | D106（B）：`BodyPrologue` 合并 11 参自由函数与 13 字段结构；`redirectUses`/`loadRedirect`/`payloadStatePointer`；`placeReads` 10 参→3 | `emitPlan` 396 → 387 |
| `d576f75e` | D106（C1）：`Emitter` 13 个转发字段换 `tables`/`layout` 指针 | 34 → 23 字段，`emitPlan` 387 → 362 |
| `2c7ba4f4` | D106（C2）：`SpillPlan.users` → `OrderWalk.users`（全 pass 反向边索引）；`spillAnalyze` 取 `*OrderWalk` | — |
| `940d2882` | D106 文档（审查记录 + 水线） | — |
| `906ece8b` | D107（a）：`SpawnSite.decode` 承接解码半（`?SpawnSite`、拒绝先于分配、三列表归 `deinit`） | `expandSpawnOne` 480 → 306 |
| `96e6e5fa` | D107（b）：子帧查找 → `resolveChildFrameType`（互斥协议一个家）；三种拒绝共一行 `spawnSkipLog`；工具认 `inline fn` | `decode` 138 行无嵌套 |
| `5682f54d` | D107 文档 + 水线 + `docs/README` 篇数 | — |
| `3fed209f` | `emitSwitch`：`emitBody` 的 switch 臂（124 行、五个列表、收集先于发射）独立成方法 | `emitBody` 463 → 343 |

水线（当前树）：指纹 `05cc22e1f066cc4554e3444b3b121355c57ba9915894507c84ee1ad463f3cf3d`；
tests **558/558**、reject **70/70 ＋ 23 闸**（`audit done: 0 findings (68 impure scopes)`）、
unit **69/69**、probe `perf-` **8/8**。注意 `68` 是 `emitSwitch` 新增的一个 impure scope
（它 append 到 body，和原来内联时一样，只是现在有名字）。

## 二、当前函数规模（`work/tools/fn-census.py --top 8`）

| 行数 | 函数 | 备注 |
|---|---|---|
| 362 | `Walker.visit` | **不要动**：222 个 tag 分支，单点穷尽性是全部价值 |
| 362 | `emitPlan` | 八步编排；再切需先给 `survey`/`plan`/`spill`/`order_walk`/`spawn_calls` 一个名字（见下） |
| 343 | `emitBody` | 成员循环 + tag switch；switch 臂已抽出，剩下的臂都是「子体递归 + join 标签」的短样板 |
| 306 | `expandSpawnOne` | 纯合成；内部再切只有「任务头 + 帧参数 + 覆盖断言」（约 150 行直线）可选 |
| 263 | `driveActorInner` | 未读 |
| 226 | `zLowerFnBody` | 两相流水线入口 |
| 220 | `Layout.init` | 帧布局 + 「谁不占帧」判定同处（有意） |
| 176 | `verifyEmittedBody` | 发射后自检 |

## 三、下一步的三个候选（按我现在的判断排序）

1. **`PlanRun` 式签名重构**（约 700 行受益面）。`emitPlan` 剩下的 362 行不是「一段可搬的代码」，
   而是八步编排，共享 `survey`/`plan`/`spill`/`order_walk`/`spawn_calls`/`tables`/`layout`。
   给这组状态一个名字后，`planBegin`(10 参)、`planWalk`(8)、`planTables`(8)、`orderWalkFor`(6)、
   `lowerTries`(6)、`planAudit`(3) 的位置参数会一起消失。**签名级**，单独一批、单独跑四条腿。
2. **`emitBody` 剩下的臂**：每个容器臂都是 8–12 行同形样板（`childBodyId` → `after_label` →
   `emitBody` → `emitLabel`），`cond_br`/`try`/`yield`/`ret`/`br` 五个臂各 25–35 行。若要继续，
   建议**先**把「子体 + join」抽成一个 `emitChild(inst, kind, join) !bool`，再看剩下的臂是否
   仍值得抽；不要为了行数把 tag 的语义拆散（`emitBody` 与 `Walker.visit` 不同，它的臂不是穷尽的
   `else` 兜底，分离代价低于 `visit`）。
3. **`driveActorInner`（263）/ `zLowerFnBody`（226）精读**：都还没读。按第 2 轮复核的纪律，
   先读再动，读的结论进 `docs/review-zlower.md`（D 编号继续）。

## 四、纪律与坑（这轮新增/复用的）

1. **四条腿不可省**：`work/zig-src/**` 任何源码改动 ⇒ `run-tests.sh` / `run-reject.sh` /
   `run-unit.sh` / `run-probe.sh perf-`。reject 自带 23 闸。
2. **大块搬移的做法**：`edit` 需要逐字 `oldText`，超过 ~100 行的机械搬移（去缩进、改字段前缀）
   用**带断言的脚本**：断言块首尾行的字面内容、断言每个非空行以预期缩进开头、断言替换条数，
   然后 `ast-check` + `fmt --check` + 构建 + 四条腿 + **逐行读 `git diff`**。本轮 `SpawnSite`
   （41 处字段化）与 `emitSwitch`（124 行去缩进 12 空格）都是这么做的，事后 diff 已全读。
3. **`rename-identifiers.py` 现在认 `inline fn`**（本轮修）：`inline`/`noinline`/`extern`/`export`
   前缀算声明。夹具在 `work/tmp/u66/`。改名一定走工具，不要手写 sed。
4. **`placeReads` 这个名字不能改**（`docs/zpass-perf-baseline.md` 与 U18/U24 引用它）。
5. **不要碰 `doc/langref.html.in`**；`./zig fmt` 只能用仓库根的 fork 二进制（D104）。
6. **注释里的数字会腐烂**：连续两次发现「eight-argument call」这类陈述与代码不符（B10/D107）；
   写规则，不写会变的数字。
7. **水线刷新要连着 `audit` 的 impure scope 计数一起改**：本轮 67 → 68，因为 `emitSwitch` 是新
   函数。只看 `0 findings` 不够，计数变化本身是「读数该变」的证据。

## 五、工作区状态

- `git status -sb`：`## master...origin/master`，无改动；`work/tmp/u64/` 里有本轮全部日志
  （`t13`–`t15`、`r14`–`r16`、`u13`–`u15`、`p13`–`p15`、`build25`–`build29`）。
- 未读未动：`driveActorInner`、`zLowerFnBody`、`emitBody` 剩余臂、`verifyEmittedBody`。
- 上一轮遗留（记录未修，不阻塞）：`reportFrameBytes` 在日志关闭时仍算 size/offset；
  `emitSpills`(`!bool`) 与 `emitDispatchSlots`(`!void`) 的不对称缺一句 doc 理由（D106）。
