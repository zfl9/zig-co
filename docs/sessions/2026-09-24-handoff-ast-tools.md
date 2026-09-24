# 交接：Zig AST 源码检查基础设施（2026-09-24）

## 目标

用系统 Zig 和 `std.zig.Ast` 建立可复用的 Zig 源码检查基础设施，替代各 gate 中重复且脆弱的
行窗口、正则边界和手写 brace parser。Python 与 Shell 脚本只消费稳定的结构 facts；锁步、
成员一致性和 trailing layout 的政策仍由各 gate 持有。

本轮不改 `work/zig-src/**` 产品源码，不改变 AIR、ABI、z-pass 或运行时语义。

## 仓库基线

- 分支：`master`
- 接手前远端基线：`origin/master = 780b0d06`
- `780b0d06` 已修正旧 AIR 门的 window-bleed，但当时尚未 push
- 当前工作树包含本文件及本轮全部工具/gate 改动，尚未 commit、尚未 push
- 本轮没有修改 `work/zig-src/**`，因此不需要重建 stage3 或跑编译器矩阵
- 接手时的改动文件：
  - `docs/sessions/2026-09-24-handoff-ast-tools.md`
  - `work/tools/run-zig-source-ast.sh`
  - `work/tools/zig_source_ast.zig`
  - `work/tools/zig_source_ast_index.zig`
  - `work/tools/zig_source_ast_cli.zig`
  - `work/tools/zig_source_ast_client.py`
  - `work/tools/check-air-data-lockstep.py`
  - `work/tools/check-walk-lockstep.py`

## 已完成的基础设施

### 源码文档和 AST 生命周期

`work/tools/zig_source_ast.zig`：

- `Document.init()` 严格要求零 parse error；
- `Document.initUnchecked()` 保留 `Ast.errors`，供 CLI 输出精确诊断；
- arena 同时拥有源码和 AST，生命周期只有一个入口；
- `nodeSpan()` 输出 0-based、half-open byte span；
- parse error、完整源码 span、非法源码均有 Zig 单元测试。

### 结构索引

`work/tools/zig_source_ast_index.zig` 当前输出：

- `FunctionFact`
  - name、完整 span、body span、父函数；
- `SwitchFact`
  - condition span、所属函数、父 switch、case range；
- `SwitchCaseFact`
  - 原始 labels、`is_inline`、case span、target span；
- `ContainerFact`
  - name、kind、span、父 container、field range；
- `FieldFact`
  - container id、name、type text、documentation、span。

索引直接消费 `std.zig.Ast` 的 node/tag API、`fullFnProto`、`fullSwitch`、`fullSwitchCase`、
`fullVarDecl`、`fullContainerDecl` 和 `fullContainerField`。它不扫描固定行窗口，也不在 Python
中重建 Zig grammar。

当前 inline fixture 覆盖：

- 多 label；
- `inline`；
- `else`；
- 嵌套 function/switch；
- 顶层和嵌套 container；
- enum 字段文档；
- 完整 source span；
- 合法与非法源码。

### JSON CLI

`work/tools/zig_source_ast_cli.zig`：

- 接受多个文件并批量解析；
- 任一文件读取、parse 或 index 失败时不输出半截 JSON；
- parse error 报到 stderr，格式为 `path:line:column`；
- schema 当前为 `1`；
- 每个文件输出 functions、switches/cases/labels、containers、fields；
- span 使用 0-based byte offset；诊断行列使用 1-based；
- quoted tag 保留原文，如 `.@\"try\"`；
- 输出顺序由 AST node 顺序决定，稳定但不等同于源码顺序。

### 系统 Zig 入口

`work/tools/run-zig-source-ast.sh`：

- 使用 `PATH` 中的系统 `zig`；
- 精确要求 Zig `0.15.2`；
- 直接执行 `zig run`，不传 `--cache-dir` 或 `--global-cache-dir`；
- 已设置可执行权限；
- 不使用 fork 的 stage3，避免用被检查编译器检查自身。

### Python client

`work/tools/zig_source_ast_client.py`：

- 调用统一 wrapper；
- 解析 JSON；
- 校验 schema、tool identity、文件集合和重复路径；
- 要求 `parse_errors == 0`；
- 保证 `functions` 和 `switches` 是数组；
- CLI 失败时保留 stderr/stdout 尾部；
- 不包含任何源码解析或 lockstep policy。

## 已迁移的 gate

### AIR payload window 门

`work/tools/check-air-data-lockstep.py`：

- 用 AST 找唯一 `visit` function；
- 用 AST switch/case spans 取代固定窗口和手写 switch parser；
- quoted tag 由 AST label 提供；
- 当前只在精确 `target_span` 内用 `DATAS_MEMBER_RE` 提取成员访问；
- 文档、override、cited-row 和 lockstep policy 保持原样。

最新结果：

```text
air data lockstep OK: tags=222 narrow=35 overrides=35 cited=8 arms=195
```

### operand walk 门

`work/tools/check-walk-lockstep.py`：

- 用 AST 找 `visit`、`extra` 和 `analyzeInst`；
- 用 AST function/switch/case spans 取代手写 switch parser；
- helper body 改用 AST `body_span`；
- `members_read()`、extra struct 字段解析和所有 lockstep policy 暂时保留；
- 原有三个任意路径参数仍可用于故障注入。

最新结果：

```text
walk lockstep OK: tags=222 visit=217 live=222 extra_rows=33 abstain=5
```

## 实施中发现并修复的问题

1. Zig 0.15.2 的 `std.ArrayList` 是 unmanaged；CLI 已改用 `.empty`、显式 allocator 和
   `deinit(allocator)`。
2. `nodeSpan()` 曾错误地用 first token 的 start 加 last token 的长度，导致 span 退化为近似
   单字节；已改用 `tokenStart(last)`，并加入完整源码回归测试。
3. AST node 分配顺序不保证源码顺序；`analyzeInst` 的小嵌套 switch 可能先于外层 switch 出现。
   Python gate 现按 case label 总数选择外层 switch。
4. AST `target_span` 不包含 `=>`；`unreachable` 必须按 target expression 精确判断，不能继续
   搜索 `=> unreachable`。
5. 嵌套 `const Tag = enum` 是类型声明，不是父 struct 的数据字段；fixture 已按真实 AST 语义
   修正为 Root 0 个数据字段、Tag 2 个 enum 字段。

## 验证水位

已使用系统 Zig `0.15.2` 验证：

```text
zig test work/tools/zig_source_ast_index.zig
1/5 ... index container declarations and fields ... OK
2/5 ... index functions and switch cases ... OK
3/5 ... node span covers the complete source ... OK
4/5 ... parse valid Zig source ... OK
5/5 ... reject malformed Zig source ... OK
All 5 tests passed.
```

client smoke：

```text
work/tools/zig_source_ast.zig 5 0
```

`Air.zig` facts 摘要：

```text
containers=38 fields=454
Inst struct fields=2
Tag enum fields=222
```

`git diff --check` 在本文件写入前通过。commit 前必须再运行一次最终检查。

## 尚未完成

按以下顺序继续，不要跳到 trailing pin：

1. 在 `zig_source_ast_client.py` 增加通用 container/field helper：
   - 唯一查找 name/kind；
   - 返回字段；
   - 校验 `field_start + field_count` 与实际字段集合一致。
2. 用 container/field facts 替换两个 gate 中的：
   - `parse_tag_docs()`；
   - `parse_tag_universe()`；
   - `parse_struct_fields()`。
3. 迁移后删除对应行窗口、正则 enum 字段和手写 struct brace 逻辑。
4. 为 CLI JSON 增加小型 golden fixture 或稳定摘要测试。
5. 增加 expression facts：
   - field access；
   - call/builtin call；
   - index/slice；
   - `+` operand chain；
   - `arrayLen*`。
6. 最后才实现 trailing arithmetic pin：
   - `Call`：`args_len` 与 `payload + 1 + k`；
   - aggregate：连续 Ref 表与 aggregate length；
   - assembly：outputs/inputs 顺序和总数；
   - shuffle：mask 后的 `+0/+1` operand。
7. 对每条新 contract 做故障注入，再跑完整静态门和 reject 套件。

## 已知待清理点

- client 当前只强制校验 `functions` 和 `switches`，加入 containers/fields 后要同步扩展。
- `zig_source_ast_index.zig` 给 switch 查找所属 function 时，以 `functions.items.len` 作为
  “不属于当前 function”的哨兵；行为正确，但应改成显式的无 current-id helper。
- switch 列表目前按 AST node 顺序输出；若外部消费者需要源码顺序，应在协议内明确排序，
  不能让消费者自行猜测。
- `members_read()` 和 trailing 相关正则仍在精确 AST span 内运行；这比行窗口安全，但尚未
  达到表达式级 AST policy。
- `Air.zig` 文档文本中的 `Uses the ... field` 仍由 Python 解释；结构来源已是 AST，语义短语
  暂时保留为 gate policy。

## 恢复后的精确命令

先做只读状态检查：

```bash
git status --short --branch
git diff --check
git diff -- work/tools/check-air-data-lockstep.py work/tools/check-walk-lockstep.py
```

再跑工具和两个已迁移 gate：

```bash
zig test work/tools/zig_source_ast_index.zig
python3 work/tools/check-air-data-lockstep.py
python3 work/tools/check-walk-lockstep.py
```

如果继续本方向，先实现 client 的 `find_container()` 和 `fields_for_container()`，不要直接开始
trailing arithmetic。

## 提交与 push

本文件与当前实现应作为同一笔机制提交，提交信息建议为：

```text
refactor(gates): use Zig AST for AIR source inspection
```

写入本文件时该提交尚未创建；完成后以当前 `HEAD` 为准。commit 前必须审阅全部 diff，确认：

- 无产品源码改动；
- 无 cache-dir 参数；
- 无中文 source identifier/comment；
- 无旧 parser 残留；
- 两个 gate 输出水位不变；
- wrapper 具有可执行位。

commit 成功后执行：

```bash
git push origin master
```

push 后确认 `git status --short --branch` 不再显示 ahead。
