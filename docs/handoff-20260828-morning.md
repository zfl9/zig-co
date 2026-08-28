# 交接文档 · 2026-08-28 凌晨（V72 完成 → V73 WIP）

## 一、本轮已收口（V72，commit cccd031 已 push）

用户指示"先检查测试覆盖率（真实 async 构造式/惯用写法），再解 tests-bug"。

### V72 成果
1. **tests-probe/ 探针暂存区建立**（纳入版本控制，用户要求探针不放 /tmp）。
2. **13 个探针四态分拣**（ok+值对 / ok+值错 / 优雅拒 / 崩）。
3. **12 个转正 tests/**（全部带核心值断言）：
   - 嵌套返回值：ret-struct / ret-optional-cross-suspend
   - 同步惯用式：spin-handshake-poll（自旋轮询信号量雏形）
   - **自引用三形态**（用户提示）：selfref-ptr / selfref-pair / selfref-array-slice
     ——**结论：自引用 spill 后正常，无指针重定位问题**（帧提升机制下 local
     alloc 本就分配在帧槽，`&n` 取的是帧内地址，挂起/重放后指针稳定）
   - frame-ptr-stable-across-suspend（帧内指针稳定性）
   - yield-void-bind（@yield() 返回 void_value 可绑定）
   - defer-yield-cross（defer 段挂起实测安全）
   - threadlocal-cross-suspend、inlinefor-yield-unroll
   - comptime-const-arg-alt（fail-zfn-comptime-param 的官方替代方案）
4. **新 bug 发现**：tests-bug/nested-spawn-symtab-crash（z_fn 体内 @spawn →
   链接器 symtab 崩）。
5. **双矩阵 183/183 全绿**（x86_64 + llvm）。

### 探针中被否决的形态（不转正理由）
- p08 原版（&const local 逃逸任务返回）：实测"值对"但依赖帧内存未复用的
  后置条件（UAF 边缘）→ 改造成 frame-ptr-stable（不逃逸版本）转正。
- p13 首版断言算错（3020 应为 320）——修正后 ok。320 是正确语义。

## 二、V73 进行中：p14 + p01（同一病灶，取证链已闭合）

### 症状统一
- tests-bug/struct-method-call-link-crash.zig（p14）
- tests-bug/nested-spawn-symtab-crash.zig（p01）
- 共同终点：`assert(name.len > 0)` ZigObject.zig updateSymtabSize
  （"h.job(992) assigned symbol 1939 but not allocated!"）

### 取证链（QDIAG 插桩实证，全部有日志为证）
1. **p14 最初取证（ec331ca5）"spawn target body 从未入队"结论部分正确**：
   实测 leaf（顶层 z_fn）body 正常入队+分析+updateFunc；**mid/job（含
   @spawn 或被 @spawn 的 z_fn）的 body 排队了但分析失败**。
2. **空名符号身份**：SYM-ZERO 反查（注意 symbol() 是双层索引——
   `symbols.items[local_symbols.items[fake]]`，fake_index 与真下标数字
   撞车，首版反查方法错了）→ **matched nav=992 fake=1939 = z_fn 本身的
   NAV**（不是 std 函数）。
3. **atom alive=true 是 Atom 默认值**（Atom.zig:33 `alive: bool = true`），
   无需"谁置活"的追问。
4. **updateFunc(mid) 从未执行** → codegen_func 从未排队 → analyze_func
   排队✓执行✓但 **analyze-body-FAIL**（AnalysisFail）。
5. **分析失败根因**：z_fn 跨段守卫（zMayFailCrossSegmentUse →
   zSnapshotViolationFail 路径的 `return error.AnalysisFail`，消息在
   !diag 分支被丢弃）——**拦的是 @spawn 结果 / 方法调用结果绑 const
   跨段，而提升机制没覆盖这两种形态**：
   - `c.get()` 的 AstGen tag 是 **`field_call`**（不是 `.call`）——
     scanZCallPromotions 只收集 `.call` → 方法调用从不进 pcalls
   - `@spawn(...)` 的 modifier 是 **`z_spawn_kw`**——不在收集条件 → 不收集
6. **重放短路同样有 field_call 缺口**：analyzeBodyInner 的 .field_call
   case 无 zReplayPromotedCall；且 zReplayPromotedCall 内部硬编码只认
   `.call` tag。

### 已应用的 5 个修复（工作区，未验证收口）
- **修复 A**（Sema.zig zirZSpawn）：`try zcu.ensureFuncBodyAnalysisQueued(func_idx)`
  ——spawn target body 显式入队（幂等，内部去重）。已验证生效：
  mid/job 的 body 开始排队。
- **修复 B**（scanZCallPromotions）：新增 `.field_call` case（收集逻辑
  与 .call 同：auto/never_tail/always_inline + 紧随 validate_const）；
  `.call` case 的 modifier 条件加 `.z_spawn_kw`。已验证收集命中
  （scan-pcall collect zinst=%56）。
- **修复 C**（zirZSpawn 尾部）：调 `zPromotePlainCallResult`——@spawn
  结果入槽 + reload 登记（与 zirCall 尾部同构）。
- **修复 D**（analyzeBodyInner）：`.field_call` case 加
  `zReplayPromotedCall` 短路（防重放段双执行方法调用）。
- **修复 E**（zReplayPromotedCall）：tag 检查加 `.field_call`。

### 当前卡点（未解决）
修复 A-E 后 p14/p01 仍 build rc=134，**panic 形态已变**（不再是 symtab
assert，是更早的 "reached unreachable code"）。最后一次运行日志特征：
promote-call enter 打印 14379 次（其中 std 库 plain fn 的 is_z_fn=false
调用也进钩子——正常但打印噪音大），job 的 %56 promote enter
is_z_fn=true 出现两次（第一次正常 + 重放期一次），随后 panic。
**panic 具体位置未定位**（未抓到栈）。

### 下一步（精确坐标）
1. **抓新 panic 栈**：`Z_CO_QDIAG=1 ./zig build-exe --cache-dir work/tmp/qd/fX
   --global-cache-dir work/tmp/qd/gX tests-bug/struct-method-call-link-crash.zig
   -femit-bin=work/tmp/qd/p14.out 2>&1 | head -40`，或 gdb --args。
   疑点：修复 C/D/E 的组合在重放期或非 z_fn 路径的某个 assert（注意
   zPromotePlainCallResult 在 is_z_fn=false 时立即 return null——理论上
   无害，但要确认 promote 打印后的 panic 顺序）。
2. **验证预期链**（修复生效后的成功路径）：
   cross-suspend REJECT 消失 → v 提升生效 → analyze-body-FAIL 消失 →
   queue-codegen(job) 出现 → updateFunc(job/992) 出现 → 无 SYM-ZERO →
   p14 运行 5006、p01 运行 71。
3. **收口动作**：
   - p14 先加值断言验证（期望 v=5 快照 + c.n=6 → **5006**）
   - 转正：tests/method-call-snapshot.zig（5006 断言）+
     tests/nested-spawn.zig（71 断言）→ 删 tests-bug 两个文件 →
     更新 tests-bug/README.md
   - **全矩阵回归**（修复 B 的 field_call 收集影响所有方法调用 const
     绑定路径，回归风险最高）
   - QDIAG 插桩全部移除后再确认 183→185 绿
4. **插桩清理清单**（按文件；均以 Z_CO_QDIAG 环境变量开关，grep 关键词）：
   - Sema.zig：promote-call enter/miss、scan-pcall collect、
     cross-suspend REJECT、zDiscardSemaErr 的 discard-err
   - Zcu.zig：queue-body
   - Zcu/PerThread.zig：queue-codegen、analyze-body-enter/FAIL/fail-msg、
     runCodegen FAILED
   - Compilation.zig：codegen-skip、codegen-run
   - link/Elf/ZigObject.zig：SYM-ZERO（含反查）、nav-create、
     updateNavCode×2、freeNavMetadata
   - link.zig：link_func FAILED
   - Air/types_resolved.zig：文件头 `const std = @import("std")`（原本
     没有）+ checkType 的 diag 变量与 struct 分支打印（r 变量改动注意
     保留 return r 语义）
5. **修完后的义务**：progress.md 补 V73 章节；两 bug 关账后 tests-bug
   README 置空说明；commit push（443 通道）。

## 三、本会话教训（新增）
- **fn id 每次编译漂移**（cache 状态不同则 InternPool 编号不同）——
  日志对照必须同一次构建的输出，跨构建对 fn id 会得出"反转"假象
  （本会话曾因此误判 owner_nav 反转、绕行 2 小时）。
- **symbol() 双层索引**：ZigObject.symbol(index) 对 local 符号返回
  `&symbols.items[local_symbols.items[index]]`——updateNavCode 拿的
  sym_index 是 fake_index（local_symbols 下标），flush 遍历的 index 是
  真 symbols 下标——两套数字撞车时打印会误导。
- **Atom alive 默认 true**——"atom 活着"不代表有人置活。
- **zig 0.15 的方法调用是独立 ZIR tag（field_call）**——所有按 `.call`
  编写的机制（收集/重放/守卫）都要检查 field_call 变体；@spawn 的
  z_spawn_kw modifier 同理。这是本会话两个功能缺口的共同根因。
- **分析失败的函数会以"半成品 NAV"进链接**（updateFunc 缺席 → 空名
  符号 → symtab assert 崩）——守卫拒绝本应表现为干净的编译错误，
  却变成链接器崩溃。收口后可考虑：z_fn body AnalysisFail 时同步
  记 compile error（这是独立的健壮性改进，未实施）。

## 四、环境备忘
- 构建：`./work/build-fast.sh`（日志 work/log/build-fast-*.log）
- 用例编译：`./zig build-exe --cache-dir work/tmp/qd/fX --global-cache-dir
  work/tmp/qd/gX <file> -femit-bin=work/tmp/qd/X.out`
- QDIAG 开关：`Z_CO_QDIAG=1`（全部插桩统一开关）
- push 通道：`git push origin master`（2026-08-28 起；此前 SSH 22 被断曾用
  443 IP 直连 `ssh://git@20.205.243.160:443/zfl9/zig-co.git`，现已恢复 origin）
- 矩阵：`./work/run-all.sh -j8`（x86_64）/ `--llvm -j8`（llvm）
- V72 基线：183/183 双绿（commit cccd031）；工作区 V73 WIP 未回归验证
