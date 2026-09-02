# 术语决策：lift vs spill（2026-09-02）

> 状态：✅ 已执行（2026-09-02 晚，commit `c46351d5`）——采用**裸 spill** 语系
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
4. **"spill" 在我们代码已被占用**：机器层寄存器/栈 spill（regalloc 跨段 spill）
   ——但全在 CodeGen 各架构文件，与帧槽机制（Sema/Zcu/PerThread 语义层）
   不同层、不重名（用户拍板确认）。

## 结论
- "lift" 不是编译界标准用语，功能上 = LLVM 的 frame spill。
- 采用**裸 spill**（非 frame-spill）：机器层 spill 在 CodeGen 层，帧机制在
  语义层，两层面隔离，不会重名/混淆。

## 执行（2026-09-02 晚）
实际改动（commit `c46351d5` + 测试注释同步）：
- `z_inferred_lifts` → `z_frame_spills`（Sema 字段）
- `lift_ok` → `spill_ok`（zirAlloc/zirAllocMut 局部判据）
- `liftable/lifted/lifts` → `spillable/spilled/spills`（注释/用户消息）
- tests/ 文件头注释同步（V 编号历史叙述中的已删推导函数名保留原样，
  属历史记录）
- `promotion`（跨段结果存槽）保留——既有约定，机制相近
- upstream 无关注释（Sema.zig:30585 'Logic lifted from type
  computation'）保留
