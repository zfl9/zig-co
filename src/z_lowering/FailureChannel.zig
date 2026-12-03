//! Failure channel in the lowering pass.
//!
//! Owns the failure vocabulary (`Failure`, `Error`), the body's first-failure ledger
//! (`FailureSink`), the always-on assertion primitives, and the origin helpers that write one
//! debug record and return the classified reason from the same place.
//!
//! It does not word the user diagnostic (`Diagnostics`), roll back AIR (`AirChecks`), or decide a
//! spawn refusal (`TaskSpawn`). Those modules consume the vocabulary here; the leaf owns only what
//! every layer needs to report and transport a failure.

const std = @import("std");
const Air = @import("../Air.zig");
const Zcu = @import("../Zcu.zig");

pub const log = std.log.scoped(.z_lowering);

// Memory layout pin: AIR extra stores u32 words, and the pass reinterprets those words as
// Inst.Index/Inst.Ref slices at its cast sites. Both enums are u32-tagged (4 bytes, align 4)
// by construction; pin that assumption at compile time in the leaf every reader imports so a
// future tag-type change fails loudly here instead of silently corrupting extra traffic. The
// array sizes pin the two-element payload shapes as well; equal element size alone would not.
comptime {
    debugAssert(@sizeOf(Air.Inst.Index) == 4);
    debugAssert(@sizeOf(Air.Inst.Ref) == 4);
    debugAssert(@alignOf(Air.Inst.Index) == @alignOf(u32));
    debugAssert(@alignOf(Air.Inst.Ref) == @alignOf(u32));
    debugAssert(@sizeOf([2]Air.Inst.Index) == @sizeOf([2]u32));
    debugAssert(@sizeOf([2]Air.Inst.Ref) == @sizeOf([2]u32));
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
/// so a no-argument call site spells the empty tuple: `alwaysAssert(ok, "...", .{})`, the same
/// signature `abortCompilation` already has.
///
/// Naming: `abortCompilation`, `alwaysAssert` and `requirePresent` are the exported assertion
/// primitives, and higher-level helpers may keep the `assert*` prefix (`assertBodyShape`,
/// `assertMatches`). `debugAssert` is the file-local alias described below, not part of that export
/// surface until a pass module has a real caller. `assert*` says "this must hold or the compiler is
/// broken"; `check*` says "decide, and the caller answers with a failure on a no".
pub fn alwaysAssert(ok: bool, comptime why: []const u8, args: anytype) void {
    if (!ok) abortCompilation(why, args);
}

/// Always-on unwrap of an optional whose absence is a compiler bug: the value-position form of
/// `alwaysAssert`. The pass bans `unreachable` (undefined behaviour in a Release-built compiler),
/// and `x.?` is exactly `x orelse unreachable`, so every "this lookup cannot miss" site spells the
/// miss here instead: the caller passes the fact that would have made the value present, and the
/// crash names it. `check*` sites whose miss is a program shape keep returning `null` and letting
/// the caller refuse -- this helper is for the other half, where the shape is already proved and a
/// miss means two of the pass's own tables disagree.
pub fn requirePresent(optional: anytype, comptime why: []const u8, args: anytype) @typeInfo(@TypeOf(optional)).optional.child {
    comptime switch (@typeInfo(@TypeOf(optional))) {
        .optional => {},
        else => @compileError("requirePresent expects an optional, found " ++ @typeName(@TypeOf(optional))),
    };
    return optional orelse abortCompilation(why, args);
}

/// Debug-only alias of `std.debug.assert`. Use it only where the check sits on a measured hot
/// path and a release build still has an always-on guard for the same invariant; compile-time
/// blocks may also use it because no runtime code is produced. It deliberately does not route
/// through `abortCompilation`: routing it there would make it always-on. It stays file-local while
/// no pass module calls it: `pub-visibility` rejects an export without an external caller, so the
/// alias becomes a public primitive together with the first real call site.
const debugAssert = std.debug.assert;

/// Why the pass gave up on a body. The top-level split is **who can fix it**: a shape failure names
/// something the program can change, while an internal failure says the compiler could not account
/// for its own work. The stages (`decode`, `check`) stay inside the payloads: they are observation
/// points, not additional result classes.
///
/// `reportFailure` owns the wording, and both reports switch exhaustively over their union,
/// so a member that cannot be worded cannot be added. A shape names the construct the user wrote
/// (`this @spawn`, `this function`, `this zfn` for the zfn-only nesting cap); an
/// internal failure opens with the compiler-failed wording and keeps its step name in a note,
/// because that token is the only stable name the refusal has. An unlowered z instruction in a
/// ordinary function is reported from `unlowered_tag`, not part of the terminal first failure, so it
/// cannot be mistaken for a failure the pass chose.
pub const Failure = union(enum) {
    shape: Shape,
    internal: Internal,

    /// Refusals the program can avoid: every member names a construct a source change can remove.
    pub const Shape = union(enum) {
        /// The body-tree walk stopped at the control-flow nesting cap.
        nesting_limit,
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
    pub const Internal = union(enum) {
        /// One check of the artifact the pass produced, with the verdict it reached.
        check: Check,
        /// A read of the body the pass was handed did not hold: a step of the front end's layout, of
        /// a container body, of the plan the pass derived from it, of a spill candidate, or of the
        /// callee a `zcall` names could not be found or did not have the shape the reader was
        /// promised.
        decode: Decode,
        /// An ordinary function kept a z instruction after its expansion pass. Not a check and not a
        /// decode: the unlowered instruction itself is the evidence, and `reportFailure`
        /// turns the tag into the diagnostic.
        unlowered_z_inst: Air.Inst.Tag,

        /// One check of the pass's own output. Each member names the artifact it checked and carries
        /// the verdict as a closed token, so the ICE note prints which invariant broke instead of
        /// listing the possibilities.
        pub const Check = union(enum) {
            /// A check of the body while the emitter builds it: the operand walk's users index and the
            /// prologue's use rewrite can refuse there, and so can the commit gate
            /// (`check`/`checkSlotAlign`), which runs once on the flat body the emitter
            /// produced, immediately before that body becomes the AIR main block.
            emitted_body: EmittedBodyViolation,
            /// One invariant of the whole lowered AIR (`check`/`checkEmitOrder`): the tables
            /// the pass left behind, after the emitted body was installed as the main block.
            lowered_air: LoweredAirViolation,
            /// The plan audit could not account for the body. Its verdict is already an actionable
            /// sentence, so it travels as text rather than as a token.
            plan_audit: []const u8,
            /// A body-tree check of the pass's own tables. The body tree owns the verdict; its
            /// token travels here so the fault channel stays independent of that module.
            body_tree_audit: []const u8,
            /// The operand walk could not model an instruction's payload. Every `Air.Inst.Tag` has
            /// a schema form, so no program shape reaches this: it is the walk's own coverage
            /// check failing, and the tag names the instruction whose payload no arm read.
            operand_walk: Air.Inst.Tag,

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
            /// `check`/`checkEmitOrder`: the body the front end laid out and the tables the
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
                /// marks this family, alongside the `emit-verify-*` and `body-tree-*` families, while
                /// the rest is the invariant's own name, so a reader greps one string in the
                /// `self-check:` line, the ICE note and `failure_detail=` and finds all three.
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
                    .body_tree_audit => |token| token,
                    .operand_walk => |tag| @tagName(tag),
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

/// The pass's internal error set: `Zcu.SemaError` plus the tag a refusal travels on.
/// `OutOfMemory` and `AnalysisFail` keep their upstream meaning and carry no reason of their own;
/// `ZLoweringFail` says a step refused and recorded which `Failure` in the `FailureSink`. The tag is
/// absent from `Zcu.SemaError` on purpose: a refusal that escapes a public entry is a compile error
/// rather than a diagnostic the front end cannot word, and `FailureSink.absorb` is the one place
/// that converts it back.
pub const Error = Zcu.SemaError || error{ZLoweringFail};

/// Where a refusal's reason travels. A step hands back `error.ZLoweringFail` and keeps the reason
/// beside the error, the way Sema returns `error.AnalysisFail` after recording the message in
/// `zcu.failed_analysis`: the tag is control flow, the sink is the payload. That split is what keeps
/// `errdefer` working on every refusal path -- a `.failure` value return would be a successful
/// return and skip it.
///
/// `first` holds the body's first recorded failure and only ever fills from empty: the body boundary
/// reports one failure (`Diagnostics.reportFailure`), and the expansion loops keep walking after a
/// site refuses, so the earliest refusal must win however many steps run afterwards.
///
/// The sink belongs to the body boundary. Per-body objects (`PlanSession`, `BodyPrologue`,
/// `Emitter`, `EmittedBody`) hold a `*FailureSink` to it rather than a sink of their own, so one
/// body has one ledger however many objects record into it. Inside the sink no field repeats the type (`first`, not
/// `first_failure`); outside it, where no owner says which failure is meant, the name stays
/// `first_failure`.
pub const FailureSink = struct {
    first: ?Failure = null,

    /// Record `failure` and yield the tag that returns it through the error union. The parameter is
    /// not optional: a refusal without a reason cannot be spelled, so no site can write its origin
    /// in the debug log and forget the payload. The result is an error *set* value, which is what
    /// lets a call site write `return sink.refuse(failure)` and keep the reason and the tag on one
    /// line.
    pub fn refuse(self: *FailureSink, failure: Failure) Error {
        if (self.first == null) self.first = failure;
        return error.ZLoweringFail;
    }

    /// End one step's error at the boundary: `error.ZLoweringFail` stops here, because its reason is
    /// already in `first`, while `OutOfMemory` and `AnalysisFail` keep travelling. `refuse` is the
    /// only site that starts a refusal; the expansion loops and the body pipeline only re-raise a
    /// tag they caught, so a missing reason means the tag came back through a path that never
    /// recorded one. The assertion is always on, because the report below would otherwise reach the
    /// user with nothing to print.
    pub fn absorb(self: *FailureSink, err: Error) Zcu.SemaError!void {
        switch (err) {
            error.ZLoweringFail => alwaysAssert(self.first != null, "error.ZLoweringFail without a recorded failure", .{}),
            error.OutOfMemory => return error.OutOfMemory,
            error.AnalysisFail => return error.AnalysisFail,
        }
    }
};

/// Record that a step could not read the body it was handed. Every `failure:` line in this file is
/// written by one of the failure helpers (`decodeAirFailure`, `decodeAirFailureFmt`,
/// `decodeCalleeFailure`, `operandWalkFailure`, `decodeDriveFailure`, `emittedBodyFailure`): the log
/// keeps the origin for the debug transcript, the failure carries it as debug detail while `Failure`
/// chooses the wording, and one writer per channel keeps the two from drifting apart
/// (`check-failure-origins.py` checks that shape).
pub fn decodeAirFailure(comptime origin: []const u8) Failure {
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
pub fn decodeCalleeFailure(comptime origin: []const u8) Failure {
    log.debug("failure: {s}", .{origin});
    return .{ .internal = .{ .decode = .{ .callee = origin } } };
}

/// Record that the operand walk could not model an instruction: the tag travels into the failure so
/// the note can name the instruction instead of the origin. Every tag has a schema form, so this is
/// the walk's coverage check failing -- `internal.check`, not a shape a program could avoid.
pub fn operandWalkFailure(comptime origin: []const u8, tag: Air.Inst.Tag) Failure {
    log.debug("failure: {s} tag={s}", .{ origin, @tagName(tag) });
    return .{ .internal = .{ .check = .{ .operand_walk = tag } } };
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

// The value-position primitive: a present optional answers its payload; the absent side aborts,
// which a test cannot provoke (and should not), so the success path is what a unit test pins.
test "requirePresent answers the payload it was handed" {
    try std.testing.expectEqual(@as(u32, 7), requirePresent(@as(?u32, 7), "test: unexpected miss", .{}));
    const local: u8 = 3;
    const pointer: ?*const u8 = &local;
    try std.testing.expectEqual(@as(*const u8, &local), requirePresent(pointer, "test: unexpected miss", .{}));
}

// The failure model has two top-level classes; the payloads below them choose wording and debug
// labels, not another result class. Pin the class of every member so moving one across the split is
// a test change, not a silent reclassification. `Shape` is exhaustive over the constructs a source
// change can remove, and `Internal` over what the compiler owes for its own work: a check it reached
// (`check`), a read that did not hold (`decode`), and the unlowered evidence (`unlowered_z_inst`).
test "the failure model keeps shapes and internal failures on their own side" {
    const shapes = [_]Failure{
        .{ .shape = .nesting_limit },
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
        .{ .internal = .{ .check = .{ .body_tree_audit = "body-tree-yield-table" } } },
        .{ .internal = .{ .check = .{ .operand_walk = .wasm_memory_size } } },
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
    // The eight refusals of `check`/`checkEmitOrder`.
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

// The sink is the only stateful contract here. Expansion loops refuse at several sites and keep
// walking, so a later refusal must not replace the one the boundary reports, and `absorb` must stop
// only the tag whose reason the sink already holds.
test "failure sink keeps the first failure and absorbs only the lowering tag" {
    var sink: FailureSink = .{};
    const first: Failure = .{ .internal = .{ .decode = .{ .air = "first-origin" } } };
    const later: Failure = .{ .shape = .nesting_limit };

    const first_refusal: Error!void = sink.refuse(first);
    const later_refusal: Error!void = sink.refuse(later);
    try std.testing.expectError(error.ZLoweringFail, first_refusal);
    try std.testing.expectError(error.ZLoweringFail, later_refusal);

    try std.testing.expect(sink.first != null);
    const kept = sink.first.?;
    try std.testing.expectEqualStrings("internal", kept.debugTag());
    try std.testing.expectEqualStrings("first-origin", kept.debugDetail());

    try sink.absorb(error.ZLoweringFail);
    try std.testing.expectEqualStrings("first-origin", sink.first.?.debugDetail());

    try std.testing.expectError(error.OutOfMemory, sink.absorb(error.OutOfMemory));
    try std.testing.expectError(error.AnalysisFail, sink.absorb(error.AnalysisFail));
}
