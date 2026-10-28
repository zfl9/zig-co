# ZST 与 comptime 边界审查：结果、局部量、`z_call` 与 yield 值

> 2026-10-28。源码审查记录；探针已在构建完成后运行，实测读数与结论见 §8。本文的“源码确认”
> 只表示代码路径已读到；早期 §3 的“待验证”已由 §8 的读数回答。活台账仍是
> `docs/open-issues.md`；本文不作判据。

## 1. 范围

上一份审查（`docs/discussions/2026-10-28-zfn-param-support-review.md`）覆盖了运行期形参的
帧槽错位，并把 comptime 形参判为已正确复用上游实例化。本文把同一问题面扩到：

- 零位/单值类型的**返回值**（`@spawn` 的 `Result`、`z_call` 的子结果）；
- 零位值的**局部量、地址、指针、block/if 结果**；
- `@yield` 的 `ResumeArg` 为零位类型时的值路径；
- `z_call` 结果未被消费、被多个普通调用消费、直接 `ret`/`store`；
- `comptime` 形参位于运行期形参之后/中间，以及纯 comptime 形参；
- 零位类型在 `switch`、`loop_switch`、错误联合、可选、ctx、slice 等结构中的落点。

术语按 Zig 的实际语义使用：

- **零位类型**：`@bitSizeOf(T) == 0`，典型是 `void`、`struct {}`、`[0]T`、单变体
  `enum`/`union(enum)`、`[N]Zero`；它们通常也只有一个可能值。
- **单值类型**：`typeHasOnePossibleValue != null`。本文沿用 Sema 的判据，而不是只看
  `abiSize == 0`；两者在本轮语料里大多数时候重合，但错误联合是反例：空错误集仍带错误码，
  `error{}!Empty` 不是零位类型，却有一个“成功”值。
- **comptime 形参**：实例化后已从 `FuncType.param_types` 消失；它既不占帧槽，也不出现在
  调用实参数组里。它与“运行期单值形参”是两条不同的路径，不能混为一谈。

## 2. 源码确认的既有缺陷（形参）

当前 `work/zig-src/src/z_lower.zig` 里，站点侧仍按**完整运行期实参位置**寻址子帧：

- `emitSpawnFrame` 遍历 `site.user_args`，写 `z_frame_field_param_base + cursor`；
- `emitChildCall` 遍历 `site.args`，写/读 `z_frame_field_param_base + arg_pos`；
- `assertPrologueSeeded` 仍以 `site.user_args.len` / `site.args.len` 作为 `param_count`，
  只检查字段存在，不比较字段类型或上界。

callee 侧和布局侧则只看到 `Sema` 发出的 `.arg`：`Zcu/PerThread.zig` 的
`analyzeFnBodyInner` 对 `typeHasOnePossibleValue != null` 的运行期形参直接绑定常量，不发
`.arg`；`Layout.init` / `splitBodyParams` / `BodyPrologue.rewriteStorage` 因而按“已存参数”
编号。中间出现零位参数后，站点与 callee 的槽号整体错开。

这与 `docs/open-issues.md` 的“z_fn 零位运行期形参的帧槽错位”一致；本文不重复修法。新增探针
只覆盖此前缺失的**返回值/局部量/yield/z_call 结果**维度。

## 3. 源码层面的候选缺口

以下按“读到的代码路径”记录，尚未用探针判定；每条都对应一个或多个 `tests-probe/zst-*`。

### 3.1 非 void 的零位返回值

`emitSpawnResultOperand` 只对 `child_result_ty == .void_type` 传 null；其他结果都取
`state.done` 字段地址并作为结果指针。`emitRetArm` 也只对 `.void_value` 跳过 store，其余结果
都走 `appendStore(result_ptr, operand)`。

因此：

- `Result = [0]u8`、`struct {}` 这类零位聚合通常会让 LLVM 的 `store` 在
  `hasRuntimeBitsIgnoreComptime` 处直接返回；可能只是无操作，预期能过。
- `Result = enum { only }` / `union(enum) { only: void }` 的 tag 是 `u0`。存储值在
  `airStore` 的零位短路之前要先 `resolveInst`/`lowerValue`，枚举/联合 tag 会走到
  `intType(0)` 一类路径，可能像形参单变体 enum 一样 ICE，而不是干净拒绝。
- `Result = ?Empty` 有 tag，`Result = error{}!Empty` 有错误码；它们不是零位结果，但 payload
  是零位，分别作为可选/错误联合的对照。

对应探针：`zst-return-empty-array`、`zst-return-one-enum`、`zst-return-one-union`、
`zst-return-optional-empty`、`zst-return-empty-error-union`。

### 3.2 `z_call` 的零位结果没有交付位置

`PlanTables.collectSites` 对 `!child_result_ty.hasRuntimeBits(zcu)` 的结果采取特殊路径：

- `uses == 0`：不登记 `call_result_slot_req`；
- `uses > 0`：若没有单一 `br`/`ret`/`store` 消费者，直接 decline；
- 只有单一 `br`/`ret`/`store` 消费者才可能走 `directDeliveryOk`。

但 `uses` 只统计 `br`/`ret`/`store`，不统计普通调用的实参。零位结果被 `take(e)` 这样的普通
函数调用消费时，既没有 slot，也没有 `pseudo_target`；`emitChildCall` 的 `deliveryPtr` 会
回退到父函数的 `result_ptr`（如果父非 void），或传 null（如果父 void）。前者把子结果写到
一个不是它的目的地；后者让子 `ret` 在 `emitRetArm` 中因 `result_ptr == null` 而 decline。

对应探针：`zst-zcall-empty-discard`、`zst-zcall-empty-discard-void`、
`zst-zcall-empty-two-uses`、`zst-zcall-empty-ret`、`zst-zcall-empty-store`、
`zst-zcall-one-enum`。

### 3.3 零位 `@yield` 值的使用

`PlanTables.collectStorage` 把 `!hasRuntimeBits` 的 `z_yield` 放进 `value_free_yields`；
`Layout.init` 不为它建 body slot；`BodyPrologue.placeYieldReads` 只处理
`yield_slot_req`，不处理 `value_free_yields`；`emitYieldArm` 只写 pc、跳 park label，
不把 yield 伪指令本身落成值。

这意味着 `const e = @yield();` 后如果 `e` 被普通调用/比较/返回使用，使用点仍引用一个没有
定义的值。`yield-void-bind` 只做 `_ = x`，所以没有覆盖这条路径。`zst-yield-empty-use`
和 `zst-yield-one-enum` 分别用普通调用和 `switch` 消费该值；`zst-yield-zero-array` 只读
`.len`，作为不产生值依赖的对照。

### 3.4 零位值的 block/switch 路径

- `emitBrArm` 的 `isValueCarrier` 只排除 `void`/`noreturn`，所以零位 `if` 表达式的 block
  仍可能被当作值容器；`Layout.init` 会给它一个零宽 slot，`emitBrArm` 会发 store。`store`
  对零位聚合通常会短路，但这条路径还没有端到端钉子。
- `emitSwitch` 对非 loop 的 `switch` 没有零位操作数特判；如果 Sema 没有把单变体 enum 的
  switch 折掉，case item 会走 `appendCmpEq`，把 `u0` 操作数送进比较。
- `emitSwitch` 对 `loop_switch_br` 的零位操作数有显式分支：有 case item/range 时直接
  `declineStep("body-walk-loop-switch-zero-width")`。这是**已知的拒绝**，不是错码；它可能是
  过严的合法程序拒绝，需用探针判定。

对应探针：`zst-block-value`、`zst-switch-one-enum`、`zst-loop-switch-one-enum`。

### 3.5 局部量、地址与 ctx

`localStaysOnStack` 对取地址、调用实参、跨 segment 的使用都会把局部量推进帧；
`FrameLayout` 允许零宽 slot，`frame-align-zero-sized-cross` 已覆盖“零宽 + 高对齐”的地址
稳定性和分配大小。尚未钉子的是普通零宽局部的地址/指针跨挂起，以及纯零尺寸 ctx 字段的读取。

对应探针：`zst-local-address`、`zst-local-pointer`、`zst-ctx-empty-field`；
`zst-slice-empty` 是“元素零位、slice 本身有位”的对照。

### 3.6 comptime 形参位置

`analyzeFnBodyInner` 用 `func.comptime_args.len`（总形参数，运行期位置为 `.none`）遍历
`param_body`，只对未预填的位置递增 `runtime_param_index`；`param_types` 是运行期序列。
按源码，comptime 形参位于运行期参数之后/中间应当正确，实例化后不会进入帧或调用实参数组。
`decodeCallSite` 的 `param_tys` 取 `callee_info.param_types` 的运行期前缀，同样与 comptime
位置无关。现有测试多把 comptime 参数放在前面，因此新增了位置探针。

对应探针：`comptime-param-after-runtime`、`comptime-param-middle`、
`comptime-param-zst-after-runtime`、`comptime-param-only`、
`comptime-param-zcall-after-runtime`。

## 4. 探针批次

`tests-probe/` 顶层，按 `run-probe.sh` 的可发现规则放置；`tests-probe/README.md` 的
“ZST / comptime edge batch (pending run)”有完整表。运行：

```sh
./work/run-probe.sh zst-
./work/run-probe.sh comptime-param-
```

构建完成后再跑；不要用旧二进制把构建中的源码读成结论。triage 规则不变：

- PASS 且断言正确 → 转进 `tests/`；
- 干净 REJECT 且语义上应支持 → 归入 `tests-bug/` 或继续协商；
- CRASH / 错码 → `tests-bug/`，并在 `docs/open-issues.md` 记录症状 + 机制 + 钉子；
- 仅作为对照的探针可以在结论后删除或保留在 `tests-probe/`。

## 5. 运行后的判读顺序

1. 先跑 `zst-return-*`：区分“结果指针/存储”问题与形参问题；如果单变体 enum/union 崩在
   `intType`/`lowerType`，与形参 ICE 属同一类零位值原子，但入口不同。
2. 再跑 `zst-zcall-*`：先看 `discard-void` 是否 REJECT，再看 `two-uses`/`one-enum` 是否
   留下未定义的 z_call 值；`ret`/`store` 是对照。
3. 再跑 `zst-yield-*`：`zero-array` 若 PASS 而 `empty-use` 失败，说明问题在“值被使用”，
   不是 ResumeArg 类型本身。
4. 再跑 `zst-local-*`、`zst-block-value`、`zst-switch-*`：分离“零宽存储无害”与
   “零宽比较/容器路径未处理”。
5. 最后跑 `comptime-param-*`；如果位置探针 PASS，纯 comptime 控制也应 PASS，且
   `comptime-param-only` 的帧读数应为 `params=0`（需要 `--debug-log z_lower` 复核）。

## 6. 不把“零位存储无害”当成支持

`codegen/llvm.zig` 的 `FuncGen.store` 在 `elem_ty` 没有运行期位时直接返回；这会让一部分
零位结果/参数“看起来能跑”，但**值在到达 store 之前已经经过 `resolveInst`/`lowerValue`**。
单变体 enum/union 的 `u0` tag 正是在这一层触发后端断言，而不是在 store 处安静跳过。因此：

- 不能用“PASS”推断所有零位值路径都安全；
- 也不能用“store 被跳过”推断没有越界写；站点仍可能先构造了字段指针/越界地址；
- 验收要看 IR（是否出现整帧之后的 GEP、`void`/`i0` 的 store/load）以及探针的实际返回值。

## 7. 结论：`void` 特判应提升为分层规则，而不是“零位 = void”

当前实现多次只对 `void` 特判，这是不完整的；但“所有零位类型都以完全相同的形式处理”这句话需要
拆成三层，否则会把“没有位”误当成“没有值”或“没有地址”。

### 7.1 三层判据

| 层 | 正确问题 | 判据 | 典型反例 |
|---|---|---|---|
| ABI/存储 | 这个值需要字节吗？ | `hasRuntimeBits` / `@bitSizeOf == 0` | `?void` 有 tag，`error{}!Empty` 有错误码，`*Empty` 有指针位 |
| 值语义 | 这个类型有一个可交付的值吗？ | `typeHasOnePossibleValue != null`；无值类型另走 unreachable | `noreturn`、空 enum、空 error set 没有值 |
| 地址 | 这个零位对象有可观察地址/对齐吗？ | 取地址、指针逃逸、显式 align 时保留零宽槽位 | `var z: [0]u8 align(64)`；`&e` 跨挂起 |

因此：

- **参数帧槽**应按 Sema 发 `.arg` 的同一判据 `typeHasOnePossibleValue == null` 决定，而不是
  站点自己用 `@sizeOf == 0` 再算一遍；否则会和 callee 的 `.arg` 序列错位。这个判据也解释了
  为什么零位但非单值的类型（如果有合法值）不能和 `void` 直接合并。
- **结果、`z_call` 子结果、`@yield` 值**按 `hasRuntimeBits` 决定是否需要存储；零位时不应传
  结果指针/不 store，但如果类型有唯一值，使用点必须得到这个 OPV 常量，不能像 `void` 一样
  把值丢掉。
- **局部量**不能只看 `@sizeOf == 0`：零字节但地址/对齐可观察时，帧里仍要保留一个零宽位置，
  否则地址身份或对齐承诺会丢。`tests/frame-align-zero-sized-cross.zig` 已经是这条的钉子。
- **comptime 形参**是另一条轴：它按显式 `comptime` 从 ABI 消失，不是“因为类型零位”而消失。
  纯 comptime 参数的帧读数应为 `params=0`；运行期零位参数仍要经过参数帧槽的一致性处理。

### 7.2 当前源码里的不一致特判

以下位置以不同判据回答相近的问题，是后续统一审计的入口（按符号名，不写行号）：

- `emitSpawnResultOperand`：只把 `.void_type` 当作“没有结果位置”；
- `emitPlan` 的 `void_result`：只对精确 `void` 关闭结果指针；
- `emitRetArm`：只对 `.void_value` 跳过 store；
- `PlanTables.collectSites`：只对 `.void_type` 跳过结果交付；
- `emitDriveResumeStore`：用 `abiSize != 0` 判断是否写 `.resuming` payload；
- `PlanTables.collectStorage` / `value_free_yields`：用 `hasRuntimeBits`；
- `Layout.init` 的 `loop_switch`：用 `operand_ty.abiSize(zcu) == 0`；
- 参数帧槽：Sema 用 `typeHasOnePossibleValue` 过滤 `.arg`，站点却按完整实参位置写/读槽。

这些判据在 `void`、`struct {}`、`[0]T` 上碰巧一致，但在 `?void`、`error{}!Empty`、空 error set、
零宽高对齐类型、`*Empty` 上会分叉。统一时不能只替换一个宏：参数要跟 Sema 的 `.arg` 判据对齐；
结果/yield/容器要按 `hasRuntimeBits` 处理并保留 OPV 值；局部量要额外服从地址/对齐。

### 7.3 对修法的约束

1. 先修参数帧槽错位：站点使用与 Sema 相同的单值谓词，**调用实参数组保持完整**，用
   `arg_pos` / `slot_pos` 两个游标；callee 的 `.arg` 序列和布局不改。
2. 再把结果/yield 的 `void` 特判提升为“无运行时位”路径：零位结果不传结果指针、不 store；
   但如果结果值被使用，必须把使用点改写成 OPV 常量，或保留一个稳定的零宽值路径。
3. 零位 `switch`/`loop_switch` 不要给 `u0` 生成比较：单值操作数应按 OPV 折叠/直接分支；
   无值类型按 unreachable 处理。现有 `loop_switch` 对带 item 的零位操作数显式拒绝，属于
   待判定的过严拒绝，不是错码。
4. 不要把 `@sizeOf == 0` 当作全局谓词：`?void`、`error{}!Empty`、`*Empty`、`[]Empty` 都不是
   零位值；零宽局部量的地址/对齐也需要零宽槽位。
5. 每条落地后补 IR 验收：不出现整帧之后的 GEP、`void`/`i0` 的 store/load、未定义的
   `z_call`/`z_yield` 值；再用 `tests-probe/zst-*` 的 PASS/REJECT/CRASH 读数归档。

本节是源码层面的结论；具体哪些路径真的错码、哪些只是拒绝，仍以构建后的探针读数为准。


## 8. 实测结果（2026-10-28，构建完成后）

> 追加注记：§9 的第二轮探针推翻了本节部分 PASS 的推论。`zst-return-one-union` 的 PASS
> 是字面量/OPV 折叠路径；同类型的 runtime 局部量返回会 CRASH。以 §9 的 runtime 读数为准。

探针批次在 `tests-probe/`，按构建后的 stage3 运行：

```text
./work/run-probe.sh zst-            pass=18 reject=3 crash=2 (total=23)
./work/run-probe.sh comptime-param- pass=5  reject=0 crash=0 (total=5)
./work/run-probe.sh zfn-param       pass=2 reject=0 runfail=7 crash=4 (total=13)
```

`zst-` 的 total 包含 `comptime-param-zst-after-runtime`，因为文件名也匹配 `zst-` 关键词。

### 8.1 结果分组

PASS（18）：

- 返回值：`zst-return-empty-array`、`zst-return-one-union`、
  `zst-return-optional-empty`、`zst-return-empty-error-union`；
- `z_call` 结果：`empty-discard`、`empty-discard-void`、`empty-ret`、`empty-store`；
- yield/局部量/结构：`yield-one-enum`、`yield-zero-array`、`local-address`、
  `local-pointer`、`block-value`、`switch-one-enum`；
- 其他：`ctx-empty-field`、`error-union-param`、`slice-empty`、
  `comptime-param-zst-after-runtime`。

REJECT（3）：

- `zst-yield-empty-use`：`z pass could not lower z_yield: emit-verify-dominance`；
- `zst-zcall-empty-two-uses`：`z pass could not lower z_call: emit-verify-dominance`；
- `zst-loop-switch-one-enum`：`body-walk-loop-switch-zero-width`。

CRASH（2）：

- `zst-return-one-enum`；
- `zst-zcall-one-enum`。

### 8.2 已确认的机制

**零位 enum 返回值的后端 ICE**：两个 CRASH 的栈都是

```text
airStore
  resolveInst
    resolveValue
      lowerValue
        .enum_tag => lowerValue(enum_tag.int)
          lowerBigInt
            intType(0) -> assert(bits > 0)
```

也就是说，`Result = enum { only }` 的返回值仍被当作普通非 void 结果送入 `airStore`；
`airStore` 在真正到达“零位 store 短路”之前，先解析了 `u0` 的 enum tag，触发 LLVM 后端断言。
`zst-return-one-union`、`[0]u8`、`?Empty`、`error{}!Empty` 的字面量控件都 PASS；§9 的 runtime
union 控件则 CRASH，说明这里的 PASS 是字面量/OPV 折叠，不是“所有零位返回都安全”。当前可
确认的崩溃至少包括单变体 enum 的 tag 和 `u0` 标量；修法仍应按“零位结果不存储、保留 OPV
值”统一处理，而不是只给 enum 加一个后端特判。

**零位 yield/z_call 值被普通消费时被拒绝**：`@yield` 的 `Empty` 值传给了普通函数，
`z_call` 的 `Empty` 结果被两个普通调用使用；两者都在 `emit-verify-dominance` 被拒。源码路径
与 §3.2/§3.3 一致：`value_free_yields` 和 `!hasRuntimeBits` 的 `z_call` 结果不建槽、不重写
使用点，伪指令本身没有落成值。注意 `zst-yield-one-enum` 和 `zst-yield-zero-array` PASS，说明
不是“所有零位 yield 值都坏”，而是“值被需要具体地址/普通调用消费”时缺少物化。

**零位 loop switch 的合法拒绝**：`zst-loop-switch-one-enum` 明确拒绝在
`body-walk-loop-switch-zero-width`；同一形状的普通 `switch`（`zst-switch-one-enum`）PASS，
所以这是 loop switch 的过严入口，不是普通 switch 的比较错码。

### 8.3 对结论的修正

- “`void` 特判不完整”成立；§9 的 runtime 控件把边界推回“零位值 store”本身：单变体 union、
  `[1]u0`、zero-bit packed 的 runtime 返回都会 CRASH，字面量 PASS 只是 OPV 折叠。已经造成
  ICE 的不止单变体 enum 标签，还包括 `u0` 标量和运行时聚合值。
- “所有零位结果都要特殊处理”仍成立，但应实现为“零位不 store、使用点取 OPV”，不能只把
  `void` 换成 `@sizeOf == 0`：`zst-zcall-empty-two-uses` 和 `zst-yield-empty-use` 证明，
  仅仅跳过 slot 而不重写值的使用点，会留下未定义的伪指令。
- `zst-zcall-empty-discard-void` 和 `zst-zcall-empty-discard` PASS，说明“零位结果被丢弃”
  本身可以通过；问题集中在**值被普通消费者使用**或**单变体 enum 结果被存储**。
- `zst-error-union-param` 第一版探针在函数体内写了 `_ = v`，被 Sema 以“error union is
  discarded”拒绝；改成 `if (v) |_| {} else |_| {}` 后 PASS。这是探针自身的错误，不能记为
  产品缺陷。
- comptime 形参位置 5/5 PASS；纯 comptime 参数的帧读数仍需用 `--debug-log z_lower` 复核
  `params=0`，但范围和值语义没有暴露新问题。

### 8.4 后续修法优先级

1. **零位值 store 的 ICE**：先修正确性。`emitSpawnResultOperand` / `emitRetArm` / `emitBrArm`
   对 `!hasRuntimeBits` 的结果/容器不建立存储路径；使用点取该类型的 OPV。验收：
   `zst-return-one-enum`、`zst-zcall-one-enum`、`zst-scalar-u0-return`、`zst-scalar-u0-zcall`、
   `zst-scalar-union-runtime-return`、`zst-scalar-union-block`、`zst-scalar-array-u0-runtime-return`、
   `zst-scalar-packed-u0-runtime-return` PASS；runtime 控件不回归。
2. **yield/z_call 零位值的物化**：把 `value_free_yields` 与 `!hasRuntimeBits` 的
   `call_result` 使用点重写成 OPV 常量，或保留稳定的零宽值路径；不能只跳过 slot。验收：
   `zst-yield-empty-use`、`zst-zcall-empty-two-uses` PASS，且 `yield-one-enum`/`switch`
   不回归。
3. **loop switch 零位操作数**：单值类型应按 OPV 折叠/直接分支，带 item 的合法形状不再被
   `body-walk-loop-switch-zero-width` 拒绝；验收：`zst-loop-switch-one-enum` PASS。
4. **参数帧槽错位**仍是独立缺陷：`zfn-param` 本轮仍为 2 PASS / 7 RUNFAIL / 4 CRASH，
   与 §2 和 `docs/open-issues.md` 的条目一致，不能把 ZST 修复当成它的替代。


## 9. 第二轮发散：字面量 PASS 的假阳性与新的零位 store

第一轮把“字面量返回”当成类型路径的证据，但零位值在 Sema 里可能被折成 void/OPV 常量，
于是同一类型只要换成 runtime 局部量就会走到真正的 lowering。以下 20 个探针全部在
`tests-probe/`，命令与读数：

```text
./work/run-probe.sh zst-scalar- zst-consumer- zst-yield-enum-call zst-yield-empty-store
pass=12 reject=3 crash=6 (total=21)

./work/run-probe.sh zst-   # both batches: pass=30 reject=6 crash=8 (total=44)
```

### 9.1 字面量 PASS 不等于 runtime 安全

| 类型 | 字面量返回 | runtime 局部量返回 |
|---|---|---|
| `union(enum) { only: void }` | `zst-return-one-union` PASS | `zst-scalar-union-runtime-return` CRASH `lowerType(.u0_type)` |
| `[1]u0` | `zst-scalar-array-u0-return` PASS | `zst-scalar-array-u0-runtime-return` CRASH `lowerType(array child u0)` |
| `packed struct { z: u0 }` | `zst-scalar-packed-u0-return` PASS | `zst-scalar-packed-u0-runtime-return` CRASH `lowerType(packed backing int u0)` |

这三对是同一类型、同一返回位置，唯一差别是返回值是否来自 runtime 局部量。因此：

- §8 的 `zst-return-one-union` PASS **不能**作为“单变体 union 返回已支持”的证据；
- 任何零位类型回归测试都必须至少有一个 runtime 值路径，字面量 PASS 只能作为控制组；
- 这也解释了为什么 `zst-scalar-u0-field`、`zst-scalar-array-u0`、`zst-scalar-packed-u0` 等
  **局部量** PASS：它们没有触发 `z_lower` 创建的结果 store，不能外推到返回值/容器值。

### 9.2 已确认的 store 入口

所有新增 CRASH 都仍然停在 `airStore`，但进入点不同：

| 探针 | 崩溃入口 | 机制 |
|---|---|---|
| `zst-scalar-u0-return` | `lowerValue(.int)` | `airStore` 先 `resolveInst` 零位 `u0`，`lowerBigInt` 调 `intType(0)` |
| `zst-scalar-u0-zcall` | 同上 | `z_call` 子结果 store 到结果指针 |
| `zst-scalar-union-runtime-return` | `lowerValue(.un)` → `lowerType(union)` | union payload 为 0 时 `lowerType` 走 enum tag `u0` |
| `zst-scalar-union-block` | 同上 | `emitBrArm` 把 runtime union 写入零宽容器槽 |
| `zst-scalar-array-u0-runtime-return` | `lowerValue(array)` → `lowerType(array)` | `lowerType` 不跳过零位数组元素 |
| `zst-scalar-packed-u0-runtime-return` | `lowerValue(packed struct)` → `lowerType(backing int)` | packed struct 的 backing int 位数为 0 |

共同点不是“只有 enum”，而是**零位值在 `airStore` 的 store guard 之前被解析**：

```text
emitRetArm / emitBrArm / emitChildCall
  -> store result/container
    -> airStore
      -> resolveInst(rhs)       // 这里先 lowerValue
        -> lowerValue/lowerType  // u0 enum tag / u0 int / array child / packed backing int
```

`FuncGen.store` 里的 `!hasRuntimeBits` 短路太晚；`emitRetArm` 只跳过 `.void_value`，
`emitBrArm` 只把 `void/noreturn` 排除在 value carrier 外，`emitChildCall`
对非 void 子结果仍传结果指针。修法应是**所有 z_lower 创建的零位 store 都不发射**，
并把值的使用点改写成 OPV；只在 `emitRetArm` 加一个 enum 特判会留下 union/array/packed。

### 9.3 普通消费者仍未物化

| 探针 | 读数 | 说明 |
|---|---|---|
| `zst-consumer-single-call` | REJECT `emit-verify-dominance` | 一个普通调用消费 `z_call` 的 `Empty` 结果；`uses` 只统计 br/ret/store，所以 `uses==0` |
| `zst-consumer-br-two` | REJECT `emit` | 两个 br 消费同一结果；`uses==2`，零位无 slot |
| `zst-yield-enum-call` | REJECT `emit-verify-dominance` | `@yield()` 的单变体 enum 传给普通调用 |
| `zst-consumer-switch-call` | PASS | `switch` 的 `z_call` 子结果是 void 且只有 else；不能外推到非 void 结果 |
| `zst-consumer-optional-wrap` | PASS | optional wrap 被 Sema 折叠，不能据此认为消费者路径完整 |
| `zst-consumer-volatile-store` | PASS | `Empty` 的 volatile store 没有形成真实值路径，控制组意义有限 |
| `zst-yield-empty-store` | PASS | 零位 `@yield` 值存局部量再读；Sema 折叠了这条路径 |

关键修正：**不需要“两个普通调用”才失败**；一个普通调用就够了。
`zst-zcall-empty-two-uses` 不是边界，只是更容易触发验证器的一个样本。

### 9.4 局部量与结果路径的边界

以下 PASS 说明“零位局部量”本身不一定崩，不能把 9.2 的结论扩大成“所有零位 store 都坏”：

- `zst-scalar-u0-local`：`u0` 局部量、地址、赋值跨挂起；
- `zst-scalar-u0-field`：`struct { z: u0, v: u32 }` 局部量；
- `zst-scalar-u0-volatile-store`：volatile `u0` store；
- `zst-scalar-array-u0` / `zst-scalar-packed-u0`：零位聚合局部量；
- `zst-scalar-enum-local-call`：单变体 enum 局部量被普通调用消费。

这些路径要么被 Sema 折成 OPV 常量，要么由 z_lower 的 alloc/load 路径安全跳过。真正的缺口在
**z_lower 自己创建的 store**（结果、容器、子调用结果、参数帧槽、spill）以及跨挂起后仍需
物化的零位值。

### 9.5 待验证的源码候选

以下尚未落探针，按风险排序：

1. **`noreturn` / 空 enum / 空 error set**：零位但**没有值**，与 `u0` 的 OPV 语义不同。
   `hasRuntimeBits == false` 现在把它们和“零位有值”混在一起；`Result = noreturn`、
   `ResumeArg = noreturn` 需要 compile-only 探针，确认是干净拒绝/不可达，而不是空指针 store。
2. **`emitSpills`**：`spillAnalyze` 接受 `.int` / `.enum` / `.union` / `.struct` / `.array` /
   `.vector`，没有跳过 `hasRuntimeBits == false`。如果某个零位值真的被 spill（不是被 Sema
   折叠成常量），`emitSpills` 的 `store` 会重复 9.2。需要构造“runtime 零位值跨挂起”的
   spill 形状，而不是普通 local。
3. **非 void 的 `switch (z_call ...)`**：`zst-consumer-switch-call` 已经证明 “void 子结果 +
   只有 else” 通过；`emitSwitch` 对非 void call 结果仍可能 `body-walk-switch-operand`。这不是
   零位专属，需用 `u32` 子结果另开探针，不能把 void 控件当成零位结论。
4. **`@intFromEnum` / `@tagName` 的 runtime 零位 enum**：可能生成 `u0` 中间值；如果 Sema
   不折叠，会走 9.2 的 `intType(0)`。`zst-scalar-enum-local-call` 只测了普通调用。
5. **`[0]u0` / `@Vector(0, u0)`**：`lowerType` 的 array/vector 分支先 lower 元素类型，长度为零
   也不保证跳过 `u0`；`[1]u0` 的 runtime 崩溃已证，零长度需单独确认。
6. **高对齐零位 Result / ctx**：`[0]u8 align(64)` 的 local 已有 `frame-align-zero-sized-cross`，
   但 `Result` 的 `state.done` 地址、`ctx` zero-size + high align 还没有对应钉子；alignment
   可能改变 task head/frame offset。
7. **`z_call` 子结果 `void` 而父结果非 void**：`deliveryPtr` 会回退父 `result_ptr`，把非空指针
   传给一个永远不写的 void 子调用；值上应无害，但需要确认不会让父结果位置被误标为已交付。
8. **`z_call` 结果用于 `wrap_optional` / 聚合初始化 / `@as` / `try`**：9.3 的 optional wrap
   PASS 是折叠结果，不代表 struct/array 初始化、错误 union 包装也安全；这些消费者都不在
   `uses` 的 br/ret/store 统计里。

### 9.6 修法顺序（更新）

1. **先消除零位 store**：`emitRetArm`、`emitBrArm`、`emitChildCall` 的直写、
   `emitSpawnFrame`/`emitChildCall` 的参数槽、`emitSpills` 都按“零位不 store”处理；值用
   OPV 替代。不要只在 `FuncGen.store` 加守卫，因为 `airStore` 已经先解析了 RHS。
2. **再补值物化**：`value_free_yields` 与零位 `z_call` 结果的所有读者改写成
   `typeHasOnePossibleValue` 常量；`uses` 的统计不能只覆盖 br/ret/store。
3. **区分三态**：无值（`noreturn`/空 enum/空 error set）→ unreachable/拒绝；零位有值
   （`u0`、`void`、空 struct/array、单变体 enum/union）→ OPV；有位值 → 原有 slot/ABI。
4. **loop switch / 零位比较**仍按 §7 的 OPV 折叠处理；参数帧槽错位仍是独立缺陷。

### 9.7 回归钉调整

- 第一轮的字面量 PASS 降级为控制组；runtime 版本才是钉子。
- 新增钉子：`zst-scalar-union-runtime-return`、`zst-scalar-array-u0-runtime-return`、
  `zst-scalar-packed-u0-runtime-return`、`zst-scalar-u0-return`、`zst-scalar-u0-zcall`、
  `zst-scalar-union-block`。
- 消费者钉子：`zst-consumer-single-call`、`zst-consumer-br-two`、`zst-yield-enum-call`；
  不再只依赖 `zst-zcall-empty-two-uses`。
- 控制组保留：`zst-consumer-optional-wrap`、`zst-consumer-volatile-store`、
  `zst-scalar-enum-local-call`、`zst-scalar-u0-local` 等，防止修法把已折叠路径改坏。
