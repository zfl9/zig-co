//! Plan build and audit in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan build and audit
// ==== Plan build and audit ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyRef = @import("./air_view.zig").BodyRef;
const BodyTree = @import("./BodyTree.zig").BodyTree;
const CallSite = @import("./CallSite.zig").CallSite;
const FlatPlan = @import("./plans.zig").FlatPlan;
const PlanSession = @import("./PlanSession.zig").PlanSession;
const PlanTables = @import("./PlanTables.zig").PlanTables;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const bodyRefFromOwner = @import("./diagnostics.zig").bodyRefFromOwner;
const bodyRefFromSlice = @import("./air_view.zig").bodyRefFromSlice;
const dataOf = @import("./air_view.zig").dataOf;
const fieldPtrOf = @import("./air_view.zig").fieldPtrOf;
const isContainerTag = @import("./plans.zig").isContainerTag;
const paramSlotFieldAt = @import("./FrameLayout.zig").paramSlotFieldAt;
const pcSlotType = @import("./FrameLayout.zig").pcSlotType;
const tagOf = @import("./air_view.zig").tagOf;
/// Assign labels and suspend-point ordinals by scanning the body tree in body id order. The scan is
/// deterministic but it is not emission order, and the plan does not need it to be: a label is a
/// unique name handed to the emitter, never a position, and what the rest of the pass consumes is
/// the count -- labels dense over [0, label_count) with none spare, because the emitter reserves
/// the three labels directly above `label_count` for its done, yield and next blocks.
pub fn buildFlatPlan(
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!FlatPlan {
    const gpa = sema.gpa;
    var plan = FlatPlan{};
    errdefer plan.deinit(gpa);
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // The entry body keeps the pc base (label 0); every other body takes a fresh label.
        try plan.body_label.append(gpa, if (body_id == 0) 0 else plan.label_count);
        if (body_id != 0) plan.label_count += 1;
        if (body_info.body_kind == .loop_body) {
            if (body_info.owner) |owner| try plan.loop_body_of.put(gpa, owner, @intCast(body_id));
        }
        // The main body carries no owner, so its members come from the view directly; every
        // other body reads back through its owner's payload. No appends happen in this walk,
        // so the borrowed slices stay stable. A body whose members cannot be read back is a
        // body-tree registration bug: this loop has no failure channel, so it skips, and
        // `checkPlan` rejects any plan built this way rather than shipping an incomplete site
        // table.
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (bodyRefFromOwner(sema, body_tree, @intCast(body_id)) orelse continue).get();
        for (members) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (isContainerTag(tag)) {
                try plan.after_label.put(gpa, inst, plan.label_count);
                plan.label_count += 1;
            }
            if (tag != .z_yield and tag != .z_call) continue;
            try plan.suspend_points.append(gpa, inst);
            try plan.suspend_ordinal.put(gpa, inst, @intCast(plan.suspend_points.items.len - 1));
            try plan.cont_label.put(gpa, inst, plan.label_count);
            plan.label_count += 1;
        }
    }
    plan.pc_ty = pcSlotType(plan.suspend_points.items.len);
    return plan;
}
/// Structural self-check over a built plan: the label cursor matches the issued labels, every
/// tabled suspend point resolves to a body, every body-tree yield carries a continuation, and
/// every branch/fall-through names a label it can reach. A downgraded body-tree walk leaves
/// bodies unvisited, so the plan would silently miss suspend points; that is reported rather than
/// papered over. Null = the plan was derived soundly.
pub fn checkPlan(session: *const PlanSession) ?[]const u8 {
    const sema: *const Sema = session.sema;
    const plan = &session.plan;
    const body_tree = &session.body_tree;
    if (!body_tree.complete) return "body-tree walk downgraded";
    if (plan.body_label.items.len != body_tree.bodies.items.len) return "body label count mismatch";
    if (plan.cont_label.count() != plan.suspend_points.items.len) return "continuation label count mismatch";
    if (plan.suspend_ordinal.count() != plan.suspend_points.items.len) return "continuation ordinal count mismatch";
    for (plan.suspend_points.items, 0..) |suspend_point, suspend_ordinal| {
        // The count check above only balances totals, so each suspend point is checked for both keys it
        // needs downstream. The pc store and the dispatch case both derive from the ordinal, so an
        // ordinal that drifts from the suspend-point order would send a resume to the wrong continuation,
        // and the dispatch reads its label straight out of the map.
        if (!plan.cont_label.contains(suspend_point)) return "suspend point without a continuation label";
        if ((plan.suspend_ordinal.get(suspend_point) orelse return "missing continuation ordinal") != @as(u32, @intCast(suspend_ordinal))) {
            return "continuation ordinal does not follow the suspend-point order";
        }
    }
    if (plan.label_count != plan.body_label.items.len + plan.after_label.count() + plan.suspend_points.items.len) {
        return "label cursor does not match the issued labels";
    }
    for (plan.suspend_points.items) |suspend_point| {
        if (!body_tree.body_of.contains(suspend_point)) return "suspend point outside every tabled body";
    }
    for (body_tree.yield_sites.items) |yield_site| {
        if (!plan.cont_label.contains(yield_site.inst)) return "body-tree yield without a continuation label";
    }
    // Edge resolution: a break names its container's join, a continue names the loop body it
    // jumps back to, and a non-noreturn child body falls through to its owner's join. Anything
    // unresolved would leave the emitter without a branch target.
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // Owner and fall-through come first so they are checked even for a body whose members
        // cannot be read back below; each reported reason then names the actual gap.
        switch (body_info.body_kind) {
            .main, .block_body, .loop_body, .cleanup_body => {},
            else => {
                const owner = body_info.owner orelse return "child body without an owner container";
                if (!plan.after_label.contains(owner)) return "body fall-through without a join label";
            },
        }
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (bodyRefFromOwner(sema, body_tree, @intCast(body_id)) orelse
                return "tabled body without readable members").get();
        // A loop body is re-entered by falling off its tail: the emitter hands it its own label
        // as the join, so a member list that runs out of instructions branches back to its own
        // head. Sema only leaves a loop body in place when it ends with `repeat` -- a body whose
        // tail is noreturn is merged into the enclosing block, so no `loop` instruction exists --
        // and the expansions substitute members without dropping the tail. Checking the tail here
        // makes that shape a mechanism: anything else is refused instead of turning a fall-through
        // into a back edge.
        if (body_info.body_kind == .loop_body) {
            if (members.len == 0) return "loop body without a tail";
            const tail_tag = tags[@intFromEnum(members[members.len - 1])];
            if (tail_tag != .repeat) return "loop body without a repeat tail";
        }
        for (members) |inst| {
            switch (tags[@intFromEnum(inst)]) {
                .br => {
                    const target = dataOf(sema, inst).br.block_inst;
                    if (!plan.after_label.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = dataOf(sema, inst).repeat.loop_inst;
                    if (!plan.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
    }
    return null;
}
/// Where a call result value lands when it has exactly one consumer and that consumer is a
/// delivery shape: a `ret` reads the function result location, a `br` into a value container reads
/// that block's own frame slot, a store names its destination directly, and a `switch_dispatch`
/// names the loop switch's own slot. Every other consumer shape (and every multi-consumer call site)
/// takes the caller-side slot instead.
pub const CallResultTarget = union(enum) {
    result,
    container: Air.Inst.Index,
    /// The single consumer is a store of the result, so the store steps aside for the callee's own
    /// write. `collectCallResults` records the shape as a candidate; the layout's admission accepts
    /// it only when the delivery can name that destination on the resumed side (see
    /// `storeDestinationOrigin`), and drops the entry for the caller-side slot otherwise.
    store: StoreDelivery,
    /// The single delivery shape is the `switch_dispatch` a `continue :label <value>` emits: the
    /// store that re-dispatch would make is the callee's write, so the loop switch's own slot holds
    /// the result and the dispatch keeps only its jump. The site lands in `PlanTables.dispatch_delivery`
    /// rather than in `call_result_target`, because a dispatch-fed result may also have ordinary
    /// readers, which read that same slot (see `SlotLayout`).
    dispatch: Air.Inst.Index,
};
/// The origin of a store delivery's destination: which way the address is obtained after the call
/// site's continuation label. The admission decides it and the emitter acts on it, which is why the
/// target carries the answer instead of a second table keyed by the site: a table the emitter missed
/// would silently hand the callee `undef`, while a tagged union makes the emitter's switch total.
pub const StoreDestinationOrigin = union(enum) {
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
    /// and neither depends on which drive or thread asks.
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
/// already names -- a load only when the admission proved the cell stable (see `deliveryCellOf`),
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
pub const FieldProjection = struct { ptr_ty: Air.Inst.Ref, field: u32 };
/// The element pointer type and a comptime index: `Air.Bin`'s `.lhs` is the slice value, which is
/// the previous step, so only the pair that names the elements travels.
pub const ElemProjection = struct { ptr_ty: Air.Inst.Ref, index: Air.Inst.Ref };
/// One frame parameter's slot: the `.arg` that names the value and the frame field that holds it.
/// The pair travels together because neither half follows from the other at the delivery point --
/// the field comes from the ABI order, the type from the `.arg`.
pub const ParamSlot = struct { arg_inst: Air.Inst.Index, field: u32 };
/// The frame field that holds one user parameter's slot, or null for an `.arg` outside the user
/// prefix: the hidden triple follows its own ABI order and has no frame slot. The admission, the
/// delivery's replay and the prologue's parameter rewrite all answer "which field holds this
/// parameter" through here, so the slot a delivery reads cannot drift from the one the call setup
/// wrote.
pub fn paramSlotField(user_params: []const Air.Inst.Index, arg_inst: Air.Inst.Index) ?u32 {
    for (user_params, 0..) |candidate, slot_pos| {
        if (candidate != arg_inst) continue;
        return paramSlotFieldAt(slot_pos);
    }
    return null;
}
/// A store-shaped call-result target: the store whose destination the callee fills, and the origin of
/// that destination.
pub const StoreDelivery = struct { store_inst: Air.Inst.Index, destination_origin: StoreDestinationOrigin };
/// The consumer shape that reads a call result. A `br` into a value container names the block, a
/// `ret` names the function result location, a store names its destination, and a `switch_dispatch`
/// names the loop switch's own slot. Every other tag reads no call result through a delivery, and
/// one absence is a rule rather than an accident: `Sema.zirStoreNode` tags a store into the
/// function's result location `.ret_ptr`, so that write never becomes a store delivery -- the emitter
/// skips the instruction and the caller's result pointer is what `emitRet` delivers into.
pub const ResultConsumer = enum { container, ret, store, dispatch };
/// Which consumer shape a tag forms, if any: the single answer both halves of the recording ask --
/// which operand names the result, and what the delivery target is.
pub fn resultConsumerOf(tag: Air.Inst.Tag) ?ResultConsumer {
    return switch (tag) {
        .br => .container,
        .ret, .ret_safe => .ret,
        .store, .store_safe => .store,
        .switch_dispatch => .dispatch,
        else => null,
    };
}
test "a result-location store is not a result consumer" {
    // The predicate below reads `bin_op.lhs`, and a `.ret_ptr` instruction carries the
    // pointer-producing `ty` payload instead. The store it would describe writes the caller's result
    // location, which `emitRet` delivers into itself, so no question about a delivery destination is
    // ever about that instruction.
    try std.testing.expectEqual(@as(?ResultConsumer, null), resultConsumerOf(.ret_ptr));
    try std.testing.expectEqual(ResultConsumer.store, resultConsumerOf(.store).?);
    try std.testing.expectEqual(ResultConsumer.store, resultConsumerOf(.store_safe).?);
    try std.testing.expectEqual(ResultConsumer.ret, resultConsumerOf(.ret).?);
    try std.testing.expectEqual(ResultConsumer.ret, resultConsumerOf(.ret_safe).?);
    try std.testing.expectEqual(ResultConsumer.container, resultConsumerOf(.br).?);
    try std.testing.expectEqual(ResultConsumer.dispatch, resultConsumerOf(.switch_dispatch).?);
}
/// Whether a call result may land in a store's destination instead of through that store.
/// The callee writes at its `ret`, which is where the store would have written, so the two agree
/// on what the destination holds and on everything read afterwards. A volatile destination
/// keeps its store, because its write is an observable event with a programmed position. The
/// destination must carry exactly the callee's result type, since the callee writes it through
/// the ABI's `*anyopaque` result pointer.
///
/// This is the type side of the admission. The lifetime side is separate and cannot be answered
/// here: the delivery reads the destination *after* the continuation label, so the address has to
/// hold a value on the resumed side too. See `storeDestinationOrigin`.
pub fn storeAcceptsCalleeResult(pt: Zcu.PerThread, sema: *const Sema, store_inst: Air.Inst.Index, callee_result_ty: Type) bool {
    const zcu = pt.zcu;
    const air = airViewOf(sema);
    const dest_ty = air.typeOf(dataOf(sema, store_inst).bin_op.lhs, &zcu.intern_pool);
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
/// Read the tables this asks about through the admission that settles them, not directly: the
/// answer is only meaningful once the frame has taken its locals and named its parameter slots.
pub fn storeDestinationOrigin(
    sema: *const Sema,
    tables: *PlanTables,
    user_params: []const Air.Inst.Index,
    store_inst: Air.Inst.Index,
) Zcu.SemaError!?StoreDestinationOrigin {
    const dest_ref = dataOf(sema, store_inst).bin_op.lhs;
    if (dest_ref.toIndexAllowNone()) |dest_inst| {
        switch (tagOf(sema, dest_inst)) {
            // The prologue's own derivation: the store's operand is the slot pointer the entry zone
            // emits, so the delivery needs no steps (see the doc's first answer).
            .alloc => {
                if (!tables.local_slot.contains(dest_inst)) return null;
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
            "a refused delivery place left {d} step(s) behind",
            .{tables.delivery_steps.items.len - step_pos},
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
/// `rewriteStorage`, which is the reason a list exists at all (see `storeDestinationOrigin`): a leaf
/// is recorded as the source wrote it -- an `.arg`, an `alloc` -- and never as the spelling the
/// rewrite replaces it with.
pub fn compileDeliveryPlace(
    sema: *const Sema,
    tables: *PlanTables,
    user_params: []const Air.Inst.Index,
    ref: Air.Inst.Ref,
) Zcu.SemaError!?DeliveryRoot {
    const dest_inst = ref.toIndexAllowNone() orelse {
        // No instruction lays this pointer down, so the `Ref` is a constant the frontend interned:
        // `toInternedAllowNone` is the only other encoding it has.
        const interned = ref.toInternedAllowNone() orelse return null;
        if (!internedLocationSurvivesResume(&sema.pt.zcu.intern_pool, interned)) return null;
        return DeliveryRoot{ .held = ref };
    };
    if (fieldPtrOf(sema, dest_inst)) |field_ptr| {
        const base = try compileDeliveryPlace(sema, tables, user_params, field_ptr.base) orelse return null;
        try tables.delivery_steps.append(sema.gpa, .{ .field_ptr = .{
            .ptr_ty = field_ptr.ptr_ty,
            .field = field_ptr.field,
        } });
        return base;
    }
    return switch (tagOf(sema, dest_inst)) {
        // The payload is comptime, so the copy asks the same question on the drive, and on the
        // thread, that runs the step.
        .runtime_nav_ptr => DeliveryRoot{ .nav = dest_inst },
        .bitcast => blk: {
            const bitcast = dataOf(sema, dest_inst).ty_op;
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
            const load = dataOf(sema, dest_inst).ty_op;
            _ = deliveryCellOf(sema, tables, load.operand) orelse return null;
            const base = try compileDeliveryPlace(sema, tables, user_params, load.operand) orelse
                return null;
            try tables.delivery_steps.append(sema.gpa, .{ .load = load.ty });
            break :blk base;
        },
        // An element view over a slice value the steps derive. The index must be comptime: a runtime
        // index is a value the first drive computed, and replaying it would name that drive's.
        .slice_elem_ptr => blk: {
            const elem = dataOf(sema, dest_inst).ty_pl;
            const bin = airViewOf(sema).extraData(Air.Bin, elem.payload).data;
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
        .alloc => if (tables.local_slot.contains(dest_inst)) DeliveryRoot{ .local = dest_inst } else null,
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
/// anything that could write it. The frame slot is the other half -- `storeDestinationOrigin`
/// requires the cell in `local_slot`, because a stack cell's bytes belong to the drive that issued
/// the alloca.
pub fn deliveryCellOf(
    sema: *const Sema,
    tables: *const PlanTables,
    ref: Air.Inst.Ref,
) ?Air.Inst.Index {
    const inst = ref.toIndexAllowNone() orelse return null;
    if (fieldPtrOf(sema, inst)) |field_ptr| return deliveryCellOf(sema, tables, field_ptr.base);
    return switch (tagOf(sema, inst)) {
        .bitcast => deliveryCellOf(sema, tables, dataOf(sema, inst).ty_op.operand),
        .alloc => if (tables.local_slot.contains(inst) and tables.delivery_cells.contains(inst))
            inst
        else
            null,
        else => null,
    };
}
/// The `alloc` a load's pointer names, through the casts and projections the place compiler
/// replays; null when the pointer bottoms out in anything else. The question is structural -- it
/// names a cell candidate -- so it does not consult the frame: `singleWrittenCell` and then the
/// layout decide whether the cell qualifies.
pub fn loadCellOf(sema: *const Sema, ref: Air.Inst.Ref) ?Air.Inst.Index {
    const inst = ref.toIndexAllowNone() orelse return null;
    if (fieldPtrOf(sema, inst)) |field_ptr| return loadCellOf(sema, field_ptr.base);
    return switch (tagOf(sema, inst)) {
        .bitcast => loadCellOf(sema, dataOf(sema, inst).ty_op.operand),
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
/// delivery's. It is not `LocalAddress`'s flow: that asks where the storage lives and answers from
/// the roles of the same users, while this asks whether the contents ever change. Neither question
/// is the other's input.
pub fn singleWrittenCell(
    sema: *const Sema,
    session: *const PlanSession,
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
            const user_tag = tagOf(sema, user);
            switch (user_tag) {
                .load => {
                    if (dataOf(sema, user).ty_op.operand.toIndexAllowNone() != value) return false;
                    try reads.append(sema.gpa, user);
                },
                // A store through the cell is the one write; through a projection or a cast of it,
                // a partial write the replay cannot reproduce; as its stored value, an escape. The
                // comparison is against the cell itself, not the value being walked, so a partial
                // write cannot pass as the full one.
                .store, .store_safe => {
                    if (dataOf(sema, user).bin_op.lhs.toIndexAllowNone() != cell) return false;
                    if (write != null) return false;
                    write = user;
                },
                .bitcast => {
                    if (dataOf(sema, user).ty_op.operand.toIndexAllowNone() != value) return false;
                    try work.append(sema.gpa, user);
                },
                .struct_field_ptr,
                .struct_field_ptr_index_0,
                .struct_field_ptr_index_1,
                .struct_field_ptr_index_2,
                .struct_field_ptr_index_3,
                => {
                    const field_ptr = fieldPtrOf(sema, user) orelse return false;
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
/// Mark the cells a store delivery reads back after the label, so the local loop keeps their bytes
/// in the frame. Without the mark such a cell has no reason to be promoted: its source reads all
/// fit in one segment, so `LocalAddress` answers `.stack`, and the replay would read the first
/// drive's stack.
///
/// The walk mirrors `compileDeliveryPlace`'s structural cases and stops at anything else: a mark
/// only says "the admission can reach this cell", and the admission still proves the cell stable
/// (`deliveryCellOf`). Over-marking costs one frame slot, which is why the walk follows exactly the
/// steps the compiler accepts rather than a looser shape.
pub fn markDeliveryCells(
    sema: *const Sema,
    session: *const PlanSession,
    tables: *PlanTables,
) Zcu.SemaError!void {
    var target_it = tables.call_result_target.iterator();
    while (target_it.next()) |entry| {
        const store_inst = switch (entry.value_ptr.*) {
            .store => |delivery| delivery.store_inst,
            else => continue,
        };
        try markDeliveryCellsOf(sema, session, tables, dataOf(sema, store_inst).bin_op.lhs);
    }
}
pub fn markDeliveryCellsOf(
    sema: *const Sema,
    session: *const PlanSession,
    tables: *PlanTables,
    ref: Air.Inst.Ref,
) Zcu.SemaError!void {
    const inst = ref.toIndexAllowNone() orelse return;
    if (fieldPtrOf(sema, inst)) |field_ptr|
        return markDeliveryCellsOf(sema, session, tables, field_ptr.base);
    switch (tagOf(sema, inst)) {
        .bitcast => try markDeliveryCellsOf(sema, session, tables, dataOf(sema, inst).ty_op.operand),
        .slice_elem_ptr => {
            const elem = dataOf(sema, inst).ty_pl;
            const bin = airViewOf(sema).extraData(Air.Bin, elem.payload).data;
            if (bin.rhs.toInternedAllowNone() == null) return;
            try markDeliveryCellsOf(sema, session, tables, bin.lhs);
        },
        .load => {
            const cell = loadCellOf(sema, dataOf(sema, inst).ty_op.operand) orelse return;
            if (!try singleWrittenCell(sema, session, cell)) return;
            try tables.delivery_cells.put(sema.gpa, cell, {});
        },
        else => {},
    }
}
/// Whether an interned constant pointer names the same address in every drive: the constant leaf of
/// `compileDeliveryPlace`, and the guard the whole place decision rests on.
pub fn internedLocationSurvivesResume(ip: *const InternPool, interned: InternPool.Index) bool {
    return switch (ip.indexToKey(interned)) {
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
pub fn constAddressSurvivesResume(ip: *const InternPool, base: InternPool.Key.Ptr.BaseAddr) bool {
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
pub fn constAddressSurvivesResumeInterned(ip: *const InternPool, ptr_index: InternPool.Index) bool {
    return switch (ip.indexToKey(ptr_index)) {
        .ptr => |ptr| constAddressSurvivesResume(ip, ptr.base_addr),
        else => false,
    };
}
/// Whether a `nav` names thread-local storage. Wrapper so the recursion above stays a pure question
/// about addresses; the flag itself lives on the resolved value, not on the `Nav`.
pub fn isThreadlocalNav(ip: *const InternPool, nav_index: InternPool.Nav.Index) bool {
    const nav = ip.getNav(nav_index);
    return switch (nav.status) {
        // `unresolved` has no answer this pass may rely on, and such a `nav` cannot reach runtime
        // code; refusing is sound and avoids the accessor's assert.
        .unresolved => true,
        .type_resolved, .fully_resolved => nav.isThreadlocal(ip),
    };
}
/// Whether a single consumer may take the callee's own write instead of the caller-side slot.
/// The callee writes through the ABI's `*anyopaque` result pointer, so the destination has to
/// carry exactly the callee's result type. AIR types every operand, which already proves the
/// match for the `ret` and `br` shapes, and the store check proves its own case; the loop switch
/// names the type it dispatches on, and that is the slot the callee writes. Naming the destination
/// here keeps any mismatch on the slot path rather than writing a wrong type into a location the
/// caller owns.
pub fn targetAcceptsCalleeResult(
    pt: Zcu.PerThread,
    sema: *const Sema,
    target: CallResultTarget,
    callee_result_ty: Type,
    result_ty: Type,
) bool {
    return switch (target) {
        .result => result_ty.toIntern() == callee_result_ty.toIntern(),
        .container => |container_inst| dataOf(sema, container_inst).ty_pl.ty.toType().toIntern() ==
            callee_result_ty.toIntern(),
        .store => |delivery| storeAcceptsCalleeResult(pt, sema, delivery.store_inst, callee_result_ty),
        .dispatch => |dispatch_inst| blk: {
            const switch_inst = dataOf(sema, dispatch_inst).br.block_inst;
            const operand_ty = airViewOf(sema).typeOf(dataOf(sema, switch_inst).pl_op.operand, &pt.zcu.intern_pool);
            break :blk operand_ty.toIntern() == callee_result_ty.toIntern();
        },
    };
}
/// The continuation shape that makes a call site's cancel guard redundant.
pub const CallTailShape = union(enum) {
    /// A `ret`/`ret_safe` names the call site directly and delivers a result with runtime bits.
    direct_return,
    /// A `ret`/`ret_safe` names the call site directly for a result with no runtime bits: `emitRet`
    /// stores nothing, so the trailing `ret_load` is the emitter's nothing-to-do arm.
    zero_width_direct_return,
    /// The call result's only consumer is this store, which the callee fills itself, followed by a
    /// `ret_load`. The store carries no code (`PlanTables.store_filled`) and the load is the
    /// emitter's nothing-to-do arm, so the tail is the same exit jump as a direct return.
    store_then_ret_load: Air.Inst.Index,
};
/// The way a call site's result reaches the function exit without the caller running any code,
/// or null when the site is not one of the admitted pure-return shapes. The zero-width case has no
/// `call_result_target` (there is no location to deliver), so it is named by its own table.
pub fn callTailShape(tables: *const PlanTables, site: Air.Inst.Index) ?CallTailShape {
    if (tables.zero_width_calls.contains(site)) return .zero_width_direct_return;
    const target = tables.call_result_target.get(site) orelse return null;
    return switch (target) {
        .result => .direct_return,
        .store => |delivery| if (tables.store_filled.contains(delivery.store_inst))
            .{ .store_then_ret_load = delivery.store_inst }
        else
            null,
        .container, .dispatch => null,
    };
}
/// Whether the members after a call site, in the body that holds it, reach the function exit
/// without running anything the caller would have to cut on a cancel. The scan skips members the
/// emitter lays down no code for and accepts exactly the forms `CallTailShape` names. Anything
/// else -- a store, an alloc, a call, arithmetic, a container, a suspend point, a native trap, or
/// running off the body's end into a join -- is not a pure return and keeps the guard.
pub fn callContinuationIsPureReturn(
    sema: *const Sema,
    body_tree: *const BodyTree,
    site: Air.Inst.Index,
    shape: CallTailShape,
) bool {
    const body_id = body_tree.body_of.get(site) orelse return false;
    const body = bodyRefById(sema, body_tree, body_id) orelse return false;
    var cursor = body.cursor();
    var found = false;
    while (cursor.next()) |member| {
        if (member == site) {
            found = true;
            break;
        }
    }
    if (!found) return false;
    var rest = body.range(cursor.pos, body.len);
    var store_seen = false;
    while (rest.next()) |member| {
        switch (tagOf(sema, member)) {
            // Records the emitter carries but lays no code down for, plus the storage markers it
            // never reads as values. They neither observe nor change anything on this path.
            .arg,
            .ret_ptr,
            .dbg_stmt,
            .dbg_empty_stmt,
            .dbg_var_val,
            .dbg_var_ptr,
            .dbg_arg_inline,
            => {},
            .store, .store_safe => switch (shape) {
                .store_then_ret_load => |want| {
                    if (store_seen or member != want) return false;
                    store_seen = true;
                },
                .direct_return, .zero_width_direct_return => return false,
            },
            .ret, .ret_safe => switch (shape) {
                .direct_return, .zero_width_direct_return => {
                    // The return must name the site itself, including a zero-width result: a return
                    // of some other value would deliver that value on the skipped path instead of
                    // running the site's pure exit, which is a tail the guard still has to cut.
                    const operand = dataOf(sema, member).un_op;
                    const operand_inst = operand.toIndexAllowNone() orelse return false;
                    return operand_inst == site;
                },
                .store_then_ret_load => return false,
            },
            .ret_load => switch (shape) {
                .direct_return => return false,
                .zero_width_direct_return => return true,
                .store_then_ret_load => return store_seen,
            },
            else => return false,
        }
    }
    return false;
}
/// Find or replace `def` in `user`, call arguments included. The flat path reads a call site's
/// operands from the call its z instruction owns, so a value that reaches one has to be
/// visible here; `visit` alone stops at the z instruction because it answers for that
/// instruction's own payload (see `visitCallArgs`), so this walk asks twice.
/// The find-only call sites hand this the read-only walker instance: the walk answers about one
/// operand field per instruction and never rewrites one.
pub fn walkInstruction(
    walker: anytype,
    user: Air.Inst.Index,
    ctx: @TypeOf(walker.*).VisitContext,
) Zcu.SemaError!@TypeOf(walker.*).VisitResult {
    const direct = try walker.visit(user, ctx);
    if (!direct.ok) return direct;
    const args = try walker.visitCallArgs(user, ctx);
    return direct.merge(args);
}
/// A call site copies its operands into the child frame from the plan, and the emitter reads that
/// copy, so a rewritten operand has to reach it as well. The copy exists because the live argument
/// slice points into `air_extra`, which the emitter itself appends to: a slice held across those
/// appends would dangle. Only the site whose own z instruction the walk just rewrote may take
/// `replacement`: every site places its operand reads where that site stands, so another site's
/// read can sit past a terminator or in another arm, and storing it would leave this setup reading
/// an operand that does not dominate it.
pub fn relinkSiteArgs(
    call_site_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite),
    z_inst: Air.Inst.Index,
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) void {
    const site = call_site_of.getPtr(z_inst) orelse return;
    for (site.user_args.items) |*arg| {
        const arg_inst = arg.ref.toIndexAllowNone() orelse continue;
        if (arg_inst == def) arg.ref = replacement;
    }
}
/// Live body handle for a body id; body 0 is the main body, every other body reads
/// back through its owner. Returns a handle, never a slice: callers iterate with `cursor()` so
/// appends cannot dangle the iteration.
pub fn bodyRefById(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    if (body_id == 0) return bodyRefFromSlice(sema, airViewOf(sema).getMainBody());
    return bodyRefFromOwner(sema, body_tree, body_id);
}
/// The members of a tabled body, or an ICE. `bodyRefById` answers null when a body's payload cannot be
/// read back, and `checkPlan` refuses a plan holding such a body before any consumer gets here. A miss
/// at this point is therefore the audit and the consumer disagreeing, not a program shape: skipping
/// the body would silently drop every member it holds.
pub fn tabledBodyRef(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) BodyRef {
    return bodyRefById(sema, body_tree, body_id) orelse abortCompilation(
        "a tabled body's members cannot be read back: body={d}",
        .{body_id},
    );
}
/// Collect every member carrying `want` over every body the body tree tabled, ascending by index.
/// The body list comes from the body tree, not from a recursion over container payloads: a cancel
/// cleanup is a body like any other -- the plan labels it and the emitter lays it down -- but no
/// container references it, so a main-body-rooted recursion is blind to its members, and a
/// `@task()` or a labeled switch inside a `defer` was refused for exactly that reason. The
/// indexes are sorted so the numbering is the one the old whole-array scan produced, unchanged
/// wherever the two agree on the set.
pub fn collectTaggedMembers(
    sema: *const Sema,
    body_tree: *const BodyTree,
    want: Air.Inst.Tag,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    out.clearRetainingCapacity();
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        // No appends happen in this walk, so the borrowed member slices stay stable. Every caller runs
        // after `checkPlan`, which refuses a plan holding a body whose members cannot be read back, so
        // a miss here is a registration bug this walk must not paper over: the members it would skip
        // are exactly the instructions the caller is looking for.
        const body = tabledBodyRef(sema, body_tree, @intCast(body_id));
        for (body.get()) |inst| {
            if (tags[@intFromEnum(inst)] == want) try out.append(gpa, inst);
        }
    }
    std.mem.sort(Air.Inst.Index, out.items, {}, struct {
        fn lessThan(_: void, lhs: Air.Inst.Index, rhs: Air.Inst.Index) bool {
            return @intFromEnum(lhs) < @intFromEnum(rhs);
        }
    }.lessThan);
}
