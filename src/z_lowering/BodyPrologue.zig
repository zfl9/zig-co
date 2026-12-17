//! Body prologue in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const InstWriter = @import("./InstWriter.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const Operands = @import("./Operands.zig");
const ParamFact = @import("./ParamFact.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SlotLoads = @import("./SlotLoads.zig");
const SpliceTables = @import("./SpliceTables.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const LoadsBefore = SpliceTables.LoadsBefore;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const WritableWalker = Operands.WritableWalker;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The material every body position may depend on, laid down before the walk emits anything, plus
/// the rewrites that point the body's uses at it: the frame access, the parameter and return-pointer
/// redirects, the slots for spilled values and for delivered results, and the reads that consume them.
/// A spilled definition and a delivered result take the same path (a slot pointer laid down ahead of
/// the body, a store where the value is defined, and the read-back loads their readers share); the
/// shapes differ only in where that slot lives -- a frame field, an entry-zone alloca for a call
/// result, or the resume payload the driver fills -- which is why they share this walker and these
/// tables instead of repeating the argument list per shape. Everything here mutates the AIR being
/// built, so the struct is built once the frame is final (the frame decides which slot a value gets)
/// and lives until the emitter reads the two maps back.
///
/// Phase order, in the order `BodyPipeline` runs it:
///
/// | phase | operand entry | `z_call` argument table |
/// |---|---|---|
/// | `rewriteStorage` rewrite | `WritableWalker.visitOwnPayload` over the original body; the call-site `user_args` copy is patched directly | no `walk`; the inner `.call` is its own body member |
/// | `rewriteStorage` audit | `Operands.walk` (`ReadOnlyWalker`) | yes |
/// | `emitSpills` | `EmissionOrder.users` + `isEmittedRead`, then `redirectRead`'s `walk` | yes |
/// | `serveValueContainerReads` | `serveSlotReads` + `redirectRead`'s `walk` | yes |
/// | `serveCallResultReads` | `groupReaders` + `redirectRead`'s `walk` | yes |
/// | `serveYieldReads` | `groupReaders` + `redirectRead`'s `walk` | yes |
/// | `serveZeroWidthReads` | `serveReads` + `redirectRead`'s `walk` | yes |
///
/// `redirectUses` and `auditUses` differ on purpose: the rewrite visits each instruction's own
/// payload, because the reference it replaces lives in the instruction, while the audit uses
/// `walk` to include the `z_call` argument table. A rewrite that used `walk` would visit the inner
/// call twice; an audit that used `visitOwnPayload` would miss the table. `Operands.walk` is the
/// complete operand entry, so a phase that claims completeness must use it.
///
/// Debug records (`emitDebugInfo`) run last and only read the finished layout; they redirect no
/// operand and therefore do not appear in the table. The slot-load phases add their own evidence
/// on top of the collection (`liveAcrossSuspend` for spills, the save/slot split for resume
/// values); that evidence is the source's, not part of the operand entry.
const BodyPrologue = @This();

pt: Zcu.PerThread,
func_index: InternPool.Index,
sema: *Sema,
gpa: std.mem.Allocator,
/// The body boundary's ledger; every step here runs inside the boundary's transaction.
failures: *FailureChannel.FailureSink,
writer: *AirWriter,
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
tables: *PlanTables,
layout: *const SlotLayout,
spill: *SpillRecord,
emission_order: *const EmissionOrder,
graph: *SuspensionGraph,
param_insts: ZFnAbi.ParamInsts,
param_fact: *const ParamFact,
frame_ptr_inst: Air.Inst.Index,
result_ptr: ?ResultPointer,
loads_before: *LoadsBefore,
store_by_def: *StoreByDef,

/// The load engine's view of this walker: the tables it reads and the two lists it fills.
fn slotLoads(self: *BodyPrologue) SlotLoads {
    return .{
        .sema = self.sema,
        .gpa = self.gpa,
        .failures = self.failures,
        .writer = self.writer,
        .emitted_body = self.emitted_body,
        .tables = self.tables,
        .emission_order = self.emission_order,
        .graph = self.graph,
        .loads_before = self.loads_before,
    };
}

/// Rewrite one parameter's readers and lay down the loads they share. The parameter is the
/// entry-available single-write slot: the caller wrote it before the first drive and the body never
/// stores it, so an entry load is legal. The all-uses sweep closes the parameter: it is the audit
/// for a reference the users index did not report, and it has to run after every insertion. Between
/// them it would re-point the readers whose own redirect has not been written yet -- a container
/// preheader sits after the entry load --
/// and their `redirectRead` would then find nothing, silently leaving its load dead and reporting an
/// insertion that did not happen. When an entry load exists, a remaining reference reaches that
/// dominating load; otherwise `auditUses` performs the same sweep as a check only.
fn logParamLoad(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    body_id: u32,
    anchor: Air.Inst.Index,
    kind_token: []const u8,
    readers: u32,
    loads: u32,
    reason: ?[]const u8,
) void {
    if (reason) |text| {
        log.debug("param-load: func={d} def={d} body_id={d} anchor={d} anchor_kind={s} readers={d} loads={d} reason={s}", .{
            @intFromEnum(self.func_index),
            @intFromEnum(arg_inst),
            body_id,
            @intFromEnum(anchor),
            kind_token,
            readers,
            loads,
            text,
        });
    } else {
        log.debug("param-load: func={d} def={d} body_id={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
            @intFromEnum(self.func_index),
            @intFromEnum(arg_inst),
            body_id,
            @intFromEnum(anchor),
            kind_token,
            readers,
            loads,
        });
    }
}

fn rewriteParamReaders(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    frame_slot: usize,
    entry_root: u32,
    inst_count: u32,
) FailureChannel.Error!void {
    const engine = self.slotLoads();
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    try engine.collectEmittedReaders(arg_inst, &readers);
    // A parameter with no emitted reader keeps its frame slot but costs no material: the caller
    // still writes it, and no instruction in this body will load it.
    if (readers.items.len == 0) return;
    const field = FrameLayout.paramSlotFieldAt(frame_slot);
    // All placements share the one field pointer; the loads differ only in where they run.
    const field_ptr = try FrameLayout.emitParamFieldPtr(self.pt, self.writer, self.frame_ptr_inst, arg_inst, field);
    try self.emitted_body.append(self.gpa, field_ptr);
    try self.tables.param_field_ptr.put(self.gpa, arg_inst, field_ptr);
    const arg_ty = InstView.dataAs(self.sema, arg_inst, .arg).ty.toType();
    const outcome = try engine.insertSlotLoads(.{
        .def = arg_inst,
        .ty = arg_ty,
        .ptr = field_ptr,
        .write = .before_body,
        .availability = .{ .at_entry = true },
        .unshared = .def_reader,
    }, readers.items, entry_root);
    const summary = outcome.load;
    const body_id = self.emission_order.bodyOfInst(arg_inst);
    self.logParamLoad(
        arg_inst,
        body_id,
        summary.anchor,
        summary.kind.token(),
        summary.reader_count,
        summary.load_count,
        if (outcome.reason) |reason| reason.token() else null,
    );
    if (summary.entry_load) |load| {
        try self.redirectUses(inst_count, arg_inst, load.toRef(), .param_rewrite);
    } else {
        try self.auditUses(inst_count, arg_inst);
    }
}

/// Rewrite a `stack` parameter's readers to tuple-field loads. The tuple pointer is live only for
/// the first drive and only before its first suspension, so the grouping runs without the entry
/// fallback (`groupReaders`, not `insertSlotLoads`) and each group derives its field pointer at the
/// reader anchor it already proves is first-drive-only. Field pointers are never created in the
/// prologue: there `params` is a drive-local argument and on a resume it is null.
fn rewriteStackParamReaders(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    stack_field: u32,
    entry_root: u32,
    inst_count: u32,
) FailureChannel.Error!void {
    const engine = self.slotLoads();
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    try engine.collectEmittedReaders(arg_inst, &readers);
    if (readers.items.len == 0) return;
    const tuple_ty = self.param_fact.stackParamsType();
    const tuple_field_count = tuple_ty.structFieldCount(self.pt.zcu);
    alwaysAssert(
        stack_field < tuple_field_count,
        "a stack parameter field is outside its StackParams tuple: inst={d} field={d} tuple_fields={d}",
        .{ @intFromEnum(arg_inst), stack_field, tuple_field_count },
    );
    var groups = try engine.groupReaders(.{ .before_body = {} }, readers.items, .def_reader, entry_root);
    defer groups.deinit(self.gpa);
    var sites: std.ArrayListUnmanaged(PlanTables.StackParamLoadSite) = .empty;
    defer sites.deinit(self.gpa);
    const summary = try engine.installStackParamLoads(
        arg_inst,
        InstView.dataAs(self.sema, arg_inst, .arg).ty.toType(),
        self.param_insts.params.toRef(),
        tuple_ty,
        stack_field,
        &groups,
        &sites,
    );
    const body_id = self.emission_order.bodyOfInst(arg_inst);
    self.logParamLoad(
        arg_inst,
        body_id,
        summary.anchor,
        summary.kind.token(),
        summary.reader_count,
        summary.load_count,
        if (summary.kind == .cycle_container) SlotLoads.PreheaderVerdict.admissible.token() else null,
    );
    try self.tables.param_stack_loads.put(self.gpa, arg_inst, sites);
    sites = .empty;
    try self.auditUses(inst_count, arg_inst);
}

/// Point the body's uses at the material that replaces a function-level value: a frame load for a
/// parameter, a slot pointer for a local that left the stack, or the caller's result location for
/// the return pointer. Runs before any label or dispatch lands, because the operand walker
/// refuses unknown tags (`z_label` among them) and the replacement refs have to dominate every
/// reader.
pub fn rewriteStorage(self: *BodyPrologue) FailureChannel.Error!void {
    // The body as it stood before any of this material existed. A slot pointer the pass built, or
    // load carries no function-level value, so only the original instructions can hold a
    // reference that needs redirecting -- and reading the count once keeps each rewrite linear
    // in the body instead of in what the rewrites themselves append.
    const inst_count: u32 = @intCast(self.sema.air_instructions.len);
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    for (self.param_fact.entries) |entry| {
        switch (entry.passing_mode) {
            .none => abortCompilation("a single-valued parameter reached a passing entry", .{}),
            .frame => try self.rewriteParamReaders(
                entry.arg_inst,
                requirePresent(entry.frame_slot, "a frame parameter without a slot: inst={d}", .{@intFromEnum(entry.arg_inst)}),
                entry_root,
                inst_count,
            ),
            .stack => try self.rewriteStackParamReaders(
                entry.arg_inst,
                requirePresent(entry.stack_field, "a stack parameter without a tuple field: inst={d}", .{@intFromEnum(entry.arg_inst)}),
                entry_root,
                inst_count,
            ),
        }
    }
    // z-dialect: fold a later user load into an earlier one before the frame redirect rewrites the
    // alloc's uses. The pass's own slot loads are placed below and never take this path.
    try self.forwardAllocLoads(inst_count, entry_root);
    for (self.tables.alloc_insts.items) |alloc_inst| {
        // A local that stays on the stack keeps its own storage: there is no slot pointer to
        // send its uses at, and the body lays the `alloc` down itself.
        if (self.layout.alloc_stack.contains(alloc_inst)) continue;
        const slot_ptr = try self.writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(
                self.pt,
                InstView.dataAs(self.sema, alloc_inst, .ty).childType(self.pt.zcu),
            )).toIntern()),
            self.frame_ptr_inst.toRef(),
            requirePresent(
                self.tables.alloc_frame.get(alloc_inst),
                "a promoted local without a frame slot: alloc_inst={d}",
                .{@intFromEnum(alloc_inst)},
            ),
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        try self.redirectUses(inst_count, alloc_inst, slot_ptr.toRef(), .alloc_rewrite);
    }
    // A return pointer names the caller's result location. A body whose result has no runtime
    // bits has no such location (`result_ptr` is null), but its `ret_ptr` still needs a defined
    // address: the composite-write path derives field pointers from it, and those instructions
    // stay in the body (the stores through them are the ones Sema already dropped). An `alloc`
    // of the pointer type is the upstream answer for "the address of a zero-bit value": it
    // lowers to a well-defined non-null integer, and nothing is ever written through it.
    if (self.result_ptr) |result_ptr| {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            try self.redirectUses(inst_count, ret_ptr_inst, result_ptr.ref, .ret_ptr_rewrite);
        }
    } else {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            const scratch = try self.writer.appendAlloc(InstView.dataAs(self.sema, ret_ptr_inst, .ty));
            try self.emitted_body.append(self.gpa, scratch);
            try self.redirectUses(inst_count, ret_ptr_inst, scratch.toRef(), .ret_ptr_scratch);
        }
    }
}

/// z-dialect: forward later user loads of one `alloc` to the first load of the same address.
///
/// The slot-load engine groups a definition's readers; a user local is not a definition. Its loads
/// stand in the body and every one of them can execute, so the only proof that removes a load is
/// store-load forwarding: one store fills the local, and a later load reads the same bytes back
/// with no possibly-aliasing write or call between them. The narrow rule accepts only direct
/// loads/stores of the alloc (a derived pointer, slice, or pointer compare is left alone), one
/// store, and a store and surviving load that one segment holds (`anchorDominatesReader` plus
/// `anchorReachesInSegment`). The store does not have to share the first load's body: a store in
/// an ancestor body that the body tree proves dominates the child is enough, and the surviving
/// load keeps the first load's place. A store through another alloc or frame field between the
/// loads is allowed: the address never escaped, so it cannot name this storage. Calls, inline
/// assembly, and the memory-writing tags whose destination the pass does not model keep the
/// per-load shape.
///
/// A loop body is not single-entry, so the store cannot dominate a load inside it through the body
/// tree. That shape takes the preheader instead (`allocPreheaderShape`): the store reaches the
/// container, one load is laid down in front of it, and every user load in the body is redirected
/// to that load. The preheader load runs once per loop entry instead of once per read per
/// iteration.
///
/// The surviving load is the first load after the store. Every later load is redirected to it and
/// recorded in `PlanTables.alloc_forwarded_loads`, which is what makes the emitter drop the old
/// instruction instead of leaving a dead load in the pre-optimization IR. The preheader form moves
/// the surviving load instead: `LoadsBefore` lays it down in front of the container and the same
/// table skips it where it stood.
fn forwardAllocLoads(self: *BodyPrologue, inst_count: u32, entry_root: u32) FailureChannel.Error!void {
    const gpa = self.gpa;
    var loads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer loads.deinit(gpa);
    var stores: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer stores.deinit(gpa);
    for (self.tables.alloc_insts.items) |alloc_inst| {
        loads.clearRetainingCapacity();
        stores.clearRetainingCapacity();
        if (!try self.collectDirectAllocUses(alloc_inst, &loads, &stores)) continue;
        if (stores.items.len != 1 or loads.items.len < 2) continue;
        // A spilled load gets a `store_by_def` store that names its result. Dropping the load would
        // leave that store pointing at an instruction the emitter never lays, so the forwarding
        // rule leaves the whole local alone while any of its loads is spilled.
        var spilled_load = false;
        for (loads.items) |load| {
            if (self.spill.ty_of.contains(load)) {
                spilled_load = true;
                break;
            }
        }
        if (spilled_load) continue;
        // The users index is in instruction order, not emission order. The body proof and the
        // interval below both read emission positions.
        std.mem.sort(Air.Inst.Index, loads.items, self.emission_order, struct {
            fn lessThan(order: *const EmissionOrder, a: Air.Inst.Index, b: Air.Inst.Index) bool {
                const a_node = order.pos_of.get(a) orelse
                    abortCompilation("an alloc load has no emission node: inst={d}", .{@intFromEnum(a)});
                const b_node = order.pos_of.get(b) orelse
                    abortCompilation("an alloc load has no emission node: inst={d}", .{@intFromEnum(b)});
                return a_node < b_node;
            }
        }.lessThan);
        const store = stores.items[0];
        // The preheader is asked first: when every load sits in one repeating body, keeping the
        // first load there would reload once per iteration, and the body proof would accept that
        // shape because the store dominates the loop's entry. The preheader pays the load once per
        // loop entry instead.
        if (self.allocPreheaderShape(alloc_inst, store, loads.items, entry_root)) |container| {
            try self.hoistAllocLoad(inst_count, alloc_inst, container, loads.items);
            continue;
        }
        if (self.allocForwardShape(alloc_inst, store, loads.items)) {
            const source = loads.items[0];
            const reader_count = try self.countAllocLoadReaders(loads.items);
            log.debug("alloc-load: func={d} def={d} anchor={d} readers={d} loads={d}", .{
                @intFromEnum(self.func_index),
                @intFromEnum(alloc_inst),
                @intFromEnum(source),
                reader_count,
                @as(u32, 1),
            });
            for (loads.items[1..]) |load| {
                try self.redirectUses(inst_count, load, source.toRef(), .alloc_load_forward);
                try self.tables.alloc_forwarded_loads.put(gpa, load, {});
            }
        }
    }
}

/// The readers of every user load, counted once each: the data reads the surviving load serves after
/// the redirects, and the number the `alloc-load` event reports.
fn countAllocLoadReaders(self: *BodyPrologue, loads: []const Air.Inst.Index) std.mem.Allocator.Error!u32 {
    const engine = self.slotLoads();
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    var count: u32 = 0;
    for (loads) |load| {
        try engine.collectEmittedReaders(load, &readers);
        count += @intCast(readers.items.len);
        readers.clearRetainingCapacity();
    }
    return count;
}

/// Move the surviving load to the container's preheader and point every later user load at it.
///
/// The load is an AIR member with an emission node, so moving it needs no new instruction: the
/// emitter's `.load` arm skips it where it stood (the same `alloc_forwarded_loads` entry a dropped
/// load takes), and `LoadsBefore` lays it down in front of the container. Keeping the node matters
/// to `EmittedBody.assertAllocPlacements`: a pass-appended instruction has no node, and the one
/// access that verifier allows it to name a stack local with is a store of the address value. A
/// moved load still answers the placement's segment question, which the preheader proof has
/// already made true for every load in the cycle.
fn hoistAllocLoad(
    self: *BodyPrologue,
    inst_count: u32,
    alloc_inst: Air.Inst.Index,
    container: Air.Inst.Index,
    loads: []const Air.Inst.Index,
) FailureChannel.Error!void {
    const gpa = self.gpa;
    const source = loads[0];
    try self.loads_before.add(gpa, container, source);
    const reader_count = try self.countAllocLoadReaders(loads);
    log.debug("alloc-load: func={d} def={d} anchor={d} readers={d} loads={d}", .{
        @intFromEnum(self.func_index),
        @intFromEnum(alloc_inst),
        @intFromEnum(container),
        reader_count,
        @as(u32, 1),
    });
    try self.tables.alloc_forwarded_loads.put(gpa, source, {});
    for (loads[1..]) |load| {
        try self.redirectUses(inst_count, load, source.toRef(), .alloc_load_forward);
        try self.tables.alloc_forwarded_loads.put(gpa, load, {});
    }
}

/// Collect the alloc's uses only when every one of them is a direct load or store of the alloc
/// itself. A derived address would make the alias question below a different one; a debug record
/// emits no instruction and is ignored. Any other use means the local is not the simple cell this
/// rule can forward.
fn collectDirectAllocUses(
    self: *BodyPrologue,
    alloc_inst: Air.Inst.Index,
    loads: *std.ArrayListUnmanaged(Air.Inst.Index),
    stores: *std.ArrayListUnmanaged(Air.Inst.Index),
) std.mem.Allocator.Error!bool {
    var cursor = self.emission_order.users.cursor(alloc_inst);
    while (cursor.next()) |user| {
        if (user == alloc_inst) continue;
        switch (AirView.tagOf(self.sema, user)) {
            .load => {
                const operand = InstView.dataAs(self.sema, user, .ty_op).operand.toIndexAllowNone() orelse return false;
                if (operand != alloc_inst) return false;
                try loads.append(self.gpa, user);
            },
            .store, .store_safe => {
                const dest = InstView.dataAs(self.sema, user, .bin_op).lhs.toIndexAllowNone() orelse return false;
                if (dest != alloc_inst) return false;
                try stores.append(self.gpa, user);
            },
            // Debug records emit no instruction. `dbg_var_ptr` names the local's address and
            // `dbg_var_val` names a value read from it; neither is an access that can change the
            // storage, and the load rewrite updates the value record with the same all-uses sweep.
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => return false,
        }
    }
    return true;
}

/// Whether one store and one segment can carry every load of an alloc through the first load.
///
/// The store has to dominate the first load, and the first load every later one; otherwise a path
/// reaches a reader without executing the load it would be redirected to. The bodies may differ: a
/// store in an ancestor body that the body tree proves dominates a single-entry child is enough,
/// and a loop body -- not single-entry -- fails this proof and is answered by the preheader form
/// (`allocPreheaderShape`) instead. The interval between the store and the last load is then
/// searched for writes that can change the local: a store whose destination is another instruction
/// is safe because the alloc never escaped, while a call or an unmodelled memory write keeps the
/// conservative per-load shape.
fn allocForwardShape(
    self: *BodyPrologue,
    alloc_inst: Air.Inst.Index,
    store: Air.Inst.Index,
    loads: []const Air.Inst.Index,
) bool {
    const pos_of = &self.emission_order.pos_of;
    const store_node = pos_of.get(store) orelse return false;
    const source = loads[0];
    const source_node = pos_of.get(source) orelse return false;
    if (source_node <= store_node) return false;
    if (!self.emission_order.anchorDominatesReader(store, source)) return false;
    if (!self.graph.anchorReachesInSegment(pos_of, store, source)) return false;
    // `loads` is sorted by emission position and `source` is its first element, so the checks
    // above have already proven every later load stands after the store.
    var last_node = source_node;
    for (loads) |load| {
        const node = pos_of.get(load) orelse return false;
        if (load != source) {
            if (!self.emission_order.anchorDominatesReader(source, load)) return false;
            if (!self.graph.anchorReachesInSegment(pos_of, source, load)) return false;
        }
        if (node > last_node) last_node = node;
    }
    return self.allocIntervalClean(alloc_inst, store_node, last_node);
}

/// Whether the instructions between a store and the last load leave the local alone. A store whose
/// destination is another instruction is safe because the alloc never escaped; a call, inline
/// assembly, a z drive primitive, or an unmodelled memory write keeps the per-load shape.
fn allocIntervalClean(
    self: *BodyPrologue,
    alloc_inst: Air.Inst.Index,
    store_node: u32,
    last_node: u32,
) bool {
    var node = store_node + 1;
    while (node < last_node) : (node += 1) {
        const inst = self.emission_order.order.items[node];
        switch (AirView.tagOf(self.sema, inst)) {
            .store, .store_safe => {
                const dest = InstView.dataAs(self.sema, inst, .bin_op).lhs.toIndexAllowNone() orelse continue;
                // The direct-use filter admitted exactly one store (the one at `store_node`, behind
                // the interval), so a second one here means the users index missed a use. Keep the
                // conservative answer for that disagreement rather than trusting the count.
                if (dest == alloc_inst) return false;
            },
            else => if (blocksAllocLoadForward(AirView.tagOf(self.sema, inst))) return false,
        }
    }
    return true;
}

/// Whether one store can fill the local before a loop's preheader and one load there can serve
/// every user load in the loop body.
///
/// The forwarding shape asks the store to dominate the first load; a loop body is not single-entry,
/// so that proof cannot answer for a store outside the loop. The preheader can: the store dominates
/// the container instruction (a member of an enclosing body), and the container's preheader runs
/// before the body on every path into it. The frequency argument is positional: one load per loop
/// entry instead of one per read per iteration.
///
/// Every load must lie on an emission-CFG cycle (`inCycle`) and share one container, every drive
/// root that reaches the container must stand at or before it (`driveRootsAtOrBefore`), the store
/// must dominate the container and reach it in one segment, and the container must reach every
/// load in one segment. The last two checks reject a cycle whose back edge crosses a suspension: a
/// drive resuming inside the body would skip the preheader and read a value this drive never loaded. The interval keeps the forwarding shape's write and call refusal: the load
/// reads the slot once, so a write or an unmodelled access in that interval could change what a
/// later in-loop read would have seen.
fn allocPreheaderShape(
    self: *BodyPrologue,
    alloc_inst: Air.Inst.Index,
    store: Air.Inst.Index,
    loads: []const Air.Inst.Index,
    entry_root: u32,
) ?Air.Inst.Index {
    const pos_of = &self.emission_order.pos_of;
    const store_node = pos_of.get(store) orelse return null;
    var container: ?Air.Inst.Index = null;
    var last_node = store_node;
    for (loads) |load| {
        const node = pos_of.get(load) orelse return null;
        if (node <= store_node) return null;
        if (node > last_node) last_node = node;
        if (!self.graph.inCycle(node)) return null;
        const found = self.emission_order.cycleContainer(load);
        if (container) |known| {
            if (known != found) return null;
        } else {
            container = found;
        }
    }
    const found = container orelse return null;
    const container_node = pos_of.get(found) orelse return null;
    if (container_node <= store_node) return null;
    if (!self.emission_order.anchorDominatesReader(store, found)) return null;
    if (!self.graph.driveRootsAtOrBefore(entry_root, container_node)) return null;
    if (!self.graph.anchorReachesInSegment(pos_of, store, found)) return null;
    for (loads) |load| {
        if (!self.graph.anchorReachesInSegment(pos_of, found, load)) return null;
    }
    if (!self.allocIntervalClean(alloc_inst, store_node, last_node)) return null;
    return found;
}

/// Instructions between the store and the last load that keep the conservative per-load shape.
/// A `store`/`store_safe` is decided by `allocForwardShape` from its destination; the call family,
/// inline assembly, the z drive primitives, and the memory writes whose destination is not a
/// direct alloc cannot be proven disjoint here.
fn blocksAllocLoadForward(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .call, .call_always_tail, .call_never_tail, .call_never_inline, .assembly => true,
        .z_call, .z_yield, .z_spawn, .z_resume, .z_cancel => true,
        .memset, .memset_safe, .memcpy, .memmove => true,
        .cmpxchg_weak, .cmpxchg_strong => true,
        .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release, .atomic_store_seq_cst => true,
        .atomic_rmw, .vector_store_elem, .set_union_tag => true,
        .optional_payload_ptr_set, .errunion_payload_ptr_set => true,
        else => false,
    };
}

/// Which redirect the prologue is performing. The value names the rewrite in the debug log and
/// keeps the redirect call sites from spelling their own label.
const RewriteContext = enum {
    param_rewrite,
    alloc_load_forward,
    alloc_rewrite,
    ret_ptr_rewrite,
    ret_ptr_scratch,

    fn token(self: RewriteContext) []const u8 {
        return switch (self) {
            .param_rewrite => "param-rewrite",
            .alloc_load_forward => "alloc-load-forward",
            .alloc_rewrite => "alloc-rewrite",
            .ret_ptr_rewrite => "ret-ptr-rewrite",
            .ret_ptr_scratch => "ret-ptr-scratch",
        };
    }
};

/// Swap every use of `old` for `new` among the body's first `inst_count` instructions, then the
/// call argument tables (a copy the emitter reads later, so it needs the same redirect). A
/// reference still in place afterwards is one the walk did not see, and the body cannot be laid
/// down with it left behind. `context` names the rewrite in the debug log.
fn redirectUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index, new: Air.Inst.Ref, context: RewriteContext) FailureChannel.Error!void {
    // The call-site tables are not a view of the AIR, so rewriting them first cannot make the walk
    // below enumerate more (or fewer) references; one order for all three redirects keeps this
    // method the only place either happens.
    {
        var site_it = self.tables.call_site_of.valueIterator();
        while (site_it.next()) |site| {
            for (site.user_args.items) |*arg| {
                if (arg.ref.toIndexAllowNone()) |arg_inst| {
                    if (arg_inst == old) arg.ref = new;
                }
            }
        }
    }
    var walker: WritableWalker = .{ .sema = self.sema };
    for (0..inst_count) |j| {
        const user: Air.Inst.Index = @enumFromInt(j);
        if (user == old) continue;
        const outcome = try walker.visitOwnPayload(user, .{
            .replace = .{ .old = old, .new = new },
        });
        if (!outcome.ok) {
            log.debug("rewrite-unmodeled: context={s} use_inst={d}", .{ context.token(), @intFromEnum(user) });
            return self.failures.refuse(FailureChannel.operandWalkFailure("operand-walk", AirView.tagOf(self.sema, user)));
        }
        if (try Operands.findRefPayloadOffset(self.sema, user, old)) |location| {
            Operands.reportMissedRef(self.sema, user, old, location);
            return self.failures.refuse(FailureChannel.emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(AirView.tagOf(self.sema, user)), @intFromEnum(user),
            }));
        }
    }
}

/// Check the body's first `inst_count` instructions for a reference `old` that every insertion
/// should have redirected. This is the check-only half of `redirectUses`: a parameter whose readers
/// all sit behind loop preheaders has no dominating entry load to sweep a leftover
/// into, so `rewriteParamReaders` calls this instead of leaving the audit out. Records the emitter
/// drops and stores the callee already filled carry refs on purpose, so the same membership and
/// `isEmittedRead` gates as collection decide which instructions owe a redirect.
fn auditUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index) FailureChannel.Error!void {
    const engine = self.slotLoads();
    var walker: ReadOnlyWalker = .{ .sema = self.sema };
    for (0..inst_count) |j| {
        const user: Air.Inst.Index = @enumFromInt(j);
        if (user == old) continue;
        // The users index only carries instructions the emission order recorded; an instruction
        // outside every walked body is never emitted and owes no redirect here.
        if (!self.emission_order.pos_of.contains(user) or !engine.isEmittedRead(old, user)) continue;
        const outcome = try Operands.walk(&walker, user, .{ .find = old });
        if (!outcome.ok) {
            return self.failures.refuse(FailureChannel.operandWalkFailure("operand-walk", AirView.tagOf(self.sema, user)));
        }
        if (outcome.found) {
            return self.failures.refuse(FailureChannel.emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d} target_inst={d}", .{
                @tagName(AirView.tagOf(self.sema, user)), @intFromEnum(user), @intFromEnum(old),
            }));
        }
    }
}

/// Lay down a spilled definition's slot pointer in the prologue and record the store that fills
/// it; the emitter replays that store where the definition is laid down. The readers a suspension
/// separates from the definition then name the loads that read the slot back, and those loads are
/// grouped by where their readers run (see `groupReaders`): one load per covering anchor, one per
/// cycle container whose preheader proves it runs before every reader, and one per reader for the
/// rest.
///
/// The `register-value-load` event is the only measurement of how many loads one definition costs:
/// the placement counts say which values took a frame slot, not how often the slot is read back.
/// One line per definition that lays at least one load (an absent line is zero, like the placement
/// family), naming the first load's anchor and the number of loads against the number of readers
/// they serve. The two numbers are the acceptance surface for load sharing: with one load per
/// reader they are equal, and the gap is exactly the sharing that happened.
///
/// An operand walk that cannot model a reader returns `error.ZLoweringFail` through the failure
/// sink; an allocation failure keeps travelling unchanged.
pub fn emitSpills(self: *BodyPrologue) FailureChannel.Error!void {
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    const engine = self.slotLoads();
    // The users index was built before this material existed, so the walk below visits the
    // instructions that existed then; the material itself carries no cross-suspend operand.
    for (self.spill.defs.items) |def| {
        // Both tables hold an entry for every definition: `SpillAnalysis.analyze` admits a type only
        // after proving it has runtime bits, and `SlotLayout.init` reserves a slot for each. A miss
        // is those two steps disagreeing, so it names the definition rather than loading through null.
        const def_ty: Type = requirePresent(self.spill.ty_of.get(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
        const slot: u32 = requirePresent(self.spill.slot_of.get(def), "a spilled definition without a slot: inst={d}", .{@intFromEnum(def)});
        const slot_ptr = try self.writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, def_ty)).toIntern()),
            self.frame_ptr_inst.toRef(),
            slot,
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        try self.tables.spill_slot_ptr.put(self.gpa, def, slot_ptr);
        const store = try self.writer.appendStore(slot_ptr.toRef(), def.toRef());
        AirWriter.logAllocStore(self.sema, def.toRef(), .spill_def);
        try self.store_by_def.set(self.gpa, def, store);
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        try engine.collectEmittedReaders(def, &readers);
        // The spill set was derived from this same crossing predicate, so a read it does not
        // report is left alone and a read it reports is redirected: the two passes have to agree,
        // or a read would use the original value across the suspension the slot exists to survive.
        // The index holds laid-down users only, so a read without a node is the index and the node
        // table disagreeing, not a read to skip.
        var live: usize = 0;
        for (readers.items) |user| {
            alwaysAssert(self.emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            if (!SuspensionGraph.liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .register_value, def, user)) continue;
            readers.items[live] = user;
            live += 1;
        }
        readers.items = readers.items[0..live];
        if (readers.items.len == 0) continue;
        var groups = try engine.groupReaders(.{ .at = def }, readers.items, .def_reader, entry_root);
        defer groups.deinit(self.gpa);
        const summary = try engine.installGroupedLoads(def, def_ty, slot_ptr, &groups, &refuseSpillRewrite);
        log.debug("register-value-load: def={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
            @intFromEnum(def),
            @intFromEnum(summary.anchor),
            summary.kind.token(),
            summary.reader_count,
            summary.load_count,
        });
    }
    // Pure TLS-place derivations are not parked in a frame slot. Replay the address chain at each
    // crossing reader so it samples the drive's thread and refers to this drive's instance.
    for (self.spill.remat_defs.items) |def| {
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        try engine.collectEmittedReaders(def, &readers);
        var walker: WritableWalker = .{ .sema = self.sema };
        for (readers.items) |user| {
            alwaysAssert(self.emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            if (!SuspensionGraph.liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .register_value, def, user)) continue;
            const replacement = try self.emitRematPlace(def, user);
            try engine.redirectRead(&walker, user, def, replacement);
        }
    }
}

/// Replay a rematerializable place chain just before `anchor` and return the new pointer ref.
/// Each node appends its clone in dependency order through `loads_before`, so the chain runs in the
/// drive and thread that execute the crossing reader.
fn emitRematPlace(
    self: *BodyPrologue,
    inst: Air.Inst.Index,
    anchor: Air.Inst.Index,
) FailureChannel.Error!Air.Inst.Ref {
    switch (AirView.tagOf(self.sema, inst)) {
        .runtime_nav_ptr => {
            const copy = try self.writer.appendInst(.{
                .tag = .runtime_nav_ptr,
                .data = .{ .ty_nav = InstView.dataAs(self.sema, inst, .ty_nav) },
            });
            try self.loads_before.add(self.gpa, anchor, copy);
            return copy.toRef();
        },
        .struct_field_ptr,
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => {
            const field = requirePresent(InstView.fieldPtrOf(self.sema, inst), "a rematerialized place lost its field pointer: inst={d}", .{@intFromEnum(inst)});
            const base = requirePresent(field.base.toIndexAllowNone(), "a rematerialized field pointer has no base instruction: inst={d}", .{@intFromEnum(inst)});
            const base_ref = try self.emitRematPlace(base, anchor);
            const copy = try self.writer.appendStructFieldPtr(field.ptr_ty, base_ref, field.field_idx);
            try self.loads_before.add(self.gpa, anchor, copy);
            return copy.toRef();
        },
        .bitcast => {
            const ty_op = InstView.dataAs(self.sema, inst, .ty_op);
            const base = requirePresent(ty_op.operand.toIndexAllowNone(), "a rematerialized cast has no base instruction: inst={d}", .{@intFromEnum(inst)});
            const base_ref = try self.emitRematPlace(base, anchor);
            const copy = try self.writer.appendBitcast(ty_op.ty, base_ref);
            try self.loads_before.add(self.gpa, anchor, copy);
            return copy.toRef();
        },
        .addrspace_cast, .optional_payload_ptr, .unwrap_errunion_payload_ptr => {
            const tag = AirView.tagOf(self.sema, inst);
            const ty_op = InstView.dataAs(self.sema, inst, .ty_op);
            const base = requirePresent(ty_op.operand.toIndexAllowNone(), "a rematerialized projection has no base instruction: inst={d}", .{@intFromEnum(inst)});
            const base_ref = try self.emitRematPlace(base, anchor);
            const copy = try self.writer.appendInst(.{
                .tag = tag,
                .data = .{ .ty_op = .{ .ty = ty_op.ty, .operand = base_ref } },
            });
            try self.loads_before.add(self.gpa, anchor, copy);
            return copy.toRef();
        },
        else => abortCompilation("a non-place instruction reached rematerialization: inst={d}", .{@intFromEnum(inst)}),
    }
}

/// Report the reader a spilled definition's rewrite could not decode, then hand the failure back.
/// `spill-rewrite` is the only event that can name the use: the operand walk fails per instruction,
/// and `SlotLoads.installGroupedLoads` is where that instruction is in hand.
fn refuseSpillRewrite(reader: Air.Inst.Index, err: FailureChannel.Error) FailureChannel.Error {
    if (err == error.ZLoweringFail) log.debug("spill-rewrite: use_inst={d}", .{@intFromEnum(reader)});
    return err;
}

/// A value-carrying container delivers its result into its own frame slot, or into the alloca
/// that stands in for one when the read stays in the same segment. The gear decides where the slot
/// lives, not how its readers are served: a framed slot is issued and appended here, an alloca came
/// from the planner, and both take the shared grouping pipeline (`serveSlotReads`): the body
/// grouping's own anchor, a cycle container's preheader, and a conditional branch. The container's
/// deliveries are the write model that pipeline reads
/// (`SlotWrite.deliveries`); a container whose value has no runtime bits has no slot
/// (`SlotLayout` skipped it) and no store (`carriesValue` refuses it), so its readers name the
/// type's one value instead.
pub fn serveValueContainerReads(self: *BodyPrologue) FailureChannel.Error!void {
    const engine = self.slotLoads();
    for (self.tables.value_containers.items) |block_inst| {
        const container_ty = InstView.dataAs(self.sema, block_inst, .ty_pl).ty.toType();
        if (!container_ty.hasRuntimeBits(self.pt.zcu)) {
            try engine.serveReads(block_inst, container_ty, .{ .single = .value_container });
            continue;
        }
        var writes: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer writes.deinit(self.gpa);
        try self.collectValueContainerWrites(block_inst, &writes);
        const slot_ptr = try self.valueContainerSlotPtr(block_inst, container_ty);
        if (try engine.serveSlotReads(block_inst, container_ty, slot_ptr, writes.items)) |outcome| {
            const summary = outcome.load;
            log.debug("value-container-load: def={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
                @intFromEnum(block_inst),
                @intFromEnum(summary.anchor),
                summary.kind.token(),
                summary.reader_count,
                summary.load_count,
            });
        }
    }
}

/// Pointer to a container's own slot: the entry-zone alloca when the deliveries and reads share one
/// segment, otherwise the frame field. The field pointer is built here and appended once, ahead of
/// every load that reads through it; `SlotLayout` reserved the field, so a missing index is the two
/// halves disagreeing rather than a container without a slot.
fn valueContainerSlotPtr(
    self: *BodyPrologue,
    block_inst: Air.Inst.Index,
    container_ty: Type,
) FailureChannel.Error!Air.Inst.Index {
    if (self.layout.value_container_stack.get(block_inst)) |alloc_inst| return alloc_inst;
    const field_ptr = try self.writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, container_ty)).toIntern()),
        self.frame_ptr_inst.toRef(),
        requirePresent(
            self.tables.value_container_frame.get(block_inst),
            "a framed value container without a slot: inst={d}",
            .{@intFromEnum(block_inst)},
        ),
    );
    try self.emitted_body.append(self.gpa, field_ptr);
    return field_ptr;
}

/// Every instruction that can write a value container's slot: a `br` that targets the container
/// (the branch that carries the block result). The list is an over-approximation on purpose: a `br`
/// whose operand is a call result or a yield carries the value a load placed before the branch,
/// and keeping the branch in the list can only make the shared-load proof stricter. A container
/// whose slot has no writer at all is not a shape the placement can group, and `serveSlotReads`
/// falls back per reader.
fn collectValueContainerWrites(
    self: *BodyPrologue,
    block_inst: Air.Inst.Index,
    writes: *std.ArrayListUnmanaged(Air.Inst.Index),
) FailureChannel.Error!void {
    if (self.emission_order.branches_of.get(block_inst)) |branches| {
        try writes.appendSlice(self.gpa, branches.items);
    }
}

/// A call result lands in the caller-side slot the frame reserved for it (`frame`) or in the
/// typed pointer into the shared entry-zone alloca (`stack`).
///
/// The callee writes that storage at its `ret`, through the result pointer the call hands it, so the
/// write is behind the call site's continuation however the reads are placed; a load may therefore
/// stand anywhere the reads are reachable from. The two gears differ in where the storage lives,
/// not in how the loads are placed: both group their readers with `groupReaders` over the slot
/// write at the site. The `call-result-load` line reports the shape a definition took, one line per
/// definition that lays at least one load: `loads` equal to `readers` is the reader-per-load
/// fallback, and the gap between them is the sharing the placement proved. A site with no
/// laid-down reader keeps its slot so the callee always receives a valid aligned result pointer,
/// but lays down no load and prints no line.
pub fn serveCallResultReads(self: *BodyPrologue) FailureChannel.Error!void {
    // A body with no request has no load to place and no use for the entry root, so it is not
    // refused for a missing one; the lookup still happens once per body, not once per definition.
    if (self.tables.call_result_frame_requests.items.len == 0) return;
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    const engine = self.slotLoads();
    for (self.tables.call_result_frame_requests.items) |z_inst| {
        const site: CallSite = requirePresent(
            self.tables.call_site_of.get(z_inst),
            "a call-result request without a call-site record: inst={d}",
            .{@intFromEnum(z_inst)},
        );
        const callee_result_ty = site.callee_result_ty;
        const is_stack = self.layout.call_result_stack.contains(z_inst);
        const slot_ptr: Air.Inst.Index = blk: {
            if (self.layout.call_result_stack.get(z_inst)) |site_ptr| break :blk site_ptr;
            const field_ptr = try self.writer.appendStructFieldPtr(
                Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, callee_result_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                requirePresent(
                    self.tables.call_result_frame.get(z_inst),
                    "a framed call result without a slot: inst={d}",
                    .{@intFromEnum(z_inst)},
                ),
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :blk field_ptr;
        };
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        try engine.collectEmittedReaders(z_inst, &readers);
        if (readers.items.len == 0) continue;
        // Every read of a stack site is in the segment the callee wrote the result in, so
        // `groupReaders` applies unchanged: one load at the earliest covering anchor, a cycle
        // container's preheader, a branch, or the delivery point. Frame sites cross a suspension
        // and report an unshared group as `continuation`; the same engine and proofs serve both.
        var groups = try engine.groupReaders(
            .{ .at = z_inst },
            readers.items,
            if (is_stack) .def_reader else .continuation,
            entry_root,
        );
        defer groups.deinit(self.gpa);
        const summary = try engine.installGroupedLoads(z_inst, callee_result_ty, slot_ptr, &groups, null);
        log.debug("call-result-load: def={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
            @intFromEnum(z_inst),
            @intFromEnum(summary.anchor),
            summary.kind.token(),
            summary.reader_count,
            summary.load_count,
        });
    }
}

/// A resume value is delivered out of band: the driver writes the argument into the task's
/// `.resuming` payload, so a read that happens before the next suspension reads it in place
/// there, with no slot and no consumer to write for. Only a read that crosses a further
/// suspension needs the frame slot the resume value save fills, and its field pointer is laid
/// down once per yield.
///
/// A framed resume value's reads are grouped exactly like a spilled register value's, and the
/// `resume-value-load` event reports them the same way: the definition it names is the `@yield`
/// instruction, and the slot's only write is the save laid down at that yield's continuation, so
/// every anchor the grouping accepts is behind the write. A directly placed value takes the same
/// grouping, with the `@yield` as the definition whose storage the driver fills before it dispatches:
/// every read is in the segment the driver wrote it for (`zInstResultStaysInSegment` answers `.none`
/// only then), so one load at the body's earliest reader, or at a cycle container's preheader when
/// the readers repeat inside one drive, reads this dispatch's value. The same `resume-value-load`
/// event reports both gears: the gear decides the storage and the unshared anchor kind
/// (`continuation` for the frame save, `def_reader` for the payload), not the event name.
///
/// A yield with no emitted reader has nothing to read back: it emits no state access, no payload or
/// slot pointer and no load, and its placement still stays in `yield_direct` because an empty reader
/// set crosses no suspension. The yield instruction itself still parks through the emitter.
pub fn serveYieldReads(self: *BodyPrologue, task_arg: Air.Inst.Index) FailureChannel.Error!void {
    const engine = self.slotLoads();
    var direct_state_ptr: ?Air.Inst.Index = null;
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    for (self.tables.yield_frame_requests.items) |inst| {
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        try engine.collectEmittedReaders(inst, &readers);
        if (readers.items.len == 0) continue;
        const yield_ty = InstView.dataAs(self.sema, inst, .ty_op).ty.toType();
        const yield_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, yield_ty)).toIntern());
        const is_direct = self.layout.yield_direct.contains(inst);
        const storage_ptr: Air.Inst.Index = if (is_direct) payload_slot: {
            // Issue the task/state access only once some direct yield has an emitted reader; a body
            // whose yields are all discarded reaches this branch zero times and emits no state
            // access material at all. The payload pointer itself is per yield. A null here after the
            // lazy emit is `payloadStatePointer` disagreeing with itself rather than a yield without
            // a value.
            if (direct_state_ptr == null) direct_state_ptr = try self.payloadStatePointer(task_arg);
            const payload_ptr = try TaskAbi.emitResumingPayloadPtr(
                self.writer,
                requirePresent(
                    direct_state_ptr,
                    "a direct yield read without the payload access: inst={d}",
                    .{@intFromEnum(inst)},
                ),
                yield_ptr_ty_ref,
            );
            try self.emitted_body.append(self.gpa, payload_ptr);
            break :payload_slot payload_ptr;
        } else frame_slot: {
            const field_ptr = try self.writer.appendStructFieldPtr(
                yield_ptr_ty_ref,
                self.frame_ptr_inst.toRef(),
                requirePresent(
                    self.tables.yield_frame.get(inst),
                    "a framed yield value without a slot: inst={d}",
                    .{@intFromEnum(inst)},
                ),
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :frame_slot field_ptr;
        };
        if (is_direct) {
            try self.serveDirectYieldReads(inst, yield_ty, storage_ptr, entry_root, readers.items);
            continue;
        }
        try self.serveGroupedYieldReads(inst, yield_ty, storage_ptr, entry_root, readers.items);
    }
}

/// Lay down one framed resume value's loads: one per group of readers, exactly like a spilled
/// register value. An unshared load names the read after the yield's continuation, which is why
/// its anchor kind is `continuation` rather than `def_reader`.
fn serveGroupedYieldReads(
    self: *BodyPrologue,
    inst: Air.Inst.Index,
    yield_ty: Type,
    slot_ptr: Air.Inst.Index,
    entry_root: u32,
    readers: []const Air.Inst.Index,
) FailureChannel.Error!void {
    const engine = self.slotLoads();
    // A reader the save reaches without another suspension still finds this drive's value in the
    // `.resuming` payload, so it takes the save's payload load instead of a slot load. The emitter
    // points it there when it lays the save down; a reader already emitted before that point cannot
    // be redirected, so only a reader laid down after the yield is eligible.
    const yield_node = self.emission_order.pos_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailureFmt("prologue-yield-node", "inst={d}", .{@intFromEnum(inst)}));
    var save_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer save_readers.deinit(self.gpa);
    var slot_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer slot_readers.deinit(self.gpa);
    for (readers) |reader| {
        const reader_node = self.emission_order.pos_of.get(reader) orelse
            return self.failures.refuse(FailureChannel.decodeAirFailureFmt("prologue-reader-node", "inst={d}", .{@intFromEnum(reader)}));
        if (reader_node > yield_node and self.graph.resumeSaveReachesReader(&self.emission_order.pos_of, inst, reader)) {
            try save_readers.append(self.gpa, reader);
        } else {
            try slot_readers.append(self.gpa, reader);
        }
    }
    if (save_readers.items.len != 0) {
        const entry = try self.tables.yield_save_readers.getOrPut(self.gpa, inst);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.appendSlice(self.gpa, save_readers.items);
    }
    // A framed yield always has a slot reader. The layout framed the value because some emitted
    // reader crosses a suspension (`SlotLayout.zInstResultStaysInSegment` asks `classifyCrossing`
    // with the yield's own path cut and its suspend bit masked), while this partition asks the
    // weaker `resumeSaveReachesReader` (`classifyFromStart`: no cut, the own bit counted), whose
    // witnesses are a superset -- every reader that made the layout choose the frame gear is not a
    // save reader here and lands in `slot_readers`. The two enumerations differ only by
    // `isEmittedRead`'s `br` target clause, which cannot name a yield's user: a `br` delivers into
    // a container, never into a yield. A new clause that can drop a yield's crossing reader would
    // break that, and the assert is where it would surface: a silent return would drop the
    // definition's `resume-value-load` line and under-report the frame gear.
    alwaysAssert(slot_readers.items.len != 0, "a framed resume value with no slot reader: inst={d} readers={d}", .{
        @intFromEnum(inst), readers.len,
    });
    // The grouping is the ordinary one: this dialect does not let a body mix `zcall` with `@yield`
    // (`rej-mix-yield-zcall`), so a cleanup clone never holds a resume reader.
    var groups = try engine.groupReaders(.{ .at = inst }, slot_readers.items, .continuation, entry_root);
    defer groups.deinit(self.gpa);
    var summary = try engine.installGroupedLoads(inst, yield_ty, slot_ptr, &groups, null);
    // `readers` names every reader of the yield; the readers served by the save's payload load cost
    // no slot load and are therefore absent from `loads`.
    summary.reader_count = @intCast(readers.len);
    log.debug("resume-value-load: def={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
        @intFromEnum(inst),
        @intFromEnum(summary.anchor),
        summary.kind.token(),
        summary.reader_count,
        summary.load_count,
    });
}

/// Lay down a directly placed resume value's reads: one load per group of readers, exactly like a
/// spilled register value. The storage is the `.resuming` payload the driver rewrites before every
/// dispatch, so a load may stand anywhere in the segment behind the resume; the grouping puts it at
/// the body's earliest reader, at a cycle container's preheader when the readers repeat inside one
/// drive, and at each reader when neither is provable.
///
/// A `@yield` that ends a loop body is the shape the preheader guard refuses: its container stands
/// before the yield, so the write point rejects it, and the loads stay per reader. That is not a missed
/// share: the payload is rewritten on every dispatch, so a load in front of the container would read
/// the previous dispatch's value.
///
/// `storage_ptr` is the payload pointer, issued once per body (`payloadStatePointer`) for the first
/// direct yield that has emitted readers, not a frame field: every direct value in the body reads
/// through the same state pointer.
///
/// The `resume-value-load` line reports which shape a definition took: `loads` against `readers`, one
/// line per definition that lays at least one load (an absent line is zero, like the placement
/// family). The two numbers are equal for the per-reader fallback and the gap is the sharing that
/// happened.
fn serveDirectYieldReads(
    self: *BodyPrologue,
    inst: Air.Inst.Index,
    yield_ty: Type,
    storage_ptr: Air.Inst.Index,
    entry_root: u32,
    readers: []Air.Inst.Index,
) FailureChannel.Error!void {
    const engine = self.slotLoads();
    var groups = try engine.groupReaders(.{ .at = inst }, readers, .def_reader, entry_root);
    defer groups.deinit(self.gpa);
    const summary = try engine.installGroupedLoads(inst, yield_ty, storage_ptr, &groups, null);
    log.debug("resume-value-load: def={d} anchor={d} anchor_kind={s} readers={d} loads={d}", .{
        @intFromEnum(inst),
        @intFromEnum(summary.anchor),
        summary.kind.token(),
        summary.reader_count,
        summary.load_count,
    });
}

/// A suspension whose value has no runtime bits: a `z_yield` with a zero-width resume type, or a
/// `z_call` with a zero-width result. There is nothing to park and nothing to read back, so every
/// reader names the type's one possible value on both sides of the suspend. The instruction
/// itself stays (a yield still parks, a call still drives its child); only its value stops being
/// storage.
///
/// A type with no runtime bits is named by its one possible value. `noreturn`'s is the
/// unreachable marker, which the emitter lowers as `unreachable`; an empty enum's is its `u0`
/// tag, which the accepted consumers above do not materialize (inline assembly rejects it in
/// Sema; see `serveReads`). A value with no reader at all needs neither: the call still drives,
/// the yield still parks.
pub fn serveZeroWidthReads(self: *BodyPrologue) FailureChannel.Error!void {
    const engine = self.slotLoads();
    const sets = [_]*const std.AutoHashMapUnmanaged(Air.Inst.Index, void){
        &self.tables.zero_width_calls,
        &self.tables.zero_width_yields,
    };
    for (sets) |set| {
        var site_it = set.keyIterator();
        while (site_it.next()) |inst| {
            const ty = AirView.of(self.sema).typeOfIndex(inst.*, &self.pt.zcu.intern_pool);
            try engine.serveReads(inst.*, ty, .{ .single = .z_inst });
        }
    }
}

/// Issue the task's resume-payload pointer, once, when some yield with an emitted reader reads its
/// value straight from the payload instead of going through a frame slot (the resume value save
/// fills that slot). A body whose yields all have zero readers never calls this helper, so it emits
/// no task/state access material at all.
fn payloadStatePointer(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
    const task_ty: Type = requirePresent(
        self.tables.task_ty,
        "a yield payload read without a task type",
        .{},
    );
    const access = try TaskAbi.emitStateAccess(
        self.pt,
        self.writer,
        task_ty,
        task_arg.toRef(),
    );
    try self.emitted_body.appendSlice(self.gpa, &access.insts());
    return access.state_ptr_inst;
}

/// Lay down the debug metadata the lowered body can prove a home for.
///
/// This phase is placement-blind: it reads the storage decisions above and never adds a load, a
/// slot or a store. A source `var` names its existing stack alloca or the frame field pointer the
/// prologue built; a source `const` names a constant, the storage behind its load, a spill slot a
/// real reader forced, or an emitted value in the same segment. A record without such a home is
/// dropped and counted, because naming a value the body cannot keep would reach the backend as a
/// dangling reference. The hidden quadruple's task/frame/result are exposed as three named locals
/// over values the prologue already laid down; `params` carries no debug record, and none of them
/// becomes a formal parameter.
pub fn emitDebugInfo(self: *BodyPrologue) FailureChannel.Error!void {
    try self.emitParamDebugRecords();
    for (self.emission_order.order.items) |inst| {
        switch (AirView.tagOf(self.sema, inst)) {
            .dbg_var_ptr => try self.homeVarRecord(inst),
            .dbg_var_val => try self.homeValueRecord(inst),
            else => {},
        }
    }
    // The hidden records go last because their group suffix depends on the source records this
    // pass kept: a user `z_task`/`z_frame`/`z_result` with a home forces the whole hidden group to
    // a suffixed name that no emitted debug record owns.
    try self.emitHiddenDebugRecords();
}

fn buildParamPtrRecord(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    field_ptr: Air.Inst.Index,
) FailureChannel.Error!?Air.Inst.Index {
    const name = self.paramSourceName(arg_inst) orelse {
        log.debug("debug-drop: func={d} inst={d} name=<unnamed> reason=no-name", .{
            @intFromEnum(self.func_index), @intFromEnum(arg_inst),
        });
        return null;
    };
    const name_nts = try self.sema.appendAirString(name);
    return try self.writer.appendInst(.{ .tag = .dbg_param_ptr, .data = .{ .pl_op = .{
        .payload = @intFromEnum(name_nts),
        .operand = field_ptr.toRef(),
    } } });
}

fn emitParamDebugRecords(self: *BodyPrologue) FailureChannel.Error!void {
    for (self.param_fact.entries) |entry| {
        const arg_inst = entry.arg_inst;
        switch (entry.passing_mode) {
            .none => abortCompilation("a single-valued parameter reached a debug record", .{}),
            .frame => {
                const field_ptr = self.tables.param_field_ptr.get(arg_inst) orelse {
                    log.debug("debug-drop: func={d} inst={d} name={s} reason=no-param-pointer", .{
                        @intFromEnum(self.func_index),                     @intFromEnum(arg_inst),
                        self.paramSourceName(arg_inst) orelse "<unnamed>",
                    });
                    continue;
                };
                const record = try self.buildParamPtrRecord(arg_inst, field_ptr) orelse continue;
                try self.emitted_body.append(self.gpa, record);
            },
            .stack => {
                const sites = self.tables.param_stack_loads.get(arg_inst) orelse {
                    log.debug("debug-drop: func={d} inst={d} name={s} reason=no-param-pointer", .{
                        @intFromEnum(self.func_index),                     @intFromEnum(arg_inst),
                        self.paramSourceName(arg_inst) orelse "<unnamed>",
                    });
                    continue;
                };
                if (sites.items.len == 0) {
                    log.debug("debug-drop: func={d} inst={d} name={s} reason=no-home", .{
                        @intFromEnum(self.func_index),                     @intFromEnum(arg_inst),
                        self.paramSourceName(arg_inst) orelse "<unnamed>",
                    });
                    continue;
                }
                const name = self.paramSourceName(arg_inst) orelse {
                    log.debug("debug-drop: func={d} inst={d} name=<unnamed> reason=no-name", .{
                        @intFromEnum(self.func_index), @intFromEnum(arg_inst),
                    });
                    continue;
                };
                const name_nts = try self.sema.appendAirString(name);
                // LLVM drops a formal parameter whose only `dbg.value` is outside the entry block,
                // so a stack parameter uses first-drive value records instead. Each record rides
                // its group's field load anchor splice: every first-drive path that reads the
                // parameter carries a location, and no resume path reaches this anchor where the
                // tuple pointer is null.
                for (sites.items) |site| {
                    const record = try self.writer.appendInst(.{ .tag = .dbg_var_val, .data = .{ .pl_op = .{
                        .payload = @intFromEnum(name_nts),
                        .operand = site.load.toRef(),
                    } } });
                    try self.loads_before.add(self.gpa, site.anchor, record);
                }
            },
        }
    }
}

fn emitHiddenDebugRecords(self: *BodyPrologue) FailureChannel.Error!void {
    // The three names are one group: whichever suffix makes all emitted members unique is used by
    // every member, so `info locals` never shows a half-suffixed triplet.
    const suffix = try self.hiddenDebugSuffix();
    try self.appendHiddenDebugRecord("z_task", suffix, self.param_insts.task.toRef());
    try self.appendHiddenDebugRecord("z_frame", suffix, self.frame_ptr_inst.toRef());
    if (self.result_ptr) |result_ptr| {
        try self.appendHiddenDebugRecord("z_result", suffix, result_ptr.ref);
    }
}

fn appendHiddenDebugRecord(
    self: *BodyPrologue,
    base: []const u8,
    suffix: []const u8,
    operand: Air.Inst.Ref,
) FailureChannel.Error!void {
    const debug_name = try self.hiddenDebugName(base, suffix);
    const name_nts = try self.sema.appendAirString(debug_name);
    const record = try self.writer.appendInst(.{ .tag = .dbg_var_val, .data = .{ .pl_op = .{
        .payload = @intFromEnum(name_nts),
        .operand = operand,
    } } });
    try self.emitted_body.append(self.gpa, record);
}

/// Pick the smallest common suffix whose participating names are all absent from the source
/// records this pass kept. `z_result` participates only when the function has a runtime result
/// slot; a user `z_result` in a void zfn therefore cannot force a suffix on the other two names.
fn hiddenDebugSuffix(self: *BodyPrologue) FailureChannel.Error![]const u8 {
    const bases = [_][]const u8{ "z_task", "z_frame", "z_result" };
    const count: usize = if (self.result_ptr == null) 2 else 3;
    var suffix: []const u8 = "";
    while (true) {
        var taken = false;
        for (bases[0..count]) |base| {
            if (try self.hiddenNameExists(base, suffix)) {
                taken = true;
                break;
            }
        }
        if (!taken) return suffix;
        suffix = try std.fmt.allocPrint(self.gpa, "{s}_", .{suffix});
    }
}

fn hiddenDebugName(self: *BodyPrologue, base: []const u8, suffix: []const u8) FailureChannel.Error![]const u8 {
    if (suffix.len == 0) return base;
    return std.fmt.allocPrint(self.gpa, "{s}{s}", .{ base, suffix });
}

fn hiddenNameExists(self: *BodyPrologue, base: []const u8, suffix: []const u8) FailureChannel.Error!bool {
    if (suffix.len == 0) return self.debugNameExists(base);
    const candidate = try std.fmt.allocPrint(self.gpa, "{s}{s}", .{ base, suffix });
    return self.debugNameExists(candidate);
}

/// The collision set is the emitted source records, not every source name: a local whose home was
/// dropped has no DWARF record, and an inline argument is deliberately never emitted.
fn debugNameExists(self: *BodyPrologue, name: []const u8) bool {
    for (self.emitted_body.items) |inst| {
        switch (AirView.tagOf(self.sema, inst)) {
            .dbg_var_ptr, .dbg_var_val, .dbg_param_ptr => {
                if (std.mem.eql(u8, self.debugRecordName(inst), name)) return true;
            },
            else => {},
        }
    }
    // A stack parameter's formal record is registered in a splice list rather than appended to
    // `emitted_body`, but it still owns its source name for the hidden-group collision rule.
    for (self.param_fact.entries) |entry| {
        const has_home = switch (entry.passing_mode) {
            .none => false,
            .frame => self.tables.param_field_ptr.contains(entry.arg_inst),
            .stack => self.tables.param_stack_loads.contains(entry.arg_inst),
        };
        if (!has_home) continue;
        const source_name = self.paramSourceName(entry.arg_inst) orelse continue;
        if (std.mem.eql(u8, source_name, name)) return true;
    }
    return false;
}

fn homeVarRecord(self: *BodyPrologue, inst: Air.Inst.Index) FailureChannel.Error!void {
    if (try self.dropCleanupRecord(inst)) return;
    const operand = InstView.dataAs(self.sema, inst, .pl_op).operand.toIndexAllowNone() orelse {
        try self.dropDebugRecord(inst, "no-home");
        return;
    };
    if (self.isProloguePointer(operand)) {
        try self.hoistDebugRecord(inst);
        return;
    }
    if (!self.homeDominates(operand, inst)) {
        try self.dropDebugRecord(inst, "cross-suspend");
        return;
    }
}

fn homeValueRecord(self: *BodyPrologue, inst: Air.Inst.Index) FailureChannel.Error!void {
    if (try self.dropCleanupRecord(inst)) return;
    const pl_op = InstView.dataAs(self.sema, inst, .pl_op);
    // A value the frontend already folded is a constant; `dbg.value` can name it without storage,
    // and it is valid on every drive, so the record belongs in the prologue.
    if ((try AirView.of(self.sema).value(pl_op.operand, self.pt)) != null) {
        try self.hoistDebugRecord(inst);
        return;
    }
    const operand = pl_op.operand.toIndexAllowNone() orelse {
        try self.dropDebugRecord(inst, "no-home");
        return;
    };
    const operand_tag = AirView.tagOf(self.sema, operand);
    // A load has a stable address behind it. The const is immutable, so naming that storage is
    // equivalent to naming the loaded value, and the storage outlives the load.
    if (operand_tag == .load) {
        const ptr = InstView.dataAs(self.sema, operand, .ty_op).operand;
        // A pointer that is an instruction must dominate the record; an interned pointer names
        // stable storage (a global or a constant address) and needs no position.
        if (ptr.toIndexAllowNone()) |ptr_inst| {
            if (!self.homeDominates(ptr_inst, inst)) {
                try self.dropDebugRecord(inst, "cross-suspend");
                return;
            }
        }
        try self.retagValueRecord(inst, ptr);
        if (ptr.toIndexAllowNone()) |ptr_inst| {
            if (self.isProloguePointer(ptr_inst)) try self.hoistDebugRecord(inst);
        }
        return;
    }
    if (self.tables.spill_slot_ptr.get(operand)) |slot_ptr| {
        try self.retagValueRecord(inst, slot_ptr.toRef());
        try self.hoistDebugRecord(inst);
        return;
    }
    if (self.isHiddenParam(operand)) {
        try self.hoistDebugRecord(inst);
        return;
    }
    if (!self.isEmittedValue(operand)) {
        try self.dropDebugRecord(inst, "no-home");
        return;
    }
    if (!self.anchorDominates(operand, inst)) {
        try self.dropDebugRecord(inst, "cross-suspend");
        return;
    }
}

fn retagValueRecord(self: *BodyPrologue, inst: Air.Inst.Index, ptr: Air.Inst.Ref) FailureChannel.Error!void {
    const pl_op = InstView.dataAs(self.sema, inst, .pl_op);
    InstWriter.setTag(self.sema, inst, .dbg_var_ptr);
    InstWriter.setData(self.sema, inst, .pl_op, .{ .payload = pl_op.payload, .operand = ptr });
}

/// Whether a body is a cleanup body or nested inside one. A copy of a defer's debug record in a
/// cleanup clone names the same source variable as the normal path; the normal path is the
/// authoritative record, so the clone is dropped. The test walks the owner chain so a record in a
/// loop or block inside the cleanup is recognized too.
fn bodyInCleanup(self: *BodyPrologue, body_id: u32) bool {
    var body = body_id;
    while (true) {
        if (self.emission_order.bodyKind(body) == .cleanup_body) return true;
        body = self.emission_order.parentBody(body) orelse return false;
    }
}

fn dropCleanupRecord(self: *BodyPrologue, inst: Air.Inst.Index) FailureChannel.Error!bool {
    if (!self.bodyInCleanup(self.emission_order.bodyOfInst(inst))) return false;
    try self.dropDebugRecord(inst, "cleanup-clone");
    return true;
}

fn dropDebugRecord(self: *BodyPrologue, inst: Air.Inst.Index, reason: []const u8) FailureChannel.Error!void {
    try self.tables.debug_dropped.put(self.gpa, inst, {});
    log.debug("debug-drop: func={d} inst={d} name={s} reason={s}", .{
        @intFromEnum(self.func_index), @intFromEnum(inst), self.debugRecordName(inst), reason,
    });
}

fn isProloguePointer(self: *BodyPrologue, operand: Air.Inst.Index) bool {
    if (self.emission_order.pos_of.contains(operand)) return false;
    return std.mem.indexOfScalar(Air.Inst.Index, self.emitted_body.items, operand) != null;
}

/// Move a record whose home is function-level prologue material to the prologue. The address is
/// valid on every drive, and a declaration left at the source position would cover only the
/// segment that first ran it: a resume enters through the dispatch at a continuation, so gdb would
/// lose a frame-slot local right after the first `@yield`. The record remains the same AIR
/// instruction; the emitter skips it where it stood and the prologue copy keeps its position.
fn hoistDebugRecord(self: *BodyPrologue, inst: Air.Inst.Index) FailureChannel.Error!void {
    try self.tables.debug_dropped.put(self.gpa, inst, {});
    try self.emitted_body.append(self.gpa, inst);
}

fn homeDominates(self: *BodyPrologue, operand: Air.Inst.Index, record: Air.Inst.Index) bool {
    if (self.emission_order.pos_of.contains(operand)) return self.anchorDominates(operand, record);
    // Material this phase's predecessors appended (a frame field pointer, a spill slot pointer)
    // is laid down before the body walk, so it dominates every body member by construction.
    if (std.mem.indexOfScalar(Air.Inst.Index, self.emitted_body.items, operand) != null) return true;
    // A stack parameter's field pointer lives in a splice list at the reader anchor, so its
    // dominance is the anchor's domination of the record.
    if (self.loads_before.anchorOf(operand)) |anchor| return self.anchorDominates(anchor, record);
    return false;
}

fn anchorDominates(self: *BodyPrologue, anchor: Air.Inst.Index, record: Air.Inst.Index) bool {
    return self.graph.anchorReachesInSegment(&self.emission_order.pos_of, anchor, record);
}

fn isEmittedValue(self: *BodyPrologue, inst: Air.Inst.Index) bool {
    const tag = AirView.tagOf(self.sema, inst);
    if (tag == .arg) return self.isHiddenParam(inst);
    if (tag == .alloc) return self.layout.alloc_stack.contains(inst);
    if (!self.emission_order.pos_of.contains(inst)) return false;
    if (tag == .load) return !self.tables.alloc_forwarded_loads.contains(inst);
    return TagSets.isRegisterValue(tag);
}

fn isHiddenParam(self: *BodyPrologue, inst: Air.Inst.Index) bool {
    return inst == self.param_insts.task or inst == self.param_insts.frame or inst == self.param_insts.result or inst == self.param_insts.params;
}

fn debugRecordName(self: *BodyPrologue, inst: Air.Inst.Index) []const u8 {
    const pl_op = InstView.dataAs(self.sema, inst, .pl_op);
    const name: Air.NullTerminatedString = @enumFromInt(pl_op.payload);
    return name.toSlice(AirView.of(self.sema));
}

fn paramSourceName(self: *BodyPrologue, arg_inst: Air.Inst.Index) ?[]const u8 {
    const zcu = self.pt.zcu;
    const func = zcu.funcInfo(self.func_index);
    const func_zir = func.zir_body_inst.resolveFull(&zcu.intern_pool) orelse return null;
    const file = zcu.fileByIndex(func_zir.file);
    const zir = &(file.zir orelse return null);
    const param_index = InstView.dataAs(self.sema, arg_inst, .arg).zir_param_index;
    const param_body = zir.getParamBody(func_zir.inst);
    if (param_index >= param_body.len) return null;
    const name = zir.getParamName(param_body[param_index]) orelse return null;
    return zir.nullTerminatedString(name);
}
