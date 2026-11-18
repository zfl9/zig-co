//! Instruction location and write-back in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Instruction location and write-back
// ==== Instruction location and write-back ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const BodyKind = @import("./common.zig").BodyKind;
const BodyRef = @import("./air_view.zig").BodyRef;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const bodyRefFromSlice = @import("./air_view.zig").bodyRefFromSlice;
const borrowBody = @import("./air_view.zig").borrowBody;
const dataOf = @import("./air_view.zig").dataOf;
const max_body_nesting = @import("./common.zig").max_body_nesting;
const setBlockBody = @import("./air_view.zig").setBlockBody;
const setPayload = @import("./air_view.zig").setPayload;
const switchArmOf = @import("./diagnostics.zig").switchArmOf;
const tagOf = @import("./air_view.zig").tagOf;
/// Locate result for any AIR instruction: which body a member sits in and where. `owner` is the
/// instruction that holds the body -- a container, or the `z_call` a cancel cleanup belongs to --
/// and null only for the main body; `body_kind` says which of that owner's bodies it is, and
/// `case_idx` which case of a switch arm.
pub const InstLoc = @This();
owner: ?Air.Inst.Index,
body_kind: BodyKind,
pos: usize,
/// Names the case when `body_kind` is `.case_body`; unused by every other kind.
case_idx: u32 = 0,
/// Whether two located members sit in the same body (a cleanup is identified by its site, a switch
/// arm by the case it belongs to).
pub fn sameBody(lhs: InstLoc, rhs: InstLoc) bool {
    return lhs.owner == rhs.owner and lhs.body_kind == rhs.body_kind and
        lhs.case_idx == rhs.case_idx;
}
/// Which z instruction family a search looks for: `.drive` = the resume/cancel pair (the drive
/// layer), `.spawn` = z_spawn. `z_yield` and `z_call` are found by their own walks, not through this
/// enum.
pub const ExpansionKind = enum { drive, spawn };
pub fn needsExpansionTag(expansion_kind: ExpansionKind, inst_tag: Air.Inst.Tag) bool {
    return switch (expansion_kind) {
        .drive => inst_tag == .z_resume or inst_tag == .z_cancel,
        .spawn => inst_tag == .z_spawn,
    };
}
/// Recursively DFS for the next z instruction of `expansion_kind` whose expansion has not already
/// failed. Reaches the main body, block/loop bodies, inlined bodies (`.dbg_inline_block`, where z
/// instructions carried in by an `inline fn` live), both cond arms, every switch arm (each case and
/// the else body); depth capped at the walker's own nesting limit, conservatively stopping past the
/// cap. Read-only, no appends, borrowing safe.
pub fn findNextExpansionInst(
    sema: *Sema,
    expansion_kind: ExpansionKind,
    failed_expansions: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) ?Air.Inst.Index {
    const main_body = bodyRefFromSlice(sema, airViewOf(sema).getMainBody());
    return findNextExpansionInstRec(sema, main_body.get(), expansion_kind, failed_expansions, 0);
}
pub fn findNextExpansionInstRec(
    sema: *Sema,
    body: []const Air.Inst.Index,
    expansion_kind: ExpansionKind,
    failed_expansions: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    depth: usize,
) ?Air.Inst.Index {
    // The body-tree walk admits nesting up to max_body_nesting, so the search has to reach at
    // least as deep: a z instruction the search never visits leaves the emitter a body it would have
    // carried, which reads as "no lowering path claimed this shape". Past the walker's own limit
    // an unlowered instruction still fails, so the cap stays as a guard rather than disappearing.
    if (depth > max_body_nesting) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (needsExpansionTag(expansion_kind, inst_tag) and !failed_expansions.contains(inst)) return inst;
        if (inst_tag == .cond_br) {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            if (findNextExpansionInstRec(sema, then_body.get(), expansion_kind, failed_expansions, depth + 1)) |found| return found;
            const else_body = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            if (findNextExpansionInstRec(sema, else_body.get(), expansion_kind, failed_expansions, depth + 1)) |found| return found;
        } else if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
            // A switch arm is a body like a cond arm: the emitter lowers every case and the else
            // body, so the expansions have to reach them too, or their z instructions survive
            // unlowered and the emitter is handed a body it would have carried.
            var case_iter = view.unwrapSwitch(inst).iterateCases();
            while (case_iter.next()) |switch_case| {
                if (findNextExpansionInstRec(sema, switch_case.body, expansion_kind, failed_expansions, depth + 1)) |found| {
                    return found;
                }
            }
            if (findNextExpansionInstRec(sema, case_iter.elseBody(), expansion_kind, failed_expansions, depth + 1)) |found| {
                return found;
            }
        } else if (inst_tag == .z_call) {
            // A cleanup is entered from the site's cancel arm, so the search reaches its members
            // only through the site. A z instruction inside a `defer` would otherwise stay
            // unexpanded and be refused as unlowered.
            const z_call_payload = view.extraData(Air.ZCall, datas[@intFromEnum(inst)].ty_pl.payload).data;
            if (z_call_payload.cleanup_len == 0) continue;
            const cleanup_body = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
            if (findNextExpansionInstRec(sema, cleanup_body.get(), expansion_kind, failed_expansions, depth + 1)) |found| {
                return found;
            }
        } else if (singleBodyWindow(sema, inst)) |window| {
            const child_body = borrowBody(sema, window.start, window.len);
            if (findNextExpansionInstRec(sema, child_body.get(), expansion_kind, failed_expansions, depth + 1)) |found| {
                return found;
            }
        }
    }
    return null;
}
/// Locate any AIR instruction (not only a z instruction) by body and position.
pub fn locateInstBody(sema: *Sema, target: Air.Inst.Index) ?InstLoc {
    var main_scan = bodyRefFromSlice(sema, airViewOf(sema).getMainBody()).cursor();
    while (main_scan.next()) |inst| {
        if (inst == target) return .{ .owner = null, .body_kind = .main, .pos = main_scan.pos - 1 };
    }
    // Same reach as `findNextExpansionInst`: the cancel cleanups are reached from the sites that
    // own them, so a cleanup member is located by the same recursion rather than by a second walk.
    return locateInstRec(sema, bodyRefFromSlice(sema, airViewOf(sema).getMainBody()).get(), target, 0);
}
pub fn locateInstRec(
    sema: *Sema,
    body: []const Air.Inst.Index,
    target: Air.Inst.Index,
    depth: usize,
) ?InstLoc {
    // Reach has to match the search that handed over the target (findNextExpansionInstRec): a z
    // instruction admitted there but not locatable here refuses a suspend point the emitter would
    // have carried, which looks like a missing shape rather than a depth cap.
    if (depth > max_body_nesting) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (inst_tag == .cond_br) {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            var then_scan = then_body.cursor();
            while (then_scan.next()) |member| {
                if (member == target) return .{ .owner = inst, .body_kind = .then_body, .pos = then_scan.pos - 1 };
            }
            if (locateInstRec(sema, then_body.get(), target, depth + 1)) |found| return found;
            const else_body = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            var else_scan = else_body.cursor();
            while (else_scan.next()) |member| {
                if (member == target) return .{ .owner = inst, .body_kind = .else_body, .pos = else_scan.pos - 1 };
            }
            if (locateInstRec(sema, else_body.get(), target, depth + 1)) |found| return found;
            continue;
        }
        if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
            // Same reach as the search, plus the arm itself: the write-back re-serializes the
            // whole switch payload, so the location has to say which case it came from.
            var case_iter = view.unwrapSwitch(inst).iterateCases();
            while (case_iter.next()) |switch_case| {
                for (switch_case.body, 0..) |member, pos| {
                    if (member == target) return .{
                        .owner = inst,
                        .body_kind = .case_body,
                        .pos = pos,
                        .case_idx = switch_case.idx,
                    };
                }
                if (locateInstRec(sema, switch_case.body, target, depth + 1)) |found| return found;
            }
            const else_body = case_iter.elseBody();
            for (else_body, 0..) |member, pos| {
                if (member == target) return .{ .owner = inst, .body_kind = .switch_else_body, .pos = pos };
            }
            if (locateInstRec(sema, else_body, target, depth + 1)) |found| return found;
            continue;
        }
        if (inst_tag == .z_call) {
            // The cleanup is a body of the site, entered from its cancel arm: a direct member's
            // position is its index in the recorded range, and a nested one is reached by the same
            // recursion the site's own body uses.
            const z_call_payload = view.extraData(Air.ZCall, datas[@intFromEnum(inst)].ty_pl.payload).data;
            if (z_call_payload.cleanup_len == 0) continue;
            const cleanup_body = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
            var cleanup_scan = cleanup_body.cursor();
            while (cleanup_scan.next()) |member| {
                if (member == target) return .{
                    .owner = inst,
                    .body_kind = .cleanup_body,
                    .pos = cleanup_scan.pos - 1,
                };
            }
            if (locateInstRec(sema, cleanup_body.get(), target, depth + 1)) |found| return found;
            continue;
        }
        const window = singleBodyWindow(sema, inst) orelse continue;
        const child_body = borrowBody(sema, window.start, window.len);
        var child_scan = child_body.cursor();
        while (child_scan.next()) |member| {
            if (member == target) return .{
                .owner = inst,
                .body_kind = window.body_kind,
                .pos = child_scan.pos - 1,
            };
        }
        if (locateInstRec(sema, child_body.get(), target, depth + 1)) |found| return found;
    }
    return null;
}
/// cond arm read/write (symmetric: read arm slices / write back the whole cond payload;
/// hints kept). Returns an offset handle: the arm stays readable across later appends.
///
/// Only `.then_body` and `.else_body` name an arm here. A single `BodyKind` also names bodies a
/// `cond_br` cannot own, so the wrong kind fails loud instead of silently reading the else arm.
pub fn condArmOf(sema: *const Sema, owner: Air.Inst.Index, body_kind: BodyKind) BodyRef {
    const payload = dataOf(sema, owner).pl_op.payload;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, payload);
    const then_len: usize = cond_extra.data.then_body_len;
    const else_len: usize = cond_extra.data.else_body_len;
    return switch (body_kind) {
        .then_body => borrowBody(sema, cond_extra.end, @intCast(then_len)),
        .else_body => borrowBody(sema, cond_extra.end + then_len, @intCast(else_len)),
        else => abortCompilation("cond_br arm body kind expected", .{}),
    };
}
/// Body window of the single body a container instruction owns. This is the one place that
/// knows the set of single-body containers, their body kind and their extra layouts:
/// `dbg_inline_block` is the slot z instructions travel in when an `inline fn` is inlined into a caller,
/// and its extra is `DbgInlineBlock{func, body_len}` rather than `Block{body_len}` - one word
/// more. A switch is a multi-body container whose arms are read one case at a time
/// (`switchArmOf`), so it stays out of this helper.
pub const SingleBodyWindow = struct { body_kind: BodyKind, start: usize, len: u32 };
pub fn singleBodyWindow(sema: *const Sema, inst: Air.Inst.Index) ?SingleBodyWindow {
    const inst_tag = tagOf(sema, inst);
    switch (inst_tag) {
        .block, .loop => {
            const extra = airViewOf(sema).extraData(Air.Block, dataOf(sema, inst).ty_pl.payload);
            return .{
                .body_kind = if (inst_tag == .loop) .loop_body else .block_body,
                .start = extra.end,
                .len = extra.data.body_len,
            };
        },
        .dbg_inline_block => {
            const payload = dataOf(sema, inst).ty_pl.payload;
            const extra = airViewOf(sema).extraData(Air.DbgInlineBlock, payload);
            return .{ .body_kind = .inline_body, .start = extra.end, .len = extra.data.body_len };
        },
        else => return null,
    }
}
/// Members of the single body a value container owns: `block`, `loop` or `inline_block`. The
/// container kinds are the closed set `singleBodyWindow` accepts; every other owner reads its body
/// through its own arm (cond arms, switch arms, cleanup sites).
pub fn containerBody(sema: *const Sema, inst: Air.Inst.Index) BodyRef {
    const window = singleBodyWindow(sema, inst) orelse abortCompilation("single-body container expected", .{});
    return borrowBody(sema, window.start, window.len);
}
/// Write back the single body a container instruction owns (new payload re-pointed, old body
/// orphaned). An inlined body's `func` travels with the rewrite: it names the function the body
/// came from for debug info, so dropping it would silently change what the AIR says.
pub fn writeContainerBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    if (tagOf(sema, owner) == .dbg_inline_block) {
        const payload = dataOf(sema, owner).ty_pl.payload;
        const func = airViewOf(sema).extraData(Air.DbgInlineBlock, payload).data.func;
        const new_extra = try sema.addExtra(Air.DbgInlineBlock{
            .func = func,
            .body_len = @intCast(replacement.len),
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, replacement.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
        setPayload(sema, owner, new_extra);
        return;
    }
    try setBlockBody(sema, owner, replacement);
}
/// Members of a cancel cleanup, read from the owning site's payload. The range is re-pointed by
/// `writeCleanupBody`, so this reads it live rather than caching it: a `BodyRef` handle stays valid
/// across later appends, and every read re-checks it against the live table.
pub fn cleanupBodyOf(sema: *const Sema, owner: Air.Inst.Index) BodyRef {
    const z_call_payload = airViewOf(sema).extraData(Air.ZCall, dataOf(sema, owner).ty_pl.payload).data;
    if (z_call_payload.cleanup_len == 0) abortCompilation("cleanup body without a recorded range", .{});
    return borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
}
/// The container a located body belongs to. `InstLoc.owner` is null for `.main` only, so a caller that
/// has already excluded `.main` has no null to unwrap: one here means the locator or the caller broke
/// the contract, and a plain `.?` would read whatever word happened to be there in a safety-off build.
pub fn bodyOwner(inst_loc: InstLoc) Air.Inst.Index {
    return inst_loc.owner orelse
        abortCompilation("located {s} body without an owner", .{@tagName(inst_loc.body_kind)});
}
/// Re-fetch the owner body (called after the appends; the offset handle stays valid across
/// them). The main body has no container: convert its live slice
/// at the borrow point (no append happens inside this call, so the conversion is exact).
pub fn bodyContaining(sema: *const Sema, inst_loc: InstLoc) BodyRef {
    switch (inst_loc.body_kind) {
        .main => return bodyRefFromSlice(sema, airViewOf(sema).getMainBody()),
        .block_body, .loop_body, .inline_body => return containerBody(sema, bodyOwner(inst_loc)),
        .then_body => return condArmOf(sema, bodyOwner(inst_loc), .then_body),
        .else_body => return condArmOf(sema, bodyOwner(inst_loc), .else_body),
        .case_body => return switchArmOf(sema, bodyOwner(inst_loc), inst_loc.case_idx) orelse
            abortCompilation("switch case body missing for a located arm", .{}),
        .switch_else_body => return switchArmOf(sema, bodyOwner(inst_loc), null) orelse
            abortCompilation("switch else body missing for a located arm", .{}),
        .cleanup_body => return cleanupBodyOf(sema, bodyOwner(inst_loc)),
        .try_body => abortCompilation("try body is not a located instruction body", .{}),
    }
}
/// Re-point a cleanup at a replacement member list. The members are appended (the old ones stay
/// behind, orphaned, exactly as a rewritten container body leaves its old payload behind) and the
/// site's own payload is re-pointed at the new range. That write is an in-place word pair below any
/// `AirSnapshot` extra length, so a rollback restores the previous range by restoring the prefix --
/// which is why the pair belongs to the instruction instead of a table beside the AIR. The site
/// itself is never turned into a no-op afterwards: `replaceZInstWithNoOp` only rewrites the drive z
/// instructions, and every expansion runs before the emitter reads the payload.
pub fn writeCleanupBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    // The offset is a value, so it can be taken before the append that may move the store.
    const off: u32 = @intCast(sema.air_extra.items.len);
    try sema.air_extra.ensureUnusedCapacity(gpa, replacement.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
    // After the append: the setter takes the live list, never a slice taken before it.
    const payload = dataOf(sema, owner).ty_pl.payload;
    Air.setZCallCleanupRange(&sema.air_extra, payload, .{ .off = off, .len = @intCast(replacement.len) });
}
/// Write back one arm of a switch: the whole payload is re-serialized (hint bags copied verbatim,
/// every case's items and ranges, the replaced arm at its new length, the else body last), then the
/// instruction's payload is re-pointed and the old payload left orphaned. A body sits inline in
/// front of every arm that follows it, so a rewrite that changed one body's length cannot be
/// patched in place. The reservation is taken before anything is borrowed, and every append after
/// it is AssumeCapacity, so the source words stay put while the new payload is written.
/// `body_kind` must name a switch body (`.case_body` or `.switch_else_body`); any other kind is a
/// caller bug and fails loud before the payload is touched.
pub fn writeSwitchBody(
    sema: *Sema,
    owner: Air.Inst.Index,
    body_kind: BodyKind,
    case_idx: u32,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    switch (body_kind) {
        .case_body, .switch_else_body => {},
        else => abortCompilation("switch body kind expected", .{}),
    }
    // The view copies the extra table's pointer and length, so it is only good until something can
    // move that store: the sizing walk below is read-only, and the writing walk re-derives the view
    // after the reservation. Every append after that is AssumeCapacity, so the store stays put.
    const view = airViewOf(sema);
    const unwrapped = view.unwrapSwitch(owner);
    // The bag count is `Air.SwitchBr`'s layout rule (ten prongs of three bits per word, the else
    // prong last), shared with `Air.UnwrappedSwitch`, `Air.Legalize` and the front end's writer: a
    // second copy here would drift the moment the packing changed.
    const hint_bag_count: usize = Air.SwitchBr.hintBagCount(unwrapped.cases_len);
    // One walk to size the reservation and find the arm being replaced, a second to write.
    var rebuilt_words: usize = @typeInfo(Air.SwitchBr).@"struct".fields.len +
        hint_bag_count + unwrapped.else_body_len;
    var replaced_old_len: ?usize = null;
    var case_iter = unwrapped.iterateCases();
    while (case_iter.next()) |switch_case| {
        rebuilt_words += @typeInfo(Air.SwitchBr.Case).@"struct".fields.len +
            switch_case.items.len + switch_case.ranges.len * 2 + switch_case.body.len;
        if (body_kind == .case_body and switch_case.idx == case_idx) replaced_old_len = switch_case.body.len;
    }
    if (body_kind == .switch_else_body) replaced_old_len = unwrapped.else_body_len;
    const old_len = replaced_old_len orelse abortCompilation("switch arm to rewrite was not found", .{});
    try sema.air_extra.ensureUnusedCapacity(gpa, rebuilt_words - old_len + replacement.len);
    // Every append below is AssumeCapacity against that reservation, so none of them can move the
    // store again; the view is still re-derived, because the reservation itself may have.
    const rebuilt_view = airViewOf(sema);
    const rebuilt = rebuilt_view.unwrapSwitch(owner);
    // The branch count does not change, so every packed weight still names the same edge.
    const hints = rebuilt_view.extra.items[rebuilt.branch_hints_start..][0..hint_bag_count];
    const new_payload = sema.addExtraAssumeCapacity(Air.SwitchBr{
        .cases_len = rebuilt.cases_len,
        .else_body_len = @intCast(if (body_kind == .switch_else_body) replacement.len else rebuilt.else_body_len),
    });
    for (hints) |bag| sema.air_extra.appendAssumeCapacity(bag);
    var write_iter = rebuilt.iterateCases();
    while (write_iter.next()) |switch_case| {
        const body = if (body_kind == .case_body and switch_case.idx == case_idx)
            replacement
        else
            switch_case.body;
        _ = sema.addExtraAssumeCapacity(Air.SwitchBr.Case{
            .items_len = @intCast(switch_case.items.len),
            .ranges_len = @intCast(switch_case.ranges.len),
            .body_len = @intCast(body.len),
        });
        for (switch_case.items) |item| sema.air_extra.appendAssumeCapacity(@intFromEnum(item));
        for (switch_case.ranges) |range| {
            sema.air_extra.appendAssumeCapacity(@intFromEnum(range[0]));
            sema.air_extra.appendAssumeCapacity(@intFromEnum(range[1]));
        }
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
    }
    const else_body = if (body_kind == .switch_else_body) replacement else write_iter.elseBody();
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
    setPayload(sema, owner, new_payload);
}
/// Write back the owner body (new payload re-pointed, old body orphaned; cond arms
/// rebuild the whole payload, body order then->else unchanged; a switch arm re-serializes the
/// whole switch payload; a cleanup re-points its site). `replacement` must be an owned list (a
/// caller-built buffer or a stack literal), not a slice of `air_extra`: every arm appends it after
/// a growth.
pub fn writeBodyAt(sema: *Sema, location: InstLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var writer = AirWriter{ .sema = sema };
    switch (location.body_kind) {
        .cleanup_body => {
            try writeCleanupBody(sema, bodyOwner(location), replacement);
            return;
        },
        .case_body, .switch_else_body => {
            try writeSwitchBody(sema, bodyOwner(location), location.body_kind, location.case_idx, replacement);
            return;
        },
        .main => {
            try writer.setMainBody(replacement);
            return;
        },
        .block_body, .loop_body, .inline_body => {
            try writeContainerBody(sema, bodyOwner(location), replacement);
            return;
        },
        .then_body, .else_body => {},
        // `singleBodyWindow` does not reach a try body, so the locator never names one; if a
        // later walker widens the search it must also teach this write-back the try payload shape
        // rather than silently rewriting it as a block.
        .try_body => abortCompilation("try body is not a located instruction body", .{}),
    }
    const owner = bodyOwner(location);
    const extra_idx = dataOf(sema, owner).pl_op.payload;
    const view = airViewOf(sema);
    const cond_extra = view.extraData(Air.CondBr, extra_idx);
    // Reserve the header plus both arms before borrowing anything from air_extra. A slice
    // taken before this reservation would dangle once the array grows, and reading it back
    // would splice freed memory into the body (debug fills freed memory with 0xAA, an
    // instruction index that names nothing). The lengths are values, so sizing the
    // reservation needs no borrow, and every append after it is AssumeCapacity.
    const hints = cond_extra.data.branch_hints;
    const old_then_len: usize = cond_extra.data.then_body_len;
    const old_else_len: usize = cond_extra.data.else_body_len;
    const in_then = location.body_kind == .then_body;
    const new_then_len: usize = if (in_then) replacement.len else old_then_len;
    const new_else_len: usize = if (in_then) old_else_len else replacement.len;
    try sema.air_extra.ensureUnusedCapacity(
        gpa,
        @typeInfo(Air.CondBr).@"struct".fields.len + new_then_len + new_else_len,
    );
    const other_arm: BodyRef = if (in_then)
        borrowBody(sema, cond_extra.end + old_then_len, @intCast(old_else_len))
    else
        borrowBody(sema, cond_extra.end, @intCast(old_then_len));
    // Derived after the last growth below none follows: every append from here is
    // AssumeCapacity against the reservation above, which cannot move the store, so these
    // immediates stay exact (see BodyRef held_slice).
    const then_arm: []const Air.Inst.Index = if (in_then) replacement else other_arm.get();
    const else_arm: []const Air.Inst.Index = if (in_then) other_arm.get() else replacement;
    const new_cond_extra = sema.addExtraAssumeCapacity(Air.CondBr{
        .then_body_len = @intCast(then_arm.len),
        .else_body_len = @intCast(else_arm.len),
        .branch_hints = hints,
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm));
    setPayload(sema, owner, new_cond_extra);
}
/// Splice the owner body (insert items after pos; main body, block/loop/inlined bodies, cond
/// arms, switch cases and the switch else body, cleanups -- the bodies `bodyContaining` answers).
pub fn spliceAtLoc(sema: *Sema, location: InstLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var rebuilt_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer rebuilt_body.deinit(gpa);
    var owner_scan = bodyContaining(sema, location).cursor();
    var inserted = false;
    while (owner_scan.next()) |member| {
        const k = owner_scan.pos - 1;
        try rebuilt_body.append(gpa, member);
        if (k == location.pos) {
            try rebuilt_body.appendSlice(gpa, items);
            inserted = true;
        }
    }
    // The locator handed over this instruction moments ago and nothing rewrites a body in
    // between, so a position that no member matches means that contract broke. Writing the body
    // back without the expansion would drop a drive (the task stays suspended) or a spawn (the
    // child never starts) in silence, which is the one outcome the pass must never produce.
    if (!inserted) abortCompilation("splice position not in its body", .{});
    try writeBodyAt(sema, location, rebuilt_body.items);
}
/// Clean up an unlowered z instruction (unused void -> dbg no-op).
pub fn replaceZInstWithNoOp(sema: *Sema, z_inst: Air.Inst.Index) void {
    const live_tags = sema.air_instructions.items(.tag);
    const live_datas = sema.air_instructions.items(.data);
    live_tags[@intFromEnum(z_inst)] = .dbg_empty_stmt;
    live_datas[@intFromEnum(z_inst)] = .{ .no_op = {} };
}
