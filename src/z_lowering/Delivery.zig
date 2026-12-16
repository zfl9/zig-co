//! Delivery place algebra in the lowering pass.
//!
//! Call-result placement has several shapes: `Emitter.callResultLocation` resolves the callee's
//! result pointer for `.result`, `.value_container`, the loop-switch slot, and the caller-side
//! stack/frame slots. Root zfns driven by `@spawn`/`@resume`/`@cancel` receive theirs from
//! `TaskSpawn`/`TaskDrive`: the address of `task.state.done`'s payload, or a typed null when the
//! result has no runtime bits.
//!
//! This module owns the store-shaped target: when a `zcall` site's only laid-down reader is a store
//! and the destination admits the callee's write, the store steps aside and the destination becomes
//! the callee's result pointer. The `zcall` call sits after the site's continuation label, so every
//! drive (one entry into the lowered zfn) that executes the site re-invokes the lowered callee and
//! must derive that pointer in the current drive. `compileDeliveryPlace` compiles the destination into
//! a `DeliveryRoot` plus replayable `DeliveryStep`s before the prologue rewrites source operands, so
//! emission derives the same address on the drive that performs the store. Admission of a store-shaped
//! target belongs to `PlanTables`, which owns the step table.
//!
//! The direct promoted-local destination is the one store shape that needs no replay: `rewriteStorage`
//! re-points the store's operand at an entry-zone frame pointer, so `StoreDestinationOrigin.operand`
//! carries it. Every other admitted place is compiled here as `.rederived` and replayed by
//! `Emitter.replayDeliveryPlace`.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const ParamFact = @import("./ParamFact.zig");

/// A delivery destination compiled into the steps the emitter replays. The admission builds it from
/// the AIR as it stands *before* the prologue rewrites the source's operands, and that is the point
/// rather than an optimization: `rewriteStorage` re-points a user parameter's `.arg` at the load that
/// reads its frame slot and a promoted local's `alloc` at a slot pointer, so a walk over the emitted
/// body would have to decode spellings the admission never admitted (a load, in particular, is a
/// value rather than a place). Recording the place as admitted is what keeps the two halves of the
/// decision from disagreeing about the same leaf.
///
/// The derivations live in `PlanTables.delivery_steps` and are replayed by position: the list
/// outlives the AIR appends the replay performs, a reader takes one element per iteration rather
/// than binding a slice, and no borrow of it crosses an append.
pub const DeliveryPlace = struct {
    /// The value the derivation starts from: storage this drive already names.
    root: DeliveryRoot,
    /// Position of the first derivation in `PlanTables.delivery_steps`.
    step_pos: u32,
    step_count: u32,
};

/// What a delivery derives first, before any step over it. Every arm names storage the drive
/// that performs the store already holds, so replaying it yields this drive's address rather than the
/// one the first drive parked.
pub const DeliveryRoot = union(enum) {
    /// The value itself, with no instruction to emit: the zfn hidden ABI argument this drive receives
    /// (the frame pointer a slot pointer is projected off) or an interned constant address. Both name
    /// the same value on every drive and every thread -- the ABI argument is handed to each drive, and
    /// the constant's address is settled before the program runs -- so neither needs a fresh
    /// derivation after the label.
    constant_or_abi_arg: Air.Inst.Ref,
    /// A promoted local's storage. The prologue derives the same field pointer for the local's slot, so
    /// the replay names the slot the prologue fills; a local the promotion decision kept on the stack
    /// is refused, because its `alloc` names the first drive's stack.
    local: Air.Inst.Index,
    /// A user parameter's value: the frame slot the call setup wrote once, before the first drive. The
    /// `.arg` itself holds no address on any drive (`airArg` lowers it to `undef`), so the slot is the
    /// only way to name it.
    param: ParamSlot,
    /// A runtime nav's address, asked of the drive -- and therefore the thread -- that runs the step:
    /// the frontend emits the `runtime_nav_ptr` for a nav whose address is only known at runtime
    /// (thread-local storage, a dllimport, a pcrel relocation). Its payload is comptime only, so the
    /// copy is the same question the source asked.
    nav: Air.Inst.Index,
};

/// One derivation over the `DeliveryRoot`, or over the step before it. The emitter appends these in
/// list order after the continuation label, so the last one is the destination.
///
/// Both steps are pointer arithmetic over storage the drive already names. A destination that
/// bottoms out in a value is refused instead of replayed: recomputing it would name what the first
/// drive computed. An element view is pure only over a comptime index, for the same reason.
pub const DeliveryStep = union(enum) {
    /// A field projection over the previous step, carrying the pointer type it claims and the field
    /// index inside it.
    field_ptr: FieldProjection,
    /// A cast of the previous step.
    bitcast: Air.Inst.Ref,
    /// An element view over a slice value the previous step produced. Kept although no current AIR
    /// shape reaches it: a write destination's slice value always comes from the cell Sema
    /// materializes for it, and that `load` is refused, so no corpus case exercises this step. A
    /// frontend that stops materializing the slice -- a port to a newer AstGen/Sema may -- makes it
    /// reachable again, and the comptime-index rule in `compileDeliveryPlace` is what keeps that
    /// shape sound. Delete it only together with evidence that no frontend can name the slice
    /// place without that cell.
    slice_elem_ptr: ElemProjection,
};

const FieldProjection = struct { ptr_ty: Air.Inst.Ref, field: u32 };

/// The element pointer type and a comptime index: `Air.Bin`'s `.lhs` is the slice value, which is
/// the previous step, so only the pair that names the elements travels.
const ElemProjection = struct { ptr_ty: Air.Inst.Ref, index: Air.Inst.Ref };

/// One frame parameter's slot: the `.arg` that names the value and the frame field that holds it.
/// The pair travels together because neither half follows from the other at the delivery point --
/// the field comes from the ABI order, the type from the `.arg`.
const ParamSlot = struct { arg_inst: Air.Inst.Index, field: u32 };

/// Compile one destination place into the steps the emitter replays after the continuation label,
/// appending the derivations to `steps`; null when the place is not one this pass can derive again.
///
/// The walk is leaf first: the deepest operand decides the root, and each projection or cast appends
/// its step on the way back out, so the list is already in emission order. It runs before
/// `rewriteStorage`, which is the reason a list exists at all (see `PlanTables.compileStoreDestination`):
/// a leaf is recorded as the source wrote it -- an `.arg`, an `alloc` -- and never as the spelling the
/// rewrite replaces it with.
pub fn compileDeliveryPlace(
    sema: *const Sema,
    steps: *std.ArrayListUnmanaged(DeliveryStep),
    alloc_frame: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    param_fact: *const ParamFact,
    ref: Air.Inst.Ref,
) Zcu.SemaError!?DeliveryRoot {
    const dest_inst = ref.toIndexAllowNone() orelse {
        // No instruction lays this pointer down, so the `Ref` is a constant the frontend interned:
        // `toInternedAllowNone` is the only other encoding it has.
        const interned_idx = ref.toInternedAllowNone() orelse return null;
        if (!internedLocationSurvivesResume(&sema.pt.zcu.intern_pool, interned_idx)) return null;
        return DeliveryRoot{ .constant_or_abi_arg = ref };
    };
    if (InstView.fieldPtrOf(sema, dest_inst)) |field_ptr| {
        const base = try compileDeliveryPlace(sema, steps, alloc_frame, param_fact, field_ptr.base) orelse return null;
        try steps.append(sema.gpa, .{ .field_ptr = .{
            .ptr_ty = field_ptr.ptr_ty,
            .field = field_ptr.field_idx,
        } });
        return base;
    }
    return switch (AirView.tagOf(sema, dest_inst)) {
        // The payload is comptime, so the copy asks the same question on the drive, and on the
        // thread, that runs the step.
        .runtime_nav_ptr => DeliveryRoot{ .nav = dest_inst },
        .bitcast => blk: {
            const bitcast = InstView.dataAs(sema, dest_inst, .ty_op);
            const base = try compileDeliveryPlace(sema, steps, alloc_frame, param_fact, bitcast.operand) orelse
                return null;
            try steps.append(sema.gpa, .{ .bitcast = bitcast.ty });
            break :blk base;
        },
        // An element view over a slice value the steps derive. The index must be comptime: a runtime
        // index is a value the first drive computed, and replaying it would name that drive's. No
        // current AIR shape reaches this arm -- a write destination's slice value is a `load` of the
        // cell Sema materializes, which the tag switch refuses -- so this rule has no corpus pin. It
        // stays for a frontend that names the slice place without that cell (see
        // `DeliveryStep.slice_elem_ptr`).
        .slice_elem_ptr => blk: {
            const elem = InstView.payloadAs(sema, dest_inst, .ty_pl_bin);
            if (elem.rhs.toInternedAllowNone() == null) return null;
            const base = try compileDeliveryPlace(sema, steps, alloc_frame, param_fact, elem.lhs) orelse return null;
            try steps.append(sema.gpa, .{ .slice_elem_ptr = .{
                .ptr_ty = elem.ty,
                .index = elem.rhs,
            } });
            break :blk base;
        },
        // A promoted local: the frame holds the storage, and `rewriteStorage` derives the same slot
        // pointer in the entry zone. A local the promotion decision left on the stack is refused:
        // its `alloc` is the first drive's stack address.
        .alloc => if (alloc_frame.contains(dest_inst)) DeliveryRoot{ .local = dest_inst } else null,
        // A user parameter's leaf follows its published passing mode: a `frame` parameter has a
        // persistent frame slot, a `stack` parameter lives only in the first drive's tuple and is
        // refused as a place root, and an `.arg` outside the user entries is one of the hidden ABI
        // arguments. The entry decides how the step is replayed, not whether the instruction has a
        // leaf.
        .arg => blk: {
            const entry = param_fact.entryOf(dest_inst) orelse
                break :blk DeliveryRoot{ .constant_or_abi_arg = ref };
            switch (entry.passing_mode) {
                .none => break :blk null,
                .frame => break :blk DeliveryRoot{ .param = .{ .arg_inst = dest_inst, .field = entry.frameField() } },
                .stack => break :blk null,
            }
        },
        else => null,
    };
}

/// Whether an interned constant pointer names the same address in every drive: the constant leaf of
/// `compileDeliveryPlace`, and the guard the whole place decision rests on.
fn internedLocationSurvivesResume(ip: *const InternPool, interned_idx: InternPool.Index) bool {
    return switch (ip.indexToKey(interned_idx)) {
        .ptr => |ptr| constAddressSurvivesResume(ip, ptr.base_addr),
        else => false,
    };
}

/// Whether the base address a constant pointer names is the same address in every drive. The two
/// admitted bases are the ones whose value is settled before the program runs and does not depend on
/// which thread or drive asks: a `nav` (a global's storage) unless it is thread-local, and an
/// anonymous declaration (`uav`).
///
/// The projections that cannot move such an address inherit the answer, because they only add a fixed
/// byte offset: `field` adds the field's offset, and the error-union and optional payload projections
/// add theirs. `int`, `comptime_field`, `arr_elem` and `comptime_alloc` do not inherit it: the first
/// is a raw address the program computed, the second and third are comptime-only values with no
/// runtime storage at all (the codegen refuses them), and the last names Sema's own storage.
fn constAddressSurvivesResume(ip: *const InternPool, base: InternPool.Key.Ptr.BaseAddr) bool {
    return switch (base) {
        .nav => |nav| !isThreadlocalNav(ip, nav),
        .uav => true,
        .field => |field| switch (ip.indexToKey(field.base)) {
            .ptr => |ptr| constAddressSurvivesResume(ip, ptr.base_addr),
            else => false,
        },
        .eu_payload => |eu_ptr| constAddressSurvivesResumeInterned(ip, eu_ptr),
        .opt_payload => |opt_ptr| constAddressSurvivesResumeInterned(ip, opt_ptr),
        .int, .comptime_field, .arr_elem, .comptime_alloc => false,
    };
}

/// The same question for a base that names another interned pointer, which the payload projections
/// need: they store the inner pointer by value rather than by `BaseAddr`.
fn constAddressSurvivesResumeInterned(ip: *const InternPool, ptr_idx: InternPool.Index) bool {
    return switch (ip.indexToKey(ptr_idx)) {
        .ptr => |ptr| constAddressSurvivesResume(ip, ptr.base_addr),
        else => false,
    };
}

/// Whether a `nav` names thread-local storage. Wrapper so the recursion above stays a pure question
/// about addresses; the flag itself lives on the resolved value, not on the `Nav`.
fn isThreadlocalNav(ip: *const InternPool, nav_index: InternPool.Nav.Index) bool {
    const nav = ip.getNav(nav_index);
    return switch (nav.status) {
        // `unresolved` has no answer this pass may rely on, and such a `nav` cannot reach runtime
        // code; refusing is sound and avoids the accessor's assert.
        .unresolved => true,
        .type_resolved, .fully_resolved => nav.isThreadlocal(ip),
    };
}
