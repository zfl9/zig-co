//! Shared lowering declarations in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Shared lowering declarations
// ==== Shared lowering declarations ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig").BodyTree;
const publishedDriveStatusType = @import("./FrameLayout.zig").publishedDriveStatusType;
pub const log = std.log.scoped(.z_lowering);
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
pub fn abortCompilation(comptime fmt: []const u8, args: anytype) noreturn {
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
pub fn alwaysAssert(ok: bool, comptime why: []const u8, args: anytype) void {
    if (!ok) abortCompilation(why, args);
}
/// Debug-only alias of `std.debug.assert`. Use it only where the check sits on a measured hot
/// path and a release build still has an always-on guard for the same invariant; compile-time
/// blocks may also use it because no runtime code is produced. It deliberately does not route
/// through `abortCompilation`: routing it there would make it always-on.
pub const debugAssert = std.debug.assert;
/// One lowering record per analyzed function: the z instruction counts the pass reads, and
/// whether the body was laid down. A body may carry none of the counted tags (every z construct sat
/// in a branch Sema pruned) and still be lowered.
pub const FnLoweringRecord = struct {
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
pub const Failure = union(enum) {
    shape: Shape,
    internal: Internal,

    /// Refusals the program can avoid: every member names a construct a source change can remove.
    pub const Shape = union(enum) {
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
        pub const SpawnLimit = union(enum) {
            /// The head's u32 `alloc_size` cannot hold the allocation length.
            frame_too_large: FrameTooLarge,
            /// The head's u16 `alloc_align` cannot hold the power-of-two alignment.
            alignment_too_large: AlignmentTooLarge,
        };

        pub const FrameTooLarge = struct {
            allocation_size: u64,
            frame_size: u64,
            max_size: u64,
        };

        pub const AlignmentTooLarge = struct {
            alignment: u64,
            max_alignment: u64,
        };
    };

    /// Failures nothing in the program can avoid: the compiler could not vouch for its own work.
    pub const Internal = union(enum) {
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
        pub const Check = union(enum) {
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
            pub const EmittedBodyViolation = enum {
                duplicate,
                label_id_duplicate,
                missed_ref,
                dominance,
                slot_align,
                exit_pair,

                /// The stable name the debug log records and the ICE note prints. Spelled out because
                /// `@tagName` gives underscores where the log contract uses hyphens.
                pub fn token(self: EmittedBodyViolation) []const u8 {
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
            pub const LoweredAirViolation = enum {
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
                pub fn token(self: LoweredAirViolation) []const u8 {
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
            pub fn detail(self: Check) []const u8 {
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
        pub const Decode = union(enum) {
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
            pub fn subject(self: Decode) []const u8 {
                return switch (self) {
                    .air => "this body",
                    .callee => "the callee of this zcall",
                    .spawn => "the spawn parts Sema emitted",
                    .drive => "the @resume or @cancel drive",
                };
            }

            pub fn detail(self: Decode) []const u8 {
                return switch (self) {
                    .air, .callee, .spawn, .drive => |origin| origin,
                };
            }
        };
    };

    /// The class name in the debug transcript.
    pub fn debugTag(self: Failure) []const u8 {
        return switch (self) {
            .shape => "shape",
            .internal => "internal",
        };
    }

    /// The origin or check name in the debug transcript.
    pub fn debugDetail(self: Failure) []const u8 {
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
pub fn FailureOr(comptime T: type) type {
    return union(enum) {
        ok: T,
        failure: Failure,

        /// The failure, or null when the step produced its value. Callers that only propagate use
        /// this to keep the success path a plain switch.
        pub fn failureOrNull(self: @This()) ?Failure {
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
pub fn decodeAirFailure(origin: []const u8) Failure {
    log.debug("failure: {s}", .{origin});
    return .{ .internal = .{ .decode = .{ .air = origin } } };
}
/// Record a failed read whose origin line also carries fields for the debug transcript. The fields
/// do not enter the Failure: the result is still a `.decode.air` with the origin. The helper owns
/// the separator, so call sites pass only the field text.
pub fn decodeAirFailureFmt(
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
pub fn decodeCalleeFailure(origin: []const u8) Failure {
    log.debug("failure: {s}", .{origin});
    return .{ .internal = .{ .decode = .{ .callee = origin } } };
}
/// Record an instruction failure: the tag travels into the failure so the diagnostic can name the
/// instruction instead of the origin.
pub fn instructionFailure(comptime origin: []const u8, tag: Air.Inst.Tag) Failure {
    log.debug("failure: {s} tag={s}", .{ origin, @tagName(tag) });
    return .{ .shape = .{ .instruction = tag } };
}
/// Record that a `@resume`/`@cancel` step could not read the parts Sema emitted for the drive. The
/// origin names the pass's own stage in the debug transcript; the note says what could not be read.
pub fn decodeDriveFailure(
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
pub fn emittedBodyFailure(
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
pub fn logLoweredAirViolation(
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
pub const z_hidden_param_count = std.zig.AstGen.z_hidden_param_count;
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
pub const max_body_nesting = 1024;
/// What kind of body a body-tree entry is: the function body, a child body owned by a container, or a
/// cancel cleanup. One enum serves the body tree, the z instruction locator and the emitter because the same
/// fact answers all three: who owns the body, which payload shape reads it back, and where an
/// inserted instruction belongs. A single-body container names its concrete kind
/// (`block_body`/`loop_body`/`inline_body`) rather than a catch-all, so a z instruction location can
/// answer its owner body without re-reading the owner tag.
pub const BodyKind = enum {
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
    pub fn containerToken(self: BodyKind) []const u8 {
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
pub const BodyKey = union(enum) {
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
pub const TaskHeadLayout = struct {
    pub const ctx: usize = 0;
    pub const entry: usize = 1;
    pub const alloc_align: usize = 2;
    pub const alloc_size: usize = 3;
    pub const state: usize = 4;
    pub const canceling: usize = 5;

    /// Head fields the spawn prologue must write. The ctx field is deliberately absent: an empty
    /// payload has an address but no bytes, so the coverage assertion takes it separately.
    pub const required_fields = [_]usize{
        entry,
        alloc_align,
        alloc_size,
        state,
        canceling,
    };

    /// Largest allocation alignment the head's u16 `alloc_align` can store. The allocation alignment
    /// is a power of two, so 32768 (`1 << 15`) is the last value that fits; 65536 would need 17 bits.
    /// `SpawnSite` refuses a larger one at the @spawn point instead of narrowing with `@intCast`.
    pub const max_alloc_align: u64 = 1 << 15;
};
/// Declaration-order indices of the two return values of `DriveStatus`. The declaration order is
/// part of the contract: `publishedDriveStatusType` proves the two by name when it resolves the type
/// from std.ztask, so a reorder fails compilation instead of silently swapping the returns.
pub const DriveStatusIndex = struct {
    pub const yielded: u32 = 0;
    pub const done: u32 = 1;
};
/// Declaration-order indices of the Task state union's variants. `TaskHead.resolve` proves the five
/// by name against their declaration, so a reorder fails at the head rather than resuming in the
/// wrong state.
pub const TaskStateIndex = struct {
    pub const spawning: u32 = 0;
    pub const yielded: u32 = 1;
    pub const resuming: u32 = 2;
    pub const done: u32 = 3;
    pub const canceled: u32 = 4;
};
/// Declaration index of a named struct field, found by scanning the declaration: the field name
/// list is indexed in declaration order, which is exactly what `struct_field_ptr` carries. The
/// scan neither interns a name nor builds the name map - lowering stays a reader. The index is a
/// `usize` because that is the type the field tables are indexed with; the narrower AIR word is
/// cast where it is written (`appendFieldPtr`).
pub fn structFieldIndexByName(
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
pub fn variantIndexByName(tag_type: InternPool.LoadedEnumType, ip: *const InternPool, name: []const u8) ?u32 {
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
pub const TaskHead = struct {
    state_union_ty: Type,
    state_tag_ty: Type,
    /// The `.done` payload type: the zfn's user return type (UserRet).
    result_ty: Type,
    entry_ty: Type,

    /// Resolve one reserved field by name and prove it sits at the index the emitter encodes.
    pub fn fieldIndex(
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

    pub fn resolve(pt: Zcu.PerThread, task_ty: Type) Zcu.SemaError!TaskHead {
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
