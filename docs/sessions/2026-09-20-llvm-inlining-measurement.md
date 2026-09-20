# 2026-09-20 LLVM 内联与寄存器化实测（公司机器 ✓）

> 起因（用户提问 ✓）：ReleaseFast 下 `tests/` 程序的二进制里，**内联是否发生、LLVM 优化是否足够** ✓。
> 上游结论见 `docs/sessions/2026-09-19-hardening-round.md` §1-③（当时判定"**不可能**被提升" ✗）——
> 那条论证的**前提**已被当晚的派发改造移除 ✓ ⇒ 本轮**复测** ✓。

---

## 0. 结论（一页 ✓）

| 问题 | 实测答案 |
|---|---|
| `z_call` 链会不会被内联 ✓ | **会** ✓✓ —— 优化前是独立函数 + 真 `call` ✓，优化后**函数与调用点一起消失** ✓ |
| 栈档（同段投递槽）是否被提升进寄存器 ✓ | **会** ✓✓ —— `alloca` **彻底消失** ✓；机器码里**无 `sub rsp`、无栈写** ✓ |
| 帧档是否被提升 ✓ | **不会** ✗（帧是**用户分配器给的外部内存** ✓，无法被 SROA 提升 ✓）—— 与家里记录**一致** ✓，不矛盾 ✓ |
| spawn 根 actor 能否内联 ✓ | **不能** ✗（其地址被存进 Task 头的 `entry` 字段并**间接调用** ✓）= `@spawn` 语义的结构性代价 ✓，与 LLVM 无关 ✓ |
| 分配是否被消除 ✓ | **没有** ✗（真实程序仍有 `mmap` ✓）—— 与家里记录一致 ✓ |
| "LLVM 优化是否足够" ✓ | **在给定 IR 的范围内足够** ✓：调用点消失 ✓、SSA 化 ✓、**跨内联算术折叠**（`v*10` 与 `r+r` ⇒ `×20` ✓）、状态机块合并 ✓、派发 `switch` ✓、`indirectbr`/`blockaddress` **0** ✓；瓶颈不在 LLVM ✗，而在两句设计约束（entry 可寻址 ✓ / 帧是外部内存 ✓）|

**✗⇒✓ 影响既有记录**：`sessions/2026-09-19-hardening-round.md` §1-③ 关于**栈档**的"普适论证"（每 z_fn 必有恢复点 ⇒ `indirectbr` ⇒ 不可内联 ⇒ `alloca` 必然留存 ⇒ 该档收益只有帧字节 ✗）**已过时** ✓ —— 派发改稠密序号 + `switch` 之后，前提不存在 ✓，**该档现在同时省帧字节与内存往返** ✓。
（而"**帧槽**不被提升 ✗""**分配**未消除 ✗"两条**仍然成立** ✓ —— 栈档不是帧槽 ✓。）

---

## 1. 方法与口径 ✓

* **两个 IR 仪器**（家里已校准 ✓，本轮沿用 ✓）：
  * `--verbose-llvm-ir` = **优化前**（= 本 pass 的产物 ✓）；
  * `-femit-llvm-ir=<path>` = **优化后** ✓（`Compilation.zig` 的 `.post_ir_path` ✓）；
  * `-femit-asm=<path>` = 汇编 ✓（本轮新增一层机器码证据 ✓）。
* **通道** ✓：harness 透传 `ZIG_CO_ZFLAGS` ✓（**不手拼 zig 命令行** ✓）：
  ```sh
  ZIG_CO_ZFLAGS="-OReleaseFast -femit-llvm-ir=$PWD/work/tmp/tier-post.ll" ./work/run-tests.sh zcall-result-three-tier
  ZIG_CO_ZFLAGS="-OReleaseFast --verbose-llvm-ir" ./work/run-tests.sh zcall-result-three-tier   # 优化前（入用例日志）
  ZIG_CO_ZFLAGS="-OReleaseFast -femit-asm=$PWD/work/tmp/tier.s" ./work/run-tests.sh zcall-result-three-tier
  ```
* **"还在缓存里吗"** ✓：**二进制不在** ✗ —— `work/run.sh` 判决后 `rm -f "$RUN_DIR/t_$name"` ✓（只留 `.c.log`/`.r.log` ✓）；
  **编译缓存还在** ✓（`.zig-cache` ≈ 用例产物 ✓ + `.zig-global-cache` ✓）⇒ 带新 emit 标志重编**秒回** ✓。
* **用例** ✓：`tests/zcall-result-three-tier.zig`（三档对照：direct / stack / frame ✓）、
  `tests/dogfood-task-pool-deadline.zig`（真实程序 ✓）。

---

## 2. 优化前 → 优化后（同一程序 ✓）

`two_reads`（栈档 ✓）= `const r = z_call multi_yield(v); return r + r;` ✓

| 观测量 | 优化前 ✓ | 优化后 ✓ |
|---|---|---|
| `multi_yield` 定义 | 独立 `define` ✓ | **消失** ✓（内联 ✓）|
| 调用点 | `%14 = call fastcc i1 @…multi_yield(ptr %0, ptr %11, ptr %3)` ✓ | **消失** ✓ |
| 投递槽 | `%3 = alloca i32, align 4` ✓ | **消失** ✓（值走 SSA ✓）|
| 派发 | `switch i8 %7, label %Default [...]` ✓ | `%switch = icmp eq i8 %3, 0; br i1 …` ✓（2 个 case ⇒ 折成比较 ✓）|
| 算术 | 子函数 `v*10` ✓ + 父 `r+r` ✓ | **`%17 = mul i32 %.pre, 20`** ✓（跨内联折叠 ✓）|

* 模块级 ✓（`tier-post.ll` ✓）：`indirectbr` **0** ✓、`blockaddress` **0** ✓、`switch` **35** ✓；
  三个 actor 区间内 `alloca` **0** ✓、`call` **0** ✓（模块共 236 个 `alloca` ✓，全在 std 与驱动侧 ✓）。
* 帧档（`crossing` ✓）：仍是**真内存往返** ✗（`load i32` / `store i32` 成串 ✓ —— 帧字段必须跨挂起存活 ✓，且帧是外部内存 ✓）。
* 真实程序 ✓（`dogfood-post.ll` ✓）：`indirectbr`/`blockaddress` **0** ✓、`switch` **33** ✓；
  `worker` 函数体（行 1400-1495 ✓）：`alloca` **0** ✓、`call` **0** ✓、间接调用 **0** ✓；
  其 `z_call` 目标 `step` 经内联消失 ✓（痕迹 = 块名 `dogfood-task-pool-deadline.step.exit` ✓）。

---

## 3. 机器码层（`two_reads` ✓，汇编行 1070-1142 ✓）

汇编**只有** `push rbp` + `mov rbp, rsp`（帧指针用于 CFI/调试 ✓），**没有 `sub rsp`** ✓ ⇒ 函数**零局部存储** ✓；函数体内 **0 条 `call`** ✓。

关键片段 ✓：

```asm
"zcall-result-three-tier.two_reads":
	push	rbp
	mov	rbp, rsp
	cmp	byte ptr [rsi], 0        # 状态字 = 帧字段 ✓（switch 折成一次比较 ✓）
	je	.LBB2_5
	...
	mov	ecx, dword ptr [rsi + 12]   # 唯一一次读该字段 ✓
	shl	ecx, 2
	lea	ecx, [rcx + 4*rcx]          # ecx * 5 * 4 = ecx * 20 ✓ = v*10 再 r+r ✓
	mov	dword ptr [rdx], ecx        # 结果直接写调用者给的指针 ✓
	pop	rbp
	ret
```

* 唯一的内存访问 = 帧字段 `[rsi]` / `[rsi+4]` / `[rsi+8]` / `[rsi+12]` / `[rsi+16]` ✓ —— 这些是**必须跨挂起存活**的值 ✓（设计使然 ✓），不是投递槽 ✓。
* ⚠️ **诚实边界** ✗：我没有把每个偏移逐一映射到帧字段名（`pc`/`params`/`locals`/`spills`/`child` ✓）—— 只主张"投递槽 `alloca` 消失 ✓、残留访问都是帧字段 ✓"。
* `main` 侧 ✓ 另见好迹象：Task 头初始化被合并成即时数存储 ✓（`mov qword ptr [rax], offset "…two_reads"` ✓ + `movabs r15, 223338299424` ✓ ⇒ 多个字段一次写入 ✓）。

---

## 4. 与既有指标的关系（勿混 ✓）

* 矩阵 `work/log/run-gen-*/metrics.tsv` 的 `actor_insts` / `actor_blocks` 取的是**优化前** IR ✓（`--verbose-llvm-ir` ✓，家里已写明口径 ✓）⇒ **内联与寄存器化的收益不在该指标里** ✗ —— 所以"矩阵 `actor_insts` Δ0"与"实际代码变好"**可以同时为真** ✓；
* 现有仪器里**没有**"优化后指令数 / 栈帧字节"这一档 ✗（§6-③ ✓）。

---

## 5. 复现清单 ✓

```sh
ZIG_CO_ZFLAGS="-OReleaseFast -femit-llvm-ir=$PWD/work/tmp/tier-post.ll" ./work/run-tests.sh zcall-result-three-tier
ZIG_CO_ZFLAGS="-OReleaseFast -femit-asm=$PWD/work/tmp/tier.s"        ./work/run-tests.sh zcall-result-three-tier
ZIG_CO_ZFLAGS="-OReleaseFast -femit-llvm-ir=$PWD/work/tmp/dogfood-post.ll" ./work/run-tests.sh dogfood-task-pool-deadline
grep -c indirectbr work/tmp/*-post.ll        # 0 ✓
sed -n '1070,1142p' work/tmp/tier.s          # two_reads：无 sub rsp / 无 call ✓
```

---

## 6. 后续可测方向（本轮**未做** ✗）

1. **`@spawn` 的 entry 去虚化** ✓：任务若**不逃逸**（分配器 = 栈/arena ✓）则 `entry` 是常量 ⇒ 可内联 ✓ —— 需要"任务生命周期"分析 ✗，属 phase-2 ✓；
2. **帧指针 `noalias` 不可行** ✗：帧就是外部内存 ✓，且子帧与父帧同源 ✓ ⇒ 不能声明不别名 ✓；
3. **建议新增仪器** ✓：优化后指令数 / 栈帧字节（`-femit-asm` + 符号区间计数 ✓）—— ⚠️ **不可当门** ✗（LLVM 版本相关 ✓，与 `actor_insts` 的口径差别见 `zpass-perf-baseline.md` §1 ✓）；
4. **栈档的"同段"判据边界复测** ✓：本轮只证 `two_reads` 这一例的槽被消除 ✓；循环内跨第二个站的形状（`yield-slot-ladder` ✓）应当仍走帧档 ✓（未复测 ✗）。
