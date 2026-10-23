# `z_lower.zig` 尺寸普查（2026-10-23）

本轮只做测量，不改代码。目的是回答两个问题：**相对 6,000 行时代，多出来的 3,300 行去了哪里**；
以及**是否存在无用逻辑与大函数**。所有数字都由 `work/tools/fn-census.py` 在同一套口径下产出，
命令见文末。

测量对象：`work/zig-src/src/z_lower.zig`。基线取 `5f77662e`（2026-09-19，**6,174 行**，即"6,000+"那一档），
当前取 `6c5a014c^`（**9,513 行**，即语义小节改名之前；`a247dac7` 改名后为 9,537 行，行号整体 +24）。

## 1. 行数曲线

| 日期 | 提交 | 行数 | 事件 |
| --- | --- | --- | --- |
| 09-16 | `f24bb524` | 15,384 | 旧 lowering 路仍在（两条路并存） |
| 09-17 | `c7ea319c` | 5,906 | 旧路退役（−9.5k） |
| **09-19** | `5f77662e` | **6,174** | 本轮基线 |
| 09-21 | `62c2d6d7` | 7,121 | |
| 09-27 | `76302024` | 7,874 | |
| 10-16 | `88f63e84` | 7,940 | |
| 10-20 | `73290590` | 8,902 | 两相流水线合并 |
| 10-23 | `6c5a014c^` | **9,513** | +3,339（+54%） |

行构成（按整行判定：`//` 开头算注释，纯空行算空行，其余算代码）：

| | 09-19 | 现在 | 变化 |
| --- | --- | --- | --- |
| 代码 | 4,603 | 6,760 | +2,157 |
| 注释 | 1,350（21%） | 2,403（**25%**） | +1,053 |
| 空行 | 221 | 350 | +129 |

## 2. 函数规模

243 个函数（基线 174）；函数体合计 7,708 行 = 全文件 **81%**（基线 88%）。

- **≥100 行：12 个，合计 3,860 行＝41%**；
- ≥30 行：51 个，合计 5,984 行＝63%；
- 声明嵌套深度分布：顶层 130、容器内 1 层 101、2 层 10、3 层 1、4 层 1。

按"自身行数"（`own`：总行数减去内嵌声明所占行，避免把容器与其方法重复计）排序：

| own | 函数 | 行区间（改名前行号） | 小节 |
| --- | --- | --- | --- |
| **1,118** | `emitPlan` | 8396–9513 | Emit plan |
| 478 | `expandSpawnOne` | 4278–4755 | Resume, cancel and spawn expansion |
| 458 | `emitBody` | 7105–7562 | Emitter |
| 257 | `driveActorInner` | 3367–3623 | Drive chain decode and expansion |
| 227 | `zLowerFnBody` | 1356–1582 | Pass entry, frame layout and prologue |
| 212 | `Walker.visit` | 2167–2378 | Operand walker |
| 176 | `verifyEmittedBody` | 7931–8106 | Emitted-body verification |
| 132 | `dominatorIntervals` | 7710–7841 | Emitted-body verification |
| 126 | `emitStation` | 6978–7103 | Emitter |
| 110 | `Walker.extra` | 2029–2145 | Operand walker |
| 104 | `allocStaysOnStack` | 5805–5908 | Plan layer |
| 99 | `emitTerminalSequence` | 758–856 | AIR reader, setters and rejection gates |
| 90 | `TaskHead.resolve` | 221–310 | 文件头（首个 banner 之前） |
| 90 | `expandCancelOne` | 4147–4236 | Resume, cancel and spawn expansion |
| 85 | `Survey.walkBody` | 3155–3239 | Body survey and its index tables |
| 83 | `decodeStationSite` | 1810–1892 | Station decoding |
| 80 | `lowerTries` | 5458–5537 | Plan layer |
| 74 | `OrderWalk.walk` | 5333–5406 | Plan layer |
| 71 | `planAudit` | 6469–6539 | Plan build and audit |
| 67 | `locatePseudoRec` | 3775–3841 | Pseudo location |

**容器不是大函数**：`Walker` 自身 41 行（字段与 9 个方法的声明），414 行在各方法里
（`visit` 212、`extra` 110、`writableRef`/`slot`/`memberOperands`/`contains`/`visitStationArgs` 等）；
`collectBodyTagged` 自身 21 行＋内嵌 `lessThan` 3 行。`emitPlan` 没有内嵌声明，1,118 行是实打实的。

## 3. 增长归因

按业务分段（当时的 Part banner）逐段对比，合计正好 +3,339：

| 段（旧编号） | 09-19 | 现在 | 增量 |
| --- | --- | --- | --- |
| Part 19（flat plan／发射器） | 2,710 | 4,443 | **+1,733** |
| Part 17（survey／drive／expand／spawn） | 1,374 | 1,960 | +586 |
| Part 3（帧布局／入口） | 580 | 868 | +288 |
| Part 2（AIR 读取与拒绝门） | 270 | 545 | +275 |
| Part 15（operand walker） | 402 | 626 | +224 |
| 文件头（含导航图） | 176 | 312 | +136 |
| Part 10／16／18／13 | 577 | 722 | +145 |
| Part 4／9 | 85 | 37 | −48 |

名字层面（改名会干扰计数，见下方注）：145 个同名函数合计 5,116 → 5,915（+799）；
81 个"无同名前身"的名字合计 1,727 行（`verifyEmittedBody` 176、`dominatorIntervals` 132、
`emitTerminalSequence` 99、`locatePseudoRec` 67、`verify` 65、`auditPrintedOperandsGated` 63、
`writeSwitchBody` 60…）；21 个基线独有名字合计 268 行（`collectBodyTaggedIn` 46、`locateMarkerRec` 43、
`emitYieldResumeHead` 25…）。

**注**：`7e280621` 把一批 `flatCfg*` 前缀去掉（`flatCfgEmitPlan` → `emitPlan` 等），所以"新名字"里
混有改名（`verifyEmittedBody` ≈ 旧 `flatCfgVerifyBody` 184 行）。可信的口径是第 1 节的按段增量：
增长确实集中在 plan 层与发射器（+1,733）和 survey/expansion（+586）。

## 4. `emitPlan` 的形态

1,118 行 = 889 行代码 ＋ 226 行注释 ＋ **3 个空行**；184 个局部声明；缩进最深 28 列（7 层）。
按"4 空格段首注释开头"切分，它自然分成 **36 段**（15 段 ≥20 行）：

| 起始行 | 长度 | 内容 |
| --- | --- | --- |
| 8750 | 201 | 合成半区（walk 前的重写总段） |
| 8566 | 86 | 已填好的站点结果 store |
| 9143 | 85 | locals／return 指针改写 |
| 9228 | 58 | 跨 suspend 值（slot 指针的 store／load） |
| 9301 | 58 | 容器／站点结果位置 |
| 9022 | 57 | spawn 站点展开＋重建校验 |

若要切分，这六段就是现成边界（对应改名后的行号 +24）。注释密度 20% 是"为什么"写得多的直接结果，
不是空转：段首注释解释了顺序约束（例如"spawn 展开必须晚于帧发布"）。

## 5. 无用逻辑：全仓只有 1 个函数

- **`Survey.isLive`**（4 行）：`src` ＋ `lib/std` 全树除定义外**零引用**。`625b1096` 引入它（6 处
  `survey.isLive(user)` 扫描），`2db36e6d`"退役旧 lowering 路"把 6 处调用一起删掉，方法与两处 doc 指针
  （`orig_inst_count` 的 doc 写 "see isLive"，以及它自己那句）留在原地。`orig_inst_count` 本身仍有
  合法用途（`body_of.reset` 的容量），不随之失效。
- 其他维度干净：`dead-decl-scan.py` 顶层声明 **0**；字段扫描（形如 `name: Type,` 的声明行）**0** 个只写
  不读的字段；243 个函数里名字全仓出现次数为 1 的只有 `isLive`（`zLowerFnBody` 是外部调用，不是死码）；
  ≥25 行函数两两的行集 Jaccard **没有一对 ≥0.5**——即没有复制粘贴式重复。

为什么它一直没被发现：`dead-decl-scan.py` 只扫顶层声明（其 doc 自述"容器内声明不可见"，当年
`FrameLayout.appendCarriers` 同样漏过），Zig 也不会对未使用的私有方法报错；而台账 U29/U32 的记录说
"isLive 的判据 ✓"——写下时是真的，失效发生在之后的退役提交里。

## 6. 方法与局限

- **工具**：`work/tools/fn-census.py`。先把字符串、字符字面量、行注释和 `\\` 多行字符串内容替换成空格
  （保留换行），再做括号配对，因此消息文本里的 `{` 不会干扰；`body_open` 会跳过 `error{...}` 这类返回类型
  花括号组。
- **own 行**：总行数减去内嵌声明（方法的容器、内嵌 helper）所占行；不做这个扣减会把 `Walker` 的 455 行
  误算成"一个 455 行函数"。
- **近重复**用行集合的 Jaccard，不看控制流：两份结构相似但语句重排的代码可能被判为不相似；结论"无重复"
  是"没有逐行照抄"这个强度。
- **字段死码**是名字计数：同名字段（多个结构都叫 `data`）会互相"救活"，所以 0 findings 是上限估计。
- **基线选择**：09-19 只是"6,000+"档里的一天；曲线见第 1 节，任何一档都能用同一命令复跑。

## 7. 复现

```sh
python3 work/tools/fn-census.py work/zig-src/src/z_lower.zig --top 20
python3 work/tools/fn-census.py work/zig-src/src/z_lower.zig --tsv > /tmp/now.tsv
git show 5f77662e:work/zig-src/src/z_lower.zig > /tmp/base.zig   # 09-19 基线（6,174 行）
python3 work/tools/fn-census.py /tmp/base.zig --tsv > /tmp/base.tsv
wc -l work/zig-src/src/z_lower.zig
```
