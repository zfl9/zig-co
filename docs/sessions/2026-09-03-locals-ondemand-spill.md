# locals 按需 spill 实施记录（任务 1）——第一轮失败，已回滚

> 状态：**已回滚**（2026-09-03 05:25）。行为改动全 revert（3 commit），
> 数据层与记录点代码已撤。本文档保留失败根因供明天讨论修复方向。
> 源调研：docs/sessions/2026-09-02-C2-liveness-spill.md（结论仍有效：
> 不需要 Liveness，但见下方"失败根因"——探测趟单趟信息不足）

## 目标
帧 locals 槽只含**真跨段** alloc（定义段 < 消费段），单段 alloc 留栈（帧瘦身）。

## 第一轮实施（已回滚）
- 数据层：Zcu z_fn_probe_local_zinsts（同序 ZIR inst）/ z_fn_probe_cross_locals
  （跨段集合）；探测趟 zProbeAppendLocal 带 zinst；AIR→ZIR 局部表
- 记录：zCheckCrossSegmentUse def_seq<z_yield_seq 命中处记录跨段消费
- 过滤：PerThread/Sema 泛型建帧只保留命中集合项 + inferred slot 重编号
- 正式趟：zirAlloc/zirAllocMut 加跨段集合检查（miss → 落栈）
- commit：6a77612e（数据）→ e81393d6（记录）→ e0eab3a3（生效）→
  201b515f/25b9844b/d9516d73（revert）

## 失败根因（关键！）
**现象**：`var tmp1: u32 = 10; tmp1 += 3; var acc: u32 = 100; acc += tmp1;
@yield(); return acc;`——tmp1 单段（源码上消费全在段 0）→ 留栈 →
**LLVM dominance 崩**（"Instruction does not dominate all uses"）。

**机制（Z_DBG_SEG 实证）**：
1. **正式趟**：acc（帧槽）的 load 命中计数（zNotePromotedResolve 对帧槽
   ptr/cur +1）→ **add（acc+=tmp1）被登记依赖**（段 0）
2. 段边界 zReanalyzeDependents **重放 add** → 重放引用 operand 链上
   **tmp1 的 load（inst_map 旧值，段 0 def）**
3. tmp1 留栈 → 重放段引用旧 native 栈值 → 崩（全量提升时代 tmp1 帧槽、
   load 由边界 reload 刷新 → 安全）

**本质**：**依赖登记是"传染式"的**——跨段 local（acc）的 load 命中 → 消费者
（add）登记 → 重放 add → **operand 链上所有 local（含单段的 tmp1）被旧值
引用** → 它们也必须入帧。**判据不是"local 自身跨段消费"，而是"local 的值
被任何登记依赖的指令引用"（传递闭包）**。

**探测趟为何预测不到**：探测趟里 local 全落栈 → 无帧槽 load 命中 → add 不
登记 → 不重放 → 看不到 tmp1 被重放引用。**探测趟单趟线性分析无法预测**
正式趟的依赖登记（需知道 acc 跨段 → add 登记 → tmp1 被引用——段 0 分析
add 时 acc 跨段性未知）。

## 修复方向（明天讨论）
1. **不动点迭代探测**：探测趟跑完得跨段集合 → 把集合内 local 当帧槽再跑
   探测趟（load 登记 reloads → 消费者登记 → 重放 → 记录新引用）→ 迭代
   至不动点。成本：多趟全量分析（每趟 x 时间），实现中高。
2. **正式趟重放期引用检测**：正式趟 zReanalyzeDependents 重放时若引用
   留栈 local 旧值 → 报错（安全失败不崩）——但会拒绝本可编译程序（回归）。
3. **保守判据**：只对"探测趟证明无任何旧段值引用风险"的 local 留栈——
   风险判定需依赖预测闭包（同 1 的复杂度）。
4. **放弃（全量提升）**：任务 1 ROI 重新评估——帧瘦身收益 vs 机制复杂度。
   注意：locals 全量入帧不是正确性负担（只是帧大点），任务 1 是纯优化。

## 保留资产
- liveness-spill.md（调研）："zCheckCrossSegmentUse 命中即证据"结论**不完整**
  ——只覆盖直接消费，未覆盖依赖重放的传染引用
- 失败代码可 git 找回（6a77612e..e0eab3a3），含完整数据层/记录/过滤实现
