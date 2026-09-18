# 2026-09-18 夜间状态与待办（压缩前存档 ✓）

> 用途：**上下文压缩前的状态快照** ✓ —— 让压缩后（或换机后 ✓）不依赖聊天记录即可接续 ✓。
> 机器：家 `/home/zfl9/zig-co` ⇄ 公司 `/root/zig-co`（同一 `github.com:zfl9/zig-co` ✓）。

---

## 1. 状态快照 ✓

* **分支**：`master = ed3f5221` ✓（已推送 ✓；`git status -sb` 只剩分支行 ✓ ⇒ **工作区 CLEAN** ✓）。
* **二进制**：指纹 `f95aa2de…` ✓（`./work/build.sh` 无参数 = 增量 auto ✓，2026-09-18 20:31 ✓）
  —— 与当前源码**一致** ✓（最后一次源码改动是注释 ✓，其后重建 ✓ 并用 `shuffle` 子集验证过 ✓）。
* **水线** ✓（口径 = **上一轮全量 + 本轮子集** ✓）：
  * `tests/` **484/484** Debug ✓（全量，@ `74f73625` ✓）；当前树的 +1 注释改动 ⇒ `shuffle` 子集 **3/3** ✓；
  * ReleaseFast：上次全量 **483/483** ✓（@ `b726dcee` ✓）+ 新钉子集 **3/3** ✓；
  * `tests-reject/` **42/42** ✓ + `matched=43 mismatch=0` ✓ + `gaps=0` ✓ + `audit 0 findings (56 impure scopes)` ✓ + Data/FieldEnum 锁步 ✓（@ `74f73625` ✓）；
  * 形状矩阵 **156/156** ✓；`tests-bug/` / `tests-probe/` 双空 ✓。

## 2. 本会话（09-18 夜，家里机器）的提交链 ✓

| commit | 内容 |
|---|---|
| `b726dcee` | **帧字节分解**诊断 + 新工具 `work/tools/frame-bytes-census.py` ✓；**"参数按需"构造性反证** ✓；**`no_segment` 结项** ✓ |
| `c34d4c26` | **成本账与 ROI**（Task 头逐字段 ✓ / 帧逐组 ✓）+ 关闭两项待办 + 更正 A3 行 ✓ |
| `af6d6d1a` | **const-bound `@shuffle` 探针 PASS** ⇒ 该"边界"作废 ✗ ⇒ 转正新钉 `tests/shuffle-const-bound.zig` ✓；纪律补严 ✓ |
| `74f73625` | **`carriers` 死码清理** ✓（净 −58 行 ✓）+ 帧布局顺序注释 ✓ |
| `ed3f5221` | 注释措辞修正（`+1/+2/+3` 已随 carriers 删除 ✗）✓ |
| *（本文档）* | 状态与待办存证 ✓ |

> 更早的 29 个提交（`9602195e..63519e02`）是**公司机**的成果 ✓，见
> `docs/sessions/2026-09-18-handoff-evening.md` ✓ 与 `docs/sessions/2026-09-18-*.md` ✓。

## 3. 本会话产出的**结论**（可直接引用 ✓）

1. **帧字节账** ✓（859 帧 / 480 例 ✓）：均值 **17.3 字节** ✓；分组占比
   `locals 30.1% / pc 24.3% / child 20.6% / params 18.1% / spills 6.8%` ✓；padding 0.9 B ✓。
   **Task 头 = 24 字节** ✓（声明序 `userdata` / `entry` / `frame_off`:u32 / `alloc_size`:u32 / `state` / `canceling` ✓；
   ⚠️ **声明序 ≠ 偏移** ✗：auto layout 按对齐重排 ✓（实测 `entry`@0 ✓、`userdata` 与 `state` 同 @16 ✓）；
   无任何隐式 offset 依赖 ✓（全按声明索引 ✓），危险只在**索引漂移** ✗）。
   ⇒ **剩余可动 ≈ 1.9 B/任务** ✗（只在保险 B 误判那一项 ✓）⇒ **建议帧最小化收尾** ✓
   （全文：`docs/sessions/2026-09-18-task-frame-layout-and-roi.md` ✓）。
2. **参数槽结构性不可省** ✓（用户裁定 ✓）：caller 不知道 callee 内部是否跨挂起使用参数 ✓ ⇒
   必须交出全部参数 ✓；实现侧 = 站点按硬编码 `1 + arg_pos` 往**调用者帧内的子帧区**写 ✓、callee 同址读 ✓、
   ABI 刻意丢 user args ✓ ⇒ 删槽 = 静默错值 ✗ ⇒ **该项关闭** ✓。
3. **`no_segment` 25 例已结项** ✓：实测全部 `side=user tag=store member=0` ✓ ⇒ 触发者是 **pass 自造的替身 store** ✓
   （不属任何受查体 ✓）⇒ **非走查覆盖缺口** ✓，且这类 store 本就是跨挂起停放 ✓ ⇒ 保守提升正确 ✓。
4. **`@shuffle`/`@splat` 跨挂起无剩余边界** ✓：const 绑定形状**探针 PASS（40 ✓）** ⇒ 旧"扫描期无法推断类型"
   说法作废 ✗（`Air.typeOfIndex` 对 `shuffle_one`/`shuffle_two` 直接回答 `ty_pl.ty` ✓，`Air.zig:1700-1701` ✓）；
   已转正 `tests/shuffle-const-bound.zig` ✓。
5. **帧布局顺序** ✓：`pc` 必须字段 0 ✓、`params` 必须 `1..n` ✓（**站点按位置算术寻址** ✓）；
   其余组（`locals` / `spills` / `child`）**靠记录索引访问 ⇒ 顺序自由** ✓ ⇒ 现行顺序 `{pc, params, locals, spills, child}` ✓
   （2026-09-18 夜按用户裁定调整 ✓；此前 `{pc, params, vars, child, spill-like}` ✗）。**已写进代码注释** ✓
   （`FrameLayout` doc ✓）⇒ 想要“看起来舒服” ✓，正解是注释 + 用词统一 ✓。
6. **两组槽的区别** ✓：`locals` = **程序可见存储** ✓（不可留栈的局部 ✓ + 每个站点的子结果槽 `child_r_ty` ✓ +
   每个 `@yield` 的结果槽 ✓），经**指针**存取 ✓、可多次写 ✓、地址可逃逸 ✓；
   `spills` = **pass 为跨挂起值合成的 parking** ✓（SSA 式 ✓：定义后 `def_store` 一次写 ✓、续点 `use_loads` 读 ✓），
   用户代码不可寻址 ✓、**按定义必在帧内** ✓（无提升判据 ✓）。
   **区分是组织性的** ✓（生产者/阶段不同 ✓、规则不同 ✓、度量故事不同 ✓），**非硬性技术必需** ✓。
   *命名* ✓：曾用 `vars` / `spill-like` ✗ ⇒ 统一为 `locals` / `spills` ✓（与 spec 帧字段名 ✓、架构档 ✓ 一致）；
   spec 里的 `promotes` 是**提升规则的概念名** ✗ 不是组名 ✓ ⇒ 保留 ✓。

## 4. 已定 / 待拍板

**已定 ✓（本轮裁定 ✓）**：

* 保险 B ⇒ **① 保留宽版** ✓（构造上安全 ✓；代价 ≈1.9 B/任务 ✓）；
* C3 投递唯一化 ⇒ **排到 C1 最后** ✓（先测 metrics ✓）；
* 帧最小化 ⇒ **收尾** ✓（已完成 ✓，见 `2026-09-18-frame-minimization-closeout.md` ✓）；
* Task 头字段 `meta` ⇒ **`userdata`** ✓（已落地 ✓，含字段序与预算钉子 ✓）；
* 源语声明钩子 `ztask_meta` ⇒ **`ztask_traits`** ✓（**已裁定、未实施** ✓；要点见台账新条 ✓）。
* 模式频率 ⇒ **日常只 Debug** ✓、**ReleaseFast 只在里程碑** ✓（用户 2026-09-18 重申 ✓：动 AIR/对齐/ABI/版式
  **不再逐次双模式** ✓；例外 = 触碰悬垂/生命周期/UB 类危险 ✗）；已写入 `docs/conventions.md` §1 ✓。
* （更早已关闭 ✓：参数按需 ✓、A3 ✓、B1/B2/B3/B4 ✓、item 23 ✓、C2 ✓）

**待你拍板 ✗（仅剩）**：无 ✓ —— 余下全是实施项 ✓（见 §5 ✓）。

## 5. 可自主推进的待办（建议顺序 ✓）

1. ✅ **已完成（2026-09-18 深夜 ✓）**：pass 按字段名解析 Task 字段 ✓ —— 见 `docs/zpass-open-issues.md` 末条 ✓
   （`TaskHead.resolve` ✓、形状检查 ✓、变体序证明 ✓、`_2/_3` 字面量退役 ✓、钉子实测触发 ✓、两侧注释 ✓）。
2. ✅ **已完成（2026-09-18 深夜 ✓）**：`ztask_meta` → `ztask_traits` 全仓改名 ✓ —— `tests/`+`tests-reject/`
   **499 文件** ✓ + `ztask.zig` ✓ + `Sema.zig`（关键字字符串 ✓）+ **两个工具** ✓（`gen-shape-matrix.py` 模板 ✗ 不改会让
   矩阵全废 ✓、`check-spawn-meta.py` ✓）+ 现行档 ✓；历史档留旧名 ✗（详见台账同名条 ✓）。
3. ✅ **已完成（2026-09-18 深夜 ✓）**：ABI 视图收敛（方案 2 ✓）—— `Type.actorAbiHiddenStart` ✓ 收编 `llvm.zig`
   三处 ✗ + 删死别名 ✓（× 见台账同名条 ✓）。下面为原始方案记录 ✓：
   （`:2632 z_start` ✓、`:12948 z_skip` ✓、`:9808-9818 is_user_arg+undef` ✓、`:1540-1547 z_total_args` ✓）；
   **不碰 `FuncType.param_types`** ✗（与泛型实例身份共用字段 ✓）。低风险 ✓、收益 = 删补丁 ✓。
4. ✅ **已完成（2026-09-19 凌晨 ✓）**：`log.debug` 逐条甄别 ⇒ 结论写进 `docs/zpass-policy.md`（新增“Diagnostics”一节 ✓）：
   保留集 = 按站点 decline 标签 ✓ + census 输入行（帧字节 ✓/demote ✓/no_segment ✓/promotion ✓）+ `zassert*` ✓
   + 条件行 ✓ + 进度界行 ✓；**删行集合 = 临时探针** ✓（既有纪律 ✓）。
5. `dead-decl-scan.py` 改可达性 ✓ —— **结论：不做** ✗（收益有限 ✓，设计已入台账 ✓）。
6. **切片 ②**（`tests/taggedunion-local-cross.zig` ✗）需 A/B/C 拍板 ✗（前置 = `7405`"survey 必须有顶层 ret" ✓）。
7. ✅ **已完成（2026-09-19 凌晨 ✓）**：F2 ✓、F5 ✓、F② ✓ 均**已闭环/已实测** ✓；`Zir.Inst.Tag` 缓存键项**改向** ✓（不改 `Header` ✗，
   理由与建议入台账 ✓）。
8. **收尾口径** ✓：如需 ⇒ 同步 `docs/zpass-final.md` 第 4 章与路线图 C1 行 ✓。
9. ✅ **已完成（2026-09-19 凌晨 ✓）**：术语表锚点清理 ✓（工具 + 清表 + 升格为门 ✓，`stale=0` ✓）；
   下一步只剩**真问题**：`Zir.Inst.Tag` 纯成员增量即崩 ✗（待复现/定性 ✓）。

**出厂对账 ✓（2026-09-19 凌晨 ✓）**：完整版见 `docs/zpass-roadmap.md` §17 ✓（离出厂粗估 **2–4 个工作日** ✓）。
要点 ✓：① 功能面 A 组全闭 ✓、`tests-bug/` 空 ✓、矩阵 156/156 ✓、decline 0 ✓ ⇒ **无已知功能缺口** ✓；
② **切片 ② 无需拍板** ✓（`taggedunion-local-cross` 已 PASS ✓，旧说作废 ✗）；③ 剩四类 = 真问题（ZIR tag 崩 ✗，须归属 ✓）
+ B2 ✓ + C3 ✓（两者非阻塞 ✓）+ 文档/出厂口径 ✗（用户向限制指南缺失 ✗、出厂动作口径需你定 ✗）；
④ **最大证据缺口** = “零拒绝”仅为语料测得 ⇒ 建议出厂前 **dogfood** 一次（真实并发小程序用 z 重写 ✓）。

## 6. 本会话踩到/确认的坑 ✓（都值得记住 ✓）

* **陈旧的"否定式注释"会骗人** ✗⇒✓：`@shuffle` 那条"const 绑定无法推断类型" ✓、`carriers` 那三处布局注释 ✓、
  `ztask.zig` 的 `@sizeOf(@Task()) + frame_size` ✓、`+1/+2/+3` ✓ —— **一律先实测/读码再引用** ✓。
* **纪律两次违反（自警 ✓）**：① 单用例改动跑了全量（8 分钟 ✗）⇒ 已在 `docs/conventions.md` 就地补严 ✓
  （"全量的唯一正当理由 = 编译器源码改动收口 / 里程碑 ✓；报数口径 = 上一轮全量 + 本轮子集 ✓"）；
  ② 一次 bash 里串联多个任务 ✗（早前 ✓）。
* **`edit` 工具是整调用原子** ✓：任一 `oldText` 不匹配 ⇒ **一条都不落** ✓（无半成品 ✓）；锚点必须用**读出来的原文** ✓
  （凭记忆写标题/文件名易错 ✗）。
* **普查/度量工具** ✓：`frame-bytes-census.py` 默认取最新 `run-tests-*` ✓；**没开 `--debug-log z_lower` 的轮次会正确报错** ✓
  （不是静默给 0 ✓）。

## 7. 恢复清单（压缩/换机后第一步 ✓）

```bash
git fetch --prune && git status -sb            # 期望：master...origin/master，无脏文件
./zig version                                  # 期望指纹 f95aa2de…（不一致 ⇒ 下面重建）
./work/build.sh                                # 唯一的构建入口（无参数 = 增量 auto ✓）
```

* **三条禁忌** ✗：**别拿指纹跨机对账** ✓（权威判据是 stale 守卫 ✓）；**单用例改动别跑全量** ✗；
  **别引用没实测过的注释** ✗。
* 常用：`./work/run-tests.sh [kw]` ✓、`./work/run-reject.sh [kw]` ✓、`./work/run-gen.sh` ✓、
  `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh [kw]` ✓、
  `python3 work/tools/frame-bytes-census.py` ✓。
