# 术语决策：lift vs spill（2026-09-02）

> 状态：记录待办（不单独做机械改名；随 Phase D/E 大重构一并改）
> 关联：`2026-09-02-C2-impl-handoff.md`、`2026-09-02-C2-phaseb-survey.md`

## 问题（用户提出）
代码里大量使用 "lift"（40 处）——它是 spill 的意思吗？为什么不叫业内标准的 spill？

## 事实核查
1. **LLVM coroutine 文档**（`ref/llvm/Coroutines-20.x.rst`）的标准词是 **spill**：
   - 345 行："`%inc` is *spilled* and *reloaded* from that..."
   - 374-390 行：`%inc.spill.addr = getelementptr ...` / `%inc.spill = load ...`
2. **Rust async / C++ coroutine 社区**：讲 "spill locals into the state machine"；
   无 "lift a local into the frame" 的说法（"lift" 在类型理论/lambda 里是 lift a function）。
3. **我们代码里 "lift" 的语义** = "把栈 local 提升（移动存储）到帧槽"——精确对应 LLVM 的
   **frame spill**（把局部量溢出到协程帧）。
4. **"spill" 在我们代码已被占用**（7 处）：机器层寄存器/栈 spill（regalloc 跨段 spill、
   zig 栈 spill、0x48 spill 残值）——指**机器层的值溢出**，与帧槽机制不同层。

## 结论
- "lift" 不是编译界标准用语，功能上 = LLVM 的 frame spill。
- 但直接全局改名 "lift → spill" 会与现有机器层 "spill"（7 处）概念冲突。

## 命名建议（若改）
| 现状 | 建议 | 理由 |
|---|---|---|
| `lift`（栈 local → 帧槽） | `frame-spill`（帧溢出） | 与机器层 `spill` 区分 |
| `lift_ok`（类型可入帧） | `spillable` | 清晰 |
| `z_local_ptrs` | spill slots（注释层面） | 一致 |
| `promotion`（跨段结果存槽） | 保留 | 既有约定，机制相近 |

## 决策
- **不做单独机械改名**（~40 处纯 churn，可能引入错误，零功能收益）。
- **随 Phase D/E 大重构一并改**（届时函数/表/Zcu 字段本就要动，改名顺带完成）。
- 本文档作为 Phase E（清理）清单项：`docs/sessions/2026-09-02-C2-plan.md` 增补。
