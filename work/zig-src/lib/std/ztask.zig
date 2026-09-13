//! z coroutine runtime task header type (z-pass new architecture).
//!
//! `@Task()` is synthesized by Sema instantiating this file's `Task` generic per the
//! root `ztask_meta`. See `docs/sessions/2026-09-04-z-semantics-spec.md` section 2.
//! Single shape only: only `*@Task()` (erased); no value types, no variants.
//! root frame memory trails after `@Task()` (`@spawn` total allocation =
//! `@sizeOf(@Task()) + frame_size`).

/// Template from which the compiler synthesizes `@Task()`. All params instantiated by
/// Sema from `ztask_meta` (default void/struct{}):
/// * `Meta`: user TCB type (the `ztask_meta` body; empty struct when undeclared)
/// * `ResultType`: `ztask_meta.ResultType` (root result type; spawn target return check)
/// * `ResumeArg`: `ztask_meta.ResumeArg` (`@yield` return / `@resume` argument)
/// z-pass L2a: spawn allocation helper (Sema emits the call, size passed as placeholder
/// 0, the pass backfills the total). Returns an error union (Sema emits the native try
/// owning the error road; the pass consumes only success values. Plan A: the pass must
/// never hand-make cross-type error returns (isNextRet/ret_ptr traps, see the spawn0
/// case); error lowering always belongs to Sema).
pub fn spawn_alloc(a: @import("mem.zig").Allocator, n: usize) error{OutOfMemory}![]u8 {
    return a.alloc(u8, n);
}
/// z_fn FuncTypes return exactly this (Sema navigational reference, see
/// `Sema.getZActorRetTy`).
pub const ActorRet = enum {
    /// Suspended (after storing pc, bubbles up the chain; the caller stores its own pc on
    /// read and bubbles up).
    yielded,
    /// Done (result already written to the caller slot or `state.done`; the caller reads
    /// canceling to decide continue/bubble-up).
    done,
};

pub fn Task(
    comptime Meta: type,
    comptime ResultType: type,
    comptime ResumeArg: type,
) type {
    return struct {
        meta: Meta,
        /// Hidden bit: cancel-request flag (cooperative; leaf senses via `@task().canceling`
        /// or resume_arg).
        canceling: bool,
        state: union(enum) {
            /// Running (transient, invisible to the driver side).
            running,
            /// Suspended (visible to the driver side, `@resume`-able).
            yielded,
            /// resume injects arg (transient; consumed by the waking `@yield`, then back to
            /// `.running`).
            resuming: ResumeArg,
            /// Terminal state, payload = root result (callee writes straight through the
            /// result pointer).
            done: ResultType,
            /// Terminal state (mutually exclusive with `.done`; cooperative cancel finale).
            canceled,
        },
        /// Drive entry (z-pass reserved, index 3): erased address of the root actor. `@spawn`
        /// writes it and the drive synthesis (`@resume`/`@cancel`) loads it, so the task
        /// carries its own actor identity and a driver needs no spawn chain in scope (the
        /// data pointer does not name the actor). Reserved: user stores are rejected, reads
        /// are harmless, and a hand-written task literal that misses it is a compile error.
        entry: *const fn (*anyopaque, *anyopaque, ?*anyopaque) ActorRet,
    };
}
