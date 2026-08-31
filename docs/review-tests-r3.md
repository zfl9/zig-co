# Review tests/ 第 3 轮（R3）——真实场景构造与边界语义

> 日期：2026-08-31 · 状态：进行中
> 承接 R2（P0 修复完成：z_fn 循环内普通调用 Liveness 崩溃，286/286 绿）。

## R3 目标

1. 真实异步网络程序常用构造的进一步覆盖（队列/缓冲/超时重传/连接池）
2. z 语义边界深挖（@cancel 细节、错误传播边界、@task 指针、嵌套 spawn 组合）
3. 之前发现的低优先级缺口补验（fmt 复杂格式化、大结构体参数）

## R3 检查清单（待验证）

- [ ] 队列/环形缓冲（生产者-消费者已有，缺队列容器）
- [ ] @cancel 后任务状态（result 是否有效、resume 行为）
- [ ] @task() 指针在嵌套 z_call 链的稳定性
- [ ] z_fn 返回错误联合 + 调用方 catch 的完整链
- [ ] 大结构体参数（>16 寄存器，内存拷贝路径）
- [ ] std.fmt.format 写入固定 buffer 跨挂起
- [ ] 多任务 + 共享可变状态（锁/标志）

## R3 发现

（待填）

## R3 结论

（待填）

## R3 验证结果（8 探针全部 PASS → 8 测试转正）

| 探针 | 场景 | 结果 |
|------|------|------|
| p-r3-atomic-shared | 多任务共享全局 + @atomicRmw 原子计数 | ✅ → tests/multi-task-atomic-shared |
| p-r3-bigstruct | 大结构体参数（18×u64 内存拷贝）跨挂起 | ✅ → tests/bigstruct-param-cross |
| p-r3-bufprint | std.fmt.bufPrint 固定 buffer 跨挂起 | ✅ → tests/fmt-bufprint-cross |
| p-r3-task-nested | @task() 在嵌套 z_call 链稳定 + 取消检查 | ✅ → tests/task-ptr-nested-zcall |
| p-r3-erru-chain | 错误联合完整链（成功/错误传播/catch） | ✅ → tests/erru-chain-nested |
| p-r3-list-param | **ArrayList 按值传参跨挂起**（新缺口） | ✅ → tests/arraylist-param-cross |
| p-r3-map-param | **StringHashMap 按值传参跨挂起**（新缺口） | ✅ → tests/hashmap-param-cross |
| p-r3-slice-write | z_fn 返回 slice 写回 main buffer | ✅ → tests/slice-return-writeback |

**关键新覆盖**：容器（ArrayList/StringHashMap）作为 z_fn 参数按值传递
跨挂起——之前只有「z_fn 内部创建容器」测试，无「main 传入容器」场景
（真实共享数据模式）。均 PASS，无新 bug。

**探针修正记录**（非 bug）：
- ArrayList.init 在 0.15 的 std 用 `.empty` + append(gpa, v) 形态
- panic 必须带 args（.{}）
- for 单行体 + if 赋值改块体

## R3 结论

R3 无新 bug 发现（R2 的 P0 修复已覆盖核心崩溃路径）。8 个真实场景
构造全部支持并转正。取消语义（协作式）确认：@cancel 只写
header.canceled，任务自观察；已有 9 个 cancel 测试覆盖充分。

## R3 补充：指针参数家族覆盖（用户提示——常见场景）

**已有**（R3 前）：*u32 基本指针（params-ptr-cross-yield）、*Agg 结构体
指针（net-epoll-fanout）、[]u32 slice 参数（slice-fill-cross-suspend）。

**R3 新增 3 测试**（全部 PASS，无新 bug）：
| 测试 | 覆盖形态 |
|------|---------|
| tests/ptr-param-family-cross | **二级指针(**u32) / const 指针(*const) / 可选指针(?*) / 容器指针(*ArrayList) 跨挂起 |
| tests/ptr-param-multi-alias | 多指针参数 + 别名（同一目标）——交换/叠加写 |
| tests/ptr-param-through-zcall | 指针参数传给 z_call 子任务（跨任务共享缓冲） |

**结论**：指针参数家族在 z 语义下全部支持（帧槽存指针值、跨挂起稳定）。
