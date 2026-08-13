# 执行模型:嵌套执行权传递(ztask 思想 × switch 分发)

> 日期:2026-08-13(设计定型)
> 参考实现:~/ztask/(C++23 computed-goto 结构化并发,宏实现,生产使用中)
> 决策:采纳 ztask 的**嵌套执行权传递**思想,拒绝其**计算 goto** 机制(改用 switch 分发),
> 否决 design.md 原 awaiter 链方案(stage1 协议)。
> 本文是 design.md §2.4/2.5/2.6 的修订与细化。

## 1. 为什么否决 awaiter 链(stage1 协议)

原方案(design.md §2.4/2.5,stage1 直译)的代价清单:

1. **原子协议复杂度**:三态 awaiter 字段(null / ALL_ONES / 帧指针)+ 原子 xchg,
   必须正确处理"注册窗口内被提前完成"的竞态、double-await 检查、结果写入位置(RLS)交接。
   这是 stage1 pass 里最烧脑的部件,生产 4 年才稳定。
2. **级联唤醒 = 反向间接调用链**:子完成 → 原子取出 waiter → 间接调用 resume(父)→
   父完成 → 间接调用 resume(祖父)…。每次唤醒是不可内联的间接调用,
   栈深 = 链深,这正是"对优化器不友好"的根源。
3. **内存**:每帧多一个 awaiter 指针字段;awaiter 字段因原子访问无法 SROA。

## 2. ztask 机制拆解(~/ztask/src/z_task.hpp)

| 机制 | ztask 实现 | 要点 |
|---|---|---|
| 续点分发 | `z_begin()`:`goto *z_resume_point()`;续点存为**标签相对偏移**(int32) | 计算 goto,O(1) 直跳,无 switch |
| 挂起 | `z_yield()`:存偏移 + `return false` | 挂起 = store + return |
| 子协程嵌套 | `z_call`:`placement new` 子任务进**父任务的 union**;子 yield → 父在调用点 yield;子完成 → 析构继续 | struct nested,零指针、零独立分配 |
| 恢复(重放) | resume 从**根**重新下潜:根 goto 续点 → `z_call` **重新调用**子协程(参数重传)→ 子从自己续点继续跑到下一个 yield | 执行权**正向传递**,全直接调用 |
| 参数约定 | "resume 路径上 z_call 参数表达式会重新求值,必须幂等" | **C++ 靠约定,Zig 必须编译器保证**(见 §4.3) |
| 事件注册 | 仅**叶子**任务注册 waiter/timer;执行权链靠调用栈 | 无 awaiter 指针链 |

ztask 模式的核心洞察:**执行权沿调用栈传递**——子 yield 时执行权沿返回路径一路归还到调度器;
resume 时从根沿调用路径一路下潜。整条链上只有**直接调用**(可内联),没有注册、没有反向唤醒。

## 3. 逐点落地评估(Zig 0.15.2)

### 3.1 计算 goto → 否决,替换为 switch 分发

- AIR 无对应指令;若加指令:LLVM 侧是 `indirectbr`——LLVM 文档明确其阻碍大量优化 pass
  (跳转线程化、GVN、内联分析均跨不过);native 后端全部要跟改 → **"后端零改动"破功**。
- 讽刺点:反对 awaiter 链的理由是"间接调用对优化器不友好",而 `indirectbr` 对优化器的毒性
  比间接调用**严重一个量级**。
- switch(resume_index) 经 LLVM lower 为 jump table 后,与计算 goto 的差距仅一个常数级间接跳转;
  stage1 生产验证 4 年。
- **结论:机制换 switch,思想全保留。**

### 3.2 struct 嵌套 → 采纳

- 子帧内嵌父帧:值类型、零分配、内存连续(缓存友好)。
- 同一时刻至多一个活跃子帧(await 是同步阻塞语义)→ 理论可用 union 内嵌省空间;
  **一期用普通字段内嵌**(简单正确),union 布局优化入二期。
- 帧类型递归依赖(A 嵌 B 嵌 A)→ 编译错误(design.md §2.8,嵌套模型下检测更简单:
  帧类型依赖图 = 调用图子集)。

### 3.3 同步 yield 传播 → 采纳(本模型的灵魂)

await 未决时,父**同步** yield(沿返回路径归还执行权);无注册、无竞态、无反向唤醒。

### 3.4 重放 + 参数提升 → 采纳,编译器显式化

ztask 的"参数幂等性"是用户约定;Zig 必须语义保证:await 调用点的参数表达式
**只在首次执行时求值一次**,存入子帧的参数槽;重放时直接传槽值(见 §4.3)。
这是折中方案新增的唯一语义负担,由 pass 机械实现。

### 3.5 叶子事件注册 → 采纳(事件循环二期接口形态)

一期手动驱动(根帧 resume 循环);二期事件循环时,只有叶子 suspend fn 注册事件源,
与 ztask 的 waiter/timer 同构。

## 4. 完整语义定义

### 4.1 用户视角(语法不变,与 design.md §1.1 一致)

```zig
suspend fn worker(id: u32) void {
    for (0..10) |i| { step(id, i); suspend; }
}
suspend fn caller() void {
    var f: @Frame(worker) = worker(42);   // async 调用:帧值,零分配
    while (!f.done()) resume &f;          // 手动驱动
}
// 嵌套形态(ztask 的 z_call):
suspend fn parent() void {
    const r = await child(args);          // 子帧内嵌父帧
    use(r);
}
```

### 4.2 帧布局(修订)

```
帧 = { index: IndexInt,                    // 2k=在挂起点 k 恢复,全1=完成
       params: 参数槽,                     // await 子帧的参数提升目标(见 4.3)
       locals: 跨挂起局部变量(含内嵌子帧),
       result: 返回槽 }
// 无 awaiter 字段、无原子状态(单线程驱动模型)
```

### 4.3 await 的编译形态(pass 输出)

父函数在 await 点 k 切段。段 k 的统一代码(首次执行与重放共用):

```
段 k 入口(switch case 2k):
    if (首次进入段 k) {
        求值参数表达式 → 存入子帧.params      // ★ 副作用仅此一次
        子帧.index = 初始态
        call 子.ramp(&子帧)                   // 直接调用
    }
    if (子帧.done) {
        从子帧.result 取结果 → 继续段 k+1
    } else {
        父.index = 2k; ret                     // 父 yield(同步传播)
    }
```

要点:
- **重放 = 重新驱动子**(重新调用子的 ramp,子从自己续点继续跑到下一个挂起点或完成),
  不是"只查状态"。执行权正向下潜,每层都是直接调用。
- 子完成后的 result 槽:子 ramp 返回时结果已写入子帧.result,父直接读。
- 无原子指令:单线程驱动模型下,index/done 都是普通 load/store。

### 4.4 resume 路径(从根下潜)

```
resume(根帧):根.actor(&根帧)
  → switch 跳到根续段 → 段内 await 点:call 子.actor
    → switch 跳到子续段 → … → 叶子从续点跑到下一个挂起点
      叶子 yield → 返回 → 父在 await 检查处发现未 done → 父 yield → 返回 → 根 yield
```

- 每次 resume 的路径长度 = 任务树深度(每层:一次直接调用 + 一个 done 分支)。
- **优化器视角**:嵌套是静态的(comptime 调用图),LTO/内联后整条下潜链可折叠合并,
  深层 await 的开销趋近于零;对比 awaiter 链的不可内联间接调用,上限更高。
- 链深 N + 叶子多次 yield 场景:每次 resume 付 O(N) 下潜(可内联),stage1 模式付 O(1)
  resume + 完成时 O(N) 间接唤醒。**静态嵌套 + 优化开启下本模型占优;动态 await 是
  stage1 模式的保留地**(见 §6)。

### 4.5 挂起中销毁(修订)

destroy(帧)= 进入清理路径(defers 逆序)→ 对 locals 中未完成的**内嵌子帧**递归 destroy。
正向递归(直接调用),无级联。RAII 语义与 ztask 的析构链同构。

## 5. 工作量对比(最终结论)

| 部件 | stage1 忠实版 | ztask 忠实版(goto) | **本方案(折中)** |
|---|---|---|---|
| 分发器 | switch | **indirectbr(否决)** | switch |
| await 协议 | 原子 xchg + 三态 + 竞态处理 | — | **done 检查(普通 load)** |
| 唤醒 | 级联间接调用 | 正向重放 | **正向重放** |
| 参数语义 | 无此问题(参数存 locals) | 用户约定幂等 | **pass 参数提升(机械)** |
| 后端改动 | 零 | **全部后端加指令** | **零** |
| 总工作量 | 大 | 最大 | **最小** |

**结论:本方案砍掉了 stage1 里最烧脑的原子协议与级联唤醒;唯一的语义新增
(参数提升)是 pass 可机械实现的正交部件。ztask 忠实版因 indirectbr 是负资产。**

## 6. 语义限制(显式声明)

1. **调用图必须 comptime 可解**:await 的对象静态已知,不支持运行时帧指针的动态 await。
2. **AnyFrame / 动态 await**:二期议题;若需要,届时以独立包装类型重新引入
   awaiter 链协议(两种模型可在同一语言共存,设计上不冲突)。
3. **单线程驱动**:一期 index/done 无原子;多线程 resumability 需重新评估(事件循环二期)。
4. **resume 必须从根进入**:手动驱动时用户保证;破坏此约定 = 未定义行为(安全模式下断言)。

## 7. 开放问题(顺延)

1. errdefer 是否属于 destroy 路径(原开放问题 1,不变)。
2. 帧离开作用域未完成:编译错误 vs 自动 destroy(原开放问题 2,不变)。
3. union 内嵌布局优化(§3.2)何时上。
4. 叶子事件注册(§3.5)的 std 库接口形态(对齐 ztask 的 waiter/timer 模型)。
