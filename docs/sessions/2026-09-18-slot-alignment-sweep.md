# 帧槽对齐声明收敛（C1 批次，2026-09-18 下午 ✓，`60e10144` ✓）

## 1. 问题

`z_lower` 里所有"指向帧内/任务内存储"的指针类型一律声明成 **字节对齐**（`*align(1) T` ✓，原 `unalignedPtrType`
✓，后改名 `byteAlignedPtrType` ✓，21 处 ✓）。当初的理由是真的 ✗：帧基址可能落在自身对齐之下。

`90c80a5b`（`frame_off` ✓）+ `3e54b859`（`spawn_alloc` 带对齐实参 ✓）之后这条理由消失了 ✓：

* 分配基址对齐 = `max(alignOf(@Task()), frame_align(f))` ✓（b1 ✓）；
* 帧偏移 = `alignUp(@sizeOf(@Task()), frame_align(f))` ✓ ⇒ **帧首天然对齐** ✓；
* 帧类型走 `ip.getTupleType` ✓（自动布局 ✓）⇒ 字段偏移本就自然 ✓ ⇒ **帧内槽位地址全部自然对齐** ✓。

继续声明字节对齐的后果 ✗：LLVM 认为该指针对齐只有 1 ✓ ⇒ **原子操作与向量访存被当作非对齐访问** ✗ ——
x86 无害 ✓，**ARM / RISC-V 致命** ✗（且用户对帧内局部取址拿到的指针仍与语言承诺不符 ✗）。

## 2. 方法：先翻检验器，让它把缺站点一个个点名 ✓

不手工分类 21 处 ✗（分类错 = 非 x86 上静默 UB ✗）。改为：

1. 把 `flatCfgVerifyBody` 里那道槽对齐 tripwire 从 **"必须字节对齐"** 翻成 **"必须自然对齐"** ✓；
2. 构建 + 跑全量 ⇒ 检验器把**还没升级**的站点全部**响亮**报出 ✓：

   ```
   decline step=emit-verify-slot-align tag=struct_field_ptr   594 处
   pass=3 reject=480 ...（无 crash ✓ 无 runfail ✓ 无 compile 失败 ✓）
   ```

   ⇒ 失败模式是**优雅拒绝** ✓（不是错码 ✓），而且**这就是完整清单** ✓（比人眼强 ✓）；
3. 用唯一认可的 `work/tools/rename-identifiers.py` 把定义 + 全部调用点改名 ✓（21 处替换 ✓）；
4. 把 helper 体从 `align(1)` 改为自然对齐 ✓（`.flags = .{}` 缺省 = 自然 ✓）并重写文档注释 ✓；
5. 重跑 ⇒ `emit-verify-slot-align` **归零** ✓、tests **483/483** ✓。

**可复用的方法** ✓：当某个不变量刚变成"构造上为真"时 ✓，把检验器**先翻成更强的形态** ✓ ⇒ 它替你枚举所有
尚未迁移的站点 ✓，且枚举结果是**响亮的**、不是静默的 ✓。

## 3. 反向钉住不变量 ✓

`flatCfgVerifyBody` 现在要求**每个帧派生指针都是自然类型** ✓ ⇒ 未来若有人再去掉 `frame_off` 的 padding ✗、
或把某处写回字节对齐 ✗，会**当场 decline** ✓ 而不是把过声称漏到后端 ✓。

覆盖范围 ✓：`struct_field_ptr` 且基址 == 帧基址 ✓（`frame_access.casted_idx` ✓）+ 结果指针 ✓
⇒ 帧内槽位、子联合体槽、spill 槽、block/station/yield 槽、参数槽全覆盖 ✓。

## 4. 水线（本机实测 ✓）

* tests **483/483** Debug ✓ + **483/483** ReleaseFast（里程碑 ✓）；
* 形状矩阵 **156/156** ✓，帧字节 **零变化**（合计 8932 ✓ / 均值 57.3 ✓ / 最大 112 ✓ / 非零 156 ✓，`align_max=16` ✓）；
* reject **41/41** ✓ + 守卫覆盖 `gaps=0` ✓ + 注解 ✓ + Data/FieldEnum 锁步 ✓；
* `tests-probe/` 只剩 README ✓、`tests-bug/` 0 ✓。

## 5. 遗留（C1 批次）

1. **C3 投递唯一化** ✗（删"单一消费者直投"快路 ≈ 百行 ✓，代价 = 每个站结果都占帧槽 ✗）—— 用矩阵实测拍 ✓；
2. **保险 B（字节扫描）的取舍** ✓：① 保留宽版 ✓（4.9% ✓）；② 收窄到"更晚段" ✓；③ 让 visitor 覆盖可证 ✓
   （见 `docs/sessions/2026-09-18-c1-alloc-census.md` §4-§5 ✓）；隔离探针需"每条指令都能被 visitor 分类"的函数 ✓；
3. ~~C2 剩余半（按类型对齐分配 Task+帧 ✓）~~ **已全部落地 ✓**（b1 ✓ + `frame_off` ✓）。
