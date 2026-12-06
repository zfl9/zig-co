# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### AllocStorage 地址流的过宽 escape 与打磨候选

**当前状态：** `useRole` 的 escape 臂（`src/z_lowering/AllocStorage.zig:297-309`）把
`call` 族、`z_call`、`ret` 族、`assembly`、atomic／cmpxchg 族与 switch／try 闭合臂一并判为
`address_escape`；`else => .escape` 兜住未教过的 tag。状态相关的 escape 集中在
`Flow.classify`（carrier 上的 `load`、值操作数位置、写进非 cell 的 `store`、cell 状态被
字节拷贝／聚合／切片）与 `merge` 的 join 冲突。`.br` 已经是 `derive` 到 `block_inst`，
不再是块值 escape。

**现状（过宽但安全）：** `call` 族／`z_call`／`ret`／`assembly`、整数算术丢 provenance、
写进不可追内存是真逃逸，维持 fail-closed。`try_ptr`／`try_ptr_cold` 的用户会被
`LoweredTry.lower` 改写到 flag／payload 替身，emission order 也只记录替身，地址流里没有
以 try 为 user 的边。`switch_br`／`switch_dispatch`／`loop_switch_br` 的 key 按 AIR 类型
只能是整数／枚举／错误集／bool，但 `@intFromPtr` 经 `bitcast` 会把地址 provenance 带进
整数 key，所以这三个臂理论上可命中；读这种 key 是观察地址位，不是发布，现判 escape
是过宽。`atomic_*`／`cmpxchg_*` 也是 tag 级一刀切：指针操作数是同步访问，值操作数才
可能把地址写进内存，同一个 verdict 区分不了两者。

**候选方向（按收益／风险排序，待讨论，未裁定）：**

1. `atomic_*`／`cmpxchg_*` 改成 state-dependent 臂：ptr 操作数 → `access`，
   value／expected／new 命中 tracked → `escape`，与 `.store` 的分工一致。
2. 先把 `.switch_br` 的 provenance 整数 key 改判 `observe`（仍过 segment 判据）；
   loop-switch 两个 tag 带隐式 slot store，要先证明 slot 是 drive-local 再谈。
3. 给 `alloc-promotion` 补结构化的 escape 事件（`inst`／`use_inst`／`tag`／`state`），
   让 reason 计数之外的 tag 构成可查；只在需要定位收益时补，不保留临时探针。
4. `trackedOperandState` 对 `aggregate_init`／`select` 每命中一个 tracked 操作数就重跑一次
   `Operands.walk`，可每个 user 只收集一次；纯编译期打磨，没有语义收益。

**边界：** 不把普通 call 的 sret 结果位置放宽成 borrow（那是 spec／ABI 决策），不做 cell
别名与字段级 cell 传播，不为了表格好看删掉 switch／try 的闭合臂。任何角色表改动都要
`role-coverage` 先红再恢复，并配同段／跨段正反 pin；日志改动要过 `log-schema`。

**完成判据：** 收窄前先有可复现的语料形状与放置计数读数，说明命中面和帧字节收益；
`run-unit.sh AllocStorage`、`role-coverage`、`alloc-storage-reach`、`alloc-load` 保持绿，
涉及日志时 `log-schema` 保持绿。主题收口前只跑 keyword 子集，水线不重写。

## 2. 当前水线（唯一基准）

指纹 `36f10d75f165ee47e28b182d65c4736a906e909e1f6506a5c4d5c86cbbad8787`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-06 收口）：下面每个读数都在这一指纹上取得，不混入其它树的数字。当前树的指纹以
`build/stage3/.source-stamp` 为准（`docs/` 不在指纹范围内；任何 `src/` 编辑都会前进它）。

本水线读数：

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 批量口径：全量 `./work/run-tests.sh` **808/808 PASS**；
  `./work/run-reject.sh` **146/146 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=56 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的
  声明顺序；`zfn-debug-info` 与 `branch-hints` 是按需工具，不在默认 56 门里。
- 门牙齿：`./work/gates/sweep.sh` **pass=183 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- 按需工具：`check-zfn-debug-info.py` 在 Debug／ReleaseSafe／ReleaseFast 三档正例与
  `-fstrip`／ReleaseSmall 两档负例全部通过；`probe-zfn-debug.sh` 的 gdb 探针在 yield 前后读出
  参数、局部与隐藏名 `z_task`／`z_frame`／`z_result`，普通函数对照通过；`check-branch-hint.py`
  在 pre-opt IR 上通过，覆盖 lowered 分支的 `!prof` 权重、扁平 `z_cond_br` 的 cold 降级、
  `try`／`try_cold` 成对形状与 payload 读的成功侧落点。

适用范围：本水线是 Debug 全量；发布档只跑了 zfn 调试语料（IR 门与 gdb 探针）与 `release-lowering`
门的钉住形状，不隐含三档发布套件通过；拒绝语料只在 Debug 跑过。
