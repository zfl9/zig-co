# 去 liveness 后原生化路线图（2026-09-08，91/29/0/0 基线）

> 前提已落地（`61a7becf`）：LLVM 跳过 liveness＋verifier 常开＋两文件 revert。
> 本路线把“为过 liveness 而写的代码”换成原生 LLVM 形态（flat label＋直接跳转，
> 动态派发才走 indirectbr）。

## 一、通读定性（z_lower.zig 6239 行＋review §8.3）

| # | 写法 | 出处 | 定性 | 处理 |
|---|---|---|---|---|
| 1 | params 取帧（arg→frame load 改写） | leaf 1142／comp 3302 | **ABI 承重**：resume 重调用户参数位 undef，必须走帧 | 留，仅改注释 |
| 2 | prologue 地址提升（casted/pc_ptr/base 顶层） | leaf 1132／comp | **支配承重**：LLVM 要求 def 支配 use | 留，注释 liveness→支配 |
| 3 | entry anchor（body[0] 悬空 blockaddr） | 增量 2 | 已自然消亡（零悬空发射） | 无需动 |
| 4 | Liveness/Verify z_ 臂（+150） | 上游两文件 | 死代码 | 已 revert（+9 不变量臂） |
| 5 | **静态跳转全走 select+indirectbr+ids** | 全部 emitter | **liveness-only**（D-flat 为 mirror 数学服务） | P3/P4 原生化 |
| 6 | leaf param“used 才合成”整轮 find 扫描 | leaf 1152 | liveness 时代怕死代码 | **P1 已删**（本刀） |
| 7 | appendCondBr mirror 契约（重入臂 br 结尾） | LowerWriter | 一半 liveness、一半结构正确 | P4 后重评（结构部分留） |
| 8 | 4a load-back／4d 帧链／spill 严格标量 | comp 发射 | **帧持久＋支配承重** | 留 |

核心判断：**唯一动态跳转是 entry pc 派发**；suspend 是 bare ret；其余
（yielded/done 判、then/done/exit/cont/join/sink/pre/RSEL）全静态——
今天它们都经过 select＋取址＋间接跳＋ids 表，全可直连。

## 二、P2：自建结构断言（review §8.5-#2，Verify 替代品）✅ 已落地证伪（2026-09-08 晚）

分工：引用完整性归我们（线性一遍），SSA/支配归 LLVM verifier（天然覆盖）。
- 时机：`lowerFnBody` 尾（plant＋drive/spawn splice 全完后），成功／失败路径都跑
  （失败路径不断言残留 marker——门拒形状本就允许残留，只断言**成功路径**）。
- 内容：①主 trivial 可达体（main＋block/loop 嵌套＋cond 双臂，复用定位器 DFS）
  内一切操作数 ref：常量／arg／体定义三者必居其一，否则 fail-loud（bly／prev-seg
  孤儿类当场抓）；②可达体内零 `z_yield/z_call/z_resume/z_spawn/z_task` 残留。
- 非目标：不做支配精查（verifier 覆盖真支配违例），不做死代码分析。
- 落地修正（关键）：初版“成员检查”漏过 prev-seg——flat 区 use-before-def 到不了
  verifier，直接死 codegen（null 值）。补**顺序检查**：真发射序 DFS，def 必须先行
  （合法 AIR 恒成立）；seen 单调不清零（引用已算出值即可发射不崩）＋结构引用
  （br/repeat）只查成员。RefWalker 加 `verify` ctx（infallible，复用全 tag 覆盖）。
- 配套**快照＋回滚**：ZSnap（tags/datas/extra 全拷）＋失败即 restore＋drop frame 登记
  ——非成功（false 或断言挂）一律恢复 lowering 前状态，marker 残留→TODO。
  改写前置门原则的制度兜底（孤儿变异永不外泄）。
- 证伪记录：禁 tail 门→bly 孤儿被回滚转干净 TODO（原地崩）；禁 early 门→prev-seg
  `dangling use at store %75` 点火回滚转 TODO。两门恢复后矩阵 91/29/0/0。

## 三、P3：新原语 ✅ 已落地（2026-09-08 晚，`71a928d0`，14 文件 +98-9，矩阵不动）

- `z_br`（ty_pl＋ZBr＝ZLabel 别名）＋`z_condbr`（pl_op＋ZCondBr{t,f}），双 noreturn；
  Air.Tag/载荷/typeOf/mustLower＋Legalize 透传＋print writers＋types_resolved＋
  RefWalker 入组＋Liveness/Verify/arch/c/aarch64 穷尽臂＋airZBr/airZCondBr
 （`wip.br`／`brCond(..., .none)`，incoming 记账同 indirectbr）。
- handler 落地时无发射方（死代码过渡），由 P4-station-0/1 活体验证。

## 三、P3：新原语（零行为改动）[原文存档]

- `z_br(label_id)` → `builder.br`（~6 行，对标 airZLabel 的 goto 语义）。
- `z_condbr(cond, t_id, f_id)` → `builder.condBr`（~10 行）。
- 配套：Air.Tag＋载荷 struct、Legalize 空臂、print 臂、types_resolved（noreturn／void）、
  **RefWalker 臂（关键：缺臂则门全拒）**。
- 后端复用 `zGetLabelBlock` 懒建（前向引用已合法）。矩阵须纹丝不动（91/29）。

## 四、P4：emitter 逐站迁移 ✅ 发射侧收官（2026-09-08 晚，每站独立矩阵 91/29/0/0）

- station-0（`b657609c`）：leaf R 臂 exit→z_br（臂改写＋直线双形，airZBr 活体）。
- station-1（`75cdb6e2`）：loop 站 yielded 判 select 四件套→z_condbr＋DONE 尾→z_br。
- station-2a（`91c3f9bb`）：leaf 残留 DONE×2→z_br。
- station-2b（`fb69f333`）：comp D-inner→condbr＋4 纯静态尾→br。
- station-2c（`8878aea2`）：comp select 清零（pre-chain/RSEL/站尾/cancel/R 判→condbr）。
- 收官态：合成 select 零残留；indirectbr 仅剩 leaf:1289／comp:3439 两个真 entry 派发；
  `z_blockaddr` 仅剩存 pc 算术＋dispatch 基址。drive/spawn 门卫为 Sema 原生 cond_br（保留）。

## 四、P4：emitter 逐站迁移（每站独立矩阵）[原文存档]

顺序（由小到大）：leaf 挂起臂（then/done）→ comp 站点（yielded/done 判→condbr；
exit/cont/done/join/sink→br）→ drive/spawn 门卫跳转 → loop（CONT/EXIT/DONE）→
5b RSEL select→condbr。entry 派发 stable indirectbr，ids 表缩到纯动态集。

## 五、P5：删死械 ✅ 部分落地（`b6c928fe`，零功能）

- 注释扫雷（D-flat mirror 遗迹→结构语言）＋appendZIndirectBr 铁律制度化
  （仅 entry 动态派发可用，静态目标禁单例 ids）。
- ⏸ ids 缩纯动态集延后：S/pre id 仍被存 pc（R0→S 经 dispatch），需全站 pc 值审计；
  收益仅 indirectbr 元数据瘦身，留待拆分（§2-#3）时顺手做。
- 📐 拆分开题决议（量体：plant1b1 2596 行占 40%、lowerLeaf 1110 行）：暂不开。
  纯搬运零收益＋回归风险；拆分服务 port 可读性，须在功能线冻结后做。
  顺序：P4 关账(104/13)→Release 全量→拆分→port。
- §2-#1 更正：旧机删除已兑现（`c83ae8bb` -1192，P3-3），非剩余项。
- 审计回执（2026-09-08 晚）：改名 `z_blockaddr`→`z_labeladdr` 已执行（`b377c588`，
  14 文件 53/53 对称零行为，矩阵不动）；审计②疑似死 blockaddr（z_exit_addr）
  已清（`1031a68f` 实锤删除）；审计①R-head 重派生冗余接受，进 phase-2 待办
  （prologue 值复用，O0 可见，O2 自收）。

## 五、P5：删死械（关账条件）[原文存档]

静态目标的 `z_blockaddr` 物化、select 合成、ids 装配、appendCondBr mirror 契约中
liveness 专属半（重评后）、`@ptrCast` 现取点顺带收敛。目标：plant1b1 显著瘦身，
为 P4 关账后拆分（review §2-#3）铺路。

## 六、linker C 落地记（2026-09-08 晚，review §12.4 收官）

- 内容：dev.zig `llvm_only` 加 linker 开关（`.lld/.macho=>true`，其余 8 个
  `*_linker=>false`，MachO 按 §12.6 保留）＋Config.zig `use_lld` 跟随后端
  （`if (use_llvm) break :b true`，旧缺省 `break :b use_llvm` 的硬化版；
  exotic 无 LLVM 目标仍走下游 graceful 路径）。总 +21/−0，无文件删除。
- 取舍记录：初版无条件 `break :b true` 废弃——① Zig 报不可达代码；
  ② m68k-elf 类目标（有 LLD 支持、无 LLVM 支持）会被误强制 LLD。
  以 `use_llvm` 为条件即根治，且与 use_llvm 镜像注释同构。
- 验证：矩阵 91/29/0/0 纹丝不动；nm 实证 `Elf/Coff/Wasm.flush/open` 全零、
  `MachO.flush/Lld.flush` 存活；stage3 `81M→70M`（约 −11M）；
  `-fno-lld` 显式传照样静默出二进制。Wasm 残留 65 text 符号全系泛型容器
  dbHelper（挂存活 wasm 目标文件格式类型，非链接逻辑；§12.7 per-decl 粒度
  预期内，不追）。
