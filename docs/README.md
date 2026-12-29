# 文档索引

> 文档冲突时，优先级为 `z-spec.md` > `open-issues.md` / `closed-issues.md` > 工作规范文档（`workspace.md`、`workflow.md`、`code-rules.md`、`naming.md`、`writing.md`）。

本目录收录 zig-co 的语言规范、使用指南、开发与维护文档。

## 文档列表

| 文档 | 内容 |
|---|---|
| `workspace.md` ★ | **工作区与运行环境**：文件存放、缓存树、日志与临时目录、脚本公约、`ZIG_CO_*` 环境变量 |
| `workflow.md` ★ | **构建、测试与提交流程**：命令与判定、单测、工具选择、用例纪律、提交与共享工作区 |
| `code-rules.md` ★ | **代码结构纪律**：模块边界、owner API、借用、失败顺序、ZIR 载荷不变式 |
| `naming.md` ★ | **命名规范**：概念用词、后缀与动词、缩写、审查流程、z 方言专名 |
| `writing.md` ★ | **文档与注释写作**：现状与理由、日期使用、文档职责与引用、注释规则 |
| `open-issues.md` ★ | **待办台账**：当前 open 事项与测量基线 |
| `closed-issues.md` ★ | **已关闭事项**：已评估、不做的事项与重开判据 |
| `z-spec.md` ★ | **语义 spec**：z 协程语义与原语、`ZContext` 契约声明、帧与 ABI、拒绝清单 |
| `z-guide.md` ★ | **使用指南**：最小例子、原语用法、常见拒绝与运行时注意 |
| `build-guide.md` | **构建指南**：环境准备、LLVM／工具链配置、bootstrap 与构建排障 |
| `glossary.md` | **术语表**：方言、原语、ABI、帧等术语 |
| `failure-handling.md` | **失败处理**：机制选择与错误归属、fail-fast 原语与构建模式、诊断行清单、返回约定 |
| `maintenance.md` | **维护指南**：fork 跨轮维护变更面与同步清单（lowering pass、zfn 调试记录） |
| `port-checklist.md` | **上游同步清单**：拉取并 rebase 上游的流程、静默假设、人工检查与验证项 |
| `fork-divergence.md` ★ | **fork 差异记录**：相对上游的基线、逐文件差异、行为改写点、个性化默认值与逐文件精读顺序 |
| `event-loop-example.md` | **完整范例**：事件循环库与应用，覆盖 task/zcall 原语、`ResumeArg` 两条路径、取消幂等与 `on_finish` 收尾 |

> ★ 表示跨会话长期引用的文档。

## 讨论记录

`docs/discussions/` 存放设计、实施、讨论记录，文件按 `YYYY-MM-DD-主题.md` 命名。讨论档随当前代码树更新机制、术语与路径。
