# z-pass 全新开始里程碑（2026-09-04）

> 分支：z-pass @ 4f9203a4（work/zig-src = 纯上游 0.15.2）
> master 冻结保留旧架构全部资产（334 tests 全绿时代），可随时切回

## 1. 已完成

- [x] z-pass 分支 work/zig-src **重置为纯上游 0.15.2**（45 个 z 扩展文件还原，15a2fd51 基线）
- [x] 保留 CMakeLists/build.zig 构建适配（无 tag fallback 版本逻辑）+ 根基建 + tests/docs
- [x] 清旧缓存 + cmake 全流程干净重建（zig1.wasm → zig2 → stage3，纯上游自举链）
- [x] 验证：stage3 = `0.15.2+ztask.4f9203a43`（0 z 字符串）；普通 Zig 编译正常；
      z 语法被优雅拒绝（`expected ',' after field`，0 abort）
- [x] run-all.sh 基建可用：旧 z tests 全编译失败（fail=322 预期），tests-reject 待适配

## 2. 当前状态

- 322 tests/ + 14 tests-reject/ = 旧架构 spec 资产（描述期望的 z 行为），**保留不删**
- 编译器：纯上游，无任何 z 语义
- 测试矩阵：pass=0 fail=322+（预期，等新架构逐步实现复活）

## 3. 下一步（全新设计，从零实现）

按 `docs/sessions/2026-09-04-zpass-blueprint.md` §4 施工顺序，从零实现独立 z pass：
1. 语法层：z_fn/z_call/@yield/@spawn/@resume/@task/@cancel 的 tokenizer/AstGen/ZIR（最小）
2. Sema 最小侵入：z_fn 类型识别 + 原语发射（fail 化兜底）
3. z_lower.zig 独立 pass：AIR 层 size 回写 + AIR 层 lowering z 原语/AIR 重写
4. 逐步复活 tests（一个语义一批测试）

## 4. 纪律（定案）

- 删除分批小步（ast-check 每步），最后 build 验证
- 新架构 = 独立 PASS，对上游最小修改/侵入/耦合
- 语法层收敛优化；Sema 最小侵入；lowering 全在 pass
- master 随时可切回对照
