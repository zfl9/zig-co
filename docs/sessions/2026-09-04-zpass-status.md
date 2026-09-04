# z-pass 实施状态（2026-09-04，可恢复点，commit 76add2dc）

> 目标：下一步 leaf 改写。本文件是压缩后恢复上下文的唯一入口。

## 分支/基线
- 分支 `z-pass`（已 push，`76add2dc`）；`work/zig-src` = 纯上游 0.15.2 + z 改动。
- 构建：`./work/build-fast.sh`（增量）；`./zig` = stage3。
- 探针：`tests-probe/zpass/`（16 文件，git 跟踪；`work/tmp/` 是草稿纸，2h GC）。

## 已完成三层
1. **Sema 标记发射**（`254f4b7b`）：AIR 7 标记（z_call/z_spawn/z_yield/z_resume/z_cancel/z_task/z_task_ty）
   ＋FuncType `is_z_fn` 位＋AstGen 栈分类＋`@Task()` 经 `std.ztask.Task` 具现。
2. **z_lower 骨架**（`f2380ed5`）：`src/z_lower.zig`＋hook（`analyzeFnBodyInner` 尾）
   ＋`Zcu.z_lower_fns` map（comp.mutex），零行为改动。
3. **签名链/显式 2-enum return**（`76add2dc`，7 项全部落地）：
   - `std.ztask.ActorRet = enum{yielded, done}`；FuncType 返回 = ActorRet；
     用户 R 进 `Zcu.z_fn_user_ret_types`（func/owner_nav 双 key＋实例回退链
     func→owner_nav→generic_owner.owner_nav；坑：实例 owner_nav ≠ 模板 decl owner_nav）。
   - 隐藏参数（AstGen 尾部，`z_hidden_param_count=3`，task/frame/result，
     `*anyopaque/*anyopaque/?*anyopaque`）；z_call/spawn 补 undef；
     `zirCall` 的 isZFn 检查在 arity 前；IES z_fn 暂拒（clean error，blueprint 步骤 6 再做）。
   - z_call 新 shape：内层 actor `.call`（analyzeCall 后切出 block 流）＋
     外层 R 型 marker（ty_pl/Call{args_len}，无操作数）。
     Liveness/Verify/types_resolved/print 已按新载荷改组。
   - `CallOperation.z_call` = 纯豁免标记（emit 恒 `.call`）。
   - spawn：marker 类型（=R）vs ResultType 检查；错误集 `Allocator.Error!*@Task()`。

## 语义定案（用户澄清，必读）
- actor 只返回 2 值；canceled 不经 actor 返回：`@cancel` = canceling=true＋resume 路径，
  leaf 自检收尾后照常 `return .done`；`.done`＋canceling 置位时不写 result 直接上浮；
  `.canceled` 只在 root 边界翻译。task.state 只留驱动语义。
- z_call 展开伪码（用户原稿，实施时照抄）：
  `frame.children.c{i}=.init(); var result: T=undefined; label: switch(callee(@task(),&frame.children.c{i},&result))`
  `.yielded → 存 pc 上浮` / `.done → 若 canceling 则不写 result 直接 .done 上浮`；
  result 跨挂起即普通 spill。

## 验证基线（全绿，改动后必跑）
- 5 pass-through → `TODO (LLVM): z_call marker reached codegen`：
  litresume / genspawn / taskanno / custommeta / arityok。
- 11 拒绝（消息即断言）：mix / empty / plaincall / fnptr / fnptr2 / ct2 / ext / inl / arity / arity2 / genrule。
- AIR 证据：leaf = `3 arg + z_yield + ret`；comp/main = `z_call(R, args_len=3)`；
  main 另有 z_spawn / z_resume / z_cancel。
- 后端瘦身（2026-09-04，详见 `2026-09-04-zpass-slim-backend.md`）：
  stage3 = `dev=llvm_only`（346MB/-32%，-fno-llvm 静默忽略，-ofmt=c 明确 panic）；
  探针基线不变（16/16 重验通过）。

## 下一步：pass 侧 leaf 改写（未开始）
- 入口：`z_lower.lowerFnBody`（已有 hook＋sema 存活）。
- 内容：frame 类型合成（index＋spill 槽）→入口 dispatch→yield 点（存 pc＋`ret .done/.yielded`）
  →done 路径（result-store＋state＋原 ret 改写）→单 leaf 可运行闭环；再 compositor。
- 待定细节（实施时定）：frame 具体版式、pc 形态（label/index）、result 槽位置、
  `.yielded`/`.done` 枚举字面量发射 API、`@task()`→task 形参映射。

## 关键文件行号（实施时入口）
- `src/Sema.zig`：funcCommon（z_user_ret）／zirZCall／zirZSpawn／zGetActorRetTy／
  zRecordUserRetTy／zCalleeUserRetTy／analyzeCall（operation 豁免）。
- `src/Zcu/PerThread.zig`：analyzeFnBodyInner（fn_ret_ty 改写＋hook）。
- `src/Air.zig`：7 标记＋ZSpawn＋typeOfIndex(z_call→ty_pl.ty)。
- `lib/std/ztask.zig`：Task＋ActorRet。`lib/std/zig/AstGen.zig`：隐藏参数＋栈。
