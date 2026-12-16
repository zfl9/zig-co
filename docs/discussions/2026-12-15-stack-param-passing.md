# no-crossing 用户参数经统一 `params` 指针走 stack 传参

> 设计档，不作判据：实现落地时，语义与 ABI 规则写进 `docs/z-spec.md` 和源码注释，放置与事件规则
> 写进 `docs/maintenance.md`／`docs/failure-handling.md`，钉子写进测试与门。
> 本档记录**设计形状、边界论证、实现清单与取舍**，方便后续会话按同一份决定实施。
> 待办与验收口径以 `docs/open-issues.md` 的同名条目为准；本档不提前填写落地后的测量读数。
>
> 相关：`docs/discussions/2026-10-28-zfn-user-params-and-abi.md`（当前用户参数经
> `frame.params` 传参的基线）、`2026-11-09-cfg-suspend-crossing.md`（`SuspendCrossing` 判据）、
> `2026-12-05-zfn-debug-info.md`（运行时调试信息）、`2026-12-08-zcall-site-inline.md`
> （站点内联减少的是层数，本设计减少的是每层里仍占帧槽的参数集合）。

## 术语

| 词 | 取值／含义 |
|---|---|
| `ZFnParamFact.PassingMode` | 三态 enum `{ none, stack, frame }`。`none` 是单值参数（`typeHasOnePossibleValue` 非 null，等同今天的 `paramNeedsSlot == false`）；`stack` 是 no-crossing 的多值参数，打包进 callee 发布的 `StackParams` tuple，经统一 ABI 第四参 `params` 传入；`frame` 是多值且存在跨挂起读者的参数，占 `frame.params` 的一个槽 |
| `StackParams` | 一个 callee 实例的 stack 参数 tuple 类型：只包含 `passing_mode == stack` 的声明运行期用户参数，字段按声明顺序排列，字段类型就是各参数的声明类型 |
| `params` | 统一四参机器签名的第四个隐藏参数，形参名 `params`；类型为 `?*const anyopaque`，与 `task`／`frame`／`result` 同为擦除指针风格 |
| `stack_param` | callee 侧单个 `stack` 参数的称呼；callee 从 `params` 指向的 tuple 字段读出它的值 |
| no-crossing | 以参数 `.arg` 为定义源，每一个 emitted reader 与它之间都没有挂起点跨越（`SuspendCrossing.none`）；读在源码里写得多早不重要，回边把读带到挂起点之后也算 crossing |
| `frame.params` | 帧的 `params` 组；本设计后只装 `passing_mode == frame` 的参数槽，槽位游标跳过 `stack` 与 `none` |
| 隐藏区间 | 隐藏参数指向的三个持久内存区间：task head、frame、result；`params` 不指向任务内存中的一个区间，它指向调用者本次 drive 的栈上 tuple |

## 1. 结论

1. **所有 zfn 的 lowered 机器签名恒为四参**：`(task, frame, result, params)`。root 与非 root 同形，
   `Task.entry` 的源码类型同步改为
   `*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus`。
   `params` 是 `?*const anyopaque`；第一至第三参的类型与语义保持不变。
2. **用户参数按 `ParamFact.init` 分三档**：
   - `none`：单值参数，不占任何传递路径；callee 仍直接绑定该类型的唯一值；
   - `stack`：`SuspendCrossing.none` 的多值参数，不占帧槽；first drive 打包进 tuple 经 `params` 传入；
   - `frame`：存在跨挂起读者的多值参数，仍写进 `frame.params` 槽，跨 resume 从帧读回。
3. **`stack` 的 tuple 是 per-drive 栈存储**，不进帧：
   - `zcall`：zfn 的 entry zone 放一个共享 `StackParams` 存储槽（所有非空站点按 size 与 alignment
     分别取最大值），以及一个 `params` 指针槽；每个站点 setup 写自己的 tuple 字段并写指针槽，
     resume 续体写 `null`，merge 处只 load 一次、只发一条 `.call`。
   - `@spawn`：每个 spawn 站点自持一个普通栈 `.alloc` 装自己的 tuple；不跨站点复用，也不与宿主
     zfn 的 `zcall` 槽复用。
   - 零字段 tuple（该 callee 没有 `stack` 参数，类型为 `.empty_tuple_type`）不建存储槽、不碰指针槽，
     `params` 两条路径都直接传 `null` 常量。
4. **resume／cancel 的 `params` 恒为 `null`**。`stack` 参数的读者全部在首驱的第一个挂起点之前，
   tuple 与字段指针都不需要跨挂起存活；callee 的 `stack` 字段 load 不走 entry load 回退，也不在
   resume 可达的序言里派生字段指针。
5. **`@yield`／`zcall` 站点内联与本设计独立**：内联省略的是整层传参路径；本设计改变的是剩余每层里
   哪些用户参数占帧槽、哪些参数经统一 `params` 指针传入。
6. **收益与约束**：不走 `frame.params` 的 `stack` 参数不再贡献帧字节，也不出现在每次 resume 的 ABI
   实参里；代价是 first drive 仍要把 `stack` 字段打包进 tuple（N 条 store），callee 侧再按 reader
   位置从 tuple 字段 load，resume 与 cancel 的机器签名恒定四指针。

## 2. 为什么做、不做什么

改造前 lowered zfn 的机器签名是 `(task, frame, result)`，所有多值用户参数都只有 `frame.params`
一条传参路径：caller 在每个 `zcall`/`@spawn` 站点把实参 store 进子帧／root 帧，callee 序言再把
有 reader 的槽 load 回来；统一四参与 `stack` 档的现行形状见下文。对“只在首驱、第一个挂起点之前读一次”的参数，这份帧副本从不跨 resume
被读取，却永久占着帧槽并扩大每次任务的分配。

本设计只处理“用户参数走哪条传递路径”，不改以下内容：

- **不改变参数源码语义**：参数仍然不可变、按值传递、按声明类型检查；单值参数仍不占槽。
- **不引入过程间分析**：`ZFnParamFact.PassingMode` 按 callee 实例的 body 算，caller 只读 callee 发布的事实；
  泛型不同实例可以不同（实例的 `.arg`／reader 集不同）。
- **不合并 `zcall` 层数**：站点内联仍是单独优化；本设计不把 callee body 搬进 caller。
- **不改变 `frame.params` 的持久性契约**：`frame` 参数仍首写后不再重写，跨 resume 从帧读回；
  `stack` 参数不在帧里出现。
- **不移除四参 ABI 里的前三个**：`task`／`frame`／`result` 仍是三个独立擦除指针；只有第四个
  `params` 是按需携带 stack tuple 的额外隐藏参数。
- **不把 `params` 当成隐藏内存区间**：它不参与三个任务区间的绝对 `dereferenceable` 声明，也不声明
  `noalias`；有 `StackParams` tuple 时 `addZfnHiddenParamAttrs` 仅按 tuple 类型声明可选指针的
  `align` 与 `dereferenceable_or_null`（null 合法，故不声明 `nonnull`/绝对 `dereferenceable`）。

## 3. 数据事实与发布

### 3.1 `ZFnParamFact.PassingMode` 与参数事实

发布类型定义在 `src/Zcu.zig`（表的拥有者），避免 `Zcu` 反向 import lowering 内部文件；决策逻辑放在
新的内部模块 `src/z_lowering/ParamFact.zig`，入口可写成 `ParamFact.init(...)`，返回值使用
`Zcu.ZFnParamFact.PassingMode`。`Zcu` 新增：

```zig
pub const ZFnParamFact = struct {
    pub const PassingMode = enum { none, stack, frame };

    /// 按声明顺序，每个声明运行期用户参数一项（含 none）。
    passing_modes: []const PassingMode,
    /// stack 参数的 tuple 类型；没有 stack 参数时为规范空元组 .empty_tuple_type。
    stack_params_ty: InternPool.Index,
};

zfn_param_facts: std.AutoArrayHashMapUnmanaged(InternPool.Index, ZFnParamFact) = .empty,
```

字段表由 tuple 类型本身承担：字段序即 `stack` 参数在声明序中的出现序，字段类型即各参数的声明
类型；调用方按 `passing_modes` 扫描时同步推进 `stack_field` 游标即可，不需要第二份容易漂移的映射表。
`deinit` 逐项释放 `passing_modes` 切片；`dropPublication` 在回滚时同时删除 `zfn_frame_types` 与
`zfn_param_facts` 并释放切片；写入与读取都在 `comp.mutex` 下，与 `zfn_frame_types` 同批发布、
同一时刻可读。`CallSite`／`SpawnSite` 解码时把 `passing_modes` 复制进自己的站点记录，避免依赖 Zcu
表项在后续 lowering／重分析中的生命周期。

### 3.2 决策函数

`ParamFact.init` 与 `AllocStorage.decidePlacement` 同形，输入是当前 body 的
`EmissionOrder`、`SuspensionGraph`、声明运行期用户参数类型和 `.arg` 序列，输出：

- 按声明序的 `passing_modes`（含 `none`）；
- 并行于 `.arg` 序列的条目表：`arg_inst`、`passing_mode`、`stack_field`、`frame_slot`；
- `stack_params_ty: Type`（无 stack 参数时为规范空 tuple `.empty_tuple_type`）；
  `hasStackParams()` 判断 tuple 是否非空。

每个多值参数的判据：

```text
passing_mode = if 存在任一 emitted reader r of .arg:
              graph.crossesSuspend(pos_of, .arg, r)  // 即 SuspendCrossing != none
          then frame
          else stack
```

- reader 集合与 `SlotLoads.collectEmittedReaders` 同一过滤语义：`emission_order.users` 的边，去掉
  debug 记录等不发射指令的 user；`store_filled`／容器 `br` 规则不适用于 `.arg`。
- `crossesSuspend` 的 `unknown` 计入 crossing（fail-closed，进帧）；cleanup body、跨挂起后读、
  回边把读带到挂起之后，都判 `frame`。
- 没有 reader 的多值参数判 `stack`（空读者集合没有 crossing）；它仍占 tuple 字段，caller 仍按声明
  填值，只是 callee 不会为它发 load。这与“未使用参数不凭空消失”的布局契约一致。
- 单值参数直接判 `none`，不产生 `.arg`，也不打 `param-crossing` 行。

决策阶段在每个 body 的 `buildEmissionAnalysis` 之后、`SlotLayout.init` 之前运行：此时 graph 完整、
spill 已算完，而帧版式尚未确定。`ParamFact` 由 `BodyEmission` 持有并在 `publish` 时登记进
`zfn_param_facts`；发布、展开、发射任一步失败时由现有事务回滚与 `dropPublication` 清理。

### 3.3 观测事件与计数门

新增 `param-crossing:` 事件，每个多值 `.arg` 一行：

```text
param-crossing: func={d} def={d} crossing={s} passing={s}
```

`crossing` 取 `none`／`crossed`（任一路径跨挂起即为 `crossed`）；`passing` 取 `stack`／`frame`。
新增计数门（如 `check-param-crossing.py`）钉住：`crossing=none ⇔ passing=stack`，`crossing=crossed
⇔ passing=frame`；语料中两类都必须出现；`passing=none` 没有行、也没有 `.arg`。事件名与字段进
`check-log-schema.py` 和 `failure-handling.md` 的日志表。

## 4. 统一四参机器签名

### 4.1 前端与类型

- `lib/std/zig/AstGen.zig` 的 `z_hidden_param_count` 从 3 改为 4。隐藏参数生成循环按位置给类型：
  - 0：`*anyopaque`（task）
  - 1：`*anyopaque`（frame）
  - 2：`?*anyopaque`（result）
  - 3：`?*const anyopaque`（params；指针 `.is_mutable = false`，再包 optional）

  隐藏参数依然无名、追加在用户参数之后，zfn 依然禁止 variadic／`inline`／`export`、必须 `auto`。
- `Type.zAbiHiddenStart` 继续是唯一窄化点，自动从 `count - 3` 变 `count - 4`；所有 `len - 3` 的
  算术改查 `z_hidden_param_count`／`zAbiHiddenStart`，不复制字面量。
- `lib/std/co.zig` 的 `Task.entry` 类型改为四参：
  `*const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) DriveStatus`。
- `TaskAbi.Head.resolve` 按四参硬校验 `entry` 的参数个数与类型（`*anyopaque`, `*anyopaque`,
  `?*anyopaque`, `?*const anyopaque`），失败走 `abortCompilation`；`@Task()` 仍是编译期唯一任务头。
- `Sema` 的 `zcall`／`@spawn`／`zfor` 逻辑主要消费 `z_hidden_param_count` 与 `zAbiHiddenStart`：
  arity 检查、尾随 undef 填充、`@spawn` spread、`zfor next_args` 自动跟随四参；逐处检查注释与
  硬编码的尾部位置（`next_args[1..]` 等），不改用户可见参数个数与类型检查顺序。
- 反射面：`@TypeOf(f)`／`@typeInfo(@TypeOf(f)).@"fn".params` 是“用户参数 + 四个无名隐藏参数”，
  第四参类型 `?*const anyopaque`；普通调用／函数指针 coercion 对 zfn 的拒绝规则不变。

### 4.2 `ParamInsts`、调用点与 codegen

- `ZFnAbi.ParamInsts` 增加 `params: Air.Inst.Index`；`splitBodyParamInsts` 按四个隐藏 `.arg` 填
  `task`／`frame`／`result`／`params`。body 的 `.arg` 前缀仍是全部多值用户参数（`stack` 与 `frame`
  都在，`none` 不在）；`ParamFact.assertArgSequence` 继续证明 `.arg` 序列就是声明运行期参数去掉单值
  参数后的序列，并核对 `ParamFact` 的条目与 `.arg` 一一对应。
- `iterateParamTypes` 对 zfn 从 `zAbiHiddenStart` 起步，保留四个隐藏参数为真实机器形参；
  `FuncGen.airArg` 对前导用户 `.arg` 仍返回 `undef`，四个隐藏 `.arg` 依次取真实 LLVM 实参；
  `z_hidden_llvm_args` 数组长度 4，`assert(z_hidden_arg_count == 4)`。
- `addZfnHiddenParamAttrs` 按 `AstGen.ZHiddenParam` 角色遍历：前三区间（task/frame/result）重声明
  `align` 与 `dereferenceable`；`params` 在 callee 的 `StackParams` tuple 非空时重声明 tuple 的 `align` 与
  `dereferenceable_or_null(tuple_size)`，零字段 tuple 时为 `align 1` 且不声明 extent。`ZHiddenAbiTypes`
  增加 `stack_params_ty`（无 stack 参数时为空 tuple `.empty_tuple_type`），
  `zStackParamsTypeOf` 的 `null` 只表示 fact 缺失，供 `zHiddenAbiTypesOf` 查询；
  `assertHiddenRegionsStayTyped` 仍只检查 head／state union／frame 的整块写入，`params` 指向的是
  caller 栈上 tuple，不在这三个区域里。
- `TaskSpawn` 首驱与 `TaskDrive` 的 drive call 都改为四参调用；`Emitter.emitChildCall` 的擦除
  callee 调用也改为四参。`BaseRefs` 增加 `?*const anyopaque` 的类型与 typed null ref，或由
  `ZFnAbi` 提供共享的空参数 ref 构造器，避免在三处各自拼类型。

## 5. 调用侧传参

### 5.1 caller 写帧与写 tuple 的分工

`CallSite.appendUserParamStores` 从“每个多值参数都写帧槽”改为只写 `passing_mode == frame` 的参数：
按声明序检查每个 `CallArg`，`none` 跳过，`stack` 跳过并留给 tuple 打包，`frame` 写进
`FrameLayout.paramSlotFieldAt(frame_slot)`，`frame_slot` 游标只在 `frame` 成员上递增。

新增 `appendStackParamStores`：按声明序把 `passing_mode == stack` 的实参 store 进
`StackParams` tuple 的 `stack_field` 字段（字段指针类型为字段声明类型的自然指针），
`stack_field` 游标只在 `stack` 成员上递增；返回写入的字段数。两处 caller 都调用它并断言：

- `FrameLayout.assertPrologueSlotsWritten` 的参数槽计数只覆盖 `frame` 参数；
- 新增的 stack tuple 覆盖断言逐字段核对 `StackParams` 的每个字段都有一次匹配类型的 store
  （复用 `findPrologueStoreTarget`／字段类型核对，错误信息指向 `stack tuple field`）。
  这条断言在 `@spawn` 与 `zcall` 两条 prologue 上各执行一次；空 tuple 不检查。

### 5.2 `zcall`：共享 `StackParams` 存储、共享 `params` 指针槽、单条 `.call`

zfn 的 entry zone 最多增加两个 per-drive alloca，仅在**至少一个 `zcall` 站点的 callee 有非空
stack tuple** 时创建：

1. **共享 `StackParams` 存储槽**：取所有站点非空 tuple 的 `abiSize` 最大值与 `abiAlignment`
   最大值，**分别取最大**，因为最大的 tuple 不一定带最大对齐（与 `SlotLayout.ChildSlot.init`
   对 child 槽“宽度选最大、对齐另取最大”的做法同构，只是搬到栈上）。分配一个字节数组型存储，
   其指针类型显式带上该最大对齐，避免只沿用最大 size tuple 的自然对齐；每个站点在 setup 处把
   地址 bitcast 成自己的 `*StackParams` 写字段。
2. **`params` 指针槽**：一个可空指针宽度的入口区 alloca，存 `?*const anyopaque`。所有非空站点
   共用它；空 tuple 站点不碰它。

每个 `zcall` 站点的发射形状：

```text
setup path:
  child frame pointer/cast, pc = 0 store
  frame param stores（只写 frame 参数）
  [非空 stack tuple:]
    bitcast 共享存储地址到本站点 *StackParams
    写 stack 字段（appendStackParamStores）
    bitcast tuple 指针到 *const anyopaque，wrap optional
    store 到 params 指针槽
    z_br merge_label
  [空 tuple: 无 pointer slot 操作，不建 merge_label]
continuation_label:                  // drive resume 的续点
  [非空 stack tuple:]
    store null 到 params 指针槽
merge_label:                         // 非空时；空 tuple 不需要
  [非空 stack tuple: load params 指针槽一次]
  [空 tuple: params_arg = null_opt_const_anyopaque_ref]
  child frame pointer/erased frame arg（label 后重新派生，供 resume 路径使用）
  result location / result optional arg
  entry bitcast
  call callee(task, frame, &result, params_arg)   // 唯一一条 .call
  DriveStatus 比较 / yielded edge / cancel guard
```

取舍与理由：

- **不在 setup 与 resume 各发一条 call**：两条 call 会重复 DriveStatus 检查，并给 LLVM 两个内联点，
  容易产生两份内联体；统一 merge 后只有一条 call、一次比较。`params` 指针槽在 Debug 下每个站点
  多一次 store/load（setup 写值、resume 写 null、merge load 一次），在优化面由 mem2reg／SROA 折成
  汇合点的 phi／select，不新增内存访问。
- **setup 分支跳过 resume 的 null store**：resume 从 `continuation_label` 直接进入，不能在 setup
  之后继续落入 null store；于是 setup 以 `z_br merge_label` 结束，resume 写 null 后落入
  `merge_label`。空 tuple 没有这个分支，保持原来的直线 setup→continuation→call。
- **空 tuple 省槽省分支**：`params` 直接是 typed null 常量，不建共享存储、不建指针槽、不写 null、
  不 load；函数级若没有任何非空站点，两个入口区槽都不存在。
- **单个共享存储槽而不是每站点一个 alloca**：同一 zfn 的 zcall 站点不会并发执行；站点 A 的
  stack tuple 只活到 A 的 callee entry 段结束，然后站点 B 才会覆盖它。每个站点 setup 先写自己的
  字段再调用，离开 setup 后不再读该存储；递归调用进入新的调用帧，拥有自己的 alloca，不共享调用者
  的槽。因此一个共享槽足够，且帧尺寸不随站点数增长。
- **存储槽只属于 zcall 传参面**：`@spawn` 展开是就地插入的 drive 序列，可能出现在普通函数或
  zfn，既不能依赖也不能干涉宿主函数的帧／栈布局，所以 spawn 不复用这两个槽（见下节）。

`SlotLayout` 负责在 entry zone 创建这两个 alloca（追加到 `emitted_body`，与 loop-switch／call-result
的 entry-zone alloca 同相位）并记录到 `SlotLayout` 的字段；`Emitter.emitChildCall` 读取布局，
从站点记录取得 `StackParams` 类型与 `passing_modes` 表，完成 setup/merge 的发射。caller 侧站点记录里的
`passing_modes` 与 `stack_params_ty` 来自 callee 发布事实，解码时复制，和 `frame_ty` 一样随 `CallSite`
生命周期存活。

### 5.3 `@spawn`：每站点自持的栈 tuple

`SpawnSite.decode` 在读取 callee 发布帧类型的同时读取 `ZFnParamFact`（复制 `passing_modes` 切片、
取得 `stack_params_ty`），并随站点释放。展开时：

- `emitSpawnFrame` 只写 `frame` 参数的槽（`appendUserParamStores` 按 `passing_mode` 过滤），`param_slot_count`
  只数 frame 槽；
- callee 有 stack 参数时，为**这个 spawn 站点**新建一个普通栈 `.alloc`（`*StackParams` 类型，
  自然对齐来自 tuple 类型），在 task prologue 指令段内写 stack 字段；用 tuple 指针 bitcast 到
  `*const anyopaque` 并 wrap optional 得到 `params_arg`；同时把该 `.alloc` 指令登记进
  `TaskSpawn.Expansion` 返回给 zfn lowering。每个 spawn 站点独立分配，不与其他 spawn 站点共用，
  也不与宿主 zfn 的 zcall 共享槽复用。
- 无 stack 参数时 `params_arg` 是无条件的 typed null 常量，不建 tuple alloca。
- 首驱 call 为四参 `(task, root_frame, result, params_arg)`；root frame 与 stack tuple 都在首驱
  之前写完，四条参数与 `Task.entry` 的类型一致。
- `TaskSpawn.expand` 返回 `Expansion.stack_allocs`（本展开新插的 per-site `.alloc` 指令）；
  宿主 `BodyPipeline` 把它们并入 `slot_layout.spawn_stack_allocs`，不放进 `alloc_stack`。`alloc_stack`
  继续只由 `SlotLayout` 的 `appendPreambleSlots` 产生、只归 `AllocStorage` 与 `assertAllocPlacements`
  管。zfn 的 flat emitter 在 `emitBody` 前把 `slot_layout.spawn_stack_allocs` 的 `.alloc` 一并铺进
  emitted body；普通函数 body 的展开直接插入 `.alloc`，按普通 AIR 发射。`TaskSpawn.isExpansionInst`
  把 `.alloc` 加入白名单，并在注释里限定它只能是这些 per-drive stack tuple alloca（不产生帧输入）；
  `FrameSignature` 的展开后证明把 `spawn_stack_allocs` 纳入 `outside_frame` 并检查同段使用。
  这是对“把 `.alloc` 归 `alloc_stack`”的实现期调整：`alloc_stack` 已是 `AllocStorage` 的输入集合，
  混入展开生成的栈 tuple 会让 `assertAllocPlacements` 与来源审计把一个非源码 alloc 当成帧候选。

### 5.4 resume／cancel

`TaskDrive.emitDriveCall` 在 `@resume`／`@cancel` 及取消门卫的擦除调用中始终把第四个实参传成
`?*const anyopaque` 的 typed null；不重新打包 tuple、不读 `frame` 里的参数。调用形态与 spawn
首驱、zcall 首次驱动一致，四个 ABI 实参恒为 `(task, frame, result, params)`。

## 6. callee 侧读取与 `stack` 字段 load 放置

### 6.1 `frame` 参数

`frame` 参数继续走 `BodyPrologue.rewriteParamReaders`：帧参数槽索引取 `ParamFact` 条目的
`frame_slot`，`emitParamFieldPtr` 派生字段指针，`insertSlotLoads`（`availability = at_entry`）
按 reader 位置放置 load、允许 entry 回退；debug 仍用指向帧槽的 `dbg_param_ptr`。行为与今天相同，
只是槽序号只数 `frame` 成员。

### 6.2 `stack` 参数

`stack` 参数的 reader 改由 `SlotLoads` 的同一套分组引擎服务，但走**不生成 entry load 的路径**：

- 用 `groupReaders(.{ .before_body }, readers, .def_reader, entry_root)`（或把
  `SlotAvailability` 扩成“仅首段可用”的显式种类；无论哪种，`entry_fallback` 必须为 false）。
  分组、preheader、分支合并、连续前向合并全部复用现有规则；preheader 被拒时保留在读者锚点，
  不退回序言。
- 每个非 absorbed group 生成自己的字段指针派生与 load：从隐藏 `params` `.arg` 取 optional
  payload，bitcast 到 `*const StackParams`，取 `struct_field_ptr(field_idx)`，再 load 字段类型。
  这些指令只能放在该组锚点之前（与 load 同一锚点的有序前置片段），**不能**放进序言、entry
  dispatch 或任何 resume 可达的路径；`params` 在 resume 时为 null，带 `inbounds` 的字段偏移不能
  在 null 上执行。
- 为承载“锚点前的一组有序指令”，`SpliceTables.LoadsBefore` 的语义扩为**有序前置片段表**：
  锚点处的片段可以是 `[optional_payload, bitcast, struct_field_ptr, load]`（stack debug 记录存在时
  再加该记录），也可以是单条 load；`Emitter` 按注册顺序铺下，`assertSplicesLaid` 按条目总数对账。
  实现保留 `LoadsBefore` 名称（它是“锚点前片段”的唯一注册／消费通道，改名会波及 `SpliceTables`
  与 emitter 层但买不到行为差异），注释改为声明片段内存在先后依赖，不再声称“load 不依赖前一条”。
- 字段 load 复用通用分组：同段多读共享一条、`if` 臂内读者只在臂内 load、循环内读者按
  `preheaderFor` 的可行性放在 preheader 或读者锚点、条件分支合并规则照旧；每个 load 仍走
  `redirectRead` 重接 reader 与 call-site 参数表。
- `param-load` 事件按 `def` 一行照旧记录 stack 与 frame 参数：`anchor_kind` 仍取闭集
  （`def_reader`／`body_first`／`cycle_container`／`branch` 等），但 stack 参数**禁止** `entry`
  锚点（gate 显式断言）；`readers`／`loads` 计实际 reader 与 field load。`param-crossing` 的
  `def` 与 `passing` 提供门区分两档。
- 无 emitted reader 的 stack 参数不发字段指针、不发 load；它在 tuple 里仍有字段，caller 仍按声明
  打包（见 §3.2）。

### 6.3 为什么 anchor 不在 resume 路径上

对一个 `stack` 参数，`ParamFact.init` 已证明每个 reader 与 `.arg` 之间 `SuspendCrossing.none`。
任一 load 组的 anchor 必须支配该组 reader（`groupByBody` 的 `<body>` 支配证明），且
`anchorReachesInSegment(anchor, reader)` 为真。如果某个 resume 续点能到达 anchor，则从 `.arg`
沿 entry→挂起点→续点→anchor→reader 存在一条穿过挂起点的路径，reader 就会被判 crossing 而进
`frame`，与 `stack` 判定矛盾。因此这些 anchor（含 preheader 与 branch 合并点）只在首驱 segment
上执行；在 anchor 处派生字段指针并 load 不会在 resume 时解引用 `null`。cleanup body 的 reader
因 cancel edge 是 `z_call` 的远侧 successor，必然判 crossing 进 `frame`。

## 7. 帧版式、投递与内部审计

- `SlotLayout.appendPreambleSlots` 只扫描 `ParamFact` 中 `frame` 条目，按声明序追加
  `FrameLayout.appendParamSlot`；`frame.param_count` 变为 `frame` 参数个数，`frame.params` 组
  字节随之下降。`PlacementAudit`／`frame-bytes` 的组窗口仍由 `FrameLayout` 提供，无需新增组。
- `ParamFact.assertArgSequence`：继续证明 `.arg` 序列与声明运行期多值参数一致，并核对 `ParamFact` 的
  `entries` 覆盖每个 `.arg`、`frame_slot` 与 `stack_field` 各自按序无跳号；`assertPrologueSlotsWritten`
  只覆盖 `frame` 槽；新增的 stack tuple 字段覆盖断言只覆盖 caller 写入的 tuple 字段。
- `Delivery`／`PlanTables` 的参数根从“按 `.arg` 序号映射槽”改为查询 `ParamFact`：
  - `.frame` 参数返回 `paramSlotFieldAt(frame_slot)`，可作 `.param` 投递根；
  - `.stack` 参数拒绝作 place 根（它的值在 tuple 里且只在首驱有效；实际上任何在 continuation
    之后使用的参数都已判 `frame`，这里是防御性拒绝，不能让 `.arg` 误落到 `.constant_or_abi_arg`）；
  - 隐藏 `.arg`（不属于用户 `.arg` 序列）仍按 `constant_or_abi_arg` 处理；`compileStoreDestination`
    仍拒绝隐藏 `.arg` 作为 store 目的地。
  `StoreDeliveryAdmission`／`compileDeliveryPlace` 改为接收 `ParamFact`（或等价的 frame 映射与用户
  `.arg` 集合），不再假设 `user_param_insts` 下标就是帧槽号。
- `Emitter.emitDeliveryRoot` 的 `.param` 根只服务 `frame` 参数；`param_entry_load` 只对 `frame`
  参数记录，`param_field_ptr` 只给 `frame` 参数与 debug 复用。
- `dropPublication` 同时移除 `zfn_frame_types` 与 `zfn_param_facts`；本地 `ParamFact.entries` 由
  `BodyPipeline` 释放；Zcu 发布切片由 `Zcu.deinit`／回滚释放。`FrameSignature` 对
  `spawn_stack_allocs` 的 stack `.alloc` 仍做跨挂起使用检查，不把它们算作帧输入。

## 8. 调试信息

### 8.1 源码签名与隐藏参数

- `lowerDebugType` 的 zfn 分支仍只把**源码用户参数**放进 `DISubroutineType`；隐藏四参（task／
  frame／result／params）都不是 formal parameter。`hidden_start = Type.zAbiHiddenStart(...)` 自动
  变成 `count - 4`，循环区间不变。
- 隐藏具名局部量保持现有三名组 `z_task`／`z_frame`／`z_result` 与整组后缀规则，**不新增
  `z_params` 记录**：`params` 只指向首驱的 caller 栈 tuple，resume 时为 null，既没有跨挂起稳定的
  home，也没有理由让调试器在 resume 后看到一个失效的指针；第四个隐藏实参仍由 `airArg` 跳过
  formal 记录。若将来要让 `p z_params` 可见，必须同时给出首驱后 unavailable 的位置语义，作为
  单独事项处理。

### 8.2 `frame` 参数：保持可跨挂起读取

`frame` 参数继续由 `emitParamDebugRecords` 在序言追加 `dbg_param_ptr`，操作数是指向
`frame.params` 槽的字段指针，backend 发 `debugParameter` + `dbg.value(ptr, DW_OP_deref)`。帧槽
在 resume 后仍有效，所以跨 yield 读取的 `frame` 参数继续在挂起帧里可读（这是新语料的对照钉子）。

### 8.3 `stack` 参数：首驱段位置，resume 后不可用

- stack 参数**不能**沿用序言里的 `dbg_param_ptr`：序言在每次 drive 都执行，resume 时 `params` 为
  null，指针位置会解引用 null／失效内存。
- 实测定案：**不为 stack 参数发 formal 记录**。LLVM 只收集入口块里的 formal `dbg.value`；
  stack 记录若锚在首驱 reader 锚点（不在入口块），formal `dbg.value` 会被丢弃。因此
  `BodyPrologue.emitParamDebugRecords` 在每个非 absorbed 组的字段 load 锚点（由
  `rewriteStackParamReaders` 登记）各发一条 `dbg_var_val` 值记录
  （`arg = 0` 的 local），与字段指针、load 一起注册在该锚点的前置片段；不新增 AIR tag、slot、
  load 或 alloca。每条首驱读取路径都有记录覆盖（互斥分支的 reader 也不落到无记录的路径），
  resume 后不在 location range 内，显示 unavailable／optimized-out。无 reader 的 stack 参数仍不发记录。
- **formal 参数编号按源码参数顺序计算**：`dbg_param_ptr` 的 `arg_no` 改为 `airDbgParamPtr` 调
  `zUserParamArgNo`：沿 AIR 主 body 的 `.arg` 顺序（用 `zir_param_index` 对 ZIR `getParamName`）
  找到 1-based 序号。纯 ZIR 走查不能用：ZIR `param_body` 下标不包含零位参数，而 AIR `.arg`
  只含运行期有位参数，两者并非一一对应（初版按 ZIR 走查触发 ICE）。`lowerDebugType` 对 comptime
  形参用 `comptime_bits` 掩码跳过；直接对超界下标调用 `paramIsComptime` 会撞 `u5` 断言并在
  ReleaseSafe 外破坏分配器。`frame` 形式的 `DW_OP_deref` 形状与入口 debug location 保持。
- 更新调试语料与探针：`tests/zfn-debug-vars.zig` 的 `worker(a,b)` 判为 `stack`，新增 `c` 为
  `frame` 对照；按新语义钉住“首驱挂起前可读、resume 后 unavailable”，`c` 跨 yield 仍可读；
  `tests/zfn-debug-shadow.zig` 保持冲突整组后缀语义。`work/gates/check-zfn-debug-info.py` 按
  `check_param_debug_placement` 钉：stack 值记录只在首驱段、不在 entry dispatch／序言；frame
  formal 的 `dbg.value` 在序言且跨 yield 有效；hidden 三名组与后缀检查保持。
  `work/probe-zfn-debug.sh` 用 gdb 钉：yield 前 stack 参数可读，resume 后 stack 参数不可读，
  frame 对照可读，`z_task` 与普通函数对照不变。`check-zfn-debug-info-strip.py` 的 strip 不变
  原则不变。

## 9. 实施顺序与每步验证

按可独立验证的最小步落地，每步提交并在提交信息写明已跑的验证面；不要等全部完成再跑套件。

1. **只读发布 `ZFnParamFact.PassingMode` + `StackParams` 类型 + `param-crossing` 日志与门**：
   - 在 `Zcu` 加枚举、发布记录、表、释放与回滚删除；在 lowering 新增参数事实模块与 `ParamFact`。
   - 用 `SuspendCrossing` 算每个 `.arg` 的读集，填 `passing_modes`／`stack_params_ty` 并发布；打
     `param-crossing` 行；加计数器门与日志 schema/文档表。
   - **此时所有参数仍按 `frame` 发射**，功能零变化；`frame.params` 与现有 `param-load` 读数不变。
     这是普查读数与回退点；跑 Debug 全量或受影响关键词，确认零行为变化。
2. **统一四参 ABI 管道（`params` 恒传 null）**：
   - `z_hidden_param_count` 3→4、AstGen 第四参类型、`co.zig` `Task.entry`、`TaskAbi.Head.resolve`
     四参校验、`ParamInsts.params`、`splitBodyParamInsts`、Sema arity／undef／spread 检查。
   - `iterateParamTypes`／`airArg`／`addZfnHiddenParamAttrs`（前三区间按 task/frame/result，`params` 按 `StackParams` tuple；无 stack 参数时发布空 tuple）／
     `TaskSpawn` 首驱／`TaskDrive` resume/cancel／`Emitter.emitChildCall` 全部传第四参 null；
     `lowerDebugType` 与 `airDbgParamPtr` 隐藏边界跟改；更新反射/ABI 门与 `task-entry-read` 等。
   - 仍然所有用户参数从 `frame.params` 读，只改变签名与调用实参数；确认四参入口、resume/cancel
     的 null 路径和现有全部行为不变。此步把 ABI 改动与 `params` 真实使用分开，出问题容易定位。
3. **启用 `stack` 传参路径**：
   - 帧版式只给 `frame` 参数 `appendParamSlot`；`appendUserParamStores` 只写 frame、
     `appendStackParamStores` 写 tuple、两条覆盖断言。
   - `SlotLayout` 汇总 zcall 站点 tuple 的最大 size 与最大 align（独立取 max）并建共享
     `StackParams` 存储与 `params` 指针槽；`Emitter.emitChildCall` 落地 setup／resume null／merge
     单 `.call`（空 tuple 走 null 捷径）；`TaskSpawn` 每站点建栈 tuple `.alloc`，`Expansion` 把
     `.alloc` 登记给 `slot_layout.spawn_stack_allocs`，emitter 铺下这些 `.alloc`，`FrameSignature`
     白名单加 `.alloc`、把 `spawn_stack_allocs` 纳入 `outside_frame` 并限定同段用途。
   - `BodyPrologue` 的 stack 参数改走 `groupReaders`（无 entry fallback）与锚点前置片段派生字段
     指针；`SpliceTables.LoadsBefore` 语义扩为有序片段表；`param-load` 事件与 `check-param-load.py`
     同步（stack 无 `entry`、frame 槽基数更新、新 stack 钉子）；debug 记录按 §8 调整。
   - 不把站点内联混进这一步；跑受影响关键词与 `run-unit`，再跑全量。
4. **验收与钉子**：
   - 补齐 §10 的语料／门／spec／维护文档；按 `open-issues.md` 的同名条目采集 `frame-bytes` 的
     `params`／`child` 组、`param-crossing`／`param-load` 读数、优化面 IR 读数；跑全量
     `run-tests`、`run-reject`、`run-unit`、`gates`，并按规范补 ReleaseFast／ReleaseSmall 的定向
     运行；更新 `docs/z-spec.md`、`maintenance.md`、失败/日志表、glossary、debug 讨论档与
     `open-issues.md` 水线，删除设计档中已由实现取代的临时假设或同步现行描述。

## 10. 文件同步面与验收钉子

### 10.1 源码同步面

| 位置 | 同步内容 |
|---|---|
| `lib/std/zig/AstGen.zig` | `z_hidden_param_count = 4`；隐藏参数循环生成 `?*const anyopaque` 第四参；注释按四参描述 |
| `lib/std/co.zig` | `Task.entry` 源码类型四参（含 `?*const anyopaque`） |
| `src/Type.zig` | `zAbiHiddenStart` 注释与消费者核对（减法自动用新 count） |
| `src/Sema.zig` | zcall／spawn／zfor 的隐藏尾与 undef/spread 随 count 调整；检查硬编码尾部位置；注释按隐藏四参描述 |
| `src/Zcu.zig` | `ZFnParamFact`（含 `PassingMode`）、`zfn_param_facts`、访问器、deinit 释放 |
| `src/z_lowering/ParamFact.zig`（新增） | `ParamFact.init`／`ParamFact`／`param-crossing` 日志；门面 `test` 块登记与 import-boundaries 可达 |
| `src/z_lowering/ZFnAbi.zig` | `ParamInsts.params`；debug hidden 名与注释复核 |
| `src/z_lowering/TaskAbi.zig` | `TaskAbi.Head.resolve` 四参校验与错误文本；debug hidden 名与注释复核 |
| `src/z_lowering/BodyPipeline.zig` | 决策与发布时机、`publish` 同批、`dropPublication` 双表清理、`ParamInsts` 四隐藏拆分、`BodyPrologue`/`Emitter` 接线、把 `Expansion.stack_allocs` 并入 `spawn_stack_allocs` |
| `src/z_lowering/SlotLayout.zig` | 只追加 frame 参数槽；共享 zcall stack 存储与 params 指针槽（size/align 独立 max）；`spawn_stack_allocs` 集合 |
| `src/z_lowering/CallSite.zig` | 站点记录 callee `passing_modes`／tuple（锁内复制）；`appendUserParamStores` 只写 frame；`appendStackParamStores`；缺表即 decode 拒绝 |
| `src/z_lowering/TaskSpawn.zig` | 解码 callee `passing_modes`；每站点栈 tuple `.alloc` 与字段写入；四参首驱；`Expansion.stack_allocs`；`isExpansionInst` 白名单；`FrameSignature` 配合 |
| `src/z_lowering/TaskDrive.zig` | resume/cancel 四参调用，`params` 为 typed null |
| `src/z_lowering/Emitter.zig` | 四参 call；zcall setup/resume/merge 单 call/空 tuple 捷径；params 指针槽 load/store；铺下 `spawn_stack_allocs`；debug 记录保留臂 |
| `src/z_lowering/BodyPrologue.zig` | frame 参数只写帧槽；stack 参数经 `groupReaders` + 锚点字段派生 load；`logParamLoad` 记录两档 `param-load`；stack 参数首驱 `dbg_var_val` 记录与 hidden `z_task`/`z_frame`/`z_result` 组；`debugNameExists`／`homeDominates`／`isHiddenParam` 适配 |
| `src/z_lowering/SlotLoads.zig` | `installStackParamLoads`：每组派生 `optional_payload → bitcast(*const StackParams) → struct_field_ptr → load` 四连并注册有序前置片段；`groupReaders` 复用；`StackParamLoadSummary` |
| `src/z_lowering/SpliceTables.zig` | `LoadsBefore` 语义扩为有序前置片段；`anchorOf()` 供 debug 记录查锚点；`EmittedBody`/`Emitter` 按序铺下与总数对账 |
| `src/z_lowering/Delivery.zig`／`PlanTables.zig` | 参数根查 `ParamFact`：frame 映射、stack 拒绝、隐藏 `.arg` 语义保持；store 目的地准入 |
| `src/z_lowering/EmittedBody.zig` | `assertHiddenRegionsStayTyped` 仅前三区间；新增 stack splice 的可见性/支配与放置审计配合 |
| `src/z_lowering/FrameLayout.zig` | `appendParamSlot` 只服务 frame 参数；`assertPrologueSlotsWritten` 槽计数口径注释更新；stack 字段覆盖由 `CallSite`／`SlotLayout` 的槽映射检查 |
| `src/z_lowering/FrameSignature.zig` | `outside_frame` 纳入 `spawn_stack_allocs`；展开新增 stack `.alloc` 的白名单与同段检查 |
| `src/z_lowering/PlacementAudit.zig` | `frame-bytes`/`frame-padding` 的 params 组随 frame 参数缩小；无需新增组 |
| `src/codegen/llvm.zig` | `iterateParamTypes`/`airArg` 四隐藏；`z_hidden_llvm_args[z_hidden_param_count]` 与 `assert(z_hidden_arg_count == len)`；`addZfnHiddenParamAttrs` 按 `ZHiddenParam` 角色重述前三区间与 `StackParams` tuple（无 stack 参数时为空 tuple）；`lowerDebugType` 四参边界与 comptime 位掩码；`zUserParamArgNo` 按源码序计算 formal arg_no；注释按四参描述 |
| `work/instruments/loop-census.py`／`slot-load-census.py` | 隐藏参数尾部识别从 (3,4) 改 (4,5)，位置改尾部四参 |

### 10.2 必须钉住的语料与门

**行为正例／反例（按语义分，不按实现细节命名）：**

- `stack` 真值路径：非空 tuple 字段顺序与类型正确（多字段、不同对齐／大小混合，覆盖 size 与
  align 来自不同 tuple 的站点）；first drive callee 解包读到正确值。
- resume 路径：续体 `params` 为 null（IR 门与探针钉住 setup／resume 两前驱汇合后的第四实参）；
  callee 在挂起前读 stack 参数、挂起后继续执行且不读 tuple；误传 stale 指针会静默错值，运行
  用例要覆盖。
- 空 tuple：无 stack 参数的 callee 两条路径都传 null；函数内只有空 tuple 站点时不建共享存储／
  指针槽；有非空站点时空站点仍传 null 常量。
- 跨挂起读的 `frame` 参数：`@yield` 后读、循环回边里的 `zcall` 后读均仍走 `frame.params`，恢复后
  值正确；与 `stack` 的对照同一用例族。
- `stack` 字段 load 放置：读者在 `if` 臂里只在臂内 load；循环内读者按 preheader 可行性放在
  preheader 或读者锚点；同段多读共享一条；gate 断言 stack load 没有 `.entry` 锚点，字段指针不在
  entry dispatch 之前的序言，resume 路径不会执行对 null 的字段偏移／load。
- `&a` 负向对照：地址逃逸进跨挂起使用仍按 `AllocStorage` 原规则提升 `a`，与 `ZFnParamFact.PassingMode` 是
  两条独立判据；单值参数仍走 `none`、不占任何传递路径、不占槽。
- root 的 no-crossing 参数经 `@spawn` 首驱传入；`Task.entry` 四参校验与 `TaskSpawn`／
  `TaskDrive` 的 resume/cancel null 路径各有正反钉子（含 `task-entry-read` 类型更新、四参入口
  来源检查）。
- 单 `.call` 形状门：每个 zcall 站点只有一条 `.call`／一次 DriveStatus 检查，setup 真值实参与
  resume null 共享它（读 pre-opt IR；可与 `check-param-load.py`／`check-zcall-tail-cancel.py` 同族）。
- 取消／cleanup：cleanup body 读参数必判 `frame`；`@cancel` 路径 `params` null、不读 tuple；现有
  cancel 用例族与 `param-crossing` 行验证。
- 调试：`frame` 跨挂起参数仍能被 gdb 从挂起帧读出（`dbg_param_ptr` 指帧槽）；`stack` 参数不生成
  resume 后解引用 null 的位置表达式，首驱前可读、resume 后 unavailable；source formal 编号仍按
  声明顺序；strip 模式不生成记录。对应更新两份 debug 语料、`check-zfn-debug-info.py`、
  `check-zfn-debug-info-strip.py` 与 `probe-zfn-debug.sh`。

**门与仪器更新：**

- `check-param-crossing.py`（新）：断言决策事件关系与两类均出现；加入 `gates.sh`、`work/README.md`、
  `check-log-schema.py`、`failure-handling.md`。
- `check-param-load.py`：按 `param-crossing` 区分 frame／stack 参数；frame 仍按现有落点规则钉，
  stack 改按 tuple 字段 load 的布局与共享规则钉（并断言无 entry 锚点）；更新旧 `zfn-param-*`
  语料中因判据自然转为 stack 的用例，并补足仍覆盖 frame 落点的跨挂起用例；不把旧门期望改成
  “匹配当前实现”，而是补充新规格对应的钉子。
- `check-zfn-abi-attrs.py`：识别尾部四隐藏参数（可带前导 trace），检查 task/frame/result 三个
  区间的 align/extent；无 stack 参数的 callee 的 `params` 保持 `align 1` 且无 extent，有 stack tuple 的
  callee 的 `params` 带 tuple align 与 `dereferenceable_or_null(tuple_size)`，且不得声明绝对
  `dereferenceable` 或 `nonnull`。
- `check-zcall-frame-transfer.py`／`check-zcall-pc-store.py`：四或五参数版本的 frame 参数位置从
  `[-2]` 改为 `[-3]`（result `[-2]`、params `[-1]`）；frame-transfer 的 callee 正控与 caller 不
  重载 child frame 断言保持。
- `check-zcall-inline.py`／`check-zcall-tail-cancel.py`／`check-placement-reach.py`／其他 IR 门：
  重新确认受四参签名与 argument 计数影响的识别逻辑；`work/instruments` 的隐藏参数计数同步。
- `check-zfn-debug-info.py`／`check-zfn-debug-info-strip.py`／`probe-zfn-debug.sh`：按 §8 更新
  stack／frame 参数断言与探针期望。
- 优化面 IR：在 `-ReleaseFast`（及里程碑 ReleaseSmall）用 `-femit-llvm-ir` 读优化后模块，钉住：
  共享 `params` 指针槽是非逃逸 alloca，mem2reg／SROA 把 setup 值折成 `&union`／常量地址、resume
  折成 `null`，模块里不再有该槽的 alloca 或对它的 load/store；Debug 预优化 IR 里该槽仍在。
  配一个含内联与不内联 callee 的用例：不内联时只有一个 call site、实参是寄存器值；内联时 callee
  body 只有一份（单 call 点），不出现两份内联体。同时记录 setup tuple 打包 store 与 callee 字段
  load 在优化面是否被常量传播／SROA 消掉，作为内存轴收益读数；若指针槽未被提升，先查是否有
  槽地址逃逸（bitcast 后传 helper、把槽地址传进 call 等），不修改验收口径。

### 10.3 活文档同步

- `docs/z-spec.md`：frame 参数组判据、统一四参 ABI、`params` 的隐藏参数存储契约与生命周期、反射面
  四个无名隐藏参数、spawn／zcall／resume／cancel 的首驱／续体传参条文。
- `docs/maintenance.md`：形参 load 插入条目的 stack 分支（无 entry、锚点前置片段、param-crossing
  观测）与调试记录条目（stack formal 位置与 arg_no 规则）。
- `docs/failure-handling.md`：`param-load` 口径与新增 `param-crossing` 事件／字段。
- `docs/glossary.md`：`ZFnParamFact.PassingMode`／`StackParams`／`params`／zfn ABI 隐藏参数尾／隐藏区间与
  `params` 的区别。
- `docs/z-guide.md`、`docs/port-checklist.md`、`docs/fork-divergence.md`：隐藏四参的反射／
  ABI 描述与文件差异读数；`docs/discussions/2026-10-28-zfn-user-params-and-abi.md` 与
  `docs/discussions/2026-12-05-zfn-debug-info.md` 同步现行机制描述（保留各自测量水线）。
- `docs/open-issues.md`：实现完成后删除同名 open 条目并更新水线；本设计档保留设计/取舍，若实现
  与设计有偏差，直接改本档的现行描述。

## 11. 关键取舍与已否决替代方案

| 问题 | 选择 | 理由／被否决方案 |
|---|---|---|
| 用户参数如何进 callee | 统一四参 `(task, frame, result, params)`，`params` 指向 `StackParams` tuple | 否决“每个 stack 参数一个 ABI 形参”：签名随参数数变化，resume 仍需传全部参数槽；否决“把 tuple 放进任务帧”：又回到永久帧副本 |
| `params` 指针类型 | `?*const anyopaque`，callee 自己 bitcast 到 `?*const StackParams` | 与另外三参同为擦除指针风格，一个原型覆盖所有 zfn；`StackParams` tuple 非空时按 tuple 类型重述 `align` 与可空 `dereferenceable_or_null`，不把它当任务隐藏区间声明绝对 extent |
| zcall tuple 存储 | 每 zfn 一个共享 entry-zone `StackParams` alloca，size 与 align 独立取最大；每站点自己写字段 | 否决“每站点一个 alloca”：增加栈用量且站点数增长；共享槽生命期不重叠由 no-crossing 与同步 drive 保证。只取最大 size 那个 tuple 的 alignment 会在“最大 size 与最大 align 来自不同站点”时低估对齐，因此两个最大值必须独立计算 |
| spawn tuple 存储 | 每个 spawn 站点自持普通栈 `.alloc` | 否决复用宿主 zfn 的 zcall 槽：spawn 展开可发生在普通函数或任意 zfn 位置，不能依赖或干涉宿主栈布局；站点间也不共享 |
| 首次驱动与 resume 的 call | 每站点一条 `.call`：setup 写 `params` 指针槽，resume 写 null 后汇合，merge load 一次 | 否决“setup 与 resume 各发一条 call”：重复 DriveStatus 检查与两个 LLVM 内联点；Debug 的槽 store/load 在优化面由 mem2reg 折成 phi／select |
| 空 tuple | 零字段 tuple（`.empty_tuple_type`）不建存储槽、不建指针槽、不写 null，直接传 null 常量 | 省掉没有 stack 参数时的一切存储与分支；函数级也没有任何非空站点时两个入口区槽都不存在 |
| callee 读 tuple 字段 | 复用 `SlotLoads.groupReaders` 的分组／preheader／分支合并，按 reader 位置 load，每组的字段指针在锚点派生 | 否决“序言一次性展开所有参数 load”：失去按 reader 分组共享与条件臂内放置；字段指针不能在序言派生，否则 resume 的 null 上会做字段偏移／load。preheader 被拒时保留 reader 锚点，不退回 entry load |
| 参数读集判据 | `ParamFact.init` 复用 `SuspendCrossing`，`unknown` 计入 crossing | 否决“只看参数在源码里首次使用在不在挂起前”：回边与 cleanup 读都会漏；判据必须与值放置同源 |
| 调试 home | `frame` 继续 `dbg_param_ptr` 指帧槽；`stack` 在每个非 absorbed 组字段 load 锚点发 `arg = 0` `dbg_var_val` 值记录，覆盖所有首驱读取路径，resume 后不可用；不新增 AIR tag | 否决“延用序言指针”：resume 后会解引用 null；实测 LLVM 会丢弃非入口块的 formal `dbg.value`，所以 stack 不走 formal；否决“为了调试把 stack 参数放回帧”：违反本设计收益；新增 tag 会扩散到全部后端与 tag 镜像门，当前收益不足。formal `arg_no` 按源码参数序计算，避免记录发射位置改变编号 |
| `none` 与未使用参数 | 单值参数仍 `none`；无 reader 的多值参数判 `stack` 并保留 tuple 字段 | 保持 `typeHasOnePossibleValue` 单一路口；未使用参数仍按声明打包，caller 与 callee 的 tuple 版式不依赖使用信息 |
| 与站点内联的关系 | 独立判据，内联路径不混进 stack 传参改动 | 内联消除整层；若把两者混在一次改动，无法区分帧字节下降来自哪条规则，也难回滚 |

## 12. 实施时先要实测确认的点

这些不是重新开放设计方向，而是落地时应先看 IR／探针再定细节的实现验证点：

1. **第四参的机器属性**：`params` 是 `?*const anyopaque`，`addByValParamAttrs` 默认给它 `align 1`
   与 `readonly`；`addZfnHiddenParamAttrs` 在三区间之外按 callee 的 `StackParams` tuple 类型重述其
   `align` 与 `dereferenceable_or_null`（null 合法），并由 `check-zfn-abi-attrs` 对零字段 tuple／非空 tuple
   两种 callee 正向钉住，不把擦除指针默认属性误判成“隐藏区间 extent”。
2. **`dbg_param_ptr`／值记录的 gdb／LLVM 行为**：实测 LLVM 丢弃非入口块 formal `dbg.value`；
   因此 stack 参数改用首驱段 `dbg_var_val` 值记录（`arg = 0` local），gdb 在 yield 前可读、
   resume 后 unavailable，不出现 null 解引用；见 §8.3 与实现档。
3. **共享存储 alloca 的表示**：用带显式最大对齐的字节数组指针类型承载最大 size／align，确认
   `airAlloc` 发出的 LLVM alloca 尺寸与对齐正确，站点 bitcast 到各自 tuple 类型后字段 GEP 与
   store/load 的 `align` 属性不被低估；若 LLVM 对通过 bitcast 访问的 alloca 推导出过窄对齐，需在
   验证器／属性处固定来源，而不是改验收口径。
4. **`SpliceTables` 前置片段表的范围**：实测“锚点前置片段可含字段指针派生与 debug 值记录”
   沿用现有 `LoadsBefore` 通道即可满足 `Emitter.assertSplicesLaid`、`EmittedBody` 的支配与
   origin-mark 检查，未新增第二张表或第二套 emitter 模式。
5. **既有 `param-load` 语料的分档重钉**：逐例确认哪些旧 `zfn-param-*` 参数在 `ZFnParamFact.PassingMode` 下
   自然转为 `stack`、哪些仍是 `frame`；新增/调整语料时遵守“tests are specification”的纪律：
   为每档保留真实 reader 形状的钉子，不把旧 frame 放置钉子简单删成 stack 断言，也不为了维持旧 IR
   给测试加无意义的 post-yield 读来伪装 crossing。
6. **读数与登记**：落地后按 `conventions.md` 的取证命令采 `frame-bytes` 的 `params`／`child` 组、
   `param-crossing`／`param-load` 计数与优化面 IR 读数，更新 `perf-baseline.md`、`open-issues.md`
   水线及本档对应段落；未跑的优化档与矩阵不隐含通过。

## 12.2 落地结果与实现记录

实现已落在 `docs/discussions/2026-12-15-stack-param-passing-implementation.md`，记录逐项实现
取舍（四参 `params` 属性、决策发布、zcall 共享存储与单 call、spawn 自持 `.alloc`、stack reader
锚点、投递拒绝、调试值记录与源码序 `arg_no`）、新增语料／门与普查读数。本节设计档的现行描述
已按实际落地方案同步；若两者再出现分歧，以 `docs/z-spec.md` 与 `maintenance.md` 为准，并同步更新
两档。
