# z-pass Sema 标记发射实施记录（2026-09-03 夜）

> 分支 z-pass · commit 待填（Sema 标记发射，已 build-fast 验证）
> 前置：语法层 `06a1ed3b`；本步 ZIR→AIR，Sema 只做标记+检查，零 lowering

## 改动（约 20 文件）

| 层 | 内容 |
|---|---|
| AstGen | `z_fn_stack` 函数嵌套栈（fnDeclInner 压栈/弹栈，嵌套隔离）；误用拒绝（@yield/z_call/`@task` 在非 z_fn 内）；分类检查（混用/空，单词法扫描）；fn 类型位透传；extern/inline/export/显式 callconv 拒绝；`@Task` 发射 `z_task_ty` |
| ZIR | +`z_task_ty`（7 tags，共 258）；isNoReturn/isAlwaysVoid（resume/cancel=true） |
| AIR | 6 标记 tag（212→218）：`z_call` 复 Call 载荷；`z_spawn` 用 ty_pl+`ZSpawn{allocator,call}`；`z_resume/z_cancel` 用 ty_pl+Bin；`z_yield/z_task` 用 ty_op；`z_task_ty` 从不落盘 |
| InternPool | FuncType key +`is_z_fn`（key/eql/hash/TypeFunction.flags/正反转换/IES 双路径/泛型实例双路径透传，镜像 is_noinline 共 11 点） |
| Type | `isZFn` reader |
| Sema | funcCommon 透传；`CallOperation.@"z_call"`（复用实参解析/泛型推导/错误集/错误踪迹）；plain-call-to-z_fn 拒绝；`zirZCall`；6 handlers + `@Task` 合成（`getZTaskInfo`）；comptime 守卫 |
| 下游 | Liveness×3（categorize/analyze/Verify，防御性正确）/print（含 writeZSpawn）/Legalize 透传/types_resolved/typeOfIndex/mustLower；LLVM `todo()` 干净报错；其余后端 unreachable 桩（只支持 LLVM） |
| std | 新 `lib/std/ztask.zig`（`Task(Meta,ResultType,ResumeArg)` 模板，spec §2 形态）；`std.zig` 暴露 `ztask` |

## 关键设计（与用户确认/待确认）

1. **`@spawn` = marker + 内层 `.z_call`**：Sema 同步 `analyzeCall(.@"z_call")` 作首调
   （泛型具现/实参 coerce/函数体排队全免费），marker 只链 `{allocator, inner_call}`。
   内层 call 指令由区间扫描定位（void 坍缩时返回值不可靠，恒落盘；取最后一条）。
2. **`@Task()` 经 `std.ztask.Task` 泛型具现**：不手搓 InternPool（版式/field 访问全复用）。
   root `ztask_meta` 经 `doImport("root")` 查找；缺省 meta=void、ResultType/ResumeArg=void；
   `@spawn` 返回 `anyerror!*@Task()`（推导错误集后续精化 TODO）。
3. **`is_z_fn` 进 FuncType key**：`z_fn(T)R` 与 `fn(T)R` 是不同类型（指针层面防 ABI 混调）；
   泛型具现/IES 两路径已透传。分类检查放 AstGen（单词法扫描，具现不重复）。
4. **拒绝清单**（全干净报错+定位）：混用/空 z_fn；@yield/z_call/`@task` 在非 z_fn；
   plain-call-to-z_fn；comptime 内 6 标记；extern/inline/export/显式 callconv z_fn；
   `@spawn` 非 z_fn/返回≠ResultType/非 tuple；resume/cancel 非 `*@Task()`。
5. **与上游一致的验证**：匿名 struct 字面量 post-hoc 不 coerce（`const tmp=.{...}; f(tmp)`
   上游同样拒绝，用户写 `@as`，行为一致）。
6. **pass 前置不变量**：pass 跑在 Liveness/Legalize/后端之前，必须无条件展开全部标记
   （mustLower=false 的标记后端可能跳过，但 pass 恒见原文）。

## 验证（stage3 `0.15.2+ztask.a14e7f68e`）

- [x] `build-fast.sh` 增量成功（zig2→stage3）
- [x] 普通程序回归；`fmt --check` 全库干净
- [x] `--verbose-air` 6 标记全亮：`z_call(fn,args)`/`z_spawn(alloc,%call)`/
      `z_yield(ResumeArg)`/`z_resume/z_cancel(void,t,arg)`/`z_task(*Task)`；
      `Task(void,void,void)` 与自定义 `(meta,u32,ResumeArg)` 合成皆对
- [x] 泛型 `@spawn` 双实例 Sema 全过；`*@Task()` 标注 + `switch(t.state)` 五分支全过
- [x] 拒绝清单逐条验证（定位精确）；LLVM 泄漏为干净 `TODO z_* (z_lower NYI)`

## 追补（2026-09-03 深夜：用户评审意见落实）

1. **为什么 `@Task()` 经 `std.ztask.Task` 具现**：备选是手搓 InternPool
   （struct/union/enum 三件套的 key/eql/hash + 版式 + field 访问，数百行 +
   版式指纹风险）；具现复用泛型实例化/版式计算/字段访问全部现成机制
   （约 30 行 + 1 个 std 文件）。Task 形态改版只改 std 文件，不碰编译器。
2. **`@spawn` 返回改 `Allocator.Error!*@Task()`**：显式单错误集
   `error{OutOfMemory}`（结构化 intern，与 `std.mem.Allocator.Error` 同一类型），
   无需推导。已验证：`error.OutOfMemory` 分支通过，`error.Foo` 被拒。
3. **禁 z_fn 指针**（actor 身份须静态已知，函数指针无意义）：
   - `&zfn` → `decl_ref` 直达 nav（不走 zirRef），在 `zirDeclRef` 拦截；
   - 隐式衰变/赋值/传参 → `coerceExtra` 顶部总闸（单侧 z_fn 即拒）；
   - `Type.isZFn` 补 tag 检查（原实现对非 fn 读错 union 字段）；
   - 两侧同为 z_fn 走下游既有逻辑（IES/泛型实例流不受影响）；
   - 取值别名（`const a = leaf; z_call a()`）不受影响，已验证。
   - 已知限制：`?z_fn`/`!z_fn` 包装赋值暂拒（干净报错，v1 不支持可空 actor 槽）。
4. **`@resume(t, .{...})` 字面量支持**：机制同 `@as`——AstGen 以目标类型为 rl
   分析实参。新 ZIR 标记 `z_resume_arg_ty`（Sema 返回 ResumeArg 类型值，
   comptime 放行），resume/cancel 实参 `rl.ty` 分析，struct 字面量直按
   ResumeArg 成形，无需 `@as`。

## 下一步（z_lower pass 骨架）

- 新文件 `src/z_pass.zig`（暂名）：挂 `PerThread.analyzeFnBodyInner` 尾；
  输入单态 AIR + marker，输出改写后 AIR
- 首批：marker 扫描 + 函数分类（yield/call/task 标记 ⟺ z_fn）+ `@Task` 版式读取；
  先做最小可运行闭环（单 leaf：alloc→actor 直调→yield/todo），再 compositor
- tests 逐批复活（先 Sema 全过的一批：basic/params/locals 简单类）
