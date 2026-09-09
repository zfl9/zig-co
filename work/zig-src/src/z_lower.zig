//! z-pass lowering pass.
//!
//! 职责：Sema 只发标记（z_call/z_spawn/z_yield/z_resume/z_cancel/z_task），
//! frame layout 与 AIR 改写完全由本 pass 自我闭环，最终产出 codegen 可直接消费的 AIR。
//!
//! 挂载点：`PerThread.analyzeFnBodyInner` 尾（sema 存活、AIR 已定稿、Liveness 未起）。
//! 时序契约：pass 跑在 Liveness/Legalize/各后端之前，必须无条件展开全部标记。
const std = @import("std");
const Air = @import("Air.zig");
const InternPool = @import("InternPool.zig");
const Sema = @import("Sema.zig");
const Type = @import("Type.zig");
const Zcu = @import("Zcu.zig");

const assert = std.debug.assert;
const log = std.log.scoped(.z_lower);

/// 每个已分析函数一份的 lowering 记录（骨架：标记普查；布局字段随 leaf 切片加入）。
pub const FnRecord = struct {
    is_z_fn: bool,
    n_z_call: u32 = 0,
    n_z_spawn: u32 = 0,
    n_z_yield: u32 = 0,
    n_z_resume: u32 = 0,
    n_z_cancel: u32 = 0,
    n_z_task: u32 = 0,
    /// L1a 已改写（leaf dispatch 落地；codegen 不应再见到标记）。
    lowered_leaf: bool = false,
    /// L2d 已改写（纯转发 compositor 双 block 落地）。
    lowered_comp: bool = false,
};

/// z-pass 隐藏参数个数（task/frame/result；AstGen.zig／Sema.zig 同名常量同步，禁魔术值）。
/// 无类型（comptime_int）：u32/usize 上下文通吃，免 @as/@intCast
///（定死 :usize 只会把转换搬到 u32 站点，还得用更重的 @intCast）。
const z_hidden_param_count = 3;

/// z-pass 版式常量：Task = lib/std/ztask.zig Task{ meta:0, canceling:1, state:2 }，
/// frame tuple = { pc:0, params.., spills.. }（params/spill 槽恒 1+idx 派生，不另设常量）。
/// 改 Task 字段序或 frame 布局时必须同步改。
const z_task_field_canceling: u32 = 1;
const z_task_field_state: u32 = 2;
const z_frame_field_pc: u32 = 0;

/// ActorRet = enum{ yielded:0, done:1 }（Sema z_actor_ret_ty 合成）；
/// State union = { running:0, yielded:1, resuming:2, done:3, canceled:4 }（Task.state）。
/// enumValueFieldIndex 按序取 tag 值，改枚举序时必须同步改。
const z_actor_yielded: u32 = 0;
const z_actor_done: u32 = 1;
const z_state_running: u32 = 0;
const z_state_yielded: u32 = 1;
const z_state_resuming: u32 = 2;
const z_state_done: u32 = 3;
const z_state_canceled: u32 = 4;

/// analyzeFnBodyInner 尾调用：普查标记并登记；直连 leaf 首刀改写。
pub fn lowerFnBody(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const func = zcu.funcInfo(func_index);
    const is_z_fn = Type.fromInterned(func.ty).isZFn(zcu);

    var rec: FnRecord = .{ .is_z_fn = is_z_fn };
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .@"z_call" => rec.n_z_call += 1,
            .z_spawn => rec.n_z_spawn += 1,
            .z_yield => rec.n_z_yield += 1,
            .z_resume => rec.n_z_resume += 1,
            .z_cancel => rec.n_z_cancel += 1,
            .z_task => rec.n_z_task += 1,
            else => {},
        }
        // z_yield/z_task 只可能出现在 z_fn 体内（AstGen 门禁；z_fn 禁 inline，
        // 内联搬运带不过来；comptime 块禁标记）。违反 = Sema 侧 bug。
        assert(tag != .z_yield or is_z_fn);
        assert(tag != .z_task or is_z_fn);
    }

    log.debug("func {} is_z_fn={} markers call={} spawn={} yield={} resume={} cancel={} task={}", .{
        func_index,     is_z_fn,
        rec.n_z_call,   rec.n_z_spawn,
        rec.n_z_yield,  rec.n_z_resume,
        rec.n_z_cancel, rec.n_z_task,
    });

    // L1a 首刀＋增量 2/3：纯 leaf（有 yield、无 driver 标记；z_task 由 pass 原位展开）
    // → frame+dispatch 改写。不合形状一律跳过（标记残留 → codegen 报 TODO，基线行为不变）。
    if (is_z_fn and rec.n_z_yield > 0 and rec.n_z_spawn == 0 and rec.n_z_call == 0 and
        rec.n_z_resume == 0 and rec.n_z_cancel == 0)
    {
        // P2：快照＋断言＋回滚（非成功即恢复 lowering 前状态，marker 残留→TODO；
        // 孤儿变异永不外泄——改写前置门原则的制度兜底）。
        var snap = try ZSnap.capture(sema);
        defer snap.release(sema);
        const ok_leaf = try lowerLeaf(pt, func_index, sema);
        if (ok_leaf and try zAssertLowered(sema)) {
            rec.lowered_leaf = true;
        } else {
            if (ok_leaf) log.debug("zassert leaf rollback func={}", .{@intFromEnum(func_index)});
            snap.restore(sema);
            zDropFrameKeys(pt, func_index);
        }
    }

    // L2d-minimal：纯转发 compositor（z_call 有、yield/spawn/resume/cancel 无）
    // → 双 block 展开（callee 未登记/形状不合即跳过，marker 残留保基线）。
    if (is_z_fn and rec.n_z_call > 0 and rec.n_z_yield == 0 and rec.n_z_spawn == 0 and
        rec.n_z_resume == 0 and rec.n_z_cancel == 0)
    {
        var snap_c = try ZSnap.capture(sema);
        defer snap_c.release(sema);
        const ok_comp = try lowerCompositor(pt, func_index, sema);
        if (ok_comp and try zAssertLowered(sema)) {
            rec.lowered_comp = true;
        } else {
            if (ok_comp) log.debug("zassert comp rollback func={}", .{@intFromEnum(func_index)});
            snap_c.restore(sema);
            zDropFrameKeys(pt, func_index);
        }
    }

    // L2a/L2c：plain fn 内顶层 spawn/resume/cancel 展开（z_fn 内的 spawn 留 L2d；
    // z_fn 内的 cancel（compositor 驱动子任务）留后刀）。
    // drive 先行：解码依赖 spawn 链完整（marker/zcall/inner），spawn 展开把
    // z_spawn→wrap payload、z_call→dbg 空操作，亲手销毁 drive 解码输入；
    // drive 合成只 append 不 clobber（值/索引引用稳定），spawn 后跑适配。
    // 终止性：两内循环每轮恒消费一个 marker（成功→tag 消失，失败→进 skipped），
    // 单调递减必收敛，无需轮数上限。
    if (!is_z_fn and (rec.n_z_spawn > 0 or rec.n_z_resume > 0 or rec.n_z_cancel > 0)) {
        try expandDrive(pt, func_index, sema);
        try expandSpawn(pt, func_index, sema);
    }

    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    try zcu.z_lower_fns.put(gpa, func_index, rec);
}

/// z-pass 1a-2a：段号哨兵（TOP 透传：args/标注，支配全块；与旧 chunk TOP 同值）。
const seg_top: u32 = std.math.maxInt(u32);

/// z-pass：TOP 透传 tag 集。segOf／窄门唯一源（组装侧字面 arm 待 2b 收敛）。
fn isSegTop(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => true,
        else => false,
    };
}

/// z-pass 段号函数（L1b 旧边分类用；plant 发射走 survey 体树，不在此）。
/// 直线体段号＝之前严格的 z_yield 数。null＝体外成员；TOP tag→seg_top。
fn segOf(tags: []const Air.Inst.Tag, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), yields: []const u32, inst: Air.Inst.Index) ?u32 {
    const p = pos_of.get(inst) orelse return null;
    if (isSegTop(tags[@intFromEnum(inst)])) return seg_top;
    return segAt(yields, p);
}

/// z-pass Slice B+：段号核心（yields 升序；之前严格的挂起点计数）。
fn segAt(yields: []const u32, p: u32) u32 {
    var seg: u32 = 0;
    for (yields) |yp| {
        if (yp < p) seg += 1 else break;
    }
    return seg;
}

/// z-pass Slice B+：嵌套位置投影（最外层顶层容器位置；直线体恒直中）。
/// 顶层直查；嵌套经 body_of 上溯（容器与成员同 chunk，投影即 chunk 归属）。
/// 归属缺失→null（fail-loud；调用方沿旧口径 TODO）。
fn outerTopPos(survey: *const CfgSurvey, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), inst: Air.Inst.Index) ?u32 {
    if (pos_of.get(inst)) |p| return p;
    var cur = inst;
    while (true) {
        const b = survey.body_of.get(cur) orelse return null;
        if (b == 0) break; // cur 已是顶层成员
        cur = survey.bodies.items[b].owner orelse return null;
    }
    return pos_of.get(cur);
}

/// z-pass plant-label：分类 TODO 行（变异前响亮拒；返回 false 供调用方直接 return）。
/// 切片归属（review §2-#4 单点映射，调用处免逐条标注）：
/// - `plant-empty/mixed-nyi`＝语义恒拒（空函数／yield+zcall 混用，Sema 已拒，此处纵深）；
/// - `plant-nested-*/plant-arm-*/plant-orphan/plant-rid/plant-ret-*/plant-slot/plant-load/plant-switch-loop/plant-yield-mismatch`
///   ＝leaf survey 防火墙族（未知形状响亮拒，恒常驻；绿探针永不触发，矩阵为证）；
/// - `plant-nested-spill/yieldval-merge/scalar/void/noret-nyi`＝leaf 值流边界（新形状先拒后收，归 leaf 切片）；
/// - comp 侧（lowerCompPlant1b1/lowerCompLoop）不用 zTodo，一律 `return false` 门拒（归 P4 各增量）。
fn zTodo(cond: ?Air.Inst.Index, why: []const u8) bool {
    if (cond) |c| {
        log.debug("cfg split: TODO {s} cond=%{}", .{ why, @intFromEnum(c) });
    } else {
        log.debug("cfg split: TODO {s} (no-cond)", .{why});
    }
    return false;
}

/// z-pass 1a-1：leaf 值窄门（终态前置）。直线体判据，与下游 L1b 边分类逐项同构：
/// void 跨挂起→放行（void_users 改写）；z_yield 值跨挂起→noreturn/零位宽跳、其余放行
/// （ResumeArg 可为任意有位宽类型）；其余值跨挂起→noreturn 跳、标量放行、非标量跳；
/// Walker 未知形状（!ok）→不投票（下游兜底跳）；体外用点/TOP 位用点→跳（与下游同）。
/// 等价性：本门 SKIP ⟹ 下游 L1b 对同一边必 SKIP（严格介于的 yield 蕴含 chunk 异块）；
/// 本门放行＝不改变任何行为。故矩阵零变化；1a-2 解禁 (A) 并把跨挂起判定从文本序升级为
/// 支配/CFG（值规则终态不动）。
fn leafNarrowGate(pt: Zcu.PerThread, sema: *Sema, survey: *const CfgSurvey, orig_body: []const Air.Inst.Index, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), yields: []const u32) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    var walker = RefWalker{ .sema = sema };
    const flat_len: u32 = @intCast(sema.air_instructions.len);
    for (orig_body) |def| {
        const dtag = tags[@intFromEnum(def)];
        if (isSegTop(dtag)) continue;
        // plant var 帧化：alloc 将改为 frame 槽指针（无跨挂起值语义），窄门不适用。
        if (dtag == .alloc) continue;
        // Slice B+：嵌套位置投影（旧口径缺键即 panic/TODO；投影后直线体数值恒等）。
        const dp = outerTopPos(survey, pos_of, def) orelse return true;
        var i: u32 = 0;
        while (i < flat_len) : (i += 1) {
            const user: Air.Inst.Index = @enumFromInt(i);
            if (user == def) continue;
            const r = try walker.visit(user, .{ .find = def });
            if (!r.ok) continue; // 未知形状不投票，下游兜底跳。
            if (!r.found) continue;
            const up = outerTopPos(survey, pos_of, user) orelse return true;
            if (isSegTop(tags[@intFromEnum(user)])) return true;
            // 跨挂起：存在严格介于 def/user 之间的 z_yield（蕴含 chunk 异块）。
            const lo = @min(dp, up);
            const hi = @max(dp, up);
            var cross = false;
            for (yields) |yp| {
                if (yp > lo and yp < hi) {
                    cross = true;
                    break;
                }
            }
            if (!cross) continue;
            const T = tmp_air.typeOfIndex(def, ip);
            if (T.toIntern() == .void_type) continue;
            if (T.toIntern() == .noreturn_type) return true;
            if (dtag == .z_yield) {
                // 零位宽 ResumeArg 与有位宽同路（frame 零尺寸槽直通，见 L1b），窄门放行。
                continue;
            }
            // P4-3：指针跨挂起放行（plant var 帧化 flat 全扫全体 alloc，门期一切 Sema 指针恒
            // frame-稳定（alloc→帧／.arg／常量，无栈残留可能）→下游通用 spill 槽直存合法）。
            switch (T.zigTypeTag(zcu)) {
                .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                else => return true,
            }
        }
    }
    return false;
}

/// L1a：直线性 leaf（返回 void）改写。增量 2：user params 进 frame＋uses 改写。
/// 增量 3：z_task 原位映射。L1b：跨 yield 值 spill（标量落 frame 槽）。
/// 成功返回 true；形状不合返回 false（调用方跳过，标记残留保基线）。
/// plant 边结构（def→user 跨挂起；uchunk＝用点真实段号，直线段号／survey 段号）。
const SpillEdge = struct { def: Air.Inst.Index, user: Air.Inst.Index, uchunk: u32 };
/// plant 物料对（槽指针＋值；store/load 各一）。
const ZPlantMat = struct { fp: Air.Inst.Index, ld: Air.Inst.Index };
/// plant 用点键（(user,def)→现载 load；merge／R-head 各一表，同 def 跨段多边各自精确）。
const ZUseKey = struct { user: Air.Inst.Index, def: Air.Inst.Index };
/// plant yield 值物化输入（R-head 内 Task.state.resuming payload→frame 槽现载；
/// void 挂起传 null——R-head 无额外动作，行为与旧 void 路径逐字一致）。
/// def＝本 R 对应的 z_yield；task＝隐藏 task_arg；
/// task_ty＝真 Task 型（z_fn_task_types 登记；隐藏参擦除为 *anyopaque 不可用，见 cancelPtr 同款）。
const ZYieldMat = struct { def: Air.Inst.Index, task: Air.Inst.Ref, task_ty: Type };
/// 循环挂起核心：loop 体内单挂起点的定位快照（P4-1 门唯一真相源，纯读零变异产出）。
/// 祖先链：wrap（顶层 block）→ loop 体 → cond 分流 → 挂起臂内 marker（臂形）；
/// 或 wrap → loop 体直系 marker（体形，whiletrue：前导早退块＋z_call＋尾码＋repeat）。
/// 装配只动挂起臂体／loop 体，循环骨架（block/loop/repeat）原样保留。
/// var 帧槽：循环携带 var（顶层 alloc，经 leaf `plant var 帧化`同构登记）随本快照
/// 同步携带（alloc_defs owned 拷入，门后 frame 布局消费，见 lowerCompLoop 步骤一）。
/// 臂快照：挂起臂体 owned 拷入（arm_owned；装配复用免二次定位，leaf znest 同构）。
/// 槽类型取 pointee（`T` 值类型，leaf 1092 行同款 `a_ty.toIntern()`；alloc 指令 Data.ty
/// 系 `*T` 指针型，frame 存值槽——禁整指针直存，port 时必错）。
const ZLoopSite = struct {
    wrap: Air.Inst.Index,
    loop_body: Air.Inst.Index,
    cond: Air.Inst.Index,
    then_arm: bool, // 挂起点所在臂（false＝else 臂，P4-1 两臂皆接；体形恒 true）
    body_line: bool, // true＝loop 体直挂形（whiletrue；挂起体即 loop 体，cond 系前导早退块）
    arm_len: usize, // 挂起臂原长（splice 位置会计校验）
    pos: usize, // 挂起臂内 marker 位置（双置放切分点）
    marker: Air.Inst.Index, // z_call 标记
    inner: Air.Inst.Index, // marker trailing 内层原生 call
    callee_ref: Air.Inst.Ref,
    callee_fi: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index),
    alloc_tys: std.ArrayListUnmanaged(Type),
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index),
    arm_hints: Air.CondBr.BranchHints,
    // P4-2 cond 位消费站（bnd-while-cond：cond 计算含挂起站，值直作 cond_br 条件位）。
    // cond_site=false＝P4-1 纯计算 cond（零触动）；true＝cond 块内恰一 z_call，
    // cond_br operand 直指其 marker。站装配与体站同构（每轮 setup＋新子），
    // done 后续行（CONT_c）取 bool 接 cond_br；callee/args/child_ty 由 loop 门补全。
    cond_site: bool,
    cond_pos: usize, // bbody 内 marker 位置（splice 切分点）
    cond_marker: Air.Inst.Index,
    cond_inner: Air.Inst.Index,
    cond_callee_ref: Air.Inst.Ref,
    cond_callee_fi: InternPool.Index,
    cond_args: std.ArrayListUnmanaged(Air.Inst.Ref),
    cond_ptypes: std.ArrayListUnmanaged(InternPool.Index),
    cond_child_ty: Type,
    cond_child_r_ty: Type,
};
/// 循环挂起点定位（P4-1 门唯一真相源，纯读零变异产出；失败→null）。
/// 识别形：顶层＝透传（arg/dbg/alloc/store_safe）＋单循环容器＋尾 ret；
/// 容器＝单 block 包单 loop；loop 体＝单 block（cond 计算块）＋尾 repeat；
/// 臂形：体块尾必为 cond_br（循环条件），挂起臂＝then/else 任一臂内单 z_call；
/// 体形（whiletrue）：体＝[前导早退块（内单 cond，两臂 br，一臂出 wrap），单 z_call，尾码，repeat]。
/// 装配只动挂起臂体，循环骨架（block/loop/repeat）原样保留。
/// 循环容器帧（两形共享：臂形／体直挂；纯读零变异）。
/// 顶层＝透传＋单 block 包单 loop＋尾 ret；loop 体尾必 repeat。
/// 臂形 loop 体＝[单 block, repeat]；体形 loop 体＝[前导块, z_call, 尾码, repeat] 直铺。
const ZLoopFrame = struct {
    wrap: Air.Inst.Index,
    loop_inst: Air.Inst.Index,
    lbody: []const Air.Inst.Index, // loop 载荷体（借用，禁跨 append）
};
/// 容器识别（两形共享前段；失败→null）。
fn zLoopFrameOf(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopFrame {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const wrap: ?Air.Inst.Index = blk: {
        var w: ?Air.Inst.Index = null;
        for (main_body) |mb| {
            switch (tags[@intFromEnum(mb)]) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index,
                .alloc, .store, .store_safe,
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
                .ret, .ret_safe,
                // P4-1 第二刀：尾 load 容（loop 后取值返，如 return i；
                // 主扫描收 pre_code＋支配门 spill 登记，下游全覆盖，定位器不设卡）。
                .load,
                => {},
                .block => {
                    if (w != null) break :blk null;
                    w = mb;
                },
                else => break :blk null,
            }
        }
        break :blk w;
    };
    const wrap_block = wrap orelse return null;
    // 容器＝单 block 包单 loop（wrap 体经 S1-5b 归一后 loan 借用仍稳；body_len 现读）。
    const wrap_pay = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wbx = tmp.extraData(Air.Block, wrap_pay);
    if (wbx.data.body_len != 1) return null;
    const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wbx.end..][0..wbx.data.body_len]);
    const loop_inst = wbody[0];
    if (tags[@intFromEnum(loop_inst)] != .loop) return null;
    // loop 体尾必 repeat（两形共有；臂形另要求 [单 block, repeat]，见臂分支）。
    const lbx = tmp.extraData(Air.Block, datas[@intFromEnum(loop_inst)].ty_pl.payload);
    if (lbx.data.body_len == 0) return null;
    const lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
    if (tags[@intFromEnum(lbody[lbody.len - 1])] != .repeat) return null;
    return .{
        .wrap = wrap_block,
        .loop_inst = loop_inst,
        .lbody = lbody,
    };
}
fn zLoopSiteOf(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const fr = zLoopFrameOf(sema, main_body) orelse return null;
    const wrap_block = fr.wrap;
    const lbody = fr.lbody;
    // 臂形：loop 体＝[单 block（cond 计算块）, repeat]；体块尾必为 cond_br
    // （Sema cond 求值＋分流；前置 dbg/load/cmp 皆容，零枚举）。他形→体直挂分支试认领。
    if (lbody.len != 2 or tags[@intFromEnum(lbody[0])] != .block) return zLoopBodySiteOf(sema, fr);
    const body_block = lbody[0];
    const bbx = tmp.extraData(Air.Block, datas[@intFromEnum(body_block)].ty_pl.payload);
    if (bbx.data.body_len == 0) return null;
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bbx.end..][0..bbx.data.body_len]);
    // 体块尾必为 cond_br（Sema cond 求值＋分流；前置 dbg/load/cmp 皆容，零枚举）。
    const cond = bbody[bbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_arm_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_arm_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    // while 形：then 臂挂起＋else 臂出循环（二选一：挂起臂恒为 then，else 为 br 出块）。
    // P4-1 立柱只接此形（whiletrue 另形后续增量）；他形→null。
    // P4-2 cond 位消费：cond 块内（cond_br 前）恰一 z_call（cond 站），cond_br
    // operand 直指其 marker（bool 直作条件位）；marker 后 cond_br 前只容 dbg；
    // 无 cond 站→P4-1 纯 cond 计算原样（cond_site=false）。
    var cpos: ?usize = null;
    for (bbody[0 .. bbody.len - 1], 0..) |ai, k| {
        const at = tags[@intFromEnum(ai)];
        if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
        if (at == .@"z_call") {
            if (cpos != null) return null;
            cpos = k;
            continue;
        }
        if (cpos == null) {
            // cond 站前：纯 cond 计算容（P4-1 纯 cond 形同构：load/cmp 前置）。
            if (compPureData(at) or at == .load or at == .store or at == .store_safe) continue;
        }
        // 站后余项只容 dbg（装配落 CONT_c 后 cond_br 前）。
        return null;
    }
    var cond_marker: Air.Inst.Index = undefined;
    var cond_inner: Air.Inst.Index = undefined;
    const cond_site = if (cpos) |cp| blk: {
        cond_marker = bbody[cp];
        // cond 位直指 cond 站 marker（operand 在 data.pl_op，extra 记录无此字段）。
        if (datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone()) |op_i| {
            if (op_i != cond_marker) return null;
        } else return null;
        const cmp2 = datas[@intFromEnum(cond_marker)].ty_pl.payload;
        cond_inner = @enumFromInt(sema.air_extra.items[cmp2 + 1]);
        if (tags[@intFromEnum(cond_inner)] != .call) return null;
        // cond 站后余项（marker 后 cond_br 前）只容 dbg（装配落 CONT_c 后）。
        for (bbody[cp + 1 .. bbody.len - 1]) |ai2| {
            const t2 = tags[@intFromEnum(ai2)];
            if (t2 != .dbg_stmt and t2 != .dbg_empty_stmt) return null;
        }
        break :blk true;
    } else false;
    // 诊断（定位失败分级：门内唯一 log，失败即知哪级，生产零影响）。
    var pos: ?usize = null;
    for (then_arm_body, 0..) |ai, k| {
        if (tags[@intFromEnum(ai)] == .@"z_call") {
            if (pos != null) return null;
            pos = k;
        }
    }
    const at = pos orelse return null;
    for (else_arm_body) |ai| {
        if (tags[@intFromEnum(ai)] == .@"z_call") return null;
    }
    if (tags[@intFromEnum(else_arm_body[else_arm_body.len - 1])] != .br) return null;
    const marker = then_arm_body[at];
    const mp = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // 臂快照 owned 拷入（leaf znest 同构：extra 只读借用，append 期重分配悬空；
    // 装配复用免二次定位，禁漂移）。hints 同步快照（回写保留，writeBodyAt 同款）。
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, then_arm_body) catch return null;
    // var 帧槽：顶层 alloc 全登记（leaf `plant var 帧化`同构：void 槽响亮拒，他形 null）。
    // owned 拷入（门后 frame 布局消费；零 append 期借用稳定，拷贝防后人悬空）。
    // 槽类型＝pointee 值类型（leaf 1092 行同款；frame 存值槽，改写经槽指针直通）。
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    const a_flat: u32 = @intCast(sema.air_instructions.len);
    var a_i: u32 = 0;
    while (a_i < a_flat) : (a_i += 1) {
        const a_inst: Air.Inst.Index = @enumFromInt(a_i);
        if (tags[@intFromEnum(a_inst)] != .alloc) continue;
        const a_ty: Type = datas[@intFromEnum(a_inst)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return null;
        alloc_defs.append(sema.gpa, a_inst) catch return null;
        alloc_tys.append(sema.gpa, a_ty) catch return null;
    }
    return .{
        .wrap = wrap_block,
        .loop_body = body_block,
        .cond = cond,
        .then_arm = true,
        .arm_len = then_arm_body.len,
        .pos = at,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = cx.data.branch_hints,
        .body_line = false,
        .cond_site = cond_site,
        .cond_pos = if (cond_site) cpos.? else 0,
        .cond_marker = cond_marker,
        .cond_inner = cond_inner,
        .cond_callee_ref = undefined,
        .cond_callee_fi = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = if (cond_site) datas[@intFromEnum(cond_marker)].ty_pl.ty.toType() else undefined,
    };
}
/// 体直挂形定位（whiletrue；P4-1 第三刀；纯读零变异，失败→null）。
/// 体＝loop 载荷直铺：[前导早退块（marker 前恰一 block，内单 cond，两臂单 br，
/// 一臂出 wrap＝break，另一臂自块＝继续），单 z_call，尾码（load/store/add/纯/dbg），repeat]。
/// 前导 cond 每轮重算天然支配，无需值门；break 出 wrap 落 wrap 后＝DONE 路，零改写。
/// 无前导纯 while(true)（EXIT 闲置“永 yield”语义）他轮，容后再议。
fn zLoopBodySiteOf(sema: *Sema, fr: ZLoopFrame) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const lbody = fr.lbody;
    // 体直系单 z_call（两形互斥：臂形 loop 体首项 block，无直系 z_call 可误认）。
    var pos: ?usize = null;
    for (lbody, 0..) |ai, k| {
        if (tags[@intFromEnum(ai)] == .@"z_call") {
            if (pos != null) return null;
            pos = k;
        }
    }
    const at = pos orelse return null;
    // marker 前：除 dbg 外恰一前导块。
    var pre: ?Air.Inst.Index = null;
    for (lbody[0..at]) |ai| {
        const t = tags[@intFromEnum(ai)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t != .block or pre != null) return null;
        pre = ai;
    }
    const pre_block = pre orelse return null;
    // 前导块＝单 cond 早退：块体末 cond_br，两臂各单 br，一臂出 wrap，一臂自块。
    const pbx = tmp.extraData(Air.Block, datas[@intFromEnum(pre_block)].ty_pl.payload);
    if (pbx.data.body_len == 0) return null;
    const pbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pbx.end..][0..pbx.data.body_len]);
    const pcond = pbody[pbody.len - 1];
    if (tags[@intFromEnum(pcond)] != .cond_br) return null;
    const pcx = tmp.extraData(Air.CondBr, datas[@intFromEnum(pcond)].pl_op.payload);
    if (pcx.data.then_body_len != 1 or pcx.data.else_body_len != 1) return null;
    const pthen: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pcx.end..][0..1]);
    const pelse: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pcx.end + 1 ..][0..1]);
    if (tags[@intFromEnum(pthen[0])] != .br or tags[@intFromEnum(pelse[0])] != .br) return null;
    const bt0 = datas[@intFromEnum(pthen[0])].br.block_inst;
    const bt1 = datas[@intFromEnum(pelse[0])].br.block_inst;
    const breaks_out = (bt0 == fr.wrap and bt1 == pre_block) or (bt1 == fr.wrap and bt0 == pre_block);
    if (!breaks_out) return null;
    // marker 后（repeat 前）：尾码 discipline（k+=1 类；call/block/br→他轮）。
    for (lbody[at + 1 .. lbody.len - 1]) |ai| {
        const t = tags[@intFromEnum(ai)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t == .load or t == .store or t == .store_safe) continue;
        if (compPureData(t)) continue;
        return null;
    }
    const marker = lbody[at];
    const mp = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // 体快照 owned 拷入（装配复用，禁二次定位；F12）。
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, lbody) catch return null;
    // var 帧槽登记（臂形尾同构复制；rule-of-three 内，P4-1 关账后收敛）。
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    const a_flat: u32 = @intCast(sema.air_instructions.len);
    var a_i: u32 = 0;
    while (a_i < a_flat) : (a_i += 1) {
        const a_inst: Air.Inst.Index = @enumFromInt(a_i);
        if (tags[@intFromEnum(a_inst)] != .alloc) continue;
        const a_ty: Type = datas[@intFromEnum(a_inst)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return null;
        alloc_defs.append(sema.gpa, a_inst) catch return null;
        alloc_tys.append(sema.gpa, a_ty) catch return null;
    }
    return .{
        .wrap = fr.wrap,
        .loop_body = fr.loop_inst, // 体形：回写目标即 loop 载荷（loop 体直铺无体块）
        .cond = pcond, // 前导早退 cond（备查；装配不动）
        .then_arm = true,
        .arm_len = lbody.len,
        .pos = at,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = pcx.data.branch_hints,
        .body_line = true,
        .cond_site = false,
        .cond_pos = 0,
        .cond_marker = undefined,
        .cond_inner = undefined,
        .cond_callee_ref = undefined,
        .cond_callee_fi = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = undefined,
    };
}
/// P4-2 comp switch 容器臂站（bnd-switch-yield：switch 各臂单 z_call，跨段 use）。
/// 形：顶层恰一 block 包单 switch_br；每臂体＝[dbg*, 恰一 z_call, br（带 void 值）出容器]；
/// operand（选路值）prologue 支配（param/常量——首驱前已定，resume 越过后仍稳态）。
const ZSwitchArmSite = struct {
    pos: usize, // 臂内 marker 位置（splice 切分点）
    marker: Air.Inst.Index,
    inner: Air.Inst.Index,
    callee_ref: Air.Inst.Ref,
    callee_fi: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index), // 臂快照（装配复用，禁二次定位漂移）
};
const ZSwitchSite = struct {
    wrap: Air.Inst.Index, // 容器 block
    sw: Air.Inst.Index, // switch_br
    n_arms: usize,
    arms: std.ArrayListUnmanaged(ZSwitchArmSite),
};
/// switch 容器定位（纯读零变异，失败→null）。顶层 block 体恰一 switch_br（他形 null）。
fn zSwitchSiteOf(sema: *Sema, main_body: []const Air.Inst.Index) Zcu.SemaError!?ZSwitchSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    var wrap: ?Air.Inst.Index = null;
    for (main_body) |mb| {
        const mt = tags[@intFromEnum(mb)];
        if (wrap == null) {
            // 容器前：只容透传（arg/dbg/save；值流零风险——容器后 resume 不回头）。
            switch (mt) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => {},
                .block => {
                    wrap = mb;
                },
                else => return null,
            }
        } else {
            // 容器后：尾码（load/ret 容；他形拒——尾码零控流线性）。
            switch (mt) {
                .load, .ret, .ret_safe, .dbg_stmt, .dbg_empty_stmt => {},
                else => return null,
            }
        }
    }
    const wrap_block = wrap orelse return null;
    const wpay = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wex = tmp.extraData(Air.Block, wpay);
    if (wex.data.body_len != 1) return null;
    const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wex.end..][0..wex.data.body_len]);
    const sw = wbody[0];
    if (tags[@intFromEnum(sw)] != .switch_br) return null;
    const usw = tmp.unwrapSwitch(sw);
    var site = ZSwitchSite{ .wrap = wrap_block, .sw = sw, .n_arms = 0, .arms = .empty };
    errdefer {
        for (site.arms.items) |*as2| {
            as2.args.deinit(sema.gpa);
            as2.ptypes.deinit(sema.gpa);
            as2.arm_owned.deinit(sema.gpa);
        }
        site.arms.deinit(sema.gpa);
    }
    const gpa = sema.gpa;
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const arm = c.body;
        var pos: ?usize = null;
        for (arm[0 .. arm.len - 1], 0..) |ai, k| {
            const at = tags[@intFromEnum(ai)];
            if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
            if (at != .@"z_call") return null;
            if (pos != null) return null;
            pos = k;
        }
        const at2 = pos orelse return null;
        if (tags[@intFromEnum(arm[arm.len - 1])] != .br) return null; // 臂尾必 br（带值出容器）
        // br 目标＝容器 block（出块）。
        const brb = sema.air_instructions.items(.data)[@intFromEnum(arm[arm.len - 1])].br.block_inst;
        if (brb != wrap_block) return null;
        const marker = arm[at2];
        const mp = datas[@intFromEnum(marker)].ty_pl.payload;
        const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
        if (tags[@intFromEnum(inner)] != .call) return null;
        var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        arm_owned.appendSlice(gpa, arm) catch return null;
        try site.arms.append(gpa, .{
            .pos = at2,
            .marker = marker,
            .inner = inner,
            .callee_ref = undefined,
            .callee_fi = undefined,
            .args = .empty,
            .ptypes = .empty,
            .child_ty = undefined,
            .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
            .arm_owned = arm_owned,
        });
    }
    // else 臂同款（case 计数后补；iterateCases 的 elseBody）。
    const ebody = it.elseBody();
    var epos: ?usize = null;
    for (ebody[0 .. ebody.len - 1], 0..) |ai, k| {
        const at = tags[@intFromEnum(ai)];
        if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
        if (at != .@"z_call") return null;
        if (epos != null) return null;
        epos = k;
    }
    const eat = epos orelse return null;
    if (tags[@intFromEnum(ebody[ebody.len - 1])] != .br) return null;
    const ebrb = sema.air_instructions.items(.data)[@intFromEnum(ebody[ebody.len - 1])].br.block_inst;
    if (ebrb != wrap_block) return null;
    const emarker = ebody[eat];
    const emp = datas[@intFromEnum(emarker)].ty_pl.payload;
    const einner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[emp + 1]);
    if (tags[@intFromEnum(einner)] != .call) return null;
    var earm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    earm_owned.appendSlice(gpa, ebody) catch return null;
    try site.arms.append(gpa, .{
        .pos = eat,
        .marker = emarker,
        .inner = einner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(emarker)].ty_pl.ty.toType(),
        .arm_owned = earm_owned,
    });
    site.n_arms = site.arms.items.len;
    if (site.n_arms < 2) return null;
    return site;
}
/// ZYieldMat 装配（yield 带值＋task 型已知才有效；任一不满足→null，R-head 无动作；
/// task 型 miss 时 null→R-head 无物化→plant-load-missing 响亮拒，永不静默错码）。
fn zYieldMatOf(
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    task_ty_opt: ?Type,
    def: Air.Inst.Index,
    task: Air.Inst.Ref,
) ?ZYieldMat {
    if (!yield_defs.contains(def)) return null;
    const tt = task_ty_opt orelse return null;
    return .{ .def = def, .task = task, .task_ty = tt };
}
/// switch 臂快照（target 由 slot＋aux 定：case_body→第 aux 个 case 体，
/// switch_else→else 体；全拷贝脱钩。aux 失配→空表，下游 zypos 校验响亮拒）。
fn zSwitchArm(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    if (slot == .switch_else) {
        var it = usw.iterateCases();
        while (it.next()) |_| {}
        try out.appendSlice(gpa, it.elseBody());
        return;
    }
    var it = usw.iterateCases();
    while (it.next()) |c| {
        if (c.idx == aux) {
            try out.appendSlice(gpa, c.body);
            return;
        }
    }
}
/// switch 回写（全量重建载荷：operand／hints／各 case{items,ranges,body}／else 原样搬运，
/// 仅目标臂换 new_arm。快照先行脱钩→再 append→最后挂 payload，防重分配悬空；
/// 容量一次备足（appendAssume 前必 ensure，纪律）。aux 失配→等价重建，下游校验响亮拒）。
fn zSwitchRewrite(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux: u32,
    new_arm: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    const op = usw.operand;
    const ncase = usw.cases_len;
    // 快照铺平（SwitchBr trailing 版式：hints 包→逐 case{头＋items＋ranges＋body}→else）。
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    const nbag = std.math.divCeil(usize, @as(usize, ncase) + 1, 10) catch unreachable; // unwrapSwitch 同式
    try flat.appendSlice(gpa, tmp.extra.items[usw.branch_hints_start..][0..nbag]);
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const body: []const Air.Inst.Index = if (slot == .case_body and c.idx == aux) new_arm else c.body;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(c.items.len)),
            @as(u32, @intCast(c.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(c.items));
        try flat.appendSlice(gpa, @ptrCast(c.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const else_body: []const Air.Inst.Index = if (slot == .switch_else) new_arm else it.elseBody();
    try flat.appendSlice(gpa, @ptrCast(else_body));
    const new_pay = try sema.addExtra(Air.SwitchBr{
        .cases_len = ncase,
        .else_body_len = @as(u32, @intCast(else_body.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op = .{ .operand = op, .payload = new_pay };
}
/// switch 载荷全臂重建（comp switch 容器：每 case 体＋else 全换新；operand／hints／
/// items／ranges 原样搬运。new_arms[c.idx]＝case 新体，new_arms[ncase]＝else 新体。
/// 快照先行（flat owned 铺平），再 ensure＋append 回写，防重分配悬空。
fn zSwitchRewriteAll(
    sema: *Sema,
    owner: Air.Inst.Index,
    new_arms: []const std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    const op = usw.operand;
    const ncase = usw.cases_len;
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    const nbag = std.math.divCeil(usize, @as(usize, ncase) + 1, 10) catch unreachable; // unwrapSwitch 同式
    try flat.appendSlice(gpa, tmp.extra.items[usw.branch_hints_start..][0..nbag]);
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const body: []const Air.Inst.Index = new_arms[c.idx].items;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(c.items.len)),
            @as(u32, @intCast(c.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(c.items));
        try flat.appendSlice(gpa, @ptrCast(c.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const ebody: []const Air.Inst.Index = new_arms[ncase].items; // 末位＝else 新体
    try flat.appendSlice(gpa, @ptrCast(ebody));
    const new_pay = try sema.addExtra(Air.SwitchBr{
        .cases_len = ncase,
        .else_body_len = @as(u32, @intCast(ebody.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op = .{ .operand = op, .payload = new_pay };
    return true;
}
/// plant R-head 发射（R 标定后：rcasted/rpc 重派生＋本 R 边逐个 loads；walker 键换新 load）。
/// 直线 .z_yield 臂与嵌套 splice 共用（out＝z_main／新臂）。merge 集用户跳过
/// （容器外用点 R-head 不支配，走用点前现载）。false＝干净拒（ defence 位无物化）。
fn plantEmitRHead(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    frame_ptr_ref: Air.Inst.Ref,
    frame_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    pc_field: u32,
    spill_ty_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    spill_edges: []const SpillEdge,
    z_load_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat),
    merge_userset: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    rid: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    ymat: ?ZYieldMat,
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    z_r_ld: *std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    const zcu = pt.zcu;
    const z_rcasted = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_ref,
    } } });
    const z_rpc = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = pc_field }),
    } } });
    try out.appendSlice(gpa, &.{ z_rcasted, z_rpc });
    // yield 值物化（resume_mat：本 R 的 z_yield 非 void 结果＝drive 刚存入
    // Task.state.resuming payload 的 arg；drive 置 tag＋存 arg 先行（need_payload
    // 同谓词非零位宽，见 driveActorInner）。R-head 内现载→frame 槽（槽由 spill 系
    // 预留；他 R 的 yield 边只读 frame，不过 Task——payload 每次 resume 不同）。
    // 置放正确性：R-head 仅 resume 路径执行（首入 dispatch pc=0 直落 body，挂起即
    // exit；resume 由 dispatch 直入本 R），此时 state 恒 .resuming，读 payload 合法。
    if (ymat) |ym| {
        const YT = spill_ty_of.get(ym.def).?;
        const yfield = spill_slot_of.get(ym.def).?;
        // 真 Task 型经登记来（隐藏参 *anyopaque 擦除无布局；cancelPtr 同款 typed bitcast）。
        const state_ty = ym.task_ty.fieldType(@as(usize, z_task_field_state), zcu);
        const y_task = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ym.task_ty)).toIntern()), .operand = ym.task,
        } } });
        const y_state_p = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(state_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = y_task.toRef(), .field_index = z_task_field_state }),
        } } });
        const y_ptr_ty = try pt.singleMutPtrType(YT);
        const y_pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(y_ptr_ty.toIntern()), .operand = y_state_p.toRef(),
        } } });
        const y_ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(YT.toIntern()), .operand = y_pp.toRef(),
        } } });
        const y_fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef(y_ptr_ty.toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = yfield }),
        } } });
        const y_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = y_fp.toRef(), .rhs = y_ld.toRef(),
        } } });
        try out.appendSlice(gpa, &.{ y_task, y_state_p, y_pp, y_ld, y_fp, y_st });
    }
    for (spill_edges) |e| {
        if (e.uchunk != rid) continue;
        if (merge_userset.contains(e.user)) continue;
        // yield 边无 store 预物化（def 时无值），z_load_of 由本 R 现载回填，故放行。
        if (!z_load_of.contains(e.def) and !yield_defs.contains(e.def)) return zTodo(null, "plant-load-missing");
        const T = spill_ty_of.get(e.def).?;
        const field = spill_slot_of.get(e.def).?;
        const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
        const rfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = field }),
        } } });
        const t_ref = Air.internedToRef(T.toIntern());
        const rld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = t_ref, .operand = rfp.toRef(),
        } } });
        try out.appendSlice(gpa, &.{ rfp, rld });
        try z_load_of.put(gpa, e.def, .{ .fp = rfp, .ld = rld });
        try z_r_ld.put(gpa, .{ .user = e.user, .def = e.def }, rld);
    }
    return true;
}
/// plant merge 置放（容器外用点前现载：槽指针由 prologue casted 派生——entry 块支配
/// 全主 body；frame 稳定即正确）。只合成指令（体表由调用方落），返回物料对。
fn plantEmitMergeLoad(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    casted: Air.Inst.Index,
    spill_ty_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    def: Air.Inst.Index,
) Zcu.SemaError!ZPlantMat {
    const T = spill_ty_of.get(def).?;
    const field = spill_slot_of.get(def).?;
    const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
    const mfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = t_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted.toRef(), .field_index = field }),
    } } });
    const t_ref = Air.internedToRef(T.toIntern());
    const mld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = t_ref, .operand = mfp.toRef(),
    } } });
    return .{ .fp = mfp, .ld = mld };
}
fn lowerLeaf(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);

    // 用户返回 R：非 void 留给后续增量（需 result-store）。
    const user_ret = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |r| break :blk r;
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |r| break :blk r;
        // 第三级：泛型实例回退 generic_owner（模板）的 owner_nav（PerThread body hook 同链；
        // 模板仅 R 非 poison 才登记，故命中即实例 R 一致，miss 则安全跳过保基线）。
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(go_nav)))) |r| break :blk r;
        }
        break :blk null;
    };
    const r_ty = user_ret orelse return false;
    // 真 Task 型（隐藏 task 参擦除为 *anyopaque，布局不可用；yield 值物化需经
    // Task.state 取 resuming payload，故与 user_ret 同链查登记表。miss→null
    // （ymat 装配回落 null→plant-load-missing 响亮拒，理论不可达：user_ret 先行已保登记）。
    const task_ty_opt: ?Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_task_types.get(func_index)) |t| break :blk Type.fromInterned(t);
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |t| break :blk Type.fromInterned(t);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav)))) |t| break :blk Type.fromInterned(t);
        }
        break :blk null;
    };
    // 非 void R（P0/L2b）：放开 void-only 门。leaf 终结时须把用户 return 值
    // store 到 caller 提供的 result 指针（result_arg，?*anyopaque）后 ret.done；
    // 若 R 非 void 但无 result 实参（shape 异常），chunk 构建处会拒绝。

    // user params = 主 body 前导 .arg（尾部 3 个恒为 task/frame/result）。
    // （收集下移 orig_body 解码后，此处仅占位。）
    var user_args: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer user_args.deinit(gpa);
    var task_arg: Air.Inst.Index = undefined;
    var frame_arg: Air.Inst.Index = undefined;
    var result_arg: Air.Inst.Index = undefined; // 非 void R 时终结 store 目标（?*anyopaque）
    // L1b spill 计划（跨块检查产出，frame 布局＋构建期消费）。
    var spill_edges: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer spill_edges.deinit(gpa);
    var void_users: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer void_users.deinit(gpa);
    var spill_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer spill_defs.deinit(gpa);
    var spill_ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty;
    defer spill_ty_of.deinit(gpa);
    var spill_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer spill_slot_of.deinit(gpa);
    // L2c-yield 登记（z_yield 非 void 结果跨挂起用：槽位走 spill 系（frame 槽预留），
    // 物化走 R-head 内 Task.state.resuming→frame 装载（见 plantEmitRHead＋ZYieldMat；
    // 旧 resume_mat 单点预物化已删：Task payload 每次 resume 不同，必须逐 R 现载）。
    var yield_defs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer yield_defs.deinit(gpa);

    // 主 body 解码（注意：后续 append 会使 items 切片重分配，inst 索引先拷贝自有）。
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    var orig_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer orig_body.deinit(gpa);
    try orig_body.appendSlice(gpa, main_body);
    // tags 切片：append 致 items 重分配即悬空——本函数内凡 append 后重取（窄门/survey/切分
    // 期零 append 借用稳定；门后一律经 sema.air_instructions.items(.tag) 现取，见各段注释）。
    // （本行 tags 仅 params 收集段用，该段零 append。）
    const tags = sema.air_instructions.items(.tag);
    // 2b-1：CFG survey（只观测不决策；跑在门与合成之前，REJECT 体亦覆盖）。
    var survey = CfgSurvey{};
    defer survey.deinit(gpa);
    try survey.run(sema, func_index, main_body);
    // user params 收集：前导 .arg（尾部 3 恒 task/frame/result）；
    // 零位宽/comptime param 无 .arg，前导数可能小于声明数——无 def 即无 uses，直接兼容。
    {
        var n_args: u32 = 0;
        for (orig_body.items) |inst| {
            if (tags[@intFromEnum(inst)] == .arg) n_args += 1;
        }
        if (n_args < z_hidden_param_count) return false;
        const n_users: u32 = n_args - z_hidden_param_count;
        var seen: u32 = 0;
        for (orig_body.items) |inst| {
            if (tags[@intFromEnum(inst)] != .arg) continue;
            seen += 1;
            if (seen <= n_users) try user_args.append(gpa, inst) else if (seen == n_users + 1) task_arg = inst else if (seen == n_users + 2) frame_arg = inst else if (seen == n_users + 3) result_arg = inst;
        }
    }
    const frame_ref = frame_arg.toRef();

    // 增量 3（z_task 映射）：z_task 原位改写为 bitcast(task_arg)。
    // Sema 侧 z_task 类型已是真 *@Task()（zirZTask 经 getZTaskInfo 具现），改写即映射本身：
    // 同 ty_op 形只换 tag，用点不动；残留 marker 清零，LLVM 走原生 bitcast（普通值，无特殊处理）。
    {
        const task_ref = task_arg.toRef();
        const mut_tags = sema.air_instructions.items(.tag);
        const mut_datas = sema.air_instructions.items(.data);
        for (orig_body.items) |inst| {
            if (mut_tags[@intFromEnum(inst)] != .z_task) continue;
            const ty = mut_datas[@intFromEnum(inst)].ty_op.ty;
            mut_tags[@intFromEnum(inst)] = .bitcast;
            mut_datas[@intFromEnum(inst)] = .{ .ty_op = .{ .ty = ty, .operand = task_ref } };
        }
    }

    // 形状门（2b-2：结构门。无环嵌套放行——if/switch/block/try/dbg_inline 含 suspend 由切分器
    // 接管（含 loop 体 suspend，plant-loop 系已绿）；survey 不 complete→TODO 保响亮。
    // (B) 发散恒跳（防御性保留）。终结为 ret 或控制尾（plant：顶层 ret 装配收敛 DONE，
    // 臂内 ret 由 ret-splice 收敛 DONE；fall-off 即 done，见 tail 论证）。
    // tags 现取（切分前零 append，借用仍稳；统一现取防后人 append 悬空）。
    if (orig_body.items.len == 0) return false;
    const gate_tags = sema.air_instructions.items(.tag);
    const last_tag = gate_tags[@intFromEnum(orig_body.items[orig_body.items.len - 1])];
    if (last_tag != .ret_safe and last_tag != .ret and last_tag != .cond_br and last_tag != .switch_br) return false;
    if (!survey.complete) return false;
    for (orig_body.items) |inst| {
        switch (gate_tags[@intFromEnum(inst)]) {
            // 回边（顶层 .loop 恒拒：切分器只认嵌套体，顶层回边无段义）。
            .loop,
            // (B) 发散：恒跳（防御性保留；直线体 AIR 中本不可达）。
            .unreach, .trap,
            => return false,
            else => {},
        }
    }
    // z-pass plant-label：挂起点表（survey.yields 全覆盖顶层/嵌套；pos_of/yields
    // 直线段号仅 L1b 旧边分类用，plant 发射走 survey 体树定位，不在此表）。
    // tags 现取（窄门前零 append；门段已现取，统一口径）。
    var pos_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer pos_of.deinit(gpa);
    var yields: std.ArrayListUnmanaged(u32) = .empty;
    defer yields.deinit(gpa);
    const py_tags = sema.air_instructions.items(.tag);
    for (orig_body.items, 0..) |inst, i| {
        try pos_of.put(gpa, inst, @intCast(i));
        if (py_tags[@intFromEnum(inst)] == .z_yield) try yields.append(gpa, @intCast(i));
    }
    // (C) 值窄门（终态前置）：判据见 leafNarrowGate（与 L1b 同构，差集∅）；
    // 1a-2 解禁 (A) 并把 (C) 跨挂起判定升级为支配/CFG（值规则不动），(B) 不动。
    if (try leafNarrowGate(pt, sema, &survey, orig_body.items, &pos_of, yields.items)) return false;

    // plant var 帧化（零变异门）：全体 alloc（var 槽，顶层＋嵌套）→ frame 槽（resume 重入是
    // 新调用新栈，真栈 alloc 旧值丢失；frame 持久内存跨挂起存活）。体无关：槽指针 entry 派生
    // 支配全函数（条件未执行路径读未初始化槽＝用户自有 undefined 语义）；void 槽响亮拒。
    // alloc 的 Ref 由 walker 全换入口派生的槽指针；臂内原 .alloc 指令 splice/ret 拷贝时跳过
    // （顶层由装配跳过；残留即死 alloca，跳过保干净；位置会计不受影响——zypos 系原臂序）。
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer alloc_defs.deinit(gpa);
    {
        const a_flat: u32 = @intCast(sema.air_instructions.len);
        var a_i: u32 = 0;
        while (a_i < a_flat) : (a_i += 1) {
            const a_inst: Air.Inst.Index = @enumFromInt(a_i);
            if (sema.air_instructions.items(.tag)[@intFromEnum(a_inst)] != .alloc) continue;
            const at = sema.air_instructions.items(.data)[@intFromEnum(a_inst)].ty.childType(zcu);
            if (at.toIntern() == .void_type) return zTodo(null, "plant-alloc-void-nyi");
            try alloc_defs.append(gpa, a_inst);
        }
    }

    // 类型准备。
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const anyopaque_ptr_ref = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());

    // （frame 类型构建已后移至 L1b 计划之后，见 prologue 前：spill 槽需先定。）

    // 1a-2a：chunk_of map 已删（段号走 segOf 函数；跨段边即 spill/跳过依据，
    // L1a 的 else→TOP 曾漏检，证据 spilluse：seg0 的 add 被 seg1 用即响亮失败而非静默错）。
    {
        // L1b 边分类：TOP def（args/loads/透传）支配全块跳过；同 chunk 跳过；跨块边：
        // void→void_value 改写（无槽）；标量（int/float/bool/enum/error_set：无指针可能，
        // store 即值捕获，来源无关）→spill；其余（z_yield resume 值待 L2、alloc 栈槽不跨
        // 挂起、指针/聚合/零位宽）→ 跳过函数（从严）。操作数侧无需检查：同 chunk/TOP
        // 操作数恒先执行，唯一非法模式就是用点跨过 suspend（即本边）。
        const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        var walker = RefWalker{ .sema = sema };
        // tags 现取（物料合成期持续 append，切片逐段现取；与 segOf 现取口径一致）。
        const lb_tags = sema.air_instructions.items(.tag);
        for (orig_body.items) |def| {
            const dc = segOf(lb_tags, &pos_of, yields.items, def) orelse return false;
            if (dc == seg_top) continue;
            const dtag = lb_tags[@intFromEnum(def)];
            // plant var 帧化：alloc 将改为 frame 槽指针，非 SSA def，边分类不适用。
            if (dtag == .alloc) continue;
            var i: u32 = 0;
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            while (i < flat_len) : (i += 1) {
                const user: Air.Inst.Index = @enumFromInt(i);
                if (user == def) continue;
                const r = try walker.visit(user, .{ .find = def });
                if (!r.ok) return false; // 未知形状，保守跳过。
                if (!r.found) continue;
                // Slice B+：嵌套用户按容器投影分段（同 chunk 恒同段；缺失→旧口径 TODO）。
                const uc = segOf(lb_tags, &pos_of, yields.items, user) orelse blk: {
                    const op = outerTopPos(&survey, &pos_of, user) orelse return false;
                    break :blk segAt(yields.items, op);
                };
                if (uc == dc) continue;
                if (uc == seg_top) return false; // TOP 位用 chunk 值（透传无操作数，本不可达；防御）。
                // L2c-yield：z_yield 值跨块（caller 已把 arg 存入 state.resuming payload）。
                // void→void 改写；零位宽留后刀；其余登记槽位＋边（物化见 resume_mat，
                // 不走标量门——ResumeArg 可为任意有位宽类型）。
                if (dtag == .z_yield) {
                    const YT = tmp_air.typeOfIndex(def, ip);
                    if (YT.toIntern() == .void_type) {
                        try void_users.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                        continue;
                    }
                    if (YT.toIntern() == .noreturn_type) return false;
                    // 零位宽 ResumeArg（struct{}/u0 等）：零比特值，槽零尺寸，load/store 直通；
                    // 上游 AIR/LLVM 对零尺寸槽无特判（frame 元组空字段合法），与有位宽同路。
                    try spill_edges.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                    const ygop = try spill_ty_of.getOrPut(gpa, def);
                    if (!ygop.found_existing) {
                        ygop.value_ptr.* = YT;
                        try spill_defs.append(gpa, def);
                        try yield_defs.put(gpa, def, {});
                    }
                    continue;
                }
                const T = tmp_air.typeOfIndex(def, ip);
                if (T.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                    continue;
                }
                if (T.toIntern() == .noreturn_type) return false;
                // P4-3：指针跨挂起登记 spill（窄门同不变量：门期指针恒 frame-稳定；槽存指针值，
                // R-head 回载；load/store 物化泛型，类型无关）。
                switch (T.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                    else => return false,
                }
                try spill_edges.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                const gop = try spill_ty_of.getOrPut(gpa, def);
                if (!gop.found_existing) {
                    gop.value_ptr.* = T;
                    try spill_defs.append(gpa, def);
                }
            }
        }
    }

    // plant 范围门（零变异前拒：必须在任何 append/改写前；否则孤儿物料残留 P2 回滚后拒）。
    // multi 门：空挂起拒；混合形（顶层＋嵌套并存）下步；全直／全嵌套本次支持。
    // 逐点 id＝survey 序＋1（R1..RN），与 L1b 段号同源（直线段号＝之前严格挂起点计数）。
    if (survey.yields.items.len == 0) return zTodo(null, "plant-empty-nyi");
    {
        var ztop = false;
        var znest = false;
        for (survey.yields.items) |zy| {
            if (zy.body == 0) ztop = true else znest = true;
        }
        if (ztop and znest) return zTodo(null, "plant-mixed-nyi");
    }
    // 嵌套结构门（零变异前拒；splice 在物料齐后做）：逐点仅 then/else/block/case/else/loop 臂
    // （祖先可含 loop——臂内挂起由现有 splice 接管，回跳在 R 段后重算 cond 语义正确；
    // loop 直体由 block 同形路径接管——载荷皆 ty_pl＋Block，repeat 原位保留，重入只入 R 段；
    // 标量 spill 空（survey 段号下步来；L1b
    // 顶层段号在嵌套形下会误判，先以空断言钉住，误判即响亮拒不进错码）。
    for (survey.yields.items) |zy| {
        if (zy.body == 0) continue;
        const zbi = survey.bodies.items[zy.body];
        switch (zbi.slot) {
            .then_body, .else_body, .block_body, .case_body, .switch_else, .loop_body => {},
            else => return zTodo(null, "plant-slot-nyi"),
        }
        if (spill_edges.items.len != 0) return zTodo(null, "plant-nested-spill-nyi");
    }
    // plant id 表（0=首入口；R1..RN 逐点 survey 序；EXIT/DONE 统一双尾居后）。
    // 此处定义供嵌套边合成与发射共用（直线 ids 列表仍在物料段组装）。
    // 置放域说明：uchunk 恒为真实段号（R 区／merge 后段号相同）；置放差异
    // （R-head 前插 vs 用点前载）由 z_merge_userset 区分，不另设伪段号。
    const zpoint_n: u32 = @intCast(survey.yields.items.len);
    const z_exit_id: u32 = zpoint_n + 1;
    const z_done_id: u32 = zpoint_n + 2;
    // 挂起点→R 号映射（survey 序＋1；直线臂／splice 按 inst 取号）。
    var z_rid_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer z_rid_of.deinit(gpa);
    for (survey.yields.items, 0..) |zy, zk| try z_rid_of.put(gpa, zy.inst, @intCast(zk + 1));
    // yield 值物化门（已澄清§7.11：表面作用域禁悬挂臂外直引，merge-garbage 系 phantom；
    // straight-prefix 带值＋嵌套臂内 R 区用点一律放行（R-head 逐点现载）；嵌套 z_yield 的
    // 容器外直接用点（理论不可达）由合成期边级兜底 plant-nested-yieldval-merge-nyi 响亮拒。
    // merge 用户集（段 1 但居容器外：R-head 不支配，用点前现载；walker 键见发射段）。
    // 嵌套 ret 用户亦入集（ret-splice 现载 triple，R-head 跳过其边）。
    var z_merge_userset: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer z_merge_userset.deinit(gpa);
    // 嵌套 ret 预门（零变异；splice 在 yield splice 后做）：顶层 ret 装配收敛；
    // 非主 then/else/block/try/case/else/loop 臂由 ret-splice 接管（深度无关：首入执行
    // ret→store＋DONE，resume 只入 R 从不回放，indirectbr 出循环 LLVM 合法）；他槽响亮拒。
    {
        const zrtags = sema.air_instructions.items(.tag);
        const zrflat: u32 = @intCast(sema.air_instructions.len);
        var zri: u32 = 0;
        while (zri < zrflat) : (zri += 1) {
            const zrinst: Air.Inst.Index = @enumFromInt(zri);
            const zrtag = zrtags[@intFromEnum(zrinst)];
            if (zrtag != .ret and zrtag != .ret_safe) continue;
            if (pos_of.get(zrinst) != null) continue;
            const zrb = survey.body_of.get(zrinst) orelse return zTodo(null, "plant-ret-orphan-nyi");
            const zrbi = survey.bodies.items[zrb];
            switch (zrbi.slot) {
                .then_body, .else_body, .block_body, .try_body, .case_body, .switch_else, .loop_body => {},
                else => return zTodo(null, "plant-ret-slot-nyi"),
            }
            try z_merge_userset.put(gpa, zrinst, {});
        }
    }
    // 嵌套边合成（逐挂起点；survey 段号：容器前／臂内挂起前＝段 0，臂内挂起后／
    // 容器后＝段 1；L1b 顶层段号在嵌套形下恒 0 误判，此处按体树重判。frame 槽分配
    // 前运行，槽号连续。同 (def,user) 首点认领（去重：merge 用点多径同一 triple 即可）。）
    // 置放：臂内挂起后用点走 R-head（支配成立）；容器后用点入 merge 集（用点前现载）。
    for (survey.yields.items) |zyn| {
        if (zyn.body == 0) continue;
        const zrid = z_rid_of.get(zyn.inst) orelse return zTodo(null, "plant-rid-missing");
        const zbi = survey.bodies.items[zyn.body];
        const zowner = zbi.owner orelse return zTodo(null, "plant-orphan-nyi");
        const zcpos = pos_of.get(zowner) orelse outerTopPos(&survey, &pos_of, zowner) orelse return zTodo(null, "plant-orphan-nyi");
        const zypos: u32 = zyn.pos;
        const zsyn_datas = sema.air_instructions.items(.data);
        const zsyn_tags = sema.air_instructions.items(.tag);
        const zcond = zbi.slot == .then_body or zbi.slot == .else_body;
        // 挂起臂拷贝（后段 append 不动旧内容但借用跨 append 即悬空，先拷贝脱钩）。
        var zarm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zarm.deinit(gpa);
        if (zcond) {
            const zp = zsyn_datas[@intFromEnum(zowner)].pl_op.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zcx = ztmp.extraData(Air.CondBr, zp);
            const zsrc: []const Air.Inst.Index = if (zbi.slot == .then_body)
                @ptrCast(sema.air_extra.items[zcx.end..][0..zcx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[zcx.end + zcx.data.then_body_len ..][0..zcx.data.else_body_len]);
            try zarm.appendSlice(gpa, zsrc);
        } else if (zbi.slot == .case_body or zbi.slot == .switch_else) {
            // switch 臂（helper 快照；loop_switch_br 下步，先响亮拒）。
            if (zsyn_tags[@intFromEnum(zowner)] != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
            try zSwitchArm(sema, zowner, zbi.slot, zbi.aux, &zarm);
        } else {
            const zp = zsyn_datas[@intFromEnum(zowner)].ty_pl.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zbx = ztmp.extraData(Air.Block, zp);
            const zsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zbx.end..][0..zbx.data.body_len]);
            try zarm.appendSlice(gpa, zsrc);
        }
        var zarm_idx: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
        defer zarm_idx.deinit(gpa);
        for (zarm.items, 0..) |ainst, k| try zarm_idx.put(gpa, ainst, @intCast(k));
        // 候选 def：顶层容器前非 TOP＋臂内挂起前非 TOP（挂起点自身排除在外）。
        var zdefs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zdefs.deinit(gpa);
        for (orig_body.items) |dinst| {
            const dp = pos_of.get(dinst) orelse continue;
            if (dp >= zcpos) continue;
            if (isSegTop(zsyn_tags[@intFromEnum(dinst)])) continue;
            if (zsyn_tags[@intFromEnum(dinst)] == .alloc) continue; // var 帧化，非 SSA def
            try zdefs.append(gpa, dinst);
        }
        for (zarm.items, 0..) |dinst, k| {
            if (k >= zypos) break;
            if (isSegTop(zsyn_tags[@intFromEnum(dinst)])) continue;
            if (zsyn_tags[@intFromEnum(dinst)] == .alloc) continue; // var 帧化，非 SSA def
            try zdefs.append(gpa, dinst);
        }
        var zsyn_walker = RefWalker{ .sema = sema };
        const zsyn_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const zflat_len: u32 = @intCast(sema.air_instructions.len);
        for (zdefs.items) |def| {
            var zui: u32 = 0;
            while (zui < zflat_len) : (zui += 1) {
                const zuser: Air.Inst.Index = @enumFromInt(zui);
                if (zuser == def) continue;
                const zr = try zsyn_walker.visit(zuser, .{ .find = def });
                if (!zr.ok) return zTodo(null, "plant-nested-walk-nyi");
                if (!zr.found) continue;
                // 用点分段：臂内挂起后＝R 区；顶层容器后＝merge；其余（臂内挂起前／
                // 顶层容器前／容器自身／同容器他处）皆首项序，无跨挂起。
                var zcross = false;
                var zmerge = false;
                if (zarm_idx.get(zuser)) |zap| {
                    if (zap > zypos) zcross = true;
                } else if (pos_of.get(zuser)) |zup| {
                    if (zup > zcpos) {
                        zcross = true;
                        zmerge = true;
                    }
                } else if (outerTopPos(&survey, &pos_of, zuser)) |zop| {
                    if (zop != zcpos) return zTodo(null, "plant-nested-use-nyi");
                } else return zTodo(null, "plant-nested-use-nyi");
                if (!zcross) continue;
                // L1b 同谓词（void／noreturn／非标量从严拒；指针聚合等下步）。
                const zT = zsyn_air.typeOfIndex(def, ip);
                if (zT.toIntern() == .void_type) return zTodo(null, "plant-nested-void-nyi");
                if (zT.toIntern() == .noreturn_type) return zTodo(null, "plant-nested-noret-nyi");
                switch (zT.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set => {},
                    else => {
                        log.debug("leaf {} nested scalar-nyi: def=%{} tag={s} user=%{} tag={s}", .{ func_index, @intFromEnum(def), @tagName(zsyn_tags[@intFromEnum(def)]), @intFromEnum(zuser), @tagName(zsyn_tags[@intFromEnum(zuser)]) });
                        return zTodo(null, "plant-nested-scalar-nyi");
                    },
                }
                // 去重：同 (def,user) 首点认领（merge 用点多径同一 triple；R 区用点
                // 天然单归属，他点分类必为首项序跳过）。
                var zdup = false;
                for (spill_edges.items) |ze| {
                    if (ze.def == def and ze.user == zuser) {
                        zdup = true;
                        break;
                    }
                }
                if (zdup) continue;
                // 悬挂臂外直接用点兜底（表面作用域禁直引，合式 AIR 罕见）：嵌套 z_yield
                // 的值被容器外用点直引→未悬挂路径读未物化槽＝静默垃圾，响亮拒。
                // straight-prefix yield（pos_of 有位）不受限：直线无条件悬挂先行，
                // 首入必经其 R-head 物化，merge-load 恒有效。
                if (zmerge and zsyn_tags[@intFromEnum(def)] == .z_yield and pos_of.get(def) == null)
                    return zTodo(null, "plant-nested-yieldval-merge-nyi");
                try spill_edges.append(gpa, .{ .def = def, .user = zuser, .uchunk = zrid });
                if (zmerge) try z_merge_userset.put(gpa, zuser, {});
                const zgop = try spill_ty_of.getOrPut(gpa, def);
                if (!zgop.found_existing) {
                    zgop.value_ptr.* = zT;
                    try spill_defs.append(gpa, def);
                }
            }
        }
        // 挂起点自身的值用户（L1b 只见顶层 def，嵌套 yield 自身无人分类，此处补齐——
        // if-expr 的 br-operand／var 的 store 皆此类，不补则悬空消费标记（P2 断言点火回滚））。
        // void→void_users 改写；noreturn／零位宽响亮拒（L1b 同谓词）；其余登记槽位＋边
        // （不走标量门——ResumeArg 可为任意有位宽类型，L1b 同款）；
        // 臂内挂起后＝R 区（R-head 现载＋ymat 物化）；顶层容器后＝merge（嵌套 yield 直引
        // 容器外理论不可达，响亮拒）；其余（挂起前／容器前／他处）皆首项序，跳过。
        {
            const zYT = zsyn_air.typeOfIndex(zyn.inst, ip);
            var zyui: u32 = 0;
            while (zyui < zflat_len) : (zyui += 1) {
                const zyuser: Air.Inst.Index = @enumFromInt(zyui);
                if (zyuser == zyn.inst) continue;
                const zyr = try zsyn_walker.visit(zyuser, .{ .find = zyn.inst });
                if (!zyr.ok) return zTodo(null, "plant-nested-walk-nyi");
                if (!zyr.found) continue;
                var zycross = false;
                var zymerge = false;
                if (zarm_idx.get(zyuser)) |zyap| {
                    if (zyap > zypos) zycross = true;
                } else if (pos_of.get(zyuser)) |zyup| {
                    if (zyup > zcpos) {
                        zycross = true;
                        zymerge = true;
                    }
                } else if (outerTopPos(&survey, &pos_of, zyuser)) |zyop| {
                    if (zyop != zcpos) return zTodo(null, "plant-nested-use-nyi");
                } else return zTodo(null, "plant-nested-use-nyi");
                if (!zycross) continue;
                if (zYT.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = zyn.inst, .user = zyuser, .uchunk = zrid });
                    continue;
                }
                if (zYT.toIntern() == .noreturn_type) return zTodo(null, "plant-nested-noret-nyi");
                // 零位宽同上（L1b 同路，嵌套臂内 R 区现载亦直通）。
                if (zymerge) return zTodo(null, "plant-nested-yieldval-merge-nyi");
                var zy_dup = false;
                for (spill_edges.items) |ze| {
                    if (ze.def == zyn.inst and ze.user == zyuser) {
                        zy_dup = true;
                        break;
                    }
                }
                if (zy_dup) continue;
                try spill_edges.append(gpa, .{ .def = zyn.inst, .user = zyuser, .uchunk = zrid });
                const zygop = try spill_ty_of.getOrPut(gpa, zyn.inst);
                if (!zygop.found_existing) {
                    zygop.value_ptr.* = zYT;
                    try spill_defs.append(gpa, zyn.inst);
                    try yield_defs.put(gpa, zyn.inst, {});
                }
            }
        }
        log.debug("leaf {} nested spill: defs={} edges={} merge={}", .{ func_index, zdefs.items.len, spill_edges.items.len, z_merge_userset.count() });
    }
    // resume 语义（已澄清，无门）：每次重入（首调/resume）都从函数头执行，
    // prologue（casted/pc_ptr/base/param-loads/result）恒重算＋dispatch 再跳 R——
    // 故 prologue 值全路径有效（param 跨挂起用、非 void R 的 result store 皆合法；
    // l2b-r-done 实证：resume 项重跑 prologue 后 result 写入正确）。
    // 唯段内 def（如 seg0 算术值）跨段用系垃圾，必须走 frame（即 spill 门）。
    // R-head 的 rcasted/rpc/rfp 重派生系冗余（prologue 值本有效），留待 phase-2 清理。

    // frame 类型：tuple {pc: u32, p0.., s0..}（param 类型取自 .arg 自描述；
    // L1b spill 槽尾部追加（field = 1 + n_users + k）；L2 store 侧同谓词同序闭环。
    var frame_types: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer frame_types.deinit(gpa);
    var frame_values: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer frame_values.deinit(gpa);
    try frame_types.append(gpa, .u32_type);
    try frame_values.append(gpa, .none);
    {
        const datas_now = sema.air_instructions.items(.data);
        for (user_args.items) |ainst| {
            try frame_types.append(gpa, datas_now[@intFromEnum(ainst)].arg.ty.toType().toIntern());
            try frame_values.append(gpa, .none);
        }
    }
    // plant var 帧化：alloc 槽（frame 固定区，spill 槽之前；槽指针 entry 派生）。
    var alloc_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer alloc_slot_of.deinit(gpa);
    for (alloc_defs.items) |ad| {
        const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ad)].ty.childType(zcu);
        try frame_types.append(gpa, a_ty.toIntern());
        try frame_values.append(gpa, .none);
        try alloc_slot_of.put(gpa, ad, @intCast(frame_types.items.len - 1));
    }
    for (spill_defs.items) |d| {
        try frame_types.append(gpa, spill_ty_of.get(d).?.toIntern());
        try frame_values.append(gpa, .none);
        try spill_slot_of.put(gpa, d, @intCast(frame_types.items.len - 1));
    }
    const frame_ty: Type = .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
        .types = frame_types.items,
        .values = frame_values.items,
    }));
    const frame_ptr_ty = try pt.singleMutPtrType(frame_ty);
    const frame_ptr_ref = Air.internedToRef(frame_ptr_ty.toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());

    var lw = LowerWriter{ .sema = sema };

    // prologue 合成：地址类（bitcast/field_ptr/base）提升顶层
    // （LLVM 支配承重：entry def 支配全函数，跨块引用合法）；
    // 每次必经 dispatch（load/intcast/add/indirectbr）留 entry 块内。
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_ref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    // param loads（顶层一次性；params 不可变，resume 重载无害；去 liveness 后无条件合成——
    // 死 load 由 LLVM DCE 兜底，省整轮全 AIR find 扫描；comp 侧本就无条件，同构）。
    var param_loads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer param_loads.deinit(gpa);
    {
        var walker = RefWalker{ .sema = sema };
        for (user_args.items, 0..) |ainst, pi| {
            const field: u32 = @intCast(pi + 1);
            const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ainst)].arg.ty.toType();
            const a_ref = Air.internedToRef(a_ty.toIntern());
            const a_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(a_ty)).toIntern());
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = a_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = a_ref, .operand = fp.toRef(),
            } } });
            try param_loads.append(gpa, fp);
            try param_loads.append(gpa, ld);
            // uses 改写 arg→load（全 flat 扫描；walker 内禁 append，切片稳定）。
            var j: u32 = 0;
            const flat_len2: u32 = @intCast(sema.air_instructions.len);
            while (j < flat_len2) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == ainst) continue;
                const r = try walker.visit(user, .{ .replace = .{ .old = ainst, .new = ld.toRef() } });
                if (!r.ok) return false;
            }
        }
    }
    // 非 void R：result 指针预合成（主 body 顶层；ABI 承重：resume 重调参数位 undef，
    // 跨挂起值须走帧，result_ptr entry 一次派生持久有效）。
    // unwrap result_arg(?*anyopaque) → *anyopaque → bitcast *R。
    var result_ptr_ref: ?Air.Inst.Ref = null;
    var result_ptr_insts: [2]Air.Inst.Index = undefined;
    if (r_ty != .void_type) {
        const opt_any = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = result_arg.toRef(),
        } } });
        const res_cast = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(Type.fromInterned(r_ty))).toIntern()),
            .operand = opt_any.toRef(),
        } } });
        result_ptr_ref = res_cast.toRef();
        result_ptr_insts = .{ opt_any, res_cast };
    }
    // L2c-yield 物化（resume_mat）：plantEmitRHead 内 R-head 现载（见 ZYieldMat）。
    // dispatch 物料（pc load/intcast/add）：plant 下 entry 块内重建（见下步装配）。

    // z-pass plant-label 发射（A3；最小直线形先行，嵌套随后）：挂起点原地展开。
    // 布局（主 body 顶层序列，原序）：
    //   [透传保留] prologue(casted/pc_ptr/base/param_loads/result)
    //   entry: [pc load, intcast, add, z_indirectbr(target,[0,R1..]), z_label(0)]
    //   orig_body 原样（z_yield 原位展开为挂起序列；ret 原位展开为完成序列）
    //   tail: [z_label(EXIT) 统一挂起出口, ret.yielded]
    // 挂起序列（z_yield 处，就地替换 1 条为 N 条；master zirZYield 三段式：
    // suspend-store → indirect_jump(exit) → label l_k）：
    //   [z_labeladdr(R)取址, sub(R-base), trunc u32, store pc, z_br(exit)]
    //   ＋其后 [z_label(R)标定]（R 体即其后原指令不动＋loads 前插）。
    // 设计依据（master G3 定论：挂起动作绝不能以 ret 结尾——ret 终结函数，
    // 后续 R 体／统一尾无处可落；须经 EXIT 统一尾返回。yield 尾重载多余，
    // resume 经 entry dispatch 重进）。
    // R 标定（z_label(R)）：紧跟挂起 z_br 后（LLVM continue 规则进 R 的 BB）。
    // 完成序列（ret 处，就地展开）：[result store?, ret.done]（尾单 ret，真终结）。
    // 统一出口 tail：[z_label(EXIT), ret.yielded]（master lyield 同构；挂起跳此返回）.
    // spill：def 紧跟 store（D 支配 S 形＝直线体全部；三档一般形随嵌套来）；
    // R 用点改写为 R-head loads（walker 改写，全部 append 结束后）。
    // 主序列装配：R id 分配（0=首入口，挂起点逐个取号）＋prologue＋entry＋orig 原样
    // ＋z_yield/ret 原位展开＋walker 改写。
    // （plant 范围门已前移至 L1b 后零变异区，见上。挂起点逐点号见 z_rid_of。）
    // R/EXIT/DONE id 见结构门后定义（嵌套合成共用）；此处组装跳转目标表
    // [0, R1..RN, EXIT, DONE]（逐点号与 z_rid_of 同源 survey 序＋1）。
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    try ids.append(gpa, 0);
    for (survey.yields.items, 0..) |_, zk| try ids.append(gpa, @intCast(zk + 1));
    try ids.appendSlice(gpa, &.{ z_exit_id, z_done_id });
    // spill 物料（plant 版：store 紧跟 def，load 前插 R 标定后；key=(def,rid))。
    // L2c-yield（z_yield 值跨挂起）：def 时无值可存（resume 值到达于 resume 时），故跳过
    // store 预物化；R-head 内 Task→frame 装载（见 plantEmitRHead），z_load_of 由 R-head
    // 现载回填（guard 对 yield_defs 放行）。
    var z_store_mat: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_store_mat.deinit(gpa);
    var z_load_of: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_load_of.deinit(gpa);
    // merge 置放键（(user,def)→用点前现载 load；同一 user 多 def 各一键，各一 triple）。
    var z_merge_ld: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_merge_ld.deinit(gpa);
    // R-head 置放键（(user,def)→本 R 现载 load；同 def 跨段多边各自精确，
    // z_load_of 按 def 末写覆盖会致前段用点误链后段 load（use-before-def），见 yieldval-multi 案）。
    var z_r_ld: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_r_ld.deinit(gpa);
    for (spill_defs.items) |d| {
        if (yield_defs.contains(d)) continue; // yield 边 def 时无值，store 预物化跳过（R-head 现载）。
        const T = spill_ty_of.get(d).?;
        const field = spill_slot_of.get(d).?;
        const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
        const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = sfp.toRef(), .rhs = d.toRef(),
        } } });
        try z_store_mat.put(gpa, d, .{ .fp = sfp, .ld = sst });
        const t_ref = Air.internedToRef(T.toIntern());
        const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = t_ref, .operand = lfp.toRef(),
        } } });
        try z_load_of.put(gpa, d, .{ .fp = lfp, .ld = lld });
    }
    // entry 物料：pc load/intcast/add（entry 区内，主 body 头部 linear 段；
    // 首入 fall-through 执行，dispatch 后 indirectbr 跳走——后段只经 dispatch 进入）。
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pc_ptr_idx.toRef(),
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    // base 取址（entry dispatch 加数；标定由首条 z_label(0) 落定，见装配）。
    const z_base_addr = try lw.appendZLabelAddr(0, usize_ref);
    // 主序列装配：prologue 件＋entry 区＋orig 原位展开。
    // 挂起序列物料按站点现合成（R 取址 sub/trunc/store 逐点各一套：R 号不同；
    // 标定 z_label(R)在挂起序列后落定——取址/标定分离：前向引用合法，BB 懒建）。
    // base 自举：取址 z_labeladdr(0) 的值恒为首标定地址——首标定 z_label(0) 紧跟其后
    // 落定同一 BB（自举，无需预建；master label_addr 前向引用同款）。
    // 嵌套挂起点 splice（逐点；同臂多点按 pos 降序——先扩后点，原下标不移；
    // 异臂互不干扰；每轮重读 owner payload。臂内原地展开，容器结构不动。）
    // dual 首形：then/else 臂各 [.., z_yield, ..] → [.., seq, z_label(Rk), ..]。
    // 旧臂先拷贝脱钩（extra 只读借用；后续 append 可能重分配）；新 payload 回指
    // owner（append 后重取 data 切片，防 tags/extra 重分配悬空）。
    var znest: std.ArrayListUnmanaged(CfgSurvey.YieldSite) = .empty;
    defer znest.deinit(gpa);
    for (survey.yields.items) |zyn| {
        if (zyn.body == 0) continue;
        try znest.append(gpa, zyn);
    }
    std.mem.sort(CfgSurvey.YieldSite, znest.items, {}, struct {
        fn lt(_: void, a: CfgSurvey.YieldSite, b: CfgSurvey.YieldSite) bool {
            return a.pos > b.pos;
        }
    }.lt);
    for (znest.items) |zny| {
        const zrid = z_rid_of.get(zny.inst) orelse return zTodo(null, "plant-rid-missing");
        const zbi = survey.bodies.items[zny.body];
        const zowner = zbi.owner orelse return zTodo(null, "plant-orphan-nyi");
        const zotag = sema.air_instructions.items(.tag)[@intFromEnum(zowner)];
        const zcond = zbi.slot == .then_body or zbi.slot == .else_body;
        const zsw = zbi.slot == .case_body or zbi.slot == .switch_else;
        if (zcond and zotag != .cond_br) return zTodo(null, "plant-arm-mismatch");
        if (zbi.slot == .block_body and zotag != .block) return zTodo(null, "plant-arm-mismatch");
        if (zbi.slot == .loop_body and zotag != .loop) return zTodo(null, "plant-arm-mismatch");
        if (zsw and zotag != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
        if (!zcond and zbi.slot != .block_body and zbi.slot != .loop_body and !zsw) return zTodo(null, "plant-arm-mismatch");
        var zold_then: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_then.deinit(gpa);
        var zold_else: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_else.deinit(gpa);
        var zold_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_body.deinit(gpa);
        var zold_sw: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_sw.deinit(gpa);
        var zhints: Air.CondBr.BranchHints = .{};
        if (zcond) {
            const zp = sema.air_instructions.items(.data)[@intFromEnum(zowner)].pl_op.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zcx = ztmp.extraData(Air.CondBr, zp);
            zhints = zcx.data.branch_hints;
            const zthen: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zcx.end..][0..zcx.data.then_body_len]);
            const zelse: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zcx.end + zcx.data.then_body_len ..][0..zcx.data.else_body_len]);
            try zold_then.appendSlice(gpa, zthen);
            try zold_else.appendSlice(gpa, zelse);
        } else if (zsw) {
            try zSwitchArm(sema, zowner, zbi.slot, zbi.aux, &zold_sw);
        } else {
            const zp = sema.air_instructions.items(.data)[@intFromEnum(zowner)].ty_pl.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zbx = ztmp.extraData(Air.Block, zp);
            const zmar: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zbx.end..][0..zbx.data.body_len]);
            try zold_body.appendSlice(gpa, zmar);
        }
        // 挂起序列现合成（逐点各一套：R 号不同；定义点落臂内，先于使用点）。
        const z_raddr = try lw.appendZLabelAddr(zrid, usize_ref);
        const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = z_off.toRef(),
        } } });
        const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pc_ptr_idx.toRef(), .rhs = z_off32.toRef(),
        } } });
        // P4-station-0：R 臂出口静态直跳（exit 恒标定；labeladdr＋indirectbr 退役）。
        const z_exit = try lw.appendZBr(z_exit_id);
        const z_rmark = try lw.appendZLabel(zrid);
        const zypos: usize = zny.pos;
        var znew_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer znew_arm.deinit(gpa);
        // 臂源选择（三槽共用中段）：cond 取其一；block/loop 单体（loop 载荷与 block 同形）；switch 经 helper 快照。
        const ztgt = if (zcond) (if (zbi.slot == .then_body) &zold_then else &zold_else) else if (zbi.slot == .block_body or zbi.slot == .loop_body) &zold_body else &zold_sw;
        if (zypos >= ztgt.items.len or ztgt.items[zypos] != zny.inst) return zTodo(null, "plant-arm-mismatch");
        // 臂内挂起前 def 的 store 就地跟（顶层 def 由装配 else 臂处理）；
        // .alloc 跳过（帧化残留死指令，顶层装配同款；位置会计走原臂序不受影响）。
        for (ztgt.items[0..zypos]) |zainst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zainst)] == .alloc) continue;
            try znew_arm.append(gpa, zainst);
            if (z_store_mat.get(zainst)) |zm| try znew_arm.appendSlice(gpa, &.{ zm.fp, zm.ld });
        }
        try znew_arm.appendSlice(gpa, &.{ z_raddr, z_off, z_off32, z_st, z_exit, z_rmark });
        // R-head loads 共用发射（R 区用点；merge 集用户跳过，走用点前现载）。
        const zymat: ?ZYieldMat = zYieldMatOf(&yield_defs, task_ty_opt, zny.inst, task_arg.toRef());
        if (!try plantEmitRHead(pt, sema, &lw, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc, &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_of, &z_merge_userset, zrid, &znew_arm, zymat, &yield_defs, &z_r_ld)) return false;
        for (ztgt.items[zypos + 1 ..]) |zainst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zainst)] == .alloc) continue;
            try znew_arm.append(gpa, zainst);
        }
        // 回写（三槽）：cond 双臂重组；block 单体；switch 全量重建（helper）。
        if (zcond) {
            const zin_then = zbi.slot == .then_body;
            const znew_pay = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (zin_then) znew_arm.items.len else zold_then.items.len),
                .else_body_len = @intCast(if (zin_then) zold_else.items.len else znew_arm.items.len),
                .branch_hints = zhints,
            });
            const zother = if (zin_then) zold_else.items else zold_then.items;
            try sema.air_extra.ensureUnusedCapacity(gpa, znew_arm.items.len + zother.len);
            if (zin_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zother));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zother));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
            }
            sema.air_instructions.items(.data)[@intFromEnum(zowner)].pl_op.payload = znew_pay;
        } else if (zbi.slot == .block_body or zbi.slot == .loop_body) {
            const znew_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(znew_arm.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, znew_arm.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
            sema.air_instructions.items(.data)[@intFromEnum(zowner)].ty_pl.payload = znew_pay;
        } else {
            try zSwitchRewrite(sema, zowner, zbi.slot, zbi.aux, znew_arm.items);
        }
        log.debug("leaf {} nested splice: body{} slot={s} pos={} rid={}", .{ func_index, zny.body, @tagName(zbi.slot), zny.pos, zrid });
    }
    // 嵌套 ret 收敛（所有非主 then/else/block/try/case/else/loop 臂直系 ret→[store?, 跳 DONE]；
    // ret≡带值完成，首项/resume 皆然——resume 只入 R 段，从不回放他臂。操作数跨挂起
    // 则现载 triple（merge 键复用，支配恒成立）；yield splice 后重读臂体，ord 无关。）
    for (survey.bodies.items, 0..) |zrb, zrbi| {
        if (zrbi == 0) continue;
        const zrcond = zrb.slot == .then_body or zrb.slot == .else_body;
        if (!zrcond and zrb.slot != .block_body and zrb.slot != .loop_body and zrb.slot != .try_body and zrb.slot != .case_body and zrb.slot != .switch_else) continue; // 他槽预门已拒；无 ret 则无事
        const zrowner = zrb.owner orelse return zTodo(null, "plant-ret-orphan-nyi");
        var zrarm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zrarm.deinit(gpa);
        if (zrcond) {
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrcx = zrtmp.extraData(Air.CondBr, zrp);
            const zrsrc: []const Air.Inst.Index = if (zrb.slot == .then_body)
                @ptrCast(sema.air_extra.items[zrcx.end..][0..zrcx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[zrcx.end + zrcx.data.then_body_len ..][0..zrcx.data.else_body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        } else if (zrb.slot == .try_body) {
            // try 臂（Sema 错误路径：try_body 恒为错误返回段，用户挂起永不落此——
            // ret 操作数为臂内错误值，同臂线性支配，原样 store；payload 须保 operand）。
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrbx = zrtmp.extraData(Air.Try, zrp.payload);
            const zrsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zrbx.end..][0..zrbx.data.body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        } else if (zrb.slot == .case_body or zrb.slot == .switch_else) {
            // switch 臂（helper 快照；loop_switch_br 下步，先响亮拒）。
            const zrtag = sema.air_instructions.items(.tag)[@intFromEnum(zrowner)];
            if (zrtag != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
            try zSwitchArm(sema, zrowner, zrb.slot, zrb.aux, &zrarm);
        } else {
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].ty_pl.payload;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrbx = zrtmp.extraData(Air.Block, zrp);
            const zrsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zrbx.end..][0..zrbx.data.body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        }
        var zrhas = false;
        for (zrarm.items) |zrainst| {
            const zrt = sema.air_instructions.items(.tag)[@intFromEnum(zrainst)];
            if (zrt == .ret or zrt == .ret_safe) {
                zrhas = true;
                break;
            }
        }
        if (!zrhas) continue;
        var zrnew: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zrnew.deinit(gpa);
        for (zrarm.items) |zrainst| {
            const zrt = sema.air_instructions.items(.tag)[@intFromEnum(zrainst)];
            if (zrt == .alloc) continue; // 帧化残留死指令，跳过（顶层装配同款）。
            if (zrt != .ret and zrt != .ret_safe) {
                try zrnew.append(gpa, zrainst);
                continue;
            }
            // 操作数决议：跨挂起边现载 triple（merge 键；walker 复用），否则原样
            // （同臂线性支配／首项序——resume 从不回放非 R 段）。
            var zrref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zrainst)].un_op;
            for (spill_edges.items) |zre| {
                if (zre.user != zrainst) continue;
                const zrmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zre.def);
                try zrnew.appendSlice(gpa, &.{ zrmm.fp, zrmm.ld });
                try z_merge_ld.put(gpa, .{ .user = zre.user, .def = zre.def }, zrmm.ld);
                zrref = zrmm.ld.toRef();
            }
            if (result_ptr_ref) |zrrp| {
                const zrstore = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = zrrp, .rhs = zrref,
                } } });
                try zrnew.append(gpa, zrstore);
            }
            // P4-station-2a：R-done 收敛静态直跳 DONE（labeladdr＋indirectbr 退役）。
            const zrdone_jump = try lw.appendZBr(z_done_id);
            try zrnew.append(gpa, zrdone_jump);
        }
        if (zrcond) {
            const zrin_then = zrb.slot == .then_body;
            // 重读对端臂（yield splice 可能已改写同 owner 另一臂；内容现取）。
            const zrp2 = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload;
            const zrtmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrcx2 = zrtmp2.extraData(Air.CondBr, zrp2);
            var zrother: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer zrother.deinit(gpa);
            const zrosrc: []const Air.Inst.Index = if (zrin_then)
                @ptrCast(sema.air_extra.items[zrcx2.end + zrcx2.data.then_body_len ..][0..zrcx2.data.else_body_len])
            else
                @ptrCast(sema.air_extra.items[zrcx2.end..][0..zrcx2.data.then_body_len]);
            try zrother.appendSlice(gpa, zrosrc);
            const zrnew_pay = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (zrin_then) zrnew.items.len else zrother.items.len),
                .else_body_len = @intCast(if (zrin_then) zrother.items.len else zrnew.items.len),
                .branch_hints = zrcx2.data.branch_hints,
            });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len + zrother.items.len);
            if (zrin_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrother.items));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrother.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            }
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload = zrnew_pay;
        } else if (zrb.slot == .try_body) {
            // try 回写（operand 原样保留；body 换收敛后序列）。
            const zrp3 = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op;
            const zrnew_pay = try sema.addExtra(Air.Try{ .body_len = @intCast(zrnew.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op = .{ .operand = zrp3.operand, .payload = zrnew_pay };
        } else if (zrb.slot == .case_body or zrb.slot == .switch_else) {
            // switch 回写（helper 全量重建；yield splice 可能已改写同 owner 他臂，重建读现载荷）。
            try zSwitchRewrite(sema, zrowner, zrb.slot, zrb.aux, zrnew.items);
        } else {
            const zrnew_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(zrnew.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].ty_pl.payload = zrnew_pay;
        }
        log.debug("leaf {} nested ret: body{} slot={s}", .{ func_index, zrbi, @tagName(zrb.slot) });
    }
    // 主 body 装配（orig 原序；z_yield 原位展开为挂起序列；ret 原位展开为完成序列；
    // spill store 紧跟 def；R-head loads 前插 R 标定后）。
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    // 透传保留（args/dbg/err_trace 留主 body；comp 同款 top_kept 纪律）。
    for (orig_body.items) |inst| {
        const atag = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        switch (atag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            else => {},
        }
    }
    // prologue 先落（dispatch 加数 base=labeladdr(0) 前向引用，标定在 dispatch 后落定；
    // master 同构：entry dispatch 跳 [l0,R..]，l0 即 dispatch 后的首段标定——dispatch
    // 是终结器，其后必须是标定（否则直行体被排进已终结块，LLVM no-BB）。首入经
    // dispatch 跳 l0（pc=0），resume 跳 R；无 fall-through。）
    const z_entry_lbl = try lw.appendZLabel(0);
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    try z_main.appendSlice(gpa, param_loads.items);
    if (result_ptr_ref != null) try z_main.appendSlice(gpa, &result_ptr_insts);
    // plant var 帧化：alloc 槽指针（entry 派生——casted 支配全函数；frame 持久内存，
    // 跨 resume 存活；装配跳过 alloc 原指令，walker 全换本指针）。
    var alloc_ptr_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty;
    defer alloc_ptr_of.deinit(gpa);
    for (alloc_defs.items) |ad| {
        const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ad)].ty;
        const a_ref = Air.internedToRef(a_ty.toIntern());
        const field = alloc_slot_of.get(ad).?;
        const ap = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = a_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        try z_main.append(gpa, ap);
        try alloc_ptr_of.put(gpa, ad, ap);
    }
    // entry 区：[pc load, intcast, add, indirectbr]（dispatch；其后紧跟首标定 l0）。
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, z_entry_lbl);
    // orig 原位展开（直线挂起点逐点：号按 z_rid_of，链现合成）。
    for (orig_body.items) |inst| {
        const atag = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        switch (atag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => continue, // 已透传
            .alloc => continue, // plant var 帧化：原指令删除，用户改指 entry 派生槽指针
            .z_yield => {
                const zrid = z_rid_of.get(inst) orelse return zTodo(null, "plant-yield-mismatch");
                // 挂起链现合成（逐点各一套：R 号不同；定义点先于使用点落主 body）。
                const z_raddr = try lw.appendZLabelAddr(zrid, usize_ref);
                const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                    .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
                } } });
                const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                    .ty = u32_ref, .operand = z_off.toRef(),
                } } });
                const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pc_ptr_idx.toRef(), .rhs = z_off32.toRef(),
                } } });
                // 统一挂起出口（master lyield 同构——挂起存 pc 后跳统一尾返回）。
                // P4-station-0：直线形 R 出口静态直跳（同上）。
                const z_exit = try lw.appendZBr(z_exit_id);
                try z_main.appendSlice(gpa, &.{ z_raddr, z_off, z_off32, z_st, z_exit });
                // R 标定落定（z_br 后同 body 后续；LLVM continue 规则进 R 的 BB）。
                const z_rmark = try lw.appendZLabel(zrid);
                try z_main.append(gpa, z_rmark);
                // R-head loads 共用发射（见 plantEmitRHead；直线形 merge 集恒空）。
                const zymat: ?ZYieldMat = zYieldMatOf(&yield_defs, task_ty_opt, inst, task_arg.toRef());
                if (!try plantEmitRHead(pt, sema, &lw, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc, &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_of, &z_merge_userset, zrid, &z_main, zymat, &yield_defs, &z_r_ld)) return false;
            },
            .ret, .ret_safe => {
                // 完成序列：result store（非 void R）＋间接跳完成（ret 只留主 body 尾单条；
                // master analyzeRet 同构：ret 前先 indirect_jump 到 ldone，再落标定 ret）。
                // ret 直引 spill def（`return x` 形）：merge triple 先行，store 用新 ref
                //（walker 只改 ret 自身操作数，拷贝出的 res_store 须同步新键，否则悬空旧 def）。
                var zret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(inst)].un_op;
                for (spill_edges.items) |zme| {
                    if (zme.user != inst) continue;
                    if (z_merge_userset.contains(zme.user)) {
                        const zmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zme.def);
                        try z_main.appendSlice(gpa, &.{ zmm.fp, zmm.ld });
                        try z_merge_ld.put(gpa, .{ .user = zme.user, .def = zme.def }, zmm.ld);
                        zret_ref = zmm.ld.toRef();
                    } else if (z_r_ld.get(.{ .user = inst, .def = zme.def })) |zrld| {
                        // R 区边（`return x` 直引跨挂起值）：R-head 现载已落主 body（yield 先于
                        // ret 装配，plantEmitRHead 先行），直接同步新键；miss 即同段操作数，原样合法。
                        zret_ref = zrld.toRef();
                    }
                }
                if (result_ptr_ref) |rp| {
                    const res_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = rp, .rhs = zret_ref,
                    } } });
                    try z_main.append(gpa, res_store);
                }
                // P4-station-2a：done 静态直跳（定义点先于使用点；ldone 标定见尾）。
                const z_done_jump = try lw.appendZBr(z_done_id);
                try z_main.append(gpa, z_done_jump);
            },
            else => {
                // merge 置放（merge 集用点：用点前现载；同一 user 多 def 各一 triple）。
                for (spill_edges.items) |zme| {
                    if (zme.user != inst) continue;
                    if (!z_merge_userset.contains(zme.user)) continue;
                    const zmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zme.def);
                    try z_main.appendSlice(gpa, &.{ zmm.fp, zmm.ld });
                    try z_merge_ld.put(gpa, .{ .user = zme.user, .def = zme.def }, zmm.ld);
                }
                // 统一出口 tail 恒居尾（顶层 cond/switch/loop 后不断行——LLVM
                // genBody 已放宽截断器判据，cursor 恒在已终结臂尾）。
                try z_main.append(gpa, inst);
                // spill store 紧跟 def（D 支配 S 形＝直线体全部）。
                if (z_store_mat.get(inst)) |m| try z_main.appendSlice(gpa, &.{ m.fp, m.ld });
            },
        }
    }
    // 统一出口 tail（主 body 尾；真终结）：DONE 在前——fall-off（未挂起即完成；
    // void 隐式返回／控制尾直通）即 done，语义恒对；非 void 缺 return 系上游非法，
    // 到不了此处。[z_label(DONE), ret.done] 完成唯一返回点；[z_label(EXIT),
    // ret.yielded] 挂起唯一返回点（master ldone/lyield 双尾同构，序换不影响跳转）。
    const z_done_lbl = try lw.appendZLabel(z_done_id);
    const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const z_exit_lbl = try lw.appendZLabel(z_exit_id);
    const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
    try lw.setMainBody(z_main.items);
    // walker 改写（全部 append 已结束，切片稳定）：void 边→void_value；
    // spill 边→R-head load；param 改写窄门前已做（arg→load）。
    {
        var walker2 = RefWalker{ .sema = sema };
        for (void_users.items) |e| {
            const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = .void_value } });
            if (!r.ok) return false;
        }
        for (spill_edges.items) |e| {
            // merge 键优先（用点前现载 triple；同一 user 多 def 各键各值）。
            if (z_merge_ld.get(.{ .user = e.user, .def = e.def })) |zmld| {
                const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = zmld.toRef() } });
                if (!r.ok) return false;
                continue;
            }
            // R-head 键次之（同 def 跨段多边各自精确；z_load_of 末写覆盖不可用，见上）。
            if (z_r_ld.get(.{ .user = e.user, .def = e.def })) |zrld| {
                const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = zrld.toRef() } });
                if (!r.ok) return false;
                continue;
            }
            return false; // R 区边必经 R-head 现载；到此即漏装配，干净拒（理论不可达）。
        }
        // plant var 帧化：alloc 用户全换 entry 派生槽指针（alloc 指令已不在任何 body）。
        for (alloc_defs.items) |ad| {
            const ap = alloc_ptr_of.get(ad).?;
            const a_flat: u32 = @intCast(sema.air_instructions.len);
            var a_i: u32 = 0;
            while (a_i < a_flat) : (a_i += 1) {
                const au: Air.Inst.Index = @enumFromInt(a_i);
                if (au == ad) continue;
                const ar = try walker2.visit(au, .{ .find = ad });
                if (!ar.ok) {
                    log.debug("leaf {} alloc-walk-nyi: alloc=%{} user=%{} tag={s}", .{ func_index, @intFromEnum(ad), @intFromEnum(au), @tagName(sema.air_instructions.items(.tag)[@intFromEnum(au)]) });
                    return false;
                }
                if (!ar.found) continue;
                const rr = try walker2.visit(au, .{ .replace = .{ .old = ad, .new = ap.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }

    // frame 类型登记（L2a spawn／compositor 内联子帧用；callee 未登记则调用方跳过）。
    // func＋owner_nav 双 key（与 z_fn_user_ret_types 同；body 期可能从任一路径查）。
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }

    log.debug("leaf {} lowered: plant-ok", .{func_index});
    return true;
}

/// compositor 子调用合成（callee＋用户实参 owned＋隐藏三件套；形参与 inner 同源）。
fn compChildCall(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    callee: Air.Inst.Ref,
    users: []const Air.Inst.Ref,
    task_r: Air.Inst.Ref,
    child_r: Air.Inst.Ref,
    null_r: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    const gpa = pt.zcu.gpa;
    const n_new: usize = users.len + z_hidden_param_count;
    const call_pay = try sema.addExtra(Air.Call{ .args_len = @intCast(n_new) });
    try sema.air_extra.ensureUnusedCapacity(gpa, n_new);
    for (users) |a| sema.air_extra.appendAssumeCapacity(@intFromEnum(a));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(task_r));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(child_r));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(null_r));
    return lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee, .payload = call_pay,
    } } });
}


/// 跨段引用检测：段内 inst 的 data refs 只许指向 ①本段 def（map remap）②主 body
/// 透传 inst（arg/dbg 等）③interned 常量/全局（无 inst index）。指向其他段 def
/// （= 跨 ≥1 个 z_call 存活）→ true（拒）。T7a 体形门限 data 内联，refs 只在 data。

/// L2d-minimal：纯转发 compositor 展开。体形 = [3 隐藏 args, dbg 透传, z_call×K, ret]；
/// comp R 与 callee R 恒 void；用户 params／普通代码／普通调用／多段留后增量。
/// 每 z_call 双 block（drive＝子帧重置＋参 store＋首调／resume＝重调，id 2i／2i+1）；
/// done 经 br 链到下一 drive，末 final ret.done。dispatch／地址差与 leaf 同机。
/// 成功 true；形状不合 false（调用方跳过，marker 残留保基线）。
/// union 槽 max 选型（children/zres 单槽共用规则：尺寸最大，尺寸并列取对齐大者）。
    // D：后段 store 目标须为 Sema result 链（bitcast←optional_payload←result_arg；
    // 克隆时无条件换新鲜 dest，语义守恒；他形→5c）。纯读零变异，门期可调 false。
    fn destIsResultChain(sema: *Sema, dest: Air.Inst.Ref, result_arg: ?Air.Inst.Index) bool {
        const ra = result_arg orelse return false;
        const di = dest.toIndexAllowNone() orelse return false;
        const dtags = sema.air_instructions.items(.tag);
        const ddatas = sema.air_instructions.items(.data);
        if (dtags[@intFromEnum(di)] != .bitcast) return false;
        const mid = ddatas[@intFromEnum(di)].ty_op.operand.toIndexAllowNone() orelse return false;
        if (dtags[@intFromEnum(mid)] != .optional_payload) return false;
        const src = ddatas[@intFromEnum(mid)].ty_op.operand.toIndexAllowNone() orelse return false;
        return src == ra;
    }
fn zMaxUnionTy(cur: ?Type, cand: Type, zcu: *const Zcu) Type {
    const c = cur orelse return cand;
    const cs = cand.abiSize(zcu);
    const ms = c.abiSize(zcu);
    if (cs == ms) {
        const ca = cand.abiAlignment(zcu).toByteUnits() orelse 0;
        const ma = c.abiAlignment(zcu).toByteUnits() orelse 0;
        if (ca > ma) return cand;
        return c;
    }
    if (cs > ms) return cand;
    return c;
}

/// plant-comp 纯数据指令谓词（1b-2a：无副作用＋无控制＋非调用；store/调用/控制流全否，1b-4/5 扩展）。
/// 前/后段 placement 语义不同（前段首入一次，后段每次完成重算——纯故幂等），谓词共用。
/// 纯装饰 dbg_stmt/empty 恒含（Sema 逐语句发射，直线段与臂内皆有；isSegTop 同集）。
fn compPureData(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .load,
        .add, .add_safe, .add_optimized, .add_wrap, .add_sat,
        .sub, .sub_safe, .sub_optimized, .sub_wrap, .sub_sat,
        .mul, .mul_safe, .mul_optimized, .mul_wrap, .mul_sat,
        .div_trunc, .div_trunc_optimized, .div_floor, .div_floor_optimized,
        .div_exact, .div_exact_optimized, .rem, .rem_optimized, .mod, .mod_optimized,
        .shl, .shl_exact, .shr, .shr_exact, .min, .max,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq,
        .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized,
        .cmp_gte_optimized, .cmp_gt_optimized, .cmp_neq_optimized,
        .bool_and, .bool_or, .bit_and, .bit_or, .xor, .not,
        .neg, .neg_optimized, .trunc, .intcast, .intcast_safe, .bitcast,
        // 纯装饰（无值语义；plant 重跑恒等，liveness 零影响）：
        .dbg_stmt, .dbg_empty_stmt,
        => true,
        else => false,
    };
}

/// P3-2 early-exit（1b-5-early-exit）：首站前单 early 块识别（纯读零变异；
/// 他形→null，门原样拒）。形：void block［not?＋cond］，cond＝not(arg)/arg
/// （用户 param），then＝ret 常量（＋dbg，他形拒），else＝br 出块（＋dbg）。
const ZEarlyExit = struct {
    blk: Air.Inst.Index,
    arg_pi: u32, // param 顺位（field＝pi，pc 占 0；prologue 同款）
    arg_ty: Type,
    is_not: bool,
    ret_payload: Air.Inst.Ref, // ret 常量；void 早退时 .void_value
};
fn zEarlyExitOf(sema: *Sema, blk: Air.Inst.Index, main_body: []const Air.Inst.Index, n_users: u32) ?ZEarlyExit {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    var eff: [2]Air.Inst.Index = undefined;
    var n: usize = 0;
    for (bbody) |bi| {
        const t = tags[@intFromEnum(bi)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (n >= 2) {
            return null;
        }
        eff[n] = bi;
        n += 1;
    }
    if (n == 0) {
        return null;
    }
    const co = eff[n - 1];
    if (tags[@intFromEnum(co)] != .cond_br) {
        return null;
    }
    const cond_op = datas[@intFromEnum(co)].pl_op.operand;
    var is_not = false;
    var arg_idx: Air.Inst.Index = undefined;
    if (n == 2) {
        const pre = eff[0];
        if (tags[@intFromEnum(pre)] != .not) {
            return null;
        }
        if ((cond_op.toIndexAllowNone() orelse return null) != pre) {
            return null;
        }
        arg_idx = datas[@intFromEnum(pre)].ty_op.operand.toIndexAllowNone() orelse return null;
        is_not = true;
    } else {
        arg_idx = cond_op.toIndexAllowNone() orelse return null;
    }
    if (tags[@intFromEnum(arg_idx)] != .arg) {
        return null;
    }
    var pi: u32 = 0;
    for (main_body) |mb| {
        if (tags[@intFromEnum(mb)] != .arg) continue;
        pi += 1;
        if (mb == arg_idx) break;
    } else return null;
    if (pi > n_users) {
        return null;
    } // 非用户 param（隐藏参）→拒
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(co)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    var ret_op: ?Air.Inst.Ref = null;
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (ret_op != null) {
            return null;
        }
        if (t != .ret and t != .ret_safe) {
            return null;
        }
        ret_op = datas[@intFromEnum(ti)].un_op;
    }
    const rp = ret_op orelse {
        return null;
    };
    if (rp != .void_value) {
        if ((sema.resolveValue(rp) catch return null) == null) {
            return null;
        }
    }
    var br_ok = false;
    for (else_b) |ei| {
        const t = tags[@intFromEnum(ei)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (br_ok) {
            return null;
        }
        if (t != .br) {
            return null;
        }
        if (datas[@intFromEnum(ei)].br.block_inst != blk) {
            return null;
        }
        br_ok = true;
    }
    if (!br_ok) {
        return null;
    }
    return .{ .blk = blk, .arg_pi = pi, .arg_ty = datas[@intFromEnum(arg_idx)].arg.ty.toType(), .is_not = is_not, .ret_payload = rp };
}

/// 可达体成员集构建（main_body＋容器 kids DFS；供 comp 门扫描过滤孤儿引用）。
/// 孤儿（Sema 内联残留 br 等：`break :blk 值` 值内联后 br 指令仍留 flat 但不在
/// 任何体列表）非真实用点——全 flat 扫描会把跨段 def 被孤儿引用误拒
/// （bnd-nested-block 实证：孤儿 br operand=段 mul）。zAssertKids 覆盖块/cond/loop/
/// try/dbg_inline；switch 臂欠覆盖（comp 无 switch 容器放行，随容器增量升级）。
fn zReachableSet(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
    set: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var bi: usize = 0;
    while (bi < bodies.items.len) : (bi += 1) {
        const tags = sema.air_instructions.items(.tag);
        for (bodies.items[bi]) |inst| {
            try set.put(gpa, inst, {});
            // switch 臂展开（P4-2 comp switch 容器；zAssertKids 定长槽装不下多臂）。
            const itag = tags[@intFromEnum(inst)];
            if (itag == .switch_br or itag == .loop_switch_br) {
                const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const usw = tmp_s.unwrapSwitch(inst);
                var it = usw.iterateCases();
                while (it.next()) |c| try bodies.append(gpa, c.body);
                try bodies.append(gpa, it.elseBody());
                continue;
            }
            const kids = zAssertKids(sema, inst) orelse continue;
            if (kids.n >= 1) try bodies.append(gpa, kids.b[0]);
            if (kids.n >= 2) try bodies.append(gpa, kids.b[1]);
        }
    }
}

/// P4-2 早退容器溶解（comp flat 段内 `if (pred) return C;` 直通容器；P4-2 容器族地基）。
/// 形：block 体去 dbg 后＝[谓词链…, cond_br]；cond_br then 臂＝[dbg*, ret 常量]，
/// else 臂＝[dbg*, br 本块]。谓词链＝白名单纯读指令（compPureData∪sfp 取字段系），
/// operand 源约束不自查：段 def 引用由“分段支配门”自动拒（链成员非段员→outside），
/// .arg 由 params 取帧 remap（entry 帧 load 支配全函数），z_task 由发射链头派生。
/// 溶解（LLVM native 计算 goto 同构）：链＋cond 落段流（容器骨架孤儿不可达）；
/// cond payload 重建 then=[res_store?(C)＋z_br(DONE)] else=[z_br(CONT)]，
/// z_label(CONT) 续行——多容器链式，值走 result_ptr，静态跳，零 select。
/// ret payload 须常量（resolveValue 非 null）或 void（运行期交付值 he 轮）。
const ZEarlyRet = struct {
    blk: Air.Inst.Index,
    /// then 交付值（ret 操作数；void R 时 .void_value）。
    ret_payload: Air.Inst.Ref,
    /// 谓词链引用的 z_task defs（发射链头逐 def 派生 bitcast(task_arg)）。
    tasks: std.ArrayListUnmanaged(Air.Inst.Index),
};

/// P4-3 安全断言块（guard block）识别器（纯读零变异；他形→false）。
/// 形：单 cond 包裹块，一臂单 br，另一臂 unreach 收尾（冷路发散），
/// 两臂皆平直（无嵌套控制／无 ret／无 z 控制 marker；普通 call 允许——outOfBounds 即实例）。
/// 语义：断言式守卫（Sema bounds-check 即此形；用户 `if (x) unreachable` 同构）。
/// 直线段流原样发射即正确（块内 cond 双臂自成 LLVM BB，catch 容器同构；逐字发射保内 CFG；
/// 操作数 Sema 恒邻接（check 紧贴 access），位序发射支配成立，P2 发射序交验兜底）。
/// 与溶解互斥（溶解 then＝ret 交付，guard 则臂＝unreach 发散，天然不交）。
fn zGuardOf(sema: *Sema, blk: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(blk)] != .block) return false;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    if (bex.data.body_len != 1) return false;
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    const cond = bbody[0];
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    const isBrArm = struct {
        fn f(tg: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len != 1) return false;
            return tg[@intFromEnum(arm[0])] == .br;
        }
    }.f;
    const isColdArm = struct {
        fn f(tg: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len == 0) return false;
            const lt = tg[@intFromEnum(arm[arm.len - 1])];
            if (lt != .unreach) return false;
            for (arm) |m| {
                switch (tg[@intFromEnum(m)]) {
                    .@"z_call", .@"z_yield", .@"z_spawn", .@"z_resume", .@"z_cancel",
                    .ret, .ret_safe, .block, .cond_br, .loop, .switch_br, .loop_switch_br => return false,
                    else => {},
                }
            }
            return true;
        }
    }.f;
    const t_br = isBrArm(tags, then_b);
    const e_br = isBrArm(tags, else_b);
    if (t_br == e_br) return false; // 须恰一 br 臂（双 br／零 br→他形）
    if (t_br) return isColdArm(tags, else_b);
    return isColdArm(tags, then_b);
}

/// guard 块内成员判定（纯读）：user 落任一 guard 体树（块体／cond／双臂成员；
/// guard 平直二层即完备，嵌套恒非 guard）。段门内边跳过用。
fn zInGuard(sema: *Sema, guards: []const Air.Inst.Index, user: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (guards) |g| {
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(g)].ty_pl.payload);
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        for (bbody) |m| {
            if (m == user) return true;
            if (tags[@intFromEnum(m)] != .cond_br) continue;
            const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(m)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
            for (then_b) |a| if (a == user) return true;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            for (else_b) |a| if (a == user) return true;
        }
    }
    return false;
}

/// P4-3 单 cond 包裹块分流谓词（纯读）：then 臂含实码（非 dbg／非 ret）即 true。
/// 旧透视只能承载裸 ret 臂（5a／old early-exit）；携实码臂（errdefer 内联体）须走
/// 溶解，分流互斥保证裸形零行为变化。
fn zThenHasBody(sema: *Sema, cond: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
        return true;
    }
    return false;
}

/// 早退容器谓词链白名单（纯读；RefWalker 已覆 operand 访问，remap 安全）。
fn zEarlyRetPure(tag: Air.Inst.Tag) bool {
    return compPureData(tag) or switch (tag) {
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => true,
        else => false,
    };
}

/// 早退容器验证（纯读零变异；非形→null，调用方原样拒）。bbody 借用仅本函数内，
/// 零 append 稳定。tasks 收集：链内引用 z_tasks 的 defs（去重；owned 拷调用方 deinit）。
fn zEarlyRetOf(sema: *Sema, blk: Air.Inst.Index, z_tasks: []const Air.Inst.Index) Zcu.SemaError!?ZEarlyRet {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(blk)] != .block) return null;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    if (bbody.len == 0) return null;
    const cond = bbody[bbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    // 双臂验证先行（tasks 收集前，零分配零泄漏；then=ret 常量／else=br 本块）。
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    var ret_op: ?Air.Inst.Ref = null;
    var then_nret: usize = 0; // then 实码计数（errdefer 内联体；裸 ret 形恒 0）
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t == .ret or t == .ret_safe) {
            if (ret_op != null) return null;
            ret_op = datas[@intFromEnum(ti)].un_op;
            continue;
        }
        if (ret_op != null) return null; // 交付须为臂末（ret 后无实码）
        // P4-3 then 实码白名单（errdefer 内联体／err trace 写链）：纯数据＋store(_safe)
        // ＋普通 call 族；marker（挂起）禁入臂——溶解区为 R 路重跑段，无 dispatch 承重。
        if (t == .@"z_call" or t == .z_yield or t == .z_spawn or t == .z_resume or t == .z_cancel) return null;
        if (!zEarlyRetPure(t) and t != .store and t != .store_safe and
            t != .call and t != .call_never_tail and t != .call_always_tail and t != .call_never_inline) return null;
        then_nret += 1;
    }
    const rp = ret_op orelse return null;
    if (rp != .void_value) {
        if ((sema.resolveValue(rp) catch return null) == null) return null;
    }
    var br_ok = false;
    for (else_b) |ei| {
        const t = tags[@intFromEnum(ei)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (br_ok) return null;
        if (t != .br) return null;
        if (datas[@intFromEnum(ei)].br.block_inst != blk) return null;
        br_ok = true;
    }
    if (!br_ok) return null;
    // 谓词链白名单＋z_task 引用收集（唯一失败点＝白名单；deinit 后 null，零泄漏）。
    var tasks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer tasks.deinit(gpa);
    for (bbody[0 .. bbody.len - 1]) |bi| {
        const t = tags[@intFromEnum(bi)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (!zEarlyRetPure(t)) {
            tasks.deinit(gpa);
            return null;
        }
        // 链内 z_task 引用收集（发射链头派生源；RefWalker find 现取，零 append 稳定）。
        var walker = RefWalker{ .sema = sema };
        for (z_tasks) |zd| {
            const rr = try walker.visit(bi, .{ .find = zd });
            if (!rr.ok) return null;
            if (!rr.found) continue;
            var dup = false;
            for (tasks.items) |t2| if (t2 == zd) {
                dup = true;
                break;
            };
            if (!dup) try tasks.append(gpa, zd);
        }
    }
    // then 实码链内 z_task 引用同收（发射期同走 replace；白名单已验改 data 安全）。
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
        var walker = RefWalker{ .sema = sema };
        for (z_tasks) |zd| {
            const rr = try walker.visit(ti, .{ .find = zd });
            if (!rr.ok) return null;
            if (!rr.found) continue;
            var dup = false;
            for (tasks.items) |t2| if (t2 == zd) {
                dup = true;
                break;
            };
            if (!dup) try tasks.append(gpa, zd);
        }
    }
    // then 实码防外逃（P4-2 ①段门同构）：溶解后实码落 R 路 then 臂内，其 SSA def
    // 不得出臂（store/call 效应经内存／全局；dbg 用点豁免，同段门）。RefWalker 不进
    // 容器体——体外顶层用点全覆盖（!ok 响亮拒）；嵌套区用点归各容器门／P2 断网。
    // 误拒（孤儿引用）可接受，误放行不可。
    if (then_nret > 0) {
        for (then_b) |ti| {
            const t = tags[@intFromEnum(ti)];
            if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ti) continue;
                var in_arm = false;
                for (then_b) |aj| if (aj == user) {
                    in_arm = true;
                    break;
                };
                if (in_arm) continue;
                const rr = try walker.visit(user, .{ .find = ti });
                if (!rr.ok) return null;
                if (!rr.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    else => return null,
                }
            }
        }
    }
    return .{ .blk = blk, .ret_payload = rp, .tasks = tasks };
}

/// P4-2 catch 容器识别（bnd-try-yield：try/catch 表达式展平容器——体＝普通
/// fallible call＋is_non_err＋cond_br 双路汇聚（then 取 payload，else 写 err trace
/// 后 catch 默认值），双臂 br 带值出容器；无挂起无 z_call。识别后容器原样发射
/// （R0 区），容器结果（block 值）跨挂起帧化（4b/4d 登记复用，零新机制）。
/// 他形→false，零变异。
fn zCatchOf(sema: *Sema, blk: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const pay = datas[@intFromEnum(blk)].ty_pl.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const ex = tmp.extraData(Air.Block, pay);
    if (ex.data.body_len < 3) return false;
    const nbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[ex.end..][0..ex.data.body_len]);
    // 体末项须 cond_br；体扫白名单＋恰一普通 call／is_non_err。
    const cond = nbody[nbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    var n_call: usize = 0;
    var n_err: usize = 0;
    var fcall: Air.Inst.Index = undefined;
    for (nbody) |nb| {
        switch (tags[@intFromEnum(nb)]) {
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                n_call += 1;
                fcall = nb;
            },
            .is_non_err => n_err += 1,
            .dbg_stmt, .dbg_empty_stmt, .cond_br, .save_err_return_trace_index => {},
            else => return false,
        }
    }
    if (n_call != 1 or n_err != 1) return false;
    // is_non_err 直判 call；cond_br operand 直判 is_non_err。
    const eno = datas[@intFromEnum(cond)].pl_op.operand.toIndex() orelse return false;
    if (tags[@intFromEnum(eno)] != .is_non_err) return false;
    if (datas[@intFromEnum(eno)].un_op.toIndex() != fcall) return false;
    // 双臂读（then/else 体 index 表）。
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len..][0..cx.data.else_body_len]);
    if (then_b.len == 0 or else_b.len == 0) return false;
    // then 臂：至多 unwrap_errunion_payload＋尾 br（带值，目标=blk）。
    const t_tail = then_b[then_b.len - 1];
    if (tags[@intFromEnum(t_tail)] != .br) return false;
    if (datas[@intFromEnum(t_tail)].br.block_inst != blk) return false;
    if (datas[@intFromEnum(t_tail)].br.operand == .none) return false;
    for (then_b[0 .. then_b.len - 1]) |ai| {
        const t2 = tags[@intFromEnum(ai)];
        if (t2 == .dbg_stmt or t2 == .dbg_empty_stmt) continue;
        if (t2 == .unwrap_errunion_payload) {
            if (datas[@intFromEnum(ai)].ty_op.operand.toIndex() != fcall) return false;
            continue;
        }
        return false;
    }
    // else 臂：err 路径写链（unwrap_errunion_err／err trace 系）＋尾 br（带值，目标=blk）。
    const e_tail = else_b[else_b.len - 1];
    if (tags[@intFromEnum(e_tail)] != .br) return false;
    if (datas[@intFromEnum(e_tail)].br.block_inst != blk) return false;
    if (datas[@intFromEnum(e_tail)].br.operand == .none) return false;
    var saw_erru = false;
    for (else_b[0 .. else_b.len - 1]) |ai| {
        const t2 = tags[@intFromEnum(ai)];
        if (t2 == .dbg_stmt or t2 == .dbg_empty_stmt) continue;
        if (t2 == .unwrap_errunion_err) {
            if (datas[@intFromEnum(ai)].ty_op.operand.toIndex() != fcall) return false;
            saw_erru = true;
            continue;
        }
        if (t2 == .save_err_return_trace_index or t2 == .err_return_trace or
            t2 == .struct_field_ptr_index_0 or t2 == .struct_field_ptr_index_1 or
            t2 == .store or t2 == .store_safe or t2 == .bitcast)
        {
            continue;
        }
        return false;
    }
    if (!saw_erru) return false;
    return true;
}

/// P4-2 段流发射：逐成员原样 append；遇早退容器占位（erets 命中）→ 溶解展开：
/// 链头 z_task 派生（bitcast(task_arg)，task_arg 入口参数支配一切）＋谓词链原样
/// （链内 z_task 引用已 remap）＋cond payload 重建 then=[res_store?(C)＋z_br(DONE)]
/// else=[z_br(CONT)]＋z_label(CONT) 续行（原生 cond_br 双臂自成 LLVM BB，P4-1
/// 三定律②；多容器链式 CONT）。容器骨架（block/br/ret 原样）孤儿不可达零残留。
/// 值走 result_ptr（then 臂内 store，支配恒成），静态跳零 select——计算 goto 同构。
/// F12：bbody/ocx 借用读后即用，一切 addExtra/append 在其后（重分配安全）。
fn emitSegFlow(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    erets: []const ZEarlyRet,
    r_ty: Type,
    result_ptr_ref: ?Air.Inst.Ref,
    done_id: u32,
    task_ref: Air.Inst.Ref,
    list: []const Air.Inst.Index,
    cont: *u32,
) Zcu.SemaError!void {
    const gpa = pt.zcu.gpa;
    for (list) |inst| {
        var er: ?*const ZEarlyRet = null;
        for (erets) |*e| {
            if (e.blk == inst) {
                er = e;
                break;
            }
        }
        const e = er orelse {
            try z_main.append(gpa, inst);
            continue;
        };
        const cid = cont.*;
        cont.* += 1;
        const datas = sema.air_instructions.items(.data);
        const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(e.blk)].ty_pl.payload);
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        const cond = bbody[bbody.len - 1];
        // then 实码借用（F12：addExtra 前派生、addExtra 前用尽；extra 只被
        // appendInstIndex（instructions 区）穿插，不搬移）。
        const ocx0 = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
        const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[ocx0.end..][0..ocx0.data.then_body_len]);
        // 链头 z_task 派生（逐 def；链内引用 remap——链成员仅溶解点可达，改 data 安全）。
        for (e.tasks.items) |td| {
            const tty = sema.air_instructions.items(.data)[@intFromEnum(td)].ty_op.ty;
            const bc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = tty, .operand = task_ref,
            } } });
            try z_main.append(gpa, bc);
            var walker = RefWalker{ .sema = sema };
            for (bbody[0 .. bbody.len - 1]) |m| {
                const rr = try walker.visit(m, .{ .replace = .{ .old = td, .new = bc.toRef() } });
                if (!rr.ok) unreachable; // 门段同输入已验（白名单），确定性复跑必 ok
            }
            // then 实码同走 replace（溶解后落同一 R 路 then 臂；ret 转 res_store 不换）。
            for (then_b) |m| {
                const mt = sema.air_instructions.items(.tag)[@intFromEnum(m)];
                if (mt == .dbg_stmt or mt == .dbg_empty_stmt or mt == .ret or mt == .ret_safe) continue;
                const rr = try walker.visit(m, .{ .replace = .{ .old = td, .new = bc.toRef() } });
                if (!rr.ok) unreachable; // 门段同输入已验（白名单），确定性复跑必 ok
            }
        }
        // 谓词链（含 dbg）原样落段流。
        try z_main.appendSlice(gpa, bbody[0 .. bbody.len - 1]);
        // cond payload 重建（hints 原样保留；双臂终结 z_br 静态跳）。
        const ocx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
        var then_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_l.deinit(gpa);
        var else_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_l.deinit(gpa);
        // then 实码（errdefer 内联体）原样落 then 臂（门段已验：白名单＋防外逃；
        // 骨架孤儿后原体永不发射，效应单次；ret 转 res_store＋z_br（下），dbg 保留）。
        for (then_b) |tbi| {
            const tt = sema.air_instructions.items(.tag)[@intFromEnum(tbi)];
            if (tt == .ret or tt == .ret_safe) continue;
            try then_l.append(gpa, tbi);
        }
        if (r_ty.toIntern() != .void_type and e.ret_payload != .void_value) {
            const rp = result_ptr_ref orelse unreachable; // 非 void 门保 prologue 已合成
            const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = rp, .rhs = e.ret_payload,
            } } });
            try then_l.append(gpa, rst);
        }
        try then_l.append(gpa, try lw.appendZBr(done_id));
        try else_l.append(gpa, try lw.appendZBr(cid));
        const hints = ocx.data.branch_hints;
        const new_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_l.items.len),
            .else_body_len = @intCast(else_l.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_l.items.len + else_l.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_l.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_l.items));
        sema.air_instructions.items(.data)[@intFromEnum(cond)].pl_op.payload = new_pay;
        try z_main.append(gpa, cond);
        try z_main.append(gpa, try lw.appendZLabel(cid));
    }
}

/// P4-1 循环装配：循环骨架原位保留，挂起臂 splice 重驱。
/// 臂形布局（主 body 顶层序列，原序）：
///   [透传] prologue（上游已落 z_main：casted/base/param/result/dispatch/label0/pre）
///   wrap 容器原样（block/loop/repeat/cond 全不动）
///   挂起臂＝[臂头原码, setup（子 pc=0＋args）, R1 标＋重派生＋call＋cmp＋存 pc＋
///     z_condbr(cmp→EXIT,CONT), CONT 标＋臂尾原码（i+=1＋br 回体块重算 cond）]
///   尾 ret 改跳 DONE＋双尾（leaf 同构）。
/// 不变量：R1 落臂内（首入必经臂头 setup，子帧持久；重入 dispatch 直达 R1 越过 setup）；
/// CONT 落臂内（done 续体尾回跳，不经 dispatch）；循环条件每轮重算（语义天然）。
/// 体形布局（whiletrue；loop 体直铺即挂起体，前导早退块不动）：
///   挂起体＝[前导块原样, setup, R1…z_condbr(cmp→EXIT,CONT), CONT 标＋尾码原样, repeat]
/// 不变量：break 出 wrap 者落 wrap 后主路（wrap 后紧跟跳 DONE，主结构保证）；
/// 无前导纯 while(true)（EXIT 闲置“永 yield”）定位器已拒，无需处理。
fn lowerCompLoop(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    func_index: InternPool.Index,
    r_ty: Type,
    task_ty: Type,
    n_users: u32,
    ls: *ZLoopSite,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    oc_body: []const Air.Inst.Index,
    pre_code: []const Air.Inst.Index,
    t_arg: Air.Inst.Index,
    result_arg: ?Air.Inst.Index,
    frame_arg: Air.Inst.Index,
    zret: Air.Inst.Index,
    casted_idx: Air.Inst.Index,
    pc_ptr_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
    frame_ptr_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    zero_u32: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ref: Air.Inst.Ref,
    opt_anyopaque_ref: Air.Inst.Ref,
    null_opt: Air.Inst.Ref,
    result_ptr: ?Air.Inst.Ref,
    child_slot: u32,
    max_child_ty: Type,
    spill_base: u32,
    ids: *std.ArrayListUnmanaged(u32),
    frame_ty: Type,
) Zcu.SemaError!bool {
    // P4-1 第一刀立柱门（他轮增量响亮拒，零变异；门段已保 void 子＋臂 discipline＋实参支配）。
    // 体形 vs 臂形：回写目标不同（loop 载荷直铺 vs cond 臂），装配后段分流，物料合成共享。
    if (!ls.then_arm) return false; // else 臂挂起他轮
    // 第二刀：非 void R 尾收敛（单 var load 形重载／常量直存；他形响亮拒）。
    // load 重载 sound：尾线性（load→dbg→ret，无夹存）＋类型 match；值走 result_ptr（R4）。
    // P4-2 泛化：尾 load ptr 分两形——inst ptr（var 帧槽 sfp，改写期 remap）→单 var 槽
    // 重载（vfp 派生）；interned ptr（全局常量地址，无 inst 依赖）→DONE 臂同 ptr 重算
    // load（循环后一次执行，恒支配）。他形（alloc_defs≠1 的 inst ptr）→响亮拒。
    var tail_const: ?Air.Inst.Ref = null;
    var tail_slot_load = false;
    var tail_glob_load = false;
    var tail_glob_ptr: Air.Inst.Ref = undefined;
    if (r_ty.toIntern() != .void_type) {
        _ = result_ptr orelse return false;
        const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        if (zop.toIndexAllowNone()) |zoi| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zoi)] != .load) return false;
            const ldty = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.ty.toType();
            if (ldty.toIntern() != r_ty.toIntern()) return false;
            const ldp = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.operand;
            if (ldp.toIndexAllowNone() != null) {
                if (ls.alloc_defs.items.len != 1) return false;
                tail_slot_load = true;
            } else {
                tail_glob_load = true;
                tail_glob_ptr = ldp;
            }
        } else tail_const = zop;
    }
    if (ls.pos >= ls.arm_owned.items.len) return false; // 位置会计（门快照一致，双保险）
    _ = task_ty;
    _ = oc_body;
    _ = pre_code;
    _ = result_arg;
    _ = frame_arg;
    _ = pc_ptr_idx;
    _ = frame_ptr_ref;
    _ = anyopaque_ptr_ref;
    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // 切片卫生（F12）：tags/datas/extra 禁缓存跨 append；下统一现取（items() 每次回最新头）。
    // 编号（门保 sites/arms 空，loop 站数 N＝1 或 2（cond 位消费双站）；
    // R_k＝1..N（cond 站＝1，体站＝2），EXIT/DONE＝N+1/N+2，CONT_b/ CONT_c＝N+3/N+4
    // 静态跳不进 dispatch 表（pc 永不取），id 唯一即可）。
    const has_cond = ls.cond_site;
    const z_ns: u32 = if (has_cond) 2 else 1;
    const z_r_cond_id: u32 = 1;
    const z_r1_id: u32 = if (has_cond) 2 else 1;
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    const z_cont_id: u32 = z_ns + 3; // 体站 CONT（done 续臂尾码）
    const z_cont_c_id: u32 = z_ns + 4; // cond 站 CONT（done 续 bool 判定）
    try ids.appendSlice(gpa, &.{ z_cont_id, z_cont_c_id });
    // 新挂起臂＝[臂头原码, setup, R1…CONT, 臂尾原码]（marker＋inner 按身份过滤＋alloc 跳过；
    // owned 快照复用，禁二次定位漂移；位置值＋owned 拷，append 重分配安全 F12）。
    var new_then: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_then.deinit(gpa);
    for (ls.arm_owned.items[0..ls.pos]) |ai| {
        if (ai == ls.marker or ai == ls.inner) continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(ai)] == .alloc) continue;
        try new_then.append(gpa, ai);
    }
    // setup（子 pc＝0＋args 存子帧；首入顺序执行，重入 dispatch 越过；每轮重跑＝新子调用）。
    const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = sctp.toRef(),
    } } });
    const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
    } } });
    const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = scpp.toRef(), .rhs = zero_u32,
    } } });
    try new_then.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
    for (ls.args.items, 0..) |aref, aj| {
        const apj = Type.fromInterned(ls.ptypes.items[aj]);
        const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
        } } });
        const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = app.toRef(), .rhs = aref,
        } } });
        try new_then.appendSlice(gpa, &.{ app, apst });
    }
    // R1（重入段；setup 值重入不支配，子槽＋实参全新鲜派生／直引）。
    // 实参直用（门保 prologue 支配：.arg 已同步帧 load／常量；flat 4a load-back 在此恒 no-op，故省）。
    try new_then.append(gpa, try lw.appendZLabel(z_r1_id));
    const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = ctp_r.toRef(),
    } } });
    try new_then.appendSlice(gpa, &.{ ctp_r, ctp_rk });
    const rcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        .operand = ctp_rk.toRef(),
    } } });
    try new_then.append(gpa, rcany);
    const call = try compChildCall(pt, sema, lw, ls.callee_ref, ls.args.items, t_arg.toRef(), rcany.toRef(), null_opt);
    try new_then.append(gpa, call);
    const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = call.toRef(), .rhs = yielded_ref,
    } } });
    try new_then.append(gpa, cmp);
    // 挂起存 pc（主帧 casted field0 臂内新鲜派生；J1 根规则：禁子帧 ctp_rk）。
    const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const r1addr = try lw.appendZLabelAddr(z_r1_id, usize_ref);
    const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
        .lhs = r1addr.toRef(), .rhs = base_idx.toRef(),
    } } });
    const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pcoff.toRef(),
    } } });
    const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
    } } });
    // P4-station-1：yielded 判静态化（yielded→EXIT 挂起返回，否则→CONT 落臂；
    // select＋双取址＋indirectbr 四件套退役，airZCondBr 活体首测）。
    const jmp = try lw.appendZCondBr(cmp.toRef(), z_exit_id, z_cont_id);
    try new_then.appendSlice(gpa, &.{ pcf, r1addr, pcoff, pcoff32, pcst, jmp });
    // CONT 标＋臂尾原码（i+=1＋br 回体块重算 cond；同身份过滤）。
    try new_then.append(gpa, try lw.appendZLabel(z_cont_id));
    for (ls.arm_owned.items[ls.pos + 1 ..]) |ai| {
        if (ai == ls.marker or ai == ls.inner) continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(ai)] == .alloc) continue;
        try new_then.append(gpa, ai);
    }
    // P4-2 cond 位消费：cond 块载荷重建（bbody＝[站前原码, cond 站装配, cond_br]）。
    // cond 站装配（体站同构）：setup（child 槽 pc=0＋args，每轮回绕自块头落入＝新子）
    // →R_cond 标（重入直达）→重派生＋res 槽（spill_base 恒位，frame 已含槽）→call
    // →cmp→存 pc（R_cond 偏移）→z_condbr(cmp→EXIT,CONT_c)；CONT_c 标→bool load
    // （res 槽）→cond_br operand 改写＝load ref（原 marker 孤儿）。cond_br 双臂
    // extra 独立重建（下段：then＝bump 站装配 new_then，else 原样）。
    if (ls.cond_site) {
        const fresh_cb: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const cbx = fresh_cb.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const bbody_old: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cbx.end..][0..cbx.data.body_len]);
        var new_bbody: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_bbody.deinit(gpa);
        // 站前原码（dbg 等；定位器门保 marker 前只容 dbg，原样搬运）。
        try new_bbody.appendSlice(gpa, bbody_old[0..ls.cond_pos]);
        // setup：子 pc＝0＋args 存子帧（体站同构；child_ty 同型门保＝ls.child_ty）。
        const cctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const cctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_ty)).toIntern()),
            .operand = cctp.toRef(),
        } } });
        const ccpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = cctp_k.toRef(), .field_index = 0 }),
        } } });
        const ccps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = ccpp.toRef(), .rhs = zero_u32,
        } } });
        try new_bbody.appendSlice(gpa, &.{ cctp, cctp_k, ccpp, ccps });
        for (ls.cond_args.items, 0..) |caref, caj| {
            const capj = Type.fromInterned(ls.cond_ptypes.items[caj]);
            const capp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(capj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = cctp_k.toRef(), .field_index = @intCast(1 + caj) }),
            } } });
            const capst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = capp.toRef(), .rhs = caref,
            } } });
            try new_bbody.appendSlice(gpa, &.{ capp, capst });
        }
        // R_cond（重入标；resume pc＝R_cond 偏移直达，越过 setup）。
        try new_bbody.append(gpa, try lw.appendZLabel(z_r_cond_id));
        // 重派生＋res 槽（子结果写主帧 spill_base 槽；call 时经 opt ptr 传入）。
        const crtp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const crtp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_ty)).toIntern()),
            .operand = crtp.toRef(),
        } } });
        const crcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = crtp_k.toRef(),
        } } });
        const crsp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_r_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base }),
        } } });
        const crsany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = crsp.toRef(),
        } } });
        const crswo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = opt_anyopaque_ref, .operand = crsany.toRef(),
        } } });
        try new_bbody.appendSlice(gpa, &.{ crtp, crtp_k, crcany, crsp, crsany, crswo });
        const ccall = try compChildCall(pt, sema, lw, ls.cond_callee_ref, ls.cond_args.items, t_arg.toRef(), crcany.toRef(), crswo.toRef());
        const ccmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = ccall.toRef(), .rhs = yielded_ref,
        } } });
        try new_bbody.appendSlice(gpa, &.{ ccall, ccmp });
        // 挂起存 pc（R_cond 偏移；主帧根，done 路残留无人读）。
        const cpcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        const cr1addr = try lw.appendZLabelAddr(z_r_cond_id, usize_ref);
        const cpoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = cr1addr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const cpoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = cpoff.toRef(),
        } } });
        const cpcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = cpcf.toRef(), .rhs = cpoff32.toRef(),
        } } });
        const cjmp = try lw.appendZCondBr(ccmp.toRef(), z_exit_id, z_cont_c_id);
        try new_bbody.appendSlice(gpa, &.{ cpcf, cr1addr, cpoff, cpoff32, cpcst, cjmp });
        // CONT_c 标＋bool load（res 槽；cond 值作 cond_br 条件位）。
        try new_bbody.append(gpa, try lw.appendZLabel(z_cont_c_id));
        const ccld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(ls.cond_child_r_ty.toIntern()), .operand = crsp.toRef(),
        } } });
        try new_bbody.append(gpa, ccld);
        // marker 后余项（门保只容 dbg）＋cond_br 原位。
        for (bbody_old[ls.cond_pos + 1 .. bbody_old.len - 1]) |ai| try new_bbody.append(gpa, ai);
        try new_bbody.append(gpa, ls.cond);
        // 回写 cond 块载荷（Block payload；成员含装配新 inst＋原 cond_br）。
        const new_cb_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_bbody.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_bbody.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_bbody.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_cb_pay;
        // cond_br operand 改写＝bool load ref（原 marker 孤儿不可达）。
        sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.operand = ccld.toRef();
    }
    // cond 载荷重建（臂形；新 then＋旧 else 原样＋hints 快照保留；旧 then 孤儿）。
    // 切片卫生：keep 侧先 owned 拷（addExtra 重分配悬空，F12）；extraData 用现取 Air。
    if (!ls.body_line) {
        const fresh_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const cx = fresh_air.extraData(Air.CondBr, sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.payload);
        const old_then: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
        const old_else: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
        const keep_other: []const Air.Inst.Index = if (ls.then_arm) old_else else old_then;
        var keep_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer keep_owned.deinit(gpa);
        try keep_owned.appendSlice(gpa, keep_other);
        const hints = ls.arm_hints;
        const new_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(if (ls.then_arm) new_then.items.len else keep_owned.items.len),
            .else_body_len = @intCast(if (ls.then_arm) keep_owned.items.len else new_then.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_then.items.len + keep_owned.items.len);
        if (ls.then_arm) {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
        } else {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then.items));
        }
        sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.payload = new_pay;
    } else {
        // loop 载荷重建（体形；前导块原样＋新体＋repeat；loop 指令 payload 回指，骨架成员索引不变）。
        // 切片卫生：新体先落 ArrayList（append 期 extra 重分配安全），再整载荷回写。
        const fresh_loop: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const lbx = fresh_loop.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const old_lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
        var new_lbody: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_lbody.deinit(gpa);
        try new_lbody.appendSlice(gpa, old_lbody[0..ls.pos]);
        try new_lbody.appendSlice(gpa, new_then.items);
        try new_lbody.appendSlice(gpa, old_lbody[ls.pos + 1 ..]);
        const new_loop_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_lbody.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_lbody.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_lbody.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_loop_pay;
    }
    // 主路：wrap 容器原样附后（骨架不动；loop/体块载荷成员索引不变，零触动）。
    try z_main.append(gpa, ls.wrap);
    // 尾（loop 出→跳 DONE＋双尾；5a 尾同构，leaf 双尾）。
    // P4-station-1：loop 尾静态直跳 DONE（labeladdr＋indirectbr 退役）。
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl });
    // DONE 臂：void 直返 done；非 void 存 result_ptr 后返 done（flat 非 void 同构，R4）。
    if (r_ty.toIntern() == .void_type) {
        const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        try z_main.append(gpa, dret);
    } else {
        const rp = result_ptr.?;
        var rval: Air.Inst.Ref = undefined;
        if (tail_slot_load) {
            // 单 var 槽重载（entry 派生同构：var_base＝1+n_users，slot0；支配恒成立）。
            const var_base: u32 = 1 + n_users;
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(ls.alloc_tys.items[0])).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = @intCast(var_base) }),
            } } });
            const vld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(ls.alloc_tys.items[0].toIntern()), .operand = vfp.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ vfp, vld });
            rval = vld.toRef();
        } else if (tail_glob_load) {
            // 全局常量地址重算（interned ptr 无 inst 依赖；循环后一次执行，恒支配）。
            const gld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(r_ty.toIntern()), .operand = tail_glob_ptr,
            } } });
            try z_main.append(gpa, gld);
            rval = gld.toRef();
        } else rval = tail_const.?;
        const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = rp, .rhs = rval,
        } } });
        const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        try z_main.appendSlice(gpa, &.{ rst, dret });
    }
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-loop", .{func_index});
    return true;
}

/// P4-2 comp switch 容器装配：骨架原位（wrap block＋switch_br 选路保留），臂体 splice
/// 站装配段。形：每臂＝[臂前码（dbg）, 单 z_call（站）, 臂尾码（br 出容器）]。
/// 布局：
///   prologue（上游已落 z_main：casted/base/dispatch/label0）
///   wrap 容器原样（block 体＝switch_br 载荷重建：臂体→站段）
///   块后尾码原样（load 等；ret remap＝[store?]＋z_br DONE）
///   DONE/EXIT 双尾。
/// 臂站段＝[臂前码, setup（子 pc=0＋args）, R_臂标（重入直达）, 重派生＋res 槽（非
/// void 子）…call…cmp…存 pc（R_臂偏移）…z_condbr(cmp→EXIT,CONT_臂), CONT_臂标,
/// 臂尾码（br 出容器）]。选路运行时（switch_br 原生），resume pc 落实际执行臂。
/// 不变量：R_臂落臂内（首入必经臂头 setup；重入 dispatch 直达越过）；CONT_臂落臂内
/// （done 续臂尾出块）；EXIT/DONE 居 z_main 尾。
fn lowerCompSwitch(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    func_index: InternPool.Index,
    r_ty: Type,
    sws: *ZSwitchSite,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    zret: Air.Inst.Index,
    casted_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
    u32_ptr_ref: Air.Inst.Ref,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    zero_u32: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    null_opt: Air.Inst.Ref,
    result_ptr: ?Air.Inst.Ref,
    t_arg: Air.Inst.Index,
    child_slot: u32,
    max_child_ty: Type,
    frame_ty: Type,
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // 编号：N＝臂数；R_臂＝臂序＋1（1..N）；EXIT/DONE＝N+1/N+2；CONT_臂＝N+3+i（静态跳）。
    const z_ns: u32 = @intCast(sws.n_arms);
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    // 逐臂站段生成（splice：臂前码＋setup＋R 标＋重派生＋call＋cmp＋存 pc＋跳＋
    // CONT 标＋臂尾码。marker/inner 按身份过滤；alloc 不存在（定位器门）。
    var new_arms: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (new_arms.items) |*na| na.deinit(gpa);
        new_arms.deinit(gpa);
    }
    for (sws.arms.items, 0..) |*as2, ai| {
        var buf: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        errdefer buf.deinit(gpa);
        const rid: u32 = @intCast(ai + 1);
        const cont_id: u32 = z_ns + 3 + @as(u32, @intCast(ai));
        // 臂前码（dbg 等）。
        for (as2.arm_owned.items[0..as2.pos]) |ai2| {
            if (ai2 == as2.marker or ai2 == as2.inner) continue;
            try buf.append(gpa, ai2);
        }
        // setup（子 pc＝0＋args 存子帧；首入顺序执行，重入 dispatch 越过 R 标）。
        const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(as2.child_ty)).toIntern()),
            .operand = sctp.toRef(),
        } } });
        const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
        } } });
        const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = scpp.toRef(), .rhs = zero_u32,
        } } });
        try buf.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
        for (as2.args.items, 0..) |aref, aj| {
            const apj = Type.fromInterned(as2.ptypes.items[aj]);
            const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
            } } });
            const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = app.toRef(), .rhs = aref,
            } } });
            try buf.appendSlice(gpa, &.{ app, apst });
        }
        // R 标（重入点；resume pc＝R 偏移直达，越过 setup）。
        try buf.append(gpa, try lw.appendZLabel(rid));
        // 重派生（child 槽新鲜；void 子无 res 槽）。
        const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(as2.child_ty)).toIntern()),
            .operand = ctp_r.toRef(),
        } } });
        const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = ctp_rk.toRef(),
        } } });
        try buf.appendSlice(gpa, &.{ ctp_r, ctp_rk, cany });
        const call = try compChildCall(pt, sema, lw, as2.callee_ref, as2.args.items, t_arg.toRef(), cany.toRef(), null_opt);
        const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = call.toRef(), .rhs = yielded_ref,
        } } });
        try buf.appendSlice(gpa, &.{ call, cmp });
        // 挂起存 pc（R_臂 偏移；主帧根，done 路残留无人读）。
        const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        const raddr = try lw.appendZLabelAddr(rid, usize_ref);
        const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = pcoff.toRef(),
        } } });
        const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
        } } });
        const jmp = try lw.appendZCondBr(cmp.toRef(), z_exit_id, cont_id);
        try buf.appendSlice(gpa, &.{ pcf, raddr, pcoff, pcoff32, pcst, jmp });
        // CONT 标＋臂尾码（br 出容器；原样）。臂尾 br 的 operand 重写：原＝marker
        // void 值（marker 已过滤不发射→dangling，zassert 实证）→ .void_value 等价。
        try buf.append(gpa, try lw.appendZLabel(cont_id));
        for (as2.arm_owned.items[as2.pos + 1 ..]) |ai2| {
            if (ai2 == as2.marker or ai2 == as2.inner) continue;
            const at3 = sema.air_instructions.items(.tag)[@intFromEnum(ai2)];
            if (at3 == .br) {
                sema.air_instructions.items(.data)[@intFromEnum(ai2)].br.operand = .void_value;
            }
            try buf.append(gpa, ai2);
        }
        try new_arms.append(gpa, buf);
    }
    // switch 载荷全臂重建（臂体→站段；骨架原位）。
    if (!(try zSwitchRewriteAll(sema, sws.sw, new_arms.items))) return false;
    // 主路：wrap 容器附后（骨架零触动）。
    try z_main.append(gpa, sws.wrap);
    // 块后尾码原样（容器后线性；done 唯一路径出块）+ ret remap：
    // ret→[store result_ptr?(op 值直链——尾码区 def 先于其发射)]＋z_br DONE。
    const main_idx2 = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len2: u32 = sema.air_extra.items[main_idx2];
    const main_body2: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx2 + 1 ..][0..main_len2]);
    var past_wrap = false;
    for (main_body2) |mb2| {
        if (!past_wrap) {
            if (mb2 == sws.wrap) past_wrap = true;
            continue;
        }
        if (mb2 == zret) continue; // ret 原位替换（下）
        try z_main.append(gpa, mb2);
    }
    // 非 void R：res_store 直链（zret op 值在尾码区已发射/常量）。
    if (r_ty.toIntern() != .void_type) {
        const rpr = result_ptr orelse return false;
        const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = rpr, .rhs = zop,
        } } });
        try z_main.append(gpa, rst);
    }
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl, dret, exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-switch", .{func_index});
    return true;
}

/// P4-1 体形快道（whiletrue；门段短路直承；主路零触动，独立实现）。
/// 形：顶层＝透传＋单 wrap＋尾 ret；loop 体＝[前导早退块, 单 z_call, 尾码, repeat]；
/// var（顶层 alloc）帧化，全量自含 prologue（casted/vfp/base/dispatch/label0）＋
/// 顶层 init store replay（label0 后首入一次）＋ wrap 容器 splice（新 loop 载荷＝
/// [前导块, dbg, setup, R1标, 重派生, call, cmp, cond_br{then:[存pc＋跳EXIT],
/// else:[尾码, repeat]}]——R1 在 setup 后，resume 直达跳过前导/setup）＋尾 DONE/EXIT 双尾。
/// frame 布局＝{pc,params..,var槽,child,carriers×3}。
/// 关键定律：①vfp 等 loop 内用值必须 entry 区（dispatch 前）定义——dispatch 后
/// 定义不支配 resume 直跳的 R1（indirectbr 目标同层）；②原生 cond_br 双臂自成
/// LLVM BB，尾码/repeat 落 else 臂无 no-BB 问题（z_condbr 平铺会断）；③init store
/// 禁 entry（resume 重跑清零）禁 loop 载荷（每轮清零），只可 label0 后首入一次。
fn lowerCompLoopBodyFast(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    r_ty: Type,
    n_users: u32,
    ls: *ZLoopSite,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    var lw = LowerWriter{ .sema = sema };
    // 要件（门段已保大部，此处防御复核，改写前可回退）：
    // 体形／单 var／void 子（非 void 他刀）／实参 prologue 支配／尾码 discipline。
    if (!ls.body_line) return false;
    if (ls.alloc_defs.items.len != 1) return false;
    if (ls.child_r_ty.toIntern() != .void_type) return false;
    if (r_ty.toIntern() != .void_type) return false;
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    var zret_f: ?Air.Inst.Index = null;
    var t_arg_f: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    for (main_body) |mb| {
        const mtg = sema.air_instructions.items(.tag)[@intFromEnum(mb)];
        if (mtg == .arg) {
            seen += 1;
            if (seen == n_users + 1) t_arg_f = mb;
        }
        if (mtg == .ret or mtg == .ret_safe) {
            if (zret_f != null) return false;
            zret_f = mb;
        }
    }
    if (zret_f == null) return false;
    const t_arg = t_arg_f orelse return false;
    for (ls.args.items) |su| {
        const oi = su.toIndexAllowNone() orelse continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(oi)] == .arg) continue;
        return false;
    }
    // marker 解码（门段 sites 同款；inner 原生 call／callee／hidden 切分）。
    const mp = sema.air_instructions.items(.data)[@intFromEnum(ls.marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (sema.air_instructions.items(.tag)[@intFromEnum(inner)] != .call) return false;
    const icp = sema.air_instructions.items(.data)[@intFromEnum(inner)].pl_op;
    const icp_pay = icp.payload;
    const na: usize = @intCast(sema.air_extra.items[icp_pay]);
    if (na < z_hidden_param_count) return false;
    const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
    const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
    if (s_users.len != ls.args.items.len) return false;
    var si: usize = 0;
    while (si < s_users.len) : (si += 1) {
        if (@intFromEnum(s_users[si]) != @intFromEnum(ls.args.items[si])) return false;
    }
    const cref = icp.operand;
    const cval = (sema.resolveValue(cref) catch return false) orelse return false;
    const cfi = cval.toIntern();
    if (ip.indexToKey(cfi) != .func) return false;
    const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
    const cfinfo = zcu.typeToFunc(cfty) orelse return false;
    if (cfinfo.comptime_bits != 0) return false;
    if (cfinfo.param_types.len < z_hidden_param_count) return false;
    if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
    const callee_ptypes: []const InternPool.Index = cfinfo.param_types.get(ip)[0..cfinfo.param_types.len];
    if (callee_ptypes.len != ls.ptypes.items.len) return false;
    for (callee_ptypes, 0..) |cpt, cj| {
        if (cpt != ls.ptypes.items[cj]) return false;
    }
    ls.callee_ref = cref;
    ls.callee_fi = cfi;
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_expand_active.contains(cfi)) return false;
        zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(cfi) catch return false;
        _ = zcu.z_expand_active.swapRemove(cfi);
    }
    ls.child_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const on = ip.indexToKey(cfi).func.owner_nav;
        if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        return false;
    };
    const max_child_ty = ls.child_ty;
    // 真 Task 型门查（三级查；miss→false，改写前可回退）。task 经 t_arg 直引（臂内线性支配）。
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const has_task = zcu.z_fn_task_types.get(func_index) != null or zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav))) != null;
        if (!has_task and func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav))) == null) return false;
        } else if (!has_task) return false;
    }
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    // carriers 恒三槽登记于 frame_ty（bitcast 现场合成，无需预存 ref）。
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const null_opt = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    // frame 类型 {pc:u32, params.., var槽, child, carriers×3}（体形恒定；spill 恒空）。
    const frame_ty: Type = blk: {
        var ftypes: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer ftypes.deinit(gpa);
        var fvals: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer fvals.deinit(gpa);
        try ftypes.append(gpa, .u32_type);
        try fvals.append(gpa, .none);
        const datas_now = sema.air_instructions.items(.data);
        var pi: u32 = 0;
        for (main_body) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            try ftypes.append(gpa, datas_now[@intFromEnum(inst)].arg.ty.toType().toIntern());
            try fvals.append(gpa, .none);
        }
        for (ls.alloc_tys.items) |a_ty| {
            try ftypes.append(gpa, a_ty.toIntern());
            try fvals.append(gpa, .none);
        }
        try ftypes.append(gpa, max_child_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, opt_anyopaque_ty.toIntern());
        try fvals.append(gpa, .none);
        break :blk .fromInterned(try ip.getTupleType(gpa, pt.tid, .{ .types = ftypes.items, .values = fvals.items }));
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const var_base: u32 = 1 + n_users;
    const child_slot: u32 = var_base + @as(u32, @intCast(ls.alloc_tys.items.len));
    // 编号（loop 占 1；R1＝1，EXIT/DONE＝2/3）。
    const z_ns: u32 = 1;
    const z_r1_id: u32 = 1;
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    {
        var i: u32 = 0;
        while (i <= z_ns + 2) : (i += 1) try ids.append(gpa, i);
    }
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    var frame_arg: Air.Inst.Index = undefined;
    {
        var s2: u32 = 0;
        for (main_body) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            s2 += 1;
            if (s2 == n_users + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    for (main_body) |inst| {
        switch (sema.air_instructions.items(.tag)[@intFromEnum(inst)]) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            // dbg 附着随改写走：var-ptr operand 系旧 alloc，改写后由 walker 换槽指针；
            // 此处先 drop（旧 alloc 引用不可入可达体，否则 zassert dangling 误杀）。
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => {},
        }
    }
    // 顶层 var 初始化 replay 收集（体形前导物化；body_pre_ok 门已保顶层除透传外
    // 仅 alloc／store（var-alloc 源）／dbg-var（alloc 源）／wrap／ret）：
    // 旧 alloc 本体 drop（帧化后无运行时语义）；store（k=0 类）须 label0 后首入
    // 一次 replay——禁 entry（resume 每驱重跑会清零）亦禁 loop 载荷（每轮清零）。
    // walker 已把 operand/dest 全换 vfp（entry 定义，支配 label0 首入路径）。
    var init_replay: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer init_replay.deinit(gpa);
    for (main_body) |inst| {
        const itg = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        if (itg == .store or itg == .store_safe) {
            const sbin = sema.air_instructions.items(.data)[@intFromEnum(inst)].bin_op;
            const dest = sbin.lhs.toIndex() orelse return false;
            var is_valloc = false;
            for (ls.alloc_defs.items) |ad| if (ad == dest) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
        if (itg == .dbg_var_ptr or itg == .dbg_var_val) {
            const dop = sema.air_instructions.items(.data)[@intFromEnum(inst)].pl_op.operand;
            const doi = dop.toIndexAllowNone() orelse return false;
            var is_valloc = false;
            for (ls.alloc_defs.items) |ad| if (ad == doi) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
    }
    // prologue（主路同构）：casted/pc_ptr/base＋dispatch＋label0。
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_aref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pc_ptr_idx.toRef(),
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    // var 帧化改写（主路 params 取帧同构：旧 alloc→entry 槽指针，全 flat 替换）。
    // ★ vfp 必须落 dispatch 前（entry 区）：dispatch 后定义不支配 resume 直跳的
    // R1（indirectbr 目标同层兄弟 BB），LLVM verifier 判不支配（zprobe_542253
    // 实证 %42 gep 不支配 loop 内 load/store）。casted/base 本在 dispatch 前无碍。
    {
        var walker = RefWalker{ .sema = sema };
        for (ls.alloc_defs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + @as(u32, @intCast(vi));
            const v_ty = ls.alloc_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, try lw.appendZLabel(0));
    // var 初始化 replay（label0 后首入一次；resume pc≥1 直跳 R1 不经此，语义守恒）。
    try z_main.appendSlice(gpa, init_replay.items);
    // 新 loop 体（体形快道最终形）：＝[前导块, dbg*, setup, R1标, 重派生, call, cmp,
    // cond_br{then:[存pc＋跳EXIT] 发散, else:[尾码, repeat]} 续行]。
    // 语义：首入/每轮 done 续行自 loop 头顺序执行——前导早退块重算（break 出 wrap）；
    // setup 每轮重跑（新子调用）；R1 标定在 setup 后——resume dispatch 直达 R1，
    // 跳过前导与 setup（重调子而非重跑），与臂形 loop lowerCompLoop 同构。
    // 尾码（k+=1）＋repeat 落 cond_br else 臂（done 续行；原生 cond_br 双臂自成
    // LLVM BB，无 no-BB/支配问题）；then 臂发散（存 pc＋跳 EXIT）。
    // 切片卫生：arm_owned 为 owned 快照，append 期 tags/datas 逐项现取（F12）。
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    // ① 前导块＋臂头 dbg（arm_owned[0..pos]；门已保仅 block/dbg）→ new_body。
    for (ls.arm_owned.items[0..ls.pos]) |ai| {
        const at = sema.air_instructions.items(.tag)[@intFromEnum(ai)];
        if (at == .block or at == .dbg_stmt or at == .dbg_empty_stmt) {
            try new_body.append(gpa, ai);
            continue;
        }
        return false; // 前段他物→响亮拒（禁静默复活）
    }
    // setup（子 pc＝0＋args 存子帧；首入顺序执行，重入 dispatch 越过；每轮重跑＝新子调用）。
    const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = sctp.toRef(),
    } } });
    const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
    } } });
    const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = scpp.toRef(), .rhs = zero_u32,
    } } });
    try new_body.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
    for (ls.args.items, 0..) |aref, aj| {
        const apj = Type.fromInterned(ls.ptypes.items[aj]);
        const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
        } } });
        const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = app.toRef(), .rhs = aref,
        } } });
        try new_body.appendSlice(gpa, &.{ app, apst });
    }
    // R1（重入段；setup 值重入不支配，子槽＋task 全新鲜派生）。
    try new_body.append(gpa, try lw.appendZLabel(z_r1_id));
    const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = ctp_r.toRef(),
    } } });
    try new_body.appendSlice(gpa, &.{ ctp_r, ctp_rk });
    const rcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        .operand = ctp_rk.toRef(),
    } } });
    try new_body.append(gpa, rcany);
    const call = try compChildCall(pt, sema, &lw, ls.callee_ref, ls.args.items, t_arg.toRef(), rcany.toRef(), null_opt);
    try new_body.append(gpa, call);
    const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = call.toRef(), .rhs = yielded_ref,
    } } });
    try new_body.append(gpa, cmp);
    const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const r1addr = try lw.appendZLabelAddr(z_r1_id, usize_ref);
    const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
        .lhs = r1addr.toRef(), .rhs = base_idx.toRef(),
    } } });
    const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pcoff.toRef(),
    } } });
    const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
    } } });
    // ④ 判路：原生 cond_br（then 发散／else 续行；双臂自成 LLVM BB，尾码/repeat 落
    // else 臂无 no-BB 问题；cmp 定义在双臂前支配成立）。then＝[存pc＋跳EXIT]；
    // else＝臂尾原码（marker 后尾码：k+=1 类 load/add/store＋dbg＋repeat；
    // call/block/br 他物→响亮拒，禁静默复活）。
    const then_exit = try lw.appendZBr(z_exit_id);
    var else_go: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_go.deinit(gpa);
    for (ls.arm_owned.items[ls.pos + 1 ..]) |ai| {
        const at = sema.air_instructions.items(.tag)[@intFromEnum(ai)];
        if (ai == ls.marker or ai == inner) continue;
        if (at == .repeat or at == .dbg_stmt or at == .dbg_empty_stmt or at == .load or at == .store or at == .store_safe or compPureData(at)) {
            try else_go.append(gpa, ai);
            continue;
        }
        return false; // 尾码他物（call/block/br…）→响亮拒（禁静默复活）
    }
    const susp_br = try lw.appendCondBr(cmp.toRef(), &.{ pcf, r1addr, pcoff, pcoff32, pcst, then_exit }, else_go.items);
    try new_body.append(gpa, susp_br);
    // loop 载荷回写：新体整体替换（骨架成员索引重建；loop 指令 payload 回指）。
    {
        const fresh_loop: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const lbx = fresh_loop.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const old_lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
        if (old_lbody.len != ls.arm_len) return false;
        if (old_lbody[ls.pos] != ls.marker) return false;
        const new_loop_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_body.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_body.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_body.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_loop_pay;
    }
    // 主路：wrap 容器原样附后（骨架不动）。
    try z_main.append(gpa, ls.wrap);
    // 尾（loop 出→跳 DONE＋双尾；臂形 loop 同构）。
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl });
    const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    try z_main.append(gpa, dret);
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-loopbody", .{func_index});
    return true;
}
/// plant-comp 1b-1/2a/3：直线多 z_call（void 子）重驱发射（旧机发射形替换）。
/// 1b-1：void R 单站点；1b-2a：＋非 void R（result 尾 store）＋站点前后纯数据段；
/// P4-5：＋段内普通 `.call`（4e 回退已收编——旧脊柱复跑模型下 call def 复杀；去 liveness＋
/// F-flat 后段代码每段一次物理发射（segs[k] 原样落 else_k 臂），单定义单 kill；跨段 use/实参
/// 走 4b 帧槽 spill（RefWalker 已覆 call extra），LLVM 真支配自然成立，无需旧机 per-chain clone）。
/// 形状门（零变异；他形→false 响亮拒，P3-3 删旧机无回退，矩阵零风险）：顶层 N≥1 z_call＋尾单 ret＋
/// 其余仅 arg/save/dbg/纯段/store；子 void；marker 无非 dbg 用点；无 alloc（1b-4）；
/// 无控制流容器（1b-5）；walker 全 ok 预验（改写段 fail-fast，见下）。
/// 发射（flat 主 body，无 wrap）：
///   [透传] prologue(casted/pc_ptr/base/param loads) dispatch
///   [label 0] pre setup_1 [label R_1] call_1＋cmp＋cond{then:[store pc＋跳EXIT]
///     else:[segs_1 setup_2 [label R_2] call_2＋cmp＋cond{then:.. else:[.. 末站 post＋store?＋跳DONE]}]}
///   [label DONE, ret done] [label EXIT, ret yielded]。
/// 重驱：resume dispatch→R_k 重调子 k（子 frame 持久＋子内部分派，幂等）；首入经 0 做 setup_1。
fn lowerCompPlant1b1(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    // comp 用户返回 R（leaf 同款三级查；Sema zRecordUserRetTy 双 key 登记，见 Sema.zig）。
    // miss→false（零变异；诊断：门首 r_ty 行缺席即此因，见上注释）。
    const r_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |r| break :blk .fromInterned(r);
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |r| break :blk .fromInterned(r);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(go_nav)))) |r| break :blk .fromInterned(r);
        }
        return false;
    };
    // r_ty void/non-void 本函数皆接（1b-1/2a；非 void 走 result 尾 store，见装配）。
    // 主 body 解码＋形状门（只读）。
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    var main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]); // S1：var 化（5b 容器归一下重指）
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    var n_args: u32 = 0;
    for (main_body) |inst| {
        if (tags[@intFromEnum(inst)] == .arg) n_args += 1;
    }
    if (n_args < z_hidden_param_count) return false;
    const n_users: u32 = n_args - z_hidden_param_count;
    var task_arg: ?Air.Inst.Index = null;
    var result_arg: ?Air.Inst.Index = null;
    var ret_inst: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    // 1b-3：多站点＋分段（pre＝首站点前；segs[k]＝站点 k 后诸纯/存，segs[N-1] 即 post）。
    // 1b-5a：臂内站点（arm_sites：cond 直系臂内 z_call；R＝臂内原地重驱，done 自然续行）。
    const ZArmSite = struct {
        owner: Air.Inst.Index, // cond_br 容器（顶层直系）
        then_arm: bool, // true＝then 臂，false＝else 臂
        pos: usize, // 臂内位置（挂起点，splice 切分点）
        marker: Air.Inst.Index,
        inner: Air.Inst.Index,
        callee_ref: Air.Inst.Ref,
        callee_fi: InternPool.Index,
        args: std.ArrayListUnmanaged(Air.Inst.Ref),
        ptypes: std.ArrayListUnmanaged(InternPool.Index),
        child_ty: Type,
        child_r_ty: Type,
    };
    const ZSite = struct {
        marker: Air.Inst.Index,
        /// inner 原生 call（实参 census 源；4a 段源实参门辨内调用点用）。
        inner: Air.Inst.Index,
        callee_ref: Air.Inst.Ref,
        callee_fi: InternPool.Index,
        args: std.ArrayListUnmanaged(Air.Inst.Ref),
        ptypes: std.ArrayListUnmanaged(InternPool.Index),
        child_ty: Type,
        /// 子用户 R（marker 表达式类型；void＝void 子）。P1：非 void 站点 alloc 栈槽（下）。
        child_r_ty: Type,
        /// P1：本站点结果栈 alloc（prologue 精确 R；非 void 站必备，void 站 null）。
        alloc: ?Air.Inst.Index = null,
    };
    var sites: std.ArrayListUnmanaged(ZSite) = .empty;
    defer {
        for (sites.items) |*st| {
            st.args.deinit(gpa);
            st.ptypes.deinit(gpa);
        }
        sites.deinit(gpa);
    }
    var pre_code: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_code.deinit(gpa);
    // P4-2 早退容器溶解表（收集期纯读验证，占位入 pre/segs；发射期段流内展开）。
    var erets: std.ArrayListUnmanaged(ZEarlyRet) = .empty;
    defer {
        for (erets.items) |*e| e.tasks.deinit(gpa);
        erets.deinit(gpa);
    }
    // z_task defs（comp 侧：不入段流，user 须被早退容器链吸收，门后统一验证；
    // 发射链头逐容器派生 bitcast(task_arg)——task_arg 入口参数支配一切）。
    var z_task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_task_defs.deinit(gpa);
    // S1-5b 归一缓冲（容器内联 owned 常驻；main_body 重指其 items）。
    var norm_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer norm_body.deinit(gpa);
    var segs: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (segs.items) |*sg| sg.deinit(gpa);
        segs.deinit(gpa);
    }
    // 4b spill 登记（owned）：跨段用点的段值（去重）＋逐用点（user, val）。
    // 槽位＝登记序，分配见 spill_base（child/zres 后）。
    var spill_vals: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer spill_vals.deinit(gpa);
    const ZSpillUse = struct { user: Air.Inst.Index, val: Air.Inst.Index };
    var spill_uses: std.ArrayListUnmanaged(ZSpillUse) = .empty;
    defer spill_uses.deinit(gpa);
    // 4c marker 跨段登记：非 void marker 任一用点皆登记（含本站段内；发射按有无跨段二选一）。
    const ZSpillMark = struct { marker: Air.Inst.Index, si: usize };
    var zspill_marks: std.ArrayListUnmanaged(ZSpillMark) = .empty;
    defer zspill_marks.deinit(gpa);
    // 1b-5a：臂内站点表（cond 直系臂内单 z_call；他形门段拒）。
    var arm_sites: std.ArrayListUnmanaged(ZArmSite) = .empty;
    defer {
        for (arm_sites.items) |*as| {
            as.args.deinit(gpa);
            as.ptypes.deinit(gpa);
        }
        arm_sites.deinit(gpa);
    }
    // 1b-1/2a/3 直线快道（纯直线：顶层 N≥1 z_call＋尾 ret；臂形（含混合形）
    // 不得入内——臂站收敛在下 5a arm 路径；顶层 z_call 命中即非纯直线→false
    // （1b-5c 他形→false 响亮拒，旧机已删）。
    // 零变异：本 switch 内 try/append 全发生在 arm 路径判定之后，直线解码失败即 false。
    // 门首诊断（r_ty 三级查 miss 静默 false 定位用；恒跑，生产零影响）。
    log.debug("comp {} 5a-gate: r_ty={}", .{ func_index, @intFromEnum(r_ty.toIntern()) });
    // S1-5b 容器归一（零变异延续）：Sema 把条件位调用的 if 包成多语句 block
    // （block{…, z_call B, cond}，bnd-zcall-in-cond 实证 blk5=[dbg,z_call,cond]）；
    // 主扫描只认顶层 marker，此处把“末项 cond＋余项直码”的容器内联展开（单 cond
    // block 沿用旧透视零触动）。展开门：块内须直含 z_call（5b 前站必要性；无 marker
    // 的纯 if（如 early-ret 的 if(!c)return）溶解会破坏下游 5a 容器透视，禁动）＋
    // 余项 ∈ dbg／纯数据／store／z_call；他形（内嵌控制流）保留容器→false（旧机已删）。
    // 臂尾 br 目标即容器，臂体整体丢弃故安全。
    {
        for (main_body) |mb| {
            if (tags[@intFromEnum(mb)] != .block) {
                try norm_body.append(gpa, mb);
                continue;
            }
            const npay = datas[@intFromEnum(mb)].ty_pl.payload;
            const ntmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const nex = ntmp.extraData(Air.Block, npay);
            const nbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[nex.end..][0..nex.data.body_len]);
            // 前站必要性：直含 z_call 才有内联意义，否则沿旧透视（early-ret 案）。
            var has_zcall = false;
            for (nbody) |nb| {
                if (tags[@intFromEnum(nb)] == .@"z_call") {
                    has_zcall = true;
                    break;
                }
            }
            var ok = has_zcall and nbody.len >= 2 and tags[@intFromEnum(nbody[nbody.len - 1])] == .cond_br;
            if (ok) {
                for (nbody) |nb| {
                    const nt = tags[@intFromEnum(nb)];
                    const is_last_cond = nt == .cond_br and nb == nbody[nbody.len - 1];
                    // 末项 cond 唯一允许；余项禁一切控制流（含嵌套 block）。
                    if ((nt == .cond_br or nt == .br or nt == .ret or nt == .ret_safe or nt == .loop or nt == .switch_br or nt == .block) and !is_last_cond) {
                        ok = false;
                        break;
                    }
                    if (!compPureData(nt) and nt != .store and nt != .store_safe and nt != .@"z_call" and nt != .cond_br and nt != .dbg_stmt and nt != .dbg_empty_stmt) {
                        ok = false;
                        break;
                    }
                }
            }
            if (!ok) {
                try norm_body.append(gpa, mb);
                continue;
            }
            try norm_body.appendSlice(gpa, nbody);
        }
        main_body = norm_body.items;
    }
    // P4-1 循环门：顶层＝透传＋单循环容器＋尾 ret 者走循环定位（纯读零变异；
    // 他形→null 落旧路，矩阵零风险）。门在主扫描前：循环体 marker 不在顶层，
    // 旧扫描见之即拒（block 非纯→false），故须先行分流。
    var loop_site: ?ZLoopSite = null;
    var loop_owned = false;
    defer if (loop_owned) {
        if (loop_site) |*ls| {
            ls.args.deinit(gpa);
            ls.ptypes.deinit(gpa);
            ls.alloc_defs.deinit(gpa);
            ls.alloc_tys.deinit(gpa);
            ls.arm_owned.deinit(gpa);
        }
    };
    // P4-1 循环预定位（纯读零 AIR 变异；命中则主扫描内跳过二次定位＋放行顶层 alloc。
    // 旧路恒 null（非循环形定位失败），零触动。）
    // 诊断（定位成败分级：门链唯一缺席即此因，5a-gate 后恒跑，生产零影响）。
    if (zLoopSiteOf(sema, main_body)) |pre_ls| {
        loop_site = pre_ls;
        loop_owned = true;
        log.debug("comp {} loop-site: hit body_line={}", .{ func_index, pre_ls.body_line });
    } else {
        log.debug("comp {} loop-site: miss", .{func_index});
    }
    // P4-2 switch 容器预定位（同 loop 模式：纯读；命中则主扫描跳过容器。与 loop 天然
    // 互斥：wrap 体＝switch_br 非 loop（loop 定位 null）／＝loop 非 switch_br（switch 定位 null）。
    var switch_site: ?ZSwitchSite = null;
    var switch_owned = false;
    defer if (switch_owned) {
        if (switch_site) |*sws| {
            for (sws.arms.items) |*as2| {
                as2.args.deinit(gpa);
                as2.ptypes.deinit(gpa);
                as2.arm_owned.deinit(gpa);
            }
            sws.arms.deinit(gpa);
        }
    };
    if (try zSwitchSiteOf(sema, main_body)) |pre_sws| {
        switch_site = pre_sws;
        switch_owned = true;
        log.debug("comp {} switch-site: hit arms={}", .{ func_index, pre_sws.n_arms });
    }
    // P4-3 直线 var 提升（promotion）收集：顶层 alloc 全登记（leaf／loop `plant var 帧化`
    // 同构：frame 值槽＋entry 派生槽指针＋walker 全改写；void 槽响亮拒）。
    // alloc 只进集合、不进段成员（段门见的是改写后世界；发射零改动）。纯收集零变异；
    // 旧路顶层 alloc 恒拒（数据门），集合恒空零触动。互斥门在后（溶解互斥门处）。
    var straight_allocs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer straight_allocs.deinit(gpa);
    var straight_tys: std.ArrayListUnmanaged(Type) = .empty;
    defer straight_tys.deinit(gpa);
    // P4-3 guard 块登记（识别器认领即入；cond 收集豁免＋段门内边跳过消费；发射随段流原样）。
    var guard_blks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer guard_blks.deinit(gpa);
    for (main_body) |mb| {
        if (tags[@intFromEnum(mb)] != .alloc) continue;
        // 所有权分区：loop 径 var 归 loop（定位器已登记；直线集合排除——否则互斥门误杀
        // loop 形）。剩余顶层 alloc 方为直线候选（他容器＋直线并存由互斥门拒）。
        if (loop_site) |*pls| {
            var owned = false;
            for (pls.alloc_defs.items) |lad| if (lad == mb) {
                owned = true;
                break;
            };
            if (owned) continue;
        }
        const a_ty: Type = datas[@intFromEnum(mb)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return false;
        try straight_allocs.append(gpa, mb);
        try straight_tys.append(gpa, a_ty);
    }
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .arg => {
                seen += 1;
                if (seen == n_users + 1) task_arg = inst;
                if (seen == n_users + 3) result_arg = inst;
            },
            .save_err_return_trace_index, .dbg_stmt, .dbg_empty_stmt => {},
            // var/ptr/inline 留 pass2（随值附着，见下；此处先跳过）。
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            .@"z_task" => {
                // P4-2：z_task＝运行期常量指针派生源（bitcast(task_arg)），不入段流；
                // user 必须被早退容器链吸收（发射链头派生），门后统一验证。记录 defs。
                try z_task_defs.append(gpa, inst);
            },
            .@"z_call" => {
                // 单站点即时解码（owned 先拷后 ensure，F12；失败→false，零变异）。
                const child_r_ty: Type = datas[@intFromEnum(inst)].ty_pl.ty.toType();
                const mp = datas[@intFromEnum(inst)].ty_pl.payload;
                const iidx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
                if (tags[@intFromEnum(iidx)] != .call) return false;
                const icp = datas[@intFromEnum(iidx)].pl_op;
                const icp_pay = icp.payload;
                const na: usize = @intCast(sema.air_extra.items[icp_pay]);
                if (na < z_hidden_param_count) return false;
                const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
                const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
                const cref = icp.operand;
                const cval = (sema.resolveValue(cref) catch return false) orelse return false;
                const cfi = cval.toIntern();
                if (ip.indexToKey(cfi) != .func) return false;
                const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
                const cfinfo = zcu.typeToFunc(cfty) orelse return false;
                if (cfinfo.comptime_bits != 0) return false;
                if (cfinfo.param_types.len < z_hidden_param_count) return false;
                if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
                var st = ZSite{ .marker = inst, .inner = iidx, .callee_ref = cref, .callee_fi = cfi, .args = .empty, .ptypes = .empty, .child_ty = undefined, .child_r_ty = child_r_ty };
                errdefer {
                    st.args.deinit(gpa);
                    st.ptypes.deinit(gpa);
                }
                try st.args.appendSlice(gpa, s_users);
                try st.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
                {
                    zcu.comp.mutex.lock();
                    defer zcu.comp.mutex.unlock();
                    if (zcu.z_expand_active.contains(cfi)) return false;
                    zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
                    zcu.comp.mutex.unlock();
                    defer zcu.comp.mutex.lock();
                    pt.ensureFuncBodyUpToDate(cfi) catch return false;
                    _ = zcu.z_expand_active.swapRemove(cfi);
                }
                st.child_ty = blk: {
                    zcu.comp.mutex.lock();
                    defer zcu.comp.mutex.unlock();
                    const on = ip.indexToKey(cfi).func.owner_nav;
                    if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
                    if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
                    return false;
                };
                try sites.append(gpa, st);
                try segs.append(gpa, .empty);
            },
            .ret, .ret_safe => {
                if (ret_inst != null) return false;
                ret_inst = inst;
            },
            else => {
                const tg = tags[@intFromEnum(inst)];
                // P4-1 循环门：顶层循环容器（单 block 包单 loop）先行定位。
                // 旧扫描至此必拒（block 非纯），故循环形恒至此；定位失败→下行拒
                // （他形循环：whiletrue／多站／嵌套，他轮增量）。
                // 零变异：定位纯读；成功则跳过容器（marker 在臂内，不进 sites）。
                if (tg == .block) {
                    // P4-3 guard 块（安全断言：单 cond＋br 出臂＋unreach 冷臂；直线段流
                    // 原样发射，不入 cond 收集——臂门无站臂恒拒，旧路至此必死）。
                    // 纯识别零变异；非 guard 落下行旧路，零触动。
                    if (zGuardOf(sema, inst)) {
                        try guard_blks.append(gpa, inst);
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} guard blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                    if (loop_site) |*ls| {
                        if (inst == ls.wrap) continue;
                    } else if (zLoopSiteOf(sema, main_body)) |ls| {
                        if (inst == ls.wrap) {
                            loop_site = ls;
                            loop_owned = true;
                            continue;
                        }
                    }
                    // P4-2 switch 容器（预定位命中即跳过；臂内站不进 sites）。
                    if (switch_site) |*sws2| {
                        if (inst == sws2.wrap) continue;
                    }
                }
                if (tg == .cond_br) continue;
                // 单 cond 包裹 block 透视跳过（与下 cond_owner 透视同谓词：体恰一条 cond_br；
                // 他形 block（多语句/非 cond）仍下行拒。零变异：只跳过，不收集。）
                if (tg == .block) {
                    const wpay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const wtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const wex = wtmp.extraData(Air.Block, wpay);
                    if (wex.data.body_len == 1) {
                        const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wex.end..][0..wex.data.body_len]);
                        if (tags[@intFromEnum(wbody[0])] == .cond_br) {
                            // P4-3：then 携实码的早退体块先走溶解认领（旧透视承载不了
                            // divergent 实码臂，下行恒拒；裸 ret 形沿旧透视，零触动）。
                            // 认领失败仍落旧透视（他形→下行既有路径）。
                            if (zThenHasBody(sema, wbody[0])) {
                                if (try zEarlyRetOf(sema, inst, z_task_defs.items)) |er| {
                                    try erets.append(gpa, er);
                                    if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                                    log.debug("comp {} early-ret dissolve blk={} (single-cond divert)", .{ func_index, @intFromEnum(inst) });
                                    continue;
                                }
                            }
                            continue;
                        }
                    }
                    // P3-2 early-exit：首站前单 early 块跳过（门后透视交验认领；
                    // 他形（站后／多块／非 early）下行拒，零变异）。
                    if (sites.items.len == 0) {
                        if (zEarlyExitOf(sema, inst, main_body, n_users) != null) {
                            log.debug("comp {} early-exit prescan hit", .{func_index});
                            continue;
                        }
                    }
                    // P4-2 早退容器溶解认领（任意段位：pre/站后；old early-exit 形
                    // （谓词 arg 源）已被上行 prescan 认领，此处只收 old 不识别的——
                    // 链长>1／谓词源非 arg。占位入段流，发射期展开（emitSegFlow）。
                    if (try zEarlyRetOf(sema, inst, z_task_defs.items)) |er| {
                        try erets.append(gpa, er);
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} early-ret dissolve blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                    // P4-2 catch 容器认领（bnd-try-yield：fallible call 双路汇聚，
                    // 无挂起无站）。占位 pre_code（容器前站序保；R0 原样发射——块内
                    // cond_br 双臂自成 LLVM BB）；容器结果跨挂起由 4b/4d 登记复用
                    // （block 值如普通 pre 值：帧槽存取）。他形（handler 体／嵌套）
                    // 下行拒，零变异。
                    if (zCatchOf(sema, inst)) {
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} catch container blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                }
                // 分段纯指令＋分段局部 store（原子存之外）＋段内普通 call（P4-5 收编）。
                // 4e 回退曾拒 `.call`（旧脊柱复跑模型：同一 def 首入路/R 路复杀，t7b
                // %%48/%%35 为证）。去 liveness＋F-flat 后段代码每段一次物理发射（segs[k]
                // 原样落 else_k 臂；pre 落 R0 首入区），call def 单定义单 kill；跨段 use/
                // 实参由 4b 帧槽 spill 接管（RefWalker 已覆 call extra），LLVM 真支配自然
                // 成立——与 C/C++ 计算 goto 同构，无需旧机 per-chain clone。
                // 控制流/alloc 等→他形。
                // 1b-5a：顶层直系 cond_br 容器（单 cond＋双臂终结＋臂内单 z_call，他形→1b-5b/c）
                // 交臂收集器处理；此处跳过（门后 survey 交验，零变异）。
                // P4-1 循环容器已上行认领（成功即 continue），至此的 block 皆他形。
                // P4-1：循环形顶层 alloc/store 进 pre_code（var 帧化改写后死 replay；
                // store 恒 var-alloc 源（前导门已保），改写 walker 全换新 operand 无孤儿；
                // dbg_var_ptr 附着不断，pass2 门）。
                // 旧路 loop_site 恒 null（预定位失败），alloc/store 仍下行拒，零触动。
                if (loop_site != null and (tg == .alloc or tg == .store or tg == .store_safe)) {
                    if (tg != .alloc) {
                        const sbin = datas[@intFromEnum(inst)].bin_op;
                        const dest = sbin.lhs.toIndex() orelse return false;
                        var dest_is_valloc = false;
                        if (loop_site) |*vls| for (vls.alloc_defs.items) |ad| if (ad == dest) {
                            dest_is_valloc = true;
                            break;
                        };
                        if (!dest_is_valloc) return false;
                    }
                    try pre_code.append(gpa, inst);
                    continue;
                }
                // P4-3：直线 var 提升 admit（loop 臂同构，loop_site 无关：alloc 只登记（上集合，
                // 不进段）；store(_safe) 须 dest∈集合（改写后 dest＝槽指针，段内发射）；
                // 非集合 store 落下行旧路（store 豁免在数据门）；dbg 系主扫描恒跳过（上行），
                // pass2 凭集合附着。旧路顶层 alloc／外指 store 仍下行拒，零触动。
                if (tg == .alloc) {
                    var known = false;
                    for (straight_allocs.items) |sa| if (sa == inst) {
                        known = true;
                        break;
                    };
                    if (known) continue;
                }
                if (tg == .store or tg == .store_safe) {
                    const sbin = datas[@intFromEnum(inst)].bin_op;
                    var is_vstore = false;
                    if (sbin.lhs.toIndexAllowNone()) |dest| {
                        for (straight_allocs.items) |sa| if (sa == dest) {
                            is_vstore = true;
                            break;
                        };
                    }
                    if (is_vstore) {
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        continue;
                    }
                }
                // 纯投影族（slice/聚合派生：无副作用无控制，与 bitcast 同类；P4-3 slice-derive）。
                // surgical：只开主扫描门（段内直连），compPureData 不动（D 纯形克隆门零触动）。
                if (!compPureData(tg) and tg != .store and tg != .store_safe and tg != .call and
                    tg != .wrap_errunion_payload and tg != .wrap_errunion_err and tg != .wrap_optional and
                    tg != .ptr_add and tg != .array_elem_val) return false;
                // P4-2 switch：容器后尾码（dbg/load）不收集——lowerCompSwitch 尾码统一
                // 发射（块后语义）；收集则 4b pre spill 存误发（use-before-def，zassert 实证）。
                if (switch_site == null) {
                    if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                }
            },
        }
    }
    // 1b-5a：臂内站点收集（survey 体树定位；顶层直系单 cond＋双臂终结＋臂内单 z_call；
    // 他形→false 零变异。门后 survey 交验＋发射，见下。）
    var survey5 = CfgSurvey{};
    defer survey5.deinit(gpa);
    try survey5.run(sema, func_index, main_body);
    // 顶层 cond 容器唯一（阻断判据：双 cond／cond＋顶层站点→他形）。
    // 透视：Sema 常把 if 包成 block{cond_br{...}}（comp-if-yield-min.comp 实证：
    // %6=block{cond_br{then:[dbg,z_call,br],else:[dbg,z_call,br]}}），cond 非顶层
    // 直系而是 block 直系子体。门经单层 block 透视找唯一 cond：纯透视（顶层直系
    // cond＋单 block 包 cond 二选一；双 cond／双 block／block 内多语句→他形）。
    // 发射仍 cond 原位 splice（容器不动，值走 frame）。
    var cond_owner: ?Air.Inst.Index = null;
    var cond_wrap: ?Air.Inst.Index = null; // block 透视时的外层 block（直系形时 null）
    var early_exit: ?ZEarlyExit = null; // P3-2：首站前单 early 块（R0 求值，装配认领）
    var seen_top_site = false; // P3-2：early 须在首个顶层 z_call 之前（扫序位置判据）
    for (main_body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (tg == .@"z_call") seen_top_site = true;
        if (tg == .cond_br) {
            if (cond_owner != null) return false;
            cond_owner = inst;
            continue;
        }
        if (tg != .block) continue;
        // P4-3：guard 块不参与 cond_owner（cond 随段流原样发射；单／多语句分支同豁免，
        // guard 恒单 cond，直接跳过认领）。
        if (zGuardOf(sema, inst)) continue;
        // P4-1：循环容器跳过（骨架原位保留，survey 不认领；旧路 loop_site 恒 null 零触动）。
        if (loop_site) |*sls| if (inst == sls.wrap) continue;
        // P4-2：switch 容器跳过（骨架原位保留，臂站不入 cond/arm 收集）。
        if (switch_site) |*sws4| if (inst == sws4.wrap) continue;
        // 单层透视：block 体须恰一条 cond_br；多语句块先试 P3-2 early-exit
        // （首站前单块；站后／多块／非 early→false 原行为，零变异）。
        const bpay = datas[@intFromEnum(inst)].ty_pl.payload;
        const btmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const bex = btmp.extraData(Air.Block, bpay);
        if (bex.data.body_len != 1) {
            // P4-2：早退容器（溶解表命中）不参与 cond_owner（cond 随段流展开发射）。
            var is_er = false;
            for (erets.items) |*e| if (e.blk == inst) {
                is_er = true;
                break;
            };
            if (is_er) continue;
            // P4-2：catch 容器（fallible 双路汇聚，识别同主扫描）不入 cond 收集
            // （cond 在容器内随骨架原样发射；站后位也放行——catch 站后不设 early）。
            if (zCatchOf(sema, inst)) continue;
            if (seen_top_site or early_exit != null) return false;
            early_exit = zEarlyExitOf(sema, inst, main_body, n_users) orelse return false;
            log.debug("comp {} early-exit gate hit", .{func_index});
            continue;
        }
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        // P4-3：溶解认领的单 cond 块不参与 cond_owner（cond 随段流溶解展开；
        // 多语句块豁免在上分支（is_er），单语句块此处补齐——否则互斥门误杀）。
        var is_er = false;
        for (erets.items) |*e| if (e.blk == inst) {
            is_er = true;
            break;
        };
        if (is_er) continue;
        if (tags[@intFromEnum(bbody[0])] != .cond_br) return false;
        if (cond_owner != null) return false;
        cond_owner = bbody[0];
        cond_wrap = inst;
    }
    // 可达体成员集（门扫描过滤孤儿引用；构建后各全 flat 门共享）。
    var reach_set: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer reach_set.deinit(gpa);
    try zReachableSet(sema, main_body, &reach_set);
    // P4-2 溶解互斥门（零变异）：早退容器仅 flat 直线形（发射段流内展开）；
    // 臂形（cond_owner）／循环形（loop_site）并存→他形响亮拒。
    if (erets.items.len > 0 and cond_owner != null) return false;
    // P4-3 直线 var 提升互斥门（零变异）：直线槽仅 flat 直线装配知晓；臂形
    // （cond_owner／arm）／循环形（loop_site）／switch 形并存→他形响亮拒
    // （彼等装配不知直线槽，改写缺席即悬空）。
    if (straight_allocs.items.len > 0 and (cond_owner != null or arm_sites.items.len != 0 or loop_site != null or switch_site != null)) return false;
    // z_task user 门（零变异）：user ⊆ 早退容器链∪dbg（链头派生覆盖；段内直用/容器外→
    // 他形——z_task 为 task 参数派生源，段内重派生能力 he 轮增量）。
    for (z_task_defs.items) |zd| {
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == zd) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = zd });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                else => {
                    var in_chain = false;
                    for (erets.items) |*e| {
                        const tmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                        const bx = tmp2.extraData(Air.Block, datas[@intFromEnum(e.blk)].ty_pl.payload);
                        const bd: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bx.end..][0..bx.data.body_len]);
                        for (bd[0 .. bd.len - 1]) |m| if (m == user) {
                            in_chain = true;
                            break;
                        };
                        if (in_chain) break;
                    }
                    if (!in_chain) return false;
                },
            }
        }
    }
    if (cond_owner) |co| {
        // J1-5c（臂站＋尾站）：顶层站点＝尾站，与 cond 共存放行（交验门在后；零变异）。
        // 臂快照（survey 期零 append，借用稳定；只读 then/else 两臂）。
        const cx5 = blk: {
            const tmp5: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            break :blk tmp5.extraData(Air.CondBr, datas[@intFromEnum(co)].pl_op.payload);
        };
        const then5: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5.end..][0..cx5.data.then_body_len]);
        const else5: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5.end + cx5.data.then_body_len ..][0..cx5.data.else_body_len]);
        // 双臂须显式终结（终结器闭合：br／ret 系；fall-off 臂→他形）。
        for ([2][]const Air.Inst.Index{ then5, else5 }) |arm| {
            if (arm.len == 0) return false;
            const lt = tags[@intFromEnum(arm[arm.len - 1])];
            if (lt != .br and lt != .ret and lt != .ret_safe) return false;
        }
        // 逐臂单 z_call 收集（臂内他形：多 marker／控制流／call／alloc→他形）。
        var arm_i: u32 = 0;
        for ([2][]const Air.Inst.Index{ then5, else5 }) |arm| {
            var found: ?usize = null;
            for (arm, 0..) |ai, k| {
                if (tags[@intFromEnum(ai)] == .@"z_call") {
                    if (found != null) return false;
                    found = k;
                }
            }
            const pos = found orelse return false; // 无站点臂→他形（5b 单臂／纯控）
            const marker = arm[pos];
            // marker 即时解码（顶层站点同款 owned 先拷；失败→false 零变异）。
            const child_r_ty: Type = datas[@intFromEnum(marker)].ty_pl.ty.toType();
            const mp = datas[@intFromEnum(marker)].ty_pl.payload;
            const iidx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
            if (tags[@intFromEnum(iidx)] != .call) return false;
            const icp = datas[@intFromEnum(iidx)].pl_op;
            const icp_pay = icp.payload;
            const na: usize = @intCast(sema.air_extra.items[icp_pay]);
            if (na < z_hidden_param_count) return false;
            const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
            const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
            const cref = icp.operand;
            const cval = (sema.resolveValue(cref) catch return false) orelse return false;
            const cfi = cval.toIntern();
            if (ip.indexToKey(cfi) != .func) return false;
            const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
            const cfinfo = zcu.typeToFunc(cfty) orelse return false;
            if (cfinfo.comptime_bits != 0) return false;
            if (cfinfo.param_types.len < z_hidden_param_count) return false;
            if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
            var ast = ZArmSite{ .owner = co, .then_arm = arm_i == 0, .pos = pos, .marker = marker, .inner = iidx, .callee_ref = cref, .callee_fi = cfi, .args = .empty, .ptypes = .empty, .child_ty = undefined, .child_r_ty = child_r_ty };
            errdefer {
                ast.args.deinit(gpa);
                ast.ptypes.deinit(gpa);
            }
            try ast.args.appendSlice(gpa, s_users);
            try ast.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(cfi)) return false;
                zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(cfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(cfi);
            }
            ast.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const on = ip.indexToKey(cfi).func.owner_nav;
                if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            // D 纯形：void 子（非 void→5b/c，zres 回迁见 P1；5a 纯臂 void-only）。
            if (child_r_ty.toIntern() != .void_type) return false;
            // D 纯形臂：前段仅行号装饰（R_sel 选路臂首入一次，重驱越过，下游不可见）；
            // marker 紧随终结 br（臂内无后段，后段→5c）；余形→他形，零变异。
            for (arm, 0..) |ai, k| {
                if (k == pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (at == .br) {
                    if (k != pos + 1) return false;
                    continue;
                }
                if (k > pos) return false;
                if (at != .dbg_stmt and at != .dbg_empty_stmt) return false;
            }
            // 站点实参须 prologue 支配（.arg／常量直用；段值／非 void marker→5b/c）。
            // 常量＝toIndex null（字面量内联进 extra，无 inst）；.arg＝prologue 支配。
            // void marker 无值（发射丢弃）；非 void marker 跨挂起值→5b/c。
            for (ast.args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                var is_m = false;
                for (arm_sites.items) |prev| {
                    if (prev.marker == oi) {
                        is_m = true;
                        break;
                    }
                }
                if (is_m) return false;
                for (sites.items) |pst| {
                    if (pst.marker == oi) return false;
                }
                // 非 .arg 非 marker 的段值（pre／臂内 def）→5b/c（臂内重驱不支配）。
                return false;
            }
            try arm_sites.append(gpa, ast);
            arm_i += 1;
        }
        if (arm_sites.items.len != 2) return false;
        log.debug("comp {} 5a-arms: n={}", .{ func_index, arm_sites.items.len });
    }
    // P4-1 循环门（顶层 sites/arm 皆空＋loop_site 命中者走循环分支；他形已上行拒）。
    // 互斥：sites/arm 任一非空→loop_site 恒 null（定位器见顶层 z_call/cond 即 null，
    // 结构上互斥；此处再显式断言，双保险）。
    // 循环 marker 解码（sites 同款 owned 先拷；失败→false 零变异）。
    if (loop_site) |*ls| {
        if (sites.items.len != 0 or arm_sites.items.len != 0) return false;
        // P4-2：早退容器与循环形互斥（循环发射路径无溶解展开，他轮增量）。
        if (erets.items.len > 0) return false;
        const icp = datas[@intFromEnum(ls.inner)].pl_op;
        const icp_pay = icp.payload;
        const na: usize = @intCast(sema.air_extra.items[icp_pay]);
        if (na < z_hidden_param_count) return false;
        const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
        const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
        const cref = icp.operand;
        const cval = (sema.resolveValue(cref) catch return false) orelse return false;
        const cfi = cval.toIntern();
        if (ip.indexToKey(cfi) != .func) return false;
        const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
        const cfinfo = zcu.typeToFunc(cfty) orelse return false;
        if (cfinfo.comptime_bits != 0) return false;
        if (cfinfo.param_types.len < z_hidden_param_count) return false;
        if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
        try ls.args.appendSlice(gpa, s_users);
        try ls.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
        ls.callee_ref = cref;
        ls.callee_fi = cfi;
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            if (zcu.z_expand_active.contains(cfi)) return false;
            zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
            zcu.comp.mutex.unlock();
            defer zcu.comp.mutex.lock();
            pt.ensureFuncBodyUpToDate(cfi) catch return false;
            _ = zcu.z_expand_active.swapRemove(cfi);
        }
        ls.child_ty = blk: {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            const on = ip.indexToKey(cfi).func.owner_nav;
            if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
            if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
            return false;
        };
        // P4-1 立柱：void 子（非 void 子值流他轮增量，零变异）。
        if (ls.child_r_ty.toIntern() != .void_type) return false;
        // P4-2 cond 位消费站补全（cond_site：inner 现解 callee/args/child_ty，体站同款；
        // 值流＝bool 直作 cond 位——cond_child_r_ty 非 void（装配 load 回读）；
        // 子帧异型容（child 槽 max union，装配区对齐验）；实参 prologue 支配）。
        if (ls.cond_site) {
            if (ls.cond_child_r_ty.toIntern() == .void_type) return false;
            const cicp = datas[@intFromEnum(ls.cond_inner)].pl_op;
            const cicp_pay = cicp.payload;
            const c_na: usize = @intCast(sema.air_extra.items[cicp_pay]);
            if (c_na < z_hidden_param_count) return false;
            const c_ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[cicp_pay + 1 ..][0..c_na]);
            const cs_users: []const Air.Inst.Ref = c_ica[0 .. c_na - z_hidden_param_count];
            const ccref = cicp.operand;
            const ccval = (sema.resolveValue(ccref) catch return false) orelse return false;
            const ccfi = ccval.toIntern();
            if (ip.indexToKey(ccfi) != .func) return false;
            const ccfty = Type.fromInterned(ip.indexToKey(ccfi).func.ty);
            const ccfinfo = zcu.typeToFunc(ccfty) orelse return false;
            if (ccfinfo.comptime_bits != 0) return false;
            if (ccfinfo.param_types.len < z_hidden_param_count) return false;
            if (cs_users.len != ccfinfo.param_types.len - z_hidden_param_count) return false;
            try ls.cond_args.appendSlice(gpa, cs_users);
            try ls.cond_ptypes.appendSlice(gpa, ccfinfo.param_types.get(ip)[0..ccfinfo.param_types.len]);
            ls.cond_callee_ref = ccref;
            ls.cond_callee_fi = ccfi;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(ccfi)) return false;
                zcu.z_expand_active.put(gpa, ccfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(ccfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(ccfi);
            }
            ls.cond_child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const con = ip.indexToKey(ccfi).func.owner_nav;
                if (zcu.frame_ty_of.get(ccfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(con)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            for (ls.cond_args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                return false;
            }
        }
        // P4-1 立柱：挂起臂体 discipline（leaf 嵌套 splice 同构前置版——门段纯读交验，
        // 零变异；装配复用同一快照，禁二次定位漂移）。
        // 臂内余项 ∈ dbg／纯数据／load／store／br（cond 求值外＋i+=1 尾＋回跳；call→他轮）。
        // marker 紧随终结 br（臂内无后段之外的后段——后段即臂尾码，splice 双置放切分）。
        // 实参须 prologue 支配（.arg／常量直用；段值／marker→他轮，臂内重驱不支配）。
        // 体形（body_line）走体门（下分支）；两形实参支配门共享（末尾）。
        if (ls.body_line) {
            // 体快照一致（回写目标 loop 载荷现取；F12）＋体 discipline 双保险复核
            // （定位器已验全量，此处仅防 append 期漂移：结构位＋禁入项）。
            const tmp_b: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const lbx_b = tmp_b.extraData(Air.Block, datas[@intFromEnum(ls.loop_body)].ty_pl.payload);
            const lbody_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx_b.end..][0..lbx_b.data.body_len]);
            if (lbody_b.len != ls.arm_len) return false;
            if (lbody_b[ls.pos] != ls.marker) return false;
            if (tags[@intFromEnum(lbody_b[lbody_b.len - 1])] != .repeat) return false;
            for (lbody_b, 0..) |ai, k| {
                if (k == ls.pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (k < ls.pos) {
                    if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
                    if (at == .block) continue; // 前导早退块（定位器已验单 cond 早退）
                    return false;
                }
                if (k == lbody_b.len - 1) {
                    if (at != .repeat) return false;
                    continue;
                }
                if (at == .call or at == .br or at == .cond_br or at == .block or at == .loop) return false;
            }
        } else {
            const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(ls.cond)].pl_op.payload);
            const arm: []const Air.Inst.Index = if (ls.then_arm)
                @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            if (arm.len != ls.arm_len) return false;
            if (arm[ls.pos] != ls.marker) return false;
            for (arm, 0..) |ai, k| {
                if (k == ls.pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (at == .br) {
                    if (k != ls.pos + 1 and k != arm.len - 1) return false;
                    continue;
                }
                if (k > ls.pos and k != arm.len - 1 and k != arm.len - 2) {
                    if (!compPureData(at) and at != .store and at != .store_safe and at != .load and at != .dbg_stmt and at != .dbg_empty_stmt) return false;
                } else if (k < ls.pos) {
                    if (at != .dbg_stmt and at != .dbg_empty_stmt) return false;
                }
            }
        }
        // 两形共享：实参须 prologue 支配（.arg／常量直用；段值／marker→他轮）。
        for (ls.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            return false;
        }
    }
    // P4-2 switch 容器门（臂站解码＋discipline；loop 门同构。互斥：sites/arm/loop/erets
    // 皆空（定位器纯读已保结构互斥，此处显式断言双保险）。选路值（switch operand）
    // prologue 支配（.arg／常量——首驱前已定，resume 直达臂内 R 越过后稳态）。
    // 臂 discipline：定位器已验（dbg＋单 z_call＋尾 br 出容器）；此处解码＋实参门。
    if (switch_site) |*sws| {
        if (sites.items.len != 0 or arm_sites.items.len != 0 or loop_site != null) return false;
        if (erets.items.len > 0) return false;
        if (ret_inst == null) return false;
        const sw_op = sema.air_instructions.items(.data)[@intFromEnum(sws.sw)].pl_op.operand;
        if (sw_op.toIndexAllowNone()) |soi| {
            if (tags[@intFromEnum(soi)] != .arg) return false;
        }
        for (sws.arms.items) |*as2| {
            // P4-2 立柱：void 子（非 void 臂值流他轮增量，零变异）。
            if (as2.child_r_ty.toIntern() != .void_type) return false;
            const sicp = datas[@intFromEnum(as2.inner)].pl_op;
            const sicp_pay = sicp.payload;
            const s_na: usize = @intCast(sema.air_extra.items[sicp_pay]);
            if (s_na < z_hidden_param_count) return false;
            const s_ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[sicp_pay + 1 ..][0..s_na]);
            const ss_users: []const Air.Inst.Ref = s_ica[0 .. s_na - z_hidden_param_count];
            const scref = sicp.operand;
            const scval = (sema.resolveValue(scref) catch return false) orelse return false;
            const scfi = scval.toIntern();
            if (ip.indexToKey(scfi) != .func) return false;
            const scfty = Type.fromInterned(ip.indexToKey(scfi).func.ty);
            const scfinfo = zcu.typeToFunc(scfty) orelse return false;
            if (scfinfo.comptime_bits != 0) return false;
            if (scfinfo.param_types.len < z_hidden_param_count) return false;
            if (ss_users.len != scfinfo.param_types.len - z_hidden_param_count) return false;
            try as2.args.appendSlice(gpa, ss_users);
            try as2.ptypes.appendSlice(gpa, scfinfo.param_types.get(ip)[0..scfinfo.param_types.len]);
            as2.callee_ref = scref;
            as2.callee_fi = scfi;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(scfi)) return false;
                zcu.z_expand_active.put(gpa, scfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(scfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(scfi);
            }
            as2.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const son = ip.indexToKey(scfi).func.owner_nav;
                if (zcu.frame_ty_of.get(scfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(son)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            // 实参 prologue 支配（.arg／常量）。
            for (as2.args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                return false;
            }
        }
    }
    if (sites.items.len == 0 and arm_sites.items.len == 0 and loop_site == null and switch_site == null) return false;
    // J1-5c 形（臂站＋尾站；5a＝sites 为空；直线＝arms 为空）。
    // S1-5b pre-driver 分区（sites 主序＝main 序，pre 恒前缀；npre＝锚点前 marker 数；
    // step-1 单 driver＋零尾站，co_cond 须直指该 marker）。
    var npre: usize = 0;
    if (cond_owner != null and arm_sites.items.len == 2) {
        const anchor5 = cond_wrap orelse cond_owner.?;
        var seen_anchor = false;
        for (main_body) |mb| {
            if (mb == anchor5) {
                seen_anchor = true;
                continue;
            }
            if (seen_anchor) continue;
            for (sites.items) |st| {
                if (st.marker == mb) npre += 1;
            }
        }
    }
    const is_5c: bool = arm_sites.items.len == 2 and sites.items.len > 0 and npre == 0;
    const is_5b: bool = blk: {
        if (arm_sites.items.len != 2 or npre != 1 or sites.items.len != 1) break :blk false;
        const co5 = cond_owner orelse break :blk false;
        const cc: Air.Inst.Ref = datas[@intFromEnum(co5)].pl_op.operand;
        const cci = cc.toIndexAllowNone() orelse break :blk false;
        break :blk cci == sites.items[0].marker;
    };
    const zret = ret_inst orelse return false;
    // 尾 ret 须居尾（首入 fallthrough 即 done；leaf 统一尾同构）。
    if (main_body[main_body.len - 1] != zret) return false;
    // D 臂形非 void：ret 操作数须常量（5a res_store 直引；5c 尾站 res_store 接管，此门跳过）。
    var zret_val: ?Air.Inst.Ref = null;
    if (arm_sites.items.len == 2 and sites.items.len == 0 and r_ty.toIntern() != .void_type) {
        const zop: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        if (zop.toIndexAllowNone() != null) return false;
        zret_val = zop;
    }
    log.debug("comp {} 5a-ret: ok sites={} arms={}", .{ func_index, sites.items.len, arm_sites.items.len });
    // P4-1 循环快道（loop_site 命中即承接装配；下行直线／臂形门全系该形假设，
    // 循环形落入即变异（var-alloc 改写／dbg 附着）后装配门拒→残留泄漏，故此处短路）。
    // 循环下行（params 取帧／spill／dbg pass2／实参源门…）全系直线／臂形假设——
    // 对循环形（sites/arm 恒空相对）恒拒或恒空转：spill 登记（段值扫描）恒空、
    // 实参源门（sites 遍历）恒空。唯 dbg pass2（段附着查找）恒落空→false 误杀，
    // 故循环形须先行短路（改写＋装配直承，见改写区 params 取帧／var 帧化＋装配区
    // lowerCompLoop；复用同一快照，禁二次定位）。
    // 体形（body_line）前导短路判据：顶层透传除 alloc／store（var-alloc 源）／
    // var-ptr（alloc 源）／行号／尾 load 外只容 wrap＋ret，他物→下行旧路（零变异）。
    // 臂形恒下行旧路（旧路 loop_site 恒 null 零触动，改写区 var 帧化恒生效）。
    if (loop_site) |*pre_ls| if (pre_ls.body_line) {
        var body_pre_ok = true;
        for (main_body) |mb| {
            const mtg = tags[@intFromEnum(mb)];
            if (mtg == .block or mtg == .ret or mtg == .ret_safe) continue;
            if (mtg == .arg or mtg == .save_err_return_trace_index) continue;
            if (mtg == .dbg_stmt or mtg == .dbg_empty_stmt) continue;
            if (mtg == .alloc) continue;
            if (mtg == .store or mtg == .store_safe) {
                const sbin = datas[@intFromEnum(mb)].bin_op;
                const dest = sbin.lhs.toIndex() orelse {
                    body_pre_ok = false;
                    break;
                };
                var dest_is_valloc = false;
                for (pre_ls.alloc_defs.items) |ad| if (ad == dest) {
                    dest_is_valloc = true;
                    break;
                };
                if (!dest_is_valloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (mtg == .dbg_var_ptr or mtg == .dbg_var_val or mtg == .dbg_arg_inline) {
                const dop = datas[@intFromEnum(mb)].pl_op.operand;
                const doi = dop.toIndexAllowNone() orelse {
                    body_pre_ok = false;
                    break;
                };
                if (tags[@intFromEnum(doi)] != .alloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (mtg == .load) continue; // 第二刀尾 load（return i；下游尾收敛认领）
            body_pre_ok = false;
            break;
        }
        if (body_pre_ok) {
            // 非 void R 尾收敛复核（第二刀门上移，零变异；装配内同判防御复核）。
            if (r_ty.toIntern() != .void_type) {
                const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
                if (zop.toIndexAllowNone()) |zoi| {
                    if (pre_ls.alloc_defs.items.len != 1) return false;
                    if (sema.air_instructions.items(.tag)[@intFromEnum(zoi)] != .load) return false;
                    const ldty = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.ty.toType();
                    if (ldty.toIntern() != r_ty.toIntern()) return false;
                }
            }
            log.debug("comp {} bodyfast: enter", .{func_index});
            return try lowerCompLoopBodyFast(pt, sema, func_index, r_ty, n_users, pre_ls);
        }
    };
    // D 分区（门后零变异：纯 list append，OOM 即 false）：pre_code 按 cond 容器位置
    // 切真前段（R0）与后段（Ra）。Sema 序保：pre_code 保持 main_body 序，切分点唯一。
    var pre_pre: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_pre.deinit(gpa);
    var pre_post: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_post.deinit(gpa);
    if (cond_owner != null and arm_sites.items.len == 2) {
        const anchor = cond_wrap orelse cond_owner.?;
        var past_anchor = false;
        for (main_body) |mb| {
            if (mb == anchor) {
                past_anchor = true;
                continue;
            }
            for (pre_code.items) |m| if (m == mb) {
                try (if (past_anchor) &pre_post else &pre_pre).append(gpa, m);
            };
        }
        // D 分区（门后零变异）：pre_code 按 cond 容器位置切分（纯形恒空，门已保）。
    }
    // D 纯形分区门（零变异延续）：真前段仅行号（R0 首入一次）；后段仅可克隆纯形
    // （store［const 值＋result 链 dest］／行号；Ra-dup 逐臂新鲜克隆，5c 再推广）。
    // 他形→false（5c：pre/post 切分＋carriers 推广时放宽）。
    if (cond_owner != null and sites.items.len == 0 and arm_sites.items.len == 2) {
        for (pre_pre.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            if (ptg != .dbg_stmt and ptg != .dbg_empty_stmt) return false;
        }
        for (pre_post.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            switch (ptg) {
                .dbg_stmt, .dbg_empty_stmt => {},
                .store, .store_safe => {
                    const pbin = sema.air_instructions.items(.data)[@intFromEnum(ppi)].bin_op;
                    if (pbin.rhs.toIndexAllowNone() != null) return false; // 值须常量（SSA 不跨段）
                    if (!destIsResultChain(sema, pbin.lhs, result_arg)) return false;
                },
                else => return false,
            }
        }
    }
    // J1-5c 门（零变异延续）：真前段仅行号；尾前纯段仅纯数据（JOIN 一次执行，值跨挂起
    // 走 spill 登记；调用／控制流／alloc→他形）。5a 纯形门在上（sites 为空时生效）。
    if (is_5c) {
        for (pre_pre.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            if (ptg != .dbg_stmt and ptg != .dbg_empty_stmt) return false;
        }
        for (pre_post.items) |ppi| {
            if (!compPureData(tags[@intFromEnum(ppi)])) return false;
        }
    }
    // S1-5b zret 门：非 void R 时 ret 操作数须常量或 post 码内定义（SINK 一次求值；
    // .arg／跨段 SSA 不支配 SINK，禁）。post 码落 segs[0]（B 先解码致 sites 非空，
    // 后码入段）；判定并入，发射并入 pre_post（SINK 唯一发射）。
    if (is_5b and r_ty.toIntern() != .void_type) {
        const zop5 = datas[@intFromEnum(zret)].un_op;
        if (zop5.toIndexAllowNone()) |zoi| {
            var in_post = false;
            for (pre_post.items) |m| if (m == zoi) {
                in_post = true;
                break;
            };
            if (!in_post) for (segs.items[0].items) |m| if (m == zoi) {
                in_post = true;
                break;
            };
            if (!in_post) return false;
        }
    }
    // S1：post 码（segs[0]，同上）并入 pre_post（SINK 一次执行；零变异 owned 拷）。
    if (is_5b) try pre_post.appendSlice(gpa, segs.items[0].items);
    // dbg 随值走 pass2（根治用点悬空：var/ptr/inline 的 pl_op.operand 落段值→附着源段尾；
    // 常量/.arg 源支配全函数→置顶；marker/ret 源→他形响亮拒，禁悬空）。
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                const dop = datas[@intFromEnum(inst)].pl_op.operand;
                const oi = dop.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                // P4-2：z_task 源 dbg drop（z_task 不入段流，发射链头派生无固定附着点；
                // 纯装饰无值语义，认账）。
                {
                    var is_ztask = false;
                    for (z_task_defs.items) |zd| if (zd == oi) {
                        is_ztask = true;
                        break;
                    };
                    if (is_ztask) continue;
                }
                // marker 源：void 子（发射丢弃无替代）→响亮拒；非 void 子→附本站后段，
                // 改写期 load remap 覆盖（load 居 else 头支配段尾）。
                var is_marker = false;
                for (sites.items, 0..) |st, si| {
                    if (st.marker != oi) continue;
                    is_marker = true;
                    if (st.child_r_ty.toIntern() == .void_type) return false;
                    try segs.items[si].append(gpa, inst);
                    break;
                }
                if (is_marker) continue;
                if (oi == zret) return false;
                var done = false;
                for (pre_code.items) |m| if (m == oi) {
                    try pre_code.append(gpa, inst);
                    done = true;
                    break;
                };
                if (!done) {
                    for (segs.items) |*sg| {
                        for (sg.items) |m| if (m == oi) {
                            try sg.append(gpa, inst);
                            done = true;
                            break;
                        };
                        if (done) break;
                    }
                }
                if (!done) {
                    // P4-3：直线 var 源 dbg 附着（operand＝集合 alloc；附 pre_code 首入一次，
                    // 支配全用——改写后 operand 即槽指针，一次附着无复活）。
                    for (straight_allocs.items) |sa| if (sa == oi) {
                        try pre_code.append(gpa, inst);
                        done = true;
                        break;
                    };
                }
                if (!done) return false;
            },
            else => {},
        }
    }
    // F12 owned 拷贝（主 top 体；站点 args/ptypes 已逐站点 owned，见门段）。
    // 5a 诊断（survey 后恒跑；门内静默 false 定位用，生产零影响）。
    log.debug("comp {} 5a-survey: sites={} segs={} cond={}", .{ func_index, sites.items.len, segs.items.len, cond_owner != null });
    var oc_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer oc_body.deinit(gpa);
    try oc_body.appendSlice(gpa, main_body);
    // 站点实参源门（prologue .arg/常量直用；pre 源全站经帧（R0→S 经 indirectbr，
    // LLVM 真支配截断，站 1 直连同断——t7b2b 案；4d setup-spill 登记，S 段取）；
    // segs 紧前段源（P4-5：def ∈ segs[sk-1]，本站 S 段内 segs 码后即算）→ late 机制
    // （S 段 segs 码后直引存子帧；R 段子帧 load 回传——首驱存值，resume 复用，探针
    // comp-arg-from-prev-seg 即 spec）。限制：仅 flat 直线形（arm 5b/5c 的 pre-chain
    // setup 在 cond 前，紧前源未算即崩）；源 def 的 user 集 ⊆ 本站 inner call＋本段
    // （4b 零登记→S 段 4d 不错读帧槽）；其余 segs 源（跨多段）/晚段/marker→拒
    // （帧槽档推广留需要时）。他形→false，零变异。）
    // P4-3 实参派生链 member 化（零 AIR 变异，list only）：非顶层成员实参（Sema 合成
    // coercion，如 array_to_slice）须纯链入段——链节入 pre（首入一次，支配 setup；
    // R 恒 4a 子帧 load-back，不用 pre 值）。链＝ty_op 纯派生族（bitcast／array_to_slice）
    // ＋深≤2；根∈{直线集合，pre 成员，.arg}∪常量（seg 成员根支配不成立→他形）。
    // 零回归：旧路非 member 实参恒拒（in_pre miss→sk 门），本 pass 只增认领。
    for (sites.items) |st| {
        for (st.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            var is_mem = false;
            for (pre_code.items) |m| if (m == oi) {
                is_mem = true;
                break;
            };
            if (!is_mem) for (segs.items) |*sg| {
                for (sg.items) |m| if (m == oi) {
                    is_mem = true;
                    break;
                };
                if (is_mem) break;
            };
            if (is_mem) continue;
            var chain: [3]Air.Inst.Index = undefined;
            var nchain: usize = 0;
            var cur = oi;
            var depth: u32 = 0;
            var ok = false;
            while (depth < 2) : (depth += 1) {
                const ct = tags[@intFromEnum(cur)];
                if (ct != .bitcast and ct != .array_to_slice) break;
                if (nchain >= chain.len) break;
                chain[nchain] = cur;
                nchain += 1;
                const op = datas[@intFromEnum(cur)].ty_op.operand;
                if (op.toIndexAllowNone() == null) {
                    ok = true;
                    break;
                } // 常量根
                const ro = op.toIndexAllowNone().?;
                if (tags[@intFromEnum(ro)] == .arg) {
                    ok = true;
                    break;
                }
                var rooted = false;
                for (straight_allocs.items) |sa| if (sa == ro) {
                    rooted = true;
                    break;
                };
                if (!rooted) {
                    for (pre_code.items) |m| {
                        if (m == ro) {
                            rooted = true;
                            break;
                        }
                    }
                }
                if (rooted) {
                    ok = true;
                    break;
                }
                // 非根：seg 成员→支配不成立拒；非成员→续爬（下轮验纯）。
                var rmem = false;
                for (segs.items) |*sg| {
                    for (sg.items) |m| if (m == ro) {
                        rmem = true;
                        break;
                    };
                    if (rmem) break;
                }
                if (rmem) break;
                cur = ro;
            }
            if (!ok) continue; // 他形→下行旧路拒
            var ci: usize = 0;
            while (ci < nchain) : (ci += 1) {
                var dup = false;
                for (pre_code.items) |m| if (m == chain[ci]) {
                    dup = true;
                    break;
                };
                if (!dup) try pre_code.append(gpa, chain[ci]);
            }
            log.debug("comp {} argderiv oi=%{} n={}", .{ func_index, @intFromEnum(oi), nchain });
        }
    }
    for (sites.items, 0..) |st, sk| {
        for (st.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            // P4-3：直线 var 实参（&var）直通（改写后为 entry 派生槽指针，支配全函数，
            // 与 .arg／常量同类；禁 spill 登记——槽指针非值可存，登记即悬空）。
            var is_varg = false;
            for (straight_allocs.items) |sa| if (sa == oi) {
                is_varg = true;
                break;
            };
            if (is_varg) continue;
            var in_pre = false;
            for (pre_code.items) |m| if (m == oi) {
                in_pre = true;
                break;
            };
            if (in_pre) {
                var known = false;
                for (spill_vals.items) |v| if (v == oi) {
                    known = true;
                    break;
                };
                if (!known) try spill_vals.append(gpa, oi);
                continue;
            }
            if (arm_sites.items.len != 0 or sk == 0) return false;
            var in_prev_seg = false;
            for (segs.items[sk - 1].items) |m| if (m == oi) {
                in_prev_seg = true;
                break;
            };
            if (!in_prev_seg) return false;
            // 紧前段源 user 集限制（4b 零登记；防其它后段 user 引 4d 错读）。
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == oi) continue;
                const rr = try walker.visit(user, .{ .find = oi });
                if (!rr.ok) return false;
                if (!rr.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    .call => {
                        if (user == st.inner) continue;
                        return false;
                    },
                    else => {
                        var inside = false;
                        for (segs.items[sk - 1].items) |m2| if (m2 == user) {
                            inside = true;
                            break;
                        };
                        if (!inside) return false;
                    },
                }
            }
            continue;
        }
    }
    // 分段支配门（LLVM 真支配：resume 可跳过 pre 及任一段头；段值仅本段＋dbg 用，
    // 末段（post）另容尾 ret 操作数；跨段值流→1b-4 frame。他形→false，零变异。）
    {
        const n_seg: usize = segs.items.len; // segs[0..N-1]；pre 哨兵位 n_seg
        var li: usize = 0;
        while (li <= n_seg) : (li += 1) {
            const sg: []const Air.Inst.Index = if (li == n_seg) pre_code.items else segs.items[li].items;
            const is_post = li + 1 == n_seg;
            for (sg) |src| {
                // P4-1：循环 var 帧化源跳过（改写期 walker 全量替换为帧槽＋!ok fail-fast；
                // 旧路 loop_site 恒 null 零触动）。
                if (loop_site) |*dls| {
                    var is_valloc = false;
                    for (dls.alloc_defs.items) |ad| if (ad == src) {
                        is_valloc = true;
                        break;
                    };
                    if (is_valloc) continue;
                }
                var walker = RefWalker{ .sema = sema };
                const flat_len: u32 = @intCast(sema.air_instructions.len);
                var ui: u32 = 0;
                while (ui < flat_len) : (ui += 1) {
                    const user: Air.Inst.Index = @enumFromInt(ui);
                    if (user == src) continue;
                    if (!reach_set.contains(user)) continue;
                    const rr = try walker.visit(user, .{ .find = src });
                    if (!rr.ok) return false;
                    if (!rr.found) continue;
                    // P4-3 guard 内用点跳过（守卫随段流原位发射，块内边位序邻接支配成立，
                    // P2 发射序交验兜底；块体对段门不透明则误杀——RefWalker 不进体，唯此显式跳过）。
                    if (zInGuard(sema, guard_blks.items, user)) continue;
                    switch (tags[@intFromEnum(user)]) {
                        .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                        .ret, .ret_safe => {
                            if (user == zret and is_post) continue; // 本段（post）源直用
                            // 跨段源＋尾 ret 用点→spill 登记（load 居末站 else 头，支配 res_store）。
                            if (user == zret) {
                                var known = false;
                                for (spill_vals.items) |v| if (v == src) {
                                    known = true;
                                    break;
                                };
                                if (!known) try spill_vals.append(gpa, src);
                                try spill_uses.append(gpa, .{ .user = user, .val = src });
                                continue;
                            }
                            return false;
                        },
                        else => {
                            // 站点 inner call 实参：pre 源任意站（4d setup-spill 衔接）、
                            // segs[j] 源须站号>j 容；余下须本段。
                            // P4-5：普通 call（非站点 inner）与其它指令同机制——段内
                            // def-use 直连（LLVM 段内 SSA）；跨段实参走 4b 帧槽取 remap。
                            if (tags[@intFromEnum(user)] == .call) {
                                var is_site_inner = false;
                                for (sites.items, 0..) |stu, sj| {
                                    if (stu.inner != user) continue;
                                    is_site_inner = true;
                                    // li==n_seg 即 pre 哨兵（站门 4d 登记）；余 li 即 segs[li]。
                                    if (li != n_seg and sj <= li) return false;
                                    break;
                                }
                                if (is_site_inner) continue;
                                // 普通 call：落到通用段检查（同段 inside／后段 4b 登记）。
                            }
                            var inside = false;
                            for (sg) |m| if (m == user) {
                                inside = true;
                                break;
                            };
                            if (inside) continue;
                            // 4b：后段用点→帧 spill 登记（晚段内用点；早段/他处→拒；
                            // inner 他站已上分支，marker 非段员不至此）。
                            var later = false;
                            var lj: usize = if (li == n_seg) 0 else li + 1;
                            while (lj < segs.items.len) : (lj += 1) {
                                for (segs.items[lj].items) |m| if (m == user) {
                                    later = true;
                                    break;
                                };
                                if (later) break;
                            }
                            if (!later) return false;
                            var known = false;
                            for (spill_vals.items) |v| if (v == src) {
                                known = true;
                                break;
                            };
                            if (!known) try spill_vals.append(gpa, src);
                            try spill_uses.append(gpa, .{ .user = user, .val = src });
                        },
                    }
                }
            }
        }
    }
    // marker 用点门（逐站点；owned 体上跑，借用已脱钩）：非 dbg 用点→他形
    // （1b-2b/4/5；`_ =` 丢弃零用点，本刀免改写）。
    // walker 全 ok 预验（改写段同输入确定性复跑，门后 !ok 即门 bug→fail-fast，禁静默错码；
    // 回退（return false）仅门段（零变异）允许，改写开始后无回退。）
    // marker 用点门（逐站点）：void 子→非 dbg 用点即他形；非 void 子→用点登记 spill
    // （4c：本站段内直用走 else 头 load 全局 remap；任一跨段（后段/zret）则全用点逐段取；
    // 早段（先用后定）/他处→拒）。
    for (sites.items, 0..) |st, si| {
        const zm = st.marker;
        const nonvoid_m = st.child_r_ty.toIntern() != .void_type;
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == zm) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = zm });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                    if (!nonvoid_m) continue;
                    // 非 void marker dbg：登记（pass2 已附着站段，随发射二选一覆盖）。
                    var known = false;
                    for (zspill_marks.items) |z| if (z.marker == zm) {
                        known = true;
                        break;
                    };
                    if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                    // P1：marker 进 spill_vals 取帧槽（旧机 3291e57c port；槽类型＝子 R 精确）。
                    {
                        var has = false;
                        for (spill_vals.items) |v| if (v == zm) {
                            has = true;
                            break;
                        };
                        if (!has) try spill_vals.append(gpa, zm);
                    }
                    try spill_uses.append(gpa, .{ .user = user, .val = zm });
                    continue;
                },
                else => {
                    // S1-5b：pre-driver 的 cond 条件位消费（值走帧 spill 槽，R_sel 帧 load
                    // 选路；原 cond 孤儿；发射见 pre-chain＋SINK。非 pre 沿用下）。
                    if (si < npre and cond_owner != null and user == cond_owner.?) {
                        if (!nonvoid_m) return false; // void 值不可作条件（fail-fast）
                        // pre 实参须 .arg／常量直用（setup 首入一次，entry 支配；段值→未来）。
                        for (st.args.items) |sa| {
                            const sai = sa.toIndexAllowNone() orelse continue;
                            if (tags[@intFromEnum(sai)] == .arg) continue;
                            return false;
                        }
                        var known = false;
                        for (zspill_marks.items) |z| if (z.marker == zm) {
                            known = true;
                            break;
                        };
                        if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                        {
                            var has = false;
                            for (spill_vals.items) |v| if (v == zm) {
                                has = true;
                                break;
                            };
                            if (!has) try spill_vals.append(gpa, zm);
                        }
                        try spill_uses.append(gpa, .{ .user = user, .val = zm });
                        continue;
                    }
                    if (!nonvoid_m) return false;
                    // 登记（去重 marker；用点全记，发射二选一）。
                    var known = false;
                    for (zspill_marks.items) |z| if (z.marker == zm) {
                        known = true;
                        break;
                    };
                    if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                    // P1：marker 进 spill_vals 取帧槽（旧机 3291e57c port；槽类型＝子 R 精确）。
                    {
                        var has = false;
                        for (spill_vals.items) |v| if (v == zm) {
                            has = true;
                            break;
                        };
                        if (!has) try spill_vals.append(gpa, zm);
                    }
                    try spill_uses.append(gpa, .{ .user = user, .val = zm });
                    // 早段/他处→拒（后段＋尾 ret 登记后容）。
                    if (user == zret) continue;
                    var in_later = false;
                    var j: usize = si;
                    while (j < segs.items.len) : (j += 1) {
                        for (segs.items[j].items) |m| if (m == user) {
                            in_later = true;
                            break;
                        };
                        if (in_later) break;
                    }
                    if (!in_later) return false;
                },
            }
        }
    }
    // comp param 用点预验（owned 体；改写段同输入确定性复跑，门后 !ok 即门 bug→fail-fast；
    // 允许形：站点 inner call 实参／分段纯存／dbg／尾 ret；他形→false 响亮拒）。
    for (oc_body.items) |ainst| {
        if (tags[@intFromEnum(ainst)] != .arg) continue;
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == ainst) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = ainst });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                // 5a：cond 条件位消费 prologue 实参合法（cond 原位保留，改写期 arg→帧 load
                // remap，prologue 支配全函数；直线形无 cond，本分支仅臂形可达）。
                .call, .cond_br, .switch_br, .loop_switch_br, .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .ret, .ret_safe, .store, .store_safe => continue,
                else => {
                    if (!compPureData(tags[@intFromEnum(user)])) return false;
                },
            }
        }
    }
    // 子帧 max 选型（逻辑 union 单槽：zMaxUnionTy；任一子对齐超槽→false。
    // 探针帧皆 u32 元组恒过；异构大对齐→1b-4 真 union。他形→false，零变异。）
    // 1b-5a：直线 sites／臂内 arm_sites 二选一（互斥，门段已保）。
    // P4-1：循环单站（loop_site 唯一源；sites/arm 双空，门段已保）。
    var max_child_ty: Type = if (sites.items.len > 0) sites.items[0].child_ty else if (arm_sites.items.len > 0) arm_sites.items[0].child_ty else if (loop_site) |*lsp| lsp.child_ty else if (switch_site) |*swsp| swsp.arms.items[0].child_ty else unreachable;
    if (sites.items.len > 0) {
        for (sites.items[1..]) |st| max_child_ty = zMaxUnionTy(max_child_ty, st.child_ty, zcu);
        for (sites.items) |st| {
            const ca = st.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (arm_sites.items.len > 0) {
        for (arm_sites.items[1..]) |as| max_child_ty = zMaxUnionTy(max_child_ty, as.child_ty, zcu);
        for (arm_sites.items) |as| {
            const ca = as.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (loop_site) |*lsp| {
        // P4-2 cond 位消费双站：cond/体站帧可异型（more 有局部 var 槽 vs bump 无）
        // ——child 槽走 max union（直线多站同机制），对齐验同款。
        if (lsp.cond_site) {
            max_child_ty = zMaxUnionTy(max_child_ty, lsp.cond_child_ty, zcu);
            const ca = lsp.cond_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (switch_site) |*swsp| {
        // P4-2 switch 容器：臂帧可异型（child 槽 max union，对齐验同款）。
        for (swsp.arms.items[1..]) |as2| max_child_ty = zMaxUnionTy(max_child_ty, as2.child_ty, zcu);
        for (swsp.arms.items) |as2| {
            const ca = as2.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    }
    // P1：zres max-union 删（旧机 3291e57c port；子结果走栈 alloc＋spill 帧槽）。
    // 真 Task 型门查（回卷 canceling 位需 typed bitcast，cancelPtr 同款三级查；
    // miss→false。他形→false，零变异。）
    const task_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_task_types.get(func_index)) |t| break :blk Type.fromInterned(t);
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |t| break :blk Type.fromInterned(t);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav)))) |t| break :blk Type.fromInterned(t);
        }
        return false;
    };
    // ===== 改写点（门后无回退；walker !ok→unreachable fail-fast）=====
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false; // append 前，可回退
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const null_opt = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    const opt_anyopaque_ref = Air.internedToRef(opt_anyopaque_ty.toIntern());
    // frame 类型 {pc:u32, params.., child}（单站点 union-of-one 即槽本身；1b-3 加 max＋bitcast）＋登记。
    // P4-1：循环 var 帧槽（frame 固定区，child 槽之前；leaf `plant var 帧化`同构前移——
    // comp 旧路无 var 帧化，循环分支在此首登记；槽指针 entry 派生，见 prologue 段）。
    const frame_ty: Type = blk: {
        var ftypes: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer ftypes.deinit(gpa);
        var fvals: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer fvals.deinit(gpa);
        try ftypes.append(gpa, .u32_type);
        try fvals.append(gpa, .none);
        const datas_now = sema.air_instructions.items(.data);
        var pi: u32 = 0;
        for (oc_body.items) |inst| {
            // 切片卫生：改写期 tag 逐项现取（append 可致重分配，entry 切片悬空，见下）。
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            try ftypes.append(gpa, datas_now[@intFromEnum(inst)].arg.ty.toType().toIntern());
            try fvals.append(gpa, .none);
        }
        if (loop_site) |*frame_ls| {
            for (frame_ls.alloc_tys.items) |a_ty| {
                try ftypes.append(gpa, a_ty.toIntern());
                try fvals.append(gpa, .none);
            }
        }
        // P4-3：直线 var 槽（var_base＋loop 槽数起，pointee 值类型；child／carriers／spill 派生后移）。
        for (straight_tys.items) |a_ty| {
            try ftypes.append(gpa, a_ty.toIntern());
            try fvals.append(gpa, .none);
        }
        try ftypes.append(gpa, max_child_ty.toIntern());
        try fvals.append(gpa, .none);
        // D carriers（跨段值走帧存，SSA 不跨 cond：frame/task/result 各一槽，固定三槽，
        // 直线形共用版式忽略（24B 常量税，spawn 侧经 frame_ty_of 自动对齐）。
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, opt_anyopaque_ty.toIntern());
        try fvals.append(gpa, .none);
        // P1：zres 槽删（子结果走栈 alloc＋spill 帧槽，版式恒定）。
        // P4-2：loop cond 站 res 槽（非 void cond 子结果回读；位＝spill_base 恒——
        // loop 形 spill_vals 恒空（无 4b 登记，sites=0），槽序无冲突，装配同引用）。
        if (loop_site) |*fls| if (fls.cond_site) {
            try ftypes.append(gpa, fls.cond_child_r_ty.toIntern());
            try fvals.append(gpa, .none);
        };
        // spill 槽（4b：跨段值各一槽，登记序，精确类型；空登记零槽）。
        for (spill_vals.items) |sv| {
            const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            try ftypes.append(gpa, tmp_air.typeOf(sv.toRef(), ip).toIntern());
            try fvals.append(gpa, .none);
        }
        break :blk .fromInterned(try ip.getTupleType(gpa, pt.tid, .{ .types = ftypes.items, .values = fvals.items }));
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    // P4-1：var 帧槽基（params 后固定区；child/carriers/spill 依次后移，禁魔术值全派生）。
    const var_base: u32 = 1 + n_users;
    const var_slots: u32 = (if (loop_site) |*slot_ls| @as(u32, @intCast(slot_ls.alloc_tys.items.len)) else 0) +
        @as(u32, @intCast(straight_tys.items.len));
    const child_slot: u32 = var_base + var_slots;
    // D carriers 槽位（frame/task/result；派生规则见上，索引禁魔术值）。
    const carrier_frame: u32 = child_slot + 1;
    const carrier_task: u32 = child_slot + 2;
    const carrier_result: u32 = child_slot + 3;
    // P1：zres 槽删；spill 槽基＝carriers 后（marker 帧槽走通用 spill 登记序）。
    const spill_base: u32 = carrier_result + 1;
    var lw = LowerWriter{ .sema = sema };
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    const t_arg = task_arg orelse return false; // 门计数保 task 位存在，双保险（append 前，可回退）
    // frame/result arg 取位（隐藏参顺位 task/frame/result；门计数保 n_args≥3）。
    var frame_arg: Air.Inst.Index = undefined;
    {
        var s2: u32 = 0;
        for (oc_body.items) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            s2 += 1;
            if (s2 == n_users + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    // 透传保留（args/dbg 留主 body）。
    for (oc_body.items) |inst| {
        switch (sema.air_instructions.items(.tag)[@intFromEnum(inst)]) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            // 已附着段值者随段走（门段 pass2 附着）；常量/.arg 源置顶（支配全函数）；
            // z_task 源 drop（同 pass2，无固定附着点）。
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                var attached = false;
                {
                    const dop = datas[@intFromEnum(inst)].pl_op.operand;
                    if (dop.toIndexAllowNone()) |doi| {
                        for (z_task_defs.items) |zd| if (zd == doi) {
                            attached = true;
                            break;
                        };
                    }
                }
                if (!attached) for (pre_code.items) |m| if (m == inst) {
                    attached = true;
                    break;
                };
                if (!attached) {
                    for (segs.items) |sg| {
                        for (sg.items) |m| if (m == inst) {
                            attached = true;
                            break;
                        };
                        if (attached) break;
                    }
                }
                if (!attached) try z_main.append(gpa, inst);
            },
            else => {},
        }
    }
    // prologue（leaf 同构）：casted/pc_ptr/base＋param stores/loads＋dispatch＋label0。
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_aref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    try z_main.appendSlice(gpa, &.{ casted_idx, base_idx }); // leaf 同款缺失补回
    // D 臂形：pc 改挂起臂内新鲜派生；pc_ptr 不进 body（flat 孤儿，不可见，零税）。
    if (arm_sites.items.len == 0) try z_main.append(gpa, pc_ptr_idx);
    // 非 void R：result 指针预合成（leaf 同构：unwrap result_arg→bitcast *R；
    // chunk 不可直接引用 .arg，否则 Liveness 视 arg 主 body 用后即死）。
    var result_ptr_ref: ?Air.Inst.Ref = null;
    // D 臂形：result 改 Ra-dup 内新鲜派生（禁跨段 SSA）；5c 尾站 res_store 需 prologue 预合成。
    if (r_ty.toIntern() != .void_type and (arm_sites.items.len == 0 or sites.items.len > 0)) {
        const r_arg = result_arg orelse return false; // append 前，可回退
        const opt_any = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = r_arg.toRef(),
        } } });
        const res_cast = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(r_ty)).toIntern()),
            .operand = opt_any.toRef(),
        } } });
        result_ptr_ref = res_cast.toRef();
        try z_main.appendSlice(gpa, &.{ opt_any, res_cast });
    }
    // P1：非 void 站点结果栈 alloc（prologue 顶层支配全函数；精确 R；旧机 3291e57c port）。
    // S1：pre-driver 跳过（slot-direct，子写帧槽，零 alloc）。
    for (sites.items, 0..) |*st, sti| {
        if (sti < npre) continue;
        if (st.child_r_ty.toIntern() == .void_type) continue;
        const a = try lw.appendInstIndex(.{ .tag = .alloc, .data = .{ .ty = try pt.singleMutPtrType(st.child_r_ty) } });
        st.alloc = a;
        try z_main.append(gpa, a);
    }
    // params 取帧（arg→load 改写；store 归 drive/spawn 侧，actor 只 load——leaf L1a 同构）。
    {
        var walker = RefWalker{ .sema = sema };
        var pi: u32 = 0;
        for (oc_body.items) |ainst| {
            // 切片卫生：循环内 append 可重分配，逐项现取（文件纪律）。
            if (sema.air_instructions.items(.tag)[@intFromEnum(ainst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            const field: u32 = pi; // param 槽＝顺位（pc 占 0）
            const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ainst)].arg.ty.toType();
            const a_ref = Air.internedToRef(a_ty.toIntern());
            const a_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(a_ty)).toIntern());
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = a_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = a_ref, .operand = fp.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ fp, ld });
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var j: u32 = 0;
            while (j < flat_len) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == ainst) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ainst, .new = ld.toRef() } });
                if (!rr.ok) unreachable; // 门段同输入已全验 ok，确定性复跑必 ok
            }
            // 站点实参同步（各站点 census 拷的是旧 .arg，現换 load；臂内站点同；循环站点同）。
            for (sites.items) |*st| {
                for (st.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
            for (arm_sites.items) |*as| {
                for (as.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
            if (loop_site) |*ls| {
                for (ls.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
        }
    }
    // P4-1：循环 var 帧化改写（leaf `plant var 帧化`同构：alloc 用户全换 entry 派生槽指针；
    // walker 全 flat 扫描；门段同输入已验，改写期 !ok 即门 bug→fail-fast，禁静默错码）。
    // 位置：params 取帧后（改写期 append 互不干扰；切片卫生逐项现取，见上）。
    // 旧路 loop_site==null 恒零改写零变异。
    if (loop_site) |*var_ls| {
        var walker = RefWalker{ .sema = sema };
        for (var_ls.alloc_defs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + @as(u32, @intCast(vi));
            // 槽指针类型＝`*T`（pointee 经 singleMutPtr 合成；leaf 1132 行同款，禁 Data.ty 直用）。
            const v_ty = var_ls.alloc_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }
    // P4-3：直线 var 提升改写（loop 块同构：alloc 用户全换 entry 派生槽指针；
    // walker 全 flat 扫描；改写期 !ok 即门 bug→fail-fast；直线槽＝var_base＋loop 槽数＋vi）。
    // 旧路集合恒空零改写。站点实参同步（census 旧 alloc 现换槽指针；臂／循环站点同——
    // 互斥门已保彼等恒空，同步防御性）。位置：params 取帧后（append 互不干扰，逐项现取）。
    if (straight_allocs.items.len > 0) {
        var walker = RefWalker{ .sema = sema };
        const loop_n: u32 = if (loop_site) |*vls2| @as(u32, @intCast(vls2.alloc_tys.items.len)) else 0;
        for (straight_allocs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + loop_n + @as(u32, @intCast(vi));
            // 槽指针类型＝`*T`（pointee 经 singleMutPtr 合成；loop 块同款）。
            const v_ty = straight_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
            for (sites.items) |*st| {
                for (st.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
            for (arm_sites.items) |*as| {
                for (as.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
            if (loop_site) |*lls| {
                for (lls.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
        }
    }
    // dispatch（ids=[0,R1=1,EXIT=2,DONE=3]，leaf 编号同构）＋首标定。
    // D 臂形：dispatch 用新鲜派生（pc_ptr 孤儿不可见；首入/重驱皆读帧真值）。
    const disp_pc_ptr: Air.Inst.Ref = if (arm_sites.items.len == 0) pc_ptr_idx.toRef() else blk: {
        const dpf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        try z_main.append(gpa, dpf);
        break :blk dpf.toRef();
    };
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = disp_pc_ptr,
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    // dispatch 表＝[0, R_1..R_N, EXIT, DONE]（R_k＝k；leaf 编号同构，N＝1 退化 1b-1）。
    // 1b-5a：臂内形 N＝臂站点数（2），R_k＝臂序＋1（then＝1，else＝2）。
    // J1：R 统编号（臂 R＝1..2 在前，尾站 R＝3.. 在后；5a／直线退化一致）。
    // P4-1：循环单站（N＝1 恒定；R_1 落挂起臂内，见装配）。
    // P4-2：cond 位消费循环双站（cond 站 R_cond＝1＋体站 R_body＝2，各存 pc）。
    // P4-2：switch 容器 N＝臂数（各臂 R_臂＝臂序＋1，resume pc 落实际执行臂）。
    const loop_ns: usize = if (loop_site) |*lsp| (if (lsp.cond_site) 2 else 1) else 0;
    const sw_ns: usize = if (switch_site) |*swsp| swsp.n_arms else 0;
    const z_ns: u32 = @intCast(sites.items.len + arm_sites.items.len + loop_ns + sw_ns);
    {
        var i: u32 = 0;
        while (i <= z_ns + 2) : (i += 1) try ids.append(gpa, i);
        // D 臂形：setup 入口 S1/S2 进表（直跳目标须在列；pc 永不取两者；
        // J1 JOIN（5c 臂→尾汇点）同进表——发射期快照，子集覆盖即合法，见 appendZIndirectBr）。
        if (arm_sites.items.len > 0) try ids.appendSlice(gpa, &.{ z_ns + 3, z_ns + 4 });
        // P3-1 flat 直线：S_k＝N+3+k 进表（arms==0 时臂号段空闲复用；pc 永不取 S，
        // 直跳目标须在列，appendZIndirectBr 快照覆盖即合法）。
        if (arm_sites.items.len == 0 and !is_5b and sites.items.len > 0) {
            var sk: u32 = 0;
            while (sk < @as(u32, @intCast(sites.items.len))) : (sk += 1)
                try ids.append(gpa, z_ns + 3 + sk);
            // P3-1 F 方案：S_END（＝N+3+N）进表（末站 segs＋res_store 段，直跳目标）。
            try ids.append(gpa, z_ns + 3 + @as(u32, @intCast(sites.items.len)));
        }
        if (is_5c) try ids.append(gpa, z_ns + 5);
        // S1-5b 跳转标号进表（S_pre_j＝N+5+j，RSEL＝N+5+npre，SINK＝N+6+npre；
        // 5b∩5c＝∅，N+5 复用无冲突；三者直跳目标，pc 永不取）。
        if (is_5b) {
            var pjj: u32 = 0;
            while (pjj < @as(u32, @intCast(npre))) : (pjj += 1) try ids.append(gpa, z_ns + 5 + pjj);
            try ids.appendSlice(gpa, &.{ z_ns + 5 + @as(u32, @intCast(npre)), z_ns + 6 + @as(u32, @intCast(npre)) });
        }
    }
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    // J1 JOIN id（5c 臂→尾汇点；直跳目标，pc 永不取；N+5 派生，禁魔术值）。
    const z_join_id: u32 = z_ns + 5;
    // S1 id（5b 跳转标号；静态引用即使用，见下运行时分支；pc 永不取）。
    const z_rsel_id: u32 = z_ns + 5 + @as(u32, @intCast(npre)); // R_sel 入口
    const z_sink_id: u32 = z_ns + 6 + @as(u32, @intCast(npre)); // arm-done 汇点
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    const z_base_addr = try lw.appendZLabelAddr(0, usize_ref);
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, try lw.appendZLabel(0));
    // P4-2 溶解 CONT 标号基（S_END 后起；静态跳不进 dispatch ids 表；arm 形零使用零税）。
    const z_cont_base: u32 = z_ns + 3 + @as(u32, @intCast(sites.items.len)) + 1;
    var z_cont_id: u32 = z_cont_base;
    // D：臂形真前段落 R0（尾前纯段归 JOIN，5c；直线形 pre_code 即真前段，沿用）。
    // P4-2：直线形 pre_code 段流按溶解点展开（emitSegFlow）；arm 形 pre_pre 无溶解（门）。
    // P4-2 switch：pre_code＝容器后尾码（含 load/ret），不进 prologue——lowerCompSwitch
    // 尾码处理统一发射（块后语义：done 出块后线性执行；resume 直达臂内 R 不经此处）。
    if (arm_sites.items.len > 0) {
        try z_main.appendSlice(gpa, pre_pre.items);
    } else if (switch_site == null) {
        try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), pre_code.items, &z_cont_id);
    } // 前段首入一次（纯；resume 经 dispatch 跳过）
    // 4b：pre 段 spill 存（首入一次，帧持久；slot＝spill_base＋登记序）。
    // J1：5c 天然 no-op（pre_seg＝pre_pre 仅行号，spill vals 永不命中；尾前纯段存归 JOIN）。
    // D：臂形以前段分区为准（5c 尾前纯段存归 JOIN；纯形登记恒空）。
    const pre_seg: []const Air.Inst.Index = if (arm_sites.items.len > 0) pre_pre.items else pre_code.items;
    for (spill_vals.items, 0..) |sv, si| {
        var in_pre = false;
        for (pre_seg) |m| if (m == sv) {
            in_pre = true;
            break;
        };
        if (!in_pre) continue;
        const tmp_air_pre: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const sv_ty = tmp_air_pre.typeOf(sv.toRef(), ip);
        const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
        } } });
        const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = sfp.toRef(), .rhs = sv.toRef(),
        } } });
        try z_main.appendSlice(gpa, &.{ sfp, sst });
    }
    // 1b-5a（D 统一模型＋frame-carrier）：Sema cond 只做选路（R_sel：双臂先写 carriers
    // 再直跳本站 setup 入口 S1/S2，双臂皆发散、自闭包、零镜像死亡，无站点无 br 无 block）；
    // 双臂站点落主路直线段（Sk 标定＋setup 首入＋R 标定＋重派生＋call＋cmp＋cond
    // {then:[存pc跳EXIT]else:[Ra-dup 跳DONE]}）；后段按臂复制进 Ra-dup。
    // 不变量（liveness 数学要求）：SSA 不跨 cond——跨段值（frame/task/result）走帧槽，
    // 段内全新鲜派生；else 臂传递消费一切 post-live（%18 经 Ra-dup 结果链）。
    // R_k＝臂序＋1（then＝1，else＝2）；S1/S2＝N+3/N+4（setup 入口，首入直跳）；
    // EXIT/DONE 居 N+1/N+2 不动。R_sel 无标号（首入 fallthrough 直达，重驱越过）。
    // R_k＝臂序＋1（then＝1，else＝2）；S1/S2＝N+3/N+4（setup 入口，首入直跳）；
    // J1 JOIN＝N+5（5c 臂→尾汇点，直跳目标，进 ids 表，pc 永不取）；EXIT/DONE 居 N+1/N+2 不动。
    // R_sel 无标号（首入 fallthrough 直达，重驱 dispatch 越过）。门段已保 void 子。
    // 诊断（改写点前恒跑；premit 缺席即 task/actor/result/param 段静默 false）。
    log.debug("comp {} 5a-premit: sites={} arms={}", .{ func_index, sites.items.len, arm_sites.items.len });
    if (arm_sites.items.len > 0) {
        const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
        const co = arm_sites.items[0].owner;
        const cx5e = blk: {
            const tmp5e: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            break :blk tmp5e.extraData(Air.CondBr, sema.air_instructions.items(.data)[@intFromEnum(co)].pl_op.payload);
        };
        const then5e: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5e.end..][0..cx5e.data.then_body_len]);
        const else5e: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5e.end + cx5e.data.then_body_len ..][0..cx5e.data.else_body_len]);
        // owned 脱钩（下循环内 addExtra 可致 extra 重分配，borrowed 切片悬空；F12）。
        var then_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_owned.deinit(gpa);
        var else_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_owned.deinit(gpa);
        try then_owned.appendSlice(gpa, then5e);
        try else_owned.appendSlice(gpa, else5e);
        // D flat：R_sel new_arms 删除（condbr 直达，无臂）。
        // D：R_sel 双臂删除＋主路段缓冲（ai 序发射；零 cond，顺序自由）。
        var seg_bufs: [2]std.ArrayListUnmanaged(Air.Inst.Index) = .{ .empty, .empty };
        defer {
            for (seg_bufs[0..]) |*sb| sb.deinit(gpa);
        }
        const z_s1_id: u32 = z_ns + 3;
        const z_s2_id: u32 = z_ns + 4;
        for (arm_sites.items, 0..) |as, ai| {
            const rid: u32 = @intCast(ai + 1);
            // D flat：R_sel 臂删除（condbr 直达；Sema 臂前缀行号孤儿，零语义）。
            const sk_id: u32 = if (as.then_arm) z_s1_id else z_s2_id;
            // Rk 主路段（直线脊柱同构；Sk 标定＋setup 首入一次，R 标后重派生）。
            var sg = &seg_bufs[ai];
            try sg.append(gpa, try lw.appendZLabel(sk_id));
            // D：段内新鲜帧指针（槽载；SSA 不跨段。R 越过 setup，下重派生 f2）。
            // D flat：段内帧链直挂 %18（零 cond，flat 共享合法，leaf 同构）。
            const seg_cff = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_frame }),
            } } });
            const seg_f_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_cff.toRef(),
            } } });
            const seg_f = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = seg_f_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_cff, seg_f_any, seg_f });
            // setup（首入一次性；R 重入越过 setup，子帧持久——直线 R-head 同构）。
            // D：子帧派生挂段内新鲜 f（禁 prologue 共享，SSA 不跨段）。
            const ctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f.toRef(), .field_index = child_slot }),
            } } });
            const ctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(as.child_ty)).toIntern()),
                .operand = ctp.toRef(),
            } } });
            const cpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = 0 }),
            } } });
            const cps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = cpp.toRef(), .rhs = zero_u32,
            } } });
            try sg.appendSlice(gpa, &.{ ctp, ctp_k, cpp, cps });
            for (as.args.items, 0..) |aref, j| {
                const pj = Type.fromInterned(as.ptypes.items[j]);
                // D：.arg 实参段内新鲜装载（params 帧槽常驻调用方已存；常量直用；SSA 不跨段）。
                const aop: Air.Inst.Ref = blk: {
                    const aoi = aref.toIndexAllowNone() orelse break :blk aref;
                    if (sema.air_instructions.items(.tag)[@intFromEnum(aoi)] != .arg) break :blk aref;
                    const apf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f.toRef(), .field_index = @intCast(1 + j) }),
                    } } });
                    const ald = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(pj.toIntern()), .operand = apf.toRef(),
                    } } });
                    try sg.appendSlice(gpa, &.{ apf, ald });
                    break :blk ald.toRef();
                };
                const pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = @intCast(1 + j) }),
                } } });
                const pst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pp.toRef(), .rhs = aop,
                } } });
                try sg.appendSlice(gpa, &.{ pp, pst });
            }
            // R 标定＋重派生＋call＋cmp＋cond（直线同构；门段保 void 子，res 恒 null）。
            // D：R 越过 setup，帧/task 全新鲜重派生（槽载；SSA 不跨段）。
            try sg.append(gpa, try lw.appendZLabel(rid));
            // D flat：直挂 %18（零 cond，flat 共享合法）。
            const seg_cff2 = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_frame }),
            } } });
            const seg_f2_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_cff2.toRef(),
            } } });
            const seg_f2 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = seg_f2_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_cff2, seg_f2_any, seg_f2 });
            const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f2.toRef(), .field_index = child_slot }),
            } } });
            const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(as.child_ty)).toIntern()),
                .operand = ctp_r.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ ctp_r, ctp_rk });
            const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = ctp_rk.toRef(),
            } } });
            try sg.append(gpa, cany);
            // D：task 段内新鲜（槽载；首入值经 carriers 读旧值，drive-invariant）。
            // D flat：直挂 %18（零 cond，flat 共享合法）。
            const seg_ctf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_task }),
            } } });
            const seg_t_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_ctf.toRef(),
            } } });
            const seg_t = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                .operand = seg_t_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_ctf, seg_t_any, seg_t });
            // D：门段保 void 子，res 恒 null（zres 回迁见 P1；上块删除）。
            var r_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer r_args.deinit(gpa);
            try r_args.appendSlice(gpa, as.args.items);
            const call = try compChildCall(pt, sema, &lw, as.callee_ref, r_args.items, seg_t.toRef(), cany.toRef(), null_opt);
            try sg.append(gpa, call);
            const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                .lhs = call.toRef(), .rhs = yielded_ref,
            } } });
            try sg.append(gpa, cmp);
            // D：挂起存 pc 进主帧（根＝casted 主帧；禁 ctp_rk 子帧——子帧 field0 是子 pc，
            // 写错帧则主 pc 恒 0，每驱重跑 setup（5c 实证 g=2 连爆）；每挂起点新鲜派生。
            const z_pc_f = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
            } } });
            const z_raddr = try lw.appendZLabelAddr(rid, usize_ref);
            const z_base_f = try lw.appendZLabelAddr(0, usize_ref);
            const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                .lhs = z_raddr.toRef(), .rhs = z_base_f.toRef(),
            } } });
            const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                .ty = u32_ref, .operand = z_off.toRef(),
            } } });
            const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = z_pc_f.toRef(), .rhs = z_off32.toRef(),
            } } });
            // D flat：挂起存 pc（无条件；done 路 pc 残留无人读）。
            // P5：exit 取址已死（2b-condbr 化后无消费者），不合成。
            try sg.appendSlice(gpa, &.{ z_pc_f, z_raddr, z_base_f, z_off, z_off32, z_st });
            // D flat dup：结果链派生（直挂 seg_f2；零 cond，flat 共享合法；void 无 rchain）。
            var dup_rc: ?Air.Inst.Ref = null;
            if (r_ty.toIntern() != .void_type) {
                // D flat：直挂 seg_f2（段内 flat 共享合法）。
                const drf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(opt_anyopaque_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f2.toRef(), .field_index = carrier_result }),
                } } });
                const drl = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = drf.toRef(),
                } } });
                const dop = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = drl.toRef(),
                } } });
                const drc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(r_ty)).toIntern()),
                    .operand = dop.toRef(),
                } } });
                try sg.appendSlice(gpa, &.{ drf, drl, dop, drc });
                dup_rc = drc.toRef();
            }
            // D flat：pre_post 克隆删除（Sema 无尾存；结果经 res_store flat 交付；分区门保留校验）。
            // D 结果交付（flat 无条件；yield 路无人读；void 无；门保 zret 常量）。
            if (zret_val) |zv| {
                const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = dup_rc orelse unreachable, // 门保非 void（zret_val 非空即非 void）
                    .rhs = zv,
                } } });
                try sg.append(gpa, rst);
            }
            // P4-station-2b：D inner 判静态化（cmp→EXIT/END；END＝JOIN/SINK/DONE 静态已知；
            // select＋取址＋indirectbr 退役）。
            const z_end_id: u32 = if (is_5c) z_join_id else if (is_5b) z_sink_id else z_done_id;
            const z_rj = try lw.appendZCondBr(cmp.toRef(), z_exit_id, z_end_id);
            try sg.appendSlice(gpa, &.{z_rj});
        }
        // D 装配：prologue＋dispatch＋carriers（一次存 flat）＋R_sel condbr直达 → R1/R2 主路段 → 双尾。
        // Sema cond／wrap 不再引用（行号孤儿；臂尾 br 同弃）。零 cond：静态直跳＋entry 动态派发。
        const co_cond: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(co)].pl_op.operand;
        // D carriers 一次存（flat 首入必经；重驱越过经 dispatch 直达 R，读旧值）。
        const car_fr = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = frame_ptr_ref, .operand = frame_aref,
        } } });
        const car_ff = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_frame }),
        } } });
        const car_fs = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = car_ff.toRef(), .rhs = frame_aref,
        } } });
        const car_tf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_task }),
        } } });
        const car_ts = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = car_tf.toRef(), .rhs = t_arg.toRef(),
        } } });
        try z_main.appendSlice(gpa, &.{ car_fr, car_ff, car_fs, car_tf, car_ts });
        if (r_ty.toIntern() != .void_type) {
            const car_rf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(opt_anyopaque_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_result }),
            } } });
            const car_rs = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = car_rf.toRef(), .rhs = (result_arg orelse unreachable).toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ car_rf, car_rs });
        }
        // S1-5b pre-chain（R0 区 flat 直链：cond-driver 先行求值，结果直写帧 spill 槽；
        // setup 首入一次（resume 经 R_pre 越过）；done 直落下一 setup／RSEL；零 cond 全 flat）。
        if (is_5b) {
            // slot 定位（门已登记；缺席即门 bug→fail-fast，禁静默错码）。
            var psi: usize = 0;
            while (psi < spill_vals.items.len) : (psi += 1) if (spill_vals.items[psi] == sites.items[0].marker) break;
            if (psi >= spill_vals.items.len) unreachable;
            const ntail5: usize = sites.items.len - npre;
            for (sites.items[0..npre], 0..) |pst, pj| {
                const pre_rid: u32 = @as(u32, @intCast(arm_sites.items.len)) + @as(u32, @intCast(ntail5)) + @as(u32, @intCast(pj)) + 1;
                const spre_id: u32 = z_ns + 5 + @as(u32, @intCast(pj));
                try z_main.append(gpa, try lw.appendZLabel(spre_id));
                // setup（首入一次；子 pc＝0＋args；.arg／常量门已保，entry 支配）。
                const pctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
                } } });
                const pctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_ty)).toIntern()),
                    .operand = pctp.toRef(),
                } } });
                const pcpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = u32_ptr_ref,
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = pctp_k.toRef(), .field_index = z_frame_field_pc }),
                } } });
                const pcps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pcpp.toRef(), .rhs = zero_u32,
                } } });
                try z_main.appendSlice(gpa, &.{ pctp, pctp_k, pcpp, pcps });
                for (pst.args.items, 0..) |paref, j| {
                    const ppj = Type.fromInterned(pst.ptypes.items[j]);
                    const ppp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(ppj)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = pctp_k.toRef(), .field_index = @intCast(1 + j) }),
                    } } });
                    const ppst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = ppp.toRef(), .rhs = paref,
                    } } });
                    try z_main.appendSlice(gpa, &.{ ppp, ppst });
                }
                // R_pre head（label＋子指针重派生：setup 值不支配 R）。
                try z_main.append(gpa, try lw.appendZLabel(pre_rid));
                const pctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
                } } });
                const pctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_ty)).toIntern()),
                    .operand = pctp_r.toRef(),
                } } });
                const pcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = pctp_rk.toRef(),
                } } });
                // site_res slot-direct（*R→*anyopaque→wrap；子结果直写帧槽，零 alloc）。
                const psrp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_r_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(psi)) }),
                } } });
                const psany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = psrp.toRef(),
                } } });
                const pswo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = psany.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ pctp_r, pctp_rk, pcany, psrp, psany, pswo });
                const pcall = try compChildCall(pt, sema, &lw, pst.callee_ref, pst.args.items, t_arg.toRef(), pcany.toRef(), pswo.toRef());
                const pcmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                    .lhs = pcall.toRef(), .rhs = yielded_ref,
                } } });
                try z_main.appendSlice(gpa, &.{ pcall, pcmp });
                // 挂起存 pc（无条件 flat；新鲜字段，主帧根；done 路残留无人读）。
                const ppcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = u32_ptr_ref,
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
                } } });
                const prad = try lw.appendZLabelAddr(pre_rid, usize_ref);
                const pbas = try lw.appendZLabelAddr(0, usize_ref);
                const poff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                    .lhs = prad.toRef(), .rhs = pbas.toRef(),
                } } });
                const poff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                    .ty = u32_ref, .operand = poff.toRef(),
                } } });
                const pstx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = ppcf.toRef(), .rhs = poff32.toRef(),
                } } });
                // P4-station-2c：pre-chain 判静态化（cmp→EXIT／NEXT；NEXT＝下setup／RSEL）。
                const pnext_id: u32 = if (pj + 1 < npre) z_ns + 5 + @as(u32, @intCast(pj + 1)) else z_rsel_id;
                const pjmp = try lw.appendZCondBr(pcmp.toRef(), z_exit_id, pnext_id);
                try z_main.appendSlice(gpa, &.{ ppcf, prad, pbas, poff, poff32, pstx, pjmp });
            }
        }
        // S1-5b RSEL 入口（pre-chain done 跳转标号；5a/5c 无此标号零触动）。
        if (is_5b) try z_main.append(gpa, try lw.appendZLabel(z_rsel_id));
        // D R_sel condbr 直达（P0 整类消灭；flat 零镜像零 tomb）。
        // S1-5b：选路值改帧 load（cond 原操作数＝pre marker 孤儿；门已保 co_cond 直指 marker）。
        const co_use: Air.Inst.Ref = if (is_5b) blk: {
            var qsi: usize = 0;
            while (qsi < spill_vals.items.len) : (qsi += 1) if (spill_vals.items[qsi] == sites.items[0].marker) break;
            if (qsi >= spill_vals.items.len) unreachable; // 门已登记（上 pre-chain 同源）
            const qsf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sites.items[0].child_r_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(qsi)) }),
            } } });
            const qld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(sites.items[0].child_r_ty.toIntern()), .operand = qsf.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ qsf, qld });
            break :blk qld.toRef();
        } else co_cond;
        // P4-station-2c：RSEL 选路静态化（cond→S1／S2）。
        const rs_jump = try lw.appendZCondBr(co_use, z_s1_id, z_s2_id);
        try z_main.appendSlice(gpa, &.{rs_jump});
        try z_main.appendSlice(gpa, seg_bufs[0].items);
        try z_main.appendSlice(gpa, seg_bufs[1].items);
        // J1：5c 跳过 5a 尾（DONE/EXIT 双尾＋封口归尾脊柱；此处直落 sites loop）。
        // S1：5b 同跳过（双尾＋封口归共享尾；SINK＋sites loop（零尾站天然空转）在后）。
        if (!is_5c and !is_5b) {
            // D：无共享 Ra（done 路各携 Ra-dup 跳 DONE；Sema 尾 ret 孤儿不可见；
            // Sema 已存结果（store42 克隆），res_store 冗余删除）。
            // 5a 尾跳删除：各站 select 已直达 DONE（z_end_a＝DONE），站段恒以
            // indirectbr 终结——尾跳若保留则落终结器后（同 BB 双终结），LLVM 报
            // Invalid instruction with no BB（pure-min 2026-09-07 实证）。
            const z_done_lbl = try lw.appendZLabel(z_done_id);
            const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
            const z_exit_lbl = try lw.appendZLabel(z_exit_id);
            try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
            try lw.setMainBody(z_main.items);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
                const on = ip.indexToKey(func_index).func.owner_nav;
                zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
            }
            log.debug("comp {} lowered: plant-1b5a", .{func_index});
            return true;
        }
    }
    // 脊柱发射（由内向外组装；leaf 嵌套 splice 右嵌 cond 同构，无 join 标号）。
    // prefix[k]＝[setup_k, R_k head]；k=0 前缀落主 body（首入 fallthrough），k>0 嵌 else[k-1]。
    // else_k＝segs[k]＋（末站点：[res_store?]＋跳 DONE；非末：prefix[k+1]＋cond[k+1]）。
    const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    // 尾 ret 操作数现读（改写期 marker remap 可能已重写 ret 操作数；鲜读保 res_store 同键）。
    var prefix: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (prefix.items) |*pf| pf.deinit(gpa);
        prefix.deinit(gpa);
    }
    // J1 JOIN（5c）：arm-done 汇点＋尾前纯段一次执行（首入经臂至此；resume 直达尾 R 越过）。
    if (is_5c) {
        try z_main.append(gpa, try lw.appendZLabel(z_join_id));
        try z_main.appendSlice(gpa, pre_post.items);
        // 尾前纯段 spill 存（JOIN 一次存，帧持久；3125 R0 循环 5c 跳过 counterpart）。
        for (spill_vals.items, 0..) |sv, si| {
            var in_post = false;
            for (pre_post.items) |m| if (m == sv) {
                in_post = true;
                break;
            };
            if (!in_post) continue;
            const tmp_air_jn: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_jn.typeOf(sv.toRef(), ip);
            const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = sfp.toRef(), .rhs = sv.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ sfp, sst });
        }
    }
    // S1 SINK（5b）：arm-done 汇点＋post 码一次执行（经臂至此；resume 直达臂 R 越过）
    // ＋res_store（非 void R；操作数门已保常量/post 内定义，支配成立）。
    if (is_5b) {
        try z_main.append(gpa, try lw.appendZLabel(z_sink_id));
        try z_main.appendSlice(gpa, pre_post.items);
        if (r_ty.toIntern() != .void_type) {
            const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            const rpr = result_ptr_ref orelse unreachable; // 门保 sites 非空已合成
            const zrst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = rpr, .rhs = zop,
            } } });
            try z_main.append(gpa, zrst);
        }
        // P4-station-2b：静态直跳 DONE。
        const zdone_j = try lw.appendZBr(z_done_id);
        try z_main.appendSlice(gpa, &.{zdone_j});
    }
    // P3-1 flat 直线（arms==0 且非 5b；5b/5c sites 走主脊柱，零触动）：
    // 外层右嵌改顺序 flat。站内小 cond 保留（then 发散／else 续行对称形，P0 已验）；
    // S_k＝首入 setup 段（首站 prologue 落入，后站 else 尾跳入；dispatch 不含 S，
    // 首入一次 invariant 结构保证——§7.33 旧机 spill-R1 清子 pc 根治）；
    // R_k＝重入段（label＋重派生＋call＋站内 cond；done 经 else 尾跳 S_{k+1}／DONE）。
    const is_flat_line: bool = arm_sites.items.len == 0 and !is_5b and sites.items.len > 0;
    // P3-2 early-exit 仅 flat 直线承接（5a/5b/5c＋early→false 响亮拒，旧机已删，零变异）。
    // P4-1 循环分支与旧路互斥（loop_site 命中即旧路全拒，见门段）。
    if (early_exit != null and !is_flat_line) return false;
    // P4-1 循环装配（循环骨架原位保留＋挂起臂 splice；旧路零触动，并列分支）。
    // 体形（body_line）前导物化：仅 var 帧槽存（alloc 源，首入一次，帧持久）。
    // dbg_var_ptr 改写区 walker 已换槽（ dysfunction 旧 operand 恒新，无复活）；
    // 快道透传禁一切旧引用（zassert 发射序：旧 inst 未落 z_main 即 dangling，见上透传）。
    // 非 alloc／非 var-ptr 一律禁入。若 dbg 附着需保留，他刀另立（当前恒 drop）。
    // P4-2 switch 容器装配（骨架原位＋臂体站段 splice；与 loop/旧路互斥，并列分支）。
    if (switch_site) |*swsp| {
        return try lowerCompSwitch(pt, sema, &lw, func_index, r_ty, swsp, &z_main, zret, casted_idx, base_idx, u32_ptr_ref, u32_ref, usize_ref, zero_u32, yielded_ref, done_ref, null_opt, result_ptr_ref, t_arg, child_slot, max_child_ty, frame_ty);
    }
    if (loop_site) |*ls| {
        if (ls.body_line) {
            for (pre_code.items) |pi| {
                const ptg = sema.air_instructions.items(.tag)[@intFromEnum(pi)];
                if (ptg == .alloc) {
                    try z_main.append(gpa, pi);
                    continue;
                }
                // dbg 附着恒 skip（旧 operand 引用不可入可达体；改写已换新，无需 replay）。
                if (ptg == .dbg_var_ptr or ptg == .dbg_var_val or ptg == .dbg_arg_inline) continue;
                if (ptg == .dbg_stmt or ptg == .dbg_empty_stmt) continue;
                return false; // 前导 store 等他物→响亮拒（禁静默复活）
            }
        }
        return try lowerCompLoop(pt, sema, &lw, func_index, r_ty, task_ty, n_users, ls, &z_main, oc_body.items, pre_code.items, t_arg, result_arg, frame_arg, zret, casted_idx, pc_ptr_idx, base_idx, frame_ptr_ref, u32_ptr_ref, u32_ref, usize_ref, zero_u32, yielded_ref, done_ref, anyopaque_ptr_ref, opt_anyopaque_ref, null_opt, result_ptr_ref, child_slot, max_child_ty, spill_base, &ids, frame_ty);
    }
    if (is_flat_line) {
        const z_sbase: u32 = z_ns + 3;
        // P3-2 early-exit（R0 首入求值：select(cond,DONE,S_1)+jump；触发则
        // result-store 后直跳 DONE（禁 cond 重放，P0 红线）；重入永不到 R0
        // （dispatch pc≥1），首入一次天然。store 无条件（未触发路尾段覆盖，认账）。
        if (early_exit) |ee| {
            log.debug("comp {} early-exit emit", .{func_index});
            const ef = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            const epp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(ee.arg_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ef.toRef(), .field_index = ee.arg_pi }),
            } } });
            const eld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(ee.arg_ty.toIntern()), .operand = epp.toRef(),
            } } });
            const econd = if (ee.is_not) blk: {
                const ebool_ty = Type.fromInterned(.bool_type);
                break :blk try lw.appendInstIndex(.{ .tag = .not, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(ebool_ty.toIntern()), .operand = eld.toRef(),
                } } });
            } else eld;
            try z_main.appendSlice(gpa, &.{ ef, epp, eld });
            if (ee.is_not) try z_main.append(gpa, econd);
            if (result_ptr_ref) |erp| {
                if (ee.ret_payload != .void_value) {
                    const ers = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = erp, .rhs = ee.ret_payload,
                    } } });
                    try z_main.append(gpa, ers);
                }
            }
            // P4-station-2c：站尾判静态化（econd→DONE／S_base）。
            const ert_jump = try lw.appendZCondBr(econd.toRef(), z_done_id, z_sbase);
            try z_main.appendSlice(gpa, &.{ert_jump});
        }
        for (sites.items, 0..) |fst, fk| {
            const frid: u32 = @intCast(fk + 1);
            const fsk: u32 = z_sbase + @as(u32, @intCast(fk));
            // S 段：标定＋setup（子 pc＝0＋args 存；首入顺序执行，重入永不至此）。
            // S 段 frame 新鲜派生（prologue 值跨前站 cond 被 mirror 杀；段内 def 隔离）。
            try z_main.append(gpa, try lw.appendZLabel(fsk));
            const fs12 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            try z_main.append(gpa, fs12);
            // F 方案 4d 前移：spill 登记值作本站实参→S 段帧槽取（fs12）改 args；
            // setup 存子帧＋R call 全用帧值，零 R0 直连（LLVM 真支配；主脊柱 4d 在
            // else 臂链内天然支配，flat S/R 分离后取须前移——argspill 跨挂起案根治）。
            {
                const sargs = &sites.items[fk].args;
                for (sargs.items) |*far| {
                    const foi = far.*.toIndexAllowNone() orelse continue;
                    var fsi: usize = 0;
                    while (fsi < spill_vals.items.len) : (fsi += 1) if (spill_vals.items[fsi] == foi) break;
                    if (fsi >= spill_vals.items.len) continue;
                    const tmp_air_fsu: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fsu.typeOf(far.*, ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = fsfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fsfp, fsld });
                    far.* = fsld.toRef();
                }
            }
            const fctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = child_slot }),
            } } });
            const fctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_ty)).toIntern()),
                .operand = fctp.toRef(),
            } } });
            const fcpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = 0 }),
            } } });
            const fcps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = fcpp.toRef(), .rhs = zero_u32,
            } } });
            try z_main.appendSlice(gpa, &.{ fctp, fctp_k, fcpp, fcps });
            for (fst.args.items, 0..) |faref, fj| {
                // P4-5：紧前段源（def ∈ segs[fk-1]）不在 setup 存——其值算于 S 段
                // segs 码之后，此处引用即 use-before-def；晚存见 segs 码后（同义槽）。
                if (fk > 0) {
                    if (faref.toIndexAllowNone()) |foi| {
                        var is_prev_seg = false;
                        for (segs.items[fk - 1].items) |m| if (m == foi) {
                            is_prev_seg = true;
                            break;
                        };
                        if (is_prev_seg) continue;
                    }
                }
                const fpj = Type.fromInterned(fst.ptypes.items[fj]);
                const fpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fpj)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = @intCast(1 + fj) }),
                } } });
                const fpst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = fpp.toRef(), .rhs = faref,
                } } });
                try z_main.appendSlice(gpa, &.{ fpp, fpst });
            }
            // S 段头（F 方案：segs[fk-1] 移入 done 路专属；首站 fk==0 无。
            // 4b 取／存＋4c 取下标同步 fk-1；cancel 检查独立逐站居 segs 后。)
            if (fk > 0) {
                const fpk: usize = fk - 1;
                for (spill_vals.items, 0..) |fsv, fsi| {
                    {
                        var fis_mark = false;
                        for (zspill_marks.items) |fz| if (fz.marker == fsv) {
                            fis_mark = true;
                            break;
                        };
                        if (fis_mark) continue;
                    }
                    var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fulist.deinit(gpa);
                    for (spill_uses.items) |fsu| {
                        if (fsu.val != fsv or fsu.user == zret) continue;
                        for (segs.items[fpk].items) |fm| if (fm == fsu.user) {
                            try fulist.append(gpa, fsu.user);
                            break;
                        };
                    }
                    if (fulist.items.len == 0) continue;
                    const tmp_air_fld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fld.typeOf(fsv.toRef(), ip);
                    const flfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const flld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = flfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ flfp, flld });
                    var fwalker2 = RefWalker{ .sema = sema };
                    for (fulist.items) |fu| {
                        const frr2 = try fwalker2.visit(fu, .{ .replace = .{ .old = fsv, .new = flld.toRef() } });
                        if (!frr2.ok) unreachable;
                    }
                }
                for (zspill_marks.items) |fzmr| {
                    var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fulist.deinit(gpa);
                    for (spill_uses.items) |fsu| {
                        if (fsu.val != fzmr.marker) continue;
                        if (fsu.user == zret) continue;
                        for (segs.items[fpk].items) |fm| if (fm == fsu.user) {
                            try fulist.append(gpa, fsu.user);
                            break;
                        };
                    }
                    if (fulist.items.len == 0) continue;
                    const fmr_ty = sites.items[fzmr.si].child_r_ty;
                    var fmr_si: u32 = 0;
                    while (fmr_si < spill_vals.items.len) : (fmr_si += 1) if (spill_vals.items[fmr_si] == fzmr.marker) break;
                    if (fmr_si >= spill_vals.items.len) unreachable;
                    const fmlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fmr_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + fmr_si }),
                    } } });
                    const fmlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fmr_ty.toIntern()), .operand = fmlfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fmlfp, fmlld });
                    var fwalker3 = RefWalker{ .sema = sema };
                    for (fulist.items) |fu| {
                        const frr3 = try fwalker3.visit(fu, .{ .replace = .{ .old = fzmr.marker, .new = fmlld.toRef() } });
                        if (!frr3.ok) unreachable;
                    }
                }
                // P4-2：segs 段流按溶解点展开（emitSegFlow，CONT 游标共享序列）。
                try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), segs.items[fpk].items, &z_cont_id);
                for (spill_vals.items, 0..) |fsv, fsi| {
                    var fdefined = false;
                    for (segs.items[fpk].items) |fm| if (fm == fsv) {
                        fdefined = true;
                        break;
                    };
                    if (!fdefined) continue;
                    const tmp_air_fst: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fst.typeOf(fsv.toRef(), ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fsfp.toRef(), .rhs = fsv.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fsfp, fsst });
                }
                // P4-5：紧前段源实参晚存（segs[fpk] 码已执行，值就绪；直引存子帧 param
                // 槽；R 段 call 实参自子帧 load——首驱存值，resume 直跳 R 越过本段仍读
                // 子帧回传值，与探针注释“重调链不重跑 mid，实参走子帧 param 槽回传”一致）。
                for (fst.args.items, 0..) |faref2, fj2| {
                    const foi2 = faref2.toIndexAllowNone() orelse continue;
                    var is_prev_seg = false;
                    for (segs.items[fpk].items) |m| if (m == foi2) {
                        is_prev_seg = true;
                        break;
                    };
                    if (!is_prev_seg) continue;
                    const fpj2 = Type.fromInterned(fst.ptypes.items[fj2]);
                    const fpp2 = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fpj2)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = @intCast(1 + fj2) }),
                    } } });
                    const fpst2 = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fpp2.toRef(), .rhs = faref2,
                    } } });
                    try z_main.appendSlice(gpa, &.{ fpp2, fpst2 });
                }
            }
            // cancel 检查（F 方案 select 版，零 cond，逐站统一含首站：
            // 空 else 臂杀一切 S 后 live（定律 1 完全体）——select 纯数据无 mirror。
            // select 跳 DONE／R（!cancel 路直跳 R 头，R 标前置头部派生，首入重入皆全）；
            // 首站 setup 已在段头执行，cancel 跳 DONE 跳过 R 无害（首入即 cancel 直接终局）。
            {
                const fbool_ty = Type.fromInterned(.bool_type);
                const fbool_ref = Air.internedToRef(fbool_ty.toIntern());
                const ftc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                    .operand = t_arg.toRef(),
                } } });
                const fcp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fbool_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = ftc.toRef(), .field_index = z_task_field_canceling }),
                } } });
                const fcld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = fbool_ref, .operand = fcp.toRef(),
                } } });
                // P4-station-2c：cancel 判静态化（canceling→DONE，否则→R）。
                const fcjump = try lw.appendZCondBr(fcld.toRef(), z_done_id, frid);
                try z_main.appendSlice(gpa, &.{ ftc, fcp, fcld, fcjump });
            }
            // R 段缓冲（4d 取＋R 标＋重派生＋4a＋site_res＋call＋cmp；旧体同逻辑）。
            var fhead: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer fhead.deinit(gpa);
            // R 段 frame/base 新鲜派生（同 S 段 mirror 隔离；段内 def，用站自闭包；
            // 置 4d 之前，4d 取即用）。
            const ffcasted = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            const ffbase = try lw.appendZLabelAddr(0, usize_ref);
            // R 标前置头部（cancel select !cancel 路直跳 R 头；头部派生首入重入皆全；
            // 旧体 R 标居 4d 后，S_setup 占位已删，此处置头终结 S_k BB 划分）。
            try fhead.appendSlice(gpa, &.{ try lw.appendZLabel(frid), ffcasted, ffbase });
            {
                const sargs = &sites.items[fk].args;
                for (sargs.items) |*far| {
                    const foi = far.*.toIndexAllowNone() orelse continue;
                    var fsi: usize = 0;
                    while (fsi < spill_vals.items.len) : (fsi += 1) if (spill_vals.items[fsi] == foi) break;
                    if (fsi >= spill_vals.items.len) continue;
                    const tmp_air_fsu: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fsu.typeOf(far.*, ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = fsfp.toRef(),
                    } } });
                    try fhead.appendSlice(gpa, &.{ fsfp, fsld });
                    far.* = fsld.toRef();
                }
            }
            const fctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = child_slot }),
            } } });
            const fctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_ty)).toIntern()),
                .operand = fctp_r.toRef(),
            } } });
            try fhead.appendSlice(gpa, &.{ fctp_r, fctp_rk });
            const fcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = fctp_rk.toRef(),
            } } });
            try fhead.append(gpa, fcany);
            var fr_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer fr_args.deinit(gpa);
            try fr_args.appendSlice(gpa, fst.args.items);
            for (fr_args.items, 0..) |*far2, fj2| {
                const foi2 = far2.*.toIndexAllowNone() orelse continue;
                if (sema.air_instructions.items(.tag)[@intFromEnum(foi2)] == .arg) continue;
                const fpj2 = Type.fromInterned(fst.ptypes.items[fj2]);
                const ffp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fpj2)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_rk.toRef(), .field_index = @intCast(1 + fj2) }),
                } } });
                const fld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fpj2.toIntern()), .operand = ffp.toRef(),
                } } });
                try fhead.appendSlice(gpa, &.{ ffp, fld });
                far2.* = fld.toRef();
            }
            const fsite_res: Air.Inst.Ref = blk: {
                if (fst.child_r_ty.toIntern() == .void_type) break :blk null_opt;
                const fap = fst.alloc orelse unreachable;
                const fzany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = fap.toRef(),
                } } });
                const fzwo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = fzany.toRef(),
                } } });
                try fhead.appendSlice(gpa, &.{ fzany, fzwo });
                break :blk fzwo.toRef();
            };
            const fcall = try compChildCall(pt, sema, &lw, fst.callee_ref, fr_args.items, t_arg.toRef(), fcany.toRef(), fsite_res);
            try fhead.append(gpa, fcall);
            const fcmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                .lhs = fcall.toRef(), .rhs = yielded_ref,
            } } });
            try fhead.append(gpa, fcmp);
            try z_main.appendSlice(gpa, fhead.items);
            // R 段尾（F 方案零 cond：zld 先行＋存 pc 无条件＋select 路由＋jump；
            // NEXT＝下站 S（末站 S_END）；done 路 segs 在 S 段，yield 永不执行）。
            // R 段 zld（同驱 done 值直取；恒 xseg 存帧槽，S 段取；纯读幂等置 jump 前——
            // 置 jump 后则 LLVM 无 BB（Invalid instruction with no BB），禁后置。
            // 无登记即无用点（discard 形）：全跳过（无取无存，零动作即正确）。
            const fz_raddr = try lw.appendZLabelAddr(frid, usize_ref);
            const fz_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                .lhs = fz_raddr.toRef(), .rhs = ffbase.toRef(),
            } } });
            const fz_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                .ty = u32_ref, .operand = fz_off.toRef(),
            } } });
            const fz_pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = z_frame_field_pc }),
            } } });
            const fz_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = fz_pcf.toRef(), .rhs = fz_off32.toRef(),
            } } });
            // P4-station-2c：R 判静态化（fcmp→EXIT／NEXT）。
            const fnx_id: u32 = if (fk + 1 == sites.items.len) z_sbase + @as(u32, @intCast(sites.items.len)) else z_sbase + @as(u32, @intCast(fk)) + 1;
            const frt_jump = try lw.appendZCondBr(fcmp.toRef(), z_exit_id, fnx_id);
            if (fst.child_r_ty.toIntern() != .void_type) {
                var fmsi: u32 = 0;
                while (fmsi < spill_vals.items.len) : (fmsi += 1) if (spill_vals.items[fmsi] == fst.marker) break;
                if (fmsi < spill_vals.items.len) {
                    const fap2 = fst.alloc orelse unreachable;
                const fzld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fst.child_r_ty.toIntern()), .operand = fap2.toRef(),
                } } });
                try z_main.append(gpa, fzld);
                {
                    // 登记下标复用外层 fmsi（本块即门内，必命中；禁二次查找）。
                    const fmfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_r_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = spill_base + fmsi }),
                    } } });
                    const fmst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fmfp.toRef(), .rhs = fzld.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fmfp, fmst });
                    }
                }
            }
            try z_main.appendSlice(gpa, &.{ fz_raddr, fz_off, fz_off32, fz_pcf, fz_st, frt_jump });
            // S 段已发（含 segs／cancel／尾逻辑；R 段仅路由）。
        }
        // S_END 段（F 方案：末站 segs＋res_store＋跳 DONE；cancel 回卷不经此，直 ret.done）。
        {
            const fsend_id: u32 = z_sbase + @as(u32, @intCast(sites.items.len));
            const fsegs_last: usize = sites.items.len - 1;
            // S_END frame 新鲜派生（段内 def 隔离）。
            const fse12 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            try z_main.appendSlice(gpa, &.{ try lw.appendZLabel(fsend_id), fse12 });
            for (spill_vals.items, 0..) |fsv, fsi| {
                {
                    var fis_mark = false;
                    for (zspill_marks.items) |fz| if (fz.marker == fsv) {
                        fis_mark = true;
                        break;
                    };
                    if (fis_mark) continue;
                }
                var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fulist.deinit(gpa);
                for (spill_uses.items) |fsu| {
                    if (fsu.val != fsv) continue;
                    if (fsu.user == zret) {
                        try fulist.append(gpa, fsu.user);
                        continue;
                    }
                    for (segs.items[fsegs_last].items) |fm| if (fm == fsu.user) {
                        try fulist.append(gpa, fsu.user);
                        break;
                    };
                }
                if (fulist.items.len == 0) continue;
                const tmp_air_fld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const fv_ty = tmp_air_fld.typeOf(fsv.toRef(), ip);
                const flfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                } } });
                const flld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fv_ty.toIntern()), .operand = flfp.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ flfp, flld });
                var fwalker2 = RefWalker{ .sema = sema };
                for (fulist.items) |fu| {
                    const frr2 = try fwalker2.visit(fu, .{ .replace = .{ .old = fsv, .new = flld.toRef() } });
                    if (!frr2.ok) unreachable;
                }
            }
            for (zspill_marks.items) |fzmr| {
                var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fulist.deinit(gpa);
                for (spill_uses.items) |fsu| {
                    if (fsu.val != fzmr.marker) continue;
                    if (fsu.user == zret) {
                        try fulist.append(gpa, fsu.user);
                        continue;
                    }
                    for (segs.items[fsegs_last].items) |fm| if (fm == fsu.user) {
                        try fulist.append(gpa, fsu.user);
                        break;
                    };
                }
                if (fulist.items.len == 0) continue;
                const fmr_ty = sites.items[fzmr.si].child_r_ty;
                var fmr_si: u32 = 0;
                while (fmr_si < spill_vals.items.len) : (fmr_si += 1) if (spill_vals.items[fmr_si] == fzmr.marker) break;
                if (fmr_si >= spill_vals.items.len) unreachable;
                const fmlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fmr_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + fmr_si }),
                } } });
                const fmlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fmr_ty.toIntern()), .operand = fmlfp.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ fmlfp, fmlld });
                var fwalker3 = RefWalker{ .sema = sema };
                for (fulist.items) |fu| {
                    const frr3 = try fwalker3.visit(fu, .{ .replace = .{ .old = fzmr.marker, .new = fmlld.toRef() } });
                    if (!frr3.ok) unreachable;
                }
            }
            // P4-2：末段流按溶解点展开（emitSegFlow）。
            try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), segs.items[fsegs_last].items, &z_cont_id);
            for (spill_vals.items, 0..) |fsv, fsi| {
                var fdefined = false;
                for (segs.items[fsegs_last].items) |fm| if (fm == fsv) {
                    fdefined = true;
                    break;
                };
                if (!fdefined) continue;
                const tmp_air_fst: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const fv_ty = tmp_air_fst.typeOf(fsv.toRef(), ip);
                const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                } } });
                const fsst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = fsfp.toRef(), .rhs = fsv.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ fsfp, fsst });
            }
            const fzret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            if (result_ptr_ref) |frp| {
                const fres_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = frp, .rhs = fzret_ref,
                } } });
                try z_main.append(gpa, fres_store);
            }
            // P4-station-2b：静态直跳 DONE。
            const fz_done_jump = try lw.appendZBr(z_done_id);
            try z_main.appendSlice(gpa, &.{fz_done_jump});
        }
        // 统一双尾（leaf 同构；旧路同形复刻）。
        const fz_done_lbl = try lw.appendZLabel(z_done_id);
        const fz_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        const fz_exit_lbl = try lw.appendZLabel(z_exit_id);
        try z_main.appendSlice(gpa, &.{ fz_done_lbl, fz_dret, fz_exit_lbl, z_yret });
        try lw.setMainBody(z_main.items);
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
            const fon = ip.indexToKey(func_index).func.owner_nav;
            zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(fon)), frame_ty.toIntern()) catch {};
        }
        log.debug("comp {} lowered: plant-1b-flat", .{func_index});
        return true;
    }
    for (sites.items) |_| try prefix.append(gpa, .empty);
    var inner: ?Air.Inst.Index = null; // cond[k+1]（嵌 else_k 尾）
    var k: usize = sites.items.len;
    while (k > npre) {
        k -= 1;
        const st = sites.items[k];
        const rid: u32 = @as(u32, @intCast(k - npre + 1)) + @as(u32, @intCast(arm_sites.items.len)); // J1：臂 R 在前，尾站 R 顺延（S1：pre 前缀扣减；直线退化不变）
        var head: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer head.deinit(gpa);
        // 4d：setup 用点 spill 取（spill 登记值作本站实参：帧槽取→存子帧 param＋调参；
        // 后续 R 经 4a 回读衔接，链式闭环。常量/.arg 不在登记中天然跳过。）
        {
            const sargs = &sites.items[k].args;
            for (sargs.items) |*ar| {
                const oi = ar.*.toIndexAllowNone() orelse continue;
                var si: usize = 0;
                while (si < spill_vals.items.len) : (si += 1) if (spill_vals.items[si] == oi) break;
                if (si >= spill_vals.items.len) continue;
                const tmp_air_su: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const sv_ty = tmp_air_su.typeOf(ar.*, ip);
                const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
                } } });
                const sld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(sv_ty.toIntern()), .operand = sfp.toRef(),
                } } });
                try head.appendSlice(gpa, &.{ sfp, sld });
                ar.* = sld.toRef();
            }
        }
        // setup_k（首入一次性：子pc=0＋arg stores；单槽按各子帧型 bitcast，LLVM 零指令）。
        const ctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_ty)).toIntern()),
            .operand = ctp.toRef(),
        } } });
        const cpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = 0 }),
        } } });
        const cps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = cpp.toRef(), .rhs = zero_u32,
        } } });
        try head.appendSlice(gpa, &.{ ctp, ctp_k, cpp, cps });
        for (st.args.items, 0..) |aref, j| {
            const pj = Type.fromInterned(st.ptypes.items[j]);
            const pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = @intCast(1 + j) }),
            } } });
            const pst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = pp.toRef(), .rhs = aref,
            } } });
            try head.appendSlice(gpa, &.{ pp, pst });
        }
        // R_k head（label＋子指针重派生：setup 值不支配 R，leaf R-head 同构）。
        try head.append(gpa, try lw.appendZLabel(rid));
        const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_ty)).toIntern()),
            .operand = ctp_r.toRef(),
        } } });
        try head.appendSlice(gpa, &.{ ctp_r, ctp_rk });
        const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = ctp_rk.toRef(),
        } } });
        try head.append(gpa, cany);
        // 4a：段源实参 load-back（R 直入跳过定义段；值＝setup 存入子帧 param 者，帧持久；
        // prologue/常量直用，支配全函数。门段已保段源早段。）
        var r_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer r_args.deinit(gpa);
        try r_args.appendSlice(gpa, st.args.items);
        for (r_args.items, 0..) |*ar, j| {
            const oi = ar.*.toIndexAllowNone() orelse continue;
            // 切片卫生：改写期 tags 借用已悬空（append 重分配），逐项现取（文件纪律）。
            if (sema.air_instructions.items(.tag)[@intFromEnum(oi)] == .arg) continue;
            const pj = Type.fromInterned(st.ptypes.items[j]);
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_rk.toRef(), .field_index = @intCast(1 + j) }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(pj.toIntern()), .operand = fp.toRef(),
            } } });
            try head.appendSlice(gpa, &.{ fp, ld });
            ar.* = ld.toRef();
        }
        // P1：非 void 子结果指针＝本站点栈 alloc（prologue 精确 R；*R→*anyopaque→wrap）。
        const site_res: Air.Inst.Ref = blk: {
            if (st.child_r_ty.toIntern() == .void_type) break :blk null_opt;
            const ap = st.alloc orelse unreachable; // prologue 必备（非 void 站）
            const zany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = ap.toRef(),
            } } });
            const zwo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                .ty = opt_anyopaque_ref, .operand = zany.toRef(),
            } } });
            try head.appendSlice(gpa, &.{ zany, zwo });
            break :blk zwo.toRef();
        };
        const call = try compChildCall(pt, sema, &lw, st.callee_ref, r_args.items, t_arg.toRef(), cany.toRef(), site_res);
        try head.append(gpa, call);
        const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = call.toRef(), .rhs = yielded_ref,
        } } });
        try head.append(gpa, cmp);
        // then_k（悬挂臂；各臂自备取址，def 闭包）。
        const z_raddr = try lw.appendZLabelAddr(rid, usize_ref);
        // J1：臂形时 pc 字段臂内新鲜派生（5c 下 prologue pc_ptr 孤儿不可见；臂内自闭包零共享）。
        // 直线形沿用 prologue 共享（嵌套臂 reconcile 既有，不动）。
        const z_pc_ptr: Air.Inst.Ref = if (arm_sites.items.len > 0) blk: {
            const zpf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
            } } });
            break :blk zpf.toRef();
        } else pc_ptr_idx.toRef();
        const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = z_off.toRef(),
        } } });
        const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = z_pc_ptr, .rhs = z_off32.toRef(),
        } } });
        // P4-station-2b：静态直跳 EXIT。
        const z_exit = try lw.appendZBr(z_exit_id);
        const z_then_pre: ?Air.Inst.Index = if (arm_sites.items.len > 0) z_pc_ptr.toIndexAllowNone() else null;
        const then_base = [_]Air.Inst.Index{ z_raddr, z_off, z_off32, z_st, z_exit };
        const then_arm: []const Air.Inst.Index = if (z_then_pre) |zp| &[_]Air.Inst.Index{ z_raddr, zp, z_off, z_off32, z_st, z_exit } else &then_base;
        // else_k 组装。
        var else_arm_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_arm_l.deinit(gpa);
        // else_k 组装（非 void 子先取值＋marker remap：load 居 else 头支配后段；
        // 门段已验用点⊆后段+dbg/zret，改写确定性复跑 !ok→unreachable）。
        // 4c：任一跨段用点→走 spill 逐段取（下），此处不全局 remap（else 头 load 会被 resume 跳过）。
        var has_xseg = false;
        if (st.child_r_ty.toIntern() != .void_type) {
            for (spill_uses.items) |su| {
                if (su.val != st.marker) continue;
                if (su.user == zret and k + 1 == sites.items.len) continue; // 末站尾 ret＝段内
                var in_own = false;
                for (segs.items[k].items) |m| if (m == su.user) {
                    in_own = true;
                    break;
                };
                if (!in_own) {
                    has_xseg = true;
                    break;
                }
            }
        }
        // P1：else 头先 load 栈 alloc（同驱 done 值；xseg→存帧槽，余→全局 remap 段内直连）。
        if (st.child_r_ty.toIntern() != .void_type) {
            const ap2 = st.alloc orelse unreachable; // prologue 必备（非 void 站）
            const zld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(st.child_r_ty.toIntern()), .operand = ap2.toRef(),
            } } });
            try else_arm_l.append(gpa, zld);
            if (has_xseg) {
                // 跨段：done 臂存帧槽（“zres 免存”优化删；phase-1 多存认账；4b/4c 逐段取）。
                var msi: u32 = 0;
                while (msi < spill_vals.items.len) : (msi += 1) if (spill_vals.items[msi] == st.marker) break;
                if (msi >= spill_vals.items.len) unreachable; // survey 已登记
                const mfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_r_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + msi }),
                } } });
                const mst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = mfp.toRef(), .rhs = zld.toRef(),
                } } });
                try else_arm_l.appendSlice(gpa, &.{ mfp, mst });
            } else {
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var j: u32 = 0;
            while (j < flat_len) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == st.marker) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = st.marker, .new = zld.toRef() } });
                if (!rr.ok) unreachable; // 门段同输入已验，确定性复跑必 ok
            }
            }
        }
        // 4b：本段用点 spill 取（段头 load 支配段体；单用户逐点 remap，多段各取互不串扰）。
        for (spill_vals.items, 0..) |sv, si| {
            // P1：marker 帧槽走 4c（4b 通用循环跳过，禁双取）。
            {
                var is_mark = false;
                for (zspill_marks.items) |z| if (z.marker == sv) {
                    is_mark = true;
                    break;
                };
                if (is_mark) continue;
            }
            var ulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ulist.deinit(gpa);
            for (spill_uses.items) |su| {
                if (su.val != sv or su.user == zret) continue;
                for (segs.items[k].items) |m| if (m == su.user) {
                    try ulist.append(gpa, su.user);
                    break;
                };
            }
            if (ulist.items.len == 0) continue;
            const tmp_air_ld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_ld.typeOf(sv.toRef(), ip);
            const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(sv_ty.toIntern()), .operand = lfp.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ lfp, lld });
            var walker = RefWalker{ .sema = sema };
            for (ulist.items) |u| {
                const rr = try walker.visit(u, .{ .replace = .{ .old = sv, .new = lld.toRef() } });
                if (!rr.ok) unreachable; // 门段已登记，确定性复跑必 ok
            }
        }
        // 4c：marker 跨段用点取（zres 槽免存；子 R 类型；本站段＋末站尾 ret 用点各取）。
        for (zspill_marks.items) |zmr| {
            var ulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ulist.deinit(gpa);
            for (spill_uses.items) |su| {
                if (su.val != zmr.marker) continue;
                if (su.user == zret) {
                    if (k + 1 == sites.items.len) try ulist.append(gpa, su.user);
                    continue;
                }
                for (segs.items[k].items) |m| if (m == su.user) {
                    try ulist.append(gpa, su.user);
                    break;
                };
            }
            if (ulist.items.len == 0) continue;
            const mr_ty = sites.items[zmr.si].child_r_ty;
            // P1：源＝marker spill 帧槽（done 臂已存；“zres 免存”删，4c 形保留只换源）。
            var mr_si: u32 = 0;
            while (mr_si < spill_vals.items.len) : (mr_si += 1) if (spill_vals.items[mr_si] == zmr.marker) break;
            if (mr_si >= spill_vals.items.len) unreachable; // survey 已登记
            const mlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(mr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + mr_si }),
            } } });
            const mlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(mr_ty.toIntern()), .operand = mlfp.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ mlfp, mlld });
            var walker = RefWalker{ .sema = sema };
            for (ulist.items) |u| {
                const rr = try walker.visit(u, .{ .replace = .{ .old = zmr.marker, .new = mlld.toRef() } });
                if (!rr.ok) unreachable; // 门段已登记，确定性复跑必 ok
            }
        }
        try else_arm_l.appendSlice(gpa, segs.items[k].items);
        // 4b：本段定义 spill 存（段尾；后段/尾用点经帧续命，首入先行＋脊柱序铁律）。
        for (spill_vals.items, 0..) |sv, si| {
            var defined = false;
            for (segs.items[k].items) |m| if (m == sv) {
                defined = true;
                break;
            };
            if (!defined) continue;
            const tmp_air_st: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_st.typeOf(sv.toRef(), ip);
            const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = sfp.toRef(), .rhs = sv.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ sfp, sst });
        }
        if (k + 1 == sites.items.len) {
            // 4b：尾 ret 跨段用点 spill 取（末站 else 头，支配 res_store；单点 remap）。
            // P1：marker 尾 ret 走 4c（此处跳过，禁双取）。
            for (spill_vals.items, 0..) |sv, si| {
                {
                    var is_mark = false;
                    for (zspill_marks.items) |z| if (z.marker == sv) {
                        is_mark = true;
                        break;
                    };
                    if (is_mark) continue;
                }
                var need = false;
                for (spill_uses.items) |su| if (su.val == sv and su.user == zret) {
                    need = true;
                    break;
                };
                if (!need) continue;
                const tmp_air_tl: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const sv_ty = tmp_air_tl.typeOf(sv.toRef(), ip);
                const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
                } } });
                const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(sv_ty.toIntern()), .operand = lfp.toRef(),
                } } });
                try else_arm_l.appendSlice(gpa, &.{ lfp, lld });
                var walker = RefWalker{ .sema = sema };
                const rr = try walker.visit(zret, .{ .replace = .{ .old = sv, .new = lld.toRef() } });
                if (!rr.ok) unreachable; // 门段已登记，确定性复跑必 ok
            }
            // 尾 ret 操作数现读（marker remap 后鲜值；1b-4 接 spill 同步覆写本键）。
            const zret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            if (result_ptr_ref) |rp| {
                const res_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = rp, .rhs = zret_ref,
                } } });
                try else_arm_l.append(gpa, res_store);
            }
            // P4-station-2b：else 臂静态直跳 DONE。
            const z_done_jump = try lw.appendZBr(z_done_id);
            try else_arm_l.appendSlice(gpa, &.{z_done_jump});
        } else {
            // 强制回卷（spec §5.2/R2；旧机 cancelPtr 原生 if 同形）：done 后查 canceling→
            // then 直接 ret.done（截断后续站；defer 自然触发，result 未写合语义），else 续脊柱。
            const bool_ty = Type.fromInterned(.bool_type);
            const bool_ref = Air.internedToRef(bool_ty.toIntern());
            const tc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                .operand = t_arg.toRef(),
            } } });
            const cp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = tc.toRef(), .field_index = z_task_field_canceling }),
            } } });
            const cld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = bool_ref, .operand = cp.toRef(),
            } } });
            const cret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
            // cret 仅居 then 臂（线性流禁 ret，否则截断后续；def 闭包：then 自备）。
            try else_arm_l.appendSlice(gpa, &.{ tc, cp, cld });
            var ccont: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ccont.deinit(gpa);
            try ccont.appendSlice(gpa, prefix.items[k + 1].items);
            try ccont.append(gpa, inner.?);
            const cpay = try sema.addExtra(Air.CondBr{
                .then_body_len = 1,
                .else_body_len = @intCast(ccont.items.len),
                .branch_hints = .{},
            });
            try sema.air_extra.ensureUnusedCapacity(gpa, 1 + ccont.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cret}));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(ccont.items));
            const ccond = try lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
                .operand = cld.toRef(), .payload = cpay,
            } } });
            try else_arm_l.append(gpa, ccond);
        }
        const cond_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_arm.len),
            .else_body_len = @intCast(else_arm_l.items.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_arm.len + else_arm_l.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm_l.items));
        const cond = try lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cmp.toRef(), .payload = cond_pay,
        } } });
        if (k == npre) try z_main.appendSlice(gpa, head.items);
        if (k > npre) try prefix.items[k].appendSlice(gpa, head.items);
        if (k == npre) try z_main.append(gpa, cond);
        inner = cond;
    }
    // 统一双尾（leaf 同构）：DONE 完成唯一返回点，EXIT 挂起唯一返回点。
    const z_done_lbl = try lw.appendZLabel(z_done_id);
    const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const z_exit_lbl = try lw.appendZLabel(z_exit_id);
    try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b{s}", .{ func_index, if (sites.items.len > 1) "3" else "1" });
    return true;
}

fn lowerCompositor(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    // P3-3 删旧机：plant 全接管（他形响亮拒，marker 残留→codegen TODO 旧语义）。
    // 旧机（CompCtx/chain/seg/clone＋isDataInline/isCallTag）已删，见 git 历史。
    return try lowerCompPlant1b1(pt, func_index, sema);
}

/// AIR 全量 Ref 访问器（增量 2：param uses 改写＋跨块检查）。
/// 设计：layer-1 按 Data 变体泛处理（全 tag 自动覆盖）；layer-2 按 tag 处理
/// 含 Ref 的 extra；未知一律返回 ok=false（调用方跳过函数，保基线）。
/// 约束：visit 内禁 append（切片稳定假设）；Ref 比对恒经 toIndex 守卫
/// （类型/const 的 interned ref 自动排除，防串扰）。
const RefWalker = struct {
    sema: *Sema,

    const Ctx = union(enum) {
        find: Air.Inst.Index,
        replace: struct { old: Air.Inst.Index, new: Air.Inst.Ref },
        // P2 自建断言：校验操作数引用完整性（defined-set 未命中即 dangling→ok=false；
        // infallible：contains 纯读，诊断走 log）。
        verify: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    };
    const Res = struct { ok: bool, found: bool };

    fn slot(_: *RefWalker, ref_ptr: *Air.Inst.Ref, ctx: Ctx) Res {
        const t = ref_ptr.*.toIndex() orelse return .{ .ok = true, .found = false };
        switch (ctx) {
            .find => |f| return .{ .ok = true, .found = t == f },
            .verify => |set| {
                if (set.contains(t)) return .{ .ok = true, .found = false };
                log.debug("zassert: dangling operand ref %{}", .{@intFromEnum(t)});
                return .{ .ok = false, .found = false };
            },
            .replace => |r| {
                if (t != r.old) return .{ .ok = true, .found = false };
                ref_ptr.* = r.new;
                return .{ .ok = true, .found = true };
            },
        }
    }

    fn extra(w: *RefWalker, tag: Air.Inst.Tag, payload: u32, ctx: Ctx) Res {
        const items = w.sema.air_extra.items;
        const bin2 = struct {
            fn f(w2: *RefWalker, p: u32, ctx2: Ctx) Res {
                const r1 = w2.slot(@ptrCast(&w2.sema.air_extra.items[p]), ctx2);
                const r2 = w2.slot(@ptrCast(&w2.sema.air_extra.items[p + 1]), ctx2);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            }
        }.f;
        switch (tag) {
            // Bin 形 {lhs, rhs}（ty_pl 系 TyPlBin 组；pl_op 系 select/mul_add）。
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .select, .mul_add, .cmp_vector, .cmp_vector_optimized,
            .z_resume, .z_cancel,
            => return bin2(w, payload, ctx),
            // vector_store_elem payload 同 Bin（vector_ptr 走变体层）。
            .vector_store_elem => return bin2(w, payload, ctx),
            .struct_field_ptr, .struct_field_val => {
                return w.slot(@ptrCast(&items[payload]), ctx);
            },
            .union_init => return w.slot(@ptrCast(&items[payload + 1]), ctx),
            .field_parent_ptr => return w.slot(@ptrCast(&items[payload]), ctx),
            .cmpxchg_weak, .cmpxchg_strong => {
                const r1 = w.slot(@ptrCast(&items[payload]), ctx);
                const r2 = w.slot(@ptrCast(&items[payload + 1]), ctx);
                const r3 = w.slot(@ptrCast(&items[payload + 2]), ctx);
                return .{ .ok = r1.ok and r2.ok and r3.ok, .found = r1.found or r2.found or r3.found };
            },
            .atomic_rmw => return w.slot(@ptrCast(&items[payload]), ctx),
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const n: usize = @intCast(items[payload]);
                var ok = true;
                var found = false;
                var k: usize = 0;
                while (k < n) : (k += 1) {
                    const r = w.slot(@ptrCast(&items[payload + 1 + k]), ctx);
                    ok = ok and r.ok;
                    found = found or r.found;
                }
                return .{ .ok = ok, .found = found };
            },
            // 无 Ref extra（体为 index 列表/u32/字符串/类型，安全忽略）。
            .block, .dbg_inline_block, .loop, .cond_br,
            .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .z_labeladdr, .z_indirectbr,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
            => return .{ .ok = true, .found = false },
            // 未覆盖（含 Ref extra 或未知）：保守跳过函数。
            else => return .{ .ok = false, .found = false },
        }
    }

    fn visit(w: *RefWalker, idx: Air.Inst.Index, ctx: Ctx) Zcu.SemaError!Res {
        const sema = w.sema;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const tag = tags[@intFromEnum(idx)];
        // tag switch：变体归属以 print.zig 分组为准（误归类=坏解码，宁可漏进 else 跳过）。
        switch (tag) {
            // un_op（print writeUnOp 组）：单值操作数。
            .is_null, .is_non_null, .is_null_ptr, .is_non_null_ptr, .is_err, .is_non_err,
            .is_err_ptr, .is_non_err_ptr, .ret, .ret_safe, .ret_load, .is_named_enum_value,
            .tag_name, .error_name, .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2,
            .log10, .floor, .ceil, .round, .trunc_float, .neg, .neg_optimized,
            .cmp_lt_errors_len, .set_err_return_trace, .c_va_end,
            => return w.slot(&datas[@intFromEnum(idx)].un_op, ctx),
            // bin_op（print writeBinOp 组）：双值操作数。
            .add, .add_optimized, .add_safe, .add_wrap, .add_sat, .sub, .sub_optimized,
            .sub_safe, .sub_wrap, .sub_sat, .mul, .mul_optimized, .mul_safe, .mul_wrap,
            .mul_sat, .div_float, .div_trunc, .div_floor, .div_exact, .rem, .mod,
            .bit_and, .bit_or, .xor, .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt,
            .cmp_neq, .bool_and, .bool_or, .store, .store_safe, .array_elem_val,
            .slice_elem_val, .ptr_elem_val, .shl, .shl_exact, .shl_sat, .shr, .shr_exact,
            .set_union_tag, .min, .max, .div_float_optimized, .div_trunc_optimized,
            .div_floor_optimized, .div_exact_optimized, .rem_optimized, .mod_optimized,
            .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized, .cmp_gte_optimized,
            .cmp_gt_optimized, .cmp_neq_optimized, .memcpy, .memmove, .memset, .memset_safe,
            => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].bin_op.lhs, ctx);
                const r2 = w.slot(&datas[@intFromEnum(idx)].bin_op.rhs, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // ty_op（print writeTyOp 组＋z_yield 系）：只换 operand（ty 系类型串扰由 toIndex 守卫）。
            .not, .bitcast, .load, .fptrunc, .fpext, .intcast, .intcast_safe, .trunc,
            .optional_payload, .optional_payload_ptr, .optional_payload_ptr_set,
            .errunion_payload_ptr_set, .wrap_optional, .unwrap_errunion_payload,
            .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .unwrap_errunion_err_ptr,
            .wrap_errunion_payload, .wrap_errunion_err, .slice_ptr, .slice_len,
            .ptr_slice_len_ptr, .ptr_slice_ptr_ptr, .struct_field_ptr_index_0,
            .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3,
            .array_to_slice, .float_from_int, .splat, .int_from_float,
            .int_from_float_optimized, .int_from_float_safe, .int_from_float_optimized_safe,
            .get_union_tag, .clz, .ctz, .popcount, .byte_swap, .bit_reverse, .abs,
            .error_set_has_value, .addrspace_cast, .c_va_arg, .c_va_copy,
            .z_yield, .z_task, .z_task_ty,
            => return w.slot(&datas[@intFromEnum(idx)].ty_op.operand, ctx),
            // 无值 Ref（no_op/.ty/.arg/dbg/repeat/inferred/ty_nav 系）：安全忽略。
            .trap, .breakpoint, .dbg_empty_stmt, .unreach, .ret_addr, .frame_addr,
            .save_err_return_trace_index, .alloc, .ret_ptr, .err_return_trace, .c_va_start,
            .arg, .dbg_stmt, .repeat, .inferred_alloc, .inferred_alloc_comptime,
            .runtime_nav_ptr,
            .z_label,
            // z-pass P3：z_br 载荷纯 id（ZLabel 别名），无值引用。
            .z_br,
            => return .{ .ok = true, .found = false },
            // br：只换 operand（block_inst 系 index）。switch_dispatch 另走 SKIP。
            .br => return w.slot(&datas[@intFromEnum(idx)].br.operand, ctx),
            // pl_op＋无 Ref extra：换 operand 即可。
            .cond_br, .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .wasm_memory_grow,
            .z_indirectbr,
            // z-pass P3：z_condbr 载荷纯 id 对（ZCondBr），只 operand 真引用。
            .z_condbr,
            => return w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx),
            // pl_op＋switch extra：只换 operand（被测值真引用）；extra 全跳过——
            // hints 系 u32 包、items/ranges 系 comptime 常量（toIndex 恒 null，换无妨但无谓）、
            // bodies 系 index 表（flat 扫描逐条覆盖）。误换 match 表＝静默错码，故显式跳过。
            .switch_br, .loop_switch_br => return w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx),
            // pl_op＋Bin extra：operand＋lhs/rhs。
            .select, .mul_add => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // pl_op＋AtomicRmw extra：operand＋extra.operand。
            .atomic_rmw => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // pl_op＋Call extra：func（operand）＋args 表。
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // ty_pl＋无 Ref extra（index 体/u32）：安全忽略。
            .block, .dbg_inline_block, .loop, .z_labeladdr,
            => return .{ .ok = true, .found = false },
            // ty_pl＋z marker（含 Ref extra，L2a）：z_call trailing 唯一 inner `.call` ref
            // （args_len 仅记数；用户实参归 inner 所有，不重复拥有）；
            // z_spawn＝ZSpawn{allocator, call, alloc} 三槽全访。
            .@"z_call" => {
                const pay = datas[@intFromEnum(idx)].ty_pl.payload;
                return w.slot(@ptrCast(&w.sema.air_extra.items[pay + 1]), ctx);
            },
            .z_spawn => {
                const pay = datas[@intFromEnum(idx)].ty_pl.payload;
                const items = w.sema.air_extra.items;
                const r1 = w.slot(@ptrCast(&items[pay]), ctx);
                const r2 = w.slot(@ptrCast(&items[pay + 1]), ctx);
                const r3 = w.slot(@ptrCast(&items[pay + 2]), ctx);
                return .{ .ok = r1.ok and r2.ok and r3.ok, .found = r1.found or r2.found or r3.found };
            },
            // ty_pl＋Bin extra（TyPlBin 组＋z 双通道）：lhs/rhs。
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .z_resume, .z_cancel,
            => return w.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // ty_pl＋杂 Ref extra（各 1～3 槽，见 extra()）：逐 tag 处理。
            .struct_field_ptr, .struct_field_val, .union_init, .field_parent_ptr,
            .cmpxchg_weak, .cmpxchg_strong, .cmp_vector, .cmp_vector_optimized,
            => return w.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // 独立变体：atomic_load/prefetch/reduce/vector_store_elem。
            .atomic_load => return w.slot(&datas[@intFromEnum(idx)].atomic_load.ptr, ctx),
            .prefetch => return w.slot(&datas[@intFromEnum(idx)].prefetch.ptr, ctx),
            .reduce, .reduce_optimized => return w.slot(&datas[@intFromEnum(idx)].reduce.operand, ctx),
            .vector_store_elem => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].vector_store_elem.vector_ptr, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].vector_store_elem.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // 未覆盖（含 Ref extra 或未知：switch/asm/shuffle/aggregate/z_driver 等）：
            // 保守跳过函数（基线安全；覆盖度随探针增量扩展）。
            else => return .{ .ok = false, .found = false },
        }
    }
};

/// P2 自建断言配套：AIR 快照＋回滚（lowerLeaf/lowerCompositor 非成功即恢复 lowering 前
/// 状态，marker 残留→codegen TODO 旧语义；孤儿变异永不外泄——改写前置门原则的制度兜底）。
/// extra 全量拷贝（含隐藏槽回填等原位覆写位；main_block 槽在列，一并恢复）。
const ZSnap = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    fn capture(sema: *Sema) Zcu.SemaError!ZSnap {
        const gpa = sema.gpa;
        return .{
            .tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag)),
            .datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data)),
            .extra = try gpa.dupe(u32, sema.air_extra.items),
        };
    }
    fn restore(s: *const ZSnap, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..s.tags.len], s.tags);
        @memcpy(sema.air_instructions.items(.data)[0..s.datas.len], s.datas);
        sema.air_instructions.len = s.tags.len;
        @memcpy(sema.air_extra.items[0..s.extra.len], s.extra);
        sema.air_extra.shrinkRetainingCapacity(s.extra.len);
    }
    fn release(s: *ZSnap, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(s.tags);
        gpa.free(s.datas);
        gpa.free(s.extra);
        s.* = .{};
    }
};

/// P2 自建断言（成功路径专检）：①引用完整性（可达体一切操作数 ref 落常量/arg/体定义，
/// 孤儿引用当场抓——bly/prev-seg 类）；②可达体零 marker 残留。支配/SSA 精查归 LLVM
/// verifier。false＝回滚＋响亮拒（调用方执行）。switch 臂 v1 跳过（欠覆盖文档化）。
fn zAssertLowered(sema: *Sema) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const xitems = sema.air_extra.items;
    const main_idx = xitems[@intFromEnum(Air.ExtraIndex.main_block)];
    if (main_idx + 1 >= xitems.len) return false;
    const main_len: u32 = xitems[main_idx];
    if (main_idx + 1 + main_len > xitems.len) return false;
    const main_body: []const Air.Inst.Index = @ptrCast(xitems[main_idx + 1 ..][0..main_len]);
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var bi: usize = 0;
    while (bi < bodies.items.len) : (bi += 1) {
        if (bodies.items.len > 1024) {
            log.debug("zassert: body tree too big", .{});
            return false;
        }
        for (bodies.items[bi]) |inst| {
            if (@intFromEnum(inst) >= tags.len) {
                log.debug("zassert: body lists unknown inst %{}", .{@intFromEnum(inst)});
                return false;
            }
            // switch 臂展开（P4-2 comp switch 容器；zAssertKids 定长槽装不下多臂）。
            const itag = tags[@intFromEnum(inst)];
            if (itag == .switch_br or itag == .loop_switch_br) {
                const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const usw = tmp_s.unwrapSwitch(inst);
                var it = usw.iterateCases();
                while (it.next()) |c| {
                    if (bodies.items.len > 1024) return false;
                    try bodies.append(gpa, c.body);
                }
                if (bodies.items.len > 1024) return false;
                try bodies.append(gpa, it.elseBody());
                continue;
            }
            const kids = zAssertKids(sema, inst) orelse return false;
            if (kids.n >= 1) try bodies.append(gpa, kids.b[0]);
            if (kids.n >= 2) try bodies.append(gpa, kids.b[1]);
        }
    }
    var defined: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer defined.deinit(gpa);
    for (bodies.items) |bd| { for (bd) |inst| try defined.put(gpa, inst, {}); }
    // 发射序 DFS（顺序检查：flat 区 use-before-def 到不了 verifier，直接死 codegen；
    // 合法 AIR 恒 def 先行，违例即孤儿/错序发射。结构引用（br/repeat）只查成员。
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    var walker = RefWalker{ .sema = sema };
    if (!(try zAssertEmitOrder(sema, main_body, &defined, &seen, &walker, 0))) return false;
    return true;
}

/// P2：嵌套体解码（纯读零变异；null＝越界/形状坏；switch 臂 v1 跳过欠覆盖文档化）。
const ZKids = struct { n: usize, b: [2][]const Air.Inst.Index };
fn zAssertKids(sema: *Sema, inst: Air.Inst.Index) ?ZKids {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const xitems = sema.air_extra.items;
    const xl = xitems.len;
    const ii = @intFromEnum(inst);
    var r: ZKids = .{ .n = 0, .b = undefined };
    switch (tags[ii]) {
        .block, .loop => {
            const pay = datas[ii].ty_pl.payload;
            if (pay >= xl) return null;
            const bl: u32 = xitems[pay];
            if (pay + 1 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 1 ..][0..bl]);
            r.n = 1;
        },
        .dbg_inline_block => {
            const pay = datas[ii].ty_pl.payload;
            if (pay + 1 >= xl) return null;
            const bl: u32 = xitems[pay + 1]; // {func, body_len}
            if (pay + 2 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 2 ..][0..bl]);
            r.n = 1;
        },
        .cond_br => {
            const pay = datas[ii].pl_op.payload;
            const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cex = tmp.extraData(Air.CondBr, pay);
            if (cex.end + cex.data.then_body_len + cex.data.else_body_len > xl) return null;
            r.b[0] = @ptrCast(xitems[cex.end..][0..cex.data.then_body_len]);
            r.b[1] = @ptrCast(xitems[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            r.n = 2;
        },
        .@"try", .try_cold => {
            const pay = datas[ii].pl_op.payload;
            if (pay >= xl) return null;
            const bl: u32 = xitems[pay]; // Try{body_len}
            if (pay + 1 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 1 ..][0..bl]);
            r.n = 1;
        },
        .try_ptr, .try_ptr_cold => {
            const pay = datas[ii].pl_op.payload;
            if (pay + 1 >= xl) return null;
            const bl: u32 = xitems[pay + 1]; // TryPtr{ptr, body_len}
            if (pay + 2 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 2 ..][0..bl]);
            r.n = 1;
        },
        else => {},
    }
    return r;
}

/// P2：真发射序 DFS（codegen 顺序直译，def 必须先行；合法 AIR 恒成立）。
/// seen 单调不清零（终结/label 不清：引用已算出值即可发射不崩，真支配违例交 verifier）。
/// 结构引用（br/repeat）只查全集成员（非值，无 null 风险）。
fn zAssertEmitOrder(
    sema: *Sema,
    body: []const Air.Inst.Index,
    full: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    seen: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    walker: *RefWalker,
    depth: u32,
) Zcu.SemaError!bool {
    if (depth > 32) return false;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |inst| {
        const ii = @intFromEnum(inst);
        if (ii >= tags.len) return false;
        const t = tags[ii];
        switch (t) {
            .z_yield, .z_task, .z_task_ty, .z_spawn, .z_resume, .z_cancel, .@"z_call" => {
                log.debug("zassert: residual marker {s} %{}", .{ @tagName(t), ii });
                return false;
            },
            else => {},
        }
        if (t == .br) {
            const blk = datas[ii].br.block_inst;
            if (!full.contains(blk)) {
                log.debug("zassert: br to unknown block %{}", .{@intFromEnum(blk)});
                return false;
            }
        } else if (t == .repeat) {
            const lp = datas[ii].repeat.loop_inst;
            if (!full.contains(lp)) {
                log.debug("zassert: repeat of unknown loop %{}", .{@intFromEnum(lp)});
                return false;
            }
        }
        const rr = try walker.visit(inst, .{ .verify = seen });
        if (!rr.ok) {
            log.debug("zassert: dangling/out-of-order use at {s} %{}", .{ @tagName(t), ii });
            return false;
        }
        try seen.put(sema.gpa, inst, {});
        // switch 臂展开（P4-2 comp switch 容器；zAssertKids 定长槽装不下多臂）。
        if (t == .switch_br or t == .loop_switch_br) {
            const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const usw = tmp_s.unwrapSwitch(inst);
            var it = usw.iterateCases();
            while (it.next()) |c| {
                if (!(try zAssertEmitOrder(sema, c.body, full, seen, walker, depth + 1))) return false;
            }
            if (!(try zAssertEmitOrder(sema, it.elseBody(), full, seen, walker, depth + 1))) return false;
            continue;
        }
        const kids = zAssertKids(sema, inst) orelse return false;
        var k: usize = 0;
        while (k < kids.n) : (k += 1) {
            if (!(try zAssertEmitOrder(sema, kids.b[k], full, seen, walker, depth + 1))) return false;
        }
    }
    return true;
}

/// P2 回滚卫生：drop 本函数 frame 登记（模板键同去；布局属被拒体，不可下游复用）。
fn zDropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    _ = zcu.frame_ty_of.swapRemove(func_index);
    const on = ip.indexToKey(func_index).func.owner_nav;
    _ = zcu.frame_ty_of.swapRemove(@enumFromInt(@intFromEnum(on)));
}

/// z-pass 2b-1：CFG survey——递归体树遍历（只观测不决策；发射零行为变化）。
/// 跑在一切门与合成之前（REJECT 体亦覆盖），输入 Sema 原始体（survey 期零 append，
/// extra 切片借用稳定；记录全是索引，天然免疫重分配）。输出 body 归属＋suspend 点表
/// （2b-2 切分／2c 结构门输入；`suspendInLoop`＝2c 判据）。未知形状一律 complete=false
/// （响亮，不跳函数）；OOM 向上传播。信任分层：体级切片手写守卫（fits），switch 内部
/// 复用上游实战迭代器（unwrapSwitch/CaseIterator，print＋Liveness 同款）；cond trailing
/// 经 Sema 发射证实为 Index 表（zirCondBr  append 的即 instructions.items []Index；
/// Air.zig 注的 Ref 系宽松措辞），直接按 Index 读；末尾扁平自审计（任一 z_yield 漏网即
/// incomplete，防 walker 盲区静默）。
///
/// z-pass 2b-2：嵌套切分发射（split-in-place；spec §2 §3，发射形见 step1 档）。
/// 输入＝survey 树（体归属＋挂起点，位置免疫式）；不重扫 AIR。只切直接包含体：
/// head 原位收尾 `store pc=R＋ret.yielded`，tail（含原臂尾 ret）搬家到顶层 R；R 尾原 ret
/// 保留即 merge（臂内自收尾——cond noreturn 双臂内联形所迫，无 M、无重分发、无 merge 块）。
/// 多 suspend 迭代切（R 含后点则其尾仍 store+ret）。
/// 不变量：切分是“把 dispatch 表加行＋体索引重排”，不改变任何值的 def/use 归属语义——
/// L1b 该 spill 的仍 spill（只是用段号变“挂起序号”，见 segOf）；故 2b-2 与 spill
/// 解耦：spill 逻辑一行不动，只换段号来源（pos/yields→survey 挂起序号）。
const CfgSurvey = struct {
    const Slot = enum { main, block_body, loop_body, then_body, else_body, try_body, case_body, switch_else, inline_body };
    const BodyInfo = struct { owner: ?Air.Inst.Index, slot: Slot, aux: u32, loop_depth: u32, len: u32 };
    const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };

    bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
    body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    yields: std.ArrayListUnmanaged(YieldSite) = .empty,
    complete: bool = true,
    /// 首个降级原因（粘滞；取证用常驻）。
    why: Why = .none,
    const Why = enum { none, nest, fits_block, fits_cond, fits_try, fits_tryptr, fits_inline, audit };

    fn deinit(s: *CfgSurvey, gpa: std.mem.Allocator) void {
        s.bodies.deinit(gpa);
        s.body_of.deinit(gpa);
        s.yields.deinit(gpa);
    }

    /// 降级（首因粘滞＋响亮）。
    fn mark(s: *CfgSurvey, w: Why) void {
        if (s.why == .none) s.why = w;
        s.complete = false;
    }

    /// 体级越界守卫（start+len 不出 total）。
    fn fits(total: usize, start: usize, len: u32) bool {
        const l: usize = len;
        return start <= total and l <= total - start;
    }

    /// 任一 suspend 落在 loop 体直体内（2c 结构门输入；臂内挂起——then/else/block——
    /// 由现有 splice 接管，loop 仅是其祖先，不构成直挂拒因；2b 只记录不决策）。
    fn suspendInLoopBody(s: *const CfgSurvey) bool {
        for (s.yields.items) |y| {
            if (s.bodies.items[y.body].slot == .loop_body) return true;
        }
        return false;
    }

    fn run(s: *CfgSurvey, sema: *Sema, func_index: InternPool.Index, main_body: []const Air.Inst.Index) Zcu.SemaError!void {
        const gpa = sema.gpa;
        try s.bodies.append(gpa, .{ .owner = null, .slot = .main, .aux = 0, .loop_depth = 0, .len = @intCast(main_body.len) });
        try s.walkBody(sema, 0, main_body, 0, 0);
        // 自审计：扁平全部 z_yield 必须已入表（漏网＝walker 盲区）。
        const tags = sema.air_instructions.items(.tag);
        for (tags, 0..) |tag, i| {
            if (tag != .z_yield) continue;
            const yi: Air.Inst.Index = @enumFromInt(i);
            var seen = false;
            for (s.yields.items) |y| {
                if (y.inst == yi) { seen = true; break; }
            }
            if (!seen) s.mark(.audit);
        }
        log.debug("cfg survey: func={} bodies={} yields={} in_loopbody={} complete={} why={s}", .{ func_index, s.bodies.items.len, s.yields.items.len, s.suspendInLoopBody(), s.complete, @tagName(s.why) });
        for (s.bodies.items, 0..) |b, i| {
            log.debug("cfg body{}: owner={} slot={s} loopdepth={} len={}", .{ i, if (b.owner) |o| @intFromEnum(o) else @as(u32, std.math.maxInt(u32)), @tagName(b.slot), b.loop_depth, b.len });
        }
        for (s.yields.items) |y| {
            log.debug("cfg yield %{}: body{} pos={}", .{ @intFromEnum(y.inst), y.body, y.pos });
        }
        // 臂内 tag 取证（2b-2b 发射输入：tail 有无 ret/内层 call 待定；常驻，零行为）。
        // 取体：body_of 反查每条顶层归属？不——survey 只记 owner/payload，臂体走 extra 重读
        // （survey 期零 append，借用稳定；只读 then/else 两臂，fits 已验）。
        for (s.yields.items) |y| {
            const b = s.bodies.items[y.body];
            const owner = b.owner orelse continue;
            if (tags[@intFromEnum(owner)] != .cond_br) continue;
            const datas = sema.air_instructions.items(.data);
            const cpay = datas[@intFromEnum(owner)].pl_op.payload;
            const tmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cx = tmp2.extraData(Air.CondBr, cpay);
            const arm: []const Air.Inst.Index = if (b.slot == .then_body)
                @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            log.debug("cfg arm yield=%{} slot={s} cut={} arm_len={}", .{ @intFromEnum(y.inst), @tagName(b.slot), y.pos, arm.len });
            for (arm, 0..) |ainst, k| {
                if (tags[@intFromEnum(ainst)] == .br) {
                    const bb = datas[@intFromEnum(ainst)].br.block_inst;
                    log.debug("cfg arm Tag[{}]=%{} br->block %{}", .{ k, @intFromEnum(ainst), @intFromEnum(bb) });
                } else {
                    log.debug("cfg arm Tag[{}]=%{} {s}", .{ k, @intFromEnum(ainst), @tagName(tags[@intFromEnum(ainst)]) });
                }
            }
        }
        // 容器取证（2b-2c 输入：cond 直接容器成员＋顶层 main 布局；仅有 suspend 时输出）。
        for (main_body, 0..) |minst, k| {
            log.debug("cfg main Tag[{}]=%{} {s}", .{ k, @intFromEnum(minst), @tagName(tags[@intFromEnum(minst)]) });
        }
        for (s.yields.items) |y| {
            const b = s.bodies.items[y.body];
            const owner = b.owner orelse continue;
            if (tags[@intFromEnum(owner)] != .cond_br) continue;
            const cbody = s.body_of.get(owner) orelse continue;
            const cb = s.bodies.items[cbody];
            log.debug("cfg container cond=%{} cbody{} slot={s} len={}", .{ @intFromEnum(owner), cbody, @tagName(cb.slot), cb.len });
            if (cbody == 0) continue; // main 已转储
            const cowner = cb.owner orelse continue;
            const cdatas = sema.air_instructions.items(.data);
            if (tags[@intFromEnum(cowner)] != .block) {
                log.debug("cfg container owner-kind {s} (non-block, 待查)", .{@tagName(tags[@intFromEnum(cowner)])});
                continue;
            }
            const cpay = cdatas[@intFromEnum(cowner)].ty_pl.payload;
            const tmp3: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const bx = tmp3.extraData(Air.Block, cpay);
            const members: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bx.end..][0..bx.data.body_len]);
            for (members, 0..) |minst, k| {
                log.debug("cfg container Tag[{}]=%{} {s}", .{ k, @intFromEnum(minst), @tagName(tags[@intFromEnum(minst)]) });
            }
        }
    }

    fn addBody(s: *CfgSurvey, sema: *Sema, owner: Air.Inst.Index, slot: Slot, aux: u32, loop_depth: u32, child: []const Air.Inst.Index, nest: u32) Zcu.SemaError!void {
        const gpa = sema.gpa;
        const id: u32 = @intCast(s.bodies.items.len);
        try s.bodies.append(gpa, .{ .owner = owner, .slot = slot, .aux = aux, .loop_depth = loop_depth, .len = @intCast(child.len) });
        try s.walkBody(sema, id, child, loop_depth, nest + 1);
    }

    fn walkBody(s: *CfgSurvey, sema: *Sema, body_id: u32, body: []const Air.Inst.Index, loop_depth: u32, nest: u32) Zcu.SemaError!void {
        if (nest > 64) { s.mark(.nest); return; }
        const gpa = sema.gpa;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const extra = sema.air_extra.items;
        const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        for (body, 0..) |inst, pos| {
            try s.body_of.put(gpa, inst, body_id);
            const tag = tags[@intFromEnum(inst)];
            if (tag == .z_yield) try s.yields.append(gpa, .{ .inst = inst, .body = body_id, .pos = @intCast(pos) });
            switch (tag) {
                .block, .loop => {
                    const pay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const bex = tmp_air.extraData(Air.Block, pay);
                    if (!fits(extra.len, bex.end, bex.data.body_len)) { s.mark(.fits_block); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[bex.end..][0..bex.data.body_len]);
                    const child_depth = if (tag == .loop) loop_depth + 1 else loop_depth;
                    const slot: Slot = if (tag == .loop) .loop_body else .block_body;
                    try s.addBody(sema, inst, slot, 0, child_depth, idxs, nest);
                },
                .cond_br => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const cex = tmp_air.extraData(Air.CondBr, pay);
                    const tl = cex.data.then_body_len;
                    const el = cex.data.else_body_len;
                    if (!fits(extra.len, cex.end, tl) or !fits(extra.len, @as(usize, cex.end) + tl, el)) { s.mark(.fits_cond); continue; }
                    // trailing 经发射证实为 Index 表（非 Ref），直接读。
                    const then_idxs: []const Air.Inst.Index = @ptrCast(extra[cex.end..][0..tl]);
                    const else_idxs: []const Air.Inst.Index = @ptrCast(extra[cex.end + tl ..][0..el]);
                    try s.addBody(sema, inst, .then_body, 0, loop_depth, then_idxs, nest);
                    try s.addBody(sema, inst, .else_body, 0, loop_depth, else_idxs, nest);
                },
                .@"try", .try_cold => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const tex = tmp_air.extraData(Air.Try, pay);
                    if (!fits(extra.len, tex.end, tex.data.body_len)) { s.mark(.fits_try); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[tex.end..][0..tex.data.body_len]);
                    try s.addBody(sema, inst, .try_body, 0, loop_depth, idxs, nest);
                },
                .try_ptr, .try_ptr_cold => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const tex = tmp_air.extraData(Air.TryPtr, pay);
                    if (!fits(extra.len, tex.end, tex.data.body_len)) { s.mark(.fits_tryptr); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[tex.end..][0..tex.data.body_len]);
                    try s.addBody(sema, inst, .try_body, 0, loop_depth, idxs, nest);
                },
                .switch_br, .loop_switch_br => {
                    const usw = tmp_air.unwrapSwitch(inst);
                    var it = usw.iterateCases();
                    while (it.next()) |c| {
                        try s.addBody(sema, inst, .case_body, c.idx, loop_depth, c.body, nest);
                    }
                    try s.addBody(sema, inst, .switch_else, 0, loop_depth, it.elseBody(), nest);
                },
                .dbg_inline_block => {
                    const pay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const dex = tmp_air.extraData(Air.DbgInlineBlock, pay);
                    if (!fits(extra.len, dex.end, dex.data.body_len)) { s.mark(.fits_inline); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[dex.end..][0..dex.data.body_len]);
                    try s.addBody(sema, inst, .inline_body, 0, loop_depth, idxs, nest);
                },
                else => {},
            }
        }
    }
};

/// L2c：plain fn 内顶层 z_resume/z_cancel 逐个展开（caller 侧 drive 共享；cancel 多
/// canceling 置位＋已置跳过分支，spec §5.5）。callee 侧 yield 值物化留后刀，
/// 故 z_yield 有跨块 uses 的 leaf 仍由 lowerLeaf 跳过——deny 复用）。
/// 链路：lhs 须为同体 spawn 的 try 成功值（跨函数传 task 留后刀）；actor 即 spawn 内层
/// callee（Task 头不存函数指针，同体反查零结构改动；跨函数方案待真需求再议）。
/// per-marker 独立；任一步骤不合即跳过该 marker（残留 → codegen TODO，基线行为）。
fn expandDrive(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    log.debug("expandDrive func={}", .{@intFromEnum(func_index)});
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        const tags = sema.air_instructions.items(.tag);
        // 块嵌套定位（main＋block/loop 体＋cond 双臂递归 DFS；首个未跳过 wins；
        // 归属＋位置由 decodeDriveChain 定位，此处只找 target）。
        const target = findUnskipped(sema, .drive, &skipped);
        const marker = target orelse return;
        const is_cancel = tags[@intFromEnum(marker)] == .z_cancel;
        const ok = if (is_cancel) try expandCancelOne(pt, sema, marker) else try expandResumeOne(pt, sema, marker);
        if (!ok) {
            try skipped.put(gpa, marker, {});
        } else if (is_cancel) {
            log.debug("cancel expanded", .{});
        } else {
            log.debug("resume expanded", .{});
        }
    }
}

/// resume/cancel 共享 drive 解码结果（全 owned/值拷贝；user_args_owned 调用方释放）。
const DriveDecode = struct {
    t_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    StateU: Type,
    tag_ty: Type,
    R: Type,
    sizeT: u64,
    callee_ref: Air.Inst.Ref,
    user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref),
    loc: MarkerLoc, // L2-driver 块嵌套：marker 归属（体/cond 臂）＋位置
};

/// drive 链解码（resume/cancel 共享；marker void＋Bin{t,arg}，t 须为同体 spawn try 值）。
/// 成功 true（out 有效）；形状不合 false（调用方跳过，marker 残留保基线）。
/// 约定：decode 期只读（append 可致重分配）；Ref 值拷贝 owned，用户实参拷 owned 数组（F12）。
fn decodeDriveChain(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index, out: *DriveDecode) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);

    // —— decode 期（只读，无 append） ——
    // marker：void；Bin{t, arg}（Sema 已 coerce arg 到 ResumeArg）。
    const m_pay = datas[@intFromEnum(marker)].ty_pl.payload;
    const t_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay]);
    const arg_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 1]);
    // t 须为同体 spawn 的 try 成功值（`const t = try @spawn(...)` 形状；其余留后刀）。
    // 不变量：drive 先行时 spawn 链恒完整（marker/zcall/inner 未动），try 核对恒可达；
    // z_resume/z_cancel 为 void（Sema 强制 t:*@Task()），恒不能作 t，无链式回溯需求。
    const t_idx = t_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(t_idx)] != .@"try") return false;
    const spawn_marker = datas[@intFromEnum(t_idx)].pl_op.operand.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(spawn_marker)] != .z_spawn) return false;
    // spawn 链子集解码（alloc/try 形状与 resume 无关，不碰）。
    const sm_ty = datas[@intFromEnum(spawn_marker)].ty_pl.ty.toType();
    if (sm_ty.zigTypeTag(zcu) != .error_union) return false;
    const Eu = sm_ty;
    const Task = Eu.errorUnionPayload(zcu).childType(zcu);
    const sm_pay = datas[@intFromEnum(spawn_marker)].ty_pl.payload;
    const zcall_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[sm_pay + 1]);
    const zcall_idx = zcall_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(zcall_idx)] != .@"z_call") return false;
    const zc_ty_pl = datas[@intFromEnum(zcall_idx)].ty_pl;
    const R = zc_ty_pl.ty.toType();
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[zc_ty_pl.payload + 1]);
    if (tags[@intFromEnum(inner_idx)] != .call) return false;
    const ic_pl_op = datas[@intFromEnum(inner_idx)].pl_op;
    const ic_pay = ic_pl_op.payload;
    const nargs: usize = @intCast(sema.air_extra.items[ic_pay]);
    if (nargs < z_hidden_param_count) return false;
    const ic_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[ic_pay + 1 ..][0..nargs]);
    const user_args = ic_args[0 .. nargs - z_hidden_param_count];
    var user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    try user_args_owned.appendSlice(gpa, user_args);
    const callee_ref = ic_pl_op.operand;
    const callee_val = (sema.resolveValue(callee_ref) catch return false) orelse return false;
    // callee 进 codegen（幂等；spawn 后跑亦再保一次。cycle 即跳过，F7 复用）。
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const fi = callee_val.toIntern();
        if (zcu.z_expand_active.contains(fi)) return false;
        zcu.z_expand_active.put(gpa, fi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(fi) catch return false;
        _ = zcu.z_expand_active.swapRemove(fi);
    }
    // Task 度量（state 联合 field 2；tag 序 running0/yielded1/resuming2/done3，与 ztask.zig 同）。
    try Task.resolveFields(pt);
    const sizeT = Task.abiSizeSema(pt) catch return false;
    const st = zcu.typeToStruct(Task) orelse return false;
    if (st.field_types.len <= 2) return false;
    const StateU = Type.fromInterned(st.field_types.get(ip)[2]);
    if (StateU.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = StateU.unionTagType(zcu) orelse return false;
    // marker 归属定位（main 顶层＋block/loop 嵌套；decode 期只读，位置值为准）。
    const loc = locateMarkerBody(sema, marker) orelse return false;
    out.* = .{
        .t_ref = t_ref,
        .arg_ref = arg_ref,
        .StateU = StateU,
        .tag_ty = tag_ty,
        .R = R,
        .sizeT = sizeT,
        .callee_ref = callee_ref,
        .user_args_owned = user_args_owned,
        .loc = loc,
    };
    return true;
}

/// drive 合成（resume/cancel 共享）：state 置 .resuming＋arg 入槽＋frame/result 推导＋
/// actor 重调＋yielded/done 原生 if。返回 exp（调用方负责 splice＋marker 处理）。
/// 全输入经 DriveDecode 值拷贝；user_args 切片只读（调用方 ArrayList 合成期不再 append）。
/// 形状性失败（理论不可达，decode 已验）返 null。
fn driveActorInner(pt: Zcu.PerThread, sema: *Sema, d: *const DriveDecode) Zcu.SemaError!?std.ArrayListUnmanaged(Air.Inst.Index) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const t_ref = d.t_ref;
    const arg_ref = d.arg_ref;
    const StateU = d.StateU;
    const tag_ty = d.tag_ty;
    const R = d.R;
    const sizeT = d.sizeT;
    const callee_ref = d.callee_ref;
    const user_args = d.user_args_owned.items;
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };

    // —— 合成期（append；读重取，写按索引） ——
    const usize_ty = Type.fromInterned(.usize_type);
    const u8_many_ref = Air.internedToRef((try pt.ptrType(.{ .child = .u8_type, .flags = .{ .size = .many } })).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(StateU)).toIntern());
    const r_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(R)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(try pt.optionalType(anyopaque_ptr_ty.toIntern()))).toIntern());
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT)).toIntern());
    const resuming_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_resuming)).toIntern());
    const yielded_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_yielded)).toIntern());
    const done_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_done)).toIntern());
    const canceled_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_canceled)).toIntern());
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return null;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const ar_yielded = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    // 零位宽 ResumeArg（void/struct{}）无 payload 可存，只置 tag（LLVM 无物可搬）。
    const arg_ty = tmp_air.typeOf(arg_ref, ip);
    const need_payload = (arg_ty.abiSizeSema(pt) catch return null) != 0;

    var lw = LowerWriter{ .sema = sema };
    var exp: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    // drive 门卫（spec §4/§6.1 配对不变量，fail-fast）：resume 只许 .yielded 态；
    // cancel 只许 .yielded 态（已置位跳过分支在外层，见 expandCancelOne）。
    // 其余（.running/.resuming/.done/.canceled）→ safety panic（.reached_unreachable）。
    // 合成 safetyPanic call 而非裸 .unreach：裸 .unreach 在 LLVM 层只是
    // `unreachable` 指令（llvm.zig airUnreach），无 panic 调用——LLVM 见
    // `call panic; unreachable` 才保留 panic 路径，纯 unreach 块可被当作
    // 不可达剪枝（门卫探针 PASS 反证：终态重 drive 落入纯 unreach 块被静默跳过）。
    // Sema.zirUnreachable 同款：wantSafety 时 safetyPanic(.reached_unreachable）。
    // 官方语义：Debug/ReleaseSafe → panic；ReleaseFast/ReleaseSmall → 裸
    // .unreach（零成本，UB）。pass 层无 Block（无 want_safety 覆盖），按函数级
    // optimizeMode 判定（@setRuntimeSafety 细粒度覆盖暂不支持，见 Sema.wantSafety）。
    // t 是 *Task：state_p 经 field 2 直取（drive 侧 Task 型已知，无需边表）。
    log.debug("drive guard synth (t=*Task, field 2)", .{});
    // 官方语义门控：仅 safety 模式合成 panic call（Sema.analyzeUnreachable 同款条件）。
    const want_safety = switch (zcu.optimizeMode()) {
        .Debug, .ReleaseSafe => true,
        .ReleaseFast, .ReleaseSmall => false,
    };
    const g_state_p = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_state }),
    } } });
    try exp.append(gpa, g_state_p);
    const g_state_v = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(StateU.toIntern()), .operand = g_state_p.toRef(),
    } } });
    try exp.append(gpa, g_state_v);
    const g_tag = try lw.appendInstIndex(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(tag_ty.toIntern()), .operand = g_state_v.toRef(),
    } } });
    try exp.append(gpa, g_tag);
    const g_cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = g_tag.toRef(), .rhs = yielded_c,
    } } });
    try exp.append(gpa, g_cmp);
    const g_ob = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    // 坏臂：safety panic call（reached_unreachable）＋unreach 封尾——
    // Sema.zirUnreachable 同款（wantSafety 时 safetyPanic；llvm.zig airUnreach
    // 证实裸 .unreach 只是 `unreachable` 指令，无 panic 调用，LLVM 可剪枝）。
    // panic_fn 取 builtin（ensureMemoizedStateUpToDate 由 pass 层直调，
    // 等价 Sema.getPanicIdFunc 内半；declareDependency 非增量下 no-op 故略）；
    // .call 手工合成（0 实参，actor 重调同款 appendInstIndex 直写，无需 Block）。
    const g_panic: ?Air.Inst.Index = blk: {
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
        const call_pay = try sema.addExtra(Air.Call{ .args_len = 0 });
        break :blk try lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
            .operand = Air.internedToRef(panic_fn_idx), .payload = call_pay,
        } } });
    };
    const g_bad = try lw.appendInstIndex(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    const g_join = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = g_ob, .operand = .void_value,
    } } });
    const g_cond = if (g_panic) |pc| try lw.appendCondBr(g_cmp.toRef(), &.{g_join}, &.{ pc, g_bad }) else try lw.appendCondBr(g_cmp.toRef(), &.{g_join}, &.{g_bad});
    {
        const g_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{g_cond}));
        sema.air_instructions.items(.data)[@intFromEnum(g_ob)].ty_pl.payload = g_pay;
    }
    try exp.append(gpa, g_ob);
    // state 置 .resuming（瞬态；重调返回后按 ActorRet 改写 yielded/done）。
    const state_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_state }),
    } } });
    try exp.append(gpa, state_p_idx);
    const resum_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = resuming_c,
    } } });
    try exp.append(gpa, resum_st_idx);
    if (need_payload) {
        const pp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            .operand = state_p_idx.toRef(),
        } } });
        const st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pp_idx.toRef(), .rhs = arg_ref,
        } } });
        try exp.appendSlice(gpa, &.{ pp_idx, st_idx });
    }
    // frame 推导（task 基址＋sizeT；frame_ty 无关，Task 尺寸自足）。
    const task_u8_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = u8_many_ref, .operand = t_ref,
    } } });
    try exp.append(gpa, task_u8_idx);
    const frame_u8_idx = try lw.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = u8_many_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_u8_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try exp.append(gpa, frame_u8_idx);
    const frame_any_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = anyopaque_ptr_ref, .operand = frame_u8_idx.toRef(),
    } } });
    try exp.append(gpa, frame_any_idx);
    // result 槽（与 spawn 同形：void 传 typed null；非 void 取 state.done payload）。
    const res_ref: Air.Inst.Ref = if (R.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const rp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = r_ptr_ref, .operand = state_p_idx.toRef(),
        } } });
        try exp.append(gpa, rp_idx);
        const cast_any = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = rp_idx.toRef(),
        } } });
        try exp.append(gpa, cast_any);
        const wrap_opt = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            .operand = cast_any.toRef(),
        } } });
        try exp.append(gpa, wrap_opt);
        break :blk wrap_opt.toRef();
    };
    // actor 重调（新 .call：callee＋原用户实参＋隐藏三件套；形参与 inner 同源，类型天然对齐）。
    const n_new: usize = user_args.len + 3;
    const call_pay = try sema.addExtra(Air.Call{ .args_len = @intCast(n_new) });
    try sema.air_extra.ensureUnusedCapacity(gpa, n_new);
    for (user_args) |a| sema.air_extra.appendAssumeCapacity(@intFromEnum(a));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(t_ref));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(frame_any_idx.toRef()));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(res_ref));
    const rcall_idx = try lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee_ref, .payload = call_pay,
    } } });
    try exp.append(gpa, rcall_idx);
    // 状态分支（Sema 原生 if 同形：outer＋双臂 br，EXP-B spawn0 %32 案纪律）。
    const is_y_idx = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = rcall_idx.toRef(), .rhs = ar_yielded,
    } } });
    try exp.append(gpa, is_y_idx);
    const ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    try exp.append(gpa, ob_idx);
    const y_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = yielded_c,
    } } });
    const y_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    // done 终局翻译（spec §5.5；用户语义 2026-09-05：@cancel = 置位＋@resume，
    // state 切换全在 @resume 内——actor 返 .done 时查 task.canceling：
    // true = 被取消请求驱动（回卷或协作终局）→ .canceled；false = 自然完成 → .done）。
    // canceling 位 = Task field 1（bool；meta0/state2，ztask.zig 同序，expandCancelOne 同款）。
    const bool_ty = Type.fromInterned(.bool_type);
    const cancel_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_canceling }),
    } } });
    const is_c_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(bool_ty.toIntern()), .operand = cancel_p_idx.toRef(),
    } } });
    const d_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = canceled_c,
    } } });
    const d2_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = done_c,
    } } });
    // 嵌套原生 if：actor done → (canceling ? canceled : done)。then/else 均 br join。
    const d_ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const d_then_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = d_ob_idx, .operand = .void_value,
    } } });
    const d_else_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = d_ob_idx, .operand = .void_value,
    } } });
    const d_cond_idx = try lw.appendCondBr(is_c_idx.toRef(), &.{ d_st_idx, d_then_br_idx }, &.{ d2_st_idx, d_else_br_idx });
    {
        const d_ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{d_cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(d_ob_idx)].ty_pl.payload = d_ob_pay;
    }
    const d_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    const cond_idx = try lw.appendCondBr(is_y_idx.toRef(), &.{ y_st_idx, y_br_idx }, &.{ cancel_p_idx, is_c_idx, d_ob_idx, d_br_idx });
    {
        const ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob_idx)].ty_pl.payload = ob_pay;
    }
    // drive 合成产物移交调用方（exp 所有权转移，不得 deinit）。
    return exp;
}

/// 主 body 定点 splice（pos 处插入 items；合成期 extra 重分配后主 body 必重取，F12）。
fn spliceAtMain(sema: *Sema, pos: usize, items: []const Air.Inst.Index) Zcu.SemaError!void {
    try spliceAtOwner(sema, null, pos, items);
}

/// owner 体定位结果（owner null＝main；arm＝体归属：整段体或 cond 某臂）。
const Arm = enum { body, then_b, else_b };
const MarkerLoc = struct { owner: ?Air.Inst.Index, arm: Arm, pos: usize };

const WantMark = enum { drive, spawn };
fn wantMarkTag(w: WantMark, tg: Air.Inst.Tag) bool {
    return switch (w) {
        .drive => tg == .z_resume or tg == .z_cancel,
        .spawn => tg == .z_spawn,
    };
}

/// 首个未跳过 marker 递归 DFS（main＋block/loop 体＋cond 双臂；switch 臂载荷多分支
/// 暂不进（残留保基线）；depth 限 8 超限保守停。只读，无 append，借用安全。
fn findUnskipped(sema: *Sema, w: WantMark, skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void)) ?Air.Inst.Index {
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const cur: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    return findUnskippedRec(sema, cur, w, skipped, 0);
}

fn findUnskippedRec(sema: *Sema, body: []const Air.Inst.Index, w: WantMark, skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void), depth: usize) ?Air.Inst.Index {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (wantMarkTag(w, tg) and !skipped.contains(inst)) return inst;
        if (tg == .block or tg == .loop) {
            const bex = tmp.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
            const sub: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
            if (findUnskippedRec(sema, sub, w, skipped, depth + 1)) |f| return f;
        } else if (tg == .cond_br) {
            const cex = tmp.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
            if (findUnskippedRec(sema, then_b, w, skipped, depth + 1)) |f| return f;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            if (findUnskippedRec(sema, else_b, w, skipped, depth + 1)) |f| return f;
        }
    }
    return null;
}

fn locateMarkerBody(sema: *Sema, target: Air.Inst.Index) ?MarkerLoc {
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const cur: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    for (cur, 0..) |inst, k| {
        if (inst == target) return .{ .owner = null, .arm = .body, .pos = k };
    }
    return locateMarkerRec(sema, cur, target, 0);
}

fn locateMarkerRec(sema: *Sema, body: []const Air.Inst.Index, target: Air.Inst.Index, depth: usize) ?MarkerLoc {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (tg != .block and tg != .loop and tg != .cond_br) continue;
        if (tg == .cond_br) {
            const cex = tmp.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
            for (then_b, 0..) |si, k| {
                if (si == target) return .{ .owner = inst, .arm = .then_b, .pos = k };
            }
            if (locateMarkerRec(sema, then_b, target, depth + 1)) |f| return f;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            for (else_b, 0..) |si, k| {
                if (si == target) return .{ .owner = inst, .arm = .else_b, .pos = k };
            }
            if (locateMarkerRec(sema, else_b, target, depth + 1)) |f| return f;
            continue;
        }
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
        const sub: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        for (sub, 0..) |si, k| {
            if (si == target) return .{ .owner = inst, .arm = .body, .pos = k };
        }
        if (locateMarkerRec(sema, sub, target, depth + 1)) |f| return f;
    }
    return null;
}

/// cond 臂读写（对称：读臂切片／写回整 cond 载荷；hints 保留）。
fn condArmOf(sema: *Sema, owner: Air.Inst.Index, arm: Arm) []const Air.Inst.Index {
    const pay = sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cex = tmp.extraData(Air.CondBr, pay);
    if (arm == .then_b) return @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
    return @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
}

/// owner 体重取（合成后调用；借用即时有效，禁跨 append）。
fn ownerBodyOf(sema: *Sema, loc: MarkerLoc) []const Air.Inst.Index {
    if (loc.arm != .body) return condArmOf(sema, loc.owner.?, loc.arm);
    const owner = loc.owner;
    if (owner == null) {
        const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
        const main_len: u32 = sema.air_extra.items[main_idx];
        return @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    }
    const pay = sema.air_instructions.items(.data)[@intFromEnum(owner.?)].ty_pl.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, pay);
    return @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
}

/// owner 体回写（新载荷重指，旧体孤儿；cond 臂重建整载荷，体序 then→else 不变）。
fn writeBodyAt(sema: *Sema, loc: MarkerLoc, new_body: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var lw = LowerWriter{ .sema = sema };
    if (loc.arm == .body) {
        if (loc.owner == null) {
            try lw.setMainBody(new_body);
            return;
        }
        const pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_body.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_body));
        sema.air_instructions.items(.data)[@intFromEnum(loc.owner.?)].ty_pl.payload = pay;
        return;
    }
    const owner = loc.owner.?;
    const cpay = sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cex = tmp.extraData(Air.CondBr, cpay);
    const other: []const Air.Inst.Index = if (loc.arm == .then_b)
        @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len])
    else
        @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
    const new_then = if (loc.arm == .then_b) new_body else other;
    const new_else = if (loc.arm == .then_b) other else new_body;
    // 重建前快照 hints（addExtra 重分配不影响值拷贝）。
    const hints = cex.data.branch_hints;
    const npay = try sema.addExtra(Air.CondBr{
        .then_body_len = @intCast(new_then.len),
        .else_body_len = @intCast(new_else.len),
        .branch_hints = hints,
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, new_then.len + new_else.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_else));
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload = npay;
}

/// owner 体 splice（pos 处插入 items；经 readBody/writeBody，main/块/cond 臂统一）。
fn spliceAtLoc(sema: *Sema, loc: MarkerLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    const obody = ownerBodyOf(sema, loc);
    for (obody, 0..) |inst, k| {
        try new_body.append(gpa, inst);
        if (k == loc.pos) try new_body.appendSlice(gpa, items);
    }
    try writeBodyAt(sema, loc, new_body.items);
}

fn spliceAtOwner(sema: *Sema, owner: ?Air.Inst.Index, pos: usize, items: []const Air.Inst.Index) Zcu.SemaError!void {
    try spliceAtLoc(sema, .{ .owner = owner, .arm = .body, .pos = pos }, items);
}

/// marker 残留清理（void 未用→dbg 空操作）。
fn clobberMarker(sema: *Sema, marker: Air.Inst.Index) void {
    const tags3 = sema.air_instructions.items(.tag);
    const datas3 = sema.air_instructions.items(.data);
    tags3[@intFromEnum(marker)] = .dbg_empty_stmt;
    datas3[@intFromEnum(marker)] = .{ .no_op = {} };
}

/// 单个 z_resume 展开。成功 true；形状不合 false（调用方跳过，marker 残留保基线）。
fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var d: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &d)) {
        log.debug("resume decode-fail marker=%{}", .{@intFromEnum(marker)});
        return false;
    }
    defer d.user_args_owned.deinit(gpa);
    var exp = (try driveActorInner(pt, sema, &d)) orelse {
        log.debug("resume inner-fail marker=%{} t=%{}", .{ @intFromEnum(marker), @intFromEnum(d.t_ref) });
        return false;
    };
    defer exp.deinit(gpa);
    try spliceAtLoc(sema, d.loc, exp.items);
    clobberMarker(sema, marker);
    return true;
}

/// 单个 z_cancel 展开（spec §5.5：canceling 置位＋resume 薄封装；已置位则跳过驱动）。
/// 成功 true；形状不合 false（调用方跳过，marker 残留保基线）。
/// 外层原生 if（is_cancel?跳过:置位＋drive）；drive 全在 else 臂内，主 splice 只进
/// [cancel_ptr, is_c, outer]（单归属，L2c-yield 案纪律）。.canceled 终局翻译留待
/// compositor/root 边界（actor 只返 yielded/done）。
fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var d: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &d)) return false;
    defer d.user_args_owned.deinit(gpa);
    // canceling 位（Task field 1: bool；meta0/state2，ztask.zig 同序）。
    const bool_ty = Type.fromInterned(.bool_type);
    var lw = LowerWriter{ .sema = sema };
    const cancel_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = d.t_ref, .field_index = z_task_field_canceling }),
    } } });
    const is_c_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(bool_ty.toIntern()), .operand = cancel_ptr_idx.toRef(),
    } } });
    const store_true_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = cancel_ptr_idx.toRef(), .rhs = .bool_true,
    } } });
    var exp = (try driveActorInner(pt, sema, &d)) orelse return false;
    defer exp.deinit(gpa);
    const ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const then_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    const else_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.append(gpa, store_true_idx);
    try else_arm.appendSlice(gpa, exp.items);
    try else_arm.append(gpa, else_br_idx);
    const cond_idx = try lw.appendCondBr(is_c_idx.toRef(), &.{then_br_idx}, else_arm.items);
    {
        const ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob_idx)].ty_pl.payload = ob_pay;
    }
    var top: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer top.deinit(gpa);
    try top.appendSlice(gpa, &.{ cancel_ptr_idx, is_c_idx, ob_idx });
    try spliceAtLoc(sema, d.loc, top.items);
    clobberMarker(sema, marker);
    return true;
}

/// L2a：plain fn 内顶层 z_spawn 逐个展开（alloc 判定＋头初始化＋首调＋状态分支）。
/// per-marker 独立；任一步骤不合即跳过该 marker（残留 → codegen TODO，基线行为）。
fn expandSpawn(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    _ = func_index;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        // 块嵌套定位（递归 DFS；首个未跳过 z_spawn wins）。
        const target = findUnskipped(sema, .spawn, &skipped);
        const marker = target orelse return;
        if (!try expandSpawnOne(pt, sema, marker)) {
            try skipped.put(gpa, marker, {});
        } else {
            log.debug("spawn expanded", .{});
        }
    }
}

/// 单个 z_spawn 展开。成功 true；形状不合 false（调用方跳过，marker 残留保基线）。
/// 约定：decode 期（读）与合成期（append）严格分离——append 可致数组重分配，
/// decode 持有的 items 切片此后失效；合成期读一律重取，写一律按索引。
fn expandSpawnOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };

    // —— decode 期（只读，无 append） ——
    // marker：Eu = !*@Task()；ZSpawn{allocator, zcall, alloc}。
    const m_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType();
    if (m_ty.zigTypeTag(zcu) != .error_union) return false;
    const Eu = m_ty;
    const Task = Eu.errorUnionPayload(zcu).childType(zcu);
    const m_pay = datas[@intFromEnum(marker)].ty_pl.payload;
    const zcall_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 1]);
    const alloc_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 2]);
    // zcall：R＋inner .call ref（trailing）。
    const zcall_idx = zcall_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(zcall_idx)] != .@"z_call") return false;
    const zc_ty_pl = datas[@intFromEnum(zcall_idx)].ty_pl;
    const R = zc_ty_pl.ty.toType();
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[zc_ty_pl.payload + 1]);
    // inner .call：callee＋用户实参（尾 3 隐藏待回填）。
    if (tags[@intFromEnum(inner_idx)] != .call) return false;
    const ic_pl_op = datas[@intFromEnum(inner_idx)].pl_op;
    const ic_pay = ic_pl_op.payload;
    const nargs: usize = @intCast(sema.air_extra.items[ic_pay]);
    if (nargs < z_hidden_param_count) return false;
    const ic_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[ic_pay + 1 ..][0..nargs]);
    // Call extra 不含 callee（callee 在 pl_op.operand）：[用户实参.., 隐藏×3]。
    // user 实参拷进 owned 数组：合成期 addExtra 可致 extra 重分配， borrowed 切片悬空
    // （v6 案：splice 读释放内存写垃圾 body）。Ref 是值类型，拷贝防重分配。
    const user_args = ic_args[0 .. nargs - z_hidden_param_count];
    var user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    defer user_args_owned.deinit(gpa);
    try user_args_owned.appendSlice(gpa, user_args);
    const callee_val = (sema.resolveValue(ic_pl_op.operand) catch return false) orelse return false;
    // frame 查表（key 顺序：func 实例→owner_nav 模板，与 z_fn_user_ret_types 同）。
    // miss 则走正常路径同步分析 callee（队列异步，caller hook 注定先跑；generic 嵌套有先例）。
    // 必须用 ensureFuncBodyUpToDate 而非 analyzeFnBodyInner：后者只做 Sema 并置
    // is_analyzed，却跳过 analyzeFuncBody 尾的 queueJob(.codegen_func)，导致 callee
    // 永不进 codegen（declare internal 无定义，libLLVM parse abort；spawn0 案）。
    // ensure 则跑完整管线（leaf hook 登记 frame＋排 codegen），已分析时幂等返回。
    // cycle-guard：递归 z_call 重入即跳过（无穷帧本就不合法，外层 L2b 再硬拒）。
    const frame_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const fi = callee_val.toIntern();
        if (zcu.frame_ty_of.get(fi)) |ft| break :blk Type.fromInterned(ft);
        const on = ip.indexToKey(fi).func.owner_nav;
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        if (zcu.z_expand_active.contains(fi)) return false;
        zcu.z_expand_active.put(gpa, fi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(fi) catch return false;
        _ = zcu.z_expand_active.swapRemove(fi);
        if (zcu.frame_ty_of.get(fi)) |ft| break :blk Type.fromInterned(ft);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        return false;
    };
    // Task 度量＋state 联合（resolveFields 失败即 propagate，任务头坏=系统性错误响亮报）。
    try Task.resolveFields(pt);
    const sizeT = Task.abiSizeSema(pt) catch return false;
    const sizeF = frame_ty.abiSizeSema(pt) catch return false;
    const st = zcu.typeToStruct(Task) orelse return false;
    if (st.field_types.len <= 2) return false;
    const StateU = Type.fromInterned(st.field_types.get(ip)[2]);
    if (StateU.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = StateU.unionTagType(zcu) orelse return false;
    // 用户实参类型（合成期 append 前一次取全）。
    var arg_tys: std.ArrayListUnmanaged(Type) = .empty;
    defer arg_tys.deinit(gpa);
    for (user_args_owned.items) |a| try arg_tys.append(gpa, tmp_air.typeOf(a, ip));
    // alloc 形状：Sema 原生 try（操作数为 helper .call，恰 2 实参；成功值即 []u8）。
    // A方案：错误路径 Sema 拥有（unwrap→analyzeRet），pass 只消费成功值。
    const alloc_idx = alloc_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(alloc_idx)] != .@"try") return false;
    const sa_call_ref = datas[@intFromEnum(alloc_idx)].pl_op.operand;
    const sa_call_idx = sa_call_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(sa_call_idx)] != .call) return false;
    const a_pay = datas[@intFromEnum(sa_call_idx)].pl_op.payload;
    if (sema.air_extra.items[a_pay] != 2) return false;
    // try 成功值不得为错误并集（helper 签名固定 EU![]u8，成功值恒 []u8）。
    if (tmp_air.typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return false;
    // 定位（全须同体命中且 alloc < inner < zcall < marker；块嵌套 owner 一致）。
    const loc_a = locateMarkerBody(sema, alloc_idx) orelse return false;
    const loc_i = locateMarkerBody(sema, inner_idx) orelse return false;
    const loc_z = locateMarkerBody(sema, zcall_idx) orelse return false;
    const loc_m = locateMarkerBody(sema, marker) orelse return false;
    if (loc_a.owner != loc_i.owner or loc_i.owner != loc_z.owner or loc_z.owner != loc_m.owner) return false;
    if (loc_a.arm != loc_i.arm or loc_i.arm != loc_z.arm or loc_z.arm != loc_m.arm) return false;
    const bloc = loc_m;
    const pa = loc_a.pos;
    const pi = loc_i.pos;
    const pz = loc_z.pos;
    const pm = loc_m.pos;
    if (!(pa < pi and pi < pz and pz < pm)) return false;

    // —— 合成期（append；读重取，写按索引） ——
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ty = Type.fromInterned(.u32_type);
    const u8_ty = Type.fromInterned(.u8_type);
    const bool_ty = Type.fromInterned(.bool_type);
    const void_ty = Type.fromInterned(.void_type);
    const void_ref = Air.internedToRef(void_ty.toIntern());
    const Eu_ref = Air.internedToRef(Eu.toIntern());
    const task_ptr_ref = Air.internedToRef(Eu.errorUnionPayload(zcu).toIntern());
    const u8_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u8_ty)).toIntern());
    // 字节运算载体必须 [*]u8（.many）：ptr_add 在 *u8（.one）上按“指向数组”发双索引
    // GEP（非法），在 .many 上发单索引。slice_elem_ptr 结果仍是 *u8（上游形状）。
    const u8_many_ref = Air.internedToRef((try pt.ptrType(.{ .child = .u8_type, .flags = .{ .size = .many } })).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const bool_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(StateU)).toIntern());
    const r_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(R)).toIntern());
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    // void-R result 槽的 typed null：无类型 .null_value 不可直接进 call 实参
    // （LLVM lowerValue .null 即炸；正常路径 Sema 在调用点 coerce 成 typed null）。
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(try pt.optionalType(anyopaque_ptr_ty.toIntern()))).toIntern());
    const total_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT + sizeF)).toIntern());
    // frame 起始偏移 = sizeT（任务头之后；总量 sizeT+sizeF 只用于分配）。
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT)).toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const running_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_running)).toIntern());
    const yielded_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_yielded)).toIntern());
    const done_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_done)).toIntern());
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const ar_yielded = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());

    var lw = LowerWriter{ .sema = sema };
    var exp_a: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer exp_a.deinit(gpa);
    var exp_b: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer exp_b.deinit(gpa);
    // EXP-A：片头初始化＋frame 落位＋params＋result 槽（alloc 已是 Sema try 成功值
    // []u8，无解包；OOM 错误路径 Sema 原生 try 拥有，A方案）。
    const base_idx = try lw.appendInstIndex(.{ .tag = .slice_elem_ptr, .data = .{ .ty_pl = .{
        .ty = u8_ptr_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = alloc_ref, .rhs = .zero_usize }),
    } } });
    try exp_a.append(gpa, base_idx);
    const task_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = task_ptr_ref, .operand = base_idx.toRef(),
    } } });
    try exp_a.append(gpa, task_idx);
    const cancel_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = bool_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = task_idx.toRef(), .field_index = z_task_field_canceling }),
    } } });
    const cancel_st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = cancel_p_idx.toRef(), .rhs = .bool_false,
    } } });
    try exp_a.appendSlice(gpa, &.{ cancel_p_idx, cancel_st_idx });
    const state_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = task_idx.toRef(), .field_index = z_task_field_state }),
    } } });
    const running_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = running_c,
    } } });
    try exp_a.appendSlice(gpa, &.{ state_p_idx, running_st_idx });
    // meta 默认：分配器内存未初始化即默认，跳过 store。
    const task_u8_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = u8_many_ref, .operand = task_idx.toRef(),
    } } });
    try exp_a.append(gpa, task_u8_idx);
    const frame_u8_idx = try lw.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = u8_many_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_u8_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try exp_a.append(gpa, frame_u8_idx);
    const frame_any_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = anyopaque_ptr_ref, .operand = frame_u8_idx.toRef(),
    } } });
    try exp_a.append(gpa, frame_any_idx);
    const frame_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_any_idx.toRef(),
    } } });
    try exp_a.append(gpa, frame_idx);
    const pc_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = frame_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const pc_st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pc_p_idx.toRef(), .rhs = zero_u32,
    } } });
    try exp_a.appendSlice(gpa, &.{ pc_p_idx, pc_st_idx });
    for (user_args_owned.items, 0..) |a, ui| {
        const T = arg_tys.items[ui];
        const fp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = frame_idx.toRef(), .field_index = @intCast(1 + ui) }),
        } } });
        const st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = fp_idx.toRef(), .rhs = a,
        } } });
        try exp_a.appendSlice(gpa, &.{ fp_idx, st_idx });
    }
    // result 槽：void R 传 typed null（callee 忽略）；非 void（L2b 就绪）取 state.done payload。
    // 实参类型必须与 callee 形参（?*anyopaque）一致：*R → bitcast *anyopaque → wrap_optional。
    const res_ref: Air.Inst.Ref = if (R.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const rp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = r_ptr_ref, .operand = state_p_idx.toRef(),
        } } });
        try exp_a.append(gpa, rp_idx);
        const cast_any = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = rp_idx.toRef(),
        } } });
        try exp_a.append(gpa, cast_any);
        const wrap_opt = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            .operand = cast_any.toRef(),
        } } });
        try exp_a.append(gpa, wrap_opt);
        break :blk wrap_opt.toRef();
    };
    // 隐藏槽回填（按索引写；extra 重分配不影响索引）。
    {
        const ex = sema.air_extra.items;
        ex[a_pay + 2] = @intFromEnum(total_ref);
    }
    {
        const datas2 = sema.air_instructions.items(.data);
        const ex = sema.air_extra.items;
        const ic_pay2 = datas2[@intFromEnum(inner_idx)].pl_op.payload;
        const n2: usize = @intCast(ex[ic_pay2]);
        ex[ic_pay2 + n2 - 2] = @intFromEnum(task_idx.toRef());
        ex[ic_pay2 + n2 - 1] = @intFromEnum(frame_any_idx.toRef());
        ex[ic_pay2 + n2] = @intFromEnum(res_ref);
    }
    // EXP-B：首调状态分支（inner 之后插入；ar 值就地读）。
    // Sema 原生 if 同形：outer block＋双臂 br。臂恒以 br 结尾（结构要求：
    // block 臂须终结器收敛，br 携块结果；spawn0 %32 案为反例）。
    const ar_ref: Air.Inst.Ref = inner_idx.toRef();
    const is_y_idx = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = ar_ref, .rhs = ar_yielded,
    } } });
    try exp_b.append(gpa, is_y_idx);
    const ob2_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ref, .payload = 0,
    } } });
    try exp_b.append(gpa, ob2_idx);
    const y_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = yielded_c,
    } } });
    const y_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob2_idx, .operand = .void_value,
    } } });
    const d_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = done_c,
    } } });
    const d_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob2_idx, .operand = .void_value,
    } } });
    const cond2_idx = try lw.appendCondBr(is_y_idx.toRef(), &.{ y_st_idx, y_br_idx }, &.{ d_st_idx, d_br_idx });
    // cond2 只活在 ob2 体内（extra 独占；进 main body 即被走两遍，见 §6.8）。
    {
        const ob2_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond2_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob2_idx)].ty_pl.payload = ob2_pay;
    }
    // splice＋marker 原位消除（zcall 未用→dbg 空操作；zspawn→wrap payload 即任务值）。
    // cur_body 必须重取：合成期 addExtra 可致 extra 重分配，decode 期借的切片悬空
    // （v6 案：读释放内存写垃圾 body）。pa/pi 是位置值，不受重分配影响。
    // L2-driver 块嵌套：归属体内双点插入（main/块体/cond 臂统一经 writeBodyAt）。
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    const obody = ownerBodyOf(sema, bloc);
    for (obody, 0..) |inst, k| {
        try new_body.append(gpa, inst);
        if (k == pa) try new_body.appendSlice(gpa, exp_a.items);
        if (k == pi) try new_body.appendSlice(gpa, exp_b.items);
    }
    try writeBodyAt(sema, bloc, new_body.items);
    {
        const tags3 = sema.air_instructions.items(.tag);
        const datas3 = sema.air_instructions.items(.data);
        tags3[@intFromEnum(zcall_idx)] = .dbg_empty_stmt;
        datas3[@intFromEnum(zcall_idx)] = .{ .no_op = {} };
        tags3[@intFromEnum(marker)] = .wrap_errunion_payload;
        datas3[@intFromEnum(marker)] = .{ .ty_op = .{ .ty = Eu_ref, .operand = task_idx.toRef() } };
    }
    return true;
}

/// AIR 追加写器（hook 点无 Block 上下文，直接操作 sema 数组）。
const LowerWriter = struct {
    sema: *Sema,

    fn append(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Ref {
        return (try lw.appendInstIndex(inst)).toRef();
    }

    fn appendInstIndex(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
        const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
        sema.air_instructions.appendAssumeCapacity(inst);
        return idx;
    }

    fn lastRef(lw: *LowerWriter) Zcu.SemaError!Air.Inst.Ref {
        const sema = lw.sema;
        if (sema.air_instructions.len == 0) return error.OutOfMemory;
        return @as(Air.Inst.Index, @enumFromInt(sema.air_instructions.len - 1)).toRef();
    }

    fn appendTyPl(lw: *LowerWriter, extra: anytype, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Ref {
        const payload = try lw.sema.addExtra(extra);
        return lw.append(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    // z-pass plant-label：z_label 纯标定（void 结果；id 经 ZLabel 载荷）。
    fn appendZLabel(lw: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZLabel{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_label, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    fn appendZLabelAddr(lw: *LowerWriter, id: u32, usize_ref: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZLabelAddr{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_labeladdr, .data = .{ .ty_pl = .{
            .ty = usize_ref, .payload = payload,
        } } });
    }

    // z-pass P4：z_br 合成（静态直跳；void 结果；id 经 ZBr 载荷）。
    fn appendZBr(lw: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZBr{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_br, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    // z-pass P4：z_condbr 合成（静态条件直跳；operand＝cond；目标经 ZCondBr 载荷）。
    fn appendZCondBr(lw: *LowerWriter, cond: Air.Inst.Ref, t_id: u32, f_id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZCondBr{ .t_id = t_id, .f_id = f_id });
        return lw.appendInstIndex(.{ .tag = .z_condbr, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    // z-pass P4：仅 entry 动态派发用此条（target＝base+pc 运行时算出，目标表＝全部动态 pc）。
    // 铁律：一切静态已知目标走 z_br／z_condbr，禁在此处传单例 ids（P5 关账）。
    fn appendZIndirectBr(lw: *LowerWriter, target: Air.Inst.Ref, ids: []const u32) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.ZIndirectBr{ .ids_len = @intCast(ids.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, ids.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(ids));
        return lw.appendInstIndex(.{ .tag = .z_indirectbr, .data = .{ .pl_op = .{
            .operand = target, .payload = payload,
        } } });
    }

    /// cond_br 合成（分支体须 extra 独占；重入臂恒以 br 结尾收敛，结构要求）。
    fn appendCondBr(lw: *LowerWriter, cond: Air.Inst.Ref, then_body: []const Air.Inst.Index, else_body: []const Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_body.len),
            .else_body_len = @intCast(else_body.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, then_body.len + else_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_body));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
        return lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    fn appendBlock(lw: *LowerWriter, body: []const Air.Inst.Index, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        return lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    fn setMainBody(lw: *LowerWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)] = payload;
    }
};
