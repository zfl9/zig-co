# raw-word 兜底退役：交接（步骤① 已落地 ✓，步骤② 被实验阻断 ✗）

> 2026-09-20 夜 ✓｜接 `docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` ✓
> **一句话**：步骤①（槽位由类型反射推导 ✓）已落地并三轴 Δ0 验证 ✓；
> 步骤②（删兜底 ✗）被**判别性实验阻断** ✗ —— 实验证明兜底**并非纯成本** ✗：
> 它以**一个巧合**托住了 `net-poll-multi` 的 `alloc=6` ✓，删掉后该用例**运行期错值** ✗。
> ⇒ 先修**真缺陷**（一个"该进帧却没有任何真规则拦住"的局部 ✓），再谈退役 ✓。

## 1. 现场（回家接续用 ✓）

* 仓库 `/root/zig-co` ✓；`HEAD = 58b3a991` ✓（本轮**尚未提交** ✓；在途改动 = `work/zig-src/src/z_lower.zig` 的步骤① ✓ + 文档 ✓）。
* 编译产物指纹 ✓：**步骤①树 = `0.15.2+ztask.a18b7048e86226f8273503a3092196e6758b7895f236b92ff1df2d6de7e80788`** ✓。
  参考 ✓：钳位版（步骤①之前）= `0.15.2+ztask.9504e17c…` ✓；步骤②版 = `b5b275db…` ✓（**带回归** ✗ 勿用 ✓）；诊断版 = `19abc39e…` ✓。
  指纹不可跨机对账 ✗。
* **本机水线（步骤①树 ✓ 全部现跑过 ✓）**：
  * tests **498/498** ✓（`work/log/run-tests-0920-175002` ✓）
  * 单测 **58/58** ✓（`work/log/run-unit-0920-182202.log` ✓）
  * reject **49/49 + 七关** ✓（`work/log/run-reject-0920-182446` ✓；`guards=31 covered=26 gaps=0` ✓、
    `0 findings (56 impure scopes)` ✓、`Data/FieldEnum in lockstep (25 fields, 25 members)` ✓、
    `anchors=77 searched=5 stale=0` ✓）
  * 矩阵 **156/156** ✓（`work/log/run-gen-0920-175557` ✓）
  * metrics **Δ0** ✓（`8072 / 14109 / 4201` ✓、`max 112` ✓）
  * 普查 **Δ0** ✓（降级 **366** ✓、locals **387** ✓、留栈 **21** ✓；理由
    `later_segment 152 · backstop 115 · use_shape 70 · no_segment 27 · station_arg 2` ✓）
* 缓存/日志 ✓：同编译器下 `ZIG_CO_ZFLAGS="--debug-log z_lower"` 跑**仍产出**日志 ✓（见 `run-tests-0920-175847` ✓）；
  单用例秒级 ✓：`ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh <keyword>` ✓。
* `--verbose-air` 与 `--debug-log` **同用互相吞输出** ✗ ⇒ 二选一 ✓。

## 2. 本轮已落地（步骤① ✓，Δ0）

* 内容 ✓：新增 `RefWalker.memberOperands` —— 按**声明的 `Data` 成员**反射枚举其中所有 `Air.Inst.Ref` 字段 ✓；
  各 tag arm 改为"声明成员"而非手写字段列举 ✓。`ty_op` 会多访一个 `ty`（类型 ⇒ `toIndex()` 为 null ⇒ 无副作用 ✓）。
* 逐项等价性 ✓（改前已核）：`un_op` ✓、`bin_op{lhs,rhs}` ✓、`ty_op{operand}` ✓、`br{operand}`（`block_inst: Index` 不入选 ✓）、
  `pl_op{operand}` ✓、`atomic_load{ptr}` ✓、`prefetch{ptr}` ✓、`reduce{operand}` ✓、
  `vector_store_elem{vector_ptr}` ✓；
  `arg`/`repeat`/`ty_nav`/`dbg_stmt`/`inferred_alloc*` 成员**无操作数字段** ✓（类型/Index/u32 ✓）⇒ 仍是"无引用" ✓。
* 证据 = **三轴 Δ0** ✓：498 用例 ✓ / 矩阵 metrics 逐值相同 ✓ / 普查逐项相同 ✓。
* 价值 ✓（独立于退役 ✓）：槽位不再人工维护 ✓ ⇒ "漏槽"这一类**由反射排除** ✓；退役的前提因此更牢 ✓。
* 代码锚点 ✓：`memberOperands`（在 `fn extra(` 之前 ✓）、Part 15 头注释 ✓、`visit` 的各 arm ✓。

## 3. 关键实证：判别性实验**推翻**上一轮结论 ✗

* 实验 ✓：删掉字节扫描 + 钳位 + `backstop` 理由（指纹 `b5b275db…` ✓）⇒ 跑 498 例 ⇒ **`net-poll-multi` runfail** ✗。
* 失败点 ✓：`tests/net-poll-multi.zig:88` —— `t0.state.done != 22` ✗（期望 22 = (1+10)*2 ✓）。
* 定位 ✓（临时诊断 `promoted: alloc={d}` ✓）：**`alloc=6` 被错误留栈** ✗（`promotion: locals=3 stack_resident=1` ✓）。
* 它以前为何"看起来没事" ✗：旧 run 的普查里，该局部唯一拦截是
  `flat cfg alloc backstop: user=24 tag=dbg_stmt offset=0` ✓ —— `dbg_stmt` 载荷是**调试行号** ✗，不可能持有引用 ✓
  ⇒ **纯巧合** ✓。而按编码，字节扫描**永不可能**命中真引用 ✗（`Air.Inst.Ref` 指令引用带 bit31 ✓，针是裸下标 ✗）
  ⇒ 所以"它从未救过任何东西" ✗ **是错的** ✓：它**以巧合**托住了一个**本该被真规则拦住**的局部 ✓
  ⇒ 也说明"普查没发现 walker 缺口" ✗ 并不能推出"walker 无缺口" ✗（扫描看不见真引用 ⇒ 缺口对它**恒定不可见** ✗）。
* 诊断细节 ✓（`work/log/run-tests-0920-182050/t_net-poll-multi.c.log` ✓）：`alloc=6` 的扫描中
  **没有任何规则触发** ✓（无 `later_segment` ✓ 无 `use_shape` ✓），
  且 walker 报 `!found` 的 75 条里包含 `load`/`store_safe`/`add_safe`/`mul_safe`/`br`/`call`/`block` 等 ✓
  —— 其中多数是**别的局部**的访问 ✓（函数有 3 个局部 ✓），因此**无法据此判定**漏的是槽还是规则 ✗。

## 4. 下一步（回家首选 ✓，顺序不可颠倒 ✗）

1. **加"诊断用 typed 检查"** ✓（只 `log` ✓ 不参与决策 ✓ 行为中立 ✓）：
   针 = `Air.Inst.Ref.toRef(index)` ✓（`Air.zig:1000` ✓，权威构造点 ✓，形如 `0x80000000 | idx` ✓）；
   对每条指令 `data` 的**两个对齐 4 字节字**逐字比对 ✓ ⇒ 命中 ⟺ 真存在一条指向该局部的指令引用 ✓（**零巧合税** ✓）。
   挂在 `flatCfgAllocStaysOnStack` 的 `!refs.found` 分支里 ✓，命中即打
   `flat cfg alloc missed ref: user=… tag=… word=…` ✓ ⇒ **直接点名 walker 漏掉的指令** ✓。
   * 点名成功 ⇒ 修 walker 的**成员声明/槽位** ✓，并给它加钉子 ✓。
   * 点名失败 ⇒ 漏的是**规则**（判据不完备 ✓）⇒ 转 2 ✓。
2. **给 `alloc=6` 打用户画像** ✓：逐个 user 打印 `tag` ✓、`order_walk.seg_of.get(user)` ✓、`isBodyMember` ✓、
   `flatCfgAllocUseIsPlainAccess` 结果 ✓ ⇒ 找出"跨段或非纯访问却未被判"的那条 ✓。
   可参考方向（**仅假设，勿当结论** ✗）：地址经**另一个局部**发布后再读回 ✓（判据头注释点名的那类 ✓）、
   `switch_br` 的 **bodies 表** ✓（`visit` 只访 `pl_op.operand` ✓）、`block`/`repeat` 的控制流路径 ✓、
   `inferred_alloc` 家族 ✓、`air_extra` 中未被任何 arm 读到的槽 ✓。
3. 修完 ✓：`net-poll-multi` 复绿 ✓ + **加钉子**（把该形状固化成 `tests/` 用例 ✓）+ 全量水线 ✓ +
   普查（除 `backstop` 归零外 ✓，**必须核对"该局部现由哪条真规则拦住"** ✓）。
4. **然后**才重提步骤②（退役 ✓）；原批准的**可选项**保留 ✓：use-index 提速 ✓、debug 构建 typed 交叉断言 ✓
   —— 本轮证明后者**有真实价值** ✓（它能分辨"漏槽 vs 漏规则" ✓，而字节扫描**不能** ✗）。
5. 收尾 ✓：更新 `docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` 的 §4/§6 与 §3 残余风险（改为"实测已确认" ✓）。

## 5. 配方（可复制 ✓）

* 临时诊断补丁 ✓（**行为中立 ✓；测完必须回退 + 重建 + 指纹比对** ✓）：
  * 在 `flatCfgAllocStaysOnStack` 末尾 `return true;` 之前插
    `log.debug("flat cfg alloc promoted: alloc={d}", .{@intFromEnum(alloc_inst)});` ✓。
  * 把 `if (!refs.found) continue;` 换成打 `no ref: user={d} tag={s}` 的版本 ✓
    —— ⚠ 全库有**两处**同名单行 ✗ ⇒ 锚点必须带上后一行 `const user_seg = order_walk.seg_of.get(user) orelse {` ✓。
* 单用例 + 日志 ✓、指标口径 ✓、`reason=` 只报**第一条规则** ✓（`backstop` 计数 ≠ 可回收局部数 ✓）。
* 纪律 ✓：一次 bash 一件事 ✓；诊断只加 `log.debug` ✓；故障注入/诊断用完回退并重建 ✓，指纹比对确认 ✓。

## 6. 本轮同步更新的文档/工具

* `docs/sessions/2026-09-18-c1-alloc-census.md` **§9** ✓（实验真结果 + 对 §8 结论的**更正** ✓）
* `docs/sessions/2026-09-20-refwalker-slot-derivation-plan.md` ✓（步骤② 标阻断 + 新顺序 ✓）
* `docs/zpass-roadmap.md` **§17.13** ✓、`docs/zpass-open-issues.md` ✓
* 兜底与钳位代码**保持原样** ✓（本轮不删 ✓）；`work/tools/census-demote-behind.py` 仍有效 ✓。

## 7. 诚实边界

* 本轮**没有**证明判据完备 ✗；恰恰相反 ✓：`net-poll-multi` 是一个**反例** ✓。
* 步骤① 的价值**独立**于退役 ✓（槽位不再人工维护 ✓、Δ0 ✓）⇒ 保持落地 ✓。
* 退役的前提因此从"结构上不可能命中 + 纯成本"✗ 改为**"先让真规则覆盖 `alloc=6` 那类形状"** ✓。
