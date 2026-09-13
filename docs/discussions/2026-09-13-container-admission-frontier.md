# 容器准入面：13 例 z_call 家族的四道门与推进顺序

日期：2026-09-13
状态：**待用户裁定**（属 comp survey 准入面的架构放宽）
证据来源：`--debug-log z_lower` 逐指令轨迹（`comp survey scan` / `comp plant bail`，2026-09-13 全量 bug 套件实测）

---

## 1. 背景：不是"一堵墙"，而是四道门

早先的账本把这一族记为"条件站／环内站／内层容器"，并估计是同一张路由表的问题。逐指令轨迹（`4c480df9` 引入）
给出的是**四道彼此独立的门**，每道门都有自己的判据、成本与收益：

| 门 | 判据（代码位置） | 在账例数 | 例 |
|---|---|---|---|
| **A. 容器形状未识别** | 主扫描 `else` 分支：顶层 `block` 不匹配现有 8 种容器识别器 → 后续 `compRematOk(block)=false` → 拒 | **8** | `net-retry`、`shadowed-const-cross`、`labeled-block-break-zcall`、`opt-if-capture-orelse`、`multi-task-loop-zcall`、`control-while-opt-iter`、`zcall-switch-enum-payload`、`control-loop-continue-label` |
| **B. 顶层裸 `switch_br`** | `switch_site` 只由**预定位**（wrap 形状）认领；裸顶层 `switch_br` 无人认领 → `compRematOk` 拒 | **1** | `taggedunion-local-cross` |
| **C. `try`（错误臂含站）** | `.try` 不在准入表，也不是容器识别器（`catch` 有容器识别、`try` 没有） | **1** | `errdefer-cancel-cross` |
| **D. 多个顶层 `ret_safe`** | `z_lower.zig:6335` `if (ret_inst != null) return .rejected;`（"单一 `z_ret_value` 常量"假设） | **3** | `branch-promote-if-else`、`zcall-in-if-return`、`cancel-in-loop` |

**关键更正**：D 门与容器无关 —— 这三例死在**第二个顶层 `ret_safe`** 上，是"每路径各一个结果值"的**投递**问题
（装配器目前要求单一常量返回槽）。早先把它们归入"条件站"只对了一半：站确实在臂内，但真正被拒的是**多返回投递**。

## 2. 现有容器识别器（A 门的"邻居"清单）

`z_lower.zig:6345-6450` 的 `if (inst_tag == .block)` 分支依次尝试，命中即 `continue`（跳过容器、不进入站点集合）：

1. `guardOf`：安全断言块（单 cond + br-out 臂 + unreach 冷臂）
2. `loopSiteOf`：顶层环容器（单 block 包单 loop）
3. 预定位的 `switch_site.wrap`
4. **单 cond 包裹块**（`body_len == 1` 且唯一成员是 `cond_br`）—— 即 Sema 常见的 `block{cond_br{...}}` 单层跳过
5. `earlyExitOf`：首个站之前的单早退块
6. `earlyRetOf`：早退容器展开识别（链长 > 1 / 非 arg 谓词源）
7. `catchOf`：catch 容器（bnd-try-yield 双路汇聚）
8. `pureFlowContainerOk`：纯流程容器（if 表达式/语句：纯数据、store、call，无 marker 无 ret）

⇒ **"站可位于容器内"这层其实已经开了一半**（8 种形状在跑）。A 门的 8 例是"形状落在识别器之外"，
而不是"容器一律禁止"。

## 3. 风险与安全网（为什么可以小步放宽）

- **`assertLowered` 是硬兜底**：任何放宽若让下行产出违反不变量的 body，`zassert` 会**回滚**并保留 marker
  → 编译失败（= 现状），**不会错码**。放宽的代价上限是"白改一次"，不是"静默错码"。
- **例外**：item 23（`@shuffle`/`@splat`）是**已知的错码路径**，其 walker 弃权是安全网，**不得**用本条论证去放开 ✗。
- 每类放宽后用已建好的 tracer（`ZIG_CO_ZFLAGS="--debug-log z_lower"`）实测"死点是否前移"，再看是否转绿。

## 4. 推进顺序建议（窄 → 宽，每步独立验收）

| 步 | 内容 | 覆盖 | 量级 | 触碰面 |
|---|---|---|---|---|
| **B** | 让顶层裸 `switch_br` 走 `switch_site` 预定位（与 wrap 形状同路） | 1 例 | S–M | 预定位 + 扫描跳过 |
| **D** | 放开"单一常量返回"假设：每路径投递各自结果值 | 3 例 | M | 装配器尾部 + 投递 |
| **C** | `try` 错误臂按 `catch` 容器同法处理（双路汇聚、错误臂含站） | 1 例 | M | 新增 `tryOf` 识别器 |
| **A** | 8 例逐个比对"最近的识别器"并扩展（`labeled-block-break-zcall` 的带值 break、`control-*-label` 的环内标签/continue、`zcall-switch-enum-payload` 的 switch 臂、`net-retry`/`shadowed-const-cross` 的嵌套保险容器…） | 8 例 | 各自 S–M | 逐个识别器 |

**不建议**一次放宽整层：A 门 8 例的"最近的识别器"各不相同，合并施工会把 8 套语义混在一个提交里，
验收时无法区分"哪套对了"。

## 5. 与其它待办的关系

- **G1 mix（62 例，XL）不在本决策范围内** ✗：那是"z_fn 一体一原语"的另一堵墙（D1），放开容器不会顺带解决它。
- **G5（2 例）／G6（1 例）** 亦不在本决策范围内（D2/D3）。
- 本决策做完（若四步全落地）预计 **tests-bug 80 → 67**；剩余 62(G1) + 2(G5) + 1(G6) = 65 例全部等 D1/D2/D3。

## 6. 待裁定的点

1. 是否按 **B → D → C → A** 顺序开（每步独立提交 + 独立验收）？
2. 还是只授权 **B**（最窄，1 例）先探路，看 tracer 与验收手感后再决定下一步？
3. 是否接受"以 `assertLowered` 为安全网的增量放宽"这套方法论（即：可以放宽准入，错的下行会被自动回滚）？
