# M1 实施方案：帧布局重构 + Task 类型系统（2026-08-25 定稿）

> 用户已拍板。接 docs/session-20260825-bugfix-handoff.md。
> 目标：146 测试**源码零改动**通过双后端矩阵。
> 分段：M1（本篇）→ M2（z_results 并入 locals，已拍板合并）→ M3 清理。

## 定稿接口面

```zig
TaskHeader = struct { canceled: bool }                 // 起步字段集（未来调度字段扩展）
Frame(f)   = extern struct {                           // 原 zframe 改造
    index: usize,            // resume label 地址；0=首次进入（仍在 offset 0）
    params: struct { p{n}... },
    locals: struct { l{n}... },                        // M1 暂不含 z_call 结果（M2 并入）
    children: union { c{n}... },                       // raw 内联维持（递归间接化另案）
    result: f's return type,
}
@Task()  = struct { header: TaskHeader }               // 擦除形态
@Task(f) = extern struct { header: TaskHeader, root_frame: Frame(f) }  // header@0, frame@8
```

| 接口 | 签名 | 说明 |
|---|---|---|
| actor lowering | `fn(task: *@Task(), frame: *Frame(f)) u8` | **无 params ABI**；体内参数引用 = 使用点从 frame.params.p{i} load |
| @Task(): type | 擦除 Task 类型 | |
| @Task(f): type | 绑定 Task 类型 | f 必须 z_fn 函数名；暂不强制暴露给用户代码（推断使用）|
| @task() | *@Task() | 直取 actor 的 task 参数（同 task 恒同值）|
| @spawn | (alloc, f, args) → !​*@Task(f) | store params 一次 → actor(task, &root_frame) |
| @resume | (*@Task()) → u8 | 收窄（删 var 裸帧旁路）；零 load 直接重入 |
| @cancel | (*@Task()) | 写 header.canceled |

**转换**：`*​@Task(f) → *​@Task()` 隐式协变（Sema coerce 内建，header@0 前缀位兼容）；
反向仅显式 @ptrCast；值级别不转换（尺寸不同）。

**field 重定向（测试零改的关键）**：Sema 对合成 Task 类型的 field access：
- `.result` → `root_frame.result`（133 处 rt.result）
- `.canceled` → `header.canceled`（9 处 @task().canceled）

## 当前实现锚点（动手前先复核行号，代码会漂移）

- synthesizeZFnFrameType：Sema.zig ~1437-1496（8 字段 {root,canceled,index,z_results,params,locals,children,result} extern）
- synthesizeFieldStruct / synthesizeFieldUnion：hash 去重复用机制（type_hash）
- zirZSpawn：~9084-9280（alloc sizeOf(Frame)、root=&frame 自指初始化、args[0]=frame_ptr 首调、wrap_errunion 返回）
- zirZResume：~9673-9765（params 重载循环 ~9733-9757 整段删除；args[0]=frame_ptr）
- zirZCall 子帧构造：~9370-9460（child.params store 循环、index/canceled 初始化 ~9425-9433）
- zirZCall label 后重入：~9440-9480（rp_params load 循环——删除；replay_args 只剩 [task, child_ptr]）
- 取消传播检查 9c：~9594-9625（load frame.root → bitcast → load .canceled 三跳 → 改直读 task.header.canceled）
- zirZTask(@task)：~23895（读 frame.root bitcast → 改直取 task 参数）
- deriveZFnFramePointers：~22253（bitcast z_frame_arg → 改用新 arg1）
- zEnterResumeSegment：~22300（boundary_seq++ + zEmitZLoadFrameRoot + derive + 三类 reload）
- zEmitZLoadFrameRoot：~22267 区（读入口槽 self → 双值中转改造）
- sema.z_frame_arg 字段：~80（新增 z_task_arg）
- cancel 注入（resume 时 canceled → index=done）：Sema.zig ~112-114 注释对应 finalize/back-fill 机制——搜索 is_canceled/ldone 相关
- CodeGen：z_load_frame_root 的 lower + @resume 调用约定（airCall 普通 call，入口 dispatch 在 actor 体首指令）——**动手前先读这段代码确认中转槽机制**

## 实施清单（建议顺序，每步可构建）

1. **类型合成**：TaskHeader/@Task()/​@Task(f) 三类型合成函数；Frame 删 root/canceled 字段（临时保留 z_results）；同步删两字段的全部读写点（spawn 初始化 ×2、z_call child 初始化 ×2、取消检查 9c、@task、cancel 注入）
2. **coerce 规则**：*​@Task(f)→*​@Task()（找现有指针 coerce 的内建特判区加规则）
3. **actor 双参数化**：三处调用点（spawn 首调/resume 重入/z_call 重入）args=[task,frame]；sema.z_task_arg 新字段；param 引用改帧槽 load（与 zReloadUserParams 合流：prologue 统一 load 或沿用其 inst_map 刷新机制）
4. **四内建适配**：@spawn（sizeOf(Task)、header init、强类型返回）/ @resume（收窄+删重载段）/ @cancel（header 路径）/ @task()（直取参数）
5. **field 重定向**：Task 合成类型的 .result/.canceled 访问翻译（structFieldPtr 入口查合成 Task 标记）
6. **CodeGen 中转**：z_load_frame_root 双值化（task/frame 两入口槽）——读完现有机制再定具体形态
7. **回归**：build-fast（grep error=0 且 BUILD_DONE）→ run-all 默认+--llvm 各 146/146 → fresh-cache 冒烟 cancel-basic/cancel-nested/task-pointer/net 系列

## 风险与坑（历史教训直接适用）

- z_load_frame_root 是「alternate-driving residue」坑的核心修复（resume jmp 进来参数寄存器不可靠）——双值化必须保持"每次入口从中转槽重读"语义，不许直接用寄存器
- 构建判定：grep -c "error:" == 0 **且** BUILD_DONE 行存在才算成功（f27/f28 教训：构建失败旧二进制照跑假结果）
- bash 命令参数绝不包引号包裹整条命令
- 多线程 stderr 乱序/abort 丢失——插桩一律文件追加写（std.fmt.bufPrint + createFile truncate=false + seekFromEnd(0) + writeAll + close）
- 验证一律 fresh cache（--cache-dir/--global-cache-dir 临时目录）
- 泛型/comptime 参数：comptime-only 无运行时槽的现状保留（synthesize 已过滤）；重入不需要 comptime 值（实例化体固化）——去掉 ABI 后这个特例自然消失，注意别在新代码里复活它
- @resume 收窄后错误消息更新（"@resume expects a task handle from @spawn"之类）

## M2 预告（独立回归轮）

z_results.r{i} 并入 locals.l{i}：scanZCallPromotions 与 scanZFnLocals 合并为单一有序扫描（ZIR 序交错排槽）；
zPromoteZCallResult/zReloadZCallResults 并入 locals reload 路径；需逐个核对 V53/V60/V61 不变量：
slot_src 统一、reload kind/pj=maxInt 标记、call/field_call 豁免登记、槽序双侧一致判据。

## M3 预告

root/canceled 帧字段残留死代码清理、注释全面更新（含 builtin.zig 若有文档）、progress.md V63 记录。

## 递归 z_fn（后续设计，本轮不做）

children 维持 raw 内联；递归需间接帧（环目标精准间接化方案待小抄）。

---

## M1 实施进度快照（2026-08-25 深夜，压缩前固化）

### 已完成的编辑（全部落盘，构建曾达 BUILD_DONE error=0，随后又加了修复待重验）

1. **AstGen.zig (~4346)**: z_fn 隐式参数 1→2 个（task/frame 均 `*anyopaque` 无名 param）
2. **Sema.zig**:
   - synthesizeZFnFrameType: Frame 字段 8→6 {index, z_results, params, locals, children, result}（删 root/canceled）
   - 新增 synthesizeTaskHeaderType / synthesizeAnyTaskType / synthesizeBoundTaskType / taskHeaderTy（单例 helper）/ isSynthesizedTaskPtrChild
   - funcCommon: z_hidden_params=2；校验循环跳过隐式参数、src_param_index=i-2；effective_param_tys 截断为双 op_ptr；z_fn_user_param_tys 登记（param_types[2..] 原样）+ user_param_tys 过滤 comptime-only；合成 bound task + 注册 z_bound_task_tys/z_any_task_ty
   - structFieldPtr 入口：Task 类型字段重定向（.canceled→header.canceled 两类形态；.result→root_frame.result 仅 bound）
   - zirZSpawn: 参数检查用 z_fn_user_param_tys map；alloc sizeOf(task_ty)；task_ptr=bitcast(raw)；frame_ptr=&task.root_frame(structFieldPtr)；header 初始化 canceled=false/root_frame_ptr=&frame/actor_ptr=bitcast(func)；index=0 写 frame；params store 循环类型源改 user_param_tys_entry；首调 args=[task_op,frame_op]；eu payload=task_ptr
   - zirZResume: 重写——收窄 *合成Task；擦除形态 any_task_ptr=addBitCast；header load actor_ptr/root_frame_ptr；actor_fn_ty=getFuncType({op,op}→u8)；call(actor)(task_op, frame_val)；零 params load
   - zirZCancel: 收窄 *合成Task → header.canceled=true
   - zirZTask(@task): 直取 sema.z_task_arg bitcast *@Task()
   - zirZCall: 参数检查用 map；child init 只写 index=0（删 canceled）；replay_args=[sema.z_task_arg, rp_child_ptr]（删 params load 循环与 child root 传递整段）；9c 取消检查改直读 z_task_arg→*@Task().header.canceled
   - zEnterResumeSegment: 加 z_task_arg=zEmitZLoadTaskRoot(block)；zirZCall 3b 段同样加
   - 新增 zEmitZLoadTaskRoot（AIR tag z_load_task_root）
3. **PerThread.zig (analyzeBodyInner)**: runtime idx==1→z_task_arg、idx==2→z_frame_arg/z_frame_ptr；用户参数不 emit airArg；param_body[2..] 显式登记进 z_param_insts 后照旧 zReloadUserParams
4. **Air.zig**: z_load_task_root tag 三处注册（enum/typeOf 分派/Liveness none 类别）
5. **CodeGen x86_64**: prologue 双槽（args[0]→z_arg0_slot 存 task、args[1]→z_arg1_slot 存 frame）；airZLoadFrameRoot 改读 arg1 槽；新增 airZLoadTaskRoot 读 arg0 槽；Liveness unused 特赦加新 tag
6. **llvm.zig**: airZLoadFrameRoot 返回 args[1]；airZLoadTaskRoot 返回 args[0]
7. **其他后端 switch 补分支**: Legalize/Liveness(2处)/Verify/print/types_resolved/aarch64 Select/riscv64/sparc64/wasm/c.zig
8. **Zcu.zig**: +z_fn_user_param_tys map、+z_any_task_ty、+z_task_header_ty、+z_bound_task_tys map（deinit 同步）

### 正在修的 bug（刚定位，编辑已做一半）

**问题**: @resume 报 "expects a task handle returned by @spawn"——spawn 处合成的 @Task(f) 与声明期 funcCommon 合成的是**两个不同类型**。根因: synthesizeFieldStruct 去重 key 含 zir_index(per-decl)，跨 decl 合成不同型。连带 TaskHeader/@Task() 也会分裂破坏前缀兼容。

**修复方案（编辑已完成一半）**:
- ✅ Sema.taskHeaderTy(): Zcu 级缓存单例（查 zcu.z_task_header_ty，null 才合成记录）；synthesizeAnyTaskType/synthesizeBoundTaskType 已改走它
- ⬜ **下一步**: spawn 里不再本地合成 task_ty——改从新 map `zcu.z_fn_task_ty.get(fn_tracked)` 取（funcCommon 合成后 put 进去）。需要: Zcu 加 z_fn_task_ty map；funcCommon put；zirZSpawn 改 get
- 注意: z_any_task_ty 单例模式已对（funcCommon 首个声明分析时初始化，后续复用）

### 尚未验证的运行时风险点（冒烟只跑到 @resume 校验失败）

- rt.result/.canceled field 重定向是否生效
- 双槽入口中转（x86_64 resume 直入段）是否正确
- cancel-in-loop 的 9c 检查路径
- @task().canceled 在 child fn 中
- Liveness 对 z_load_task_root 的段视图行为（同 z_load_frame_root 特赦）

### 构建与验证命令

- 构建: ./work/build-fast.sh（~4min，grep -c error: == 0 且 BUILD_DONE）
- 冒烟: rm -rf /tmp/m1s && work/zig-src/build/stage3/bin/zig run --cache-dir /tmp/m1s --global-cache-dir /tmp/m1s/g /tmp/m1smoke.zig（文件已在 /tmp）
- 全量: work/run-all.sh 默认 x86_64 与 --llvm 各 146 测试

