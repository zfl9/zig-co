//! Pointer derivation and use-role flow in the lowering pass.
//!
//! One closure answers where a tracked pointer root may live: the root is either a source `.alloc`
//! local or the function's merged `ret_ptr` placeholder, projections and carriers
//! propagate through `State`, and every use is classified once by `UseRole`. The flow merges states,
//! records the rules that fired and hands callers a placement plus the ordered events for their own
//! logging. `Storage.promoteAllocs` consumes the `.alloc` root and `Storage.decideRetLocation`
//! consumes the `.ret_ptr` root; the projection, observation, carrier and escape vocabulary lives here once.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BlockParams = @import("./BlockParams.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;

/// Why a local is promoted into the coroutine frame. The reason travels with the decision so the
/// counts can say which rule costs what: a rule that blocks nothing is free, and a rule that
/// blocks most locals is the one whose necessity is worth proving.
const PromotionReason = enum {
    /// A suspension runs between the storage the local establishes and an access to it, so the
    /// frame is the only storage that outlives the access. The question is asked of the emitted
    /// control-flow graph, which sees both shapes: a suspension in emission order between the
    /// two, and one the loop brings around to execute between two executions of the same access.
    crosses_suspend,
    /// The address reaches a holder the closure cannot follow: an ordinary call or `zcall` argument,
    /// a return, a store into memory the analysis does not model, an opaque assembly block, an
    /// atomic operation, or an integer operation that loses provenance. The storage has to be
    /// where the holder looks, wherever the address went. A drive argument is not in this set: it
    /// is checked against the drive's own segment, and a later-segment use is UB under spec 6.7.
    address_escape,
};

/// Where a local's storage lives, with the reason a frame placement carries. The union makes the
/// two invalid shapes -- stack with a reason, frame without one -- unrepresentable.
const Placement = union(enum) {
    stack,
    frame: PromotionReason,
};

/// The shape a tracked value carries. An address is a pointer the analysis can still name; a
/// carrier holds an address inside a by-value aggregate, optional, union or slice. The carrier is
/// deliberately one bit wide: a field mask buys precision only for aggregates that carry several
/// pointers, while a false positive costs frame bytes and a false negative would be a missed
/// access.
const State = enum {
    address,
    carrier,
    /// A local memory cell holding an address. The slice and pointer materializations Sema emits
    /// store a derived pointer into a temporary local before reading it back; following the cell
    /// keeps that load a derivation instead of turning the store into an escape.
    cell_address,
    /// The same, for a cell holding a by-value carrier.
    cell_carrier,
};

/// What one use does with a tracked address. Exactly one member holds per use, because that is
/// the fact the decision reads: the flow asks the segment question for the four read roles,
/// records an escape, and follows a derivation. Modelling it as a union rather than as a set of
/// flags makes the impossible combinations -- a use that both escapes and observes, a store that
/// both derives and is silent -- unrepresentable, and gives the tag table one answer per tag
/// instead of a row of booleans to read.
const UseRole = union(enum) {
    /// The emitter lays no instruction down for the record (a dropped debug annotation), so no
    /// emitted instruction reads the local's value. Nothing can cross here and the placement
    /// rule has nothing to ask.
    silent,
    /// The use reads or writes the storage the address names, so it has to hit the storage the
    /// declaring segment produced. The pointer predicates (`*?T`/`*E!T` => bool) are members:
    /// their operand is a pointer and the backend loads through it, which makes them an access
    /// exactly like `load`, not an observation of the value form.
    access,
    /// The use lends the address for one synchronous step and keeps no copy afterwards, so a
    /// read through the holder cannot outlive that step: the `@spawn`/`@resume`/`@cancel` user
    /// operands today, and any later primitive with the same contract (spec 6.7 item 8). Only
    /// the borrow site is asked the segment question, which is why a same-segment argument keeps
    /// its stack home instead of escaping like an ordinary call argument.
    borrow,
    /// The address is read as a value -- compared, tested, prefetched -- and no storage it names
    /// is touched. The width is zero, but the *bits* are the local's identity, so the value has
    /// to be the same one the declaring segment produced: a pointer compare in a later segment
    /// reads the stack slot the first segment left behind. The crossing therefore needs a frame
    /// home exactly like an access does.
    observe,
    /// The use reads a field of a carrier value that is not the address: a slice's length, a
    /// union's tag. The carrier travels inside the aggregate, so the read names the local's value
    /// and has to find the one the declaring segment produced -- but it reads neither the address
    /// bits nor any storage behind them, which is the fact that keeps it apart from `observe` and
    /// `access`. It answers the segment question for the same reason either of them does.
    carrier_field,
    /// The use hands the address to a holder the closure cannot follow: a call argument, a
    /// return, an opaque assembly block, an atomic operation, a switch operand this pass does not
    /// model, a try pointer left in place. A read through the holder can happen in any later
    /// segment, so the storage has to be where the holder looks, wherever the address went.
    escape,
    /// The result still carries the address (or a cell of it), so the flow keeps following it
    /// with this state.
    derive: Derive,

    const Derive = struct {
        state: State,
        /// The instruction that receives `state`; a store into a tracked memory cell derives the
        /// cell, not the store instruction.
        target: ?Air.Inst.Index = null,
    };
};

/// A pointer derived from a tracked value. A cell address stays a cell address: loading through
/// it reads the cell's contents, so collapsing it to `address` would lose the load edge.
fn derivedPointer(state: State) State {
    return switch (state) {
        .address => .address,
        .carrier => .address,
        .cell_address, .cell_carrier => state,
    };
}

/// Whether the state names a local memory cell rather than an address or carrier value. Every
/// consumer that treats a cell opaquely asks this predicate; the cell's contents are a separate
/// question (`cellContent`), and the two cell payloads differ only there.
fn isCellState(state: State) bool {
    return switch (state) {
        .cell_address, .cell_carrier => true,
        .address, .carrier => false,
    };
}

/// The contents state a cell receives when `state` is stored into it. A pointer to a cell is not
/// the cell's contents, so that shape is left to escape rather than propagated as another level.
fn cellContent(state: State) ?State {
    return switch (state) {
        .address => .cell_address,
        .carrier => .cell_carrier,
        .cell_address, .cell_carrier => null,
    };
}

/// Join two states a value can carry on different control-flow paths. The lattice is deliberately
/// shallow: a cell state joined with anything else is a conflict, because the value may or may
/// not be the cell of the tracked address and guessing either way would lose the cell edge; a
/// bare address joined with a carrier is the carrier, whose uses fail closed on a load and keep
/// the address tracked otherwise. `null` is a conflict, and the caller turns it into
/// `address_escape`.
fn joinState(a: State, b: State) ?State {
    if (a == b) return a;
    return switch (a) {
        .address => switch (b) {
            .carrier => .carrier,
            .address, .cell_address, .cell_carrier => null,
        },
        .carrier => switch (b) {
            .address => .carrier,
            .carrier, .cell_address, .cell_carrier => null,
        },
        .cell_address, .cell_carrier => null,
    };
}

/// The verdict a tag's use takes with no knowledge of the tracked value's `State`. `null` means
/// the verdict depends on that state, and `Flow.classify`'s per-tag table answers it; every other
/// answer is complete here. The table is the whole classification contract in one place, so a
/// tag is taught its role exactly once.
///
/// The call family is `escape` here because a table that sees only the tag has no site to read,
/// and the fail-closed answer is the safe one: an ordinary call hands the address to a holder the
/// closure cannot follow. The one call that is not an escape -- a `@spawn`'s first drive, which
/// borrows its arguments for that synchronous drive -- is decided by `Flow.classify` from
/// `EmissionOrder.SpawnFirstCalls` *before* this table is consulted, because the fact that makes it
/// a borrow is the site, not the spelling.
///
/// The value forms of the pointer predicates (`is_null`, `is_non_null`, `is_err`, `is_non_err`)
/// take the tag in a register and are `observe`; their pointer forms belong to `access`, as above.
///
/// A tag this table has not been taught falls through to `escape`. The arm returning `null` and
/// `Flow.classify`'s arms are two halves of one table; role coverage reconciles them so a missing
/// detail arm is red before it can become an ICE. The two halves are one argument, not two
/// independent tables: a tag whose verdict depends on the tracked state belongs to both in the same
/// change, and `role-coverage` must be red before the tag is added and green after. A new
/// `Flow.classify` arm needs a same-segment pin and a cross-segment pin: an arm that reads the wrong
/// operand can invert the direction while both the corpus and the reason counts stay green.
fn useRole(tag: Air.Inst.Tag) ?UseRole {
    return switch (tag) {
        // Pointer predicates: the operand is a pointer, and the tag is read through it.
        .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,

        // Drive primitives: the address is borrowed for the synchronous execution of this
        // drive and no later segment (spec 6.7 item 8).
        .z_spawn, .z_resume, .z_cancel => .borrow,

        // The address is observed as a value: a compare, a pointer predicate in its register
        // form, a cache hint. The storage the address names is not touched, but the bits are
        // read, so a later-segment observation has to find the same one the declaring segment
        // produced. The `_optimized` spellings are separate AIR tags (`Air.Inst.Tag.fromCmpOp`
        // picks one from the float mode, whatever the operand type), so they belong here beside
        // the strict ones.
        .is_null,
        .is_non_null,
        .is_err,
        .is_non_err,
        .cmp_eq,
        .cmp_neq,
        .cmp_lt,
        .cmp_lte,
        .cmp_gt,
        .cmp_gte,
        .cmp_eq_optimized,
        .cmp_neq_optimized,
        .cmp_lt_optimized,
        .cmp_lte_optimized,
        .cmp_gt_optimized,
        .cmp_gte_optimized,
        .cmp_vector,
        .cmp_vector_optimized,
        .prefetch,
        => .observe,

        // A field of the carrier that is not the address itself. `slice_len` reads the length and
        // `get_union_tag` the tag out of the aggregate that carries the address, so neither the
        // bits nor any storage behind them is read -- the reason this is not `observe`. The value
        // still has to be the declaring segment's, so the segment question applies all the same.
        .get_union_tag,
        .slice_len,
        => .carrier_field,

        // Debug records are metadata: they may keep a name and an address in the emitted body, but
        // they neither observe nor write the local's bytes, so no read of the local survives.
        .dbg_var_ptr,
        .dbg_var_val,
        .dbg_arg_inline,
        .dbg_param_ptr,
        => .silent,

        // The verdict depends on the tracked state, so the per-tag table below answers it: a cell
        // read derives the cell's contents, a cell store derives the cell, a payload-pointer
        // setter writes the tag and derives, and a byte copy or a published address escapes. The
        // call family is listed here for its own reason -- see the doc comment.
        //
        // The atomic family is here for the same reason: its pointer operand is a synchronous
        // access to the storage the address names, while an address in the value/expected/new
        // position is written into memory. A plain switch is here for its operand's state: an
        // integer key derived from the address is an observation, a union value's tag read is a
        // sibling-field read. The loop-switch spellings stay in the escape arm below: their
        // operand feeds a synthetic block parameter this closure does not model as a derive target.
        .br,
        .load,
        .ptr_elem_val,
        .slice_elem_val,
        .store,
        .store_safe,
        .memset,
        .memset_safe,
        .memcpy,
        .memmove,
        .vector_store_elem,
        .set_union_tag,
        .ptr_add,
        .ptr_sub,
        .ptr_elem_ptr,
        .slice_elem_ptr,
        .slice,
        .struct_field_ptr,
        .struct_field_val,
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        .field_parent_ptr,
        .optional_payload_ptr,
        .unwrap_errunion_payload_ptr,
        .unwrap_errunion_err_ptr,
        .optional_payload_ptr_set,
        .errunion_payload_ptr_set,
        .optional_payload,
        .unwrap_errunion_payload,
        .unwrap_errunion_err,
        .ptr_slice_ptr_ptr,
        .ptr_slice_len_ptr,
        .slice_ptr,
        .wrap_optional,
        .wrap_errunion_payload,
        .wrap_errunion_err,
        .array_to_slice,
        .bitcast,
        .addrspace_cast,
        .aggregate_init,
        .union_init,
        .array_elem_val,
        .select,
        .atomic_load,
        .atomic_store_unordered,
        .atomic_store_monotonic,
        .atomic_store_release,
        .atomic_store_seq_cst,
        .atomic_rmw,
        .cmpxchg_weak,
        .cmpxchg_strong,
        .switch_br,
        => null,

        // Holders the closure cannot follow: a call (whose one borrow-shaped site `Flow.classify`
        // answers before this table is read), a return, an opaque asm block, the loop-switch
        // family (its operand is delivered through a slot the closure does not prove drive-local),
        // and a try pointer lowering left in place. A reader with no site information -- the
        // post-emission assertion -- therefore reads the family's fail-closed answer straight out
        // of this table, without a second predicate.
        .call,
        .call_always_tail,
        .call_never_tail,
        .call_never_inline,
        .z_call,
        .ret,
        .ret_safe,
        .ret_load,
        .assembly,
        .switch_dispatch,
        .loop_switch_br,
        .try_ptr,
        .try_ptr_cold,
        => .escape,

        // A tag this table has not been taught: fail closed.
        else => .escape,
    };
}

/// Whether a tag's use escapes the closure when there is no site to read. The post-emission
/// assertion asks exactly this: the expansion has already replaced every spawn first drive, so a
/// call left in the emitted body is an ordinary one, and the table's own answer is the whole
/// verdict. A tag whose verdict needs the tracked state answers `null` here and is not an escape.
pub fn escapesByTagAlone(tag: Air.Inst.Tag) bool {
    const role = useRole(tag) orelse return false;
    return role == .escape;
}

/// The two pointer roots the closure understands. An `.alloc` root is storage established at an
/// allocation instruction; a `.ret_ptr` root is the function's merged return-result placeholder
/// for the `.ret_ptr`/`.ret_load` mechanism.
const RootKind = enum {
    alloc,
    ret_ptr,
};

/// The ordered events one flow records for its caller to log. The closure itself is silent: the
/// owner of the root knows which event names and fields describe its decision.
const Event = union(enum) {
    state_join: struct {
        inst: Air.Inst.Index,
        existing: State,
        incoming: State,
    },
    escape: struct {
        inst: Air.Inst.Index,
        use_inst: Air.Inst.Index,
        tag: Air.Inst.Tag,
        state: State,
    },
};

/// The flow's answer: where the tracked storage lives, which rules fired and the ordered events a
/// caller may report. `events` is owned by the result after `analyze`.
const Result = struct {
    placement: Placement,
    /// The instruction whose segment the alloc root's uses are compared against: the allocation
    /// itself, or the initializing store that establishes the local's live range.
    anchor: Air.Inst.Index,
    fired_reasons: std.EnumSet(PromotionReason),
    events: std.ArrayListUnmanaged(Event) = .empty,

    pub fn deinit(self: *Result, gpa: std.mem.Allocator) void {
        self.events.deinit(gpa);
    }
};

/// Inputs shared by `Flow.init` and `analyze`: the read-only views of the plan and the sweep, the
/// root kind and the root instruction set. An `.alloc` root has exactly one instruction; the
/// `ret_ptr` root may name several placeholders merged into the function's one shared result slot.
const FlowInput = struct {
    sema: *Sema,
    body_tree: *const BodyTree,
    block_params: ?*const BlockParams,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    spawn_first_calls: *const EmissionOrder.SpawnFirstCalls,
    walker: *ReadOnlyWalker,
    root_kind: RootKind,
    roots: []const Air.Inst.Index,
};

/// Pick the instruction an `.alloc` root's segment question starts from. An allocation whose
/// storage is only written after a suspend has no observable use before that write: the entry-zone
/// alloca is reissued on every drive, so the initializing store can establish the local's live
/// range instead of the allocation. The substitution is admitted only when the earliest laid-down
/// non-silent use is a direct store to the allocation and that store dominates every other
/// non-silent use; any other shape keeps the allocation as the anchor, so the analysis stays
/// fail-closed across branches, loops and multiple initialization paths.
///
/// The anchor replaces only the segment query's definition point; the AIR `.alloc` instruction
/// itself still has to dominate the store on resumed drives. `Storage.allocEmission` therefore
/// lays the definition down in the prologue entry zone, before the pc dispatch, rather than at
/// its original body member position a continuation can skip.
fn allocEstablishmentAnchor(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    alloc: Air.Inst.Index,
) Air.Inst.Index {
    var earliest: ?Air.Inst.Index = null;
    var earliest_pos: u32 = EmissionOrder.no_node;
    var users = emission_order.users.cursor(alloc);
    while (users.next()) |user| {
        if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
        const pos = emission_order.pos_of.get(user) orelse abortCompilation(
            "an alloc user reported by the users index is outside the emission order: alloc_inst={d} user={d}",
            .{ @intFromEnum(alloc), @intFromEnum(user) },
        );
        if (earliest == null or pos < earliest_pos) {
            earliest = user;
            earliest_pos = pos;
        }
    }
    const store = earliest orelse return alloc;
    const tag = AirView.tagOf(sema, store);
    if (tag != .store and tag != .store_safe) return alloc;
    const bin = InstView.dataAs(sema, store, .bin_op);
    const target = bin.lhs.toIndexAllowNone() orelse return alloc;
    if (target != alloc) return alloc;
    users = emission_order.users.cursor(alloc);
    while (users.next()) |user| {
        if (user == store) continue;
        if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
        const pos = emission_order.pos_of.get(user) orelse abortCompilation(
            "an alloc user reported by the users index is outside the emission order: alloc_inst={d} user={d}",
            .{ @intFromEnum(alloc), @intFromEnum(user) },
        );
        if (pos <= earliest_pos) return alloc;
        if (!emission_order.anchorDominatesReader(body_tree, store, user)) return alloc;
    }
    return store;
}

/// Walk the address derivations of one root set and decide whether every storage access stays in
/// the root's segment. The closure is a worklist over the reverse-edge index; a value is queued
/// when it first becomes tracked, and a use is classified against the tracked operand that reached
/// it. The spawn first-call set comes from the emission order and is shared by every root's flow.
/// Unknown shapes and every role the table cannot name fall back to `escape`: this analysis can
/// only cost frame bytes, never leave a stack address a later segment can read.
const Flow = struct {
    sema: *Sema,
    body_tree: *const BodyTree,
    block_params: ?*const BlockParams = null,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    spawn_first_calls: *const EmissionOrder.SpawnFirstCalls,
    walker: *ReadOnlyWalker,
    root_kind: RootKind,
    roots: []const Air.Inst.Index,
    anchor: Air.Inst.Index,
    states: std.AutoHashMapUnmanaged(Air.Inst.Index, State) = .empty,
    worklist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    fired_reasons: std.EnumSet(PromotionReason) = .initEmpty(),
    events: std.ArrayListUnmanaged(Event) = .empty,

    fn init(input: FlowInput) Zcu.SemaError!Flow {
        var flow: Flow = .{
            .sema = input.sema,
            .body_tree = input.body_tree,
            .block_params = input.block_params,
            .emission_order = input.emission_order,
            .graph = input.graph,
            .spawn_first_calls = input.spawn_first_calls,
            .walker = input.walker,
            .root_kind = input.root_kind,
            .roots = input.roots,
            .anchor = undefined,
        };
        errdefer flow.deinit();
        if (input.roots.len == 0) abortCompilation("pointer flow started without a root", .{});
        flow.anchor = input.roots[0];
        if (input.root_kind == .alloc) {
            if (input.roots.len != 1) abortCompilation("alloc flow started with {d} roots", .{input.roots.len});
            flow.anchor = allocEstablishmentAnchor(input.sema, input.body_tree, input.emission_order, input.roots[0]);
        }
        for (input.roots) |root| {
            if (!input.emission_order.pos_of.contains(root)) {
                abortCompilation("pointer flow root is outside the emission order: inst={d}", .{@intFromEnum(root)});
            }
            try flow.states.put(input.sema.gpa, root, .address);
            try flow.worklist.append(input.sema.gpa, root);
        }
        return flow;
    }

    fn deinit(self: *Flow) void {
        self.states.deinit(self.sema.gpa);
        self.worklist.deinit(self.sema.gpa);
        self.collected.deinit(self.sema.gpa);
        self.events.deinit(self.sema.gpa);
    }

    fn primaryRoot(self: *const Flow) Air.Inst.Index {
        return self.roots[0];
    }

    /// Record one rule hit. The primary reason is chosen by severity in `decide`: an escape
    /// outranks a crossing, which outranks a delivery cell, because a holder that can read the
    /// address later is the strongest statement about why the storage has to outlive the drive.
    fn note(self: *Flow, reason: PromotionReason) void {
        self.fired_reasons.insert(reason);
    }

    /// Note the `crosses_suspend` verdict for one use. An `.alloc` root is established where its
    /// storage becomes live: the initializing store when the allocation has no earlier non-silent
    /// use and that store dominates the rest, otherwise the allocation itself. A use crosses when
    /// the graph separates it from that establishment, and an establishment that runs again gives
    /// fresh storage, which is why the query starts there and cuts every path that comes back
    /// through it. A `.ret_ptr` root instead asks whether the use itself can still reach a
    /// suspension: only a terminal-segment use can be redirected straight to the per-drive hidden
    /// result pointer.
    fn noteCrossesSuspend(self: *Flow, user: Air.Inst.Index) void {
        // Every caller hands in an instruction the recording laid down: the order list itself, or a
        // reader the users index reported (that index only holds laid-down users). A miss means the
        // body collection and the recording disagree, which is an internal invariant break, not a shape
        // whose storage should be promoted.
        if (!self.emission_order.pos_of.contains(user)) {
            abortCompilation("pointer flow saw a use outside the emission order: inst={d}", .{
                @intFromEnum(user),
            });
        }
        switch (self.root_kind) {
            // An `.alloc` root is established at its allocation or at the initializing store that
            // anchors its live range; a use crosses when a suspension separates it from there.
            .alloc => {
                if (self.graph.liveAcrossSuspend(&self.emission_order.pos_of, .alloc, self.anchor, user))
                    self.note(.crosses_suspend);
            },
            // The merged `ret_ptr` placeholder stands for the caller's hidden result location,
            // which the prologue writes fresh on every drive. A direct use is safe only when no
            // suspension can follow it; an earlier derivation or access that can reach a suspension
            // would have to be parked, so it needs the callee's own frame result slot and terminal
            // copy.
            .ret_ptr => {
                if (self.graph.reachesSuspendFrom(&self.emission_order.pos_of, user))
                    self.note(.crosses_suspend);
            },
        }
    }

    fn merge(self: *Flow, result: Air.Inst.Index, state: State) Zcu.SemaError!void {
        if (self.states.get(result)) |existing| {
            const joined = joinState(existing, state) orelse {
                // The paths disagree in a way the lattice cannot represent, so the value may be read
                // as either shape and the local has to be where every holder looks. The placement
                // reason stays `address_escape` (the log schema's closed vocabulary); this event
                // names the states that disagreed, so a real publication and a join that fell back
                // are distinguishable in the transcript.
                try self.events.append(self.sema.gpa, .{ .state_join = .{
                    .inst = result,
                    .existing = existing,
                    .incoming = state,
                } });
                self.note(.address_escape);
                return;
            };
            if (joined == existing) return;
            try self.states.put(self.sema.gpa, result, joined);
            // A refinement changes what the users see, so replay them. The lattice is finite and the
            // only refinement is `address` -> `carrier`, so this happens at most once per value.
            try self.worklist.append(self.sema.gpa, result);
            return;
        }
        try self.states.put(self.sema.gpa, result, state);
        try self.worklist.append(self.sema.gpa, result);
    }

    fn trackedOperandState(self: *Flow, user: Air.Inst.Index) Zcu.SemaError!?State {
        self.collected.clearRetainingCapacity();
        const outcome = try Operands.walk(self.walker, user, .{ .collect = &self.collected });
        // `buildUsersIndex` refuses the whole body when this walk cannot read an instruction, so a
        // reader the index reported cannot fail here. Degrading to a bare address would claim the
        // local's isolation is unproven in a direction the analysis cannot justify; the invariant
        // break is loud instead.
        if (!outcome.ok) {
            abortCompilation("operand walk refused a reader the users index reported: tag={s}", .{
                @tagName(AirView.tagOf(self.sema, user)),
            });
        }
        var found: ?State = null;
        for (self.collected.items) |operand| {
            const state = self.states.get(operand) orelse continue;
            const existing = found orelse {
                found = state;
                continue;
            };
            // Two aggregands carrying different shapes are a conflict; the caller turns `null` into
            // `escape`, the same answer `merge` gives to the same disagreement.
            found = joinState(existing, state) orelse return null;
        }
        return found;
    }

    /// Read the state recorded for a tracked value. Every worklist entry is put there by `init` or
    /// `merge` after its state was recorded, so a miss means this analysis lost its own table. A
    /// fallback answering "neither accesses nor escapes" would leave an unrecorded address read on
    /// the stack, which a resume reads as the previous segment's storage, so the invariant break is
    /// loud instead.
    fn trackedState(self: *Flow, tracked: Air.Inst.Index, user: Air.Inst.Index) State {
        return self.states.get(tracked) orelse abortCompilation(
            "pointer flow lost the state of a tracked use: inst={d} use_inst={d}",
            .{ @intFromEnum(tracked), @intFromEnum(user) },
        );
    }

    fn refIs(ref: Air.Inst.Ref, inst: Air.Inst.Index) bool {
        const index = ref.toIndexAllowNone() orelse return false;
        return index == inst;
    }

    /// Classify one use of a tracked address. The first-drive set answers the call family, because
    /// the fact that makes a spawn's own call a borrow is the site and not the spelling; every
    /// other tag is answered by `useRole`, which leaves `null` exactly for the tags whose verdict
    /// depends on the tracked state. That per-tag table owns the state, the target operand and the
    /// state-specific escapes; a tag `useRole` returned non-null for never reaches it.
    ///
    /// A new arm needs a same-segment pin and a cross-segment pin: an arm that reads the wrong
    /// operand can invert the direction while both the corpus and the counts stay green.
    fn classify(self: *Flow, tracked: Air.Inst.Index, user: Air.Inst.Index) Zcu.SemaError!UseRole {
        const tag = AirView.tagOf(self.sema, user);
        const tracked_state = self.trackedState(tracked, user);
        // A `ret_load` is the terminal return marker for a composite result, not an access to the
        // result location: its operand names the placeholder whose uses the terminal copy (or the
        // direct hidden-result handoff) already accounts for. Only the ret_ptr root knows this tag
        // is terminal; an alloc root keeps the fail-closed escape the tag table gives it.
        if (self.root_kind == .ret_ptr and tag == .ret_load) return .silent;
        // The site before the tag: a spawn's first drive borrows the addresses its user arguments
        // hold for exactly that drive, and `EmissionOrder.SpawnFirstCalls` holds the calls that are
        // one. Every other call keeps the table's `escape`.
        if (self.spawn_first_calls.contains(user)) return .borrow;
        if (useRole(tag)) |role| return role;
        switch (tag) {
            // A branch hands its operand to the block, and the block's result is what every later
            // consumer names: the address travels through a value the analysis still follows, and the
            // reads of that result are classified like any other. Writing the block's result slot is
            // not a memory access here -- the slot is how the value moves, not where the local lives.
            .br => {
                const branch = InstView.dataAs(self.sema, user, .br);
                if (!refIs(branch.operand, tracked)) return .silent;
                // The source branch delivers the address into its target container's block
                // parameter. The materialized join label is the definition readers now name;
                // falling back to the container keeps the analysis closed over an unlowered or
                // noreturn target that has no label.
                const target = if (self.block_params) |params|
                    params.labelOf(branch.block_inst) orelse branch.block_inst
                else
                    branch.block_inst;
                return .{ .derive = .{ .state = tracked_state, .target = target } };
            },

            // The terminator reads the dispatch value only. An integer key derived from the
            // address (`@intFromPtr` lowers to `bitcast`) is an observation of the bits; a union
            // value carrying the address has its tag read, a sibling field of the aggregate,
            // exactly the `get_union_tag` role. The payload is not part of this instruction: a
            // `|payload|` or `|*payload|` capture is extracted by its own `struct_field_val` /
            // `struct_field_ptr` in the case body, and the load or store through it is classified
            // there.
            .switch_br => {
                const switch_payload = InstView.payloadAs(self.sema, user, .pl_op_switch);
                if (!refIs(switch_payload.operand, tracked)) return .silent;
                return if (tracked_state == .carrier) .carrier_field else .observe;
            },

            .load => {
                return switch (tracked_state) {
                    .address => .access,
                    .carrier => .escape,
                    .cell_address => .{ .derive = .{ .state = .address } },
                    .cell_carrier => .{ .derive = .{ .state = .carrier } },
                };
            },

            // The atomic family splits on the operand, which is the fact the tag alone cannot
            // express: the pointer operand is a synchronous access to the storage the address
            // names, while an address in a value position is handed to the atomic operation to be
            // written into memory. The pointer operand keeps the `.load`/`.store` state rules, so
            // an atomic read of a cell still derives the cell's contents.
            .atomic_load => {
                const atomic = InstView.dataAs(self.sema, user, .atomic_load);
                if (!refIs(atomic.ptr, tracked)) return .silent;
                return switch (tracked_state) {
                    .address => .access,
                    .carrier => .escape,
                    .cell_address => .{ .derive = .{ .state = .address } },
                    .cell_carrier => .{ .derive = .{ .state = .carrier } },
                };
            },
            .atomic_store_unordered, .atomic_store_monotonic, .atomic_store_release, .atomic_store_seq_cst => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked)) return .access;
                if (!refIs(bin.rhs, tracked)) return .silent;
                // The value position publishes the address into the memory the operation writes,
                // and the atomic ordering lets a reader in another scope name it. The fail-closed
                // answer is the one this pass keeps: `.store`'s cell derivation is the exception,
                // not the rule, and it needs the destination to be a cell the closure follows.
                return .escape;
            },
            .atomic_rmw => {
                const rmw = InstView.payloadAs(self.sema, user, .pl_op_atomic_rmw);
                if (refIs(rmw.ptr, tracked)) return .access;
                return if (refIs(rmw.operand, tracked)) .escape else .silent;
            },
            .cmpxchg_weak, .cmpxchg_strong => {
                const cmpxchg = InstView.payloadAs(self.sema, user, .ty_pl_cmpxchg);
                if (refIs(cmpxchg.ptr, tracked)) return .access;
                // `expected_value` is compared rather than stored, but it is still an address
                // handed to an atomic operation whose destination the pass does not model; the
                // same fail-closed half as `new_value` keeps one verdict for both.
                if (refIs(cmpxchg.expected_value, tracked) or refIs(cmpxchg.new_value, tracked))
                    return .escape;
                return .silent;
            },
            .ptr_elem_val, .slice_elem_val => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked)) {
                    return switch (tracked_state) {
                        .cell_address => .{ .derive = .{ .state = .address } },
                        .cell_carrier => .{ .derive = .{ .state = .carrier } },
                        .address, .carrier => .access,
                    };
                }
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .store, .store_safe => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked)) return .access;
                if (!refIs(bin.rhs, tracked)) return .silent;
                const dest = bin.lhs.toIndexAllowNone() orelse return .escape;
                // The root's own storage is not a derived cell: an `.alloc` root is already tracked
                // as an address, so publishing an address into it is a self-reference the cell
                // lattice cannot represent, while a `.ret_ptr` root is not an `.alloc` cell at all.
                // Both fail closed as a direct escape instead of relying on a later state-join
                // conflict.
                if (AirView.tagOf(self.sema, dest) != .alloc or dest == self.primaryRoot()) return .escape;
                const content = cellContent(tracked_state) orelse return .escape;
                return .{ .derive = .{ .state = content, .target = dest } };
            },
            .memset, .memset_safe, .memcpy, .memmove => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked) or refIs(bin.rhs, tracked)) {
                    // `classify` runs once per tracked operand, so both operands of a copy get the
                    // same question: a byte copy reads or writes the storage each pointer names,
                    // which is an access for both. `memset`'s rhs is a value instead; a pointer
                    // hidden in it is being written into memory, so that role escapes.
                    if (tag == .memset or tag == .memset_safe) {
                        if (refIs(bin.rhs, tracked)) return .escape;
                        return .access;
                    }
                    // A memory cell's contents are not modeled across a byte copy: moving them
                    // could put the address in a holder the closure never sees.
                    if (isCellState(tracked_state)) {
                        return .escape;
                    }
                    return .access;
                }
                return .silent;
            },
            .vector_store_elem => {
                const vector_ptr = InstView.dataAs(self.sema, user, .vector_store_elem).vector_ptr;
                if (refIs(vector_ptr, tracked)) return .access;
                return .escape;
            },
            .set_union_tag => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked)) return .access;
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },

            .ptr_add, .ptr_sub, .ptr_elem_ptr, .slice_elem_ptr, .slice => {
                const bin = InstView.payloadAs(self.sema, user, .ty_pl_bin);
                if (refIs(bin.lhs, tracked)) {
                    if (tag == .slice) {
                        if (isCellState(tracked_state)) {
                            return .escape;
                        }
                        return .{ .derive = .{ .state = .carrier } };
                    }
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .struct_field_ptr, .struct_field_val => {
                const field = InstView.payloadAs(self.sema, user, .ty_pl_struct_field);
                if (refIs(field.struct_operand, tracked)) {
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                return .silent;
            },
            .struct_field_ptr_index_0,
            .struct_field_ptr_index_1,
            .struct_field_ptr_index_2,
            .struct_field_ptr_index_3,
            => {
                if (!refIs(InstView.dataAs(self.sema, user, .ty_op).operand, tracked)) return .silent;
                return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
            },
            .field_parent_ptr => {
                const field = InstView.payloadAs(self.sema, user, .ty_pl_field_parent_ptr);
                if (refIs(field.field_ptr, tracked)) {
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                return .silent;
            },
            .optional_payload_ptr,
            .unwrap_errunion_payload_ptr,
            .unwrap_errunion_err_ptr,
            .optional_payload_ptr_set,
            .errunion_payload_ptr_set,
            .optional_payload,
            .unwrap_errunion_payload,
            .unwrap_errunion_err,
            .ptr_slice_ptr_ptr,
            .ptr_slice_len_ptr,
            .slice_ptr,
            => {
                if (!refIs(InstView.dataAs(self.sema, user, .ty_op).operand, tracked)) return .silent;
                // The two payload setters also write the tag, which is a storage access; the
                // segment question is the one an access asks, and a derivation asks it too, so the
                // single `derive` verdict covers both and the write needs no second answer.
                return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
            },
            .wrap_optional, .wrap_errunion_payload, .wrap_errunion_err => {
                if (!refIs(InstView.dataAs(self.sema, user, .ty_op).operand, tracked)) return .silent;
                if (isCellState(tracked_state)) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .array_to_slice => {
                if (!refIs(InstView.dataAs(self.sema, user, .ty_op).operand, tracked)) return .silent;
                if (isCellState(tracked_state)) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .bitcast, .addrspace_cast => {
                if (!refIs(InstView.dataAs(self.sema, user, .ty_op).operand, tracked)) return .silent;
                return .{ .derive = .{ .state = tracked_state } };
            },
            .aggregate_init, .union_init => {
                const state = try self.trackedOperandState(user) orelse return .escape;
                if (isCellState(state)) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .array_elem_val => {
                const bin = InstView.dataAs(self.sema, user, .bin_op);
                if (refIs(bin.lhs, tracked)) return .{ .derive = .{ .state = .address } };
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .select => {
                const state = try self.trackedOperandState(user) orelse return .escape;
                if (isCellState(state)) return .escape;
                return .{ .derive = .{ .state = .address } };
            },

            // `useRole` returned `null` for this tag, so the per-tag table owes it an answer: a
            // miss means the two tables disagree, which is an internal break, not a shape. A tag
            // `useRole` has not been taught is `escape` there and never gets here.
            else => abortCompilation("pointer flow has no detail for a derived tag: tag={s}", .{
                @tagName(tag),
            }),
        }
    }

    fn solve(self: *Flow) Zcu.SemaError!void {
        var cursor: usize = 0;
        while (cursor < self.worklist.items.len) : (cursor += 1) {
            const tracked = self.worklist.items[cursor];
            var users = self.emission_order.users.cursor(tracked);
            while (users.next()) |user| {
                // The verdict is exhaustive by construction: one union member per use, so the four
                // read roles are one arm instead of four flags that could disagree.
                switch (try self.classify(tracked, user)) {
                    // A dropped record lays no instruction down: nothing can cross it.
                    .silent => {},
                    // A holder the closure cannot follow frames the local without asking the
                    // segment question: the address is where the holder will look for it. The
                    // event names the use that escaped, because the promotion line alone reports
                    // a reason and the same reason arrives through tags with different fixes.
                    .escape => {
                        try self.events.append(self.sema.gpa, .{ .escape = .{
                            .inst = self.primaryRoot(),
                            .use_inst = user,
                            .tag = AirView.tagOf(self.sema, user),
                            .state = self.trackedState(tracked, user),
                        } });
                        self.note(.address_escape);
                    },
                    // These four read something the declaring segment produced -- the storage
                    // behind the address, the address bits, or a sibling field of the aggregate
                    // that carries it -- so all four ask the segment question. A borrow asks it
                    // too: it ends with the synchronous step that lent the address.
                    .access, .borrow, .observe, .carrier_field => self.noteCrossesSuspend(user),
                    // A derivation in a later segment observes the local's address after the
                    // segment that declared it ended. That is the zero-width address-stability
                    // case (`@intFromPtr(&e)` after a yield) as well as an ordinary pointer
                    // derivation; a derivation in the same segment only propagates state.
                    .derive => |derive| {
                        self.noteCrossesSuspend(user);
                        try self.merge(derive.target orelse user, derive.state);
                    },
                }
            }
        }
    }

    /// Return the placement the closure reached: `.stack` when no rule held, `.frame` with the most
    /// severe reason otherwise. Severity is the reporting order escape > crossing, so a real escape
    /// is never hidden behind a crossing that a derived address happens to reach first.
    fn decide(self: *Flow) Placement {
        const primary: ?PromotionReason = if (self.fired_reasons.contains(.address_escape))
            .address_escape
        else if (self.fired_reasons.contains(.crosses_suspend))
            .crosses_suspend
        else
            null;
        const reason = primary orelse return .stack;
        return .{ .frame = reason };
    }
};

/// Run the pointer-derivation closure over one root set and return its placement plus the ordered
/// events. `Flow.init` checks the roots and establishes their initial state; this entry adds the
/// solve and ownership transfer.
pub fn analyze(input: FlowInput) Zcu.SemaError!Result {
    var flow = try Flow.init(input);
    defer flow.deinit();
    try flow.solve();
    const result: Result = .{
        .placement = flow.decide(),
        .anchor = flow.anchor,
        .fired_reasons = flow.fired_reasons,
        .events = flow.events,
    };
    flow.events = .empty;
    return result;
}

test "state joins keep the address edge and refuse cells that cannot be combined" {
    try std.testing.expectEqual(@as(?State, .address), joinState(.address, .address));
    try std.testing.expectEqual(@as(?State, .carrier), joinState(.address, .carrier));
    try std.testing.expectEqual(@as(?State, .carrier), joinState(.carrier, .address));
    try std.testing.expectEqual(@as(?State, .carrier), joinState(.carrier, .carrier));
    try std.testing.expectEqual(@as(?State, .cell_address), joinState(.cell_address, .cell_address));
    try std.testing.expectEqual(@as(?State, .cell_carrier), joinState(.cell_carrier, .cell_carrier));
    try std.testing.expectEqual(@as(?State, null), joinState(.cell_address, .address));
    try std.testing.expectEqual(@as(?State, null), joinState(.cell_address, .carrier));
    try std.testing.expectEqual(@as(?State, null), joinState(.cell_address, .cell_carrier));
    try std.testing.expectEqual(@as(?State, null), joinState(.cell_carrier, .address));
    try std.testing.expectEqual(@as(?State, null), joinState(.cell_carrier, .cell_address));

    try std.testing.expectEqual(State.address, derivedPointer(.address));
    try std.testing.expectEqual(State.address, derivedPointer(.carrier));
    try std.testing.expectEqual(State.cell_address, derivedPointer(.cell_address));
    try std.testing.expectEqual(State.cell_carrier, derivedPointer(.cell_carrier));
    try std.testing.expectEqual(@as(?State, .cell_address), cellContent(.address));
    try std.testing.expectEqual(@as(?State, .cell_carrier), cellContent(.carrier));
    try std.testing.expectEqual(@as(?State, null), cellContent(.cell_address));
    try std.testing.expectEqual(@as(?State, null), cellContent(.cell_carrier));
}

test "the primary promotion reason follows rule severity" {
    var roots = [_]Air.Inst.Index{@enumFromInt(0)};
    var flow: Flow = .{
        .sema = undefined,
        .body_tree = undefined,
        .emission_order = undefined,
        .graph = undefined,
        .spawn_first_calls = undefined,
        .walker = undefined,
        .root_kind = .alloc,
        .roots = &roots,
        .anchor = roots[0],
    };
    try std.testing.expectEqual(Placement.stack, flow.decide());

    flow.note(.crosses_suspend);
    try std.testing.expectEqual(Placement{ .frame = .crosses_suspend }, flow.decide());

    flow.note(.address_escape);
    try std.testing.expectEqual(Placement{ .frame = .address_escape }, flow.decide());
}

test "the local use role table separates pointer predicates from value predicates" {
    // `*?T => bool` and `*E!T => bool` read the tag through the operand, so they are accesses.
    // The value forms take the tag in a register and observe no storage. Lumping the two lists
    // together is the classification mistake that leaves a later-segment tag read on the stack,
    // and it is invisible to the corpus whenever a sibling payload-pointer derivation happens to
    // cover the same crossing.
    for ([_]Air.Inst.Tag{ .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .access), useRole(tag));
    }
    // The borrow contract is what lets a same-segment spawn argument keep its stack home.
    for ([_]Air.Inst.Tag{ .z_spawn, .z_resume, .z_cancel }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .borrow), useRole(tag));
    }
    // An observation reads the address value with no instruction for the storage. It still asks the
    // segment question: a compare in a later segment reads whatever the slot holds then, which is
    // the previous segment's storage. The `_optimized` spellings are distinct AIR tags, and
    // `fromCmpOp` picks one from the float mode whatever the operand type, so a pointer compare in
    // an optimized float scope lands on them; leaving them to the `else` arm would file a crossing
    // as an escape and hide it in the reason counts.
    for ([_]Air.Inst.Tag{
        .is_null,          .is_non_null,
        .is_err,           .is_non_err,
        .cmp_eq,           .cmp_neq,
        .cmp_lt,           .cmp_lte,
        .cmp_gt,           .cmp_gte,
        .cmp_eq_optimized, .cmp_neq_optimized,
        .cmp_lt_optimized, .cmp_lte_optimized,
        .cmp_gt_optimized, .cmp_gte_optimized,
        .cmp_vector,       .cmp_vector_optimized,
        .prefetch,
    }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .observe), useRole(tag));
    }
    // A carrier field that is not the address is not an observation: `slice_len` reads the length
    // and `get_union_tag` the tag out of the aggregate the address travels in. Neither reads the
    // bits, so neither belongs with the compares -- but the value must still be the declaring
    // segment's, so the role asks the same segment question.
    for ([_]Air.Inst.Tag{ .slice_len, .get_union_tag }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .carrier_field), useRole(tag));
    }
    // A dropped debug record reads nothing: the emitter lays no instruction down for it.
    for ([_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .dbg_param_ptr }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .silent), useRole(tag));
    }
    // The table is total over the enum; a tag added upstream lands on the `else` (escape) branch
    // instead of being silently unclassified.
    for (std.enums.values(Air.Inst.Tag)) |tag| _ = useRole(tag);
}

test "the call family is an escape in the table and a borrow only at a spawn's first drive" {
    // The verdict for a call is a property of its *site*: an ordinary call hands the address to a
    // holder the closure cannot follow, while a `@spawn`'s first drive borrows it for that drive.
    // The table therefore answers `escape` for the whole family -- the fail-closed answer, and the
    // one the post-emission assertion reads without needing a site -- and `Flow.classify` answers
    // `borrow` for a call `EmissionOrder.SpawnFirstCalls` names before the table is consulted.
    //
    // Two failure modes are worth naming. A call spelling added upstream and filed nowhere lands on
    // the `else` arm, which is also `escape`, so the assertion stays sound but the borrow site would
    // be lost for that spelling; a spelling filed as `null` would reach the per-tag table, which has
    // no call arm, and abort. Both are why the family is one list in the escape group.
    for ([_]Air.Inst.Tag{ .call, .call_always_tail, .call_never_tail, .call_never_inline }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, .escape), useRole(tag));
    }
    // The neighbor that is easy to confuse with this family: `z_call` is the caller-side suspension
    // and escapes on its own, with no borrow-shaped site at all.
    try std.testing.expectEqual(@as(?UseRole, .escape), useRole(.z_call));
    // Every tag whose verdict depends on the tracked state answers `null` here; the per-tag table
    // owns those. This is the one shape the two halves share, so it is pinned.
    for ([_]Air.Inst.Tag{ .load, .store, .br, .ptr_add, .aggregate_init, .select }) |tag| {
        try std.testing.expectEqual(@as(?UseRole, null), useRole(tag));
        try std.testing.expect(!escapesByTagAlone(tag));
    }
    for ([_]Air.Inst.Tag{ .call, .z_call, .ret, .assembly }) |tag| {
        try std.testing.expect(escapesByTagAlone(tag));
    }
}
