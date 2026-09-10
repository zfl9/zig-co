# alloc-free-cross 攻克全记录（V82-3e）

> 泛型实例方法（`Allocator.alloc/free`）结果跨 `@yield` 提升——方法级
> 泛型实例化的最后一个硬骨头。2026-08-30 转正 `tests/alloc-free-cross`
> （42 ✓），双后端矩阵 268/268 全绿。
>
> 本文记录完整攻克链（机制 + 调试方法论 + 实证），是 splititerator-ptr /
> arena-methodchain（同属泛型族 C 类）的直接参考。

## 1. 用例形态

```zig
z_fn job(alloc2: std.mem.Allocator) !u32 {
    const p = try alloc2.alloc(u32, 4);   // 方法级泛型调用 + try 包裹
    defer alloc2.free(p);
    p[0] = 6;                              // 指针派生写（写堆）
    @yield();                              // 挂起边界
    const q = try alloc2.alloc(u32, 4);    // 第二段再分配
    defer alloc2.free(q);
    q[0] = 36;
    return p[0] + q[0];                    // 期望 42
}
```

四个叠加难点：
1. **方法级泛型 ret_ty**：`alloc` 的返回类型 `Allocator.Error![]T` 依赖
   方法自身泛型参数 T（调用点实参推导）——scan 期无法静态反推
2. **try 包裹**：`const p = try ...` 的解包结果跨段——try 的 AIR 块
   （label/br 结构）不能跨段引用
3. **指针派生写**：`p[0] = 6` 写堆不改槽头——快照守卫不能误判为
   槽污染
4. **airArg 槽冲突**（运行期）：z_fn 隐式双参（task/frame）跨 call
   恢复槽与 alloc 返回值落盘槽冲突——frame 基址损坏

## 2. 编译期攻克（Sema 层）

### 2.1 zSMRT 跨文件 ZIR 读取（zirStructMethodRetTy）

方法 ret_ty 反查：从 struct 类型声明期 ZIR 解析 declaration → value_body
→ func 的 ret_ty。**关键坑**：

- `sinfo.zir_index.resolveFull(ip)` 得到 `{file, index}`——struct 声明
  ZIR 在**声明所在文件**。原实现用调用方 `sema.code` 索引，错位读垃圾
  （V82-3d 实证 decls_len=3 假数据）。
- 修复：`zcu.fileByIndex(zir_tracked.file).zir` 读声明文件 ZIR，后续
  code 切片全用该 code。
- `NullTerminatedString` 是**每文件索引**——decl name 比较改**字符串
  内容比较**（`std.mem.eql(u8, name.toString(), ...)`）。
- method self 不占 args_body 槽——`first_real` 跳过 self 后从 0 数。

### 2.2 zGenericMethodRetTy（zGMRT）——方法级泛型实例化

`alloc2.alloc(u32, 4)` 的 ret_ty 求值：

1. 从 field_call extra 取实参 body（`[start 偏移表, 指令数组]`，arg_idx
   的 body 从偏移读）
2. 逐参数：`resolveInlineBody` 求值 comptime 实参（调用方上下文——
   sema.code 未切换，实参在调用方文件）→ `resolveValue` → 查
   `generic_inst_map`（param_comptime inst → interned）
3. 切换 code/inst_map 到**声明文件**（同 zSMRT）
4. `resolveGenericBody` 求 ret_ty body——closure_get 从实例 struct
   captures 取（实例 captures 已固化）

实证：`ret_ty ok 22635`（`Allocator.alloc` → `[]u32`）。

### 2.3 try 包裹提升

`const p = try alloc2.alloc(u32, 4)`——try 解包结果跨段。原实现纯依赖
重放，旧段 try AIR 被跨段引用 → Liveness dead-track 崩（%50 tag=try）。

修复链（Sema.zig）：
- **scan 期**：`scanZCallPromotions` field_call case 额外收集 try zinst
  进 pcalls（python 第二次出现替换定位；窗口 8→16）
- **plainCallRetTy**：try 条目特判——operand 的 error_union payload 类型
  （maybe_ty 命名避免 shadow）
- **zirTry 尾部**：`zPromotePlainCallResult` 钩子（非重放期）——解包
  payload 入提升槽，返回 load_ref
- **zirTry 头部短路**：重放期（z_reanalyzing）直接 return try_inst——
  避免重放重复发射 try AIR（曾在尾部判断导致第二段重复发射）
- **zReplayPromotedCall 扩展 .try**（重放期短路路径）
- **zPromoteConstSnapshotRead 开头**：目标已在 reloads 表则跳过——
  避免二次提升生成悬空 load（旧 load 被覆盖后 Liveness dead-track 崩）

### 2.4 zIsPtrDerivedStore——指针派生写放行

`p[0] = 6` 的写目标链 `slice_elem_ptr → bitcast → alloc(pointer)`——
根是**指针/slice 槽**，写堆不改槽头 → 快照守卫放行（不污染槽）。

判定：沿 `ptr_elem_ptr/ptr_add/slice_elem_ptr/load/bitcast` 剥壳 16 层，
到帧槽 ptr（`z_frame_slot_ptrs`）看槽类型是 pointer → true；到
alloc/inferred_alloc 根看类型是 pointer → true；其他 false。

### 2.5 zReloadZCallResults 两遍处理

**坑**：HashMap 无序迭代——kind=1（ref-copy）条目可能先于 pj 槽刷新
执行，用旧段死 load 生成新链 → dead-track。

**修复**：两遍处理——先刷新 pj/帧槽 load，再处理 ref-copy。

## 3. 运行期攻克（CodeGen 层）——airArg 专用入口槽

### 3.1 症状链

1. 编译期修复后：seg2 `p.len=0`（`index out of bounds: index 0, len 0`）
2. 最小复现（`const p = try alloc(...); @yield(); return p[0]`）：
   seg1 p.len=4、seg2 p.len=0

### 3.2 调试方法论（可复用）

| 手段 | 用法 | 实证 |
|---|---|---|
| verbose-air | `--verbose-air` | %55 load / %56 allocCopy / %57 store 链 |
| wip_mir | `--debug-log wip_mir -j1` | `mov [@22],rax; mov [@23],rdx` 落盘 |
| gdb watchpoint | `watch *(ulong*)frame+0x30` | 抓到提升写入者 0x11408ff |
| gdb 断点打印 | 断点处读 rsp 偏移槽 | frame+0x30={堆ptr,4} 正确、seg2 读反 |
| QDIAG 埋点 | `Z_CO_QDIAG=1` 门控 | AIRARG/BITCAST/SPILL/DIE 全链 |

**关键纪律**：MIR 日志必须 `-j1`（多线程交错不可用）；gdb 断点
resume 入口读 frame 必须经 `rsp+0x28`（槽内值），不能直接用 rdx
（resume 后 rdx 是垃圾）。

### 3.3 根因定案

- MIR/objdump 定案：`%27=call alloc` 结果落盘
  `mov [@22],rax; mov [@23],rdx`，随后 `%28=bitcast(%1)` 经
  `mov rax,[@23]` 恢复 frame 参数——**%1 的 long=load_frame(23) 与
  call 结果槽 22/23 冲突**，frame 指针被 alloc 返回值覆盖 → 后续槽
  派生全部错位。
- 14 处 %1 long=load_frame(8)（专用槽，修复生效）vs 8 处 long=
  load_frame(23)（通用 spill 槽）——**通用 spill 的恢复槽与其它指令
  结果槽复用冲突**。
- gdb 实证：job 入口两次进入 rax=task 基址、rdx=frame=task+0x18
  完全正确——参数传递无误，错在后端恢复。

### 3.4 修复（CodeGen.zig airArg）

```zig
// 前两个参数（task/frame）直接以【专用入口槽】形态返回，
// finishAir 把 tracking 登记为 load_frame(专用槽)
var final_result = result;
if (self.fn_is_z and !self.mod.strip and self.z_airarg_count < 2) {
    const slot = if (self.z_airarg_count == 0) self.z_arg0_slot else self.z_arg1_slot;
    for (result.getRegs()) |reg| self.register_manager.freeReg(reg); // 释放源寄存器
    final_result = .{ .load_frame = .{ .index = slot, .off = 0 } };
    self.z_airarg_count += 1;
}
return self.finishAir(inst, final_result, .{ .none, .none, .none });
```

- 专用槽在 prologue（`z_fn: entry prologue`）由 `allocFrameIndex` 分配
  并写入（每次进入重写、dedicated，永不与其它槽冲突）
- **必须**在 finishAir 之前改 result 形态（finishAir 才 put tracking）
- **必须**释放源寄存器（freeReg）——否则 checkInvariantsAfterAirInst
  崩（tracked register not in use）
- **教训**：曾把修复放 finishAir 之后改 tracking（getPtr 拿不到）、
  又误插 airAlloc（死代码污染 z_airarg_count 计数）——最终方案是
  改 result 形态而非事后改 tracking

### 3.5 本轮踩坑（纪律强化）

- **测试文件必须放项目目录**（work/tmp/），禁止 /tmp——af-min3 丢在
  /tmp 导致与真测试脱节（got=0xAAAAAAAA 误判为 bug，实为无 p[0]=6
  的 GPA 未初始化正常行为）
- 字符串验证构建版本：`strings stage3/bin/zig | grep QDIAG`——防
  旧二进制误判（ZSLOT 打印丢失那次）
- 日志必须 io 重定向到项目内文件（work/tmp/*.log）

## 4. 回归教训

**optional-ptr-cross 回归**（q.? 读 null）：`zPromoteConstSnapshotRead`
的 `contains(x)` 跳过检查过宽——把**帧槽 load 登记**（pj=maxInt，
zirLoad 的局部/参数读取）也当成"已提升"跳过，导致 `const q = p` 的
q 快照无独立槽，seg2 读 p 槽新值（null）。

修复：跳过条件收窄为**真提升条目**（`pj != maxInt`）——帧槽 load
登记不阻止 const 快照提升（q 需要独立槽）。

**通用教训**：快照语义（const q = p 的 q 独立于 p 后续写）是红线——
任何"跳过提升"的优化必须确认不破坏快照独立性。

## 5. 现状与后续

- tests-reject 定性表 7 → 6（仅剩 fail-splititerator-ptr-cross /
  fail-arena-methodchain-cross 两个 C 类在账）
- 后续：splititerator-ptr（zFieldCallObjTy 补 field_ptr 链 obj 形态；
  `var it = std.mem.splitScalar` 非方法 namespace 函数 + 方法级泛型 T）、
  arena-methodchain（方法链中间值无 const 绑定无槽）——方法级泛型
  实例化（zGMRT/zSMRT）已通，这两例的攻坚可直接复用本记录的
  调试方法论与机制
