# z_lower.zig 逐行精读台账

本轮目标：把 `work/zig-src/src/z_lower.zig`（8535 行 / 122 个顶层 fn）**逐行**读完并收口。
这是本轮唯一的记录处，**不再往 `review-report.md` 追加**（那份报告保留为历史，其中的 `R2-`/`R3-` 编号属冻结历史）。

## 开轮背景

- 起点提交 `f2f54d45`，编译器指纹 `919f54d9`，水线：正向 539/539 · reject 16 门 · 单测 64/64 · 探针 8/8。
- 上一轮（`review-report.md` 的 R2）只把 `z_lower.zig` 读到"骨架印象 + 若干区域深读"，明确声明
  **Part 17 展开链、Part 18/19 发射器主体未逐行**；其后又有大批落地（稠密序号 + `switch` 分派、
  ②④⑥ 稠密化、verify 支配树重写、宽度上界删除、包线 1024），这些都没被逐行复查过。
- 本轮按**固定行区间**切单元推进，不按文件里的 Part 编号组织（Part 号只在需要指路时提）。

## 方法与纪律

- **单元切分**：每单元 300–700 行；大函数（`emitPlan` 1063 行、`expandSpawnOne` 441、泛型 `Walker` 431、
  `driveActorInner` 239）先按其内部注释分段，再定为子单元。
- **覆盖判据**：单元读完 → 覆盖表标 ✅（附读到的提交）→ 结论写进本文件（"无发现"也要写）。
  没记录的读等于没读。
- **十面镜子**（每单元重复）：① 边界（extra 偏移/切片长度/索引算术）② 读写对称（append↔decode）
  ③ 所有权与生命周期（借用是否跨 append、谁分配谁释放）④ 失败路径（try/decline/OOM/锁释放）
  ⑤ 不变量与断言（前件是否由上游保证、debug-only 空隙）⑥ 注释与实现一致（含 doc 指针、spec 节号）
  ⑦ 可移植性（宽度假设、指针宽度、endian）⑧ 死码与重复（残留能力、空壳 banner）
  ⑨ 命名与形状（不透明代号、缩写、`str_X`、`ctx/_ty/_ref/_ns` 族）⑩ 性能形状（循环内查表/分配，要实测）。
- **九条横切链**（纵读之外另做，抓"生产者—消费者不一致"）：帧布局链、站点生命周期、pc 链、操作数链、
  六个 pseudo 的全生命周期、拒绝门（对"合法程序零拒绝"逐条给依据）、extra 编解码索引表、锁与并发、spec 追溯。
- **发现命名**：用"症状＋机理（＋用例文件名）"实述，**不用 `R4-01` 这类代号**（`AGENTS.md` 命名纪律）。
- **证据**：能机器化的一律挂门或探针；可疑处先 `tests-probe/` + `work/run-probe.sh`，确认后带断言转正 `tests/`；
  临时仪器用 `ZIG_CO_AUDIT_*` 开关，**用完删净并核指纹复原**。
- **暂停条件**：任何单元一旦暴露"结构性模式"问题（例如 extra 编码不一致），**立即停止纵读**，先全仓扫同类形状，
  扫完再回队列——否则同类问题会在后面重复撞见。
- 本文件只做记录；发现要改源码时另开独立提交（测试即规约：先探针、后修复、带钉子）。

## 覆盖表

| 单元 | 行区间 | 区域（就近函数/结构） | 状态 | 读到提交 |
|---|---|---|---|---|
| U1 | 1–260 | 文件头、导航图、布局常数、`TaskHead`/`resolve` | ✅ 已读 | `f2f54d45` |
| U2 | 261–876 | AIR reader helpers、`BodyCursor`/`BodyRef`、`ice`/`gateFail`/`assertAlways` | ⬜ 未读 | |
| U3 | 877–1372 | 帧/任务路由结构族（`BaseRefs`/`FrameLayout`/`verifyBody`） | ⬜ 未读 | |
| U4 | 1373–1662 | `zLowerFnBody` + `surveyBodyMembers` | ⬜ 未读 | |
| U5 | 1663–1804 | 空壳 banner、comp 小件、`decodeStationSite`、`ZSite` | ⬜ 未读 | |
| U6 | 1805–2401 | 泛型 `Walker` + `RefWalker` | ⬜ 未读 | |
| U7 | 2402–2639 | `ZSnapshot` + assert 自校验族 | ⬜ 未读 | |
| U8 | 2640–3164 | 展开机制助手、`decodeDriveChain` | ⬜ 未读 | |
| U9 | 3165–3403 | `driveActorInner` | ⬜ 未读 | |
| U10 | 3403–3784 | resume/cancel 展开（含 `expandCancelOne`） | ⬜ 未读 | |
| U11 | 3785–3818 | `expandSpawn` 入口、`spawnSkip` | ⬜ 未读 | |
| U12 | 3819–4260 | `expandSpawnOne` | ⬜ 未读 | |
| U13 | 4261–4557 | `LowerWriter` + 发射助手 | ⬜ 未读 | |
| U14 | 4558–4923 | `OrderWalk` | ⬜ 未读 | |
| U15 | 4924–5189 | `lowerTries` | ⬜ 未读 | |
| U16 | 5190–5450 | `spillAnalyze` + `allocStaysOnStack` | ⬜ 未读 | |
| U17 | 5450–5867 | 站点/操作数/名册助手 | ⬜ 未读 | |
| U18 | 5868–6092 | `planBuild` / `planAudit` | ⬜ 未读 | |
| U19 | 6093–7072 | survey/verify 助手（含 `surveyBodyRef`） | ⬜ 未读 | |
| U20 | 7073–7400 | `dominatorIntervals` / `verifyEmittedBody` | ⬜ 未读 | |
| U21 | 7400–7472 | `lowerBody` 等过渡件 | ⬜ 未读 | |
| U22 | 7473–7781 | `emitPlan` 前段（plan 层、scope gate、前导） | ⬜ 未读 | |
| U23 | 7782–7849 | `emitPlan` 跨挂起分析（只读） | ⬜ 未读 | |
| U24 | 7850–8535 | `emitPlan` 突变点→发射（686 行） | ⬜ 未读 | |

## 发现

分级：`缺陷`（会错/会崩，要修）· `文档漂移`（注释/导航与代码不符）· `冗余与死码` · `疑点`（需裁定才能定性）。

### D1 `Part 4` 是空壳 banner，导航图仍承诺内容 · 文档漂移 · 低危

- 现象：导航图（`z_lower.zig:19`）写"Part 4: classified rejection gates"，但 1663 行的 banner 下一行直接是
  Part 9 的 banner，**该节 0 行内容**。
- 机理：原先长在这里的 `ResumeRegion`/`RegionPatch` 一族随旧路退役被 `4ad44e51` 删除（`git log -L 1660,1668` 可证），
  banner 与导航图条目没跟着走；真正的"拒绝门"助手（`ice`/`gateFail`/`assertAlways`）如今在 493–514 行，
  位于 Part 2 的区间里。
- 处置建议：删掉空 banner 与导航图那一行，或把导航条目改指 493–514（二选一，看是否仍想保留 Part 号作稳定标识）。

### D2 "the ~60 `@ptrCast` sites" 计数已陈旧 · 文档漂移 · 低危

- 现象：`z_lower.zig:31` 的布局 pin 注释称本文件有 "~60 @ptrCast sites"，实测 **29** 处（`grep -c`）。
- 机理：pin 的前提（`Air.Inst.Index`/`Ref` 均 4 字节，u32 extra 与它们互转）仍成立，只是历次重构（②④⑥ 稠密化、
  游标化）把站点数砍掉了一半多；注释里的数字没人跟着数。
- 处置建议：改成不带数字的表述（"the `@ptrCast` sites that reinterpret …"）或写下当前数与"随重构变化"的提示。

### D3 `lowered_leaf` / `lowered_comp` 的区分没有读者 · 冗余与死码 · 记录级

- 现象：两个标志只在 `zLowerFnBody` 内被写（1427）、被读一次（1493 的 `claimed = lowered_leaf or lowered_comp or lowered_actor`）；
  区分二者的 `is_leaf_shape` 只另外喂给 rollback 日志文本（1434–1440）。
- 机理：leaf/comp 是旧"纯转发合成器/叶子"两条路的簿记；发射器合并成一条后（代码注释自己写着"One flat emitter owns
  every z_fn body … differ only in which bookkeeping flag the caller reads afterwards"），这个区分对**决策**已无影响，
  真正被引用的只是两条 rollback 日志字符串（普查工具在读）。
- 处置建议：要么把两个 bool 合成一个 `claimed_shape`（日志文本保持不动），要么在字段注释里点明"区分只为日志/台账"。

## 疑点

### Q1 编译器自身不变量被违反时，处置方式不统一（decline vs `ice`/`gateFail`）

- `TaskHead.resolve` 的三处调用点都把"Task 头与布局常数不符"（本编译器自己的 bug，不是用户程序不支持）当作
  **decline** 处理：3139 `orelse return false`（形状谓词）、3935 `spawnSkip("TaskHead.resolve: task head fields
  no longer match the layout constants")`、7634 `log.debug("decline step=task-head")` + `return false`。
- 但同类"自己写下的不变量"在别处是**响亮崩溃**：`z_body_ret_ty` 查不到走 panic（`zUserRetTypeOf` 单点）、
  `bodyRefOf` 越界走 `ice`、`firstResidueTag` 空走 `gateFail`。而 U1 的文档注释自己宣称 "A mismatch fails lowering loudly"。
- 结果：布局漂移最终以"该函数不支持（NYI）"的诊断呈现给用户，而不是"编译器 bug"。都需要裁定：
  ① 保持"decline + 指名原因"（编译器不崩、有诊断）；② 改成 `gateFail`/`ice`（明确这是编译器 bug）。

## 单元记录

### U1（1–260）文件头、导航图、布局常数、`TaskHead`

读法：全文逐行 + 交叉核对（`grep` 调用点/构造点、`git log -L` 追空壳来源、`grep -c` 复算注释里的数字）。

已核清（无问题，留证）：

- 文件头三项契约（责任、挂点、次序）与实现一致：挂点确在 `Zcu/PerThread.zig:3038`（`analyzeFnBodyInner` 尾部，
  Sema 活着、AIR 已定稿、Liveness 未起）。
- 布局 pin 的前提成立：`comptime` 断言 `@sizeOf(Air.Inst.Index) == 4`、`@sizeOf(Air.Inst.Ref) == 4`。
- `z_hidden_param_count` 取自 `std.zig.AstGen.z_hidden_param_count`（单一真相，编译器内的副本不会漂移）✓；
  声明为无类型 `comptime_int` 的理由（同时适配 u32/usize 上下文）成立 ✓。
- `max_body_nesting = 1024` 的注释与包线决策一致（256 时实测 128 层可降/129 层拒；两层/源级的换算；
  "宽度不设界"有 400 臂探针为据；"这是 fail-fast 政策不是悬崖"）✓。
- `TaskHead.resolve` 确实按**名字**解析每个保留字段、按布局常数逐一比对索引，并校验
  `alloc_align`/`alloc_size` 为 `u32`、`canceling` 为 `bool`、`entry` 为指针、state 联合的五个变体按名字对上常数 ✓
  （含"先 `resolveFields` 再取 tag"的理由：ReleaseFast 模块里联合可能还没解析开）。
- `z_task_seeded_head_fields` 有意排除 `ctx` 并写明理由（零尺寸载荷有地址无字节，单独由覆盖断言接管）✓。
- `DeclineReason` 六个变体全部有构造点（`.survey` `.plan_audit` `.walk_unsupported` `.emit_shape`
  `.spawn_shape` `.drive_shape`），"首因粘住 + 后来者只留 breadcrumb"的 `declineMark` 与注释一致 ✓；
  `spawnSkip` 把原因打进日志并解释"为什么在调用点记录"（函数内联，日志行就是调用点）✓。
- `Zcu.zig:48` 的测试锚点带说明（它让 `z_lower` 进单测图，删了会静默掉 10 个测试）✓。
- 注释里引用的 `zGetActorRetTy` 真实存在（`Sema.zig:6933`，`ztask.zig:37` 也以导航引用指向它）✓。

发现：D1、D2、D3。疑点：Q1。
