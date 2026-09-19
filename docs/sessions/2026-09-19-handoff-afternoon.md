# 2026-09-19 午间接力卡（rename ✓ + 旧痕清理 ✓ + 三档阶梯 ✓ + 契约面栅栏 ✓ + 死能力收尾 ✓）

> 基线：`master = 9cf60c27` ✓（工作区 **CLEAN** ✓，已推送 ✓）。醒来/换机先读本档 §2（数字）与 §3（待办）✓。

---

## 1. 今日落地（5 提交 ✓，均已推送 ✓）

| # | 提交 | 内容 | 关键证据 |
|---|---|---|---|
| 1 | `9edf8970` | `ztask_traits.ResultType` → **`.Result`** ✓（用户指令 ✓）：Sema 的**按名查找串** ✓ + 报错串 ✓（`@spawn target must return Result …` ✓）、`lib/std/ztask.zig` ✓、**488 个用例** ✓、两个工具 ✓、活文档 ✓ | 度量**逐项不变** ✓；上游同名标识符一个没碰 ✓ |
| 2 | `90c26ccc` | **旧架构脏痕清理** ✓：删掉**零代码**的 Part 12 段 ✓、`ZSite` 的 **4 个死字段**（`marker`/`inner`/`callee_func_idx`/`alloc` ✓）、陈旧文档 ✓、"plant-label" 前缀 ✓、失效类比 ✓、横幅黏行 ✓；保留头部"编号断档"不变量 ✓ | 死字段由**编译器**背书 ✓（`+29/−67` ✓） |
| 3 | `70e57517` | **投递三档阶梯：中间档（栈槽）** ✓ —— 判据 = 站结果的读**全在同一次运行内** ✓ ⇒ 投递槽 = **入口区 `alloc`**（`station_stack` ✓），不再进帧 ✓ | Debug **488/488** ✓ + **ReleaseFast 488/488** ✓；`frame_bytes` **8932→8876** ✓、`actor_insts` **不升** ✓；新钉子 `tests/zcall-result-three-tier.zig` ✓ 三档同时可见 ✓ |
| 4 | `b1ea062a` | **`ActorRet` 变体序栅栏** ✓（补上**唯一静默洞** ✗）+ 注释按真实契约更正 ✓（原文误称 "synthesized by Sema" ✗） | **实测响过** ✓：临时调换 std 变体 ⇒ `basic` 子集 **10/10** 当场报错 ✓（**Sema 阶段** ✓ 早于 pass ✓），随后还原 ✓ |
| 5 | `9cf60c27` | **`FrameLayout` 死能力收掉** ✓（`appendValue` 唯一调用者是 `appendSlot` 且恒传 `.none` ✗ ⇒ 帧从无编译期值字段 ✓） | 度量**逐项不变** ✓；动手前扫过该结构体**每个成员** ✓ |
| 6 | `1790f13f` | **投递三档 tripwire 门** ✓：用例自称三档缺直投 ✗ ⇒ 补 `direct_return` ✓；新门 `check-delivery-ladder.py` ✓ 挂进 `run-reject.sh` ⇒ **六关** ✓ | **门实测会响** ✓（改形状 ⇒ 用例仍通过 ✓、门报 `no station reached direct` ✓）；Debug/ReleaseFast 双绿 ✓ |
| 7 | （本档同轮 ✓） | **IR 实测判定** ✓ + 发布模式全量 ✓ | ✗ **证伪**：栈槽**不会**进寄存器 ✓（§下 §1-③ ✓）；ReleaseFast tests **489/489** ✓ reject **42/42 + 六关** ✓ |
| 8 | （本档同轮 ✓） | **② 值容器槽同走阶梯** ✓（`block_stack` ✓ + 新钉子 `tests/value-block-slot-ladder.zig` ✓ + 门扩为两用例 ✓） | `frame_bytes` **8876 → 8604** ✓（均 56.9 → **55.2** ✓）、指令 **93.1 → 92.6** ✓；tests **490/490** ✓ + 六关 ✓ |
| 9 | （本档同轮 ✓） | **基线记档** ✓ `docs/zpass-perf-baseline.md` ✓ + **单测首片** ✓（`FrameLayout` 记账 + `br` 判据纯核 ✓，4 用例 ✓，入口 `work/run-unit.sh` ✓） | 单测过滤 **9/9** ✓ / 全量 **57/57** ✓（87 s ✓）；重跑度量**逐项相同** ✓ ⇒ 行为中性 ✓ |

## 2. 水线 ✓（要报数就用这些 ✓）

* `tests/` **490/490 Debug** ✓（= 488 ✓ + ② 的容器钉子 ✓）；**阶梯提交另跑 ReleaseFast 488/488** ✓；
  ✅ **已补（2026-09-19 晚 ✓，最终树 `4368ff6b` ✓）**：tests **490/490** ✓ + reject **42/42 + 六关** ✓ ⇒ **Debug/ReleaseFast 一致 ✓**。
* reject **42/42** ✓ + **六关** ✓（annotation ✓ / guard `gaps=0` ✓ / borrow 0 findings ✓ / ZIR lockstep ✓ / glossary `stale=0` ✓ / **delivery ladder** ✓）。
* **ReleaseFast 全量已补 ✓**：加固轮（`d4c5d88e` ✓）489/489 ✓；② 落树后（`5f77662e` ✓）**490/490** ✓；
  **最终树**（`4368ff6b` ✓）**490/490** ✓ + reject **42/42 + 六关** ✓ ⇒ **spec §5.1 第 7 条成立** ✓。
* 形状矩阵 **156/156** ✓ `no findings` ✓。
* 度量（矩阵 156 例 ✓，**② 之后**）：`frame_bytes` 合计 **8604** ✓ / 均 **55.2** ✓ / 最大 **112** ✓；`actor_insts` 均 **92.6** ✓；`actor_blocks` 均 **20.8** ✓。
* **单测 ✓**（新 ✓）：`./work/run-unit.sh` ⇒ 过滤 **9/9** ✓ / 全量 **57/57** ✓（87 s ✓，含上游自带用例 ✓）；
  改 `work/zig-src/**` 时必跑 ✓（`conventions.md` §1.7 ✓）。
* 池子 ✓：`tests-bug/` 空 ✓、`tests-probe/` 空 ✓（只剩 README ✓）。
* `flat cfg decline` **0** ✓（旧路已退役 ✓，拒降即编译错 ✓）。

## 3. 待办 ✓

### A. 需要你定 ✗（**唯一阻塞发布** ✓）
* **发行动作口径** ✓：① tag 名按机制**必须是 `0.15.2`** ✓（`build.zig`/`CMakeLists.txt` 都会校验 ✓，不一致直接 `exit(1)`/`SEND_ERROR` ✓）；② 是否发布构建产物 ✓。
* **版本串已核实可用** ✓（无需改代码 ✓）：发行 = **`0.15.2+ztask`** ✓（`+ztask` 是 semver build metadata ✓ ⇒ 与上游 `0.15.2` 排序等价 ✓）；日常 dev 构建 = `0.15.2+ztask.<源码 sha256>` ✓（`work/build.sh:323` 传 `-Dversion-metadata=$SOURCE_FP` ✓ ⇒ **那个 hash 不是 git hash** ✗ 而是源码指纹 ✓，目的 = 让 stage3 缓存键跟随源码内容 ✓）；两条覆盖通道 ✓ `-Dversion-string=`（原样采用 ✓）/ `-Dversion-metadata=` ✓。

### B. 加固 ✓（**用户 2026-09-19 裁定开工** ✓）
1. ✓ **已完成（`1790f13f` ✓）**：投递三档 tripwire 门 ✓ —— **删掉栈档现在会红** ✓（曾经不会 ✗）。
2. ✓ **已完成** ✓：**② `value_blocks` 同走阶梯** ✓ —— 判据 = 写者与读者同段 ✓（写者 = 投递的 `br` + 投递进该容器的 station ✓，两者 use walk 都不报 ✗ ⇒ 必须显式找 ✓）；
   实测 `frame_bytes` **8876 → 8604** ✓、均 **55.2** ✓、指令 **92.6** ✓；详见 `sessions/2026-09-19-hardening-round.md` §2 ✓（含两个计划外的必需修法 ✓）。
3. ✓ **已完成：IR 实测** ✓ —— ✗ **结论是“不会提升”** ✓（普适论证 ✓：z_fn 必有标记 ⇒ `indirectbr` ⇒ LLVM 不可内联 ✓）⇒ 档位依据**改记为帧字节** ✓。
4. ✓ **已完成：ReleaseFast 全量** ✓（见 §2 ✓）。

### C. 已结项 / 已明确不做 ✗（**勿重开** ✓）
* **C3 原提案**（删单一消费者直投快路 ✗）⇒ **已裁定不做** ✓（那正是设计要保留的省略层 ✓）；改做的**三档阶梯** ✓ **已落地** ✓（§1-3 ✓）。
* **"参数按需"** ✗ 已关闭 ✓（构造性反证 ✓：删参槽 ⇒ 调用者仍按 `1+arg_pos` 写 ⇒ 静默错值 ✗）。
* **`z_lower.zig` 识别器单测** ✗ 已关闭 ✓（9 个 `*Of` **全部**依赖 `*Sema`/`Zcu` ✗，本仓无夹具 ✓ ⇒ 回归网 = 矩阵 + 语料 + 发射端 verifier ✓）。
* B2（函数末 drain）✓ = **触发式防御** ✓（不可达已证 ✓，不要删 ✓）；A4 `!T` ✗ / `dead-decl-scan` 可达性化 ✗ / ZIR 缓存键 ✓（降级为增强 ✓）⇒ 均维持 ✓。

## 4. 距离 release 还差多少 ✓

* **代码工作：0** ✓ —— 本轮把台账里**最后一个性能项**（三档阶梯 ✓）落地了 ✓。
* **真实阻塞：1 个口径决定** ✓（tag 名已定死 = `0.15.2` ✓，只剩"打不打 / 发不发产物" ✓）。
* **建议收尾（已全部完成 4/4 ✓）**：§3-B 四项 ⇒ ① 证据完备性（tripwire ✓）、② 对称性（`value_blocks` ✓）、③ 收益假设（IR ✓ —— **答案是“不能”** ✗）、④ 模式覆盖（ReleaseFast ✓）——**均已落地** ✓。
* **出厂判据回顾** ✓（spec §5.1 第 7 条 ✓）：**零拒绝**（窄清单除外 ✓：defer/errdefer 内挂起 ✓ / comptime 内标记 ✓ / 递归 ✓）**＋ Debug/ReleaseFast 行为一致** ✓ ⇒ **现态已满足** ✓。

## 5. 本轮踩坑与纪律 ✓（省下一轮 ✓）

1. **合成 AIR 前，先读该 tag 的文档 + 找造它的既有代码** ✓（我按记忆写成 `ty_pl` ✗，`.alloc` 实为**裸 `ty`**（类型 `Type`）✓ ⇒ 编译器 libc **panic** ✓）。
2. **预置进 `z_main` 的合成指令会被保留** ✓（与 prologue 同机制 ✓）；但**同一 index 进两个 body 列表 ⇒ `emit-verify-duplicate`** ✗（帧档不受影响 ✓：它每次**新造**一条 `field_ptr` ✓）。
3. **拒降后的连带现象要分辨** ✓：`survey` 的 `decode` 是 `duplicate` 的**连带** ✗ 而非根因 ✓ ⇒ **先修根因再看** ✓。
4. **长 `edit` 锚点易因一字之差失配** ✗（我连错两次 ✓）⇒ 先用 `repr` 核对或**改短锚点** ✓；另有一次误把 old/new 写成同一串（自反编辑 ✗）⇒ 改完必须 `sed`/`git diff` 复核 ✓。
5. **门的"历史名"有自带放行机制** ✓（`check-glossary-anchors.py` 的 `DEFAULT_ALLOW` ✓，与 `ztask_meta` 并列 ✓）⇒ **别改门迁就** ✗。
6. 提交信息笔误（`zi[t]task_traits` ✗）⇒ 未推送前 `--amend` ✓；**长任务一次只做一种** ✓、**判成败只认脚本自身摘要** ✓。

## 6. 新增：yield 恢复值槽走阶梯 ✓（2026-09-19 深夜 ✓）

* 用户质疑“`yield_slot` 为何无条件进帧” ✓ ⇒ **用户是对的 ✓、我文档里的断言错了 ✗**（实测更正已写入 `sessions/2026-09-19-delivery-ladder-landing.md` §5 ✓）。
* 落地 ✓：`yield_stack` 栈档 + `flatCfgMarkerReadsStayInRun`（旧名 `flatCfgStationReadsStayInRun` ✓）+ `SlotPtr` ✓；新钉子 `tests/yield-slot-ladder.zig` ✓；第六关扩为**三 pin** ✓；新诊断行 `flat cfg yield slot:` ✓。
* 水线 ✓：Debug / ReleaseFast 语料均 **491/491** ✓、reject **42/42 + 六关** ✓、单测 **57/57** ✓；ROI = 语料 **−152 B** ✓（40 有值 yield ⇒ 36 走栈 ✓；矩阵 0 影响 ✗ = 仪器盲区 ✓）。
* 详细交接 ⇒ `docs/sessions/2026-09-19-yield-slot-ladder-plan.md` ✓（§4 循环风险面 ✓ / §7 落地结果 ✓）。
