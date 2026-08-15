# G3+G5 实施记录(计算 goto 重构 + x86_64 后端)

## 架构(最终形态)
- 挂起/完成动作 = `label_addr + store(index) + indirect_jump`(跳函数尾统一出口)
  - 函数尾:`ldone: ret 1`(完成)、`lexit: ret 0`(挂起)
  - **禁止用 ret 作挂起信号**(Liveness 的 ret=函数终止假设,清空 live set)
- z_call 的 cond_br 用**官方 cond_block 模式**:else 分支 `br` 回 block
  - 空 else 分支会让 Liveness 镜像死亡误杀"落入路径"的值
- 无挂起点 z_fn 也生成完整入口(重入返回 done 信号)
- zirRetImplicit 的 z_fn 分支走完整 analyzeRet(生成 tail)

## x86_64 后端(G5)
- airLabel: 1 字节 nop 锚点 + label_addr lea reloc 统一在 genMainBody 末尾回填
  (挂起动作的 lea 物理上晚于 label 生成——在 cond_br 分支里)
- airLabelAddr: `lea reg, [rip+label]`(Memory.base = rip_inst reloc)
- airIndirectJump: `jmp *reg`(新 MIR pseudo: pseudo_indirect_jump_r)
- **入口状态快照重置(airLabel 处)**:恢复点是"函数入口跳入的汇合点",
  跨 label 的临时值在新栈帧是垃圾;必须重置寄存器分配状态为
  "入口链后"(l0 处快照)。restoreState 的 resurrect 从死前位置恢复
  (函数体 spill 槽=垃圾),所以自写 resetZEntryState(跟踪 @memcpy +
  寄存器映射恢复)

## 其他修复
- 入口算术:`addr = idx ^ ((l0^idx) * is_first)`(原公式 l0 为基数→首次跳 idx)
- err_ret_trace 同步:支持 load_frame(genCopy)与未加载(.none 跳过)
- processDeath 容忍跟踪缺失(label 重置截断后)

## 语义定案(与 ztask 一致)
- **跨挂起点的值必须持久化(var 帧槽提升)**
- `acc += z_call(...)` 的 acc 读取跨挂起(错)——必须:
  `const r = z_call(...); acc += r;`(读取移到调用后)
- `const a = z_call(...)` 若 a 跨后续挂起——必须 var(帧槽)
- 原因:恢复点重放时,首次路径的寄存器/临时槽=垃圾(新栈帧)

## 已知问题(待修)
- **min21**(双 z_call + var 帧槽):resume3 时 leaf_b 的 self 漂移 +8
  (帧指针读到垃圾)——疑似入口快照重置与"0x8(%rsp) spill 槽"交互;
  min26(同结构但 acc 无 var 绑定)通过——差异在 var a 的帧槽交互
- 编译期检查缺失:跨挂起点的"load 值"没有报错(应提示用帧槽)

## 测试状态
- 通过:min1/3/5/9/11/16/24/26/n2(9 个)
- 待修:min21
- Debug 构建 4m17s/轮;--verbose-air 直接打印 AIR(免打点构建)

## min21 调试进展(2025-xx)
- 现象: resume3 时 parent 收到 self=0xd810(前两次 0xd800), index 槽错位 → leaf_b 恢复点垃圾
- gdb 定位: **call3 时 main 的 rsp=0xd700(比 call1/2 的 0xd800 低 0x100)**——main 栈不平衡!
  - resume2 内部(leaf_b 首次+挂起)返回后, main 的 rsp 未完全恢复(0x100 = 256B)
  - 疑似: 某次 actor 调用链的 leave/ret 不匹配(挂起路径 indirect_jump → exit label →
    epilogue 的栈恢复?)——但 min5(单 z_call)正常, min26(4 次 resume)正常——
    待查: parent 的"第二次挂起"(z_call leaf_b 挂起)的 exit 路径与第一次的差异
- 下步: 对比 min26 的 resume2/3 的 rsp(正常)与 min21 的 resume3(rsp 漂移),
  定位栈不平衡的调用点
