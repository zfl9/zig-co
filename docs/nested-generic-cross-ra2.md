# nested-generic-cross 运行时崩溃 · 第二轮取证（V83 诊断结论）

> 在账唯一 bug（tests-bug/nested-generic-cross.zig）。
> 第一轮取证见 `handoff-20260829-nested-generic-ra.md`（V77-V79，崩链定位到
> memcpy rep movsb 源=0x30）。本轮（V83 会话）用最小复现 + gdb 逐层排除，
> **推翻第一轮的"跨挂起/帧恢复"假设**，把根因收敛到 CodeGen regalloc/liveness
> 与 z_fn 帧槽 AIR 交互的边界 bug。本文档为本轮结论，供专项修复会话续攻。

## 1. Bug 档案

- 用例：`tests-bug/nested-generic-cross.zig`——z_fn 内
  `ArrayList(ArrayList(u8))` 嵌套容器跨挂起，期望 42。
- 现象：SIGSEGV@0x28（`new_item_ptr.* = item` 写崩溃，items.ptr 野）。

## 2. 本轮最小复现链（关键：全部无 @yield）

| 变体 | 内容 | 结果 |
|---|---|---|
| ng8 | 普通 fn + 嵌套容器 + append | ✅ 42 |
| ng20 | z_fn + **单**嵌套容器 + append | ✅ 7 |
| ng7/ng13/ng21 | z_fn + **双**容器（outer+inner）+ append | ❌ SIGSEGV |
| ng6 | z_fn + 单层 ArrayList 双容器 | ✅ 42 |

**结论：与跨挂起无关**——无 @yield 的 z_fn 双容器直接崩。
z_fn 声明期无条件帧化（所有显式类型 local 入帧槽），多 local 容器触发。

## 3. 已排除的嫌疑（gdb 逐层验证）

1. **帧槽地址计算**：append 的 self（rbx/rax）= 正确 heap 帧槽
   （frame=0x7ffff7fc0018，outer=+0x18、inner=+0x30，均正确）。
2. **初始化序列**：rep stos（undefined 0xaa 填充）/ rep movsb（items 常量拷贝）
   指令存在、地址对、顺序对（先 stos 后 movsb）。
3. **.rodata 常量**：`&.{}[0..0]` 的 items.ptr=0xaaaaaaaa 是**正常形态**
   （len=0 从不访问；普通 fn 同样常量也如此）。
4. **alloc2 参数**：frame.params.p0 = {gpa 实例, vtable} 有效，参数区拷贝正确。
5. **帧类型 abiSize**：@sizeOf(ArrayList(ArrayList(u8)))=24 正确。

## 4. 根因（CodeGen regalloc/liveness 边界 bug）

**append 方法调用的 self 参数（rdi）在 call 前未被重新设置**：

```
AIR  %45: call(append, [%11, %5, <u8, 6>])   ; self=%11 = inner 帧槽 ptr
                                              ; %11 = struct_field_ptr_index_1(locals)
运行时 rdi = 0x7ffff7fc0058                   ; = inner 槽 + 16 = capacity 字段地址！
```

- 0x7ffff7fc0058 是 **capacity store**（`inner.capacity = 0`，
  AIR %42 store_safe(%42, 0)，%42 = %11 + 16）的**残留 rdi**。
- regalloc 认为 %11（struct_field_ptr 长链）仍驻留 rdi，**省掉了 append call 前的
  mov**；但 rdi 实际被 capacity store 覆盖 → self 错位 16 字节 → append 内部
  把 capacity 字段当 self 结构读 → items.ptr 野 → SIGSEGV@0x28。

**触发本质**：z_fn 帧槽 ptr 派生链（`bitcast → field_ptr_index_N` 长链）被 regalloc
常驻寄存器，链的"最后一次使用"（capacity store）之后又被 field_call（方法调用）
作为 self 消费——官方 regalloc 对链的 liveness/寄存器重用在此场景出错。
普通 fn 的同类 ptr 是简单 alloc（寄存器短形态），不触发。

## 5. 修复方向（三候选，待拍板）

| 候选 | 位置 | 说明 | 风险 |
|---|---|---|---|
| A | CodeGen airCall | call 前参数寄存器强制重设（防残留） | 浅，可能治标不治本；动官方调用路径 |
| B | Liveness 层 | struct_field_ptr 链死亡判定修正 | 深，动官方核心，回归面大 |
| C | Sema 层 | z_fn 方法调用的 obj 显式 emit 新指令（airArg 形态），绕开 regalloc 边界 | 中，最可控，与 z_fn 既有机制同构 |

**建议倾向 C**：z_fn 的帧槽 ptr 派生链在 Sema 层已有多处显式重发（zRedriveLocals /
zReloadZCallResults），方法调用 obj 显式重派生与既有机制同构，不动官方 regalloc。

## 6. 会话状态

- 工作树：V83 已 push（3f06be4c → f127e83b → 219999e8 → 0bee88ee），
  本诊断仅新增本文档，无代码改动。
- 复现现场：`work/tmp/ng*.zig`（ng7/ng13/ng20/ng21 等最小复现，可删除）。
