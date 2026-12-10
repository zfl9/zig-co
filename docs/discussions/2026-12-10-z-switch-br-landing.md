# z_switch_br 落地计划（活计划）

> **状态：第四轮（user/loop switch 与 AIR 边界门）完成，等待确认进入第五轮。**
> 本文是本轮实施的分批计划与进度记录，按 `docs/README.md` 的讨论档规则使用：只作参考、不作判据，
> 完成即删（过程归 git）。机制与判据的最终归属是 `z-spec.md`、`Air.zig`/lowering 的源码注释与门；
> 计划里对尚未存在的符号的称呼是前瞻记录，不是现状描述。

## 1. 决定（用户裁定，2026-12-10）

1. **每层一个 switch 视图，两种 target**：`Air.UnwrappedSwitch` 与 `InstView.Switch` 增加
   `kind: enum { body, label }`；case 同时带 `body`（body 档）与 `label`（label 档），按 kind 生效的
   契约写在声明处。不为 z 载荷复制第二份 case-table 解析器。
2. **入口派发的 miss label**：`miss_label = plan.label_count + 2`（`done = +0`、`yield = +1`），
   emitter 自己的 label 从 `plan.label_count + 3` 起。`FlatPlan.label_count` 仍只表示
   body/join/continuation 三类稠密 label。
3. **Release 档在收口批次跑**：user/loop switch 与 AIR 边界门落地时跑 Debug 全量 + 结构门；
   文档与水线批次跑 `-OReleaseFast`、`-OReleaseSmall` 全量（大切片里程碑）。
4. **共享 decl 直接绑定，不写转发壳**：`pub const hint_bits = SwitchBr.hint_bits;`、
   `pub const hints_per_bag = SwitchBr.hints_per_bag;`、
   `pub const hintBagCount = SwitchBr.hintBagCount;`（Zig 的 fn/type 都是一等 decl，没有 self 参数）。

## 2. 硬约束（不得违反）

- 不用 `z_cond_br` 链/决策树给 switch 兜底；生成不了 `z_switch_br` 就 fail-fast。
  不引入 `blockaddress` / `indirectbr`。
- 普通函数保留源码 `switch_br`；只有 zfn lowered body 换成 `z_switch_br`。
- 保留 loop switch 两条捷径：`store_filled`（不 store，head 仍 load）与零位操作数
  （无 slot/store/head load/比较）。
- 源 switch 的 items、ranges、逐 case hint 与 else hint 原样保留，包含十 prong 的 hint 袋边界。
- 一个源 switch 在 IR 里仍是一个 `switch`（jump table 允许）；不得退化成比较链。
- cold 仍是块级 marker；落点从跳板块改为 case body 的 `z_label` 块。

## 3. 分批与进度

每批完成后的动作：更新本文状态 → 向用户报告 → 等点头后进入下一批。

### 3.1 第一轮：基线复现

**动作**

- `./work/build.sh` 把 stage3 对齐到拉取后的源码。
- 复现 `docs/open-issues.md` 的水线读数。

**验证与退出判据**

- [x] `./work/build.sh` → `BUILD OK`，版本串 `0.15.2+co.75ab3cc8...`（2026-12-10 10:32）。
- [x] `./work/gates.sh` → `pass=60 red=0 skip=0`。
- [x] `./work/run-tests.sh` → `815/815 PASS`。
- [x] `./work/run-reject.sh` → `147/147 REJECT`。
- [x] `./work/run-unit.sh` → `152/152 PASS`。

### 3.2 第二轮：载体落地（无生产者）

**提交**：`feat(air): add the label-based z switch carrier`。

**内容**

- `src/Air.zig`：`z_switch_br` 追加在 `z_cond_br` 之后；`Air.ZSwitchBr` 载荷（header
  `cases_len`/`else_label`；`Case{items_len, ranges_len, label}`；hint 编码用上面的 const 绑定）；
  `typeOf` 归 noreturn；`mustLower`；`isZInsertedTag` 第四个成员；注释里的 9 → 10。
- `Air.UnwrappedSwitch` 的 kind 扩展 + `unwrapZSwitch` + `elseLabel`；`Air.print` 的
  `writeZSwitchBr`。
- `src/z_lowering/InstSchema.zig`：`PayloadForm.pl_op_z_switch`、schema row、form 映射。
- `src/z_lowering/InstView.zig`：kind 扩展、`pl_op_z_switch` 解码、audit windows、
  `zSwitchPayloadFits`；`Operands` 的跳过组加新 form。
- `src/z_lowering/AirWriter.zig`：`ZSwitchCasePlan`、`appendZSwitchBr` 与一次预留的编码器；
  hint 打包复用。
- 全枚举点：`Air/types_resolved`、`Air/Liveness`（2 处）、`Air/Liveness/Verify`、
  `Air/Legalize`、`arch/{x86_64,wasm,riscv64,sparc64}/CodeGen`、`aarch64/Select`、`c`、
  `Diagnostics` 的 inserted 计数 3 → 4。
- `work/gates/role-coverage-allowlist.txt`：`z_switch_br # fork-tag`。
- 单测：载荷往返（labels、items、ranges、跨十 prong 的 hint 袋）、两种 kind 的解析、
  inserted tag 计数。

**验证与退出判据**

- [x] build → `BUILD OK`（指纹 `30f74c57`，2026-12-10 11:08）。
- [x] `./work/run-unit.sh` → `155/155 PASS`（新增 3 个：z 载荷词数、z 载荷往返、z 视图解码）。
- [x] `./work/gates.sh` → `pass=60 red=0 skip=0`。
- [x] `./work/run-tests.sh switch zst` → `100/100 PASS`。
- [x] 行为零变化：没有生产者，发射体与矩阵读数与基线相同。

**实施记录与待过目**

- `ZSwitchBr.Case` 把 `label` 放在三词 header 内（与 `SwitchBr.Case` 的 `body_len` 同宽），
  后面只跟 items 与 ranges，没有独立的尾随 label 词；因此 case-table 走法与源 switch 同形。
  `UnwrappedSwitch`/`Switch` 的 `body` 在 label 档为空、`label` 在 body 档为 0。
- `switchPayloadFits` 保持原签名；新增 `zSwitchPayloadFits`，两者共用一个按 `SwitchKind`
  参数化的核心。`InstView.Switch` 增加 `kind`/`else_label`，`elseBody`/`elseLabel` 各自拒绝
  另一种载荷。
- **待过目**：`pub-visibility` 闸把四个新声明（`ZSwitchCasePlan`、`appendZSwitchBr`、
  `appendZSwitchPayload`、`zSwitchPayloadFits`）的 `pub` 去掉了，因为本轮没有外部调用者。
  第四轮 emitter 落地时，`ZSwitchCasePlan` 与 `appendZSwitchBr` 需要重新加 `pub`；
  `appendZSwitchPayload` 仍只由 `appendZSwitchBr` 调用，`zSwitchPayloadFits` 仍只在 `InstView` 内。
- **待过目**：`codegen/llvm.zig` 的 `genBody` 有一个只用于保持 switch 穷尽的 `z_switch_br =>
  unreachable` 臂；第三轮入口派发落地时替换成真正的 `airZSwitchBr` 臂。
- `Air.zig` 的注释计数从“nine tags / three inserted”改为“ten tags / four inserted”；
  各后端与 `Air.Liveness` 的两处列表、`Verify`、`Legalize` 都加入了新 tag。
- 门更新：`check-air-data-lockstep.py` 的 `PAYLOAD_DATA_FORMS`、
  `check-walk-lockstep.py` 的 `PAYLOAD_FORM_FOR_COMPOSITE`、`role-coverage-allowlist.txt`。

### 3.3 第三轮：入口派发改用 z_switch_br

**提交**：`feat(lowering): lower the entry dispatch to z_switch_br`（codegen 共享件与生产者可以
拆成两个提交）。

**内容**

- `src/codegen/llvm.zig`：从 `airSwitchBr` 抽出
  `buildSwitchDispatch(view, case_blocks, is_dispatch_loop)`；`lowerSwitchDispatch(view, info)`；
  新增 `airZSwitchBr`（case block = `getZLabelBlock(label)`，cold 记录到 case/else label）；
  `genBody` 的 `z_switch_br` 臂 consult `zTerminatorFollowedByLabel`。
- `src/z_lowering/FrameLayout.zig`：`emitEntryDispatch` 发 `z_switch_br`（直接 label），
  miss label + `unreach` 一并返回。
- `src/z_lowering/BodyPipeline.zig`：miss label 编号；四条派发指令的 append 顺序。
- `src/z_lowering/EmittedBody.zig`：`collectBodyTargets` 的 `z_switch_br` 臂；
  `AirChecks.assertBodyShape` 解码 z 载荷。
- `work/gates/check-terminator-arms.py`：consult 计数 11 → 12，docstring 同步。

**验证与退出判据**

- [x] build → `BUILD OK`（指纹 `e6a538a6`，2026-12-10 12:07）。
- [x] `./work/run-tests.sh zst switch zcall loop-switch` → `187/187 PASS`。
- [x] `./work/gates.sh` → `pass=60 red=0 skip=0`（`branch-hints`、`dispatch-shape`、
  `terminator-arms` 均在其中）。
- [x] `./work/run-unit.sh` → `155/155 PASS`。
- [x] 每个 lowered zfn 的入口派发都是 `z_switch_br`；AIR 里入口不再有 `switch_br`；LLVM IR
  里仍恰好有一个派发 `switch`。

**实施记录与待过目**

- 共享件按计划抽出：`buildSwitchDispatch(switch_inst, view, case_blocks, is_dispatch_loop)`
  负责手动 jump table 与 branch weights；`lowerSwitchDispatch(view, cond_ref, info)` 只做派发
  本身。`switch_inst` 仍随参数走，因为手动 jump table 的全局变量名要按指令编号取唯一值；
  `case_blocks` 的分配留在 `airSwitchBr`，这样 `loop_switch_br` 的初始派发与 re-dispatch
  继续共享同一组 block。
- **发现并记录的耦合**：`lowerSwitchDispatch` 在结束时会停在最后一个 range-else block；没有
  range 时它就是 else prong 的 block。普通 body switch 随后会逐个 case 重设 cursor，而 z 派发
  没有内联 body，下一条 AIR 指令就是 miss `z_label`。若不恢复 cursor，`airZLabel` 会看到空的
  else block，在 miss 的 `unreach` 之后再发一条自指 `br`，LLVM reader 以
  `Invalid instruction with no BB` 拒绝。`airZSwitchBr` 现在保存并恢复派发 block。备选方案是让
  `lowerSwitchDispatch` 自己恢复 cursor，但那会改到 loop re-dispatch 的共用路径，未采用。
- miss label 编号按决定 2：`plan.label_count + 2`，emitter 自分配从 `+3` 起；`EmittedBody.check`
  只多看到一个普通 label，其余编号未动。
- `pub-visibility` 闸现在看到真实调用者，`ZSwitchCasePlan` 与 `appendZSwitchBr` 恢复 `pub`；
  `appendZSwitchPayload`、`zSwitchPayloadFits` 仍保持私有。
- `airZSwitchBr` 已经按 case/else 的 hint 记录 cold label，但本轮入口派发的 hint 全是 `.none`，
  所以这条路径要等第四轮 user switch 才开始产生 marker。
- 本轮没有重跑全量 Debug 矩阵；全量与 Release 档按计划在第四、第五轮跑。

### 3.4 第四轮：user/loop switch 与 AIR 边界门

**提交**：`feat(lowering): lower user and loop switches to z_switch_br`；
`feat(lowering): assert the flat control boundary on lowered bodies`。

**内容**

- `Emitter.emitSwitch`：case/else 直接命名 body label；删除每 case 的 `z_br` 跳板；保留
  fold/空 case 的 `z_br` 与 loop head 的 store/load。
- cold：`airZSwitchBr` 记录 case/else label，`airZLabel` 消费（体末残留断言不变）。
- `TagSets.isSourceControl`；`EmittedBody.assertZFnFlatControl`；
  `AirChecks.assertOrdinaryClean`（复用并重构 body 递归遍历），在 `Pass.lowerFnBody` 的
  “无报告成功路径”上挂接。
- `tests/zfn-branch-hint.zig`：普通 switch 对加一个 cold case；门断言
  “marker 所在块 == switch 的 case/else 目标块”与每函数 switch 计数（entry + 源 switch）。
- 新用例 `tests/zfn-flat-cfg-switch.zig`：同一份 AIR 覆盖 entry 派发（resume 后进入 case 内续点）、
  user switch（items + ranges + else）、loop switch（重派发 + `store_filled` + 零位），严格断言。
- `work/gates/check-branch-hint.py` 的 marker/target 与计数；`check-walk-lockstep.py` 的
  composite row；`check-dispatch-shape.py` 的 docstring。

**验证与退出判据**

- [x] build → `BUILD OK`（指纹 `acd91a47`，2026-12-10 13:01）。
- [x] `./work/run-unit.sh` → `156/156 PASS`（新增 `isSourceControl` 单测）。
- [x] Debug 全量 `./work/run-tests.sh` → `816/816 PASS`（基线 815 + 新用例）。
- [x] `./work/run-reject.sh` → `147/147 REJECT`。
- [x] `./work/gates.sh` → `pass=60 red=0 skip=0`。
- [x] AIR 边界断言在全部语料上生效：没有出现 `assertZFnFlatControl` 或
  `assertOrdinaryBodyClean` 的误报。

**实施记录与待过目**

- `Emitter.emitSwitch` 现在直接发 `z_switch_br`，case/else 命名 body label，删除了每 case 的
  `z_br` 跳板；folded case 与空 case 的 `z_br`、loop head 的 store/load 原样保留。
  `assertColdLabelTarget` 新增 `.case_body` 与 `.switch_else_body`：case body 是 per-occurrence
  body，loop switch 的重复派发仍只从该 cold case 边进入该块。
- cold 由 `airZSwitchBr` 记录到 case/else label，`airZLabel` 消费；体末 `cold_z_labels` 空断言
  不变。`check-branch-hint.py` 新增 switch target 解析：每个 cold marker 所在块必须是某个
  switch 的 case/default 目标块，并新增每函数 switch 计数（entry + 源 switch）。
- AIR 边界：`TagSets.isSourceControl` 覆盖 body container 与 `br`/`repeat`/`switch_dispatch`；
  `EmittedBody.assertZFnFlatControl` 在 `BodyEmission.verify` 的 `EmittedBody.check` 之后对扁平
  body 做一次扫描；`AirChecks.walkBodies` 复用原有的容器递归，`assertOrdinaryBodyClean` 挂在
  `Pass.lowerFnBody` 的“无报告”成功路径。
- **命名取舍**：共享递归最初叫 `walkBody`，与 `BodyTree.walkBody` 同名，`walk` 门直接报
  “expected one walkBody function, found 2”。已用 `work/rename-identifiers.py` 改为
  `walkBodies`；`BodyTree.walkBody` 不动。
- 新用例 `tests/zfn-flat-cfg-switch.zig` 同时覆盖：入口派发落到 case 内续点（user switch 的
  item/range/else 三条路径）、`continue :sw zcall` 的 `store_filled` 重派发、零位 one-variant
  enum loop switch。`tests/zfn-branch-hint.zig` 新增 `ordinary_cold_switch`/`hinted_cold_switch`
  对；没有改动既有 `ordinary_switch`，因为 loop switch 复用它的 case 列表，改它会连带改
  loop 对照。
- **变异验证**：产品级删除 `airZSwitchBr` 的 case cold 记录后，`branch-hints` 红在
  `hinted_cold_switch: 0 cold markers`；另用一份把 cold `assume` 移出 switch 目标块的 IR
  喂给门，marker/target 检查按预期拒绝。未再单独做“去掉 case label”与“换 cond 链”的
  产品级变异（各自需要一次 4.5 分钟重建）；前者由 `collectBodyTargets`/dominance 全量覆盖，
  后者由新增的 switch 计数覆盖。
- 本轮没有跑 ReleaseFast/ReleaseSmall；按计划留在第五轮。

### 3.5 第五轮：文档与水线

**提交**：`docs: record the z switch carrier and close the open item`。

**内容**

- `docs/z-spec.md`（两处派发描述与跳转拼写）、`docs/glossary.md`（insert/dispatch/pc 行）、
  `docs/conventions.md` §8.11 的 tag 顺序、`docs/port-checklist.md`、
  `docs/fork-divergence.md`（按新指纹重测）、`docs/maintenance.md` 的 origin mark 列表、
  `docs/discussions/2026-11-09-cfg-suspend-crossing.md` 的现行机制描述。
- `docs/open-issues.md`：删除本条，保留 direct re-dispatch 候选，写新水线。
- 本文完成后删除（规则已进承载文档）。

**验证与退出判据**

- Debug 全量 + 结构门全量；`-OReleaseFast`、`-OReleaseSmall` 全量。
- 读数写进提交信息与水线；等点头后 push。

## 4. 风险与停止条件

- `collectBodyTargets` 漏边 → dominance 假阴性；必须与入口派发同批落地。
- cold marker 落到共享 label → 契约违反；由 `branch-hints` 的“marker 块 == 目标块”断言抓。
- label id 与 emitter 自分配 label 相撞 → `scanBlocks` duplicate 红；编号按决定 2 复核。
- hint 袋第 10/11 prong 边界 → wide-switch pin 必须保持绿。
- 上游全枚举 switch 有漏改 → 编译错误（预期反馈，不静默）。

## 5. 当前状态

- 2026-12-10：第一轮（基线复现）完成。构建 `BUILD OK`（`75ab3cc8`）；结构门
  `pass=60 red=0 skip=0`；Debug 矩阵 `815/815 PASS`、`147/147 REJECT`、`152/152 PASS`，
  与 `docs/open-issues.md` 的水线一致。
- 2026-12-10：第二轮（载体落地）完成。构建 `BUILD OK`（`30f74c57`）；单测 `155/155`；
  结构门 `60/0/0`；`switch zst` 关键字矩阵 `100/100`。没有生产者，行为未变。
- 2026-12-10：第三轮（入口派发）完成。构建 `BUILD OK`（`e6a538a6`）；单测 `155/155`；
  结构门 `60/0/0`；`zst switch zcall loop-switch` 关键字矩阵 `187/187`。入口派发现在走
  `z_switch_br`，miss 路径是 `z_label` + `unreach`。
- 2026-12-10：第四轮（user/loop switch 与 AIR 边界门）完成。构建 `BUILD OK`（`acd91a47`）；
  单测 `156/156`；Debug 全量 `816/816`、reject `147/147`；结构门 `60/0/0`。源 switch 与 loop
  switch 均走 `z_switch_br`，cold marker 落在 case/else body label；zfn 与普通函数的 AIR 边界
  断言在全部语料上生效。下一步：等确认后进入第五轮（文档、水线、Release 档）。
