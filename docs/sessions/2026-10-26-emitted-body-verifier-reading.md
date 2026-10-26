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

顺序建议：P1 → 修 `dup-label-id` →（视需要）P2。

## 7. 复现

```sh
./work/tools/fn-census.py work/zig-src/src/z_lower.zig --top 25     # 函数规模与行号
./work/tools/short-comment-census.py work/zig-src/src/z_lower.zig --from 8303 --to 8900
sed -n '8687,8829p;8324,8466p;8849,8887p' work/zig-src/src/z_lower.zig
curl -sL https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-20.1.0/llvm/lib/IR/Verifier.cpp | wc -l
```

## 8. 待讨论的决定点

1. 是否接受"为测试在编译器里加一个 Debug-only 注入点"（P1 的前件）。
2. `dup-label-id` 修成 `gateFail`（abort）还是可 decline？前者与 `branchTargetBlock` 一致，后者更宽容。
3. P2 的纯函数单测是否进单元腿（`run-unit`），还是留在 `z_lower.zig` 的 `test` 块里随编译跑。
4. 是否需要一个**语义** oracle（解释执行 plan 对照发射体）—— 那才是真正的第二套实现，成本 1–2k 行，
   且它想抓的错误目前由真实执行测试在抓。
