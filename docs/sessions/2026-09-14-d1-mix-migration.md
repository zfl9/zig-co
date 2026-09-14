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
