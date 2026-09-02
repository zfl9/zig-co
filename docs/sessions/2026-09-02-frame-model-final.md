# Frame 模型定稿 + promotions 澄清（2026-09-02 架构对齐）

## 用户确认的 Frame 模型

```zig
@Frame(f) = extern struct {
    index: usize,                      // resume label（0 = first entry）
    params: struct { p0, p1, ..., pk }, // 只含 USER params
    locals: struct { l0, l1, ..., l{n+m} }, // 局部变量槽 ++ promotions 尾部槽
    children: union { c0, c1, ..., cj },   // z_call 子帧（leaf z_fn 为空 union）
    result: T,
}
```

- **children 必须保留**（leaf z_fn 除外，空 union 零空间）——用户确认（他
  之前忘记提）。z_call 子 actor 帧复用父帧 children 槽（零堆分配、串行
  复用、同 task 传播取消/结果）。
- **params 只含 user params**：*task/*frame 只是 ABI 参数（每次进入新鲜），
  不进 frame.params、不从 frame 派生。用户参数首次 z_call/z_spawn 写入
  frame.params，之后 actor 体从 params 槽 load。
- **promotions 不是独立字段** = locals 的尾部追加（M2 合并），统一编号
  l{n}..，三类内容：z_call 结果 / plain-call 结果 / const 快照值。
- leaf z_fn 帧 = {index, params, locals, result}（children 空 union 零空间）
  ——与用户最初模型完全一致。

## 现状实证（与模型对照）
- ✅ buildZFnFrameType 的 param_tys = param_types[z_hidden_params..]（已剥离
  2 隐式 ABI 参数）
- ✅ 隐式 (task, frame) 仅在 actor 函数签名（ABI），resume label 后从入口
  槽新鲜重读（zEmitZLoadTaskRoot/zEmitZLoadFrameRoot），不从 frame 派生
- ✅ 用户参数首次进入 frame.params（zirZCall 12899 行 child_params 写入 +
  zirZSpawn 同类），actor 体零 params load（M1 注释）
- ✅ children.c{j} = z_call 子帧构造点（index=0 初始化 → 以 (task, child_ptr)
  调子 actor → 完成写 child.result → 父读）

## 相关待办
- AstGen z_fn 隐式参数注入泄漏 → 已记录 `docs/discussions/2026-09-02-astgen-zfn-hidden-params.md`，
  Phase E 后单独立项
- Phase E 方案 X（scan 静态猜型清除）进行中
