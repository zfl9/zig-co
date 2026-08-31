# zig-co：为 zig 0.15.2 添加 ztask 语义（z_fn / @yield / z_call / @spawn）

目标是给 zig 0.15.2 添加 **ztask 风格的协作式并发原语**：`z_fn`（可挂起函数，值类型帧，零栈外分配；`@spawn` 时堆分配 `Task`）、`@yield`（挂起点，返回事件）、`z_call`（同栈嵌套调用，帧内联）、`@spawn`/`@resume`/`Task`（任务化与事件驱动），帧布局最小化（仅跨挂起点活值进帧）。非 async/await，非生成器。

## 关键结论（调研已闭环，2026-08 定型）

1. **LLVM 协程路线结构性出局**：switched ABI 的 `coro.size` 在 CoroSplit 后才是常量，与“帧 comptime 可知大小的值类型”存在 sema/codegen 循环依赖（C++20/Zig 0.4 因此只能运行时分配帧）；retcon 有静默堆回退陷阱。详见 `docs/discussions/2026-08-13-history-verification.md`。
2. **历史验证**：Zig 0.5–0.10 stage1 用自研状态机（resume_index 分发）生产验证 4 年；GCC 10–16 前端自建帧布局。**前端自建帧布局是行业收敛形态**。
3. **方案**：AIR 层自研状态机 lowering（帧=Sema 构建的普通 struct，切段+计算 goto 分发器），一份实现全后端共享，零 LLVM 版本耦合。详见 `docs/archive/2026-08-13-design.md`。
4. **执行模型**：嵌套执行权传递（ztask 思想 × 计算 goto）——`z_call` 子帧内嵌父帧、`@yield` 沿调用栈同步传播、`@resume` 从根正向重放（全直接调用，可内联）；无 awaiter 链、无原子协议、无级联唤醒。详见 `docs/archive/2026-08-13-execution-model.md`。
5. **语法层现状（GitHub API 实证）**：stage2 的 async 语法层（tokenizer/Parse/Ast/AstGen/Zir）0.10.1→0.14.1 保留，**0.15.0 删除，0.15.2 已无 async 语法**（Sema 残留报错至 `Sema.zig:2478`）→ 移植源 **0.14.1**（同架构，仅隔一次删除）；`suspend`/`anyframe`/`@frame`/`@Frame` 已前端移除并优雅拦截（`tests-fail/fail-async-*.zig`）。

## 目录结构

```
docs/
  README.md                ★ 文档索引（活/归档状态标注）
  progress.md              实施日志（全部坑 + 阶段成果，最权威）
  conventions.md           工作规范（强制纪律）
  build-guide.md           环境搭建与构建指南（cmake 全量 + build-fast 增量）
  discussions/             讨论/设计/实施记录（20 篇现行，按 YYYY-MM-DD-主题）
  sessions/                会话交接（12 篇，按 YYYY-MM-DD-时段-主题）
  archive/                 历史/完成态文档（5 篇纯历史）
  patches/                 补丁备份（E4/E5 等）
ref/
  zig-0.10.1/              stage1 自研 async 实现源码（codegen/ir/analyze）
  zig-history/             async 历史考古（0.3–0.4 LLVM coro / 0.5 起自研 / 0.11 移除）
  gcc/                     GCC 13/16 coroutines.cc（前端状态机 lowering 参考）
  llvm/                    01–06 号 LLVM IR 原型 + 官方协程文档（备选路线验证）
  rust/                    Rust 协程布局参考（coroutine_drop/layout，V66.5 快照守卫用）
work/
  build-fast.sh            单模式增量构建（LLVM，唯一）
  build.sh                 cmake 全量构建（首次/重建 zig2 用）
  run-all.sh               单矩阵测试（316/316，-j16 并行，关键字过滤）
  run-probe.sh             探针快速验证（开发用）
  zig-src/                 修改过的 zig 0.15.2 源码树（stage3 产物在其 build/ 下）
tests/                     语义化命名（302 篇）：basic-*/nested-*/locals-*/control-*/task-*/cancel-*/
                           zcall-*/promote-*/zfn-*/alloc-*/net-*/hello-z.zig 等（316 单矩阵）
tests-fail/                期望拒绝组（13 篇，含 fail-async-* 前端拦截）
tests-bug/                 在账铁证（0 在账，见 README）
tests-probe/               探针暂存（分拣后转正/删除）
zig -> work/zig-src/build/stage3/bin/zig（符号链接，日常主力）
```

## 原型验证结论（ref/llvm/proto/README.md）

01 零分配基本模型 / 02 帧大小回读（仅 LLVM 路线需要）/ 03 多挂起点+coro.save /
04 await 驱动循环 / 05 awaiter 链（Zig 0.9 风格）/ 06 子帧自动嵌套进父帧——
六项全部通过。注意：01–06 验证的是**备选路线（LLVM coro）**的可行性；
最终方案（自研 lowering）的图纸在 `ref/zig-0.10.1/` 和 `docs/archive/2026-08-13-design.md`。

## 下一步（2026-08-31 现状：316/316 单矩阵全绿，0 在账）

- [x] 拉取 zig 0.15.2 源码建 fork 工作区 + 0.14.1 源码（语法层移植源）
- [x] ~~挖 0.11.0 移除 async 的 diff~~ —— 已用 GitHub API 实证：无意义（0.11.0 是删除整个
      C++ 编译器，async 随 stage1 消失；stage2 语法层 0.10.1–0.14.1 一直保留、0.15.0 才删除）。
      替代：0.14.1↔0.15.2 语法文件 diff 提取 async 部分，见 docs/discussions/2026-08-13-history-verification.md
- [x] 阶段 1 步骤 1–2：语法层（tokenizer 四关键字 + 9 个 Ast tag + Parse/AstGen/ZIR）—— 2026-08-14 完成
- [x] 阶段 1 步骤 3：Sema（z_fn 帧机制 + 计算 goto + LLVM 后端 z 原语全绿，V86 后 LLVM 唯一后端，316/316）—— 2026-08-31 完成（见 docs/discussions/2026-08-31-backend-slim-v86.md）
- [x] 泛型/comptime z（R5 7 联动 + R5g anytype 双实例去重）—— 2026-08-31 收口（见 docs/discussions/2026-08-31-design-generic-comptime.md）

## 实施进度（2026-08-31）

语法层全链路 + Sema 计算 goto + LLVM 后端 z 原语 + 泛型/comptime 全绿；
`work/run-all.sh -j16` 单 LLVM 矩阵 **316/316**（302 tests + 13 tests-fail 期望拒绝 + 1 zfn-generic-anytype），0 在账。
【V86】自研后端已移除，LLVM 唯一机器码后端，C 后端仅 bootstrap（见 docs/discussions/2026-08-31-backend-slim-v86.md）。
详细进度与坑（46 个）见 `docs/progress.md`。

```zig
z_fn counter(limit: u32) void {   // z_fn：可挂起函数
    const ev = z_yield;            // z_yield：挂起点，返回事件
    _ = ev;
}
z_fn parent() void {
    const r = z_call child(42);    // z_call：嵌套一步式
}
pub fn main() void {
    const root = try @spawn(std.heap.page_allocator, counter, .{3}); // @spawn：堆分配根任务帧，返回 error{OutOfMemory}!*Task
    while (!root.done()) root.resume(.none);
}
```

语言差异：`resume`/`suspend`/`anyframe`/`@frame`/`@Frame` 已移除（前端优雅拦截，见 tests-fail/fail-async-*.zig），`nosuspend`/`@frameAddress` 保留。
完整历程与坑（46 个）见 `docs/progress.md`。
