// error: 匿名 struct 字段快照读跨挂起——类型声明期不可解（zirTypeInstLazy），
//        无法值入提升槽；优雅拒绝是终态（详见下文可行性评估）。
const std = @import("std");
// V68 匿名 struct 字段快照读跨挂起 —— 期望编译拒绝（snapshot violation）。
//
// 匿名 struct 类型声明期不可解（zirTypeInstLazy），无法值入提升槽。
// 守卫链识别 .alloc_mut（V68 扩展）后优雅拒绝，拒绝是终态。
//
// 修复历史：V68 修复 zChainRootKind/zChainStackLocalRoot 扩展到 .alloc_mut，
// 以及 zReloadZCallResults inst_map start 偏移错位修复。
//
// ── 为什么具名 struct（Pair）行而匿名 struct 不行 ──
//
// 具名 struct：Pair 是顶层声明，decl_val(Pair) 声明期可惰性解析到已实例
// 化的 struct 类型；Pair 的 resolve_type_fully 在其声明分析时已完成，
// 字段类型固定在 struct_type.field_types 里可查 → scanZCallPromotions 的
// alloc_tys 登记 Pair 类型 → field_val 分支查 nameIndex("x") 拿到 u32 →
// 分配提升槽 → 5009 正确（见 tests/snapshot-field-mid-mutation.zig）。
//
// 匿名 struct：var s = struct{...}{...} 走 alloc_inferred_mut，init =
// struct_init(typed)，类型表达式 = struct_decl extended。zStaticInitTy
// 找 validate_struct_init_ty → 操作数 = struct_decl extended →
// zExprStaticType 的 switch 不匹配 .extended → return null → 不提升 →
// 留栈 → 守卫拒绝。
//
// 根本障碍：即使声明期调 zirStructDecl 创建 wip_ty，字段类型解析是异步
// job（resolve_type_fully），声明期拿到的是 inits_resolved=false 的空壳，
// 查 field_types[idx] 拿不到有效类型。具名 struct 无此问题是因为顶层
// 声明分析时已同步完成字段解析。
//
// ── V83 实证补充：类型写左侧（var s: struct{...} = ...）同样拒绝 ──
//
// 实测：`var s: struct { x: u32, y: u32 } = .{ .x = 5, .y = 3 };` 仍报
// 同样的 snapshot violation——显式类型后走 alloc_mut（非 alloc_inferred），
// 但 alloc_mut 的类型 ref 是 extended(struct_decl)，scan 期
// zirTypeInstLazy 同样解不了（extended 不是类型表达式）→ s 不帧化 →
// s.x 读取跨段 → 拒绝。与 inferred 路径同根：**都是"匿名 struct 类型
// 声明期不可解"**——无论类型写左写右，都卡在 extended。
//
// 反例确认：具名 struct（var s: Pair = ...，Pair 顶层 decl）可解
// （decl_val 声明期可惰性解析到已实例化类型）→ 5009 正确。错误消息
// 引导"用具名 struct"是准确的。
//
// V83 补充：`const S = struct{...}` 在 z_fn 内（局部 const）也不行——
// var s: S 的类型 ref 是局部 const S 的引用（decl_ref/validate_const
// 链），scan 期需求值 extended(struct_decl) 同样解不了 → 拒绝。
// 但 S 提到顶层（文件级 const S = struct{...}）→ 5009 正确（顶层
// decl 声明分析完成，decl_val(S) 可解）。即：匿名 struct 必须经顶层
// 具名 const 绑定才可跨挂起。
//
// 要支持匿名 struct（无论类型写左/右），必须上路径 A（扩展 zExprStaticType
// 处理 .extended/.struct_decl，直接读 ZIR payload 的 field_type_ref）。
//
// ── 如要支持的可行性评估（V68 评估结论：暂不实现） ──
//
// 字段类型 ref 在 ZIR payload 里显式存（zir.extra，见 Sema.zig:40663
// field_type_ref），理论上可绕过异步实例化直接惰性解析。两条路径：
//
// 路径 A（直接读 payload，推荐）：扩展 zExprStaticType 处理 .extended +
// .struct_decl opcode：解析 payload（captures/backing_int/fields_len/
// decls_len 交错）→ 遍历字段读 field_name + field_type_ref → 惰性解
// field_type_ref（zirTypeInstLazy）→ 返回匹配字段类型。复杂度中（~150
// 行，payload 解析逻辑可从 resolveStructDeclFields 精简复制）。
//
// 路径 B（同步实例化）：声明期调 zirStructDecl 创建 wip_ty + 同步触发字段
// 解析（改 async job 为 sync）。复杂度高（侵入 Sema job 调度，副作用大，
// 影响增量编译）。
//
// 限制（路径 A）：字段类型必须声明期可惰性解（u32/字面/decl_val 行；
// anytype/推导/泛型不行）。struct { x: u32, y: u32 } 可行；混合可解/
// 不可解字段的边界态仍要回退拒绝，语义不统一。
//
// ROI 判断：匿名 struct 跨挂起场景罕见（实践多用具名 struct 或 var v: T），
// 当前优雅拒绝已覆盖崩溃路径且错误消息引导用户用具名 struct，路径 A
// 投入约 1-2 天但只覆盖字段全可惰性解的子集 → 优雅拒绝是合理终态。
// 如未来有真实需求再上路径 A。
z_fn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
