# 会话交接（2026-09-02 深夜，Phase E 方案 X 完成推导树清除）

## 基线
- 分支 `z-architecture-lazy-frame`，HEAD `d590c83c`（已 push 至 `63b4a40e`，之后 +4 commit 本地）
- 矩阵：**328 pass / 0 fail / 0 crash**
- 编译器：`./zig`（软链 → work/zig-src/build/stage3/bin/zig）

## Phase E 方案 X 完成（本会话核心）

### 目标
删除 scanZCallPromotions 的 ZIR 静态类型猜测推导树（~800+ 行，用户定性"ZIR
期类型猜测/强行介入 Z 语义"= 架构错误）→ 类型一律来自探测趟的 Air-concrete
事实表。scan 保留结构收集（词法窗口/链下潜/事件序/槽序）。

### 提交链（本会话 8 commit）
1. `e85ba475` 探测登记表 z_fn_probe_const_tys（Zcu 级 {func→{zinst→ty}}）+ 3 登记点
2. `9859ae5d` scan plain 段查表（初版）；撤销 validate_const 无条件登记
   （errname 教训：error_name 折叠常量 typeOf 与用户可见类型不一致）
3. `63b4a40e` 登记点前移至 promote 钩子前——探测表真正生效（初版登记被
   占位 promote 命中短路绕过，表恒空假 328/0）；ZFN_DEBUG_PHASEE 全量零 miss
4. `bf7cf46b` 探测期登记 validate_const 绑定值类型（zirValidateConst 开头，
   并存验证 328/0）
5. `880b9592` 快照段类型改查探测表——validate_const 段瘦身为结构追根
   （alloc/param/field_call/bin/block 根判定）+ appendSnap 查表（328/0，
   净删 144 行）；修复链中 bitcast/as 用 pl_node+extra（曾 SIGABRT）
6. `606a6f93` plain 段 fallback 删除——纯查探测表（328/0）
7. `d590c83c` **删除推导树 1117 行**（328/0）：
   - scanZFnLocals / zInferredLiftTy / zCallResultTy / zStaticInitTy /
     zExprStaticType / zSnapDestTy / zirIsCmpExprTag / ZSnapLeaf /
     ZBlockSnapCtx / zBlockSnapCb / zBlockSnapTy / zBlockBreakOperandTy /
     zSnapOperandTy / zSnapLeafTy / containerElemTy / plainCallRetTy /
     zFieldCallObjTy / fieldCallRetTy / zGenericMethodRetTy /
     zirStructMethodRetTy + scan 内 alloc_tys 登记机制
   - 保留：zirIsBinExprTag（结构追根判定）、hasLaterEvent、appendSnap

### 最终 scan 架构（干净版）
- **结构收集**（ZIR 词法）：zcall 事件序 + pcalls 候选（call/field_call/
  try 窗口）+ snaps 候选（validate_const 链结构追根到 alloc/param/
  field_call/bin/block）+ hasLaterEvent 跨段判定 + 槽序（zcall→plain→snap）
- **类型**：全部查 z_fn_probe_const_tys（key = call/try/spawn inst 或
  vc_inst；探测趟登记 typeOf）。miss（占位 scan 表空）→ 无槽
- **推导树零残留**

### 关键教训
- 登记点必须在 promote 钩子前（探测期占位表命中短路 return）
- validate_const 无条件登记折叠常量类型不可信（errname）——scan 结构
  判定不收纯值形态（error_name 等），表条目永不消费，安全
- 占位 scan（探测前）表空 miss → 跳过是安全的：探测期 promote 查空表
  miss、Air 丢弃无害；真帧 scan（探测后）表满全收
- ZIR data 是 tagged union：bitcast/as_node 是 pl_node+extra（Bin/As），
  load/resolve_inferred_alloc 等是 un_node——混用即 SIGABRT
- 删死代码要逐簇小步（一次删 24 区间曾误删），删完 ast-check 快速验证

## 待办（下一步）
1. **文档**：更新 phaseE-design.md 状态（已完成）+ 本交接；commit + push
2. **术语改名 lift→frame-spill**（独立机械步，最后做）
3. 回看 tests-bug 8 项与 P4 z_call 泛型在账状态
4. C3（Header 单头/canceling/state 五态）代码落盘
5. AstGen z_fn 隐式参数后移（docs/discussions/2026-09-02-astgen-zfn-hidden-params.md）

## 纪律提醒
- run-all 直接跑（自带汇总），加 2>&1 | tail 截断；kw 过滤用
  `bash work/run-all.sh snapshot`；不用 -jN
- 纯注释改动挑样本；行为改动 build + 全量
- 删代码用 edit 或小步 python（逐簇），删完 ast-check 验证
- 项目根 `./zig` 是编译器软链
- 禁止 /tmp、dump-zir
