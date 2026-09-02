# AstGen z_fn 隐式参数注入——前端语义泄漏（待处理）

> 日期：2026-09-02（架构对齐讨论中提出）
> 状态：**已确认问题，待立项处理**（Phase E 方案 X 完成后）
> 优先级：中——不阻塞当前功能，属架构洁癖修复，需谨慎评估（牵动 fn_type 合成/ABI/@spawn/@resume 注入点）

## 问题描述

`AstGen.zig` 4347-4362（fnDecl 参数合成处）：

```zig
// z_fn: 隐式双指针参数（无名，均 *anyopaque）——(task, frame)。Sema 层解释
// 为 (*@Task(), *Frame(f))：task 是所属任务句柄（同一 task 内恒同值，由
// @spawn/@resume 注入后沿 z_call 一路传递），frame 是当前 z_fn 的帧指针。
const z_fn_tok_tag = tree.tokenTag(fn_proto.ast.fn_token);
if (z_fn_tok_tag == .keyword_z_fn) {
    for (0..2) |_| {
        // addParam(*anyopaque) × 2 —— 无名隐式参数
    }
}
```

AstGen 给每个 z_fn **前置两个无名 `*anyopaque` 参数**，Sema 侧再解释为
`*@Task()/*Frame(f)`。

## 违反原则

用户架构原则：**Z 语义只能在 Sema/AIR 层面出现；更前端只允许语法/解析**。

- "z_fn 的调用需要携带 (task, frame) 运行时参数" 是 **Sema 帧模型的实现知识**，
  不是 Zig 语法知识。
- AstGen 不应知道 task/frame 的存在与个数（2 个、*anyopaque、顺序 task→frame）。
- 当前实现把 Sema 的内部 ABI 约定硬编码进了前端。

## 后移方案（草案）

AstGen 只发 `is_z_fn` 标记（**已存在**：fn_decl/fn_type 的 `is_z_fn` flag），
不在前端合成参数；由 Sema 在需要处合成：

- `zirFuncDecl`/`analyzeFnBody` 入口：看到 `is_z_fn` 时，在 effective param
  列表前合成 2 个隐式槽（*@Task()/*Frame(f)——此时已可构造真实类型，
  无需 *anyopaque 占位再 bitcast）。
- 前端参数个数/索引偏移（param_insts 的 `param_index` 语义、anytype 展开、
  noalias bits、泛型判定）全部需要同步考虑——隐式参数目前在 AstGen 有
  **实际 ZIR 实体**（.param inst + break_inline body），Sema 的 param
  索引、block.params、zirParam 分发都依赖它。

### 需要回答的问题（评估时）
1. 泛型 z_fn：隐式参数在 AstGen 参与"any param used → 泛型"判定吗？
   （若是，后移需在 Sema 侧处理泛型判定的隐式部分）
2. `noalias_bits`/`comptime_bits` 偏移：AstGen 清零（V82 3b 注释）——
   后移后 Sema 合成是否同样清零即可。
3. param inst 是 ZIR 一等实体（param_body、ZIR 哈希/缓存、泛型实例化
   instantiation 的 param 映射）——删掉 AstGen 实体后，Sema 侧的
   inst_map/param 初始化、zReloadUserParams 的用户参数索引（跳过前 2 个）
   都要改为"按 is_z_fn 偏移"，且 ZIR 哈希（decl 哈希含参数）会变化——
   **stale cache 风险**（需 bump cache 版本或接受一次性全量重编译）。
4. 帧模型演进时（如 C3 Header 单头重构）隐式参数形态可能再变——后移
   可让这类改动只触及 Sema。

### 结论
- 记录在案，等 Phase E 方案 X（推导树清除）落地、矩阵 328/0 稳定后，
  单独立项评估实施（步骤：草案 → 影响面清单 → 分步落地每步全量绿）。
