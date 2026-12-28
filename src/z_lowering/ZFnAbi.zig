//! zfn ABI in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const FailureChannel = @import("./FailureChannel.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;
/// z-dialect hidden parameter count and roles, read from the producer's definition in AstGen so
/// the compiler's copies cannot drift. Untyped (comptime_int): fits both u32 and usize contexts,
/// avoiding @as/@intCast.
pub const z_hidden_param_count = std.zig.AstGen.z_hidden_param_count;
pub const ZHiddenParam = std.zig.AstGen.ZHiddenParam;

/// A zfn body's parameter `.arg` instruction indices in the order the ABI lays them down: the
/// user's own first, then the hidden tail in `ZHiddenParam` order -- `task` (the allocation base,
/// shared by every frame in the call chain), `frame`, `result`, and `params` (the optional
/// stack-passed tuple pointer). The record belongs with the ABI it describes: `Session`
/// builds and validates the split, and the prologue consumes it. `deinit` releases
/// `user_param_insts`: the hidden indices carry no allocation, so a caller may register the
/// release before the split assigns them.
pub const ParamInsts = struct {
    user_param_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    task: Air.Inst.Index,
    frame: Air.Inst.Index,
    result: Air.Inst.Index,
    params: Air.Inst.Index,

    pub fn deinit(self: *ParamInsts, gpa: std.mem.Allocator) void {
        self.user_param_insts.deinit(gpa);
    }

    /// Record the next user `.arg` instruction in declaration order.
    pub fn appendUserParam(self: *ParamInsts, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
        try self.user_param_insts.append(gpa, inst);
    }

    /// The user `.arg` instructions in declaration order.
    pub fn userParamInsts(self: *const ParamInsts) []const Air.Inst.Index {
        return self.user_param_insts.items;
    }
};

/// The erased type a hidden zfn parameter carries, by role: the task/frame pointer pair, the
/// nullable result pointer, and the nullable const stack-tuple pointer. Every producer and
/// consumer of the hidden signature derives it from here, so `entry` validation, base refs and
/// the typed `params` null cannot disagree about the shape.
pub fn hiddenParamType(pt: Zcu.PerThread, role: ZHiddenParam) Zcu.SemaError!Type {
    const anyopaque_ptr_ty = try TypeFacts.naturalPtrType(pt, Type.fromInterned(.anyopaque_type));
    return switch (role) {
        .task, .frame => anyopaque_ptr_ty,
        .result => try pt.optionalType(anyopaque_ptr_ty.toIntern()),
        .params => blk: {
            const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
            break :blk try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
        },
    };
}

/// Declaration-order indices of the two return values of `DriveStatus`. The declaration order is
/// part of the contract: Sema proves the two by name when it resolves the type from std.co, so a
/// reorder fails compilation instead of silently swapping the returns.
pub const DriveStatusIndex = struct {
    pub const yielded: u32 = 0;
    const done: u32 = 1;
};

/// DriveStatus type Sema resolved for this compilation. Sema publishes it with the task types
/// before any task site reaches lowering; a missing slot here is a compiler invariant break, not
/// a fallback.
pub fn publishedDriveStatusType(zcu: *Zcu) Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_drive_status_ty == .none)
        abortCompilation("DriveStatus type was not published before lowering", .{});
    return .fromInterned(zcu.z_drive_status_ty);
}

/// Base interned types/refs the flat emitter derives once at entry (drive/spawn derive
/// their own - the member set differs). Pure intern-pool values: derive once, then unwrap
/// only the members used here. The mutex for the DriveStatus type lives in publishedDriveStatusType
/// (call it first - it doubles as the gate).
pub const BaseRefs = struct {
    pc_ty: Type,
    pc_ptr_ty_ref: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ty: Type,
    anyopaque_ptr_ty_ref: Air.Inst.Ref,
    opt_anyopaque_ty: Type,
    opt_anyopaque_ty_ref: Air.Inst.Ref,
    null_opt_anyopaque_ref: Air.Inst.Ref,
    const_anyopaque_ptr_ty_ref: Air.Inst.Ref,
    opt_const_anyopaque_ty_ref: Air.Inst.Ref,
    null_opt_const_anyopaque_ref: Air.Inst.Ref,

    pub fn derive(pt: Zcu.PerThread, drive_status_ty: Type, pc_ty: Type) Zcu.SemaError!BaseRefs {
        const anyopaque_ptr_ty = try hiddenParamType(pt, .task);
        const opt_anyopaque_ty = try hiddenParamType(pt, .result);
        const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
        const opt_const_anyopaque_ty = try hiddenParamType(pt, .params);
        return .{
            .pc_ty = pc_ty,
            .pc_ptr_ty_ref = try TypeFacts.naturalPtrRef(pt, pc_ty),
            .yielded_ref = try TypeFacts.enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded),
            .done_ref = try TypeFacts.enumFieldRef(pt, drive_status_ty, DriveStatusIndex.done),
            .anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern()),
            .opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern()),
            .null_opt_anyopaque_ref = try TypeFacts.nullValueRef(pt, opt_anyopaque_ty),
            .anyopaque_ptr_ty = anyopaque_ptr_ty,
            .opt_anyopaque_ty = opt_anyopaque_ty,
            .const_anyopaque_ptr_ty_ref = Air.internedToRef(const_anyopaque_ptr_ty.toIntern()),
            .opt_const_anyopaque_ty_ref = Air.internedToRef(opt_const_anyopaque_ty.toIntern()),
            .null_opt_const_anyopaque_ref = try TypeFacts.nullValueRef(pt, opt_const_anyopaque_ty),
        };
    }
};

/// The typed null `?*const anyopaque` a zfn call passes when the callee has no stack-passed
/// tuple. Kept here so spawn, drive and the lowering emitter share one spelling of the hidden
/// `params` argument type; the value is an interned constant and needs no instruction.
pub fn nullParamsRef(pt: Zcu.PerThread) Zcu.SemaError!Air.Inst.Ref {
    const opt_const_anyopaque_ty = try hiddenParamType(pt, .params);
    return try TypeFacts.nullValueRef(pt, opt_const_anyopaque_ty);
}
