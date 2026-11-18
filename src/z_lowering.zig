//! z-dialect lowering pass.
//!
//! Responsibility: Sema emits only z instructions (`z_yield`/`z_call`/`z_spawn`/`z_resume`/
//! `z_cancel`/`z_task`); frame layout and AIR rewriting are fully self-closed inside this pass,
//! finally producing AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every z instruction.
// Navigation map (file order; every section banner repeats the name below). Sections are named,
// not numbered, so adding or removing one cannot leave a gap. A gate
// (`work/tools/gates/check-section-map.sh`) fails when this map and the banners disagree in content or
// in order, so the map cannot drift from the file either. Banners are comment-only: code never
// moves for them, and a section may be split or merged by editing banners alone.
//   AIR reader, setters and rejection gates
//   Pass entry, frame layout and prologue
//   Child frame helpers
//   Call site decoding (CallSite)
//   Operand walker: find, replace, check
//   Self-verification asserts
//   Body tree and its index tables
//   Drive input decode and expansion
//   Instruction location and write-back
//   Resume, cancel and spawn expansion
//   AirWriter and emission helpers
//   Plan layer: tag sets, plans and analyses
//   Plan build and audit
//   Emitter
//   Emitted-body verification
//   Lowering entry and plan walk
//   Emit plan
const std = @import("std");
const Air = @import("Air.zig");
const InternPool = @import("InternPool.zig");
const Sema = @import("Sema.zig");
const Type = @import("Type.zig");
const Zcu = @import("Zcu.zig");

const log = std.log.scoped(.z_lowering);

// Memory layout pin: the @ptrCast sites in this file reinterpret between u32 (AIR extra
// storage) and Index/Ref. Both enums are u32-tagged (4 bytes, align 4) by construction;
// this pins that assumption at compile time so a future tag-type change fails loudly
// here instead of silently corrupting extra traffic.
comptime {
    debugAssert(@sizeOf(Air.Inst.Index) == 4);
    debugAssert(@sizeOf(Air.Inst.Ref) == 4);
}

/// Abort the current compilation with a loud internal compiler error. This is the only
/// always-on, `noreturn` exit for states that must never occur: continuing would risk a silent
/// miscompile, and `unreachable` is undefined behavior in a Release-built compiler. It is also
/// the value-position fallback (`orelse`/`else =>`/`return`) that `alwaysAssert` cannot express.
fn abortCompilation(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.panic("z_lowering ICE: " ++ fmt, args);
}

/// Always-on boolean assertion for an invariant the pass itself must uphold. `std.debug.assert`
/// is compiled out without runtime safety and then falls through on whatever memory holds; this
/// one panics loudly in every build mode. A failure means the pass is wrong, not the program.
///
/// `why` carries the facts that make the failure readable, exactly as `abortCompilation` does: an
/// invariant stated as "placed={d} collected={d}" answers the first question a reader of the crash
/// asks -- which two numbers disagreed -- without a second run under a debugger. `args` is `anytype`
/// so the no-argument call sites stay `alwaysAssert(ok, "...")` with an empty tuple, the same
/// signature `abortCompilation` already has.
///
/// Naming: `alwaysAssert`/`debugAssert` are the assertion primitives; higher-level helpers may
/// keep the `assert*` prefix (`assertBodyShape`, `assertMatches`). `assert*` says "this
/// must hold or the compiler is broken"; `check*` says "decide, and the caller answers with a failure on a no".
fn alwaysAssert(ok: bool, comptime why: []const u8, args: anytype) void {
    if (!ok) abortCompilation(why, args);
}

/// Debug-only alias of `std.debug.assert`. Use it only where the check sits on a measured hot
/// path and a release build still has an always-on guard for the same invariant; compile-time
/// blocks may also use it because no runtime code is produced. It deliberately does not route
/// through `abortCompilation`: routing it there would make it always-on.
const debugAssert = std.debug.assert;

/// One lowering record per analyzed function: the z instruction counts the pass reads, and
/// whether the body was laid down. A body may carry none of the counted tags (every z construct sat
/// in a branch Sema pruned) and still be lowered.
const FnLoweringRecord = struct {
    is_zfn: bool,
    z_yield_count: u32 = 0,
    z_call_count: u32 = 0,
    z_spawn_count: u32 = 0,
    z_resume_count: u32 = 0,
    z_cancel_count: u32 = 0,
    z_task_count: u32 = 0,
    /// The zfn body was laid down and proved clean: frame registered, no live z instruction
    /// left. The exit check reports a body that is not; plain functions never set it.
    is_lowered: bool = false,
};

/// Why the pass gave up on a body. The top-level split is **who can fix it**: a shape failure names
/// something the program can change, while an internal failure says the compiler could not account
/// for its own work. The stages (`decode`, `check`) stay inside the payloads: they are observation
/// points, not additional result classes.
///
/// `reportFailureAtSource` owns the wording, and both reports switch exhaustively over their union,
/// so a member that cannot be worded cannot be added. A shape names the construct the user wrote
/// (`this @spawn`, `this function`, `this zfn` for the zfn-only nesting cap, an instruction tag); an
/// internal failure opens with the compiler-failed wording and keeps its step name in a note,
/// because that token is the only stable name the refusal has. An unlowered z instruction in a
/// plain function is reported from `unlowered_tag`, not part of the terminal first cause, so it
/// cannot be mistaken for a cause the pass chose.
const Failure = union(enum) {
    shape: Shape,
    internal: Internal,

    /// Refusals the program can avoid: every member names a construct a source change can remove.
    const Shape = union(enum) {
        /// The body-tree walk stopped at the control-flow nesting cap.
        nesting_limit,
        /// An instruction the operand walk does not model and the pass acknowledges as unsupported
        /// in a zfn body, worded by `walkUnsupportedNote`. The unsupported set is the four builtins
        /// only (`check-walk-lockstep.py` holds the wording table equal to the acknowledged set), so
        /// a tag without a wording is a walk-coverage miss and fails loudly in that function rather
        /// than reaching a user as a shape.
        instruction: Air.Inst.Tag,
        /// A `@spawn` whose allocation does not fit the task head's shape fields: the size in
        /// `alloc_size` (u32) or the alignment in `alloc_align` (u16). This is the only spawn
        /// refusal a program can avoid: every other refusal means the parts Sema emitted do not
        /// have the shape the expansion reads, which no source change can fix (see
        /// `spawnRefusal`).
        spawn: SpawnLimit,

        /// Which head field cannot hold the allocation's shape. Both members are facts about the
        /// user's frame (its size or alignment), not about the parts Sema emitted.
        const SpawnLimit = union(enum) {
            /// The head's u32 `alloc_size` cannot hold the allocation length.
            frame_too_large: FrameTooLarge,
            /// The head's u16 `alloc_align` cannot hold the power-of-two alignment.
            alignment_too_large: AlignmentTooLarge,
        };

        const FrameTooLarge = struct {
            allocation_size: u64,
            frame_size: u64,
            max_size: u64,
        };

        const AlignmentTooLarge = struct {
            alignment: u64,
            max_alignment: u64,
        };
    };

    /// Failures nothing in the program can avoid: the compiler could not vouch for its own work.
    const Internal = union(enum) {
        /// One check of the artifact the pass produced, with the verdict it reached.
        check: Check,
        /// A read of the body the pass was handed did not hold: a step of the front end's layout, of
        /// a container body, of the plan the pass derived from it, of a spill candidate, or of the
        /// callee a `zcall` names could not be found or did not have the shape the reader was
        /// promised.
        decode: Decode,
        /// A plain function kept a z instruction after its expansion pass. Not a check and not a
        /// decode: the unlowered instruction itself is the evidence, and `reportFailureAtSource`
        /// turns the tag into the diagnostic.
        unlowered_z_inst: Air.Inst.Tag,

        /// One check of the pass's own output. Each member names the artifact it checked and carries
        /// the verdict as a closed token, so the ICE note prints which invariant broke instead of
        /// listing the possibilities.
        const Check = union(enum) {
            /// A check of the body while the emitter builds it: the operand walk's users index and the
            /// prologue's use rewrite can refuse there, and so can the commit gate
            /// (`checkEmittedBody`/`checkSlotAlign`), which runs once on the flat body the emitter
            /// produced, immediately before that body becomes the AIR main block.
            emitted_body: EmittedBodyViolation,
            /// One invariant of the whole lowered AIR (`checkLoweredAir`/`checkEmitOrder`): the tables
            /// the pass left behind, after the emitted body was installed as the main block.
            lowered_air: LoweredAirViolation,
            /// The plan audit could not account for the body. Its verdict is already an actionable
            /// sentence, so it travels as text rather than as a token.
            plan_audit: []const u8,
            /// A body-tree check of the pass's own tables.
            body_tree_audit: BodyTree.Audit,

            /// The emission-stage checks, one member per refusal of the body being built. `duplicate`,
            /// `dominance` and `slot_align` are the commit gate's; `missed_ref` is the operand walk's
            /// verdict on this instruction and can also be raised while the users index is built and
            /// while the prologue rewrites a use.
            const EmittedBodyViolation = enum {
                duplicate,
                label_id_duplicate,
                missed_ref,
                dominance,
                slot_align,
                exit_pair,

                /// The stable name the debug log records and the ICE note prints. Spelled out because
                /// `@tagName` gives underscores where the log contract uses hyphens.
                fn token(self: EmittedBodyViolation) []const u8 {
                    return switch (self) {
                        .duplicate => "emit-verify-duplicate",
                        .label_id_duplicate => "emit-verify-label-id-duplicate",
                        .missed_ref => "emit-verify-missed-ref",
                        .dominance => "emit-verify-dominance",
                        .slot_align => "emit-verify-slot-align",
                        .exit_pair => "emit-verify-exit-pair",
                    };
                }
            };

            /// The invariants of the whole lowered AIR, one member per refusal in
            /// `checkLoweredAir`/`checkEmitOrder`: the body the front end laid out and the tables the
            /// pass derived from it must be readable, every body member must hold a live
            /// instruction, structural references must land inside the body set, the nesting must
            /// stay inside the walk cap, no z instruction may survive, the operand walk must have
            /// seen every reference, and no use may precede its definition.
            const LoweredAirViolation = enum {
                /// The main body header in `air_extra` is out of range or its length overruns.
                main_body_unreadable,
                /// A body lists an instruction index past the live AIR.
                dangling_inst,
                /// A container's child body cannot be read back.
                nested_body_unreadable,
                /// A `br`/`repeat`/`switch_dispatch` target is not a member of the body set.
                structural_ref_absent,
                /// The walk went deeper than the cap its own emitter stops at.
                nesting_beyond_cap,
                /// A reachable body still holds a z instruction.
                unlowered_z_inst,
                /// The operand walk did not report a reference the instruction carries.
                operand_walk_missed_ref,
                /// A use is listed before the definition it reads.
                dangling_or_out_of_order_use,

                /// The word this violation is recorded and reported under. The `lowered-` prefix
                /// marks the family (`emit-verify-*`, `body-tree-*`) while the rest is the invariant's
                /// own name, so a reader greps one string in the `self-check:` line, the ICE note
                /// and `failure_detail=` and finds all three.
                fn token(self: LoweredAirViolation) []const u8 {
                    return switch (self) {
                        .main_body_unreadable => "lowered-main-body-unreadable",
                        .dangling_inst => "lowered-dangling-inst",
                        .nested_body_unreadable => "lowered-nested-body-unreadable",
                        .structural_ref_absent => "lowered-structural-ref-absent",
                        .nesting_beyond_cap => "lowered-nesting-beyond-cap",
                        .unlowered_z_inst => "unlowered-z-inst",
                        .operand_walk_missed_ref => "lowered-operand-walk-missed-ref",
                        .dangling_or_out_of_order_use => "lowered-dangling-or-out-of-order-use",
                    };
                }
            };

            /// The detail this check contributes to the debug transcript. It is a token for the
            /// closed checks and the audit's own free-text reason for `.plan_audit`, so it is not
            /// named `token`.
            fn detail(self: Check) []const u8 {
                return switch (self) {
                    .emitted_body => |violation| violation.token(),
                    .lowered_air => |violation| violation.token(),
                    .plan_audit => |reason| reason,
                    .body_tree_audit => |audit| audit.token(),
                };
            }
        };

        /// What a failed read was about. The origin token names the step that refused; the member
        /// names what the step was reading, because that half of the note is the part a reader
        /// cannot recover from the token.
        const Decode = union(enum) {
            /// The body as the front end laid it out, and the tables the pass derived from it: a
            /// zcall site, a parameter list, a container body, a plan entry.
            air: []const u8,
            /// The callee a `zcall` names: the step that brings its body up to date, or that reads
            /// the error set an inferred one leaves open.
            callee: []const u8,
            /// The parts Sema emits around a `@spawn`, before the expansion rewrites them.
            spawn: []const u8,
            /// The parts Sema emits for a `@resume`/`@cancel`.
            drive: []const u8,

            /// The subject a failed read's note puts in front of the step's origin. Every member has
            /// one: the origin token names a place in the pass, so without it the note leaves the
            /// reader no fact about the body.
            fn subject(self: Decode) []const u8 {
                return switch (self) {
                    .air => "this body",
                    .callee => "the callee of this zcall",
                    .spawn => "the spawn parts Sema emitted",
                    .drive => "the @resume or @cancel drive",
                };
            }

            fn detail(self: Decode) []const u8 {
                return switch (self) {
                    .air, .callee, .spawn, .drive => |origin| origin,
                };
            }
        };
    };

    /// The class name in the debug transcript.
    fn debugTag(self: Failure) []const u8 {
        return switch (self) {
            .shape => "shape",
            .internal => "internal",
        };
    }

    /// The origin or check name in the debug transcript.
    fn debugDetail(self: Failure) []const u8 {
        return switch (self) {
            .shape => |shape| switch (shape) {
                .nesting_limit => "nesting-limit",
                .instruction => |tag| @tagName(tag),
                .spawn => |limit| switch (limit) {
                    .frame_too_large => "frame-too-large",
                    .alignment_too_large => "alignment-too-large",
                },
            },
            .internal => |internal| switch (internal) {
                .check => |check| check.detail(),
                .decode => |decode| decode.detail(),
                .unlowered_z_inst => |tag| @tagName(tag),
            },
        };
    }
};

/// A step that either produced a value or refused with a classified failure. A decoder that can
/// answer `.failure` carries the cause in the value, so the caller never has to guess whether a
/// missing value means "no object" or "refused after explaining why". A true absence stays `?T`; it
/// never records a failure.
fn FailureOr(comptime T: type) type {
    return union(enum) {
        ok: T,
        failure: Failure,

        /// The failure, or null when the step produced its value. Callers that only propagate use
        /// this to keep the success path a plain switch.
        fn failureOrNull(self: @This()) ?Failure {
            return switch (self) {
                .ok => null,
                .failure => |failure| failure,
            };
        }
    };
}

/// Record that a step could not read the body it was handed. Every `failure:` line in this file is
/// written by one of the failure helpers (`decodeAirFailure`, `decodeAirFailureFmt`,
/// `decodeCalleeFailure`, `instructionFailure`, `decodeDriveFailure`, `emittedBodyFailure`): the log
/// keeps the origin for the debug transcript, the failure carries it as debug detail while `Failure`
/// chooses the wording, and one writer per channel keeps the two from drifting apart
/// (`check-failure-origins.py` checks that shape).
fn decodeAirFailure(origin: []const u8) Failure {
    log.debug("failure: {s}", .{origin});
    return .{ .internal = .{ .decode = .{ .air = origin } } };
}

/// Record a failed read whose origin line also carries fields for the debug transcript. The fields
/// do not enter the Failure: the result is still a `.decode.air` with the origin. The helper owns
/// the separator, so call sites pass only the field text.
fn decodeAirFailureFmt(
    comptime origin: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) Failure {
    log.debug("failure: {s} " ++ fmt, .{origin} ++ args);
    return .{ .internal = .{ .decode = .{ .air = origin } } };
}

/// Record that the callee a `zcall` names could not be read. Sema checked that callee and emitted
/// the call, so a step that cannot get to its body or its inferred error set has misread what it
/// was handed -- `.decode.callee`, not a shape the program could avoid.
fn decodeCalleeFailure(origin: []const u8) Failure {
    log.debug("failure: {s}", .{origin});
    return .{ .internal = .{ .decode = .{ .callee = origin } } };
}

/// Record an instruction failure: the tag travels into the failure so the diagnostic can name the
/// instruction instead of the origin.
fn instructionFailure(comptime origin: []const u8, tag: Air.Inst.Tag) Failure {
    log.debug("failure: {s} tag={s}", .{ origin, @tagName(tag) });
    return .{ .shape = .{ .instruction = tag } };
}

/// Record that a `@resume`/`@cancel` step could not read the parts Sema emitted for the drive. The
/// origin names the pass's own stage in the debug transcript; the note says what could not be read.
fn decodeDriveFailure(
    comptime origin: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) Failure {
    log.debug("failure: {s} " ++ fmt, .{origin} ++ args);
    return .{ .internal = .{ .decode = .{ .drive = origin } } };
}

/// Record an emission-stage body-check failure: the log line and the failure come from one place,
/// so the token the log records cannot drift from the token the note prints. `fmt`/`args` are the
/// fields the check wants on the record (its tag, position or block); the helper owns the separator.
fn emittedBodyFailure(
    violation: Failure.Internal.Check.EmittedBodyViolation,
    comptime fmt: []const u8,
    args: anytype,
) Failure {
    log.debug("failure: {s} " ++ fmt, .{violation.token()} ++ args);
    return .{ .internal = .{ .check = .{ .emitted_body = violation } } };
}

/// Log a lowered-AIR invariant failure and hand the verdict back, so the `self-check:` line a
/// reader greps and the token the ICE note prints come from one place: the helper owns the log,
/// the returned value carries the same token.
fn logLoweredAirViolation(
    violation: Failure.Internal.Check.LoweredAirViolation,
    comptime fmt: []const u8,
    args: anytype,
) Failure.Internal.Check.LoweredAirViolation {
    log.debug("self-check: {s} " ++ fmt, .{violation.token()} ++ args);
    return violation;
}

/// z-dialect hidden parameter count (task/frame/result), read from the producer's definition in
/// AstGen so the compiler's copies cannot drift.
/// Untyped (comptime_int): fits both u32 and usize contexts, avoiding @as/@intCast
/// (pinning :usize would only move conversions to u32 sites, needing heavier @intCast).
const z_hidden_param_count = std.zig.AstGen.z_hidden_param_count;

/// Container nesting the pass admits below a function's main body. Shared by every walker that
/// reads or rewrites a body: a tighter cap reads the emitter's own shapes as missing and refuses
/// them, while deeper bodies refuse through the body tree's `.nesting_limit` downgrade. One nested runtime
/// construct costs two levels (its `then` and `else` bodies), so the cap admits half as many source
/// levels: 1024 admits about 512 nested `if`s, and a shape at 520 source levels is refused cleanly.
///
/// It bounds work, not the stack: the frontend's own recursion is the practical ceiling for source
/// nesting (400 levels analyze, a few thousand exhaust AstGen), and nothing that deep reaches this
/// pass. Neither axis costs the pass more than linear work -- the emitted body's dominance check
/// answers from a dominator tree -- so the cap is a fail-fast policy, not a cliff: a construct
/// beyond it is refused in seconds with a named reason instead of paying the frontend's cost on a
/// shape nobody writes by hand. Width is not bounded here: an emitted entry dispatch carries one
/// body per suspend point, so a legal body set can hold more bodies than this cap, and every walk
/// over it stays linear in the bodies it scans.
const max_body_nesting = 1024;

/// What kind of body a body-tree entry is: the function body, a child body owned by a container, or a
/// cancel cleanup. One enum serves the body tree, the z instruction locator and the emitter because the same
/// fact answers all three: who owns the body, which payload shape reads it back, and where an
/// inserted instruction belongs. A single-body container names its concrete kind
/// (`block_body`/`loop_body`/`inline_body`) rather than a catch-all, so a z instruction location can
/// answer its owner body without re-reading the owner tag.
const BodyKind = enum {
    /// The function body; no container owns it.
    main,
    block_body,
    loop_body,
    then_body,
    else_body,
    try_body,
    case_body,
    switch_else_body,
    inline_body,
    /// A cancel cleanup: the members a `z_defer_cleanup` registered for one `zcall` site. Its
    /// owner is that site's `z_call` instruction, and the member range lives in the site's payload.
    cleanup_body,

    /// The container's name in a `body-walk-<name>-body` origin. Only the three container kinds
    /// reach `emitChild`; any other kind is a registration mistake, not a log value.
    fn containerToken(self: BodyKind) []const u8 {
        return switch (self) {
            .block_body => "block",
            .loop_body => "loop",
            .inline_body => "inline",
            else => abortCompilation("body kind {s} has no container token", .{@tagName(self)}),
        };
    }
};

/// The second identifier a body's kind may need: a switch case body is keyed by its case index.
/// Every other kind carries `.none`, so a reader that asks for the wrong key fails loud instead of
/// indexing another table with a number that happens to be in range.
const BodyKey = union(enum) {
    none,
    case_idx: u32,
};

/// z-dialect layout facts for the Task head: `lib/std/ztask.zig` declares Task{ ctx (initialized at
/// the spawn site with the context type's own default value), entry, alloc_align, alloc_size, state,
/// canceling }. The field indices are declaration indices, and `TaskHead.resolve` below proves that
/// each one still names its field and carries the type the emitted AIR assumes, so reordering or
/// renaming the declaration in ztask.zig panics at the first lowered body instead of addressing the
/// wrong field. tests/task-head-layout pins the head budget.
///
/// The indices are `usize` because that is the type of the field tables they are looked up in
/// (`Type.fieldType`, `structFieldCount`, union payload indices). Only the AIR side channel is
/// narrower (its extra array holds u32 words, and instruction indices and refs are u32), so the one
/// cast happens where that word is written (`appendFieldPtr`).
///
/// This is a namespace rather than constants on `TaskHead` itself: `TaskHead.resolve` and the
/// spawn expansion keep locals named `entry`, `state`, `alloc_align`, `alloc_size` and `canceling`,
/// and a container-level constant with one of those names is a compile error (Zig forbids a local
/// shadowing a container declaration).
const TaskHeadLayout = struct {
    const ctx: usize = 0;
    const entry: usize = 1;
    const alloc_align: usize = 2;
    const alloc_size: usize = 3;
    const state: usize = 4;
    const canceling: usize = 5;

    /// Head fields the spawn prologue must write. The ctx field is deliberately absent: an empty
    /// payload has an address but no bytes, so the coverage assertion takes it separately.
    const required_fields = [_]usize{
        entry,
        alloc_align,
        alloc_size,
        state,
        canceling,
    };

    /// Largest allocation alignment the head's u16 `alloc_align` can store. The allocation alignment
    /// is a power of two, so 32768 (`1 << 15`) is the last value that fits; 65536 would need 17 bits.
    /// `SpawnSite` refuses a larger one at the @spawn point instead of narrowing with `@intCast`.
    const max_alloc_align: u64 = 1 << 15;
};

/// Declaration-order indices of the two return values of `DriveStatus`. The declaration order is
/// part of the contract: `publishedDriveStatusType` proves the two by name when it resolves the type
/// from std.ztask, so a reorder fails compilation instead of silently swapping the returns.
const DriveStatusIndex = struct {
    const yielded: u32 = 0;
    const done: u32 = 1;
};

/// Declaration-order indices of the Task state union's variants. `TaskHead.resolve` proves the five
/// by name against their declaration, so a reorder fails at the head rather than resuming in the
/// wrong state.
const TaskStateIndex = struct {
    const spawning: u32 = 0;
    const yielded: u32 = 1;
    const resuming: u32 = 2;
    const done: u32 = 3;
    const canceled: u32 = 4;
};

/// Declaration index of a named struct field, found by scanning the declaration: the field name
/// list is indexed in declaration order, which is exactly what `struct_field_ptr` carries. The
/// scan neither interns a name nor builds the name map - lowering stays a reader. The index is a
/// `usize` because that is the type the field tables are indexed with; the narrower AIR word is
/// cast where it is written (`appendFieldPtr`).
fn structFieldIndexByName(
    struct_type: InternPool.LoadedStructType,
    ip: *const InternPool,
    name: []const u8,
) ?usize {
    for (0..struct_type.field_types.len) |i| {
        const field_name = struct_type.fieldName(ip, i).toSlice(ip) orelse continue;
        if (std.mem.eql(u8, field_name, name)) return i;
    }
    return null;
}

/// Declaration index of a named union variant, same discipline as the struct lookup above.
fn variantIndexByName(tag_type: InternPool.LoadedEnumType, ip: *const InternPool, name: []const u8) ?u32 {
    for (0..tag_type.names.len) |i| {
        if (std.mem.eql(u8, tag_type.names.get(ip)[i].toSlice(ip), name)) return @intCast(i);
    }
    return null;
}

/// The Task head as the pass addresses it. Nothing is trusted by position: every reserved field
/// is resolved by name and compared against the layout constant the emitter encodes, its type is
/// checked against the AIR the emitter builds for it (u16 alignment and u32 allocation size, bool
/// cancel flag, pointer entry, tagged union state), and the state variants are proved to sit in
/// the order the tag constants name.
///
/// A mismatch panics. The head type is declared by this compiler's own `lib/std/ztask.zig`, so no
/// user program can move a field, change its type or reorder a variant: a disagreement here means
/// two compiler files stopped agreeing, so the bug is the disagreement, not the program, and
/// refusing would report "not supported yet" against code that is not the one at fault.
const TaskHead = struct {
    state_union_ty: Type,
    state_tag_ty: Type,
    /// The `.done` payload type: the zfn's user return type (UserRet).
    result_ty: Type,
    entry_ty: Type,

    /// Resolve one reserved field by name and prove it sits at the index the emitter encodes.
    fn fieldIndex(
        struct_type: InternPool.LoadedStructType,
        ip: *const InternPool,
        name: []const u8,
        expected: usize,
    ) usize {
        const idx = structFieldIndexByName(struct_type, ip, name) orelse
            abortCompilation("Task head has no field '{s}'", .{name});
        if (idx != expected) {
            abortCompilation("Task head field '{s}' sits at index {d}, the layout constant is {d}", .{
                name, idx, expected,
            });
        }
        return idx;
    }

    fn resolve(pt: Zcu.PerThread, task_ty: Type) Zcu.SemaError!TaskHead {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        const struct_type = zcu.typeToStruct(task_ty) orelse abortCompilation("Task head is not a struct", .{});
        // The ctx index is asserted but not carried: `TaskHead` has no ctx field, so this proves the
        // constant matches the declaration, and every reader then uses the constant itself (the ctx
        // type on both routes, `@task().ctx`, the head's ctx store). Nothing else checks that
        // constant, so dropping the assertion would leave those readers with a number nobody proved.
        _ = fieldIndex(struct_type, ip, "ctx", TaskHeadLayout.ctx);
        const entry = fieldIndex(struct_type, ip, "entry", TaskHeadLayout.entry);
        const alloc_align = fieldIndex(struct_type, ip, "alloc_align", TaskHeadLayout.alloc_align);
        const alloc_size = fieldIndex(struct_type, ip, "alloc_size", TaskHeadLayout.alloc_size);
        const state = fieldIndex(struct_type, ip, "state", TaskHeadLayout.state);
        const canceling = fieldIndex(struct_type, ip, "canceling", TaskHeadLayout.canceling);
        if (task_ty.fieldType(alloc_align, zcu).toIntern() != .u16_type) {
            abortCompilation("Task head field 'alloc_align' is not u16", .{});
        }
        if (task_ty.fieldType(alloc_size, zcu).toIntern() != .u32_type) {
            abortCompilation("Task head field 'alloc_size' is not u32", .{});
        }
        if (task_ty.fieldType(canceling, zcu).toIntern() != .bool_type) {
            abortCompilation("Task head field 'canceling' is not bool", .{});
        }
        const state_union_ty = task_ty.fieldType(state, zcu);
        if (state_union_ty.zigTypeTag(zcu) != .@"union") {
            abortCompilation("Task head field 'state' is not a tagged union", .{});
        }
        // The tag type is read below, and only a resolved union has one: `unionTagType` asserts that
        // the field types are resolved. Resolving the task struct does not resolve the field types
        // of a union it contains, and the only other reader of this union - the guard build -
        // runs in safety builds alone, so a body the pass meets in a ReleaseFast or ReleaseSmall
        // module can arrive with the union still open. Resolving here, at the one entrance every
        // lowered body passes, keeps the pass independent of who else looked at the type first.
        try state_union_ty.resolveFields(pt);
        // Ask for the tag type before decoding the union: an untagged union has no variant order
        // to check, so it must stop here rather than reach the tag decoder.
        const state_tag_ty = state_union_ty.unionTagType(zcu) orelse abortCompilation("Task state union is untagged", .{});
        const union_type = zcu.typeToUnion(state_union_ty) orelse
            abortCompilation("Task state union does not decode", .{});
        const tag_type = union_type.loadTagType(ip);
        const state_variants = [_]struct { name: []const u8, index: u32 }{
            .{ .name = "spawning", .index = TaskStateIndex.spawning },
            .{ .name = "yielded", .index = TaskStateIndex.yielded },
            .{ .name = "resuming", .index = TaskStateIndex.resuming },
            .{ .name = "done", .index = TaskStateIndex.done },
            .{ .name = "canceled", .index = TaskStateIndex.canceled },
        };
        for (state_variants) |variant| {
            const found = variantIndexByName(tag_type, ip, variant.name) orelse
                abortCompilation("Task state union has no '{s}' variant", .{variant.name});
            if (found != variant.index) {
                abortCompilation("Task state variant '{s}' sits at tag {d}, the layout constant is {d}", .{
                    variant.name, found, variant.index,
                });
            }
        }
        const entry_ty = task_ty.fieldType(entry, zcu);
        if (entry_ty.zigTypeTag(zcu) != .pointer) {
            abortCompilation("Task head field 'entry' is not a pointer", .{});
        }
        // The entry signature is the zfn ABI: the drive calls through it with exactly three
        // erased arguments (task, frame, result), and the spawn writes the field with a bitcast,
        // which accepts any function pointer type. So the parameters are proved here or nowhere.
        // This is the source signature; a build with error tracing prepends a trace pointer at the
        // calling convention, so the machine form can have four. The field must stay three params
        // in source because one type has to cover both build configurations.
        const entry_fn_ty = zcu.typeToFunc(entry_ty.childType(zcu)) orelse
            abortCompilation("Task head field 'entry' does not point at a function", .{});
        const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
        const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
        const entry_params = entry_fn_ty.param_types.get(ip);
        if (entry_params.len != 3 or
            entry_params[0] != anyopaque_ptr_ty.toIntern() or
            entry_params[1] != anyopaque_ptr_ty.toIntern() or
            entry_params[2] != opt_anyopaque_ty.toIntern())
        {
            abortCompilation("Task head field 'entry' does not take (*anyopaque, *anyopaque, ?*anyopaque)", .{});
        }
        // The return leg is compared only once Sema has published DriveStatus: a body can be decoded
        // before any zfn declaration rewrote its return type, and the drive refuses that case by
        // name (`drive-status-missing`). Everywhere else the published type is the one the drive's
        // yielded/done comparison is built from, so a different return here would type that
        // comparison against the wrong enum.
        if (publishedDriveStatusType(zcu)) |expected_drive_status_ty| {
            if (entry_fn_ty.return_type != expected_drive_status_ty.toIntern()) {
                abortCompilation("Task head field 'entry' does not return the DriveStatus Sema resolved", .{});
            }
        }
        return .{
            .state_union_ty = state_union_ty,
            .state_tag_ty = state_tag_ty,
            .result_ty = state_union_ty.unionFieldTypeByIndex(TaskStateIndex.done, zcu),
            .entry_ty = entry_ty,
        };
    }
};

// ==== AIR reader, setters and rejection gates ====

// AIR layout/emission helpers: upstream trailing-layout knowledge lives only here, so logic
// functions below stay on the semantic backbone. Port touches this section.

/// Prove the spawn prologue wrote every `@Task()` head field a reader can reach. The AIR verifier
/// proves operand definedness and dominance, but it sees instructions, not memory: a store's target
/// is opaque to it, so the head's coverage rested on an argument in prose (`entry`, `alloc_align`,
/// `alloc_size`, `state`, `canceling`). The fields are a property of the head layout the expansion
/// itself published, never of the shape of the user code, so a miss means the emitter disagrees with
/// its own layout -- panic rather than refuse, because a refusal would hide the broken prologue
/// behind the fallback lowering.
///
/// A union tag write counts like a store: the head's state field is written as a tag
/// (`set_union_tag`), not as a value.
fn assertSpawnHeadFieldsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    head_ptr: Air.Inst.Ref,
    fields: []const usize,
) void {
    for (fields) |field| {
        if (findPrologueStoreTarget(sema, prologue_insts, head_ptr, field) == null) {
            abortCompilation("spawn prologue did not write @Task() head field {d}", .{field});
        }
    }
}

/// Prove a frame's prologue wrote the program counter and one parameter slot per stored parameter,
/// and that every such slot was written through a field pointer whose pointee is the type the frame
/// declares there. The slot count comes from the site's own cursor and the types from the published
/// frame, so this is the join that turns "the site wrote something" into "the site wrote the layout".
///
/// A frame's parameter slots are bounded by the user's parameter count, so the index space has no upper bound a
/// bit mask could be sized against (past 63 slots the shift itself would be undefined once the
/// compiler is built without safety). Each required slot is therefore looked up on its own: the set is
/// tiny (the pc plus the parameters), so the repeated scans cost nothing next to the AIR they read.
fn assertFramePrologueSlotsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    frame_ptr: Air.Inst.Ref,
    frame_ty: Type,
    param_slot_count: usize,
    prologue_kind: []const u8,
) void {
    if (findPrologueStoreTarget(sema, prologue_insts, frame_ptr, FrameLayout.pc) == null) {
        abortCompilation("{s} prologue did not write the frame program counter", .{prologue_kind});
    }
    const zcu = sema.pt.zcu;
    const field_count = frame_ty.structFieldCount(zcu);
    for (0..param_slot_count) |slot_pos| {
        const slot = paramSlotFieldAt(slot_pos);
        if (slot >= field_count) {
            abortCompilation("{s} prologue wrote frame parameter slot {d} past the frame's {d} fields", .{
                prologue_kind, slot, field_count,
            });
        }
        const store_target = findPrologueStoreTarget(sema, prologue_insts, frame_ptr, slot) orelse {
            abortCompilation("{s} prologue did not write frame parameter slot {d}", .{ prologue_kind, slot });
        };
        const store_target_inst = store_target.toIndex() orelse {
            abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-instruction pointer", .{
                prologue_kind, slot,
            });
        };
        const written_ty = childTypeOfFieldPointer(sema, store_target_inst) orelse {
            abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-field pointer", .{
                prologue_kind, slot,
            });
        };
        const declared_ty = frame_ty.fieldType(slot, zcu);
        if (written_ty.toIntern() != declared_ty.toIntern()) {
            abortCompilation("{s} prologue wrote frame parameter slot {d} as type {d} but the frame declares {d}", .{
                prologue_kind, slot, @intFromEnum(written_ty.toIntern()), @intFromEnum(declared_ty.toIntern()),
            });
        }
    }
}

/// One field pointer decoded: the base the field belongs to, the field index the instruction names,
/// and the pointer type it claims for the field. The first four source indices are tags of their own
/// (the base rides in the operand, the index is implied), while `struct_field_ptr` carries both in an
/// `Air.StructField` extra. Decoding the two shapes here is what keeps the spawn prologue check, the
/// field-pointer type read and the no-task-access audit from disagreeing about which word is which.
const FieldPtr = struct {
    base: Air.Inst.Ref,
    field: u32,
    ptr_ty: Air.Inst.Ref,
};

fn fieldPtrOf(sema: *const Sema, inst: Air.Inst.Index) ?FieldPtr {
    const data = dataOf(sema, inst);
    return switch (tagOf(sema, inst)) {
        .struct_field_ptr => blk: {
            const field = airViewOf(sema).extraData(Air.StructField, data.ty_pl.payload).data;
            break :blk .{
                .base = field.struct_operand,
                .field = field.field_index,
                .ptr_ty = data.ty_pl.ty,
            };
        },
        .struct_field_ptr_index_0 => .{ .base = data.ty_op.operand, .field = 0, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_1 => .{ .base = data.ty_op.operand, .field = 1, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_2 => .{ .base = data.ty_op.operand, .field = 2, .ptr_ty = data.ty_op.ty },
        .struct_field_ptr_index_3 => .{ .base = data.ty_op.operand, .field = 3, .ptr_ty = data.ty_op.ty },
        else => null,
    };
}

/// The pointer that writes field `field` of `base`: the target of a `store`/`store_safe`, or the
/// pointer `set_union_tag` tags. Null when the prologue has no such write.
fn findPrologueStoreTarget(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    base: Air.Inst.Ref,
    field: usize,
) ?Air.Inst.Ref {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (prologue_insts) |inst| {
        const store_target: Air.Inst.Ref = switch (tags[@intFromEnum(inst)]) {
            .store, .store_safe, .set_union_tag => datas[@intFromEnum(inst)].bin_op.lhs,
            else => continue,
        };
        const store_target_inst = store_target.toIndex() orelse continue;
        const field_ptr = fieldPtrOf(sema, store_target_inst) orelse continue;
        if (field_ptr.base.toIndex() != base.toIndex()) continue;
        if (@as(usize, field_ptr.field) == field) return store_target;
    }
    return null;
}

/// The type a field pointer claims for the field it addresses. Comparing it with the frame's own
/// field table is what pins a written slot to the slot the layout declares; a pointer that is not a
/// field pointer cannot be checked that way and reports null.
fn childTypeOfFieldPointer(sema: *const Sema, field_ptr_inst: Air.Inst.Index) ?Type {
    const field_ptr = fieldPtrOf(sema, field_ptr_inst) orelse return null;
    return field_ptr.ptr_ty.toType().childType(sema.pt.zcu);
}

/// The one value a type has, or null when it has more than one possible value. This is
/// `Sema.typeHasOnePossibleValue` wrapped for the pass: the model gives `void`, zero-width
/// aggregates, one-variant enums/unions and an empty enum a single value, and `noreturn` the value
/// `unreachable`.
///
/// `Type.hasRuntimeBits` answers the same question for a type that can carry a runtime value -- its
/// doc names the two reasons it can be false, comptime-only and one possible value -- and most
/// sites ask that cheaper predicate. The answers diverge only for comptime-only types (`type`,
/// `comptime_int`), which have neither a runtime size nor a single value; Sema keeps them out of
/// runtime positions (a parameter must be declared `comptime`, an argument whose type is
/// comptime-only is instantiated as a comptime argument, and `Sema.failIfUserRetComptimeOnly`
/// refuses the declaration), so every value that reaches the pass sees the two agree. `paramNeedsSlot`
/// still asks this function rather than `hasRuntimeBits`: the callee's `.arg` sequence is built from
/// `Sema.typeHasOnePossibleValue` itself (`Zcu.PerThread.analyzeFnBodyInner`), so the caller's slot
/// count has to answer the identical question or it writes into the wrong fields.
fn singleValueRef(sema: *Sema, ty: Type) Zcu.SemaError!?Air.Inst.Ref {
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
fn paramNeedsSlot(sema: *Sema, ty: Type) Zcu.SemaError!bool {
    return (try singleValueRef(sema, ty)) == null;
}

/// Write the child frame's parameter section: one store per declared runtime parameter that needs a
/// slot, in declaration order, and return how many slots were written. Both paths that build a child
/// frame -- the spawn expansion and the emitter's pre-call setup -- come through here, because the
/// count has to be the `.arg` sequence the callee's prologue reads back;
/// `assertFramePrologueSlotsWritten` checks the stores and `paramNeedsSlot` states why a middle
/// parameter can be missing.
///
/// `slot_pos` walks slots while the loop walks declared arguments: a single-valued parameter has no
/// slot and must not shift the ones behind it.
/// `log_context` names the store in the `store-of-alloc` transcript; `null` leaves it silent. The
/// spawn frame passes null because its store writes the argument tuple's field
/// (`struct_field_val`), not a direct `alloc`: the check asks about an alloc operand, and the address
/// travels through the tuple on that path. The emitter passes `.call_param`.
fn appendUserParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    frame_typed: Air.Inst.Ref,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    log_context: ?StoreContext,
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var slot_pos: usize = 0;
    for (user_args) |arg| {
        if (!try paramNeedsSlot(writer.sema, arg.param_ty)) continue;
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, arg.param_ty)).toIntern()),
            frame_typed,
            paramSlotFieldAt(slot_pos),
        );
        const param_store = try writer.appendStore(param_ptr.toRef(), arg.ref);
        if (log_context) |context| logAllocStore(writer.sema, arg.ref, context);
        try out.appendSlice(gpa, &.{ param_ptr, param_store });
        slot_pos += 1;
    }
    return slot_pos;
}

/// Read-only AIR view over the live Sema tables. Views rebuild on every call: appends may
/// reallocate, never hold one across appends.
fn airViewOf(sema: *const Sema) Air {
    return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
}

/// Live-fetch one instruction tag (single bounds point for the per-inst read).
fn tagOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Tag {
    return sema.air_instructions.items(.tag)[@intFromEnum(inst)];
}

/// Live-fetch one instruction data payload (see tagOf).
fn dataOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Data {
    return sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Mutable handle to one instruction's data payload (write counterpart of dataOf; take it
/// fresh per write - appends may reallocate the backing store).
fn dataPtrOf(sema: *Sema, inst: Air.Inst.Index) *Air.Inst.Data {
    return &sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Store one instruction tag (write counterpart of tagOf; same fresh-per-write rule).
fn setTag(sema: *Sema, inst: Air.Inst.Index, tag: Air.Inst.Tag) void {
    sema.air_instructions.items(.tag)[@intFromEnum(inst)] = tag;
}

/// Store a fresh extra payload offset into a container inst. The payload field depends on the
/// tag (ty_pl for block/loop/inlined bodies, pl_op for the operand/body tags) - one place encoding
/// that mapping, so a container cannot be rewritable in one walk and unhandled in another.
fn setPayload(sema: *Sema, inst: Air.Inst.Index, payload: u32) void {
    const data_ptr = dataPtrOf(sema, inst);
    switch (tagOf(sema, inst)) {
        .block, .loop, .dbg_inline_block => data_ptr.ty_pl.payload = payload,
        .cond_br, .@"try", .switch_br, .loop_switch_br => data_ptr.pl_op.payload = payload,
        else => abortCompilation("payload-carrying container tag only", .{}),
    }
}

/// Append one `Air.Block`-shaped body to `air_extra` and return the payload offset its header took.
/// The declared length and the appended words are the same list here, so a caller cannot write a
/// header for one member list and append another. `setBlockBody` and `AirWriter.setMainBody` are the
/// two owners that point an instruction (or the main-block entry) at the result.
///
/// `members` must not point into `air_extra`: the header append may move that store before the
/// slice is read. Every caller passes an owned list (a caller-built body or a stack literal);
/// `writeBodyAt` states the same rule for the replacement bodies it re-points.
fn appendBodyWords(sema: *Sema, members: []const Air.Inst.Index) Zcu.SemaError!u32 {
    const gpa = sema.gpa;
    const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(members.len) });
    try sema.air_extra.ensureUnusedCapacity(gpa, members.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    return payload;
}

/// Point `owner`'s body payload at a freshly appended member list (see `appendBodyWords`). One
/// statement for the block bodies the drive, cancel and terminal sequences open, so their header
/// lengths cannot drift from the members they name.
fn setBlockBody(sema: *Sema, owner: Air.Inst.Index, members: []const Air.Inst.Index) Zcu.SemaError!void {
    setPayload(sema, owner, try appendBodyWords(sema, members));
}

/// Offset-based body handle: the only sanctioned way to hold a body across statements.
///
/// Lowering both reads and grows air_extra, and Zig has no borrow checking, so a native
/// slice taken before a growth quietly becomes a pointer into freed memory (in a release
/// build the slots then hold whatever the allocator left there - the silent-miscompile
/// class, the worst outcome: debug builds at least fill freed memory with 0xAA). The
/// lowering tables are append-only within one lowering attempt (existing elements never move
/// logically, only the backing store moves), so an (offset, len) pair stays valid across any
/// growth: the base is re-derived from sema on every read, and the handle carries no stale
/// state. Orphaned payloads are never freed either (rollback only trims the length), so even
/// a logically stale offset reads old-but-mapped memory, never freed garbage.
///
/// Load-bearing invariants, stated once here:
/// 1. Append-only: nothing compacts or removes air_extra entries during lowering (the only
///    length shrink in the pass is AirSnapshot.restore, i.e. rollback itself).
/// 2. No cross-rollback use: a handle must not outlive the lowering attempt that created it
///    (all handles are function-local; restore truncates the length, tripping the check).
/// Both violations fail loud in get, with runtime safety on or off.
///
/// Consumption rules (the whole point of the type - a native slice bakes in the base
/// pointer and dangles on the next growth, so):
/// bound_get. A get() result is never bound to a name; every consumption point calls get() itself,
///     re-deriving the base live. A bound slice is a future dangling read.
/// cursorless_loop. Iteration always goes through BodyCursor (per-iteration get inside next()); never a
///     for over a get() slice when the loop body can append to the same table - the for
///     captures its slice once, up front, and appends mid-loop corrupt it. Appends to the
///     *other* table never move this backing store (separate ArrayLists), so cross-table
///     loops stay exact either way.
/// live_rewrite. Loops that rewrite the iterated body itself snapshot to an owned buffer first (live
///     re-reads would observe partial writes); the handle stays valid, the copy detaches.
/// held_slice. Single-statement whole-slice consumption (owned copies, length checks) uses get()
///     directly: no statement intervenes, so no growth can land in between.
/// Handles cover sema-backed bodies only. Owned side buffers are stable by ownership; the gate
/// checks a named slab slice and a `for (list.items)` range input against same-list growth, so the
/// remaining hazard is an alias it cannot tie back to the list. Mixed-provenance iterations in
/// append-free functions stay raw slices by necessity.
const BodyRef = struct {
    sema: *const Sema, // borrow source: base re-derived live on every read (OperandWalker precedent)
    off: u32,
    len: u32,
    extra_len: usize, // air_extra length at creation; shrink-only movement means rollback

    fn get(self: BodyRef) []const Air.Inst.Index {
        const items = self.sema.air_extra.items;
        const end: usize = @as(usize, self.off) + self.len;
        if (end > items.len or items.len < self.extra_len)
            abortCompilation("stale body handle (off={d} len={d} taken={d} live={d})", .{
                self.off, self.len, self.extra_len, items.len,
            });
        return @ptrCast(items[self.off..][0..self.len]);
    }

    /// Whole-body iteration cursor (validates the handle eagerly, so a bad handle fails at
    /// the loop head, never mid-loop).
    fn cursor(self: BodyRef) BodyCursor {
        return self.range(0, self.len);
    }

    /// Sub-range iteration cursor [lo, hi); bounds checked eagerly against the live body.
    fn range(self: BodyRef, lo: usize, hi: usize) BodyCursor {
        const live_len = self.get().len;
        if (hi > live_len or lo > hi)
            abortCompilation("body cursor range [{d},{d}) over len {d}", .{ lo, hi, live_len });
        return .{ .body = self, .pos = @intCast(lo), .end = @intCast(hi) };
    }
};

/// Offset-based iteration cursor: the loop form of BodyRef (see cursorless_loop). Each next() re-derives
/// the base from the live tables, so appends inside the loop body - to either table - cannot
/// corrupt the iteration. The cursor itself is pure offsets (no heap, no lifetimes); sema
/// threads explicitly per call. pos reads the upcoming index (last yielded = pos - 1), so
/// enumerate-style loops need no separate counter.
const BodyCursor = struct {
    body: BodyRef,
    pos: u32,
    end: u32,

    fn next(self: *BodyCursor) ?Air.Inst.Index {
        if (self.pos >= self.end) return null;
        const member = self.body.get()[self.pos];
        self.pos += 1;
        return member;
    }
};

/// Borrow a body as an offset handle (see BodyRef). end/len are values, immune to realloc.
fn borrowBody(sema: *const Sema, end: usize, len: u32) BodyRef {
    return .{ .sema = sema, .off = @intCast(end), .len = len, .extra_len = sema.air_extra.items.len };
}

/// Convert a just-borrowed body slice into an offset handle (see BodyRef). The slice must lie
/// within the live backing store (true when no append happened since the borrow); otherwise
/// fail loud instead of creating a handle to freed memory. Empty bodies carry no pointer, so
/// they convert trivially (the rollback tripwire still applies on read).
fn bodyRefFromSlice(sema: *const Sema, body: []const Air.Inst.Index) BodyRef {
    const items = sema.air_extra.items;
    if (body.len == 0) return .{ .sema = sema, .off = 0, .len = 0, .extra_len = items.len };
    const base = @intFromPtr(items.ptr);
    const start = @intFromPtr(body.ptr);
    // Saturating: underflow must reach the abortCompilation below, not trap here.
    const byte_off = start -| base;
    if (start < base or byte_off % @sizeOf(u32) != 0 or
        byte_off / @sizeOf(u32) + body.len > items.len)
        abortCompilation("body slice outside live extra (len={d} live={d})", .{ body.len, items.len });
    return .{
        .sema = sema,
        .off = @intCast(byte_off / @sizeOf(u32)),
        .len = @intCast(body.len),
        .extra_len = items.len,
    };
}

/// One field of the enum type `enum_ty` as an AIR ref, named by its field index. Callers need it for
/// both enums involved: the task head's state union tag and the DriveStatus return. Neither order is
/// trusted from here -- `TaskHead.resolve` proves the state variants by name and `getZDriveStatusType`
/// proves the two drive statuses -- so a reorder fails at the head, not here.
fn enumFieldRef(pt: Zcu.PerThread, enum_ty: Type, field: u32) !Air.Inst.Ref {
    return Air.internedToRef((try pt.enumValueFieldIndex(enum_ty, field)).toIntern());
}

/// The measurement a failing `abiSizeOrFail` was making. A size failure is an infrastructure
/// error, not a shape failure, so it has its own event and never enters the `failure:`
/// family; the enum keeps the five call sites from inventing a sixth spelling.
const AbiSizeSite = enum {
    drive_arg,
    drive_head,
    spawn_head,
    spawn_frame,
    spawn_ctx,

    fn token(self: AbiSizeSite) []const u8 {
        return switch (self) {
            .drive_arg => "drive-arg-size",
            .drive_head => "drive-head-size",
            .spawn_head => "spawn-head-size",
            .spawn_frame => "spawn-frame-size",
            .spawn_ctx => "spawn-ctx-size",
        };
    }
};

/// Size of `ty` for this instantiation, or the failure that prevented measuring it.
///
/// A size failure is not a shape mismatch, so it must not be degraded to a refusal: `OutOfMemory`
/// has to surface as itself, and an `AnalysisFail` means the error is already reported, so
/// swallowing it would let the body's analysis finish on top of a failed dependency. The site
/// names what was being measured; nothing else differs between callers.
fn abiSizeOrFail(pt: Zcu.PerThread, size_site: AbiSizeSite, ty: Type) Zcu.SemaError!u64 {
    return ty.abiSizeSema(pt) catch |err| {
        log.debug("abi-size-fail: {s} err={s}", .{ size_site.token(), @errorName(err) });
        return err;
    };
}

/// What `emitTerminalSequence` needs from its caller. Both terminal routes (the drive
/// expansion and the spawn first drive) emit the same native-if shape, so the sequence and
/// everything that hangs off it -- the terminal hook call and the assertion that nothing
/// accesses the task afterwards -- are written once here instead of once per route.
const TerminalSequence = struct {
    /// Block both arms branch to; the caller creates it and puts it in the owner body (the
    /// only terminal instruction that needs owner-body scope: the `outer_cond` lives in its
    /// body, so the block itself has to be reachable from the owner).
    outer_block_inst: Air.Inst.Index,
    /// The DriveStatus comparison, already computed by the caller and already placed in the
    /// owner body, because the `outer_cond` reads it from inside the block.
    is_yielded_inst: Air.Inst.Index,
    /// Field pointer to the task's `state` union.
    state_ptr_inst: Air.Inst.Index,
    task_ref: Air.Inst.Ref,
    /// ctx type (head field 0); void when the root declares no ZTaskContext. The hook is
    /// resolved from this type, so both routes carry it rather than re-deriving it.
    ctx_ty: Type,
    /// The spawn first drive cannot observe `canceling` set, so it passes false and the
    /// translation collapses to a plain `.done` store; the drive route passes true.
    checks_canceling: bool,
};

/// z-dialect: find the terminal hook from the ctx type, emitting nothing. A function
/// value in AIR is an interned `.ptr` declaration (`base_addr.nav`), not an instruction,
/// so resolving the hook costs zero instructions: intern the pointer, hand its ref to the
/// emitter. Returns null when the context type declares no hook (the emitter then inserts a
/// placeholder, keeping one shape for both cases). Mirrors `Sema.lookupInNamespace` (public
/// declarations first, then private ones -- a hook is an ordinary member).
///
/// The signature is not re-read here, and the reason is a producer the pass can name: `getZTaskInfo`
/// validates `on_finish` (argument count, `*@This()`, `*@Task()`, void return, no comptime/generic/variadic
/// parameters, not a `zfn`) and publishes the context type in `zcu.z_validated_ctx_ty`. That call
/// belongs to the sites that create, drive, suspend, or observe a task -- every `@spawn`, `@yield`,
/// `@task`, `@resume` and `@cancel` -- so a lowered body was created by a `@spawn` whose analysis
/// validated the hooks before the body could even be analyzed. One context governs the compilation, so
/// that one entry is the whole truth. The assertion below reads the entry instead of trusting the
/// comment: a path that lowers a zfn without that analysis fails loudly here rather than emitting a
/// call with a signature nobody checked. `ensureNavValUpToDate` is the same reliance stated for the
/// hook's body.
fn resolveTerminalHook(pt: Zcu.PerThread, ctx_ty: Type) Zcu.SemaError!?Air.Inst.Ref {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const gpa = pt.zcu.gpa;
    if (zcu.z_validated_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("terminal hook resolved against a context type Sema never validated", .{});
    }
    if (ctx_ty.toIntern() == .void_type) return null;
    if (ctx_ty.zigTypeTag(zcu) != .@"struct") return null;
    const ctx_ns = ctx_ty.getNamespaceIndex(zcu);
    try pt.ensureNamespaceUpToDate(ctx_ns);
    const adapter: Zcu.Namespace.NameAdapter = .{ .zcu = zcu };
    const str_hook = try ip.getOrPutString(gpa, pt.tid, "on_finish", .no_embedded_nulls);
    const ctx_ns_ptr = zcu.namespacePtr(ctx_ns);
    const hook_nav = ctx_ns_ptr.pub_decls.getKeyAdapted(str_hook, adapter) orelse
        ctx_ns_ptr.priv_decls.getKeyAdapted(str_hook, adapter) orelse
        return null;
    try pt.ensureNavValUpToDate(hook_nav);
    const hook_status = ip.getNav(hook_nav).status.fully_resolved;
    const hook_ptr_ty = try pt.ptrTypeSema(.{
        .child = ip.typeOf(hook_status.val),
        .flags = .{
            .alignment = hook_status.alignment,
            .is_const = hook_status.is_const,
            .address_space = hook_status.@"addrspace",
        },
    });
    return Air.internedToRef((try pt.intern(.{ .ptr = .{
        .ty = hook_ptr_ty.toIntern(),
        .base_addr = .{ .nav = hook_nav },
        .byte_offset = 0,
    } })));
}

/// z-dialect: insert the terminal hook call in a final-state arm, or a placeholder when the
/// context type declares none (one emitted shape either way). The final tag is committed
/// before this hook on every arm; the hook is the framework's last access to the task.
/// Writes one instruction (the placeholder) or two (the field pointer plus the call) into
/// `out_insts`: every operand the call reads must join the same walked arm, or codegen meets
/// an instruction it never lowered.
fn appendTerminalHook(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    hook_ref: ?Air.Inst.Ref,
    ctx_ty: Type,
    task_ref: Air.Inst.Ref,
    out_insts: *[2]Air.Inst.Index,
) Zcu.SemaError!usize {
    if (hook_ref) |callee| {
        const ctx_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, ctx_ty)).toIntern()),
            task_ref,
            TaskHeadLayout.ctx,
        );
        const hook_call_inst = try writer.appendCall(callee, &.{ ctx_ptr_inst.toRef(), task_ref });
        out_insts.* = .{ ctx_ptr_inst, hook_call_inst };
        return 2;
    }
    out_insts[0] = try writer.appendInst(.{
        .tag = .dbg_empty_stmt,
        .data = .{ .no_op = {} },
    });
    return 1;
}

/// Base operand of a field-pointer instruction (see `fieldPtrOf`). The caller has already
/// classified the tag as one of the field-pointer forms, so a miss is a caller bug.
fn fieldPtrBase(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Ref {
    const field_ptr = fieldPtrOf(sema, inst) orelse
        abortCompilation("field-pointer tag expected", .{});
    return field_ptr.base;
}

/// Prove no task memory is accessed after the terminal hook inside the arm that carries it: past
/// the hook, that arm accesses no memory of the task. The AIR verifier proves operand
/// definedness and dominance, but it sees instructions, not their position relative to the
/// hook in the arm, so this property rested on the shape the emitter assembles -- panic
/// rather than refuse, because a refusal would hide a stray post-hook access behind the
/// fallback lowering (same reasoning as `assertFramePrologueSlotsWritten`).
///
/// Only direct operands are chased (`task` itself and the hook's field pointer into it); a
/// pointer laundered through another instruction would need the same scrutiny at review.
fn assertNoTaskAccessAfterHook(
    sema: *const Sema,
    arm: []const Air.Inst.Index,
    tail_start: usize,
    task_ref: Air.Inst.Ref,
    hook_field_ptr_inst: ?Air.Inst.Index,
) void {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (arm[tail_start..]) |inst| {
        const tag = tags[@intFromEnum(inst)];
        const accessed_ref: Air.Inst.Ref = switch (tag) {
            .struct_field_ptr,
            .struct_field_ptr_index_0,
            .struct_field_ptr_index_1,
            .struct_field_ptr_index_2,
            .struct_field_ptr_index_3,
            => fieldPtrBase(sema, inst),
            .load => datas[@intFromEnum(inst)].ty_op.operand,
            .store, .store_safe, .set_union_tag => datas[@intFromEnum(inst)].bin_op.lhs,
            else => continue,
        };
        const through_alias = if (hook_field_ptr_inst) |alias| accessed_ref == alias.toRef() else false;
        if (accessed_ref == task_ref or through_alias) {
            abortCompilation("z lowering pass terminal sequence accesses the task after the on_finish hook", .{});
        }
    }
}

/// Emit the terminal state sequence: `.yielded` when the lowered zfn returned yielded, otherwise
/// the final state (`.canceled` or `.done` per the `checks_canceling` argument).
///
/// Nesting travels through the `Air.Block`/`Air.CondBr` body lists, not through instruction
/// adjacency, so nothing here joins the caller's owner-body list: every instruction below is
/// reachable as a cond arm or a block body. Adding them to that list would re-root each one
/// at the owner, duplicating it into a second body and stranding the arms.
fn emitTerminalSequence(
    sema: *Sema,
    pt: Zcu.PerThread,
    writer: *AirWriter,
    state_tag_ty: Type,
    sequence: TerminalSequence,
) Zcu.SemaError!void {
    const yielded_state_inst = try writer.appendSetUnionTag(
        sequence.state_ptr_inst.toRef(),
        try enumFieldRef(pt, state_tag_ty, TaskStateIndex.yielded),
    );
    const yield_br_inst = try writer.appendBr(sequence.outer_block_inst, .void_value);
    // Outer done arm: the canceling check nests one block deep, the spawn route stores
    // `.done` directly.
    // The terminal hook (when declared) runs after the final tag is committed, on every
    // final-state arm; without one a placeholder keeps the emitted shape identical.
    const hook_ref = try resolveTerminalHook(pt, sequence.ctx_ty);
    var hook_insts: [2]Air.Inst.Index = undefined;
    const hook_inst_count = try appendTerminalHook(writer, pt, hook_ref, sequence.ctx_ty, sequence.task_ref, &hook_insts);
    var outer_else: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer outer_else.deinit(sema.gpa);
    if (sequence.checks_canceling) {
        // @cancel = set-bit + @resume, all state switching inside
        // @resume - when the lowered zfn returns .done check task.canceling: true = driven by a
        // cancel request (rollback or cooperative finale) -> .canceled; false = natural
        // completion -> .done. The cancel flag is the task's canceling field, isomorphic
        // with the flag expandCancelOne reads.
        const bool_ty = Type.fromInterned(.bool_type);
        const cancel_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
            sequence.task_ref,
            TaskHeadLayout.canceling,
        );
        const is_canceling_inst = try writer.appendLoad(
            Air.internedToRef(bool_ty.toIntern()),
            cancel_ptr_inst.toRef(),
        );
        const canceled_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.canceled),
        );
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
        );
        // Nested native if: drive done -> (canceling ? canceled : done). Both then/else br
        // to join.
        const done_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = .void_type,
            .payload = 0,
        } } });
        const done_then_br_inst = try writer.appendBr(done_block_inst, .void_value);
        const done_else_br_inst = try writer.appendBr(done_block_inst, .void_value);
        const done_cond_inst = try writer.appendCondBr(
            is_canceling_inst.toRef(),
            &.{ canceled_state_inst, done_then_br_inst },
            &.{ done_state_inst, done_else_br_inst },
        );
        try setBlockBody(sema, done_block_inst, &.{done_cond_inst});
        try outer_else.appendSlice(sema.gpa, &.{ cancel_ptr_inst, is_canceling_inst, done_block_inst });
    } else {
        const done_state_inst = try writer.appendSetUnionTag(
            sequence.state_ptr_inst.toRef(),
            try enumFieldRef(pt, state_tag_ty, TaskStateIndex.done),
        );
        try outer_else.append(sema.gpa, done_state_inst);
    }
    // The arm is built in the order it executes: the canceling check above, the terminal hook, and
    // the join branch. Appending at each emission point keeps that order the emission's own, so no
    // slot count or unset slot has to be carried beside the members.
    try outer_else.appendSlice(sema.gpa, hook_insts[0..hook_inst_count]);
    // Everything from here on runs after the hook, which is the only task access this arm allows.
    const tail_start = outer_else.items.len;
    try outer_else.append(sema.gpa, try writer.appendBr(sequence.outer_block_inst, .void_value));
    const outer_cond_inst = try writer.appendCondBr(
        sequence.is_yielded_inst.toRef(),
        &.{ yielded_state_inst, yield_br_inst },
        outer_else.items,
    );
    try setBlockBody(sema, sequence.outer_block_inst, &.{outer_cond_inst});
    assertNoTaskAccessAfterHook(
        sema,
        outer_else.items,
        tail_start,
        sequence.task_ref,
        if (hook_inst_count == 2) hook_insts[0] else null,
    );
}

// ==== Pass entry, frame layout and prologue ====

/// Base interned types/refs the flat emitter derives once at entry (drive/spawn derive
/// their own - the member set differs). Pure intern-pool values: derive once, then unwrap
/// only the members used here. The mutex for the DriveStatus type lives in publishedDriveStatusType
/// (call it first - it doubles as the gate).
const BaseRefs = struct {
    pc_ty: Type,
    pc_ptr_ty_ref: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ty: Type,
    anyopaque_ptr_ty_ref: Air.Inst.Ref,
    opt_anyopaque_ty: Type,
    opt_anyopaque_ty_ref: Air.Inst.Ref,
    null_opt_anyopaque_ref: Air.Inst.Ref,

    fn derive(pt: Zcu.PerThread, drive_status_ty: Type, pc_ty: Type) Zcu.SemaError!BaseRefs {
        const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
        const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
        return .{
            .pc_ty = pc_ty,
            .pc_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, pc_ty)).toIntern()),
            .yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded),
            .done_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.done),
            .anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern()),
            .opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern()),
            .null_opt_anyopaque_ref = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern()),
            .anyopaque_ptr_ty = anyopaque_ptr_ty,
            .opt_anyopaque_ty = opt_anyopaque_ty,
        };
    }
};

/// DriveStatus type Sema resolved for this compilation (lazily cached, mutex-guarded read).
/// Null = no zfn has asked for it yet; every reader gates on that null before deriving base refs.
fn publishedDriveStatusType(zcu: *Zcu) ?Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_drive_status_ty == .none) return null;
    return .fromInterned(zcu.z_drive_status_ty);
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
fn assertLoweredAir(sema: *const Sema) void {
    // Cleanups are bodies this pass lays down too, and the expansion paths rewrite one when a z
    // instruction inside a `defer` expands, so the self-description check reaches them through
    // the sites that own them -- the same `.z_call` arm the search and the locator use.
    assertBodyShape(sema, airViewOf(sema).getMainBody(), 0);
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
    if (depth > max_body_nesting) return;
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
            const view = airViewOf(sema);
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
            const z_call_payload = airViewOf(sema).extraData(
                Air.ZCall,
                sema.air_instructions.items(.data)[idx].ty_pl.payload,
            ).data;
            if (z_call_payload.cleanup_len != 0) {
                const cleanup_body = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
                assertBodyShape(sema, cleanup_body.get(), depth + 1);
            }
            continue;
        }
        const children = childrenOf(sema, inst) orelse
            abortCompilation("container {s} {d} does not decode", .{ @tagName(tag), idx });
        for (children.bodies) |maybe_child| {
            const child = maybe_child orelse continue;
            assertBodyShape(sema, child.get(), depth + 1);
        }
    }
}

/// Slot type for the program counter of a lowered zfn with `suspend_point_count` suspend points. The pc holds a
/// dense index -- zero for the entry, one past a suspend ordinal for a resume -- so its largest value is the
/// suspend point count itself, and a narrow slot both shrinks the frame and lets the layout pack whatever
/// follows closer.
fn pcSlotType(suspend_point_count: usize) Type {
    if (suspend_point_count <= std.math.maxInt(u8)) return Type.fromInterned(.u8_type);
    if (suspend_point_count <= std.math.maxInt(u16)) return Type.fromInterned(.u16_type);
    return Type.fromInterned(.u32_type);
}

/// Why a frame slot exists: the analysis that placed the value into the locals group. Every slot
/// after the parameters is one of these, so the group's field count is the sum of these counts and
/// nothing can occupy a slot without naming which decision asked for it.
///
/// The members answer "whose storage is this", not "what made it need the frame". Two of them --
/// `alloc` and `register_value` -- can both be described as "does not survive a suspension on the
/// stack", but they are different analyses with different evidence (an address-derivation closure
/// over one local, a data-flow test over one definition and its readers), so they are different
/// slots to the reader who is asked which rule costs what.
///
/// A loop switch's operand is deliberately absent: its slot is an entry-zone alloca, which is the
/// `stack` placement and never a frame field. A member for it could only ever count zero, and a
/// source that cannot occur is the same mistake as a placement for values that have no storage.
const FrameSlotSource = enum {
    /// A `.alloc` local the promotion decision moved out of the native stack.
    alloc,
    /// A `zcall` result the delivery could not keep in the caller's own location.
    call_result,
    /// A `@yield` resume value read after a further suspension, filled by the resume value save.
    resume_value,
    /// A value-carrying container (`block`/`loop`/`inline_block`) whose delivery and reads do not
    /// share one segment.
    value_container,
    /// A register value whose definition and a read are separated by a suspension, so it parks in
    /// its slot where it is defined and reloads at every read (see `SpillPlan`).
    register_value,
};

/// Frame layout builder. A frame is a tuple whose field order is the contract every body kind
/// shares: the program counter first, the user parameters next, then the locals (frame-resident
/// local storage: promoted `alloc`s and the temporaries that need a home across a suspension) and
/// finally the child union.
/// Callers hand in the slot sets, so a layout stays a pure function of those sets instead of
/// tracking the shape of the body that asked for it.
///
/// Every slot in the locals group is named by the decision that asked for it, never by the reason
/// it needed the frame (see `FrameSlotSource`). A promoted `alloc` and a spilled register value are
/// the same kind of field here -- storage that has to outlive a suspension -- so they share one
/// group and one rank; what separates them is which analysis placed them, and that is a property of
/// the placement, not of the layout.
///
/// Role discipline: appends must follow the canonical group order above; a group may be
/// absent but the order never moves backwards (debug-checked). The accessors below answer
/// the group positions, so the position arithmetic lives here once instead of at every
/// construction site.
///
/// Order rationale: `pc` stays field 0 and the parameters stay fields `1..n` because every site
/// addresses the parameter section by slot position (`FrameLayout.param_base + slot_pos`), so those
/// two are pinned; every group after them is reached through a recorded field index, so their
/// order is free. What is left reads as identity, inputs, the storage the pass keeps in the frame,
/// and the child frame a callee writes into.
const FrameLayout = struct {
    /// Field index of the program counter: the one frame field every body kind addresses directly.
    const pc: usize = 0;
    /// First frame field after the program counter: the parameter slots follow it in declaration
    /// order, one per runtime parameter that has more than one possible value (see `paramNeedsSlot`).
    /// A site counts slots with its own cursor, never with the declared argument position.
    const param_base: usize = 1;

    types: std.ArrayListUnmanaged(InternPool.Index) = .empty,
    values: std.ArrayListUnmanaged(InternPool.Index) = .empty,
    /// Declared alignment per slot, aligned with `types`. `.none` means the slot takes whatever
    /// its own type asks for; anything else is a promise above that, which the layout keeps as a
    /// floor. Nothing records a declaration the slot type already satisfies: see `requireSlotAlign`.
    aligns: std.ArrayListUnmanaged(InternPool.Alignment) = .empty,
    /// The decision that asked for each locals-group slot, aligned with `types[local_start..]`.
    /// Recording it is what makes "the group's fields are exactly the placed values" a computable
    /// statement: `PlacementCounts.report` counts this list and compares the result with the tables
    /// that produced the placements, so a slot appended outside a counted placement fails instead of
    /// reading as full coverage.
    local_sources: std.ArrayListUnmanaged(FrameSlotSource) = .empty,
    // Group starts; only meaningful for groups the caller appended (see the has_ flags).
    // param_start/param_count stay total: the locals always start right after them, so an
    // empty locals group still has a well-defined base (empty groups occupy zero width).
    param_start: u32 = 0,
    param_count: u32 = 0,
    local_start: u32 = 0,
    child_start: u32 = 0,
    has_locals: bool = false,
    has_child: bool = false,
    // Highest group rank appended so far (pc = 0, params = 1, locals = 2, child = 3); later
    // appends must not move backwards.
    group_rank: u8 = 0,

    fn deinit(self: *FrameLayout, gpa: std.mem.Allocator) void {
        self.types.deinit(gpa);
        self.values.deinit(gpa);
        self.aligns.deinit(gpa);
        self.local_sources.deinit(gpa);
    }

    fn advance(self: *FrameLayout, rank: u8) void {
        alwaysAssert(self.group_rank <= rank, "frame layout group order moved backwards", .{});
        self.group_rank = rank;
    }

    /// Append a slot and return the field index it took. Every slot is a runtime field, so the
    /// tuple's value list stays `.none` (the frame carries no comptime fields).
    fn appendSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        try self.types.append(gpa, ty);
        try self.values.append(gpa, .none);
        try self.aligns.append(gpa, .none);
        return @intCast(self.types.items.len - 1);
    }

    /// Require a slot to start on `declared`, above the `natural` alignment its type already asks
    /// for. A slot whose storage came from a declaration carrying an alignment above its type's --
    /// an over-aligned local, or a child zone holding frames that are over-aligned -- has to keep
    /// that promise.
    ///
    /// Asking for no more than `natural` records nothing: the layout floors every request to
    /// `natural`, so the byte would promise nothing while still marking the whole frame tuple
    /// `any_aligned_fields`, which buys it extra words, a wider key and a distinct type identity.
    /// A frame carries that metadata only when its layout needs it.
    fn requireSlotAlign(
        self: *FrameLayout,
        slot: u32,
        declared: InternPool.Alignment,
        natural: InternPool.Alignment,
    ) void {
        if (!declared.compare(.gt, natural)) return;
        self.aligns.items[slot] = self.aligns.items[slot].max(declared);
    }

    fn appendPcSlot(self: *FrameLayout, gpa: std.mem.Allocator, pc_ty: Type) !void {
        alwaysAssert(self.types.items.len == 0, "frame layout pc must open the slot list", .{});
        self.advance(0);
        _ = try self.appendSlot(gpa, pc_ty.toIntern());
        self.param_start = @intCast(self.types.items.len);
    }

    fn appendParamSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !void {
        self.advance(1);
        _ = try self.appendSlot(gpa, ty);
        self.param_count += 1;
    }

    /// Append a slot to the locals group: frame-resident local storage, meaning every cell whose
    /// identity has to outlive a suspension -- a promoted `alloc`, a call result, a container
    /// result, a loop-switch operand, a yield resume value, a spilled register value. The name
    /// covers compiler temporaries as well as source `var`s, the same way `params` covers only the
    /// parameters that need a slot.
    ///
    /// `source` names the decision that asked for the slot; the layout does not branch on it. It is
    /// the argument rather than a comment because the counts and the instrument both read the group
    /// as a partition, and a partition whose members are unnamed cannot be reconciled with the
    /// events that report them.
    fn appendLocalSlot(
        self: *FrameLayout,
        gpa: std.mem.Allocator,
        ty: InternPool.Index,
        source: FrameSlotSource,
    ) !u32 {
        self.advance(2);
        if (!self.has_locals) {
            self.local_start = @intCast(self.types.items.len);
            self.has_locals = true;
        }
        try self.local_sources.append(gpa, source);
        return self.appendSlot(gpa, ty);
    }

    fn appendChildSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
        self.advance(3);
        alwaysAssert(!self.has_child, "frame layout appends one child slot", .{});
        self.child_start = @intCast(self.types.items.len);
        self.has_child = true;
        return self.appendSlot(gpa, ty);
    }

    /// Base of the locals group. Total: with no local appended the base is the position
    /// right after the params (an empty locals group occupies zero width there).
    fn localBase(self: *const FrameLayout) u32 {
        if (self.has_locals) return self.local_start;
        return self.param_start + self.param_count;
    }

    fn childSlot(self: *const FrameLayout) u32 {
        alwaysAssert(self.has_child, "frame layout child slot requires a child group", .{});
        return self.child_start;
    }

    /// The recorded group boundaries have to describe the slots that were actually appended: the
    /// starts are monotone in rank order, a present group owns at least one slot, an absent one
    /// leaves its start unset, and `param_count` counts exactly the param slots that follow the pc
    /// slot. Every frame field index the body reads is derived from these numbers, and the
    /// frame-byte instrument slices the slot list by them, so a boundary that disagrees with the list
    /// is a silent mis-offset rather than a visible failure -- an always-on check, not a debug one.
    fn assertLayout(self: *const FrameLayout) void {
        const len: u32 = @intCast(self.types.items.len);
        const after_params = self.param_start + self.param_count;
        alwaysAssert(after_params <= len, "frame layout boundaries run past the slots", .{});
        // The pc slot is field zero and the param slots follow it, so the locals start where
        // the params end; an empty group keeps its start unset and reports a zero width instead.
        if (self.has_locals) {
            alwaysAssert(self.local_start == after_params, "frame layout locals do not follow the params", .{});
            alwaysAssert(self.local_start < len, "frame layout locals group is empty", .{});
        } else {
            alwaysAssert(self.local_start == 0, "frame layout absent locals group keeps a start", .{});
            // An absent group occupies zero width, so whatever group exists next starts exactly
            // where the params end. Without this, a `param_count` short of the slots actually
            // appended would open a gap here while every check above stayed satisfied -- the silent
            // mis-offset the doc on this function promises to catch.
            if (self.has_child) {
                alwaysAssert(self.child_start == after_params, "frame layout child group leaves a gap", .{});
            } else {
                alwaysAssert(len == after_params, "frame layout slot list runs past the params", .{});
            }
        }
        // The child zone is the last group, so it starts right after the locals when they are
        // present, and right after the params when they are not.
        if (self.has_child) {
            // The child's start *is* the locals group's end when both exist, so overlap cannot be
            // spelled as an interval comparison: what is left to prove is that the group is not
            // empty, i.e. that the child does not land on the group's first slot.
            const min_child_start = if (self.has_locals) self.local_start + 1 else after_params;
            alwaysAssert(self.child_start >= min_child_start, "frame layout child slot lands on the locals group", .{});
            alwaysAssert(self.child_start < len, "frame layout child group is empty", .{});
        } else {
            alwaysAssert(self.child_start == 0, "frame layout absent child group keeps a start", .{});
        }
        // The recorded sources describe the locals group exactly: one entry per field in
        // `types[local_start..local_end]`. A source list that drifted from the slot list would make
        // the placement counts disagree with the frame they report on, silently, because both sides
        // are numbers a reader has no second opinion about.
        if (self.has_locals) {
            const local_end = if (self.has_child) self.child_start else len;
            alwaysAssert(local_end > self.local_start, "frame layout locals group is empty", .{});
            alwaysAssert(
                self.local_sources.items.len == local_end - self.local_start,
                "frame layout local sources do not match the locals group: sources={d} fields={d}",
                .{ self.local_sources.items.len, local_end - self.local_start },
            );
        } else {
            alwaysAssert(self.local_sources.items.len == 0, "frame layout absent locals group holds sources", .{});
        }
    }

    /// Close the layout into the frame tuple type. Field indices stay valid afterwards.
    fn tupleType(self: *const FrameLayout, gpa: std.mem.Allocator, pt: Zcu.PerThread) !Type {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        return .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
            .types = self.types.items,
            .values = self.values.items,
            .field_aligns = self.aligns.items,
        }));
    }
};

/// The frame field that holds user parameter `slot_pos`'s slot. The parameter frame order and the
/// ABI's user-parameter order are the same sequence, so every site that names a parameter's field --
/// the call setup that writes it, the prologue's check, the rewrite and the delivery admission --
/// derives the field through this one formula.
fn paramSlotFieldAt(slot_pos: usize) u32 {
    return @intCast(FrameLayout.param_base + slot_pos);
}

test "frame layout numbers the slots in group order and reaches all four ranks" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);

    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    try layout.appendParamSlot(gpa, .u32_type);
    try layout.appendParamSlot(gpa, .u32_type);
    const local_index = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const spilled_index = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    const child_index = try layout.appendChildSlot(gpa, .u32_type);

    // The pc is field zero and the params follow it, so the locals always start right after them.
    try std.testing.expectEqual(@as(usize, 0), FrameLayout.pc);
    try std.testing.expectEqual(@as(u32, 1), layout.param_start);
    try std.testing.expectEqual(@as(u32, 2), layout.param_count);
    try std.testing.expectEqual(@as(u32, 3), layout.localBase());

    // Every slot is a runtime field, so the value list mirrors the type list and stays `.none`.
    try std.testing.expectEqual(@as(usize, 6), layout.types.items.len);
    try std.testing.expectEqual(layout.types.items.len, layout.values.items.len);
    for (layout.values.items) |value| try std.testing.expectEqual(InternPool.Index.none, value);

    // The index a slot reports is the field index it took, which is what AIR addresses it by.
    try std.testing.expectEqual(@as(u32, 3), local_index);
    try std.testing.expectEqual(@as(u32, 4), spilled_index);
    try std.testing.expectEqual(@as(u32, 5), child_index);
    try std.testing.expectEqual(child_index, layout.childSlot());
    try std.testing.expectEqual(@as(u8, 3), layout.group_rank);

    // The two locals share one group whatever asked for them, and the sources record which
    // decision did: that list is the group's provenance, so a reader can tell a spilled value
    // from a promoted local without a second table.
    try std.testing.expectEqualSlices(
        FrameSlotSource,
        &.{ .alloc, .register_value },
        layout.local_sources.items,
    );
}

test "frame layout assert accepts the empty-group shapes and the full rank order" {
    const gpa = std.testing.allocator;
    // Parameter group only: no locals group, no child zone.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
        try layout.appendParamSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // A locals group and a child zone, with no parameter slot appended.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
        _ = try layout.appendLocalSlot(gpa, .u32_type, .value_container);
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // Every group present, with one slot per source.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
        try layout.appendParamSlot(gpa, .u32_type);
        inline for (@typeInfo(FrameSlotSource).@"enum".fields) |field| {
            _ = try layout.appendLocalSlot(gpa, .u32_type, @field(FrameSlotSource, field.name));
        }
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
        // Every member is covered by construction, so a source added to the enum without a slot
        // here (or a member removed without its slot) cannot leave the group partly described.
        try std.testing.expectEqual(
            @as(usize, @typeInfo(FrameSlotSource).@"enum".fields.len),
            layout.local_sources.items.len,
        );
    }
}

test "pc slot type narrows to the widest rank the dispatch has to address" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}

test "frame layout keeps the locals base total when no local was appended" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);

    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    try layout.appendParamSlot(gpa, .u32_type);

    // An empty group occupies zero width, so the base must not read an unset local_start.
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
    // The child group may follow the params directly; the rank only has to not move backwards.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 2), layout.childSlot());
    try std.testing.expectEqual(@as(u32, 2), child_index);
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
}

test "a slot records a declared alignment only when it exceeds its type's own" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);

    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    const slot = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const natural: InternPool.Alignment = .@"4";

    // A declaration the type already satisfies would floor to the same offset, so it records
    // nothing; the byte alone would mark the whole frame tuple `any_aligned_fields`.
    layout.requireSlotAlign(slot, .@"4", natural);
    try std.testing.expectEqual(InternPool.Alignment.none, layout.aligns.items[slot]);
    layout.requireSlotAlign(slot, .@"2", natural);
    try std.testing.expectEqual(InternPool.Alignment.none, layout.aligns.items[slot]);

    // One that exceeds it is the promise the layout has to keep.
    layout.requireSlotAlign(slot, .@"16", natural);
    try std.testing.expectEqual(InternPool.Alignment.@"16", layout.aligns.items[slot]);

    // A weaker later request cannot lower what a stronger one already claimed.
    layout.requireSlotAlign(slot, .@"8", natural);
    try std.testing.expectEqual(InternPool.Alignment.@"16", layout.aligns.items[slot]);
}

test "frame layout accepts a repeated rank and refuses to move backwards" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);

    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    _ = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    // A second local stays in the same group and keeps the group start where it was, whatever
    // asked for it.
    _ = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    try std.testing.expectEqual(@as(u32, 1), layout.localBase());
    try std.testing.expectEqual(@as(u32, 1), layout.local_start);
    _ = try layout.appendLocalSlot(gpa, .u32_type, .value_container);
    try std.testing.expectEqual(@as(u32, 1), layout.local_start);
    // The pc occupies field zero, so the child zone starts at slot four, not three.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 4), child_index);
    // Moving backwards is refused by an always-on check (not a debug assertion), so a
    // mis-ordered append fails in every build mode of the compiler.
    try std.testing.expectEqual(@as(u8, 3), layout.group_rank);
}

/// Frame access material shared by every body kind: the cast frame pointer and the program
/// counter slot pointer. Construction only; the caller places the pair in the emitted body. There is
/// one such caller -- the flat path lays both down at the head of the body, ahead of the entry
/// dispatch -- so where the pair lands is a local decision, not a per-body-kind one. That position
/// is what the rest of the prologue and every suspend point need: every other slot pointer is a
/// field of the frame pointer, and the pc slot pointer has to dominate the constant pc store each
/// suspend point emits.
const FrameAccess = struct {
    frame_ptr_inst: Air.Inst.Index,
    pc_ptr_inst: Air.Inst.Index,
};

fn emitFrameAccess(
    writer: *AirWriter,
    frame_ptr_ty_ref: Air.Inst.Ref,
    frame_arg_ref: Air.Inst.Ref,
    pc_ptr_ty_ref: Air.Inst.Ref,
) Zcu.SemaError!FrameAccess {
    const frame_ptr_inst = try writer.appendBitcast(frame_ptr_ty_ref, frame_arg_ref);
    const pc_ptr_inst = try writer.appendFieldPtr(pc_ptr_ty_ref, frame_ptr_inst.toRef(), FrameLayout.pc);
    return .{ .frame_ptr_inst = frame_ptr_inst, .pc_ptr_inst = pc_ptr_inst };
}

/// One frame parameter's field pointer. The placement decides where the load lands: the prologue,
/// a reader, a container preheader, or a cleanup entry; every load reads through this pointer.
fn emitParamFieldPtr(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    frame_ptr_inst: Air.Inst.Index,
    arg_inst: Air.Inst.Index,
    field: u32,
) Zcu.SemaError!Air.Inst.Index {
    const arg_ty = dataOf(writer.sema, arg_inst).arg.ty.toType();
    const arg_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, arg_ty)).toIntern());
    return writer.appendFieldPtr(arg_ptr_ty_ref, frame_ptr_inst.toRef(), field);
}

/// A load of one frame parameter through its field pointer. The slot holds the argument's own type,
/// so the load's type is the `.arg`'s: every placement reads through this one derivation -- the
/// prologue, a cleanup entry, a container preheader, a reader, and the delivery that re-reads a
/// parameter's destination after a continuation label.
fn appendParamLoad(writer: *AirWriter, field_ptr: Air.Inst.Index, arg_inst: Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
    const arg_ty = dataOf(writer.sema, arg_inst).arg.ty.toType();
    return writer.appendLoad(Air.internedToRef(arg_ty.toIntern()), field_ptr.toRef());
}

/// Non-void result location: unwrap the hidden result argument (`?*anyopaque`) and cast it
/// to `*UserRet`. Derived once at the entry, so it stays valid across resumes.
const ResultPointer = struct {
    ref: Air.Inst.Ref,
    insts: [2]Air.Inst.Index,
};

fn emitResultPointer(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    anyopaque_ptr_ty_ref: Air.Inst.Ref,
    result_arg_ref: Air.Inst.Ref,
    result_ty: Type,
) Zcu.SemaError!ResultPointer {
    const optional_value = try writer.appendOptionalPayload(anyopaque_ptr_ty_ref, result_arg_ref);
    const result_ptr_cast = try writer.appendBitcast(
        Air.internedToRef((try naturalPtrType(pt, result_ty)).toIntern()),
        optional_value.toRef(),
    );
    return .{ .ref = result_ptr_cast.toRef(), .insts = .{ optional_value, result_ptr_cast } };
}

/// Entry dispatch material: load the program counter and switch on it. The label that follows
/// the dispatch is the caller's (first entry lands on label 0).
const EntryDispatch = struct {
    pc_load_inst: Air.Inst.Index,
    dispatch_inst: Air.Inst.Index,
};

fn emitEntryDispatch(
    writer: *AirWriter,
    pc_ptr_ref: Air.Inst.Ref,
    pc_ty: Type,
    target_labels: []const u32,
) Zcu.SemaError!EntryDispatch {
    const sema = writer.sema;
    const pc_load_inst = try writer.appendLoad(Air.internedToRef(pc_ty.toIntern()), pc_ptr_ref);
    // The out-of-range path is unreachable: the pass is the only writer of the pc, it stores zero
    // for the entry and a suspend ordinal one past a suspend point for a resume, so every load is
    // a listed case. Claiming that is what lets the optimizer bound the pc instead of treating it
    // as an address that came from anywhere.
    const out_of_range = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    // The case values and jumps are built before the switch payload: the payload is written in one
    // reserved stretch, so nothing may append between its reserve and its last word.
    const case_values = try sema.gpa.alloc(Air.Inst.Ref, target_labels.len);
    defer sema.gpa.free(case_values);
    const cases = try sema.gpa.alloc(SwitchCasePlan, target_labels.len);
    defer sema.gpa.free(cases);
    for (target_labels, 0..) |target_label, index| {
        const case_int = try sema.pt.intValue(pc_ty, index);
        case_values[index] = Air.internedToRef(case_int.toIntern());
        cases[index] = .{
            .items = case_values[index..][0..1],
            .ranges = &.{},
            .body = try writer.appendZBr(target_label),
            .hint = .none,
        };
    }
    const dispatch_inst = try writer.appendSwitchBr(pc_load_inst.toRef(), cases, out_of_range, .none);
    return .{ .pc_load_inst = pc_load_inst, .dispatch_inst = dispatch_inst };
}

/// Wording for a tag the operand walk does not model and the pass acknowledges as unsupported in a
/// zfn body, for the refusal the rewrite walks report. The labels below are the decision record: the
/// walk lockstep gate requires them to equal its acknowledged unsupported set, so covering one of
/// these tags later, or leaving a new one unmodeled, stops the gate until the wording is revisited.
/// Every other tag reaching this function is a coverage miss in the walk, not a shape a program
/// wrote, so it fails loudly here instead of inventing wording; the body-walk refusals that can name
/// an unlowered tag are `.decode.air`.
fn walkUnsupportedNote(tag: Air.Inst.Tag) []const u8 {
    // The target is not the constraint: Sema admits these instructions only on the target that owns
    // them, and the body walk then refuses them anyway, because a zfn body is emitted by this pass
    // and the pass has no lowering for them. Saying "only available on the wasm target" here would
    // name a target the compilation is already using, so the note names the body instead.
    return switch (tag) {
        .wasm_memory_size => "a zfn body cannot use `@wasmMemorySize`",
        .work_group_id, .work_group_size, .work_item_id => "a zfn body cannot use a work-group builtin (`@workGroupId`, `@workGroupSize` or `@workItemId`)",
        else => abortCompilation("operand walk has no arm for {s} and no unsupported-tag wording", .{@tagName(tag)}),
    };
}

/// Lower one function body, plain or zfn. An unlowered z instruction at exit is reported here, at
/// the function source: a fresh Sema error when the compilation has no recorded error yet, a log
/// line otherwise (a second error would only double-report an already-failing compile). The backend
/// z instruction arms stay as the anti-miscompile backstop only.
pub fn lowerFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const func = zcu.funcInfo(func_index);
    const is_zfn = Type.fromInterned(func.ty).isZFn(zcu);
    // Every zfn body is laid down against the zfn ABI the context type defines: head field order,
    // result slot, and the `init`/`on_finish` signatures the pass calls without re-reading them. Sema
    // validates both signatures and publishes that type wherever a task is created, driven,
    // suspended, or observed, and a zfn body only exists once something drove or spawned it, so
    // assert it was published before a body is lowered. Presence only here: the identity is compared
    // at the two places that spell the shape out (the terminal hook and the spawn head's ctx field),
    // because deriving the type from the task type's field table does not work on every path (an
    // inferred-error-set spawn re-enters body analysis while that instantiation is still being
    // resolved).
    if (is_zfn and zcu.z_validated_ctx_ty == .none) {
        abortCompilation("zfn body lowered before Sema validated its context type", .{});
    }

    var record: FnLoweringRecord = .{ .is_zfn = is_zfn };
    // First failure for the terminal report. The expansions and the plan walk return their cause;
    // this body boundary keeps the first one and owns the rollback.
    var first_failure: ?Failure = null;
    // `sema.air_instructions` holds this body alone: `Sema.analyzeBody` hands the tables over to its
    // caller and empties them on return, so scanning the whole table is scanning the body. That is
    // what makes the per-body counters below -- and the two `abortCompilation` calls that read
    // them -- correct; the premise lives in a different file, which is why it is stated here rather
    // than assumed.
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .z_yield => record.z_yield_count += 1,
            .z_call => record.z_call_count += 1,
            .z_spawn => record.z_spawn_count += 1,
            .z_resume => record.z_resume_count += 1,
            .z_cancel => record.z_cancel_count += 1,
            .z_task => record.z_task_count += 1,
            else => {},
        }
        // z_yield/z_task may only appear inside zfn bodies (gated by AstGen;
        // zfn cannot be inline so inlining cannot carry them along; z instructions are
        // banned in comptime blocks). Violation = Sema-side bug.
        alwaysAssert(tag != .z_yield or is_zfn, "z_yield outside a zfn body", .{});
        alwaysAssert(tag != .z_task or is_zfn, "z_task outside a zfn body", .{});
    }

    const z_inst_count = record.z_yield_count + record.z_call_count + record.z_spawn_count +
        record.z_resume_count + record.z_cancel_count + record.z_task_count;
    log.debug("z-inst-counts: func={d} is_zfn={} z_insts={d} z_yield={d} z_call={d} z_spawn={d} z_resume={d} z_cancel={d} z_task={d}", .{
        @intFromEnum(func_index), is_zfn,                z_inst_count,
        record.z_yield_count,     record.z_call_count,   record.z_spawn_count,
        record.z_resume_count,    record.z_cancel_count, record.z_task_count,
    });

    // Two steps, in this order, for every analyzed body.
    //
    // The driver expansion first rewrites the driver z instructions into ordinary AIR, wherever
    // they sit: the same expanders serve a plain function and a zfn body, because the spawn stores
    // the lowered zfn address in the task head and the drive reads it back from there, so neither cares
    // which kind of body the z instruction came from. Their order does not matter either (each
    // rewrites only its own z instructions), they are append-only (value and index references stay stable),
    // and each inner loop consumes one z instruction per round, so they converge with no cap. A z instruction that
    // cannot be expanded stays in the AIR and the exit check below reports it.
    //
    // The zfn lowering then registers the frame type and lays the body down with its prologue,
    // entry dispatch and terminal tail, which is also where `@task()` becomes a read of the hidden
    // task parameter -- an ABI fact only this step knows. It runs for every zfn body whatever the
    // AIR holds, including one whose z constructs all sat in branches Sema pruned: the front end
    // judges the source form and this step judges the AIR, so neither sees the other's fact. Without
    // that rule the shape would fall through every route: not lowered, it would register no frame
    // type and fail later as whatever touched it first, as a generic spawn refusal pointing away from
    // the declaration that is actually misshapen. The emitter carries a body with no call site (a
    // spawn-only zfn is one), so the shape is admitted rather than refused.
    //
    // A zfn body's `@spawn` sites belong to the zfn lowering, between its layout and its emission:
    // a site sizes the spawned task's allocation from the target frame and types its prologue from it,
    // so it can only run once every frame it reads is published -- its own (a worker spawning its
    // own type) and its partner's (a mutual pair, where each member publishes before expanding).
    // The driver expansion therefore handles only the drives there; a plain body has no frame and
    // expands its sites during driver expansion, where the drive order is still the whole story.
    //
    // The front end bans a body that mixes a source-level zcall with @yield. A @spawn is not a
    // source zcall (AstGen's `has_call` tracks only `zcall`), and its first drive is an ordinary
    // `.call`, so the AIR's `.z_call` tags are exactly the calls the ban is about. Seeing one next
    // to a yield here means the two layers disagree about a program the compiler built itself, so
    // it crashes instead of picking a lowering for a shape the semantics do not define.
    if (record.z_yield_count > 0 and record.z_call_count > 0) {
        abortCompilation("zfn body holds both a source zcall and @yield (the front end admits one or the other)", .{});
    }

    // A zfn body rolls back as a whole -- the expansions included -- so the snapshot is taken before
    // driver expansion. Plain functions take none: their expansions rewrite in place, and a failure is
    // reported as an unlowered z instruction, which already fails the compilation the body would
    // have been emitted in.
    var snapshot: ?AirSnapshot = if (is_zfn) try AirSnapshot.capture(sema) else null;
    defer {
        if (snapshot) |*held| held.release(sema);
    }

    const driver_z_insts = record.z_spawn_count + record.z_resume_count + record.z_cancel_count;
    if (driver_z_insts > 0) {
        if ((try expandDrive(pt, sema)).failureOrNull()) |failure| {
            if (first_failure == null) first_failure = failure;
        }
        // A zfn body's spawn sites wait for its own layout: a site sizes the spawned task's
        // allocation from the target frame and types the prologue's frame pointer from it, so a
        // worker spawning its own type has no frame to read until this body published one, and a
        // mutual pair reads the partner's layout the same way (each member publishes before it
        // expands anything). The emitter expands them, right after publishing; a plain body has no
        // frame of its own, so it keeps this order.
        if (!is_zfn) {
            if ((try expandSpawn(pt, sema)).failureOrNull()) |failure| {
                if (first_failure == null) first_failure = failure;
            }
        }
    }

    if (is_zfn) {
        switch (try lowerZFnBody(pt, func_index, sema)) {
            .ok => record.is_lowered = true,
            .failure => |failure| {
                if (first_failure == null) first_failure = failure;
                if (snapshot) |*held| held.restore(sema) else abortCompilation("zfn lowering without a snapshot", .{});
                dropFrameKeys(pt, func_index);
            },
        }
    }

    // Runs even where the block above rolled the body back: the restore truncated `air_instructions`,
    // shrank `air_extra` and re-pointed the cleanup ranges at it, so a member index or a cleanup range
    // left dangling by that is exactly what this catches. The report below reads the restored AIR
    // only to count z instruction tags, which cannot see a dangling index.
    assertLoweredAir(sema);

    // Unlowered z instructions have nowhere else to go: the backend arms exist only to stop a
    // miscompile, so the pass reports them here, at the function source. A clean compilation gets a
    // fresh error;
    // a compilation that is already failing gets a bare `error.AnalysisFail` with no second
    // diagnostic, which the caller records as a transitive failure and keeps out of codegen (a
    // second error would only double-report).
    // A lowering path that succeeded may orphan the z instructions it replaced (dead code the backend
    // never visits; checkLoweredAir already proved the reachable bodies clean), so only a body that was
    // not lowered can hand a live z instruction over. Plain functions never orphan (in-place expansion
    // only), and a failure restores the pristine body, where table presence equals reachability.
    const lowered = record.is_lowered;
    const unlowered_count = countUnloweredZInsts(sema.air_instructions.items(.tag));
    // A body that was not lowered reaches this check two ways: it kept a z instruction, or the
    // path that ran failed and rolled the body back to one that never carried any (every z
    // construct sat in a branch Sema pruned). The first report names the unlowered instruction;
    // the second has nothing to point at, so it names the failure -- without it the declaration
    // would fail here silently and surface later from whatever touched the function first.
    const not_lowered_with_z_inst = unlowered_count != 0 and (!is_zfn or !lowered);
    const not_lowered_without_z_inst = unlowered_count == 0 and is_zfn and !lowered and first_failure != null;
    if (not_lowered_with_z_inst or not_lowered_without_z_inst) {
        if (zcu.failed_analysis.count() != 0 or zcu.transitive_failed_analysis.count() != 0) {
            const failure_tag: []const u8 = if (first_failure) |failure| failure.debugTag() else "-";
            const failure_detail: []const u8 = if (first_failure) |failure| failure.debugDetail() else "-";
            // A condition line, not a failure signal: this branch is taken because a *user* error is
            // already recorded (`failed_analysis` holds Sema's diagnostics), and the user is about to
            // read that error. A second, compiler-flavoured line next to their typo reads like a bug
            // report; `--debug-log z_lowering` still shows it to whoever is chasing a compiler problem,
            // and a line meant to be always-on would need a gate of its own instead.
            log.debug(
                "unlowered: func={d} z_insts={d} failure_class={s} failure_detail={s}",
                .{ @intFromEnum(func_index), unlowered_count, failure_tag, failure_detail },
            );
            // Fail without a diagnostic: the caller records this body as a transitive failure
            // (no `failed_analysis` entry) and never queues it for codegen.
            return error.AnalysisFail;
        } else {
            // An unlowered instruction names itself; a body the failure rolled back has none, so the
            // declaration is the subject instead.
            const unlowered_tag: ?Air.Inst.Tag = if (not_lowered_with_z_inst)
                firstUnloweredTag(sema.air_instructions.items(.tag)) orelse
                    abortCompilation("unlowered z instruction without a tag", .{})
            else
                null;
            return reportFailureAtSource(sema, fn_src, first_failure, unlowered_tag);
        }
    }
}

/// The two lines every internal failure opens with: the compiler-failed wording and the note that says
/// the program is not at fault. Neither line names the case -- the caller adds one note naming the
/// check or the unlowered instruction, because a failure that names itself in the opening line and a
/// names itself in a note are read (and grepped) differently.
fn beginInternalError(sema: *Sema, fn_src: Zcu.LazySrcLoc) Zcu.SemaError!*Zcu.ErrorMsg {
    const msg = try sema.errMsg(
        fn_src,
        "z lowering pass: internal compiler error",
        .{},
    );
    try sema.errNote(fn_src, msg, "this is a compiler bug, not a problem with the program", .{});
    return msg;
}

/// Report a failure at the function's source. `first_failure` is the first cause the lowering
/// recorded; `unlowered_tag` is the evidence a plain function left behind when no first cause was
/// recorded. At least one must supply the report; a recorded first cause wins, because an unlowered
/// instruction is fallback evidence and cannot explain why the body failed. A report with neither is
/// a contract break, not a user error.
///
/// The shape and internal families never share wording: a shape names the construct the user wrote,
/// while an internal check says the compiler failed and keeps its check name in a note where the
/// teeth gate still finds it.
fn reportFailureAtSource(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    first_failure: ?Failure,
    unlowered_tag: ?Air.Inst.Tag,
) Zcu.SemaError {
    const failure: Failure = if (first_failure) |known| known else .{
        .internal = .{ .unlowered_z_inst = unlowered_tag orelse
            abortCompilation("failure report without a first cause or an unlowered instruction", .{}) },
    };
    const err_msg = switch (failure) {
        .shape => |shape| try reportShapeFailure(sema, fn_src, shape),
        .internal => |internal| try reportInternalFailure(sema, fn_src, internal),
    };
    return sema.failWithOwnedErrorMsg(null, err_msg);
}

/// Word a shape failure. The construct is the subject: naming the untouched z instruction would
/// point the user away from the instruction the walk could not rewrite, and an origin name is a
/// place in the pass rather than a fact about the program. An internal step never reaches here: its
/// origin cannot be worded as a construct, which is why it is not in `Shape`.
fn reportShapeFailure(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    shape: Failure.Shape,
) Zcu.SemaError!*Zcu.ErrorMsg {
    return switch (shape) {
        .nesting_limit => sema.errMsg(
            fn_src,
            "z lowering pass could not lower this zfn: control-flow nesting deeper than {d} levels is not supported",
            .{max_body_nesting},
        ),
        .instruction => |tag| sema.errMsg(
            fn_src,
            "z lowering pass could not lower this function: {s}",
            .{walkUnsupportedNote(tag)},
        ),
        .spawn => |limit| switch (limit) {
            .frame_too_large => |info| sema.errMsg(
                fn_src,
                "z lowering pass could not lower this @spawn: the task head plus root frame needs " ++
                    "{d} bytes (root frame {d}), but the task head stores the allocation size " ++
                    "in a u32 (maximum {d})",
                .{ info.allocation_size, info.frame_size, info.max_size },
            ),
            .alignment_too_large => |info| sema.errMsg(
                fn_src,
                "z lowering pass could not lower this @spawn: the allocation needs {d}-byte alignment; " ++
                    "the task head's alloc_align field is a u16, whose largest power-of-two alignment " ++
                    "is {d} bytes",
                .{ info.alignment, info.max_alignment },
            ),
        },
    };
}

/// Word an internal failure. The case names itself in a note; the body is the pass's own artifact,
/// so the opening line says the compiler failed rather than pointing at a program shape.
fn reportInternalFailure(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    internal: Failure.Internal,
) Zcu.SemaError!*Zcu.ErrorMsg {
    const msg = try beginInternalError(sema, fn_src);
    switch (internal) {
        .check => |check| switch (check) {
            .emitted_body => |violation| try sema.errNote(
                fn_src,
                msg,
                "the emitted body failed `{s}`",
                .{violation.token()},
            ),
            .lowered_air => |violation| try sema.errNote(
                fn_src,
                msg,
                "the lowered AIR failed `{s}`",
                .{violation.token()},
            ),
            .plan_audit => |reason| try sema.errNote(
                fn_src,
                msg,
                "the plan audit could not account for this body: {s}",
                .{reason},
            ),
            .body_tree_audit => |audit| try sema.errNote(
                fn_src,
                msg,
                "the body tree audit failed `{s}`",
                .{audit.token()},
            ),
        },
        // A failed read names what it could not read; the token alone is a place in the pass.
        .decode => |decode| try reportDecodeNote(sema, fn_src, msg, decode),
        // A z instruction nothing expanded: the pass's own bookkeeping is the only thing missing, so
        // the tag names what survived. A note, not the opening line, because the same opening must
        // read correctly for a plain function and for a zfn -- the side exit runs for both.
        .unlowered_z_inst => |unlowered_tag| try sema.errNote(
            fn_src,
            msg,
            "`{s}` was not expanded",
            .{@tagName(unlowered_tag)},
        ),
    }
    return msg;
}

/// Word a failed read: what it could not read, then the step that refused. Both halves are needed --
/// the origin names a place in the pass, and the note says which of the pass's reads failed there.
fn reportDecodeNote(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    msg: *Zcu.ErrorMsg,
    decode: Failure.Internal.Decode,
) Zcu.SemaError!void {
    const subject = decode.subject();
    try sema.errNote(fn_src, msg, "could not read {s} (`{s}`)", .{ subject, decode.detail() });
}

/// Count the unlowered z instructions the exit check reports -- the tags `Air.isZFrontendTag` names,
/// which are also the ones the success-path assert rejects and the backend's backstop reports.
///
/// `z_task` counts too. It is value-shaped, but nothing lowers it on the way out: the emitter
/// rewrites it, and the backend reports an unlowered instruction instead of guessing, so a body that
/// keeps one is as unlowered as a body that keeps any other frontend tag. Excluding it would hide
/// exactly the instruction the assert is about to reject; naming it first would blame a prologue
/// artifact instead of the z instruction that failed, which is why the count covers all six while
/// `firstUnloweredTag` prefers an expandable tag.
/// The inserted `z_label`/`z_br`/`z_cond_br` are the ones that do not count: they are what the pass
/// leaves *for* codegen.
fn countUnloweredZInsts(tags: []const Air.Inst.Tag) usize {
    var count: usize = 0;
    for (tags) |tag| {
        if (Air.isZFrontendTag(tag)) count += 1;
    }
    return count;
}

/// First unlowered z instruction for the error report, over the same predicate as `countUnloweredZInsts`
/// (so a non-zero count always names a tag; the `orelse` at the call site is a tripwire against a
/// future second scan drifting away). `z_task` is named only when nothing else is left: it is a
/// prologue artifact the emitter rewrites, and `@task()` usually stands earlier in the body than the
/// z instruction that failed, so naming it first would blame the wrong construct.
fn firstUnloweredTag(tags: []const Air.Inst.Tag) ?Air.Inst.Tag {
    var task_only: ?Air.Inst.Tag = null;
    for (tags) |tag| {
        if (!Air.isZFrontendTag(tag)) continue;
        switch (tag) {
            .z_task => {
                if (task_only == null) task_only = tag;
            },
            else => return tag,
        }
    }
    return task_only;
}

// The reporter has to see what the success-path assert rejects: `z_task` is value-shaped, but
// nothing lowers it on the way out, so a scan that stopped at the five source-spelled z instructions
// would leave a kept `z_task` unnamed. The inserted labels are the mirror case -- they are what the
// pass leaves for codegen, so counting them would make every lowered body look unlowered. When a
// prologue artifact and an expandable z instruction both survive, the expandable one is the subject.
test "the unlowered report counts and names every z instruction, and leaves the inserted labels alone" {
    const tags = [_]Air.Inst.Tag{ .arg, .z_task, .z_label, .ret, .z_call };
    try std.testing.expectEqual(@as(usize, 2), countUnloweredZInsts(&tags));
    try std.testing.expectEqual(Air.Inst.Tag.z_call, firstUnloweredTag(&tags).?);
    const prologue_only = [_]Air.Inst.Tag{ .arg, .z_task };
    try std.testing.expectEqual(Air.Inst.Tag.z_task, firstUnloweredTag(&prologue_only).?);
    try std.testing.expectEqual(null, firstUnloweredTag(&[_]Air.Inst.Tag{ .arg, .z_label, .z_cond_br }));
}

// The unlowered question has one answer, asked from three places (this file's reporter, its success-path
// assert, and the backend's backstop). The fork's tags have to land in exactly one of the two
// classes, so a new z instruction cannot be quietly counted as already lowered. Both counts are
// pinned too: moving a tag from one class to the other is a decision, not a detail.
test "the frontend-tag predicate splits the fork's tags into exactly the frontend and the inserted" {
    var frontend_tags: usize = 0;
    var inserted_count: usize = 0;
    for (std.enums.values(Air.Inst.Tag)) |tag| {
        if (!std.mem.startsWith(u8, @tagName(tag), "z_")) continue;
        const is_frontend_tag = Air.isZFrontendTag(tag);
        try std.testing.expect(is_frontend_tag != Air.isZInsertedTag(tag));
        if (is_frontend_tag) frontend_tags += 1 else inserted_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 6), frontend_tags);
    try std.testing.expectEqual(@as(usize, 3), inserted_count);
}

/// The members of one switch arm: `case_idx` names a case, `null` names the else body. Switch
/// payloads keep every body inline behind that case's items and ranges, so an arm is only
/// reachable by walking the cases. The iterator borrows from the view's extra snapshot, so the
/// offset handle is taken at the borrow point, before any append can move the backing store.
fn switchArmOf(sema: *const Sema, owner: Air.Inst.Index, case_idx: ?u32) ?BodyRef {
    const view = airViewOf(sema);
    var case_iter = view.unwrapSwitch(owner).iterateCases();
    if (case_idx) |wanted| {
        while (case_iter.next()) |switch_case| {
            if (switch_case.idx == wanted) return bodyRefFromSlice(sema, switch_case.body);
        }
        return null;
    }
    while (case_iter.next()) |_| {}
    return bodyRefFromSlice(sema, case_iter.elseBody());
}

/// Members of a tabled body, read back from its owner's payload. The dispatch mirrors
/// walkBody's registration (one place per body kind). The main body has no owner (callers
/// hold its slice themselves); null = body kind not tabled or payload not understood.
/// Returned as an offset handle: the caller reads through get, so later appends cannot
/// dangle it.
fn bodyRefFromOwner(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    const info = body_tree.bodies.items[body_id];
    const owner = info.owner orelse return null;
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    switch (info.body_kind) {
        // A cleanup's members are the ones Sema recorded for the site, in the same `air_extra`
        // shape every other body has; the site's payload names the range, so the re-point every
        // expansion does is visible here without a table to keep in step.
        .cleanup_body => return cleanupBodyOf(sema, owner),
        .block_body, .loop_body => {
            const block_extra = view.extraData(Air.Block, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, block_extra.end, block_extra.data.body_len);
        },
        .then_body, .else_body => {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(owner)].pl_op.payload);
            if (info.body_kind == .then_body)
                return borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            return borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
        },
        .try_body => {
            // try (pl_op + Try) and try_ptr (ty_pl + TryPtr) share the slot: dispatch on
            // the owner tag (closed set - both register in walkBody above). Anything else
            // is our own registration bug, fail loud (firstUnloweredTag precedent).
            const owner_tag = tagOf(sema, owner);
            if (owner_tag == .try_ptr or owner_tag == .try_ptr_cold) {
                const try_ptr_extra = view.extraData(Air.TryPtr, datas[@intFromEnum(owner)].ty_pl.payload);
                return borrowBody(sema, try_ptr_extra.end, try_ptr_extra.data.body_len);
            }
            if (owner_tag == .@"try" or owner_tag == .try_cold) {
                const try_extra = view.extraData(Air.Try, datas[@intFromEnum(owner)].pl_op.payload);
                return borrowBody(sema, try_extra.end, try_extra.data.body_len);
            }
            return abortCompilation("try_body owned by a non-try instruction", .{});
        },
        .inline_body => {
            const inline_extra = view.extraData(Air.DbgInlineBlock, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
        },
        .case_body => {
            const case_idx = switch (info.key) {
                .case_idx => |case_idx| case_idx,
                else => abortCompilation("switch case body without a case index", .{}),
            };
            return switchArmOf(sema, owner, case_idx);
        },
        .switch_else_body => return switchArmOf(sema, owner, null),
        .main => return null,
    }
}

// ==== Child frame helpers ====

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// earlier candidate so the choice stays independent of visit order. Alignment is not decided here --
/// the slot declares the strictest alignment of its candidates, so a smaller frame asking for more is
/// served by where the slot sits, not by a different storage type.
fn widerChildFrameType(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    if (candidate.abiSize(zcu) > ty.abiSize(zcu)) return candidate;
    return ty;
}

// ==== Call site decoding (CallSite) ====

/// Decode one call site's z instruction into a `CallSite` record (the callee/argument-count/frame rules the
/// top-level scan enforces). `.failure` means the decoder could not shape a site that the caller
/// reached. Shared by the top-level scan and the catch-join admission so both admit exactly the
/// same call sites. The callee-body query is the
/// upstream read the scan already performs; miss paths append no AIR.
fn decodeCallSite(
    pt: Zcu.PerThread,
    sema_mut: *Sema,
    z_inst: Air.Inst.Index,
) Zcu.SemaError!FailureOr(CallSite) {
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(z_inst)] != .z_call) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const callee_result_ty: Type = datas[@intFromEnum(z_inst)].ty_pl.ty.toType();
    const z_call_payload = airViewOf(sema).extraData(
        Air.ZCall,
        datas[@intFromEnum(z_inst)].ty_pl.payload,
    ).data;
    const inner_call_inst = z_call_payload.inner_call;
    if (tags[@intFromEnum(inner_call_inst)] != .call) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const call_op = datas[@intFromEnum(inner_call_inst)].pl_op;
    const call_payload = call_op.payload;
    const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
    if (extra_idx < z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const call_arg_refs: []const Air.Inst.Ref =
        @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
    const user_arg_refs: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
    const callee_ref = call_op.operand;
    const callee_value = (sema_mut.resolveValue(callee_ref) catch {
        return .{ .failure = decodeAirFailure("decode") };
    }) orelse {
        return .{ .failure = decodeAirFailure("decode") };
    };
    const interned_index = callee_value.toIntern();
    if (ip.indexToKey(interned_index) != .func) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse {
        return .{ .failure = decodeAirFailure("decode") };
    };
    if (callee_info.comptime_bits != 0) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    if (callee_info.param_types.len < z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    if (user_arg_refs.len != callee_info.param_types.len - z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    var site = CallSite{
        .callee_ref = callee_ref,
        .user_args = .empty,
        .frame_ty = undefined,
        .callee_result_ty = callee_result_ty,
    };
    errdefer site.user_args.deinit(gpa);
    // A call site's child frame is embedded in this frame, so the callee has to be lowered before the
    // slot can be sized. `is_analyzed` makes this return for a callee that is already being
    // analyzed, which means the request is re-entrant: the callee is a body further up this thread's
    // own analysis stack, so the edges leading here are call sites and the callee closes a `zcall`
    // ring. Sema rejects that ring at the call that closes it, and the miss below is the honest
    // answer for it -- a ring has no bottom whose frame could be published. Analysis is
    // single-threaded, so "already analyzed" never means "being lowered on another thread".
    // The wait runs with the mutex free (its own contract), so it is taken again for the lookup.
    //
    // A callee that failed leaves its own diagnostic in `failed_analysis`, and `lowerFnBody` reports
    // no second message once the compilation is failing -- it returns the failure so this body is
    // recorded as a transitive failure and kept out of codegen. So this refusal can only reach the
    // diagnostic when nothing else failed, which is the case no source change can reach.
    pt.ensureFuncBodyUpToDate(interned_index) catch {
        return .{ .failure = decodeCalleeFailure("callee-analysis") };
    };
    // z-dialect: a callee with an inferred error set reports its union unresolved; the body
    // was just ensured above, so the resolved memo must exist (miss = refusal, not guess). The
    // resolved union is not written back: `CallSite.callee_result_ty` is the z instruction's own type,
    // the type identity every AIR use of the call site was built against, and the delivery
    // placements keep the pre-resolution form (an inferred-error-set callee delivers through its
    // slot).
    if (try resolveIesUnion(pt, callee_result_ty) == null) {
        return .{ .failure = decodeCalleeFailure("callee-ies-unresolved") };
    }
    site.frame_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.zfn_frame_types.get(interned_index)) |frame_ty|
            break :blk Type.fromInterned(frame_ty);
        // Reached only when the callee published nothing, which `ensureFuncBodyUpToDate` above has
        // already reduced to two cases: a re-entrant callee (a ring, which Sema rejects) or a failed
        // one (whose key `dropFrameKeys` removed). Both leave the compilation failing before this
        // refusal can reach a user, and the instance key is the only one a frame is published
        // under, so no second lookup could answer for another body.
        return .{ .failure = decodeAirFailure("decode") };
    };
    // The list is filled last: every failure above returns `.failure` rather than an error, so an
    // errdefer cannot cover it, and nothing before this point reads it. Only the user prefix is
    // kept: the hidden trailing parameters are named by position in the ABI, not by the call site,
    // so pairing each argument with its callee parameter type here makes the record exact.
    try site.user_args.ensureTotalCapacity(gpa, @intCast(user_arg_refs.len));
    for (user_arg_refs, callee_info.param_types.get(ip)[0 .. callee_info.param_types.len - z_hidden_param_count]) |arg_ref, param_ty| {
        site.user_args.appendAssumeCapacity(.{ .ref = arg_ref, .param_ty = Type.fromInterned(param_ty) });
    }
    return .{ .ok = site };
}

/// One call argument together with the type that gives it meaning at its site: the callee's declared
/// parameter type, in both call-site records (`zcall` and `@spawn`). Keeping the pair in one record
/// prevents the two parallel lists from drifting apart, and using the declared type rather than the
/// argument's own type makes the frame-slot decision ask the question the callee's body answered.
const CallArg = struct {
    ref: Air.Inst.Ref,
    param_ty: Type,
};

/// One admitted `zcall` call-site record as the body tree sees it: the callee ref, the user arguments
/// paired with their parameter types (the hidden trailing parameters are dropped at decode), the
/// child frame type and the callee's user result type. A child frame is persistent and the callee
/// re-drives through its own dispatch, so re-calling it is idempotent.
const CallSite = struct {
    callee_ref: Air.Inst.Ref,
    user_args: std.ArrayListUnmanaged(CallArg),
    frame_ty: Type,
    /// The callee's user return type (`UserRet`; void = void callee). A non-void call site's
    /// result is delivered through a slot the frame carries (see call_result_slot).
    callee_result_ty: Type,
};

// ==== Operand walker: find, replace, check ====

/// AIR omniscient Ref visitor (param uses rewriting + cross-block checks).
/// Design: layer-1 walks a tag's declared `Air.Inst.Data` member and enumerates that member's
/// `Ref` fields by reflection, so an operand field cannot be skipped or invented; layer-2
/// handles per-tag extras containing Refs; anything unknown returns ok=false (callers skip
/// the function, preserving the baseline). `ok=false` is a verdict about the program's shape and
/// nothing else: the one failure here that is not a shape -- an allocation while collecting
/// operands -- leaves on the error channel as `error.OutOfMemory`, so a caller worded for "this tag
/// is unmodeled" never reports a memory failure as a construct it cannot read.
/// Constraints: no appends inside visit (slice-stability assumption); Ref comparison
/// always passes the toIndex guard (interned refs of types/consts auto-excluded,
/// preventing crosstalk).
/// The declared member is the one hand-maintained link: its `Ref` fields are the operand
/// fields, `Index` fields name containers (`br.block_inst`, `repeat.loop_inst`), and plain
/// integers are payloads (extra-array offsets, lengths, widths).
/// Operand walker generic over Sema constness (single traversal, zero drift).
/// RefReader (*const Sema) is structurally write-incapable: replace writes need a
/// caller-supplied mutable pointer, and writableRef/writableExtra prune the mutable address before
/// analysis (comptime branch), so const-side operand visits always carry null (a replace
/// ctx arriving with null fails loudly in visitOperand, never silently).
fn OperandWalker(comptime SemaPtr: type) type {
    const read_only = SemaPtr == *const Sema;
    return struct {
        sema: SemaPtr,
        const Self = @This();

        const VisitContext = union(enum) {
            find: Air.Inst.Index,
            replace: struct { old: Air.Inst.Index, new: Air.Inst.Ref },
            // Self-check assertion: verify operand reference integrity (visibility miss =
            // dangling -> ok=false; infallible: the scope is read-only, diagnostics go to log).
            check: CheckScope,
            // Enumeration: append every operand field to the list instead of answering about one
            // target, so one walk yields the instruction's whole operand list. `found` has no target to
            // answer about here and stays false.
            collect: *std.ArrayListUnmanaged(Air.Inst.Index),
        };
        /// One walk's answer. `ok` is the mode's verdict: in `.check`, every operand reference is
        /// inside the visible set; in `.replace`, the requested write landed; `.find` and `.collect`
        /// answer true because they have no integrity question. `found` says the target was seen.
        const VisitResult = struct {
            ok: bool,
            found: bool,

            /// The identity of `merge`: a walk that has refused nothing and seen nothing yet.
            const clean: VisitResult = .{ .ok = true, .found = false };

            /// The verdict of two walks of the same instruction. Both halves have to hold, and
            /// either walk may have seen the target, so the combination is spelled once here: a
            /// new arm cannot invert half of it while the other arms keep the old conjunction.
            fn merge(lhs: VisitResult, rhs: VisitResult) VisitResult {
                return .{ .ok = lhs.ok and rhs.ok, .found = lhs.found or rhs.found };
            }
        };

        /// Operand-integrity scope of a `.check` walk. The emit-order audit walks containers in the
        /// order they are laid down, so it fills a set as it goes; the emitted body answers the same
        /// question from its own structure, because a set holding every definition visible in a block
        /// costs one entry per block and per instruction.
        const CheckScope = union(enum) {
            set: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
            visibility: *const DefinitionVisibility,

            fn contains(scope: CheckScope, idx: Air.Inst.Index) bool {
                return switch (scope) {
                    .set => |set| set.contains(idx),
                    .visibility => |visibility| visibility.contains(idx),
                };
            }
        };

        /// Mutable-address supplier for replace writes (const side prunes to null).
        fn writableRef(_: *Self, ptr: anytype) ?*Air.Inst.Ref {
            if (read_only) return null;
            return ptr;
        }
        fn writableExtra(_: *Self, ptr: anytype) ?*Air.Inst.Ref {
            if (read_only) return null;
            return @ptrCast(ptr);
        }
        fn visitOperand(
            walker: *Self,
            value_ref: Air.Inst.Ref,
            ptr: ?*Air.Inst.Ref,
            ctx: VisitContext,
        ) Zcu.SemaError!VisitResult {
            // `.none` is a legal operand value (see the `.z_spawn` arm): it names no instruction, so
            // every visit mode treats it as nothing to read. `toIndex` asserts instead.
            const operand_inst = value_ref.toIndexAllowNone() orelse return .{ .ok = true, .found = false };
            switch (ctx) {
                .find => |target| return .{ .ok = true, .found = operand_inst == target },
                .check => |scope| {
                    if (scope.contains(operand_inst)) return .{ .ok = true, .found = false };
                    // Index only: the tag is what a reader would want next, and reading the AIR array
                    // at an index this check believes is outside the scope is exactly the read the
                    // check cannot take. The three self-check lines that do name a tag read an index
                    // they have already walked to.
                    log.debug("self-check: dangling-operand inst=%{d}", .{operand_inst});
                    return .{ .ok = false, .found = false };
                },
                .collect => |list| {
                    // A failed allocation is the environment's, not the program's: it goes up the error
                    // channel so the caller reports out-of-memory. Folding it into `ok = false` would
                    // hand it to wording that says this construct cannot be read, and the two callers
                    // that answer an unreadable instruction by aborting would turn a malloc failure
                    // into an ICE. A fixed operand buffer is not the alternative: it would bound the
                    // walk's reach and start dropping operands silently.
                    try list.append(walker.sema.gpa, operand_inst);
                    return .{ .ok = true, .found = false };
                },
                .replace => |replacement| {
                    if (operand_inst != replacement.old) return .{ .ok = true, .found = false };
                    const dest_ptr = ptr orelse {
                        log.debug("self-check: replace-on-read-only-walker inst=%{d}", .{operand_inst});
                        return .{ .ok = false, .found = false };
                    };
                    dest_ptr.* = replacement.new;
                    return .{ .ok = true, .found = true };
                },
            }
        }

        /// Visit `count` consecutive `air_extra` words beginning at `start` as a run of `Ref`s.
        /// The five arms that read such a run differ only in how they find it; routing them through
        /// one entry keeps the writable-pointer convention in one place, where `writableExtra`
        /// decides whether the visit may replace in the read-only walker.
        fn visitRefRun(
            walker: *Self,
            start: usize,
            count: usize,
            ctx: VisitContext,
        ) Zcu.SemaError!VisitResult {
            var outcome = VisitResult.clean;
            for (0..count) |k| {
                const ref_ptr = &walker.sema.air_extra.items[start + k];
                outcome = outcome.merge(try walker.visitOperand(
                    @as(Air.Inst.Ref, @enumFromInt(ref_ptr.*)),
                    walker.writableExtra(ref_ptr),
                    ctx,
                ));
            }
            return outcome;
        }

        /// Walk the value operands of a `Data` member: the member's `Ref` fields are its operand
        /// slots and nothing else. `Index` fields name containers, plain integers are payloads
        /// (extra-array offsets, lengths, widths), and type-typed Refs decode to null in `visitOperand`,
        /// so enumerating the fields reflectively cannot skip an operand or invent one. Members
        /// without operand fields (void, `Type`, InternPool indexes) answer themselves.
        fn memberOperands(walker: *Self, member_ptr: anytype, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const Member = @TypeOf(member_ptr.*);
            if (Member == Air.Inst.Ref) {
                return walker.visitOperand(member_ptr.*, walker.writableRef(member_ptr), ctx);
            }
            var outcome = VisitResult.clean;
            switch (@typeInfo(Member)) {
                .@"struct" => |struct_info| {
                    inline for (struct_info.fields) |field| {
                        if (field.type != Air.Inst.Ref) continue;
                        const field_ptr = &@field(member_ptr.*, field.name);
                        outcome = outcome.merge(try walker.visitOperand(field_ptr.*, walker.writableRef(field_ptr), ctx));
                    }
                },
                else => {},
            }
            return outcome;
        }

        fn visitExtra(walker: *Self, tag: Air.Inst.Tag, payload: u32, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const items = walker.sema.air_extra.items;
            const bin_pair = struct {
                fn applyPair(nested_walker: *Self, pair_idx: u32, inner_ctx: VisitContext) Zcu.SemaError!VisitResult {
                    const first_ptr = &nested_walker.sema.air_extra.items[pair_idx];
                    const second_ptr = &nested_walker.sema.air_extra.items[pair_idx + 1];
                    const first_result = try nested_walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(first_ptr.*)), nested_walker.writableExtra(first_ptr), inner_ctx);
                    const second_result = try nested_walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(second_ptr.*)), nested_walker.writableExtra(second_ptr), inner_ctx);
                    return first_result.merge(second_result);
                }
            }.applyPair;
            switch (tag) {
                // Bin shape {lhs, rhs} (ty_pl family is the TyPlBin group; pl_op family is
                // select/mul_add).
                .slice,
                .slice_elem_ptr,
                .ptr_elem_ptr,
                .ptr_add,
                .ptr_sub,
                .add_with_overflow,
                .sub_with_overflow,
                .mul_with_overflow,
                .shl_with_overflow,
                .select,
                .mul_add,
                .cmp_vector,
                .cmp_vector_optimized,
                .z_resume,
                .z_cancel,
                => return bin_pair(walker, payload, ctx),
                // vector_store_elem payload same as Bin (vector_ptr handled at the variant
                // layer).
                .vector_store_elem => return bin_pair(walker, payload, ctx),
                .struct_field_ptr, .struct_field_val => {
                    const extra_ptr = &items[payload];
                    return walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                },
                .union_init => {
                    const extra_ptr = &items[payload + 1];
                    return walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                },
                // TryPtr extra (try_ptr): the operand is the leading ptr field; the trailing
                // body is an index table, skipped.
                .try_ptr, .try_ptr_cold => {
                    const extra_ptr = &items[payload];
                    return walker.visitOperand(
                        @as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)),
                        walker.writableExtra(extra_ptr),
                        ctx,
                    );
                },
                .field_parent_ptr => {
                    const extra_ptr = &items[payload];
                    return walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                },
                .cmpxchg_weak, .cmpxchg_strong => {
                    const first_ptr = &items[payload];
                    const second_ptr = &items[payload + 1];
                    const third_ptr = &items[payload + 2];
                    const first_result = try walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(first_ptr.*)), walker.writableExtra(first_ptr), ctx);
                    const second_result = try walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(second_ptr.*)), walker.writableExtra(second_ptr), ctx);
                    const third_result = try walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(third_ptr.*)), walker.writableExtra(third_ptr), ctx);
                    return first_result.merge(second_result).merge(third_result);
                },
                .atomic_rmw => {
                    const extra_ptr = &items[payload];
                    return walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                },
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                    return walker.visitRefRun(payload + 1, @intCast(items[payload]), ctx);
                },
                // z_spawn = ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len}
                // plus the init arguments trailing the struct. The offsets are literals because this
                // arm hands `visitOperand` writable pointers, which a decoded struct copy cannot
                // provide; `walk-lockstep` pins them against the Ref fields Air.zig declares, and
                // pins the count word and trailing table against the writer's citation, so the
                // mirror is checked rather than trusted. `init_fn` is a function value, which
                // `visitOperand` reads as nothing to read, and `ctx_value` is `.none` whenever the
                // context declares `init` (the pass builds the field by calling `init_fn`, not from
                // a value), so `.none` must stay a legal input here. The trailing init arguments are
                // references as well, and the layout walk runs before the spawn expansion: a local or
                // a call result handed to a child that way has to be visible to the promotion and
                // spill analyses, or a value read across a suspension would be left in stack
                // storage that does not survive it.
                .z_spawn => {
                    var outcome = try walker.visitRefRun(payload, 5, ctx);
                    outcome = outcome.merge(try walker.visitRefRun(
                        payload + 6,
                        @intCast(items[payload + 5]),
                        ctx,
                    ));
                    return outcome;
                },
                // No Ref extra (bodies are index lists/u32/strings/types, safely ignored).
                .block,
                .dbg_inline_block,
                .loop,
                .cond_br,
                .@"try",
                .try_cold,
                .dbg_var_ptr,
                .dbg_var_val,
                .dbg_arg_inline,
                => return .{ .ok = true, .found = false },
                // Uncovered (with Ref extra or unknown): conservatively skip the function.
                else => return .{ .ok = false, .found = false },
            }
        }

        /// Visit the argument table of the call a `zcall` z instruction owns. The inner call is cut
        /// out of the block flow, so it is not a body member and has no node of its own: no body scan
        /// reaches its arguments, and the z instruction stands in for it without duplicating a ref
        /// (the args stay in the inner table). Kept out of `visit`, which answers for one instruction's
        /// own payload: the z instruction's payload holds an index, not the operands, so a scan that has to
        /// see the call site's arguments asks for them here (`walkInstruction`).
        fn visitCallArgs(walker: *Self, z_inst: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const tags = walker.sema.air_instructions.items(.tag);
            if (tags[@intFromEnum(z_inst)] != .z_call) return .{ .ok = true, .found = false };
            const payload = walker.sema.air_instructions.items(.data)[@intFromEnum(z_inst)].ty_pl.payload;
            const inner_call_inst = airViewOf(walker.sema).extraData(Air.ZCall, payload).data.inner_call;
            const inner_tag = tags[@intFromEnum(inner_call_inst)];
            switch (inner_tag) {
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {},
                else => return .{ .ok = true, .found = false },
            }
            const inner_payload = walker.sema.air_instructions.items(.data)[@intFromEnum(inner_call_inst)].pl_op.payload;
            return walker.visitExtra(inner_tag, inner_payload, ctx);
        }

        fn visit(walker: *Self, idx: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const sema = walker.sema;
            const tags = sema.air_instructions.items(.tag);
            const datas = sema.air_instructions.items(.data);
            const tag = tags[@intFromEnum(idx)];
            // tag switch: variant membership follows print.zig grouping (miscategorization =
            // bad decoding; better to leak into else and skip).
            switch (tag) {
                // un_op (print writeUnOp group): single value operand.
                .is_null,
                .is_non_null,
                .is_null_ptr,
                .is_non_null_ptr,
                .is_err,
                .is_non_err,
                .is_err_ptr,
                .is_non_err_ptr,
                .ret,
                .ret_safe,
                .ret_load,
                .is_named_enum_value,
                .tag_name,
                .error_name,
                .sqrt,
                .sin,
                .cos,
                .tan,
                .exp,
                .exp2,
                .log,
                .log2,
                .log10,
                .floor,
                .ceil,
                .round,
                .trunc_float,
                .neg,
                .neg_optimized,
                .cmp_lt_errors_len,
                .set_err_return_trace,
                .c_va_end,
                => return walker.memberOperands(&datas[@intFromEnum(idx)].un_op, ctx),
                // bin_op (print writeBinOp group): dual value operands.
                .add,
                .add_optimized,
                .add_safe,
                .add_wrap,
                .add_sat,
                .sub,
                .sub_optimized,
                .sub_safe,
                .sub_wrap,
                .sub_sat,
                .mul,
                .mul_optimized,
                .mul_safe,
                .mul_wrap,
                .mul_sat,
                .div_float,
                .div_trunc,
                .div_floor,
                .div_exact,
                .rem,
                .mod,
                .bit_and,
                .bit_or,
                .xor,
                .cmp_lt,
                .cmp_lte,
                .cmp_eq,
                .cmp_gte,
                .cmp_gt,
                .cmp_neq,
                .bool_and,
                .bool_or,
                .store,
                .store_safe,
                .array_elem_val,
                // Atomic stores share the bin shape (Sema's storePtr2 calls addBinOp for every
                // store tag: lhs = pointer, rhs = value). Missing them left the operands unmodeled
                // (ok = false), and the leaf's crossing scan treats that as a refusal, so a zfn
                // holding one atomic store kept its z instruction and only the codegen backstop fired
                // (as in the yield-family case `atomic-store-cross`).
                .atomic_store_unordered,
                .atomic_store_monotonic,
                .atomic_store_release,
                .atomic_store_seq_cst,
                .slice_elem_val,
                .ptr_elem_val,
                .shl,
                .shl_exact,
                .shl_sat,
                .shr,
                .shr_exact,
                .set_union_tag,
                .min,
                .max,
                .div_float_optimized,
                .div_trunc_optimized,
                .div_floor_optimized,
                .div_exact_optimized,
                .rem_optimized,
                .mod_optimized,
                .cmp_lt_optimized,
                .cmp_lte_optimized,
                .cmp_eq_optimized,
                .cmp_gte_optimized,
                .cmp_gt_optimized,
                .cmp_neq_optimized,
                .memcpy,
                .memmove,
                .memset,
                .memset_safe,
                => return walker.memberOperands(&datas[@intFromEnum(idx)].bin_op, ctx),
                // ty_pl + Ref array (aggregate_init): the elements are the extra table, one Ref
                // each, counted by the aggregate type (struct fields / array / vector len; see
                // InternPool.aggregateTypeLen). Struct literals land here, so leaving it to the
                // unknown-tag fall-through would reject every function that builds an aggregate.
                .aggregate_init => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const agg_ty = ty_pl.ty.toType();
                    const elem_count: usize = @intCast(agg_ty.arrayLen(sema.pt.zcu));
                    return walker.visitRefRun(ty_pl.payload, elem_count, ctx);
                },
                // ty_op (print writeTyOp group + z_yield family): swap only the operand (type
                // crosstalk on ty handled by the toIndex guard).
                .not,
                .bitcast,
                .load,
                .fptrunc,
                .fpext,
                .intcast,
                .intcast_safe,
                .trunc,
                .optional_payload,
                .optional_payload_ptr,
                .optional_payload_ptr_set,
                .errunion_payload_ptr_set,
                .wrap_optional,
                .unwrap_errunion_payload,
                .unwrap_errunion_err,
                .unwrap_errunion_payload_ptr,
                .unwrap_errunion_err_ptr,
                .wrap_errunion_payload,
                .wrap_errunion_err,
                .slice_ptr,
                .slice_len,
                .ptr_slice_len_ptr,
                .ptr_slice_ptr_ptr,
                .struct_field_ptr_index_0,
                .struct_field_ptr_index_1,
                .struct_field_ptr_index_2,
                .struct_field_ptr_index_3,
                .array_to_slice,
                .float_from_int,
                .splat,
                .int_from_float,
                .int_from_float_optimized,
                .int_from_float_safe,
                .int_from_float_optimized_safe,
                .get_union_tag,
                .clz,
                .ctz,
                .popcount,
                .byte_swap,
                .bit_reverse,
                .abs,
                .error_set_has_value,
                .addrspace_cast,
                .c_va_arg,
                .c_va_copy,
                .z_yield,
                .z_task,
                => return walker.memberOperands(&datas[@intFromEnum(idx)].ty_op, ctx),
                // Members with no value operand (no_op, ty, arg, dbg_stmt, repeat, ty_nav,
                // inferred_alloc*): the type slots decode to null and the rest are indexes or
                // payloads (arg.zir_param_index, repeat.loop_inst, dbg_stmt.line/column).
                .trap,
                .breakpoint,
                .dbg_empty_stmt,
                .unreach,
                .ret_addr,
                .frame_addr,
                .save_err_return_trace_index,
                .alloc,
                .ret_ptr,
                .err_return_trace,
                .c_va_start,
                .arg,
                .dbg_stmt,
                .repeat,
                .inferred_alloc,
                .inferred_alloc_comptime,
                .runtime_nav_ptr,
                .z_label,
                // z_br payload is a pure id (ZLabel alias), no value references.
                .z_br,
                => return .{ .ok = true, .found = false },
                // br and switch_dispatch: swap only the operand. `block_inst` names a container by
                // index (a branch target, or the switch a dispatch returns to), so the walk reads
                // exactly the operand member; `memberOperands` skips that field because only
                // `Air.Inst.Ref` members are visited and `block_inst` is an `Air.Inst.Index`.
                .br, .switch_dispatch => return walker.memberOperands(&datas[@intFromEnum(idx)].br, ctx),
                // pl_op + no Ref extra: the operand member holds only the value reference.
                .cond_br,
                .@"try",
                .try_cold,
                .dbg_var_ptr,
                .dbg_var_val,
                .dbg_arg_inline,
                .wasm_memory_grow,
                // z_cond_br's ZCondBr payload holds two label numbers and the prong hints of
                // the branch it replaces, so the operand is still its only reference.
                .z_cond_br,
                => return walker.memberOperands(&datas[@intFromEnum(idx)].pl_op, ctx),
                // ty_pl + TryPtr extra (try_ptr): the member holds no Refs (type + payload
                // index); the operand lives in extra (TryPtr.ptr). The trailing body is an
                // index table, skipped - see extra().
                .try_ptr, .try_ptr_cold => return walker.visitExtra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // pl_op + switch extra: swap only the operand (the tested value is the true
                // reference); skip all of extra - hints are u32 bags, items/ranges are
                // comptime constants (toIndex always null, swapping harmless but pointless),
                // bodies are index tables (flat scan covers each). Swapping the match table by
                // mistake = silent miscompile, so explicitly skipped.
                .switch_br, .loop_switch_br => return walker.memberOperands(&datas[@intFromEnum(idx)].pl_op, ctx),
                // pl_op+Bin extra:operand+lhs/rhs.
                .select, .mul_add => {
                    const member_result = try walker.memberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // asm: the Ref operands live in the extra record (output pointers first, then input
                // values), so the generic "no Ref extra" arm would leave the operands unmodeled and
                // the callers read that as a refusal (the same class of gap as the atomic store
                // above). Walk the Ref table by hand: the clobber value is an interned constant and
                // the source strings follow the Refs, so only the leading outputs_len + inputs_len
                // entries are references.
                .assembly => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const asm_extra = airViewOf(sema).extraData(Air.Asm, ty_pl.payload);
                    const ref_count: usize = @as(usize, asm_extra.data.flags.outputs_len) +
                        asm_extra.data.inputs_len;
                    return walker.visitRefRun(asm_extra.end, ref_count, ctx);
                },
                // pl_op+AtomicRmw extra: member operand + extra.operand.
                .atomic_rmw => {
                    const member_result = try walker.memberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // pl_op + Call extra: func (member operand) + args table.
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                    const member_result = try walker.memberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // ty_pl + no Ref extra (index bodies/u32): safely ignored.
                .block,
                .dbg_inline_block,
                .loop,
                => return .{ .ok = true, .found = false },
                // ty_pl + z z instruction:
                // zcall = ZCall{args_len, inner_call, cleanup_off, cleanup_len}, where `inner_call`
                // is the inner `.call`'s instruction index (an `Index`, not a `Ref`): Sema cuts that
                // call out of the block flow, so no body owns it and callee + args stay in its own
                // argument table, walked by `visitCallArgs` right after this arm returns. The z
                // instruction owns no operand of its own here; the cleanup words name an
                // `air_extra` body that the site's cancel arm enters.
                .z_call => return .{ .ok = true, .found = false },
                // z_spawn = ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len} plus
                // the init arguments trailing that struct: the decode lives in `extra()`, where the
                // walk lockstep gate pins its five Ref offsets against the declaration, and this arm
                // only hands the payload over. A field reorder or an argument-count change now fails that gate
                // instead of silently dropping an operand.
                .z_spawn => return walker.visitExtra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // ty_pl + Bin extra (TyPlBin group + z dual channel): lhs/rhs.
                .slice,
                .slice_elem_ptr,
                .ptr_elem_ptr,
                .ptr_add,
                .ptr_sub,
                .add_with_overflow,
                .sub_with_overflow,
                .mul_with_overflow,
                .shl_with_overflow,
                .z_resume,
                .z_cancel,
                => return walker.visitExtra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // ty_pl + misc Ref extra (1-3 slots each, see extra()): handle per tag.
                .struct_field_ptr,
                .struct_field_val,
                .union_init,
                .field_parent_ptr,
                .cmpxchg_weak,
                .cmpxchg_strong,
                .cmp_vector,
                .cmp_vector_optimized,
                => return walker.visitExtra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // Independent variants: atomic_load/prefetch/reduce/vector_store_elem.
                .atomic_load => return walker.memberOperands(&datas[@intFromEnum(idx)].atomic_load, ctx),
                .prefetch => return walker.memberOperands(&datas[@intFromEnum(idx)].prefetch, ctx),
                .reduce, .reduce_optimized => return walker.memberOperands(&datas[@intFromEnum(idx)].reduce, ctx),
                .vector_store_elem => {
                    const member_result = try walker.memberOperands(&datas[@intFromEnum(idx)].vector_store_elem, ctx);
                    const extra_result = try walker.visitExtra(tag, datas[@intFromEnum(idx)].vector_store_elem.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // shuffle_one / shuffle_two: the mask is a plain u32 table (ShuffleOneMask /
                // ShuffleTwoMask), never Refs, and the runtime operands follow it right after; the mask
                // length is the result vector's element count. Skipping these two tags made every body
                // that shuffles a runtime vector is refused at alloc-rewrite, because `visit` answers for
                // every instruction it is handed, not only for the ones holding the searched ref.
                .shuffle_one => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const mask_len: u32 = ty_pl.ty.toType().vectorLen(sema.pt.zcu);
                    const operand_ptr = &sema.air_extra.items[ty_pl.payload + mask_len];
                    return walker.visitOperand(@enumFromInt(operand_ptr.*), walker.writableExtra(operand_ptr), ctx);
                },
                .shuffle_two => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const mask_len: u32 = ty_pl.ty.toType().vectorLen(sema.pt.zcu);
                    const a_ptr = &sema.air_extra.items[ty_pl.payload + mask_len];
                    const b_ptr = &sema.air_extra.items[ty_pl.payload + mask_len + 1];
                    const a_result = try walker.visitOperand(@enumFromInt(a_ptr.*), walker.writableExtra(a_ptr), ctx);
                    const b_result = try walker.visitOperand(@enumFromInt(b_ptr.*), walker.writableExtra(b_ptr), ctx);
                    return a_result.merge(b_result);
                },
                // The fault happens at the shuffle itself on its first execution, not after a
                // suspend, so the shape stays rejected; a matching body without a shuffle runs fine.
                // Uncovered: no arm claims this tag, so the walk cannot say which of its words are
                // references. The rewrite walks read that as "cannot rewrite" and refuse the
                // function, recording the tag as a shape failure whose wording `walkUnsupportedNote`
                // owns; the walk lockstep gate keeps this set equal to the acknowledged unsupported
                // set, so a tag that arrives here without a wording fails loudly there.
                // Skipping the function is the baseline-safe direction; coverage grows with probes.
                else => return .{ .ok = false, .found = false },
            }
        }
    };
}

const RefRewriter = OperandWalker(*Sema);

/// The find/collect instance: those call sites answer about an operand field and never rewrite one,
/// so they take the read-only walker, whose writable-address suppliers prune to null at comptime.
/// A replace added to one of them would need a mutable pointer the type cannot hand out.
const RefReader = OperandWalker(*const Sema);

/// The `Air.Inst.Data` fields the operand reflection in `memberOperands` cannot reach, named as
/// "member.field". The list exists to be reported by the build-time check below.
const UnenumeratedFieldReport = struct {
    items: [16][]const u8 = undefined,
    len: usize = 0,

    fn add(self: *UnenumeratedFieldReport, path: []const u8) void {
        // `add` only runs at comptime (the caller is a `comptime` block), so overflow can fail the
        // build. Returning instead would turn the capacity into a silent cap: a field past it would
        // simply stop being reported, and a check that covers less would read as complete.
        if (self.len >= self.items.len) {
            @compileError("UnenumeratedFieldReport is full: raise the capacity");
        }
        self.items[self.len] = path;
        self.len += 1;
    }
};

/// `Air.Inst.Index` fields name containers instead of operands, so `memberOperands` skips them on
/// purpose. Each one is listed in `entries` with the code that reads it: a field the rules cannot
/// reach is the same missed operand problem, and listing a new one is the moment to decide how it is
/// read.
const ContainerFields = struct {
    const entries = [_]struct { member: []const u8, field: []const u8, reader: []const u8 }{
        .{ .member = "br", .field = "block_inst", .reader = "EmissionOrder.record, checkEmitOrder" },
        .{ .member = "repeat", .field = "loop_inst", .reader = "checkEmitOrder" },
    };

    fn isNamed(comptime member: []const u8, comptime field: []const u8) bool {
        inline for (entries) |named| {
            if (comptime std.mem.eql(u8, named.member, member) and std.mem.eql(u8, named.field, field)) {
                return true;
            }
        }
        return false;
    }
};

/// Whether `T` holds `Needle` anywhere inside it. The kind list is exhaustive on purpose: a kind
/// this version does not know stops the build, where the decision belongs, instead of being walked
/// past as "holds nothing".
fn typeMentions(comptime T: type, comptime Needle: type) bool {
    if (T == Needle) return true;
    return switch (@typeInfo(T)) {
        .@"struct" => |info| blk: {
            inline for (info.fields) |field| {
                if (typeMentions(field.type, Needle)) break :blk true;
            }
            break :blk false;
        },
        .@"union" => |info| blk: {
            inline for (info.fields) |field| {
                if (typeMentions(field.type, Needle)) break :blk true;
            }
            break :blk false;
        },
        .array => |info| typeMentions(info.child, Needle),
        .vector => |info| typeMentions(info.child, Needle),
        .optional => |info| typeMentions(info.child, Needle),
        .pointer => |info| typeMentions(info.child, Needle),
        .error_union => |info| typeMentions(info.error_set, Needle) or typeMentions(info.payload, Needle),
        .int, .float, .bool, .void, .noreturn, .null, .undefined, .comptime_int, .comptime_float, .@"enum", .@"fn", .enum_literal, .error_set, .type, .@"opaque", .frame, .@"anyframe" => false,
    };
}

/// Collect the fields of one `Air.Inst.Data` member that the operand walk cannot reach. The walk
/// reaches a member that is a `Ref` itself and, for a member that is a struct, the fields whose
/// type is exactly `Air.Inst.Ref`; everything else holding a reference is invisible to it, and the
/// walk's answer is what the promotion and liveness rules decide on. A reference nested below a
/// struct field is the case that would otherwise slip through silently: no rule would see the
/// operand and the local would keep its stack placement across a suspension.
fn collectUnenumerated(
    comptime member: []const u8,
    comptime Member: type,
    report: *UnenumeratedFieldReport,
) void {
    if (Member == Air.Inst.Ref) return;
    switch (@typeInfo(Member)) {
        .@"struct" => |info| {
            inline for (info.fields) |field| {
                if (field.type == Air.Inst.Ref) continue;
                const path = comptime std.fmt.comptimePrint("{s}.{s}", .{ member, field.name });
                if (typeMentions(field.type, Air.Inst.Ref)) {
                    report.add(path);
                    continue;
                }
                if (field.type == Air.Inst.Index) {
                    if (!ContainerFields.isNamed(member, field.name)) report.add(path);
                    continue;
                }
                if (typeMentions(field.type, Air.Inst.Index)) report.add(path);
            }
        },
        else => {
            if (typeMentions(Member, Air.Inst.Ref) or typeMentions(Member, Air.Inst.Index)) {
                report.add(comptime std.fmt.comptimePrint("{s}", .{member}));
            }
        },
    }
}

comptime {
    var report: UnenumeratedFieldReport = .{};
    for (@typeInfo(Air.Inst.Data).@"union".fields) |member| {
        collectUnenumerated(member.name, member.type, &report);
    }
    if (report.len != 0) {
        @compileError("Air.Inst.Data field the operand walk cannot reach: " ++ report.items[0]);
    }
}

test "the operand walk reaches every Air.Inst.Data field that holds a reference" {
    const violations = comptime count: {
        var report: UnenumeratedFieldReport = .{};
        for (@typeInfo(Air.Inst.Data).@"union".fields) |member| {
            collectUnenumerated(member.name, member.type, &report);
        }
        break :count report.len;
    };
    try std.testing.expectEqual(@as(usize, 0), violations);
}

test "the operand walk reports a reference nested below a struct field" {
    const Nested = struct { inner: struct { operand: Air.Inst.Ref } };
    const violations = comptime count: {
        var report: UnenumeratedFieldReport = .{};
        collectUnenumerated("nested", Nested, &report);
        break :count report.len;
    };
    try std.testing.expectEqual(@as(usize, 1), violations);
}

test "the reference scan window follows the tag's own payload member" {
    // `repeat` writes four bytes (`loop_inst`), so a scan reading the whole payload reads four bytes
    // this instruction never wrote, and a leftover there can decode as a live reference. The window
    // has to come from the tag; the lockstep gate in `work/tools/gates/check-air-data-lockstep.py`
    // re-derives the narrow list from `Air.zig` and fails when it drifts.
    try std.testing.expectEqual(@as(usize, 4), PayloadWindow.of(.repeat, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 0), PayloadWindow.of(.ret_addr, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 4), PayloadWindow.of(.sqrt, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 8), PayloadWindow.of(.br, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 8), PayloadWindow.of(.add, PayloadWindow.bytes));
}

test "the narrow window table names each tag once and stays inside the payload" {
    var seen: [TagSets.count]bool = @splat(false);
    for (PayloadWindow.narrow) |narrow| {
        try std.testing.expect(!seen[@intFromEnum(narrow.tag)]);
        seen[@intFromEnum(narrow.tag)] = true;
        const window = PayloadWindow.of(narrow.tag, PayloadWindow.bytes);
        try std.testing.expect(window < PayloadWindow.bytes);
    }
}

// ==== Self-verification asserts ====

/// Assertion kit: AIR snapshot + rollback (restore the pre-lowering state on anything
/// but success, so a failed attempt leaves its z instructions in place, where the pass names
/// them and fails the compilation -- an unlowered instruction names its tag, a rolled-back body names the
/// refusal; orphaned mutations never leak - the institutional backstop of the
/// mutate-then-read-only principle).
/// Rollback boundary contract (silent-corruption backstop): every body handle in the pass is
/// a function-local BodyRef, so none outlives the lowering attempt that created it; restore
/// is the only length shrink in the pass, and any handle that ever did cross it trips
/// BodyRef.get's length check loud, in every build mode. Side maps are attempt-locals too;
/// globals are dropped explicitly by the caller (dropFrameKeys).
/// extra fully copied (including hidden-operand backfills and other in-place overwrite
/// entries; the main_block entry listed, restored together). That copy is also what a rewritten
/// cancel cleanup rides on: its range lives in the owning `z_call`'s payload, below this length,
/// so restoring the prefix puts the old range back without a second ledger.
const AirSnapshot = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    fn capture(sema: *Sema) Zcu.SemaError!AirSnapshot {
        const gpa = sema.gpa;
        const tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag));
        errdefer gpa.free(tags);
        const datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data));
        errdefer gpa.free(datas);
        const extra = try gpa.dupe(u32, sema.air_extra.items);
        errdefer gpa.free(extra);
        return .{ .tags = tags, .datas = datas, .extra = extra };
    }
    fn restore(self: *const AirSnapshot, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..self.tags.len], self.tags);
        @memcpy(sema.air_instructions.items(.data)[0..self.datas.len], self.datas);
        sema.air_instructions.len = self.tags.len;
        @memcpy(sema.air_extra.items[0..self.extra.len], self.extra);
        sema.air_extra.shrinkRetainingCapacity(self.extra.len);
    }
    fn release(self: *AirSnapshot, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(self.tags);
        gpa.free(self.datas);
        gpa.free(self.extra);
        self.* = .{};
    }
};

/// Success-path check of the whole lowered AIR: (1) reference integrity (every operand ref of
/// reachable bodies lands on constants/args/body definitions - orphan references caught on the
/// spot); (2) zero unlowered z instruction in reachable bodies. Dominance/SSA fine checks belong
/// to the LLVM verifier. A non-null answer names the invariant that broke, and the caller rolls the
/// body back and rejects it: this is a judgement about the body, not an assertion about the pass,
/// which is why the name says `check`.
fn checkLoweredAir(sema: *Sema) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const extra_items = sema.air_extra.items;
    const main_idx = extra_items[@intFromEnum(Air.ExtraIndex.main_block)];
    if (main_idx + 1 >= extra_items.len) {
        return logLoweredAirViolation(.main_body_unreadable, "payload_offset={d} air_len={d}", .{ main_idx, extra_items.len });
    }
    const main_len: u32 = extra_items[main_idx];
    if (main_idx + 1 + main_len > extra_items.len) {
        return logLoweredAirViolation(.main_body_unreadable, "payload_offset={d} body_len={d} air_len={d}", .{
            main_idx, main_len, extra_items.len,
        });
    }
    const main_body: []const Air.Inst.Index = @ptrCast(extra_items[main_idx + 1 ..][0..main_len]);
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var body_idx: usize = 0;
    // BFS worklist: bodies grows inside the loop, so the length is re-read every round (a
    // for-range would snapshot the initial length). Nothing bounds how many bodies it collects:
    // bodies nest, so each one is appended once and the walk stays linear in the AIR it scans.
    // A width bound here would be a shape check in disguise -- an emitted entry dispatch carries
    // one arm per suspend point, so a body with thousands of suspend points, all legal, would be refused.
    while (body_idx < bodies.items.len) : (body_idx += 1) {
        for (bodies.items[body_idx]) |inst| {
            if (@intFromEnum(inst) >= tags.len) {
                return logLoweredAirViolation(.dangling_inst, "inst={d} air_len={d}", .{ @intFromEnum(inst), tags.len });
            }
            // Expand switch arms (the switch's extra data holds each arm as a separate body;
            // `childrenOf`'s fixed slots cannot hold multiple arms).
            const inst_tag = tags[@intFromEnum(inst)];
            if (inst_tag == .switch_br or inst_tag == .loop_switch_br) {
                const switch_view = airViewOf(sema);
                const unwrapped_switch = switch_view.unwrapSwitch(inst);
                var case_iter = unwrapped_switch.iterateCases();
                while (case_iter.next()) |switch_case| {
                    try bodies.append(gpa, switch_case.body);
                }
                try bodies.append(gpa, case_iter.elseBody());
                continue;
            }
            const children = childrenOf(sema, inst) orelse return logLoweredAirViolation(
                .nested_body_unreadable,
                "tag={s} inst={d}",
                .{ @tagName(inst_tag), @intFromEnum(inst) },
            );
            for (children.bodies) |maybe_child| {
                const child = maybe_child orelse continue;
                try bodies.append(gpa, child.get());
            }
        }
    }
    var defined: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer defined.deinit(gpa);
    for (bodies.items) |body| {
        for (body) |inst| try defined.put(gpa, inst, {});
    }
    // Emission-order DFS (order check: use-before-def in flat zones never reaches the
    // verifier, dying straight in codegen; legal AIR always defines first, violations
    // mean orphan/misordered emission. Structural references (br/repeat) check membership
    // only.
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    var walker = RefReader{ .sema = sema };
    const missed_refs = try scanMissedRefs(sema, gpa);
    defer gpa.free(missed_refs);
    return checkEmitOrder(sema, main_body, &defined, &seen, &walker, missed_refs, 0);
}

/// Nested-body decoding (read-only, zero mutation; null = out-of-bounds / bad shape). Only the
/// container tags listed below have children here: a switch's case and else bodies are expanded by
/// the callers, which walk each prong body and ask this function about the instructions inside it.
///
/// Each slot holds the pass's offset handle (`BodyRef`) instead of a count beside a fixed slice
/// array: a block owns one body and a `cond_br` two, and an absent arm is `null` rather than a slot
/// no reader may look at. Callers walk the pair, skip the absent side, and consume through `get()`
/// at the walk, so the handle re-derives the live base instead of pinning a slice. `borrowBody`
/// records only the offset and length; the ranges were bounds-checked above.
const ChildBodies = struct { bodies: [2]?BodyRef = .{ null, null } };
fn childrenOf(sema: *const Sema, inst: Air.Inst.Index) ?ChildBodies {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const extra_items = sema.air_extra.items;
    const extra_len = extra_items.len;
    const inst_idx = @intFromEnum(inst);
    var children: ChildBodies = .{};
    switch (tags[inst_idx]) {
        .block, .loop => {
            const payload = datas[inst_idx].ty_pl.payload;
            if (payload >= extra_len) return null;
            const body_len: u32 = extra_items[payload];
            if (payload + 1 + body_len > extra_len) return null;
            children.bodies[0] = borrowBody(sema, payload + 1, body_len);
        },
        .dbg_inline_block => {
            const payload = datas[inst_idx].ty_pl.payload;
            if (payload + 1 >= extra_len) return null;
            const body_len: u32 = extra_items[payload + 1]; // {func, body_len}
            if (payload + 2 + body_len > extra_len) return null;
            children.bodies[0] = borrowBody(sema, payload + 2, body_len);
        },
        .cond_br => {
            const payload = datas[inst_idx].pl_op.payload;
            const view = airViewOf(sema);
            const cond_extra = view.extraData(Air.CondBr, payload);
            if (cond_extra.end + cond_extra.data.then_body_len + cond_extra.data.else_body_len > extra_len)
                return null;
            children.bodies[0] = borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            children.bodies[1] = borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
        },
        .@"try", .try_cold => {
            const payload = datas[inst_idx].pl_op.payload;
            if (payload >= extra_len) return null;
            const body_len: u32 = extra_items[payload]; // Try{body_len}
            if (payload + 1 + body_len > extra_len) return null;
            children.bodies[0] = borrowBody(sema, payload + 1, body_len);
        },
        .try_ptr, .try_ptr_cold => {
            const payload = datas[inst_idx].ty_pl.payload;
            if (payload + 1 >= extra_len) return null;
            const body_len: u32 = extra_items[payload + 1]; // TryPtr{ptr, body_len}
            if (payload + 2 + body_len > extra_len) return null;
            children.bodies[0] = borrowBody(sema, payload + 2, body_len);
        },
        else => {},
    }
    return children;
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
/// Structural references (`isStructuralRefTag`) check only full-set members (non-values, no null
/// risk). A non-null answer tells the caller to refuse the body, which is why the name says
/// `check` rather than `assert` (see `alwaysAssert`).
fn checkEmitOrder(
    sema: *Sema,
    body: []const Air.Inst.Index,
    full: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    seen: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    walker: *RefReader,
    missed_refs: []const bool,
    depth: u32,
) Zcu.SemaError!?Failure.Internal.Check.LoweredAirViolation {
    // Same nesting limit as the z instruction DFS and the emitter's walker: a tighter cap here refuses
    // shapes the emitter is willing to lay down, which reads as a membership gap rather than the
    // shape check this is meant to be.
    if (depth > max_body_nesting) {
        return logLoweredAirViolation(.nesting_beyond_cap, "depth={d} cap={d}", .{ depth, max_body_nesting });
    }
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |inst| {
        const inst_idx = @intFromEnum(inst);
        if (inst_idx >= tags.len) {
            return logLoweredAirViolation(.dangling_inst, "inst={d} air_len={d}", .{ inst_idx, tags.len });
        }
        const tag = tags[inst_idx];
        if (Air.isZFrontendTag(tag)) {
            return logLoweredAirViolation(.unlowered_z_inst, "tag={s} inst={d}", .{ @tagName(tag), inst_idx });
        }
        if (isStructuralRefTag(tag)) {
            const target = structuralRefTarget(datas[inst_idx], tag);
            if (!full.contains(target)) {
                return logLoweredAirViolation(.structural_ref_absent, "tag={s} inst={d} target_inst={d}", .{
                    @tagName(tag), inst_idx, @intFromEnum(target),
                });
            }
        }
        // A flagged instruction names an operand the walk does not report, so this order check runs
        // on a short operand list and can pass a shape it cannot see.
        if (inst_idx < missed_refs.len and missed_refs[inst_idx]) {
            return logLoweredAirViolation(.operand_walk_missed_ref, "tag={s} inst={d}", .{ @tagName(tag), inst_idx });
        }
        const outcome = try walker.visit(inst, .{ .check = .{ .set = seen } });
        if (!outcome.ok) {
            return logLoweredAirViolation(
                .dangling_or_out_of_order_use,
                "tag={s} inst={d}",
                .{ @tagName(tag), inst_idx },
            );
        }
        try seen.put(sema.gpa, inst, {});
        // Expand switch arms (the switch's extra data holds each arm as a separate body;
        // `childrenOf`'s fixed slots cannot hold multiple arms).
        if (tag == .switch_br or tag == .loop_switch_br) {
            const switch_view = airViewOf(sema);
            const unwrapped_switch = switch_view.unwrapSwitch(inst);
            var case_iter = unwrapped_switch.iterateCases();
            while (case_iter.next()) |switch_case| {
                if (try checkEmitOrder(sema, switch_case.body, full, seen, walker, missed_refs, depth + 1)) |violation| {
                    return violation;
                }
            }
            if (try checkEmitOrder(sema, case_iter.elseBody(), full, seen, walker, missed_refs, depth + 1)) |violation| {
                return violation;
            }
            continue;
        }
        const children = childrenOf(sema, inst) orelse return logLoweredAirViolation(
            .nested_body_unreadable,
            "tag={s} inst={d}",
            .{ @tagName(tag), inst_idx },
        );
        for (children.bodies) |maybe_child| {
            const child = maybe_child orelse continue;
            if (try checkEmitOrder(sema, child.get(), full, seen, walker, missed_refs, depth + 1)) |violation| {
                return violation;
            }
        }
    }
    return null;
}

// ==== Body tree and its index tables ====

/// Rollback hygiene: drop this function's frame registration, so a later call site that asks for a
/// failed callee finds no layout instead of an abandoned one. `ensureFuncBodyUpToDate` reports the
/// failure first and both readers refuse on it, so the removal is a second line of defence rather
/// than the answer a reader relies on.
fn dropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    // The table's readers and writers all take the compiler mutex: that is the protocol every z
    // table follows, and analysis runs every job on `PerThread.Id.main`, so the lock has no
    // contention today. A put can rehash, so the removal has to be inside the same discipline.
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    _ = zcu.zfn_frame_types.swapRemove(func_index);
}

/// A table dense over AIR instruction indices. The body tree and the emission order each answer one
/// such question per instruction ("which body is this in", "where does it stand", "did the emission
/// order record it"), and the spill pair loop asks the same questions once per pair: a hash lookup per
/// question was the pass's dominant cost on wide bodies, an array index is not. `unset` records what
/// the maps recorded by absence -- an index no walk reached, either a superseded Sema instruction or
/// a stand-in appended after the table was filled -- and a query past the filled range answers the
/// same way, so callers need no bounds check of their own.
const InstTable = struct {
    const unset = std.math.maxInt(u32);

    values: std.ArrayListUnmanaged(u32) = .empty,

    fn deinit(self: *InstTable, gpa: std.mem.Allocator) void {
        self.values.deinit(gpa);
    }

    /// Sizes the table for `count` instructions and clears every entry. Callers size it once the
    /// instruction range they will record is settled; only the setters below write inside that
    /// range.
    fn reset(self: *InstTable, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
        try self.values.resize(gpa, count);
        @memset(self.values.items, unset);
    }

    fn set(self: *InstTable, inst: Air.Inst.Index, value: u32) void {
        const index = @intFromEnum(inst);
        // Recording an index the table was not sized for means the fill ran before the AIR stopped
        // growing; the pair loop would read that as absence, so fail loudly instead of mislabeling.
        alwaysAssert(index < self.values.items.len, "instruction table index out of range", .{});
        self.values.items[index] = value;
    }

    /// Record the value for an index that has none. `body_of` is filled that way: a body lists its
    /// own members and no two bodies list the same instruction, which is what lets the redefinition
    /// barrier read `body_of(def) == body_id` as "this body lists the definition". A second claimant
    /// would make those two spellings disagree, so it fails here instead of settling by last write.
    fn setOnce(self: *InstTable, inst: Air.Inst.Index, value: u32) void {
        const index = @intFromEnum(inst);
        alwaysAssert(index < self.values.items.len, "instruction table index out of range", .{});
        alwaysAssert(self.values.items[index] == unset, "instruction table entry claimed twice", .{});
        self.values.items[index] = value;
    }

    fn get(self: *const InstTable, inst: Air.Inst.Index) ?u32 {
        const index = @intFromEnum(inst);
        if (index >= self.values.items.len) return null;
        const value = self.values.items[index];
        return if (value == unset) null else value;
    }

    fn contains(self: *const InstTable, inst: Air.Inst.Index) bool {
        return self.get(inst) != null;
    }
};

/// Reverse edges of the operand walk: for each instruction, the instructions whose operand list
/// names it. Every placement consumer asks "which instructions read this definition" -- the spill
/// analysis, the address-flow closure, the delivery placements (call result, value container, yield
/// value), the parameter prologue's readers, and `emitSpills` -- and one build answers all of them.
/// The walk is the one those callers used, so an operand it does not report yields no edge --
/// `buildUsersIndex` is where that reach is checked. The call-result delivery policy is one of those
/// consumers (`collectCallResults`), so no placement path scans the body per definition any more.
const UsersIndex = struct {
    lists: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,

    fn deinit(self: *UsersIndex, gpa: std.mem.Allocator) void {
        for (self.lists.items) |*list| list.deinit(gpa);
        self.lists.deinit(gpa);
    }

    /// Sizes the table for `count` instructions and clears every list. The index is built once, so
    /// the lists start empty; a query past the range answers "no users", the same rule and the same
    /// reason as `InstTable`: the emitter appends instructions after the build.
    fn reset(self: *UsersIndex, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
        alwaysAssert(self.lists.items.len == 0, "users index reset before its previous build finished", .{});
        try self.lists.resize(gpa, count);
        for (self.lists.items) |*list| list.* = .empty;
    }

    fn add(
        self: *UsersIndex,
        gpa: std.mem.Allocator,
        def: Air.Inst.Index,
        user: Air.Inst.Index,
    ) Zcu.SemaError!void {
        const index = @intFromEnum(def);
        if (index >= self.lists.items.len) return;
        try self.lists.items[index].append(gpa, user);
    }

    /// Iterate one definition's users. The lists are not appended to after the build, but the handle
    /// is the same funnel `BodyRef` is: it stores the definition and every step re-reads the live
    /// table, so a slice of it is never held (and the checker that enforces that funnel sees one
    /// shape for both).
    fn usersCursor(self: *const UsersIndex, def: Air.Inst.Index) UsersCursor {
        return .{ .index = self, .def = def, .pos = 0 };
    }
};

/// Offset-based iteration cursor: the loop form of `UsersIndex.usersCursor`. `next` re-reads the
/// table and hands out one index per call, so an append to any list cannot dangle the iteration.
const UsersCursor = struct {
    index: *const UsersIndex,
    def: Air.Inst.Index,
    pos: usize,

    fn next(self: *UsersCursor) ?Air.Inst.Index {
        const def_index = @intFromEnum(self.def);
        if (def_index >= self.index.lists.items.len) return null;
        const items = self.index.lists.items[def_index].items;
        if (self.pos >= items.len) return null;
        const user = items[self.pos];
        self.pos += 1;
        return user;
    }
};

/// Body tree - the recursive walk over the bodies Sema laid down (observes only, never decides;
/// emission changes zero behavior). Runs before all gates and any AIR append (REJECT bodies covered
/// too), taking Sema's original bodies as input (zero appends while the tree is built, extra slice
/// borrows stable; every record is an index, naturally immune to reallocation). Outputs body
/// membership and the suspend point table, which `buildEmissionOrder` lays out as `order` and its
/// control-flow graph; `suspendInLoopBody` answers the lexical loop question that
/// cross-checks it. Unknown shapes always yield complete=false (loud, never skipping functions); OOM
/// propagates upward. Trust layering: body-level slices hand-guarded (fits); switch internals reuse
/// upstream battle-tested iterators (unwrapSwitch/CaseIterator, isomorphic with print+Liveness);
/// cond trailing confirmed via Sema emission as an Index table (zirCondBr appends
/// instructions.items []Index; Air.zig's Ref note is loose wording), read directly as
/// Index; flat self-audit at the end (any z_yield slipping the net means incomplete,
/// guarding against walker blind spots).
const BodyTree = struct {
    /// One walked body.
    const BodyInfo = struct {
        owner: ?Air.Inst.Index,
        body_kind: BodyKind,
        key: BodyKey,
    };
    const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };

    bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
    /// Which body owns each instruction the body-tree walk visited, dense over the instruction range as it
    /// stood when the walk started.
    body_of: InstTable = .{},
    yield_sites: std.ArrayListUnmanaged(YieldSite) = .empty,
    /// The `z_call` sites whose payload names a cancel cleanup, in the order the walk met them. A
    /// cleanup is a body like any other -- the plan gives it a label and the emission order places it
    /// -- but it is entered from the site's cancel arm and from no ordinary instruction, so it is
    /// tabled after the body the entry point reaches and named here rather than discovered by a
    /// container.
    cleanup_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    complete: bool = true,
    /// First downgrade a shape caused (sticky; resident for forensics). Only a reason no table can
    /// contradict lives here: it is worded as a construct the program wrote.
    reason: Reason = .none,
    /// First failed check of the walk's own tables (sticky). Kept apart from `reason` because the two
    /// choose the diagnostic family: the AIR extra table and the flat `z_yield` count are things
    /// Sema wrote, so a mismatch is a compiler bug and is worded as one.
    audit: Audit = .none,
    const Reason = enum { none, nesting_limit };
    /// One member per table the body tree reads back, plus the flat yield count. Named after the table and
    /// the tag whose body failed to fit, because the token is what the note names.
    const Audit = enum {
        none,
        air_table_block,
        air_table_cond,
        air_table_try,
        air_table_try_ptr,
        air_table_inline,
        air_table_cleanup,
        yield_table,

        /// The stable name the note carries; spelled out because `@tagName` gives underscores where
        /// the log contract uses hyphens.
        fn token(self: Audit) []const u8 {
            return switch (self) {
                .none => "-",
                .air_table_block => "body-tree-air-table-block",
                .air_table_cond => "body-tree-air-table-cond",
                .air_table_try => "body-tree-air-table-try",
                .air_table_try_ptr => "body-tree-air-table-try-ptr",
                .air_table_inline => "body-tree-air-table-inline",
                .air_table_cleanup => "body-tree-air-table-cleanup",
                .yield_table => "body-tree-yield-table",
            };
        }
    };

    fn deinit(self: *BodyTree, gpa: std.mem.Allocator) void {
        self.bodies.deinit(gpa);
        self.body_of.deinit(gpa);
        self.yield_sites.deinit(gpa);
        self.cleanup_sites.deinit(gpa);
    }

    /// Downgrade on a shape (first cause sticky + loud).
    fn downgradeShape(self: *BodyTree, reason: Reason) void {
        if (self.reason == .none) self.reason = reason;
        self.complete = false;
    }

    /// Downgrade on a check of the walk's own tables (first cause sticky + loud).
    fn downgradeAudit(self: *BodyTree, audit: Audit) void {
        if (self.audit == .none) self.audit = audit;
        self.complete = false;
    }

    /// Body-level bounds guard (start+len stays inside total).
    fn fits(total: usize, start: usize, len: u32) bool {
        const body_len: usize = len;
        return start <= total and body_len <= total - start;
    }

    /// Any suspend landing directly inside a loop body (loop structure-gate input; in-arm
    // suspends - then/else/block - taken over by the existing splice, loops merely
    /// their ancestors, never constituting direct-hang rejection; the walk only
    /// records, never decides).
    fn suspendInLoopBody(self: *const BodyTree) bool {
        for (self.yield_sites.items) |yield_site| {
            if (self.bodies.items[yield_site.body].body_kind == .loop_body) return true;
        }
        return false;
    }

    /// Body id of the child an instruction owns in `body_kind`, keyed by `key` when the kind carries
    /// one (`BodyKey.none` for every kind that owns a single body). The scan is linear because a
    /// the body tree holds one entry per body and a caller looks up a handful of them; an index would have
    /// to be rebuilt whenever `addBody` appends, which is the more expensive thing to keep correct.
    fn childBodyId(self: *const BodyTree, owner: Air.Inst.Index, body_kind: BodyKind, key: BodyKey) ?u32 {
        for (self.bodies.items, 0..) |info, body_id| {
            const candidate = info.owner orelse continue;
            if (candidate == owner and info.body_kind == body_kind and std.meta.eql(info.key, key)) {
                return @intCast(body_id);
            }
        }
        return null;
    }

    /// Whether a body the tree tabled lists this instruction: `body_of` records one entry per
    /// visited member and nothing else. A Sema-era index missing here was superseded in place --
    /// Sema rewrites a placeholder by overwriting its slot, leaving the instruction it built for
    /// that slot unreferenced, as the `switch_dispatch` behind a `continue :label` does -- so no
    /// body carries it, it is never emitted, and its operand words are not reads at runtime.
    /// Callers before the emission order is recorded ask here; afterwards, `EmissionOrder.pos_of`
    /// answers the same question for the same bodies, plus the lowered-try stand-ins the recording put
    /// in their place.
    fn hasMember(self: *const BodyTree, inst: Air.Inst.Index) bool {
        return self.body_of.contains(inst);
    }

    /// Register every body of one function: the main body, every child a walked body owns, and every
    /// cancel cleanup (which no container references, so the entry-rooted walk alone cannot reach it).
    fn scanBodies(
        self: *BodyTree,
        sema: *const Sema,
        func_index: InternPool.Index,
        main_body: []const Air.Inst.Index,
    ) Zcu.SemaError!void {
        const gpa = sema.gpa;
        try self.body_of.reset(gpa, @intCast(sema.air_instructions.len));
        try self.bodies.append(gpa, .{
            .owner = null,
            .body_kind = .main,
            .key = .none,
        });
        try self.walkBody(sema, 0, main_body, 0);
        // Table one body per cancel cleanup. The site's payload names the member range, so walking
        // the cleanup registers its own containers and gives the plan the body label and join
        // labels it needs; the emitter then lays it down through `emitBody` like any other body,
        // which is what keeps a cross-suspend read inside the cleanup ahead of the instruction that
        // reads it. The bodies are tabled after everything the entry point reaches, in the order
        // the walk met the sites (AIR creation order): a cleanup is entered from its site's cancel
        // arm, an entry domain of its own, and keeping their ids at the end keeps body numbering
        // and the emission order's node numbering independent of the representation.
        //
        // A defer body cannot hold a `z_call` (AstGen bans suspension there), so the list does not
        // grow while it is being tabled; the index form keeps that from being load-bearing.
        var site_pos: usize = 0;
        while (site_pos < self.cleanup_sites.items.len) : (site_pos += 1) {
            const site = self.cleanup_sites.items[site_pos];
            const payload = sema.air_instructions.items(.data)[@intFromEnum(site)].ty_pl.payload;
            const z_call_payload = airViewOf(sema).extraData(Air.ZCall, payload).data;
            const members = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
            try self.addBody(sema, site, .cleanup_body, .none, members.get(), 0);
        }
        // Self-audit: every flat z_yield must be tabled (slipping the net = walker blind
        // spot). Only a walk that finished can answer the count: a shape downgrade stops it
        // below the nesting cap, so the yields in the part it never reached are unvisited by
        // design, and counting them would report a table bug where the walk refused for a
        // reason the program caused.
        if (self.complete) {
            const tags = sema.air_instructions.items(.tag);
            for (tags, 0..) |tag, i| {
                if (tag != .z_yield) continue;
                const yield_inst: Air.Inst.Index = @enumFromInt(i);
                var seen = false;
                for (self.yield_sites.items) |yield_site| {
                    if (yield_site.inst == yield_inst) {
                        seen = true;
                        break;
                    }
                }
                if (!seen) self.downgradeAudit(.yield_table);
            }
        }
        log.debug(
            "body-tree: func={d} bodies={d} yield_sites={d} in_loop_body={} complete={} reason={s} audit={s}",
            .{
                @intFromEnum(func_index), self.bodies.items.len, self.yield_sites.items.len, self.suspendInLoopBody(),
                self.complete,            @tagName(self.reason), self.audit.token(),
            },
        );
    }

    fn addBody(
        self: *BodyTree,
        sema: *const Sema,
        owner: ?Air.Inst.Index,
        body_kind: BodyKind,
        key: BodyKey,
        child: []const Air.Inst.Index,
        nest_depth: u32,
    ) Zcu.SemaError!void {
        const gpa = sema.gpa;
        const body_id: u32 = @intCast(self.bodies.items.len);
        if (owner) |owner_inst| {
            // Parent-first numbering is this function's own promise: the owner is a member of the
            // body that is already tabled, so its id is smaller. A ReleaseFast build that let the
            // order slip would pair a body with an unrelated parent instead of reporting the mistake.
            const parent = self.body_of.get(owner_inst) orelse
                abortCompilation("body tree owner is not in a walked body", .{});
            alwaysAssert(parent < body_id, "body tree ids are not parent-first", .{});
        }
        try self.bodies.append(gpa, .{
            .owner = owner,
            .body_kind = body_kind,
            .key = key,
        });
        try self.walkBody(sema, body_id, child, nest_depth + 1);
    }

    fn walkBody(
        self: *BodyTree,
        sema: *const Sema,
        body_id: u32,
        body: []const Air.Inst.Index,
        nest_depth: u32,
    ) Zcu.SemaError!void {
        // The pass's nesting envelope; this is the site that enforces it.
        if (nest_depth > max_body_nesting) {
            self.downgradeShape(.nesting_limit);
            return;
        }
        const gpa = sema.gpa;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const extra = sema.air_extra.items;
        const view = airViewOf(sema);
        for (body, 0..) |inst, pos| {
            self.body_of.setOnce(inst, body_id);
            const tag = tags[@intFromEnum(inst)];
            if (tag == .z_yield) try self.yield_sites.append(gpa, .{
                .inst = inst,
                .body = body_id,
                .pos = @intCast(pos),
            });
            switch (tag) {
                .block, .loop => {
                    const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                    const block_extra = view.extraData(Air.Block, payload);
                    if (!fits(extra.len, block_extra.end, block_extra.data.body_len)) {
                        self.downgradeAudit(.air_table_block);
                        continue;
                    }
                    const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
                    const body_kind: BodyKind = if (tag == .loop) .loop_body else .block_body;
                    try self.addBody(sema, inst, body_kind, .none, child_body.get(), nest_depth);
                },
                .cond_br => {
                    const payload = datas[@intFromEnum(inst)].pl_op.payload;
                    const cond_extra = view.extraData(Air.CondBr, payload);
                    const then_len = cond_extra.data.then_body_len;
                    const else_len = cond_extra.data.else_body_len;
                    if (!fits(extra.len, cond_extra.end, then_len) or !fits(extra.len, @as(usize, cond_extra.end) + then_len, else_len)) {
                        self.downgradeAudit(.air_table_cond);
                        continue;
                    }
                    // trailing confirmed via emission as an Index table (not Ref); read
                    // directly through a validated handle.
                    const then_arm = borrowBody(sema, cond_extra.end, then_len);
                    const else_arm = borrowBody(sema, cond_extra.end + then_len, else_len);
                    try self.addBody(sema, inst, .then_body, .none, then_arm.get(), nest_depth);
                    try self.addBody(sema, inst, .else_body, .none, else_arm.get(), nest_depth);
                },
                .@"try", .try_cold => {
                    const payload = datas[@intFromEnum(inst)].pl_op.payload;
                    const try_extra = view.extraData(Air.Try, payload);
                    if (!fits(extra.len, try_extra.end, try_extra.data.body_len)) {
                        self.downgradeAudit(.air_table_try);
                        continue;
                    }
                    const child_body = borrowBody(sema, try_extra.end, try_extra.data.body_len);
                    try self.addBody(sema, inst, .try_body, .none, child_body.get(), nest_depth);
                },
                .try_ptr, .try_ptr_cold => {
                    const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                    const try_ptr_extra = view.extraData(Air.TryPtr, payload);
                    if (!fits(extra.len, try_ptr_extra.end, try_ptr_extra.data.body_len)) {
                        self.downgradeAudit(.air_table_try_ptr);
                        continue;
                    }
                    const child_body = borrowBody(sema, try_ptr_extra.end, try_ptr_extra.data.body_len);
                    try self.addBody(sema, inst, .try_body, .none, child_body.get(), nest_depth);
                },
                .switch_br, .loop_switch_br => {
                    const unwrapped_switch = view.unwrapSwitch(inst);
                    var case_iter = unwrapped_switch.iterateCases();
                    while (case_iter.next()) |switch_case| {
                        try self.addBody(sema, inst, .case_body, .{ .case_idx = switch_case.idx }, bodyRefFromSlice(sema, switch_case.body).get(), nest_depth);
                    }
                    try self.addBody(sema, inst, .switch_else_body, .none, bodyRefFromSlice(sema, case_iter.elseBody()).get(), nest_depth);
                },
                .dbg_inline_block => {
                    const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                    const inline_extra = view.extraData(Air.DbgInlineBlock, payload);
                    if (!fits(extra.len, inline_extra.end, inline_extra.data.body_len)) {
                        self.downgradeAudit(.air_table_inline);
                        continue;
                    }
                    const child_body = borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
                    try self.addBody(sema, inst, .inline_body, .none, child_body.get(), nest_depth);
                },
                // The site's payload names the cancel cleanup's members. A range past the table is
                // a written-wrong payload (Sema's), so it audits instead of reading out of bounds;
                // the body itself is tabled after the entry body's walk, so the ids stay put.
                .z_call => {
                    const z_call_payload = view.extraData(Air.ZCall, datas[@intFromEnum(inst)].ty_pl.payload).data;
                    if (z_call_payload.cleanup_len == 0) continue;
                    if (!fits(extra.len, z_call_payload.cleanup_off, z_call_payload.cleanup_len)) {
                        self.downgradeAudit(.air_table_cleanup);
                        continue;
                    }
                    try self.cleanup_sites.append(gpa, inst);
                },
                else => {},
            }
        }
    }
};

// The failure model has two top-level classes; the payloads below them choose wording and debug
// labels, not another result class. Pin the class of every member so moving one across the split is
// a test change, not a silent reclassification. `Shape` is exhaustive over the constructs a source
// change can remove, and `Internal` over what the compiler owes for its own work: a check it reached
// (`check`), a read that did not hold (`decode`), and the unlowered evidence (`unlowered_z_inst`).
test "the failure model keeps shapes and internal failures on their own side" {
    const shapes = [_]Failure{
        .{ .shape = .nesting_limit },
        .{ .shape = .{ .instruction = .wasm_memory_size } },
        .{ .shape = .{ .spawn = .{ .frame_too_large = .{ .allocation_size = 8, .frame_size = 4, .max_size = std.math.maxInt(u32) } } } },
        .{ .shape = .{ .spawn = .{ .alignment_too_large = .{ .alignment = 65536, .max_alignment = 32768 } } } },
    };
    for (shapes) |failure| try std.testing.expectEqualStrings("shape", failure.debugTag());

    const internal = [_]Failure{
        .{ .internal = .{ .check = .{ .emitted_body = .duplicate } } },
        .{ .internal = .{ .check = .{ .emitted_body = .missed_ref } } },
        .{ .internal = .{ .check = .{ .emitted_body = .dominance } } },
        .{ .internal = .{ .check = .{ .emitted_body = .slot_align } } },
        .{ .internal = .{ .check = .{ .lowered_air = .unlowered_z_inst } } },
        .{ .internal = .{ .check = .{ .plan_audit = "plan audit" } } },
        .{ .internal = .{ .check = .{ .body_tree_audit = .yield_table } } },
        .{ .internal = .{ .decode = .{ .air = "body-walk-br-join" } } },
        .{ .internal = .{ .decode = .{ .callee = "callee-analysis" } } },
        .{ .internal = .{ .decode = .{ .spawn = "first-call-not-a-call" } } },
        .{ .internal = .{ .decode = .{ .drive = "drive-inst-loc" } } },
        .{ .internal = .{ .unlowered_z_inst = .arg } },
    };
    for (internal) |failure| try std.testing.expectEqualStrings("internal", failure.debugTag());
    // A failed read keeps its origin as the debug detail, so the transcript names the step that
    // could not read rather than only the member that carries it.
    try std.testing.expectEqualStrings(
        "body-walk-br-join",
        (Failure{ .internal = .{ .decode = .{ .air = "body-walk-br-join" } } }).debugDetail(),
    );
    // The two head-field limits keep their own transcript tokens: a reader can tell a size
    // refusal from an alignment refusal without decoding the wording.
    try std.testing.expectEqualStrings(
        "frame-too-large",
        (Failure{ .shape = .{ .spawn = .{ .frame_too_large = .{
            .allocation_size = 8,
            .frame_size = 4,
            .max_size = std.math.maxInt(u32),
        } } } }).debugDetail(),
    );
    try std.testing.expectEqualStrings(
        "alignment-too-large",
        (Failure{ .shape = .{ .spawn = .{ .alignment_too_large = .{
            .alignment = 65536,
            .max_alignment = 32768,
        } } } }).debugDetail(),
    );
}

// The ICE note prints the token the `self-check:` line recorded, so the two must be one string per
// invariant: a member whose token repeats another, loses the family prefix, or never reaches the
// note would leave a reader grepping a word no line contains. Pinned here rather than in a fixture
// because a program cannot make the pass reach any of them.
//
// One token is deliberately outside the `lowered-` family: `unlowered-z-inst` names an instruction
// state, and prefixing it would spell `lowered-unlowered-...`. The exception is pinned rather than
// assumed, so a later rename has to decide it again.
test "every lowered AIR invariant has its own family token" {
    const violations = comptime std.enums.values(Failure.Internal.Check.LoweredAirViolation);
    var tokens: [violations.len][]const u8 = undefined;
    var count: usize = 0;
    for (violations) |violation| {
        const token = violation.token();
        if (violation == .unlowered_z_inst) {
            try std.testing.expectEqualStrings("unlowered-z-inst", token);
        } else {
            try std.testing.expect(std.mem.startsWith(u8, token, "lowered-"));
        }
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        try std.testing.expectEqualStrings(
            token,
            (Failure{ .internal = .{ .check = .{ .lowered_air = violation } } }).debugDetail(),
        );
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The eight refusals of `checkLoweredAir`/`checkEmitOrder`.
    try std.testing.expectEqual(@as(usize, 8), count);
}

// The commit gate's verdicts reach the user through the same token the `failure:` line records:
// `emittedBodyFailure` logs `token()`, `reportInternalFailure` prints it in the ICE note, and
// `debugDetail()` carries it into the failure transcript. Pinning the set keeps a member from
// being added with a spelling no line contains.
test "every emitted-body verdict has its own family token" {
    const violations = comptime std.enums.values(Failure.Internal.Check.EmittedBodyViolation);
    var tokens: [violations.len][]const u8 = undefined;
    var count: usize = 0;
    for (violations) |violation| {
        const token = violation.token();
        try std.testing.expect(std.mem.startsWith(u8, token, "emit-verify-"));
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        try std.testing.expectEqualStrings(
            token,
            (Failure{ .internal = .{ .check = .{ .emitted_body = violation } } }).debugDetail(),
        );
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The six verdicts of the emission-stage checks.
    try std.testing.expectEqual(@as(usize, 6), count);
}

// The hint bags are one layout rule shared by this writer, `Air.UnwrappedSwitch` and the front
// end's writer: a wrong count moves every word that follows it, so the point where a second bag
// starts has to be a stated number. The corpus's widest switch does not reach it;
// `tests/zfn-branch-hint.zig` carries the end-to-end pin on the packed bits themselves.
test "switch hint bags hold ten prongs and cover the else prong" {
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(0));
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(9));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(10));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(19));
    try std.testing.expectEqual(@as(u32, 3), Air.SwitchBr.hintBagCount(20));
}

// The tables the body tree reads back are Sema's, so a mismatch is a compiler bug: splitting the
// downgrades into `Reason` (a shape the program can cause, worded as that shape) and `Audit` (a
// check of the walk's own bookkeeping, worded as an internal error) is what picks the wording
// family. Both sides are pinned, because moving a member across is a decision about who gets
// blamed for a body that failed to lower -- not a detail of the walk.
test "the body tree blames shapes and audits its own tables, with a distinct token per table" {
    try std.testing.expectEqual(@as(usize, 2), std.enums.values(BodyTree.Reason).len);
    const audits = comptime std.enums.values(BodyTree.Audit);
    var tokens: [audits.len][]const u8 = undefined;
    var count: usize = 0;
    for (audits) |audit| {
        if (audit == .none) continue;
        const token = audit.token();
        try std.testing.expect(std.mem.startsWith(u8, token, "body-tree-"));
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The six AIR extra table ranges the walk reads back, plus the flat `z_yield` count.
    try std.testing.expectEqual(@as(usize, 7), count);
}

// ==== Drive input decode and expansion ====

/// Expand the body's z_resume/z_cancel z instructions one by one, wherever the search reaches them: the
/// main body, block/loop bodies, both cond arms, every switch case and its else body, and the
/// cancel cleanups -- the one body kind no container references (a defer's clone, so only a zfn
/// body has one). The drive itself is driver-side work, so this runs for both body kinds: the
/// driver expansion handles every function's drives, and a zfn body reaches its own sites and
/// cleanups the same way a plain body does (cancel sets canceling + skips already-set branches).
/// The task operand only has to be a `*@Task()` value: the lowered zfn address is read back
/// from the task head (the spawn expansion stored it there), so the spawn may live in any
/// function and the operand may arrive from a local, a container or a parameter.
/// Each z instruction is independent: a step that fails leaves that instruction unexpanded, and
/// an unlowered z instruction is then named when the body fails -- the unlowered tag on a plain
/// body, the returned failure on a zfn body. The backend's `failZUnlowered` arm is a backstop
/// neither path reaches.
fn expandDrive(pt: Zcu.PerThread, sema: *Sema) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    var first_failure: ?Failure = null;
    while (true) {
        // Each round rewrites the AIR, and the next round's search reads it. Checking here,
        // rather than once at the end, means a rewrite that left a body pointing outside
        // itself is reported instead of being walked.
        assertLoweredAir(sema);
        // Live read per round (each round rewrites the AIR; a bound slice would dangle
        // past the first expansion - use_after_growth).
        const target = findNextExpansionInst(sema, .drive, &failed_expansions);
        const z_inst = target orelse break;
        const is_cancel = tagOf(sema, z_inst) == .z_cancel;
        const outcome = if (is_cancel) try expandCancelOne(pt, sema, z_inst) else try expandResumeOne(pt, sema, z_inst);
        if (outcome.failureOrNull()) |failure| {
            if (first_failure == null) first_failure = failure;
            try failed_expansions.put(gpa, z_inst, {});
        }
    }
    if (failed_expansions.count() != 0) {
        log.debug("drive-expansion-failures: failed_expansions={d}", .{failed_expansions.count()});
    }
    if (first_failure) |failure| return .{ .failure = failure };
    return .{ .ok = {} };
}

/// resume/cancel share drive decode results (all owned/value copies).
const DriveInputs = struct {
    task_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    state_union_ty: Type,
    state_tag_ty: Type,
    result_ty: Type, // The root zfn's UserRet payload (what `.done` carries).
    entry_ty: Type, // Erased lowered zfn entry pointer (task `entry` field, spawn-written)
    ctx_ty: Type, // ctx type (head field 0); void when the root declares no ZTaskContext.
    inst_loc: InstLoc, // Body nesting (body/cond arm) and position of the drive z instruction.
};

/// Decode the drive inputs (shared by resume/cancel; z instruction void + Bin{t,arg}). A failure
/// carries the refusing origin; the caller leaves the z instruction unexpanded and keeps the
/// baseline.
/// Convention: decode time read-only (appends may reallocate).
fn decodeDriveInputs(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
) Zcu.SemaError!FailureOr(DriveInputs) {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const view = airViewOf(sema);
    // Decode reads stay live per use (tagOf/dataOf re-derive the slice; no bound
    // slice spans statements here - use_after_growth).

    // -- decode time (read-only, no appends) --
    // z instruction: void; Bin{t, arg} (Sema already coerced arg to ResumeArg).
    const drive_inputs = airViewOf(sema).extraData(Air.Bin, dataOf(sema, z_inst).ty_pl.payload).data;
    const task_ref = drive_inputs.lhs;
    const arg_ref = drive_inputs.rhs;
    // The operand's own type carries the whole driver input set (Sema types it
    // `*@Task()`): the task type names the frame offset, the state union (tag + result
    // payload) and the reserved entry field that the spawn expansion filled with the
    // erased lowered zfn address. Nothing else needs to be in scope, so a task may arrive from a
    // local, a container element or a parameter (the same `@Task()` type is shared by
    // every zfn of a given signature, hence the entry rather than a type lookup).
    const task_ptr_ty = view.typeOf(task_ref, ip);
    if (task_ptr_ty.zigTypeTag(zcu) != .pointer) {
        return .{ .failure = decodeDriveFailure("drive-task-not-ptr", "z_inst={d} type_tag={s}", .{
            @intFromEnum(z_inst), @tagName(task_ptr_ty.zigTypeTag(zcu)),
        }) };
    }
    const task_ty = task_ptr_ty.childType(zcu);
    // Measure Task: the head fields are resolved by name and proved to match the layout
    // constants the emitter encodes (state union variant order included), so the indices read
    // below are known to name the fields they claim.
    try task_ty.resolveFields(pt);
    // The type's layout still has to be resolved here even though the frame offset comes from
    // the head: the cancel path takes a byte-aligned pointer to the state union, which asks for
    // that union's alignment, and resolving the layout is what supplies it.
    try task_ty.resolveLayout(pt);
    const head = try TaskHead.resolve(pt, task_ty);
    const state_union_ty = head.state_union_ty;
    const state_tag_ty = head.state_tag_ty;
    const result_ty = head.result_ty;
    const entry_ty = head.entry_ty;
    // Locate z instruction membership (main top level + block/loop nesting; decode-time
    // read-only, positions authoritative).
    const inst_loc = locateInstBody(sema, z_inst) orelse {
        return .{ .failure = decodeDriveFailure("drive-inst-loc", "z_inst={d} task_ref={d}", .{
            @intFromEnum(z_inst), @intFromEnum(task_ref),
        }) };
    };
    return .{ .ok = .{
        .task_ref = task_ref,
        .arg_ref = arg_ref,
        .state_union_ty = state_union_ty,
        .state_tag_ty = state_tag_ty,
        .result_ty = result_ty,
        .entry_ty = entry_ty,
        .ctx_ty = task_ty.fieldType(TaskHeadLayout.ctx, zcu),
        .inst_loc = inst_loc,
    } };
}

/// Build the drive (shared by resume/cancel): state set to .resuming + arg into slot +
/// frame/result derivation + drive call + yielded/done native if. Return exp (the
/// caller handles splice + z instruction). All inputs value-copied through DriveInputs (the
/// entry type rides along; the entry itself is loaded at emission time).
/// Shape failures (theoretically unreachable, decode already verified) carry the failure from
/// `driveStatusType`.
///
/// The sequence is built in steps, and each step owns the instructions it creates: it appends them
/// to the list it is handed, so "this instruction belongs to the drive" is a property of the step
/// rather than of a line someone remembered to add. The list matters to both callers and they would
/// break differently without a member: `spliceAtLoc` places it after the z instruction, while
/// the cancel path hands the list over as an arm body, where a missing instruction simply does not
/// execute. `emitTerminalSequence` is the one step whose instructions stay out of the list -- they
/// live in the arms of the block it is handed -- and it documents that rule itself.
fn emitDriveSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    drive_inputs: *const DriveInputs,
) Zcu.SemaError!FailureOr(std.ArrayListUnmanaged(Air.Inst.Index)) {
    // Read-only, and before a single instruction exists: a failure leaves the AIR untouched, so the
    // caller can leave the z instruction unexpanded and keep the baseline body.
    const drive_status_ty = switch (driveStatusType(pt.zcu, drive_inputs.task_ref)) {
        .ok => |ty| ty,
        .failure => |failure| return .{ .failure = failure },
    };
    const gpa = pt.zcu.gpa;
    var writer = AirWriter{ .sema = sema };
    var sequence: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    const state_ptr_inst = try emitDriveGuard(&writer, pt, &sequence, drive_inputs);
    try emitDriveResumeStore(&writer, pt, &sequence, drive_inputs, state_ptr_inst);
    const operands = try emitDriveCalleeOperands(&writer, pt, &sequence, drive_inputs, state_ptr_inst);
    const drive_call_inst = try emitDriveCall(&writer, pt, &sequence, drive_inputs, operands);
    // Dispatch on what the drive returned: a Sema native-if, where both arms branch to the block
    // that closes the sequence and `emitTerminalSequence` owns the arm shapes.
    const drive_yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded);
    const is_yielded_inst = try writer.appendCmpEq(drive_call_inst.toRef(), drive_yielded_ref);
    try sequence.append(gpa, is_yielded_inst);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    try sequence.append(gpa, outer_block_inst);
    try emitTerminalSequence(sema, pt, &writer, drive_inputs.state_tag_ty, .{
        .outer_block_inst = outer_block_inst,
        .is_yielded_inst = is_yielded_inst,
        .state_ptr_inst = state_ptr_inst,
        .task_ref = drive_inputs.task_ref,
        .ctx_ty = drive_inputs.ctx_ty,
        .checks_canceling = true,
    });
    // Hand the drive's products to the caller (exp ownership transfers, never deinit).
    return .{ .ok = sequence };
}

/// DriveStatus return type a drive compares against, or the failure when this body cannot build a
/// drive.
///
/// `publishedDriveStatusType` owns the gate and its mutex; this route adds only the origin. The value
/// is read once and carried: the slot is per compilation and another function's lowering may set
/// it, so a second read late in the build could name a different zfn.
fn driveStatusType(zcu: *Zcu, task_ref: Air.Inst.Ref) FailureOr(Type) {
    const ty = publishedDriveStatusType(zcu) orelse {
        // A drive only ever sees a task value after a spawn resolved its zfn, and that rewrite
        // sets the flow type first, so a miss would mean the front end changed that order.
        return .{ .failure = decodeDriveFailure("drive-status-missing", "task_ref={d}", .{@intFromEnum(task_ref)}) };
    };
    return .{ .ok = ty };
}

/// Drive guard: a drive proceeds only from `.yielded` (resume and cancel agree; the cancel path's
/// already-set skip branches live in `expandCancelOne`). Every other state -- `.spawning`,
/// `.resuming`, `.done`, `.canceled` -- traps the way a source-level `unreachable` does.
///
/// Returns the task's state field pointer, which the rest of the sequence and the terminal emitter
/// write through: the address is fixed once the spawn allocated the task, and the drive side knows
/// the `Task` type from its own decode, so no side table is involved.
///
/// Membership: the field pointer, its load, the tag read and the wrapping `block` join `out`. The
/// panic call, the sealing `unreach`, the join branch and the dual-arm branch do not -- they are
/// reachable through that block's body, and rooting them here as well would duplicate them into a
/// second body and strand the arms.
///
/// The panic is a `call` the pass builds, followed by `unreach`, never a bare `unreach`. At the LLVM
/// layer a bare `unreach` is a single `unreachable` instruction with no call, and LLVM keeps a panic
/// path only after seeing `call panic; unreachable`; a block holding nothing but the terminator may
/// be pruned as unreachable (the guard probes prove this by passing: a terminal re-drive landing in
/// such a block is silently skipped). Isomorphic with `Sema.zirUnreachable`, which picks
/// `safetyPanic(.reached_unreachable)` when `wantSafety` is set; the mode answer that decides it
/// comes from `Sema.wantSafetyByMode`, and the call below says what the pass cannot honor.
fn emitDriveGuard(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
) Zcu.SemaError!Air.Inst.Index {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    // The guard traps the way a source-level `unreachable` does, so it asks the same mode question
    // every other safety decision asks: `Sema.wantSafetyByMode` owns the answer. The pass cannot
    // take the finer-grained route -- a `Block` carries `@setRuntimeSafety` and the comptime
    // short-circuit, and the pass has neither, so a drive inside a `@setRuntimeSafety(false)` scope
    // is still guarded.
    const want_safety = Sema.wantSafetyByMode(zcu.optimizeMode());
    const state_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(drive_inputs.state_union_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.state,
    );
    try out.append(gpa, state_ptr_inst);
    const guard_state_value = try writer.appendLoad(
        Air.internedToRef(drive_inputs.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    try out.append(gpa, guard_state_value);
    const guard_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_inputs.state_tag_ty.toIntern()),
        .operand = guard_state_value.toRef(),
    } } });
    try out.append(gpa, guard_tag_inst);
    const yielded_tag = try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.yielded);
    const guard_is_yielded = try writer.appendCmpEq(guard_tag_inst.toRef(), yielded_tag);
    try out.append(gpa, guard_is_yielded);
    const guard_block = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    // The panic entry comes straight from builtin: the pass layer calls
    // `ensureMemoizedStateUpToDate` itself, which is the inner half of `Sema.getPanicIdFunc`, and
    // the `declareDependency` half is a no-op off-incremental. The call carries zero arguments,
    // through the same builder the drive call uses.
    const guard_panic_call: ?Air.Inst.Index = blk: {
        if (!want_safety) break :blk null;
        if (!zcu.backendSupportsFeature(.panic_fn)) break :blk null;
        try pt.ensureMemoizedStateUpToDate(.panic);
        const panic_fn_idx = zcu.builtin_decl_values.get(.@"panic.reachedUnreachable");
        if (panic_fn_idx == .none) break :blk null;
        switch (sema.owner.unwrap()) {
            .func => |owner_func| ip.funcSetHasErrorTrace(owner_func, true),
            else => {},
        }
        try zcu.ensureFuncBodyAnalysisQueued(ip.unwrapCoercedFunc(panic_fn_idx));
        break :blk try writer.appendCall(Air.internedToRef(panic_fn_idx), &.{});
    };
    const guard_unreach_inst = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    const guard_join_br = try writer.appendBr(guard_block, .void_value);
    const guard_cond_br = if (guard_panic_call) |panic_call|
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{guard_join_br}, &.{ panic_call, guard_unreach_inst })
    else
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{guard_join_br}, &.{guard_unreach_inst});
    try setBlockBody(sema, guard_block, &.{guard_cond_br});
    try out.append(gpa, guard_block);
    return state_ptr_inst;
}

test "the drive guard's safety decision follows the build mode" {
    // The pass has no `Block`, so the mode default is the whole answer it gets; this pins the
    // direction a mistaken flip would break. The scope override the pass cannot see is covered by
    // `tests/setrt-cross.zig`, which runs a `@setRuntimeSafety` body end to end.
    try std.testing.expect(Sema.wantSafetyByMode(.Debug));
    try std.testing.expect(Sema.wantSafetyByMode(.ReleaseSafe));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseFast));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseSmall));
}

/// Move the task into `.resuming` and hand the resume argument to the lowered zfn.
///
/// The tag is transient: the lowered zfn's return path rewrites it to `.yielded` or `.done` once the
/// re-call returns. The argument goes into the state union's `.resuming` payload, and only when it
/// occupies bytes: a zero-width `ResumeArg` (`void`, `struct {}`) has nothing to move.
fn emitDriveResumeStore(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const arg_ty = airViewOf(writer.sema).typeOf(drive_inputs.arg_ref, &zcu.intern_pool);
    // Measure before creating anything: a size failure is not a shape mismatch, it propagates and
    // aborts the pass, and the AIR should not be left holding half a store when the measurement
    // itself cannot complete.
    const need_arg_payload = (try abiSizeOrFail(pt, .drive_arg, arg_ty)) != 0;
    const resume_state_inst = try writer.appendSetUnionTag(
        state_ptr_inst.toRef(),
        try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.resuming),
    );
    try out.append(gpa, resume_state_inst);
    if (!need_arg_payload) return;
    const payload_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
        state_ptr_inst.toRef(),
        TaskStateIndex.resuming,
    );
    const arg_store_inst = try writer.appendStore(payload_ptr_inst.toRef(), drive_inputs.arg_ref);
    try out.appendSlice(gpa, &.{ payload_ptr_inst, arg_store_inst });
}

/// What the drive call carries after the task handle: the frame the lowered zfn reads its parameters from
/// and writes its locals into, and the slot it writes its result through (a typed null when the
/// result has no runtime bits).
const DriveCallOperands = struct {
    frame: Air.Inst.Ref,
    result: Air.Inst.Ref,
};

/// The two pointers the drive call carries, in the shape its ABI triple expects.
///
/// The frame offset is derived from the alignment the spawn stored in the head, with
/// `alignForward(S, A) = ((S - 1) | (A - 1)) + 1` and `S = @sizeOf(@Task())`. Reading a stored offset
/// back would cost the same load but keep two definitions of the layout, and recomputing it from the
/// frame type is impossible here: `@Task()` is one type per compilation
/// (`std.ztask.Task(Context, Result, ResumeArg)` read from the root context), while a frame belongs
/// to one zfn instantiation, so the head cannot name the frame it was allocated with. The or-shape
/// needs no wrapping arithmetic: `A >= 1`, so `A - 1` cannot underflow.
///
/// The result slot takes the same shape as a spawn's: a result with no runtime bits passes a typed
/// null, anything else the address of the state union's `.done` payload, wrapped in the same optional
/// so the lowered zfn sees one parameter type on both paths.
fn emitDriveCalleeOperands(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!DriveCallOperands {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    const usize_ty = Type.fromInterned(.usize_type);
    const u16_ty = Type.fromInterned(.u16_type);
    const bytes_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type,
        .flags = .{ .size = .many },
    })).toIntern());
    const alloc_align_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(u16_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.alloc_align,
    );
    try out.append(gpa, alloc_align_ptr_inst);
    // The head keeps the alignment in 16 bits; the byte arithmetic below is pointer-sized, so it is
    // widened once here.
    const alloc_align_u16_inst = try writer.appendLoad(
        Air.internedToRef(u16_ty.toIntern()),
        alloc_align_ptr_inst.toRef(),
    );
    try out.append(gpa, alloc_align_u16_inst);
    const alloc_align_value_inst = try writer.appendIntcast(
        Air.internedToRef(usize_ty.toIntern()),
        alloc_align_u16_inst.toRef(),
    );
    try out.append(gpa, alloc_align_value_inst);
    // Fresh read: the appends above may have reallocated the instruction backing (never hold a read
    // across appends). The handle is a task pointer (the allocation base); the size the derivation
    // needs is the head struct's.
    const task_ty = airViewOf(sema).typeOf(drive_inputs.task_ref, ip).childType(zcu);
    const head_size = try abiSizeOrFail(pt, .drive_head, task_ty);
    const align_minus_one_inst = try writer.appendSub(
        alloc_align_value_inst.toRef(),
        Air.internedToRef((try pt.intValue(usize_ty, 1)).toIntern()),
    );
    try out.append(gpa, align_minus_one_inst);
    const aligned_size_inst = try writer.appendOr(
        Air.internedToRef((try pt.intValue(usize_ty, head_size - 1)).toIntern()),
        align_minus_one_inst.toRef(),
    );
    try out.append(gpa, aligned_size_inst);
    const frame_start_inst = try writer.appendAdd(
        aligned_size_inst.toRef(),
        Air.internedToRef((try pt.intValue(usize_ty, 1)).toIntern()),
    );
    try out.append(gpa, frame_start_inst);
    const task_bytes_inst = try writer.appendBitcast(bytes_ptr_ty_ref, drive_inputs.task_ref);
    try out.append(gpa, task_bytes_inst);
    const frame_bytes_inst = try writer.appendPtrAdd(
        bytes_ptr_ty_ref,
        task_bytes_inst.toRef(),
        frame_start_inst.toRef(),
    );
    try out.append(gpa, frame_bytes_inst);
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const frame_erased_ptr_inst = try writer.appendBitcast(anyopaque_ptr_ty_ref, frame_bytes_inst.toRef());
    try out.append(gpa, frame_erased_ptr_inst);
    const result_ref: Air.Inst.Ref = if (!drive_inputs.result_ty.hasRuntimeBits(zcu))
        Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern())
    else blk: {
        const result_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(drive_inputs.result_ty)).toIntern()),
            state_ptr_inst.toRef(),
            TaskStateIndex.done,
        );
        try out.append(gpa, result_ptr_inst);
        const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ty_ref, result_ptr_inst.toRef());
        try out.append(gpa, result_any_ptr);
        const wrapped_optional = try writer.appendWrapOptional(
            Air.internedToRef(opt_anyopaque_ty.toIntern()),
            result_any_ptr.toRef(),
        );
        try out.append(gpa, wrapped_optional);
        break :blk wrapped_optional.toRef();
    };
    return .{ .frame = frame_erased_ptr_inst.toRef(), .result = result_ref };
}

/// Emit the drive call through the lowered zfn entry the spawn expansion stored in the head.
///
/// The callee is a runtime value here, so the call carries only the ABI triple: a lowered zfn's leading
/// user parameters live in the frame (the spawn and `zcall` first entries store them there), and the
/// ABI narrowing dropped them from the prototype -- hence the erased entry type, which is not a
/// `zfn` (no skipping, exactly three arguments).
fn emitDriveCall(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    operands: DriveCallOperands,
) Zcu.SemaError!Air.Inst.Index {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const entry_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(drive_inputs.entry_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.entry,
    );
    try out.append(gpa, entry_ptr_inst);
    const entry_val_inst = try writer.appendLoad(
        Air.internedToRef(drive_inputs.entry_ty.toIntern()),
        entry_ptr_inst.toRef(),
    );
    try out.append(gpa, entry_val_inst);
    const drive_call_inst = try writer.appendCall(entry_val_inst.toRef(), &.{
        drive_inputs.task_ref,
        operands.frame,
        operands.result,
    });
    try out.append(gpa, drive_call_inst);
    return drive_call_inst;
}

// ==== Instruction location and write-back ====

/// Locate result for any AIR instruction: which body a member sits in and where. `owner` is the
/// instruction that holds the body -- a container, or the `z_call` a cancel cleanup belongs to --
/// and null only for the main body; `body_kind` says which of that owner's bodies it is, and
/// `case_idx` which case of a switch arm.
const InstLoc = struct {
    owner: ?Air.Inst.Index,
    body_kind: BodyKind,
    pos: usize,
    /// Names the case when `body_kind` is `.case_body`; unused by every other kind.
    case_idx: u32 = 0,
};

/// Whether two located members sit in the same body (a cleanup is identified by its site, a switch
/// arm by the case it belongs to).
fn sameBody(lhs: InstLoc, rhs: InstLoc) bool {
    return lhs.owner == rhs.owner and lhs.body_kind == rhs.body_kind and
        lhs.case_idx == rhs.case_idx;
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

/// Recursively DFS for the next z instruction of `expansion_kind` whose expansion has not already
/// failed. Reaches the main body, block/loop bodies, inlined bodies (`.dbg_inline_block`, where z
/// instructions carried in by an `inline fn` live), both cond arms, every switch arm (each case and
/// the else body); depth capped at the walker's own nesting limit, conservatively stopping past the
/// cap. Read-only, no appends, borrowing safe.
fn findNextExpansionInst(
    sema: *Sema,
    expansion_kind: ExpansionKind,
    failed_expansions: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) ?Air.Inst.Index {
    const main_body = bodyRefFromSlice(sema, airViewOf(sema).getMainBody());
    return findNextExpansionInstRec(sema, main_body.get(), expansion_kind, failed_expansions, 0);
}

fn findNextExpansionInstRec(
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
fn locateInstBody(sema: *Sema, target: Air.Inst.Index) ?InstLoc {
    var main_scan = bodyRefFromSlice(sema, airViewOf(sema).getMainBody()).cursor();
    while (main_scan.next()) |inst| {
        if (inst == target) return .{ .owner = null, .body_kind = .main, .pos = main_scan.pos - 1 };
    }
    // Same reach as `findNextExpansionInst`: the cancel cleanups are reached from the sites that
    // own them, so a cleanup member is located by the same recursion rather than by a second walk.
    return locateInstRec(sema, bodyRefFromSlice(sema, airViewOf(sema).getMainBody()).get(), target, 0);
}

fn locateInstRec(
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
fn condArmOf(sema: *const Sema, owner: Air.Inst.Index, body_kind: BodyKind) BodyRef {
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
const SingleBodyWindow = struct { body_kind: BodyKind, start: usize, len: u32 };
fn singleBodyWindow(sema: *const Sema, inst: Air.Inst.Index) ?SingleBodyWindow {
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
fn containerBody(sema: *const Sema, inst: Air.Inst.Index) BodyRef {
    const window = singleBodyWindow(sema, inst) orelse abortCompilation("single-body container expected", .{});
    return borrowBody(sema, window.start, window.len);
}

/// Write back the single body a container instruction owns (new payload re-pointed, old body
/// orphaned). An inlined body's `func` travels with the rewrite: it names the function the body
/// came from for debug info, so dropping it would silently change what the AIR says.
fn writeContainerBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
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
fn cleanupBodyOf(sema: *const Sema, owner: Air.Inst.Index) BodyRef {
    const z_call_payload = airViewOf(sema).extraData(Air.ZCall, dataOf(sema, owner).ty_pl.payload).data;
    if (z_call_payload.cleanup_len == 0) abortCompilation("cleanup body without a recorded range", .{});
    return borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
}

/// The container a located body belongs to. `InstLoc.owner` is null for `.main` only, so a caller that
/// has already excluded `.main` has no null to unwrap: one here means the locator or the caller broke
/// the contract, and a plain `.?` would read whatever word happened to be there in a safety-off build.
fn bodyOwner(inst_loc: InstLoc) Air.Inst.Index {
    return inst_loc.owner orelse
        abortCompilation("located {s} body without an owner", .{@tagName(inst_loc.body_kind)});
}

/// Re-fetch the owner body (called after the appends; the offset handle stays valid across
/// them). The main body has no container: convert its live slice
/// at the borrow point (no append happens inside this call, so the conversion is exact).
fn bodyContaining(sema: *const Sema, inst_loc: InstLoc) BodyRef {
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
fn writeCleanupBody(sema: *Sema, owner: Air.Inst.Index, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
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
fn writeSwitchBody(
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
fn writeBodyAt(sema: *Sema, location: InstLoc, replacement: []const Air.Inst.Index) Zcu.SemaError!void {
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
fn spliceAtLoc(sema: *Sema, location: InstLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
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
fn replaceZInstWithNoOp(sema: *Sema, z_inst: Air.Inst.Index) void {
    const live_tags = sema.air_instructions.items(.tag);
    const live_datas = sema.air_instructions.items(.data);
    live_tags[@intFromEnum(z_inst)] = .dbg_empty_stmt;
    live_datas[@intFromEnum(z_inst)] = .{ .no_op = {} };
}

// ==== Resume, cancel and spawn expansion ====

/// Expand a single z_resume. A failure carries the refusing origin; the caller leaves the z
/// instruction unexpanded and preserves the baseline.
fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    try spliceAtLoc(sema, drive_inputs.inst_loc, sequence.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}

/// Expand a single z_cancel (canceling set-bit + thin resume wrapper; already-set skips
/// driving). A failure carries the refusing origin; the caller leaves the z instruction unexpanded
/// and preserves the baseline. Outer native if (is_cancel? skip : set-bit + drive); drive all inside
/// the else arm, the main splice takes only [cancel_ptr, is_c, outer] (single home, yield-value
/// discipline). `.canceled` finale translation is left to the terminal sequence (a body returns
/// only yielded/done to its caller).
fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    // cancel flag bit (Task.canceling: bool).
    const bool_ty = Type.fromInterned(.bool_type);
    var writer = AirWriter{ .sema = sema };
    const cancel_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.canceling,
    );
    const is_canceling_inst = try writer.appendLoad(Air.internedToRef(bool_ty.toIntern()), cancel_ptr_inst.toRef());
    const store_true_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_true);
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    const then_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // A cond_br arm is a body, so it has to end in a terminator even when the instructions before
    // it already leave in every path. This one belongs to the outer arm, whose last instruction is
    // the gate block; the gate keeps its own.
    const outer_else_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // Endpoint gate: the two finales are mutually exclusive, and a finished result must not be
    // re-judged, so a cancel that arrives
    // after the task retired leaves the task exactly as it is -- no flag, no drive. A suspended
    // task is driver-visible, so that is the one arm that sets the flag and drives; the transient
    // states are unreachable from a driver (the drive is synchronous, see emitDriveSequence) and
    // fall through to the drive guard, which reports them as the misuse they are.
    const state_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, drive_inputs.state_union_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.state,
    );
    const state_value_inst = try writer.appendLoad(
        Air.internedToRef(drive_inputs.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    const state_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_inputs.state_tag_ty.toIntern()),
        .operand = state_value_inst.toRef(),
    } } });
    const is_done_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.done));
    const is_canceled_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.canceled));
    const is_terminal_inst = try writer.appendBoolOr(is_done_inst.toRef(), is_canceled_inst.toRef());
    const gate_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    // Both gate arms break to the gate block itself, and the fall-through that follows it
    // (`outer_else_br_inst`) leaves the outer arm. A non-noreturn block must be a branch target or
    // liveness sees a block no `br` names.
    const gate_skip_br_inst = try writer.appendBr(gate_block_inst, .void_value);
    var gate_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer gate_arm.deinit(gpa);
    try gate_arm.append(gpa, store_true_inst);
    try gate_arm.appendSlice(gpa, sequence.items);
    try gate_arm.append(gpa, try writer.appendBr(gate_block_inst, .void_value));
    const gate_cond_inst = try writer.appendCondBr(is_terminal_inst.toRef(), &.{gate_skip_br_inst}, gate_arm.items);
    try setBlockBody(sema, gate_block_inst, &.{gate_cond_inst});
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.appendSlice(gpa, &.{
        state_ptr_inst,   state_value_inst, state_tag_inst,  is_done_inst,
        is_canceled_inst, is_terminal_inst, gate_block_inst, outer_else_br_inst,
    });
    const outer_cond_inst = try writer.appendCondBr(is_canceling_inst.toRef(), &.{then_br_inst}, else_arm.items);
    try setBlockBody(sema, outer_block_inst, &.{outer_cond_inst});
    var cancel_prefix: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer cancel_prefix.deinit(gpa);
    try cancel_prefix.appendSlice(gpa, &.{ cancel_ptr_inst, is_canceling_inst, outer_block_inst });
    try spliceAtLoc(sema, drive_inputs.inst_loc, cancel_prefix.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}

/// Expand the body's z_spawns one by one (alloc adjudication + head init + first call + state
/// branch). Each z instruction is independent: a step that fails leaves that instruction
/// unexpanded, and an unlowered z instruction is then named when the body fails (unlowered tag or
/// failure reason), never handed to the backend's unlowered backstop. The first refusal is the one
/// returned: a later refusal must not overwrite it.
/// A plain body runs this before its plan exists; a zfn body runs it from the emitter, after
/// publishing the frame its sites size themselves from.
fn expandSpawn(pt: Zcu.PerThread, sema: *Sema) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    var first_failure: ?Failure = null;
    while (true) {
        // The same tripwire the drive loop runs: each round rewrites the AIR and the next round's
        // search reads it, so a rewrite that left a body pointing outside itself is reported
        // instead of being walked.
        assertLoweredAir(sema);
        // Block-nested locating (recursive DFS; first expansion candidate wins).
        const target = findNextExpansionInst(sema, .spawn, &failed_expansions);
        const z_inst = target orelse break;
        switch (try expandSpawnOne(pt, sema, z_inst)) {
            .ok => {},
            .failure => |failure| {
                if (first_failure == null) first_failure = failure;
                try failed_expansions.put(gpa, z_inst, {});
            },
        }
    }
    if (first_failure) |failure| return .{ .failure = failure };
    return .{ .ok = {} };
}

/// Refuse a spawn z instruction, naming the origin in the debug log and returning the result type
/// the step owns. The origin is the only record of which step refused, so it stays the log key.
///
/// `limit` is the class switch, not just a payload: an allocation that does not fit the task
/// head's size or alignment field is the one kind of refusal a program can avoid, so its presence
/// is what makes the result `shape.spawn`; when it is absent the result is `.decode.spawn`. Every
/// other step here reads parts Sema emitted around the same z instruction -- the allocator join,
/// the inner `.call`, the hidden arguments -- and Sema builds all of them from the same node,
/// checking the callee, its arity and the argument tuple before it emits anything. A miss therefore
/// means the pass misread what it was handed, which no source change can remove. The caller keeps
/// the first failure, so a later refusal cannot overwrite the diagnostic.
inline fn spawnRefusal(
    comptime T: type,
    origin: []const u8,
    limit: ?Failure.Shape.SpawnLimit,
) FailureOr(T) {
    log.debug("spawn-refusal: {s}", .{origin});
    if (limit) |info| return .{ .failure = .{ .shape = .{ .spawn = info } } };
    return .{ .failure = .{ .internal = .{ .decode = .{ .spawn = origin } } } };
}

/// One spawn site, decoded from the z instruction and the two instructions Sema emitted around
/// it: the allocator try-unwrap join and the inner `.call` (the first drive). Sema stores the
/// site's shape as a
/// `ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len}` payload followed by the
/// `init` arguments; the expansion replaces the carrier call with the erased entry call at the
/// carrier's body position.
///
/// Decoding only reads. Every field here is either a value the emit half needs (a type, a
/// reference, a position) or an owned copy of a span, because the emit half appends to
/// `air_extra` and
/// an append may reallocate the array a borrowed slice points into. A site that does not fit the
/// expansion decodes to `.failure` before any copy is made, so the refusal path allocates nothing.
const SpawnSite = struct {
    /// The z instruction's own type, `Eu = !*@Task()`: the rewritten value and the `*Task`
    /// payload pointer are interned from it.
    error_union_ty: Type,
    /// The new task's head type (`@Task()`), the allocation's first region.
    task_ty: Type,
    /// The spawn target's root frame type (the new task's root frame).
    frame_ty: Type,
    /// The spawn target's result type (the callee's UserRet).
    callee_result_ty: Type,
    /// The task's state union and its tag type, as measured by `TaskHead.resolve`.
    state_union_ty: Type,
    state_tag_ty: Type,
    /// The allocator try-unwrap join's success value (`[]u8`) and the payload of the `.call` that
    /// produced it: two of its hidden arguments are backfilled with the allocation shape once the
    /// frame is measured. This is `Air.ZSpawn.allocation` decoded, and the `alloc_*` prefix is the
    /// task head's own word for the shape (`alloc_align` is a field name `TaskHead.resolve` proves),
    /// so the family stays spelled the way the ABI spells it.
    alloc_ref: Air.Inst.Ref,
    alloc_call_payload: u32,
    /// The context construction Sema decided on: either a value to store (`.none` function), or the
    /// `init` function to call (its receiver is the head's own ctx field).
    ctx_ref: Air.Inst.Ref,
    init_fn_ref: Air.Inst.Ref,
    /// The carrier `.call`: the callee and user arguments the expansion reads, and the body
    /// position the erased first drive takes. The carrier itself is not emitted.
    inner_call_inst: Air.Inst.Index,
    /// Allocation shape: the task head's size padded up to `alloc_align`, the frame that trails it,
    /// and the alignment both halves need.
    frame_start: u64,
    frame_size: u64,
    alloc_align: u64,
    /// Where the two chunks the pass builds go: the body that owns the z instruction, the position
    /// after everything the prologue reads, and the position of the first lowered zfn call.
    spawn_inst_loc: InstLoc,
    task_init_pos: usize,
    first_call_pos: usize,
    /// Owned copies of the init arguments and of the user arguments, each paired with the callee's
    /// declared parameter type (see `CallArg`).
    init_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty,
    user_args: std.ArrayListUnmanaged(CallArg) = .empty,

    fn deinit(self: *SpawnSite, gpa: std.mem.Allocator) void {
        self.init_args.deinit(gpa);
        self.user_args.deinit(gpa);
    }

    /// Decode one `z_spawn` z instruction into a `FailureOr(SpawnSite)`. A `.failure` means the
    /// shape does not fit a spawn expansion; the refusing origin names itself in the log and the
    /// caller leaves the z instruction unexpanded, for the unlowered report.
    fn decode(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(SpawnSite) {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        const view = airViewOf(sema);
        const z_inst_ty = dataOf(sema, z_inst).ty_pl.ty.toType();
        if (z_inst_ty.zigTypeTag(zcu) != .error_union) return spawnRefusal(SpawnSite, "z-inst-not-error-union", null);
        const task_ty = z_inst_ty.errorUnionPayload(zcu).childType(zcu);
        const spawn_extra = airViewOf(sema).extraData(Air.ZSpawn, dataOf(sema, z_inst).ty_pl.payload);
        const first_call = spawn_extra.data.first_call;
        const alloc_ref = spawn_extra.data.allocation;
        const ctx_ref = spawn_extra.data.ctx_value;
        const init_fn_ref = spawn_extra.data.init_fn;
        const init_args_len: usize = @intCast(spawn_extra.data.init_args_len);
        if (init_fn_ref == .none and init_args_len != 0) return spawnRefusal(SpawnSite, "init-args-without-init", null);
        const init_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[spawn_extra.end..][0..init_args_len]);
        // The first call's own `ty_pl`: it is the `.call` Sema left in the block flow, not a
        // wrapper z instruction; its callee and user arguments are the site's argument table.
        const inner_call_inst = first_call.toIndexAllowNone() orelse
            return spawnRefusal(SpawnSite, "first-call-ref-not-an-index", null);
        // inner .call: callee + user args (trailing 3 hidden slots backfilled later).
        if (tagOf(sema, inner_call_inst) != .call) return spawnRefusal(SpawnSite, "first-call-not-a-call", null);
        const inner_call_op = dataOf(sema, inner_call_inst).pl_op;
        const inner_call_payload = inner_call_op.payload;
        const arg_count: usize = @intCast(sema.air_extra.items[inner_call_payload]);
        if (arg_count < z_hidden_param_count) return spawnRefusal(SpawnSite, "hidden-args-missing", null);
        const inner_call_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[inner_call_payload + 1 ..][0..arg_count]);
        const user_arg_refs = inner_call_args[0 .. arg_count - z_hidden_param_count];
        const callee_value = (sema.resolveValue(inner_call_op.operand) catch
            return spawnRefusal(SpawnSite, "callee-unresolved", null)) orelse return spawnRefusal(SpawnSite, "callee-not-a-value", null);
        // The declared runtime parameter list the arguments fill. The callee is a function instance,
        // whose type holds runtime parameters only, so this length is exactly how many arguments a
        // call to it carries -- the same pairing `decodeCallSite` makes for `zcall`, and the same list
        // the callee's own body turns into `.arg` instructions.
        const callee_key = ip.indexToKey(callee_value.toIntern());
        if (callee_key != .func) return spawnRefusal(SpawnSite, "callee-not-a-function", null);
        const callee_func_ty = Type.fromInterned(callee_key.func.ty);
        const declared_param_count = (zcu.typeToFunc(callee_func_ty) orelse
            return spawnRefusal(SpawnSite, "callee-func-type-unavailable", null)).param_types.len;
        if (declared_param_count < z_hidden_param_count) return spawnRefusal(SpawnSite, "callee-param-count", null);
        if (declared_param_count - z_hidden_param_count != user_arg_refs.len) return spawnRefusal(SpawnSite, "user-arg-count", null);
        // A `.failure` here is a refusal the resolver already named in its log.
        const frame_ty = switch (try resolveChildFrameType(pt, callee_value.toIntern())) {
            .ok => |frame_ty| frame_ty,
            .failure => |failure| return .{ .failure = failure },
        };
        // The callee's user return type is registered by its body analysis, which the frame
        // resolution above has just ensured; read it after that ensure, under the registry's own
        // lock. Sema checked the same value against the spawn Result when it built the site, so a
        // miss here is an internal read failure, not a user shape.
        const callee_result_ty = blk: {
            const user_ret = zcu.zUserRetTypeOf(callee_value.toIntern()) orelse
                return spawnRefusal(SpawnSite, "callee-user-ret-unresolved", null);
            break :blk Type.fromInterned(user_ret);
        };
        // Measure the task head (Task + state union; resolveFields failure propagates; a broken
        // head = a systemic error reported loudly).
        try task_ty.resolveFields(pt);
        const head_size = try abiSizeOrFail(pt, .spawn_head, task_ty);
        const frame_size = try abiSizeOrFail(pt, .spawn_frame, frame_ty);
        // One allocation holds the task head and the frame that trails it, and the head is reached
        // through a `*Task` that claims the task's natural alignment, so the allocation is requested
        // with the alignment both halves need. Neither half dominates: a task head aligns to its
        // `entry` pointer (8) while a vector parameter or a promoted vector local in the frame asks
        // for 16 or more.
        const head_align = task_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(SpawnSite, "head-align-unresolved", null);
        const frame_align = frame_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(SpawnSite, "frame-align-unresolved", null);
        const alloc_align: u64 = @max(head_align, frame_align);
        // The head stores the alignment in u16 bytes; A is a power of two, so 32768 is the last
        // representable value. Refuse above it here, before the frame offset is derived and before
        // the head store would need an @intCast. A larger alignment is a property of the user's
        // frame, not a malformed part, so it is a shape refusal like a too-large allocation.
        if (alloc_align > TaskHeadLayout.max_alloc_align) {
            return spawnRefusal(SpawnSite, "alignment-too-large", .{ .alignment_too_large = .{
                .alignment = alloc_align,
                .max_alignment = TaskHeadLayout.max_alloc_align,
            } });
        }
        // Frame start offset: the head is sized for a `*Task` alone, so the frame is padded up
        // to a multiple of the allocation alignment. The drive layer derives this same value
        // from the stored alignment, so the padding is decided once, here, where the frame
        // type is known (and both sides compute `alignForward(S, A)`, never the old
        // frame-align-only form).
        const frame_start: u64 = std.mem.alignForward(u64, head_size, alloc_align);
        // The head stores the allocation size in 32 bits, so a task that does not fit has no
        // representation there: refuse loudly instead of truncating.
        const allocation_size = frame_start + frame_size;
        if (allocation_size > std.math.maxInt(u32)) {
            return spawnRefusal(SpawnSite, "frame-too-large", .{ .frame_too_large = .{
                .allocation_size = allocation_size,
                .frame_size = frame_size,
                .max_size = @as(u64, std.math.maxInt(u32)),
            } });
        }
        const head = try TaskHead.resolve(pt, task_ty);
        // alloc shape: Sema allocator try-unwrap join (unwrap_errunion_payload of a helper .call
        // with exactly 3 args; success value is []u8). The OOM error path lives in Sema's err
        // arm; the pass consumes only the success value.
        const alloc_inst = alloc_ref.toIndexAllowNone() orelse return spawnRefusal(SpawnSite, "alloc-ref-not-an-index", null);
        if (tagOf(sema, alloc_inst) != .unwrap_errunion_payload) return spawnRefusal(SpawnSite, "alloc-not-unwrapped", null);
        const alloc_call_ref = dataOf(sema, alloc_inst).ty_op.operand;
        const alloc_call_inst = alloc_call_ref.toIndexAllowNone() orelse return spawnRefusal(SpawnSite, "alloc-call-ref-not-an-index", null);
        if (tagOf(sema, alloc_call_inst) != .call) return spawnRefusal(SpawnSite, "alloc-call-not-a-call", null);
        const alloc_call_payload = dataOf(sema, alloc_call_inst).pl_op.payload;
        if (sema.air_extra.items[alloc_call_payload] != 3) return spawnRefusal(SpawnSite, "alloc-call-arg-count", null);
        // try success values must not be error unions (helper signature fixed at EU![]u8,
        // success values always []u8).
        if (view.typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return spawnRefusal(SpawnSite, "alloc-type-still-error-union", null);
        // Locate (all must hit in the same body with alloc < first call < z instruction;
        // block-nested owners consistent).
        const alloc_loc = locateInstBody(sema, alloc_inst) orelse return spawnRefusal(SpawnSite, "alloc-not-located", null);
        const inner_loc = locateInstBody(sema, inner_call_inst) orelse return spawnRefusal(SpawnSite, "inner-not-located", null);
        const inst_loc = locateInstBody(sema, z_inst) orelse return spawnRefusal(SpawnSite, "z-inst-not-located", null);
        if (!sameBody(alloc_loc, inner_loc) or !sameBody(inner_loc, inst_loc)) {
            return spawnRefusal(SpawnSite, "parts-in-different-bodies", null);
        }
        const alloc_pos = alloc_loc.pos;
        const first_call_pos = inner_loc.pos;
        const z_inst_pos = inst_loc.pos;
        if (!(alloc_pos < first_call_pos and first_call_pos < z_inst_pos)) {
            return spawnRefusal(SpawnSite, "parts-out-of-order", null);
        }
        // Splice point for the task prologue. The prologue reads the alloc and every user arg, so
        // it must follow the last of them. Sema emits an argument where its expression sits, and a
        // slice argument materializes (array_to_slice) only just before the call, hence after the
        // alloc: anchoring at the alloc alone puts those stores ahead of the instructions they
        // read, which breaks dominance and leaves air.value returning null for them. Arguments
        // defined in an enclosing body already dominate the prologue, so only same-body ones
        // constrain the position (an operand of the inner call is by construction defined in the
        // same body or an enclosing one).
        var task_init_pos = alloc_pos;
        for (user_arg_refs) |user_arg| {
            const user_arg_inst = user_arg.toIndexAllowNone() orelse continue; // comptime ref: no position
            const user_arg_loc = locateInstBody(sema, user_arg_inst) orelse return spawnRefusal(SpawnSite, "user-arg-not-located", null);
            if (!sameBody(user_arg_loc, inst_loc)) continue;
            if (user_arg_loc.pos > task_init_pos) task_init_pos = user_arg_loc.pos;
        }
        if (task_init_pos >= first_call_pos) return spawnRefusal(SpawnSite, "init-call-after-callee", null); // the prologue must stay ahead of the call
        // -- copies: the only allocations below, so every refusal above left nothing behind --
        var site = SpawnSite{
            .error_union_ty = z_inst_ty,
            .task_ty = task_ty,
            .frame_ty = frame_ty,
            .callee_result_ty = callee_result_ty,
            .state_union_ty = head.state_union_ty,
            .state_tag_ty = head.state_tag_ty,
            .alloc_ref = alloc_ref,
            .alloc_call_payload = alloc_call_payload,
            .ctx_ref = ctx_ref,
            .init_fn_ref = init_fn_ref,
            .inner_call_inst = inner_call_inst,
            .frame_start = frame_start,
            .frame_size = frame_size,
            .alloc_align = alloc_align,
            .spawn_inst_loc = inst_loc,
            .task_init_pos = task_init_pos,
            .first_call_pos = first_call_pos,
        };
        errdefer site.deinit(zcu.gpa);
        try site.init_args.appendSlice(zcu.gpa, init_args);
        try site.user_args.ensureTotalCapacity(zcu.gpa, @intCast(user_arg_refs.len));
        // The declared parameter slice is fetched here, after the last intern-pool growth above: it
        // points into the pool's extra array, so it must not be held across the calls in between.
        // The same read succeeded before the copies above; a miss now is still a failed read of the
        // callee, so it leaves through the failure channel like the earlier one. `.failure` returns
        // do not run `errdefer`, so the site has to be released here before the refusal is built.
        const callee_func = zcu.typeToFunc(callee_func_ty) orelse {
            site.deinit(zcu.gpa);
            return spawnRefusal(SpawnSite, "callee-func-type-unavailable", null);
        };
        const declared_params = callee_func.param_types.get(ip);
        for (user_arg_refs, declared_params[0..user_arg_refs.len]) |user_arg, param_ty| {
            site.user_args.appendAssumeCapacity(.{ .ref = user_arg, .param_ty = Type.fromInterned(param_ty) });
        }
        return .{ .ok = site };
    }
};

/// Resolve the frame type a spawn target published. The table is keyed by function instance only:
/// a frame depends on the instance's parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a
/// template-level answer could only hold the last instance that published and would be wrong for
/// every other one. `zfn_user_ret_types` and `zfn_task_types` keep their template key because their
/// answer is the same for every instance. A miss means the callee has not been
/// lowered yet, so it is analyzed through the normal path and the table is read again.
///
/// `ensureFuncBodyUpToDate`, never `analyzeFnBodyInner`: the latter only sets Sema's `is_analyzed`
/// flag and skips `analyzeFuncBody`'s trailing `queueJob(.codegen_func)`, so the callee never enters
/// codegen (the callee is declared internal with no definition, so libLLVM aborts on the module).
/// The full pipeline registers the frame through the normal body path and queues codegen, and returns
/// idempotently when the callee is already analyzed. A site whose callee is still being lowered
/// further up this thread's stack reads the frame the caller published before expanding, which is
/// what makes a spawn cycle lowerable; a miss after the ensure below therefore means either a ring
/// of call sites (only call sites can ask for a frame that is not published yet, since this site runs
/// after its own is) or a callee whose analysis failed -- both leave the compilation failing before
/// this site matters.
///
/// The wait is why the mutex protocol lives in one place: `ensureFuncBodyUpToDate` re-enters the
/// compilation and returns with the mutex released, so the two read windows are bracketed by explicit
/// unlock/lock while the `defer` covers the function's own reads on every exit path.
fn resolveChildFrameType(pt: Zcu.PerThread, callee: InternPool.Index) Zcu.SemaError!FailureOr(Type) {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| return .{ .ok = Type.fromInterned(frame_ty) };
    // Sema refuses a spawn target that is not a function value, and the call-site decoder guards the
    // same unpack; keeping the guard local means a future non-function callee is refused instead of
    // reading the wrong union field.
    const callee_key = ip.indexToKey(callee);
    if (callee_key != .func) return spawnRefusal(Type, "callee-not-a-function", null);
    zcu.comp.mutex.unlock();
    pt.ensureFuncBodyUpToDate(callee) catch {
        // The wait returns with the mutex free on every return path, so the function's own release still has
        // to find it held.
        zcu.comp.mutex.lock();
        return spawnRefusal(Type, "callee-body-unavailable", null);
    };
    // The wait returns with the mutex free (its own contract), so the tables are read again under the
    // lock.
    zcu.comp.mutex.lock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| return .{ .ok = Type.fromInterned(frame_ty) };
    return spawnRefusal(Type, "child-frame-not-registered", null);
}

/// Expand a single z_spawn: build the task head, the frame's parameters and the first drive
/// from what `SpawnSite.decode` read, then splice both chunks into the body that owns the
/// z instruction. `.ok` on success; `.failure` carries the refusing origin and cause (the caller
/// leaves the z instruction unexpanded, and unlowered z instructions preserve the baseline). The
/// split is by data boundary:
/// decode reads and copies, the emit half appends (so its reads re-fetch by index, and its
/// writes go by index).
fn expandSpawnOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // Decode is read-only; everything the emit half still needs was either copied by
    // `SpawnSite.decode` (the three argument lists) or is re-read by index, because every append
    // below may reallocate `air_extra`.
    var site = switch (try SpawnSite.decode(pt, sema, z_inst)) {
        .ok => |site| site,
        .failure => |failure| return .{ .failure = failure },
    };
    defer site.deinit(gpa);
    // -- emit time (appends; re-fetch reads, index writes) --
    var writer = AirWriter{ .sema = sema };
    var task_init_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_init_insts.deinit(gpa);
    var state_branch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer state_branch_insts.deinit(gpa);
    // The task head, the ctx field, the frame with its parameters, and the result slot. The alloc
    // is the Sema allocator try-unwrap join's ok-arm unwrap `[]u8`, so nothing here unpacks it; the
    // OOM error path stays in Sema's err arm.
    const head = try emitSpawnHead(&writer, pt, &site, &task_init_insts);
    const ctx_size = try emitSpawnCtx(&writer, pt, &site, head.task_inst, &task_init_insts);
    const frame = try emitSpawnFrame(&writer, pt, &site, head.task_inst, &task_init_insts);
    // Prologue coverage: the head fields, the frame's program counter and every parameter slot the
    // prologue filled are written here, before the first lowered zfn call, and nothing later adds
    // those writes.
    {
        // The ctx field counts as written when the context type declares `init`: the field is then
        // built by `emitSpawnCtx`'s call rather than by a store, and this guard reads stores. That
        // call is unconditional and appends to the same `task_init_insts` list the checks below read,
        // so the coverage of the other fields is not weakened -- only the way this one field gets
        // written is invisible to a store-shaped check. The premise lives in `emitSpawnCtx`: if the
        // call ever moves out of the prologue, or becomes conditional, this line silently starts
        // claiming a field nobody wrote, so that is the function to revisit alongside this one.
        if (ctx_size > 0 and site.init_fn_ref == .none) {
            assertSpawnHeadFieldsWritten(sema, task_init_insts.items, head.task_inst.toRef(), &.{TaskHeadLayout.ctx});
        }
        assertSpawnHeadFieldsWritten(sema, task_init_insts.items, head.task_inst.toRef(), &TaskHeadLayout.required_fields);
        assertFramePrologueSlotsWritten(sema, task_init_insts.items, frame.typed_ptr.toRef(), site.frame_ty, frame.param_slot_count, "spawn");
    }
    // The result operand goes after the coverage check, which reads the prologue as the head, the
    // ctx field and the frame leave it.
    const result_ref = try emitSpawnResultOperand(&writer, pt, &site, head.state_ptr_inst, &task_init_insts);
    // Backfill hidden slots (write by index; extra reallocation never affects indices).
    {
        const usize_ty = Type.fromInterned(.usize_type);
        const total_ref = Air.internedToRef((try pt.intValue(
            usize_ty,
            site.frame_start + site.frame_size,
        )).toIntern());
        const extra_items = sema.air_extra.items;
        extra_items[site.alloc_call_payload + 2] = @intFromEnum(total_ref);
        // The alignment the allocation must satisfy (see `SpawnSite.alloc_align`), backfilled into
        // the Sema placeholder like the total.
        const alloc_align_ref = Air.internedToRef((try pt.intValue(usize_ty, site.alloc_align)).toIntern());
        extra_items[site.alloc_call_payload + 3] = @intFromEnum(alloc_align_ref);
    }
    // The first drive is the erased entry call, not the carrier Sema left in the block flow: the
    // carrier only supplied the callee and the user arguments the frame stores above consumed. Its
    // body position is reused below, so the call still runs after every argument store and before
    // the state branch; the entry bitcast comes from the head, which keeps the call direct. The
    // argument list is the ABI's triple (task, child frame, result); `TaskHead.resolve` proves the
    // cardinality against the entry signature.
    const erased_call_inst = try writer.appendCall(head.entry_val_inst.toRef(), &.{
        head.task_inst.toRef(),
        frame.erased_ptr.toRef(),
        result_ref,
    });
    // First-call state branch, inserted after the erased first call; the drive result is read in place.
    // Sema native-if isomorphic: outer block + dual-arm br. Arms always end with br
    // (structural requirement: block arms must converge with a terminator, br carrying the block
    // result; writing the task value through `ret` is the counterexample).
    const drive_status_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_drive_status_ty == .none) return spawnRefusal(void, "drive-status-type-missing", null);
        break :blk Type.fromInterned(zcu.z_drive_status_ty);
    };
    const drive_yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded);
    const drive_status_ref: Air.Inst.Ref = erased_call_inst.toRef();
    const is_yielded_inst = try writer.appendCmpEq(drive_status_ref, drive_yielded_ref);
    try state_branch_insts.append(gpa, is_yielded_inst);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef(.void_type),
        .payload = 0,
    } } });
    try state_branch_insts.append(gpa, outer_block_inst);
    try emitTerminalSequence(sema, pt, &writer, site.state_tag_ty, .{
        .outer_block_inst = outer_block_inst,
        .is_yielded_inst = is_yielded_inst,
        .state_ptr_inst = head.state_ptr_inst,
        .task_ref = head.task_inst.toRef(),
        .ctx_ty = site.task_ty.fieldType(TaskHeadLayout.ctx, zcu),
        .checks_canceling = false,
    });
    // splice + z instruction eliminated in place (the carrier call is replaced by the erased first
    // drive; z_spawn -> wrap payload, which is the task value). The owning body must be re-fetched:
    // emit-time addExtra may reallocate extra, so decode-time borrowed slices dangle; reading one
    // after the append reads freed memory and writes garbage bodies. The recorded positions are
    // plain integers, immune to reallocation.
    // Block nesting: dual-point insertion inside the home body (main/block bodies/cond
    // arms uniformly through writeBodyAt).
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    // The locators above handed over both positions moments ago and nothing rewrites a body in
    // between, so a position no member matches means that contract broke. The two chunks fail
    // differently: a missing prologue leaves the task head uninitialized and the body reads
    // instructions that belong to no container (the verifier catches that one), while a missing
    // first-call branch loses the outcome of the callee's first drive and nothing refers to it any
    // more, so it would go quiet. Both are checked here so neither path can.
    var inserted_init = false;
    var inserted_branch = false;
    var owner_scan = bodyContaining(sema, site.spawn_inst_loc).cursor();
    while (owner_scan.next()) |inst| {
        const k = owner_scan.pos - 1;
        if (k == site.first_call_pos) {
            // The carrier call is not emitted: the erased first drive takes its position, and the
            // branch reads that call's result. The carrier's own argument table fed the frame
            // stores above; only its callee and user args were read from it.
            if (inst != site.inner_call_inst) {
                abortCompilation("spawn first-call position no longer holds its carrier", .{});
            }
            try new_body.append(gpa, erased_call_inst);
            try new_body.appendSlice(gpa, state_branch_insts.items);
            inserted_branch = true;
            continue;
        }
        try new_body.append(gpa, inst);
        if (k == site.task_init_pos) {
            try new_body.appendSlice(gpa, task_init_insts.items);
            inserted_init = true;
        }
    }
    if (!inserted_init) abortCompilation("spawn prologue position not in its body", .{});
    if (!inserted_branch) abortCompilation("spawn first-call branch position not in its body", .{});
    try writeBodyAt(sema, site.spawn_inst_loc, new_body.items);
    {
        const live_tags = sema.air_instructions.items(.tag);
        const live_datas = sema.air_instructions.items(.data);
        live_tags[@intFromEnum(z_inst)] = .wrap_errunion_payload;
        const spawn_eu_ty_ref = Air.internedToRef(site.error_union_ty.toIntern());
        live_datas[@intFromEnum(z_inst)] = .{ .ty_op = .{
            .ty = spawn_eu_ty_ref,
            .operand = head.task_inst.toRef(),
        } };
    }
    return .{ .ok = {} };
}

/// The task head the spawn expansion builds: the `*Task` every head field hangs off, and its state
/// field pointer, which the first-call branch and the result slot both read back, and the erased
/// entry bitcast stored in the head, which the first drive calls through directly.
const SpawnHead = struct {
    task_inst: Air.Inst.Index,
    state_ptr_inst: Air.Inst.Index,
    entry_val_inst: Air.Inst.Index,
};

/// Lay down one task head: the address the allocator returned, the fields that must hold before the
/// lowered zfn runs, and the allocation shape `Task.free` reads back.
///
/// Every field written here is read later by machinery this file does not own: the cancel flag, the
/// state tag (`.spawning`), the lowered zfn entry the driver calls through, and the two shape fields
/// -- the 16-bit alignment for the drive layer's offset derivation and the 32-bit size for `Task.free`,
/// whose allocator takes a length so a task that outlived its spawn scope can still hand its bytes
/// back. The ctx field is not here: it is built from a value or by a call, so it has a step of its
/// own (`emitSpawnCtx`).
fn emitSpawnHead(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!SpawnHead {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const sema = writer.sema;
    const u16_ty = Type.fromInterned(.u16_type);
    const u32_ty = Type.fromInterned(.u32_type);
    const u8_ty = Type.fromInterned(.u8_type);
    const bool_ty = Type.fromInterned(.bool_type);
    const u8_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u8_ty)).toIntern());
    const u16_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u16_ty)).toIntern());
    const u32_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const bool_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern());
    const state_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(site.state_union_ty)).toIntern());
    const task_ptr_ty_ref = Air.internedToRef(site.error_union_ty.errorUnionPayload(zcu).toIntern());
    const spawning_tag = try enumFieldRef(pt, site.state_tag_ty, TaskStateIndex.spawning);
    // The slice-head address: the `[]u8` the alloc join produced points at byte zero of the
    // allocation, which is where the head starts.
    const base_inst = try writer.appendSliceElemPtr(
        u8_ptr_ty_ref,
        site.alloc_ref,
        .zero_usize,
    );
    try out.append(gpa, base_inst);
    const task_inst = try writer.appendBitcast(task_ptr_ty_ref, base_inst.toRef());
    try out.append(gpa, task_inst);
    const cancel_ptr_inst = try writer.appendFieldPtr(bool_ptr_ty_ref, task_inst.toRef(), TaskHeadLayout.canceling);
    const cancel_store_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_false);
    try out.appendSlice(gpa, &.{ cancel_ptr_inst, cancel_store_inst });
    const state_ptr_inst = try writer.appendFieldPtr(state_ptr_ty_ref, task_inst.toRef(), TaskHeadLayout.state);
    const spawning_state_inst = try writer.appendSetUnionTag(state_ptr_inst.toRef(), spawning_tag);
    try out.appendSlice(gpa, &.{ state_ptr_inst, spawning_state_inst });
    // Drive entry: erase the lowered zfn address into the task head. The drive build (`@resume` and
    // `@cancel`) loads it and calls through it, so a driver needs no spawn chain in scope (a task's
    // data pointer does not name its zfn, and the same `@Task()` type is shared by every zfn of
    // the same signature). Type and field offset come from the task type itself, so the layout stays
    // defined in one place.
    const entry_ty = site.task_ty.fieldType(TaskHeadLayout.entry, zcu);
    const entry_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(entry_ty)).toIntern()),
        task_inst.toRef(),
        TaskHeadLayout.entry,
    );
    const entry_val_inst = try writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        dataOf(sema, site.inner_call_inst).pl_op.operand,
    );
    const entry_store_inst = try writer.appendStore(entry_ptr_inst.toRef(), entry_val_inst.toRef());
    try out.appendSlice(gpa, &.{ entry_ptr_inst, entry_val_inst, entry_store_inst });
    const alloc_align_u16_ref = Air.internedToRef((try pt.intValue(
        u16_ty,
        @as(u16, @intCast(site.alloc_align)),
    )).toIntern());
    const alloc_size_u32_ref = Air.internedToRef((try pt.intValue(
        u32_ty,
        @as(u32, @intCast(site.frame_start + site.frame_size)),
    )).toIntern());
    const alloc_align_ptr_inst = try writer.appendFieldPtr(
        u16_ptr_ty_ref,
        task_inst.toRef(),
        TaskHeadLayout.alloc_align,
    );
    const alloc_align_store_inst = try writer.appendStore(alloc_align_ptr_inst.toRef(), alloc_align_u16_ref);
    try out.appendSlice(gpa, &.{ alloc_align_ptr_inst, alloc_align_store_inst });
    const alloc_size_ptr_inst = try writer.appendFieldPtr(
        u32_ptr_ty_ref,
        task_inst.toRef(),
        TaskHeadLayout.alloc_size,
    );
    const alloc_size_store_inst = try writer.appendStore(alloc_size_ptr_inst.toRef(), alloc_size_u32_ref);
    try out.appendSlice(gpa, &.{ alloc_size_ptr_inst, alloc_size_store_inst });
    return .{ .task_inst = task_inst, .state_ptr_inst = state_ptr_inst, .entry_val_inst = entry_val_inst };
}

/// Build the head's ctx field, the one head field with two shapes: Sema's default value stored into
/// it, or the context type's `init` called on the field's own address -- the latter being the only
/// way a value can come to hold that address (a self-referential node points at itself). The call
/// runs here, after the allocation and before the first lowered zfn call, so the field is fully built
/// before `@spawn` hands the task out. A zero-sized ctx has an address but no bytes: the field
/// pointer and the `init` call are still emitted, while the default-value store is skipped because
/// there is nothing to write.
///
/// Returns the context's size, which decides both whether that store exists and whether the
/// prologue coverage check counts the field as written by one.
fn emitSpawnCtx(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    task: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!u64 {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ctx_ty = site.task_ty.fieldType(TaskHeadLayout.ctx, zcu);
    // The head's ctx field is filled from this type, either with Sema's default value or by calling
    // `init` -- whose signature Sema validated against this same type. Assert the identity instead
    // of trusting it, so a second context appearing in a compilation cannot be used silently.
    if (zcu.z_validated_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("spawn head built from a context type Sema never validated", .{});
    }
    const ctx_size = try abiSizeOrFail(pt, .spawn_ctx, ctx_ty);
    const ctx_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, ctx_ty)).toIntern()),
        task.toRef(),
        TaskHeadLayout.ctx,
    );
    try out.append(gpa, ctx_ptr_inst);
    if (site.init_fn_ref == .none) {
        if (ctx_size > 0) {
            const ctx_store_inst = try writer.appendStore(ctx_ptr_inst.toRef(), site.ctx_ref);
            try out.append(gpa, ctx_store_inst);
        }
    } else {
        var init_call_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer init_call_args.deinit(gpa);
        try init_call_args.appendSlice(gpa, &.{ctx_ptr_inst.toRef()});
        try init_call_args.appendSlice(gpa, site.init_args.items);
        const init_call_inst = try writer.appendCall(site.init_fn_ref, init_call_args.items);
        try out.append(gpa, init_call_inst);
    }
    return ctx_size;
}

/// The frame address in the two shapes the prologue needs: `*Frame` for the field pointers and
/// parameter stores, and a `*anyopaque`, which is the shape the lowered zfn's hidden frame parameter
/// holds and the one the erased first drive passes.
const SpawnFrame = struct {
    typed_ptr: Air.Inst.Index,
    erased_ptr: Air.Inst.Index,
    /// How many parameter slots the prologue wrote, so the coverage check is asked about exactly the
    /// slots this expansion filled instead of re-deriving them from the argument list.
    param_slot_count: usize,
};

/// Place the frame in the tail of the task allocation: its bytes, the program counter that makes the
/// first drive a resume at label 0, and every user argument.
///
/// The frame is trailing memory of the task allocation. The allocation carries the alignment of both
/// halves, but the frame starts at the task head's size, so a slot's address is only guaranteed
/// alignment when the frame's own alignment divides that offset -- which the decode arranged when it
/// padded the head up to the allocation alignment.
fn emitSpawnFrame(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    task: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!SpawnFrame {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const usize_ty = Type.fromInterned(.usize_type);
    // A pointer used for byte arithmetic must be [*]u8 (.many): ptr_add on *u8 (.one) emits a
    // dual-index GEP as if "pointing at an array" (illegal); on .many it emits a single index.
    // slice_elem_ptr results are still *u8 (upstream shape).
    const bytes_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type,
        .flags = .{ .size = .many },
    })).toIntern());
    const anyopaque_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern());
    // The frame start offset: the drive layer derives this same value from the stored alignment, so
    // both agree by computing the same function rather than by sharing a stored offset.
    const frame_start_ref = Air.internedToRef((try pt.intValue(usize_ty, site.frame_start)).toIntern());
    const child_pc_ty = site.frame_ty.fieldType(FrameLayout.pc, zcu);
    const child_pc_zero = Air.internedToRef((try pt.intValue(child_pc_ty, 0)).toIntern());
    const task_bytes_inst = try writer.appendBitcast(bytes_ptr_ty_ref, task.toRef());
    try out.append(gpa, task_bytes_inst);
    const frame_bytes_inst = try writer.appendPtrAdd(
        bytes_ptr_ty_ref,
        task_bytes_inst.toRef(),
        frame_start_ref,
    );
    try out.append(gpa, frame_bytes_inst);
    const frame_erased_ptr_inst = try writer.appendBitcast(anyopaque_ptr_ty_ref, frame_bytes_inst.toRef());
    try out.append(gpa, frame_erased_ptr_inst);
    const frame_typed_ptr_inst = try writer.appendBitcast(
        Air.internedToRef((try pt.singleMutPtrType(site.frame_ty)).toIntern()),
        frame_erased_ptr_inst.toRef(),
    );
    try out.append(gpa, frame_typed_ptr_inst);
    const pc_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, child_pc_ty)).toIntern()),
        frame_typed_ptr_inst.toRef(),
        FrameLayout.pc,
    );
    const pc_store_inst = try writer.appendStore(pc_ptr_inst.toRef(), child_pc_zero);
    try out.appendSlice(gpa, &.{ pc_ptr_inst, pc_store_inst });
    const param_slot_count = try appendUserParamStores(
        writer,
        pt,
        frame_typed_ptr_inst.toRef(),
        site.user_args.items,
        out,
        null,
    );
    return .{
        .typed_ptr = frame_typed_ptr_inst,
        .erased_ptr = frame_erased_ptr_inst,
        .param_slot_count = param_slot_count,
    };
}

/// Build the result operand the inner call is handed: the `state.done` payload for a result that
/// occupies bytes (`*UserRet` bitcast to `*anyopaque`, then wrapped optional, matching the hidden
/// parameter's type), or a typed null for a result with no runtime bits (`void` and every zero-width
/// type), which the callee never writes.
///
/// The null is typed rather than an untyped `.null_value`: an untyped null must not enter call
/// arguments directly (the LLVM lowerer's `.null` path explodes on it), while the normal path has
/// Sema coerce to a typed null at the call site.
fn emitSpawnResultOperand(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    state_ptr_inst: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!Air.Inst.Ref {
    const gpa = pt.zcu.gpa;
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern());
    if (!site.callee_result_ty.hasRuntimeBits(pt.zcu)) {
        return Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    }
    const result_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(site.callee_result_ty)).toIntern()),
        state_ptr_inst.toRef(),
        TaskStateIndex.done,
    );
    try out.append(gpa, result_ptr_inst);
    const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ty_ref, result_ptr_inst.toRef());
    try out.append(gpa, result_any_ptr);
    const wrapped_optional = try writer.appendWrapOptional(opt_anyopaque_ty_ref, result_any_ptr.toRef());
    try out.append(gpa, wrapped_optional);
    return wrapped_optional.toRef();
}

/// The tags one spawn expansion appends: the task-head stores, the frame material, the first drive
/// and the state branch that reads its outcome, all built by `expandSpawnOne` and `emitDriveSequence`
/// (including the void blocks and the empty-statement placeholder the terminal sequence uses).
/// `FrameSignature.assertMatches` requires every instruction appended after the capture to be one of these,
/// which is what proves the published frame still fits: the frame is not rebuilt (a caller already
/// sized a task from it), and each tag kept out -- `.alloc` (local slot), a value-carrying
/// `.block`/`.loop`/`.dbg_inline_block` (container slot), `.z_yield` (resume slot), `.loop_switch_br`
/// (operand slot), `.ret_ptr` (result location), `.z_call` (call-site table) -- would ask for storage
/// the frame does not have. Adding a tag here is therefore a promise that it feeds no frame input.
fn isSpawnExpansionInst(sema: *const Sema, inst: Air.Inst.Index) bool {
    return switch (tagOf(sema, inst)) {
        .struct_field_ptr, .store, .load, .bitcast, .intcast, .cmp_eq, .call, .wrap_optional, .set_union_tag, .get_union_tag, .ptr_add, .slice_elem_ptr, .add, .sub, .bit_or, .cond_br, .br, .unreach, .dbg_empty_stmt => true,
        // The expansion's own control-flow containers are void: a value-carrying one would take a
        // frame slot, which is exactly the class this check exists to keep out.
        .block => dataOf(sema, inst).ty_pl.ty.toType().toIntern() == .void_type,
        else => false,
    };
}

// ==== AirWriter and emission helpers ====

/// One case of a `switch_br` the pass lays down: the values that select it, the single-instruction
/// body that hands control to the case's label (the caller builds the jump first), and the source
/// prong's hint. The body is one instruction because every case here is a dispatch, not a body:
/// the case's real instructions live under the label the jump names.
const SwitchCasePlan = struct {
    items: []const Air.Inst.Ref,
    ranges: []const [2]Air.Inst.Ref,
    body: Air.Inst.Index,
    hint: std.builtin.BranchHint,
};

/// AIR append writer (hook points have no Block context; operate on sema arrays
/// directly).
const AirWriter = struct {
    sema: *Sema,

    fn appendInst(writer: *AirWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
        const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
        sema.air_instructions.appendAssumeCapacity(inst);
        return idx;
    }

    fn appendFieldPtr(
        writer: *AirWriter,
        ty: Air.Inst.Ref,
        base: Air.Inst.Ref,
        field: usize,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = ty,
            .payload = try writer.sema.addExtra(Air.StructField{
                .struct_operand = base,
                .field_index = @intCast(field),
            }),
        } } });
    }

    /// `ptr_add`: `ty` is the result pointer, `base` the pointer operand and `index` the element
    /// count. `Air.Bin` is the payload's pair. Byte arithmetic goes through a `.many` pointer:
    /// `.one` makes the backend emit the dual-index GEP it reserves for arrays, so the caller
    /// passes the type it computed rather than this helper widening one.
    fn appendPtrAdd(
        writer: *AirWriter,
        ty: Air.Inst.Ref,
        base: Air.Inst.Ref,
        index: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
            .ty = ty,
            .payload = try writer.sema.addExtra(Air.Bin{ .lhs = base, .rhs = index }),
        } } });
    }

    /// `slice_elem_ptr`: `ty` is the element pointer, `base` the slice operand itself (the tag
    /// reads its `.ptr`) and `index` the element index. `Air.Bin` is the payload's pair.
    fn appendSliceElemPtr(
        writer: *AirWriter,
        ty: Air.Inst.Ref,
        base: Air.Inst.Ref,
        index: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .slice_elem_ptr, .data = .{ .ty_pl = .{
            .ty = ty,
            .payload = try writer.sema.addExtra(Air.Bin{ .lhs = base, .rhs = index }),
        } } });
    }

    /// Write a value through a pointer the pass built. A store always writes bytes: the frontend
    /// never emits one whose pointee has a single possible value (`Sema.storePtr2` drops those), so
    /// a zero-width pointee here means the pass skipped one of its own guards. Its LLVM lowering is
    /// `intType(0)` for the integer-shaped zero-width types, and even where a store would be legal
    /// (an empty struct) the matching read is not, so this fails where the offending site is on the
    /// stack instead of inside the backend.
    fn appendStore(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const zcu = writer.sema.pt.zcu;
        const pointee = airViewOf(writer.sema).typeOf(lhs, &zcu.intern_pool).childType(zcu);
        if (!pointee.hasRuntimeBits(zcu)) {
            abortCompilation("z lowering pass built a store through a zero-width pointee", .{});
        }
        return writer.appendInst(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    /// A call to an already-typed function value. The pass only assembles here: Sema resolved
    /// the callee and coerced every argument before the payload reached the emitter, so this
    /// deliberately re-derives nothing (an `init` hook on the task's ctx is the first
    /// caller). `Air.Call` keeps the count in extra with the arguments trailing it, matching
    /// what `Air` decodes.
    fn appendCall(
        writer: *AirWriter,
        callee: Air.Inst.Ref,
        args: []const Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const call_payload = try sema.addExtra(Air.Call{ .args_len = @intCast(args.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, args.len);
        for (args) |arg| sema.air_extra.appendAssumeCapacity(@intFromEnum(arg));
        return writer.appendInst(.{ .tag = .call, .data = .{ .pl_op = .{
            .operand = callee,
            .payload = call_payload,
        } } });
    }

    fn appendBitcast(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = ty,
            .operand = operand,
        } } });
    }

    fn appendLoad(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = ty,
            .operand = operand,
        } } });
    }

    /// A stack slot. `.alloc` carries the pointer type in the bare `ty` field (`Air.zig`), and the
    /// backend takes the alignment from that type, so this matches what Sema emits for an allocation.
    fn appendAlloc(writer: *AirWriter, ptr_ty: Type) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .alloc, .data = .{ .ty = ptr_ty } });
    }

    fn appendRet(writer: *AirWriter, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .ret, .data = .{ .un_op = operand } });
    }

    fn appendBr(writer: *AirWriter, block: Air.Inst.Index, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .br, .data = .{ .br = .{
            .block_inst = block,
            .operand = operand,
        } } });
    }

    fn appendCmpEq(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendBoolOr(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .bool_or, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendSub(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendOr(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .bit_or, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendAdd(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .add, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendSetUnionTag(
        writer: *AirWriter,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
            .lhs = lhs,
            .rhs = rhs,
        } } });
    }

    fn appendWrapOptional(
        writer: *AirWriter,
        ty: Air.Inst.Ref,
        operand: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = ty,
            .operand = operand,
        } } });
    }

    fn appendIntcast(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .intcast, .data = .{ .ty_op = .{
            .ty = ty,
            .operand = operand,
        } } });
    }

    fn appendOptionalPayload(
        writer: *AirWriter,
        ty: Air.Inst.Ref,
        operand: Air.Inst.Ref,
    ) Zcu.SemaError!Air.Inst.Index {
        return writer.appendInst(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = ty,
            .operand = operand,
        } } });
    }

    // z-dialect: z_label pure labeling (void result; id carried by the ZLabel payload).
    fn appendZLabel(writer: *AirWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZLabel{ .id = id });
        return writer.appendInst(.{ .tag = .z_label, .data = .{ .ty_pl = .{
            .ty = .void_type,
            .payload = payload,
        } } });
    }

    /// The extra items of a switch case header, in field order. The struct has no guaranteed
    /// in-memory layout, so the fields are widened one at a time instead of reinterpreted.
    fn caseHeaderWords(case: Air.SwitchBr.Case) [@typeInfo(Air.SwitchBr.Case).@"struct".fields.len]u32 {
        const fields = @typeInfo(Air.SwitchBr.Case).@"struct".fields;
        var items: [fields.len]u32 = undefined;
        inline for (fields, 0..) |field, index| items[index] = @field(case, field.name);
        return items;
    }

    /// Pack one prong hint into the ten-per-word bags `Air.SwitchBr.getHint` reads: three bits per
    /// prong, first prong in the low bits.
    fn setSwitchHint(words: []u32, index: usize, hint: std.builtin.BranchHint) void {
        const shift: u5 = @intCast(Air.SwitchBr.hint_bits * (index % Air.SwitchBr.hints_per_bag));
        words[index / Air.SwitchBr.hints_per_bag] |= @as(u32, @intCast(@intFromEnum(hint))) << shift;
    }

    // z-dialect only: append an upstream `switch_br` whose case bodies are one jump each. A user
    // `switch_br` reaches codegen with the source's items, ranges and hints, the same dispatch a
    // plain function has;
    // the entry dispatch hands in dense pc constants, a `z_br` per continuation and no hints. The
    // caller builds every body before this call: emitting one appends to `air_extra`, and a growing
    // append inside the stretch below would land in the middle of this switch's cases (reserve
    // once, then write with `Assume` calls only). Nothing here takes a block address or an indirect
    // branch, which is what keeps a lowered zfn inlinable: LLVM counts both as never-inline
    // patterns. Invariant: every statically-known target takes z_br / z_cond_br; the switch is the
    // only dynamic form.
    fn appendSwitchBr(
        writer: *AirWriter,
        operand: Air.Inst.Ref,
        cases: []const SwitchCasePlan,
        else_body: Air.Inst.Index,
        else_hint: std.builtin.BranchHint,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const case_header_len = caseHeaderWords(.{ .items_len = 0, .ranges_len = 0, .body_len = 0 }).len;
        const hint_bags: usize = Air.SwitchBr.hintBagCount(@intCast(cases.len));
        var payload_words = @typeInfo(Air.SwitchBr).@"struct".fields.len + hint_bags + 1;
        for (cases) |case| {
            payload_words += case_header_len + case.items.len + case.ranges.len * 2 + 1;
        }
        const first_word = sema.air_extra.items.len;
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
        const payload = sema.addExtraAssumeCapacity(Air.SwitchBr{
            .cases_len = @intCast(cases.len),
            .else_body_len = 1,
        });
        sema.air_extra.appendNTimesAssumeCapacity(0, hint_bags);
        const hint_words = sema.air_extra.items[sema.air_extra.items.len - hint_bags ..];
        for (cases, 0..) |case, index| setSwitchHint(hint_words, index, case.hint);
        setSwitchHint(hint_words, cases.len, else_hint);
        for (cases) |case| {
            sema.air_extra.appendSliceAssumeCapacity(&caseHeaderWords(.{
                .items_len = @intCast(case.items.len),
                .ranges_len = @intCast(case.ranges.len),
                .body_len = 1,
            }));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.ranges));
            sema.air_extra.appendAssumeCapacity(@intFromEnum(case.body));
        }
        sema.air_extra.appendAssumeCapacity(@intFromEnum(else_body));
        // A payload is read back as consecutive words, so a gap in the middle of one is worse than
        // a wrong value: it silently hands the reader whatever the other writer parked there. The
        // existing nets check capacity and trailing bounds, neither of which sees a gap, so the
        // stretch is measured here instead.
        alwaysAssert(sema.air_extra.items.len == first_word + payload_words, "switch payload got a gap", .{});
        return writer.appendInst(.{ .tag = .switch_br, .data = .{ .pl_op = .{
            .operand = operand,
            .payload = payload,
        } } });
    }

    // z-dialect: append z_br (static direct jump; void result; id carried by the ZBr
    // payload).
    fn appendZBr(writer: *AirWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZBr{ .id = id });
        return writer.appendInst(.{ .tag = .z_br, .data = .{ .ty_pl = .{
            .ty = .void_type,
            .payload = payload,
        } } });
    }

    // z-dialect: append z_cond_br (static conditional direct jump; operand = cond;
    // targets and prong hints carried by the ZCondBr payload). A jump that rewrites a source
    // branch passes that branch's hints; a synthesized edit states its own.
    fn appendZCondBr(
        writer: *AirWriter,
        cond: Air.Inst.Ref,
        then_label: u32,
        else_label: u32,
        hints: Air.ZCondBr.BranchHints,
    ) Zcu.SemaError!Air.Inst.Index {
        const payload = try writer.sema.addExtra(Air.ZCondBr{
            .then_label = then_label,
            .else_label = else_label,
            .branch_hints = hints,
        });
        return writer.appendInst(.{ .tag = .z_cond_br, .data = .{ .pl_op = .{
            .operand = cond,
            .payload = payload,
        } } });
    }

    /// Append cond_br (branch bodies need exclusive extra; re-entry arms always end
    /// with br to converge, a structural requirement).
    fn appendCondBr(
        writer: *AirWriter,
        cond: Air.Inst.Ref,
        then_body: []const Air.Inst.Index,
        else_body: []const Air.Inst.Index,
    ) Zcu.SemaError!Air.Inst.Index {
        const sema = writer.sema;
        const payload = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_body.len),
            .else_body_len = @intCast(else_body.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, then_body.len + else_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_body));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
        return writer.appendInst(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cond,
            .payload = payload,
        } } });
    }

    fn setMainBody(writer: *AirWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
        const sema = writer.sema;
        const payload = try appendBodyWords(sema, body);
        sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)] = payload;
    }
};

// ==== Plan layer: tag sets, plans and analyses ====

// The one lowering path for a zfn body: build a plan from the body tree, then lay the bodies down.
// Building a plan appends nothing to the AIR, so a failure rolls the body back untouched -- and
// then fails the compilation, naming the failure: there is no second path to hand the shape to.
// The backend's `failZUnlowered` arm is a backstop that a failed body never reaches.

/// The two halves the flat path puts in a try's place: a flag that says whether the operand
/// holds an error, and the payload read the value consumers follow. The try instruction itself
/// stays untouched so the body tree can still find the error path it owns.
const LoweredTry = struct {
    flag: Air.Inst.Index,
    payload: Air.Inst.Index,
};

/// Label assignment over the flat body tree. A plan is pure data: one entry label per body
/// (body 0 sits at the pc base, label 0), one join label per container (the position right
/// after the container in its parent body), and one continuation label per suspend point. The
/// continuation labels are the dispatch targets the pc already addresses, so they never move
/// once issued; body and join labels are internal static branch targets.
const FlatPlan = struct {
    body_label: std.ArrayListUnmanaged(u32) = .empty,
    cont_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Suspend points (`z_yield` and `z_call`) in the deterministic scan order `buildFlatPlan` uses: body
    /// 0's whole member list, then each tabled body's members in id order. That is not emission
    /// order -- a member following a container is laid down after that container's body yet is
    /// scanned before it -- and nothing here needs it to be: the ordinal is a dense name, and the pc
    /// store and the dispatch case are both derived from this one list, so the pair agrees
    /// whichever order the list is in. Emission order lives in `EmissionOrder`.
    suspend_points: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Zero-based position of a suspend point inside `suspend_points`. The pc records one more than this,
    /// because the entry dispatch lists the entry label first and every continuation after it in
    /// suspend-point order: a resume stores `suspend_ordinal + 1`, the case index whose target is the continuation.
    /// A dense index rather than an address, so resuming needs neither a label address nor an
    /// indirect branch.
    suspend_ordinal: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Frame slot type of the program counter, wide enough for the largest ordinal. A dense index
    /// only needs the width its values ask for, so the pc of a function with few enough suspend points
    /// fits in a byte where a byte offset would have taken four.
    pc_ty: Type = Type.fromInterned(.u32_type),
    /// Join label of every container instruction. A `br` targeting the container lands here
    /// (break), and a then/else or case body falls through here.
    after_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Body id of a `loop`'s body, the target a `repeat` jumps back to (continue).
    loop_body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// The stand-ins a lowered try was given, keyed by the try instruction.
    lowered_try_of: std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry) = .empty,
    /// One past the highest label issued; labels are dense over [0, label_count).
    label_count: u32 = 1,
    /// Per-instruction flag: the payload names a reference the operand walk does not report, so that
    /// instruction's operand list is short and a verification built on the walk cannot be trusted.
    /// Filled by `scanMissedRefs`, consulted by the assert/check families.
    ///
    /// The flags cover the AIR as it stood when the plan was audited, and nothing after it: the site
    /// syntheses and the whole emission append past the end of this slice, so a consumer's
    /// `inst_idx < missed_refs.len` half is that exemption, not a bounds check. It is sound by
    /// construction rather than by accident -- those instructions are built by `AirWriter`, which
    /// lays down each tag's canonical payload -- so a miss there could only be a writer bug, the one
    /// class of miss this tripwire cannot cover.
    missed_refs: []bool = &.{},

    fn deinit(self: *FlatPlan, gpa: std.mem.Allocator) void {
        if (self.missed_refs.len != 0) gpa.free(self.missed_refs);
        self.body_label.deinit(gpa);
        self.cont_label.deinit(gpa);
        self.suspend_points.deinit(gpa);
        self.suspend_ordinal.deinit(gpa);
        self.after_label.deinit(gpa);
        self.loop_body_of.deinit(gpa);
        self.lowered_try_of.deinit(gpa);
    }
};

/// Tag sets of the flat emitter's body layout. Each set is written once, here, and the pass asks
/// its question through a named predicate, so a tag that belongs to two sets -- or a set that
/// quietly loses a member -- is decided in one place instead of drifting apart at the call sites.
/// The comptime audit below turns both mistakes into build errors, and a tag `Air.Inst.Tag` gains
/// on an upstream merge stops the build until it is placed in the set it belongs to.
const TagSets = struct {
    const count: usize = 221;

    /// Tags that own a child body and a join position.
    const container = [_]Air.Inst.Tag{
        .block,     .loop,           .cond_br,          .@"try", .try_cold, .try_ptr, .try_ptr_cold,
        .switch_br, .loop_switch_br, .dbg_inline_block,
    };

    /// Tags the flat emitter does not keep in a register, besides the containers. Each group below
    /// answers with its own mechanism; a tag that turns up in none of them is a decision nobody made.
    const non_register = [_]Air.Inst.Tag{
        // Framed storage: the value always lives in a slot, because the pass rewrote every use to
        // point at it.
        .alloc,
        .ret_ptr,
        .inferred_alloc,
        .inferred_alloc_comptime,
        // A parameter definition: the prologue stores the argument where its uses read it.
        .arg,
        // No-code decorations: no instruction is laid down (see `emits_nothing`), except the two
        // whose record is kept for the debugger (see `kept_void`).
        .dbg_stmt,
        .dbg_empty_stmt,
        .dbg_var_val,
        .dbg_var_ptr,
        .dbg_arg_inline,
        // z instructions: expanded by the pass or refused by name; `z_yield` is the one that survives into the
        // body, which is why it is laid down rather than expanded.
        .z_yield,
        .z_call,
        .z_spawn,
        .z_resume,
        .z_cancel,
        .z_task,
        // Terminators and the loop edge: no consumer, so nothing is worth keeping.
        .br,
        .ret,
        .ret_safe,
        .ret_load,
        .repeat,
        .unreach,
        .trap,
    };

    /// Tags the body walk emits no instruction for: the record names a value the flattening takes
    /// away, and an inlined call's parameter record belongs to a scope the flat walk never enters.
    /// `arg` and `ret_ptr` are skipped by their own arms, each for its own reason.
    const emits_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline };

    /// Tags whose operand the emitter never reads, because it lays down no instruction for them.
    /// `dbg_arg_inline` stays out on purpose: the walk does read the value it names, and keeping that
    /// read counted is the conservative side of the delivery rules.
    const reads_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr };

    /// Tags whose record is laid down although it defines no value: a line, a column, nothing else.
    /// This is not the whole of "laid down without a value" -- `z_yield`, the terminators and `repeat`
    /// define nothing either -- but it is the group whose `emitBody` arm asserts membership here, so
    /// the set names that group rather than classifying every value-less tag.
    const kept_void = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };
};

fn tagIn(comptime set: []const Air.Inst.Tag, tag: Air.Inst.Tag) bool {
    inline for (set) |member| {
        if (tag == member) return true;
    }
    return false;
}

/// Fail the build when a set repeats a tag or when a `subset` member is missing from `superset`.
/// Both are claims about the sets above, so a wrong edit fails at comptime naming the tag.
fn assertTagSubset(comptime subset: []const Air.Inst.Tag, comptime superset: []const Air.Inst.Tag) void {
    inline for (subset, 0..) |member, index| {
        inline for (subset, 0..) |earlier, earlier_index| {
            if (earlier_index < index and member == earlier) {
                @compileError("tag set repeats " ++ @tagName(member));
            }
        }
        var found = false;
        inline for (superset) |candidate| {
            if (member == candidate) found = true;
        }
        if (!found) @compileError("tag set is missing " ++ @tagName(member));
    }
}

/// Fail the build when a tag is named by both sets: the two questions want one answer each.
fn assertTagSetsDisjoint(comptime left: []const Air.Inst.Tag, comptime right: []const Air.Inst.Tag) void {
    inline for (left) |member| {
        inline for (right) |candidate| {
            if (member == candidate) @compileError("tag sets overlap on " ++ @tagName(member));
        }
    }
}

comptime {
    // The sets answer different questions, so their relationships are the claim: containers are
    // never also a laid-down value, and everything with no code in it is outside the register
    // values by construction.
    assertTagSetsDisjoint(&TagSets.container, &TagSets.non_register);
    assertTagSubset(&TagSets.reads_nothing, &TagSets.emits_nothing);
    assertTagSubset(&TagSets.emits_nothing, &TagSets.non_register);
    assertTagSubset(&TagSets.kept_void, &TagSets.non_register);
    // A record the walk lays down and a record it emits nothing for cannot be the same tag: the
    // first claims the body holds it, the second claims nothing of it reaches the body.
    assertTagSetsDisjoint(&TagSets.kept_void, &TagSets.emits_nothing);
    // The two debug-record arms in `emitBody` restate these memberships. Checking them here rather
    // than in the arm is the difference between a build failure and nothing at all: the arm would be
    // comparing a comptime constant against tags it already names, and a ReleaseFast compiler drops
    // the assertion.
    for ([_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline }) |tag| {
        if (!emitsNothing(tag)) {
            @compileError(@tagName(tag) ++ " must stay in TagSets.emits_nothing: the emission drops it");
        }
    }
    for ([_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt }) |tag| {
        if (!tagIn(&TagSets.kept_void, tag)) {
            @compileError(@tagName(tag) ++ " must stay in TagSets.kept_void: the emission lays it down");
        }
    }
    // `dbg_arg_inline` emits nothing, yet its operand is still read, so it must stay out of the
    // no-read set. Folding it in would silently stop a read the delivery rules count on.
    if (tagIn(&TagSets.reads_nothing, .dbg_arg_inline)) {
        @compileError("TagSets.reads_nothing must not hold dbg_arg_inline: the walk reads the value it names");
    }
    if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != TagSets.count) {
        @compileError(std.fmt.comptimePrint(
            "Air.Inst.Tag now holds {d} tags, {d} when the tag sets were written; place the new tag",
            .{ @typeInfo(Air.Inst.Tag).@"enum".fields.len, TagSets.count },
        ));
    }
}

/// True for the tags that own a child body and a join position. Mirrors BodyTree's walk
/// registration, so a container the body tree tabled always gets a join label.
fn isContainerTag(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.container, tag);
}

/// True for a tag that can be the definition side of a cross-suspend value: everything outside the
/// two sets above.
///
/// The test is a subtraction because most of the enum produces a value, and `TagSets.count` fails the
/// build when upstream adds a tag, so a new one cannot fall into this answer unnoticed. Side-effect
/// tags that define nothing (`store`, the memory and atomic stores, `prefetch`) are in this class
/// too. Nothing names their result, so the user index answers "no use" and no slot is planned; if
/// one ever did, the emitted-body walk would refuse the body rather than let a read cross a suspend point
/// without a definition. They are not listed above because a set there earns its place by making a
/// decision explicit.
fn isRegisterValue(tag: Air.Inst.Tag) bool {
    if (isContainerTag(tag)) return false;
    return !tagIn(&TagSets.non_register, tag);
}

/// True for the tags the body walk lays no instruction down for: the flattening erases the record, so
/// nothing about it reaches the emitted body. The slot and load sites ask this one -- a dropped record
/// consumes no slot and no load. `dbg_arg_inline` is a member here but not in `readsNothing`; the two
/// questions differ, and that function's note says how.
fn emitsNothing(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.emits_nothing, tag);
}

/// True for the tags the emitter never reads the operand of, although the walk still indexes the record
/// as a user of the value it names. The call-result delivery policy asks this (`collectCallResults`):
/// it decides whether another consumer competes with a direct delivery, and counting a dropped record
/// as a competitor is the conservative answer there. The slot and load sites ask `emitsNothing`
/// instead, because a record the emitter drops consumes neither.
fn readsNothing(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.reads_nothing, tag);
}

/// Cross-suspend spill plan: which register values ride a frame slot. The criterion is data
/// flow, not shape: a definition a suspension stands between and one of its reads would be read
/// through a resume edge that no pre-suspension definition dominates, so it parks itself in its
/// slot where it is defined and reloads at every use. A scalar and an aggregate take the same
/// path.
const SpillPlan = struct {
    defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Register-value definitions with runtime bits, i.e. the ones that could ever need a slot: the
    /// denominator of the `register-value-placement` event. Not the slot count -- `slot_of.count()`
    /// is that, and a definition whose reads all stay in its own segment needs no slot at all.
    total_count: u32 = 0,
    /// The byte size of those definitions' types. The `direct` placement's bytes are this minus the
    /// frame half, which the layout records: the two sides are measured independently, so the
    /// subtraction is a reading rather than a restatement.
    total_bytes: u64 = 0,
    ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty,
    slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

    fn deinit(self: *SpillPlan, gpa: std.mem.Allocator) void {
        self.defs.deinit(gpa);
        self.ty_of.deinit(gpa);
        self.slot_of.deinit(gpa);
    }
};

/// Node id that names no instruction: control leaves the function here (a return, a trap), or a
/// body has no member to enter. Carried as a value rather than an optional so the control-flow graph
/// can store one id per node without a second representation of "absent".
const no_node = std.math.maxInt(u32);

/// The emitted body's emission order, and the tables keyed by it. Once the structured control flow
/// is flattened, the order in which the emitter lays its members down is the only order in which a
/// definition dominates its uses: a container's child bodies come before the member that follows it.
/// The cross-suspend analysis needs that order before the frame exists, so the order is recorded
/// separately from the emitter and the recording must descend into exactly the tags the emitter
/// descends into.
///
/// A node id is an index into `order`, so it is also the instruction's emission position. Every
/// table here is a function of that one order: the membership chain the graph walks, the suspend
/// points it numbers, the position test that answers "laid down", and the two reverse indexes
/// (readers of a definition, branches that target a container). They live together because each is
/// meaningless without the order and each consumer already holds the order; `users` is filled later
/// by `buildUsersIndex`, but it is keyed by this order, not by a plan built on top of it.
///
/// A tag that owns a body or changes control flow must be recorded here and in the emitter's
/// matching arm in the same change: `first_of`, `next_in_body` and `body_of_node` are what the graph
/// reads, and a tag the recording does not reach is a path no later fallback can recover. A new
/// suspend point is recorded in `order` and `suspend_points` here and given its continuation by the
/// plan; the graph numbers it from those two tables. The container and operand-walk gates compare
/// the descents; they do not infer it from this comment.
const EmissionOrder = struct {
    sema: *const Sema,
    body_tree: *const BodyTree,
    gpa: std.mem.Allocator,
    /// What a lowered try put in its place, so the order records the pair rather than the try.
    lowered_try_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry),
    order: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Suspend-point instructions in emission order. The graph numbers its suspend nodes by this
    /// list, which is what lets a definition's own suspension be excluded from its own question.
    suspend_points: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Position in `order`, the emission order, and the answer to "the recording laid this
    /// instruction down". A body's members keep their relative order here even though a container's
    /// child bodies are laid down between them, so two members of one body compare by position, and
    /// "runs at or before" is a position test. The table is dense over the instruction range as it
    /// stood when the recording began, so an instruction appended later (the emitter's own loads and
    /// stores) answers absence -- which is what makes it the laid-down test too.
    pos_of: InstTable = .{},
    /// Reverse edges over this order: which instructions read a given definition. Every consumer of
    /// "does this value need a slot, and where does its read go" asks this one index (the spill
    /// analysis and all three delivery placements), so it belongs to the order that fixes every
    /// placement rather than to any one plan built on top of it.
    users: UsersIndex = .{},
    /// Reverse of `br.block_inst` over the recorded order: which branches target each container. The
    /// operand index stops at `Ref` fields, so a branch that writes a container's slot by naming it
    /// as its target has no edge there; `valueContainerReadsStayInSegment` needs those deliveries.
    branches_of: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    /// First member of each body as a node id (an index into `order`), and the link from an
    /// instruction to the next member of its own body. The control-flow graph reads these instead of
    /// `order[i + 1]`, because a container's child bodies are laid down between the container and the
    /// member that follows it: the next element of `order` may be a child body's first instruction.
    first_of: std.ArrayListUnmanaged(u32) = .empty,
    next_in_body: InstTable = .{},
    /// The body each node was recorded under. The lowered-try stand-ins are laid down inside a body
    /// but are not its members, so `body_tree.body_of` answers nothing for them and the graph needs
    /// its own record.
    body_of_node: std.ArrayListUnmanaged(u32) = .empty,
    /// Whether `recordBody` already recorded a body. The cleanup walk starts from the first cleanup body and
    /// covers everything after it, which includes the bodies its recursive walk already entered, so
    /// without this guard one body's members are recorded once per covering walk.
    recorded_bodies: std.ArrayListUnmanaged(bool) = .empty,

    fn deinit(self: *EmissionOrder) void {
        self.order.deinit(self.gpa);
        self.suspend_points.deinit(self.gpa);
        self.pos_of.deinit(self.gpa);
        self.users.deinit(self.gpa);
        var br_it = self.branches_of.valueIterator();
        while (br_it.next()) |list| list.deinit(self.gpa);
        self.branches_of.deinit(self.gpa);
        self.first_of.deinit(self.gpa);
        self.next_in_body.deinit(self.gpa);
        self.body_of_node.deinit(self.gpa);
        self.recorded_bodies.deinit(self.gpa);
    }

    fn record(self: *EmissionOrder, inst: Air.Inst.Index) Zcu.SemaError!void {
        self.pos_of.set(inst, @intCast(self.order.items.len));
        try self.order.append(self.gpa, inst);
        if (tagOf(self.sema, inst) == .br) {
            const target = dataOf(self.sema, inst).br.block_inst;
            if (isContainerTag(tagOf(self.sema, target))) {
                const entry = try self.branches_of.getOrPut(self.gpa, target);
                if (!entry.found_existing) entry.value_ptr.* = .empty;
                try entry.value_ptr.append(self.gpa, inst);
            }
        }
    }

    /// Record one laid-down instruction and chain it behind the one recorded before it in the same
    /// body. `previous` lives in the body's own walk frame, so the chain crosses the recursion: the
    /// member after a container links to the container, not to the child body's last instruction.
    fn recordMember(
        self: *EmissionOrder,
        body_id: u32,
        inst: Air.Inst.Index,
        previous: *?Air.Inst.Index,
    ) Zcu.SemaError!void {
        const node: u32 = @intCast(self.order.items.len);
        try self.record(inst);
        if (previous.*) |before| self.next_in_body.set(before, node);
        alwaysAssert(body_id < self.first_of.items.len, "the emission order recorded into an unknown body", .{});
        if (self.first_of.items[body_id] == no_node) self.first_of.items[body_id] = node;
        try self.body_of_node.append(self.gpa, body_id);
        previous.* = inst;
    }

    /// Record one body's members in emission order, descending into the children the emitter descends
    /// into. `recorded_bodies` memoizes the descent: the cleanup walk covers bodies an earlier walk
    /// already entered, and the guard is what keeps one body's members from being recorded twice.
    /// False when the body tree cannot name this body's members or one of its child bodies; the
    /// caller reports either as a decode failure.
    fn recordBody(self: *EmissionOrder, body_id: u32) Zcu.SemaError!bool {
        if (self.recorded_bodies.items[body_id]) return true;
        self.recorded_bodies.items[body_id] = true;
        const members = bodyRefById(self.sema, self.body_tree, body_id) orelse return false;
        // The member chain of this body, carried across the recursion so a container's successor is
        // the member that follows it rather than the first instruction of the body it owns.
        var previous: ?Air.Inst.Index = null;
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(self.sema, inst)) {
                .z_yield => {
                    try self.recordMember(body_id, inst, &previous);
                    try self.suspend_points.append(self.gpa, inst);
                },
                .z_call => {
                    try self.recordMember(body_id, inst, &previous);
                    try self.suspend_points.append(self.gpa, inst);
                },
                .block => {
                    try self.recordMember(body_id, inst, &previous);
                    const child = self.body_tree.childBodyId(inst, .block_body, .none) orelse return false;
                    if (!try self.recordBody(child)) return false;
                },
                .dbg_inline_block => {
                    // An inlined call is a block whose body carries the inline debug scope: lay
                    // the body down here and let it hand control back through the same join.
                    try self.recordMember(body_id, inst, &previous);
                    const child = self.body_tree.childBodyId(inst, .inline_body, .none) orelse return false;
                    if (!try self.recordBody(child)) return false;
                },
                .loop => {
                    try self.recordMember(body_id, inst, &previous);
                    const child = self.body_tree.childBodyId(inst, .loop_body, .none) orelse return false;
                    if (!try self.recordBody(child)) return false;
                },
                .cond_br => {
                    try self.recordMember(body_id, inst, &previous);
                    const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse return false;
                    const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse return false;
                    if (!try self.recordBody(then_id)) return false;
                    if (!try self.recordBody(else_id)) return false;
                },
                .switch_br, .loop_switch_br => {
                    try self.recordMember(body_id, inst, &previous);
                    // Name the view: it copies the extra table's pointer and length, so the window it
                    // is good for ends at the next append (the trap `writeSwitchBody` documents).
                    // Recording appends nothing: it writes into this order's own lists, so the case
                    // slices stay borrowed from a store that does not move.
                    const view = airViewOf(self.sema);
                    const unwrapped = view.unwrapSwitch(inst);
                    var case_iter = unwrapped.iterateCases();
                    while (case_iter.next()) |switch_case| {
                        const case_body = self.body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse return false;
                        if (!try self.recordBody(case_body)) return false;
                    }
                    const else_body = self.body_tree.childBodyId(inst, .switch_else_body, .none) orelse return false;
                    if (!try self.recordBody(else_body)) return false;
                },
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                    // The instruction was taken apart, so what gets recorded is the pair that stands
                    // in its place; the error path is a body like any other and the
                    // suspend points inside it are recorded in emission order like any other.
                    const lowered = self.lowered_try_of.get(inst) orelse return false;
                    try self.recordMember(body_id, lowered.flag, &previous);
                    try self.recordMember(body_id, lowered.payload, &previous);
                    const child = self.body_tree.childBodyId(inst, .try_body, .none) orelse return false;
                    if (!try self.recordBody(child)) return false;
                },
                else => {
                    if (isContainerTag(tagOf(self.sema, inst))) return false;
                    try self.recordMember(body_id, inst, &previous);
                },
            }
        }
        return true;
    }
};

/// The placement paths that report a `live-across-suspend` record, one member each. The kind is a
/// closed set because the event's shape is a contract the `live-across-suspend-reach` gate reads: a
/// producer that invented a name would print a line the gate counts under no key, and the count it
/// was meant to contribute would vanish from a total that still looked complete.
///
/// The member answers "which path kept this value alive", not "what storage did it get": `local` is
/// an address the promotion decision followed, `z_inst` a call result, `container` a value container's
/// slot, and `register_value` a spilled definition. All four are the same observation -- a read a
/// position comparison calls same-segment but a loop carries around to execute after a suspension --
/// so they share one helper (`liveAcrossSuspend`) and differ only in the name they print.
const LiveAcrossSuspendKind = enum {
    local,
    z_inst,
    container,
    register_value,

    fn token(self: LiveAcrossSuspendKind) []const u8 {
        return @tagName(self);
    }
};

/// Record one read the graph separates from its anchor by a back edge, and answer whether the read
/// lies beyond a suspension at all. The four placement paths all ask the same question of the same
/// graph, so they all come through here: a miss in one of them would be a value that silently stopped
/// being counted, and a second copy of the `back_edge` test is where that divergence would start.
///
/// `use_inst` is the read and `anchor` is the instruction whose storage has to reach it -- the
/// definition for a local and a spilled value, the delivering instruction for a call result and a
/// container. The answer is `true` for every crossing, `unknown` included: the caller decides what a
/// crossing costs, but none of them may disagree about what counts as one.
///
/// This is the placement family's entry point, not a general graph query. The event is part of the
/// measurement of why a value left the stack, so a consumer that is not placing a value -- the
/// `assertLocalPlacements` audit -- asks `crossesSuspend` instead; the read-to-read comparison asks
/// `classifyReadToRead`, because a read is not a definition and is not shifted to the continuation.
/// Recording the event in either place would count one decision twice.
fn liveAcrossSuspend(
    graph: *SuspensionGraph,
    pos_of: *const InstTable,
    kind: LiveAcrossSuspendKind,
    anchor: Air.Inst.Index,
    use_inst: Air.Inst.Index,
) bool {
    const crossing = graph.classifySuspendCrossing(pos_of, anchor, use_inst);
    // A back-edge crossing is the shape a position comparison cannot see: the read sits before the
    // suspension in emission order and the loop brings it around to run again after it. That is the
    // only crossing this event names -- `forward` is visible to a position comparison, so counting it
    // here would report every ordinary crossing twice.
    if (crossing == .back_edge) {
        log.debug("live-across-suspend: kind={s} use_inst={d} anchor={d}", .{
            kind.token(), @intFromEnum(use_inst), @intFromEnum(anchor),
        });
    }
    return crossing != .none;
}

/// Which suspend points stand between a definition and a read, and in which direction they lie. The
/// placement rules ask whether the answer is `none`: that is the answer that keeps the storage on the
/// stack. `forward` and `back_edge` name the direction in emission order, and `back_edge` is the
/// shape `live-across-suspend` records. `unknown` is the conservative answer for a question the graph
/// cannot answer, and it counts as a crossing.
///
/// A suspend point is one node shared by its two sides, and the sides are seeded differently: a
/// definition there becomes available at the continuation (`availabilityPoint`), while a read there
/// executes before the suspension. `classifySuspendCrossing` asks the definition form;
/// `classifyReadToRead` asks between two reads.
const SuspendCrossing = enum {
    /// No suspend point lies on any path from the definition to the read: one segment holds both, and
    /// the storage keeps its stack home. A single arm that crosses a suspend point is enough to deny
    /// it, because on that arm the value is live across the possible suspension.
    none,
    /// A suspend point between them in emission order. A position comparison sees this shape, but it
    /// cannot see `back_edge`; that is why the criterion is graph reachability, not position.
    forward,
    /// A suspend point laid down *after* the read that reaches it again around a cycle, so the second
    /// execution of the read happens on the far side of it. Emission order cannot express this: the
    /// read is written down once and the back edge is what re-executes it.
    back_edge,
    /// The graph cannot answer: one side is not a node of the graph, or the suspend point at the
    /// definition has no continuation the emitter wrote, so no segment follows it. A frame slot costs
    /// bytes; a read of storage a suspension destroyed is a wrong answer.
    unknown,
};

/// Which drive entries can reach a node along the same-drive edges. A `single` root is the only
/// shape a container preheader can use: the container must sit after that root, so the load runs at
/// most once per drive and dominates every reader in its body. `none` is a node no drive entry
/// reaches (a cleanup body is entered from the cancel arm), and `multiple` has no single position
/// that dominates every entry -- the prologue is the fallback for both.
const DriveRootSet = union(enum) { single: u32, none, multiple };

/// The control-flow graph of the emission order with its suspend points marked, and the rows that
/// answer the question every placement rule asks: does this read execute with the definition that
/// produced the value, or in a later segment?
///
/// Nodes are indices into `EmissionOrder.order`, so a node id is also the emission position of the
/// instruction. Edges are the branches the emitter will lay down, derived from the member links the
/// emission order recorded: the graph describes the emitted body without the emitter having run, which
/// it cannot, because the emitter needs the frame this graph sizes.
///
/// A "segment" is one suspension-free stretch of the emitted body: a path through the graph that
/// crosses no suspend point. A suspend point is a *potential* suspension, so it ends a segment even
/// when a `zcall`'s callee returns done; a `@yield` ends both the segment and the drive, while a
/// `zcall` ends the drive only when the callee yields. One drive can therefore execute several
/// segments, and a loop can execute one segment several times. A read executes with the value only
/// when both halves hold, and each half alone is wrong in a way the corpus has a shape for:
///   * the read is reachable from the definition at all (`reaches`). A cleanup body is entered from
///     the cancel arm and from no ordinary instruction, so nothing reaches it: the read executes in
///     the cancel drive, after the owning call site suspended, and sees the value only through the
///     storage the producing segment wrote before it suspended (the state that call site paused on).
///     Without this half a def read only there would look like it never leaves its segment.
///   * no suspend point lies on a path from the definition to the read (`can_reach_suspend` against
///     `cut_rows`). Reachability alone would accept a read at the loop head that the back edge carries
///     past a suspension, and that read gets the storage the suspension destroyed.
///
/// The graph constructor (`buildSuspensionGraph`) is the single place a new suspend point or
/// control-flow tag is taught to this graph. A missing suspend point owns no bit and cuts no
/// segment; a missing edge lets a fixed point skip a path. Both are silent, so a new shape arrives
/// with its edge and a corpus case that flips a placement verdict.
const SuspensionGraph = struct {
    gpa: std.mem.Allocator,
    /// Successor lists in compressed form: `succ[offsets[node]..offsets[node + 1]]`, zero-length for
    /// an instruction control does not leave.
    offsets: []u32 = &.{},
    succ: []u32 = &.{},
    /// Words per suspend-set row: the suspend-point count rounded up to whole words.
    row_words: usize = 0,
    /// Suspend points reachable from a node.
    can_reach_suspend: []u64 = &.{},
    /// The node a suspend point resumes at, `no_node` for every other node. It is what lets a `zcall`
    /// result and a `@yield` resume value start their live range after the resume instead of at the
    /// instruction that produced them.
    resume_of: []u32 = &.{},
    /// The suspend point a node is, as the bit it owns in every `can_reach_suspend` and `cut_rows`
    /// row, `no_node` for every other node. A value a suspend point delivers must not be reported as
    /// crossing that same point: it comes into existence on the far side of it.
    ///
    /// Not `FlatPlan.suspend_ordinal`: that one numbers the resume `pc` cases in body-scan order and
    /// ends up in the frame; this one is a bit position in the reach rows, follows emission order, and
    /// never leaves this graph. Sharing the word would invite a body that passes one for the other.
    suspend_bit: []u32 = &.{},
    /// Suspend node per bit; the seed of the resume-reach sweep and of `cut_rows`.
    suspend_nodes: []u32 = &.{},
    /// Whether a node is a `@yield`. Its out-edge goes to the continuation, which belongs to the next
    /// drive, so the same-drive cycle query does not expand it. A `zcall` out-edge stays: a child that
    /// finishes synchronously continues in the caller's drive.
    is_yield: []bool = &.{},
    /// Whether a node is the continuation of some suspend point. Drive-entry roots are the entry body's
    /// first node plus every continuation.
    is_continuation: []bool = &.{},
    /// Reverse successor lists in compressed form: `pred[pred_offsets[node]..pred_offsets[node + 1]]`.
    /// The drive-root query walks backwards from a reader.
    pred_offsets: []u32 = &.{},
    pred: []u32 = &.{},
    /// Scratch for the cycle, drive-root and placement walks. They never nest, so they share one
    /// generation stamp array and one stack; `query_generation` is bumped per query. `ensureScratch`
    /// reuses the stack for its reach DFS and its `cut_rows` worklist.
    query_seen: []u32 = &.{},
    query_stack: []u32 = &.{},
    query_generation: u32 = 0,
    /// Scratch for the query whose live range starts at `scratch_start_node`, rebuilt when that
    /// start or the cut node changes: the nodes reachable from the range, the resume-reach rows
    /// with the paths that come back through the anchor definition cut, and the worklist flags of
    /// that propagation. A placement decision asks about every read of one definition, so the
    /// definition form reuses this scratch across those reads.
    reach: []u64 = &.{},
    cut_rows: []u64 = &.{},
    cut_queued: []bool = &.{},
    scratch_start_node: u32 = no_node,
    /// The anchor definition whose re-execution begins a new value. `no_node` when the anchor is a
    /// read: re-executing a read does not produce a fresh value, so no path is cut.
    scratch_cut_node: u32 = no_node,

    /// Allocate and zero every node- and suspend-indexed field. The production builder and the
    /// cross-suspension fixture both start here, so adding a field cannot leave one of them with an
    /// uninitialized slice: `deinit` frees exactly the fields this function allocates, and the two
    /// callers only fill `offsets`/`succ` afterwards.
    fn initFields(
        gpa: std.mem.Allocator,
        node_count: u32,
        suspension_count: usize,
    ) !SuspensionGraph {
        const row_words = (suspension_count + 63) / 64;
        const row_count = @as(usize, node_count) * row_words;
        var graph = SuspensionGraph{ .gpa = gpa };
        errdefer graph.deinit();
        graph.row_words = row_words;
        graph.can_reach_suspend = try gpa.alloc(u64, row_count);
        @memset(graph.can_reach_suspend, 0);
        graph.resume_of = try gpa.alloc(u32, node_count);
        @memset(graph.resume_of, no_node);
        graph.suspend_bit = try gpa.alloc(u32, node_count);
        @memset(graph.suspend_bit, no_node);
        graph.suspend_nodes = try gpa.alloc(u32, suspension_count);
        @memset(graph.suspend_nodes, no_node);
        graph.is_yield = try gpa.alloc(bool, node_count);
        @memset(graph.is_yield, false);
        graph.is_continuation = try gpa.alloc(bool, node_count);
        @memset(graph.is_continuation, false);
        graph.query_seen = try gpa.alloc(u32, node_count);
        @memset(graph.query_seen, 0);
        graph.query_stack = try gpa.alloc(u32, node_count);
        @memset(graph.query_stack, 0);
        graph.reach = try gpa.alloc(u64, @as(usize, node_count + 63) / 64);
        @memset(graph.reach, 0);
        graph.cut_rows = try gpa.alloc(u64, row_count);
        @memset(graph.cut_rows, 0);
        graph.cut_queued = try gpa.alloc(bool, node_count);
        @memset(graph.cut_queued, false);
        return graph;
    }

    fn deinit(self: *SuspensionGraph) void {
        const gpa = self.gpa;
        gpa.free(self.offsets);
        gpa.free(self.succ);
        gpa.free(self.can_reach_suspend);
        gpa.free(self.resume_of);
        gpa.free(self.suspend_bit);
        gpa.free(self.suspend_nodes);
        gpa.free(self.is_yield);
        gpa.free(self.is_continuation);
        gpa.free(self.pred_offsets);
        gpa.free(self.pred);
        gpa.free(self.query_seen);
        gpa.free(self.query_stack);
        gpa.free(self.reach);
        gpa.free(self.cut_rows);
        gpa.free(self.cut_queued);
        self.* = .{ .gpa = gpa };
    }

    fn successors(self: *const SuspensionGraph, node: u32) []const u32 {
        return self.succ[self.offsets[node]..self.offsets[node + 1]];
    }

    fn predecessors(self: *const SuspensionGraph, node: u32) []const u32 {
        return self.pred[self.pred_offsets[node]..self.pred_offsets[node + 1]];
    }

    /// Bump the shared visited stamp. Zero is reserved for "never seen"; a wrap clears the array
    /// instead of letting an old stamp alias the new query.
    fn nextQueryStamp(self: *SuspensionGraph) u32 {
        self.query_generation +%= 1;
        if (self.query_generation == 0) {
            @memset(self.query_seen, 0);
            self.query_generation = 1;
        }
        return self.query_generation;
    }

    /// Whether one drive can execute `node` again without first suspending. A `@yield` cuts the
    /// search at its out-edge; a `zcall` does not, because a child that finishes synchronously
    /// continues in the caller's drive. The reader is the original instruction, not the load the
    /// redirect inserts: that load has no graph node and runs exactly when its reader does.
    fn hasCycleWithinDrive(self: *SuspensionGraph, node: u32) bool {
        if (self.is_yield[node]) return false;
        const stamp = self.nextQueryStamp();
        var len: usize = 0;
        for (self.successors(node)) |successor| {
            if (successor == node) return true;
            if (self.query_seen[successor] == stamp) continue;
            self.query_seen[successor] = stamp;
            self.query_stack[len] = successor;
            len += 1;
        }
        while (len > 0) {
            len -= 1;
            const current = self.query_stack[len];
            if (self.is_yield[current]) continue;
            for (self.successors(current)) |successor| {
                if (successor == node) return true;
                if (self.query_seen[successor] == stamp) continue;
                self.query_seen[successor] = stamp;
                self.query_stack[len] = successor;
                len += 1;
            }
        }
        return false;
    }

    /// The drive entries that can reach `node` along the same-drive edges. Reverse traversal stops
    /// at a root only for recording; it keeps going so a second root reachable through a `zcall`
    /// continuation cannot be missed. A reverse edge whose source is a `@yield` is the cut forward
    /// edge, so it is not traversed.
    fn driveRootSet(self: *SuspensionGraph, entry_root: u32, node: u32) DriveRootSet {
        if (self.is_yield[node]) return .none;
        const stamp = self.nextQueryStamp();
        self.query_seen[node] = stamp;
        self.query_stack[0] = node;
        var len: usize = 1;
        var root: ?u32 = null;
        while (len > 0) {
            len -= 1;
            const current = self.query_stack[len];
            if (current == entry_root or self.is_continuation[current]) {
                if (root) |found| {
                    if (found != current) return .multiple;
                } else {
                    root = current;
                }
            }
            for (self.predecessors(current)) |predecessor| {
                if (self.is_yield[predecessor]) continue;
                if (self.query_seen[predecessor] == stamp) continue;
                self.query_seen[predecessor] = stamp;
                self.query_stack[len] = predecessor;
                len += 1;
            }
        }
        return if (root) |found| .{ .single = found } else .none;
    }

    /// Which suspend points stand between a definition and a read of it, and in which direction.
    ///
    /// A definition that *is* a suspend point -- a `zcall` result, a `@yield` resume value -- becomes
    /// available only after the resume, so its live range starts at the continuation. An instruction
    /// no body lists cannot be answered, and the answer is then a crossing: the conservative side
    /// costs frame bytes, while a missed crossing is a read of storage the suspension destroyed.
    ///
    /// The first argument is the definition side. A read at a suspend point is not a definition and
    /// is not shifted to the continuation; `classifyReadToRead` is the form that asks between two
    /// reads. The direction is the answer here. A caller that only asks whether the two sides are
    /// separated asks `crossesSuspend`, and one that is a placement path and has to record the event
    /// asks `liveAcrossSuspend`; both narrow this answer and neither adds a question of its own,
    /// which is why the classification is written once, here. Reaching for this function directly
    /// means the direction is what the caller needs; outside the unit tests, only the reporter does.
    fn classifySuspendCrossing(
        self: *SuspensionGraph,
        pos_of: *const InstTable,
        def: Air.Inst.Index,
        use: Air.Inst.Index,
    ) SuspendCrossing {
        const def_node = pos_of.get(def) orelse return .unknown;
        const use_node = pos_of.get(use) orelse return .unknown;
        const start = self.availabilityPoint(def_node) orelse return .unknown;
        return self.classifyFromStart(start, def_node, self.suspend_bit[def_node], use_node);
    }

    /// The read-to-read form: both sides are reads, so the live range starts where the anchor
    /// stands and no path back through it is cut. A read does not produce a fresh value; a loop
    /// that carries it past a suspension therefore makes its next execution a later segment, and
    /// the suspension still separates the two executions even when the instruction is the same.
    fn classifyReadToRead(
        self: *SuspensionGraph,
        pos_of: *const InstTable,
        a: Air.Inst.Index,
        b: Air.Inst.Index,
    ) SuspendCrossing {
        const a_node = pos_of.get(a) orelse return .unknown;
        const b_node = pos_of.get(b) orelse return .unknown;
        return self.classifyFromStart(a_node, no_node, no_node, b_node);
    }

    /// The shared classifier. `start` is the first node of the anchor's live range, `cut_node` the
    /// definition whose re-execution begins a new value (`no_node` for a read anchor), and
    /// `own_suspend_bit` the suspension that delivers the anchor (`no_node` for a read, whose own
    /// suspension still separates a later execution from the read).
    fn classifyFromStart(
        self: *SuspensionGraph,
        start: u32,
        cut_node: u32,
        own_suspend_bit: u32,
        use_node: u32,
    ) SuspendCrossing {
        self.ensureScratch(start, cut_node);
        if (!isBitSet(self.reach, use_node)) {
            // No segment of the anchor reaches this read at all: it sits in a body entered from
            // elsewhere (a cleanup body is entered from the cancel arm, from no ordinary instruction).
            // The read executes in the cancel drive, after the owning call site suspended, so placement
            // keeps the value in the frame; it sees the state that call site paused on (the latest
            // write), not storage two segments share. Emission order is all that is left to classify
            // it.
            return if (use_node <= start) .back_edge else .forward;
        }
        // Node ids are emission positions, so a witness laid down at or after the read is the shape no
        // position comparison can express: the read is written down once, and only the graph sees the
        // loop carry it around to execute again on the far side of that suspension.
        var crossing: SuspendCrossing = .none;
        const reached = rowOf(self.can_reach_suspend, self.row_words, start);
        const arrived = rowOf(self.cut_rows, self.row_words, use_node);
        for (reached, arrived, 0..) |left, right, word| {
            var both = left & right;
            // The anchor's own suspend point: a value a `zcall` or `@yield` delivers does not have
            // to survive the suspension that delivered it, so that bit never counts, however many
            // paths lead back to the point. A read anchor passes `no_node` here: its own suspension
            // is exactly what separates a later execution of the read.
            if (own_suspend_bit != no_node and own_suspend_bit / 64 == word) {
                both &= ~(@as(u64, 1) << @intCast(own_suspend_bit % 64));
            }
            while (both != 0) {
                const bit: u32 = @intCast(@ctz(both));
                both &= both - 1;
                const witness = self.suspend_nodes[@as(u32, @intCast(word)) * 64 + bit];
                if (witness != no_node and witness >= use_node) return .back_edge;
                crossing = .forward;
            }
        }
        return crossing;
    }

    /// Whether a suspend point stands between a definition and a read of it: `true` when the read does
    /// not execute with the value, so the definition needs a frame slot.
    ///
    /// This is the pure form of the question: no event, no placement decision, `unknown` counted as a
    /// crossing. It serves the consumers that must stay silent -- the audit in `assertLocalPlacements`
    /// and the spill admission in `analyzeSpills`. A placement path asks `liveAcrossSuspend` instead:
    /// the same question, plus the record of why the value left the stack. The read-to-read comparison
    /// has its own form (`classifyReadToRead`); a read is not a definition and must not be shifted to
    /// the continuation.
    fn crossesSuspend(
        self: *SuspensionGraph,
        pos_of: *const InstTable,
        def: Air.Inst.Index,
        use: Air.Inst.Index,
    ) bool {
        return self.classifySuspendCrossing(pos_of, def, use) != .none;
    }

    /// Whether one segment can hold both reads: whether at least one of the two directions has no
    /// suspension on any path between the two sides. Both directions are asked because the pair is
    /// laid down once while execution can reach it from either flow order: an ordinary layout
    /// answers `a` to `b`, while a pair the loop carries backwards answers `b` to `a`. The relation
    /// is symmetric in its answer; the two calls are the two orders, not two questions.
    ///
    /// Neither side is a definition. A read at a suspend point stays on the near side of it, so the
    /// query starts at the read itself, cuts no path back through it, and does not subtract its own
    /// suspend bit. That is what separates this query from `classifySuspendCrossing`; reusing the
    /// definition form here shifts the read to the continuation and can call a pre-suspend read and
    /// a post-resume read one segment. `unknown` counts as a crossing, so both sides unknown answers
    /// `false`.
    ///
    /// Short-circuit order: the `a`-to-`b` direction is asked first, and the reverse only when it
    /// crosses.
    fn isSameSegment(
        self: *SuspensionGraph,
        pos_of: *const InstTable,
        a: Air.Inst.Index,
        b: Air.Inst.Index,
    ) bool {
        return self.classifyReadToRead(pos_of, a, b) == .none or
            self.classifyReadToRead(pos_of, b, a) == .none;
    }

    /// The node a definition's live range becomes available at: a suspend point delivers its value
    /// only after the resume, so the first instruction of the new segment is where its storage first
    /// holds the value. `null` when that suspend point has no continuation the emitter wrote, which
    /// is the second way `unknown` arises.
    ///
    /// A read at the same suspend point is not shifted: it executes before the suspension, and the
    /// read-to-read query starts where the read stands.
    fn availabilityPoint(self: *const SuspensionGraph, node: u32) ?u32 {
        if (self.suspend_bit[node] == no_node) return node;
        const continuation = self.resume_of[node];
        return if (continuation == no_node) null else continuation;
    }

    /// Build the two per-query sets `classifyFromStart` asks for. `start_node` is the first node of
    /// the live range, and `cut_node` the definition whose re-execution begins a new value;
    /// `no_node` means the anchor is a read, so no path is cut.
    fn ensureScratch(self: *SuspensionGraph, start_node: u32, cut_node: u32) void {
        if (self.scratch_start_node == start_node and self.scratch_cut_node == cut_node) return;
        self.scratch_start_node = start_node;
        self.scratch_cut_node = cut_node;
        @memset(self.reach, 0);
        @memset(self.cut_rows, 0);
        @memset(self.cut_queued, false);
        // Forward reachability from the start is a plain DFS: a node's answer does not depend on the
        // path that reached it, and marking on push visits every node once.
        setBit(self.reach, start_node);
        var stack_len: usize = 0;
        self.query_stack[stack_len] = start_node;
        stack_len += 1;
        while (stack_len > 0) {
            stack_len -= 1;
            const node = self.query_stack[stack_len];
            for (self.successors(node)) |successor| {
                if (isBitSet(self.reach, successor)) continue;
                setBit(self.reach, successor);
                self.query_stack[stack_len] = successor;
                stack_len += 1;
            }
        }
        // The resume rows the read is asked against, with the paths that come back around through the
        // anchor definition cut: a definition inside a loop executes again on the next iteration and
        // produces a fresh value, so a read the loop reaches by executing the definition again reads
        // that new one. Without the cut, `load; add_safe` with a suspend later in the same loop body
        // reports a crossing no execution can take. A read anchor has no such fresh value: `cut_node`
        // is `no_node`, so the loop's suspension stays on the path and the next execution of the read
        // is a later segment. The rows are a set-union dataflow, so a worklist hands a grown row to
        // its successors instead of paying a full node scan per round; `cut_queued` keeps a growing
        // row from being pushed once per predecessor.
        stack_len = 0;
        for (self.suspend_nodes) |node| {
            if (node == no_node) continue;
            const suspend_bit = self.suspend_bit[node];
            if (suspend_bit == no_node) continue;
            const continuation = self.resume_of[node];
            if (continuation == no_node) continue;
            // A definition that is itself the first instruction of the resumed segment is produced by
            // that resume, so it does not cross it; seeding there would hand its bit to every
            // successor.
            if (continuation == cut_node) continue;
            setSuspendBit(rowOf(self.cut_rows, self.row_words, continuation), suspend_bit);
            if (self.cut_queued[continuation]) continue;
            self.cut_queued[continuation] = true;
            self.query_stack[stack_len] = continuation;
            stack_len += 1;
        }
        while (stack_len > 0) {
            stack_len -= 1;
            const node = self.query_stack[stack_len];
            self.cut_queued[node] = false;
            const row = rowOf(self.cut_rows, self.row_words, node);
            for (self.successors(node)) |successor| {
                if (successor == cut_node) continue;
                if (!unionRow(rowOf(self.cut_rows, self.row_words, successor), row)) continue;
                if (self.cut_queued[successor]) continue;
                self.cut_queued[successor] = true;
                self.query_stack[stack_len] = successor;
                stack_len += 1;
            }
        }
    }
};

/// A `SuspensionGraph` built by hand for the `SuspendCrossing` tests. The production builder derives the
/// same fields from a `Sema` and an `EmissionOrder`, and a unit test can construct neither; the placement
/// question reads only the edges, the suspend points and their continuations, so the fixture supplies
/// those directly. Instruction `i` stands at node `i`, and an index past the last node is the "not
/// laid down" shape.
const SuspendCrossingFixture = struct {
    const Suspend = struct {
        node: u32,
        continuation: u32,
        is_yield: bool = false,
    };

    graph: SuspensionGraph,
    pos_of: InstTable,

    fn init(
        gpa: std.mem.Allocator,
        edges: []const u32,
        offsets: []const u32,
        suspends: []const Suspend,
    ) !SuspendCrossingFixture {
        const node_count: u32 = @intCast(offsets.len - 1);
        var graph = try SuspensionGraph.initFields(gpa, node_count, suspends.len);
        errdefer graph.deinit();
        graph.offsets = try gpa.dupe(u32, offsets);
        graph.succ = try gpa.dupe(u32, edges);
        const reverse = try buildReverseEdges(gpa, graph.offsets, graph.succ);
        graph.pred_offsets = reverse.pred_offsets;
        graph.pred = reverse.pred;

        for (suspends, 0..) |suspend_point, suspend_bit| {
            graph.resume_of[suspend_point.node] = suspend_point.continuation;
            graph.suspend_bit[suspend_point.node] = @intCast(suspend_bit);
            graph.suspend_nodes[suspend_bit] = suspend_point.node;
            graph.is_yield[suspend_point.node] = suspend_point.is_yield;
            if (suspend_point.continuation != no_node) graph.is_continuation[suspend_point.continuation] = true;
            setSuspendBit(rowOf(graph.can_reach_suspend, graph.row_words, suspend_point.node), @intCast(suspend_bit));
        }
        // The builder closes the same relation with the same function, so the fixture cannot hand
        // `classifySuspendCrossing` a reach relation production would not produce.
        try closeCanReachSuspend(gpa, &graph);

        var pos_of: InstTable = .{};
        errdefer pos_of.deinit(gpa);
        try pos_of.reset(gpa, node_count);
        for (0..node_count) |node| pos_of.set(@enumFromInt(@as(u32, @intCast(node))), @intCast(node));
        return .{ .graph = graph, .pos_of = pos_of };
    }

    fn deinit(self: *SuspendCrossingFixture, gpa: std.mem.Allocator) void {
        self.graph.deinit();
        self.pos_of.deinit(gpa);
    }

    /// Whether the closed reach relation says `node` reaches the suspend point with bit `suspend_bit`.
    /// The rows are indexed by node, one word per 64 suspend points, so this is not the node bitset
    /// `isBitSet` answers.
    fn reachesSuspend(graph: *const SuspensionGraph, node: u32, suspend_bit: u32) bool {
        const row = rowOf(graph.can_reach_suspend, graph.row_words, node);
        return row[suspend_bit / 64] & (@as(u64, 1) << @intCast(suspend_bit % 64)) != 0;
    }
};

test "an unreachable read is placed by emission order on either side of the start" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 resume -> 3 join. Node 4 is a cleanup-body read: it is entered from the
    // cancel arm and from no ordinary instruction, so no segment of the definition reaches it.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);

    // The cleanup body is laid down after the main body, so emission order puts the read after the
    // start even though the reach set does not hold it.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(4)),
    );
    // The same fallback in the other direction: a read laid down before the start is a back edge.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(2), @enumFromInt(0)),
    );
    // A reachable read on the far side of the suspension is the position-visible crossing.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(2)),
    );
    // An instruction the position table does not hold (node 5, past the last node) cannot be answered.
    try std.testing.expectEqual(
        SuspendCrossing.unknown,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(5)),
    );
}

test "a witness suspension at or after the read is a back edge" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 read -> 2 suspend -> 3 resume -> 1. The read is written down once, and the back edge
    // from 3 re-executes it on the far side of the suspension.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 2, .continuation = 3 },
    });
    defer fixture.deinit(gpa);

    // Emission order sees the read before the suspension; only the witness position (2 >= 1) answers
    // that the loop carries the read past it.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    // A read laid down after the same suspension is separated in the ordinary direction.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)),
    );
}

test "a definition at a resume point does not inherit that suspension" {
    const gpa = std.testing.allocator;
    // 0 suspend -> 1 def -> 2 read -> 3 repeat -> 0. The definition is the first instruction of the
    // resumed segment, so the suspension that delivered it is behind it, not between it and the read.
    const edges = [_]u32{ 1, 2, 3, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 0, .continuation = 1 },
    });
    defer fixture.deinit(gpa);

    // The definition's segment does reach the suspension (3 -> 0), so the same-segment answer below is
    // the seed rule's doing and not an empty reach set.
    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 1, 0));
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(1), @enumFromInt(2)),
    );
}

test "the resume sweep cuts the path that re-executes the definition" {
    const gpa = std.testing.allocator;
    // 4 outside -> 0 def -> 1 read -> 2 suspend -> 3 repeat -> 0. The back edge re-executes the
    // definition at 0 before the read runs again, so the read never finds storage the suspension
    // destroyed.
    const edges = [_]u32{ 1, 2, 3, 0, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4, 5 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 2, .continuation = 3 },
    });
    defer fixture.deinit(gpa);

    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 0, 0));
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    // A definition outside the cycle (4 -> 0) has no such path back through itself before the read:
    // the suspension stays between the two.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(4), @enumFromInt(1)),
    );
}

test "a read at a suspend point stays in the segment before it" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 continuation. The operand read at 1 executes before the suspension;
    // the value the suspension delivers is the one whose range starts at 2.
    const edges = [_]u32{ 1, 2 };
    const offsets = [_]u32{ 0, 1, 2, 2 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(2)),
    );
}

test "a loop carries a suspend-point read past its own suspension" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 continuation -> 3 back-edge read -> 1. The read at 1 runs again after
    // the suspension on the next iteration, so the definition reaches it across the back edge.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
}

test "a read at a suspend point is not in its continuation's segment" {
    const gpa = std.testing.allocator;
    // 0 prior read -> 1 read at the suspend point -> 2 continuation -> 3 read after the resume.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // The read-to-read form starts at the read itself. The definition-side form answers a value's
    // live range: it shifts node 1 to its continuation and would call this pair same-segment.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(3),
    ));
    // The same read against itself is one instruction in one segment.
    try std.testing.expect(fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(1),
    ));
    // A prior read and a read after the resume are separated as well.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(3),
    ));
}

test "a loop keeps a suspend-point read out of its own segment" {
    const gpa = std.testing.allocator;
    // 0 prior read -> 1 read at the suspend point -> 2 continuation -> 3 back-edge read -> 1.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // The back edge re-executes the read at 1 after its own suspension, so the two executions are
    // not one segment. The definition-side form answers a value's live range and cuts the path back
    // through its anchor; the read-to-read form must not.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(1),
    ));
}

test "the same-drive cycle cuts at a yield and keeps a zcall" {
    const gpa = std.testing.allocator;
    // 0 -> 1 -> 2 -> 0, with 3 outside the cycle.
    const edges = [_]u32{ 1, 2, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{});
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(1));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(2));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(3));
    }
    // The same cycle with a yield at 1: its continuation belongs to the next drive, so nothing
    // reaches 0 again within one drive.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2, .is_yield = true },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(1));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(2));
    }
    // A `zcall` at the same node keeps its continuation in the drive, so the cycle survives.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(2));
    }
}

test "the drive roots stop at a yield and follow a zcall back to the entry" {
    const gpa = std.testing.allocator;
    // 0 entry -> 1 suspend -> 2 continuation -> 3 reader. A yield makes 2 the only root of 3; a
    // zcall keeps the same-drive edge back to the entry, so 3 has two possible drive entries.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2, .is_yield = true },
        });
        defer fixture.deinit(gpa);
        const roots = fixture.graph.driveRootSet(0, 3);
        try std.testing.expectEqual(@as(u32, 2), roots.single);
    }
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(std.meta.activeTag(fixture.graph.driveRootSet(0, 3)) == .multiple);
    }
    // A linear body has one root; an isolated node has none.
    {
        const linear_edges = [_]u32{1};
        const linear_offsets = [_]u32{ 0, 1, 1, 1 };
        var fixture = try SuspendCrossingFixture.init(gpa, &linear_edges, &linear_offsets, &.{});
        defer fixture.deinit(gpa);
        const roots = fixture.graph.driveRootSet(0, 1);
        try std.testing.expectEqual(@as(u32, 0), roots.single);
        try std.testing.expect(std.meta.activeTag(fixture.graph.driveRootSet(0, 2)) == .none);
    }
}

test "the shared closure agrees with a per-suspend-point reference on random graphs" {
    const gpa = std.testing.allocator;
    // The graphs are small enough to answer by walking, and the walk is a different algorithm from
    // the row closure: reachability from one node at a time, no bitset propagation. A row the closure
    // forgets to grow shows up as a disagreement instead of as the same mistake on both sides.
    var prng = std.Random.DefaultPrng.init(0x5eed_5a11);
    const random = prng.random();
    const max_nodes = 7;
    var seen: [max_nodes + 1]bool = undefined;
    var stack: [max_nodes + 1]u32 = undefined;
    for (0..128) |_| {
        const node_count: u32 = 2 + random.uintLessThan(u32, max_nodes - 1);
        var edges: std.ArrayListUnmanaged(u32) = .empty;
        defer edges.deinit(gpa);
        var offsets: std.ArrayListUnmanaged(u32) = .empty;
        defer offsets.deinit(gpa);
        try offsets.append(gpa, 0);
        for (0..node_count) |_| {
            for (0..random.uintLessThan(u32, 3)) |_| try edges.append(gpa, random.uintLessThan(u32, node_count));
            try offsets.append(gpa, @intCast(edges.items.len));
        }
        var suspends: std.ArrayListUnmanaged(SuspendCrossingFixture.Suspend) = .empty;
        defer suspends.deinit(gpa);
        var suspended = [_]bool{false} ** max_nodes;
        for (0..random.uintLessThan(u32, 4)) |_| {
            const node = random.uintLessThan(u32, node_count);
            if (suspended[node]) continue;
            suspended[node] = true;
            // A suspend point whose body runs off its end has no continuation, which is the shape
            // `availabilityPoint` answers `null` for; otherwise the continuation is one of its
            // successors, as the builder derives it from `fallThrough`.
            const fan = offsets.items[node + 1] - offsets.items[node];
            const continuation: u32 = if (fan == 0)
                no_node
            else
                edges.items[offsets.items[node] + random.uintLessThan(u32, fan)];
            try suspends.append(gpa, .{ .node = node, .continuation = continuation, .is_yield = random.boolean() });
        }
        var fixture = try SuspendCrossingFixture.init(gpa, edges.items, offsets.items, suspends.items);
        defer fixture.deinit(gpa);
        // One index past the last node exercises the "not laid down" answer.
        for (0..node_count + 1) |def_index| {
            for (0..node_count + 1) |use_index| {
                const def: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(def_index)));
                const use: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(use_index)));
                try std.testing.expectEqual(
                    referenceCrossing(&fixture, def, use, &seen, &stack),
                    fixture.graph.classifySuspendCrossing(&fixture.pos_of, def, use),
                );
                try std.testing.expectEqual(
                    referenceReadCrossing(&fixture, def, use, &seen, &stack),
                    fixture.graph.classifyReadToRead(&fixture.pos_of, def, use),
                );
            }
        }
    }
}

/// Whether `to` is reachable from `from`, with `blocked` (when given) never entered. A plain DFS per
/// question: the differential test needs an answer the row closure did not produce, so it must not
/// share the closure's propagation.
fn referenceReaches(
    graph: *const SuspensionGraph,
    from: u32,
    to: u32,
    blocked: ?u32,
    seen: []bool,
    stack: []u32,
) bool {
    @memset(seen, false);
    seen[from] = true;
    var len: usize = 0;
    stack[len] = from;
    len += 1;
    while (len > 0) {
        len -= 1;
        const node = stack[len];
        if (node == to) return true;
        for (graph.successors(node)) |successor| {
            if (blocked) |skip| {
                if (successor == skip) continue;
            }
            if (seen[successor]) continue;
            seen[successor] = true;
            stack[len] = successor;
            len += 1;
        }
    }
    return false;
}

/// The documented rule asked once per suspend point: a crossing exists when the start reaches the
/// point and the point's continuation reaches the read without entering the definition again. The
/// production query merges two row sets and then subtracts the definition's own point; this walks
/// the two sides separately.
fn referenceCrossing(
    fixture: *const SuspendCrossingFixture,
    def: Air.Inst.Index,
    use: Air.Inst.Index,
    seen: []bool,
    stack: []u32,
) SuspendCrossing {
    const graph = &fixture.graph;
    const def_node = fixture.pos_of.get(def) orelse return .unknown;
    const use_node = fixture.pos_of.get(use) orelse return .unknown;
    const start = graph.availabilityPoint(def_node) orelse return .unknown;
    if (!referenceReaches(graph, start, use_node, null, seen, stack)) {
        return if (use_node <= start) .back_edge else .forward;
    }
    const own_bit = graph.suspend_bit[def_node];
    var crossing: SuspendCrossing = .none;
    for (graph.suspend_nodes) |suspend_node| {
        if (suspend_node == no_node) continue;
        if (own_bit != no_node and graph.suspend_bit[suspend_node] == own_bit) continue;
        const continuation = graph.resume_of[suspend_node];
        if (continuation == no_node or continuation == def_node) continue;
        if (!referenceReaches(graph, start, suspend_node, null, seen, stack)) continue;
        if (!referenceReaches(graph, continuation, use_node, def_node, seen, stack)) continue;
        if (suspend_node >= use_node) return .back_edge;
        crossing = .forward;
    }
    return crossing;
}

/// The read-to-read rule walked once per suspend point: no availability shift, no path cut back
/// through the anchor, and no subtraction of the anchor's own suspension. A read at a suspend point
/// is on its near side, and a loop that re-executes it puts the next execution on the far side.
fn referenceReadCrossing(
    fixture: *const SuspendCrossingFixture,
    a: Air.Inst.Index,
    b: Air.Inst.Index,
    seen: []bool,
    stack: []u32,
) SuspendCrossing {
    const graph = &fixture.graph;
    const a_node = fixture.pos_of.get(a) orelse return .unknown;
    const b_node = fixture.pos_of.get(b) orelse return .unknown;
    if (!referenceReaches(graph, a_node, b_node, null, seen, stack)) {
        return if (b_node <= a_node) .back_edge else .forward;
    }
    var crossing: SuspendCrossing = .none;
    for (graph.suspend_nodes) |suspend_node| {
        if (suspend_node == no_node) continue;
        const continuation = graph.resume_of[suspend_node];
        if (continuation == no_node) continue;
        if (!referenceReaches(graph, a_node, suspend_node, null, seen, stack)) continue;
        if (!referenceReaches(graph, continuation, b_node, null, seen, stack)) continue;
        if (suspend_node >= b_node) return .back_edge;
        crossing = .forward;
    }
    return crossing;
}

/// One suspend-set row of `node`.
fn rowOf(rows: []u64, row_words: usize, node: u32) []u64 {
    const base = @as(usize, node) * row_words;
    return rows[base .. base + row_words];
}

/// Union `source` into `target`; the answer is whether anything was added, which is what tells the
/// worklist closures to keep going.
fn unionRow(target: []u64, source: []const u64) bool {
    var added = false;
    for (target, source) |*slot, bits| {
        const merged = slot.* | bits;
        if (merged != slot.*) {
            slot.* = merged;
            added = true;
        }
    }
    return added;
}

fn setSuspendBit(row: []u64, suspend_bit: u32) void {
    row[suspend_bit / 64] |= @as(u64, 1) << @intCast(suspend_bit % 64);
}

/// One node bit in a bitset over nodes.
fn isBitSet(bits: []const u64, node: u32) bool {
    return bits[node / 64] & (@as(u64, 1) << @intCast(node % 64)) != 0;
}

fn setBit(bits: []u64, node: u32) void {
    bits[node / 64] |= @as(u64, 1) << @intCast(node % 64);
}

/// Record one successor, unless there is none: a body that runs off its end into nothing (the entry
/// body's, a cleanup's, a terminator's) ends the path.
fn appendEdge(edges: *std.ArrayListUnmanaged(u32), gpa: std.mem.Allocator, node: u32) Zcu.SemaError!void {
    if (node == no_node) return;
    try edges.append(gpa, node);
}

/// The node a body starts at, or `no_node` when it holds no member: an empty arm falls straight
/// through to the container's join. A body id outside the table, or inside it but never visited by
/// the walk, is not an empty body: its entry is unknown, and `no_node` would read as "runs off the
/// end" and silently shorten a path the graph is supposed to describe. `null` says the entry could
/// not be read; the caller names the step that asked for it.
fn bodyEntry(emission_order: *const EmissionOrder, body_id: u32) ?u32 {
    if (body_id == no_node) return no_node;
    if (body_id >= emission_order.first_of.items.len or body_id >= emission_order.recorded_bodies.items.len) return null;
    // `first_of` and `recorded_bodies` are sized and filled by the same recording. A body in the table
    // the recording never visited leaves its `first_of` slot at `no_node`, which would read as an empty
    // body; the two tables disagreeing is a body-tree/recording drift, not a legal shape.
    if (!emission_order.recorded_bodies.items[body_id]) return null;
    return emission_order.first_of.items[body_id];
}

/// The node control reaches after `node` when it stays in the same body: the next member, or whatever
/// the end of that body continues into.
fn fallThrough(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    node: u32,
) ?u32 {
    if (node == no_node) return no_node;
    if (node >= emission_order.order.items.len or node >= emission_order.body_of_node.items.len) return null;
    const inst = emission_order.order.items[node];
    if (emission_order.next_in_body.get(inst)) |next| return next;
    return fallOffBody(sema, body_tree, emission_order, emission_order.body_of_node.items[node]);
}

/// Where the end of a body continues. A loop body that runs out the bottom re-enters its own head --
/// that is the back edge, and it is the only one the emitter writes without a `repeat`. The entry and
/// cleanup bodies are entered from outside the control flow (the prologue and the cancel arm), so
/// their end goes nowhere. Every other body belongs to a container and continues at that container's
/// join.
fn fallOffBody(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    body_id: u32,
) ?u32 {
    if (body_id == no_node) return no_node;
    if (body_id >= body_tree.bodies.items.len) return null;
    const info = body_tree.bodies.items[body_id];
    switch (info.body_kind) {
        .loop_body => return bodyEntry(emission_order, body_id),
        .main, .cleanup_body => return no_node,
        else => {},
    }
    // Every other body kind belongs to a container, so the continuation is that container's join. A
    // body kind outside both groups means the body tree grew a kind this walk has not been told about.
    const owner = info.owner orelse return null;
    return containerContinuation(sema, body_tree, emission_order, owner);
}

/// The node a container's join starts at: the member that follows the container in the container's
/// own body. A lowered try has no member of its own standing in the flow, so its join is read from the
/// payload stand-in, which is what the consumers of the try's value follow.
fn containerContinuation(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    container: Air.Inst.Index,
) ?u32 {
    if (emission_order.pos_of.get(container)) |node| return fallThrough(sema, body_tree, emission_order, node);
    // Not laid down: the only container the emitter takes out of the flow is a lowered try, whose
    // branch reads the flag stand-in and whose value the payload stand-in carries.
    const lowered = emission_order.lowered_try_of.get(container) orelse return null;
    const payload_node = emission_order.pos_of.get(lowered.payload) orelse return null;
    return fallThrough(sema, body_tree, emission_order, payload_node);
}

/// The node a container's child body starts at, falling through to the container's join when the body
/// is empty.
fn containerEntry(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    node: u32,
    body_id: u32,
) ?u32 {
    const entry = bodyEntry(emission_order, body_id) orelse return null;
    return if (entry == no_node) fallThrough(sema, body_tree, emission_order, node) else entry;
}

/// Build the reverse of the graph's compressed successor lists. The drive-root query needs the
/// edges in the other direction; deriving them once here keeps the graph builder the only place
/// that knows how an edge is spelled. `sources` holds each edge's source node, grouped by target.
const ReverseEdges = struct {
    pred_offsets: []u32 = &.{},
    pred: []u32 = &.{},

    fn deinit(self: *ReverseEdges, gpa: std.mem.Allocator) void {
        gpa.free(self.pred_offsets);
        gpa.free(self.pred);
    }
};

fn buildReverseEdges(gpa: std.mem.Allocator, offsets: []const u32, succ: []const u32) !ReverseEdges {
    const node_count: usize = offsets.len - 1;
    var reverse = ReverseEdges{};
    errdefer reverse.deinit(gpa);
    reverse.pred_offsets = try gpa.alloc(u32, node_count + 1);
    @memset(reverse.pred_offsets, 0);
    for (succ) |target| {
        alwaysAssert(@as(usize, target) < node_count, "suspension graph edge targets an unknown node", .{});
        reverse.pred_offsets[target + 1] += 1;
    }
    for (1..node_count + 1) |node| reverse.pred_offsets[node] += reverse.pred_offsets[node - 1];
    reverse.pred = try gpa.alloc(u32, succ.len);
    const cursor = try gpa.dupe(u32, reverse.pred_offsets[0..node_count]);
    defer gpa.free(cursor);
    for (0..node_count) |source| {
        for (succ[offsets[source]..offsets[source + 1]]) |target| {
            reverse.pred[cursor[target]] = @intCast(source);
            cursor[target] += 1;
        }
    }
    return reverse;
}

/// Close `can_reach_suspend` under the edges: a node reaches every suspend point its successors
/// reach. The caller seeds each suspend point's own row first; the reverse edges are the ones it
/// already built.
///
/// The rows are a set-union dataflow, so a worklist hands a grown row to its predecessors instead of
/// paying a full node scan per round. The queue holds one entry per node, and `queued` keeps a
/// growing row from being pushed once per successor.
fn closeCanReachSuspend(gpa: std.mem.Allocator, graph: *SuspensionGraph) !void {
    const node_count: usize = graph.offsets.len - 1;
    const queue = try gpa.alloc(u32, node_count);
    defer gpa.free(queue);
    const queued = try gpa.alloc(bool, node_count);
    defer gpa.free(queued);
    @memset(queued, false);
    var queue_len: usize = 0;
    for (graph.suspend_nodes) |node| {
        if (node == no_node or queued[node]) continue;
        queued[node] = true;
        queue[queue_len] = node;
        queue_len += 1;
    }
    while (queue_len > 0) {
        queue_len -= 1;
        const node = queue[queue_len];
        queued[node] = false;
        const row = rowOf(graph.can_reach_suspend, graph.row_words, node);
        for (graph.predecessors(node)) |predecessor| {
            if (!unionRow(rowOf(graph.can_reach_suspend, graph.row_words, predecessor), row)) continue;
            if (queued[predecessor]) continue;
            queued[predecessor] = true;
            queue[queue_len] = predecessor;
            queue_len += 1;
        }
    }
}

/// Build the control-flow graph over the order the walk fixed, then close the two bitsets under its
/// edges. A body-tree or emission-order read that does not hold returns a classified failure: the
/// graph is derived from the pass's own tables, so the body boundary can report and roll back a miss
/// instead of taking the process down. The graph's own freshly built tables stay on the panic side
/// (`buildReverseEdges`'s target bound); they check the builder, not the input.
fn buildSuspensionGraph(
    gpa: std.mem.Allocator,
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
) Zcu.SemaError!FailureOr(SuspensionGraph) {
    const node_count: u32 = @intCast(emission_order.order.items.len);
    const suspension_count: usize = emission_order.suspend_points.items.len;
    var graph = try SuspensionGraph.initFields(gpa, node_count, suspension_count);
    // A `.failure` return is a successful return of the union, so `errdefer` would not release the
    // graph on the refusal paths below. One flag covers both the allocation errors and those paths.
    var graph_transferred = false;
    defer {
        if (!graph_transferred) graph.deinit();
    }
    graph.offsets = try gpa.alloc(u32, @as(usize, node_count) + 1);

    // A lowered try is laid down as two stand-ins plus the branch that reads the flag, so the pair -- not
    // the try instruction -- carries the branch: the flag runs into the payload, and the payload chooses
    // between the try body (error path) and the try's continuation (success path).
    var try_flag_to_payload: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer try_flag_to_payload.deinit(gpa);
    var try_payload_to_body: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer try_payload_to_body.deinit(gpa);
    var lowered_it = emission_order.lowered_try_of.iterator();
    while (lowered_it.next()) |entry| {
        // Every node below is an instruction the recording laid down inside a body it collected, so a
        // miss is the body collection and the recording disagreeing, not a shape. Leaving the node or
        // edge out would let `classifySuspendCrossing` answer `none` for a read that really crosses the
        // suspension, and the value such a read needs would be left in storage that does not survive it.
        const flag_node = emission_order.pos_of.get(entry.value_ptr.flag) orelse
            return .{ .failure = decodeAirFailureFmt("suspension-graph-try-flag", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}) };
        const payload_node = emission_order.pos_of.get(entry.value_ptr.payload) orelse
            return .{ .failure = decodeAirFailureFmt("suspension-graph-try-payload", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}) };
        try try_flag_to_payload.put(gpa, flag_node, payload_node);
        const try_body = body_tree.childBodyId(entry.key_ptr.*, .try_body, .none) orelse
            return .{ .failure = decodeAirFailureFmt("suspension-graph-try-body", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}) };
        try try_payload_to_body.put(gpa, payload_node, try_body);
    }

    var edges: std.ArrayListUnmanaged(u32) = .empty;
    defer edges.deinit(gpa);
    graph.offsets[0] = 0;
    for (0..node_count) |node_usize| {
        const node: u32 = @intCast(node_usize);
        const inst = emission_order.order.items[node];
        const tag = tagOf(sema, inst);
        graph.is_yield[node] = tag == .z_yield;
        if (try_flag_to_payload.get(node)) |payload_node| {
            try appendEdge(&edges, gpa, payload_node);
        } else if (try_payload_to_body.get(node)) |try_body| {
            const entry = containerEntry(sema, body_tree, emission_order, node, try_body) orelse
                return .{ .failure = decodeAirFailureFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(inst)}) };
            try appendEdge(&edges, gpa, entry);
            const continuation = fallThrough(sema, body_tree, emission_order, node) orelse
                return .{ .failure = decodeAirFailureFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(inst)}) };
            try appendEdge(&edges, gpa, continuation);
        } else switch (tag) {
            // A suspend point resumes at its continuation. That edge is what the criterion is about: a
            // value defined before it and read after it has lost its storage to the suspension.
            .z_yield, .z_call => {
                const continuation = fallThrough(sema, body_tree, emission_order, node) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}) };
                graph.resume_of[node] = continuation;
                try appendEdge(&edges, gpa, continuation);
            },
            .block, .dbg_inline_block, .loop => {
                const body_kind: BodyKind = switch (tag) {
                    .block => .block_body,
                    .dbg_inline_block => .inline_body,
                    else => .loop_body,
                };
                // A laid-down container was entered by the walk, which enters a container only through
                // the body tree: no child body means the two disagree, and the arm would otherwise
                // leave the container's whole body out of the graph.
                const child = body_tree.childBodyId(inst, body_kind, .none) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }) };
                const entry = containerEntry(sema, body_tree, emission_order, node, child) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }) };
                try appendEdge(&edges, gpa, entry);
            },
            .cond_br => {
                const then_body = body_tree.childBodyId(inst, .then_body, .none) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}) };
                const then_entry = containerEntry(sema, body_tree, emission_order, node, then_body) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, then_entry);
                const else_body = body_tree.childBodyId(inst, .else_body, .none) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}) };
                const else_entry = containerEntry(sema, body_tree, emission_order, node, else_body) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, else_entry);
            },
            .switch_br, .loop_switch_br => {
                // The case slices are borrowed from the extra table and this walk appends nothing, so the
                // view stays valid for the whole loop (the trap `writeSwitchBody` documents).
                const unwrapped = airViewOf(sema).unwrapSwitch(inst);
                var case_iter = unwrapped.iterateCases();
                while (case_iter.next()) |switch_case| {
                    const child = body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse
                        return .{ .failure = decodeAirFailureFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.idx }) };
                    const entry = containerEntry(sema, body_tree, emission_order, node, child) orelse
                        return .{ .failure = decodeAirFailureFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.idx }) };
                    try appendEdge(&edges, gpa, entry);
                }
                // The body tree tables a `switch_else_body` for every switch, empty or not, so a miss is the
                // body tree and this graph disagreeing rather than a switch without an else arm.
                const else_body = body_tree.childBodyId(inst, .switch_else_body, .none) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}) };
                const else_entry = containerEntry(sema, body_tree, emission_order, node, else_body) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, else_entry);
            },
            // A `br` leaves for the join of the block it names, which is the member that follows that block
            // in the block's own body.
            .br => {
                const join = containerContinuation(sema, body_tree, emission_order, dataOf(sema, inst).br.block_inst) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-br", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, join);
            },
            // A `repeat` re-enters the loop head: the back edge the loop-carried rule needed a clause for.
            .repeat => {
                const loop_inst = dataOf(sema, inst).repeat.loop_inst;
                // The back edge is the whole point of this arm: a `repeat` whose loop body the body tree
                // does not know would drop it, and a read the loop carries back past a suspension would
                // then look like a same-segment read.
                const child = body_tree.childBodyId(loop_inst, .loop_body, .none) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}) };
                const entry = bodyEntry(emission_order, child) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}) };
                try appendEdge(&edges, gpa, entry);
            },
            // A dispatch re-enters the loop-switch head. The head's operand is not re-read from where
            // it was defined: the dispatch writes the switch's slot and the head loads it, so the
            // segment that resumes continues into the head's *successors*, not into the operand's
            // definition.
            // The head's own read is a read of the slot, which every entry into the loop body has
            // already written.
            .switch_dispatch => {
                const head = emission_order.pos_of.get(dataOf(sema, inst).br.block_inst) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-dispatch", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, head);
            },
            // Terminators: control does not continue in this function.
            .ret, .ret_safe, .ret_load, .trap, .unreach => {},
            else => {
                const next = fallThrough(sema, body_tree, emission_order, node) orelse
                    return .{ .failure = decodeAirFailureFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}) };
                try appendEdge(&edges, gpa, next);
            },
        }
        graph.offsets[node + 1] = @intCast(edges.items.len);
    }
    graph.succ = try gpa.dupe(u32, edges.items);
    const reverse = try buildReverseEdges(gpa, graph.offsets, graph.succ);
    graph.pred_offsets = reverse.pred_offsets;
    graph.pred = reverse.pred;

    // Seed, then close under the edges. A suspend point carries its own bit where it stands (a
    // definition there is already past it once the resume runs); a read there is the first of the
    // new segment.
    for (emission_order.suspend_points.items, 0..) |suspend_point, suspend_bit| {
        // The walk records a suspend point only after laying that instruction down, so a miss here is
        // the record and the node table disagreeing. Skipping the seed would leave every query about
        // this point answering for a suspension the graph does not know exists.
        const node = emission_order.pos_of.get(suspend_point) orelse
            return .{ .failure = decodeAirFailureFmt("suspension-graph-suspend", "inst={d}", .{@intFromEnum(suspend_point)}) };
        graph.suspend_bit[node] = @intCast(suspend_bit);
        graph.suspend_nodes[suspend_bit] = node;
        if (graph.resume_of[node] != no_node) graph.is_continuation[graph.resume_of[node]] = true;
        setSuspendBit(rowOf(graph.can_reach_suspend, graph.row_words, node), @intCast(suspend_bit));
    }
    // A back edge can carry a suspend point into a node the forward pass has already left behind, so
    // the seeds are closed under the edges.
    try closeCanReachSuspend(gpa, &graph);
    graph_transferred = true;
    return .{ .ok = graph };
}

test "a body entry or continuation the tables never recorded is a read failure" {
    const gpa = std.testing.allocator;
    var order = EmissionOrder{
        .sema = undefined,
        .body_tree = undefined,
        .gpa = gpa,
        .lowered_try_of = undefined,
    };
    defer order.deinit();
    try order.first_of.appendSlice(gpa, &.{ 0, no_node });
    try order.recorded_bodies.appendSlice(gpa, &.{ true, false });
    try std.testing.expectEqual(@as(?u32, 0), bodyEntry(&order, 0));
    try std.testing.expectEqual(@as(?u32, null), bodyEntry(&order, 1));
    try std.testing.expectEqual(@as(?u32, null), bodyEntry(&order, 2));

    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.bodies.append(gpa, .{ .owner = null, .body_kind = .block_body, .key = .none });
    try std.testing.expectEqual(@as(?u32, null), fallOffBody(undefined, &body_tree, &order, 0));
    try std.testing.expectEqual(@as(?u32, no_node), fallOffBody(undefined, &body_tree, &order, no_node));
}

/// Which rewrite handed an `alloc` address to a store. The set is closed so a new context is
/// declared here instead of appearing as a free string in one log line.
const StoreContext = enum {
    call_param,
    block_value,
    ret_store,
    spill_def,

    fn token(self: StoreContext) []const u8 {
        return switch (self) {
            .call_param => "call-param",
            .block_value => "block-value",
            .ret_store => "ret-store",
            .spill_def => "spill-def",
        };
    }
};

/// Name the context when a store the pass inserts hands an `alloc` address to a slot. A local's
/// address is frame storage in its own right, so the redirect never touches the `alloc` itself;
/// storing that address again would keep an operand the body never lays down.
fn logAllocStore(sema: *Sema, rhs: Air.Inst.Ref, context: StoreContext) void {
    const idx = rhs.toIndex() orelse return;
    if (tagOf(sema, idx) != .alloc) return;
    log.debug("store-of-alloc: context={s} inst={d} air_len={d}", .{
        context.token(), @intFromEnum(idx), sema.air_instructions.len,
    });
}

/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error path that always returns; the backend would lay that
/// path down itself, with a plain AIR `ret` the zfn ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the body tree still finds the error path it owns, and the emitter
/// lays the path down with the rest of the body.
fn lowerTries(session: *PlanSession) Zcu.SemaError!FailureOr(void) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const ip = &zcu.intern_pool;
    // No appends while a body slice is borrowed, so the tries are collected first.
    var tries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tries.deinit(gpa);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = bodyRefById(sema, body_tree, @intCast(body_id)) orelse
            return .{ .failure = decodeAirFailure("try-lower") };
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return .{ .ok = {} };
    var writer = AirWriter{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        // The appends below move the AIR arrays, so the instruction and its type are read
        // through a view taken for this try. A view captured before the loop would still point
        // at the old arrays once the first pair of stand-ins grew them (use_after_growth).
        const data = dataOf(sema, inst);
        const operand: Air.Inst.Ref = if (pointer_operand)
            airViewOf(sema).extraData(Air.TryPtr, data.ty_pl.payload).data.ptr
        else
            data.pl_op.operand;
        const result_ty = airViewOf(sema).typeOfIndex(inst, ip);
        const flag = try writer.appendInst(.{
            // Pointer operands read through is_non_err_ptr (same boolean contract as
            // is_non_err; the plain tag would hand codegen a pointer type it rejects).
            .tag = if (pointer_operand) .is_non_err_ptr else .is_non_err,
            .data = .{ .un_op = operand },
        });
        const payload = try writer.appendInst(.{
            .tag = if (pointer_operand) .unwrap_errunion_payload_ptr else .unwrap_errunion_payload,
            .data = .{ .ty_op = .{ .ty = Air.internedToRef(result_ty.toIntern()), .operand = operand } },
        });
        try plan.lowered_try_of.put(gpa, inst, .{ .flag = flag, .payload = payload });
    }
    // The stand-ins are not body members, so the shared walker is handed each candidate user
    // explicitly. A user outside every body is never emitted, and its operand is left alone.
    var walker = RefRewriter{ .sema = sema };
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (tries.items) |inst| {
        const payload = plan.lowered_try_of.get(inst).?.payload;
        for (0..live_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == inst) continue;
            // One walk answers both questions: the replacement reports whether it found the
            // instruction, so a hit rewrites the operand and a miss leaves it alone. The
            // membership pre-walk this replaced only repeated the traversal.
            const outcome = try walkInstruction(&walker, user, .{
                .replace = .{ .old = inst, .new = payload.toRef() },
            });
            if (!outcome.ok) {
                return .{ .failure = instructionFailure("operand-walk", tagOf(sema, user)) };
            }
            if (!outcome.found) {
                if (dataHoldsRef(sema, user, inst)) |word| {
                    reportMissedRef(sema, user, inst, word);
                    return .{ .failure = decodeAirFailure("try-lower") };
                }
            }
        }
    }
    return .{ .ok = {} };
}
/// Build the reverse-edge index (`UsersIndex`) with the operand walk, one walk per instruction.
/// Every placement consumer reads it -- the spill analysis, the address-flow closure, the delivery
/// placements, the parameter prologue and `emitSpills` -- so no consumer scans the body per
/// definition before this index exists.
///
/// Two checks keep that substitution honest. The walk's own unmodeled result (`ok = false`) fails: an
/// instruction whose operands the walk cannot enumerate has no edges here, and a missing edge is a
/// value that does not get its slot. The other is `missed_refs`, the per-instruction flags
/// `scanMissedRefs` recorded at plan audit: a flagged instruction names a reference its payload holds
/// and the walk does not report, so its edges are short for the same reason. That flag already
/// refuses the function there, which is what makes this check unreachable; keeping it is what keeps
/// it that way. A failed allocation is neither: `walkInstruction` carries it out as
/// `error.OutOfMemory` before `ok` is read, so it never reaches the wording above.
fn buildUsersIndex(
    sema: *Sema,
    emission_order: *const EmissionOrder,
    missed_refs: []const bool,
    index: *UsersIndex,
    gpa: std.mem.Allocator,
) Zcu.SemaError!FailureOr(void) {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    try index.reset(gpa, live_count);
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    var walker = RefReader{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        // An instruction outside the walked bodies is never emitted, so its edges cannot dangle.
        if (!emission_order.pos_of.contains(user)) continue;
        if (inst_idx < missed_refs.len and missed_refs[inst_idx]) {
            return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(tagOf(sema, user)), inst_idx,
            }) };
        }
        collected.clearRetainingCapacity();
        const outcome = try walkInstruction(&walker, user, .{ .collect = &collected });
        if (!outcome.ok) {
            log.debug("walk-unmodeled: use_inst={d}", .{inst_idx});
            return .{ .failure = instructionFailure("operand-walk", tagOf(sema, user)) };
        }
        // A user reads a definition once whatever its operand list says: the placement passes below
        // lay down one load per user, not per mention, so a repeated operand must not become a
        // repeated edge.
        for (collected.items, 0..) |def, k| {
            if (std.mem.indexOfScalar(Air.Inst.Index, collected.items[0..k], def) != null) continue;
            try index.add(gpa, def, user);
        }
    }
    return .{ .ok = {} };
}
/// Analyze the emission order and derive the spill set. A failure names a shape the shared slot
/// machinery cannot carry, so the caller reports it instead of laying down a body that reads a
/// value its resume edge does not define.
fn analyzeSpills(
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *EmissionOrder,
    graph: *SuspensionGraph,
    missed_refs: []const bool,
    spill: *SpillPlan,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const ip = &zcu.intern_pool;
    const suspend_point_count: u32 = @intCast(emission_order.suspend_points.items.len);
    // The placement passes run for containers and suspend points even when nothing spills, so the index is
    // built (and its walk checked) before the early answer below.
    if ((try buildUsersIndex(sema, emission_order, missed_refs, &emission_order.users, gpa)).failureOrNull()) |failure|
        return .{ .failure = failure };
    if (suspend_point_count == 0) return .{ .ok = {} };
    // Whether any use of this definition needs a slot. The per-definition walks below only ask
    // yes or no, so the flag is the whole of what placement consumes.
    var needs_slot = false;
    // The register-value placement event's denominator: the definitions the emission order offers
    // that have runtime bits, and the byte size of their types. What the reachability criterion
    // leaves in place is the remainder against the slots the layout records, so the two halves are
    // measured on different sides and the comparison is a reading rather than a restatement.
    var total_count: u32 = 0;
    var total_bytes: u64 = 0;
    for (emission_order.order.items) |def| {
        if (!isRegisterValue(tagOf(sema, def))) continue;
        // `def` comes straight out of the order list, and the node table is what the walk built while
        // filling that list, so a definition without a node is two of the walk's own tables
        // disagreeing -- never a program shape.
        alwaysAssert(emission_order.pos_of.contains(def), "a definition in the order list has no node", .{});
        const def_ty = view.typeOfIndex(def, ip);
        // The placement event counts only definitions with runtime bits. Zero-width ones are counted
        // nowhere because they cannot take a slot at all: `Sema.resolveValue` answers the type's one
        // possible value for any ref whose type has one, so every runtime consumer of a zero-width
        // operand is folded away while the body is built and the definition reaches this walk with no
        // users. No user means `crossesSuspend` is never asked and `needs_slot` stays false, which is
        // the invariant the admission below checks. The answer is read once here and carried, so the
        // admission checks the same measurement instead of asking the type a second time.
        const has_bits = try def_ty.hasRuntimeBitsSema(pt);
        if (has_bits) {
            total_count += 1;
            total_bytes += try def_ty.abiSizeSema(pt);
        }
        needs_slot = false;
        var user_cursor = emission_order.users.usersCursor(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            // The users index holds laid-down users only (it skips the rest), so a read outside the walk
            // is that index and the node table disagreeing. Skipping it would leave the value in a
            // register across the suspension the slot exists to survive.
            alwaysAssert(emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            // A record the emitter lays no instruction down for is not a read the slot exists for:
            // the flattening erases it, so nothing would consume the load such a slot places.
            // `placeReads` skips the same set when it places loads, and skipping here keeps the slot
            // set derived from the reads the emitted body actually performs.
            if (emitsNothing(tagOf(sema, user))) continue;
            needs_slot = needs_slot or graph.crossesSuspend(&emission_order.pos_of, def, user);
        }
        if (!needs_slot) continue;
        if (def_ty.toIntern() == .noreturn_type) return .{ .failure = decodeAirFailure("spill-type") };
        // A definition with no runtime bits cannot need state across a suspension: `Sema.resolveValue`
        // answers the type's one possible value for any ref whose type has one, so every runtime
        // consumer of a zero-width operand is folded away while the body is built and the definition
        // reaches the walk above with no users at all. `needs_slot` therefore stays false for it, and
        // nothing that passes the gate below can be zero-width. Reaching this line means a zero-width
        // definition acquired a reader -- the frontend and the walk disagreeing about what a value is,
        // which is a failed read of the body Sema handed over. The check returns the same family as
        // the other spill refusals instead of panicking on the contradiction.
        if (!has_bits) {
            return .{ .failure = decodeAirFailureFmt(
                "spill-zero-width",
                "inst={d} tag={s}",
                .{ @intFromEnum(def), @tagName(tagOf(sema, def)) },
            ) };
        }
        switch (def_ty.zigTypeTag(zcu)) {
            .int,
            .float,
            .comptime_int,
            .comptime_float,
            .bool,
            .@"enum",
            .error_set,
            .pointer,
            .optional,
            .@"union",
            .@"struct",
            .array,
            .vector,
            // An error union is an ordinary aggregate as far as slots go: the frame slot takes the
            // value's own type (the emitter derives it from `ty_of`), so store and load need no
            // shape special-casing, and the two halves are just fields. Non-scalar values have to
            // cross suspends, so the family does not need to stay out; the graduated
            // siblings (optional / union / struct / array / vector) take the same path.
            .error_union,
            => {},
            else => return .{ .failure = decodeAirFailure("spill-type") },
        }
        try spill.ty_of.put(gpa, def, def_ty);
        try spill.defs.append(gpa, def);
    }
    spill.total_count = total_count;
    spill.total_bytes = total_bytes;
    return .{ .ok = {} };
}

/// The layout analysis of one `.alloc` local: whether its storage may stay on the native stack or
/// has to move into the coroutine frame, and why. Everything that answers that question lives in
/// this namespace, because the pieces are one argument, not independent topics: a value carries an
/// address in one of a few `State`s, one use does one thing to it (`UseRole`), and the `Flow` walks
/// the derivation closure merging states and recording the first reason a promotion is needed.
/// `Placement` is the answer, `PromotionReason` the closed vocabulary the counts report.
const LocalAddress = struct {
    /// Why a local is promoted into the coroutine frame. The reason travels with the decision so the
    /// counts can say which rule costs what: a rule that blocks nothing is free, and a rule that
    /// blocks most locals is the one whose necessity is worth proving.
    const PromotionReason = enum {
        /// A suspension runs between the storage the local establishes and an access to it, so the
        /// frame is the only storage that outlives the access. The question is asked of the emitted
        /// control-flow graph, which sees both shapes: a suspension in emission order between the
        /// two, and one the loop brings around to execute between two executions of the same access.
        crosses_suspend,
        /// The address reaches a holder the closure cannot follow: a plain call or `zcall` argument,
        /// a return, a store into memory the analysis does not model, an opaque assembly block, an
        /// atomic operation, or an integer operation that loses provenance. The storage has to be
        /// where the holder looks, wherever the address went. A drive argument is not in this set: it
        /// is checked against the drive's own segment, and a later-segment use is UB under spec 6.7.
        address_escape,
        /// A cell a store delivery reads back after the continuation label. Its single write makes
        /// the read stable, but the bytes still have to outlive the suspension, and only the frame
        /// does: the stack alloca is issued once, on the drive that reached it.
        delivery_cell,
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

    /// The contents state a cell receives when `state` is stored into it. A pointer to a cell is not
    /// the cell's contents, so that shape is left to escape rather than propagated as another level.
    fn cellContent(state: State) ?State {
        return switch (state) {
            .address => .cell_address,
            .carrier => .cell_carrier,
            else => null,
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
                else => null,
            },
            .carrier => switch (b) {
                .address => .carrier,
                else => null,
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
    /// `SpawnFirstCalls` *before* this table is consulted, because the fact that makes it a borrow is
    /// the site, not the spelling.
    ///
    /// The value forms of the pointer predicates (`is_null`, `is_non_null`, `is_err`, `is_non_err`)
    /// take the tag in a register and are `observe`; their pointer forms belong to `access`, as above.
    ///
    /// A tag this table has not been taught falls through to `escape`.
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

            // Debug records name a value the flattening drops: the emitter lays no instruction down
            // for them (`emits_nothing`), so no read of the local survives.
            .dbg_var_ptr,
            .dbg_var_val,
            .dbg_arg_inline,
            => .silent,

            // The verdict depends on the tracked state, so the per-tag table below answers it: a cell
            // read derives the cell's contents, a cell store derives the cell, a payload-pointer
            // setter writes the tag and derives, and a byte copy or a published address escapes. The
            // call family is listed here for its own reason -- see the doc comment.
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
            => null,

            // Holders the closure cannot follow: a call (whose one borrow-shaped site `Flow.classify`
            // answers before this table is read), a return, an opaque asm block, the atomic family, a
            // switch whose operand this pass does not model, and a try pointer lowering left in place.
            // A reader with no site information -- the post-emission assertion -- therefore reads the
            // family's fail-closed answer straight out of this table, without a second predicate.
            .call,
            .call_always_tail,
            .call_never_tail,
            .call_never_inline,
            .z_call,
            .ret,
            .ret_safe,
            .ret_load,
            .assembly,
            .atomic_load,
            .atomic_store_unordered,
            .atomic_store_monotonic,
            .atomic_store_release,
            .atomic_store_seq_cst,
            .atomic_rmw,
            .cmpxchg_weak,
            .cmpxchg_strong,
            .switch_br,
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
    fn escapesByTag(tag: Air.Inst.Tag) bool {
        const role = useRole(tag) orelse return false;
        return role == .escape;
    }

    /// The first-drive call of every `z_spawn` in the emission order. A spawn site's user arguments
    /// are operands of the `.call` Sema emitted as the first drive, and that call is a body member
    /// until `expandSpawn` replaces it (which happens after the placement), so the users index already
    /// reports them. This set is what lets `classify` tell a drive argument -- valid for the synchronous
    /// drive, so only the segment test applies -- from an ordinary call argument, which escapes.
    const SpawnFirstCalls = struct {
        calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

        fn collect(self: *SpawnFirstCalls, sema: *Sema, emission_order: *const EmissionOrder) Zcu.SemaError!void {
            const gpa = sema.gpa;
            const tags = sema.air_instructions.items(.tag);
            const datas = sema.air_instructions.items(.data);
            for (emission_order.order.items) |inst| {
                if (tags[@intFromEnum(inst)] != .z_spawn) continue;
                const spawn = airViewOf(sema).extraData(
                    Air.ZSpawn,
                    datas[@intFromEnum(inst)].ty_pl.payload,
                ).data;
                const first_call = spawn.first_call.toIndexAllowNone() orelse continue;
                try self.calls.put(gpa, first_call, {});
            }
        }

        fn deinit(self: *SpawnFirstCalls, gpa: std.mem.Allocator) void {
            self.calls.deinit(gpa);
        }

        fn contains(self: *const SpawnFirstCalls, inst: Air.Inst.Index) bool {
            return self.calls.contains(inst);
        }
    };

    /// Walk the address derivations of one local and decide whether every storage access stays in the
    /// local's segment. The closure is a worklist over the reverse-edge index; a value is queued when it
    /// first becomes tracked, and a use is classified against the tracked operand that reached it. The
    /// spawn first-call set is decoded once and shared by every local's flow.
    /// Unknown shapes and every role the table cannot name fall back to `escape`: this analysis can only
    /// cost frame bytes, never leave a stack address a later segment can read.
    const Flow = struct {
        sema: *Sema,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        spawn_first_calls: *const SpawnFirstCalls,
        walker: *RefReader,
        local_inst: Air.Inst.Index,
        states: std.AutoHashMapUnmanaged(Air.Inst.Index, State) = .empty,
        worklist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        fired: std.EnumSet(PromotionReason) = .initEmpty(),
        first_reason: ?PromotionReason = null,
        first_use: ?u32 = null,

        fn init(
            sema: *Sema,
            emission_order: *const EmissionOrder,
            graph: *SuspensionGraph,
            spawn_first_calls: *const SpawnFirstCalls,
            walker: *RefReader,
            local_inst: Air.Inst.Index,
        ) Zcu.SemaError!Flow {
            var flow = Flow{
                .sema = sema,
                .emission_order = emission_order,
                .graph = graph,
                .spawn_first_calls = spawn_first_calls,
                .walker = walker,
                .local_inst = local_inst,
            };
            try flow.states.put(sema.gpa, local_inst, .address);
            try flow.worklist.append(sema.gpa, local_inst);
            return flow;
        }

        fn deinit(self: *Flow) void {
            self.states.deinit(self.sema.gpa);
            self.worklist.deinit(self.sema.gpa);
            self.collected.deinit(self.sema.gpa);
        }

        /// Record one rule hit. The reported reason is the first use by instruction index; an escape
        /// wins a tie because it moves the local into the frame without any crossing question.
        fn note(self: *Flow, reason: PromotionReason, use_inst: Air.Inst.Index) void {
            self.fired.insert(reason);
            const use_index: u32 = @intFromEnum(use_inst);
            const replace = if (self.first_use) |first| blk: {
                if (use_index < first) break :blk true;
                if (use_index > first) break :blk false;
                break :blk self.first_reason != .address_escape and reason == .address_escape;
            } else true;
            if (replace) {
                self.first_reason = reason;
                self.first_use = use_index;
            }
        }

        /// Note the `crosses_suspend` verdict for one storage access, when the graph separates the use
        /// from the allocation. The local's storage is established where the allocation runs, and an
        /// allocation that runs again -- a loop body re-executing it -- gives its own fresh storage,
        /// which is why the graph query starts there and cuts every path that comes back through it.
        fn noteCrossesSuspend(self: *Flow, use_inst: Air.Inst.Index) void {
            // Every caller hands in an instruction the recording laid down: the order list itself, or a
            // reader the users index reported (that index only holds laid-down users). A miss means the
            // body collection and the recording disagree, which is an internal invariant break, not a shape
            // whose storage should be promoted.
            if (!self.emission_order.pos_of.contains(use_inst)) {
                abortCompilation("local address flow saw a use outside the emission order: inst={d}", .{
                    @intFromEnum(use_inst),
                });
            }
            if (liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .local, self.local_inst, use_inst))
                self.note(.crosses_suspend, use_inst);
        }

        fn merge(self: *Flow, result: Air.Inst.Index, state: State) Zcu.SemaError!void {
            if (self.states.get(result)) |existing| {
                const joined = joinState(existing, state) orelse {
                    // The paths disagree in a way the lattice cannot represent, so the value may be read
                    // as either shape and the local has to be where every holder looks. The placement
                    // reason stays `address_escape` (the log schema's closed vocabulary); this event
                    // names the actual cause, so a real publication and a join that fell back are
                    // distinguishable in the transcript.
                    log.debug("local-state-join: inst={d} existing={s} incoming={s}", .{
                        @intFromEnum(result), @tagName(existing), @tagName(state),
                    });
                    self.note(.address_escape, result);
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
            const outcome = try walkInstruction(self.walker, user, .{ .collect = &self.collected });
            // `buildUsersIndex` refuses the whole body when this walk cannot read an instruction, so a
            // reader the index reported cannot fail here. Degrading to a bare address would claim the
            // local's isolation is unproven in a direction the analysis cannot justify; the invariant
            // break is loud instead.
            if (!outcome.ok) {
                abortCompilation("operand walk refused a reader the users index reported: tag={s}", .{
                    @tagName(tagOf(self.sema, user)),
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
            const tag = tagOf(self.sema, user);
            // `tracked` comes from the worklist, and every worklist entry is put there by `init` or `merge`
            // after its state was recorded, so a miss means this analysis lost its own table. The old
            // fallback answered "this use neither accesses nor escapes" -- and an unrecorded address read
            // was then left on the stack, which a resume reads as the previous segment's storage.
            const tracked_state = self.states.get(tracked) orelse abortCompilation(
                "local address flow lost the state of a tracked use: inst={d} use_inst={d}",
                .{ @intFromEnum(tracked), @intFromEnum(user) },
            );
            // The site before the tag: a spawn's first drive borrows the addresses its user arguments
            // hold for exactly that drive, and `SpawnFirstCalls` holds the call instructions that are
            // one. Every other call keeps the table's `escape`.
            if (self.spawn_first_calls.contains(user)) return .borrow;
            if (useRole(tag)) |role| return role;
            switch (tag) {
                // A branch hands its operand to the block, and the block's result is what every later
                // consumer names: the address travels through a value the analysis still follows, and the
                // reads of that result are classified like any other. Writing the block's result slot is
                // not a memory access here -- the slot is how the value moves, not where the local lives.
                .br => {
                    const branch = dataOf(self.sema, user).br;
                    if (!refIs(branch.operand, tracked)) return .silent;
                    return .{ .derive = .{ .state = tracked_state, .target = branch.block_inst } };
                },

                .load => {
                    return switch (tracked_state) {
                        .address => .access,
                        .carrier => .escape,
                        .cell_address => .{ .derive = .{ .state = .address } },
                        .cell_carrier => .{ .derive = .{ .state = .carrier } },
                    };
                },
                .ptr_elem_val, .slice_elem_val => {
                    const bin = dataOf(self.sema, user).bin_op;
                    if (refIs(bin.lhs, tracked)) {
                        return switch (tracked_state) {
                            .cell_address => .{ .derive = .{ .state = .address } },
                            .cell_carrier => .{ .derive = .{ .state = .carrier } },
                            else => .access,
                        };
                    }
                    if (refIs(bin.rhs, tracked)) return .escape;
                    return .silent;
                },
                .store, .store_safe => {
                    const bin = dataOf(self.sema, user).bin_op;
                    if (refIs(bin.lhs, tracked)) return .access;
                    if (!refIs(bin.rhs, tracked)) return .silent;
                    const dest = bin.lhs.toIndexAllowNone() orelse return .escape;
                    if (dest == self.local_inst) return .escape;
                    if (tagOf(self.sema, dest) != .alloc) return .escape;
                    const content = cellContent(tracked_state) orelse return .escape;
                    return .{ .derive = .{ .state = content, .target = dest } };
                },
                .memset, .memset_safe, .memcpy, .memmove => {
                    const bin = dataOf(self.sema, user).bin_op;
                    if (refIs(bin.lhs, tracked) or refIs(bin.rhs, tracked)) {
                        // `classify` runs once per tracked instruction, so when both operands are tracked
                        // the lhs answer below does not hide the rhs: the source value's own flow
                        // classifies this instruction again with the source as `tracked`, and that call
                        // is the one that can report the byte copy's escape.
                        //
                        // The destination is an access. `memset`'s rhs is a value, and a pointer
                        // hidden in that value is being written into memory, which is an escape.
                        if (tag == .memset or tag == .memset_safe) {
                            if (refIs(bin.rhs, tracked)) return .escape;
                            return .access;
                        }
                        // A memory cell's contents are not modeled across a byte copy: moving them
                        // could put the address in a holder the closure never sees.
                        if (tracked_state == .cell_address or tracked_state == .cell_carrier) {
                            return .escape;
                        }
                        return .access;
                    }
                    return .silent;
                },
                .vector_store_elem => {
                    const vector_ptr = dataOf(self.sema, user).vector_store_elem.vector_ptr;
                    if (refIs(vector_ptr, tracked)) return .access;
                    return .escape;
                },
                .set_union_tag => {
                    const bin = dataOf(self.sema, user).bin_op;
                    if (refIs(bin.lhs, tracked)) return .access;
                    if (refIs(bin.rhs, tracked)) return .escape;
                    return .silent;
                },

                .ptr_add, .ptr_sub, .ptr_elem_ptr, .slice_elem_ptr, .slice => {
                    const bin = airViewOf(self.sema).extraData(Air.Bin, dataOf(self.sema, user).ty_pl.payload).data;
                    if (refIs(bin.lhs, tracked)) {
                        if (tag == .slice) {
                            if (tracked_state == .cell_address or tracked_state == .cell_carrier) {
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
                    const field = airViewOf(self.sema).extraData(
                        Air.StructField,
                        dataOf(self.sema, user).ty_pl.payload,
                    ).data;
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
                    if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                },
                .field_parent_ptr => {
                    const field = airViewOf(self.sema).extraData(
                        Air.FieldParentPtr,
                        dataOf(self.sema, user).ty_pl.payload,
                    ).data;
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
                    if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                    // The two payload setters also write the tag, which is a storage access; the
                    // segment question is the one an access asks, and a derivation asks it too, so the
                    // single `derive` verdict covers both and the write needs no second answer.
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                },
                .wrap_optional, .wrap_errunion_payload, .wrap_errunion_err => {
                    if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                    if (tracked_state == .cell_address or tracked_state == .cell_carrier) return .escape;
                    return .{ .derive = .{ .state = .carrier } };
                },
                .array_to_slice => {
                    if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                    if (tracked_state == .cell_address or tracked_state == .cell_carrier) return .escape;
                    return .{ .derive = .{ .state = .carrier } };
                },
                .bitcast, .addrspace_cast => {
                    if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                    return .{ .derive = .{ .state = tracked_state } };
                },
                .aggregate_init, .union_init => {
                    const state = try self.trackedOperandState(user) orelse return .escape;
                    if (state == .cell_address or state == .cell_carrier) return .escape;
                    return .{ .derive = .{ .state = .carrier } };
                },
                .array_elem_val => {
                    const bin = dataOf(self.sema, user).bin_op;
                    if (refIs(bin.lhs, tracked)) return .{ .derive = .{ .state = .address } };
                    if (refIs(bin.rhs, tracked)) return .escape;
                    return .silent;
                },
                .select => {
                    const state = try self.trackedOperandState(user) orelse return .escape;
                    if (state == .cell_address or state == .cell_carrier) return .escape;
                    return .{ .derive = .{ .state = .address } };
                },

                // `useRole` returned `null` for this tag, so the per-tag table owes it an answer: a
                // miss means the two tables disagree, which is an internal break, not a shape. A tag
                // `useRole` has not been taught is `escape` there and never gets here.
                else => abortCompilation("local address flow has no detail for a derived tag: tag={s}", .{
                    @tagName(tag),
                }),
            }
        }

        fn solve(self: *Flow) Zcu.SemaError!void {
            var cursor: usize = 0;
            while (cursor < self.worklist.items.len) : (cursor += 1) {
                const tracked = self.worklist.items[cursor];
                var users = self.emission_order.users.usersCursor(tracked);
                while (users.next()) |user| {
                    // The verdict is exhaustive by construction: one union member per use, so the four
                    // read roles are one arm instead of four flags that could disagree.
                    switch (try self.classify(tracked, user)) {
                        // A dropped record lays no instruction down: nothing can cross it.
                        .silent => {},
                        // A holder the closure cannot follow frames the local without asking the
                        // segment question: the address is where the holder will look for it.
                        .escape => self.note(.address_escape, user),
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

        /// Return the placement the closure reached: `.stack` when no rule held, `.frame` with the first
        /// reported reason otherwise. The reason is the first use by instruction index; an escape wins a
        /// tie because it moves the local into the frame without any crossing question (see `note`).
        fn decide(self: *Flow) LocalAddress.Placement {
            const reason = self.first_reason orelse return .stack;
            var fired_it = self.fired.iterator();
            while (fired_it.next()) |hidden| {
                if (hidden == reason) continue;
                log.debug("local-promotion-also: inst={d} reason={s} also_reason={s}", .{
                    @intFromEnum(self.local_inst), @tagName(reason), @tagName(hidden),
                });
            }
            return .{ .frame = reason };
        }
    };

    /// Place a local: `.stack` when the address-flow closure finds no reason to promote it, `.frame`
    /// with the reason otherwise.
    ///
    /// The decision is the address-flow closure above: every storage access reached from the local has to
    /// share one segment with the storage the allocation establishes, and every other role either derives
    /// another address/carrier or escapes to a holder the analysis cannot follow. A missed promotion
    /// leaves a stack address a resumed segment can read, so the classification table fails closed.
    fn decidePlacement(
        sema: *Sema,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        spawn_first_calls: *const SpawnFirstCalls,
        walker: *RefReader,
        local_inst: Air.Inst.Index,
        delivery_cell: bool,
    ) Zcu.SemaError!LocalAddress.Placement {
        // `local_insts` is collected from the body tree, and a successful recording covers every member of
        // every body it collects: main, each cleanup body, and each container child. A miss means the
        // collection and the recording disagree, so fail loudly instead of framing the local for a
        // reason the analysis cannot name.
        if (!emission_order.pos_of.contains(local_inst)) {
            abortCompilation("an alloc collected from a body is outside the emission order: inst={d}", .{
                @intFromEnum(local_inst),
            });
        }
        var flow = try Flow.init(sema, emission_order, graph, spawn_first_calls, walker, local_inst);
        defer flow.deinit();
        // The delivery re-reads this cell after the continuation label, which is an access the
        // source does not have: a suspended read that a resumed segment performs, exactly the shape
        // the crossing rule exists for. Noting it at the allocation makes it the first reason, and
        // that is right -- without the delivery there would be no reason at all.
        if (delivery_cell) flow.note(.delivery_cell, local_inst);
        try flow.solve();
        return flow.decide();
    }
};

test "the local use role table separates pointer predicates from value predicates" {
    // `*?T => bool` and `*E!T => bool` read the tag through the operand, so they are accesses.
    // The value forms take the tag in a register and observe no storage. Lumping the two lists
    // together is the classification mistake that leaves a later-segment tag read on the stack,
    // and it is invisible to the corpus whenever a sibling payload-pointer derivation happens to
    // cover the same crossing.
    for ([_]Air.Inst.Tag{ .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .access), LocalAddress.useRole(tag));
    }
    // The borrow contract is what lets a same-segment spawn argument keep its stack home.
    for ([_]Air.Inst.Tag{ .z_spawn, .z_resume, .z_cancel }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .borrow), LocalAddress.useRole(tag));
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
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .observe), LocalAddress.useRole(tag));
    }
    // A carrier field that is not the address is not an observation: `slice_len` reads the length
    // and `get_union_tag` the tag out of the aggregate the address travels in. Neither reads the
    // bits, so neither belongs with the compares -- but the value must still be the declaring
    // segment's, so the role asks the same segment question.
    for ([_]Air.Inst.Tag{ .slice_len, .get_union_tag }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .carrier_field), LocalAddress.useRole(tag));
    }
    // A dropped debug record reads nothing: the emitter lays no instruction down for it.
    for ([_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .silent), LocalAddress.useRole(tag));
    }
    // The table is total over the enum; a tag added upstream lands on the `else` (escape) branch
    // instead of being silently unclassified.
    for (std.enums.values(Air.Inst.Tag)) |tag| _ = LocalAddress.useRole(tag);
}

test "the call family is an escape in the table and a borrow only at a spawn's first drive" {
    // The verdict for a call is a property of its *site*: an ordinary call hands the address to a
    // holder the closure cannot follow, while a `@spawn`'s first drive borrows it for that drive.
    // The table therefore answers `escape` for the whole family -- the fail-closed answer, and the
    // one the post-emission assertion reads without needing a site -- and `Flow.classify` answers
    // `borrow` for a call `SpawnFirstCalls` names before the table is consulted.
    //
    // Two failure modes are worth naming. A call spelling added upstream and filed nowhere lands on
    // the `else` arm, which is also `escape`, so the assertion stays sound but the borrow site would
    // be lost for that spelling; a spelling filed as `null` would reach the per-tag table, which has
    // no call arm, and abort. Both are why the family is one list in the escape group.
    for ([_]Air.Inst.Tag{ .call, .call_always_tail, .call_never_tail, .call_never_inline }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .escape), LocalAddress.useRole(tag));
    }
    // The neighbor that is easy to confuse with this family: `z_call` is the caller-side suspension
    // and escapes on its own, with no borrow-shaped site at all.
    try std.testing.expectEqual(@as(?LocalAddress.UseRole, .escape), LocalAddress.useRole(.z_call));
    // Every tag whose verdict depends on the tracked state answers `null` here; the per-tag table
    // owns those. This is the one shape the two halves share, so it is pinned.
    for ([_]Air.Inst.Tag{ .load, .store, .br, .ptr_add, .aggregate_init, .select }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, null), LocalAddress.useRole(tag));
    }
}

/// Whether every read of a z instruction's result stays in the segment that produces it, so that no
/// suspension ever stands between the value and a read of it. Both kinds of z instruction that carry
/// a result use it: a call site's callee writes the result in the segment that resumes past the z
/// instruction, and a yield's resume value save stores the `.resuming` payload's value into its slot in that
/// same segment, so in both cases the reads are the caller's own uses and no later write reaches the
/// slot.
///
/// The z instruction is a suspend point, so its live range starts at the continuation; the graph query
/// knows that, and it also knows about the read a loop carries back, which the read's emission position
/// alone cannot show. Only a read the users index recorded counts: the index holds the laid-down
/// instructions and their operand edges, so a superseded Sema index and a reader the walk cannot
/// enumerate have no edge and cannot move the value into the frame.
fn zInstResultReadsStayInSegment(
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    z_inst: Air.Inst.Index,
) bool {
    // Both callers hand in an instruction their own body-tree scans produced (`call_result_slot_requests`
    // and `yield_slot_requests`), and a successful recording covers every member of every body it
    // collects. A miss is therefore the collection and the recording disagreeing, not a shape: answering
    // `false` would put the value in a frame slot the correct answer may not need, and would leave the
    // inconsistency that produced it silently in place.
    if (!emission_order.pos_of.contains(z_inst)) {
        abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
            @intFromEnum(z_inst),
        });
    }
    var users = emission_order.users.usersCursor(z_inst);
    while (users.next()) |user| {
        if (user == z_inst) continue;
        // A record the emitter lays no instruction down for reads nothing, so it cannot move the
        // value out of the segment that delivers it. Asking the same set here that `analyzeSpills`
        // and `placeReads` ask keeps the five placement sites agreeing on what a reader is: a value
        // held in the frame for a dropped record would take a slot no emitted instruction reads.
        if (emitsNothing(tagOf(emission_order.sema, user))) continue;
        // The result is delivered by the segment that resumes past the z instruction, and the reads
        // that share that segment never see a suspension between the two. A read a loop carries back
        // does, even though it is written down in this same segment: the z instruction's own earlier
        // execution is what wrote the slot the read finds.
        if (liveAcrossSuspend(graph, &emission_order.pos_of, .z_inst, z_inst, user)) return false;
    }
    return true;
}

/// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
/// check is an exact comparison rather than a scan of the instruction words, because an unrelated
/// instruction holding the same integer would otherwise cost the container its stack placement.
fn brNamesContainer(tag: Air.Inst.Tag, data: Air.Inst.Data, block_inst: Air.Inst.Index) bool {
    if (tag != .br) return false;
    const br_data = data.br;
    if (br_data.block_inst == block_inst) return true;
    const operand_inst = br_data.operand.toIndexAllowNone() orelse return false;
    return operand_inst == block_inst;
}

test "a br names a container through its target or its operand, and nothing else does" {
    const container: Air.Inst.Index = @enumFromInt(7);
    const other: Air.Inst.Index = @enumFromInt(9);

    // The delivery: the branch targets the container, so it writes the container's slot.
    try std.testing.expect(brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = container, .operand = other.toRef() } },
        container,
    ));
    // A branch carrying the container's value reads it.
    try std.testing.expect(brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = container.toRef() } },
        container,
    ));
    // An unrelated branch must not count: counting it would promote the slot into the frame.
    try std.testing.expect(!brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = other.toRef() } },
        container,
    ));
    // A comptime operand carries no index to compare.
    try std.testing.expect(!brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = .none } },
        container,
    ));
    // Only branches are considered at all.
    try std.testing.expect(!brNamesContainer(
        .block,
        .{ .br = .{ .block_inst = container, .operand = .none } },
        container,
    ));
}

/// Whether a value container's slot can live on the native stack instead of in the frame. The slot
/// is written by the delivery -- the `br` that breaks out of the container, or a call site that hands
/// the callee the container's pointer and so writes it in the segment that resumes the body past the
/// z instruction -- and read by the container's consumers. A read a suspension separates from a
/// delivery reads storage that no longer exists, so every read has to share one segment with every
/// delivery. The deliveries are not compared with each other: they sit in arms that exclude one
/// another, only one of them executes, and a read only has to share a segment with the one that did.
///
/// Anchoring the query on the deliveries is what makes its answer the right one. A delivery that runs
/// again writes the slot again, so a path that comes back around through it delivers the value the
/// read is after; a *read* that runs again establishes nothing, so anchoring on one would hide the
/// crossing a loop creates. The container instruction is not an anchor either: it is the header
/// standing before the body that breaks out of it, and it never writes the slot.
fn valueContainerReadsStayInSegment(
    sema: *Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    call_result_target: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget),
    container_inst: Air.Inst.Index,
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    var deliveries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer deliveries.deinit(gpa);
    var reads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer reads.deinit(gpa);
    // The operand index is the read side: every laid-down instruction whose operand walk names the
    // container. A lowered-try stand-in reads like a member; a superseded Sema index has no edge.
    var users = emission_order.users.usersCursor(container_inst);
    while (users.next()) |user| {
        if (user == container_inst) continue;
        // Same filter, same reason as `zInstResultReadsStayInSegment`: a dropped record is not a
        // reader the slot exists for.
        if (emitsNothing(tagOf(sema, user))) continue;
        try reads.append(gpa, user);
    }
    // The target index is the delivery side: writing the container's slot by branching to it is not
    // an operand read, so the users index cannot report it.
    if (emission_order.branches_of.get(container_inst)) |brs| {
        for (brs.items) |br| {
            // A branch that also carries the container's value is a read the index above already
            // holds; only the target-only shape is a delivery.
            if (dataOf(sema, br).br.operand.toIndexAllowNone()) |operand_inst| {
                if (operand_inst == container_inst) continue;
            }
            alwaysAssert(
                brNamesContainer(.br, dataOf(sema, br), container_inst),
                "container target index entry does not name the container",
                .{},
            );
            try deliveries.append(gpa, br);
        }
    }
    var call_result_target_it = call_result_target.iterator();
    while (call_result_target_it.next()) |entry| {
        const targets_container = switch (entry.value_ptr.*) {
            .container => |container| container == container_inst,
            else => false,
        };
        if (!targets_container) continue;
        try deliveries.append(gpa, entry.key_ptr.*);
    }
    for (deliveries.items) |delivery| {
        for (reads.items) |read| {
            if (liveAcrossSuspend(graph, &emission_order.pos_of, .container, delivery, read)) return false;
        }
    }
    // A container no delivery writes has no segment this pass can anchor on, so its reads are compared
    // with each other: the segment a read executes in has to be the segment the value exists in,
    // whoever wrote it. Only that shape takes this arm. A container that does have deliveries has had
    // every delivery/read pair answered above, which is the whole question -- running this comparison
    // as well would re-anchor on `reads.items[0]`, an arbitrary read with no claim to represent the
    // segment the value lives in, and its answer would then overrule the one the deliveries gave.
    //
    // The arm is a guard rather than an observation: every container collected into
    // `PlanTables.value_containers` is a `block`, a `loop` or a `dbg_inline_block` with a value, and
    // such a value is produced only by the `br` that breaks out of the container, which is a delivery
    // (or by a call site that hands the callee the container's pointer, which is one too). A
    // collection rule that grew past those three tags would be the first shape to reach it.
    if (deliveries.items.len == 0 and reads.items.len > 1) {
        for (reads.items[1..]) |read| {
            if (!graph.isSameSegment(&emission_order.pos_of, reads.items[0], read)) return false;
        }
    }
    return true;
}

/// Byte count of an `Air.Inst.Data` payload. Every member of that union fits in these bytes, which the
/// comptime check below pins; in safety builds the compiler appends a secret tag after the payload, so
/// a scan bounded only by the value's size would reach bytes no member uses. Those bytes are the tag's,
/// they hold values that have nothing to do with the instruction, and they exist only in safety builds
/// -- which is why the cross-check below is bounded by the payload rather than by the value's size.
/// Payloads longer than the union live in `air_extra`, where the visitor's own paths are the only
/// reader. Being inside the payload is not enough on its own: a tag activates one member of the
/// union, and the bytes outside that member belong to whatever instruction used this slot before, so
/// the reference scans read the window `PayloadWindow.of` returns rather than these bytes.
/// The table is indexed by tag value, and `Air.Inst.Tag` must stay dense for that (checked below).
const PayloadWindow = struct {
    /// The full payload every tag's member fits inside. The `Air.Inst.Data` union stores no member
    /// wider than this, asserted by the comptime block below.
    const bytes: usize = 8;

    /// Tags whose `Air.Inst.Data` member is narrower than the payload window. A scan that reads the whole
    /// payload instead reaches bytes the instruction never wrote - the reused instruction array still
    /// holds another instruction's payload there, and a leftover can decode as a live reference, which
    /// is indistinguishable from a member the operand walk does not enumerate. The member is the tag's
    /// own statement in `Air.zig` ("Uses the `X` field."), and `work/tools/gates/check-air-data-lockstep.py`
    /// re-derives this list from that file, compares it with the member the operand walk consults, and
    /// fails when either drifts. A tag missing here keeps the full window, so an upstream tag this table
    /// has not been taught cannot narrow a scan. Undocumented tags adjudicated by reading the
    /// writer live in `code_cited` below.
    const narrow = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
        .{ .tag = .repeat, .member = "repeat" },
        .{ .tag = .ret_addr, .member = "no_op" },
        .{ .tag = .frame_addr, .member = "no_op" },
        .{ .tag = .alloc, .member = "ty" },
        .{ .tag = .ret_ptr, .member = "ty" },
        .{ .tag = .c_va_start, .member = "ty" },
        .{ .tag = .sqrt, .member = "un_op" },
        .{ .tag = .sin, .member = "un_op" },
        .{ .tag = .cos, .member = "un_op" },
        .{ .tag = .tan, .member = "un_op" },
        .{ .tag = .exp, .member = "un_op" },
        .{ .tag = .exp2, .member = "un_op" },
        .{ .tag = .log, .member = "un_op" },
        .{ .tag = .log2, .member = "un_op" },
        .{ .tag = .log10, .member = "un_op" },
        .{ .tag = .floor, .member = "un_op" },
        .{ .tag = .ceil, .member = "un_op" },
        .{ .tag = .round, .member = "un_op" },
        .{ .tag = .trunc_float, .member = "un_op" },
        .{ .tag = .neg, .member = "un_op" },
        .{ .tag = .is_null, .member = "un_op" },
        .{ .tag = .is_non_null, .member = "un_op" },
        .{ .tag = .is_null_ptr, .member = "un_op" },
        .{ .tag = .is_non_null_ptr, .member = "un_op" },
        .{ .tag = .is_err, .member = "un_op" },
        .{ .tag = .is_non_err, .member = "un_op" },
        .{ .tag = .is_err_ptr, .member = "un_op" },
        .{ .tag = .is_non_err_ptr, .member = "un_op" },
        .{ .tag = .ret, .member = "un_op" },
        .{ .tag = .ret_load, .member = "un_op" },
        .{ .tag = .is_named_enum_value, .member = "un_op" },
        .{ .tag = .tag_name, .member = "un_op" },
        .{ .tag = .error_name, .member = "un_op" },
        .{ .tag = .cmp_lt_errors_len, .member = "un_op" },
        .{ .tag = .c_va_end, .member = "un_op" },
    };

    /// Tags Air.zig leaves undocumented, adjudicated by reading the writer instead of the docs
    /// (all 44 undocumented tags read 2026-09-23; 8 narrow, 36 exactly the full payload and
    /// needing no row). Each row cites its construction site; the gate pins the rows (narrow
    /// member, still undocumented, writer-site comment present, present walker arm agrees).
    /// A writer change needs a re-audit of the cited site.
    const code_cited = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
        .{ .tag = .breakpoint, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .trap, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .unreach, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .dbg_empty_stmt, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .neg_optimized, .member = "un_op" }, // writer: addUnOp shared with neg, Sema.zig
        .{ .tag = .ret_safe, .member = "un_op" }, // writer: addUnOp shared with ret, Sema.zig
        .{ .tag = .set_err_return_trace, .member = "un_op" }, // writer: addUnOp, Sema.zig
        .{ .tag = .err_return_trace, .member = "ty" }, // writer: addTy, Sema.zig
    };

    /// Payload window the reference scans may read per tag: the size of the member the tag activates,
    /// taken from reflection rather than from a copied number, and the full payload for every tag the
    /// narrow list does not name.
    const table = blk: {
        var windows: [TagSets.count]u8 = @splat(@intCast(bytes));
        for (narrow) |narrow_row| {
            windows[@intFromEnum(narrow_row.tag)] = @intCast(@sizeOf(@FieldType(Air.Inst.Data, narrow_row.member)));
        }
        for (code_cited) |cited| {
            windows[@intFromEnum(cited.tag)] = @intCast(@sizeOf(@FieldType(Air.Inst.Data, cited.member)));
        }
        break :blk windows;
    };

    /// Payload bytes the reference scans may read for `tag`, clamped to the bytes the union stores.
    fn of(tag: Air.Inst.Tag, available: usize) usize {
        return @min(available, table[@intFromEnum(tag)]);
    }
};

comptime {
    // The window table is indexed by tag value, so a sparse upstream enum would index out of bounds.
    // The member count itself is pinned by the tag-set audit above, which stops the build on a tag
    // `Air.Inst.Tag` gains upstream.
    for (@typeInfo(Air.Inst.Tag).@"enum".fields, 0..) |tag_field, i| {
        if (tag_field.value != i) {
            @compileError("Air.Inst.Tag is not dense: the payload window table indexes by tag value");
        }
    }
}

comptime {
    for (@typeInfo(Air.Inst.Data).@"union".fields) |field| {
        if (@sizeOf(field.type) > PayloadWindow.bytes) {
            @compileError("an Air.Inst.Data member is larger than the reference cross-check's bound");
        }
    }
}

/// Cross-check for the visitor's table: the needle is the exact encoding of a reference
/// (`Air.Inst.Ref.toRef`, bit 31 set), so a real reference always matches and a coincidence never
/// does. A hit names the instruction whose reference the visitor does not enumerate, which is the one
/// question a scan for a bare index cannot answer. Every caller treats a hit as an internal
/// invariant break: it reports it and takes the conservative action for its own rule (keep the local
/// in the frame, refuse the body), so a hit never admits a placement. The step is the alignment of
/// a `Ref`, because a match stitched from the tail of one field and the head of the next is what a
/// ReleaseFast-shaped body produced once.
///
/// Reachability: a hit means the payload holds a reference the operand walk does not report, which
/// is exactly what `scanMissedRefs` records, and building the users index refuses on every
/// flagged instruction inside a walked body. Callers therefore check the instruction's flag first:
/// what reaches the probe is flagged material outside the walked bodies (never emitted) at most,
/// and the probe stays target-specific there instead of trusting the coarser flag.
fn dataHoldsRef(sema: *const Sema, user: Air.Inst.Index, target: Air.Inst.Index) ?u8 {
    const data = &sema.air_instructions.items(.data)[@intFromEnum(user)];
    const bytes = std.mem.asBytes(data);
    const payload_len = PayloadWindow.of(tagOf(sema, user), bytes.len);
    const needle: [4]u8 = @bitCast(@as(u32, @intFromEnum(target.toRef())));
    if (payload_len < needle.len) return null;
    var offset: usize = 0;
    // Only the naturally aligned offsets can hold a `Ref`: every member of `Air.Inst.Data` is an
    // ordinary struct or scalar, so a `Ref` field sits at a multiple of its own alignment, and no
    // member is packed or declared `align(1)`. Scanning every byte offset would instead accept a
    // match stitched from the tail of one field and the head of the next, which is what a loop with
    // many locals produced once its AIR was built for ReleaseFast.
    while (offset + needle.len <= payload_len) : (offset += @alignOf(Air.Inst.Ref)) {
        if (std.mem.eql(u8, bytes[offset..][0..needle.len], &needle)) return @intCast(offset);
    }
    return null;
}

/// Report a reference the operand walk did not enumerate. The walk's answer is what the promotion,
/// liveness and spill rules decide on, so a hit is an internal invariant break: the caller takes its
/// conservative action on the same hit, and this reports it. The level is `err` rather than `warn`
/// because the compiler's own log level is `.err` in a ReleaseSmall build, where a warning is
/// dropped; staying quiet about a break is the one outcome this family of checks exists to prevent.
fn reportMissedRef(
    sema: *const Sema,
    user: Air.Inst.Index,
    target: Air.Inst.Index,
    payload_offset: u8,
) void {
    log.err("operand-walk-miss: use_inst={d} use_tag={s} target_inst={d} payload_offset={d}", .{
        @intFromEnum(user), @tagName(tagOf(sema, user)), @intFromEnum(target), payload_offset,
    });
}

/// One read-only pass over the instructions, flagging the ones whose payload names a reference the
/// operand walk does not report. The scan reads the window `PayloadWindow.of` allows, so every
/// word it asks about lies inside the member the tag activates; each naturally aligned word of that
/// window is decoded with Air's own ref encoding, and asking the walk about that candidate is what
/// separates a real miss from a coincidence: an interned type or constant fails the decoding, and a
/// word no member writes is not read at all. The two checking families read the walk's answer as a
/// check, so a flagged instruction makes that check unsound and they refuse instead of trusting it.
fn scanMissedRefs(sema: *Sema, gpa: std.mem.Allocator) Zcu.SemaError![]bool {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    const missed_ref_flags = try gpa.alloc(bool, live_count);
    errdefer gpa.free(missed_ref_flags);
    @memset(missed_ref_flags, false);
    const datas = sema.air_instructions.items(.data);
    var walker = RefReader{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        const bytes = std.mem.asBytes(&datas[inst_idx]);
        const payload_len = PayloadWindow.of(tagOf(sema, user), bytes.len);
        var offset: usize = 0;
        while (offset + @sizeOf(Air.Inst.Ref) <= payload_len) : (offset += @alignOf(Air.Inst.Ref)) {
            const raw = std.mem.bytesToValue(u32, bytes[offset..][0..@sizeOf(Air.Inst.Ref)]);
            const target = @as(Air.Inst.Ref, @enumFromInt(raw)).toIndexAllowNone() orelse continue;
            if (@intFromEnum(target) >= live_count) continue;
            const found = try walkInstruction(&walker, user, .{ .find = target });
            if (!found.ok or found.found) continue;
            missed_ref_flags[inst_idx] = true;
            reportMissedRef(sema, user, target, @intCast(offset));
        }
    }
    return missed_ref_flags;
}

// ==== Plan build and audit ====

/// Assign labels and suspend-point ordinals by scanning the body tree in body id order. The scan is
/// deterministic but it is not emission order, and the plan does not need it to be: a label is a
/// unique name handed to the emitter, never a position, and what the rest of the pass consumes is
/// the count -- labels dense over [0, label_count) with none spare, because the emitter reserves
/// the three labels directly above `label_count` for its done, yield and next blocks.
fn buildFlatPlan(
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
fn checkPlan(session: *const PlanSession) ?[]const u8 {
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
const CallResultTarget = union(enum) {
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
const DeliveryPlace = struct {
    /// The value the derivation starts from: storage this drive already names.
    root: DeliveryRoot,
    /// Position of the first derivation in `PlanTables.delivery_steps`.
    step_pos: u32,
    step_count: u32,
};

/// What a delivery derives first, before any step over it. Every arm names storage the drive
/// that performs the store already holds, so replaying it yields this drive's address rather than the
/// one the first drive parked.
const DeliveryRoot = union(enum) {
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
const DeliveryStep = union(enum) {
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
/// wrote.
fn paramSlotField(user_params: []const Air.Inst.Index, arg_inst: Air.Inst.Index) ?u32 {
    for (user_params, 0..) |candidate, slot_pos| {
        if (candidate != arg_inst) continue;
        return paramSlotFieldAt(slot_pos);
    }
    return null;
}

/// A store-shaped call-result target: the store whose destination the callee fills, and the origin of
/// that destination.
const StoreDelivery = struct { store_inst: Air.Inst.Index, destination_origin: StoreDestinationOrigin };

/// The consumer shape that reads a call result. A `br` into a value container names the block, a
/// `ret` names the function result location, a store names its destination, and a `switch_dispatch`
/// names the loop switch's own slot. Every other tag reads no call result through a delivery, and
/// one absence is a rule rather than an accident: `Sema.zirStoreNode` tags a store into the
/// function's result location `.ret_ptr`, so that write never becomes a store delivery -- the emitter
/// skips the instruction and the caller's result pointer is what `emitRet` delivers into.
const ResultConsumer = enum { container, ret, store, dispatch };

/// Which consumer shape a tag forms, if any: the single answer both halves of the recording ask --
/// which operand names the result, and what the delivery target is.
fn resultConsumerOf(tag: Air.Inst.Tag) ?ResultConsumer {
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
fn storeAcceptsCalleeResult(pt: Zcu.PerThread, sema: *const Sema, store_inst: Air.Inst.Index, callee_result_ty: Type) bool {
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
fn storeDestinationOrigin(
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
fn compileDeliveryPlace(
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
fn deliveryCellOf(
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
fn loadCellOf(sema: *const Sema, ref: Air.Inst.Ref) ?Air.Inst.Index {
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
fn singleWrittenCell(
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
fn markDeliveryCells(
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

fn markDeliveryCellsOf(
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
fn internedLocationSurvivesResume(ip: *const InternPool, interned: InternPool.Index) bool {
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
fn constAddressSurvivesResumeInterned(ip: *const InternPool, ptr_index: InternPool.Index) bool {
    return switch (ip.indexToKey(ptr_index)) {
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

/// Whether a single consumer may take the callee's own write instead of the caller-side slot.
/// The callee writes through the ABI's `*anyopaque` result pointer, so the destination has to
/// carry exactly the callee's result type. AIR types every operand, which already proves the
/// match for the `ret` and `br` shapes, and the store check proves its own case; the loop switch
/// names the type it dispatches on, and that is the slot the callee writes. Naming the destination
/// here keeps any mismatch on the slot path rather than writing a wrong type into a location the
/// caller owns.
fn targetAcceptsCalleeResult(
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
const CallTailShape = union(enum) {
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
fn callTailShape(tables: *const PlanTables, site: Air.Inst.Index) ?CallTailShape {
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
fn callContinuationIsPureReturn(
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
fn walkInstruction(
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
fn relinkSiteArgs(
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
fn bodyRefById(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    if (body_id == 0) return bodyRefFromSlice(sema, airViewOf(sema).getMainBody());
    return bodyRefFromOwner(sema, body_tree, body_id);
}

/// The members of a tabled body, or an ICE. `bodyRefById` answers null when a body's payload cannot be
/// read back, and `checkPlan` refuses a plan holding such a body before any consumer gets here. A miss
/// at this point is therefore the audit and the consumer disagreeing, not a program shape: skipping
/// the body would silently drop every member it holds.
fn tabledBodyRef(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) BodyRef {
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
fn collectTaggedMembers(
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

// ==== Emitter ====

/// A per-site edge that records the caller's resume ordinal and joins the shared yield exit. The
/// store has to run only when the callee yielded, so it cannot sit before the yielded/done branch;
/// the ordinal is a per-site constant, so the shared exit cannot hold it (AIR has no phi, and a
/// frame slot would put the store back on the done path). Collecting the edges and laying them down
/// after every body keeps the done path's fallthrough and leaves the yield/done pair as the only
/// native returns.
const PendingYieldEdge = struct {
    label: u32,
    pc_value: Air.Inst.Ref,
};

/// One case of a source switch as `emitSwitch` collected it. `item_start`/`range_start` index the
/// two flat buffers beside the case list, so the per-case record is the only place a span lives: a
/// case's members and the slices the switch plan hands to `AirWriter` are read from the same
/// numbers instead of from a five-way zip over parallel lists.
const SwitchCaseSource = struct {
    body_id: u32,
    hint: std.builtin.BranchHint,
    item_start: u32,
    item_count: u32,
    range_start: u32,
    range_count: u32,
};

/// Recursive emission over a plan. One walk covers every body the plan can hold: `block`
/// bodies inline, `cond_br` arms as branches, suspend points cut at each z instruction, and `br`/`ret`
/// handing the value to the shared result location. A shape that would need a second value
/// slot, rematerialization, a loop back-edge or an error-union container is refused; the caller
/// rolls the body back untouched and fails the compilation with the refusal named. `emitBody`
/// reports whether the body terminated on every path.
const Emitter = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    gpa: std.mem.Allocator,
    writer: AirWriter,
    body_tree: *const BodyTree,
    plan: *const FlatPlan,
    base_refs: BaseRefs,
    frame_access: FrameAccess,
    /// Null for a void body: there is no result location to hand a child.
    result_ptr: ?ResultPointer,
    /// Null for a leaf body: no `zcall` site exists, so the frame carries no child union.
    child_slot_ty: ?Type,
    task_arg_ref: Air.Inst.Ref,
    child_slot: u32,
    /// Terminal label for a completed lowered body (`DriveStatus.done`).
    done_label: u32,
    /// Terminal label for a suspended lowered body (`DriveStatus.yielded`). Named after the variant
    /// rather than an exit, because the same word has to fit both terminal labels.
    yield_label: u32,
    /// Label cursor for the continuation that follows a suspend point inside its own body; these
    /// are local to the flat body and never enter the dispatch table.
    next_label: u32,
    /// The emitted body under construction: instructions in the order this emission lays them down.
    /// The walk appends, and nothing reads it until the finished body is handed back.
    emitted_body: std.ArrayListUnmanaged(Air.Inst.Index),
    /// Cancel cleanups this emission spliced onto a site's cancel arm. The plan's success path
    /// compares the count against the cleanup bodies the body tree tabled (see the wiring contract
    /// there); a cleanup tabled but never spliced would silently skip the defers live at its site.
    /// A count rather than a set: each site splices at most once and the comparison is a total, so
    /// the identity of a spliced site adds nothing a total does not already answer.
    cleanup_bodies_spliced: u32 = 0,
    /// Head label of each loop switch, opened where the switch stands and jumped back to by its
    /// `switch_dispatch` instructions. Built during this emission, by the walk that opens it.
    loop_switch_head: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Call-site yielded edges, flushed after the body walk and behind the exit pair. Their labels
    /// are reserved while a site emits, so a forward branch can target them.
    pending_yield_edges: std.ArrayListUnmanaged(PendingYieldEdge) = .empty,
    /// The tables built before the frame: the call-site map, the values that deliver through a slot,
    /// and the function-level storage the prologue rewired. Read-only from here on; the owner is
    /// `PlanTables`, and the emitter only asks it questions.
    tables: *const PlanTables,
    /// The finished frame layout: which slots exist, and the two placements that keep a delivered
    /// value out of a frame slot (its consumer's own location, an entry-zone alloca).
    layout: *const SlotLayout,
    /// Store that parks a cross-suspend definition into its slot, laid down right after the
    /// definition itself.
    store_by_def: *const StoreByDef,
    /// Loads that bring a parked value back, keyed by the instruction that uses it. A use sits
    /// on paths that no suspend point continuation dominates, so it reads the slot where it stands.
    loads_by_user: *const LoadsByUser,

    fn bodyRef(self: *Emitter, body_id: u32) ?BodyRef {
        return bodyRefById(self.sema, self.body_tree, body_id);
    }

    /// Append an instruction together with the reads the cross-suspend analysis placed for it.
    /// The member hook in `emitBody` does this while walking a body; a stand-in the lowering
    /// created is not a member, so its reads have to travel with it.
    fn appendWithReads(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!void {
        if (self.loads_by_user.get(inst)) |loads| try self.emitted_body.appendSlice(self.gpa, loads.items);
        try self.emitted_body.append(self.gpa, inst);
    }

    fn emitLabel(self: *Emitter, id: u32) Zcu.SemaError!void {
        try self.emitted_body.append(self.gpa, try self.writer.appendZLabel(id));
    }

    /// Lay down every call site's yielded edge: store its resume ordinal, then join the shared
    /// yield exit. Flushing after the exit pair, rather than beside each site, keeps the done path
    /// contiguous and makes the function body's documented fall-through land on the done label. The
    /// edge blocks are reachable only from their call-site branches, so their position behind the
    /// two native returns changes no reachability.
    fn flushYieldEdges(self: *Emitter) Zcu.SemaError!void {
        for (self.pending_yield_edges.items) |edge| {
            try self.emitLabel(edge.label);
            try self.emitted_body.append(self.gpa, try self.writer.appendStore(
                self.frame_access.pc_ptr_inst.toRef(),
                edge.pc_value,
            ));
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label));
        }
    }

    /// True when an instruction's type carries a value the frame has to hold: `noreturn` delivers
    /// nothing, and a type with no runtime bits has one possible value that every reader names
    /// without any storage at all.
    fn carriesValue(self: *Emitter, inst: Air.Inst.Index) bool {
        return dataOf(self.sema, inst).ty_pl.ty.toType().hasRuntimeBits(self.pt.zcu);
    }

    /// A slot access: where its pointer instruction stands and whether the caller must lay it down.
    /// The distinction is not cosmetic: a frame `field_ptr` is built per use, so it has to be
    /// appended where it is used, while a stack alloca is issued and appended once by the planner,
    /// and appending it again from a body that already holds it (the entry body is `emitted_body`) would
    /// put one instruction in the
    /// list twice, which the emitter verifier rejects.
    const SlotAccess = struct { ptr_inst: Air.Inst.Index, needs_append: bool };

    /// Pointer to a value container's own slot: the entry-zone alloca when the container's writes
    /// and reads share one segment, otherwise the frame slot. The slot list is built with the frame,
    /// and every non-void container reachable from the walk is in one list or the other, so a miss in
    /// both is an invariant break.
    fn valueContainerPtr(self: *Emitter, container_inst: Air.Inst.Index) Zcu.SemaError!SlotAccess {
        if (self.layout.value_container_stack.get(container_inst)) |alloc_inst| return .{ .ptr_inst = alloc_inst, .needs_append = false };
        const slot = self.tables.value_container_slot.get(container_inst) orelse abortCompilation("container slot in neither the stack nor the frame list", .{});
        const container_ty = dataOf(self.sema, container_inst).ty_pl.ty.toType();
        const ptr_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, container_ty)).toIntern());
        const field_ptr = try self.writer.appendFieldPtr(ptr_ty_ref, self.frame_access.frame_ptr_inst.toRef(), slot);
        return .{ .ptr_inst = field_ptr, .needs_append = true };
    }

    /// The entry-zone alloca a loop switch keeps its operand in, named through the `switch_dispatch`
    /// that re-enters it. A dispatch-fed call result only exists when the switch's operand type
    /// carries the result's type with runtime bits, so the slot is there; a miss is a plan bug.
    fn loopSwitchSlot(self: *Emitter, dispatch_inst: Air.Inst.Index) Air.Inst.Index {
        const switch_inst = dataOf(self.sema, dispatch_inst).br.block_inst;
        return self.layout.loop_switch_stack.get(switch_inst) orelse
            abortCompilation("dispatch delivery without a loop-switch slot", .{});
    }

    /// Pointer a call site hands the callee for its result: the caller-side slot when no single
    /// delivery shape can carry it, the shape's own location otherwise, and the function result
    /// location by default. A result with no runtime bits has no location at all -- the callee writes
    /// nothing and every reader names the type's one value -- so the callee is handed a typed null
    /// there, exactly as a `void` result is.
    fn callResultLocation(self: *Emitter, z_inst: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Ref {
        const site = self.tables.call_site_of.get(z_inst) orelse
            abortCompilation("call delivery pointer without a call-site record", .{});
        if (!site.callee_result_ty.hasRuntimeBits(self.pt.zcu)) return null;
        if (self.layout.call_result_stack.get(z_inst)) |alloc_inst| return alloc_inst.toRef();
        if (self.tables.call_result_slot.get(z_inst)) |slot| {
            const ptr_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, site.callee_result_ty)).toIntern());
            const slot_ptr = try self.writer.appendFieldPtr(ptr_ty_ref, self.frame_access.frame_ptr_inst.toRef(), slot);
            try self.emitted_body.append(self.gpa, slot_ptr);
            return slot_ptr.toRef();
        }
        // A dispatch-fed result lands in the switch's own slot: the callee's write is the store the
        // re-dispatch would have made, so the head reads exactly what the callee wrote. The alloca
        // stands in the entry zone, so the pointer is this drive's even when the callee finishes in
        // a later one.
        if (self.tables.dispatch_delivery.get(z_inst)) |dispatch_inst| return self.loopSwitchSlot(dispatch_inst).toRef();
        if (self.result_ptr == null) return null;
        const target = self.tables.call_result_target.get(z_inst) orelse return self.result_ptr.?.ref;
        return switch (target) {
            .result => self.result_ptr.?.ref,
            .container => |container_inst| blk: {
                const slot = try self.valueContainerPtr(container_inst);
                if (slot.needs_append) try self.emitted_body.append(self.gpa, slot.ptr_inst);
                break :blk slot.ptr_inst.toRef();
            },
            // The destination is obtained here, at the point the callee receives it: whatever the
            // source wrote before the suspension no longer names this drive's storage.
            .store => |delivery| switch (delivery.destination_origin) {
                // The target outlived the admission that settles its destination, so the phase this
                // record depends on did not run. Acting on the operand here would hand the callee
                // whatever the source wrote before the suspension -- the shape the whole decision
                // exists to refuse -- so this is an internal break, not a destination.
                .undecided => abortCompilation("store delivery read before the frame settled it", .{}),
                // The prologue redirected the operand at a slot pointer it emits above every
                // continuation. The read is this drive's, and the material is already in the body,
                // so no step has to be replayed.
                .operand => dataOf(self.sema, delivery.store_inst).bin_op.lhs,
                // The destination is derived again from the steps the admission compiled before the
                // prologue rewrote the source's operands, so the callee receives this drive's address
                // instead of the one the first drive parked (see `DeliveryPlace`).
                .rederived => |place| try self.replayDeliveryPlace(place),
            },
            // Never recorded here: a dispatch-fed result is tabled in `dispatch_delivery`, which
            // resolves the switch's slot above and drops the dispatch's store.
            .dispatch => abortCompilation("dispatch target outside the dispatch delivery table", .{}),
        };
    }

    /// Replay a compiled destination place where the callee receives it: the root first, then every
    /// derivation in list order. Each step appends at the delivery point, so the address belongs to
    /// this drive -- and, for a `runtime_nav_ptr`, to the thread running it. Nothing here decodes the
    /// source's AIR again: the admission compiled the place before `rewriteStorage` re-pointed the
    /// source's operands, so the only spellings this walk can meet are the ones it admitted (see
    /// `DeliveryPlace`).
    fn replayDeliveryPlace(self: *Emitter, place: DeliveryPlace) Zcu.SemaError!Air.Inst.Ref {
        var value = try self.emitDeliveryRoot(place.root);
        var step_idx: u32 = 0;
        while (step_idx < place.step_count) : (step_idx += 1) {
            // One step per iteration, read by position: the appends below move the AIR tables this
            // file never borrows across (see the borrow gate), and the step list lives in the plan's
            // own table, which nothing here grows.
            const step = self.tables.delivery_steps.items[place.step_pos + step_idx];
            value = switch (step) {
                .field_ptr => |projection| blk: {
                    const projection_inst = try self.writer.appendFieldPtr(
                        projection.ptr_ty,
                        value,
                        projection.field,
                    );
                    try self.emitted_body.append(self.gpa, projection_inst);
                    break :blk projection_inst.toRef();
                },
                .bitcast => |ty| blk: {
                    const cast_inst = try self.writer.appendBitcast(ty, value);
                    try self.emitted_body.append(self.gpa, cast_inst);
                    break :blk cast_inst.toRef();
                },
                // The cell is frame storage with a single write the main body ran before the first
                // suspension, so reading it here names the value the source's own read saw.
                .load => |ty| blk: {
                    const load_inst = try self.writer.appendLoad(ty, value);
                    try self.emitted_body.append(self.gpa, load_inst);
                    break :blk load_inst.toRef();
                },
                // The comptime index is the same on every drive, so the same offset lands in this
                // drive's element.
                .slice_elem_ptr => |projection| blk: {
                    const elem_inst = try self.writer.appendSliceElemPtr(
                        projection.ptr_ty,
                        value,
                        projection.index,
                    );
                    try self.emitted_body.append(self.gpa, elem_inst);
                    break :blk elem_inst.toRef();
                },
            };
        }
        return value;
    }

    /// The value a compiled destination starts from, emitted where the delivery stands. Every arm
    /// names storage this drive already holds, which is what makes the whole place safe to derive
    /// after the continuation label.
    fn emitDeliveryRoot(self: *Emitter, root: DeliveryRoot) Zcu.SemaError!Air.Inst.Ref {
        return switch (root) {
            // No instruction: an interned constant address, or a hidden `.arg` this drive receives.
            .held => |ref| ref,
            // A promoted local: the same field pointer the prologue derives for the local's slot, so
            // the address is this drive's frame field and not the first drive's stack slot.
            .local => |local_inst| blk: {
                const slot = self.tables.local_slot.get(local_inst) orelse
                    abortCompilation("a promoted local has no frame slot: inst={d}", .{@intFromEnum(local_inst)});
                const local_ty = dataOf(self.sema, local_inst).ty.childType(self.pt.zcu);
                const slot_ptr = try self.writer.appendFieldPtr(
                    Air.internedToRef((try naturalPtrType(self.pt, local_ty)).toIntern()),
                    self.frame_access.frame_ptr_inst.toRef(),
                    slot,
                );
                try self.emitted_body.append(self.gpa, slot_ptr);
                break :blk slot_ptr.toRef();
            },
            // A user parameter's value: the call setup wrote this slot before the first drive and
            // nothing rewrites it, so the load names the caller's value on every drive.
            .param => |param| blk: {
                const param_ptr = try emitParamFieldPtr(
                    self.pt,
                    &self.writer,
                    self.frame_access.frame_ptr_inst,
                    param.arg_inst,
                    param.field,
                );
                try self.emitted_body.append(self.gpa, param_ptr);
                const param_load = try appendParamLoad(&self.writer, param_ptr, param.arg_inst);
                try self.emitted_body.append(self.gpa, param_load);
                break :blk param_load.toRef();
            },
            // A `threadlocal` nav: ask again here, so the address belongs to the drive -- and the
            // thread -- that performs the store. The payload is comptime only, so the copy is the
            // same question the source's instruction asked.
            .nav => |nav_inst| blk: {
                const copy = try self.writer.appendInst(.{
                    .tag = .runtime_nav_ptr,
                    .data = dataOf(self.sema, nav_inst),
                });
                try self.emitted_body.append(self.gpa, copy);
                break :blk copy.toRef();
            },
        };
    }

    /// The done path of a call site checks the task's cancel flag before any of the caller's own
    /// code runs. A pending cancel cuts the rest of this body: without the cut a
    /// cancel-driven resume would run the effectful tail (counter bumps, global stores) that the
    /// request is meant to stop. The cut still owes
    /// the defers that were live at this site: their bodies are spliced onto the cancel arm
    /// ahead of the `.done` return, so a cancel unwinds the scopes the caller body had entered
    /// instead of skipping them (an unentered defer is not in the recorded set, so it does not run).
    ///
    /// Cutting rather than continuing is also what keeps a function-end cleanup unnecessary, and the
    /// reason is the drive tail rather than this guard alone: the tail records a body that returned
    /// `.done` while `canceling` is set as `.canceled`, so a body reaching its end with the flag
    /// still set retires canceled rather than silently running to a normal completion. Two shapes
    /// reach that end. A body whose only suspension point is `zcall` cannot: mixing it with
    /// `@yield` is a compile error, so its suspension path comes back through a guard. A body that
    /// yields can: a yield parks at the static exit and is re-entered at its own continuation,
    /// which deliberately has no guard because a yield is where cancellation is cooperative -- the
    /// body reads `canceling` (or the argument the driver stored) and returns, and the defers a body
    /// skips on that path are the agreed cost of not checking.
    ///
    /// A site whose done path is a pure return does not need the guard: `PlanTables.cancel_guard_elided`
    /// admits only a site with no live plain defer whose continuation runs no caller code and reads
    /// no result (see `collectCallTails`). Both arms then reach the shared done exit, and the drive
    /// tail still translates a set flag to `.canceled`, so skipping the load changes nothing
    /// observable. Every other site keeps the guard.
    ///
    /// The cancel prong is marked `.unlikely`, not `.cold`: `airZCondBr` drops `.cold` to no
    /// weights for a flattened branch (a cold marker would have to sit on a shared target block,
    /// which is not cold), while `.unlikely` reaches the backend as branch weights.
    fn emitCancelGuard(self: *Emitter, z_inst: Air.Inst.Index, cont_label: u32) Zcu.SemaError!FailureOr(void) {
        const task_ty = self.tables.task_ty orelse abortCompilation("cancel guard without a task type", .{});
        const bool_ty_ref = Air.internedToRef(.bool_type);
        const bool_ptr_ty_ref = Air.internedToRef((try self.pt.singleMutPtrType(Type.fromInterned(.bool_type))).toIntern());
        const task_ptr_ty_ref = Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern());
        const task_cast = try self.writer.appendBitcast(task_ptr_ty_ref, self.task_arg_ref);
        const cancel_ptr = try self.writer.appendFieldPtr(bool_ptr_ty_ref, task_cast.toRef(), TaskHeadLayout.canceling);
        const cancel_load = try self.writer.appendLoad(bool_ty_ref, cancel_ptr.toRef());
        try self.emitted_body.appendSlice(self.gpa, &.{ task_cast, cancel_ptr, cancel_load });
        const cleanup_body = self.body_tree.childBodyId(z_inst, .cleanup_body, .none);
        const cancel_label = if (cleanup_body) |body_id|
            self.plan.body_label.items[body_id]
        else
            self.done_label;
        const cancel_hints: Air.ZCondBr.BranchHints = .{ .then_prong = .unlikely, .else_prong = .likely };
        try self.emitted_body.append(self.gpa, try self.writer.appendZCondBr(
            cancel_load.toRef(),
            cancel_label,
            cont_label,
            cancel_hints,
        ));
        if (cleanup_body) |body_id| {
            // The cleanup is a body like any other: its label, its members and the branch back to
            // the retirement path all come from the ordinary walk.
            if ((try self.emitBody(body_id, self.done_label)).failureOrNull()) |failure|
                return .{ .failure = failure };
            self.cleanup_bodies_spliced += 1;
        }
        return .{ .ok = {} };
    }

    /// Save a yield's resume value out of the `.resuming` payload into the frame slot the plan reserved.
    /// The driver sets the state to `.resuming` and stores the argument into the payload before it
    /// dispatches, so the payload is current on every resume. Only a slot whose readers cross a further
    /// suspension needs the save: the next resume overwrites the payload, and reading it there would
    /// silently hand the reader the next argument instead. A value read before that point is not saved
    /// at all, because the payload is where it already stands.
    fn emitYieldResumeSave(
        self: *Emitter,
        inst: Air.Inst.Index,
        slot: u32,
    ) Zcu.SemaError!FailureOr(void) {
        const task_ty = self.tables.task_ty orelse
            return .{ .failure = decodeAirFailure("body-walk-yield-task") };
        const yield_ty = dataOf(self.sema, inst).ty_op.ty.toType();
        const state_ty = task_ty.fieldType(TaskHeadLayout.state, self.pt.zcu);
        const task_ptr = try self.writer.appendBitcast(
            Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern()),
            self.task_arg_ref,
        );
        const state_ptr_inst = try self.writer.appendFieldPtr(
            Air.internedToRef((try self.pt.singleMutPtrType(state_ty)).toIntern()),
            task_ptr.toRef(),
            TaskHeadLayout.state,
        );
        const yield_ptr_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, yield_ty)).toIntern());
        // The resuming payload is the state union's resuming variant; the head check that every
        // lowered body runs proves the constant still names it.
        const payload_ptr = try self.writer.appendFieldPtr(yield_ptr_ty_ref, state_ptr_inst.toRef(), TaskStateIndex.resuming);
        const payload_load = try self.writer.appendLoad(Air.internedToRef(yield_ty.toIntern()), payload_ptr.toRef());
        const slot_ptr = try self.writer.appendFieldPtr(
            yield_ptr_ty_ref,
            self.frame_access.frame_ptr_inst.toRef(),
            slot,
        );
        const slot_store = try self.writer.appendStore(slot_ptr.toRef(), payload_load.toRef());
        try self.emitted_body.appendSlice(self.gpa, &.{
            task_ptr, state_ptr_inst, payload_ptr, payload_load, slot_ptr, slot_store,
        });
        return .{ .ok = {} };
    }

    /// Cut one call site: first entry zeroes the child's pc slot and writes the parameters, the
    /// continuation label is the dynamic resume target, and the call either suspends the task
    /// (yielded) or falls into the done tail. The callee writes the shared result location, so
    /// the z instruction needs no load on this side.
    /// The pc value a resume records: the continuation's ordinal, one past the entry, which is the
    /// index the entry dispatch switches on.
    fn resumePcRef(self: *Emitter, suspend_ordinal: u32) Zcu.SemaError!Air.Inst.Ref {
        return Air.internedToRef((try self.pt.intValue(self.base_refs.pc_ty, suspend_ordinal + 1)).toIntern());
    }

    fn emitChildCall(self: *Emitter, z_inst: Air.Inst.Index, after_label: u32) Zcu.SemaError!FailureOr(void) {
        const site = self.tables.call_site_of.get(z_inst) orelse
            return .{ .failure = decodeAirFailure("call-site") };
        const continuation_label = self.plan.cont_label.get(z_inst) orelse
            return .{ .failure = decodeAirFailure("call-cont") };
        const child_slot_ty = self.child_slot_ty orelse
            return .{ .failure = decodeAirFailure("call-child") };
        const child_mut_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, child_slot_ty)).toIntern());
        const child_mut_site_ref = Air.internedToRef((try naturalPtrType(self.pt, site.frame_ty)).toIntern());
        const setup_begin = self.emitted_body.items.len;
        const setup_child_ptr = try self.writer.appendFieldPtr(child_mut_ty_ref, self.frame_access.frame_ptr_inst.toRef(), self.child_slot);
        const setup_child_typed = try self.writer.appendBitcast(child_mut_site_ref, setup_child_ptr.toRef());
        // The callee's frame, so the pc slot width comes from the callee's own layout.
        const child_pc_ty = site.frame_ty.fieldType(FrameLayout.pc, self.pt.zcu);
        const setup_child_pc_ptr = try self.writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(self.pt, child_pc_ty)).toIntern()),
            setup_child_typed.toRef(),
            FrameLayout.pc,
        );
        const setup_child_pc_store = try self.writer.appendStore(
            setup_child_pc_ptr.toRef(),
            Air.internedToRef((try self.pt.intValue(child_pc_ty, 0)).toIntern()),
        );
        try self.emitted_body.appendSlice(self.gpa, &.{ setup_child_ptr, setup_child_typed, setup_child_pc_ptr, setup_child_pc_store });
        {
            // Prologue coverage for the child frame: the program counter and every parameter slot are
            // written here, before the call. A resume re-enters past this setup at the continuation
            // label, so the slots it reads back hold the values written on the first drive.
            const param_slot_count = try appendUserParamStores(
                &self.writer,
                self.pt,
                setup_child_typed.toRef(),
                site.user_args.items,
                &self.emitted_body,
                .call_param,
            );
            assertFramePrologueSlotsWritten(self.sema, self.emitted_body.items[setup_begin..], setup_child_typed.toRef(), site.frame_ty, param_slot_count, "child call");
        }
        // The dynamic edge enters at the continuation, so the child frame pointer is derived
        // again on this side of the label instead of borrowing the setup's value.
        try self.emitLabel(continuation_label);
        const child_ptr = try self.writer.appendFieldPtr(child_mut_ty_ref, self.frame_access.frame_ptr_inst.toRef(), self.child_slot);
        const child_typed = try self.writer.appendBitcast(child_mut_site_ref, child_ptr.toRef());
        const child_arg = try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ty_ref, child_typed.toRef());
        const result_location = try self.callResultLocation(z_inst);
        // A result with no runtime bits reaches the callee as a null pointer (see
        // `callResultLocation`), so it stores nothing; the rest of the delivery material only exists
        // when there is a location to fill.
        const result_erased: ?Air.Inst.Index = if (result_location) |ptr|
            try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ty_ref, ptr)
        else
            null;
        const result_opt: ?Air.Inst.Index = if (result_erased) |any|
            try self.writer.appendWrapOptional(self.base_refs.opt_anyopaque_ty_ref, any.toRef())
        else
            null;
        const result_arg: Air.Inst.Ref = if (result_opt) |opt| opt.toRef() else self.base_refs.null_opt_anyopaque_ref;
        // The call carries the ABI's three pointers, not the callee's user parameters: the setup
        // above wrote those into the child frame and the callee's prologue reads them back. Naming
        // the task head's `entry` type states that in the AIR -- it is the same erased function
        // pointer `@spawn` stores and the drive calls through, and the type the backend already
        // lowers a zfn prototype to. The cast has to sit after the label: the resume edge enters
        // there, so a value defined on the first-drive path does not dominate it, while the callee
        // reference is an interned constant. With opaque pointers the cast folds away, so the LLVM
        // call is unchanged.
        // `collectSites` already refused a call site without a task type; this is the emitter's
        // re-read of the same plan entry, so it reports the same failed read instead of panicking
        // on a state the plan called unreadable.
        const task_ty = self.tables.task_ty orelse
            return .{ .failure = decodeAirFailure("task-ty") };
        const entry_ty = task_ty.fieldType(TaskHeadLayout.entry, self.pt.zcu);
        const erased_callee = try self.writer.appendBitcast(
            Air.internedToRef(entry_ty.toIntern()),
            site.callee_ref,
        );
        const call = try self.writer.appendCall(erased_callee.toRef(), &.{
            self.task_arg_ref,
            child_arg.toRef(),
            result_arg,
        });
        const cmp = try self.writer.appendCmpEq(call.toRef(), self.base_refs.yielded_ref);
        const suspend_ordinal = self.plan.suspend_ordinal.get(z_inst) orelse
            return .{ .failure = decodeAirFailure("call-suspend-ordinal") };
        // The resume ordinal is a per-site constant, so the shared yield exit cannot hold it: AIR
        // has no phi, and a frame slot would leave the store on the done path. The edge block is
        // laid down after the body walk (`flushYieldEdges`), behind the exit pair, where it keeps
        // the done path's fallthrough and leaves the exit pair as the body's only native returns.
        const yield_edge_label = self.next_label;
        self.next_label += 1;
        try self.pending_yield_edges.append(self.gpa, .{
            .label = yield_edge_label,
            .pc_value = try self.resumePcRef(suspend_ordinal),
        });
        try self.emitted_body.appendSlice(self.gpa, &.{ child_ptr, child_typed, child_arg, erased_callee });
        if (result_erased) |any| try self.emitted_body.append(self.gpa, any);
        if (result_opt) |opt| try self.emitted_body.append(self.gpa, opt);
        try self.emitted_body.appendSlice(self.gpa, &.{ call, cmp });
        // The call either suspended the task or fell through with the callee done. The done path
        // enters the continuation; a pure-return site skips its cancel guard, since both arms then
        // reach the shared done exit (see `collectCallTails`).
        const elide_guard = self.tables.cancel_guard_elided.contains(z_inst);
        const guard_label = if (elide_guard) after_label else blk: {
            const label = self.next_label;
            self.next_label += 1;
            break :blk label;
        };
        try self.emitted_body.append(self.gpa, try self.writer.appendZCondBr(
            cmp.toRef(),
            yield_edge_label,
            guard_label,
            .{},
        ));
        if (!elide_guard) {
            try self.emitLabel(guard_label);
            if ((try self.emitCancelGuard(z_inst, after_label)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }

    /// Lay down a source switch, in the shape its re-entry needs.
    ///
    /// A regular `switch_br` and a `loop_switch_br` are both emitted as one `switch_br` over the
    /// source's items, ranges and prong hints, with a `z_br` to each case label as that case's
    /// body; codegen then sees the same dispatch (and the same weights) a plain function's switch
    /// gives it, instead of an O(N) compare chain whose recovery into a switch or range check is
    /// LLVM's decision.
    ///
    /// A `loop_switch_br` cannot read its operand once where the switch stands: a
    /// `continue :label <operand>` re-enters the same dispatch. The head stores the initial operand
    /// into the entry-zone slot the plan gave the switch and opens the label every
    /// `switch_dispatch` jumps back to; the switch reads a fresh load of that slot, so a
    /// re-dispatch only has to store the next operand and branch back. The switch carries the
    /// source's per-case hints and its else hint like any other master switch.
    ///
    /// An operand with no runtime bits has nothing to compare, so a type with one possible value
    /// folds the whole case list into one branch (see the fold before the head). A failure names a
    /// case body or the else body that is missing, or a zero-width operand with no value for its
    /// items to have been coerced to.
    fn emitSwitch(self: *Emitter, inst: Air.Inst.Index, join: ?u32) Zcu.SemaError!FailureOr(void) {
        // Collect the case plan first: emitting appends to `air_extra`, which would
        // move the switch's borrowed item slices.
        var cases: std.ArrayListUnmanaged(SwitchCaseSource) = .empty;
        defer cases.deinit(self.gpa);
        var case_items: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer case_items.deinit(self.gpa);
        var case_ranges: std.ArrayListUnmanaged([2]Air.Inst.Ref) = .empty;
        defer case_ranges.deinit(self.gpa);
        var else_body_id: u32 = undefined;
        var else_hint: std.builtin.BranchHint = undefined;
        {
            // Named for the window's sake: the case slices are borrowed from this view,
            // and the collection below appends nothing (the emitting walk follows the
            // reservation rule instead).
            const view = airViewOf(self.sema);
            const unwrapped = view.unwrapSwitch(inst);
            var case_iter = unwrapped.iterateCases();
            while (case_iter.next()) |switch_case| {
                const case_body = self.body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse
                    return .{ .failure = decodeAirFailure("body-walk-switch-case") };
                try cases.append(self.gpa, .{
                    .body_id = case_body,
                    .hint = unwrapped.getHint(switch_case.idx),
                    .item_start = @intCast(case_items.items.len),
                    .item_count = @intCast(switch_case.items.len),
                    .range_start = @intCast(case_ranges.items.len),
                    .range_count = @intCast(switch_case.ranges.len),
                });
                try case_items.appendSlice(self.gpa, switch_case.items);
                try case_ranges.appendSlice(self.gpa, switch_case.ranges);
            }
            else_body_id = self.body_tree.childBodyId(inst, .switch_else_body, .none) orelse
                return .{ .failure = decodeAirFailure("body-walk-switch-else") };
            else_hint = unwrapped.getElseHint();
        }
        var switch_operand = dataOf(self.sema, inst).pl_op.operand;
        if (switch_operand.toIndexAllowNone()) |operand_inst| {
            // A call result has no register to compare against: it would need a
            // delivery location of its own first. Everything else arrives as a real
            // value, a read the operand rewrite placed included.
            if (self.tables.call_site_of.contains(operand_inst)) {
                return .{ .failure = decodeAirFailure("body-walk-switch-operand") };
            }
        }
        // A zero-width operand leaves the dispatch nothing to compare, and a type with one possible
        // value needs no comparison anyway: every item and range endpoint is a value of that type,
        // so all of them equal the operand, and the first case that carries one is the case the
        // switch takes. Folding that case list into a single branch is the dispatch itself, not a
        // shortcut past it; the loop switch is where this shape survives, since Sema resolves a
        // plain switch on a one-valued operand itself. A valueless type (`noreturn`, an empty enum)
        // can carry no item at all -- Sema rejects an item it cannot coerce to the operand's type --
        // so that shape is refused by name rather than folded onto a value that does not exist.
        const operand_ty = airViewOf(self.sema).typeOf(switch_operand, &self.pt.zcu.intern_pool);
        const has_items = case_items.items.len != 0 or case_ranges.items.len != 0;
        var folded_case_body: ?u32 = null;
        if (!operand_ty.hasRuntimeBits(self.pt.zcu)) {
            if ((try singleValueRef(self.sema, operand_ty)) != null) {
                // First match wins, and every case that carries an item or a range matches.
                for (cases.items) |case| {
                    if (case.item_count == 0 and case.range_count == 0) continue;
                    folded_case_body = case.body_id;
                    break;
                }
            } else if (has_items) {
                return .{ .failure = decodeAirFailure("body-walk-switch-zero-width") };
            }
        }
        // A loop switch re-enters its own dispatch, so its operand cannot be read once
        // where the switch stands: the head stores the initial operand into the entry-zone
        // slot the plan gave this switch, opens the label its `switch_dispatch`
        // instructions jump back to, and reads a fresh load of that slot there. The switch the
        // head emits is the same `switch_br` a regular switch uses.
        if (tagOf(self.sema, inst) == .loop_switch_br) {
            const head_label = self.next_label;
            self.next_label += 1;
            try self.loop_switch_head.put(self.gpa, inst, head_label);
            if (self.layout.loop_switch_stack.get(inst)) |slot_ptr| {
                const head = try self.writer.appendStore(slot_ptr.toRef(), switch_operand);
                try self.emitted_body.append(self.gpa, head);
                try self.emitLabel(head_label);
                const slot_ty = airViewOf(self.sema).typeOf(
                    switch_operand,
                    &self.pt.zcu.intern_pool,
                );
                const loaded = try self.writer.appendLoad(
                    Air.internedToRef(slot_ty.toIntern()),
                    slot_ptr.toRef(),
                );
                try self.emitted_body.append(self.gpa, loaded);
                switch_operand = loaded.toRef();
            } else {
                // A zero-width operand took no slot, so the head holds no store and no load; the
                // fold above decides the case its branch goes to.
                try self.emitLabel(head_label);
            }
        }
        if (folded_case_body) |case_body| {
            // Straight to the case the operand's one value selects: a dispatch here would compare a
            // value with no bits, and every comparison it made would have come out true.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.plan.body_label.items[case_body]));
        } else if (cases.items.len == 0) {
            // Nothing tests the operand, so the switch is the else path itself. A plain switch with
            // only an else body and a loop switch whose case list is empty both land here.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.plan.body_label.items[else_body_id]));
        } else {
            // Both tags use one `switch_br`: a regular switch reads its operand where it stands,
            // and a loop switch reads the load the head laid down. The head's back edge makes the
            // switch re-execute, so a `continue` needs no second copy of the case plan.
            const plan_cases = try self.gpa.alloc(SwitchCasePlan, cases.items.len);
            defer self.gpa.free(plan_cases);
            for (plan_cases, cases.items) |*plan_case, case| {
                plan_case.* = .{
                    .items = case_items.items[case.item_start..][0..case.item_count],
                    .ranges = case_ranges.items[case.range_start..][0..case.range_count],
                    // The jump is built here, before the switch payload: that payload is
                    // written in one reserved stretch.
                    .body = try self.writer.appendZBr(self.plan.body_label.items[case.body_id]),
                    .hint = case.hint,
                };
            }
            const else_jump = try self.writer.appendZBr(self.plan.body_label.items[else_body_id]);
            try self.emitted_body.append(self.gpa, try self.writer.appendSwitchBr(switch_operand, plan_cases, else_jump, else_hint));
        }
        for (cases.items) |case| {
            if ((try self.emitBody(case.body_id, join)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        if ((try self.emitBody(else_body_id, join)).failureOrNull()) |failure|
            return .{ .failure = failure };
        return .{ .ok = {} };
    }

    /// Lay down a container's child body, then the label its remaining members resume at.
    ///
    /// Where a child hands control when it runs off its own end differs by container, and the body
    /// kind names which: a block's members fall through to the join after it, while a loop body's
    /// tail is a `repeat`, so a fall-through there is the next iteration and targets the loop head.
    /// Sema only builds the loop shape with that tail (a body that never returns is merged into the
    /// outer loop) and the plan audit rejects any other, so nothing else falls out of a loop body.
    ///
    /// `body_kind` also names the container in the debug log; only the three container kinds are
    /// accepted, and the origin is derived rather than passed beside it.
    fn emitChild(
        self: *Emitter,
        inst: Air.Inst.Index,
        comptime body_kind: BodyKind,
    ) Zcu.SemaError!FailureOr(void) {
        const origin = comptime body_kind.containerToken();
        const child_id = self.body_tree.childBodyId(inst, body_kind, .none) orelse
            return .{ .failure = decodeAirFailure("body-walk-" ++ origin ++ "-body") };
        const join = self.plan.after_label.get(inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-" ++ origin ++ "-join") };
        const falls_to = if (body_kind == .loop_body) self.plan.body_label.items[child_id] else join;
        if ((try self.emitBody(child_id, falls_to)).failureOrNull()) |failure|
            return .{ .failure = failure };
        try self.emitLabel(join);
        return .{ .ok = {} };
    }

    fn emitBody(self: *Emitter, body_id: u32, join: ?u32) Zcu.SemaError!FailureOr(void) {
        if (body_id != 0) try self.emitLabel(self.plan.body_label.items[body_id]);
        const members = self.bodyRef(body_id) orelse
            return .{ .failure = decodeAirFailure("body-walk") };
        // Emitting grows `air_extra`; the cursor re-derives the body base on every read, so the
        // loop never holds a borrowed slice across an append.
        var members_cursor = members.cursor();
        while (members_cursor.next()) |inst| {
            // A cross-suspend value is read back right where it is used: the load stands in the
            // same body as the use, which no arm or join can route around.
            if (self.loads_by_user.get(inst)) |loads| try self.emitted_body.appendSlice(self.gpa, loads.items);
            const inst_tag = tagOf(self.sema, inst);
            switch (inst_tag) {
                .arg => {},
                // A debug record that names a value has no code and would dangle once the
                // container that produced the value is flattened away. An inlined call's
                // parameter record belongs to the inline scope the backend opens around the
                // body, which the flat walk never enters, so laying it down here would claim an
                // argument number in the enclosing scope. The membership that makes this arm safe
                // is asserted with the tag sets, where it fails the build instead of vanishing from
                // a ReleaseFast one.
                .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline => {},
                .dbg_stmt, .dbg_empty_stmt => try self.emitted_body.append(self.gpa, inst),
                // Frame framing: the prologue redirected every use at a slot pointer (or the
                // caller's result location), so the originals carry no code of their own. A local
                // the promotion decision left on the stack is the exception: nothing else defines
                // its storage, so its `alloc` is laid down here, where its uses run.
                .alloc => {
                    if (self.layout.local_stack.contains(inst)) try self.emitted_body.append(self.gpa, inst);
                },
                .ret_ptr => {},
                .block => {
                    if ((try self.emitChild(inst, .block_body)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                .dbg_inline_block => {
                    if ((try self.emitChild(inst, .inline_body)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                .cond_br => {
                    return try self.emitCondBrArm(inst, join);
                },
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                    if ((try self.emitTryArm(inst)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                .z_call => {
                    if ((try self.emitZCall(inst)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                // A yield suspends the task at the static exit tail after recording the
                // continuation; the driver re-enters it through the pc dispatch.
                .z_yield => {
                    if ((try self.emitYield(inst)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                // A loop body is entered by falling into it and re-entered from the `repeat` at
                // its own tail; a resume edge jumps to the continuation inside it. The join a
                // `br` breaks out to is the container's own after label, where the members that
                // follow the loop resume.
                .loop => {
                    if ((try self.emitChild(inst, .loop_body)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                },
                .repeat => {
                    return try self.emitRepeat(inst);
                },
                .br => {
                    return try self.emitBr(inst);
                },
                .ret, .ret_safe, .ret_load => {
                    return try self.emitRet(inst);
                },
                .switch_br, .loop_switch_br => {
                    return try self.emitSwitch(inst, join);
                },
                .switch_dispatch => {
                    return try self.emitSwitchDispatch(inst);
                },
                // A store whose value a call site already delivered into that destination: the
                // child wrote it, so the store itself carries no code.
                .store, .store_safe => {
                    if (!self.tables.store_filled.contains(inst)) try self.emitted_body.append(self.gpa, inst);
                },
                else => {
                    // The fallback that keeps "every input instruction is answered for" true even
                    // for a tag the named arms above have never heard of. A container this slice
                    // does not lay down (loop/try and friends) would leave its child body
                    // unattached, so it is refused by name instead of being carried on; the
                    // alloc-likes and z instructions need their own framing. What remains is a value
                    // instruction whose source position the operand rewriter already points at
                    // its storage, so carrying it verbatim is the answer, and the backend's own
                    // switch takes the question from there.
                    //
                    // A tag the pass has already declared it will not keep must not take this path.
                    // Reaching the fallback would mean the pass believes someone else will handle
                    // it, and nobody was told -- the instruction travels to the backend as if it
                    // were a leaf. That line is held by `work/tools/gates/check-tag-placement.py`: every
                    // tag in `TagSets.non_register` needs an arm of its own or a name in this arm's
                    // refusal list, and the check names the ones it finds missing.
                    if (isContainerTag(tagOf(self.sema, inst))) {
                        return .{ .failure = decodeAirFailureFmt(
                            "body-walk-container",
                            "tag={s}",
                            .{@tagName(tagOf(self.sema, inst))},
                        ) };
                    }
                    switch (tagOf(self.sema, inst)) {
                        .trap, .unreach => {
                            // A terminator with no successor: lay the instruction itself down
                            // where it stands and stop, the way `ret` and `repeat` do. The plan's
                            // own control flow graph already treats both as terminators, so
                            // there is no fall-through edge to honour and the members that follow
                            // are dead. Lowering verbatim keeps the distinction the backend draws:
                            // a trap aborts, and an unreachable path is UB rather than a quiet
                            // return into the driver.
                            try self.emitted_body.append(self.gpa, inst);
                            return .{ .ok = {} };
                        },
                        .inferred_alloc,
                        .inferred_alloc_comptime,
                        .z_spawn,
                        .z_resume,
                        .z_cancel,
                        .z_task,
                        => {
                            return .{ .failure = decodeAirFailureFmt(
                                "body-walk-tag",
                                "tag={s}",
                                .{@tagName(tagOf(self.sema, inst))},
                            ) };
                        },
                        else => {
                            try self.emitted_body.append(self.gpa, inst);
                            // A cross-suspend definition parks itself right here, while its value
                            // is in hand and no path has left the definition behind yet.
                            if (self.store_by_def.get(inst)) |store| try self.emitted_body.append(self.gpa, store);
                        },
                    }
                },
            }
        }
        // A child body hands control back to its join, which the caller names. The function body
        // has none: a fall-through there simply continues into the tail the caller appends right
        // after the body, so nothing needs to be branched to.
        const target = join orelse return .{ .ok = {} };
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target));
        return .{ .ok = {} };
    }

    /// Lay down a conditional branch and the two arms it leads to.
    ///
    /// The instruction is a terminator, and its arms continue after it, which is this body's own
    /// continuation -- the same one the member loop would have reached, so both arms are emitted
    /// with the caller's `join` rather than a join of their own. The source branch's prong hints
    /// move onto the jump: they are what the flattened form has instead of the arms' bodies.
    fn emitCondBrArm(self: *Emitter, inst: Air.Inst.Index, join: ?u32) Zcu.SemaError!FailureOr(void) {
        const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse
            return .{ .failure = decodeAirFailure("body-walk-then-body") };
        const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse
            return .{ .failure = decodeAirFailure("body-walk-else-body") };
        const source = dataOf(self.sema, inst).pl_op;
        const cond = source.operand;
        if (cond.toIndexAllowNone()) |cond_inst| {
            // A cross-suspend value would need a load this walk cannot place.
            if (self.tables.call_site_of.contains(cond_inst)) {
                return .{ .failure = decodeAirFailure("body-walk-cond-call-site") };
            }
        }
        // The prong hints travel as values: a view may not be held across the append below.
        const source_hints = airViewOf(self.sema).extraData(Air.CondBr, source.payload).data.branch_hints;
        const branch = try self.writer.appendZCondBr(
            cond,
            self.plan.body_label.items[then_id],
            self.plan.body_label.items[else_id],
            .{ .then_prong = source_hints.true, .else_prong = source_hints.false },
        );
        try self.emitted_body.append(self.gpa, branch);
        if ((try self.emitBody(then_id, join)).failureOrNull()) |failure|
            return .{ .failure = failure };
        if ((try self.emitBody(else_id, join)).failureOrNull()) |failure|
            return .{ .failure = failure };
        return .{ .ok = {} };
    }

    /// Lay down the two halves a `try` was lowered into, then walk the error arm.
    ///
    /// The payload read comes before the branch so it dominates the path that carries the value on,
    /// and a set flag means the operand holds no error, so the fall-through path is the one that
    /// stays. The error path is a body that returns, so its delivery is the walk's usual `ret`
    /// rewrite.
    fn emitTryArm(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const lowered = self.plan.lowered_try_of.get(inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-try-lowered") };
        const try_body_id = self.body_tree.childBodyId(inst, .try_body, .none) orelse
            return .{ .failure = decodeAirFailure("body-walk-try-body") };
        const try_join = self.plan.after_label.get(inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-try-join") };
        const cont = self.next_label;
        self.next_label += 1;
        // The stand-ins are not body members, so the reads the analysis placed for them arrive with
        // them rather than through the member hook in the member loop.
        try self.appendWithReads(lowered.flag);
        try self.appendWithReads(lowered.payload);
        if (self.store_by_def.get(lowered.payload)) |store| try self.emitted_body.append(self.gpa, store);
        const branch = try self.writer.appendZCondBr(
            lowered.flag.toRef(),
            cont,
            self.plan.body_label.items[try_body_id],
            .{},
        );
        try self.emitted_body.append(self.gpa, branch);
        if ((try self.emitBody(try_body_id, try_join)).failureOrNull()) |failure|
            return .{ .failure = failure };
        try self.emitLabel(try_join);
        try self.emitLabel(cont);
        return .{ .ok = {} };
    }

    /// Lay down one child call and the label its continuation starts at.
    ///
    /// The continuation's number is taken here, before the child call emits, because the call site draws
    /// numbers of its own from the same counter while it works.
    fn emitZCall(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const after_label = self.next_label;
        self.next_label += 1;
        if ((try self.emitChildCall(inst, after_label)).failureOrNull()) |failure|
            return .{ .failure = failure };
        try self.emitLabel(after_label);
        return .{ .ok = {} };
    }

    /// Suspend the task for a `yield`, recording the continuation the driver re-enters through.
    fn emitYield(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const continuation_label = self.plan.cont_label.get(inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-yield-cont") };
        // A valued yield is claimed by one of its two placements; a zero-width one is claimed by
        // neither and needs no lowering at all.
        const has_slot = self.layout.yield_direct.contains(inst) or self.tables.yield_slot.contains(inst);
        if (!has_slot and !self.tables.zero_width_yields.contains(inst)) {
            return .{ .failure = decodeAirFailure("body-walk-yield-value") };
        }
        const suspend_ordinal = self.plan.suspend_ordinal.get(inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-yield-suspend-ordinal") };
        const pc_value = try self.resumePcRef(suspend_ordinal);
        const pc_store = try self.writer.appendStore(self.frame_access.pc_ptr_inst.toRef(), pc_value);
        // The constant needs no instruction of its own, exactly as the entry store does not: the
        // store carries it as an operand ref.
        try self.emitted_body.appendSlice(self.gpa, &.{pc_store});
        // The park path leaves the body; the values a later segment reads are read where they are
        // used, on either path.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label));
        try self.emitLabel(continuation_label);
        // Only a frame slot is filled here: a directly placed value is read where the driver left
        // it, so there is nothing to save.
        if (self.tables.yield_slot.get(inst)) |slot| {
            if ((try self.emitYieldResumeSave(inst, slot)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }

    /// Close a loop body by branching back to the body it repeats.
    fn emitRepeat(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const loop_inst = dataOf(self.sema, inst).repeat.loop_inst;
        const loop_body_id = self.plan.loop_body_of.get(loop_inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-repeat") };
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.plan.body_label.items[loop_body_id]));
        return .{ .ok = {} };
    }

    /// Branch to a block, copying the carried value into the block's slot first when it has one.
    fn emitBr(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const br_data = dataOf(self.sema, inst).br;
        const target_block = br_data.block_inst;
        if (self.carriesValue(target_block)) {
            // A call site writes the block's slot itself; every other source is a value in hand, so it
            // is copied into the slot here. A `yield` is a suspend point that writes nothing, so it is
            // left alone as well.
            const from_suspend = if (br_data.operand.toIndexAllowNone()) |operand_inst|
                self.tables.call_site_of.contains(operand_inst) or tagOf(self.sema, operand_inst) == .z_yield
            else
                false;
            if (!from_suspend) {
                const slot = try self.valueContainerPtr(target_block);
                const store = try self.writer.appendStore(slot.ptr_inst.toRef(), br_data.operand);
                logAllocStore(self.sema, br_data.operand, .block_value);
                if (slot.needs_append) {
                    try self.emitted_body.appendSlice(self.gpa, &.{ slot.ptr_inst, store });
                } else {
                    try self.emitted_body.append(self.gpa, store);
                }
            }
        }
        const target = self.plan.after_label.get(target_block) orelse
            return .{ .failure = decodeAirFailure("body-walk-br-join") };
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target));
        return .{ .ok = {} };
    }

    /// Deliver a result and leave the body.
    ///
    /// Most results are already where the driver reads them, so the handler only decides which of
    /// the three ways that happened and stores only when it did not. A result with no runtime bits is
    /// the fourth shape and needs no store at all: `result_ptr` is null, the caller hands a null, and
    /// every reader names the type's one value.
    fn emitRet(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const operand = dataOf(self.sema, inst).un_op;
        // Four shapes reach a return, and only the last one stores. A `ret_load`'s composite went
        // through `ret_ptr`, which the prologue redirected at the caller's result location, so the
        // value is already in place. A `void` or zero-width result has no bytes: the driver reads
        // none, and a store through the absent location would be the zero-width write the backend
        // cannot lower. A call wrote the location directly, and a yield is a suspend point that
        // writes nothing (one whose resume value had bits already failed in the body walk). What is
        // left is a value in hand -- a definition from an earlier segment, or a container's own
        // result, both reached as the read the rewrite placed here -- and that has to be stored.
        const needs_store = blk: {
            if (tagOf(self.sema, inst) == .ret_load) break :blk false;
            if (!airViewOf(self.sema).typeOf(operand, &self.pt.zcu.intern_pool).hasRuntimeBits(self.pt.zcu)) break :blk false;
            const operand_inst = operand.toIndexAllowNone() orelse break :blk true;
            break :blk !self.tables.call_site_of.contains(operand_inst) and
                tagOf(self.sema, operand_inst) != .z_yield;
        };
        if (needs_store) {
            const result_ptr = self.result_ptr orelse
                return .{ .failure = decodeAirFailure("body-walk-ret-result") };
            const store = try self.writer.appendStore(result_ptr.ref, operand);
            logAllocStore(self.sema, operand, .ret_store);
            try self.emitted_body.append(self.gpa, store);
        }
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.done_label));
        return .{ .ok = {} };
    }

    /// Re-dispatch a loop switch: store this case's operand into the switch's slot and jump back to
    /// the head that reads it. A call site that delivered the operand filled that slot itself, so the
    /// store is the write the callee already made (`PlanTables.store_filled`) and only the jump remains.
    ///
    /// `block_inst` names the switch (an index, so the operand is the only word to carry) and the
    /// instruction is a terminator, so what follows this case is dead.
    fn emitSwitchDispatch(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const br = dataOf(self.sema, inst).br;
        const head_label = self.loop_switch_head.get(br.block_inst) orelse
            return .{ .failure = decodeAirFailure("body-walk-dispatch-head") };
        if (self.tables.store_filled.contains(inst)) {
            // The operand is the call result the callee wrote straight into the slot this dispatch
            // would store into, so the value the head reads next already stands there.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label));
            return .{ .ok = {} };
        }
        if (self.layout.loop_switch_stack.get(br.block_inst)) |slot_ptr| {
            if (br.operand.toIndexAllowNone()) |operand_inst| {
                // Same rule as the switch head: a call result still standing here has no
                // register to store, so the read shape would have failed first.
                if (self.tables.call_site_of.contains(operand_inst)) {
                    return .{ .failure = decodeAirFailure("body-walk-dispatch-operand") };
                }
            }
            try self.emitted_body.appendSlice(self.gpa, &.{
                try self.writer.appendStore(slot_ptr.toRef(), br.operand),
                try self.writer.appendZBr(head_label),
            });
        } else {
            // A zero-width switch took no slot, so the re-dispatch carries nothing: the head it
            // returns to holds no comparison, and the branch is the whole instruction.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label));
        }
        return .{ .ok = {} };
    }
};

// ==== Emitted-body verification ====

/// Collect the blocks a flat block hands control to: the label a `z_br` names, both labels of a
/// `z_cond_br`, the case targets of the entry dispatch, or simply the next block when the block
/// runs off its end.
///
/// The scan never meets a source branch, because the emitter rewrites every one of them: a `br` and
/// a `repeat` become a `z_br` at emission, and a `switch_dispatch` becomes a store plus a jump. A
/// source control-flow tag arriving here would mean the body does not match what this graph
/// assumes, and the fallthrough below is the only answer the scan gives without asking -- which is
/// what makes that rewrite a precondition rather than an optimisation.
fn collectBlockTargets(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    starts: []const u32,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    block: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const lo: usize = starts[block];
    const hi: usize = if (block + 1 < starts.len) starts[block + 1] else body.len;
    // No terminator: control runs into the block that follows. The last block runs off the end of
    // the function body, so it has no successor of its own.
    const fallthrough_block: ?u32 = if (block + 1 < starts.len) block + 1 else null;
    return collectBodyTargets(sema, body[lo..hi], airViewOf(sema), label_block, gpa, out, fallthrough_block);
}

/// Collect the blocks of one laid-down instruction list: the label a `z_br` names, both labels of a
/// `z_cond_br`, the case targets of a switch, or `fallthrough_block` when the list runs off its end
/// without a terminator.
///
/// The flat-body scan and the switch-arm scan ask the same question of the same shapes; the only
/// difference is what follows the list, which the caller names. A switch's case body lives in
/// `air_extra` rather than the flat body, and control leaving it continues inside the switch, so it
/// has no successor of its own (`fallthrough_block = null`). One scan also keeps the two callers
/// from disagreeing about which tags are terminators or about the source-branch precondition below.
fn collectBodyTargets(
    sema: *const Sema,
    members: []const Air.Inst.Index,
    view: Air,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
    fallthrough_block: ?u32,
) !void {
    for (members) |inst| {
        const data = dataOf(sema, inst);
        switch (tagOf(sema, inst)) {
            .z_br => {
                const id = view.extraData(Air.ZBr, data.ty_pl.payload).data.id;
                return appendBranchTarget(label_block, id, gpa, out);
            },
            .z_cond_br => {
                const extra = view.extraData(Air.ZCondBr, data.pl_op.payload).data;
                try appendBranchTarget(label_block, extra.then_label, gpa, out);
                return appendBranchTarget(label_block, extra.else_label, gpa, out);
            },
            // A switch a laid-down body carries: the entry dispatch, or a user switch the emitter
            // kept as one. Its case bodies live in `air_extra` (one jump each), so the block scan
            // cannot see the branches inside them: without this edge the case paths leave the
            // graph, and a definition a case can bypass passes as a dominator.
            .switch_br, .loop_switch_br => {
                const unwrapped = view.unwrapSwitch(inst);
                var case_it = unwrapped.iterateCases();
                while (case_it.next()) |case| {
                    try collectBodyTargets(sema, case.body, view, label_block, gpa, out, null);
                }
                return collectBodyTargets(sema, case_it.elseBody(), view, label_block, gpa, out, null);
            },
            .ret, .ret_safe, .ret_load, .unreach, .trap => return,
            // The emitter rewrites every source branch: `br` and `repeat` become a `z_br`,
            // `cond_br` becomes a `z_cond_br`, and `switch_dispatch` becomes a store plus a jump.
            // One surviving here means the emitted body does not match what this graph assumes, and
            // the fallthrough would answer for it with an edge the body does not have.
            .br, .cond_br, .repeat, .switch_dispatch => abortCompilation(
                "an emitted body still carries the source control instruction {s}",
                .{@tagName(tagOf(sema, inst))},
            ),
            else => {},
        }
    }
    if (fallthrough_block) |next_block| try out.append(gpa, next_block);
}

/// Append the block a branch target names. Every id a laid-down body branches on is a label the
/// plan emitted, so a miss means the verifier's graph does not cover the body and the dominance
/// result would be a guess -- and a missing edge can only widen what looks dominating. Loud rather
/// than skipped: the check exists to fail before the backend does.
fn appendBranchTarget(
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    id: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const target = label_block.get(id) orelse abortCompilation("branch target without a label block", .{});
    try out.append(gpa, target);
}

/// Answers "is the definition this operand names visible at this use" for one laid-down body. A
/// definition is visible when its block dominates the use's block, or when it sits earlier in the
/// use's own block; labels are values only across blocks, so an earlier label in the same block
/// names no definition. Blocks no path from the entry reaches answer `true` for every definition
/// outside themselves -- what the reachability test that measured dominance block by block said
/// about them too, since a block nothing can reach falls out of the entry's paths either way.
const DefinitionVisibility = struct {
    sema: *const Sema,
    /// Laid-down position of every body instruction; anything else reads as absent.
    pos_of: *const InstTable,
    block_of_pos: []const u32,
    /// Dominator-tree preorder intervals (`dominatorIntervals`); an unreachable block keeps the
    /// sentinel, so no interval test can match it.
    enter: []const u32,
    exit: []const u32,
    reachable: *const std.DynamicBitSetUnmanaged,
    at_block: u32,
    at_pos: u32,

    fn contains(visibility: DefinitionVisibility, inst: Air.Inst.Index) bool {
        const pos = visibility.pos_of.get(inst) orelse return false;
        const def_block = visibility.block_of_pos[pos];
        if (def_block == visibility.at_block) {
            if (pos >= visibility.at_pos) return false;
            return tagOf(visibility.sema, inst) != .z_label;
        }
        if (!visibility.reachable.isSet(visibility.at_block)) return true;
        if (!visibility.reachable.isSet(def_block)) return false;
        return visibility.enter[def_block] <= visibility.enter[visibility.at_block] and
            visibility.exit[visibility.at_block] <= visibility.exit[def_block];
    }
};

/// Preorder intervals of the dominator tree over `block_count` blocks whose paths are
/// `edges[edge_start[block]..edge_start[block + 1]]`, plus the blocks the entry reaches. A
/// visibility question needs "does D dominate B", which the intervals answer as
/// `enter[D] <= enter[B] and exit[B] <= exit[D]`; the tree answers every candidate from the intervals.
/// A per-block reachability pass would rescan every block for every candidate dominator, which is
/// the cost the tree removes.
///
/// Immediate dominators follow Cooper/Harvey/Kennedy: walk the blocks in reverse postorder and
/// intersect the already settled predecessors of each one, repeating until nothing moves. The
/// emitted body is the pass's own output and can nest the same arm body twice, so the repetition is
/// what keeps the result independent of reducibility.
fn dominatorIntervals(
    gpa: std.mem.Allocator,
    block_count: u32,
    edges: []const u32,
    edge_start: []const u32,
    enter: []u32,
    exit: []u32,
) !std.DynamicBitSetUnmanaged {
    const unset: u32 = std.math.maxInt(u32);
    const count: usize = block_count;
    @memset(enter, unset);
    @memset(exit, unset);
    // Depth first from the entry: the postorder it leaves behind read backwards is the reverse
    // postorder the dominator walk wants, and the same walk marks every block the entry reaches.
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, count);
    errdefer reachable.deinit(gpa);
    const Frame = struct { block: u32, edge: u32 };
    var frames: std.ArrayListUnmanaged(Frame) = .empty;
    defer frames.deinit(gpa);
    const state = try gpa.alloc(u8, count);
    defer gpa.free(state);
    @memset(state, 0);
    const post = try gpa.alloc(u32, count);
    defer gpa.free(post);
    var post_len: usize = 0;
    state[0] = 1;
    reachable.set(0);
    try frames.append(gpa, .{ .block = 0, .edge = edge_start[0] });
    while (frames.items.len != 0) {
        const frame = &frames.items[frames.items.len - 1];
        const block = frame.block;
        if (frame.edge < edge_start[block + 1]) {
            const next = edges[frame.edge];
            frame.edge += 1;
            if (state[next] != 0) continue;
            state[next] = 1;
            reachable.set(next);
            try frames.append(gpa, .{ .block = next, .edge = edge_start[next] });
        } else {
            post[post_len] = block;
            post_len += 1;
            state[block] = 2;
            frames.items.len -= 1;
        }
    }
    // Predecessors, because an immediate dominator intersects the settled ones.
    const pred_start = try gpa.alloc(u32, count + 1);
    defer gpa.free(pred_start);
    @memset(pred_start, 0);
    for (edges) |target| pred_start[target + 1] += 1;
    for (1..count + 1) |at| pred_start[at] += pred_start[at - 1];
    const preds = try gpa.alloc(u32, edges.len);
    defer gpa.free(preds);
    const cursor = try gpa.alloc(u32, count);
    defer gpa.free(cursor);
    @memcpy(cursor, pred_start[0..count]);
    for (0..count) |block| {
        for (edges[edge_start[block]..edge_start[block + 1]]) |target| {
            preds[cursor[target]] = @intCast(block);
            cursor[target] += 1;
        }
    }
    const idom = try gpa.alloc(u32, count);
    defer gpa.free(idom);
    @memset(idom, unset);
    idom[0] = 0;
    const rpo_index = try gpa.alloc(u32, count);
    defer gpa.free(rpo_index);
    for (0..post_len) |at| rpo_index[post[post_len - 1 - at]] = @intCast(at);
    var settled = false;
    while (!settled) {
        settled = true;
        // The first position in the reverse postorder is the entry, whose dominator it is by
        // definition; the walk starts one past it.
        var at = post_len - 1;
        while (at > 0) {
            at -= 1;
            const block = post[at];
            var new_idom = unset;
            for (preds[pred_start[block]..pred_start[block + 1]]) |pred| {
                // A back edge into the block names no path the other predecessors do not already
                // name, and the dominator it would read is the one being computed here.
                if (pred == block) continue;
                if (idom[pred] == unset) continue;
                new_idom = if (new_idom == unset)
                    pred
                else
                    intersectDominators(pred, new_idom, idom, rpo_index);
            }
            if (new_idom == unset) continue;
            if (idom[block] == new_idom) continue;
            idom[block] = new_idom;
            settled = false;
        }
    }
    // Children of the tree, then one walk handing every block the interval its subtree covers.
    const child_start = try gpa.alloc(u32, count + 1);
    defer gpa.free(child_start);
    @memset(child_start, 0);
    for (1..count) |block| {
        if (idom[block] == unset) continue;
        child_start[idom[block] + 1] += 1;
    }
    for (1..count + 1) |at| child_start[at] += child_start[at - 1];
    const children = try gpa.alloc(u32, child_start[count]);
    defer gpa.free(children);
    @memcpy(cursor, child_start[0..count]);
    for (1..count) |block| {
        if (idom[block] == unset) continue;
        children[cursor[idom[block]]] = @intCast(block);
        cursor[idom[block]] += 1;
    }
    var timer: u32 = 0;
    enter[0] = timer;
    timer += 1;
    try frames.append(gpa, .{ .block = 0, .edge = child_start[0] });
    while (frames.items.len != 0) {
        const frame = &frames.items[frames.items.len - 1];
        const block = frame.block;
        if (frame.edge < child_start[block + 1]) {
            const next = children[frame.edge];
            frame.edge += 1;
            enter[next] = timer;
            timer += 1;
            try frames.append(gpa, .{ .block = next, .edge = child_start[next] });
        } else {
            exit[block] = timer - 1;
            frames.items.len -= 1;
        }
    }
    return reachable;
}

/// Lowest common ancestor of two blocks in the dominator tree built so far: climb the deeper one
/// until both sit on the same branch. Both arguments must already have an immediate dominator.
fn intersectDominators(a_in: u32, b_in: u32, idom: []const u32, rpo_index: []const u32) u32 {
    var a = a_in;
    var b = b_in;
    while (a != b) {
        while (rpo_index[a] > rpo_index[b]) a = idom[a];
        while (rpo_index[b] > rpo_index[a]) b = idom[b];
    }
    return a;
}

test "the dominator intervals answer dominance over a diamond" {
    const gpa = std.testing.allocator;
    // The visibility test asks `enter[D] <= enter[B] and exit[B] <= exit[D]`, so the answer is checked
    // through that relation rather than through the numbering the walk happens to produce.
    const Dom = struct {
        fn holds(enter: []const u32, exit: []const u32, dominator: u32, block: u32) bool {
            return enter[dominator] <= enter[block] and exit[block] <= exit[dominator];
        }
    };
    // 0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3
    const edges = [_]u32{ 1, 2, 3, 3 };
    const edge_start = [_]u32{ 0, 2, 3, 4, 4 };
    var enter: [4]u32 = undefined;
    var exit: [4]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 4, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..4) |block| try std.testing.expect(reachable.isSet(block));
    // The entry dominates every block; neither arm dominates the join, and neither dominates the
    // other arm -- the two claims a one-pass walk over reverse postorder would also get right.
    for (0..4) |block| try std.testing.expect(Dom.holds(&enter, &exit, 0, @intCast(block)));
    try std.testing.expect(!Dom.holds(&enter, &exit, 1, 3));
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 3));
    try std.testing.expect(!Dom.holds(&enter, &exit, 1, 2));
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 1));
}

test "a back edge and a self loop leave the loop body under its header" {
    const gpa = std.testing.allocator;
    const Dom = struct {
        fn holds(enter: []const u32, exit: []const u32, dominator: u32, block: u32) bool {
            return enter[dominator] <= enter[block] and exit[block] <= exit[dominator];
        }
    };
    // 0 -> 1, 1 -> 2, 2 -> 1 (back edge), 2 -> 2 (self loop), 2 -> 3
    const edges = [_]u32{ 1, 2, 1, 2, 3 };
    const edge_start = [_]u32{ 0, 1, 2, 5, 5 };
    var enter: [4]u32 = undefined;
    var exit: [4]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 4, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..4) |block| try std.testing.expect(reachable.isSet(block));
    try std.testing.expect(Dom.holds(&enter, &exit, 0, 3));
    // The header dominates the body and everything the body reaches.
    try std.testing.expect(Dom.holds(&enter, &exit, 1, 2));
    try std.testing.expect(Dom.holds(&enter, &exit, 1, 3));
    // The body does not dominate the header: the entry reaches it without going through the body.
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 1));
}

test "an unreachable block keeps the sentinel so no interval test matches it" {
    const gpa = std.testing.allocator;
    // 0 -> 1; block 2 has no predecessor at all.
    const edges = [_]u32{1};
    const edge_start = [_]u32{ 0, 1, 1, 1 };
    var enter: [3]u32 = undefined;
    var exit: [3]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 3, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    try std.testing.expect(reachable.isSet(0));
    try std.testing.expect(reachable.isSet(1));
    try std.testing.expect(!reachable.isSet(2));
    try std.testing.expectEqual(std.math.maxInt(u32), enter[2]);
    try std.testing.expectEqual(std.math.maxInt(u32), exit[2]);
    // `DefinitionVisibility` consults `reachable` before the intervals, so the sentinel never decides a
    // question on its own; this pins that it cannot answer `true` by accident either way.
    try std.testing.expect(!(enter[2] <= enter[1] and exit[1] <= exit[2]));
    try std.testing.expect(!(enter[1] <= enter[2] and exit[2] <= exit[1]));
}

/// One emitted body and the material every check below reads: the body slice, the frame base and
/// result pointer the slot-alignment rule needs, the two shared-exit labels, the operand-walk miss
/// flags, and the allocator. Grouping them keeps each check from carrying eight positional values.
const EmittedBody = struct {
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base: Air.Inst.Index,
    result_ptr: ?Air.Inst.Index,
    done_label: u32,
    yield_label: u32,
    missed_refs: []const bool,
    gpa: std.mem.Allocator,

    /// Labels split the flat body into blocks: a label opens a block, and everything up to the next
    /// label belongs to it. `block_of_pos` maps each position to its block; `label_block` keeps the
    /// id-to-block map the branch walk reads.
    const Blocks = struct {
        starts: std.ArrayListUnmanaged(u32) = .empty,
        block_of_pos: []u32 = &.{},
        label_block: std.AutoHashMapUnmanaged(u32, u32) = .empty,

        fn deinit(self: *Blocks, gpa: std.mem.Allocator) void {
            self.starts.deinit(gpa);
            gpa.free(self.block_of_pos);
            self.label_block.deinit(gpa);
            self.* = .{};
        }
    };

    fn check(self: *const EmittedBody) !FailureOr(void) {
        if (self.body.len == 0) return .{ .ok = {} };
        var blocks = switch (try self.buildBlocks()) {
            .ok => |blocks| blocks,
            .failure => |failure| return .{ .failure = failure },
        };
        defer blocks.deinit(self.gpa);
        if ((try self.checkExitPair()).failureOrNull()) |failure| return .{ .failure = failure };
        var pos_of = switch (try self.buildDefinitions()) {
            .ok => |pos_of| pos_of,
            .failure => |failure| return .{ .failure = failure },
        };
        defer pos_of.deinit(self.gpa);
        if ((try self.checkAlignment()).failureOrNull()) |failure| return .{ .failure = failure };
        return self.checkVisibility(&blocks, &pos_of);
    }

    fn buildBlocks(self: *const EmittedBody) !FailureOr(Blocks) {
        var blocks = Blocks{};
        errdefer blocks.deinit(self.gpa);
        blocks.block_of_pos = try self.gpa.alloc(u32, self.body.len);
        const view = airViewOf(self.sema);
        // A label opens a block; everything up to the next label belongs to it.
        try blocks.starts.append(self.gpa, 0);
        for (self.body, 0..) |inst, pos| {
            const tag = tagOf(self.sema, inst);
            if (tag == .z_label and pos != 0) try blocks.starts.append(self.gpa, @intCast(pos));
            const block: u32 = @intCast(blocks.starts.items.len - 1);
            blocks.block_of_pos[pos] = block;
            if (tag == .z_label) {
                const id = view.extraData(Air.ZLabel, dataOf(self.sema, inst).ty_pl.payload).data.id;
                // Two labels sharing one id would have the second silently replace the first, and every
                // branch naming that id would reach the wrong block, with the dominance answers that
                // block produces following it. Ids come from a single counter, so a repeat says the
                // pass's counter disagrees with the body it emitted: the commit gate refuses it as an
                // internal check, the same channel as the duplicate instruction it looks for.
                const entry = try blocks.label_block.getOrPut(self.gpa, id);
                if (entry.found_existing) {
                    blocks.deinit(self.gpa);
                    return .{ .failure = emittedBodyFailure(.label_id_duplicate, "label_id={d}", .{id}) };
                }
                entry.value_ptr.* = block;
            }
        }
        return .{ .ok = blocks };
    }

    fn checkExitPair(self: *const EmittedBody) !FailureOr(void) {
        const view = airViewOf(self.sema);
        // The shared-exit premise every rule below relies on: a lowered body has exactly two native
        // returns, one immediately after the done label and one immediately after the yield label.
        // Every source return is rewritten to `z_br done` and every suspension to `z_br yield`, so a
        // third native return (or a return under another label) means the emitter grew a path that
        // leaves the shared pair -- exactly the shape the cancel-guard elision assumes does not exist.
        var native_ret_positions: [2]usize = undefined;
        var native_ret_count: usize = 0;
        var done_pos: ?usize = null;
        var yield_pos: ?usize = null;
        for (self.body, 0..) |inst, pos| {
            switch (tagOf(self.sema, inst)) {
                .ret, .ret_safe, .ret_load => {
                    if (native_ret_count < native_ret_positions.len) native_ret_positions[native_ret_count] = pos;
                    native_ret_count += 1;
                },
                .z_label => {
                    const id = view.extraData(Air.ZLabel, dataOf(self.sema, inst).ty_pl.payload).data.id;
                    if (id == self.done_label) done_pos = pos;
                    if (id == self.yield_label) yield_pos = pos;
                },
                else => {},
            }
        }
        if (native_ret_count != 2) {
            return .{ .failure = emittedBodyFailure(.exit_pair, "native_ret={d}", .{native_ret_count}) };
        }
        const done_at = done_pos orelse
            return .{ .failure = emittedBodyFailure(.exit_pair, "done_label={d} absent", .{self.done_label}) };
        const yield_at = yield_pos orelse
            return .{ .failure = emittedBodyFailure(.exit_pair, "yield_label={d} absent", .{self.yield_label}) };
        // The equality tests below index the instruction after each terminal label. State the bounds
        // first so the index is proved safe before the structural comparison reads it; a label at the
        // end of the body is a malformed emitted body, not a reason to trust the following test.
        if (done_at + 1 >= self.body.len or yield_at + 1 >= self.body.len) {
            return .{ .failure = emittedBodyFailure(
                .exit_pair,
                "done_label={d} yield_label={d} body_len={d}",
                .{ done_at, yield_at, self.body.len },
            ) };
        }
        if (native_ret_positions[0] != done_at + 1 or
            tagOf(self.sema, self.body[done_at + 1]) != .ret or
            native_ret_positions[1] != yield_at + 1 or
            tagOf(self.sema, self.body[yield_at + 1]) != .ret)
        {
            return .{ .failure = emittedBodyFailure(
                .exit_pair,
                "done_label={d} yield_label={d} ret_pos={d},{d}",
                .{ done_at, yield_at, native_ret_positions[0], native_ret_positions[1] },
            ) };
        }
        return .{ .ok = {} };
    }

    fn buildDefinitions(self: *const EmittedBody) !FailureOr(InstTable) {
        // Every instruction is laid down once: a second copy would hand the backend two definitions
        // of one value, and its uses would follow whichever copy came first. Positions come along
        // because the visibility test below needs a definition's block and its order.
        var pos_of: InstTable = .{};
        errdefer pos_of.deinit(self.gpa);
        try pos_of.reset(self.gpa, @intCast(self.sema.air_instructions.len));
        for (self.body, 0..) |inst, pos| {
            if (pos_of.contains(inst)) {
                pos_of.deinit(self.gpa);
                return .{ .failure = emittedBodyFailure(.duplicate, "use_tag={s}", .{@tagName(tagOf(self.sema, inst))}) };
            }
            pos_of.set(inst, @intCast(pos));
        }
        return .{ .ok = pos_of };
    }

    fn checkAlignment(self: *const EmittedBody) !FailureOr(void) {
        // The slot pointers may not claim more alignment than the frame guarantees: an aligned claim
        // is a lie LLVM acts on, and for a `@Vector` slot it becomes an aligned move that faults as
        // soon as the buffer lands low. The rule and its stop condition are in `checkSlotAlign`.
        return checkSlotAlign(self.sema, self.body, self.frame_base, self.result_ptr);
    }

    fn checkVisibility(self: *const EmittedBody, blocks: *const Blocks, pos_of: *const InstTable) !FailureOr(void) {
        const block_count: u32 = @intCast(blocks.starts.items.len);
        // Roads between blocks, built once. The visibility test below asks about a use's block and a
        // definition's block for every operand it walks, and rescanning a block per question is what
        // made this check quadratic in the instruction count.
        var edges: std.ArrayListUnmanaged(u32) = .empty;
        defer edges.deinit(self.gpa);
        var dispatched: std.ArrayListUnmanaged(u32) = .empty;
        defer dispatched.deinit(self.gpa);
        const edge_start = try self.gpa.alloc(u32, @as(usize, block_count) + 1);
        defer self.gpa.free(edge_start);
        for (0..block_count) |block| {
            edge_start[block] = @intCast(edges.items.len);
            try collectBlockTargets(self.sema, self.body, blocks.starts.items, &blocks.label_block, @intCast(block), self.gpa, &edges);
        }
        edge_start[block_count] = @intCast(edges.items.len);
        const enter = try self.gpa.alloc(u32, block_count);
        defer self.gpa.free(enter);
        const exit = try self.gpa.alloc(u32, block_count);
        defer self.gpa.free(exit);
        var reachable = try dominatorIntervals(self.gpa, block_count, edges.items, edge_start, enter, exit);
        defer reachable.deinit(self.gpa);
        // Walk every block with the definitions visible at each instruction: the ones in blocks that
        // dominate it, plus the ones already laid down in the block itself. Each block hands the walk
        // its own range, so a use is answered from dominance plus block-local order, not from a
        // materialized set of definitions.
        var walker = RefReader{ .sema = self.sema };
        for (0..block_count) |block| {
            const lo: usize = blocks.starts.items[block];
            const hi: usize = if (block + 1 < block_count) blocks.starts.items[block + 1] else self.body.len;
            var visibility = DefinitionVisibility{
                .sema = self.sema,
                .pos_of = pos_of,
                .block_of_pos = blocks.block_of_pos,
                .enter = enter,
                .exit = exit,
                .reachable = &reachable,
                .at_block = @intCast(block),
                .at_pos = @intCast(lo),
            };
            var pos = lo;
            while (pos < hi) : (pos += 1) {
                const inst = self.body[pos];
                const inst_idx = @intFromEnum(inst);
                // A flagged instruction names an operand the walk does not report, so the check below
                // would read a short operand list and pass on a shape it cannot see.
                if (inst_idx < self.missed_refs.len and self.missed_refs[inst_idx]) {
                    return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d} pos={d}", .{
                        @tagName(tagOf(self.sema, inst)), inst_idx, pos,
                    }) };
                }
                visibility.at_pos = @intCast(pos);
                const result = try walker.visit(inst, .{ .check = .{ .visibility = &visibility } });
                if (!result.ok) {
                    return .{ .failure = try self.explainInvisibleOperand(&walker, &visibility, pos_of, blocks, block, pos, inst) };
                }
            }
        }
        return .{ .ok = {} };
    }

    /// Explain a failed visibility walk. The walk answered "no" for one of two different reasons,
    /// and the message says which. An operand the emitter laid down before its definition means the
    /// pass wrote a body it cannot justify; a tag the walk cannot decode at all is a shape it refuses
    /// rather than a body it produced. The scan runs first because finding the operand is what tells
    /// the two apart, and the message that names the wrong one sends the reader looking for a missing
    /// feature instead of a misordered body.
    fn explainInvisibleOperand(
        self: *const EmittedBody,
        walker: *RefReader,
        visibility: *const DefinitionVisibility,
        pos_of: *const InstTable,
        blocks: *const Blocks,
        block: usize,
        pos: usize,
        inst: Air.Inst.Index,
    ) !Failure {
        var invisible = false;
        for (0..self.sema.air_instructions.len) |candidate_usize| {
            const candidate: Air.Inst.Index = @enumFromInt(candidate_usize);
            if (visibility.contains(candidate)) continue;
            const hit = try walker.visit(inst, .{ .find = candidate });
            if (!hit.found) continue;
            invisible = true;
            log.debug("verify-operand: candidate_inst={d} candidate_tag={s} use_tag={s} use_pos={d}", .{
                candidate_usize, @tagName(tagOf(self.sema, candidate)), @tagName(tagOf(self.sema, inst)), pos,
            });
            // A store names two operands and the walker may read only one of them, so the shape it was
            // handed has to be on the record: a low AIR index is a source instruction, one past the end
            // of the body at plan time is material the pass built that captured an operand before the
            // redirect ran.
            switch (tagOf(self.sema, inst)) {
                .store, .store_safe => {
                    const bin = dataOf(self.sema, inst).bin_op;
                    log.debug("verify-store: inst={d} air_len={d} ptr_tag={s} value_tag={s}", .{
                        @intFromEnum(inst),
                        self.sema.air_instructions.len,
                        if (bin.lhs.toIndex()) |idx| @tagName(tagOf(self.sema, idx)) else "const",
                        if (bin.rhs.toIndex()) |idx| @tagName(tagOf(self.sema, idx)) else "const",
                    });
                },
                else => {},
            }
            const def = pos_of.get(candidate);
            const def_pos: u32 = def orelse @intCast(self.body.len);
            const def_block: u32 = if (def) |at| blocks.block_of_pos[at] else std.math.maxInt(u32);
            log.debug("verify-dominance: def_pos={d} use_pos={d} def_block={d} use_block={d}", .{
                def_pos, pos, def_block, block,
            });
            break;
        }
        if (invisible) {
            return emittedBodyFailure(.dominance, "use_tag={s} block={d}", .{
                @tagName(tagOf(self.sema, inst)), block,
            });
        }
        // No operand explains it, so the tag itself is what the walk cannot decode.
        return instructionFailure("operand-walk", tagOf(self.sema, inst));
    }
};

/// Check one emitted flat body before the pass commits it: every instruction lands exactly once,
/// every instruction an operand names is already defined on every path that reaches the use, and
/// no slot pointer the body dereferences claims more alignment than its storage actually has.
/// The backend reports a broken module without naming the body; failing here keeps the failure
/// inside the pass, where the returned failure is the report. An instruction the operand walk
/// cannot answer for carries a shape failure (`instruction`), so the wording names the construct
/// instead of the stage that noticed it.
///
/// A program shape never panics here.
fn checkEmittedBody(
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base: Air.Inst.Index,
    result_ptr_inst: ?Air.Inst.Index,
    done_label: u32,
    yield_label: u32,
    missed_refs: []const bool,
    gpa: std.mem.Allocator,
) !FailureOr(void) {
    const emitted = EmittedBody{
        .sema = sema,
        .body = body,
        .frame_base = frame_base,
        .result_ptr = result_ptr_inst,
        .done_label = done_label,
        .yield_label = yield_label,
        .missed_refs = missed_refs,
        .gpa = gpa,
    };
    return emitted.check();
}

/// Assert the stack-local placement on the body the backend will see.
///
/// The decision runs on the plan that exists before `expandSpawn` splices the spawn prologue and
/// before the emitter appends its own stores and loads; both can name a stack local's `alloc`
/// through an instruction `classify` never saw. The pass produced both sides, so a violation is an
/// internal invariant, not a program shape: it aborts through `abortCompilation` instead of
/// returning a `Failure`, because a refusal would read as an unsupported shape and send the reader
/// looking at their own program. The `SemaError` channel carries only the operand walk's allocation
/// failure -- a failed allocation is the environment's, not the program's.
///
/// A laid-down use is a node of the rebuilt emission order, so the same segment query the placement
/// used can be asked again on the final graph. A use the emitter appended has no node: every such
/// use the pass builds stores the address *value* (a spill store at the definition, or the spawn
/// prologue's copy into the child frame, which sits before the first call), so anything else is the
/// access this assertion exists to catch.
///
/// `checkEmittedBody`'s dominance test catches the same later-segment uses today: a continuation is
/// entered by the drive dispatch, not by the suspended block, so the `alloc`'s block cannot dominate
/// it. This assertion does not rely on that property -- it asks the placement's own criterion -- so a
/// change to how the emitter exposes a continuation cannot silently drop the guard.
fn assertLocalPlacements(
    sema: *Sema,
    body: []const Air.Inst.Index,
    layout: *const SlotLayout,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    if (layout.local_stack.count() == 0) return;
    var walker = RefReader{ .sema = sema };
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    for (body) |inst| {
        collected.clearRetainingCapacity();
        const outcome = try walkInstruction(&walker, inst, .{ .collect = &collected });
        if (!outcome.ok) abortCompilation(
            "the emitted body holds a tag the operand walk cannot read: tag={s}",
            .{@tagName(tagOf(sema, inst))},
        );
        for (collected.items) |operand| {
            if (!layout.local_stack.contains(operand)) continue;
            if (emission_order.pos_of.contains(inst)) {
                // An escaping use has no same-segment exception: the holder can read the address
                // after this drive, whatever segment the use itself runs in. The question is asked
                // of the tag alone, which is what makes the guard independent of the site: a plain
                // call is `escape` in the table, and the one call that is not an escape -- a spawn's
                // first drive -- has already been replaced by `expandSpawn` with the erased entry
                // call, whose operands are the task, the frame and the result location. So a call
                // left in this body is an ordinary one, and the table's answer covers it.
                const tag = tagOf(sema, inst);
                if (LocalAddress.escapesByTag(tag)) abortCompilation(
                    "a stack local is used by an escaping tag: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tag) },
                );
                if (graph.crossesSuspend(&emission_order.pos_of, operand, inst)) abortCompilation(
                    "a stack local is used in a later segment: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tag) },
                );
                continue;
            }
            switch (tagOf(sema, inst)) {
                .store, .store_safe => {
                    const bin = dataOf(sema, inst).bin_op;
                    // The appended stores the pass builds write the address *value* into a slot; a
                    // store whose destination is the stack local itself would be an access this
                    // check cannot classify (it has no graph node), so it is refused here too.
                    if (bin.lhs.toIndexAllowNone()) |lhs| {
                        if (lhs == operand) abortCompilation(
                            "a stack local's storage is a pass-appended store target: local_inst={d} store={d}",
                            .{ @intFromEnum(operand), @intFromEnum(inst) },
                        );
                    }
                    if (bin.rhs.toIndexAllowNone() == operand) continue;
                    abortCompilation(
                        "a stack local is a pass-appended store operand but not its value: local_inst={d} store={d}",
                        .{ @intFromEnum(operand), @intFromEnum(inst) },
                    );
                },
                else => abortCompilation(
                    "a stack local is used by a pass-appended tag: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tagOf(sema, inst)) },
                ),
            }
        }
    }
}

/// Every pointer the pass takes out of the frame must claim exactly the alignment the frame
/// guarantees, and nothing more.
///
/// The layout side of the same promise is `FrameLayout.requireSlotAlign`: a slot whose declaration
/// asks for more than its type's alignment records that on the frame tuple's field metadata, which
/// is what lets the pointers here keep the natural type instead of encoding the demand twice.
///
/// The frame arrives as the byte slice `spawn_alloc` returned, and the result pointer a callee writes
/// through points into its caller's frame for the same reason. The frame base cast is not checked
/// itself, since nothing dereferences it: every field pointer taken from it is, which is how the
/// pass reaches its slots. The arm path casts the frame again per arm and is not covered here; it
/// takes the same pointer types from the same place. Keep the check: the allocation is requested
/// with the alignment of both halves and the frame offset is padded up to it, so a slot pointer
/// claiming anything the frame does not guarantee is a regression.
///
/// NOTE: the walk deliberately stops at the pointers the pass itself takes from the frame base.
/// Following it through user `bitcast`s would flag pointer types the program asked for, for locals
/// that live in the frame: a `*@Vector(4, u32)` from a promoted local claims the vector alignment
/// the source language promises, and that claim is true by construction -- the frame offset is
/// padded to the frame's alignment and the allocation base carries it. So the demand is the natural
/// type, which a byte-aligned placeholder no longer satisfies; a site that builds the placeholder
/// fails here rather than at the first misaligned access (`tests/vector-value-cross.zig`).
///
/// Returns a failure like `checkEmittedBody` when a frame-derived pointer carries the wrong
/// alignment.
fn checkSlotAlign(
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base: Air.Inst.Index,
    result_ptr_inst: ?Air.Inst.Index,
) Zcu.SemaError!FailureOr(void) {
    const zcu = sema.pt.zcu;
    const view = airViewOf(sema);
    for (body) |inst| {
        const from_frame = switch (tagOf(sema, inst)) {
            .struct_field_ptr => blk: {
                const field = view.extraData(Air.StructField, dataOf(sema, inst).ty_pl.payload).data;
                const base = field.struct_operand.toIndexAllowNone() orelse break :blk false;
                break :blk base == frame_base;
            },
            else => false,
        };
        const is_result_ptr = if (result_ptr_inst) |idx| inst == idx else false;
        if (!from_frame and !is_result_ptr) continue;
        const ty = view.typeOfIndex(inst, &zcu.intern_pool);
        const want = try naturalPtrType(sema.pt, ty.childType(zcu));
        if (ty.toIntern() != want.toIntern()) {
            return .{ .failure = emittedBodyFailure(.slot_align, "use_tag={s}", .{@tagName(tagOf(sema, inst))}) };
        }
    }
    return .{ .ok = {} };
}

/// The hidden parameters must stay inside their own region.
///
/// `task`, `frame` and `result` address three byte ranges of one allocation: the head, the frame
/// (trailing the head, or inlined as a caller's frame child slot), and the result slot (the head's
/// `.done` payload at the root, a caller slot under `zcall`). The ABI's parameter attributes rest on
/// those ranges staying disjoint -- the backend states each one's true alignment and extent on the
/// erased pointers -- so a write that named a whole region would hand LLVM a promise the program
/// does not keep. Two facts keep the ranges disjoint today: state transitions change the union tag
/// only (`set_union_tag`, never a whole-union store), and every writer names bytes through a
/// field/element pointer (that is also why the ABI states no `noalias`: the caller reads the result
/// back through the head and through its own frame while all three pointers live in one allocation).
///
/// This check enforces the second fact on the emitted body: a store whose destination's element type
/// is the head, the state union, or the frame aborts here instead of reaching the backend as an
/// over-wide claim. Two boundaries are deliberate. Only the tags the pass itself emits are walked: a
/// typed bulk copy (`@memcpy` over a laundered `[]@Task()`) is user-reachable and would turn this
/// tripwire into an internal abort on someone else's program, while a byte-level copy through a
/// `[*]u8` carries no typed region to recognize -- such programs are already outside the runtime's
/// contract, and no type-level gate can follow a laundered pointer. A user *store* to either region
/// needs no coverage here for the same reason it needs none elsewhere: the frontend refuses it by
/// type (`cannot assign to the whole @Task()`), whatever the pointer was cast from.
fn assertHiddenRegionsStayTyped(
    sema: *Sema,
    body: []const Air.Inst.Index,
    task_ty: ?Type,
    frame_ty: Type,
) Zcu.SemaError!void {
    const zcu = sema.pt.zcu;
    const ip = &zcu.intern_pool;
    const view = airViewOf(sema);
    const state_ty: ?Type = if (task_ty) |head| head.fieldType(TaskHeadLayout.state, zcu) else null;
    for (body) |inst| {
        const tag = tagOf(sema, inst);
        const dest: Air.Inst.Ref = switch (tag) {
            .store, .store_safe => dataOf(sema, inst).bin_op.lhs,
            else => continue,
        };
        const dest_ty = view.typeOf(dest, ip);
        if (dest_ty.zigTypeTag(zcu) != .pointer) continue;
        const region = dest_ty.childType(zcu).toIntern();
        const hits_state = if (state_ty) |state| region == state.toIntern() else false;
        const hits_task = if (task_ty) |head| region == head.toIntern() else false;
        if (region == frame_ty.toIntern()) {
            abortCompilation("z lowering wrote the frame as a whole (use_tag={s})", .{@tagName(tag)});
        }
        if (hits_state) {
            abortCompilation("z lowering wrote the task state union as a whole (use_tag={s} inst={d} lhs_tag={s} value_tag={s})", .{
                @tagName(tag),
                @intFromEnum(inst),
                if (dataOf(sema, inst).bin_op.lhs.toIndexAllowNone()) |lhs| @tagName(tagOf(sema, lhs)) else "const",
                if (dataOf(sema, inst).bin_op.rhs.toIndexAllowNone()) |rhs| @tagName(tagOf(sema, rhs)) else "const",
            });
        }
        if (hits_task) {
            abortCompilation("z lowering wrote the task head as a whole (use_tag={s})", .{@tagName(tag)});
        }
    }
}

/// Swap an inferred-error-set union for its resolved concrete union. Reads only the post-body memo
/// (callers run after the owning body is analyzed). `null` means the set is still open -- the caller
/// fails loudly rather than sizing a guess; an allocation failure propagates instead, the way
/// `naturalPtrType` leaves it, so a report of "unresolved" keeps naming the fact it actually saw.
fn resolveIesUnion(pt: Zcu.PerThread, ty: Type) std.mem.Allocator.Error!?Type {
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

/// The real `@Task()` type behind a zfn's erased task parameter: the hidden parameter erases to
/// `*anyopaque`, so its layout is unusable and the registry has to supply the real one
/// (`Zcu.zTaskTypeOf` owns the key chain). The compilation's one context type stands behind every
/// zfn's erased parameter; a miss means the registration never happened, and a caller that needs the
/// layout has to refuse rather than guess.
fn taskTypeOfZFn(zcu: *Zcu, func_index: InternPool.Index) ?Type {
    const task_ty = zcu.zTaskTypeOf(func_index) orelse return null;
    return Type.fromInterned(task_ty);
}

/// Pointer type for storage whose address carries the pointee's own alignment. Every site uses this
/// form now: the allocation base is aligned to the task's and the frame's alignment, the frame offset
/// is padded so the frame starts aligned, and a typed frame field therefore yields a naturally
/// aligned address. Promising less than the
/// address offers is not merely wasteful -- LLVM treats an atomic or vector access through a
/// byte-aligned pointer as unaligned -- so `checkEmittedBody` rejects any frame-derived pointer that
/// still asks for byte alignment, which turns a missed site into a failure rather than a misaligned
/// access.
fn naturalPtrType(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Type {
    return pt.ptrType(.{
        .child = pointee.toIntern(),
    });
}

// ==== Lowering entry and plan walk ====

/// Lower one zfn body with the flat emitter under a snapshot: it owns the whole body or none of
/// it, so a failure restores the AIR to the state the pass found it in. The frame keys are dropped
/// too, because publication happens mid-plan -- before a spawn expansion and a plan rebuild that can
/// still fail -- so a failed path may have registered one. The entry's rule is "failure means
/// nothing registered", and this line is what makes it true wherever the path ends.
fn lowerZFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!FailureOr(void) {
    var snapshot = try AirSnapshot.capture(sema);
    defer snapshot.release(sema);
    const outcome = try emitPlan(pt, func_index, sema);
    if (outcome.failureOrNull()) |failure| {
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = failure };
    }
    if (try checkLoweredAir(sema)) |violation| {
        log.debug("rollback: func={d}", .{@intFromEnum(func_index)});
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = .{ .internal = .{ .check = .{ .lowered_air = violation } } } };
    }
    return .{ .ok = {} };
}

/// One function's planning session: the body tree of its bodies, the flat plan built over it, the
/// emission order recorded over that plan, and the spill plan and control-flow graph derived from
/// it -- plus the lowering context they all read. A spawn expansion that changes the body rebuilds
/// it from the AIR as it then stands.
///
/// Each step that follows took five to eight positional parameters before it took the session, and
/// the rebuild after a spawn expansion repeated every one of them; naming the state they share is
/// what lets a step say `session` and nothing else. What a step *produces* stays out of the struct:
/// `buildPlanTables` hands its tables back, and the frame, together with the spill slot numbers it
/// reserves, belongs to `SlotLayout`.
///
/// The name is not `segment`: a segment is the placement unit (`SuspensionGraph` classifies each read's
/// suspend crossing against it), while one session plans one function and contains every segment of it.
const PlanSession = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,

    body_tree: BodyTree,
    plan: FlatPlan,
    emission_order: EmissionOrder,
    spill: SpillPlan,
    /// The control-flow graph over the emission order and its suspend-crossing bitsets. Rebuilt with
    /// the plan (the graphs describe the body the plan describes), and dead once the frame is sized.
    graph: SuspensionGraph,

    /// Build a session in place. In place rather than by value because the emission order borrows the
    /// other fields: a `PlanSession` copied away would leave that borrow pointing into the original.
    /// Every field is named here, so one added later is a compile error rather than memory `deinit`
    /// reads blind.
    fn init(
        session: *PlanSession,
        pt: Zcu.PerThread,
        sema: *Sema,
        func_index: InternPool.Index,
    ) Zcu.SemaError!void {
        session.* = .{
            .pt = pt,
            .sema = sema,
            .func_index = func_index,
            .body_tree = .{},
            .plan = .{},
            .spill = .{},
            .emission_order = undefined,
            .graph = .{ .gpa = pt.zcu.gpa },
        };
        // Last, once the fields it borrows exist.
        session.emission_order = session.newEmissionOrder();
    }

    fn allocator(session: *const PlanSession) std.mem.Allocator {
        return session.pt.zcu.gpa;
    }

    fn deinit(session: *PlanSession) void {
        const gpa = session.allocator();
        session.body_tree.deinit(gpa);
        session.plan.deinit(gpa);
        session.emission_order.deinit();
        session.spill.deinit(gpa);
        session.graph.deinit();
    }

    /// Re-derive the plan layer after a spawn expansion appended instructions and spliced them into
    /// bodies, so the tables describing the pre-expansion body are stale. The frame is not rebuilt
    /// (a caller has already sized a task from its published type).
    ///
    /// The spill slot *numbering* survives: those slots were reserved in the frame, and the re-derived
    /// analysis only decides which definitions need one -- the caller's signature check proves that
    /// set is unchanged. So the map stays where it is instead of being carried across the reset by
    /// hand; `SpillPlan.deinit` would free it, so a reset that dropped the whole plan would have to
    /// empty the field first and move the map back in afterwards.
    fn reset(session: *PlanSession) void {
        const gpa = session.allocator();
        session.body_tree.deinit(gpa);
        session.plan.deinit(gpa);
        session.emission_order.deinit();
        session.spill.defs.deinit(gpa);
        session.spill.ty_of.deinit(gpa);
        session.body_tree = .{};
        session.plan = .{};
        session.spill.defs = .empty;
        session.spill.ty_of = .empty;
        session.spill.total_count = 0;
        session.spill.total_bytes = 0;
        session.graph.deinit();
        session.graph = .{ .gpa = gpa };
        session.emission_order = session.newEmissionOrder();
    }

    /// The emission order borrows the plan's lowered-try table, so a rebuild points it at the plan
    /// that owns that table at that moment.
    fn newEmissionOrder(session: *PlanSession) EmissionOrder {
        return .{
            .sema = session.sema,
            .body_tree = &session.body_tree,
            .gpa = session.allocator(),
            .lowered_try_of = &session.plan.lowered_try_of,
        };
    }
};

/// Build the body tree and the flat plan over the body as it stands, then audit the plan. Both are
/// pure data over the current AIR, which is why the emitter can run this again after a spawn
/// expansion changed the body: the lowering tries themselves are not re-run (their stand-ins are
/// already in the AIR), and the caller carries `session.plan.lowered_try_of` across the rebuild.
fn buildPlan(
    session: *PlanSession,
    /// Lowered-try provenance to adopt instead of discovering it again. A rebuild runs after the
    /// lowering already left its stand-ins in the body, so the table travels with the plan; the
    /// caller hands over ownership and clears its own copy.
    carried_tries: ?*std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry),
) Zcu.SemaError!FailureOr(void) {
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    try body_tree.scanBodies(sema, session.func_index, airViewOf(sema).getMainBody());
    if (!body_tree.complete) {
        // An audit outranks a shape: a body range that did not fit also makes bodies look
        // unvisited, so the shape reason would blame a construct the program did not write.
        if (body_tree.audit != .none) {
            return .{ .failure = .{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit } } } };
        } else {
            const shape: Failure.Shape = switch (body_tree.reason) {
                // The reason and the user-facing shape name the same fact; the switch stays exhaustive
                // so a second reason cannot reach the report without a mapping.
                .nesting_limit => .nesting_limit,
                .none => abortCompilation("body-tree walk failed without a cause", .{}),
            };
            return .{ .failure = .{ .shape = shape } };
        }
    }
    plan.* = try buildFlatPlan(sema, body_tree);
    if (carried_tries) |carried| {
        plan.lowered_try_of = carried.*;
        carried.* = .empty;
    }
    plan.missed_refs = try scanMissedRefs(sema, session.allocator());
    if (checkPlan(session)) |audit_reason| {
        log.debug("plan-audit-fail: reason={s}", .{audit_reason});
        return .{ .failure = .{ .internal = .{ .check = .{ .plan_audit = audit_reason } } } };
    }
    return .{ .ok = {} };
}

/// What the frame was built from, captured before a spawn expansion appends anything, so the
/// rebuild can prove the published frame still fits the body. Three facts are re-derived and compared
/// (the pc type, the suspend-point list, the spill set); the rest of the frame's inputs -- locals, call
/// results, value containers, resume values, loop-switch operands -- are collected once and never
/// re-collected, so what keeps them valid is that the expansion appends nothing able to feed one (see
/// `isSpawnExpansionInst`). A difference means the body would disagree with the allocation a caller
/// already sized from that frame, so the check aborts rather than emitting it.
///
/// The spill set is the whole of what the rebuild must re-ask about slots: the rebuild carries the
/// definition-to-slot map instead of re-deriving it, and `SlotLayout.init` numbers slots by iterating
/// that same set in order over a frame that is not rebuilt, so an equal list means the carried
/// numbers are what a rebuild would have produced. The slot's *size* comes from the definition's
/// type, which the comparison does not read; that is safe because the expansion preserves the type
/// of every instruction it rewrites (`z_spawn` keeps its `Eu`, `z_call` becomes a tag that carries
/// no value) and appends nothing a spill set can contain.
const FrameSignature = struct {
    inst_count: u32,
    pc_ty: Type,
    suspend_points: []Air.Inst.Index,
    spill_defs: []Air.Inst.Index,

    fn capture(
        gpa: std.mem.Allocator,
        inst_count: u32,
        plan: *const FlatPlan,
        spill: *const SpillPlan,
    ) Zcu.SemaError!FrameSignature {
        var signature = FrameSignature{
            .inst_count = inst_count,
            .pc_ty = plan.pc_ty,
            .suspend_points = &.{},
            .spill_defs = &.{},
        };
        errdefer signature.deinit(gpa);
        signature.suspend_points = try gpa.dupe(Air.Inst.Index, plan.suspend_points.items);
        signature.spill_defs = try gpa.dupe(Air.Inst.Index, spill.defs.items);
        return signature;
    }

    fn deinit(self: *FrameSignature, gpa: std.mem.Allocator) void {
        gpa.free(self.suspend_points);
        gpa.free(self.spill_defs);
        self.* = undefined;
    }

    /// Abort unless the rebuilt plan still fits the published frame. Every comparison names the fact
    /// that differs, because a hit here means the expansion and the frame disagree about a slot and
    /// no later check can repair it. `try` is for the operand walk's own failure: an allocation that
    /// fails while a check runs is still an allocation that failed.
    fn assertMatches(
        self: *const FrameSignature,
        pt: Zcu.PerThread,
        plan: *const FlatPlan,
        spill: *const SpillPlan,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        layout: *const SlotLayout,
    ) Zcu.SemaError!void {
        if (plan.pc_ty.toIntern() != self.pc_ty.toIntern()) {
            abortCompilation("spawn expansion changed the program-counter type the frame sized", .{});
        }
        if (!std.mem.eql(Air.Inst.Index, self.suspend_points, plan.suspend_points.items)) {
            abortCompilation("spawn expansion changed the suspend-point list the frame sized", .{});
        }
        if (!std.mem.eql(Air.Inst.Index, self.spill_defs, spill.defs.items)) {
            abortCompilation("spawn expansion moved a value across a suspension the published frame has no slot for", .{});
        }
        // Every use the expansion added must stay in the segment that owns the storage it reads: a
        // value the frame did not take -- an entry-zone alloca or the yield payload the driver wrote --
        // lives for one drive, so a read a suspension stands between would take the next drive's
        // unwritten storage. The answer comes from the same graph query the placement passes use, not
        // from a position comparison: a value a suspend point delivers starts its segment at the
        // continuation and never counts the suspension that delivered it, and a loop carries a read
        // around to execute past a suspension without changing the position at which it was written
        // down. The anchor here is the value's own instruction, which for a container is wider than
        // the delivery its placement compares against -- and safely so, because the delivery is in
        // the container's segment, so a suspension between delivery and read is one between the
        // container and the read too.
        // The scan covers the instructions appended since the capture -- those are the ones the
        // expansion added -- and the spill comparison above is the other half: the rebuild re-derived
        // the spill set over the whole rewritten body, so a value that now has to cross a suspension is
        // named there instead.
        const sema = emission_order.sema;
        const air_len: u32 = @intCast(sema.air_instructions.len);
        var walker = RefReader{ .sema = sema };
        var operands: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer operands.deinit(pt.zcu.gpa);
        var inst_idx: u32 = self.inst_count;
        while (inst_idx < air_len) : (inst_idx += 1) {
            const inst: Air.Inst.Index = @enumFromInt(inst_idx);
            // The frame's remaining inputs were collected before the expansion and are never
            // re-collected, so this is what proves they cannot have changed: nothing able to feed one
            // was appended. A value-carrying container or an `alloc` here would take a slot the
            // published frame does not have.
            if (!isSpawnExpansionInst(sema, inst)) {
                abortCompilation("spawn expansion built {s}, which the published frame was not sized for", .{
                    @tagName(tagOf(sema, inst)),
                });
            }
            operands.clearRetainingCapacity();
            const outcome = try walkInstruction(&walker, inst, .{ .collect = &operands });
            // Every tag above is one this walk reads, so an abstention means the walk regressed --
            // and an instruction it skips is a read of a value placed outside the frame, which the
            // scan below never sees.
            if (!outcome.ok) {
                abortCompilation("spawn expansion built a {s} instruction the operand walk does not read", .{
                    @tagName(tagOf(sema, inst)),
                });
            }
            // An instruction the walk records is one the body lays down; the graph answers
            // `unknown` for anything else, which would read as a crossing. The walk is also what
            // says the operand is laid down at all, so a superseded index on either side is skipped.
            if (!emission_order.pos_of.contains(inst)) continue;
            for (operands.items) |operand| {
                const outside_frame = layout.local_stack.contains(operand) or
                    layout.call_result_stack.contains(operand) or
                    layout.value_container_stack.contains(operand) or
                    layout.yield_direct.contains(operand);
                if (!outside_frame) continue;
                if (!emission_order.pos_of.contains(operand)) continue;
                if (graph.crossesSuspend(&emission_order.pos_of, operand, inst)) {
                    abortCompilation("spawn expansion reads off-frame value {d} across a suspension", .{
                        @intFromEnum(operand),
                    });
                }
            }
        }
    }
};

/// Build the emission order and the spill plan. The order tables are sized here, once the lowering
/// tries have appended every stand-in they will: the recording only covers body members, all of them
/// Sema-era indices, and a query for an instruction appended after this point is a query about
/// something no recording saw.
fn buildEmissionOrder(session: *PlanSession) Zcu.SemaError!FailureOr(void) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    const emission_order = &session.emission_order;
    const spill = &session.spill;
    const gpa = pt.zcu.gpa;
    const order_inst_count: u32 = @intCast(sema.air_instructions.len);
    try emission_order.pos_of.reset(gpa, order_inst_count);
    try emission_order.next_in_body.reset(gpa, order_inst_count);
    emission_order.body_of_node.clearRetainingCapacity();
    try emission_order.first_of.resize(gpa, body_tree.bodies.items.len);
    @memset(emission_order.first_of.items, no_node);
    try emission_order.recorded_bodies.resize(gpa, body_tree.bodies.items.len);
    @memset(emission_order.recorded_bodies.items, false);
    if (!try emission_order.recordBody(0)) {
        return .{ .failure = decodeAirFailure("emission-order") };
    }
    // A cleanup body is not reachable from the entry body, so it needs an explicit walk. That walk
    // is what records its members at all -- the graph reads a cleanup body as an island entered from
    // the cancel arm, past every suspend point, which is where that arm runs -- and what lets the
    // whole-AIR rewrites treat the cleanup as an ordinary consumer of a call result. Without it a
    // cleanup reading the zcall result kept the z instruction operand, which nothing defines, and
    // the emitted-body check refused the body. The bodies come from the body tree (the cleanups the
    // entry-body walk could not reach), not from a site list: `walk` memoizes, so a container inside
    // a cleanup already visited by an earlier iteration is not recorded twice.
    for (body_tree.bodies.items, 0..) |info, body_id| {
        if (info.body_kind != .cleanup_body) continue;
        if (!try emission_order.recordBody(@intCast(body_id))) {
            return .{ .failure = decodeAirFailure("emission-order-cleanup") };
        }
    }
    // The placement rules ask whether a suspension runs between a definition and its read, which is a
    // question about the control flow the emission order just laid out. Building the graph here keeps it
    // on the tables the recording filled and ahead of its first consumer.
    session.graph.deinit();
    session.graph = switch (try buildSuspensionGraph(gpa, sema, body_tree, emission_order)) {
        .ok => |graph| graph,
        .failure => |failure| return .{ .failure = failure },
    };
    if ((try analyzeSpills(pt, sema, emission_order, &session.graph, plan.missed_refs, spill)).failureOrNull()) |failure|
        return .{ .failure = failure };
    return .{ .ok = {} };
}

// ==== Emit plan ====

/// Emit one function from its plan: the prologue (frame access, result pointer, parameter
/// loads, entry dispatch) lands first, then the recursive walk lays the bodies down. Both run
/// under the caller's snapshot, so any refusal leaves the AIR as it was.
/// Everything the layout and the emitter read back after the body has been planned: the call-site map,
/// the values that need a delivery slot, and the function-level storage the prologue rewires. It is
/// built before the frame because the frame sizes what these tables ask for, and it outlives the
/// frame because the emitter reads it again when it places the reads.
const PlanTables = struct {
    call_site_of: std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite) = .empty,
    /// Value containers whose slot went to the entry zone: every read of one stays in the segment
    /// that produces it, so the slot need not survive a suspension.
    value_containers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    value_container_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Real Task layout of this zfn, for the cancel guard. A body with no call site never reads
    /// it, so a miss only forbids a call-site body.
    task_ty: ?Type = null,
    /// Call sites whose single delivery shape carries the callee's write itself (`direct`): the
    /// function result location, a container's own slot, a store's destination, or the slot of the
    /// loop switch a dispatch re-enters.
    call_result_target: std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget) = .empty,
    /// Instructions whose store the callee's write already fills: a `store` of the call result (the
    /// child wrote that destination) and a `switch_dispatch` whose next operand is the result (the
    /// child wrote the loop-switch slot the store would have written). The emitter lays no store
    /// down for either, and neither reads the value; the dispatch keeps its jump.
    store_filled: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
    /// The derivations of every admitted store delivery's destination, sliced by
    /// `DeliveryPlace.step_pos`/`step_count`. The admission appends and the emitter replays by
    /// position, so the place whose steps the delivery derives cannot change under a later rewrite.
    delivery_steps: std.ArrayListUnmanaged(DeliveryStep) = .empty,
    /// Cells a store delivery reads back after the label (`DeliveryStep.load`), marked before the
    /// frame layout because the mark is what keeps their bytes there (`singleWrittenCell`).
    delivery_cells: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
    /// Call sites whose result the loop switch's own slot holds; the value names the
    /// `switch_dispatch` whose store the callee's write replaces. Filled when the site is collected;
    /// `SlotLayout` keeps the entry only when every read of the result stays in the segment that
    /// resumes past the call (the slot is an entry-zone alloca, reissued every drive), and otherwise
    /// drops it for a frame slot, which gives the dispatch its store back.
    dispatch_delivery: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
    /// Frame slot a call result lands in when no single delivery shape can carry it; the
    /// callee writes it and every consumer reads it.
    call_result_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    call_result_slot_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Locals the promotion decision left on the stack: the prologue assigns them no frame slot,
    /// so the body has to lay their `alloc` down for the storage to have a definition.
    local_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    local_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Suspend points whose value has no runtime bits: a yield whose resume type has none needs no
    /// resume value save, and a call whose result has none needs no delivery location. So both take
    /// the value path instead -- every reader names the type's one value (see `placeZeroWidthReads`).
    zero_width_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
    zero_width_calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
    yield_slot_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Frame slot a yield's resume value lands in. Only a read that crosses a further suspension
    /// needs one: the next resume overwrites the payload the driver wrote, so the resume value save
    /// is what outlives it.
    yield_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Call sites whose done path is a pure return and whose site has no live plain defer. The
    /// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
    /// present, its taken and skipped arms both reach the shared done exit and the drive tail still
    /// translates a set flag to `.canceled`. See `collectCallTails`.
    cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

    fn deinit(self: *PlanTables, gpa: std.mem.Allocator) void {
        var site_it = self.call_site_of.valueIterator();
        while (site_it.next()) |site| {
            site.user_args.deinit(gpa);
        }
        self.call_site_of.deinit(gpa);
        self.value_containers.deinit(gpa);
        self.value_container_slot.deinit(gpa);
        self.call_result_target.deinit(gpa);
        self.store_filled.deinit(gpa);
        self.delivery_steps.deinit(gpa);
        self.delivery_cells.deinit(gpa);
        self.dispatch_delivery.deinit(gpa);
        self.call_result_slot.deinit(gpa);
        self.call_result_slot_requests.deinit(gpa);
        self.local_insts.deinit(gpa);
        self.local_slot.deinit(gpa);
        self.ret_ptr_insts.deinit(gpa);
        self.zero_width_yields.deinit(gpa);
        self.zero_width_calls.deinit(gpa);
        self.yield_slot_requests.deinit(gpa);
        self.yield_slot.deinit(gpa);
        self.cancel_guard_elided.deinit(gpa);
    }

    /// What the body holds: every call site (decoded once, because the decode can fail), the
    /// container values that deliver their result through a slot, and the task layout their cancel
    /// guards read. The delivery policy itself is settled separately, once the emission order's
    /// users index exists (`collectCallResults`).
    fn collectSites(
        self: *PlanTables,
        pt: Zcu.PerThread,
        sema: *Sema,
        func_index: InternPool.Index,
        body_tree: *const BodyTree,
    ) Zcu.SemaError!FailureOr(void) {
        const zcu = pt.zcu;
        const gpa = sema.gpa;
        // Decode every call site up front: the emitter needs the callee and the argument types, and
        // the decode itself can fail. The callee result type is the z instruction's own, not
        // the function's -- a `zcall` may deliver a type the caller's result does not carry
        // (`tests/zcall-callee-result-type-free.zig`) -- so the delivery material decides where the
        // value lands rather than assuming one location for every call site.
        for (body_tree.bodies.items, 0..) |_, body_id| {
            const members = bodyRefById(sema, body_tree, @intCast(body_id)) orelse {
                return .{ .failure = decodeAirFailureFmt("body-members", "body_id={d}", .{body_id}) };
            };
            var member_cursor = members.cursor();
            while (member_cursor.next()) |inst| {
                if (tagOf(sema, inst) != .z_call) continue;
                const site = switch (try decodeCallSite(pt, sema, inst)) {
                    .ok => |site| site,
                    .failure => |failure| return .{ .failure = failure },
                };
                try self.call_site_of.put(gpa, inst, site);
            }
        }
        // A call site's done path checks the task's cancel flag, so the flat body needs the real Task
        // layout: without the registry entry there is no field to read, and an unguarded call site
        // would run the caller's effectful tail after a cancel request.
        self.task_ty = taskTypeOfZFn(zcu, func_index);
        // The lowered bodies below read the task head directly (cancel flag, state union, frame
        // offset). A root zfn reaches no spawn site that would have proved the head against the
        // layout constants, so every lowered body is proved at the one entrance the flat emitter has:
        // the resolve call is the check, and it panics on a head that drifted.
        if (self.task_ty) |task_ty| {
            // Field names and types are read here, and a root zfn never passes a spawn site, so the
            // declaration is resolved before it is inspected.
            try task_ty.resolveFields(pt);
            _ = try TaskHead.resolve(pt, task_ty);
        }
        if (self.call_site_of.count() != 0 and self.task_ty == null) {
            return .{ .failure = decodeAirFailure("task-ty") };
        }
        // A result with no runtime bits needs neither a location nor a slot: the callee never writes
        // one (its own `ret` names a value, not storage) and every reader names the type's one
        // value, whatever shape it has. The z instruction still drives the child, so it stays a
        // suspend point; only its value stops being storage. The sites with runtime bits are
        // settled later, when the emission order can answer who reads them (`collectCallResults`).
        {
            var call_site_it = self.call_site_of.keyIterator();
            while (call_site_it.next()) |z_inst| {
                const site = self.call_site_of.get(z_inst.*).?;
                if (site.callee_result_ty.hasRuntimeBits(zcu)) continue;
                try self.zero_width_calls.put(gpa, z_inst.*, {});
            }
            for (body_tree.bodies.items, 0..) |_, body_id| {
                const members = tabledBodyRef(sema, body_tree, @intCast(body_id));
                var member_cursor = members.cursor();
                while (member_cursor.next()) |inst| {
                    const tag = tagOf(sema, inst);
                    // A loop that produces a value delivers it through the `br` that breaks out,
                    // exactly as a `block` delivers its own, and an inlined call's body is a block
                    // in every way that matters here. A `noreturn` container never breaks
                    // out, so it holds no storage at all.
                    switch (tag) {
                        .block, .loop, .dbg_inline_block => {},
                        else => continue,
                    }
                    const container_ty = dataOf(sema, inst).ty_pl.ty.toType().toIntern();
                    if (container_ty == .void_type or container_ty == .noreturn_type) continue;
                    try self.value_containers.append(gpa, inst);
                }
            }
        }
        return .{ .ok = {} };
    }

    /// Settle each call result's delivery: when exactly one delivery shape reads the result, the
    /// callee writes that consumer's own location; every other site asks for a caller-side slot -- an
    /// entry-zone alloca when every read stays in the segment that produces it, a frame slot when a
    /// read crosses a suspension. The question is about laid-down reads, so it runs after
    /// `buildEmissionOrder` and reads its users index; the delivery tables are empty until this
    /// point.
    ///
    /// A `switch_dispatch` consumer is a delivery shape that comes with a slot: the loop switch's own
    /// slot holds the result and the dispatch loses the store it would have made. The stack/frame
    /// placement of that slot is decided with the reads (see `SlotLayout`), because only the emission
    /// order's member chain can prove they share the segment.
    fn collectCallResults(
        self: *PlanTables,
        pt: Zcu.PerThread,
        sema: *Sema,
        emission_order: *const EmissionOrder,
        result_ty: Type,
    ) Zcu.SemaError!FailureOr(void) {
        const zcu = pt.zcu;
        const gpa = sema.gpa;
        var call_site_it = self.call_site_of.keyIterator();
        while (call_site_it.next()) |z_inst| {
            const site = self.call_site_of.get(z_inst.*).?;
            // A result with no runtime bits took the value path in `collectSites`; it has no
            // location to deliver and no slot to ask for.
            if (!site.callee_result_ty.hasRuntimeBits(zcu)) continue;
            var target: ?CallResultTarget = null;
            var uses: u32 = 0;
            var all_reads: u32 = 0;
            var user_cursor = emission_order.users.usersCursor(z_inst.*);
            while (user_cursor.next()) |user| {
                // A record the emitter drops is not a laid-down read (`readsNothing`); every other
                // user the index reports counts once, whatever its operand list repeats.
                if (readsNothing(tagOf(sema, user))) continue;
                all_reads += 1;
                const consumer = resultConsumerOf(tagOf(sema, user)) orelse continue;
                const operand_ref: Air.Inst.Ref = switch (consumer) {
                    // Only the stored value counts: a result used as the address of a store
                    // names no destination to deliver into.
                    .store => dataOf(sema, user).bin_op.rhs,
                    .container, .dispatch => dataOf(sema, user).br.operand,
                    .ret => dataOf(sema, user).un_op,
                };
                const operand_inst = operand_ref.toIndexAllowNone() orelse continue;
                if (operand_inst != z_inst.*) continue;
                uses += 1;
                target = switch (consumer) {
                    .container => .{ .container = dataOf(sema, user).br.block_inst },
                    .ret => .result,
                    // The destination's origin is settled once the frame is laid out; this records
                    // only which store the callee fills.
                    .store => .{ .store = .{ .store_inst = user, .destination_origin = .undecided } },
                    .dispatch => .{ .dispatch = user },
                };
            }
            // The direct write below serves exactly one consumer, so it stands only when the
            // delivery shape is the *only* laid-down read: another consumer would keep reading the
            // z instruction itself, which nothing lays down.
            if (uses == 1) {
                const resolved = target.?;
                // A dispatch-fed result lands in the switch's slot even when ordinary reads of
                // it exist -- the safety check on a dispatch operand is one -- because those
                // reads read that same slot. The type check keeps a result the slot cannot
                // carry on the caller-side path below.
                if (resolved == .dispatch and
                    targetAcceptsCalleeResult(pt, sema, resolved, site.callee_result_ty, result_ty))
                {
                    try self.dispatch_delivery.put(gpa, z_inst.*, resolved.dispatch);
                    try self.call_result_slot_requests.append(gpa, z_inst.*);
                    continue;
                }
                // A shape the direct write cannot serve drops to the slot below.
                if (all_reads == 1 and targetAcceptsCalleeResult(pt, sema, resolved, site.callee_result_ty, result_ty)) {
                    try self.call_result_target.put(gpa, z_inst.*, resolved);
                    continue;
                }
            }
            try self.call_result_slot_requests.append(gpa, z_inst.*);
        }
        return .{ .ok = {} };
    }

    /// Mark the call sites whose cancel guard is redundant. The decision reads the finalized
    /// call-result policy (a site's result target and the store it fills), the site's cleanup table,
    /// and the body tree continuation. Those tables are not final when the sites are decoded --
    /// `SlotLayout` decides which store targets the callee may fill -- which is why this runs after the
    /// layout instead of beside the table collection.
    ///
    /// Two tables are still candidates when this runs and neither changes an answer here. A
    /// `dispatch_delivery` entry the delivery placement later drops still reads as `.dispatch` in
    /// `callTailShape`, and that arm answers `null` in both states, so the site simply keeps its
    /// guard; `call_result_slot_requests` gains the entry in the same step and the shape is still not
    /// a pure return. A store target is the other way around: it is settled before this runs, so the
    /// admitted and rejected cases are distinguished here rather than assumed.
    ///
    /// The admitted shapes are deliberately narrow. A guard is skipped only when the continuation
    /// runs no caller code at all: the site's result is either returned directly or written by the
    /// child into a store the emitter drops, and the only remaining terminator is `ret`/`ret_load`.
    /// A live plain defer keeps the guard (it owes the cleanup), and so does any effectful tail,
    /// any result read, any container, and a body that falls through into a join. The drive tail
    /// remains the one place that turns a `.done` return with `canceling` set into `.canceled`, so
    /// the skipped check changes no terminal state.
    fn collectCallTails(
        self: *PlanTables,
        sema: *const Sema,
        body_tree: *const BodyTree,
    ) Zcu.SemaError!void {
        const gpa = sema.gpa;
        var site_it = self.call_site_of.keyIterator();
        while (site_it.next()) |site_ptr| {
            const site = site_ptr.*;
            // A site with a cleanup child always keeps its guard: the cleanup is the thing the guard
            // exists to run.
            if (body_tree.childBodyId(site, .cleanup_body, .none) != null) continue;
            const shape = callTailShape(self, site) orelse continue;
            if (!callContinuationIsPureReturn(sema, body_tree, site, shape)) continue;
            try self.cancel_guard_elided.put(gpa, site, {});
        }
    }

    /// What the prologue has to rewire: locals and the return pointer are function-level storage,
    /// so every `alloc` takes a frame slot and `ret_ptr` becomes the caller's result location. A
    /// yield whose resume value has runtime bits is a value like any other, and its body needs the
    /// same task layout the cancel guard reads.
    fn collectStorage(
        self: *PlanTables,
        pt: Zcu.PerThread,
        sema: *Sema,
        body_tree: *const BodyTree,
    ) Zcu.SemaError!FailureOr(void) {
        const zcu = pt.zcu;
        const gpa = sema.gpa;
        for (body_tree.bodies.items, 0..) |_, body_id| {
            const members = tabledBodyRef(sema, body_tree, @intCast(body_id));
            var member_cursor = members.cursor();
            while (member_cursor.next()) |inst| {
                switch (tagOf(sema, inst)) {
                    .alloc => try self.local_insts.append(gpa, inst),
                    .ret_ptr => try self.ret_ptr_insts.append(gpa, inst),
                    .z_yield => {
                        if (dataOf(sema, inst).ty_op.ty.toType().hasRuntimeBits(zcu)) {
                            try self.yield_slot_requests.append(gpa, inst);
                        } else {
                            try self.zero_width_yields.put(gpa, inst, {});
                        }
                    },
                    else => {},
                }
            }
        }
        // A valued yield reads the `.resuming` payload out of the task state, so its body needs the
        // same real Task layout the cancel guard reads; without the registry entry there is no field
        // to read.
        if (self.yield_slot_requests.items.len != 0 and self.task_ty == null) {
            return .{ .failure = decodeAirFailure("yield-task-ty") };
        }
        return .{ .ok = {} };
    }
};

/// Build the pre-layout tables, or report the failure that stopped them. The collection passes are
/// separate because they answer different questions; sharing the table keeps the call site from
/// having to carry every collection that they fill. `.failure` is returned only after the failing
/// collector has supplied its cause and the partial tables have been released.
///
/// The cancel-guard decision is not one of these: it reads the delivery policy, which `SlotLayout`
/// settles afterwards (see `collectCallTails`). Neither is the delivery policy itself: it asks who
/// reads each result, and that answer is the emission order's users index (`collectCallResults`).
fn buildPlanTables(session: *PlanSession) Zcu.SemaError!FailureOr(PlanTables) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const gpa = sema.gpa;
    var tables = PlanTables{};
    if ((try tables.collectSites(pt, sema, session.func_index, body_tree)).failureOrNull()) |failure| {
        tables.deinit(gpa);
        return .{ .failure = failure };
    }
    if ((try tables.collectStorage(pt, sema, body_tree)).failureOrNull()) |failure| {
        tables.deinit(gpa);
        return .{ .failure = failure };
    }
    return .{ .ok = tables };
}

/// The shared child-frame slot: one child is done before its parent proceeds, so call sites never
/// overlap and a single slot serves them all. Its size is the largest child frame and its alignment
/// the strictest among them; a leaf has no call site, so the slot is absent rather than empty.
const ChildSlot = struct {
    ty: ?Type = null,
    alignment: InternPool.Alignment = .none,
};

fn childSlotSummary(pt: Zcu.PerThread, call_site_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite)) ChildSlot {
    const zcu = pt.zcu;
    var child = ChildSlot{};
    var site_it = call_site_of.valueIterator();
    while (site_it.next()) |site| {
        child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
        child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
    }
    return child;
}

/// The call-result targets whose store the callee's write replaces, settled once the frame is final.
///
/// The two answers live together because they are one decision: the direct entry and the
/// `store_filled` marker come out of the same pass over the sites, so they cannot drift apart.
///
/// The order is the other half, and it cannot be left to a comment. `storeDestinationOrigin`
/// reads `PlanTables.local_slot`, which `SlotLayout.init`'s local loop fills; asked before that loop
/// it reads an empty table and answers null for every site. That answer is *sound* -- every store
/// stays and every value takes the caller-side slot -- so nothing downstream fails, no diagnostic
/// appears, and the only trace is a `direct=0` that reads exactly like "the rule refused this shape".
/// A lost optimization that no check can see is the failure mode this object exists to remove, so it
/// refuses to run until the locals are placed (see `assertLocalsPlaced`) instead of trusting its own
/// call site. Compiling a destination's steps has the same obligation for the other input it needs:
/// the frame's parameter order, which the ABI collects before this runs (`user_params`).
const StoreDeliveryAdmission = struct {
    tables: *PlanTables,
    sema: *const Sema,
    /// The placements the local loop above produced. Read only by `assertLocalsPlaced`, which is what
    /// makes passing it an obligation rather than a convenience: the admission needs both halves to
    /// tell "the loop has run" from "the loop has not run yet".
    local_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// The declared runtime parameters, in the frame's parameter order. The admission names one of
    /// them as a destination leaf and reads the frame field that order gives it, so an admission
    /// without the list could only refuse every parameter place. A slice: the list belongs to the
    /// caller's `splitBodyParams` and is never appended to after it is built.
    user_params: []const Air.Inst.Index,

    /// Admit or drop every store-shaped call-result target. An admitted site keeps its entry in
    /// `call_result_target`, records the destination's origin -- compiling the place into
    /// `PlanTables.delivery_steps` when the delivery derives it again -- and gains a `store_filled`
    /// marker for the store itself, because the callee wrote that destination and the emitter lays no
    /// store down. A dropped site loses the entry and joins `call_result_slot_requests`: the store
    /// keeps its place, the caller-side slot carries the value, and the destination is spilled and
    /// redirected like any other operand.
    ///
    /// The table holds targets this pass leaves alone, and the `.store` arm is the reason to read it
    /// rather than a filter for tidiness: `.result` and `.container` name the function result
    /// location and a container's own slot, both of which the prologue redirects like any other
    /// operand, so the delivery reads them on the resumed side by construction and only the store
    /// shape ever asks the lifetime question. `.dispatch` is not recorded here at all -- it lands in
    /// `dispatch_delivery` (see `CallResultTarget`).
    fn settleStoreDeliveries(self: StoreDeliveryAdmission) Zcu.SemaError!void {
        self.assertLocalsPlaced();
        const gpa = self.sema.gpa;
        const tables = self.tables;
        // The keys to drop are collected before any is removed: the loop below iterates
        // `call_result_target` through an iterator into that same table, so removing an entry inside
        // the loop would invalidate the iterator it is walking. Nothing here depends on `store_filled`
        // being a second map; the deferral is the price of mutating the map under iteration at all.
        var demoted: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer demoted.deinit(gpa);
        var target_it = tables.call_result_target.iterator();
        while (target_it.next()) |entry| {
            const store_inst = switch (entry.value_ptr.*) {
                .store => |delivery| delivery.store_inst,
                else => continue,
            };
            const origin = try storeDestinationOrigin(
                self.sema,
                tables,
                self.user_params,
                store_inst,
            );
            const destination_origin = origin orelse {
                try demoted.append(gpa, entry.key_ptr.*);
                continue;
            };
            // The answer and the marker are one decision: the emitter reads the destination's origin
            // out of this entry, so it cannot act on a store the admission did not mark, and it cannot
            // skip one the admission did.
            entry.value_ptr.* = .{ .store = .{
                .store_inst = store_inst,
                .destination_origin = destination_origin,
            } };
            // The child's write replaces this store, so the emitter lays none down.
            try tables.store_filled.put(gpa, store_inst, {});
        }
        for (demoted.items) |z_inst| {
            _ = tables.call_result_target.remove(z_inst);
            try tables.call_result_slot_requests.append(gpa, z_inst);
        }
    }

    /// Refuse to settle while the local loop still owes placements. Every collected `alloc` ends that
    /// loop either in `local_stack` or in `local_slot`, so the two counts summing to `local_insts` is
    /// the exact statement "the loop has run to completion" -- and its failure is the only observable
    /// the misordering leaves. Asking it here rather than at the end is what makes it a precondition:
    /// the pass below would otherwise answer null for every destination and settle quietly.
    ///
    /// `local_insts` is populated by `collectStorage`, which runs before the layout, so an empty list
    /// is a function with no locals rather than an unfinished collection: the check passes there
    /// because there is nothing to misorder.
    fn assertLocalsPlaced(self: StoreDeliveryAdmission) void {
        const placed = self.tables.local_slot.count() + self.local_stack.count();
        alwaysAssert(
            placed == self.tables.local_insts.items.len,
            "store delivery settled before the local placements were final: placed={d} collected={d}",
            .{ placed, self.tables.local_insts.items.len },
        );
    }
};

/// The inputs of `SlotLayout.init`, named so the two slot lists, the child summary and the two output
/// sinks cannot be passed in the wrong order. `pt` and `sema` stay positional: they are the context
/// every function in the file takes, not this layout's data.
const SlotLayoutInputs = struct {
    session: *PlanSession,
    tables: *PlanTables,
    /// The declared runtime parameters, in the order the frame's parameter section stores them.
    user_params: []const Air.Inst.Index,
    /// The loop switches whose operands take an entry-zone alloca (see `init`).
    loop_switches: std.ArrayListUnmanaged(Air.Inst.Index),
    child: ChildSlot,
    /// The instruction writer and the body list the entry-zone allocas are appended to.
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// The frame the emitter addresses, in the group order it depends on (pc, params, locals, child),
/// plus the values that never need a frame slot at all: a container result or a call result whose
/// reads all stay in the segment that produces it becomes an entry-zone alloca, because the frame's
/// reason to exist -- surviving a suspension -- does not apply to it. Deciding that and laying the
/// frame out happen together, since the decision is what asks for the slots.
///
/// The order `init` runs the decisions in is a dependency chain, not a sequence a caller may pick
/// from, and each step names what would go wrong if it ran earlier:
///
/// 1. the container and loop-switch placements, which own their own `alloc`s;
/// 2. the local for loop, which fills `local_slot` -- nothing may compile a delivery destination
///    before this, because the `alloc` leaf of a place reads this table;
/// 3. `StoreDeliveryAdmission.settleStoreDeliveries`, the only reader of `local_slot` outside the
///    prologue, and the only writer of `store_filled`, whose members it admits one site at a time;
/// 4. `collectCallTails`, which reads `store_filled` (an admitted store is a pure-return tail, a store
///    that fell back to the slot is not) and therefore has to follow step 3, not run beside the
///    policy where the tables it reads are still only candidates;
/// 5. the delivery placement, which decides the loop-switch entries that step 4 deliberately does not
///    see: `callTailShape` answers `null` for a `.dispatch` target either way, so a site whose
///    dispatch the placement later drops is simply one the guard was never elided for.
const SlotLayout = struct {
    frame: FrameLayout = .{},
    frame_ty: Type = undefined,
    local_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
    call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
    value_container_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
    /// Entry-zone allocas holding a loop switch's operand. The head stores the initial operand and
    /// every `switch_dispatch` stores the next one before jumping back, so the slot only has to
    /// survive the back edge inside one drive; the entry zone reissues it at the start of each drive.
    loop_switch_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
    /// Non-zero-width loop-switch operands the plan asked to place, and their total bytes. The
    /// report's `frame` is `operands - stack` and `frame_bytes` is the byte remainder, so an operand
    /// that stops getting its entry-zone slot is reported as a frame placement instead of a
    /// hardcoded zero. The stack placement is unconditional today because the head's store, every
    /// dispatch store and the head's load share one drive; the subtraction keeps a regression visible.
    loop_switch_operand_count: usize = 0,
    loop_switch_bytes: u64 = 0,
    /// Yield resume values read straight out of the `.resuming` payload. The driver writes the argument
    /// before dispatching, and every read of such a value happens in the segment that resumes past
    /// the yield, so the payload is the slot: no frame space, no alloca, and no resume value save.
    yield_direct: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

    fn init(
        pt: Zcu.PerThread,
        sema: *Sema,
        inputs: SlotLayoutInputs,
    ) Zcu.SemaError!SlotLayout {
        const zcu = pt.zcu;
        const gpa = sema.gpa;
        const session = inputs.session;
        const tables = inputs.tables;
        const writer = inputs.writer;
        const emitted_body = inputs.emitted_body;
        var layout = SlotLayout{};
        errdefer layout.deinit(gpa);
        const frame = &layout.frame;
        try frame.appendPcSlot(gpa, session.plan.pc_ty);
        for (inputs.user_params) |arg_inst| {
            try frame.appendParamSlot(gpa, dataOf(sema, arg_inst).arg.ty.toType().toIntern());
        }
        // A loop switch's operand is the switch's re-dispatch state: the head stores the initial
        // operand and every `switch_dispatch` stores the next one before jumping back to the head.
        // Both stores and the head's load execute in the same drive -- a resume enters the
        // continuation after the yield, never the head -- so an entry-zone alloca is enough and the
        // slot never has to outlive the segment. The alloca is issued here, before the entry dispatch;
        // a continuation resumed in a later drive writes and reads the alloca that drive reissued,
        // not a previous drive's stack address. A zero-width operand (`switch (@as(void, {}))`) has
        // nothing to carry across the back edge: it gets no slot, so the head emits neither a store
        // nor a load and a re-dispatch only branches back. `hasRuntimeBits` is the same predicate
        // `emitSwitch` folds the case list with, so an operand that gets no slot here is exactly
        // one whose dispatch has no value to compare.
        for (inputs.loop_switches.items) |inst| {
            const operand_ty = airViewOf(sema).typeOf(dataOf(sema, inst).pl_op.operand, &zcu.intern_pool);
            if (!operand_ty.hasRuntimeBits(zcu)) continue;
            layout.loop_switch_operand_count += 1;
            layout.loop_switch_bytes += try operand_ty.abiSizeSema(pt);
            const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, operand_ty));
            try emitted_body.append(gpa, alloc_inst);
            try layout.loop_switch_stack.put(gpa, inst, alloc_inst);
        }
        // A value container takes the same placements a call result does: writes and reads that
        // share one segment need no frame space, so the slot becomes an entry-zone alloca instead.
        // The alloca is issued here and appended once, and the reader below takes it as it is.
        {
            for (tables.value_containers.items) |inst| {
                const container_ty = dataOf(sema, inst).ty_pl.ty.toType();
                // A container whose value has no runtime bits stores and delivers nothing: its
                // readers name the type's one value (see `placeContainerReads`), so it owns no slot
                // here -- and `valueContainerPtr` then reports a missed reader by name instead of
                // handing it zero-width storage.
                if (!container_ty.hasRuntimeBits(zcu)) continue;
                switch (try ValuePlacementDecision.valueContainer(sema, session, tables, inst)) {
                    .stack => {
                        const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, container_ty));
                        try emitted_body.append(gpa, alloc_inst);
                        try layout.value_container_stack.put(gpa, inst, alloc_inst);
                    },
                    .frame => |source| {
                        const slot = try frame.appendLocalSlot(gpa, container_ty.toIntern(), source);
                        try tables.value_container_slot.put(gpa, inst, slot);
                    },
                    .direct => abortCompilation("a container reported a direct placement", .{}),
                }
            }
        }
        // On-demand promotion: a local whose accesses stay in the segment that establishes it needs
        // no frame space, because no suspension outlives the access. The decision leans conservative
        // -- anything the visitor cannot see or classify puts the local back in the frame -- and the
        // count below is the measurement that judges it. The decision and its slot are recorded in the
        // same pass because `decidePlacement` reads the emission order and the graph, never the tables
        // this loop writes: no local's decision depends on an earlier local's slot.
        //
        // The delivery cells are marked first and passed into the decision: the mark is the fact
        // that a delivery re-reads the cell after a suspension (`DeliveryStep.load`), so the local
        // has a crossing even though every source read fits one segment. A mark the admission then
        // refuses costs one frame slot; the walk follows exactly the steps the compiler accepts so
        // that cost stays a shape the compiler can reach.
        try markDeliveryCells(sema, session, tables);
        {
            var spawn_first_calls = LocalAddress.SpawnFirstCalls{};
            defer spawn_first_calls.deinit(gpa);
            if (tables.local_insts.items.len != 0) try spawn_first_calls.collect(sema, &session.emission_order);
            var walker = RefReader{ .sema = sema };
            for (tables.local_insts.items) |inst| {
                switch (try LocalAddress.decidePlacement(
                    sema,
                    &session.emission_order,
                    &session.graph,
                    &spawn_first_calls,
                    &walker,
                    inst,
                    tables.delivery_cells.contains(inst),
                )) {
                    .stack => try layout.local_stack.put(gpa, inst, {}),
                    .frame => |reason| {
                        log.debug("local-promotion: reason={s}", .{@tagName(reason)});
                        const alloc_ty = dataOf(sema, inst).ty;
                        const local_ty = alloc_ty.childType(zcu);
                        // A zero-width local keeps its slot even though no value is ever written through it: the
                        // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                        // suspend), and a field of a zero-width type has an offset without occupying bytes.
                        const slot = try frame.appendLocalSlot(gpa, local_ty.toIntern(), .alloc);
                        // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                        // would honor it. The frame is that storage now, so the declaration travels with the
                        // slot.
                        frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), local_ty.abiAlignment(zcu));
                        try tables.local_slot.put(gpa, inst, slot);
                    },
                }
            }
        }
        // The store-side delivery admission: a store the callee is going to fill directly has to name
        // a destination the delivery can derive at the delivery point (see `storeDestinationOrigin`),
        // and that place is compiled into steps here. The question cannot be asked where the shape is
        // recorded -- `collectCallResults` runs before the promotion decision, so no `local_slot`
        // exists yet -- which is why the object is built here, after the loop above and before
        // anything reads `store_filled`.
        try (StoreDeliveryAdmission{
            .tables = tables,
            .sema = sema,
            .local_stack = &layout.local_stack,
            .user_params = inputs.user_params,
        }).settleStoreDeliveries();
        // The cancel-guard decision reads what the admission just settled -- a site whose store the
        // callee fills has a pure-return tail, and a site that fell back to the slot does not -- so it
        // follows it rather than running beside the policy. It appends nothing to the AIR, so placing
        // it here costs no ordering obligation.
        try tables.collectCallTails(sema, &session.body_tree);
        // Delivery placement: a call result reaches its consumer in the consumer's own location
        // (`direct`), through an entry-zone stack slot (`stack`), or through a frame slot
        // (`frame`) -- the smallest storage whose scope covers the value's live range. The stack
        // placement is the one whose reads all stay in the segment that produces the result: the
        // callee writes there and the caller reads there inside one drive, so the frame's reason to
        // exist, surviving a suspension, does not apply. The alloca sits in the entry zone, which
        // dominates every continuation (a re-drive is a fresh call that runs that zone again), so the
        // pointer a callee receives is always the one this drive allocated; a callee that suspends and
        // resumes takes the fresh pointer from the result argument of its next call.
        //
        // A dispatch-fed result has that same same-segment condition and no slot to allocate: the
        // loop switch's own slot is its storage, so the callee's write is the dispatch's store. A read
        // that crosses a further suspension drops the entry and takes the frame slot below, which
        // gives the dispatch its store back (it reads the frame, then writes the switch's slot).
        {
            for (tables.call_result_slot_requests.items) |z_inst| {
                switch (try ValuePlacementDecision.callResult(session, tables, z_inst)) {
                    .direct => |dispatch_inst| {
                        // The child's write is the store the dispatch would have made.
                        const dispatch = dispatch_inst orelse
                            abortCompilation("a call result reported direct without a dispatch", .{});
                        try tables.store_filled.put(gpa, dispatch, {});
                    },
                    .stack => {
                        const site = tables.call_site_of.get(z_inst).?;
                        const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, site.callee_result_ty));
                        try emitted_body.append(gpa, alloc_inst);
                        try layout.call_result_stack.put(gpa, z_inst, alloc_inst);
                    },
                    .frame => |source| {
                        // The reads cross a further suspension, and the switch slot is reissued by the
                        // entry zone on every drive: the value takes a frame slot instead and the
                        // dispatch keeps its store (it reads the frame, then writes the switch slot).
                        // A dispatch that was recorded for this site loses its entry for the same
                        // reason -- nothing writes the switch's slot on the callee's behalf any more.
                        _ = tables.dispatch_delivery.remove(z_inst);
                        const site = tables.call_site_of.get(z_inst).?;
                        const slot = try frame.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), source);
                        try tables.call_result_slot.put(gpa, z_inst, slot);
                    },
                }
            }
        }
        // A yield's resume value takes the same placements the call results and the container slots
        // take. The driver writes the argument into the task's `.resuming` payload before
        // dispatching, so a read before the next suspension reads it in place and needs no slot at
        // all: there the payload is the slot. A read that crosses a further suspension reads a slot
        // in the frame that the resume value save fills, because only a save outlives the payload.
        {
            for (tables.yield_slot_requests.items) |inst| {
                const yield_ty = dataOf(sema, inst).ty_op.ty.toType();
                switch (ValuePlacementDecision.resumeValue(session, inst)) {
                    .direct => try layout.yield_direct.put(gpa, inst, {}),
                    .frame => |source| {
                        const slot = try frame.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                        try tables.yield_slot.put(gpa, inst, slot);
                    },
                    .stack => abortCompilation("a resume value reported a stack placement", .{}),
                }
            }
        }
        // The spill plan's slots join the same group: a spilled register value is frame-resident
        // storage the same way a promoted local is, and nothing downstream can tell the two apart
        // once the frame is a tuple. The plan still decides which values need one -- that analysis is
        // the whole reason the slot exists -- so this loop only records the answer.
        //
        // Every definition in the plan has runtime bits and a type the frame can hold: `analyzeSpills`
        // admits one only after asserting both, so this loop reserves a slot for each and `emitSpills`
        // can take `slot_of.get(def).?` as an invariant.
        for (session.spill.defs.items) |def| {
            const def_ty = session.spill.ty_of.get(def).?;
            const slot = try frame.appendLocalSlot(gpa, def_ty.toIntern(), .register_value);
            try session.spill.slot_of.put(gpa, def, slot);
        }
        // The counts close over the whole locals group, which the loop above just finished, so they
        // are reported after it rather than between the decisions.
        try PlacementCounts.report(pt, sema, tables, &layout, &session.spill);
        if (inputs.child.ty) |child_slot_ty| {
            const slot = try frame.appendChildSlot(gpa, child_slot_ty.toIntern());
            frame.requireSlotAlign(slot, inputs.child.alignment, child_slot_ty.abiAlignment(zcu));
        }
        layout.frame_ty = try frame.tupleType(gpa, pt);
        return layout;
    }

    fn deinit(self: *SlotLayout, gpa: std.mem.Allocator) void {
        self.frame.deinit(gpa);
        self.local_stack.deinit(gpa);
        self.call_result_stack.deinit(gpa);
        self.value_container_stack.deinit(gpa);
        self.loop_switch_stack.deinit(gpa);
        self.yield_direct.deinit(gpa);
    }
};

/// Frame-byte decomposition (diagnostic only): how much of the frame each group owns, and how many
/// bytes between the groups no slot owns. It is reported before any minimization argument, so the
/// size of each group is measured rather than assumed; the groups sum can trail the frame size by
/// the struct padding the ABI adds.
fn reportFrameBytes(pt: Zcu.PerThread, frame: *const FrameLayout, frame_ty: Type) Zcu.SemaError!void {
    // One group's boundary in the frame tuple and the two byte counts the report attributes to it.
    // `padding` is the gap between the previous group's last field and this group's first one: field
    // alignment inside a group and the alignment of the next group's first field are two different
    // currencies in a layout change, so they are counted apart. Tail padding has no group and is
    // counted on its own.
    const FrameGroup = struct {
        start: u32,
        present: bool,
        size: u64 = 0,
        padding: u64 = 0,
    };
    var groups = [_]FrameGroup{
        .{ .start = 0, .present = true }, // pc
        .{ .start = frame.param_start, .present = true }, // params
        .{ .start = frame.localBase(), .present = frame.has_locals }, // locals
        .{ .start = frame.child_start, .present = frame.has_child }, // child
    };
    var tail: u64 = 0;
    {
        // Resolve the layout first: `structFieldOffset` asserts it, and this is the first place that
        // asks for the frame tuple's offsets.
        const frame_size = try frame_ty.abiSizeSema(pt);
        var previous_end: u64 = 0;
        for (groups, 0..) |group, group_index| {
            if (!group.present) continue;
            var end: u32 = @intCast(frame.types.items.len);
            for (groups[group_index + 1 ..]) |next| {
                if (next.present) {
                    end = next.start;
                    break;
                }
            }
            for (group.start..end) |field_index| {
                const field_size = try Type.fromInterned(frame.types.items[field_index]).abiSizeSema(pt);
                const offset = frame_ty.structFieldOffset(field_index, pt.zcu);
                if (offset > previous_end) groups[group_index].padding += offset - previous_end;
                previous_end = offset + field_size;
                groups[group_index].size += field_size;
            }
        }
        if (frame_size > previous_end) tail = frame_size - previous_end;
    }
    // The frame's own alignment is what bounds the padding a different field order could still
    // remove: a layout free to reorder fields packs them without internal gaps, so only the final
    // rounding to this alignment is unavoidable.
    const frame_align_bytes = frame_ty.abiAlignment(pt.zcu).toByteUnits() orelse 0;
    log.debug("frame-bytes: pc={d} params={d} locals={d} child={d} total={d} align={d}", .{
        groups[0].size, groups[1].size, groups[2].size, groups[3].size, try frame_ty.abiSizeSema(pt), frame_align_bytes,
    });
    log.debug("frame-padding: pc={d} params={d} locals={d} child={d} tail={d}", .{
        groups[0].padding, groups[1].padding, groups[2].padding, groups[3].padding, tail,
    });
}

/// Where a value the pass had to place ended up. These three are the whole vocabulary of the
/// placement events, and naming them once is what keeps six events readable as one family: every
/// event reports a subset of these, and the subset is the kind's business rather than a property of
/// the vocabulary.
///
/// `direct` is the consumer's own location -- no storage of the pass's, so the reader loads the
/// instruction that produced the value or reads the delivery the producer already wrote. `stack` is
/// an entry-zone alloca the pass issues, which the entry zone reissues on every drive. `frame` is a
/// slot in the coroutine frame, the only placement whose storage outlives the segment that filled it.
const Placement = enum {
    direct,
    stack,
    frame,
};

/// One placement's tally over the values an event covers: how many took it, and the byte size of
/// the types they carry. Bytes are the delivered type's size, not the frame's, so a placement that
/// keeps a value out of the frame still reports the traffic it keeps out.
const PlacementTally = struct {
    count: usize = 0,
    bytes: u64 = 0,

    fn add(self: *PlacementTally, other: PlacementTally) void {
        self.count += other.count;
        self.bytes += other.bytes;
    }
};

/// Where a value path puts a value it has to place. The three value paths return it -- call result,
/// value container and resume value -- so "two maps, who contains whom" becomes one expression at
/// the call site. An `alloc` local answers the same question through `LocalAddress.Placement`: that
/// one also carries the reason a promotion happened, and is never `direct`, because a local has
/// storage by definition.
///
/// Every path's answer is one of `Placement`'s three buckets, so the buckets and the two concrete
/// answers share the word: `Placement` is the vocabulary the tallies are indexed by, and
/// `ValuePlacement` / `LocalAddress.Placement` are the answers a path produces, each carrying what
/// its own question needs -- an `alloc` the reason, a value the dispatch whose store its delivery
/// replaces. The concrete types stay distinct because the questions do: an `alloc` asks "where does
/// this storage live", and its answer decides how every use of the address is rewritten; a value
/// asks "which storage covers this live range", and its answer decides where one definition is read
/// from. Sharing a name across the two containers is deliberate; a bare `Placement` is the buckets,
/// and the local answer has to be written `LocalAddress.Placement` even inside that container, so
/// the compiler names which one a site means.
///
/// `direct` is the answer that says the value needs no storage of the pass's: the consumer reads
/// what the producer already wrote. The optional payload names the `switch_dispatch` whose own store
/// this delivery replaces -- a dispatch-fed call result lands in the loop switch's slot, so the
/// dispatch has nothing left to store -- and is null when no dispatch is involved.
const ValuePlacement = union(enum) {
    direct: ?Air.Inst.Index,
    stack,
    frame: FrameSlotSource,
};

/// One event's tallies, indexed by placement. A kind that cannot take a placement leaves it empty,
/// so "which placements can this kind reach" is a value rather than a convention the reporter has
/// to remember: the aggregate reads the three slots and the partition assertion covers them
/// uniformly, instead of each event re-deriving its own sum.
///
/// The `count`/`bytes` accessors take a `Placement` rather than returning the whole array
/// because the call sites read one member at a time, and `placed(.frame).count` says which number it
/// wants where `frame_by_source.call_result.count` says it twice.
const Placed = struct {
    direct: PlacementTally = .{},
    stack: PlacementTally = .{},
    frame: PlacementTally = .{},

    fn of(self: *Placed, placement: Placement) *PlacementTally {
        return switch (placement) {
            .direct => &self.direct,
            .stack => &self.stack,
            .frame => &self.frame,
        };
    }

    fn placed(self: *const Placed, placement: Placement) PlacementTally {
        return switch (placement) {
            .direct => self.direct,
            .stack => self.stack,
            .frame => self.frame,
        };
    }

    /// Every value the event covers, whichever placement it took. The three members partition it.
    fn total(self: *const Placed) PlacementTally {
        var sum = PlacementTally{};
        inline for (@typeInfo(Placement).@"enum".fields) |field| {
            sum.add(self.placed(@field(Placement, field.name)));
        }
        return sum;
    }
};

/// The decisions the three value paths make, gathered so `SlotLayout.init` reads as a sequence of
/// questions rather than a sequence of `put` calls. Each function answers one path's question and
/// writes no table: it reads the ones its question needs and returns the answer, which the caller
/// records where that path's tables live, because a call result, a container and a resume value each
/// keep their own stack alloca, their own frame slot map and their own direct marker. What the three
/// share is the question and the vocabulary of the answer, not the storage of it.
///
/// `loop_switch` and `register_value` are absent on purpose. A loop switch's operand is
/// unconditionally stack-placed (see `loop-switch-placement`), and a spilled definition is the
/// `SpillPlan`'s answer rather than a question asked here; giving either an empty decision function
/// would say "this path decides" where it does not.
const ValuePlacementDecision = struct {
    /// A call result reaches its consumer in the consumer's own location when that consumer is the
    /// only read and the callee can write it, in an entry-zone slot when every read shares the
    /// segment that produces the result, and in the frame otherwise.
    ///
    /// A dispatch-fed result is the first answer even though it is not the only read: the loop
    /// switch's slot is the destination the dispatch would have stored into, so the callee writes it
    /// and the dispatch keeps only its jump. The type check keeps a result the slot cannot carry on
    /// the caller-side path, and a read that crosses a further suspension drops the entry and takes
    /// the frame slot, which gives the dispatch its store back.
    fn callResult(
        session: *PlanSession,
        tables: *const PlanTables,
        z_inst: Air.Inst.Index,
    ) Zcu.SemaError!ValuePlacement {
        if (tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
            if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, z_inst)) {
                return .{ .direct = dispatch_inst };
            }
            // The switch slot is reissued by the entry zone on every drive, so a read crossing a
            // further suspension cannot use it: the value takes a frame slot instead.
            return .{ .frame = .call_result };
        }
        if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, z_inst)) {
            return .stack;
        }
        return .{ .frame = .call_result };
    }

    /// A value container's slot is written by its delivery and read by its consumers, so it takes the
    /// entry zone when the two share a segment and the frame when a suspension separates them.
    /// It has no direct placement at all: the `br` that delivers into the container writes the slot
    /// itself, so there is always storage of the pass's involved.
    fn valueContainer(
        sema: *Sema,
        session: *PlanSession,
        tables: *const PlanTables,
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!ValuePlacement {
        if (try valueContainerReadsStayInSegment(
            sema,
            &session.emission_order,
            &session.graph,
            &tables.call_result_target,
            container_inst,
        )) return .stack;
        return .{ .frame = .value_container };
    }

    /// A resume value is written into the task's `.resuming` payload by the driver before it
    /// dispatches, so a read in that segment reads the payload in place and needs no storage of the
    /// pass's. Only a read that crosses a further suspension needs the slot the resume value save
    /// fills, because the next resume overwrites the payload.
    fn resumeValue(session: *PlanSession, inst: Air.Inst.Index) ValuePlacement {
        if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, inst)) return .{ .direct = null };
        return .{ .frame = .resume_value };
    }
};

/// The frame's locals group decomposed by the decision that asked for each slot. Filled from
/// `FrameLayout.local_sources`, so these are the group's own counts rather than a second pass over
/// the tables that requested the placements: the layout recorded one source per appended slot, and
/// this struct is that record summed. The events below compare their table-derived counts against
/// it, which is what makes "no slot exists that no placement accounts for" a check instead of a
/// convention.
const FrameSourceTallies = struct {
    alloc: PlacementTally = .{},
    call_result: PlacementTally = .{},
    resume_value: PlacementTally = .{},
    value_container: PlacementTally = .{},
    register_value: PlacementTally = .{},

    fn of(self: *FrameSourceTallies, source: FrameSlotSource) *PlacementTally {
        return switch (source) {
            .alloc => &self.alloc,
            .call_result => &self.call_result,
            .resume_value => &self.resume_value,
            .value_container => &self.value_container,
            .register_value => &self.register_value,
        };
    }

    /// Every slot of the group, whatever asked for it.
    fn total(self: *const FrameSourceTallies) PlacementTally {
        var sum = PlacementTally{};
        for (self.every()) |tally| {
            sum.count += tally.count;
            sum.bytes += tally.bytes;
        }
        return sum;
    }

    fn every(self: *const FrameSourceTallies) [@typeInfo(FrameSlotSource).@"enum".fields.len]PlacementTally {
        return .{ self.alloc, self.call_result, self.resume_value, self.value_container, self.register_value };
    }
};

/// The placement report: one function per event, each returning the event's tally and logging it
/// when it covers a value, plus `report`, which runs them in order, sums the tallies, and checks the
/// aggregate against the per-kind readings. The namespace keeps the event names (`alloc`,
/// `callResult`, …) from reading as general-purpose helpers at file scope.
const PlacementCounts = struct {
    /// The frame's locals group decomposed by source, plus the widest slot's byte size. Every
    /// placement event reads its frame half from this one walk of `local_sources`; the separate
    /// byte totals it yields are the second reading the per-event assertions compare against.
    const FrameSources = struct {
        by_source: FrameSourceTallies,
        total: PlacementTally,
        largest_slot_bytes: u64,
    };

    fn frameSources(pt: Zcu.PerThread, layout: *const SlotLayout) Zcu.SemaError!FrameSources {
        var by_source = FrameSourceTallies{};
        var largest_slot_bytes: u64 = 0;
        const frame = &layout.frame;
        const local_start = frame.localBase();
        const local_end: u32 = if (frame.has_child) frame.child_start else @intCast(frame.types.items.len);
        for (frame.types.items[local_start..local_end], frame.local_sources.items) |field_ty, source| {
            const field_size = try Type.fromInterned(field_ty).abiSizeSema(pt);
            const tally = by_source.of(source);
            tally.count += 1;
            tally.bytes += field_size;
            largest_slot_bytes = @max(largest_slot_bytes, field_size);
        }
        return .{ .by_source = by_source, .total = by_source.total(), .largest_slot_bytes = largest_slot_bytes };
    }

    /// One placement event's tallies plus the denominator it prints as `total`. The denominator is not
    /// always `placed.total().count`: the loop switch and register-value groups count their own request
    /// lists, so each helper returns the reading its event uses instead of the aggregate re-deriving it.
    const Event = struct {
        total: usize,
        placed: Placed,
    };

    /// `.alloc` locals: the only category with a native-stack placement. Neither side is a subtraction:
    /// the stack half walks the table the promotion decision filled, and the frame half is the group's
    /// own `.alloc` share, so the two have to add up to the collected locals.
    fn alloc(
        pt: Zcu.PerThread,
        sema: *const Sema,
        tables: *const PlanTables,
        layout: *const SlotLayout,
        frame: FrameSourceTallies,
    ) Zcu.SemaError!Event {
        const alloc_total: usize = tables.local_insts.items.len;
        var alloc_counts = Placed{ .frame = frame.alloc };
        var alloc_frame_bytes: u64 = 0;
        for (tables.local_insts.items) |inst| {
            const slot_bytes = try dataOf(sema, inst).ty.childType(pt.zcu).abiSizeSema(pt);
            if (layout.local_stack.contains(inst)) {
                const tally = alloc_counts.of(.stack);
                tally.count += 1;
                tally.bytes += slot_bytes;
            } else {
                alloc_frame_bytes += slot_bytes;
            }
        }
        alwaysAssert(
            alloc_total == alloc_counts.total().count,
            "alloc placements do not partition the `.alloc` locals: total={d} stack={d} frame={d}",
            .{ alloc_total, alloc_counts.stack.count, alloc_counts.frame.count },
        );
        // The byte totals are two independent computations -- the local's type size here, the frame
        // field's size in the source tally -- so agreeing is evidence both read the same slots.
        alwaysAssert(
            alloc_frame_bytes == frame.alloc.bytes,
            "alloc frame bytes disagree with the frame fields: locals={d} fields={d}",
            .{ alloc_frame_bytes, frame.alloc.bytes },
        );
        if (alloc_total > 0) {
            log.debug("alloc-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
                alloc_total,
                alloc_counts.stack.count,
                alloc_counts.frame.count,
                alloc_counts.stack.bytes,
                alloc_counts.frame.bytes,
            });
        }
        return .{ .total = alloc_total, .placed = alloc_counts };
    }

    /// Call-result delivery: direct (the consumer's own location), stack (one entry-zone slot), or
    /// frame. A dispatch-fed result is direct: the loop switch's slot is the destination the dispatch
    /// would have stored into, not storage the pass allocated for the value.
    fn callResult(
        pt: Zcu.PerThread,
        tables: *const PlanTables,
        layout: *const SlotLayout,
        frame: FrameSourceTallies,
    ) Zcu.SemaError!Event {
        var call = Placed{ .frame = frame.call_result };
        var target_it = tables.call_result_target.iterator();
        while (target_it.next()) |entry| {
            const tally = call.of(.direct);
            tally.count += 1;
            tally.bytes += try tables.call_site_of.get(entry.key_ptr.*).?.callee_result_ty.abiSizeSema(pt);
        }
        var dispatch_it = tables.dispatch_delivery.iterator();
        while (dispatch_it.next()) |entry| {
            const tally = call.of(.direct);
            tally.count += 1;
            tally.bytes += try tables.call_site_of.get(entry.key_ptr.*).?.callee_result_ty.abiSizeSema(pt);
        }
        for (tables.call_result_slot_requests.items) |z_inst| {
            if (!layout.call_result_stack.contains(z_inst)) continue;
            const tally = call.of(.stack);
            tally.count += 1;
            tally.bytes += try tables.call_site_of.get(z_inst).?.callee_result_ty.abiSizeSema(pt);
        }
        // A dispatch-fed result sits in `call_result_target` for neither placement: it is a delivery
        // shape, so the direct half counts it and the request list holds it too.
        const call_total = tables.call_result_target.count() + tables.call_result_slot_requests.items.len;
        alwaysAssert(
            call_total == call.total().count,
            "call-result placements do not partition the requested results: total={d} direct={d} stack={d} frame={d}",
            .{ call_total, call.direct.count, call.stack.count, call.frame.count },
        );
        if (call_total > 0) {
            log.debug(
                "call-result-placement: total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d}",
                .{
                    call_total,
                    call.direct.count,
                    call.stack.count,
                    call.frame.count,
                    call.direct.bytes,
                    call.stack.bytes,
                    call.frame.bytes,
                },
            );
        }
        return .{ .total = call_total, .placed = call };
    }

    /// Resume-value placement: the driver writes the argument into the `.resuming` payload before
    /// dispatching, so a read in the same segment reads it in place (direct); only a read crossing a
    /// further suspension needs the frame slot the resume value save fills.
    fn resumeValue(
        pt: Zcu.PerThread,
        sema: *const Sema,
        tables: *const PlanTables,
        layout: *const SlotLayout,
        frame: FrameSourceTallies,
    ) Zcu.SemaError!Event {
        var resume_value = Placed{ .frame = frame.resume_value };
        for (tables.yield_slot_requests.items) |inst| {
            if (!layout.yield_direct.contains(inst)) continue;
            const tally = resume_value.of(.direct);
            tally.count += 1;
            tally.bytes += try dataOf(sema, inst).ty_op.ty.toType().abiSizeSema(pt);
        }
        const resume_total = tables.yield_slot_requests.items.len;
        alwaysAssert(
            resume_total == resume_value.total().count,
            "resume-value placements do not partition the requested resume values: total={d} direct={d} frame={d}",
            .{ resume_total, resume_value.direct.count, resume_value.frame.count },
        );
        if (resume_total > 0) {
            log.debug("resume-value-placement: total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
                resume_total,
                resume_value.direct.count,
                resume_value.frame.count,
                resume_value.direct.bytes,
                resume_value.frame.bytes,
            });
        }
        return .{ .total = resume_total, .placed = resume_value };
    }

    /// Value-container placement: a container has no direct placement; its writes and reads either
    /// share one segment (stack) or cross a suspension (frame). A container with no runtime bits is in
    /// neither: it owns no slot and its readers name the type's one value.
    fn valueContainer(
        pt: Zcu.PerThread,
        sema: *const Sema,
        tables: *const PlanTables,
        layout: *const SlotLayout,
        frame: FrameSourceTallies,
    ) Zcu.SemaError!Event {
        var container = Placed{ .frame = frame.value_container };
        for (tables.value_containers.items) |inst| {
            if (!layout.value_container_stack.contains(inst)) continue;
            const tally = container.of(.stack);
            tally.count += 1;
            tally.bytes += try dataOf(sema, inst).ty_pl.ty.toType().abiSizeSema(pt);
        }
        const container_total = container.total().count;
        if (container_total > 0) {
            log.debug("value-container-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
                container_total,
                container.stack.count,
                container.frame.count,
                container.stack.bytes,
                container.frame.bytes,
            });
        }
        return .{ .total = container_total, .placed = container };
    }

    /// A loop switch's operand only has to survive the back edge inside one drive, so the lowering puts
    /// it in an entry-zone alloca: the head stores the initial operand and every `switch_dispatch`
    /// stores the next one before jumping back, all in the same drive. The alloca is unconditional, so
    /// every non-zero-width operand the plan asked to place is in the table and the frame half is zero
    /// by construction rather than by a measurement that happens to come out zero. The equality below is
    /// the observation: an operand missing from the table is an alloca that stopped being issued -- a
    /// regression no behavioural test can see, since a stack slot the frame does not own still reads
    /// back the right value on the first drive.
    fn loopSwitch(
        pt: Zcu.PerThread,
        sema: *const Sema,
        layout: *const SlotLayout,
    ) Zcu.SemaError!Event {
        var loop_switch = Placed{};
        var loop_switch_it = layout.loop_switch_stack.iterator();
        while (loop_switch_it.next()) |entry| {
            const operand_ty = airViewOf(sema).typeOf(dataOf(sema, entry.key_ptr.*).pl_op.operand, &pt.zcu.intern_pool);
            const tally = loop_switch.of(.stack);
            tally.count += 1;
            tally.bytes += try operand_ty.abiSizeSema(pt);
        }
        const loop_switch_total: usize = layout.loop_switch_operand_count;
        alwaysAssert(
            loop_switch_total == loop_switch.stack.count,
            "loop-switch operands are not all in the entry zone: total={d} stack={d}",
            .{ loop_switch_total, loop_switch.stack.count },
        );
        alwaysAssert(loop_switch.stack.bytes <= layout.loop_switch_bytes, "loop-switch stack bytes exceed the operand bytes", .{});
        // `frame`/`frame_bytes` stay in the line, derived from the same two numbers rather than written
        // as constants: a loop-switch operand holds no frame slot (see `FrameSlotSource`), so these are
        // zero today, but the subtraction is what a reader checks a dropped alloca against if the
        // assertion above is ever weakened -- a literal zero would keep printing after the reading
        // stopped being true.
        loop_switch.frame = .{
            .count = loop_switch_total - loop_switch.stack.count,
            .bytes = layout.loop_switch_bytes - loop_switch.stack.bytes,
        };
        if (loop_switch_total > 0) {
            log.debug("loop-switch-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
                loop_switch_total,
                loop_switch.stack.count,
                loop_switch.frame.count,
                loop_switch.stack.bytes,
                loop_switch.frame.bytes,
            });
        }
        return .{ .total = loop_switch_total, .placed = loop_switch };
    }

    /// Register-value placement: a definition whose readers all share its segment needs no storage at
    /// all -- the consumer reads the instruction that produced the value -- which is the same `direct`
    /// answer a call result or a resume value gets. Only a definition the reachability criterion
    /// separates from a read takes the frame slot it parks in. There is no `stack` member: a register
    /// value has no entry-zone alloca as a possible destination, only its own instruction or the frame.
    ///
    /// The group is counted from the spill plan's own sets rather than from the layout, because the
    /// `direct` half has no table to walk: a value that never needed a slot left no record. The
    /// denominator is `SpillPlan.total_count`, which counts definitions that have runtime bits -- a
    /// zero-width value can never take a slot -- so `direct` is the remainder and the two add up by
    /// construction.
    ///
    /// Reported here rather than in `analyzeSpills` because a plan rebuild re-runs that analysis with an
    /// equal set: logging there would count one body twice.
    fn registerValue(spill: *const SpillPlan, frame: FrameSourceTallies) Event {
        const register_value_total: usize = spill.total_count;
        var register_value = Placed{ .frame = frame.register_value };
        alwaysAssert(
            register_value.frame.count == spill.slot_of.count(),
            "spilled values do not match the slots the spill plan holds: slots={d} frame={d}",
            .{ spill.slot_of.count(), register_value.frame.count },
        );
        // The count assertion below pins the count half of the residue; this one pins the byte half, which
        // is a bare subtraction into a `u64` and would wrap silently in a release build.
        alwaysAssert(
            register_value.frame.bytes <= spill.total_bytes,
            "spilled values carry more bytes than their definitions: frame={d} total={d}",
            .{ register_value.frame.bytes, spill.total_bytes },
        );
        register_value.direct = .{
            .count = register_value_total - register_value.frame.count,
            .bytes = spill.total_bytes - register_value.frame.bytes,
        };
        alwaysAssert(
            register_value_total == register_value.direct.count + register_value.frame.count,
            "register-value placements do not partition the definitions: total={d} direct={d} frame={d}",
            .{ register_value_total, register_value.direct.count, register_value.frame.count },
        );
        if (register_value_total > 0) {
            log.debug(
                "register-value-placement: total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
                .{
                    register_value_total,
                    register_value.direct.count,
                    register_value.frame.count,
                    register_value.direct.bytes,
                    register_value.frame.bytes,
                },
            );
        }
        return .{ .total = register_value_total, .placed = register_value };
    }

    /// Placement counts (diagnostic only): where each value lives on its way to its consumer, and what
    /// each placement carries in bytes of the delivered type. Every event reports the same shape:
    /// `total` is the number of values the event covers, the placement names (`direct` / `stack` /
    /// `frame`) are counts of those values, and `*_bytes` are the sizes of the delivered types in that
    /// placement. An event whose `total` is zero prints nothing: an absent line reads as zero, so a
    /// body's counts are its lines and the aggregate tools divide by the bodies that emitted the event.
    /// Every count is a property of the decisions rather than of the order the placements were decided
    /// in, which is why they are all reported here, after the last of them, instead of between them.
    ///
    /// The frame half of every event is read off the layout's own record (`FrameSourceTallies`), not
    /// re-derived from the tables that asked for slots. Both halves are then compared, so a value the
    /// placement tables believe is in the frame but the layout does not hold -- or a slot the layout
    /// holds that no placement claims -- fails here instead of showing up as a body whose events do not
    /// add up.
    fn report(
        pt: Zcu.PerThread,
        sema: *const Sema,
        tables: *const PlanTables,
        layout: *const SlotLayout,
        spill: *const SpillPlan,
    ) Zcu.SemaError!void {
        const frame_sources = try frameSources(pt, layout);
        const alloc_event = try alloc(pt, sema, tables, layout, frame_sources.by_source);

        const call = try callResult(pt, tables, layout, frame_sources.by_source);
        const resume_value = try resumeValue(pt, sema, tables, layout, frame_sources.by_source);
        const container = try valueContainer(pt, sema, tables, layout, frame_sources.by_source);

        const loop_switch = try loopSwitch(pt, sema, layout);
        const register_value = registerValue(spill, frame_sources.by_source);

        // The locals group aggregate: every value the placement events above cover, by the placement it
        // took, plus the frame's own field count and bytes. `total` partitions into `direct`, `stack`
        // and `frame`, and `frame` is the whole locals group -- including the slots the spill plan asked
        // for. Each per-kind `total` above already contains its own frame slots, so nothing is added for
        // the frame here; summing `frame_sources.total` as well would count every kind's frame placement
        // twice. `frame_bytes - max_slot_bytes` bounds what slot sharing could recover.
        const total = alloc_event.total + call.total + resume_value.total + container.total + loop_switch.total + register_value.total;
        // The members are summed here once rather than by hand six times: the alloc event and the
        // loop switch have no direct placement, a container has no direct one, and `register_value` has no stack
        // one, so each event's empty members add nothing. `register_value.direct` is the remainder its
        // helper computed from the spill plan's two readings, so it is already a member of `placed`.
        var locals = Placed{};
        inline for (.{ alloc_event.placed, call.placed, resume_value.placed, container.placed, loop_switch.placed, register_value.placed }) |kind| {
            inline for (@typeInfo(Placement).@"enum".fields) |field| {
                locals.of(@field(Placement, field.name)).add(kind.placed(@field(Placement, field.name)));
            }
        }
        const direct = locals.direct;
        const stack = locals.stack;
        const frame = locals.frame;
        alwaysAssert(
            total == direct.count + stack.count + frame.count,
            "local placements do not partition the values that asked for storage: total={d} direct={d} stack={d} frame={d}",
            .{ total, direct.count, stack.count, frame.count },
        );
        // The frame half has two independent readings -- the per-kind sums above and the group's own
        // field record -- so agreeing is evidence both visited the same slots.
        alwaysAssert(
            frame.count == frame_sources.total.count and frame.bytes == frame_sources.total.bytes,
            "local placements disagree with the frame group: placements={d}/{d} fields={d}/{d}",
            .{ frame.count, frame.bytes, frame_sources.total.count, frame_sources.total.bytes },
        );
        if (total > 0) {
            log.debug(
                "locals-placement: total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} max_slot_bytes={d}",
                .{
                    total,
                    direct.count,
                    stack.count,
                    frame.count,
                    direct.bytes,
                    stack.bytes,
                    frame.bytes,
                    frame_sources.largest_slot_bytes,
                },
            );
        }
    }
};

/// Loads to splice in front of a reader, keyed by the reader. A value crossing a suspension is
/// read back where it stands, and more than one slot can deliver the same instruction, so a
/// reader may hold several loads.
const LoadsByUser = std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index));

/// Slots a definition's store lands in, keyed by the definition: the emitter looks one up to
/// rewrite a read of a spilled value through the store that already filled the slot.
const StoreByDef = std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index);

/// How a definition reaches the readers `placeReads` rewrites. The two arms are the two sources
/// there are, and putting them in one union is what makes an impossible pair unrepresentable: a
/// value with storage cannot take the single-value path, and a value with no storage cannot take a
/// load.
///
/// The pair used to be `?Air.Inst.Index` plus a five-member `ReadShape`, and that let two members
/// name a branch they can never reach: a call result and a resume value are handed a non-optional
/// slot by their own placement (see `placeCallResultReads` / `placeYieldReads`), so their `slot_ptr`
/// is never null and the zero-width failure below is not theirs to report. A shape that cannot occur
/// is the same defect as a placement for values that have no storage.
const ReadSource = union(enum) {
    /// Storage the prologue can point a reader at: an entry-zone alloca, a frame field, the loop
    /// switch's slot, or the task's resume payload. The value has runtime bits, so every reader
    /// loads through it and the single-value path does not apply.
    slot: Air.Inst.Index,
    /// No storage at all: the value is the type's one possible value, which every reader names
    /// directly. Only a value with no runtime bits is delivered this way, and only the paths that
    /// can hand `placeReads` no storage name an origin, because the origin is the failure's subject
    /// when the type turns out to have neither storage nor a single value.
    single: ZeroWidthOrigin,
};

/// Which path delivered a zero-width value to its readers.
///
///   * a container -- its deliveries and reads name the type's one value, so it owns no slot;
///   * the zero-width walk over `zcall` results and `@yield` resume values -- the instruction still
///     drives its child or parks the task, only its value stops being storage.
///
/// A spilled definition is not a third path. A definition reaches `SpillPlan.defs` only through the
/// `needs_slot` gate, and a zero-width definition has no readers at all (see `analyzeSpills`), so it
/// never gets a slot and never reaches `emitSpills`. A call result with runtime bits and a resume
/// value with runtime bits are absent for a different reason: their placement hands `placeReads` a
/// slot, so they never ask this question.
const ZeroWidthOrigin = enum {
    container,
    z_inst,

    fn token(self: ZeroWidthOrigin) []const u8 {
        return switch (self) {
            .container => "container-reads",
            .z_inst => "zero-width-reads",
        };
    }
};

/// Which redirect the prologue is performing. The value names the rewrite in the debug log and
/// keeps the four call sites from spelling their own label.
const RewriteContext = enum {
    param_rewrite,
    alloc_rewrite,
    ret_ptr_rewrite,
    ret_ptr_scratch,

    fn token(self: RewriteContext) []const u8 {
        return switch (self) {
            .param_rewrite => "param-rewrite",
            .alloc_rewrite => "alloc-rewrite",
            .ret_ptr_rewrite => "ret-ptr-rewrite",
            .ret_ptr_scratch => "ret-ptr-scratch",
        };
    }
};

/// Which cleanup body owns a body, if any. A cleanup is an entry domain of its own: the cancel arm
/// enters it at most once per task, so a reader there is placed at the cleanup entry rather than by
/// the drive-cycle question. The owner chain of a body nested inside the cleanup reaches the same
/// cleanup body id. A broken chain is an internal invariant break, not a fourth answer.
const CleanupOwner = union(enum) { not_cleanup, body: u32 };

/// One cleanup body's readers of a parameter. The body runs at most once per task, so one load at
/// its first member serves every reader, including readers inside loops the cleanup contains.
const ParamCleanupGroup = struct {
    body_id: u32,
    first_inst: Air.Inst.Index,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// One parameter's cycle readers that share a container, plus the single drive root the container is
/// reached from. A group is one preheader load: every reader in it is redirected to that load.
const ParamCycleGroup = struct {
    container: Air.Inst.Index,
    root_node: u32,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// One cycle reader's drive-root answer, kept only long enough to log it after the whole parameter
/// has been classified: a group's placement can still fall back because another reader in the same
/// parameter has no usable container.
const ParamRootDecision = struct {
    reader: Air.Inst.Index,
    container: Air.Inst.Index,
    roots_count: u8,
    is_entry: bool,
    accepted: bool,
};

/// The material every body position may depend on, laid down before the walk emits anything, plus
/// the rewrites that point the body's uses at it: the frame access, the parameter and return-pointer
/// redirects, the slots for spilled values and for delivered results, and the reads that consume them.
/// A spilled definition and a delivered result take the same path (a slot pointer laid down ahead of
/// the body, a store where the value is defined, a load at every reader); the shapes differ only in
/// where that slot lives -- a frame field, an entry-zone alloca for a call result, or the resume payload the
/// driver fills -- which is why they share this walker and these tables instead of repeating the
/// argument list per shape. Everything here mutates the AIR being built, so the struct is built once
/// the frame is final (the frame decides which slot a value gets) and lives until the emitter reads
/// the two maps back.
const BodyPrologue = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    gpa: std.mem.Allocator,
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
    tables: *PlanTables,
    layout: *const SlotLayout,
    spill: *SpillPlan,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    params: BodyParams,
    frame_ptr_inst: Air.Inst.Index,
    result_ptr: ?ResultPointer,
    loads_by_user: *LoadsByUser,
    store_by_def: *StoreByDef,

    /// One parameter's rewrite state: the seven temporary lists the collection and classification
    /// fill, plus the fallback flag that decides whether the cycle groups can carry a preheader
    /// load. The lists live together because every one of them is per-parameter scratch and the
    /// three stages below hand the same set forward; keeping them in one owner is what lets
    /// `deinit` release the two group tables' nested readers in the same place that creates them.
    const ParamReaders = struct {
        readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        cleanup_groups: std.ArrayListUnmanaged(ParamCleanupGroup) = .empty,
        cycle_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        plain_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        prologue_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        groups: std.ArrayListUnmanaged(ParamCycleGroup) = .empty,
        root_decisions: std.ArrayListUnmanaged(ParamRootDecision) = .empty,
        fallback_to_prologue: bool = false,

        fn deinit(self: *ParamReaders, gpa: std.mem.Allocator) void {
            self.readers.deinit(gpa);
            for (self.cleanup_groups.items) |*group| group.readers.deinit(gpa);
            self.cleanup_groups.deinit(gpa);
            self.cycle_readers.deinit(gpa);
            self.plain_readers.deinit(gpa);
            self.prologue_readers.deinit(gpa);
            for (self.groups.items) |*group| group.readers.deinit(gpa);
            self.groups.deinit(gpa);
            self.root_decisions.deinit(gpa);
        }

        /// Sort one parameter's emitted readers by where their load has to run: a cleanup entry, a
        /// cycle container's preheader, or the function prologue. The cycle/plain split is the only
        /// decision made here; `classify` still has to check that every cycle reader of one container
        /// shares a drive entry.
        fn collect(self: *ParamReaders, prologue: *BodyPrologue, arg_inst: Air.Inst.Index) !FailureOr(void) {
            var user_cursor = prologue.emission_order.users.usersCursor(arg_inst);
            while (user_cursor.next()) |user| {
                if (user == arg_inst) continue;
                if (!prologue.readerIsEmitted(user)) continue;
                try self.readers.append(prologue.gpa, user);
                const owner = prologue.cleanupOwner(prologue.readerBodyId(user));
                switch (owner) {
                    .body => |cleanup_body_id| {
                        const first_inst = prologue.firstBodyMember(cleanup_body_id) orelse
                            return .{ .failure = decodeAirFailureFmt("prologue-cleanup-entry", "body_id={d}", .{cleanup_body_id}) };
                        var group_index: ?usize = null;
                        for (self.cleanup_groups.items, 0..) |group, index| {
                            if (group.body_id == cleanup_body_id) {
                                group_index = index;
                                break;
                            }
                        }
                        if (group_index == null) {
                            try self.cleanup_groups.append(prologue.gpa, .{
                                .body_id = cleanup_body_id,
                                .first_inst = first_inst,
                            });
                            group_index = self.cleanup_groups.items.len - 1;
                        }
                        try self.cleanup_groups.items[group_index.?].readers.append(prologue.gpa, user);
                    },
                    .not_cleanup => {
                        if (prologue.readerRepeatsWithinDrive(user)) {
                            try self.cycle_readers.append(prologue.gpa, user);
                        } else {
                            try self.plain_readers.append(prologue.gpa, user);
                        }
                    },
                }
            }
            return .{ .ok = {} };
        }

        /// Turn the cycle readers into one group per container and decide whether their preheader
        /// loads are admissible. A reader a container cannot cover, or a drive with several possible
        /// entries, falls back to the single prologue load that dominates every ordinary reader.
        /// Cleanup groups are placed separately: their body entry is the only path the cancel arm
        /// takes, and a prologue load there would be paid by every normal drive.
        fn classify(self: *ParamReaders, prologue: *BodyPrologue, entry_root: u32) !FailureOr(void) {
            for (self.cycle_readers.items) |user| {
                const user_node = prologue.emission_order.pos_of.get(user) orelse
                    abortCompilation("a parameter reader is not in the emission order: inst={d}", .{
                        @intFromEnum(user),
                    });
                // Cleanup readers never reach this query: `rewriteStorage` places them at their own
                // body entry, not by the cycle question. A repeating reader always has an enclosing
                // loop (or is the loop switch head), so a miss here is a body-tree/graph
                // disagreement rather than a reader without a container.
                const container = prologue.cycleContainer(user);
                const container_node = prologue.emission_order.pos_of.get(container) orelse
                    abortCompilation("a cycle container is not in the emission order: inst={d}", .{
                        @intFromEnum(container),
                    });
                const roots = prologue.graph.driveRootSet(entry_root, user_node);
                const root_count: u8 = switch (roots) {
                    .single => 1,
                    .multiple => 2,
                    .none => 0,
                };
                const enters_at_entry = switch (roots) {
                    .single => |root| root == entry_root,
                    else => false,
                };
                try self.root_decisions.append(prologue.gpa, .{
                    .reader = user,
                    .container = container,
                    .roots_count = root_count,
                    .is_entry = enters_at_entry,
                    .accepted = false,
                });
                const root_node = switch (roots) {
                    .single => |root| root,
                    .multiple, .none => {
                        self.fallback_to_prologue = true;
                        break;
                    },
                };
                // A root inside the container means a drive can resume there without running the
                // container's own instruction; a load hung on the container would not have run.
                if (container_node < root_node) {
                    self.fallback_to_prologue = true;
                    break;
                }
                var group_index: ?usize = null;
                for (self.groups.items, 0..) |*group, index| {
                    if (group.container == container) {
                        group_index = index;
                        break;
                    }
                }
                if (group_index) |index| {
                    // One container, one load: every reader share of it must come from the same drive
                    // entry, or the first reader's load is not guaranteed to have run on the other
                    // reader's path.
                    if (self.groups.items[index].root_node != root_node) {
                        self.fallback_to_prologue = true;
                        break;
                    }
                } else {
                    try self.groups.append(prologue.gpa, .{ .container = container, .root_node = root_node });
                    group_index = self.groups.items.len - 1;
                }
                try self.groups.items[group_index.?].readers.append(prologue.gpa, user);
                self.root_decisions.items[self.root_decisions.items.len - 1].accepted = true;
            }
            for (self.root_decisions.items) |decision| {
                log.debug("param-root-set: container={d} reader={d} roots={d} entry={} placement={s}", .{
                    @intFromEnum(decision.container),
                    @intFromEnum(decision.reader),
                    decision.roots_count,
                    decision.is_entry,
                    if (decision.accepted and !self.fallback_to_prologue) "preheader" else "prologue",
                });
            }
            if (self.fallback_to_prologue) {
                try self.prologue_readers.appendSlice(prologue.gpa, self.cycle_readers.items);
                try self.prologue_readers.appendSlice(prologue.gpa, self.plain_readers.items);
            }
            return .{ .ok = {} };
        }

        /// Lay down the one field pointer the parameter's loads share, then one load per placement
        /// its readers were sorted into. The all-uses sweep closes the parameter: it is the audit for
        /// a reference the users index did not report, and it has to run after every placement.
        /// Between them it would re-point the readers whose own redirect has not been written yet --
        /// cleanup groups and container preheaders both sit after the prologue -- and their
        /// `redirectRead` would then find nothing, silently leaving its load dead and reporting a
        /// placement that did not happen. A remaining reference reaches this dominating prologue load
        /// instead.
        fn emit(
            self: *ParamReaders,
            prologue: *BodyPrologue,
            arg_inst: Air.Inst.Index,
            slot_pos: usize,
            inst_count: u32,
        ) !FailureOr(void) {
            const field = paramSlotFieldAt(slot_pos);
            const arg_ty = dataOf(prologue.sema, arg_inst).arg.ty.toType();
            // All placements share the one field pointer; the loads differ only in where they run.
            const field_ptr = try emitParamFieldPtr(prologue.pt, prologue.writer, prologue.frame_ptr_inst, arg_inst, field);
            try prologue.emitted_body.append(prologue.gpa, field_ptr);
            var walker = RefRewriter{ .sema = prologue.sema };

            // The prologue load is laid down first because it has to dominate every reader it
            // serves; its readers are redirected with the others below, and the all-uses sweep that
            // ends this parameter runs after them (see the note there).
            const prologue_load: ?Air.Inst.Index = if (self.prologue_readers.items.len != 0) blk: {
                const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
                try prologue.emitted_body.append(prologue.gpa, load);
                break :blk load;
            } else null;
            if (prologue_load) |load| {
                for (self.prologue_readers.items) |user| {
                    if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                        return .{ .failure = failure };
                }
            }

            for (self.cleanup_groups.items) |group| {
                const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
                try prologue.registerLoad(group.first_inst, load);
                log.debug("param-cleanup-load: body_id={d} param_inst={d} first_inst={d} reader_count={d} placement=cleanup-entry", .{
                    group.body_id,
                    @intFromEnum(arg_inst),
                    @intFromEnum(group.first_inst),
                    group.readers.items.len,
                });
                for (group.readers.items) |user| {
                    if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                        return .{ .failure = failure };
                }
            }

            if (!self.fallback_to_prologue) {
                for (self.groups.items) |group| {
                    const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
                    try prologue.registerLoad(group.container, load);
                    for (group.readers.items) |user| {
                        if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                            return .{ .failure = failure };
                    }
                }
                for (self.plain_readers.items) |user| {
                    if ((try prologue.loadRedirect(&walker, user, arg_inst, arg_ty, field_ptr)).failureOrNull()) |failure|
                        return .{ .failure = failure };
                }
            }

            if (prologue_load) |load| {
                if ((try prologue.redirectUses(inst_count, arg_inst, load.toRef(), .param_rewrite)).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
            return .{ .ok = {} };
        }
    };

    /// Rewrite one parameter's readers and lay down the loads they share. The collection,
    /// classification and emission pass one `ParamReaders` between them, so the seven temporary
    /// lists are released once, at the end of the parameter, instead of at each stage's exit.
    fn rewriteParamReaders(
        self: *BodyPrologue,
        arg_inst: Air.Inst.Index,
        slot_pos: usize,
        entry_root: u32,
        inst_count: u32,
    ) Zcu.SemaError!FailureOr(void) {
        var readers = ParamReaders{};
        defer readers.deinit(self.gpa);
        if ((try readers.collect(self, arg_inst)).failureOrNull()) |failure| return .{ .failure = failure };
        // A parameter with no emitted reader keeps its frame slot but costs no material: the caller
        // still writes it, and no instruction in this body will load it.
        if (readers.readers.items.len == 0) return .{ .ok = {} };
        if ((try readers.classify(self, entry_root)).failureOrNull()) |failure| return .{ .failure = failure };
        return readers.emit(self, arg_inst, slot_pos, inst_count);
    }

    /// Point the body's uses at the material that replaces a function-level value: a frame load for a
    /// parameter, a slot pointer for a local that left the stack, or the caller's result location for
    /// the return pointer. Runs before any label or dispatch lands, because the operand walker
    /// refuses unknown tags (`z_label` among them) and the replacement refs have to dominate every
    /// reader.
    fn rewriteStorage(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
        // The body as it stood before any of this material existed. A slot pointer the pass built, or
        // load carries no function-level value, so only the original instructions can hold a
        // reference that needs redirecting -- and reading the count once keeps each rewrite linear
        // in the body instead of in what the rewrites themselves append.
        const inst_count: u32 = @intCast(self.sema.air_instructions.len);
        const entry_root = bodyEntry(self.emission_order, 0) orelse
            return .{ .failure = decodeAirFailure("prologue-body-entry") };
        for (self.params.user_param_insts.items, 0..) |arg_inst, slot_pos| {
            if ((try self.rewriteParamReaders(arg_inst, slot_pos, entry_root, inst_count)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        for (self.tables.local_insts.items) |local_inst| {
            // A local that stays on the stack keeps its own storage: there is no slot pointer to
            // send its uses at, and the body lays the `alloc` down itself.
            if (self.layout.local_stack.contains(local_inst)) continue;
            const slot_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try naturalPtrType(
                    self.pt,
                    dataOf(self.sema, local_inst).ty.childType(self.pt.zcu),
                )).toIntern()),
                self.frame_ptr_inst.toRef(),
                self.tables.local_slot.get(local_inst).?,
            );
            try self.emitted_body.append(self.gpa, slot_ptr);
            if ((try self.redirectUses(inst_count, local_inst, slot_ptr.toRef(), .alloc_rewrite)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        // A return pointer names the caller's result location. A body whose result has no runtime
        // bits has no such location (`result_ptr` is null), but its `ret_ptr` still needs a defined
        // address: the composite-write path derives field pointers from it, and those instructions
        // stay in the body (the stores through them are the ones Sema already dropped). An `alloc`
        // of the pointer type is the upstream answer for "the address of a zero-bit value": it
        // lowers to a well-defined non-null integer, and nothing is ever written through it.
        if (self.result_ptr) |result_ptr| {
            for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
                if ((try self.redirectUses(inst_count, ret_ptr_inst, result_ptr.ref, .ret_ptr_rewrite)).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        } else {
            for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
                const scratch = try self.writer.appendAlloc(dataOf(self.sema, ret_ptr_inst).ty);
                try self.emitted_body.append(self.gpa, scratch);
                if ((try self.redirectUses(inst_count, ret_ptr_inst, scratch.toRef(), .ret_ptr_scratch)).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        }
        return .{ .ok = {} };
    }

    /// Whether an instruction the users index reports will actually be laid down as a reader.
    /// Debug records and stores a child already filled are dropped by the emitter, so a load placed
    /// before them would run without being read. Every other user is a real operand read.
    fn readerIsEmitted(self: *const BodyPrologue, user: Air.Inst.Index) bool {
        if (emitsNothing(tagOf(self.sema, user))) return false;
        if (self.tables.store_filled.contains(user)) return false;
        return true;
    }

    /// The body a reader is emitted in. A lowered-try stand-in is not a body member, so its owner is
    /// found by reversing `plan.lowered_try_of`. Callers take readers from `UsersIndex` and drop the
    /// shapes the emitter skips, so every remaining reader is one of these two; a miss means the
    /// body tree, the emission order and the index disagree.
    fn readerBodyId(self: *const BodyPrologue, user: Air.Inst.Index) u32 {
        const body_tree = self.emission_order.body_tree;
        if (body_tree.body_of.get(user)) |body_id| return body_id;
        var try_it = self.emission_order.lowered_try_of.iterator();
        while (try_it.next()) |entry| {
            if (entry.value_ptr.flag == user or entry.value_ptr.payload == user) {
                return body_tree.body_of.get(entry.key_ptr.*) orelse
                    abortCompilation("a lowered try stand-in has no owning body: inst={d}", .{
                        @intFromEnum(entry.key_ptr.*),
                    });
            }
        }
        abortCompilation("a parameter reader is neither a body member nor a lowered-try stand-in: inst={d}", .{
            @intFromEnum(user),
        });
    }

    /// The cleanup body that owns `body_id`, if any. A cleanup body is its own owner; a nested body
    /// reaches it through the owner chain, so a reader inside a loop inside a cleanup still answers
    /// the same body. The owner relation is a tree: a cycle, a missing owner, or an owner outside
    /// the body table means the body tree and the walk disagree, which is not a placement answer.
    fn cleanupOwner(self: *const BodyPrologue, body_id: u32) CleanupOwner {
        const body_tree = self.emission_order.body_tree;
        var current = body_id;
        var steps: usize = 0;
        while (true) {
            if (@as(usize, current) >= body_tree.bodies.items.len) {
                abortCompilation("body owner chain left the body table: body={d}", .{current});
            }
            if (steps > body_tree.bodies.items.len) {
                abortCompilation("body owner chain does not terminate: body={d}", .{body_id});
            }
            const info = body_tree.bodies.items[current];
            if (info.body_kind == .cleanup_body) return .{ .body = current };
            const owner = info.owner orelse return .not_cleanup;
            current = body_tree.body_of.get(owner) orelse
                abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
                    current, @intFromEnum(owner),
                });
            steps += 1;
        }
    }

    /// The first member of a tabled body. A load placed at a cleanup entry rides in front of this
    /// member, so `emitBody` lays it down before anything the cleanup itself emits, a container's own
    /// labels included. Callers ask only about a cleanup body that already has a reader, so an empty
    /// body or an entry the recording never saw is a failed body read, reported by the caller.
    fn firstBodyMember(self: *const BodyPrologue, body_id: u32) ?Air.Inst.Index {
        const node = bodyEntry(self.emission_order, body_id) orelse return null;
        if (node == no_node or node >= self.emission_order.order.items.len) return null;
        return self.emission_order.order.items[node];
    }

    /// Whether one drive can execute this ordinary reader more than once. A cleanup reader never
    /// reaches this question: its body is entered at most once per task, and `rewriteStorage`
    /// places its load at the cleanup entry. The graph answers the loop question on emission edges:
    /// a `@yield` cuts the back edge, a `zcall` does not. The reader came from `UsersIndex`, so its
    /// node exists; a miss is an internal invariant break.
    fn readerRepeatsWithinDrive(self: *BodyPrologue, user: Air.Inst.Index) bool {
        const node = self.emission_order.pos_of.get(user) orelse
            abortCompilation("a parameter reader is not in the emission order: inst={d}", .{
                @intFromEnum(user),
            });
        return self.graph.hasCycleWithinDrive(node);
    }

    /// The outermost cycle container that encloses the reader and can carry its preheader load.
    /// A loop-switch head with no outer cycle is its own container: the member hook emits the load
    /// before the switch's initial store and head label, and a dispatch jumps back past it. Callers
    /// ask only about a reader the graph reports as repeating within one drive, so the answer is
    /// always an enclosing loop (or the reader itself); a cleanup domain or a broken owner chain is
    /// an internal invariant break.
    fn cycleContainer(self: *const BodyPrologue, user: Air.Inst.Index) Air.Inst.Index {
        const body_tree = self.emission_order.body_tree;
        var current = self.readerBodyId(user);
        var container: ?Air.Inst.Index = null;
        var steps: usize = 0;
        while (true) {
            if (@as(usize, current) >= body_tree.bodies.items.len) {
                abortCompilation("body owner chain left the body table: body={d}", .{current});
            }
            if (steps > body_tree.bodies.items.len) {
                abortCompilation("body owner chain does not terminate: inst={d}", .{@intFromEnum(user)});
            }
            const info = body_tree.bodies.items[current];
            // A cleanup body is an entry domain of its own: the cancel arm enters it, and a
            // preheader in an ordinary body does not dominate that entry. Cleanup readers are
            // classified before this query, so reaching one here means the two classifications
            // disagree.
            if (info.body_kind == .cleanup_body) {
                abortCompilation("a cleanup reader reached the cycle-container query: inst={d}", .{
                    @intFromEnum(user),
                });
            }
            const owner = info.owner orelse break;
            switch (tagOf(self.sema, owner)) {
                .loop, .loop_switch_br => container = owner,
                else => {},
            }
            current = body_tree.body_of.get(owner) orelse
                abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
                    current, @intFromEnum(owner),
                });
            steps += 1;
        }
        if (container) |found| return found;
        if (tagOf(self.sema, user) == .loop_switch_br) return user;
        abortCompilation("a reader that repeats within a drive has no enclosing loop container: inst={d}", .{
            @intFromEnum(user),
        });
    }

    /// Swap every use of `old` for `new` among the body's first `inst_count` instructions, then the
    /// call argument tables (a copy the emitter reads later, so it needs the same redirect). A
    /// reference still in place afterwards is one the walk did not see, and the body cannot be laid
    /// down with it left behind. `context` names the rewrite in the debug log.
    fn redirectUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index, new: Air.Inst.Ref, context: RewriteContext) Zcu.SemaError!FailureOr(void) {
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
        var walker = RefRewriter{ .sema = self.sema };
        for (0..inst_count) |j| {
            const user: Air.Inst.Index = @enumFromInt(j);
            if (user == old) continue;
            const outcome = try walker.visit(user, .{
                .replace = .{ .old = old, .new = new },
            });
            if (!outcome.ok) {
                log.debug("rewrite-unmodeled: context={s} use_inst={d}", .{ context.token(), @intFromEnum(user) });
                return .{ .failure = instructionFailure("operand-walk", tagOf(self.sema, user)) };
            }
            if (dataHoldsRef(self.sema, user, old)) |word| {
                reportMissedRef(self.sema, user, old, word);
                return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                    @tagName(tagOf(self.sema, user)), @intFromEnum(user),
                }) };
            }
        }
        return .{ .ok = {} };
    }

    /// Register a load to splice in front of `user`. A reader may already hold loads for other
    /// values, and a container owns one shared load for all readers in its cycle group, so the list
    /// is appended to rather than replaced.
    fn registerLoad(self: *BodyPrologue, user: Air.Inst.Index, load: Air.Inst.Index) Zcu.SemaError!void {
        const entry = try self.loads_by_user.getOrPut(self.gpa, user);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(self.gpa, load);
    }

    /// Append a load of `slot_ptr` for `user`, register it against that reader, and point the read at
    /// it. The caller owns the guards (which readers need a load at all); this is the part every
    /// read shape does the same way.
    fn loadRedirect(
        self: *BodyPrologue,
        walker: *RefRewriter,
        user: Air.Inst.Index,
        def: Air.Inst.Index,
        def_ty: Type,
        slot_ptr: Air.Inst.Index,
    ) Zcu.SemaError!FailureOr(void) {
        const load = try self.writer.appendLoad(
            Air.internedToRef(def_ty.toIntern()),
            slot_ptr.toRef(),
        );
        try self.registerLoad(user, load);
        return self.redirectRead(walker, user, def, load.toRef());
    }

    /// Point one reader at `replacement`, and require that the rewrite landed. The
    /// replacement is a slot load for a value that crosses a suspend, or the type's one value for a
    /// value that has no bits. The call-site argument tables are a copy of the body's operands, so
    /// they are relinked here rather than at each read shape.
    ///
    /// A reader with no reference left is the shape a second rewrite of the same instruction leaves
    /// behind: the first replacement stands, the second load is dead, and the placement it reports
    /// never happened. Every caller takes its readers from `UsersIndex`, which reports only
    /// instructions that hold the definition, so the miss can only come from this pass rewriting one
    /// reader twice -- an invariant no program shape can produce, hence `alwaysAssert`.
    fn redirectRead(
        self: *BodyPrologue,
        walker: *RefRewriter,
        user: Air.Inst.Index,
        def: Air.Inst.Index,
        replacement: Air.Inst.Ref,
    ) Zcu.SemaError!FailureOr(void) {
        const outcome = try walkInstruction(walker, user, .{ .replace = .{ .old = def, .new = replacement } });
        if (!outcome.ok) return .{ .failure = instructionFailure("operand-walk", tagOf(self.sema, user)) };
        alwaysAssert(outcome.found, "reader holds no reference to the value being redirected", .{});
        relinkSiteArgs(&self.tables.call_site_of, user, def, replacement);
        return .{ .ok = {} };
    }

    /// Lay down a spilled definition: its slot pointer, the store that fills it, and a load at
    /// every reader a suspension separates from the definition. The definition dominates its
    /// readers, so the store runs on every path that reaches one; the slot pointer keeps every
    /// such load valid after the suspension.
    /// Lay down the slot pointer and the definition's store for every spilled value, then point each
    /// reader that crosses a suspension at a fresh load of that slot.
    ///
    /// Answers `false` when the operand walk does not model a reader: the shape it cannot enumerate
    /// is a failure the caller has to report, not a failure to allocate. Every prologue step that
    /// walks answers this way.
    fn emitSpills(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
        // The users index was built before this material existed, so the walk below visits the
        // instructions that existed then; the material itself carries no cross-suspend operand.
        for (self.spill.defs.items) |def| {
            const def_ty = self.spill.ty_of.get(def).?;
            // Both tables hold an entry for every definition: `analyzeSpills` asserts the type has
            // runtime bits before admitting one, and `SlotLayout.init` reserves a slot for each.
            const slot = self.spill.slot_of.get(def).?;
            const slot_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try naturalPtrType(self.pt, def_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                slot,
            );
            try self.emitted_body.append(self.gpa, slot_ptr);
            const store = try self.writer.appendStore(slot_ptr.toRef(), def.toRef());
            logAllocStore(self.sema, def.toRef(), .spill_def);
            try self.store_by_def.put(self.gpa, def, store);
            var spill_walker = RefRewriter{ .sema = self.sema };
            var user_cursor = self.emission_order.users.usersCursor(def);
            while (user_cursor.next()) |user| {
                if (user == def) continue;
                // The spill set was derived from this same predicate, so a read it does not report is
                // left alone and a read it reports is rewritten: the two passes have to agree, or a
                // read would use the original value across the suspension the slot exists to survive.
                // The index holds laid-down users only, so a read without a node is the index and the
                // node table disagreeing, not a read to skip.
                alwaysAssert(self.emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
                // A record the emitter lays no instruction down for takes no load, and `analyzeSpills`
                // derived the set without it; `placeReads` skips the same set.
                if (emitsNothing(tagOf(self.sema, user))) continue;
                if (!liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .register_value, def, user)) continue;
                if ((try self.loadRedirect(&spill_walker, user, def, def_ty, slot_ptr)).failureOrNull()) |failure| {
                    log.debug("spill-rewrite: use_inst={d}", .{@intFromEnum(user)});
                    return .{ .failure = failure };
                }
            }
        }
        return .{ .ok = {} };
    }

    /// Point every reader of `def` at a fresh load of `slot_ptr`, or, when the value has no runtime
    /// bits, at the type's one possible value (`slot_ptr == null`). A load takes the read's own
    /// place, so it shares the arm with its consumer and no join can route around it; only an
    /// instruction the walk lays down can dangle, and a `br` into a container is that container's
    /// delivery, not a read of its result. The unmodeled tag goes into the returned failure so the
    /// user-visible wording can name the construct instead of the stage.
    ///
    /// `source` decides which of the two paths this is, so neither call site can ask for a load
    /// without storage or a single value without saying where the question came from.
    ///
    /// A one-valued type is named by its one possible value even when that value has no
    /// representation of its own (an empty enum's `u0` tag). The consumers this pass rewrites
    /// either fold it (`switch_br`), drop the store (Sema drops a store of a type with one possible
    /// value), skip the call argument (the callee's parameter iteration reports `.no_bits`), or
    /// gate the slot on "has runtime bits" (the result slot and the resume payload). Inline
    /// assembly is the one consumer that would materialize it, and Sema rejects a zero-bit operand
    /// in `zirAsm`, so an accepted body never hands one to codegen.
    fn placeReads(
        self: *BodyPrologue,
        def: Air.Inst.Index,
        def_ty: Type,
        source: ReadSource,
    ) Zcu.SemaError!FailureOr(void) {
        const single: ?Air.Inst.Ref = switch (source) {
            .slot => null,
            .single => |origin| (try singleValueRef(self.sema, def_ty)) orelse {
                // No runtime bits and no single value: a comptime-only type (`type`,
                // `comptime_int`), which Sema keeps out of runtime values (see `singleValueRef`).
                // Refusing here keeps the pass from parking a value its readers could not name.
                return .{ .failure = decodeAirFailure(origin.token()) };
            },
        };
        var walker = RefRewriter{ .sema = self.sema };
        var user_cursor = self.emission_order.users.usersCursor(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            const use_tag = tagOf(self.sema, user);
            // A record the emitter lays no instruction down for is not a reader of this value: the
            // flattening drops it, so a load placed before it would run with nothing to consume it.
            if (emitsNothing(use_tag)) continue;
            // A store the callee's write already filled reads nothing (see `PlanTables.store_filled`),
            // so its operand keeps naming the z instruction and the emitter lays no store down.
            if (self.tables.store_filled.contains(user)) continue;
            if (use_tag == .br and dataOf(self.sema, user).br.block_inst == def) continue;
            const placed = if (single) |value|
                try self.redirectRead(&walker, user, def, value)
            else
                try self.loadRedirect(
                    &walker,
                    user,
                    def,
                    def_ty,
                    switch (source) {
                        .slot => |slot_ptr| slot_ptr,
                        // `single` is only null on the `.slot` arm, so this arm cannot be reached;
                        // naming it keeps the switch total rather than silently falling through.
                        .single => abortCompilation("a single-value read reached the load path", .{}),
                    },
                );
            if (placed.failureOrNull()) |failure| return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }

    /// A value-carrying container delivers its result into its own frame slot, or into the alloca
    /// that stands in for one when the read stays in the same segment. The slot pointer is issued in
    /// the prologue, so the read stays valid across a suspend as well. A container whose value has
    /// no runtime bits has no slot (`SlotLayout` skipped it) and no store (`carriesValue` refuses
    /// it): its readers name the type's one value instead.
    fn placeContainerReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
        for (self.tables.value_containers.items) |block_inst| {
            const container_ty = dataOf(self.sema, block_inst).ty_pl.ty.toType();
            if (!container_ty.hasRuntimeBits(self.pt.zcu)) {
                if ((try self.placeReads(block_inst, container_ty, .{ .single = .container })).failureOrNull()) |failure|
                    return .{ .failure = failure };
                continue;
            }
            const slot_ptr = if (self.layout.value_container_stack.get(block_inst)) |alloc_inst| alloc_inst else blk: {
                const field_ptr = try self.writer.appendFieldPtr(
                    Air.internedToRef((try naturalPtrType(self.pt, container_ty)).toIntern()),
                    self.frame_ptr_inst.toRef(),
                    self.tables.value_container_slot.get(block_inst).?,
                );
                try self.emitted_body.append(self.gpa, field_ptr);
                break :blk field_ptr;
            };
            if ((try self.placeReads(block_inst, container_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }

    /// A call result lands in the caller-side slot the frame reserved for it, in the alloca that
    /// serves the reads in this segment, or in the loop switch's slot a dispatch re-enters.
    fn placeCallResultReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
        for (self.tables.call_result_slot_requests.items) |z_inst| {
            const site = self.tables.call_site_of.get(z_inst).?;
            const callee_result_ty = site.callee_result_ty;
            const slot_ptr: Air.Inst.Index = blk: {
                if (self.layout.call_result_stack.get(z_inst)) |alloc_inst| break :blk alloc_inst;
                // The switch's slot is issued with the entry zone, before the frame access, so the
                // read needs no pointer of its own: the alloca already says where the value is.
                if (self.tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
                    const switch_inst = dataOf(self.sema, dispatch_inst).br.block_inst;
                    break :blk self.layout.loop_switch_stack.get(switch_inst) orelse
                        abortCompilation("dispatch delivery without a loop-switch slot", .{});
                }
                const field_ptr = try self.writer.appendFieldPtr(
                    Air.internedToRef((try naturalPtrType(self.pt, callee_result_ty)).toIntern()),
                    self.frame_ptr_inst.toRef(),
                    self.tables.call_result_slot.get(z_inst).?,
                );
                try self.emitted_body.append(self.gpa, field_ptr);
                break :blk field_ptr;
            };
            if ((try self.placeReads(z_inst, callee_result_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }

    /// A resume value is delivered out of band: the driver writes the argument into the task's
    /// `.resuming` payload, so a read that happens before the next suspension reads it in place
    /// there, with no slot and no consumer to write for. Only a read that crosses a further
    /// suspension needs the frame slot the resume value save fills, and its field pointer is laid
    /// down once per yield.
    fn placeYieldReads(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
        const direct_state_ptr = try self.payloadStatePointer(task_arg);
        for (self.tables.yield_slot_requests.items) |inst| {
            const yield_ty = dataOf(self.sema, inst).ty_op.ty.toType();
            const yield_ptr_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, yield_ty)).toIntern());
            const slot_ptr: Air.Inst.Index = if (self.layout.yield_direct.contains(inst)) payload_slot: {
                const payload_ptr = try self.writer.appendFieldPtr(
                    yield_ptr_ty_ref,
                    direct_state_ptr.?.toRef(),
                    TaskStateIndex.resuming,
                );
                try self.emitted_body.append(self.gpa, payload_ptr);
                break :payload_slot payload_ptr;
            } else frame_slot: {
                const field_ptr = try self.writer.appendFieldPtr(
                    yield_ptr_ty_ref,
                    self.frame_ptr_inst.toRef(),
                    self.tables.yield_slot.get(inst).?,
                );
                try self.emitted_body.append(self.gpa, field_ptr);
                break :frame_slot field_ptr;
            };
            if ((try self.placeReads(inst, yield_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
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
    /// Sema; see `placeReads`). A value with no reader at all needs neither: the call still drives,
    /// the yield still parks.
    fn placeZeroWidthReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
        const sets = [_]*const std.AutoHashMapUnmanaged(Air.Inst.Index, void){
            &self.tables.zero_width_calls,
            &self.tables.zero_width_yields,
        };
        for (sets) |set| {
            var site_it = set.keyIterator();
            while (site_it.next()) |inst| {
                const ty = airViewOf(self.sema).typeOfIndex(inst.*, &self.pt.zcu.intern_pool);
                if ((try self.placeReads(inst.*, ty, .{ .single = .z_inst })).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        }
        return .{ .ok = {} };
    }

    /// Issue the task's resume-payload pointer, once, when some yield reads its value straight from
    /// the payload instead of going through a frame slot (the resume value save fills that slot).
    fn payloadStatePointer(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Index {
        if (self.layout.yield_direct.count() == 0) return null;
        const task_ty = self.tables.task_ty.?;
        const task_ptr = try self.writer.appendBitcast(
            Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern()),
            task_arg.toRef(),
        );
        const state_ty = task_ty.fieldType(TaskHeadLayout.state, self.pt.zcu);
        const state_ptr_inst = try self.writer.appendFieldPtr(
            Air.internedToRef((try self.pt.singleMutPtrType(state_ty)).toIntern()),
            task_ptr.toRef(),
            TaskHeadLayout.state,
        );
        try self.emitted_body.appendSlice(self.gpa, &.{ task_ptr, state_ptr_inst });
        return state_ptr_inst;
    }
};

/// A zfn body's parameters in the order the zfn ABI lays them down: the user's own first, then the
/// three hidden ones -- the task pointer (the allocation base/head, the same for every frame in the
/// call chain), the frame pointer, and the result pointer.
const BodyParams = struct {
    user_param_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    task: Air.Inst.Index,
    frame: Air.Inst.Index,
    result: Air.Inst.Index,

    fn deinit(self: *BodyParams, gpa: std.mem.Allocator) void {
        self.user_param_insts.deinit(gpa);
    }
};

/// Split the body's `.arg` instructions at the hidden-parameter boundary. A body with fewer than the
/// three hidden parameters cannot be lowered: the ABI always passes them, so the count is a
/// structural precondition of the zfn calling convention rather than a shape to support.
/// `.failure` carries the count refusal; the caller does not add a reason.
fn splitBodyParams(
    sema: *const Sema,
    main: []const Air.Inst.Index,
    gpa: std.mem.Allocator,
) Zcu.SemaError!FailureOr(BodyParams) {
    var arg_count: u32 = 0;
    for (main) |inst| {
        if (tagOf(sema, inst) == .arg) arg_count += 1;
    }
    if (arg_count < z_hidden_param_count) {
        return .{ .failure = decodeAirFailureFmt("arg-count", "arg_count={d}", .{arg_count}) };
    }
    const user_count = arg_count - z_hidden_param_count;
    var params: BodyParams = .{ .task = undefined, .frame = undefined, .result = undefined };
    errdefer params.deinit(gpa);
    var seen: u32 = 0;
    for (main) |inst| {
        if (tagOf(sema, inst) != .arg) continue;
        seen += 1;
        if (seen <= user_count) {
            try params.user_param_insts.append(gpa, inst);
        } else if (seen == user_count + 1) {
            params.task = inst;
        } else if (seen == user_count + 2) {
            params.frame = inst;
        } else if (seen == user_count + 3) {
            params.result = inst;
        }
    }
    return .{ .ok = params };
}

/// Prove this body's `.arg` sequence is its declared user parameter list with the single-valued
/// parameters removed, in declaration order and with their types. `SlotLayout` builds the frame's
/// parameter section from the `.arg` sequence, every site addresses it by slot position, and the
/// sites decide which arguments get a slot with `paramNeedsSlot` -- so the sequence and the
/// declaration have to agree. When they do not, the sites and the callee are counting different
/// parameters, and the mismatch surfaces as a wrong slot, a store past the frame, or a garbage
/// parameter -- silently, because each individual write is well-typed. An internal invariant, hence
/// panic instead of refusing: no user shape makes it false.
///
/// A zfn's function type spells the user parameters out and then the hidden triple the ABI appends
/// (task, frame, result); only the prefix is the frame's parameter list, and the `.arg` instructions
/// for the triple are the last three of the body's own sequence.
fn assertParamSlotSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    arg_insts: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const fn_ty = Type.fromInterned(zcu.funcInfo(func_index).ty);
    const fn_info = zcu.typeToFunc(fn_ty) orelse
        abortCompilation("zfn body {d} has no function type", .{@intFromEnum(func_index)});
    if (fn_info.param_types.len < z_hidden_param_count) {
        abortCompilation("zfn body {d} declares fewer parameters than the hidden ABI triple", .{
            @intFromEnum(func_index),
        });
    }
    const declared_user_params = fn_info.param_types.get(ip)[0 .. fn_info.param_types.len - z_hidden_param_count];
    var slot_pos: usize = 0;
    for (declared_user_params) |param_ty| {
        if (!try paramNeedsSlot(sema, Type.fromInterned(param_ty))) continue;
        if (slot_pos >= arg_insts.len) {
            abortCompilation("zfn body {d} has no slot for declared parameter {d}", .{
                @intFromEnum(func_index), slot_pos,
            });
        }
        const arg_ty = dataOf(sema, arg_insts[slot_pos]).arg.ty.toType();
        if (arg_ty.toIntern() != param_ty) {
            abortCompilation("zfn body {d} parameter slot {d} holds type {d}, declared {d}", .{
                @intFromEnum(func_index), slot_pos, @intFromEnum(arg_ty.toIntern()), @intFromEnum(param_ty),
            });
        }
        slot_pos += 1;
    }
    if (slot_pos != arg_insts.len) {
        abortCompilation("zfn body {d} has {d} parameter slots, declared {d}", .{
            @intFromEnum(func_index), arg_insts.len, slot_pos,
        });
    }
}

/// Rewrite every `@task()` z instruction in the body into the bitcast that names the hidden task parameter.
/// The z instruction has no instruction of its own; the walk lays this one down as an ordinary value, so
/// the cross-suspend analysis sees a value rather than a construct it would have to special-case.
fn lowerZTaskInst(
    sema: *Sema,
    body_tree: *const BodyTree,
    task_arg: Air.Inst.Index,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    var task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_defs.deinit(gpa);
    try collectTaggedMembers(sema, body_tree, .z_task, &task_defs, gpa);
    for (task_defs.items) |inst| {
        const ty = dataOf(sema, inst).ty_op.ty;
        setTag(sema, inst, .bitcast);
        dataPtrOf(sema, inst).* = .{ .ty_op = .{ .ty = ty, .operand = task_arg.toRef() } };
    }
}

/// Lower one zfn body: plan it, lay its frame out, expand its spawn sites, emit the flat body and
/// check it before handing it back.
///
/// The stages below run in the only order that works, and each one names what breaks when it moves,
/// because the order is this function's content rather than its presentation:
///
///   . plan layer     — the body tree, plan and audit describe the body as Sema left it, so they run
///                      before anything is appended; the body list is copied out for the same reason,
///                      since a later append moves the storage a live slice points into.
///   . scope gate     — refusals here cost nothing: nothing has been appended yet, so a refusal
///                      leaves the instruction stream exactly as the caller's snapshot will restore it.
///   . first growth   — the try stand-ins appear here and never earlier: the walk below orders them
///                      like any other definition, so they must exist before it starts.
///   . layout         — the frame asks the emission order for its evidence (the segment a value lives in,
///                      derived from emission position) and takes its spill slots from the plan, so
///                      both have to be
///                      complete; the slot maps it fills are what the prologue rewrites through.
///   . publish        — the frame is registered before the spawn sites expand, because a site sizes
///                      the spawned task's allocation from the target frame, and that is also what lets
///                      a worker spawn its own type.
///   . expand         — expansion mutates bodies, so the plan is rebuilt over the new AIR and
///                      `FrameSignature` proves the rebuild still asks for the published layout
///                      instead of trusting that it does.
///   . prologue       — the shared material is laid down after the expansion (it must describe the
///                      final bodies) and before any body is emitted, because the bodies use it; the
///                      argument definitions and the frame access come first for that reason.
///   . emission       — the walk lays down every plan body, then the two terminal tails: a body that
///                      runs off its end falls through into the tail that follows it.
///   . verification   — the finished body is checked before it is committed, and the cleanup contract
///                      reads what emission recorded.
fn emitPlan(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // Snapshots the instruction slice, so the first instruction append invalidates it. Growth starts
    // at `lowerTries`; from there on this binding is only good for reads that go through the live
    // `extra` pointer (`getMainBody`), and every instruction read takes a fresh `airViewOf(sema)`.
    const view = airViewOf(sema);
    // The body length before this pass appends anything: an AIR index at or past it names
    // material this pass built, which is what tells a missed redirect from a late one.
    const entry_air_len = sema.air_instructions.len;
    log.debug("plan: func={d} air_len={d}", .{ @intFromEnum(func_index), entry_air_len });

    // ---- Plan layer (read-only) ----
    // A spawn site is still a z instruction here (a zfn body expands its sites after this
    // layout), but its first drive is an ordinary `.call`: no walk has to skip anything, so the
    // layout matches the body the emitter lays down once the sites are expanded.
    var session: PlanSession = undefined;
    try PlanSession.init(&session, pt, sema, func_index);
    defer session.deinit();
    if ((try buildPlan(&session, null)).failureOrNull()) |failure| return .{ .failure = failure };

    // ---- Scope gate (no appends before this point) ----
    const drive_status_ty = publishedDriveStatusType(zcu) orelse
        return .{ .failure = decodeAirFailure("plan-drive-status-missing") };
    const user_ret = zcu.zUserRetTypeOf(func_index);
    var result_ty = Type.fromInterned(user_ret orelse
        return .{ .failure = decodeAirFailure("no-ret-ty") });
    // z-dialect: an inferred error set resolves at body end (this body is fully analyzed by
    // pass time); size the concrete union, and fail loudly while it is still open.
    if (try resolveIesUnion(pt, result_ty)) |resolved| {
        result_ty = resolved;
    } else {
        return .{ .failure = decodeAirFailure("plan-ies-unresolved") };
    }
    // A result with no runtime bits has no location to hand a child: this body builds no result
    // material, and it passes a typed null on (`emitChildCall`) while its own `ret` stores nothing
    // (`emitRet`). `void` is the common case, but every zero-width type takes the same path.
    const result_has_bits = result_ty.hasRuntimeBits(zcu);
    // The prologue re-emits the parameter loads and the return pointer, and the walker
    // rewrites every argument use; the body walk skips `.arg` and the value-carrying debug
    // records, so what remains is a plan over blocks and branches.
    var main_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer main_owned.deinit(gpa);
    try main_owned.appendSlice(gpa, view.getMainBody());
    const main = main_owned.items;
    if (main.len == 0) {
        return .{ .failure = decodeAirFailure("empty-main") };
    }
    var params = switch (try splitBodyParams(sema, main, gpa)) {
        .ok => |params| params,
        .failure => |failure| return .{ .failure = failure },
    };
    defer params.deinit(gpa);
    // The frame's parameter section is built from this `.arg` sequence and every site addresses it by
    // slot position, so the sequence has to be the declared runtime parameter list with the
    // single-valued parameters removed -- the rule `paramNeedsSlot` states. Read-only, and before the
    // first growth below, so a drift fails before anything is appended or published.
    try assertParamSlotSequence(pt, sema, func_index, params.user_param_insts.items);
    // `@task()` reads the body's own task pointer, which the zfn ABI already passes as a hidden
    // parameter: rewrite the z instruction into the bitcast that names it, the same rewrite the leaf makes,
    // so the walk lays it down as an ordinary value and the cross-suspend analysis sees a value
    // rather than a z instruction.
    try lowerZTaskInst(sema, &session.body_tree, params.task, gpa);
    // The tables are built before the frame (it sizes what they ask for) and keep filling while the
    // frame fills the slot maps; the prologue then rewrites the call arguments in place.
    var tables = switch (try buildPlanTables(&session)) {
        .ok => |tables| tables,
        .failure => |failure| return .{ .failure = failure },
    };
    defer tables.deinit(gpa);

    // ---- Cross-suspend analysis ----
    // The try lowering below is the pass's first AIR growth, and it has to sit here rather than in
    // the frame block: the recording orders a lowered try through the two stand-ins that stand in
    // its place, so they have to be in the AIR before the recording begins. From that append on,
    // nothing reads the body through the view captured at the top; those reads go by index.
    // A value the spill analysis keeps in a register must not be read across a suspend point: the
    // resume edge enters at a continuation label that no pre-suspend definition dominates. Deriving
    // the plan from the emission order makes the criterion data flow rather than shape, so a scalar
    // and an aggregate take the same path. Runs before the frame, because the slots it asks for are
    // part of the layout.
    // The read-only half ends here, and that is pinned rather than stated: an instruction appended
    // above this line would invalidate the body list copied at the top, the capture-time `view` and
    // every table built over Sema-era indices, and the damage would surface as a dangling slice
    // rather than as a wrong answer. The try stand-ins are the first growth on purpose.
    if (sema.air_instructions.len != entry_air_len) {
        abortCompilation("plan layer appended instructions before the first growth: entry={d} now={d}", .{
            entry_air_len, sema.air_instructions.len,
        });
    }
    if ((try lowerTries(&session)).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try buildEmissionOrder(&session)).failureOrNull()) |failure| return .{ .failure = failure };
    // The call-result delivery policy asks who reads each result, and the emission order's users
    // index is that answer; the layout below asks for the slots it requests, so it runs here.
    if ((try tables.collectCallResults(pt, sema, &session.emission_order, result_ty)).failureOrNull()) |failure| return .{ .failure = failure };
    // A `loop_switch_br` is the switch a `continue :label <operand>` returns to: each non-zero-width
    // operand gets an entry-zone alloca that the head stores and loads and every dispatch stores back
    // (the slot only has to survive the back edge inside one drive). The containers come from every
    // body the body tree tabled -- a cleanup holds one too -- collected before any append below.
    var loop_switch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer loop_switch_insts.deinit(gpa);
    try collectTaggedMembers(sema, &session.body_tree, .loop_switch_br, &loop_switch_insts, gpa);

    // ---- Mutation point ----
    const base_refs = try BaseRefs.derive(pt, drive_status_ty, session.plan.pc_ty);
    // The emitter's own appends start here, not the first mutation of the AIR: the try stand-ins
    // above already grew it, and `@task` was rewritten in place before that. What this half reads it
    // reads by index -- the copied body list and fresh views -- and the writer's appends below are
    // only visible through the latter. An instruction the pass built -- a slot pointer, a stack slot for
    // a call result -- is laid down by appearing in one of the body lists below.
    var writer = AirWriter{ .sema = sema };
    var emitted_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer emitted_body.deinit(gpa);
    const child = childSlotSummary(pt, &tables.call_site_of);
    var layout = try SlotLayout.init(pt, sema, .{
        .session = &session,
        .tables = &tables,
        .user_params = params.user_param_insts.items,
        .loop_switches = loop_switch_insts,
        .child = child,
        .writer = &writer,
        .emitted_body = &emitted_body,
    });
    defer layout.deinit(gpa);
    const frame = &layout.frame;
    const frame_ty = layout.frame_ty;
    // The counts below slice the slot list by the recorded group boundaries and every frame
    // access is derived from them, so the boundaries are checked against the list before either
    // reads them.
    frame.assertLayout();
    try reportFrameBytes(pt, frame, frame_ty);
    // The frame is final here. Publishing it before the rest of the body is emitted is what makes a
    // spawn cycle lowerable: a site sizes the spawned task's allocation from the target frame and types
    // its prologue from it, so a worker spawning its own type reads the frame of the body it is
    // inside, and a mutual pair reads the partner's layout, which that partner published before it
    // expanded anything. A body that fails after this point drops the entry again
    // (`dropFrameKeys`).
    //
    // One key, one layout: the instance. A generic template's instances size their frames from their
    // own parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a template-level key could only
    // hold the last instance that published and would be wrong for every other one.
    // `zfn_user_ret_types` and `zfn_task_types` keep their template key because their answer does
    // not vary by instance; the frame table never registers one.
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        try zcu.zfn_frame_types.put(gpa, func_index, frame_ty.toIntern());
    }
    // Spawn sites expand here: after the layout whose frame they size, and before the emitter lays
    // the body down. They append instructions and splice them into bodies, so the plan-layer tables
    // above describe the pre-expansion body and are rebuilt when anything was expanded. The frame is
    // not rebuilt -- a caller already sized a task from the frame published above, so the body
    // running inside it has to carry the same slots, and the check below proves the rebuild asks
    // for exactly that layout instead of assuming it.
    var spawn_site_count: u32 = 0;
    for (sema.air_instructions.items(.tag)) |tag| {
        if (tag == .z_spawn) spawn_site_count += 1;
    }
    if (spawn_site_count != 0) {
        var signature = try FrameSignature.capture(
            gpa,
            @intCast(sema.air_instructions.len),
            &session.plan,
            &session.spill,
        );
        defer signature.deinit(gpa);
        if ((try expandSpawn(pt, sema)).failureOrNull()) |failure| return .{ .failure = failure };
        if (sema.air_instructions.len != signature.inst_count) {
            var carried_tries = session.plan.lowered_try_of;
            defer carried_tries.deinit(gpa);
            session.plan.lowered_try_of = .empty;
            session.reset();
            if ((try buildPlan(&session, &carried_tries)).failureOrNull()) |failure| return .{ .failure = failure };
            if ((try buildEmissionOrder(&session)).failureOrNull()) |failure| return .{ .failure = failure };
            try signature.assertMatches(pt, &session.plan, &session.spill, &session.emission_order, &session.graph, &layout);
        }
    }
    const frame_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, frame_ty)).toIntern());
    const child_slot = if (frame.has_child) frame.childSlot() else 0;
    // User `.arg` instructions stay in the emitted body even though the lowered ABI has no LLVM
    // parameter for them: the backend's `airArg` advances its parameter ordinal per AIR `.arg` and
    // answers `undef` for the leading user ones. Dropping them would shift the hidden triple onto
    // the user positions. Their reads are redirected below; the emitted `undef` has no consumer.
    for (main) |inst| {
        if (tagOf(sema, inst) == .arg) try emitted_body.append(gpa, inst);
    }
    const frame_access = try emitFrameAccess(
        &writer,
        frame_ptr_ty_ref,
        params.frame.toRef(),
        base_refs.pc_ptr_ty_ref,
    );
    const frame_ptr_inst = frame_access.frame_ptr_inst;
    try emitted_body.appendSlice(gpa, &.{ frame_ptr_inst, frame_access.pc_ptr_inst });
    // The result pointer is the shared delivery location; a body whose result has no runtime bits
    // has none, so it emits no material and its call sites hand the callee a null.
    const result_ptr: ?ResultPointer = if (!result_has_bits) null else try emitResultPointer(
        pt,
        &writer,
        base_refs.anyopaque_ptr_ty_ref,
        params.result.toRef(),
        result_ty,
    );
    if (result_ptr) |ptr| try emitted_body.appendSlice(gpa, &ptr.insts);
    var loads_by_user: LoadsByUser = .empty;
    defer {
        var load_it = loads_by_user.valueIterator();
        while (load_it.next()) |loads| loads.deinit(gpa);
        loads_by_user.deinit(gpa);
    }
    var store_by_def: StoreByDef = .empty;
    defer store_by_def.deinit(gpa);
    var prologue = BodyPrologue{
        .pt = pt,
        .sema = sema,
        .gpa = gpa,
        .writer = &writer,
        .emitted_body = &emitted_body,
        .tables = &tables,
        .layout = &layout,
        .spill = &session.spill,
        .emission_order = &session.emission_order,
        .graph = &session.graph,
        .params = params,
        .frame_ptr_inst = frame_ptr_inst,
        .result_ptr = result_ptr,
        .loads_by_user = &loads_by_user,
        .store_by_def = &store_by_def,
    };
    if ((try prologue.rewriteStorage()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.emitSpills()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeContainerReads()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeCallResultReads()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeYieldReads(params.task)).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeZeroWidthReads()).failureOrNull()) |failure| return .{ .failure = failure };
    // Entry dispatch: the pc is a dense index, so the table is the entry label plus every
    // continuation, in suspend-point order, and case k jumps to the k'th entry of that table. checkPlan
    // proved every site carries a continuation label, so the unwrap below cannot trap.
    var dispatch_labels: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_labels.deinit(gpa);
    try dispatch_labels.append(gpa, 0);
    for (session.plan.suspend_points.items) |suspend_point| try dispatch_labels.append(gpa, session.plan.cont_label.get(suspend_point).?);
    const entry = try emitEntryDispatch(
        &writer,
        frame_access.pc_ptr_inst.toRef(),
        base_refs.pc_ty,
        dispatch_labels.items,
    );
    try emitted_body.appendSlice(gpa, &.{ entry.pc_load_inst, entry.dispatch_inst });
    try emitted_body.append(gpa, try writer.appendZLabel(0));
    // Recursive emission: the prologue has laid down the shared material, and the walk lays
    // down the bodies from the plan. Every step runs under the caller's snapshot, so a failure
    // anywhere leaves the AIR as it was.
    var emitter = Emitter{
        .pt = pt,
        .sema = sema,
        .gpa = gpa,
        .writer = writer,
        .body_tree = &session.body_tree,
        .plan = &session.plan,
        .base_refs = base_refs,
        .frame_access = frame_access,
        .result_ptr = result_ptr,
        .child_slot_ty = child.ty,
        .task_arg_ref = params.task.toRef(),
        .child_slot = child_slot,
        .done_label = session.plan.label_count,
        .yield_label = session.plan.label_count + 1,
        .next_label = session.plan.label_count + 2,
        .tables = &tables,
        .layout = &layout,
        .emitted_body = emitted_body,
        .store_by_def = &store_by_def,
        .loads_by_user = &loads_by_user,
    };
    defer emitter.loop_switch_head.deinit(gpa);
    defer emitter.pending_yield_edges.deinit(gpa);
    const emitted = try emitter.emitBody(0, null);
    if (emitted.failureOrNull()) |failure| return .{ .failure = failure };
    // Yield/done exit pair: done carries the delivered result; yield hands control back to the driver.
    // It goes down before the yielded edges so a body that runs off its end falls through into the
    // done label, as the body walk documents, rather than into the first call-site edge block.
    try emitter.emitted_body.appendSlice(gpa, &.{
        try writer.appendZLabel(session.plan.label_count),
        try writer.appendRet(base_refs.done_ref),
        try writer.appendZLabel(session.plan.label_count + 1),
        try writer.appendRet(base_refs.yielded_ref),
    });
    try emitter.flushYieldEdges();
    emitted_body = emitter.emitted_body;
    // The body is complete here: check it before the pass commits, so a structural mistake
    // fails and names itself instead of reaching the backend as a broken module.
    if ((try checkEmittedBody(
        sema,
        emitted_body.items,
        frame_access.frame_ptr_inst,
        if (result_ptr) |rp| rp.insts[1] else null,
        session.plan.label_count,
        session.plan.label_count + 1,
        session.plan.missed_refs,
        gpa,
    )).failureOrNull()) |failure| return .{ .failure = failure };
    // The placement was decided before the spawn prologue and the emitter's appends existed; this
    // is the same invariant asserted again on the body the backend will see. `try` belongs to the
    // operand walk's allocation failure, not to the assertion.
    try assertLocalPlacements(
        sema,
        emitted_body.items,
        &layout,
        &session.emission_order,
        &session.graph,
        gpa,
    );
    // The ABI's hidden-parameter promises (the backend states each region's alignment and extent)
    // hold only while no access spans two regions; the rule and its two supporting facts are on the
    // check itself.
    try assertHiddenRegionsStayTyped(sema, emitted_body.items, tables.task_ty, frame_ty);
    try writer.setMainBody(emitted_body.items);
    log.debug("emit: func={d} bodies={d} suspend_points={d}", .{
        @intFromEnum(func_index), session.plan.body_label.items.len, session.plan.suspend_points.items.len,
    });
    // Cancel-cleanup wiring contract: every cleanup body this plan holds must have been spliced onto
    // its site's cancel arm. A cleanup tabled but never spliced would leave the scopes the caller
    // body had entered unrun while the task still reports `.canceled`, so this aborts rather than refusing
    // -- a refusal would read as an unsupported shape instead of the bug it is. The two sides are
    // independent: the body tree counts what the plan holds, the emitter counts what it laid down,
    // and a site whose guard was elided while a cleanup exists fails here instead of dropping it.
    var cleanup_body_count: u32 = 0;
    for (session.body_tree.bodies.items) |info| {
        if (info.body_kind == .cleanup_body) cleanup_body_count += 1;
    }
    if (emitter.cleanup_bodies_spliced != cleanup_body_count) abortCompilation(
        "cancel cleanup bodies spliced={d} tabled={d}",
        .{ emitter.cleanup_bodies_spliced, cleanup_body_count },
    );
    return .{ .ok = {} };
}
