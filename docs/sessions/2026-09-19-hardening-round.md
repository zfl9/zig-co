# 2026-09-19 加固轮：投递档门 ✓ + IR 实测判定 ✓ + 发布模式全量 ✓

> 起因：用户裁定"开始加固，并测量是否可以被 LLVM 提升到寄存器（验证优化效果）" ✓；并明确 **A（发布口径）推到全部完成之后** ✓。

## 0. 交付摘要

| 项 | 结果 |
|---|---|
| ① 投递三档 **tripwire 门** | ✓ 新增 `work/tools/check-delivery-ladder.py` ✓，挂进 `run-reject.sh` ⇒ 由"五关"变 **六关** ✓；**实测会响** ✓ |
| ② `value_blocks` 同走阶梯 | ✓ **已完成** ✓（`block_stack` ✓；`frame_bytes` **8876 → 8604** ✓、均 **56.9 → 55.2** ✓、指令 **93.1 → 92.6** ✓） |
| ③ **IR 实测** | ✗ **证伪** —— "栈槽可被提升到寄存器"**不成立** ✓（§3 为普适论证，不止本例 ✓） |
| ④ 发布模式全量 | ✓ ReleaseFast 两套全绿 ✓（tests **489/489** ✓、reject **42/42 + 六关** ✓） |

## 1. 具体过程与踩坑（省下一轮）

### ① 门（`check-delivery-ladder.py`）

* **风险确认** ✓：三档是**优化**而非语义 ⇒ 删掉栈档**不是编译错** ✗、帧字节普查只会报增长 ✓、其余检查全绿 ✗ ⇒ 这个洞必须由门来堵 ✓。
* 门做四件事 ✓：跑**一个**用例 ✓（私有日志根 `work/log/gate-delivery-ladder` ✓、继承既有 `ZIG_CO_ZFLAGS` 再追加 `--debug-log z_lower` ✓ ⇒ 在 ReleaseFast 下也照跑 ✓）、按 actor 加总普查行 ✓、任一档为 0 即失败 ✓、成功时打印 `delivery ladder: direct=… stack=… frame=… stations=…` ✓。
* **用例名曾名不副实** ✗：`tests/zcall-result-three-tier.zig` 自称三档 ✓，实测 `direct=0` ✗ ⇒ 补一个"结果直接交给自己的 return"的函数 ✓（`direct_return` ✓，唯一能喂直投的形状 ✓）⇒ 现为 `direct=1 stack=2 frame=1 stations=4` ✓；**既有断言一字未改** ✓。
* **门实测触发过** ✓（本项目铁律 ✓）：把该函数唯一一次读改成算术步（`r + 0` ✓，运行结果不变 ✓）⇒ 档位**静默**移到栈档 ✓、用例自身**仍然通过** ✓、门报 `direct=0 stack=3 frame=1 -- no station reached direct` ✓（rc=1 ✓）；还原后同树转绿 ✓。
* 盲区已写进工具 docstring ✓：只证"**可达**" ✗ 不证"该用就用" ✗；绑单用例 ✓；信任普查行本身 ✓。
* ⚠️ 门**会自己跑引擎** ✓ ⇒ 它持有 `run-tests` 的 pid 锁 ✓（与 `run-reject` 不同套 ✓ 不冲突 ✓），但会写 `work/log/run-tests` 的**私有根** ✓（不动用户的日志 ✓）。

### ③ IR 实测（关键结论：**不能被提升** ✗）

* **仪器先校准** ✓：`-femit-llvm-ir=<path>` 挂的是 `Compilation.zig` 的 **`.post_ir_path`** ✓ ⇒ **优化后** IR ✓；而 `--verbose-llvm-ir` 是 `.pre_ir_path` ✓ ⇒ **优化前** ✗（拿它测"提升"会得出相反结论 ✗）。
* **三档对照**（同一程序 ✓、`-OReleaseFast` ✓）：
  * **直投**（`direct_return` ✓）：**零 `alloca`** ✓ —— `tail call @multi_yield(…, ptr %2)` ⇒ 子 actor 直接写进**调用者自己的结果指针** ✓（真正的零内存往返 ✓）；
  * **栈档**（`two_reads` ✓）：`%3 = alloca i32` **仍在** ✗；`call …(ptr %3)` 里子 actor `store` ✓、父 actor 再 `load i32, ptr %3` ✓ ⇒ **真实内存往返** ✗；
  * **帧档**（`crossing` 的 `r` ✓）：同形状 ✓，但指针 = `getelementptr %1, i64 8` ⇒ **堆帧字段** ✓。
* **为什么不可能提升**（普适 ✓，不依赖本例 ✓）：
  1. `z_fn must contain z_call or @yield` ✓（探针实测报错 ✓）⇒ **每个 z_fn 至少有一个标记** ✓ ⇒ 至少一个恢复点 ✓；
  2. 恢复点一律用**计算 goto** ✓（IR 里即 `indirectbr` ✓，四个 actor 全有 ✓）；
  3. LLVM **不能内联含 `indirectbr` 的函数** ✓ ⇒ 写入槽的那次 `store`（发生在**子 actor** 内 ✓）**永远看不见** ✓ ⇒ SROA/mem2reg 无从下手 ✓ ⇒ `alloca` 必然留存 ✓。
* ⇒ **中间档的真实收益 = 帧字节（堆占用 ✓）** ✓，**不是寄存器** ✗；它仍严格优于帧档 ✓（值落在**本机栈** ✓、不进帧预算 ✓、不漏到堆 ✓）。
* ⇒ **2026-09-19 晨档的"真收益假设 = `alloca` 可被 LLVM 提升进寄存器 ✓（未测 ✗）"已证伪** ✓ ⇒ 档位合理性的依据**改记为帧字节** ✓（已实测 8932 → 8876 ✓）。
* 附带确认 ✓：直投档才是"零内存"的那一档 ✓（语料 37/262 ≈ 14.1% ✓）。

### ④ 发布模式

* `ZIG_CO_ZFLAGS="-OReleaseFast"` 跑两套 ✓：tests **489/489** ✓、reject **42/42 + 六关** ✓（新门在 ReleaseFast 下同样通过 ✓）。
* ⇒ **spec §5.1 第 7 条（Debug/ReleaseFast 行为一致 ✓）在最新树上成立** ✓。

## 2. ② 已落地 ✓（用户 2026-09-19 授权、预算够时开工 ✓）

四个触点照计划全落 ✓（下列就是施工单 ✓），另加两件计划外但**必需**的事 ✓：
  1. **判据** ✓：值块的全部 user（`br` 写者 ✓ + 读者 ✓）**同段** ⇒ 栈驻留 ✓（新助手 ✓；**不要锚在块指令自身** ✗ —— 它是 body 之前的头 ✓ 段位更早 ✓）；
  2. **布局区** ✓ `z_lower.zig` ≈5613 ✓：`for (value_blocks.items)` 里把 `appendLocal` 改成"栈驻留 ⇒ 记 map ✓ / 否则原路 ✓"；
  3. **发射区** ✓ ≈5913 ✓：栈驻留 ⇒ `writer.appendAlloc` + `z_main.append` ✓ 再 `flatCfgPlaceReads` ✓（与 station 档**同款** ✓）；
  4. **`blockPtr`** ✓ ≈4341 ✓：加一行 `if (self.block_stack.get(block_inst)) |alloc_idx| return alloc_idx;` ✓。
* 实测结果 ✓：比预计好得多 ✓（见下 ✓）。

### 2.1 计划外的第一件：写者必须**显式**找 ✗（否则不健全 ✗）

* 我先入为主地以为“容器的 user = 投递的 `br` + 读者” ✓，**错** ✗ —— use walk 对容器**只报消费者** ✓（实测：`add_safe` ✓），
  **不报投递用的 `br`** ✗。
* 后果很重 ✗：拿不到写者的段 ⇒ 只看读者的段 ⇒ 单读者情形下“读者同段”**恒真** ✓ ⇒ 会把“写在前一 run、读在后一 run”的槽
  判成栈 ✓ —— 用例当时**仍然通过** ✓（栈内存侥幸复用 ✓）= **静默 UB** ✗。
* 修法 ✓：两个写者显式认 ✓ —— `flatCfgBrNamesContainer`（`br` 把容器当**操作数**（读 ✓）或当 `block_inst`（投递 ✓）；
  用**精确比较** ✓ 不用字级扫描 ✗ —— 字级扫描误伤严重 ✓，实测直接把两块全降帧 ⇒ `stack=0 frame=2` ✗ ⇒ 已弃 ✗）、
  以及 `marker_target`（把结果**投进**该容器的 station ✓，其写发生在 `seg_of(marker)+1` ✓）。

### 2.2 计划外的第二件：`blockPtr` 要回答“是否还需追加” ✗

* 版式区已把 alloca 追加进 `z_main` ✓，而写者（`.br` / `deliveryPtr`）又把它追加进 `self.body` ✓ ⇒
  当 `self.body` **就是** `z_main`（入口区 ✓）⇒ 同一 index 两次 ⇒ `flat cfg decline step=emit-verify-duplicate` ✗
  （与今天早上 station 档踩的**同一个坑** ✗）。修法 ✓：`blockPtr` 返回 `BlockSlotPtr{ ptr, needs_append }` ✓。
* **顺带修掉一个既有隐患** ✓：station→block 投递（`deliveryPtr` 的 `.block` 支 ✓）原本也有同样写法 ✗。

### 2.3 实测结果 ✓

* 矩阵 156 例 ✓：`frame_bytes` **8876 → 8604** ✓（**−272 B** ✓）、均 **56.9 → 55.2** ✓、最大帧 **112 不变** ✓；
  `actor_insts` **93.1 → 92.6** ✓（**更少指令** ✓）、`actor_blocks` **20.8 不变** ✓。
* ⇒ 比我估的 ≈1 B/帧**好得多** ✓（**−3.2 B/帧** ✓）。
* 钉子 ✓：`tests/value-block-slot-ladder.zig` ✓（同段 ⇒ 栈 ✓ / 跨站点 ⇒ 帧 ✓）；门扩为**两用例** ✓（同一次引擎调用 ✓）。
* ⚠️ 两个形状发现 ✓（已写入钉子注释 ✓）：① **单 break 的 `blk:` 会被 Sema 折叠** ✗（AIR 里根本没 `.block` ✓ ⇒ 钉子必须**双 break** ✓）；
  ② 操作数求值**左到右** ✓（我一度根据错误的判据误判为右到左 ✗ ⇒ 由 `in_run`/`crossing` 的段号纠正 ✓）。

## 3. 水线（本轮收口 ✓）

* Debug ✓：tests **489/489** ✓、reject **42/42 + 六关** ✓；矩阵 **156/156** ✓（上一轮同一编译器 ✓）。
* ReleaseFast ✓：见 §1-④ ✓。
* 度量 ✓：`frame_bytes` **8876** ✓（本轮未动编译器 ✓）。
* 池子 ✓：`tests-bug/` 空 ✓、`tests-probe/` 空 ✓（临时探针已撤 ✓）。

## 4. 距 release

* **代码工作：0** ✓ —— ② 是**可选项** ✓ 且其收益已知仅为帧字节 ✓。
* **唯一阻塞：发布口径决定** ✓（tag 名机制上必须是 `0.15.2` ✓；是否发布产物 ✓）。
