# 步骤 3 计划：Sema 层（z_fn 标记 → 帧类型 → z_yield 真实现）

> 状态：设计定案，等待步骤 2 构建验证完成后开工。

## 3.1 z_fn 标记链（已完成编码，随步骤 2 构建）

| 层 | 改动 |
|---|---|
| Parse | `parseFnProto` 接受 `keyword_z_fn`（fn_token 存 z_fn token） |
| Ast | `Full.FnProto.Components.fn_token` 直接存 z_fn token（**零结构改动**） |
| Zir | `FuncFancy.Bits` 加 `is_z_fn: bool`（u32 布局不变，u23→u22 pad） |
| AstGen | `fnProtoExprInner`/`fnDeclInner` 的 addFunc 按 `tokenTag(fn_token) == .keyword_z_fn` 传标记 |

**Sema 读取点**：`zirFuncFancy`/`analyzeFnBody` 处读 `bits.is_z_fn`，设置 `sema.func_is_z_fn`。

## 3.2 帧类型构建（@Frame）

**位置**：analyzeFnBody 完成时（Zcu/PerThread.zig analyzeFnBodyInner 中 sema.analyzeFnBody 返回后），
仿 resolved_error_set 的注册机制。

**合成 struct**（InternPool 类型）：

```zig
@Frame(f) = struct {
    index: u32,                    // 2k = 在挂起点 k 恢复；全1 = 完成
    canceled: bool,
    event: Event,                  // 编译器内建 union(enum){ none, canceled }（二期扩事件源）
    params: struct { ... },        // 参数槽（参数提升）
    locals: struct { ... },        // 跨挂起局部变量（一期：全量 spill）
    children: union { ... },       // z_call 点（单 union 全聚合，零分析）
    result: 返回类型,              // 用户返回值槽
};
```

**依赖顺序**：parent 的 z_call 点需要 child 的 @Frame(child)——child 函数体分析完成时注册其帧类型，
parent 分析时查表（递归依赖自然满足，z_call 目标 comptime 可解）。

## 3.3 z_yield 真实现（zirSuspendBlock 替换 failWithUseOfAsync）

**AIR 生成**（普通指令 + 新标记）：
- 新 AIR 指令 `.suspend_point`（携带挂起点编号；pass 消除，后端零感知）
- z_yield 处生成：`store self.index = 2k` + `ret yield 信号`（actor 返回值）
- 恢复点：函数入口 `switch_br(self.index)` 分发（pass 生成）

**actor 形态**：`fn(self: *Frame) YieldSignal`（编译器内部；YieldSignal = enum{ yield, done }）

**用户 return**（zirRetNode/analyzeRet 特殊化）：`store self.result = 值` + `ret done`

## 3.4 z_call / z_spawn（zirCall 的 modifier 分流）

- `.z_call_kw`：callee 必须 comptime 可解且是已注册 z_fn → 生成：
  参数提升入子帧 params 槽（求值一次）→ `call 子.actor(&子帧)` →
  `switch_br(actor 返回值)`：done → 读子帧.result 继续；yield → store 父.index + ret yield（级联）
  → 级联取消检查（父.canceled → 完成路径）
- `.z_spawn_kw`：构造根帧值（参数提升）+ 启动到首个挂起点，结果 = 帧值（拷贝语义，纯值安全）

## 3.5 AIR pass（新文件 src/Air/ZLower.zig，analyzeFnBodyInner 后注册）

1. 扫描 `.suspend_point` → 段切分
2. 段块化：每段包 block（显式 body = 指令索引列表，**无需物理重排**）
3. 入口分发器：`switch_br(self.index)`（else → 段 0）
4. `.suspend_point` 展开：`store index` + `ret yield`
5. 指令索引 remap（新指令插入 → 全量重映射）

## 3.6 帧方法注入（done/resume/cancel/is_canceled/destroy）

@Frame 类型携带编译器生成的方法 decl；一期先做 done()/resume(ev)/cancel()/is_canceled()。

## 3.7 风险与坑（预判）

1. `ret` 在函数体中部出现（z_yield 处）——AIR 允许，但 Liveness/Verify 可能断言（需验证）
2. actor 返回类型与用户返回类型分离——analyzeRet 的类型检查要分通道
3. switch_br 的 else 语义（index=0 首入）
4. 帧类型递归（children 含 @Frame(child)，child 的 locals 含……无递归——只有子帧值嵌套）
5. 错误返回路径（errdefer 与 z_yield 交互）——一期：z_yield 与 errdefer 互斥检查？

## 3.8 挂点定位（2026-08-14 凌晨实测）

| 挂点 | 位置 | 说明 |
|---|---|---|
| `zirSuspendBlock` | `src/Sema.zig:5829` | 现状：failWithUseOfAsync。已改为区分 z_yield（空 body）与骨架 suspend（非空 body），z_yield 报 "frame machinery not implemented yet"（块 A ✓） |
| `analyzeRet` | `src/Sema.zig:18722`（zirRetNode → analyzeRet） | 用户 return 特殊化点：store self.result + ret done |
| `zirFuncFancy` | `src/Sema.zig:25363` | FuncFancy.Bits 读取点（is_z_fn 已就位，此处读入） |
| `analyzeFunc` | `src/Sema.zig:9190` | 函数分析入口（actor 签名变换点） |
| pass 注册 | `src/Zcu/PerThread.zig:2786`（analyzeFnBodyInner） | sema.analyzeFnBody 返回后跑 ZLower pass |
| 帧方法注入 | 帧类型合成时 | done/resume/cancel/is_canceled/destroy 作为 @Frame 的 decl |

## 3.9 帧类型 InternPool 构建（下一步开工点）

1. **YieldSignal**：内建 `enum { yield, done }`（actor 返回类型，InternPool enum 构建）
2. **Event**：内建 `union(enum) { none, canceled }`（帧.event 字段类型）
3. **@Frame(f)**：合成 struct（index/canceled/event/params/locals/children/result），
   在 analyzeFnBody 前基于签名构建（self 参数类型 = *@Frame(f) 需要先建帧类型）
4. **注册表**：Zcu 或 PerThread 加 `frame_ty_by_func: AutoHashMap(InternPool.Index, InternPool.Index)`
   （z_call 查 child 帧类型用）

**构建顺序**：YieldSignal/Event 内建类型 → 帧类型合成（先最小：index+event+result+params）→
analyzeFunc 变换（self 参数 + 返回类型）→ zirSuspendBlock/analyzeRet 真实现 → pass → 方法注入。
