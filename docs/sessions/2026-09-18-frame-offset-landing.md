# 2026-09-18 帧偏移落地（`frame_off` 字段）

> 性质：**落地记录 + 后续指引** ✓。对应提交 `90c80a5b` ✓。判据：spec `docs/zpass-final.md` ✓、
> 台账 `docs/zpass-open-issues.md` ✓、路线图 `docs/zpass-roadmap.md` ✓。

---

## 1. 决定（用户拍板 ✓）

在交接文档列出的三选项里取 **(1)** ✓：给合成的 `@Task()` 加一个**保留字段 `frame_off`** ✓ ——
`@spawn` 一次写入 ✓，`@resume`/`@cancel` 只读 ✓，**没有任何驱动侧推导** ✓。

**为什么不是"驱动侧现算 `alignUp(task_size, 16)`"** ✗（用户先提出的更简方案 ✓，讨论后放弃 ✗）：
那个方案**不需要字段** ✓、驱动侧也算得出来 ✓，但它隐含"**帧对齐有上界**" ✗ —— 而 Zig 对任意
`align(N)` 合法 ✓（`@Vector(4,u64)` ⇒ 32 ✓、用户 `Foo align(64)` ⇒ 64 ✓）⇒ 取固定上界**不健全** ✗，
要么 UB ✗、要么新增语言限制 ✗；这与 b1 里否决 `alignedAlloc` 的论证**同型** ✓（当时改用运行期
`Alignment` 的 `rawAlloc` ✓）。代价对比 ✓：**在 `A ≤ 16` 的常见情形下两者开销相同** ✓（都多 8 字节 ✓），
但只有字段能覆盖 `A > 16` ✓。

**硬约束（决定形态的根因 ✓）**：驱动侧**拿不到帧类型** ✗ —— `@Task()` 类型按 actor **签名**参数化 ✓
⇒ 同签名的两个 actor **共用类型、但不共用帧** ✗；且 `@resume`/`@cancel` 常与 `@spawn` **不在同一处** ✓
（`*@Task()` 可能是存下来的 ✓）⇒ 偏移只能**随任务值走** ✓。

**为什么字段叫 `frame_off` 而不是 `frame_align`** ✓：偏移**本身**就是答案 ✓ ⇒ 驱动侧不再复制
"偏移公式" ✓（旧代码正是在 `driveActorInner` 与 `expandSpawnOne` **各自硬编码** `task_size` ✗ ⇒
"两处必须算出同一个值"这一隐患**结构性消失** ✓，且将来在头与帧之间加守卫槽也不会破坏驱动侧 ✓）。

---

## 2. 落地内容 ✓

| 位置 | 改动 |
|---|---|
| `lib/std/ztask.zig` | 新增保留字段 `frame_off: usize`（index 4 ✓，附 why-only 注释 ✓） |
| `z_lower.zig` `z_task_field_frame_off = 4` ✓ | 新常量 ✓ |
| `decodeDriveChain` | 字段数守卫放宽到 `<= z_task_field_frame_off` ✓（头缺字段 ⇒ **decline** ✓，不是 ICE ✓） |
| `driveActorInner` | 删掉常量偏移 ✗ ⇒ **读** head 的 `frame_off` ✓（field-ptr + load ✓，与既有 `state` 访问同范式 ✓） |
| `expandSpawnOne` | 新增 `frame_off = alignForward(task_size, frame_align)` ✓、写入 head ✓、`total = frame_off + frame_size` ✓ |
| `driveActorInner`/`expandSpawnOne` 死码 | 顺带删除驱动侧已无读者的 `DriveDecode.task_size`（字段 + 计算 + 赋值 + 局部 ✓） |
| `tests/spawn-align-request.zig` | 新 pin：`frame_off ≥ head` ✓、`frame_off % vec_align == 0` ✓、**运行期见证**：跨挂起向量局部量的真实地址 16 对齐 ✓ |

**实测证据** ✓（`work/log/run-tests-*/t_spawn-align-request.r.log` ✓）：
```
allocs=1 align=16 task_align=8 vec_align=16 frame_off=32 head=24
ok spawn-align-request
```
⇒ 旧实现 `frame_off = head = 24` ✗（`24 % 16 = 8` ✗ = 错 8 字节 ✓）；现在 `32` ✓，
且**帧内槽位真实地址已自然对齐** ✓（此前只是"声称字节对齐" ✗）。

**水线** ✓：`tests/` **475/475** ✓、矩阵 **156/156** ✓、reject **42/42** ✓ + `gaps=0` ✓ + `audit 0` ✓ +
Data/FieldEnum 锁步 ✓。指纹 `de823c7e…`（= 该次构建 ✓）。

---

## 3. 施工中踩到的坑（都值得记住 ✓）

1. **删一个"只是测尺寸"的调用 = 删掉了它的副作用** ✗✓：`decodeDriveChain` 里
   `const task_size = task_ty.abiSizeSema(...)` ✗ 同时**顺带解析了布局** ✓ ⇒ 删掉后
   `unalignedPtrType(state_union_ty)` 取 `abiAlignment` 撞 `union layout not resolved` ✗
   （编译器 crash rc=134 ✓，由关键词单测抓到 ✓）。修法：显式 `try task_ty.resolveLayout(pt);` ✓
   （注释写明它为何仍然必要 ✓）。
2. **`zig ast-check` 抓到了真死码** ✓：删掉那行使用后 `task_size` 在驱动侧失去全部读者 ✗ ⇒ 连带清理 ✓。
3. **`edit` 工具是整调用原子** ✓：本轮一次调用里 4 条 `oldText` 有 1 条不匹配 ⇒ **一条都没落** ✓
   （没有半成品 ✓）；且行号会随前序编辑**漂移** ✓ ⇒ 锚点要用**读出来**的原文 ✓。

---

## 4. 第二步（真减法 ✗ 未做，已定性 ✓）

**目标** ✓：帧内槽位指针不再声称"字节对齐" ✗ ⇒ 用自然对齐指针 ✓ ⇒ 可退掉部分 `unalignedPtrType`
与槽对齐 tripwire ✓（收益：对齐访存 ✓、帧内 `@atomic*` 正确性 ✓、ARM/RISC-V 不再靠侥幸 ✓、
**用户对帧内局部量取址拿到的指针不再是谎言** ✗✓）。

**侦察结论（本轮 ✓，重要 ✗）**：`unalignedPtrType` 有 **20 个调用点** ✓，且**混着两种语义** ✗：

* **任务头/联合体字段指针**（如 `state` 位于头内偏移 1 ✗）⇒ **本来就真的不对齐** ✓ ⇒
  那里的保守声明**必须保留** ✗（不能"退掉 helper"✗）；
* **帧内槽位**（含参数提升槽 ✓、结果槽 ✓、block/yield 槽 ✓）⇒ 现在**确实自然对齐** ✓ ⇒ 可升级 ✓。

**因此第二步的正确形态** = **逐调用点按真实对齐声明** ✓，而不是删函数 ✓；并且它**已不再是 UB 修复** ✓
（隐患已被 `frame_off` 消除 ✓，槽位只是保守 ✓ sound ✓）⇒ **归属"帧布局 / 按需 spill"批次（路线图 C1）** ✓
一起做 ✓。

**引用的文件** ✓：`z_lower.zig` 的 `unalignedPtrType`（定义 + 20 站点 ✓）、`flatCfgVerifyBody` 的槽对齐 tripwire ✓、
`driveActorInner` 的 `want` 校验（`:4790` 一带 ✓ —— 改一侧必须同步另一侧 ✓）。

---

## 5. 待你确认的一项 spec 措辞 ✗（我不擅改 ✓）

`docs/zpass-final.md:106` 现为 ✓：

> root frame 内存**尾随 @Task() 之后**（@spawn 分配总 size = `@sizeOf(@Task()) + frame_size(f)`）
>
> 2026-09-18 晚更正 ✓：规范已收尾为 `frame_off(f) + frame_size(f)`，其中
> `frame_off(f) = alignUp(@sizeOf(@Task()), frame_align(f))`，并新增“帧对齐不变式”两条（`docs/zpass-final.md` ✓）。
> 上面的引用保留当时的原文 ✓ —— 快照不改写 ✓。

改动后实际口径 ✓：`total = frame_off + frame_size`，其中 `frame_off = alignUp(@sizeOf(@Task()), frame_align(f))` ✓
（即"尾随"不变 ✓，但头与帧之间可能有一段**为对齐而留的 padding** ✓）。**提案** ✓：

> root frame 内存**尾随 @Task() 之后**，起始偏移按帧对齐向上取整（`@spawn` 分配总 size =
> `frame_off(f) + frame_size(f)`，`frame_off(f) = alignUp(@sizeOf(@Task()), frame_align(f))`）

请回 **y**（或给出你的措辞 ✓），我再单独提交这一句 ✓。
