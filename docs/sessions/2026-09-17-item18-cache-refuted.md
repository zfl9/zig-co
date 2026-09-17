# 2026-09-17 cancel-drain 命名空间扫描崩溃：缓存假说被否证，最小触发面确定

> **说人话就是一件事** ✓：只要往 `Zir.Inst.Tag` 末尾多出两个**从不发射、从不读取**的成员 ✗，
> 编译 `compiler_rt` 就在**命名空间扫描期**崩 ✗（`getDeclaration` 处 tag 合法、载荷读出垃圾 ✗）。
> 台账《`docs/zpass-open-issues.md`》把它编为 **item 18** ✓ —— 下文一律用描述性说法 ✓，
> 编号只作交叉引用键用 ✓（编号本身不是技术信息 ✓）。
>
> 起因：`docs/sessions/2026-09-17-handoff-morning.md` §4.4 给出"下个会话第一个实验" ✓：
> 把旧 WIP 的两个 ZIR tag 照抄到当前 master ✓、清缓存 ✓、跑单例 ✓，
> 绿 ⇒ 缓存伪影 ✓；红 ⇒ 继续二分 ✓。
> **结论：红 ✓，且两条主流假说（test 侧 / 构建侧缓存）都被否证 ✗✗** —— 本文记录证据与下一步探针 ✓。
> 机器：公司机 `/root/zig-co` ✓；基线 `master = 99da1a0e`（代码基线 `167d9ed9` ✓）。

---

## 1. 我做了什么（可复现 ✓）
1. 重建基线 ✓：`./work/build.sh` ⇒ 指纹 `4adf645e…` ✓；
   `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh` ⇒ **458/458** ✓（emits **802** ✓，declines **0** ✓，rollbacks **0** ✓）。
2. 只读地取旧 WIP 的加法 ✓：`git show c7286f3a -- work/zig-src/lib/std/zig/Zir.zig` ✓
   ⇒ `git apply` 到当前 master ✓（`--check` 通过 ✓，**上下文零漂移** ✓）。
3. 补三处**只求能编译**的最小臂 ✓（照旧 WIP 的形状 ✓，但**不发不读** ✗）：
   * `lib/std/zig/AstGen.zig`（`addEnsureResult` ✓）：两条 tag ⇒ `unreachable` ✓；
   * `src/Sema.zig`（`air_inst` 大 switch ✓）：两条 tag ⇒ `.void_value` ✓；
   * `src/print_zir.zig`（`switch (tag)` ✓）：两条 tag ⇒ 打印 `writeBracedBody` + `)` ✓。
4. `ast-check` 四文件 ✓ + `./work/build.sh` ⇒ 指纹 `e466b6c6…` ✓（**编译通过 ✓**）。
5. **热缓存**跑单例 ✓：`./work/run-tests.sh demo-hello` ⇒ **`crash=1`** ✗。
   （`tests/` 里没有 `hello-z` ✗ —— 交接文档里的这个名字是 stale ✓，实际用例是 `demo-hello` ✓。）
6. 手工清空全部测试缓存 ✓：`rm -rf .zig-cache .zig-global-cache work/log/.test-cache-stamp` ✓
   （`~/.cache/zig` 不存在 ✓、`work/zig-src/.zig-cache` 是**构建**缓存 ✗ 不属测试路径 ✓）；
   再跑同一个单例 ✓ ⇒ 日志第 1 行出现 `=== cache isolation: compiler changed, clearing test caches ===` ✓
   ⇒ **冷缓存下依然 `crash=1`** ✗✗。
7. 回退实验 ✓（4 个文件 `git checkout --` ✓）+ 重建 ✓ ⇒ 指纹回到 **`4adf645e…`**（与实验前逐字节一致 ✓）✓
   + 单例 **PASS** ✓ ⇒ 实验本身是干净可逆的 ✓。

---

## 2. 崩溃签名（与旧 WIP 的崩因逐字一致 ✓）

```
Panicked while dumping inner panic stack: reached unreachable code
...
lib/std/zig/Zir.zig:5147:70: getDeclaration   (const pl_node = zir.instructions.items(.data)[...].declaration)
src/Zcu/PerThread.zig:2668 scanDecl
src/Zcu/PerThread.zig:2621 scanNamespace
src/Zcu/PerThread.zig:1888 semaFile → 1823 createFileRootStruct → 1759 semaMod
src/Compilation.zig:5868 buildRt → 7840 buildOutputFromZig → 7697 updateSubCompilation
```

* 崩溃点在 **`getDeclaration` 的 union 字段访问** ✓（"tag 合法、载荷是别的" ✓）✓。
* 触发者是 **`buildRt`（编译 compiler_rt ✓）内的全新 parse** ✓ —— 与"命名空间扫描期"完全吻合 ✓。
* ⚠️ **原始 panic 文案丢了 ✗**：外层 dump 自己先 panic（"Panicked while dumping inner panic stack" ✓）
  ⇒ 日志里只剩调用栈 + `timeout: the monitored command dumped core` ✓ ⇒ **看不到"哪个字段活跃"** ✗。
  要拿到它必须先解决"内层 dump 也崩" ✗（下一步探针① ✓）。

---

## 3. 两条假说被**否证** ✗✗（本次最大价值 ✓）

### 3.1 “陈旧缓存伪影” ✗ —— **两侧都否证 ✓✓**

先分清“两条缓存” ✓（一问一答之所得 ✓）：

| 缓存 | 路径（实测 ✓） | 谁在用 |
|---|---|---|
| test 本地 | 仓库根 `.zig-cache`（24K ✓） | harness `TEST_CACHE`（`work/run.sh:131` ✓）：**编译 tests case** |
| test 全局 | 仓库根 `.zig-global-cache`（39M ✓） | harness `TEST_GCACHE`（`:132` ✓）：test/std/compiler_rt 子编译（ZIR blob 在此 ✓） |
| harness 版本戳 | `work/log/.test-cache-stamp` ✓ | 编译器一变就让 harness 自清上面两个 ✓ |
| **stage3 构建** | `work/zig-src/.zig-cache`（**411M** ✓） | **构建 stage3 编译器本身** ✓ |
| 用户级 | `~/.cache/zig` | **本机不存在** ✗ |

* **test 侧 ✓ —— 否证 ✗**：手工 `rm -rf .zig-cache .zig-global-cache work/log/.test-cache-stamp` ✓
  + 日志出现 harness 自己的 `=== cache isolation: compiler changed, clearing test caches ===` ✓
  ⇒ **仍然崩** ✗。
  * ⚠️ 保留意见 ✓：harness 的版本戳设计就是“编译器一变即清” ✓ ⇒ 本机**可能本来就不存在热缓存态** ✗，
    所以该否证的力度主要来自“**清空后依旧崩**” ✓。
* **构建侧 ✓ —— 否证 ✗**（2026-09-17 追加 ✓，用户提问推动 ✓）：
  在**先改 tag、再 `./work/build.sh --full`**（该路径**自己清缓存** ✓、并**重建 bootstrap 链** ✓）之后 ✓，
  指纹 `e466b6c6…` ✓ 全新产物下跑单例 ⇒ **仍然同一个崩溃** ✗：
  `getDeclaration`（`lib/std/zig/Zir.zig:5147` ✓）← `scanDecl` ← `scanNamespace` ← `semaFile` ← **`buildRt`** ✓
  ⇒ 旧 WIP 假说里的 `Zcu.loadZirCacheBody`（运行期读 ZIR 缓存 ✓）遂**彻底出局** ✗。
* ⇒ **结论 ✓：这条崩溃与缓存无关** ✗ —— 不论“构建产物不新鲜/混搭” ✗ 还是“test 侧 ZIR blob 复用” ✗ 都已排除 ✓；
  这是一条**纯代码路径**的病 ✗：**同一进程内** AstGen 写出的 `.declaration` 指令带着非 `.declaration` 的载荷 ✗
  （除非上游把错下标交给了 `getDeclaration` ✗）。下次直接从探针①（让 panic 文案可见 ✓）入手 ✓。

### 3.2 "tag 序号位移" ✗ —— **否证 ✓**

* 我照抄的两个 tag **本来就加在 `Zir.Inst.Tag` 枚举的末尾** ✓（`Zir.zig` 的 `.z_task,` 之后紧接
  `z_defer_drain, z_defer_drain_end,` ✓ 再看就是 `pub fn isNoReturn` ✓）✓
  ⇒ **没有移动任何既有 tag 的序号** ✗ ✓。
* 旁边 `data_tags` / `Data` 联合字段 / 两个穷尽 switch / `findTrackableInner` **全部是名字寻址** ✓
  （`directEnumArray` + 具名字段 ✓）⇒ 理论上与顺序无关 ✓。
* **仍然崩 ✗** ⇒ 病灶**不是**"序号位移" ✓，而是**"多出两个 tag 成员"这件事本身** ✗✓。

### 3.3 由此得到的最小触发面 ✓

> 只要 `Zir.Inst.Tag` 多出两个**从不发射、从不读取**的成员 ✓，
> 且 `data_tags`/`Data`/两处穷尽 switch/`findTrackableInner` 同步好 ✓、编译通过 ✓，
> **编译 compiler_rt 时就会在 `getDeclaration` 崩** ✗。

这是一个**极强的定位** ✓：触发面里没有任何真正的"行为" ✗ ⇒
**某个地方消费的是 tag 的"集合/数量"而不是"名字"** ✗，或者**运行时存在两套不同步的 `Zir.Inst.Tag` 布局** ✗。

---

## 4. 下一步探针（按性价比 ✓，都便宜 ✓）

1. **先让 panic 文案可见 ✓**（否则一直在猜 ✗）：在 `getDeclaration` 入口临时加一条
   `std.debug.print` ✓，打出 `inst` ✓、`tags[inst]` ✓、`data_tags[tags[inst]]` ✓，
   以及 `zir.instructions.items(.data)[inst]` 的**活跃字段名**（可在 safety build 下用
   `std.meta.activeTag` 思路 / `@tagName` ✗ —— 注意 `Data` 是**匿名联合** ✗，没有 active tag 可读 ✗
   ⇒ 那就打 `data_tags[tag]` ✓ 与 `bodySlice/extra` 的取值 ✓，用数值对照 ✓）。
   目标：看清"请求的字段"与"实际写入的字段"分别是什么 ✓。
2. **查“两套布局”假说 ✓**（很可疑 ✓）：`work/zig-src/build/stage3/lib/std/zig/Zir.zig`
   **不存在** ✗（`build/stage3/lib` 是 Sep 3 的残缺目录 ✓）✓ 而构建命令行是 `--zig-lib-dir lib/` ✓
   ⇒ 运行时用的是 **`work/zig-src/lib/` 本身** ✓ ⇒ 编译器二进制与运行时 lib 同源同版本 ✓
   ⇒ **此假说已排除 ✗**（不用再查 ✓）。
3. **`data_tags` 的构建方式 ✓**：确认它是 `directEnumArray` + **具名** struct literal ✓，
   而不是位置数组 ✗；同时确认 `Data.Tag` 枚举的成员是**追加**而非插入 ✓。
4. **`dead-decl-scan.py` / `check-air-view-liveness.py` ✓** 之类新工具对这条无用 ✗（已验证 ✓），
   但值得看一眼有没有"按 tag 数量建表"的辅助（`work/tools/` ✓）。
5. 若仍未定 ✗：回到 `origin/wip-drain-bisect` @ `b1a82582` ✓ 的 R1/R2 结论 ✓
   （掏空 AstGen 仍红 ✗ / 掏空 Sema handler + 去 hook 仍红 ✗）✓ —— 与本次"纯 tag 即红"**互相印证** ✓，
   说明二分应该往**下游/CG 侧**走 ✗，而不是前端 ✗。

---

## 5. 与 G6（`cancel-defer-unwind`）的关系 ✓

* cancel 回卷跳过用户 defer（台账 item 17 ✓，用例 `tests-bug/cancel-defer-unwind`）的实现前置就是这条崩溃 ✓
  （一加 tag 就全崩 ✗）⇒ **不解决它，那例无法落地** ✓。
* 本次把它从"猜测 ✓ + 假说 ✓"推进到"**最小可复现 ✓ + 两条假说排除 ✓ + 极窄触发面 ✓**" ✓
  ⇒ 下一次的价值更高了 ✓。
* 另外 ✓：交接 §5 里**待你拍板**的三项 ✓（spawn-only z_fn 裁定 ✓、按类型对齐分配 Task+帧 ✓、
  投递机制唯一化 ✗）本轮**一律未动** ✓ —— 按"待裁定不改"的纪律 ✓。

---

## 6. 本轮**未**改任何产品代码 ✓

实验的 4 个文件改动已**全部回退** ✓，重建成基线指纹 `4adf645e…` ✓ 且单例绿 ✓
⇒ `master` 与远端一致 ✓、工作区干净 ✓。本文档是唯一的落地物 ✓。
