# 会话交接 2026-09-11 晚：崩溃簇 B2/B3 根治 + stage3 版本串改源码指纹

> 接班入口：先读本文件，再按需展开引用文档。
> **一句话**：本轮清掉两个编译器崩溃簇（B2 9 例、B3 3 例，crash 16 → 4），并治本了一个
> **每次提交都触发 4 分钟全量重编**的基建缺陷；下一步是 B4（3 例）+ B5（1 例）。

## 1. 基线状态（接班即可用）

| 项 | 值 |
|---|---|
| 仓库 / 分支 | `/root/zig-co` / **`master`** |
| HEAD | `4b4c562a`（本文件提交后前进一/两位） |
| `tests/`（320） | **185 pass / 126 reject / 5 runfail / 4 crash** |
| `tests-probe/`（124） | **111 pass / 13 reject / 0 其它**（恒红守卫语义） |
| `tests-reject/`（15） | **0 pass / 15 reject / 0 其它** |
| `tests-bug/` | 3 reject（在账症状，符合预期） |
| 编译预算 | 60s 与 900s **逐项一致**（`timeout=0`）⇒ 预算已非判定旋钮 |
| 工作树 | 本文件提交后应为干净（`git status --short` 空） |
| 编译器 | `work/zig-src/build/stage3/bin/zig`，版本 `0.15.2+ztask.<源码指纹>` |

**注意分支**：已从 `z-pass` FF 合并回 **`master`**（`z-pass` 分支保留但不再使用）。
本轮之后所有工作都在 `master`。

## 2. 本轮落地（3 个提交）

| commit | 内容 |
|---|---|
| `d0d9d9ad` | **stage3 版本串改用源码指纹**：提交不再触发全量重编 |
| `4b4c562a` | **B2 根治**：var-framing 的 alloc 枚举越出 body 树（原 9 例 crash） |
| （本批） | **B3 根治**：z_fn 用户形参的 by-ref 表示（原 3 例 crash）＋ 台账/进度文档 |

### 2.1 `d0d9d9ad`：stage3 版本串 = `work/zig-src` 源码指纹

**问题**：一次纯 git 提交（源码逐字节不变）触发 **3m59s 全量重编**。根因：`build.zig`
每次 `zig2 build` 都跑 `git rev-parse --short=9 HEAD` 造版本串，而版本串**参与 zig 的缓存键**
（`Compilation.zig:2134`、`Zcu/PerThread.zig:109`），一变则 import `build_options` 的 **45 个文件**
全部重编。**提交改的是 git 元数据，不是编译器内容。**

**设计：两份产物，两种 metadata**

| 产物 | 何时改变 | metadata |
|---|---|---|
| zig2（bootstrap） | 仅 `--full` | commit hash（**保持不动**） |
| stage3（测试对象） | 每次编辑 `work/zig-src` | `src/` + `lib/std/` + `build.zig` 内容指纹 |

**改动**（3 文件 +61/−17；`build.zig` 逻辑仅 4 行）：

- `work/zig-src/build.zig`：新增 `-Dversion-metadata`，给了它就跳过 git 查询
- `work/zig-src/CMakeLists.txt`：新增 `ZIG_STAGE3_VERSION_METADATA` + **独立**的
  `ZIG_STAGE3_VERSION_ARGS`，只挂 `add_custom_target(stage3)`，**不进** `ZIG_BUILD_ARGS`
  （后者会被写进 `build/stage3.args` 被增量路径原样读回，configure 期冻结的值必然陈旧）
- `work/build.sh`：`SOURCE_FP` 只算一次，同喂版本串与陈旧戳；**空指纹直接 exit 2**
  （否则产出 `0.15.2+ztask.`，而 `Builtin.zig:58` 对每个用户程序跑
  `SemanticVersion.parse(...) catch unreachable` ⇒ 造出编译不了任何东西的编译器）

**关键取舍**：`conventions.md §6` 明文禁止把版本串硬编码进 `build.sh`，故**未**在 shell 里拼串，
也**未**用 sed 解析 `build.zig`（那会造出第二个构造点）。改为让 `build.zig` 开 metadata 入口。

**验证**：`--full` 后 configure 报 bootstrap 版本 `0.15.2+ztask.e23faaccc`（zig2 仍是 commit 串），
stage3 报指纹串 ⇒ 两侧分离；提交后再跑 `./work/build.sh` = **0.312s**（原 3m59s）。

**披露的语义代价**：stage3 的 `zig version` 与用户程序可见的 `builtin.zig_version` 不再含提交
哈希，溯源交给 git。版本比较语义不变（`+` 后是 build metadata，仍等于 `0.15.2`）。

### 2.2 `4b4c562a`：B2 var-framing 的 alloc 枚举越出 body 树（9 例）

**根因在扫描域，不在扫描本身。** 三处 var-framing 扫描（`zLoopSiteOf`、`zLoopBodySiteOf`、
`lowerLeaf`）都遍历**整个 `air_instructions` 数组**找 `tag == .alloc`，而 Sema 会往该数组追加
**不属于任何 body** 的指令，其中一条恰好 tag 为 `.alloc`：`Sema.analyzeCall` 为通用函数的**每个
运行期参数**生成一条类型载体（上游原码）：

```zig
// We need a dummy instruction with this type. It doesn't actually need to be in any block,
// since it will never be referenced at runtime!
try sema.air_instructions.append(gpa, .{ .tag = .alloc, .data = .{ .ty = arg_ty } });
```

其 `.ty` 装的是**参数类型**而非指针（典型：`allocator.alloc(u8, n)` 的 `n: usize`）⇒
`childType()` 求 `usize` 的元素类型 ⇒ `InternPool` unreachable。
原记录的“F1 族 / print-in-z_fn 假设”**不成立**，与 print 无关。

**为何不能只判指针类型**：重写侧（`lowerLeaf` 尾）同样扫全表把 alloc 用户换成帧槽指针，装配侧对
`.alloc` 一律跳过（原指令已删）。**漏注册真 alloc = 悬空 use = 静默错编**（比崩溃更糟）；
指针形状的哑指令若被当 alloc，会白占帧槽。

**修法**：枚举域从“全指令数组”收紧为“**body 树**”（`Air.getMainBody()` 是 `air_extra` 里的索引
列表，哑指令不在其中）。新增共享收集器 `collectBodyAllocs`，DFS 覆盖全部 10 种携带 body 的 tag
（`block`/`loop`/`dbg_inline_block`/`cond_br`/`try`/`try_cold`/`try_ptr`/`try_ptr_cold`/
`switch_br`/`loop_switch_br`），最后**按指令序排序**使帧槽编号在集合不变处逐位保持原样。

**效果**：crash **16 → 7**；pass 182 → 185、reject 117 → 123（+3/+6 = 消解的 9 例，零误伤）。
3 例转 pass（`alloc-free-cross`/`crypto-random-cross`/`sort-slice-cross`），6 例转干净 REJECT。

### 2.3 B3：z_fn 用户形参的 by-ref 表示（3 例）

**根因在 ABI 降型与 `airArg` 造值的不一致。** actor ABI 只把尾部 `(task,frame,result)` 降型，
**前置用户形参在 LLVM 原型里没有对应形参**（`iterateParamTypes` 的 `z_skip`），`airArg` 为此造
undef 顶替。但它造的是**按值 undef**，而目标层约定是：**Zig 侧 by-ref 的类型，其 AIR arg 值是
指向该类型的指针**（`codegen/llvm.zig:1297-1319` 的 `.byref`/`.byval` 两条路径均如此）。

于是每逢 by-ref 消费点就与预期不符：

| 例 | 消费点 | 撞的断言 |
|---|---|---|
| `methodchain-arena-cross` | `%8 = call(<fn (mem.Allocator) …, [%0])`（struct ⇒ by-ref） | `callInner:6022` 形参 `*mem.Allocator` vs 实参按值 undef |
| `opt-if-capture-orelse` | `is_non_null(%0)`，`?u32` 的 `isByRef`=true | `loadAtomic:5642`（`optCmpNull` 的 `gepStruct` 需指针） |
| `zcall-switch-enum-payload` | `get_union_tag` 对 `%0: Ev`（union ⇒ by-ref） | 同上 |

三者是**同一个 bug**。修改点仅 `airArg` 的 z-pass 分支（+13/−2）：按同一谓词 `isByRef` 造指针形
undef（`pt.singleMutPtrType` + `lowerType`，与 2637 行 debug 形参的既有写法同源）。

**为何 undef 够用**：z_lower 要么把用户 arg 的用处改写成帧载入（真正降低时无任何 use），要么放弃
降低、把 body 留给标记拒绝；崩在前者是因为拒绝发生在更后的标记处。本修把 3 例从 crash 变为
**干净 REJECT**（`z_call marker reached codegen`），而非让它们通过。

**效果**：crash **7 → 4**；reject 123 → 126；**pass 不变（185）**⇒ 零误伤。

## 3. 方法学（本轮最有价值的一条）

**优先用 zig 官方调试选项定位，比静态推断快一个数量级。**

```bash
ZIG_CO_ZFLAGS="--verbose-air" ./work/run-tests.sh <case>
# 日志落在 work/log/run-tests-<stamp>/t_<case>.c.log
grep -n "Begin Function AIR" work/log/run-tests-*/t_<case>.c.log | tail
```

B3 的 `--verbose-air` dump 让矛盾**肉眼可见**：`%0 = arg(?u32, 0)` 是**值**，而 codegen 按指针
处理它；B2 的信号则是「AIR 里根本没有那条 alloc」。对比 B1/B2 的静态代码阅读，效率差距巨大。

注意：`--debug-log=scope` 语法会被拒，必须写成两个参数 `--debug-log z_lower`（经 `ZIG_CO_ZFLAGS`
传入 `run-*.sh`，**不要手拼 zig 命令行**）。

## 4. 下一步：B4（3 例）+ B5（1 例）

剩余 4 例 crash 全部有落盘栈回溯可查（见 `work/log/run-tests-*/`）。

### B4（3 例）：`resolveInst` 对 comptime 值取 `.?` 失败

**签名**：`codegen/llvm.zig:4836` `resolveInst` 内
`(try self.air.value(inst, self.ng.pt)).?` —— `air.value()` 返回 **null**；调用链都是
`airStore` 的 `bin_op.rhs`（`codegen/llvm.zig:9960`，`const src_operand = try self.resolveInst(bin_op.rhs);`）。

| 例 | 测试源要点 |
|---|---|
| `slice-param-mut-cross` | slice 参数跨挂起：挂起前读 `sl[0]`，挂起后写 `sl[1] = 9` |
| `slice-return-writeback` | z_fn 返回 slice 并写回 main 的 buffer（`for (buf) |*b| b.* = 99`） |
| `comptime-const-arg-alt` | 名字即线索：comptime const 实参 |

**共同点**：`store` 的 rhs 是一个**应当 comptime-known** 的值（slice 参数元素 / comptime const），
但 `air.value` 取不到。推测方向：z_lower 重写（帧槽指针替换 / spill 物化）后，store 的 rhs 指向
一个没有 `air.value` 的指令（如 `arg`、或帧 slot 指针派生链上的中间值）。**先用 `--verbose-air`
dump 出 store 那一条**，看 rhs 指向谁、它属于哪类指令，再决定是"补物化"还是"该 store 本应指向
帧槽"。注意 slice 参数在 by-ref 语义下也是指针（参见 §2.3 的 by-ref 约定）。

### B5（1 例）：`zip-for-cross` 支配关系

**签名**：LLVM `Instruction does not dominate all uses!`。与 `2026-09-10-handoff-evening.md §2.1`
（§7.53 通用 def 嵌套用点）**同族**——当时修的是"yield 返回值"支与"普通 def"支改用
`suspendBodyPos` 投影；本例是 `zip` for 脱糖形，很可能是同类嵌套用点漏了投影。

**先查这两个分类点**（`z_lower.zig`）：

| 行 | 内容 |
|---|---|
| `:1941-1954` | 通用 def 用点分类：命中 `suspendBodyPos` 走投影，否则回退 `outerTopPos`，不同则 `plant-nested-use-nyi` |
| `:2018-2026` | 同形第二处 |
| `:535` / `:515` | `suspendBodyPos` 定义 / `outerTopPos` 定义 |

判据同 §7.53：若某分支的 `outer_pos == owner_pos` 走空分支（既不算 crossing 也不拒），则无 spill 边 ⇒
无物化 ⇒ 臂内直引非支配 def。修法与 `suspendBodyPos` 同源。

### 之后

- 4 例清完后 `tests/` 只剩 **5 runfail**（`net-epoll-timeout`、`net-graceful-shutdown`、
  `spawn-oom-handling`、`task-oom`、`task-ptr-nested-zcall`），需逐例判定是"编译器缺陷"还是
  "用例期望值问题"（`zpass-open-issues.md` §3/§4 已列出**测试语义与 z-pass 对不上**的清单）。
- 然后进 **phase-2**（IR 指令会计、spill/promote 收紧）。

## 5. 命令速查

```bash
./work/build.sh                    # 无参数 = auto（bootstrap 树在则增量）~4-5 min
./work/build.sh --full             # 强制 cmake 全链 ~8 min
./work/run-tests.sh [kw...]        # 320 例，默认 -j16
./work/run-probe.sh  [kw...]       # 124 例
./work/run-reject.sh [kw...]       # 15 例
./work/run-bug.sh    [kw...]       # tests-bug/
```

**纪律要点（本轮新增/强化）**：

- **提交/推送后不重建、不重跑测试**——提交只改 git 元数据，源码指纹不变。
- `build.sh` 无参数即 auto；`run-*.sh` 默认 `-j16`——都**不要**传 `-j`/`--incremental`。
- 编辑后顺序：`git diff` 自审 → ast-check（`build.sh` 自动前置）→ build。
- 不使用 `/tmp`（用 `work/tmp`）；不手拼 zig 命令行（走 `work/*.sh`）。
- 源码/注释/提交**全英文**；`docs/` 可用中文。**痕迹（阶段标记/教训）只允许出现在 `docs/`**。
- 不篡改史实：`docs/sessions/**`、`docs/archive/**`、`docs/discussions/**`、`docs/progress.md`
  旧条目**不因改名/重构而回改**。

## 6. 无误差账（本轮全程核对）

| 阶段 | pass | reject | runfail | crash | 恒等式校验 |
|---|---|---|---|---|---|
| 本轮起点（B1 后） | 182 | 117 | 5 | 16 | — |
| B2 后 | 185 | 123 | 5 | 7 | `crash −9 = pass +3 + reject +6` ✅ |
| B3 后 | 185 | 126 | 5 | 4 | `crash −3 = reject +3`，pass 不变 ✅ |

每步都跑齐 `run-tests`（60s + 900s）、`run-probe`、`run-reject` 三/四道关，且 ast-check 通过。
**关键判据**：pass 只增不减、无用例从 reject 恶化成 crash。剩余 4 例正是 B4(3) + B5(1)，
与预期逐项吻合。

## 7. 相关文档

| 文档 | 内容 |
|---|---|
| `docs/zpass-open-issues.md` | **功能面台账**（§0 水位、§1 B1–B5 逐项、§2 预算语义、§3/§4 测试语义待裁定） |
| `docs/progress.md` | 续 12（版本串）、续 13（B2）、续 14（B3）三段为本轮实录 |
| `docs/conventions.md` §6/§7.1 | 版本策略（含"metadata 随产物性质不同"）、`air_extra` 借用纪律 |
| `docs/build-guide.md` | 构建/缓存/临时文件规约 |
| `docs/sessions/2026-09-11-port-diff-audit.md` | 上一轮的 port 友好性审计（已全部处置） |
| `docs/sessions/2026-09-10-handoff-evening.md` | 上一份交接（§7.53 与 B5 同族，读它有用） |
