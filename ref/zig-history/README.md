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
| 移除 | **0.11.0**（2023-08） | — | langref: "temporarily regressed and will be re-introduced" |

## 0.4.0（LLVM coro 时代）用的 intrinsic 清单

```
llvm.coro.alloc / begin / destroy / end / frame / free / id /
promise / resume / save / size.i / suspend        ← 共 12 个
```

——**正是我们 01–04 原型研究的那套 switched ABI + C++20 式 alloc/free/promise 协议**。
也就是说：我们的 LLVM 原型无意中重走了 Zig 0.4.0 的老路（连协议细节都一样）。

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
4. 移植清单：0.5.0 重写 diff（0.4.0→0.5.0）+ 0.11.0 移除 diff + 0.10.1 最终形态。
