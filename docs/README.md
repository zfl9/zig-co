# 文档索引

> 文档冲突时，优先级为 `z-spec.md` > `open-issues.md` / `closed-issues.md` > 工作规范文档（`workspace.md`、`workflow.md`、`code-rules.md`、`naming.md`、`writing.md`）。

本目录收录 zig-co 的语言规范、使用指南、开发与维护文档。

## 文档列表

| 文档 | 内容 |
|---|---|
| `workspace.md` | **工作区与运行环境**：文件存放、缓存树、日志与临时目录、脚本公约、`ZIG_CO_*` 环境变量 |
| `workflow.md` | **构建、测试与提交流程**：命令与判定、编译源码单测、工具选择、用例纪律、提交与共享工作区 |
| `code-rules.md` | **代码结构纪律**：模块边界、owner API、借用、失败顺序、ZIR 载荷不变式 |
| `naming.md` | **命名规范**：概念用词、后缀与动词、缩写、审查流程、z 前缀命名 |
| `writing.md` | **文档与注释写作**：现状与理由、日期、职责与引用、清晰简洁、术语、结构与排版、注释规则 |
| `open-issues.md` | **待办事项**：当前 open 事项与测量基线 |
| `closed-issues.md` | **不做事项**：已评估并否决的方向与重开判据 |
| `z-spec.md` | **协程语言规范**：协程原语与语义、`ZContext` 契约、帧与 ABI、拒绝清单 |
| `z-guide.md` | **协程使用指南**：最小例子、原语用法、编译期拒绝与常见陷阱 |
| `build-guide.md` | **构建指南**：环境要求、构建选项与 bootstrap、构建产物与版本策略 |
| `glossary.md` | **术语表**：语言扩展、原语、ABI、帧等术语 |
| `failure-handling.md` | **失败处理**：机制选择与错误归属、fail-fast 原语与构建模式、诊断行清单、返回约定 |
| `maintenance.md` | **维护指南**：改动 lowering pass 或 zfn 调试记录时的跨文件同步清单（触发条件、同步面、验证方式） |
| `port-checklist.md` | **上游同步清单**：拉取与 rebase 上游的流程、静默假设、人工核对与复测项 |
| `fork-divergence.md` | **fork 差异记录**：上游基线、逐文件差异、非 z 语言面差异、行为改写点、个性化默认值与精读顺序 |
| `event-loop-example.md` | **完整范例**：事件循环库与应用，覆盖 task/zcall 原语、Result／ResumeArg 契约链、取消幂等与 `on_finish` 收尾 |

## 讨论记录

`docs/discussions/` 存放设计、实施、讨论记录，文件按 `YYYY-MM-DD-主题.md` 命名。讨论档随当前代码树更新机制、术语与路径。
