//! z-pass lowering pass.
//!
//! 职责：Sema 只发标记（z_call/z_spawn/z_yield/z_resume/z_cancel/z_task），
//! frame layout 与 AIR 改写完全由本 pass 自我闭环，最终产出 codegen 可直接消费的 AIR。
//!
//! 挂载点：`PerThread.analyzeFnBodyInner` 尾（sema 存活、AIR 已定稿、Liveness 未起）。
//! 时序契约：pass 跑在 Liveness/Legalize/各后端之前，必须无条件展开全部标记。
const std = @import("std");
const Air = @import("Air.zig");
const InternPool = @import("InternPool.zig");
const Sema = @import("Sema.zig");
const Type = @import("Type.zig");
const Zcu = @import("Zcu.zig");

const assert = std.debug.assert;
const log = std.log.scoped(.z_lower);

/// 每个已分析函数一份的 lowering 记录（骨架：标记普查；布局字段随 leaf 切片加入）。
pub const FnRecord = struct {
    is_z_fn: bool,
    n_z_call: u32 = 0,
    n_z_spawn: u32 = 0,
    n_z_yield: u32 = 0,
    n_z_resume: u32 = 0,
    n_z_cancel: u32 = 0,
    n_z_task: u32 = 0,
    /// L1a 已改写（leaf dispatch 落地；codegen 不应再见到标记）。
    lowered_leaf: bool = false,
};

/// analyzeFnBodyInner 尾调用：普查标记并登记；直连 leaf 首刀改写。
pub fn lowerFnBody(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const func = zcu.funcInfo(func_index);
    const is_z_fn = Type.fromInterned(func.ty).isZFn(zcu);

    var rec: FnRecord = .{ .is_z_fn = is_z_fn };
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .@"z_call" => rec.n_z_call += 1,
            .z_spawn => rec.n_z_spawn += 1,
            .z_yield => rec.n_z_yield += 1,
            .z_resume => rec.n_z_resume += 1,
            .z_cancel => rec.n_z_cancel += 1,
            .z_task => rec.n_z_task += 1,
            else => {},
        }
        // z_yield/z_task 只可能出现在 z_fn 体内（AstGen 门禁；z_fn 禁 inline，
        // 内联搬运带不过来；comptime 块禁标记）。违反 = Sema 侧 bug。
        assert(tag != .z_yield or is_z_fn);
        assert(tag != .z_task or is_z_fn);
    }

    log.debug("func {} is_z_fn={} markers call={} spawn={} yield={} resume={} cancel={} task={}", .{
        func_index,     is_z_fn,
        rec.n_z_call,   rec.n_z_spawn,
        rec.n_z_yield,  rec.n_z_resume,
        rec.n_z_cancel, rec.n_z_task,
    });

    // L1a 首刀：纯 leaf（有 yield、无 driver 标记）→ frame+dispatch 改写。
    // 不合形状一律跳过（标记残留 → codegen 报 TODO，基线行为不变）。
    if (is_z_fn and rec.n_z_yield > 0 and rec.n_z_spawn == 0 and rec.n_z_call == 0 and
        rec.n_z_resume == 0 and rec.n_z_cancel == 0 and rec.n_z_task == 0)
    {
        if (try lowerLeaf(pt, func_index, sema)) rec.lowered_leaf = true;
    }

    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    try zcu.z_lower_fns.put(gpa, func_index, rec);
}

/// L1a 首刀：直线性 leaf（无 user param、返回 void）改写。
/// 成功返回 true；形状不合返回 false（调用方跳过，标记残留保基线）。
fn lowerLeaf(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);

    // 用户返回 R：非 void 留给后续增量（需 result-store）。
    const user_ret = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |r| break :blk r;
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |r| break :blk r;
        break :blk null;
    };
    const r_ty = user_ret orelse return false;
    if (r_ty != .void_type) return false;

    // user param：首刀只啃无参（use 改写 replaceRef 留给增量 2）。
    const fn_ty_info = zcu.typeToFunc(Type.fromInterned(func.ty)).?;
    const n_total_params: u32 = fn_ty_info.param_types.len;
    if (n_total_params != 3) return false;

    // 主 body 解码（注意：后续 append 会使 items 切片重分配，inst 索引先拷贝自有）。
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    var orig_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer orig_body.deinit(gpa);
    try orig_body.appendSlice(gpa, main_body);
    const tags = sema.air_instructions.items(.tag);

    // 形状检查：顶层只允许 arg/dbg/err_trace/z_yield/终结 ret。
    if (orig_body.items.len == 0) return false;
    const last_tag = tags[@intFromEnum(orig_body.items[orig_body.items.len - 1])];
    if (last_tag != .ret_safe and last_tag != .ret) return false;
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index, .z_yield, .ret_safe, .ret => {},
            else => return false,
        }
    }

    // 类型准备。
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const noreturn_ty = Type.fromInterned(.noreturn_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const noreturn_ref = Air.internedToRef(noreturn_ty.toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, 0)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, 1)).toIntern());

    // frame 类型：tuple {pc: u32}（首刀无参；增量 2 追加 params，L1b 追加 spill）。
    const frame_ty: Type = .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
        .types = &.{.u32_type},
        .values = &.{.none},
    }));
    const frame_ptr_ty = try pt.singleMutPtrType(frame_ty);
    const frame_ptr_ref = Air.internedToRef(frame_ptr_ty.toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());

    // hidden args = 主 body 尾部 3 个 .arg（task, frame, result）。
    var n_args: u32 = 0;
    for (orig_body.items) |inst| {
        if (tags[@intFromEnum(inst)] == .arg) n_args += 1;
    }
    if (n_args != 3) return false;
    var arg_idx: u32 = 0;
    var frame_arg: Air.Inst.Index = undefined;
    for (orig_body.items) |inst| {
        if (tags[@intFromEnum(inst)] != .arg) continue;
        arg_idx += 1;
        if (arg_idx == 2) frame_arg = inst; // task=1, frame=2, result=3
    }
    const frame_ref = frame_arg.toRef();

    var lw = LowerWriter{ .sema = sema };

    // prologue 合成：地址类（bitcast/field_ptr/base）提升顶层（跨块支配，
    // Liveness 不知 indirectbr 边，entry 内 def 不得被 chunk 用）；
    // 每次必经 dispatch（load/intcast/add/indirectbr）留 entry 块内。
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_ref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = 0 }),
    } } });
    const base_idx = try lw.appendZBlockAddr(0, usize_ref);
    const pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pc_ptr_idx.toRef(),
    } } });
    const pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = pc_idx.toRef(),
    } } });
    const target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = pc_wide_idx.toRef(),
    } } });
    const pc_ptr = pc_ptr_idx.toRef();
    const base = base_idx.toRef();
    const target = target_idx.toRef();

    // chunk 切分：z_yield 终结当前 chunk（store 偏移 + ret.yielded）。
    var chunk: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer chunk.deinit(gpa);
    var block_ids: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer block_ids.deinit(gpa);
    var next_id: u32 = 0;
    // entry 块 id 表：首元素恒 0（start），每收一个 chunk 追加。
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    try ids.append(gpa, 0);

    // 顶层透传（args/dbg/err_trace 留主 body）＋地址类提升（支配全块）。
    var top_kept: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer top_kept.deinit(gpa);

    for (orig_body.items) |inst| {
        // append 使 items 切片重分配，每轮重取 tag（索引 append-only 恒有效）。
        const tag = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        switch (tag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => {
                try top_kept.append(gpa, inst);
            },
            .z_yield => {
                // 恢复点偏移 = (resume marker − base)，marker 置用点（值物化＋用点合一，
                // 无 мертвый head marker；id→BB 映射走主 body 块顺序，见 LLVM 预扫描）。
                const resume_idx = try lw.appendZBlockAddr(next_id + 1, usize_ref);
                try chunk.append(gpa, resume_idx);
                const off_idx = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                    .lhs = resume_idx.toRef(), .rhs = base,
                } } });
                try chunk.append(gpa, off_idx);
                const off32_idx = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                    .ty = u32_ref, .operand = off_idx.toRef(),
                } } });
                try chunk.append(gpa, off32_idx);
                try chunk.append(gpa, try lw.appendInstIndex(.{
                    .tag = .store,
                    .data = .{ .bin_op = .{ .lhs = pc_ptr, .rhs = off32_idx.toRef() } },
                }));
                try chunk.append(gpa, try lw.appendInstIndex(.{
                    .tag = .ret,
                    .data = .{ .un_op = yielded_ref },
                }));
                const blk_inst = try lw.appendBlock(chunk.items, noreturn_ref);
                try block_ids.append(gpa, blk_inst);
                next_id += 1;
                try ids.append(gpa, next_id);
                chunk.clearRetainingCapacity();
            },
            .ret_safe, .ret => {
                // 终结 chunk：锚点 marker（未用，Liveness 跳过）＋ ret.done。
                // 锚点唯一作用：标识 z-region（Verify ret 检查放宽，见 Verify.zig）。
                try chunk.insert(gpa, 0, try lw.appendZBlockAddr(next_id, usize_ref));
                try chunk.append(gpa, try lw.appendInstIndex(.{
                    .tag = .ret,
                    .data = .{ .un_op = done_ref },
                }));
                const blk_inst = try lw.appendBlock(chunk.items, noreturn_ref);
                try block_ids.append(gpa, blk_inst);
                next_id += 1;
                chunk.clearRetainingCapacity();
            },
            else => return false, // 上方形状检查已排除，防御。
        }
    }

    // entry 块：body = [load, intcast, add] + indirectbr（终结，恒最后）。
    // entry 无 label id，body[0] 非 marker（LLVM 预扫描以此识别 entry）。
    const disp_idx = try lw.appendZIndirectBr(target, ids.items);
    var entry_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer entry_body.deinit(gpa);
    try entry_body.appendSlice(gpa, &.{ pc_idx, pc_wide_idx, target_idx, disp_idx });
    const entry_blk = try lw.appendBlock(entry_body.items, noreturn_ref);

    // 主 body 重建：透传 + 地址类 + entry + chunks。
    var new_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_main.deinit(gpa);
    try new_main.appendSlice(gpa, top_kept.items);
    try new_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    try new_main.append(gpa, entry_blk);
    try new_main.appendSlice(gpa, block_ids.items);
    try lw.setMainBody(new_main.items);

    log.debug("leaf {} lowered: {} chunks", .{ func_index, block_ids.items.len });
    return true;
}

/// AIR 追加写器（hook 点无 Block 上下文，直接操作 sema 数组）。
const LowerWriter = struct {
    sema: *Sema,

    fn append(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Ref {
        return (try lw.appendInstIndex(inst)).toRef();
    }

    fn appendInstIndex(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
        const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
        sema.air_instructions.appendAssumeCapacity(inst);
        return idx;
    }

    fn lastRef(lw: *LowerWriter) Zcu.SemaError!Air.Inst.Ref {
        const sema = lw.sema;
        if (sema.air_instructions.len == 0) return error.OutOfMemory;
        return @as(Air.Inst.Index, @enumFromInt(sema.air_instructions.len - 1)).toRef();
    }

    fn appendTyPl(lw: *LowerWriter, extra: anytype, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Ref {
        const payload = try lw.sema.addExtra(extra);
        return lw.append(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    fn appendZBlockAddr(lw: *LowerWriter, id: u32, usize_ref: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZBlockAddr{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_blockaddr, .data = .{ .ty_pl = .{
            .ty = usize_ref, .payload = payload,
        } } });
    }

    fn appendZIndirectBr(lw: *LowerWriter, target: Air.Inst.Ref, ids: []const u32) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.ZIndirectBr{ .ids_len = @intCast(ids.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, ids.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(ids));
        return lw.appendInstIndex(.{ .tag = .z_indirectbr, .data = .{ .pl_op = .{
            .operand = target, .payload = payload,
        } } });
    }

    fn appendBlock(lw: *LowerWriter, body: []const Air.Inst.Index, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        return lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    fn setMainBody(lw: *LowerWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)] = payload;
    }
};
