# ztask 语义对齐探讨记录(2026-08-15 起)

> 状态:探讨进行中,问题逐一解决。本文件是唯一权威记录——结论可能
> 推翻早期设计,以本文件为准。探讨期间**不动编译器代码**,只更新本文件
> 与 design.md。

## 0. 起因

重新精读 `~/ztask`(z_fd/z_task/z_waiter/z_timer/z_sleep)后发现,
zig 版一期实现与 ztask 真实语义存在**核心偏差**:z_yield 被简化成
"裸挂起-继续",丢失了"等待事件点"语义;且 root task 缺类型擦除。

## 1. ztask 真实语义(对齐基准,已核实源码)

### 1.1 恢复总是携带事件

```cpp
// z_task.hpp
enum class z_Event : uint8_t { WAITER, TIMER, CANCEL, _START, _NULL };
void resume(z_Event event, z_EventCtx *event_ctx) noexcept;
// 协程内部查询: z_event() 为何被恢复; z_event_ctx() 谁触发(arg)
```

- WAITER:等待对象触发(fd 可读/可写等)
- TIMER:定时器到期(z_sleep/z_fd 超时)
- CANCEL:task->cancel()
- _START:z_spawn 首次启动(也走 resume 路径)

### 1.2 事件驱动 IO 是主体用法

- z_fd:read EAGAIN → 协程把自己挂 fd.read_wq → z_yield → epoll 事件 →
  waiter_cb → resume(WAITER) → 继续读
- z_sleep:z_yield 挂起,timer 到期 resume(TIMER)
- 手动 resume 只用于测试/简单场景

### 1.3 类型擦除 = 基类指针 + 虚函数

```cpp
struct z_Task {           // 驱动协议(事件/refcount/生命周期)非虚
    void resume(z_Event, z_EventCtx*) noexcept;  // 非虚
    virtual bool do_resume() = 0;                // 状态机在派生类
    virtual void terminate() = 0;
};
z_spawn(T,...) → z_Ref<z_Task>   // 擦除:事件循环只认基类指针
```

### 1.4 生命周期 = 堆 + 引用计数

- z_spawn = new + start();完成即 terminate + drop_ref → delete
- 调用者 1 引用 + 执行流 1 引用;root 完成即销毁(异步闭环)

### 1.5 结果传递 = 调用者指针,root 无结果

- `z_function(Result*, z_Task*, args...)`:结果写调用者提供的指针
- z_spawn 时传 z_ignore_result()(nullptr)——**root 结果被丢弃**,
  ztask 无"取根结果"机制
- z_call 子帧:完成时 `*result = value` 直接写父局部变量

### 1.6 z_call 取消传播

```cpp
if (!子任务(...)) { 挂起; }
析构子任务;
if (is_canceled()) z__do_return();   // 取消传播给父
```

### 1.7 其他

- resume_point = 计算 goto(标签相对地址 int32);`z_begin()` = goto 恢复点
- children = **union**(所有子任务共享槽,同时只有一个活)+ deinit 函数指针
- z_call 参数**每次重放重新求值**(宏展开,args 是表达式)
- do_resume 返回 true=DONE / false=YIELD

## 2. 当前 zig 版与 ztask 的偏差清单

| # | 项 | ztask | zig 版现状 | 判定 |
|---|---|---|---|---|
| D1 | z_yield 语义 | 事件等待点(恢复携带事件) | 裸挂起-继续,无事件通道 | 🔴 核心偏差,需修正 |
| D2 | 恢复发起方 | 事件回调自动 resume | 手动 z_resume | ⚠️ D1 伴生 |
| D3 | cancel | 内置 + z_call 取消传播 | 无 | 🟡 一期未做(计划内),传播语义要补 |
| D4 | 结果机制 | 调用者指针;root 无结果 | 帧 result 槽 + z_result(扩展) | 🟡 需探讨(见 Q1) |
| D5 | 类型擦除 | z_Task* 基类指针 | 无(具体帧类型直持) | 🔴 需探讨(见 Q2) |
| D6 | children 布局 | union + deinit 指针 | struct 聚合 | 🟡 二期计划已意识到 |
| D7 | 参数求值 | 重放重求值 | 首次求值存 params 槽 | 🟢 我们更安全,刻意偏离 |
| D8 | 生命周期 | 堆 + refcount | 值类型帧(零分配)调用者持有 | 🟢 设计目标,刻意偏离 |
| D9 | resume_point | 计算 goto | index 分发 switch | 🟢 等价,编译器内合理 |
| D10 | 信号 | true=DONE/false=YIELD | 0=挂起/1=完成 | 🟢 一致 |

## 2.5 zig 分析触发模型(z 原语的惰性语义,2026-08-15 代码确认)

zig 0.15:顶层声明是 Nav,只在被引用时 analyzeNavRef → ensureNavResolved
触发解析;**import 一个文件不会自动分析其中的函数**(惰性,decl 级)。

z_fn 的三级触发(代码位置:Sema.zig:10300 声明分析 / PerThread.zig:
2986,3011 body 分析 / Sema.zig:32286 analyzeNavRef):

```
main() 被分析
 └─ z_spawn root_fn() → 引用 root_fn → analyzeNavRef(惰性)
     └─ root_fn 声明分析(zirFnDecl):
         ├─ synthesizeZFnFrameType(帧类型合成)
         ├─ scanZCallTargets:静态扫描 body 的 ZIR(不分析 body 语义),
         │   resolve 所有 z_call 目标 → 级联触发子 z_fn 声明分析
         │   (整棵 z_call 树的帧类型递归合成,为 children 槽静态布局;
         │    含"运行时永不执行分支"里的 z_call 目标——声明级,代价小)
         └─ scanZFnLocals(预扫描显式类型变量 → locals 槽)
     └─ root_fn body 分析(状态机生成)= z_spawn 调用语义触发
         └─ 运行到 z_call 点 → 该子 z_fn body 分析(严格惰性)
```

要点:
1. 不主动扫描 z_fn;分析入口永远是"引用"(通常 main → z_spawn root_fn;
   任何引用:调用/取地址/反射都触发声明级)
2. 声明级级联是**我们的设计**(children 静态布局需要),非 zig 强制;
   代价 = 整棵调用树的帧类型合成(声明级小),body 不生成
3. body(状态机)严格调用时惰性
4. 对实施的影响(测试预期):
   - import 但不调用 z_fn 的文件:零帧合成
   - z_spawn root_fn:整棵 z_call 树帧类型合成,body 只在调用路径生成
   - task_options decl 懒分析与此同构 → 无"配置未就绪"顺序问题(Q10 佐证)

## 2.6 z_call/z_yield/z_spawn 使用域(2026-08-15 代码确认)

语义(与 ztask 一致):
- z_call = 协程内嵌套调用,需要父帧上下文(children 槽/级联挂起/self 指针)
  → **只能在 z_fn 体内**;普通 fn 调 z_fn 唯一方式 = z_spawn(独立 task)
- z_spawn = 协程外根创建,无父帧要求,任意 fn/main 可用(只检查 callee
  是 comptime-known z_fn,报 "z_spawn requires a comptime-known z_fn")

当前检测机制(有缺陷,需修):
- z_call/z_yield 靠 "block != z_main_block" 兜底(z_main_block 初始 null,
  仅 z_fn body 分析时设置)——普通 fn 里**会报错但消息误导**:
  "z_call/z_yield inside a nested block/if/loop is not supported yet"
- 应加显式检查(在 nested-block 检查之前):
  `if (!sema.func_is_z_fn) fail("z_call/z_yield can only be used inside a z_fn")`
- 记录为实施清单小项

## 3. 已确认结论(探讨中锁定)

1. **z_resume 关键字化**:`z_resume rt` 前缀式,与 z_yield 对称、与
   z_call/z_spawn 家族风格一致(用户 2026-08-15 拍板)
2. **z_result 大概率删除**(root 异步闭环无人等结果;exit status 类比
   成立但擦除接口下是负担)——待 Q1 最终确认
3. **root 需要类型擦除**——事件循环等底层组件不能感知具体帧类型,
   必须有通用运行时表示(用户 2026-08-15 提出,方向明确,形态待 Q2)

## 4. 待探讨问题清单(一个一个来,按序解决)

### Q1. z_result 的存废与帧布局
- 背景:root 异步闭环,无人等它的结果;子帧(z_call)是同步语义必须能取结果
- 选项 A:删除 z_result/root result 槽,帧布局 = {index, canceled, params,
  locals, children}(子帧 result 槽保留)
- 选项 B:保留(z_result 作为 exit status 扩展)
- 附带:builtin @zResult 是否连带移除;子帧 result 槽是否保留(现实现可用)
- **定案(2026-08-15):删除 @zResult builtin 原语**——root 异步闭环无人等
  结果;后面需要可加回(exit status 类比)。帧 result 槽保留(z_call 子帧
  语义必需;root 的 result 槽闲置无害,不再区分)

### Q2. 类型擦除形态
- 背景:事件循环/定时器/等待队列不能感知具体 task类型
- 草案 v1(编译器生成 vtable):Frame + Root = struct{frame, vtable} +
  ZVTable 静态表 + ZHandle = {ctx, vtable}——被用户否决(2026-08-15):
  "通用头部不应由编译器生成,灵活性太低"
- **草案 v2(用户头部合成,2026-08-15 探讨确认可行)**:
  - 用户提供通用头部(对应 z_Task 基类):事件/refcount/waiter/timer/
    自定义字段全在用户侧,类型完全自定义
  - 编译器只生成:Frame(状态机内核: index/params/locals/children)、
    帧推进函数 zResumeImpl(self: *Frame, event, ctx) ZSignal(每 z_fn 一个,
    即帧方法注入的实现载体)、合成体 Root = struct{ header: 用户头部,
    frame: Frame }
  - 驱动协议(resume/cancel/start)= 用户头部方法(内部调 zResumeImpl),
    生命周期(refcount/借用)= 用户头部字段,擦除接口(vtable/句柄)=
    用户自建(头部含函数指针或擦除句柄)——编译器零介入
  - 语法:z_fn 声明处可选头部声明(如 `with_header(H)`),不声明则用
    内置极简头部(向后兼容现有 min 测试)
- 待定(子问题 Q2a-Q2d):
  - Q2a: 头部声明语法形式
  - Q2b: **事件归属 = 用户侧(2026-08-15 定案)**——事件类型由 z_fn
    声明(E),编译器只提供"一个 E 类型的事件槽"做转发(见 Q8/Q9);
    @task() 原语返回 root 指针(用户代码自取所需字段)
  - Q2c: z_fn 体内访问 self/header——通过 @task()(需编译器原语,
    见 Q8);协程体只用编译器原语,头部字段经 @task() 访问
  - Q2d: 无头部声明时 = 内置极简头部(无事件/纯挂起,兼容现有测试)

### Q3. 驱动原语形态(z_resume 关键字化被否决)
- 背景:用户早期倾向 z_resume 关键字(与 z_yield 对称)——**2026-08-15
  被用户自己否决**:"还是得用 builtin fn,因为需要传递 resume 参数
  (对应 ztask 的 event/event_ctx),参数类型和数量最好不要在编译器
  层面写死,@resume 仅仅做一个转发"
- 定案方向:
  - `@resume(rt, args...)` builtin:参数 = 帧的事件类型 E(每 z_fn 声明,
    编译器泛化,不写死参数形态);转发 = 打包写进帧事件槽 → 推进状态机
  - `z_yield` 返回 E(支持 zig 解构:`const a, const b = z_yield;`);
    @resume 传什么,对应 z_yield 就返回什么
  - 无事件 z_fn(E 未声明):z_yield 纯挂起,@resume(rt) 无参
- 关键约束:事件槽是帧的静态字段 → 类型必须 z_fn 级固定(非每挂起点
  不同);与 ztask 任务级事件(基类 event/event_ctx)同构

### Q4. 事件查询原语
- 背景:值类型帧在调用者栈上,异步场景下擦除指针悬垂
- 选项 A(借用,一期):事件循环必须在帧拥有者(main)作用域内运行;
  单线程闭环成立,零分配
- 选项 B(refcount,二期):帧内嵌 ref 字段 + 堆,完全 ztask 化
- 待定:一期用 A 是否可接受;多 root 多帧的驱动形态

### Q4. 事件查询原语(z_event)
- 背景:没有它移植不了 z_sleep/z_fd(协程靠事件类型分支)
- 待定:一期做还是二期;语法形式(z_event 表达式?);z_event_ctx 的
  传递形态(waiter 指针 + arg)

### Q5. 取消机制
- 背景:D3;cancel 进 vtable,root/子帧 canceled 标志,
  z_call 恢复后检查取消并传播
- 待定:一期还是二期;z_cancel 语法(前缀关键字?);canceled 后行为
  (z__do_return 即终止?)

### Q6. z_resume 的完整语义定型
- 具体帧:编译期内联分发(现路径)
- 擦除句柄:vtable 调用
- 待定:两者语法统一(z_resume rt / z_resume handle 都行?)是否一期支持

### Q7. 帧方法注入的实施范围
- 编译器自动合成 vtable/resume/cancel 的实现位置与时机
- 待定:与 Q2 合并解决;是否顺带把 z_call 重放子块也搬进 vtable 形态

### Q8. @task() 原语(root 指针获取)
- 背景:leaf z_fn 需把 task 注册到外部事件循环(作 user_data),
  就绪时回调 @resume——需要"当前协程上下文指针"(ztask 的 z_current())
- 机制(ztask 同构):z_call 把 root 指针一路传给所有嵌套子任务——
  整条链共享同一 root 上下文;恢复 root = 恢复整链,事件送达当前
  挂起的 z_yield 点
- 实现:帧加 root 指针槽(或帧链回溯),分发时编译器自动填充
- 待定:命名(z_self vs z_current);返回 *Root(合成体)还是 *Frame;
  是否一期做

### Q10. @setupFrame 全局帧配置(2026-08-15 用户提出,方向确认)
- 形态:builtin fn,在 root 模块调用一次:
  ```
  @setupFrame(.{ .header = MyHeader, .resume_param = FdEvent, ... });
  ```
- 作用:提供 task合成的 user header 类型 + resume 参数类型(单个 T,
  程序级全局共享);@resume(rt, .{...}) 时目标类型 = T(编译期 bind,
  无需显式类型);@yield() 返回 T
- 设计来源:std.Options 模式(root 模块配置,库 @import("root") 读取),
  但用 builtin 获得编译期强制力
- 编译器接入:Sema 分析 @setupFrame 时配置存 zcu 全局;"只能使用一次"
  编译期检查(重复报错);z_fn 帧合成时读取(惰性分析,顺序无碍)
- 与"编译器最小内核"契合:编译器只认识"T 槽 + header 槽",具体类型
  全用户配置,零写死
- **定案(2026-08-15 用户拍板)**:
  - Q10a: **with_event(E) 取消**——全局 T 方案更简单,实现更简单
  - Q10b: **单个配置 struct**——zig 大量 builtin fn 参数就是内置
    struct 类型(std.builtin 等),配置形态一致
  - Q10c: **强制 root 模块**——root 之外都是库身份,不该替用户做决定
    (帧结构/事件循环选型/生命周期哲学)
  - Q10d: **强制调用一次,且必须在 root src file**——root 模块是 exe
    唯一编译入口,天然保证唯一性(类比 pub fn main 必须在 root src file);
    库导出默认配置 `zco.defaultConfig`,用户 `@setupAsync(zco.defaultConfig)`
  - **命名:@setupFrame → @setupAsync**(用户定)
- **语法调研结论(2026-08-15 实验验证)**:
  - 顶层**裸语句不允许**(zig 顶层只接受声明/comptime 块/test 块;
    实测 `@compileLog("x");` 顶层报 "expected ',' after field")
  - `comptime { @setupAsync(zco.defaultConfig); }` **允许** ✓(标准做法,
    先例:@compileLog 等编译期 builtin 都这么用)
  - `const task_options = @setupAsync(...);` **允许** ✓(实测 void const 合法)
  - 推荐:comptime 块(直白)或 const 声明(zig 声明式风格),实施时二选一
- **root src file 识别调研(编译器内部,已确认可查)**:
  - `zcu.root_mod: *Package.Module` + `zcu.module_roots:
    AutoArrayHashMapUnmanaged(*Package.Module, File.Index.Optional)`
    (模块→root 文件映射,Zcu.zig:129)
  - 实现:当前 `block.getFileScopeIndex` == `module_roots.get(sema.mod)`
    且 `sema.mod == zcu.root_mod` → 是 root src file;否则报错
  - 无需新机制,纯查询
- **形态修正(2026-08-15 用户提议,定案):builtin 调用 → pub decl 约定**:
  - 形态:`pub const task_options: std.builtin.TaskOptions = .{ .header = ...,
    .resume_param = ... };`(root src file;或 `= zco.defaultConfig`)
  - 类型位置定案(2026-08-17):**`std.builtin.TaskOptions`**——std.builtin 是编译器
    与 std 共享的契约类型(类比 std.builtin.Type/CallingConvention, 编译器按结构
    硬编码理解), 编译器直接 import std.builtin 拿定义, 免"按形状识别" hack
  - 采纳理由(方案 B 优于 A):
    1. **分析顺序**:builtin 调用(comptime 块/const 初始化)是"执行",
       可能晚于 z_fn 帧合成触发点 → 需延迟合成/预扫描 hack;
       pub decl 是"声明",按名查触发该 decl 懒分析,与顺序无关
    2. 唯一性天然(同名 decl 只有一个,免重复调用检查)
    3. root 强制天然(查的就是 root 模块)
    4. 类型注解(std.builtin.TaskOptions)让字段错误编译期暴露
    5. 惯例:pub fn main / pub const std_options 同款心智
    6. 实现更简单:Sema import root + declRef(机制现成),免
       builtin 注册链(BuiltinFn/Zir/AstGen/Sema/print_zir)
  - 编译器行为:第一个 z 原语使用时查 root 模块 task_options decl,
    缺失报错(风格类似 main 缺失);命名 task_options(pub const, 与 std_options 对仗)

### Q9. 事件类型声明与转发细节
- 语法:`z_fn f(...) T with_event(E) {}`?不声明 = 纯挂起(兼容现有测试)
- @resume 参数与 E 的匹配检查(编译期)
- @resume 是否保留信号返回值(0=挂起/1=完成)
- 事件槽在帧布局的位置(与 header/frame 的关系)
- **z_yield → @yield() builtin(2026-08-15 用户定案,与 @resume 对称)**:
  - @yield() 无参调用、有返回值 E(@resume 传什么,@yield() 返回什么,
    支持解构);E=void 时纯挂起语句
  - 语法层:移除 z_yield 关键字,BuiltinFn 注册 @yield,AstGen 复用现有
    suspend_block ZIR;Sema 接线 zirSuspendBlock + 事件槽读返回;
    rl 注册;全部 min 测试/hello_z 更新
  - 附带收益:`_ = z_yield;` 怪形态消失(@yield() 是原生 builtin 调用)
  - **语法面定型:关键字 = z_fn/z_spawn/z_call(编译期结构性);builtin
    = @yield()/@resume(rt, args...)(运行时驱动,成对对称)**

## 5. 讨论历史

- 2026-08-15:用户提出 z_result 存疑 → 深入 ztask 源码 → 确认 D1 核心偏差
  + D5 类型擦除需求 → 建立本清单,逐条探讨(Q1 起)
- 2026-08-15:Q2 探讨——用户否决"编译器生成 vtable"草案,提出"用户
  头部 + 编译器内核"合成模型(struct{user_header, inner});确认可行,
  分工表(状态机内核/推进函数/合成体=编译器;驱动协议/生命周期/擦除
  =用户);待定子问题 Q2a-Q2d
- 2026-08-15:Q2b/Q3 重大更新——用户提出 @resume builtin 转发模型:
  参数类型/数量不写死,z_yield 返回 tuple 解构;z_resume 关键字化
  **被否决**(关键字无法携带任意参数);leaf 需 @task() 取 root 指针
  注册事件循环(ztask z_current() 同构);新增 Q8/Q9
- 2026-08-15:Q9 更新——z_yield 改为 @yield() builtin(无参调用、返回 E),
  与 @resume 对称;语法面定型(关键字 3 + builtin 2);待实施
- 2026-08-15:Q10 提出——@setupFrame builtin 全局帧配置(root 模块一次,
  提供 header 类型 + resume 参数类型 T,std.Options 模式 + builtin 强制力);
  方向确认可行,子问题 Q10a-Q10d 待定
- 2026-08-15:Q10 定案(@setupAsync)——取消 with_event(E)/单个配置
  struct/强制 root 模块/强制 root src file 调用一次/库提供
  zco.defaultConfig;语法调研(裸语句 ✗,comptime 块 ✓,const 声明 ✓);
  root src file 识别机制确认(module_roots + root_mod 查询)
- 2026-08-15:Q10 形态修正——builtin @setupAsync **改为 pub decl 约定**
  `pub const task_options: std.builtin.TaskOptions`(用户提议,采纳):decl 懒分析
  免疫顺序问题、唯一性/root 强制天然、类型注解、std_options 惯例、
  实现更简
- 2026-08-15:补充 §2.5 分析触发模型——用户问"分析是否总从 z_spawn
  root_fn 开始":确认惰性(import 不触发);z_fn 三级触发(零引用零成本/
  引用触发声明级帧合成+静态预扫描级联/调用触发 body 状态机)
- 2026-08-15:§2.6 使用域确认——z_call 只能在 z_fn 内(需父帧),普通
  fn 调 z_fn 唯一方式 = z_spawn;现有检测靠 z_main_block null 兜底
  (消息误导),需加显式 func_is_z_fn 检查(实施清单小项)

---

## 架构转向:计算 goto(回归 ztask 机制)(2026-08-15 探讨中)

### 问题本质(用户提出)
yield/z_call 不能进分支/循环 = 因为必须重组基本块为 switch case 调度格式。
**最小改动方案**:z_fn entry 插入"计算 goto"(间接跳转),每个挂起点放 label,
goto 跳转——即 ztask 的原始机制(goto *z_resume_point())。

### 调研结论(AIR/后端源码确认)
- **AIR 现状**:无间接跳转、无取标签地址(只有 br/cond_br/switch_br/
  loop_switch_br/repeat/block/loop)
- **LLVM 后端**:`indirectbr` + `blockaddress` 跳转表**基础设施已存在**
  (airSwitchBr 的 JmpTable 路径,llvm.zig:4758-4860/6040-6090);
  约束:blockaddress 不能指向 entry block(llvm.zig:4850)
- **x86_64 后端**:jmp 编码存在(Encoding.zig:296);间接 jmp(*reg, FF /4)
  与 lea 取标签地址需新代码
- **Liveness**:switch_br 的 case-live 合并(loop_live)机制可复用;
  "跳进线性流中间"需新分析(每个 label = 独立路径入口)

### 方案设计(待用户确认)
**新 AIR 指令 ×2**:
```zig
label_addr: struct { target: Inst.Index },  // 取代码位置地址
                                            // (LLVM: blockaddress; x86: lea)
indirect_jump: struct { target: Ref },      // 目标 = 运行时值(标签地址)
// extra: 潜在目标块列表(Air.Inst.Index[])——供 Liveness/CFG
```

**z_fn 编译形态**:
```
entry:   load frame.index → indirect_jump(targets=[l1..ln, ldone])
l1(@yield#1 恢复点):    ← 挂起时 store frame.index = label_addr(l1)
  [@yield#1 后的代码]
  [挂起动作: store frame.index = label_addr(l2); ret 0]
l2: ...
ldone:   store index = done 哨兵; return true
```
- 首次进入:index==0 → 顺序进入函数体开头
- 恢复:entry → load index → indirect_jump → 对应 label 继续
- z_call:构造子帧/调子/挂起动作;label 在"调子"前(重放跳过构造,
  子帧在 children 槽活着,子帧自己的 index 驱动)——与 ztask z_call 宏同构
- @yield() 返回 T:label 处 load 帧事件槽(自然,无需段自包含)

**退役机制**(简化!):入口 switch/loop/repeat、段切片、regenerateZFnLoads/
regenerateZCallResults、case body 回填、指针链自包含——全部删除
(坑 34/36/37/39 的机制不再需要)

**保留**:帧 locals 槽(跨挂起变量:重放跳过声明,必须帧槽——ztask 任务
字段同构);坑 35 检测;children union;帧布局 {index(usize 标签地址),
canceled, params, locals, children, event_slot(T)}

**使用域**:可放宽(循环/分支内挂起自然支持;一期可逐步放开)

**风险点**:
1. Liveness 对"跳进线性流中间"的支持(最大改动点:每个 label =
   独立路径入口,值不能跨 label 存活——loop_live 机制仿写)
2. LLVM blockaddress 不能指向 entry block(entry 需独立)
3. x86_64 间接 jmp 编码 + lea 标签地址
4. 其他后端直接 panic/TODO(用户接受:native=debug 构建、
   release=LLVM,异步非核心特性)

**方案已采纳(2026-08-15 用户拍板)**:"必须走这个路线——工作量最小、
bug 最小的方案,是 ztask 的核心灵魂"

### 确认 2:AIR 结构认知(2026-08-15)
- 用户理解基本正确: AIR 是后端无关通用 IR(LLVM/x86_64 自研都吃它)
- 修正: AIR 不是"平坦基本块+任意 label",而是扁平指令列表 + 结构化块
  (block/loop 带 body 指令列表)+ br/repeat(只能跳块尾/loop 头)
- 推论: 计算 goto 打破结构化约束 → 需要新 AIR 原语 label_addr/
  indirect_jump(LLVM 对应 blockaddress+indirectbr,基础设施已在)

### 确认 3:yield 与 defer/析构语义(2026-08-15 代码确认 + 实测)
- 用户直觉正确: yield(及 z_call 级联挂起)只插入 ret 指令,不触发
  defer; 函数正常完成(首次/恢复路径)才执行 defer
- 代码: zirSuspendBlock 手动 addUnOp(.ret)绕过 analyzeRet/退出展开
- 实测 deftest: r1=0(yield 挂起,defer 未执行) → defer-exec(完成时
  执行) → r2=1
- 对比 C++ ztask: z_yield 宏(return false)触发局部变量析构(挂起时
  执行、重放时不执行——不对称副作用); 语言层实现完全避免——
  "语言原语 vs 宏模拟"的本质优势
