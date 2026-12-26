//! Instruction location and write-back in the lowering pass.
//!
//! The locatable body set is `TagSets.body_host`: every source container body (block/loop, cond
//! arms, switch arms, try error bodies, inlined bodies) plus the cancel cleanup hosted by a
//! `z_call` site. Each host's body is read and written through its own payload shape (blocks and
//! inlined blocks, the try and try_ptr headers, the switch case table, the condition arms, and the
//! site's cleanup range), and both walkers must reach exactly this set, which
//! `check-body-container-lockstep.py` derives from `TagSets.body_host` rather than from a list an
//! author maintains.
//!
//! Read-only up to `writeBodyAt`: locating hands out `InstLoc` values (plain offsets and enums),
//! never a body slice, so a caller may append either AIR table between the location and the
//! write-back that consumes it.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const InstWriter = @import("./InstWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstView = @import("./InstView.zig");
const TagSets = @import("./TagSets.zig");
const BodyKey = BodyTree.BodyKey;
const BodyKind = BodyTree.BodyKind;
const BodyRef = AirView.BodyRef;
const abortCompilation = FailureChannel.abortCompilation;

/// Where one AIR instruction sits: which body holds it, and where in that body. `owner` is the
/// instruction that holds the body -- a container, or the `z_call` a cancel cleanup belongs to --
/// and null only for the main body; `body_kind` says which of that owner's bodies it is, and the
/// key names the case of a switch arm. Owner and key are `BodyTree`'s own pair (`BodyInfo` encodes
/// its tables with the same two fields), so the locator and the body tree cannot number the same
/// arm differently.
const InstLoc = @This();

owner: ?Air.Inst.Index,
body_kind: BodyKind,
/// The second identifier a body's kind may need, and the only one a switch arm needs: `case_idx`
/// names a case, `.none` the else body. Every other kind carries `.none`, so a reader that asks
/// for the wrong key fails loud instead of reading case 0 (`BodyKey` states the rule).
key: BodyKey,
/// Index of the member inside the body `owner`/`body_kind` names, never a global instruction or
/// emission position: `EmissionOrder.pos_of` answers that other question, and `spliceAtLoc`/
/// `writeBodyAt` consume this one.
pos: usize,

/// Whether two located members sit in the same body (a cleanup is identified by its site, a
/// switch arm by the case it belongs to). `pos` is the difference the caller is usually asking
/// about, so it stays out.
pub fn sameBody(lhs: InstLoc, rhs: InstLoc) bool {
    return lhs.owner == rhs.owner and lhs.body_kind == rhs.body_kind and
        std.meta.eql(lhs.key, rhs.key);
}

/// Which z instruction family a search looks for: `.drive` = the resume/cancel pair (the drive
/// layer), `.spawn` = z_spawn. `z_yield` and `z_call` are found by their own walks, not through this
/// enum.
const ExpansionKind = enum { drive, spawn };

fn needsExpansionTag(expansion_kind: ExpansionKind, inst_tag: Air.Inst.Tag) bool {
    return switch (expansion_kind) {
        .drive => inst_tag == .z_resume or inst_tag == .z_cancel,
        .spawn => inst_tag == .z_spawn,
    };
}

/// One step of the body recursion in this file: which body a member list is, and who owns it. The
/// hosting fields travel down the recursion instead of being recovered by a second walk, so the
/// search for "the next z instruction" hands its caller the location, and the two walks that ask
/// "where does this sit" cannot disagree about a body's identity.
const Walk = struct {
    /// The owner whose body this is; `null` only for the main body.
    owner: ?Air.Inst.Index,
    body_kind: BodyKind,
    /// Names the arm when `body_kind` is `.case_body`; `.none` for every other kind, never
    /// case 0 by default (`BodyKey` states the rule).
    key: BodyKey,
};

/// The hosting fields of the main body: no owner, and no body of it is keyed.
fn mainBodyWalk() Walk {
    return .{ .owner = null, .body_kind = .main, .key = .none };
}

/// A child body's hosting fields. `key` is the case index for a switch arm and `.none` for every
/// other body; a key handed to an owner without arms is a caller bug, so it fails loud here rather
/// than becoming a case number no reader expects.
fn childWalk(owner: Air.Inst.Index, owner_tag: Air.Inst.Tag, body_kind: BodyKind, key: BodyKey) Walk {
    const keyed = switch (key) {
        .none => false,
        .case_idx => true,
    };
    const holds_arms = TagSets.isSwitchTag(owner_tag);
    if (keyed != (body_kind == .case_body) or (keyed and !holds_arms))
        abortCompilation("body key disagrees with the body it names: owner_tag={s} kind={s} keyed={}", .{
            @tagName(owner_tag), @tagName(body_kind), keyed,
        });
    return .{ .owner = owner, .body_kind = body_kind, .key = key };
}

/// One located z instruction: the instruction itself and where it sits. Both halves come from the
/// same descent, so a caller never recovers the position by a second walk -- that duplicate is what
/// `TaskDrive.expand`/`TaskSpawn.expand` would otherwise run per site, and it is the one walk the
/// compiler cannot check for agreeing with this one.
const LocatedExpansion = struct {
    /// The z instruction to expand.
    target: Air.Inst.Index,
    /// The body that holds it, and the member's index inside that body.
    inst_loc: InstLoc,
};

/// Recursively DFS for the next z instruction of `expansion_kind` whose expansion has not already
/// failed, and say where it sits. Reaches the main body, block/loop bodies, inlined bodies
/// (`.dbg_inline_block`, where z instructions carried in by an `inline fn` live), both cond arms,
/// every switch arm (each case and the else body), and the cancel cleanup of every `z_call`;
/// depth capped at the body tree's own nesting limit, conservatively answering nothing past the
/// cap. Read-only, no appends, so a caller may append between this call and the write-back.
pub fn locateNextExpansion(
    sema: *const Sema,
    expansion_kind: ExpansionKind,
    failed_expansions: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) ?LocatedExpansion {
    const main_body = AirView.mainBodyRef(sema);
    return locateNextExpansionRec(sema, main_body.get(), mainBodyWalk(), expansion_kind, failed_expansions, 0);
}

fn locateNextExpansionRec(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    hosting: Walk,
    expansion_kind: ExpansionKind,
    failed_expansions: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    depth: usize,
) ?LocatedExpansion {
    // The body-tree walk admits nesting up to max_body_nesting, so the search has to reach at
    // least as deep: a z instruction the search never visits leaves the emitter a body it would have
    // carried, which reads as "no lowering path claimed this shape". Past the walker's own limit
    // an unlowered instruction still fails, so the cap stays as a guard rather than disappearing.
    if (depth > BodyTree.max_body_nesting) return null;
    const tags = sema.air_instructions.items(.tag);
    for (body, 0..) |inst, pos| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (needsExpansionTag(expansion_kind, inst_tag) and !failed_expansions.contains(inst)) {
            return .{
                .target = inst,
                .inst_loc = .{ .owner = hosting.owner, .body_kind = hosting.body_kind, .key = hosting.key, .pos = pos },
            };
        }
        if (inst_tag == .cond_br) {
            const cond = InstView.payloadAs(sema, inst, .pl_op_cond_br);
            if (locateNextExpansionRec(
                sema,
                cond.then_body.get(),
                childWalk(inst, inst_tag, .then_body, .none),
                expansion_kind,
                failed_expansions,
                depth + 1,
            )) |found| {
                return found;
            }
            if (locateNextExpansionRec(
                sema,
                cond.else_body.get(),
                childWalk(inst, inst_tag, .else_body, .none),
                expansion_kind,
                failed_expansions,
                depth + 1,
            )) |found| {
                return found;
            }
        } else if (TagSets.isSwitchTag(inst_tag)) {
            // A switch arm is a body like a cond arm: the emitter lowers every case and the else
            // body, so the expansions have to reach them too, or their z instructions survive
            // unlowered and the emitter is handed a body it would have carried.
            // The case bodies trail the switch payload; the decoded case handle checks each body
            // window against the live table, so a length that runs past it aborts here instead of
            // recursing into words outside the table.
            const switch_payload = InstView.payloadAs(sema, inst, .pl_op_switch);
            var case_iter = switch_payload.cases.caseCursor();
            while (case_iter.next()) |switch_case| {
                const arm = childWalk(inst, inst_tag, .case_body, .{ .case_idx = switch_case.index });
                if (locateNextExpansionRec(
                    sema,
                    switch_case.body.get(),
                    arm,
                    expansion_kind,
                    failed_expansions,
                    depth + 1,
                )) |found| {
                    return found;
                }
            }
            if (locateNextExpansionRec(
                sema,
                switch_payload.cases.elseBody().get(),
                childWalk(inst, inst_tag, .switch_else_body, .none),
                expansion_kind,
                failed_expansions,
                depth + 1,
            )) |found| {
                return found;
            }
        } else if (singleBodyWindow(sema, inst)) |window| {
            const child = childWalk(inst, inst_tag, window.body_kind, .none);
            if (locateNextExpansionRec(
                sema,
                window.body.get(),
                child,
                expansion_kind,
                failed_expansions,
                depth + 1,
            )) |found| {
                return found;
            }
        }
    }
    return null;
}

/// Locate any AIR instruction (not only a z instruction) by body and position. A member of the
/// main body is found at the top, every other member through its owner, by the same recursion
/// `locateNextExpansion` uses: one walker keeps the two answers from drifting apart, because the
/// compiler cannot check an if/else chain the way it checks an exhaustive switch.
pub fn locateBody(sema: *const Sema, target: Air.Inst.Index) ?InstLoc {
    // The main body is the one body no owner names, so it is entered with the fields of a walk
    // that never left the function body. Nothing here compares the top-level members itself: the
    // recursion does that for every body it enters, the main body included.
    const main_body = AirView.mainBodyRef(sema);
    return locateInstRec(sema, main_body.get(), target, mainBodyWalk(), 0);
}

fn locateInstRec(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    target: Air.Inst.Index,
    hosting: Walk,
    depth: usize,
) ?InstLoc {
    // Reach has to match the search that handed over the target (locateNextExpansion): a z
    // instruction admitted there but not locatable here refuses a suspend point the emitter would
    // have carried, which looks like a missing shape rather than a depth cap. The nesting limit is
    // counted from the main body exactly as the search counts it.
    if (depth > BodyTree.max_body_nesting) return null;
    // The hosting fields are the ones this body was entered with, so the member is answered for
    // the body it is actually in: the recursion carries them instead of re-deriving them at every
    // return, which is what keeps the two walkers from numbering one body differently.
    for (body, 0..) |member, pos| {
        if (member == target) return .{
            .owner = hosting.owner,
            .body_kind = hosting.body_kind,
            .key = hosting.key,
            .pos = pos,
        };
    }
    const tags = sema.air_instructions.items(.tag);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (inst_tag == .cond_br) {
            const cond = InstView.payloadAs(sema, inst, .pl_op_cond_br);
            if (locateInstRec(
                sema,
                cond.then_body.get(),
                target,
                childWalk(inst, inst_tag, .then_body, .none),
                depth + 1,
            )) |found| {
                return found;
            }
            if (locateInstRec(
                sema,
                cond.else_body.get(),
                target,
                childWalk(inst, inst_tag, .else_body, .none),
                depth + 1,
            )) |found| {
                return found;
            }
        } else if (TagSets.isSwitchTag(inst_tag)) {
            // The write-back re-serializes the whole switch payload, so the location has to say
            // which case it came from.
            const switch_payload = InstView.payloadAs(sema, inst, .pl_op_switch);
            var case_iter = switch_payload.cases.caseCursor();
            while (case_iter.next()) |switch_case| {
                const arm = childWalk(inst, inst_tag, .case_body, .{ .case_idx = switch_case.index });
                if (locateInstRec(
                    sema,
                    switch_case.body.get(),
                    target,
                    arm,
                    depth + 1,
                )) |found| {
                    return found;
                }
            }
            if (locateInstRec(
                sema,
                switch_payload.cases.elseBody().get(),
                target,
                childWalk(inst, inst_tag, .switch_else_body, .none),
                depth + 1,
            )) |found| {
                return found;
            }
        } else if (singleBodyWindow(sema, inst)) |window| {
            const child = childWalk(inst, inst_tag, window.body_kind, .none);
            if (locateInstRec(
                sema,
                window.body.get(),
                target,
                child,
                depth + 1,
            )) |found| {
                return found;
            }
        }
    }
    return null;
}

/// Assert that the instruction a body is named by really owns that body. `bodyOwner` only proves
/// the owner exists, and every arm below picks the extra member by the body's kind, so an owner of
/// the wrong tag reads the neighbouring payload field: a `cond_br` arm read out of `ty_pl` is not
/// the arm (the two members overlap), and `unwrapSwitch` answers `unreachable` upstream, which is UB
/// in a safety-off build. A mismatch is a caller bug, so it fails loud with the tag that disagreed
/// before any payload is touched.
fn assertOwnerTag(sema: *const Sema, owner: Air.Inst.Index, expected: []const Air.Inst.Tag, body_kind: BodyKind) void {
    const got = AirView.tagOf(sema, owner);
    for (expected) |want| {
        if (got == want) return;
    }
    abortCompilation("a {s} body needs a {s} owner, found {s}: owner={d}", .{
        @tagName(body_kind), @tagName(expected[0]), @tagName(got), @intFromEnum(owner),
    });
}

/// Assert that a switch body's owner is one of the two switch tags. The pair lives in
/// `TagSets.isSwitchTag`, the same predicate every walk that expands a switch arm asks, so a
/// call-site list cannot drift from the expansion logic.
fn assertSwitchOwner(sema: *const Sema, owner: Air.Inst.Index, body_kind: BodyKind) void {
    const got = AirView.tagOf(sema, owner);
    if (TagSets.isSwitchTag(got)) return;
    abortCompilation("a {s} body needs a switch_br or loop_switch_br owner, found {s}: owner={d}", .{
        @tagName(body_kind), @tagName(got), @intFromEnum(owner),
    });
}

/// cond arm read/write (symmetric: read arm slices / write back the whole cond payload;
/// hints kept). Returns an offset handle: the arm stays readable across later appends.
///
/// Only `.then_body` and `.else_body` name an arm here. A single `BodyKind` also names bodies a
/// `cond_br` cannot own, so the wrong kind aborts rather than silently reading the else arm.
fn condArmOf(sema: *const Sema, owner: Air.Inst.Index, body_kind: BodyKind) BodyRef {
    assertOwnerTag(sema, owner, &.{.cond_br}, body_kind);
    const cond = InstView.payloadAs(sema, owner, .pl_op_cond_br);
    // The kind switch is the only place an arm is chosen, so a kind outside this pair aborts before
    // the payload is read. `unreachable` is not an option anywhere in this pass: a release build
    // makes it undefined behaviour, and the guard that would have caught it is optimized away.
    return switch (body_kind) {
        .then_body => cond.then_body,
        .else_body => cond.else_body,
        .main, .block_body, .loop_body, .try_body, .case_body, .switch_else_body, .inline_body, .cleanup_body => abortCompilation("cond_br arm body kind expected, found {s}", .{@tagName(body_kind)}),
    };
}

/// Body window of the single body a body host owns.
///
/// This is the one place that knows the set of single-body hosts, their body kind and their extra
/// layouts: `dbg_inline_block` is the slot z instructions travel in when an `inline fn` is inlined
/// into a caller, and its extra is `DbgInlineBlock{func, body_len}` rather than `Block{body_len}` -
/// one word more. A switch is a multi-body container whose arms are read one case at a time
/// (`BodyTree.switchArmOf`), so it stays out of this helper. The try family (`try`/`try_cold`
/// carrying an `Air.Try` header and `try_ptr`/`try_ptr_cold` an `Air.TryPtr` header) owns its error
/// body as the trailing window. A `z_call` owns its cancel cleanup through
/// `ZCall.cleanup_off/len`; an empty range means it hosts no body and the helper answers null.
///
/// `InstView.childBodies` answers the same "which bodies does this host own" for the same tags, and
/// `BodyTree.bodyRefById` answers it for every body it tabled. This helper exists because it is the
/// one that also names the kind, and because it runs on ordinary function bodies, before any body
/// tree exists; switch arms delegate to `BodyTree` because that read needs the case table.
const SingleBodyWindow = struct { body_kind: BodyKind, body: AirView.BodyRef };

fn singleBodyWindow(sema: *const Sema, inst: Air.Inst.Index) ?SingleBodyWindow {
    const inst_tag = AirView.tagOf(sema, inst);
    switch (inst_tag) {
        .block, .loop => {
            const body = InstView.payloadAs(sema, inst, .ty_pl_block).body;
            return .{ .body_kind = if (inst_tag == .loop) .loop_body else .block_body, .body = body };
        },
        .dbg_inline_block => {
            const body = InstView.payloadAs(sema, inst, .ty_pl_dbg_inline_block).body;
            return .{ .body_kind = .inline_body, .body = body };
        },
        .@"try", .try_cold => {
            const body = InstView.payloadAs(sema, inst, .pl_op_try).body;
            return .{ .body_kind = .try_body, .body = body };
        },
        .try_ptr, .try_ptr_cold => {
            const body = InstView.payloadAs(sema, inst, .ty_pl_try_ptr).body;
            return .{ .body_kind = .try_body, .body = body };
        },
        .z_call => {
            const body = InstView.payloadAs(sema, inst, .ty_pl_z_call).cleanup orelse return null;
            return .{ .body_kind = .cleanup_body, .body = body };
        },
        else => return null,
    }
}

/// Members of the single body a body host owns: `block`, `loop`, `inline_block`, a try's error
/// body or the cancel cleanup of a `z_call`. The kinds are the closed set `singleBodyWindow`
/// accepts; every other owner reads its body through its own arm (cond arms, switch arms).
fn singleBodyHost(sema: *const Sema, inst: Air.Inst.Index) BodyRef {
    const window = singleBodyWindow(sema, inst) orelse abortCompilation("single-body container expected", .{});
    return window.body;
}

/// Write back the single body a body host owns (new payload re-pointed, old body orphaned). The
/// inline form keeps its `func`: it names the function the body came from for debug info, and
/// `InstWriter.replaceInlineBody` carries it into the new record. The block and loop forms share
/// `AirWriter.setBlockBody`; the try forms share `InstWriter.replaceTryBody` (`Air.Try` or
/// `Air.TryPtr` header plus body); every encoder asserts that the replacement is caller-owned before
/// the reservation can move it. A cancel cleanup re-points the owning site's `ZCall.cleanup_off/len`;
/// that pair lives below any snapshot extra length, so a rollback restores the old range by
/// restoring the prefix.
fn writeSingleBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const owner_tag = AirView.tagOf(sema, owner);
    switch (owner_tag) {
        .dbg_inline_block => return InstWriter.replaceInlineBody(sema, owner, replacement),
        .z_call => return InstWriter.setZCallCleanup(sema, owner, replacement),
        .block, .loop => return AirWriter.setBlockBody(sema, owner, replacement),
        .@"try", .try_cold, .try_ptr, .try_ptr_cold => return InstWriter.replaceTryBody(sema, owner, replacement),
        else => abortCompilation("single-body host expected, found {s}: owner={d}", .{
            @tagName(owner_tag), @intFromEnum(owner),
        }),
    }
}

/// The container a located body belongs to. `InstLoc.owner` is null for `.main` only, so a caller that
/// has already excluded `.main` has no null to unwrap: one here means the locator or the caller broke
/// the contract, and a plain `.?` would read whatever word happened to be there in a safety-off build.
fn bodyOwner(inst_loc: InstLoc) Air.Inst.Index {
    return inst_loc.owner orelse
        abortCompilation("located {s} body without an owner", .{@tagName(inst_loc.body_kind)});
}

/// The case index a located switch arm names. `.switch_else_body` carries `.none` -- the else prong
/// is not a case -- so the two are told apart here rather than at every reader.
fn switchCaseOf(inst_loc: InstLoc) ?u32 {
    return switch (inst_loc.key) {
        .case_idx => |case_idx| case_idx,
        .none => null,
    };
}

/// The owner body a located body belongs to, re-fetched after the appends (the offset handle stays
/// valid across them). Every arm delegates the payload read to the one helper that owns it: the
/// switch arm reads through `BodyTree` because its case table is stated there (`switchArmOf`), and
/// the rest through this file, which is the only place that knows the headers of a single-body host
/// and a cond arm.
pub fn bodyContaining(sema: *const Sema, inst_loc: InstLoc) BodyRef {
    switch (inst_loc.body_kind) {
        .main => {
            // The main body has no container: its reserved header names the same range, checked
            // before the handle is built.
            return AirView.mainBodyRef(sema);
        },
        .block_body, .loop_body, .inline_body, .cleanup_body, .try_body => return singleBodyHost(sema, bodyOwner(inst_loc)),
        .then_body, .else_body => return condArmOf(sema, bodyOwner(inst_loc), inst_loc.body_kind),
        .case_body, .switch_else_body => {
            const owner = bodyOwner(inst_loc);
            assertSwitchOwner(sema, owner, inst_loc.body_kind);
            const case_idx = switchCaseOf(inst_loc);
            return BodyTree.switchArmOf(sema, owner, case_idx) orelse abortCompilation(
                "a located {s} names an arm the switch does not have: owner={d} case_idx={?d}",
                .{ @tagName(inst_loc.body_kind), @intFromEnum(owner), case_idx },
            );
        },
    }
}

/// Write back one arm of a switch. `body_kind` must name a switch body (`.case_body` or
/// `.switch_else_body`) and `case_idx` must be the arm that body names: `null` for the else prong, a
/// case index for a case prong. Any other pairing is a caller bug and fails loud before the payload
/// is touched; `InstWriter.replaceSwitchArm` then rebuilds the whole case table from the typed
/// payload.
fn writeSwitchBody(
    sema: *Sema,
    owner: Air.Inst.Index,
    body_kind: BodyKind,
    case_idx: ?u32,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    switch (body_kind) {
        .case_body => if (case_idx == null) abortCompilation(
            "a switch case body needs its case index: owner={d}",
            .{@intFromEnum(owner)},
        ),
        .switch_else_body => if (case_idx) |idx| abortCompilation(
            "the switch else body has no case index: owner={d} case_idx={d}",
            .{ @intFromEnum(owner), idx },
        ),
        .main, .block_body, .loop_body, .then_body, .else_body, .try_body, .inline_body, .cleanup_body => abortCompilation("switch body kind expected, found {s}", .{@tagName(body_kind)}),
    }
    assertSwitchOwner(sema, owner, body_kind);
    return InstWriter.replaceSwitchArm(sema, owner, case_idx, replacement);
}

/// Write back the owner body (new payload re-pointed, old body orphaned; cond arms
/// rebuild the whole payload, body order then->else unchanged; a switch arm re-serializes the
/// whole switch payload; a cleanup re-points its site). `replacement` must be an owned list (a
/// caller-built buffer or a stack literal), not a slice of `air_extra`: every arm appends it after
/// a growth.
pub fn writeBodyAt(sema: *Sema, location: InstLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    switch (location.body_kind) {
        .main => {
            var writer: AirWriter = .{ .sema = sema };
            try writer.setMainBody(replacement);
            return;
        },
        .block_body, .loop_body, .inline_body, .cleanup_body, .try_body => {
            return writeSingleBody(sema, bodyOwner(location), replacement);
        },
        .then_body, .else_body => return writeCondArmBody(sema, bodyOwner(location), location, replacement),
        .case_body, .switch_else_body => {
            return writeSwitchBody(sema, bodyOwner(location), location.body_kind, switchCaseOf(location), replacement);
        },
    }
}

/// Write back one cond arm. Both arms are re-serialized because the replaced one sits inline in
/// front of the other; `InstWriter.replaceCondArm` copies the untouched arm out of the old payload
/// before the reservation can move it.
fn writeCondArmBody(sema: *Sema, owner: Air.Inst.Index, location: InstLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    assertOwnerTag(sema, owner, &.{.cond_br}, location.body_kind);
    return InstWriter.replaceCondArm(sema, owner, location.body_kind == .then_body, replacement);
}

/// Splice the owner body (insert items after pos; main body, block/loop/inlined bodies, cond
/// arms, switch cases and the switch else body, cleanups -- the bodies `bodyContaining` answers).
pub fn spliceAtLoc(sema: *Sema, location: InstLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var rebuilt_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer rebuilt_body.deinit(gpa);
    // The loop form of the offset handle: each `next()` re-derives the base, so the appends into
    // the caller-built list below cannot dangle the iteration.
    var owner_scan = bodyContaining(sema, location).cursor();
    var inserted = false;
    while (owner_scan.next()) |member| {
        // `next` advanced past the member it just returned, so this is that member's index.
        const pos = owner_scan.memberIndex();
        try rebuilt_body.append(gpa, member);
        if (pos == location.pos) {
            try rebuilt_body.appendSlice(gpa, items);
            inserted = true;
        }
    }
    // The locator handed over this instruction moments ago and nothing rewrites a body in
    // between, so a position that no member matches means that contract broke. Writing the body
    // back without the expansion would drop a drive (the task stays suspended) or a spawn (the
    // child never starts) in silence, which is the one outcome the pass must never produce.
    if (!inserted) abortCompilation("splice position {d} not in its body (len={d})", .{
        location.pos, rebuilt_body.items.len,
    });
    try writeBodyAt(sema, location, rebuilt_body.items);
}

/// Retire a z instruction whose expansion has been spliced in front of it: the slot becomes a
/// no-op, so the emitter never meets a frontend z tag. The *expansion* is the splice; leaving the
/// tag in place is what the diagnostics would report as an unlowered z instruction, so the two
/// calls belong together (`TaskDrive.expandResume`/`expandCancel`).
///
/// The tag and its payload word are written through `InstWriter`/`AirWriter`, the write point for
/// both tables: a direct write here would be the one mutation the borrow and view gates cannot see.
pub fn replaceZWithNoOp(sema: *Sema, z_inst: Air.Inst.Index) void {
    InstWriter.setTag(sema, z_inst, .dbg_empty_stmt);
    InstWriter.setData(sema, z_inst, .no_op, {});
}

test "an expansion kind names one z instruction family" {
    // `.drive` is the resume/cancel pair, `.spawn` is `z_spawn`: the two loops select their sites
    // through this answer, so a tag folded into both (or dropped from both) changes which
    // instructions are expanded without changing anything a body-level assertion can see.
    try std.testing.expect(needsExpansionTag(.drive, .z_resume));
    try std.testing.expect(needsExpansionTag(.drive, .z_cancel));
    try std.testing.expect(!needsExpansionTag(.drive, .z_spawn));
    try std.testing.expect(!needsExpansionTag(.drive, .z_yield));
    try std.testing.expect(needsExpansionTag(.spawn, .z_spawn));
    try std.testing.expect(!needsExpansionTag(.spawn, .z_resume));
    try std.testing.expect(!needsExpansionTag(.spawn, .z_cancel));
    try std.testing.expect(!needsExpansionTag(.spawn, .z_task));
}

test "two locations share a body only with the same owner, kind and key" {
    // `TaskSpawn.expandSpawn` asks this to decide whether the alloc, the carrier call and the z
    // instruction may be spliced into one body, so a difference in any of the three fields has to
    // answer "no body holds both". The switch key is the field with no default: two cases of one
    // switch are two bodies, and a case must never be mistaken for case 0 by absence (`BodyKey`).
    const container: Air.Inst.Index = @enumFromInt(7);
    const then_arm: InstLoc = .{ .owner = container, .body_kind = .then_body, .key = .none, .pos = 0 };
    const else_arm: InstLoc = .{ .owner = container, .body_kind = .else_body, .key = .none, .pos = 0 };
    const case_zero: InstLoc = .{ .owner = container, .body_kind = .case_body, .key = .{ .case_idx = 0 }, .pos = 3 };
    const case_one: InstLoc = .{ .owner = container, .body_kind = .case_body, .key = .{ .case_idx = 1 }, .pos = 3 };
    const switch_else: InstLoc = .{ .owner = container, .body_kind = .switch_else_body, .key = .none, .pos = 3 };
    const main_body: InstLoc = .{ .owner = null, .body_kind = .main, .key = .none, .pos = 0 };
    try std.testing.expect(sameBody(then_arm, then_arm));
    try std.testing.expect(!sameBody(then_arm, else_arm));
    try std.testing.expect(!sameBody(case_zero, case_one));
    try std.testing.expect(sameBody(case_one, .{ .owner = container, .body_kind = .case_body, .key = .{ .case_idx = 1 }, .pos = 9 }));
    // The position is not part of the answer: two members of one body still share it.
    try std.testing.expect(!sameBody(case_one, switch_else));
    try std.testing.expect(sameBody(main_body, .{ .owner = null, .body_kind = .main, .key = .none, .pos = 4 }));
    try std.testing.expect(!sameBody(main_body, then_arm));
}

test "a located switch arm names the case the write-back replaces" {
    // `switchCaseOf` is what turns the key back into the index `BodyTree.switchArmOf` matches and
    // `InstWriter.replaceSwitchArm` replaces; a case must answer its own index, the else prong
    // must answer "no case" rather than case 0, and a non-switch body has no case at all.
    const owner: Air.Inst.Index = @enumFromInt(3);
    try std.testing.expectEqual(@as(?u32, 5), switchCaseOf(.{ .owner = owner, .body_kind = .case_body, .key = .{ .case_idx = 5 }, .pos = 0 }));
    try std.testing.expectEqual(@as(?u32, null), switchCaseOf(.{ .owner = owner, .body_kind = .switch_else_body, .key = .none, .pos = 0 }));
    try std.testing.expectEqual(@as(?u32, null), switchCaseOf(.{ .owner = owner, .body_kind = .block_body, .key = .none, .pos = 0 }));
}
