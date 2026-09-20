# RefWalker 槽位推导方案（backstop 退役）

> 状态：**已获批准，待实施** ✓（2026-09-20 用户拍板 ✓）。
> 目标口径：**正确 & 干净** ✓ —— 不用“更好的启发式” ✗，而是**消灭“猜布局”这件事本身** ✓。
> 批准范围 ✓：§4 步骤 ①–⑤ 全部实施 ✓，**含 ④ 两个可选项（use-index ✓ + debug 交叉断言 ✓）** ✓；
> **不做**生产用“第二意见”兜底 ✗；**接受 metrics 基线重记** ✓（Debug 帧变小 = 收益 ✓）。
> **2026-09-20 夜更新** ✓：**步骤① 已落地** ✓（三轴 Δ0 ✓）；**步骤② 被判别性实验阻断** ✗ ——
> 删扫描后 `net-poll-multi` 运行期错值 ✓（`alloc=6` 被错误留栈 ✓，旧拦它的只是 `dbg_stmt` 行号**巧合** ✓）
> ⇒ 详见交接档 `docs/sessions/2026-09-20-backstop-retirement-handoff.md` ✓。

## 0. 一句话

pass 需要的从来不是"扫字节"✗，而是"**逐 tag 的槽位表**" ✓；而已有设施足以让这张表**由类型推导** ✓
（`tag → Data 成员` 声明 + 成员字段反射 ✓）⇒ `RefWalker` 的槽位知识不再人工维护 ✓，
raw-word 扫描（连同它的钳位 ✓）整体**退役** ✓。

## 1. 证据链（本次调研结论 ✓，均为源码事实 ✓）

| # | 事实 | 锚点 |
|---|---|---|
| E1 | `Air.Inst.Ref` 里**指令引用带 bit31** ✓（`.ref = 1<<31 \| low_index` ✓），`.target` 才是裸下标 ✓ | `Air.zig:995-1008`（`toRef` / `fromTargetIndex` / `toTargetIndex` ✓） |
| E2 | 解码同理 ✓：`toIndexAllowNone` 用 `>> 31` 判 ✓ | `Air.zig:1178-1186` ✓ |
| E3 | visitor 在**下标空间**比较 ✓（先 `toIndex()` 解码 ✓ 再 `== target` ✓） | `z_lower.zig:1408-1410` `slot()` ✓ |
| E4 | 字节扫描的"针"是**裸下标** ✓ | `@intFromEnum(alloc_inst)`（原 `flatCfgDataMentionsInst` ✓） |
| E5 | ⇒ **真引用永不可能被它命中** ✗（存的是 `0x80000000\|idx` ✗ ≠ `idx` ✓） | E1+E3+E4 ✓ |
| E6 | `Air.Inst.Data` 非安全构建 `@sizeOf == 8` ✓，安全构建**追加隐藏 tag** ✓ | `Air.zig:1286-1293` ✓ |
| E7 | 槽位知识是**手写**的 ✗：`RefWalker.visit` ≈38 分支 + `else => ok=false` 兜底 ✓ | `z_lower.zig:1368` 起（Part 15 ✓）、兜底 ≈`:1493/:1763` ✓ |
| E8 | 上文（普查 §8 ✓）：214 条 `backstop` 标签里 185 条另有真规则 ✓，余 29 条**逐条核为巧合** ✓（行号/计数/类型下标/错位/越界字节 ✓） | `docs/sessions/2026-09-18-c1-alloc-census.md` §8 ✓ |

⇒ 现状三条缺陷 ✓：**巧合税** ✓（非引用字段被当引用 ✓）、**UB 读** ✓（读 `data` 未使用/填充字节 ✓）、**无效保险** ✗（E5 ✓）。
另：普查里 `visitor` 这一 reason 计数为 **0** ✓ ⇒ 语料中出现过的 tag **全部**已被显式分类 ✓。

## 2. 目标架构（单一事实来源 ✓）

1. **每个 tag 只声明它用哪个 `Data` 成员** ✓（一个 `enum` 名 ✓）—— 这是唯一保留的人工知识 ✓，且写成**穷尽 `switch`（无 `else`）** ✓
   ⇒ 上游一旦新增 tag = **编译期报错** ✓（强制表态 ✓，同 `Data`/`FieldEnum` 既有的锁步纪律 ✓）。
2. **槽位由反射枚举** ✓：对声明的成员，取所有类型为 `Air.Inst.Ref`（`toIndexAllowNone` 解码后比对 ✓）
   或 `Air.Inst.Index`（按 `.target` 比对 ✓）的字段 ✓ ⇒ **"漏槽"这一类 bug 从"靠人"变成"靠类型"** ✓。
   * 必然副作用 ✓：`ty_op.ty` / `ty_pl.ty` / `arg.ty` 这类**类型引用**解码为 `null` ✓ ⇒ 不被误判 ✓（这正是当年 `arg.ty` 巧合的来源 ✓）；
   * `ty_pl.payload` / `pl_op.payload` / `dbg_stmt.line/column` 等**非引用字段**根本不进枚举 ✓ ⇒ 巧合税归零 ✓。
3. **只读声明过的字段** ✓（不再 `std.mem.asBytes(data)` ✗）⇒ **UB 读消失** ✓、**帧布局与构建模式无关** ✓（E6 的分叉一并消失 ✓）。
4. `air_extra` 路径**保持结构化读取** ✓（`Air.Block` / `Air.Call` 等**是有类型载荷** ✓，本就不是猜 ✓），但同样要求**穷尽覆盖** ✓。
5. **raw-word 扫描与钳位整体删除** ✓：`flatCfgDataMentionsInst` ✗、`air_data_payload_bytes` + 其 `comptime` 检查 ✗ 一并去掉 ✓
   —— 保险改由**架构**提供 ✓，而不是由启发式提供 ✗。

## 3. 残余风险（如实写明 ✓）

* **唯一保留的人工知识 = `tag → Data 成员`** ✓。它写错时的两类后果 ✓：
  * 读到别的成员 ⇒ 多半**误命中**（无害 ✓ 只多花帧字节 ✓）；
  * **漏掉真槽** ✗ ⇒ 错误留栈 ⇒ **静默错值** ✗（唯一危险类 ✗）。
* 结构性防护 ✓（可选 ✓，见 §4-①）：debug 构建下用**第二意见**断言 ✓ ——
  拿**精确编码**（`Air.Inst.Ref.toRef(idx)` ✓，E1 的权威构造点 ✓）与 `data` 的两个**对齐 4 字节字**比较 ✓，
  不一致即 `std.debug.panic` ✓（**响亮** ✓、不参与生产决策 ✓ ⇒ 无巧合税 ✓）。
* `air_extra` 的漏项**今天同样看不见** ✓（raw-word 扫描只看 `data` ✓）⇒ 本方案**不是回退** ✓，是**净增** ✓。

## 4. 步骤（每步独立可验 ✓）

1. **① 槽位推导（核心 ✓，改的是"怎么列举" ✓ 不是"怎么用" ✓）**：`RefWalker.visit` 改成
   `tag → Data 成员` 声明 + 反射枚举槽位 ✓；`find`/`replace`/`verify` 三种 ctx 语义不变 ✓。
   验收 ✓：水线全绿 ✓、普查 `visitor` reason 仍 0 ✓、**帧字节应下降** ✓（巧合税消失 ✓）。
2. **② 删除 raw-word 扫描 + 钳位** ☠ **2026-09-20 夜实测：被阻断** ✗ ——
   删扫描后 `net-poll-multi` **运行期错值** ✗（`t0.state.done != 22` ✓）：`alloc=6` 被错误留栈 ✓，
   而它以前唯一的拦阻是 `flat cfg alloc backstop: user=24 tag=dbg_stmt offset=0` ✓ = 调试行号**巧合** ✓。
   ⇒ **顺序必须反过来** ✓：先用 **diagnostic typed 检查**（`Air.Inst.Ref.toRef(idx)` 精确编码比对 ✓）
   找出“漏掉的引用/漏掉的规则” ✓ ⇒ 补真规则 + 加钉子 ✓ ⇒ **然后**才删扫描 ✓（交接档 §4 ✓）。
   原步骤内容（仍待执行 ✓）：`demote also` 诊断保留 ✓；日志行的 `backstop` 之名随之退场 ✓。验收 ✓：`backstop` 桶 **= 0** ✓。
3. **③ 重跑普查 + metrics** ✓ 并**重记基线** ✓（**预期 metrics 变小** ✓ —— 那批局部回留栈 ✓；
   与钳位那次不同 ✓，那次矩阵没变 ✓）。台账写清 Δ ✓。
4. **④ 已批准实施 ✓**：每函数建一次 **use-index**（把 O(局部×指令) 降为 O(指令) ✓，顺带提速 ✓）；
   **debug 交叉断言** ✓（§3 ✓：拿精确编码比 `data` 两个对齐字 ✓，不一致即 `std.debug.panic` ✓）。
   **不做**“生产用第二意见” ✗ —— 那又回到启发式 ✗（用户已拍板 ✓）。
5. **⑤ 文档** ✓：§2 的"帧布局只由语义决定"若要写进 spec ⇒ **先提案后改** ✓；guide/台账/路线图同步 ✓。

## 5. 验收清单（实施时照抄 ✓）

```
./work/build.sh                                  # 编译器源码改动后必建
./work/run-tests.sh                              # 期望 498/498（当前水位）
./work/run-unit.sh                               # 期望 58/58
./work/run-reject.sh                             # 期望 49/49 + 七关（gaps=0 / 0 findings / 锁步）
./work/run-gen.sh                                # 期望 156/156
python3 work/tools/gen-shape-matrix.py metrics   # 期望 Δ 变小（需重记）
ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh
python3 work/tools/census-demote-behind.py work/log/run-tests-<stamp>   # 期望 backstop 桶 = 0（**已达成 ✓**：兜底退役后桶 = 0 ✓，仪器随之 `git rm` ✓，见 `docs/sessions/2026-09-20-loop-carried-liveness-landing.md` §5 ✓）
```

纪律 ✓：一次 bash 一件事 ✓、不带 `|tail` 过滤 ✓、故障注入用完**回退 + 重建** ✓、落地树必重建 + 复验 ✓。

## 6. 用户拍板（2026-09-20 ✓）

1. **按本方案实施** ✅（核心 = tag→成员声明 + 反射槽位 + 穷尽开关 ✓；删除 raw-word 扫描与其钳位 ✓）。
2. **两个可选项均做** ✅：use-index ✓、debug 交叉断言 ✓；**生产用第二意见：否决** ✗（不又回到启发式 ✓）。
3. **接受 metrics 基线重记** ✅（Debug 帧变小 ✓ 是本次**收益** ✓，非回归 ✓）。
4. 实施顺序 ✓：① → ② → ③ → ④ → ⑤（每步独立可验 ✓，验收命令照 §5 ✓）。
6. **2026-09-20 夜实测补充** ✓：`net-poll-multi` 反例坐实“判据不完备” ✗ ⇒
   **退役暂缓** ✓，先在 ① 的基础上补真规则/槽位 ✓；可选项（use-index ✓ / debug 交叉断言 ✓）保留 ✓，
   且后者经本轮证明**有真实价值** ✓（能分辨“漏槽 vs 漏规则” ✓，而字节扫描**不能** ✗）。

## 7. 恢复现场所需状态（压缩 context 后照此续接 ✓）

* 仓库 `/root/zig-co` ✓，**`HEAD = origin/master = 9c1dfa32`** ✓，工作树 CLEAN ✓。
* **2026-09-20 夜最新状态** ✓：在途改动 = `work/zig-src/src/z_lower.zig` 步骤①（**未提交** ✓；提交后 HEAD 前移 ✓）；
  **指纹 = `0.15.2+ztask.a18b7048…`** ✓（= 步骤①树 ✓，与 17:49 落地树内容戳相同 ✓ ⇒ 逐字节一致 ✓）；
  水线现跑全绿 ✓（tests **498/498** ✓、单测 **58/58** ✓、reject **49/49 + 七关** ✓、矩阵 **156/156** ✓、
  metrics **Δ0** ✓、普查 **Δ0** ✓）；下一步见交接档 ✓。
* **下一步 = 实施步骤 ①** ✓（`RefWalker.visit` 改成 `tag → Data 成员` 声明 + 反射枚举槽位 ✓，穷尽 switch ✓）。
* 编译器已构建 ✓（钳位版 ✓ 指纹 `0.15.2+ztask.9504e17c…` ✓）。
* 水线 ✓：tests **498/498** ✓、单测 **58/58** ✓、reject **49/49 + 七关** ✓、矩阵 **156/156** ✓、
  metrics `8072 / 14109 / 4201` ✓（`max 112` ✓）。
* 相关锚点 ✓：`flatCfgAllocStaysOnStack`（`z_lower.zig:4122` ✓，内含 `fired`/`first` 集合收集 ✓）、
  `flatCfgAllocUseIsPlainAccess`（`:4328` ✓）、`flatCfgDataMentionsInst`（≈`:4398` ✓，本方案要删 ✓）、
  `RefWalker`/`VisitContext`/`slot`（`:1368` 起 ✓）、`flatCfgWalkUser`（`:4576` ✓）、
  `Air.Inst.Ref.toRef`（`Air.zig:1000` ✓）、`toIndexAllowNone`（`:1178` ✓）、`Data` 联合体（`:1210` 起 ✓，尺寸断言 `:1286` ✓）。
* 既有诊断 ✓：`flat cfg alloc demote: reason=`（`:6087` ✓）、`… demote also: alloc=… reason=… also=…` ✓、
  `… backstop: user=… tag=… offset=…` ✓、`… no segment: side=…` ✓；工具 `work/tools/census-demote-behind.py` ✓。
