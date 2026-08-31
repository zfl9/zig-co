# docs 文档索引

> 状态标注：**活** = 持续维护、以它为准；**归档** = 历史记录/完成态，仅考古用。
> 术语统一：**task** = 可调度实体（z_fn 树 root 帧）；**frame** = 单个 z_fn 的帧结构体。

## 活文档（docs/ 根）

| 文档 | 内容 |
|---|---|
| `progress.md` ★ | **实施日志（最权威）**：全部阶段、坑（1-46）、机制细节、测试矩阵、提交链 |
| `conventions.md` ★ | **工作规范（强制）**：文件收纳（禁 /tmp）、脚本自治、断言纪律、日志取证、提交纪律 |
| `discussion-ztask-realignment.md` | ztask 语义对齐的权威讨论（task 指针、取消传播、事件系统设计） |
| `discussion-architecture-rethink.md` | 架构内省：层选择/重载机制先验化/结构化重构（2026-08-18 探讨） |
| `gap-analysis-vs-ztask.md` | z 家族 vs ztask 能力差距清单 |
| `backend-slim-v86.md` ★ | **V86 大瘦身**：自研后端移除（LLVM 唯一机器码后端）、C 后端 bootstrap、async 残留清理、验证与维护原则 |
| `build-guide.md` | 环境搭建与构建指南（cmake 全量 + build-fast 单模式增量） |
| `alloc-free-cross-ra.md` | alloc-free-cross 攻克全记录（方法级泛型实例化 + try 提升 + airArg 专用槽；调试方法论可复用） |
| `design-generic-comptime-z-support.md` | 泛型/comptime z 支持设计（B/C 类用例定性 + zig 0.15.2 泛型机制源码实证） |
| `sessions/` | 会话交接（按日归档，`YYYY-MM-DD-时段-主题`）：`2026-08-23-night` / `2026-08-25-bugfix, f5-spill` / `2026-08-26-morning/evening` ~ `2026-08-31-evening`（12 篇） |

## 归档（docs/archive/）

| 文档 | 归档原因 |
|---|---|
| `design.md` | 早期设计（z_yield 关键字/帧方法 resume 语法），已被语法重构 + 计算 goto 推翻 |
| `execution-model.md` | 早期执行模型（拒绝计算 goto 用 switch 分发），被 G1/G3/G5 计算 goto 重构推翻 |
| `impl-z-grammar-rework.md` / `-g3-g5.md` | 语法层与计算 goto 重构的完成态记录 |
| `syntax-porting-map.md` | 语法移植映射（完成态） |
| `step3-plan.md` | 阶段 3 计划（已完成） |
| `history-verification.md` | async 历史考古（完成态） |
| `home-wsl2-handoff.md` | 环境交接备忘（完成态） |
| `workflow-optimization.md` | 构建/测试循环优化（llvmgen 时代，已过时，完成态） |
| `compiler-perf.md` | 编译器性能实验（LLVM-gen vs native，完成态） |
| `m1-frame-task-rework.md` | M1 帧/任务重构完成态 |
| `mechanism-reload.md` | 重载机制完成态 |
| `nested-generic-cross-fix-v84.md` / `nested-generic-cross-ra2.md` | 嵌套泛型 cross 修复完成态 |
| `review-tests-r1.md` / `r2` / `r3` / `r5.md` | 测试评审完成态 |
| `tests-fail-classification.md` | tests-fail 分类完成态 |

## 参考材料（ref/，非文档）

- `ref/llvm/`：LLVM 协程文档与 01-06 号 IR 原型（备选路线验证记录，已在 ref/llvm 提交 5dcb9060）
- `ref/zig-0.10.1/`、`ref/zig-history/`、`ref/gcc/`：历史源码考古材料
