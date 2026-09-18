const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// An extra-wide frame with 80+ live values across 3 suspends (stress-big-frame has only ~15 live values)
// 80 u32 locals across 3 @yields (the worst path for Air spilling plus frame-slot reload); each
// segment adds 1 and then verifies.
z_fn worker() u32 {
    var v0: u32 = 0; var v1: u32 = 1; const v2: u32 = 2; const v3: u32 = 3; const v4: u32 = 4;
    const v5: u32 = 5; const v6: u32 = 6; const v7: u32 = 7; const v8: u32 = 8; const v9: u32 = 9;
    var v10: u32 = 10; var v11: u32 = 11; const v12: u32 = 12; const v13: u32 = 13; const v14: u32 = 14;
    const v15: u32 = 15; const v16: u32 = 16; const v17: u32 = 17; const v18: u32 = 18; const v19: u32 = 19;
    var v20: u32 = 20; var v21: u32 = 21; const v22: u32 = 22; const v23: u32 = 23; const v24: u32 = 24;
    const v25: u32 = 25; const v26: u32 = 26; const v27: u32 = 27; const v28: u32 = 28; const v29: u32 = 29;
    var v30: u32 = 30; var v31: u32 = 31; const v32: u32 = 32; const v33: u32 = 33; const v34: u32 = 34;
    const v35: u32 = 35; const v36: u32 = 36; const v37: u32 = 37; const v38: u32 = 38; const v39: u32 = 39;
    var v40: u32 = 40; var v41: u32 = 41; const v42: u32 = 42; const v43: u32 = 43; const v44: u32 = 44;
    const v45: u32 = 45; const v46: u32 = 46; const v47: u32 = 47; const v48: u32 = 48; const v49: u32 = 49;
    var v50: u32 = 50; var v51: u32 = 51; const v52: u32 = 52; const v53: u32 = 53; const v54: u32 = 54;
    const v55: u32 = 55; const v56: u32 = 56; const v57: u32 = 57; const v58: u32 = 58; const v59: u32 = 59;
    var v60: u32 = 60; var v61: u32 = 61; const v62: u32 = 62; const v63: u32 = 63; const v64: u32 = 64;
    const v65: u32 = 65; const v66: u32 = 66; const v67: u32 = 67; const v68: u32 = 68; const v69: u32 = 69;
    var v70: u32 = 70; var v71: u32 = 71; const v72: u32 = 72; const v73: u32 = 73; const v74: u32 = 74;
    const v75: u32 = 75; const v76: u32 = 76; const v77: u32 = 77; const v78: u32 = 78; const v79: u32 = 79;
    _ = @yield();
    v0 += 1; v10 += 1; v20 += 1; v30 += 1; v40 += 1; v50 += 1; v60 += 1; v70 += 1;
    _ = @yield();
    v1 += 1; v11 += 1; v21 += 1; v31 += 1; v41 += 1; v51 += 1; v61 += 1; v71 += 1;
    _ = @yield();
    var sum: u32 = 0;
    sum += v0 + v1 + v2 + v3 + v4 + v5 + v6 + v7 + v8 + v9;
    sum += v10 + v11 + v12 + v13 + v14 + v15 + v16 + v17 + v18 + v19;
    sum += v20 + v21 + v22 + v23 + v24 + v25 + v26 + v27 + v28 + v29;
    sum += v30 + v31 + v32 + v33 + v34 + v35 + v36 + v37 + v38 + v39;
    sum += v40 + v41 + v42 + v43 + v44 + v45 + v46 + v47 + v48 + v49;
    sum += v50 + v51 + v52 + v53 + v54 + v55 + v56 + v57 + v58 + v59;
    sum += v60 + v61 + v62 + v63 + v64 + v65 + v66 + v67 + v68 + v69;
    sum += v70 + v71 + v72 + v73 + v74 + v75 + v76 + v77 + v78 + v79;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    // sum(0..79)=3160; each crossing adds 1 to 8 values, so +16 -> 3176
    if (rt.state.done != 3176) return error.WideFrameMismatch;
}
