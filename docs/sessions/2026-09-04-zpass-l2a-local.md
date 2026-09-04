# L2a 本地续战记录（2026-09-04 夜，接公司交接，待续）

> 基线：`67a161a2`＋WIP（本次同 push）。二进制 20:42 含全部 WIP。
> 公司交接：`2026-09-04-zpass-l2a-handoff.md`（§4/§7 已部分证伪，见下）。

## 1. 本轮战果（5 修，根因链）

- **F1 bootstrap 修（已提交 `c32d26d7`）**：干净 `build.sh` 首爆两错——
  hook dump 无条件调 `Air.write`（zig2.c 非 debug 形态，comptime assert 炸；
  修：`build_options.enable_debug_extensions` 门）＋`aarch64/Select` 穷举缺
  2 新 tag（修：6 后端臂统一补 `z_blockaddr/z_indirectbr → unreachable`，
  与既有纪律一致）。教训：公司端加新 tag 后没跑过干净构建。
- **F2 `%25` 泄漏（spawn0/1，交接 §4 定罪 Legalize＝误判）**：append 计数锁定
  `%25`＝合成 `is_null` 本身（hook dump 是展开前 AIR，展开 append 才是来源，
  无需 Legalize 差分）。根因：`exp_a=[oom_outer, isnull]` 顺序反 → 运行时
  use-before-def 真错码（Liveness assert 立功）。修：isnull 先 append。
- **F3 `%32` Verify 误杀（spawn0）**：EXP-B flat 重入体无 `br` →
  cond mirror 数学崩（else 从空集起步，分支后 uses 被误杀；原生两臂恒 br
  结尾重置 live，`condnative2.zig` 实证）。修：EXP-B 改原生 if 同形
  （outer＋双臂 br，extra 独占）。交接 §2.3-3"flat 可行"作废（当时 Verify
  从未跑通，latent bug）。
- **F4 LLVM `ret_ptr` 垃圾崩（上报用户，批 A 方案）**：手造 `ret wrap(Eu)` 中
  wrap 类型（by-ref）≠ main 返回 `!void`（by-value）→ `isNextRet` 走
  `directReturn` 读垃圾 `ret_ptr`。结构性结论：**pass 不可手造跨类型错误返回，
  错误 lowering 恒属 Sema**（用户已批 A，有问题升级汇报纪律）。
- **F5 Sema 原生 try 发射三连错**：`addUnOp`→`addTyOp`（结果类型存 ty_op，
  payload 不可推导）／payload→error set（else 体取错误码）／漏
  `appendSliceAssumeCapacity(body)`（try 体悬空，print OOB）。
- **F6 基建**：trap 改退出码＋BUILD_DONE 判定（`67a161a2`；旧逻辑被
  `error: z-tmp codegen…` instrument 行误触发）；静默 codegen-fn instrument
  （使命完成；构建洪水来自 zig2 老二进制，探针已安静）。

## 2. A 方案改动（WIP，已验证到 Sema AIR 良构）

`ztask.spawn_alloc: ?[]u8 → error{OutOfMemory}![]u8`／Sema 发原生 try
（else 体手建 unwrap→analyzeRet 全套 trace/IES/coerce）／pass decode 认
`try(call 2参)`＋删 OOM 合成整块（−50 行：is_null/outer/errwrap/ret/br/cond/
optional_payload／err_val 注册需求消失）／`Air.ZSpawn.alloc` 文档更新。
证据：hook dump `%15 = try(%9, { %10 = unwrap_errunion_err(error{OOM}, %9)…`
形状正确（`work/log/spawn0-test3.log`）。

## 3. 当前卡点（下轮第一刀）

LLVM `lowerValue:3726 unreachable ← resolveValue ← resolveInst ← airCall:5348`
（updateFunc，`spawn0-test3.log`）。嫌疑：崩 call 的某操作数 lowering
（hidden undef／回填 ref／try 相关）。步骤：`-j1` 定函数＋临时 instrument
（或 `--verbose-llvm-ir` 看断点）定位崩 call 与操作数索引。

## 4. 待办（按序）

1. 上述崩 call 定位＋修。2. `spawnskip %31`（skip 路径 Sema 原形泄漏，未查；
   与展开无关，独立第二案）。3. `taskanno` OOB（疑并行噪声，`-j1` 重测）。
2. 16 探针回归（行为已变：spawn 类不再 TODO，基线期望待更新）。
3. 文档落字：F2/F3/A 方案记入 `leaf.md`；instrument 清理（L2a 结案时）。
4. 可复用回归晋升 `tests-probe/zpass/`（现 `work/tmp/spawn*.zig`＋`condnative*.zig` 草稿）。

## 5. 恢复命令

```bash
git pull  # 分支 z-pass
./zig build-exe -fllvm work/tmp/spawn0.zig -femit-bin=work/tmp/spawn0  # 复现
# 日志进 work/log/，禁 /tmp；build 直出不过滤；改代码前 ast-check＋git diff
```

## 6. 夜战增补（706caa69 之后，未提交→本次同 push，基线不变）

- **F7 ensure-path**：pass 直调 `analyzeFnBodyInner` 只置 `is_analyzed`，跳过
  `analyzeFuncBody` 尾的 `queueJob(.codegen_func)` → callee 永不进 codegen
  （`declare internal` 无定义，libLLVM parse abort）。改 `ensureFuncBodyUpToDate`
  （完整管线＋幂等，leaf hook 正常登记 frame）。
- **F8 genBody 截断**：上游 `.block` 臂 noreturn 即 `return`（单尾块假设）；L1a
  entry+chunks 多 noreturn 块经 indirectbr 可达 → chunk 永不 lowering（空 label）。
  修：z 预建块有后继则 `break` 继续，落完最后一块 `return`。
- **F9 fall-through 非法**：LLVM 块间必须显式终结符。entry 前补 `br`
  （`z_entry_bb` 字段判定，`llvm-as` 实证 normally + fallthrough 皆非法）。
- **F10 ptr_add 载体**：字节运算须 `[*]u8`（`.many` 单索引 GEP）；`*u8` 上游按
  指向数组发双索引（非法）。`llvm-as` 判官（`/usr/bin/llvm-as` 20.1.8 可用）。
- **F11 frame 偏移**：`sizeT`（非总量；总量只用于分配 size）。
- **F12 悬空切片（v6 案，大鱼）**：`cur_body`/`user_args` 借自 extra，合成期
  `addExtra` 重分配即悬空（0xAA 释放填充写进新主 body，第二轮 scan OOB）。
  spawn0 纯属容量幸运。修：splice 前重取 body，positions 用值，user 实参拷 owned。
  纪律升级：跨 `expandSpawn→One` 边界同样适用 decode/合成分离。
- **基建**：TMPDIR GC 吃掉 work/tmp 探针（spawn0 已重建；triage 脚本迁
  `work/triage-zpass.sh` 进版本管理，输出仍落 work/tmp+work/log）。
- **结果**：spawn0 链接＋RUN=0；spawn0b（state 必 `.yielded`）RUN=0 ——
  **L2a 首程运行时闭环成立**（alloc→首调→yield→state 回写）。
- **16 探针分诊**：11 拒绝全对；genrule/taskanno 链接✓；arityok/genspawn/
  custommeta 保守跳过→TODO（缺形状原因待查）；**litresume 由 TODO 退化 abort** ——
  `zirZResumeCancel:7142` 缺 `ensureUnusedCapacity`（潜伏，加一行即修）。
- **下轮第一刀**：F13（一行 ensure）→ litresume 复绿 → 三 skip 形状归因 →
  16/16 基线更新 → 晋升 tests-probe/zpass（spawn0/0b 类）。
- **F13 收官＋三 skip 归因（本轮已做）**：
  - F13：一行 `ensureUnusedCapacity`（`zirZResumeCancel:7142`），litresume 复绿；
    审计其余 3 处 AssumeCapacity 皆有 ensure。
  - arityok=compositor（L2a leaf-only，正确跳过）；custommeta=非 void R
    （leaf `result-store` 未实现，`lowerLeaf:106` 故意门，L2b；synthesis 侧 res 分支已就绪）；
  - genspawn=泛型实例 Sema 未记 R（`z_fn_user_ret_types` 实例/模板双 miss →
    leaf 门跳过；L2b 修：实例路径补记或 marker-R 回退；comptime 实参映射同样待验）。
  - 19 探针基线：11 拒绝✓／5 链接✓（l2a 三件 RUN=0＋genrule/taskanno）／3 TODO 跳过（理由已写进各文件头）。

- **L2b-P0a（2026-09-04 晚）**：非 void R leaf 首通（l2b-r-done RUN=0）。
  - `lowerLeaf`：放开 void-only 门；收集 result_arg（第3隐藏参数）；ret 终结前
    unwrap(?*anyopaque)→bitcast(*R)→store(用户 return 值)→ret.done。
  - result 指针预合成必须在**主 body 顶层**（chunk 不可直接引用 .arg：Liveness 视
    arg 主 body 用后即死）。教训：最初内联在 chunk 内 → `dead operand reused`。
  - **Liveness z_depth 修复（真 bug）**：z-region 块（体含 z_blockaddr）的 ret 触发
    analyzeFuncEnd 清空 live_set——多 chunk 顺序排列时前一 chunk 的 ret 误杀后一
    chunk 需要的主 body def（%17 dead-reuse 案）。修：main pass 加 z_depth，
    z 块内 ret 豁免清空，函数级终结清空移至 analyze(main_body) 后。Verify 侧
    已有对称 z_depth（178 行 ret 放宽）。顺手清 `z-tmp leak` 残留 instrument。
  - expandSpawnOne：非 void R 实参链 `*R→bitcast→*anyopaque→wrap_optional`（实参
    AIR 类型必须匹配 callee 形参 `?*anyopaque`，LLVM airCall 按实参自身类型 lower）。
  - custommeta 越过错点：`z_call marker TODO` → `z_resume marker TODO`（L2c 边界）。
  - 21/21 基线：5 运行时 RUN=0＋拒绝 11＋genrule/taskanno＋3 TODO（litresume/genspawn/
    arityok）＋custommeta 卡 resume。

- **L2c-caller（2026-09-05 凌晨）**：plain fn 内 `@resume` caller 侧展开首绿。
  - 链路：lhs 须为同体 spawn 的 try 成功值 → z_spawn marker → z_call → inner call
    callee（Task 头不存函数指针，同体反查零结构改动；跨函数传 task 留后刀 TODO）。
  - 合成：state 置 .resuming（tag 2）＋arg 入槽（零位宽 ResumeArg 只置 tag）＋
    frame 推导（task＋sizeT，与 frame_ty 无关）＋result 槽（spawn 同形）＋新 .call
    重调 actor（callee＋原用户实参＋隐藏三件套）＋原生 if（yielded/done 分支）。
  - 顺序 resume 先行（解码依赖 spawn 链完整；合成只引值/索引，spawn 后跑适配）；
    callee 用 ensureFuncBodyUpToDate 幂等保 codegen（F7 复用）。
  - 验证：l2c-resume-min（void）＋custommeta（非 void R＋真实 ResumeArg 入槽）复绿；
    l2b-r-done 升级 P0b（resume 后 state.done==7，result-store 端到端实证）。
  - 22 探针：9 RUN=0＋3 TODO（arityok/genspawn/litresume，compositor/cancel）＋10 拒绝＋genrule。
  - 留后：callee 侧 yield 值物化（z_yield 跨块 uses 仍 deny 跳过）＋@cancel＋跨函数 task。

- **L2c-yield（2026-09-05 凌晨）**：callee 侧 `@yield()` 值物化首绿（双路径 RUN=0）。
  - 登记：z_yield 跨块 uses 不再 deny；void→void 改写，零位宽留后刀，其余按 ResumeArg
    全类型登记 spill 槽（不走标量门）；store_mat 跳过（def 系丢弃 marker）。
  - 物化：紧随 chunk（dc+1）头部插 [payload_ptr, ld0, slot_ptr, slot_store]，用点直连
    ld0；更晚 chunk 走 frame loads（二次 resume 改写 resuming payload 后仍正确）。
  - 根因两则：①隐藏 task 参擦除为 *anyopaque，leaf 内无从得 Task 布局——新增
    `Zcu.z_fn_task_types` 边表（Sema decl 期登记 func/owner_nav 双 key，与 R 同构），
    另顺手把 state_p 操作数重类型化为真 *Task（擦除指针 struct_field_ptr 必错）；
    ②mat 指令误入两处 body（yield_top＋chunk 头）致 liveness 双杀——单归属纪律：
    顶层只留 task_cast/state_p，mat 只住 chunk 头（自支配）。
  - 24 探针：11 RUN=0＋3 TODO（arityok/genspawn/litresume）＋10 拒绝＋genrule。
  - 留后：@cancel＋跨函数 task＋泛型实例 R＋compositor。

- **L2c-cancel（2026-09-05 凌晨）**：caller 侧 `@cancel(t, arg)` 展开首绿（RUN=0）。
  - 重构：resume drive 拆 `decodeDriveChain`（链解码，out-param 零改动复用）＋
    `driveActorInner`（合成，返 exp，形状失败 null）＋`spliceAtMain`＋`clobberMarker`；
    `expandDrive` 双 tag 分发（expandResumeOne 瘦身直调，行为零改）。
  - cancel：Task field 1 canceling 置 true＋外层原生 if（已置→单 br 跳过驱动，
    spec §5.5 幂等；否则置位＋drive 全进 else 臂，主 splice 只进三件套）。
  - 教训：`pt.intValue` 不接受 bool（intern assert 炸）——bool 字面量用
    `Air.Inst.Ref.bool_true` 现成品。
  - 探针语义修正案：cancel 是驱动不是冻结——单 yield leaf 一次 cancel 即 done；
    双 yield 版可观测证伪跳过（重驱则变 done，实测仍 yielded）＋resume 收尾 done；
    二次 cancel 跳过亦避开重驱已终态任务的 UB（resume 侧仍是用户责任）。
  - 25 探针：12 RUN=0＋3 TODO（arityok/genspawn/litresume）＋10 拒绝＋genrule。
  - 留后：.canceled 终局翻译（compositor/root 边界）＋泛型实例 R＋compositor z_call。

- **T1 泛型实例 R（2026-09-05 凌晨）**：genspawn 复绿（BUILD=0 RUN=0，26 探针 13 RUN=0）。
  - 定罪（临时探针，事后即删）：模板只登记一次（record func=23028 nav=992，
    funcCommon 不经过实例）；实例（23038/16344）leaf-R-miss → lowerLeaf 失败 →
    frame 未登记 → spawn 跳过 → z_call 泄漏。
  - 方案选 marker-R 回退（弃 Sema 补记：实例化点重解 R 重复逻辑且易错）。
    三处补第三级（generic_owner 模板 owner_nav，与 PerThread body hook 同链）：
    lowerLeaf R 门（真 blocker）＋Task 边表（同构潜雷）＋Sema zCalleeUserRetTy（潜雷）。
  - 正确性：模板仅 R 非 poison 才登记 → 命中即实例一致，miss 安全跳过；
    frame 本体由实例 body 构建恒实例正确；body 期已信任同链（fn_ret_ty）。
