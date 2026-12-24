//! z-dialect lowering pass.
//!
//! Responsibility: Sema emits only z instructions (`z_yield`/`z_call`/`z_task`/
//! `z_spawn`/`z_resume`/`z_cancel`); frame layout and AIR rewriting are fully
//! self-closed inside this pass, finally producing AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every z instruction.

pub const lowerFnBody = @import("z_lowering/Pass.zig").lowerFnBody;

// Creating a file's root type scans its namespace, and that scan is what registers the file's
// `test` declarations. An unused file-scope `const m = @import("m.zig")` is never analyzed, so
// without this block the modules under `z_lowering/` would never get their root types created and
// their inline tests would drop out of `test-unit` silently. Evaluating the imports from a test
// body creates each root type; `main.zig` carries the same shape for its own modules.
test {
    _ = @import("z_lowering/AirWriter.zig");
    _ = @import("z_lowering/BlockParams.zig");
    _ = @import("z_lowering/BodyPrologue.zig");
    _ = @import("z_lowering/BodyTree.zig");
    _ = @import("z_lowering/CallSite.zig");
    _ = @import("z_lowering/CallSites.zig");
    _ = @import("z_lowering/EmissionOrder.zig");
    _ = @import("z_lowering/EmittedBody.zig");
    _ = @import("z_lowering/Emitter.zig");
    _ = @import("z_lowering/FrameSignature.zig");
    _ = @import("z_lowering/LabelTables.zig");
    _ = @import("z_lowering/FrameLayout.zig");
    _ = @import("z_lowering/InstLoc.zig");
    _ = @import("z_lowering/InstSchema.zig");
    _ = @import("z_lowering/InstView.zig");
    _ = @import("z_lowering/InstWriter.zig");
    _ = @import("z_lowering/InstTable.zig");
    _ = @import("z_lowering/LoweredTry.zig");
    _ = @import("z_lowering/PointerFlow.zig");
    _ = @import("z_lowering/PlacementAudit.zig");
    _ = @import("z_lowering/Plan.zig");
    _ = @import("z_lowering/Storage.zig");
    _ = @import("z_lowering/SlotLoads.zig");
    _ = @import("z_lowering/SpawnAllocs.zig");
    _ = @import("z_lowering/SpliceTables.zig");
    _ = @import("z_lowering/SpillAnalysis.zig");
    _ = @import("z_lowering/SpillRecord.zig");
    _ = @import("z_lowering/SuspensionGraph.zig");
    _ = @import("z_lowering/TagSets.zig");
    _ = @import("z_lowering/TaskAbi.zig");
    _ = @import("z_lowering/ZFnAbi.zig");
    _ = @import("z_lowering/AirChecks.zig");
    _ = @import("z_lowering/AirView.zig");
    _ = @import("z_lowering/Diagnostics.zig");
    _ = @import("z_lowering/Session.zig");
    _ = @import("z_lowering/FlatBody.zig");
    _ = @import("z_lowering/FailureChannel.zig");
    _ = @import("z_lowering/Operands.zig");
    _ = @import("z_lowering/ParamFact.zig");
    _ = @import("z_lowering/OriginMarks.zig");
    _ = @import("z_lowering/Pass.zig");
    _ = @import("z_lowering/TaskDrive.zig");
    _ = @import("z_lowering/TaskSpawn.zig");
    _ = @import("z_lowering/ValueRequests.zig");
    _ = @import("z_lowering/TypeFacts.zig");
    _ = @import("z_lowering/UsersIndex.zig");
}
