# z-pass port checklist（上游拉取静默假设防线）

> 地位：每次 pull/rebase 上游 tag 必走（见 `conventions.md` §6 版本策略）。
> 背景：`z_lower` 约 60 `@ptrCast`＋35 `else` 的隐式假设全列于此；machine
> 能钉的已钉 comptime（顶层 Index/Ref 布局 pin），钉不了的靠本表人肉。
> 定案 2026-09-09（全量普查零 A 级结论的落地）。

1. **新增 Air tag**：`git diff <old> <new> -- src/Air.zig` 看 Tag 枚举增量→逐一对
   `grep -n "else =>" src/z_lower.zig` 定级：fail-closed（reject/false/null/ok=false）
   通过；fail-open（空体跳过且下游无门兜底）必须改显式 reject。
2. **Data/extra 布局**：diff `Air.Inst.Data` 联合＋各 `extraData` 结构→复核 walker
   `visit/extra` 分支、`bodyOf`、`pay+N` 偏移。Index/Ref 改 tag 类型时顶层
   comptime pin 先爆，仍需人肉确认新布局语义。
3. **三处 emit-listed-else-drop**：`grep -n "else => {},"` 定位 leaf 首段／comp
   top-kept／prologue 三处发射——新标签若可达其位置，必须入列发射或入拒，
   不许静默丢弃（top_kept 纪律，门链复核）。
4. **resolveValue 语义**：diff `Sema.zig resolveValue` 系——survey 七处 `sema_mut`
   调用依赖其"失败可转拒绝"语义；上游若改其错误发射/缓存行为，重估三处
   const-shadow 例外。
5. **收尾**：照既有纪律全矩阵双绿后合入（Debug＋ReleaseFast reject 集 diff 全同）。
