# 2026-09-17 命名空间扫描崩溃的根因：ZIR 隐式安全标签表与联合字段表失步

> **一句话** ✓：`Zir.Inst.Data`（无标签联合 ✓）在 Debug 下有**隐式安全标签** ✗，
> 该标签**不落盘** ✗ ⇒ ZIR 缓存回读时靠 `Zir.Inst.Tag.data_tags[tag]` **重建** ✓；
> 而这些值**必须等于"字段在 `Data` 联合里的位置"** ✓，
> 上游靠 **`Data` 联合字段表 与 `Data.FieldEnum` 成员表同序锁步** 保证 ✓。
> 为修 cancel 回卷而写的 6 文件改动，给联合加了 **1** 个字段 ✗、却给 `FieldEnum` 加了 **2** 个成员 ✗，
> 且都插在**中间** ✗ ⇒ 映射整体错位 ✗ ⇒ 崩 ✓。
>
> 台账《`docs/zpass-open-issues.md`》里这叫 **item 18** ✓（编号只作交叉引用键 ✓）。
> 机器：公司机 `/root/zig-co` ✓；基线 `master = fd24fe83`（代码基线 `d8d71530…` ✓）。

---

## 1. 已实测的事实（可复现 ✓）

**基线（未打补丁 ✓）用自省程序量出来 ✓**（`work/tmp/introspect-zir-union-layout.zig` ✓）：

```
sizeof(Data)=16  union_fields=24  field_enum_len=24  field_enum_tag_type=u5  sizeof(FieldEnum)=1
pl_node enum value=3 bytes: 0=07 1=00 2=00 3=00 4=09 5=00 6=00 7=00 8=03 9=b5 10=0c 11=01 ...
```

* **隐式安全标签就在第 8 字节、1 个字节** ✓（`pl_node` ⇒ `8=03` ✓，与 `FieldEnum.pl_node=3` 对上 ✓）；
  第 9 字节起是未初始化残留 ✓（`9=b5 10=0c 11=01` ✓）。
* `Data` 联合 **24** 个字段 ✓、`Data.FieldEnum` **24** 个成员 ✓、**顺序逐项一致（零漂移 ✓）** ✓；
  `FieldEnum` 的 tag type 是 **`u5`** ✓。
* `data_tags`（未打补丁 ✓）**无剪切 ✓**（`@intFromEnum` 与声明序号一致 ✓）、**无缺项 ✓**
  （除 `.extended` 自身外没有任何 tag 落到默认值 ✓）。**另更正台账旧数字 ✗**：
  `Zir.Inst.Tag` 本机是 **260** 个成员 ✓（旧记录"约 1071"是错的 ✗）。

**装载路径（读代码得到 ✓）**：

* `src/Zcu.zig:2931` `data_has_safety_tag = @sizeOf(Zir.Inst.Data) != 8` ✓；
  `:2935` `HackDataLayout = extern struct { data: [8]u8 align(@alignOf(Data)), safety_tag: u8 }` ✓
  —— **comptime 断言只比 size ✗**（`:2940` ✓），**不比 offset、不比宽度** ✗。
* `saveZirCache` **只写 8 字节载荷** ✗（不写安全标签 ✓）；`loadZirCacheBody`（`:2911` ✓）回读后
  用 `:2947` `Zir.Inst.Tag.data_tags[@intFromEnum(tags[i])]` **重建**每个指令的隐式标签 ✓，
  再经 `HackDataLayout` 写到第 8 字节 ✓。
* ⇒ **不变式** ✓：`data_tags` 的值必须等于该字段在 `Data` 联合中的**位置** ✓；
  上游是靠"`FieldEnum` 与联合字段表同序同数"来满足它 ✓。

**崩溃现场（把 WIP 的 `Zir.zig` 补丁 + 三个只求能编译的最小臂打上去 ✓，指纹 `e86513ea…` ✓）**：

* 复现 ✓（`./work/run-tests.sh demo-hello` ⇒ `crash=1` ✓，栈同旧记录 ✓）。
* **日志第一行给出真相** ✓：`Panicked while dumping inner panic stack: reached unreachable code` ✓
  —— 栈顶那一帧是 **panic 文案格式化函数自己** ✗（`lib/std/debug.zig:55` `@tagName(accessed), @tagName(active)` ✓），
  日志第 98 行 `call("invalid enum value", @returnAddress())` ✓
  ⇒ **活跃标签是个越界值** ✗ ⇒ `@tagName` 先炸 ✗ ⇒ **原文案整条丢失** ✓
  （这才是"看不到哪个字段活跃"的机理 ✓，不是"dump 自己崩"的玄学 ✗）。
* 我加的**第 8 字节探针**（在该行之前比对该字节与 `data_tags[.declaration]` ✓）**没有触发** ✗
  ⇒ **装载器确实写了那个字节** ✓ ⇒ 排除"`data_has_safety_tag` 翻转／标签根本没写" ✗
  ⇒ **病在"表里的值"** ✓。

**静态复现（不需要构建 ✓）**：`work/tools/check-zir-data-lockstep.py` ✓
—— 现库 **PASS**（24 字段 / 24 成员 ✓），把 WIP patch 的两处插入照原样模拟后 **FAIL** ✓：

```
FAIL: Data/FieldEnum are not in lockstep (25 fields, 26 members)
  index 21: union has defer_err_code but FieldEnum has z_defer_drain_end
```

## 2. 机理链（每一环都有上面的观测支撑 ✓）

1. WIP patch 给 `Data` 加了 **1** 个字段（`z_defer_drain` ✓），给 `Data.FieldEnum` 加了 **2** 个成员
   （`z_defer_drain` + `z_defer_drain_end` ✗），**且都插在 `@"defer"` 之后（表中部 ✗）**。
2. ⇒ 从该点起，**`FieldEnum` 的值与联合字段位置整体错开** ✗（并且成员数 26 > 字段数 25 ✓）。
3. ⇒ `data_tags[tag]` 给出的值不再是"字段位置" ✗，其中一部分**根本超出联合的标签取值范围** ✗。
4. ⇒ ZIR 缓存回读时，这些值被写进第 8 字节 ✓ ⇒ Debug 下的联合字段检查报"访问了非活跃字段" ✓，
   而**取值越界者**在**格式化文案**时直接 `invalid enum value` 炸掉 ✗ ⇒ **文案丢失 + 崩 ✓**。
5. ⇒ 第一次访问落在 `getDeclaration` 的 `.declaration` ✓ ⇒ 症状"tag 合法、载荷是别的" ✓。

## 3. 这解释了旧记录里所有的"怪" ✗

* **"加两个从不发射的 tag 就崩"** ✓：触发的不是 tag 数量 ✗，而是**随 tag 一起改的 `FieldEnum` 顺序/数量** ✓。
* **两侧缓存都清光仍崩** ✓：这不是陈旧伪影 ✗，而是**每次回读都要重建标签** ✓ —— 冷缓存只是让 blob 也是新的 ✓，
  往返依旧发生（写入与读回都在同一进程内 ✓）。
* **序号位移假说被否证** ✓ 仍然成立 ✓（tag 确实加在末尾 ✓）；位移发生在**另一张表**上 ✓。
* **`data_tags` 名字寻址、看起来完整** ✓ 也仍然成立 ✓ —— 名字寻址没错 ✗，**位置语义**错了 ✓。

## 4. 修法与长期防呆 ✓

* **drain 工作重启时的正确改法** ✓：`z_defer_drain_end` **不要**新增 `FieldEnum` 成员 ✗ —— 它复用同一载荷 ✓，
  两个 tag 都映射到**同一个**成员即可 ✓；若确需新载荷 ✓，则 `Data` 与 `FieldEnum` 必须**同时同位置**添加 ✓
  （追加到**末尾**最安全 ✓）。
* **常设 lint** ✓：`work/tools/check-zir-data-lockstep.py` ✓ —— 直接对 `lib/std/zig/Zir.zig` 断言
  "两表同序同数" ✓，失败时指出第一个漂移点 ✓（自检见上：现库 PASS ✓、模拟 patch FAIL ✓）。
  待办 ✓：接进 `work/run-reject.sh` 之类的常设门禁（本次未接 ✗）。
* **对 `Zcu.zig` 的观察（未改 ✗）**：`HackDataLayout` 的 comptime 断言只比 size ✗，
  抓不住 offset/宽度变化 ✗ —— 值得补一条 `@offsetOf(HackDataLayout, "safety_tag")` 与联合标签偏移的对照断言 ✓，
  但那要动上游代码 ✗，留待专门提案 ✓。

## 5. 本轮未改产品代码 ✓

实验的四个文件（`lib/std/zig/Zir.zig` ✓、`lib/std/zig/AstGen.zig` ✓、`src/Sema.zig` ✓、`src/print_zir.zig` ✓）
的改动已**全部回退** ✓，重建后指纹回到 **`d8d71530…`** ✓（与实验前逐字节一致 ✓）。
本轮落地物：本文 ✓ + 常设 lint 工具 ✓ + 两处自省程序（`work/tmp/` ✓）。

## 7. 加固已落地（同日 ✓）

* **编译期** ✓：`lib/std/zig/Zir.zig` 的 `data_tags` 声明前新增 `comptime` 断言 ✓ ——
  `Data` 字段表与 `Data.FieldEnum` 成员表必须**同数、逐项同名、取值等于下标** ✓
  ⇒ 失步的改动**当场编译失败** ✓（不再等到运行期在 `getDeclaration` 神秘崩溃 ✗）。
* **运行期布局自检** ✓：`src/Zcu.zig` 新增 `assertSafetyTagLayout` ✓，在 `loadZirCacheBody` 入口调用 ✓ ——
  用两个**载荷全零**的探针（`.pl_node` / `.pl_tok`）核对"标签就在 `HackDataLayout.safety_tag` 的偏移处" ✓，
  且期望值取自 `data_tags[.add]` / `data_tags[.param]` ✓（即装载器自己会写的值 ✓）。
  `@sizeOf` 相等验不出偏移变化 ✗，这条正是补它 ✓；`comptime` 造不出探针 ✗（无标签联合在 comptime 不能被解引用 ✗），故为 Debug 运行期检查 ✓。
* **门禁** ✓：`work/tools/check-zir-data-lockstep.py` 已接入 `work/run-reject.sh` ✓
  （它在"候选 patch 尚未构建"时也能判 ✓，正是 port-diff 审计场景 ✓）；`docs/conventions.md` 新增 **§9 编译器源码不变式** ✓ 记下配方 ✓。
* **验收** ✓：`tests/` **458/458** ✓、形状矩阵 **156/156** ✓、`run-reject.sh` rc=0 ✓（`gaps=0` ✓、`audit 0 findings` ✓）
  —— 其中 **PASS: Data/FieldEnum in lockstep (24 fields, 24 members)** ✓ 即新 lint 已在门禁内实际执行 ✓。
* **自检力度（如实记 ✓）**：lint 的"能失败"已实测 ✓（把 WIP 的两处插入照原样模拟 ⇒ **FAIL** 并指出首个漂移点 ✓）；
  编译期断言与运行期自检的**正路径**已被上述验收跑过 ✓，但它们的**负路径**未单独制造故障复现 ✗（两者都按构造保证 ✗）。
