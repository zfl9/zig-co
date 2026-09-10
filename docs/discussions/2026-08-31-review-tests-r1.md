# Review tests/ 第 1 轮（R1）——基线盘点与缺口初筛

> 日期：2026-08-31 · 状态：进行中
> 目的：系统性阅读 tests/ 270 个用例，对照当前 z 语义源码，找出
> 未覆盖缺口（尤其边缘 case 与真实异步网络程序常用 zig 构造）。
> 共 5 轮，每轮记录到独立 .md。本轮为基线盘点 + 首轮缺口清单。

## 基线：tests/ 全景分类（270 个）

### A. 基础控制流（~20）
basic-*（spawn/yield/resume/params/return/loop/done/yields）,
block-*, control-*（if/else/switch/loop/continue/label/opt-iter/for-array）

### B. 快照与提升（~35）
*-snapshot（array-dynamic-index/bitcast/int-trunc-chain/method-call/
nested-struct-field/opt-unwrap-field/packed-field/ptr-arith/switch-payload/
try-unwrap/snapshot-field-mid-mutation/snapshot-load-mid-mutation/...）,
promote-*（const-chain/explicit-const/implicit-const/nested-depth）,
branch-promote-*

### C. 重放与表达式（~15）
replay-*（cmp/elem-expr/expr-u32/fncall/load-chain/shift）,
zcall-*（chain/seq-order/multi-sites/nested/two-in-expr/...）

### D. 泛型与 comptime（~25）
generic-*, comptime-*（const-arg/if/if-expr/len-array/local/var）,
nested-generic-*, zfn-generic-param, zfn-comptime-param,
inlinefor-*, custom-generic-method, generic-method-const-bind

### E. 错误处理（~15）
errset-*, errdefer-*, catch-*, inferred-catch, zfn-catch-*, zfn-error-union,
zfn-try-*, zfn-erru-*, error-path, errname

### F. 网络/异步真实场景（~16）
net-*（accept-loop/epoll-basic/epoll-errors/epoll-fanout/epoll-timeout/
fan-in/graceful-shutdown/heartbeat/poll-multi/producer-consumer/retry/
timeout-cancel）, spin-handshake-poll, state-machine-cross

### G. 容器与指针（~30）
*-cross（aligncast/array-union/big-union/cast-coerce/constcast/container-readonly/
dynamic-field/empty-struct/extern-struct/field-parent-ptr/manyitem-ptr/memcpy/
memset/optional-ptr/opt-opt-ptr/packed-union/ptrcast/selfref-*/sentinel-slice/
structarray-elem/taggedunion-local/twostar-ptr/upcast/vector-elem/volatilecast）

### H. 标准库真实用法（~20）
arraylist-local, fmt-allocprint, p14-string-hashmap, unmanaged-arraylist,
unmanaged-hashmap, sort-slice, tokenize-loop, splititerator, zip-for,
string-slice, slice-fill, slice-param, slice-reslice, crypto-random,
atomic-store, p06-atomic-load, threadlocal, asm-cross, reduce, muladd,
bitops, bitrev-byteswap, intfromenum, enumfromint, setrt, fp-call,
float-math, float-roundtrip

### I. 任务管理（~15）
task-*（alloc-count/oom/pointer）, cancel-*（basic/defer-mixed/in-loop/nested/
propagate）, multi-task-*, nested-spawn, stress-multi-task, zfn-erru-multitask

### J. 压力/混合（~15）
stress-*（big-frame/bigframe-manylocals/deep-chain/high-resume/interleave-deep/
loop-zcall/mix-everything/multi-task/promote-chain/promote-many）, panic-zfn-safe,
resume-after-done, demo-hello, smoke-plain-zig, frame-ptr-stable, ret-frame-ptr

### K. 参数/局部变量/方法（~25）
params-*, locals-*, method-*, plain-call, plain-method-const, manyarg,
zfn-calls-plain-fn, zfn-inferred-ret, zfn-const-call, zfn-const-catch,
yield-void-bind, void 相关

## 本轮（R1）已读文件与发现

（待填：逐文件阅读记录 + 缺口清单）

## 缺口初筛（R1 结论）

（待填）

## 已读文件全景（270 个测试头部注释 + 关键源码）

已逐类读取全部 270 个 tests/*.zig 的头部注释 + 以下关键源码：
- Sema.zig：zMayFailCrossSegmentUse（6083，守卫分类）、zChainStackLocalRoot、
  zAirOperandRefs、zirZSpawn（12051，@spawn 全流程）、zirResume（32205，
  普通 fn 内拒绝）、z 函数清单（324 个）
- Air.zig：z_load_frame_root/z_load_task_root/z_store_index 等
- tests/lib/epoll.zig：事件循环调度器设计（F1 事件 payload 明确未实现）
- BuiltinFn.zig：@resume/@spawn/@task/@cancel/@yield 定义

## R1 缺口清单（按优先级）

### 高优先级（语义正确性）

1. **@resume 返回值精确断言缺失**
   - 现状：261 个测试用 @resume 但都是 `while (@resume(rt) != 1) {}` 循环
     驱动，从不精确断言单次 resume 的返回值（0=suspend, 1=done）。
   - 缺口：无测试验证「suspend 中间态返回 0、done 返回 1」的精确语义；
     也无「@resume 已完成任务返回什么」的边界测试（resume-after-done 有
     但看语义）。
   - 建议：新增精确断言测试（每次 resume 返回值序列化断言）。

2. **@call 的 z_call/z_spawn modifier 拒绝边界**
   - 源码 Sema.zig:13596-13599：`@call(.z_call, ...)` 显式拒绝
     （"use the z_call keyword / @spawn builtin"）。
   - 现状：tests-reject/ 无此用例——拒绝边界未固化。
   - 建议：新增 tests-reject/rej-call-zmodifier.zig。

3. **z_fn 内循环 @spawn 子任务（任务池/扇出）**
   - 现状：nested-spawn-two-level 只有单次 spawn；无「循环内 spawn N 个
     子任务、逐个 resume、聚合结果」的测试（真实网络程序的任务池模式）。
   - 建议：新增 tests/task-pool-fanout.zig。

### 中优先级（真实场景构造）

4. **std.io / std.fs / std.posix 封装**
   - 现状：0 测试。真实异步网络程序要封装非阻塞 IO（read/write 不阻塞
     事件循环），z 语义需要验证「普通函数封装 + z_fn 调用 + 跨挂起」。
   - 建议：新增 z_fn 内调用 std.fs 写文件（同步 IO 封装进 z_call）测试。

5. **@cImport C 互操作**
   - 现状：0 测试。真实网络程序常封装 C 库（libuv/openssl 等）。
   - 建议：新增最小 C 头文件 + @cImport + z_fn 调用测试（验证 C 函数
     指针/结构体跨挂起）。

6. **std.fmt 复杂格式化跨挂起**
   - 现状：fmt-allocprint-cross 只有 allocPrint；无 std.fmt.format 写入
     buffer + 跨挂起读的测试（真实日志/响应构造）。
   - 建议：新增。

### 低优先级（边界补强）

7. **@resume 已完成任务的重复 resume**（resume-after-done 已有，确认覆盖）
8. **@cancel 已完成任务**（无测试——取消已完成任务应无操作还是 panic？）
9. **@task() 在普通 fn 内**（tests-reject 有 rej-task-in-plain-fn ✓）
10. **大参数结构体 >16 寄存器**（manyarg-cross 12 参数但无大 struct 参数）
11. **z_fn 内 defer 修改被挂起捕获的变量**（defer-order-multi 有基础版）
12. **空 z_fn 立即完成**（basic-spawn ✓ 已覆盖）

## R1 结论

覆盖已非常全面（基础/快照/重放/泛型/错误/任务/网络/容器/stdlib 基础），
真实缺口集中在：
- **@resume 精确返回值断言**（语义正确性，高）
- **@call z_modifier 拒绝边界**（拒绝边界固化，高）
- **z_fn 内循环 spawn 任务池**（真实模式，高）
- **std.io/fs/posix + @cImport + fmt 复杂格式化**（真实场景构造，中）

## 语义基准（重要！@spawn/@resume 生命周期）

**@spawn(alloc, f, args) 发起即运行任务到第一个挂起点**（ztask 调度器首发
语义）：
- 任务体从 Entry 开始执行，直到第一个 @yield / z_call 挂起（或直接完成）
- 返回 *@Task(f) 句柄（帧已在堆上分配）

**@resume(task) 是接续**（续跑，非启动）：
- 返回 0 = 任务在下一个挂起点让出（还没完成，result 未就绪）
- 返回 1 = 任务完成（result 就绪）
- 单挂起任务：@spawn 消耗唯一挂起 → 第一次 @resume 直接返回 1
- 双挂起线性任务：@spawn 消耗挂起#1 → resume#0 挂起在#2（0）→ resume#1 完成（1）

**验证**（p-r1-resume-exact.zig，PASS）：
```zig
z_fn linear(v: u32) u32 {
    var acc: u32 = v;
    @yield();      // #1：@spawn 在这里挂起
    acc += 1;
    @yield();      // #2：第一次 @resume 在这里挂起（返回 0）
    acc += 10;
    return acc;    // 第二次 @resume 完成（返回 1，result=18）
}
```
实测序列：`resume#0 -> 0, resume#1 -> 1, result=18` ✓

**教训**：R1 初期的探针曾误判「线性 yield 挂起被优化吞掉」——实为对
@spawn 语义的错误假设（以为 @spawn 不运行任务体）。源码 IR 与实测
行为完全一致（0=挂起, 1=完成）。tests/ 现有注释全部正确（demo-hello/
multi-task-interleave/resume-after-done 等），无需修改；误判探针已删。

**缺口 #1 修正**：@resume 返回值精确断言测试已补齐
（tests-probe/p-r1-resume-exact.zig，待转正）。
