# 交接：S0 帧布局收敛（2026-09-15 通宵）

> **一句话** ✓：**帧类型构造已从三处收敛为一条构造器，行为逐格等价** ✓；下一步抽前导（`emitFramePrologue`）
> 与槽位算术 ✓。全部改动在 `wip-flat-cfg-spike` ✓，`master` 只收文档 ✓。

---

## 0. 状态速览

| 项 | 值 |
|---|---|
| `master` | `87bf809d` ✓（**仅文档** ✓）|
| `wip-flat-cfg-spike` | `0281dde7` ✓（**代码** + 文档 ✓）|
| `tests/` 水位 | **423**：Debug **423/423** ✓ / ReleaseFast **423/423** ✓（均 `crash=0` ✓）|
| `tests-reject/` | **37/37** ✓ + annotation OK ✓ + guard `gaps=0` ✓ |
| 形状矩阵（156 例） | `pass=31 reject=125 crash=0` ✓ = **与定稿基线逐格一致** ✓ |
| 二进制 | ⚠️ `build/stage3/bin/zig` 当前构建自 **spike 分支**（stamp `55a0fcf0…` ✓）⇒ 回 master 做事**先重新 build** ✓ |

**范围纪律** ✓（用户明确 ✓）：本轮**只优化 `z_lower.zig` 的内部实现** ✓，**不是重构 / 推翻 zpass spec** ✗；
actor ABI、`ztask_meta`、`ResultType`/`ResumeArg`、两原语与禁 mix、既有测试期望**一律不动** ✓。
详见 `docs/discussions/2026-09-14-unified-frame-and-lowering.md` **§0.1** ✓。

---

## 1. 本轮做了什么

### 1.1 侦察：帧类型构造**只有三处** ✗（此前以为更多 ✓）

| # | 位置（改动前） | 布局（字段序 ✓） | 备注 |
|---|---|---|---|
| 1 | `z_lower.zig`：`lowerLeaf`（leaf / 直路 ✓） | `[pc:u32] ++ params ++ alloc 槽 ++ spill 槽` | 无 child / 无 carriers ✓；`alloc_slot_of`・`spill_slot_of` 按 append 顺序填 ✓ |
| 2 | `lowerCompLoopBodyFast`（comp 快路 ✓） | `[pc] ++ params ++ loop alloc_tys ++ child ++ carrier×3` | **spill 恒空** ✓；`var_base = 1 + user_count` ✓ |
| 3 | `plantPrepare`（comp 主路 ✓） | `[pc] ++ params ++ loop alloc_tys ++ straight_tys ++ child ++ carrier×3 ++ cond res ++ spill ++ cross` | 尾部三段按调用序 ✓ |

**共同契约** ✓：field 0 = `pc` ✓；params 从 1 起 ✓；child 在 var/alloc 槽之后 ✓；carriers 固定 3 槽 ✓；spill 在尾 ✓。
**`child` union 早已存在** ✓：`survey.max_child_ty = maxUnionTy(...)` ✓ ⇒ 指令里的 `child: union{ a, b, c }` **是现状的推广** ✓，非新机制 ✓。
**代码自己已经半统一** ✓：注释里写着 "carriers 是形状无关的固定 3 槽" ✓ 与 "**no dedicated result slot; layout fixed**" ✓。

### 1.2 实施：一条构造器 ✓

* 新增 `FrameLayout`（`z_lower.zig:547` ✓）：形状无关 ✓，`appendSlot` **返回它占用的字段序号** ✓，
  顺序契约集中在构造器的 doc 注释里 ✓；`tupleType` 收口建型 ✓。
* 三处构造点全部改走它 ✓（leaf/直路 ✓、comp 快路 ✓、comp 主路 ✓）。
* **硬证据** ✓：`getTupleType` 现在**全文件只剩 1 处**（构造器内部 ✓）⇒ 收敛是**可验证的** ✓，不靠声称 ✓。
* **净效果** ✓：三处 ≈450 行 append 循环 → ≈35 行构造器 ✓（净 −16 行 ✓，重复消失 ✓）。

---

## 2. 验收证据（每项都标了"跑在哪一步之后" ✓）

| 检查 | 时机 | 结果 |
|---|---|---|
| `./zig ast-check work/zig-src/src/z_lower.zig` | 两处增量各自 | OK ✓ |
| `./work/build.sh` | 两处增量各自 | BUILD OK ✓（stamp `2e3679af…` ✓ / `55a0fcf0…` ✓）|
| `./work/run-tests.sh`（Debug ✓） | 两处增量各自 | **423/423** ✓ |
| `ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh` | 两处增量各自 | **423/423** ✓ |
| `./work/run-reject.sh` | 增量 1 之后 | 37/37 ✓ + annotation OK ✓ + guard `gaps=0` ✓ |
| `python3 work/tools/gen-shape-matrix.py run` | 增量 2 之后 | `pass=31 reject=125 crash=0` ✓（= 基线 ✓）|

⇒ **行为等价已证** ✓（换了实现，语义/拒因/矩阵格子一格未变 ✓）。

---

## 3. 结论（对路线的影响 ✓）

1. **帧布局层是可抽的** ✓ —— 而且抽完**代码更短** ✓ ⇒ 支持"统一帧"路线 ✓，不是"展开机械" ✗。
2. 三处差异**只在"提供哪些槽"** ✓（loop allocs / straight allocs / 每站 alloc / cond res / carriers ✓）
   ⇒ 与指令"**布局 ＝ `(参数集, 槽集, child?)` 的纯函数**"**逐字吻合** ✓。
3. **仍未解决** ✗（= 下一步 ✓）：① 前导发射（comp/leaf 各写一遍 ✗）；② 槽位算术仍是手算（`var_base` / `child_slot` / `carrier_*` / `spill_base` ✓）。

---

## 4. 待用户定夺（本轮**未擅自决定** ✗）

1. **carriers 属于 frame schema 吗？** 指令 schema ＝ `{pc, params, spills, child?}` ✓；现状 comp 帧另有**固定 3 个 carrier 槽**（task / frame / result ✓）✗
   ⇒ 归入 `spills`（实现细节 ✓）还是 schema 增一个固定组 ⚠️？—— 影响下一步构造器签名 ✓。
2. **字段序可否自由归一？** 三处槽序不同（主路有 `straight_tys`、快路无 ✓；cond res 仅 loop+cond ✓）⇒
   初查：`zcu.frame_ty_of` 只被**尺寸/对齐**消费（spawn 侧 ✓）+ 同函数内读写 ✓ ⇒ 应为**内部序** ✓，**待确认** ⚠️。
3. **`.values`（comptime 值）字段**：本轮抽样全为 `.none` ✓；若某路径真用 ✗ ⇒ 构造器必须支持"类型 + 可选 comptime 值" ✓
   （已备 `appendValue` ✓）。

---

## 5. 下一步（增量 3 ✓）

1. **让构造器承受语义** ✓：按角色提供 `appendPc / appendParam / appendVar / appendChild / appendCarriers / appendSpillLike` ✓
   ＋ `varBase() / childSlot() / carrierBase() / spillBase()` ✓
   ⇒ 三处的 `+1/+2/+3` 手算**全部消失** ✓，组序成为**不变量** ✓。
2. **抽 `emitFramePrologue`** ✓：leaf 与 comp 的**共同前导**（`casted` ✓ / `pc_ptr` ✓ / `base` ✓ / 参数装载 ✓ / 结果指针派生 ✓ / dbg・done-pc・pc 装载 ✓）
   ⇒ 一条前导 + 三个开关 `.{ .dispatch, .carriers, .result }` ✓（comp 多的"分派表 + carrier 填充"走开关 ✓）。
3. **纪律** ✓：**只搬代码、不改判定** ✓；每步 `ast-check` → `build.sh` → Debug 423 → ReleaseFast 423 → 矩阵 ✓。
4. **放弃判据** ✓：若前导抽不动（多处编译期分支与地址算术交织 ✓）⇒ 记录证据 ⇒ 走维度级机制并丢弃本分支 ✓。

设计与行号（A2/A4/A5/A6/A7/A8 ✓）见 `docs/discussions/2026-09-14-flat-cfg-spike.md` **§1.10** ✓；
帧 schema 与指令见 `docs/discussions/2026-09-14-unified-frame-and-lowering.md` **§2 / §3 / §6** ✓。

---

## 6. 命令速查 ✓

```sh
./zig ast-check work/zig-src/src/z_lower.zig         # 改源码后先过这一关
./work/build.sh                                       # ≈3.5 min（全量/增量自动判定）
./work/run-tests.sh                                   # Debug 全量（423）
ZIG_CO_ZFLAGS=-OReleaseFast ./work/run-tests.sh       # ReleaseFast 全量
./work/run-reject.sh                                  # 拒因套件 + annotation + guard 覆盖
python3 work/tools/gen-shape-matrix.py run            # 形状矩阵 156 例（gen|report|metrics|list）
```

---

## 7. 分支表（截止本轮 ✓）

| 分支 | HEAD | 说明 |
|---|---|---|
| `master` | `87bf809d` | 主线（本轮只收文档 ✓）|
| `wip-flat-cfg-spike` | `0281dde7` | **本轮代码**（`FrameLayout` + 三处转换 ✓）＋ 文档 ✓；**只放 throwaway 代码** ✓ |
| `wip-load-tail-arm` | `0b2fa8ee` | 既有 WIP ✓ |
| `wip-drain-crash` / `wip-drain-snapshot` | `c7286f3a` | ⚠️ **勿 rebase** ✓ |
| `wip-drain-bisect` | `b1a82582` | item 18 二分现场 ✓ |
| `z-pass` | `16912edf` | 旧线 ✓ |

**陷阱** ✓：spike 分支的 build 会覆盖 `build/stage3/bin/zig` ✓ ⇒ 切回 master 做事**先重新 build** ✓。
