//! Instruction location and write-back in the lowering pass.
//!
//! The locatable body set is `(TagSets.container - {try, try_cold, try_ptr, try_ptr_cold})
//! ∪ {z_call}`: a try body is not a located instruction body -- its members belong to a path the
//! emitter lays down from the try payload, and a write-back that guessed its header shape would
//! rewrite a body nobody located -- and a cancel cleanup is hosted by the `z_call` site whose
//! cancel arm enters it, not by a value container. Both walkers must reach exactly this set, which
//! `check-body-container-lockstep.py` derives from `TagSets.container` rather than from a list an
//! author maintains.
//!
//! Read-only up to `writeBodyAt`: locating hands out `InstLoc` values (plain offsets and enums),
//! never a body slice, so a caller may append either AIR table between the location and the
//! write-back that consumes it.

// Navigation map (file order; every section banner repeats the name below).
//   Instruction location and write-back
// ==== Instruction location and write-back ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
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
pub const ExpansionKind = enum { drive, spawn };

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
    const holds_arms = owner_tag == .switch_br or owner_tag == .loop_switch_br;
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
pub const LocatedExpansion = struct {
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
    const main_body = AirView.bodyRefFromSlice(sema, AirView.of(sema).getMainBody());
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
    const datas = sema.air_instructions.items(.data);
    const view = AirView.of(sema);
    for (body, 0..) |inst, pos| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (needsExpansionTag(expansion_kind, inst_tag) and !failed_expansions.contains(inst)) {
            return .{
                .target = inst,
                .inst_loc = .{ .owner = hosting.owner, .body_kind = hosting.body_kind, .key = hosting.key, .pos = pos },
            };
        }
        if (inst_tag == .cond_br) {
            const cond_extra = headerOf(sema, Air.CondBr, inst, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = AirView.borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            if (locateNextExpansionRec(sema, then_body.get(), childWalk(inst, inst_tag, .then_body, .none), expansion_kind, failed_expansions, depth + 1)) |found| return found;
            const else_body = AirView.borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            if (locateNextExpansionRec(sema, else_body.get(), childWalk(inst, inst_tag, .else_body, .none), expansion_kind, failed_expansions, depth + 1)) |found| return found;
        } else if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
            // A switch arm is a body like a cond arm: the emitter lowers every case and the else
            // body, so the expansions have to reach them too, or their z instructions survive
            // unlowered and the emitter is handed a body it would have carried.
            assertSwitchHeaderFits(sema, inst);
            var case_iter = view.unwrapSwitch(inst).iterateCases();
            // The case bodies trail the switch payload; borrow them through the same checked handle
            // the body tree uses, so a body length that runs past the table aborts here instead of
            // recursing into a slice that points outside it.
            while (case_iter.next()) |switch_case| {
                const arm = childWalk(inst, inst_tag, .case_body, .{ .case_idx = switch_case.idx });
                const case_body = AirView.bodyRefFromSlice(sema, switch_case.body);
                if (locateNextExpansionRec(sema, case_body.get(), arm, expansion_kind, failed_expansions, depth + 1)) |found| {
                    return found;
                }
            }
            const else_body = AirView.bodyRefFromSlice(sema, case_iter.elseBody());
            if (locateNextExpansionRec(sema, else_body.get(), childWalk(inst, inst_tag, .switch_else_body, .none), expansion_kind, failed_expansions, depth + 1)) |found| {
                return found;
            }
        } else if (inst_tag == .z_call) {
            // A cleanup is entered from the site's cancel arm, so the search reaches its members
            // only through the site. A z instruction inside a `defer` would otherwise stay
            // unexpanded and be refused as unlowered.
            const z_call_payload = headerOf(sema, Air.ZCall, inst, datas[@intFromEnum(inst)].ty_pl.payload).data;
            if (z_call_payload.cleanup_len == 0) continue;
            const cleanup_body = AirView.borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
            const cleanup = childWalk(inst, inst_tag, .cleanup_body, .none);
            if (locateNextExpansionRec(sema, cleanup_body.get(), cleanup, expansion_kind, failed_expansions, depth + 1)) |found| {
                return found;
            }
        } else if (singleBodyWindow(sema, inst)) |window| {
            const child_body = AirView.borrowBody(sema, window.start, window.len);
            const child = childWalk(inst, inst_tag, window.body_kind, .none);
            if (locateNextExpansionRec(sema, child_body.get(), child, expansion_kind, failed_expansions, depth + 1)) |found| {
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
    const main_body = AirView.bodyRefFromSlice(sema, AirView.of(sema).getMainBody());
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
    const datas = sema.air_instructions.items(.data);
    const view = AirView.of(sema);
    for (body) |inst| {
        const inst_tag = tags[@intFromEnum(inst)];
        if (inst_tag == .cond_br) {
            const cond_extra = headerOf(sema, Air.CondBr, inst, datas[@intFromEnum(inst)].pl_op.payload);
            const then_body = AirView.borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            if (locateInstRec(sema, then_body.get(), target, childWalk(inst, inst_tag, .then_body, .none), depth + 1)) |found| return found;
            const else_body = AirView.borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
            if (locateInstRec(sema, else_body.get(), target, childWalk(inst, inst_tag, .else_body, .none), depth + 1)) |found| return found;
        } else if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
            // The write-back re-serializes the whole switch payload, so the location has to say
            // which case it came from.
            assertSwitchHeaderFits(sema, inst);
            var case_iter = view.unwrapSwitch(inst).iterateCases();
            // The case bodies trail the switch payload; borrow them through the same checked handle
            // the body tree uses, so a body length that runs past the table aborts here instead of
            // recursing into a slice that points outside it.
            while (case_iter.next()) |switch_case| {
                const arm = childWalk(inst, inst_tag, .case_body, .{ .case_idx = switch_case.idx });
                const case_body = AirView.bodyRefFromSlice(sema, switch_case.body);
                if (locateInstRec(sema, case_body.get(), target, arm, depth + 1)) |found| return found;
            }
            const else_body = AirView.bodyRefFromSlice(sema, case_iter.elseBody());
            if (locateInstRec(sema, else_body.get(), target, childWalk(inst, inst_tag, .switch_else_body, .none), depth + 1)) |found| return found;
        } else if (inst_tag == .z_call) {
            // The cleanup is a body of the site, entered from its cancel arm: a member's position
            // is its index in the range the site's payload names.
            const z_call_payload = headerOf(sema, Air.ZCall, inst, datas[@intFromEnum(inst)].ty_pl.payload).data;
            if (z_call_payload.cleanup_len == 0) continue;
            const cleanup_body = AirView.borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
            const cleanup = childWalk(inst, inst_tag, .cleanup_body, .none);
            if (locateInstRec(sema, cleanup_body.get(), target, cleanup, depth + 1)) |found| return found;
        } else if (singleBodyWindow(sema, inst)) |window| {
            const child_body = AirView.borrowBody(sema, window.start, window.len);
            const child = childWalk(inst, inst_tag, window.body_kind, .none);
            if (locateInstRec(sema, child_body.get(), target, child, depth + 1)) |found| return found;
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

/// The word count one extra payload header occupies, which decides how far its members start past
/// the offset the instruction names. `Air.SwitchBr`'s header is the two words counted here; the
/// hint bags and case records behind it are `Air.UnwrappedSwitch`'s layout, so a switch checks its
/// header through this count but sizes the rest through that type.
fn headerWords(comptime T: type) usize {
    return @typeInfo(T).@"struct".fields.len;
}

/// Decode one extra header, checked against the live table first. Every header this file reads
/// through `extraData` goes through here: the offset is a word count Sema wrote, and a header past
/// the table would decode the neighbouring payload as a length, whose body then points anywhere.
/// `BodyTree` audits the same reads with `windowFits` because it has a downgrade to spend; the
/// locator has none, so a mismatch is the two layers disagreeing about words and aborts with the
/// instruction that named it.
///
/// The return type is `Air.extraData`'s own anonymous struct rather than a hand-written twin: Zig
/// does not treat two structurally equal anonymous structs as the same type.
fn headerOf(
    sema: *const Sema,
    comptime T: type,
    inst: Air.Inst.Index,
    payload: u32,
) @TypeOf(Air.extraData(undefined, T, payload)) {
    AirView.assertHeaderFits(sema, inst, payload, headerWords(T));
    return AirView.of(sema).extraData(T, payload);
}

/// Prove a switch payload header is inside the live table before `Air.unwrapSwitch` reads it.
///
/// The tag is checked first: `pl_op` is the switch's own union member, and `unwrapSwitch`'s guard
/// against a foreign tag is `unreachable`, which a release build removes. The window covers
/// `Air.SwitchBr`'s two header words only; the hint bags and case records behind it are
/// `Air.UnwrappedSwitch`'s layout, read by its own iterator, which this file does not re-validate.
///
/// Returns nothing on purpose: `Air.UnwrappedSwitch` stores a pointer to the `Air` it was called
/// on, so a helper returning one built from `AirView.of(sema)` would return a pointer into a dead
/// temporary. Callers keep the view in a local and call `view.unwrapSwitch` themselves.
fn assertSwitchHeaderFits(sema: *const Sema, inst: Air.Inst.Index) void {
    const tag = AirView.tagOf(sema, inst);
    if (tag != .switch_br and tag != .loop_switch_br)
        abortCompilation("switch payload expected, found {s}: inst={d}", .{ @tagName(tag), @intFromEnum(inst) });
    AirView.assertHeaderFits(sema, inst, AirView.dataOf(sema, inst).pl_op.payload, headerWords(Air.SwitchBr));
}

/// cond arm read/write (symmetric: read arm slices / write back the whole cond payload;
/// hints kept). Returns an offset handle: the arm stays readable across later appends.
///
/// Only `.then_body` and `.else_body` name an arm here. A single `BodyKind` also names bodies a
/// `cond_br` cannot own, so the wrong kind aborts rather than silently reading the else arm.
fn condArmOf(sema: *const Sema, owner: Air.Inst.Index, body_kind: BodyKind) BodyRef {
    assertOwnerTag(sema, owner, &.{.cond_br}, body_kind);
    const cond_extra = headerOf(sema, Air.CondBr, owner, AirView.dataOf(sema, owner).pl_op.payload);
    // The kind switch is the only place an arm is chosen, so a kind outside this pair aborts before
    // the payload is read. `unreachable` is not an option anywhere in this pass: a release build
    // makes it undefined behaviour, and the guard that would have caught it is optimized away.
    return switch (body_kind) {
        .then_body => AirView.borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len),
        .else_body => AirView.borrowBody(
            sema,
            cond_extra.end + cond_extra.data.then_body_len,
            cond_extra.data.else_body_len,
        ),
        else => abortCompilation("cond_br arm body kind expected, found {s}", .{@tagName(body_kind)}),
    };
}

/// Body window of the single body a value container owns.
///
/// This is the one place that knows the set of single-body containers, their body kind and their
/// extra layouts: `dbg_inline_block` is the slot z instructions travel in when an `inline fn` is
/// inlined into a caller, and its extra is `DbgInlineBlock{func, body_len}` rather than
/// `Block{body_len}` - one word more. A switch is a multi-body container whose arms are read one
/// case at a time (`BodyTree.switchArmOf`), so it stays out of this helper.
///
/// `AirView.childrenOf` answers the same "which bodies does this container own" for the same three
/// tags, and `BodyTree.bodyRefById` answers it for every host it tabled. This helper exists because
/// it is the one that also names the kind, and because it runs on plain function bodies, before any
/// body tree exists; the switch and cleanup arms delegate to `BodyTree` because those reads depend
/// on nothing the tree owns.
const SingleBodyWindow = struct { body_kind: BodyKind, start: usize, len: u32 };

fn singleBodyWindow(sema: *const Sema, inst: Air.Inst.Index) ?SingleBodyWindow {
    const inst_tag = AirView.tagOf(sema, inst);
    switch (inst_tag) {
        .block, .loop => {
            const extra = headerOf(sema, Air.Block, inst, AirView.dataOf(sema, inst).ty_pl.payload);
            return .{
                .body_kind = if (inst_tag == .loop) .loop_body else .block_body,
                .start = extra.end,
                .len = extra.data.body_len,
            };
        },
        .dbg_inline_block => {
            const extra = headerOf(sema, Air.DbgInlineBlock, inst, AirView.dataOf(sema, inst).ty_pl.payload);
            return .{ .body_kind = .inline_body, .start = extra.end, .len = extra.data.body_len };
        },
        else => return null,
    }
}

/// Members of the single body a value container owns: `block`, `loop` or `inline_block`. The
/// container kinds are the closed set `singleBodyWindow` accepts; every other owner reads its body
/// through its own arm (cond arms, switch arms, cleanup sites).
fn containerBody(sema: *const Sema, inst: Air.Inst.Index) BodyRef {
    const window = singleBodyWindow(sema, inst) orelse abortCompilation("single-body container expected", .{});
    return AirView.borrowBody(sema, window.start, window.len);
}

/// Write back the single body a container instruction owns (new payload re-pointed, old body
/// orphaned). An inlined body's `func` travels with the rewrite: it names the function the body
/// came from for debug info, so dropping it would silently change what the AIR says.
///
/// The `@intCast` into a `u32` body length is the AIR payload's own width (`Air.Block.payload` and
/// `Air.DbgInlineBlock` both hold a `u32` offset), so a longer member list has no representation
/// to truncate into: `air_extra` could not hold one past `maxInt(u32)`.
fn writeContainerBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    if (AirView.tagOf(sema, owner) == .dbg_inline_block) {
        const func = headerOf(sema, Air.DbgInlineBlock, owner, AirView.dataOf(sema, owner).ty_pl.payload).data.func;
        // One reservation for the header and the members: a second growth would move the store
        // between the two appends and leave the header describing a shorter body.
        try sema.air_extra.ensureUnusedCapacity(gpa, headerWords(Air.DbgInlineBlock) + replacement.len);
        const new_extra = sema.addExtraAssumeCapacity(Air.DbgInlineBlock{
            .func = func,
            .body_len = @intCast(replacement.len),
        });
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
        AirView.setPayload(sema, owner, new_extra);
        return;
    }
    try AirView.setBlockBody(sema, owner, replacement);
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
/// switch and cleanup arms read through `BodyTree` because those two payload shapes are stated
/// there (`switchArmOf`/`cleanupBodyOf`), and the rest through this file, which is the only place
/// that knows the headers of a container and a cond arm.
pub fn bodyContaining(sema: *const Sema, inst_loc: InstLoc) BodyRef {
    switch (inst_loc.body_kind) {
        .main => {
            // The main body has no container: convert its live slice at the borrow point (no
            // append happens inside this call, so the conversion is exact).
            return AirView.bodyRefFromSlice(sema, AirView.of(sema).getMainBody());
        },
        .block_body, .loop_body, .inline_body => return containerBody(sema, bodyOwner(inst_loc)),
        .then_body, .else_body => return condArmOf(sema, bodyOwner(inst_loc), inst_loc.body_kind),
        .case_body, .switch_else_body => {
            const owner = bodyOwner(inst_loc);
            assertOwnerTag(sema, owner, &.{ .switch_br, .loop_switch_br }, inst_loc.body_kind);
            const case_idx = switchCaseOf(inst_loc);
            return BodyTree.switchArmOf(sema, owner, case_idx) orelse abortCompilation(
                "a located {s} names an arm the switch does not have: owner={d} case_idx={?d}",
                .{ @tagName(inst_loc.body_kind), @intFromEnum(owner), case_idx },
            );
        },
        .cleanup_body => {
            const owner = bodyOwner(inst_loc);
            assertOwnerTag(sema, owner, &.{.z_call}, inst_loc.body_kind);
            return BodyTree.cleanupBodyOf(sema, owner);
        },
        .try_body => abortTryBodyNotLocatable(),
    }
}

/// The one statement of "a try body is not a located body". Both the read and the write refuse it,
/// and the reason they give has to stay the same one (see the module doc).
fn abortTryBodyNotLocatable() noreturn {
    abortCompilation("try body is not a located instruction body", .{});
}

/// Re-point a cleanup at a replacement member list. The members are appended (the old ones stay
/// behind, orphaned, exactly as a rewritten container body leaves its old payload behind) and the
/// site's own payload is re-pointed at the new range. That write is an in-place word pair below any
/// `AirSnapshot` extra length, so a rollback restores the previous range by restoring the prefix --
/// which is why the pair belongs to the instruction instead of a table beside the AIR. The site
/// itself is never turned into a no-op afterwards: `replaceZWithNoOp` only rewrites the drive z
/// instructions, and every expansion runs before the emitter reads the payload.
///
/// The `@intCast`s into the pair are `Air.ZCall`'s own width (`cleanup_off`/`cleanup_len` are
/// `u32`), so a longer range has no representation to truncate into.
fn writeCleanupBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    assertOwnerTag(sema, owner, &.{.z_call}, .cleanup_body);
    // The pair below is written in place, so an offset outside the table would corrupt the words
    // after it instead of failing at a read. Prove the four header words before the write.
    const payload = AirView.dataOf(sema, owner).ty_pl.payload;
    AirView.assertHeaderFits(sema, owner, payload, headerWords(Air.ZCall));
    // The offset is a value, so it can be taken before the append that may move the store.
    const off: u32 = @intCast(sema.air_extra.items.len);
    try sema.air_extra.ensureUnusedCapacity(gpa, replacement.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
    // After the append: the setter takes the live list, never a slice taken before it.
    Air.setZCallCleanupRange(&sema.air_extra, payload, .{ .off = off, .len = @intCast(replacement.len) });
}

/// Write back one arm of a switch: the whole payload is re-serialized (hint bags copied verbatim,
/// every case's items and ranges, the replaced arm at its new length, the else body last), then the
/// instruction's payload is re-pointed and the old payload left orphaned. A body sits inline in
/// front of every arm that follows it, so a rewrite that changed one body's length cannot be
/// patched in place. The reservation is taken before anything is borrowed, and every append after
/// it is AssumeCapacity, so the source words stay put while the new payload is written.
///
/// `body_kind` must name a switch body (`.case_body` or `.switch_else_body`) and `case_idx` must be
/// the arm that body names: `null` for the else prong, a case index for a case prong. Any other
/// pairing is a caller bug and fails loud before the payload is touched. The `@intCast`s into the
/// `u32` payload words are the AIR's own widths (`Air.SwitchBr` and `.Case` hold `u32` lengths).
fn writeSwitchBody(
    sema: *Sema,
    owner: Air.Inst.Index,
    body_kind: BodyKind,
    case_idx: ?u32,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    switch (body_kind) {
        .case_body => if (case_idx == null) abortCompilation(
            "a switch case body needs its case index: owner={d}",
            .{@intFromEnum(owner)},
        ),
        .switch_else_body => if (case_idx != null) abortCompilation(
            "the switch else body has no case index: owner={d} case_idx={d}",
            .{ @intFromEnum(owner), case_idx.? },
        ),
        else => abortCompilation("switch body kind expected, found {s}", .{@tagName(body_kind)}),
    }
    assertOwnerTag(sema, owner, &.{ .switch_br, .loop_switch_br }, body_kind);
    // The header is proven once, before the sizing walk. The writing walk below re-decodes the
    // same header after the reservation, but the table only grows, so it still fits.
    assertSwitchHeaderFits(sema, owner);
    // The view copies the extra table's pointer and length, so it is only good until something can
    // move that store: the sizing walk below is read-only, and the writing walk re-derives the view
    // after the reservation. Every append after that is AssumeCapacity, so the store stays put.
    const view = AirView.of(sema);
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
        if (case_idx == switch_case.idx) replaced_old_len = switch_case.body.len;
    }
    if (body_kind == .switch_else_body) replaced_old_len = unwrapped.else_body_len;
    const old_len = replaced_old_len orelse abortCompilation(
        "the arm to rewrite is not an arm of its switch: owner={d} case_idx={?d}",
        .{ @intFromEnum(owner), case_idx },
    );
    try sema.air_extra.ensureUnusedCapacity(gpa, rebuilt_words - old_len + replacement.len);
    // Every append below is AssumeCapacity against that reservation, so none of them can move the
    // store again; the view is still re-derived, because the reservation itself may have.
    const rebuilt_view = AirView.of(sema);
    // Same header as above; the reservation grew the table, so the words still fit.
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
        const body = if (case_idx == switch_case.idx) replacement else switch_case.body;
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
    AirView.setPayload(sema, owner, new_payload);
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
        .block_body, .loop_body, .inline_body => {
            return writeContainerBody(sema, bodyOwner(location), replacement);
        },
        .then_body, .else_body => return writeCondArmBody(sema, location, replacement),
        .case_body, .switch_else_body => {
            return writeSwitchBody(sema, bodyOwner(location), location.body_kind, switchCaseOf(location), replacement);
        },
        .cleanup_body => return writeCleanupBody(sema, bodyOwner(location), replacement),
        // `singleBodyWindow` does not reach a try body, so the locator never names one; if a
        // later walker widens the search it must also teach this write-back the try payload shape
        // rather than silently rewriting it as a block.
        .try_body => abortTryBodyNotLocatable(),
    }
}

/// Write back one cond arm: both arms are re-serialized into a fresh payload (then before else,
/// order unchanged) because the replaced one sits inline in front of the other, so a length change
/// cannot be patched in place. `location.body_kind` is `.then_body` or `.else_body` -- the caller's
/// switch arm has already excluded the rest.
fn writeCondArmBody(sema: *Sema, location: InstLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const owner = bodyOwner(location);
    const in_then = location.body_kind == .then_body;
    assertOwnerTag(sema, owner, &.{.cond_br}, location.body_kind);
    const cond_extra = headerOf(sema, Air.CondBr, owner, AirView.dataOf(sema, owner).pl_op.payload);
    // Reserve the header plus both arms before borrowing anything from air_extra. A slice
    // taken before this reservation would dangle once the array grows, and reading it back
    // would splice freed memory into the body (debug fills freed memory with 0xAA, an
    // instruction index that names nothing). The lengths are values, so sizing the
    // reservation needs no borrow, and every append after it is AssumeCapacity.
    const hints = cond_extra.data.branch_hints;
    // One `usize` copy of each arm length: the member offsets below are `usize` arithmetic on a
    // `u32` field, and the reservation needs the numbers before anything is borrowed.
    const old_then_len: usize = cond_extra.data.then_body_len;
    const old_else_len: usize = cond_extra.data.else_body_len;
    try sema.air_extra.ensureUnusedCapacity(
        gpa,
        headerWords(Air.CondBr) + replacement.len + (if (in_then) old_else_len else old_then_len),
    );
    const other_arm: BodyRef = if (in_then)
        AirView.borrowBody(sema, cond_extra.end + old_then_len, cond_extra.data.else_body_len)
    else
        AirView.borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
    // Derived after the last growth: no append below can move the store (they are all
    // AssumeCapacity against the reservation above), so these immediates stay exact (see BodyRef
    // held_slice).
    const then_arm: []const Air.Inst.Index = if (in_then) replacement else other_arm.get();
    const else_arm: []const Air.Inst.Index = if (in_then) other_arm.get() else replacement;
    const new_cond_extra = sema.addExtraAssumeCapacity(Air.CondBr{
        .then_body_len = @intCast(then_arm.len),
        .else_body_len = @intCast(else_arm.len),
        .branch_hints = hints,
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm));
    AirView.setPayload(sema, owner, new_cond_extra);
}

/// Splice the owner body (insert items after pos; main body, block/loop/inlined bodies, cond
/// arms, switch cases and the switch else body, cleanups -- the bodies `bodyContaining` answers).
pub fn spliceAtLoc(sema: *Sema, location: InstLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var rebuilt_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer rebuilt_body.deinit(gpa);
    // The loop form of the offset handle: each `next()` re-derives the base, so the appends into
    // the caller-built list below cannot dangle the iteration.
    var owner_scan: AirView.BodyCursor = bodyContaining(sema, location).cursor();
    var inserted = false;
    while (owner_scan.next()) |member| {
        const pos = owner_scan.pos - 1;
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
/// calls belong together (`TaskDrive.expandResumeOne`/`expandCancelOne`).
///
/// The tag and its payload word are written through `AirView`, the single write point for both
/// tables: a direct write here would be the one mutation the borrow and view gates cannot see.
pub fn replaceZWithNoOp(sema: *Sema, z_inst: Air.Inst.Index) void {
    AirView.setTag(sema, z_inst, .dbg_empty_stmt);
    AirView.dataPtrOf(sema, z_inst).* = .{ .no_op = {} };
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
    // `TaskSpawn.expandSpawnOne` asks this to decide whether the alloc, the carrier call and the z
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
    // `switchCaseOf` is what turns the key back into the index `writeSwitchBody` compares against
    // `SwitchBr.Case.idx` and `BodyTree.switchArmOf` matches. A case must answer its own index, the
    // else prong must answer "no case" rather than case 0, and a non-switch body has no case at all.
    const owner: Air.Inst.Index = @enumFromInt(3);
    try std.testing.expectEqual(@as(?u32, 5), switchCaseOf(.{ .owner = owner, .body_kind = .case_body, .key = .{ .case_idx = 5 }, .pos = 0 }));
    try std.testing.expectEqual(@as(?u32, null), switchCaseOf(.{ .owner = owner, .body_kind = .switch_else_body, .key = .none, .pos = 0 }));
    try std.testing.expectEqual(@as(?u32, null), switchCaseOf(.{ .owner = owner, .body_kind = .block_body, .key = .none, .pos = 0 }));
}
