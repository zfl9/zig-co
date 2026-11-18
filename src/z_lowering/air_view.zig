//! AIR reader, setters and rejection gates in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   AIR reader, setters and rejection gates
// ==== AIR reader, setters and rejection gates ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const CallArg = @import("./CallSite.zig").CallArg;
const FrameLayout = @import("./FrameLayout.zig").FrameLayout;
const StoreContext = @import("./LocalAddress.zig").StoreContext;
const TaskHeadLayout = @import("./common.zig").TaskHeadLayout;
const TaskStateIndex = @import("./common.zig").TaskStateIndex;
const abortCompilation = @import("./common.zig").abortCompilation;
const log = @import("./common.zig").log;
const logAllocStore = @import("./LocalAddress.zig").logAllocStore;
const naturalPtrType = @import("./EmittedBody.zig").naturalPtrType;
const paramSlotFieldAt = @import("./FrameLayout.zig").paramSlotFieldAt;
// AIR layout/emission helpers: upstream trailing-layout knowledge lives only here, so logic
// functions below stay on the semantic backbone. Port touches this section.

/// Prove the spawn prologue wrote every `@Task()` head field a reader can reach. The AIR verifier
/// proves operand definedness and dominance, but it sees instructions, not memory: a store's target
/// is opaque to it, so the head's coverage rested on an argument in prose (`entry`, `alloc_align`,
/// `alloc_size`, `state`, `canceling`). The fields are a property of the head layout the expansion
/// itself published, never of the shape of the user code, so a miss means the emitter disagrees with
/// its own layout -- panic rather than refuse, because a refusal would hide the broken prologue
/// behind the fallback lowering.
///
/// A union tag write counts like a store: the head's state field is written as a tag
/// (`set_union_tag`), not as a value.
pub fn assertSpawnHeadFieldsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    head_ptr: Air.Inst.Ref,
    fields: []const usize,
) void {
    for (fields) |field| {
        if (findPrologueStoreTarget(sema, prologue_insts, head_ptr, field) == null) {
            abortCompilation("spawn prologue did not write @Task() head field {d}", .{field});
        }
    }
}
/// Prove a frame's prologue wrote the program counter and one parameter slot per stored parameter,
/// and that every such slot was written through a field pointer whose pointee is the type the frame
/// declares there. The slot count comes from the site's own cursor and the types from the published
/// frame, so this is the join that turns "the site wrote something" into "the site wrote the layout".
///
/// A frame's parameter slots are bounded by the user's parameter count, so the index space has no upper bound a
/// bit mask could be sized against (past 63 slots the shift itself would be undefined once the
/// compiler is built without safety). Each required slot is therefore looked up on its own: the set is
/// tiny (the pc plus the parameters), so the repeated scans cost nothing next to the AIR they read.
pub fn assertFramePrologueSlotsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    frame_ptr: Air.Inst.Ref,
    frame_ty: Type,
    param_slot_count: usize,
    prologue_kind: []const u8,
) void {
    if (findPrologueStoreTarget(sema, prologue_insts, frame_ptr, FrameLayout.pc) == null) {
        abortCompilation("{s} prologue did not write the frame program counter", .{prologue_kind});
    }
    const zcu = sema.pt.zcu;
    const field_count = frame_ty.structFieldCount(zcu);
    for (0..param_slot_count) |slot_pos| {
        const slot = paramSlotFieldAt(slot_pos);
        if (slot >= field_count) {
            abortCompilation("{s} prologue wrote frame parameter slot {d} past the frame's {d} fields", .{
                prologue_kind, slot, field_count,
            });
        }
        const store_target = findPrologueStoreTarget(sema, prologue_insts, frame_ptr, slot) orelse {
            abortCompilation("{s} prologue did not write frame parameter slot {d}", .{ prologue_kind, slot });
        };
        const store_target_inst = store_target.toIndex() orelse {
            abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-instruction pointer", .{
                prologue_kind, slot,
            });
        };
        const written_ty = childTypeOfFieldPointer(sema, store_target_inst) orelse {
            abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-field pointer", .{
                prologue_kind, slot,
            });
        };
        const declared_ty = frame_ty.fieldType(slot, zcu);
        if (written_ty.toIntern() != declared_ty.toIntern()) {
            abortCompilation("{s} prologue wrote frame parameter slot {d} as type {d} but the frame declares {d}", .{
                prologue_kind, slot, @intFromEnum(written_ty.toIntern()), @intFromEnum(declared_ty.toIntern()),
            });
        }
    }
}
/// One field pointer decoded: the base the field belongs to, the field index the instruction names,
/// and the pointer type it claims for the field. The first four source indices are tags of their own
/// (the base rides in the operand, the index is implied), while `struct_field_ptr` carries both in an
/// `Air.StructField` extra. Decoding the two shapes here is what keeps the spawn prologue check, the
/// field-pointer type read and the no-task-access audit from disagreeing about which word is which.
pub const FieldPtr = struct {
    base: Air.Inst.Ref,
    field: u32,
    ptr_ty: Air.Inst.Ref,
};
pub fn fieldPtrOf(sema: *const Sema, inst: Air.Inst.Index) ?FieldPtr {
    const data = dataOf(sema, inst);
    return switch (tagOf(sema, inst)) {
        .struct_field_ptr => blk: {
            const field = airViewOf(sema).extraData(Air.StructField, data.ty_pl.payload).data;
            break :blk .{
                .base = field.struct_operand,
                .field = field.field_index,
                .ptr_ty = data.ty_pl.ty,
            };
        },
        .struct_field_ptr_index_0 => .{ .base = data.ty_op.operand, .field = 0, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_1 => .{ .base = data.ty_op.operand, .field = 1, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_2 => .{ .base = data.ty_op.operand, .field = 2, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_3 => .{ .base = data.ty_op.operand, .field = 3, .ptr_ty = data.ty_op.ty },
        else => null,
    };
}
/// The pointer that writes field `field` of `base`: the target of a `store`/`store_safe`, or the
/// pointer `set_union_tag` tags. Null when the prologue has no such write.
pub fn findPrologueStoreTarget(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    base: Air.Inst.Ref,
    field: usize,
) ?Air.Inst.Ref {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (prologue_insts) |inst| {
        const store_target: Air.Inst.Ref = switch (tags[@intFromEnum(inst)]) {
            .store, .store_safe, .set_union_tag => datas[@intFromEnum(inst)].bin_op.lhs,
            else => continue,
        };
        const store_target_inst = store_target.toIndex() orelse continue;
        const field_ptr = fieldPtrOf(sema, store_target_inst) orelse continue;
        if (field_ptr.base.toIndex() != base.toIndex()) continue;
        if (@as(usize, field_ptr.field) == field) return store_target;
    }
    return null;
}
/// The type a field pointer claims for the field it addresses. Comparing it with the frame's own
/// field table is what pins a written slot to the slot the layout declares; a pointer that is not a
/// field pointer cannot be checked that way and reports null.
pub fn childTypeOfFieldPointer(sema: *const Sema, field_ptr_inst: Air.Inst.Index) ?Type {
    const field_ptr = fieldPtrOf(sema, field_ptr_inst) orelse return null;
    return field_ptr.ptr_ty.toType().childType(sema.pt.zcu);
}
/// The one value a type has, or null when it has more than one possible value. This is
/// `Sema.typeHasOnePossibleValue` wrapped for the pass: the model gives `void`, zero-width
/// aggregates, one-variant enums/unions and an empty enum a single value, and `noreturn` the value
/// `unreachable`.
///
/// `Type.hasRuntimeBits` answers the same question for a type that can carry a runtime value -- its
/// doc names the two reasons it can be false, comptime-only and one possible value -- and most
/// sites ask that cheaper predicate. The answers diverge only for comptime-only types (`type`,
/// `comptime_int`), which have neither a runtime size nor a single value; Sema keeps them out of
/// runtime positions (a parameter must be declared `comptime`, an argument whose type is
/// comptime-only is instantiated as a comptime argument, and `Sema.failIfUserRetComptimeOnly`
/// refuses the declaration), so every value that reaches the pass sees the two agree. `paramNeedsSlot`
/// still asks this function rather than `hasRuntimeBits`: the callee's `.arg` sequence is built from
/// `Sema.typeHasOnePossibleValue` itself (`Zcu.PerThread.analyzeFnBodyInner`), so the caller's slot
/// count has to answer the identical question or it writes into the wrong fields.
pub fn singleValueRef(sema: *Sema, ty: Type) Zcu.SemaError!?Air.Inst.Ref {
    const one_possible_value = sema.typeHasOnePossibleValue(ty) catch |err| switch (err) {
        // A comptime exit cannot be raised for a resolved type: this pass runs on the runtime body
        // (`PerThread.analyzeFnBodyInner`), and every way into a z body refuses a comptime block
        // before the callee is analyzed -- `zcall`, `@spawn`, `@resume`, `@cancel` and `@yield`
        // each refuse one, and an ordinary call to a zfn is refused at the call site (all pinned in
        // `tests-reject/rej-*-in-comptime.zig`). A comptime frame cannot therefore be the parent of
        // a lowered body, and a program cannot reach this: the message names the broken invariant
        // instead of reporting a rejection.
        error.ComptimeReturn, error.ComptimeBreak => abortCompilation(
            "asked for a single value inside a comptime frame: z bodies are lowered from the runtime body only",
            .{},
        ),
        else => |e| return e,
    };
    return if (one_possible_value) |value| Air.internedToRef(value.toIntern()) else null;
}
/// Whether a declared parameter needs a frame slot. This has to be the question
/// `Zcu.PerThread.analyzeFnBodyInner` answers when it decides whether to emit an `.arg`, because the
/// callee's frame parameter section is exactly the `.arg` sequence: a site that answers differently
/// writes its arguments into the wrong fields, and a `void` or `u0` store into a frame is not even
/// representable. Single-valued parameters (`void`, `struct {}`, `[0]T`, a one-variant enum/union,
/// and any generic instantiation of those) are bound to their one value in the callee's body, so
/// they have no slot.
pub fn paramNeedsSlot(sema: *Sema, ty: Type) Zcu.SemaError!bool {
    return (try singleValueRef(sema, ty)) == null;
}
/// Write the child frame's parameter section: one store per declared runtime parameter that needs a
/// slot, in declaration order, and return how many slots were written. Both paths that build a child
/// frame -- the spawn expansion and the emitter's pre-call setup -- come through here, because the
/// count has to be the `.arg` sequence the callee's prologue reads back;
/// `assertFramePrologueSlotsWritten` checks the stores and `paramNeedsSlot` states why a middle
/// parameter can be missing.
///
/// `slot_pos` walks slots while the loop walks declared arguments: a single-valued parameter has no
/// slot and must not shift the ones behind it.
/// `log_context` names the store in the `store-of-alloc` transcript; `null` leaves it silent. The
/// spawn frame passes null because its store writes the argument tuple's field
/// (`struct_field_val`), not a direct `alloc`: the check asks about an alloc operand, and the address
/// travels through the tuple on that path. The emitter passes `.call_param`.
pub fn appendUserParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    frame_typed: Air.Inst.Ref,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    log_context: ?StoreContext,
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var slot_pos: usize = 0;
    for (user_args) |arg| {
        if (!try paramNeedsSlot(writer.sema, arg.param_ty)) continue;
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, arg.param_ty)).toIntern()),
            frame_typed,
            paramSlotFieldAt(slot_pos),
        );
        const param_store = try writer.appendStore(param_ptr.toRef(), arg.ref);
        if (log_context) |context| logAllocStore(writer.sema, arg.ref, context);
        try out.appendSlice(gpa, &.{ param_ptr, param_store });
        slot_pos += 1;
    }
    return slot_pos;
}
/// Read-only AIR view over the live Sema tables. Views rebuild on every call: appends may
/// reallocate, never hold one across appends.
pub fn airViewOf(sema: *const Sema) Air {
    return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
}
/// Live-fetch one instruction tag (single bounds point for the per-inst read).
pub fn tagOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Tag {
    return sema.air_instructions.items(.tag)[@intFromEnum(inst)];
}
/// Live-fetch one instruction data payload (see tagOf).
pub fn dataOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Data {
    return sema.air_instructions.items(.data)[@intFromEnum(inst)];
}
/// Mutable handle to one instruction's data payload (write counterpart of dataOf; take it
/// fresh per write - appends may reallocate the backing store).
pub fn dataPtrOf(sema: *Sema, inst: Air.Inst.Index) *Air.Inst.Data {
    return &sema.air_instructions.items(.data)[@intFromEnum(inst)];
}
/// Store one instruction tag (write counterpart of tagOf; same fresh-per-write rule).
pub fn setTag(sema: *Sema, inst: Air.Inst.Index, tag: Air.Inst.Tag) void {
    sema.air_instructions.items(.tag)[@intFromEnum(inst)] = tag;
}
/// Store a fresh extra payload offset into a container inst. The payload field depends on the
/// tag (ty_pl for block/loop/inlined bodies, pl_op for the operand/body tags) - one place encoding
/// that mapping, so a container cannot be rewritable in one walk and unhandled in another.
pub fn setPayload(sema: *Sema, inst: Air.Inst.Index, payload: u32) void {
    const data_ptr = dataPtrOf(sema, inst);
    switch (tagOf(sema, inst)) {
        .block, .loop, .dbg_inline_block => data_ptr.ty_pl.payload = payload,
        .cond_br, .@"try", .switch_br, .loop_switch_br => data_ptr.pl_op.payload = payload,
        else => abortCompilation("payload-carrying container tag only", .{}),
    }
}
/// Append one `Air.Block`-shaped body to `air_extra` and return the payload offset its header took.
/// The declared length and the appended words are the same list here, so a caller cannot write a
/// header for one member list and append another. `setBlockBody` and `AirWriter.setMainBody` are the
/// two owners that point an instruction (or the main-block entry) at the result.
///
/// `members` must not point into `air_extra`: the header append may move that store before the
/// slice is read. Every caller passes an owned list (a caller-built body or a stack literal);
/// `writeBodyAt` states the same rule for the replacement bodies it re-points.
pub fn appendBodyWords(sema: *Sema, members: []const Air.Inst.Index) Zcu.SemaError!u32 {
    const gpa = sema.gpa;
    const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(members.len) });
    try sema.air_extra.ensureUnusedCapacity(gpa, members.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    return payload;
}
/// Point `owner`'s body payload at a freshly appended member list (see `appendBodyWords`). One
/// statement for the block bodies the drive, cancel and terminal sequences open, so their header
/// lengths cannot drift from the members they name.
pub fn setBlockBody(sema: *Sema, owner: Air.Inst.Index, members: []const Air.Inst.Index) Zcu.SemaError!void {
    setPayload(sema, owner, try appendBodyWords(sema, members));
}
/// Offset-based body handle: the only sanctioned way to hold a body across statements.
///
/// Lowering both reads and grows air_extra, and Zig has no borrow checking, so a native
/// slice taken before a growth quietly becomes a pointer into freed memory (in a release
/// build the slots then hold whatever the allocator left there - the silent-miscompile
/// class, the worst outcome: debug builds at least fill freed memory with 0xAA). The
/// lowering tables are append-only within one lowering attempt (existing elements never move
/// logically, only the backing store moves), so an (offset, len) pair stays valid across any
/// growth: the base is re-derived from sema on every read, and the handle carries no stale
/// state. Orphaned payloads are never freed either (rollback only trims the length), so even
/// a logically stale offset reads old-but-mapped memory, never freed garbage.
///
/// Load-bearing invariants, stated once here:
/// 1. Append-only: nothing compacts or removes air_extra entries during lowering (the only
///    length shrink in the pass is AirSnapshot.restore, i.e. rollback itself).
/// 2. No cross-rollback use: a handle must not outlive the lowering attempt that created it
///    (all handles are function-local; restore truncates the length, tripping the check).
/// Both violations fail loud in get, with runtime safety on or off.
///
/// Consumption rules (the whole point of the type - a native slice bakes in the base
/// pointer and dangles on the next growth, so):
/// bound_get. A get() result is never bound to a name; every consumption point calls get() itself,
///     re-deriving the base live. A bound slice is a future dangling read.
/// cursorless_loop. Iteration always goes through BodyCursor (per-iteration get inside next()); never a
///     for over a get() slice when the loop body can append to the same table - the for
///     captures its slice once, up front, and appends mid-loop corrupt it. Appends to the
///     *other* table never move this backing store (separate ArrayLists), so cross-table
///     loops stay exact either way.
/// live_rewrite. Loops that rewrite the iterated body itself snapshot to an owned buffer first (live
///     re-reads would observe partial writes); the handle stays valid, the copy detaches.
/// held_slice. Single-statement whole-slice consumption (owned copies, length checks) uses get()
///     directly: no statement intervenes, so no growth can land in between.
/// Handles cover sema-backed bodies only. Owned side buffers are stable by ownership; the gate
/// checks a named slab slice and a `for (list.items)` range input against same-list growth, so the
/// remaining hazard is an alias it cannot tie back to the list. Mixed-provenance iterations in
/// append-free functions stay raw slices by necessity.
pub const BodyRef = struct {
    sema: *const Sema, // borrow source: base re-derived live on every read (OperandWalker precedent)
    off: u32,
    len: u32,
    extra_len: usize, // air_extra length at creation; shrink-only movement means rollback

    pub fn get(self: BodyRef) []const Air.Inst.Index {
        const items = self.sema.air_extra.items;
        const end: usize = @as(usize, self.off) + self.len;
        if (end > items.len or items.len < self.extra_len)
            abortCompilation("stale body handle (off={d} len={d} taken={d} live={d})", .{
                self.off, self.len, self.extra_len, items.len,
            });
        return @ptrCast(items[self.off..][0..self.len]);
    }

    /// Whole-body iteration cursor (validates the handle eagerly, so a bad handle fails at
    /// the loop head, never mid-loop).
    pub fn cursor(self: BodyRef) BodyCursor {
        return self.range(0, self.len);
    }

    /// Sub-range iteration cursor [lo, hi); bounds checked eagerly against the live body.
    pub fn range(self: BodyRef, lo: usize, hi: usize) BodyCursor {
        const live_len = self.get().len;
        if (hi > live_len or lo > hi)
            abortCompilation("body cursor range [{d},{d}) over len {d}", .{ lo, hi, live_len });
        return .{ .body = self, .pos = @intCast(lo), .end = @intCast(hi) };
    }
};
/// Offset-based iteration cursor: the loop form of BodyRef (see cursorless_loop). Each next() re-derives
/// the base from the live tables, so appends inside the loop body - to either table - cannot
/// corrupt the iteration. The cursor itself is pure offsets (no heap, no lifetimes); sema
/// threads explicitly per call. pos reads the upcoming index (last yielded = pos - 1), so
/// enumerate-style loops need no separate counter.
pub const BodyCursor = struct {
    body: BodyRef,
    pos: u32,
    end: u32,

    pub fn next(self: *BodyCursor) ?Air.Inst.Index {
        if (self.pos >= self.end) return null;
        const member = self.body.get()[self.pos];
        self.pos += 1;
        return member;
    }
};
/// Borrow a body as an offset handle (see BodyRef). end/len are values, immune to realloc.
pub fn borrowBody(sema: *const Sema, end: usize, len: u32) BodyRef {
    return .{ .sema = sema, .off = @intCast(end), .len = len, .extra_len = sema.air_extra.items.len };
}
/// Convert a just-borrowed body slice into an offset handle (see BodyRef). The slice must lie
/// within the live backing store (true when no append happened since the borrow); otherwise
/// fail loud instead of creating a handle to freed memory. Empty bodies carry no pointer, so
/// they convert trivially (the rollback tripwire still applies on read).
pub fn bodyRefFromSlice(sema: *const Sema, body: []const Air.Inst.Index) BodyRef {
    const items = sema.air_extra.items;
    if (body.len == 0) return .{ .sema = sema, .off = 0, .len = 0, .extra_len = items.len };
    const base = @intFromPtr(items.ptr);
    const start = @intFromPtr(body.ptr);
    // Saturating: underflow must reach the abortCompilation below, not trap here.
    const byte_off = start -| base;
    if (start < base or byte_off % @sizeOf(u32) != 0 or
        byte_off / @sizeOf(u32) + body.len > items.len)
        abortCompilation("body slice outside live extra (len={d} live={d})", .{ body.len, items.len });
    return .{
        .sema = sema,
        .off = @intCast(byte_off / @sizeOf(u32)),
        .len = @intCast(body.len),
        .extra_len = items.len,
    };
}
/// One field of the enum type `enum_ty` as an AIR ref, named by its field index. Callers need it for
/// both enums involved: the task head's state union tag and the DriveStatus return. Neither order is
/// trusted from here -- `TaskHead.resolve` proves the state variants by name and `getZDriveStatusType`
/// proves the two drive statuses -- so a reorder fails at the head, not here.
pub fn enumFieldRef(pt: Zcu.PerThread, enum_ty: Type, field: u32) !Air.Inst.Ref {
    return Air.internedToRef((try pt.enumValueFieldIndex(enum_ty, field)).toIntern());
}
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
/// What `emitTerminalSequence` needs from its caller. Both terminal routes (the drive
/// expansion and the spawn first drive) emit the same native-if shape, so the sequence and
/// everything that hangs off it -- the terminal hook call and the assertion that nothing
/// accesses the task afterwards -- are written once here instead of once per route.
pub const TerminalSequence = struct {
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
    /// ctx type (head field 0); void when the root declares no ZTaskContext. The hook is
    /// resolved from this type, so both routes carry it rather than re-deriving it.
    ctx_ty: Type,
    /// The spawn first drive cannot observe `canceling` set, so it passes false and the
    /// translation collapses to a plain `.done` store; the drive route passes true.
    checks_canceling: bool,
};
/// z-dialect: find the terminal hook from the ctx type, emitting nothing. A function
/// value in AIR is an interned `.ptr` declaration (`base_addr.nav`), not an instruction,
/// so resolving the hook costs zero instructions: intern the pointer, hand its ref to the
/// emitter. Returns null when the context type declares no hook (the emitter then inserts a
/// placeholder, keeping one shape for both cases). Mirrors `Sema.lookupInNamespace` (public
/// declarations first, then private ones -- a hook is an ordinary member).
///
/// The signature is not re-read here, and the reason is a producer the pass can name: `getZTaskInfo`
/// validates `on_finish` (argument count, `*@This()`, `*@Task()`, void return, no comptime/generic/variadic
/// parameters, not a `zfn`) and publishes the context type in `zcu.z_validated_ctx_ty`. That call
/// belongs to the sites that create, drive, suspend, or observe a task -- every `@spawn`, `@yield`,
/// `@task`, `@resume` and `@cancel` -- so a lowered body was created by a `@spawn` whose analysis
/// validated the hooks before the body could even be analyzed. One context governs the compilation, so
/// that one entry is the whole truth. The assertion below reads the entry instead of trusting the
/// comment: a path that lowers a zfn without that analysis fails loudly here rather than emitting a
/// call with a signature nobody checked. `ensureNavValUpToDate` is the same reliance stated for the
/// hook's body.
pub fn resolveTerminalHook(pt: Zcu.PerThread, ctx_ty: Type) Zcu.SemaError!?Air.Inst.Ref {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const gpa = pt.zcu.gpa;
    if (zcu.z_validated_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("terminal hook resolved against a context type Sema never validated", .{});
    }
    if (ctx_ty.toIntern() == .void_type) return null;
    if (ctx_ty.zigTypeTag(zcu) != .@"struct") return null;
    const ctx_ns = ctx_ty.getNamespaceIndex(zcu);
    try pt.ensureNamespaceUpToDate(ctx_ns);
    const adapter: Zcu.Namespace.NameAdapter = .{ .zcu = zcu };
    const str_hook = try ip.getOrPutString(gpa, pt.tid, "on_finish", .no_embedded_nulls);
    const ctx_ns_ptr = zcu.namespacePtr(ctx_ns);
    const hook_nav = ctx_ns_ptr.pub_decls.getKeyAdapted(str_hook, adapter) orelse
        ctx_ns_ptr.priv_decls.getKeyAdapted(str_hook, adapter) orelse
        return null;
    try pt.ensureNavValUpToDate(hook_nav);
    const hook_status = ip.getNav(hook_nav).status.fully_resolved;
    const hook_ptr_ty = try pt.ptrTypeSema(.{
        .child = ip.typeOf(hook_status.val),
        .flags = .{
            .alignment = hook_status.alignment,
            .is_const = hook_status.is_const,
            .address_space = hook_status.@"addrspace",
        },
    });
    return Air.internedToRef((try pt.intern(.{ .ptr = .{
        .ty = hook_ptr_ty.toIntern(),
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
pub fn appendTerminalHook(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    hook_ref: ?Air.Inst.Ref,
    ctx_ty: Type,
    task_ref: Air.Inst.Ref,
    out_insts: *[2]Air.Inst.Index,
) Zcu.SemaError!usize {
    if (hook_ref) |callee| {
        const ctx_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, ctx_ty)).toIntern()),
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
pub fn fieldPtrBase(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Ref {
    const field_ptr = fieldPtrOf(sema, inst) orelse
        abortCompilation("field-pointer tag expected", .{});
    return field_ptr.base;
}
/// Prove no task memory is accessed after the terminal hook inside the arm that carries it: past
/// the hook, that arm accesses no memory of the task. The AIR verifier proves operand
/// definedness and dominance, but it sees instructions, not their position relative to the
/// hook in the arm, so this property rested on the shape the emitter assembles -- panic
/// rather than refuse, because a refusal would hide a stray post-hook access behind the
/// fallback lowering (same reasoning as `assertFramePrologueSlotsWritten`).
///
/// Only direct operands are chased (`task` itself and the hook's field pointer into it); a
/// pointer laundered through another instruction would need the same scrutiny at review.
pub fn assertNoTaskAccessAfterHook(
    sema: *const Sema,
    arm: []const Air.Inst.Index,
    tail_start: usize,
    task_ref: Air.Inst.Ref,
    hook_field_ptr_inst: ?Air.Inst.Index,
) void {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (arm[tail_start..]) |inst| {
        const tag = tags[@intFromEnum(inst)];
        const accessed_ref: Air.Inst.Ref = switch (tag) {
            .struct_field_ptr,
            .struct_field_ptr_index_0,
            .struct_field_ptr_index_1,
            .struct_field_ptr_index_2,
            .struct_field_ptr_index_3,
            => fieldPtrBase(sema, inst),
            .load => datas[@intFromEnum(inst)].ty_op.operand,
            .store, .store_safe, .set_union_tag => datas[@intFromEnum(inst)].bin_op.lhs,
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
        try enumFieldRef(pt, state_tag_ty, TaskStateIndex.yielded),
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
        // completion -> .done. The cancel flag is the task's canceling field, isomorphic
        // with the flag expandCancelOne reads.
        const bool_ty = Type.fromInterned(.bool_type);
        const cancel_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
            sequence.task_ref,
            TaskHeadLayout.canceling,
        );
        const is_canceling_inst = try writer.appendLoad(
            Air.internedToRef(bool_ty.toIntern()),
            cancel_ptr_inst.toRef(),
        );
        const canceled_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.canceled),
        );
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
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
        );
        try setBlockBody(sema, done_block_inst, &.{done_cond_inst});
        try outer_else.appendSlice(sema.gpa, &.{ cancel_ptr_inst, is_canceling_inst, done_block_inst });
    } else {
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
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
    );
    try setBlockBody(sema, sequence.outer_block_inst, &.{outer_cond_inst});
    assertNoTaskAccessAfterHook(
        sema,
        outer_else.items,
        tail_start,
        sequence.task_ref,
        if (hook_inst_count == 2) hook_insts[0] else null,
    );
}
