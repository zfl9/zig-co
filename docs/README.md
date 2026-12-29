# 文档索引

> 文档冲突时，优先级为 `z-spec.md` > `open-issues.md` / `closed-issues.md` > `conventions.md`。

本目录收录 zig-co 的语言规范、使用指南、开发与维护文档。

## 文档列表

| 文档 | 内容 |
|---|---|
| `conventions.md` ★ | **工作规范**：文件收纳、脚本使用、提交纪律、命名规范、编译器源码不变式、Agent 执行纪律 |
| `open-issues.md` ★ | **待办台账**：当前 open 事项与 waterline |
| `closed-issues.md` ★ | **已关闭事项**：已评估、不做的事项与重开判据 |
| `z-spec.md` ★ | **语义 spec**：z 协程语义与原语、`ZContext` 契约声明、帧与 ABI、拒绝清单 |
| `z-guide.md` ★ | **使用指南**：语法、原语、拒绝清单、运行时行为与不承诺项 |
| `build-guide.md` | **构建指南**：环境准备与 `./work/build.sh` 构建脚本 |
| `glossary.md` | **术语表**：方言、原语、ABI、帧等术语 |
| `failure-handling.md` | **失败处理**：机制选择与错误归属、借用纪律、fail-fast 原语与构建模式、诊断行清单、返回约定 |
| `maintenance.md` | **维护指南**：fork 跨轮维护事项与同步清单；当前包括 lowering pass 扩展契约 |
| `port-checklist.md` | **上游同步清单**：拉取并 rebase 上游时的改动面、验证钉子与人工检查项 |
| `fork-divergence.md` ★ | **fork 差异记录**：相对上游的基线、逐文件差异、行为改写点、个性化默认值与逐文件精读顺序 |
| `event-loop-example.md` | **完整范例**：事件循环库与应用，覆盖 task/zcall 原语、`ResumeArg` 两条路径、取消幂等与 `on_finish` 收尾；代码位于 `tests/lib/event_loop.zig` 与 `tests/event-loop-task-contract.zig` |

> ★ 表示跨会话长期引用的文档。

## 讨论记录

`docs/discussions/` 存放设计、实施与测量记录，文件按 `YYYY-MM-DD-主题.md` 命名，仅作参考，不作判据。检索使用 `ls`、`grep` 或 `git log`。讨论档随当前代码树更新机制、术语与路径；被推翻或已完成的记录直接删除，不设归档层。

## 参考材料

`research/` 存放第三方源码摘录与研究资料，非文档，不作判据：

- `research/llvm/`：LLVM 协程文档、IR 原型，以及 `alias/` 中的 `noalias` 与 alias analysis 摘录。
- `research/rust/`：Rust 协程布局参考（`coroutine_drop`/layout）。
- `research/zig-0.10.1/`、`research/zig-history/`、`research/gcc/`：Zig 历史实现与 GCC 协程实现资料。
