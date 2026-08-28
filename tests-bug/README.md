# tests-bug —— 在账 bug 铁证（run-all.sh 不扫描本目录）

每个文件是一个已定位/待修 bug 的最小复现。修复并验证后：转正 `tests/`
（带严格断言）并从本目录移除。

## 当前状态（V75 后）：**13 文件在账**
### V75 收口（-4）
- **转正 3**：errunion-param-cross / optional-param-cross / errset-merge-cross
  （catch/orelse 块家族根治：立即重放 + 块快照提升）
- **归档 tests-fail 1**：union-param-cross → fail-union-switch-const-bind
  （codegen 崩 → 优雅拒绝；switch 捕获臂 payload 类型 scan 期推不出，
  改写指引 var 显式逐臂赋值）

### 第三批 5 新账（comptime 分支 / catch 引用污染 / 结果槽类型 / 上溢 / 嵌套容器）
- **comptime-if-cross**：z_fn 内 `if (comptime c)` → 编译器 panic
  （reached unreachable code，与 p06/p10/p12 疑同崩点）
- **errset-merge-cross**：错误联合 local 的 catch 解包绑定跨挂起 +
  随后写源 local → **静默错值 58 vs 42**（绑定疑似 payload 引用
  而非值，写后污染）——最严重形态优先修
- **errset-error-path**：帧结果槽类型跟随返回表达式；错误路径=
  错误联合、成功路径=裸 payload（与声明返回类型不一致）
- **upcast-cross**：跨段值变换（u8→u64）在 @yield 处 integer
  overflow——帧保存/重放 hidden 代码窄类型重算
- **nested-generic-cross**：嵌套 ArrayList yield 后 append SIGSEGV
### 第二批 2 新账（const-deref-binding / nested-generic 详见下）
### 第一批 4 新账（p06/p10/p12 编译器 panic + p14 运行段错误，详见下）

###（保留原分段标题）

### const-deref-binding（编译期类型错乱，新）
z_fn 内 `const v = <@ptrCast 指针>.*` 拒绝（expected '*u8', found 'u8'），
**无 @yield 也触发**（plain fn 同码正常）——z_fn const 绑定路径对跨类型
指针 deref 误判，非跨段问题。

### nested-generic-cross（运行期段错误，新）
ArrayList(ArrayList(u8)) yield 后 outer.append 崩（SIGSEGV 0x30）；
与 p14 StringHashMap 同源嫌疑（容器重放损坏），单层 ArrayList 正常。

### 同一批（4 新账）

### p06-atomic-load-cross / p10-frameaddr-cross / p12-errtrace-cross（编译器 panic）
@atomicLoad / @frameAddress / @errorReturnTrace 跨挂起 → 编译期
SIGABRT "reached unreachable code"（三例同一 panic 形态，疑同崩溃点）。
期望终态均为正常跑通（6 / 1 / 5）。

### p14-string-hashmap-cross（运行期段错误）
StringHashMap local 跨挂起编译通过，运行在 @yield() 行 SIGSEGV(0x0)；
ArrayList 同形态正常 → 容器多 slice 字段与帧提升/重放交互待查。

### nested-spawn-symtab-crash.zig（V73 编译期已修 → 运行期死循环转在账）

- **已修部分**：原 symtab 崩（z_fn 体内 @spawn → 分析失败 → 半成品 NAV →
  空名符号 assert）。V73 修复 A-G 收口后编译期全链通过。
- **当前症状**：编译成功，**运行死循环**（while (@resume(...)) 不退出，
  rc=124）。子任务完成信号（yield→完成）传播语义待查。
- **下一步**：运行期取证（yield 信号值 / 帧段切换 / leaf 第二段 return 的
  完成信号是否正确回传 mid）。

## V73 收口清单（已出账）

| 原 in-bug 用例 | 终态 |
|---|---|
| struct-method-call-link-crash.zig | ✅ 修复 → `tests/method-call-snapshot.zig`（ok: 5006） |

修复三件套（field_call 变体——zig 0.15 方法调用是独立 ZIR tag，所有按
`.call` 编写的机制都要查 field_call 变体）：
1. `scanZCallPromotions` 收集 `.field_call`（与 .call 同判据：modifier +
   紧随 validate_const 窗口放宽至 16——args body 内联 inst 占中间槽位）
2. `fieldCallRetTy`：obj 值指令→struct→field func ret ty；数据字段查
   fieldType，方法查 ZIR 反查（下条）
3. `zirStructMethodRetTy`：扫描期方法 nav 未创建（lazy decl 分析），
   从 struct 声明期 ZIR（struct_decl extra decls body）反查
   declaration → value_body → func ret_ty

同批：@spawn 收集两跳（validate_const(try(call))）+ plainCallRetTy 的
z_spawn_kw 分支（spawn 结果类型 = error{OutOfMemory}!*Task，非 callee
ret ty——提升槽存完整错误联合，try 依赖重放链式刷新）。

## 历史账本（V69：4 项全部已在 V71 收口，详见 git log）

- probe-bitcast-snapshot-crash-9009 / probe-optional-unwrap-field-snapshot-
  9009 / probe-try-unwrap-snapshot-9009 / probe-as-intcast-snapshot-9009
  ——V71 快照提升七形态收官时全部关账。
