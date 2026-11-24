//! Call delivery admission in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Call delivery admission
// ==== Call delivery admission ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const alwaysAssert = FailureChannel.alwaysAssert;

/// Where a call result value lands when it has exactly one consumer and that consumer is a
/// delivery shape: a `ret` reads the function result location, a `br` into a value container reads
/// that block's own frame slot, or a store names its destination directly. Every other consumer
/// shape (and every multi-consumer call site) takes the caller-side slot instead. A
/// `switch_dispatch` is not a target here: its slot is recorded in `PlanTables.dispatch_delivery`
/// and settled with the other placements (see `PlanTables.collectCallResults`).
pub const CallResultTarget = union(enum) {
    result,
    container: Air.Inst.Index,
    /// The single consumer is a store of the result, so the store steps aside for the callee's own
    /// write. `collectCallResults` records the shape as a candidate; the layout's admission accepts
    /// it only when the delivery can name that destination on the resumed side (see
    /// `compileStoreDestination`), and drops the entry for the caller-side slot otherwise.
    store: StoreDelivery,
};

/// The origin of a store delivery's destination: which way the address is obtained after the call
/// site's continuation label. The admission decides it and the emitter acts on it, which is why the
/// target carries the answer instead of a second table keyed by the site: a table the emitter missed
/// would silently hand the callee `undef`, while a tagged union makes the emitter's switch total.
const StoreDestinationOrigin = union(enum) {
    /// The site was collected before the frame existed, so no answer is available yet. `SlotLayout`'s
    /// admission replaces this tag before anything reads the target, and the emitter treats a
    /// remaining one as the phase break it is rather than as a destination.
    undecided,
    /// The prologue already derived the destination: the store names an `alloc` the frame took, so
    /// `rewriteStorage` has re-pointed every use of it at a field pointer the entry zone emits above
    /// every continuation. The emitter reads the store's own operand, which is that pointer; nothing
    /// has to be replayed, because the material is already in the body.
    operand,
    /// The destination is a place the delivery derives again after the label, compiled into steps
    /// where the admission read it (see `DeliveryPlace`).
    rederived: DeliveryPlace,
};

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
    /// The value itself, with no instruction to emit: a hidden `.arg` this drive receives (the frame
    /// pointer a slot pointer is projected off) or an interned constant address. Neither is rewritten,
    /// and neither depends on which drive or thread asks. "Held" means already in hand here, never a
    /// value saved across a suspension.
    held: Air.Inst.Ref,
    /// A promoted local's storage. The prologue derives the same field pointer for the local's slot, so
    /// the replay names the slot the prologue fills; a local the promotion decision kept on the stack
    /// is refused, because its `alloc` names the first drive's stack.
    local: Air.Inst.Index,
    /// A user parameter's value: the frame slot the call setup wrote once, before the first drive. The
    /// `.arg` itself holds no address on any drive (`airArg` lowers it to `undef`), so the slot is the
    /// only way to name it.
    param: ParamSlot,
    /// A `threadlocal` nav's address, asked of the drive -- and therefore the thread -- that runs the
    /// step. Its payload is comptime only, so the copy is the same question the source asked.
    nav: Air.Inst.Index,
};

/// One derivation over the `DeliveryRoot`, or over the step before it. The emitter appends these in
/// list order after the continuation label, so the last one is the destination.
///
/// Not every step is pointer arithmetic: a destination may be read out of a cell first (`load`) or
/// viewed as an element of a slice (`slice_elem_ptr`). Both are still pure over storage the drive
/// already names -- a load only when the admission proved the cell stable (see `admittedCellOf`),
/// and an element view only when its index is comptime, since a runtime index is a value the first
/// drive computed.
pub const DeliveryStep = union(enum) {
    /// A field projection over the previous step, carrying the pointer type it claims and the field
    /// index inside it.
    field_ptr: FieldProjection,
    /// A cast of the previous step.
    bitcast: Air.Inst.Ref,
    /// A read of the storage the previous step names, carrying the type the read claims. The cell is
    /// frame storage with a single write the main body runs before any suspension can, so the bytes
    /// this drive reads are the ones the source's own read saw.
    load: Air.Inst.Ref,
    /// An element view over a slice value the previous step produced.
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

/// The frame field that holds one user parameter's slot, or null for an `.arg` outside the user
/// prefix: the hidden triple follows its own ABI order and has no frame slot. The admission, the
/// delivery's replay and the prologue's parameter rewrite all answer "which field holds this
/// parameter" through here, so the slot a delivery reads cannot drift from the one the call setup
/// wrote. The argument list is the frame's parameter order: `SlotLayout.init` appended one slot per
/// parameter that needs one (`paramNeedsSlot`), walking this same list.
fn paramSlotField(user_params: []const Air.Inst.Index, arg_inst: Air.Inst.Index) ?u32 {
    for (user_params, 0..) |candidate, slot_pos| {
        if (candidate != arg_inst) continue;
        return FrameLayout.paramSlotFieldAt(slot_pos);
    }
    return null;
}

/// A store-shaped call-result target: the store whose destination the callee fills, and the origin of
/// that destination.
const StoreDelivery = struct { store_inst: Air.Inst.Index, destination_origin: StoreDestinationOrigin };

/// Whether a call result may land in a store's destination instead of through that store.
/// The callee writes at its `ret`, which is where the store would have written, so the two agree
/// on what the destination holds and on everything read afterwards. A volatile destination
/// keeps its store, because its write is an observable event with a programmed position. The
/// destination must carry exactly the callee's result type, since the callee writes it through
/// the ABI's `*anyopaque` result pointer.
///
/// This is the type side of the admission. The lifetime side is separate and cannot be answered
/// here: the delivery reads the destination *after* the continuation label, so the address has to
/// hold a value on the resumed side too. See `compileStoreDestination`.
fn storeAcceptsCalleeResult(pt: Zcu.PerThread, sema: *const Sema, store_inst: Air.Inst.Index, callee_result_ty: Type) bool {
    const zcu = pt.zcu;
    const air = AirView.of(sema);
    const dest_ty = air.typeOf(AirView.dataOf(sema, store_inst).bin_op.lhs, &zcu.intern_pool);
    if (dest_ty.zigTypeTag(zcu) != .pointer) return false;
    const ptr_info = dest_ty.ptrInfo(zcu);
    if (ptr_info.flags.is_volatile) return false;
    // The delivery hands the callee the ABI's `*anyopaque`, which lives in the generic address space.
    // A destination in another space would need an address-space cast on the way in, and the
    // delivery emits a bitcast; refusing keeps the shape on the caller-side slot, where the store's
    // own pointer type is what the backend sees.
    if (ptr_info.flags.address_space != .generic) return false;
    return Type.fromInterned(ptr_info.child).toIntern() == callee_result_ty.toIntern();
}

/// Where a delivery store's destination comes from when `Emitter.callResultLocation` reads it, so
/// the callee may write through it instead of the store copying the value afterwards; null when the
/// delivery cannot name that destination at all.
///
/// The question is a read point, not a type. `callResultLocation` reads the destination after the
/// call site's continuation label, because that is where the resumed drive derives it again; a
/// destination laid
/// down before the suspension therefore reads a value the previous drive produced -- at best a stale
/// pointer into storage that drive had, at worst an `.arg` the backend lowers to `undef`. Either way
/// the callee's write lands nowhere the caller reads. `storeAcceptsCalleeResult` answers the type half
/// of the admission; this answers where the value comes from.
///
/// Two answers name the storage at that point.
///
/// 1. `.operand`, for an `alloc` the frame took. `rewriteStorage` re-points every use of it at a
///    field pointer the entry zone derives, and every drive re-enters the function through that
///    zone, so the pointer is this drive's own and dominates every continuation. The store keeps
///    this origin because the prologue did the work: its operand is already that pointer, so no step
///    has to be replayed for it.
/// 2. `.rederived`, for every other place the pass derives again at that point. The leaves are an
///    interned constant address (`nav`/`uav`, and the `field`/`eu_payload`/`opt_payload` projections
///    off them, which only add a fixed byte offset), a parameter's frame slot, a promoted local's
///    slot, and a `runtime_nav_ptr`; every step over one is pure -- a projection, a cast, a
///    single-written cell's `load` (see `singleWrittenCell`), or a slice element view with a
///    comptime index -- so the replay cannot name a value the first drive computed.
///    `compileDeliveryPlace` compiles the place into steps and `Emitter.replayDeliveryPlace` appends
///    them after the label, so the address is the one this drive derives.
///
/// The answer is null for every shape this cannot prove. That direction is always sound: the site
/// falls back to the caller-side slot, the store is laid down again, and the callee writes the slot
/// instead of the destination.
///
/// Compiling at admission rather than decoding the place again at emission is what keeps the two
/// halves equal: the AIR the emitter sees is not the AIR this question reads. `rewriteStorage`
/// re-points a promoted local's uses at a slot pointer and a user parameter's uses at the load that
/// reads its frame slot, so a second walk would have to decode spellings this question never
/// admitted -- and a load is a value, not a place. A step list records the place as admitted, so no
/// rewrite can change what the delivery derives.
///
/// A local the promotion decision kept on the stack does not qualify: `rewriteStorage` skips it (no
/// slot pointer exists to send its uses at) and the body lays its `alloc` down where the source wrote
/// it, so the delivery would read a pointer into the first drive's stack.
///
/// A place that bottoms out in a *value* is refused unless the value reads back from storage this
/// pass can prove unchanged: a load is admitted when its cell is single-written (`singleWrittenCell`)
/// and therefore promoted into the frame, because then every drive reads what the source's own read
/// saw -- the two corpus shapes are `p.hits` through the temporary Sema materializes for a pointer
/// parameter and `arr[1]`, and both replay `field_ptr` + `load` + the step over the value. A call
/// result, arithmetic on runtime values, and a load of a cell with more than one write are refused:
/// their value depends on what ran, not on storage the delivery can name again. An element view is
/// admitted only over a comptime index, since a runtime index is a value the first drive computed
/// (`tests/zcall-store-delivery-rewritten-cell.zig` is the negative control).
///
/// A hidden `.arg` is a leaf inside a chain but never the destination itself. As a leaf it is the
/// drive's own frame pointer -- the pointer a promoted local's slot is projected off -- while as a
/// destination it would mean storing through the raw frame, task or result pointer. No source shape
/// writes one: `Sema.zirStoreNode` tags a store into the function's result location `.ret_ptr`, and
/// `collectCallResults` never sees that tag. The refusal is stated here rather than left to the step
/// compiler, because the compiler accepts an `.arg` leaf for the projections.
///
/// A `threadlocal` global is `.rederived` rather than a constant: its address is a `runtime_nav_ptr`
/// whose payload is comptime only, so replaying it after the label is what makes the address belong
/// to the thread running this drive. `constAddressSurvivesResume`'s `isThreadlocalNav` check stays as
/// a guard for a frontend that ever interns such a pointer as a constant.
///
/// A `comptime_alloc` base is refused as well: its storage belongs to the Sema that interned it, and
/// `lowerPtr` marks the base unreachable, so it is not a runtime address this pass can hand a child.
///
/// A store whose destination is the caller's result location is not this question: `Sema.zirStoreNode`
/// tags that store `.ret_ptr` rather than `.store`, so it never reaches this predicate -- the emitter
/// skips the instruction (the tag is in `TagSets.non_register`) and `emitRet` delivers into the
/// caller's result pointer itself.
///
/// The store-delivery admission, private to the module that owns the step table. `compileStoreDestination`
/// appends to `PlanTables.delivery_steps`, so exposing it would let a caller skip the phase check below
/// and lose every direct delivery silently: reading an unfinished `alloc_frame` answers null for all
/// sites, and `direct=0` looks exactly like a refused shape. Only `settleStoreDeliveries` constructs
/// this object, after the alloc loop has placed every local.
const StoreDeliveryAdmission = struct {
    tables: *PlanTables,
    sema: *const Sema,
    /// The placements the alloc loop produced. Passed in so the phase check can tell a finished loop
    /// from an empty table instead of trusting the caller's order.
    alloc_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// Declared runtime parameters in frame order; a destination leaf names one of their slots.
    user_params: []const Air.Inst.Index,

    /// Admit or drop every store-shaped target. An admitted site keeps its entry, records the
    /// destination's origin -- compiling the place into steps when the delivery derives it again --
    /// and gains a `store_filled` marker; a dropped site loses the entry and asks for a caller-side
    /// slot. The answer and the marker are one decision, so the emitter cannot act on a store the
    /// admission did not mark, or skip one it did.
    fn settle(self: StoreDeliveryAdmission) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const tables = self.tables;
        // Keys to drop are collected first: the loop iterates the table it would mutate.
        var demoted: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer demoted.deinit(gpa);
        var target_it = tables.call_result_target.iterator();
        while (target_it.next()) |entry| {
            const store_inst = switch (entry.value_ptr.*) {
                .store => |delivery| delivery.store_inst,
                else => continue,
            };
            const origin = try compileStoreDestination(self.sema, tables, self.user_params, store_inst);
            const destination_origin = origin orelse {
                try demoted.append(gpa, entry.key_ptr.*);
                continue;
            };
            entry.value_ptr.* = .{ .store = .{
                .store_inst = store_inst,
                .destination_origin = destination_origin,
            } };
            try tables.store_filled.put(gpa, store_inst, {});
        }
        for (demoted.items) |z_inst| {
            _ = tables.call_result_target.remove(z_inst);
            try tables.call_result_frame_requests.append(gpa, z_inst);
        }
    }

    /// Every collected `alloc` ends the layout loop in either map, so the two counts summing to
    /// `alloc_insts` is the observable that the loop ran. An empty list is a function with no locals,
    /// not an unfinished collection.
    fn assertAllocPlaced(self: StoreDeliveryAdmission) void {
        const placed = self.tables.alloc_frame.count() + self.alloc_stack.count();
        alwaysAssert(
            placed == self.tables.alloc_insts.items.len,
            "store delivery settled before the local placements were final: placed={d} collected={d}",
            .{ placed, self.tables.alloc_insts.items.len },
        );
    }
};

/// Settle store-shaped call-result targets once local placement is final. The phase check lives here,
/// beside the step table's owner, so a caller cannot reach `compileStoreDestination` before the frame
/// has named its slots and turn a phase mistake into a lost optimization.
pub fn settleStoreDeliveries(
    sema: *const Sema,
    tables: *PlanTables,
    alloc_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    user_params: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const admission: StoreDeliveryAdmission = .{
        .tables = tables,
        .sema = sema,
        .alloc_stack = alloc_stack,
        .user_params = user_params,
    };
    admission.assertAllocPlaced();
    try admission.settle();
}

/// The step compiler behind `settleStoreDeliveries`. It appends to `tables.delivery_steps` on success
/// and leaves the list unchanged on a refusal; its only caller owns the admission that proves the
/// phase has run.
fn compileStoreDestination(
    sema: *const Sema,
    tables: *PlanTables,
    user_params: []const Air.Inst.Index,
    store_inst: Air.Inst.Index,
) Zcu.SemaError!?StoreDestinationOrigin {
    const dest_ref = AirView.dataOf(sema, store_inst).bin_op.lhs;
    if (dest_ref.toIndexAllowNone()) |dest_inst| {
        switch (AirView.tagOf(sema, dest_inst)) {
            // The prologue's own derivation: the store's operand is the slot pointer the entry zone
            // emits, so the delivery needs no steps (see the doc's first answer).
            .alloc => {
                if (!tables.alloc_frame.contains(dest_inst)) return null;
                return StoreDestinationOrigin{ .operand = {} };
            },
            // A hidden `.arg` names the drive's raw frame, task or result pointer, which no source
            // shape stores through (see the doc). The step compiler accepts an `.arg` leaf for the
            // projections, so the refusal belongs to the destination itself.
            .arg => if (paramSlotField(user_params, dest_inst) == null) return null,
            else => {},
        }
    }
    // The place is compiled before `rewriteStorage` runs, so every step names the place as the
    // source wrote it. A refusal must leave the list where it started: `compileDeliveryPlace`
    // appends only after its operand compiled, and this assertion is what keeps a future step that
    // appends first from leaving a dead range behind.
    const step_pos: u32 = @intCast(tables.delivery_steps.items.len);
    const compiled = try compileDeliveryPlace(sema, tables, user_params, dest_ref);
    const root = compiled orelse {
        alwaysAssert(
            tables.delivery_steps.items.len == step_pos,
            "a refused delivery place left steps behind: len={d} expected={d}",
            .{ tables.delivery_steps.items.len, step_pos },
        );
        return null;
    };
    return StoreDestinationOrigin{ .rederived = .{
        .root = root,
        .step_pos = step_pos,
        .step_count = @intCast(tables.delivery_steps.items.len - step_pos),
    } };
}

/// Compile one destination place into the steps the emitter replays after the continuation label,
/// appending the derivations to `PlanTables.delivery_steps`; null when the place is not one this pass
/// can derive again.
///
/// The walk is leaf first: the deepest operand decides the root, and each projection or cast appends
/// its step on the way back out, so the list is already in emission order. It runs before
/// `rewriteStorage`, which is the reason a list exists at all (see `compileStoreDestination`): a leaf
/// is recorded as the source wrote it -- an `.arg`, an `alloc` -- and never as the spelling the
/// rewrite replaces it with.
fn compileDeliveryPlace(
    sema: *const Sema,
    tables: *PlanTables,
    user_params: []const Air.Inst.Index,
    ref: Air.Inst.Ref,
) Zcu.SemaError!?DeliveryRoot {
    const dest_inst = ref.toIndexAllowNone() orelse {
        // No instruction lays this pointer down, so the `Ref` is a constant the frontend interned:
        // `toInternedAllowNone` is the only other encoding it has.
        const interned_idx = ref.toInternedAllowNone() orelse return null;
        if (!internedLocationSurvivesResume(&sema.pt.zcu.intern_pool, interned_idx)) return null;
        return DeliveryRoot{ .held = ref };
    };
    if (AirView.fieldPtrOf(sema, dest_inst)) |field_ptr| {
        const base = try compileDeliveryPlace(sema, tables, user_params, field_ptr.base) orelse return null;
        try tables.delivery_steps.append(sema.gpa, .{ .field_ptr = .{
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
            const bitcast = AirView.dataOf(sema, dest_inst).ty_op;
            const base = try compileDeliveryPlace(sema, tables, user_params, bitcast.operand) orelse
                return null;
            try tables.delivery_steps.append(sema.gpa, .{ .bitcast = bitcast.ty });
            break :blk base;
        },
        // A read of a cell the admission proved stable: the single write ran in the main body,
        // before any suspension could, so the frame holds the value on every drive and re-reading
        // it after the label yields what the source's own read saw. The pointer chain compiles like
        // any other place, so a cast over the cell replays before the read.
        .load => blk: {
            const load = AirView.dataOf(sema, dest_inst).ty_op;
            _ = admittedCellOf(sema, tables, load.operand) orelse return null;
            const base = try compileDeliveryPlace(sema, tables, user_params, load.operand) orelse
                return null;
            try tables.delivery_steps.append(sema.gpa, .{ .load = load.ty });
            break :blk base;
        },
        // An element view over a slice value the steps derive. The index must be comptime: a runtime
        // index is a value the first drive computed, and replaying it would name that drive's.
        .slice_elem_ptr => blk: {
            const elem = AirView.dataOf(sema, dest_inst).ty_pl;
            const bin = AirView.headerOf(sema, Air.Bin, dest_inst, elem.payload).data;
            if (bin.rhs.toInternedAllowNone() == null) return null;
            const base = try compileDeliveryPlace(sema, tables, user_params, bin.lhs) orelse return null;
            try tables.delivery_steps.append(sema.gpa, .{ .slice_elem_ptr = .{
                .ptr_ty = elem.ty,
                .index = bin.rhs,
            } });
            break :blk base;
        },
        // A promoted local: the frame holds the storage, and `rewriteStorage` derives the same slot
        // pointer in the entry zone. A local the promotion decision left on the stack is refused:
        // its `alloc` is the first drive's stack address.
        .alloc => if (tables.alloc_frame.contains(dest_inst)) DeliveryRoot{ .local = dest_inst } else null,
        // A parameter is a leaf either way: a user parameter's value is frame storage the call setup
        // wrote, and the hidden triple are real drive arguments. Which of the two it is decides how
        // the step is replayed, not whether the place has a leaf.
        .arg => if (paramSlotField(user_params, dest_inst)) |field|
            DeliveryRoot{ .param = .{ .arg_inst = dest_inst, .field = field } }
        else
            DeliveryRoot{ .held = ref },
        else => null,
    };
}

/// The cell a load's pointer names, when the admission proved it stable; null otherwise. The proof
/// runs once, before the frame is laid out (`markDeliveryCells`), and answers two things at once:
/// the cell has one write the main body runs before any suspension, and no use hands its address to
/// anything that could write it. The frame slot is the other half -- `compileStoreDestination`
/// requires the cell in `alloc_frame`, because a stack cell's bytes belong to the drive that issued
/// the alloca.
fn admittedCellOf(
    sema: *const Sema,
    tables: *const PlanTables,
    ref: Air.Inst.Ref,
) ?Air.Inst.Index {
    const inst = ref.toIndexAllowNone() orelse return null;
    if (AirView.fieldPtrOf(sema, inst)) |field_ptr| return admittedCellOf(sema, tables, field_ptr.base);
    return switch (AirView.tagOf(sema, inst)) {
        .bitcast => admittedCellOf(sema, tables, AirView.dataOf(sema, inst).ty_op.operand),
        .alloc => if (tables.alloc_frame.contains(inst) and tables.delivery_cells.contains(inst))
            inst
        else
            null,
        else => null,
    };
}

/// Whether the callee's own write replaces `store_inst`: the stored value is a call result whose
/// single consumer is that store, so no write runs here on this drive -- the callee writes the
/// destination at its own continuation. `singleWrittenCell` asks this of the one write it is
/// willing to accept, because a cell filled that way holds nothing on a fresh drive.
fn isCalleeFilledStore(
    tables: *const PlanTables,
    stored: Air.Inst.Ref,
    store_inst: Air.Inst.Index,
) bool {
    const producer = stored.toIndexAllowNone() orelse return false;
    const target = tables.call_result_target.get(producer) orelse return false;
    return switch (target) {
        .store => |delivery| delivery.store_inst == store_inst,
        else => false,
    };
}

/// The `alloc` a load's pointer names, through the casts and projections the place compiler
/// replays; null when the pointer bottoms out in anything else. The question is structural -- it
/// names a cell candidate -- so it does not consult the frame: `singleWrittenCell` and then the
/// layout decide whether the cell qualifies.
fn structuralLoadCellOf(sema: *const Sema, ref: Air.Inst.Ref) ?Air.Inst.Index {
    const inst = ref.toIndexAllowNone() orelse return null;
    if (AirView.fieldPtrOf(sema, inst)) |field_ptr| return structuralLoadCellOf(sema, field_ptr.base);
    return switch (AirView.tagOf(sema, inst)) {
        .bitcast => structuralLoadCellOf(sema, AirView.dataOf(sema, inst).ty_op.operand),
        .alloc => inst,
        else => null,
    };
}

/// Whether `cell` holds the same bytes on every drive: exactly one write, in the main body and
/// earlier in emission order than every read, with no use that could write it behind the analysis's
/// back.
///
/// The main body is the fact that makes it stable, and the two position checks below are its proof:
/// the write has to precede every read in the emission order and every suspend point. The first
/// refuses a read that runs before the bytes exist; the second is what makes "the write is ahead of
/// every suspension" true, so it runs on every fresh drive before a continuation can be entered.
/// Neither check is redundant with the body test: a child-body write is a per-iteration value
/// (`while ... { cell = ... }`), a write after a suspend point is only reached on the drive that
/// continues past it, and a read before the write is storage the write has not reached yet. The
/// suspension check is the one a position test alone cannot replace: a cleanup body is recorded at
/// the end of the emission order, so its read compares greater than every body-0 instruction even
/// when it runs first.
///
/// The users walk fails closed: a tag it has not been taught refuses the cell, because accepting one
/// would leave a way for a later write to change the value between the source's read and the
/// delivery's. It is not `AllocStorage`'s flow: that asks where the storage lives and answers from
/// the roles of the same users, while this asks whether the contents ever change. Neither question
/// is the other's input.
fn singleWrittenCell(
    sema: *const Sema,
    session: *const PlanSession,
    tables: *const PlanTables,
    cell: Air.Inst.Index,
) Zcu.SemaError!bool {
    const emission_order = &session.emission_order;
    var work: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer work.deinit(sema.gpa);
    var reads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer reads.deinit(sema.gpa);
    try work.append(sema.gpa, cell);
    var write: ?Air.Inst.Index = null;
    while (work.pop()) |value| {
        var user_cursor = emission_order.users.usersCursor(value);
        while (user_cursor.next()) |user| {
            const user_tag = AirView.tagOf(sema, user);
            switch (user_tag) {
                .load => {
                    if (AirView.dataOf(sema, user).ty_op.operand.toIndexAllowNone() != value) return false;
                    try reads.append(sema.gpa, user);
                },
                // A store through the cell is the one write; through a projection or a cast of it,
                // a partial write the replay cannot reproduce; as its stored value, an escape. The
                // comparison is against the cell itself, not the value being walked, so a partial
                // write cannot pass as the full one.
                .store, .store_safe => {
                    const stored = AirView.dataOf(sema, user).bin_op;
                    if (stored.lhs.toIndexAllowNone() != cell) return false;
                    // A store the callee fills is not a write this drive runs: the callee writes
                    // the cell at its own continuation. The position checks below already rule that
                    // out once a later read exists; state it here so the proof does not rest on
                    // that indirect argument.
                    if (isCalleeFilledStore(tables, stored.rhs, user)) return false;
                    if (write != null) return false;
                    write = user;
                },
                .bitcast => {
                    if (AirView.dataOf(sema, user).ty_op.operand.toIndexAllowNone() != value) return false;
                    try work.append(sema.gpa, user);
                },
                .struct_field_ptr,
                .struct_field_ptr_index_0,
                .struct_field_ptr_index_1,
                .struct_field_ptr_index_2,
                .struct_field_ptr_index_3,
                => {
                    const field_ptr = AirView.fieldPtrOf(sema, user) orelse return false;
                    if (field_ptr.base.toIndexAllowNone() != value) return false;
                    try work.append(sema.gpa, user);
                },
                // Debug records name the value and the emitter drops them.
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
                // Everything else -- a call argument, assembly, an atomic, a byte copy, a return --
                // is a holder this rule cannot follow, so the cell is not provably single-written.
                else => return false,
            }
        }
    }
    const write_inst = write orelse return false;
    if ((session.body_tree.body_of.get(write_inst) orelse return false) != 0) return false;
    const write_pos = emission_order.pos_of.get(write_inst) orelse return false;
    for (reads.items) |read| {
        const read_pos = emission_order.pos_of.get(read) orelse return false;
        if (read_pos < write_pos) return false;
    }
    for (emission_order.suspend_points.items) |suspend_inst| {
        const suspend_pos = emission_order.pos_of.get(suspend_inst) orelse return false;
        if (suspend_pos < write_pos) return false;
    }
    return true;
}

/// Mark the cells a store delivery reads back after the label, so the alloc loop keeps their bytes
/// in the frame. Without the mark such a cell has no reason to be promoted: its source reads all
/// fit in one segment, so `AllocStorage` answers `.stack`, and the replay would read the first
/// drive's stack.
///
/// The walk mirrors `compileDeliveryPlace`'s structural cases and stops at anything else: a mark
/// only says "the admission can reach this cell", and the admission still proves the cell stable
/// (`admittedCellOf`). Over-marking costs one frame slot, which is why the walk follows exactly the
/// steps the compiler accepts rather than a looser shape.
pub fn markDeliveryCells(
    sema: *const Sema,
    session: *const PlanSession,
    tables: *PlanTables,
) Zcu.SemaError!void {
    // The marks feed the promotion decision: after `alloc_frame` is populated that decision is
    // already made, and a late call would leave marks no slot was reserved for.
    alwaysAssert(
        tables.alloc_frame.count() == 0 and tables.delivery_cells.count() == 0,
        "delivery cells marked after local placement: marked={d} framed={d}",
        .{ tables.delivery_cells.count(), tables.alloc_frame.count() },
    );
    var target_it = tables.call_result_target.iterator();
    while (target_it.next()) |entry| {
        const store_inst = switch (entry.value_ptr.*) {
            .store => |delivery| delivery.store_inst,
            else => continue,
        };
        try markDeliveryCellsOf(sema, session, tables, AirView.dataOf(sema, store_inst).bin_op.lhs);
    }
}

fn markDeliveryCellsOf(
    sema: *const Sema,
    session: *const PlanSession,
    tables: *PlanTables,
    ref: Air.Inst.Ref,
) Zcu.SemaError!void {
    const inst = ref.toIndexAllowNone() orelse return;
    if (AirView.fieldPtrOf(sema, inst)) |field_ptr|
        return markDeliveryCellsOf(sema, session, tables, field_ptr.base);
    switch (AirView.tagOf(sema, inst)) {
        .bitcast => try markDeliveryCellsOf(sema, session, tables, AirView.dataOf(sema, inst).ty_op.operand),
        .slice_elem_ptr => {
            const elem = AirView.dataOf(sema, inst).ty_pl;
            const bin = AirView.headerOf(sema, Air.Bin, inst, elem.payload).data;
            if (bin.rhs.toInternedAllowNone() == null) return;
            try markDeliveryCellsOf(sema, session, tables, bin.lhs);
        },
        .load => {
            const cell = structuralLoadCellOf(sema, AirView.dataOf(sema, inst).ty_op.operand) orelse return;
            if (!try singleWrittenCell(sema, session, tables, cell)) return;
            try tables.delivery_cells.put(sema.gpa, cell, {});
        },
        else => {},
    }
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

/// Whether a stored call-result target may take the callee's own write instead of the caller-side
/// slot. The callee writes through the ABI's `*anyopaque` result pointer, so the destination has to
/// carry exactly the callee's result type. AIR types every operand, which already proves the match
/// for the `ret` and `br` shapes, and the store check proves its own case. Naming the destination
/// here keeps any mismatch on the slot path rather than writing a wrong type into a location the
/// caller owns. A `switch_dispatch` is not a stored target; `dispatchAcceptsCalleeResult` answers
/// its type question.
pub fn targetAcceptsCalleeResult(
    pt: Zcu.PerThread,
    sema: *const Sema,
    target: CallResultTarget,
    callee_result_ty: Type,
    result_ty: Type,
) bool {
    return switch (target) {
        .result => result_ty.toIntern() == callee_result_ty.toIntern(),
        .container => |container_inst| AirView.dataOf(sema, container_inst).ty_pl.ty.toType().toIntern() ==
            callee_result_ty.toIntern(),
        .store => |delivery| storeAcceptsCalleeResult(pt, sema, delivery.store_inst, callee_result_ty),
    };
}

/// Whether a `switch_dispatch` consumer's loop-switch slot can carry the callee's result. The slot
/// names the type the switch dispatches on, and that is the value the callee writes. Keeping this
/// separate from `targetAcceptsCalleeResult` is what lets `CallResultTarget` name only locations the
/// emitter resolves from its entries; a dispatch site is recorded in `PlanTables.dispatch_delivery`.
pub fn dispatchAcceptsCalleeResult(
    pt: Zcu.PerThread,
    sema: *const Sema,
    dispatch_inst: Air.Inst.Index,
    callee_result_ty: Type,
) bool {
    const switch_inst = AirView.dataOf(sema, dispatch_inst).br.block_inst;
    const operand = AirView.dataOf(sema, switch_inst).pl_op.operand;
    const operand_ty = AirView.of(sema).typeOf(operand, &pt.zcu.intern_pool);
    return operand_ty.toIntern() == callee_result_ty.toIntern();
}

// The recognition reads one table, so the cases that make it a decision are pinned rather than
// left to the corpus: a store the callee fills must be told apart from an ordinary store into the
// same destination, from a non-store target, and from a stored value no call result produces.
test "a callee-filled store is recognized by the target's own store instruction" {
    const gpa = std.testing.allocator;
    var tables: PlanTables = .{};
    defer tables.deinit(gpa);
    const store_inst: Air.Inst.Index = @enumFromInt(4);
    const other_store: Air.Inst.Index = @enumFromInt(5);
    const producer: Air.Inst.Index = @enumFromInt(6);
    try tables.call_result_target.put(gpa, producer, .{ .store = .{
        .store_inst = store_inst,
        .destination_origin = .undecided,
    } });

    try std.testing.expect(isCalleeFilledStore(&tables, producer.toRef(), store_inst));
    // An ordinary store into another destination still runs its own write.
    try std.testing.expect(!isCalleeFilledStore(&tables, producer.toRef(), other_store));
    // A constant cannot name a call result's producer.
    try std.testing.expect(!isCalleeFilledStore(&tables, .void_value, store_inst));
    // A target that is not a store reads the result without replacing a write.
    const result_producer: Air.Inst.Index = @enumFromInt(7);
    try tables.call_result_target.put(gpa, result_producer, .result);
    try std.testing.expect(!isCalleeFilledStore(&tables, result_producer.toRef(), store_inst));
}
