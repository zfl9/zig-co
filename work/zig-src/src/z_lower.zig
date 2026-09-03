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
};

/// analyzeFnBodyInner 尾调用：普查标记并登记（骨架不改写 AIR）。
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

    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    try zcu.z_lower_fns.put(gpa, func_index, rec);
}
