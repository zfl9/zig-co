//! z-dialect lowering pass.
//!
//! Responsibility: Sema emits only z instructions (`z_yield`/`z_call`/`z_spawn`/`z_resume`/
//! `z_cancel`/`z_task`); frame layout and AIR rewriting are fully self-closed inside this pass,
//! finally producing AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every z instruction.

pub const lowerFnBody = @import("z_lowering/pass.zig").lowerFnBody;

// Creating a file's root type scans its namespace, and that scan is what registers the file's
// `test` declarations. An unused file-scope `const m = @import("m.zig")` is never analyzed, so
// without this block the modules under `z_lowering/` would never get their root types created and
// their inline tests would drop out of `test-unit` silently. Evaluating the imports from a test
// body creates each root type; `main.zig` carries the same shape for its own modules.
test {
    _ = @import("z_lowering/AirWriter.zig");
    _ = @import("z_lowering/BodyPrologue.zig");
    _ = @import("z_lowering/BodyTree.zig");
    _ = @import("z_lowering/CallSite.zig");
    _ = @import("z_lowering/EmissionOrder.zig");
    _ = @import("z_lowering/EmittedBody.zig");
    _ = @import("z_lowering/Emitter.zig");
    _ = @import("z_lowering/FlatPlan.zig");
    _ = @import("z_lowering/FrameLayout.zig");
    _ = @import("z_lowering/InstLoc.zig");
    _ = @import("z_lowering/LocalAddress.zig");
    _ = @import("z_lowering/PlacementCounts.zig");
    _ = @import("z_lowering/PlanSession.zig");
    _ = @import("z_lowering/PlanTables.zig");
    _ = @import("z_lowering/SlotLayout.zig");
    _ = @import("z_lowering/SpillPlan.zig");
    _ = @import("z_lowering/SuspensionGraph.zig");
    _ = @import("z_lowering/TagSets.zig");
    _ = @import("z_lowering/TaskHead.zig");
    _ = @import("z_lowering/air_checks.zig");
    _ = @import("z_lowering/air_view.zig");
    _ = @import("z_lowering/delivery.zig");
    _ = @import("z_lowering/diagnostics.zig");
    _ = @import("z_lowering/emit_plan.zig");
    _ = @import("z_lowering/failure.zig");
    _ = @import("z_lowering/operand_walk.zig");
    _ = @import("z_lowering/pass.zig");
    _ = @import("z_lowering/placement_checks.zig");
    _ = @import("z_lowering/task_drive.zig");
    _ = @import("z_lowering/task_spawn.zig");
}
