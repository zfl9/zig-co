# z-pass 语法层实施记录（2026-09-03 夜）

> 分支 z-pass · commit `06a1ed3bd`（语法层，已 build 验证）
> 上游 0.15.2 纯净起点；本步只做 源码→ZIR，Sema 遇 z 原语优雅拒绝

## 改动（9 文件，+259/-11）

| 文件 | 内容 |
|---|---|
| tokenizer.zig | `keyword_z_fn` / `keyword_z_call`（map/enum/lexeme） |
| Parse.zig | 容器成员×2 + parseFnProto（与 fn 共节点）+ 类型位 fn 表达式 + parsePrimaryExpr 内 z_call 前缀（操作数=parseCurlySuffixExpr，优先级正确） |
| Ast.zig | 新节点 `.@"z_call"`（单节点包裹，复 nosuspend 模板：firstToken/lastToken/Render 全覆盖） |
| Render.zig | 前缀组自动还原 `z_call `（fmt 往返已验） |
| BuiltinFn.zig | `@yield/@task`(0参) `@resume/@cancel`(2参) `@spawn`(3参，maybe-error) |
| Zir.zig | 6 独立 tag + `FuncFancy.Bits.is_z_fn` + `ZSpawn{allocator,callee,args}` + data_tags/isNoReturn/isAlwaysVoid/findTrackableBody 全覆盖 |
| AstGen.zig | is_z_fn 贯穿（decl 检测/test 与 fn 类型 false，强制 func_fancy）+ callExpr `direct_tag` 参数 + zCallExpr（内层须普通调用）+ builtinCall 5 标记发射 + lvalue/addEnsureResult/3 查询函数/RlAnnotate |
| Sema.zig | `zirZTodo` 6 桩（`z feature '...' is not implemented yet`，有源码定位） |
| print_zir.zig | 6 打印（含 writeZSpawn） |

## 关键决策/教训

1. **z_fn 零新 Ast 节点**：main_token 保留原关键字，Render/AstGen/Sema 以
   `tokenTag(main_token)==.keyword_z_fn` 识别。plain `.func` 无 bits 位 →
   z_fn 强制走 `.func_fancy`。
2. **z_call 复用 Call 载荷**：ZIR `.@"z_call"` payload 即 `Inst.Call`
  （modifier 恒 auto）；Ast 包裹节点（非调用/方法语法 AstGen 拒）。
3. **Tag 从 enum(u8) 拓宽到 u16**：上游已用 251/256，6 标记需 257 槽。
   无 u8 假设/尺寸断言，一行改动。port 备注：上游若自行拓宽可回退。
4. **关键字转义**：`resume` 与 `z_call` 本身是关键字，枚举引用须
   `.@"resume"` / `.@"z_call"`（上游 `@"export"` 同例）。教训：加关键字后，
   同名标识符引用处全须转义，build（zig2→stage3 两阶段）会逐一批露：
   本步共经历 5 轮报错（}; 误删 / resume 未转义 / u8 溢出 /
   7 处穷举 switch / z_call 未转义），全由编译器指路补齐。
5. **穷举 switch 清单**（加新 tag/节点时必扫）：
   Zir：isNoReturn/isAlwaysVoid/data_tags/findTrackableBody(+Inner)；
   AstGen：expr/lval/addEnsureResult/nodeMayEvalToError/nodeImpliesMoreThanOnePossibleValue/nodeImpliesComptimeOnly/builtinCall/RlAnnotate builtin；
   ZonGen；print_zir；Sema 主分发。

## 验证（stage3 `0.15.2+ztask.06a1ed3bd`）

- [x] `build.sh` 全量成功（zig2→stage3 两阶段）
- [x] 普通程序编译运行正常；`zig fmt --check` 跑 lib/std/zig+Ast+Sema+print_zir 零 diff
- [x] `zig fmt` 对 z_fn/z_call 样本往返保持关键字
- [x] z_fn 无原语函数体正常编译运行（result=42）
- [x] 6 桩逐个优雅报错（有行列定位，零崩溃）

## 下一步（Sema 标记发射）

- 新增 AIR 标记 tag（z_yield/z_call/z_spawn/z_resume/z_cancel/z_task，
  注意 AIR Inst.Tag 是否也有 u8 槽位问题——先查！）
- Sema：6 ZIR→AIR 标记发射替换 zirZTodo；z_fn 分类检查
  （compositor/leaf/空；z_call callee 须 z_fn；@spawn 目标返回==ResultType）；
  合成 `@Task()` 类型（{meta,canceling,state}，零 frame 感知）
- 然后 z_lower pass 骨架（PerThread.analyzeFnBodyInner 尾部挂载）
