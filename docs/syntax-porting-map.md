# 语法层移植清单：0.14.1 → 0.15.2

> 日期：2026-08-13
> 数据来源：`work/zig-src` 中 `git diff 0.14.1 0.15.2`（两个 shallow tag，原生 diff）
> 背景：0.15.0 删除了 async/await 语法层，但 **suspend/resume/nosuspend 骨架完整保留**。
> 结论：语法层移植 = 恢复下表中的删除项（约 62 行，7 个文件），工程量很小。

## 1. 删除清单（反向移植清单）

| 文件 | 变更行 | 删除内容 | 0.15.2 现状 | 移植动作 |
|---|---|---|---|---|
| `lib/std/zig/tokenizer.zig` | 3 | `keyword_async`/`keyword_await` 关键字注册、Token.Id 成员、display 映射 | 无这两个关键字 | 恢复关键字 |
| `lib/std/zig/Parse.zig` | 5 | `keyword_await => .@"await"` 前缀表达式；`keyword_async PrimaryTypeExpr SuffixOp* FnCallArguments` → `.async_call(.one)(_comma)` 节点 | 无 async 解析 | 恢复解析分支 |
| `lib/std/zig/Ast.zig` | 23 | 节点 `.@"await"`、`.async_call`/`.async_call_one`（含 `_comma` 共 4 变体）；firstToken/lastToken 的 async token 偏移；`callFull`/`callOne` 分发；`Full.Call.async_token: ?TokenIndex` 字段 | 无这些节点 | 恢复节点与辅助函数 |
| `lib/std/zig/AstGen.zig` | 25 | astgen 对 4 个 async_call 节点的分支；`.@"await" => return awaitExpr(...)`；`awaitExpr` 函数整体 | 无 | 恢复分支 + awaitExpr（ZIR 生成待语义层定型） |
| `lib/std/zig/Zir.zig` | 3 | ZIR 指令 `.@"await"`、`.await_nosuspend`、`.builtin_async_call` | 无 | 恢复指令（或按新语义重定义） |
| `lib/std/zig/BuiltinFn.zig` | 3 | builtin `.async_call`（`@asyncCall`）、`.frame_size`（`@frameSize`） | 无 | 按需恢复（`@Frame`/`@frameSize` 是值类型帧的 comptime 入口） |
| `src/Sema.zig` | ~10 | `zirFrameSize`、`zirBuiltinAsyncCall`、CallModifier `.async_kw` 的检查分支（nosuspend/comptime 组合报错） | 报错残留（见 §3） | 语义层实现时替换 |

## 2. 保留的骨架（无需移植，直接可用）

- **Ast 节点**：`.@"suspend"`、`.@"resume"`、`.@"nosuspend"`（0.15.2 仍在，仅注释改为 "suspend expr" 等）
- **ZIR 指令**：`.suspend_block`（`pl_node`）、`.@"resume"`（`un_node`）——`Zir.zig:326/1048`
- **Sema 处理**：`zirSuspendBlock`（`Sema.zig:1177`）；调用修饰符 `.no_suspend`（`Sema.zig:7581/24335`）
- **nosuspend 块检查**：AstGen 中 `nosuspend_node`（0.15.2 已改为 Optional 型，语法层面存活）

## 3. 语义层挂点（自研实现入口）

0.15.2 `src/Sema.zig` 两处残留，语法层恢复后改为真实实现：

```zig
// Sema.zig:2478 —— async 的"未实现"总闸门
const msg = try sema.errMsg(src, "async has not been implemented in the self-hosted compiler yet", .{});

// Sema.zig:26258 —— async 调用约定的检查（0.14.1 为 .@"async"，0.15.2 已改名 .async）
.async => try sema.errNote(src_loc, msg, "async function cannot be extern", .{}),
```

## 4. 移植注意事项（0.14.1 → 0.15.2 的无关演进，需适配）

1. **Ast.Node.Index 可选化**：0.15.2 大量 `?Ast.Node.Index` → `Ast.Node.Index.Optional`，
   0.14.1 代码中 `!= 0` 判断要改为 `.unwrap()` 模式（AstGen 的 nosuspend/suspend 检查可见此模式）。
2. **CallModifier 改名**：0.14.1 `.async_kw` → 0.15.2 `.async`（枚举成员名变化）。
3. **ZIR 指令体例**：0.15.2 指令 tags 与 tag 类型（`pl_node`/`un_node`）有统一演进，恢复时对照相邻指令写法。

## 5. 验证资产（来自 0.14.1）

- `test/behavior/async_fn.zig`（1911 行，原全 SkipZigTest）——语义实现后取消 skip 即可作为行为测试
- `test/cases/compile_errors/async/*.zig`（12 个，原 backend=stage1 标记）——恢复语法后改造为 stage2 期望
- `test/cases/safety/*`（9 个 async 相关：double await、invalid resume 等）——awaiter 协议的安全断言测试

## 6. 与设计文档的关系

- 语法层恢复：本文档（机械恢复 0.14.1 代码 + 适配 0.15.2 演进）
- 语义层实现：`docs/design.md`（帧布局、切段、分发器、awaiter 链）+ stage1 图纸（ref/zig-0.10.1/）
- 历史实证：`docs/history-verification.md`
