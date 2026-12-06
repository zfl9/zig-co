# z-dialect 待办（open issues）

> 本文件只放两样：**当前 open 的事项**与**当前水线**。
> 已关闭实现的判词写在承载该规则的文档、源码注释与测试里；“不做”的裁定与重开判据在 `closed-issues.md`；
> 语义、窄拒绝与良构条件以 `z-spec.md` 为准；命令、报数口径、取证纪律与测量方法在 `conventions.md`
> （§2 命令，§4 取证）；失败与诊断在 `failure-handling.md`。过程与旧读数用 `git log` 查。

## 1. 当前 open 条目

### 发布档矩阵的 mode-scope（编译预算已按优化档推导）

**当前状态：** 预算一半已收口：`ZIG_CO_RUN_COMPILE_TIMEOUT` 不再固定 60 s，默认值由
`work/lib/optimize-mode.sh` 从 `ZIG_CO_ZFLAGS` 的 `-O` 推导——Debug 60 s，三档 Release 120 s
（判据与编译器一致：`src/codegen/llvm.zig` 的 codegen opt level 只看 `optimize_mode == .Debug`，
三档 Release 都跑 LLVM 的 aggressive pipeline）；显式导出仍然优先。

剩下的缺口是 mode-scope：`resume-after-done-panics` 在源码注释里写明 Debug/ReleaseSafe-only，
但 `run-tests.sh` 与 `gen-case-batches.py` 没有按 optimize mode 排除用例的机制：ReleaseFast/Small
全量每次都带一条可解释的红，无法用六词 verdict 直接判定发布档全绿。

**要做的事：** 给用例与计划增加按 optimize mode 排除的机制，声明落在用例自身的文件头注释
（`// mode-scope: safety-only`，按 safety 维度而不是“release”维度：ReleaseSafe 仍有 safety，
必须照跑），由 `gen-case-batches.py` 在分组前应用，摘要显式列出被排除的用例与数量；
`ZIG_CO_NO_BATCH` 路径走同一套解析。不另造白名单。

**边界：** 不改 `conventions.md` §2 的六词 verdict 与“默认只跑 Debug、Release* 只在里程碑”的
频率纪律；不把 safety-only 用例改成发布档可通过的断言；不为省编译时间放宽超时到
“编译失败也不红”；排除只作用于编译/运行面，不影响 Debug 全量的 total。

**完成判据：** 默认 `ZIG_CO_ZFLAGS="-OReleaseFast"` 全量不再出现编译预算 TIMEOUT；
发布档全量 verdict 在排除已声明的 safety-only 用例后为全绿；`gates.sh` 默认全量与 Debug
全量保持绿。120 s 默认尚无 ReleaseFast 全量读数：以该次全量为准，仍然 TIMEOUT 时先补读数
再调档，不先放宽。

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
只能是整数／枚举／错误集／bool；loop-switch 指源码 `switch` 中以 `continue :label <operand>`
回到同一 switch 的形状，`switch (&v)` 这类指针 key 会被 Sema 拒绝。但 `@intFromPtr` 经
`bitcast` 会把地址 provenance 带进整数 key，所以这三个臂理论上可命中；读这种 key 是
观察地址位，不是发布，现判 escape 是过宽。`atomic_*`／`cmpxchg_*` 也是 tag 级一刀切：指针操作数是同步访问，值操作数才
可能把地址写进内存，同一个 verdict 区分不了两者。

**候选方向（按收益／风险排序，待讨论，未裁定）：**

1. `atomic_*`／`cmpxchg_*` 改成 state-dependent 臂：ptr 操作数 → `access`，
   value／expected／new 命中 tracked → `escape`，与 `.store` 的分工一致；同一 drive 内的
   `@atomicLoad(&local, ...)` 因此可以留栈。收益取决于语料里有没有原子操作。
2. 先把 `.switch_br` 的 provenance 整数 key 改判 `observe`（仍过 segment 判据）；
   loop-switch 两个 tag 带隐式 slot store，要先证明 slot 是 drive-local 再谈。
3. 给 `alloc-promotion` 补结构化的 escape 事件（`inst`／`use_inst`／`tag`／`state`），
   让 reason 计数之外的 tag 构成可查；只在需要定位收益时补，不保留临时探针。
4. `trackedOperandState` 对 `aggregate_init`／`select` 每命中一个 tracked 操作数就重跑一次
   `Operands.walk`，可每个 user 只收集一次；纯编译期打磨，没有语义收益。

**边界：** 不把普通 call 的实参当 borrow（callee 可以保存指针）；后端为 sret 生成的
alloca 不进地址流，zcall 的 result 指针由 lowering 在放置之后拼出，落点由 `SlotLayout`
决定（frame／spill／entry-zone stack），也不是这里能收窄的边。若以后把 result-location
operand 提到放置之前，先要 spec／ABI
给出只写、不留存的契约。不做 cell 别名与字段级 cell 传播，不为了表格好看删掉
switch／try 的闭合臂。任何角色表改动都要
`role-coverage` 先红再恢复，并配同段／跨段正反 pin；日志改动要过 `log-schema`。

**完成判据：** 收窄前先有可复现的语料形状与放置计数读数，说明命中面和帧字节收益；
`run-unit.sh AllocStorage`、`role-coverage`、`alloc-storage-reach`、`alloc-load` 保持绿，
涉及日志时 `log-schema` 保持绿。主题收口前只跑 keyword 子集，水线不重写。

## 2. 当前水线（唯一基准）

指纹 `06f7ef125fdd09507ca053a7d80a39a7a82181db536888ae63853f9fceb70591`
（`build/stage3/.source-stamp`；内容指纹，`LC_ALL=C`，跨机可比）。
本水线（2026-12-06 收口）：行为面全量在 `e3eda372` 上取得；当前指纹只改了 `src/Sema.zig` 的
一处标记注释与工具/文档名称（`index-cast` → `enum-cast`），按 §2 的纯注释口径用抽样验证，行为
读数沿用 `e3eda372`，不把注释改动说成全量重测。当前树的指纹以 `build/stage3/.source-stamp` 为准
（`docs/` 不在指纹范围内；任何 `src/` 编辑都会前进它）。

本指纹抽样：`./work/run-tests.sh zcall string-slice allocprint control-if-else` **101/101 PASS**；
`./work/run-reject.sh zcall` **14/14 REJECT**；门 `enum-casts` 与其两个牙齿（unmarked 红、
marked 绿）均通过。

上一行为指纹 `e3eda372` 的全量读数：

- `./work/build.sh` **BUILD OK**（增量，stage3 Debug）。
- Debug 批量口径：全量 `./work/run-tests.sh` **808/808 PASS**；
  `./work/run-reject.sh` **146/146 REJECT**；`./work/run-unit.sh` **151/151 PASS**。
- 结构门：`./work/gates.sh` **pass=57 red=0 skip=0**。门集合是 `./work/gates.sh --list` 的
  声明顺序；`zfn-debug-info` 与 `branch-hints` 是按需工具，不在默认 57 门里。
- 门牙齿：`./work/gates/sweep.sh` **pass=185 fail=0 skip=0**。
- 形状矩阵：`./work/run-shape.sh` **156/156 PASS**。
- 发布档全量（`ZIG_CO_RUN_COMPILE_TIMEOUT=300`）：`-OReleaseFast` **807/808 PASS**，
  `-OReleaseSmall` **807/808 PASS**，`-OReleaseFast -fstrip` **807/808 PASS**；三档的唯一红都是
  safety-only 的 `resume-after-done-panics`。`-OReleaseFast` 与 `-OReleaseSmall` 两档
  `./work/run-reject.sh` 均 **146/146 REJECT**。默认 60 s 的单 unit 编译预算在 ReleaseFast
  全量下会把一个批量 unit 判 TIMEOUT（连带 576 例），必须用 300 s 口径读发布档矩阵。
- 内存／调度／LLVM 形状盘点与按需工具（`check-zfn-debug-info.py`、`probe-zfn-debug.sh`、
  `check-branch-hint.py`）未在行为指纹上复跑：本主题的代码改动只到 Sema 的 UserRet 侧表键空间
  与一处标记注释，不改 AIR、帧版式、发射序或调试信息；上一指纹 `36f10d75` 的读数与仪器口径见
  `perf-baseline.md` §2.62。

适用范围：Debug 全量与发布档全量在行为指纹 `e3eda372` 上测得；本指纹的 delta 只有注释与工具
名称，抽样已过。发布档除已写明的 safety-only 外全绿，
该红是边界，不算新 bug。发布档的编译预算已按优化档推导，剩余口径见本文件第一条 open 项（mode-scope）。
内存与墙钟读数跨机不可比。
