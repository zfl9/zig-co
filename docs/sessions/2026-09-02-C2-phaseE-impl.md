# 会话交接（2026-09-02 晚，Phase E 方案 X 实施中）

## 基线
- 分支 `z-architecture-lazy-frame`，HEAD `9859ae5d`（已 +2 commit），`7fa5cce9` 拉取后本地推进中
- 矩阵：**328 pass / 0 fail / 0 crash**
- 编译器：`work/zig-src/build/stage3/bin/zig 0.15.2+ztask.9859ae5d8`

## 已提交（本会话）
- `e85ba475`：探测登记表 `z_fn_probe_const_tys`（Zcu，{func → {zinst → Air ty}}）+ helper
  `zProbeRecordConstTy`（pending 才写）+ 3 登记点（zirCall/zirZSpawn/zirTry 尾部）+ 清残留
- `9859ae5d`：scan plain 段查表（fallback 保留）；撤销 validate_const 登记（errname 教训：
  error_name 等特殊指令探测 Air 折叠 interned 常量，typeOf 与用户可见类型不一致）

## 未提交修正（关键 bug：登记点前移）
- **教训**：登记点必须在 `zPromotePlainCallResult` **之前**——探测期查的是占位帧
  promotions 表（占位 scan 用 fallback 已填）→ promote 命中即 return → 登记被绕过 →
  探测表实际是空的（2a 的 328/0 全靠 fallback 兜底，查表未生效）
- 前移后（zirCall/zirZSpawn/zirTry 三处）：build + 全量 328/0，ZFN_DEBUG_PHASEE
  **全量零 miss**（探测登记覆盖 100% pcalls 候选）
- 待提交：git diff = 登记前移 + scan 注释更新

## 2b miss-skip 尝试失败（已回退）
- 曾试"表 contains 但 key miss → 跳过候选"（假设探测未达 = 正式趟不可达）
- 5 例回归（alloc-free-cross/methodchain-arena-cross/nested-spawn-two-level/
  plain-call-cross-suspend/zfn-calls-plain-fn）：l0 缺失 + 类型错
- 根因（部分）：登记绕过 bug 致探测表空 → scan miss-skip 全跳 → 槽序错乱
- **结论**：miss-skip 方向存疑（词法收集 vs 分析序差异），先回退 fallback 保留；
  若将来要 skip，需以"登记 100% 覆盖"为前提重新评估

## 下一步（按序）
1. 提交登记前移修正（328/0 + 零 miss 实证已具备）
2. snap 段（validate_const 链）替代评估：errname 教训后不能无条件登记 vc 值类型；
   候选判定保留 scan 链下潜（结构判定），类型源逐步换（field_call 根 ret ty 等）
3. 删推导树死代码（plainCallRetTy/fieldCallRetTy 若 plain 段不再 miss fallback——
   注意占位 scan 仍需要 fallback，只能删"真帧 scan 不触达"的部分）
4. 术语改名 lift→frame-spill（最后机械步）
5. 文档收尾 + push

## 纪律
- 纯注释/打印改动不跑全量（挑样本）；行为改动才 build + 全量
- build 前 git diff 自审；/tmp 禁用；dump-zir 禁用（OOM，用 ast-check -t）
- 日志：work/log/；测试探针 tests-probe/；tests/ 不可动

## 验证命令
- 全量：`bash work/run-all.sh`（328/0）
- 带覆盖率：`ZFN_DEBUG_PHASEE=1 bash work/run-all.sh`（PHASEE-MISS 打印，需先在
  scan plain 段加临时打印——已移除，如需重加在 maybe_ty 计算后）
