//! Task ABI in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;
const log = FailureChannel.log;

/// The Task head as the pass addresses it. Nothing is trusted by position: every reserved field
/// is resolved by name and compared against the layout constant the emitter encodes, its type is
/// checked against the AIR the emitter builds for it (u16 alignment and u32 allocation size, bool
/// cancel flag, pointer entry, tagged union state), and the state variants are proved to sit in
/// the order the tag constants name. Both sets are closed: an appended field or variant cannot
/// sit outside the proof and go unnoticed.
///
/// A mismatch panics. The head type is declared by this compiler's own `lib/std/co.zig`, so no
/// user program can move a field, change its type or reorder a variant: a disagreement here means
/// two compiler files stopped agreeing, so the bug is the disagreement, not the program, and
/// refusing would report "not supported yet" against code that is not the one at fault.
const TaskHead = @This();

state_union_ty: Type,
state_tag_ty: Type,
/// The `.done` payload type: the zfn's user return type (UserRet).
result_ty: Type,
entry_ty: Type,

/// z-dialect hidden parameter count and roles, read from the producer's definition in AstGen so
/// the compiler's copies cannot drift. Untyped (comptime_int): fits both u32 and usize contexts,
/// avoiding @as/@intCast.
pub const z_hidden_param_count = std.zig.AstGen.z_hidden_param_count;
pub const ZHiddenParam = std.zig.AstGen.ZHiddenParam;

/// A zfn body's parameter `.arg` instruction indices in the order the ABI lays them down: the
/// user's own first, then the four hidden ones -- `task` (the allocation base, shared by every
/// frame in the call chain), `frame`, `result`, and `params` (the optional stack-passed tuple
/// pointer). The record belongs with the ABI it describes: `BodyPipeline` builds and validates the
/// split, and the prologue consumes it. `deinit` releases `user_param_insts`: the hidden indices
/// carry no allocation, so a caller may register the release before the split assigns them.
pub const ParamInsts = struct {
    user_param_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    task: Air.Inst.Index,
    frame: Air.Inst.Index,
    result: Air.Inst.Index,
    params: Air.Inst.Index,

    pub fn deinit(self: *ParamInsts, gpa: std.mem.Allocator) void {
        self.user_param_insts.deinit(gpa);
    }
};

/// z-dialect layout facts for the Task head: `lib/std/co.zig` declares Task{ ctx (initialized at
/// the spawn site with the context type's own default value), entry, alloc_align, alloc_size, state,
/// canceling }. The field indices are declaration indices, and `TaskHead.resolve` below proves that
/// each one still names its field and carries the type the emitted AIR assumes, so reordering or
/// renaming the declaration in co.zig panics at the first lowered body instead of addressing the
/// wrong field. tests/task-head-layout pins the head budget.
///
/// The indices are `usize` because that is the type of the field tables they are looked up in
/// (`Type.fieldType`, `structFieldCount`, union payload indices). Only the AIR side channel is
/// narrower (its extra array holds u32 words, and instruction indices and refs are u32), so the one
/// cast happens where that word is written (`appendStructFieldPtr`).
///
/// This is a namespace rather than constants on `TaskHead` itself: `TaskHead.resolve` and the
/// spawn expansion keep locals named `entry`, `state`, `alloc_align`, `alloc_size` and `canceling`,
/// and a container-level constant with one of those names is a compile error (Zig forbids a local
/// shadowing a container declaration).
pub const TaskHeadLayout = struct {
    pub const ctx: usize = 0;
    pub const entry: usize = 1;
    pub const alloc_align: usize = 2;
    pub const alloc_size: usize = 3;
    pub const state: usize = 4;
    const canceling: usize = 5;

    /// Head fields the spawn prologue must write. The ctx field is deliberately absent: an empty
    /// payload has an address but no bytes, so the coverage assertion takes it separately. Together
    /// with ctx this is the whole head; `TaskHead.resolve` pins the count so an appended field
    /// cannot leave a reserved slot uninitialized.
    pub const required_fields = [_]usize{
        entry,
        alloc_align,
        alloc_size,
        state,
        canceling,
    };

    /// Largest allocation alignment the head's u16 `alloc_align` can store. The allocation alignment
    /// is a power of two, so 32768 (`1 << 15`) is the last value that fits; 65536 would need 17 bits.
    /// `SpawnSite` refuses a larger one at the @spawn point instead of narrowing with `@intCast`.
    pub const max_alloc_align: u64 = 1 << 15;
};

/// The measurement a failing `abiSizeOrFail` was making. A size failure is an infrastructure
/// error, not a shape failure, so it has its own event and never enters the `failure:`
/// family; the enum keeps the five call sites from inventing a sixth spelling.
pub const AbiSizeSite = enum {
    drive_arg,
    drive_head,
    spawn_head,
    spawn_frame,
    spawn_ctx,

    pub fn token(self: AbiSizeSite) []const u8 {
        return switch (self) {
            .drive_arg => "drive-arg-size",
            .drive_head => "drive-head-size",
            .spawn_head => "spawn-head-size",
            .spawn_frame => "spawn-frame-size",
            .spawn_ctx => "spawn-ctx-size",
        };
    }
};

/// Size of `ty` for this instantiation, or the failure that prevented measuring it.
///
/// A size failure is not a shape mismatch, so it must not be degraded to a refusal: `OutOfMemory`
/// has to surface as itself, and an `AnalysisFail` means the error is already reported, so
/// swallowing it would let the body's analysis finish on top of a failed dependency. The site
/// names what was being measured; nothing else differs between callers.
pub fn abiSizeOrFail(pt: Zcu.PerThread, size_site: AbiSizeSite, ty: Type) Zcu.SemaError!u64 {
    return ty.abiSizeSema(pt) catch |err| {
        log.debug("abi-size-fail: {s} err={s}", .{ size_site.token(), @errorName(err) });
        return err;
    };
}

/// Declaration-order indices of the two return values of `DriveStatus`. The declaration order is
/// part of the contract: `publishedDriveStatusType` proves the two by name when it resolves the type
/// from std.co, so a reorder fails compilation instead of silently swapping the returns.
pub const DriveStatusIndex = struct {
    pub const yielded: u32 = 0;
    const done: u32 = 1;
};

/// Declaration-order indices of the Task state union's variants. `TaskHead.resolve` proves the five
/// by name against their declaration, so a reorder fails at the head rather than resuming in the
/// wrong state.
pub const TaskStateIndex = struct {
    pub const spawning: u32 = 0;
    pub const resuming: u32 = 1;
    pub const yielded: u32 = 2;
    pub const done: u32 = 3;
    pub const canceled: u32 = 4;
};

/// Declaration index of a named struct field, found by scanning the declaration: the field name
/// list is indexed in declaration order, which is exactly what `struct_field_ptr` carries. The
/// scan neither interns a name nor builds the name map - lowering stays a reader. The index is a
/// `usize` because that is the type the field tables are indexed with; the narrower AIR word is
/// cast where it is written (`appendStructFieldPtr`).
fn structFieldIndexByName(
    struct_type: InternPool.LoadedStructType,
    ip: *const InternPool,
    name: []const u8,
) ?usize {
    for (0..struct_type.field_types.len) |i| {
        const field_name = struct_type.fieldName(ip, i).toSlice(ip) orelse continue;
        if (std.mem.eql(u8, field_name, name)) return i;
    }
    return null;
}

/// Declaration index of a named union variant, same discipline as the struct lookup above.
fn variantIndexByName(tag_type: InternPool.LoadedEnumType, ip: *const InternPool, name: []const u8) ?u32 {
    for (0..tag_type.names.len) |i| {
        if (std.mem.eql(u8, tag_type.names.get(ip)[i].toSlice(ip), name)) return @intCast(i);
    }
    return null;
}

/// Resolve one reserved field by name and prove it sits at the index the emitter encodes.
fn fieldIndex(
    struct_type: InternPool.LoadedStructType,
    ip: *const InternPool,
    name: []const u8,
    expected: usize,
) usize {
    const idx = structFieldIndexByName(struct_type, ip, name) orelse
        abortCompilation("Task head has no field '{s}'", .{name});
    if (idx != expected) {
        abortCompilation("Task head field '{s}' sits at index {d}, the layout constant is {d}", .{
            name, idx, expected,
        });
    }
    return idx;
}

pub fn resolve(pt: Zcu.PerThread, task_ty: Type) Zcu.SemaError!TaskHead {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // The field tables below are only meaningful once the declaration is resolved. Owning this
    // step here makes `resolve` the one gate a new caller can use without first knowing the
    // producer's analysis order; the call is idempotent for callers that already resolved it.
    try task_ty.resolveFields(pt);
    const struct_type = zcu.typeToStruct(task_ty) orelse abortCompilation("Task head is not a struct", .{});
    if (struct_type.field_types.len != TaskHeadLayout.required_fields.len + 1) {
        abortCompilation("Task head has {d} fields, the layout constant covers {d}", .{
            struct_type.field_types.len, TaskHeadLayout.required_fields.len + 1,
        });
    }
    // The ctx index is asserted but not carried: `TaskHead` has no ctx field, so this proves the
    // constant matches the declaration, and every reader then uses the constant itself (the ctx
    // type on both routes, `@task().ctx`, the head's ctx store). Nothing else checks that
    // constant, so dropping the assertion would leave those readers with a number nobody proved.
    _ = fieldIndex(struct_type, ip, "ctx", TaskHeadLayout.ctx);
    const entry = fieldIndex(struct_type, ip, "entry", TaskHeadLayout.entry);
    const alloc_align = fieldIndex(struct_type, ip, "alloc_align", TaskHeadLayout.alloc_align);
    const alloc_size = fieldIndex(struct_type, ip, "alloc_size", TaskHeadLayout.alloc_size);
    const state = fieldIndex(struct_type, ip, "state", TaskHeadLayout.state);
    const canceling = fieldIndex(struct_type, ip, "canceling", TaskHeadLayout.canceling);
    if (task_ty.fieldType(alloc_align, zcu).toIntern() != .u16_type) {
        abortCompilation("Task head field 'alloc_align' is not u16", .{});
    }
    if (task_ty.fieldType(alloc_size, zcu).toIntern() != .u32_type) {
        abortCompilation("Task head field 'alloc_size' is not u32", .{});
    }
    if (task_ty.fieldType(canceling, zcu).toIntern() != .bool_type) {
        abortCompilation("Task head field 'canceling' is not bool", .{});
    }
    const state_union_ty = task_ty.fieldType(state, zcu);
    if (state_union_ty.zigTypeTag(zcu) != .@"union") {
        abortCompilation("Task head field 'state' is not a tagged union", .{});
    }
    // The tag type is read below, and only a resolved union has one: `unionTagType` asserts that
    // the field types are resolved. Resolving the task struct does not resolve the field types
    // of a union it contains, and the only other reader of this union - the guard build -
    // runs in safety builds alone, so a body the pass meets in a ReleaseFast or ReleaseSmall
    // module can arrive with the union still open. Resolving here, at the one entrance every
    // lowered body passes, keeps the pass independent of who else looked at the type first.
    try state_union_ty.resolveFields(pt);
    // Ask for the tag type before decoding the union: an untagged union has no variant order
    // to check, so it must stop here rather than reach the tag decoder.
    const state_tag_ty = state_union_ty.unionTagType(zcu) orelse abortCompilation("Task state union is untagged", .{});
    const union_type = zcu.typeToUnion(state_union_ty) orelse
        abortCompilation("Task state union does not decode", .{});
    const tag_type = union_type.loadTagType(ip);
    const state_variants = [_]struct { name: []const u8, index: u32 }{
        .{ .name = "spawning", .index = TaskStateIndex.spawning },
        .{ .name = "resuming", .index = TaskStateIndex.resuming },
        .{ .name = "yielded", .index = TaskStateIndex.yielded },
        .{ .name = "done", .index = TaskStateIndex.done },
        .{ .name = "canceled", .index = TaskStateIndex.canceled },
    };
    if (tag_type.names.len != state_variants.len) {
        abortCompilation("Task state union has {d} variants, the layout constant names {d}", .{
            tag_type.names.len, state_variants.len,
        });
    }
    for (state_variants) |variant| {
        const found = variantIndexByName(tag_type, ip, variant.name) orelse
            abortCompilation("Task state union has no '{s}' variant", .{variant.name});
        if (found != variant.index) {
            abortCompilation("Task state variant '{s}' sits at tag {d}, the layout constant is {d}", .{
                variant.name, found, variant.index,
            });
        }
    }
    const entry_ty = task_ty.fieldType(entry, zcu);
    if (entry_ty.zigTypeTag(zcu) != .pointer) {
        abortCompilation("Task head field 'entry' is not a pointer", .{});
    }
    // The entry signature is the zfn ABI: the drive calls through it with the hidden arguments
    // in `ZHiddenParam` order, and the spawn writes the field with a bitcast, which accepts any
    // function pointer type. So the parameters are proved here or nowhere. This is the source
    // signature; a build with error tracing prepends a trace pointer at the calling convention, so
    // the machine form can have one more argument. The field stays at source arity because one
    // type has to cover both build configurations.
    const entry_fn_ty = zcu.typeToFunc(entry_ty.childType(zcu)) orelse
        abortCompilation("Task head field 'entry' does not point at a function", .{});
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
    const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
    const entry_params = entry_fn_ty.param_types.get(ip);
    if (entry_params.len != z_hidden_param_count) {
        abortCompilation("Task head field 'entry' has {d} parameters, expected {d}", .{
            entry_params.len, z_hidden_param_count,
        });
    }
    for (entry_params, std.enums.values(std.zig.AstGen.ZHiddenParam)) |actual, role| {
        const expected = switch (role) {
            .task, .frame => anyopaque_ptr_ty.toIntern(),
            .result => opt_anyopaque_ty.toIntern(),
            .params => opt_const_anyopaque_ty.toIntern(),
        };
        if (actual != expected) {
            abortCompilation("Task head field 'entry' hidden parameter '{s}' has the wrong type", .{@tagName(role)});
        }
    }
    // The return leg is compared only once Sema has published DriveStatus: a body can be decoded
    // before any zfn declaration rewrote its return type, and the drive refuses that case by
    // name (`drive-status-missing`). Everywhere else the published type is the one the drive's
    // yielded/done comparison is built from, so a different return here would type that
    // comparison against the wrong enum.
    if (publishedDriveStatusType(zcu)) |expected_drive_status_ty| {
        if (entry_fn_ty.return_type != expected_drive_status_ty.toIntern()) {
            abortCompilation("Task head field 'entry' does not return the DriveStatus Sema resolved", .{});
        }
    }
    return .{
        .state_union_ty = state_union_ty,
        .state_tag_ty = state_tag_ty,
        .result_ty = state_union_ty.unionFieldTypeByIndex(TaskStateIndex.done, zcu),
        .entry_ty = entry_ty,
    };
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
        const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
        const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
        const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
        const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
        return .{
            .pc_ty = pc_ty,
            .pc_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, pc_ty)).toIntern()),
            .yielded_ref = try TypeFacts.enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded),
            .done_ref = try TypeFacts.enumFieldRef(pt, drive_status_ty, DriveStatusIndex.done),
            .anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern()),
            .opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern()),
            .null_opt_anyopaque_ref = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern()),
            .anyopaque_ptr_ty = anyopaque_ptr_ty,
            .opt_anyopaque_ty = opt_anyopaque_ty,
            .const_anyopaque_ptr_ty_ref = Air.internedToRef(const_anyopaque_ptr_ty.toIntern()),
            .opt_const_anyopaque_ty_ref = Air.internedToRef(opt_const_anyopaque_ty.toIntern()),
            .null_opt_const_anyopaque_ref = Air.internedToRef((try pt.nullValue(opt_const_anyopaque_ty)).toIntern()),
        };
    }
};

/// The two instructions that turn the erased task argument into the state pointer. Both the
/// prologue's direct resume reads and the emitter's resume-value save need them, so the head owns
/// the derivation: the cast target and the field index are ABI facts `resolve` proves.
const StateAccess = struct {
    task_ptr_inst: Air.Inst.Index,
    state_ptr_inst: Air.Inst.Index,

    pub fn insts(self: StateAccess) [2]Air.Inst.Index {
        return .{ self.task_ptr_inst, self.state_ptr_inst };
    }
};

/// Derive the task pointer and the state field pointer from the hidden task argument.
pub fn emitStateAccess(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    task_ty: Type,
    task_arg_ref: Air.Inst.Ref,
) Zcu.SemaError!StateAccess {
    const task_ptr_inst = try writer.appendBitcast(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, task_ty)).toIntern()),
        task_arg_ref,
    );
    const state_ty = task_ty.fieldType(TaskHeadLayout.state, pt.zcu);
    const state_ptr_inst = try writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, state_ty)).toIntern()),
        task_ptr_inst.toRef(),
        TaskHeadLayout.state,
    );
    return .{ .task_ptr_inst = task_ptr_inst, .state_ptr_inst = state_ptr_inst };
}

/// Point at the `.resuming` payload through a state pointer. The field index is the ABI index
/// `resolve` proved by name; callers may reuse one state pointer across several resume values.
pub fn emitResumingPayloadPtr(
    writer: *AirWriter,
    state_ptr_inst: Air.Inst.Index,
    value_ptr_ty_ref: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendStructFieldPtr(value_ptr_ty_ref, state_ptr_inst.toRef(), TaskStateIndex.resuming);
}

const CancelAccess = struct {
    ptr_inst: Air.Inst.Index,
    load_inst: Air.Inst.Index,
};

/// Derive the `Task.canceling` pointer from a task reference of the declared task type. Every
/// reader of the flag shares this derivation, so the ABI index and the pointer type have one
/// spelling; `resolve` proves both the field name and its bool type.
pub fn emitCancelPtr(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    task_ref: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, Type.fromInterned(.bool_type))).toIntern()),
        task_ref,
        TaskHeadLayout.canceling,
    );
}

/// Derive the cancel pointer and load its value in one place. Callers that only write the flag
/// use `emitCancelPtr` instead, so no unnecessary load enters the IR.
pub fn emitCancelAccess(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    task_ref: Air.Inst.Ref,
) Zcu.SemaError!CancelAccess {
    const ptr_inst = try emitCancelPtr(pt, writer, task_ref);
    return .{
        .ptr_inst = ptr_inst,
        .load_inst = try writer.appendLoad(Air.internedToRef(.bool_type), ptr_inst.toRef()),
    };
}

/// DriveStatus type Sema resolved for this compilation (lazily cached, mutex-guarded read).
/// Null = no zfn has asked for it yet; every reader gates on that null before deriving base refs.
pub fn publishedDriveStatusType(zcu: *Zcu) ?Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_drive_status_ty == .none) return null;
    return .fromInterned(zcu.z_drive_status_ty);
}

/// The real `@Task()` type behind a zfn's erased task parameter: the hidden parameter erases to
/// `*anyopaque`, so its layout is unusable and the compilation-wide head has to supply the real
/// one (`Zcu.zTaskType` reads it under `comp.mutex`). One context type stands behind every
/// zfn's erased parameter; a miss means the head was never published, and a caller that needs the
/// layout has to refuse rather than guess.
pub fn publishedTaskType(zcu: *Zcu) ?Type {
    const task_ty = zcu.zTaskType() orelse return null;
    return Type.fromInterned(task_ty);
}

/// The typed null `?*const anyopaque` a four-parameter zfn call passes when the callee has no
/// stack-passed tuple. Kept here so spawn, drive and the lowering emitter share one spelling of
/// the hidden `params` argument type; the value is an interned constant and needs no instruction.
pub fn nullParamsRef(pt: Zcu.PerThread) Zcu.SemaError!Air.Inst.Ref {
    const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
    const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
    return Air.internedToRef((try pt.nullValue(opt_const_anyopaque_ty)).toIntern());
}

/// What `emitTerminalSequence` needs from its caller. Both terminal routes (the drive
/// expansion and the spawn first drive) emit the same native-if shape, so the sequence and
/// everything that hangs off it -- the terminal hook call and the assertion that nothing
/// accesses the task afterwards -- are written once here instead of once per route.
const TerminalSequence = struct {
    /// Block both arms branch to; the caller creates it and puts it in the owner body (the
    /// only terminal instruction that needs owner-body scope: the `outer_cond` lives in its
    /// body, so the block itself has to be reachable from the owner).
    outer_block_inst: Air.Inst.Index,
    /// The DriveStatus comparison, already computed by the caller and already placed in the
    /// owner body, because the `outer_cond` reads it from inside the block.
    is_yielded_inst: Air.Inst.Index,
    /// Field pointer to the task's `state` union.
    state_ptr_inst: Air.Inst.Index,
    task_ref: Air.Inst.Ref,
    /// ctx type (head field 0); std.co.DefaultContext when none is declared. The type identifies
    /// the validated hook tuple Sema published, so both routes carry it rather than re-deriving it.
    ctx_ty: Type,
    /// The spawn first drive cannot observe `canceling` set, so it passes false and the
    /// translation collapses to a plain `.done` store; the drive route passes true.
    checks_canceling: bool,
};

/// z-dialect: read the terminal hook Sema validated for the ctx type, emitting nothing. A function
/// value in AIR is an interned `.ptr` declaration (`base_addr.nav`), not an instruction, so using
/// the hook costs zero instructions: intern the published nav with its published pointer type and
/// hand its ref to the emitter. Returns null when the validated tuple declares no hook (the emitter
/// then inserts a placeholder, keeping one shape for both cases).
///
/// The signature is not re-read here, and neither is the declaration looked up: `getZContract`
/// discovers `on_finish` by name in the context namespace (requiring an accessible declaration)
/// and validates it (argument count, `*@This()`, `*@Task()`, void return, no
/// comptime/generic/variadic parameters, not a `zfn`) before publishing its nav plus the
/// interned function value's pointer type beside
/// `z_ctx_ty`. That call belongs to the sites that create, drive, suspend, or observe a
/// task -- every `@spawn`, `@yield`, `@task`, `@resume` and `@cancel` -- so a lowered body was
/// created by a `@spawn` whose analysis validated the hooks before the body could even be analyzed.
/// One context governs the compilation, so that tuple is the whole truth. The assertions below
/// read it instead of trusting the comment: a path that lowers a zfn without that analysis, or a
/// publication with one half of the hook tuple missing, fails loudly here rather than emitting a
/// call with a signature nobody checked. `ensureNavValUpToDate` is the same reliance stated for the
/// hook's body.
fn resolveTerminalHook(pt: Zcu.PerThread, ctx_ty: Type) Zcu.SemaError!?Air.Inst.Ref {
    const zcu = pt.zcu;
    if (zcu.z_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("terminal hook resolved against a context type Sema never validated", .{});
    }
    const hook_nav = zcu.z_on_finish_nav.unwrap() orelse {
        if (zcu.z_on_finish_ptr_ty != .none) {
            abortCompilation("validated terminal hook has a pointer type but no declaration", .{});
        }
        return null;
    };
    const hook_ptr_ty = zcu.z_on_finish_ptr_ty;
    if (hook_ptr_ty == .none) {
        abortCompilation("validated terminal hook declaration has no pointer type", .{});
    }
    try pt.ensureNavValUpToDate(hook_nav);
    return Air.internedToRef((try pt.intern(.{ .ptr = .{
        .ty = hook_ptr_ty,
        .base_addr = .{ .nav = hook_nav },
        .byte_offset = 0,
    } })));
}

/// z-dialect: insert the terminal hook call in a final-state arm, or a placeholder when the
/// context type declares none (one emitted shape either way). The final tag is committed
/// before this hook on every arm; the hook is the framework's last access to the task.
/// Writes one instruction (the placeholder) or two (the field pointer plus the call) into
/// `out_insts`: every operand the call reads must join the same walked arm, or codegen meets
/// an instruction it never lowered.
fn appendTerminalHook(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    hook_ref: ?Air.Inst.Ref,
    ctx_ty: Type,
    task_ref: Air.Inst.Ref,
    out_insts: *[2]Air.Inst.Index,
) Zcu.SemaError!usize {
    if (hook_ref) |callee| {
        const ctx_ptr_inst = try writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(pt, ctx_ty)).toIntern()),
            task_ref,
            TaskHeadLayout.ctx,
        );
        const hook_call_inst = try writer.appendCall(callee, &.{ ctx_ptr_inst.toRef(), task_ref });
        out_insts.* = .{ ctx_ptr_inst, hook_call_inst };
        return 2;
    }
    out_insts[0] = try writer.appendInst(.{
        .tag = .dbg_empty_stmt,
        .data = .{ .no_op = {} },
    });
    return 1;
}

/// Base operand of a field-pointer instruction (see `fieldPtrOf`). The caller has already
/// classified the tag as one of the field-pointer forms, so a miss is a caller bug.
fn fieldPtrBase(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Ref {
    const field_ptr: InstView.FieldPtr = InstView.fieldPtrOf(sema, inst) orelse
        abortCompilation("field-pointer tag expected", .{});
    return field_ptr.base;
}

/// Prove no task memory is accessed after the terminal hook inside the arm that carries it: past
/// the hook, that arm accesses no memory of the task. The AIR verifier proves operand
/// definedness and dominance, but it sees instructions, not their position relative to the
/// hook in the arm, so this property rested on the shape the emitter assembles -- panic
/// rather than refuse, because a refusal would hide a stray post-hook access behind the
/// fallback lowering (same reasoning as `assertPrologueSlotsWritten`).
///
/// Only direct operands are chased (`task` itself and the hook's field pointer into it); a
/// pointer laundered through another instruction would need the same scrutiny at review.
fn assertNoTaskAccessAfterHook(
    sema: *const Sema,
    arm: []const Air.Inst.Index,
    tail_start: usize,
    task_ref: Air.Inst.Ref,
    hook_field_ptr_inst: ?Air.Inst.Index,
) void {
    const tags = sema.air_instructions.items(.tag);
    for (arm[tail_start..]) |inst| {
        const tag = tags[@intFromEnum(inst)];
        const accessed_ref: Air.Inst.Ref = switch (tag) {
            .struct_field_ptr,
            .struct_field_ptr_index_0,
            .struct_field_ptr_index_1,
            .struct_field_ptr_index_2,
            .struct_field_ptr_index_3,
            => fieldPtrBase(sema, inst),
            .load => InstView.dataAs(sema, inst, .ty_op).operand,
            .store, .store_safe, .set_union_tag => InstView.dataAs(sema, inst, .bin_op).lhs,
            else => continue,
        };
        const through_alias = if (hook_field_ptr_inst) |alias| accessed_ref == alias.toRef() else false;
        if (accessed_ref == task_ref or through_alias) {
            abortCompilation("z lowering pass terminal sequence accesses the task after the on_finish hook", .{});
        }
    }
}

/// Emit the terminal state sequence: `.yielded` when the lowered zfn returned yielded, otherwise
/// the final state (`.canceled` or `.done` per the `checks_canceling` argument).
///
/// Nesting travels through the `Air.Block`/`Air.CondBr` body lists, not through instruction
/// adjacency, so nothing here joins the caller's owner-body list: every instruction below is
/// reachable as a cond arm or a block body. Adding them to that list would re-root each one
/// at the owner, duplicating it into a second body and stranding the arms.
pub fn emitTerminalSequence(
    sema: *Sema,
    pt: Zcu.PerThread,
    writer: *AirWriter,
    state_tag_ty: Type,
    sequence: TerminalSequence,
) Zcu.SemaError!void {
    const yielded_state_inst = try writer.appendSetUnionTag(
        sequence.state_ptr_inst.toRef(),
        try TypeFacts.enumFieldRef(pt, state_tag_ty, TaskStateIndex.yielded),
    );
    const yield_br_inst = try writer.appendBr(sequence.outer_block_inst, .void_value);
    // Outer done arm: the canceling check nests one block deep, the spawn route stores
    // `.done` directly.
    // The terminal hook (when declared) runs after the final tag is committed, on every
    // final-state arm; without one a placeholder keeps the emitted shape identical.
    const hook_ref = try resolveTerminalHook(pt, sequence.ctx_ty);
    var hook_insts: [2]Air.Inst.Index = undefined;
    const hook_inst_count = try appendTerminalHook(writer, pt, hook_ref, sequence.ctx_ty, sequence.task_ref, &hook_insts);
    var outer_else: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer outer_else.deinit(sema.gpa);
    if (sequence.checks_canceling) {
        // @cancel = set-bit + @resume, all state switching inside
        // @resume - when the lowered zfn returns .done check task.canceling: true = driven by a
        // cancel request (rollback or cooperative finale) -> .canceled; false = natural
        // completion -> .done. The cancel flag is the task's canceling field, read through the
        // same ABI primitive as the flag expandCancelOne reads.
        const cancel = try emitCancelAccess(pt, writer, sequence.task_ref);
        const cancel_ptr_inst = cancel.ptr_inst;
        const is_canceling_inst = cancel.load_inst;
        const canceled_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try TypeFacts.enumFieldRef(pt, state_tag_ty, TaskStateIndex.canceled),
        );
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try TypeFacts.enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
        );
        // Nested native if: drive done -> (canceling ? canceled : done). Both then/else br
        // to join.
        const done_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = .void_type,
            .payload = 0,
        } } });
        const done_then_br_inst = try writer.appendBr(done_block_inst, .void_value);
        const done_else_br_inst = try writer.appendBr(done_block_inst, .void_value);
        const done_cond_inst = try writer.appendCondBr(
            is_canceling_inst.toRef(),
            &.{ canceled_state_inst, done_then_br_inst },
            &.{ done_state_inst, done_else_br_inst },
            .{},
        );
        try AirWriter.setBlockBody(sema, done_block_inst, &.{done_cond_inst});
        try outer_else.appendSlice(sema.gpa, &.{ cancel_ptr_inst, is_canceling_inst, done_block_inst });
    } else {
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try TypeFacts.enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
        );
        try outer_else.append(sema.gpa, done_state_inst);
    }
    // The arm is built in the order it executes: the canceling check above, the terminal hook, and
    // the join branch. Appending at each emission point keeps that order the emission's own, so no
    // slot count or unset slot has to be carried beside the members.
    try outer_else.appendSlice(sema.gpa, hook_insts[0..hook_inst_count]);
    // Everything from here on runs after the hook, which is the only task access this arm allows.
    const tail_start = outer_else.items.len;
    try outer_else.append(sema.gpa, try writer.appendBr(sequence.outer_block_inst, .void_value));
    const outer_cond_inst = try writer.appendCondBr(
        sequence.is_yielded_inst.toRef(),
        &.{ yielded_state_inst, yield_br_inst },
        outer_else.items,
        .{},
    );
    try AirWriter.setBlockBody(sema, sequence.outer_block_inst, &.{outer_cond_inst});
    assertNoTaskAccessAfterHook(
        sema,
        outer_else.items,
        tail_start,
        sequence.task_ref,
        if (hook_inst_count == 2) hook_insts[0] else null,
    );
}
