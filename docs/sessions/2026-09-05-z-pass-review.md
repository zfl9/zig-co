# z_hidden_param_count = 3 审计记录

**日期**: 2026-09-05
**基线**: `4f9203a4(纯上游 0.15.2)` → `HEAD ae798f68`
**主题**: actor ABI `task/frame/result` 三隐参的魔法数 vs 常量化

## 背景
`z_fn` 声明 `z_fn f(user..., task, frame, result) ActorRet`，`Sema` 全量 `user+N` 存 `InternPool.FuncType` 供类型/泛型校验，`LLVM` 收窄仅 `task/frame/result` 真进寄存器，`user` 首调 `store→frame`，`resume` 全 `frame load` 零冗余。前后分层两全其美已在 `docs/sessions/2026-09-04-zpass-abi.md` 定案。

## 现状行级审计

| 文件 | 行号 | 形态 | 评价 |
|---|---|---|---|
| `lib/std/zig/AstGen.zig:85` | `const z_hidden_param_count:u8=3` | 文件级常量，`for(0..count)` 与 `i==count-1` 判 `?*anyopaque` | ✅ 优雅，已抽出 |
| `lib/std/zig/AstGen.zig:4420` | `for ... z_hidden_param_count` | 复用常量合成 `ptr_type` | ✅ |
| `src/Sema.zig:7526` | `const z_hidden_param_count:u8=3` | 文件级常量，与 `AstGen` 同名同步 | ✅ 优雅 |
| `src/Sema.zig:7182,7183,7186,7200,7221,7260,7267,7268,7271,7277` | `pre_n - z_hidden_param_count` / `args_len+z_hidden` / `trailing_undefs=z_hidden` | 全用常量，`arity` 校验与 `undef` 回填一致 | ✅ |
| `src/z_lower.zig:158` | `n_users = n_args - 3` | 魔法数 | ⚠️ 待抽 |
| `src/z_lower.zig:937,1176` | `user_args = ic_args[0..nargs-3]` | 魔法数，`L2a` 两处 `expandSpawnOne/zCall` 同 | ⚠️ 待抽 |
| `src/codegen/llvm.zig:2639` | `z_start = len -3` | 魔法数，`lowerTypeFn` 收窄 | ⚠️ 待抽 |
| `src/codegen/llvm.zig:9657` | `is_user_arg = ordinal < total-3` | 魔法数，`airArg undef` | ⚠️ 待抽 |
| `src/codegen/llvm.zig:12775` | `z_skip = len -3` | 魔法数，`ParamTypeIterator` | ⚠️ 待抽 |

## 结论
`AstGen/Sema` 已正确常量化，`z_lower` 与 `LLVM` 3处仍为 `-3` 魔法数，功能正确但可维护性欠缺。

## 建议
统抽为共享常量（如 `src/z_hidden.zig` 或 `InternPool` 关联常量），`z_lower` 与 `codegen/llvm` 改引用，避免未来 `3→N` 改动遗漏。`Sema/AstGen` 现行双常量可收敛至同一源。

## 结构位魔法数（2026-09-05 追加）

| 位点 | 文件:行 | 魔法 | 依赖 | 建议 |
|---|---|---|---|---|
| `Task.state` | `z_lower:426,1014,1325` `field_index=2` `1317 field_index=1` | `2=state` `1=canceling` 硬序 | `ztask.Task{meta:0,canceling:1,state:2}` | 按名 `structFieldIndex` 或抽 `ZTaskLayout` 常量 |
| `Frame.pc` | `z_lower:338,1351 field_index=0` `1361 1+ui` | `0=pc` | `tuple{pc,params,spill}` 首位 | 抽 `Frame.pc=0` |
| `ActorRet` | `z_lower:213 fieldIndex 0/1` | `0=yielded 1=done` | `enum{ yielded,done}` 序 | 按名或抽常量 |
| `State tag` | `z_lower:995,1289 tag fieldIndex 1/3` | `1=yielded 3=done` | `union{running:0,yielded:1,resuming:2,done:3,canceled:4}` 序 | 按 `Tag` 名查 |

> `hidden 3` 外，此四类为 `port` 不友好硬编码，改 `ztask.zig` 字段序即崩，建议同 `hidden 3` 统抽。

## 备忘
本次为 `4f9203→HEAD` 除 `z_lower` 外逐文件行级 `review` 的子项记录，关联会话 `2026-09-05`。

* `2026-09-05` 更名：`z-hidden-abi-review.md` → `z-pass-review.md`（涵盖全量）
