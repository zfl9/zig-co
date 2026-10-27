# Zig async/await 历史演进考古报告

> 调查方法：按版本 tag 抓取 zig_llvm.cpp / codegen.cpp / parser.cpp / langref / release-notes，
> 统计 `llvm.coro*`（LLVM 协程 intrinsic）与 `resume_index`（自研状态机）的出现情况。

## 结论：Zig 两条路线都亲自走过，最终选择了自研

| 阶段 | 版本 | 实现机制 | 证据 |
|---|---|---|---|
| 引入期 | **0.3.0**（2018-09） | **LLVM coro**（switched ABI） | codegen: llvm.coro=12 处, resume_index=0 |
| 稳定期 | **0.4.0**（2019-04） | **LLVM coro**（全套 C++20 协议） | 12 个 coro intrinsic 全用 + `addCoroutinePassesToExtensionPoints` |
| **重写** | **0.5.0**（2019-09） | **自研状态机** | llvm.coro=0, resume_index=9；release notes: "Async Functions redesigned" |
| 事件循环期 | 0.6.0（2020-04） | 自研 | std/event/: batch/channel/future/group/loop/lock...（epoll/kqueue/io_uring） |
| 长期维护 | 0.6.0–0.10.1 | 自研 | resume_index 机制贯穿；0.10.1 源码在 src/stage1/ |
| 移除 | **0.11.0**（2023-08） | — | C++ stage1 **整体删除**（release notes: "the C++ implementation of Zig was deleted"），async 语义随 stage1 消失，无独立 diff |
| 语法层存续 | **0.10.1–0.14.1** | 语法全链路保留 | stage2 的 lib/std/zig 中 Ast(22–23处)/AstGen(25处)/Parse(5处) 的 async 节点；Sema 报错 "async has not been implemented in the self-hosted compiler yet"（0.11.0:2242→0.14.1:2432）；行为测试 1911 行全 SkipZigTest |
| 语法层删除 | **0.15.0**（2025） | — | Ast/AstGen/Parse/tokenizer 的 async 归零；Sema 报错残留至 0.15.2（:2478） |
| 残留清除 | **0.16-dev** PR #24362（2025-07-08） | — | 删除 async/await 关键字 token、@frameSize、Sema 报错、旧测试文件 |

> ★ 2026-08 用 GitHub API 实证，详见 `docs/discussions/2026-08-13-history-verification.md`。

## 0.4.0（LLVM coro 时代）用的 intrinsic 清单

```
llvm.coro.alloc / begin / destroy / end / frame / free / id /
promise / resume / save / size.i / suspend        ← 共 12 个
```

——**正是我们 01–04 原型研究的那套 switched ABI + C++20 式 alloc/free/promise 协议**。
也就是说：我们的 LLVM 原型无意中重走了 Zig 0.4.0 的老路（连协议细节都一样）。

### 0.4.0 的帧模型：不透明句柄 + 堆分配（证据）

1. **帧不是值类型**：ir.cpp / analyze.cpp 中 `@Frame`/`@frame` 出现 0 次；
   帧是完全不透明的句柄（`entry_promise` 类型 = 帧指针）。
2. **默认堆分配**：async fn 有隐藏的 allocator 参数
   （`get_async_allocator_arg_index`：err_ret_stack, allocator_ptr, err_code, args...），
   帧经 `__zig_coro_alloc_helper`（调 allocator + coro.size）分配；
   **分配失败 → 存错误码、返回 null 句柄**（`ir_render_coro_alloc_fail`）。
3. 另有 `new_stack` 自定义 buffer 路径：从用户 slice 尾部对齐取地址放帧，
   大小检查发射符号比较 `given_len >= coro.size()`（pass 后折叠），
   **前端自始至终不需要帧大小的数值**。

### 关键结论：comptime 帧大小需求从未与 LLVM coro 共存过

- 0.3/0.4：帧不透明 → **不需要编译期大小** → 无 sema/codegen 循环依赖 →
   LLVM coro 可用（需求不存在，问题被绕开，不是被解决）；
- 0.5.0 重写：引入 `@Frame`/`@frame`（值类型帧、comptime 大小、用户可控布局、
   awaiter 字段暴露）→ 与 LLVM coro 根本冲突（帧布局是 pass 私有的、
   大小 sema 阶段不可得）→ **Zig 选择重写状态机，不做回读 hack**。
- 即：coro.size 回读这个循环依赖，Zig 历史上从未解决过——它直接抛弃了产生它的路线。

## 0.5.0 重写为自研的机制（延续到 0.10.1）

- 每个 async fn = 一个 LLVM 函数 + 入口 `switch (frame.resume_index)` 分发器
- 挂起 = 分配新 index、建 resume 块、加入 switch case、存 index、`ret void`
- await = 原子 xchg 帧指针进目标帧的 awaiter 字段（0=挂起/全1=已完成/其他=panic BadAwait）
- 完成 = resume_index 置全1 + 尾调用级联 resume(awaiter)
- 帧 = `{ fn_ptr, resume_index, awaiter, 结果槽, err_trace, locals_struct }`（Zig 自建）
- 帧大小 = **函数机器码前缀字（prefix data）**，编译期常量，`gen_frame_size` 直接读取
  → 完全没有 coro.size 回读问题

## 为什么放弃 LLVM coro？（推断，供路线决策参考）

1. **帧布局必须前端可控**：`anyframe` 类型擦除、`@Frame` 暴露字段（awaiter 等）需要
   自定义帧结构，而 LLVM coro 的帧布局是 pass 私有的；
2. **帧大小必须 comptime 可知**：值类型帧要求编译期大小，LLVM 路线需要回读 hack；
3. **alloc/free 协议是负担**：coro.alloc/promise 协议为 C++20 堆分配设计，与
   "帧=值、调用者控制存储" 的语义冲突；
4. **事件循环需要细粒度控制**：0.6.0 的 suspend 块/回调唤醒需要 save 之外的语义
   （原子 awaiter 协议），LLVM coro 的 pass 行为不可控。

## 0.11.0 官方表态（langref 原文）

- "Async functions are being temporarily regressed and will be re-introduced."
- 路线图条目："**The overhead of Async Functions becomes equivalent to function call overhead.**"

——这正是我们项目的目标（零分配、接近函数调用开销）。

## 对我们的意义

1. **路线决策有了最强证据**：Zig 亲手走过 LLVM coro 路线（0.3–0.4）后**主动放弃**，
   转向自研状态机并维护了 4 年多。若重新引入，自研路线是有先例验证的"正确形态"。
2. **我们的 01–06 原型 = 0.4.0 路线的现代复刻**，价值在于：确认了 LLVM coro 路线
   依然可行（作为备选/对照），并验证了目标语义（零分配、awaiter 链、帧嵌套）。
3. **stage1 源码（0.10.1，src/stage1/）= 自研路线的完整图纸**：ir.cpp 的 spill
   决策、analyze.cpp 的帧构建、codegen.cpp 的挂起/await/恢复渲染。
4. 移植源：0.5.0 重写 diff（0.4.0→0.5.0）+ 0.10.1 stage1 最终形态（**语义图纸**）；
   ~~0.11.0 移除 diff~~（已实证无意义）；+ **0.14.1 语法层**（语法移植源，同架构、只隔一次删除）。
