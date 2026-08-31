# Handoff — 2026-08-27 晚间会话（V69 收官 + 测试转正）

> 上接：docs/handoff-20260827-morning.md（V67/V68、快照代际守卫）
> 本文对应提交：`9f44a71f`（V69: 快照守卫根治 + 探针矩阵转正），双矩阵 167 绿。

## 一、本会话主线：work/probe 七 bug 收官

| probe | 场景 | V69 终态 | 归宿 |
|---|---|---|---|
| p8 | `@truncate` 跨挂起 | ✅ **ok: 9**（崩溃→正确值） | `tests/int-trunc-chain-snapshot.zig` |
| p16 | `@bitCast` 快照 | ⚠️ 崩溃已根治，拦截收窄后错值回归 | `tests-bug/probe-bitcast-snapshot-crash-9009.zig` |
| p17 | `const p=&arr; v=p[2]` | ✅ 优雅拒绝 | `tests-fail/fail-ptr-arith-snapshot.zig` |
| p3 | `opt.?.x` | ⚠️ 9009 错值 | `tests-bug/probe-optional-unwrap-field-snapshot-9009.zig` |
| p11 | `try val` | ⚠️ 9009 错值 | `tests-bug/probe-try-unwrap-snapshot-9009.zig` |
| p13 | `@as(u32,small)` | ⚠️ 9009 错值 | `tests-bug/probe-as-intcast-snapshot-9009.zig` |
| p14 | 方法调用 `c.get()` | ❌ link 崩（独立 bug 未修） | `tests-bug/struct-method-call-link-crash.zig` |

其余正例 p2/p4?/p5/p6/p7/p10/p12/p15/p18/p19/p20 全部转正（见 §三）。p9 废案删除。
（p4 enum 是拒绝组：`tests-fail/fail-enum-var-copy-snapshot.zig`）

**tests-bug 在账：5 项**（4 错值形态 + 1 link 崩）。README 有完整推导与路线。

## 二、三个根治细节（Sema.zig）

### 1. InternPool 崩溃根因 → `zDiscardSemaErr`
- `failWithOwnedErrorMsg` 每条消息登记进 `zcu.failed_analysis[owner]`；
  吞错分支（zReanalyzeDependents/zReplayNow）直接 destroy sema.err →
  **map 内悬挂条目** → 错误收集读 0xaa free-fill 垃圾 → resolveFull view() assert。
- 取证铁证：错误列表首条消息 `base_node_inst=0xaaaaaaaa`（free-fill 特征）。
- helper 在吞错的两处统一接线（~L4643 定义）。

### 2. 守卫链识别扩展（p17 生效的关键）
- ty_op 分组下钻：`.optional_payload/.unwrap_errunion_*/.trunc/.intcast/.not/…`
- `.@"try"/.try_cold` → pl_op.operand
- **链尾 `.arg` 判帧根**：M1 双参数化保证 z_fn 内 arg 均为框架自产。
  ⚠️ 不能与 `z_task_arg/z_frame_ptr/z_frame_arg` 字段等值比对——边界重放会
  重新 addArg 并重赋字段（实证 cur=ai1 vs 字段=ai45/47）。
- 顺带发现：`&arr` 无 `.ref` AIR tag，链即帧槽派生展开本身。

### 3. dep/xseg 守卫职责拆分（防误伤支持契约）
- dep 边界守卫只接**纯读形态版**（内存快照）；xseg 即时守卫接 Full 版
  （含 transform：stack_local 必拒、slot 查 zUserStoreBetween）。
- 双向实证：dep 一刀切 → zfn-try-call/slice-fill 误拒（V59 起「实测通过」
  契约破坏）；dep 纯读 → p11/p13 错值放行（9009）。
- **V70+ 路线**：引入框架回填写标记位（边界代码发出的 store 打 tag），
  transform&&slot 脏性 = 用户写排除框架写的精确判定。坐标：
  Sema.zig `zDependentSnapshotDirtyFull` 头注释有完整推导。

## 三、探针转正矩阵（新纪律）

以后不再逐个手跑 zig build-exe——统一：

```bash
./work/build-fast.sh                    # 先重建 stage3
./work/run-all.sh -j8 [keyword...]      # 默认 x86_64 自研后端
./work/run-all.sh --llvm -j8 [keyword]  # LLVM 对照矩阵
```

- 判定语义：`tests/*.zig` 编译+运行 rc==0 = PASS（值对错靠文件内断言！）；
  `tests-fail/*.zig` 编译拒绝 = PASS、编译器崩溃计 ABORT。
- **本次转正的 18 个用例全部带严格断言**（结果不对 @panic / main 兜底判定）。

| 类型 | 文件 |
|---|---|
| tests/ 正例 ×11 | tuple-anon-index-cross-suspend / struct-ptr-field-store / array-dynamic-index-snapshot / comptime-local-cross-suspend / int-trunc-chain-snapshot / defer-zcall-result / if-let-capture-cross-suspend / zcall-chain-result / const-string-index-cross-suspend / while-let-loop-suspend / switch-payload-snapshot |
| tests-fail/ ×3 | fail-nested-struct-field-snapshot / fail-enum-var-copy-snapshot / fail-ptr-arith-snapshot |
| tests-bug/ ×5 | 见 §一 表格（run-all 不扫此目录） |

work/probe/ 已整体收纳删除，勿再引用。

## 四、回家后的继续点

1. **【优先级 1】全量测试断言审计**（用户主任务）：存量 tests/ 中早于本会的
   用例断言情况参差——run-all 只看 rc 不看输出值，凡无 `@panic`/assert 兜底
   的用例批量补严格断言（参照本次转正模板），跑双矩阵验证。
2. **【优先级 2】V70 框架回填写标记位**：关账 tests-bug 四个错值形态
   （p11/p13/p3/p16 的 9009）。
3. **【顺手】p14 link 崩**：ZigObject.zig ~L845 `assert(name.len > 0)`，
   symbol 名空的独立路径，非 Sema 层。

## 五、环境备忘

- HEAD=`9f44a71f`，工作树干净（本 handoff 提交除外）。
- 构建缓存：每次测试前 run-all.sh 自动按编译器时间戳清空
  （项目根 .zig-cache/.zig-global-cache）；手动全清：
  `rm -rf .zig-cache .zig-global-cache && ./work/build-fast.sh`
- 最终验收记录：x86_64 pass=167 fail=0 abort=0；LLVM 同样 167 绿。
- 若遇奇怪静默行为先怀疑**二进制陈旧**：build-fast.sh 输出必须看到
  「==== 构建成功」行（tail 吞错误行的教训，本会话曾浪费一轮取证）。
