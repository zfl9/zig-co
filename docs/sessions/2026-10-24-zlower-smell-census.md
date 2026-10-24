# `z_lower.zig` 坏味道普查（2026-10-24）

按要求测六类坏味道：大函数、长参数列表、晦涩逻辑、注释不规范、hack、DRY 违反；外加"命名与逻辑
一致性"。本轮**只测量，不改代码**（唯一的代码改动候选见 §3 的 F1，等裁定）。

仪器：`work/tools/zlower-smell-census.py`（新，可复跑；复用 `fn-census.py` 的掩码与行号助手）。
对象：`work/zig-src/src/z_lower.zig`，**10,386 行**，**288 个 `fn` 声明**。水线
`ed60f5413543643fb57b0858eb3803a2763181383c97711d5dd95d1d132fab33`。

复现：

```sh
python3 work/tools/zlower-smell-census.py --top 12
```

## 1. 读数

构成：代码 7,316 行 ／ 注释 2,653（**25%**）／ 空行 417。

### 大函数（own 行＝函数体减去内嵌声明所占行）

| own | 行 | 函数 | 备注 |
|---|---|---|---|
| **362** | 2242 | `Walker.visit` | 泛型 walker 的 find／replace／verify 三态主循环 |
| **328** | 10054 | `emitPlan` | 已从 1,118 行拆到 328（D109–D111） |
| **316** | 7826 | `emitBody` | 37 个具名臂（D128 已把臂算清） |
| 208 | 9354 | `Layout.init` | 13 步；其中 42 行是 census（D116 判"门锚点、非噪音"） |
| 180 | 1380 | `zLowerFnBody` | 三路由 ＋ 残留判定 |
| 144 | 4879 | `expandSpawnOne` | 已从 478 行拆（D110） |

≥80 行者共 **20 个**，合计占函数体约 40%。`Walker` 是 comptime 工厂（返回 `struct`），仪器把它标为
`factory` 而不是大函数——它的 617 行是容器，不是逻辑。

### 长参数列表（≥8 才报）

| 参数 | 行 | 函数 |
|---|---|---|
| **12** | 9354 | `Layout.init` |
| 9 | 9126 | `collectSites` |
| 9 | 3369 | `Survey.addBody` |
| 9 | 1774 | `compChildCall` |
| 8 | 8518 | `verifyEmittedBody` |
| 8 | 8155 | `blockTargets` |
| 8 | 6406 | `allocStaysOnStack` |
| 8 | 2994 | `assertEmitOrder` |

分布：0×1、1×41、2×87、3×72、4×24、5×28、6×17、7×10、**8×4、9×3、12×1**。中位数 3，长尾只有 8 个函数。

### 嵌套深度（函数体内最大花括号深度）

`verifyEmittedBody` **8**、`emitBody` **8**、`collectStorage` 7、`collectSites` 7、`Walker` 7（容器）。
深度 ≥7 的函数只有这 5 个。8 层的两处都是"遍历体 × 按情况分派 × 三态返回"的形状，不是无谓嵌套。

### 行宽

**107 行 > 110 列**（code 76 ／ 含字符串 31），最宽 259（L4722）、223（L5283）、198（L4780）。
这是**可读性数据，不是纪律违反**：`docs/conventions.md` 没有行宽条款，`zig fmt` 从不折注释与字符串，
而同仓 `Sema.zig`（上游代码）有 975 行同形。要把它们折行是纯审美选择，会与 `zig fmt --check` 无关地
增加 diff 噪音。

### 注释

**102/288** 个 `fn` 上方没有 `///`。绝大多数是 getter、`deinit`、一行包装（`get`/`next`/`contains`/
`advance`），Zig 惯例不要求。其中**实质函数**值得补的有 6 个：`verifyBody`（L955）、`emitFrameAccess`、
`emitParamLoad`、`emitResultPointer`、`emitEntryDispatch`、`maxUnionTy`。

`TODO`／`FIXME`／`HACK`／`XXX`：**0**。非 ASCII 字符：**0**（源码全英文纪律成立）。

### hack 与逃生口

`ice(` **41**、`gateFail(` **22**、`unreachable` **15**、`std.debug.assert` **10**、`@panic` **0**。
四类各有分工（Q1 的失败身份分桶已写进 `docs/zpass-policy.md`）：`ice`=编译器自身不变量被违反、
`gateFail`=布局/计划层的硬契约、`unreachable`=类型系统已排除的臂、`assert`=源码内自检。没有"用 panic
当错误处理"的样本。

### DRY（4-gram token 集合的 Jaccard ≥ 0.40）

9 对，去掉"容器与其方法"的构造性重叠（`Walker` ↔ `visit`、`blockTargets` ↔ `switchBodyTargets` 的
扫描-分支骨架）后，**真候选 5 对**：

| J | 左 | 右 | 判断 |
|---|---|---|---|
| **0.65** | `verifyLoweredAir`(937) | `findUnskipped`(4008) | 真重复：同一个"枚举本函数 cancel-drain 体"样板 |
| 0.51 | `expandDrive`(3505) | `expandSpawn`(4591) | 同族入口（各自 decode ＋ 逐站点展开），结构相似但语义不同 |
| 0.48 | `placeContainerReads`(9889) | `placeStationReads`(9911) | 两个一页长的平行改写，可读性尚可 |
| 0.47 | `findUnskipped`(4008) | `locatePseudoBody`(4086) | 与第一行同源（都含 drain 枚举） |
| 0.44 | `findUnskippedRec`(4035) | `locatePseudoRec`(4117) | 同上的递归版 |

**drain 体枚举样板**是其中最硬的一处：`z_drain_ranges.iterator()` 出现 **5 次**，其中 **4 次**是逐字
相同的六行：

```zig
const zcu = sema.pt.zcu;
zcu.comp.mutex.lock();
defer zcu.comp.mutex.unlock();
var drain_it = zcu.z_drain_ranges.iterator();
while (drain_it.next()) |entry| {
    if (entry.key_ptr.func != sema.func_index) continue;
    const range = entry.value_ptr.*;
    const members: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[range.off..][0..range.len]);
```

差异只在最后一行的动作（`verifyBody` ／ `findUnskippedRec` ／ 内联 for）与提前退出的返回值。

## 2. 一致性

| 维度 | 读数 | 判断 |
|---|---|---|
| 命名：`site` vs `station` | 代码 112 ／ 3 | **不是不一致**：术语表说 site 是编译期记录、station 是运行期挂起槽位，代码按此分工 |
| 命名：`child` vs `callee` | 39 ／ 11 | **不是不一致**：`child` 是"子帧/子任务"（帧语义），`callee` 是"被调函数"（函数语义） |
| 命名：`idx` vs `index` | 57 ／ 37 | **一处可议**：`AGENTS.md` 禁"过度缩写"，但 `inst_idx`／`operand_idx` 是 Zig 编译器惯例（`Air.Inst.Index`），改名会与上游习惯冲突 ⇒ 记账，不动 |
| decline 机制 | `log.debug("decline step=…")` 68 处，`declineMark` 只 1 处在同函数内 | **真缺口，见 F1** |
| 锁协议 | `lock` 17 ／ `unlock` 16 | 唯一不配对的是 `resolveChildFrameType`（L4844），**故意的**：中途显式 `unlock` 进 `ensureFuncBodyUpToDate`，`defer` 在错误路上重新 `lock`；doc 已写明 |
| 内部断言四族 | ice 41 ／ gateFail 22 ／ unreachable 15 ／ assert 10 | 分工与 policy 一致 |

## 3. 发现

### F1 `emitBody` 的 18 个具名 decline step 对用户不可见 · 诊断一致性 · 中低危（候选，等裁定）

`emitBody` 里有 **18 处** `log.debug("decline step=body-walk-…")` ＋ `return false`，各有自己的名字
（`body-walk-br-join`、`body-walk-repeat`、`body-walk-station-site`、`body-walk-dispatch-head`…）。
但 `DeclineReason` 只有在 `lowerBody`（L8775）兜底 mark `.emit_shape`，于是用户报文永远是：

```
z pass could not lower z_call: emit_shape
```

**这已经是半程工程**：`spawn_shape`／`drive_shape` 两个具名原因早已上浮（探针 README 记着"`emit_shape`
now also carry the expansion loop's own reason"），唯独发射器的 18 个 step 还留在 debug 日志里。
失败时最有信息量的一句话（"体走到 br 的 join 就停了"）只有开发者能看到。

修法：`DeclineReason.emit_shape` 带 step 名（`emit_shape: []const u8`），`Emitter` 加 `decline` 指针
（`PlanRun` 已有），18 处 mark 上去，`reportDeclineAtSource` 加一个分支。**代价**：行为改变（用户可见
文案）＋ 全量四腿。没有测试钉 `emit_shape` 作为当前行为（8 个文件在注释里把它记作**历史**），所以
测试面预期不动。

### F2 drain 体枚举样板 4 份 · DRY · 低危（判词：记账，不修）

见 §1 的代码块。收敛形态要么回调 ＋ 提前退出，要么迭代器 struct；两者都会把 4 处 6 行变成 4 处 3 行 ＋
1 处 15 行，净省约 10 行，**收益主要在一致性**。今天只有一个 drain 注册点，所以 4 份暂时不会分叉；
真正的风险在"将来加第二种注册方式"那一天。按 D126 的判词口径（风险不对称时才动），本轮**记账不动**。

### F3 `Layout.init` 的 12 个参数 · 可读性 · 低危（判词：维持）

它是 `emitPlan` 拆分的产物（`53682685`）：拆前 `emitPlan` 有 184 个局部声明。12 个参数全是调用点的
既有局部（`gpa`／`pt`／`sema`／`tables`／`run`／`layout`…），改成 struct 只是把参数列表搬到 struct
字面量，不减少信息量。**维持**。

### F4 长行 107 处 · 可读性 · 记账

不是纪律违反（见 §1）。若要折，优先 `code` 类 76 处；`string` 类 31 处是诊断文案，折行会切断 grep 的
可读性。**记账**。

### F5 6 个实质函数缺 doc · 注释 · 低危（可顺手）

`verifyBody`／`emitFrameAccess`／`emitParamLoad`／`emitResultPointer`／`emitEntryDispatch`／`maxUnionTy`
是导出级的函数却没有 `///`。（本轮未改：补 doc 需要先读懂每个函数的契约，属于下一轮的活。）

### F6 两处 8 层嵌套 · 晦涩逻辑 · 记账

`verifyEmittedBody`(L8518) 与 `emitBody`(L7826)。前者是"按块走 ＋ 每指令三态"，后者是"37 臂分派"，
拆任何一个都要先定新的边界（`emitBody` 的臂分组已在 D128 有记录，是现成的切分线）。**记账**。

### F7 `verifyEmittedBody` 的实参 8 个里有 3 个只读上下文 · 可读性 · 记账

与 F3 同族，不单独开。

## 4. 与既有普查的关系

- `docs/sessions/2026-10-23-zlower-size-census.md` 答"多出来的行去哪了"（9,513 行时代的段归因）；
  本档答"读它的人会撞到什么"。两者的函数排行口径一致（own 行），可直接对比：`emitPlan` 1,118 → 328，
  `emitBody` 458 → 316，`expandSpawnOne` 478 → 144 —— 三次拆分都落地了。
- `Survey.isLive` 那个死码已由 D103 清掉；本轮复测：262 个函数名在 `src` ＋ `lib/std` 全树里
  出现次数 ≤1 的为 **0**。
