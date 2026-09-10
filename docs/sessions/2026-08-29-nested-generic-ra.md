# nested-generic-cross RA 深坑 · 取证与修复方向交接（2026-08-29 凌晨会话）

> 在账唯一 bug。本档汇总 V77-V79 + 本轮的全部取证，供专项 RA 会话续攻。
> 会话结束状态：V79 HEAD `b2033b67`，工作树干净（本轮所有修复尝试已干净回退），
> 双矩阵 267/267 全绿，tests/ 253 + tests-reject 14 + tests-bug 1（本档主角）。

## 1. Bug 档案

- 用例：`tests-bug/nested-generic-cross.zig`——z_fn 内 `ArrayList(ArrayList(u8))`
  嵌套容器，yield 前 `try inner.append(alloc2, 6)` + `try outer.append(alloc2, inner)`，
  yield 后读 `outer.items[0].items[0] * 7`。
- 现象：SIGSEGV@0x30（`rep movsb` 源=0x30，即 `lea 0x30(%rax)` 的 rax=0）。
- 期望：42。

## 2. 崩链（汇编级铁证，ng4/ng9 两版一致）

```
job 入口约定: rax=Task*, rdx=帧基址；入口把 rax→0x40 槽、rdx→0x48 槽保存
  0x11407c0: push rbp; mov rsp,rbp; sub $0x370,rsp
             mov %rax,0x40(%rsp); mov %rdx,0x48(%rsp); mov %rdx,%rbx

inner.append(alloc2, 6) 的 try（降为 is_non_err + condbr）:
  call inner.append          ; rdx 被 callee 合法 clobber（caller-saved）
  mov %ax,%dx; and $0xffff,%edx; cmp $0x0,%dx
  jbe  成功续体               ; dx==0（无错）→ 跳成功块
  （fall-through = catch body：errdefer deinit ×2 + return err，内含 call）

成功续体（崩点）:
  mov %rdx,%rax              ; ★ 消费某 inst 的 short=register(rdx)——rdx 已死
  lea 0x118(%rsp),%rdx; ...  ; memcpy dest 准备
  lea 0x30(%rax),%rdx        ; &inner = 帧基址+0x30；rax=0 → rdx=0x30
  rep movsb                  ; SIGSEGV@0x30
  lea 0x30(%rbx),%rax        ; ← rbx（callee-saved）版帧基址是对的——对照铁证
```

## 3. 复活机制（本轮取证闭环，全部有 QDIAG/汇编证据）

z 的 try **不走 genTry**：`is_non_err` 在 genBody 主 switch（Codegen.zig:86828）
处理 → `condbr`（airCondBr:179207）。崩溃层次：

1. **airCondBr 两个分支体的恢复都是 `emit_instructions=false`**
   （restoreState:169785 的对比循环：只 `update_tracking=true` 恢复映射，零代码生成）。
   catch body（z 的 errdefer 降入此处）里的 call 合法 clobber caller-saved 寄存器，
   成功块按快照/映射形态 emit → 读死寄存器。
2. **更深层：catch body 内的嵌套恢复**（trackMaterialize:790，纯映射
   `self.short = target.short`，代码零生成）把 `%2 (tag=arg，帧基址参数)` 标记为
   `register(rdx)`——**物理 rdx 从未被载入该值**（tm-rdx QDIAG 两次命中，崩前最后）。
3. `z_load_frame_root` 本体全程 `load_frame` 形态（resolveLFR QDIAG 7 次消费全对）——
   崩的是 arg/经 register_offset 链持有帧基址的指令，不是它。
4. `materializeUnsafe`（~775）是 `genCopy(target.short, self.short)`——**从可能已死的
   self.short 拷贝，不重算** → 恢复侧修复无解。
5. V79 兜底扫描（spillCallerPreservedRegs，266 次命中）只覆盖 genCall 边界，
   盖不住 airCondBr 映射恢复层。

fn_is_z 证据：job 的 condbr z=true（hits=6/1/0 三处：2 个 try + 1 个疑似 @yield 判定）。
fn_is_z 在 genMainBody:2274 设定（扫描 main_body 顶层 `.label` tag）。

## 4. 已验证不可行的修复路径（防止重复踩坑）

| 尝试 | 结果 | 结论 |
|------|------|------|
| genTry 分叉点 z-only 落栈 | 无效（崩点不变） | z 的 try 不走 genTry |
| airCondBr 分叉点 z-only 落栈 | 崩点不变 | 复活在更深层（嵌套恢复的纯映射 trackMaterialize） |
| 分叉点全量落栈继续保留 | **破坏 try-unwrap-snapshot / zfn-try-two-call** | 部分测试依赖寄存器形态跨分支传递，全内存化改变值生命周期语义 |
| materialize 侧修复 | 无解 | materializeUnsafe 从可能已死的 self.short 拷贝，不重算 |
| 三种源码改写 | 全受阻 | ①容器操作委托普通 fn+返回堆指针→SIGSEGV@0x0（跨段指针值）；②var 显式 lift+堆指针→SIGSEGV@0x0；③main 侧 build+指针参数→integer overflow（参数堆读错值） |

反例文件（重构 airCondBr 时必须保持 PASS）：
- `tests/try-unwrap-snapshot.zig:17`（`return v * 1000 + try val`，落栈后 integer overflow）
- `tests/zfn-try-two-call.zig:5`（落栈后 SIGSEGV@0x18）

## 5. 下一步修复方向（专项 RA 会话）

核心矛盾：airCondBr 的映射恢复（emit_instructions=false）与"分支体内 call +
嵌套恢复的纯映射 trackMaterialize"交互产生 short/物理寄存器脱节；而简单全量落栈
又破坏依赖寄存器形态跨分支传递的测试。

候选思路（按侵入度排序）：
1. **trackMaterialize 加守卫**：target.short 是寄存器形态而该寄存器当前未持有该值
   → 拒绝纯映射更新，强制走内存形态（最小侵入，先验证 try-unwrap/zfn-try-two-call
   两个反例仍 PASS）。
2. **restoreState 对比循环改 emit_instructions=true**：让对比产生真实 spill/重载代码
   ——前提是先解决 materializeUnsafe 的"从死 short 拷贝"问题（守卫同 1）。
3. 从 State 对比模型重新设计分支恢复语义（侵入最大，最后考虑）。

## 6. 调试方法论（沉淀）

- QDIAG 系列打印（本轮用毕全清）：`resolveLFR`（z_load_frame_root 消费形态）、
  `condbr z/hits`（airCondBr 分叉点命中数）、`spillB`（落栈 inst 列表）、
  `rdx-rd`（resolveInst 的 rdx 消费者）、`tm-rdx`（trackMaterialize 成 rdx 的 inst）。
- **QDIAG 打印陷阱**：`tags[@intFromEnum(inst)]` 对 temp key 会越界 panic
  （Temp 编码 = Air.Inst.Index 的 target 位，0x80000000|i，见 Air.zig:987——
  inst_tracking 里两类 key 合法共存：.ref 普通 inst / .target temp）。
  打印前必须检查 inst 号 < tags.len。
- 汇编锚点：job 入口 0x11407c0（rax=Task* / rdx=帧基址约定，0x40/0x48 槽保存）；
  崩点 0x1140a4c（mov %rdx,%rax）/ 0x1140a8f（rep movsb）。
- 对照实验：rbx（callee-saved）版帧基址消费一直正确（0x1140aa9 lea 0x30(%rbx)）——
  崩的只涉及 caller-saved 上的映射复活。
- gdb 技巧：断点打在"分支目标"可能不触发（执行流走另一分支）；先 jbe 方向判断
  成功/失败路径归属。

## 7. 会话总战果（V76-V79 + 本轮）

- 总账：31 → 1（本轮唯一未决：nested-generic-cross）
- V77 `41904c0a`：z_store_index（挂起 store 内存形态化）根治容器家族 4 例
- V78 `8733185d`：nested-spawn 连带根治转正 + 容器 4 例转正（tests-bug 5→1）
- V79 `b2033b67`：spillCallerPreservedRegs 全量兜底扫描（RA 共享基址驱逐遗漏）
- 双矩阵 267/267 全绿（253 tests + 14 expect-fail），QDIAG 插桩零残留，
  工作树与 V79 一致（本轮修复尝试全部干净回退）。
