# 2026-09-13 夜间交接：臂路每路径结果投递（D-1a 入库 ✓ / D-1b WIP ✗）+ 切片②搁置

> **一句话状态**：`tests/` **374**（Debug + ReleaseFast 双模式全绿 ✓）、`tests-reject/` **37**（注解对账 + 守卫覆盖 `gaps=0` ✓）、
> `tests-bug/` **76**（75 reject + 1 runfail，crash=0 ✓）。
> 本轮把 **D-1a（臂尾 `ret(marker)` 交付）** 做完并入库 ✓（`zcall-in-if-return` 转正 ✓）；
> **D-1b（load-tail 交付）** 实施到"准入侧全通（tracer 已证 ✓），但卡在一处 survey 阶段的拒绝 ✗"，代码保存在本地分支
> **`wip-load-tail-arm`**（已推 ✓，master 干净 ✓）；**切片②（裸顶层 `switch_br`）已搁置** ✗，待 A/B/C 拍板。
> 所有 WIP 分支与本文件都已推送 ⇒ 公司机器 `git fetch --all` 即可直接续作 ✓。

---

## 0. 明天第一件事（TL;DR）

1. **给 D-1b 定性**（二选一 ✓）：
   - **继续（推荐 ✓）**：`git checkout wip-load-tail-arm` ⇒ 按 **§5** 加一对 tracer ⇒ `./work/build.sh`（≈3.3 min）⇒ 读出拒绝点 ⇒ 修正 ⇒
     按 **§6** 验收并入库；
   - **回退 ✗**：`git checkout master && ./work/build.sh`（master 无 D-1b 代码 ✓，回退即恢复已验证状态 ✓）。
   - ⚠️ **磁盘二进制当前 = WIP 版本** ✗ —— 在定性之前**不要**跑全套件并把结果当结论 ✓。
2. 之后建议顺序：**D-1b 收尾 → D-1c（switch 臂版 2 例）→ 切片②拍板 → item 18 → item 23 → T2.5**（理由见 §7）。

---

## 1. 起点 / 授权 / 本会话范围

- 起点 HEAD `6144ba62`（T3 两形状已记账）⇒ 终点 HEAD **`eff78ffe`**（已推 `origin/master` ✓）。
- 授权：用户批准 **D-1 开工**（"按你推荐的来" ✓）与 **方案 A**（D-1b 准入 + 发射同批落地 ✓）；
  长期授权"无需授权（除架构/方案选择）"✓、自主推进模式 ✓、push 默认允许 ✓。
- 本会话提交链（10 条 ✓）：

| 提交 | 内容 |
|---|---|
| `093cfdfb` | T2.5（`z_call` 方法语法）侦察落账 |
| `cf4e45ba` | 施工图 §5.8 + §5.7 A 清单刷新 |
| `674e4c09` | **切片① feat**：`try` 嵌套早返回容器就地重写（`nestedExitOf` / `rewriteNestedExit`） |
| `b1cfaf5a` | 切片① docs：`errdefer-cancel-cross` 转正（tests 372→373、bug 78→77 ✓） |
| `4af2f93d` | 切片② 尝试 + 回退 + 准入面事实（callsite 无死代码 ✓） |
| `2a91e87b` | 切片② 搁置 + **根因钉死**（`survey.z_ret = ret_inst orelse …` ✗） |
| `06119cfe` | D-1 侦察 + 初版切分 |
| `a7e4d480` | 账本指针 |
| `09346150` | D-1 范围修正（D-1a/D-1b **不可分离** ⇒ 单 L 切片） |
| `999f0b59` | **D-1a feat**：臂尾 `ret(marker)` 交付 ⇒ `zcall-in-if-return` 转正（tests 373→**374**、bug 77→**76** ✓） |
| `eff78ffe` | D-1b WIP 落账（施工图 §5.5c） |

---

## 2. 当前水位与分支状态

| 套件 | 数量 | 状态 |
|---|---|---|
| `tests/` | **374** | Debug 374/374 ✓ + ReleaseFast 374/374 ✓（逐项一致 ✓） |
| `tests-reject/` | **37** | 37/37 REJECT ✓ + `annotation check: OK cases=37 annotations=38 matched=38 uncovered=11 mismatch=0` ✓ + `guard coverage: OK guards=30 covered=25 gaps=0 allowlisted=5` ✓ |
| `tests-bug/` | **76** | 75 reject + 1 runfail（`cancel-defer-unwind` = G6）✓，crash=0 ✓ |
| `tests-fail/`、`tests-probe/` | 0 | 顶层仅 README ✓（已退役 ✓） |

`tests-bug/` 症状分档（README 口径 ✓；**快照式、可重叠** ⇒ 合计不等于 76 ✓）：
**G1 mix 62**（`z_fn cannot mix z_call and @yield` ⇒ 需 **D1** XL ✗）／**G3 marker NYI 18**（`z_call` 快照 13 名 —— 其中
`errdefer-cancel-cross`、`shadowed-const-cross`、`zcall-in-if-return` **已退役** ⇒ 实际在账 ≈10；`z_yield` 5 名 ✓）／
**G5 spawn 口味 2**（需 **D2**）／**G6 产品 bug 1**（cancel × defer ⇒ 需 **D3**，被 **item 18** 阻塞 ✗）。

本地分支（全部已推 `origin` ✓）：

| 分支 | HEAD | 内容 | 备注 |
|---|---|---|---|
| `master` | `eff78ffe` | 主线（含 D-1a ✓ + 全部台账 ✓） | 干净 ✓ |
| `wip-load-tail-arm` | `d5e5f506` | **D-1b WIP**（+221/−6，`z_lower.zig` ✓，含诊断 tracer ✗） | 从 `eff78ffe` 分出 ✓，**勿在此基础上做大重构** ✓ |
| `wip-drain-crash` | `c7286f3a` | item 18：drain 发射侧（**未验证** ✗，勿 rebase ✗） | 保留现场 ✓ |
| `wip-drain-bisect` | `b1a82582` | item 18：R1–R3 二分中间态（AstGen/Sema 空心 + `print_zir` 回退尝试 ✓） | 二分未完成 ✗ |
| `wip-drain-snapshot` | `c7286f3a` | 与 `wip-drain-crash` 同一提交（快照别名 ✓） | — |
| `z-pass` | `16912edf` | 历史分支（已推 ✓，`master` 已含其成果 ✓） | 只读参考 ✓ |

---

## 3. 机制结论（本轮"新知识"，续作前务必读）

1. **直路（非臂）非 void 站结果的交付手法**（既有 ✓，本轮确认）：
   `site.alloc` = **每站一个 prologue 栈槽**（"non-void station requires the prologue alloc" ✓）；
   子调用把它当 `res` 传（`*R → *anyopaque → wrap` ✓）；子写完后在 done 路 `load(alloc) → store(标记的 spill 槽)` ✓，
   spill 机制负责所有使用者 ✓。
2. **臂路（本轮之前）**：结果投递只有**单常量** `survey.z_ret_value`（门：臂形状的非 void 尾 ret **必须是常量** ✓），
   且**臂的 marker 之后代码整段丢弃** ✗ ⇒ 只能覆盖"容器选哪条站跑、结果是常量"的形状 ✓。
3. **D-1a（已入库 ✓）= "臂把站结果交付出去"的第一种形状**：臂尾 `ret(marker)`（直接返回 ✓）。
   实现：`ZArmSite.delivers` ✓ ⇒ `plantFrontAssemble` 给 `compChildCall` 传**函数结果指针**（由 carrier 派生 ✓，
   与直路 `site_res` 同源思路 ✓）⇒ 子站完成即写入结果位置 ✓、该臂跳过常量投递 ✓；
   **无站臂**拿到一段合成段（`label → 派生结果指针 → store 尾常量 → z_br(DONE)` ✓）。
   ⇒ 保 SSA 值单一 ✓、零新增 label/join/spill ✓；`zcall-in-if-return` 转正 ✓。
4. **D-1b（WIP ✗）= 同族第二种形状**（`tests-bug/branch-promote-if-else.zig` ✓ 两臂各一站 ✓）：
   ```zig
   %6 = alloc(*u32)                       // 提升局部 r
   %7 = store_safe(%6, <u32,0>)
   %10 = block(void, { %21 = cond_br(%0, then, else) })
         then: %13 = z_call(u32,…); %14 = store_safe(%6, %13); %15 = br(%10)
         else: %18 = z_call(u32,…); %19 = store_safe(%6, %18); %20 = br(%10)
   %23 = load(u32, %6); %25 = ret_safe(%23)   // 尾 = 读该局部（非常量 ✗）
   ```
   即"**臂把站结果写进局部槽，尾读该槽返回**" ✓。方案 A（已批准 ✓）= **准入侧放宽 + 复用 D-1a 的交付机制**（发射侧零改动 ✓）：
   ① 臂纪律放行 `store_safe(L, marker)`（`k == pos+1` ✓ 后接 `br` ✓），记录 `ZArmSite.delivery_slot` ✓（两臂必须**同一个** `L` ✓）；
   ② 尾门遇非常量 ⇒ `admitLoadTailDelivery` ✓：要求 `arm_sites.len == 2` ✓、槽是 `.alloc` ✓、尾区间仅 dbg + 该 load ✓，
      并做**白名单不变量**（`loadTailRefOk` ✓：可达体内（含嵌套 body ✓）对 `L` 的引用只允许**该尾 load** / `dbg_*` /
      **写**（`bin_op.lhs == L` ✓）；`bin_op.rhs == L`（指针值外逃 ✗）或任何其他读 ⇒ 拒 ✓；且**尾 load 的唯一读者必须是尾 ret** ✓）；
   ③ **straight-alloc 排除门 deferred 化**（见 §4 发现①）✓；④ **post-segment 纯形状分区门**放行被准入的那一条 `load`（新 `survey.load_tail`）✓。
5. **D-1b 的两个"硬发现"**（都是**门**的问题，不是形状识别器 ✗）：
   - **发现①**：原门 `if (survey.straight_allocs.items.len > 0 and (cond_owner != null or arm_sites.len != 0 or …)) return .rejected;`
     位于**臂收集之前** ✗ ⇒ 只要函数里有"提升局部"就永远进不了臂路 ✓（注释依据："those assemblies don't know straight slots" ✗）。
     已改为 **`straight_alloc_shape` 记账 + 臂收集之后再判** ✓，且只豁免 **load-tail 交付槽** ✓
     （理由：该局部被证明**只写不读** ✓ ⇒ 不需要任何 frame slot ✓）。
   - **发现②**：`post-segment 纯形状分区门`（注释："post-segments hold clonable pure shapes only (store [const value + result-chain dest] / line numbers)" ✗）
     只收 dbg + store ✗ ⇒ 尾部那条 `load` 被拒 ✓。已放行"被准入的 `load_tail` 那一条" ✓（其余 load 仍拒 ✓）。
6. **顺手记牢的 API/语法陷阱**（都踩过 ✓）：
   - Zig **不允许** `if (opt) |v| if (cond) { … }` ✗（外层 `if` 的 body 不能是无 `else` 的 if 语句 ✓）⇒ 用带标签块 `if (…) |v| blk: { if (…) break :blk; … }` ✓；
   - `LowerWriter.appendWrapOptional` 返回 **`Air.Inst.Index`** ✗（非 `Ref` ✓）⇒ 入 `segment.append` 用原值 ✓、传给 `compChildCall` 用 `.toRef()` ✓；
   - `FindWalker` 的 `VisitContext.find` 收 **`Air.Inst.Index`** ✗（非 `Ref` ✓）；
   - `plantSurveyShape` 内部 `const sema: *const Sema = sema_mut;` ✓ ⇒ 新增 helper 的形参用 **`*const Sema`** ✓（否则编译报 `expected '*Sema', found '*const Sema'` ✗）；
   - `borrowBody(sema, end, len)` 的 `end` 是**体起始**偏移 ✓（`Block.end` 语义 = 头部结束 = 体开始 ✓）；误传"体结束"会读到保留区 `0xAA` 并崩 ✗；
   - `store`/`store_safe` 的操作数在 `datas[i].bin_op`（`lhs` = 指针 ✓，`rhs` = 值 ✓）。
7. **诊断手法（可复用 ✓，本轮全靠它免猜测 ✓）**：
   ① `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-bug.sh <kw>` ⇒ 读 `comp survey scan|tail …` 与 `comp plant bail … site=survey` 序列；
   ② 在关键位置插 `log.debug("comp survey …")`（进度 + decline 两类 ✓），**一次构建**即读出错在哪一段 ✓；
   ③ 用 `awk 'NR>=A && NR<=B && /return \.rejected/ {print NR": "$0}'` 把区间内的门**列出来**（免构建 ✓），再逐条与实测 AIR 对照 ✓；
   ④ `--verbose-air` 全量 dump 极大 ⇒ 必须按 `# Begin Function AIR: <func>:` 定点 `awk` 抽取 ✓（函数名带模块前缀 ✓）。

---

## 4. D-1a 的落地清单（已完成 ✓，供对照/回归参考）

`z_lower.zig`（`999f0b59` ✓，12 处改动 ✓）：
`isAnyDbgDecoration`（dbg 宽口径谓词 ✓）/ 无站臂准入 ✓ / `ZArmSite.delivers` ✓ / 臂尾 `ret(操作数 = marker)` 准入 + `child_r_ty == result_ty` ✓ /
`arm_sites` 计数门 `!= 2 → == 0` ✓ / 常量门 `> 0` ✓ / 交付臂传结果指针且跳过常量投递 ✓ / 无站臂合成段 ✓。
验收：双模式 **374/374** ✓ + reject 37/37 ✓ + 注解对账 ✓ + 守卫覆盖 `gaps=0` ✓ + bug **76**（crash=0 ✓）；
`zcall-in-if-return` 转正 ✓；台账四处（`README.md` / `tests-bug/README.md` / 账本 §0.1·§0.2 / 施工图 §5.5b）✓。

---

## 5. D-1b 未解阻塞（**精确接力指令** ✗）

**症状**：`tests-bug/branch-promote-if-else.zig` 仍 `comp plant bail func=23033 site=survey` ✓；
加了区间 tracer 之后 **`gate=post-partition` 未打印** ✗ ⇒ 拒绝发生在
**臂收集完成之后、`gate=post-partition` 之前**（代码区间 `z_lower.zig` 约 `7655–7748`）✗。

**已排除**（都有 tracer 证据 ✓）：
- `admitLoadTailDelivery` 内部的所有拒绝点（**无一条 decline 日志** ⇒ 已通过 ✓；且 `arm-voidcheck delivers=1 child_r=8 result=8` ⇒ 类型相等 ✓）；
- loop fast-path 的三处 `return .rejected`（`7720/7721/7723` ✓ —— `loop_site == null` ⇒ 不适用 ✓，`loopSiteOf` 需 `.loop` ✓ 本例无 ✓）；
- 臂块之后的 `sites.len == 0 and arm_sites.len == 0 and …` 门 ✓（`arm_sites.len == 2` ✓）、我的 deferred straight-alloc 门 ✓（无日志 ✓）。

**头号嫌疑**（按排除法 ✓）：`if (main_body[main_body.len - 1] != survey.z_ret) return .rejected;`（约 `7641`）
—— 即 **live `main_body` 的最后一条不是用户尾 ret** ✗。AIR dump 显示 `%25 = ret_safe(%23)` 是最后一条 ✓，
但 dump 与 Sema 的 live body 可能不同 ✗（怀疑与 **§3 Task.entry / 尾部追加机制**有关 ✓）。

**下一步（一次构建即可定案 ✓）**：在 `7637–7655` 之间、以及 `main_body[last] != z_ret` 前后各插一条 tracer，打印：
`main_body.len`、`@intFromEnum(main_body[main_body.len-1])`、`@intFromEnum(survey.z_ret)`、以及 `ret_inst` 的 `@intFromEnum` ✓
（对照 `--verbose-air` 的 `worker` 表：`%25 = ret_safe(%23)` ✓）。命令：
```bash
cd /home/zfl9/zig-co
git checkout wip-load-tail-arm
# 插 tracer（edit work/zig-src/src/z_lower.zig）
./zig ast-check work/zig-src/src/z_lower.zig && ./work/build.sh        # ≈3.3 min
ZIG_CO_ZFLAGS="--debug-log z_lower" ZIG_CO_LOG_KEEP=1 ./work/run-bug.sh branch-promote-if-else
D=$(ls -td work/log/run-bug-* | head -1); grep -n "gate=\|load-tail\|main-body\|plant bail" $D/*.log | tail -12
```
若确认是"live body 末尾不是 `z_ret`" ⇒ 需要按 Task.entry/尾部追加的真实体尾**重新定义这道门**（例如改判"`z_ret` 出现在尾部区间且其后只有 dbg/追加尾" ✓，
或取"用户体"视图 ✓）——这属于**架构性判断** ✗，请在得出结论后先记录再动手 ✓。

---

## 6. D-1b 成功后的验收清单（照抄执行 ✓）

1. `git mv tests-bug/branch-promote-if-else.zig tests/branch-promote-if-else.zig`（转正 ✓）；
2. `./work/run-tests.sh` ⇒ 期望 **375/375** ✓；再 `ZIG_CO_ZFLAGS="-OReleaseFast" ./work/run-tests.sh` ⇒ 期望 **375/375** ✓；
3. `./work/run-reject.sh` ⇒ 期望 37/37 REJECT ✓ + 注解对账 `OK` ✓ + 守卫覆盖 `gaps=0` ✓；
4. `./work/run-bug.sh` ⇒ 期望 **75**（74 reject + 1 runfail ✓，crash=0 ✓）；
5. 文档四处：`README.md`（374→375、76→75 ✓）、`tests-bug/README.md`（status 76→75 ✓ + "Recently retired" 条目 ✓ + G3 计数 ✓）、
   `docs/zpass-open-issues.md`（§0.1 水位 + 增量块 ✓、§0.2 行 ✓、§0.3 ✓）、施工图 §5.5c 追加"已实施" ✓；
6. **清账 tracer** ✗：保留 `load-tail decline …` 与 `arm-site delivers=… slot=…` 两类（有长期诊断价值 ✓），
   删掉 `gate=…` 进度类（6 处 ✓）与 `arm-collect/arm-marker/arm-frame-ok/arm-member/arm-voidcheck/arms-terminated/cond-owner` 临时类 ✓；
7. `git commit --only <named paths>`（feat + docs 两条提交 ✓）⇒ `git push` ✓。

---

## 7. 其他待办（含依赖、阻塞与建议顺序）

| 项 | 规模 | 状态 / 依赖 | 建议 |
|---|---|---|---|
| **D-1c：switch 臂版**（`net-retry` / `zcall-switch-enum-payload`） | M | 与 D-1b 同族；switch 臂路（`ZSwitchArmSite` ✓）需同批准入+发射 ✓ | D-1b 收尾后立即做 ✓ |
| **切片②：裸顶层 `switch_br`** | S–M | **已搁置** ✗；根因 = `survey.z_ret = ret_inst orelse …`（`z_ret` 非可空 ✗，各臂都返回时顶层没有 ret ✓）；三方案 **A** 合成不可达尾 ret（S–M，推荐）/ **B** `z_ret` 可空（L）/ **C** 臂 continuation（XL） | 需拍板 ✓；A 的最小验证 = 只加"合成 dead 尾 ret" + 探针 ✓ |
| **item 18：命名空间扫描崩溃**（G6/D3 前置 ✗） | M–L | WIP 分支 `wip-drain-crash` / `wip-drain-bisect` ✓（**未验证** ✗）；另须修 `zEmitEndDrain` 的嵌套作用域 defer 漏项 ✓ | 继续二分 ✓（勿用宿主 zig ✓） |
| **item 23：`vector-shuffle-splat`** | M | walker 弃权是**安全网** ✓ ⇒ walker 与下行**必须同批** ✓（只放 walker = 静默错码 ✗） | 风险高，建议在在场时做 ✓ |
| **item 22：条件站非 void 子结果** | L | 方案 **C"先记账"** ✓；重启条件 = "臂形状认 straight 槽"四子项 ✓ | 保持 booked ✓ |
| **T2.5：`z_call` 方法语法放宽** | M | 侦察完成 ✓（item 26：两条路线 + 精确改动面 ✓），用户已裁定**延后** ✗ | 随时可重启 ✓ |
| **G1 mix 62 例** | XL | 需 **D1** 架构拍板 ✗（条件臂即段 / 多原语共存 ✓） | 单独开一段讨论 ✓ |
| **G5 2 例**（`zfn-loop-spawn-pool` / `nested-spawn-two-level`） | ? | 需 **D2** ✗ | — |
| **G6 1 例**（`cancel-defer-unwind`） | ? | 需 **D3**；被 item 18 阻塞 ✗ | — |
| **`labeled-block-break-zcall`** | ? | 需"跨挂起块值物化" ✓，并入 D 家族 ✓（施工图 §5.6 ✓） | — |
| **D 本体**（臂/循环/switch continuation 一般化 ✓） | XL | D-1a/D-1b 是它的最小切片 ✓ | 逐步推进 ✓ |
| **A 剩余 7 例**（施工图 §5.7 ✓） | — | 全部 D 家族 ✓（`net-retry`、`opt-if-capture-orelse`、`multi-task-loop-zcall`、`control-while-opt-iter`、`zcall-switch-enum-payload`、`control-loop-continue-label`、`taggedunion-local-cross` ✓） | 随 D 推进 ✓ |

---

## 8. 环境、纪律与清账提醒

- **执行纪律**（已入库 `27bfe513` ✓）：一次 bash 只做一种任务（`build` / `run-*` / `ast-check` / `git` / 文件操作不得串联或并联 ✓）；
  判成败**只认脚本自身摘要** ✓（禁把输出管进 `tail/grep/head` 当结论 ✓）；运行类动作阻塞执行、禁后台 + sleep ✓；不手造 zig 命令行 ✓；不手传 `-j` ✓。
- **构建/测试**：`./work/build.sh`（≈3.3 min ✓）、`./work/run-tests.sh` / `run-reject.sh` / `run-bug.sh` / `run-probe.sh [kw]` ✓、
  `ZIG_CO_ZFLAGS="-OReleaseFast"`（双模式 ✓）/ `--debug-log z_lower` ✓ / `--verbose-air` ✓、`ZIG_CO_LOG_KEEP=1` ✓；
  日志 `work/log/run-<suite>-<stamp>/`（**同名目录会被下次运行覆盖** ✗）；
  **源码改动必须双模式全量** ✓；只跑 kw 过滤适用于诊断 ✓。
- **磁盘二进制 = WIP 版本** ✗（`build/stage3/bin/zig` 由 `wip-load-tail-arm` 源码构建 ✓）⇒ 定性后必须重建 ✓。
- **工作区**：干净 ✓（无未提交改动 ✓）；所有改动都在分支上 ✓，全部分支已推 ✓。
- **文档坐标**：施工图 = `docs/discussions/2026-09-13-container-admission-frontier.md`（§5.5b D-1a 已实施 ✓ / **§5.5c D-1b WIP** ✗ /
  §5.6 T3 残余 / §5.7 A 清单 / §5.8 早返回容器族 ✓）；账本 = `docs/zpass-open-issues.md`（§0.1 水位 / §0.2 分档 / §0.3 其它 suite / §5.0 待裁定总表 ✓）。
