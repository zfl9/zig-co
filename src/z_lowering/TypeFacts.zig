//! Shared type facts and type-derived values in the lowering pass.
//!
//! These helpers answer Sema type questions and build the type-derived AIR refs or pointer types the
//! lowering pass needs. They read no AIR, so they live apart from `AirView.zig`.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;

/// The one value a type has, or null when it has more than one possible value. This is
/// `Sema.typeHasOnePossibleValue` wrapped for the pass: the model gives `void`, zero-width
/// aggregates, one-variant enums/unions and an empty enum a single value, and `noreturn` the value
/// `unreachable`.
///
/// `Type.hasRuntimeBitsSema` answers the same value-semantic question for a type that can carry a
/// runtime value -- its doc names the two reasons it can be false, comptime-only and one possible
/// value -- and the pass's other type-presence checks ask that Sema-resolving predicate. The
/// answers diverge only for comptime-only types (`type`, `comptime_int`), which have neither a
/// runtime size nor a single value; Sema keeps them out of runtime positions (a parameter must be
/// declared `comptime`, an argument whose type is comptime-only is instantiated as a comptime
/// argument, and `Sema.failIfUserRetComptimeOnly` refuses the declaration), so every value that
/// reaches the pass sees the two agree. `paramNeedsSlot` still asks this function rather than
/// `hasRuntimeBitsSema`: the callee's `.arg` sequence is built from `Sema.typeHasOnePossibleValue`
/// itself (`Zcu.PerThread.analyzeFnBodyInner`), so the caller's slot count has to answer the
/// identical question or it writes into the wrong fields.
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

/// One field of the enum type `enum_ty` as an AIR ref, named by its field index. Callers need it for
/// both enums involved: the task head's state union tag and the DriveStatus return. Neither order is
/// trusted from here -- `TaskAbi.Head.resolve` proves the state variants by name and `getZDriveStatusType`
/// proves the two drive statuses -- so a reorder fails where each type is published, not here.
pub fn enumFieldRef(pt: Zcu.PerThread, enum_ty: Type, field_idx: u32) std.mem.Allocator.Error!Air.Inst.Ref {
    return Air.internedToRef((try pt.enumValueFieldIndex(enum_ty, field_idx)).toIntern());
}

/// Pointer type for storage whose address carries the pointee's own alignment: the pass's one spelling
/// of an `*T` derivation, and the same shape as upstream's `pt.singleMutPtrType` (a pointer type whose
/// child is `pointee`, with no alignment override). It is kept as a named helper because the *intent*
/// is the contract here: the allocation base is aligned to the task's and the frame's alignment, and
/// the frame offset is padded so the frame starts aligned, so a typed frame field yields a naturally
/// aligned address. Every `*T` the pass derives -- the frame access, each frame field, the task/state/
/// cancel pointers, the child-frame casts and the backfilled allocation arguments -- is spelled through
/// this helper, so a later change to the derived shape cannot leave half the sites on the old one. Byte
/// arithmetic uses a deliberately wide `[*]u8` pointer before the final bitcast, which is a different
/// derivation and says so.
///
/// Promising less than the address offers is not merely wasteful -- LLVM treats an atomic or vector
/// access through a byte-aligned pointer as unaligned -- so `EmittedBody`'s slot-align check rejects
/// every `struct_field_ptr` taken directly from the frame base and the result pointer when their
/// pointee alignment differs from this form. Child-frame casts and user-applied bitcasts are outside
/// that check; the pass keeps them aligned by deriving them from this same shape.
pub fn naturalPtrType(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Type {
    return pt.ptrType(.{
        .child = pointee.toIntern(),
    });
}

/// `naturalPtrType` as the AIR ref an instruction or writer operand takes.
pub fn naturalPtrRef(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Air.Inst.Ref {
    return Air.internedToRef((try naturalPtrType(pt, pointee)).toIntern());
}

/// An explicit pointer type (`pt.ptrType`) as the AIR ref a writer operand takes.
pub fn ptrTypeRef(pt: Zcu.PerThread, info: InternPool.Key.PtrType) std.mem.Allocator.Error!Air.Inst.Ref {
    return Air.internedToRef((try pt.ptrType(info)).toIntern());
}

/// The const counterpart of `naturalPtrType` for storage the pass only reads, such as the hidden
/// `params` tuple pointer the callee unpacks. The const qualifier is part of the `?*const anyopaque`
/// ABI type, so a read-only derivation cannot reuse the mutable spelling.
pub fn naturalConstPtrType(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Type {
    return pt.ptrType(.{
        .child = pointee.toIntern(),
        .flags = .{ .is_const = true },
    });
}

/// `naturalConstPtrType` as the AIR ref an instruction or writer operand takes.
pub fn naturalConstPtrRef(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Air.Inst.Ref {
    return Air.internedToRef((try naturalConstPtrType(pt, pointee)).toIntern());
}

/// The canonical null value of an optional type as the AIR ref a writer operand takes.
pub fn nullValueRef(pt: Zcu.PerThread, opt_ty: Type) std.mem.Allocator.Error!Air.Inst.Ref {
    return Air.internedToRef((try pt.nullValue(opt_ty)).toIntern());
}

/// Resolve an inferred-error-set type to its concrete error union. Reads only the post-body memo,
/// so callers run after the owning body is analyzed. `null` means the set is still open: the caller
/// refuses rather than sizing a guess. Allocation failures propagate, so an "unresolved" report
/// keeps naming the fact actually observed instead of an allocation problem.
pub fn resolveInferredErrorSetUnion(pt: Zcu.PerThread, ty: Type) std.mem.Allocator.Error!?Type {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    if (ty.zigTypeTag(zcu) != .error_union) return ty;
    const set_idx = ip.errorUnionSet(ty.toIntern());
    if (ip.indexToKey(set_idx) != .inferred_error_set_type) return ty;
    const ies_func = zcu.funcInfo(ip.iesFuncIndex(set_idx));
    const resolved = ies_func.resolvedErrorSetUnordered(ip);
    if (resolved == .none) return null;
    const payload = Type.fromInterned(ip.errorUnionPayload(ty.toIntern()));
    return try pt.errorUnionType(Type.fromInterned(resolved), payload);
}
