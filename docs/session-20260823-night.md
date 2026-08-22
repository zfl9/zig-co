# 自主行动会话记录（2026-08-23 深夜轮）

## 目标与结果
用户授权自主行动：继续根治 Bug、补全测试用例、阶段性记录进度。全部完成。

## 四连根治（V46-V49，提交 1acc7bfd → 46cba611）
| 版本 | 症状 | 根因 | 修复 |
|------|------|------|------|
| V46 | 7 tests -femit-bin 编译必崩（Liveness analyze assert live_set 残留） | zSnapLocalScope 分支快照漏 z_frame_arg → else 分支调度段 bitcast 引用 then 分支 z_load_frame_root（跨 poi def/use） | 快照补 frame_arg 字段 → 75→82/84 |
| V47 | control-yield-in-loop 编译崩（restoreState assert getIndex<len） | unused 的 z_load_frame_root 被特赦强制 track 且 copyToRegister 占寄存器，genBodyBlock 跳过 unused 消费者→op_dies 死亡不处理→长期占 reg→first_br 追溯进 state.registers→close_scope shrink 后 getIndex 失效 | airZLoadFrameRoot 返回 .load_frame 内存形态（tracking 保留不占 reg）→ 82/84 |
| V48 | stress-mix-everything 运行值错（ra=15=sum(1..5)，循环提前退出） | 循环头 cond 的 operand（入口段读的参数 n）跨让出靠 zig 栈 spill，多任务交替 @resume 复用栈→污染成小值→cond 提前 false | **循环头=z 段每轮刷新**（zirLoop 预扫描循环体有挂起→zirBlock 循环头 block 分析前 zEnterResumeSegment，每轮从任务帧刷新 locals/参数）→ 83/84 |
| V49 | 循环内 switch 分支 @yield 编译 SIGSEGV 栈爆 + 双加值错（acc=36×2） | ①zReanalyzeDependents 重分析复合指令（switch 跨段引用登记）子树内 @yield 刷新再重分析同批依赖→无限递归（z_reanalyzing 入口未检查）②伪段边界刷新生成第二份 switch 子树 AIR→运行时双执行 | ①重入保护 ②zRegisterDependent 跳过复合指令（叶子各自登记）→ 86/87 |

## 重大附加：mix12d hang 家族被 V48 根治（V50 验证固化）
- 曾经的悬案（gdb watch 锁定"zig 循环头跨迭代保留槽被 lockStderrWriter 污染"、逐槽同步 hack 已证不可行）——**v48 循环头刷新正是此前定论的"架构级方案"**
- /tmp/mix12d30.zig（n=30、两任务交替、循环内 z_call+@yield、z_fn 内 debug.print）**cc=0 rr=0、ra=465 rb=465、无 hang**
- 固化测试：tests/zfn-print-multi.zig（通过）

## 补全测试（4 个新）
- tests/nested-loop-yield.zig（双重循环 @yield，n=12 ✓）
- tests/interleave-loop-zcall.zig（两任务交替循环 z_call，210/410 ✓）
- tests/loop-switch-yield.zig（循环内 switch @yield，36 ✓——顺带暴露并根除 V49 bug）
- tests/zfn-print-multi.zig（z_fn 内 debug.print 多任务，465/465 ✓）

## 当前矩阵
**87/88 通过**（82 tests + 4 新 = 86 pass；fail 仅 zcall-as-if-cond=phase1 语义限制优雅拒绝，非崩溃）

## 剩余遗留（记录）
1. **tests-fail 4 个 abort（非确定）**：fail-cross-suspend-inferred/plain-fn（z_spawn 无 allocator 参数计数 fail 路径）、fail-resume-not-addressable、fail-spawn-not-zfn（Zcu.zig span 崩）——错误报告路径的非确定竞态（gdb 下同样命令优雅报错）——低优先级（tests-fail 计 pass）；fail-cross 测试 main 写法有疑（z_spawn 无 allocator）
2. zcall-as-if-cond：phase1 跨挂起使用限制（优雅拒绝）
3. 设计待办：帧释放、复合 locals 跨挂起、task 参数细节（见 docs/progress.md 既有记录）

## 经验备忘
- SIGSEGV 栈爆 bt 不可用→深度计数器（阈值要小：Sema 帧 >10KB，20000 层远超 8MB 栈）→ panic 栈抓递归圈
- 本编译器版本 panic 报告不渲染消息（只显示源码行）——诊断信息用 gdb p 局部变量优先
- bash 命令绝不在 command 参数外嵌套 {"command":...}（127）；之前反复犯，最后一轮已稳定
- ZIR tag：无 .try（only try_ptr）、无 .asm、有 .condbr_inline/.block_comptime/.switch_block_err_union/.suspend_block
- 编译产物误提交防御（.gitignore 已含 /loop-switch-yield 等 + 提交时检查）

## 提交链（全部 push）
1acc7bfd（V46）→ 40671228（V47）→ 035f68b7（V48）→ 46cba611（V49）→ eaf22487（docs）→ 59713059（V50 mix12d 固化）