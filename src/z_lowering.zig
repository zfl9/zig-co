//! z-dialect lowering pass.
//!
//! Responsibility: Sema emits only z instructions (`z_yield`/`z_call`/`z_spawn`/`z_resume`/
//! `z_cancel`/`z_task`); frame layout and AIR rewriting are fully self-closed inside this pass,
//! finally producing AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every z instruction.

const imported_common = @import("z_lowering/common.zig");
const imported_air_view = @import("z_lowering/air_view.zig");
const imported_framelayout = @import("z_lowering/FrameLayout.zig");
const imported_pass = @import("z_lowering/pass.zig");
const imported_diagnostics = @import("z_lowering/diagnostics.zig");
const imported_callsite = @import("z_lowering/CallSite.zig");
const imported_operand_walk = @import("z_lowering/operand_walk.zig");
const imported_air_checks = @import("z_lowering/air_checks.zig");
const imported_bodytree = @import("z_lowering/BodyTree.zig");
const imported_task_drive = @import("z_lowering/task_drive.zig");
const imported_instloc = @import("z_lowering/InstLoc.zig");
const imported_task_spawn = @import("z_lowering/task_spawn.zig");
const imported_airwriter = @import("z_lowering/AirWriter.zig");
const imported_plans = @import("z_lowering/plans.zig");
const imported_suspensiongraph = @import("z_lowering/SuspensionGraph.zig");
const imported_localaddress = @import("z_lowering/LocalAddress.zig");
const imported_placement_checks = @import("z_lowering/placement_checks.zig");
const imported_plan_build = @import("z_lowering/plan_build.zig");
const imported_emitter = @import("z_lowering/Emitter.zig");
const imported_emittedbody = @import("z_lowering/EmittedBody.zig");
const imported_plansession = @import("z_lowering/PlanSession.zig");
const imported_plantables = @import("z_lowering/PlanTables.zig");
const imported_slotlayout = @import("z_lowering/SlotLayout.zig");
const imported_placementcounts = @import("z_lowering/PlacementCounts.zig");
const imported_bodyprologue = @import("z_lowering/BodyPrologue.zig");
const imported_emit_plan = @import("z_lowering/emit_plan.zig");

pub const lowerFnBody = @import("z_lowering/pass.zig").lowerFnBody;
