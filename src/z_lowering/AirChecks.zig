//! Self-verification asserts in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const Operands = @import("./Operands.zig");
const Failure = FailureChannel.Failure;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;

/// Assertion kit: AIR snapshot + rollback (restore the pre-lowering state on anything
/// but success, so a failed attempt leaves its z instructions in place, where the pass names
/// them and fails the compilation -- an unlowered instruction names its tag, a rolled-back body names the
/// refusal; orphaned mutations never leak - the institutional backstop of the
/// mutate-then-read-only principle).
/// Rollback boundary contract (silent-corruption backstop): every body handle in the pass is
/// a function-local BodyRef, so none outlives the lowering attempt that created it; restore
/// is the only length shrink in the pass, and any handle that ever did cross it trips
/// BodyRef.get's length check loud, in every build mode. Side maps are attempt-locals too;
/// globals are dropped explicitly by the pipeline's rollback helper (`dropFrameKeys`).
/// extra fully copied (including hidden-operand backfills and other in-place overwrite
/// entries; the main_block entry listed, restored together). That copy is also what a rewritten
/// cancel cleanup rides on: its range lives in the owning `z_call`'s payload, below this length,
/// so restoring the prefix puts the old range back without a second ledger.
pub const AirSnapshot = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    pub fn capture(sema: *Sema) Zcu.SemaError!AirSnapshot {
        const gpa = sema.gpa;
        const tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag));
        errdefer gpa.free(tags);
        const datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data));
        errdefer gpa.free(datas);
        const extra = try gpa.dupe(u32, sema.air_extra.items);
        errdefer gpa.free(extra);
        return .{ .tags = tags, .datas = datas, .extra = extra };
    }

    pub fn restore(self: *const AirSnapshot, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..self.tags.len], self.tags);
        @memcpy(sema.air_instructions.items(.data)[0..self.datas.len], self.datas);
        sema.air_instructions.len = self.tags.len;
        @memcpy(sema.air_extra.items[0..self.extra.len], self.extra);
        sema.air_extra.shrinkRetainingCapacity(self.extra.len);
    }

    pub fn release(self: *AirSnapshot, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(self.tags);
        gpa.free(self.datas);
        gpa.free(self.extra);
        self.* = .{};
    }
};

/// One queued body and the nesting depth at which it was reached. Depth travels with the body so
/// the collection pass can refuse a malformed cyclic self-description instead of appending the same
/// range until it runs out of memory. Width stays unbounded: an entry dispatch legally carries one
/// arm per suspend point, so a width cap would refuse real programs.
const QueuedBody = struct {
    body: []const Air.Inst.Index,
    depth: u32,
};

/// Return the shared nesting-cap violation when `depth` exceeds what the body tree admits. The
/// collection pass and the emission-order walk ask the same question, so they cannot drift into
/// accepting a cycle one of them would refuse.
fn checkBodyDepth(depth: u32) ?Failure.Internal.Check.LoweredAirViolation {
    if (depth > BodyTree.max_body_nesting) {
        return FailureChannel.logLoweredAirViolation(.nesting_beyond_cap, "depth={d} cap={d}", .{ depth, BodyTree.max_body_nesting });
    }
    return null;
}

/// Queue one child body under the shared nesting cap. The depth check lives here rather than at
/// each call site so a body reached through a switch case, a switch default or a fixed container
/// cannot slip past it.
fn enqueueBody(
    gpa: std.mem.Allocator,
    bodies: *std.ArrayListUnmanaged(QueuedBody),
    body: []const Air.Inst.Index,
    depth: u32,
) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    if (checkBodyDepth(depth)) |violation| return violation;
    try bodies.append(gpa, .{ .body = body, .depth = depth });
    return null;
}

/// Queue every body a switch owns at one level below the switch: the case bodies in case order,
/// then the else body. A switch stores variable-width case records instead of fixed slots, so it
/// cannot go through `childrenOf` and asks the payload check before borrowing an arm.
fn enqueueSwitchArms(
    sema: *const Sema,
    gpa: std.mem.Allocator,
    bodies: *std.ArrayListUnmanaged(QueuedBody),
    switch_inst: Air.Inst.Index,
    depth: u32,
) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    AirView.assertSwitchPayloadFits(sema, switch_inst);
    const switch_view = AirView.of(sema);
    const unwrapped_switch = switch_view.unwrapSwitch(switch_inst);
    var case_iter = unwrapped_switch.iterateCases();
    while (case_iter.next()) |switch_case| {
        if (try enqueueBody(gpa, bodies, switch_case.body, depth)) |violation| return violation;
    }
    return enqueueBody(gpa, bodies, case_iter.elseBody(), depth);
}

/// The `main_block` header decoded without trusting any of its words. Every offset is widened to
/// `usize` before addition, so a corrupt length fails as a violation instead of wrapping a `u32`
/// and slicing past the live array.
const MainBodyDecode = union(enum) {
    body: []const Air.Inst.Index,
    main_header_absent,
    payload_offset_out_of_range: u32,
    body_len_overrun: struct { main_idx: u32, body_len: u32 },
};

fn decodeMainBody(extra: []const u32) MainBodyDecode {
    const header_index = @intFromEnum(Air.ExtraIndex.main_block);
    if (header_index >= extra.len) return .main_header_absent;
    const main_idx = extra[header_index];
    // The length word itself has to be readable; the members behind it are checked as a window
    // below, so an empty body whose length word is the table's last word stays readable.
    if (main_idx >= extra.len) return .{ .payload_offset_out_of_range = main_idx };
    const body_len = extra[main_idx];
    // The one bounds rule for an extra window (`AirView.windowFits`), so an empty body at the end of
    // the table is admitted instead of read as an overrun.
    if (!AirView.windowFits(extra.len, @as(usize, main_idx) + 1, body_len)) {
        return .{ .body_len_overrun = .{ .main_idx = main_idx, .body_len = body_len } };
    }
    return .{ .body = @ptrCast(extra[@as(usize, main_idx) + 1 ..][0..body_len]) };
}

/// Success-path check of the whole lowered AIR: (1) reference integrity (every operand ref of
/// reachable bodies lands on constants/args/body definitions - orphan references caught on the
/// spot); (2) zero unlowered z instruction in reachable bodies. Dominance/SSA fine checks belong
/// to the LLVM verifier. A non-null answer names the invariant that broke, and the caller rolls the
/// body back and rejects it: this is a judgement about the body, not an assertion about the pass,
/// which is why the name says `checkLowered`.
pub fn checkLowered(sema: *Sema) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const extra_items = sema.air_extra.items;
    const main_body = switch (decodeMainBody(extra_items)) {
        .body => |body| body,
        .main_header_absent => return FailureChannel.logLoweredAirViolation(
            .main_body_unreadable,
            "air_len={d}",
            .{extra_items.len},
        ),
        .payload_offset_out_of_range => |main_idx| return FailureChannel.logLoweredAirViolation(
            .main_body_unreadable,
            "payload_offset={d} air_len={d}",
            .{ main_idx, extra_items.len },
        ),
        .body_len_overrun => |overrun| return FailureChannel.logLoweredAirViolation(
            .main_body_unreadable,
            "payload_offset={d} body_len={d} air_len={d}",
            .{ overrun.main_idx, overrun.body_len, extra_items.len },
        ),
    };
    var bodies: std.ArrayListUnmanaged(QueuedBody) = .empty;
    defer bodies.deinit(gpa);
    if (try enqueueBody(gpa, &bodies, main_body, 0)) |violation| return violation;
    var body_idx: usize = 0;
    // Worklist: bodies grows inside the loop, so the length is re-read every round (a for-range
    // would snapshot the initial length). Width stays unbounded because an entry dispatch carries
    // one arm per suspend point; depth is capped by `enqueueBody` so a cyclic self-description
    // cannot append the same range forever.
    while (body_idx < bodies.items.len) : (body_idx += 1) {
        const queued = bodies.items[body_idx];
        for (queued.body) |inst| {
            if (@intFromEnum(inst) >= tags.len) {
                return FailureChannel.logLoweredAirViolation(.dangling_inst, "inst={d} air_len={d}", .{ @intFromEnum(inst), tags.len });
            }
            // Expand switch arms (the switch's extra data holds each arm as a separate body;
            // `childrenOf`'s fixed slots cannot hold multiple arms).
            const inst_tag = tags[@intFromEnum(inst)];
            if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
                if (try enqueueSwitchArms(sema, gpa, &bodies, inst, queued.depth + 1)) |violation| return violation;
                continue;
            }
            const children = AirView.childrenOf(sema, inst) orelse return FailureChannel.logLoweredAirViolation(
                .nested_body_unreadable,
                "tag={s} inst={d}",
                .{ @tagName(inst_tag), @intFromEnum(inst) },
            );
            for (children.bodies) |maybe_child| {
                const child = maybe_child orelse continue;
                if (try enqueueBody(gpa, &bodies, child.get(), queued.depth + 1)) |violation| return violation;
            }
        }
    }
    var body_members: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer body_members.deinit(gpa);
    for (bodies.items) |queued| {
        for (queued.body) |inst| try body_members.put(gpa, inst, {});
    }
    // Emission-order DFS (order check: use-before-def in flat zones never reaches the
    // verifier, dying straight in codegen; legal AIR always defines first, violations
    // mean orphan/misordered emission. Structural references (br/repeat) check membership
    // only.
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    var walker: ReadOnlyWalker = .{ .sema = sema };
    const missed_ref_flags = try Operands.scanMissedRefs(sema, gpa);
    defer gpa.free(missed_ref_flags);
    return checkEmitOrder(sema, main_body, &body_members, &seen, &walker, missed_ref_flags, 0);
}

/// Tags whose target is a body index rather than an operand: `br` and `switch_dispatch` name the
/// container control leaves for, `repeat` names the loop it re-enters. The operand walk cannot see
/// them -- the field holds an index, not a ref -- so the order check compares the target against
/// the body set itself. Keeping the list here is what stops the check from covering two of the
/// three while its comment claims all of them.
fn isStructuralRefTag(tag: Air.Inst.Tag) bool {
    return tag == .br or tag == .repeat or tag == .switch_dispatch;
}

/// The index a structural reference carries: a `repeat` names its loop, the other two name a block.
fn structuralRefTarget(data: Air.Inst.Data, tag: Air.Inst.Tag) Air.Inst.Index {
    return if (tag == .repeat) data.repeat.loop_inst else data.br.block_inst;
}

/// True emission-order DFS (codegen translates in order straight through, defs must
/// come first; always holds for legal AIR).
/// seen monotonically never cleared (terminators/labels don't clear: emitting needs only
/// computed values to not crash; true dominance violations go to the verifier).
/// Structural references (`isStructuralRefTag`) check only membership in the collected body set
/// (non-values, no null risk). A non-null answer tells the caller to refuse the body, which is why
/// the name says `check` rather than `assert` (see `alwaysAssert`).
fn checkEmitOrder(
    sema: *Sema,
    body: []const Air.Inst.Index,
    body_members: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    seen: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    walker: *ReadOnlyWalker,
    missed_ref_flags: []const bool,
    depth: u32,
) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    // Same nesting limit as the collection pass, the z instruction DFS and the emitter's walker:
    // a tighter cap here refuses shapes the emitter is willing to lay down, which reads as a
    // membership gap rather than the shape check this is meant to be.
    if (checkBodyDepth(depth)) |violation| return violation;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |inst| {
        const inst_idx = @intFromEnum(inst);
        if (inst_idx >= tags.len) {
            return FailureChannel.logLoweredAirViolation(.dangling_inst, "inst={d} air_len={d}", .{ inst_idx, tags.len });
        }
        const tag = tags[inst_idx];
        if (Air.isZFrontendTag(tag)) {
            return FailureChannel.logLoweredAirViolation(.unlowered_z_inst, "tag={s} inst={d}", .{ @tagName(tag), inst_idx });
        }
        if (isStructuralRefTag(tag)) {
            const target = structuralRefTarget(datas[inst_idx], tag);
            if (!body_members.contains(target)) {
                return FailureChannel.logLoweredAirViolation(.structural_ref_absent, "tag={s} inst={d} target_inst={d}", .{
                    @tagName(tag), inst_idx, @intFromEnum(target),
                });
            }
        }
        // A flagged instruction names an operand the walk does not report, so this order check runs
        // on a short operand list and can pass a shape it cannot see.
        if (inst_idx < missed_ref_flags.len and missed_ref_flags[inst_idx]) {
            return FailureChannel.logLoweredAirViolation(.operand_walk_missed_ref, "tag={s} inst={d}", .{ @tagName(tag), inst_idx });
        }
        const outcome = try walker.visitOwnPayload(inst, .{ .check = .{ .set = seen } });
        if (!outcome.ok) {
            return FailureChannel.logLoweredAirViolation(
                .dangling_or_out_of_order_use,
                "tag={s} inst={d}",
                .{ @tagName(tag), inst_idx },
            );
        }
        try seen.put(sema.gpa, inst, {});
        // Expand switch arms (the switch's extra data holds each arm as a separate body;
        // `childrenOf`'s fixed slots cannot hold multiple arms).
        if (tag == .switch_br or tag == .loop_switch_br) {
            AirView.assertSwitchPayloadFits(sema, inst);
            const switch_view = AirView.of(sema);
            const unwrapped_switch = switch_view.unwrapSwitch(inst);
            var case_iter = unwrapped_switch.iterateCases();
            while (case_iter.next()) |switch_case| {
                if (try checkEmitOrder(sema, switch_case.body, body_members, seen, walker, missed_ref_flags, depth + 1)) |violation| {
                    return violation;
                }
            }
            if (try checkEmitOrder(sema, case_iter.elseBody(), body_members, seen, walker, missed_ref_flags, depth + 1)) |violation| {
                return violation;
            }
            continue;
        }
        const children = AirView.childrenOf(sema, inst) orelse return FailureChannel.logLoweredAirViolation(
            .nested_body_unreadable,
            "tag={s} inst={d}",
            .{ @tagName(tag), inst_idx },
        );
        for (children.bodies) |maybe_child| {
            const child = maybe_child orelse continue;
            if (try checkEmitOrder(sema, child.get(), body_members, seen, walker, missed_ref_flags, depth + 1)) |violation| {
                return violation;
            }
        }
    }
    return null;
}

/// Air sanity check that the freshly lowered AIR still describes itself consistently.
///
/// Lowering reads and rewrites one air_extra array, and Zig has no borrow checking: a slice
/// taken before the array grows points into freed memory. In a release build the body then
/// holds whatever the allocator left behind, an instruction index that names nothing or a
/// payload extent that runs off the array, and nothing complains until something much later
/// walks that body. Verifying what the array claims about itself reports the corruption next
/// to the rewrite that caused it. Runs in every build mode: the tripwire must not depend on
/// the compiler's own optimize mode.
///
/// Member uniqueness is deliberately not checked here: a rewrite can list one value under several
/// paths (the same body is entered more than once), so a repeated member is a normal shape once the
/// pass has run.
///
/// A violation panics (`abortCompilation`): an AIR table contradicting itself is the pass breaking
/// its own invariant, never a shape a program can have.
pub fn assertLowered(sema: *const Sema) void {
    // Cleanups are bodies this pass lays down too, and the expansion paths rewrite one when a z
    // instruction inside a `defer` expands, so the self-description check reaches them through
    // the sites that own them -- the same `.z_call` arm the search and the locator use.
    assertBodyShape(sema, AirView.mainBodyRef(sema).get(), 0);
}

/// Walk one laid-down body and its containers, checking that every member names an instruction the
/// AIR table actually holds and that every container decodes through `childrenOf` -- the same
/// helper the success-path asserts use, so this tripwire and those asserts cannot drift apart. A
/// switch stores variable-width case records instead of fixed slots, so it expands through
/// `unwrapSwitch` here exactly as that helper's own callers do. `depth` is the recursion budget:
/// past `max_body_nesting` the walk stops, because the walkers report runaway nesting themselves and
/// a malformed body would otherwise recurse without bound.
fn assertBodyShape(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    depth: usize,
) void {
    // The nesting limit is the body tree's (`max_body_nesting` refuses past it); this is the
    // runaway-recursion backstop for a body that never went through the body-tree walk.
    if (depth > BodyTree.max_body_nesting) return;
    const tags = sema.air_instructions.items(.tag);
    const inst_count = tags.len;
    for (body) |inst| {
        const idx = @intFromEnum(inst);
        // A body member names an instruction that exists (abortCompilation, not a recoverable
        // check: the panic message is the diagnosis, and the pass would otherwise read it out of
        // bounds deeper in).
        if (idx >= inst_count) abortCompilation("body member {d} out of range (air len {d})", .{ idx, inst_count });
        const tag = tags[idx];
        // The fixed-layout containers decode through the same helper the success-path asserts use,
        // so this tripwire and those asserts cannot drift apart. A switch stores variable-width
        // case records instead of fixed-width entries and is expanded here, exactly as the callers of
        // that helper expand it.
        if (tag == .switch_br or tag == .loop_switch_br) {
            AirView.assertSwitchPayloadFits(sema, inst);
            const view = AirView.of(sema);
            const unwrapped_switch = view.unwrapSwitch(inst);
            var case_iter = unwrapped_switch.iterateCases();
            while (case_iter.next()) |switch_case| {
                assertBodyShape(sema, switch_case.body, depth + 1);
            }
            assertBodyShape(sema, case_iter.elseBody(), depth + 1);
            continue;
        }
        // A cancel cleanup is not a container body: its range lives in the site's payload and an
        // expansion re-points it, so a rewrite that left it pointing outside itself is caught here
        // rather than by the emitter reading past the table.
        if (tag == .z_call) {
            const z_call_payload = AirView.headerOf(
                sema,
                Air.ZCall,
                inst,
                AirView.dataOf(sema, inst).ty_pl.payload,
            ).data;
            if (z_call_payload.cleanup_len != 0) {
                const cleanup_body = AirView.borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
                assertBodyShape(sema, cleanup_body.get(), depth + 1);
            }
            continue;
        }
        const children = AirView.childrenOf(sema, inst) orelse
            abortCompilation("container {s} {d} does not decode", .{ @tagName(tag), idx });
        for (children.bodies) |maybe_child| {
            const child = maybe_child orelse continue;
            assertBodyShape(sema, child.get(), depth + 1);
        }
    }
}

test "decodeMainBody widens corrupt header words before slicing" {
    const header_index = @intFromEnum(Air.ExtraIndex.main_block);
    var extra: [8]u32 = .{0} ** 8;
    extra[header_index] = 3;
    extra[3] = 2;
    extra[4] = @intFromEnum(@as(Air.Inst.Index, @enumFromInt(11)));
    extra[5] = @intFromEnum(@as(Air.Inst.Index, @enumFromInt(12)));
    switch (decodeMainBody(&extra)) {
        .body => |body| {
            try std.testing.expectEqual(@as(usize, 2), body.len);
            try std.testing.expectEqual(@as(u32, 11), @intFromEnum(body[0]));
            try std.testing.expectEqual(@as(u32, 12), @intFromEnum(body[1]));
        },
        else => return error.UnexpectedMainBodyDecode,
    }

    const empty: []const u32 = &.{};
    switch (decodeMainBody(empty)) {
        .main_header_absent => {},
        else => return error.UnexpectedMainBodyDecode,
    }

    var past_end: [4]u32 = .{0} ** 4;
    past_end[header_index] = 99;
    switch (decodeMainBody(&past_end)) {
        .payload_offset_out_of_range => |main_idx| try std.testing.expectEqual(@as(u32, 99), main_idx),
        else => return error.UnexpectedMainBodyDecode,
    }

    var overrun: [4]u32 = .{0} ** 4;
    overrun[header_index] = 1;
    overrun[1] = std.math.maxInt(u32);
    switch (decodeMainBody(&overrun)) {
        .body_len_overrun => |reported| {
            try std.testing.expectEqual(@as(u32, 1), reported.main_idx);
            try std.testing.expectEqual(std.math.maxInt(u32), reported.body_len);
        },
        else => return error.UnexpectedMainBodyDecode,
    }

    // An empty main body whose length word is the table's last word is readable: the header says
    // zero members and no word follows it. Every non-empty payload needs windows past that word.
    var tail: [4]u32 = .{0} ** 4;
    tail[header_index] = tail.len - 1;
    switch (decodeMainBody(&tail)) {
        .body => |body| try std.testing.expectEqual(@as(usize, 0), body.len),
        else => return error.UnexpectedMainBodyDecode,
    }
}

test "body collection shares the nesting cap with the emission-order walk" {
    const cap: u32 = @intCast(BodyTree.max_body_nesting);
    try std.testing.expect(checkBodyDepth(cap) == null);
    try std.testing.expect(checkBodyDepth(cap + 1) != null);

    var bodies: std.ArrayListUnmanaged(QueuedBody) = .empty;
    defer bodies.deinit(std.testing.allocator);
    const beyond = try enqueueBody(std.testing.allocator, &bodies, &.{}, cap + 1);
    try std.testing.expect(beyond != null);
    try std.testing.expectEqual(@as(usize, 0), bodies.items.len);

    const accepted = try enqueueBody(std.testing.allocator, &bodies, &.{}, 0);
    try std.testing.expect(accepted == null);
    try std.testing.expectEqual(@as(usize, 1), bodies.items.len);
}
