# ztask 语义缺口分析(2026-08)

状态:计算 goto 重构完成,10/10 测试全绿(min1/3/5/9/11/16/21/24/26/n2)。

## ztask 核心语义 vs 我们现状

| ztask 语义 | 我们现状 | 状态 |
|---|---|---|
| z_spawn(new + start(), 执行到首个挂起) | z_spawn ✓ | 完成 |
| z_yield(保存恢复点+挂起, label 恢复) | @yield ✓ | 完成 |
| z_call(构造子任务+等待+结果) | z_call ✓(children union 槽复用) | 完成 |
| z_return(结果槽) | return ✓ | 完成 |
| 计算 goto 入口(z_begin/z_resume_point) | 入口 indirect_jump ✓ | 完成 |
| 恢复点相对偏移(u32 帧槽) | 绝对地址(usize) | 优化项 |
| defer 语义(挂起不触发 defer) | ✓ 已实测 | 完成 |
| **恢复携带事件(WAITER/TIMER/CANCEL/_START)** | @yield 返回 void、@resume 无事件 | 🔴 P0 |
| **z_event()/z_event_ctx()(事件查询)** | 无 | 🔴 P0(事件系统一部分) |
| **取消(cancel + z_call 取消传播)** | 帧有 canceled 槽,无语义 | 🟡 P1 |
| **@task()(当前任务指针, ztask 的 z_current)** | 无(内部有帧指针) | 🟡 P1 |
| **z_ignore_result(z_call 忽略结果)** | z_call 结果绑定?需验证 | 🟡 P1 |
| 块内挂起(if/loop/switch 内) | 计算 goto 支持,无测试 | 🟡 P1(补测试) |
| 变量按需 spill(跨挂起自动帧槽) | 显式类型全提升 | 🟡 P1(release 必做) |
| z_timer_arm/disarm/restart | 无 | 🟢 P2(依赖事件) |
| z_waiter(等待队列) | 无 | 🟢 P2(依赖事件) |
| 头部/类型擦除(vtable, 用户侧) | 设计定案,未实现 | 🟢 P3 |

## P0:事件系统(ztask 的灵魂)

设计(Q3/Q10 定案):
- root 模块 `pub const task_options: std.builtin.TaskOptions = .{ .event_ty = MyEvent }`
  (类似 std_options;全局统一事件类型 T)
- `@yield()` 返回 T(挂起后恢复时读帧.event 槽)
- `@resume(rt, event)` 传事件(存帧.event 槽 → 推进)
- 无 task_options/无 event_ty:@yield 返回 void、@resume 单参(兼容现有测试)
- 帧类型加 `event` 字段(有事件时)

实现要点:
1. std.builtin.TaskOptions 定义(fork 的 lib/std/std/builtin.zig, 编译器
   与 std 共享的契约类型——编译器直接 import, 免按形状识别)
2. Sema 懒读 root 模块 task_options decl(Zcu 级缓存)
3. synthesizeZFnFrameType 加 event 字段
4. zirSuspendBlock:@yield 的返回值 = l_k 后 load(帧.event)
   (挂起动作跳 exit 不落入;恢复后 load 新事件)
5. zirZResume:可选事件参数 store 帧.event
6. 测试 min27(事件往返)

## P1 候选(按价值排序)
- 取消:@cancel(rt) 置帧.canceled + CANCEL 事件;z_call 恢复后检查取消并传播
  (ztask: z_call 宏末尾 `if (is_canceled()) z__do_return()`)
- @task():返回当前帧指针(builtin,零成本——帧指针已有)
- 块内挂起测试(if/else/loop/switch 内 @yield/z_call)
- 变量按需 spill(预扫描 alloc 与挂起点相对位置;难点指针逃逸)

## 进展更新(2026-08-16)
- ✅ G6 块内挂起:if/switch/loop 内 @yield/z_call 全支持(计算 goto 天然
  支持;修了挂起动作跨分支 def/use 的 Liveness 残余、analyzeRet 分支内
  派生、分支内 label 不重置)——min27/28/29/30
- ✅ @zSelf()(ztask 的 z_current):返回当前 z_fn 帧指针,帧字段用户可
  访问(index/canceled/...)——min31
- ✅ @cancel(frame)(协作式取消):置 canceled 标志,任务自行观察——
  min32
- 🔜 P0 事件系统:方案已定(见上)——ZIR 变更(@resume 双参)+ task_options
  解析 + 帧 event 槽 + @yield 返回 T
- 🔜 z_call 恢复后的取消传播(ztask: `if (is_canceled()) return`)——
  依赖事件系统或独立实现

## defer × z_call 交错验证(2026-08-16)
- ✅ min36:defer 注册在 return 路径编译期展开(逆序 d3 d2 d1);挂起(跳
  lexit)绕过 defer(挂起期间不执行);resume 后最终 return 执行全部。
  双后端(x86_64/LLVM)输出一致:`d3 d2 d1 t:011`
- ⚠️ **const z_call 结果跨挂起 = 编译器 abort**(dead-track)——与 defer
  无关(纯 const 跨挂起同样崩)。var(显式类型 → 帧槽)跨挂起安全。
  → 属"变量按需 spill"(P1)核心场景:const 结果跨挂起需自动帧槽提升
  或诊断报错(当前 CodeGen dead-track abort 保留为调试锚点)
