# D1 落地：混用 specimen 的等价改写迁移（2026-09-14）

## 0. 一句话

用户裁定 D1 = **A 维持禁令**（`zpass-final.md:53` 不动），62 个继承自旧 spec 的混用 specimen 按
spec 自带的等价改写修复：**32 例直接转绿迁入 `tests/`，30 例从"设计边界"转为真实形状队列**，
`tests-bug/` 内部残留混用体 **0**。

## 1. 裁定与依据

- 决策材料与原始理由考古：`docs/discussions/2026-09-14-d1-mixing-route.md`（§6 裁定、§7 原始理由复核、§8 处置口径）。
- 用户依据：`tests/`、`tests-bug/` 是**旧 spec 时代的继承资产**；冲突在于旧资产 vs 新 zpass spec，
  应改测试而不是改语言规则。实测支持：抽查 specimen 首入日期为 2026-08-15…09-03（早于 zpass spec 2026-09-04）。
- 复核结论：comp/leaf 二分**合理且承重**（两套 plant 机制确实不同），但"禁令"是该划分下的**保守边界**，
  非语义必然——原始三条理由中"帧合成二路径"已被统一帧推翻、"取消 leaf 归属"仍承重、"清晰度"是偏好。
  禁令不损失表达力，因为 spec §13.4 自带等价改写。

## 2. 迁移机制

裸挂起包成叶再调用：

```zig
// 改写前（spec 1.1 禁止）
z_fn worker() u32 { _ = @yield(); return 3; }
// 改写后（合法）
z_fn yield_leaf() void { _ = @yield(); }
z_fn worker() u32 { _ = z_call yield_leaf(); return 3; }
```

**挂起次数不变**（用户给出并实测确认）：`z_call` 只是连接器，真正停车的是叶里的 `@yield`；
`yield` 与 `resume` 次数匹配是唯一判据 ⇒ 断言（含数 resume 的驱动循环）**一律不改**。
32 例转正时断言全部原样通过，即此论断的实证。

## 3. 工具（全部入库 `work/tools/`）

| 工具 | 作用 |
|---|---|
| `zfn_bodies.py` | 共享扫描器：`zfn_bodies()` / `strip_comments()`。**两个工具必须切片一致**，否则普查与改写会分歧 |
| `census-mixed-zfn.py` | 普查：按 **z_fn 体**（非文件）统计混用体及其原语集合 |
| `rewrite-mixed-zfn.py` | 改写：只动混用体、幂等、`--dry-run`、断言 + 原子写（崩溃不留半成品） |

### 3.1 工具缺陷与修正（重要教训）

初版扫描器用"参数表后的第一个 `{`"当函数体，于是 `error{OutOfMemory}!u32` 这类返回类型的
**error set 花括号**被当成体开始 ⇒ 3 个混用体（`arraylist-local-cross:worker`、`fmt-allocprint-cross:worker`、
`string-slice-cross:worker`）从未被解析、静默漏改。

修正后（跳过类型关键字引入的平衡花括号组：`error{...}` 及匿名 `struct/union/enum/opaque`）重算，结论被校正：

| 项 | 修正前（已发布） | **修正后（准确）** |
|---|---|---|
| 混用体数 | 77 | **80** |
| 只含 `z_call` + void `@yield` | 76 | **80** |
| 另含其它原语 | 1（`promote-nested-depth` @spawn） | **0**（那个 `@spawn` 其实在 driver `main` 里，是错切片的产物） |
| 捕获 `@yield` 值 | 0 | **0** |

另一处修正：注释里的 `@yield` 不算代码（`strip_comments`）——否则 `// suspends 2, 3 (@yield inside loop)`
会触发误判。两条都被工具的自检覆盖（构造违规输入验证 fail-fast 生效）。

## 4. 迁移结果

- 改写 62 文件（`tests-bug/` 原地）→ 重跑 bug 套件：**32 pass**。
- 32 例 `git mv` 入 `tests/`；`tests-bug/` 剩 **43**（42 reject + 1 runfail）。
- `tests-bug/` 内**残留混用体 0**、`z_fn cannot mix` 首错 **0**。
- 验收（四线全绿）：

| 套件 | 结果 |
|---|---|
| `tests/` Debug | **407/407** |
| `tests/` ReleaseFast | **407/407** |
| `tests-reject/` | 37/37，注解对账 `OK`，守卫覆盖 `gaps=0` |
| `tests-bug/` | 43（42 + 1 runfail，`crash=0`） |

编译器源码**未改**（只改测试与工具）⇒ 按纪律不重建，直接用现有二进制验证。

### 4.1 剩余 43 例的新分类（"设计边界"已转化为形状队列）

| 首错 | 数量 | 归属 |
|---|---|---|
| `z_call marker reached codegen` | 33 | D 家族形状缺口 |
| `z_yield marker reached codegen` | 1 | D 家族（`vector-shuffle-splat`，item 23） |
| `@spawn target must return ResultType` | 3 | 用例 meta/类型不一致 |
| `unable to load 'epoll.zig'` | 3 | **测试卫生**：reorg 未随迁 `lib/`（G1 分类，实测） |
| inferred error set | 1 | 已登记 NYI |
| must-contain | 1 | `zfn-loop-spawn-pool`（G5 根因，首错是 must-contain） |
| runfail | 1 | `cancel-defer-unwind`（G6 / D3） |

## 5. 纪律执行记录（自审）

- **机械自审**：把工具作用在 HEAD 内容上，与工作区**逐字节**比对 ⇒ 62 例中 **58 例完全可复现**，
  4 例为**有意**的手工编辑（3 处过时 NOTE + 1 处贴着改写的行内注释），逐条核对通过。
- 手工首做的 `zcall-void-result` 发现两处与工具不一致（注释换行、`z_call yield_leaf();` vs
  `_ = z_call yield_leaf();`）⇒ 回归工具规范形，保证 62 例形态统一、可复审。
- 纯叶（`leaf`/`leaf_a`/`leaf_b`/`f0` 等）的 `@yield` 一律未动；每个改动文件的 `yield_leaf` 定义恰 1 次。
- `net-epoll-*` 三例也一并改写（形状已合法），但它们的 `lib/epoll.zig` 导入缺失仍未决（见 §4.1）。

## 6. 附：`@spawn` ResultType 不一致的用例缺陷（3 + 1 例）

D1 迁移后 triage 暴露出一类**纯用例代码错误**：`@spawn` 目标的 user return type 不等于
unit 的 `ResultType`。spec §1.3/第 68 行要求**严格相等**（Sema 比 interned 类型，不容忍强制转换；
无 `ztask_meta` 时缺省为 `void`），所以这类用例**无论如何都编译不过**。

| 用例 | 缺陷来源 | 修法 | 结果 |
|---|---|---|---|
| `fmt-allocprint-cross` | `6d3fac1e`（"revert semantic changes"）把 worker 签名改成 `error{OutOfMemory}![]u8`，而 meta 仍是 `0a15ae8f` 为原签名写的 `anyerror![]u8` | 把 worker 恢复为 `anyerror![]u8`（meta 是 unit 契约，漂移的是 worker） | 真实首错现形（`z_call` marker NYI），归入形状队列 |
| `multi-comptime-param-cross` | `7e5f5f83` 给"需多实例"的用例硬塞单根类型 meta，并把多余 spawn 自我合理化为 "pin the gate" | 按语料自身成文惯例（`tests/zfn-generic-multi-instance-cross.zig:6-8`）：能对上 root 的实例走 `@spawn`，其余实例由 call-flavor root 用 `z_call` 触达（非 root callee 免门） | **转正** |
| `zfn-comptime-type-zcall-cross` | 同上（u32/u16/u8 三实例） | 同上（u16/u8 经 root 的 `z_call`） | **转正** |
| `zfn-loop-spawn-pool`（同源，lint 发现） | `2dd1cff9` 把 meta/mid 显式化为错误联合，却漏了 `leaf` **也是** spawn 目标 | `leaf` 返回类型同步为 `error{OutOfMemory}!u32`（零行为变化：`sum += try rt.state.done` 本就 `try`） | 真实首错现形（G5 的 must-contain） |

**新工具**：`work/tools/check-spawn-meta.py` —— 该类缺陷的 lint。要点：
- 泛型实例化**不判定**（返回类型含 `comptime T: type` / `anytype` 参数或 `@TypeOf` 时，只有 spawn 点才定型）；
- 只扫 forward 语料（`tests-reject/` 故意钉这条守卫，见 `rej-spawn-restype-mismatch.zig`）；
- 已用构造夹具自检：真命中 1 条、泛型跳过 1 条、匹配项不报。

**未修（属方案选择，留待裁定）**：`control-if-else-chain` 的 meta 是 `error{}!u8`，而 worker 写 `!u8`（推断错误集）
⇒ 撞的是 **inferred-error-set NYI**（已被 `tests-reject/rej-zfn-inferred-errset-*` 三个钉覆盖）。
该用例名为 if-else 链，其真实覆盖被这个推断集挡住；显式化即可解封，但会改变一条 NYI 用例的性质，故不擅自改。

验收（只跑受影响关键词，未改源码 ⇒ 不做全量回归）：两例 PASS 后转正（tests 407→409），
`fmt-allocprint-cross` 与 `zfn-loop-spawn-pool` 首错分别落到 `z_call` marker NYI 与 must-contain（tests-bug 43→41）。

## 7. 附：spec §1.2 把 spawn 门与 callee 免门写明白

§6 的排查暴露了 spec 的一处**表述缺口**（不是错误）：两条事实本来各自都在，但没被连起来，也没写透泛型的比较粒度。

| spec 原文 | 缺口 |
|---|---|
| `:68` @spawn 目标约束：f 必须 z_fn 且 **user return type == ResultType**（零函数体分析） | 没说泛型 f 是**按实例化后的 R 逐个比较** |
| `:69` z_call callee 返回无限制 | 没说这是**同一个 z_fn 的另一条路**、且**不设 ResultType 门** |

两者隔了 4 行，读者要自己拼出"同一模板 spawn 受门、z_call 免门"——而那两例用例栽的正是这个坑。

**补充内容**（`docs/zpass-final.md` §1.2，4 行替换 2 行）：给 `:68` 加上"泛型 f 按实例化后的 R 逐个比较 ——
同一模板 `f(u8)` 可 spawn、`f(u16)` 被拒"，给 `:69` 加上"**不设 ResultType 门** —— 同一 z_fn 经 z_call 使用时
R 任意，只有作为 @spawn 目标时才比较"。§5.1 第 1 步的复述保持原样（配方本就简短，细则归 §1.2）。

**实测依据**（临时探针，已删）：`ResultType = u8` + `z_fn f(comptime T: type, v: T) T`：

```
@spawn(alloc, f, .{ u8, 7 })                 → PASS
再加 @spawn(alloc, f, .{ u16, 300 })          → error: @spawn target must return ResultType 'u8', found 'u16'
                                                （错误仅指向 u16 那行 16:35，说明同 unit 内 u8 的 spawn 已通过）
```

机制（源码）：实例化时 `zEvalGenericRetTy`（`Sema.zig:6950`）只解析**返回类型表达式**（配上实例化实参），
在 `:8346-8364` 把各自的 R 登记到 `z_fn_user_ret_types`；spawn 处 `zCalleeUserRetTy`（`:7058`）**实例优先**查表，
再按 interned 类型**严格相等**比较（`:7562`）。

**续补（同日，用户裁定）**：推断错误集（IES）限制**也写进 spec §1.1** —— 明确「R 必须原型期可解析 ⇒
`!T` 不支持（编译错）」并给出原因（循环依赖 + 自 spawn 死锁）；实现计划仍归台账 item 21（spec 只定规则，
不跟踪状态）。之所以能守恒地这么写：该限制是**架构不变量**（R 在原型期就要定 ABI 与帧布局）的直接推论，
而不只是“暂时没做”；若将来支持 IES，改动的是这条不变量（需先解决循环依赖），spec 届时随之修订。

## 8. `control-if-else-chain`：显式化后直接转正（用户裁定）

该例的 `!u8` 是**推断错误集**，撞的是 IES 限制；但它名为 if-else 链，IES 只是顺带的。用户裁定：
**推断错误集属明确的不支持项（spec §1.1 新增条款；守卫已由 `tests-reject/rej-zfn-inferred-errset-*` 三钉
覆盖）⇒ 显式化为 `error{}!u8`**（体不可能失败，推断集必为空）。

```zig
-z_fn worker(s: u32) !u8 {
+z_fn worker(s: u32) error{}!u8 {   // 推断错误集不支持，把集合写出来
```

改完**一处即直接 PASS** ⇒ 转正（tests **409→410**、tests-bug **41→40**）：说明 if-else 链（含 switch 值
臂 + 跨段尾值 + 交付）形状本就支持，原先被 IES 限制挡住。这是「去掉遮蔽后真实首错即通过」的又一例。

副作用：forward 语料里**再无**任何用例依赖 IES ⇒ 台账 item 21 的实现计划不受影响，但“急迫性”下降。

## 9. T6 逐例定性：inbox 现存的形状族（2026-09-14）

方法：用编译器自带的拒绝点追踪跑全量（`ZIG_CO_ZFLAGS="--debug-log z_lower"`），survey 的扫描循环
在**判断每条指令之前**打点，故"最后一条 `comp survey scan` 行"就是被拒之处；再配合 `--verbose-air`
读该处的 AIR 形状。全部 38 例的 `site` / `last_scan` 见当日会话日志（聚合表另存 `work/tmp/triage-census.txt`）。

| 族 | 例数 | 被拒之处（`last_scan`） | 形状与缺的东西 |
|---|---|---|---|
| **catch / 错误联合解包** | 9 | `block`（内含 `is_non_err`） | `block { 站; is_non_err; cond_br(成功臂 → 值, 失败臂 → catch 值) }` = **站后双臂值 join 容器**。`try z_call` 已支持（错误路径直接返回），`catch` 需要**值 join** |
| **环内站** | 8 | `block`（`while`/`for`） | 站位于循环体内，恢复路要**跳回环体内部**（旧台账 T4「环内站」） |
| **if / 条件位** | 5 | `block` / `cond_br` | `if (z_call …)` 条件位；双臂各投递一个结果（`branch-promote-both`）；`orelse` 捕获 |
| **switch 臂** | 3 | `switch_br` / `block` | N 臂容器 + 臂内站 + 尾站消费（旧 recon 已判 L，且无 `appendZSwitchBr`） |
| **z_call 结果入更大表达式** | 4 | `popcount` / `ptr_elem_ptr` / `struct_field_val` | 结果被算子/元素指针/调用实参消费（`m ^= …`、`grid[0].x += …`、`list.append(…, z_call …)`） |
| **尾返回变体** | 2 | `ret_safe` | 站后尾返回的分支变体（`branch-promote-else-yield`、`cancel-in-loop`） |
| **spawn 相关（G5/D2）** | 2 | — | `z_fn` 内 `@spawn` 不算 marker（`must contain`）/ 两级 spawn |
| **leaf 形状** | 1 | — | `vector-shuffle-splat`：`@yield` 结果进向量算术（`z_yield` marker） |
| **运行时缺陷** | 1 | — | `cancel-defer-unwind`：survey 通过（扫 21 条），运行期失败（G6/D3） |

**结论**：38 例不是"一个 bug 的 38 个症状"，而是 **6 个独立的合成特性**（catch 值 join、环内站、
条件位、switch 臂容器、表达式位消费、尾返回变体）+ 2 个非形状项（spawn 语义、运行时缺陷）。
每族都是 pass 的机制扩展（旧台账已把 T4 各族估为 L）。**"今天全部消灭"不现实**；
建议按"族 × 例数 ÷ 工作量"起手：**catch 族（9 例）→ 环内站（8 例）→ 表达式位（4 例）**。

### 9.1 附带修好的测试卫生问题

`tests-bug/net-epoll-{basic,errors,fanout}.zig` 曾因 reorg 未随迁 `tests/lib/` 而报 `FileNotFound`，
把真实首错遮住了。实测：**`..` 逃逸模块根被 Zig 拒绝**（`import of file outside module path`，
`Zcu/PerThread.zig:2268` 的 `isNested(imported_mod.root)`），而直接编译 `tests-bug/x.zig` 时模块根
就是 `tests-bug/`。故用**符号链接** `tests-bug/lib -> ../tests/lib`（`isNested` 是词法判断，不解析链接）：
单一来源、零重复。结果：`basic`/`fanout` **直接通过并转正**（tests 410→412），`errors` 现显真首错
（catch 族）。该链接在最后一个使用者转正后可删。

## 10. catch-join 首期：常量 fallback 形状收敛（2026-09-14）

§9 的 catch 族 9 例中，5 例收敛到同一形状并转正：`zfn-const-catch`、`zfn-catch-var`、
`zfn-catch-cross-unwrap`、`inferred-catch-cross-suspend`、`net-epoll-errors`
（tests 412→417，tests-bug 38→33）。剩余 4 例各有超出首期范围的构造：
`net-retry`（if 臂内第二个 catch）、`catch-errswitch-cross`（switch fallback）、
`zfn-erru-nested`（错误联合向上传播，非 catch）、`fmt-allocprint-cross`
（defer + catch-return）。

### 机制

`z_call f() catch C` 的 AIR 是 `block { 站; is_non_err; cond_br }` 双臂值 join 容器
（§9.1 前文已读出形状）。首期承认的容器：非 void 块，体 = 求值前缀 + 单站 +
`is_non_err` + 终结 `cond_br`，成功臂解包 payload，失败臂走 trace  plumbing + 常量
fallback，双臂无站/无控制流/无返回/无调用。实现（`z_lower.zig`，单文件约 300 行）：

- `decodeStationSite`：把顶层 `.z_call` 分支的解码逻辑原样抽成共享函数，
  顶层扫描与 catch 接纳用同一套 callee/arity/frame 规则。
- `catchJoinStationOf`：只读识别，附带逃逸检查（除站外，容器内部 def 不得有
  外部非 dbg 使用者；站的使用点走既有 marker-spill 登记）。
- `catchJoinHoists` + 接纳期提升：Sema 把实参计算（如 `n+100`）包进块体内，
  接纳时把站前前缀按源码顺序送入前一段（首站进 `pre_code`，否则进上一段），
  发射时从容器体摘掉（`rewriteCatchJoin`，仿 `rewriteNestedExit`），前缀恰好求值一次。
- `segFlowHolds` 扩展：容器体与双臂共享容器的段成员身份，marker 门与发射一致。
- cond-collect 跳过已登记的 join 容器（视同 `catchOf`）。

### 施工中抓到的两处真 bug（均已修，均有测试覆盖）

1. 体扫描 allowlist 漏了终结符 `cond_br` 自身（`catchOf` 是显式放行的）——
   首轮构建后 0/5，补一行即 2/5。
2. 实参前缀未提升会导致首进入 use-before-def（S_k setup 要实参，但前缀随容器
   在段流后执行）——读 AIR 发现 `add_safe` 在块体内后补提升，5/5。

水位：`tests/` **417** 双模式全绿，`tests-reject/` 37 + `gaps=0`，
`tests-bug/` **33**（32 拒收 + 1 运行失败），零崩溃。

## 11. return-dispatch 尾：错误联合直接返回收敛（2026-09-14）

§10 剩余 4 例中的 `zfn-erru-nested`（错误联合向上传播，非 catch）关闭：
`return <dynamic error union>` 的 AIR 是裸 `cond_br(is_non_err(v))`，
双臂各一个 `ret(v)`（失败臂先调普通 `returnError` 做 trace plumbing）。
实现（`z_lower.zig`，约 340 行；谓词/门禁沿用首期手法，survey 侧一次通过）：

- `RetDispatch{cond,likely_ret,unlikely_ret}` + `retDispatchOf` 只读识别
  （终结裸 cond，值类型 == R，双臂终结 ret 同值，普通调用只许一条路）；
- 主扫描把 dispatch 终结符当终端交付路由（`dispatch_ret` 进 `z_ret`），
  trace-restore 兄弟块（void 单 cond 块）原样随流；
- 7 处 `z_ret` 豁免点同步豁免 sibling ret（`retDispatchRetOf`）；
- `traceRestoreHolds`：dominance 门把 restore 容器体内使用点视为容器同段
  （接纳期保证被判 check 已在当前段，跨段读直接拒）。

### 施工中返工一次：发射形状违反结构规则

首版改写把双臂 ret 换成 store + `z_br(DONE)`，LLVM 报
`Invalid instruction with no BB`。根因：后端 `airCondBr` 不建续接块，
发散 cond 必须收束其外层 body（`appendCondBr` 注释：
"re-entry arms always end with br to converge, a structural requirement"；
`genBody` 的 cond_br 分支亦有说明）。终版收敛为 join 块
（`block { cond(check, then=[br], else=[call?, br]) }`，即 catch 容器形状），
terminal 交付原样存完整 error-union 值。教训：先验证发射端结构约束再写接纳
（本次 survey 侧 300 行一次通过，发射假设错了白搭，还搭进去两轮死代码
准入位置试错）。

附带最小复现 `tests/zfn-erru-dispatch-min.zig`（单站 + `return r`）一并转正。

水位：`tests/` **419** 双模式全绿，`tests-reject/` 37 + `gaps=0`，
`tests-bug/` **32**（31 拒收 + 1 运行失败），零崩溃。

## 12. catch 族剩余三例的边界实测与重排（2026-09-14 下午）

§10 剩余 4 例中 `zfn-erru-nested` 属尾返回（§11 已收）；真正 catch 族剩 3 例，**三例形状互不相同**：

| 例 | 形状 | 缺口 |
|---|---|---|
| `catch-errswitch-cross` | 容器 fallback 臂 = `switch_br`（各臂 `br(容器, 常量)` + `.cold` else 调 `corruptSwitch` + `unreach`） | fallback 臂只允许“trace 管道 + 常量”，需放宽为“**任意纯值臂**” |
| `net-retry` | 站位于 `if (r == 0)` **void 块臂内**（第二个 catch 容器） | 条件站（同 16 例大族），非 catch 专属 |
| `fmt-allocprint-cross` | `allocPrint(...) catch return error.OutOfMemory` + `defer free` + 尾 `return allocPrint(...)`（ret-dispatch） | catch 容器 + 臂内早返回 + defer 三者叠加 |

### 12.1 fallback 形状边界的三个实测（零构建）

用同构探针控制变量（`tests-probe/cs-if-fallback.zig` 保留为边界钉；常量对照件测得后删除）：

- `catch 7`（常量 fallback）：**PASS** —— 站与 `is_non_err` **在容器块体内**（`block { dbg; 站; is_non_err; cond_br }`），
  即 §10 已承认的形状。
- `catch |err| (if (err == error.TooBig) 111 else 0)`（if 表达式 fallback）：**REJECT** —— 站仍**在容器内**，
  差别只在 fallback 臂：它含**嵌套纯值块**（`cmp_eq` + 双臂 `br(块, 常量)`）、**两个** `unwrap_errunion_err`，
  且臂尾 `br(容器, 嵌套块值)` 的操作数是**内部值而非常量** ⇒ 被“常量 fallback”门拒。
- `catch |err| switch (err) {...}`（`catch-errswitch-cross`）：**REJECT** —— 与前两者都不同：
  **站与 `is_non_err` 在容器块外**（顶层 `z_call` + `is_non_err` + `block{cond_br}`），容器体仅 `[cond_br]`。

⇒ fallback 形状每变一次，Sema 给出的容器布局就变一次（常量 fallback 站内、switch fallback 站外），
所以“再补一个形状”是**逐例定制**，不是一次泛化。

### 12.2 逐例拒绝点复检（`--debug-log z_lower` 全量实测）

在账形状族的**最后一条 `comp survey scan`** 重测（方法同 §9）：

| 例 | 拒绝点 | 定性 |
|---|---|---|
| `bitops-u64-cross` | `popcount` | 纯运算白名单缺条目 |
| `arraylist-local-cross` | `struct_field_val` | 纯投影白名单缺条目 |
| `structarray-elem-cross` | `ptr_elem_ptr` | 纯地址推导白名单缺条目 |
| `stress-bigframe-manylocals` | `ptr_elem_ptr` | 同上 |
| `block-multi-zcall-result`、`slice-fill-cross-suspend`、`stress-loop-zcall`、`stress-mix-everything`、`string-slice-cross`、`zfn-print-multi` | `block` | 环内站 / 条件站族 |

⇒ **“表达式位消费”4 例全部只撞 `compRematOk` 白名单**（`:7564` 单点），与环内站/条件站无关 ✗。

### 12.3 重排建议（待拍）

| 选项 | 内容 | 例数 | 代价 |
|---|---|---|---|
| A | 纯可重物化白名单扩展（`popcount`/`ctz`/`clz`/`struct_field_val`/`ptr_elem_ptr` 等） | ≤4 | S–M（单一谓词 `compRematOk`） |
| B | catch fallback 泛化为“任意纯值臂”（含嵌套纯块与 `switch_br` 常量臂） | 1–2 | M（识别器 + escape/段门复核 + 探针转正） |
| C | **D 本体**：站位于容器臂/环体内部 + 恢复路重入容器（`arm_sites` 机制泛化：单臂站、非 void 子值、每路径投递、N 臂、环体） | **17** | XL（需先出设计文档，参照 §5.5b 路数） |

推荐序列：**A（立即，验证式）→ C 设计文档 → B**（B 的收益只有 1 例，且其“任意纯值臂”泛化正好被 C 的臂机制覆盖）。

### 12.4 A 已施工：纯派生准入首期（2026-09-14 傍晚）

落地 = `compRematOk` 补入一组**纯派生**标签（沿用“每个门自己的白名单、不动 `compPureData`”的既有拆分风格）：
位内省（`clz`/`ctz`/`popcount`/`byte_swap`/`bit_reverse`）、元素·字段派生
（`struct_field_val`/`struct_field_ptr`/`struct_field_ptr_index_0..3`/`ptr_elem_ptr`/`ptr_elem_val`/
`slice_elem_ptr`/`slice_elem_val`/`optional_payload_ptr`）、指针谓词（`is_null_ptr`/`is_non_null_ptr`）。
准入依据：每个都是操作数的确定性函数，无副作用无控制，因此按段重放必得同一值（与 `ptr_add`/`array_elem_val`
同类）；同族变体早已分别落在 `loopArmDataOk`（元素值投影）与 `earlyRetPure`（字段指针 0..3）。

结果（一次构建 + 一次实测）：`bitops-u64-cross`（`popcount`/`ctz`）、`structarray-elem-cross`
（`ptr_elem_ptr`/`struct_field_val`）**转正**（tests 419→421，双模式全绿；reject 37/37 + `gaps=0`；
inbox 32→30）。

同族剩余两例的**新拒绝点**（实证，供后续切片直接起手）：

| 例 | 新拒绝点 | 缺的能力 |
|---|---|---|
| `arraylist-local-cross` | `inst=59 tag=block`（`block{loop{load/store…}}`） | 环内站（循环容器内无站但需环机制；与 8 例同一族） |
| `stress-bigframe-manylocals` | `inst=153 tag=block`（`&&` 短路链的**嵌套纯块**） | 容器体内嵌套纯容器（`pureFlowBodyOk` 显式禁 `.block`；与 `labeled-block-break-zcall` 的块值家族同源） |

中途尝试过“把 `pureFlowBodyOk` 基谓词从 `compPureData` 换成 `compRematOk`”（一步把 bigframe 从 `%93` 推到
`%153`）——因为该例仍未转绿，按“无测试收益不下放”纪律**已回退**，留作嵌套容器切片的一部分。

水位：`tests/` **421** 双模式全绿，`tests-reject/` 37 + `gaps=0`，`tests-bug/` **30**（29 拒收 + 1 运行失败）。

### 12.5 C（容器内站位）设计草案已出（2026-09-14 晚）

`docs/discussions/2026-09-14-container-interior-station.md`：17 例实测坐标 + 现状机制盘点（臂模型的四处硬编码、
段流无“容器内部”概念、环机制排除站）+ A/B/C 选项对比 + C1–C5 切片表与施工纪律。
**待用户拍板**：是否接受 A+B 分工（if/switch 静态化、loop 用容器内续接标签），或先只做 C1（4 例）验证代价。

### 12.6 降层错误研究成立，P0 架构债已登台账（2026-09-14 晚）

用户提问“形状组合爆炸是否是很多 bug 的根因、是否该彻底重构”，遂做四实现对照研究（LLVM/GCC/rustc/zig 0.10.1），
结论与产物：

* **产物**：`docs/discussions/2026-09-14-uniform-lowering-study.md`。
* **结论**：偏差是**降层错误**——在结构化 AIR 层做本应在 CFG 层做的协程劈分，因此必须逐形状识别容器并逐形状豁免交付；
  四实现均在已展开 CFG/MIR 上变换（resume index switch + 跨挂起值进帧），无需形状枚举。
* **范围界定**：inbox 30 例中 **26 例受形状枚举影响**（容器内站点 24：if·条件位 11／环内站 8／switch 臂 3／嵌套容器 2；
  其中 17 为 D 本体严格子集；另 catch fallback 布局分叉 2）；余下 **4 例为非形状缺陷**（spawn 语义 2、leaf `z_yield` 1、
  运行时缺陷 1），**不计入重构理由**。
* **轴 B 澄清（一次口径纠正）**：pc 派发**不是**“跳表 + indirectbr”，而是**无表的“基址 + 偏移”计算 goto**——
  挂起点写 `trunc(labeladdr(R) − labeladdr(0))` 到帧首 `u32`，entry 读回后 `base + pc` 再 `indirectbr`；
  函数内除 entry 外全静态。已同步进入 `docs/zpass-glossary.md`（`dispatch`/`pc` 条）与 `zpass-open-issues.md` **D9**。
* **建议路径**：阶段 0 spike（AIR flatten + 仅覆盖 if 族 4 例）→ 阶段 1 统一发射 → 阶段 2 数据流省略层 → 阶段 3
  帧布局单一构造器 + verifier + 组合式测试生成器。等待用户就“是否执行阶段 0 spike”拍板（D9）。


