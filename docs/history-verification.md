# async/await 在 Zig 中的真实历史：GitHub API 实证报告

> 日期：2026-08-13
> 方法：curl + GitHub REST API（api.github.com）与 raw.githubusercontent.com（只读、未认证）
> 目的：用实测数据替代模糊记忆，纠正"0.11.0 移除 async、可挖 diff 反推移植清单"的路线错误，
> 确定 0.15.2 移植 async 的语法层来源。

## 0. 结论速览

1. **stage2 的 async 语法层从 0.10.1 起一直存在**（tokenizer → Parse → Ast → AstGen → Zir 全链路，
   含 `async_call`/`await`/`suspend`/`resume` 节点），**0.15.0 删除**，0.15.2 已无任何 async 语法（连关键字 token 都没有）。
2. **stage2 的 async 语义层从未实现**：Sema 报错
   `"async has not been implemented in the self-hosted compiler yet"` 贯穿 0.11.0（:2242）→ 0.14.1（:2432）→ 0.15.2（:2478）。
3. **0.11.0 的"移除 async"实为删除整个 C++ 编译器（stage1）**：release notes 原文
   "the C++ implementation of Zig was deleted"。async 语义随 stage1 一起消失，**不存在独立的 async 移除 diff**。
4. 0.16-dev 的 PR #24362（2025-07-08 合并）删除最后残留：async/await 关键字 token、`@frameSize`、Sema 报错、旧测试文件。
5. **对本项目**：语法层移植源 = **0.14.1**（与 0.15.2 同架构、只隔一次删除）；语义层（帧构建、AIR 状态机 lowering）
   依然按 `docs/design.md` 自研；0.15.2 的 `Sema.zig:2478` 报错点是语义层的天然挂点。

## 1. 实测时间线

| 版本 | 语法层（lib/std/zig） | 语义层（Sema） | 行为测试 | 结论 |
|---|---|---|---|---|
| 0.10.1 | `Ast.zig` 22 处 async 节点 | — | — | 语法层已存在（stage2） |
| 0.11.0 | `Ast.zig` 23 处 | 报错 @ :2242 | — | stage1(C++)整体删除；stage2 语法层保留、语义报错 |
| 0.12.0 / 0.13.0 | `Ast.zig` 23 处 | 报错存在 | — | 状态延续 |
| 0.14.0 / 0.14.1 | `Ast.zig` 23 处 + `AstGen.zig` 25 处 + `Parse.zig` 5 处 | 报错 @ :2432 | `async_fn.zig` 1911 行，**全部 `SkipZigTest`** | 语法层完整；语义从未实现；测试全跳过 |
| **0.15.0** | **归零**（Ast/AstGen/Parse/tokenizer） | 报错残留 | `async_fn.zig` 404 | **语法层删除** |
| 0.15.1 / **0.15.2** | 归零 | 报错残留（0.15.2 @ :2478、:26258） | 404 | 本项目目标状态：语法层无 async |
| 0.16-dev（master） | — | PR #24362 删除报错 | 旧测试全删 | 官方终局：async/await 关键字彻底移除 |

## 2. 关键证据

### 2.1 stage2 语法层存续（0.10.1–0.14.1）

- `lib/std/zig/Ast.zig` 的 async 节点（0.11.0 实测，0.14.1 同）：
  ```
  .async_call_one, .async_call_one_comma, .async_call, .async_call_comma
  end_offset += 1; // async token
  ```
  0.10.1 为 22 处、0.11.0–0.14.1 为 23 处——语法层在 stage2 中持续存在 5 年多。

### 2.2 语义层从未实现（报错消息贯穿全期）

- 0.11.0 `src/Sema.zig:2242`、0.14.1 `src/Sema.zig:2432`、0.15.2 `src/Sema.zig:2478`：
  ```zig
  const msg = try sema.errMsg(src, "async has not been implemented in the self-hosted compiler yet", .{});
  ```
- 0.15.2 `src/Sema.zig:26258`：`.async => try sema.errNote(src_loc, msg, "async function cannot be extern", .{})`

### 2.3 行为测试全部跳过

- 0.14.1 `test/behavior/async_fn.zig`（1911 行）开头：
  ```zig
  test "simple coroutine suspend and resume" {
      if (true) return error.SkipZigTest; // TODO
  ```
- 0.14.1 `test/cases/compile_errors/async/*.zig`（12 个）均标记 `// backend=stage1`——stage1 时代遗留。

### 2.4 删除事件

| 事件 | 时间 | 内容 |
|---|---|---|
| 0.11.0 release | 2023-08 | 删除整个 C++ 编译器；`-fstage1` 消失（release notes / news "Goodbye to the C++ Implementation of Zig"，issue #15657） |
| 0.15.0 | 2025 | 删除语法层（Ast/AstGen/Parse/tokenizer 的 async 处理归零） |
| 0.15.2 tag | 2025-10-11（tagger date） | sha `3eac10ac` → `e4cbd752`；语法层无 async，Sema 报错残留 |
| PR #24362 | 2025-07-08 合并 master（0.16-dev） | "remove `async` and `await` keywords; remove `usingnamespace`"；删除关键字 token、`@frameSize`、Sema 报错、`test/behavior/async_fn.zig`(1911 行)、12 个 compile_errors/async 测试、9 个 safety 测试 |

## 3. 认知修正记录

| 之前的认知 | 实证结果 | 原因 |
|---|---|---|
| "stage2 从未有 async 任何痕迹" | **错误**：0.10.1–0.14.1 语法层完整保留 | 探索时抓错路径（`src/Ast.zig` 404 → 误判为 0）；0.10.1 起编译器库在 `lib/std/zig/` |
| "0.11.0 移除 async 有独立 diff 可挖" | **错误**：async 随 C++ stage1 整体删除，无独立 diff；语义从未在 stage2 实现过 | 未查 release notes 原文 |
| "0.14.1 有完整 async 实现" | **修正**：只有完整**语法层**；语义层是报错；1911 行测试全部 SkipZigTest | 仅凭测试文件存在性推断 |

## 4. 对项目方案的影响

1. **语法层移植源 = 0.14.1**：tokenizer/Parse/Ast/AstGen/Zir 的 async 部分是纯 Zig、
   与 0.15.2 同架构（中间只隔 0.15.0 的一次删除）。**0.14.1 ↔ 0.15.2 的语法文件 diff
   提取 async 部分 = 现成的语法层移植清单**（这是真正有价值的 diff，替代原计划的 0.10.1↔0.11.0）。
   PR #24362 的删除清单可作对照验证。
2. **语义层自研不变**：stage2 从未有 async 语义实现可挖；帧构建 + AIR 状态机 lowering
   按 `docs/design.md` 从零实现，图纸 = stage1 四件套（ref/zig-0.10.1/）+ GCC。
3. **语义挂点**：0.15.2 `Sema.zig:2478` 的"未实现"报错 + `:26258` 的 async 修饰符检查
   是语义层接入的天然位置（语法层恢复后，这两处报错改为真实实现）。
4. **时间线注意**：0.15.2 是稳定分支（2025-10-11 tag），PR #24362 在 master（0.16-dev），
   两者是并行线；0.15.2 的语法层删除发生在 0.15.0，与 PR #24362 无关。

## 5. 探索命令附录（可复现）

```bash
# 文件内容（不计 API 配额）
curl -sL "https://raw.githubusercontent.com/ziglang/zig/<tag>/<path>" | grep -n "async"

# tag 日期 / PR 详情 / PR 文件清单
curl -s -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/ziglang/zig/git/tags/<tag>"
curl -s -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/ziglang/zig/pulls/24362"
curl -s -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/ziglang/zig/pulls/24362/files?per_page=100"

# 关键路径（0.10.1 起编译器库在 lib/std/zig/，勿用 src/）
# lib/std/zig/{Ast.zig,AstGen.zig,Parse.zig,Zir.zig,tokenizer.zig}
# src/{Sema.zig,InternPool.zig,codegen/llvm.zig}
# test/behavior/async_fn.zig、test/cases/compile_errors/async/
```
