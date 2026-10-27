# 发射后验证层精读：它验什么、漏什么、凭什么可信

日期：2026-10-26。范围：`work/zig-src/src/z_lower.zig` 的发射后验证族（约 8303–8900 行段）。
方法：逐函数读代码 + 实测比对（上游验证器行数为 `curl` 取的原始文件行数；本仓行数取自
`work/tools/fn-census.py` 与 `short-comment-census.py`）。

## 1. 结论先行

这层**不是**"第二套 lowering"：它不重算计划、不重跑 liveness、不重发射，只从**成品体**上重验
**关系**。它真正的定位是——

> **把"这个形状我证明不了安全 ⇒ 明确拒绝"变成可执行判据**（decline 契约的前提）。

它验 **5 条关系**、漏 **4 类**（其中 1 类是代码层面的真缺口），代价 615 行（占文件 5.8%），
而它自身只有 3 个单测可作证据 —— 这是全层唯一的薄弱点。

## 2. 部件清单（含行号锚点）

| 部件 | 行 | 看见什么 | 失败形态 |
|---|---|---|---|
| `verifyEmittedBody` | 8687–8829（143） | 用 `z_label` 切块、`pos_of` 查重复落位、`unreported_ref` 记账、调下三项 | `decline step=emit-verify-duplicate` / `-missed-ref` |
| `verifySlotAlign` | 8849–8887 | 只查"从 frame base 取的 `struct_field_ptr`"与结果指针的**类型对齐声明**是否等于自然对齐 | `emit-verify-slot-align` |
| `blockTargets` / `switchBodyTargets` / `branchTargetBlock` | 8324–8427 | 从成品体反推 CFG：`z_br`、`z_condbr`、入口 `switch_br`（case 体在 extra 里须单独解）、无终止符则落到下一块 | 目标无 label ⇒ `gateFail`（**abort 非 decline**） |
| `dominatorIntervals` + `intersectDominators` | 8466–8591 | CHK 迭代求 idom ＋ 前序区间 ＋ 可达位集 | 纯函数；3 个单测（8611/8637/8660） |
| `VerifyVisibility.contains` | 8428–8464 | 同块看位置（label 不算定义）、跨块看区间、**不可达块一律答 true** | 供 walker 的 `.verify` 模式 |
| `scanUnreportedRefs` | 7011–7040 | 在 `data` 的**按 tag 收窄的窗口**里找**位精确**的 ref 编码（bit 31 置位、4 字节对齐），命中才问 walker 是否上报 | 打 `missed_ref` 点，下游 decline |
| `auditPrintedOperands` | 7071–7080 | 已有先例：`enable_debug_extensions` ＋ `ZIG_CO_AUDIT_AIR_OPERANDS` 环境变量的调试扩展 | 仅审计，不参与语义 |
| 邻近断言层 | 3100/9502 等 | `checkEmitOrder`（序）、`assertLowered`（提交后）、drain 未拼接 `ice` | abort |

`scanUnreportedRefs` 是这条链上最值得记住的一点，但它粗看像"暴力扫"，实际有四处约束让它成为
**精确 cross-check**：

1. **针是位精确的**：`Air.Inst.Ref` 的指令引用把 bit 31 置位（`Air.zig` 的 `toIndexAllowNone`
   按此判定），所以普通 u32（label id、extra 下标、长度、标志位）**不可能**误配。
2. **步长 = `@alignOf(Air.Inst.Ref)`**：步长错位会拼出跨字段的假匹配，这是实测踩过的坑（注释里有）。
3. **窗口宽度来自类型**：`payload_window` 用 `@sizeOf(@FieldType(Air.Inst.Data, member))` 生成
   `[tag_count]u8` 表；成员归属是两张表（`narrow_window_tags` 35 条、`code_cited_window_tags` 8 条），
   而**不是凭感觉**：`work/tools/check-air-data-lockstep.py` 从 `Air.zig` 的 per-tag 文档注释
   （"Uses the `X` field."）反推出"应当收窄"的集合，与这两张表锁步比对，漂移即 FAIL。
4. **失败方向保守**：命中 ⇒ `log.err` + 打标 ⇒ 下游 decline 或把局部保守地放进帧，**从不放行更优档位**；
   所以假阳性的代价是多一次 decline，不是错编译。

两个真实的限制（这才是要记住的）：

- **只管 `data` 里的内联 ref**。操作数存在 `air_extra` 里的 tag（`aggregate_init` 的元素、`switch_br`
  的 case 体与实参、`call` 实参……）在 `data` 里只有一个普通 Extra 下标，针扫**看不见**它们；
  那部分只由 221 臂 walker ＋ `check-walk-lockstep` ＋ 语料把关。
- **只能发现"漏报"，发现不了"报错"**：walker 报了 A 而实际是 B，针扫无从判断（它只回答"这个 ref
  有没有被上报"）。

## 3. 它验的五条，各自挡住哪一种静默错编译

| 检查 | 不验会怎样 |
|---|---|
| 单次落位 | 同一值两份定义，使用者跟先出现的那份走 ⇒ 静默错值 |
| 槽对齐声明 | LLVM 按对齐假设发 aligned move，槽落低地址即 fault |
| 支配可见性 | 读到尚未写的槽 / 站点结果 |
| 未上报操作数记账 | 操作数列表变短 ⇒ 检查**空转通过**（最阴的失败形态） |
| drain 已消费（`ice`） | 作用域没跑过却报 `.canceled` |

**历史证据**（`docs/sessions/2026-09-16-handoff-morning.md` §19）：那一夜 verifier 抓出 **5 例**
真问题 —— 4 例"同段消费者直读 `z_call` 结果、未重写为读 `station_slot`"，1 例 `alloc` → `store`
漏改；并暴露规则缺口（`uses == 1` → `uses == 1 and all_reads == 1`），修后 rollbacks 5 → 1。

## 4. 与成熟实现的分层对比（实测行数）

| 编译器 | 验证器 | 规模 | 运行方式 |
|---|---|---|---|
| LLVM | `llvm/lib/IR/Verifier.cpp`（20.1.0） | 7,758 | `-verify-each`；pass 内按需 |
| Swift | `lib/SIL/Verifier/SILVerifier.cpp` | 7,162 | asserts 构建默认 |
| V8 TurboFan | `src/compiler/verifier.cc` | 2,297 | `--turbo-verify` |
| Cranelift | `cranelift/codegen/src/verifier/mod.rs` | 1,963 | 测试 / fuzz |
| rustc | `rustc_mir_transform/src/validate.rs` | 1,565 | `-Zvalidate-mir`（调试默认） |
| Go | `cmd/compile/internal/ssa/check.go` | 631 | `-d=ssa/check/on` |

协程 pass 自身也带验证，且上游明说不信任自己 —— `CoroSplit.cpp:1192-1196`：

```c
#ifndef NDEBUG
  // For now, we do a mandatory verification step because we don't
  // entirely trust this pass.
  if (verifyFunction(F, &errs()))
    report_fatal_error("Broken function");
#endif
```

`CoroFrame.cpp` 2,110 行里 34 处 `assert` ＋ 4 处 `report_fatal_error`；`CoroSplit.cpp` 2,290 行里
40 处 `assert`。**所以"成熟编译器没有这层"是错的**，它们的形态是：大而通用的 IR 验证器做地基，
pass 内再堆断言。

本仓的分工正好与之一致，且第一层付 0 行：

- **L1 通用良构**：LLVM Verifier（上游 7,758 行）。本仓不自己写，而用门
  `work/tools/check-ir-verifier.sh` 钉住 `assertions_on` 与两处 `VerifierPass()` 必须无条件在场。
- **L2 z 专属关系**：615 行（本层）。它验的东西在 LLVM 眼里全是**合法 IR**。

## 5. 四个盲点

1. **语义错看不见**：slot 编号、pc 码值、drain 范围边界、终端顺序 —— 关系成立就放过。靠 558 正例
   ＋ 70 拒绝 ＋ 12 probe 兜。
2. **不可达块豁免**：`VerifyVisibility.contains` 对"使用点不可达"直接答 true（保守方向），因此
   整块死代码可以带着错误的读存在，验证器一声不响。
3. **对齐检查的跟随边界**：只跟"pass 自己从 frame base 取的指针"（源码 NOTE 写明：跟随用户
   `bitcast` 会把程序自己要求的类型算成错误）。这是刻意的口径，不是疏漏。
4. **真缺口：重复 label id 被静默吞掉**（`z_lower.zig:8713`）：

   ```zig
   try label_block.put(gpa, id, block);
   ```

   `pos_of` 的重复检测查的是"同一 `Air.Inst.Index` 落位两次"，**不会**发现"两个不同 `z_label`
   实例共用同一 id"；后者让 `label_block` 覆盖，CFG 静默接到错误的块，支配结果随之错。当前 id
   由计数器分配（`plan.label_count` / `+1`），所以"不可能发生" —— 但这是**靠构造、不靠检查**的
   假设。3 行的 `getOrPut` 守卫即可把它从假设变成 `gateFail`。

## 6. 强化计划

**P1 故障注入 ＋ 门（不改语义，只加 Debug-only 测试面）**：照本文件既有先例
（`auditPrintedOperands` / `ZIG_CO_AUDIT_AIR_OPERANDS`：`build_options.enable_debug_extensions`
＋ 环境变量，Release 构建编译掉），在 `emitPlan` 调 `verifyEmittedBody` 之前插入注入点；新门
`work/tools/check-zverifier-teeth.sh` 逐个注入跑代表性用例，断言"改坏的体会被**指名**拒绝"，
无注入时同一用例必须编过并跑过。

| 注入 | 期望被谁抓住 | 期望失败形态 |
|---|---|---|
| `duplicate` | `pos_of` 重复检测 | `decline step=emit-verify-duplicate` |
| `dominance` | 支配可见性 | `decline step=emit-verify-dominance` |
| `drop-label` | 分支目标解析 | `gateFail`（"branch target without a label block"） |
| `align` | `verifySlotAlign` | `decline step=emit-verify-slot-align` |
| `dup-label-id` | **现在无人抓** | 先记为已知盲点；补 `getOrPut` 后变 `gateFail` |

**P2 纯函数抽取（可选）**：把 Sema 无关的半边（切块 / 重复 / CFG / idom / 可见性）抽成对"体接口"
泛型的函数，用手写坏体做单测；覆盖回边、fall-through、case 体等细节，不依赖真实 emit。

**P3 参考扫描窗口改为类型派生（已论证可行，实施顺序待定）**：把 `payload_window` 从"每 tag 一个
字节宽度"升级为"每 tag 的 ref 字段区间表"，区间由 comptime 遍历 `Air.Inst.Data` 成员的字段图算出
（`@offsetOf`/`@sizeOf`），而不是 `@sizeOf(member)` 这种"整个成员都扫"的近似。

论证结论（比最初设想更精确，也推翻了一半设想）：

1. **嵌套形状已被 comptime 禁掉**，所以生成器可以简单：`collectUnenumerated`（2743）在 comptime
   断言"每个含 `Ref` 的字段都必须是成员的**直接**字段"，`Index` 字段必须属于 `container_fields`
   具名集合；违反即编译失败。也就是说"字段图里只有直接 `Ref` 字段 ＋ 具名容器字段"是既有不变量。
2. **真正的收益是消灭"尾部未初始化字节"这一类假命中**。union 成员写入时不保证清掉尾部字节，扫描
   整个成员会读到上一条指令遗留的编码；而针要求 bit 31 ＋ 索引 < `live_count`，一个遗留的真 ref
   编码正好满足 ⇒ 假命中 ⇒ 无谓 decline。精确区间后这类假命中在结构上消失，扫描也更便宜。
3. **但"纯类型推导"消不掉手写表**：tag → union 成员的映射**不在类型系统里** —— `Air.Inst.Data`
   是非 enum union，tag 不携带成员；映射只存在于 `Air.zig` 的 per-tag 文档注释（"Uses the `X`
   field."）。当前代码只为 4 个"更窄成员"（`no_op` 0 / `un_op` 4 / `ty` 4 / `repeat` 4）维护了 35＋8
   行覆盖表，`check-air-data-lockstep.py` 用那份文档反推集合做锁步。
   因此 P3 的准确形态是 **"按成员算精确区间（约 40 个成员，纯类型事实）＋ tag → 成员映射表
   （约 221 行，由既有文档解析门校验）"**，而不是"把表删掉"。
4. **代价/收益因此要说清楚**：换来"精确窗口 ＋ 更便宜 ＋ 假命中消失"，付出"一张 221 行、由门校验的
   映射表"（表的正确性有既成机制，但维护面变大）。若不接受这张表，等价收益的另一条路是"扫描前把
   成员尾部的未初始化字节按成员宽度视作不可扫"—— 那正是今天 `@sizeOf` 的做法，只是它把"成员宽度"
   当成"ref 宽度"，在含非 ref 字段的成员上仍会扫到不该扫的字节。

顺序建议：P1 → 修 `dup-label-id` → P3（按第 3 点的形态）→（视需要）P2。

## 7. 复现

```sh
./work/tools/fn-census.py work/zig-src/src/z_lower.zig --top 25     # 函数规模与行号
./work/tools/short-comment-census.py work/zig-src/src/z_lower.zig --from 8303 --to 8900
sed -n '8687,8829p;8324,8466p;8849,8887p' work/zig-src/src/z_lower.zig
curl -sL https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-20.1.0/llvm/lib/IR/Verifier.cpp | wc -l
```

## 8. 待讨论的决定点（2026-10-26 夜后的状态）

1. **已定：接受 Debug-only 注入点**。实现在 `75cacd93`（D169）：`mutateEmittedBody` 照
   `auditPrintedOperands` 的形状（`comptime enable_debug_extensions` ＋ `ZIG_CO_ZVERIFY_MUTATE`），
   新门 `check-zverifier-teeth.sh`（闸 26）四种植入各被指名拒绝，控制组必须编过并跑过。
2. **已定：`gateFail`**。实现在 `ec636b1d`（D168）：id 来自单一计数器，重复是 pass 的错，
   decline 会把它报成“不支持这个形状”；与 `branchTargetBlock` 的处理一致。
3. **已定（2026-10-27，用户）：不做**。P2 把 Sema 无关半边（块切分／重复标签／CFG／idom／可见性）
   抽成泛型纯函数、用手写坏体做单测。否决理由：这半边目前**没有已知缺陷**，抽取的收益只是可测性，
   而 558 例端到端语料＋验证器＋注入闸已经在压它；抽取还会引入**第二套计划形状**（手写坏体要跟
   真实计划同形），与 D170 否决 221 行表的理由同型——维护面涨、判别力不涨。重开判据：在 CFG／
   idom／可见性里发现一个**语料抓不到**的缺陷，且原因是这半边不能独立调用。
4. **已定（2026-10-27，用户）：不做**（原倾向不做，现按判据结案）。语义 oracle（解释 plan 对照发射体）
   要 1–2k 行、等于计划语义的第二实现；它能抓的四类（丢标签／形状不符／支配／对齐）已由验证器 ＋
   四种植入（D169）＋ 13 道闸牙（D175）覆盖，且**没有一个它独有的错误类被命名**。重开判据：先点出
   一个编译期 ＋ 执行测试都抓不到、只有独立解释器能抓的错误类。

另：**P3（窗口改类型派生）已否决**（`8361c90a`，D170）：`ty_pl` 的两个字段 bit31 全为 0 ⇒ 最常见
成员结构上不可能假命中；四个用例实测 0 命中；成本 O(z_fn × air_len) 在噪声下。留作“真观测到假命中
再加精确区间”。
