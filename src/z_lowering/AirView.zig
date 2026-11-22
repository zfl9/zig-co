//! AIR view, body reader, and shared type/ABI helpers in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   AIR view and body reader
// ==== AIR view and body reader ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;
const log = FailureChannel.log;

/// One field pointer decoded: the base the field belongs to, the field index the instruction names,
/// and the pointer type it claims for the field. The first four source indices are tags of their own
/// (the base rides in the operand, the index is implied), while `struct_field_ptr` carries both in an
/// `Air.StructField` extra. Decoding the two shapes here is what keeps the spawn prologue check, the
/// field-pointer type read and the no-task-access audit from disagreeing about which word is which.
pub const FieldPtr = struct {
    base: Air.Inst.Ref,
    field_idx: u32,
    ptr_ty: Air.Inst.Ref,
};

pub fn fieldPtrOf(sema: *const Sema, inst: Air.Inst.Index) ?FieldPtr {
    const data = dataOf(sema, inst);
    return switch (tagOf(sema, inst)) {
        .struct_field_ptr => blk: {
            const struct_field = of(sema).extraData(Air.StructField, data.ty_pl.payload).data;
            break :blk .{
                .base = struct_field.struct_operand,
                .field_idx = struct_field.field_index,
                .ptr_ty = data.ty_pl.ty,
            };
        },
        .struct_field_ptr_index_0 => .{ .base = data.ty_op.operand, .field_idx = 0, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_1 => .{ .base = data.ty_op.operand, .field_idx = 1, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_2 => .{ .base = data.ty_op.operand, .field_idx = 2, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_3 => .{ .base = data.ty_op.operand, .field_idx = 3, .ptr_ty = data.ty_op.ty },
        else => null,
    };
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

/// Read-only AIR view over the live Sema tables. Views rebuild on every call: appends may
/// reallocate, never hold one across appends.
pub fn of(sema: *const Sema) Air {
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
/// that mapping, so a container cannot be rewritable in one walk and unhandled in another. The
/// switch is the set of containers this pass rewrites, not every tag that owns an extra payload;
/// adding a rewrite site is what adds a row here.
pub fn setPayload(sema: *Sema, inst: Air.Inst.Index, payload: u32) void {
    const data_ptr = dataPtrOf(sema, inst);
    const tag = tagOf(sema, inst);
    switch (tag) {
        .block, .loop, .dbg_inline_block => data_ptr.ty_pl.payload = payload,
        .cond_br, .@"try", .switch_br, .loop_switch_br => data_ptr.pl_op.payload = payload,
        else => abortCompilation("setPayload on non-rewritable container tag: {s}", .{@tagName(tag)}),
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
    // Reserve the header and its members together: a second growth would move a slice a caller
    // took from `air_extra` before this call.
    const payload_words = @typeInfo(Air.Block).@"struct".fields.len + members.len;
    try sema.air_extra.ensureUnusedCapacity(gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.Block{ .body_len = @intCast(members.len) });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    return payload;
}

/// Point `owner`'s body payload at a freshly appended member list (see `appendBodyWords`). One
/// statement for the block bodies the drive, cancel and terminal sequences open, so their header
/// lengths cannot drift from the members they name.
pub fn setBlockBody(sema: *Sema, owner: Air.Inst.Index, members: []const Air.Inst.Index) Zcu.SemaError!void {
    setPayload(sema, owner, try appendBodyWords(sema, members));
}

/// Check a window against a live table length without overflowing the addition.
fn windowFits(total: usize, start: usize, len: usize) bool {
    return start <= total and len <= total - start;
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
    if (end > std.math.maxInt(u32))
        abortCompilation("body offset outside u32 range: end={d}", .{end});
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
    const off = byte_off / @sizeOf(u32);
    if (start < base or byte_off % @sizeOf(u32) != 0 or !windowFits(items.len, off, body.len))
        abortCompilation("body slice outside live extra (len={d} live={d})", .{ body.len, items.len });
    if (off > std.math.maxInt(u32) or body.len > std.math.maxInt(u32))
        abortCompilation("body slice outside u32 range: off={d} len={d}", .{ off, body.len });
    return .{
        .sema = sema,
        .off = @intCast(off),
        .len = @intCast(body.len),
        .extra_len = items.len,
    };
}

/// One field of the enum type `enum_ty` as an AIR ref, named by its field index. Callers need it for
/// both enums involved: the task head's state union tag and the DriveStatus return. Neither order is
/// trusted from here -- `TaskHead.resolve` proves the state variants by name and `getZDriveStatusType`
/// proves the two drive statuses -- so a reorder fails at the head, not here.
pub fn enumFieldRef(pt: Zcu.PerThread, enum_ty: Type, field_idx: u32) !Air.Inst.Ref {
    return Air.internedToRef((try pt.enumValueFieldIndex(enum_ty, field_idx)).toIntern());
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

/// Nested-body decoding (read-only, zero mutation; null = out-of-bounds / bad shape). Only the
/// container tags listed below have children here: a switch's case and else bodies are expanded by
/// the callers, which walk each prong body and ask this function about the instructions inside it.
///
/// Each slot holds the pass's offset handle (`BodyRef`) instead of a count beside a fixed slice
/// array: a block owns one body and a `cond_br` two, and an absent arm is `null` rather than a slot
/// no reader may look at. Callers walk the pair, skip the absent side, and consume through `get()`
/// at the walk, so the handle re-derives the live base instead of pinning a slice. `borrowBody`
/// records only the offset and length; the ranges were bounds-checked above.
///
/// Payload arithmetic is done in `usize` before any `extra` read. The offset stored in an AIR
/// instruction is `u32`, but the additions that locate a trailing body are not: doing them in
/// `u32` could wrap in a safety-off build and turn a bad shape into a valid-looking window.
const ChildBodies = struct { bodies: [2]?BodyRef = .{ null, null } };

pub fn childrenOf(sema: *const Sema, inst: Air.Inst.Index) ?ChildBodies {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const extra_items = sema.air_extra.items;
    const extra_len = extra_items.len;
    const inst_idx = @intFromEnum(inst);
    var children: ChildBodies = .{};
    switch (tags[inst_idx]) {
        .block, .loop => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 1)) return null;
            const body_len: u32 = extra_items[payload];
            const body_start = payload + 1;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .dbg_inline_block => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 2)) return null;
            const body_len: u32 = extra_items[payload + 1]; // {func, body_len}
            const body_start = payload + 2;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .cond_br => {
            const payload: usize = datas[inst_idx].pl_op.payload;
            const header_len: usize = @typeInfo(Air.CondBr).@"struct".fields.len;
            if (!windowFits(extra_len, payload, header_len)) return null;
            const cond_extra = of(sema).extraData(Air.CondBr, payload);
            const then_len: usize = cond_extra.data.then_body_len;
            const else_len: usize = cond_extra.data.else_body_len;
            const body_start = cond_extra.end;
            if (!windowFits(extra_len, body_start, then_len)) return null;
            if (!windowFits(extra_len, body_start + then_len, else_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, @intCast(then_len));
            children.bodies[1] = borrowBody(sema, body_start + then_len, @intCast(else_len));
        },
        .@"try", .try_cold => {
            const payload: usize = datas[inst_idx].pl_op.payload;
            if (!windowFits(extra_len, payload, 1)) return null;
            const body_len: u32 = extra_items[payload]; // Try{body_len}
            const body_start = payload + 1;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .try_ptr, .try_ptr_cold => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 2)) return null;
            const body_len: u32 = extra_items[payload + 1]; // TryPtr{ptr, body_len}
            const body_start = payload + 2;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        else => {},
    }
    return children;
}

/// Pointer type for storage whose address carries the pointee's own alignment. Every site uses this
/// form now: the allocation base is aligned to the task's and the frame's alignment, the frame offset
/// is padded so the frame starts aligned, and a typed frame field therefore yields a naturally
/// aligned address. Promising less than the
/// address offers is not merely wasteful -- LLVM treats an atomic or vector access through a
/// byte-aligned pointer as unaligned -- so `check` rejects any frame-derived pointer that
/// still asks for byte alignment, which turns a missed site into a failure rather than a misaligned
/// access.
pub fn naturalPtrType(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Type {
    return pt.ptrType(.{
        .child = pointee.toIntern(),
    });
}
