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

本指纹下的工具改动（编译预算按优化档推导、按用例注解做 mode-scope 排除）复测读数——编译器指纹
未变，`tests/` 与 `work/` 不在指纹范围内：

- Debug 全量 `./work/run-tests.sh` **808/808 PASS**。
- `ZIG_CO_ZFLAGS="-OReleaseFast"` 与 `"-OReleaseSmall"` 全量各 **807/807 PASS**，`timeout=0`：
  `resume-after-done-panics` 按 `// mode-scope: safety-only` 在 safety 关闭的档位整例移出 plan，
  plan 头行与矩阵日志都列出该排除；三档 Release 的 per-unit 编译预算为 120 s。
- `./work/gates.sh` **pass=58 red=0 skip=0**（新增 `mode-scope` 门；`case-batches` 的 `--check`
  覆盖四档的排除账）。
- 门牙齿：4 条 `mode_scope_*` **4/4 PASS**；完整 189 条牙齿未在本水线复跑，最近一次全量
  是旧集的 185 条全绿。

上一行为指纹 `e3eda372` 的全量读数（发布档部分描述的是当时的工具：mode-scope 排除与按档预算尚未
落地，已由上面的复测取代）：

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

适用范围：Debug 全量与发布档全量的历史读数在行为指纹 `e3eda372` 上取得；当前编译器指纹下重测了
Debug 与两档 release 全量，读数如上。发布档不再有预期红：唯一的 safety-only 用例按自己的
注解被排除，而不是放宽断言。内存与墙钟读数跨机不可比。
